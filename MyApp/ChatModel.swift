import SwiftUI
import WatchKit
import WidgetKit

@Observable final class ChatModel {
    /// Shared so Siri, widgets and controls can reach the running app.
    static let shared = ChatModel()

    enum Phase: Equatable { case idle, listening, transcribing, waiting, streaming }

    var messages: [ChatMessage] = []
    var phase = Phase.idle
    var error: String?
    var apiKey = KeyStore.load().isEmpty ? Secrets.nvidiaAPIKey : KeyStore.load() { didSet { KeyStore.save(apiKey) } }
    var modelID = ChatModel.savedModelID() {
        didSet { UserDefaults.standard.set(modelID, forKey: "model") }
    }

    /// Your saved model. Once, moves anyone still on the old default (Nemotron 3 Super, which
    /// started returning 404s) to the new default, GPT-OSS; a choice made after that sticks.
    private static func savedModelID() -> String {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "model.defaultGPTOSS") {
            defaults.set(true, forKey: "model.defaultGPTOSS")
            if defaults.string(forKey: "model") == "nvidia/nemotron-3-super-120b-a12b" {
                defaults.set(NIMModel.defaultID, forKey: "model")
            }
        }
        return defaults.string(forKey: "model") ?? NIMModel.defaultID
    }

    private static func savedSpeakReplies() -> Bool {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "speak.defaultOff") {
            defaults.set(true, forKey: "speak.defaultOff")
            defaults.set(false, forKey: "speak")
        }
        return defaults.object(forKey: "speak") as? Bool ?? false
    }
    /// Off by default: answers show as text. A one-time switch turns off any earlier "on" too;
    /// turning it back on in Settings sticks.
    var speakReplies = ChatModel.savedSpeakReplies() {
        didSet { UserDefaults.standard.set(speakReplies, forKey: "speak"); if !speakReplies { speaker.stop() } }
    }
    /// Alexa-style: record and send by itself when you stop talking. Off = system input sheet.
    var autoSend = UserDefaults.standard.object(forKey: "autoSend") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSend, forKey: "autoSend") }
    }
    /// After a spoken answer, listen a few seconds for a follow-up, like a conversation.
    var followUp = UserDefaults.standard.object(forKey: "followUp") as? Bool ?? true {
        didSet { UserDefaults.standard.set(followUp, forKey: "followUp") }
    }
    var language = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .english {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: "language")
            speaker.languageCode = language.voiceCode
        }
    }
    /// Let the model use Health, Calendar, weather, places, Wikipedia and timers.
    var useTools = UserDefaults.standard.object(forKey: "useTools") as? Bool ?? true {
        didSet { UserDefaults.standard.set(useTools, forKey: "useTools") }
    }
    /// Remember lasting facts you share and use them in answers.
    var memoryOn = UserDefaults.standard.object(forKey: "memoryOn") as? Bool ?? true {
        didSet { UserDefaults.standard.set(memoryOn, forKey: "memoryOn") }
    }
    private(set) var memories: [Memory] = MemoryStore.load()
    /// What a running tool is doing ("Checking Health…"), shown in the status row.
    private(set) var toolStatus: String?
    var speechSpeed = SpeechSpeed(rawValue: UserDefaults.standard.string(forKey: "speechSpeed") ?? "") ?? .normal {
        didSet {
            UserDefaults.standard.set(speechSpeed.rawValue, forKey: "speechSpeed")
            speaker.rate = speechSpeed.rate
        }
    }
    let speaker = Speaker()
    let recorder = Recorder()
    let connectivity = Connectivity()
    var isOnline: Bool { connectivity.isOnline }
    /// Set by Siri, a complication or the control; the main screen starts listening and clears it.
    var askRequested = false
    /// The quick prompt chosen for the next question.
    var pendingPrompt: QuickPrompt?
    /// True while listening for a follow-up (quiet, shorter timeout, no error if you say nothing).
    private(set) var isFollowUp = false

    private(set) var history: [Conversation] = HistoryStore.load()

    // Meetings
    var meetingLanguage = MeetingLanguage(rawValue: UserDefaults.standard.string(forKey: "meetingLanguage") ?? "") ?? .hinglish {
        didSet { UserDefaults.standard.set(meetingLanguage.rawValue, forKey: "meetingLanguage") }
    }
    var notesLanguage = NotesLanguage(rawValue: UserDefaults.standard.string(forKey: "notesLanguage") ?? "") ?? .english {
        didSet { UserDefaults.standard.set(notesLanguage.rawValue, forKey: "notesLanguage") }
    }
    let meetingRecorder = MeetingRecorder()
    /// The recorder screen is up (asked for, or a recording is running).
    var showMeetingRecorder = false
    private(set) var meetings: [Meeting] = MeetingStore.load()
    /// Meetings whose notes are being written right now.
    private(set) var writingNotes: Set<UUID> = []
    /// Screens pushed on the main navigation stack (meeting list and detail).
    var path = NavigationPath()
    /// A meeting the next question is about ("Ask About It").
    private var pendingContext: (title: String, text: String)?
    private var conversationID: UUID?
    private var task: Task<Void, Never>?
    private var failedQuestion: (text: String, prompt: QuickPrompt?, byVoice: Bool)?
    /// When a question failed for want of network: retried once when you come back to Nemo.
    private var networkFailureAt: Date?

    var hasKey: Bool { !apiKey.isEmpty }
    /// Your chosen model in Settings.
    var model: NIMModel { NIMModel.find(modelID) }
    /// The model actually answering: a stand-in while your default rests after being overloaded.
    private(set) var activeModel: NIMModel?
    var displayModel: NIMModel { activeModel ?? NIMModel.fallbackOrder(preferred: model)[0] }
    var isBusy: Bool { phase != .idle || speaker.isSpeaking }
    var canRetry: Bool { failedQuestion != nil && phase == .idle }

    init() {
        Task { await OnDeviceSpeech.shared.prepare() }
        // A meeting cut off by watchOS closing Nemo: keep what was recorded.
        if let interrupted = MeetingStore.takeInterrupted() {
            meetings.insert(interrupted, at: 0)
            MeetingStore.save(meetings)
        }
        MeetingStore.removeOrphans(keeping: meetings)
        // Finish anything left half-done (a crash, power-off or update mid-way): transcribe the
        // missing pieces, then write notes. Runs every launch until it succeeds.
        let unfinished = meetings.filter { $0.notes == nil && !$0.notesFailed }.map(\.id)
        if !unfinished.isEmpty {
            Task { for id in unfinished { await self.retryMissing(id) } }
        }
        NotificationCenter.default.addObserver(forName: MemoryStore.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.memories = MemoryStore.load() }
        }
        speaker.languageCode = language.voiceCode
        speaker.rate = speechSpeed.rate
        recorder.onAutoStop = { [weak self] reason in
            guard let self, phase == .listening else { return }
            if reason == .noSpeech {
                recorder.cancel()
                phase = .idle
                // Silence after an answer just means "no follow-up", not an error.
                if isFollowUp { isFollowUp = false } else { fail(NIMError.notHeard) }
            } else {
                sendRecording()
            }
        }
    }

    // MARK: Voice (Auto-Send)

    func startListening(followUp: Bool = false) {
        let prompt = pendingPrompt
        cancel()
        pendingPrompt = prompt
        error = nil
        clearFailedQuestion()
        isFollowUp = followUp
        recorder.noSpeechTimeout = followUp ? 5 : 6
        recorder.minSpeech = followUp ? 0.5 : 0.35
        recorder.speechMargin = followUp ? 7 : 6
        phase = .listening
        WKInterfaceDevice.current().play(followUp ? .click : .start)
        Task {
            do {
                try await recorder.start()
            } catch {
                phase = .idle
                fail(error)
            }
        }
    }

    /// Ends the recording (on silence, or a tap to send early), transcribes it, then asks.
    func sendRecording() {
        guard phase == .listening else { return }
        let wasFollowUp = isFollowUp
        isFollowUp = false
        WKInterfaceDevice.current().play(.click)
        guard let wav = recorder.stop() else {
            phase = .idle
            if !wasFollowUp { fail(NIMError.notHeard) }
            return
        }
        phase = .transcribing
        task = Task {
            do {
                let text = try await transcribeQuestion(wav)
                try Task.checkCancellation()
                phase = .idle
                ask(text, haptic: false, byVoice: true)
            } catch is CancellationError {
            } catch where (error as? URLError)?.code == .cancelled {
            } catch NIMError.notHeard where wasFollowUp {
                phase = .idle // only noise after an answer: no follow-up, no error
            } catch {
                phase = .idle
                fail(connectivity.noteFailure(error) ? NIMError.offline : error)
            }
        }
    }

    /// English: on the watch (Whisper on the Neural Engine), NVIDIA only if that isn't ready.
    /// Hindi and Hinglish: NVIDIA, which is far more accurate; the watch model is the offline fallback.
    private func transcribeQuestion(_ wav: Data) async throws -> String {
        let speech = OnDeviceSpeech.shared
        func local() async -> String? {
            guard speech.isReady, let text = try? await speech.transcribe(wav: wav, language: language.whisperCode),
                  text.unicodeScalars.filter({ CharacterSet.letters.contains($0) }).count >= 2 else { return nil }
            return text
        }
        if language == .english, let text = await local() { return text }
        do {
            let text = try await NIMClient.transcribe(wav: wav, language: language, apiKey: apiKey)
            connectivity.succeeded()
            return text
        } catch let error as URLError where connectivity.noteFailure(error) || error.code == .timedOut {
            if let text = await local() { return text } // offline: a rough on-watch transcript beats none
            throw error
        } catch let error as NIMError {
            // NVIDIA's speech model busy, rate-limited or gone: the watch's transcript beats an error.
            switch error {
            case .missingKey, .badKey, .notHeard: throw error
            default:
                if let text = await local() { return text }
                throw error
            }
        }
    }

    /// Switch from listening to typing: WatchKit's full input screen (keyboard, Scribble,
    /// dictation). The language-aware variant never jumps straight to dictation.
    func typeInstead() {
        let prompt = pendingPrompt
        cancel()
        pendingPrompt = prompt
        guard let controller = WKApplication.shared().visibleInterfaceController else { return }
        controller.presentTextInputControllerWithSuggestions(forLanguage: { _ in nil }, allowedInputMode: .plain) { [weak self] results in
            guard let text = results?.first as? String else { return }
            Task { @MainActor in self?.ask(text) }
        }
    }

    private func fail(_ error: Error) {
        self.error = error.localizedDescription
        WKInterfaceDevice.current().play(.failure)
    }

    // MARK: Asking

    func ask(_ question: String, haptic: Bool = true, byVoice: Bool = false) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty else { return }
        let prompt = pendingPrompt
        cancel()
        pendingPrompt = nil
        error = nil
        clearFailedQuestion()
        UsageMeter.add(questions: 1)
        // Haptics only at moments that matter: sent, answer arriving, failure.
        if haptic { WKInterfaceDevice.current().play(.click) }
        let context = pendingContext
        pendingContext = nil
        messages.append(ChatMessage(role: .user, text: question, prompt: prompt,
                                    context: context?.text, contextTitle: context?.title))

        // On the watch first: time, date, battery, timers, maths, remember/forget.
        if prompt == nil && context == nil {
            let index = messages.count
            phase = .waiting
            task = Task {
                if let local = await LocalAnswers.answer(question, language: language, memoryOn: memoryOn) {
                    messages.append(ChatMessage(role: .assistant, text: local.text, onDevice: true))
                    if speakReplies && byVoice { speaker.speak(local.text) } else { WKInterfaceDevice.current().play(.success) }
                    saveConversation()
                    NemoShared.saveLast(question: question, answer: local.text)
                    WidgetCenter.shared.reloadAllTimelines()
                    phase = .idle
                    if byVoice && autoSend && followUp { await listenForFollowUp() }
                } else if !Task.isCancelled {
                    _ = index
                    askModel(question, prompt: prompt, byVoice: byVoice)
                }
            }
            return
        }
        askModel(question, prompt: prompt, byVoice: byVoice)
    }

    /// Sends the question (already in `messages`) to NVIDIA and streams the answer.
    private func askModel(_ question: String, prompt: QuickPrompt?, byVoice: Bool) {
        let sent = messages
        messages.append(ChatMessage(role: .assistant, text: ""))
        let index = messages.count - 1
        phase = .waiting
        // Typed or Scribbled questions get a quiet answer: you're reading, not listening.
        let speak = speakReplies && byVoice

        task = Task {
            do {
                // Try your model; if it's overloaded or missing before answering, rest it and move on.
                var lastError: Error = NIMError.overloaded
                var answered = false
                var timeouts = 0
                for candidate in NIMModel.fallbackOrder(preferred: model) {
                    activeModel = candidate
                    do {
                        let memoryTexts = memoryOn ? memories.map(\.text) : nil
                        let events = candidate.id == AppleModel.id
                            ? AppleModel.stream(messages: sent, language: language, useTools: useTools, memories: memoryTexts)
                            : NIMClient.stream(messages: sent, model: candidate, language: language,
                                               apiKey: apiKey, useTools: useTools, memories: memoryTexts)
                        for try await event in events {
                            switch event {
                            case .tool(let name):
                                toolStatus = Tools.status(for: name)
                            case .tokens(let count):
                                UsageMeter.add(tokens: count)
                            case .text(let delta):
                                toolStatus = nil
                                if phase == .waiting {
                                    phase = .streaming
                                    if !speak { WKInterfaceDevice.current().play(.directionUp) }
                                }
                                messages[index].text += delta
                                if speak { speaker.feed(delta) }
                            }
                        }
                        // An empty reply (e.g. a model that only "thought") is a failure: try the next.
                        guard !messages[index].text.isEmpty else {
                            ModelCooldown.rest(candidate)
                            continue
                        }
                        answered = true
                        connectivity.succeeded()
                        break
                    } catch NIMError.overloaded where messages[index].text.isEmpty {
                        ModelCooldown.rest(candidate)
                        lastError = NIMError.overloaded
                        toolStatus = nil
                        continue
                    } catch NIMError.modelUnavailable where messages[index].text.isEmpty {
                        ModelCooldown.rest(candidate, for: ModelCooldown.unavailableDuration)
                        lastError = NIMError.modelUnavailable
                        toolStatus = nil
                        continue
                    } catch NIMError.timedOut where messages[index].text.isEmpty {
                        // One silent model is busy; two in a row is the network, so stop there
                        // rather than resting every model and blaming NVIDIA.
                        toolStatus = nil
                        timeouts += 1
                        lastError = NIMError.timedOut
                        if timeouts >= 2 { break }
                        ModelCooldown.rest(candidate)
                        continue
                    }
                }
                if !ModelCooldown.isResting(model) { activeModel = nil }
                guard answered else { throw lastError }
                toolStatus = nil
                if speak { speaker.flush() }
                if messages[index].text.isEmpty { messages[index].text = "No answer came back." }
                // Silent: a tap on the wrist says the answer is ready.
                if !speak { WKInterfaceDevice.current().play(.success) }
                saveConversation()
                NemoShared.saveLast(question: question, answer: messages[index].text)
                WidgetCenter.shared.reloadAllTimelines()
                phase = .idle
                if byVoice && autoSend && followUp { await listenForFollowUp() }
            } catch is CancellationError {
            } catch where (error as? URLError)?.code == .cancelled {
            } catch {
                let offline = connectivity.noteFailure(error)
                self.error = (offline ? NIMError.offline : error).localizedDescription
                failedQuestion = (question, prompt, byVoice)
                if offline || (error as? NIMError).map({ if case .timedOut = $0 { true } else { false } }) == true {
                    networkFailureAt = .now
                }
                WKInterfaceDevice.current().play(.failure)
                // Keep the question on screen so you can see what failed; Retry sends it again.
                if messages[index].text.isEmpty { messages.remove(at: index) }
            }
            if phase == .waiting || phase == .streaming { phase = .idle }
        }
    }

    /// Waits for the answer to finish being read aloud, then listens briefly for more.
    private func listenForFollowUp() async {
        while speaker.isSpeaking {
            try? await Task.sleep(for: .milliseconds(200))
            if Task.isCancelled { return }
        }
        try? await Task.sleep(for: .milliseconds(300))
        // Muted the answer? Then you're reading, not talking: no follow-up listening.
        guard !Task.isCancelled, phase == .idle, !speaker.isPaused else { return }
        startListening(followUp: true)
    }

    /// Opens WatchKit's text input in dictation mode (no suggestions, plain text goes
    /// straight to the mic). Used when launched by voice, where the keyboard step is noise.
    func dictate() {
        guard let controller = WKApplication.shared().visibleInterfaceController else { return }
        controller.presentTextInputController(withSuggestions: nil, allowedInputMode: .plain) { [weak self] results in
            guard let text = results?.first as? String else { return }
            Task { @MainActor in self?.ask(text, byVoice: true) }
        }
    }

    func retry() {
        guard let failed = failedQuestion else { return }
        pendingPrompt = failed.prompt
        ask(failed.text, byVoice: failed.byVoice)
    }

    /// The failed question stays on screen until you retry or ask something else; then it goes,
    /// so the model never sees it as an unanswered turn.
    private func clearFailedQuestion() {
        if let failed = failedQuestion, let last = messages.last, last.role == .user, last.text == failed.text {
            messages.removeLast()
        }
        failedQuestion = nil
        networkFailureAt = nil
    }

    /// Back in Nemo after a question failed for want of network (within 15 minutes): try it again, once.
    func retryAfterNetworkFailure() {
        guard let failedAt = networkFailureAt, canRetry else { return }
        networkFailureAt = nil
        guard failedAt.timeIntervalSinceNow > -15 * 60 else { return }
        retry()
    }

    func cancel() {
        toolStatus = nil
        if recorder.isRecording { recorder.cancel() }
        task?.cancel()
        task = nil
        speaker.stop()
        phase = .idle
        isFollowUp = false
        pendingPrompt = nil
    }

    // MARK: Meetings

    func startMeeting() async {
        cancel()
        await meetingRecorder.start(language: meetingLanguage, model: model, apiKey: apiKey)
    }

    /// Stops recording, saves the meeting, opens it, and writes notes in the background.
    func stopMeeting() async {
        let meeting = await meetingRecorder.stop()
        guard meeting.duration > 1 else { return }
        meetings.insert(meeting, at: 0)
        MeetingStore.save(meetings)
        path.append(meeting.id)
        // Notes are written in the background; the meeting page shows "Writing notes…".
        // Waiting here kept the recorder up for up to a minute, so Stop looked broken.
        Task { await writeNotes(for: meeting.id) }
    }

    func meeting(_ id: UUID) -> Meeting? { meetings.first { $0.id == id } }

    func writeNotes(for id: UUID) async {
        guard let meeting = meeting(id), !writingNotes.contains(id) else { return }
        let transcript = meeting.transcript
        guard transcript.split(separator: " ").count >= 8 else {
            update(id) { $0.notes = "Too little was transcribed to write notes."; $0.title = $0.title ?? "Short recording" }
            return
        }
        writingNotes.insert(id)
        defer { writingNotes.remove(id) }
        let system = """
        You take meeting notes for someone reading them on an Apple Watch. From the transcript, write \
        plain text with no markdown symbols except "•" for bullets, in exactly this shape:
        Title: <four to six words>
        Summary
        <two or three sentences>
        Key points
        • <point>
        Decisions
        • <decision, or "None recorded">
        Action items
        • <task, with the owner's name if mentioned, or "None recorded">
        The transcript may mix Hindi and English; understand both. Be faithful to it; don't invent \
        names, numbers or decisions. Keep the headings exactly as above in English. Language for \
        everything else: \(notesLanguage.app.replyRule)
        """
        do {
            let reply = try await NIMClient.complete(system: system, user: "Transcript:\n\(transcript)",
                                                    preferred: model, apiKey: apiKey)
            var lines = reply.components(separatedBy: "\n")
            var title: String?
            if let first = lines.first, first.lowercased().hasPrefix("title:") {
                title = first.dropFirst(6).trimmingCharacters(in: .whitespaces)
                lines.removeFirst()
            }
            let notes = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            update(id) { $0.notes = notes; $0.title = title ?? $0.title; $0.notesFailed = false }
        } catch {
            update(id) { $0.notesFailed = true }
        }
    }

    /// Re-transcribes pieces that failed (NVIDIA busy), then rewrites the notes.
    func retryMissing(_ id: UUID) async {
        guard let meeting = meeting(id) else { return }
        for segment in meeting.segments where segment.text == nil {
            guard let wav = try? Data(contentsOf: MeetingStore.chunkURL(id, segment.index)) else { continue }
            let silent = AudioChunker.speechSeconds(in: wav) < 0.5
            if let text = silent ? "" : await MeetingRecorder.transcribeChunk(wav, language: meetingLanguage, model: model, apiKey: apiKey) {
                update(id) { m in
                    if let i = m.segments.firstIndex(where: { $0.index == segment.index }) {
                        m.segments[i].text = text; m.segments[i].failed = false
                    }
                }
                try? FileManager.default.removeItem(at: MeetingStore.chunkURL(id, segment.index))
            }
        }
        await writeNotes(for: id)
    }

    func deleteMeeting(_ id: UUID) {
        guard let meeting = meeting(id) else { return }
        try? FileManager.default.removeItem(at: meeting.audioURL)
        for segment in meeting.segments { try? FileManager.default.removeItem(at: MeetingStore.chunkURL(id, segment.index)) }
        meetings.removeAll { $0.id == id }
        MeetingStore.save(meetings)
    }

    /// Back to the main screen, listening, with the meeting attached to the next question.
    func askAbout(_ id: UUID) {
        guard let meeting = meeting(id) else { return }
        newChat()
        pendingContext = (meeting.displayTitle, "Notes:\n\(meeting.notes ?? "(none)")\n\nTranscript:\n\(meeting.transcript)")
        path = NavigationPath()
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if autoSend { startListening() } else { dictate() }
        }
    }

    var hasPendingContext: Bool { pendingContext != nil }
    func clearContext() { pendingContext = nil }
    var pendingContextTitle: String? { pendingContext?.title }

    private func update(_ id: UUID, _ change: (inout Meeting) -> Void) {
        guard let i = meetings.firstIndex(where: { $0.id == id }) else { return }
        change(&meetings[i])
        MeetingStore.save(meetings)
    }

    #if DEBUG
    /// UI tests only: an answer on screen, read aloud, without calling any model.
    func uitestShowAnswer(_ text: String) {
        newChat()
        messages = [ChatMessage(role: .user, text: "Test question"), ChatMessage(role: .assistant, text: text)]
        speaker.speak(text)
    }
    #endif

    // MARK: Memory

    func deleteMemory(_ memory: Memory) {
        memories.removeAll { $0.id == memory.id }
        MemoryStore.save(memories)
    }

    func forgetAll() {
        memories.removeAll()
        MemoryStore.save([])
    }

    // MARK: History

    func newChat() {
        cancel()
        pendingContext = nil
        messages.removeAll()
        conversationID = nil
        error = nil
        failedQuestion = nil
    }

    func open(_ conversation: Conversation) {
        cancel()
        messages = conversation.messages
        conversationID = conversation.id
        error = nil
        failedQuestion = nil
    }

    /// The Last Answer widget: back to the most recent chat, unless Nemo is mid-answer.
    func openLatest() {
        guard !isBusy, let latest = history.first else { return }
        path = NavigationPath()
        open(latest)
    }

    func delete(_ conversation: Conversation) {
        history.removeAll { $0.id == conversation.id }
        if conversationID == conversation.id { conversationID = nil }
        HistoryStore.save(history)
    }

    private func saveConversation() {
        let saved = messages.filter { !$0.text.isEmpty }
        guard !saved.isEmpty else { return }
        let id = conversationID ?? UUID()
        conversationID = id
        history.removeAll { $0.id == id }
        history.insert(Conversation(id: id, updated: .now, messages: saved), at: 0)
        HistoryStore.save(history)
    }
}
