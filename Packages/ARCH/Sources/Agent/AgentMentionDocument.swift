// Tab mentions retain the document the user selected; ordinary text cannot create a tab reference.
import Foundation
import Combine

/// The owning draft keeps exact mention ranges across editor mounts, including tabs with the same title.
@MainActor public final class AgentMentionDraft: ObservableObject {
    var document = AgentMentionDocument(text: "")

    public init() {}
}

struct AgentMentionDocument {
    struct Token: Equatable {
        var tab: AgentTabInfo
        var range: NSRange
        var text: String
    }

    struct Query: Equatable {
        var range: NSRange
        var text: String
    }

    private(set) var text: String
    private(set) var tokens: [Token] = []

    init(text: String) { self.text = text }

    var selectedTabs: [AgentTabInfo] {
        var seen: Set<UUID> = []
        return tokens.sorted { $0.range.location < $1.range.location }.compactMap { seen.insert($0.tab.id).inserted ? $0.tab : nil }
    }

    static func title(of tab: AgentTabInfo) -> String {
        let title = tab.title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return title.isEmpty ? (tab.url?.host ?? tab.url?.absoluteString ?? localized("Tab")) : title
    }

    static func matches(_ query: String, tabs: [AgentTabInfo], currentTabID: UUID?) -> [AgentTabInfo] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = tabs.filter { query.isEmpty || ($0.title + " " + ($0.url?.absoluteString ?? "")).localizedStandardContains(query) }
        return matches.filter { $0.id == currentTabID } + matches.filter { $0.id != currentTabID }
    }

    mutating func update(_ next: String) {
        guard next != text else { return }
        let old = Array(text.utf16), new = Array(next.utf16)
        var start = 0, oldEnd = old.count, newEnd = new.count
        while start < oldEnd, start < newEnd, old[start] == new[start] { start += 1 }
        while oldEnd > start, newEnd > start, old[oldEnd - 1] == new[newEnd - 1] { oldEnd -= 1; newEnd -= 1 }
        replace(in: NSRange(location: start, length: oldEnd - start),
                with: (next as NSString).substring(with: NSRange(location: start, length: newEnd - start)))
    }

    /// Native edits supply their exact range so deleting one of two identical mentions keeps the right tab ID.
    mutating func replace(in range: NSRange, with replacement: String) {
        guard range.location != NSNotFound, NSMaxRange(range) <= (text as NSString).length else { return }
        let next = (text as NSString).replacingCharacters(in: range, with: replacement)
        let shift = (replacement as NSString).length - range.length
        let source = next as NSString
        tokens = tokens.compactMap { token in
            var token = token
            if NSMaxRange(token.range) <= range.location {} else if token.range.location >= NSMaxRange(range) {
                token.range.location += shift
            } else { return nil }
            guard NSMaxRange(token.range) <= source.length, source.substring(with: token.range) == token.text,
                  isTokenBoundary(token.range, in: source) else { return nil }
            return token
        }
        text = next
    }

    mutating func retain(_ selectedTabs: [AgentTabInfo]) {
        tokens.removeAll { token in !selectedTabs.contains { $0.showsSameDocument(as: token.tab) } }
    }

    func query(at selection: NSRange) -> Query? {
        let source = text as NSString
        guard selection.location != NSNotFound, NSMaxRange(selection) <= source.length else { return nil }
        let before = source.substring(to: selection.location) as NSString
        let range = before.range(of: "(?:^|\\s)@([^@\\n]*)$", options: .regularExpression)
        guard range.location != NSNotFound else { return nil }
        let matched = before.substring(with: range) as NSString
        let at = range.location + matched.range(of: "@").location
        guard !tokens.contains(where: { $0.range.location == at }) else { return nil }
        return Query(range: NSRange(location: at, length: NSMaxRange(selection) - at), text: before.substring(from: at + 1))
    }

    /// Returns the caret after replacing only the current query and selection.
    mutating func insert(_ tab: AgentTabInfo, at selection: NSRange) -> NSRange? {
        guard let query = query(at: selection) else { return nil }
        let source = text as NSString
        let suffix = source.substring(from: NSMaxRange(query.range))
        let token = "@" + Self.title(of: tab)
        let insertion = token + (suffix.first?.isWhitespace == true ? "" : " ")
        replace(in: query.range, with: insertion)
        tokens.append(Token(tab: tab, range: NSRange(location: query.range.location, length: (token as NSString).length), text: token))
        return NSRange(location: query.range.location + (insertion as NSString).length, length: 0)
    }

    private func isTokenBoundary(_ range: NSRange, in source: NSString) -> Bool {
        let before = range.location == 0 || source.substring(with: NSRange(location: range.location - 1, length: 1)).first?.isWhitespace == true
        let after = NSMaxRange(range) == source.length || source.substring(from: NSMaxRange(range)).first.map { $0.isWhitespace || $0.isPunctuation } == true
        return before && after
    }
}
