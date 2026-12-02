// Calls of tools on the user's own MCP servers in an in-app Claude Code session (docs/agents.md, The user's own MCP servers): the setting reaches the runner, Always Allow answers at once, and a card shows the call and remembers Allow for This Session.
import AgentControl
import AI
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct ToolServerCallTests {
    nonisolated static let model = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")
    static let call = AIAgentToolPermission(tool: "mcp__claude_ai_Notion__notion-search", server: "claude.ai Notion", name: "notion-search",
                                            displayName: "Notion-Search", input: "{\n  \"query\" : \"trip\"\n}")

    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, FakeRunner) {
        service.setNewSessionMode(.alwaysAllow)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Find the trip page", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(Self.model))
        try await waitUntil { session.model != nil }
        return (session, runner)
    }

    @Test func theSettingIsOnByDefaultAndReachesTheRunner() async throws {
        #expect(AgentSettings().inAppAgentsUseToolServers)
        let old = try JSONDecoder().decode(AgentSettings.self, from: Data(#"{"allowsOutsideClients":false}"#.utf8))
        #expect(old.inAppAgentsUseToolServers)
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (_, runner) = try await start(service, harness, mode: .askBeforeActing)
        #expect(runner.request.usesToolServers)
        #expect(runner.toolPermission != nil)
        service.setInAppAgentsUseToolServers(false)
        _ = try await start(service, harness, mode: .askBeforeActing)
        #expect(harness.runners.last?.request.usesToolServers == false)
    }

    @Test func alwaysAllowRunsTheCallAndTheTranscriptShowsIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try await start(service, harness, mode: .alwaysAllow)
        let answer = await runner.toolPermission?(Self.call)
        #expect(answer == .allow)
        #expect(service.approvals.pending.isEmpty)
        #expect(session.transcript.items.contains { if case .step(let step) = $0.kind { step.tool == Self.call.tool && step.status == .ok } else { false } })
    }

    @Test func aCardShowsTheCallAndAllowForThisSessionAnswersLaterCalls() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try await start(service, harness, mode: .askBeforeActing)
        let ask = try #require(runner.toolPermission)
        let first = Task { await ask(Self.call) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.kind == .toolServerCall)
        #expect(card.action == "Use Notion-Search on claude.ai Notion")
        #expect(card.exactText == Self.call.input)
        #expect(card.offers.contains(.allowForSession) && card.offers.contains(.deny))
        #expect(await service.approvals.answer(card.id, with: .allowForSession))
        #expect(await first.value == .allow)
        // The same tool now runs without a card; another tool still asks, and Deny reaches the model.
        #expect(await ask(Self.call) == .allow)
        var other = Self.call
        other.tool = "mcp__claude_ai_Slack__slack_send_message"
        other.server = "claude.ai Slack"
        let second = Task { await ask(other) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card2 = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(await service.approvals.answer(card2.id, with: .deny))
        guard case .deny = await second.value else { Issue.record("not denied"); return }
    }

    /// propose_hook from an in-app session goes through the registry's session proposal with the session's title, and its arguments become the same proposal hooks add makes.
    /// A session's hook follows the session's mode: Act in Agent Tabs adds it at once, Ask Before Acting after the card that shows the script, and Read Only refuses it; a hook Arch refuses is refused before any card.
    @Test func aSessionsHookFollowsTheSessionsMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let registrar = FakeRegistrar()
        service.hookRegistrar = registrar
        let (session, _) = try await start(service, harness, mode: .actInAgentTabs)
        let tools = service.sessionTools(for: session)
        let script = "arch.events.on(\"pageLoaded\", async (event) => { await arch.tabs.rename(event.tab.id, \"Docs\") })"
        let arguments: [String: AgentJSON] = ["name": "Mark docs", "event": "pageLoaded", "sites": ["docs.example"], "permissions": ["tabs.rename"], "script": .string(script)]
        let result = await tools.run(AgentToolCall(name: "propose_hook", arguments: arguments))
        #expect(result.status == .ok, "\(result.text)")
        #expect(service.approvals.pending.isEmpty)
        let (proposal, title) = try #require(registrar.sessionProposals.first)
        #expect(title == session.title && proposal.name == "Mark docs" && proposal.renamesTabs && proposal.event.rawValue == "pageLoaded")
        // A refused part never reaches the registrar, and no card asks about it.
        session.setMode(.askBeforeActing)
        let refused = await tools.run(AgentToolCall(name: "propose_hook", arguments: ["name": "Bad", "event": "pageLoaded", "script": "x", "permissions": ["agent"]]))
        #expect(refused.status == .refused && registrar.sessionProposals.count == 1 && service.approvals.pending.isEmpty, "\(refused.text)")
        let bad = await tools.run(AgentToolCall(name: "propose_hook", arguments: ["name": "Bad", "event": "pageLoaded", "script": "x", "agent_options": "[1]"]))
        #expect(bad.status == .error, "\(bad.text)")
        // Ask Before Acting asks on the card with the script.
        let asking = Task { await tools.run(AgentToolCall(name: "propose_hook", arguments: arguments)) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let card = try #require(service.approvals.pending.first)
        #expect(card.exactText == script)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && registrar.sessionProposals.count == 2)
        session.setMode(.readOnly)
        #expect(await tools.run(AgentToolCall(name: "propose_hook", arguments: arguments)).status == .refused)
        #expect(registrar.sessionProposals.count == 2)
        // A session's hook may read titles and pages and keep nothing, which a program's may not.
        session.setMode(.actInAgentTabs)
        let options = #"{"prompt":"Read it.","model":{"tier":"fast"},"tabAccess":"page","tools":["read_text"],"record":"none"}"#
        let reading: [String: AgentJSON] = ["name": "Read pages", "event": "pageLoaded", "permissions": ["tabs", "agent"], "record": "none",
                                            "agent_options": .string(options), "script": .string(script)]
        let read = await tools.run(AgentToolCall(name: "propose_hook", arguments: reading))
        #expect(read.status == .ok, "\(read.text)")
        let (readingProposal, _) = try #require(registrar.sessionProposals.last)
        #expect(readingProposal.readsTabs && readingProposal.record == .none && readingProposal.agent?.tabAccess == .page)
    }
}
