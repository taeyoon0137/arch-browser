// An in-app session's watches on tabs (docs/agents.md, Watches): watch_tab names a tab and a condition, and the service checks the tab's page every interval and tells the agent when the condition holds.
// A watch reads the page as read_text does, so it sees only tabs the session may read and pages agents read, and it ends when its tab closes or leaves the session.
import AgentControl
import ARCHEngine
import Foundation

/// What a watch waits for.
enum AgentWatchCondition: Equatable {
    /// A text appears in the page.
    case text(String)
    /// A text is no longer in the page.
    case textGone(String)
    /// The tab's address, as results show it, contains a text.
    case url(String)
    /// The page's text differs from the previous check.
    case changes

    /// The condition as `list_watches` and the watch's result say it.
    var sentence: String {
        switch self {
        case .text(let text): return "the text \u{201C}\(text)\u{201D} appears"
        case .textGone(let text): return "the text \u{201C}\(text)\u{201D} is gone"
        case .url(let text): return "its address contains \u{201C}\(text)\u{201D}"
        case .changes: return "its text changes"
        }
    }

    /// What happened, when the page meets the condition; `previous` is the page at the check before, which `changes` compares.
    func fired(_ page: AgentWatchPage, previous: AgentWatchPage?) -> String? {
        switch self {
        case .text(let text):
            return page.contains(text) ? "the text \u{201C}\(text)\u{201D} appeared" : nil
        case .textGone(let text):
            return page.contains(text) ? nil : "the text \u{201C}\(text)\u{201D} is gone"
        case .url(let text):
            guard let url = page.url, AgentAddress.reduced(url).absoluteString.contains(text) else { return nil }
            return "its address contains \u{201C}\(text)\u{201D}"
        case .changes:
            guard let previous, previous.text != page.text else { return nil }
            return "its text changed"
        }
    }
}

/// A tab's page as a watch sees it: its address and its readable text.
struct AgentWatchPage: Equatable {
    var url: URL?
    var text: String

    func contains(_ text: String) -> Bool {
        self.text.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// One watch of a session.
struct AgentTabWatch: Equatable {
    /// `w1`, `w2`, and so on within the session.
    let id: String
    let tabID: UUID
    let handle: String
    let condition: AgentWatchCondition
    /// Seconds between checks.
    let interval: Int
    let repeats: Bool
    let note: String?

    var row: AgentJSON {
        var row: [String: AgentJSON] = ["watch": .string(id), "tab": .string(handle), "condition": .string(condition.sentence), "intervalSeconds": .number(Double(interval)), "repeat": .bool(repeats)]
        if let note { row["note"] = .string(note) }
        return .object(row)
    }
}

extension AgentToolHost {
    /// The one condition `watch_tab`'s arguments name.
    static func watchCondition(_ arguments: [String: AgentJSON]) -> Resolved<AgentWatchCondition> {
        let given = ["text", "text_gone", "url", "changes"].filter { arguments[$0] != nil }
        guard given.count == 1 else { return .outcome(error("invalidArguments", "watch_tab takes one of text, text_gone, url, or changes.")) }
        switch given[0] {
        case "changes":
            guard arguments["changes"] == .bool(true) else { return .outcome(error("invalidArguments", "changes must be true.")) }
            return .value(.changes)
        default:
            guard let text = arguments[given[0]]?.stringValue, !text.isEmpty else { return .outcome(error("invalidArguments", "\(given[0]) needs a text.")) }
            return .value(given[0] == "text" ? .text(text) : given[0] == "text_gone" ? .textGone(text) : .url(text))
        }
    }

    /// The tab's page now, or the outcome that ends the watch: the tab closed or left the session, or shows a page agents do not read. A tab without its page loads it first, as a tool call on it does.
    func watchPage(_ tabID: UUID, handle: String, client: AgentToolClient, state: AgentGrantState) async -> Resolved<AgentWatchPage> {
        guard var current = host.tabs(withIDs: [tabID]).first else { return .outcome(Self.error("tabNotFound", "\(handle) closed.")) }
        if !current.isLoaded, mayStillRead(current, client, state: state) {
            await host.loadPage(of: tabID)
            guard let loaded = host.tabs(withIDs: [tabID]).first else { return .outcome(Self.error("tabNotFound", "\(handle) closed.")) }
            current = loaded
        }
        switch await read(current, handle: handle, mayReadTab: { mayStillRead($0, client, state: state) }) {
        case .value(let content): return .value(AgentWatchPage(url: current.url, text: content.text))
        case .outcome(let failure): return .outcome(failure)
        }
    }
}
