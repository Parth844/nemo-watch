import Foundation
import WatchKit

/// Requests the watch can answer itself, with no network and no NVIDIA call: time, date,
/// battery, timers, maths, and "remember…" / "forget…". Matching is deliberately narrow: if a
/// request isn't clearly one of these, it goes to the model as usual.
enum LocalAnswers {
    struct Answer {
        let text: String
    }

    static func answer(_ question: String, language: AppLanguage, memoryOn: Bool) async -> Answer? {
        let q = question.lowercased()
            // Punctuation goes, except a point or comma inside a number ("1.5", "1,840").
            .replacingOccurrences(of: #"[?!।]|(?<!\d)[.,]|[.,](?!\d)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let hindi = language != .english
        func say(_ en: String, _ hi: String, _ hinglish: String? = nil) -> Answer {
            switch language {
            case .english: Answer(text: en)
            case .hindi: Answer(text: hi)
            case .hinglish: Answer(text: hinglish ?? en)
            }
        }

        // Memory: "remember (that) …" / "yaad rakhna …"; "forget …". Only with Memory on, and not
        // for questions ("remember my wife's name?" asks, it doesn't tell): those go to the model.
        let asked = question.contains("?") || q.hasPrefix("do you remember") || q.hasPrefix("what do you remember")
        if memoryOn, !asked, let fact = capture(q, #"^(?:please )?remember(?: that)? (.{3,})$"#) ?? capture(q, #"^(.{3,}) yaad rakh(?:na|o|iye)$"#) {
            let reply = MemoryStore.remember(polish(fact, original: question))
            if reply.hasPrefix("Already") { return say("I already remember that.", "यह मुझे पहले से याद है।", "Yeh mujhe pehle se yaad hai.") }
            return say("Got it, I'll remember that.", "ठीक है, मैं याद रखूँगा।", "Theek hai, yaad rakhunga.")
        }
        if memoryOn, !asked, let what = capture(q, #"^forget (?:that |about )?(.{3,})$"#) {
            let reply = MemoryStore.forget(what)
            if reply.hasPrefix("No matching") { return say("I don't have that saved.", "यह मेरे पास सेव नहीं है।", "Yeh mere paas saved nahi hai.") }
            return say("Done, I've forgotten that.", "ठीक है, भूल गया।", "Done, bhool gaya.")
        }

        // Time and date
        if matches(q, [#"^what(?:'s| is)? (?:the )?time(?: is it)?(?: now)?$"#, #"^time$"#, #"^(?:abhi )?(?:kitne|kya) baje(?: hain| hai)?$"#,
                       #"^time kya (?:hai|hua)$"#, #"^samay kya (?:hai|hua)$"#, "^कितने बजे", "^समय क्या"]) {
            let time = Date.now.formatted(date: .omitted, time: .shortened)
            return say("It's \(time).", "अभी \(time) बजे हैं।", "Abhi \(time) baje hain.")
        }
        if matches(q, [#"^what(?:'s| is)? (?:the |today'?s )?date(?: today)?$"#, #"^what day is (?:it|today)(?: today)?$"#,
                       #"^aaj (?:kya )?(?:date|tareekh|tarikh|din) (?:kya )?(?:hai)?$"#, "^आज (?:क्या )?(?:तारीख|दिन)"]) {
            let date = Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
            return say("Today is \(date).", "आज \(date) है।", "Aaj \(date) hai.")
        }

        // Battery
        if matches(q, [#"^(?:what(?:'s| is) (?:my )?)?battery(?: level| percentage)?$"#, #"^how much battery(?: do i have| is left)?$"#,
                       #"^battery kitni (?:hai|bachi hai)$"#, "^बैटरी कितनी"]) {
            let device = WKInterfaceDevice.current()
            device.isBatteryMonitoringEnabled = true
            let level = device.batteryLevel
            guard level >= 0 else {
                return say("I can't read the battery right now.", "अभी बैटरी नहीं पढ़ पा रहा।", "Abhi battery read nahi ho rahi.")
            }
            let pct = Int((level * 100).rounded())
            let charging = device.batteryState == .charging
            return say("Your battery is at \(pct) percent\(charging ? " and charging" : "").",
                       "बैटरी \(pct) प्रतिशत है\(charging ? " और चार्ज हो रही है" : "")।",
                       "Battery \(pct) percent hai\(charging ? " aur charge ho rahi hai" : "").")
        }

        // Timers: "set a timer for 5 minutes", "5 minute ka timer", "1 ghante ka timer", "आधा घंटा टाइमर"
        if q.contains("timer") || q.contains("टाइमर"), let amount = timerMinutes(q) {
            let result = await Tools.run("start_timer", arguments: #"{"minutes": \#(amount)}"#)
            guard result.hasPrefix("Timer started") else {
                return say("I need notifications on to run timers. Turn them on in Settings › Notifications › Nemo.",
                           "टाइमर के लिए Nemo की notifications चालू करें।", "Timer ke liye Nemo ki notifications on karo.")
            }
            let end = Date.now.addingTimeInterval(amount * 60).formatted(date: .omitted, time: .shortened)
            let label = durationLabel(amount)
            return say("Timer set for \(label.en). It ends at \(end).", "\(label.hi) का टाइमर लगा दिया, \(end) पर खत्म होगा।",
                       "\(label.hinglish) ka timer laga diya, \(end) pe khatam hoga.")
        }

        // Plain arithmetic: "what is 23 times 47", "15 plus 7", "120 divided by 8", "23 x 47"
        if let expression = arithmetic(q) {
            let value = expression.value
            let shown = indian(value)
            return say("\(expression.spoken) is \(shown).", "\(expression.spoken) = \(shown)", "\(expression.spoken) = \(shown)")
        }

        _ = hindi
        return nil
    }

    // MARK: Helpers

    private static func matches(_ text: String, _ patterns: [String]) -> Bool {
        patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    private static func capture(_ text: String, _ pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range]).trimmingCharacters(in: .whitespaces)
    }

    /// "i'm vegetarian" → "I'm vegetarian", using the original casing when it's there.
    private static func polish(_ fact: String, original: String) -> String {
        if let range = original.range(of: fact, options: .caseInsensitive) { return String(original[range]) }
        return fact.prefix(1).uppercased() + fact.dropFirst()
    }

    /// Indian digit grouping (12,34,567) whatever the watch's region, up to 4 decimals.
    static func indian(_ value: Double) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_IN")).precision(.fractionLength(0...4)))
    }

    /// Minutes in a spoken duration: "5 min", "90 seconds", "1 ghanta 30 minute", "डेढ़ घंटा", "half an hour".
    static func timerMinutes(_ text: String) -> Double? {
        var q = text
        for (i, digit) in "०१२३४५६७८९".enumerated() { q = q.replacingOccurrences(of: String(digit), with: "\(i)") }
        // Fractions said as words, before a unit: half an hour, aadha / dedh / dhai / saade.
        let words: [(String, String)] = [(#"half an? hour|aadha ghanta|aadhe ghante|आधा घंटा|आधे घंटे"#, "30 min"),
                                         (#"(?:dedh|डेढ़) (?:ghanta|ghante|घंटा|घंटे)"#, "90 min"),
                                         (#"(?:dhai|ढाई) (?:ghanta|ghante|घंटा|घंटे)"#, "150 min"),
                                         (#"(?:\ban|\bone|\bek|एक) (?:hour|ghant[ae]|घंट[ाे])"#, "1 hour")]
        for (pattern, value) in words { q = q.replacingOccurrences(of: pattern, with: value, options: .regularExpression) }
        let units: [(String, Double)] = [(#"(?:hours?|hrs?|ghant(?:a|e|on)|घंट(?:ा|े|ों))"#, 60),
                                         (#"(?:min|mins|minutes?|minat|मिनट)"#, 1),
                                         (#"(?:sec|secs|seconds?|सेकंड|सेकेंड)"#, 1.0 / 60)]
        var total = 0.0
        var found = false
        for (unit, scale) in units {
            guard let regex = try? NSRegularExpression(pattern: #"(\d+(?:\.\d+)?)\s*"# + unit + #"(?![a-z])"#) else { continue }
            for match in regex.matches(in: q, range: NSRange(q.startIndex..., in: q)) {
                if let range = Range(match.range(at: 1), in: q), let n = Double(q[range]) { total += n * scale; found = true }
            }
        }
        return found && total > 0 ? total : nil
    }

    /// "1 hour 30 minutes", "45 seconds", with Hindi and Hinglish forms.
    private static func durationLabel(_ minutes: Double) -> (en: String, hi: String, hinglish: String) {
        let seconds = Int((minutes * 60).rounded())
        if seconds < 60 { return ("\(seconds) second\(seconds == 1 ? "" : "s")", "\(seconds) सेकंड", "\(seconds) second") }
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        var en: [String] = [], hi: [String] = [], hinglish: [String] = []
        if h > 0 { en.append("\(h) hour\(h == 1 ? "" : "s")"); hi.append("\(h) घंटे"); hinglish.append("\(h) ghante") }
        if m > 0 { en.append("\(m) minute\(m == 1 ? "" : "s")"); hi.append("\(m) मिनट"); hinglish.append("\(m) minute") }
        if s > 0 { en.append("\(s) seconds"); hi.append("\(s) सेकंड"); hinglish.append("\(s) second") }
        return (en.joined(separator: " "), hi.joined(separator: " "), hinglish.joined(separator: " "))
    }

    private static func arithmetic(_ q: String) -> (spoken: String, value: Double)? {
        var text = q.replacingOccurrences(of: #"^(?:what(?:'s| is)|calculate|kitna hota hai|kitna hai)\s+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s+(?:kitna hota hai|kitna hai|equals?)$"#, with: "", options: .regularExpression)
        let words: [(String, String)] = [("multiplied by", "*"), ("divided by", "/"), ("times", "*"), ("into", "*"), ("plus", "+"),
                                         ("minus", "-"), ("over", "/"), ("x", "*"), ("×", "*"), ("÷", "/"), ("guna", "*"), ("jod", "+")]
        for (word, op) in words { text = text.replacingOccurrences(of: #"\b\#(word)\b|\#(word)"#, with: " \(op) ", options: .regularExpression) }
        let compact = text.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: "")
        // Only digits, decimal points and + - * / with at least one operator between numbers.
        guard compact.range(of: #"^\d+(?:\.\d+)?(?:[+\-*/]\d+(?:\.\d+)?)+$"#, options: .regularExpression) != nil else { return nil }
        let expression = NSExpression(format: compact.replacingOccurrences(of: #"(\d+)(?!\.)\b"#, with: "$1.0", options: .regularExpression))
        guard let number = expression.expressionValue(with: nil, context: nil) as? NSNumber, number.doubleValue.isFinite else { return nil }
        let spoken = compact.replacingOccurrences(of: "*", with: " × ").replacingOccurrences(of: "/", with: " ÷ ")
            .replacingOccurrences(of: "+", with: " + ").replacingOccurrences(of: "-", with: " − ")
        return (spoken, number.doubleValue)
    }
}
