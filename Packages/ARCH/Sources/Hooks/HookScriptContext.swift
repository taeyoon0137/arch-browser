// A JavaScript hook instance receives this `PluginContext` for one hook and Persona (`docs/hooks.md`, JavaScript scripts; Run tabs).
// It acts only during its run. `arch.tabs` reaches only run tabs; renames belong to each tab's run document and carry the run cause and test flag.
// Tabs on sites excluded from AI show their titles and addresses as any other tab, with `agent` too. Storage and secrets stay empty; hooks have no settings, badges, or clipboard.
import Agent
import AI
import Events
import Foundation
import Plugins

/// The `PluginContext` of one JavaScript hook instance in one Persona.
@MainActor
final class HookScriptContext: PluginAgentContext {
    let pluginID: PluginID
    let personaID: PersonaID
    let grant: PluginGrant
    let storage: any PluginStorage = EmptyHookStorage()
    let secrets: any PluginSecrets = EmptyHookSecrets()
    private let host: any PluginBrowserHost
    private var run: HookInvocation?
    private var actions: [AgentRunAction] = []
    private var hasEnded = false
    private let callAgent: HookScriptRunner.AgentCall
    let permitsAgentRuns: Bool
    private var pending: [UUID: Task<AgentRunResult, Never>] = [:]
    private var agentUse: HookAgentUse?
    private var failure: HookRunOutcome?

    init(hook: Hook, personaID: PersonaID, host: any PluginBrowserHost, runAgent: @escaping HookScriptRunner.AgentCall) {
        pluginID = HookScriptContext.pluginID(of: hook.id)
        self.personaID = personaID
        grant = PluginGrant(permissions: HookScriptContext.permissions(of: hook.grant), sites: [])
        callAgent = runAgent
        // A program's hook runs its agent within the caps its grant holds: the event's tab, titles and addresses only, and no reply.
        permitsAgentRuns = hook.usesAgent && hook.grant.agent != nil && hook.agent != nil
        self.host = host
    }

    /// Who wrote the hook's prompt, which the run's first message names, so that the model does not take a program's words for the user's.
    static func promptSource(of hook: Hook) -> AgentRunPromptSource {
        if case .outsideClient(_, let name) = hook.origin { return .program(name: name) }
        return .user
    }

    /// `xyz.taeyoon.arch.hook.<hook id>`, the identifier of the hook's package and its sandbox's origin.
    static func pluginID(of hook: UUID) -> PluginID {
        // A UUID's text is letters, digits, and hyphens.
        PluginID(rawValue: "xyz.taeyoon.arch.hook.\(hook.uuidString)")!
    }

    /// The plugin permissions that stand for the hook's: `tabs` and `tabs.rename`. The agent run API brings `agent` (VII.27).
    static func permissions(of grant: HookGrant) -> Set<PluginPermission> {
        var permissions: Set<PluginPermission> = []
        if grant.permissions.contains(.tabs) { permissions.insert(.tabs) }
        if grant.permissions.contains(.tabsRename) { permissions.insert(.renameTabs) }
        return permissions
    }

    /// The run whose calls the instance makes from now until `finish()`.
    func begin(_ invocation: HookInvocation) {
        run = invocation
        actions = []
        agentUse = nil
        failure = nil
    }

    /// Ends the run and returns its actions: applied, or in a test proposed.
    func finish() -> HookRunOutcome {
        run = nil
        for task in pending.values { task.cancel() }
        pending.removeAll()
        return failure ?? .completed(actions: actions, agent: agentUse)
    }

    /// The instance stopped; no call acts any more.
    func end() {
        hasEnded = true
        _ = finish()
    }

    private func currentRun() throws -> HookInvocation {
        guard !hasEnded, let run else { throw PluginError.stopped }
        return run
    }

    func runAgent(_ value: PluginValue) async throws -> PluginValue {
        let invocation = try currentRun()
        guard permitsAgentRuns, let grant = invocation.hook.grant.agent, let configured = invocation.hook.agent,
              case .object(var fields) = value else { throw PluginError.stopped }
        let tabsValue = fields.removeValue(forKey: "tabs")
        fields["tools"] = fields["tools"] ?? .array(grant.tools.sorted().map(PluginValue.string))
        fields["tabAccess"] = fields["tabAccess"] ?? .string(grant.tabAccess.rawValue)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        var options = try decoder.decode(AgentRunOptions.self, from: encoder.encode(fields))
        let tabs = try tabsValue.map { try decoder.decode([UUID].self, from: encoder.encode($0)) } ?? invocation.eventTab.map { [$0] } ?? []
        func refused(_ message: String) throws -> PluginValue {
            let result = AgentRunResult(status: .refused, code: "notGranted", message: message)
            note(result)
            return try decoder.decode(PluginValue.self, from: encoder.encode(result))
        }
        guard options.model == configured.model else { return try refused("The model route must match the one saved for this hook.") }
        if let reason = grant.refusal(for: options) { return try refused(reason) }
        guard Set(tabs).isSubset(of: invocation.tabs) else { return try refused("A tab is outside this hook’s run.") }
        if let closed = options.closedTab {
            guard invocation.event.kind == .tabClosed, invocation.event.tab?.id == closed,
                  invocation.closedTab != nil else { return try refused("The closed tab must belong to this close event.") }
        }
        options.dryRun = options.dryRun || !invocation.appliesActions
        var request = AgentRunRequest(options: options, tabs: tabs, allowedTabs: invocation.tabs, documents: invocation.documents, documentIDs: invocation.documentIDs,
                                      closedTab: options.closedTab == nil ? nil : invocation.closedTab, knownProviders: invocation.knownProviders,
                                      origin: invocation.isTest ? .test(hook: invocation.hook.id, run: invocation.run) : .hook(invocation.hook.id, run: invocation.run),
                                      promptSource: Self.promptSource(of: invocation.hook), feature: .agentHook(invocation.hook.id), grant: grant)
        request.programCapsApply = invocation.programCapsApply
        let id = UUID()
        let agentCall = callAgent
        let task = Task { await agentCall(request, invocation) }
        pending[id] = task
        defer { pending[id] = nil }
        var result = await task.value
        guard !task.isCancelled, run?.run == invocation.run else { throw PluginError.stopped }
        if !grant.returnsReply { result.reply = nil }
        actions.append(contentsOf: result.actions)
        agentUse = HookAgentUse(model: result.model ?? agentUse?.model, usage: (agentUse?.usage ?? AIUsage(inputTokens: 0, outputTokens: 0)) + result.usage)
        if invocation.isTest { agentUse?.reply = result.reply }
        note(result)
        return try decoder.decode(PluginValue.self, from: encoder.encode(result))
    }

    /// Fails the automation's run with its first agent run that did not complete, or with one whose provider needs the user's review. A run that Stop All Agents or the hook's own end cancelled is no failure of the hook.
    private func note(_ result: AgentRunResult) {
        guard result.status != .completed, result.status != .cancelled, failure == nil || result.code == "unknownProvider" else { return }
        failure = .failed(code: result.code ?? result.status.rawValue, message: Self.sentence(for: result))
    }

    /// Why the agent run failed, in the app's language, for the automation's result and its recent runs. The script gets the runner's own words.
    private static func sentence(for result: AgentRunResult) -> String {
        switch result.code {
        case "unknownProvider": AIError.blockedByPolicy(.unknownProvider).localizedDescription
        case "noModel": AIError.notConfigured(.noUsableModel).localizedDescription
        case "notGranted": localized("The agent run asked for something this automation doesn't allow. Open the automation to check what its agent may do.")
        case "stale": localized("The tab was loading another page. Run the automation again once the page has loaded.")
        case "noTab": localized("The tab is no longer open.")
        case "notAvailable": localized("The command-line tool chosen for this automation can't run its agent.")
        case "dailyRuns": localized("This automation has used up its runs for today.")
        default: result.message ?? localized("The agent run did not finish.")
        }
    }

    func setting(_ key: String) -> PluginValue? { nil }

    func setBadge(_ text: String?, onSidebarItem id: String) {}

    func copyToClipboard(_ text: String) throws {
        throw PluginError.permissionDenied(.clipboard)
    }

    func tabs() throws -> [PluginTab] {
        let run = try currentRun()
        return run.tabPersonaIDs.flatMap { host.tabs(in: $0) }.filter { run.tabs.contains($0.id) && run.documentIDs[$0.id] == $0.documentID }.map { shown($0, document: run.documents[$0.id]) }
    }

    func tab(_ id: PluginTab.ID) throws -> PluginTab? {
        try tabs().first { $0.id == id }
    }

    /// A tab outside the run's tabs is refused; a tab without a document for the run, one without a committed address when the run started, takes no name.
    func renameTab(_ id: PluginTab.ID, to name: String?) throws -> Bool {
        let run = try currentRun()
        guard grant.permissions.contains(.renameTabs) else { throw PluginError.permissionDenied(.renameTabs) }
        guard run.tabs.contains(id) else { throw PluginError.notGranted(id) }
        guard let document = run.documents[id],
              let live = host.tabs(in: run.tabPersonas[id] ?? personaID).first(where: { $0.id == id }), run.documentIDs[id] == live.documentID else { return false }
        let took = host.renameTab(id, to: name, showing: document, cause: run.cause, applying: run.appliesActions)
        if took, let shown = name.flatMap(PluginTab.name(from:)) { actions.append(.renamedTab(tab: id, name: shown)) }
        return took
    }

    /// The tab with the run's document as its address, which its renames belong to, rather than a navigation's address that WebKit shows before it commits; without its title and address unless the grant has `tabs`. A hook's steps run on any site: a hook sends no data to a provider but through agent runs, which keep to no excluded sites.
    private func shown(_ tab: PluginTab, document: URL?) -> PluginTab {
        var tab = tab
        tab.url = document
        guard !grant.permissions.contains(.tabs) else { return tab }
        tab.title = nil
        tab.url = nil
        return tab
    }
}

/// A hook script's storage, which holds nothing and takes nothing.
@MainActor
private final class EmptyHookStorage: PluginStorage {
    func value(forKey key: String) -> PluginValue? { nil }

    func setValue(_ value: PluginValue?, forKey key: String) throws {
        throw PluginError.quotaExceeded
    }

    func allKeys() -> [String] { [] }
}

/// A hook script's secrets, which hold nothing and take nothing.
@MainActor
private final class EmptyHookSecrets: PluginSecrets {
    func secret(forKey key: String) throws -> String? { nil }

    func setSecret(_ secret: String?, forKey key: String) throws {
        throw PluginError.quotaExceeded
    }
}
