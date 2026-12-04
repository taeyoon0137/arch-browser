// Installing one Persona's plugin in other Personas from its installed files (`BrowserSession.copyPlugin(_:from:to:)`): the chosen Personas only, the Agents Persona among them when chosen, a Persona that has the plugin skipped, a failed one reported with its reason, the grant, on or off choice, and origin copied without the settings, the files taken once for every target, the temporary folder removed, two copies to one Persona at once installing it once, onboarding's copy of a Web Store extension, and Merge Persona Into… keeping the origin. Synthetic packages in a temporary folder, without a network.
import ARCHEngine
@testable import Extensions
import Foundation
import Plugins
import Testing
@testable import Browsing

@MainActor @Suite struct PluginCopyTests {
    @Test func theChosenPersonasGetTheSameFilesAndGrantWithoutTheSettings() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchPluginCopyTests-\(UUID())")
        let package = directory.appendingPathComponent("Package")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifest = #"{"id":"org.example.copied","name":"Copied","version":"1","apiVersion":1,"summary":"Fixture","background":"background.js","contributes":{"settings":[{"key":"label","title":"Label","type":"text","default":"Initial"}]}}"#
        try Data(manifest.utf8).write(to: package.appendingPathComponent("plugin.json"))
        try Data().write(to: package.appendingPathComponent("background.js"))
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(registry: registry, userDataDirectory: directory, builtInPlugins: [], cefVersion: nil,
                                         sessionSeal: .fixture, pluginSecrets: .memory(), removeLiveFolderKeychainItems: {})
        defer { for persona in session.personas { session.plugins(in: persona.id).close() } }
        let work = session.addPersona(named: "Work")
        let home = session.addPersona(named: "Home")
        let closed = session.addPersona(named: "Closed")
        let agents = session.addPersona(named: "Agents")
        session.agentOnlyPersonaID = agents.id

        let source = session.plugins(in: Persona.defaultID)
        let id = try source.install(try await source.stage(package), grant: PluginGrant(permissions: [], sites: []), isEnabled: false)
        let plugin = try #require(source.plugins.first { $0.id == id })
        let label = try #require(plugin.manifest.contributions.settings.first)
        try source.setValue(.string("Changed"), of: label, for: id)
        // Home has it already; Closed's plugins cannot install.
        let homePlugins = session.plugins(in: home.id)
        try homePlugins.install(try await homePlugins.stage(package), grant: PluginGrant(permissions: [], sites: []), isEnabled: true)
        session.plugins(in: closed.id).close()

        #expect(session.pluginInstallTargets(besides: Persona.defaultID).map(\.id) == [work.id, home.id, closed.id, agents.id])
        #expect(session.hasPlugin(withManifestID: "org.example.copied", in: home.id) && !session.hasPlugin(withManifestID: "org.example.copied", in: work.id))

        let result = await session.copyPlugin(id, from: Persona.defaultID, to: [work.id, home.id, closed.id, agents.id, Persona.defaultID])
        #expect(result.installed == [work.id, agents.id])
        #expect(result.skipped == [home.id])
        #expect(result.failed.map(\.persona) == [closed.id] && result.failed.allSatisfy { !$0.reason.isEmpty })
        #expect(session.isAgentsPersona(agents.id) && session.plugins(in: agents.id).plugins.count == 1)

        let copy = try #require(session.plugins(in: work.id).plugins.first { $0.manifest.id == plugin.manifest.id })
        #expect(copy.grant == plugin.grant && copy.isEnabled == plugin.isEnabled && copy.origin == plugin.origin)
        // The setting starts at its default in the copy; the source keeps its own value.
        #expect(session.plugins(in: work.id).value(of: label, for: copy.id) == .string("Initial"))
        #expect(source.value(of: label, for: id) == .string("Changed"))
    }

    @Test func copiesKeepTheOriginAndTakeTheFilesOnce() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchPluginCopyTests-\(UUID())")
        let package = directory.appendingPathComponent("Package")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func write(version: String) throws {
            let manifest = #"{"id":"org.example.copied","name":"Copied","version":"VERSION","apiVersion":1,"summary":"Fixture","background":"background.js"}"#
            try Data(manifest.replacingOccurrences(of: "VERSION", with: version).utf8).write(to: package.appendingPathComponent("plugin.json"))
            try Data().write(to: package.appendingPathComponent("background.js"))
        }
        try write(version: "1")
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(registry: registry, userDataDirectory: directory, builtInPlugins: [], cefVersion: nil,
                                         sessionSeal: .fixture, pluginSecrets: .memory(), removeLiveFolderKeychainItems: {})
        defer { for persona in session.personas { session.plugins(in: persona.id).close() } }
        let work = session.addPersona(named: "Work")
        let home = session.addPersona(named: "Home")
        let source = session.plugins(in: work.id)
        let id = try source.install(try await source.stage(package), grant: PluginGrant(permissions: [], sites: []), isEnabled: true)
        let origin = try #require(source.plugins.first { $0.id == id }?.origin)

        // A snapshot keeps the version it took after the source updates.
        let snapshot = try await source.snapshot(try #require(source.packageForCopy(of: id)))
        defer { PluginManager.removeSnapshot(snapshot) }
        try write(version: "2")
        try source.install(try await source.stage(package), grant: PluginGrant(permissions: [], sites: []), isEnabled: true)
        let staged = try await session.plugins(in: home.id).stage(snapshot)
        #expect(staged.manifest.version == "1" && staged.origin == origin)
        session.plugins(in: home.id).discard(staged)

        // Merge Persona Into… copies with the origin the install recorded, not the source Persona's folder.
        try await session.mergePersona(work.id, into: Persona.defaultID)
        let merged = try #require(session.plugins(in: Persona.defaultID).plugins.first { $0.manifest.id.rawValue == "org.example.copied" })
        #expect(merged.origin == origin && merged.manifest.version == "2")
    }

    /// A session with `names` added as Personas, in a temporary folder, and a script plugin package there with the manifest identifier `manifestID`.
    private func session(_ names: [String], manifestID: String) throws -> (BrowserSession, [Persona], URL, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchPluginCopyTests-\(UUID())")
        let package = directory.appendingPathComponent("Package")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try writePlugin(manifestID, version: "1", to: package)
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(registry: registry, userDataDirectory: directory, builtInPlugins: [], cefVersion: nil,
                                         sessionSeal: .fixture, pluginSecrets: .memory(), removeLiveFolderKeychainItems: {})
        return (session, names.map { session.addPersona(named: $0) }, directory, package)
    }

    private func writePlugin(_ manifestID: String, version: String, to package: URL) throws {
        let manifest = #"{"id":"ID","name":"Copied","version":"VERSION","apiVersion":1,"summary":"Fixture","background":"background.js"}"#
        try Data(manifest.replacingOccurrences(of: "ID", with: manifestID).replacingOccurrences(of: "VERSION", with: version).utf8).write(to: package.appendingPathComponent("plugin.json"))
        try Data().write(to: package.appendingPathComponent("background.js"))
    }

    /// The temporary folders of copies that hold a package folder named `name`.
    private func snapshotFolders(named name: String) -> [URL] {
        let temporary = FileManager.default.temporaryDirectory
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? []
        return entries.filter { $0.hasPrefix("ArchPluginCopy-") }.map { temporary.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(name).path) }
    }

    /// `copyPlugin` takes the files once: a source update while the copy installs in the first target leaves the next target with the version the copy started with. Its temporary folder is gone after the copy.
    @Test func everyTargetGetsTheVersionTheCopyTookAndTheTemporaryFolderGoes() async throws {
        let manifestID = "org.example.once-\(UUID().uuidString.lowercased())"
        let (session, personas, directory, package) = try session(["Work", "Home"], manifestID: manifestID)
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for persona in session.personas { session.plugins(in: persona.id).close() } }
        let source = session.plugins(in: Persona.defaultID)
        let id = try source.install(try await source.stage(package), grant: PluginGrant(permissions: [], sites: []), isEnabled: true)
        try writePlugin(manifestID, version: "2", to: package)
        let update = try await source.stage(package)
        // The update installs in the source as the first target gets its copy, before the next one stages.
        var updated = false
        let watch = session.plugins(in: personas[0].id).$plugins.dropFirst().sink { _ in
            guard !updated else { return }
            updated = true
            _ = try? source.install(update, grant: PluginGrant(permissions: [], sites: []), isEnabled: true)
        }
        defer { watch.cancel() }

        let result = await session.copyPlugin(id, from: Persona.defaultID, to: personas.map(\.id))
        #expect(result.installed == personas.map(\.id))
        #expect(updated && source.plugins.first { $0.id == id }?.manifest.version == "2")
        for persona in personas {
            #expect(session.plugins(in: persona.id).plugins.first { $0.manifest.id.rawValue == manifestID }?.manifest.version == "1")
        }
        #expect(snapshotFolders(named: id.rawValue).isEmpty)
    }

    /// Two copies to one Persona at once, as two sheets or onboarding with a sheet, install the plugin there once: the second finds it after staging and reports it skipped.
    @Test func twoCopiesToOnePersonaAtOnceInstallItOnce() async throws {
        let (session, personas, directory, package) = try session(["Work"], manifestID: "org.example.concurrent")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for persona in session.personas { session.plugins(in: persona.id).close() } }
        let source = session.plugins(in: Persona.defaultID)
        let id = try source.install(try await source.stage(package), grant: PluginGrant(permissions: [], sites: []), isEnabled: true)
        let work = personas[0].id

        async let first = session.copyPlugin(id, from: Persona.defaultID, to: [work])
        async let second = session.copyPlugin(id, from: Persona.defaultID, to: [work])
        let results = await [first, second]
        #expect(results.flatMap(\.installed) == [work] && results.flatMap(\.skipped) == [work] && results.allSatisfy(\.failed.isEmpty))
        #expect(session.plugins(in: work).plugins.count == 1)
        let staging = directory.appendingPathComponent("Plugins/\(work.uuidString)/Staging")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []).isEmpty)
    }

    /// Onboarding's Install in Every Persona (`copyStoreExtension(_:from:)`) installs a Web Store identifier's extension in every other Persona but the Agents Persona through `copyPlugin`, and skips one that has it.
    @Test func onboardingCopiesAStoreExtensionToTheOtherPersonas() async throws {
        let (session, personas, directory, _) = try session(["Work", "Home", "Agents"], manifestID: "org.example.unused")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for persona in session.personas { session.plugins(in: persona.id).close() } }
        session.agentOnlyPersonaID = personas[2].id
        let key = Data("store key".utf8)
        let storeID = WebExtensionManifest.extensionID(ofBytes: key)
        let manifest = #"{"manifest_version":3,"name":"Store","version":"1","key":"KEY"}"#.replacingOccurrences(of: "KEY", with: key.base64EncodedString())
        let folder = directory.appendingPathComponent("Extension")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(manifest.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        for persona in [Persona.defaultID, personas[1].id] {
            let plugins = session.plugins(in: persona)
            let staged = try await plugins.stage(folder)
            try plugins.install(staged, grant: PluginGrant(requestedBy: staged.manifest), isEnabled: true)
        }
        #expect(session.hasStoreExtension(storeID, in: Persona.defaultID))

        let result = await session.copyStoreExtension(storeID, from: Persona.defaultID)
        #expect(result.installed == [personas[0].id] && result.skipped == [personas[1].id] && result.failed.isEmpty)
        #expect(session.hasStoreExtension(storeID, in: personas[0].id) && !session.hasStoreExtension(storeID, in: personas[2].id))
    }
}
