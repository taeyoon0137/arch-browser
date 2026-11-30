// Activity remains visible at every access level; its controls target the displayed owner and tab.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct AgentActingControlTests {
    @Test(arguments: AgentPluginGrantChoice.Level.allCases, AgentPluginGrantChoice.Approvals.allCases)
    func pluginActivityNamesItsOwnerAtEveryAccessLevel(_ level: AgentPluginGrantChoice.Level,
                                                     _ approvals: AgentPluginGrantChoice.Approvals) async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.level = level
        choice.approvals = approvals
        choice.persona = .all
        choice.spaces = .all
        #expect(await fixture.grant(choice, service: service))
        let tab = page(in: fixture), access = UUID()
        fixture.host.tabs = [tab]
        let handle = try await handle(of: tab.id, service: service, fixture: fixture, access: access)
        #expect(service.acting.actors(on: tab.id).isEmpty)
        fixture.host.beforeReturningContent = {
            #expect(service.acting.tabIDs == [tab.id])
            #expect(service.acting.actors(on: tab.id).map(\.id) == [access])
            #expect(service.acting.actors(on: tab.id).map(\.name) == ["Test Plugin"])
        }
        let result = await fixture.call("read_text", ["tab": .string(handle)], service: service, accessID: access)
        #expect(result.status == .ok)
        #expect(service.acting.tabIDs == [tab.id])
        service.endPluginAccess(access)
        #expect(service.acting.actors(on: tab.id).isEmpty)
    }

    @Test(arguments: AgentAccessLevel.allCases, ["MCP Client", "CLI Client"])
    func outsideClientsNameTheirActivityAtEveryLevel(_ level: AgentAccessLevel, _ name: String) async {
        let host = PluginGrantHost(), owner = UUID()
        let persona = host.personas[0].id, space = host.spaces(in: host.personas[0].id)[0].id
        let grant = AgentGrant(id: owner,
                               client: AgentClientIdentity(key: .unsigned(path: "/test/client", codeHash: "test"), name: name,
                                                           executablePath: "/test/client", host: nil, isInterpreter: false),
                               personaID: persona, spaceID: space, level: level, scopes: AgentGrantScopes(),
                               expiry: .whenArchQuits, grantedAt: Date())
        let tab = AgentTabInfo(id: UUID(), spaceID: space, title: "Page", url: URL(string: "https://example.org/"),
                               isLoading: false, engine: .webKit, agentOwnerID: owner)
        host.tabs = [tab]
        let state = AgentGrantState(), acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        var tools = AgentToolHost(host: host, allowsAI: { _ in true })
        tools.acting = acting
        tools.connectionID = UUID()
        host.beforeReturningContent = {
            #expect(acting.tabIDs == [tab.id])
            #expect(acting.actors(on: tab.id).map(\.name) == [name])
        }
        let call = AgentToolCall(name: "read_text", arguments: ["tab": .string(state.handles.tabs.handle(for: tab.id))])
        #expect(await tools.run(call, for: grant, state: state).result.status == .ok)
        #expect(acting.actors(on: tab.id).map(\.id) == [owner])
        state.cancelCalls()
        #expect(acting.actors(on: tab.id).isEmpty)
    }

    @Test(arguments: AgentAccessLevel.allCases)
    func inAppSessionsNameTheirActivityAtEveryLevel(_ level: AgentAccessLevel) async {
        let host = PluginGrantHost()
        let persona = host.personas[0].id, space = host.spaces(in: host.personas[0].id)[0].id
        let tab = AgentTabInfo(id: UUID(), spaceID: space, title: "Page", url: URL(string: "https://example.org/"),
                               isLoading: false, engine: .chromium)
        host.tabs = [tab]
        let session = AgentSession(title: "Review this page", personaID: persona, spaceID: space, origin: .app, mode: level,
                                   model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [tab.id], tools: ["read_text"])
        let acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        var tools = AgentToolHost(host: host, allowsAI: { _ in true })
        tools.acting = acting
        host.beforeReturningContent = {
            #expect(acting.tabIDs == [tab.id])
            #expect(acting.actors(on: tab.id).map(\.name) == [session.title])
        }
        let call = AgentToolCall(name: "read_text", arguments: ["tab": .string(session.handles.tabs.handle(for: tab.id))])
        #expect(await tools.run(call, in: session, searchesHistory: false).status == .ok)
        #expect(acting.actors(on: tab.id).map(\.id) == [session.id])
        session.stop()
        #expect(acting.actors(on: tab.id).isEmpty)
    }

    @Test func stopCancelsOnlyTheDisplayedPluginsWorkOnThatTabAndKeepsItsGrant() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        #expect(await fixture.grant(AgentPluginGrantChoice(), service: service))
        let tab = page(in: fixture), otherTab = page(in: fixture), access = UUID(), otherAccess = UUID()
        fixture.host.tabs = [tab, otherTab]
        let tabHandle = try await handle(of: tab.id, service: service, fixture: fixture, access: access)
        let otherTabHandle = try await handle(of: otherTab.id, service: service, fixture: fixture, access: access)
        let otherActorHandle = try await handle(of: tab.id, service: service, fixture: fixture, access: otherAccess)
        fixture.host.holdsReadableContent = true
        let first = Task { await fixture.call("read_text", ["tab": .string(tabHandle)], service: service, accessID: access) }
        let second = Task { await fixture.call("read_text", ["tab": .string(otherTabHandle)], service: service, accessID: access) }
        let third = Task { await fixture.call("read_text", ["tab": .string(otherActorHandle)], service: service, accessID: otherAccess) }
        try await waitUntil { fixture.host.pendingReadableContent.count == 3 }
        #expect(Set(service.acting.actors(on: tab.id).map(\.id)) == [access, otherAccess])
        service.stopActing(ownerID: access, tabID: tab.id)
        #expect(service.acting.actors(on: tab.id).map(\.id) == [otherAccess])
        #expect(service.acting.actors(on: otherTab.id).map(\.id) == [access])
        #expect(service.pluginGrant(pluginID: fixture.pluginID, personaID: fixture.personaID) != nil)
        #expect(await first.value.code == "ended")
        for pending in fixture.host.pendingReadableContent {
            pending.completion(.success(EngineReadableContent(url: tab.url!, title: "Page", text: "Late page text", isTruncated: false)))
        }
        #expect(await second.value.status == .ok)
        #expect(await third.value.status == .ok)
        #expect(service.acting.actors(on: tab.id).map(\.id) == [otherAccess])
    }

    @Test func revokeEndsThePluginGrantAndAllOfItsActivity() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAllTabs
        choice.approvals = .automatic
        choice.duration = .always
        #expect(await fixture.grant(choice, service: service))
        let tab = page(in: fixture), access = UUID()
        fixture.host.tabs = [tab]
        let handle = try await handle(of: tab.id, service: service, fixture: fixture, access: access)
        fixture.host.holdsReadableContent = true
        let read = Task { await fixture.call("read_text", ["tab": .string(handle)], service: service, accessID: access) }
        try await waitUntil { !fixture.host.pendingReadableContent.isEmpty }
        service.revokeActingAccess(ownerID: access, tabID: tab.id)
        #expect(service.acting.actors(on: tab.id).isEmpty)
        #expect(service.pluginGrant(pluginID: fixture.pluginID, personaID: fixture.personaID) == nil)
        #expect(service.fullControlPluginGrants.isEmpty)
        #expect(await read.value.code == "ended")
        #expect(await fixture.call("read_text", ["tab": .string(handle)], service: service, accessID: access).code == "notGranted")
        #expect(await fixture.call("list_tabs", service: service, accessID: UUID()).code == "notGranted")
        service.stop()
        let next = await fixture.makeService()
        #expect(next.pluginGrantRecords.isEmpty)
    }

    @Test func stopWithdrawsTheTabsWaitingApprovalAndCannotApplyItsLateAnswer() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAllTabs
        #expect(await fixture.grant(choice, service: service))
        let tab = page(in: fixture), access = UUID()
        fixture.host.tabs = [tab]
        let handle = try await handle(of: tab.id, service: service, fixture: fixture, access: access)
        #expect(await fixture.call("read_text", ["tab": .string(handle)], service: service, accessID: access).status == .ok)
        let navigate = Task {
            await fixture.call("navigate", ["tab": .string(handle), "url": "https://example.org/next"], service: service, accessID: access)
        }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let card = try #require(service.approvals.pending.first)
        #expect(card.ownerID == access && card.tabID == tab.id)
        service.stopActing(ownerID: access, tabID: tab.id)
        #expect(!service.approvals.isPending(card.id))
        #expect(!(await service.approvals.answer(card.id, with: .allowOnce)))
        let result = await navigate.value
        if let pending = result.approval {
            #expect(await fixture.call("approval_wait", ["approval": .string(pending)], service: service, accessID: access).code == "ended")
        } else {
            #expect(result.code == "ended")
        }
        #expect(fixture.host.navigations.isEmpty)
        #expect(service.acting.actors(on: tab.id).isEmpty)
        #expect(service.pluginGrant(pluginID: fixture.pluginID, personaID: fixture.personaID) != nil)
    }

    private func page(in fixture: PluginGrantFixture) -> AgentTabInfo {
        AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Page", url: URL(string: "https://example.org/"),
                     isLoading: false, engine: .webKit)
    }

    private func handle(of tabID: UUID, service: AgentService, fixture: PluginGrantFixture, access: UUID) async throws -> String {
        let listed = await fixture.call("list_tabs", service: service, accessID: access)
        #expect(listed.status == .ok)
        return try #require(service.pluginAccesses[access]).state.handles.tabs.handle(for: tabID)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(condition())
    }
}
