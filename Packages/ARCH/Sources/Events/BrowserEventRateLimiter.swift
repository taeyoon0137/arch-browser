// An owner's event runs within a minute, by subject and in all (`docs/hooks.md`, Loop protection). An owner that sets no cap, the default, runs for every event; the plugin manager applies it to each plugin's events. The hook registry runs every hook for every event it matches.
import Foundation

/// Counts one owner's event runs within a rolling minute by subject and in total, against the caps its owner set.
public struct BrowserEventRateLimiter: Sendable {
    public static let window: TimeInterval = 60

    /// Whether a run fits both limits or exceeds one of them.
    public enum Admission: Equatable, Sendable {
        case allowed, overSubject, overOwner
    }

    /// A counted run: its event subject and when it was counted.
    private struct Admitted: Sendable {
        var subject: UUID
        var date: Date
    }

    /// The runs for one subject within a minute, or nil for no cap.
    public let runsPerSubject: Int?
    /// The runs in all within a minute, or nil for no cap.
    public let runsPerOwner: Int?
    private var admitted: [String: [Admitted]] = [:]

    /// A limiter with no cap unless its owner gives one.
    public init(runsPerSubject: Int? = nil, runsPerOwner: Int? = nil) {
        self.runsPerSubject = runsPerSubject
        self.runsPerOwner = runsPerOwner
    }

    /// Counts a run of `owner`, such as a plugin's scheduler owner, for the event subject at `date` while both caps leave room. Runs past a cap are not counted. Without caps every run is allowed and nothing is counted.
    public mutating func admit(_ owner: String, subject: UUID, at date: Date) -> Admission {
        guard runsPerSubject != nil || runsPerOwner != nil else { return .allowed }
        var recent = (admitted[owner] ?? []).filter { date.timeIntervalSince($0.date) < Self.window }
        defer { admitted[owner] = recent.isEmpty ? nil : recent }
        if let runsPerSubject, recent.filter({ $0.subject == subject }).count >= runsPerSubject { return .overSubject }
        if let runsPerOwner, recent.count >= runsPerOwner { return .overOwner }
        recent.append(Admitted(subject: subject, date: date))
        return .allowed
    }

    /// Forgets the owner's runs.
    public mutating func reset(_ owner: String) {
        admitted[owner] = nil
    }
}
