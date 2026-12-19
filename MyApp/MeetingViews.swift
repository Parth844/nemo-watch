import AVFoundation
import SwiftUI

// MARK: - Entry card on the home screen

struct RecordMeetingCard: View {
    @Environment(ChatModel.self) private var chat

    var body: some View {
        Button { chat.showMeetingRecorder = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "record.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .frame(width: 28, height: 28)
                    .background(Color.red.opacity(0.2), in: .circle)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Record Meeting")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("Transcript and notes")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .disabled(!chat.hasKey)
        .accessibilityIdentifier("recordMeeting")
    }
}

// MARK: - Recording

struct MeetingRecorderView: View {
    @Environment(ChatModel.self) private var chat
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var starting = false
    /// Last touch; after 30 s of recording untouched the screen goes black (OLED pixels off).
    @State private var lastTouch = Date.now
    @Environment(\.isLuminanceReduced) private var wristDown
    @Environment(\.scenePhase) private var scenePhase

    private var started: Bool { starting || recorder.state != .idle }

    private var recorder: MeetingRecorder { chat.meetingRecorder }

    var body: some View {
        NavigationStack {
            Group {
                if !started {
                    intro
                } else if recorder.state == .finishing {
                    VStack(spacing: 8) {
                        ProgressView()
                        Text("Finishing transcript…").font(.footnote).foregroundStyle(.secondary)
                    }
                    .toolbar(.hidden, for: .navigationBar)
                    .interactiveDismissDisabled()
                } else {
                    recording
                }
            }
            .toolbar {
                if !started {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", systemImage: "xmark") { chat.showMeetingRecorder = false; dismiss() }
                    }
                }
            }
        }
    }

    /// Before starting: one clear action, and a nudge to get consent.
    private var intro: some View {
        ScrollView {
            VStack(spacing: 10) {
                Image(systemName: "waveform.badge.mic")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(.tint)
                Text("Record a Meeting")
                    .font(.headline)
                Text("Let everyone know you're recording.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if let error = recorder.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2).foregroundStyle(.orange)
                }
                Button {
                    starting = true
                    lastTouch = .now
                    Task {
                        await chat.startMeeting()
                        starting = false
                    }
                } label: {
                    Label("Start", systemImage: "record.circle")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .handGestureShortcut(.primaryAction)
                .accessibilityIdentifier("meetingStart")
            }
            .padding(.horizontal, 8)
        }
    }

    /// Status always in view: time, state and level up top, the newest words in the middle,
    /// Pause and Stop at the bottom. No scrolling while you're in a meeting.
    private var recording: some View {
        let heard = recorder.meeting.segments.compactMap(\.text).filter { !$0.isEmpty }
        let pending = recorder.meeting.segments.contains { $0.text == nil }
        return VStack(spacing: 6) {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 6) {
                    Circle()
                        .fill(recorder.state == .recording ? Color.red : Color.secondary)
                        .frame(width: 8, height: 8)
                    Text(Duration.seconds(recorder.elapsed(at: context.date)),
                         format: .time(pattern: .hourMinuteSecond))
                        .font(.title3.monospacedDigit().weight(.semibold))
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(recorder.state == .paused ? "Paused" : "Recording")
            }
            HStack(spacing: 6) {
                Text(recorder.state == .paused ? "Paused" : "Recording")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(recorder.state == .paused ? .secondary : Color.red)
                    .textCase(.uppercase)
                LevelBars(level: CGFloat(recorder.level), active: recorder.state == .recording && !reduceMotion)
                    .frame(height: 14)
            }

            // The latest words, so you can trust it's working without reading everything.
            Group {
                if let last = heard.last {
                    Text(last)
                        .lineLimit(3)
                        .truncationMode(.head)
                } else {
                    Text(pending ? "Transcribing…" : "Words appear in ~30 s")
                        .foregroundStyle(.tertiary)
                }
            }
            .font(.caption2)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.calm, value: heard.count)

            HStack(spacing: 6) {
                Button {
                    recorder.state == .paused ? recorder.resume() : recorder.pause()
                } label: {
                    Label(recorder.state == .paused ? "Resume" : "Pause",
                          systemImage: recorder.state == .paused ? "play.fill" : "pause.fill")
                        .labelStyle(.iconOnly)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("meetingPause")

                Button {
                    Task {
                        await chat.stopMeeting()
                        chat.showMeetingRecorder = false
                        dismiss()
                    }
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .handGestureShortcut(.primaryAction)
                .accessibilityIdentifier("meetingStop")
            }
        }
        .padding(.horizontal, 6)
        .scenePadding(.bottom)
        .simultaneousGesture(TapGesture().onEnded { lastTouch = .now })
        .overlay { Blackout(lastTouch: $lastTouch, recording: recorder.state == .recording, wristDown: wristDown) }
        // Coming back to Nemo (or raising the wrist) wakes the screen.
        .onChange(of: scenePhase) { _, phase in if phase == .active { lastTouch = .now } }
        .onChange(of: wristDown) { _, down in if !down { lastTouch = .now } }
        // While recording, Stop is the way out: no system close button that would hide a live recording.
        .toolbar(.hidden, for: .navigationBar)
        .interactiveDismissDisabled()
    }
}

/// After 30 s untouched (or wrist down), a black screen with a faint red dot: OLED pixels are
/// off, so it's nearly as good as turning the display off, which apps can't do. Tap to wake.
private struct Blackout: View {
    @Binding var lastTouch: Date
    let recording: Bool
    let wristDown: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let asleep = recording && (wristDown || context.date.timeIntervalSince(lastTouch) > 30)
            // Only in the view tree while asleep: an invisible layer would still swallow taps
            // meant for Pause and Stop.
            if asleep {
                ZStack {
                    Color.black
                    Circle()
                        .fill(Color.red.opacity(0.35))
                        .frame(width: 6, height: 6)
                }
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { lastTouch = .now }
                .transition(.opacity)
                .accessibilityElement()
                .accessibilityLabel("Recording. Screen dimmed.")
                .accessibilityHint("Tap to wake")
                .accessibilityAddTraits(.isButton)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: recording && (wristDown || Date.now.timeIntervalSince(lastTouch) > 30))
    }
}

/// A small live meter so you can see the watch is hearing the room.
private struct LevelBars: View {
    let level: CGFloat
    let active: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<9, id: \.self) { i in
                let shape = [0.35, 0.6, 0.85, 0.55, 1, 0.55, 0.85, 0.6, 0.35][i]
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: max(3, 18 * shape * (active ? 0.25 + level * 0.75 : 0.2)))
            }
        }
        .animation(.spring(response: 0.15, dampingFraction: 1), value: level)
        .accessibilityHidden(true)
    }
}

// MARK: - List

struct MeetingsListView: View {
    @Environment(ChatModel.self) private var chat

    var body: some View {
        List {
            ForEach(chat.meetings) { meeting in
                NavigationLink(value: meeting.id) {
                    MeetingRowLabel(meeting: meeting)
                }
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) { chat.deleteMeeting(meeting.id) }
                }
            }
        }
        .navigationTitle("Meetings")
        .overlay {
            if chat.meetings.isEmpty {
                ContentUnavailableView("No Meetings", systemImage: "waveform.badge.mic")
            }
        }
    }
}

struct MeetingRowLabel: View {
    let meeting: Meeting
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(meeting.displayTitle)
                .font(.caption.weight(.medium))
                .lineLimit(2)
            Text("\(meeting.date.formatted(.relative(presentation: .named))) · \(Duration.seconds(meeting.duration).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)))")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if meeting.recovered {
                Label("Recovered", systemImage: "arrow.uturn.backward.circle")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }
}

// MARK: - Detail

struct MeetingDetailView: View {
    @Environment(ChatModel.self) private var chat
    let id: UUID
    @State private var player: AVAudioPlayer?
    @State private var playing = false

    var body: some View {
        if let meeting = chat.meeting(id) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(meeting.displayTitle)
                            .font(.headline)
                        Text("\(meeting.date.formatted(date: .abbreviated, time: .shortened)) · \(Duration.seconds(meeting.duration).formatted(.time(pattern: .hourMinuteSecond)))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if meeting.recovered {
                            Label("Recovered after Nemo was closed", systemImage: "arrow.uturn.backward.circle")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }

                    actions(meeting)

                    notes(meeting)

                    NavigationLink {
                        TranscriptView(id: id)
                    } label: {
                        Label("Transcript", systemImage: "text.quote")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.roundedRectangle(radius: 14))
                }
                .padding(.horizontal, 6)
            }
            .navigationTitle("Meeting")
            .onDisappear { player?.stop(); playing = false }
        } else {
            ContentUnavailableView("Meeting Deleted", systemImage: "trash")
        }
    }

    private func actions(_ meeting: Meeting) -> some View {
        HStack(spacing: 6) {
            Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") { togglePlay(meeting) }
            ShareLink(item: shareText(meeting)) { Label("Share", systemImage: "square.and.arrow.up") }
            Button("Ask About It", systemImage: "bubble.left.and.text.bubble.right") { chat.askAbout(id) }
                .disabled(meeting.transcript.isEmpty)
        }
        .labelStyle(.iconOnly)
        .font(.footnote)
        .buttonStyle(.glass)
        .tint(.accentColor)
    }

    @ViewBuilder private func notes(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if chat.writingNotes.contains(id) {
                Label("Writing notes…", systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .symbolEffect(.pulse)
            } else if let notes = meeting.notes {
                NotesText(notes: notes)
            } else if meeting.notesFailed {
                Label("Couldn't write notes. NVIDIA may be busy.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2).foregroundStyle(.orange)
            }

            if meeting.missingSegments > 0 || meeting.notesFailed {
                Button {
                    Task { await chat.retryMissing(id) }
                } label: {
                    Label(meeting.missingSegments > 0 ? "Retry \(meeting.missingSegments) missing parts" : "Write Notes Again",
                          systemImage: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                }
                .buttonStyle(.glass)
                .disabled(chat.writingNotes.contains(id))
            }
        }
    }

    private func togglePlay(_ meeting: Meeting) {
        if playing { player?.pause(); playing = false; return }
        if player == nil {
            try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try? AVAudioSession.sharedInstance().setActive(true)
            player = try? AVAudioPlayer(contentsOf: meeting.audioURL)
        }
        playing = player?.play() ?? false
    }

    private func shareText(_ meeting: Meeting) -> String {
        """
        \(meeting.displayTitle)
        \(meeting.date.formatted(date: .abbreviated, time: .shortened))

        \(meeting.notes ?? "")

        Transcript
        \(meeting.transcript)
        """
    }
}

/// Notes with section headings picked out, so the shape reads at a glance.
private struct NotesText: View {
    let notes: String
    private let headings: Set<String> = ["summary", "key points", "decisions", "action items"]

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(notes.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty {
                    EmptyView()
                } else if headings.contains(line.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
                    Text(line.trimmingCharacters(in: .punctuationCharacters))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                        .textCase(.uppercase)
                        .padding(.top, 4)
                } else {
                    Text(line).font(.caption)
                }
            }
        }
    }
}

struct TranscriptView: View {
    @Environment(ChatModel.self) private var chat
    let id: UUID

    var body: some View {
        List {
            if let meeting = chat.meeting(id) {
                ForEach(meeting.segments) { segment in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(Duration.seconds(segment.start), format: .time(pattern: .minuteSecond))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tint)
                        if let text = segment.text {
                            Text(text.isEmpty ? "(silence)" : text)
                                .font(.caption)
                                .foregroundStyle(text.isEmpty ? .tertiary : .primary)
                        } else {
                            Text("Not transcribed yet")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
        }
        .navigationTitle("Transcript")
    }
}
