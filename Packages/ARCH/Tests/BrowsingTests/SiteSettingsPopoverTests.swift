// The site settings popover's rows: the Pop-ups row and Website Settings… follow the tab's web origin and show for no other address, and the Engine row's tooltip carries what switching does, with the WebKit tabs' note on notifications only on a WebKit tab.
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct SiteSettingsPopoverTests {
    private func makeTab(_ url: String, engine: EngineKind = .webKit) -> Tab {
        Tab(id: UUID(), webContents: UnloadedWebContents(url: URL(string: url), title: "Page", engine: engine, state: nil), spaceID: UUID(), isPinned: false, personaID: Persona.defaultID)
    }

    @Test func theSiteRowsFollowTheTabsWebOrigin() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)

        #expect(SitePopupsRow.origin(of: makeTab("https://Example.com/a/b?c"), in: session) == "https://example.com")
        #expect(SitePopupsRow.origin(of: makeTab("http://localhost:8781/"), in: session) == "http://localhost:8781")
        #expect(SitePopupsRow.origin(of: makeTab("file:///tmp/page.html"), in: session) == nil)
        #expect(SitePopupsRow.origin(of: makeTab("about:blank"), in: session) == nil)
    }

    @Test func theEngineRowsTooltipSaysWhatSwitchingDoes() {
        let webKit = TabEngineRow.note(for: makeTab("https://example.com", engine: .webKit))
        let chromium = TabEngineRow.note(for: makeTab("https://example.com", engine: .chromium))
        // The note on notifications follows what switching does, in the app's language.
        #expect(!chromium.isEmpty)
        #expect(webKit.hasPrefix(chromium + " ") && webKit.count > chromium.count + 1)
    }
}
