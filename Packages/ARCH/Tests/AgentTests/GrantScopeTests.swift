import AgentControl
import Events
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct GrantScopeTests {
    private func grant(_ host: FakeHost, scope: AgentGrantScope? = nil) -> AgentGrant {
        AgentGrant(client: AgentClientIdentity(key: .unsigned(path: "/opt/agent", codeHash: "00"), name: "agent", executablePath: "/opt/agent", host: nil, isInterpreter: false),
                   personaID: FakeHost.defaultPersona.id, spaceID: host.spaces(in: FakeHost.defaultPersona.id)[0].id, level: .readOnly, scopes: AgentGrantScopes(),
                   expiry: .whenArchQuits, grantedAt: Date(), scope: scope)
    }

    @Test func selectedSpacesStayWithinSelectedPersonasAfterMovesAndDeletion() {
        let host = FakeHost()
        let home = host.spaces(in: FakeHost.defaultPersona.id)[0]
        let office = host.spaces(in: FakeHost.workPersona.id)[0]
        let scope = AgentGrantScope(personaIDs: [FakeHost.defaultPersona.id], spaceIDs: [home.id, office.id])
        let selected = grant(host, scope: scope)
        #expect(selected.allowedSpaces(in: host) == [home])
        host.spacesByPersona[FakeHost.defaultPersona.id]?.removeAll { $0.id == home.id }
        host.spacesByPersona[FakeHost.workPersona.id]?.append(home)
        #expect(selected.allowedSpaces(in: host).isEmpty)
        #expect(!selected.allows(persona: FakeHost.workPersona.id, space: home.id, in: host))
        #expect(AgentToolHost(host: host, allowsAI: { _ in true }).space(of: selected) == nil)
    }

    @Test func allScopesFollowNewPersonasAndSpacesButSelectedScopesDoNot() {
        let host = FakeHost()
        let all = grant(host, scope: AgentGrantScope(personaIDs: nil, spaceIDs: nil))
        let selected = grant(host, scope: AgentGrantScope(personaIDs: [FakeHost.defaultPersona.id, FakeHost.workPersona.id], spaceIDs: nil))
        let added = AgentPersonaInfo(id: UUID(), name: "Research")
        host.personas.append(added)
        let space = AgentSpaceInfo(id: UUID(), name: "Lab")
        host.spacesByPersona[added.id] = [space]
        #expect(all.allowedPersonas(in: host).count == 3)
        #expect(all.allowedSpaces(in: host).contains(space))
        #expect(!selected.allowedPersonas(in: host).contains(added))
        #expect(!selected.allowedSpaces(in: host).contains(space))
        let newWorkSpace = AgentSpaceInfo(id: UUID(), name: "Drafts")
        host.spacesByPersona[FakeHost.workPersona.id]?.append(newWorkSpace)
        #expect(selected.allowedSpaces(in: host).contains(newWorkSpace))
    }

    @Test func legacyGrantDecodesWithItsOriginalPersonaAndAllSpaces() throws {
        let host = FakeHost()
        let original = grant(host)
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(AgentGrant.self, from: encoded)
        #expect(decoded.scope == nil)
        #expect(decoded.allowedPersonas(in: host) == [FakeHost.defaultPersona])
        #expect(decoded.allowedSpaces(in: host) == host.spaces(in: FakeHost.defaultPersona.id))
    }

    @Test func olderSettingsReadersNeverSeeScopedGrantsAsLegacyGrants() throws {
        let host = FakeHost()
        let old = grant(host)
        let scoped = grant(host, scope: AgentGrantScope(personaIDs: [FakeHost.defaultPersona.id], spaceIDs: [old.spaceID]))
        var settings = AgentSettings()
        settings.grants = [old, scoped]
        let data = try JSONEncoder().encode(settings)
        let json = try AgentJSON.decode(data)
        #expect(try json["grants"]?.decode(as: [AgentGrant].self) == [old])
        #expect(try json["scopedGrants"]?.decode(as: [AgentGrant].self) == [scoped])
        #expect(try JSONDecoder().decode(AgentSettings.self, from: data).grants == [old, scoped])
    }

    @Test func oneOrSeveralPersonasResolveOnlyTheSelectedSpaces() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let home = harness.host.spaces(in: FakeHost.defaultPersona.id)[0]
        let office = harness.host.spaces(in: FakeHost.workPersona.id)[0]
        harness.prompt.answers = [AgentGrantChoice(persona: .selected([FakeHost.defaultPersona.id, FakeHost.workPersona.id]), spaces: .selected([home.id, office.id]))]
        let service = try await harness.makeOpenService()
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let listed = try await client.callTool("list_spaces")
        #expect(listed.status == .ok)
        let saved = try #require(service.grants.first)
        #expect(saved.allowedSpaces(in: harness.host) == [home, office])
        #expect(harness.authenticator.count == 1)
        let opened = try await client.callTool("open_tab", ["url": "https://example.org", "space": "s2"])
        #expect(opened.status == .ok)
        #expect(harness.host.openedOwners.last?.spaceID == office.id)
        let denied = try await client.callTool("open_tab", ["url": "https://example.org", "space": "s99"])
        #expect(denied.code == "noSpace")
    }

    @Test func aDedicatedSpaceIsCreatedOnlyAfterApprovalAndDoesNotExposeSiblings() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let before = harness.host.spaces(in: FakeHost.defaultPersona.id)
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), spaces: .own)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        #expect(harness.host.spaces(in: FakeHost.defaultPersona.id) == before)
        _ = try await client.callTool("list_spaces")
        let saved = try #require(service.grants.first)
        let own = try #require(saved.allowedSpaces(in: harness.host).first)
        #expect(own.name == "agent")
        #expect(!before.contains(own))
        #expect(saved.allowedSpaces(in: harness.host).count == 1)
        #expect(harness.host.spaces(in: FakeHost.defaultPersona.id).count == before.count + 1)
    }

    @Test(arguments: AgentAccessLevel.allCases, AgentGrantChoice.Duration.allCases)
    func agentsOwnSpaceOpensWithEveryAccessAndDuration(_ level: AgentAccessLevel, _ duration: AgentGrantChoice.Duration) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let choice = AgentGrantChoice(level: level, duration: duration, spaces: .own)
        harness.prompt.answers = [choice]
        let service = try await harness.makeOpenService()
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        #expect(harness.host.madeAgentsPersonas == 0)

        let opened = try await client.callTool("open_tab", ["url": "https://example.org"])
        #expect(opened.status == .ok)
        let saved = try #require(service.grants.first)
        let agentsID = try #require(service.settings.agentsPersonaID)
        let own = try #require(saved.allowedSpaces(in: harness.host).first)
        #expect(saved.personaID == agentsID)
        #expect(saved.allowedPersonas(in: harness.host).map(\.id) == [agentsID])
        #expect(saved.allowedSpaces(in: harness.host) == [own])
        #expect(own.name == "agent")
        #expect(harness.host.spaces(in: agentsID).count == 2)
        #expect(harness.host.openedOwners.last?.spaceID == own.id)
        #expect(saved.level == level)
        #expect(saved.expiry == duration.expiry(from: harness.now))
        let authenticationCount = level != .readOnly || duration == .day || duration == .untilRevoked ? 1 : 0
        #expect(harness.authenticator.count == authenticationCount)

        _ = try await client.call(AgentControlMethod.grantRelease)
        #expect(service.grants.isEmpty)
    }

    @Test func anEmptyOrDeletedSelectionNeverBecomesAll() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .selected([]), spaces: .all)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        await #expect(throws: (any Error).self) { try await client.callTool("list_spaces") }
        #expect(service.grants.isEmpty)
        #expect(harness.host.madeAgentsPersonas == 0)
    }

    @Test func onceBelongsToOneConnectionAndItsEndLeavesOtherOnceGrantsAlone() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(duration: .once), AgentGrantChoice(duration: .once)]
        var first: TestClient? = try TestClient(harness.location)
        _ = try await first?.hello()
        _ = try await first?.callTool("session_info")
        let firstID = try #require(service.grants.first?.id)
        let second = try TestClient(harness.location)
        #expect(try await second.hello().status == .noGrant)
        _ = try await second.callTool("session_info")
        #expect(service.launchGrants.count == 2)
        #expect(service.settings.grants.isEmpty)
        first = nil
        try await waitUntil { !service.grants.contains { $0.id == firstID } }
        #expect(service.grants.count == 1)
        #expect(try await second.callTool("list_spaces").status == .ok)
        #expect(harness.prompt.requests.count == 2)
        _ = try await second.call(AgentControlMethod.grantRelease)
        #expect(service.grants.isEmpty)
    }

    @Test(arguments: [AgentGrantChoice.Duration.once, .untilQuit, .day, .untilRevoked])
    func durationSurvivesOnlyAsLongAsChosen(_ duration: AgentGrantChoice.Duration) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .all, duration: duration, spaces: .all)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        _ = try await client.callTool("list_spaces")
        let original = try #require(service.grants.first)
        let persisted = duration == .day || duration == .untilRevoked
        #expect(service.settings.grants.count == (persisted ? 1 : 0))
        #expect(original.expiry == duration.expiry(from: harness.now))
        service.stop()
        let relaunched = try harness.makeService()
        try await harness.settled(relaunched)
        #expect(relaunched.grants.count == (persisted ? 1 : 0))
        if persisted {
            #expect(relaunched.grants.first?.scope == AgentGrantScope(personaIDs: nil, spaceIDs: nil))
            harness.now += 24 * 60 * 60
            relaunched.expireGrants()
            #expect(relaunched.grants.count == (duration == .day ? 0 : 1))
            if duration == .untilRevoked { relaunched.revoke(original.id); #expect(relaunched.grants.isEmpty) }
        }
    }

    @Test func movedSharedAndOwnedTabsImmediatelyLeaveTheGrantScope() {
        let host = FakeHost()
        let home = host.spaces(in: FakeHost.defaultPersona.id)[0]
        let outside = host.spaces(in: FakeHost.defaultPersona.id)[1]
        let selected = grant(host, scope: AgentGrantScope(personaIDs: [FakeHost.defaultPersona.id], spaceIDs: [home.id]))
        let tools = AgentToolHost(host: host, allowsAI: { _ in true })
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

    @Test func spaceTransitionsRedactExcludedSidesAndKeepAllowedPersonas() throws {
        let host = FakeHost()
        let home = host.spaces(in: FakeHost.defaultPersona.id)[0]
        let reading = host.spaces(in: FakeHost.defaultPersona.id)[1]
        let office = host.spaces(in: FakeHost.workPersona.id)[0]
        let selected = grant(host, scope: AgentGrantScope(personaIDs: nil, spaceIDs: [home.id, office.id]))
        let reader = AgentEventReader(grant: selected, state: AgentGrantState(), buffer: AgentEventBuffer(), ownTabs: [], allowsAI: { _ in true },
                                      allowsPlace: { selected.allows(persona: $0, space: $1, in: host) })
        func transition(from: AgentSpaceInfo, persona: UUID, to: AgentSpaceInfo, other: UUID) -> AgentJSON? {
            reader.view(of: BrowserEvent(id: UUID(), sequence: 1, date: Date(), payload: .spaceSwitched(windowID: UUID(), spaceID: to.id, personaID: other,
                                                                                                    previousSpaceID: from.id, previousPersonaID: persona), cause: nil))
        }
        let left = try #require(transition(from: home, persona: FakeHost.defaultPersona.id, to: reading, other: FakeHost.defaultPersona.id))
        #expect(left["from"]?["space"]?.stringValue != nil)
        #expect(left["to"] == ["outsideScope": true])
        #expect(AgentEventLine.text(for: left).contains("outside the granted scope"))
        let entered = try #require(transition(from: reading, persona: FakeHost.defaultPersona.id, to: office, other: FakeHost.workPersona.id))
        #expect(entered["from"] == ["outsideScope": true])
        #expect(entered["to"]?["space"]?.stringValue != nil)
        let both = try #require(transition(from: home, persona: FakeHost.defaultPersona.id, to: office, other: FakeHost.workPersona.id))
        #expect(both["from"]?["space"]?.stringValue != nil && both["to"]?["space"]?.stringValue != nil)
        #expect(transition(from: reading, persona: FakeHost.defaultPersona.id, to: reading, other: FakeHost.defaultPersona.id) == nil)
    }

    @Test func clientIdentityUsesNameAndAbbreviatesOnlyTheSecondaryPath() {
        let home = NSHomeDirectory()
        let path = home + "/tools/client/bin/helper"
        let client = AgentClientIdentity(key: .unsigned(path: path, codeHash: "00"), name: home + "/bin/client", executablePath: path, host: nil, isInterpreter: false)
        #expect(client.shortName == "client")
        #expect(client.displayName == "client")
        #expect(client.shortenedPath == "~/tools/client/bin/helper")
    }
}
