// Plugin and extension selections never use a private window's stale regular-space identity.
import ARCHEngine
import Events
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct PrivatePluginWindowRoutingTests {
    private func withSession(_ check: (BrowserSession) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchPrivatePluginWindows-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        defer { for window in session.windows { session.windowWillClose(window) } }
        try check(session)
    }

    @Test(arguments: [false, true])
    func pluginSelectionsSkipPrivateWindowsWithStaleSpaceIDs(webExtension: Bool) throws {
        try withSession { session in
            let space = try #require(session.spaces.first)
            let regular = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id,
                                                         selectedTabID: nil, isSidebarVisible: true), kind: .main)
            let tab = session.openTab(url: URL(string: "https://example.org/regular"), in: space.id, select: false)
            _ = session.plugins(in: space.resolvedPersonaID)
            let privateWindow = session.makePrivateWindow()
            let privateTab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/private"), in: privateWindow))
            privateWindow.currentSpaceID = space.id

            if webExtension {
                session.webExtensionHost.activate(tab.webContents)
            } else {
                session.pluginBrowserHost.selectTab(tab.id, cause: BrowserEventCause(origin: .plugin(id: "test")))
            }

            #expect(regular.selectedTabID == tab.id)
            #expect(privateWindow.selectedTabID == privateTab.id)
            #expect(privateWindow.privateTabs.map(\.id) == [privateTab.id])
            #expect(tab.privateSessionID == nil && privateTab.isPrivate)
        }
    }

    @Test func aPluginCannotUseAPrivateWindowAsItsOnlyDestination() throws {
        try withSession { session in
            let space = try #require(session.spaces.first)
            let tab = session.openTab(url: URL(string: "https://example.org/regular"), in: space.id, select: false)
            let privateWindow = session.makePrivateWindow()
            let privateTab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/private"), in: privateWindow))
            privateWindow.currentSpaceID = space.id

            session.pluginBrowserHost.selectTab(tab.id, cause: BrowserEventCause(origin: .plugin(id: "test")))

            #expect(session.windows.count == 1)
            #expect(privateWindow.selectedTabID == privateTab.id)
            #expect(session.window(showing: tab) == nil)
        }
    }
    @Test func extensionWindowsShareOnlyTheirPrivateSessionAndCloseIndependently() throws {
        try withSession { session in
            let first = session.makePrivateWindow()
            let privateID = try #require(first.privateSessionID)
            let firstTab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/first"), in: first))
            var openedID: UUID?
            session.webExtensionHost.openWindow(with: [URL(string: "https://example.org/second")!, URL(string: "https://example.org/third")!], in: .webKit,
                                               persona: privateID, focused: false) { openedID = $0 }
            let second = try #require(session.windows.first { $0.id == openedID })
            #expect(second.privateSessionID == privateID && second !== first)
            #expect(first.privateTabs.map(\.id) == [firstTab.id] && second.privateTabs.count == 2)
            let secondTab = try #require(second.privateTabs.first)
            #expect(session.runtime(of: firstTab)?.context === session.runtime(of: secondTab)?.context)
            session.windowWillClose(second)
            #expect(session.hasPrivateSession(privateID) && session.tabs.contains { $0.id == firstTab.id })
            #expect(!session.tabs.contains { $0.id == secondTab.id })
            session.windowWillClose(first)
            #expect(!session.hasPrivateSession(privateID))
        }
    }

    @Test func privatePageActionsStayInTheTabsWindowWhenItsSessionHasSeveralWindows() throws {
        try withSession { session in
            let first = session.makePrivateWindow()
            let privateID = try #require(first.privateSessionID)
            let source = try #require(session.openPrivateTab(url: URL(string: "https://example.org/source"), in: first))
            let other = try #require(session.makeWindow(inPrivateSession: privateID))
            let otherTab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/other"), in: other))
            let background = try #require(session.openPrivateTab(url: URL(string: "https://example.org/background"), in: first, select: false))
            let host = BrowserAgentHost(session: session)
            host.showTab(background.id)
            #expect(first.selectedTabID == background.id && other.selectedTabID == otherTab.id)
            session.selectUnshownTab(source)
            #expect(first.selectedTabID == source.id && other.selectedTabID == otherTab.id)

            source.searchInNewTab?("private query")
            let search = try #require(first.selectedTab)
            #expect(search.id != source.id && search.privateWindowID == first.id)
            #expect(other.privateTabs.map(\.id) == [otherTab.id] && other.selectedTabID == otherTab.id)

            let popup = PageDouble(url: URL(string: "https://example.org/popup"))
            source.webContents(source.webContents, didCreateNewWebContents: popup, targetURL: popup.url, disposition: .newForegroundTab)
            let opened = try #require(session.tabs.first { $0.webContents === popup })
            #expect(opened.privateWindowID == first.id && first.selectedTabID == opened.id)
            #expect(other.selectedTabID == otherTab.id)
        }
    }

}
