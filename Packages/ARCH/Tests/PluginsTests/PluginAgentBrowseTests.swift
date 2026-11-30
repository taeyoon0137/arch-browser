import ARCHEngine
import Events
import Foundation
import Testing
@testable import Plugins

@MainActor private final class AgentBrowseHost: PluginBrowserHost {
    struct Call: Equatable {
        var name: String
        var arguments: [String: PluginValue]
        var accessID: UUID
        var pluginID: PluginID
        var pluginName: String
        var persona: PersonaID
        var searchesHistory: Bool
    }
    var calls: [Call] = []
    var ended: [UUID] = []
    var holdsAnswer = false
    var waiting: CheckedContinuation<PluginValue, Never>?
    func tabs(in persona: PersonaID) -> [PluginTab] { [] }
    func renameTab(_ id: UUID, to name: String?, showing document: URL?, cause: BrowserEventCause, applying: Bool) -> Bool { false }
    func webContents(forTab id: UUID) -> (any EngineWebContents)? { nil }
    func selectedTab(in persona: PersonaID) -> UUID? { nil }
    func openTab(_ url: URL, _ options: PluginOpenTabOptions, in persona: PersonaID, cause: BrowserEventCause) throws -> UUID { throw PluginError.closed }
    func closeTab(_ id: UUID, cause: BrowserEventCause) {}
    func selectTab(_ id: UUID, cause: BrowserEventCause) {}
    func moveTab(_ id: UUID, to place: PluginTabPlace, cause: BrowserEventCause) throws -> Bool { false }

    func callAgentTool(_ name: String, arguments: [String: PluginValue], accessID: UUID, pluginID: PluginID, pluginName: String,
                       in persona: PersonaID, searchesHistory: Bool) async throws -> PluginValue {
        calls.append(Call(name: name, arguments: arguments, accessID: accessID, pluginID: pluginID, pluginName: pluginName, persona: persona, searchesHistory: searchesHistory))
        if holdsAnswer { return await withCheckedContinuation { waiting = $0 } }
        return .object(["status": .string("ok")])
    }

    func endAgentAccess(_ accessID: UUID) {
        ended.append(accessID)
        waiting?.resume(returning: .object(["status": .string("denied")]))
        waiting = nil
    }
}

@MainActor private final class AgentBrowsePlugin: BuiltInPlugin {
    static let manifest = PluginManifest(id: PluginID(rawValue: "org.example.agent-browse")!, name: "Browse", version: "1", summary: "",
                                         permissions: [.agentBrowse], contributions: PluginContributions(commands: [PluginCommand(id: "start", title: "Start")]))
    static let isOnByDefault = true
    static var context: (any PluginContext)?
    init() {}
    func activate(in context: any PluginContext) async throws { Self.context = context }
    func run(_ command: String, _ invocation: PluginInvocation) async throws {}
}

@MainActor @Suite(.serialized) struct PluginAgentBrowseTests {
    private let folder = TemporaryFolder()
    private let host = AgentBrowseHost()

    private func manager(persona: PersonaID = UUID(), builtIns: [any BuiltInPlugin.Type] = []) -> PluginManager {
        PluginManager(persona: persona, directory: folder.url, builtIns: builtIns, secretStore: MemorySecretStore(), browserHost: host)
    }

    private func install(in manager: PluginManager, permissions: Set<PluginPermission>) async throws -> InstalledPlugin {
        let root = folder.url.appendingPathComponent("package-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = #"{"id":"org.example.installed-agent","name":"Installed Agent","version":"1","apiVersion":1,"summary":"Browses.","permissions":["agent.browse","history"],"background":"b.js"}"#
        try Data(manifest.utf8).write(to: root.appendingPathComponent("plugin.json"))
        try Data().write(to: root.appendingPathComponent("b.js"))
        let package = try await manager.stage(root)
        try manager.install(package, grant: PluginGrant(permissions: permissions, sites: []), isEnabled: true)
        return try #require(manager.plugins.first { $0.id == package.manifest.id })
    }

    @Test func browseRequiresTheInstalledPluginsExplicitPermission() async throws {
        let manager = manager()
        let plugin = try await install(in: manager, permissions: [.history])
        let context = manager.makeContext(for: plugin)
        await #expect(throws: PluginError.permissionDenied(.agentBrowse)) {
            try await context.callAgentTool("list_spaces", arguments: [:])
        }
        #expect(host.calls.isEmpty)
        #expect(PluginGrant(requestedBy: plugin.manifest).permissions.contains(.agentBrowse))
    }

    @Test func identityPersonaAndHistoryComeFromTheGrant() async throws {
        let persona = UUID()
        let manager = manager(persona: persona)
        let plugin = try await install(in: manager, permissions: [.agentBrowse])
        let context = manager.makeContext(for: plugin)
        let args: [String: PluginValue] = ["url": .string("https://example.org")]
        _ = try await context.callAgentTool("open_tab", arguments: args)
        _ = try await context.callAgentTool("list_tabs", arguments: [:])
        let first = try #require(host.calls.first)
        #expect(first.name == "open_tab" && first.arguments == args)
        #expect(first.pluginID == plugin.id && first.pluginName == plugin.manifest.name && first.persona == persona)
        #expect(!first.searchesHistory)
        #expect(host.calls.last?.accessID == first.accessID)
        let other = self.manager()
        let otherPlugin = try await install(in: other, permissions: [.agentBrowse, .history])
        _ = try await other.makeContext(for: otherPlugin).callAgentTool("search_history", arguments: [:])
        #expect(host.calls.last?.searchesHistory == true && host.calls.last?.persona != persona && host.calls.last?.accessID != first.accessID)
    }

    @Test func revocationPersistsAndAnOldContextCannotKeepCalling() async throws {
        let persona = UUID()
        let manager = manager(persona: persona)
        let plugin = try await install(in: manager, permissions: [.agentBrowse])
        let context = manager.makeContext(for: plugin)
        _ = try await context.callAgentTool("list_spaces", arguments: [:])
        manager.revoke(.agentBrowse, from: plugin.id)
        await #expect(throws: PluginError.stopped) { try await context.callAgentTool("list_tabs", arguments: [:]) }
        #expect(host.calls.count == 1)
        let restored = self.manager(persona: persona)
        let installed = try #require(restored.plugins.first)
        #expect(!installed.grant.permissions.contains(.agentBrowse))
        #expect(!PluginGrant(updating: installed, to: installed.manifest).permissions.contains(.agentBrowse))
    }

    @Test func disablingAnInstanceEndsItsInFlightCallAndFutureCalls() async throws {
        let manager = manager(builtIns: [AgentBrowsePlugin.self])
        defer { AgentBrowsePlugin.context = nil }
        await manager.run(PluginCommandRef(plugin: AgentBrowsePlugin.manifest.id, command: "start"), PluginInvocation(tab: nil))
        let context = try #require(AgentBrowsePlugin.context)
        host.holdsAnswer = true
        let pending = Task { try await context.callAgentTool("read_text", arguments: [:]) }
        for _ in 0..<100 where host.waiting == nil { await Task.yield() }
        #expect(host.waiting != nil)
        manager.setEnabled(false, for: AgentBrowsePlugin.manifest.id)
        await #expect(throws: PluginError.stopped) { try await pending.value }
        #expect(host.ended == host.calls.map(\.accessID))
        await #expect(throws: PluginError.stopped) { try await context.callAgentTool("open_tab", arguments: [:]) }
    }

    @Test func scriptBridgeExposesToolCallsWithoutAgentRuns() async throws {
        let manager = manager()
        let plugin = try await install(in: manager, permissions: [.agentBrowse])
        let bridge = ScriptPluginBridge(context: manager.makeContext(for: plugin))
        #expect(bridge.script.contains("call: (name, args = {}) => call(\"agent.call\", [name, args])"))
        #expect(bridge.script.contains("...(false ? { run:"))
    }
}
