import FoundationModels
import SwiftUI

struct SettingsView: View {
    @Environment(ChatModel.self) private var chat
    @Environment(\.dismiss) private var dismiss
    @State private var keyDraft = ""

    var body: some View {
        @Bindable var chat = chat
        NavigationStack {
            Form {
                // The common path first: what answers, and in which language. Choices live one level down.
                Section {
                    NavigationLink {
                        ModelPicker()
                    } label: {
                        LabeledContent("Model", value: chat.model.short)
                    }
                    NavigationLink {
                        LanguagePicker()
                    } label: {
                        LabeledContent("Language", value: chat.language.name)
                    }
                } footer: {
                    if let until = ModelCooldown.restingUntil(chat.model) {
                        Text("\(chat.model.short) isn't answering. Using \(chat.displayModel.short) until \(until.formatted(date: .omitted, time: .shortened)).")
                    }
                }

                Section {
                    Toggle("Auto-Send", isOn: $chat.autoSend)
                    Toggle("Follow-Up", isOn: $chat.followUp)
                        .disabled(!chat.autoSend)
                    Toggle("Speak Answers", isOn: $chat.speakReplies)
                    Picker("Speed", selection: $chat.speechSpeed) {
                        ForEach(SpeechSpeed.allCases) { Text($0.title).tag($0) }
                    }
                    .disabled(!chat.speakReplies)
                } header: {
                    Text("Voice")
                } footer: {
                    Text(chat.autoSend
                         ? "Sends when you stop talking, then listens for a follow-up."
                         : "Ask opens the keyboard and dictation.")
                }

                Section {
                    Toggle("Smart Tools", isOn: $chat.useTools)
                } footer: {
                    Text("Health, Calendar, weather, places, Wikipedia and timers.")
                }

                OnDeviceSpeechSection()

                AppleIntelligenceSection()

                Section {
                    NavigationLink {
                        OptionPicker(title: "Speech", options: MeetingLanguage.allCases, selection: $chat.meetingLanguage,
                                     label: \.title, detail: \.detail)
                    } label: {
                        LabeledContent("Speech", value: chat.meetingLanguage.title)
                    }
                    NavigationLink {
                        OptionPicker(title: "Notes In", options: NotesLanguage.allCases, selection: $chat.notesLanguage,
                                     label: \.title, detail: { $0.app.subtitle })
                    } label: {
                        LabeledContent("Notes In", value: chat.notesLanguage.title)
                    }
                } header: {
                    Text("Meetings")
                }

                Section {
                    Toggle("Memory", isOn: $chat.memoryOn)
                    NavigationLink {
                        MemoryList()
                    } label: {
                        LabeledContent("Memories", value: "\(chat.memories.count)")
                    }
                } footer: {
                    Text("Tell Nemo things like \u{201C}I'm vegetarian\u{201D}. Kept on this watch and sent with your questions.")
                }

                Section {
                    let usage = UsageMeter.today
                    LabeledContent("Questions", value: "\(usage.questions)")
                    LabeledContent("Tokens", value: usage.tokens.formatted(.number.notation(.compactName)))
                } header: {
                    Text("Today")
                }

                Section {
                    SecureField("nvapi-…", text: $keyDraft)
                        .textContentType(.password)
                        .onSubmit(saveKey)
                } header: {
                    Text("NVIDIA API Key")
                } footer: {
                    Label(chat.hasKey ? "Saved on this watch." : "Paste it from your iPhone's Apple Watch keyboard.",
                          systemImage: chat.hasKey ? "checkmark.seal.fill" : "key.fill")
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        saveKey()
                        dismiss()
                    }
                }
            }
            .onAppear { keyDraft = chat.apiKey }
        }
    }

    private func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty, key != chat.apiKey { chat.apiKey = key }
    }
}

/// A checkmark list, used for Model and Language.
private struct ChoiceRow: View {
    let title: String
    let detail: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.footnote.weight(.medium))
                    Text(detail).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if selected {
                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ModelPicker: View {
    @Environment(ChatModel.self) private var chat
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                ForEach(NIMModel.all) { model in
                    let isApple = model.id == AppleModel.id
                    ChoiceRow(title: model.short,
                              detail: isApple && !AppleModel.isAvailable ? "Apple Intelligence: \(AppleModel.statusText)" : model.blurb,
                              selected: model.id == chat.modelID) {
                        chat.modelID = model.id
                        dismiss()
                    }
                    .disabled(isApple && !AppleModel.isAvailable)
                }
            } footer: {
                Text("If a model is busy, Nemo uses another for 5 minutes, then switches back.")
            }
        }
        .navigationTitle("Model")
    }
}

private struct LanguagePicker: View {
    @Environment(ChatModel.self) private var chat
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(AppLanguage.allCases) { language in
                ChoiceRow(title: language.name, detail: language.subtitle, selected: language == chat.language) {
                    chat.language = language
                    dismiss()
                }
            }
        }
        .navigationTitle("Language")
    }
}

/// Everything Nemo remembers; swipe left to delete one.
private struct MemoryList: View {
    @Environment(ChatModel.self) private var chat
    @State private var confirmForgetAll = false

    var body: some View {
        List {
            Section {
                ForEach(chat.memories.reversed()) { memory in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(memory.text)
                            .font(.footnote)
                        Text(memory.created, format: .dateTime.day().month())
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { chat.deleteMemory(memory) }
                    }
                }
            } footer: {
                if !chat.memories.isEmpty { Text("Swipe left to delete.") }
            }

            if !chat.memories.isEmpty {
                Button("Forget All", role: .destructive) { confirmForgetAll = true }
            }
        }
        .navigationTitle("Memories")
        .overlay {
            if chat.memories.isEmpty {
                ContentUnavailableView("Nothing Yet", systemImage: "brain",
                                       description: Text("Say \u{201C}Remember I'm vegetarian\u{201D}."))
            }
        }
        // Destructive and can't be undone: the one place a confirmation earns its keep.
        .confirmationDialog("Forget everything Nemo remembers?", isPresented: $confirmForgetAll) {
            Button("Forget All", role: .destructive) { chat.forgetAll() }
        }
    }
}

/// A generic checkmark list that pops back after a choice.
private struct OptionPicker<Option: Identifiable & Equatable>: View {
    let title: String
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    let detail: (Option) -> String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            ForEach(options) { option in
                ChoiceRow(title: label(option), detail: detail(option), selected: option == selection) {
                    selection = option
                    dismiss()
                }
            }
        }
        .navigationTitle(title)
    }
}

/// Download and manage the on-watch speech model.
private struct OnDeviceSpeechSection: View {
    @Bindable private var speech = OnDeviceSpeech.shared
    @State private var confirmDelete = false

    var body: some View {
        Section {
            Toggle("Transcribe on Watch", isOn: $speech.enabled)
            switch speech.status {
            case .notDownloaded:
                Button {
                    Task { await speech.download() }
                } label: {
                    LabeledContent("Download Model", value: OnDeviceSpeech.sizeLabel)
                }
                .disabled(!speech.enabled)
            case .downloading(let fraction):
                VStack(alignment: .leading, spacing: 4) {
                    Text("Downloading… \(Int(fraction * 100))%").font(.footnote)
                    ProgressView(value: fraction).tint(.accentColor)
                }
            case .loading:
                HStack { ProgressView().frame(width: 18); Text("Preparing model…").font(.footnote) }
            case .ready:
                Label("Ready", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.tint)
                Button("Delete Model", role: .destructive) { confirmDelete = true }
            case .failed(let message):
                Text(message).font(.caption2).foregroundStyle(.orange)
                Button("Try Again") { Task { await speech.download() } }
            }
        } header: {
            Text("On-Device Speech")
        } footer: {
            Text("English speech is transcribed on the watch: free, private, offline. Hindi and Hinglish use NVIDIA, which is far more accurate, and fall back to the watch when offline. Keep Nemo open while it downloads.")
        }
        .confirmationDialog("Delete the on-watch speech model?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { speech.deleteModel() }
        }
    }
}

/// Whether Apple's Private Cloud Compute model is usable on this watch (watchOS 27). If it is,
/// Nemo can use it as a free, private alternative to NVIDIA.
private struct AppleIntelligenceSection: View {
    @State private var status = "Checking…"
    @State private var detail = ""

    var body: some View {
        Section {
            LabeledContent("Private Cloud", value: status)
        } header: {
            Text("Apple Intelligence")
        } footer: {
            Text(detail)
        }
        .task { check() }
    }

    private func check() {
        guard #available(watchOS 27.0, *) else {
            status = "Needs watchOS 27"
            detail = "Update the watch to use Apple's model."
            return
        }
        let model = PrivateCloudComputeLanguageModel()
        switch model.availability {
        case .available:
            status = "Available"
            detail = "Choose Apple in Model to use it by default. Nemo also uses it when NVIDIA is busy."
        case .unavailable(.deviceNotEligible):
            status = "Not eligible"
            detail = "This watch can't use Apple's Private Cloud model, so Nemo keeps using NVIDIA."
        case .unavailable(.systemNotReady):
            status = "Not ready"
            detail = "Your watch is eligible. Once ready, Apple appears in Model and is used when NVIDIA is busy. Charging on Wi-Fi helps."
        default:
            status = "Unavailable"
            detail = ""
        }
    }
}
