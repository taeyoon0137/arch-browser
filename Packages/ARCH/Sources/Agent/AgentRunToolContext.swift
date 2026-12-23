// A bounded run uses the ordinary tool host with its own handles and the tabs its caller supplied.
import AgentControl
import Foundation

@MainActor
final class AgentRunToolScope {
    let tabIDs: Set<UUID>
    var openedTabIDs: Set<UUID> = []
    let ownerID: UUID
    let originalOwners: [UUID: UUID?]
    let privateSessionID: UUID?
    var documents: [UUID: UUID]
    var isCurrent: () -> Bool
    var currentTabAccess: ((AgentTabInfo) -> AgentTabAccess)?

    init(tabs: [AgentTabInfo], closedTabID: UUID?, ownerID: UUID, privateSessionID: UUID?, host: any AgentBrowserHost, isCurrent: @escaping () -> Bool) {
        tabIDs = Set(tabs.map(\.id) + (closedTabID.map { [$0] } ?? []))
        originalOwners = Dictionary(tabs.map { ($0.id, $0.agentOwnerID) }, uniquingKeysWith: { first, _ in first })
        self.ownerID = ownerID
        self.privateSessionID = privateSessionID
        documents = Dictionary(tabs.map { ($0.id, $0.documentID) }, uniquingKeysWith: { first, _ in first })
        self.isCurrent = isCurrent
    }

    func opened(_ tab: AgentTabInfo) {
        openedTabIDs.insert(tab.id)
        documents[tab.id] = tab.documentID
    }

    func contains(_ id: UUID, host: any AgentBrowserHost) -> Bool {
        guard isCurrent() else { return false }
        if let tab = host.tabs(withIDs: [id]).first { return contains(tab, host: host) }
        return tabIDs.contains(id) || openedTabIDs.contains(id)
    }

    /// Existing owned tabs outside the requested run stay outside it; tabs this run opens join it.
    func contains(_ tab: AgentTabInfo, host: any AgentBrowserHost) -> Bool {
        guard isCurrent(), tabIDs.contains(tab.id) || (tab.agentOwnerID == ownerID && openedTabIDs.contains(tab.id)) else { return false }
        if tabIDs.contains(tab.id), currentTabAccess?(tab) == .notTheClients { return false }
        if tabIDs.contains(tab.id), (originalOwners[tab.id] ?? nil) != tab.agentOwnerID { return false }
        if let privateSessionID { return host.privateTabs(in: privateSessionID).contains { $0.id == tab.id } }
        return tabIDs.contains(tab.id) || tab.agentOwnerID == ownerID
    }
}

@MainActor
final class AgentRunToolContext {
    let state = AgentGrantState()
    let scope: AgentRunToolScope
    private let request: AgentRunRequest
    private let personaID: UUID
    private let name: String
    private let host: any AgentBrowserHost

    init(request: AgentRunRequest, tabs: [AgentTabInfo], personaID: UUID, ownerID: UUID, name: String, host: any AgentBrowserHost, isCurrent: @escaping () -> Bool) {
        self.request = request
        self.personaID = personaID
        self.name = name
        self.host = host
        scope = AgentRunToolScope(tabs: tabs, closedTabID: request.closedTab == nil ? nil : request.options.closedTab, ownerID: ownerID, privateSessionID: request.privateSessionID, host: host, isCurrent: isCurrent)
        scope.currentTabAccess = request.currentTabAccess
        for tab in tabs { _ = state.handles.tabs.handle(for: tab.id) }
        state.handles.sharedTabIDs = tabs.filter { $0.agentOwnerID != ownerID }.map(\.id)
        state.handles.actingSharedTabIDs = request.actingSharedTabs
        state.handles.renamingSharedTabIDs = request.renamingSharedTabs
    }

    func client() -> AgentToolClient? {
        guard scope.isCurrent() else { return nil }
        var client: AgentToolClient
        if let make = request.makeToolClient {
            guard let current = make() else { return nil }
            client = current
        } else if let grant = request.browserGrant {
            client = AgentToolClient(grant: grant)
        } else {
            // The saved hook's explicit tool grant is the user's advance authorization.
            client = AgentToolClient(runOwner: scope.ownerID, name: name, personaID: personaID,
                                     spaceID: host.spaces(in: personaID).first?.id ?? personaID,
                                     searchesHistory: request.options.tools.contains("search_history"))
            let selected = host.tabs(withIDs: scope.tabIDs)
            let personas = host.personas.filter { persona in
                let spaces = Set(host.spaces(in: persona.id).map(\.id))
                return persona.id == personaID || selected.contains { tab in
                    tab.spaceID.map(spaces.contains) ?? host.userTabs(in: persona.id).contains { $0.id == tab.id }
                }
            }
            client.grantScope = AgentGrantScope(personaIDs: Set(personas.map(\.id)), spaceIDs: nil)
        }
        if let access = request.currentTabAccess {
            state.handles.actingSharedTabIDs = Set(host.tabs(withIDs: Set(state.handles.sharedTabIDs)).compactMap { tab in
                access(tab) == .shared(acting: true) ? tab.id : nil
            })
        }
        client.privateSessionID = request.privateSessionID
        client.runScope = scope
        return client
    }

    func run(_ call: AgentToolCall, tool: AgentTool, using given: AgentToolHost) async -> AgentToolResult {
        guard let client = client() else { return AgentToolHost.ended.result }
        if let problem = AgentToolHost.problem(with: call.arguments, for: tool) { return AgentToolHost.error("invalidArguments", problem).result }
        var tabIDs: [UUID] = []
        let values: [AgentJSON]
        if case .array(let tabs)? = call.arguments["tabs"] { values = tabs } else { values = call.arguments["tab"].map { [$0] } ?? [] }
        for value in values {
            guard let handle = value.stringValue, let id = state.handles.tabs.id(for: handle),
                  let tab = host.tabs(withIDs: [id]).first, scope.contains(tab, host: host) else {
                return AgentToolHost.error("notGranted", "The tab is outside this run.").result
            }
            if tab.agentOwnerID == scope.ownerID { scope.documents[id] = tab.documentID }
            let opensAddress = tool.name == "navigate" && call.arguments["url"] != nil
            guard opensAddress || (scope.documents[id].map({ $0 == tab.documentID }) ?? true) else {
                return AgentToolHost.error("stale", "The run's tab now shows another document.").result
            }
            tabIDs.append(id)
        }
        if client.level == .readOnly, AgentPolicy.readOnlyRefuses(tool) {
            return AgentPolicy.readOnlyRefusal
        }
        if request.options.dryRun, tool.toolClass != .reads {
            return AgentToolResult(status: .ok, text: "Dry run: would call \(tool.name); no changes were made.", structured: ["dryRun": true, "tool": .string(tool.name)])
        }
        if !AgentToolHost.servedTools.contains(tool.name) {
            return AgentToolHost.notAvailable("\(tool.name) needs the application's persistent session or event registration, which this bounded run does not create.").result
        }
        var tools = given
        tools.actingIsCurrent = { self.scope.isCurrent() }
        let outcome = await tools.run(call, for: client, state: state)
        // A run keeps no activity record of its own calls here, so what waits for the record runs once the result is in hand.
        outcome.afterRecord?()
        let result = outcome.result
        guard scope.isCurrent() else { state.cancelCalls(); return AgentToolHost.ended.result }
        if result.status == .ok, tool.toolClass != .reads {
            // open_tab registers its initial document before waiting for the page to load.
            if tool.name == "open_tab", let handle = result.structured?["tab"]?.stringValue,
               let id = state.handles.tabs.id(for: handle), scope.openedTabIDs.contains(id) {
                tabIDs.append(id)
            }
            for tab in host.tabs(withIDs: Set(tabIDs)) where scope.contains(tab, host: host) { scope.documents[tab.id] = tab.documentID }
        }
        for tab in host.agentTabs(of: scope.ownerID) where scope.contains(tab, host: host) && scope.documents[tab.id] == nil {
            scope.documents[tab.id] = tab.documentID
        }
        return result
    }
}

extension AgentToolClient {
    init(runOwner: UUID, name: String, personaID: UUID, spaceID: UUID, searchesHistory: Bool) {
        id = runOwner
        self.personaID = personaID
        self.spaceID = spaceID
        grantScope = AgentGrantScope(personaIDs: [personaID], spaceIDs: nil)
        level = .alwaysAllow
        scopes = AgentGrantScopes(searchHistory: searchesHistory, startTasks: false)
        self.name = name
        folderName = name
        kind = .outside
        isOutsideClient = false
    }
}
