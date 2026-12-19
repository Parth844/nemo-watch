import Foundation
import WhisperKit

/// Speech-to-text on the watch's Neural Engine (OpenAI Whisper via WhisperKit / Core ML):
/// free, private, works offline. Falls back to NVIDIA when not ready or when it fails.
@Observable final class OnDeviceSpeech {
    static let shared = OnDeviceSpeech()

    enum Status: Equatable {
        case notDownloaded
        case downloading(Double)
        case loading
        case ready
        case failed(String)
    }

    /// Multilingual Whisper base: fast and accurate for English on the watch. Tested 2026-10-18,
    /// Hindi and mixed Hindi-English came out garbled with both base and small (small was also
    /// 4–6× slower), so those go to NVIDIA and only fall back here when offline.
    static var variant: String { UserDefaults.standard.string(forKey: "whisperVariant") ?? "openai_whisper-base" }
    static var sizeLabel: String { variant.contains("small") ? "216 MB" : variant.contains("base") ? "145 MB" : "75 MB" }

    private(set) var status = Status.notDownloaded
    var enabled = UserDefaults.standard.object(forKey: "onDeviceSpeech") as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: "onDeviceSpeech") }
    }
    var isReady: Bool { enabled && status == .ready }

    private var pipe: WhisperKit?
    private var modelFolder: String? {
        get { UserDefaults.standard.string(forKey: "whisperFolder") }
        set { UserDefaults.standard.set(newValue, forKey: "whisperFolder") }
    }
    private static let downloadBase = URL.applicationSupportDirectory.appending(path: "Whisper")
    /// Where a model copied from a Mac lands (model files plus tokenizer.json together). The
    /// in-app download can fail on watchOS: the Hugging Face client trusts NWPathMonitor, which
    /// often reports "offline" on the watch, and then refuses to download.
    static var installedFolder: URL { downloadBase.appending(path: variant) }

    /// Loads an already-downloaded model (called at launch).
    func prepare() async {
        guard pipe == nil, status != .loading else { return }
        if modelFolder.map({ !FileManager.default.fileExists(atPath: $0) }) ?? true,
           FileManager.default.fileExists(atPath: Self.installedFolder.appending(path: "config.json").path) {
            modelFolder = Self.installedFolder.path
        }
        guard let folder = modelFolder, FileManager.default.fileExists(atPath: folder) else {
            status = .notDownloaded
            return
        }
        await load(folder)
    }

    /// Downloads (or retries) the model, then loads it.
    func download() async {
        switch status {
        case .notDownloaded, .failed: break
        default: return
        }
        status = .downloading(0)
        do {
            try FileManager.default.createDirectory(at: Self.downloadBase, withIntermediateDirectories: true)
            let folder = try await WhisperKit.download(variant: Self.variant, downloadBase: Self.downloadBase) { [weak self] progress in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    if case .downloading = self?.status { self?.status = .downloading(fraction) }
                }
            }
            modelFolder = folder.path
            await load(folder.path)
        } catch {
            status = .failed("Download failed on the watch: \(error.localizedDescription) Ask Claude to copy the model from the Mac instead.")
        }
    }

    private func load(_ folder: String) async {
        status = .loading
        do {
            // A tokenizer next to the model means no network is needed at all.
            let localTokenizer = FileManager.default.fileExists(atPath: folder + "/tokenizer.json")
            let config = WhisperKitConfig(model: Self.variant, modelFolder: folder,
                                          tokenizerFolder: localTokenizer ? URL(fileURLWithPath: folder) : nil,
                                          verbose: false, logLevel: .error, prewarm: true, load: true, download: false)
            pipe = try await WhisperKit(config)
            status = .ready
        } catch {
            pipe = nil
            status = .failed("Couldn't load: \(error.localizedDescription)")
        }
    }

    func deleteModel() {
        pipe = nil
        try? FileManager.default.removeItem(at: Self.downloadBase)
        modelFolder = nil
        status = .notDownloaded
    }

    /// Transcribes a 16 kHz mono WAV. `language` is a Whisper code ("en", "hi") or nil to detect.
    func transcribe(wav: Data, language: String?) async throws -> String {
        guard let pipe, isReady else { throw ToolError(message: "On-device speech isn't ready.") }
        let samples = Self.floats(fromWAV: wav)
        // Whisper often writes Hindi in Urdu script; a Devanagari example steers it to Hindi
        // script and shows that English words stay English.
        var prompt: [Int]?
        if language == "hi", let tokenizer = pipe.tokenizer {
            prompt = tokenizer.encode(text: " नमस्ते। आज की meeting में हमने budget और timeline पर बात की।")
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
        }
        let options = DecodingOptions(task: .transcribe, language: language, temperature: 0,
                                      usePrefillPrompt: language != nil, detectLanguage: language == nil,
                                      skipSpecialTokens: true, withoutTimestamps: true, promptTokens: prompt)
        let results = try await pipe.transcribe(audioArray: samples, decodeOptions: options)
        return results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func floats(fromWAV wav: Data) -> [Float] {
        guard wav.count > 44 else { return [] }
        return wav.dropFirst(44).withUnsafeBytes { raw in
            raw.bindMemory(to: Int16.self).map { Float($0) / Float(Int16.max) }
        }
    }
}

extension AppLanguage {
    /// Whisper's language hint. Hinglish is spoken Hindi with English mixed in.
    var whisperCode: String { self == .english ? "en" : "hi" }
}

extension MeetingLanguage {
    var whisperCode: String { self == .english ? "en" : "hi" }
}
