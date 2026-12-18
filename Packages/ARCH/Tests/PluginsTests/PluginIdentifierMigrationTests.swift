// Tests that the plugin identifier migration moves an earlier build's plugin data so that the manager finds it under the new identifiers.
// It runs on a temporary Application Support folder, Keychain items in memory, and a defaults suite of its own, so the user's own plugins, secrets, and shortcuts are never read or moved.
import ARCHTestSupport
import Foundation
import Testing
@testable import Plugins

@MainActor
@Suite struct PluginIdentifierMigrationTests {
    /// A suite of the test's own, removed with its file when the test ends.
    private let suite = TestDefaults()

    private let folder = TemporaryFolder()
    private let persona = UUID()

    private var personaFolder: URL {
        folder.url.appendingPathComponent("Plugins/\(persona.uuidString)", isDirectory: true)
    }

    /// A migration of the temporary folder, with Keychain services that start with a name of their own and the test's defaults suite.
    private func migration() throws -> PluginIdentifierMigration {
        let services = "test.arch.plugin-migration.\(UUID().uuidString.lowercased())"
        return PluginIdentifierMigration(directory: folder.url, previousServicePrefix: "\(services).previous.plugin.", servicePrefix: "\(services).current.plugin.",
                                         defaults: suite.defaults, keychain: PluginKeychain(backing: MemoryKeychainItems()))
    }

    @Test func pluginsKeepTheirDataUnderTheNewIdentifiers() throws {
        let uuid = UUID().uuidString.lowercased()
        let previous = "local.arch.generated.\(uuid)", current = "xyz.taeyoon.arch.generated.\(uuid)"
        // Page Address's setting and a plugin that AI wrote, with its package as the composer writes it and its storage, as an earlier build kept them.
        try write(#"{"arch.setting:markdown": true}"#, to: "local.arch.browser.page-address/storage.json")
        let manifest: [String: PluginValue] = [
            "id": .string(previous), "name": .string("Copier"), "version": .string("1.0"), "apiVersion": .number(1), "summary": .string("Copies."),
            "permissions": .array([.string("clipboard")]), "background": .string("background.js"),
            "contributes": .object(["commands": .array([.object(["id": .string("copy"), "title": .string("Copy It")])])]),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try write(String(decoding: try encoder.encode(PluginValue.object(manifest)), as: UTF8.self), to: "\(previous)/package/plugin.json")
        try write(#"arch.commands.onRun("copy", () => arch.ui.copy("text"));"#, to: "\(previous)/package/background.js")
        try write(#"{"runs": 2}"#, to: "\(previous)/storage.json")
        let composition = PluginComposition(requests: ["Copy some text"], model: "Provider \u{2014} model")
        let list = PluginListFile(choices: [.init(id: "local.arch.browser.page-address", isEnabled: false), .init(id: previous, isEnabled: true)], installed: [
            .readable(.init(id: previous, origin: .generated(composition), grant: PluginGrant(permissions: [.clipboard], sites: []), installedAt: Date(timeIntervalSinceReferenceDate: 0), engineChecks: nil)),
            .unreadable(.object(["id": .string("local.arch.generated.newer"), "grant": .string("newer")])),
        ])
        try write(String(decoding: try JSONEncoder().encode(list), as: UTF8.self), to: "plugins.json")
        let migration = try migration()
        for _ in 0..<2 { migration.moveFiles() }
        // The manifest keeps everything but its identifier, and the install this build cannot read takes its new identifier too.
        let renamed = try JSONDecoder().decode(PluginValue.self, from: Data(contentsOf: personaFolder.appendingPathComponent("\(current)/package/plugin.json")))
        #expect(renamed == .object(manifest.merging(["id": .string(current)]) { $1 }))
        let file = try JSONDecoder().decode(PluginListFile.self, from: Data(contentsOf: personaFolder.appendingPathComponent("plugins.json")))
        #expect(file.installed?.map(\.id) == [current, "xyz.taeyoon.arch.generated.newer"])
        // The manager finds each plugin with its choice, grant, origin, settings, and storage.
        let manager = PluginManager(persona: persona, directory: folder.url, builtIns: [PageAddressPlugin.self], secretStore: MemorySecretStore())
        let pageAddress = PageAddressPlugin.manifest
        #expect(manager.plugins.first { $0.id == pageAddress.id }?.isEnabled == false)
        #expect(manager.value(of: pageAddress.contributions.settings[0], for: pageAddress.id) == .bool(true))
        let generated = try #require(manager.plugins.first { $0.id.rawValue == current })
        #expect(generated.isEnabled)
        #expect(generated.origin == .generated(composition) && generated.grant.permissions == [.clipboard])
        #expect(manager.makeContext(for: generated).storage.value(forKey: "runs") == .number(2))
    }

    /// Writes a file in the Persona's folder.
    private func write(_ text: String, to path: String) throws {
        let url = personaFolder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
}

/// Generic password items in memory, so that `PluginKeychain`'s tests never show a keychain prompt or touch the login keychain.
final class MemoryKeychainItems: PluginKeychainItems, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: [String: Data]] = [:]
    /// The service of each `list` call, nil for one that lists every item.
    private(set) var listedServices: [String?] = []

    func data(service: String, account: String) throws -> Data? {
        lock.withLock { stored[service]?[account] }
    }

    func contains(service: String, account: String) throws -> Bool {
        lock.withLock { stored[service]?[account] != nil }
    }

    func setData(_ data: Data?, service: String, account: String, label: String) throws {
        lock.withLock { stored[service, default: [:]][account] = data }
    }

    func list(service: String?) throws -> [(service: String, account: String)] {
        lock.withLock {
            listedServices.append(service)
            return stored.filter { service == nil || $0.key == service }.flatMap { entry in entry.value.keys.map { (entry.key, $0) } }
        }
    }
}
