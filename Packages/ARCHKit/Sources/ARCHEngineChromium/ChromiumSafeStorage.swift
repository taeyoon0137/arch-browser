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
    /// Set once the move reached a definite outcome, so that it never runs again. A move that failed for a reason that can pass, as with a locked keychain, leaves it unset and runs again at the next launch.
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
        /// The previous item is missing, or the unlocked keychain would have asked before giving its password. Chromium creates its item with a new password, and what earlier builds encrypted no longer decrypts.
        case notCopied
        /// The keychain could not answer for now, as while it is locked, or adding Arch's item failed. The move runs again at the next launch, and this launch keeps the previous item, so that Chromium creates no item of Arch's with a new password, which would end every later move.
        case retryLater

        /// The move ran to an end that a later launch would not change.
        var isDefinite: Bool { self != .retryLater }
    }

    var defaults: UserDefaults
    var keychain: any SafeStorageKeychain
    /// Chromium's root cache path.
    var rootCache: URL

    /// The engine calls it before CEF starts and passes CEF the item it returns. CEF with `--use-mock-keychain`, as the engine checks run it, reads no keychain item, so nothing moves.
    static func runAtLaunch(rootCache: URL) -> Item {
        guard !CommandLine.arguments.contains("--use-mock-keychain") else { return item }
        return ChromiumSafeStorage(defaults: .standard, keychain: LoginSafeStorageKeychain(), rootCache: rootCache).itemForLaunch()
    }

    /// Runs the move and answers the item CEF gets in this launch: Arch's, or the previous item while the move waits for a later launch.
    func itemForLaunch() -> Item {
        move() == .retryLater ? Self.previousItem : Self.item
    }

    /// Gives Arch's item the previous item's password when Arch's item is missing and Chromium saved data under the root cache path, so that cookies and other secrets saved by earlier builds still decrypt. The previous item's password is read only when the keychain gives it without asking, as it does when the user chose Always Allow for Arch; otherwise nothing asks, and Chromium tabs start without what they saved. The previous item stays for the other apps that use it.
    @discardableResult func move() -> Outcome {
        guard !defaults.bool(forKey: Self.movedKey) else { return .alreadyMoved }
        let outcome = runMove()
        if outcome.isDefinite {
            defaults.set(true, forKey: Self.movedKey)
        }
        return outcome
    }

    private func runMove() -> Outcome {
        if keychain.exists(Self.item) { return .itemExists }
        guard FileManager.default.fileExists(atPath: rootCache.appendingPathComponent(Self.localStateFile).path) else { return .nothingSaved }
        switch keychain.passwordWithoutAsking(Self.previousItem) {
        case .missing, .wouldAsk: return .notCopied
        case .unavailable: return .retryLater
        case .password(let password):
            switch keychain.add(Self.item, password: password) {
            case .added: return .copied
            // Another process made the item meanwhile; it is Arch's now, whatever its password.
            case .exists: return .itemExists
            case .failed: return .retryLater
            }
        }
    }
}

/// What the keychain answers for an item's password when it may not ask.
enum SafeStoragePassword: Equatable {
    case password(Data)
    /// No such item.
    case missing
    /// The keychain is unlocked and would ask before giving the password, as when the item's access list does not name the app.
    case wouldAsk
    /// The keychain could not answer for now, as while it is locked.
    case unavailable
}

/// What adding an item gave.
enum SafeStorageAddResult: Equatable {
    case added
    /// An item with the same names exists.
    case exists
    case failed
}

/// The generic password items `ChromiumSafeStorage` reads and adds: the login keychain in the app, memory in the tests, so that the tests never touch the user's items.
protocol SafeStorageKeychain {
    /// Whether the item exists. Reading attributes alone never asks for the keychain password.
    func exists(_ item: ChromiumSafeStorage.Item) -> Bool
    /// The item's password, read without asking.
    func passwordWithoutAsking(_ item: ChromiumSafeStorage.Item) -> SafeStoragePassword
    /// Adds the item, which the app's own access list then names, so the browser process reads it without asking.
    func add(_ item: ChromiumSafeStorage.Item, password: Data) -> SafeStorageAddResult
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

    func passwordWithoutAsking(_ item: ChromiumSafeStorage.Item) -> SafeStoragePassword {
        var query = Self.query(item)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        // With interaction off, a read that would show the access prompt or a locked keychain's unlock prompt answers `errSecInteractionNotAllowed` instead. `kSecUseAuthenticationUI` does not do this here: Security's header says it applies only to the data protection keychain, and legacy items such as this one still show their prompts. The switch is the process's, so its earlier state comes back right after this one read, which runs before CEF starts; a keychain call on another thread in that moment fails rather than asks.
        var allowed: DarwinBoolean = true
        SecKeychainGetUserInteractionAllowed(&allowed)
        SecKeychainSetUserInteractionAllowed(false)
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        SecKeychainSetUserInteractionAllowed(allowed.boolValue)
        switch status {
        case errSecSuccess:
            guard let password = result as? Data, !password.isEmpty else { return .missing }
            return .password(password)
        case errSecItemNotFound:
            return .missing
        case errSecInteractionNotAllowed:
            // A locked keychain answers as a refused one; only an unlocked one's answer holds at the next launch.
            return Self.defaultKeychainIsUnlocked() ? .wouldAsk : .unavailable
        default:
            return .unavailable
        }
    }

    private static func defaultKeychainIsUnlocked() -> Bool {
        var status: SecKeychainStatus = 0
        guard SecKeychainGetStatus(nil, &status) == errSecSuccess else { return false }
        return status & SecKeychainStatus(kSecUnlockStateStatus) != 0
    }

    func add(_ item: ChromiumSafeStorage.Item, password: Data) -> SafeStorageAddResult {
        var attributes = Self.query(item)
        attributes[kSecValueData as String] = password
        switch SecItemAdd(attributes as CFDictionary, nil) {
        case errSecSuccess: return .added
        case errSecDuplicateItem: return .exists
        default: return .failed
        }
    }
}
