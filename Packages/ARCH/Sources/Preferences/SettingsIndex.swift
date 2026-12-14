// The Settings window's local search (`docs/plan.md`, Settings window): an index of every page, group, row, and action by its label, its former labels, and words a person may think of, which a result opens by selecting the page, opening the detail screen, unfolding the groups around the row, and pointing at it.
// Search reads no setting's value and sends nothing anywhere. Each page lists its own entries in its own file, `SettingsIndex+<Page>.swift`.
import Foundation

/// One place a search can open: a row, a group, or a page.
struct SettingsSearchItem: Identifiable, Hashable {
    /// The row's anchor, unique in the window, which `settingsAnchor(_:)` marks in the page.
    let id: String
    /// The label the row shows.
    let title: String
    /// Where it lives, from its page down, as the result shows it: "AI › Agent Tasks".
    let path: [String]
    let section: SettingsSection
    /// The detail screen that holds the row, if it is not on the page itself.
    var route: SettingsRoute?
    /// Detail screens opened beyond `route`, in order, for a row on a screen that another detail screen opens.
    var deeperRoutes: [SettingsRoute] = []
    /// The named disclosures around the row, outermost first, which a result unfolds.
    var disclosures: [String] = []
    /// Former labels and words people use for it, in any language.
    var keywords: [String] = []
    /// A line from the row's explanation, shown under a result and matched after labels.
    var detail: String?

    var breadcrumb: String { path.joined(separator: " \u{203A} ") }
}

/// The index the search reads, every page's entries in sidebar order.
enum SettingsIndex {
    /// Every page's entries in sidebar order; each page's file supplies its own list.
    static var all: [SettingsSearchItem] {
        general + search + tabsAndAppearance + websites + extensions + ai + automation + sync + shortcuts + about
    }

    /// The entries whose text holds every word of `query`, best first: an exact label, then a label's start, then another word of the label, a keyword, or the explanation; ties keep sidebar and row order. An empty query finds nothing.
    static func results(for query: String, in items: [SettingsSearchItem] = all) -> [SettingsSearchItem] {
        let tokens = normalized(query).split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return [] }
        let whole = tokens.joined(separator: " ")
        var ranked: [(rank: Int, order: Int, item: SettingsSearchItem)] = []
        for (order, item) in items.enumerated() {
            let title = normalized(item.title)
            let rest = ([title] + item.path.map(normalized) + item.keywords.map(normalized) + [item.detail.map(normalized) ?? ""]).joined(separator: " ")
            guard tokens.allSatisfy({ rest.contains($0) }) else { continue }
            let rank: Int
            if title == whole { rank = 0 }
            else if title.hasPrefix(whole) { rank = 1 }
            else if tokens.allSatisfy({ title.contains($0) }) { rank = 2 }
            else { rank = 3 }
            ranked.append((rank, order, item))
        }
        return ranked.sorted { ($0.rank, $0.order) < ($1.rank, $1.order) }.map(\.item)
    }

    /// Text without case, accents, or extra spaces, so that "Mic" finds "mic" and "Résumé" finds "resume".
    static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
