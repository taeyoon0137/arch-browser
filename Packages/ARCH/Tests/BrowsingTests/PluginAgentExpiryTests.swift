// Expiry takes effect in callbacks and waiting cards before the service's periodic cleanup runs.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct PluginAgentExpiryTests {
    @Test func expiredGrantRefusesEngineCallbacksBeforeTheExpiryTimer() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        choice.approvals = .automatic
        choice.duration = .day
        #expect(await fixture.grant(choice, service: service))
        let accessID = UUID()
        #expect(await fixture.call("list_spaces", service: service, accessID: accessID).status == .ok)
        let access = try #require(service.pluginAccesses[accessID])
        let page = URL(string: "https://example.org/page")!
        let file = URL(string: "https://example.org/file.zip")!
        let tab = AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Page", url: page,
                               isLoading: false, engine: .webKit, agentOwnerID: accessID)
        fixture.host.tabs.append(tab)
        #expect(fixture.host.agentTabMayLoad?(accessID, tab.id, page, .navigation) == true)
        access.state.allowedDownloads.insert(file)
        fixture.now.addTimeInterval(24 * 60 * 60)
        // No call to expireGrants: the active object is still present and has not been stopped.
        #expect(!access.isStopped)
        #expect(fixture.host.agentTabMayLoad?(accessID, tab.id, page, .navigation) == false)
        #expect(fixture.host.agentTabMayDownload?(accessID, tab.id, file) == false)
        fixture.host.agentTabDidReport?(accessID, tab.id, .downloadAsked(file))
        #expect(service.approvals.pending.isEmpty)
        #expect(fixture.host.navigations.isEmpty)
        #expect(!service.activity.entries.contains { $0.tool == "plugin_approval" })
    }

    @Test func waitingApprovalCannotRunAfterItsGrantExpires() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        choice.duration = .day
        #expect(await fixture.grant(choice, service: service))
        let accessID = UUID()
        #expect(await fixture.call("list_spaces", service: service, accessID: accessID).status == .ok)
        let page = URL(string: "https://example.org/page")!
        let file = URL(string: "https://example.org/file.zip")!
        let tab = AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Page", url: page,
                               isLoading: false, engine: .webKit, agentOwnerID: accessID)
        fixture.host.tabs.append(tab)
        fixture.host.agentTabDidReport?(accessID, tab.id, .downloadAsked(file))
        let card = try #require(service.approvals.pending.first)
        #expect(card.ownerID == accessID)
        fixture.now.addTimeInterval(24 * 60 * 60)
        #expect(!(await service.approvals.answer(card.id, with: .allowOnce)))
        #expect(service.approvals.pending.isEmpty)
        #expect(fixture.host.navigations.isEmpty)
        #expect(service.pluginAccesses[accessID]?.state.allowedDownloads.contains(file) == false)
    }

    @Test func aReadWithholdsItsResultWhenTheGrantExpiresDuringTheCallback() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.duration = .day
        #expect(await fixture.grant(choice, service: service))
        let tab = AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Page", url: URL(string: "https://example.org/page"),
                               isLoading: false, engine: .webKit)
        fixture.host.tabs.append(tab)
        let accessID = UUID()
        #expect(await fixture.call("list_tabs", service: service, accessID: accessID).status == .ok)
        let state = try #require(service.pluginAccesses[accessID]?.state)
        let handle = state.handles.tabs.handle(for: tab.id)
        fixture.host.beforeReturningContent = { fixture.now.addTimeInterval(24 * 60 * 60) }
        let read = await fixture.call("read_text", ["tab": .string(handle)], service: service, accessID: accessID)
        #expect(read.status != .ok)
        #expect(!read.text.contains("Page text"))
    }
    @Test func aMovedTabLosesDownloadAllowancesAndWaitingCards() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        #expect(await fixture.grant(choice, service: service))
        let accessID = UUID()
        _ = await fixture.call("list_spaces", service: service, accessID: accessID)
        let state = try #require(service.pluginAccesses[accessID]?.state)
        let file = URL(string: "https://example.org/file.zip")!
        let tab = AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Page", url: URL(string: "https://example.org/page"),
                              isLoading: false, engine: .webKit, agentOwnerID: accessID)
        fixture.host.tabs.append(tab)
        fixture.host.agentTabDidReport?(accessID, tab.id, .downloadAsked(file))
        let card = try #require(service.approvals.pending.first)
        #expect(!card.offers.contains(.allowDownloadsFromSite))
        state.allowedDownloads.insert(file)
        fixture.host.tabs[0].spaceID = fixture.host.spaces(in: fixture.personaID)[1].id
        #expect(fixture.host.agentTabMayDownload?(accessID, tab.id, file) == false)
        #expect(!(await service.approvals.answer(card.id, with: .allowOnce)))
        #expect(fixture.host.navigations.isEmpty)
    }

}
