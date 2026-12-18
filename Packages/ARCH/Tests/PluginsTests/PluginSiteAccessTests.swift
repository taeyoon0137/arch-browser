// Tests that a plugin granted its sites only where the user runs a command (`whenInvoked`, `docs/plugins.md`, Permissions) loses a tab's pages once the tab commits a document on another host.
// The tab posts `addressChanged` before it takes the new committed address, so the manager reads the address from the event.
// The tab's later events never give the access back, also when it returns to the first host.
import ARCHEngine
import Events
import Foundation
import Testing
@testable import Plugins

/// Reaches example.org and its subdomains only where the user runs its command, and has a page script for the access to run.
@MainActor
private final class InvokedPlugin: BuiltInPlugin {
    static let id = PluginID(rawValue: "org.example.invoked")!
    static let sites = [try! MatchPattern("https://*.example.org/*")]
    static var manifest: PluginManifest {
        PluginManifest(id: id, name: "Invoked", version: "1", summary: "", sites: sites, siteAccess: .whenInvoked,
                       contributions: PluginContributions(commands: [PluginCommand(id: "go", title: "Go")],
                                                          pageScripts: [PluginPageScript(matches: sites, source: "")]))
    }

    static var isOnByDefault: Bool { true }

    init() {}

    func activate(in context: any PluginContext) async throws {}
    func run(_ command: String, _ invocation: PluginInvocation) async throws {}
}

@MainActor
@Suite struct PluginSiteAccessTests {
    private let folder = TemporaryFolder()
    private let persona = UUID()
    private let bus = BrowserEventBus()
    private let host = PageHost()

    private func manager() -> PluginManager {
        PluginManager(persona: persona, directory: folder.url, builtIns: [InvokedPlugin.self], secretStore: MemorySecretStore(), events: bus, browserHost: host)
    }

    private func context(in manager: PluginManager) throws -> ScopedPluginContext {
        manager.makeContext(for: try #require(manager.plugins.first { $0.id == InvokedPlugin.id }))
    }

    private func invoke(_ manager: PluginManager, on tab: PluginTab) async {
        await manager.run(PluginCommandRef(plugin: InvokedPlugin.id, command: "go"), PluginInvocation(tab: tab))
    }

    /// The bus delivers each event to the manager before `post` returns, so every check follows its event without waiting.
    @Test func anAddressChangeToAnotherHostEndsTheAccessAtThatEvent() async throws {
        let manager = manager()
        defer { manager.close() }
        let context = try context(in: manager)
        let tab = host.show("https://a.example.org/x")
        await invoke(manager, on: tab)
        #expect(manager.tabPageScripts[tab.id]?.isEmpty == false)
        let ref = { (address: String) in BrowserTabRef(id: tab.id, personaID: persona, spaceID: tab.spaceID, kind: .open, engine: .webKit, url: URL(string: address)) }
        // The host's tab keeps the first document throughout, as the tab does while it posts the event.
        bus.post(.addressChanged(tab: ref("https://b.example.org/"), previousURL: tab.url))
        #expect(manager.tabPageScripts.isEmpty)
        bus.post(.addressChanged(tab: ref("https://a.example.org/x"), previousURL: URL(string: "https://b.example.org/")))
        #expect(manager.tabPageScripts.isEmpty)
        await #expect(throws: PluginError.siteNotGranted) { _ = try await context.runPageScript(.source("return 1;"), in: tab.id) }
    }
}
