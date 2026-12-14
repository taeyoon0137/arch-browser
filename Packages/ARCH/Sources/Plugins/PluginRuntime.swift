// The runtimes the app supplies for installed plugins of kinds that the manager does not run itself, such as web extensions, which the `Extensions` module runs. The manager runs built-in and script plugins itself.
import ARCHEngine
import Foundation
import UniformTypeIdentifiers

/// What one engine's runtime found when it checked a package, without running any of it.
public enum PluginEngineCheck: Hashable, Sendable {
    case runs
    /// With why, as a sentence that names the engine, such as `WebKit cannot run this extension: …`.
    case refused(String)
}

/// Runs the installed plugins of one kind in one Persona. The manager reads the packages of the kind through it, tells it the installed plugins and which of them are enabled, so that it runs what an enabled plugin runs without being asked, such as a web extension's content scripts, and makes the plugins' instances through it.
@MainActor
public protocol PluginRuntime: AnyObject, Sendable {
    nonisolated var kind: PluginKind { get }
    /// The file at the top of a package of the kind, such as `manifest.json`, by which staging tells a package's kind.
    nonisolated var manifestFileName: String { get }
    /// Reads the manifest of the package folder at `root`, which came from the folder or archive at `source`; for a Web Store package, whose manifest carries its `.crx` file's key, `source` is `root`. Reads without running any of it. Called off the main thread. Throws `PluginError.invalidPackage` for a package that Arch cannot install.
    nonisolated func manifest(forPackageAt root: URL, source: URL) throws -> PluginManifest
    /// Why plugins of the kind cannot run on this Mac, as Settings says it, or nil while they can. The manager leaves out their contributions meanwhile.
    var unavailability: String? { get }
    /// The engines that run plugins of the kind on this Mac now, each with the version of its runtime, which the manager records with each answer. Empty for kinds that Arch runs alike on every engine.
    var engines: [EngineKind: String] { get }
    /// Checks the package folder at `root` in each engine of `engines`, without running any of it. The manager calls it at staging, for the package and for the installed plugin it could update.
    func check(packageAt root: URL) async -> [EngineKind: PluginEngineCheck]
    /// Set by the manager, which records each answer with the engine's version: engines checked an installed plugin's package, on or off, where it had no current answer, or an enabled plugin's that no engine ran by its current answers.
    var onCheck: ((PluginID, [EngineKind: PluginEngineCheck]) -> Void)? { get set }
    /// Set by the manager: a plugin's package that the engine's check passed failed to start there, with why as a sentence. The manager keeps the failure for the run and switches the plugin off once it has failed on every engine it ran on.
    var onEngineFailure: ((PluginID, EngineKind, String) -> Void)? { get set }
    /// Set by the manager, which reads each plugin's current answers and the kind's unavailability again: `engines` lost an engine, as one whose profile did not start for the Persona.
    var onEnginesChange: (() -> Void)? { get set }
    /// Set by the manager before it first lists the plugins: a file of the runtime's own in the Persona's folder, `<kind>.json`, for what the runtime must keep across launches beside `plugins.json`, such as the removals that an engine has not had yet. No plugin identifier can name it, and it goes with the folder when the user deletes the Persona.
    var runtimeFile: URL? { get set }
    /// The installed plugins of the kind, on or off, each time they change; none while `unavailability` says why the kind cannot run. The runtime runs the enabled ones.
    func run(_ installed: [InstalledPlugin])
    /// A new instance of an enabled plugin of the kind, which the manager starts at the plugin's first command, panel, or page script value.
    func makePlugin(_ installed: InstalledPlugin) -> any Plugin
    /// Deletes what the runtime keeps of a plugin the user removes, such as a web extension's storage in the engines, except in an engine where the other version of its pair runs under the same engine identifier. An engine that does not run in this launch deletes it in a later one.
    func remove(_ installed: InstalledPlugin)
    /// The types the open panel accepts for a package of the kind that `engine` runs, for Install Package for <Engine>….
    func packageTypes(for engine: EngineKind) -> [UTType]
    /// Receives the plugins the user allows in private windows opened from the Persona (Settings ▸ Extensions ▸ Allow in Private Windows). The Persona's manager calls this before each `run(_:)` and whenever the choice changes; a private window's copy never calls it. A runtime whose engine runs plugins in private windows from the Persona's own profile, as Chromium runs web extensions, allows them there.
    func allowPrivateWindows(_ plugins: Set<PluginID>)
}

public extension PluginRuntime {
    /// A runtime that runs separate copies in private windows, started by the private window's manager, has nothing to change in the Persona.
    func allowPrivateWindows(_ plugins: Set<PluginID>) {}
}
