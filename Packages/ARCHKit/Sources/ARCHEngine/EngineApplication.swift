import Foundation

/// Hears of events in an engine's whole process. `BrowserSession` counts renderer process crashes through it.
public protocol EngineApplicationDelegate: AnyObject {
    func application(_ application: any EngineApplication, didReceiveRendererProcessCrash count: Int)
}

/// The engine in the app's process: its profiles (browser contexts) and their browsers.
public protocol EngineApplication: AnyObject {
    var engineKind: EngineKind { get }
    var delegate: (any EngineApplicationDelegate)? { get set }

    /// Makes a profile whose data lives in the storage `storageIdentifier` names. nil: the engine's default storage, which keeps the data of builds before Personas, WebKit's default data store and CEF's global request context. A UUID: storage of its own, `WKWebsiteDataStore(forIdentifier:)` or a CEF request context whose profile is the `Persona-<UUID>` directory under the root cache path.
    func createBrowserContext(storageIdentifier: UUID?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void)
    /// Makes an independent profile whose cookies, cache, site storage, permissions, and download list live only in memory. Each call creates fresh storage, shared only by browsers made from the returned context. It must never fall back to persistent storage.
    func createEphemeralBrowserContext(completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void)
    /// Makes such an independent in-memory profile that, with `runsExtensions`, has an `EngineBrowserContext.extensions` of its own, which tells the extensions that its windows and tabs are private. `origin` is this engine's profile for the Persona the private window was opened from, or nil. WebKit's extensions keep their storage in memory too and ignore `origin`. Chromium runs extensions in an off-the-record profile of `origin`, using the state kept in the original profile, and only when `origin`'s extensions allow them there (`EngineExtensions.setAllowsPrivateWindows(_:for:)`). Without `origin`, Chromium makes a profile that runs no Persona's extensions, as `createEphemeralBrowserContext(completion:)` does: an off-the-record profile of a profile into which Arch loads none. An engine whose extension runtime cannot run in an in-memory profile makes one without extensions.
    func createEphemeralBrowserContext(runsExtensions: Bool, of origin: (any EngineBrowserContext)?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void)
    func createBrowser(context: any EngineBrowserContext) -> any EngineBrowser
}

public enum EngineBrowserContextError: Error {
    case ephemeralStorageUnavailable
}

public extension EngineApplication {
    func createEphemeralBrowserContext(completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        completion(.failure(EngineBrowserContextError.ephemeralStorageUnavailable))
    }
    func createEphemeralBrowserContext(runsExtensions: Bool, of origin: (any EngineBrowserContext)?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        createEphemeralBrowserContext(completion: completion)
    }
}
