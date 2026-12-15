// The keychain item CEF gets and the one-time move of the password from Chromium's default item, with the keychain in memory.
import Foundation
import Testing
@testable import ARCHEngineChromium

@Suite struct ChromiumSafeStorageTests {
    /// Items in memory; `asks` holds those whose password the keychain gives only after asking.
    final class MemoryKeychain: SafeStorageKeychain {
        var passwords: [ChromiumSafeStorage.Item: Data] = [:]
        var asks: Set<ChromiumSafeStorage.Item> = []
        var addFails = false
        var reads: [ChromiumSafeStorage.Item] = []

        func exists(_ item: ChromiumSafeStorage.Item) -> Bool { passwords[item] != nil }
        func passwordWithoutAsking(_ item: ChromiumSafeStorage.Item) -> Data? {
            reads.append(item)
            return asks.contains(item) ? nil : passwords[item]
        }
        func add(_ item: ChromiumSafeStorage.Item, password: Data) -> Bool {
            guard !addFails, passwords[item] == nil else { return false }
            passwords[item] = password
            return true
        }
    }

    let defaults: UserDefaults
    let rootCache: URL

    init() throws {
        let suite = "ChromiumSafeStorageTests.\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        rootCache = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: rootCache, withIntermediateDirectories: true)
    }

    func saveLocalState() throws {
        try Data("{}".utf8).write(to: rootCache.appendingPathComponent(ChromiumSafeStorage.localStateFile))
    }

    func storage(_ keychain: MemoryKeychain) -> ChromiumSafeStorage {
        ChromiumSafeStorage(defaults: defaults, keychain: keychain, rootCache: rootCache)
    }

    @Test func cefGetsAnItemOfArchsOwnRatherThanChromiumsShared() {
        #expect(ChromiumSafeStorage.item == .init(service: "Arch Safe Storage", account: "Arch"))
        #expect(ChromiumSafeStorage.previousItem == .init(service: "Chromium Safe Storage", account: "Chromium"))
    }

    @Test func thePreviousPasswordMovesWhenTheKeychainGivesItWithoutAsking() throws {
        try saveLocalState()
        let keychain = MemoryKeychain()
        keychain.passwords[ChromiumSafeStorage.previousItem] = Data("previous".utf8)
        #expect(storage(keychain).move() == .copied)
        #expect(keychain.passwords[ChromiumSafeStorage.item] == Data("previous".utf8))
        // The previous item stays for the other apps that use it.
        #expect(keychain.passwords[ChromiumSafeStorage.previousItem] == Data("previous".utf8))
    }

    @Test func aPasswordTheKeychainWouldAskForStaysWhereItIs() throws {
        try saveLocalState()
        let keychain = MemoryKeychain()
        keychain.passwords[ChromiumSafeStorage.previousItem] = Data("previous".utf8)
        keychain.asks = [ChromiumSafeStorage.previousItem]
        #expect(storage(keychain).move() == .notCopied)
        #expect(!keychain.exists(ChromiumSafeStorage.item))
    }

    @Test func nothingMovesWithoutAPreviousItemOrWhenAddingFails() throws {
        try saveLocalState()
        #expect(storage(MemoryKeychain()).move() == .notCopied)
        defaults.removeObject(forKey: ChromiumSafeStorage.movedKey)
        let keychain = MemoryKeychain()
        keychain.passwords[ChromiumSafeStorage.previousItem] = Data("previous".utf8)
        keychain.addFails = true
        #expect(storage(keychain).move() == .notCopied)
    }

    @Test func archsOwnItemIsNeverReplaced() throws {
        try saveLocalState()
        let keychain = MemoryKeychain()
        keychain.passwords[ChromiumSafeStorage.item] = Data("arch".utf8)
        keychain.passwords[ChromiumSafeStorage.previousItem] = Data("previous".utf8)
        #expect(storage(keychain).move() == .itemExists)
        #expect(keychain.passwords[ChromiumSafeStorage.item] == Data("arch".utf8))
        #expect(keychain.reads.isEmpty)
    }

    /// A first launch has nothing that the previous key encrypted, so it reads no other app's item.
    @Test func aRootCacheChromiumNeverStartedInReadsNoPreviousItem() {
        let keychain = MemoryKeychain()
        keychain.passwords[ChromiumSafeStorage.previousItem] = Data("previous".utf8)
        #expect(storage(keychain).move() == .nothingSaved)
        #expect(keychain.reads.isEmpty)
    }

    @Test func theMoveRunsOnce() throws {
        try saveLocalState()
        let keychain = MemoryKeychain()
        keychain.passwords[ChromiumSafeStorage.previousItem] = Data("previous".utf8)
        keychain.asks = [ChromiumSafeStorage.previousItem]
        #expect(storage(keychain).move() == .notCopied)
        keychain.asks = []
        #expect(storage(keychain).move() == .alreadyMoved)
        #expect(keychain.reads.count == 1)
        #expect(!keychain.exists(ChromiumSafeStorage.item))
    }
}
