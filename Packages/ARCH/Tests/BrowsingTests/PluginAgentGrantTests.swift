// Revoking a plugin grant ends the plugin's active instances at once, and the revocation stays in effect after the agents' service reads its settings again.
import AgentControl
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct PluginAgentGrantTests {
    @Test func revocationPersistsAndEndsActiveInstances() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        var choice = AgentPluginGrantChoice()
        choice.duration = .always
        choice.approvals = .automatic
        #expect(await fixture.grant(choice, service: service))
        let accessID = UUID()
        _ = await fixture.call("list_spaces", service: service, accessID: accessID)
        service.revokePluginGrant(pluginID: fixture.pluginID, personaID: fixture.personaID)
        #expect(service.pluginAccesses[accessID]?.isStopped == true)
        #expect(await fixture.call("list_spaces", service: service, accessID: UUID()).code == "notGranted")
        service.stop()
        let next = await fixture.makeService()
        #expect(await fixture.call("list_spaces", service: next, accessID: UUID()).code == "notGranted")
    }
}
