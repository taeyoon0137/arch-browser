// An outside client's grant (docs/agents.md, Outside clients: identity, grants, revocation): its own agent tabs and the tabs the user shared with it stop being readable as soon as they move outside the grant's selected spaces, and its level decides whether it navigates or closes the user's tabs it reaches.
import AgentControl
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct GrantScopeTests {
    private func grant(_ host: FakeHost, level: AgentAccessLevel = .readOnly, scope: AgentGrantScope? = nil) -> AgentGrant {
        AgentGrant(client: AgentClientIdentity(key: .unsigned(path: "/opt/agent", codeHash: "00"), name: "agent", executablePath: "/opt/agent", host: nil, isInterpreter: false),
                   personaID: FakeHost.defaultPersona.id, spaceID: host.spaces(in: FakeHost.defaultPersona.id)[0].id, level: level, scopes: AgentGrantScopes(),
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

    /// A grant reaches every user tab of its Personas, so only its level keeps a Read Only grant from moving or closing one. The edit this catches gives a kind of client that reach, or keeps it, while `navigate` or `close_tab` leaves the mode's step (`userTabStep`) out for that kind.
    @Test func aGrantsLevelDecidesWhetherItMovesOrClosesTheUsersTabs() async {
        let host = FakeHost()
        let tab = AgentTabInfo(id: UUID(), spaceID: host.spaces(in: FakeHost.defaultPersona.id)[0].id, title: "Page", url: URL(string: "https://example.org"), isLoading: false, engine: .webKit)
        host.tabs = [tab]
        host.userTabIDs = [tab.id]
        let tools = AgentToolHost(host: host)
        for level in [AgentAccessLevel.readOnly, .alwaysAllow] {
            let state = AgentGrantState()
            let handle = state.handles.tabs.handle(for: tab.id)
            for call in [AgentToolCall(name: "navigate", arguments: ["tab": .string(handle), "action": .string("reload")]), AgentToolCall(name: "close_tab", arguments: ["tab": .string(handle)])] {
                host.changedUserTabs = []
                _ = await tools.run(call, for: grant(host, level: level), state: state)
                #expect(host.changedUserTabs.isEmpty == (level == .readOnly))
            }
        }
    }
}
