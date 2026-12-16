// The keychain item CEF gets and the one-time move of the password from Chromium's default item, with the keychain in memory.
import Foundation
import Testing
@testable import ARCHEngineChromium
import ARCHTestSupport

@Suite struct ChromiumSafeStorageTests {
    /// Items in memory; `asks` holds those whose password the keychain gives only after asking.
    final class MemoryKeychain: SafeStorageKeychain {
        var passwords: [ChromiumSafeStorage.Item: Data] = [:]
        var asks: Set<ChromiumSafeStorage.Item> = []
        /// A locked keychain, which answers nothing for now.
        var isLocked = false
        var addFails = false
        var reads: [ChromiumSafeStorage.Item] = []

        func exists(_ item: ChromiumSafeStorage.Item) -> Bool { passwords[item] != nil }
        func passwordWithoutAsking(_ item: ChromiumSafeStorage.Item) -> SafeStoragePassword {
            reads.append(item)
            if isLocked { return .unavailable }
            if asks.contains(item) { return .wouldAsk }
            return passwords[item].map { .password($0) } ?? .missing
        }
        func add(_ item: ChromiumSafeStorage.Item, password: Data) -> SafeStorageAddResult {
            guard passwords[item] == nil else { return .exists }
            guard !addFails else { return .failed }
            passwords[item] = password
            return .added
        }
    }

    let suite = TestDefaults()
    var defaults: UserDefaults { suite.defaults }
    let rootCache: URL

    init() throws {
        rootCache = FileManager.default.temporaryDirectory.appendingPathComponent("ChromiumSafeStorageTests.\(suite.name)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootCache, withIntermediateDirectories: true)
    }

    func saveLocalState() throws {
        try Data("{}".utf8).write(to: rootCache.appendingPathComponent(ChromiumSafeStorage.localStateFile))
    }

    func storage(_ keychain: MemoryKeychain) -> ChromiumSafeStorage {
        ChromiumSafeStorage(defaults: defaults, keychain: keychain, rootCache: rootCache)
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

    @Test func nothingMovesWithoutAPreviousItem() throws {
        try saveLocalState()
        let keychain = MemoryKeychain()
        #expect(storage(keychain).move() == .notCopied)
        #expect(storage(keychain).itemForLaunch() == ChromiumSafeStorage.item)
    }

    /// A locked keychain answers as a refused one would, but only for now: the move waits for a later launch, and this launch keeps the previous item, so Chromium makes no item of Arch's with a new key.
    @Test func aLockedKeychainLeavesTheMoveForTheNextLaunch() throws {
        try saveLocalState()
        let keychain = MemoryKeychain()
        keychain.passwords[ChromiumSafeStorage.previousItem] = Data("previous".utf8)
        keychain.isLocked = true
        #expect(storage(keychain).itemForLaunch() == ChromiumSafeStorage.previousItem)
        #expect(!keychain.exists(ChromiumSafeStorage.item))
        keychain.isLocked = false
        #expect(storage(keychain).itemForLaunch() == ChromiumSafeStorage.item)
        #expect(keychain.passwords[ChromiumSafeStorage.item] == Data("previous".utf8))
        #expect(storage(keychain).move() == .alreadyMoved)
    }

    @Test func aFailedAddRunsAgainAtTheNextLaunch() throws {
        try saveLocalState()
        let keychain = MemoryKeychain()
        keychain.passwords[ChromiumSafeStorage.previousItem] = Data("previous".utf8)
        keychain.addFails = true
        #expect(storage(keychain).move() == .retryLater)
        keychain.addFails = false
        #expect(storage(keychain).move() == .copied)
        #expect(keychain.passwords[ChromiumSafeStorage.item] == Data("previous".utf8))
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
        #expect(storage(keychain).itemForLaunch() == ChromiumSafeStorage.item)
        keychain.asks = []
        #expect(storage(keychain).move() == .alreadyMoved)
        #expect(keychain.reads.count == 1)
        #expect(!keychain.exists(ChromiumSafeStorage.item))
    }
}
