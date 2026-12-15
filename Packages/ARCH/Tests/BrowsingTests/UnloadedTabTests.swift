// A tab restored from `session.json` has no page until a window first shows it: its stand-in keeps the saved record, which saving writes back unchanged, it answers the tab's readers without a page, and the tab gets its engine's page once, at its saved address, engine, and state.
import AppKit
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct UnloadedTabTests {
    private let spaceID = UUID()
    private let personaID = UUID()

    /// A saved record: a pinned WebKit tab with page state in a folder for even numbers, an open Chromium tab without state for odd ones, both with the user's or a hook's name.
    private func record(_ number: Int) -> SessionSnapshot.TabRecord {
        let url = URL(string: "https://site\(number).example/docs/page#part")!
        let isWebKit = number.isMultiple(of: 2)
        return SessionSnapshot.TabRecord(id: UUID(), spaceID: spaceID, url: url, title: "Page \(number)", customTitle: isWebKit ? "Mine \(number)" : nil, isPinned: isWebKit,
                                         folderID: isWebKit ? UUID() : nil, lastActivatedAt: Date(timeIntervalSinceReferenceDate: Double(number) * 60), engine: isWebKit ? .webKit : .chromium,
                                         state: isWebKit ? Data([1, 2, UInt8(number)]) : nil, personaID: personaID, suggestedTitle: isWebKit ? nil : SuggestedTitle(title: "Hook \(number)", url: url))
    }

    /// The tab as `BrowserSession.restoreTabs` makes it from `record`, with the same stand-in and record fields, in a folder that still exists, and without the session's callbacks and the site icon.
    private func restoredTab(_ record: SessionSnapshot.TabRecord) -> Tab {
        let tab = Tab(id: record.id!, webContents: UnloadedWebContents(record: record, defaultEngine: .chromium), spaceID: record.spaceID, isPinned: record.isPinned, personaID: record.personaID!)
        tab.restore(record, folderID: record.folderID)
        return tab
    }

    /// The tab's record as the session's snapshot writes it.
    private func savedRecord(of tab: Tab) -> SessionSnapshot.TabRecord {
        SessionSnapshot.TabRecord(tab, spaceID: tab.spaceID!, lastActivatedAt: tab.lastActivatedAt)
    }

    @Test func relaunchingWithFortySavedTabsCreatesOnlyTheShownTabsPagesAndSavesTheOthersUnchanged() {
        let records = (0..<40).map(record)
        let tabs = records.map(restoredTab)
        #expect(tabs.allSatisfy { !$0.isLoaded })
        #expect(tabs.map(savedRecord) == records)
        // One window shows the third tab. Another selects the first, with the second and third as panes of its split view, and leaves the third to the first window.
        let otherWindow = BrowserWindowModel.panesToShow([tabs[2]], shownTabIDs: [], isShownInAnotherWindow: { _ in false })
        let window = BrowserWindowModel.panesToShow(Array(tabs.prefix(3)), shownTabIDs: [], isShownInAnotherWindow: { $0 === tabs[2] })
        #expect(otherWindow.map(\.id) == [tabs[2].id])
        #expect(window.map(\.id) == [tabs[0].id, tabs[1].id])
        var created: [(url: URL?, engine: EngineKind, state: Data?)] = []
        for tab in otherWindow + window {
            tab.loadPage { url, engine, state in
                created.append((url, engine, state))
                return PageStub(engine: engine, url: url)
            }
        }
        #expect(created.count == 3)
        #expect(tabs.map(\.isLoaded) == [true, true, true] + Array(repeating: false, count: 37))
        #expect(tabs.dropFirst(3).map(savedRecord) == Array(records.dropFirst(3)))
    }

    /// A window keeps showing the panes it shows already, and leaves out the others that another window shows, its selected tab among them: a selected tab that another window took waits for the user to take it back (open decision 5).
    @Test func aWindowKeepsItsShownPanesAndLeavesTakenOnesOut() {
        let tabs = (0..<3).map(record).map(restoredTab)
        let shown = BrowserWindowModel.panesToShow(tabs, shownTabIDs: [tabs[1].id], isShownInAnotherWindow: { _ in true })
        #expect(shown.map(\.id) == [tabs[1].id])
    }

    /// WebKit reports the address it loaded with a user name and password, which the page's own `location.href` leaves out. The tab shows and saves it without them, and history records it without them.
    @Test func aTabKeepsItsAddressWithoutAUserNameAndPassword() {
        var saved = record(5)
        saved.url = URL(string: "https://alice:SECRETPW@site5.example/docs/page#part")
        let restored = restoredTab(saved)
        #expect(restored.url?.absoluteString == "https://site5.example/docs/page#part")
        #expect(savedRecord(of: restored).url == restored.url)
        let opened = Tab(id: UUID(), webContents: UnloadedWebContents(record: saved, defaultEngine: .webKit), spaceID: spaceID, isPinned: false, personaID: personaID)
        var visits: [URL] = []
        opened.recordVisit = { url, _ in visits.append(url) }
        opened.webContentsDidChangeLoadingState(opened.webContents)
        #expect(visits.map(\.absoluteString) == ["https://site5.example/docs/page#part"])
    }

    /// A record from a file without engines gets a stand-in, and so a page, of the default engine.
    @Test func aRecordWithoutAnEngineGetsTheDefaultEngine() {
        var record = record(3)
        record.engine = nil
        #expect(UnloadedWebContents(record: record, defaultEngine: .webKit).engineKind == .webKit)
        #expect(UnloadedWebContents(record: record, defaultEngine: .chromium).engineKind == .chromium)
    }

    @Test func aTabGetsItsPageOnceAtItsSavedAddressEngineAndState() {
        let record = record(4)
        let tab = restoredTab(record)
        var made: [(url: URL?, engine: EngineKind, state: Data?)] = []
        let make = { (url: URL?, engine: EngineKind, state: Data?) -> any EngineWebContents in
            made.append((url, engine, state))
            return PageStub(engine: engine, url: url)
        }
        tab.loadPage(make)
        let page = tab.webContents
        tab.loadPage(make)
        #expect(made.count == 1)
        #expect(made.first?.url == record.url)
        #expect(made.first?.engine == .webKit)
        #expect(made.first?.state == record.state)
        #expect(tab.isLoaded)
        #expect(tab.webContents === page)
        #expect(page.uiDelegate === tab)
        // The tab keeps its saved title until the page reports its own.
        #expect(tab.title == record.title)
        #expect(tab.url == record.url)
        #expect(tab.isLoading)
    }

    @Test func savingDuringAnEngineOutageKeepsTabAndFavoriteChoicesForTheNextLaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory, seal: .fixture)
        var snapshot = SessionSnapshot.empty.normalized()
        let space = try #require(snapshot.spaces.first)
        let url = URL(string: "about:blank#engine-restore")!
        let id = UUID(), background = UUID()
        snapshot.tabs = [id, background].map {
            .init(id: $0, spaceID: space.id, url: url, title: "Example", isPinned: true, engine: .chromium)
        }
        let favorite = Favorite(url: url, title: "Favorite", personaID: space.resolvedPersonaID)
        snapshot.favorites = [favorite]
        snapshot.favoriteTabs = [.init(id: UUID(), favoriteID: favorite.id, url: url, engine: .chromium)]
        try store.saveNow(snapshot).get()
        func launch(_ engines: [EngineKind]) throws -> BrowserSession {
            let registry = EngineRegistry()
            for kind in engines { registry.register(SessionTestEngine(kind: kind)) }
            return try BrowserSession(testRegistry: registry, directory: directory)
        }

        let fallback = try launch([.webKit])
        let selected = try #require(fallback.tabs.first { $0.id == id })
        #expect(TemporaryEngineLabel.explanation(for: selected) == nil)
        fallback.loadPage(of: selected)
        let explanation = try #require(TemporaryEngineLabel.explanation(for: selected))
        #expect(explanation.contains("temporarily using WebKit") && explanation.contains("saved engine, Chromium"))
        #expect(selected.engineKind == .webKit && fallback.openTab(for: favorite).engineKind == .webKit)
        #expect(fallback.tabs.first { $0.id == background }?.isLoaded == false)
        #expect(fallback.sidebarSyncState.pinnedTabs.allSatisfy { $0.engine == .chromium })
        try fallback.saveNow().get()
        let saved = try #require(store.load())
        #expect(saved.tabs.map(\.engine) == [.chromium, .chromium])
        #expect(saved.favoriteTabs?.first?.engine == .chromium)
        let recovered = try launch([.webKit, .chromium])
        let restored = try #require(recovered.tabs.first { $0.id == id })
        recovered.loadPage(of: restored)
        #expect(restored.engineKind == .chromium && recovered.openTab(for: favorite).engineKind == .chromium)
        let visiblePage = selected.webContents
        fallback.switchEngine(of: selected, to: .webKit)
        #expect(selected.webContents === visiblePage)
        #expect(TemporaryEngineLabel.explanation(for: selected) == nil)
        try fallback.saveNow().get()
        #expect(try #require(store.load()).tabs.first { $0.id == id }?.engine == .webKit)
    }

    @Test func fallbackPageStateStaysWithItsRendererAndClosedTabsKeepTheirChoice() {
        let saved = record(3)
        let tab = restoredTab(saved)
        let page = PageStub(engine: .webKit, url: saved.url)
        page.restorableState = Data([0x57, 0x4B])
        tab.loadPage { _, _, _ in page }
        let current = SessionSnapshot.TabRecord(tab, spaceID: spaceID, lastActivatedAt: Date())
        #expect(tab.preferredEngine == .chromium && tab.engineKind == .webKit)
        #expect(current.engine == .chromium && current.state == nil)
        #expect(TabCloseAction.close(remember: true).closedRecord(of: tab)?.engine == .chromium)
        _ = tab.unloadKeepingPage()
        #expect(!tab.isLoaded && tab.engineKind == .chromium && tab.webContents.restorableState == nil)
        tab.loadPage { url, kind, state in
            #expect(kind == .chromium && state == nil)
            return PageStub(engine: kind, url: url)
        }
        #expect(tab.engineKind == .chromium && tab.preferredEngine == .chromium)
    }

    @Test func onlyTheOriginalPageKeepsItsUnavailableEnginesHistory() {
        let saved = record(4)
        let tab = restoredTab(saved)
        let fallback = PageStub(engine: .chromium, url: saved.url)
        tab.loadPage { _, _, _ in fallback }
        #expect(tab.engineKind == .chromium && tab.preferredEngine == .webKit)
        #expect(SessionSnapshot.TabRecord(tab, spaceID: spaceID, lastActivatedAt: Date()).state == saved.state)
        fallback.report(url: URL(string: "about:blank#other"))
        fallback.report(url: saved.url)
        #expect(tab.restorableStateForPreferredEngine == nil)
    }

    @Test func choosingTheFallbackRendererCancelsAnEarlierRetryWaitingForCookies() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        let webKit = SessionTestEngine()
        var waiting: (([EngineCookie]) -> Void)?
        var delay = false
        webKit.readCookies = { completion in
            if delay { waiting = completion } else { completion([]) }
        }
        registry.register(webKit)
        let browser = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(browser.spaces.first)
        let tab = browser.openTab(url: URL(string: "about:blank#retry"), in: space.id, select: false, engine: .chromium)
        let page = tab.webContents
        #expect(tab.engineKind == .webKit && tab.preferredEngine == .chromium)
        registry.register(SessionTestEngine(kind: .chromium))
        _ = browser.runtime(for: .chromium, in: space.resolvedPersonaID)
        delay = true
        browser.switchEngine(of: tab, to: .chromium)
        let finish = try #require(waiting)
        browser.switchEngine(of: tab, to: .webKit)
        delay = false
        finish([])
        #expect(tab.webContents === page && tab.preferredEngine == .webKit)
    }

    @Test func aLoadBeforeAWindowShowsTheTabReplacesTheSavedPage() {
        let tab = restoredTab(record(6))
        let next = URL(string: "https://other.example/start")!
        tab.webContents.navigationController.load(URLRequest(url: next))
        #expect(!tab.isLoaded)
        #expect(tab.url == next)
        #expect(tab.title.isEmpty)
        #expect(tab.pageTitle == "other.example")
        var made: (url: URL?, state: Data?)?
        tab.loadPage { url, engine, state in
            made = (url, state)
            return PageStub(engine: engine, url: url)
        }
        #expect(made?.url == next)
        #expect(made?.state == nil)
    }

    @Test func aTabWithoutItsPageAnswersItsReadersWithoutOne() {
        let record = record(8)
        let tab = restoredTab(record)
        let page = tab.webContents
        #expect(tab.engineKind == .webKit)
        #expect(!page.isLoading && !page.canGoBack && !page.canGoForward && !page.isAudible && !page.isInPictureInPicture)
        #expect(page.devTools == nil)
        #expect(page.mediaSession.playbackState == .none)
        #expect(page.navigationController.backForwardList.backList.isEmpty)
        // Reloading waits for the page, which loads its saved state once a window shows the tab.
        page.navigationController.reload()
        page.navigationController.goBack()
        #expect(page.url == record.url && page.restorableState == record.state)
        // Closing needs no agreement and stops no download.
        #expect(!page.closingStopsDownloads)
        var agreed: Bool?
        page.tryToClose { agreed = $0 }
        #expect(agreed == true)
        var found: EngineFindResult?
        page.find("page", forward: true, matchCase: false) { found = $0 }
        #expect(found?.numberOfMatches == 0)
        var readFailed = false
        page.readableContent(limit: 100) { result in
            if case .failure(EngineReadableContentError.unreadable) = result { readFailed = true }
        }
        #expect(readFailed)
        var capture: NSImage? = NSImage()
        page.captureViewport { capture = $0 }
        #expect(capture == nil)
    }
}

/// An engine's page as far as the tab tests need one: its engine, address, title, icon, page state, and capture, a load in progress, and the loads asked of it. `report(url:title:)` tells the tab what the page shows, as an engine does.
final class PageStub: EngineWebContents {
    let engineKind: EngineKind
    private(set) var url: URL?
    private(set) var title = ""
    init(engine: EngineKind, url: URL?) {
        engineKind = engine
        self.url = url
    }

    /// The page moves to `url`, then shows `title`, each reported to the tab.
    func report(url: URL?, title: String = "") {
        self.url = url
        uiDelegate?.webContentsDidChangeURL(self)
        self.title = title
        uiDelegate?.webContentsDidChangeTitle(self)
    }

    /// The addresses loaded through the navigation controller, in order.
    var loadedURLs: [URL?] { navigation.loadedURLs }

    /// The page state and activity that tests drive as an engine would report them.
    var favicon: NSImage?
    var restorableState: Data?
    var isCapturingMedia = false
    let isLoading = true
    var canGoBack = false
    var canGoForward = false
    var isAudible = false
    /// Whether the page can mute its sound, which tests turn on; without it, `setAudioMuted(_:)` does nothing, as on an engine that cannot.
    var canSetAudioMuted = false
    private(set) var isAudioMuted = false
    var isInPictureInPicture = false
    var pictureInPictureRequests = 0
    var pictureInPictureRequested: (() -> Bool)?
    var automaticPictureInPictureRequests: [Bool] = []
    var automaticPictureInPictureRequested: ((Bool, @escaping (Bool) -> Void) -> Void)?
    var zoomFactor = 1.0
    lazy var view = NSView()
    private let navigation = NavigationStub()
    var navigationController: any EngineNavigationController { navigation }
    private let media = MediaStub()
    var mediaSession: any EngineMediaSession { media }
    /// The page's media playback, which tests set as a page's media would report it.
    var mediaPlaybackState: EngineMediaPlaybackState {
        get { media.playbackState }
        set { media.playbackState = newValue }
    }
    weak var uiDelegate: (any EngineWebContentsUIDelegate)?
    weak var navigationDelegate: (any EngineWebContentsNavigationDelegate)?
    weak var pageScriptDelegate: (any EnginePageScriptDelegate)?
    let closingStopsDownloads = false
    let devTools: (any EngineDevTools)? = nil

    func find(_ text: String, forward: Bool, matchCase: Bool, completion: @escaping (EngineFindResult) -> Void) {}
    func stopFind() {}
    func setPageScripts(_ scripts: [EnginePageScript]) {}
    func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {}
    func executeJavaScriptWithoutUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {}
    func postPageScriptMessage(_ json: String, toWorld world: String) {}
    func readableContent(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {}
    func captureViewport(completion: @escaping (NSImage?) -> Void) {}
    func captureFullPage(completion: @escaping (NSImage?) -> Void) {}
    func createPDF(completion: @escaping (Result<Data, Error>) -> Void) {}
    func exitFullscreen() {}
    func togglePictureInPicture(completion: @escaping (Bool) -> Void) {
        pictureInPictureRequests += 1
        completion(pictureInPictureRequested?() ?? true)
    }
    func setAutomaticPictureInPicture(_ enabled: Bool, sourceWindow: NSWindow?, completion: @escaping (Bool) -> Void) {
        automaticPictureInPictureRequests.append(enabled)
        if let automaticPictureInPictureRequested { automaticPictureInPictureRequested(enabled, completion) }
        else { isInPictureInPicture = enabled; completion(true) }
    }
    /// The page's answer to a close, which tests set; without one, the page never answers, as one that waits on its `beforeunload` card.
    var closeAnswer: Bool?
    func tryToClose(completion: @escaping (Bool) -> Void) {
        if let closeAnswer { completion(closeAnswer) }
    }
    /// How many times the tab asked the page to go back.
    var backRequests: Int { navigation.backRequests }
    @discardableResult func setAudioMuted(_ muted: Bool) -> Bool {
        guard canSetAudioMuted else { return false }
        isAudioMuted = muted
        return true
    }
}

private final class MediaStub: EngineMediaSession {
    weak var delegate: (any EngineMediaSessionDelegate)?
    var playbackState = EngineMediaPlaybackState.none
    let position: EngineMediaPosition? = nil
    let metadata: EngineMediaMetadata? = nil
    let canGoToNextTrack = false
    let canGoToPreviousTrack = false
    func play() {}
    func pause() {}
    func nextTrack() {}
    func previousTrack() {}
}

private final class NavigationStub: EngineNavigationController, EngineBackForwardList {
    private(set) var loadedURLs: [URL?] = []
    var backForwardList: any EngineBackForwardList { self }
    let backList: [any EngineBackForwardListItem] = []
    func load(_ request: URLRequest) { loadedURLs.append(request.url) }
    func reload() {}
    func reloadWithoutCache() {}
    func stop() {}
    private(set) var backRequests = 0
    func goBack() { backRequests += 1 }
    func goForward() {}
    func go(to item: any EngineBackForwardListItem) {}
}
