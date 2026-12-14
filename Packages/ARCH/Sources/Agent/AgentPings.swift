// Scheduled pings (docs/agents.md, Scheduled pings): an in-app session asks Arch to wake it at a date and time, or on a repeating schedule, with a message of its own, and Arch starts a turn in that session when the ping is due.
// This file holds what a ping is, how its schedule finds its next run with the calendar so that a daily time stays the same clock time across daylight saving changes, how `schedule_ping`'s arguments and the edit sheet's choices become a checked schedule, and the file that keeps pings across launches.
import AgentControl
import AI
import Foundation

/// The unit of a ping that repeats at an interval.
public enum AgentPingUnit: String, Codable, CaseIterable, Sendable {
    case minutes, hours, days

    /// The unit's length in seconds; a day counts by the calendar instead (`AgentPingSchedule.nextRun(after:calendar:)`).
    var seconds: TimeInterval {
        switch self {
        case .minutes: return 60
        case .hours: return 3_600
        case .days: return 86_400
        }
    }
}

/// When a ping runs.
public enum AgentPingSchedule: Codable, Equatable, Sendable {
    /// Once, at this moment.
    case once(at: Date)
    /// Every `every` units, counted from `from`: minutes and hours by elapsed time, days by the calendar, so that the clock time stays.
    case interval(every: Int, unit: AgentPingUnit, from: Date)
    /// Every day at this local time.
    case daily(hour: Int, minute: Int)
    /// On these weekdays, by the calendar's numbers (1 is Sunday, 7 is Saturday), at this local time.
    case weekly(weekdays: [Int], hour: Int, minute: Int)

    /// The fewest minutes between two runs of a repeating ping, and the most days.
    public static let minimumIntervalMinutes = AgentLimits.pingMinimumIntervalMinutes
    public static let maximumIntervalDays = AgentLimits.pingMaximumIntervalDays

    public var repeats: Bool {
        if case .once = self { return false }
        return true
    }

    /// The first run after `date`, or nil when the schedule has none. A local time that a daylight saving change skips runs at the next time that exists, and one that it repeats runs the first time.
    public func nextRun(after date: Date, calendar: Calendar) -> Date? {
        switch self {
        case .once(let at):
            return at > date ? at : nil
        case .interval(let every, let unit, let from):
            guard every > 0 else { return nil }
            if unit == .days {
                let elapsed = calendar.dateComponents([.day], from: from, to: date).day ?? 0
                var steps = max(1, elapsed / every)
                while let candidate = calendar.date(byAdding: .day, value: steps * every, to: from) {
                    if candidate > date { return candidate }
                    steps += 1
                }
                return nil
            }
            let step = TimeInterval(every) * unit.seconds
            var steps = max(1, Int((date.timeIntervalSince(from) / step).rounded(.down)))
            var candidate = from.addingTimeInterval(TimeInterval(steps) * step)
            while candidate <= date {
                steps += 1
                candidate = from.addingTimeInterval(TimeInterval(steps) * step)
            }
            return candidate
        case .daily(let hour, let minute):
            return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
        case .weekly(let weekdays, let hour, let minute):
            return weekdays.compactMap {
                calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0, weekday: $0), matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
            }.min()
        }
    }

    /// The schedule in English, for the agent: "once at 2026-12-20T14:00:00+09:00", "every 30 minutes", "every day at 09:00", "every Monday and Friday at 09:00".
    func sentence(calendar: Calendar) -> String {
        switch self {
        case .once(let at):
            return "once at \(AgentPingSchedule.agentDate(at, calendar: calendar))"
        case .interval(let every, let unit, _):
            let name = every == 1 ? String(unit.rawValue.dropLast()) : unit.rawValue
            return every == 1 ? "every \(name)" : "every \(every) \(name)"
        case .daily(let hour, let minute):
            return "every day at \(Self.clock(hour, minute))"
        case .weekly(let weekdays, let hour, let minute):
            var english = Calendar(identifier: .gregorian)
            english.locale = Locale(identifier: "en_US")
            let names = Self.ordered(weekdays, calendar: calendar).map { english.weekdaySymbols[$0 - 1] }
            return "every \(AppLocale.list(names, locale: Locale(identifier: "en_US"))) at \(Self.clock(hour, minute))"
        }
    }

    /// The schedule in plain words in the language Arch runs in, as the list of scheduled pings shows it: "Every day at 9:00", "Once on Dec 20 at 14:00".
    public func userSentence(calendar: Calendar = .autoupdatingCurrent, locale: Locale = AppLocale.current) -> String {
        switch self {
        case .once(let at):
            let sameYear = calendar.component(.year, from: at) == calendar.component(.year, from: Date())
            var dayStyle = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
            if !sameYear { dayStyle = dayStyle.year() }
            let day = at.formatted(dayStyle)
            let time = Self.userTime(at, calendar: calendar, locale: locale)
            return localized("Once on \(day) at \(time)")
        case .interval(let every, let unit, _):
            switch (unit, every) {
            case (.minutes, _): return localized("Every \(every) minutes")
            case (.hours, 1): return localized("Every hour")
            case (.hours, _): return localized("Every \(every) hours")
            case (.days, 1): return localized("Every day")
            case (.days, _): return localized("Every \(every) days")
            }
        case .daily(let hour, let minute):
            let time = Self.userTime(hour: hour, minute: minute, calendar: calendar, locale: locale)
            return localized("Every day at \(time)")
        case .weekly(let weekdays, let hour, let minute):
            var named = calendar
            named.locale = locale
            let names = Self.ordered(weekdays, calendar: calendar).map { named.weekdaySymbols[$0 - 1] }
            let days = AppLocale.list(names, locale: locale)
            let time = Self.userTime(hour: hour, minute: minute, calendar: calendar, locale: locale)
            // Monday to Friday, and Saturday with Sunday, read as one word each, so the line fits the sidebar.
            switch Set(weekdays) {
            case [2, 3, 4, 5, 6]: return localized("Every weekday at \(time)")
            case [1, 7]: return localized("Every weekend day at \(time)")
            default: return localized("Every \(days) at \(time)")
            }
        }
    }

    /// Weekday numbers from the calendar's first weekday on, as a week reads.
    static func ordered(_ weekdays: [Int], calendar: Calendar) -> [Int] {
        Set(weekdays).filter { (1...7).contains($0) }.sorted { ($0 - calendar.firstWeekday + 7) % 7 < ($1 - calendar.firstWeekday + 7) % 7 }
    }

    static func clock(_ hour: Int, _ minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    /// A time of day in the user's clock style.
    static func userTime(hour: Int, minute: Int, calendar: Calendar, locale: Locale) -> String {
        let date = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)) ?? Date()
        return userTime(date, calendar: calendar, locale: locale)
    }

    static func userTime(_ date: Date, calendar: Calendar, locale: Locale) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
    }

    /// A moment as results give it to the agent: ISO 8601 with the Mac's time zone offset.
    static func agentDate(_ date: Date, calendar: Calendar) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// One scheduled ping of a session.
public struct AgentPing: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var sessionID: UUID
    /// The session's Persona, whose list of scheduled pings shows it.
    public var personaID: UUID
    /// `p1`, `p2`, and so on within the session, as the agent names it.
    public var handle: String
    /// What the session receives when the ping runs.
    public var message: String
    public var schedule: AgentPingSchedule
    /// No run after this moment.
    public var until: Date?
    /// The runs left, or nil for no count.
    public var remainingRuns: Int?
    /// The next run, which stays in the past while the ping waits for its session, as during a turn.
    public var nextRun: Date
    public var isPaused: Bool
    public var createdAt: Date
    public var lastRun: Date?
    /// Whether the ping is written to disk: only a ping of a conversation Arch keeps, not one of a private window's session or of a session an outside client started.
    var isKept = true
    /// When the ping last came due and its session could not take it, in memory only; Arch then tries again after a while.
    var lastWaitedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, sessionID, personaID, handle, message, schedule, until, remainingRuns, nextRun, isPaused, createdAt, lastRun
    }

    /// After a run at `date`: one run fewer, and the next run after `date`, so that runs missed while Arch was not running or the Mac slept run once, not one by one. False once the ping has no run left. `keepsNextRun` keeps the next run, as Run Now does.
    mutating func advance(ranAt date: Date, keepsNextRun: Bool = false, calendar: Calendar) -> Bool {
        lastRun = date
        if let left = remainingRuns {
            remainingRuns = left - 1
            if left <= 1 { return false }
        }
        if keepsNextRun, nextRun > date { return true }
        guard let next = schedule.nextRun(after: date, calendar: calendar) else { return false }
        if let until, next > until { return false }
        nextRun = next
        return true
    }

    /// The ping as `list_pings` and `schedule_ping` give it to the agent.
    func row(calendar: Calendar) -> AgentJSON {
        var row: [String: AgentJSON] = ["ping": .string(handle), "message": .string(message), "schedule": .string(schedule.sentence(calendar: calendar)),
                                        "next": .string(AgentPingSchedule.agentDate(nextRun, calendar: calendar)), "paused": .bool(isPaused)]
        if let until { row["until"] = .string(AgentPingSchedule.agentDate(until, calendar: calendar)) }
        if let remainingRuns { row["runsLeft"] = .number(Double(remainingRuns)) }
        return .object(row)
    }

    func line(calendar: Calendar) -> String {
        var parts = ["\(handle): \(schedule.sentence(calendar: calendar))", "next \(AgentPingSchedule.agentDate(nextRun, calendar: calendar))"]
        if let until { parts.append("until \(AgentPingSchedule.agentDate(until, calendar: calendar))") }
        if let remainingRuns { parts.append("\(remainingRuns) \(remainingRuns == 1 ? "run" : "runs") left") }
        if isPaused { parts.append("paused by the user") }
        return parts.joined(separator: ", ") + ". Message: \(message)"
    }
}

/// A checked request for a ping: its message and schedule, its limits, and its first run.
struct AgentPingPlan: Equatable {
    var message: String
    var schedule: AgentPingSchedule
    var until: Date?
    var count: Int?
    var firstRun: Date

    /// The longest message a ping carries.
    static let maximumMessageCharacters = 2_000

    struct Problem: Error, Equatable {
        let message: String
    }

    static let weekdayNames = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// `schedule_ping`'s arguments as a plan, or the problem that the result names. A date and time without an offset is in the Mac's time zone.
    static func parse(_ arguments: [String: AgentJSON], now: Date, calendar: Calendar) throws -> AgentPingPlan {
        let message = (arguments["message"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let given = ["at", "every", "time"].filter { arguments[$0] != nil }
        guard given.count == 1 else { throw Problem(message: "schedule_ping takes one of at (once), every with unit (an interval), or time (daily, or weekly with weekdays).") }
        if arguments["unit"] != nil, given[0] != "every" { throw Problem(message: "unit goes with every.") }
        if arguments["weekdays"] != nil, given[0] != "time" { throw Problem(message: "weekdays goes with time.") }
        let schedule: AgentPingSchedule
        switch given[0] {
        case "at":
            guard let text = arguments["at"]?.stringValue, let at = date(text, calendar: calendar) else {
                throw Problem(message: "at must be an ISO 8601 date and time, such as 2026-12-20T14:00 in the Mac's time zone or 2026-12-20T14:00:00+09:00.")
            }
            schedule = .once(at: at)
        case "every":
            guard let every = arguments["every"].flatMap(wholeNumber) else { throw Problem(message: "every must be a whole number.") }
            guard let unitName = arguments["unit"]?.stringValue, let unit = AgentPingUnit(rawValue: unitName) else { throw Problem(message: "every needs unit: minutes, hours, or days.") }
            schedule = .interval(every: every, unit: unit, from: now)
        default:
            guard let text = arguments["time"]?.stringValue, let parsed = clock(text) else {
                throw Problem(message: "time must be HH:MM in 24-hour time, such as 09:00.")
            }
            let (hour, minute) = parsed
            if case .array(let values) = arguments["weekdays"] {
                var days: [Int] = []
                for value in values {
                    guard let name = value.stringValue?.lowercased(), let index = weekdayNames.firstIndex(of: name) else {
                        throw Problem(message: "weekdays are names such as monday and friday.")
                    }
                    days.append(index + 1)
                }
                schedule = .weekly(weekdays: AgentPingSchedule.ordered(days, calendar: calendar), hour: hour, minute: minute)
            } else {
                schedule = .daily(hour: hour, minute: minute)
            }
        }
        var until: Date?
        if let text = arguments["until"]?.stringValue {
            guard let date = date(text, calendar: calendar) else { throw Problem(message: "until must be an ISO 8601 date and time, such as 2026-12-31T23:59.") }
            until = date
        }
        let count = arguments["count"].flatMap(wholeNumber)
        if arguments["count"] != nil, count == nil { throw Problem(message: "count must be a whole number.") }
        return try check(message: message, schedule: schedule, until: until, count: count, now: now, calendar: calendar)
    }

    /// Checks a ping's parts, as `schedule_ping` and the edit sheet give them: a message, a time after now, an interval of at least the minimum, and limits that leave a run.
    static func check(message: String, schedule: AgentPingSchedule, until: Date?, count: Int?, now: Date, calendar: Calendar) throws -> AgentPingPlan {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { throw Problem(message: "message needs a text: what you want to receive when the ping runs.") }
        guard message.count <= maximumMessageCharacters else { throw Problem(message: "message is longer than \(maximumMessageCharacters.formatted(.number.locale(Locale(identifier: "en_US")))) characters.") }
        switch schedule {
        case .once(let at):
            guard at > now else {
                throw Problem(message: "\(AgentPingSchedule.agentDate(at, calendar: calendar)) is not after now, \(AgentPingSchedule.agentDate(now, calendar: calendar)). Give a time in the future.")
            }
            if until != nil || count != nil { throw Problem(message: "until and count apply to a repeating ping; a ping with at runs once.") }
        case .interval(let every, let unit, _):
            guard every > 0 else { throw Problem(message: "every must be at least 1.") }
            let minutes = Double(every) * unit.seconds / 60
            guard minutes >= Double(AgentPingSchedule.minimumIntervalMinutes) else {
                throw Problem(message: "A repeating ping runs at most once every \(AgentPingSchedule.minimumIntervalMinutes) minutes; every \(every) \(unit.rawValue) is shorter.")
            }
            guard minutes <= Double(AgentPingSchedule.maximumIntervalDays * 24 * 60) else {
                throw Problem(message: "A repeating ping runs at least once every \(AgentPingSchedule.maximumIntervalDays) days.")
            }
        case .daily(let hour, let minute):
            guard (0...23).contains(hour), (0...59).contains(minute) else { throw Problem(message: "time must be HH:MM in 24-hour time, such as 09:00.") }
        case .weekly(let weekdays, let hour, let minute):
            guard (0...23).contains(hour), (0...59).contains(minute) else { throw Problem(message: "time must be HH:MM in 24-hour time, such as 09:00.") }
            guard !weekdays.isEmpty, weekdays.allSatisfy({ (1...7).contains($0) }) else { throw Problem(message: "weekdays needs at least one day, such as monday.") }
        }
        if let count, count < 1 { throw Problem(message: "count must be at least 1.") }
        guard let first = schedule.nextRun(after: now, calendar: calendar) else { throw Problem(message: "This schedule has no run after now.") }
        if let until {
            guard until > now else { throw Problem(message: "until, \(AgentPingSchedule.agentDate(until, calendar: calendar)), is not after now.") }
            guard first <= until else {
                throw Problem(message: "until, \(AgentPingSchedule.agentDate(until, calendar: calendar)), comes before the first run at \(AgentPingSchedule.agentDate(first, calendar: calendar)).")
            }
        }
        return AgentPingPlan(message: message, schedule: schedule, until: until, count: count, firstRun: first)
    }

    /// An ISO 8601 date and time: with Z or an offset, or without one in the calendar's time zone; with or without seconds, and with a space or T between the date and the time.
    static func date(_ text: String, calendar: Calendar) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        let withOffset = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            withOffset.formatOptions = options
            if let date = withOffset.date(from: text) { return date }
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.isLenient = false
        for format in ["yyyy-MM-dd'T'HH:mmXXXXX", "yyyy-MM-dd HH:mmXXXXX", "yyyy-MM-dd HH:mm:ssXXXXX", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    static func wholeNumber(_ value: AgentJSON) -> Int? {
        guard case .number(let number) = value else { return nil }
        return Int(exactly: number)
    }

    /// HH:MM in 24-hour time.
    static func clock(_ text: String) -> (Int, Int)? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
              let hour = Int(parts[0]), let minute = Int(parts[1]), (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return (hour, minute)
    }
}

/// A ping's schedule as the edit sheet holds it while the user changes it.
public struct AgentPingDraft: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case once, interval, daily, weekly
    }

    public var message: String
    public var kind: Kind
    /// The date and time of a ping that runs once.
    public var date: Date
    public var every: Int
    public var unit: AgentPingUnit
    /// The time of day of a daily or weekly ping, as a date whose hour and minute count.
    public var time: Date
    public var weekdays: Set<Int>

    /// A draft of `ping`, with the other kinds' fields at their defaults.
    public init(_ ping: AgentPing, calendar: Calendar = .autoupdatingCurrent) {
        message = ping.message
        let nextHour = calendar.nextDate(after: Date(), matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? Date()
        date = nextHour
        every = 1
        unit = .hours
        time = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: 9, minute: 0)) ?? Date()
        weekdays = [2]
        switch ping.schedule {
        case .once(let at):
            kind = .once
            date = at
        case .interval(let every, let unit, _):
            kind = .interval
            self.every = every
            self.unit = unit
        case .daily(let hour, let minute):
            kind = .daily
            time = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)) ?? time
        case .weekly(let days, let hour, let minute):
            kind = .weekly
            weekdays = Set(days)
            time = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)) ?? time
        }
    }

    /// Why Save cannot keep the draft for `ping`, in the language Arch runs in, or nil when it can. A schedule the user did not change needs no new check.
    public func problem(for ping: AgentPing, now: Date, calendar: Calendar = .autoupdatingCurrent) -> String? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return localized("Write the message the session receives.") }
        if text.count > AgentPingPlan.maximumMessageCharacters { return localized("The message is too long.") }
        let schedule = schedule(now: now, calendar: calendar)
        if case .interval(let every, let unit, _) = schedule, case .interval(every, unit, _) = ping.schedule { return nil }
        if schedule == ping.schedule { return nil }
        switch schedule {
        case .once(let at):
            if at <= now { return localized("Choose a time after now.") }
        case .interval(let every, let unit, _):
            let minutes = Double(every) * unit.seconds / 60
            if minutes < Double(AgentPingSchedule.minimumIntervalMinutes) { return localized("A repeating ping runs at most once every \(AgentPingSchedule.minimumIntervalMinutes) minutes.") }
            if minutes > Double(AgentPingSchedule.maximumIntervalDays * 24 * 60) { return localized("A repeating ping runs at least once every \(AgentPingSchedule.maximumIntervalDays) days.") }
        case .weekly(let days, _, _):
            if days.isEmpty { return localized("Choose at least one day.") }
        case .daily:
            break
        }
        if let until = ping.until, schedule.repeats, let first = schedule.nextRun(after: now, calendar: calendar), first > until {
            return localized("The ping\u{2019}s end comes before its first run.")
        }
        return nil
    }

    /// The schedule the draft names; an interval counts from `now`.
    public func schedule(now: Date, calendar: Calendar = .autoupdatingCurrent) -> AgentPingSchedule {
        let parts = calendar.dateComponents([.hour, .minute], from: time)
        let hour = parts.hour ?? 9, minute = parts.minute ?? 0
        switch kind {
        case .once:
            let whole = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            return .once(at: calendar.date(from: whole) ?? date)
        case .interval: return .interval(every: every, unit: unit, from: now)
        case .daily: return .daily(hour: hour, minute: minute)
        case .weekly: return .weekly(weekdays: AgentPingSchedule.ordered(Array(weekdays), calendar: calendar), hour: hour, minute: minute)
        }
    }
}

/// The scheduled pings of the conversations Arch keeps, in one file next to the kept conversations, readable only by the user.
struct AgentPingFile: Codable, Equatable {
    var pings: [AgentPing] = []
    /// The handles each session has given, so that a cancelled ping's handle is not given again.
    var handleCounts: [String: Int] = [:]
}

final class AgentPingStore {
    let fileURL: URL
    private let queue = DispatchQueue(label: "xyz.taeyoon.arch.agent-pings", qos: .utility)

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// The kept pings, or none when the file is missing or does not read. A file that does not read, as one a newer version wrote, is set aside as `Pings.json.unreadable` before Arch starts over, so the next save does not overwrite it.
    func load() -> AgentPingFile {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: fileURL) else { return AgentPingFile() }
        guard let file = try? decoder.decode(AgentPingFile.self, from: data) else {
            let aside = fileURL.appendingPathExtension("unreadable")
            try? FileManager.default.removeItem(at: aside)
            try? FileManager.default.moveItem(at: fileURL, to: aside)
            return AgentPingFile()
        }
        return file
    }

    func save(_ file: AgentPingFile) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(file) else { return }
        let url = fileURL
        queue.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    /// Waits for queued writes, as tests and quitting need.
    func finishWrites() {
        queue.sync {}
    }
}
