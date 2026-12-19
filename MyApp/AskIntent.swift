import AppIntents

struct NimShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskNimIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Hey \(.applicationName)",
                "Talk to \(.applicationName)",
            ],
            shortTitle: "Ask Nemo",
            systemImageName: "waveform"
        )
    }
}
