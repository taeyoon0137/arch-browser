// Closing the selected tab returns the window to the tab it selected before, a pinned tab, a favorite tab, or a tab in a folder too.
import ARCHTestSupport
import AppKit
import ARCHEngine
@testable import Browsing
import Foundation
import Testing

@MainActor @Suite struct TabReturnSelectionTests {
    private func withSession(_ body: (BrowserSession, BrowserWindowModel, Space) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = TestDefaults()
        defer { suite.remove() }
        let registry = EngineRegistry(defaults: suite.defaults)
        registry.register(SessionTestEngine(kind: .chromium))
        registry.register(SessionTestEngine(kind: .webKit))
        registry.defaultKind = .chromium
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        window.nsWindow = nil
        defer { session.windowWillClose(window) }
        try body(session, window, space)
    }

    /// The selected `source` opens a page of its own site in a new tab that the window selects, and returns the tab and its page, which agrees to close.
    private func openLink(from source: Tab, in session: BrowserSession) throws -> (Tab, PageStub) {
        let page = PageStub(engine: .chromium, url: URL(string: "https://example.org/next"))
        page.closeAnswer = true
        source.webContents(source.webContents, didCreateNewWebContents: page, targetURL: page.url, disposition: .newForegroundTab)
        let opened = try #require(session.allTabs.first { $0.webContents === page })
        return (opened, page)
    }

    /// The pinned tab in the top grid that a link opened a tab from is selected again when ⌘W closes that tab, rather than the space's first tab.
    @Test func closingATabAPinnedTabOpenedReturnsToThePinnedTab() throws {
        try withSession { session, window, space in
            _ = session.openTab(url: URL(string: "https://first.example/"), in: space.id, select: false)
            let favorite = Favorite(url: URL(string: "https://example.org/")!, title: "Pinned", personaID: space.resolvedPersonaID)
            session.addFavorites([favorite], in: space.resolvedPersonaID)
            window.openFavorite(favorite)
            let pinned = try #require(window.selectedTab)
            let (opened, _) = try openLink(from: pinned, in: session)
            #expect(window.selectedTabID == opened.id)
            window.closeSelectedTab()
            #expect(!session.allTabs.contains { $0 === opened })
            #expect(window.selectedTabID == pinned.id)
        }
    }

    /// ⌘W returns to the tab selected before the closed one, also a favorite tab of the space's list and a tab in a folder.
    @Test(arguments: [false, true]) func closingATabReturnsToThePreviousSelection(inFolder: Bool) throws {
        try withSession { session, window, space in
            _ = session.openTab(url: URL(string: "https://first.example/"), in: space.id, select: false)
            let previous = session.openTab(url: URL(string: "https://previous.example/"), in: space.id, pinned: !inFolder, select: false)
            if inFolder { session.moveTab(previous.id, toFolder: session.makeFolder(in: space.id, pinned: false).id) }
            let closing = session.openTab(url: URL(string: "https://closing.example/"), in: space.id, select: false)
            window.selectTab(previous.id)
            window.selectTab(closing.id)
            window.closeSelectedTab()
            #expect(window.selectedTabID == previous.id)
        }
    }
}
