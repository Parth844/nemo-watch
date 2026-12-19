import SwiftUI
import UserNotifications

/// Shows Nemo's reminder and timer alerts even while the app is open.
final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationPresenter()

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

@main struct MyApp: App {
    @State private var chat = ChatModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() {
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(chat)
                #if DEBUG
                // UI tests: ask a question on launch (-uitestAsk "…").
                .task {
                    if let q = UserDefaults.standard.string(forKey: "uitestAsk") {
                        chat.followUp = false
                        chat.speakReplies = true
                        chat.ask(q, byVoice: true)
                    }
                    // UI tests: show and speak a fixed answer, no network (-uitestSpeak "…").
                    if let answer = UserDefaults.standard.string(forKey: "uitestSpeak") {
                        chat.uitestShowAnswer(answer)
                    }
                }
                #endif
                // Complication / Smart Stack taps.
                .onOpenURL { url in
                    if url == NemoShared.askURL { chat.askRequested = true }
                    if url == NemoShared.openURL { chat.openLatest() }
                }
                // Siri phrase or Control Center button.
                .onReceive(NotificationCenter.default.publisher(for: NemoShared.askNotification)) { _ in
                    takePendingAsk()
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    if phase == .active {
                        takePendingAsk()
                        chat.retryAfterNetworkFailure()
                    }
                }
        }
    }

    private func takePendingAsk() {
        guard NemoShared.askPending else { return }
        NemoShared.askPending = false
        chat.askRequested = true
    }
}
