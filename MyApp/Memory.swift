import Foundation

/// Lasting facts about you that Nemo carries into every answer ("Vegetarian", "Office is in Noida").
/// Stored only on this watch; sent to NVIDIA with each question so the model can use them.
struct Memory: Identifiable, Codable, Equatable {
    var id = UUID()
    var text: String
    var created = Date.now
}

nonisolated enum MemoryStore {
    static let limit = 40
    private static let key = "memories"

    static func load() -> [Memory] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Memory].self, from: data)) ?? []
    }

    static func save(_ memories: [Memory]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(memories.suffix(limit))), forKey: key)
    }

    /// Adds a fact unless it's already known (case-insensitive). Oldest drop off past the limit.
    @discardableResult
    static func remember(_ text: String) -> String {
        let fact = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ".")))
        guard !fact.isEmpty else { return "Nothing to remember." }
        var all = load()
        if all.contains(where: { $0.text.caseInsensitiveCompare(fact) == .orderedSame }) {
            return "Already remembered: \(fact)"
        }
        all.append(Memory(text: fact))
        save(all)
        NotificationCenter.default.post(name: changed, object: nil)
        return "Remembered: \(fact)"
    }

    /// Removes memories matching the description (any shared word of 4+ letters, or a substring).
    static func forget(_ description: String) -> String {
        let query = description.lowercased()
        let words = Set(query.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 })
        var all = load()
        let before = all.count
        all.removeAll { memory in
            let text = memory.text.lowercased()
            return text.contains(query) || query.contains(text) || words.contains { text.contains($0) }
        }
        guard all.count < before else { return "No matching memory to forget." }
        save(all)
        NotificationCenter.default.post(name: changed, object: nil)
        return "Forgot \(before - all.count) memory item(s)."
    }

    static let changed = Notification.Name("NemoMemoriesChanged")
}
