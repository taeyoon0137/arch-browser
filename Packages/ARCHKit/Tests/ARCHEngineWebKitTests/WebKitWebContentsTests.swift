// Tests how a WebKit page reaches its web contents.
// A tab's or popup's web view knows the web contents that made it.
// A page opens a popup only from a user gesture, unless the app allows pop-ups on its site.
// A popup shares its opener's page script list.
// A page script's message reaches the page script delegate of that web contents.
// The favicon lookup reads the page's declared icon from the app's own world.
// A page that changes its icon link after loading gets the new icon; an icon that fails to load leaves the previous one.
// Find counts only the matches WebKit's find sees.
// Closing all of a browser's web contents ends each page.
// The tests use a private profile that keeps nothing on disk.
// They load no page from the network.
import ARCHEngine
@testable import ARCHEngineWebKit
import Foundation
import Testing

@MainActor @Suite struct WebKitWebContentsTests {
    private let application: WebKitApplication
    private let context: WebKitBrowserContext
    private let browser: any EngineBrowser

    init() throws {
        let folder = FileManager.default.temporaryDirectory
        application = try #require(WebKitEngine().makeApplication(configuration: EngineApplicationConfiguration(userDataDirectory: folder, cacheDirectory: folder)) as? WebKitApplication)
        context = application.makeBrowserContext(storageIdentifier: nil, dataStore: .nonPersistent())
        browser = application.createBrowser(context: context)
    }

    /// A placement's zoom shows in the web view's own `pageZoom` in place of the site's zoom, which keeps its value meanwhile, a change to it included, and shows again once the placement's zoom is cleared.
    @Test func placementZoomShowsApartFromTheSiteZoom() throws {
        let page = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        page.zoomFactor = 1.25
        page.placementZoom = 0.67
        #expect(page.webView.pageZoom == 0.67 && page.zoomFactor == 1.25)
        page.zoomFactor = 1.5
        #expect(page.webView.pageZoom == 0.67 && page.zoomFactor == 1.5)
        page.placementZoom = nil
        #expect(page.webView.pageZoom == 1.5 && page.zoomFactor == 1.5)
    }

    @Test(arguments: [false, true]) func reloadingARestoredLocalFileThatHasReturned(_ withoutCache: Bool) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let earlier = directory.appendingPathComponent("earlier.html")
        let file = directory.appendingPathComponent("notes.html")
        try Data("<title>Earlier</title>".utf8).write(to: earlier)
        try Data("<title>Original</title>".utf8).write(to: file)
        let first = try #require(browser.createWebContents(EngineWebContentsConfiguration(initialURL: earlier)) as? WebKitWebContents)
        try #require(await eventually { first.webView.title == "Earlier" && !first.isLoading })
        first.navigationController.load(URLRequest(url: file))
        try #require(await eventually { first.webView.title == "Original" && !first.isLoading })
        let state = try #require(first.restorableState)
        browser.closeWebContents(first)
        try FileManager.default.removeItem(at: file)
        let restored = try #require(browser.createWebContents(EngineWebContentsConfiguration(initialURL: file, restorableState: state)) as? WebKitWebContents)
        try #require(await eventually { !restored.webView.isLoading && restored.webView.url == nil && restored.webView.backForwardList.currentItem?.url == file })
        #expect(restored.url == file)
        try Data("<title>Returned</title>".utf8).write(to: file)
        if withoutCache { restored.navigationController.reloadWithoutCache() } else { restored.navigationController.reload() }
        #expect(await eventually { restored.webView.title == "Returned" && !restored.isLoading })
        #expect(restored.url == file)
        #expect(restored.webView.backForwardList.backList.map(\.url) == [earlier])
    }

    @Test func eachWebViewKnowsItsWebContents() throws {
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        let popup = WebKitWebContents(parentConfiguration: tab.webView.configuration, extensionBaseURL: nil, context: context)
        #expect((tab.webView as? WebKitWebView)?.contents === tab)
        #expect((popup.webView as? WebKitWebView)?.contents === popup)
    }

    /// A popup uses its opener's content controller.
    /// The two report that they share one list of page scripts.
    /// Another web contents has its own list.
    @Test func aPopupSharesItsOpenersPageScriptList() throws {
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        let other = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        let popup = WebKitWebContents(parentConfiguration: tab.webView.configuration, extensionBaseURL: nil, context: context)
        #expect(popup.pageScriptListID == tab.pageScriptListID && other.pageScriptListID != tab.pageScriptListID)
        let script = EnginePageScript(world: "test", source: "(channel) => {}", injectionTime: .documentEnd, mainFrameOnly: true)
        popup.setPageScripts([script])
        #expect(tab.userContent.pageScripts == [script] && other.userContent.pageScripts.isEmpty)
    }

    /// A page without a web address opens a window only from a user gesture.
    /// Its own script at load opens none.
    /// A script that the app runs with a gesture, as `evaluateJavaScript` does, opens one.
    /// That window reaches the UI delegate.
    @Test func aPageOpensAWindowOnlyFromAUserGesture() async throws {
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        let recorder = PopupRecorder()
        tab.uiDelegate = recorder
        tab.webView.loadHTMLString("<!doctype html><script>document.title = window.open('about:blank') ? 'opened' : 'blocked'</script>", baseURL: nil)
        #expect(await eventually { tab.webView.title == "blocked" })
        #expect(recorder.popups.isEmpty)
        let result = try await tab.webView.evaluateJavaScript("window.open('about:blank') ? 'opened' : 'blocked'") as? String
        #expect(result == "opened")
        #expect(recorder.popups.count == 1)
    }

    /// A site the app allows pop-ups on opens a window from its own script at load, from its first page on; once the app blocks the site, its page opens none, and once the answer goes, the site asks: its page opens the window again, which reaches the UI delegate as not the user's, so the app can hold it. A server on the loopback address serves the site.
    @Test func sitesThatAllowOrAskOpenWindowsWithoutAGestureAndBlockedSitesOpenNone() async throws {
        let opening = "<!doctype html><script>document.title = window.open('about:blank') ? 'opened' : 'blocked'</script>"
        let server = try await LoopbackServer.start(routes: ["/page": .page(opening)])
        defer { server.stop() }
        #expect(WebKitPopupGestureAPI.isAllowed)
        context.setRememberedPermission(true, for: .popups, origin: server.url(""))
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        let recorder = PopupRecorder()
        tab.uiDelegate = recorder
        tab.navigationController.load(URLRequest(url: server.url("/page")))
        #expect(await eventually { tab.webView.title == "opened" })
        #expect(recorder.popups.count == 1)

        context.setRememberedPermission(false, for: .popups, origin: server.url(""))
        #expect(!tab.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        tab.navigationController.reload()
        #expect(await eventually { tab.webView.title == "blocked" })
        #expect(recorder.popups.count == 1)

        context.setRememberedPermission(nil, for: .popups, origin: server.url(""))
        #expect(tab.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        tab.navigationController.reload()
        #expect(await eventually { tab.webView.title == "opened" })
        #expect(recorder.popups.count == 2)
        #expect(recorder.gestures.last == false)
    }

    /// The pop-up answers are kept by origin: the scheme, the host in lowercase, and a port other than the scheme's default. Pages without a web address have none, so they never open windows without a gesture.
    @Test func popUpAnswersAreKeptByOrigin() throws {
        #expect(WebKitBrowserContext.popupOrigin(of: try #require(URL(string: "HTTPS://Example.com:443/a?b"))) == "https://example.com")
        #expect(WebKitBrowserContext.popupOrigin(of: try #require(URL(string: "http://example.com:8080/"))) == "http://example.com:8080")
        #expect(WebKitBrowserContext.popupOrigin(of: try #require(URL(string: "about:blank"))) == nil)
        context.setRememberedPermission(true, for: .popups, origin: try #require(URL(string: "https://example.com")))
        context.setRememberedPermission(true, for: .camera, origin: try #require(URL(string: "https://camera.example")))
        #expect(context.allowsPopups(at: URL(string: "https://example.com/other")))
        context.setRememberedPermission(false, for: .popups, origin: try #require(URL(string: "http://example.com")))
        #expect(!context.allowsPopups(at: URL(string: "http://example.com/")))
        // A site without an answer asks, which lets its windows reach the app.
        #expect(context.allowsPopups(at: URL(string: "https://camera.example/")))
        #expect(!context.allowsPopups(at: nil))
    }

    /// A window counts as the user's while its page may open none on its own, and otherwise as WebKit records it while the flags allow reading the record. Without the flags, as after they went off under a page that loaded with them, or without a record, only a site the user allowed pop-ups on counts its windows as the user's, so the others wait for the user instead of opening.
    @Test func aWindowCountsAsTheUsersOnlyAsFarAsTheFlagsAndTheSitesAnswerSay() {
        typealias API = WebKitPopupGestureAPI
        #expect(API.isUserInitiated(canOpenWindowsAutomatically: false, isAllowed: false, recorded: nil, siteAllows: false))
        #expect(!API.isUserInitiated(canOpenWindowsAutomatically: true, isAllowed: true, recorded: false, siteAllows: true))
        #expect(API.isUserInitiated(canOpenWindowsAutomatically: true, isAllowed: true, recorded: true, siteAllows: false))
        #expect(!API.isUserInitiated(canOpenWindowsAutomatically: true, isAllowed: false, recorded: nil, siteAllows: false))
        #expect(API.isUserInitiated(canOpenWindowsAutomatically: true, isAllowed: false, recorded: nil, siteAllows: true))
        #expect(!API.isUserInitiated(canOpenWindowsAutomatically: true, isAllowed: true, recorded: nil, siteAllows: false))
        let site = URL(string: "https://allowed.example/page")!
        #expect(!context.allowsAllPopups(at: site))
        context.setRememberedPermission(true, for: .popups, origin: site)
        #expect(context.allowsAllPopups(at: site) && !context.allowsAllPopups(at: nil))
    }

    /// A popup sets the pop-up rule for its own page without changing its opener's.
    @Test func aPopupsPageDoesNotChangeItsOpenersPopUpRule() throws {
        context.setRememberedPermission(true, for: .popups, origin: try #require(URL(string: "https://allowed.example")))
        context.setRememberedPermission(false, for: .popups, origin: try #require(URL(string: "https://other.example")))
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        tab.applyPopupSetting(for: URL(string: "https://allowed.example/"))
        let popup = WebKitWebContents(parentConfiguration: tab.webView.configuration, extensionBaseURL: nil, context: context)
        popup.applyPopupSetting(for: URL(string: "https://other.example/"))
        #expect(tab.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        #expect(!popup.webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
    }

    @Test func aPageScriptMessageReachesItsWebContents() async throws {
        let script = EnginePageScript(world: "test", source: "(channel) => { channel.send({ ready: true }); }", injectionTime: .documentEnd, mainFrameOnly: true)
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration(pageScripts: [script])) as? WebKitWebContents)
        let recorder = PageScriptRecorder()
        tab.pageScriptDelegate = recorder
        tab.webView.loadHTMLString("<!doctype html><title>Test</title>", baseURL: nil)
        #expect(await eventually { !recorder.messages.isEmpty })
        #expect(recorder.messages.first?.world == "test")
        #expect(recorder.messages.first?.json == #"{"ready":true}"#)
        #expect(recorder.sender === tab)
    }

    /// WebKit's find matches no text that spans two blocks.
    /// The count leaves such text out too.
    /// Text continues across inline elements.
    @Test func findCountsNoMatchAcrossBlocks() async throws {
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        tab.webView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        tab.webView.loadHTMLString("<!doctype html><body><p>foo</p><p>bar</p><p>foobar</p><span>foo</span><b>bar</b></body>", baseURL: nil)
        #expect(await eventually { !tab.webView.isLoading })
        var result: EngineFindResult?
        for _ in 0..<20 where result.map({ $0.numberOfMatches == 0 }) ?? true {
            result = await withCheckedContinuation { continuation in
                tab.find("foobar", forward: true, matchCase: false) { continuation.resume(returning: $0) }
            }
            if result?.numberOfMatches == 0 { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(result?.numberOfMatches == 2)
    }

    /// The favicon lookup runs in the app's own world.
    /// It still reads the page's declared icon, here a one-pixel image in a data address.
    @Test func theIconLookupReadsThePagesDeclaredIcon() async throws {
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        let icon = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        tab.webView.loadHTMLString("<!doctype html><title>Test</title><link rel=\"icon\" href=\"\(icon)\">", baseURL: nil)
        #expect(await eventually { tab.favicon != nil })
    }

    /// A loaded page replaces its icon link, as a page that counts unread items in its icon does.
    /// The tab shows the new icon; a replacement that does not decode leaves the previous one.
    /// The page's address names a host that never resolves, so the fallback to `/favicon.ico` loads nothing.
    @Test func aPageThatChangesItsIconLinkGetsTheNewIconAndKeepsItWhenTheNextFails() async throws {
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        let icon = { (width: Int) in "data:image/svg+xml;base64," + Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="\#(width)" height="16"><path d="M0 0h16v16H0z"/></svg>"#.utf8).base64EncodedString() }
        tab.webView.loadHTMLString("<!doctype html><title>Test</title><link rel=\"icon\" href=\"\(icon(16))\">", baseURL: URL(string: "https://favicon-test.invalid/")!)
        #expect(await eventually { tab.favicon?.size.width == 16 })
        _ = try await tab.webView.evaluateJavaScript("document.querySelector('link[rel=icon]').href = '\(icon(32))'; 0")
        #expect(await eventually { tab.favicon?.size.width == 32 })
        _ = try await tab.webView.evaluateJavaScript("document.querySelector('link[rel=icon]').href = 'data:image/png;base64,AAAA'; 0")
        try await Task.sleep(for: .seconds(1))
        #expect(tab.favicon?.size.width == 32)
    }

    @Test func closingAllWebContentsEndsEachPage() throws {
        let tabs = try (0..<2).map { _ in try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents) }
        browser.closeAllWebContents()
        for tab in tabs {
            #expect(tab.bridge == nil)
            #expect(tab.webView.superview == nil)
        }
    }

    private final class PopupRecorder: EngineWebContentsUIDelegate {
        private(set) var popups: [any EngineWebContents] = []
        /// Whether each window came from the user's gesture.
        private(set) var gestures: [Bool] = []

        func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool) {
            popups.append(newWebContents)
        }

        func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool, isUserInitiated: Bool) {
            gestures.append(isUserInitiated)
            self.webContents(webContents, didCreateNewWebContents: newWebContents, targetURL: targetURL, disposition: disposition, isUserInitiatedLink: isUserInitiatedLink)
        }
    }

    private final class PageScriptRecorder: EnginePageScriptDelegate {
        private(set) var messages: [EnginePageScriptMessage] = []
        private(set) weak var sender: (any EngineWebContents)?

        func webContents(_ webContents: any EngineWebContents, didReceive message: EnginePageScriptMessage, reply: @escaping (String?) -> Void) {
            sender = webContents
            messages.append(message)
            reply(nil)
        }
    }

    /// Waits up to ten seconds for `condition`.
    /// Checks every tenth of a second.
    /// Reports whether the condition held.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 where !condition() {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }
}
