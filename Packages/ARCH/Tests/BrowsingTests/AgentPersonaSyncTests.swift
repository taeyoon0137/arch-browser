// The Agents Persona stays on this Mac (`docs/sync.md`): sidebar sync and the open tabs that other Macs see leave out it and its spaces, folders, tabs, and favorites.
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct AgentPersonaSyncTests {
    @Test func theAgentsPersonaNeverEntersSync() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let agents = session.addPersona(named: "Agents")
        let space = try #require(session.spaces.first { $0.resolvedPersonaID == agents.id })
        let tab = session.openTab(url: URL(string: "https://example.com/agent")!, in: space.id, select: false)
        session.togglePinned(tab)
        _ = session.openTab(url: URL(string: "https://example.com/open")!, in: space.id, select: false)

        let shared = session.sidebarSyncState
        #expect(shared.personas.contains { $0.id == agents.id })
        #expect(shared.spaces.contains { $0.id == space.id })

        session.agentOnlyPersonaID = agents.id
        let kept = session.sidebarSyncState
        #expect(!kept.personas.contains { $0.id == agents.id })
        #expect(!kept.spaces.contains { $0.id == space.id })
        #expect(!kept.pinnedTabs.contains { $0.spaceID == space.id })
        #expect(kept.personas.contains { $0.id == Persona.defaultID })
        #expect(!session.openTabsSyncState.contains { $0.spaceID == space.id })
    }
}
