// The grant tools of an in-app session (docs/agents.md, Tools ▸ Settings): list_grants reads in every mode; set_grant_access, set_grant_scope, and revoke_grant change an outside program's grant through the service's calls Settings ▸ Automation ▸ Other Programs makes, as the mode decides, and only grants and scopes within the session's tab range.
import AgentControl
import Combine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct GrantToolTests {
    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    @Test func grantToolsFollowTheSessionsModeAndRange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        #expect(try await client.callTool("session_info").status == .ok)
        let grant = try #require(service.grants.first)
        let id = AgentJSON.string(grant.id.uuidString)
        let touchIDs = harness.authenticator.count

        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Change the grants", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .readOnly, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        let tools = service.sessionTools(for: session)

        // Read Only lists the grant and changes nothing.
        let listed = await call(tools, "list_grants")
        #expect(listed.status == .ok && listed.text.contains(grant.id.uuidString) && listed.text.contains("Ask Before Acting"))
        #expect(await call(tools, "set_grant_access", ["grant": id, "access": "readOnly"]).status != .ok && service.grants.first?.level == .askBeforeActing)

        // Act in Agent Tabs changes the access, the extra scopes, and the runs a day at once, through the service's setters.
        session.setMode(.actInAgentTabs)
        let changed = await call(tools, "set_grant_access", ["grant": id, "access": "alwaysAllow", "search_history": true, "start_tasks": true, "runs_per_day": 50])
        #expect(changed.status == .ok && service.approvals.pending.isEmpty)
        let now = try #require(service.grants.first)
        #expect(now.level == .alwaysAllow && now.scopes.searchHistory && now.scopes.startTasks && !now.scopes.watchEvents && now.runsPerDay == 50)
        #expect(await call(tools, "set_grant_access", ["grant": .string(UUID().uuidString), "access": "readOnly"]).code == "grantNotFound")
        // The runs a day are the user's number: Arch sets no ceiling of its own on it.
        #expect(await call(tools, "set_grant_access", ["grant": id, "runs_per_day": 50_000]).status == .ok && service.grants.first?.runsPerDay == 50_000)
        // A number no Int holds is refused, not trapped on, and leaves the grant as it was.
        #expect(await call(tools, "set_grant_access", ["grant": id, "runs_per_day": .number(1e20)]).code == "invalidArguments" && service.grants.first?.runsPerDay == 50_000)
        service.setRunsPerDay(1_000_000, for: grant.id)
        #expect(service.grants.first?.runsPerDay == 1_000_000)
        service.setRunsPerDay(50, for: grant.id)

        // The scope stays within the tab range: the Work Persona and All Personas need All Personas' range; no Touch ID asks.
        #expect(await call(tools, "set_grant_scope", ["grant": id, "personas": ["Work"]]).code == AgentRule.p17.rawValue)
        #expect(await call(tools, "set_grant_scope", ["grant": id, "personas": ["all"]]).code == AgentRule.p17.rawValue)
        session.setTabRange(.allPersonas)
        #expect(await call(tools, "set_grant_scope", ["grant": id, "personas": ["all"]]).status == .ok)
        #expect(service.grants.first?.scope == AgentGrantScope(personaIDs: nil, spaceIDs: nil) && harness.authenticator.count == touchIDs)
        let only = await call(tools, "set_grant_scope", ["grant": id, "personas": ["Default"], "spaces": [.string("Default / \(space.name)")]])
        #expect(only.status == .ok && service.grants.first?.scope == AgentGrantScope(personaIDs: [persona], spaceIDs: [space.id]))

        // A grant with All Personas is out of a Persona range's reach.
        #expect(await call(tools, "set_grant_scope", ["grant": id, "personas": ["all"], "spaces": ["all"]]).status == .ok)
        session.setTabRange(.persona)
        #expect(await call(tools, "list_grants").text.contains(grant.id.uuidString) == false)
        #expect(await call(tools, "revoke_grant", ["grant": id]).code == "grantNotFound")
        session.setTabRange(.allPersonas)

        // Ask Before Acting asks once on the card; Allow revokes the grant.
        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "revoke_grant", ["grant": id]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action.hasPrefix("Revoke the access of") && service.grants.count == 1)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && service.grants.isEmpty)
    }

    /// A change that ran answers with its result and is recorded when Stop ends the session's turn while it runs.
    @Test func aChangeStopInterruptedKeepsItsResult() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        #expect(try await client.callTool("session_info").status == .ok)
        let grant = try #require(service.grants.first)

        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Change the grants", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .alwaysAllow, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        let tools = service.sessionTools(for: session)

        // The service announces the grant's change as it makes it; Stop comes then.
        var stopped = false
        let watch = service.objectWillChange.sink { _ in
            guard !stopped, service.grants.first?.level == .readOnly else { return }
            stopped = true
            session.stop()
        }
        defer { watch.cancel() }
        let changed = await call(tools, "set_grant_access", ["grant": .string(grant.id.uuidString), "access": "readOnly"])
        #expect(stopped && changed.status == .ok && service.grants.first?.level == .readOnly)
        #expect(service.activity.entries.contains { $0.event == .toolCall && $0.tool == "set_grant_access" })
    }

    /// An outside program stays within its own grant: it lowers its grant as its level allows, cannot raise its access, scopes, runs a day, or reach, and gets the answer when it revokes its own grant.
    @Test func anOutsideProgramStaysWithinItsOwnGrant() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .actInAgentTabs)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        #expect(try await client.callTool("session_info").status == .ok)
        let grant = try #require(service.grants.first)
        let id = AgentJSON.string(grant.id.uuidString)
        #expect(try await client.callTool("list_grants").text.contains(grant.id.uuidString))

        for arguments: [String: AgentJSON] in [["access": "alwaysAllow"], ["start_tasks": true], ["search_history": true], ["watch_events": true], ["runs_per_day": 2_000],
                                                ["access": "readOnly", "start_tasks": true]] {
            var call = arguments
            call["grant"] = id
            #expect(try await client.callTool("set_grant_access", call).code == AgentRule.p17.rawValue, "\(arguments)")
        }
        #expect(try await client.callTool("set_grant_scope", ["grant": id, "personas": ["all"]]).code == AgentRule.p17.rawValue)
        #expect(try await client.callTool("set_grant_scope", ["grant": id, "personas": ["Work"]]).code == AgentRule.p17.rawValue)
        #expect(service.grants.first?.level == .actInAgentTabs && service.grants.first?.scopes == grant.scopes && service.grants.first?.scope == grant.scope)

        // Lowering follows the level: Act in Agent Tabs changes at once.
        #expect(try await client.callTool("set_grant_access", ["grant": id, "runs_per_day": 10]).status == .ok && service.grants.first?.runsPerDay == 10)

        // Revoking its own grant answers first, then ends the grant.
        #expect(try await client.callTool("revoke_grant", ["grant": id]).status == .ok)
        try await waitUntil { service.grants.isEmpty }
    }

    /// An in-app session with This Space's Tabs reaches its own space alone for grants, and once that space is deleted, none (`SettingsToolTests` checks the site rules).
    @Test func aSpaceRangeReachesItsOwnSpaceAlone() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        #expect(try await client.callTool("session_info").status == .ok)
        let grant = try #require(service.grants.first)

        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let spaces = harness.host.spaces(in: persona)
        let session = try service.startSession(AgentService.SessionStart(task: "Change the grants", personaID: persona, spaceID: spaces[0].id, attachedTabIDs: [], mode: .alwaysAllow, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        let tools = service.sessionTools(for: session)
        session.setTabRange(.space)

        // The grant reaches the Persona's other space too, so it is out of reach; the session's own space is in it.
        #expect(await call(tools, "list_grants").text.contains(grant.id.uuidString) == false)

        // Once its space is deleted, the session reaches no space and says so rather than opening the tab elsewhere.
        harness.host.spacesByPersona[persona] = [spaces[1]]
        let opened = await call(tools, "open_tab", ["url": "https://example.com/"])
        #expect(opened.code == "noSpace" && opened.text.contains("space was deleted"))
        harness.host.spacesByPersona[persona] = spaces
        session.setTabRange(.persona)
        #expect(await call(tools, "list_grants").text.contains(grant.id.uuidString))
    }

    /// An Ask Before Acting program that revokes its own grant: the approval_wait waiting on the card gets its ok reply first, and the grant ends after it.
    @Test func anApprovalWaitAnswersBeforeTheOwnGrantEnds() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        // A short answer wait, so that the call answers approvalPending; the approval_wait below gets a long one, which the card's answer ends at once.
        service.setCallAnswerSeconds(1)
        #expect(service.settings.callAnswerSeconds == 1)
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, duration: .day)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        #expect(try await client.callTool("session_info").status == .ok)
        let grant = try #require(service.grants.first)

        let first = try await client.callTool("revoke_grant", ["grant": .string(grant.id.uuidString)])
        #expect(first.status == .approvalPending)
        let handle = try #require(first.approval)
        let card = try #require(service.approvals.pending.first)
        service.setCallAnswerSeconds(600)
        try client.connection.send(.request(id: .number(91), method: AgentControlMethod.toolsCall, params: AgentToolCall(name: "approval_wait", arguments: ["approval": .string(handle)]).params))
        // The answer comes once the approval_wait waits on the call.
        try await waitUntil { (service.state(for: grant).pendingCalls[handle]?.waiters ?? 0) > 0 }
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        var answer: AgentToolResult?
        while answer == nil {
            if case .result(.number(91), let payload) = try await client.receive() { answer = try payload.decode(as: AgentToolResult.self) }
        }
        #expect(answer?.status == .ok && answer?.structured?["grant"] == .string(grant.id.uuidString))
        try await waitUntil { service.grants.isEmpty }
        // The approval_wait was recorded, and so answered, before the grant ended.
        let entries = service.activity.entries
        let waited = try #require(entries.firstIndex { $0.tool == "approval_wait" })
        let revoked = try #require(entries.firstIndex { $0.event == .revoked && $0.grantID == grant.id })
        #expect(waited < revoked)
    }

    /// The list reads in Read Only; changes wait for the user and revoking is destructive.
    @Test func catalogClassesTheGrantTools() {
        let tools = Dictionary(uniqueKeysWithValues: AgentToolCatalog.grantTools.map { ($0.name, $0) })
        #expect(tools["list_grants"]?.toolClass == .reads)
        for name in ["set_grant_access", "set_grant_scope", "revoke_grant"] {
            #expect(tools[name]?.toolClass == .interacts && tools[name]?.traits.contains(.waitsForUser) == true)
        }
        #expect(tools["revoke_grant"]?.traits.contains(.destructive) == true)
        #expect(AgentToolCatalog.grantTools.allSatisfy { tool in AgentToolHost.servedTools.contains(tool.name) && AgentToolCatalog.tools.contains { $0.name == tool.name } })
    }
}
