// Tests outside clients' agent runs and renames (`docs/hooks.md`, arch-cli agent run and rename; Tools).
// `AgentRunGrant.forClient(_:)` uses the client's grant.
// A run uses the client's agent tabs and tabs shared with it under `agentRun`.
// It renames its own agent tab.
// Ask Before Acting shows one card before a run that can rename shared tabs.
// It logs each tool call under the grant with the tab's site and the run's ID.
// It logs a dry run's rename as previewed.
// It counts toward the grant's runs a day but not its 2,000 calls.
// The client's `rename_tab` follows P19.
// It refuses a tab that is no longer the client's and a tab loading another address, and renames a tab on any site.
// Before renaming a tab the user shared, it asks once on P19's card without Touch ID.
// The card groups with the other cards for the tab's page.
// It does not ask for a name that the user's own name keeps out.
// The tab's next document or its close withdraws the card.
// The call checks the tab again after Allow for This Tab.
// Another fragment keeps the page.
// Loading another address returns `stale`.
// A site excluded from AI is renamed like any other.
// Moving the tab into another agent folder returns P17 and ends the allowance.
// Moving the tab into the client's own folder allows the rename.
// A canceled call renames nothing.
// `agent/run` needs Start Agent Tasks and a tab.
// It binds each tab's committed address.
// A tab loading another address therefore joins no run.
// A run left with no tab is `stale`.
// It renames a shared tab the user allowed.
// It names renamed tabs by the client's handles.
import AgentControl
import AI
import ARCHEngine
import Foundation
import Testing
@testable import Agent

/// The suggested names the fake host gives, by tab.
@MainActor private var suggestedNames: [UUID: String?] = [:]
/// The committed address of a tab whose shown address still loads, by tab.
/// Any other tab has committed the address it shows.
@MainActor private var committedAddresses: [UUID: URL] = [:]
/// Tabs the user named or whose suggested name the user turned down.
/// These tabs take no suggested name.
@MainActor private var userNamedTabs: Set<UUID> = []

extension FakeHost: AgentTabNaming {
    /// Gives names to the committed document, as `BrowserHooks.suggest(_:for:to:applying:)` does.
    /// Its fragment only names a place in it.
    func suggestName(_ name: String?, forTab id: UUID, showing document: URL, byGrant grant: UUID, applying: Bool) -> Bool {
        guard !userNamedTabs.contains(id), tabs.contains(where: { $0.id == id }), AgentRunner.sameDocument(committedAddress(ofTab: id), document) else { return false }
        if applying { suggestedNames[id] = name }
        return true
    }

    func committedAddress(ofTab id: UUID) -> URL? {
        committedAddresses[id] ?? tabs.first { $0.id == id }?.url
    }
}

@MainActor @Suite(.serialized) struct OutsideRunsTests {
    let provider = AIProviderConfiguration(name: "Chosen", kind: .http(AIHTTPConfiguration(format: .messages, baseURL: URL(string: "https://provider.example/v1")!)))

    @Test func aClientsRunGrantFollowsItsGrant() {
        var grant = AgentGrant(client: AgentClientIdentity(key: .unsigned(path: "/bin/agent", codeHash: "00"), name: "agent", executablePath: "/bin/agent", host: nil, isInterpreter: false),
                               personaID: UUID(), spaceID: UUID(), level: .readOnly, scopes: AgentGrantScopes(startTasks: true), expiry: .whenArchQuits, grantedAt: Date())
        grant.runsPerDay = 12
        let run = AgentRunGrant.forClient(grant)
        // The run may offer every tool a grant can hold, whatever its level and scopes now: the live grant decides each call.
        let every = Set(AgentToolHost.tools(for: .alwaysAllow, scopes: AgentGrantScopes(searchHistory: true)).map(\.name) + [AgentToolCatalog.renameTab.name])
        #expect(run.tools == every && run.tabAccess == .page)
        #expect(run.tools.contains(AgentToolCatalog.renameTab.name) && run.tools.contains("click") && run.tools.contains("search_history"))
        grant.level = .alwaysAllow
        grant.scopes.searchHistory = true
        #expect(AgentRunGrant.forClient(grant).tools == run.tools)
        #expect(run.minimumRecord == .none && run.maximumRecord == .session && run.returnsReply && run.runsPerDay == 12)
        #expect(run.limits == nil)
        let none = AgentRunOptions(prompt: "Read it", tabAccess: .page, model: .tier(.standard), record: .none, tools: ["read_text"])
        #expect(run.refusal(for: none) == nil)
        let renaming = AgentRunOptions(prompt: "Name it", model: .tier(.standard), record: .none, tools: [AgentToolCatalog.renameTab.name])
        #expect(run.refusal(for: renaming) == nil)
    }

    @Test func anAskingRunRenamesItsOwnTabAndRequiresAnAllowanceForASharedOne() async throws {
        let host = FakeHost()
        let grant = UUID()
        let own = AgentTabInfo(id: UUID(), spaceID: nil, title: "Docs", url: URL(string: "https://docs.example/a")!, isLoading: false, engine: .webKit, agentOwnerID: grant)
        let shared = AgentTabInfo(id: UUID(), spaceID: nil, title: "Mail", url: URL(string: "https://mail.example/")!, isLoading: false, engine: .chromium)
        host.tabs = [own, shared]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("OutsideRuns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let activity = AgentActivityLog(fileURL: folder.appendingPathComponent("agent-activity.json"), now: Date.init)
        var reserved: [(AIFeatureID, Int)] = []
        let client = ScriptedClient { index in
            switch index {
            case 0: return [.event(.toolCall(AIToolCall(id: "a", name: "rename_tab", arguments: Data(#"{"tab":"t1","name":"Docs"}"#.utf8)))),
                            .event(.toolCall(AIToolCall(id: "b", name: "rename_tab", arguments: Data(#"{"tab":"t2","name":"Mail"}"#.utf8)))), .event(.finished(.toolUse))]
            case 2: return [.event(.toolCall(AIToolCall(id: "c", name: "rename_tab", arguments: Data(#"{"tab":"t1","name":"Docs"}"#.utf8)))), .event(.finished(.toolUse))]
            default: return [.event(.text("Named one tab.")), .event(.finished(.completed))]
            }
        }
        let runner = AgentRunner(host: host, client: client, activity: activity, resolve: { feature, _ in
            #expect(feature == .agentRun)
            return [AIModelRef(provider: provider.id, model: "selected")]
        }, provider: { $0 == provider.id ? provider : nil }, reserve: { reserved.append(($0, $1)); return true })
        let approvals = AgentApprovals()
        runner.toolHost = {
            var tools = AgentToolHost(host: host)
            tools.approvals = approvals
            return tools
        }
        let identity = AgentClientIdentity(key: .unsigned(path: "/bin/agent", codeHash: "00"), name: "agent", executablePath: "/bin/agent", host: nil, isInterpreter: false)
        let runID = UUID()
        var grantValue = AgentGrant(id: grant, client: identity, personaID: FakeHost.defaultPersona.id, spaceID: UUID(), level: .askBeforeActing, scopes: AgentGrantScopes(startTasks: true),
                                    expiry: .whenArchQuits, grantedAt: Date())
        grantValue.runsPerDay = 7
        var request = AgentRunRequest(options: AgentRunOptions(prompt: "Name the tabs", model: .tier(.standard), record: .activity, tools: ["rename_tab"]),
                                      tabs: [own.id, shared.id], allowedTabs: [own.id, shared.id], documents: [own.id: own.url!, shared.id: shared.url!],
                                      documentIDs: [own.id: own.documentID, shared.id: shared.documentID], knownProviders: nil, origin: .outsideClient(grant: grant, run: runID),
                                      promptSource: .program(name: "agent"), feature: .agentRun, grant: .forClient(grantValue))
        request.sharedTabs = [shared.id]
        request.browserGrant = grantValue
        var renamed: [UUID] = []
        let requested = request
        let running = Task {
            await runner.run(requested, personaID: FakeHost.defaultPersona.id) { id, _, _, _ in
                renamed.append(id)
                return true
            }
        }
        try await waitUntil { !approvals.pending.isEmpty }
        let card = try #require(approvals.pending.first)
        #expect(card.rules == [.p19] && card.tabID == shared.id)
        #expect(await approvals.answer(card.id, with: .deny))
        let result = await running.value
        #expect(result.status == .completed && result.reply == "Named one tab.")
        #expect(renamed == [own.id])
        #expect(result.actions == [.renamedTab(tab: own.id, name: "Docs")])
        guard case .toolResult(let refusal)? = client.requests.last?.messages.last?.parts.last else { Issue.record("The model received no second result."); return }
        #expect(refusal.isError)
        #expect(reserved.count == 1 && reserved.first?.0 == .agentRun(grant: grant) && reserved.first?.1 == 7)
        let entries = activity.entries.filter { $0.grantID == grant && $0.event == .toolCall }
        #expect(entries.map(\.tool) == ["rename_tab", "rename_tab"])
        #expect(entries.map(\.decision) == [.auto, .denied])
        #expect(entries.map(\.rule) == [nil, nil])
        // Each call names its tab's site, as the client's own calls do.
        // It also names the run.
        #expect(entries.map(\.site) == ["docs.example", "mail.example"])
        #expect(entries.allSatisfy { $0.runID == runID })
        // A dry run's rename is logged as previewed.
        var dry = request
        dry.options.dryRun = true
        dry.tabs = [own.id]
        _ = await runner.run(dry, personaID: FakeHost.defaultPersona.id) { _, _, _, _ in true }
        #expect(activity.entries.last?.outcome == "previewed")
        // Arch refuses a hook's feature or a tab outside the client's before reaching any model.
        let requests = client.requests.count
        var wrong = request
        wrong.feature = .agentHook(UUID())
        #expect(await runner.run(wrong, personaID: FakeHost.defaultPersona.id) { _, _, _, _ in true }.code == "notGranted")
        wrong = request
        wrong.tabs = [UUID()]
        #expect(await runner.run(wrong, personaID: FakeHost.defaultPersona.id) { _, _, _, _ in true }.code == "notGranted")
        #expect(client.requests.count == requests)
    }

    private func connected(_ harness: Harness, scopes: AgentGrantScopes = AgentGrantScopes(), level: AgentAccessLevel = .askBeforeActing) async throws -> (AgentService, TestClient) {
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: level, scopes: scopes)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        return (service, client)
    }

    @Test func renameTabNamesTheClientsOwnTabUnderP19() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness)
        harness.host.pages[URL(string: "https://docs.example/start")!] = (title: "Docs", text: "Docs")
        let opened = try await client.callTool("open_tab", ["url": "https://docs.example/start"])
        #expect(opened.status == .ok)
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let named = try await client.callTool("rename_tab", ["tab": .string(handle), "name": "  Docs home\nsecond line"])
        #expect(named.status == .ok && named.structured?["name"] == "Docs home")
        let tab = try #require(harness.host.tabs.first { $0.agentOwnerID == service.grants.first?.id })
        #expect(suggestedNames[tab.id] == .some("Docs home"))
        #expect(try await client.callTool("rename_tab", ["tab": "t99", "name": "x"]).code == "tabNotFound")
        #expect(service.activity.entries.contains { $0.tool == "rename_tab" && $0.outcome == "ok" })
        let index = try #require(harness.host.tabs.firstIndex { $0.id == tab.id })
        // While the tab loads another address, the name would be for the page it is leaving.
        harness.host.tabs[index].url = URL(string: "https://docs.example/next")
        committedAddresses[tab.id] = URL(string: "https://docs.example/start")
        #expect(try await client.callTool("rename_tab", ["tab": .string(handle), "name": "Next"]).code == "stale")
        committedAddresses[tab.id] = nil
        // A site excluded from AI is renamed like any other.
        harness.host.tabs[index].url = URL(string: "https://excluded.example/inbox")
        #expect(try await client.callTool("rename_tab", ["tab": .string(handle), "name": "Inbox"]).status == .ok && suggestedNames[tab.id] == .some("Inbox"))
        // A tab the user took over is no longer the client's: P17.
        harness.host.tabs[index].url = URL(string: "https://docs.example/start")
        harness.host.tabs[index].agentOwnerID = nil
        #expect(try await client.callTool("rename_tab", ["tab": .string(handle), "name": "Docs"]).code == AgentRule.p17.rawValue)
    }

    @Test func automaticModesRenameSharedTabsWithoutAnotherCard() async throws {
        for level in [AgentAccessLevel.actInAgentTabs, .alwaysAllow] {
            let harness = try Harness()
            defer { harness.cleanUp() }
            let (service, client) = try await connected(harness, level: level)
            _ = try await client.callTool("list_spaces")
            let grant = try #require(service.grants.first)
            let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Inbox", url: URL(string: "https://mail.example/inbox"), isLoading: false, engine: .webKit)
            let handle: String
            if level == .alwaysAllow {
                harness.host.tabs.append(tab)
                harness.host.userTabIDs.insert(tab.id)
                let listed = try await client.callTool("list_tabs", ["scope": "all"])
                guard case .array(let tabs) = try #require(listed.structured?["tabs"]) else {
                    Issue.record("Expected a tab list.")
                    return
                }
                handle = try #require(tabs.first?["handle"]?.stringValue)
            } else {
                handle = try await share(tab, service, client, harness)
            }
            let named = try await client.callTool("rename_tab", ["tab": .string(handle), "name": "Mail"])
            #expect(named.status == .ok && suggestedNames[tab.id] == .some("Mail"))
            #expect(service.approvals.pending.isEmpty)
        }
    }

    /// Shares the user's tab with the client through `request_tab` by answering its card with Share.
    /// Returns the client's handle for the tab.
    private func share(_ tab: AgentTabInfo, _ service: AgentService, _ client: TestClient, _ harness: Harness) async throws -> String {
        harness.host.tabs.append(tab)
        harness.host.userTabIDs.insert(tab.id)
        let request = Task { try await client.callTool("request_tab", ["reason": "Name the inbox", "access": "read"]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let card = try #require(service.approvals.pending.first)
        #expect(await service.approvals.answer(card.id, with: .tab(tab.id)))
        return try #require(try await request.value.structured?["tab"]?.stringValue)
    }

    /// The card the client's `rename_tab` call opens.
    private func renameCard(_ handle: String, _ name: String, _ service: AgentService, _ client: TestClient) async throws -> (AgentApproval, Task<AgentToolResult, any Error>) {
        let call = Task { try await client.callTool("rename_tab", ["tab": .string(handle), "name": .string(name)]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        return (try #require(service.approvals.pending.first), call)
    }

    @Test func renameTabAsksOnceOnP19sCardBeforeRenamingATabTheUserShared() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness)
        _ = try await client.callTool("list_spaces")
        let grant = try #require(service.grants.first)
        let userTab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Inbox (3)", url: URL(string: "https://mail.example/inbox"), isLoading: false, engine: .webKit)
        let handle = try await share(userTab, service, client, harness)
        let prompts = harness.authenticator.count

        // The card belongs to P19.
        // It is not sensitive.
        // It shows the tab's title and site, with the name as its exact text.
        var (card, call) = try await renameCard(handle, "Mail", service, client)
        #expect(card.kind == .renameSharedTab && card.rules == [.p19] && !card.isSensitive && !card.needsAuthentication(for: .allowOnTab))
        #expect(card.offers == [.allowOnTab, .deny, .denyAndStop, .reply("")] && AgentApprovalAnswer.allowOnTab.title(site: card.site) == catalogText("Allow for This Tab"))
        #expect(card.action == "Rename your tab \u{201C}Inbox (3)\u{201D} on mail.example" && card.exactText == "Mail")
        #expect(card.tabID == userTab.id && card.tabHandle == handle && card.site == "mail.example")
        // The panel groups it with the client's other cards for the tab's page.
        // Here, those cards come from the client's second connection.
        let second = try TestClient(harness.location)
        _ = try await second.hello()
        let approval = Task { try await second.callTool("request_approval", ["summary": "Archive the inbox", "kind": "other", "tab": .string(handle)]) }
        try await waitUntil { service.approvals.pending.count == 2 }
        #expect(service.approvals.groups(of: grant.id).map { $0.map(\.id) } == [service.approvals.pending.map(\.id)])
        #expect(await service.approvals.answer(try #require(service.approvals.pending.last).id, with: .deny))
        #expect(try await approval.value.status == .denied)
        #expect(await service.approvals.answer(card.id, with: .deny))
        #expect(try await call.value.status == .denied)
        #expect(suggestedNames[userTab.id] == nil)

        // The tab's next document withdraws the card.
        // The name does not apply because it was for the page the tab left.
        (card, call) = try await renameCard(handle, "Mail", service, client)
        harness.host.userDocumentDidEnd?(userTab.id, userTab.documentID)
        #expect(try await call.value.status == .stale)
        #expect(suggestedNames[userTab.id] == nil)

        // Allow for This Tab names the tab without Touch ID.
        // The client's later renames of the tab ask nothing.
        (card, call) = try await renameCard(handle, "Mail", service, client)
        #expect(await service.approvals.answer(card.id, with: .allowOnTab))
        let named = try await call.value
        #expect(named.status == .ok && named.structured?["name"] == "Mail")
        #expect(suggestedNames[userTab.id] == .some("Mail") && harness.authenticator.count == prompts)
        #expect(service.activity.entries.last { $0.tool == "rename_tab" }?.decision == .approved)
        let later = try await client.callTool("rename_tab", ["tab": .string(handle), "name": "Inbox"])
        #expect(later.status == .ok && service.approvals.pending.isEmpty && suggestedNames[userTab.id] == .some("Inbox"))
        #expect(service.activity.entries.last { $0.tool == "rename_tab" }?.decision == .auto)
    }

    @Test func renameTabAsksNothingForASharedTabWhoseNameTheUserKeeps() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness)
        _ = try await client.callTool("list_spaces")
        let grant = try #require(service.grants.first)
        let userTab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Inbox", url: URL(string: "https://mail.example/inbox"), isLoading: false, engine: .webKit)
        let handle = try await share(userTab, service, client, harness)
        userNamedTabs.insert(userTab.id)
        // The user's name stays whatever the user answers, so no card asks.
        let kept = try await client.callTool("rename_tab", ["tab": .string(handle), "name": "Mail"])
        #expect(kept.status == .refused && kept.code == "userNamed" && service.approvals.pending.isEmpty)
        #expect(suggestedNames[userTab.id] == nil)
    }

    @Test func renameTabChecksASharedTabAgainOnceTheUserAllowsIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness)
        _ = try await client.callTool("list_spaces")
        let grant = try #require(service.grants.first)
        func userTab(_ address: String) -> AgentTabInfo {
            AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Inbox", url: URL(string: address), isLoading: false, engine: .webKit)
        }
        func index(of tab: AgentTabInfo) throws -> Int { try #require(harness.host.tabs.firstIndex { $0.id == tab.id }) }

        // A site that routes by fragment sets another fragment while the card waits.
        // This keeps the page the name belongs to.
        let routed = userTab("https://mail.example/inbox")
        let routedHandle = try await share(routed, service, client, harness)
        var (card, call) = try await renameCard(routedHandle, "Mail", service, client)
        harness.host.tabs[try index(of: routed)].url = URL(string: "https://mail.example/inbox#message-2")
        #expect(await service.approvals.answer(card.id, with: .allowOnTab))
        #expect(try await call.value.status == .ok && suggestedNames[routed.id] == .some("Mail"))

        // Loading another address while the card waits keeps the name from applying.
        // The name belongs to the page the tab leaves.
        let loading = userTab("https://mail.example/drafts")
        var handle = try await share(loading, service, client, harness)
        (card, call) = try await renameCard(handle, "Drafts", service, client)
        harness.host.tabs[try index(of: loading)].url = URL(string: "https://mail.example/sent")
        committedAddresses[loading.id] = URL(string: "https://mail.example/drafts")
        #expect(await service.approvals.answer(card.id, with: .allowOnTab))
        #expect(try await call.value.code == "stale" && suggestedNames[loading.id] == nil)

        // A tab moved into another agent's folder while the card waits refuses with P17.
        let moved = userTab("https://mail.example/archive")
        handle = try await share(moved, service, client, harness)
        (card, call) = try await renameCard(handle, "Archive", service, client)
        harness.host.tabs[try index(of: moved)].agentOwnerID = UUID()
        #expect(await service.approvals.answer(card.id, with: .allowOnTab))
        #expect(try await call.value.code == AgentRule.p17.rawValue && suggestedNames[moved.id] == nil)

        // A tab moved into the client's own agent folder renames as the client's agent tabs do.
        let adopted = userTab("https://mail.example/starred")
        handle = try await share(adopted, service, client, harness)
        (card, call) = try await renameCard(handle, "Starred", service, client)
        harness.host.tabs[try index(of: adopted)].agentOwnerID = grant.id
        #expect(await service.approvals.answer(card.id, with: .allowOnTab))
        #expect(try await call.value.status == .ok && suggestedNames[adopted.id] == .some("Starred"))

        // Moving a tab into an agent folder ends its allowance.
        // Once the user shares it again, its next rename asks again.
        harness.host.tabs[try index(of: routed)].agentOwnerID = UUID()
        #expect(try await client.callTool("rename_tab", ["tab": .string(routedHandle), "name": "Mail"]).code == AgentRule.p17.rawValue)
        harness.host.tabs[try index(of: routed)].agentOwnerID = nil
        let again = Task { try await client.callTool("request_tab", ["reason": "Name the inbox", "access": "read"]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        #expect(await service.approvals.answer(try #require(service.approvals.pending.first).id, with: .tab(routed.id)))
        #expect(try await again.value.structured?["tab"]?.stringValue == routedHandle)
        (card, call) = try await renameCard(routedHandle, "Inbox", service, client)
        #expect(card.tabID == routed.id)
        #expect(await service.approvals.answer(card.id, with: .deny))
        #expect(try await call.value.status == .denied && suggestedNames[routed.id] == .some("Mail"))

        // A tab that closes while the card waits withdraws it.
        let closing = userTab("https://mail.example/spam")
        handle = try await share(closing, service, client, harness)
        (card, call) = try await renameCard(handle, "Spam", service, client)
        harness.host.tabs.removeAll { $0.id == closing.id }
        harness.host.userDocumentDidEnd?(closing.id, closing.documentID)
        let closed = try await call.value
        #expect(closed.status == .stale && closed.text == "\(handle) closed or left the client before the user answered.")

        // A call that Stop All Agents cancels while the user's Allow comes renames nothing.
        let stopped = userTab("https://mail.example/trash")
        handle = try await share(stopped, service, client, harness)
        (card, call) = try await renameCard(handle, "Trash", service, client)
        let logged = service.activity.entries.filter { $0.tool == "rename_tab" }.count
        #expect(await service.approvals.answer(card.id, with: .allowOnTab))
        service.stopAllAgents()
        _ = try? await call.value
        try await waitUntil { service.activity.entries.filter { $0.tool == "rename_tab" }.count > logged }
        #expect(suggestedNames[stopped.id] == nil)
    }

    /// Gives the service a runner over a scripted model.
    /// The model renames `t1` to "Named" in each run's first request.
    /// It finishes in the second request.
    /// Returns the model.
    private func scriptedRuns(_ service: AgentService, _ harness: Harness) -> ScriptedClient {
        let model = ScriptedClient { index in
            index.isMultiple(of: 2) ? [.event(.toolCall(AIToolCall(id: "r\(index)", name: "rename_tab", arguments: Data(#"{"tab":"t1","name":"Named"}"#.utf8)))), .event(.finished(.toolUse))]
                : [.event(.text("Done.")), .event(.finished(.completed))]
        }
        let provider = provider
        service.runService = AgentRunner(host: harness.host, client: model, activity: service.activity, resolve: { _, _ in [AIModelRef(provider: provider.id, model: "selected")] },
                                         provider: { $0 == provider.id ? provider : nil }, reserve: { _, _ in true })
        return model
    }

    @Test func aRunWithKeepNothingRecordsNeitherRunNorToolActivity() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness, scopes: AgentGrantScopes(startTasks: true), level: .alwaysAllow)
        _ = scriptedRuns(service, harness)
        _ = try await client.callTool("open_tab", ["url": "https://docs.example/"])
        let previous = service.activity.entries
        let result = try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "record": "none"])
        #expect(result["status"] == "completed")
        #expect(service.activity.entries.count == previous.count)
    }

    @Test(arguments: ["click", "run_script"], [AgentAccessLevel.readOnly, .askBeforeActing, .actInAgentTabs, .alwaysAllow])
    func serviceRunsDispatchPageActionsUnderTheClientsMode(tool: String, mode: AgentAccessLevel) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness, scopes: AgentGrantScopes(startTasks: true), level: mode)
        _ = try await client.callTool("list_spaces")
        let grant = try #require(service.grants.first)
        let page = try await FixturePage("form")
        let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Form", url: page.url, isLoading: false, engine: .webKit, agentOwnerID: grant.id)
        harness.host.tabs.append(tab)
        harness.host.webContents[tab.id] = page.contents
        let model = ScriptedClient { index in
            if tool == "click", index == 0 {
                return [.event(.toolCall(AIToolCall(id: "outline", name: "snapshot", arguments: Data(#"{"tab":"t1"}"#.utf8)))), .event(.finished(.toolUse))]
            }
            if index == (tool == "click" ? 1 : 0) {
                let args = tool == "click" ? #"{"tab":"t1","ref":"e12"}"# : #"{"tab":"t1","script":"document.body.dataset.runTool = 'changed'; return 7"}"#
                return [.event(.toolCall(AIToolCall(id: "action", name: tool, arguments: Data(args.utf8)))), .event(.finished(.toolUse))]
            }
            return [.event(.finished(.completed))]
        }
        let provider = provider
        service.runService = AgentRunner(host: harness.host, client: model, resolve: { _, _ in [AIModelRef(provider: provider.id, model: "selected")] },
                                         provider: { $0 == provider.id ? provider : nil }, reserve: { _, _ in true })
        let tools: AgentJSON = .array((tool == "click" ? ["snapshot", "click"] : ["run_script"]).map(AgentJSON.string))
        let run = Task { try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Use the requested page tool", "tabAccess": "page", "tools": tools, "limits": ["rounds": 3]]) }
        if mode == .askBeforeActing {
            try await waitUntil { !service.approvals.pending.isEmpty }
            let card = try #require(service.approvals.pending.first)
            #expect(card.ownerID == grant.id)
            #expect(await service.approvals.answer(card.id, with: .allowOnce))
        }
        let result = try await run.value
        let didChange = tool == "click" ? (try await page.evaluate("document.querySelector('[name=gift]').checked") as? Bool) == true
            : (try await page.evaluate("document.body.dataset.runTool") as? String) == "changed"
        #expect(didChange == (mode != .readOnly))
        #expect(service.approvals.pending.isEmpty)
        if mode != .readOnly {
            #expect(result["status"] == "completed")
            let action = try #require(model.requests.last?.messages.last?.parts.compactMap { part -> AIToolResult? in
                if case .toolResult(let result) = part { return result }; return nil
            }.last)
            #expect(!action.isError)
        } else if result["status"] == "completed" {
            let action = try #require(model.requests.last?.messages.last?.parts.compactMap { part -> AIToolResult? in
                if case .toolResult(let result) = part { return result }; return nil
            }.last)
            #expect(action.isError)
        } else {
            #expect(result["status"] == "refused")
        }
    }

    @Test func aRunListsDownloadsOnlyFromItsSelectedTabs() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness, scopes: AgentGrantScopes(startTasks: true), level: .alwaysAllow)
        _ = try await client.callTool("list_spaces")
        let grant = try #require(service.grants.first)
        let first = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Selected", url: URL(string: "https://docs.example/one"), isLoading: false, engine: .webKit, agentOwnerID: grant.id)
        let second = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Unselected", url: URL(string: "https://docs.example/two"), isLoading: false, engine: .webKit, agentOwnerID: grant.id)
        harness.host.tabs += [first, second]
        _ = try await client.callTool("list_tabs")
        harness.host.downloads[grant.id] = [
            AgentDownloadInfo(name: "selected.txt", completedBytes: 1, totalBytes: 1, state: .completed, sourceTabID: first.id),
            AgentDownloadInfo(name: "unselected.txt", completedBytes: 1, totalBytes: 1, state: .completed, sourceTabID: second.id),
            AgentDownloadInfo(name: "unknown-source.txt", completedBytes: 1, totalBytes: 1, state: .completed),
        ]
        let model = ScriptedClient { index in
            index == 0 ? [.event(.toolCall(AIToolCall(id: "downloads", name: "list_downloads", arguments: Data("{}".utf8)))), .event(.finished(.toolUse))]
                : [.event(.finished(.completed))]
        }
        let provider = provider
        service.runService = AgentRunner(host: harness.host, client: model, resolve: { _, _ in [AIModelRef(provider: provider.id, model: "selected")] },
                                         provider: { $0 == provider.id ? provider : nil }, reserve: { _, _ in true })
        let result = try await client.call(AgentControlMethod.agentRun, params: ["prompt": "List downloads", "tabs": ["t1"], "tools": ["list_downloads"]])
        #expect(result["status"] == "completed")
        let answer = try #require(model.requests.last?.messages.last?.parts.compactMap { part -> AIToolResult? in
            if case .toolResult(let result) = part { return result }; return nil
        }.last)
        let text = answer.parts.compactMap { part -> String? in if case .text(let text) = part { return text }; return nil }.joined()
        #expect(!answer.isError && text.contains("selected.txt") && !text.contains("unselected.txt") && !text.contains("unknown-source.txt"))
    }

    @Test func aServiceRunAsksOnlyWhenItsSnapshotExplicitlyRevealsValues() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness, scopes: AgentGrantScopes(startTasks: true))
        _ = try await client.callTool("list_spaces")
        let grant = try #require(service.grants.first)
        let page = try await FixturePage("form")
        let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Form", url: page.url, isLoading: false, engine: .webKit, agentOwnerID: grant.id)
        harness.host.tabs.append(tab)
        harness.host.webContents[tab.id] = page.contents
        let model = ScriptedClient { index in
            switch index {
            case 0: return [.event(.toolCall(AIToolCall(id: "masked", name: "snapshot", arguments: Data(#"{"tab":"t1"}"#.utf8)))), .event(.finished(.toolUse))]
            case 1: return [.event(.toolCall(AIToolCall(id: "revealed", name: "snapshot", arguments: Data(#"{"tab":"t1","reveal":true}"#.utf8)))), .event(.finished(.toolUse))]
            default: return [.event(.finished(.completed))]
            }
        }
        let provider = provider
        service.runService = AgentRunner(host: harness.host, client: model, resolve: { _, _ in [AIModelRef(provider: provider.id, model: "selected")] },
                                         provider: { $0 == provider.id ? provider : nil }, reserve: { _, _ in true })
        let run = Task { try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Read the values", "tabAccess": "page", "tools": ["snapshot"], "limits": ["rounds": 3]]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        #expect(model.requests.count == 2)
        let masked = try #require(model.requests.last?.messages.last?.parts.compactMap { part -> AIToolResult? in
            if case .toolResult(let result) = part { return result }; return nil
        }.first)
        let maskedText = masked.parts.compactMap { part -> String? in if case .page(let page) = part { return page.text }; return nil }.joined()
        #expect(!masked.isError && !maskedText.contains("hunter2"))
        let card = try #require(service.approvals.pending.first)
        #expect(card.rules == [.p15] && card.isSensitive)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(try await run.value["status"] == "completed")
        let revealed = try #require(model.requests.last?.messages.last?.parts.compactMap { part -> AIToolResult? in
            if case .toolResult(let result) = part { return result }; return nil
        }.first)
        let revealedText = revealed.parts.compactMap { part -> String? in if case .page(let page) = part { return page.text }; return nil }.joined()
        #expect(!revealed.isError && revealedText.contains("hunter2") && service.approvals.pending.isEmpty)
    }

    @Test func agentRunRenamesASharedTabOnlyOnceTheUserAllowedIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness, scopes: AgentGrantScopes(startTasks: true))
        _ = scriptedRuns(service, harness)
        _ = try await client.callTool("list_spaces")
        let grant = try #require(service.grants.first)
        let userTab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Inbox", url: URL(string: "https://mail.example/inbox"), isLoading: false, engine: .webKit)
        let shared = try await share(userTab, service, client, harness)
        let deniedRun = Task { try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "tabs": [.string(shared)]]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        var card = try #require(service.approvals.pending.first)
        #expect(card.kind == .step && card.rules == [.p19])
        #expect(await service.approvals.answer(card.id, with: .deny))
        let refused = try await deniedRun.value
        #expect(refused["status"] == "refused" && refused["code"] == "approvalDenied")
        #expect(suggestedNames[userTab.id] == nil)
        let approvedRun = Task { try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "tabs": [.string(shared)]]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        card = try #require(service.approvals.pending.first)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        let allowed = try await approvedRun.value
        #expect(allowed["status"] == "completed" && allowed["actions"] == [["renamedTab": ["tab": .string(shared), "name": "Named"]]])
        #expect(suggestedNames[userTab.id] == .some("Named"))
    }

    @Test func agentRunBindsEachTabsCommittedAddress() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness, scopes: AgentGrantScopes(startTasks: true))
        let model = scriptedRuns(service, harness)
        harness.host.pages[URL(string: "https://docs.example/start")!] = (title: "Docs", text: "Docs")
        let opened = try await client.callTool("open_tab", ["url": "https://docs.example/start"])
        let own = try #require(opened.structured?["tab"]?.stringValue)
        let grant = try #require(service.grants.first)
        let tab = try #require(harness.host.tabs.first { $0.agentOwnerID == grant.id })
        let index = try #require(harness.host.tabs.firstIndex { $0.id == tab.id })
        // While the tab loads another address, the run binds the committed page that the tab is leaving.
        // The tab therefore joins no run.
        // A run with no other tab is `stale`, as `rename_tab` is.
        harness.host.tabs[index].url = URL(string: "https://docs.example/next")
        committedAddresses[tab.id] = URL(string: "https://docs.example/start")
        let loading = try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "tabs": [.string(own)]])
        #expect(loading["status"] == "refused" && loading["code"] == "stale")
        #expect(model.requests.isEmpty && suggestedNames[tab.id] == nil)
        #expect(service.activity.entries.last { $0.event == .agentRun }?.rule == "stale")
        // Once the load commits, the run names the page the tab shows.
        committedAddresses[tab.id] = nil
        let committed = try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "tabs": [.string(own)]])
        #expect(committed["status"] == "completed" && committed["actions"] == [["renamedTab": ["tab": .string(own), "name": "Named"]]])
        #expect(suggestedNames[tab.id] == .some("Named"))
    }

    @Test func agentRunNamesRenamedTabsByTheClientsHandles() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness)
        harness.host.pages[URL(string: "https://docs.example/start")!] = (title: "Docs", text: "Docs")
        let opened = try await client.callTool("open_tab", ["url": "https://docs.example/start"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let grant = try #require(service.grants.first)
        let tab = try #require(harness.host.tabs.first { $0.agentOwnerID == grant.id })
        let answer = service.clientJSON(of: AgentRunResult(status: .completed, actions: [.renamedTab(tab: tab.id, name: "Docs")]), for: grant)
        #expect(answer["actions"] == [["renamedTab": ["tab": .string(handle), "name": "Docs"]]])
        #expect(answer["status"] == "completed")
    }

    @Test func agentRunNeedsStartAgentTasksAndATab() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (_, client) = try await connected(harness)
        await #expect(throws: AgentClientError.self) {
            _ = try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it"])
        }
        let scoped = try Harness()
        defer { scoped.cleanUp() }
        let (service, starter) = try await connected(scoped, scopes: AgentGrantScopes(startTasks: true))
        let result = try await starter.call(AgentControlMethod.agentRun, params: ["prompt": "Name it"])
        #expect(result["status"] == "refused" && result["code"] == "noTab")
        #expect(service.activity.entries.contains { $0.event == .agentRun && $0.rule == "noTab" })
        let other = try await starter.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "tabs": ["t5"]])
        #expect(other["code"] == "tabNotFound")
    }

    /// A run follows the client's grant as it is now: the program's own calls, which mark the grant used at another time, leave the run going, and a level the user lowers while the run goes applies to its next call.
    @Test func aRunFollowsTheLiveGrant() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness, scopes: AgentGrantScopes(startTasks: true), level: .alwaysAllow)
        _ = scriptedRuns(service, harness)
        harness.host.pages[URL(string: "https://docs.example/start")!] = (title: "Docs", text: "Docs")
        let opened = try await client.callTool("open_tab", ["url": "https://docs.example/start"])
        let own = try #require(opened.structured?["tab"]?.stringValue)
        let grant = try #require(service.grants.first)
        let tab = try #require(harness.host.tabs.first { $0.agentOwnerID == grant.id })
        // The clock moves on, so agent/run marks the grant used at a new time before the run starts.
        harness.now = harness.now.addingTimeInterval(60)
        let named = try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "tabs": [.string(own)]])
        #expect(named["status"] == "completed" && named["actions"] == [["renamedTab": ["tab": .string(own), "name": "Named"]]])
        #expect(suggestedNames[tab.id] == .some("Named"))
        #expect(service.grants.first?.lastUsedAt == harness.now)

        // The user lowers the grant to Read Only while the run's first request runs: its rename is refused under the new level.
        suggestedNames[tab.id] = nil
        let lowered = ScriptedClient { index in
            index == 0 ? [.perform { await MainActor.run { service.setAccess(.readOnly, scopes: grant.scopes, for: grant.id) } },
                          .event(.toolCall(AIToolCall(id: "r0", name: "rename_tab", arguments: Data(#"{"tab":"t1","name":"Named"}"#.utf8)))), .event(.finished(.toolUse))]
                : [.event(.text("Done.")), .event(.finished(.completed))]
        }
        let provider = provider
        service.runService = AgentRunner(host: harness.host, client: lowered, activity: service.activity, resolve: { _, _ in [AIModelRef(provider: provider.id, model: "selected")] },
                                         provider: { $0 == provider.id ? provider : nil }, reserve: { _, _ in true })
        harness.now = harness.now.addingTimeInterval(60)
        let refused = try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "tabs": [.string(own)]])
        #expect(service.grants.first?.level == .readOnly)
        #expect(refused["status"] == "completed" && suggestedNames[tab.id] == nil)
        let result = try #require(lowered.requests.last?.messages.last?.parts.compactMap { part -> AIToolResult? in
            if case .toolResult(let result) = part { return result }; return nil
        }.last)
        #expect(result.isError)
    }

    /// A run started under Read Only offers `rename_tab` and refuses it; once the user raises the level while the run goes, the run's next call renames.
    @Test func aRaisedLevelMakesRenameTabCallableOnTheRunsNextCall() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let (service, client) = try await connected(harness, scopes: AgentGrantScopes(startTasks: true), level: .readOnly)
        harness.host.pages[URL(string: "https://docs.example/start")!] = (title: "Docs", text: "Docs")
        let opened = try await client.callTool("open_tab", ["url": "https://docs.example/start"])
        let own = try #require(opened.structured?["tab"]?.stringValue)
        let grant = try #require(service.grants.first)
        let tab = try #require(harness.host.tabs.first { $0.agentOwnerID == grant.id })
        suggestedNames[tab.id] = nil
        let raised = ScriptedClient { index in
            switch index {
            case 0: return [.event(.toolCall(AIToolCall(id: "r0", name: "rename_tab", arguments: Data(#"{"tab":"t1","name":"Before"}"#.utf8)))), .event(.finished(.toolUse))]
            case 1: return [.perform { await MainActor.run { service.setAccess(.actInAgentTabs, scopes: grant.scopes, for: grant.id) } },
                            .event(.toolCall(AIToolCall(id: "r1", name: "rename_tab", arguments: Data(#"{"tab":"t1","name":"After"}"#.utf8)))), .event(.finished(.toolUse))]
            default: return [.event(.text("Done.")), .event(.finished(.completed))]
            }
        }
        let provider = provider
        service.runService = AgentRunner(host: harness.host, client: raised, activity: service.activity, resolve: { _, _ in [AIModelRef(provider: provider.id, model: "selected")] },
                                         provider: { $0 == provider.id ? provider : nil }, reserve: { _, _ in true })
        let result = try await client.call(AgentControlMethod.agentRun, params: ["prompt": "Name it", "tabs": [.string(own)], "limits": ["rounds": 3]])
        #expect(service.grants.first?.level == .actInAgentTabs)
        // The run offered rename_tab from the start, under Read Only.
        #expect(raised.requests.first?.tools.contains { $0.name == AgentToolCatalog.renameTab.name } == true)
        func toolResult(_ request: Int) -> AIToolResult? {
            guard request < raised.requests.count else { return nil }
            return raised.requests[request].messages.last?.parts.compactMap { part -> AIToolResult? in
                if case .toolResult(let result) = part { return result }; return nil
            }.last
        }
        #expect(raised.requests.count == 3)
        #expect(toolResult(1)?.isError == true)
        #expect(toolResult(2)?.isError == false)
        #expect(result["status"] == "completed" && result["actions"] == [["renamedTab": ["tab": .string(own), "name": "After"]]])
        #expect(suggestedNames[tab.id] == .some("After"))
    }
}
