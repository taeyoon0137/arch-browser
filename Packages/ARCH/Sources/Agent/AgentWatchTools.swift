// An in-app session's watches on tabs (docs/agents.md, Watches): watch_tab names a tab and a condition, and the service checks the tab's page each time it may have changed, as the page and the host report it (`AgentPageSignal`), and tells the agent when the condition holds.
// A watch reads the page as read_text does, with the text of the same-origin frames a snapshot reads, so it sees only tabs the session may read and pages agents read. It ends quietly, with a notice in the transcript and no turn, when the user closes its tab, takes the tab out of the session, or stops the session; a check that fails for a moment, as on a page that does not answer or changes during the read, is tried again an interval later, or sooner at the page's next change.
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

    /// The condition as the panel's watch strip says it to the user, in the language Arch runs in.
    func userSentence(repeats: Bool) -> String {
        switch (self, repeats) {
        case (.text(let text), false): return localized("Until \u{201C}\(text)\u{201D} appears")
        case (.text(let text), true): return localized("Each time \u{201C}\(text)\u{201D} appears")
        case (.textGone(let text), false): return localized("Until \u{201C}\(text)\u{201D} is gone")
        case (.textGone(let text), true): return localized("Each time \u{201C}\(text)\u{201D} is gone")
        case (.url(let text), false): return localized("Until the address contains \u{201C}\(text)\u{201D}")
        case (.url(let text), true): return localized("Each time the address contains \u{201C}\(text)\u{201D}")
        case (.changes, false): return localized("Until the page changes")
        case (.changes, true): return localized("Each time the page changes")
        }
    }

    /// What happened, when the page meets the condition; `previous` is the page at the check before, which `changes` compares.
    func fired(_ page: AgentWatchPage, previous: AgentWatchPage?) -> String? {
        if let previous, fired(previous, previous: nil) != nil { return nil }
        switch self {
        case .text(let text):
            return page.contains(text) ? "the text \u{201C}\(text)\u{201D} appeared" : nil
        case .textGone(let text):
            // Text may still be in a frame the check could not read, so it counts as gone only when every visible frame was read.
            return page.contains(text) || page.hasUnreadFrames ? nil : "the text \u{201C}\(text)\u{201D} is gone"
        case .url(let text):
            guard let url = page.url, AgentAddress.reduced(url).absoluteString.contains(text) else { return nil }
            return "its address contains \u{201C}\(text)\u{201D}"
        case .changes:
            guard let previous, previous.text != page.text else { return nil }
            return "its text changed"
        }
    }
}

/// A tab's page as a watch sees it: its address and its readable text, the main frame's and then its same-origin frames', as a snapshot reads them.
struct AgentWatchPage: Equatable {
    var url: URL?
    var text: String
    /// Whether a visible frame's text could not be read: a frame of another site, or frames the page script could not reach. A text that is not found may then still be in the page.
    var hasUnreadFrames = false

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
    /// The tab's name when the watch began, which notices use once the tab has closed.
    let tabName: String
    let condition: AgentWatchCondition
    /// The fewest seconds between two firings of a repeating watch, and the wait before a failed check is tried again; changes of the page wake the checks.
    let interval: Int
    let repeats: Bool
    let note: String?

    var row: AgentJSON {
        var row: [String: AgentJSON] = ["watch": .string(id), "tab": .string(handle), "condition": .string(condition.sentence), "intervalSeconds": .number(Double(interval)), "repeat": .bool(repeats)]
        if let note { row["note"] = .string(note) }
        return .object(row)
    }

    /// How the transcript and the step name a tab for the user: its title, or else its address's host, never the handle the agent uses.
    static func name(of tab: AgentTabInfo) -> String {
        let title = tab.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        if let host = tab.url?.host(), !host.isEmpty { return host }
        return tab.url?.absoluteString ?? ""
    }
}

/// One of a session's watches as the panel lists it: the tab by its title, never the agent's handle, what the watch waits for, and its interval.
struct AgentWatchRow: Equatable, Identifiable {
    let id: String
    let tabName: String
    let condition: String
    let interval: Int
}

/// What ended a handoff by itself: the condition the page met, or nil while none has.
@MainActor final class AgentHandOffReach {
    var what: String?
}

/// Why a check of a watch's tab failed, and what the watch does then.
enum AgentWatchFailure: Equatable {
    /// The user closed the tab: the watch ends without waking the agent.
    case tabClosed
    /// The tab is no longer one the session may read, as when the user took it back or stopped sharing it: the watch ends without waking the agent.
    case tabLeftSession
    /// The page did not answer or changed during the read, or the session is taken over or between turns: the check is tried again (`AgentPageSignal.wake(after:)`).
    case retry

    /// `isCurrent` is whether the session still runs the check's client, which a take-over, Stop, or a new turn changes.
    init(code: String?, isCurrent: Bool) {
        guard isCurrent else {
            self = .retry
            return
        }
        switch code {
        case "tabNotFound": self = .tabClosed
        case AgentRule.p17.rawValue: self = .tabLeftSession
        default: self = .retry
        }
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

    /// The conditions `hand_to_user`'s done_when_text, done_when_text_gone, and done_when_url name, any of which ends the handoff as Done; none when it names none.
    static func handOffConditions(_ arguments: [String: AgentJSON]) -> Resolved<[AgentWatchCondition]> {
        var conditions: [AgentWatchCondition] = []
        for (name, condition) in [("done_when_text", AgentWatchCondition.text), ("done_when_text_gone", AgentWatchCondition.textGone), ("done_when_url", AgentWatchCondition.url)] {
            guard let value = arguments[name] else { continue }
            guard let text = value.stringValue, !text.isEmpty else { return .outcome(error("invalidArguments", "\(name) needs a text.")) }
            conditions.append(condition(text))
        }
        return .value(conditions)
    }

    /// Checks the handed tab each time its page may have changed (`AgentPageSignal`), reading it as `watch_tab` does, and answers the card Done once the page meets one of `conditions`, which `reached` then holds.
    /// The call cancels the check once the card ends, however it ends, and the check ends when the tab closes or leaves the client; a check while the session's turn has ended or the user holds it, or one that fails for a moment, is tried again a watch interval later, or sooner at the page's next change.
    func checkHandOff(_ cardID: UUID, tab tabID: UUID, handle: String, conditions: [AgentWatchCondition], reached: AgentHandOffReach, client: AgentToolClient, state: AgentGrantState) -> Task<Void, Never>? {
        guard !conditions.isEmpty else { return nil }
        let pause = Duration.seconds(AgentLimits.watchDefaultIntervalSeconds)
        // The user acts in the tab meanwhile, so a check reads it as a watch does, without the agent's glow and controls there, which would also let the session decide the page's dialogs (`AgentService.actingSession(onUserTab:)`).
        var quiet = self
        quiet.actingOwnerID = nil
        let reader = quiet
        let signal = AgentPageSignal(host: host, tabID: tabID)
        // The first check finds a page that already meets a condition.
        signal.wake()
        return Task {
            defer { signal.end() }
            for await _ in signal.wakes {
                await signal.settleBeforeCheck()
                guard !Task.isCancelled else { return }
                // The card opens just after the check starts, and the call cancels the check once its card has ended.
                guard approvals.isPending(cardID), client.isCurrent else {
                    signal.wake(after: pause)
                    continue
                }
                switch await reader.watchPage(tabID, handle: handle, client: client, state: state) {
                case .outcome(let failure):
                    if AgentWatchFailure(code: failure.result.code, isCurrent: true) != .retry { return }
                    signal.wake(after: pause)
                case .value(let page):
                    guard !Task.isCancelled, approvals.isPending(cardID), let what = conditions.lazy.compactMap({ $0.fired(page, previous: nil) }).first else { continue }
                    reached.what = what
                    if await !approvals.answer(cardID, with: .done("")) { reached.what = nil }
                    return
                }
            }
        }
    }

    /// The tab's page now, or why it could not be read: the tab closed or left the session (`AgentWatchFailure`), or does not answer, or changed pages during the read. A tab without its page loads it first, as a tool call on it does.
    func watchPage(_ tabID: UUID, handle: String, client: AgentToolClient, state: AgentGrantState) async -> Resolved<AgentWatchPage> {
        guard var current = host.tabs(withIDs: [tabID]).first else { return .outcome(Self.error("tabNotFound", "\(handle) closed.")) }
        if !current.isLoaded, mayStillRead(current, client, state: state) {
            await host.loadPage(of: tabID)
            guard let loaded = host.tabs(withIDs: [tabID]).first else { return .outcome(Self.error("tabNotFound", "\(handle) closed.")) }
            current = loaded
        }
        let content: EngineReadableContent
        switch await read(current, handle: handle, mayReadTab: { mayStillRead($0, client, state: state) }) {
        case .value(let read): content = read
        case .outcome(let failure): return .outcome(failure)
        }
        // The main frame's read leaves frames out, so the frames' text comes from the page script, which reads the same-origin frames a snapshot reads.
        var page = AgentWatchPage(url: current.url, text: content.text)
        switch await pageScript(.frameText(limit: max(0, AgentLimits.readTextMaximumCharacters - content.text.count)), in: current, as: AgentFrameText.self, handle: handle) {
        case .value(let frames):
            guard URL(string: frames.url) == content.url, let now = host.tabs(withIDs: [tabID]).first, now.documentID == current.documentID, now.url == current.url else {
                return .outcome(Self.error("pageChanged", "\(handle) changed pages during the read."))
            }
            guard mayStillRead(now, client, state: state) else { return .outcome(Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle))) }
            page.text = ([content.text] + frames.frames).filter { !$0.isEmpty }.joined(separator: "\n\n")
            page.hasUnreadFrames = frames.unread > 0
        case .outcome(let failure):
            // A page that does not answer is tried again; a page the script cannot run in, as an engine's own page, gives its main frame's text with its frames unread.
            guard failure.result.code == "unreadable" else { return .outcome(failure) }
            page.hasUnreadFrames = true
        }
        return .value(page)
    }
}

/// The page script's `frameText`: the text of each same-origin frame that has some, and the number of visible frames of other sites.
struct AgentFrameText: Decodable {
    var url: String
    var frames: [String]
    var unread: Int
}
