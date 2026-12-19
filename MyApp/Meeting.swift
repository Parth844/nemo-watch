import AVFoundation
import Foundation
import WatchKit

/// How meeting speech is written down. Meetings here are mostly Hindi with English mixed in;
/// NVIDIA's speech model transcribes that most accurately in Roman letters, so Devanagari is
/// a second step where the chat model rewrites each piece (English words stay English).
enum MeetingLanguage: String, CaseIterable, Identifiable, Codable {
    case hinglish, devanagari, english
    var id: String { rawValue }

    var title: String {
        switch self {
        case .hinglish: "Hindi + English"
        case .devanagari: "हिन्दी + English"
        case .english: "English"
        }
    }

    var detail: String {
        switch self {
        case .hinglish: "Roman letters · most accurate"
        case .devanagari: "Devanagari, English words kept"
        case .english: "English only"
        }
    }

    var transcribeInstruction: String {
        switch self {
        case .hinglish, .devanagari:
            "This meeting audio mixes Hindi and English (code-switching). Transcribe exactly as spoken, in Roman (Latin) letters: Hindi words romanized as commonly typed in India, English words in English. Do not translate. Output only the transcript, nothing else. If there is no clear speech, output nothing."
        case .english:
            AppLanguage.english.transcribeInstruction
        }
    }

    /// Few-shot rewrite into Devanagari (without examples the model tends to echo the input).
    static let devanagariSystem = "You convert romanized Hindi (Hinglish) into Devanagari. Write every Hindi word in Devanagari script. Keep English words in English letters. Never translate, never add words. Reply with only the converted text."
    static let devanagariExamples = [
        ("aaj ki call mein humne pricing aur launch date finalize ki", "आज की call में हमने pricing और launch date finalize की"),
        ("Priya Monday tak deck bhej degi, theek hai?", "Priya Monday तक deck भेज देगी, ठीक है?"),
    ]
}

/// The language meeting notes are written in.
enum NotesLanguage: String, CaseIterable, Identifiable {
    case english, hindi, hinglish
    var id: String { rawValue }
    var title: String { app.name }
    var app: AppLanguage {
        switch self {
        case .english: .english
        case .hindi: .hindi
        case .hinglish: .hinglish
        }
    }
}

/// A recorded meeting: audio on the watch, a timestamped transcript and AI notes.
struct Meeting: Identifiable, Codable, Equatable {
    struct Segment: Codable, Equatable, Identifiable {
        var id: Int { index }
        let index: Int
        let start: TimeInterval
        var text: String?          // nil = not transcribed yet (or failed; see `failed`)
        var failed = false
    }

    var id = UUID()
    var date = Date.now
    var duration: TimeInterval = 0
    var title: String?
    var segments: [Segment] = []
    var notes: String?
    var notesFailed = false
    /// Audio file name in the Meetings folder. CAF stays playable even if recording is cut off.
    var audioFile: String?
    /// Saved from an interrupted recording (Nemo was closed by watchOS mid-meeting).
    var recovered = false

    var displayTitle: String { title ?? "Meeting, \(date.formatted(date: .abbreviated, time: .shortened))" }
    var transcript: String {
        segments.compactMap { $0.text }.filter { !$0.isEmpty }.joined(separator: " ")
    }
    var missingSegments: Int { segments.filter { $0.text == nil }.count }
    var audioURL: URL { MeetingStore.folder.appending(path: audioFile ?? "\(id.uuidString).m4a") }
}

nonisolated enum MeetingStore {
    static let folder: URL = {
        let url = URL.documentsDirectory.appending(path: "Meetings")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private static var index: URL { folder.appending(path: "meetings.json") }

    static func load() -> [Meeting] {
        guard let data = try? Data(contentsOf: index) else { return [] }
        return (try? JSONDecoder().decode([Meeting].self, from: data)) ?? []
    }

    static func save(_ meetings: [Meeting]) {
        guard let data = try? JSONEncoder().encode(meetings) else { return }
        try? data.write(to: index, options: .atomic)
    }

    private static var inProgressURL: URL { folder.appending(path: "in-progress.json") }

    /// The meeting being recorded, saved as it goes so an interruption doesn't lose it.
    static func saveInProgress(_ meeting: Meeting?) {
        if let meeting, let data = try? JSONEncoder().encode(meeting) {
            try? data.write(to: inProgressURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: inProgressURL)
        }
    }

    /// A recording that never got stopped (Nemo was closed mid-meeting), finished up for keeping.
    static func takeInterrupted() -> Meeting? {
        guard let data = try? Data(contentsOf: inProgressURL),
              var meeting = try? JSONDecoder().decode(Meeting.self, from: data) else { return nil }
        saveInProgress(nil)
        if let file = try? AVAudioFile(forReading: meeting.audioURL) {
            meeting.duration = max(meeting.duration, Double(file.length) / file.processingFormat.sampleRate)
        }
        for i in meeting.segments.indices where meeting.segments[i].text == nil { meeting.segments[i].failed = true }
        meeting.recovered = true
        return meeting
    }

    /// Deletes audio and chunk files no saved meeting uses (left behind by an interruption).
    static func removeOrphans(keeping meetings: [Meeting]) {
        let ids = Set(meetings.map(\.id.uuidString))
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in files where name.hasSuffix(".wav") || name.hasSuffix(".m4a") || name.hasSuffix(".caf") {
            let id = String(name.prefix(36))
            if !ids.contains(id) { try? FileManager.default.removeItem(at: folder.appending(path: name)) }
        }
    }

    static func chunkURL(_ meeting: UUID, _ index: Int) -> URL {
        folder.appending(path: "\(meeting.uuidString)-\(index).wav")
    }
}

/// Turns microphone buffers into a 16 kHz mono AAC file plus 30-second WAV chunks for
/// transcription. Runs on the audio thread, so it holds its own state behind a lock.
nonisolated final class AudioChunker: @unchecked Sendable {
    static let sampleRate = 16_000.0
    static let chunkSeconds = 30.0

    private let lock = NSLock()
    private let converter: AVAudioConverter
    private let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!
    private let file: AVAudioFile
    private var pending: [Int16] = []
    private let onChunk: @Sendable (Data) -> Void
    private let onLevel: @Sendable (Float) -> Void

    init(input: AVAudioFormat, audioURL: URL, onChunk: @escaping @Sendable (Data) -> Void,
         onLevel: @escaping @Sendable (Float) -> Void) throws {
        guard let converter = AVAudioConverter(from: input, to: outputFormat) else {
            throw ToolError(message: "Can't record from this microphone format.")
        }
        self.converter = converter
        file = try AVAudioFile(forWriting: audioURL, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: Self.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ], commonFormat: .pcmFormatFloat32, interleaved: false)
        self.onChunk = onChunk
        self.onLevel = onLevel
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let ratio = Self.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }
        var fed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let samples = out.floatChannelData?[0] else { return }

        let frames = Int(out.frameLength)
        var sum: Float = 0
        lock.lock()
        try? file.write(from: out)
        pending.reserveCapacity(pending.count + frames)
        for i in 0..<frames {
            let s = max(-1, min(1, samples[i]))
            sum += s * s
            pending.append(Int16(s * Float(Int16.max)))
        }
        var chunk: [Int16]?
        if Double(pending.count) >= Self.sampleRate * Self.chunkSeconds {
            chunk = pending
            pending.removeAll(keepingCapacity: true)
        }
        lock.unlock()

        let rms = sqrt(sum / Float(frames))
        onLevel(max(0, min(1, (20 * log10(max(rms, 1e-6)) + 50) / 50)))
        if let chunk { onChunk(Self.wav(chunk)) }
    }

    /// The last partial chunk when recording stops.
    func flush() -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard Double(pending.count) > Self.sampleRate * 0.5 else { return nil }
        let data = Self.wav(pending)
        pending.removeAll()
        return data
    }

    /// Seconds of likely speech in a 16 kHz WAV, judged on the watch from loudness in 100 ms
    /// windows against the piece's own noise floor. Used to skip sending silence anywhere.
    static func speechSeconds(in wav: Data) -> Double {
        guard wav.count > 44 else { return 0 }
        let window = Int(sampleRate / 10)
        let levels: [Float] = wav.dropFirst(44).withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            return stride(from: 0, to: samples.count - window, by: window).map { start in
                var sum: Float = 0
                for i in start..<(start + window) { let v = Float(samples[i]) / Float(Int16.max); sum += v * v }
                return 20 * log10(max(sqrt(sum / Float(window)), 1e-6))
            }
        }
        guard !levels.isEmpty else { return 0 }
        let floor = levels.sorted()[levels.count / 5] // quietest fifth ≈ room noise
        let loud = levels.filter { $0 > max(floor + 10, -45) }.count
        return Double(loud) / 10
    }

    static func wav(_ samples: [Int16]) -> Data {
        var data = Data()
        func put<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes).littleEndian)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put(UInt32(16).littleEndian)
        put(UInt16(1).littleEndian); put(UInt16(1).littleEndian)
        put(UInt32(sampleRate).littleEndian); put(UInt32(sampleRate * 2).littleEndian)
        put(UInt16(2).littleEndian); put(UInt16(16).littleEndian)
        data.append(contentsOf: Array("data".utf8)); put(bytes.littleEndian)
        samples.withUnsafeBufferPointer { data.append(Data(buffer: $0)) }
        return data
    }
}

/// Records a meeting and transcribes it in 30-second pieces as it goes.
@Observable final class MeetingRecorder {
    enum State: Equatable { case idle, recording, paused, finishing }

    private(set) var state = State.idle
    private(set) var level: Float = 0
    private(set) var meeting = Meeting()
    private(set) var error: String?
    /// Seconds recorded so far, not counting pauses.
    func elapsed(at now: Date) -> TimeInterval {
        accumulated + (state == .recording ? now.timeIntervalSince(resumedAt ?? now) : 0)
    }

    private let engine = AVAudioEngine()
    private var chunker: AudioChunker?
    private var accumulated: TimeInterval = 0
    private var resumedAt: Date?
    private var queue: AsyncStream<(Int, Data)>.Continuation?
    private var worker: Task<Void, Never>?
    private var nextIndex = 0
    private var language = MeetingLanguage.hinglish
    private var apiKey = ""
    private var model = NIMModel.find(NIMModel.defaultID)

    func start(language: MeetingLanguage, model: NIMModel, apiKey: String) async {
        guard state == .idle else { return }
        error = nil
        self.language = language
        self.model = model
        self.apiKey = apiKey
        meeting = Meeting()
        meeting.audioFile = "\(meeting.id.uuidString).caf"
        accumulated = 0
        nextIndex = 0
        do {
            guard await AVAudioApplication.requestRecordPermission() else {
                throw ToolError(message: "Microphone access is off for Nemo.")
            }
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .default)
            try session.setActive(true)

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            let chunker = try AudioChunker(input: format, audioURL: meeting.audioURL,
                onChunk: { [weak self] wav in Task { @MainActor in self?.enqueue(wav) } },
                onLevel: { [weak self] level in Task { @MainActor in self?.level = level } })
            self.chunker = chunker
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in chunker.append(buffer) }
            try engine.start()

            let (stream, continuation) = AsyncStream<(Int, Data)>.makeStream()
            queue = continuation
            worker = Task { [weak self] in
                for await (index, wav) in stream { await self?.transcribe(index, wav) }
            }
            resumedAt = .now
            state = .recording
            MeetingStore.saveInProgress(meeting)
            WKInterfaceDevice.current().play(.start)
        } catch {
            teardown()
            self.error = error.localizedDescription
            WKInterfaceDevice.current().play(.failure)
        }
    }

    func pause() {
        guard state == .recording else { return }
        engine.pause()
        accumulated = elapsed(at: .now)
        resumedAt = nil
        state = .paused
        WKInterfaceDevice.current().play(.stop)
    }

    func resume() {
        guard state == .paused else { return }
        try? engine.start()
        resumedAt = .now
        state = .recording
        WKInterfaceDevice.current().play(.start)
    }

    /// Stops, finishes transcribing what's left (up to 20 s; the rest is retried later), and returns the meeting.
    func stop() async -> Meeting {
        guard state == .recording || state == .paused else { return meeting }
        meeting.duration = elapsed(at: .now)
        state = .finishing
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let last = chunker?.flush() { enqueue(last) }
        chunker = nil // closes the audio file
        queue?.finish()
        let finishing = worker
        _ = await withTaskGroup(of: Void.self) { group in
            group.addTask { await finishing?.value }
            group.addTask { try? await Task.sleep(for: .seconds(20)) }
            await group.next()
            group.cancelAll()
        }
        for i in meeting.segments.indices where meeting.segments[i].text == nil { meeting.segments[i].failed = true }
        teardown()
        MeetingStore.saveInProgress(nil)
        WKInterfaceDevice.current().play(.success)
        return meeting
    }

    private func teardown() {
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        chunker = nil
        queue = nil
        worker = nil
        resumedAt = nil
        level = 0
        state = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func enqueue(_ wav: Data) {
        let index = nextIndex
        nextIndex += 1
        let start = Double(index) * AudioChunker.chunkSeconds
        meeting.duration = elapsed(at: .now)
        // Under half a second of speech: it's silence, so don't send it anywhere.
        guard AudioChunker.speechSeconds(in: wav) >= 0.5 else {
            meeting.segments.append(.init(index: index, start: start, text: ""))
            MeetingStore.saveInProgress(meeting)
            return
        }
        meeting.segments.append(.init(index: index, start: start))
        try? wav.write(to: MeetingStore.chunkURL(meeting.id, index)) // kept until transcribed, for retries
        MeetingStore.saveInProgress(meeting)
        queue?.yield((index, wav))
    }

    private func transcribe(_ index: Int, _ wav: Data) async {
        if let text = await Self.transcribeChunk(wav, language: language, model: model, apiKey: apiKey),
           let i = meeting.segments.firstIndex(where: { $0.index == index }) {
            meeting.segments[i].text = text
            try? FileManager.default.removeItem(at: MeetingStore.chunkURL(meeting.id, index))
            if state == .recording || state == .paused { MeetingStore.saveInProgress(meeting) }
        }
    }

    /// One chunk, with retries when NVIDIA's speech model is busy. Silence counts as done ("").
    nonisolated static func transcribeChunk(_ wav: Data, language: MeetingLanguage, model: NIMModel,
                                            apiKey: String) async -> String? {
        var text: String?
        let localReady = await MainActor.run { OnDeviceSpeech.shared.isReady }
        // English meetings: on the watch. Hindi / mixed: NVIDIA (much more accurate).
        if language == .english, localReady,
           let heard = try? await OnDeviceSpeech.shared.transcribe(wav: wav, language: "en") {
            return heard
        }
        for attempt in 0..<4 {
            do {
                text = try await NIMClient.transcribe(wav: wav, instruction: language.transcribeInstruction, apiKey: apiKey)
                break
            } catch NIMError.notHeard {
                return ""
            } catch {
                try? await Task.sleep(for: .seconds(2 * Double(attempt + 1)))
            }
        }
        guard let text else {
            // NVIDIA unreachable after retries: a rough on-watch transcript beats a gap.
            if localReady, let heard = try? await OnDeviceSpeech.shared.transcribe(wav: wav, language: language.whisperCode),
               !heard.isEmpty { return heard + " (offline, rough)" }
            return nil
        }
        guard language == .devanagari else { return text }
        // If the rewrite fails, keep the Roman transcript rather than lose the piece.
        return (try? await NIMClient.complete(system: MeetingLanguage.devanagariSystem, user: text,
                                              examples: MeetingLanguage.devanagariExamples,
                                              preferred: model, apiKey: apiKey, maxTokens: 600)) ?? text
    }
}
