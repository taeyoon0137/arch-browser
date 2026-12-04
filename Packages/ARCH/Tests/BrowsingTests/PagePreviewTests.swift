import AppKit
import Agent
import ARCHEngine
@testable import Browsing
import Foundation
import Testing

@MainActor @Suite struct PagePreviewTests {
    private func withSession(registered: Bool = false, _ body: (BrowserSession, SessionTestEngine, BrowserWindowModel) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = EngineRegistry(defaults: defaults)
        let chromium = SessionTestEngine(kind: .chromium)
        registry.register(chromium)
        registry.register(SessionTestEngine(kind: .webKit))
        registry.defaultKind = .chromium
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let record = SessionSnapshot.WindowRecord(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true)
        let window = registered ? session.makeWindow(from: record, kind: .main) : BrowserWindowModel(session: session, record: record, kind: .main)
        // Keep registered windows off screen even when a command requests focus.
        if registered { window.nsWindow = nil }
        defer { if registered { session.windowWillClose(window) } }
        try body(session, chromium, window)
        #expect(session.windows.count == (registered ? 1 : 0))
    }

    @Test func aPreviewIsReusedOnlyForTheSameAddressPersonaAndRequestedEngine() throws {
        try withSession { session, chromium, window in
            let url = URL(string: "about:blank#shared")!
            let favorite = Favorite(url: url, title: "Shared", personaID: window.personaID)
            window.previewFavorite(favorite)
            let first = try #require(window.preview)
            window.previewFavorite(favorite)
            #expect(window.preview === first)

            let other = session.addPersona(named: "Work")
            let space = try #require(session.spaces.first { $0.resolvedPersonaID == other.id })
            let selected = session.openTab(url: URL(string: "about:blank#selected"), in: space.id, select: false, engine: .webKit)
            window.switchToSpace(space.id)
            #expect(window.selectedTab === selected)
            chromium.unavailableStorageID = other.id
            let otherFavorite = Favorite(url: url, title: "Shared", personaID: other.id)
            window.previewFavorite(otherFavorite)
            let second = try #require(window.preview)
            #expect(second !== first && second.personaID == other.id)
            #expect(second.webContents.engineKind == .webKit)
            window.previewFavorite(otherFavorite)
            #expect(window.preview === second)
            window.showPreview(of: url, engine: .webKit, in: other.id)
            #expect(window.preview !== second)
            #expect(window.selectedTab === selected && session.tabs.count == 1)
        }
    }

    @Test(arguments: [false, true]) func aFavoritePreviewOpenedAsATabKeepsItsLivePageAndRequestedEngine(recovered: Bool) throws {
        try withSession { session, chromium, window in
            let persona = session.addPersona(named: "Work")
            let space = try #require(session.spaces.first { $0.resolvedPersonaID == persona.id })
            window.switchToSpace(space.id)
            chromium.unavailableStorageID = persona.id
            let url = URL(string: "about:blank#favorite")!
            window.previewFavorite(Favorite(url: url, title: "Saved", personaID: persona.id))
            let preview = try #require(window.preview)
            #expect(preview.webContents.engineKind == .webKit)
            if recovered { chromium.unavailableStorageID = nil }
            window.openPreviewInTab()
            let tab = try #require(window.selectedTab)
            #expect(window.preview == nil && tab.url == url && tab.personaID == persona.id)
            #expect(tab.webContents === preview.webContents)
            #expect(tab.engineKind == .webKit)
            #expect(tab.preferredEngine == .chromium)
            try session.saveNow().get()
            #expect(SessionStore(directory: session.userDataDirectory, seal: .fixture).load()?.tabs.first?.engine == .chromium)
        }
    }

    @Test func openAsTabKeepsTheLivePageStateAndNativeOpenerInTheCurrentSpace() throws {
        try withSession { session, _, window in
            let openedURL = URL(string: "https://other.example/start")!
            let page = PageStub(engine: .chromium, url: openedURL)
            let opener = PageStub(engine: .chromium, url: URL(string: "https://source.example/"))
            window.showPreview(page, openedURL: openedURL, in: window.personaID, requestedEngine: .chromium, opener: opener)
            page.report(url: URL(string: "https://other.example/form"), title: "Edited page")
            page.restorableState = Data([1, 2, 3])
            page.zoomFactor = 1.5
            #expect(session.tabs.isEmpty)

            window.openPreviewInTab()

            let tab = try #require(window.selectedTab)
            #expect(window.preview == nil)
            #expect(tab.webContents === page && tab.opener === opener)
            #expect(page.uiDelegate === tab && page.navigationDelegate === tab)
            #expect(tab.spaceID == window.currentSpaceID && tab.personaID == window.personaID)
            #expect(tab.url == page.url && tab.title == "Edited page")
            #expect(page.restorableState == Data([1, 2, 3]) && page.zoomFactor == 1.5)
            #expect(page.loadedURLs.isEmpty)
            window.closePreview()
            #expect(session.tabs.count == 1 && tab.webContents === page)
        }
    }

    /// Open Here loads the address the preview shows now in the tab behind it and closes the preview, adding no tab.
    @Test func openHereLoadsThePreviewsAddressInTheTabBehindIt() throws {
        try withSession { session, _, window in
            window.openTab(url: URL(string: "https://source.example/")!)
            let tab = try #require(window.selectedTab)
            let navigation = try #require(tab.webContents.navigationController as? NavigationDouble)
            let openedURL = URL(string: "https://other.example/start")!
            let page = PageStub(engine: .chromium, url: openedURL)
            window.showPreview(page, openedURL: openedURL, in: window.personaID, requestedEngine: .chromium, opener: tab.webContents)
            page.report(url: URL(string: "https://other.example/moved"), title: "Moved")
            #expect(window.canOpenPreviewHere)

            window.openPreviewHere()

            #expect(window.preview == nil)
            #expect(navigation.loads == [URL(string: "https://other.example/moved")])
            #expect(session.tabs.count == 1 && window.selectedTab === tab)
        }
    }

    @Test func automaticPeekUsesLinksToAnotherSiteFromPinnedTabsOrFavorites() {
        let source = URL(string: "https://Example.COM./saved")!
        func peeks(_ destination: String, pinned: Bool = true, enabled: Bool = true, isUserInitiatedLink: Bool = true,
                   disposition: EngineNavigationDisposition = .newForegroundTab) -> Bool {
            PeekPolicy.shouldPeek(from: source, to: URL(string: destination), isPinnedOrFavorite: pinned,
                                  disposition: disposition, isUserInitiatedLink: isUserInitiatedLink, enabled: enabled)
        }
        #expect(PeekPolicy.automaticPeekByDefault)
        #expect(peeks("https://other.example/path"))
        #expect(peeks("https://other.example/path", disposition: .newBackgroundTab))
        // One site never peeks, in the tab or in a new one: another port, `www.`, or another host of one `SiteEquivalents` group.
        #expect(!peeks("http://example.com:8080/next"))
        #expect(!peeks("http://example.com:8080/next", disposition: .currentTab))
        #expect(!peeks("https://www.example.com/next"))
        func peeks(from source: String, to destination: String) -> Bool {
            PeekPolicy.shouldPeek(from: URL(string: source), to: URL(string: destination), isPinnedOrFavorite: true,
                                  disposition: .currentTab, isUserInitiatedLink: true, enabled: true)
        }
        #expect(!peeks(from: "https://api.slack.com/apps", to: "https://app.slack.com/client"))
        #expect(!peeks(from: "https://app.slack.com/client", to: "https://api.slack.com/apps"))
        // Another subdomain is another site.
        #expect(peeks("https://docs.example.com/next"))
        #expect(peeks(from: "https://a.example.com/", to: "https://b.example.com/"))
        #expect(peeks(from: "https://slack.com/", to: "https://app.slack.com/client"))
        #expect(peeks("https://example.org/next"))
        #expect(!peeks("https://other.example/path", pinned: false))
        #expect(!peeks("https://other.example/path", enabled: false))
        #expect(!peeks("https://other.example/path", isUserInitiatedLink: false))
        #expect(!peeks("https://other.example/path", isUserInitiatedLink: false, disposition: .newBackgroundTab))
        #expect(peeks("https://other.example/path", disposition: .currentTab))
        #expect(!peeks("https://other.example/path", disposition: .newPopup))
        #expect(!peeks("https://other.example/path", disposition: .newWindow))
        #expect(!peeks("file:///tmp/page.html"))
        #expect(!peeks("mailto:person@example.com"))
        #expect(!PeekPolicy.shouldPeek(from: nil, to: URL(string: "https://other.example"), isPinnedOrFavorite: true,
                                       disposition: .newForegroundTab, isUserInitiatedLink: true, enabled: true))
        #expect(!PeekPolicy.shouldPeek(from: URL(string: "about:blank"), to: URL(string: "https://other.example"), isPinnedOrFavorite: true,
                                       disposition: .newForegroundTab, isUserInitiatedLink: true, enabled: true))
    }

    @Test func openInPeekContextItemUsesTheLinkAndExcludesNonWebAddresses() throws {
        let page = PageStub(engine: .chromium, url: URL(string: "https://example.com"))
        let tab = Tab(id: UUID(), webContents: page, spaceID: nil, isPinned: false, personaID: UUID())
        var opened: URL?
        tab.previewLink = { opened = $0 }
        let link = URL(string: "https://example.com/next")!
        let menu = NSMenu()
        tab.webContents(page, willShowContextMenuFor: .init(linkURL: link), menu: menu)
        let item = try #require(menu.items.first { $0.title == "Open in Peek" })
        let action = try #require(item.action)
        _ = (item.target as AnyObject).perform(action, with: item)
        #expect(opened == link)
        tab.webContents(page, willShowContextMenuFor: .init(linkURL: URL(string: "mailto:person@example.com")), menu: menu)
        #expect(!menu.items.contains { $0.title == "Open in Peek" })
    }

    @Test(arguments: [EngineKind.chromium, .webKit]) func automaticPeekAdoptsTheEnginesPageFromPinnedTabsAndFavorites(engine: EngineKind) throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: PeekPolicy.automaticPeekKey)
        defaults.set(true, forKey: PeekPolicy.automaticPeekKey)
        defer { defaults.set(saved, forKey: PeekPolicy.automaticPeekKey) }
        try withSession(registered: true) { session, _, window in
            session.defaultEngine = engine
            for favorite in [false, true] {
                let sourceURL = URL(string: "https://source.example/saved")!
                let source: Tab
                if favorite {
                    let item = Favorite(url: sourceURL, title: "Saved", personaID: window.personaID)
                    session.addFavorites([item], in: window.personaID)
                    source = session.openTab(for: item)
                } else {
                    source = session.openTab(url: sourceURL, in: window.currentSpaceID, select: false)
                    source.isPinned = true
                }
                for disposition in [EngineNavigationDisposition.newForegroundTab, .newBackgroundTab] {
                    window.selectTab(source.id)
                    let count = session.allTabs.count
                    let page = PageStub(engine: engine, url: URL(string: "https://other.example/next"))
                    page.restorableState = Data([1, 2, 3])
                    source.webContents(source.webContents, didCreateNewWebContents: page, targetURL: page.url,
                                       disposition: disposition, isUserInitiatedLink: true)
                    let preview = try #require(window.preview)
                    #expect(preview.webContents === page && preview.opener === source.webContents)
                    #expect(window.selectedTab === source && session.allTabs.count == count)
                    window.openPreviewInTab()
                    #expect(window.selectedTab?.webContents === page && session.allTabs.count == count + 1)
                    #expect(window.selectedTab?.opener === source.webContents)
                    #expect(page.restorableState == Data([1, 2, 3]) && page.loadedURLs.isEmpty)
                }
                window.selectTab(source.id)
                let sameSite = PageStub(engine: engine, url: URL(string: "https://source.example/another"))
                source.webContents(source.webContents, didCreateNewWebContents: sameSite, targetURL: sameSite.url,
                                   disposition: .newBackgroundTab, isUserInitiatedLink: true)
                // A link to the same site opens as a tab of its own, in Peek's place: Peek is for leaving the site.
                #expect(window.preview == nil && window.selectedTab === source)
                #expect(session.allTabs.contains { $0.webContents === sameSite })
            }
        }
    }

    @Test(arguments: [EngineKind.chromium, .webKit]) func sameTabPeekRequiresVisiblePinnedOrFavoriteLinkWithoutRedirect(engine: EngineKind) throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: PeekPolicy.automaticPeekKey)
        defaults.set(true, forKey: PeekPolicy.automaticPeekKey)
        defer { defaults.set(saved, forKey: PeekPolicy.automaticPeekKey) }
        try withSession(registered: true) { session, _, window in
            for favorite in [false, true] {
                let sourceURL = URL(string: "https://source.example/saved")!
                let source: Tab
                if favorite {
                    let item = Favorite(url: sourceURL, title: "Saved", personaID: window.personaID)
                    session.addFavorites([item], in: window.personaID)
                    source = session.openTab(for: item)
                } else {
                    source = session.openTab(url: sourceURL, in: window.currentSpaceID, select: false, engine: engine)
                    source.isPinned = true
                }
                window.selectTab(source.id)
                @MainActor func decision(_ destination: String, gesture: Bool = true, link: Bool = true, redirect: Bool = false) -> EngineNavigationPolicy {
                    source.webContents(source.webContents, decidePolicyFor: .init(url: URL(string: destination)!, disposition: .currentTab,
                                                                                isUserInitiated: gesture, isLinkActivation: link, isRedirect: redirect))
                }
                #expect(decision("https://other.example/next") == .openLinkInNewTab)
                #expect(decision("http://source.example:8712/next") == .allow)
                #expect(decision("https://other.example/next", gesture: false) == .allow)
                #expect(decision("https://other.example/next", link: false) == .allow)
                #expect(decision("https://other.example/next", redirect: true) == .allow)
                defaults.set(false, forKey: PeekPolicy.automaticPeekKey)
                #expect(decision("https://other.example/next") == .allow)
                defaults.set(true, forKey: PeekPolicy.automaticPeekKey)
                let other = session.openTab(url: sourceURL, in: window.currentSpaceID, select: false, engine: engine)
                window.selectTab(other.id)
                #expect(decision("https://other.example/next") == .allow)
                window.selectTab(source.id)
                source.pageDownloads.holdUntilUserActs()
                #expect(decision("https://other.example/next") == .allow)
            }
        }
    }

    @Test func disabledAutomaticPeekAndOrdinaryTabsKeepTheRequestedTabDisposition() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: PeekPolicy.automaticPeekKey)
        defer { defaults.set(saved, forKey: PeekPolicy.automaticPeekKey) }
        try withSession(registered: true) { session, _, window in
            for engine in [EngineKind.chromium, .webKit] {
                let source = session.openTab(url: URL(string: "https://source.example/saved"), in: window.currentSpaceID,
                                             select: false, engine: engine)
                for (enabled, pinned) in [(false, true), (true, false)] {
                    defaults.set(enabled, forKey: PeekPolicy.automaticPeekKey)
                    source.isPinned = pinned
                    for disposition in [EngineNavigationDisposition.newForegroundTab, .newBackgroundTab] {
                        window.selectTab(source.id)
                        let page = PageStub(engine: engine, url: URL(string: "https://other.example/next"))
                        source.webContents(source.webContents, didCreateNewWebContents: page, targetURL: page.url,
                                           disposition: disposition, isUserInitiatedLink: true)
                        let opened = try #require(session.allTabs.first { $0.webContents === page })
                        #expect(window.preview == nil && opened.opener === source.webContents)
                        #expect(window.selectedTab === (disposition == .newBackgroundTab ? source : opened))
                        #expect(opened.isUnread == (disposition == .newBackgroundTab))
                        #expect(opened.engineKind == engine && page.loadedURLs.isEmpty)
                    }
                }
            }
        }
    }

    @Test func newTabAndWindowOpeningsKeepTheirLivePagesAndOpenersOutsidePeek() throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: PeekPolicy.automaticPeekKey)
        defaults.set(true, forKey: PeekPolicy.automaticPeekKey)
        defer { defaults.set(saved, forKey: PeekPolicy.automaticPeekKey) }
        try withSession(registered: true) { session, _, window in
            for favorite in [false, true] {
                let sourceURL = URL(string: "https://source.example/saved")!
                let source: Tab
                if favorite {
                    let item = Favorite(url: sourceURL, title: "Saved", personaID: window.personaID)
                    session.addFavorites([item], in: window.personaID)
                    source = session.openTab(for: item)
                } else {
                    source = session.openTab(url: sourceURL, in: window.currentSpaceID, select: false)
                    source.isPinned = true
                }
                for engine in [EngineKind.chromium, .webKit] {
                    for disposition in [EngineNavigationDisposition.newForegroundTab, .newBackgroundTab, .newWindow] {
                        window.selectTab(source.id)
                        let count = session.allTabs.count
                        let page = PageStub(engine: engine, url: URL(string: "https://login.example/authorize"))
                        page.restorableState = Data([1, 2, 3])
                        // No link evidence is the default, including a popup whose target URL is unknown.
                        source.webContents(source.webContents, didCreateNewWebContents: page, targetURL: nil, disposition: disposition)
                        let opened = try #require(session.allTabs.first { $0.webContents === page })
                        #expect(window.preview == nil && session.allTabs.count == count + 1)
                        #expect(opened.opener === source.webContents && opened.personaID == source.personaID)
                        #expect(opened.engineKind == engine && page.uiDelegate === opened && page.navigationDelegate === opened)
                        #expect(page.restorableState == Data([1, 2, 3]) && page.loadedURLs.isEmpty)
                        #expect(window.selectedTab === (disposition == .newBackgroundTab ? source : opened))
                        #expect(opened.isUnread == (disposition == .newBackgroundTab))
                    }
                }
            }
        }
    }

    @Test(arguments: [EngineKind.chromium, .webKit]) func scriptPopupsOpenInPeekOverTheirTabWithTheirOpener(engine: EngineKind) throws {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: PeekPolicy.automaticPeekKey)
        // A script's popup shows in Peek whatever the automatic Peek of links is set to.
        defaults.set(false, forKey: PeekPolicy.automaticPeekKey)
        defer { defaults.set(saved, forKey: PeekPolicy.automaticPeekKey) }
        try withSession(registered: true) { session, _, window in
            let source = session.openTab(url: URL(string: "https://site.example/login")!, in: window.currentSpaceID, select: false)
            window.selectTab(source.id)
            let count = session.allTabs.count
            let popup = PageStub(engine: engine, url: URL(string: "https://idp.example/login"))
            source.webContents(source.webContents, didCreateNewWebContents: popup, targetURL: popup.url, disposition: .newPopup)
            let preview = try #require(window.preview)
            #expect(preview.webContents === popup && preview.opener === source.webContents && preview.personaID == source.personaID)
            #expect(window.selectedTab === source && session.allTabs.count == count)

            // A popup that the popup opens shows over it, and the one under it shows again when it closes itself.
            let nested = PageStub(engine: engine, url: URL(string: "https://idp.example/consent"))
            preview.webContents(popup, didCreateNewWebContents: nested, targetURL: nested.url, disposition: .newPopup)
            let top = try #require(window.preview)
            #expect(top.webContents === nested && top.opener === popup && session.allTabs.count == count)
            top.webContentsDidClose(nested)
            #expect(window.preview === preview && session.allTabs.count == count)
            // The page closing itself, as `window.close()` or the end of a sign-in request does, closes the panel.
            preview.webContentsDidClose(popup)
            #expect(window.preview == nil && session.allTabs.count == count)

            // Open as Tab keeps the page and its opener, with the popup under it as a tab behind it.
            let first = PageStub(engine: engine, url: URL(string: "https://pay.example/start"))
            source.webContents(source.webContents, didCreateNewWebContents: first, targetURL: first.url, disposition: .newPopup)
            let second = PageStub(engine: engine, url: URL(string: "https://pay.example/confirm"))
            try #require(window.preview).webContents(first, didCreateNewWebContents: second, targetURL: second.url, disposition: .newPopup)
            window.openPreviewInTab()
            #expect(window.preview == nil && window.selectedTab?.webContents === second && window.selectedTab?.opener === first)
            #expect(session.allTabs.first { $0.webContents === first }?.opener === source.webContents && session.allTabs.count == count + 2)

            // A tab that no window shows keeps its popup as a tab of its own, as before.
            let hidden = session.openTab(url: URL(string: "https://other.example/login")!, in: window.currentSpaceID, select: false)
            let other = PageStub(engine: engine, url: URL(string: "https://idp.example/login"))
            hidden.webContents(hidden.webContents, didCreateNewWebContents: other, targetURL: other.url, disposition: .newPopup)
            #expect(window.preview == nil)
            #expect(session.allTabs.first { $0.webContents === other }?.opener === hidden.webContents)
        }
    }

    /// A popup of a tab's page asks as its tab would, on its own card under its own site, while the tab's own prompts wait under the panel; it waits while another tab is selected and shows again with its tab; Escape, Command-W, and Close take only the top popup away; and a popup that a covered popup opens joins the stack, while a page it opens as a tab takes the whole stack along as tabs.
    @Test(arguments: [EngineKind.chromium, .webKit]) func tabPopupsAskOnTheirCardFollowTheirTabAndCloseOneAtATime(engine: EngineKind) async throws {
        try withSession(registered: true) { session, _, window in
            let source = session.openTab(url: URL(string: "https://shop.example/cart")!, in: window.currentSpaceID, select: false)
            window.selectTab(source.id)
            let pay = PageStub(engine: engine, url: URL(string: "https://pay.example/start"))
            source.webContents(source.webContents, didCreateNewWebContents: pay, targetURL: pay.url, disposition: .newPopup)
            let preview = try #require(window.preview)
            #expect(preview.hostTab === source && preview.isTabPopup)

            // The popup's confirm() asks on the popup's card, naming the popup's site, and its answer reaches the page.
            var confirmed: Bool?
            preview.webContents(pay, didCommitDocumentAt: pay.url)
            preview.webContents(pay, runJavaScriptConfirm: "Pay?", frameOrigin: nil) { confirmed = $0 }
            let card = try #require(session.prompts.current(for: preview.promptID))
            #expect(card.content.identity.name.contains("pay.example") && session.prompts.current(for: source.id) == nil)
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "ok"))
            #expect(confirmed == true)

            // Another tab hides the popup with its page open, and its tab shows it again.
            let other = session.openTab(url: URL(string: "https://news.example/")!, in: window.currentSpaceID, select: false)
            window.selectTab(other.id)
            #expect(window.preview == nil && pay.uiDelegate === preview)
            window.selectTab(source.id)
            #expect(window.preview === preview)

            // A popup over it closes alone with Command-W, and the one under it shows again, ready.
            let consent = PageStub(engine: engine, url: URL(string: "https://pay.example/consent"))
            preview.webContents(pay, didCreateNewWebContents: consent, targetURL: consent.url, disposition: .newPopup)
            let top = try #require(window.preview)
            #expect(top.webContents === consent && top.hostTab === source)
            window.closeSelectedTab()
            #expect(window.preview === preview && preview.isPresentationReady && consent.uiDelegate == nil)

            // A covered popup's own popup joins the top of the stack.
            let third = PageStub(engine: engine, url: URL(string: "https://pay.example/3ds"))
            let again = PageStub(engine: engine, url: URL(string: "https://pay.example/consent"))
            preview.webContents(pay, didCreateNewWebContents: again, targetURL: again.url, disposition: .newPopup)
            let covering = try #require(window.preview)
            preview.webContents(pay, didCreateNewWebContents: third, targetURL: third.url, disposition: .newPopup)
            #expect(window.preview?.webContents === third)
            window.dismissPreview()
            #expect(window.preview === covering)
            window.dismissPreview()
            #expect(window.preview === preview)

            // A covered popup's page that opens a tab takes the whole stack along as tabs, each once, and the panel leaves.
            let count = session.allTabs.count
            let last = PageStub(engine: engine, url: URL(string: "https://pay.example/last"))
            let receipt = PageStub(engine: engine, url: URL(string: "https://pay.example/receipt"))
            preview.webContents(pay, didCreateNewWebContents: last, targetURL: last.url, disposition: .newPopup)
            preview.webContents(pay, didCreateNewWebContents: receipt, targetURL: receipt.url, disposition: .newForegroundTab)
            for page in [pay, last, receipt] {
                #expect(session.allTabs.filter { $0.webContents === page }.count == 1)
            }
            #expect(session.allTabs.count == count + 3 && window.selectedTab?.webContents === receipt)
        }
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    /// Opens a popup in Peek from a selected tab of the window and returns the tab, the popup's page, and its preview.
    private func openPopup(in session: BrowserSession, window: BrowserWindowModel, engine: EngineKind = .chromium, commits: Bool = true) throws -> (Tab, PageStub, PagePreview) {
        let source = session.openTab(url: URL(string: "https://shop.example/cart")!, in: window.currentSpaceID, select: false)
        window.selectTab(source.id)
        let pay = PageStub(engine: engine, url: URL(string: "https://pay.example/start"))
        source.webContents(source.webContents, didCreateNewWebContents: pay, targetURL: pay.url, disposition: .newPopup)
        let preview = try #require(window.preview)
        if commits { preview.webContents(pay, didCommitDocumentAt: pay.url) }
        return (source, pay, preview)
    }

    /// A tab's popups close with their tab from any path, also while they wait for it, and follow it to another window, where the first window gives them up.
    @Test func tabPopupsCloseWithTheirTabAndFollowItToAnotherWindow() throws {
        try withSession(registered: true) { session, _, window in
            let (source, pay, preview) = try openPopup(in: session, window: window)
            // Another window that takes the tab (window rule 2) shows its popup, and the first window's panel leaves the placeholder.
            let space = try #require(session.spaces.first)
            let second = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
            second.nsWindow = nil
            second.selectTab(source.id)
            #expect(window.preview == nil && second.preview === preview && pay.uiDelegate === preview)
            // Taking the tab back brings the popup back.
            window.selectTab(source.id)
            #expect(second.preview == nil && window.preview === preview)
            session.windowWillClose(second)
            #expect(window.preview === preview)

            // A popup that waits for its tab closes when the tab closes in the background.
            let other = session.openTab(url: URL(string: "https://news.example/")!, in: window.currentSpaceID, select: false)
            window.selectTab(other.id)
            #expect(window.preview == nil && session.parkedPopups[source.id]?.count == 1)
            #expect(session.closeTab(source, reason: .user))
            #expect(session.parkedPopups.isEmpty && pay.uiDelegate == nil)

            // A shown popup closes with its tab too.
            let (host, page, _) = try openPopup(in: session, window: window)
            #expect(session.closeTab(host, reason: .user))
            #expect(window.preview == nil && page.uiDelegate == nil)
        }
    }

    /// A link's preview leaves a tab's popups waiting under it, and closing it shows them again; a History item or a page read in the tab leaves them over it.
    @Test func aLinkPreviewDoesNotDiscardATabsPopups() throws {
        try withSession(registered: true) { session, _, window in
            let (source, pay, preview) = try openPopup(in: session, window: window)
            window.showPreview(of: URL(string: "https://docs.example/")!, engine: .chromium, in: source.personaID)
            let link = try #require(window.preview)
            #expect(link !== preview && !link.isTabPopup && pay.uiDelegate === preview && session.parkedPopups[source.id]?.first === preview)
            // The link's page closing, as the user's dismissal does after its fade, shows the popup again.
            link.didClose?()
            #expect(window.preview === preview && session.parkedPopups.isEmpty)
            window.showReadTab(source.id)
            #expect(window.preview === preview)
        }
    }

    /// A popup's open `confirm()` goes with its page when the popup becomes a tab, and its tab's row marks a popup's prompt, also while the popup waits.
    @Test func aPopupsPromptMarksItsTabAndMovesWithItsPage() throws {
        try withSession(registered: true) { session, _, window in
            let (source, pay, preview) = try openPopup(in: session, window: window)
            var confirmed: Bool?
            preview.webContents(pay, runJavaScriptConfirm: "Pay?", frameOrigin: nil) { confirmed = $0 }
            #expect(session.prompts.hasPrompt(for: source.id))
            let other = session.openTab(url: URL(string: "https://news.example/")!, in: window.currentSpaceID, select: false)
            window.selectTab(other.id)
            #expect(session.prompts.hasPrompt(for: source.id) && !session.prompts.hasPrompt(for: other.id))
            window.selectTab(source.id)
            window.openPreviewInTab()
            let tab = try #require(session.allTabs.first { $0.webContents === pay })
            let card = try #require(session.prompts.current(for: tab.id))
            #expect(confirmed == nil && session.prompts.current(for: preview.promptID) == nil && !session.prompts.hasPrompt(for: source.id))
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "ok"))
            #expect(confirmed == true)
        }
    }

    /// A popup's passkey request keeps its own steps, so its tab's page ending its own request does not void the popup's card.
    @Test func aPopupsPasskeyRequestIsItsOwn() throws {
        try withSession(registered: true) { session, _, window in
            let (source, pay, preview) = try openPopup(in: session, window: window)
            var answered: EnginePasskeyAnswer?
            _ = preview.webContents(pay, showPasskeyStep: EnginePasskeyStep(kind: .waiting, relyingPartyID: "pay.example", canStartOver: true)) { answered = $0 }
            let card = try #require(session.prompts.current(for: preview.promptID))
            source.webContentsDidEndPasskeyRequest(source.webContents)
            #expect(session.prompts.current(for: preview.promptID)?.id == card.id)
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: card.content.buttons.first?.id ?? "cancel"))
            #expect(answered != nil)
        }
    }

    /// A popup that only points at a file asks on its tab's card, which its own close leaves, and Allow downloads the file. A card over a popup that the popup's close ends asks again on its tab's, so the close refuses nothing.
    @Test func aPopupsDownloadAskIsNeverRefusedByItsClose() throws {
        try withSession(registered: true) { session, _, window in
            // A popup that has shown no page.
            let (source, pay, preview) = try openPopup(in: session, window: window, commits: false)
            let downloads = try #require(session.runtime(for: .chromium, in: source.personaID)).context.downloads
            source.webContents(source.webContents, didCommitDocumentAt: source.url)
            // The tab's page uses its first download.
            let first = PopupDownload(source.webContents)
            session.downloads(downloads, determineFilenameFor: first, defaultFilename: "a") { _ in first.isDecided = true }
            // The popup only points at a file.
            #expect(preview.webContents(pay, shouldDownload: URL(string: "https://pay.example/receipt.pdf")!, hasPage: false))
            // The session closes such a popup once the engine creates its download (`downloads(_:didCreate:)`); the test closes it below and leaves the file without a row, so the session asks no panel.
            let file = PopupDownload(pay)
            session.downloads(downloads, determineFilenameFor: file, defaultFilename: "receipt.pdf") { _ in file.isDecided = true }
            let card = try #require(session.prompts.current(for: source.id))
            #expect(session.prompts.current(for: preview.promptID) == nil)
            // The popup closes, as it does on the next turn of the run loop; the tab's card stays.
            preview.didClose?()
            #expect(window.preview == nil && session.prompts.current(for: source.id)?.id == card.id && !file.isDecided)
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "allow"))
            #expect(file.isDecided && !file.isRemoved)

            // Another popup asks on its own card; closing the popup asks again on the tab's card.
            let (host, page, popup) = try openPopup(in: session, window: window)
            host.webContents(host.webContents, didCommitDocumentAt: host.url)
            let used = PopupDownload(host.webContents)
            session.downloads(downloads, determineFilenameFor: used, defaultFilename: "a") { _ in used.isDecided = true }
            let later = PopupDownload(page)
            session.downloads(downloads, determineFilenameFor: later, defaultFilename: "b") { _ in later.isDecided = true }
            #expect(session.prompts.current(for: popup.promptID) != nil)
            popup.didClose?()
            let again = try #require(session.prompts.current(for: host.id))
            #expect(!later.isDecided)
            session.prompts.answer(again.id, with: PromptAnswer(buttonID: "allow"))
            #expect(later.isDecided && !later.isRemoved)
        }
    }

    /// A popup opened in one window keeps working in the window that took its tab after the first window closes: its prompts, its own popups, and its close.
    @Test func aPopupWorksInAnotherWindowAfterItsFirstWindowCloses() throws {
        try withSession(registered: true) { session, _, window in
            let space = try #require(session.spaces.first)
            let first = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
            first.nsWindow = nil
            let (source, pay, preview) = try openPopup(in: session, window: first)
            window.selectTab(source.id)
            #expect(window.preview === preview && first.preview == nil)
            session.windowWillClose(first)
            var confirmed: Bool?
            preview.webContents(pay, runJavaScriptConfirm: "Pay?", frameOrigin: nil) { confirmed = $0 }
            let card = try #require(session.prompts.current(for: preview.promptID))
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "ok"))
            #expect(confirmed == true)
            let consent = PageStub(engine: .chromium, url: URL(string: "https://pay.example/consent"))
            preview.webContents(pay, didCreateNewWebContents: consent, targetURL: consent.url, disposition: .newPopup)
            #expect(window.preview?.webContents === consent && first.preview == nil)
            window.preview?.didClose?()
            #expect(window.preview === preview && consent.uiDelegate == nil)
            preview.didClose?()
            #expect(window.preview == nil && pay.uiDelegate == nil)

            // A popup that waits for its tab and closes itself leaves its stack.
            let (host, page, waiting) = try openPopup(in: session, window: window)
            let other = session.openTab(url: URL(string: "https://news.example/")!, in: window.currentSpaceID, select: false)
            window.selectTab(other.id)
            #expect(session.parkedPopups[host.id]?.first === waiting)
            waiting.didClose?()
            #expect(session.parkedPopups.isEmpty && page.uiDelegate == nil)
        }
    }

    /// A tab whose popups wait for it is not unloaded behind them, so they keep their opener.
    @Test func aTabWithWaitingPopupsIsKeptFromUnloading() throws {
        try withSession(registered: true) { session, _, window in
            let (source, _, _) = try openPopup(in: session, window: window)
            let other = session.openTab(url: URL(string: "https://news.example/")!, in: window.currentSpaceID, select: false)
            window.selectTab(other.id)
            #expect(session.parkedPopups[source.id] != nil)
            #expect(session.unloadCandidate(source)?.exclusions.contains(.opener) == true)
        }
    }

    /// A popup's download question that ends because its tab closes, or because the tab that took its page closes, ends the downloads without asking again.
    @Test(arguments: [false, true]) func aPopupsDownloadAskEndsWithItsTab(adopted: Bool) throws {
        try withSession(registered: true) { session, _, window in
            let (host, page, popup) = try openPopup(in: session, window: window)
            let downloads = try #require(session.runtime(for: .chromium, in: host.personaID)).context.downloads
            host.webContents(host.webContents, didCommitDocumentAt: host.url)
            let used = PopupDownload(host.webContents)
            session.downloads(downloads, determineFilenameFor: used, defaultFilename: "a") { _ in used.isDecided = true }
            let later = PopupDownload(page)
            session.downloads(downloads, determineFilenameFor: later, defaultFilename: "b") { _ in later.isDecided = true }
            #expect(session.prompts.current(for: popup.promptID) != nil)
            if adopted {
                window.openPreviewInTab()
                let tab = try #require(session.allTabs.first { $0.webContents === page })
                #expect(session.prompts.current(for: tab.id) != nil)
                #expect(session.closeTab(tab, reason: .user))
                #expect(session.prompts.current(for: host.id) == nil && !session.prompts.hasPrompt(for: host.id))
            } else {
                #expect(session.closeTab(host, reason: .user))
            }
            // The download ends as not now: its name is decided without a file and it goes.
            #expect(later.isDecided && later.isRemoved)
        }
    }

    /// Open Here closes a link's preview and shows the tab's waiting popups again.
    @Test func openHereShowsTheTabsWaitingPopups() throws {
        try withSession(registered: true) { session, _, window in
            let (source, _, preview) = try openPopup(in: session, window: window)
            window.showPreview(of: URL(string: "https://docs.example/")!, engine: .chromium, in: source.personaID)
            #expect(window.preview !== preview && session.parkedPopups[source.id]?.first === preview)
            window.openPreviewHere()
            #expect(window.preview === preview && session.parkedPopups.isEmpty)
        }
    }

    /// An agent's file chooser for a popup's page goes with the page to the tab that takes it, and ends when that tab closes.
    @Test func aPopupsAgentFileChooserMovesWithItsPage() throws {
        try withSession(registered: true) { session, _, window in
            let monitor = PopupAgentMonitor()
            session.agentMonitor = monitor
            let (source, pay, preview) = try openPopup(in: session, window: window)
            var chosen: [URL]?? = .none
            session.chooseFiles(inAgentTab: source, owner: UUID(), request: EngineFileChooserRequest(mode: .openFile, acceptedTypes: []), key: preview.promptID) { chosen = .some($0) }
            #expect(monitor.choosers.count == 1)
            window.openPreviewInTab()
            let tab = try #require(session.allTabs.first { $0.webContents === pay })
            #expect(chosen == .none)
            #expect(session.closeTab(tab, reason: .user))
            #expect(chosen == .some(nil))
        }
    }

    /// A favorite tab that a synced pin takes over closes its popups.
    @Test func aFavoriteTabYieldingItsIDClosesItsPopups() throws {
        try withSession(registered: true) { session, _, window in
            let (source, pay, _) = try openPopup(in: session, window: window)
            session.addFavorite(source)
            #expect(session.favoriteTabs.values.contains { $0 === source })
            let state = session.sidebarSyncState
            let space = try #require(state.spaces.first)
            let pin = SidebarSyncState.PinnedTab(id: source.id, personaID: source.personaID, spaceID: space.id, folderID: nil,
                                                 savedPage: SavedPage(url: URL(string: "https://shop.example/cart")!, title: ""), customTitle: nil, engine: .chromium)
            session.applySidebarSync(SidebarSyncState(personas: state.personas, spaces: state.spaces, folders: state.folders, favorites: state.favorites,
                                                      pinnedTabs: state.pinnedTabs + [pin]), deletions: .init())
            #expect(pay.uiDelegate == nil && session.parkedPopups.isEmpty && window.preview?.hostTabID != source.id)
        }
    }

    /// A popup's page that moves to another site may offer another app again; on the same site its refusal stays.
    @Test func aPopupsExternalAppRefusalEndsOnAnotherSite() throws {
        try withSession(registered: true) { session, _, window in
            let (_, pay, preview) = try openPopup(in: session, window: window)
            let site = Tab.declineSite(of: pay.url)
            preview.requests.declinedExternalAppSite = site
            preview.webContentsDidChangeURL(PageStub(engine: .chromium, url: URL(string: "https://pay.example/next")))
            #expect(preview.requests.declinedExternalAppSite == site)
            preview.webContentsDidChangeURL(PageStub(engine: .chromium, url: URL(string: "https://other.example/")))
            #expect(preview.requests.declinedExternalAppSite == nil)
        }
    }

    /// The backdrop of a tab's popup takes clicks only inside the page frame's rounded corners.
    @Test func aPopupsBackdropTakesClicksInsideItsRoundedFrame() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let sink = BackdropClickSink.SinkView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        container.addSubview(sink)
        #expect(sink.hitTest(NSPoint(x: 100, y: 100)) === sink)
        #expect(sink.hitTest(NSPoint(x: 0.5, y: 0.5)) == nil)
        #expect(sink.hitTest(NSPoint(x: 199.5, y: 199.5)) == nil)
        // Its corners follow the continuous curve that clips the page area, point for point.
        let shape = PageFrameShape().path(in: sink.bounds)
        for x in stride(from: 0.25, to: 12, by: 0.5) {
            for y in stride(from: 0.25, to: 12, by: 0.5) {
                #expect((sink.hitTest(NSPoint(x: x, y: y)) === sink) == shape.contains(CGPoint(x: x, y: y)))
            }
        }
    }

    /// A popup to an address that a site rule names opens as a tab of the opener's space with its opener, not in Peek.
    @Test func aPopupThatASiteRuleNamesOpensAsATab() throws {
        try withSession(registered: true) { session, _, window in
            let space = try #require(session.spaces.first)
            try session.siteRules.save(SiteRule(host: "mail.example.org", spaceID: space.id, personaID: space.resolvedPersonaID))
            let source = session.openTab(url: URL(string: "https://site.example/")!, in: window.currentSpaceID, select: false)
            window.selectTab(source.id)
            let popup = PageStub(engine: .chromium, url: URL(string: "https://mail.example.org/compose"))
            source.webContents(source.webContents, didCreateNewWebContents: popup, targetURL: popup.url, disposition: .newPopup)
            #expect(window.preview == nil)
            #expect(session.allTabs.first { $0.webContents === popup }?.opener === source.webContents)
        }
    }

    @Test func shiftPeekRequiresBothAUserGestureAndLinkActivation() async throws {
        let link = URL(string: "https://other.example/next")!
        for engine in [EngineKind.chromium, .webKit] {
            let page = PageStub(engine: engine, url: URL(string: "https://source.example"))
            let tab = Tab(id: UUID(), webContents: page, spaceID: UUID(), isPinned: false, personaID: UUID())
            var previews: [URL] = []
            tab.previewLink = { previews.append($0) }
            for gesture in [false, true] {
                for linkActivation in [false, true] {
                    let action = EngineNavigationAction(url: link, disposition: .newWindow, isUserInitiated: gesture,
                                                        isLinkActivation: linkActivation)
                    #expect(tab.webContents(page, decidePolicyFor: action) == (gesture && linkActivation ? .cancel : .allow))
                }
            }
            // A user gesture alone, as with a button that calls window.open, is not a Shift-clicked link.
            let unknown = EngineNavigationAction(url: link, disposition: .newWindow, isUserInitiated: true)
            #expect(tab.webContents(page, decidePolicyFor: unknown) == .allow)
            for disposition in [EngineNavigationDisposition.currentTab, .newPopup] {
                let action = EngineNavigationAction(url: link, disposition: disposition, isUserInitiated: true, isLinkActivation: true)
                #expect(tab.webContents(page, decidePolicyFor: action) == .allow)
            }
            // Command or middle-button clicks, also with Shift, use the tab-opening path rather than explicit Peek.
            tab.openNewTab = { _, _, _, _ in }
            for disposition in [EngineNavigationDisposition.newBackgroundTab, .newForegroundTab] {
                let action = EngineNavigationAction(url: link, disposition: disposition, isUserInitiated: true,
                                                    isLinkActivation: true, opensLinkInNewTab: true)
                #expect(tab.webContents(page, decidePolicyFor: action) == .openLinkInNewTab)
            }
            for url in [URL(string: "file:///tmp/page.html")!, URL(string: "mailto:person@example.com")!] {
                let action = EngineNavigationAction(url: url, disposition: .newWindow, isUserInitiated: true, isLinkActivation: true)
                #expect(tab.webContents(page, decidePolicyFor: action) == .allow)
            }
            #expect(previews.isEmpty)
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            #expect(previews == [link])
        }
    }

    @Test func openAsTabFromSmallWindowUsesARegularWindowWithoutReloading() throws {
        try withSession(registered: true) { session, _, regular in
            let small = BrowserWindowModel(session: session, record: .init(id: UUID(), frame: nil, currentSpaceID: regular.currentSpaceID,
                                                                          selectedTabID: nil, isSidebarVisible: false), kind: .small)
            let page = PageStub(engine: .chromium, url: URL(string: "https://example.com/form"))
            small.showPreview(page, openedURL: page.url!, in: small.personaID, requestedEngine: .chromium)
            small.openPreviewInTab()
            let tab = try #require(regular.selectedTab)
            #expect(tab.webContents === page && tab.spaceID == small.currentSpaceID)
            #expect(!tab.isInSmallWindow && small.preview == nil)
            #expect(session.windows.count == 1 && page.loadedURLs.isEmpty)
        }
    }

    @Test func retiringPreviewHostCannotReclaimOrDetachThePromotedPage() {
        let preview = WebContentsHostView.ContainerView(frame: .init(x: 0, y: 0, width: 320, height: 200))
        let tab = WebContentsHostView.ContainerView(frame: .init(x: 0, y: 0, width: 640, height: 480))
        let page = NSView()
        preview.setContentView(page)
        tab.setContentView(page)
        // The outgoing SwiftUI subtree may receive one last update after the destination mounts.
        preview.setContentView(page)
        #expect(page.superview === tab && page.frame == tab.bounds)
        WebContentsHostView.dismantleNSView(preview, coordinator: ())
        #expect(page.superview === tab)
        let replacement = NSView()
        tab.setContentView(replacement)
        #expect(page.superview == nil && replacement.superview === tab)
    }

    @Test func escapeWaitsForThePageToFinishComposingText() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        let monitor = PreviewDismissal.MonitorView()
        let page = ComposingPageView()
        window.contentView?.addSubview(monitor)
        window.contentView?.addSubview(page)
        #expect(window.makeFirstResponder(page) && !window.isVisible)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                  context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        #expect(monitor.closesOnEscape(escape))
        page.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(!monitor.closesOnEscape(escape))
        page.unmarkText()
        #expect(monitor.closesOnEscape(escape))
        monitor.ignoresEscape = { true }
        #expect(!monitor.closesOnEscape(escape))
    }

    @Test func dismissalClicksStayInThePreviewWindowAndOutsideItsPanel() throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        let monitor = PreviewDismissal.MonitorView(frame: .init(x: 32, y: 32, width: 256, height: 136))
        window.contentView?.addSubview(monitor)
        func click(_ point: NSPoint, number: Int? = nil) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                            windowNumber: number ?? window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        #expect(monitor.closesOnClick(try click(.init(x: 10, y: 10))))
        #expect(!monitor.closesOnClick(try click(.init(x: 100, y: 100))))
        #expect(!monitor.closesOnClick(try click(.init(x: 10, y: 10), number: 0)))
        #expect(!window.isVisible)
    }

    @Test func peekTakesKeyboardFocusFromTheCoveredPageAfterItsViewAttaches() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine(kind: .webKit))
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let model = BrowserWindowModel(session: session, record: .init(id: UUID(), frame: nil, currentSpaceID: space.id,
                                                                      selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let source = session.openTab(url: URL(string: "about:blank#source"), in: space.id, select: false, engine: .webKit)
        model.selectTab(source.id)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 320, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        model.nsWindow = window
        let sourceField = ComposingPageView(), previewField = ComposingPageView()
        source.webContents.view.addSubview(sourceField)
        window.contentView?.addSubview(source.webContents.view)
        #expect(window.makeFirstResponder(sourceField))
        let page = PageStub(engine: .webKit, url: URL(string: "https://example.com"))
        page.view.addSubview(previewField)
        model.showPreview(page, openedURL: page.url!, in: model.personaID, requestedEngine: .webKit)
        #expect(window.firstResponder !== sourceField)
        window.contentView?.addSubview(page.view)
        model.focusPage()
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        #expect(window.firstResponder === previewField && !window.isVisible)
        model.closePreview()
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        #expect(window.firstResponder === sourceField && !window.isVisible)
    }

    @Test func promotingAPreviewForItsPopupKeepsTheNativeOpenerAndPopupEngines() throws {
        try withSession { session, chromium, window in
            let persona = session.addPersona(named: "Work")
            let space = try #require(session.spaces.first { $0.resolvedPersonaID == persona.id })
            window.switchToSpace(space.id)
            chromium.unavailableStorageID = persona.id
            window.previewFavorite(Favorite(url: URL(string: "about:blank#opener")!, title: "Opener", personaID: persona.id))
            let preview = try #require(window.preview)
            let popup = PageStub(engine: .webKit, url: URL(string: "about:blank#popup"))
            chromium.unavailableStorageID = nil
            preview.webContents(preview.webContents, didCreateNewWebContents: popup, targetURL: popup.url, disposition: .newWindow)
            let opener = try #require(session.tabs.first { $0.webContents === preview.webContents })
            let opened = try #require(window.selectedTab)
            #expect(opener.engineKind == .webKit && opener.preferredEngine == .chromium)
            #expect(opened.webContents === popup && opened.opener === preview.webContents)
            #expect(opened.engineKind == .webKit && opened.preferredEngine == .chromium)
            #expect(opened.personaID == persona.id && opener.personaID == persona.id)
        }
    }
}

/// The field editor in an engine view adopts the input client protocol without being an NSTextView.
private final class ComposingPageView: NSView, NSTextInputClient {
    override var acceptsFirstResponder: Bool { true }
    private var markedText = ""
    func setMarkedText(_ text: Any, selectedRange: NSRange, replacementRange: NSRange) { markedText = text as? String ?? "" }
    func unmarkText() { markedText = "" }
    func hasMarkedText() -> Bool { !markedText.isEmpty }
    func markedRange() -> NSRange { NSRange(location: hasMarkedText() ? 0 : NSNotFound, length: markedText.utf16.count) }
    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }
    func insertText(_ text: Any, replacementRange: NSRange) { unmarkText() }
    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
    func characterIndex(for point: NSPoint) -> Int { 0 }
}

/// A download that a test's page starts, which the session admits or refuses.
private final class PopupDownload: EngineDownloadItem {
    let sourceURL = URL(string: "https://pay.example/receipt.pdf")!
    var requestURL: URL { sourceURL }
    let pageURL: URL? = nil
    let webContents: (any EngineWebContents)?
    var targetPath: URL?
    var state: EngineDownloadState = .inProgress
    var completedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var isDecided = false
    private(set) var isRemoved = false

    init(_ webContents: any EngineWebContents) { self.webContents = webContents }

    func pause() { state = .paused }
    func resume() { state = .inProgress }
    func cancel() { state = .cancelled }
    func remove() { isRemoved = true }
}

/// An agents' service that keeps the file choosers the session hands it.
private final class PopupAgentMonitor: AgentTabMonitor {
    private(set) var choosers: [AgentFileChooser] = []
    func userDocumentDidEnd(in tabID: UUID, document: UUID) {}
    func userTabAddressDidChange(_ tabID: UUID) {}
    func agentTab(_ tab: Tab, owner: UUID, mayLoad url: URL, kind: AgentLoadKind) -> Bool { true }
    func agentTab(_ tab: Tab, owner: UUID, mayDownload url: URL) -> Bool { false }
    func agentTab(_ tab: Tab, owner: UUID, decides step: AgentPolicyStep) -> AgentDecision { .deny(.p8) }
    func agentTab(_ tab: Tab, owner: UUID, choosesFiles chooser: AgentFileChooser) { choosers.append(chooser) }
    func agentTab(_ tab: Tab, owner: UUID, didReport report: AgentTabReport) {}
    func agentTabDidClose(_ tab: Tab, owner: UUID) {}
}
