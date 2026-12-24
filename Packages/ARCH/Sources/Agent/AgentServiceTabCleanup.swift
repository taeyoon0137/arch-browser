// Closes the agent tabs that nobody uses any more, whose folder goes with its last tab (docs/agents.md, In the browser ▸ Agent folders).
import AgentControl
import Foundation

/// An open agent tab, for the check that closes the ones no longer used.
public struct AgentOpenTab: Equatable, Sendable {
    public var id: UUID
    public var ownerID: UUID
    /// A window shows the tab, its page plays or captures, the user opened it and has yet to see it, or it was opened without a time limit.
    public var isInUse: Bool
    /// The latest typing in the page, by the user or an agent.
    public var lastTypedAt: Date?

    public init(id: UUID, ownerID: UUID, isInUse: Bool, lastTypedAt: Date? = nil) {
        self.id = id
        self.ownerID = ownerID
        self.isInUse = isInUse
        self.lastTypedAt = lastTypedAt
    }
}

/// When an agent tab was last used, and by which program when an outside client's call used it.
struct AgentTabUse {
    var date: Date
    /// When the owner's last call that typed in the tab ended. What was typed later is the user's, who may still want it.
    var calledAt: Date?
    /// The user typed in the document before a call of the owner did.
    var hasUserDraft = false
    /// The tab was in use at a check, as when the user looked at it.
    var wasSeen = false
    var program: AgentProcess?
    /// When a check first found that the program quit or the owner's access ended.
    var endedAt: Date?
}

/// The minutes until each unused agent tab closes, for the sidebar. A tab that someone uses has none. Apart from the service, so that a passing minute redraws only what shows it.
@MainActor public final class AgentTabClosings: ObservableObject {
    @Published public internal(set) var minutes: [UUID: Int] = [:]
}

/// Whose tabs an agent folder holds. A run is one that a hook started inside Arch.
public enum AgentFolderOwner {
    case session, program, plugin, run
}

extension AgentService {
    /// Whose folder `ownerID` names. An owner that is none of the others is a program, also after its access ended.
    public func folderOwner(_ ownerID: UUID) -> AgentFolderOwner {
        if session(withID: ownerID) != nil { return .session }
        if pluginGrants.contains(where: { $0.id == ownerID }) { return .plugin }
        // A program's own runs work under its grant.
        return runService?.isRunning(for: ownerID) == true && !grants.contains { $0.id == ownerID } ? .run : .program
    }

    /// How long an agent tab stays without use: long enough for the user to read an answer and ask for more.
    static let unusedTabLifetime: TimeInterval = 30 * 60
    /// How long it still stays at most once the program that used it last has quit or the owner's access has ended, so that a page a short run opened for the user can still be seen. A tab the user has seen keeps the full time.
    static let endedOwnerTabLifetime: TimeInterval = 5 * 60
    /// A longer gap between two checks, which run every 30 seconds, means the Mac slept, and that time counts as no one's.
    static let longestCheckGap: TimeInterval = 2 * 60

    /// The calls that wait while the user may type in the tab, and type nothing themselves.
    private static let waitingTools: Set<String> = ["hand_to_user", "wait_for"]

    /// The latest typing in the tab a call is about to use, for `noteTabUse`.
    func lastTyping(before call: AgentToolCall, handles: AgentGrantState?) -> Date? {
        guard let handle = call.arguments["tab"]?.stringValue, let id = handles?.handles.tabs.id(for: handle) else { return nil }
        return host.openAgentTabs().first { $0.id == id }?.lastTypedAt
    }

    /// Notes the tab that a call used or opened. `typedAt` is the latest typing there before the call, which the call's own typing must not cover when it was the user's.
    func noteTabUse(by call: AgentToolCall, result: AgentToolResult, handles: AgentGrantState?, typedAt: Date?, program: AgentProcess? = nil) {
        guard let handle = result.structured?["tab"]?.stringValue ?? call.arguments["tab"]?.stringValue, let id = handles?.handles.tabs.id(for: handle) else { return }
        let now = dependencies.now()
        var use = tabUses[id] ?? AgentTabUse(date: now)
        use.date = now
        use.program = program ?? use.program
        if let typedAt, typedAt > use.calledAt ?? .distantPast { use.hasUserDraft = true }
        if let latest = host.openAgentTabs().first(where: { $0.id == id })?.lastTypedAt, latest != typedAt {
            if Self.waitingTools.contains(call.name) { use.hasUserDraft = true }
            use.calledAt = now
        }
        tabUses[id] = use
    }

    /// Closes each agent tab that went unused, sooner once its program quit or its access ended. The owner hears of it as of a tab the user closed. A tab in use stays, and its time starts again.
    func closeUnusedAgentTabs() {
        let now = dependencies.now()
        let gap = lastTabCheck.map(now.timeIntervalSince) ?? 0
        lastTabCheck = now
        let tabs = host.openAgentTabs()
        let open = Set(tabs.map(\.id))
        tabUses = tabUses.filter { open.contains($0.key) }
        let owners = Set(tabs.map(\.ownerID))
        endedClients = endedClients.filter { owners.contains($0.key) }
        if gap > Self.longestCheckGap {
            // A tab used since the Mac woke has its time already.
            for (id, use) in tabUses {
                tabUses[id]?.date = min(now, use.date + gap)
                tabUses[id]?.endedAt = use.endedAt.map { min(now, $0 + gap) }
            }
        }
        var minutes: [UUID: Int] = [:]
        for tab in tabs {
            var use = tabUses[tab.id] ?? AgentTabUse(date: now)
            // Another document took the typed text with it.
            if tab.lastTypedAt == nil { use.hasUserDraft = false }
            if tab.isInUse { use.wasSeen = true }
            tabUses[tab.id] = use
            // A plugin's access closes its own tabs, and an agent run closes them, hands them to the user, or leaves them to its client's grant.
            let hasDraft = use.hasUserDraft || tab.lastTypedAt.map { $0 > use.calledAt ?? .distantPast } ?? false
            let hasQuit = use.program.map { dependencies.processStart($0.id) != $0.start } ?? false
            // A watch of a program that quit has no one left to tell.
            let isWatching = !hasQuit && tabWatches[tab.ownerID]?.contains { $0.tabID == tab.id } == true
            if tab.isInUse || hasDraft || isWatching || isWaiting(tab.ownerID) || pluginAccesses[tab.ownerID] != nil || runService?.isRunning(for: tab.ownerID) == true {
                tabUses[tab.id]?.date = now
                tabUses[tab.id]?.endedAt = nil
                continue
            }
            let hasAccess = session(withID: tab.ownerID) != nil || grants.contains { $0.id == tab.ownerID }
            let endedAt = hasAccess && !hasQuit ? nil : use.endedAt ?? now
            tabUses[tab.id]?.endedAt = endedAt
            var left = Self.unusedTabLifetime - now.timeIntervalSince(use.date)
            if let endedAt, !use.wasSeen { left = min(left, Self.endedOwnerTabLifetime - now.timeIntervalSince(endedAt)) }
            // The client's running call may be about to use the tab.
            guard left <= 0, !workingClientIDs.contains(tab.ownerID) else {
                minutes[tab.id] = max(1, Int((left / 60).rounded(.up)))
                continue
            }
            tabUses[tab.id] = nil
            host.closeAgentTab(tab.id)
            agentTab(tab.id, of: tab.ownerID, didReport: .closed)
        }
        if tabClosings.minutes != minutes { tabClosings.minutes = minutes }
    }

    /// The user left a tab that a window showed: an agent's tab starts its full time again, also after a look too short for a check to notice.
    public func userLeft(tab id: UUID) {
        guard host.openAgentTabs().contains(where: { $0.id == id }) else { return }
        tabUses[id, default: AgentTabUse(date: dependencies.now())].date = dependencies.now()
        tabUses[id]?.wasSeen = true
        if tabClosings.minutes[id] != nil { tabClosings.minutes[id] = Int(Self.unusedTabLifetime / 60) }
    }

    /// Whether the owner is at work now: a session's turn, or a client's call.
    public func isWorking(_ ownerID: UUID) -> Bool {
        session(withID: ownerID)?.isTurnRunning == true || workingClientIDs.contains(ownerID)
    }

    /// Whether the owner still works or waits on something: a session's turn or a card.
    private func isWaiting(_ ownerID: UUID) -> Bool {
        session(withID: ownerID)?.isTurnRunning == true || pendingAttention(for: ownerID)
    }
}
