// Agent tabs on a real browser session where the session's mode acts (docs/agents.md, Rules P7 and P9): a page's file chooser waits for the agent, which answers it with choose_files, and an HTTP sign-in shows its card and takes the agent's answer_sign_in, which ends the card.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@MainActor
@Suite(.serialized) struct AgentModeIntegrationTests {
    @MainActor private struct Fixture {
        let directory: URL
        let session: BrowserSession
        let space: Space
        let host: BrowserAgentHost
        var tools: AgentToolHost
        let agent: AgentSession
        let engine = SessionTestEngine()

        init(mode: AgentAccessLevel) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let registry = EngineRegistry()
            registry.register(engine)
            session = try BrowserSession(testRegistry: registry, directory: directory)
            space = try #require(session.spaces.first)
            host = BrowserAgentHost(session: session)
            session.agentMonitor = host
            tools = AgentToolHost(host: host)
            // The test engine's pages do not finish loading, so a call waits only briefly for them.
            tools.loadWait = 0.1
            tools.settleWait = 0.1
            agent = AgentSession(title: "Upload the receipt", personaID: space.resolvedPersonaID, spaceID: space.id, origin: .app, mode: mode,
                                 model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: [])
            // What `AgentService` connects: the session's mode decides, and its chooser goes to the tool host.
            let agent = agent, tools = tools
            host.agentTabDecides = { _, _, step in AgentPolicy.decide(step, client: .inApp, mode: agent.mode) }
            host.agentTabMayLoad = { _, _, _, _ in true }
            host.agentTabChoosesFiles = { owner, tab, chooser in
                tools.askAboutFileChooser(chooser, in: tab, of: owner, state: agent.toolState, client: AgentToolClient(session: agent, searchesHistory: false))
            }
            host.agentTabDidReport = { owner, tab, report in
                tools.tab(tab, of: owner, didReport: report, state: agent.toolState, client: AgentToolClient(session: agent, searchesHistory: false))
            }
        }

        func run(_ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
            await tools.run(AgentToolCall(name: name, arguments: arguments), in: agent, searchesHistory: false)
        }

        /// Opens an agent tab and returns its handle and the session's tab.
        func openAgentTab() async throws -> (String, Tab) {
            agent.scope.add(URL(string: "https://upload.example/")!)
            // Ask Before Acting asks about the written address first (P13); the test allows it.
            let call = Task { await run("open_tab", ["url": "https://upload.example/form"]) }
            if agent.mode == .askBeforeActing {
                for _ in 0 ..< 500 where tools.approvals.pending.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                if let card = tools.approvals.pending.first { _ = await tools.approvals.answer(card.id, with: .allowOnce) }
            }
            let opened = await call.value
            let handle = try #require(opened.structured?["tab"]?.stringValue, "\(opened.text)")
            let id = try #require(agent.handles.tabs.id(for: handle))
            let tab = try #require(session.allTabs.first { $0.id == id })
            return (handle, tab)
        }
    }

    @Test func theAgentAnswersAPagesFileChooser() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-receipt-\(UUID().uuidString).pdf")
        try Data("%PDF".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for mode in [AgentAccessLevel.actInAgentTabs, .alwaysAllow] {
            let fixture = try Fixture(mode: mode)
            defer { try? FileManager.default.removeItem(at: fixture.directory) }
            let (handle, tab) = try await fixture.openAgentTab()
            var received: [URL]?? = .none
            tab.webContents(tab.webContents, runFileChooser: EngineFileChooserRequest(mode: .openFile, acceptedTypes: [".pdf"], pageOrigin: URL(string: "https://upload.example/"))) { received = .some($0) }
            #expect(fixture.tools.approvals.pending.isEmpty, "\(mode)")
            #expect(received == nil, "\(mode)")
            let chosen = await fixture.tools.runSession(AgentToolCall(name: "choose_files", arguments: ["tab": .string(handle), "paths": [.string(file.path)]]), in: fixture.agent, searchesHistory: false)
            #expect(chosen.result.status == .ok, "\(mode) \(chosen.result.text)")
            #expect(received == .some([file]), "\(mode)")
            // The agent chose, so no line says the user did, and the panel's step is in Arch's language.
            #expect(chosen.result.text.contains("You chose 1 file for the page in \(handle) with choose_files"), "\(chosen.result.text)")
            #expect(!chosen.result.text.contains("The user chose"), "\(chosen.result.text)")
            #expect(chosen.shownStep?.hasPrefix("Chose files for \u{201C}") == true, "\(String(describing: chosen.shownStep))")
        }
    }

    @Test func theAgentAnswersAnHTTPSignInAndItsCardGoes() async throws {
        let fixture = try Fixture(mode: .alwaysAllow)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (handle, tab) = try await fixture.openAgentTab()
        #expect(await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "ada", "password": "secret"]).code == "noSignIn")
        let space = URLProtectionSpace(host: "upload.example", port: 443, protocol: "https", realm: "Staff", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: IntegrationChallengeSender())
        var credentials: [URLCredential?] = []
        tab.webContents(tab.webContents, didReceiveAuthenticationChallenge: challenge) { credentials.append($0) }
        #expect(fixture.session.prompts.hasPrompt(for: tab.id))
        let answered = await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "ada", "password": "secret"])
        #expect(answered.status == .ok, "\(answered.text)")
        #expect(credentials.count == 1 && credentials.first??.user == "ada" && credentials.first??.password == "secret")
        #expect(!fixture.session.prompts.hasPrompt(for: tab.id))
    }

    /// answer_sign_in's credential reaches the engine without persistence, answers the same space's later challenges of the same session without a card, and goes when it fails or the session ends; the profile forgets it once the load stops and again at the session's end.
    @Test func anAgentsSignInLastsForItsSessionOnly() async throws {
        let fixture = try Fixture(mode: .actInAgentTabs)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (handle, tab) = try await fixture.openAgentTab()
        let page = try #require(tab.webContents as? PageDouble)
        let space = URLProtectionSpace(host: "upload.example", port: 443, protocol: "https", realm: "Staff", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        func challenge(failures: Int = 0) -> [URLCredential?] {
            // Each challenge carries a protection space of its own, as the engines make them.
            let copy = URLProtectionSpace(host: "UPLOAD.example", port: 443, protocol: "https", realm: "Staff", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
            var credentials: [URLCredential?] = []
            tab.webContents(page, didReceiveAuthenticationChallenge: URLAuthenticationChallenge(protectionSpace: failures == 0 ? copy : space, proposedCredential: nil, previousFailureCount: failures,
                                                                                               failureResponse: nil, error: nil, sender: IntegrationChallengeSender())) { credentials.append($0) }
            return credentials
        }
        page.startLoading(in: tab)
        #expect(challenge().isEmpty && fixture.session.prompts.hasPrompt(for: tab.id))
        #expect(await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "ada", "password": "secret"]).status == .ok)
        #expect(fixture.session.agentSignIns.hasCredentials(of: fixture.agent.id))
        #expect(fixture.engine.httpSignInRemovals == 0)
        page.stopLoading(in: tab)
        #expect(fixture.engine.httpSignInRemovals == 1)

        // The next load's challenge of the same space gets the answer again, without a card, and with no persistence for the engine to keep.
        page.startLoading(in: tab)
        let again = challenge()
        #expect(again.count == 1 && again.first??.user == "ada" && again.first??.persistence == URLCredential.Persistence.none)
        #expect(!fixture.session.prompts.hasPrompt(for: tab.id))
        page.stopLoading(in: tab)
        #expect(fixture.engine.httpSignInRemovals == 2)

        // A challenge that says the answer failed asks again.
        #expect(challenge(failures: 1).isEmpty && fixture.session.prompts.hasPrompt(for: tab.id))
        #expect(!fixture.session.agentSignIns.hasCredentials(of: fixture.agent.id))
        #expect(await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "ada", "password": "fixed"]).status == .ok)

        // Another agent gets none of it.
        #expect(fixture.session.agentSignIns.credential(for: space, owner: UUID()) == nil)

        // The session's end forgets the answer, and the profile that got it forgets its sign-ins.
        fixture.host.endSignIns(of: fixture.agent.id)
        #expect(!fixture.session.agentSignIns.hasCredentials(of: fixture.agent.id))
        #expect(fixture.engine.httpSignInRemovals == 3)
        page.stopLoading(in: tab)
        #expect(fixture.engine.httpSignInRemovals == 3)
        #expect(challenge().isEmpty && fixture.session.prompts.hasPrompt(for: tab.id))
    }

    /// navigate and open_tab answer as soon as an HTTP sign-in holds the load, with the address that waits, rather than after the whole load wait with the previous address.
    @Test func aWaitingSignInEndsTheLoadWait() async throws {
        var fixture = try Fixture(mode: .alwaysAllow)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (handle, tab) = try await fixture.openAgentTab()
        let page = try #require(tab.webContents as? PageDouble)
        fixture.tools.loadWait = 30
        let space = URLProtectionSpace(host: "upload.example", port: 443, protocol: "https", realm: "Staff", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: IntegrationChallengeSender())
        let started = Date()
        let tools = fixture.tools, agent = fixture.agent
        // open_tab's written load stays, since the test engine's pages commit no document; navigate starts its own.
        let openLoad = agent.toolState.writtenLoads[tab.id]?.id
        let navigated = Task { await tools.run(AgentToolCall(name: "navigate", arguments: ["tab": .string(handle), "url": "https://upload.example/private"]), in: agent, searchesHistory: false) }
        for _ in 0 ..< 500 where agent.toolState.writtenLoads[tab.id]?.id == openLoad { try await Task.sleep(for: .milliseconds(10)) }
        // The engine still shows the previous address, as Chromium does until the sign-in is answered.
        page.startLoading(in: tab)
        tab.webContents(page, didReceiveAuthenticationChallenge: challenge) { _ in }
        let result = await navigated.value
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(result.status == .ok)
        #expect(result.text.contains("A sign-in waits in \(handle) before https://upload.example/private loads"), "\(result.text)")
        #expect(result.text.contains("answer_sign_in"), "\(result.text)")
        #expect(result.structured?["signInWaits"] == true && result.structured?["pendingUrl"] == "https://upload.example/private")
        #expect(await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "ada", "password": "secret"]).status == .ok)
        page.stopLoading(in: tab)

        // open_tab answers the same way for its new tab.
        let opening = Task { await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://upload.example/other"]), in: agent, searchesHistory: false) }
        var opened: Tab?
        for _ in 0 ..< 500 {
            opened = fixture.session.allTabs.first { $0.agentOwnerID == agent.id && $0.id != tab.id }
            if opened != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let newTab = try #require(opened)
        let newPage = try #require(newTab.webContents as? PageDouble)
        newPage.startLoading(in: newTab)
        // Another realm, so that the answer kept for the first one does not answer it.
        let other = URLProtectionSpace(host: "upload.example", port: 443, protocol: "https", realm: "Other", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        newTab.webContents(newPage, didReceiveAuthenticationChallenge: URLAuthenticationChallenge(protectionSpace: other, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil,
                                                                                                   error: nil, sender: IntegrationChallengeSender())) { _ in }
        let openResult = await opening.value
        #expect(openResult.text.contains("Opened") && openResult.text.contains("before https://upload.example/other loads"), "\(openResult.text)")
        #expect(Date().timeIntervalSince(started) < 20)
    }

    /// Ask Before Acting leaves the chooser to the agent, whose choose_files asks once on a card that Allow Once answers with the agent's files, and lets the agent answer a sign-in, which asks once too.
    @Test func askBeforeActingAsksOnceAboutTheFilesAndLetsTheAgentAnswerTheSignIn() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-receipt-\(UUID().uuidString).pdf")
        try Data("%PDF".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let fixture = try Fixture(mode: .askBeforeActing)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (handle, tab) = try await fixture.openAgentTab()
        var received: [URL]?? = .none
        tab.webContents(tab.webContents, runFileChooser: EngineFileChooserRequest(mode: .openFile, pageOrigin: URL(string: "https://upload.example/"))) { received = .some($0) }
        #expect(fixture.tools.approvals.pending.isEmpty && received == nil)
        let call = Task { await fixture.run("choose_files", ["tab": .string(handle), "paths": [.string(file.path)]]) }
        for _ in 0 ..< 500 where !fixture.tools.approvals.pending.contains(where: { $0.kind == .fileChooser }) { try await Task.sleep(for: .milliseconds(10)) }
        let card = try #require(fixture.tools.approvals.pending.first { $0.kind == .fileChooser })
        _ = await fixture.tools.approvals.answer(card.id, with: .allowOnce)
        #expect(await call.value.structured?["received"] == 1)
        #expect(received == .some([file]))
        // The agent may answer a sign-in in this mode too, once one waits (AgentDialogIntegrationTests).
        #expect(await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "a", "password": "b"]).code == "noSignIn")
    }
}

/// Answers nothing; a challenge needs a sender.
private final class IntegrationChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}
