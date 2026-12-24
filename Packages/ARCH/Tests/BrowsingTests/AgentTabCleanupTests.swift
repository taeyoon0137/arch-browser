// Arch closes an agent's tabs without asking, so a tab still in use must never go.
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct AgentTabCleanupTests {
    @Test func closesOnlyTabsNobodyUses() async throws {
        let fixture = try PluginGrantFixture()
        defer { fixture.cleanUp() }
        let service = await fixture.makeService()
        let grant = AgentGrant(client: AgentClientIdentity(key: .unsigned(path: "/agent", codeHash: "00"), name: "agent", executablePath: "/agent", host: nil, isInterpreter: false),
                               personaID: fixture.personaID, spaceID: fixture.spaceID, level: .readOnly, scopes: AgentGrantScopes(), expiry: .whenArchQuits, grantedAt: fixture.now)
        service.launchGrants = [grant]
        let page = URL(string: "https://example.com")!
        func open(_ owner: UUID) throws -> UUID {
            try #require(fixture.host.openAgentTab(at: page, engine: nil, for: AgentTabOwner(id: owner, spaceID: fixture.spaceID, folderName: "agent"))).id
        }
        func isOpen(_ id: UUID) -> Bool { fixture.host.tabs.contains { $0.id == id } }
        let idle = try open(grant.id), shown = try open(grant.id), quit = try open(grant.id), revoked = try open(UUID())
        fixture.host.tabsInUse = [shown]
        // The fixture reports no process as running.
        service.tabUses[quit] = AgentTabUse(date: fixture.now, program: AgentProcess(id: 1, start: AgentProcessStart(seconds: 1, microseconds: 0)))

        /// Lets the time pass with the checks that run meanwhile.
        func wait(minutes: Int) {
            for _ in 0 ..< minutes {
                fixture.now += 60
                service.closeUnusedAgentTabs()
            }
        }

        service.closeUnusedAgentTabs()
        wait(minutes: 4)
        #expect(isOpen(idle) && isOpen(shown) && isOpen(quit) && isOpen(revoked))
        wait(minutes: 2)
        #expect(isOpen(idle) && isOpen(shown) && !isOpen(quit) && !isOpen(revoked))
        // Access that ends after the tab went unused for a while still leaves the user time to see it.
        service.launchGrants = []
        wait(minutes: 4)
        #expect(isOpen(idle))
        service.launchGrants = [grant]
        // The Mac sleeps for a night.
        fixture.now += 8 * 60 * 60
        service.closeUnusedAgentTabs()
        #expect(isOpen(idle))
        wait(minutes: 21)
        #expect(!isOpen(idle) && isOpen(shown))
        // Its time starts when the user leaves it.
        fixture.host.tabsInUse = []
        wait(minutes: 29)
        #expect(isOpen(shown))
        wait(minutes: 2)
        #expect(!isOpen(shown))
    }
}
