// An outside client's tab handles (docs/agents.md, Tools): every tool resolves the handles that list_tabs gives the same client, across its connections, as each `arch-cli` command makes one, and after a relaunch.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct TabHandleTests {
    /// The handles a list_tabs result names, in order.
    private static func handles(_ result: AgentToolResult) -> [String] {
        guard case .array(let rows)? = result.structured?["tabs"] else { return [] }
        return rows.compactMap { $0["handle"]?.stringValue }
    }

    /// The handle hand_to_user answers with: a card that waits for the user, not tabNotFound.
    private func handOff(_ client: TestClient, _ handle: String) async throws -> AgentToolResult {
        try await client.callTool("hand_to_user", ["tab": .string(handle), "reason": "sign_in", "message": "Sign in, please."])
    }

    /// The client behind `arch-cli` run by Claude Code through zsh, with `timeout` between them or not, as an agent bounds some commands and not others.
    private static func claudeIdentity(throughTimeout: Bool) throws -> AgentClientIdentity {
        func record(_ id: pid_t, parent: pid_t) -> AgentProcessRecord { AgentProcessRecord(processID: id, parentID: parent, start: AgentProcessStart(seconds: Int(id) * 100, microseconds: 7)) }
        var inspector = TableInspector(records: [10: record(10, parent: throughTimeout ? 9 : 11), 11: record(11, parent: 13), 13: record(13, parent: 1)],
                                       codes: [10: AgentProcessCode(path: "/Applications/Arch.app/Contents/Helpers/arch-cli", codeHash: Data([0xA1]), signingIdentifier: "arch-cli", verifiedTeam: nil),
                                               11: AgentProcessCode(path: "/bin/zsh", codeHash: Data([1]), signingIdentifier: "com.apple.zsh", verifiedTeam: nil),
                                               13: AgentProcessCode(path: "/Users/someone/.local/share/claude/versions/2.1.323", codeHash: Data([0xEE]), signingIdentifier: "com.anthropic.claude-code", verifiedTeam: "Q6L2SF6YDW")])
        if throughTimeout {
            inspector.records[9] = record(9, parent: 11)
            inspector.codes[9] = AgentProcessCode(path: "/usr/bin/timeout", codeHash: Data([9]), signingIdentifier: "com.apple.timeout", verifiedTeam: nil)
        }
        let identifier = AgentClientIdentifier(inspector: inspector, archProcessID: 500, toolHash: Data([0xA1]), passedOverPaths: ["/bin/zsh", "/usr/bin/env"])
        return try identifier.identify(peer: 10)
    }

    /// December 6: the agent ran `timeout … arch-cli open` and `timeout … arch-cli tabs`, then `arch-cli call hand_to_user` without `timeout`, which Arch took for another program with a grant and handles of its own, so it answered that this client had no tab t10. Both are now Claude Code, with one grant and one set of handles.
    @Test func aCommandWrapperKeepsTheClientsGrantAndHandles() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.answerWait = 0.3
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .alwaysAllow, duration: .untilRevoked)]
        harness.host.pages[URL(string: "https://docs.example/")!] = (title: "Docs", text: "Docs")

        harness.identity.value = try Self.claudeIdentity(throughTimeout: true)
        let bounded = try TestClient(harness.location)
        _ = try await bounded.hello()
        let opened = try await bounded.callTool("open_tab", ["url": "https://docs.example/"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        #expect(Self.handles(try await bounded.callTool("list_tabs")) == [handle])

        harness.identity.value = try Self.claudeIdentity(throughTimeout: false)
        let plain = try TestClient(harness.location)
        _ = try await plain.hello()
        let handed = try await handOff(plain, handle)
        #expect(handed.code != "tabNotFound", Comment(rawValue: handed.text))
        #expect(handed.status == .approvalPending)
        #expect(harness.prompt.requests.count == 1 && service.grants.count == 1)
    }

    /// `arch-cli open`, `arch-cli tabs`, and `arch-cli call hand_to_user` each connect anew; the handle the first gave reaches the tab in the others.
    @Test func separateConnectionsOfOneClientShareItsHandles() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.answerWait = 0.3
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .alwaysAllow, duration: .untilRevoked)]
        harness.host.pages[URL(string: "https://docs.example/")!] = (title: "Docs", text: "Docs")

        let opening = try TestClient(harness.location)
        _ = try await opening.hello()
        let opened = try await opening.callTool("open_tab", ["url": "https://docs.example/"])
        #expect(opened.status == .ok)
        let handle = try #require(opened.structured?["tab"]?.stringValue)

        let listing = try TestClient(harness.location)
        _ = try await listing.hello()
        let listed = try await listing.callTool("list_tabs")
        #expect(Self.handles(listed) == [handle])

        let handing = try TestClient(harness.location)
        _ = try await handing.hello()
        let handed = try await handOff(handing, handle)
        #expect(handed.code != "tabNotFound", Comment(rawValue: handed.text))
        #expect(handed.status == .approvalPending)
        #expect(service.approvals.pending.contains { $0.kind == .handToUser("sign_in") })
    }

    /// After a relaunch the grant from agent.json still owns the agent tab the session restored; list_tabs gives it a handle, and hand_to_user on another connection reaches it.
    @Test func aRestoredAgentTabKeepsItsHandleAcrossConnections() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.answerWait = 0.3
        let first = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .alwaysAllow, duration: .untilRevoked)]
        let before = try TestClient(harness.location)
        _ = try await before.hello()
        #expect(try await before.callTool("session_info").status == .ok)
        let grant = try #require(first.grants.first)
        first.stop()

        // The relaunch: the browser restores the agent tab from session.json with its owner, and a new service reads the grant from agent.json.
        let space = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let restored = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Docs", url: URL(string: "https://docs.example/"), isLoading: false,
                                    engine: .webKit, agentOwnerID: grant.id)
        harness.host.tabs.append(restored)
        let service = try harness.makeService()
        try await harness.settled(service)
        try await service.setAllowsOutsideClients(true)
        #expect(service.grants.map(\.id) == [grant.id])

        let listing = try TestClient(harness.location)
        _ = try await listing.hello()
        let listed = try await listing.callTool("list_tabs")
        let handle = try #require(Self.handles(listed).first)

        let handing = try TestClient(harness.location)
        _ = try await handing.hello()
        let handed = try await handOff(handing, handle)
        #expect(handed.code != "tabNotFound", Comment(rawValue: handed.text))
        #expect(handed.status == .approvalPending)
        #expect(harness.prompt.requests.count == 1)
    }
}
