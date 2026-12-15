// An in-app session's calls on the tool host's grant path (docs/agents.md, Site scope and navigation; Approval interface), through a fake host and the session's `AgentSessionTools`: the mode's tools; rule P13 at `open_tab`, `navigate`, and the redirect hops of a written address, at most three a call, only in Ask Before Acting (the other modes open such addresses without a card), with a sensitive card that shows the full address with its unseen parts marked and whose Allow adds the address to the scope and is the activity entry's decision; hops checked per navigation, not per call: a popup is none, a hop once no call waits is refused with an event, and a commit ends the checks; the cards of one call ending at its deadline; agent tabs in the session's own folder, with no count of them after a card; a call held while the user has taken the session over until Hand Back, and no card from a call running then; Take Over on a card pausing the session; no count of calls stopping a message; each call a step and an activity entry; a call waiting on a card withdrawn as denied, with nothing run, when its task is cancelled, at Stop All Agents, and at Deny and Stop; a dragged-out tab refused under P17; and the verified client's name, Touch ID, and `--deny-approvals` for a session an outside client started.
import AgentControl
import ARCHEngine
import AI
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct SessionToolTests {
    nonisolated static let model = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")
    nonisolated static let readOnlyTools = ["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot",
                                            "scroll", "hover", "read_cookies", "list_files", "read_file", "watch_tab", "list_watches", "unwatch", "list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "wait_for", "list_downloads", "ask_user", "hand_to_user", "guide", "list_sidebar"] + AreaTools.readOnly + ["propose_hook"]
    nonisolated static let askingTools = ["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot",
                                          "click", "type", "press", "select_option", "scroll", "hover", "drag", "run_script", "read_cookies", "choose_files", "answer_sign_in", "answer_dialog", "set_cookie", "delete_cookies", "list_files", "read_file", "write_file", "run_command", "install_plugin", "watch_tab", "list_watches", "unwatch", "list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "wait_for", "list_downloads", "ask_user", "request_approval", "hand_to_user", "guide", "list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab", "create_space", "rename_space", "delete_space", "show_space", "add_favorite", "remove_favorite", "move_favorite", "show_tab", "reopen_closed_tab", "split_view", "end_split_view", "set_tab_engine", "control_media", "set_appearance"] + AreaTools.acting + ["propose_hook", "rename_tab"]

    /// The user's tab at `https://docs.example/guide`, which a session attaches, so that docs.example is in its scope and that address is seen.
    private func userTab(_ harness: Harness) throws -> AgentTabInfo {
        let space = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Guide", url: URL(string: "https://docs.example/guide"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(tab)
        harness.host.userTabIDs.insert(tab.id)
        return tab
    }

    /// A session on the fake CLI whose model gave its first output, so that its calls run, and its tools as an HTTP session's loop runs them.
    private func start(_ service: AgentService, _ harness: Harness, task: String = "Read this", attaching tabs: [UUID] = [], mode: AgentAccessLevel,
                       origin: AgentSession.Origin = .app, viewing viewedTabID: (() -> UUID?)? = nil) async throws -> (AgentSession, FakeRunner, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        var start = AgentService.SessionStart(task: task, personaID: persona, spaceID: space.id, attachedTabIDs: tabs, mode: mode, model: nil, effort: nil)
        start.origin = origin
        start.viewedTabID = viewedTabID
        let session = try service.startSession(start)
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(Self.model))
        try await waitUntil { session.model != nil }
        return (session, runner, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    /// The card the session waits on, once it opens.
    private func waitingCard(_ service: AgentService, of session: AgentSession) async throws -> AgentApproval {
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        return try #require(service.approvals.pending.first { $0.ownerID == session.id })
    }

    /// run_command: a command runs in zsh in the folder, with its exit status and output, stops at its time limit, reaches Arch's data folder as the mode allows, asks on a card that shows it in Ask Before Acting, and is refused in Read Only.
    @Test func runCommandFollowsTheSessionsMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arch-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (session, _, tools) = try await start(service, harness, mode: .actInAgentTabs)
        let ran = await call(tools, "run_command", ["command": "echo hello && pwd", "folder": .string(folder.path)])
        #expect(ran.status == .ok && ran.structured?["exitStatus"] == 0)
        #expect(ran.text.contains("hello") && ran.text.contains(folder.standardizedFileURL.resolvingSymlinksInPath().lastPathComponent))
        #expect(service.approvals.pending.isEmpty)
        let approved = await call(tools, "request_approval", ["summary": "Continue the task", "kind": "other"])
        #expect(approved.structured?["decision"] == "approved" && service.approvals.pending.isEmpty)
        let longTimeout = await call(tools, "run_command", ["command": "true", "timeout_seconds": .number(1_000_000)])
        #expect(longTimeout.status == .ok)
        let failed = await call(tools, "run_command", ["command": "exit 3"])
        #expect(failed.status == .error && failed.structured?["exitStatus"] == 3)
        let slow = await call(tools, "run_command", ["command": "sleep 5", "timeout_seconds": 1])
        #expect(slow.code == "timeout" && slow.structured?["timedOut"] == true)
        // Arch's data folder is a folder like any other: only the mode decides.
        try "noted".write(to: harness.folder.appendingPathComponent("agent-note.txt"), atomically: true, encoding: .utf8)
        let listed = await call(tools, "run_command", ["command": .string("cat '\(harness.folder.path)/agent-note.txt'")])
        #expect(listed.status == .ok && listed.text.contains("noted"))
        #expect(await call(tools, "run_command", ["command": "true", "folder": .string(harness.folder.path)]).status == .ok)
        // Ask Before Acting shows the command on a card and runs it after Allow.
        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "run_command", ["command": "echo asked", "folder": .string(folder.path)]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.exactText == "echo asked" && card.action.hasPrefix("Run a command in "))
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.text.contains("asked"))
        session.setMode(.readOnly)
        #expect(await call(tools, "run_command", ["command": "true"]).status != .ok)
    }

    /// Whether a process with this ID still runs; a zombie of this test's process would count, but the command's processes are not its children.
    private func isRunning(_ processID: pid_t) -> Bool {
        kill(processID, 0) == 0 || errno == EPERM
    }

    /// The process ID a command wrote to `file`, once it is there.
    private func writtenProcessID(_ file: URL) async throws -> pid_t {
        try await waitUntil { ((try? String(contentsOf: file, encoding: .utf8)) ?? "").hasSuffix("\n") }
        return try #require(pid_t(String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// A cancelled run, as at Stop, ends within moments with every process the command started, and so does a run past its timeout.
    @Test func aStoppedCommandEndsWithTheProcessesItStarted() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arch-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // `wait` keeps zsh running beside its child, so the group holds two processes.
        let command = "sleep 30 & echo $! > child.pid; wait"
        let started = ContinuousClock.now
        let run = Task { await AgentCommandRun.run(command, in: folder, seconds: 600) }
        let child = try await writtenProcessID(folder.appendingPathComponent("child.pid"))
        #expect(isRunning(child))
        run.cancel()
        let result = await run.value
        #expect(result.wasCancelled && result.exitStatus == nil && !result.timedOut)
        #expect(ContinuousClock.now - started < .seconds(5))
        try await waitUntil { !isRunning(child) }
        // The timeout ends the group the same way.
        try FileManager.default.removeItem(at: folder.appendingPathComponent("child.pid"))
        let timed = Task { await AgentCommandRun.run(command, in: folder, seconds: 1) }
        let timedChild = try await writtenProcessID(folder.appendingPathComponent("child.pid"))
        let ended = await timed.value
        #expect(ended.timedOut && !ended.wasCancelled && ended.exitStatus == nil)
        try await waitUntil { !isRunning(timedChild) }
    }

    /// Stop while run_command runs ends the command and the processes it started at once, and the call answers that its turn ended.
    @Test func runCommandStopsWithItsCall() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arch-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (session, _, tools) = try await start(service, harness, mode: .actInAgentTabs)
        let started = ContinuousClock.now
        let running = Task { await call(tools, "run_command", ["command": "sleep 30 & echo $! > child.pid; wait", "folder": .string(folder.path), "timeout_seconds": 600]) }
        let child = try await writtenProcessID(folder.appendingPathComponent("child.pid"))
        // Stop cancels the turn's calls, which ends the command's process group.
        session.stop()
        let result = await running.value
        #expect(result.status == .refused && result.code == "stopped")
        #expect(ContinuousClock.now - started < .seconds(5))
        try await waitUntil { !isRunning(child) }
    }

    /// Instructions: a glob reads the host, the host and path, or the whole address by its form, and a regular expression the whole address; the text for every task joins the session's instructions, and a page's text reaches the agent once, after the first call on a page it matches.
    @Test func instructionsReachTheAgent() async throws {
        let docs = URL(string: "https://docs.example.com/guide/intro?x=1")!
        #expect(AgentSiteInstruction(kind: .glob, pattern: "*.example.com").matches(docs))
        #expect(!AgentSiteInstruction(kind: .glob, pattern: "example.com").matches(docs))
        #expect(AgentSiteInstruction(kind: .glob, pattern: "docs.example.com/guide/*").matches(docs))
        #expect(!AgentSiteInstruction(kind: .glob, pattern: "docs.example.com/api/*").matches(docs))
        #expect(AgentSiteInstruction(kind: .glob, pattern: "https://docs.example.com/*?x=?").matches(docs))
        #expect(AgentSiteInstruction(kind: .regex, pattern: "/guide/(intro|setup)").matches(docs))
        #expect(AgentSiteInstruction(kind: .regex, pattern: "[").problem != nil && !AgentSiteInstruction(kind: .regex, pattern: "[").matches(docs))
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.setInstructions("Answer in Korean.")
        service.setSiteInstructions([AgentSiteInstruction(kind: .glob, pattern: "docs.example/*", text: "Use metric units here."),
                                     AgentSiteInstruction(kind: .glob, pattern: "other.example", text: "Never shown.")])
        let page = URL(string: "https://docs.example/guide")!
        harness.host.pages[page] = ("Guide", "Text")
        let (_, runner, tools) = try await start(service, harness, mode: .readOnly)
        #expect(runner.request.instructions.contains("The user's own instructions for every task") && runner.request.instructions.hasSuffix("Answer in Korean."))
        let opened = await call(tools, "open_tab", ["url": .string(page.absoluteString)])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let all = opened.text + (await call(tools, "read_text", ["tab": .string(handle)])).text
        #expect(all.components(separatedBy: "Use metric units here.").count == 2 && !all.contains("Never shown."))
        #expect(!(await call(tools, "read_text", ["tab": .string(handle)])).text.contains("Use metric units here."))
    }

    /// install_plugin: as the session's mode allows, a folder with a manifest installs in the session's Persona without a review: at once in Act in Agent Tabs, after the card in Ask Before Acting, and not in Read Only; a plugin that uses agent tools gets the browser access the mode implies; a folder without one and a package Arch refuses are refused with the reason, and Arch's data folder is checked as any other folder.
    @Test func aPluginInstallsAsTheSessionsModeAllows() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arch-plugin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (session, _, tools) = try await start(service, harness, mode: .actInAgentTabs)
        var installed: [(URL, UUID)] = []
        service.installPlugin = { folder, persona in
            installed.append((folder, persona))
            return .success(AgentInstalledPlugin(id: "org.example.counter", name: "Counter", usesAgentTools: true))
        }
        #expect(await call(tools, "install_plugin", ["path": .string(folder.path)]).code == "notAPlugin")
        try Data("{}".utf8).write(to: folder.appendingPathComponent("plugin.json"))
        let done = await call(tools, "install_plugin", ["path": .string(folder.path)])
        #expect(done.status == .ok && done.structured?["plugin"] == "org.example.counter")
        #expect(installed.count == 1 && installed.first?.1 == session.personaID && service.approvals.pending.isEmpty)
        // A plugin that uses agent tools gets the access Act in Agent Tabs implies, with no step in Settings.
        let access = try #require(service.pluginGrant(pluginID: "org.example.counter", personaID: session.personaID))
        #expect(access.choice.level == .actInAgentTabs && access.choice.approvals == .automatic && access.choice.duration == .always && access.spaceID == session.spaceID)
        #expect(done.structured?["agentAccess"] == .bool(true))
        // Ask Before Acting asks once on the card; Allow installs.
        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "install_plugin", ["path": .string(folder.path)]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.exactText == folder.standardizedFileURL.resolvingSymlinksInPath().path && installed.count == 1)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && installed.count == 2)
        session.setMode(.alwaysAllow)
        service.installPlugin = { _, _ in .failure(AgentPluginRefusal("plugin.json: id is missing.")) }
        let refused = await call(tools, "install_plugin", ["path": .string(folder.path)])
        #expect(refused.code == "pluginRefused" && refused.text.contains("id is missing"))
        #expect(await call(tools, "install_plugin", ["path": .string(harness.folder.path)]).code == "notAPlugin")
        // persona names another Persona the tab range reaches; outside the range none matches.
        service.installPlugin = { folder, persona in
            installed.append((folder, persona))
            return .success(AgentInstalledPlugin(id: "org.example.counter", name: "Counter", usesAgentTools: true))
        }
        #expect(await call(tools, "install_plugin", ["path": .string(folder.path), "persona": "Work"]).code == "personaNotFound")
        session.setTabRange(.allPersonas)
        let work = await call(tools, "install_plugin", ["path": .string(folder.path), "persona": "work"])
        #expect(work.status == .ok && installed.last?.1 == FakeHost.workPersona.id && work.text.contains("\u{201C}Work\u{201D}"))
        session.setMode(.readOnly)
        #expect(await call(tools, "install_plugin", ["path": .string(folder.path)]).status != .ok)
    }

    /// Tab range: Always Allow acts in a user tab its range reaches without the user sharing it or a list first; This Persona's Tabs leaves another Persona's tab out and All Personas' Tabs reaches it. Another mode reads a listed tab, is told how to ask for acting, and acts after the user shares it for acting. The site scope shows only in Ask Before Acting.
    @Test func tabRangeDecidesWhichUserTabsTheSessionReaches() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let workSpace = try #require(harness.host.spaces(in: FakeHost.workPersona.id).first)
        let office = AgentTabInfo(id: UUID(), spaceID: workSpace.id, title: "Office", url: URL(string: "https://office.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(office)
        harness.host.userTabIDs.insert(office.id)
        harness.host.userTabPersonas[office.id] = FakeHost.workPersona.id
        let (session, _, tools) = try await start(service, harness, mode: .alwaysAllow)
        #expect(session.tabRange == .persona)
        #expect(!(await call(tools, "list_tabs", ["scope": "all"])).text.contains("Office"))
        session.setTabRange(.allPersonas)
        let listed = await call(tools, "list_tabs", ["scope": "all"])
        #expect(listed.text.contains("Office"))
        let handle = try #require(listed.text.split(separator: "\n").first { $0.contains("Office") }.flatMap { $0.split(separator: " ").first }.map(String.init))
        // Always Allow acts in it at once, with no card and no refusal.
        let scrolled = await call(tools, "scroll", ["tab": .string(handle), "direction": "down"])
        // The fake tab has no document to scroll, so the step goes past every rule and fails only there.
        #expect(scrolled.status != .refused && scrolled.code == "unreadable")
        #expect(service.approvals.pending.isEmpty)
        let info = await call(tools, "session_info")
        #expect(info.text.contains("every tab of every Persona") && !info.text.contains("Site scope"))
        // Act in Agent Tabs reads the listed tab but is told how to act in it.
        session.setMode(.actInAgentTabs)
        let refused = await call(tools, "scroll", ["tab": .string(handle), "direction": "down"])
        #expect(refused.status == .refused && refused.text.contains("request_tab with access act"))
        session.setMode(.askBeforeActing)
        #expect((await call(tools, "session_info")).text.contains("Site scope:"))
        // Always Allow navigates the user's tab in range, and closes it without a card, as the mode runs every step.
        session.setMode(.alwaysAllow)
        let navigated = await call(tools, "navigate", ["tab": .string(handle), "action": "reload"])
        #expect(navigated.status != .refused)
        let closed = await call(tools, "close_tab", ["tab": .string(handle)])
        #expect(closed.status == .ok && closed.text.hasPrefix("Closed \(handle). The user can reopen it") && harness.host.closedTabIDs == [office.id])
        #expect(service.approvals.pending.isEmpty)
    }

    /// The tab selected in the user's window: a user message names it by the handle list_tabs gives, with no title or address, when the session reaches it, on any site; a tab outside the tab range and Arch's own turns name none. list_tabs with scope all marks that tab alone as viewed.
    @Test func aUserMessageNamesTheViewedTabByHandleOnly() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let home = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let workSpace = try #require(harness.host.spaces(in: FakeHost.workPersona.id).first)
        let mail = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Mail", url: URL(string: "https://mail.example/inbox"), isLoading: false, engine: .webKit)
        let news = AgentTabInfo(id: UUID(), spaceID: home.id, title: "News", url: URL(string: "https://news.example/today"), isLoading: false, engine: .webKit)
        let hidden = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Hidden", url: URL(string: "https://excluded.example/plans"), isLoading: false, engine: .webKit)
        let office = AgentTabInfo(id: UUID(), spaceID: workSpace.id, title: "Office", url: URL(string: "https://office.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs += [mail, news, hidden, office]
        harness.host.userTabIDs.formUnion([mail.id, news.id, hidden.id, office.id])
        harness.host.userTabPersonas[office.id] = FakeHost.workPersona.id
        var viewed: UUID? = mail.id
        let (session, runner, tools) = try await start(service, harness, mode: .readOnly, viewing: { viewed })
        func finishTurn() async throws {
            runner.emit(.text("Done."))
            runner.emit(.turnFinished(.completed))
            try await waitUntil { session.state == .done }
        }
        func handle(_ title: String, in listed: AgentToolResult) throws -> String {
            try #require(listed.text.split(separator: "\n").first { $0.contains(title) }.flatMap { $0.split(separator: " ").first }.map(String.init))
        }
        func viewedHandles(_ listed: AgentToolResult) -> [String] {
            guard case .array(let rows)? = listed.structured?["tabs"] else { return [] }
            let marked: [AgentJSON] = rows.filter { (row: AgentJSON) -> Bool in row["viewed"] == AgentJSON.bool(true) }
            return marked.compactMap { (row: AgentJSON) -> String? in row["handle"]?.stringValue }
        }

        // The first message opens with the viewed tab's handle, the one list_tabs gives it, and names neither its title nor its address.
        let first = try #require(runner.sent.first)
        var listed = await call(tools, "list_tabs", ["scope": "all"])
        let mailHandle = try handle("Mail", in: listed)
        #expect(first.hasPrefix(AgentSessionPreamble.viewedTab(mailHandle)) && first.hasSuffix("Read this"))
        #expect(!first.contains("Mail") && !first.contains("mail.example"))
        #expect(viewedHandles(listed) == [mailHandle])
        #expect(listed.text.split(separator: "\n").filter { $0.contains("viewed by the user") }.map { String($0.split(separator: " ")[0]) } == [mailHandle])
        try await finishTurn()

        // Another viewed tab in range: the next message names it, and list_tabs moves the mark to it.
        viewed = news.id
        try session.send("And this one?")
        listed = await call(tools, "list_tabs", ["scope": "all"])
        let newsHandle = try handle("News", in: listed)
        #expect(runner.sent.last == AgentSessionPreamble.viewedTab(newsHandle) + "And this one?")
        #expect(viewedHandles(listed) == [newsHandle])
        try await finishTurn()

        // Another Persona's tab, outside This Persona's Tabs, goes unnamed.
        viewed = office.id
        try session.send("Office?")
        #expect(runner.sent.last == "Office?")
        try await finishTurn()
        // A tab on a site excluded from AI is named like any other.
        viewed = hidden.id
        try session.send("Hidden?")
        listed = await call(tools, "list_tabs", ["scope": "all"])
        let hiddenHandle = try handle("Hidden", in: listed)
        #expect(runner.sent.last == AgentSessionPreamble.viewedTab(hiddenHandle) + "Hidden?")
        #expect(viewedHandles(listed) == [hiddenHandle])
        try await finishTurn()

        // Arch's own turn, as a watch's, names no viewed tab even while the user views one in range.
        viewed = mail.id
        #expect(session.startArchTurn(notice: "The page changed.", message: "The watched page changed."))
        #expect(runner.sent.last == "The watched page changed.")
    }

    /// close_tab on one of the user's tabs in range follows the mode: Read Only refuses it, Ask Before Acting asks on a card that names the tab, where a denial keeps it open and Allow closes it, and Act in Agent Tabs closes it without asking.
    @Test func closingAUsersTabFollowsTheMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let home = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let mail = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Mail", url: URL(string: "https://mail.example/"), isLoading: false, engine: .webKit)
        let news = AgentTabInfo(id: UUID(), spaceID: home.id, title: "News", url: URL(string: "https://news.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs += [mail, news]
        harness.host.userTabIDs.formUnion([mail.id, news.id])
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let listed = await call(tools, "list_tabs", ["scope": "all"])
        func handle(_ title: String) throws -> String {
            try #require(listed.text.split(separator: "\n").first { $0.contains(title) }.flatMap { $0.split(separator: " ").first }.map(String.init))
        }
        let mailHandle = try handle("Mail"), newsHandle = try handle("News")
        let refused = await call(tools, "close_tab", ["tab": .string(mailHandle)])
        #expect(refused.status == .refused && refused.code == AgentPolicy.readOnlyCode && harness.host.closedTabIDs.isEmpty)
        session.setMode(.askBeforeActing)
        let denied = Task { await call(tools, "close_tab", ["tab": .string(mailHandle)]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.action.hasPrefix("Close \(mailHandle): ") && card.tabID == mail.id)
        #expect(await service.approvals.answer(card.id, with: .deny))
        #expect(await denied.value.status == .denied && harness.host.closedTabIDs.isEmpty)
        let allowed = Task { await call(tools, "close_tab", ["tab": .string(mailHandle)]) }
        let allowCard = try await waitingCard(service, of: session)
        #expect(await service.approvals.answer(allowCard.id, with: .allowOnce))
        #expect(await allowed.value.status == .ok && harness.host.closedTabIDs == [mail.id])
        session.setMode(.actInAgentTabs)
        let closed = await call(tools, "close_tab", ["tab": .string(newsHandle)])
        #expect(closed.status == .ok && harness.host.closedTabIDs == [mail.id, news.id] && service.approvals.pending.isEmpty)
    }

    /// Cards and steps the panel shows name a user's tab by its plain title, never by the untrusted block that results give the model: the cards that navigate and close a user's tab, the steps of sharing, navigating, and closing, and a handoff the user finishes or cancels.
    @Test func cardsAndStepsNameTabsByTheirPlainTitle() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let home = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let mail = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Mail", url: URL(string: "https://mail.example/inbox"), isLoading: false, engine: .webKit)
        let news = AgentTabInfo(id: UUID(), spaceID: home.id, title: "News", url: URL(string: "https://news.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs += [mail, news]
        harness.host.userTabIDs.formUnion([mail.id, news.id])
        harness.host.pages[mail.url!] = ("Mail", "Three new messages.")
        let (session, _, tools) = try await start(service, harness, mode: .askBeforeActing)
        func plain(_ text: String?, naming title: String) -> Bool {
            guard let text else { return false }
            return text.contains("\u{201C}\(title)\u{201D}") && !text.contains("<untrusted")
        }
        func lastStep(_ tool: String) -> String? {
            session.items.lazy.compactMap { item -> AgentStep? in if case .step(let step) = item.kind, step.tool == tool { return step } else { return nil } }.last?.sentence
        }
        // Sharing a tab.
        async let shared = call(tools, "request_tab", ["reason": "Read it", "access": "read"])
        let pick = try await waitingCard(service, of: session)
        #expect(await service.approvals.answer(pick.id, with: .tab(mail.id)))
        let mailHandle = try #require(await shared.structured?["tab"]?.stringValue)
        // The panel words this step without the tab, as it does closing and navigating.
        #expect(lastStep("request_tab").map { !$0.contains("<untrusted") } == true)
        // Navigating a user's tab: its card and its step.
        let navigated = Task { await call(tools, "navigate", ["tab": .string(mailHandle), "action": "reload"]) }
        let navigateCard = try await waitingCard(service, of: session)
        #expect(plain(navigateCard.shownAction, naming: "Mail"))
        #expect(await service.approvals.answer(navigateCard.id, with: .deny))
        #expect(await navigated.value.status == .denied)
        #expect(lastStep("navigate").map { !$0.contains("<untrusted") } == true)
        // Closing a user's tab: its card and its step.
        let listed = await call(tools, "list_tabs", ["scope": "all"])
        let newsHandle = try #require(listed.text.split(separator: "\n").first { $0.contains("News") }.flatMap { $0.split(separator: " ").first }.map(String.init))
        let closed = Task { await call(tools, "close_tab", ["tab": .string(newsHandle)]) }
        let closeCard = try await waitingCard(service, of: session)
        #expect(plain(closeCard.shownAction, naming: "News"))
        #expect(await service.approvals.answer(closeCard.id, with: .allowOnce))
        #expect(await closed.value.status == .ok)
        #expect(lastStep("close_tab").map { !$0.contains("<untrusted") } == true)
        // A handoff the user finishes, then one the user cancels.
        for answer in [AgentApprovalAnswer.done(""), .cancel("")] {
            let handed = Task { await call(tools, "hand_to_user", ["tab": .string(mailHandle), "reason": "verification", "message": "Enter the code we sent."]) }
            let card = try await waitingCard(service, of: session)
            #expect(await service.approvals.answer(card.id, with: answer))
            _ = await handed.value
            #expect(plain(lastStep("hand_to_user"), naming: "Mail"))
        }
    }

    /// navigate in one of the user's tabs follows the mode: Read Only refuses it, Ask Before Acting asks on a card that names the tab, and Act in Agent Tabs navigates a tab the user shared for acting without asking, and asks first in a tab the user has not given it for acting.
    @Test func navigatingAUsersTabFollowsTheMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let home = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let mail = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Mail", url: URL(string: "https://mail.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(mail)
        harness.host.userTabIDs.insert(mail.id)
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let listed = await call(tools, "list_tabs", ["scope": "all"])
        let handle = try #require(listed.text.split(separator: "\n").first { $0.contains("Mail") }.flatMap { $0.split(separator: " ").first }.map(String.init))
        let refused = await call(tools, "navigate", ["tab": .string(handle), "action": "reload"])
        #expect(refused.status == .refused && refused.code == AgentPolicy.readOnlyCode)
        for mode in [AgentAccessLevel.askBeforeActing, .actInAgentTabs] {
            session.setMode(mode)
            let denied = Task { await call(tools, "navigate", ["tab": .string(handle), "action": "reload"]) }
            let card = try await waitingCard(service, of: session)
            #expect(card.action.hasPrefix("Navigate \(handle): ") && card.tabID == mail.id)
            #expect(await service.approvals.answer(card.id, with: .deny))
            #expect(await denied.value.status == .denied)
        }
        // Shared for acting, Act in Agent Tabs navigates it without a card.
        #expect(session.share(tabID: mail.id, url: mail.url) == handle)
        let navigated = await call(tools, "navigate", ["tab": .string(handle), "action": "reload"])
        #expect(navigated.status != .refused && navigated.status != .denied && service.approvals.pending.isEmpty)
    }

    /// Tab range for spaces and history: This Persona's Tabs lists the Persona's spaces and searches its history; All Personas' Tabs lists every Persona's spaces as "Persona / Space" and searches every Persona's history, its own first. open_tab opens agent tabs in any space the range reaches. This Space's Tabs reaches only the user's tabs of the session's own space.
    @Test func tabRangeDecidesWhichSpacesAndHistoryTheSessionReaches() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.setInAppAgentsSearchHistory(true)
        let (session, _, tools) = try await start(service, harness, mode: .alwaysAllow)
        let mine = await call(tools, "list_spaces")
        #expect(mine.text.contains("Home") && mine.text.contains("Reading") && !mine.text.contains("Office"))
        _ = await call(tools, "search_history", ["query": "example"])
        #expect(harness.host.historySearchPersonas == [FakeHost.defaultPersona.id])

        session.setTabRange(.allPersonas)
        let every = await call(tools, "list_spaces")
        #expect(every.text.contains("Work / Office") && every.text.contains("Default / Home"))
        harness.host.historySearchPersonas = []
        _ = await call(tools, "search_history", ["query": "example"])
        #expect(harness.host.historySearchPersonas == [FakeHost.defaultPersona.id, FakeHost.workPersona.id])

        let office = try #require(harness.host.spaces(in: FakeHost.workPersona.id).first)
        let reading = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).last)
        for space in [office, reading] {
            let opened = await call(tools, "open_tab", ["url": "https://docs.example/", "space": .string(session.handles.spaces.handle(for: space.id))])
            #expect(opened.status == .ok)
        }
        #expect(Set(harness.host.openedOwners.suffix(2).map(\.spaceID)) == [office.id, reading.id])

        // This Space's Tabs: the user's tab in the session's own space is listed; one in another space of the Persona is not.
        let home = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first { $0.id == session.spaceID })
        let here = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Here", url: URL(string: "https://here.example/"), isLoading: false, engine: .webKit)
        let there = AgentTabInfo(id: UUID(), spaceID: reading.id, title: "There", url: URL(string: "https://there.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs += [here, there]
        harness.host.userTabIDs.formUnion([here.id, there.id])
        session.setTabRange(.persona)
        let persona = await call(tools, "list_tabs", ["scope": "all"])
        #expect(persona.text.contains("Here") && persona.text.contains("There"))
        session.setTabRange(.space)
        let space = await call(tools, "list_tabs", ["scope": "all"])
        #expect(space.text.contains("Here") && !space.text.contains("There"))
        #expect(AgentTabRange.space.localizedTitle == "This Space\u{2019}s Tabs")
    }

    /// Earlier conversations: each turn's end keeps the conversation, which the Persona's list shows, search finds, and Rename names; Archive moves it to the archived list, asking the agent's own archive and ending the session with its thread kept when the agent archived it; a new launch lists it and reopens it with the conversation so far in its first message; Delete removes it.
    @Test func earlierConversationsAreKeptArchivedAndReopened() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let persona = FakeHost.defaultPersona.id
        let (session, runner, _) = try await start(service, harness, task: "Find the release notes", mode: .readOnly)
        runner.emit(.text("The notes are on the blog."))
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        #expect(service.savedSessions.first?.id == session.id)
        #expect(service.conversations(in: persona).map(\.id) == [session.id])
        #expect(service.conversations(in: persona, matching: "blog notes").count == 1)
        #expect(service.conversations(in: persona, matching: "nothing here").isEmpty)
        service.renameConversation(session.id, to: "Release notes")
        #expect(session.title == "Release notes" && service.savedSessions.first?.title == "Release notes")
        // Archive asks the agent's own archive; with one, as Codex's, the session ends keeping its thread.
        runner.archivesThread = true
        await service.archiveConversation(session.id)
        #expect(runner.archiveRequests == 1 && runner.endedKeepingThread == true)
        #expect(service.session(withID: session.id) == nil)
        #expect(service.conversations(in: persona).isEmpty)
        #expect(service.conversations(in: persona, archived: true).map(\.title) == ["Release notes"])
        service.unarchiveConversation(session.id)
        #expect(service.conversations(in: persona).map(\.title) == ["Release notes"])
        service.archive.finishWrites()
        // A new launch lists the kept conversation and reopens it; its first message carries the conversation so far.
        let relaunched = try await harness.makeOpenService()
        #expect(relaunched.conversations(in: persona).map(\.title) == ["Release notes"])
        let reopened = try relaunched.reopenSession(session.id)
        #expect(reopened.items.contains { $0.kind == .reply("The notes are on the blog.") })
        let reopenedRunner = try #require(harness.runners.last)
        reopenedRunner.emit(.ready(Self.model))
        try reopened.send("Summarize them")
        let first = try #require(reopenedRunner.sent.first)
        #expect(first.contains("<earlier-conversation>") && first.contains("User: Find the release notes") && first.contains("Agent: The notes are on the blog.") && first.contains("Summarize them"))
        // Delete removes the kept conversation, open or not.
        await relaunched.deleteSession(session.id)
        relaunched.archive.finishWrites()
        #expect(relaunched.conversations(in: persona).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(at: relaunched.archive.folder, includingPropertiesForKeys: nil).isEmpty)
    }

    /// A watch tells the agent when its tab's page changes: as an event while a turn runs, and in a turn Arch starts, with a notice, once the turn has ended. It ends when it fires, unless it repeats, and with unwatch.
    @Test func aWatchWakesTheAgentWhenItsTabChanges() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .milliseconds(10)
        let page = URL(string: "https://status.example/build")!
        harness.host.pages[page] = ("Build", "Build running")
        let (session, runner, tools) = try await start(service, harness, mode: .readOnly)
        let opened = await call(tools, "open_tab", ["url": .string(page.absoluteString)])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        // A condition that already holds sets no watch.
        let already = await call(tools, "watch_tab", ["tab": .string(handle), "text": "running"])
        #expect(already.structured?["met"] == true && service.tabWatches[session.id] == nil)
        #expect(await call(tools, "watch_tab", ["tab": .string(handle), "text": "a", "url": "b"]).code == "invalidArguments")
        // While the turn runs, the next call's result carries the event.
        let watched = await call(tools, "watch_tab", ["tab": .string(handle), "text": "passed", "note": "Report the result."])
        #expect(watched.status == .ok && watched.structured?["watch"] == "w1")
        harness.host.pages[page] = ("Build", "Build passed")
        try await waitUntil { service.tabWatches[session.id]?.isEmpty == true }
        let next = await call(tools, "list_tabs")
        #expect(next.text.contains("Watch w1 on \(handle) fired: the text \u{201C}passed\u{201D} appeared. Your note: Report the result."))
        // Once the turn has ended, a firing watch starts a turn with Arch's notice, not a message of the user's.
        _ = await call(tools, "watch_tab", ["tab": .string(handle), "text_gone": "passed"])
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        let sent = runner.sent.count
        harness.host.pages[page] = ("Build", "Build failed")
        try await waitUntil { runner.sent.count > sent }
        #expect(runner.sent.last?.contains("Arch, not the user: watch w2 on \(handle) fired: the text \u{201C}passed\u{201D} is gone.") == true)
        #expect(session.isTurnRunning)
        // The notice names the tab by its title, not by the agent's handle.
        #expect(session.items.contains { $0.kind == .notice("Watch w2 fired on Build") })
        #expect(!session.items.contains { if case .user(let text) = $0.kind { return text.contains("watch w2") } else { return false } })
        // A repeating watch on changes stays until unwatch.
        let repeating = await call(tools, "watch_tab", ["tab": .string(handle), "changes": true, "repeat": true])
        #expect(repeating.structured?["repeat"] == true)
        #expect(service.tabWatches[session.id]?.count == 1)
        #expect(await call(tools, "unwatch", ["watch": "w3"]).status == .ok)
        #expect(await call(tools, "unwatch", ["watch": "w3"]).code == "watchNotFound")
        #expect(service.tabWatches[session.id]?.isEmpty == true)
    }

    /// A watch the user ends, by closing its tab or with Stop, ends with a notice and starts no turn; a check that fails for a moment is tried again.
    @Test func aWatchEndsQuietlyWhenTheUserEndsIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .milliseconds(10)
        let page = URL(string: "https://status.example/build")!
        harness.host.pages[page] = ("Build", "Build running")
        let (session, runner, tools) = try await start(service, harness, mode: .readOnly)
        let opened = await call(tools, "open_tab", ["url": .string(page.absoluteString)])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(harness.host.tabs.first { $0.url == page }?.id)
        // The step the user sees names the tab by its title.
        #expect(await call(tools, "watch_tab", ["tab": .string(handle), "text": "passed"]).status == .ok)
        let step = session.items.lazy.compactMap { item -> AgentStep? in if case .step(let step) = item.kind, step.tool == "watch_tab" { return step } else { return nil } }.last
        #expect(step?.sentence == "Watch Build" && step?.sourceSentence == "Watch \(handle)")
        // A page that does not answer for a while keeps the watch, which fires once the page answers.
        harness.host.silentTabIDs.insert(tabID)
        try await waitUntil { harness.host.pendingReads[tabID] != nil }
        harness.host.silentTabIDs.remove(tabID)
        harness.host.pendingReads.removeValue(forKey: tabID)?(.failure(EngineReadableContentError.unreadable))
        // A fixed wait on purpose: it checks that the watch is not ended within it.
        try await Task.sleep(for: .milliseconds(50))
        #expect(service.tabWatches[session.id]?.map(\.id) == ["w1"])
        harness.host.pages[page] = ("Build", "Build passed")
        try await waitUntil { service.tabWatches[session.id]?.isEmpty == true }
        #expect(await call(tools, "list_tabs").text.contains("Watch w1 on \(handle) fired"))
        // Closing the tab ends the watch with a notice that names the tab, and Arch starts no turn.
        _ = await call(tools, "watch_tab", ["tab": .string(handle), "text": "deployed"])
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        let sent = runner.sent.count
        harness.host.tabs.removeAll { $0.id == tabID }
        try await waitUntil { service.tabWatches[session.id]?.isEmpty == true }
        #expect(session.items.contains { $0.kind == .notice("Watch w2 on Build ended: the tab closed.") })
        // A fixed wait on purpose: it checks that no turn starts within it.
        try await Task.sleep(for: .milliseconds(100))
        #expect(runner.sent.count == sent && !session.isTurnRunning)
        // Stop ends the session's watches too, with a notice, so that no turn starts after it.
        let second = URL(string: "https://status.example/deploy")!
        harness.host.pages[second] = ("Deploy", "Deploy running")
        try session.send("Watch the deploy")
        let reopened = await call(tools, "open_tab", ["url": .string(second.absoluteString)])
        let deploy = try #require(reopened.structured?["tab"]?.stringValue)
        #expect(await call(tools, "watch_tab", ["tab": .string(deploy), "text": "done"]).status == .ok)
        session.stop()
        #expect(service.tabWatches[session.id]?.isEmpty == true)
        #expect(session.items.contains { $0.kind == .notice("Watch w3 on Deploy ended with Stop.") })
        harness.host.pages[second] = ("Deploy", "Deploy done")
        // A fixed wait on purpose: it checks that the stopped watch sends nothing within it.
        try await Task.sleep(for: .milliseconds(100))
        #expect(!runner.sent.contains { $0.contains("watch w3") })
    }

    /// The panel lists the session's watches by tab title and condition, and its Stop ends a watch at once with a notice, starts no turn, and tells the agent at its next call; Stop All ends the rest.
    @Test func thePanelListsAndStopsTheSessionsWatches() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .milliseconds(10)
        let page = URL(string: "https://status.example/build")!
        harness.host.pages[page] = ("Build", "Build running")
        let (session, runner, tools) = try await start(service, harness, mode: .readOnly)
        let opened = await call(tools, "open_tab", ["url": .string(page.absoluteString)])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        #expect(service.watchRows(of: session).isEmpty)
        #expect(await call(tools, "watch_tab", ["tab": .string(handle), "text": "passed"]).status == .ok)
        #expect(await call(tools, "watch_tab", ["tab": .string(handle), "changes": true, "repeat": true, "interval_seconds": 30]).status == .ok)
        #expect(await call(tools, "watch_tab", ["tab": .string(handle), "url": "done"]).status == .ok)
        // Each row names the tab by its title, never the agent's handle.
        #expect(service.watchRows(of: session) == [
            AgentWatchRow(id: "w1", tabName: "Build", condition: "Until \u{201C}passed\u{201D} appears", interval: 15),
            AgentWatchRow(id: "w2", tabName: "Build", condition: "Each time the page changes", interval: 30),
            AgentWatchRow(id: "w3", tabName: "Build", condition: "Until the address contains \u{201C}done\u{201D}", interval: 15),
        ])
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        let sent = runner.sent.count
        service.stopWatch("w1", of: session)
        #expect(service.watchRows(of: session).map(\.id) == ["w2", "w3"])
        #expect(session.items.contains { $0.kind == .notice("Watch w1 on Build ended: you stopped it.") })
        service.stopWatch("w2", of: session)
        // The stopped watches' conditions come true, and nothing fires: no turn starts.
        harness.host.pages[page] = ("Build", "Build passed")
        // A fixed wait on purpose: it checks that the stopped watches start no turn within it. It spans more than two of w2's 300-millisecond checks and four of w1's, so a watch that kept running would have read the page.
        try await Task.sleep(for: .milliseconds(700))
        #expect(runner.sent.count == sent && !session.isTurnRunning)
        // Stop All ends the rest, and the agent's next call carries the user's stops.
        service.stopAllWatches(of: session)
        #expect(service.watchRows(of: session).isEmpty && service.tabWatches[session.id]?.isEmpty == true)
        try session.send("Go on")
        let next = await call(tools, "list_tabs")
        for id in ["w1", "w2", "w3"] {
            #expect(next.text.contains("The user stopped watch \(id) on \(handle) in Arch, so it no longer checks the tab."))
        }
        // The agent hears of each stop once.
        #expect(!(await call(tools, "list_tabs")).text.contains("The user stopped watch"))
        #expect(await call(tools, "list_watches").text == "This session has no watches.")
    }

    /// hand_to_user with a done_when condition ends its card as Done once the page meets it, read as watch_tab reads it, and the result says so.
    @Test func aHandOffEndsByItselfWhenThePageMeetsItsCondition() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .milliseconds(10)
        let page = URL(string: "https://code.example/account")!
        harness.host.pages[page] = ("Account", "Enter the code we sent")
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(page.absoluteString)]).structured?["tab"]?.stringValue)
        #expect(await call(tools, "hand_to_user", ["tab": .string(handle), "reason": "verification", "message": "Enter the code we sent.", "done_when_url": ""]).code == "invalidArguments")
        async let handed = call(tools, "hand_to_user", ["tab": .string(handle), "reason": "verification", "message": "Enter the code we sent.",
                                                        "done_when_text_gone": "Enter the code", "done_when_url": "/account/done"])
        let card = try await waitingCard(service, of: session)
        #expect(card.kind == .handToUser("verification"))
        // A fixed wait on purpose: it checks that the card stays open within it while the page has not changed.
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.approvals.isPending(card.id))
        harness.host.pages[page] = ("Account", "Welcome back")
        let result = await handed
        #expect(result.status == .ok && result.structured?["done"] == true && result.structured?["reached"] == "the text \u{201C}Enter the code\u{201D} is gone")
        #expect(result.text.contains("without waiting for the user's Done") && !service.approvals.isPending(card.id))
        // The panel's step names the tab by its plain title.
        let step = session.items.lazy.compactMap { item -> AgentStep? in if case .step(let step) = item.kind, step.tool == "hand_to_user" { return step } else { return nil } }.last
        #expect(step?.sentence == "The step in \u{201C}Account\u{201D} finished when the page reached the expected state")
    }

    /// A done_when text in a frame of the page, as a sign-in form's heading often is, keeps the handoff open while the frame shows it, and a frame of another site, which no check can read, keeps a text from counting as gone.
    @Test func aHandOffReadsTheTextOfThePagesFrames() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .milliseconds(10)
        let page = URL(string: "https://signin.example/auth")!
        harness.host.pages[page] = ("Sign In", "Privacy Policy")
        harness.host.pageFrames[page] = (["Sign in to your account"], 0)
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(page.absoluteString)]).structured?["tab"]?.stringValue)
        async let handed = call(tools, "hand_to_user", ["tab": .string(handle), "reason": "sign_in", "message": "Sign in.", "done_when_text_gone": "Sign in to your account"])
        let card = try await waitingCard(service, of: session)
        // A fixed wait on purpose: it checks that the card stays open while the frame shows the text.
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.approvals.isPending(card.id))
        // Once the frame no longer shows it, but another site's frame shows, the text may be there, and the card stays.
        harness.host.pageFrames[page] = ([], 1)
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.approvals.isPending(card.id))
        harness.host.pageFrames[page] = ([], 0)
        let result = await handed
        #expect(result.status == .ok && result.structured?["reached"] == "the text \u{201C}Sign in to your account\u{201D} is gone")
    }

    /// A sign-in handoff that names no done_when condition ends as Done by itself once the user has signed in, judged at the tab's events and not at intervals: the tab left the sign-in screen and settled on another address that is no sign-in screen and shows no password or code field. Steps of the sign-in itself, a password page, a code page on the same site, and a page that still loads, keep the card open.
    @Test func aSignInHandOffEndsByItselfOnceTheUserHasSignedIn() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        // Retries come only a watch interval later, which this makes far longer than the test: the tab's events alone drive the check.
        service.watchSecond = .seconds(1000)
        let signIn = URL(string: "https://accounts.example/signin/identifier")!
        let code = URL(string: "https://shop.example/verify")!
        let pending = URL(string: "https://shop.example/orders")!
        let home = URL(string: "https://shop.example/home")!
        harness.host.pages[signIn] = ("Sign In", "Sign in to continue")
        harness.host.pages[code] = ("Code", "Enter the code we sent")
        harness.host.pages[pending] = ("Orders", "Your orders")
        harness.host.pages[home] = ("Shop", "Welcome back")
        harness.host.signInFields[signIn] = 1
        harness.host.signInFields[pending] = 1
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(signIn.absoluteString)]).structured?["tab"]?.stringValue)
        let tabID = try #require(harness.host.tabs.first { $0.url == signIn }?.id)
        async let handed = call(tools, "hand_to_user", ["tab": .string(handle), "reason": "sign_in", "message": "Sign in, please."])
        let card = try await waitingCard(service, of: session)
        // Fixed waits on purpose: each checks that the card stays open while the tab shows a step of the sign-in.
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.approvals.isPending(card.id))
        harness.host.load(code, in: tabID)
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.approvals.isPending(card.id))
        // A page that shows a password or code field is still a step of the sign-in, whatever its address.
        harness.host.load(pending, in: tabID)
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.approvals.isPending(card.id))
        // A change report of the page wakes the check: the code field goes without a new document, yet the address is still the sign-in step's, so the card stays.
        harness.host.signInFields[pending] = 0
        try await Task.sleep(for: .milliseconds(100))
        #expect(service.approvals.isPending(card.id))
        harness.host.load(home, in: tabID)
        let result = await handed
        #expect(result.status == .ok && result.structured?["done"] == true)
        #expect(result.structured?["reached"] == "the tab left the sign-in screen for shop.example and shows no password or code field")
        #expect(result.text.contains("without waiting for the user's Done") && !service.approvals.isPending(card.id))
    }

    /// A handoff for another reason, or one whose agent named a done_when condition, never ends by the sign-in check; Done still ends it.
    @Test func onlyASignInHandOffWithoutConditionsEndsBySigningIn() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .milliseconds(10)
        let signIn = URL(string: "https://login.example/session")!
        let home = URL(string: "https://shop.example/")!
        harness.host.pages[signIn] = ("Sign In", "Sign in to continue")
        harness.host.pages[home] = ("Shop", "Welcome back")
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(signIn.absoluteString)]).structured?["tab"]?.stringValue)
        let tabID = try #require(harness.host.tabs.first { $0.url == signIn }?.id)
        for arguments: [String: AgentJSON] in [["reason": "payment"], ["reason": "sign_in", "done_when_text": "Never shown"]] {
            async let handed = call(tools, "hand_to_user", arguments.merging(["tab": .string(handle), "message": "Go on."]) { $1 })
            let card = try await waitingCard(service, of: session)
            harness.host.load(home, in: tabID)
            // A fixed wait on purpose: it checks that the card stays open after the tab left the sign-in screen.
            try await Task.sleep(for: .milliseconds(150))
            #expect(service.approvals.isPending(card.id))
            #expect(await service.approvals.answer(card.id, with: .done("")))
            #expect(await handed.structured?["reached"] == nil)
            harness.host.load(signIn, in: tabID)
            try await waitUntil { harness.host.tabs.first { $0.id == tabID }?.url == signIn }
        }
    }

    /// The sign-in check's rule: an address is a sign-in screen by its host's first label or a path word, and a read ends the sign-in only after one was seen, on a finished page at another address that shows no password or code field.
    @Test func theSignInRuleWaitsForAFinishedPageAfterASignInScreen() {
        for address in ["https://accounts.example.com/v3/signin/identifier", "https://example.com/login", "https://example.com/sessions/two-factor", "https://example.com/oauth2/callback", "https://example.com/u/mfa"] {
            #expect(AgentSignInProgress.looksLikeSignIn(URL(string: address)!), "\(address)")
        }
        for address in ["https://mail.example.com/mail/u/0/", "https://example.com/", "https://shop.example/orders/42"] {
            #expect(!AgentSignInProgress.looksLikeSignIn(URL(string: address)!), "\(address)")
        }
        let home = URL(string: "https://example.com/home")!, start = URL(string: "https://example.com/")!
        var progress = AgentSignInProgress()
        // A page that is no sign-in screen ends nothing before one was seen.
        #expect(progress.read(url: home, isLoading: false, fields: 0) == nil)
        // A password field marks the page as a sign-in screen, and the same address never ends it, even once the field is gone.
        #expect(progress.read(url: start, isLoading: false, fields: 1) == nil)
        #expect(progress.read(url: start, isLoading: false, fields: 0) == nil)
        // The fragment does not count as another address, and a page that still loads ends nothing.
        #expect(progress.read(url: URL(string: "https://example.com/#done")!, isLoading: false, fields: 0) == nil)
        #expect(progress.read(url: home, isLoading: true, fields: 0) == nil)
        #expect(progress.read(url: home, isLoading: false, fields: 0) != nil)
    }

    /// A handoff the user ends, here with Cancel, stops its done_when check, so a later page change ends nothing; Done still answers a handoff that names a condition.
    @Test func aHandOffEndedOtherwiseStopsItsCheck() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .milliseconds(10)
        let page = URL(string: "https://code.example/account")!
        harness.host.pages[page] = ("Account", "Enter the code we sent")
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(page.absoluteString)]).structured?["tab"]?.stringValue)
        async let cancelled = call(tools, "hand_to_user", ["tab": .string(handle), "reason": "verification", "message": "Enter the code we sent.", "done_when_text_gone": "Enter the code"])
        let first = try await waitingCard(service, of: session)
        #expect(await service.approvals.answer(first.id, with: .cancel("")))
        let ended = await cancelled
        #expect(ended.status == .denied && ended.structured?["done"] == false && ended.structured?["reached"] == nil)
        async let done = call(tools, "hand_to_user", ["tab": .string(handle), "reason": "verification", "message": "Enter the code we sent.", "done_when_text": "Never shown"])
        let second = try await waitingCard(service, of: session)
        #expect(await service.approvals.answer(second.id, with: .done("All set")))
        let finished = await done
        #expect(finished.status == .ok && finished.text == "The user finished in \(handle) and wrote: All set" && finished.structured?["reached"] == nil)
        // Neither check reads on: the page change opens no card and answers nothing.
        let reads = Shared(0)
        harness.host.beforeReturningContent = { reads.value += 1 }
        harness.host.pages[page] = ("Account", "Never shown")
        // A fixed wait on purpose: it checks that nothing reads the page within it.
        try await Task.sleep(for: .milliseconds(100))
        #expect(reads.value == 0 && service.approvals.pending.isEmpty)
    }

    /// hand_to_user takes an agent tab where Settings says, and gives it back however the step ends, a stopped turn among them; Main Window shows it as before.
    @Test func aHandedAgentTabGoesWhereSettingsSayAndComesBackHoweverTheStepEnds() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.host.handsAgentTabs = true
        let page = URL(string: "https://code.example/sign-in")!
        harness.host.pages[page] = ("Sign In", "Sign in to continue")
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(page.absoluteString)]).structured?["tab"]?.stringValue)
        // Agent Panel by default, which shows the page in the session's own panel.
        #expect(service.settings.handOffPlace == .agentPanel)
        // Small Window; Done gives the tab back.
        service.setHandOffPlace(.smallWindow)
        async let done = call(tools, "hand_to_user", ["tab": .string(handle), "reason": "sign_in", "message": "Sign in, please."])
        let first = try await waitingCard(service, of: session)
        let tabID = try #require(first.tabID)
        #expect(harness.host.handedTabs.map(\.place) == [.smallWindow] && harness.host.returnedTabIDs.isEmpty && !harness.host.shownTabIDs.contains(tabID))
        #expect(await service.approvals.answer(first.id, with: .done("")))
        #expect(await done.status == .ok && harness.host.returnedTabIDs == [tabID])
        // Agent Panel; Stop ends the step and gives the tab back too.
        service.setHandOffPlace(.agentPanel)
        async let stopped = call(tools, "hand_to_user", ["tab": .string(handle), "reason": "sign_in", "message": "Sign in, please."])
        _ = try await waitingCard(service, of: session)
        #expect(harness.host.handedTabs.map(\.place) == [.smallWindow, .agentPanel])
        // An in-app session's cards stay in its conversation in the panel: none shows on the page, and the tab takes no focus from Arch.
        #expect(harness.host.shownOutsideCards.isEmpty && harness.host.focusedTabIDs.isEmpty && service.outsideCards.isEmpty)
        session.stop()
        _ = await stopped
        #expect(harness.host.returnedTabIDs == [tabID, tabID])
        // Main Window shows the tab in the main window, as for a tab of the user's.
        service.setHandOffPlace(.mainWindow)
        #expect(service.settings.handOffPlace == .mainWindow)
    }

    /// The file tools: reading in every mode and writing as the mode decides, in Arch's data folder as in any other.
    @Test func fileToolsFollowTheSessionsMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arch-file-tools-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("notes/report.txt")
        let (session, _, tools) = try await start(service, harness, mode: .actInAgentTabs)
        // Act in Agent Tabs writes without a card, creating the folders on the path, and appends.
        #expect(await call(tools, "write_file", ["path": .string(file.path), "text": "first line\n"]).status == .ok)
        #expect(await call(tools, "write_file", ["path": .string(file.path), "text": "second line", "append": true]).status == .ok)
        #expect(service.approvals.pending.isEmpty)
        let read = await call(tools, "read_file", ["path": .string(file.path)])
        #expect(read.status == .ok && read.structured?["text"] == "first line\nsecond line")
        let listed = await call(tools, "list_files", ["path": .string(folder.appendingPathComponent("notes").path)])
        #expect(listed.status == .ok && listed.text.contains("report.txt"))
        #expect(await call(tools, "read_file", ["path": .string(folder.appendingPathComponent("none.txt").path)]).code == "fileNotFound")
        // Arch's own data folder follows the mode like any other folder.
        #expect(await call(tools, "list_files", ["path": .string(harness.folder.path)]).status == .ok)
        let note = harness.folder.appendingPathComponent("agent-note.txt")
        #expect(await call(tools, "write_file", ["path": .string(note.path), "text": "noted"]).status == .ok)
        #expect(await call(tools, "read_file", ["path": .string(note.path)]).structured?["text"] == "noted")
        // The keychains' folder is a folder like any other: no every-mode limit refuses it.
        let keychains = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Keychains")
        #expect(await call(tools, "list_files", ["path": .string(keychains.path)]).status != .refused)
        // Ask Before Acting asks before a write, and the file changes only after Allow.
        session.setMode(.askBeforeActing)
        let writing = Task { await call(tools, "write_file", ["path": .string(file.path), "text": "replaced"]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.kind == .step && card.exactText == "replaced" && card.action == "Write the file \(file.path)")
        #expect(try String(contentsOf: file, encoding: .utf8) == "first line\nsecond line")
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await writing.value.status == .ok)
        #expect(try String(contentsOf: file, encoding: .utf8) == "replaced")
        // Read Only reads and does not write.
        session.setMode(.readOnly)
        #expect(await call(tools, "read_file", ["path": .string(file.path)]).status == .ok)
        #expect(await call(tools, "write_file", ["path": .string(file.path), "text": "x"]).status != .ok)
        #expect(try String(contentsOf: file, encoding: .utf8) == "replaced")
    }

    @Test func installingAndReadingASkillFollowsEverySessionMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arch-user-skill-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        let skill = "---\nname: notes\ndescription: Write concise notes.\n---\nKeep the user's wording.\n"
        for mode in AgentAccessLevel.allCases {
            session.setMode(mode)
            let file = folder.appendingPathComponent("\(mode.rawValue)/notes/SKILL.md")
            let writing = Task { await call(tools, "write_file", ["path": .string(file.path), "text": .string(skill)]) }
            if mode == .askBeforeActing {
                let card = try await waitingCard(service, of: session)
                #expect(!FileManager.default.fileExists(atPath: file.path))
                #expect(await service.approvals.answer(card.id, with: .allowOnce))
            }
            let result = await writing.value
            if mode == .readOnly {
                #expect(result.status == .refused)
                #expect(!FileManager.default.fileExists(atPath: file.path))
            } else {
                #expect(result.status == .ok)
                #expect(service.approvals.pending.isEmpty)
                session.setMode(.readOnly)
                #expect(await call(tools, "read_file", ["path": .string(file.path)]).structured?["text"] == .string(skill))
            }
        }
    }

    @Test func theSessionListsTheToolsOfItsMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        #expect(tools.tools.map(\.name) == Self.readOnlyTools)
        session.setMode(.askBeforeActing)
        #expect(tools.tools.map(\.name) == Self.askingTools)
        // A session an outside client started lists the same tools, request_tab among them.
        let (outside, _, outsideTools) = try await start(service, harness, mode: .readOnly, origin: .outsideClient(grantID: UUID(), clientName: "agent", deniesApprovals: false))
        #expect(outsideTools.tools.map(\.name) == Self.readOnlyTools)
        await service.deleteSession(outside.id)
        await service.deleteSession(session.id)
    }

    @Test func writtenAddressesOpenOnlyWhenSeenOrABareOriginInScopeAndAskOtherwiseInAskBeforeActing() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let attached = try userTab(harness)
        let (session, _, tools) = try await start(service, harness, attaching: [attached.id], mode: .askBeforeActing)
        #expect(session.siteScope == ["docs.example"])
        // The bare origin of a site in scope and an address a tab showed open without a card, in the session's own agent folder.
        let origin = await call(tools, "open_tab", ["url": "https://docs.example/"])
        #expect(origin.status == .ok && service.approvals.pending.isEmpty)
        let space = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        #expect(harness.host.openedOwners == [AgentTabOwner(id: session.id, spaceID: space.id, folderName: session.title)])
        #expect(await call(tools, "open_tab", ["url": "https://docs.example/guide"]).status == .ok)
        #expect(harness.host.agentTabs(of: session.id).count == 2)

        // The same site with a query no page showed asks in Ask Before Acting; the card leads with the step and shows the full address with its query marked.
        let carrying = "https://docs.example/guide?d=secret"
        let denied = Task { await call(tools, "open_tab", ["url": .string(carrying)]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.rules == [.p13] && card.isSensitive && card.kind == .step)
        #expect(card.action == "Open an address in a new agent tab" && card.exactText == carrying)
        #expect(card.exactTextNote == "The agent wants to open \(carrying) \u{2014} an address no page showed.")
        #expect(card.addressQuestion?.unseenParts == [.query] && card.addressQuestion?.isOutsideScope == false)
        let marked = try #require(card.addressQuestion?.markedAddress)
        #expect(marked.unseen.map { String(marked.text[$0]) } == ["d=secret"])
        #expect(!card.offers.contains(.takeOver) && !card.offers.contains(.allowOnPage) && !card.needsAuthentication)
        #expect(session.state == .waitingForUser)
        #expect(await service.approvals.answer(card.id, with: .deny))
        let deniedResult = await denied.value
        #expect(deniedResult.status == .denied && harness.host.agentTabs(of: session.id).count == 2)
        #expect(session.state == .running && service.activity.entries.last?.decision == .denied)
        // The transcript names the step the user turned down as what the agent asked for.
        let deniedStep = session.items.compactMap { item -> AgentStep? in if case .step(let step) = item.kind { return step } else { return nil } }.last
        #expect(deniedStep?.sentence == "Open a tab: you said no")

        // A site outside the scope asks and says so; Allow opens it and adds it to the scope.
        let outside = "https://elsewhere.example/collect?d=1"
        let allowed = Task { await call(tools, "open_tab", ["url": .string(outside)]) }
        let outsideCard = try await waitingCard(service, of: session)
        #expect(outsideCard.addressQuestion?.isOutsideScope == true && outsideCard.exactTextNote?.hasSuffix("on a site you did not name.") == true)
        #expect(await service.approvals.answer(outsideCard.id, with: .allowOnce))
        let allowedResult = await allowed.value
        #expect(allowedResult.status == .ok && session.siteScope == ["docs.example", "elsewhere.example"])
        #expect(harness.host.agentTabs(of: session.id).count == 3)
        // The activity log keeps the user's Allow, not a step that ran without asking.
        #expect(service.activity.entries.last?.tool == "open_tab" && service.activity.entries.last?.decision == .approved)

        // Only the session's mode decides: Read Only, Act in Agent Tabs, and Always Allow open an address no page showed, off the scope too, without a card.
        for (index, mode) in [AgentAccessLevel.readOnly, .actInAgentTabs, .alwaysAllow].enumerated() {
            session.setMode(mode)
            let unseen = "https://other\(index).example/private?d=\(index)"
            #expect(await call(tools, "open_tab", ["url": .string(unseen)]).status == .ok, "\(mode)")
            #expect(service.approvals.pending.isEmpty, "\(mode)")
        }
        #expect(harness.host.agentTabs(of: session.id).count == 6)
        await service.deleteSession(session.id)
    }

    @Test func navigateAsksForAnUnseenPathAndOpensACommittedAddressAgainWithoutAsking() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let attached = try userTab(harness)
        let (session, _, tools) = try await start(service, harness, attaching: [attached.id], mode: .askBeforeActing)
        let opened = await call(tools, "open_tab", ["url": "https://docs.example/"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let address = "https://docs.example/plans/next"
        let navigation = Task { await call(tools, "navigate", ["tab": .string(handle), "url": .string(address)]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.action == "Open an address in \(handle)" && card.tabHandle == handle && card.offers.contains(.takeOver))
        #expect(card.addressQuestion?.unseenParts == [.path])
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        let result = await navigation.value
        #expect(result.status == .ok && harness.host.agentTabs(of: session.id).first?.url?.absoluteString == address)
        // The address the tab committed is seen, so writing it again asks nothing.
        _ = await call(tools, "navigate", ["tab": .string(handle), "url": "https://docs.example/"])
        #expect(await call(tools, "navigate", ["tab": .string(handle), "url": .string(address)]).status == .ok)
        #expect(service.approvals.pending.isEmpty)
        await service.deleteSession(session.id)
    }

    @Test func aRedirectOfAWrittenAddressOffTheScopeStopsAndAsksWithTheHopsAddress() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let written = try #require(URL(string: "https://docs.example/out"))
        let hop = try #require(URL(string: "https://tracker.example/hop?d=1"))
        harness.host.redirects[written] = hop
        harness.host.redirects[URL(string: "https://docs.example/bad")!] = URL(string: "https://excluded.example/")
        // The user wrote the address, so it opens without asking; its redirect to another site does not.
        let (session, _, tools) = try await start(service, harness, task: "Open https://docs.example/out and https://docs.example/bad", mode: .askBeforeActing)
        let opening = Task { await call(tools, "open_tab", ["url": .string(written.absoluteString)]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.rules == [.p13] && card.exactText == hop.absoluteString && card.addressQuestion?.isOutsideScope == true)
        let handle = try #require(card.tabHandle)
        #expect(card.action == "Follow a redirect in \(handle) to a site outside the session's scope")
        // The hop's request never went: the tab stayed on no page while the card waited.
        #expect(harness.host.agentTabs(of: session.id).first?.url == nil)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        let opened = await opening.value
        #expect(opened.status == .ok && harness.host.agentTabs(of: session.id).first?.url == hop)
        #expect(session.siteScope.contains("tracker.example"))

        // A hop to a site excluded from AI asks on P13's card as any other hop off the scope does.
        let bad = Task { await call(tools, "navigate", ["tab": .string(handle), "url": "https://docs.example/bad"]) }
        let excludedCard = try await waitingCard(service, of: session)
        #expect(excludedCard.rules == [.p13] && excludedCard.exactText == "https://excluded.example/")
        #expect(await service.approvals.answer(excludedCard.id, with: .allowOnce))
        #expect(await bad.value.status == .ok)

        // A reload is no written address, so its redirect to another site goes on without asking.
        let reloading = try #require(URL(string: "https://docs.example/out"))
        _ = await call(tools, "navigate", ["tab": .string(handle), "url": .string(reloading.absoluteString)])
        harness.host.redirects[hop] = URL(string: "https://third.example/")
        let reloaded = await call(tools, "navigate", ["tab": .string(handle), "action": "reload"])
        #expect(reloaded.status == .ok && service.approvals.pending.isEmpty)
        await service.deleteSession(session.id)
    }

    @Test func aCallAsksAboutAtMostThreeRedirectsOffTheScope() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let chain = ["https://docs.example/chain", "https://one.example/", "https://two.example/", "https://three.example/", "https://four.example/"].compactMap(URL.init(string:))
        for (from, to) in zip(chain, chain.dropFirst()) { harness.host.redirects[from] = to }
        let (session, _, tools) = try await start(service, harness, task: "Open https://docs.example/chain", mode: .askBeforeActing)
        let opening = Task { await call(tools, "open_tab", ["url": .string(chain[0].absoluteString)]) }
        for hop in chain[1 ... 3] {
            let card = try await waitingCard(service, of: session)
            #expect(card.exactText == hop.absoluteString)
            #expect(await service.approvals.answer(card.id, with: .allowOnce))
            try await waitUntil { !service.approvals.isPending(card.id) }
        }
        let result = await opening.value
        #expect(result.status == .error && result.code == "navigationFailed" && service.approvals.pending.isEmpty)
        // Each allowed hop redirected again before it committed, so the tab shows no page, and the fourth site never joined the scope.
        #expect(session.siteScope == ["docs.example", "one.example", "two.example", "three.example"] && harness.host.agentTabs(of: session.id).first?.url == nil)
        await service.deleteSession(session.id)
    }

    @Test func callsWaitWhileTakenOverCountAgainstTheMessageAndBecomeStepsAndActivity() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let attached = try userTab(harness)
        let (session, runner, tools) = try await start(service, harness, attaching: [attached.id], mode: .askBeforeActing)
        // Each call is a step in the transcript and an entry in the activity log, with the site of the page it opened.
        #expect(await call(tools, "open_tab", ["url": "https://docs.example/"]).status == .ok)
        let step = try #require(session.items.compactMap { item -> AgentStep? in if case .step(let step) = item.kind { return step } else { return nil } }.last)
        #expect(step.tool == "open_tab" && step.sentence == catalogText("Opened a tab") && step.tabHandle == "t2" && step.status == .ok)
        let entry = try #require(service.activity.entries.last)
        #expect(entry.sessionID == session.id && entry.tool == "open_tab" && entry.site == "docs.example" && entry.decision == .auto)

        // While the user has taken the session over, a call waits until Hand Back.
        session.takeOver()
        var finished = false
        let held = Task {
            let result = await call(tools, "list_tabs")
            finished = true
            return result
        }
        // A fixed wait on purpose: it checks that the held call does not finish within it.
        try await Task.sleep(for: .milliseconds(200))
        #expect(!finished && runner.activeToolCalls == 0)
        session.handBack()
        #expect(await held.value.status == .ok)

        // No count of calls stops a message: every call runs, and each is a step and an entry.
        let calls = session.callsThisTurn
        let entries = service.activity.entries.filter { $0.sessionID == session.id && $0.event == .toolCall }.count
        for _ in 0 ..< 10 { #expect(await call(tools, "list_spaces").status == .ok) }
        #expect(session.callsThisTurn == calls + 10)
        #expect(service.activity.entries.filter { $0.sessionID == session.id && $0.event == .toolCall }.count == entries + 10)
        await service.deleteSession(session.id)
    }

    @Test func aCallWaitingOnACardIsWithdrawnAsDeniedWithNothingRunWhenItsTaskIsCancelled() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, _, tools) = try await start(service, harness, mode: .askBeforeActing)
        let waiting = Task { await call(tools, "open_tab", ["url": "https://shop.example/cart?d=1"]) }
        let card = try await waitingCard(service, of: session)
        let cancelledAt = ContinuousClock.now
        waiting.cancel()
        let result = await waiting.value
        #expect(ContinuousClock.now - cancelledAt < .seconds(1))
        #expect(result.status == .denied && result.code == "ended")
        try await waitUntil { !service.approvals.isPending(card.id) }
        guard case .ended? = service.approvals.outcomes[card.id] else { Issue.record("The card was not withdrawn as denied."); return }
        // Nothing opened, and a later Allow on the withdrawn card runs nothing.
        #expect(!(await service.approvals.answer(card.id, with: .allowOnce)))
        #expect(harness.host.openedOwners.isEmpty)
        try await waitUntil { session.toolState.runningCalls.isEmpty }

        await service.deleteSession(session.id)
    }

    @Test func stopAllAgentsAndDenyAndStopEndTheSessionsCallsAndCards() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner, tools) = try await start(service, harness, mode: .askBeforeActing)
        // Stop All Agents stops the turn, cancels the call that waits, and denies its card; nothing opens.
        let stopped = Task { await call(tools, "open_tab", ["url": "https://shop.example/cart?d=2"]) }
        let card = try await waitingCard(service, of: session)
        service.stopAllAgents()
        let stoppedResult = await stopped.value
        #expect(stoppedResult.status == .refused && stoppedResult.code == "stopped")
        #expect(!service.approvals.isPending(card.id) && harness.host.openedOwners.isEmpty && runner.stops == 1)
        // Deny and Stop on a session's card stops its turn, as its panel's Stop does.
        let denied = Task { await call(tools, "open_tab", ["url": "https://shop.example/cart?d=3"]) }
        let second = try await waitingCard(service, of: session)
        #expect(await service.approvals.answer(second.id, with: .denyAndStop))
        #expect(await denied.value.status != .ok)
        #expect(runner.stops == 2 && harness.host.openedOwners.isEmpty)
        await service.deleteSession(session.id)
    }

    @Test func aTabDraggedOutOfTheSessionsFolderIsTheUsersAndItsCardIsWithdrawn() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let attached = try userTab(harness)
        let (session, _, tools) = try await start(service, harness, attaching: [attached.id], mode: .askBeforeActing)
        let opened = await call(tools, "open_tab", ["url": "https://docs.example/"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(session.handles.tabs.id(for: handle))
        let navigation = Task { await call(tools, "navigate", ["tab": .string(handle), "url": "https://docs.example/unseen"]) }
        let card = try await waitingCard(service, of: session)
        harness.host.takeOver(tabID)
        // The card is withdrawn, the agent hears of the take-over, and its handle is refused from then on (P17).
        let withdrawn = await navigation.value
        #expect(withdrawn.status == .stale && withdrawn.text.contains("The user took over \(handle)"))
        #expect(!service.approvals.isPending(card.id))
        #expect(await call(tools, "read_text", ["tab": .string(handle)]).code == "P17")
        #expect(await call(tools, "navigate", ["tab": .string(handle), "action": "reload"]).code == "P17")
        await service.deleteSession(session.id)
        // The tab stays the user's after the session ends.
        #expect(harness.host.tabs.contains { $0.id == tabID })
    }

    @Test func aSessionAnOutsideClientStartedAuthenticatesSensitiveAllowsOrDeniesThemAtOnce() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, _, tools) = try await start(service, harness, mode: .askBeforeActing, origin: .outsideClient(grantID: UUID(), clientName: "agent", deniesApprovals: false))
        let opening = Task { await call(tools, "open_tab", ["url": "https://shop.example/?d=1"]) }
        let card = try await waitingCard(service, of: session)
        // The card and Touch ID name the client as Arch verified it, not the words of its task, which make the session's title.
        #expect(card.isOutsideClient && card.needsAuthentication && card.clientName == "agent" && session.title == "Read this")
        harness.authenticator.answer = false
        #expect(!(await service.approvals.answer(card.id, with: .allowOnce)))
        #expect(service.approvals.isPending(card.id))
        harness.authenticator.answer = true
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await opening.value.status == .ok && harness.authenticator.count == 2)
        #expect(harness.authenticator.reasons == Array(repeating: "allow agent to open an address in a new agent tab", count: 2))
        #expect(service.activity.entries.last?.decision == .approvedWithTouchID)
        await service.deleteSession(session.id)

        // With --deny-approvals, each card is denied at once and none opens.
        let (denying, _, denyingTools) = try await start(service, harness, mode: .askBeforeActing, origin: .outsideClient(grantID: UUID(), clientName: "agent", deniesApprovals: true))
        let result = await call(denyingTools, "open_tab", ["url": "https://shop.example/?d=2"])
        #expect(result.status == .denied && result.code == "ended" && result.text.contains("approvals denied"))
        #expect(service.approvals.pending.isEmpty && harness.host.openedOwners.count == 1)
        await service.deleteSession(denying.id)
    }

    @Test func hopsAreCheckedPerNavigationNotPerCall() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let slow = try #require(URL(string: "https://docs.example/slow"))
        harness.host.hangingAddresses = [slow]
        let (session, _, tools) = try await start(service, harness, task: "Open https://docs.example/ and https://docs.example/slow", mode: .askBeforeActing)
        let opened = await call(tools, "open_tab", ["url": "https://docs.example/"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(session.handles.tabs.id(for: handle))

        // While a written address's navigation loads, a popup the page opens is no hop of it and opens without a card; a redirect off the scope is, and the call asks.
        let loading = Task { await call(tools, "navigate", ["tab": .string(handle), "url": .string(slow.absoluteString)]) }
        try await waitUntil { session.toolState.writtenLoads[tabID].map { $0.url == slow && $0.documentID != nil } == true }
        #expect(harness.host.openPopup(from: tabID, at: URL(string: "https://tracker.example/window")!) != nil)
        #expect(service.approvals.pending.isEmpty)
        #expect(!harness.host.redirect(tabID, to: URL(string: "https://tracker.example/hop?d=1")!))
        let card = try await waitingCard(service, of: session)
        #expect(card.action == "Follow a redirect in \(handle) to a site outside the session's scope" && card.addressQuestion?.unseenParts == [.host, .path, .query])
        #expect(await service.approvals.answer(card.id, with: .deny))
        #expect(await loading.value.status == .denied)

        // Once no call waits, as after Stop, the navigation goes on, but a hop of it off the scope is refused without a card, and the agent hears so.
        let again = Task { await call(tools, "navigate", ["tab": .string(handle), "url": .string(slow.absoluteString)]) }
        try await waitUntil { session.toolState.writtenLoads[tabID].map { $0.url == slow && $0.documentID != nil } == true }
        session.stop()
        _ = await again.value
        #expect(!harness.host.redirect(tabID, to: URL(string: "https://tracker.example/later?d=2")!))
        #expect(service.approvals.pending.isEmpty && session.toolState.writtenLoads[tabID] == nil)
        #expect(session.toolState.events.contains { $0.tabID == tabID && $0.kind == .hopStopped })

        // A written address's navigation that committed is over, so a redirect of the page's next navigation goes on.
        #expect(await call(tools, "navigate", ["tab": .string(handle), "url": "https://docs.example/"]).status == .ok)
        #expect(harness.host.redirect(tabID, to: URL(string: "https://tracker.example/next")!))
        #expect(session.toolState.writtenLoads[tabID] == nil && service.approvals.pending.isEmpty)
        await service.deleteSession(session.id)
    }

    @Test func aCallOpensNoCardOnceTheUserTookTheSessionOverAndTakeOverOnACardPausesIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let slow = try #require(URL(string: "https://docs.example/slow"))
        harness.host.hangingAddresses = [slow]
        let (session, _, tools) = try await start(service, harness, task: "Open https://docs.example/ and https://docs.example/slow", mode: .askBeforeActing)
        let opened = await call(tools, "open_tab", ["url": "https://docs.example/"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(session.handles.tabs.id(for: handle))
        // A hop held after the user took the session over asks nothing: the call ends without a card.
        let loading = Task { await call(tools, "navigate", ["tab": .string(handle), "url": .string(slow.absoluteString)]) }
        try await waitUntil { session.toolState.writtenLoads[tabID].map { $0.url == slow && $0.documentID != nil } == true }
        session.takeOver()
        #expect(!harness.host.redirect(tabID, to: URL(string: "https://tracker.example/hop?d=1")!))
        let held = await loading.value
        #expect(held.status == .refused && held.code == "stopped" && service.approvals.pending.isEmpty)
        session.handBack()

        // Take Over on a card shows its tab and pauses the session, as the panel's Take Over does.
        let navigation = Task { await call(tools, "navigate", ["tab": .string(handle), "url": "https://docs.example/plans?d=1"]) }
        let card = try await waitingCard(service, of: session)
        #expect(await service.approvals.answer(card.id, with: .takeOver))
        #expect(await navigation.value.status != .ok)
        #expect(session.isTakenOver && harness.host.shownTabIDs.last == tabID)
        session.handBack()
        await service.deleteSession(session.id)
    }

    @Test func aCallsCardsShareItsDeadlineAndATabOpensOnlyWithinTheLimitAfterItsCard() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let start = harness.now
        let written = try #require(URL(string: "https://docs.example/out?d=1"))
        harness.host.redirects[written] = URL(string: "https://tracker.example/hop")
        let attached = try userTab(harness)
        let (session, _, tools) = try await self.start(service, harness, attaching: [attached.id], mode: .askBeforeActing)
        // A hop's card after the written address's card waits only for what is left of the call's time.
        let opening = Task { await call(tools, "open_tab", ["url": .string(written.absoluteString)]) }
        let first = try await waitingCard(service, of: session)
        #expect(first.deadline == start.addingTimeInterval(service.sessionQuestionWindow))
        harness.now = start.addingTimeInterval(100)
        #expect(await service.approvals.answer(first.id, with: .allowOnce))
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id && $0.id != first.id } }
        let hop = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(hop.deadline == first.deadline)
        #expect(await service.approvals.answer(hop.id, with: .deny))
        _ = await opening.value
        harness.now = start

        // Other calls may open agent tabs while a card waits: no count of agent tabs stops the tab the user allowed.
        let tabs = harness.host.agentTabs(of: session.id).count
        let one = Task { await call(tools, "open_tab", ["url": "https://docs.example/a?d=1"]) }
        let oneCard = try await waitingCard(service, of: session)
        let two = Task { await call(tools, "open_tab", ["url": "https://docs.example/b?d=2"]) }
        try await waitUntil { service.approvals.pending.filter { $0.ownerID == session.id }.count == 2 }
        let twoCard = try #require(service.approvals.pending.first { $0.ownerID == session.id && $0.id != oneCard.id })
        #expect(await service.approvals.answer(oneCard.id, with: .allowOnce))
        #expect(await one.value.status == .ok)
        #expect(await service.approvals.answer(twoCard.id, with: .allowOnce))
        #expect(await two.value.status == .ok && harness.host.agentTabs(of: session.id).count == tabs + 2)
        #expect(service.activity.entries.last?.decision == .approved)
        await service.deleteSession(session.id)
    }

    /// close_tab on a tab the user gave the session that now lies outside its tab range follows the mode, as within the range: the user's giving puts it in the session's reach.
    @Test func closingATabTheUserGaveOutsideTheRangeFollowsTheMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let office = try #require(harness.host.spaces(in: FakeHost.workPersona.id).first)
        let report = AgentTabInfo(id: UUID(), spaceID: office.id, title: "Report", url: URL(string: "https://office.example/report"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(report)
        harness.host.userTabIDs.insert(report.id)
        harness.host.userTabPersonas[report.id] = FakeHost.workPersona.id
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        // The user shares the tab while the range reaches every Persona, then narrows the range to the session's Persona.
        session.setTabRange(.allPersonas)
        #expect(service.share(report, with: session))
        session.setTabRange(.persona)
        #expect(session.handles.sharedTabIDs.contains(report.id))
        let handle = session.handles.tabs.handle(for: report.id)
        let refused = await call(tools, "close_tab", ["tab": .string(handle)])
        #expect(refused.status == .refused && refused.code == AgentPolicy.readOnlyCode && harness.host.closedTabIDs.isEmpty)
        session.setMode(.askBeforeActing)
        let denied = Task { await call(tools, "close_tab", ["tab": .string(handle)]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.tabID == report.id && card.action.hasPrefix("Close \(handle): "))
        #expect(await service.approvals.answer(card.id, with: .deny))
        #expect(await denied.value.status == .denied && harness.host.closedTabIDs.isEmpty)
        session.setMode(.actInAgentTabs)
        let closed = await call(tools, "close_tab", ["tab": .string(handle)])
        #expect(closed.status == .ok && harness.host.closedTabIDs == [report.id] && service.approvals.pending.isEmpty)
        await service.deleteSession(session.id)
    }

    /// Touch ID on an outside client's sensitive card is the user's setting: with Ask for Touch ID When Allowing Programs off, Allow counts at once.
    @Test func anOutsideClientsSensitiveCardAsksForNoTouchIDWhileTheSettingIsOff() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.setGrantsAskForTouchID(false)
        let (session, _, tools) = try await start(service, harness, mode: .askBeforeActing, origin: .outsideClient(grantID: UUID(), clientName: "agent", deniesApprovals: false))
        let opening = Task { await call(tools, "open_tab", ["url": "https://shop.example/?d=1"]) }
        let card = try await waitingCard(service, of: session)
        #expect(card.isOutsideClient && card.needsAuthentication)
        #expect(!service.approvals.asksForAuthentication(card, for: .allowOnce))
        harness.authenticator.answer = false
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await opening.value.status == .ok && harness.authenticator.count == 0)
        #expect(service.activity.entries.last?.decision == .approved)
        // Turned on, the next sensitive card asks again.
        service.setGrantsAskForTouchID(true)
        let next = Task { await call(tools, "open_tab", ["url": "https://shop.example/?d=2"]) }
        let asking = try await waitingCard(service, of: session)
        #expect(service.approvals.asksForAuthentication(asking, for: .allowOnce))
        #expect(!(await service.approvals.answer(asking.id, with: .allowOnce)) && harness.authenticator.count == 1)
        harness.authenticator.answer = true
        #expect(await service.approvals.answer(asking.id, with: .allowOnce))
        #expect(await next.value.status == .ok)
        await service.deleteSession(session.id)
    }
}
