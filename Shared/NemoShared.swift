import Foundation

/// State shared between the app and its widgets through an App Group.
nonisolated enum NemoShared {
    static let appGroup = "group.com.parth.nimchat"
    static let askURL = URL(string: "nemo://ask")!
    static let openURL = URL(string: "nemo://open")!
    static let askNotification = Notification.Name("NemoAskRequested")

    static var defaults: UserDefaults { UserDefaults(suiteName: appGroup) ?? .standard }

    struct LastAnswer {
        let question: String
        let answer: String
        let date: Date
    }

    static func saveLast(question: String, answer: String) {
        defaults.set(question, forKey: "lastQuestion")
        defaults.set(answer, forKey: "lastAnswer")
        defaults.set(Date.now, forKey: "lastDate")
    }

    static var last: LastAnswer? {
        guard let answer = defaults.string(forKey: "lastAnswer"), !answer.isEmpty else { return nil }
        return LastAnswer(question: defaults.string(forKey: "lastQuestion") ?? "",
                          answer: answer,
                          date: defaults.object(forKey: "lastDate") as? Date ?? .now)
    }

    /// Set by the Siri phrase or the Control Center button; the app starts listening and clears it.
    static var askPending: Bool {
        get { defaults.bool(forKey: "askPending") }
        set { defaults.set(newValue, forKey: "askPending") }
    }
}
