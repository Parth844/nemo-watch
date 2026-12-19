import CoreLocation
import EventKit
import Foundation
import HealthKit
import MapKit
import UserNotifications

/// Things the model can ask the watch to do mid-answer (OpenAI-style function calling).
/// Each returns a short plain-text result the model turns into a spoken reply.
enum Tools {
    /// Function schemas sent with every request.
    static let definitions: [[String: Any]] = [
        function("health_summary", "Read the user's Apple Health data: steps, heart rate, sleep, active calories, exercise minutes or workouts.", [
            "metric": ["type": "string", "enum": ["steps", "heart_rate", "resting_heart_rate", "sleep", "active_energy", "exercise_minutes", "workouts"]],
            "period": ["type": "string", "enum": ["today", "yesterday", "last_7_days"]],
        ], required: ["metric"]),
        function("calendar_events", "List the user's calendar events.", [
            "period": ["type": "string", "enum": ["today", "tomorrow", "next_7_days"]],
        ]),
        function("reminders_list", "List the user's incomplete reminders from the Reminders app.", [:]),
        function("schedule_reminder", "Remind the user later with a notification on the watch. Give either minutes_from_now or at_time.", [
            "text": ["type": "string", "description": "What to remind them about"],
            "minutes_from_now": ["type": "number"],
            "at_time": ["type": "string", "description": "24-hour local time HH:mm, today or tomorrow if already passed"],
        ], required: ["text"]),
        function("start_timer", "Start a countdown timer that alerts the user when it ends.", [
            "minutes": ["type": "number"],
            "label": ["type": "string"],
        ], required: ["minutes"]),
        function("weather", "Weather for the user's location or a named place: now and today, tomorrow, or the next 7 days, with the hours rain is likely.", [
            "place": ["type": "string", "description": "City or place name; omit for the user's current location"],
            "when": ["type": "string", "enum": ["today", "tomorrow", "next_7_days"], "description": "Default today (includes current conditions)"],
        ]),
        function("nearby_places", "Find places such as restaurants, coffee shops, ATMs or pharmacies, near the user or near a named area (for example a remembered home or office location).", [
            "query": ["type": "string"],
            "near": ["type": "string", "description": "Area, city or address to search around; omit for the user's current location"],
        ], required: ["query"]),
        function("web_lookup", "Look up facts on Wikipedia for people, places, things and events the model is unsure about.", [
            "query": ["type": "string"],
        ], required: ["query"]),
    ]

    /// Memory tools; sent whenever Memory is on, even with Smart Tools off.
    static let memoryDefinitions: [[String: Any]] = [
        function("remember", "Save a lasting fact or preference about the user for future conversations.", [
            "fact": ["type": "string", "description": "Short third-person fact, e.g. \"Is vegetarian\" or \"Office is in Noida\""],
        ], required: ["fact"]),
        function("forget", "Delete a saved memory the user wants forgotten.", [
            "description": ["type": "string", "description": "What to forget, e.g. \"office location\""],
        ], required: ["description"]),
    ]

    /// Short status shown while a tool runs.
    static func status(for name: String) -> String {
        switch name {
        case "health_summary": "Checking Health…"
        case "calendar_events": "Checking your calendar…"
        case "reminders_list": "Checking reminders…"
        case "schedule_reminder": "Setting a reminder…"
        case "start_timer": "Starting a timer…"
        case "weather": "Checking the weather…"
        case "nearby_places": "Looking nearby…"
        case "web_lookup": "Looking it up…"
        case "remember": "Remembering…"
        case "forget": "Forgetting…"
        default: "Working…"
        }
    }

    static func run(_ name: String, arguments: String) async -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
        do {
            switch name {
            case "health_summary": return try await Health.summary(metric: args["metric"] as? String ?? "steps",
                                                                   period: args["period"] as? String ?? "today")
            case "calendar_events": return try await Calendar.events(period: args["period"] as? String ?? "today")
            case "reminders_list": return try await Calendar.reminders()
            case "schedule_reminder": return try await Alerts.reminder(text: args["text"] as? String ?? "Reminder",
                                                                       minutes: (args["minutes_from_now"] as? NSNumber)?.doubleValue,
                                                                       at: args["at_time"] as? String)
            case "start_timer": return try await Alerts.timer(minutes: (args["minutes"] as? NSNumber)?.doubleValue ?? 1,
                                                              label: args["label"] as? String)
            case "weather": return try await Weather.report(place: args["place"] as? String, when: args["when"] as? String ?? "today")
            case "nearby_places": return try await Places.search(args["query"] as? String ?? "", near: args["near"] as? String)
            case "web_lookup": return try await Lookup.wikipedia(args["query"] as? String ?? "")
            case "remember": return MemoryStore.remember(args["fact"] as? String ?? "")
            case "forget": return MemoryStore.forget(args["description"] as? String ?? "")
            default: return "Unknown tool."
            }
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }

    private static func function(_ name: String, _ description: String, _ properties: [String: Any],
                                 required: [String] = []) -> [String: Any] {
        ["type": "function", "function": [
            "name": name, "description": description,
            "parameters": ["type": "object", "properties": properties, "required": required],
        ]]
    }
}

struct ToolError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private let day: Foundation.Calendar = .current

private func range(_ period: String) -> (Date, Date) {
    let start = day.startOfDay(for: .now)
    switch period {
    case "yesterday": return (day.date(byAdding: .day, value: -1, to: start)!, start)
    case "tomorrow": return (day.date(byAdding: .day, value: 1, to: start)!, day.date(byAdding: .day, value: 2, to: start)!)
    case "last_7_days": return (day.date(byAdding: .day, value: -6, to: start)!, .now)
    case "next_7_days": return (.now, day.date(byAdding: .day, value: 7, to: start)!)
    default: return (start, day.date(byAdding: .day, value: 1, to: start)!)
    }
}

// MARK: - Health

private enum Health {
    static let store = HKHealthStore()

    static func summary(metric: String, period: String) async throws -> String {
        guard HKHealthStore.isHealthDataAvailable() else { throw ToolError(message: "Health data isn't available.") }
        let read: Set<HKObjectType> = [
            HKQuantityType(.stepCount), HKQuantityType(.heartRate), HKQuantityType(.restingHeartRate),
            HKQuantityType(.activeEnergyBurned), HKQuantityType(.appleExerciseTime),
            HKCategoryType(.sleepAnalysis), HKObjectType.workoutType(),
        ]
        try await store.requestAuthorization(toShare: [], read: read)
        let (start, end) = range(period)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: end)

        switch metric {
        case "steps":
            return "Steps \(period): \(Int(try await sum(.stepCount, .count(), predicate)))"
        case "active_energy":
            return "Active calories \(period): \(Int(try await sum(.activeEnergyBurned, .kilocalorie(), predicate))) kcal"
        case "exercise_minutes":
            return "Exercise \(period): \(Int(try await sum(.appleExerciseTime, .minute(), predicate))) minutes"
        case "heart_rate", "resting_heart_rate":
            let id: HKQuantityTypeIdentifier = metric == "heart_rate" ? .heartRate : .restingHeartRate
            let unit = HKUnit.count().unitDivided(by: .minute())
            let stats = try await statistics(id, predicate, options: [.discreteAverage, .discreteMin, .discreteMax])
            guard let avg = stats?.averageQuantity()?.doubleValue(for: unit) else { return "No \(metric) readings \(period)." }
            let low = stats?.minimumQuantity()?.doubleValue(for: unit) ?? avg
            let high = stats?.maximumQuantity()?.doubleValue(for: unit) ?? avg
            return "\(metric == "heart_rate" ? "Heart rate" : "Resting heart rate") \(period): average \(Int(avg)) bpm, range \(Int(low))–\(Int(high))"
        case "sleep":
            // Sleep that ended in the period; "today" means last night.
            let sleepStart = day.date(byAdding: .hour, value: -12, to: start)!
            let samples = try await categorySamples(.sleepAnalysis, HKQuery.predicateForSamples(withStart: sleepStart, end: end))
            let asleep = samples.filter { sample in
                HKCategoryValueSleepAnalysis(rawValue: sample.value).map(HKCategoryValueSleepAnalysis.allAsleepValues.contains) ?? false
            }
            let seconds = mergedDuration(asleep.map { ($0.startDate, $0.endDate) })
            guard seconds > 0 else { return "No sleep recorded for \(period)." }
            return "Sleep \(period): \(Int(seconds / 3600)) h \(Int(seconds.truncatingRemainder(dividingBy: 3600) / 60)) min asleep"
        case "workouts":
            let workouts = try await samples(HKObjectType.workoutType(), predicate) as? [HKWorkout] ?? []
            guard !workouts.isEmpty else { return "No workouts \(period)." }
            return "Workouts \(period): " + workouts.prefix(5).map {
                "\($0.workoutActivityType.name), \(Int($0.duration / 60)) min"
            }.joined(separator: "; ")
        default:
            return "Unknown metric."
        }
    }

    /// Total time covered by the intervals, counting overlaps once: the watch, the iPhone and
    /// sleep apps often record the same night.
    private static func mergedDuration(_ intervals: [(Date, Date)]) -> TimeInterval {
        var total: TimeInterval = 0
        var current: (start: Date, end: Date)?
        for (start, end) in intervals.sorted(by: { $0.0 < $1.0 }) where end > start {
            if let open = current, start <= open.end {
                current = (open.start, max(open.end, end))
            } else {
                if let open = current { total += open.end.timeIntervalSince(open.start) }
                current = (start, end)
            }
        }
        if let open = current { total += open.end.timeIntervalSince(open.start) }
        return total
    }

    private static func statistics(_ id: HKQuantityTypeIdentifier, _ predicate: NSPredicate,
                                   options: HKStatisticsOptions) async throws -> HKStatistics? {
        try await withCheckedThrowingContinuation { continuation in
            store.execute(HKStatisticsQuery(quantityType: HKQuantityType(id), quantitySamplePredicate: predicate,
                                            options: options) { _, stats, error in
                if let error, (error as? HKError)?.code != .errorNoData { continuation.resume(throwing: error) }
                else { continuation.resume(returning: stats) }
            })
        }
    }

    private static func sum(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ predicate: NSPredicate) async throws -> Double {
        try await statistics(id, predicate, options: .cumulativeSum)?.sumQuantity()?.doubleValue(for: unit) ?? 0
    }

    private static func samples(_ type: HKSampleType, _ predicate: NSPredicate, limit: Int = 50) async throws -> [HKSample] {
        try await withCheckedThrowingContinuation { continuation in
            store.execute(HKSampleQuery(sampleType: type, predicate: predicate, limit: limit,
                                        sortDescriptors: [NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: false)]) { _, samples, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: samples ?? []) }
            })
        }
    }

    /// No limit: one night of sleep stages from a few sources easily passes 50 samples.
    private static func categorySamples(_ id: HKCategoryTypeIdentifier, _ predicate: NSPredicate) async throws -> [HKCategorySample] {
        try await samples(HKCategoryType(id), predicate, limit: HKObjectQueryNoLimit) as? [HKCategorySample] ?? []
    }
}

private extension HKWorkoutActivityType {
    var name: String {
        switch self {
        case .walking: "Walk"
        case .running: "Run"
        case .cycling: "Cycle"
        case .swimming: "Swim"
        case .yoga: "Yoga"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "Strength"
        case .highIntensityIntervalTraining: "HIIT"
        case .hiking: "Hike"
        default: "Workout"
        }
    }
}

// MARK: - Calendar and Reminders (read-only: watchOS doesn't let apps save them)

private enum Calendar {
    static let store = EKEventStore()

    static func events(period: String) async throws -> String {
        guard try await store.requestFullAccessToEvents() else { throw ToolError(message: "Calendar access is off.") }
        let (start, end) = range(period)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .sorted { $0.startDate < $1.startDate }
        guard !events.isEmpty else { return "No events \(period)." }
        let time = Date.FormatStyle(date: period == "next_7_days" ? .abbreviated : .omitted, time: .shortened)
        return events.prefix(8).map { event in
            event.isAllDay ? "\(event.title ?? "Event") (all day)" : "\(event.startDate.formatted(time)): \(event.title ?? "Event")"
        }.joined(separator: "; ")
    }

    static func reminders() async throws -> String {
        guard try await store.requestFullAccessToReminders() else { throw ToolError(message: "Reminders access is off.") }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let items: [String] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                continuation.resume(returning: (reminders ?? []).prefix(10).map { $0.title ?? "Reminder" })
            }
        }
        return items.isEmpty ? "No open reminders." : "Open reminders: " + items.joined(separator: "; ")
    }
}

// MARK: - Reminders and timers as Nemo notifications

private enum Alerts {
    static func reminder(text: String, minutes: Double?, at: String?) async throws -> String {
        var fire: Date
        if let minutes {
            fire = .now.addingTimeInterval(minutes * 60)
        } else if let at, let time = parseTime(at) {
            fire = time
        } else {
            throw ToolError(message: "Need a time for the reminder.")
        }
        if fire < .now { fire = day.date(byAdding: .day, value: 1, to: fire)! }
        try await schedule(title: "Reminder", body: text, at: fire)
        return "Reminder set for \(fire.formatted(date: day.isDateInToday(fire) ? .omitted : .abbreviated, time: .shortened)): \(text). It will appear as a Nemo notification."
    }

    static func timer(minutes: Double, label: String?) async throws -> String {
        let fire = Date.now.addingTimeInterval(max(minutes, 0.1) * 60)
        try await schedule(title: label ?? "Timer", body: "Your \(Int(minutes.rounded()))-minute timer is done.", at: fire)
        return "Timer started for \(minutes) minutes, ending at \(fire.formatted(date: .omitted, time: .shortened))."
    }

    private static func schedule(title: String, body: String, at date: Date) async throws {
        let center = UNUserNotificationCenter.current()
        guard try await center.requestAuthorization(options: [.alert, .sound]) else {
            throw ToolError(message: "Notifications for Nemo are off.")
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
        try await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger))
    }

    private static func parseTime(_ text: String) -> Date? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2 else { return nil }
        return day.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: .now)
    }
}

// MARK: - Location

@MainActor
private final class Locator: NSObject, CLLocationManagerDelegate {
    static let shared = Locator()
    private let manager = CLLocationManager()
    private var waiting: [UUID: CheckedContinuation<CLLocation, Error>] = [:]
    /// A fix GPS can't improve on fast enough doesn't hold up the answer past this.
    private let timeout: Duration = .seconds(8)

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func current() async throws -> CLLocation {
        if let recent = manager.location, recent.timestamp.timeIntervalSinceNow > -120, recent.horizontalAccuracy <= 500 { return recent }
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            throw ToolError(message: "Location access is off for Nemo.")
        }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            if manager.authorizationStatus == .notDetermined {
                manager.requestWhenInUseAuthorization()
            } else {
                manager.requestLocation()
            }
            // No fresh fix in time: an older one (under 30 minutes) is good enough for weather and places.
            Task {
                try? await Task.sleep(for: timeout)
                guard let pending = waiting.removeValue(forKey: id) else { return }
                if let last = manager.location, last.timestamp.timeIntervalSinceNow > -1800 {
                    pending.resume(returning: last)
                } else {
                    pending.resume(throwing: ToolError(message: "Couldn't get your location in time."))
                }
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            switch manager.authorizationStatus {
            case .authorizedWhenInUse, .authorizedAlways: manager.requestLocation()
            case .denied, .restricted: self.finish(.failure(ToolError(message: "Location access is off for Nemo.")))
            default: break
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        Task { @MainActor in self.finish(.success(location)) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finish(.failure(error)) }
    }

    private func finish(_ result: Result<CLLocation, Error>) {
        let pending = waiting.values
        waiting.removeAll()
        pending.forEach { $0.resume(with: result) }
    }
}

// MARK: - Weather (Open-Meteo: free, no API key)

private enum Weather {
    static func report(place: String?, when: String) async throws -> String {
        var name = "your location"
        var coordinate: CLLocationCoordinate2D
        if let place, !place.isEmpty {
            let hit = try await geocode(place)
            coordinate = hit.coordinate
            name = hit.name
        } else {
            coordinate = try await Locator.shared.current().coordinate
        }

        var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        components.queryItems = [
            .init(name: "latitude", value: "\(coordinate.latitude)"),
            .init(name: "longitude", value: "\(coordinate.longitude)"),
            .init(name: "current", value: "temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m"),
            .init(name: "daily", value: "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,uv_index_max"),
            .init(name: "hourly", value: "precipitation_probability"),
            .init(name: "forecast_days", value: "7"),
            .init(name: "timezone", value: "auto"),
        ]
        let data = try await fetch(components.url!)
        guard let now = data["current"] as? [String: Any], let daily = data["daily"] as? [String: Any],
              let days = daily["time"] as? [String], !days.isEmpty else { throw ToolError(message: "No weather data.") }
        let hourly = data["hourly"] as? [String: Any]

        /// One day's forecast: "rain, 24–31°C, 60% chance of rain, UV 8".
        func forecast(_ i: Int) -> String {
            var parts: [String] = []
            if let code = (daily["weather_code"] as? [Int])?[safe: i] { parts.append(describe(code)) }
            if let low = (daily["temperature_2m_min"] as? [Double])?[safe: i], let high = (daily["temperature_2m_max"] as? [Double])?[safe: i] {
                parts.append("\(Int(low.rounded()))–\(Int(high.rounded()))°C")
            }
            if let rain = (daily["precipitation_probability_max"] as? [Int])?[safe: i] { parts.append("\(rain)% chance of rain") }
            if let uv = (daily["uv_index_max"] as? [Double])?[safe: i] { parts.append("UV \(Int(uv.rounded()))") }
            return parts.joined(separator: ", ")
        }

        /// The hours on a day (from `after`, "HH:mm") when rain is 50%+ likely, as ranges: "15:00–18:00".
        func rainHours(on date: String, after: String = "00:00") -> String? {
            guard let times = hourly?["time"] as? [String], let chances = hourly?["precipitation_probability"] as? [Int] else { return nil }
            let wet = zip(times, chances).filter { $0.0.hasPrefix(date) && String($0.0.suffix(5)) >= after && $0.1 >= 50 }
                .compactMap { Int($0.0.suffix(5).prefix(2)) }
            guard let first = wet.first else { return nil }
            var ranges: [(Int, Int)] = [(first, first)]
            for hour in wet.dropFirst() {
                if hour == ranges[ranges.count - 1].1 + 1 { ranges[ranges.count - 1].1 = hour } else { ranges.append((hour, hour)) }
            }
            return ranges.map { String(format: "%02d:00–%02d:00", $0.0, min($0.1 + 1, 24)) }.joined(separator: ", ")
        }

        switch when {
        case "tomorrow" where days.count > 1:
            var text = "Tomorrow (\(days[1])) in \(name): \(forecast(1))"
            if let wet = rainHours(on: days[1]) { text += ". Rain likely \(wet)" }
            return text
        case "next_7_days":
            let lines = days.indices.map { i -> String in
                let label = i == 0 ? "Today" : i == 1 ? "Tomorrow" : (dayName(days[i]) ?? days[i])
                return "\(label): \(forecast(i))"
            }
            return "Next 7 days in \(name): " + lines.joined(separator: "; ")
        default:
            var parts = ["Weather in \(name) now: \(describe(now["weather_code"] as? Int ?? -1))",
                         "\(Int((now["temperature_2m"] as? Double ?? 0).rounded()))°C (feels \(Int((now["apparent_temperature"] as? Double ?? 0).rounded()))°C)",
                         "humidity \(now["relative_humidity_2m"] as? Int ?? 0)%",
                         "wind \(Int((now["wind_speed_10m"] as? Double ?? 0).rounded())) km/h",
                         "today \(forecast(0))"]
            let hourNow = (now["time"] as? String).map { String($0.suffix(5).prefix(2)) + ":00" } ?? "00:00"
            if let wet = rainHours(on: days[0], after: hourNow) { parts.append("rain likely \(wet)") }
            return parts.joined(separator: ", ")
        }
    }

    /// "2026-10-27" → "Tuesday".
    private static func dayName(_ date: String) -> String? {
        guard let parsed = try? Date(date, strategy: .iso8601.year().month().day()) else { return nil }
        return parsed.formatted(Date.FormatStyle(timeZone: .gmt).weekday(.wide)) // parsed as UTC midnight
    }

    private static func describe(_ code: Int) -> String {
        switch code {
        case 0: "clear sky"
        case 1, 2: "partly cloudy"
        case 3: "overcast"
        case 45, 48: "fog"
        case 51...57: "drizzle"
        case 61...67: "rain"
        case 71...77: "snow"
        case 80...82: "rain showers"
        case 95...99: "thunderstorm"
        default: "unknown conditions"
        }
    }
}

// MARK: - Nearby places (MapKit)

private enum Places {
    static func search(_ query: String, near area: String?) async throws -> String {
        let center: CLLocation
        var label = "away"
        if let area, !area.isEmpty {
            let hit = try await geocode(area)
            center = CLLocation(latitude: hit.coordinate.latitude, longitude: hit.coordinate.longitude)
            label = "from \(hit.name)"
        } else {
            center = try await Locator.shared.current()
        }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: center.coordinate, latitudinalMeters: 4000, longitudinalMeters: 4000)
        let items = try await MKLocalSearch(request: request).start().mapItems
        guard !items.isEmpty else { return "Nothing found for \(query)\(area.map { " near \($0)" } ?? " nearby")." }
        return items.prefix(4).map { item in
            let meters = item.location.distance(from: center)
            let distance = meters < 1000 ? "\(Int(meters / 10) * 10) m" : String(format: "%.1f km", meters / 1000)
            return "\(item.name ?? "Place"), \(distance) \(label)"
        }.joined(separator: "; ")
    }
}

/// Place name → coordinates (Open-Meteo geocoding: free, no key).
private func geocode(_ place: String) async throws -> (name: String, coordinate: CLLocationCoordinate2D) {
    var components = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
    components.queryItems = [.init(name: "name", value: place), .init(name: "count", value: "1")]
    let geo = try await fetch(components.url!)
    guard let hit = (geo["results"] as? [[String: Any]])?.first,
          let lat = hit["latitude"] as? Double, let lon = hit["longitude"] as? Double
    else { throw ToolError(message: "Couldn't find \(place).") }
    let name = [hit["name"] as? String, hit["country"] as? String].compactMap { $0 }.joined(separator: ", ")
    return (name, .init(latitude: lat, longitude: lon))
}

// MARK: - Wikipedia lookup

private enum Lookup {
    static func wikipedia(_ query: String) async throws -> String {
        var search = URLComponents(string: "https://en.wikipedia.org/w/rest.php/v1/search/page")!
        search.queryItems = [.init(name: "q", value: query), .init(name: "limit", value: "1")]
        let results = try await fetch(search.url!)
        guard let page = (results["pages"] as? [[String: Any]])?.first, let key = page["key"] as? String else {
            return "Nothing found on Wikipedia for \(query)."
        }
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
        let summary = try await fetch(URL(string: "https://en.wikipedia.org/api/rest_v1/page/summary/\(encoded)")!)
        let extract = (summary["extract"] as? String) ?? (page["excerpt"] as? String) ?? ""
        return "Wikipedia, \(page["title"] as? String ?? key): \(extract.prefix(900))"
    }
}

private func fetch(_ url: URL) async throws -> [String: Any] {
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("Nemo-watch/1.0 (personal assistant)", forHTTPHeaderField: "User-Agent")
    let (data, _) = try await URLSession.shared.data(for: request)
    return (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
