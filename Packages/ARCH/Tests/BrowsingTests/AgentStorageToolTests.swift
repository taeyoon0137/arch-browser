// The storage tools on a real session (docs/agents.md, Tools ▸ Cookies and storage): list_persona_cookies reads the Persona's engine without a tab, and clear_http_cache and clear_site_data run the session's own calls.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@MainActor
@Suite struct AgentStorageToolTests {
    @Test func storageToolsReachThePersonasEngines() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = SessionTestEngine()
        engine.readCookies = { $0([EngineCookie(name: "sid", value: "a1", domain: ".example.com", isHTTPOnly: true), EngineCookie(name: "x", value: "1", domain: "other.org")]) }
        let registry = EngineRegistry()
        registry.register(engine)
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let tools = AgentToolHost(host: BrowserAgentHost(session: session))
        let agent = AgentSession(title: "Check cookies", personaID: space.resolvedPersonaID, spaceID: space.id, origin: .app, mode: .actInAgentTabs,
                                 model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: AgentToolCatalog.storageTools.map(\.name))
        func run(_ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
            await tools.run(AgentToolCall(name: name, arguments: arguments), in: agent, searchesHistory: false)
        }

        // The Persona's engine starts for the read, with no tab open.
        let listed = await run("list_persona_cookies", ["site": "www.example.com"])
        #expect(listed.status == .ok && listed.text.contains("sid=a1") && listed.text.contains("HttpOnly") && !listed.text.contains("other.org"))
        #expect(await run("clear_http_cache").status == .ok && engine.httpCacheRemovals == 1)
        #expect(await run("clear_site_data", ["site": "example.com"]).status == .ok)
    }
}
