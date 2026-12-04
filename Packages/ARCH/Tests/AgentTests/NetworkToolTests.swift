// The network tools of an in-app session (docs/agents.md, Tools ▸ Network), through a fake host: list_network_rules runs in every mode; adding and removing rules follow the mode alone (Read Only refuses, Ask Before Acting asks once on the card, the other modes act); a site rule reaches the Personas of the session's tab range.
import AgentControl
import Foundation
import Testing
@testable import Agent

/// What the fake host's network side holds.
@MainActor final class FakeNetworkStore {
    var rules: [UUID: [AgentNetworkRule]] = [:]
    var isActive: (@MainActor () -> Bool)?
}

extension FakeHost: AgentNetworkHost {
    static var networkStore = FakeNetworkStore()

    func networkRules(of ownerID: UUID) -> [AgentNetworkRule] { Self.networkStore.rules[ownerID] ?? [] }

    func setNetworkRules(_ rules: [AgentNetworkRule], of ownerID: UUID, isActive: @escaping @MainActor () -> Bool) async -> AgentNetworkApplication {
        Self.networkStore.rules[ownerID] = rules
        Self.networkStore.isActive = isActive
        return AgentNetworkApplication(tabs: 1, blockingTabs: rules.contains { $0.action == .block } ? 1 : 0)
    }
}

@MainActor @Suite(.serialized) struct NetworkToolTests {
    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Watch the API", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    @Test func networkRulesFollowTheSessionsModeAndRange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeNetworkStore()
        FakeHost.networkStore = store
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        // Read Only lists and adds nothing.
        #expect(await call(tools, "list_network_rules").text.contains("no network rules"))
        #expect(await call(tools, "add_network_rule", ["url": "https://api.example.com/*", "action": "block", "site": "example.com"]).status != .ok && store.rules.isEmpty)

        // Act in Agent Tabs adds a site rule of the session's Persona and, with the range This Space's Tabs, of its space, at once, for as long as the session runs.
        session.setMode(.actInAgentTabs)
        session.setTabRange(.space)
        let blocked = await call(tools, "add_network_rule", ["url": "https://api.example.com/*", "action": "block", "site": "https://www.example.com/"])
        #expect(blocked.status == .ok && blocked.structured?["rule"] == "n1" && service.approvals.pending.isEmpty)
        let rule = try #require(store.rules[session.id]?.first)
        #expect(rule.site == "www.example.com" && rule.personaIDs == [FakeHost.defaultPersona.id] && rule.spaceIDs == [session.spaceID])
        #expect(store.isActive?() == true)
        #expect(await call(tools, "add_network_rule", ["url": "*", "action": "redirect", "site": "example.com"]).code == "invalidArguments")
        #expect(await call(tools, "add_network_rule", ["url": "*", "action": "modify", "site": "example.com"]).code == "invalidArguments")
        let mocked = await call(tools, "add_network_rule", ["url": "/api/me", "action": "mock", "site": "example.com", "status": 201, "headers": ["Content-Type: application/json"], "body": "{}", "methods": ["get"]])
        #expect(mocked.status == .ok && store.rules[session.id]?.last?.action == .mock(status: 201, headers: ["Content-Type": "application/json"], body: "{}"))
        #expect(store.rules[session.id]?.last?.methods == ["GET"] && store.rules[session.id]?.last?.id == "n2")
        let listed = await call(tools, "list_network_rules")
        #expect(listed.text.contains("n1: block https://api.example.com/* in www.example.com") && listed.text.contains("n2: mock /api/me in example.com (GET) with status 201"))

        // Ask Before Acting asks once on the card; Allow removes the rule.
        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "remove_network_rule", ["rule": "n1"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Remove the network rule n1" && store.rules[session.id]?.count == 2)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && store.rules[session.id]?.map(\.id) == ["n2"])
        #expect(await call(tools, "remove_network_rule", ["rule": "n9"]).code == "ruleNotFound")

        // A wider tab range reaches every Persona; the rules end with the session.
        session.setMode(.alwaysAllow)
        session.setTabRange(.allPersonas)
        #expect(await call(tools, "add_network_rule", ["url": "*", "action": "observe", "site": "example.org", "bodies": true]).status == .ok)
        #expect(Set(store.rules[session.id]?.last?.personaIDs ?? []) == [FakeHost.defaultPersona.id, FakeHost.workPersona.id] && store.rules[session.id]?.last?.spaceIDs == nil)
        #expect(await call(tools, "remove_network_rule").status == .ok && store.rules[session.id]?.isEmpty == true)
    }

    @Test func headersParseFromLines() {
        #expect(AgentToolHost.headers(["X-Test: a: b", "Bad", ": empty", "Accept:json"]) == ["X-Test": "a: b", "Accept": "json"])
    }

    @Test func catalogClassesTheNetworkTools() {
        let tools = Dictionary(uniqueKeysWithValues: AgentToolCatalog.networkTools.map { ($0.name, $0) })
        for name in ["read_network_log", "list_network_rules"] { #expect(tools[name]?.toolClass == .reads, "\(name)") }
        for name in ["add_network_rule", "remove_network_rule"] { #expect(tools[name]?.toolClass == .interacts && tools[name]?.traits.contains(.waitsForUser) == true, "\(name)") }
    }

    /// The requests the engine recorded join the page's log by time, under the call's filter, and the log says the engine applies the rules in place of the hook's flag.
    @Test func engineRequestsJoinThePagesLog() throws {
        let page = #"{"page":"https://example.com/","hooked":false,"requests":[{"kind":"fetch","url":"https://example.com/api/a","time":20}],"resources":[]}"#
        let blocked: [AgentJSON] = [.object(["kind": .string("load"), "url": .string("https://example.com/api/img.png"), "time": .number(10)]),
                                    .object(["kind": .string("load"), "url": .string("https://cdn.example.com/x.js"), "time": .number(30)])]
        let merged = try AgentJSON.decode(Data(AgentToolHost.mergingEngineRequests(blocked, into: page, filter: "/api/").utf8))
        let urls: [String] = if case .array(let items)? = merged["requests"] { items.compactMap { $0["url"]?.stringValue } } else { [] }
        #expect(urls == ["https://example.com/api/img.png", "https://example.com/api/a"])
        #expect(merged["hooked"] == nil && merged["rulesApplied"] == .string("engine"))
    }

}
