// Plugin secrets in the login keychain: one generic password item per key, with the service `xyz.taeyoon.arch.plugin.<plugin id>` and the account `<persona id>/<key>`, so that each Persona keeps its own secrets for a plugin, with no count or size cap. Secret settings and the secrets a plugin keeps itself share the items.
import AI
import Foundation
import Security

/// Where plugin secrets live. The manager's tests use an in-memory store, so they never touch the Keychain. `ScopedPluginSecrets` reads and writes secrets on a queue of its own.
protocol PluginSecretStore: AnyObject, Sendable {
    func secret(service: String, account: String) throws -> String?
    /// nil deletes the item.
    func setSecret(_ secret: String?, service: String, account: String) throws
    /// Whether the item exists. It does not read the secret, which can make macOS ask for the keychain password.
    func containsSecret(service: String, account: String) throws -> Bool
    /// How many of the service's items have accounts that start with `accountPrefix`. It reads only the items' attributes.
    func secretCount(service: String, accountPrefix: String) throws -> Int
    /// The accounts of the service's items that start with `accountPrefix`. It reads only the items' attributes.
    func secretAccounts(service: String, accountPrefix: String) throws -> [String]
    /// Deletes the items whose accounts start with `accountPrefix`: the service's, or for nil those of every plugin. It reads only the items' attributes.
    func removeSecrets(service: String?, accountPrefix: String) throws
}

/// The generic password items under `PluginKeychain`: the login keychain in the app, memory in the tests, so that the tests never show a keychain prompt or touch the user's items.
protocol PluginKeychainItems: AnyObject, Sendable {
    func data(service: String, account: String) throws -> Data?
    func contains(service: String, account: String) throws -> Bool
    /// nil deletes the item. `label` names a new item.
    func setData(_ data: Data?, service: String, account: String, label: String) throws
    /// The service and account of each item, or of the service's items. It reads only the items' attributes.
    func list(service: String?) throws -> [(service: String, account: String)]
}

/// Plugin secrets, with the item logic shared by the app and the tests over `PluginKeychainItems`.
final class PluginKeychain: PluginSecretStore, @unchecked Sendable {
    /// The start of the services of plugin secrets in earlier builds, from which `PluginIdentifierMigration` moves the items. The tests give their own.
    let previousServicePrefix: String
    let backing: any PluginKeychainItems

    init(previousServicePrefix: String = PluginKeychain.previousServicePrefix, backing: any PluginKeychainItems = LoginKeychainItems()) {
        self.previousServicePrefix = previousServicePrefix
        self.backing = backing
    }

    func secret(service: String, account: String) throws -> String? {
        try backing.data(service: service, account: account).map { String(decoding: $0, as: UTF8.self) }
    }

    func setSecret(_ secret: String?, service: String, account: String) throws {
        try backing.setData(secret.map { Data($0.utf8) }, service: service, account: account, label: "Arch plugin \(service.dropFirst(Self.servicePrefix.count)): \(account)")
    }

    func containsSecret(service: String, account: String) throws -> Bool {
        try backing.contains(service: service, account: account)
    }

    func secretCount(service: String, accountPrefix: String) throws -> Int {
        try secretAccounts(service: service, accountPrefix: accountPrefix).count
    }

    func secretAccounts(service: String, accountPrefix: String) throws -> [String] {
        try backing.list(service: service).map(\.account).filter { $0.hasPrefix(accountPrefix) }
    }

    /// Items under `previousServicePrefix` that the migration has not moved yet, as when the user refused the keychain prompt, count by the service they move to, so that they go with their plugin or Persona rather than come back under the new service at a later launch.
    /// For one plugin's service it lists only that service and the previous services that move to it, a few quick attribute queries, rather than every item of the login keychain; only a Persona's removal, for every plugin, lists them all.
    func removeSecrets(service: String?, accountPrefix: String) throws {
        let listed = try service.map { service in try ([service] + previousServices(movingTo: service)).flatMap { try backing.list(service: $0) } } ?? items(withServicePrefix: "")
        for item in listed where item.account.hasPrefix(accountPrefix) {
            let current = item.service.hasPrefix(previousServicePrefix)
                ? PluginIdentifierMigration.movedService(item.service, from: previousServicePrefix, to: Self.servicePrefix) : item.service
            guard current.hasPrefix(Self.servicePrefix), service.map({ current == $0 }) ?? true else { continue }
            try setSecret(nil, service: item.service, account: item.account)
        }
    }

    /// The services under `previousServicePrefix` whose items `PluginIdentifierMigration` moves to `service`: the plugin's identifier as it is, and as it was before a renamed prefix.
    private func previousServices(movingTo service: String) -> [String] {
        guard service.hasPrefix(Self.servicePrefix) else { return [] }
        let id = String(service.dropFirst(Self.servicePrefix.count))
        let renamed = PluginIdentifierMigration.renamedPrefixes.filter { id.hasPrefix($0.current) }.map { $0.previous + id.dropFirst($0.current.count) }
        var services: [String] = []
        for candidate in [id] + renamed where !services.contains(previousServicePrefix + candidate) {
            services.append(previousServicePrefix + candidate)
        }
        return services
    }

    /// The service and account of each item whose service starts with `prefix`. It reads only the items' attributes.
    func items(withServicePrefix prefix: String) throws -> [(service: String, account: String)] {
        try backing.list(service: nil).filter { $0.service.hasPrefix(prefix) }
    }

    static let servicePrefix = "xyz.taeyoon.arch.plugin."
    /// The start of the services of plugin secrets in builds before `servicePrefix`, which the plugin identifier of those builds follows.
    static let previousServicePrefix = "local.arch.browser.plugin."
}

/// Where the plugin secrets of a session live, for the modules that make plugin managers: the login keychain in the app, memory in the tests, so that the tests never read, list, write, or delete the user's keychain items.
public struct PluginSecretsLocation: Sendable {
    let keychain: PluginKeychain

    init(_ keychain: PluginKeychain) {
        self.keychain = keychain
    }

    /// The app's place.
    public static var loginKeychain: Self { Self(PluginKeychain()) }

    /// A new, empty place in memory, for the tests.
    public static func memory() -> Self { Self(PluginKeychain(backing: MemoryPluginKeychainItems())) }
}

/// Generic password items in memory, kept until the process ends.
final class MemoryPluginKeychainItems: PluginKeychainItems, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: [String: Data]] = [:]

    func data(service: String, account: String) throws -> Data? {
        lock.withLock { items[service]?[account] }
    }

    func contains(service: String, account: String) throws -> Bool {
        lock.withLock { items[service]?[account] != nil }
    }

    func setData(_ data: Data?, service: String, account: String, label: String) throws {
        lock.withLock { items[service, default: [:]][account] = data }
    }

    func list(service: String?) throws -> [(service: String, account: String)] {
        lock.withLock {
            items.filter { service == nil || $0.key == service }.flatMap { entry in entry.value.keys.map { (entry.key, $0) } }
        }
    }
}

/// Accessible when unlocked, not synchronizable, in the login keychain, as the AI module keeps provider keys.
final class LoginKeychainItems: PluginKeychainItems {
    func data(service: String, account: String) throws -> Data? {
        LoginKeychainGuard.check("LoginKeychainItems")
        var query = Self.query(service: service, account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess: return result as? Data
        case errSecItemNotFound: return nil
        default: throw PluginKeychainError(status: status)
        }
    }

    func setData(_ data: Data?, service: String, account: String, label: String) throws {
        LoginKeychainGuard.check("LoginKeychainItems")
        let query = Self.query(service: service, account: account)
        guard let data else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw PluginKeychainError(status: status) }
            return
        }
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = label
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw PluginKeychainError(status: status) }
    }

    func contains(service: String, account: String) throws -> Bool {
        LoginKeychainGuard.check("LoginKeychainItems")
        var query = Self.query(service: service, account: account)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        switch status {
        case errSecSuccess: return true
        case errSecItemNotFound: return false
        default: throw PluginKeychainError(status: status)
        }
    }

    func list(service: String?) throws -> [(service: String, account: String)] {
        LoginKeychainGuard.check("LoginKeychainItems")
        var query = Self.query(service: service, account: nil)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status != errSecItemNotFound else { return [] }
        guard status == errSecSuccess else { throw PluginKeychainError(status: status) }
        return (result as? [[String: Any]] ?? []).compactMap { item in
            guard let service = item[kSecAttrService as String] as? String,
                  let account = item[kSecAttrAccount as String] as? String else { return nil }
            return (service, account)
        }
    }

    /// The service's item for `account`, or all of its items for nil, and the items of every service for a nil service.
    private static func query(service: String?, account: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrSynchronizable as String: false,
        ]
        query[kSecAttrService as String] = service
        query[kSecAttrAccount as String] = account
        return query
    }
}

/// One plugin's secrets in one Persona, without a count or size cap. Those of a plugin instance's context only read once the instance stops, and writes throw `PluginError.stopped`.
@MainActor
final class ScopedPluginSecrets: PluginSecrets {
    private let store: any PluginSecretStore
    private let service: String
    private let personaID: PersonaID
    private var hasEnded = false
    /// For a private window's copy of the plugin: the secrets it wrote, which stay in memory and stand over the Keychain's.
    private let overlay: PluginSecretOverlay?

    init(store: any PluginSecretStore, pluginID: PluginID, personaID: PersonaID, overlay: PluginSecretOverlay? = nil) {
        self.store = store
        service = PluginKeychain.servicePrefix + pluginID.rawValue
        self.personaID = personaID
        self.overlay = overlay
    }

    /// Called when the instance whose context holds the secrets stops.
    func end() {
        hasEnded = true
    }

    /// Runs the Keychain calls that read or write a secret, one at a time, off the main thread: a call can wait while macOS asks for the login keychain password, as after an ad hoc signed build changed its signature, and the windows stay responsive meanwhile, as for the AI module's keys.
    nonisolated static let keychainQueue = DispatchQueue(label: "xyz.taeyoon.arch.plugin.keychain")

    func secret(forKey key: String) async throws -> String? {
        if let overlay, let written = overlay.secrets[key] { return written }
        let (store, service, account) = (store, service, account(key))
        return try await Self.onKeychainQueue { try store.secret(service: service, account: account) }
    }

    /// Throws `PluginError.stopped` once the instance stops, and what the Keychain throws.
    func setSecret(_ secret: String?, forKey key: String) async throws {
        guard !hasEnded else { throw PluginError.stopped }
        if let overlay {
            overlay.secrets[key] = .some(secret)
            return
        }
        let (store, service, account) = (store, service, account(key))
        try await Self.onKeychainQueue {
            try store.setSecret(secret, service: service, account: account)
        }
    }

    nonisolated static func onKeychainQueue<Value: Sendable>(_ body: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            keychainQueue.async { continuation.resume(with: Result(catching: body)) }
        }
    }

    /// The keys of every secret of the plugin in the Persona, the ones its settings declare and the ones it keeps itself. It reads only the items' attributes.
    func keys() throws -> [String] {
        let prefix = Self.accountPrefix(of: personaID)
        return try store.secretAccounts(service: service, accountPrefix: prefix).map { String($0.dropFirst(prefix.count)) }.sorted()
    }

    func containsSecret(forKey key: String) throws -> Bool {
        try store.containsSecret(service: service, account: account(key))
    }

    /// Deletes every secret of the plugin in the Persona, when the user removes the plugin.
    func removeAll() throws {
        try store.removeSecrets(service: service, accountPrefix: Self.accountPrefix(of: personaID))
    }

    /// The start of the accounts of every secret in the Persona.
    nonisolated static func accountPrefix(of personaID: PersonaID) -> String {
        personaID.uuidString + "/"
    }

    private func account(_ key: String) -> String {
        Self.accountPrefix(of: personaID) + key
    }
}

/// The secrets a private window's copy of one plugin wrote, by key, nil for one it deleted, which last while the window's session does and never reach the Keychain.
@MainActor
final class PluginSecretOverlay {
    var secrets: [String: String?] = [:]
}

/// A Keychain failure, described by the system's message for its status. It never contains the secret.
struct PluginKeychainError: LocalizedError {
    var status: OSStatus

    var errorDescription: String? {
        (SecCopyErrorMessageString(status, nil) as String?) ?? localized("Keychain error \(status).")
    }
}

extension PluginManager {
    /// The plugin and key of each secret the Keychain keeps in the Persona, for a Persona whose plugins have not loaded, so that listing them loads no manager. It reads only the items' attributes, on the secrets' Keychain queue.
    nonisolated public static func storedSecrets(ofPersona persona: PersonaID, in secrets: PluginSecretsLocation = .loginKeychain) async throws -> [(pluginID: String, key: String)] {
        let prefix = ScopedPluginSecrets.accountPrefix(of: persona)
        let keychain = secrets.keychain
        return try await ScopedPluginSecrets.onKeychainQueue {
            try keychain.items(withServicePrefix: PluginKeychain.servicePrefix).compactMap { item -> (pluginID: String, key: String)? in
                guard item.account.hasPrefix(prefix) else { return nil }
                return (String(item.service.dropFirst(PluginKeychain.servicePrefix.count)), String(item.account.dropFirst(prefix.count)))
            }.sorted { ($0.pluginID, $0.key) < ($1.pluginID, $1.key) }
        }
    }

    /// One secret of a Persona whose plugins have not loaded, read from the Keychain on the secrets' queue.
    nonisolated public static func storedSecret(forKey key: String, plugin pluginID: String, persona: PersonaID, in secrets: PluginSecretsLocation = .loginKeychain) async throws -> String? {
        let (service, account) = (PluginKeychain.servicePrefix + pluginID, ScopedPluginSecrets.accountPrefix(of: persona) + key)
        let keychain = secrets.keychain
        return try await ScopedPluginSecrets.onKeychainQueue { try keychain.secret(service: service, account: account) }
    }

    /// Writes or, for nil, deletes one secret of a Persona whose plugins have not loaded, on the secrets' queue; no plugin of the Persona runs to hear of it.
    nonisolated public static func setStoredSecret(_ secret: String?, forKey key: String, plugin pluginID: String, persona: PersonaID, in secrets: PluginSecretsLocation = .loginKeychain) async throws {
        let (service, account) = (PluginKeychain.servicePrefix + pluginID, ScopedPluginSecrets.accountPrefix(of: persona) + key)
        let keychain = secrets.keychain
        try await ScopedPluginSecrets.onKeychainQueue { try keychain.setSecret(secret, service: service, account: account) }
    }
}

/// A secret setting a plugin's manifest declares, as `PluginManager.declaredSecrets(ofPersona:in:builtIns:)` reads it from disk.
public struct PluginDeclaredSecret: Equatable, Sendable {
    public var pluginID: String
    public var pluginName: String
    public var key: String
    public var title: String

    public init(pluginID: String, pluginName: String, key: String, title: String) {
        self.pluginID = pluginID
        self.pluginName = pluginName
        self.key = key
        self.title = title
    }
}

extension PluginManager {
    /// The secret settings that the Persona's plugins declare, read from disk without loading a manager: the built-in plugins' manifests, then each installed script plugin's `plugin.json` in `<plugin id>/package/`. A manifest that does not read is left out, and no file moves or changes.
    public static func declaredSecrets(ofPersona persona: PersonaID, in directory: URL, builtIns: [any BuiltInPlugin.Type]) -> [PluginDeclaredSecret] {
        var manifests: [PluginManifest] = builtIns.map { $0.manifest }
        let folder = folder(ofPersona: persona, in: directory)
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let package = entry.appendingPathComponent("package", isDirectory: true)
            guard FileManager.default.fileExists(atPath: package.appendingPathComponent(ScriptManifest.fileName).path),
                  let manifest = try? ScriptManifest(packageAt: package).manifest, manifest.id.rawValue == entry.lastPathComponent,
                  !manifests.contains(where: { $0.id == manifest.id }) else { continue }
            manifests.append(manifest)
        }
        return manifests.flatMap { manifest in
            manifest.contributions.settings.filter { $0.kind == .secret }.map {
                PluginDeclaredSecret(pluginID: manifest.id.rawValue, pluginName: manifest.name, key: $0.key, title: $0.title)
            }
        }
    }
}
