// The bundle identifier migration on a temporary Library folder, defaults suites named for each test, and keychain items in memory, so the user's own data and login keychain are never read or moved.
import ARCHTestSupport
import Foundation
import Security
import Testing
@testable import Browsing

@Suite struct BundleIdentifierMigrationTests {
    @Test func preferencesMoveAndThoseOfTheCurrentIdentifierWin() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let previous = fixture.previous.defaults
        previous.set("bing", forKey: "ARCHSearchEngine")
        previous.set(320.0, forKey: "ARCHSidebarWidth")
        previous.set(true, forKey: "ARCHAskedDefaultBrowser")
        fixture.migration.defaults.set(280.0, forKey: "ARCHSidebarWidth")
        fixture.migration.movePreferences()
        #expect(fixture.migration.defaults.string(forKey: "ARCHSearchEngine") == "bing")
        #expect(fixture.migration.defaults.double(forKey: "ARCHSidebarWidth") == 280)
        #expect(fixture.migration.defaults.object(forKey: "ARCHAskedDefaultBrowser") == nil)
        #expect(fixture.migration.defaults.persistentDomain(forName: fixture.migration.previousIdentifier)?.isEmpty ?? true)
        fixture.migration.movePreferences()
        #expect(fixture.migration.defaults.string(forKey: "ARCHSearchEngine") == "bing")
    }

    /// The empty file that macOS keeps for the removed previous domain goes, in the run that moves the preferences and in a later run for a profile that moved them already, while a file that still holds preferences stays. The files are in the fixture's temporary Library folder.
    @Test func theEmptyPreviousPreferencesFileGoesAndAFileWithPreferencesStays() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let file = fixture.migration.library.appendingPathComponent("Preferences/\(fixture.migration.previousIdentifier).plist")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        func writeFile(_ contents: [String: Any]) throws {
            try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0).write(to: file)
        }

        // The run that moves the preferences.
        fixture.previous.defaults.set("bing", forKey: "ARCHSearchEngine")
        try writeFile([:])
        fixture.migration.movePreferences()
        #expect(fixture.migration.defaults.string(forKey: "ARCHSearchEngine") == "bing")
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // A later run, with the previous domain empty already.
        try writeFile([:])
        fixture.migration.movePreferences()
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // A file that still holds preferences stays, even with the domain reading empty.
        try writeFile(["ARCHSidebarWidth": 320.0])
        fixture.migration.movePreferences()
        #expect(FileManager.default.fileExists(atPath: file.path))
    }

    @Test func websiteDataAndCookiesMoveAndCachesGoOnce() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let previous = fixture.migration.previousIdentifier, current = fixture.migration.identifier
        try fixture.write("WebKit/\(previous)/WebsiteData/Default/salt")
        try fixture.write("WebKit/\(previous)/WebsiteDataStore/persona/store")
        try fixture.write("HTTPStorages/\(previous)/httpstorages.sqlite")
        try fixture.write("HTTPStorages/\(previous).binarycookies")
        try fixture.write("Caches/\(previous)/Cache.db")
        for _ in 0..<2 {
            fixture.migration.moveFiles()
            fixture.migration.removeCaches()
        }
        for path in ["WebKit/\(current)/WebsiteData/Default/salt", "WebKit/\(current)/WebsiteDataStore/persona/store", "HTTPStorages/\(current)/httpstorages.sqlite", "HTTPStorages/\(current).binarycookies"] {
            #expect(fixture.contents(path) == path.replacingOccurrences(of: current, with: previous))
        }
        for path in ["WebKit/\(previous)", "HTTPStorages/\(previous)", "HTTPStorages/\(previous).binarycookies", "Caches/\(previous)"] {
            #expect(!fixture.exists(path))
        }
    }

    @Test func anItemTheCurrentIdentifierHasStaysAndThePreviousOneIsKept() throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let previous = fixture.migration.previousIdentifier, current = fixture.migration.identifier
        try fixture.write("WebKit/\(previous)/WebsiteData/Default/salt")
        try fixture.write("WebKit/\(current)/WebsiteData/Default/salt")
        try fixture.write("HTTPStorages/\(previous).binarycookies")
        fixture.migration.moveFiles()
        #expect(fixture.contents("WebKit/\(current)/WebsiteData/Default/salt") == "WebKit/\(current)/WebsiteData/Default/salt")
        #expect(fixture.exists("WebKit/\(previous)/WebsiteData/Default/salt"))
        #expect(fixture.exists("HTTPStorages/\(current).binarycookies"))
    }

    @Test func keychainItemsMoveWithTheirAttributesOnce() throws {
        let keychain = MemoryBundleKeychainItems()
        var fixture = try Fixture()
        fixture.migration.keychain = keychain
        defer { fixture.remove() }
        let previous = fixture.migration.previousIdentifier, current = fixture.migration.identifier
        let keyService = { (identifier: String) in identifier + BundleIdentifierMigration.keychainServiceSuffixes[0] }
        let masterKeyAccount = { (identifier: String) in BundleIdentifierMigration.webCryptoMasterKeyAccountPrefix + identifier }
        // An AI provider key, and the master key that WebKit keeps under an account named by the identifier.
        keychain.items = [
            Self.item("provider key", service: keyService(previous), account: "provider", label: "Provider"),
            Self.item("master key", service: "WebKit WebCrypto", account: masterKeyAccount(previous), label: "WebCrypto Master Key"),
        ]
        for _ in 0..<2 { fixture.migration.moveKeychainItems() }
        let movedKey = try #require(keychain.item(service: keyService(current), account: "provider"))
        #expect(movedKey.key == "provider key" && movedKey.label == "Provider")
        #expect(movedKey.accessible == (kSecAttrAccessibleWhenUnlocked as String))
        let movedMasterKey = try #require(keychain.item(account: masterKeyAccount(current)))
        #expect(movedMasterKey.key == "master key" && movedMasterKey.service == "WebKit WebCrypto" && movedMasterKey.label == "WebCrypto Master Key")
        #expect(keychain.item(service: keyService(previous), account: "provider") == nil)
        #expect(keychain.item(account: masterKeyAccount(previous)) == nil)
        #expect(keychain.items.count == 2)
    }

    private static func item(_ key: String, service: String, account: String, label: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrLabel as String: label, kSecValueData as String: Data(key.utf8)]
    }
}

/// Generic password items in memory, matched by the service and account of a query as the login keychain matches them.
private final class MemoryBundleKeychainItems: BundleKeychainItems {
    var items: [[String: Any]] = []

    func accounts(ofService service: String) -> [String] {
        items.filter { $0[kSecAttrService as String] as? String == service }.compactMap { $0[kSecAttrAccount as String] as? String }
    }

    func item(matching query: [String: Any], withKey: Bool) -> [String: Any]? {
        guard var item = items.first(where: { Self.matches($0, query) }) else { return nil }
        if !withKey { item[kSecValueData as String] = nil }
        return item
    }

    func add(_ item: [String: Any]) -> Bool {
        guard !items.contains(where: { Self.matches($0, item) }) else { return false }
        items.append(item)
        return true
    }

    func delete(matching query: [String: Any]) {
        items.removeAll { Self.matches($0, query) }
    }

    /// The key, service, label, and accessibility of the item with `account`, and with `service` when it is given.
    func item(service: String? = nil, account: String) -> (key: String, service: String?, label: String?, accessible: String?)? {
        var query: [String: Any] = [kSecAttrAccount as String: account]
        if let service { query[kSecAttrService as String] = service }
        guard let item = item(matching: query, withKey: true), let key = item[kSecValueData as String] as? Data else { return nil }
        return (String(decoding: key, as: UTF8.self), item[kSecAttrService as String] as? String, item[kSecAttrLabel as String] as? String,
                item[kSecAttrAccessible as String] as? String)
    }

    private static func matches(_ item: [String: Any], _ query: [String: Any]) -> Bool {
        [kSecAttrService as String, kSecAttrAccount as String].allSatisfy { attribute in
            guard let wanted = query[attribute] as? String else { return true }
            return item[attribute] as? String == wanted
        }
    }
}

/// A migration between two identifiers named after `name`, with a temporary Library folder and a defaults suite for each identifier. `remove()` deletes the folder and both identifiers' preferences with their files.
private struct Fixture {
    var migration: BundleIdentifierMigration
    let previous: TestDefaults, current: TestDefaults

    init(name: String = "test.arch.migration.\(UUID().uuidString.lowercased())") throws {
        previous = TestDefaults(named: "\(name).previous")
        current = TestDefaults(named: "\(name).current")
        let library = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        // The identifiers are the suites' domains, absolute paths in one folder, so that the defaults stay out of the user's Preferences folder. Folders the migration names by an identifier nest under its path, with both identifiers' folders side by side.
        migration = BundleIdentifierMigration(previousIdentifier: previous.domain, identifier: current.domain, library: library, defaults: current.defaults)
    }

    /// Writes a file whose contents are its own path.
    func write(_ path: String) throws {
        let url = migration.library.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(path.utf8).write(to: url)
    }

    func contents(_ path: String) -> String? {
        (try? Data(contentsOf: migration.library.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: migration.library.appendingPathComponent(path).path)
    }

    func remove() {
        try? FileManager.default.removeItem(at: migration.library)
        previous.remove()
        current.remove()
    }
}
