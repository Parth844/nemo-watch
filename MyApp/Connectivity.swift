import Foundation
/// Whether the last request reached the internet. watchOS's NWPathMonitor often reports
/// "unsatisfied" while the watch is online through the iPhone, so Nemo learns this from real
/// requests instead of predicting it.
@Observable final class Connectivity {
    private(set) var isOnline = true

    func succeeded() { isOnline = true }

    /// Returns true (and goes offline) if the error means there's no network at all.
    func noteFailure(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        let offline: Set<URLError.Code> = [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
                                            .internationalRoamingOff, .cannotFindHost, .dnsLookupFailed]
        if offline.contains(code) { isOnline = false; return true }
        return false
    }
}

/// Counts today's questions and tokens on this watch. NVIDIA doesn't expose the free tier's
/// remaining credits through the API, so this is local usage, not your account balance.
nonisolated enum UsageMeter {
    private static var key: String { "usage-" + Date.now.formatted(.iso8601.year().month().day()) }

    static var today: (questions: Int, tokens: Int) {
        let stored = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        return (stored["questions"] ?? 0, stored["tokens"] ?? 0)
    }

    static func add(questions: Int = 0, tokens: Int = 0) {
        var stored = UserDefaults.standard.dictionary(forKey: key) as? [String: Int] ?? [:]
        stored["questions", default: 0] += questions
        stored["tokens", default: 0] += tokens
        UserDefaults.standard.set(stored, forKey: key)
    }
}

/// How fast answers are read aloud.
enum SpeechSpeed: String, CaseIterable, Identifiable {
    case slow, normal, fast
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var rate: Float {
        switch self {
        case .slow: 0.42
        case .normal: 0.5
        case .fast: 0.58
        }
    }
}
