import AVFoundation
import Foundation

/// A model offered in Settings. Mirrors a subset of `models.py` in nim-chat: the fast ones,
/// since a watch conversation is only useful if the answer arrives quickly.
struct NIMModel: Identifiable, Hashable {
    let id: String
    let name: String
    /// Fits the watch navigation title.
    let short: String
    let blurb: String
    /// gpt-oss takes `reasoning_effort`; others take `chat_template_kwargs.enable_thinking`.
    let usesReasoningEffort: Bool

    static let all: [NIMModel] = [
        NIMModel(id: "openai/gpt-oss-20b", name: "GPT-OSS 20B", short: "GPT-OSS",
                 blurb: "OpenAI open model · fastest, reliable", usesReasoningEffort: true),
        NIMModel(id: "nvidia/nemotron-3-super-120b-a12b", name: "Nemotron 3 Super", short: "Super",
                 blurb: "Nemotron 3 · strong everyday pick", usesReasoningEffort: false),
        NIMModel(id: "nvidia/nemotron-3.5-lightning-30b-a3b", name: "Nemotron 3.5 Lightning", short: "Lightning",
                 blurb: "Nemotron 3.5 · small and quick", usesReasoningEffort: false),
        NIMModel(id: "poolside/laguna-xs-2.1", name: "Laguna XS 2.1", short: "Laguna",
                 blurb: "Poolside · fast, coding", usesReasoningEffort: false),
        NIMModel(id: AppleModel.id, name: "Apple Intelligence", short: "Apple",
                 blurb: "Free and private · no NVIDIA key", usesReasoningEffort: false),
    ]
    static let defaultID = all[0].id
    static func find(_ id: String) -> NIMModel { all.first { $0.id == id } ?? all[0] }

    /// Your chosen model first, then the others, skipping any that are resting after being busy.
    static func fallbackOrder(preferred: NIMModel) -> [NIMModel] {
        // Stand-ins by how dependably they answered on the shared NIM endpoint (2026-10-18:
        // GPT-OSS ~1 s to first token, Lightning often unresponsive, Laguna ~30 s).
        let priority = ["openai/gpt-oss-20b", "nvidia/nemotron-3-super-120b-a12b", AppleModel.id,
                        "nvidia/nemotron-3.5-lightning-30b-a3b", "poolside/laguna-xs-2.1"]
        let rest = all.filter { $0 != preferred }
            .sorted { (priority.firstIndex(of: $0.id) ?? 99) < (priority.firstIndex(of: $1.id) ?? 99) }
        let order = [preferred] + rest
        let ready = order.filter { !ModelCooldown.isResting($0) && ($0.id != AppleModel.id || AppleModel.isAvailable) }
        return ready.isEmpty ? order.filter { $0.id != AppleModel.id } : ready
    }
}

/// Remembers which models were overloaded or missing, so Nemo skips them for a while and then
/// goes back to your default on its own.
nonisolated enum ModelCooldown {
    static let duration: TimeInterval = 5 * 60
    /// A model NVIDIA doesn't serve (404) won't be back in minutes.
    static let unavailableDuration: TimeInterval = 6 * 60 * 60
    private static let key = "modelCooldown"

    private static var until: [String: Date] {
        get { (UserDefaults.standard.dictionary(forKey: key) as? [String: Date]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static func rest(_ model: NIMModel, for seconds: TimeInterval = duration) { until[model.id] = .now.addingTimeInterval(seconds) }
    static func isResting(_ model: NIMModel) -> Bool { (until[model.id] ?? .distantPast) > .now }
    static func restingUntil(_ model: NIMModel) -> Date? { isResting(model) ? until[model.id] : nil }
}

/// The language you speak and Nemo answers in.
nonisolated enum AppLanguage: String, CaseIterable, Identifiable {
    case english, hindi, hinglish
    var id: String { rawValue }

    var name: String {
        switch self {
        case .english: "English"
        case .hindi: "हिन्दी"
        case .hinglish: "Hinglish"
        }
    }

    var subtitle: String {
        switch self {
        case .english: "English"
        case .hindi: "Hindi"
        case .hinglish: "Hindi + English, Roman script"
        }
    }

    /// BCP-47 code for the speech voice.
    var voiceCode: String {
        switch self {
        case .english: AVSpeechSynthesisVoice.currentLanguageCode().hasPrefix("en") ? AVSpeechSynthesisVoice.currentLanguageCode() : "en-US"
        case .hindi: "hi-IN"
        case .hinglish: "en-IN"
        }
    }

    /// Added to the system prompt. Hindi needs a firm rule: without it the model drifts
    /// back into English mid-answer.
    var replyRule: String {
        switch self {
        case .english: "Reply in English."
        case .hinglish: """
            Reply in Hinglish: casual everyday Hindi mixed with English, written only in Roman \
            (Latin) letters, the way friends text in India. Example: "Kal Delhi mein baarish ho \
            sakti hai, toh umbrella le jaana."
            """
        case .hindi: """
            Reply ONLY in Hindi, written in Devanagari script, from the first word to the last, \
            even if the question is in English. Do not switch to English mid-answer; keep only names \
            and technical terms that have no common Hindi word in English. \
            आपको हमेशा केवल हिंदी में ही जवाब देना है।
            """
        }
    }

    var transcribeInstruction: String {
        switch self {
        case .english: "Transcribe this audio exactly as spoken. Output only the transcript, nothing else. If there is no clear speech (only silence, noise or breathing), output nothing."
        case .hindi: "Transcribe this Hindi speech exactly as spoken. Write Hindi words in Devanagari script (हिंदी लिपि), never in Latin letters; English words may stay in English. Output only the transcript, nothing else. If there is no clear speech, output nothing."
        case .hinglish: "Transcribe this speech exactly as spoken. It mixes Hindi and English: write everything in Roman (Latin) letters, Hindi words romanized as commonly texted in India. Output only the transcript, nothing else. If there is no clear speech, output nothing."
        }
    }
}

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    let role: Role
    var text: String
    /// A quick prompt's instruction (e.g. "Explain this simply"), sent ahead of `text`.
    var prompt: QuickPrompt?
    /// Background the question is about (a meeting's notes and transcript), sent but not shown.
    var context: String?
    /// Short label for `context`, shown on the bubble (the meeting's title).
    var contextTitle: String?
    /// Answered on the watch itself (no NVIDIA call).
    var onDevice = false

    /// What the model sees: any context, the quick prompt's instruction, then what you said.
    var modelText: String {
        var parts: [String] = []
        if let context { parts.append("Use this meeting record to answer.\n\(context)") }
        if let prompt { parts.append(prompt.instruction) }
        parts.append(text)
        return parts.joined(separator: "\n\n")
    }
}

/// Chips on the home screen that shape the next question.
nonisolated enum QuickPrompt: String, CaseIterable, Identifiable, Codable {
    case translate, explain, summarise, ideas
    var id: String { rawValue }

    var title: String {
        switch self {
        case .translate: "Translate"
        case .explain: "Explain Simply"
        case .summarise: "Summarise"
        case .ideas: "Give Ideas"
        }
    }

    /// Fits a half-width tile.
    var shortTitle: String {
        switch self {
        case .translate: "Translate"
        case .explain: "Explain"
        case .summarise: "Summary"
        case .ideas: "Ideas"
        }
    }

    var icon: String {
        switch self {
        case .translate: "character.bubble"
        case .explain: "lightbulb"
        case .summarise: "text.alignleft"
        case .ideas: "sparkles"
        }
    }

    var instruction: String {
        switch self {
        case .translate: "Translate the following. If it is in English, translate it into Hindi; otherwise translate it into English. Reply with only the translation."
        case .explain: "Explain the following simply, as if to a curious ten-year-old, in two or three sentences."
        case .summarise: "Summarise the following in two short sentences."
        case .ideas: "Give three short, practical ideas for the following, in one sentence each, as flowing speech rather than a list."
        }
    }
}

/// A saved chat, for History.
struct Conversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var updated = Date.now
    var messages: [ChatMessage]

    var title: String {
        messages.first(where: { $0.role == .user }).map { m in
            m.prompt.map { "\($0.title): \(m.text)" } ?? m.text
        } ?? "Chat"
    }
}

/// Saves chats as JSON in the app's Documents folder, newest first, capped at 50.
nonisolated enum HistoryStore {
    private static let url = URL.documentsDirectory.appending(path: "history.json")

    static func load() -> [Conversation] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Conversation].self, from: data)) ?? []
    }

    static func save(_ conversations: [Conversation]) {
        guard let data = try? JSONEncoder().encode(Array(conversations.prefix(50))) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

enum NIMError: LocalizedError {
    case missingKey, badKey, rateLimited, overloaded, modelUnavailable, timedOut, busy, notHeard, offline, http(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingKey: "Add your NVIDIA API key in Settings."
        case .badKey: "NVIDIA rejected the API key. Check it in Settings."
        case .rateLimited: "NVIDIA rate limit hit. Try again in a moment."
        case .busy: "NVIDIA's speech model is busy. Try again in a moment."
        case .overloaded: "NVIDIA's models are all busy right now. Try again in a minute."
        case .modelUnavailable: "NVIDIA isn't serving these models right now. Pick another in Settings."
        case .timedOut: "The connection is too slow right now. Nemo will try again when you come back."
        case .offline: "No connection. Connect to Wi-Fi or bring your iPhone nearby."
        case .notHeard: "Didn't catch that. Tap Ask and try again."
        case .http(let code, let body): "NVIDIA error \(code): \(body.prefix(140))"
        }
    }
}

/// Streams chat completions from NVIDIA NIM's OpenAI-compatible endpoint.
nonisolated enum NIMClient {
    static let url = URL(string: "https://integrate.api.nvidia.com/v1/chat/completions")!

    static func systemPrompt(_ language: AppLanguage, tools: Bool, memories: [String]?) -> String {
        let now = Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).year().hour().minute())
        let toolNote = tools ? """
             You can use tools for the user's health data, calendar, reminders, timers and reminders \
            at a time, weather, nearby places and Wikipedia facts. Use a tool whenever the question \
            needs one instead of guessing, then answer from its result. If a tool fails, say so briefly.
            """ : ""
        var memoryNote = ""
        if let memories {
            let known = memories.isEmpty ? "nothing yet" : memories.map { "- \($0)" }.joined(separator: "\n")
            memoryNote = """
             What you remember about the user (use it naturally when relevant, don't recite it):
            \(known)
            When the user shares a lasting fact or preference about themselves (diet, home or work \
            place, family names, how they like answers) or asks you to remember something, call \
            remember with a short fact, then confirm in a few words. Don't save passing details, \
            one-off plans, passwords, or anything already listed. If asked to forget something, call forget.
            """
        }
        return """
        You are Nemo, a voice assistant running on an Apple Watch. Your answer is read aloud and shown \
        on a tiny screen, so reply in plain spoken language: no markdown, no lists, no tables, no code \
        blocks, no emoji. Lead with the answer. Keep it to two to four short sentences unless the user \
        asks for more detail. It is now \(now), time zone \(TimeZone.current.identifier).\(toolNote)\(memoryNote) \
        Language: \(language.replyRule)
        """
    }

    static let speechModel = "nvidia/nemotron-3-nano-omni-30b-a3b-reasoning"

    /// Turns a recorded question into text with Nemotron Nano Omni, which takes audio input.
    static func transcribe(wav: Data, language: AppLanguage, apiKey: String) async throws -> String {
        try await transcribe(wav: wav, instruction: language.transcribeInstruction, apiKey: apiKey)
    }

    static func transcribe(wav: Data, instruction: String, apiKey: String) async throws -> String {
        guard !apiKey.isEmpty else { throw NIMError.missingKey }
        let body: [String: Any] = [
            "model": speechModel,
            "max_tokens": 200,
            "temperature": 0,
            "chat_template_kwargs": ["enable_thinking": false],
            "messages": [["role": "user", "content": [
                ["type": "text", "text": instruction],
                ["type": "audio_url", "audio_url": ["url": "data:audio/wav;base64," + wav.base64EncodedString()]],
            ]]],
        ]
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        for attempt in 0..<4 {
            let (data, response) = try await URLSession.shared.data(for: request)
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200:
                let reply = try JSONDecoder().decode(Reply.self, from: data)
                UsageMeter.add(tokens: reply.usage?.total_tokens ?? 0)
                let text = (reply.choices.first?.message.content ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: "\"")))
                // Noise sometimes comes back as a stray "Hmm" or "." — not a question.
                let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
                let fillers: Set<String> = ["hmm", "hm", "um", "uh", "ah", "mm", "oh"]
                guard letters >= 2, !fillers.contains(text.lowercased().trimmingCharacters(in: .punctuationCharacters)) else {
                    throw NIMError.notHeard
                }
                return text
            case 401, 403: throw NIMError.badKey
            case 429, 503 where attempt < 3:
                try await Task.sleep(for: .milliseconds(600 * (attempt + 1)))
            case 429: throw NIMError.rateLimited
            case 503: throw NIMError.busy
            case let code: throw NIMError.http(code, String(decoding: data, as: UTF8.self))
            }
        }
        throw NIMError.busy
    }

    private struct Reply: Decodable {
        struct Choice: Decodable { let message: Message }
        struct Message: Decodable { let content: String? }
        struct Usage: Decodable { let total_tokens: Int? }
        let choices: [Choice]
        let usage: Usage?
    }

    /// One non-streamed answer, trying models in fallback order. Used for meeting notes.
    static func complete(system: String, user: String, examples: [(String, String)] = [],
                         preferred: NIMModel, apiKey: String, maxTokens: Int = 1200) async throws -> String {
        var lastError: Error = NIMError.overloaded
        for model in NIMModel.fallbackOrder(preferred: preferred) {
            if model.id == AppleModel.id {
                do { return try await AppleModel.complete(system: system, user: user, examples: examples) }
                catch { ModelCooldown.rest(model); lastError = error; continue }
            }
            var body: [String: Any] = [
                "model": model.id, "max_tokens": maxTokens, "temperature": 0.3,
                "messages": [["role": "system", "content": system]]
                    + examples.flatMap { [["role": "user", "content": $0.0], ["role": "assistant", "content": $0.1]] }
                    + [["role": "user", "content": user]],
            ]
            if model.usesReasoningEffort { body["reasoning_effort"] = "low" } else { body["chat_template_kwargs"] = ["enable_thinking": false] }
            var request = URLRequest(url: url, timeoutInterval: 90)
            request.httpMethod = "POST"
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
                case 200:
                    let reply = try JSONDecoder().decode(Reply.self, from: data)
                    UsageMeter.add(tokens: reply.usage?.total_tokens ?? 0)
                    if let text = reply.choices.first?.message.content, !text.isEmpty { return text }
                    lastError = NIMError.overloaded
                case 401, 403: throw NIMError.badKey
                case 404, 410:
                    ModelCooldown.rest(model, for: ModelCooldown.unavailableDuration); lastError = NIMError.modelUnavailable
                case let code where [429, 500, 502, 503, 504].contains(code):
                    ModelCooldown.rest(model); lastError = NIMError.overloaded
                case let code: lastError = NIMError.http(code, String(decoding: data, as: UTF8.self))
                }
            } catch let error as URLError where error.code == .timedOut {
                ModelCooldown.rest(model); lastError = NIMError.overloaded
            }
        }
        throw lastError
    }

    /// What `stream` reports: answer text as it arrives, or a tool starting (for a status line).
    enum Event: Sendable {
        case text(String)
        case tool(String)
        case tokens(Int)
    }

    /// Streams an answer. If the model calls tools, they run on the watch and their results go
    /// back to the model, which then continues (up to 4 rounds). Thinking is off: latency matters.
    static func stream(messages: [ChatMessage], model: NIMModel, language: AppLanguage, apiKey: String,
                       useTools: Bool, memories: [String]?) -> AsyncThrowingStream<Event, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var thread: [[String: Any]] = [["role": "system", "content": systemPrompt(language, tools: useTools, memories: memories)]]
                        + messages.suffix(12).map { ["role": $0.role.rawValue, "content": $0.modelText] }
                    for round in 0..<5 {
                        let calls = try await run(thread: thread, model: model, apiKey: apiKey,
                                                  tools: round < 4 ? (useTools ? Tools.definitions : []) + (memories != nil ? Tools.memoryDefinitions : []) : [],
                                                  onTokens: { continuation.yield(.tokens($0)) }) { continuation.yield(.text($0)) }
                        guard !calls.isEmpty else { break }
                        thread.append(["role": "assistant", "content": "", "tool_calls": calls.map(\.json)])
                        for call in calls {
                            continuation.yield(.tool(call.name))
                            let result = await Tools.run(call.name, arguments: call.arguments)
                            thread.append(["role": "tool", "tool_call_id": call.id, "content": result])
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    struct ToolCall {
        var id = ""
        var name = ""
        var arguments = ""
        var json: [String: Any] {
            ["id": id, "type": "function", "function": ["name": name, "arguments": arguments]]
        }
    }

    /// One streamed request. Returns any tool calls the model made instead of (or after) text.
    private static func run(thread: [[String: Any]], model: NIMModel, apiKey: String, tools: [[String: Any]],
                            onTokens: (Int) -> Void, onDelta: (String) -> Void) async throws -> [ToolCall] {
        guard !apiKey.isEmpty else { throw NIMError.missingKey }

        var body: [String: Any] = [
            "model": model.id,
            "stream": true,
            "max_tokens": 700,
            "temperature": 0.6,
            "messages": thread,
            "stream_options": ["include_usage": true],
        ]
        if !tools.isEmpty { body["tools"] = tools }
        if model.usesReasoningEffort {
            body["reasoning_effort"] = "low"
        } else {
            body["chat_template_kwargs"] = ["enable_thinking": false]
        }

        var request = URLRequest(url: url, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let bytes: URLSession.AsyncBytes, response: URLResponse
        do {
            (bytes, response) = try await URLSession.shared.bytes(for: request)
        } catch let error as URLError where error.code == .timedOut {
            throw NIMError.timedOut // a silent model, or a weak network: ChatModel tells them apart
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var text = ""
            for try await line in bytes.lines { text += line }
            switch status {
            case 401, 403: throw NIMError.badKey
            case 404, 410: throw NIMError.modelUnavailable // model retired or not offered on this key
            case 429, 500, 502, 503, 504: throw NIMError.overloaded
            default: throw NIMError.http(status, text)
            }
        }

        var calls: [Int: ToolCall] = [:]
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let chunk = try? JSONDecoder().decode(Chunk.self, from: data) else { continue }
            if let total = chunk.usage?.total_tokens { onTokens(total) }
            guard let delta = chunk.choices.first?.delta else { continue }
            if let content = delta.content, !content.isEmpty { onDelta(content) }
            // Tool calls arrive in pieces, keyed by index; stitch them together.
            for part in delta.tool_calls ?? [] {
                var call = calls[part.index ?? 0] ?? ToolCall()
                if let id = part.id { call.id = id }
                if let name = part.function?.name { call.name += name }
                if let args = part.function?.arguments { call.arguments += args }
                calls[part.index ?? 0] = call
            }
        }
        return calls.sorted { $0.key < $1.key }.map(\.value).filter { !$0.name.isEmpty }.map { call in
            var call = call
            if call.id.isEmpty { call.id = "call_\(UUID().uuidString.prefix(8))" }
            if call.arguments.isEmpty { call.arguments = "{}" }
            return call
        }
    }

    private struct Chunk: Decodable {
        struct Choice: Decodable { let delta: Delta }
        struct Delta: Decodable {
            let content: String?
            let tool_calls: [ToolCallDelta]?
        }
        struct ToolCallDelta: Decodable {
            let index: Int?
            let id: String?
            let function: FunctionDelta?
        }
        struct FunctionDelta: Decodable {
            let name: String?
            let arguments: String?
        }
        struct Usage: Decodable { let total_tokens: Int? }
        let choices: [Choice]
        let usage: Usage?
    }
}
