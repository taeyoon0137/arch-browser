// A package an in-app agent wrote installs without a review, as the session's mode allows (docs/agents.md, Plugins from agents): enabled, with what a new plugin's review offers at first, and a package Arch refuses leaves nothing installed or staged.
import Events
import Foundation
import Testing
@testable import Plugins

@MainActor
@Suite struct PluginAgentInstallTests {
    private let folder = TemporaryFolder()
    private let persona = UUID()

    private func manager() -> PluginManager {
        PluginManager(persona: persona, directory: folder.url, builtIns: [], secretStore: MemorySecretStore(), events: BrowserEventBus())
    }

    private func package(_ files: [String: String]) throws -> URL {
        let root = folder.url.appendingPathComponent("Written/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for (path, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
        return root
    }

    @Test func anAgentsPackageInstallsEnabledAndARefusedOneLeavesNothing() async throws {
        let manager = manager()
        defer { manager.close() }
        let written = try package(["plugin.json": #"{"id": "org.example.counter", "name": "Counter", "version": "1", "apiVersion": 1, "summary": "Counts.", "background": "background.js"}"#,
                                   "background.js": "// Counts nothing yet."])
        let id = try await manager.installFromAgent(written)
        #expect(id.rawValue == "org.example.counter")
        #expect(manager.plugins.first { $0.id == id }?.isEnabled == true)
        // Installing the same identifier again updates it in place.
        #expect(try await manager.installFromAgent(written) == id)
        #expect(manager.plugins.filter { $0.id == id }.count == 1)
        let broken = try package(["plugin.json": #"{"name": "No ID"}"#])
        await #expect(throws: (any Error).self) { try await manager.installFromAgent(broken) }
        #expect(manager.plugins.count == 1)
        let staging = folder.url.appendingPathComponent(persona.uuidString).appendingPathComponent("Staging")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).isEmpty)
    }
}
