// An outside client's grant scope (docs/agents.md, Outside clients: identity, grants, revocation): its own agent tabs and the tabs the user shared with it stop being readable as soon as they move outside the grant's selected spaces.
import AgentControl
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct GrantScopeTests {
    private func grant(_ host: FakeHost, scope: AgentGrantScope? = nil) -> AgentGrant {
        AgentGrant(client: AgentClientIdentity(key: .unsigned(path: "/opt/agent", codeHash: "00"), name: "agent", executablePath: "/opt/agent", host: nil, isInterpreter: false),
                   personaID: FakeHost.defaultPersona.id, spaceID: host.spaces(in: FakeHost.defaultPersona.id)[0].id, level: .readOnly, scopes: AgentGrantScopes(),
                   expiry: .whenArchQuits, grantedAt: Date(), scope: scope)
    }

    @Test func movedSharedAndOwnedTabsImmediatelyLeaveTheGrantScope() {
        let host = FakeHost()
        let home = host.spaces(in: FakeHost.defaultPersona.id)[0]
        let outside = host.spaces(in: FakeHost.defaultPersona.id)[1]
        let selected = grant(host, scope: AgentGrantScope(personaIDs: [FakeHost.defaultPersona.id], spaceIDs: [home.id]))
        let tools = AgentToolHost(host: host)
        let client = AgentToolClient(grant: selected)
        let state = AgentGrantState()
        var tab = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Page", url: URL(string: "https://example.org"), isLoading: false, engine: .webKit, agentOwnerID: selected.id)
        #expect(tools.mayStillRead(tab, client, state: state))
        tab.spaceID = outside.id
        #expect(!tools.mayStillRead(tab, client, state: state))
        tab.agentOwnerID = nil
        state.handles.sharedTabIDs = [tab.id]
        #expect(!tools.mayStillRead(tab, client, state: state))
        tab.spaceID = home.id
        #expect(tools.mayStillRead(tab, client, state: state))
    }
}
