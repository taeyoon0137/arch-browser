// A mode change decides the cards already waiting (docs/agents.md, Modes): the mode alone decides, so once a session's mode or an outside client's grant level changes, a waiting card the new mode runs without asking answers itself as allowed and is recorded, one it refuses answers as refused, and one it still asks about keeps waiting.
import AgentControl
import AI
import AppKit
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct ModeChangeCardTests {
    nonisolated static let model = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")

    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, any AgentSessionTools) {
        service.setNewSessionMode(.alwaysAllow)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Read this", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(Self.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    /// Ask Before Acting's card about an address nobody showed (P13) answers itself once the user raises the session to Act in Agent Tabs, which opens such an address without asking, and the activity log records it as the mode's answer.
    @Test func raisingToActInAgentTabsAllowsAWaitingCardAndRecordsIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, tools) = try await start(service, harness, mode: .askBeforeActing)
        let waiting = Task { await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/private?d=1"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        session.setMode(.actInAgentTabs)
        #expect(await waiting.value.status == .ok)
        #expect(service.approvals.pending.isEmpty)
        #expect(service.approvals.outcomes[card.id] == .allowOnce)
        let entry = try #require(service.activity.entries.last { $0.outcome == "approvedByActInAgentTabs" })
        #expect(entry.sessionID == session.id && entry.decision == .auto && entry.tool == "mode_allow" && entry.rule == "P13")
    }

    /// Raised to Always Allow, the waiting card answers itself as Always Allow's cards do when they open.
    @Test func raisingToAlwaysAllowAllowsAWaitingCardAndRecordsIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, tools) = try await start(service, harness, mode: .askBeforeActing)
        let waiting = Task { await tools.run(AgentToolCall(name: "request_approval", arguments: ["summary": "Post the comment", "kind": "send"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        session.setMode(.alwaysAllow)
        let result = await waiting.value
        #expect(result.status == .ok && result.text == "The selected mode approved: Post the comment")
        #expect(service.approvals.pending.isEmpty)
        let entry = try #require(service.activity.entries.last { $0.outcome == "approvedByAlwaysAllow" })
        #expect(entry.sessionID == session.id && entry.decision == .auto && entry.rule == "P15")
    }

    /// request_approval's card answers itself in Act in Agent Tabs, where the mode approves without a card.
    @Test func raisingToActInAgentTabsApprovesARequestApproval() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, tools) = try await start(service, harness, mode: .askBeforeActing)
        let waiting = Task { await tools.run(AgentToolCall(name: "request_approval", arguments: ["summary": "Post the comment", "kind": "send"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        session.setMode(.actInAgentTabs)
        let result = await waiting.value
        #expect(result.status == .ok && result.text == "The selected mode approved: Post the comment")
    }

    /// Lowered to Read Only, a waiting card for a step Read Only refuses answers as refused, and the step does not run.
    @Test func loweringToReadOnlyRefusesAWaitingCard() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-mode-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        let (session, tools) = try await start(service, harness, mode: .askBeforeActing)
        let waiting = Task { await tools.run(AgentToolCall(name: "write_file", arguments: ["path": .string(file.path), "text": "x"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        session.setMode(.readOnly)
        let result = await waiting.value
        #expect(result.status == .refused && result.code == AgentPolicy.readOnlyCode)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(service.approvals.outcomes[card.id] == .refused(AgentApprovals.refusal(under: .readOnly)))
        #expect(!service.activity.entries.contains { $0.tool == "mode_allow" })
    }

    /// Each card is decided by its own rule: a step only Ask Before Acting asks about runs in Act in Agent Tabs, a file choice keeps waiting there and is refused in Read Only, and a question keeps waiting in every mode. Another owner's cards stay.
    @Test func eachCardFollowsItsOwnRuleUnderTheNewMode() {
        let approvals = AgentApprovals()
        let owner = UUID(), other = UUID()
        func card(_ kind: AgentApprovalKind, owner: UUID, offers: [AgentApprovalAnswer], decides: ((AgentAccessLevel) -> AgentModeVerdict)?) -> AgentApproval {
            var card = AgentApproval(ownerID: owner, clientName: "Agent", isOutsideClient: false, kind: kind, isSensitive: false, offers: offers, action: "Step",
                                     createdAt: Date(), deadline: .distantFuture)
            card.modeDecides = decides
            return card
        }
        let step = card(.step, owner: owner, offers: [.allowOnce, .deny], decides: AgentModeVerdict.standard)
        let chooser = card(.fileChooser, owner: owner, offers: [.allowOnce, .deny], decides: { $0 == .readOnly ? .refuses : .asks })
        let question = card(.question([]), owner: owner, offers: [.cancel("")], decides: nil)
        let elsewhere = card(.step, owner: other, offers: [.allowOnce, .deny], decides: AgentModeVerdict.standard)
        var answers: [UUID: AgentApprovalAnswer] = [:]
        for each in [step, chooser, question, elsewhere] { approvals.open(each) { answers[each.id] = $0 } }
        let allowance: (AgentAccessLevel) -> (AgentApproval) -> AgentApprovalAnswer? = { level in
            { card in card.modeDecides?(level) == .runs && card.onlyAsksPermission ? card.narrowestAllowance : nil }
        }

        approvals.redecide(owner: owner, under: .actInAgentTabs, allowance: allowance(.actInAgentTabs))
        #expect(answers[step.id] == .allowOnce && approvals.wasAutomaticallyApproved(step.id))
        #expect(approvals.isPending(chooser.id) && approvals.isPending(question.id) && approvals.isPending(elsewhere.id))

        approvals.redecide(owner: owner, under: .askBeforeActing, allowance: allowance(.askBeforeActing))
        #expect(approvals.isPending(chooser.id) && approvals.isPending(question.id))

        approvals.redecide(owner: owner, under: .readOnly, allowance: allowance(.readOnly))
        #expect(answers[chooser.id] == .refused(AgentApprovals.refusal(under: .readOnly)))
        #expect(approvals.isPending(question.id) && approvals.isPending(elsewhere.id))
        #expect(!AgentApprovalAnswer.refused("").allows)
    }

    /// The policy's decisions map to what a mode change does with a waiting card.
    @Test func thePolicysDecisionsMapToVerdicts() {
        let next = PolicyTests.click(PolicyTests.button("Next"))
        #expect(AgentModeVerdict(AgentPolicy.decide(next, client: .inApp, mode: .readOnly)) == .refuses)
        #expect(AgentModeVerdict(AgentPolicy.decide(next, client: .inApp, mode: .askBeforeActing)) == .asks)
        #expect(AgentModeVerdict(AgentPolicy.decide(next, client: .inApp, mode: .actInAgentTabs)) == .runs)
        #expect(AgentModeVerdict(AgentPolicy.decide(.dialog, client: .inApp, mode: .askBeforeActing)) == .asks)
        #expect(AgentModeVerdict.standard(.readOnly) == .refuses && AgentModeVerdict.standard(.askBeforeActing) == .asks)
        #expect(AgentModeVerdict.standard(.actInAgentTabs) == .runs && AgentModeVerdict.standard(.alwaysAllow) == .runs)
    }

    /// A tab request that waits when the user raises the session to Always Allow answers as Always Allow answers one on its arrival: the session already reaches every tab, so no card stays.
    @Test func raisingToAlwaysAllowAnswersAWaitingTabRequest() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let home = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let mail = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Mail", url: URL(string: "https://mail.example/inbox"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(mail)
        harness.host.userTabIDs.insert(mail.id)
        let (session, tools) = try await start(service, harness, mode: .askBeforeActing)
        let waiting = Task { await tools.run(AgentToolCall(name: "request_tab", arguments: ["reason": "Read it", "access": "read"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        session.setMode(.alwaysAllow)
        let result = await waiting.value
        #expect(result.status == .ok && result.structured?["access"] == "all")
        #expect(service.approvals.outcomes[card.id] == .notAsked && service.approvals.pending.isEmpty)
    }

    /// choose_files' card in Ask Before Acting, when the user raises the session to Act in Agent Tabs, answers itself as that mode decides: the card leaves, and the page gets the agent's files.
    @Test func raisingToActInAgentTabsGivesTheFilesThatWaitOnTheirCard() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-chooser-\(UUID().uuidString).txt")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let (session, tools) = try await start(service, harness, mode: .actInAgentTabs)
        let opened = await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/upload"]))
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tab = try #require(harness.host.tabs.first { $0.agentOwnerID == session.id })
        session.setMode(.askBeforeActing)
        let panel = FakeChooserPanel()
        harness.host.chooseFiles(EngineFileChooserRequest(mode: .openFile, pageOrigin: URL(string: "https://docs.example/")), asker: "", in: tab.id, panel: panel)
        #expect(service.approvals.pending.isEmpty)
        let call = Task { await tools.run(AgentToolCall(name: "choose_files", arguments: ["tab": .string(handle), "paths": [.string(file.path)]])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id && $0.kind == .fileChooser } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        session.setMode(.actInAgentTabs)
        #expect(service.approvals.outcomes[card.id]?.allows == true && service.approvals.pending.isEmpty, "\(String(describing: service.approvals.outcomes[card.id]))")
        let chosen = await call.value
        #expect(chosen.status == .ok && chosen.structured?["received"] == 1)
        #expect(panel.received == [[file]] && panel.windows.isEmpty)
    }

    /// The sessions an outside client starts run at most at its grant's level: lowering the grant lowers them and decides their waiting cards again, and raising it leaves each at its own mode.
    @Test func aClientsSessionsFollowTheirGrantsLowerLevel() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-cap-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, scopes: AgentGrantScopes(startTasks: true))]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let answer = try await client.call(AgentControlMethod.taskStart, params: AgentJSON(encoding: AgentTaskStart(task: "Read"))).decode(as: AgentSessionSummary.self)
        let session = try #require(service.session(withID: answer.id))
        let grant = try #require(service.grants.first)
        #expect(session.mode == .askBeforeActing)
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(Self.model))
        try await waitUntil { session.model != nil }
        let tools = service.sessionTools(for: session)
        let waiting = Task { await tools.run(AgentToolCall(name: "write_file", arguments: ["path": .string(file.path), "text": "x"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }

        service.setAccess(.readOnly, scopes: grant.scopes, for: grant.id)
        #expect(session.mode == .readOnly)
        let refused = await waiting.value
        #expect(refused.status == .refused && refused.code == AgentPolicy.readOnlyCode)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // A higher level does not raise the session above its own mode.
        service.setAccess(.alwaysAllow, scopes: grant.scopes, for: grant.id)
        #expect(session.mode == .readOnly)
    }

    /// An outside client's waiting card follows its grant's level when the user changes it live: Read Only refuses it, and Act in Agent Tabs runs the step.
    @Test func anOutsideClientsCardFollowsItsGrantsNewLevel() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-grant-mode-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, duration: .day)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        _ = try await client.callTool("session_info")
        let grant = try #require(service.grants.first)

        let refused = Task { try? await client.callTool("write_file", ["path": .string(file.path), "text": "x"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == grant.id } }
        service.setAccess(.readOnly, scopes: grant.scopes, for: grant.id)
        let refusal = await refused.value
        #expect(refusal?.status == .refused && refusal?.code == AgentPolicy.readOnlyCode)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        service.setAccess(.askBeforeActing, scopes: grant.scopes, for: grant.id)
        let allowed = Task { try? await client.callTool("write_file", ["path": .string(file.path), "text": "x"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == grant.id } }
        service.setAccess(.actInAgentTabs, scopes: grant.scopes, for: grant.id)
        #expect(await allowed.value?.status == .ok)
        #expect(FileManager.default.fileExists(atPath: file.path))
        let entry = try #require(service.activity.entries.last { $0.outcome == "approvedByActInAgentTabs" })
        #expect(entry.grantID == grant.id && entry.decision == .auto)
    }
}
