// The login keychain item from whose password Chromium derives the key that encrypts the cookies and other saved secrets of Chromium tabs, and its one-time move from Chromium's default item.
import Foundation
import Security

/// Chromium's browser process reads the item once at each launch and creates it, with a random password, when it is missing; no helper process reads it. Arch names its own item, since Chromium's default, `Chromium Safe Storage`, is shared by other apps built on Chromium: when another app created it, its access list does not name Arch and reading it asks for the keychain password.
public struct ChromiumSafeStorage {
    struct Item: Hashable {
        var service: String
        var account: String
    }

    /// The item Arch passes to CEF.
    static let item = Item(service: "Arch Safe Storage", account: "Arch")
    /// The item earlier builds used, which CEF reads when it is given no names.
    static let previousItem = Item(service: "Chromium Safe Storage", account: "Chromium")
    /// Set once the move ran, whatever its outcome, so that it never runs again.
    static let movedKey = "ARCHChromiumSafeStorageMoved"
    /// A file Chromium writes in its root cache path at its first start: without it, no earlier build saved anything that the previous item's key encrypted.
    static let localStateFile = "Local State"

    enum Outcome: Equatable {
        /// An earlier launch ran the move.
        case alreadyMoved
        /// Arch's item exists already.
        case itemExists
        /// Chromium never started under this root cache path.
        case nothingSaved
        /// The previous item's password is now Arch's item's.
        case copied
        /// The previous item is missing, or the keychain would have asked before giving its password, or adding Arch's item failed. Chromium creates its item with a new password, and what earlier builds encrypted no longer decrypts.
        case notCopied
    }

    var defaults: UserDefaults
    var keychain: any SafeStorageKeychain
    /// Chromium's root cache path.
    var rootCache: URL

    /// The engine calls it before CEF starts. CEF with `--use-mock-keychain`, as the engine checks run it, reads no keychain item, so nothing moves.
    static func runAtLaunch(rootCache: URL) {
        guard !CommandLine.arguments.contains("--use-mock-keychain") else { return }
        ChromiumSafeStorage(defaults: .standard, keychain: LoginSafeStorageKeychain(), rootCache: rootCache).move()
    }

    /// Gives Arch's item the previous item's password when Arch's item is missing and Chromium saved data under the root cache path, so that cookies and other secrets saved by earlier builds still decrypt. The previous item's password is read only when the keychain gives it without asking, as it does when the user chose Always Allow for Arch; otherwise nothing asks, and Chromium tabs start without what they saved. The previous item stays for the other apps that use it.
    @discardableResult func move() -> Outcome {
        guard !defaults.bool(forKey: Self.movedKey) else { return .alreadyMoved }
        defer { defaults.set(true, forKey: Self.movedKey) }
        if keychain.exists(Self.item) { return .itemExists }
        guard FileManager.default.fileExists(atPath: rootCache.appendingPathComponent(Self.localStateFile).path) else { return .nothingSaved }
        guard let password = keychain.passwordWithoutAsking(Self.previousItem), keychain.add(Self.item, password: password) else { return .notCopied }
        return .copied
    }
}

/// The generic password items `ChromiumSafeStorage` reads and adds: the login keychain in the app, memory in the tests, so that the tests never touch the user's items.
protocol SafeStorageKeychain {
    /// Whether the item exists. Reading attributes alone never asks for the keychain password.
    func exists(_ item: ChromiumSafeStorage.Item) -> Bool
    /// The item's password, or nil when the item is missing or the keychain would ask before giving it.
    func passwordWithoutAsking(_ item: ChromiumSafeStorage.Item) -> Data?
    /// Adds the item, which the app's own access list then names, so the browser process reads it without asking. Whether the item was added.
    func add(_ item: ChromiumSafeStorage.Item, password: Data) -> Bool
}

/// The login keychain, as Chromium reaches it: generic password items outside the data protection keychain.
struct LoginSafeStorageKeychain: SafeStorageKeychain {
    private static func query(_ item: ChromiumSafeStorage.Item) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: item.service, kSecAttrAccount as String: item.account]
    }

    func exists(_ item: ChromiumSafeStorage.Item) -> Bool {
        var query = Self.query(item)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    func passwordWithoutAsking(_ item: ChromiumSafeStorage.Item) -> Data? {
        var query = Self.query(item)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // With interaction off, a read that would show the access prompt or a locked keychain's unlock prompt answers `errSecInteractionNotAllowed` instead. The switch is the process's, so its earlier state comes back right after.
        var allowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&allowed)
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let password = result as? Data, !password.isEmpty else { return nil }
        return password
    }

    func add(_ item: ChromiumSafeStorage.Item, password: Data) -> Bool {
        var attributes = Self.query(item)
        attributes[kSecValueData as String] = password
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }
}
