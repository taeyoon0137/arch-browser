// The network rules on a real session (docs/agents.md, Tools ▸ Network): a site rule gives the Persona's open tabs and those that open later the rules' page script after the plugins' scripts, removing it takes the script away, and block rules become WebKit content rules; a Chromium tab takes the rules as the engine's rules instead of the script.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@MainActor
@Suite struct AgentNetworkToolTests {
    @Test func siteRulesReachThePersonasTabs() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let tools = AgentToolHost(host: BrowserAgentHost(session: session))
        let agent = AgentSession(title: "Watch the API", personaID: space.resolvedPersonaID, spaceID: space.id, origin: .app, mode: .actInAgentTabs,
                                 model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: AgentToolCatalog.networkTools.map(\.name))
        func run(_ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
            await tools.run(AgentToolCall(name: name, arguments: arguments), in: agent, searchesHistory: false)
        }
        func hasRulesScript(_ tab: Tab) -> Bool {
            (tab.webContents as? PageDouble)?.pageScripts.contains { $0.world == AgentNetworkRule.pageWorld } == true
        }
        let open = session.openTab(url: URL(string: "https://www.example.com/")!, in: space.id, select: false)
        #expect(!hasRulesScript(open))

        let added = await run("add_network_rule", ["url": "https://api.example.com/*", "action": "block", "site": "example.com"])
        #expect(added.status == .ok)
        #expect(hasRulesScript(open))
        // The test engine has no content rules, as Chromium has none.
        #expect(added.structured?["blockingTabs"] == 0)
        let later = session.openTab(url: URL(string: "https://shop.example.com/")!, in: space.id, select: false)
        // The tab takes the script when it joins the session's tabs.
        for _ in 0..<50 where !hasRulesScript(later) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(hasRulesScript(later))

        #expect(await run("remove_network_rule").status == .ok)
        #expect(!hasRulesScript(open) && !hasRulesScript(later))
    }

    /// A private window's session's rule reaches that window's tabs, and a Persona's rule reaches none of them.
    @Test func rulesReachTabsByTheirOwnSession() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let window = session.makePrivateWindow()
        let privateTab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/"), in: window))
        let personaTab = session.openTab(url: URL(string: "https://example.org/"), in: space.id, select: false)
        let privateID = try #require(window.privateSessionID)
        func rule(_ ids: [UUID]) -> AgentNetworkRule {
            AgentNetworkRule(id: "n1", ownerID: UUID(), tabID: nil, site: "example.org", personaIDs: ids, spaceIDs: nil, urlPattern: "*", methods: [], action: .block)
        }
        #expect(AgentNetworkRules.reaches(rule([privateID]), privateTab) && !AgentNetworkRules.reaches(rule([privateID]), personaTab))
        #expect(AgentNetworkRules.reaches(rule([space.resolvedPersonaID]), personaTab) && !AgentNetworkRules.reaches(rule([space.resolvedPersonaID]), privateTab))
    }

    @Test func blockRulesBecomeContentRules() throws {
        let owner = UUID()
        let rule = AgentNetworkRule(id: "n1", ownerID: owner, tabID: nil, site: "example.com", personaIDs: [], spaceIDs: nil, urlPattern: "https://api.example.com/v1?x=*", methods: [], action: .block)
        let encoded = try #require(AgentNetworkRules.blockingRules([rule, AgentNetworkRule(id: "n2", ownerID: owner, tabID: nil, site: nil, personaIDs: [], spaceIDs: nil, urlPattern: "*", methods: ["POST"], action: .block)]))
        let parsed = try #require(try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [[String: [String: Any]]])
        // A rule with methods stays with the page hook, which tells methods apart.
        #expect(parsed.count == 1)
        #expect(parsed[0]["trigger"]?["url-filter"] as? String == #"^https://api\.example\.com/v1\?x=.*$"#)
        #expect(parsed[0]["trigger"]?["if-domain"] as? [String] == ["*example.com"])
        #expect(AgentNetworkRules.urlFilter("/api/") == "/api/")
        #expect(AgentNetworkRules.blockingRules([]) == nil)
        #expect(AgentNetworkRules.pageSource([rule]).contains(#""site":"example.com""#))
    }

    /// A Chromium tab takes the rules as the engine's rules, every action with its methods and site, and no page script, so that no request is handled twice; a WebKit tab keeps the script and gets no content rule for a block rule with methods.
    @Test func chromiumTabsTakeTheRulesAsEngineRules() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine(kind: .chromium))
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let tools = AgentToolHost(host: BrowserAgentHost(session: session))
        let agent = AgentSession(title: "Watch the API", personaID: space.resolvedPersonaID, spaceID: space.id, origin: .app, mode: .actInAgentTabs,
                                 model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: AgentToolCatalog.networkTools.map(\.name))
        func run(_ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
            await tools.run(AgentToolCall(name: name, arguments: arguments), in: agent, searchesHistory: false)
        }
        let tab = session.openTab(url: URL(string: "https://www.example.com/")!, in: space.id, select: false)
        let page = try #require(tab.webContents as? PageDouble)
        #expect(page.engineKind == .chromium)

        let added = await run("add_network_rule", ["url": "*/api/*", "action": "block", "site": "example.com", "methods": .array([.string("post")])])
        #expect(added.status == .ok)
        #expect(added.structured?["blockingTabs"] == 1)
        #expect(!page.pageScripts.contains { $0.world == AgentNetworkRule.pageWorld })
        #expect(page.requestRules == [EngineRequestRule(id: "n1", urlFilter: "^.*/api/.*$", site: "example.com", methods: ["POST"], action: .block)])
        #expect(await run("add_network_rule", ["url": "/data", "action": "mock", "site": "example.com", "status": 203, "body": "{}"]).status == .ok)
        #expect(page.requestRules.map(\.action) == [.block, .mock(status: 203, headers: [:], body: "{}")])

        // read_network_log lists the engine's records, without the page hook's flag.
        page.recordedRequests = [EngineRequestRecord(url: "https://www.example.com/api/x", method: "POST", resourceType: "xhr", rules: ["n1"], date: Date(timeIntervalSince1970: 2), blocked: true)]
        let entry = AgentNetworkRules.logEntry(page.recordedRequests[0])
        #expect(entry == .object(["kind": .string("load"), "type": .string("xhr"), "method": .string("POST"), "url": .string("https://www.example.com/api/x"), "time": .number(2000),
                                  "blocked": .bool(true), "rules": .array([.string("n1")])]))
        let host = BrowserAgentHost(session: session)
        #expect(host.engineRequests(inTab: tab.id, clearing: true) == [entry])
        #expect(host.engineRequests(inTab: tab.id, clearing: false) == [])

        #expect(await run("remove_network_rule").status == .ok)
        #expect(page.requestRules.isEmpty)
    }

    /// Each action keeps its values in the engine's form, and the address pattern becomes the content rules' regular expression.
    @Test func engineRulesKeepEachAction() {
        func rule(_ action: AgentNetworkRule.Action) -> AgentNetworkRule {
            AgentNetworkRule(id: "n1", ownerID: UUID(), tabID: UUID(), site: nil, personaIDs: [], spaceIDs: nil, urlPattern: "example.com/a", methods: [], action: action)
        }
        #expect(AgentNetworkRules.engineRule(rule(.observe(bodies: true))) == EngineRequestRule(id: "n1", urlFilter: "example\\.com/a", site: nil, methods: [], action: .observe(bodies: true)))
        #expect(AgentNetworkRules.engineRule(rule(.redirect(to: "/b"))).action == .redirect(to: "/b"))
        #expect(AgentNetworkRules.engineRule(rule(.modify(setHeaders: ["X-A": "1"], removeHeaders: ["X-B"], body: nil))).action == .modify(setHeaders: ["X-A": "1"], removeHeaders: ["X-B"], body: nil))
    }
}
