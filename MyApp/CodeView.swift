// CodeView.swift — ask for code by voice or keyboard; read it in a small terminal-style view
// that scrolls both ways. Every request is kept in a history on the watch to reopen later.
// Code comes from Nemo's cloud model or, over Wi‑Fi, from the Ollama model running on your Mac.
import SwiftUI

// MARK: - Model

struct CodeSnippet: Identifiable, Codable, Hashable {
    var id = UUID()
    var request: String
    var code: String
    /// Language asked for; nil = Nemo picked.
    var language: String?
    var date = Date()
    /// "Mac" when your Mac wrote it; nil = cloud.
    var source: String?
}

/// Where code is written.
enum CodeSource: String, CaseIterable, Identifiable {
    /// Cloud first; your Mac when the watch can't reach the internet.
    case auto = "Auto"
    case cloud = "Cloud"
    /// Always your Mac's local model.
    case mac = "Mac (Local)"
    var id: String { rawValue }
}

@MainActor @Observable
final class CodeStore {
    static let shared = CodeStore()

    private(set) var snippets: [CodeSnippet] = []
    /// The snippet being written right now (it's already in `snippets` and fills in live).
    private(set) var workingID: UUID?
    /// "Mac" or "Cloud" while writing, for the status line.
    private(set) var workingOn: String?
    private(set) var error: String?
    /// A snippet just started: the screen opens it so you watch it being written.
    var justStarted: UUID?

    private static let key = "code.history"
    private static let limit = 50

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let saved = try? JSONDecoder().decode([CodeSnippet].self, from: data) {
            snippets = saved
        }
    }

    func snippet(_ id: UUID) -> CodeSnippet? { snippets.first { $0.id == id } }

    /// Languages offered above Ask for Code. "Auto" lets Nemo pick.
    static let languages = ["Auto", "Python", "JavaScript", "TypeScript", "Swift", "Java", "Kotlin",
                            "C", "C++", "C#", "Go", "Rust", "PHP", "Ruby", "Dart", "SQL", "HTML",
                            "CSS", "Bash", "PowerShell", "R"]

    /// Runs on in the background if you leave the screen; the result lands in history.
    func ask(_ request: String, language: String, source: CodeSource, chat: ChatModel) {
        let request = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, workingID == nil else { return }
        let chosen = language == "Auto" ? nil : language
        let system = chosen.map { Self.system + " Write it in \($0), even if the request names another language." } ?? Self.system
        let snippet = CodeSnippet(request: request, code: "", language: chosen)
        snippets.insert(snippet, at: 0)
        workingID = snippet.id
        error = nil
        justStarted = snippet.id
        Task {
            defer { workingID = nil; workingOn = nil }
            do {
                // Auto: straight to the Mac when the watch already knows it's offline.
                if source == .mac || (source == .auto && !chat.isOnline) {
                    try await fromMac(snippet.id, system: system, request: request)
                } else {
                    do {
                        try await fromCloud(snippet.id, system: system, request: request, chat: chat)
                    } catch where source == .auto && Self.isNoInternet(error, chat: chat) {
                        try await fromMac(snippet.id, system: system, request: request)
                    }
                }
                save()
            } catch {
                self.error = error.localizedDescription
                // Keep whatever arrived; drop an empty entry.
                if self.snippet(snippet.id)?.code.isEmpty == true { snippets.removeAll { $0.id == snippet.id } }
                save()
            }
        }
    }

    private func fromCloud(_ id: UUID, system: String, request: String, chat: ChatModel) async throws {
        workingOn = "Cloud"
        let reply = try await NIMClient.complete(system: system, user: request,
                                                 preferred: chat.model, apiKey: chat.apiKey, maxTokens: 3000)
        chat.connectivity.succeeded()
        update(id) { $0.code = Self.clean(reply); $0.source = nil }
    }

    /// Streams from Ollama on your Mac, so the code appears as it's written.
    private func fromMac(_ id: UUID, system: String, request: String) async throws {
        workingOn = "Mac"
        update(id) { $0.source = "Mac" }
        do {
            try await consume(MacLLM.stream(system: system, user: request), into: id)
        } catch MacLLM.MacError.unreachable {
            // No shared Wi‑Fi: same request over Bluetooth through NemoBridge on the Mac.
            workingOn = "Mac · Bluetooth"
            try await consume(MacBluetooth.shared.stream(system: system, user: request, model: MacLLM.model), into: id)
        }
    }

    private func consume(_ stream: AsyncThrowingStream<String, Error>, into id: UUID) async throws {
        var text = ""
        var lastShown = Date.distantPast
        for try await piece in stream {
            text += piece
            if Date.now.timeIntervalSince(lastShown) > 0.15 {
                lastShown = .now
                let shown = Self.clean(text)
                update(id) { $0.code = shown }
            }
        }
        let final = Self.clean(text)
        update(id) { $0.code = final }
    }

    /// No internet (or the cloud gave up): worth trying the Mac on the same Wi‑Fi.
    private static func isNoInternet(_ error: Error, chat: ChatModel) -> Bool {
        if chat.connectivity.noteFailure(error) { return true }
        if let code = (error as? URLError)?.code, [.timedOut, .cannotConnectToHost, .secureConnectionFailed].contains(code) { return true }
        if case NIMError.overloaded = error { return true }
        return false
    }

    private func update(_ id: UUID, _ change: (inout CodeSnippet) -> Void) {
        guard let i = snippets.firstIndex(where: { $0.id == id }) else { return }
        change(&snippets[i])
    }

    func delete(_ snippet: CodeSnippet) {
        snippets.removeAll { $0.id == snippet.id }
        save()
    }

    private func save() {
        snippets = Array(snippets.prefix(Self.limit))
        UserDefaults.standard.set(try? JSONEncoder().encode(snippets), forKey: Self.key)
    }

    private static let system = """
    You write code. Reply with the code only: no markdown fences, no explanation before or \
    after. Short comments inside the code are fine. If the language isn't named, pick the most \
    fitting one. Keep it complete and correct.
    """

    /// Drops ``` fences if the model added them anyway.
    private static func clean(_ reply: String) -> String {
        var lines = reply.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        if lines.first?.hasPrefix("```") == true { lines.removeFirst() }
        if lines.last?.hasPrefix("```") == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }
}

/// Ollama on your Mac, reached over the same Wi‑Fi. Tries the saved address, then the Mac's
/// Bonjour name, and remembers whichever answers.
nonisolated enum MacLLM {
    /// Your Mac's IP and Bonjour name live in Secrets.swift (kept out of git).
    static let defaultAddress = Secrets.macAddress
    static let bonjourName = Secrets.macName
    static let defaultModel = "qwen2.5-coder:7b"

    static var address: String { UserDefaults.standard.string(forKey: "mac.address") ?? defaultAddress }
    static var model: String { UserDefaults.standard.string(forKey: "mac.model") ?? defaultModel }

    private static func url(_ host: String, _ path: String) -> URL? {
        let host = host.trimmingCharacters(in: .whitespaces)
        return URL(string: "http://\(host.contains(":") ? host : host + ":11434")\(path)")
    }

    private static var candidates: [String] {
        var list = [address].filter { !$0.isEmpty }
        if !bonjourName.isEmpty, !list.contains(bonjourName) { list.append(bonjourName) }
        return list
    }

    /// Quick check: is the Mac's model reachable?
    static func ping() async -> String? {
        for host in candidates {
            guard let url = url(host, "/api/tags") else { continue }
            var request = URLRequest(url: url, timeoutInterval: 4)
            request.httpMethod = "GET"
            if let (_, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200 {
                return host
            }
        }
        return nil
    }

    static func stream(system: String, user: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard let host = await ping(), let url = url(host, "/api/chat") else {
                    continuation.finish(throwing: MacError.unreachable)
                    return
                }
                UserDefaults.standard.set(host, forKey: "mac.address")
                let body: [String: Any] = [
                    "model": model, "stream": true,
                    "options": ["temperature": 0.2],
                    "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
                ]
                // Long idle allowance: the Mac may need a few seconds to load the model.
                var request = URLRequest(url: url, timeoutInterval: 120)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                do {
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)
                    let (bytes, response) = try await URLSession.shared.bytes(for: request)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw MacError.failed((response as? HTTPURLResponse)?.statusCode ?? 0)
                    }
                    for try await line in bytes.lines {
                        guard let data = line.data(using: .utf8),
                              let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else { continue }
                        if let err = chunk.error { throw MacError.model(err) }
                        if let piece = chunk.message?.content, !piece.isEmpty { continuation.yield(piece) }
                        if chunk.done == true { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private struct Chunk: Decodable {
        struct Message: Decodable { let content: String? }
        let message: Message?
        let done: Bool?
        let error: String?
    }

    enum MacError: LocalizedError {
        case unreachable, failed(Int), model(String)
        var errorDescription: String? {
            switch self {
            case .unreachable: "Can't reach your Mac. Is it awake, on the same Wi‑Fi, with Ollama running?"
            case .failed(let code): "Your Mac answered with error \(code)."
            case .model(let message): "Mac: \(message)"
            }
        }
    }
}

// MARK: - Screens

/// Ask for code, see progress, and reopen earlier code from history.
struct CodeHomeView: View {
    @Environment(ChatModel.self) private var chat
    @State private var store = CodeStore.shared
    @State private var open: UUID?
    @AppStorage("code.language") private var language = "Auto"
    @AppStorage("code.source") private var source = CodeSource.auto.rawValue
    @AppStorage("mac.address") private var macAddress = MacLLM.defaultAddress
    @AppStorage("mac.model") private var macModel = MacLLM.defaultModel
    @State private var macStatus: String?

    private var codeSource: CodeSource { CodeSource(rawValue: source) ?? .auto }

    var body: some View {
        List {
            Section {
                Picker("Language", selection: $language) {
                    ForEach(CodeStore.languages, id: \.self) { Text($0).tag($0) }
                }
                .font(.caption)
                Picker("Write With", selection: $source) {
                    ForEach(CodeSource.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }
                .font(.caption)
                TextFieldLink(prompt: Text("Which code?")) {
                    Label("Ask for Code", systemImage: "chevron.left.forwardslash.chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .frame(maxWidth: .infinity)
                } onSubmit: { store.ask($0, language: language, source: codeSource, chat: chat) }
                .tint(.accentColor)
                // The Mac needs no API key.
                .disabled((!chat.hasKey && codeSource != .mac) || store.workingID != nil)

                if let id = store.workingID, let working = store.snippet(id) {
                    Button { open = id } label: {
                        HStack(spacing: 6) {
                            ProgressView().frame(width: 18, height: 18)
                            Text("\(store.workingOn ?? "Writing")… \(working.request)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
                if let error = store.error {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            }

            if !store.snippets.isEmpty {
                Section("History") {
                    ForEach(store.snippets) { snippet in
                        Button { open = snippet.id } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(snippet.request)
                                    .font(.caption)
                                    .lineLimit(2)
                                HStack(spacing: 4) {
                                    if let lang = snippet.language { Text(lang).foregroundStyle(.tint) }
                                    if let from = snippet.source {
                                        Image(systemName: "laptopcomputer").foregroundStyle(.secondary)
                                            .accessibilityLabel("Written by \(from)")
                                    }
                                    Text(snippet.date, format: .relative(presentation: .named))
                                        .foregroundStyle(.secondary)
                                }
                                .font(.caption2)
                            }
                        }
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { store.delete(snippet) }
                        }
                    }
                }
            }

            Section {
                TextFieldLink(prompt: Text("Mac address (IP or name)")) {
                    LabeledContent("Address", value: macAddress)
                        .font(.caption2)
                } onSubmit: { macAddress = $0.trimmingCharacters(in: .whitespaces) }
                TextFieldLink(prompt: Text("Ollama model")) {
                    LabeledContent("Model", value: macModel)
                        .font(.caption2)
                } onSubmit: { macModel = $0.trimmingCharacters(in: .whitespaces) }
                Button {
                    macStatus = "Checking…"
                    Task {
                        if let host = await MacLLM.ping() {
                            macStatus = "Wi‑Fi: \(host)"
                        } else {
                            do {
                                try await MacBluetooth.shared.connect()
                                macStatus = "Bluetooth: connected"
                            } catch {
                                macStatus = "Not reachable"
                            }
                        }
                    }
                } label: {
                    Label(macStatus ?? "Test Connection", systemImage: "laptopcomputer")
                        .font(.caption2)
                }
            } header: {
                Text("Your Mac")
            } footer: {
                Text("Uses Ollama on your Mac over Wi‑Fi, or Bluetooth if there's no shared Wi‑Fi (needs NemoBridge running on the Mac). Auto uses it when the watch has no internet.")
            }
        }
        .navigationTitle("Code")
        .navigationDestination(item: $open) { CodeTerminalView(id: $0) }
        .onChange(of: store.justStarted) { _, started in
            guard let started else { return }
            store.justStarted = nil
            open = started
        }
    }
}

/// Terminal look: black, small monospaced text, no wrapping; scroll up/down and left/right.
/// The ≡ button holds text size and hiding comments; both are remembered.
struct CodeTerminalView: View {
    let id: UUID
    private var store: CodeStore { CodeStore.shared }
    private var snippet: CodeSnippet { store.snippet(id) ?? CodeSnippet(request: "", code: "") }
    @AppStorage("code.fontSize") private var fontSize: Double = 9
    @AppStorage("code.hideComments") private var hideComments = false
    @State private var showOptions = false
    @State private var position = ScrollPosition()
    /// Only sizes, not the scroll offset: tracking the offset redrew the screen every frame.
    @State private var sizes = CrownPath.Sizes()
    /// Where the crown is along the reading path, in points.
    @State private var crown = 0.0
    @State private var touching = false

    var body: some View {
        let path = CrownPath(sizes)
        let writing = store.workingID == id
        ScrollView([.vertical, .horizontal]) {
            // Its own view with plain inputs: scrolling and the crown don't rebuild the text.
            CodeTextBlock(request: snippet.request,
                          status: writing ? (snippet.source == "Mac" ? "… writing on your Mac (\(store.workingOn ?? "Mac"))" : "… writing") : nil,
                          code: snippet.code, hideComments: hideComments, fontSize: fontSize)
                .equatable()
        }
        .scrollPosition($position)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: CrownPath.Sizes.self, of: {
            CrownPath.Sizes(content: $0.contentSize, container: $0.containerSize,
                            insets: $0.contentInsets.top + $0.contentInsets.bottom)
        }) { _, new in sizes = new }
        .onScrollPhaseChange { _, phase, context in
            touching = phase != .idle
            // After a swipe, carry on with the crown from where you are.
            if phase == .idle { crown = CrownPath(sizes).value(at: context.geometry.contentOffset) }
        }
        // Crown reads like a page: across to the right first, then down a screen and back to the
        // left, and so on to the end.
        .focusable()
        .digitalCrownRotation($crown, from: 0, through: max(path.length, 1), by: nil,
                              sensitivity: .high, isContinuous: false, isHapticFeedbackEnabled: true)
        .onChange(of: crown) { _, value in
            guard !touching, path.length > 0 else { return }
            let point = path.point(at: value)
            position.scrollTo(x: point.x, y: point.y)
        }
        .onChange(of: fontSize) { crown = 0; position.scrollTo(x: 0, y: 0) }
        .onChange(of: hideComments) { crown = 0; position.scrollTo(x: 0, y: 0) }
        .background(.black)
        .navigationTitle("Code")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Options", systemImage: "line.3.horizontal") { showOptions = true }
            }
        }
        .sheet(isPresented: $showOptions) {
            List {
                Section("Text Size") {
                    HStack {
                        Button("Smaller", systemImage: "textformat.size.smaller") { fontSize = max(6, fontSize - 1) }
                            .labelStyle(.iconOnly)
                        Spacer()
                        Text("\(Int(fontSize))")
                            .font(.system(.body, design: .monospaced))
                        Spacer()
                        Button("Larger", systemImage: "textformat.size.larger") { fontSize = min(16, fontSize + 1) }
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.borderless)
                }
                Section {
                    Toggle("Hide Comments", isOn: $hideComments)
                }
            }
            .navigationTitle("Options")
        }
    }
}

/// The code itself. Equatable, so SwiftUI skips it unless the code or settings change; the
/// comment-free version is worked out once per change, not per frame.
struct CodeTextBlock: View, Equatable {
    let request: String
    let status: String?
    let code: String
    let hideComments: Bool
    let fontSize: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("$ \(request)")
                .foregroundStyle(.gray)
            if let status {
                Text(status).foregroundStyle(.gray)
            }
            Text(hideComments ? CodeComments.strip(code) : code)
                .foregroundStyle(.green)
        }
        .font(.system(size: fontSize, design: .monospaced))
        .fixedSize(horizontal: true, vertical: true)
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        // One flat layer to move around instead of re-rendering glyphs while scrolling.
        .compositingGroup()
    }
}

/// The crown's reading path through code wider and taller than the screen: sweep right along a
/// band of lines, then slide down most of a screen while returning to the left, repeat.
struct CrownPath {
    var maxX = 0.0, maxY = 0.0, step = 1.0, bands = 1

    struct Sizes: Equatable {
        var content = CGSize.zero
        var container = CGSize.zero
        var insets = 0.0
    }

    init(_ s: Sizes) {
        guard s.container.height > 0 else { return }
        maxX = max(0, s.content.width - s.container.width)
        maxY = max(0, s.content.height + s.insets - s.container.height)
        step = max(20, s.container.height * 0.75)
        bands = maxY > 0 ? Int((maxY / step).rounded(.up)) + 1 : 1
    }

    private var segment: Double { maxX + step }
    var length: Double { Double(bands - 1) * segment + maxX }
    private func bandY(_ b: Int) -> Double { min(Double(b) * step, maxY) }

    func point(at t: Double) -> CGPoint {
        let t = min(max(t, 0), length)
        let b = min(Int(t / segment), bands - 1)
        let r = t - Double(b) * segment
        if r <= maxX || b == bands - 1 { return CGPoint(x: min(r, maxX), y: bandY(b)) }
        let f = (r - maxX) / step
        return CGPoint(x: maxX * (1 - f), y: bandY(b) + (bandY(b + 1) - bandY(b)) * f)
    }

    /// Back from a scroll offset to the nearest place on the path.
    func value(at offset: CGPoint) -> Double {
        let y = max(0, offset.y), x = min(max(0, offset.x), maxX)
        let b = min(bands - 1, Int((y / step).rounded()))
        return min(length, Double(b) * segment + x)
    }
}

/// Removes comments for a cleaner read. Whole-line comments in common languages, block comments,
/// and end-of-line `//` or `# ` comments outside quotes. `#include`, `#!` and the like stay.
enum CodeComments {
    static func strip(_ code: String) -> String {
        var out: [String] = []
        var inBlock: String? // closing marker of an open /* */ or <!-- --> block
        for line in code.components(separatedBy: "\n") {
            var rest = line
            if let close = inBlock {
                guard let end = rest.range(of: close) else { continue }
                rest = String(rest[end.upperBound...])
                inBlock = nil
                if rest.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            }
            for (open, close) in [("/*", "*/"), ("<!--", "-->")] {
                while let start = rest.range(of: open), !insideQuotes(rest, before: start.lowerBound) {
                    if let end = rest.range(of: close, range: start.upperBound..<rest.endIndex) {
                        rest.removeSubrange(start.lowerBound..<end.upperBound)
                    } else {
                        rest = String(rest[..<start.lowerBound])
                        inBlock = close
                        break
                    }
                }
            }
            let trimmed = rest.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                // Keep real blank lines; drop lines that only held a comment.
                if line.trimmingCharacters(in: .whitespaces).isEmpty { out.append("") }
                continue
            }
            if isLineComment(trimmed) { continue }
            out.append(stripTrailing(rest))
        }
        // No runs of blank lines left behind.
        var result: [String] = []
        for line in out where !(line.isEmpty && result.last?.isEmpty == true) { result.append(line) }
        return result.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    private static func isLineComment(_ t: String) -> Bool {
        if t.hasPrefix("//") || t.hasPrefix("--") || t.hasPrefix(";;") { return true }
        if t == "#" || t.hasPrefix("# ") || t.hasPrefix("#\t") || t.hasPrefix("##") { return true }
        return false
    }

    /// `code // note` or `code  # note`, when the marker isn't inside a string.
    private static func stripTrailing(_ line: String) -> String {
        for marker in [" //", " # ", "\t//", "\t# "] {
            if let r = line.range(of: marker), !insideQuotes(line, before: r.lowerBound),
               !line[..<r.lowerBound].hasSuffix(":") {
                return String(line[..<r.lowerBound]).replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            }
        }
        return line
    }

    private static func insideQuotes(_ s: String, before index: String.Index) -> Bool {
        let head = s[..<index]
        return head.filter { $0 == "\"" }.count % 2 == 1 || head.filter { $0 == "'" }.count % 2 == 1
    }
}
