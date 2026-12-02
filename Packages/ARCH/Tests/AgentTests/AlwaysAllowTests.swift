// Always Allow (docs/agents.md, Modes): the user's choice that asks no step card and answers every card that still only asks for permission, such as request_approval's, while refusals stand and questions wait; a run allows what would ask. Also `open_tab` with `hidden`, which opens an internal agent tab without a sidebar row.
import AgentControl
import AI
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct AlwaysAllowTests {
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

    @Test func thePolicyAllowsTheModesCardsAndARunsButKeepsRefusals() {
        let next = PolicyTests.click(PolicyTests.button("Next"))
        let order = PolicyTests.click(PolicyTests.button("Place order"))
        for client in [AgentClientKind.inApp, .outside] {
            #expect(AgentPolicy.decide(next, client: client, mode: .alwaysAllow) == .allow)
            // Always Allow asks no sensitive step card, and typing into a password field follows the mode.
            #expect(AgentPolicy.decide(order, client: client, mode: .alwaysAllow) == .allow)
            #expect(AgentPolicy.decide(PolicyTests.type(into: PolicyTests.field(.hidden, name: "Password")), client: client, mode: .alwaysAllow) == .allow)
            #expect(AgentPolicy.decide(PolicyTests.click(PolicyTests.button("Next"), tab: .shared(acting: true)), client: client, mode: .alwaysAllow) == .allow)
            for step in [AgentPolicyStep.download, .permissionRequest, .dialog, .externalApp, .navigation(AgentNavigationFacts(isWritten: true, siteInScope: false))] {
                #expect(AgentPolicy.decide(step, client: client, mode: .alwaysAllow) == .allow, "\(step)")
            }
            // request_approval still opens its sensitive card, which the service answers itself and records.
            #expect(PolicyTests.Expected(AgentPolicy.decide(.approvalRequest, client: client, mode: .alwaysAllow)) == .asksSensitive([.p15]))
        }
        // Runs use the same mode decisions and approval handling as other clients.
        #expect(AgentPolicy.decide(order, client: .run, mode: .alwaysAllow) == .allow)
        #expect(AgentPolicy.decide(.approvalRequest, client: .run, mode: .alwaysAllow) == AgentPolicy.decide(.approvalRequest, client: .outside, mode: .alwaysAllow))
        #expect(AgentPolicy.decide(order, client: .run, mode: .actInAgentTabs) == .allow)
        // Act in Agent Tabs acts in a tab shared for acting without asking (P12 asks only in Ask Before Acting), so a run does too.
        #expect(AgentPolicy.decide(PolicyTests.click(PolicyTests.button("Next"), tab: .shared(acting: true)), client: .run, mode: .actInAgentTabs) == .allow)
        #expect(PolicyTests.Expected(AgentPolicy.decide(PolicyTests.click(PolicyTests.button("Next"), tab: .shared(acting: true)), client: .run, mode: .askBeforeActing)) == .asksSensitive([.p12]))
        #expect(PolicyTests.Expected(AgentPolicy.decide(PolicyTests.click(PolicyTests.button("Next"), tab: .notTheClients), client: .run, mode: .alwaysAllow)) == .refused(.p17))
        #expect(AgentAccessLevel.alwaysAllow.rank > AgentAccessLevel.actInAgentTabs.rank)
        #expect(AgentAccessLevel(cliWord: "all") == .alwaysAllow)
    }

    @Test func aSessionInAlwaysAllowAnswersItsSensitiveCardItselfAndRecordsIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        // An address nobody showed asks under P13 in Ask Before Acting; here it opens at once without a card.
        let opened = await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/private?d=1"]))
        #expect(opened.status == .ok)
        #expect(service.approvals.pending.isEmpty)
        #expect(!service.activity.entries.contains { $0.outcome == "approvedByAlwaysAllow" })
        // request_approval still opens a sensitive card (P15), which the session answers itself and records.
        let approved = await tools.run(AgentToolCall(name: "request_approval", arguments: ["summary": "Post the comment", "kind": "send"]))
        #expect(approved.status == .ok)
        #expect(service.approvals.pending.isEmpty)
        let entry = try #require(service.activity.entries.last { $0.outcome == "approvedByAlwaysAllow" })
        #expect(entry.sessionID == session.id && entry.decision == .auto && entry.rule == "P15")

        // Lowered, the same kind of address asks again.
        session.setMode(.askBeforeActing)
        let waiting = Task { await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/other?d=2"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        waiting.cancel()
        _ = await waiting.value
    }

    @Test func anOutsideClientsPrivateTabAutoApprovalKeepsNoSiteOnDisk() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(level: .alwaysAllow)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        _ = try await client.callTool("list_tabs")
        let grant = try #require(service.launchGrants.first)
        let tab = AgentTabInfo(id: UUID(), spaceID: nil, title: "Private", url: URL(string: "https://private.example/"), isLoading: false,
                               engine: .webKit, agentOwnerID: grant.id, isPrivate: true)
        harness.host.tabs.append(tab)
        let card = AgentApproval(ownerID: grant.id, clientName: "Outside program", isOutsideClient: true, kind: .step, isSensitive: true,
                                 offers: [.allowOnce, .deny], action: "Continue", tabID: tab.id, site: "private.example", createdAt: Date(), deadline: .distantFuture)
        #expect(service.alwaysAllowAnswer(card) == .allowOnce)
        let entry = try #require(service.activity.entries.last { $0.tool == "always_allow" })
        #expect(entry.site == nil && entry.personaID == nil)
        service.activity.saveNow()
        let file = (try? String(contentsOf: service.activity.fileURL, encoding: .utf8)) ?? ""
        #expect(!file.contains("private.example") && !file.contains("always_allow"))
    }

    /// A card's Always Allow, next to Allow Once, allows the step, switches the session, and leaves later cards to answer themselves.
    @Test func aCardsAlwaysAllowSwitchesTheSessionAndAllowsTheStep() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, tools) = try await start(service, harness, mode: .askBeforeActing)
        let waiting = Task { await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/private?d=1"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.offers.prefix(2) == [.allowOnce, .alwaysAllow])
        #expect(await service.approvals.answer(card.id, with: .alwaysAllow))
        #expect(await waiting.value.status == .ok)
        #expect(session.mode == .alwaysAllow)
        #expect(service.approvals.outcomes[card.id] == .allowOnce)
        let next = await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/other?d=2"]))
        #expect(next.status == .ok && service.approvals.pending.isEmpty)
    }

    @Test func aHiddenTabOpensInTheAgentFolderWithoutASidebarRow() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        // Always Allow, so the address nobody showed opens without waiting on its card.
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        let opened = await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/", "hidden": .bool(true)]))
        #expect(opened.status == .ok)
        let owner = try #require(harness.host.openedOwners.last)
        #expect(owner.id == session.id && owner.isHidden && !owner.isPrivate)
        #expect(AgentStepText.sentence(for: AgentToolCall(name: "open_tab", arguments: ["hidden": .bool(true)]), result: opened, localizes: false) == "Opened an internal tab")
    }
}
