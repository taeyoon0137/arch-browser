// The app tools of an in-app session (docs/agents.md, Tools ▸ Arch's state), through a fake host: the lists read in every mode, each change follows the mode alone (Read Only refuses, Ask Before Acting asks once on the card, the other modes act), and the tab range limits the Personas, spaces, and windows a call reaches.
import AgentControl
import Foundation
import Testing
@testable import Agent

/// What the fake host's app side holds and was asked to do.
@MainActor final class FakeAppStore {
    var windows: [AgentWindowInfo] = []
    var commands: [AgentAppCommand] = []
    var result = AgentAppResult.done
    var tabPersonas: [UUID: UUID] = [:]
    var commandsByPersona: [UUID: [AgentPluginCommandInfo]] = [:]
    var clipboard = AgentClipboard(text: nil)
}

extension FakeHost: AgentAppHost {
    static var appStore = FakeAppStore()

    func appWindows() -> [AgentWindowInfo] { Self.appStore.windows }
    func spaceDetails(inPersona personaID: UUID) -> [AgentSpaceDetail] {
        spaces(in: personaID).map { AgentSpaceDetail(id: $0.id, name: $0.name, tint: "blue", icon: "circle", home: nil) }
    }
    func remoteTabsState() -> String { "syncOff" }
    func remoteTabGroups(inSpace spaceID: UUID) -> [AgentRemoteTabGroupInfo] { [] }
    func pluginCommands(inPersona personaID: UUID) -> [AgentPluginCommandInfo] { Self.appStore.commandsByPersona[personaID] ?? [] }
    func personaID(ofTab id: UUID) -> UUID? { Self.appStore.tabPersonas[id] }
    func clipboard() -> AgentClipboard { Self.appStore.clipboard }
    func perform(_ command: AgentAppCommand) async -> AgentAppResult {
        Self.appStore.commands.append(command)
        return Self.appStore.result
    }
}

@MainActor @Suite(.serialized) struct AppToolTests {
    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Tidy Arch", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    static func rows(_ result: AgentToolResult, _ key: String) -> [AgentJSON] {
        if case .array(let rows)? = result.structured?[key] { return rows }
        return []
    }

    @Test func appToolsFollowTheSessionsModeAndRange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeAppStore()
        FakeHost.appStore = store
        let defaultSpace = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let workSpace = try #require(harness.host.spaces(in: FakeHost.workPersona.id).first)
        store.windows = [AgentWindowInfo(id: UUID(), kind: "main", personaID: FakeHost.defaultPersona.id, spaceID: defaultSpace.id, selectedTabID: nil, isSidebarVisible: true),
                         AgentWindowInfo(id: UUID(), kind: "main", personaID: FakeHost.workPersona.id, spaceID: workSpace.id, selectedTabID: nil, isSidebarVisible: true)]
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        // Read Only lists and changes nothing.
        let personas = await call(tools, "list_personas")
        #expect(personas.status == .ok && personas.text.contains("Default") && !personas.text.contains("Work"))
        let windows = await call(tools, "list_windows")
        #expect(windows.status == .ok && Self.rows(windows, "windows").count == 1)
        #expect(await call(tools, "rename_persona", ["persona": "Default", "name": "Home"]).status != .ok && store.commands.isEmpty)

        // Act in Agent Tabs changes at once without a card.
        session.setMode(.actInAgentTabs)
        let renamed = await call(tools, "rename_persona", ["persona": "Default", "name": "Home"])
        #expect(renamed.status == .ok && store.commands == [.renamePersona(FakeHost.defaultPersona.id, "Home")] && service.approvals.pending.isEmpty)
        let window = try #require(Self.rows(windows, "windows").first?["window"]?.stringValue)
        #expect(await call(tools, "set_sidebar_shown", ["window": .string(window), "shown": false]).status == .ok)
        #expect(store.commands.last == .setSidebarShown(store.windows[0].id, false))

        // A Persona and private windows need a range that reaches every Persona.
        #expect(await call(tools, "create_persona", ["name": "Travel"]).code == AgentRule.p17.rawValue)
        #expect(await call(tools, "rename_persona", ["persona": "Work", "name": "Office"]).code == "personaNotFound")

        // Ask Before Acting asks once on the card; Allow runs it.
        session.setMode(.askBeforeActing)
        let count = store.commands.count
        let asking = Task { await call(tools, "rename_persona", ["persona": "Default", "name": "Main"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Rename the Persona \u{201C}Default\u{201D} to \u{201C}Main\u{201D}" && store.commands.count == count)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && store.commands.last == .renamePersona(FakeHost.defaultPersona.id, "Main"))

        // All Personas reaches the other Persona, its window, and making a Persona.
        session.setMode(.alwaysAllow)
        session.setTabRange(.allPersonas)
        #expect(Self.rows(await call(tools, "list_windows"), "windows").count == 2)
        #expect(await call(tools, "rename_persona", ["persona": "Work", "name": "Office"]).status == .ok)
        store.result = AgentAppResult(personaID: FakeHost.workPersona.id)
        let made = await call(tools, "create_persona", ["name": "Travel"])
        #expect(made.status == .ok && store.commands.last == .createPersona("Travel") && made.structured?["persona"] == "Work")
        #expect(service.approvals.pending.isEmpty)
    }

    /// A tab without a space, as a grid pinned tab, runs the plugins of the Persona the browser keeps it in, not the session's.
    @Test func aPluginCommandOnATabRunsWithTheTabsOwnPersona() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeAppStore()
        FakeHost.appStore = store
        let work = FakeHost.workPersona.id
        let tab = AgentTabInfo(id: UUID(), spaceID: nil, title: "Board", url: URL(string: "https://work.example/")!, isLoading: false, engine: .webKit)
        harness.host.tabs.append(tab)
        harness.host.userTabIDs.insert(tab.id)
        harness.host.userTabPersonas[tab.id] = work
        store.tabPersonas[tab.id] = work
        store.commandsByPersona[work] = [AgentPluginCommandInfo(plugin: "org.example.notes", pluginName: "Notes", command: "clip", title: "Clip", takesArgument: false, places: ["tab_menu"])]
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        session.setTabRange(.allPersonas)
        #expect(await call(tools, "list_tabs", ["scope": "all"]).status == .ok)
        let handle = session.handles.tabs.handle(for: tab.id)
        let ran = await call(tools, "run_plugin_command", ["plugin": "org.example.notes", "command": "clip", "tab": .string(handle)])
        #expect(ran.status == .ok)
        #expect(store.commands.last == .runPluginCommand(plugin: "org.example.notes", command: "clip", personaID: work, tab: tab.id, spaceID: nil, argument: nil))
    }

    /// print_page prints without the panel to a printer, with copies, or into a PDF file, and takes one or the other; page_command's print prints the same way.
    @Test func printPagePrintsWithoutThePanel() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeAppStore()
        FakeHost.appStore = store
        let space = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Invoice", url: URL(string: "https://shop.example/invoice")!, isLoading: false, engine: .chromium)
        harness.host.tabs.append(tab)
        harness.host.userTabIDs.insert(tab.id)
        store.tabPersonas[tab.id] = FakeHost.defaultPersona.id
        let (session, tools) = try await start(service, harness, mode: .actInAgentTabs)
        #expect(await call(tools, "list_tabs", ["scope": "all"]).status == .ok)
        let handle = AgentJSON.string(session.handles.tabs.handle(for: tab.id))

        let printed = await call(tools, "print_page", ["tab": handle, "printer": "Office", "copies": 2])
        #expect(printed.status == .ok && store.commands.last == .printPage(tab.id, printer: "Office", copies: 2, pdf: nil) && service.approvals.pending.isEmpty)
        #expect(await call(tools, "print_page", ["tab": handle]).status == .ok)
        #expect(store.commands.last == .printPage(tab.id, printer: nil, copies: nil, pdf: nil))
        let pdf = await call(tools, "print_page", ["tab": handle, "pdf": "~/Downloads/Invoice.pdf"])
        let file = URL(fileURLWithPath: ("~/Downloads/Invoice.pdf" as NSString).expandingTildeInPath).standardizedFileURL
        #expect(pdf.status == .ok && store.commands.last == .printPage(tab.id, printer: nil, copies: nil, pdf: file))
        #expect(await call(tools, "print_page", ["tab": handle, "pdf": "/tmp/a.pdf", "printer": "Office"]).code == "invalidArguments")
        #expect(await call(tools, "print_page", ["tab": handle, "pdf": "relative.pdf"]).code == "invalidArguments")
        #expect(await call(tools, "page_command", ["tab": handle, "command": "print"]).status == .ok && store.commands.last == .page(tab.id, .print, zoomPercent: nil))

        // Read Only does not print.
        session.setMode(.readOnly)
        let count = store.commands.count
        #expect(await call(tools, "print_page", ["tab": handle]).status != .ok && store.commands.count == count)
    }

    /// read_clipboard reads in every mode; write_clipboard follows the mode: Read Only refuses, Ask Before Acting asks once on the card, and the acting modes write.
    @Test func theClipboardToolsFollowTheMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeAppStore()
        FakeHost.appStore = store
        store.clipboard = AgentClipboard(text: "Order 1234", html: "<b>Order 1234</b>", url: URL(string: "https://shop.example/orders/1234"))
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        let read = await call(tools, "read_clipboard")
        #expect(read.status == .ok && read.text.contains("Order 1234") && read.structured?["html"] == "<b>Order 1234</b>" && read.structured?["url"] == "https://shop.example/orders/1234")
        #expect(await call(tools, "write_clipboard", ["text": "Hello"]).status != .ok && store.commands.isEmpty)
        store.clipboard = AgentClipboard(text: nil)
        #expect(await call(tools, "read_clipboard").text.contains("holds no text"))

        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "write_clipboard", ["text": "Hello", "url": "https://example.com/"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Copy \u{201C}Hello\u{201D} to the clipboard" && store.commands.isEmpty)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && store.commands.last == .writeClipboard(AgentClipboard(text: "Hello", url: URL(string: "https://example.com/"))))

        session.setMode(.alwaysAllow)
        #expect(await call(tools, "write_clipboard", ["text": "Rich", "html": "<i>Rich</i>"]).status == .ok)
        #expect(store.commands.last == .writeClipboard(AgentClipboard(text: "Rich", html: "<i>Rich</i>")) && service.approvals.pending.isEmpty)
        #expect(await call(tools, "write_clipboard", ["text": "x", "url": "not an address"]).code == "invalidArguments")
    }

    @Test func theCatalogClassesTheAppTools() {
        let reads: Set<String> = ["list_windows", "list_personas", "list_remote_tabs", "list_plugin_commands", "read_clipboard"]
        let destructive: Set<String> = ["close_window", "delete_persona", "merge_persona", "merge_space", "delete_pinned_tab", "close_other_tabs"]
        let names = AgentToolCatalog.appTools.map(\.name)
        #expect(Set(names).count == names.count)
        // The sidebar tools stay the only ones for what they do.
        #expect(Set(names).isDisjoint(with: ["list_sidebar", "move_tab", "create_folder", "create_space", "show_tab", "reopen_closed_tab", "split_view", "set_tab_engine", "control_media", "set_appearance"]))
        for tool in AgentToolCatalog.appTools {
            if reads.contains(tool.name) {
                #expect(tool.toolClass == .reads && tool.traits.isEmpty, "\(tool.name)")
            } else {
                #expect(tool.toolClass == .interacts && tool.traits.contains(.waitsForUser), "\(tool.name)")
                #expect(tool.traits.contains(.destructive) == destructive.contains(tool.name), "\(tool.name)")
            }
            #expect(AgentToolHost.servedTools.contains(tool.name))
        }
        let readOnly = Set(AgentToolHost.sessionTools(for: .readOnly, scopes: AgentGrantScopes()).map(\.name))
        #expect(reads.isSubset(of: readOnly) && readOnly.isDisjoint(with: Set(names).subtracting(reads)))
    }
}
