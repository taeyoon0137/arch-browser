// Private pages never enter a Persona's plugins, extensions, hooks, or tabs for agents; a private window the user opened reaches them only through its own session's ID, which its copy of the plugins the user allows there, its extensions' runtime, and the hooks that run on its events use. An agent's private window reaches none. The page reader and page questions read them within their window.
// An agent-created private page is listed only for its opener, without a space or Persona record. A private window's own tabs reach agents only through its private session's ID, which a task started in that window runs in.
import Agent
import ARCHEngine
import Events
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct PrivateAgentTests {
    private func withSession(_ check: (BrowserSession) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchPrivateAgentTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        defer { for window in session.windows { session.windowWillClose(window) } }
        try await check(session)
    }

    @Test func userPrivatePagesStayOutOfEveryHostButTheirPrivateSession() async throws {
        try await withSession { session in
            let host = BrowserAgentHost(session: session)
            let window = session.makePrivateWindow()
            let tab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/private"), in: window))
            // No Persona's tabs include it; only the window's private session, which stands in for a Persona there, does.
            #expect(host.userTabs(in: Persona.defaultID).isEmpty)
            #expect(tab.personaID == window.privateSessionID && host.hasPrivateSession(tab.personaID))
            #expect(host.userTabs(in: tab.personaID).map(\.id) == [tab.id])
            #expect(host.tabs(withIDs: [tab.id]).first?.isPrivate == true)
            #expect(host.agentTabs(of: UUID()).isEmpty)
            #expect(!host.personas.contains { $0.id == tab.personaID })
            #expect(host.spaces(in: tab.personaID).isEmpty)
            // Trusted input stays with agent tabs.
            #expect(host.trustedInput(of: tab.id) == nil)

            // A Persona's hooks and plugins list none of the window's tabs; the window's own session lists them for its hooks' runs and its copy of the plugins.
            let hooks = BrowserHookHost(session: session)
            #expect(hooks.tabs(inPersona: Persona.defaultID).allSatisfy { $0.id != tab.id })
            #expect(hooks.tabs(inPersona: tab.personaID).map(\.id) == [tab.id])
            #expect(hooks.tab(tab.id)?.personaID == tab.personaID)
            let plugins = session.pluginBrowserHost
            #expect(plugins.tabs(in: Persona.defaultID).allSatisfy { $0.id != tab.id })
            #expect(plugins.tabs(in: tab.personaID).map(\.id) == [tab.id])
            #expect(plugins.selectedTab(in: Persona.defaultID) == nil)
            #expect(!plugins.setPinned(true, tab: tab.id, cause: BrowserEventCause(origin: .plugin(id: "test"))))
            // The window's copy of the plugins joins its tabs.
            #expect(tab.receivePageScriptMessage != nil && tab.addPluginMenuItems != nil)
            #expect(session.plugins(in: tab.personaID).isPrivateWindowCopy)
            // Ask About Selection works in a private window, as the page reader does.
            #expect(tab.askAboutSelection != nil)
        }
    }

    @Test func eachAgentListsOnlyItsOwnPrivatePages() async throws {
        try await withSession { session in
            let host = BrowserAgentHost(session: session)
            let owner = UUID(), otherOwner = UUID()
            let first = session.makePrivateWindow(ownerID: owner)
            let second = session.makePrivateWindow(ownerID: otherOwner)
            let firstTab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/first"), in: first, ownerID: owner))
            let secondTab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/second"), in: second, ownerID: otherOwner))
            let mine = try #require(host.agentTabs(of: owner).first)
            #expect(mine.id == firstTab.id && mine.isPrivate && mine.spaceID == nil && mine.agentOwnerID == owner)
            #expect(host.agentTabs(of: owner).count == 1)
            #expect(host.agentTabs(of: otherOwner).map(\.id) == [secondTab.id])
            #expect(host.userTabs(in: firstTab.personaID).isEmpty && !host.hasPrivateSession(firstTab.personaID))
            #expect(session.pluginBrowserHost.tabs(in: firstTab.personaID).map(\.id) == [firstTab.id])
            #expect(BrowserHookHost(session: session).tab(firstTab.id)?.id == firstTab.id)
            #expect(session.plugins(in: firstTab.personaID).plugins.isEmpty)
            #expect(session.pluginBrowserHost.webContents(forTab: firstTab.id) === firstTab.webContents)
            #expect(session.pluginBrowserHost.webContents(forTab: secondTab.id) === secondTab.webContents)
            #expect(firstTab.receivePageScriptMessage != nil && secondTab.receivePageScriptMessage != nil)
        }
    }

    @Test func thePrivateExtensionsHostRoutesWithinTheAgentsPrivateSession() async throws {
        try await withSession { session in
            let regular = session.openTab(url: URL(string: "https://example.org/regular"), select: false)
            _ = session.plugins(in: regular.personaID)
            let extensions = session.webExtensionHost
            #expect(extensions.webContents(ofTab: regular.id) === regular.webContents)
            let owner = UUID()
            let window = session.makePrivateWindow(ownerID: owner)
            let first = try #require(session.openPrivateTab(url: URL(string: "https://example.org/private-first"), in: window, ownerID: owner))
            let selected = try #require(session.openPrivateTab(url: URL(string: "https://example.org/private-selected"), in: window, ownerID: owner))
            #expect(extensions.webContents(ofTab: first.id) === first.webContents)
            #expect(extensions.webContents(ofTab: selected.id) === selected.webContents)
            extensions.activate(first.webContents)
            #expect(window.selectedTabID == first.id)
            extensions.close(first.webContents)
            #expect(!window.privateTabs.contains { $0.id == first.id })
            #expect(window.selectedTabID == selected.id)
        }
    }

    @Test func aPrivateWindowsTaskOpensItsAgentTabsInThatPrivateSession() async throws {
        try await withSession { session in
            let host = BrowserAgentHost(session: session)
            let window = session.makePrivateWindow()
            let user = try #require(session.openPrivateTab(url: URL(string: "https://example.org/private"), in: window))
            let privateID = try #require(window.privateSessionID)
            let owner = UUID()
            let tabOwner = AgentTabOwner(id: owner, spaceID: privateID, folderName: "Task", privateSessionID: privateID)
            let address = try #require(URL(string: "https://example.org/agent"))
            let opened = try #require(host.openAgentTab(at: address, engine: nil, for: tabOwner))
            let tab = try #require(session.tabs.first { $0.id == opened.id })
            // The same window and storage as the user's private tabs, owned by the task, selecting nothing.
            #expect(tab.privateSessionID == privateID && tab.agentOwnerID == owner && opened.isPrivate && opened.spaceID == nil)
            #expect(session.runtime(of: tab)?.context === session.runtime(of: user)?.context)
            #expect(session.windows.filter(\.isPrivate).count == 1 && window.selectedTabID == user.id)
            #expect(window.privateTabs.map(\.id) == [user.id, tab.id])
            #expect(host.agentTabs(of: owner).map(\.id) == [tab.id])
            #expect(host.userTabs(in: privateID).map(\.id) == [user.id])
            #expect(host.userTabs(in: Persona.defaultID).allSatisfy { !$0.isPrivate })

            session.windowWillClose(window)
            #expect(!host.hasPrivateSession(privateID) && session.allTabs.allSatisfy { !$0.isPrivate })
            #expect(host.openAgentTab(at: address, engine: nil, for: tabOwner) == nil)
        }
    }

    @Test func aPrivateWindowsAgentPanelStartsTasksInItsPrivateSession() async throws {
        try await withSession { session in
            let window = session.makePrivateWindow()
            let tab = try #require(session.openPrivateTab(url: URL(string: "https://example.org/private"), in: window))
            let privateID = try #require(window.privateSessionID)
            let context = window.agentComposerContext(text: "Compare prices")
            #expect(context.privateSessionID == privateID && context.personaID == privateID && context.spaceID == privateID)
            #expect(context.place == AgentService.privateWindowPlace && context.tab?.id == tab.id)
            #expect(context.sessionStart(task: "Compare prices", mode: .readOnly, allowsAI: { _ in true }).privateSessionID == privateID)

            window.showAgentComposer(text: "Compare prices")
            guard case .composer(let shown)? = window.agentPanel else {
                Issue.record("The private window shows no composer.")
                return
            }
            #expect(shown.privateSessionID == privateID)
            #expect(!shown.attachesTab && shown.tab?.id == tab.id && shown.tab?.documentID == tab.documentID)
            // A Persona's space starts no private task.
            let space = try #require(session.spaces.first)
            #expect(BrowserWindowModel.agentComposerContext(in: space, personas: session.personas, selectedTab: nil, isPageCovered: false, text: "").privateSessionID == nil)
        }
    }
}
