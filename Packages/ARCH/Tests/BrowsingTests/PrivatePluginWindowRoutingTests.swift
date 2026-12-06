// Plugin and extension selections never use a private window's stale regular-space identity.
import Agent
import AppKit
import ARCHEngine
import Events
import Foundation
import Plugins
import Testing
@testable import Browsing

@MainActor @Suite struct PrivatePluginWindowRoutingTests {
    private func withSession(_ check: (BrowserSession) throws -> Void) throws {
        // The extension host's window calls read `NSApp`, which is nil until something makes the shared application, as when this suite runs alone.
        _ = NSApplication.shared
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
    /// The plugin tools find a private window's tab and use its private session's plugins and extension runtime, not its Persona's; a regular tab uses its Persona's, and a closed tab none.
    @Test func thePluginToolsUseAPrivateTabsOwnSession() throws {
        try withSession { session in
            let host = BrowserAgentHost(session: session)
            let space = try #require(session.spaces.first)
            let persona = space.resolvedPersonaID
            let tab = session.openTab(url: URL(string: "https://example.org/regular"), in: space.id, select: false)
            let privateWindow = session.makePrivateWindow()
            let privateID = try #require(privateWindow.privateSessionID)
            let privateTab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/private"), in: privateWindow))
            #expect(privateWindow.privateTabs.contains { $0.id == privateTab.id })
            #expect(host.pluginOwnerID(ofTab: tab.id) == persona)
            #expect(host.pluginOwnerID(ofTab: privateTab.id) == privateID)
            #expect(host.pluginOwnerID(ofTab: UUID()) == nil)
            // The private session's ID names its copy of the Persona's plugins, which the tools list and change.
            #expect(host.installedPlugins(inPersona: privateID).map(\.id) == host.installedPlugins(inPersona: persona).map(\.id))
            #expect(session.plugins(in: privateID) !== session.plugins(in: persona))
            #expect(session.webExtensions(in: privateID) != nil && session.webExtensions(in: privateID) !== session.webExtensions(in: persona))
            // No extension of that id is in the private copy, so the tab's engine runs none and the tool says so.
            if case .success = host.allowExtensionOnSite("org.example.none", tab: privateTab.id) { Issue.record("An extension that is not installed was reported as allowed.") }
            if case .success = host.runExtensionAction("org.example.none", tab: privateTab.id) { Issue.record("An extension that is not installed was reported as run.") }
            // After its window closes, the private session and its tab are gone.
            session.windowWillClose(privateWindow)
            #expect(host.pluginOwnerID(ofTab: privateTab.id) == nil && host.installedPlugins(inPersona: privateID).isEmpty)
        }
    }

    /// A web extension runs in the private tabs of the engines it runs on whose in-memory profile runs extensions, WebKit's and Chromium's, and Arch's own plugins in both engines' private tabs.
    @Test func privateWindowEnginesFollowEachEnginesPrivateExtensionRuntime() {
        #expect(BrowserSession.privateExtensionEngineKinds == [.webKit, .chromium])
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [.webKit, .chromium], answeredBy: [.webKit, .chromium], runtimes: [.webKit, .chromium]) == ["webKit", "chromium"])
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [.chromium], answeredBy: [.webKit, .chromium], runtimes: [.webKit, .chromium]) == ["chromium"])
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [.webKit], answeredBy: [.webKit, .chromium], runtimes: [.webKit, .chromium]) == ["webKit"])
        // Before any engine answered whether it runs the package, the engines are not known, not none.
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [], answeredBy: [], runtimes: [.webKit, .chromium]) == nil)
        // One engine's answer names the engines that run it so far.
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [.chromium], answeredBy: [.chromium], runtimes: [.webKit, .chromium]) == ["chromium"])
        // Without WebKit's extension runtime, as before macOS 15.4 or when WebKit did not start, Chromium's private tabs still run it.
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [.chromium], answeredBy: [.chromium], runtimes: [.chromium]) == ["chromium"])
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [], answeredBy: [], runtimes: []) == [])
        // A manifest that sets incognito to not_allowed keeps it out of Chromium's private tabs, which Chromium follows.
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [.webKit, .chromium], answeredBy: [.webKit, .chromium], runtimes: [.webKit, .chromium], refusedOnChromium: true) == ["webKit"])
        #expect(BrowserAgentHost.privateWindowEngines(of: .webExtension, runningOn: [.chromium], answeredBy: [.chromium], runtimes: [.chromium], refusedOnChromium: true) == [])
        #expect(BrowserAgentHost.privateWindowEngines(of: .script, runningOn: [], answeredBy: [], runtimes: []) == ["webKit", "chromium"])
        #expect(BrowserAgentHost.privateWindowEngines(of: .builtIn, runningOn: [], answeredBy: [], runtimes: []) == ["webKit", "chromium"])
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
