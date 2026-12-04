// The sidebar tools on a real session (docs/agents.md, Tools ▸ Sidebar): an in-app session lists the user's tabs and folders without a card and can then read them, makes, fills, renames, and deletes folders, pins and moves tabs, and closes the user's tabs as its mode allows; Ask Before Acting asks once on each change's card; Read Only lists only.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@MainActor
@Suite struct AgentSidebarToolTests {
    @MainActor private struct Fixture {
        let directory: URL
        let session: BrowserSession
        let space: Space
        let host: BrowserAgentHost
        var tools: AgentToolHost

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let registry = EngineRegistry()
            registry.register(SessionTestEngine())
            session = try BrowserSession(testRegistry: registry, directory: directory)
            space = try #require(session.spaces.first)
            host = BrowserAgentHost(session: session)
            tools = AgentToolHost(host: host)
        }

        func agentSession(_ mode: AgentAccessLevel, origin: AgentSession.Origin = .app) -> AgentSession {
            AgentSession(title: "Tidy my tabs", personaID: space.resolvedPersonaID, spaceID: space.id, origin: origin, mode: mode,
                         model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: Array(AgentToolHost.sidebarToolNames))
        }

        func run(_ name: String, _ arguments: [String: AgentJSON] = [:], in agent: AgentSession) async -> AgentToolResult {
            await tools.run(AgentToolCall(name: name, arguments: arguments), in: agent, searchesHistory: false)
        }

        /// Runs the call and allows its sidebar card once it shows.
        func runAllowing(_ name: String, _ arguments: [String: AgentJSON] = [:], in agent: AgentSession) async throws -> AgentToolResult {
            let call = Task { await run(name, arguments, in: agent) }
            try await AgentSidebarToolTests.poll { !tools.approvals.pending.isEmpty }
            let card = try #require(tools.approvals.pending.first)
            #expect(card.kind == .organizeSidebar)
            #expect(await tools.approvals.answer(card.id, with: .allowForSession))
            return await call.value
        }
    }

    /// `open_tab` and `navigate` open an Arch internal page as the address bar does, over the window's page area, not as a link to another app.
    @Test func agentsOpenArchsInternalPagesAsTheAddressBarDoes() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let window = BrowserWindowModel(session: fixture.session, record: .init(id: UUID(), frame: nil, currentSpaceID: fixture.space.id,
                                                                                selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let agent = AgentSession(title: "Check the flags", personaID: fixture.space.resolvedPersonaID, spaceID: fixture.space.id, origin: .app, mode: .actInAgentTabs,
                                 model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: ["open_tab", "navigate"])
        let tabs = fixture.session.allTabs.count
        let opened = await fixture.run("open_tab", ["url": "flags:"], in: agent)
        #expect(opened.status == .ok && opened.text.contains("flags://"), "\(opened.text)")
        #expect(fixture.session.sidebarTarget().internalPage == .flags && fixture.session.allTabs.count == tabs)
        _ = window
        fixture.session.sidebarTarget().closeInternalPage()
        #expect(fixture.host.showInternalPage("https://flags.example/") == nil && fixture.session.sidebarTarget().internalPage == nil)
    }

    /// Ask Before Acting asks once on a card before an Arch page shows: Allow Once shows it, Deny shows nothing; Act in Agent Tabs shows it without a card; Read Only refuses it.
    @Test func archsInternalPagesFollowTheSessionsMode() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let window = BrowserWindowModel(session: fixture.session, record: .init(id: UUID(), frame: nil, currentSpaceID: fixture.space.id,
                                                                                selectedTabID: nil, isSidebarVisible: true), kind: .main)
        func agent(_ mode: AgentAccessLevel) -> AgentSession {
            AgentSession(title: "Check the flags", personaID: fixture.space.resolvedPersonaID, spaceID: fixture.space.id, origin: .app, mode: mode,
                         model: nil, effort: nil, scope: AgentSiteScope(), attachedTabIDs: [], tools: ["open_tab", "navigate"])
        }
        func shown() -> Bool { fixture.session.sidebarTarget().internalPage == .flags }
        func answered(_ answer: AgentApprovalAnswer) async throws -> AgentToolResult {
            let asking = agent(.askBeforeActing)
            let call = Task { await fixture.run("open_tab", ["url": "flags://"], in: asking) }
            try await AgentSidebarToolTests.poll { !fixture.tools.approvals.pending.isEmpty }
            let card = try #require(fixture.tools.approvals.pending.first)
            #expect(card.kind == .step && card.action == "Show flags:// in the front window")
            #expect(!shown())
            #expect(await fixture.tools.approvals.answer(card.id, with: answer))
            return await call.value
        }
        _ = window
        let denied = try await answered(.deny)
        #expect(denied.status != .ok && !shown(), "\(denied.text)")
        let allowed = try await answered(.allowOnce)
        #expect(allowed.status == .ok && shown(), "\(allowed.text)")
        fixture.session.sidebarTarget().closeInternalPage()

        let acting = await fixture.run("open_tab", ["url": "flags://"], in: agent(.actInAgentTabs))
        #expect(acting.status == .ok && shown() && fixture.tools.approvals.pending.isEmpty, "\(acting.text)")
        fixture.session.sidebarTarget().closeInternalPage()

        let refused = await fixture.run("open_tab", ["url": "flags://"], in: agent(.readOnly))
        #expect(refused.status == .refused && !shown() && fixture.tools.approvals.pending.isEmpty, "\(refused.text)")
    }

    @Test func aSessionOrganizesTheUsersTabsWithoutACard() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let docs = fixture.session.openTab(url: URL(string: "https://docs.example/a")!, in: fixture.space.id, select: false)
        let mail = fixture.session.openTab(url: URL(string: "https://mail.example/")!, in: fixture.space.id, select: false)
        let news = fixture.session.openTab(url: URL(string: "https://news.example/")!, in: fixture.space.id, select: false)
        let agent = fixture.agentSession(.actInAgentTabs)

        let listed = await fixture.run("list_sidebar", in: agent)
        // A session the user started in Arch shows no card.
        #expect(fixture.tools.approvals.pending.isEmpty)
        #expect(listed.status == .ok)
        let docsHandle = agent.handles.tabs.handle(for: docs.id), mailHandle = agent.handles.tabs.handle(for: mail.id), newsHandle = agent.handles.tabs.handle(for: news.id)
        #expect(listed.text.contains(docsHandle) && listed.text.contains("https://mail.example/"))
        // The listed tabs read as list_tabs with scope all lets them, never refused as another client's.
        #expect(agent.toolState.handles.listedUserTabIDs.isSuperset(of: [docs.id, mail.id, news.id]))
        #expect(await fixture.run("read_text", ["tab": .string(docsHandle)], in: agent).code != "P17")

        // Act in Agent Tabs changes the sidebar without asking.
        let spaceHandle = agent.handles.spaces.handle(for: fixture.space.id)
        let made = await fixture.run("create_folder", ["name": "Work", "space": .string(spaceHandle), "pinned": .bool(false)], in: agent)
        #expect(made.status == .ok)
        #expect(fixture.tools.approvals.pending.isEmpty)
        let folder = try #require(fixture.session.folders.first { $0.name == "Work" })
        #expect(!folder.isPinned)
        let folderHandle = agent.handles.folders.handle(for: folder.id)

        #expect(await fixture.run("move_tab", ["tab": .string(docsHandle), "folder": .string(folderHandle)], in: agent).status == .ok)
        #expect(await fixture.run("move_tab", ["tab": .string(mailHandle), "folder": .string(folderHandle)], in: agent).status == .ok)
        #expect(docs.folderID == folder.id && mail.folderID == folder.id)
        #expect(await fixture.run("move_tab", ["tab": .string(mailHandle), "before": .string(docsHandle)], in: agent).status == .ok)
        let inFolder = fixture.session.tabsInSidebarOrder.filter { $0.folderID == folder.id }.map(\.id)
        #expect(inFolder == [mail.id, docs.id])

        #expect(await fixture.run("move_tab", ["tab": .string(newsHandle), "pinned": .bool(true)], in: agent).status == .ok)
        #expect(news.isPinned && news.folderID == nil)

        #expect(await fixture.run("rename_folder", ["folder": .string(folderHandle), "name": "Work and mail"], in: agent).status == .ok)
        #expect(fixture.session.folders.first { $0.id == folder.id }?.name == "Work and mail")

        #expect(await fixture.run("delete_folder", ["folder": .string(folderHandle)], in: agent).status == .ok)
        #expect(!fixture.session.folders.contains { $0.id == folder.id })
        #expect(fixture.session.tabs.contains { $0.id == docs.id } && docs.folderID == nil)

        // Closing one of the user's tabs follows the mode: Read Only refuses it, Ask Before Acting asks on its card, and Act in Agent Tabs and Always Allow close it without asking.
        agent.setMode(.readOnly)
        #expect(await fixture.run("close_sidebar_tab", ["tab": .string(newsHandle)], in: agent).code == "readOnly")
        let tools = fixture.tools
        agent.setMode(.askBeforeActing)
        let denied = Task { await fixture.run("close_sidebar_tab", ["tab": .string(newsHandle)], in: agent) }
        try await AgentSidebarToolTests.poll { !tools.approvals.pending.isEmpty }
        let card = try #require(tools.approvals.pending.first)
        #expect(card.kind == .step && card.action.hasPrefix("Close \(newsHandle): "))
        #expect(await tools.approvals.answer(card.id, with: .deny))
        #expect(await denied.value.status == .denied)
        #expect(fixture.session.tabs.contains { $0.id == news.id })
        for mode in [AgentAccessLevel.actInAgentTabs, .alwaysAllow] {
            agent.setMode(mode)
            let closed = await fixture.run("close_sidebar_tab", ["tab": .string(newsHandle)], in: agent)
            // The tab is pinned, so it unloads its page and keeps its place, as when the user closes it.
            #expect(closed.status == .ok && closed.text.contains("unloaded its page") && tools.approvals.pending.isEmpty, "\(mode)")
        }
    }

    /// create_space takes a Persona by name among those the tab range reaches: the session's own when left out, another only with All Personas' Tabs.
    @Test func createSpaceTakesAPersonaInReach() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let work = fixture.session.addPersona(named: "Work")
        let agent = fixture.agentSession(.alwaysAllow)
        #expect(await fixture.run("create_space", ["name": "Mine"], in: agent).status == .ok)
        #expect(fixture.session.spaces.first { $0.name == "Mine" }?.resolvedPersonaID == fixture.space.resolvedPersonaID)
        let outside = await fixture.run("create_space", ["name": "Theirs", "persona": "Work"], in: agent)
        #expect(outside.code == "personaNotFound" && !fixture.session.spaces.contains { $0.name == "Theirs" })
        agent.setTabRange(.allPersonas)
        #expect(await fixture.run("create_space", ["name": "Theirs", "persona": "work"], in: agent).status == .ok)
        #expect(fixture.session.spaces.first { $0.name == "Theirs" }?.resolvedPersonaID == work.id)
    }

    /// Ask Before Acting asks once on each change's card, which names the step; Allow runs it, Deny changes nothing, and listing asks nothing.
    @Test func askBeforeActingAsksOnEachChange() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let docs = fixture.session.openTab(url: URL(string: "https://docs.example/")!, in: fixture.space.id, select: false)
        let agent = fixture.agentSession(.askBeforeActing)
        #expect(await fixture.run("list_sidebar", in: agent).status == .ok)
        #expect(fixture.tools.approvals.pending.isEmpty)
        let spaceHandle = agent.handles.spaces.handle(for: fixture.space.id)
        let tools = fixture.tools
        let allowed = Task { await fixture.run("create_folder", ["name": "Work", "space": .string(spaceHandle)], in: agent) }
        try await AgentSidebarToolTests.poll { !tools.approvals.pending.isEmpty }
        let card = try #require(tools.approvals.pending.first)
        #expect(card.kind == .step && card.action == "Make the folder \u{201C}Work\u{201D}" && card.offers.contains(.allowOnce))
        #expect(await tools.approvals.answer(card.id, with: .allowOnce))
        #expect(await allowed.value.status == .ok)
        #expect(fixture.session.folders.contains { $0.name == "Work" })
        // The next change asks again; a denial leaves the tab unpinned.
        let denied = Task { await fixture.run("move_tab", ["tab": .string(agent.handles.tabs.handle(for: docs.id)), "pinned": .bool(true)], in: agent) }
        try await AgentSidebarToolTests.poll { !tools.approvals.pending.isEmpty }
        #expect(await tools.approvals.answer(try #require(tools.approvals.pending.first).id, with: .deny))
        #expect(await denied.value.status == .denied)
        #expect(!docs.isPinned)
    }

    @Test func aSessionManagesSpacesFavoritesAndTabs() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let docs = fixture.session.openTab(url: URL(string: "https://docs.example/")!, in: fixture.space.id, select: false)
        let mail = fixture.session.openTab(url: URL(string: "https://mail.example/")!, in: fixture.space.id, select: false)
        let agent = fixture.agentSession(.alwaysAllow)
        #expect(await fixture.run("list_sidebar", in: agent).status == .ok)
        let docsHandle = agent.handles.tabs.handle(for: docs.id), mailHandle = agent.handles.tabs.handle(for: mail.id)

        let made = await fixture.run("create_space", ["name": "Research"], in: agent)
        #expect(made.status == .ok)
        let research = try #require(fixture.session.spaces.first { $0.name == "Research" })
        let researchHandle = agent.handles.spaces.handle(for: research.id)
        #expect(await fixture.run("rename_space", ["space": .string(researchHandle), "name": "Reading"], in: agent).status == .ok)
        #expect(fixture.session.spaces.first { $0.id == research.id }?.name == "Reading")
        #expect(await fixture.run("move_tab", ["tab": .string(docsHandle), "space": .string(researchHandle)], in: agent).status == .ok)
        #expect(docs.spaceID == research.id)
        #expect(await fixture.run("delete_space", ["space": .string(researchHandle)], in: agent).status == .ok)
        #expect(!fixture.session.spaces.contains { $0.id == research.id })
        #expect(docs.spaceID == fixture.space.id)

        #expect(await fixture.run("split_view", ["tabs": .array([.string(docsHandle), .string(mailHandle)])], in: agent).status == .ok)
        #expect(fixture.session.splitTabIDs[fixture.space.id] == [docs.id, mail.id])
        let spaceHandle = agent.handles.spaces.handle(for: fixture.space.id)
        #expect(await fixture.run("end_split_view", ["space": .string(spaceHandle)], in: agent).status == .ok)
        #expect(fixture.session.splitTabIDs[fixture.space.id] == nil)

        let favored = await fixture.run("add_favorite", ["tab": .string(mailHandle)], in: agent)
        #expect(favored.status == .ok)
        let favorite = try #require(fixture.session.favorites.first { $0.url.host == "mail.example" })
        #expect(await fixture.run("remove_favorite", ["favorite": .string(agent.handles.favorites.handle(for: favorite.id))], in: agent).status == .ok)
        #expect(!fixture.session.favorites.contains { $0.id == favorite.id })

        // The user closes the tab; the session reopens it.
        #expect(fixture.session.closeTab(docs))
        let reopened = await fixture.run("reopen_closed_tab", in: agent)
        #expect(reopened.status == .ok)
        #expect(fixture.session.tabs.contains { $0.url?.host == "docs.example" })
        #expect(fixture.tools.approvals.pending.isEmpty)
    }

    @Test func aSessionKeepsTheTabsItOpenedInTheUsersFolders() async throws {
        var fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        fixture.tools.loadWait = 0.1
        let agent = fixture.agentSession(.actInAgentTabs)
        // An address the session has not seen asks once; allow it.
        let tools = fixture.tools
        let call = Task { await fixture.run("open_tab", ["url": "https://docs.example/guide"], in: agent) }
        try await AgentSidebarToolTests.poll { !tools.approvals.pending.isEmpty || !fixture.session.tabs.filter { $0.agentOwnerID == agent.id }.isEmpty }
        if let card = tools.approvals.pending.first { _ = await tools.approvals.answer(card.id, with: .allowOnce) }
        let opened = await call.value
        #expect(opened.status == .ok)
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let id = try #require(agent.handles.tabs.id(for: handle))
        let tab = try #require(fixture.session.tabs.first { $0.id == id })
        #expect(tab.agentOwnerID == agent.id)
        let spaceHandle = agent.handles.spaces.handle(for: fixture.space.id)
        #expect(await fixture.run("create_folder", ["name": "Guides", "space": .string(spaceHandle), "pinned": .bool(false)], in: agent).status == .ok)
        let folder = try #require(fixture.session.folders.first { $0.name == "Guides" })
        #expect(await fixture.run("move_tab", ["tab": .string(handle), "folder": .string(agent.handles.folders.handle(for: folder.id))], in: agent).status == .ok)
        #expect(tab.folderID == folder.id)
        #expect(tab.agentOwnerID == nil)
    }

    @Test func readOnlyListsButChangesNothing() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let tab = fixture.session.openTab(url: URL(string: "https://docs.example/")!, in: fixture.space.id, select: false)
        let agent = fixture.agentSession(.readOnly)
        #expect(await fixture.run("list_sidebar", in: agent).status == .ok)
        let moved = await fixture.run("move_tab", ["tab": .string(agent.handles.tabs.handle(for: tab.id)), "pinned": .bool(true)], in: agent)
        #expect(moved.status == .refused)
        #expect(!tab.isPinned)
    }

    /// A session an outside client started in Ask Before Acting asks once, and a denial changes nothing; in the other levels it asks nothing.
    @Test func aDeniedCardChangesNothing() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = fixture.session.openTab(url: URL(string: "https://docs.example/")!, in: fixture.space.id, select: false)
        let acting = fixture.agentSession(.actInAgentTabs, origin: .outsideClient(grantID: UUID(), clientName: "agent", deniesApprovals: false))
        #expect(await fixture.run("list_sidebar", in: acting).status == .ok && fixture.tools.approvals.pending.isEmpty)
        let agent = fixture.agentSession(.askBeforeActing, origin: .outsideClient(grantID: UUID(), clientName: "agent", deniesApprovals: false))
        let call = Task { await fixture.run("list_sidebar", in: agent) }
        try await AgentSidebarToolTests.poll { !fixture.tools.approvals.pending.isEmpty }
        #expect(await fixture.tools.approvals.answer(try #require(fixture.tools.approvals.pending.first).id, with: .deny))
        #expect(await call.value.status == .denied)
        #expect(!agent.toolState.handles.organizesSidebar)
    }

    /// Waits up to two seconds for `condition`.
    private static func poll(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The condition did not hold in time.")
    }
}
