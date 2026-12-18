// Copying cookies between the engines after a launch in which one store lost most of what the saved record lists: the copy works without the record, so neither store deletes the other's cookies. The cookies hold made-up values only.
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct CookieSyncTests {
    private static let expiry = Date(timeIntervalSince1970: 2_000_000_000.5)
    /// A sign-in cookie as Chromium holds it, without a policy, which Chromium treats as Lax.
    private static let held = EngineCookie(name: "sid", value: "a1", domain: "example.com", expires: expiry, isSecure: true, isHTTPOnly: true)
    /// A cookie of another site.
    private static let other = EngineCookie(name: "pref", value: "dark", domain: ".example.org", expires: expiry)

    @Test func aStoreThatLostMostOfTheRecordSignsTheOtherOutOfNothing() throws {
        let folder = try Self.makeFolder()
        defer { Self.remove(folder) }
        let engines = Engines(webKit: [], chromium: [Self.held, Self.other])
        Self.launchAndQuit(engines, in: folder)
        // Chromium's cookies could not be read in the next launch, and a page set a new one.
        let fresh = EngineCookie(name: "visit", value: "1", domain: "example.net", expires: Self.expiry)
        engines.chromium.cookies = [fresh]
        let sync = CookieSync(recordURL: Self.recordURL(in: folder))
        sync.copy(from: engines.chromiumRuntime, to: engines.webKitRuntime) {}
        // WebKit kept the cookies Chromium lost, so its copy brings them back to Chromium.
        sync.copy(from: engines.webKitRuntime, to: engines.chromiumRuntime) {}
        #expect(engines.chromium.cookies.map(\.name).sorted() == ["pref", "sid", "visit"])
    }

    private static let persona = UUID(uuidString: "5E1B0C1A-7D9E-4C35-9B6A-2F51A5C0D7E3")!

    /// A launch with both engines in which WebKit starts second and takes the Chromium cookies, and that then quits.
    private static func launchAndQuit(_ engines: Engines, in folder: URL) {
        let sync = CookieSync(recordURL: recordURL(in: folder))
        sync.copy(from: engines.chromiumRuntime, to: engines.webKitRuntime) {}
        sync.saveAtQuit()
        CookieSync.finishWrites()
    }

    /// Removes a test's folder once the record writes still on their queue are done, which would otherwise create it again.
    private static func remove(_ folder: URL) {
        CookieSync.finishWrites()
        try? FileManager.default.removeItem(at: folder)
    }

    private static func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ArchCookieSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func recordURL(in folder: URL) -> URL {
        CookieSync.recordURL(ofPersona: persona, in: folder)
    }
}

/// One Persona's two cookie stores, each in a runtime of its engine.
private struct Engines {
    let webKit: CookieStore
    let chromium: CookieStore
    let webKitRuntime: EngineRuntime
    let chromiumRuntime: EngineRuntime

    init(webKit webKitCookies: [EngineCookie], chromium chromiumCookies: [EngineCookie]) {
        webKit = CookieStore(cookies: webKitCookies)
        chromium = CookieStore(cookies: chromiumCookies)
        webKitRuntime = EngineRuntime(kind: .webKit, personaID: Persona.defaultID, context: webKit.context, browser: webKit)
        chromiumRuntime = EngineRuntime(kind: .chromium, personaID: Persona.defaultID, context: chromium.context, browser: chromium)
    }
}

/// One engine's cookie store, which answers at once, with a profile for its runtime. Nothing else of the browser is used.
private final class CookieStore: EngineBrowser {
    var cookies: [EngineCookie]

    init(cookies: [EngineCookie]) {
        self.cookies = cookies
    }

    let context: any EngineBrowserContext = NoContext()
    var cookiesDidChange: (() -> Void)?

    func createWebContents(_ configuration: EngineWebContentsConfiguration) -> any EngineWebContents { fatalError("Not used") }
    func takeOwnership(of webContents: any EngineWebContents) {}
    func closeWebContents(_ webContents: any EngineWebContents) {}
    func closeAllWebContents() {}

    func allCookies(completion: @escaping ([EngineCookie]) -> Void) { completion(cookies) }
    func setCookies(_ cookies: [EngineCookie], completion: @escaping () -> Void) {
        for cookie in cookies {
            self.cookies.removeAll { CookieSync.CookieKey($0) == CookieSync.CookieKey(cookie) }
            self.cookies.append(cookie)
        }
        completion()
    }
    func removeCookies(where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping () -> Void) {
        cookies.removeAll(where: shouldRemove)
        completion()
    }
    func removeSiteData(for origins: [URL], completion: @escaping () -> Void) { completion() }
    func removeHTTPCache(completion: @escaping () -> Void) { completion() }
    func removeHTTPSignIns(completion: @escaping () -> Void) { completion() }
}

private final class NoContext: EngineBrowserContext {
    let downloads: any EngineDownloads = NoDownloads()
    var preferences = EnginePreferences()
    let extensions: (any EngineExtensions)? = nil
}

private final class NoDownloads: EngineDownloads {
    weak var delegate: (any EngineDownloadsDelegate)?
    let items: [any EngineDownloadItem] = []
}
