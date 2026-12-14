// A plugin folder that an in-app agent wrote and installs with install_plugin (docs/agents.md, Plugins from agents), once the session's mode allows it: Arch stages it as Settings ▸ Extensions stages a chosen folder, checks it the same way, grants what a new plugin's review offers at first, or what an update of the installed plugin keeps, and installs it enabled.
import Foundation

extension PluginManager {
    /// Installs and enables the package in `folder`; the identifier of the installed plugin, or the reason Arch refused it, such as a manifest field it does not accept. A refused package leaves nothing staged.
    public func installFromAgent(_ folder: URL) async throws -> PluginID {
        let package = try await stage(folder)
        let installed = package.updates.flatMap { id in plugins.first { $0.id == id } }
        let grant = installed.map { PluginGrant(updating: $0, to: package.manifest) } ?? PluginGrant(offeredBy: package.manifest, kind: package.kind)
        do {
            return try install(package, grant: grant, isEnabled: true)
        } catch {
            discard(package)
            throw error
        }
    }
}
