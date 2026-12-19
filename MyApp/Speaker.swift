import AVFoundation

/// Reads answers aloud sentence by sentence, so speech starts before the reply finishes streaming.
@Observable final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    private var synth = AVSpeechSynthesizer()
    private var buffer = ""
    private(set) var isSpeaking = false
    /// Muted mid-answer: the rest of the answer stays silent until read again from the start.
    private(set) var isPaused = false
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate
    /// Voice language, e.g. "en-US" or "hi-IN"; set from the Language setting.
    var languageCode = AVSpeechSynthesisVoice.currentLanguageCode()

    /// Utterances still to be spoken (to know when speech has really finished).
    private var inFlight: Set<ObjectIdentifier> = []

    override init() {
        super.init()
        synth.delegate = self
    }

    /// Feed streamed text; complete sentences are queued for speech.
    func feed(_ delta: String) {
        buffer += delta
        while let end = buffer.firstIndex(where: { ".!?।\n".contains($0) }) {
            let sentence = String(buffer[...end])
            buffer = String(buffer[buffer.index(after: end)...])
            enqueue(sentence)
        }
    }

    /// Speak whatever is left once the reply is complete.
    func flush() {
        enqueue(buffer)
        buffer = ""
    }

    /// Read `text` from the start.
    func speak(_ text: String) {
        stop()
        feed(text)
        flush()
    }

    func stop() {
        buffer = ""
        resetSynth()
        isSpeaking = false
        isPaused = false
    }

    /// Mute: stop talking; streamed sentences stay silent until read from the start.
    func pause() {
        guard isSpeaking else { return }
        isPaused = true
        isSpeaking = false
        resetSynth()
    }

    private func enqueue(_ raw: String) {
        let text = Self.plain(raw)
        guard !text.isEmpty else { return }
        if !isPaused { say(text) }
    }

    private func say(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .voicePrompt)
        try? AVAudioSession.sharedInstance().setActive(true)
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = rate
        utterance.voice = AVSpeechSynthesisVoice(language: languageCode)
        inFlight.insert(ObjectIdentifier(utterance))
        isSpeaking = true
        synth.speak(utterance)
    }

    /// A fresh synthesizer: stopping one can leave it dropping whatever is queued next.
    private func resetSynth() {
        synth.delegate = nil
        synth.stopSpeaking(at: .immediate)
        synth = AVSpeechSynthesizer()
        synth.delegate = self
        inFlight.removeAll()
    }

    /// Strips markdown the model may still emit so it isn't read out as symbols.
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: #"[*_`#>|]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in
            guard s === self.synth else { return } // a replaced synthesizer finishing up
            self.inFlight.remove(id)
            if self.inFlight.isEmpty {
                self.isSpeaking = false
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
}
