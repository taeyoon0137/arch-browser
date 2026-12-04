// Allow in Private Windows (`docs/plugins.md`, Private windows): the choice, off by default and kept in `plugins.json`, and a private window's copy of the Persona's manager, which runs only the allowed plugins, reaches only its session's tabs, follows the Persona's list, and keeps what its plugins store and the secrets they write in memory.
import ARCHEngine
import Events
import Foundation
import Testing
@testable import Plugins

/// Each scope's tabs, and the scopes the manager asked for.
@MainActor
private final class ScopedTabsHost: PluginBrowserHost {
    var tabs: [PersonaID: [PluginTab]] = [:]
    private(set) var askedScopes: [PersonaID] = []

    func tabs(in persona: PersonaID) -> [PluginTab] {
        askedScopes.append(persona)
        return tabs[persona] ?? []
    }
    func renameTab(_ id: UUID, to name: String?, showing document: URL?, cause: BrowserEventCause, applying: Bool) -> Bool { false }
    func webContents(forTab id: UUID) -> (any EngineWebContents)? { nil }
    func selectedTab(in persona: PersonaID) -> UUID? { nil }
    func openTab(_ url: URL, _ options: PluginOpenTabOptions, in persona: PersonaID, cause: BrowserEventCause) throws -> UUID { throw PluginError.closed }
    func closeTab(_ id: UUID, cause: BrowserEventCause) {}
    func selectTab(_ id: UUID, cause: BrowserEventCause) {}
    func moveTab(_ id: UUID, to place: PluginTabPlace, cause: BrowserEventCause) throws -> Bool { false }
}

@MainActor
private class AllowedPlugin: BuiltInPlugin {
    class var id: PluginID { PluginID(rawValue: "org.example.private-allowed")! }
    static var manifest: PluginManifest {
        PluginManifest(id: id, name: "Allowed", version: "1", summary: "", permissions: [.tabs], contributions: PluginContributions())
    }

    static var isOnByDefault: Bool { true }

    required init() {}

    func activate(in context: any PluginContext) async throws {}
    func run(_ command: String, _ invocation: PluginInvocation) async throws {}
}

@MainActor
private final class KeptOutPlugin: AllowedPlugin {
    override class var id: PluginID { PluginID(rawValue: "org.example.private-kept-out")! }
}

@MainActor
@Suite struct PluginPrivateWindowTests {
    private let folder = TemporaryFolder()
    private let persona = UUID()
    private let privateSession = UUID()
    private let host = ScopedTabsHost()
    private let secrets = MemorySecretStore()

    private func manager() -> PluginManager {
        PluginManager(persona: persona, directory: folder.url, builtIns: [AllowedPlugin.self, KeptOutPlugin.self], secretStore: secrets, browserHost: host)
    }

    @Test func theChoiceIsOffByDefaultAndPluginsJSONKeepsIt() {
        let first = manager()
        #expect(first.privateWindowPlugins.isEmpty)
        first.setAllowsPrivateWindows(true, for: AllowedPlugin.id)
        // Switching the plugin keeps the choice.
        first.setEnabled(false, for: AllowedPlugin.id)
        first.setEnabled(true, for: AllowedPlugin.id)
        first.close()
        let again = manager()
        defer { again.close() }
        #expect(again.privateWindowPlugins == [AllowedPlugin.id])
        #expect(again.plugins.first { $0.id == AllowedPlugin.id }?.isEnabled == true)
    }

    @Test func aPrivateWindowsCopyRunsOnlyTheAllowedPluginsInItsSession() throws {
        let origin = manager()
        defer { origin.close() }
        origin.setAllowsPrivateWindows(true, for: AllowedPlugin.id)
        let copy = PluginManager(privateWindow: privateSession, of: origin, runtimes: [], events: nil, browserHost: host)
        defer { copy.close() }
        #expect(copy.isPrivateWindowCopy && copy.persona == persona && copy.tabScope == privateSession)
        #expect(copy.plugins.map(\.id) == [AllowedPlugin.id])
        #expect(origin.plugins.map(\.id) == [AllowedPlugin.id, KeptOutPlugin.id])

        let personaTab = PluginTab(id: UUID(), spaceID: UUID(), title: "Persona", url: URL(string: "https://example.org/persona"), engine: .webKit, isPinned: false,
                                   isSelected: false, kind: .open, documentID: UUID(), documentURL: URL(string: "https://example.org/persona"))
        let privateTab = PluginTab(id: UUID(), spaceID: nil, title: "Private", url: URL(string: "https://example.org/private"), engine: .webKit, isPinned: false,
                                   isSelected: true, kind: .open, documentID: UUID(), documentURL: URL(string: "https://example.org/private"))
        host.tabs = [persona: [personaTab], privateSession: [privateTab]]
        let context = copy.makeContext(for: try #require(copy.plugins.first))
        // The copy's plugin reaches the private window's tabs only.
        #expect(try context.tabs().map(\.id) == [privateTab.id])
        #expect(host.askedScopes.last == privateSession)
    }

    @Test func theCopysStorageAndSecretsStayInMemory() async throws {
        let origin = manager()
        defer { origin.close() }
        origin.setAllowsPrivateWindows(true, for: AllowedPlugin.id)
        let personaContext = origin.makeContext(for: try #require(origin.plugins.first { $0.id == AllowedPlugin.id }))
        try await personaContext.secrets.setSecret("persona", forKey: "token")
        let copy = PluginManager(privateWindow: privateSession, of: origin, runtimes: [], events: nil, browserHost: host)
        let context = copy.makeContext(for: try #require(copy.plugins.first))
        try context.storage.setValue(.string("private"), forKey: "visited")
        #expect(context.storage.value(forKey: "visited") == .string("private"))
        // The copy reads the Persona's secret and keeps its own write in memory.
        #expect(try await context.secrets.secret(forKey: "token") == "persona")
        try await context.secrets.setSecret("private", forKey: "token")
        #expect(try await context.secrets.secret(forKey: "token") == "private")
        #expect(try await personaContext.secrets.secret(forKey: "token") == "persona")
        copy.close()
        // Nothing reached the Persona's files.
        let files = FileManager.default.enumerator(at: folder.url, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        #expect(!files.contains("storage.json"))
        #expect(origin.makeContext(for: try #require(origin.plugins.first { $0.id == AllowedPlugin.id })).storage.value(forKey: "visited") == nil)
    }

    @Test func theCopyFollowsThePersonasChoice() async throws {
        let origin = manager()
        defer { origin.close() }
        origin.setAllowsPrivateWindows(true, for: AllowedPlugin.id)
        let copy = PluginManager(privateWindow: privateSession, of: origin, runtimes: [], events: nil, browserHost: host)
        defer { copy.close() }
        origin.setAllowsPrivateWindows(true, for: KeptOutPlugin.id)
        #expect(await eventually { copy.plugins.map(\.id) == [AllowedPlugin.id, KeptOutPlugin.id] })
        origin.setAllowsPrivateWindows(false, for: AllowedPlugin.id)
        origin.setEnabled(false, for: KeptOutPlugin.id)
        #expect(await eventually { copy.plugins.map(\.id) == [KeptOutPlugin.id] && copy.plugins.first?.isEnabled == false })
        #expect(copy.plugins.first?.isEnabled == false)
        // The copy never changes the choice.
        copy.setAllowsPrivateWindows(true, for: KeptOutPlugin.id)
        #expect(copy.privateWindowPlugins == [KeptOutPlugin.id])
    }
}

/// Polls the main actor until the condition holds or sixty seconds pass.
@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    // A generous real-time limit: the loop returns as soon as the condition holds, and a loaded or paused machine still finishes well inside it.
    let deadline = ContinuousClock.now + .seconds(60)
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}
