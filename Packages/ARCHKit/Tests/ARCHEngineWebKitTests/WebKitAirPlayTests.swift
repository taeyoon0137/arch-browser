// A WebKit page may send its video to an AirPlay device (`docs/features.md`, Platform integration). The test uses a private profile, which keeps nothing on disk, and loads no page.
import ARCHEngine
@testable import ARCHEngineWebKit
import Foundation
import Testing

@MainActor @Suite struct WebKitAirPlayTests {
    @Test func aPageAllowsAirPlay() throws {
        let folder = FileManager.default.temporaryDirectory
        let application = try #require(WebKitEngine().makeApplication(configuration: EngineApplicationConfiguration(userDataDirectory: folder, cacheDirectory: folder)) as? WebKitApplication)
        let browser = application.createBrowser(context: application.makeBrowserContext(storageIdentifier: nil, dataStore: .nonPersistent()))
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        #expect(tab.webView.configuration.allowsAirPlayForMediaPlayback)
    }
}
