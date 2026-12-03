// What Clear History asks and what it clears: a time range and, with more than one Persona, the window's Persona or every Persona. The app asks with its own card over the browser window (`BrowserWindowModel.confirmClearHistory`), which this module cannot draw.
import Foundation

/// A Persona offered by the history deletion question.
public struct HistoryPersona: Hashable, Identifiable {
    public let id: UUID
    public let name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// Clear History's words and choices, and the clearing the user chose.
public struct HistoryClearQuestion {
    public let title: String
    public let message: String
    public let action: String
    /// The time ranges, the last hour first; the first is chosen at first.
    public let rangeTitles: [String]
    /// The window's Persona and every Persona, the first chosen at first, or nil with one Persona.
    public let scopeTitles: [String]?
    private let persona: UUID?

    public init(persona: UUID, personas: [HistoryPersona]) {
        let selectedPersona = personas.first { $0.id == persona } ?? personas.first
        self.persona = selectedPersona?.id
        title = localized("Clear History")
        action = localized("Clear History")
        rangeTitles = HistoryClearRange.allCases.map(\.title)
        if personas.count > 1 {
            scopeTitles = [localized("In \u{201C}\(selectedPersona?.name ?? "")\u{201D}"), localized("In Every Persona")]
            message = localized("Clearing removes the pages last visited in this range from browsing history and address suggestions, in the Persona you choose or in every Persona.")
        } else {
            scopeTitles = nil
            message = localized("Clearing removes the pages last visited in this range from browsing history and address suggestions.")
        }
    }

    /// Clears the range at `rangeIndex` in the scope at `scopeIndex`. With one Persona, it includes visits from Personas deleted since launch, as the global command always has.
    public func clear(store: HistoryStore, rangeIndex: Int, scopeIndex: Int?, now: Date = Date(), calendar: Calendar = .current) {
        let ranges = HistoryClearRange.allCases
        guard ranges.indices.contains(rangeIndex) else { return }
        let scope = scopeTitles != nil && scopeIndex == 0 ? persona : nil
        if let start = ranges[rangeIndex].start(now: now, calendar: calendar) {
            store.removeEntries(since: start, in: scope)
        } else {
            store.clear(persona: scope)
        }
    }
}

/// A time range the user can clear, ending now.
private enum HistoryClearRange: CaseIterable {
    case lastHour
    case today
    case todayAndYesterday
    case all

    var title: String {
        switch self {
        case .lastHour: return localized("The Last Hour")
        case .today: return localized("Today")
        case .todayAndYesterday: return localized("Today and Yesterday")
        case .all: return localized("All History")
        }
    }

    /// The earliest last visit to remove, or `nil` for all history.
    func start(now: Date, calendar: Calendar) -> Date? {
        switch self {
        case .lastHour: return now.addingTimeInterval(-3600)
        case .today: return calendar.startOfDay(for: now)
        case .todayAndYesterday: return calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now))
        case .all: return nil
        }
    }
}
