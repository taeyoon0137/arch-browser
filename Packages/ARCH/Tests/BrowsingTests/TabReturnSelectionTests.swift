// Closing the selected tab returns the window to the tab it selected before, a pinned tab, a favorite tab, or a tab in a folder too, and Back in a tab that a page opened closes it when it has no earlier page and returns to the tab that opened it, as a back swipe over its page and the mouse's back button, which acts as Back, do.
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

    /// Back in a tab that a page opened and that has no earlier page is offered, closes the tab, and selects the opener, also after the user selected another tab in between.
    @Test func backClosesAnOpenedTabAndReturnsToItsOpener() throws {
        try withSession { session, window, space in
            let source = session.openTab(url: URL(string: "https://example.org/"), in: space.id, select: false)
            let other = session.openTab(url: URL(string: "https://other.example/"), in: space.id, select: false)
            window.selectTab(source.id)
            let (opened, page) = try openLink(from: source, in: session)
            window.selectTab(other.id)
            window.selectTab(opened.id)
            #expect(opened.closesOnBack && window.canGoBack && window.canGoBack(in: opened))
            window.goBack()
            #expect(page.backRequests == 0)
            #expect(!session.allTabs.contains { $0 === opened })
            #expect(window.selectedTabID == source.id)
        }
    }

    /// With an earlier page, Back goes back in the opened tab; once its opener closed, Back still closes the tab and the window follows its usual choice.
    @Test func backGoesBackWithHistoryAndClosesWithoutItsOpener() throws {
        try withSession { session, window, space in
            let source = session.openTab(url: URL(string: "https://example.org/"), in: space.id, select: false)
            let other = session.openTab(url: URL(string: "https://other.example/"), in: space.id, select: false)
            window.selectTab(source.id)
            let (opened, page) = try openLink(from: source, in: session)
            page.canGoBack = true
            opened.webContentsDidChangeLoadingState(page)
            #expect(!opened.closesOnBack)
            window.goBack()
            #expect(page.backRequests == 1 && session.allTabs.contains { $0 === opened })
            page.canGoBack = false
            opened.webContentsDidChangeLoadingState(page)
            window.selectTab(other.id)
            #expect(session.closeTab(source))
            window.selectTab(opened.id)
            #expect(opened.closesOnBack)
            window.goBack()
            #expect(!session.allTabs.contains { $0 === opened })
            #expect(window.selectedTabID == other.id)
        }
    }

    /// A tab the user opened, and a page's tab that became a pinned tab, go back as before: Back is not offered without an earlier page and closes nothing.
    @Test func backKeepsItsUsualRuleForTabsThatNoPageOpened() throws {
        try withSession { session, window, space in
            let typed = session.openTab(url: URL(string: "https://typed.example/"), in: space.id, select: false)
            window.selectTab(typed.id)
            #expect(!typed.closesOnBack && !window.canGoBack)
            window.goBack()
            #expect(session.allTabs.contains { $0 === typed })

            let (opened, _) = try openLink(from: typed, in: session)
            session.togglePinned(opened)
            #expect(opened.isPinned && !opened.closesOnBack && !window.canGoBack)
        }
    }

    /// The back swipe closes the selected tab only while Back would close it; with an earlier page it stays with the engine. The window takes only the back button's release over the selected page.
    @Test func backSwipeAndBackButtonCloseOnlyWhileBackCloses() throws {
        try withSession { session, window, space in
            let source = session.openTab(url: URL(string: "https://example.org/"), in: space.id, select: false)
            window.selectTab(source.id)
            #expect(!window.closesSelectedTabOnBack)
            let (opened, page) = try openLink(from: source, in: session)
            #expect(window.closesSelectedTabOnBack)
            #expect(PageBackSwipe.begins(fingerTravel: 4, swipesBetweenPages: true, closesOnBack: window.closesSelectedTabOnBack))
            page.canGoBack = true
            opened.webContentsDidChangeLoadingState(page)
            #expect(!window.closesSelectedTabOnBack)
            #expect(!PageBackSwipe.begins(fingerTravel: 4, swipesBetweenPages: true, closesOnBack: window.closesSelectedTabOnBack))
            page.canGoBack = false
            opened.webContentsDidChangeLoadingState(page)
            // A release of another button, and the back button's release away from the page, which no window shows here, stay with the engine.
            for button in [2, BrowserWindowModel.backButtonNumber] {
                let mouseButton = try #require(CGMouseButton(rawValue: UInt32(button)))
                let release = try #require(CGEvent(mouseEventSource: nil, mouseType: .otherMouseUp, mouseCursorPosition: .zero, mouseButton: mouseButton))
                let event = try #require(NSEvent(cgEvent: release))
                #expect(event.buttonNumber == button)
                #expect(!window.goBackOnBackButton(event))
            }
            #expect(session.allTabs.contains { $0 === opened })
        }
    }

    /// The swipe starts only toward Back while the system swipes between pages with two fingers, and closes the tab once the fingers lift past the mark or flick toward it, not after they rested.
    @Test func backSwipeStartsTowardBackAndClosesPastItsMark() {
        #expect(PageBackSwipe.begins(fingerTravel: 2, swipesBetweenPages: true, closesOnBack: true))
        #expect(!PageBackSwipe.begins(fingerTravel: -2, swipesBetweenPages: true, closesOnBack: true))
        #expect(!PageBackSwipe.begins(fingerTravel: 2, swipesBetweenPages: false, closesOnBack: true))
        #expect(!PageBackSwipe.begins(fingerTravel: 2, swipesBetweenPages: true, closesOnBack: false))
        #expect(PageBackSwipe.completes(travel: PageBackSwipe.distance, velocity: 0))
        #expect(!PageBackSwipe.completes(travel: PageBackSwipe.distance / 2, velocity: 0))
        #expect(PageBackSwipe.completes(travel: PageBackSwipe.distance / 2, velocity: 600))
        #expect(!PageBackSwipe.completes(travel: PageBackSwipe.distance / 2, velocity: 600, rest: 1))
        #expect(!PageBackSwipe.completes(travel: PageBackSwipe.distance - 1, velocity: -600))
        #expect(!PageBackSwipe.completes(travel: 0, velocity: 0))
    }
}
