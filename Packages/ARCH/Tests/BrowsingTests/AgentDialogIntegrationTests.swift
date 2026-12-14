// A page's questions on a real browser session, answered by the agent as the session's mode allows (docs/agents.md, Rule P9): answer_dialog answers a confirm without a card where the mode acts, and in Ask Before Acting after one card in the panel, whose Deny answers Cancel; answer_sign_in answers an HTTP sign-in in Ask Before Acting after a card that names the user; Read Only refuses both.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@MainActor
@Suite(.serialized) struct AgentDialogIntegrationTests {
    @MainActor private struct Fixture {
        let directory: URL
        let session: BrowserSession
        let host: BrowserAgentHost
        var tools: AgentToolHost
        let agent: AgentSession

        init(mode: AgentAccessLevel) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let registry = EngineRegistry()
            registry.register(SessionTestEngine())
            session = try BrowserSession(testRegistry: registry, directory: directory)
            let space = try #require(session.spaces.first)
            host = BrowserAgentHost(session: session)
            session.agentMonitor = host
            tools = AgentToolHost(host: host)
            tools.loadWait = 0.1
            tools.settleWait = 0.1
            agent = AgentSession(title: "Confirm the order", personaID: space.resolvedPersonaID, spaceID: space.id, origin: .app, mode: mode,
                                 model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: [])
            // What `AgentService` connects: the session's mode decides the page's questions, and its tabs report to the tool host.
            let agent = agent, tools = tools
            host.agentTabDecides = { _, _, step in AgentPolicy.decide(step, client: .inApp, mode: agent.mode) }
            host.agentTabMayLoad = { _, _, _, _ in true }
            host.agentTabDidReport = { owner, tab, report in
                tools.tab(tab, of: owner, didReport: report, state: agent.toolState, client: AgentToolClient(session: agent, searchesHistory: false))
            }
        }

        func run(_ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
            await tools.run(AgentToolCall(name: name, arguments: arguments), in: agent, searchesHistory: false)
        }

        /// Opens an agent tab, allowing Ask Before Acting's card about the written address (P13).
        func openAgentTab() async throws -> (String, Tab) {
            agent.scope.add(URL(string: "https://shop.example/")!)
            let call = Task { await run("open_tab", ["url": "https://shop.example/cart"]) }
            if agent.mode == .askBeforeActing {
                for _ in 0 ..< 500 where tools.approvals.pending.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                if let card = tools.approvals.pending.first { _ = await tools.approvals.answer(card.id, with: .allowOnce) }
            }
            let opened = await call.value
            let handle = try #require(opened.structured?["tab"]?.stringValue, "\(opened.text)")
            let id = try #require(agent.handles.tabs.id(for: handle))
            return (handle, try #require(session.allTabs.first { $0.id == id }))
        }

        /// The card the call waits on, once it opens.
        func card() async throws -> AgentApproval {
            for _ in 0 ..< 500 where tools.approvals.pending.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            return try #require(tools.approvals.pending.first)
        }
    }

    @Test func theAgentAnswersAConfirmWithoutACardWhereTheModeActs() async throws {
        for mode in [AgentAccessLevel.actInAgentTabs, .alwaysAllow] {
            let fixture = try Fixture(mode: mode)
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let (handle, tab) = try await fixture.openAgentTab()
            #expect(await fixture.run("answer_dialog", ["tab": .string(handle), "accept": true]).code == "noDialog")
            var confirmed: Bool?
            tab.webContents(tab.webContents, runJavaScriptConfirm: "Delete the cart?", frameOrigin: URL(string: "https://shop.example"), completion: { confirmed = $0 })
            #expect(!fixture.session.prompts.hasPrompt(for: tab.id), "\(mode)")
            let result = await fixture.run("answer_dialog", ["tab": .string(handle), "accept": false])
            #expect(result.status == .ok && confirmed == false, "\(mode) \(result.text)")
            #expect(fixture.tools.approvals.pending.isEmpty)
            // The model hears what the page asked and what Arch answered.
            #expect(result.text.contains("answer the confirm dialog with Cancel"), "\(result.text)")
            #expect(result.text.contains("Delete the cart?"), "\(result.text)")
        }
    }

    @Test func askBeforeActingAsksOnceThenArchAnswersAndDenyCancels() async throws {
        let fixture = try Fixture(mode: .askBeforeActing)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (handle, tab) = try await fixture.openAgentTab()
        var answers: [Bool] = []
        tab.webContents(tab.webContents, runJavaScriptConfirm: "Place the order?", frameOrigin: URL(string: "https://shop.example"), completion: { answers.append($0) })
        // The user sees the page's card meanwhile; the agent's answer asks once in the panel.
        #expect(fixture.session.prompts.hasPrompt(for: tab.id))
        let call = Task { await fixture.run("answer_dialog", ["tab": .string(handle), "accept": true]) }
        let card = try await fixture.card()
        #expect(card.rules == [.p9] && card.action.contains("answer the confirm dialog with OK") && card.exactText == "Place the order?")
        _ = await fixture.tools.approvals.answer(card.id, with: .allowOnce)
        #expect(await call.value.status == .ok)
        #expect(answers == [true] && !fixture.session.prompts.hasPrompt(for: tab.id))

        tab.webContents(tab.webContents, runJavaScriptConfirm: "Place it again?", frameOrigin: URL(string: "https://shop.example"), completion: { answers.append($0) })
        let denied = Task { await fixture.run("answer_dialog", ["tab": .string(handle), "accept": true]) }
        _ = await fixture.tools.approvals.answer(try await fixture.card().id, with: .deny)
        #expect(await denied.value.status == .denied)
        #expect(answers == [true, false])

        // An HTTP sign-in asks once about the user name, never showing the password, and Allow answers it.
        let space = URLProtectionSpace(host: "shop.example", port: 443, protocol: "https", realm: "Staff", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: DialogChallengeSender())
        var credentials: [URLCredential?] = []
        tab.webContents(tab.webContents, didReceiveAuthenticationChallenge: challenge) { credentials.append($0) }
        let signIn = Task { await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "ada", "password": "secret"]) }
        let signInCard = try await fixture.card()
        #expect(signInCard.action.contains("Sign in as \u{201C}ada\u{201D}") && !signInCard.action.contains("secret") && signInCard.exactText == "ada")
        _ = await fixture.tools.approvals.answer(signInCard.id, with: .allowOnce)
        #expect(await signIn.value.status == .ok)
        #expect(credentials.count == 1 && credentials.first??.user == "ada")
    }

    /// The panel's card goes at once when the page's question ends another way: the user answers the page's card, or the page closes its dialogs.
    @Test func askBeforeActingsCardGoesWhenTheQuestionEndsAnotherWay() async throws {
        let fixture = try Fixture(mode: .askBeforeActing)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (handle, tab) = try await fixture.openAgentTab()
        var answers: [Bool] = []
        tab.webContents(tab.webContents, runJavaScriptConfirm: "Place the order?", frameOrigin: URL(string: "https://shop.example"), completion: { answers.append($0) })
        let call = Task { await fixture.run("answer_dialog", ["tab": .string(handle), "accept": false]) }
        let card = try await fixture.card()
        // The card's sentence is the localizable one (the catalog's `ko` entry), not the host's English sentence for logs.
        #expect(card.displayAction == "In \(handle), answer the confirm dialog with Cancel")
        let prompt = try #require(fixture.session.prompts.current(for: tab.id))
        fixture.session.prompts.answer(prompt.id, with: PromptAnswer(buttonID: "ok"))
        #expect(answers == [true])
        #expect(!fixture.tools.approvals.isPending(card.id))
        let ended = await call.value
        #expect(ended.code == "noDialog", "\(ended.text)")

        tab.webContents(tab.webContents, runJavaScriptConfirm: "Place it again?", frameOrigin: URL(string: "https://shop.example"), completion: { answers.append($0) })
        let again = Task { await fixture.run("answer_dialog", ["tab": .string(handle), "accept": true]) }
        let second = try await fixture.card()
        tab.webContentsDidCancelDialogs(tab.webContents)
        #expect(answers == [true, false] && !fixture.tools.approvals.isPending(second.id))
        #expect(await again.value.code == "noDialog")
    }

    /// Raising Ask Before Acting to a mode that acts while a question waits starts its wait for the default answer, and the agent's waiting answer applies.
    @Test func raisingTheModeStartsTheDefaultAnswersWaitAndLetsTheAgentsAnswerApply() async throws {
        let fixture = try Fixture(mode: .askBeforeActing)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (_, tab) = try await fixture.openAgentTab()
        tab.agentDialogWait = 0.2
        func raise(to level: AgentAccessLevel) {
            // What `AgentService.cardsFollowMode(of:)` does at a mode change.
            fixture.agent.setMode(level)
            fixture.tools.approvals.redecide(owner: fixture.agent.id, under: level) { card in card.modeDecides?(level) == .runs ? card.narrowestAllowance : nil }
            fixture.host.agentModeDidChange(ownerID: fixture.agent.id)
        }
        var answers: [Bool] = []
        tab.webContents(tab.webContents, runJavaScriptConfirm: "Empty the cart?", frameOrigin: URL(string: "https://shop.example"), completion: { answers.append($0) })
        raise(to: .actInAgentTabs)
        #expect(answers.isEmpty && fixture.host.waitingDialog(in: tab.id)?.defaultAfter == 0.2)
        for _ in 0 ..< 100 where answers.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        // Arch's default answer, and the user's card goes with it.
        #expect(answers == [true] && !fixture.session.prompts.hasPrompt(for: tab.id))

        let fresh = try Fixture(mode: .askBeforeActing)
        defer { try? FileManager.default.removeItem(at: fresh.directory) }
        let (otherHandle, other) = try await fresh.openAgentTab()
        var otherAnswers: [Bool] = []
        other.webContents(other.webContents, runJavaScriptConfirm: "Empty the cart?", frameOrigin: URL(string: "https://shop.example"), completion: { otherAnswers.append($0) })
        let call = Task { await fresh.run("answer_dialog", ["tab": .string(otherHandle), "accept": false]) }
        _ = try await fresh.card()
        fresh.agent.setMode(.alwaysAllow)
        fresh.tools.approvals.redecide(owner: fresh.agent.id, under: .alwaysAllow) { $0.narrowestAllowance }
        fresh.host.agentModeDidChange(ownerID: fresh.agent.id)
        #expect(await call.value.status == .ok)
        #expect(otherAnswers == [false])
    }

    @Test func readOnlyRefusesTheAgentsAnswers() async throws {
        let fixture = try Fixture(mode: .readOnly)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (handle, _) = try await fixture.openAgentTab()
        #expect(await fixture.run("answer_dialog", ["tab": .string(handle), "accept": true]).code == AgentPolicy.readOnlyCode)
        #expect(await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "a", "password": "b"]).code == AgentPolicy.readOnlyCode)
    }
}

/// Answers nothing; a challenge needs a sender.
private final class DialogChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}
