import AgentControl
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct PluginAccessTests {
    private func call(_ name: String, _ arguments: [String: AgentJSON] = [:], service: AgentService, accessID: UUID,
                      persona: UUID = FakeHost.defaultPersona.id, history: Bool = false) async -> AgentToolResult {
        await service.callPluginTool(AgentToolCall(name: name, arguments: arguments), accessID: accessID, pluginID: "org.example.browser",
                                     name: "Plugin Browser", personaID: persona, searchesHistory: history)
    }

    @Test func defaultPluginToolsReachOnlyThePluginsOwnSpaceAndOwnedTabs() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let access = UUID()
        let spaces = await call("list_spaces", service: service, accessID: access)
        #expect(spaces.status == .ok)
        #expect(spaces.text.contains("Home") && !spaces.text.contains("Reading") && !spaces.text.contains("Office"))
        let unavailable = await call("open_tab", ["url": "https://example.org", "space": "s2"], service: service, accessID: access)
        #expect(unavailable.code == "noSpace" && harness.host.openedOwners.isEmpty)
        let opened = await call("open_tab", ["url": "https://example.org", "space": "s1"], service: service, accessID: access)
        #expect(opened.status == .ok)
        let owner = try #require(harness.host.openedOwners.first)
        #expect(owner.id == access && harness.host.spaces(in: FakeHost.defaultPersona.id).contains { $0.id == owner.spaceID })
        #expect(service.grants.isEmpty && service.settings.grants.isEmpty && service.pluginGrants.map(\.id) == [access])
        #expect(service.pluginGrants.first?.level == .readOnly)
        #expect(service.connectedClients.map(\.id) == [access] && service.isAnyAgentActing)

        let other = UUID()
        let foreign = await call("open_tab", ["url": "https://example.net"], service: service, accessID: other, persona: FakeHost.workPersona.id)
        #expect(foreign.status == .ok)
        let foreignTab = try #require(harness.host.tabs.last)
        let state = try #require(service.pluginAccesses[access]?.state)
        let forged = state.handles.tabs.handle(for: foreignTab.id)
        let denied = await call("read_text", ["tab": .string(forged)], service: service, accessID: access)
        #expect(denied.status != .ok)
        let changedPersona = await call("list_spaces", service: service, accessID: access, persona: FakeHost.workPersona.id)
        #expect(changedPersona.code == "ended")
        let ownTabIndex = try #require(harness.host.tabs.firstIndex { $0.agentOwnerID == access })
        harness.host.tabs[ownTabIndex].spaceID = try #require(harness.host.spaces(in: FakeHost.workPersona.id).first?.id)
        let ownHandle = try #require(opened.structured?["tab"]?.stringValue)
        let moved = await call("read_text", ["tab": .string(ownHandle)], service: service, accessID: access)
        #expect(moved.status == .refused)
    }

    @Test func historyAndOtherExtraScopesNeedTheReviewedPluginGrant() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let access = UUID()
        let refused = await call("search_history", ["query": "example"], service: service, accessID: access)
        #expect(refused.status == .refused && harness.host.historySearchPersonas.isEmpty)
        let permissionOnly = await call("search_history", ["query": "example"], service: service, accessID: UUID(), persona: FakeHost.workPersona.id, history: true)
        #expect(permissionOnly.status == .refused && harness.host.historySearchPersonas.isEmpty)
        var choice = AgentPluginGrantChoice()
        choice.scopes.searchHistory = true
        #expect(await service.setPluginGrant(choice, pluginID: "org.example.browser", name: "Plugin Browser", personaID: FakeHost.workPersona.id,
                                            spaceID: try #require(harness.host.spaces(in: FakeHost.workPersona.id).first?.id)))
        let allowed = await call("search_history", ["query": "example"], service: service, accessID: UUID(), persona: FakeHost.workPersona.id)
        #expect(allowed.status == .ok && harness.host.historySearchPersonas == [FakeHost.workPersona.id])
        for name in ["watch_events", "agent_run", "task/start", "agent/run"] {
            let result = await call(name, service: service, accessID: access)
            #expect(result.status == .refused && result.code == "notGranted")
        }
    }

    /// P16 is retired: a plugin's own tab opens a site excluded from AI as its grant allows, as any other site.
    @Test func pluginToolsOpenAnExcludedSiteAsTheirGrantAllows() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let access = UUID()
        let result = await call("open_tab", ["url": "https://excluded.example/private"], service: service, accessID: access)
        #expect(result.status == .ok && harness.host.openedOwners.map(\.id) == [access])
    }

    @Test func pluginNamesWithSlashesRemainDisplayNames() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let access = UUID()
        _ = await service.callPluginTool(AgentToolCall(name: "list_spaces"), accessID: access, pluginID: "org.example.browser",
                                         name: "Read / Write", personaID: FakeHost.defaultPersona.id, searchesHistory: false)
        #expect(service.pluginGrants.first?.client.displayName == "Read / Write")
        #expect(service.panel.owners[access]?.name == "Read / Write")
    }

    @Test func stopAllCancelsPluginCallsClosesTheirTabsAndBlocksTheSameInstance() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let access = UUID()
        let opened = await call("open_tab", ["url": "https://example.org"], service: service, accessID: access)
        let tab = try #require(harness.host.tabs.first)
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        harness.host.silentTabIDs.insert(tab.id)
        let pending = Task { await call("read_text", ["tab": .string(handle)], service: service, accessID: access) }
        try await waitUntil { !harness.host.pendingReads.isEmpty }
        service.stopAllAgents()
        let ended = await pending.value
        #expect(ended.code == "ended" && harness.host.tabs.isEmpty && service.pluginGrants.isEmpty)
        #expect(service.acting.tabIDs.isEmpty)
        let denied = await call("open_tab", ["url": "https://example.net"], service: service, accessID: access)
        #expect(denied.code == "ended")
        let restarted = await call("list_spaces", service: service, accessID: UUID())
        #expect(restarted.status == .ok)
    }

    @Test func pluginApprovalsAreNamedReachableAndCancelledOnRevocation() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let access = UUID()
        let pending = Task { await call("ask_user", ["question": "Continue?"], service: service, accessID: access) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        #expect(service.panel.owners[access]?.name == "Plugin Browser")
        // A plugin's card shows on its tab or window, never in the agent panel.
        #expect(harness.host.shownOutsideCards == service.approvals.pending.map(\.id) && service.connectedClients.map(\.id) == [access])
        service.revokePluginGrant(pluginID: "org.example.browser", personaID: FakeHost.defaultPersona.id)
        let answer = await pending.value
        #expect(answer.code == "ended" && service.approvals.pending.isEmpty && service.pluginAccesses[access]?.isStopped == true)
        let retry = await call("list_spaces", service: service, accessID: UUID())
        #expect(retry.code == "notGranted")
    }

    @Test func editingTheGrantKeepsThePluginInstanceUsableWithItsNewScope() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let accessID = UUID()
        _ = await call("list_spaces", service: service, accessID: accessID)
        let previous = try #require(service.pluginAccesses[accessID])
        var choice = AgentPluginGrantChoice()
        choice.spaces = .all
        #expect(await service.setPluginGrant(choice, pluginID: "org.example.browser", name: "Plugin Browser", personaID: FakeHost.defaultPersona.id,
                                            spaceID: try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first?.id)))
        #expect(previous.isStopped && !previous.isCurrent())
        let spaces = await call("list_spaces", service: service, accessID: accessID)
        #expect(spaces.status == .ok && spaces.text.contains("Home") && spaces.text.contains("Reading") && !spaces.text.contains("Office"))
        #expect(service.pluginAccesses[accessID]?.record.id != previous.record.id)
    }

    @Test func deletingThePluginPersonaEndsItsAccess() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let access = UUID()
        _ = await call("open_tab", ["url": "https://example.org"], service: service, accessID: access, persona: FakeHost.workPersona.id)
        harness.host.deletePersona(FakeHost.workPersona.id)
        #expect(service.pluginGrants.isEmpty && harness.host.tabs.isEmpty)
        let result = await call("list_spaces", service: service, accessID: access, persona: FakeHost.workPersona.id)
        #expect(result.code == "ended")
    }
}
