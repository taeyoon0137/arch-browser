// A private window's tab leaves nothing of itself, its window, or its session in `session.json`, while open or after closing, and posts nothing on the public event bus. The session runs on a fake engine in a temporary folder, with its own AI service and a temporary defaults suite.
import AI
import AppKit
import ARCHEngine
import ARCHTestSupport
import CryptoKit
import Events
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct PrivateSessionTests {
    /// The session decides that a tab is private in one place (`makeTab`, from the key that `adoptPrivate` passes), and the saved session and the public event source each leave private tabs and windows out on their own. The test fails when a tab opened in a private window is not private as it joins the session's tabs, for example when `adoptPrivate` passes the origin Persona or the tab is marked only after `tabs.append`, which the events show. It also fails when a field or a closed record that the session newly saves is built from its tabs or windows without leaving the private ones out, an omission that reads as right where it is made and that only the file shows.
    @Test func privateTabStaysOutOfSessionFileAndPublicEvents() throws {
        try withTestSession { session, directory in
            var events: [BrowserEvent] = []
            let subscription = session.events.subscribe(BrowserEventFilter(tabKinds: Set(BrowserTabKind.allCases))) { events.append($0) }
            defer { subscription.cancel() }
            // A slash-free token: the file escapes each slash of an address (`https:\/\/`).
            let token = UUID().uuidString.lowercased()
            let window = session.makePrivateWindow()
            let tab = try #require(session.openPrivateTab(url: URL(string: "https://\(token).invalid/"), in: window))
            let sessionID = try #require(window.privateSessionID)
            let secrets = [token, tab.id.uuidString, window.id.uuidString, sessionID.uuidString]
            let file = directory.appendingPathComponent("session.json")
            try session.saveNow().get()
            let whileOpen = try String(contentsOf: file, encoding: .utf8)
            #expect(session.closeTab(tab))
            session.windowWillClose(window)
            try session.saveNow().get()
            let afterClose = try String(contentsOf: file, encoding: .utf8)
            for secret in secrets {
                #expect(!whileOpen.contains(secret) && !afterClose.contains(secret))
            }
            #expect(events.isEmpty)
        }
    }
}

// MARK: Fixture

/// Runs `body` with a session in a temporary folder on `SessionTestEngine`, with a seal, plugin secrets, and an AI service that touch no Keychain, and with a temporary defaults suite for every setting, then waits for the history's writes and removes the folder and the suite.
@MainActor private func withTestSession(_ body: (BrowserSession, URL) throws -> Void) throws {
    let suite = TestDefaults()
    defer { suite.remove() }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite.name, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let registry = EngineRegistry(defaults: suite.defaults)
    registry.register(SessionTestEngine())
    let key = SymmetricKey(size: .bits256)
    let session = try BrowserSession(registry: registry, userDataDirectory: directory, builtInPlugins: [], cefVersion: nil,
                                     sessionSeal: SessionStateSeal { key }, pluginSecrets: .memory(), removeLiveFolderKeychainItems: {},
                                     ai: { AIService(directory: directory) }, userDefaults: suite.defaults,
                                     devToolsDockSettings: { DevToolsDockSettings(defaults: suite.defaults) })
    defer { session.history.finishWrites() }
    try body(session, directory)
}

/// An in-memory engine. Each profile, persistent or private, is a context of its own, and each page reports only the address it opened.
private final class SessionTestEngine: Engine, EngineApplication {
    let kind = EngineKind.webKit
    var engineKind: EngineKind { kind }
    let capabilities: Set<EngineCapability> = []
    let extensionRuntimeVersion: String? = nil
    weak var delegate: (any EngineApplicationDelegate)?
    func makeApplication(configuration: EngineApplicationConfiguration) throws -> any EngineApplication { self }
    func removeStoredData(forStorage identifier: UUID, configuration: EngineApplicationConfiguration, completion: @escaping (Bool) -> Void) { completion(true) }
    func createBrowserContext(storageIdentifier: UUID?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        completion(.success(NoContext()))
    }
    /// Without this, the protocol's default reports that the engine keeps no in-memory storage, and no private tab opens.
    func createEphemeralBrowserContext(completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        completion(.success(NoContext()))
    }
    func createBrowser(context: any EngineBrowserContext) -> any EngineBrowser { Browser(kind: kind) }

    private final class Browser: EngineBrowser {
        let kind: EngineKind
        init(kind: EngineKind) { self.kind = kind }
        var cookiesDidChange: (() -> Void)?
        func createWebContents(_ configuration: EngineWebContentsConfiguration) -> any EngineWebContents { PageDouble(url: configuration.initialURL, engine: kind) }
        func takeOwnership(of webContents: any EngineWebContents) {}
        func closeWebContents(_ webContents: any EngineWebContents) {}
        func closeAllWebContents() {}
        func allCookies(completion: @escaping ([EngineCookie]) -> Void) { completion([]) }
        func setCookies(_ cookies: [EngineCookie], completion: @escaping () -> Void) { completion() }
        func removeCookies(where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping () -> Void) { completion() }
        func removeSiteData(for origins: [URL], completion: @escaping () -> Void) { completion() }
        func removeHTTPCache(completion: @escaping () -> Void) { completion() }
        func removeHTTPSignIns(completion: @escaping () -> Void) { completion() }
    }
}

/// An engine's page that stays at the address it opened and never loads.
private final class PageDouble: EngineWebContents {
    let engineKind: EngineKind
    let url: URL?
    let isLoading = false
    let title = "Page"
    let favicon: NSImage? = nil
    let canGoBack = false
    let canGoForward = false
    let restorableState: Data? = nil
    let isAudible = false
    var zoomFactor = 1.0
    lazy var view = NSView()
    let navigationController: any EngineNavigationController = NavigationDouble()
    let mediaSession: any EngineMediaSession = MediaDouble()
    weak var uiDelegate: (any EngineWebContentsUIDelegate)?
    weak var navigationDelegate: (any EngineWebContentsNavigationDelegate)?
    weak var pageScriptDelegate: (any EnginePageScriptDelegate)?
    let isCapturingMedia = false
    let isInPictureInPicture = false
    let closingStopsDownloads = false
    let devTools: (any EngineDevTools)? = nil

    init(url: URL?, engine: EngineKind) {
        self.engineKind = engine
        self.url = url
    }

    func find(_ text: String, forward: Bool, matchCase: Bool, completion: @escaping (EngineFindResult) -> Void) {}
    func stopFind() {}
    func setPageScripts(_ scripts: [EnginePageScript]) {}
    func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {}
    func executeJavaScriptWithoutUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {}
    func postPageScriptMessage(_ json: String, toWorld world: String) {}
    func readableContent(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {}
    func captureViewport(completion: @escaping (NSImage?) -> Void) { completion(nil) }
    func captureFullPage(completion: @escaping (NSImage?) -> Void) {}
    func createPDF(completion: @escaping (Result<Data, Error>) -> Void) {}
    func exitFullscreen() {}
    func tryToClose(completion: @escaping (Bool) -> Void) { completion(true) }
}

private final class NavigationDouble: EngineNavigationController, EngineBackForwardList {
    var backForwardList: any EngineBackForwardList { self }
    let backList: [any EngineBackForwardListItem] = []
    func load(_ request: URLRequest) {}
    func reload() {}
    func reloadWithoutCache() {}
    func stop() {}
    func goBack() {}
    func goForward() {}
    func go(to item: any EngineBackForwardListItem) {}
}

private final class MediaDouble: EngineMediaSession {
    weak var delegate: (any EngineMediaSessionDelegate)?
    let playbackState = EngineMediaPlaybackState.none
    let position: EngineMediaPosition? = nil
    let metadata: EngineMediaMetadata? = nil
    let canGoToNextTrack = false
    let canGoToPreviousTrack = false
    func play() {}
    func pause() {}
    func nextTrack() {}
    func previousTrack() {}
}
