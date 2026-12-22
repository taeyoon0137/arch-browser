// `WKWebView` adapter for the `ARCHEngine` protocols. This secondary engine prefers Apple APIs.
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import Foundation
import WebKit

/// The WebKit engine, which macOS provides.
public final class WebKitEngine: Engine {
    public let kind: EngineKind = .webKit
    /// Web extensions need macOS 15.4.
    public var capabilities: Set<EngineCapability> {
        guard #available(macOS 15.4, *) else { return [] }
        return [.extensions]
    }

    /// The WebKit framework's bundle version, such as `22625.2.5.11.1`, which a macOS update changes; the system's version if the framework names none.
    public var extensionRuntimeVersion: String? {
        guard #available(macOS 15.4, *) else { return nil }
        return Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ProcessInfo.processInfo.operatingSystemVersionString
    }

    /// Registers the private APIs of the Web Inspector inside pages and of file choosers' types, so that the flags page lists them before the engine starts. Call on the main thread, where the flags live.
    public init() {
        MainActor.assumeIsolated {
            WebKitInspectorAPI.register()
            WebKitFileChooserAPI.register()
            WebKitPictureInPictureAPI.register()
            WebKitAudioMutingAPI.register()
            WebKitAudibleStateAPI.register()
            WebKitPopupGestureAPI.register()
            WebKitUserStyleSheetAPI.register()
        }
    }

    /// Ends a key down that trusted input sent and WebKit handed back unhandled: a key with Command first runs the editing command the Edit or Format menu gives it, Select All, Copy, Cut, Paste, Undo, Redo, Bold, Italic, or Underline, in the web view it went to, once. Returns whether the event was such a key, which the application then drops.
    @MainActor public static func endTrustedInputKey(_ event: NSEvent) -> Bool {
        event.type == .keyDown && WebKitSentKeys.end(event)
    }

    public func makeApplication(configuration: EngineApplicationConfiguration) throws -> any EngineApplication {
        WebKitApplication(configuration: configuration)
    }

    /// WebKit keeps a store of its own in `~/Library/WebKit/<bundle identifier>/WebsiteDataStore/<UUID>`, and removing one that does not exist also succeeds. The data of the profile's web extensions goes too. The WebKit application need not run.
    public func removeStoredData(forStorage identifier: UUID, configuration: EngineApplicationConfiguration, completion: @escaping (Bool) -> Void) {
        // WebKit sets up its run loop when it creates its first object, and the store's class methods crash before that.
        _ = WKWebViewConfiguration()
        WKWebsiteDataStore.remove(forIdentifier: identifier) { error in
            guard #available(macOS 15.4, *) else { return completion(error == nil) }
            WebKitExtensions.removeData(forStorage: identifier) { completion(error == nil) }
        }
    }
}

/// The WebKit engine in the app's process. It makes a website data store for each profile and a web view for each tab.
public final class WebKitApplication: EngineApplication {
    public let engineKind: EngineKind = .webKit
    public weak var delegate: (any EngineApplicationDelegate)?
    let configuration: EngineApplicationConfiguration

    /// Registers the private member that page scripts run through without a user gesture, so that the flags page lists it before the first web contents.
    init(configuration: EngineApplicationConfiguration) {
        self.configuration = configuration
        MainActor.assumeIsolated { WebKitUserGestureAPI.register() }
    }

    private var rendererCrashCount = 0

    /// The default store without a storage identifier, otherwise the store of that identifier.
    public func createBrowserContext(storageIdentifier: UUID?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        let dataStore = storageIdentifier.map { WKWebsiteDataStore(forIdentifier: $0) } ?? .default()
        completion(.success(makeBrowserContext(storageIdentifier: storageIdentifier, dataStore: dataStore)))
    }
    public func createEphemeralBrowserContext(completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        createEphemeralBrowserContext(runsExtensions: false, of: nil, completion: completion)
    }
    /// With `runsExtensions`, the profile's `WKWebExtensionController` uses a non-persistent configuration over the profile's non-persistent store, so the extensions keep nothing on disk, and its extensions see its windows as private (`WebKitExtensions`). The origin's profile is not used.
    public func createEphemeralBrowserContext(runsExtensions: Bool, of origin: (any EngineBrowserContext)?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        completion(.success(makeBrowserContext(storageIdentifier: nil, dataStore: .nonPersistent(), allowsExtensions: runsExtensions)))
    }
    /// A profile over the selected persistent or in-memory website data store.
    func makeBrowserContext(storageIdentifier: UUID?, dataStore: WKWebsiteDataStore, allowsExtensions: Bool = true) -> WebKitBrowserContext {
        let context = WebKitBrowserContext(storageIdentifier: storageIdentifier, dataStore: dataStore, allowsExtensions: allowsExtensions)
        context.application = self
        return context
    }
    public func createBrowser(context: any EngineBrowserContext) -> any EngineBrowser {
        guard let context = context as? WebKitBrowserContext else {
            preconditionFailure("WebKit browsers require a WebKit browser context")
        }
        return WebKitBrowser(context: context)
    }
    /// Counts web content process terminations across all tabs and reports the total.
    func rendererDidCrash() {
        rendererCrashCount += 1
        delegate?.application(self, didReceiveRendererProcessCrash: rendererCrashCount)
    }
}

/// One profile, with the default, an identified persistent, or a fresh non-persistent website data store.
public final class WebKitBrowserContext: EngineBrowserContext {
    /// The identifier of the profile's store, or nil for the default store or one that keeps nothing on disk.
    let storageIdentifier: UUID?
    private let allowsExtensions: Bool
    public var preferences = EnginePreferences()
    public let dataStore: WKWebsiteDataStore
    weak var application: WebKitApplication?
    lazy var webKitDownloads = WebKitDownloads(context: self)

    init(storageIdentifier: UUID?, dataStore: WKWebsiteDataStore, allowsExtensions: Bool = true) {
        self.storageIdentifier = storageIdentifier
        self.allowsExtensions = allowsExtensions
        self.dataStore = dataStore
    }

    public var downloads: any EngineDownloads { webKitDownloads }

    /// The origins whose pages may open windows without the user's click or key, which the app allows through `setRememberedPermission(_:for:origin:)`.
    private(set) var popupOrigins: Set<String> = []
    /// The origins the app blocks pop-ups on, whose pages open no window without a gesture.
    private(set) var blockedPopupOrigins: Set<String> = []
    /// The profile's web contents, which take a change of `popupOrigins` at once.
    let webContentsTable = NSHashTable<WebKitWebContents>.weakObjects()

    /// WebKit keeps no answers of its own, so only pop-ups take the app's answer here: Block keeps the profile's rule that the site's pages open no window without a gesture, and Allow or no answer lets them open such windows, which reach the app as the page's new web contents without the user's gesture, so that the app can hold them (`WebKitWebContents.applyPopupSetting(for:)`).
    public func setRememberedPermission(_ allowed: Bool?, for type: EnginePermissionType, origin: URL) {
        guard type == .popups, let key = Self.popupOrigin(of: origin) else { return }
        if allowed == true { popupOrigins.insert(key) } else { popupOrigins.remove(key) }
        if allowed == false { blockedPopupOrigins.insert(key) } else { blockedPopupOrigins.remove(key) }
        for webContents in webContentsTable.allObjects { webContents.applyPopupSetting() }
    }

    /// Whether the page at `url` may open windows without a gesture: on a site the app allows, and on a site without an answer while the flags let the adapter tell such windows from the user's (`WebKitPopupGestureAPI`). A page without a web address opens none.
    func allowsPopups(at url: URL?) -> Bool {
        guard let url, let key = Self.popupOrigin(of: url) else { return false }
        if popupOrigins.contains(key) { return true }
        return !blockedPopupOrigins.contains(key) && WebKitPopupGestureAPI.isAllowed
    }

    /// Whether the user allowed pop-ups on the site of the page at `url`.
    func allowsAllPopups(at url: URL?) -> Bool {
        guard let url, let key = Self.popupOrigin(of: url) else { return false }
        return popupOrigins.contains(key)
    }

    /// The origin that pop-up answers are kept under: the scheme, the host, and a port other than the scheme's default, as the app keeps its answers. Only web addresses with a host have one.
    static func popupOrigin(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let port = url.port.map { $0 == (scheme == "https" ? 443 : 80) ? "" : ":\($0)" } ?? ""
        return "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)\(port)"
    }

    /// From macOS 15.4, the profile's web extensions, whose controller every web view of the profile uses.
    public var extensions: (any EngineExtensions)? {
        guard #available(macOS 15.4, *) else { return nil }
        return webExtensions
    }
    @available(macOS 15.4, *)
    var webExtensions: WebKitExtensions? { webExtensionsObject as? WebKitExtensions }
    /// The profile's `WebKitExtensions` on macOS 15.4 and later, made at first use. It is stored untyped, as a stored property cannot have a type of a newer system.
    private lazy var webExtensionsObject: AnyObject? = {
        guard allowsExtensions, #available(macOS 15.4, *) else { return nil }
        return WebKitExtensions(context: self)
    }()
}

/// The tabs of one context. Cookies use the context's `WKHTTPCookieStore`.
public final class WebKitBrowser: EngineBrowser {
    public let webKitContext: WebKitBrowserContext
    private var ownedWebContents: [WebKitWebContents] = []
    private let cookieObserver = CookieObserver()
    public var cookiesDidChange: (() -> Void)? {
        get { cookieObserver.handler }
        set { cookieObserver.handler = newValue }
    }

    init(context: WebKitBrowserContext) {
        self.webKitContext = context
        context.dataStore.httpCookieStore.add(cookieObserver)
    }

    deinit {
        webKitContext.dataStore.httpCookieStore.remove(cookieObserver)
    }

    public var appliesUserStyleSheets: Bool { MainActor.assumeIsolated { WebKitUserStyleSheetAPI.isAllowed } }

    public func createWebContents(_ configuration: EngineWebContentsConfiguration) -> any EngineWebContents {
        let webContents = WebKitWebContents(context: webKitContext, configuration: configuration)
        ownedWebContents.append(webContents)
        return webContents
    }
    public func takeOwnership(of webContents: any EngineWebContents) {
        guard let webContents = webContents as? WebKitWebContents, !ownedWebContents.contains(where: { $0 === webContents }) else { return }
        ownedWebContents.append(webContents)
    }
    public func closeWebContents(_ webContents: any EngineWebContents) {
        guard let index = ownedWebContents.firstIndex(where: { $0 === (webContents as AnyObject) }) else { return }
        let closing = ownedWebContents.remove(at: index)
        closing.discard()
        closing.webView.removeFromSuperview()
    }
    public func closeAllWebContents() {
        for webContents in ownedWebContents { closeWebContents(webContents) }
    }

    public func allCookies(completion: @escaping ([EngineCookie]) -> Void) {
        webKitContext.dataStore.httpCookieStore.getAllCookies { cookies in completion(cookies.map(Self.engineCookie)) }
    }
    public func setCookies(_ cookies: [EngineCookie], completion: @escaping () -> Void) {
        let store = webKitContext.dataStore.httpCookieStore
        let group = DispatchGroup()
        for cookie in cookies {
            guard let url = cookie.originURL, let httpCookie = Self.httpCookie(cookie, for: url) else { continue }
            group.enter()
            store.setCookie(httpCookie) { group.leave() }
        }
        group.notify(queue: .main, execute: completion)
    }
    /// WebKit keeps no policy both for a cookie that names `SameSite=None` and for one that names none, and sends either with requests from other sites, so such a cookie reads as `noRestriction`.
    private static func engineCookie(_ cookie: HTTPCookie) -> EngineCookie {
        let sameSite: EngineCookieSameSite = switch cookie.sameSitePolicy {
        case .sameSiteLax?: .lax
        case .sameSiteStrict?: .strict
        default: .noRestriction
        }
        return EngineCookie(name: cookie.name, value: cookie.value, domain: cookie.domain, path: cookie.path, expires: cookie.expiresDate, isSecure: cookie.isSecure,
                            isHTTPOnly: cookie.isHTTPOnly, sameSite: sameSite)
    }
    private static func httpCookie(_ cookie: EngineCookie, for url: URL) -> HTTPCookie? {
        var properties: [HTTPCookiePropertyKey: Any] = [.name: cookie.name, .value: cookie.value, .domain: cookie.domain, .path: cookie.path, .originURL: url]
        if let expires = cookie.expires { properties[.expires] = expires }
        if cookie.isSecure { properties[.secure] = "TRUE" }
        if cookie.isHTTPOnly { properties[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
        switch cookie.sameSite {
        case .lax: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax.rawValue
        case .strict: properties[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict.rawValue
        case .noRestriction, .unspecified: break
        }
        return HTTPCookie(properties: properties)
    }
    public func removeCookies(where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping () -> Void) {
        let store = webKitContext.dataStore.httpCookieStore
        store.getAllCookies { cookies in
            let group = DispatchGroup()
            for cookie in cookies where shouldRemove(Self.engineCookie(cookie)) {
                group.enter()
                store.delete(cookie) { group.leave() }
            }
            group.notify(queue: .main, execute: completion)
        }
    }
    /// WebKit keeps this data in one record per site, its registrable domain, so each origin's whole site loses it. Cookies stay for `removeCookies(where:completion:)`.
    public func removeSiteData(for origins: [URL], completion: @escaping () -> Void) {
        let hosts = origins.compactMap { $0.host?.lowercased() }
        let store = webKitContext.dataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes().subtracting([WKWebsiteDataTypeCookies])
        store.fetchDataRecords(ofTypes: types) { records in
            let matching = records.filter { record in hosts.contains { $0 == record.displayName || $0.hasSuffix("." + record.displayName) } }
            guard !matching.isEmpty else { return completion() }
            store.removeData(ofTypes: types, for: matching, completionHandler: completion)
        }
    }
    public func removeHTTPCache(completion: @escaping () -> Void) {
        webKitContext.dataStore.removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache], modifiedSince: .distantPast, completionHandler: completion)
    }
    /// WebKit keeps no answer given without persistence, which is how Arch's agents answer, and no public API removes one given for the session, as the user's are.
    public func removeHTTPSignIns(completion: @escaping () -> Void) {
        DispatchQueue.main.async(execute: completion)
    }
}

/// Forwards the cookie store's change reports. The store keeps its observers weakly, so the browser holds this one.
final class CookieObserver: NSObject, WKHTTPCookieStoreObserver {
    var handler: (() -> Void)?

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        DispatchQueue.main.async { [weak self] in self?.handler?() }
    }
}

/// A PDF that a print operation saves to a temporary file. It reads the file, removes it, and reports once.
final class PDFPrintJob: NSObject {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-\(UUID().uuidString).pdf")
    private let completion: (Result<Data, Error>) -> Void

    init(completion: @escaping (Result<Data, Error>) -> Void) {
        self.completion = completion
    }

    /// `contextInfo` holds the retain that keeps the job alive while the operation runs; it is released last. A web view's print operation finishes on a thread of its own, so the job reports on the main thread, where the completion can open the print panel or a sheet.
    @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        let data = success ? try? Data(contentsOf: file) : nil
        try? FileManager.default.removeItem(at: file)
        let result: Result<Data, Error> = data.map { .success($0) } ?? .failure(WebKitWebContents.PDFError.exportFailed)
        let completion = completion
        DispatchQueue.main.async { completion(result) }
        if let contextInfo { Unmanaged<PDFPrintJob>.fromOpaque(contextInfo).release() }
    }
}

/// One `WKWebView` per tab.
public final class WebKitWebContents: NSObject, EngineWebContents {
    public let engineKind: EngineKind = .webKit
    public let webView: WKWebView
    public let context: WebKitBrowserContext
    public weak var uiDelegate: (any EngineWebContentsUIDelegate)?
    public weak var navigationDelegate: (any EngineWebContentsNavigationDelegate)?
    public weak var pageScriptDelegate: (any EnginePageScriptDelegate)?
    public lazy var navigationController: any EngineNavigationController = WebKitNavigationController(webView: webView, contents: self)
    /// The web view's content controller, which holds its page scripts.
    let userContent: WebKitUserContentController
    /// The base URL of the web extension whose pages alone the web view loads, since WebKit loads an extension's pages only in a web view made for that extension; nil for a web view that loads other pages.
    let extensionBaseURL: URL?
    var bridge: WebKitDelegateBridge?
    /// Gives the dialog the page waits on its safe answer. Set while an `alert`, `confirm`, or `prompt` dialog is open.
    private var dismissPendingDialog: (() -> Void)?
    /// The documents, in any frame, whose media elements play sound.
    var audibleDocuments: Set<String> = []
    /// The documents, in any frame, with a video in picture in picture.
    var pictureInPictureDocuments: Set<String> = []
    /// The frame of each document that reports media, where its media actions run.
    var mediaFrames: [String: WKFrameInfo] = [:]
    /// The page's passkey request that waits for the app's answer, and the frame that made it.
    var passkeyRequest: (id: String, frame: WKFrameInfo)?
    lazy var webKitMediaSession = ScriptMediaSession { [weak self] document, action in self?.performMediaAction(action, inDocument: document) }
    /// The last search and the position of its active match, kept for when the page's selection cannot place the match.
    private var findQuery: String?
    private var findOrdinal = 0
    private var findGeneration = 0
    private var repeatFind: (() -> Void)?
    private var findNavigation: WKNavigation?
    /// Set from a dismissed dialog until the navigation the user started finishes loading, so the page cannot hold that navigation with another dialog.
    private(set) var suppressesDialogs = false
    /// What the profile's web extensions see of the web contents.
    lazy var extensionTab = WebKitExtensionTab(contents: self)
    /// The page of an extension that the profile had not loaded when the web contents opened at it, as a restored tab does, with its saved state. The web view loads nothing meanwhile, and the web contents reports the page's address and state, until the extension loads and a replacement loads the page, or until another navigation goes ahead.
    var waitingPage: (url: URL, state: Data?)?
    /// The page that a replacement loads on the next turn of the run loop, with its saved state.
    var pendingReplacement: (url: URL, state: Data?)?
    /// The address of the app's last load through the navigation controller, as the address field's or `tabs.update`'s, until the navigation policy sees a main frame navigation to it. WebKit asks about the app's loads as about a page's own navigations, so this tells the policy which navigations the app started.
    var appLoadURL: URL?
    /// The frames of the page other than its main frame that reported their documents (`WebKitFrameReporter`), newest last, each with the identifier `subframes(completion:)` gives it, since WebKit lists no frames itself. A frame whose document changed reports again under a new identifier; the main frame's next document empties the list.
    var reportedSubframes: [(id: String, frame: WKFrameInfo)] = []

    /// Version and engine tokens a full browser on this system adds to its user agent. `WKWebView` omits them, so some sites send pages for old browsers. The system's WebKit uses the system's version number.
    static let applicationNameForUserAgent: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(version.majorVersion).\(version.minorVersion) Safari/605.1.15"
    }()

    public init(context: WebKitBrowserContext, configuration: EngineWebContentsConfiguration) {
        self.context = context
        let (webConfiguration, extensionBaseURL) = Self.baseConfiguration(loading: configuration.initialURL, in: context)
        self.extensionBaseURL = extensionBaseURL
        webConfiguration.websiteDataStore = context.dataStore
        webConfiguration.applicationNameForUserAgent = Self.applicationNameForUserAgent
        // The Fullscreen API then works as in the system's browser: WebKit moves the element into its own full-screen window.
        webConfiguration.preferences.isElementFullscreenEnabled = true
        WebKitPictureInPictureAPI.enable(in: webConfiguration.preferences)
        // A video's own AirPlay button, in WebKit's controls or a site's through `webkitShowPlaybackTargetPicker()`, sends it to an AirPlay device. WebKit allows it by default; an extension's configuration is set the same way.
        webConfiguration.allowsAirPlayForMediaPlayback = true
        // A page opens a window only from the user's click or key, as Chromium's popup blocker holds its pages to. WebKit on macOS lets a script open windows without one by default, so a page, or an extension's script in it, could open tab after tab, each with a first download of its own. Popups start with the rule too. A site the user allows pop-ups on, and one without an answer while the app can tell its windows from the user's, is let through as each of its pages loads (`applyPopupSetting(for:)`).
        webConfiguration.preferences.javaScriptCanOpenWindowsAutomatically = false
        if WebKitInspectorAPI.isAllowed { WebKitInspectorAPI.enableDeveloperExtras(in: webConfiguration.preferences) }
        if #available(macOS 15.4, *) { webConfiguration.webExtensionController = context.webExtensions?.controller }
        self.userContent = WebKitUserContentController()
        webConfiguration.userContentController = userContent
        let webView = WebKitWebView(frame: .zero, configuration: webConfiguration)
        self.webView = webView
        self.view = WebKitPageView(webView: webView)
        super.init()
        webView.contents = self
        context.webContentsTable.add(self)
        installBridge()
        installContextMenu()
        installAudibleScript()
        installPasskeyScript()
        allowInspection()
        userContent.setPageScripts(configuration.pageScripts)
        MainActor.assumeIsolated {
            userContent.setUserStyleSheets(configuration.userStyleSheets)
            userContent.add(member: self)
        }
        if let url = configuration.initialURL, waitsForExtension(ofPageAt: url) {
            waitingPage = (url, configuration.restorableState)
            return
        }
        // Restoring loads the current entry; a state WebKit cannot read leaves the list empty, and the page loads its address instead.
        if let state = configuration.restorableState {
            webView.interactionState = state
        }
        if webView.backForwardList.currentItem == nil, let url = configuration.initialURL {
            webView.loadGrantingAppResources(URLRequest(url: url))
        }
    }

    /// WebKit loads a web extension's page only in a web view made from the configuration that the extension's context gives, and such a web view loads only that extension's pages. A web contents that starts at a loaded extension's page, as an options page or a tab that `tabs.create` opens at `runtime.getURL(…)`, starts from that configuration; any other starts from a new one.
    private static func baseConfiguration(loading url: URL?, in context: WebKitBrowserContext) -> (WKWebViewConfiguration, extensionBaseURL: URL?) {
        if #available(macOS 15.4, *), let url, let extensionContext = context.webExtensions?.extensionContext(ofPageAt: url),
           let configuration = extensionContext.webViewConfiguration {
            return (configuration, extensionContext.baseURL)
        }
        return (WKWebViewConfiguration(), nil)
    }

    /// For popups (window.open), a valid configuration keeps the opener's content controller, page scripts, and web extensions. `extensionBaseURL` is the opener's.
    /// `makePopup` rejects an unexpected controller. Direct callers receive a fresh controller instead of trapping.
    static func makePopup(parentConfiguration: WKWebViewConfiguration, extensionBaseURL: URL?, context: WebKitBrowserContext) -> WebKitWebContents? {
        guard parentConfiguration.userContentController is WebKitUserContentController else { return nil }
        return WebKitWebContents(parentConfiguration: parentConfiguration, extensionBaseURL: extensionBaseURL, context: context)
    }

    init(parentConfiguration: WKWebViewConfiguration, extensionBaseURL: URL?, context: WebKitBrowserContext) {
        let userContent: WebKitUserContentController
        if let existing = parentConfiguration.userContentController as? WebKitUserContentController {
            userContent = existing
        } else {
            userContent = WebKitUserContentController()
            parentConfiguration.userContentController = userContent
        }
        self.context = context
        self.userContent = userContent
        self.extensionBaseURL = extensionBaseURL
        // WebKit's copy of the opener's configuration shares the opener's preferences object, so a popup of a web page takes its own, which its page's pop-up rule (`applyPopupSetting(for:)`) then changes without the opener's. A popup of an extension's page keeps the extension's preferences; such a page never opens windows without a gesture.
        if extensionBaseURL == nil { parentConfiguration.preferences = Self.ownPreferences(like: parentConfiguration.preferences) }
        let webView = WebKitWebView(frame: .zero, configuration: parentConfiguration)
        self.webView = webView
        self.view = WebKitPageView(webView: webView)
        super.init()
        isPopup = true
        webView.contents = self
        context.webContentsTable.add(self)
        installBridge()
        installContextMenu()
        installAudibleScript()
        installPasskeyScript()
        allowInspection()
        // A popup keeps its opener's controller and sheets; counting it keeps the device's sheet off its opener while the popup does not simulate an iPhone.
        MainActor.assumeIsolated { userContent.add(member: self) }
    }

    /// Lets the page at `url`, the page that is about to load or by default the current one, open windows without a gesture as `WebKitBrowserContext.allowsPopups(at:)` says, and otherwise keeps the rule that it opens none. The navigation delegate calls it with each main frame response, before the page's scripts run, and again at the commit; the context calls it when the user's answer changes. A popup has preferences of its own, so its page leaves its opener's rule alone.
    func applyPopupSetting(for url: URL? = nil) {
        let allows = context.allowsPopups(at: url ?? webView.url)
        let preferences = webView.configuration.preferences
        if preferences.javaScriptCanOpenWindowsAutomatically != allows { preferences.javaScriptCanOpenWindowsAutomatically = allows }
    }

    /// New preferences with the public settings of `shared` and the private ones the adapter turns on, where the flags allow them, which blocks windows opened without a gesture until a page loads.
    private static func ownPreferences(like shared: WKPreferences) -> WKPreferences {
        let preferences = WKPreferences()
        preferences.minimumFontSize = shared.minimumFontSize
        preferences.javaScriptCanOpenWindowsAutomatically = false
        preferences.isFraudulentWebsiteWarningEnabled = shared.isFraudulentWebsiteWarningEnabled
        preferences.shouldPrintBackgrounds = shared.shouldPrintBackgrounds
        preferences.tabFocusesLinks = shared.tabFocusesLinks
        preferences.isTextInteractionEnabled = shared.isTextInteractionEnabled
        preferences.isSiteSpecificQuirksModeEnabled = shared.isSiteSpecificQuirksModeEnabled
        preferences.isElementFullscreenEnabled = shared.isElementFullscreenEnabled
        preferences.inactiveSchedulingPolicy = shared.inactiveSchedulingPolicy
        WebKitPictureInPictureAPI.enable(in: preferences)
        if WebKitInspectorAPI.isAllowed { WebKitInspectorAPI.enableDeveloperExtras(in: preferences) }
        return preferences
    }

    /// The web view inside a view that also holds the Web Inspector once it attaches.
    public let view: NSView
    public var url: URL? { webView.url ?? waitingPage?.url ?? historyItemWithoutPage?.url ?? unreachedURL }
    /// The address of the web contents' first page once its load fails, until the next load starts. WebKit keeps none, where Chromium keeps the address of a page it could not reach.
    var unreachedURL: URL?
    /// Whether a page opened the web contents. Its opener can write into the empty document that stays after a failed first load, so that document never takes the failed address.
    private(set) var isPopup = false

    /// A restored page or a terminated process can leave a history entry without a page to reload.
    fileprivate var historyItemWithoutPage: WKBackForwardListItem? {
        webView.url == nil ? webView.backForwardList.currentItem : nil
    }
    public var title: String { historyItemWithoutPage?.title ?? webView.title ?? "" }
    public private(set) var favicon: NSImage?
    private var faviconGeneration = 0
    /// The page whose lookup found `favicon`.
    private var faviconPageURL: URL?
    public var isLoading: Bool { webView.isLoading }
    public var canGoBack: Bool { webView.canGoBack }
    public var canGoForward: Bool { webView.canGoForward }
    /// WebKit's interaction state holds the back-forward list and each page's position. A page that waits for its extension keeps the state it opened with.
    public var restorableState: Data? {
        if let waitingPage { return waitingPage.state }
        return webView.interactionState as? Data
    }
    /// WebKit's own audio state where its flag allows it (`WebKitAudibleStateAPI`), else the media script's documents.
    public var isAudible: Bool { (WebKitAudibleStateAPI.isPlayingAudio(in: webView) ?? !audibleDocuments.isEmpty) && !isAudioMuted }
    private var cachedAudioMuted = false
    public var canSetAudioMuted: Bool { WebKitAudioMutingAPI.isAllowed(in: webView) }
    public var isAudioMuted: Bool {
        if let muted = WebKitAudioMutingAPI.isMuted(in: webView) { cachedAudioMuted = muted }
        return cachedAudioMuted
    }
    @discardableResult public func setAudioMuted(_ muted: Bool) -> Bool {
        guard WebKitAudioMutingAPI.setMuted(muted, in: webView) else { return false }
        cachedAudioMuted = muted
        uiDelegate?.webContentsDidChangeAudibleState(self)
        return true
    }
    /// WebKit reports the camera and the microphone as active or muted while the page holds them; it has no public state for screen sharing.
    public var isCapturingMedia: Bool { webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none }
    /// WebKit has no public state for picture in picture, so the media script reports each document's (`WebKitAudibleScript`).
    public var isInPictureInPicture: Bool { !pictureInPictureDocuments.isEmpty }

    public func download(_ url: URL) {
        webView.startDownload(using: URLRequest(url: url)) { [weak self] download in
            guard let self else { download.cancel(); return }
            self.context.webKitDownloads.add(download, from: self)
        }
    }

    /// `callAsyncJavaScript` runs with the user's gesture, which the request needs, in the client's world, whose functions the page cannot replace. The script settles within five seconds, so the call keeps the web view no longer.
    public func togglePictureInPicture(completion: @escaping (Bool) -> Void) {
        Task { @MainActor [weak self] in
            guard let webView = self?.webView else { return completion(false) }
            // A tab may predate the user enabling the private preference on flags://.
            WebKitPictureInPictureAPI.enable(in: webView.configuration.preferences)
            let result = try? await webView.callAsyncJavaScript("return await " + EnginePictureInPictureScript.toggle,
                                                                arguments: [:], in: nil, contentWorld: .defaultClient)
            completion(result as? Bool == true)
        }
    }

    public func setAutomaticPictureInPicture(_ enabled: Bool, sourceWindow: NSWindow?, completion: @escaping (Bool) -> Void) {
        Task { @MainActor [weak self] in
            guard let webView = self?.webView else { return completion(false) }
            WebKitPictureInPictureAPI.enable(in: webView.configuration.preferences)
            let result = try? await webView.callAsyncJavaScript("return await " + EnginePictureInPictureScript.automatic(starting: enabled),
                                                                arguments: [:], in: nil, contentWorld: .defaultClient)
            completion(result as? Bool == true)
        }
    }
    /// The site's zoom, which `pageZoom` shows unless `placementZoom` or `deviceEmulation` is set.
    private var siteZoom: Double = 1
    public var zoomFactor: Double {
        get { placementZoom == nil && deviceEmulation == nil ? webView.pageZoom : siteZoom }
        set {
            siteZoom = newValue
            if placementZoom == nil && deviceEmulation == nil { webView.pageZoom = newValue }
        }
    }
    /// The web view's own `pageZoom`, which belongs to this page alone, shows the placement's zoom in place of the site's.
    public var placementZoom: Double? {
        didSet {
            guard placementZoom != oldValue, deviceEmulation == nil else { return }
            if oldValue == nil { siteZoom = webView.pageZoom }
            webView.pageZoom = placementZoom ?? siteZoom
        }
    }

    /// A simulated device, as far as WebKit's public interface reaches: the device's user agent (`customUserAgent`), and its viewport's width, which `pageZoom` gives the page across the web view's own width, as the view changes size. WebKit's Web Inspector shares the page's view and sizes the web view itself, so the app does not size it to the device; the page's height, pixel ratio, touch, and safe area stay the Mac's. `EngineDeviceEmulation.scale` does not apply.
    public var deviceEmulation: EngineDeviceEmulation? {
        didSet {
            guard deviceEmulation != oldValue else { return }
            if oldValue == nil, deviceEmulation != nil {
                siteZoom = placementZoom == nil ? webView.pageZoom : siteZoom
                webView.postsFrameChangedNotifications = true
                deviceFrameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: webView, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.fitDeviceWidth() }
                }
            }
            guard let device = deviceEmulation else {
                deviceFrameObserver.map(NotificationCenter.default.removeObserver)
                deviceFrameObserver = nil
                webView.customUserAgent = nil
                webView.pageZoom = placementZoom ?? siteZoom
                syncDeviceStyleSheets()
                return
            }
            if webView.customUserAgent != device.userAgent { webView.customUserAgent = device.userAgent }
            fitDeviceWidth()
            syncDeviceStyleSheets()
        }
    }
    private var deviceFrameObserver: NSObjectProtocol?

    /// The zoom that lays the page out at the device's viewport width across the web view.
    private func fitDeviceWidth() {
        guard let device = deviceEmulation, device.viewportWidth > 0, webView.bounds.width > 0 else { return }
        let ratio = min(max(webView.bounds.width / Double(device.viewportWidth), 0.25), 5)
        // WebKit stores the zoom as a Float. If that rounds above the ratio, the viewport lands a point under the breakpoint, so step down one Float.
        var target = Float(ratio)
        let zoom: Double
        if Double(target) > ratio {
            target = target.nextDown
            zoom = Double(target)
        } else {
            zoom = ratio
        }
        if Float(webView.pageZoom) != target { webView.pageZoom = zoom }
    }
    public var mediaSession: any EngineMediaSession { webKitMediaSession }

    /// WebKit's find reports only whether a match exists. Once it selects the match, a script counts the matches in the page's visible text and places the selected one among them.
    public func find(_ text: String, forward: Bool, matchCase: Bool, completion: @escaping (EngineFindResult) -> Void) {
        findGeneration += 1
        let generation = findGeneration
        findNavigation = nil
        repeatFind = { [weak self] in
            self?.find(text, forward: true, matchCase: matchCase, completion: completion)
        }
        let configuration = WKFindConfiguration()
        configuration.backwards = !forward
        configuration.caseSensitive = matchCase
        webView.find(text, configuration: configuration) { [weak self] result in
            guard let self, self.findGeneration == generation else { return }
            guard result.matchFound else {
                self.findQuery = nil
                return completion(EngineFindResult(activeMatchOrdinal: 0, numberOfMatches: 0))
            }
            self.countMatches(of: text, matchCase: matchCase) { count, position in
                guard self.findGeneration == generation else { return }
                let result = Self.findResult(countedMatches: count, selectedMatch: position, previousOrdinal: self.findQuery == text ? self.findOrdinal : nil, forward: forward)
                self.findQuery = text
                self.findOrdinal = result.activeMatchOrdinal
                completion(result)
            }
        }
    }

    /// The result of a search WebKit found a match for, from the script's count and its position of the selected match. WebKit found a match the script may not see, such as one in a frame, so the count is at least one. Without the script's position, the active match moves one step from `previousOrdinal`, the position of the same search's last match, wrapping around at either end; a new search starts at the first match forward and the last backward.
    static func findResult(countedMatches: Int, selectedMatch: Int?, previousOrdinal: Int?, forward: Bool) -> EngineFindResult {
        let count = max(countedMatches, 1)
        let ordinal = selectedMatch ?? previousOrdinal.map { forward ? $0 % count + 1 : ($0 + count - 2) % count + 1 } ?? (forward ? 1 : count)
        return EngineFindResult(activeMatchOrdinal: min(ordinal, count), numberOfMatches: count)
    }

    func findDocumentDidCommit(_ navigation: WKNavigation?) {
        findGeneration += 1
        findQuery = nil
        findNavigation = repeatFind == nil ? nil : navigation
    }

    func findDocumentDidFinish(_ navigation: WKNavigation?) {
        guard let navigation, navigation === findNavigation, uiDelegate != nil else { return }
        repeatFind?()
    }

    public func stopFind() {
        repeatFind = nil
        findNavigation = nil
        findGeneration += 1
        findQuery = nil
    }

    /// Counts the matches in the text of visible elements, as find sees the page, and returns the position of the match that starts at the selection, or `nil` when the selection lies outside that text. A line break separates the text of different blocks, as in the text WebKit's find searches, so that no match spans two paragraphs or table cells, while text in inline elements runs on. It runs in its own script world, out of the page's reach.
    private func countMatches(of text: String, matchCase: Bool, completion: @escaping (Int, Int?) -> Void) {
        guard let query = try? JSONSerialization.data(withJSONObject: [text]), let queryJSON = String(data: query, encoding: .utf8) else { return completion(0, nil) }
        let script = """
        (() => {
          const [query] = \(queryJSON);
          const root = document.body || document.documentElement;
          if (!query || !root) return [0, -1];
          // Ignoring case, WebKit finds an accented letter by its plain letter, and a letter typed with an accent only with that accent. `split` sets the accents apart so that the search can skip them, except from a letter that the user's language compares as its own, such as й or, in German, ä.
          const compare = new Intl.Collator(undefined, { usage: "search", sensitivity: "base" }).compare, letters = new Map();
          const split = (c) => {
            if (!letters.has(c)) {
              const parts = c.normalize("NFD");
              letters.set(c, compare(c, parts.replace(/[\\u0300-\\u036f]/g, "")) === 0 ? parts : c);
            }
            return letters.get(c);
          };
          const fold = (s) => {
            s = s.replace(/\\u00a0/g, " ").replace(/[‘’]/g, "'").replace(/[“”]/g, '"');
            return \(matchCase ? "s" : "s.toLocaleLowerCase().normalize('NFC').replace(/[\\u00c0-\\u052f\\u1e00-\\u1fff]/g, split)");
          };
          const needle = new RegExp(fold(query).replace(/([^\\u0300-\\u036f])([\\u0300-\\u036f]*)/gu, (_, c, accents) => {
            const literal = c.replace(/[\\\\^$.*+?()[\\]{}|/]/, "\\\\$&") + accents;
            return \(matchCase ? "literal" : "literal + (accents ? '(?![\\u0300-\\u036f])' : '[\\u0300-\\u036f]*')");
          }), "gu");
          const selection = getSelection();
          const range = selection && selection.rangeCount ? selection.getRangeAt(0) : null;
          const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, { acceptNode(node) {
            if (node.nodeType === Node.ELEMENT_NODE) {
              if (node.localName !== "br") return NodeFilter.FILTER_SKIP;
              return getComputedStyle(node).display === "none" ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
            }
            const parent = node.parentElement;
            if (!parent || parent.closest("script, style, noscript, template")) return NodeFilter.FILTER_REJECT;
            return parent.checkVisibility && !parent.checkVisibility() ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
          } });
          const inline = new Map();
          const isInline = (element) => {
            if (!inline.has(element)) {
              const display = getComputedStyle(element).display;
              inline.set(element, display.startsWith("inline") || display === "contents");
            }
            return inline.get(element);
          };
          const blockOf = (node) => {
            let element = node.parentElement;
            while (element && element !== root && isInline(element)) element = element.parentElement;
            return element;
          };
          let haystack = "", mark = -1, block, trailingSpace = false;
          for (let node = walker.nextNode(); node; node = walker.nextNode()) {
            const nodeBlock = blockOf(node);
            if (node.localName === "br" || (haystack && nodeBlock !== block)) {
              haystack += "\\n";
              trailingSpace = false;
            }
            block = nodeBlock;
            if (node.localName === "br") continue;
            const space = getComputedStyle(node.parentElement).whiteSpace;
            const collapse = space === "normal" || space === "nowrap" || space === "pre-line";
            const render = (s) => {
              if (collapse) {
                s = s.replace(space === "pre-line" ? /[ \\t]+/g : /[ \\t\\r\\n]+/g, " ");
                if (trailingSpace && s.startsWith(" ")) s = s.slice(1);
              }
              return fold(s);
            };
            if (range && node === range.startContainer) mark = haystack.length + render(node.data.slice(0, range.startOffset)).length;
            haystack += render(node.data);
            if (node.data) trailingSpace = collapse && (space === "pre-line" ? /[ \\t]$/ : /[ \\t\\r\\n]$/).test(node.data);
          }
          let count = 0, position = -1;
          for (const match of haystack.matchAll(needle)) {
            count += 1;
            if (mark >= 0 && position < 0 && match.index >= mark) position = count;
          }
          return [count, position];
        })()
        """
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { result in
            guard case .success(let value) = result, let numbers = value as? [NSNumber], numbers.count == 2 else { return completion(0, nil) }
            let position = numbers[1].intValue
            completion(numbers[0].intValue, position > 0 ? position : nil)
        }
    }
    /// The page view keeps its web view at its bounds after every change in size (`WebKitPageView.fillWithWebView()`); once a scale ends, it checks again.
    public func viewDidEndScale() {
        (view as? WebKitPageView)?.fillWithWebView()
    }

    public func captureViewport(completion: @escaping (NSImage?) -> Void) {
        webView.takeSnapshot(with: nil) { image, _ in completion(image) }
    }
    /// `takeSnapshot` draws only what is on screen and leaves the rest of a larger rectangle blank, so the whole page comes from `createPDF`, which draws the document from its top-left corner at the current zoom as one page. The page is drawn off the main thread at the window's backing scale, or lower when a side would otherwise pass `maximumCaptureSide` pixels.
    public func captureFullPage(completion: @escaping (NSImage?) -> Void) {
        let scale = webView.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        webView.createPDF { result in
            guard case .success(let data) = result else { return completion(nil) }
            DispatchQueue.global(qos: .userInitiated).async {
                let image = Self.image(fromPDF: data, scale: scale)
                DispatchQueue.main.async { completion(image) }
            }
        }
    }
    /// The longest side, in pixels, of a full-page capture.
    private static let maximumCaptureSide: CGFloat = 16_384
    /// Draws the first page of a PDF over white at `scale` pixels per point. The image's size is the page's size in points.
    private static func image(fromPDF data: Data, scale: CGFloat) -> NSImage? {
        guard let provider = CGDataProvider(data: data as CFData), let page = CGPDFDocument(provider)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        guard box.width >= 1, box.height >= 1 else { return nil }
        let scale = min(scale, maximumCaptureSide / box.width, maximumCaptureSide / box.height)
        let width = Int((box.width * scale).rounded(.up))
        let height = Int((box.height * scale).rounded(.up))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage().map { NSImage(cgImage: $0, size: box.size) }
    }
    /// Why `createPDF(completion:)` failed.
    public enum PDFError: Error {
        case exportFailed
    }
    /// Renders a paginated PDF on the system's default paper with the page's print styles, as Chromium does. WebKit's print operation saves it without a panel and runs modal for the window, because `run()` never finishes for a web view. `createPDF` draws the whole page as one tall page, so it serves only a page outside a window.
    public func createPDF(completion: @escaping (Result<Data, Error>) -> Void) {
        guard let window = webView.window else {
            webView.createPDF { completion($0) }
            return
        }
        let job = PDFPrintJob(completion: completion)
        guard let printInfo = NSPrintInfo.shared.copy() as? NSPrintInfo else {
            completion(.failure(CocoaError(.fileWriteUnknown)))
            return
        }
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = job.file
        let operation = webView.printOperation(with: printInfo)
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        operation.view?.frame = webView.bounds
        operation.runModal(for: window, delegate: job, didRun: #selector(PDFPrintJob.printOperationDidRun(_:success:contextInfo:)), contextInfo: Unmanaged.passRetained(job).toOpaque())
    }
    public func exitFullscreen() { webView.closeAllMediaPresentations(completionHandler: nil) }
    /// Ends the page, with any replacement that waits to load and any wait for an extension. A web view keeps its page, with the page's media and scripts, for as long as anything holds it, so the page leaves its media presentations, pauses its media, and moves to a blank page without its delegates. The bridge goes first: its observations would report the blank page's address, which the load sets before it returns, to the tab and the profile's extensions.
    func discard() {
        stopFind()
        // A page waiting on its `alert`, `confirm`, or `prompt` stops there and would keep the blank page from loading, so the dialog gets its safe answer first, as Chromium dismisses a closing page's dialogs.
        dismissDialogBeforeNavigation()
        pendingReplacement = nil
        stopWaitingForExtension()
        webView.stopLoading()
        webView.closeAllMediaPresentations(completionHandler: nil)
        webView.pauseAllMediaPlayback(completionHandler: nil)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        bridge = nil
        webView.load(URLRequest(url: URL(string: "about:blank")!))
        // The page no longer counts toward the shared sheets, so the remaining members get theirs at once.
        MainActor.assumeIsolated { userContent.remove(member: self) }
    }
    /// A `WKDownload` continues after its web view closes.
    public var closingStopsDownloads: Bool { false }
    /// WebKit has no public way to run `beforeunload` handlers.
    public func tryToClose(completion: @escaping (Bool) -> Void) { completion(true) }
    /// The Web Inspector inside the app while its private API flags allow it; otherwise none.
    public var devTools: (any EngineDevTools)? { WebKitInspectorAPI.isAllowed ? inspector : nil }
    private lazy var inspector = WebKitDevTools(webView: webView, pageView: view as? WebKitPageView)
    public var input: (any EngineInput)? { webKitInput }
    private lazy var webKitInput = WebKitInput(webView: webView)

    /// Lets the system's browser inspect the page, which keeps working when the Web Inspector inside the app is off.
    private func allowInspection() {
        webView.isInspectable = true
    }

    /// Tries the page's icon declarations, manifest, touch icons, and `/favicon.ico`, sending the first decoded image to the UI delegate, after a document loads or the page changes its icon links (`WebKitFaviconScript`). The previous icon stays until the new one arrives, and stays when none loads, unless it came from another host's page (`FaviconLoader.keepsIcon(from:to:)`). The lookup runs in a world of the app's own: `evaluateJavaScript` runs with a user gesture, which in the page's world would reach a DOM method the page replaced, and with it a file chooser or a popup after every load.
    func refreshFavicon() {
        guard let pageURL = webView.url else { return }
        faviconGeneration += 1
        let generation = faviconGeneration
        if favicon != nil, !FaviconLoader.keepsIcon(from: faviconPageURL, to: pageURL) {
            favicon = nil
            faviconPageURL = nil
            uiDelegate?.webContentsDidChangeFavicon(self)
        }
        let script = "document.head ? document.head.innerHTML.slice(0, 1048576) : ''"
        webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.faviconGeneration == generation, self.webView.url == pageURL else { return }
            let head = try? result.get() as? String
            FaviconLoader.loadPageIcon(for: pageURL, headHTML: head) { [weak self] image in
                guard let self, let image, self.faviconGeneration == generation, self.webView.url == pageURL else { return }
                self.favicon = image
                self.faviconPageURL = pageURL
                self.uiDelegate?.webContentsDidChangeFavicon(self)
            }
        }
    }
}

extension WebKitWebContents {
    /// Wraps a dialog's completion so that it runs once, from the sheet or from a navigation the user starts, whichever comes first.
    func trackDialog<Answer>(safeAnswer: Answer, completion: @escaping (Answer) -> Void) -> (Answer) -> Void {
        var answered = false
        let answer: (Answer) -> Void = { [weak self] value in
            guard !answered else { return }
            answered = true
            self?.dismissPendingDialog = nil
            completion(value)
        }
        dismissPendingDialog = { answer(safeAnswer) }
        return answer
    }

    /// The page stops while its dialog waits, so a navigation the user starts would not begin. Dismiss the dialog first, as on the Chromium engine.
    func dismissDialogBeforeNavigation() {
        guard let dismiss = dismissPendingDialog else { return }
        suppressesDialogs = true
        dismiss()
        uiDelegate?.webContentsDidCancelDialogs(self)
    }

    func loadingStateDidChange() {
        if !webView.isLoading {
            suppressesDialogs = false
        }
        uiDelegate?.webContentsDidChangeLoadingState(self)
    }
}

extension WKWebView {
    /// Loads `request`. A page of the app's own, a file inside the app's bundle such as an internal page (`flags://`), loads with read access to its folder, so that the style sheet and pictures beside it load as well: `load(_:)` gives the page of a file only that file. Any other file keeps that narrower access.
    func loadGrantingAppResources(_ request: URLRequest) {
        if let url = request.url, url.isFileURL, url.standardizedFileURL.path.hasPrefix(Bundle.main.bundleURL.standardizedFileURL.path + "/") {
            loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            load(request)
        }
    }
}

/// The navigation controller of a WebKit tab, which drives its web view.
public final class WebKitNavigationController: EngineNavigationController {
    let webView: WKWebView
    private weak var contents: WebKitWebContents?

    init(webView: WKWebView, contents: WebKitWebContents) {
        self.webView = webView
        self.contents = contents
    }

    public lazy var backForwardList: any EngineBackForwardList = WebKitBackForwardList(webView: webView)
    public func load(_ request: URLRequest) {
        contents?.dismissDialogBeforeNavigation()
        contents?.appLoadURL = request.url?.absoluteURL
        webView.loadGrantingAppResources(request)
    }
    public func reload() { reload(ignoringCache: false) }
    public func reloadWithoutCache() { reload(ignoringCache: true) }

    private func reload(ignoringCache: Bool) {
        contents?.dismissDialogBeforeNavigation()
        if let item = contents?.historyItemWithoutPage {
            // Revisit the existing entry. Loading its address would insert another copy into Back.
            webView.go(to: item)
        } else if webView.url == nil, let url = contents?.unreachedURL {
            load(URLRequest(url: url))
        } else if ignoringCache {
            webView.reloadFromOrigin()
        } else {
            webView.reload()
        }
    }
    public func stop() { webView.stopLoading() }
    // Without an entry nothing loads, and the dialog would stay suppressed until another load ends.
    public func goBack() {
        guard webView.canGoBack else { return }
        contents?.dismissDialogBeforeNavigation()
        webView.goBack()
    }
    public func goForward() {
        guard webView.canGoForward else { return }
        contents?.dismissDialogBeforeNavigation()
        webView.goForward()
    }
    // WebKit loads any item, even one from another web view's list.
    public func go(to item: any EngineBackForwardListItem) {
        guard let item = (item as? WebKitBackForwardListItem)?.item,
              webView.backForwardList.backList.contains(item) || webView.backForwardList.forwardList.contains(item) else { return }
        contents?.dismissDialogBeforeNavigation()
        webView.go(to: item)
    }
}

/// Reads the live `WKBackForwardList` on every access.
final class WebKitBackForwardList: EngineBackForwardList {
    let webView: WKWebView

    init(webView: WKWebView) {
        self.webView = webView
    }

    var backList: [any EngineBackForwardListItem] { webView.backForwardList.backList.map(WebKitBackForwardListItem.init) }
}

/// Wraps a `WKBackForwardListItem` in the engine item protocol. `go(to:)` unwraps it.
final class WebKitBackForwardListItem: EngineBackForwardListItem {
    let item: WKBackForwardListItem

    init(_ item: WKBackForwardListItem) {
        self.item = item
    }

    var url: URL { item.url }
    var title: String { item.title ?? "" }
}

/// The private navigation action property that tells whether a window a page opens comes from the user's click or key, behind its flags on `flags://`. With it, a site without a pop-up answer may open windows without a gesture, which reach the app marked as not the user's; without it, WebKit refuses them as it does on a blocked site.
enum WebKitPopupGestureAPI {
    static let apiID = "webkit.navigationActionIsUserInitiated"
    static let featureID = "webkit.popupGesture"
    static let getter = NSSelectorFromString("_isUserInitiated")

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: apiID, name: "WKNavigationAction._isUserInitiated", framework: "WebKit") {
            WKNavigationAction.instancesRespond(to: getter)
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Pop-ups and links to other apps on WebKit", apiIDs: [apiID], area: .pages))
    }

    /// Whether the feature may run now. WebKit asks on the main thread, where the flags live.
    static var isAllowed: Bool { MainActor.assumeIsolated { PrivateAPIFlags.shared.allows(featureID) } }

    /// Whether the user's click or key leads to an address for another app. WebKit names a mouse button only for a link the user follows, since a script can follow one on its own.
    static func initiatedExternalLink(_ action: WKNavigationAction) -> Bool {
        let isLink = action.navigationType == .linkActivated
        if isLink, action.buttonNumber != 0 { return true }
        guard isAllowed, action.responds(to: getter) else { return isLink }
        return action.value(forKey: "_isUserInitiated") as? Bool == true
    }

    /// Whether the user's click or key opened the window that `action` asks for from `webView`'s page, whose site the user allowed pop-ups on when `siteAllows` is true (`isUserInitiated(canOpenWindowsAutomatically:isAllowed:recorded:siteAllows:)`).
    static func isUserInitiated(_ action: WKNavigationAction, from webView: WKWebView, siteAllows: Bool) -> Bool {
        let canOpen = webView.configuration.preferences.javaScriptCanOpenWindowsAutomatically
        let allowed = canOpen && isAllowed
        // Key-value coding finds the underscored getter the availability check looked for.
        let recorded = allowed && action.responds(to: getter) ? action.value(forKey: "_isUserInitiated") as? Bool : nil
        return isUserInitiated(canOpenWindowsAutomatically: canOpen, isAllowed: allowed, recorded: recorded, siteAllows: siteAllows)
    }

    /// Always true while the page may open no window on its own, since WebKit then opens none without the user's click or key; otherwise as the action records it, while the flags allow reading it. Without the flags, or without a record, the window counts as the user's only on a site the user allowed pop-ups on, whose windows all open: a page that loaded while the flags were on keeps its leave to open windows on its own after they go off, until its next page, and its windows then wait for the user rather than open.
    static func isUserInitiated(canOpenWindowsAutomatically: Bool, isAllowed: Bool, recorded: Bool?, siteAllows: Bool) -> Bool {
        guard canOpenWindowsAutomatically else { return true }
        guard isAllowed, let recorded else { return siteAllows }
        return recorded
    }
}

/// The private WebKit preference that allows picture in picture, behind its flags on `flags://`.
enum WebKitPictureInPictureAPI {
    static let apiID = "webkit.pictureInPicturePlayback"
    static let featureID = "webkit.pictureInPicture"
    // WebKit names the preference with a leading underscore; `setAllowsPictureInPictureMediaPlayback:` does not exist.
    static let setter = NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: apiID, name: "WKPreferences._allowsPictureInPictureMediaPlayback", framework: "WebKit") {
            WKPreferences.instancesRespond(to: setter)
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Picture in picture on WebKit", apiIDs: [apiID], area: .media))
    }

    static func enable(in preferences: WKPreferences) {
        guard MainActor.assumeIsolated({ PrivateAPIFlags.shared.allows(featureID) }),
              preferences.responds(to: setter) else { return }
        // Key-value coding finds the underscored setter for the key without its underscore.
        preferences.setValue(true, forKey: "allowsPictureInPictureMediaPlayback")
    }
}
