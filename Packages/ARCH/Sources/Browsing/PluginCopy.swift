// Installs one Persona's installed plugin or web extension in other Personas from the same files, for a review's Also Install In and for Install in Other Personas… in Settings ▸ Extensions (`docs/web-store.md`, Several Personas).
import ARCHEngine
import Foundation
import Plugins

/// What installing a plugin in other Personas did in each: installed, skipped since the Persona has a plugin of its identifier, or failed with the reason.
public struct PluginCopyResult: Equatable, Sendable {
    public var installed: [Persona.ID] = []
    public var skipped: [Persona.ID] = []
    public var failed: [Failure] = []

    public struct Failure: Equatable, Sendable {
        public let persona: Persona.ID
        public let reason: String
    }

    public init() {}
}

/// A Web Store install that a browser import asks for: the store sheet in `persona`, whose review names it with `space`, with `alsoIn` checked under Also Install In, so that an extension that goes to several Personas has one review.
public struct WebStoreInstall: Equatable, Sendable {
    public let storeID: String
    public let persona: Persona.ID
    public let space: Space.ID?
    public let alsoIn: [Persona.ID]

    public init(storeID: String, persona: Persona.ID, space: Space.ID?, alsoIn: [Persona.ID] = []) {
        self.storeID = storeID
        self.persona = persona
        self.space = space
        self.alsoIn = alsoIn
    }
}

extension BrowserSession {
    /// The Personas a plugin of `source` can also install in when the user checks them: every other Persona, the Agents Persona among them. Paths that choose Personas on their own, as All Personas, onboarding, and a browser import, leave the Agents Persona out, as sync does (`docs/sync.md`), since agents' work stays apart.
    public func pluginInstallTargets(besides source: Persona.ID) -> [Persona] {
        personas.filter { $0.id != source }
    }

    /// Whether `id` is the Agents Persona, which paths that choose Personas on their own leave out.
    public func isAgentsPersona(_ id: Persona.ID) -> Bool {
        id == agentOnlyPersonaID
    }

    /// Whether the Persona has a plugin with the manifest identifier `manifestID`, which a copy would update rather than add, so it skips that Persona.
    public func hasPlugin(withManifestID manifestID: String, in persona: Persona.ID) -> Bool {
        plugins(in: persona).plugins.contains { $0.manifest.id.rawValue == manifestID || $0.id.rawValue == manifestID }
    }

    /// Installs the plugin `id` of `source` in each of `targets`, in order, from the files installed in `source`, with its grant and its on or off choice there, so that the user approves it once. The files, grants, and choice are taken once, before the first install, so every target gets the same version even if `source` updates the plugin meanwhile. A pair installs both versions, each with its own grant. Only the package goes: settings, storage, and secrets stay in `source`, since each Persona keeps its own. A target that is `source` or is gone is left out; one with a plugin of the identifier, checked again just before its install, is skipped, so two copies to one Persona at once install it once; one whose install throws fails with the reason, and every target fails with it when the files cannot be taken, as for a plugin that AI wrote.
    public func copyPlugin(_ id: PluginID, from source: Persona.ID, to targets: [Persona.ID]) async -> PluginCopyResult {
        var result = PluginCopyResult()
        let from = plugins(in: source)
        let targets = targets.filter { $0 != source }
        guard !targets.isEmpty else { return result }
        guard let plugin = from.leadVersion(of: id) ?? from.plugins.first(where: { $0.id == id }) else {
            result.failed = targets.map { .init(persona: $0, reason: localized("The plugin is no longer installed in its Persona.")) }
            return result
        }
        let versions = [plugin] + from.plugins.filter { $0.id == plugin.counterpart }
        let manifestIDs = versions.map(\.manifest.id.rawValue)
        let snapshot: Snapshot
        do {
            snapshot = try await Snapshot(versions, of: from)
        } catch {
            result.failed = targets.map { .init(persona: $0, reason: error.localizedDescription) }
            return withoutDeletedPersonas(result)
        }
        defer { snapshot.remove() }
        for target in targets {
            // Each install awaits, so a Persona deleted meanwhile is left out.
            guard personas.contains(where: { $0.id == target }) else { continue }
            let manager = plugins(in: target)
            func skipCopy() -> Bool {
                guard !manager.isClosed, personas.contains(where: { $0.id == target }) else { return true }
                return manager.plugins.contains { manifestIDs.contains($0.manifest.id.rawValue) || manifestIDs.contains($0.id.rawValue) }
            }
            if skipCopy() {
                result.skipped.append(target)
                continue
            }
            do {
                if try await snapshot.install(into: manager, unless: skipCopy) {
                    result.installed.append(target)
                } else {
                    result.skipped.append(target)
                }
            } catch {
                result.failed.append(.init(persona: target, reason: error.localizedDescription))
            }
        }
        return withoutDeletedPersonas(result)
    }

    /// The files, grants, and on or off choice of one plugin or a pair, taken once in a temporary folder for every target of a copy.
    @MainActor private struct Snapshot {
        let grants: [PluginGrant]
        let isEnabled: Bool
        let package: PluginPackageCopy?
        let pair: PluginPairCopy?

        init(_ versions: [InstalledPlugin], of from: PluginManager) async throws {
            grants = versions.map(\.grant)
            isEnabled = versions[0].isEnabled
            if versions.count == 2 {
                guard let copy = from.pairForCopy(of: versions[0].id) else { throw PluginError.invalidPackage(BrowserSession.notCopyable) }
                pair = try await from.snapshot(copy)
                package = nil
            } else {
                guard let copy = from.packageForCopy(of: versions[0].id) else { throw PluginError.invalidPackage(BrowserSession.notCopyable) }
                package = try await from.snapshot(copy)
                pair = nil
            }
        }

        func remove() {
            if let package { PluginManager.removeSnapshot(package) }
            if let pair { PluginManager.removeSnapshot(pair) }
        }

        /// Installs the files in `into` with their origin and proof, unless `isPresent` says after staging that another copy installed the plugin meanwhile; then returns false.
        func install(into: PluginManager, unless isPresent: () -> Bool) async throws -> Bool {
            if let pair { return try await into.installCopy(pair, grants: grants, isEnabled: isEnabled, unless: isPresent) }
            guard let package else { return false }
            return try await into.installCopy(package, grant: grants[0], isEnabled: isEnabled, unless: isPresent)
        }
    }

    /// The Personas besides `source` that a package for `engine` can join, whose other package has the manifest identifier `manifestID`: those with a web extension plugin of that identifier that has no package for another engine yet and that the other engine runs, as a join requires, so that no Persona whose join would fail is offered.
    public func pluginPackageTargets(manifestID: String, engine: EngineKind, besides source: Persona.ID) -> [Persona] {
        guard let other = EngineKind.allCases.first(where: { $0 != engine }) else { return [] }
        return personas.filter { persona in
            persona.id != source && plugins(in: persona.id).plugins.contains {
                $0.manifest.id.rawValue == manifestID && $0.counterpart == nil && $0.kind == .webExtension && $0.engineChecks[other] == true
            }
        }
    }

    /// Joins the engine package `id` of a pair in `source` to the same plugin in each of `targets`, with its grant there, as Install Package for \<Engine>… would, so a plugin installed in several Personas gets its package for each engine in all of them. The files are taken once. A target without the plugin alone is skipped; one whose join is refused, as for an engine that does not run the package, fails with the reason.
    public func copyPluginPackage(_ id: PluginID, from source: Persona.ID, to targets: [Persona.ID]) async -> PluginCopyResult {
        var result = PluginCopyResult()
        let from = plugins(in: source)
        let targets = targets.filter { $0 != source }
        guard !targets.isEmpty else { return result }
        guard let package = from.plugins.first(where: { $0.id == id }), let engine = package.pairEngine,
              let other = from.plugins.first(where: { $0.id == package.counterpart }), let copy = from.enginePackageForCopy(of: id) else {
            result.failed = targets.map { .init(persona: $0, reason: localized("The plugin is no longer installed in its Persona.")) }
            return result
        }
        let snapshot: PluginPackageCopy
        do {
            snapshot = try await from.snapshot(copy)
        } catch {
            result.failed = targets.map { .init(persona: $0, reason: error.localizedDescription) }
            return withoutDeletedPersonas(result)
        }
        defer { PluginManager.removeSnapshot(snapshot) }
        for target in targets where personas.contains(where: { $0.id == target }) {
            do {
                if try await plugins(in: target).joinCopy(snapshot, toManifestID: other.manifest.id.rawValue, for: engine, grant: package.grant) {
                    result.installed.append(target)
                } else {
                    result.skipped.append(target)
                }
            } catch {
                result.failed.append(.init(persona: target, reason: error.localizedDescription))
            }
        }
        return withoutDeletedPersonas(result)
    }

    /// The result without the Personas deleted while the copies ran, which it could no longer name.
    private func withoutDeletedPersonas(_ result: PluginCopyResult) -> PluginCopyResult {
        let ids = Set(personas.map(\.id))
        var result = result
        result.installed.removeAll { !ids.contains($0) }
        result.skipped.removeAll { !ids.contains($0) }
        result.failed.removeAll { !ids.contains($0.persona) }
        return result
    }

    fileprivate static var notCopyable: String {
        localized("Arch cannot install this plugin in another Persona from its files. Install it there from its source.")
    }
}
