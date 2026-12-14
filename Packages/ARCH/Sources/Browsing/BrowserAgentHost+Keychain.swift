// The keychain tools' browser side (docs/agents.md, Tools ▸ Settings): Arch's keychain items, read and written through the stores that keep them, as Settings does. Provider keys go through the AI settings store, plugin secrets (secret settings and the secrets a plugin keeps itself) through each Persona's plugin manager, and the seal keys of the sealed files and of the session's page state through their own reads, which never make a key and have no call that changes one.
// The tool service decides each change by the session's mode and limits plugin secrets to the Personas the session's tab range reaches.
import Agent
import CryptoKit
import Foundation
import Plugins
import AI

extension BrowserAgentHost: AgentKeychainHost {
    /// The sealed files whose keys the Keychain keeps, with their items' service, account, and label, as `AgentService` and `HookStore` make their stores.
    private static let sealItems: [(file: String, service: String, account: String, label: String)] = [
        ("agent.json", "xyz.taeyoon.arch.agent", "agent.json seal", "Arch agent settings seal"),
        ("hooks.json", "xyz.taeyoon.arch.hooks", "hooks.json seal", "Arch hooks seal"),
    ]

    public func keychainItems(inPersonas personaIDs: [UUID]) async -> [AgentKeychainItem] {
        var items: [AgentKeychainItem] = AIService.shared.settings.providers.compactMap { provider in
            guard case .http(let http) = provider.kind else { return nil }
            return AgentKeychainItem(id: "ai/\(provider.id.rawValue)", kind: "aiProviderKey", name: provider.name,
                                     detail: "The API key of the AI provider \(provider.name).", isSet: http.hasKey, isWritable: true)
        }
        for personaID in personaIDs {
            guard let persona = session.personas.first(where: { $0.id == personaID }) else { continue }
            // The Keychain gives the stored secrets of every plugin, installed or not. A loaded Persona's manager gives the declared ones; one whose plugins have not loaded reads its manifests from disk, so that listing loads no plugin.
            let stored = (try? await PluginManager.storedSecrets(ofPersona: personaID, in: session.pluginSecrets)) ?? []
            let declared: [PluginDeclaredSecret]
            var names: [String: String] = [:]
            if let plugins = session.loadedPlugins(in: personaID) {
                declared = plugins.plugins.flatMap { plugin in
                    plugin.manifest.contributions.settings.filter { $0.kind == .secret }.map {
                        PluginDeclaredSecret(pluginID: plugin.id.rawValue, pluginName: plugin.manifest.name, key: $0.key, title: $0.title)
                    }
                }
                for plugin in plugins.plugins { names[plugin.id.rawValue] = plugin.manifest.name }
            } else {
                declared = PluginManager.declaredSecrets(ofPersona: personaID, in: session.userDataDirectory, builtIns: session.builtInPlugins)
            }
            items += Self.pluginSecretItems(personaID: personaID, personaName: persona.name, declared: declared, stored: stored, names: names)
        }
        items += Self.sealItems.map { item in
            AgentKeychainItem(id: "seal/\(item.file)", kind: "sealKey", name: item.label,
                              detail: "The key that seals \(item.file); Arch makes it and changes it only as it writes the file.", isSet: nil, isWritable: false)
        }
        items.append(AgentKeychainItem(id: Self.sessionSealID, kind: "sealKey", name: "Arch session page state",
                                       detail: "The key that seals the pages' state in session.json; Arch makes it at the first save.", isSet: nil, isWritable: false))
        return items
    }

    public func readKeychainItem(_ id: String) async -> Result<String?, AgentSettingRefusal> {
        do {
            switch try item(id) {
            case .provider(let provider):
                return .success(try await AIService.shared.settings.key(for: provider))
            case .pluginSecret(let plugins, let plugin, let key):
                return .success(try await plugins.secret(forKey: key, for: plugin))
            case .unloadedPluginSecret(let personaID, let pluginID, let key):
                return .success(try await PluginManager.storedSecret(forKey: key, plugin: pluginID, persona: personaID, in: session.pluginSecrets))
            case .sessionSeal:
                guard let key = try await SessionStateKeychain.existingKey() else { return .success(nil) }
                return .success(key.withUnsafeBytes { Data($0) }.base64EncodedString())
            case .seal(let service, let account, let label):
                guard let sealKey = try await AgentKeychainSealKey(service: service, account: account, label: label).key() else { return .success(nil) }
                let bytes = sealKey.key.withUnsafeBytes { Data($0) }
                return .success("\(bytes.base64EncodedString()) (generation \(sealKey.generation))")
            }
        } catch let refusal as AgentSettingRefusal {
            return .failure(refusal)
        } catch {
            return .failure(AgentSettingRefusal(error.localizedDescription))
        }
    }

    public func writeKeychainItem(_ id: String, value: String) async -> Result<Void, AgentSettingRefusal> {
        await change(id, to: value.isEmpty ? nil : value)
    }

    public func deleteKeychainItem(_ id: String) async -> Result<Void, AgentSettingRefusal> {
        await change(id, to: nil)
    }

    /// Writes or, for nil, deletes the item as Settings does: a provider's key through Settings ▸ AI's calls, which keep the provider's `hasKey` in step, and a plugin's secret through the call Settings ▸ Extensions' secret field makes.
    private func change(_ id: String, to value: String?) async -> Result<Void, AgentSettingRefusal> {
        do {
            switch try item(id) {
            case .provider(let provider):
                if let value { try await AIService.shared.settings.setKey(value, for: provider) } else { try await AIService.shared.settings.removeKey(for: provider) }
            case .pluginSecret(let plugins, let plugin, let key):
                try await plugins.setSecret(value, forKey: key, for: plugin)
            case .unloadedPluginSecret(let personaID, let pluginID, let key):
                // The Persona's plugins may have loaded since; a loaded, installed plugin hears of the change through its manager.
                if case .pluginSecret(let plugins, let plugin, _) = pluginSecretRef(personaID, pluginID, key) {
                    try await plugins.setSecret(value, forKey: key, for: plugin)
                } else {
                    try await PluginManager.setStoredSecret(value, forKey: key, plugin: pluginID, persona: personaID, in: session.pluginSecrets)
                }
            case .seal, .sessionSeal:
                throw AgentSettingRefusal("Arch makes the seal keys itself and has no call that changes them.")
            }
            return .success(())
        } catch let refusal as AgentSettingRefusal {
            return .failure(refusal)
        } catch {
            return .failure(AgentSettingRefusal(error.localizedDescription))
        }
    }

    private enum KeychainItemRef {
        case provider(AIProviderID)
        case pluginSecret(PluginManager, PluginID, String)
        /// A secret the Keychain alone serves: of a Persona whose plugins have not loaded, or of a plugin not installed.
        case unloadedPluginSecret(UUID, String, String)
        case seal(service: String, account: String, label: String)
        case sessionSeal
    }

    static let sessionSealID = "seal/session.json"

    /// A Persona's plugin secrets: each declared secret setting, set or not, then each other secret the Keychain keeps, whether its plugin is installed or not. Both a loaded Persona and one whose plugins have not loaded list through here.
    static func pluginSecretItems(personaID: UUID, personaName: String, declared: [PluginDeclaredSecret], stored: [(pluginID: String, key: String)], names: [String: String]) -> [AgentKeychainItem] {
        var names = names
        for secret in declared where names[secret.pluginID] == nil { names[secret.pluginID] = secret.pluginName }
        let storedIDs = Set(stored.map { pluginItemID(personaID, $0.pluginID, $0.key) })
        var items = declared.map { secret in
            AgentKeychainItem(id: pluginItemID(personaID, secret.pluginID, secret.key), kind: "pluginSecret", name: "\(secret.pluginName): \(secret.title)",
                              detail: "A secret setting of the plugin \(secret.pluginName) in the Persona \(personaName).",
                              personaID: personaID, isSet: storedIDs.contains(pluginItemID(personaID, secret.pluginID, secret.key)), isWritable: true)
        }
        let declaredIDs = Set(items.map(\.id))
        for (pluginID, key) in stored where !declaredIDs.contains(pluginItemID(personaID, pluginID, key)) {
            let name = names[pluginID] ?? pluginID
            items.append(AgentKeychainItem(id: pluginItemID(personaID, pluginID, key), kind: "pluginStoredSecret", name: "\(name): \(key)",
                                           detail: names[pluginID] == nil ? "A secret that the plugin \(pluginID), not installed in the Persona \(personaName), left in the Keychain."
                                               : "A secret the plugin \(name) keeps itself in the Persona \(personaName).",
                                           personaID: personaID, isSet: true, isWritable: true))
        }
        return items
    }

    static func pluginItemID(_ personaID: UUID, _ pluginID: String, _ key: String) -> String {
        "plugin/\(personaID.uuidString)/\(pluginID)/\(key)"
    }

    /// The Persona, plugin, and key a plugin secret's ID names. A plugin ID holds no slash; a key a plugin keeps itself may.
    static func pluginItemParts(_ id: String) -> (personaID: UUID, pluginID: String, key: String)? {
        guard id.hasPrefix("plugin/") else { return nil }
        let parts = id.dropFirst("plugin/".count).split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let personaID = UUID(uuidString: String(parts[0])), !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        return (personaID, String(parts[1]), String(parts[2]))
    }

    /// The installed plugin's manager when the Persona's plugins have loaded, so that a running plugin hears of a change, and otherwise the Keychain alone: for a Persona whose plugins have not loaded, and for a secret that a plugin no longer installed left.
    private func pluginSecretRef(_ personaID: UUID, _ pluginID: String, _ key: String) -> KeychainItemRef {
        guard let plugins = session.loadedPlugins(in: personaID), let plugin = plugins.plugins.first(where: { $0.id.rawValue == pluginID }) else {
            return .unloadedPluginSecret(personaID, pluginID, key)
        }
        return .pluginSecret(plugins, plugin.id, key)
    }

    /// The store and key an item's ID names: `ai/<provider id>`, `plugin/<persona id>/<plugin id>/<setting key>`, or `seal/<file>`.
    private func item(_ id: String) throws -> KeychainItemRef {
        if id.hasPrefix("ai/") {
            let raw = String(id.dropFirst("ai/".count))
            guard let provider = AIService.shared.settings.providers.first(where: { $0.id.rawValue == raw }), case .http = provider.kind else {
                throw AgentSettingRefusal("No AI provider \(raw) keeps a key.")
            }
            return .provider(provider.id)
        }
        if id.hasPrefix("plugin/") {
            guard let (personaID, pluginID, key) = Self.pluginItemParts(id), session.personas.contains(where: { $0.id == personaID }) else {
                throw AgentSettingRefusal("No plugin secret \(id).")
            }
            return pluginSecretRef(personaID, pluginID, key)
        }
        if id == Self.sessionSealID { return .sessionSeal }
        if id.hasPrefix("seal/"), let item = Self.sealItems.first(where: { "seal/\($0.file)" == id }) {
            return .seal(service: item.service, account: item.account, label: item.label)
        }
        throw AgentSettingRefusal("No keychain item \(id).")
    }
}
