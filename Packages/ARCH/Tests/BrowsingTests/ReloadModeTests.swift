// The Reload button's menu (`BrowserWindowModel.reload(_:)`): Reload revalidates, Hard Reload loads from the network, and Empty Cache and Hard Reload first empties the HTTP cache of the page's profile.
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct ReloadModeTests {
    @Test func eachModeReachesTheSelectedTabsEngine() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        let engine = SessionTestEngine()
        registry.register(engine)
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let tab = session.openTab(url: URL(string: "https://example.com/")!, in: space.id, select: false)
        window.selectTab(tab.id)
        let navigation = try #require(tab.webContents.navigationController as? NavigationDouble)

        window.reload(.normal)
        window.reload(.ignoringCache)
        #expect(engine.httpCacheRemovals == 0)
        window.reload(.emptyingCache)
        #expect(engine.httpCacheRemovals == 1)
        #expect(navigation.reloads == ["reload", "reloadWithoutCache", "reloadWithoutCache"])
    }
}
