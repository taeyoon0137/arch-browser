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

        init(mode: AgentAccessLevel) throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let registry = EngineRegistry()
            registry.register(SessionTestEngine())
            session = try BrowserSession(testRegistry: registry, directory: directory)
            space = try #require(session.spaces.first)
            host = BrowserAgentHost(session: session)
            session.agentMonitor = host
            tools = AgentToolHost(host: host, allowsAI: { _ in true })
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
            let chosen = await fixture.run("choose_files", ["tab": .string(handle), "paths": [.string(file.path)]])
            #expect(chosen.status == .ok, "\(mode) \(chosen.text)")
            #expect(received == .some([file]), "\(mode)")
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

    /// Ask Before Acting leaves both to the user: the chooser asks on a card, and the sign-in waits for the user's answer.
    @Test func askBeforeActingLeavesThemToTheUser() async throws {
        let fixture = try Fixture(mode: .askBeforeActing)
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let (handle, tab) = try await fixture.openAgentTab()
        tab.webContents(tab.webContents, runFileChooser: EngineFileChooserRequest(mode: .openFile, pageOrigin: URL(string: "https://upload.example/"))) { _ in }
        #expect(fixture.tools.approvals.pending.contains { $0.kind == .fileChooser })
        #expect(await fixture.run("choose_files", ["tab": .string(handle), "paths": ["/tmp"]]).code == "userChooses")
        #expect(await fixture.run("answer_sign_in", ["tab": .string(handle), "user": "a", "password": "b"]).code == "userAnswers")
    }
}

/// Answers nothing; a challenge needs a sender.
private final class IntegrationChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}
