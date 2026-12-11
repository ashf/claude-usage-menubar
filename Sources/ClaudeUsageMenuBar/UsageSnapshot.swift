import Foundation

/// One row of the Usage panel, as returned in the response's `limits` array.
/// `kind` and `severity` stay plain strings so values the server adds later
/// still decode and render.
struct UsageLimit: Decodable {
    struct Scope: Decodable {
        struct Model: Decodable {
            let id: String?
            let displayName: String?

            private enum CodingKeys: String, CodingKey {
                case id
                case displayName = "display_name"
            }
        }

        let model: Model?
    }

    let kind: String
    let group: String
    let percent: Int
    let severity: String
    let resetsAt: Date?
    let scope: Scope?
    let isActive: Bool

    private enum CodingKeys: String, CodingKey {
        case kind
        case group
        case percent
        case severity
        case resetsAt = "resets_at"
        case scope
        case isActive = "is_active"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decode(String.self, forKey: .kind)
        group = try container.decode(String.self, forKey: .group)
        percent = try container.decodeIfPresent(Int.self, forKey: .percent) ?? 0
        severity = try container.decodeIfPresent(String.self, forKey: .severity) ?? "normal"
        scope = try container.decodeIfPresent(Scope.self, forKey: .scope)
        isActive = try container.decodeIfPresent(Bool.self, forKey: .isActive) ?? false

        if let text = try container.decodeIfPresent(String.self, forKey: .resetsAt) {
            resetsAt = Self.isoDate(from: text)
        } else {
            resetsAt = nil
        }
    }

    /// Unknown severity, so the tint falls back to the percent thresholds.
    init(kind: String, group: String, percent: Int, resetsAt: Date?) {
        self.kind = kind
        self.group = group
        self.percent = percent
        self.resetsAt = resetsAt
        severity = ""
        scope = nil
        isActive = false
    }

    static func isoDate(from text: String) -> Date? {
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFractional.date(from: text) { return date }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    var label: String {
        switch kind {
        case "session": return "Current session"
        case "weekly_all": return "All models"
        case "weekly_scoped": return scope?.model?.displayName ?? "Scoped"
        default: return UsageFormat.humanize(kind)
        }
    }

    var timeRemaining: TimeInterval? {
        guard let resetsAt else { return nil }
        let remaining = resetsAt.timeIntervalSinceNow
        return remaining > 0 ? remaining : nil
    }

    /// Weekly pace, assuming the window is the 7 days ending at `resetsAt`.
    var weeklyPace: UsagePace? {
        guard group == "weekly", let remaining = timeRemaining else { return nil }
        return UsagePace(percentUsed: percent, secondsUntilReset: remaining)
    }
}

struct UsagePace {
    static let day: TimeInterval = 86_400
    static let week: TimeInterval = 7 * day

    let percentUsed: Int
    let secondsUntilReset: TimeInterval

    var percentLeft: Double { Double(max(100 - percentUsed, 0)) }
    var daysUntilReset: Double { secondsUntilReset / Self.day }

    /// Even share of what is left over the remaining days, counting a partial last day as one.
    var percentLeftPerDay: Double { percentLeft / max(daysUntilReset, 1) }

    /// Days until the limit is hit at the average rate so far; nil before any usage.
    var projectedDaysLeft: Double? {
        let elapsedDays = (Self.week - secondsUntilReset) / Self.day
        guard percentUsed > 0, elapsedDays > 0 else { return nil }
        return percentLeft / (Double(percentUsed) / elapsedDays)
    }

    static let workdayHours = 8..<18
    static let workday: TimeInterval = TimeInterval(workdayHours.count) * 3_600

    /// Workdays (Mon-Fri, 8am-6pm local) until the limit is hit at the rate per work hour so far;
    /// nil before any usage or before any work hours have passed in the window.
    func projectedWorkdaysLeft(now: Date = Date(), calendar: Calendar = .current) -> Double? {
        let reset = now.addingTimeInterval(secondsUntilReset)
        let elapsed = Self.workSeconds(from: reset.addingTimeInterval(-Self.week), to: now, calendar: calendar)
        guard percentUsed > 0, elapsed > 0 else { return nil }
        return percentLeft / (Double(percentUsed) / elapsed) / Self.workday
    }

    func workdaysUntilReset(now: Date = Date(), calendar: Calendar = .current) -> Double {
        Self.workSeconds(from: now, to: now.addingTimeInterval(secondsUntilReset), calendar: calendar) / Self.workday
    }

    static func workSeconds(from start: Date, to end: Date, calendar: Calendar) -> TimeInterval {
        var total: TimeInterval = 0
        var day = calendar.startOfDay(for: start)
        while day < end {
            let weekday = calendar.component(.weekday, from: day)
            if (2...6).contains(weekday),
               let open = calendar.date(bySettingHour: workdayHours.lowerBound, minute: 0, second: 0, of: day),
               let close = calendar.date(bySettingHour: workdayHours.upperBound, minute: 0, second: 0, of: day) {
                total += max(0, min(close, end).timeIntervalSince(max(open, start)))
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return total
    }
}

struct UsageSnapshot: Decodable {
    let limits: [UsageLimit]

    var sessionLimit: UsageLimit? {
        limits.first { $0.kind == "session" } ?? limits.first { $0.group == "session" }
    }

    func limits(inGroup group: String) -> [UsageLimit] {
        limits.filter { $0.group == group }
    }

    var otherGroups: [String] {
        var seen = Set(["session", "weekly"])
        var ordered: [String] = []
        for limit in limits where seen.insert(limit.group).inserted {
            ordered.append(limit.group)
        }
        return ordered
    }
}

enum UsageFormat {
    /// Menu bar form: `2h31m`, or `47m` under an hour.
    static func compactRemaining(_ interval: TimeInterval) -> String {
        let totalMinutes = Int(interval / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return hours > 0 ? "\(hours)h\(minutes)m" : "\(minutes)m"
    }

    /// Dropdown form: `2 hr 31 min`, or `47 min` under an hour.
    static func spelledRemaining(_ interval: TimeInterval) -> String {
        let totalMinutes = Int(interval / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        return hours > 0 ? "\(hours) hr \(minutes) min" : "\(minutes) min"
    }

    static func resetLine(for limit: UsageLimit) -> String? {
        guard let remaining = limit.timeRemaining else { return nil }
        return "Resets in \(spelledRemaining(remaining))"
    }

    /// `~12%/day left · ~3.4 days at current pace`, or `lasts past reset` when on track.
    static func paceLine(for pace: UsagePace) -> String {
        let perDay = "~\(Int(pace.percentLeftPerDay.rounded()))%/day left"
        guard let days = pace.projectedDaysLeft else { return perDay }
        if days >= pace.daysUntilReset { return "\(perDay) · lasts past reset" }
        return "\(perDay) · ~\(String(format: "%.1f", days)) days at current pace"
    }

    /// `~1.7 / 3.0 workdays at current pace (Mon-Fri 8-6)`: workdays until the limit is hit, over workdays until reset.
    static func workdayPaceLine(for pace: UsagePace, now: Date = Date()) -> String? {
        guard let projected = pace.projectedWorkdaysLeft(now: now) else { return nil }
        let untilReset = pace.workdaysUntilReset(now: now)
        return "~\(String(format: "%.1f", projected)) / \(String(format: "%.1f", untilReset)) workdays at current pace (Mon-Fri 8-6)"
    }

    /// Menu bar form: `18% · 2h31m`.
    static func compactSession(_ limit: UsageLimit) -> String {
        guard let remaining = limit.timeRemaining else { return "\(limit.percent)%" }
        return "\(limit.percent)% · \(compactRemaining(remaining))"
    }

    static func humanize(_ identifier: String) -> String {
        let spaced = identifier.replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    static func relativeUpdated(_ date: Date) -> String {
        let elapsed = Int(max(Date().timeIntervalSince(date), 0))
        if elapsed < 10 { return "just now" }
        if elapsed < 60 { return "\(elapsed)s ago" }
        let minutes = elapsed / 60
        if minutes < 60 { return "\(minutes)m ago" }
        return "\(minutes / 60)h ago"
    }
}
