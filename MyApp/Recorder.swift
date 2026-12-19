import AVFoundation

/// Records the question as 16 kHz mono WAV and notices when you stop talking, so the
/// question sends itself (Alexa-style). watchOS has no on-device speech recognition for
/// apps, so transcription happens at NVIDIA.
@Observable final class Recorder: NSObject, AVAudioRecorderDelegate {
    enum RecorderError: LocalizedError {
        case denied
        var errorDescription: String? { "Microphone access is off. Turn it on in Settings › Privacy & Security › Microphone." }
    }

    enum Stop { case finishedSpeaking, noSpeech, timeLimit }

    static let maxDuration: TimeInterval = 30
    /// Quiet this long after speech means you're done.
    static let endSilence: TimeInterval = 1.2
    /// Give up if nothing is said for this long (shorter when listening for a follow-up).
    var noSpeechTimeout: TimeInterval = 6
    /// How much speech counts as "you said something", and how far above the room noise it
    /// must be. Stricter for follow-ups so a fan or a cough doesn't send a question.
    var minSpeech: TimeInterval = 0.35
    var speechMargin: Float = 6

    private(set) var isRecording = false
    /// 0…1 loudness, refreshed while recording, for the listening animation.
    private(set) var level: Float = 0
    /// Called when recording should end without a tap.
    var onAutoStop: ((Stop) -> Void)?

    private var recorder: AVAudioRecorder?
    private var meterTask: Task<Void, Never>?
    private let url = FileManager.default.temporaryDirectory.appending(path: "question.wav")

    func start() async throws {
        guard await AVAudioApplication.requestRecordPermission() else { throw RecorderError.denied }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)

        let recorder = try AVAudioRecorder(url: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ])
        recorder.delegate = self
        recorder.isMeteringEnabled = true
        recorder.record(forDuration: Self.maxDuration)
        self.recorder = recorder
        isRecording = true
        meterTask = Task { [weak self] in await self?.watchLevels() }
    }

    /// End-of-speech detection from the input level. The noise floor keeps adapting while
    /// you're quiet, so it works in a quiet room or on a noisy street. Two thresholds
    /// (hysteresis) stop it flickering between "talking" and "quiet" mid-sentence.
    private func watchLevels() async {
        let start = Date.now
        var floor: Float?
        var calibration: [Float] = []
        var speech = 0.0             // seconds of speech heard in total
        var quietSince: Date?
        while !Task.isCancelled, let recorder {
            recorder.updateMeters()
            let db = recorder.averagePower(forChannel: 0)
            level = max(0, min(1, (db + 50) / 50))
            let now = Date.now
            let elapsed = now.timeIntervalSince(start)

            if let noise = floor {
                let loud = db > noise + speechMargin
                let quiet = db < noise + 3
                if loud {
                    speech += 0.05
                    quietSince = nil
                } else if quiet {
                    quietSince = quietSince ?? now
                    floor = noise * 0.95 + db * 0.05
                }
                let heardSpeech = speech >= minSpeech
                if heardSpeech, let since = quietSince, now.timeIntervalSince(since) >= Self.endSilence {
                    onAutoStop?(.finishedSpeaking); return
                }
                if !heardSpeech && elapsed >= noSpeechTimeout { onAutoStop?(.noSpeech); return }
            } else {
                calibration.append(db)
                if elapsed >= 0.3 {
                    // Median of the first moments: ignores the click of the mic starting.
                    floor = calibration.sorted()[calibration.count / 2]
                }
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Stops and returns the recording, or nil if nothing usable was captured.
    func stop() -> Data? {
        guard let recorder else { return nil }
        recorder.delegate = nil
        recorder.stop()
        teardown()
        let data = try? Data(contentsOf: url)
        try? FileManager.default.removeItem(at: url)
        return (data?.count ?? 0) > 8_000 ? data : nil // ~0.25 s of audio
    }

    func cancel() {
        recorder?.delegate = nil
        recorder?.stop()
        recorder?.deleteRecording()
        teardown()
    }

    private func teardown() {
        meterTask?.cancel()
        meterTask = nil
        recorder = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioRecorderDidFinishRecording(_ r: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor in self.onAutoStop?(.timeLimit) }
    }
}
