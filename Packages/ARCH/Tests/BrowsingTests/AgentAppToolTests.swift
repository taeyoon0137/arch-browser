// The app tools on a real session (docs/agents.md, Tools ▸ Arch's state): a session in Always Allow styles its space and renames and duplicates the user's tab through the calls the menus run, and Read Only changes nothing.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@MainActor
@Suite struct AgentAppToolTests {
    @Test func aSessionChangesArchThroughTheUsersCalls() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let tools = AgentToolHost(host: BrowserAgentHost(session: session))
        let tab = session.openTab(url: URL(string: "https://docs.example/a")!, in: space.id, select: false)
        func agent(_ mode: AgentAccessLevel) -> AgentSession {
            AgentSession(title: "Tidy Arch", personaID: space.resolvedPersonaID, spaceID: space.id, origin: .app, mode: mode,
                         model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: [])
        }
        func run(_ name: String, _ arguments: [String: AgentJSON] = [:], in agent: AgentSession) async -> AgentToolResult {
            await tools.run(AgentToolCall(name: name, arguments: arguments), in: agent, searchesHistory: false)
        }

        let readOnly = agent(.readOnly)
        let personas = await run("list_personas", in: readOnly)
        #expect(personas.status == .ok)
        let spaceHandle = try #require(personas.structured?["personas"].flatMap { json -> String? in
            guard case .array(let rows) = json, case .array(let spaces)? = rows.first?["spaces"] else { return nil }
            return spaces.first?["space"]?.stringValue
        })
        #expect(await run("set_space_style", ["space": .string(spaceHandle), "tint": "green"], in: readOnly).status != .ok)
        #expect(session.spaces.first { $0.id == space.id }?.tint != .green)

        // Handles belong to each session, so the acting one lists its own.
        let acting = agent(.alwaysAllow)
        #expect(await run("list_personas", in: acting).status == .ok)
        let styled = await run("set_space_style", ["space": .string(spaceHandle), "tint": "green", "icon": "star.fill"], in: acting)
        #expect(styled.status == .ok)
        #expect(session.spaces.first { $0.id == space.id }?.tint == .green)

        let listed = await run("list_tabs", ["scope": "all"], in: acting)
        #expect(listed.status == .ok)
        let handle = acting.toolState.handles.tabs.handle(for: tab.id)
        #expect(await run("rename_user_tab", ["tab": .string(handle), "name": "Reading"], in: acting).status == .ok)
        #expect(tab.customTitle == "Reading")
        let count = session.tabs.count
        let duplicated = await run("duplicate_tab", ["tab": .string(handle)], in: acting)
        #expect(duplicated.status == .ok && session.tabs.count == count + 1 && duplicated.structured?["tab"] != nil)
    }

    @Test func zoomStepsMatchTheViewMenu() {
        #expect((BrowserWindowModel.zoomFactor(after: 1, zoomingIn: true) ?? 1) > 1)
        #expect((BrowserWindowModel.zoomFactor(after: 1, zoomingIn: false) ?? 1) < 1)
    }
}
