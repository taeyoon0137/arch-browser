// Outside programs and in-app sessions can propose hooks (`docs/hooks.md`, Hooks from outside programs; Control methods and the registrar).
// The service checks each proposal against its grant. The hook registry, held by `Hooks`, adds it as its grant's level decides: an in-app session's hook, which the session's mode allowed, at once; an outside program's at once with Always Allow, and after the proposal sheet at the other levels.
// `Agent` reaches that registry through this protocol. A program's hook sees only its grant's Persona and the tabs its filter covers, without `tabs`, and its agent runs read titles and addresses and keep their activity, as the program's grant reaches.
// An in-app session's hook follows the session's mode alone, as the user's own hook. A program's hook pauses when the proposing program's grant ends.
import AgentControl
import AI
import Events
import Foundation
import SwiftUI

/// A hook an outside program or an in-app session proposed, within its grant: a JavaScript script, its trigger's event, a filter within the grant's Persona, and an agent run.
public struct AgentHookProposal: Sendable {
    public var name: String
    public var event: BrowserEventKind
    /// For `pageLoaded`: `first`, `new`, or `every`.
    public var loads: String?
    public var filter: BrowserEventFilter
    public var delay: Duration?
    public var timeout: Duration?
    /// The script's checked bytes.
    public var script: Data
    /// `tabs.rename`.
    public var renamesTabs: Bool
    /// `tabs`, which only an in-app session's hook asks for.
    public var readsTabs: Bool
    /// With `agent`, the run the script starts, and its tools.
    public var agent: AgentRunOptions?
    /// What the run log keeps: Keep Activity Only at least for a program's hook, any level for a session's.
    public var record: AgentRunRecord

    public init(name: String, event: BrowserEventKind, loads: String? = nil, filter: BrowserEventFilter, delay: Duration? = nil, timeout: Duration? = nil, script: Data,
                renamesTabs: Bool, readsTabs: Bool = false, agent: AgentRunOptions? = nil, record: AgentRunRecord = .activity) {
        self.name = name
        self.event = event
        self.loads = loads
        self.filter = filter
        self.delay = delay
        self.timeout = timeout
        self.script = script
        self.renamesTabs = renamesTabs
        self.readsTabs = readsTabs
        self.agent = agent
        self.record = record
    }

    /// The agent grant of a proposed hook: the options' tools at their tab access, the options' record level up to Keep the Session, the options' limits as ceilings, no runs a day, and the reply.
    public static func agentGrant(for options: AgentRunOptions) -> AgentRunGrant {
        AgentRunGrant(tools: Set(options.tools), tabAccess: options.tabAccess, minimumRecord: options.record, maximumRecord: .session, runsPerDay: nil,
                      limits: options.limits, returnsReply: true)
    }

    /// The proposal that `hooks/add`'s params describe, or the sentence of the first part outside the grant: an unknown event, loads, permission, or tool, a filter with a space outside the grant's Persona, a script that is not UTF-8, and agent options without `agent` or the reverse. A program's grant does not reach the titles and addresses of the user's tabs or its agent tabs' rows, so its proposal takes neither `tabs`, agent tabs, tab access `page`, nor Keep Nothing; an in-app session's takes all of them, as its mode decides.
    static func make(_ add: AgentHookAdd, grant: AgentGrant, spaces: [AgentSpaceInfo]) throws(AgentHookRefusal) -> AgentHookProposal {
        let name = add.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AgentHookRefusal("A hook's name must not be empty.") }
        guard let event = BrowserEventKind(rawValue: add.event) else { throw AgentHookRefusal("Arch has no event named \(add.event).") }
        if let loads = add.loads {
            guard event == .pageLoaded else { throw AgentHookRefusal("Only pageLoaded hooks take loads.") }
            guard AgentHookAdd.loads.contains(loads) else { throw AgentHookRefusal("loads takes first, new, or every.") }
        }
        for permission in add.permissions where !AgentHookAdd.permissions.contains(permission) && permission != "tabs" {
            throw AgentHookRefusal("Arch has no hook permission named \(permission).")
        }
        var match: AgentEventMatch
        switch AgentEventMatch.make(AgentEventFilter(spaces: add.filter.spaces, sites: add.filter.sites, exceptSites: add.filter.exceptSites, engines: add.filter.engines, tabKinds: add.filter.tabKinds), spaces: spaces) {
        case .success(let made): match = made
        case .failure(let error): throw AgentHookRefusal(error.message)
        }
        match.kinds = [event]
        let scope: BrowserEventScope = match.spaceIDs.map { ids in .places(spaces.filter { ids.contains($0.id) }.map { .space($0.id) }) } ?? (grant.scope == nil ? .places([.persona(grant.personaID)]) : .places(spaces.map { .space($0.id) }))
        let filter = BrowserEventFilter(kinds: [event], scope: scope, sites: match.sites, exceptSites: match.exceptSites, engines: match.engines, tabKinds: match.tabKinds)
        let script = Data(add.script.utf8)
        let records = AgentHookAdd.records + [AgentRunRecord.none.rawValue]
        let recordName = add.record ?? AgentRunRecord.activity.rawValue
        guard records.contains(recordName), let record = AgentRunRecord(rawValue: recordName) else {
            throw AgentHookRefusal("record takes none, activity, or session.")
        }
        if let delay = add.delay, delay < 0 { throw AgentHookRefusal("delay takes 0 milliseconds or more.") }
        if let timeout = add.timeout, timeout < 1 { throw AgentHookRefusal("timeout takes 1 second or more.") }
        var proposal = AgentHookProposal(name: name, event: event, loads: add.loads, filter: filter, delay: add.delay.map { .milliseconds($0) }, timeout: add.timeout.map { .seconds($0) },
                                         script: script, renamesTabs: add.permissions.contains("tabs.rename"), readsTabs: add.permissions.contains("tabs"), record: record)
        let usesAgent = add.permissions.contains("agent")
        guard usesAgent == (add.agent != nil) else { throw AgentHookRefusal(usesAgent ? "The agent permission needs agent options." : "Agent options need the agent permission.") }
        guard usesAgent, case .object(var fields)? = add.agent else { return proposal }
        fields["tabAccess"] = fields["tabAccess"] ?? .string(AgentRunTabAccess.title.rawValue)
        fields["tools"] = fields["tools"] ?? .array([.string(AgentToolCatalog.renameTab.name)])
        fields["record"] = fields["record"] ?? .string(record.rawValue)
        guard let options = try? AgentJSON.object(fields).decode(as: AgentRunOptions.self) else { throw AgentHookRefusal("The agent options need prompt and model, as arch.agent.run takes them.") }
        for tool in options.tools where AgentToolCatalog.tool(named: tool) == nil { throw AgentHookRefusal("Arch has no tool named \(tool).") }
        if let reason = agentGrant(for: options).refusal(for: options) { throw AgentHookRefusal(reason) }
        proposal.agent = options
        return proposal
    }
}

extension AgentClientIdentity.Key {
    /// The identity `AgentService` gives an in-app session's `propose_hook`, whose hook follows the session's mode alone.
    public var isArchSession: Bool {
        if case .unsigned(let path, _) = self { return path.hasPrefix("arch-session:") }
        return false
    }
}

/// Why a proposal is outside its grant, as one sentence.
public struct AgentHookRefusal: Error, Equatable {
    public var message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// How the user answered a proposal.
public enum AgentHookDecision: Equatable, Sendable {
    /// The registry added the hook with this ID: at once, as the grant's level allows, or once the user allowed it on the sheet.
    case added(UUID)
    /// Don't Allow, or a sheet that closed unanswered, with its sentence.
    case declined(String)
    /// A rule refused the hook, with its sentence.
    case refused(String)
}

/// The hook registry as the agents' service reaches it. `HookRegistry` conforms, and the app shell sets `AgentService.hookRegistrar` once both exist.
@MainActor
public protocol AgentHookRegistrar: AnyObject {
    /// The hooks this identity added, in list order.
    func hooks(addedBy client: AgentClientIdentity.Key) -> [AgentHookSummary]
    /// Adds an outside program's hook at once with Always Allow; at the other levels shows the proposal sheet and returns once the user answers.
    func propose(_ proposal: AgentHookProposal, from client: AgentClientIdentity, grant: AgentGrant) async -> AgentHookDecision
    /// Checks and adds a hook an in-app session asks for as the user's own hook, once the session's mode allowed it (`AgentService.proposeSessionHook`), without a sheet.
    func addFromSession(_ proposal: AgentHookProposal, sessionTitle: String) async -> AgentHookDecision
    /// Removes a hook this identity added; false for any other.
    func remove(_ id: UUID, addedBy client: AgentClientIdentity.Key) -> Bool
    /// The identities with a grant in force now: a hook whose program's grant ended pauses with `grantEnded`.
    func grantsDidChange(inForce clients: Set<AgentClientIdentity.Key>)
}

/// The approval sheets' button for sheets of other modules, such as the hook proposal sheet: no keyboard focus and no key equivalent unless given one, and with `requiresPointer`, only a pointer click that no other program posted.
public struct AgentApprovalButton: View {
    private let title: String
    private let keyEquivalent: String
    private let requiresPointer: Bool
    private let action: () -> Void

    public init(title: String, keyEquivalent: String = "", requiresPointer: Bool, action: @escaping () -> Void) {
        self.title = title
        self.keyEquivalent = keyEquivalent
        self.requiresPointer = requiresPointer
        self.action = action
    }

    public var body: some View {
        AgentPointerButton(title: title, keyEquivalent: keyEquivalent, requiresPointer: requiresPointer, action: action)
    }
}
