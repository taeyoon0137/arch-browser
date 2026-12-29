// Chromium is the primary engine. This adapter implements the `ARCHEngine` protocols using the Chromium Embedded Framework (CEF) through the Objective-C bridge.
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import CEFBridge
import Foundation

/// The Chromium engine, which runs through CEF from the framework at `frameworkPath`.
public final class ChromiumEngine: Engine {
    public let kind: EngineKind = .chromium
    public let capabilities: Set<EngineCapability> = [.extensions]
    /// Arch's engine runs Chromium's own extension system in every Alloy style browser (VI.1), so the CEF version, which the bridge builds with, names it.
    public var extensionRuntimeVersion: String? { ARCHCEFRuntime.cefVersion }
    /// The system folder of host manifests that Chromium reads itself for a name that `NativeMessagingHosts` in its user data directory lacks, following links: Chromium's `DIR_NATIVE_MESSAGING` on the Mac, which the pinned framework names. No link of Arch's decides what Chromium finds there.
    public var systemNativeMessagingHosts: URL { URL(fileURLWithPath: "/Library/Application Support/Chromium/NativeMessagingHosts", isDirectory: true) }
    let frameworkPath: String
    let helperPath: String?
    private let accessibility = MainActor.assumeIsolated { ChromiumAccessibility() }

    /// Returns `nil` if the framework directory is missing, allowing the app to fall back to WebKit.
    public init?(frameworkPath: String, helperPath: String?) {
        guard FileManager.default.fileExists(atPath: frameworkPath) else { return nil }
        self.frameworkPath = frameworkPath
        self.helperPath = helperPath
    }

    /// Why the engine or one of its profiles did not start, which the app shows in its debug window.
    public enum StartError: LocalizedError {
        /// `CefInitialize` failed.
        case initializationFailed
        /// CEF refused the profile of a context with a storage identifier.
        case profileUnavailable

        public var errorDescription: String? {
            switch self {
            case .initializationFailed: localized("CEF did not initialize.")
            case .profileUnavailable: localized("CEF refused the Persona's profile folder.")
            }
        }
    }

    public func makeApplication(configuration: EngineApplicationConfiguration) throws -> any EngineApplication {
        // A removal that a quit cut short leaves a renamed profile, which goes here even when no list names its Persona any more, as after a session that did not load.
        Self.deleteRemovedProfiles(in: configuration.chromiumProfileRoots)
        Self.linkNativeMessagingHosts(configuration)
        // Pages see the languages WebKit's pages see: the app's preferred languages, which Settings ▸ General ▸ Browser and Language sets for the next launch.
        let languages = Locale.preferredLanguages
        let safeStorage = ChromiumSafeStorage.runAtLaunch(rootCache: configuration.chromiumRootCache)
        guard ARCHCEFRuntime.initialize(withFrameworkPath: frameworkPath, helperPath: helperPath, cachePath: configuration.chromiumRootCache.path,
                                        acceptLanguageList: ChromiumLanguages.acceptLanguageList(from: languages), locale: ChromiumLanguages.locale(from: languages),
                                        keychainService: safeStorage.service, keychainAccount: safeStorage.account) else {
            throw StartError.initializationFailed
        }
        // The engine starts on the main thread, where the flags live.
        MainActor.assumeIsolated {
            accessibility.start()
            ChromiumDevToolsFrontend.register(frameworkPath: frameworkPath)
        }
        ChromiumWebNotifications.start()
        return ChromiumApplication(configuration: configuration)
    }

    /// CEF may keep a loaded profile's files open, so nothing is removed while it runs. Otherwise the profile's directories get a new name at once, which no context loads, and are deleted in the background. The report waits for the deletion, so a quit before it finishes leaves the identifier to a later launch.
    public func removeStoredData(forStorage identifier: UUID, configuration: EngineApplicationConfiguration, completion: @escaping (Bool) -> Void) {
        guard !ARCHCEFRuntime.isInitialized() else { return completion(false) }
        let roots = configuration.chromiumProfileRoots
        let profiles = roots.map { $0.appendingPathComponent(Self.profileName(forStorage: identifier)) }
        // A missing directory has nothing to move, and one that does not move stays for the check below.
        for profile in profiles {
            try? FileManager.default.moveItem(at: profile, to: profile.appendingPathExtension(Self.removedProfileExtension))
        }
        Self.deleteRemovedProfiles(in: roots) {
            let leftovers = profiles + profiles.map { $0.appendingPathExtension(Self.removedProfileExtension) }
            completion(!leftovers.contains { FileManager.default.fileExists(atPath: $0.path) })
        }
    }

    /// Chromium reads the host manifests of the native apps that extensions reach from `NativeMessagingHosts` in its user data directory, the root cache path. A link there to the app's folder of the same name, from which the app answers WebKit's extensions, gives both engines one set of hosts; Chromium follows it.
    private static func linkNativeMessagingHosts(_ configuration: EngineApplicationConfiguration) {
        try? FileManager.default.createDirectory(at: configuration.chromiumRootCache, withIntermediateDirectories: true)
        linkNativeMessagingHosts(at: configuration.chromiumRootCache.appendingPathComponent("NativeMessagingHosts"),
                                 to: configuration.userDataDirectory.appendingPathComponent("NativeMessagingHosts", isDirectory: true))
    }

    /// Makes `link` a link to `folder`. A folder already at `link`, as an earlier build or Chromium left, would hide every host of the app's folder from Chromium's extensions, whose native apps then stay out of reach ("Specified native messaging host not found."), so its items move to `folder`, where an item of the same name that `folder` holds stays and the moved one is set aside beside `link`, and the link takes its place. A link to another place, as one to an earlier home, is replaced. Another kind of item stays.
    static func linkNativeMessagingHosts(at link: URL, to folder: URL) {
        let fileManager: FileManager = .default
        let destination = folder.standardizedFileURL.path
        if let type = (try? fileManager.attributesOfItem(atPath: link.path))?[.type] as? FileAttributeType {
            switch type {
            case .typeSymbolicLink:
                guard let target = try? fileManager.destinationOfSymbolicLink(atPath: link.path),
                      URL(fileURLWithPath: target, relativeTo: link.deletingLastPathComponent()).standardizedFileURL.path != destination else { return }
                guard (try? fileManager.removeItem(at: link)) != nil else { return }
            case .typeDirectory:
                guard moveNativeMessagingHosts(from: link, to: folder, fileManager: fileManager) else { return }
            default:
                return
            }
        }
        try? fileManager.createSymbolicLink(at: link, withDestinationURL: folder)
    }

    /// Moves the items of the folder at `link` into `folder` and removes it. An item whose name `folder` already holds goes to a folder beside `link` instead, so nothing is lost. False when the folder stays.
    private static func moveNativeMessagingHosts(from link: URL, to folder: URL, fileManager: FileManager) -> Bool {
        guard let items = try? fileManager.contentsOfDirectory(atPath: link.path) else { return false }
        try? fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        var setAside: URL?
        for item in items {
            let source = link.appendingPathComponent(item)
            var target = folder.appendingPathComponent(item)
            if (try? fileManager.attributesOfItem(atPath: target.path)) != nil {
                if setAside == nil {
                    let aside = link.deletingLastPathComponent().appendingPathComponent("NativeMessagingHosts-\(UUID().uuidString).moved")
                    guard (try? fileManager.createDirectory(at: aside, withIntermediateDirectories: false)) != nil else { return false }
                    setAside = aside
                }
                target = setAside!.appendingPathComponent(item)
            }
            guard (try? fileManager.moveItem(at: source, to: target)) != nil else { return false }
        }
        return (try? fileManager.removeItem(at: link)) != nil
    }

    /// The profile of a context with a storage identifier is named by this prefix and the identifier. A removed one also has the extension until its deletion finishes.
    static let profileNamePrefix = "Persona-"
    private static let removedProfileExtension = "removed"
    /// Deletes removed profiles one at a time, so that two deletions never race over one directory.
    private static let profileDeletionQueue = DispatchQueue(label: "xyz.taeyoon.arch.chromium.profile-deletion", qos: .utility)

    fileprivate static func profileName(forStorage identifier: UUID) -> String {
        profileNamePrefix + identifier.uuidString
    }

    /// Deletes, in the background, every profile directory that `removeStoredData` renamed under `roots`, then calls `completion` on the main thread.
    private static func deleteRemovedProfiles(in roots: [URL], completion: @escaping () -> Void = {}) {
        profileDeletionQueue.async {
            for root in roots {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
                for name in names where name.hasPrefix(profileNamePrefix) && (name as NSString).pathExtension == removedProfileExtension {
                    try? FileManager.default.removeItem(at: root.appendingPathComponent(name))
                }
            }
            DispatchQueue.main.async(execute: completion)
        }
    }
}

extension EngineApplicationConfiguration {
    /// CEF's root cache path. The global profile is `Default` under it, and the profile of a context with a storage identifier is `Persona-<UUID>` beside it.
    var chromiumRootCache: URL { cacheDirectory.appendingPathComponent("Chromium") }

    /// The directories that hold Chromium profiles: the root cache path and, for a root under the user's Application Support directory, its counterpart under the user's Caches directory, where Chromium keeps each profile's HTTP and code caches.
    var chromiumProfileRoots: [URL] {
        let applicationSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].path + "/"
        let rootCache = chromiumRootCache.path
        guard rootCache.hasPrefix(applicationSupport) else { return [chromiumRootCache] }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return [chromiumRootCache, caches.appendingPathComponent(String(rootCache.dropFirst(applicationSupport.count)))]
    }

    func chromiumProfile(forStorage identifier: UUID) -> URL {
        chromiumRootCache.appendingPathComponent(ChromiumEngine.profileName(forStorage: identifier))
    }
}

/// The Chromium engine in the app's process. It makes a CEF request context for each profile and a browser for each tab.
public final class ChromiumApplication: EngineApplication {
    public let engineKind: EngineKind = .chromium
    public weak var delegate: (any EngineApplicationDelegate)?
    let configuration: EngineApplicationConfiguration
    /// When the engine started in this launch, as CEF had just initialized: an extension package installed before it is the one that Chromium read when it started a profile.
    let startedAt = Date()

    init(configuration: EngineApplicationConfiguration) {
        self.configuration = configuration
    }

    /// A context without a storage identifier uses CEF's global request context; one with an identifier gets a request context of its own, which browsers can use at once.
    public func createBrowserContext(storageIdentifier: UUID?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        let requestContext: ARCHCEFRequestContext?
        if let storageIdentifier {
            requestContext = ARCHCEFRequestContext(cachePath: configuration.chromiumProfile(forStorage: storageIdentifier).path)
        } else {
            requestContext = .global
        }
        guard let requestContext else { return completion(.failure(ChromiumEngine.StartError.profileUnavailable)) }
        let context = ChromiumBrowserContext(requestContext: requestContext)
        context.application = self
        // A session can reach the profile without Chromium seeing the provider's sign-in, as cookies copied from WebKit or an import do, and a sign-out that Chromium recorded earlier would then hide it from every federated sign-in.
        requestContext.visitAllCookies { [weak requestContext] cookies in
            requestContext?.forgetIdentityProviderSignOut(forCookieDomains: ChromiumBrowser.identityProviderCookieDomains(of: cookies.map(ChromiumBrowser.engineCookie)))
        }
        // The extensions start with the profile, so that what Chromium kept from an earlier run follows the app from the start.
        _ = context.extensions
        completion(.success(context))
    }
    /// The profile whose off-the-record profiles private windows get when no Persona's profile is their parent (`createEphemeralBrowserContext(completion:)`): `Private` under the root cache path, made at first use, into which Arch loads no extension. Chromium runs a parent's extensions that it allows off the record in its off-the-record profiles, so no Persona's profile can be that parent, and a request context with an empty cache path is an off-the-record profile of the primary user profile, the default Persona's (`ChromeBrowserContext::ProfileCreated`). Its tabs browse only in their off-the-record profiles, so it keeps no browsing data.
    private var extensionFreeParent: ARCHCEFRequestContext?

    /// Never with extensions, and never with a Persona's: an off-the-record profile of the extension-free parent (`extensionFreeParent`), kept in memory like a profile with an empty cache path. Fails when that profile does not open.
    public func createEphemeralBrowserContext(completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        if extensionFreeParent == nil {
            extensionFreeParent = ARCHCEFRequestContext(cachePath: configuration.chromiumRootCache.appendingPathComponent(Self.extensionFreeProfileName).path)
            // Its off-the-record profiles take its pop-up default, which lets every window reach the app, as a Persona's profile does (`ChromiumBrowserContext.init(requestContext:allowsExtensions:isOffTheRecord:)`).
            extensionFreeParent?.setPermissionSetting(.allow, forPermissions: .popups, origin: "")
        }
        guard let parent = extensionFreeParent, let requestContext = ARCHCEFRequestContext.makeOffTheRecord(of: parent) else {
            return completion(.failure(EngineBrowserContextError.ephemeralStorageUnavailable))
        }
        let context = ChromiumBrowserContext(requestContext: requestContext, allowsExtensions: false)
        context.application = self
        completion(.success(context))
    }
    /// The folder of `extensionFreeParent` under the root cache path.
    static let extensionFreeProfileName = "Private"

    /// With `runsExtensions` and the originating Persona's profile, creates a new off-the-record profile of that profile (`ARCHCEFRequestContext.makeOffTheRecord(of:)`, Arch's engine change VI.12), kept in memory like a profile with an empty cache path. Chromium keeps every extension service of an off-the-record profile in the original profile. The Persona's allowed extensions (`ChromiumExtensions.setAllowsPrivateWindows(_:for:)`) therefore run on private tabs with the Persona's extension state (`docs/plugins.md`, Private windows); the private profile's extensions object loads nothing of its own. Otherwise behaves as `createEphemeralBrowserContext(completion:)`, whose profile runs no Persona's extensions.
    public func createEphemeralBrowserContext(runsExtensions: Bool, of origin: (any EngineBrowserContext)?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        guard runsExtensions, let origin = origin as? ChromiumBrowserContext else { return createEphemeralBrowserContext(completion: completion) }
        guard let requestContext = ARCHCEFRequestContext.makeOffTheRecord(of: origin.requestContext) else {
            return completion(.failure(EngineBrowserContextError.ephemeralStorageUnavailable))
        }
        let context = ChromiumBrowserContext(requestContext: requestContext, isOffTheRecord: true)
        context.application = self
        completion(.success(context))
    }
    private var rendererCrashCount = 0
    /// Counts renderer process exits across all tabs and reports the running total.
    func rendererDidCrash() {
        rendererCrashCount += 1
        delegate?.application(self, didReceiveRendererProcessCrash: rendererCrashCount)
    }
    public func createBrowser(context: any EngineBrowserContext) -> any EngineBrowser {
        guard let context = context as? ChromiumBrowserContext else {
            preconditionFailure("Chromium browsers require a Chromium browser context")
        }
        return ChromiumBrowser(context: context)
    }
}

/// One profile, whose request context keeps its cookies, site storage, caches, and permission answers for the app's lifetime.
public final class ChromiumBrowserContext: NSObject, EngineBrowserContext, ARCHCEFRequestContextDelegate {
    public var preferences = EnginePreferences()
    public weak var delegate: (any EngineBrowserContextDelegate)?
    weak var application: ChromiumApplication?
    let chromiumDownloads = ChromiumDownloads()
    let requestContext: ARCHCEFRequestContext
    private let allowsExtensions: Bool
    /// Whether this is an off-the-record profile of a Persona's profile, running extensions from that profile (`ChromiumApplication.createEphemeralBrowserContext(runsExtensions:of:completion:)`).
    let isOffTheRecord: Bool

    /// The context hears the requests of the profile's service workers. A request context that two contexts share, as the global one would be, reaches the one made last.
    init(requestContext: ARCHCEFRequestContext, allowsExtensions: Bool = true, isOffTheRecord: Bool = false) {
        self.requestContext = requestContext
        self.allowsExtensions = allowsExtensions
        self.isOffTheRecord = isOffTheRecord
        super.init()
        requestContext.delegate = self
        // Chromium's popup blocker would drop a window a page opens without a gesture before the app hears of it, so the profile's default lets every one through to `cefBrowserCanAdoptPopup`, and the app decides: it holds such a window until the user opens it, or refuses it on a site the user blocked. Empty addresses set the default (`CefRequestContext::SetContentSetting`); an off-the-record profile cannot take one and inherits its own profile's, with that profile's per-site settings beneath its own, so the app allows pop-ups in a private profile on each site its Persona blocks them on, since a private tab keeps no answer and asks.
        if !isOffTheRecord { requestContext.setPermissionSetting(.allow, forPermissions: .popups, origin: "") }
    }

    public var downloads: any EngineDownloads { chromiumDownloads }
    public var extensions: (any EngineExtensions)? { allowsExtensions ? chromiumExtensions : nil }
    private lazy var chromiumExtensions = ChromiumExtensions(context: self)

    /// Chromium keeps every answer its own prompt gives, such as one for geolocation or notifications, and gives it without asking again, so the kept answers follow the app's. Pop-ups follow the app's answer the same way: Block turns Chromium's popup blocker on for the site, which then blocks windows opened without a gesture, and Allow or no answer leaves the profile's default, which lets them reach the app (`init(requestContext:allowsExtensions:isOffTheRecord:)`).
    public func setRememberedPermission(_ allowed: Bool?, for type: EnginePermissionType, origin: URL) {
        let permission: ARCHCEFPermission = switch type {
        case .camera: .camera
        case .microphone: .microphone
        case .screenCapture: .screenCapture
        case .geolocation: .geolocation
        case .notifications: .notifications
        case .clipboard: .clipboard
        case .midi: .midi
        case .popups: .popups
        }
        let setting: ARCHCEFPermissionSetting = switch allowed {
        case true?: .allow
        case false?: .block
        case nil: .ask
        }
        requestContext.setPermissionSetting(setting, forPermissions: permission, origin: origin.absoluteString)
    }

    /// A service worker's `clients.openWindow()`, as after a click on its notification, opens a tab through the delegate, whose browser the bridge hands to Chromium so that the worker's promise resolves with its window. Without a delegate, or for an address the app cannot read, Chromium handles it, which opens nothing that the app shows.
    public func cefRequestContextOpenTab(withURL url: String, completion: @escaping (ARCHCEFBrowser?) -> Void) -> Bool {
        guard let delegate, let address = URL(engineString: url) else { return false }
        delegate.browserContext(self, openTabWith: address) { webContents in
            completion((webContents as? ChromiumWebContents)?.browser)
        }
        return true
    }
}

/// The tabs of one context. Cookies and site data go through the context's request context.
public final class ChromiumBrowser: EngineBrowser {
    public var appliesUserStyleSheets: Bool { ARCHCEFBrowser.supportsUserStyleSheets }
    let chromiumContext: ChromiumBrowserContext
    private var ownedWebContents: [ChromiumWebContents] = []
    /// CEF does not report cookie changes, so this is never called.
    public var cookiesDidChange: (() -> Void)?

    init(context: ChromiumBrowserContext) {
        self.chromiumContext = context
    }

    private var requestContext: ARCHCEFRequestContext { chromiumContext.requestContext }

    public func createWebContents(_ configuration: EngineWebContentsConfiguration) -> any EngineWebContents {
        let webContents = ChromiumWebContents(context: chromiumContext, requestContext: requestContext, configuration: configuration)
        ownedWebContents.append(webContents)
        return webContents
    }
    public func takeOwnership(of webContents: any EngineWebContents) {
        guard let webContents = webContents as? ChromiumWebContents, !ownedWebContents.contains(where: { $0 === webContents }) else { return }
        ownedWebContents.append(webContents)
    }
    public func closeWebContents(_ webContents: any EngineWebContents) {
        guard let index = ownedWebContents.firstIndex(where: { $0 === (webContents as AnyObject) }) else { return }
        ownedWebContents.remove(at: index).discard()
    }
    public func closeAllWebContents() {
        ownedWebContents.forEach { $0.discard() }
        ownedWebContents.removeAll()
    }
    public func allCookies(completion: @escaping ([EngineCookie]) -> Void) {
        requestContext.visitAllCookies { cookies in completion(cookies.map(Self.engineCookie)) }
    }
    /// Cookies set here, as WebKit's copied by the Persona's cookie sync, can carry a session with an identity provider whose sign-in Chromium never saw, so a sign-out that the profile recorded for it is forgotten (`identityProviderCookieDomains(of:)`).
    public func setCookies(_ cookies: [EngineCookie], completion: @escaping () -> Void) {
        let addressed = cookies.compactMap { cookie in cookie.originURL.map { (Self.bridgeCookie(cookie), $0.absoluteString) } }
        requestContext.setCookies(addressed.map(\.0), forURLs: addressed.map(\.1)) { [requestContext] in
            requestContext.forgetIdentityProviderSignOut(forCookieDomains: Self.identityProviderCookieDomains(of: cookies))
            completion()
        }
    }
    /// The domains of the cookies that can carry a session with an identity provider, once each, lowercased: cookies that are secure, unexpired, and `SameSite=None`, the only ones that a federated sign-in's request for the provider's accounts carries. A domain cookie keeps its leading dot and reaches the domain's subdomains too; a host-only cookie, without the dot, reaches its host alone. A provider that a cookie like that reaches may still have the user signed in, so a sign-out the profile recorded for it is forgotten; one that no such cookie reaches keeps its record.
    static func identityProviderCookieDomains(of cookies: [EngineCookie]) -> [String] {
        let now = Date()
        var seen = Set<String>()
        return cookies.compactMap { cookie in
            guard cookie.isSecure, cookie.sameSite == .noRestriction, cookie.expires.map({ $0 > now }) ?? true else { return nil }
            let domain = cookie.domain.lowercased()
            guard !domain.isEmpty, domain != "." else { return nil }
            return seen.insert(domain).inserted ? domain : nil
        }
    }
    public func removeCookies(where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping () -> Void) {
        requestContext.deleteCookies(passingTest: { shouldRemove(Self.engineCookie($0)) }, completion: completion)
    }
    /// Chromium keeps this data by origin. The bridge clears it in a hidden browser, so no tab keeps the DevTools client it needs.
    public func removeSiteData(for origins: [URL], completion: @escaping () -> Void) {
        requestContext.clearStorage(forOrigins: origins.map(\.absoluteString), completion: completion)
    }
    public func removeHTTPCache(completion: @escaping () -> Void) {
        requestContext.clearHTTPCache(completion: completion)
    }
    public func removeHTTPSignIns(completion: @escaping () -> Void) {
        requestContext.clearHTTPAuthCredentials(completion: completion)
    }
    /// A cookie of CEF's store as the engines pass it.
    static func engineCookie(_ cookie: ARCHCEFCookie) -> EngineCookie {
        let sameSite: EngineCookieSameSite = switch cookie.sameSite {
        case .unspecified: .unspecified
        case .noRestriction: .noRestriction
        case .lax: .lax
        case .strict: .strict
        @unknown default: .unspecified
        }
        return EngineCookie(name: cookie.name, value: cookie.value, domain: cookie.domain, path: cookie.path, expires: cookie.expires, isSecure: cookie.secure,
                            isHTTPOnly: cookie.httpOnly, sameSite: sameSite)
    }
    /// The cookie as CEF's store takes it.
    static func bridgeCookie(_ cookie: EngineCookie) -> ARCHCEFCookie {
        let value = ARCHCEFCookie()
        value.name = cookie.name
        value.value = cookie.value
        // CEF makes a host-only cookie from an empty domain; a domain without a leading dot is host-only in the other stores.
        value.domain = cookie.domain.hasPrefix(".") ? cookie.domain : ""
        value.path = cookie.path
        value.expires = cookie.expires
        value.secure = cookie.isSecure
        value.httpOnly = cookie.isHTTPOnly
        value.sameSite = switch cookie.sameSite {
        // Chromium refuses a `SameSite=None` cookie that is not secure, so such a cookie keeps no policy, which Chromium treats as `lax`.
        case .noRestriction: cookie.isSecure ? .noRestriction : .unspecified
        case .unspecified: .unspecified
        case .lax: .lax
        case .strict: .strict
        }
        return value
    }
}

/// A single CEF browser embedded in a container view hosted by the user interface.
public final class ChromiumWebContents: NSObject, EngineWebContents {
    public let engineKind: EngineKind = .chromium
    public let view: NSView
    public weak var uiDelegate: (any EngineWebContentsUIDelegate)?
    public weak var navigationDelegate: (any EngineWebContentsNavigationDelegate)?
    public weak var pageScriptDelegate: (any EnginePageScriptDelegate)?
    /// The identity provider's popups that the page's federated sign-in request opened, until the request ends.
    private let signInPopups = NSHashTable<ChromiumWebContents>.weakObjects()
    /// Chromium keeps a zoom level per host, which every page of the host in the profile shares, so the placement's zoom is an emulated viewport of this browser alone (`ARCHCEFBrowser.setPageScale(_:width:height:)`), drawn at the scale that, with the host's level, makes `placementZoom`, at the view's size, which it follows. While the app may apply it again, as while the expanded agent page shows, the emulated viewport stays at scale 1 and the view's size after `placementZoom` is cleared, which lays out and draws as the host's level alone does; `endPlacementZoom()` ends it, once no capture runs.
    public var placementZoom: Double? {
        didSet {
            guard placementZoom != oldValue else { return }
            if placementZoom != nil { endsPlacement = false }
            if placementZoom != nil, placementFrameObserver == nil {
                view.postsFrameChangedNotifications = true
                placementFrameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.applyPlacementZoom() }
                }
            }
            applyPlacementZoom()
        }
    }
    private var placementFrameObserver: NSObjectProtocol? {
        didSet { placementObserverToken.observer = placementFrameObserver }
    }
    /// Removes the frame observer when the web contents goes with a placement's zoom still set: the notification center keeps a block's observer until it is removed.
    private let placementObserverToken = NotificationObserverToken()
    /// Set by `endPlacementZoom()` until the emulated viewport has ended, which waits for the captures that run (`runningCaptures`).
    private var endsPlacement = false
    /// The captures on their way, each of which puts back, as it finishes, the emulated viewport it found as it started.
    private var runningCaptures = 0

    /// Ends the emulated viewport, the page then taking its view's size and its host's level alone, once no capture runs, so that none puts it back.
    public func endPlacementZoom() {
        placementZoom = nil
        guard placementFrameObserver != nil else { return }
        endsPlacement = true
        if runningCaptures == 0 { finishEndingPlacement() }
    }

    private func finishEndingPlacement() {
        guard endsPlacement, placementZoom == nil, let observer = placementFrameObserver else { return }
        endsPlacement = false
        NotificationCenter.default.removeObserver(observer)
        placementFrameObserver = nil
        sentPageScale = nil
        // A simulated device keeps its own emulated viewport.
        guard deviceEmulation == nil else { return }
        // Chromium gives the page back a viewport from before the emulated one, so the view is sized again once it is at its own size in the window.
        browser?.clearPageScale { [weak self] in
            guard let self, self.placementFrameObserver == nil, self.isAtOwnSizeInWindow else { return }
            self.resizeHostViews()
        }
    }

    /// The emulated viewport last sent, in whole CSS pixels, so that an animation's frames that round to it send nothing.
    private var sentPageScale: (scale: Double, width: Int, height: Int)?

    /// The simulated device, through the DevTools protocol's `Emulation` domain on the browser's own DevTools client (`ARCHCEFBrowser.callDevToolsMethod(_:params:completion:)`): the viewport at the device's pixel ratio, orientation, and screen size, drawn at `scale`; its user agent and platform; touch from the mouse; and its safe area, which Chromium sets in `env()` whatever the page's viewport, so the page's `viewport-fit` chooses between the device's two (`coverSafeArea`) as each document finishes loading. While it is set, a placement's zoom waits.
    public var deviceEmulation: EngineDeviceEmulation? {
        didSet {
            guard deviceEmulation != oldValue else { return }
            applyDeviceEmulation(from: oldValue)
        }
    }
    /// Whether the main frame's current document asks for `viewport-fit=cover`, as last read.
    private var documentCoversViewport = false

    private func applyDeviceEmulation(from old: EngineDeviceEmulation?) {
        guard let browser else { return }
        guard let device = deviceEmulation else {
            documentCoversViewport = false
            devicePage = EngineDevicePage()
            executeJavaScript(ChromiumDevicePageScript.stop, inWorld: ChromiumDevicePageScript.world) { _ in }
            browser.callDevToolsMethod("Emulation.setSafeAreaInsetsOverride", params: ["insets": [String: Any]()], completion: nil)
            clearSmallViewportHeightOverride()
            lastSentViewportHeight = nil
            browser.callDevToolsMethod("Emulation.setEmitTouchEventsForMouse", params: ["enabled": false], completion: nil)
            browser.callDevToolsMethod("Emulation.setTouchEmulationEnabled", params: ["enabled": false], completion: nil)
            browser.callDevToolsMethod("Emulation.setUserAgentOverride", params: ["userAgent": ""], completion: nil)
            browser.callDevToolsMethod("Emulation.clearDeviceMetricsOverride", params: [:]) { [weak self] _ in
                guard let self, self.deviceEmulation == nil else { return }
                // A placement's zoom that waited applies now; otherwise the view is sized again, as when a placement ends.
                if self.placementFrameObserver != nil {
                    self.sentPageScale = nil
                    self.applyPlacementZoom()
                } else if self.isAtOwnSizeInWindow {
                    self.resizeHostViews()
                }
            }
            return
        }
        // The viewport and the small-viewport override (with the paint insets) are sent together from one snapshot.
        scheduleDeviceMetrics()
        if old?.userAgent != device.userAgent || old?.platform != device.platform {
            var params: [String: Any] = ["userAgent": device.userAgent]
            if let platform = device.platform { params["platform"] = platform }
            browser.callDevToolsMethod("Emulation.setUserAgentOverride", params: params, completion: nil)
        }
        if old?.maxTouchPoints != device.maxTouchPoints {
            let touches = device.maxTouchPoints > 0
            browser.callDevToolsMethod("Emulation.setTouchEmulationEnabled", params: touches ? ["enabled": true, "maxTouchPoints": device.maxTouchPoints] : ["enabled": false], completion: nil)
            browser.callDevToolsMethod("Emulation.setEmitTouchEventsForMouse", params: touches ? ["enabled": true, "configuration": "mobile"] : ["enabled": false], completion: nil)
        }
        applyDeviceSafeArea()
        if old == nil { watchDevicePage() }
    }

    /// Whether a send of the device's metrics waits for the main queue.
    private var sendsDeviceMetrics = false

    /// Sends the device's viewport once AppKit has fitted the page's view, since Chromium sizes the page to the emulated viewport at once, which, sent before the view reaches the size of the host's new layout, leaves the browser view's margins at their old sizes. Changes before then are sent as one, and none is sent once the device is cleared.
    private func scheduleDeviceMetrics() {
        guard !sendsDeviceMetrics else { return }
        sendsDeviceMetrics = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.sendDeviceMetrics() }
        }
    }

    private func sendDeviceMetrics() {
        sendsDeviceMetrics = false
        guard let device = deviceEmulation, let browser else { return }
        // A host taller than the viewport (paint insets) keeps the logical viewport exactly: the emulation must not size the visible area to it. Sent explicitly either way, so a transition never leaves the earlier value.
        let metrics: [String: Any] = [
            "width": device.viewportWidth, "height": device.viewportHeight, "deviceScaleFactor": device.pixelRatio, "mobile": true,
            "scale": device.scale, "screenWidth": device.screenWidth, "screenHeight": device.screenHeight,
            "screenOrientation": ["type": device.screenOrientation.type, "angle": device.screenOrientation.angle],
            "dontSetVisibleSize": device.paintInsetTop > 0 || device.paintInsetBottom > 0,
        ]
        let small = smallViewportParams(for: device)
        let grows = lastSentViewportHeight.map { device.viewportHeight > $0 } ?? true
        lastSentViewportHeight = device.viewportHeight
        // Back to back, so the page is never painted between them: a taller viewport takes its height before the insets shrink, and a shorter one takes its larger insets before the height shrinks.
        if grows {
            browser.callDevToolsMethod("Emulation.setDeviceMetricsOverride", params: metrics, completion: nil)
            browser.callDevToolsMethod("Emulation.setSmallViewportHeightDifferenceOverride", params: small, completion: nil)
        } else {
            browser.callDevToolsMethod("Emulation.setSmallViewportHeightDifferenceOverride", params: small, completion: nil)
            browser.callDevToolsMethod("Emulation.setDeviceMetricsOverride", params: metrics, completion: nil)
        }
    }

    /// The viewport height last sent, to order the two commands. Reset when the device is cleared.
    private var lastSentViewportHeight: Int?

    /// Sends `svh` and `lvh` through the experimental `Emulation.setSmallViewportHeightDifferenceOverride`: `smallViewportHeight`, the `difference` large less small (0 where they are equal, as in a web view), and `outerHeight`, the screen height the page reads. Without positive measured heights, or with the large one below the small one, the override is cleared with all three at 0. A failed send is not retried or cleared, since a reply can belong to an earlier command; Chromium without the method ignores the call.
    private func smallViewportParams(for device: EngineDeviceEmulation) -> [String: Any] {
        guard let small = device.smallViewportHeight, let large = device.largeViewportHeight, small > 0, large >= small else {
            return [
                "difference": 0, "smallViewportHeight": 0, "outerHeight": 0,
                "paintInsetTop": device.paintInsetTop, "paintInsetBottom": device.paintInsetBottom,
            ]
        }
        return [
            "difference": large - small, "smallViewportHeight": small, "outerHeight": device.screenHeight,
            "paintInsetTop": device.paintInsetTop, "paintInsetBottom": device.paintInsetBottom,
        ]
    }

    /// Clears the override: the three heights and both insets at 0.
    private func clearSmallViewportHeightOverride() {
        browser?.callDevToolsMethod("Emulation.setSmallViewportHeightDifferenceOverride", params: [
            "difference": 0, "smallViewportHeight": 0, "outerHeight": 0,
            "paintInsetTop": 0, "paintInsetBottom": 0,
        ], completion: nil)
    }

    public var devicePageDidChange: ((EngineDevicePage) -> Void)?
    /// What the page last reported in `ChromiumDevicePageScript.world`, with the viewport fit read for the safe area.
    private var devicePage = EngineDevicePage()

    /// Starts the page's reports of its edge colors, scroll, and `viewport-fit` in a world of the adapter's own, again in each document. The script carries the document's count, so a report that lands after another document committed is dropped.
    private func watchDevicePage() {
        guard deviceEmulation != nil, !isDeviceDiscarded else { return }
        executeJavaScript(ChromiumDevicePageScript.source(document: deviceDocument), inWorld: ChromiumDevicePageScript.world) { _ in }
    }

    /// Counts the documents the main frame committed, so that a report for an earlier one is dropped.
    private var deviceDocument = 0
    /// Set when the page closes, after which no report is taken.
    private var isDeviceDiscarded = false

    /// Takes a page's report for the current document: a change in its `viewport-fit` sends the device's safe area for it, at once and whenever the meta tag changes after load.
    private func receiveDevicePageReport(_ report: ChromiumDevicePageScript.Report) {
        guard deviceEmulation != nil, !isDeviceDiscarded, report.document == deviceDocument else { return }
        if report.cover != documentCoversViewport {
            documentCoversViewport = report.cover
            applyDeviceSafeArea()
        }
        reportDevicePage(EngineDevicePage(topColor: report.top, bottomColor: report.bottom, topBarColor: report.topBar, bottomBarColor: report.bottomBar, leftBarColor: report.leftBar, rightBarColor: report.rightBar, backgroundColor: report.background, scrollY: report.y, scrolledByUser: report.user,
                                          coversViewport: documentCoversViewport, document: deviceDocument))
    }

    private func reportDevicePage(_ page: EngineDevicePage) {
        guard deviceEmulation != nil, !isDeviceDiscarded, page != devicePage else { return }
        devicePage = page
        devicePageDidChange?(page)
    }

    /// Sends the safe area for the document's `viewport-fit`.
    private func applyDeviceSafeArea() {
        guard let device = deviceEmulation else { return }
        let insets = documentCoversViewport ? device.coverSafeArea : device.safeArea
        browser?.callDevToolsMethod("Emulation.setSafeAreaInsetsOverride", params: ["insets": [
            "top": Int(insets.top.rounded()), "right": Int(insets.right.rounded()), "bottom": Int(insets.bottom.rounded()), "left": Int(insets.left.rounded()),
        ]], completion: nil)
    }

    /// Sends the emulated viewport for the view's size now, once a placement's zoom was ever set.
    private func applyPlacementZoom() {
        guard placementFrameObserver != nil, deviceEmulation == nil, !view.bounds.isEmpty else { return }
        let scale = placementZoom.map { $0 / max(0.01, zoomFactor) } ?? 1
        let width = Int((view.bounds.width / scale).rounded()), height = Int((view.bounds.height / scale).rounded())
        if let sent = sentPageScale, abs(sent.scale - scale) < 0.0001, sent.width == width, sent.height == height { return }
        sentPageScale = (scale, width, height)
        browser?.setPageScale(scale, width: Double(width), height: Double(height))
    }

    /// CEF's view changes size and returns, as when the window resizes, so that Chromium reads the view's rectangle in the window again.
    private func resizeHostViews() {
        let bounds = view.bounds
        for host in view.subviews {
            host.setFrameSize(NSSize(width: bounds.width, height: max(0, bounds.height - 1)))
            host.frame = bounds
        }
    }

    /// Chromium scales the page by 1.2 per zoom level; level 0 is the default size.
    public var zoomFactor: Double {
        get { browser.map { pow(1.2, $0.zoomLevel) } ?? 1 }
        set {
            browser?.zoomLevel = log(newValue) / log(1.2)
            applyPlacementZoom()
        }
    }
    public private(set) var url: URL?
    public private(set) var title = ""
    public private(set) var isLoading = false
    public private(set) var canGoBack = false
    public private(set) var canGoForward = false
    private(set) var browser: ARCHCEFBrowser?
    /// The profile, whose extensions see this web contents as a tab.
    private(set) weak var context: ChromiumBrowserContext?
    /// The profile the page loads in. Popups load in the same one.
    private let requestContext: ARCHCEFRequestContext
    /// The last decoded icon for each host visited in this tab, by lowercase host.
    private var iconsByHost: [String: NSImage] = [:]
    /// Advances with each icon load and each move to another host, so that only the latest load shows its icon.
    private var iconGeneration = 0
    private var loadingFavicon = false
    private var findCompletion: ((EngineFindResult) -> Void)?
    private var lastFind: (text: String, matchCase: Bool, forward: Bool)?
    private var lastActiveMatchOrdinal = 0
    private var didSelectFirstMatch = false
    /// The page whose crash the adapter last reloaded, and when. Leaving the page blank when it crashes again soon after prevents a reload loop.
    private var lastCrashReload: (url: URL, date: Date)?
    /// Credentials sent per protection space since the last page finished loading; a further request for that space means they failed.
    private var authenticationAttempts: [String: Int] = [:]
    /// The context menu while it tracks, so that a closing browser can end it.
    private var contextMenu: NSMenu?
    /// Shows the context menu for Chromium's page view, so that AppKit adds its own items.
    private let contextMenuPresenter = EngineContextMenuPresenter()
    /// The page scripts, which a page this one opens starts with.
    private var pageScripts: [EnginePageScript]
    /// The user style sheets, in order, which a page this one opens starts with.
    private var userStyleSheets: [EngineUserStyleSheet]
    /// The page's video in picture in picture, from the engine's start until AVKit has finished stopping.
    private var pictureInPicture: ChromiumPictureInPicture?
    private var pictureInPictureGeometry = ChromiumPictureInPictureGeometry()
    private let pictureInPictureWindows = NSMapTable<NSString, NSWindow>(keyOptions: .strongMemory, valueOptions: .weakMemory)
    private var pictureInPictureVideoID: String?
    private var pictureInPictureDocumentGeneration = 0
    /// Native coordinates only; no page measurement or media pipeline is prepared for inline playback.
    private var pictureInPictureViewport: ChromiumPictureInPictureGeometry.Viewport?
    private weak var pictureInPictureSourceWindow: NSWindow?
    public lazy var navigationController: any EngineNavigationController = ChromiumNavigationController(webContents: self)

    /// With a `referrer`, the initial address loads with it, as for a link the user opened in a new tab.
    init(context: ChromiumBrowserContext?, requestContext: ARCHCEFRequestContext, configuration: EngineWebContentsConfiguration, referrer: ARCHCEFReferrer? = nil) {
        self.context = context
        self.requestContext = requestContext
        self.view = ChromiumPageContainerView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        self.view.wantsLayer = true
        self.url = configuration.initialURL
        self.pageScripts = configuration.pageScripts
        self.userStyleSheets = configuration.userStyleSheets
        super.init()
        browser = ARCHCEFBrowser(parentView: view, url: configuration.initialURL?.absoluteString ?? "about:blank", referrer: referrer,
                                 requestContext: requestContext, pageScripts: Self.bridgeScripts(pageScripts),
                                 userStyleSheets: Self.bridgeSheets(userStyleSheets), delegate: self)
    }

    /// Adopts a popup that a page of `opener` opened, which CEF created in the opener's browsing context and profile with the opener's page scripts. The popup may download, as a WebKit popup may.
    private init(popup: ARCHCEFBrowser, opener: ChromiumWebContents) {
        self.context = opener.context
        self.requestContext = opener.requestContext
        self.view = popup.parentView
        self.view.wantsLayer = true
        self.url = URL(engineString: popup.currentURL)
        self.pageScripts = opener.pageScripts
        self.userStyleSheets = opener.userStyleSheets
        self.browser = popup
        super.init()
        popup.delegate = self
    }

    /// Why `createPDF(completion:)` failed.
    public enum PDFError: Error {
        case exportFailed
    }

    /// Why a script that the app runs in the page failed.
    public enum ScriptError: Error {
        /// The function threw, or the main frame had no document to run it in or did not answer within ten seconds.
        case failed
    }

    public private(set) var favicon: NSImage?
    /// CEF cannot fill a back-forward list, so a restored tab only loads its last address.
    public var restorableState: Data? { nil }
    private var hasAudibleMedia = false
    /// Chromium's own audible state, which counts every sound the page makes, on engines that report it; otherwise the media script's.
    private var isEngineAudible = false
    public var isAudible: Bool { (browser?.reportsAudibleState == true ? isEngineAudible : hasAudibleMedia) && !isAudioMuted }
    public var canSetAudioMuted: Bool { browser != nil }
    public var isAudioMuted: Bool { browser?.audioMuted ?? false }
    public var audioSpectrum: (any EngineAudioSpectrum)? {
        browser?.canObserveAudioSpectrum == true ? chromiumAudioSpectrum : nil
    }
    private lazy var chromiumAudioSpectrum = ChromiumAudioSpectrum { [weak self] enabled in
        self?.browser?.audioSpectrumEnabled = enabled
    }
    @discardableResult public func setAudioMuted(_ muted: Bool) -> Bool {
        guard let browser else { return false }
        browser.audioMuted = muted
        uiDelegate?.webContentsDidChangeAudibleState(self)
        return true
    }
    /// Follows CEF's reports of the page's video and audio sources, which cover the camera and the microphone.
    public private(set) var isCapturingMedia = false
    /// From the engine's start of picture in picture until AVKit has finished stopping it.
    public var isInPictureInPicture: Bool { pictureInPicture != nil }
    /// Whether the page is in the fullscreen that it entered through the Fullscreen API.
    private var isFullscreen = false
    public var mediaSession: any EngineMediaSession { chromiumMediaSession }
    /// Follows each frame's media as the helper's renderer script reports it.
    private lazy var chromiumMediaSession = ScriptMediaSession { [weak self] frame, action in
        let bridgeAction: ARCHCEFMediaAction = switch action {
        case .play: .play
        case .pause: .pause
        case .previousTrack: .previousTrack
        case .nextTrack: .nextTrack
        }
        self?.browser?.performMediaAction(bridgeAction, inFrame: frame)
    }
    public func find(_ text: String, forward: Bool, matchCase: Bool, completion: @escaping (EngineFindResult) -> Void) {
        guard !text.isEmpty else {
            stopFind()
            completion(EngineFindResult(activeMatchOrdinal: 0, numberOfMatches: 0))
            return
        }
        // CEF restarts the search if the text or case sensitivity changes; otherwise, it advances the active match.
        let findNext = lastFind?.text == text && lastFind?.matchCase == matchCase
        lastFind = (text, matchCase, forward)
        if !findNext {
            lastActiveMatchOrdinal = 0
            didSelectFirstMatch = false
        }
        // A request arriving before the previous final result replaces it because Chromium cancels the previous search.
        findCompletion = completion
        browser?.findText(text, forward: forward, matchCase: matchCase, findNext: findNext)
    }
    public func stopFind() {
        findCompletion = nil
        lastFind = nil
        lastActiveMatchOrdinal = 0
        didSelectFirstMatch = false
        browser?.stopFinding()
    }
    /// The helper's renderer runs the script in the page's world and replies with its result, which CEF's `ExecuteJavaScript` cannot return and the DevTools protocol would return only by attaching a debugger. The page's scripts can change what the script sees there, which changes only the page's own text. Chromium's own pages, such as the error page it shows in place of a page that failed to load, are unreadable.
    public func readableContent(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {
        readableContent(limit: limit, includingEnginePages: false, completion: completion)
    }
    /// Reads Chromium's own pages too, such as `chrome://version`, except the error page it shows in place of a page that failed to load.
    public func readableContentIncludingEnginePages(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {
        readableContent(limit: limit, includingEnginePages: true, completion: completion)
    }
    private func readableContent(limit: Int, includingEnginePages: Bool, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {
        guard let browser else { return completion(.failure(EngineReadableContentError.unreadable)) }
        browser.evaluateScript("(\(EngineReadableContent.script))(\(limit))") { result in
            completion(Result {
                let content = try EngineReadableContent(scriptResult: result)
                guard Self.readsContent(at: content.url, includingEnginePages: includingEnginePages) else { throw EngineReadableContentError.unreadable }
                return content
            })
        }
    }
    /// Whether a read keeps the text of the page at `url`: every page but Chromium's own, which only a read including them keeps, and never its error page.
    static func readsContent(at url: URL, includingEnginePages: Bool) -> Bool {
        let scheme = url.scheme?.lowercased() ?? ""
        guard internalSchemes.contains(scheme) else { return true }
        return includingEnginePages && scheme != "chrome-error"
    }
    public func setPageScripts(_ scripts: [EnginePageScript]) {
        pageScripts = scripts
        browser?.setPageScripts(Self.bridgeScripts(scripts))
    }
    /// Arch's engine inserts user style sheets into each document from its renderer, when the bridge was built with that engine change (`ARCHCEFBrowser.supportsUserStyleSheets`).
    public var appliesUserStyleSheets: Bool { ARCHCEFBrowser.supportsUserStyleSheets && !userStyleSheets.isEmpty }
    /// Without Arch's engine change the sheets stay here, for the pages this one opens, and no message goes to the renderers.
    public func setUserStyleSheets(_ sheets: [EngineUserStyleSheet]) {
        guard sheets != userStyleSheets else { return }
        userStyleSheets = sheets
        guard ARCHCEFBrowser.supportsUserStyleSheets else { return }
        browser?.setUserStyleSheets(Self.bridgeSheets(sheets))
    }

    /// Arch's engine draws the system look when the bridge was built with that change; the bridge keeps the value otherwise, and gives it to the pages this one opens.
    public func setUsesSystemFormControls(_ usesSystemFormControls: Bool) {
        browser?.usesSystemFormControls = usesSystemFormControls
    }

    /// The sheets' sources, in order, as the bridge takes them.
    static func bridgeSheets(_ sheets: [EngineUserStyleSheet]) -> [String] {
        sheets.map(\.source)
    }

    /// The browser process applies the rules before each request leaves, so they reach every document from its start, also the first one in a new renderer process, every kind of request, and the requests of the page's service workers.
    public var appliesRequestRules: Bool { true }
    public func setRequestRules(_ rules: [EngineRequestRule]) {
        browser?.setRequestRules(rules.compactMap(Self.bridgeRule))
    }
    public func requestRecords(clearing: Bool) -> [EngineRequestRecord] {
        (browser?.requestRecords(clearing: clearing) ?? []).map {
            EngineRequestRecord(url: $0.url, method: $0.method, resourceType: $0.resourceType, rules: $0.rules, date: $0.date, blocked: $0.blocked, mocked: $0.mocked,
                                fromWorker: $0.fromWorker, redirectedTo: $0.redirectedTo, status: $0.status == 0 ? nil : $0.status, requestHeaders: $0.requestHeaders,
                                responseHeaders: $0.responseHeaders, requestBody: $0.requestBody, responseBody: $0.responseBody, error: $0.error)
        }
    }
    /// The bridge's form of a rule, or nil when its filter is not a regular expression.
    static func bridgeRule(_ rule: EngineRequestRule) -> ARCHCEFRequestRule? {
        guard let pattern = try? NSRegularExpression(pattern: rule.urlFilter, options: [.caseInsensitive]) else { return nil }
        let action: ARCHCEFRequestAction = switch rule.action {
        case .observe: .observe
        case .block: .block
        case .redirect: .redirect
        case .mock: .mock
        case .modify: .modify
        }
        let bridged = ARCHCEFRequestRule(identifier: rule.id, pattern: pattern, site: rule.site, methods: rule.methods, action: action)
        switch rule.action {
        case .observe(let bodies): bridged.recordsBodies = bodies
        case .block: break
        case .redirect(let target): bridged.redirectURL = target
        case .mock(let status, let headers, let body):
            bridged.mockStatus = status
            bridged.headers = headers
            bridged.body = body
        case .modify(let set, let remove, let body):
            bridged.headers = set
            bridged.removedHeaders = remove
            bridged.body = body
        }
        return bridged
    }
    /// The helper's renderer calls the function in the page's world, where every world's scripts run, and replies with its result, which CEF's `ExecuteJavaScript` cannot return.
    public func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        guard let browser else { return completion(.failure(ScriptError.failed)) }
        browser.callPageScriptFunction(script, inWorld: world) { succeeded, result in
            completion(succeeded ? .success(result) : .failure(ScriptError.failed))
        }
    }
    public func subframes(completion: @escaping ([EngineFrame]) -> Void) {
        completion((browser?.subframes ?? []).map { EngineFrame(id: $0.identifier, url: URL(engineString: $0.url)) })
    }
    /// The frame's own renderer calls the function, in the frame's process whatever its site. The DevTools activation that `executeJavaScriptWithUserGesture(_:inWorld:completion:)` gives reaches the main frame and the frames of its origin, so a frame of another site runs the function without the user's gesture.
    public func executeJavaScript(_ script: String, inWorld world: String, inFrame frame: String, withUserGesture: Bool, completion: @escaping (Result<String?, Error>) -> Void) {
        guard let browser else { return completion(.failure(EngineFrameError())) }
        let call = { [weak self] in
            guard let browser = self?.browser else { return completion(.failure(EngineFrameError())) }
            browser.callPageScriptFunction(script, inWorld: world, frame: frame) { succeeded, result in
                completion(succeeded ? .success(result) : .failure(EngineFrameError()))
            }
        }
        guard withUserGesture else { return call() }
        browser.evaluateInIsolatedWorld(withUserGesture: "true") { _ in call() }
    }
    /// The helper's renderer calls the function as for `executeJavaScript(_:inWorld:completion:)`, not from the user's input, so it should give the page no user activation, which check 76 of `docs/agents.md` is to confirm.
    public func executeJavaScriptWithoutUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        executeJavaScript(script, inWorld: world, completion: completion)
    }
    /// The helper's renderer delivers the value from a process message, not from the user's input, so it should give the page no user activation, as for `executeJavaScriptWithoutUserGesture(_:inWorld:completion:)`.
    public func postPageScriptMessage(_ json: String, toWorld world: String) {
        browser?.postPageScriptMessage(json, toWorld: world)
    }
    private static func bridgeScripts(_ scripts: [EnginePageScript]) -> [ARCHCEFPageScript] {
        let geometry = EnginePageScript(world: ChromiumPictureInPictureScript.world, source: ChromiumPictureInPictureScript.source,
                                       injectionTime: .documentStart, mainFrameOnly: false)
        return ([geometry] + scripts).map { ARCHCEFPageScript(world: $0.world, source: $0.source, runsAtDocumentEnd: $0.injectionTime == .documentEnd, mainFrameOnly: $0.mainFrameOnly) }
    }
    /// Chromium sizes a page from its view's rectangle in the window, which an ancestor's scale shrinks, as when the view changes size or a page commits in a view of its own meanwhile, and does not size it again when the scale ends: the page keeps a smaller viewport, with a band on the right and the bottom, while every view keeps its frame. Once the view is at its own size in the window, a page whose viewport, read in a world of the adapter's own, does not match its view, or that cannot be read, is sized again: CEF's view changes size and returns, as when the window resizes. A page whose viewport reads at its size sees no change; one that cannot be read, such as a crashed renderer, an internal page, or a page with no document yet, is sized once more, with one `resize` event.
    public func viewDidEndScale() {
        guard isAtOwnSizeInWindow else { return }
        // An emulated viewport (`placementZoom`) keeps the page's layout at the view's own size, but the surface Chromium draws into still follows the scaled rectangle, so the view is sized again whatever the page reads.
        if placementFrameObserver != nil { return resizeHostViews() }
        executeJavaScript(Self.viewportScript, inWorld: Self.viewportWorld) { [weak self] result in
            guard let self, self.isAtOwnSizeInWindow else { return }
            if case .success(let text?) = result, let size = Self.viewportSize(text),
               Self.viewport(size, fits: view.bounds.size, zoom: zoomFactor) { return }
            resizeHostViews()
        }
    }

    private var isAtOwnSizeInWindow: Bool {
        let bounds = view.bounds
        guard view.window != nil, !bounds.isEmpty else { return false }
        let shown = view.convert(bounds, to: nil).size
        return abs(shown.width - bounds.width) < 0.5 && abs(shown.height - bounds.height) < 0.5
    }

    static let viewportWorld = "ARCHViewport"
    static let viewportScript = "() => `${innerWidth} ${innerHeight}`"

    /// The page's layout viewport in CSS pixels from `viewportScript`'s answer.
    static func viewportSize(_ text: String) -> CGSize? {
        let parts = text.split(separator: " ").compactMap { Double($0) }
        return parts.count == 2 ? CGSize(width: parts[0], height: parts[1]) : nil
    }

    /// Whether a viewport of `size` CSS pixels at `zoom` fills a view of `viewSize` points: compared in CSS pixels, it may differ from the view's size by the rounding of a CSS pixel only, less than one.
    static func viewport(_ size: CGSize, fits viewSize: CGSize, zoom: Double) -> Bool {
        let zoom = zoom > 0 ? zoom : 1
        return abs(size.width - viewSize.width / zoom) < 1 && abs(size.height - viewSize.height / zoom) < 1
    }

    public func captureViewport(completion: @escaping (NSImage?) -> Void) {
        captureScreenshot(beyondViewport: false, completion: completion)
    }
    /// The DevTools protocol's evaluation with `userGesture`, in an isolated world, gives the main frame the user's activation, which Blink extends to the frames of the same origin and keeps for five seconds; the function then runs as `executeJavaScript(_:inWorld:completion:)` runs it, so that the page's handlers for the events it dispatches have that activation.
    public func executeJavaScriptWithUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        guard let browser else { return completion(.failure(ScriptError.failed)) }
        browser.evaluateInIsolatedWorld(withUserGesture: "true") { [weak self] _ in
            guard let self else { return completion(.failure(ScriptError.failed)) }
            self.executeJavaScript(script, inWorld: world, completion: completion)
        }
    }
    public func captureFullPage(completion: @escaping (NSImage?) -> Void) {
        captureScreenshot(beyondViewport: true, completion: completion)
    }
    /// The DevTools protocol captures in device pixels. The image's size is in points, as AppKit images and WebKit's snapshots are.
    private func captureScreenshot(beyondViewport: Bool, completion: @escaping (NSImage?) -> Void) {
        guard let browser else { return completion(nil) }
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        runningCaptures += 1
        browser.captureScreenshot(beyondViewport: beyondViewport) { [weak self] data in
            // A capture puts back the emulated viewport it found as it started, which a placement's zoom may have changed or ended meanwhile, so the current one goes again, or ends once the last capture has finished.
            if let self {
                self.runningCaptures = max(0, self.runningCaptures - 1)
                if self.endsPlacement, self.runningCaptures == 0 {
                    self.finishEndingPlacement()
                } else if self.placementFrameObserver != nil {
                    self.sentPageScale = nil
                    self.applyPlacementZoom()
                }
            }
            guard let data, let image = NSImage(data: data), let pixels = image.representations.first else { return completion(nil) }
            image.size = NSSize(width: CGFloat(pixels.pixelsWide) / scale, height: CGFloat(pixels.pixelsHigh) / scale)
            completion(image)
        }
    }
    public func createPDF(completion: @escaping (Result<Data, Error>) -> Void) {
        guard let browser else { return completion(.failure(PDFError.exportFailed)) }
        browser.printToPDF { completion($0.map { .success($0) } ?? .failure(PDFError.exportFailed)) }
    }
    public func exitFullscreen() {
        if isFullscreen { browser?.exitFullscreen(willResize: true) }
    }
    public func download(_ url: URL) {
        browser?.startDownload(withURL: url.absoluteString)
    }
    public func togglePictureInPicture(completion: @escaping (Bool) -> Void) {
        guard let browser else { return completion(false) }
        let generation = pictureInPictureDocumentGeneration
        rememberPictureInPictureViewport()
        refreshPictureInPictureGeometry { [weak self] in
            guard let self, generation == self.pictureInPictureDocumentGeneration else { return completion(false) }
            browser.evaluateInIsolatedWorld(withUserGesture: EnginePictureInPictureScript.toggle) { [weak self] result in
                if !result, generation == self?.pictureInPictureDocumentGeneration, self?.pictureInPicture == nil {
                    self?.pictureInPictureVideoID = nil
                    self?.stopPictureInPictureGeometry()
                }
                completion(result)
            }
        }
    }
    public func setAutomaticPictureInPicture(_ enabled: Bool, sourceWindow: NSWindow?, completion: @escaping (Bool) -> Void) {
        guard let browser else { return completion(false) }
        let generation = pictureInPictureDocumentGeneration
        // The actual departure captures only native coordinates before the tab detaches. Its
        // asynchronous page measurement uses that transform, without measuring at playback start.
        rememberPictureInPictureViewport()
        if let sourceWindow, pictureInPictureSourceWindow !== sourceWindow {
            pictureInPictureViewport = nil
            pictureInPictureSourceWindow = nil
        }
        refreshPictureInPictureGeometry { [weak self] in
            guard let self, generation == self.pictureInPictureDocumentGeneration else { return completion(false) }
            browser.evaluateInIsolatedWorld(withUserGesture: EnginePictureInPictureScript.automatic(starting: enabled)) { [weak self] result in
                if !result || !enabled, generation == self?.pictureInPictureDocumentGeneration, self?.pictureInPicture == nil {
                    self?.pictureInPictureVideoID = nil
                    self?.stopPictureInPictureGeometry()
                }
                completion(result)
            }
        }
    }

    /// A bounded refresh cannot hold a native transition behind a hidden or stopped renderer.
    private func refreshPictureInPictureGeometry(completion: @escaping () -> Void) {
        let generation = pictureInPictureDocumentGeneration
        var finished = false
        let finish = {
            guard !finished else { return }
            finished = true
            completion()
        }
        executeJavaScriptWithoutUserGesture(ChromiumPictureInPictureScript.refresh, inWorld: ChromiumPictureInPictureScript.world) { [weak self] result in
            guard let self, generation == self.pictureInPictureDocumentGeneration else { return finish() }
            if case .success(let json?) = result,
               let report = try? JSONDecoder().decode(ChromiumPictureInPictureGeometry.Snapshot.self, from: Data(json.utf8)) {
                self.acceptPictureInPictureGeometry(report)
            }
            finish()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: finish)
    }

    private func rememberPictureInPictureViewport() {
        let webView = browser?.browserView ?? view
        guard let window = webView.window, !webView.isHiddenOrHasHiddenAncestor else { return }
        pictureInPictureViewport = MainActor.assumeIsolated {
            ChromiumPictureInPictureGeometry.Viewport(webView: webView, pageZoom: zoomFactor)
        }
        pictureInPictureSourceWindow = window
    }

    private func stopPictureInPictureGeometry() {
        postPageScriptMessage(ChromiumPictureInPictureScript.stop, toWorld: ChromiumPictureInPictureScript.world)
    }

    private func acceptPictureInPictureGeometry(_ report: ChromiumPictureInPictureGeometry.Snapshot) {
        let webView = browser?.browserView ?? view
        let visible = webView.window != nil && !webView.isHiddenOrHasHiddenAncestor
        if pictureInPictureGeometry.snapshot?.documentID != report.documentID { pictureInPictureWindows.removeAllObjects() }
        pictureInPictureGeometry.update(report, visible: visible || pictureInPictureSourceWindow != nil) { [zoomFactor] video in
            MainActor.assumeIsolated {
                let window = visible ? webView.window : pictureInPictureSourceWindow
                let rect = visible ? ChromiumPictureInPictureGeometry.windowRect(for: video, in: webView, pageZoom: zoomFactor)
                    : pictureInPictureViewport?.windowRect(for: video)
                guard let rect, let window else { return nil }
                pictureInPictureWindows.setObject(window, forKey: video.id as NSString)
                return rect
            }
        }
        if let activeID = report.activeID { pictureInPictureVideoID = activeID }
        updatePictureInPictureSource()
    }

    private func updatePictureInPictureSource() {
        guard let videoID = pictureInPictureVideoID,
              let window = pictureInPictureWindows.object(forKey: videoID as NSString),
              let rect = pictureInPictureGeometry.rect(for: pictureInPictureVideoID) else { return }
        MainActor.assumeIsolated { pictureInPicture?.updateSource(windowRect: rect, in: window) }
    }
    /// The tools close with the page. CEF reports their close only once the browser has closed, when this object may be gone, so the app learns of it now. The engine ends the page's picture in picture as the browser closes, also unreported then, so the system's window closes now.
    func discard() {
        isDeviceDiscarded = true
        devicePageDidChange = nil
        (devTools as? ChromiumDevTools)?.discard()
        (devTools as? ChromiumDevTools)?.setView(nil)
        MainActor.assumeIsolated { pictureInPicture?.engineDidStop() }
        browser?.close()
    }
    public var closingStopsDownloads: Bool { browser?.hasDownloadsInProgress == true }
    public func tryToClose(completion: @escaping (Bool) -> Void) {
        guard let browser else { return completion(true) }
        browser.tryClose(completion: completion)
    }
    public private(set) lazy var devTools: (any EngineDevTools)? = ChromiumDevTools(webContents: self)
    public private(set) lazy var input: (any EngineInput)? = ChromiumInput(webContents: self)

    fileprivate var hasDevTools: Bool { browser?.hasDevTools == true }
    fileprivate func showDevTools() { browser?.showDevTools() }
    fileprivate func setDevToolsFrontendScript(_ script: String?) { browser?.devToolsFrontendScript = script }
    fileprivate func closeDevTools() { browser?.closeDevTools() }
    /// Runs `script` in the tools' front-end through the DevTools protocol; false when the tools are closed, their front-end has not run its script yet, or the script throws.
    fileprivate func evaluateInDevToolsFrontend(_ script: String, completion: @escaping (Bool) -> Void) {
        guard let browser else { return completion(false) }
        browser.evaluateInDevToolsFrontend(script, completion: completion)
    }
    /// Runs `script` in the tools' front-end, waits for a promise it returns, and passes the string it makes; nil when the tools are closed, their front-end is not found, or the script throws or makes no string.
    func evaluateInDevToolsFrontend(_ script: String, returningString completion: @escaping (String?) -> Void) {
        guard let browser else { return completion(nil) }
        browser.evaluateInDevToolsFrontend(script, returningString: completion)
    }
    /// The tools' front-end through the DevTools protocol, sized in points as a page capture is.
    fileprivate func captureDevTools(completion: @escaping (NSImage?) -> Void) {
        guard let browser else { return completion(nil) }
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        browser.captureDevTools { data in
            guard let data, let image = NSImage(data: data), let pixels = image.representations.first else { return completion(nil) }
            image.size = NSSize(width: CGFloat(pixels.pixelsWide) / scale, height: CGFloat(pixels.pixelsHigh) / scale)
            completion(image)
        }
    }

    /// The address the app last asked to load, until the navigation delegate hears of it (`EngineNavigationAction.isAppLoad`) or a document commits.
    private var appLoadURL: URL?
    /// Set when the app moves in the history or reloads, until the navigation delegate hears of the navigation (`EngineNavigationAction.isHistoryNavigation`) or a document commits.
    private var isHistoryNavigationPending = false

    fileprivate func load(_ request: URLRequest) {
        guard let target = request.url else { return }
        appLoadURL = target.absoluteURL
        isHistoryNavigationPending = false
        browser?.loadURL(target.absoluteString)
    }
    fileprivate func reload() {
        isHistoryNavigationPending = true
        browser?.reload()
    }
    fileprivate func reloadWithoutCache() {
        isHistoryNavigationPending = true
        browser?.reloadIgnoringCache()
    }
    fileprivate func stop() { browser?.stopLoading() }
    fileprivate func goBack() {
        isHistoryNavigationPending = true
        browser?.goBack()
    }
    fileprivate func goForward() {
        isHistoryNavigationPending = true
        browser?.goForward()
    }
    /// The back-forward list, oldest first, and the current page's index, or -1 if empty.
    fileprivate var navigationEntries: (entries: [ARCHCEFNavigationEntry], current: Int) {
        guard let browser else { return ([], -1) }
        return (browser.navigationEntries, browser.currentNavigationEntryIndex)
    }
    fileprivate func goToNavigationEntry(at index: Int, url: String) {
        isHistoryNavigationPending = true
        browser?.goToNavigationEntry(at: index, url: url)
    }
}

extension ChromiumWebContents: ARCHCEFBrowserDelegate {
    public func cefBrowserDidCreateView() {}
    public func cefBrowserDidChangeTitle(_ title: String) {
        self.title = title
        uiDelegate?.webContentsDidChangeTitle(self)
    }
    /// CEF reports the main frame's address when a document commits and on same-document navigations, such as `history.pushState`, but reports icon URLs only once a document finishes loading or changes its icon links, and never for a page back from the back-forward cache. So the icon stays while the tab stays on one host, as WebKit's stays until the next document finishes loading, and the next report replaces it; a page on another host starts with the icon that host's pages last showed in this tab, or with none.
    public func cefBrowserDidChangeURL(_ url: String) {
        let previousURL = self.url
        self.url = URL(engineString: url)
        uiDelegate?.webContentsDidChangeURL(self)
        guard !FaviconLoader.keepsIcon(from: previousURL, to: self.url) else { return }
        iconGeneration += 1
        loadingFavicon = false
        let remembered = (self.url?.host?.lowercased()).flatMap { iconsByHost[$0] }
        if favicon !== remembered {
            favicon = remembered
            uiDelegate?.webContentsDidChangeFavicon(self)
        }
    }
    public func cefBrowserDidChangeLoadingState(_ isLoading: Bool, canGoBack: Bool, canGoForward: Bool) {
        if !isLoading { authenticationAttempts.removeAll() }
        self.isLoading = isLoading
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        uiDelegate?.webContentsDidChangeLoadingState(self)
    }
    public func cefBrowserDidCommitDocument(_ url: String) {
        // A history navigation served without asking leaves no mark for the next one.
        appLoadURL = nil
        isHistoryNavigationPending = false
        pictureInPictureDocumentGeneration += 1
        pictureInPictureGeometry = ChromiumPictureInPictureGeometry()
        pictureInPictureViewport = nil
        pictureInPictureSourceWindow = nil
        pictureInPictureWindows.removeAllObjects()
        pictureInPictureVideoID = nil
        if deviceEmulation != nil, documentCoversViewport {
            documentCoversViewport = false
            applyDeviceSafeArea()
        }
        deviceDocument += 1
        if deviceEmulation != nil {
            // The new document keeps the last one's colors until it reports its own, which it does once it is read, before its images load. The last one's bars are gone with it.
            reportDevicePage(EngineDevicePage(topColor: devicePage.topColor, bottomColor: devicePage.bottomColor, backgroundColor: devicePage.backgroundColor, document: deviceDocument))
            watchDevicePage()
        }
        uiDelegate?.webContents(self, didCommitDocumentAt: URL(engineString: url))
    }
    public func cefBrowserDidFinishLoadingDocument() {
        watchDevicePage()
        (devTools as? ChromiumDevTools)?.openDevicePreviewBridge()
        uiDelegate?.webContentsDidFinishLoadingDocument(self)
        if favicon == nil && !loadingFavicon { loadFavicon([]) }
    }
    public func cefBrowserDidChangeFaviconURLs(_ urls: [String]) {
        loadFavicon(urls.compactMap {
            guard let address = URL(engineString: $0) else { return nil }
            return URL(string: address.relativeString, relativeTo: url)?.absoluteURL
        })
    }
    /// Tries every reported icon before page discovery, and ignores a result after a newer report or a move to another host.
    private func loadFavicon(_ iconURLs: [URL]) {
        guard let pageURL = url else { return }
        iconGeneration += 1
        let generation = iconGeneration
        loadingFavicon = true
        let host = pageURL.host?.lowercased()
        FaviconLoader.loadPageIcon(for: pageURL, iconURLs: iconURLs) { [weak self] image in
            guard let self, generation == self.iconGeneration else { return }
            self.loadingFavicon = false
            guard let image else { return }
            if let host { self.iconsByHost[host] = image }
            self.favicon = image
            self.uiDelegate?.webContentsDidChangeFavicon(self)
        }
    }
    /// Chromium reports the active match and the match count in separate updates, so the last reported ordinal accompanies each final count. A new search can finish with matches but no active match; one follow-up request in the same direction then selects the first match. Every final update reaches the completion until the next search replaces it.
    public func cefBrowserDidFindMatches(_ count: Int, activeMatchOrdinal: Int, finalUpdate: Bool) {
        if activeMatchOrdinal > 0 { lastActiveMatchOrdinal = activeMatchOrdinal }
        guard finalUpdate, let completion = findCompletion else { return }
        if count > 0, lastActiveMatchOrdinal == 0, let lastFind, !didSelectFirstMatch {
            didSelectFirstMatch = true
            browser?.findText(lastFind.text, forward: lastFind.forward, matchCase: lastFind.matchCase, findNext: true)
            return
        }
        completion(EngineFindResult(activeMatchOrdinal: count == 0 ? 0 : lastActiveMatchOrdinal, numberOfMatches: count))
    }
    /// Chromium's own pages, which it loads besides the web schemes.
    private static let internalSchemes: Set<String> = ["chrome", "chrome-error", "chrome-extension", "chrome-untrusted", "devtools", "view-source"]

    public func cefBrowserShouldOpenExternallyURL(_ url: String, userGesture: Bool) -> Bool {
        guard let url = URL(engineString: url), let scheme = url.scheme?.lowercased(),
              !EngineURLSchemes.web.contains(scheme), !Self.internalSchemes.contains(scheme) else { return false }
        // CEF asks while it decides on the navigation, so the question waits until that decision returns.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.uiDelegate?.webContents(self, openExternally: url, isUserInitiated: userGesture)
        }
        return true
    }
    /// Every main frame navigation reaches the navigation delegate, and each server redirect again before its request, marked as one, as on the WebKit engine, so that a hop the delegate refuses sends nothing. A frame inside the page loads without asking.
    public func cefBrowserShouldBrowse(toURL url: String, isRedirect: Bool, userGesture: Bool, isLinkActivation: Bool, isPlainGET: Bool, referrer: ARCHCEFReferrer) -> Bool {
        guard let navigationDelegate, let target = URL(engineString: url) else { return true }
        // The first request of a navigation says who started it; its redirects keep neither mark.
        let isAppLoad = !isRedirect && appLoadURL?.appLoadAddress == target.appLoadAddress
        let isHistoryNavigation = !isRedirect && isHistoryNavigationPending
        if !isRedirect {
            appLoadURL = nil
            isHistoryNavigationPending = false
        }
        var action = EngineNavigationAction(url: target, disposition: .currentTab, isUserInitiated: userGesture,
                                            isLinkActivation: isLinkActivation, isRedirect: isRedirect, isAppLoad: isAppLoad, isHistoryNavigation: isHistoryNavigation)
        action.isPlainGET = isPlainGET
        let decision = navigationDelegate.webContents(self, decidePolicyFor: action)
        if decision == .openLinkInNewTab, action.isUserInitiated, action.isLinkActivation, !isRedirect {
            openLink(target, disposition: .newForegroundTab, referrer: referrer, isUserInitiatedLink: true)
        }
        return decision == .allow
    }

    /// Modified links use CEF's user gesture and click-time disposition for the shared link policy. A new tab keeps Chromium's referrer and this page's profile and scripts. Report it after CEF's policy callback returns; without a UI delegate, open nothing.
    public func cefBrowserShouldOpenURL(_ url: String, disposition: ARCHCEFPopupDisposition, userGesture: Bool, referrer: ARCHCEFReferrer) -> Bool {
        guard let navigationDelegate, let target = URL(engineString: url) else { return true }
        let action = Self.openingAction(to: target, disposition: disposition, userGesture: userGesture, isPopup: false)
        let decision = navigationDelegate.webContents(self, decidePolicyFor: action)
        guard decision == .openLinkInNewTab, action.opensLinkInNewTab else { return decision == .allow }
        openLink(target, disposition: action.disposition, referrer: referrer, isUserInitiatedLink: action.isUserInitiated && action.isLinkActivation)
        return false
    }

    private func openLink(_ target: URL, disposition: EngineNavigationDisposition, referrer: ARCHCEFReferrer, isUserInitiatedLink: Bool) {
        guard uiDelegate != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let uiDelegate = self.uiDelegate else { return }
            let opened = ChromiumWebContents(context: context, requestContext: requestContext,
                                             configuration: EngineWebContentsConfiguration(initialURL: target, pageScripts: pageScripts, userStyleSheets: userStyleSheets), referrer: referrer)
            uiDelegate.webContents(self, didCreateNewWebContents: opened, targetURL: target, disposition: disposition, isUserInitiatedLink: isUserInitiatedLink, isUserInitiated: true)
        }
    }

    /// Chromium encodes Command/middle as a background tab, with Shift as a foreground tab, and Shift alone as a window. Native popup creation can have any of those dispositions and a gesture, so it never counts as a link request. CEF's gesture is user activation, not a DOM event-trust marker.
    static func openingAction(to url: URL, disposition: ARCHCEFPopupDisposition, userGesture: Bool, isPopup: Bool) -> EngineNavigationAction {
        let requested: EngineNavigationDisposition = switch disposition {
        case .backgroundTab: .newBackgroundTab
        case .foregroundTab: .newForegroundTab
        case .window: .newWindow
        default: .newPopup
        }
        let isLink = !isPopup && requested != .newPopup
        return EngineNavigationAction(url: url, disposition: requested, isUserInitiated: userGesture, isLinkActivation: isLink,
                                      opensLinkInNewTab: isLink && (requested == .newForegroundTab || requested == .newBackgroundTab))
    }

    /// Native popup pages keep their opener. Only a trusted anchor default action reported by the renderer is eligible for Peek.
    public func cefBrowserCanAdoptPopup(atURL url: String, disposition: ARCHCEFPopupDisposition, userGesture: Bool, isLinkActivation: Bool) -> Bool {
        guard uiDelegate != nil else { return false }
        guard let navigationDelegate, let target = URL(engineString: url) else { return true }
        var action = Self.openingAction(to: target, disposition: disposition, userGesture: userGesture, isPopup: true)
        action.isLinkActivation = isLinkActivation
        return navigationDelegate.webContents(self, decidePolicyFor: action) == .allow
    }
    /// A popup keeps its native opener and referrer, with the link evidence and CEF's user gesture recorded when it was requested.
    public func cefBrowserDidOpenPopup(_ popup: ARCHCEFBrowser, targetURL: String, disposition: ARCHCEFPopupDisposition, isUserInitiatedLink: Bool, userGesture: Bool) {
        guard let uiDelegate else { return }
        let engineDisposition: EngineNavigationDisposition = switch disposition {
        case .backgroundTab: .newBackgroundTab
        case .popup: .newPopup
        case .window: .newWindow
        default: .newForegroundTab
        }
        uiDelegate.webContents(self, didCreateNewWebContents: ChromiumWebContents(popup: popup, opener: self), targetURL: URL(engineString: targetURL),
                               disposition: engineDisposition, isUserInitiatedLink: isUserInitiatedLink, isUserInitiated: userGesture)
    }
    public func cefBrowserDidClose() {
        contextMenu?.cancelTracking()
        chromiumAudioSpectrum.close()
        uiDelegate?.webContentsDidClose(self)
    }

    /// Chromium asks the system spell checker for suggestions only in the profile's spelling language. That language offers none for words in other languages, such as an English word when the system language is Korean. Try the system's preferred languages in order instead.
    private static func systemSpellingSuggestions(for word: String) -> [String] {
        let range = NSRange(location: 0, length: (word as NSString).length)
        for identifier in Locale.preferredLanguages {
            let language = Locale(identifier: identifier).language.languageCode?.identifier ?? identifier
            if let guesses = NSSpellChecker.shared.guesses(forWordRange: range, in: word, language: language, inSpellDocumentWithTag: 0), !guesses.isEmpty {
                return guesses
            }
        }
        return []
    }

    /// Puts the spelling and editing items CEF can run and macOS's text items into the menu, lets the UI delegate add the rest, and shows the menu at the click as a context menu, so that AppKit adds its own items where it adds them on WebKit.
    public func cefBrowserRunContextMenu(_ params: ARCHCEFContextMenuParams, completion: @escaping () -> Void) {
        guard let browser else { return completion() }
        browser.prepareContextMenuMedia(params, hitTestFunction: EngineContextMenuMedia.hitTestFunction) { [weak self, weak browser] in
            guard let self else { return completion() }
            // Outside a field and a link, CEF hands the selection only for a click on it; the page's selection elsewhere goes to Services, as WebKit's view offers it.
            guard params.selectionText.isEmpty, !params.isEditable, params.linkURL == nil, let browser else {
                return self.showContextMenu(params, servicesText: nil, completion: completion)
            }
            browser.readContextMenuSelection(params) { [weak self] text in
                guard let self else { return completion() }
                self.showContextMenu(params, servicesText: text, completion: completion)
            }
        }
    }

    private func showContextMenu(_ params: ARCHCEFContextMenuParams, servicesText: String?, completion: @escaping () -> Void) {
        guard let uiDelegate, view.window != nil else { return completion() }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let suggestions = params.misspelledWord.isEmpty || !params.spellingSuggestions.isEmpty ? params.spellingSuggestions
            : Self.systemSpellingSuggestions(for: params.misspelledWord)
        let pageView = EngineContextMenuPresenter.textInputView(at: params.location, in: view)
        var element = EngineContextMenuElement(linkURL: params.linkURL.flatMap(URL.init(engineString:)), imageURL: params.imageURL.flatMap(URL.init(engineString:)),
                                               mediaURL: params.mediaURL.flatMap(URL.init(engineString:)),
                                               selectedText: params.selectionText.isEmpty ? nil : params.selectionText, isEditable: params.isEditable,
                                               isInMainFrame: params.isInMainFrame, media: EngineContextMenuMedia(report: params.mediaState))
        element.isPasswordField = Self.isPasswordField(element, pageView: pageView)
        let items = Self.contextMenuItems(misspelledWord: params.misspelledWord, suggestions: suggestions, element: element, editCommands: params.editCommands, target: self,
                                          pageView: pageView, anchor: view, at: params.location)
        items.first { $0.identifier == EngineContextMenuItem.copyImage }?.representedObject = params
        items.forEach(menu.addItem)
        // Copy Subject reads the image as Copy Image does, once the menu is built, and turns on when VisionKit finds a subject; Copy Text in Image shows when the same analysis finds text.
        if let image = element.imageURL, ChromiumImageCopy.canCopy(image) {
            let subject = EngineSubjectMenuItem { [weak browser] completion in
                if let contents = ChromiumImageCopy.dataURLContents(image) { return completion(NSImage(data: contents.data)) }
                guard let browser else { return completion(nil) }
                browser.loadContextMenuImage(params) { data, _ in
                    let image = data.flatMap(NSImage.init(data:))
                    DispatchQueue.main.async { completion(image) }
                }
            }
            menu.addItem(subject)
            menu.addItem(subject.textItem)
        }
        if let media = element.media {
            media.items { [weak browser] action in
                browser?.performContextMenuMediaFunction(action.function, params: params)
            }.forEach(menu.addItem)
        }
        uiDelegate.webContents(self, willShowContextMenuFor: element, menu: menu)
        guard !menu.items.isEmpty else { return completion() }
        contextMenu = menu
        // In a field, AppKit asks Chromium's page view, which offers the selection only as the renderer reports it to the focused view, and then its superviews; the container offers the selection CEF handed with the click meanwhile, so that Services shows as on WebKit. Never a password field's.
        let container = view as? ChromiumPageContainerView
        container?.servicesText = element.isEditable && !element.isPasswordField ? element.selectedText : nil
        // A field that holds no password and a file input take Continuity Camera's image, which AppKit then offers in the menu; a script puts it into the page once it comes, after the menu closed.
        if let container, Self.takesDeviceImage(element, isFileInput: params.isFileInput) {
            container.deviceImageRequestor.isOffered = true
            container.deviceImageRequestor.insert = { [weak browser] image in
                browser?.callContextMenuNodeFunction(EngineDeviceImage.insertFunction, arguments: EngineDeviceImageRequestor.arguments(for: image), params: params) { _ in }
            }
        }
        defer {
            container?.servicesText = nil
            container?.deviceImageRequestor.isOffered = false
        }
        // Chromium's page view gives a password field a text input context only while the bridge's call is on, so that AppKit adds AutoFill there (VI.9).
        contextMenuPresenter.show(menu, at: params.location, in: view, for: element, servicesText: servicesText) { [weak browser] enabled in
            browser?.setContextMenuPasswordAutoFill(enabled) ?? false
        }
        contextMenu = nil
        completion()
    }

    /// The items the adapter hands the tab: the spelling and editing items CEF can run, aimed at `target` where they have no target of their own, then macOS's text items, whose submenus' actions go to `pageView`, Chromium's page view under the click, and whose Look Up and Translate open at `location` in `anchor`.
    static func contextMenuItems(misspelledWord: String, suggestions: [String], element: EngineContextMenuElement, editCommands: ARCHCEFEditCommand, target: AnyObject?,
                                 pageView: NSView?, anchor: NSView, at location: NSPoint) -> [NSMenuItem] {
        let engineItems = engineMenuItems(misspelledWord: misspelledWord, suggestions: suggestions, element: element, editCommands: editCommands, pageView: pageView)
        engineItems.filter { $0.target == nil }.forEach { $0.target = target }
        return engineItems + EngineTextMenuItems.items(for: element, pageView: pageView, anchor: anchor, at: location)
    }

    /// Whether the menu offers Continuity Camera's import: in a field that holds no password, and on a file input.
    static func takesDeviceImage(_ element: EngineContextMenuElement, isFileInput: Bool) -> Bool {
        (element.isEditable && !element.isPasswordField) || isFileInput
    }

    /// Whether a field holds a password, from its page view: Chromium's page view has no text input context in a password field or in one that has been one, and a field without a page view counts as one, so that no item reads its text.
    static func isPasswordField(_ element: EngineContextMenuElement, pageView: NSView?) -> Bool {
        element.isEditable && pageView?.inputContext == nil
    }

    /// Builds the spelling and editing items CEF can run, and Copy Image, as the WebKit adapter hands them to the tab.
    /// For a misspelled word, it offers suggestions or No Guesses Found, Ignore Spelling, and Learn Spelling.
    /// On an image whose bytes the adapter can read (`ChromiumImageCopy`), it offers Copy Image, where WebKit's menu has its own.
    /// It adds Cut, Copy, Paste, and Select All in a field, or Copy for a selection outside a field that is not on a link, image, or media; WebKit has no Copy there.
    /// A right click on a text link selects its text on both engines. Select All works in every field, even an empty one where it selects nothing.
    /// Ignore Spelling sends AppKit's `ignoreSpelling:` to `pageView`, which runs Blink's IgnoreSpelling command on the selected word. It appears only when the view accepts it.
    /// Other items have no target: a suggestion carries its word, Learn Spelling carries the misspelled word, and an editing item carries its command as a tag.
    static func engineMenuItems(misspelledWord: String, suggestions: [String], element: EngineContextMenuElement, editCommands: ARCHCEFEditCommand,
                                pageView: NSView? = nil) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if !misspelledWord.isEmpty {
            for word in suggestions {
                let item = engineMenuItem(word, EngineContextMenuItem.spellingSuggestion, #selector(ChromiumWebContents.replaceMisspellingFromMenu(_:)), isEnabled: true)
                item.representedObject = word
                items.append(item)
            }
            if suggestions.isEmpty {
                items.append(engineMenuItem(localized("No Guesses Found"), EngineContextMenuItem.noSpellingSuggestions, nil, isEnabled: false))
            }
            let ignore = #selector(NSTextView.ignoreSpelling(_:))
            if let pageView, pageView.responds(to: ignore) {
                let item = engineMenuItem(localized("Ignore Spelling"), EngineContextMenuItem.ignoreSpelling, ignore, isEnabled: true)
                item.target = pageView
                items.append(item)
            }
            let learn = engineMenuItem(localized("Learn Spelling"), EngineContextMenuItem.learnSpelling, #selector(ChromiumWebContents.learnSpellingFromMenu(_:)), isEnabled: true)
            learn.representedObject = misspelledWord
            items.append(learn)
        }
        if let image = element.imageURL, ChromiumImageCopy.canCopy(image) {
            items.append(engineMenuItem(localized("Copy Image"), EngineContextMenuItem.copyImage, #selector(ChromiumWebContents.copyImageFromMenu(_:)), isEnabled: true))
        }
        let commands: [(String, NSUserInterfaceItemIdentifier, ARCHCEFEditCommand)] = [
            (localized("Cut"), EngineContextMenuItem.cut, .cut), (localized("Copy"), EngineContextMenuItem.copy, .copy),
            (localized("Paste"), EngineContextMenuItem.paste, .paste), (localized("Select All"), EngineContextMenuItem.selectAll, .selectAll),
        ]
        let copiesSelection = !(element.selectedText?.isEmpty ?? true) && element.linkURL == nil && element.imageURL == nil && element.mediaURL == nil && element.media == nil
        for (title, identifier, command) in commands where element.isEditable || (command == .copy && copiesSelection) {
            let isEnabled = (element.isEditable && command == .selectAll) || editCommands.contains(command)
            let item = engineMenuItem(title, identifier, #selector(ChromiumWebContents.runEditCommandFromMenu(_:)), isEnabled: isEnabled)
            item.tag = Int(command.rawValue)
            items.append(item)
        }
        return items
    }

    private static func engineMenuItem(_ title: String, _ identifier: NSUserInterfaceItemIdentifier, _ action: Selector?, isEnabled: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.identifier = identifier
        item.isEnabled = isEnabled
        return item
    }

    @objc private func runEditCommandFromMenu(_ sender: NSMenuItem) {
        browser?.performEditCommand(ARCHCEFEditCommand(rawValue: UInt(sender.tag)))
    }

    /// Copies the image the menu opened on: a `data` image from its address, and any other through the bridge, which reads it with the tab's Persona.
    @objc private func copyImageFromMenu(_ sender: NSMenuItem) {
        guard let params = sender.representedObject as? ARCHCEFContextMenuParams, let image = params.imageURL.flatMap(URL.init(engineString:)) else { return }
        if let contents = ChromiumImageCopy.dataURLContents(image) {
            ChromiumImageCopy.write(contents.data, mimeType: contents.mimeType)
            return
        }
        browser?.loadContextMenuImage(params) { data, mimeType in
            guard let data else { return }
            ChromiumImageCopy.write(data, mimeType: mimeType)
        }
    }

    @objc private func replaceMisspellingFromMenu(_ sender: NSMenuItem) {
        guard let word = sender.representedObject as? String else { return }
        browser?.replaceMisspelling(withWord: word)
    }

    /// Adds the word to the profile's custom dictionary, which clears its marks in every page of the profile, and to the system's spelling dictionary, as WebKit's Learn Spelling does. CEF learns the word in the system's dictionary too when Chromium checks spelling with it, as it does on macOS by default; the spell checker learns it here when it has not.
    @objc private func learnSpellingFromMenu(_ sender: NSMenuItem) {
        guard let word = sender.representedObject as? String else { return }
        browser?.addWordToDictionary(word)
        if !NSSpellChecker.shared.hasLearnedWord(word) {
            NSSpellChecker.shared.learnWord(word)
        }
    }

    /// CEF names the asking frame by the address it last committed (`GetLastCommittedURL()`), so a frame at an address without a host, as an `about:blank` one that another frame added, gets no origin here.
    public func cefBrowserRunDialog(_ kind: ARCHCEFDialogKind, origin: String, message: String, defaultText: String, completion: @escaping (Bool, String?) -> Void) {
        guard let uiDelegate else { return completion(kind == .alert, nil) }
        let frameOrigin = URL(string: origin).flatMap { $0.host?.isEmpty == false ? $0 : nil }
        switch kind {
        case .confirm: uiDelegate.webContents(self, runJavaScriptConfirm: message, frameOrigin: frameOrigin) { completion($0, nil) }
        case .prompt: uiDelegate.webContents(self, runJavaScriptPrompt: message, defaultText: defaultText, frameOrigin: frameOrigin) { completion($0 != nil, $0) }
        default: uiDelegate.webContents(self, runJavaScriptAlert: message, frameOrigin: frameOrigin) { completion(true, nil) }
        }
    }
    public func cefBrowserRunLeavePageDialog(completion: @escaping (Bool) -> Void) {
        guard let uiDelegate else { return completion(true) }
        uiDelegate.webContents(self, runBeforeUnloadPanel: "", completion: completion)
    }
    public func cefBrowserDidResetDialogs() {
        uiDelegate?.webContentsDidCancelDialogs(self)
    }
    /// The UI delegate shows the app's panel; without one the page gets no file. The page receives only what the request's rules keep (`answer(from:)`).
    public func cefBrowserRunFileChooser(_ mode: ARCHCEFFileChooserMode, defaultPath: String, acceptedTypes: [String], pageURL: String, completion: @escaping ([String]?) -> Void) {
        guard let uiDelegate else { return completion(nil) }
        let request = Self.fileChooserRequest(mode: mode, defaultPath: defaultPath, acceptedTypes: acceptedTypes, pageURL: pageURL)
        uiDelegate.webContents(self, runFileChooser: request) { completion(request.answer(from: $0)?.map(\.path)) }
    }
    /// The request for a chooser the bridge reports. A save chooser suggests only the file name of CEF's default path, which can name a folder on the Mac. CEF names no frame, so the request names only the page, from the main frame's committed address.
    static func fileChooserRequest(mode: ARCHCEFFileChooserMode, defaultPath: String, acceptedTypes: [String], pageURL: String) -> EngineFileChooserRequest {
        let chooserMode: EngineFileChooserRequest.Mode = switch mode {
        case .openMultiple: .openFiles
        case .openFolder: .openFolder
        case .save: .save
        default: .openFile
        }
        let name = chooserMode == .save ? (defaultPath as NSString).lastPathComponent : nil
        return EngineFileChooserRequest(mode: chooserMode, acceptedTypes: acceptedTypes, suggestedName: name, pageOrigin: URL(engineString: pageURL))
    }
    public func cefBrowserShouldDownloadURL(_ url: String, hasDocument: Bool) -> Bool {
        guard let uiDelegate, let url = URL(engineString: url) else { return true }
        return uiDelegate.webContents(self, shouldDownload: url, hasPage: hasDocument)
    }
    /// CEF reports a main frame's address once its navigation commits, so `url` is still the page's while a navigation turns into a download.
    public func cefBrowserDidStart(_ download: ARCHCEFDownload, suggestedName: String, decision: @escaping (String?, Bool) -> Void) {
        guard let downloads = context?.chromiumDownloads else { return decision(nil, true) }
        downloads.begin(download, from: self, pageURL: url, suggestedName: suggestedName, decision: decision)
    }
    public func cefBrowserDidUpdate(_ download: ARCHCEFDownload) {
        context?.chromiumDownloads.update(download)
    }
    /// The UI delegate decides whether to grant the site's request. Camera and microphone access also require the system's permission for this app: a request for a device the system denies the app is denied without asking, and otherwise the system's permission is requested before the page gets access.
    public func cefBrowserDidRequestPermissions(_ permissions: ARCHCEFPermission, fromOrigin origin: String, decision: @escaping (Bool) -> Void) {
        let mapping: [(ARCHCEFPermission, EnginePermissionType)] = [(.camera, .camera), (.microphone, .microphone), (.screenCapture, .screenCapture), (.geolocation, .geolocation),
                                                                   (.notifications, .notifications), (.clipboard, .clipboard), (.midi, .midi)]
        let types = mapping.filter { permissions.contains($0.0) }.map(\.1)
        let mediaTypes = EngineCaptureAccess.mediaTypes(for: types)
        guard let uiDelegate, !types.isEmpty, !EngineCaptureAccess.isRefusedBySystem(mediaTypes) else { return decision(false) }
        let request = EnginePermissionRequest(origin: URL(string: origin) ?? URL(string: "about:blank")!, types: types)
        uiDelegate.webContents(self, requestPermission: request) { granted in
            guard granted else { return decision(false) }
            EngineCaptureAccess.requestAccess(for: mediaTypes, completion: decision)
        }
    }
    /// Presents the request as a `URLAuthenticationChallenge`, the form WebKit uses, so the same sheet serves both engines. CEF does not count failed attempts, so the adapter counts the credentials it sent for each space until a page finishes loading; a request after one of them means it failed.
    public func cefBrowserDidReceiveAuthenticationChallenge(forHost host: String, port: Int32, realm: String, scheme: String, originURL: String, isProxy: Bool,
                                                            completion: @escaping (String?, String?) -> Void) {
        guard let uiDelegate else { return completion(nil, nil) }
        let method = switch scheme {
        case "digest": NSURLAuthenticationMethodHTTPDigest
        case "ntlm": NSURLAuthenticationMethodNTLM
        case "negotiate": NSURLAuthenticationMethodNegotiate
        default: NSURLAuthenticationMethodHTTPBasic
        }
        let space = isProxy
            ? URLProtectionSpace(proxyHost: host, port: Int(port), type: NSURLProtectionSpaceHTTPProxy, realm: realm, authenticationMethod: method)
            : URLProtectionSpace(host: host, port: Int(port), protocol: URL(string: originURL)?.scheme ?? "https", realm: realm, authenticationMethod: method)
        let key = "\(isProxy) \(host):\(port) \(realm)"
        let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: authenticationAttempts[key, default: 0],
                                                   failureResponse: nil, error: nil, sender: ChromiumAuthenticationSender.shared)
        uiDelegate.webContents(self, didReceiveAuthenticationChallenge: challenge) { [weak self] credential in
            if credential != nil { self?.authenticationAttempts[key, default: 0] += 1 }
            completion(credential?.user, credential?.password)
        }
    }
    /// Shows a passkey step in Arch's card instead of Chromium's dialog. Without a UI delegate, or when the delegate declines the step, Chromium's dialog shows it and the rest of the request.
    public func cefBrowserShowPasskeyStep(_ step: ARCHCEFPasskeyStep) -> Bool {
        guard let uiDelegate else { return false }
        return uiDelegate.webContents(self, showPasskeyStep: Self.passkeyStep(step)) { answer in
            switch answer {
            case let .select(index): step.selectChoice(at: index)
            case let .pin(pin): step.submitPIN(pin)
            case .startOver: step.startOver()
            case .cancel: step.cancel()
            }
        }
    }

    public func cefBrowserDidEndPasskeyRequest() {
        uiDelegate?.webContentsDidEndPasskeyRequest(self)
    }

    /// Shows a step of the page's federated sign-in request (FedCM) in Arch's card. Without a UI delegate, or when the delegate declines the step, the request ends with an error. When the card ends the request, the identity provider's popups that the request opened close with it, as they do when the request ends by itself; Chromium leaves them open after the card's answer.
    public func cefBrowserShowSignInStep(_ step: ARCHCEFSignInStep) -> Bool {
        guard let uiDelegate else { return false }
        let engineStep = Self.signInStep(step)
        return uiDelegate.webContents(self, showSignInStep: engineStep) { [weak self] answer in
            let popups = Self.cardEndsSignInRequest(answer, kind: engineStep.kind) ? self?.signInPopups.allObjects ?? [] : []
            switch answer {
            case let .selectAccount(index): step.selectAccount(at: index)
            case let .signIn(provider): step.signInToProvider(at: provider)
            case .showErrorDetails: step.showErrorDetails()
            case .cancel: step.cancel()
            case .dismiss: step.dismiss()
            }
            popups.forEach { $0.browser?.close() }
        }
    }

    /// Whether the card's answer to a step ends the request and with it the popups it opened: closing the card does, except for the step that signs in by itself, which only hides. The page about an error that `showErrorDetails` opens stays.
    static func cardEndsSignInRequest(_ answer: EngineSignInAnswer, kind: EngineSignInStep.Kind) -> Bool {
        switch answer {
        case .cancel: kind != .verifying
        case .dismiss: true
        case .selectAccount, .signIn, .showErrorDetails: false
        }
    }

    public func cefBrowserDidEndSignInRequest() {
        // A popup that outlives its request, such as the page about an error, is no longer the request's.
        signInPopups.removeAllObjects()
        uiDelegate?.webContentsDidEndSignInRequest(self)
    }

    /// The identity provider's page of a federated sign-in request opens as a popup of this page, in its profile and with its page scripts, which the UI delegate adopts as it does a page's own popup. The bridge hands its browser to Chromium, which loads the page there and closes it when the request does. Without a UI delegate, none opens.
    public func cefBrowserOpenSignInPopup(atURL url: String, completion: @escaping (ARCHCEFBrowser?) -> Void) -> Bool {
        guard let uiDelegate else { return false }
        let popup = ChromiumWebContents(context: context, requestContext: requestContext, configuration: EngineWebContentsConfiguration(initialURL: nil, pageScripts: pageScripts, userStyleSheets: userStyleSheets))
        signInPopups.add(popup)
        uiDelegate.webContents(self, didCreateNewWebContents: popup, targetURL: URL(engineString: url), disposition: .newPopup, isUserInitiatedLink: false, isUserInitiated: true)
        completion(popup.browser)
        return true
    }

    static func signInStep(_ step: ARCHCEFSignInStep) -> EngineSignInStep {
        let kind: EngineSignInStep.Kind = switch step.kind {
        case .accounts: .accounts
        case .loading: .loading
        case .verifying: .verifying
        case .signedOut: .signedOut
        default: .error
        }
        let context: EngineSignInStep.Context = switch step.context {
        case .signUp: .signUp
        case .use: .use
        case .continue: .continue
        default: .signIn
        }
        return EngineSignInStep(kind: kind, isActiveMode: step.isActiveMode, relyingParty: step.relyingParty, context: context,
                                accounts: step.accounts.map { .init(name: $0.name, identifier: $0.identifier, picture: $0.picture, isReturning: $0.isReturning, provider: $0.providerIndex) },
                                providers: step.providers.map { .init(name: $0.name, icon: $0.icon, canSignIn: $0.canSignIn) },
                                errorCode: step.errorCode, hasErrorDetails: step.hasErrorDetails)
    }

    static func passkeyStep(_ step: ARCHCEFPasskeyStep) -> EnginePasskeyStep {
        let kind: EnginePasskeyStep.Kind = switch step.kind {
        case .selectAccount: .selectAccount
        case .selectMechanism: .selectMechanism
        case .securityKey: .securityKey
        case .touchAgain: .touchAgain
        case .qrCode: .qrCode
        case .deviceConnecting: .deviceConnecting
        case .deviceConnected: .deviceConnected
        case .pinEntry: .pinEntry
        case .pinSetup: .pinSetup
        case .waiting: .waiting
        default: .error(passkeyFailure(step.failure))
        }
        let pinError: EnginePasskeyStep.PINError? = switch step.pinError {
        case .internalVerificationLocked: .internalVerificationLocked
        case .wrongPIN: .wrongPIN
        case .tooShort: .tooShort
        case .invalidCharacters: .invalidCharacters
        case .sameAsCurrent: .sameAsCurrent
        default: nil
        }
        let choices = step.choices.map { choice in
            let kind = passkeyChoiceKind(choice.kind)
            let store = kind == .passkey && choice.store != .other ? passkeyChoiceKind(choice.store) : nil
            return EnginePasskeyStep.Choice(name: choice.name, detail: choice.detail, kind: kind, store: store)
        }
        return EnginePasskeyStep(kind: kind, isRegistration: step.isRegistration, relyingPartyID: step.relyingPartyID, choices: choices,
                                 qrCode: step.qrCode.isEmpty ? nil : step.qrCode, acceptsSecurityKey: step.acceptsSecurityKey,
                                 attemptsLeft: step.attemptsLeft < 0 ? nil : step.attemptsLeft, minimumPINLength: step.minimumPINLength,
                                 pinError: pinError, canStartOver: step.canStartOver)
    }

    private static func passkeyChoiceKind(_ kind: ARCHCEFPasskeyChoiceKind) -> EnginePasskeyStep.Choice.Kind {
        switch kind {
        case .passkey: .passkey
        case .securityKey: .securityKey
        case .device: .device
        case .browserProfile: .browserProfile
        case .iCloudKeychain: .iCloudKeychain
        case .cloudService: .cloudService
        case .password: .password
        default: .other
        }
    }

    private static func passkeyFailure(_ failure: ARCHCEFPasskeyFailure) -> EnginePasskeyStep.Failure {
        switch failure {
        case .noPasskeys: .noPasskeys
        case .noTransports: .noTransports
        case .timedOut: .timedOut
        case .keyNotRegistered: .keyNotRegistered
        case .keyAlreadyRegistered: .keyAlreadyRegistered
        case .missingCapability: .missingCapability
        case .storageFull: .storageFull
        case .pinSoftBlocked: .pinSoftBlocked
        case .pinHardBlocked: .pinHardBlocked
        case .keyRemoved: .keyRemoved
        case .deviceFailed: .deviceFailed
        default: .unrecognized
        }
    }

    public func cefBrowserDevToolsDidOpen(_ view: NSView) {
        (devTools as? ChromiumDevTools)?.setView(view)
        (devTools as? ChromiumDevTools)?.openDevicePreviewBridge()
    }

    public func cefBrowserDidReceiveDevToolsEvent(_ method: String, params: [String: Any]) {
        guard method == "Runtime.bindingCalled", params["name"] as? String == ChromiumDevTools.devicePreviewBinding,
              params["payload"] as? String == "toggle", let contextID = params["executionContextId"] as? Int else { return }
        (devTools as? ChromiumDevTools)?.bindingCalled(inContext: contextID)
    }

    /// Calls a DevTools protocol method through the browser's own client (`ARCHCEFBrowser.callDevToolsMethod(_:params:completion:)`).
    fileprivate func callDevToolsMethod(_ method: String, params: [String: Any], completion: ((([String: Any])?) -> Void)?) {
        guard let browser else { completion?(nil); return }
        browser.callDevToolsMethod(method, params: params) { result in completion?(result as? [String: Any]) }
    }

    public func cefBrowserDevToolsDidClose() {
        (devTools as? ChromiumDevTools)?.setView(nil)
    }

    public func cefBrowserRunDevToolsDialog(_ kind: ARCHCEFDialogKind, message: String, defaultText: String, completion: @escaping (Bool, String?) -> Void) {
        guard let devTools, let uiDelegate = devTools.uiDelegate else { return completion(kind == .alert, nil) }
        let dialog: EngineDevToolsDialog = switch kind {
        case .confirm: .confirm(message)
        case .prompt: .prompt(message, defaultText: defaultText)
        default: .alert(message)
        }
        uiDelegate.devTools(devTools, runDialog: dialog, completion: completion)
    }

    public func cefBrowserDidCancelDevToolsDialog() {
        guard let devTools else { return }
        devTools.uiDelegate?.devToolsDidCancelDialog(devTools)
    }

    public func cefBrowserRunDevToolsFileChooser(_ mode: ARCHCEFFileChooserMode, defaultPath: String, acceptedTypes: [String], completion: @escaping ([String]?) -> Void) {
        guard let devTools, let uiDelegate = devTools.uiDelegate else { return completion(nil) }
        let request = Self.fileChooserRequest(mode: mode, defaultPath: defaultPath, acceptedTypes: acceptedTypes, pageURL: "")
        uiDelegate.devTools(devTools, runFileChooser: request) { completion(request.answer(from: $0)?.map(\.path)) }
    }

    public func cefBrowserDevToolsDidRequestAccess(toFolder path: String, decision: @escaping (Bool) -> Void) {
        guard let devTools, let uiDelegate = devTools.uiDelegate else { return decision(false) }
        uiDelegate.devTools(devTools, requestAccessToFolder: URL(fileURLWithPath: path, isDirectory: true), completion: decision)
    }

    public func cefBrowserDevToolsDidRequestCertificateViewer(_ certificates: [Data]) {
        guard let devTools else { return }
        devTools.uiDelegate?.devTools(devTools, showCertificates: certificates)
    }

    /// The page asks to be shown, as `window.focus()` and a service worker's `client.focus()` do after a click on its notification.
    public func cefBrowserDidRequestActivation() {
        uiDelegate?.webContentsDidRequestActivation(self)
    }

    public func cefBrowserDidChangeAudible(_ isAudible: Bool) {
        // A queued departure may run after detachment. Reuse this existing playback event to
        // keep its native coordinate transform; this reads no DOM, forces no layout and captures no frames.
        if isAudible { rememberPictureInPictureViewport() }
        hasAudibleMedia = isAudible
        uiDelegate?.webContentsDidChangeAudibleState(self)
    }
    public func cefBrowserDidChangeEngineAudible(_ isAudible: Bool) {
        isEngineAudible = isAudible
        uiDelegate?.webContentsDidChangeAudibleState(self)
    }
    public func cefBrowserDidChangeAudioSpectrum(_ bands: Data) {
        chromiumAudioSpectrum.receive(bands)
    }
    public func cefBrowserDidChangeMedia(_ media: [String: Any]?, frame: String) {
        chromiumMediaSession.update(document: frame, report: media)
    }
    public func cefBrowserDidChangeMediaAccess(video: Bool, audio: Bool) {
        isCapturingMedia = video || audio
        uiDelegate?.webContentsDidChangeAudibleState(self)
    }

    /// CEF's source rectangle can be relative to a subframe. The page measurement identifies the
    /// actual video and its top-level viewport rectangle before AVKit chooses an animation source.
    public func cefBrowserDidStartPictureInPicture(naturalSize: NSSize, sourceRect: NSRect) {
        guard let browser else { return }
        rememberPictureInPictureViewport()
        MainActor.assumeIsolated {
            // CEF does not identify the video. Only a post-start active-element measurement can
            // select its cache; a predicted manual or automatic candidate may already have changed.
            pictureInPictureVideoID = nil
            let session = ChromiumPictureInPicture(browser: browser) { [weak self] in
                guard let self else { return }
                self.uiDelegate?.webContentsDidRequestPictureInPictureReturn(self)
            } refreshSource: { [weak self] completion in
                guard let self else { return completion() }
                self.refreshPictureInPictureGeometry(completion: completion)
            } didFinish: { [weak self] session in
                if self?.pictureInPicture === session {
                    self?.pictureInPicture = nil
                    self?.pictureInPictureVideoID = nil
                    self?.stopPictureInPictureGeometry()
                }
            }
            pictureInPicture = session
            session.start()
            refreshPictureInPictureGeometry { [weak self] in self?.updatePictureInPictureSource() }
        }
    }

    public func cefBrowserDidReceivePictureInPictureFrame(_ surface: IOSurfaceRef, contentRect: NSRect) {
        MainActor.assumeIsolated { pictureInPicture?.enqueue(surface, contentRect: contentRect) }
    }

    public func cefBrowserDidChangePictureInPicturePlaying(_ playing: Bool, canPlayPause: Bool) {
        MainActor.assumeIsolated { pictureInPicture?.update(isPlaying: playing, canPlayPause: canPlayPause) }
    }

    /// The session stays until AVKit has finished stopping.
    public func cefBrowserDidStopPictureInPicture() {
        MainActor.assumeIsolated { pictureInPicture?.engineDidStop() }
    }

    public func cefBrowserDidReceivePageScriptMessage(_ json: String, world: String, frameURL: String, isMainFrame: Bool, reply: @escaping (String?) -> Void) {
        if world == ChromiumDevicePageScript.world {
            if isMainFrame, let report = try? JSONDecoder().decode(ChromiumDevicePageScript.Report.self, from: Data(json.utf8)) {
                receiveDevicePageReport(report)
            }
            return reply(nil)
        }
        if world == ChromiumPictureInPictureScript.world {
            if isMainFrame, let report = try? JSONDecoder().decode(ChromiumPictureInPictureGeometry.Snapshot.self, from: Data(json.utf8)) {
                acceptPictureInPictureGeometry(report)
            }
            return reply(nil)
        }
        let reply = EnginePageScriptReply(reply)
        guard let pageScriptDelegate else { return reply.send(nil) }
        pageScriptDelegate.webContents(self, didReceive: EnginePageScriptMessage(world: world, frameURL: URL(engineString: frameURL), isMainFrame: isMainFrame, json: json),
                                       reply: reply.send)
    }

    /// Alloy style leaves the window's transition to the app, which the UI delegate makes.
    public func cefBrowserDidChangeFullscreen(_ isFullscreen: Bool) {
        self.isFullscreen = isFullscreen
        if isFullscreen {
            uiDelegate?.webContentsDidRequestEnterFullscreen(self)
        } else {
            uiDelegate?.webContentsDidRequestExitFullscreen(self)
        }
    }
    /// How soon after its reload a page's next crash leaves it blank. A crash later than this, as hours after a page ran out of memory once, reloads the page again.
    static let repeatedCrashInterval: TimeInterval = 60

    /// Whether the crash of the page at `url` at `now` reloads it: unless the adapter reloaded the same page after a crash less than `repeatedCrashInterval` before.
    static func reloadsAfterCrash(of url: URL, now: Date, lastReload: (url: URL, date: Date)?) -> Bool {
        guard let lastReload, lastReload.url == url else { return true }
        return now.timeIntervalSince(lastReload.date) >= repeatedCrashInterval
    }

    /// Reports the crash, then reloads the page. The page stays blank when it crashes again within `repeatedCrashInterval` of that reload.
    public func cefBrowserRenderProcessDidTerminate() {
        // The page's frames never report their media again, and its capture streams ended with its process.
        chromiumMediaSession.removeAllDocuments()
        isCapturingMedia = false
        uiDelegate?.webContentsDidChangeAudibleState(self)
        isLoading = false
        uiDelegate?.webContentsDidChangeLoadingState(self)
        uiDelegate?.webContentsProcessDidTerminate(self)
        context?.application?.rendererDidCrash()
        let now = Date()
        guard let url, Self.reloadsAfterCrash(of: url, now: now, lastReload: lastCrashReload) else { return }
        lastCrashReload = (url, now)
        browser?.loadURL(url.absoluteString)
    }
}

/// The navigation controller of a Chromium tab, which passes each call to its `ChromiumWebContents`.
public final class ChromiumNavigationController: EngineNavigationController {
    unowned let webContents: ChromiumWebContents

    init(webContents: ChromiumWebContents) {
        self.webContents = webContents
    }

    public lazy var backForwardList: any EngineBackForwardList = ChromiumBackForwardList(webContents: webContents)
    public func load(_ request: URLRequest) { webContents.load(request) }
    public func reload() { webContents.reload() }
    public func reloadWithoutCache() { webContents.reloadWithoutCache() }
    public func stop() { webContents.stop() }
    public func goBack() { webContents.goBack() }
    public func goForward() { webContents.goForward() }
    public func go(to item: any EngineBackForwardListItem) {
        guard let item = item as? ChromiumBackForwardListItem, item.owner === webContents else { return }
        webContents.goToNavigationEntry(at: item.index, url: item.entryURL)
    }
}

/// Chromium's developer tools, which CEF shows inside a view of the bridge's, without a browser of their own; the app places the view beside the page or in a window. CEF offers no way to pick a panel.
final class ChromiumDevTools: EngineDevTools {
    private unowned let webContents: ChromiumWebContents
    private(set) var view: NSView?
    var didChangeView: (() -> Void)?
    weak var uiDelegate: (any EngineDevToolsUIDelegate)?
    var isPlacedByApp: Bool { true }

    init(webContents: ChromiumWebContents) {
        self.webContents = webContents
    }

    fileprivate func setView(_ view: NSView?) {
        if let view {
            // Tools that opened for a command search stay out of sight: the app hears of them only when `open()` promotes them.
            if isOpeningStaged {
                stagedView = view
                isStaged = true
                return
            }
            guard view !== self.view else { return }
            self.view = view
            // Only the front-end's modules let it hold a menu back for the app, so tools without them keep their own menus and nothing watches their clicks.
            MainActor.assumeIsolated { contextMenu.setView(frontendParts?.usesModules == true ? view : nil) }
            didChangeView?()
            return
        }
        isStageReady = false
        bridgeGeneration += 1
        bridgeContextID = nil
        if isStaged {
            // The tools that nobody saw are gone, so what waited on them stops, and a search that still runs gets new ones.
            isStaged = false
            stagedView = nil
            lastStagedRun = nil
        } else if self.view != nil {
            self.view = nil
            MainActor.assumeIsolated { contextMenu.setView(nil) }
            didChangeView?()
        }
        restageForSearchIfNeeded()
    }

    /// The tools that opened for a command search, until the app opens them in view (`open()`) or the search ends. The view stays here so that the app never sees it.
    var stagedView: NSView?
    var isStaged = false
    /// True while `showDevTools` runs for tools out of sight, which reports their view at once.
    var isOpeningStaged = false
    /// Whether the staged tools' front-end answered a command call, which tells a front-end still loading from one that cannot answer.
    var isStageReady = false
    /// Whether a command search runs, from `prepareCommandSearch` to `endCommandSearch`.
    var isSearching = false
    /// Counts the searches and what ends one, so that a delayed step knows its search is over.
    var searchSession = 0
    /// Counts the calls for commands, of which only the latest answers.
    var commandTicket = 0
    var searchColorTokens: EngineColorTokens?
    var restageAttempts = 0
    /// Set when the page's tab went away, after which the tools open nothing and answer nothing.
    var isDiscarded = false
    /// Commands that were sent to the front-end and have not answered.
    var pendingRuns = 0
    /// When a command last ran in staged tools, and when a call for commands or a run last came.
    var lastStagedRun: Date?
    var lastActivity = Date()
    /// Whether the tools exist for the front-end to answer, open or staged, and not closing.
    var hasTools: Bool { webContents.hasDevTools }

    /// The tab closed: nothing waits on its tools any more.
    func discard() {
        isDiscarded = true
        bridgeGeneration += 1
        bridgeContextID = nil
        isSearching = false
        searchSession += 1
        commandTicket += 1
        isStaged = false
        stagedView = nil
    }

    /// Shows the front-end's context menus as native menus while the tools are in a view.
    private lazy var contextMenu = MainActor.assumeIsolated {
        ChromiumDevToolsContextMenu { [weak self] script, completion in
            guard let self, self.isOpen else { return completion(nil) }
            self.webContents.evaluateInDevToolsFrontend(script, returningString: completion)
        }
    }

    /// Whether the tools can run Arch's script with the front-end's modules, which `DevToolsCommands.js` needs to list and run commands: those that are open or staged by the script they loaded with, and closed tools by what the flags allow for the next ones.
    var listsCommands: Bool {
        if isDiscarded { return false }
        if webContents.hasDevTools { return frontendParts?.usesModules == true }
        return MainActor.assumeIsolated {
            !ChromiumDevToolsFrontend.scripts.isEmpty && PrivateAPIFlags.shared.allows(ChromiumDevToolsFrontend.additionsFeatureID)
        }
    }

    func evaluateInFrontend(_ script: String, completion: @escaping (String?) -> Void) {
        webContents.evaluateInDevToolsFrontend(script, returningString: completion)
    }

    func closeStagedTools() {
        guard isStaged else { return }
        // The close first, so that the tools are no longer there to open or to answer.
        webContents.closeDevTools()
        isStaged = false
        stagedView = nil
        isStageReady = false
        lastStagedRun = nil
    }

    private(set) var showsViewBehind = false
    private(set) var showsDevicePreviewToggle = false
    var isDevicePreviewOn = false {
        didSet { if isDevicePreviewOn != oldValue { sendDevicePreviewState() } }
    }
    var didToggleDevicePreview: (() -> Void)?

    /// The world in the page's main frame through which the tools' device preview toggle reaches the app (`DevToolsDevicePreview.js`), and the binding the browser's own DevTools client adds there. The binding reports to that client alone, and the page's scripts cannot reach the world.
    static let devicePreviewWorld = "ARCHDevicePreviewBridge"
    static let devicePreviewBinding = "__archDevicePreview"
    /// The bridge world's context in the current document, once opened.
    private var bridgeContextID: Int?

    /// Opens the bridge world in the main frame's current document, while the tools show the toggle, binds the toggle's report there, and writes the state the toggle shows.
    /// Only tools in view open it: staged tools wait for `open()`, which opens it as they are promoted. Counts the openings and what ends them (tools that closed or staged again), so that an answer that lands after either is dropped.
    func openDevicePreviewBridge() {
        guard showsDevicePreviewToggle, isOpen, !isDiscarded else { return }
        bridgeGeneration += 1
        let generation = bridgeGeneration
        func current(_ devTools: ChromiumDevTools?) -> ChromiumDevTools? {
            guard let devTools, devTools.bridgeGeneration == generation, devTools.isOpen, !devTools.isDiscarded else { return nil }
            return devTools
        }
        webContents.callDevToolsMethod("Page.getFrameTree", params: [:]) { [weak self] result in
            guard let self = current(self), let frame = (result?["frameTree"] as? [String: Any])?["frame"] as? [String: Any], let frameID = frame["id"] as? String else { return }
            self.webContents.callDevToolsMethod("Page.createIsolatedWorld", params: ["frameId": frameID, "worldName": Self.devicePreviewWorld]) { [weak self] result in
                guard let self = current(self), let contextID = result?["executionContextId"] as? Int else { return }
                self.bridgeContextID = contextID
                self.webContents.callDevToolsMethod("Runtime.addBinding", params: ["name": Self.devicePreviewBinding, "executionContextName": Self.devicePreviewWorld]) { [weak self] _ in
                    current(self)?.sendDevicePreviewState()
                }
            }
        }
    }
    private var bridgeGeneration = 0

    fileprivate func bindingCalled(inContext contextID: Int) {
        guard contextID == bridgeContextID else { return }
        didToggleDevicePreview?()
    }

    private func sendDevicePreviewState() {
        guard let bridgeContextID, isOpen else { return }
        webContents.callDevToolsMethod("Runtime.evaluate", params: ["expression": "globalThis.__archDevicePreviewOn = \(isDevicePreviewOn)", "contextId": bridgeContextID], completion: nil)
    }

    /// Tools staged for a search are not open for the app.
    var isOpen: Bool { webContents.hasDevTools && !isStaged }
    func open() {
        open(with: nil)
    }
    func open(colorTokens: EngineColorTokens) {
        open(with: colorTokens)
    }
    private func open(with colorTokens: EngineColorTokens?) {
        guard !isDiscarded else { return }
        if isStaged, let staged = stagedView {
            // The staged tools show as they are: their view goes to the app now.
            isStaged = false
            stagedView = nil
            setView(staged)
            if let colorTokens { setColorTokens(colorTokens) }
            webContents.showDevTools()
            // The staged tools skipped the bridge while out of sight, and no new document loads for them now.
            openDevicePreviewBridge()
            return
        }
        openFrontend(with: colorTokens)
    }

    func openFrontend(with colorTokens: EngineColorTokens?) {
        let frontend = MainActor.assumeIsolated { () -> (script: String, parts: FrontendParts)? in
            guard let frontend = ChromiumDevToolsFrontend.script(colorTokens: colorTokens) else { return nil }
            let flags = PrivateAPIFlags.shared
            let parts = FrontendParts(usesStyles: flags.allows(ChromiumDevToolsFrontend.lookFeatureID),
                                      usesModules: flags.allows(ChromiumDevToolsFrontend.additionsFeatureID),
                                      showsDevicePreview: frontend.showsDevicePreview,
                                      seesThrough: frontend.seesThrough)
            return (frontend.script, parts)
        }
        frontendParts = frontend?.parts
        showsViewBehind = frontend?.parts.seesThrough ?? false
        showsDevicePreviewToggle = frontend?.parts.showsDevicePreview ?? false
        bridgeContextID = nil
        webContents.setDevToolsFrontendScript(frontend?.script)
        self.colorTokens = colorTokens
        shownColorTokens = colorTokens
        // A send that still waits belongs to the tools that were open before. Its answer may never come once their front-end is gone, and changes nothing here if it does.
        colorTokensSend += 1
        isSendingColorTokens = false
        webContents.showDevTools()
    }

    /// Opens fresh tools for this tab out of sight, which report their view to `stagedView` and not to the app. Nothing happens when tools are open, closing, or staged already, or when they cannot list commands.
    func stage(colorTokens: EngineColorTokens?) {
        guard !isDiscarded, !isStaged, !isOpeningStaged, !webContents.hasDevTools, listsCommands else { return }
        isOpeningStaged = true
        openFrontend(with: colorTokens)
        isOpeningStaged = false
    }

    /// Tools that were closing when a search began open again once their close is reported, and so do tools that closed under a search that still runs. A few times at most, so that tools that close at once never loop.
    func restageForSearchIfNeeded() {
        guard isSearching, !isDiscarded, restageAttempts < 3 else { return }
        restageAttempts += 1
        let session = searchSession
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isSearching, self.searchSession == session, !self.isDiscarded, !self.webContents.hasDevTools else { return }
            self.stage(colorTokens: self.searchColorTokens)
        }
    }

    /// The parts of Arch's script that the front-end loaded with, as the flags allowed when the tools opened. A front-end keeps its parts until the tools open again, so the script for one that loads again is made of the same parts, whatever the flags say by then.
    private struct FrontendParts {
        var usesStyles: Bool
        var usesModules: Bool
        var showsDevicePreview: Bool
        var seesThrough: Bool
    }

    /// Nil for tools that opened without Arch's script.
    private var frontendParts: FrontendParts?
    /// The tokens the tools last got, or nil for tools opened without any, which take none later: their front-end keeps its own colors.
    private var colorTokens: EngineColorTokens?
    /// The tokens the open front-end shows, or is about to: those it loaded with, then each set it took since.
    private var shownColorTokens: EngineColorTokens?
    private var isSendingColorTokens = false
    /// Counts the times the tools opened, which tells the answer to a send from tools that have closed since.
    private var colorTokensSend = 0

    /// The browser's script takes the new tokens for a front-end that loads from now on, and the open front-end takes them through the DevTools protocol. Tokens the tools already have are sent again only if the front-end did not take them. Tools without the look have no colors of Arch's to change.
    func setColorTokens(_ colorTokens: EngineColorTokens) {
        guard isOpen, let parts = frontendParts, parts.usesStyles, let current = self.colorTokens else { return }
        if current != colorTokens {
            self.colorTokens = colorTokens
            let script = MainActor.assumeIsolated {
                ChromiumDevToolsFrontend.script(usesStyles: parts.usesStyles, usesModules: parts.usesModules, showsDevicePreview: parts.showsDevicePreview, seesThrough: parts.seesThrough, colorTokens: colorTokens)
            }
            webContents.setDevToolsFrontendScript(script)
        }
        sendColorTokens()
    }

    /// Sends the latest tokens to the open front-end, one set at a time, so that a newer set never lands before an older one. A front-end that has not run its script yet answers false and loads with the browser's script, which already carries them; one that the engine had already handed the older script, or whose session failed, answers false too and keeps the older tokens. So a set that was not taken counts as not shown: it goes out once more after half a second, and after that with the next `setColorTokens(_:)`.
    private func sendColorTokens(isRetry: Bool = false) {
        guard !isSendingColorTokens, isOpen, let colorTokens, colorTokens != shownColorTokens else { return }
        isSendingColorTokens = true
        let shownBefore = shownColorTokens
        shownColorTokens = colorTokens
        let send = colorTokensSend
        let script = MainActor.assumeIsolated { Self.colorTokensScript(colorTokens) }
        webContents.evaluateInDevToolsFrontend(script) { [weak self] succeeded in
            guard let self, self.colorTokensSend == send else { return }
            self.isSendingColorTokens = false
            if succeeded || self.colorTokens != colorTokens {
                if !succeeded { self.shownColorTokens = shownBefore }
                return self.sendColorTokens()
            }
            self.shownColorTokens = shownBefore
            guard !isRetry else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.colorTokensSend == send else { return }
                self.sendColorTokens(isRetry: true)
            }
        }
    }

    /// Replaces the color tokens of a front-end that shows Arch's look in tokens: the same CSS that `ChromiumDevToolsFrontend.script(colorTokens:)` passes as `window.__archColorTokensCSS`, in a style element of its own after the look's, whose custom properties every shadow tree inherits. A front-end without the look, or one that opened without tokens, is left alone. `archcolortokenschange` on the window tells Arch's scripts that draw with resolved colors, such as a canvas. The front-end's own canvases (the flame chart, the timeline's grid, the network waterfall) read colors that its theme support resolved once and keeps until the theme changes, so the script then reports a theme change as the browser does (`DevToolsAPI.colorThemeChanged`, the front-end's entry for its embedder): the front-end resolves its colors anew and those views draw again.
    @MainActor private static func colorTokensScript(_ colorTokens: EngineColorTokens) -> String {
        let css = ChromiumDevToolsFrontend.css(for: colorTokens)
        return """
        (() => {
          if (!window.__archDevToolsFrontend || typeof window.__archColorTokensCSS !== 'string') { return false; }
          const css = \(ChromiumDevToolsFrontend.javaScriptString(css));
          let style = document.getElementById('arch-color-tokens');
          if (!style) {
            style = document.createElement('style');
            style.id = 'arch-color-tokens';
            document.head.append(style);
          }
          style.textContent = css;
          window.__archColorTokensCSS = css;
          for (const tell of [() => window.dispatchEvent(new Event('archcolortokenschange')), () => window.DevToolsAPI?.colorThemeChanged?.()]) {
            try {
              tell();
            } catch (error) {
              console.warn('Arch developer tools:', error);
            }
          }
          return true;
        })()
        """
    }
    /// Closes the tools in view. Tools staged for a search are not the app's to close: `endCommandSearch()` ends them.
    func close() {
        guard !isStaged else { return }
        webContents.closeDevTools()
    }
    func captureView(completion: @escaping (NSImage?) -> Void) {
        guard isOpen, view != nil else { return completion(nil) }
        webContents.captureDevTools(completion: completion)
    }
}

/// A page in a Chromium tab's back-forward list. Its index records its position when read; its URL shows whether the entry is still there.
final class ChromiumBackForwardListItem: EngineBackForwardListItem {
    weak var owner: ChromiumWebContents?
    let index: Int
    let entryURL: String
    let url: URL
    let title: String

    init(_ entry: ARCHCEFNavigationEntry, owner: ChromiumWebContents) {
        self.owner = owner
        index = entry.index
        entryURL = entry.url
        url = URL(engineString: entry.url) ?? URL(string: "about:blank")!
        title = entry.title
    }
}

/// Reads CEF's list on each access, as the WebKit list reads `WKBackForwardList`.
final class ChromiumBackForwardList: EngineBackForwardList {
    private unowned let webContents: ChromiumWebContents

    init(webContents: ChromiumWebContents) {
        self.webContents = webContents
    }

    var backList: [any EngineBackForwardListItem] {
        let (entries, current) = webContents.navigationEntries
        guard current > 0, current <= entries.count else { return [] }
        return entries[..<current].map { ChromiumBackForwardListItem($0, owner: webContents) }
    }
}

/// `URLAuthenticationChallenge` needs a sender. The Chromium adapter answers through the CEF callback instead, so these calls do nothing.
private final class ChromiumAuthenticationSender: NSObject, URLAuthenticationChallengeSender {
    static let shared = ChromiumAuthenticationSender()
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}

/// The view that holds a Chromium tab's browser view. While a field's context menu shows, it offers the field's selection to Services when the page view, which AppKit asks first and which passes the question up its superviews, offers none, and in a field or on a file input it takes Continuity Camera's image.
final class ChromiumPageContainerView: NSView, NSServicesMenuRequestor {
    var servicesText: String?
    /// Takes Continuity Camera's image while a menu that offers it is open, and hands it to the page when it comes.
    let deviceImageRequestor = EngineDeviceImageRequestor()
    private static let textTypes: [NSPasteboard.PasteboardType] = [.string, NSPasteboard.PasteboardType("NSStringPboardType")]

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if returnType == nil, let servicesText, !servicesText.isEmpty, let sendType, Self.textTypes.contains(sendType) {
            return self
        }
        if sendType == nil, let requestor = deviceImageRequestor.validRequestor(forReturnType: returnType) {
            return requestor
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let servicesText, !servicesText.isEmpty, types.contains(where: Self.textTypes.contains) else { return false }
        pboard.declareTypes([.string], owner: nil)
        return pboard.setString(servicesText, forType: .string)
    }
}

/// Holds a block-based notification observer and removes it when the holder goes.
private final class NotificationObserverToken {
    var observer: NSObjectProtocol?

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
