// A plugin with the default own-space grant reads nothing through a handle it makes up for a tab in another space, and a read returns nothing from a tab that left the space while its page was read. `list_tabs` filters by the same check as the read (`AgentToolHost.access(to:_:state:)`), so the refused read guards the list too.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct PluginAgentToolScopeTests {
    private let pluginID = "org.example.browser"

    private func grant(_ fixture: PluginGrantFixture, _ choice: AgentPluginGrantChoice = AgentPluginGrantChoice()) async throws -> AgentService {
        let service = await fixture.makeService()
        #expect(await service.setPluginGrant(choice, pluginID: pluginID, name: "Plugin Browser", personaID: fixture.host.personas[0].id,
                                            spaceID: fixture.host.spaces(in: fixture.host.personas[0].id)[0].id))
        return service
    }

    private func call(_ name: String, _ arguments: [String: AgentJSON] = [:], service: AgentService, fixture: PluginGrantFixture,
                      accessID: UUID) async -> AgentToolResult {
        await service.callPluginTool(AgentToolCall(name: name, arguments: arguments), accessID: accessID, pluginID: pluginID,
                                     name: "Plugin Browser", personaID: fixture.host.personas[0].id, searchesHistory: false)
    }

    private func rows(_ result: AgentToolResult, _ key: String) -> [AgentJSON] {
        guard case .array(let rows)? = result.structured?[key] else { return [] }
        return rows
    }

    @Test func movedTabsAndGuessedHandlesCannotEscapeScope() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = try await grant(fixture)
        let access = UUID()
        let tab = AgentTabInfo(id: UUID(), spaceID: fixture.spaceID, title: "Scoped page", url: URL(string: "https://example.org"),
                               isLoading: false, engine: .webKit)
        let otherSpace = fixture.host.spaces(in: fixture.personaID)[1].id
        let other = AgentTabInfo(id: UUID(), spaceID: otherSpace, title: "Other page", url: URL(string: "https://outside.example"),
                                 isLoading: false, engine: .webKit)
        fixture.host.tabs = [tab, other]
        let listed = await call("list_tabs", service: service, fixture: fixture, accessID: access)
        let handle = try #require(rows(listed, "tabs").first?["handle"]?.stringValue)
        let state = try #require(service.pluginAccesses[access]?.state)
        let forged = state.handles.tabs.handle(for: other.id)
        let denied = await call("read_text", ["tab": .string(forged)], service: service, fixture: fixture, accessID: access)
        #expect(denied.status == .refused)
        fixture.host.beforeReturningContent = { fixture.host.tabs[0].spaceID = otherSpace }
        let moved = await call("read_text", ["tab": .string(handle)], service: service, fixture: fixture, accessID: access)
        #expect(moved.status != .ok)
        #expect(!moved.text.contains("Page text"))
    }
}
