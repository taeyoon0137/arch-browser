// What the browser import reads besides the sidebar and history, from synthetic files: permission answers and zoom levels in a Chromium-format `Preferences`, the reading list of a WebKit-format Bookmarks.plist, windows as spaces, one Keychain read per item in an import, and the parts a profile row offers and merges. The files hold made-up addresses only.
import ARCHEngine
import Browsing
import Foundation
import Testing
@testable import Import

@Suite struct ImportedSettingsTests {
    private static func url(_ host: String) -> URL {
        URL(string: "https://\(host)/")!
    }

    private static func item(_ id: String?, _ host: String) -> SidebarImport.Item {
        SidebarImport.Item(sourceID: id, url: url(host), title: host)
    }

    @Test func preferencesGiveSingleOriginAnswersAndZoomFactors() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.writeJSON([
            "profile": ["content_settings": ["exceptions": [
                "media_stream_camera": ["https://call.example:443,*": ["setting": 1], "[*.]wild.example,*": ["setting": 1]],
                "notifications": ["https://news.example:443,*": ["setting": 2], "https://ask.example:443,*": ["setting": 3]],
                "geolocation": ["http://map.example:8080,*": ["setting": 1]],
                "cookies": ["https://other.example:443,*": ["setting": 1]],
            ]]],
            "partition": ["per_host_zoom_levels": [
                "b": ["small.example": ["zoom_level": -1.0], "same.example": ["zoom_level": 0.0]],
                "a": ["small.example": ["zoom_level": 1.0], "big.example": ["zoom_level": 2.0, "last_modified": "1"]],
            ]],
        ], to: "Default/Preferences")
        let profile = ChromiumProfile(folder: folder.url.appendingPathComponent("Default"), name: "Default", isLastUsed: true)

        let permissions = try #require(try profile.sitePermissions())
        #expect(permissions == [
            ImportedPermission(origin: "https://call.example", type: .camera, decision: .allow),
            ImportedPermission(origin: "http://map.example:8080", type: .geolocation, decision: .allow),
            ImportedPermission(origin: "https://news.example", type: .notifications, decision: .deny),
        ])
        let zoom = try #require(try profile.zoomFactors())
        #expect(Set(zoom.keys) == ["small.example", "big.example"])
        #expect(abs((zoom["small.example"] ?? 0) - 1.2) < 0.0001)
        #expect(abs((zoom["big.example"] ?? 0) - 1.44) < 0.0001)

        let missing = ChromiumProfile(folder: folder.url.appendingPathComponent("Profile 2"), name: "Other", isLastUsed: false)
        #expect(try missing.sitePermissions() == nil)
        #expect(try missing.openWindows() == nil)
        #expect(try missing.cookies(keychainItem: BrowserSource.KeychainItem(service: "Test Safe Storage", account: "Test")) == nil)
    }

    @Test func theWebKitReadingListKeepsItsOrderAndWebPages() throws {
        let bookmarks: [String: Any] = ["Children": [
            WebKitBookmarks.list("bar", "BookmarksBar", [WebKitBookmarks.leaf("a", "A", "https://a.example/")]),
            WebKitBookmarks.list("reading", "com.apple.ReadingList", [
                WebKitBookmarks.leaf("r2", "Second", "https://r2.example/"), WebKitBookmarks.leaf("r1", "First", "https://r1.example/"),
                WebKitBookmarks.leaf("file", "File", "file:///tmp/page.html"),
            ]),
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: bookmarks, format: .binary, options: 0)
        let list = try #require(BookmarkFile.webKitReadingList(from: data))
        #expect(list.map(\.url) == [Self.url("r2.example"), Self.url("r1.example")])
        #expect(list.map(\.sourceID) == ["r2", "r1"])
        #expect(list.map(\.title) == ["Second", "First"])
        #expect(BookmarkFile.webKitReadingList(from: Data("x".utf8)) == nil)
    }

    @Test func windowsBecomeTheBrowserSpaceAndNumberedSpaces() {
        let windows = [
            ImportedWindow(pinnedItems: [Self.item(nil, "p.example")], openItems: [Self.item(nil, "a.example")]),
            ImportedWindow(),
            ImportedWindow(openItems: [Self.item(nil, "b.example")], groups: [SidebarImport.Folder(sourceID: "g", name: "G", items: [Self.item(nil, "c.example")])]),
        ]
        let spaces = ImportedWindow.spaces(windows, browserName: "Browser")
        #expect(spaces.map(\.origin) == [.bookmarks, .window(2)])
        #expect(spaces.map(\.name) == ["Browser", catalogText("%@ Window %@", "Browser", 2.formatted())])
        #expect(spaces[0].pinnedItems.map(\.url) == [Self.url("p.example")])
        #expect(spaces[1].openFolders.map(\.name) == ["G"])
    }

    @Test func aRowMergesTheBrowserSpaceAndCountsItsParts() throws {
        let profileID = SidebarImport.Profile(source: "test.browser", folder: "Default")
        let open = ImportedWindow.spaces([ImportedWindow(openItems: [Self.item(nil, "o.example")], groups: [SidebarImport.Folder(sourceID: "g", name: "G", items: [Self.item(nil, "g.example")])])],
                                         browserName: "Browser")
        let profile = ImportedProfile(id: profileID, name: "Default", bookmarkFolders: .success([SidebarImport.Folder(sourceID: "f", name: "F", items: [Self.item("b", "b.example")])]),
                                      openTabs: .success(open), readingList: .success([Self.item("r", "r.example")]),
                                      cookies: .success(CookieJar(count: 2) { _ in [] }),
                                      sitePermissions: .success([ImportedPermission(origin: "https://a.example", type: .camera, decision: .allow)]),
                                      zoomFactors: .success([:]),
                                      extensions: .success([ChromiumExtension(id: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", name: "Store", isFromWebStore: true),
                                                            ChromiumExtension(id: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", name: "Local", isFromWebStore: false)]))
        #expect(try profile.count(of: .openTabs)?.get() == 2)
        #expect(try profile.count(of: .readingList)?.get() == 1)
        #expect(try profile.count(of: .cookies)?.get() == 2)
        #expect(try profile.count(of: .sitePermissions)?.get() == 1)
        #expect(profile.count(of: .zoomLevels) == nil)
        #expect(try profile.count(of: .extensions)?.get() == 1)
        #expect(profile.otherExtensionCount == 1)

        let row = profile.sidebarImport(of: [.bookmarkFolders, .openTabs, .readingList], browserName: "Browser")
        #expect(row.spaces.map(\.origin) == [.bookmarks])
        let space = try #require(row.spaces.first)
        #expect(space.name == "Browser")
        #expect(space.folders.map(\.sourceID) == ["f", ImportedProfile.readingListFolderID])
        #expect(space.folders.last?.name == catalogText("Reading List"))
        #expect(space.openItems.map(\.url) == [Self.url("o.example")])
        #expect(space.openFolders.map(\.name) == ["G"])

        let tabsOnly = profile.sidebarImport(of: [.openTabs], browserName: "Browser")
        #expect(tabsOnly.spaces.first?.folders.isEmpty == true)
        #expect(tabsOnly.spaces.first?.openItems.count == 1)
    }

    @Test func oneImportReadsEachKeychainItemOnce() throws {
        let first = BrowserSource.KeychainItem(service: "Example Safe Storage", account: "Example")
        let second = BrowserSource.KeychainItem(service: "Other Safe Storage", account: "Other")
        let reads = Reads()
        var passwords = CookieJar.Passwords { item in
            reads.add(item)
            if item == second { throw ImportError.cookieKeyUnavailable }
            return Data(item.account.utf8)
        }
        let jar = { (item: BrowserSource.KeychainItem?) in
            CookieJar(count: 1, keychainItem: item) { password in
                [EngineCookie(name: String(decoding: password ?? Data(), as: UTF8.self), value: "v", domain: "a.example")]
            }
        }
        // Two profiles of one browser, one of another whose Keychain refuses twice, and a jar that needs no password.
        #expect(try passwords.cookies(of: jar(first)).map(\.name) == ["Example"])
        #expect(try passwords.cookies(of: jar(first)).map(\.name) == ["Example"])
        #expect(throws: ImportError.self) { try passwords.cookies(of: jar(second)) }
        #expect(throws: ImportError.self) { try passwords.cookies(of: jar(second)) }
        #expect(try passwords.cookies(of: jar(nil)).map(\.name) == [""])
        #expect(reads.items == [first, second])
    }
}

/// The Keychain items a stand-in read, in order.
private final class Reads: @unchecked Sendable {
    private(set) var items: [BrowserSource.KeychainItem] = []
    func add(_ item: BrowserSource.KeychainItem) { items.append(item) }
}
