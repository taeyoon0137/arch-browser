// Loading `session.json` files that earlier versions wrote: each still loads with its spaces, favorites, tabs, and closed tabs. A file that a newer build wrote stays in place until its versioned copy exists.
import CryptoKit
import Foundation
import Testing
@testable import Browsing

@Suite struct SessionSnapshotTests {
    @Test(arguments: [1, 4, 7])
    func olderFilesLoadWithTheirSpacesFavoritesAndTabs(version: Int) throws {
        let folder = try SessionFolder()
        try folder.write(try #require(olderFiles[version]))
        let snapshot = try #require(folder.store.load())
        #expect(Set(snapshot.spaces.map(\.id)) == Set([spaceA, spaceB]))
        #expect(snapshot.favorites.map(\.id) == [favoriteID])
        let spaceOfTab = Dictionary(snapshot.tabs.map { ($0.url, $0.spaceID) }, uniquingKeysWith: { first, _ in first })
        #expect(spaceOfTab == [URL(string: "https://example.org/a"): spaceA, URL(string: "https://example.org/b"): spaceA, URL(string: "https://example.org/c"): spaceB])
        #expect(snapshot.closedTabs?.map(\.url) == [URL(string: "https://example.org/closed")])
    }

    /// A directory in place of the versioned copy makes the copy fail even on a writable volume.
    @Test func aFailedBackupPreservesTheNewerSessionUntilTheWriteCanRetry() throws {
        let folder = try SessionFolder()
        let store = folder.store
        let newer = version7File.replacingOccurrences(of: #""version": 7,"#, with: #""version": 99,"#)
        try folder.write(newer)
        let backup = folder.url.appendingPathComponent("session-v99.json")
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: false)

        let snapshot = try #require(store.load())
        _ = store.saveNow(snapshot)
        #expect(try folder.contents(of: "session.json") == Data(newer.utf8))

        try FileManager.default.removeItem(at: backup)
        try store.saveNow(snapshot).get()
        #expect(try folder.contents(of: "session-v99.json") == Data(newer.utf8))
    }
}

/// A folder of its own for one test's files, removed when the test ends.
private final class SessionFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArchBrowsingTests-\(UUID().uuidString)", isDirectory: true)
    /// Seals with a key of the folder's own, so that the tests never touch the Keychain.
    private let seal: SessionStateSeal = {
        let key = SymmetricKey(size: .bits256)
        return SessionStateSeal { key }
    }()
    var store: SessionStore { SessionStore(directory: url, seal: seal) }

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func write(_ text: String, to name: String = "session.json") throws {
        try Data(text.utf8).write(to: url.appendingPathComponent(name))
    }

    func contents(of name: String) throws -> Data {
        try Data(contentsOf: url.appendingPathComponent(name))
    }
}

private let spaceA = UUID(uuidString: "6A1E0C52-3D7B-4E2A-9F10-5B8C2D4E6F01")!
private let spaceB = UUID(uuidString: "6A1E0C52-3D7B-4E2A-9F10-5B8C2D4E6F02")!
private let favoriteID = UUID(uuidString: "6A1E0C52-3D7B-4E2A-9F10-5B8C2D4E6F03")!

/// The files without tab IDs, by version.
private let olderFiles = [1: version1File, 4: version4File, 7: version7File]

/// A file without a version: no engines, page states, or home pages.
private let version1File = """
{
  "spaces": [
    { "id": "\(spaceA)", "name": "Personal", "symbol": "circle.fill", "tint": "blue" },
    { "id": "\(spaceB)", "name": "Work", "symbol": "briefcase.fill", "tint": "green" }
  ],
  "currentSpaceID": "\(spaceB)",
  "favorites": [ { "id": "\(favoriteID)", "url": "https://example.com", "title": "Example" } ],
  "tabs": [
    { "spaceID": "\(spaceA)", "url": "https://example.org/a", "title": "A", "isPinned": true },
    { "spaceID": "\(spaceA)", "url": "https://example.org/b", "title": "B", "isPinned": false },
    { "spaceID": "\(spaceB)", "url": "https://example.org/c", "title": "C", "isPinned": false }
  ],
  "selectedTabIndex": 2,
  "closedTabs": [ { "spaceID": "\(spaceA)", "url": "https://example.org/closed", "title": "Closed", "isPinned": false } ]
}
"""

/// A version 4 file: engines, page states, a renamed tab, and a home page.
private let version4File = """
{
  "version": 4,
  "spaces": [
    { "id": "\(spaceA)", "name": "Personal", "symbol": "circle.fill", "tint": "blue", "homeURL": "https://example.org/home" },
    { "id": "\(spaceB)", "name": "Work", "symbol": "briefcase.fill", "tint": "green" }
  ],
  "currentSpaceID": "\(spaceB)",
  "favorites": [ { "id": "\(favoriteID)", "url": "https://example.com", "title": "Example" } ],
  "tabs": [
    { "spaceID": "\(spaceA)", "url": "https://example.org/a", "title": "A", "customTitle": "Renamed", "isPinned": true, "lastActivatedAt": 790000000, "engine": "chromium", "state": "AAE=" },
    { "spaceID": "\(spaceA)", "url": "https://example.org/b", "title": "B", "isPinned": false, "lastActivatedAt": 790000100, "engine": "webKit" },
    { "spaceID": "\(spaceB)", "url": "https://example.org/c", "title": "C", "isPinned": false, "lastActivatedAt": 790000200, "engine": "chromium" }
  ],
  "selectedTabIndex": 2,
  "closedTabs": [ { "spaceID": "\(spaceA)", "url": "https://example.org/closed", "title": "Closed", "isPinned": false, "engine": "webKit" } ]
}
"""

/// A version 7 file: a favorite's tab, folders, and a split view.
private let version7File = """
{
  "version": 7,
  "spaces": [
    { "id": "\(spaceA)", "name": "Personal", "symbol": "circle.fill", "tint": "blue" },
    { "id": "\(spaceB)", "name": "Work", "symbol": "briefcase.fill", "tint": "green" }
  ],
  "currentSpaceID": "\(spaceB)",
  "favorites": [ { "id": "\(favoriteID)", "url": "https://example.com", "title": "Example" } ],
  "tabs": [
    { "spaceID": "\(spaceA)", "url": "https://example.org/a", "title": "A", "isPinned": true, "engine": "chromium" },
    { "spaceID": "\(spaceA)", "url": "https://example.org/b", "title": "B", "isPinned": false, "engine": "chromium" },
    { "spaceID": "\(spaceB)", "url": "https://example.org/c", "title": "C", "isPinned": false, "engine": "webKit" }
  ],
  "folders": [],
  "selectedTabIndex": 2,
  "closedTabs": [ { "spaceID": "\(spaceA)", "url": "https://example.org/closed", "title": "Closed", "isPinned": false, "engine": "chromium" } ],
  "splitViews": [[0, 1]],
  "favoriteTabs": [ { "favoriteID": "\(favoriteID)", "url": "https://example.com/page", "engine": "chromium" } ]
}
"""
