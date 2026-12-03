// The time after onboarding when the composer suggests setup tasks in place of its general suggestions (`docs/onboarding.md`, Setup suggestions).
import Foundation

/// Whether Arch is new to the user, for the composer's suggestions. It opens when the onboarding shown at a first launch ends, not when onboarding reopened from Help ▸ Welcome to Arch ends, and stays open for `days` days or until the user starts `taskLimit` tasks from the composer outside private windows and the Agents Persona, whichever comes first. Both values are kept in Arch's defaults. A profile that never shows onboarding never opens it.
public struct AgentSetupSuggestionWindow {
    static let startKey = "ARCHSetupSuggestionsStart"
    static let taskCountKey = "ARCHSetupSuggestionsTaskCount"
    /// How long the window stays open after onboarding ends.
    public static let days = 14
    /// How many tasks started from the composer close the window early.
    public static let taskLimit = 3

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Opens the window at `date` the first time only. The app shell calls it only when a first run's onboarding ends.
    public func open(at date: Date) {
        guard defaults.object(forKey: Self.startKey) == nil else { return }
        defaults.set(date, forKey: Self.startKey)
    }

    /// Whether the composer shows setup suggestions at `date`.
    public func isOpen(at date: Date) -> Bool {
        guard let start = defaults.object(forKey: Self.startKey) as? Date, defaults.integer(forKey: Self.taskCountKey) < Self.taskLimit else { return false }
        return date >= start && date < start.addingTimeInterval(TimeInterval(Self.days) * 24 * 60 * 60)
    }

    /// Counts a task started from the composer while the window is open at `date`.
    public func recordTaskStarted(at date: Date) {
        guard isOpen(at: date) else { return }
        defaults.set(defaults.integer(forKey: Self.taskCountKey) + 1, forKey: Self.taskCountKey)
    }
}
