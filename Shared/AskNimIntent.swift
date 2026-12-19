import AppIntents
import Foundation

/// "Siri, ask Nemo" and the Control Center button: opens Nemo, listening.
/// Apps can't register their own wake word, so the phrase rides on Siri.
struct AskNimIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Nemo"
    static let description = IntentDescription("Opens Nemo, listening for your question.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult {
        NemoShared.askPending = true
        NotificationCenter.default.post(name: NemoShared.askNotification, object: nil)
        return .result()
    }
}
