import SwiftUI

/// Critically damped spring (no overshoot): nothing here is flicked, so nothing should bounce.
extension Animation {
    static let calm = Animation.spring(response: 0.35, dampingFraction: 1)
}

struct ContentView: View {
    @Environment(ChatModel.self) private var chat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showSettings = false

    /// Showing a conversation (or its error) rather than the home screen.
    private var inConversation: Bool {
        !(chat.messages.isEmpty && chat.error == nil && chat.phase == .idle)
    }

    var body: some View {
        @Bindable var chat = chat
        NavigationStack(path: $chat.path) {
            Group {
                if chat.phase == .listening {
                    ListeningView()
                        .transition(.opacity)
                } else if chat.messages.isEmpty && chat.error == nil && chat.phase == .idle {
                    EmptyState()
                } else {
                    ConversationView()
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .calm, value: chat.messages.isEmpty)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .calm, value: chat.phase == .listening)
            .navigationTitle(chat.phase == .listening ? "" : chat.displayModel.short)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if chat.phase == .listening {
                        EmptyView()
                    } else if inConversation {
                        // Every screen needs a way out: back to the home screen. The chat is
                        // already saved under Recent, so nothing is lost.
                        Button("Back", systemImage: "chevron.backward") { chat.newChat() }
                            .accessibilityHint("Returns to the home screen. This chat stays in Recent.")
                    } else {
                        Button("Settings", systemImage: "gearshape") { showSettings = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if chat.phase == .listening {
                        Button("Cancel", systemImage: "xmark") { chat.cancel(); chat.clearContext() }
                    } else if chat.isBusy {
                        Button("Stop", systemImage: "stop.fill", role: .destructive) { chat.cancel() }
                            .tint(.red)
                            .handGestureShortcut(.primaryAction)
                    }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .navigationDestination(for: UUID.self) { MeetingDetailView(id: $0) }
            // At the root, driven by recording state: leave Nemo mid-meeting, come back to the recorder.
            .fullScreenCover(isPresented: Binding(
                get: { chat.showMeetingRecorder || chat.meetingRecorder.state != .idle },
                set: { if !$0 { chat.showMeetingRecorder = false } })) {
                MeetingRecorderView()
            }
            .onAppear { if !chat.hasKey { showSettings = true } }
            .onChange(of: chat.askRequested, initial: true) { _, requested in
                guard requested else { return }
                chat.askRequested = false
                guard chat.hasKey else { return }
                showSettings = false
                Task {
                    // Let the app finish coming to the foreground before presenting input.
                    try? await Task.sleep(for: .milliseconds(400))
                    if chat.autoSend { chat.startListening() } else { chat.dictate() }
                }
            }
        }
    }
}

// MARK: - Empty state

/// The first screen fills the display; turn the Digital Crown for quick prompts and recent chats.
private struct EmptyState: View {
    @Environment(ChatModel.self) private var chat

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Spacer(minLength: 0)
                Image(systemName: "waveform")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.tint)
                    .symbolEffect(.variableColor.iterative, options: .repeat(2))
                VStack(spacing: 2) {
                    Text("Ask anything")
                        .font(.headline)
                    if chat.isOnline {
                        Text("Tap Ask or double-tap")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Label("No connection", systemImage: "wifi.slash")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 0)
                AskField()
                Image(systemName: "chevron.compact.down")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.bottom, 10)
            .containerRelativeFrame(.vertical)

            VStack(alignment: .leading, spacing: 6) {
                Color.clear.frame(height: 8) // keeps "Quick Prompts" from peeking half-cut under the fold
                SectionTitle("Quick Prompts")
                RecordMeetingCard()
                PasteChip()
                // Same tiles as the voice prompts below: icon over a short title.
                HStack(spacing: 6) {
                    NavigationLink {
                        BrowserView()
                            .environment(BrowserStore.shared)
                    } label: {
                        ToolTileLabel(title: "Browser", icon: "globe")
                    }
                    NavigationLink {
                        CodeHomeView()
                    } label: {
                        ToolTileLabel(title: "Code", icon: "chevron.left.forwardslash.chevron.right")
                    }
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.roundedRectangle(radius: 14))
                .tint(.accentColor)
                // Voice prompts as a 2×2 grid: one glance, one tight group, less scrolling.
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                    ForEach(QuickPrompt.allCases) { prompt in
                        PromptChip(prompt: prompt)
                    }
                }

                if !chat.meetings.isEmpty {
                    SectionTitle("Meetings")
                        .padding(.top, 8)
                    ForEach(chat.meetings.prefix(2)) { meeting in
                        NavigationLink(value: meeting.id) {
                            MeetingRowLabel(meeting: meeting)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.roundedRectangle(radius: 14))
                        .controlSize(.small)
                    }
                    if chat.meetings.count > 2 {
                        NavigationLink {
                            MeetingsListView()
                        } label: {
                            Label("All Meetings", systemImage: "list.bullet")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }

                if !chat.history.isEmpty {
                    SectionTitle("Recent")
                        .padding(.top, 8)
                    ForEach(chat.history.prefix(3)) { conversation in
                        HistoryRow(conversation: conversation)
                    }
                    NavigationLink {
                        HistoryView()
                    } label: {
                        Label("All Chats", systemImage: "clock.arrow.circlepath")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 8)
    }
}

private struct SectionTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.leading, 4)
    }
}

/// A quick prompt starts listening (or opens the keyboard) with an instruction attached.
/// Matches PromptChip's label so Browser and Code sit in the same family.
private struct ToolTileLabel: View {
    let title: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .multilineTextAlignment(.leading)
    }
}

private struct PromptChip: View {
    @Environment(ChatModel.self) private var chat
    let prompt: QuickPrompt

    var body: some View {
        Group {
            if chat.autoSend {
                Button {
                    chat.pendingPrompt = prompt
                    chat.startListening()
                } label: { label }
            } else {
                TextFieldLink(prompt: Text(prompt.title)) { label } onSubmit: { text in
                    chat.pendingPrompt = prompt
                    chat.ask(text, byVoice: true)
                }
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.roundedRectangle(radius: 14)) // tiles, not pills: capsules read too round here
        .tint(.accentColor)
        .disabled(!chat.hasKey)
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: prompt.icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
            Text(prompt.shortTitle)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7) // larger text sizes: shrink a little rather than truncate
        }
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .multilineTextAlignment(.leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(prompt.title)
    }
}

/// The watch has no clipboard, but opening a text field puts an "Apple Watch Keyboard"
/// notification on the paired iPhone, where you can paste copied text.
private struct PasteChip: View {
    @Environment(ChatModel.self) private var chat

    var body: some View {
        TextFieldLink(prompt: Text("Paste from iPhone")) {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tint)
                    .frame(width: 28, height: 28)
                    .background(Color.accentColor.opacity(0.22), in: .circle)
                VStack(alignment: .leading, spacing: 0) {
                    Text("Paste Text")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text("Summarise from iPhone")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .multilineTextAlignment(.leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Paste text to summarise")
            .accessibilityHint("Opens text entry. Paste on your iPhone's Apple Watch Keyboard notification.")
        } onSubmit: { text in
            chat.pendingPrompt = .summarise
            chat.ask(text)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .tint(.accentColor)
        .disabled(!chat.hasKey)
    }
}

private struct HistoryRow: View {
    @Environment(ChatModel.self) private var chat
    let conversation: Conversation

    var body: some View {
        Button {
            chat.open(conversation)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(conversation.title)
                    .font(.caption.weight(.medium))
                    .lineLimit(2)
                Text(conversation.updated, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .controlSize(.small)
    }
}

/// Every saved chat; swipe left to delete.
private struct HistoryView: View {
    @Environment(ChatModel.self) private var chat
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(chat.history) { conversation in
                Button {
                    chat.open(conversation)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(conversation.title)
                            .font(.footnote)
                            .lineLimit(2)
                        Text(conversation.updated, format: .relative(presentation: .named))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) { chat.delete(conversation) }
                }
            }
        }
        .navigationTitle("Chats")
        .overlay {
            if chat.history.isEmpty {
                ContentUnavailableView("No Chats Yet", systemImage: "clock")
            }
        }
    }
}

// MARK: - Conversation

private struct ConversationView: View {
    @Environment(ChatModel.self) private var chat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(chat.messages) { message in
                    if !message.text.isEmpty {
                        MessageRow(message: message)
                            .transition(insertion)
                    }
                }
                StatusRow()
                if chat.phase == .idle {
                    AskField()
                        .padding(.top, 6)
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 4)
            // Structural changes spring in; streamed text updates are left un-animated so
            // the answer tracks the stream 1:1 instead of lagging behind it.
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .calm, value: chat.messages.count)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .calm, value: chat.phase)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .calm, value: chat.error)
        }
        .defaultScrollAnchor(.bottom)
    }

    /// New messages rise from where the ask field sits, so they appear to come from it.
    private var insertion: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12))
    }
}

private struct MessageRow: View {
    @Environment(ChatModel.self) private var chat
    let message: ChatMessage

    var body: some View {
        switch message.role {
        case .user:
            VStack(alignment: .leading, spacing: 2) {
                if let title = message.contextTitle {
                    Label(title, systemImage: "waveform.badge.mic")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                        .lineLimit(1)
                }
                if let prompt = message.prompt {
                    Label(prompt.title, systemImage: prompt.icon)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tint)
                }
                Text(message.text)
                    .lineLimit(8) // pasted articles stay readable; the full text still goes to the model
            }
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                // Tinted rather than solid: white on NVIDIA green fails contrast.
                .background(Color.accentColor.opacity(0.28), in: .rect(cornerRadius: 16, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 20)
        case .assistant:
            Button {
                chat.speaker.speak(message.text)
            } label: {
                Text(message.text)
                    .font(.footnote)
                    .lineSpacing(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(PressableStyle())
            .accessibilityHint("Reads the answer aloud")

            if message.onDevice {
                Label("On watch", systemImage: "applewatch")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Answered on the watch, no internet used")
            }

            if message.id == chat.messages.last?.id, !message.text.isEmpty {
                AnswerActions(text: message.text)
            }
        }
    }
}

/// Under the latest answer. Share: Messages or Mail to yourself
/// puts it on your iPhone (a watch-only app has no direct line to the phone).
private struct AnswerActions: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                ShareLink(item: text) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .controlSize(.mini)
                .fixedSize()
                Spacer(minLength: 0)
            }
            .font(.caption2)
            .tint(.accentColor)
        }
    }
}

/// Tells you what is happening right now: waiting, speaking, or what went wrong.
private struct StatusRow: View {
    @Environment(ChatModel.self) private var chat

    var body: some View {
        if chat.phase == .transcribing {
            Label {
                Text("Got it…")
            } icon: {
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .transition(.opacity)
        } else if chat.phase == .waiting || chat.toolStatus != nil {
            Label {
                Text(chat.toolStatus ?? "Thinking…")
            } icon: {
                Image(systemName: "ellipsis")
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, options: .repeating)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .transition(.opacity)
        } else if chat.speaker.isSpeaking {
            Label {
                Text("Speaking")
            } icon: {
                Image(systemName: "speaker.wave.2.fill")
                    .symbolEffect(.variableColor.iterative, options: .repeating)
            }
            .font(.caption2)
            .foregroundStyle(.tint)
            .transition(.opacity)
        } else if let error = chat.error {
            VStack(alignment: .leading, spacing: 6) {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                if chat.canRetry {
                    Button("Try Again", systemImage: "arrow.clockwise") { chat.retry() }
                        .font(.caption.weight(.semibold))
                }
            }
            .transition(.opacity)
        }
    }
}

// MARK: - Input

/// Auto-Send on: Ask starts listening and sends itself when you stop talking.
/// Auto-Send off: Ask opens the system input sheet (QWERTY keyboard, dictation, Scribble).
private struct AskField: View {
    @Environment(ChatModel.self) private var chat

    var body: some View {
        Group {
            if chat.autoSend {
                Button { chat.startListening() } label: { label }
            } else {
                // The system sheet opens on dictation, so treat its text as spoken (answer read aloud).
                TextFieldLink(prompt: Text("Ask a question")) { label } onSubmit: { chat.ask($0, byVoice: true) }
            }
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .fixedSize()
        .frame(maxWidth: .infinity)
        .tint(.accentColor)
        // Double tap (index finger + thumb) opens Ask, unless Stop owns it.
        .handGestureShortcut(.primaryAction, isEnabled: !chat.isBusy)
        .disabled(!chat.hasKey || chat.phase == .transcribing)
    }

    private var label: some View {
        Label("Ask", systemImage: "mic.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tint)
            .padding(.horizontal, 30)
    }
}

/// Listening: sends by itself about a second after you stop talking.
/// Tap anywhere (or double-tap) to send early; the keyboard switches to typing.
private struct ListeningView: View {
    @Environment(ChatModel.self) private var chat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let level = CGFloat(chat.recorder.level)
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            ZStack {
                // Rings follow the voice level directly, so you can see it hearing you.
                Circle()
                    .fill(Color.accentColor.opacity(0.18))
                    .frame(width: 66, height: 66)
                    .scaleEffect(reduceMotion ? 1 : 0.75 + level * 0.45)
                    .opacity(reduceMotion ? 0.4 + level * 0.6 : 1)
                Circle()
                    .fill(Color.accentColor.opacity(0.3))
                    .frame(width: 46, height: 46)
                    .scaleEffect(reduceMotion ? 1 : 0.85 + level * 0.3)
                Image(systemName: "mic.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.tint)
            }
            .animation(.spring(response: 0.15, dampingFraction: 1), value: level)
            .glassEffect(.regular.tint(Color.accentColor.opacity(0.15)), in: .circle)

            VStack(spacing: 2) {
                Text(chat.pendingContextTitle.map { _ in "Ask about it…" } ?? chat.pendingPrompt.map { "\($0.title)…" } ?? (chat.isFollowUp ? "Anything else?" : "Listening…"))
                    .font(.headline)
                Text(chat.isFollowUp ? "Or just stay quiet" : "Sends when you stop")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Button {
                    chat.sendRecording()
                } label: {
                    Label("Send", systemImage: "arrow.up")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .frame(maxWidth: .infinity)
                }
                .handGestureShortcut(.primaryAction)

                Button {
                    chat.typeInstead()
                } label: {
                    Image(systemName: "keyboard")
                        .font(.caption.weight(.semibold))
                        .frame(width: 22)
                }
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Type instead")
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .tint(.accentColor)
        }
        .padding(.horizontal, 8)
        .scenePadding(.bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .onTapGesture { chat.sendRecording() }
    }
}

/// Feedback on press, not release: a slight dim and scale the moment a finger lands.
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 1), value: configuration.isPressed)
    }
}

#Preview {
    ContentView().environment(ChatModel())
}
