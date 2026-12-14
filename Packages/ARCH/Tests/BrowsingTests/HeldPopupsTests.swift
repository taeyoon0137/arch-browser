// A site's Pop-ups answer: Block refuses every window a page opens but a link the user opens, Ask holds a window opened without the user's click or key and opens one with it, Allow opens all, and an agent's tab opens every one. Held windows open as gesture windows do, with their opener, and go when the opener moves to another document, its tab closes, or they close themselves; Always Allow saves the answer. A private tab asks and keeps no answer.
import ARCHTestSupport
import AppKit
import ARCHEngine
@testable import Browsing
import Foundation
import Testing

@MainActor @Suite struct HeldPopupsTests {
    private static let site = URL(string: "https://shop.example/cart")!
    private static let origin = "https://shop.example"

    private func withSession(_ body: (BrowserSession, BrowserWindowModel) throws -> Void) throws {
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
        try body(session, window)
    }

    /// A selected tab on the shop's page, with its first document committed.
    private func openSource(in session: BrowserSession, window: BrowserWindowModel) -> Tab {
        let source = session.openTab(url: Self.site, in: window.currentSpaceID, select: false)
        window.selectTab(source.id)
        source.webContents(source.webContents, didCommitDocumentAt: Self.site)
        return source
    }

    /// The page of `source` opens a popup window to pay.example, with or without the user's gesture.
    @discardableResult
    private func openPopup(from source: Tab, gesture: Bool, disposition: EngineNavigationDisposition = .newPopup, isLink: Bool = false) -> PageStub {
        let page = PageStub(engine: .chromium, url: URL(string: "https://pay.example/start"))
        page.canSetAudioMuted = true
        source.webContents(source.webContents, didCreateNewWebContents: page, targetURL: page.url, disposition: disposition, isUserInitiatedLink: isLink, isUserInitiated: gesture)
        return page
    }

    private func isShown(_ page: PageStub, in session: BrowserSession, window: BrowserWindowModel) -> Bool {
        window.preview?.webContents === page || session.allTabs.contains { $0.webContents === page }
    }

    // MARK: Policy

    @Test func thePolicyDecidesEachWindowByTheSitesAnswer() {
        typealias P = PopupPolicy
        #expect(P.action(for: .block, isAgentTab: false, isUserInitiatedLink: false, isUserInitiated: true) == .refuse)
        #expect(P.action(for: .block, isAgentTab: false, isUserInitiatedLink: true, isUserInitiated: true) == .open)
        #expect(P.action(for: .ask, isAgentTab: false, isUserInitiatedLink: false, isUserInitiated: false) == .hold)
        #expect(P.action(for: .ask, isAgentTab: false, isUserInitiatedLink: false, isUserInitiated: true) == .open)
        #expect(P.action(for: .allow, isAgentTab: false, isUserInitiatedLink: false, isUserInitiated: false) == .open)
        // An agent's tab follows its session's mode alone.
        #expect(P.action(for: .ask, isAgentTab: true, isUserInitiatedLink: false, isUserInitiated: false) == .open)
        #expect(P.action(for: .block, isAgentTab: true, isUserInitiatedLink: false, isUserInitiated: true) == .open)
        #expect(P.Choice(nil) == .ask && P.Choice(.deny) == .block && P.Choice(.allow) == .allow)
        #expect(P.Choice.ask.decision == nil && P.Choice.block.decision == .deny && P.Choice.allow.decision == .allow)
        #expect(P.Choice.allCases == [.block, .ask, .allow])
    }

    // MARK: Block

    /// A blocked site's page opens no window, also with the user's click, before the engine makes it or after; a link the user opens in a new tab still opens.
    @Test func blockRefusesGestureWindowsButNotLinks() throws {
        try withSession { session, window in
            let source = openSource(in: session, window: window)
            session.sitePermissions.set(.deny, for: [.popups], origin: Self.origin, in: source.personaID)
            let script = EngineNavigationAction(url: URL(string: "https://pay.example/")!, disposition: .newPopup, isUserInitiated: true)
            #expect(source.webContents(source.webContents, decidePolicyFor: script) == .cancel)
            let link = EngineNavigationAction(url: URL(string: "https://pay.example/")!, disposition: .newForegroundTab, isUserInitiated: true, isLinkActivation: true)
            #expect(source.webContents(source.webContents, decidePolicyFor: link) != .cancel)

            let refused = openPopup(from: source, gesture: true)
            #expect(!isShown(refused, in: session, window: window))
            #expect(source.heldPopups.entries.isEmpty)
            let opened = openPopup(from: source, gesture: true, disposition: .newForegroundTab, isLink: true)
            #expect(isShown(opened, in: session, window: window))
        }
    }

    // MARK: Ask

    /// A site without an answer opens a window the user's click opens at once, in Peek, and holds one without it, unseen.
    @Test func askHoldsWindowsWithoutAGestureAndOpensGestureWindows() throws {
        try withSession { session, window in
            let source = openSource(in: session, window: window)
            let held = openPopup(from: source, gesture: false)
            #expect(!isShown(held, in: session, window: window))
            #expect(source.heldPopups.entries.count == 1 && source.heldPopups.entries.first?.page === held)
            #expect(source.heldPopups.isExpanded)
            #expect(held.uiDelegate != nil && held.uiDelegate !== source)
            // A held page downloads nothing.
            #expect(held.uiDelegate?.webContents(held, shouldDownload: URL(string: "https://pay.example/file")!, hasPage: true) == false)

            let gesture = openPopup(from: source, gesture: true)
            #expect(window.preview?.webContents === gesture)
            #expect(source.heldPopups.entries.count == 1)
        }
    }

    /// Open sends a held window where a gesture window goes, Peek for a popup window over its opener, and Open All opens the rest.
    @Test func openingAHeldWindowShowsItAsAGestureWindow() throws {
        try withSession { session, window in
            let source = openSource(in: session, window: window)
            let first = openPopup(from: source, gesture: false)
            let second = openPopup(from: source, gesture: false, disposition: .newForegroundTab)
            #expect(source.heldPopups.entries.count == 2)
            source.openHeldPopup(try #require(source.heldPopups.entries.first).id)
            #expect(window.preview?.webContents === first)
            #expect(window.preview?.hostTabID == source.id)
            #expect(source.heldPopups.entries.count == 1)
            source.openHeldPopups()
            #expect(source.heldPopups.entries.isEmpty && !source.heldPopups.isExpanded)
            #expect(isShown(second, in: session, window: window))
            #expect(session.allTabs.first { $0.webContents === second }?.opener === source.webContents)
        }
    }

    /// A held page plays no sound while it waits, and gets its sound back when the user opens it; a page that was muted already stays muted.
    @Test func aHeldPageIsMutedUntilItOpens() throws {
        try withSession { session, window in
            let source = openSource(in: session, window: window)
            let held = openPopup(from: source, gesture: false)
            #expect(held.isAudioMuted)
            source.openHeldPopup(try #require(source.heldPopups.entries.first).id)
            #expect(window.preview?.webContents === held && !held.isAudioMuted)

            let model = HeldPopups()
            let quiet = PageStub(engine: .webKit, url: nil)
            quiet.canSetAudioMuted = true
            quiet.setAudioMuted(true)
            model.hold(quiet, targetURL: nil, disposition: .newPopup)
            _ = model.takeAll()
            #expect(quiet.isAudioMuted)
        }
    }

    /// A tab holds at most five windows: each one beyond them closes the oldest it holds.
    @Test func aTabHoldsAtMostFiveWindowsAndDropsTheOldest() {
        let model = HeldPopups { _, _ in {} }
        var closed: [ObjectIdentifier] = []
        model.close = { closed.append(ObjectIdentifier($0)) }
        let pages = (0..<7).map { _ in PageStub(engine: .chromium, url: nil) }
        pages.forEach { model.hold($0, targetURL: nil, disposition: .newPopup) }
        #expect(HeldPopups.maximumCount == 5)
        #expect(model.entries.map { ObjectIdentifier($0.page) } == pages.suffix(5).map(ObjectIdentifier.init))
        #expect(closed == pages.prefix(2).map(ObjectIdentifier.init))
        #expect(pages[0].uiDelegate == nil && pages[2].uiDelegate != nil)
    }

    /// Open on the notice of a split view's pane that is not selected shows the window: a popup window in Peek over the page area, with the pane's tab as its host, and a tab as the window's selected tab.
    @Test func openingFromAPaneThatIsNotSelectedShowsTheWindow() throws {
        try withSession { session, window in
            let source = openSource(in: session, window: window)
            let other = session.openTab(url: URL(string: "https://other.example/"), in: window.currentSpaceID, select: false)
            session.setSplitView([source.id, other.id], ofSpace: window.currentSpaceID)
            window.selectTab(other.id)
            window.updateShownTabs()
            #expect(window.shows(source) && window.selectedTabID == other.id)
            let sheet = openPopup(from: source, gesture: false)
            let page = openPopup(from: source, gesture: false, disposition: .newForegroundTab)
            source.openHeldPopup(try #require(source.heldPopups.entries.first).id)
            #expect(window.preview?.webContents === sheet && window.preview?.hostTabID == source.id)
            window.closePreview()
            source.openHeldPopups()
            let opened = try #require(session.allTabs.first { $0.webContents === page })
            #expect(window.selectedTabID == opened.id)
        }
    }

    /// The held windows go when the opener's page moves to another document, when its tab closes, and one by one when a held page closes itself.
    @Test func heldWindowsGoWithTheirOpenersDocumentAndTab() throws {
        try withSession { session, window in
            let source = openSource(in: session, window: window)
            let closing = openPopup(from: source, gesture: false)
            openPopup(from: source, gesture: false)
            closing.uiDelegate?.webContentsDidClose(closing)
            #expect(source.heldPopups.entries.count == 1)
            #expect(closing.uiDelegate == nil)

            source.webContents(source.webContents, didCommitDocumentAt: URL(string: "https://shop.example/next")!)
            #expect(source.heldPopups.entries.isEmpty)

            openPopup(from: source, gesture: false)
            #expect(source.heldPopups.entries.count == 1)
            #expect(session.closeTab(source, reason: .user))
            #expect(source.heldPopups.entries.isEmpty)
        }
    }

    /// Always Allow saves Allow for the site in the tab's Persona and opens what it held; the site's later windows open.
    @Test func alwaysAllowSavesTheAnswerAndOpensTheHeldWindows() throws {
        try withSession { session, window in
            let source = openSource(in: session, window: window)
            let held = openPopup(from: source, gesture: false)
            #expect(session.popupAnswerOrigin(of: source) == Self.origin)
            session.alwaysAllowPopups(of: source)
            #expect(session.sitePermissions.decision(for: .popups, origin: Self.origin, in: source.personaID) == .allow)
            #expect(window.preview?.webContents === held)
            #expect(source.heldPopups.entries.isEmpty)
            window.closePreview()
            let later = openPopup(from: source, gesture: false)
            #expect(isShown(later, in: session, window: window))
        }
    }

    /// A private tab keeps no answer, so its site asks: it holds a window without a gesture and offers no Always Allow.
    @Test func aPrivateTabAsksAndKeepsNoAnswer() throws {
        try withSession { session, _ in
            let window = session.makePrivateWindow()
            let tab = try #require(session.openPrivateTab(url: Self.site, in: window))
            session.sitePermissions.set(.allow, for: [.popups], origin: Self.origin, in: Persona.defaultID)
            #expect(session.popupAnswerOrigin(of: tab) == nil)
            let held = openPopup(from: tab, gesture: false)
            #expect(tab.heldPopups.entries.first?.page === held)
            #expect(!session.allTabs.contains { $0.webContents === held })
            tab.openHeldPopups()
            #expect(session.allTabs.contains { $0.webContents === held && $0.isPrivate })
        }
    }

    /// A page in Peek has no notice, so a window it opens without the user's gesture closes, and one with the gesture opens over it.
    @Test func aPageInPeekRefusesWindowsWithoutAGesture() throws {
        try withSession { session, window in
            let source = openSource(in: session, window: window)
            let pay = openPopup(from: source, gesture: true)
            let preview = try #require(window.preview)
            #expect(preview.webContents === pay)
            let quiet = PageStub(engine: .chromium, url: URL(string: "https://ads.example/")!)
            preview.webContents(pay, didCreateNewWebContents: quiet, targetURL: quiet.url, disposition: .newPopup, isUserInitiatedLink: false, isUserInitiated: false)
            #expect(!isShown(quiet, in: session, window: window))
            #expect(window.preview === preview)
            let consent = PageStub(engine: .chromium, url: URL(string: "https://pay.example/consent")!)
            preview.webContents(pay, didCreateNewWebContents: consent, targetURL: consent.url, disposition: .newPopup, isUserInitiatedLink: false, isUserInitiated: true)
            #expect(window.preview?.webContents === consent)
        }
    }

    // MARK: The notice

    /// The notice grows when a window is held, rests as the handle after a few seconds, grows again under the pointer, and goes once nothing is held.
    @Test func theNoticeGrowsThenRestsAndGoesWithTheLastWindow() {
        var pending: [(@MainActor () -> Void)] = []
        let model = HeldPopups { _, work in
            pending.append(work)
            return {}
        }
        var closed = 0
        model.close = { _ in closed += 1 }
        model.hold(PageStub(engine: .webKit, url: nil), targetURL: nil, disposition: .newPopup)
        #expect(model.isExpanded)
        pending.removeFirst()()
        #expect(!model.isExpanded && model.entries.count == 1)
        model.pointerDidEnter()
        #expect(model.isExpanded)
        model.pointerDidExit()
        pending.removeLast()()
        #expect(!model.isExpanded)
        model.discardAll()
        #expect(model.entries.isEmpty && closed == 1 && !model.isExpanded)
    }
}
