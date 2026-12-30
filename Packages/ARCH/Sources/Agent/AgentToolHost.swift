// The tool host checks and runs every tool call for every client (agent decision 5).
// An outside grant can use catalog, session, list, `guide`, tab, reading, snapshot, screenshot, action, and user-request tools.
// `AgentPageTools.swift` holds snapshots, screenshots, and actions; `AgentTrustedInput.swift` sends their trusted input; `AgentUserTools.swift` handles cards and `rename_tab` (P19).
// The host passes the events since the client's previous call, and applies limits and `AgentPolicy` rules. In-app calls use the same path with a site scope (P13), agent folder, and panel cards.
// An outside call waiting for the user returns `approvalPending` after 45 seconds; `approval_wait` takes its result. An in-app call waits on its card.
import AgentControl
import ARCHEngine
import Foundation

/// Checks and runs the tool calls of every client against the browser host.
@MainActor struct AgentToolHost {
    /// The tools this build runs; `tools/list` lists only these, and the others answer that they are not available yet.
    nonisolated static let servedTools = ["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot", "click", "type", "fill_input", "press",
                              "select_option", "scroll", "hover", "drag", "run_script", "read_cookies", "set_cookie", "delete_cookies", "choose_files", "answer_sign_in", "answer_dialog", "wait_for", "list_downloads", "search_history", "ask_user", "request_approval", "hand_to_user", "approval_wait", "guide",
                              "list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab",
                              "create_space", "rename_space", "delete_space", "show_space", "add_favorite", "remove_favorite", "move_favorite",
                              "show_tab", "reopen_closed_tab", "split_view", "end_split_view", "set_tab_engine",
                              "control_media", "set_appearance", "list_files", "read_file", "write_file", "run_command", "install_plugin", "watch_tab", "list_watches", "unwatch"]
        + areaTools.map(\.name)

    /// The tools of the catalog's areas, each run by its own file: plugins (`AgentPluginManageTools.swift`), storage (`AgentStorageTools.swift`), Arch's state (`AgentAppTools.swift`), history, downloads, and agent sessions (`AgentHistoryTools.swift`), settings (`AgentSettingsTools.swift`), hooks (`AgentHookTools.swift`), and network (`AgentNetworkTools.swift`).
    nonisolated static let areaTools = AgentToolCatalog.pluginTools + AgentToolCatalog.storageTools + AgentToolCatalog.appTools + AgentToolCatalog.historyTools
        + AgentToolCatalog.settingsTools + AgentToolCatalog.grantTools + AgentToolCatalog.hookTools + AgentToolCatalog.networkTools

    let host: any AgentBrowserHost
    var now: () -> Date = Date.init
    /// How long `navigate` and `open_tab` wait for the document (docs/agents.md, Tools ▸ Limits).
    let loadWait = TimeInterval(AgentLimits.toolWaitSeconds)
    /// How long the page may take to answer a read or a script before the call says it does not respond.
    let scriptWait: TimeInterval = 10
    /// Installs a plugin folder in a Persona, as the app does for install_plugin.
    var pluginInstaller: ((_ folder: URL, _ personaID: UUID) async -> Result<AgentInstalledPlugin, AgentPluginRefusal>)?
    /// The settings tools' side of the app (`AgentSettingsTools.swift`), which the app shell gives the service; a host that conforms itself serves when none is given.
    var settingsHost: (any AgentSettingsHost)?
    /// The agents' service, whose grants Settings ▸ Automation ▸ Other Programs lists and changes, for the grant tools (`AgentSettingsTools+Grants.swift`).
    weak var grantService: AgentService?
    /// The hook registry, which the hook tools reach through `AgentHookManaging` (`AgentHookTools.swift`).
    var hookRegistrar: (any AgentHookRegistrar)?
    /// Gives a plugin that install_plugin installed the browser access the installing session's mode implies, unless it already has a grant in that Persona; says whether the plugin has one afterwards.
    var pluginGrantor: ((_ choice: AgentPluginGrantChoice, _ plugin: AgentInstalledPlugin, _ personaID: UUID, _ spaceID: UUID) async -> Bool)?
    /// The cards that wait for the user, which the service shows in the agent panel.
    var approvals = AgentApprovals()
    /// How long an outside client's call waits for the user before it answers `approvalPending`, and how long a card stays open (docs/agents.md, Tools ▸ Limits). An in-app session's call waits on its card until the card ends, which the service gives the in-app approval wait.
    var answerWait = TimeInterval(AgentLimits.callAnswerSeconds)
    var approvalWindow = TimeInterval(AgentLimits.outsideApprovalDefaultMinutes * 60)
    /// When an in-app session's call stops waiting for the user, from its arrival: its cards and its wait while the session is taken over share this time, which stays below the tool timeout of the user's CLI (docs/agents.md, Tools ▸ Limits).
    var callDeadline: Date?
    /// Where `hand_to_user` shows a page the agent opened (`AgentSettings.handOffPlace`).
    var handOffPlace = AgentHandOffPlace.agentPanel
    /// After an action, how long the host waits for a load it started, and the pause after it.
    let settleWait: TimeInterval = 3
    let settlePause: TimeInterval = 0.3
    /// How long trusted input's first event may take to reach the target check before the action is `stale` and the tab acts through DOM events (docs/agents.md, Actions).
    let inputCheckWait: TimeInterval = 2
    /// The connection the call came on, which its cards name so that they end when the client leaves.
    var connectionID: UUID?
    /// The call's request ID on its connection, which a client's `tools/cancel` names.
    var callID: Int?
    var acting: AgentActingState?
    /// Keeps the Mac awake for `set_keep_awake` (`AgentKeepAwake.swift`).
    var keepAwake: AgentKeepAwake?
    var actingOwnerID: UUID?
    var actingName = ""
    var actingCallID: UUID?
    var actingInTurn = false
    var actingCall: AgentCallBox?
    var actingIsCurrent: () -> Bool = { true }

    /// Starts a visual activity lease only once a tool reaches an authorized page operation.
    func beginActing(on tabID: UUID, usesPage: Bool = true, mayAnswer: Bool = true, drivesPage: Bool = false) -> UUID? {
        guard !Task.isCancelled, actingIsCurrent(), let actingOwnerID, let actingCallID else { return nil }
        actingCall?.tabID = tabID
        return acting?.begin(tabID: tabID, ownerID: actingOwnerID, name: actingName, connectionID: connectionID, callID: actingCallID,
                             belongsToTurn: actingInTurn && usesPage, mayAnswer: mayAnswer, drivesPage: drivesPage)
    }

    /// Before a click in one of the user's tabs: a file chooser that the page opens there afterwards, also once the call's glow ended, goes to this client (`AgentActingState.expectFileChooser(on:ownerID:documentID:)`, P7).
    func expectFileChooser(after tab: AgentTabInfo) {
        guard tab.agentOwnerID == nil, actingIsCurrent(), let actingOwnerID else { return }
        acting?.expectFileChooser(on: tab.id, ownerID: actingOwnerID, documentID: tab.documentID)
    }

    /// What a call did, for the result, the activity log, and the agent panel.
    struct Outcome {
        var result: AgentToolResult
        /// The page's site for the activity log, a host at most.
        var site: String?
        /// The tab whose load the call waited for and reported, whose load events it leaves out.
        var reportedTabID: UUID?
        /// The step in English, for task events and the activity log, such as "Click “Next” on example.org".
        var step: String?
        /// The step as the agent panel shows it, in the language Arch runs in; nil shows `step`.
        var shownStep: String?
        /// How the user decided, for the activity log, when a card asked.
        var decision: AgentActivityEntry.Decision?
        /// For `approvalPending`, the call that goes on, whose outcome the service records when it comes.
        var waitingCall: AgentCallBox?
        /// Whether the call did something, even when it then failed, such as a script that started before its page went away; such a result stays when the turn ends.
        var ran = false
        /// Runs once the caller has recorded the outcome, such as Relaunch, which quits Arch.
        var afterRecord: (@MainActor () -> Void)?
        /// For `approval_wait`, the call it took the outcome of, whose held `afterRecord` the caller runs after its reply.
        var waitedCall: AgentCallBox?
    }

    /// Every served tool in catalog order, for `tools/list` before a grant, since the grant sheet may allow any of them.
    static var toolsBeforeGrant: [AgentTool] {
        AgentToolCatalog.tools.filter { servedTools.contains($0.name) }
    }

    /// The served tools that a grant of `level` with `scopes` can ever call, in catalog order, for `tools/list`: Read Only leaves out interactions other than `scroll` and `hover` and sensitive steps, and `search_history` needs its scope.
    static func tools(for level: AgentAccessLevel, scopes: AgentGrantScopes, served: [String] = servedTools) -> [AgentTool] {
        AgentToolCatalog.tools.filter { tool in
            guard served.contains(tool.name) else { return false }
            if tool.traits.contains(.needsHistoryScope), !scopes.searchHistory { return false }
            return level != .readOnly || !AgentPolicy.readOnlyRefuses(tool)
        }
    }

    /// Runs a call for an outside client's grant.
    func run(_ call: AgentToolCall, for grant: AgentGrant, state: AgentGrantState) async -> Outcome {
        await run(call, for: AgentToolClient(grant: grant), state: state)
    }

    /// Runs a call for a grant or an in-app session, as a task the client's state keeps until it ends, so that Stop, Stop All Agents, revocation, expiry, the connection's close, and a session's turn ending cancel it (`AgentGrantState.cancelCalls(onConnection:)`). A call that still waits for the user after `answerWait` answers `approvalPending` with a handle, under which it goes on until `approval_wait` takes its result; an in-app session's call waits on its card instead, for at most the in-app approval wait.
    func run(_ call: AgentToolCall, for client: AgentToolClient, state: AgentGrantState) async -> Outcome {
        state.acting = acting
        state.actingOwnerID = client.id
        if call.name == "approval_wait" { return await approvalWait(call, for: client, state: state) }
        let box = AgentCallBox(connectionID: connectionID, callID: callID)
        box.tabID = call.arguments["tab"]?.stringValue.flatMap { state.handles.tabs.id(for: $0) }
        state.runningCalls.append(box)
        box.task = Task {
            let outcome = await runNow(call, for: client, state: state, box: box)
            state.runningCalls.removeAll { $0 === box }
            box.finish(outcome)
        }
        while true {
            if await Self.wait(for: box, seconds: answerWait), let outcome = box.outcome { return outcome }
            // A caller that was cancelled stops the call too; a card it waited on records a denial.
            if Task.isCancelled {
                var ended = Self.ended
                if box.approvalID != nil { ended.decision = .denied }
                box.task?.cancel()
                acting?.clear(callID: box.activityID)
                return ended
            }
            // An in-app session's call never answers before its card does.
            guard client.session == nil, client.runScope == nil, let approvalID = box.approvalID, approvals.isPending(approvalID) else { continue }
            let handle = state.handles.approvals.handle(for: approvalID)
            state.pendingCalls[handle] = box
            var pending = Self.pending(handle, tool: call.name)
            pending.waitingCall = box
            return pending
        }
    }

    /// `approval_wait`: the result of a call that answered `approvalPending`, once it has one, or `approvalPending` again after `answerWait`.
    private func approvalWait(_ call: AgentToolCall, for client: AgentToolClient, state: AgentGrantState) async -> Outcome {
        if let refusal = precheck(call, client, state: state) { return refusal }
        let handle = call.arguments["approval"]?.stringValue ?? ""
        guard let box = state.pendingCalls[handle] else { return Self.error("notFound", "No call of this client waits under \(handle).") }
        // While this call waits, the call's own record holds what waits for it, such as Relaunch, for this call's caller to run after the reply.
        box.waiters += 1
        _ = await Self.wait(for: box, seconds: answerWait)
        box.waiters -= 1
        guard var outcome = box.outcome else { return Self.pending(handle, tool: "approval_wait") }
        state.pendingCalls[handle] = nil
        outcome.afterRecord = nil
        outcome.waitedCall = box
        return outcome
    }

    /// The answer of a call that the client's work ending cancelled: Stop, Stop All Agents, a revocation, expiry, or its connection's close. Such a call runs no further step and opens no card.
    static var ended: Outcome {
        Outcome(result: AgentToolResult(status: .denied, code: "ended", text: "The client's work in Arch ended, so the step did not run."))
    }

    /// The answer of a call that waits for the user, which names its approval as the protocol carries it, for `arch-mcp`, which tells the agent to call `approval_wait`, and in `structured` for `arch-cli --json`.
    static func pending(_ handle: String, tool: String) -> Outcome {
        Outcome(result: AgentToolResult(status: .approvalPending, content: [.text("\(tool) waits for the user in Arch; call approval_wait with approval \(handle).")],
                                        structured: ["approval": .string(handle)], approval: handle), step: nil)
    }

    /// Runs a call now and adds the events since the client's previous call.
    private func runNow(_ call: AgentToolCall, for client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let start = state.lastSequence
        // Resolve before running: closing the tab removes its privacy marker from the browser host.
        let privateTab = call.arguments["tab"]?.stringValue.flatMap(state.handles.tabs.id(for:))
            .flatMap { host.tabs(withIDs: [$0]).first }?.isPrivate == true
        let privateOpen = call.name == "open_tab" && call.arguments["private"] == .bool(true)
        var tools = self
        tools.actingOwnerID = client.id
        tools.actingName = client.name
        tools.actingCallID = box.activityID
        if let session = client.inAppSession {
            // Stop closes the turn to new questions before the runner reports its end.
            tools.actingInTurn = session.isTurnRunning && session.acceptsQuestions
        }
        tools.actingCall = box
        tools.actingIsCurrent = { client.isCurrent }
        var outcome = await tools.outcome(of: call, for: client, state: state, box: box)
        if outcome.decision == nil { outcome.decision = box.pluginDecision }
        // The owner still receives the result in memory; durable activity keeps only the tool and decision.
        if privateTab || privateOpen { outcome.site = nil }
        // A result that would still pass its limit, as a page's very long address can make one, says so in its place, so that no result takes a client's connection past the frame limit.
        if outcome.result.text.utf8.count > AgentLimits.resultTextBytes { outcome.result = Self.tooLong(outcome.result, tool: call.name) }
        if call.name != "fill_input" { attachEvents(to: &outcome, since: start, state: state) }
        return outcome
    }

    /// The bytes a result leaves, within its limit, for the sentences around a page's text and for the events.
    static let resultRoom = 2_000

    /// The checks before any tool runs: a tool of the catalog and arguments its parameters allow.
    private func precheck(_ call: AgentToolCall, _ client: AgentToolClient, state: AgentGrantState) -> Outcome? {
        guard let tool = AgentToolCatalog.tool(named: call.name) else {
            return Self.error("unknownTool", "Arch has no tool named \(call.name).")
        }
        // The harness checks guide's arguments itself, so an unknown topic is answered with the topic names, as arch-cli guide answers it, and a null topic gives the guide.
        if tool.name != "guide", let problem = Self.problem(with: call.arguments, for: tool) {
            return Self.error("invalidArguments", problem)
        }
        return nil
    }

    private func outcome(of call: AgentToolCall, for client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        if let refusal = precheck(call, client, state: state) { return refusal }
        guard let tool = AgentToolCatalog.tool(named: call.name) else { return Self.error("unknownTool", "Arch has no tool named \(call.name).") }
        if client.pluginLevel != nil, call.name == "close_tab",
           let id = call.arguments["tab"]?.stringValue.flatMap({ state.handles.tabs.id(for: $0) }),
           let tab = host.tabs(withIDs: [id]).first, tab.agentOwnerID == nil {
            guard mayNavigate(tab, client), isInScope(tab, client) else { return Outcome(result: Self.refusal(.p17, AgentPolicy.entry(.p17).sentence)) }
            if let refusal = await approvePluginMutation(call.name, arguments: call.arguments, tab: tab, client: client, box: box) { return refusal }
        }
        let arguments = call.arguments
        // A tab of the client's without its page, as a user's tab after relaunch or unloading, gets its page first, so that the tool reads or acts on the page and not on a stand-in that has none.
        if tool.name != "close_tab", let id = arguments["tab"]?.stringValue.flatMap({ state.handles.tabs.id(for: $0) }),
           let tab = host.tabs(withIDs: [id]).first, !tab.isLoaded, tab.url != nil, mayStillRead(tab, client, state: state) {
            let activity = beginActing(on: id, mayAnswer: false, drivesPage: true)
            await host.loadPage(of: id)
            acting?.finish(activity)
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        }
        let shared = arguments["scope"]?.stringValue == "shared"
        switch tool.name {
        case "session_info": return Outcome(result: client.session != nil ? sessionInfo(ofSession: client, handles: &state.handles) : sessionInfo(client, state: state))
        case "list_spaces": return Outcome(result: client.session != nil ? listSpaces(ofSession: client, handles: &state.handles) : listSpaces(client, state: state))
        case "list_tabs" where arguments["scope"]?.stringValue == "all":
            return Outcome(result: listAllTabs(client, handles: &state.handles))
        case "list_tabs": return Outcome(result: client.session != nil ? listTabs(shared: shared, ofSession: client, handles: &state.handles) : listTabs(shared: shared, client, state: state))
        case "open_tab": return await openTab(arguments, client, state: state, box: box)
        case "navigate": return await navigate(arguments, client, state: state, box: box)
        case "close_tab": return await closeTab(arguments, client, state: state, box: box)
        case "read_text": return await readText(arguments, client, state: state)
        case "wait_for": return await waitFor(arguments, client, state: state)
        case "run_script": return await runScript(arguments, client, state: state, box: box)
        case "read_cookies": return await readCookies(arguments, client, state: state)
        case "choose_files": return await chooseFiles(arguments, client, state: state, box: box)
        case "answer_sign_in": return await answerSignIn(arguments, client, state: state, box: box)
        case "answer_dialog": return await answerDialog(arguments, client, state: state, box: box)
        case "list_files": return listFiles(arguments)
        case "read_file": return await readFile(arguments, client)
        case "write_file": return await writeFile(arguments, client, box: box)
        case "run_command": return await runCommand(arguments, client, box: box)
        case "install_plugin": return await installPlugin(arguments, client, box: box)
        case "set_cookie": return await setCookie(arguments, client, state: state, box: box)
        case "delete_cookies": return await deleteCookies(arguments, client, state: state, box: box)
        case "list_downloads": return listDownloads(client)
        case "search_history": return await searchHistory(arguments, client)
        case "snapshot": return await snapshot(arguments, client, state: state, box: box)
        case "screenshot": return await screenshot(arguments, client, state: state, box: box)
        case "click", "type", "fill_input", "press", "select_option", "scroll", "hover", "drag": return await act(tool.name, arguments, client, state: state, box: box)
        case "request_tab": return await requestTab(arguments, client, state: state, box: box)
        case "ask_user": return await askUser(arguments, client, box: box)
        case "request_approval": return await requestApproval(arguments, client, state: state, box: box)
        case "hand_to_user": return await handToUser(arguments, client, state: state, box: box)
        case "rename_tab": return await renameTab(arguments, client, state: state, box: box)
        case "guide": return Outcome(result: AgentHarness.guideResult(arguments: arguments, inSession: client.session != nil))
        case "begin_stage":
            guard let title = arguments["title"]?.stringValue.map(AgentStage.title(from:)), !title.isEmpty else { return Self.error("invalidArguments", "begin_stage needs a title.") }
            return Outcome(result: AgentToolResult(status: .ok, text: "The panel now lists your steps under \u{201C}\(title)\u{201D}."))
        case let name where Self.sidebarToolNames.contains(name): return await sidebarTool(name, arguments, client, state: state, box: box)
        case let name where AgentToolCatalog.pluginTools.contains(where: { $0.name == name }): return await pluginTool(name, arguments, client, state: state, box: box)
        case let name where AgentToolCatalog.storageTools.contains(where: { $0.name == name }): return await storageTool(name, arguments, client, state: state, box: box)
        case "set_keep_awake": return await setKeepAwake(arguments, client, box: box)
        case let name where AgentToolCatalog.appTools.contains(where: { $0.name == name }): return await appTool(name, arguments, client, state: state, box: box)
        case let name where AgentToolCatalog.historyTools.contains(where: { $0.name == name }): return await historyTool(name, arguments, client, state: state, box: box)
        case let name where AgentToolCatalog.settingsTools.contains(where: { $0.name == name }): return await settingsTool(name, arguments, client, state: state, box: box)
        case let name where AgentToolCatalog.grantTools.contains(where: { $0.name == name }): return await grantTool(name, arguments, client, box: box)
        case let name where AgentToolCatalog.hookTools.contains(where: { $0.name == name }): return await hookTool(name, arguments, client, state: state, box: box)
        case let name where AgentToolCatalog.networkTools.contains(where: { $0.name == name }): return await networkTool(name, arguments, client, state: state, box: box)
        default: return Self.notAvailable("This build of Arch does not run \(tool.name) yet.")
        }
    }

    /// Checks the arguments against the tool's parameters, as its schema states them: no unknown names, the required ones present, and values of the right kind.
    static func problem(with arguments: [String: AgentJSON], for tool: AgentTool) -> String? {
        if tool.name == "fill_input" {
            guard let input = arguments["input"]?.stringValue, AgentInputKind.isReference(input),
                  Set(arguments.keys) == ["tab", "ref", "input"] else { return "fill_input needs tab, ref and a reference from provide-input." }
        }
        for name in arguments.keys.sorted() where !tool.parameters.contains(where: { $0.name == name }) {
            return "\(tool.name) takes no argument named \(name)."
        }
        for parameter in tool.parameters {
            guard let value = arguments[parameter.name] else {
                if parameter.isRequired { return "\(tool.name) needs \(parameter.name)." }
                continue
            }
            switch parameter.kind {
            case .choice(let choices):
                guard let text = value.stringValue, choices.contains(text) else { return "\(parameter.name) must be one of \(choices.joined(separator: ", "))." }
            case .string:
                guard value.stringValue != nil else { return "\(parameter.name) must be text." }
            case .boolean:
                guard case .bool = value else { return "\(parameter.name) must be true or false." }
            case .integer:
                guard case .number(let number) = value, Int(exactly: number) != nil else { return "\(parameter.name) must be a whole number representable by this Mac." }
                if let minimum = parameter.minimum, number < Double(minimum) { return "\(parameter.name) must be at least \(minimum)." }
                if let maximum = parameter.maximum, number > Double(maximum) { return "\(parameter.name) must be at most \(maximum)." }
            case .list(let choices):
                guard case .array(let items) = value, !items.isEmpty, items.allSatisfy({ $0.stringValue != nil }) else { return "\(parameter.name) must be a list of text." }
                if let choices {
                    for var item in items.compactMap(\.stringValue) {
                        if parameter.name == "weekdays" { item = item.lowercased() }
                        if parameter.name == "tab_kinds", item == "smallWindow" { item = "small-window" }
                        guard choices.contains(item) else { return "\(parameter.name) must contain only \(choices.joined(separator: ", "))." }
                    }
                }
            }
            if let pattern = parameter.pattern, let text = value.stringValue, text.range(of: pattern, options: .regularExpression) == nil {
                return "\(parameter.name) must look like t1."
            }
        }
        return nil
    }

    // MARK: Session and lists

    private func sessionInfo(_ client: AgentToolClient, state: AgentGrantState) -> AgentToolResult {
        let persona = personaName(of: client)
        let space = space(of: client)
        let spaceHandle = space.map { state.handles.spaces.handle(for: $0.id) }
        let openTabs = host.agentTabs(of: client.id).count
        let asks = client.pluginAutomaticallyApproves ? ["Your plugin grant approves permitted steps automatically. A question, a handoff, a tab request, or a file choice ends at once as not answered, so your work never waits for the user."] : Self.whatAsks(client.level)
        // A Persona's place reads as "Persona / Space" (Personas, history, and permissions).
        let place = space.map { "\(persona) / \($0.name) (\(spaceHandle ?? ""))" } ?? "the \(persona) Persona"
        var lines = ["This client has \(client.level.title) access in \(place)."]
        if let scope = client.grantScope {
            let personas = scope.personaIDs == nil ? "all Personas" : allowedPersonas(for: client).map(\.name).joined(separator: ", ")
            let spaces = scope.spaceIDs == nil ? "all spaces" : "the selected spaces"
            lines.append("Granted scope: \(personas), \(spaces). list_spaces gives the destinations available now; open_tab accepts their space handles.")
        }
        lines.append("Site scope: none. An outside client navigates freely in its own agent tabs, which open in its agent folder \u{201C}\(client.folderName)\u{201D}.")
        lines.append("Agent tabs: \(openTabs == 0 ? "none" : String(openTabs)) open.")
        lines.append(contentsOf: asks)
        let structured: AgentJSON = [
            "mode": .string(client.pluginLevel?.rawValue ?? client.level.rawValue),
            "approvals": .string(client.pluginAutomaticallyApproves ? "automatic" : "ask"),
            "persona": .string(persona),
            "space": space.map { ["handle": .string(spaceHandle ?? ""), "name": .string($0.name)] } ?? .null,
            "siteScope": .null,
            "agentTabs": .number(Double(openTabs)),
            "asks": .array(asks.map(AgentJSON.string)),
            "scopes": ["searchHistory": .bool(client.scopes.searchHistory), "startTasks": .bool(client.scopes.startTasks)],
        ]
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: structured)
    }

    /// What asks the user or is refused at each level, for an outside client (docs/agents.md, Modes).
    static func whatAsks(_ level: AgentAccessLevel) -> [String] {
        let interactions: String
        switch level {
        case .readOnly: interactions = "Interactions other than scroll and hover are refused, and so are request_approval, run_script, the cookie changes, choose_files, answer_sign_in, answer_dialog, and a page's downloads, file choosers, dialogs, and links to other apps."
        case .askBeforeActing: interactions = "Each interaction asks the user first, and so do submissions, purchases, personal data, the files choose_files gives a page's file chooser, its permission requests, its downloads, and its links to other apps. You answer a page's dialogs, passkey requests, and account choosers with answer_dialog and an HTTP sign-in with answer_sign_in; Arch asks the user once on a card, then gives your answer."
        case .actInAgentTabs: interactions = "Interactions in your own agent tabs run without asking, also on sites outside the scope: you type into password, code, and payment fields, solve bot checks, answer a page's file chooser with choose_files, its dialogs, passkey requests, and account choosers with answer_dialog, and an HTTP sign-in with answer_sign_in, and Arch grants permission requests. Actions in a tab the user shared for acting run without asking too, and so does the file chooser your click opens there."
        case .alwaysAllow: interactions = "The user chose Always Allow: nothing asks. You act without asking in every tab of the Personas and spaces of your grant as well as your agent tabs, with no sharing needed: call list_tabs with scope all for their handles. Interactions run without asking in every one of them, you type into password, code, and payment fields, solve bot checks, answer a page's file chooser with choose_files, its dialogs, passkey requests, and account choosers with answer_dialog, and an HTTP sign-in with answer_sign_in, and Arch grants permission requests. Call request_approval only when you are unsure the user wants a step."
        }
        return [
            "Reading and navigating in your own agent tabs run without asking. \(interactions)",
            "Arch refuses only tabs you were not given: you open and read any site, a local file, or an engine's internal page as the mode allows. Downloads and links to other apps are refused in Read Only, ask the user in Ask Before Acting, and go ahead in the other modes. list_tabs with scope all lets you read every tab of your grant's Personas and spaces\(level == .alwaysAllow ? "" : "; to act in one of the user's tabs, call request_tab with access act"). list_files and read_file read files on this Mac in every level; write_file, run_command, and install_plugin are refused in Read Only, ask in Ask Before Acting, and run in the other levels. When a step needs something only the user has, call hand_to_user.",
        ]
    }

    private func listSpaces(_ client: AgentToolClient, state: AgentGrantState) -> AgentToolResult {
        let spaces = allowedSpaces(for: client)
        let agentTabs = host.agentTabs(of: client.id)
        var rows: [AgentJSON] = []
        var lines: [String] = []
        for space in spaces {
            let handle = state.handles.spaces.handle(for: space.id)
            let count = agentTabs.filter { $0.spaceID == space.id }.count
            var row: [String: AgentJSON] = ["handle": .string(handle), "name": .string(space.name), "agentTabs": .number(Double(count))]
            let persona = allowedPersonas(for: client).first { host.spaces(in: $0.id).contains { $0.id == space.id } }?.name
            if client.grantScope != nil { row["persona"] = persona.map(AgentJSON.string) }
            rows.append(.object(row))
            let place = client.grantScope != nil ? "\(persona ?? "") / \(space.name)" : space.name
            lines.append("\(handle)  \(place)  \(count == 1 ? "1 agent tab" : "\(count) agent tabs")")
        }
        let persona = personaName(of: client)
        let summary = client.grantScope != nil ? "This grant allows \(spaces.count == 1 ? "1 space" : "\(spaces.count) spaces")."
            : spaces.isEmpty ? "The \(persona) Persona has no spaces." : "The \(persona) Persona has \(spaces.count == 1 ? "1 space" : "\(spaces.count) spaces")."
        let list = Self.fitted(summary, lines, rows, noun: "space")
        var structured: [String: AgentJSON] = ["spaces": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return AgentToolResult(status: .ok, text: list.text, structured: .object(structured))
    }

    /// The client's agent tabs, or the tabs the user shared, in sidebar order.
    private func listTabs(shared: Bool, _ client: AgentToolClient, state: AgentGrantState) -> AgentToolResult {
        let candidates = client.pluginLevel != nil ? (shared ? userTabs(for: client) : host.agentTabs(of: client.id) + userTabs(for: client))
            : (shared ? host.tabs(withIDs: Set(state.handles.sharedTabIDs)) : host.agentTabs(of: client.id))
        let tabs = candidates.filter { access(to: $0, client, state: state) != .notTheClients }
        var rows: [AgentJSON] = []
        var lines: [String] = []
        for tab in tabs {
            let handle = state.handles.tabs.handle(for: tab.id)
            var row: [String: AgentJSON] = ["handle": .string(handle)]
            var line = handle
            let reduced = tab.url.map(AgentAddress.reduced)
            let title = Self.pageName(tab.title, url: tab.url)
            row["title"] = .string(title)
            if shared {
                row["host"] = tab.url?.host.map(AgentJSON.string) ?? .null
                line += "  \(title)  \(tab.url?.host ?? "")"
            } else {
                row["url"] = reduced.map { .string($0.absoluteString) } ?? .null
                row["loading"] = .bool(tab.isLoading)
                row["engine"] = .string(tab.engine.rawValue)
                line += "  \(title)  \(reduced?.absoluteString ?? "")\(tab.isLoading ? "  loading" : "")"
            }
            rows.append(.object(row))
            lines.append(line)
        }
        let kind = shared ? "shared" : "agent"
        let summary: String
        switch tabs.count {
        case 0: summary = shared ? "The user has shared no tabs with this client." : "This client has no agent tabs open."
        case 1: summary = "1 \(kind) tab."
        default: summary = "\(tabs.count) \(kind) tabs."
        }
        let list = Self.fitted(summary, lines, rows, noun: "tab")
        var structured: [String: AgentJSON] = ["scope": .string(kind), "tabs": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return AgentToolResult(status: .ok, text: list.text, structured: .object(structured))
    }

    /// A list result's text and rows within the result's limit, with room for the events: the last rows go while the text is too long, as with long addresses, and a last line and `limits` say how many.
    static func fitted(_ summary: String, _ lines: [String], _ rows: [AgentJSON], noun: String) -> (text: String, rows: [AgentJSON], limits: AgentJSON?) {
        // The last line takes at most 100 bytes.
        let room = AgentLimits.resultTextBytes - resultRoom - 100
        var used = summary.utf8.count
        var kept = 0
        for line in lines {
            used += line.utf8.count + 1
            guard used <= room else { break }
            kept += 1
        }
        let left = lines.count - kept
        guard left > 0 else { return (([summary] + lines).joined(separator: "\n"), rows, nil) }
        let note = "\(left) more \(left == 1 ? noun : "\(noun)s") left out to keep the result within its limit."
        return (([summary] + lines.prefix(kept) + [note]).joined(separator: "\n"), Array(rows.prefix(kept)),
                ["resultTextBytes": .number(Double(AgentLimits.resultTextBytes)), "leftOut": .number(Double(left))])
    }

    // MARK: Navigation

    private func openTab(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        // Nobody could see, keep, or close a hidden tab that stays.
        if arguments["hidden"] == .bool(true), arguments["no_time_limit"] == .bool(true) { return Self.error("invalidArguments", "open_tab takes hidden or no_time_limit, not both.") }
        let url: URL
        var isWritten = false
        if let ref = arguments["ref"]?.stringValue {
            if arguments["url"] != nil { return Self.error("invalidArguments", "open_tab takes url or ref, not both.") }
            guard let handle = arguments["tab"]?.stringValue else { return Self.error("invalidArguments", "open_tab needs tab, the tab whose snapshot holds ref.") }
            switch link(ref, in: handle, client, state: state) {
            case .value(let followed): url = followed
            case .outcome(let failure): return failure
            }
        } else {
            if arguments["tab"] != nil { return Self.error("invalidArguments", "open_tab takes tab only with ref.") }
            guard let text = arguments["url"]?.stringValue else { return Self.error("invalidArguments", "open_tab needs url or ref.") }
            if let page = host.internalPageAddress(text) { return await showInternalPage(page, client, box: box) }
            switch writtenAddress(text) {
            case .value(let written): url = written
            case .outcome(let refusal): return refusal
            }
            isWritten = true
        }
        let destination: AgentSpaceInfo?
        if let handle = arguments["space"]?.stringValue {
            destination = state.handles.spaces.id(for: handle).flatMap { id in allowedSpaces(for: client).first { $0.id == id } }
        } else if let privateID = client.privateSessionID {
            // A private window's session opens its agent tabs in that window's session, which has no spaces.
            destination = AgentSpaceInfo(id: privateID, name: AgentService.privateWindowPlace)
        } else { destination = space(of: client) }
        if destination == nil, arguments["space"] == nil, client.session != nil, client.grantScope == nil, client.tabRange == .space {
            // A session limited to its space reaches no other one once that space is deleted.
            return Self.error("noSpace", "This session's space was deleted, so it has no space to open a tab in.")
        }
        guard let space = destination else { return Self.error("noSpace", "No allowed space matches this destination.") }
        var decision: AgentActivityEntry.Decision?
        if isWritten {
            switch await askAboutWrittenAddress(url, in: nil, handle: nil, client, state: state, box: box) {
            case .value(let answered): decision = answered
            case .outcome(var refusal):
                refusal.site = AgentActivityEntry.site(of: url)
                return refusal
            }
        }
        // A session whose turn ended or that the user took over while the card waited opens nothing, and other calls may have opened tabs meanwhile.
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        if let privateID = client.privateSessionID, space.id == privateID {
            guard client.pluginLevel == nil && client.runScope == nil ? host.hasPrivateSession(privateID) : host.hasPrivatePluginSession(privateID) else { return Self.error("noSpace", "The private window was closed.") }
        } else {
            guard allowedSpaces(for: client).contains(where: { $0.id == space.id }) else { return Self.error("noSpace", "The chosen space is no longer allowed.") }
        }
        let engine = arguments["engine"]?.stringValue.map { $0 == "webkit" ? EngineKind.webKit : EngineKind.chromium }
        let owner = AgentTabOwner(id: client.id, spaceID: space.id, folderName: client.folderName, isPrivate: arguments["private"] == .bool(true),
                                  isHidden: arguments["hidden"] == .bool(true), hasNoTimeLimit: arguments["no_time_limit"] == .bool(true), privateSessionID: space.id == client.privateSessionID ? client.privateSessionID : nil)
        guard let tab = host.openAgentTab(at: url, engine: engine, for: owner) else { return Self.error("noSpace", "Arch could not open an agent tab in this client's space.") }
        client.runScope?.opened(tab)
        let handle = state.handles.tabs.handle(for: tab.id)
        let load = isWritten && client.kind == .inApp ? state.beginWrittenLoad(url, in: tab.id) : nil
        var outcome = await finishLoad(of: tab.id, handle: handle, load: load, client, state: state, box: box, since: AgentTabActivity(), opened: true, address: url, decision: decision)
        outcome.site = AgentActivityEntry.site(of: url)
        return outcome
    }

    private func navigate(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let given = ["url", "ref", "action"].filter { arguments[$0] != nil }
        guard given.count == 1 else { return Self.error("invalidArguments", "navigate takes one of url, ref, or action.") }
        var tab: AgentTabInfo, handle: String
        switch agentTab(arguments["tab"]?.stringValue ?? "", client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        let navigation: AgentNavigation
        if let text = arguments["url"]?.stringValue {
            if let page = host.internalPageAddress(text) { return await showInternalPage(page, client, box: box) }
            switch writtenAddress(text) {
            case .value(let url): navigation = .load(url)
            case .outcome(let refusal): return refusal
            }
        } else if let ref = arguments["ref"]?.stringValue {
            switch link(ref, in: handle, client, state: state) {
            case .value(let url): navigation = .load(url)
            case .outcome(let failure): return failure
            }
        } else {
            switch arguments["action"]?.stringValue {
            case "back":
                guard tab.canGoBack else { return Self.error("navigationFailed", "\(handle) has no page to go back to.") }
                navigation = .back
            case "forward":
                guard tab.canGoForward else { return Self.error("navigationFailed", "\(handle) has no page to go forward to.") }
                navigation = .forward
            default:
                navigation = .reload
            }
        }
        if client.pluginLevel != nil, tab.agentOwnerID == nil {
            var reviewed = arguments
            if case .load(let url) = navigation { reviewed["url"] = .string(url.absoluteString) }
            if let refusal = await approvePluginMutation("navigate", arguments: reviewed, tab: tab, client: client, box: box) { return refusal }
        }
        let written = arguments["url"] != nil
        var decision: AgentActivityEntry.Decision?
        // One of the user's tabs moves as the client's mode or level decides, for an in-app session and an outside client's grant alike; a plugin's grant was decided above.
        if client.pluginLevel == nil, tab.agentOwnerID == nil {
            // In Ask Before Acting, an address that asks under P13 asks once, on its own card, which names the tab.
            var addressAsks = false
            if written, case .load(let url) = navigation, client.level == .askBeforeActing, case .asks = client.inAppSession?.scope.written(url) { addressAsks = true }
            let name = Self.pageName(tab.title, url: tab.url)
            switch await userTabStep(tab, handle: handle, sentence: "Navigate \(handle): \(name)", shown: localized("Navigate the tab \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D}"),
                                     readOnly: "Read Only does not navigate the user's tabs.", asksElsewhere: addressAsks, needsActing: true, client, state: state, box: box) {
            case .value(let answered): decision = answered
            case .outcome(let refusal): return refusal
            }
            switch agentTab(handle, client, state: state) {
            case .value(let resolved): tab = resolved.0
            case .outcome(let failure): return failure
            }
        }
        if written, case .load(let url) = navigation {
            switch await askAboutWrittenAddress(url, in: tab, handle: handle, client, state: state, box: box) {
            case .value(let answered): decision = answered ?? decision
            case .outcome(var refusal):
                refusal.site = AgentActivityEntry.site(of: url)
                return refusal
            }
            // The tab may have closed or left the client while the card waited.
            switch agentTab(handle, client, state: state) {
            case .value(let resolved): tab = resolved.0
            case .outcome(let failure): return failure
            }
        }
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        let before = state.activity(of: tab.id)
        // The navigation replaces the tab's earlier one, whose checks end; a written address's starts its own.
        var load: UUID?
        if client.kind == .inApp {
            if written, case .load(let url) = navigation { load = state.beginWrittenLoad(url, in: tab.id) } else { state.endWrittenLoad(in: tab.id) }
        }
        if tab.agentOwnerID == client.id {
            host.navigate(tab.id, navigation)
        } else if !host.navigatePluginTab(tab.id, navigation) {
            return Self.notAvailable("This tab cannot be navigated by the plugin.")
        }
        var address: URL?
        if case .load(let url) = navigation { address = url }
        var outcome = await finishLoad(of: tab.id, handle: handle, load: load, client, state: state, box: box, since: before, originalDocument: tab.agentOwnerID == client.id ? nil : tab.documentID, opened: false,
                                       history: navigation == .back || navigation == .forward, address: address, decision: decision)
        if case .load(let url) = navigation { outcome.site = AgentActivityEntry.site(of: url) }
        return outcome
    }

    /// How many redirect hops off the scope one call asks the user about before it gives up.
    static let askedHopsPerCall = 3

    /// Waits for the load a call started and answers with it, with the user's decision when a card asked. A sign-in the tab asks for meanwhile ends the wait at once, and the answer names the address that waits for it: `address`, the one the call loads, or else the tab's. A redirect hop of an in-app session's written address (`load`) that the scope stopped (`heldHops`) asks the user with the hop's full address; Allow adds it to the scope and loads it as a written address's navigation of its own, and any other answer ends the call without it. Once the call ends, a hop of its navigation that the scope stops is refused.
    private func finishLoad(of tabID: UUID, handle: String, load: UUID?, _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox, since start: AgentTabActivity, originalDocument: UUID? = nil, opened: Bool,
                            history: Bool = false, address: URL? = nil, decision: AgentActivityEntry.Decision? = nil) async -> Outcome {
        var before = start
        var asked = 0
        var load = load
        var address = address
        var decision = decision
        defer { if let load { state.stopAwaiting(load, in: tabID) } }
        while true {
            let activity = beginActing(on: tabID, drivesPage: true)
            let loaded = await waitForLoad(of: tabID, load: load, client, state: state, since: before, originalDocument: originalDocument)
            acting?.finish(activity)
            if Task.isCancelled { return Self.ended }
            guard let current = load, let question = state.takeHeldHop(of: current, in: tabID) else {
                var outcome = loadOutcome(of: tabID, handle: handle, client, state: state, since: before, originalDocument: originalDocument, didLoad: loaded, opened: opened, history: history, address: address)
                outcome.decision = decision
                return outcome
            }
            load = nil
            guard asked < Self.askedHopsPerCall else {
                var outcome = Self.error("navigationFailed", "\(handle) kept redirecting to sites outside the session's scope, so Arch stopped its navigation.")
                outcome.decision = decision
                return outcome
            }
            asked += 1
            guard let tab = host.tabs(withIDs: [tabID]).first, tab.agentOwnerID == client.id, isInScope(tab, client) else {
                var outcome = loadOutcome(of: tabID, handle: handle, client, state: state, since: before, originalDocument: originalDocument, didLoad: loaded, opened: opened, history: history, address: address)
                outcome.decision = decision
                return outcome
            }
            switch await askAboutAddress(question, in: tab, handle: handle, isHop: true, client, state: state, box: box) {
            case .value(let answered): decision = answered ?? decision
            case .outcome(let refusal): return refusal
            }
            guard !Task.isCancelled, client.isCurrent, let currentTab = host.tabs(withIDs: [tabID]).first,
                  currentTab.agentOwnerID == client.id, isInScope(currentTab, client) else { return Self.ended }
            before = state.activity(of: tabID)
            load = state.beginWrittenLoad(question.url, in: tabID)
            address = question.url
            host.navigate(tabID, .load(question.url))
        }
    }

    /// Rule P13 for an address an in-app session's agent wrote (docs/agents.md, Site scope and navigation): it opens without asking only when the session has seen it, when it is the search engine's results address, or when it is the bare origin of a site in scope; otherwise, in Ask Before Acting, the user decides on a sensitive card. An outside client navigates freely in its own agent tabs. The address may open with the user's decision, nil when no card asked.
    private func askAboutWrittenAddress(_ url: URL, in tab: AgentTabInfo?, handle: String?, _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Resolved<AgentActivityEntry.Decision?> {
        guard client.kind == .inApp, let owner = client.inAppSession, case .asks(let question) = owner.scope.written(url) else { return .value(nil) }
        return await askAboutAddress(question, in: tab, handle: handle, isHop: false, client, state: state, box: box)
    }

    /// A P13 card: the step, the scope's sentence, and the full address with the parts the session has not seen marked. The card is about the address, not the tab's page, so a new page in the tab leaves it waiting. Allow adds the address to the scope, which makes its site part of it, and gives the decision for the activity log; any other answer gives the call's outcome.
    private func askAboutAddress(_ question: AgentAddressQuestion, in tab: AgentTabInfo?, handle: String?, isHop: Bool, _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Resolved<AgentActivityEntry.Decision?> {
        let facts = AgentNavigationFacts(isWritten: true, siteInScope: !question.isOutsideScope, isRedirectHop: isHop)
        guard let owner = client.inAppSession, case .ask(let ask) = AgentPolicy.decide(.navigation(facts), client: client.kind, mode: client.level) else { return .value(nil) }
        let place = handle.map { "in \($0)" } ?? "in a new agent tab"
        // A hop asks only when it leaves the scope; its address may be one a page showed.
        let action = isHop ? "Follow a redirect \(place) to a site outside the session's scope" : "Open an address \(place)"
        var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: ask.rules, isSensitive: ask.isSensitive,
                                 offers: AgentApproval.offers(for: ask), action: action, tabID: tab?.id, tabHandle: handle, site: question.url.host?.lowercased(), exactText: question.url.absoluteString,
                                 connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.displayAction = AgentCardText.address(handle: handle, isHop: isHop)
        card.exactTextNote = question.sentence
        card.addressQuestion = question
        let kind = client.kind
        card.modeDecides = { AgentModeVerdict(AgentPolicy.decide(.navigation(facts), client: kind, mode: $0)) }
        box.approvalID = card.id
        let answer = await request(card, for: client)
        if let ended = answerOutcome(answer, card: card, handle: handle ?? "", client: client) { return .outcome(ended) }
        guard !Task.isCancelled, client.isCurrent else { return .outcome(Self.ended) }
        owner.scope.add(question.url)
        return .value(approvalDecision(card))
    }

    /// An address the agent wrote: a full address with a scheme, and for http and https a host, on any site.
    /// An Arch internal page, such as `flags://`, opens in a user tab of the front window, never in an agent's tab, as the session's mode decides for a step in the user's window: Read Only refuses it; Ask Before Acting asks once on a card; Act in Agent Tabs and Always Allow show it without asking. The settings tools read and change what it shows.
    private func showInternalPage(_ address: String, _ client: AgentToolClient, box: AgentCallBox) async -> Outcome {
        switch AgentModeVerdict.standard(client.level) {
        case .refuses:
            return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: "Read Only does not show \(address) in the user's window."))
        case .asks:
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .reply("")], action: "Show \(address) in the front window", tabID: nil, tabHandle: nil,
                                     site: nil, connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = localized("Show \(address) in the front window")
            card.modeDecides = AgentModeVerdict.standard
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: "", client: client) { return ended }
        case .runs, .skips:
            break
        }
        guard !Task.isCancelled, client.isCurrent, let shown = host.showInternalPage(address) else { return Self.ended }
        return Outcome(result: AgentToolResult(status: .ok,
                                               text: "The front window shows \(shown), an Arch page, in a tab of the user's, as the session's mode allows. list_settings and set_setting read and change what it shows.",
                                               structured: ["page": .string(shown)]))
    }

    private func writtenAddress(_ text: String) -> Resolved<URL> {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), AgentPolicy.isAddress(url) else {
            return .outcome(Self.error("invalidArguments", "url must be a full address with its scheme, such as https://example.org/ or file:///Users/me/notes.html."))
        }
        return .value(url)
    }

    /// The full address of a link that a ref names in the tab's latest snapshot, which a followed link opens without the agent seeing its query (docs/agents.md, Untrusted marking), and stale once the tab shows another document.
    private func link(_ ref: String, in handle: String, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<URL> {
        let tab: AgentTabInfo
        switch readableTab(handle, client, state: state) {
        case .value(let resolved): tab = resolved.0
        case .outcome(let failure): return .outcome(failure)
        }
        guard let record = currentSnapshot(of: tab, state: state), let entry = record.refs[ref] else { return .outcome(Self.stale(handle)) }
        guard let url = entry.href, AgentPolicy.isAddress(url) else { return .outcome(Self.error("notALink", "\(ref) in \(handle) is not a link. Use click for other elements.")) }
        return .value(url)
    }

    /// The tab's latest snapshot while the tab still shows its page.
    func currentSnapshot(of tab: AgentTabInfo, state: AgentGrantState) -> AgentSnapshotRecord? {
        state.snapshots.current(tab, pages: state.activity(of: tab.id).pages)
    }

    static func stale(_ handle: String) -> Outcome {
        Outcome(result: AgentToolResult(status: .stale, code: "stale", text: "The page in \(handle) changed since your last snapshot. Take a new snapshot.", structured: ["tab": .string(handle)]))
    }

    /// Waits until the tab's main frame finishes a document, the tab stops loading, it asks for an HTTP sign-in, which holds the load until someone answers, the scope stops a hop of `load`, or it closes or leaves the client, at most `loadWait`, and says whether one of them happened.
    private func waitForLoad(of tabID: UUID, load: UUID?, _ client: AgentToolClient, state: AgentGrantState, since before: AgentTabActivity, originalDocument: UUID?) async -> Bool {
        var sawLoading = false
        return await Self.poll(for: loadWait) {
            let activity = state.activity(of: tabID)
            let isHeld = load != nil && state.heldHops[tabID]?.loadID == load
            if activity.documents > before.documents || activity.stops > before.stops || activity.signIns > before.signIns || activity.isGone || isHeld { return true }
            guard let tab = host.tabs(withIDs: [tabID]).first else { return true }
            if !mayNavigate(tab, client, state: state) || !isInScope(tab, client) { return true }
            guard let originalDocument else { return false }
            if tab.isLoading { sawLoading = true }
            return !tab.isLoading && (sawLoading || tab.documentID != originalDocument)
        }
    }

    /// The result of a load the call waited for: refused when the tab left the client, that a sign-in holds the load at `address`, or else at the tab's address, when the tab asked for one, an error when no new document came, and otherwise the address and the title.
    private func loadOutcome(of tabID: UUID, handle: String, _ client: AgentToolClient, state: AgentGrantState, since before: AgentTabActivity, originalDocument: UUID?, didLoad: Bool, opened: Bool, history: Bool = false,
                             address pending: URL? = nil) -> Outcome {
        let activity = state.activity(of: tabID)
        guard let tab = host.tabs(withIDs: [tabID]).first else {
            return Outcome(result: AgentToolResult(status: .error, code: "tabNotFound", text: "\(handle) closed before its page loaded."), reportedTabID: tabID)
        }
        guard mayNavigate(tab, client, state: state), isInScope(tab, client) else { return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle)), reportedTabID: tabID) }
        let address = tab.url.map { AgentAddress.reduced($0).absoluteString } ?? ""
        let title = Self.pageName(tab.title, url: tab.url)
        let structured = Self.tabJSON(tab, handle: handle)
        let status: AgentResultStatus
        let text: String
        if activity.signIns > before.signIns, activity.documents == before.documents, tab.isLoading {
            // The engine may still show the previous page's address while the sign-in holds the new one.
            let waiting = (pending ?? tab.url).map { AgentAddress.reduced($0).absoluteString } ?? address
            let answer: String
            switch AgentPolicy.decide(.dialog, client: client.kind, mode: client.level) {
            case .allow: answer = "Answer it with answer_sign_in, or the user answers in Arch; then call wait_for with load."
            case .ask: answer = "Answer it with answer_sign_in, which asks the user once on a card in the panel, or the user answers in Arch; then call wait_for with load."
            default: answer = "The user answers it in Arch; call wait_for with load to wait for the page."
            }
            var structured = structured
            structured["signInWaits"] = true
            structured["pendingUrl"] = .string(waiting)
            return Outcome(result: AgentToolResult(status: .ok, text: "\(opened ? "Opened \(handle) in the background. A sign-in waits there" : "A sign-in waits in \(handle)") before \(waiting) loads: it asks for a user name and password. \(answer)",
                                                   structured: .object(structured)), reportedTabID: tabID)
        } else if !didLoad && (originalDocument == nil || tab.isLoading) {
            status = .ok
            text = "\(handle) is still loading \(address) after \(Self.seconds(loadWait)). Call wait_for with load to wait longer."
        } else if activity.documents == before.documents, originalDocument == nil || originalDocument == tab.documentID, !tab.isLoading, !history {
            status = .error
            text = "\(handle) did not load a new document; it shows \(address)."
        } else {
            status = .ok
            text = opened ? "Opened \(handle) in the background: \(title) at \(address)." : "\(handle) loaded \(title) at \(address)."
        }
        return Outcome(result: AgentToolResult(status: status, code: status == .error ? "navigationFailed" : nil, text: text, structured: .object(structured)), reportedTabID: tabID)
    }

    private func closeTab(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let given = arguments["tab"]?.stringValue ?? ""
        // An in-app session closes a user's tab in its tab range or one the user shared with it, and an outside client's grant one in its granted Personas and spaces or one the user shared with it, as its mode or level decides: Read Only refuses, Ask Before Acting asks on a card, and Act in Agent Tabs and Always Allow close it.
        if client.pluginLevel == nil, let id = state.handles.tabs.id(for: given), let user = closableUserTab(id, client, state: state) {
            return await closeUserTab(user, handle: given, client, state: state, box: box)
        }
        let tab: AgentTabInfo, handle: String
        switch agentTab(given, client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        guard client.isCurrent else { return Self.ended }
        // Another agent's tab is outside the session's reach (P17).
        if client.session != nil, tab.agentOwnerID != client.id {
            return Outcome(result: Self.refusal(.p17, AgentPolicy.entry(.p17).sentence, handle: handle))
        }
        if tab.agentOwnerID == client.id { host.closeAgentTab(tab.id) }
        else if !host.closePluginTab(tab.id) { return Self.notAvailable("This tab cannot be closed by the plugin.") }
        acting?.clear(tabID: tab.id)
        state.endWrittenLoad(in: tab.id)
        return Outcome(result: AgentToolResult(status: .ok, text: "Closed \(handle).", structured: ["tab": .string(handle), "closed": true]), site: tab.url.flatMap(AgentActivityEntry.site(of:)))
    }

    /// A step that navigates or closes one of the user's tabs that the session's tab range reaches or that the user shared with it, as the session's mode decides: Read Only refuses it; Ask Before Acting asks once on a card, unless another card asks about the same step (`asksElsewhere`); Act in Agent Tabs and Always Allow run it without asking. A navigation in Act in Agent Tabs, which acts in a page, runs without asking in a tab the user shared with the session for acting; in another one, which the user has not given it for acting, the card asks first (`needsActing`). The value is the user's decision when a card asked.
    func userTabStep(_ tab: AgentTabInfo, handle: String, sentence: String, shown: String, readOnly: String, asksElsewhere: Bool = false, needsActing: Bool = false,
                     _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Resolved<AgentActivityEntry.Decision?> {
        switch client.level {
        case .readOnly:
            return .outcome(Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: readOnly)))
        case .alwaysAllow:
            return .value(nil)
        case .actInAgentTabs where !needsActing || access(to: tab, client, state: state) == .shared(acting: true):
            return .value(nil)
        case .askBeforeActing where asksElsewhere:
            return .value(nil)
        case .askBeforeActing, .actInAgentTabs:
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .reply("")], action: sentence, tabID: tab.id, tabHandle: handle,
                                     site: tab.url?.host?.lowercased(), connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = shown
            // As above: Act in Agent Tabs runs it without asking unless it needs a tab the user has not given for acting.
            let actsWithoutCard = !needsActing || access(to: tab, client, state: state) == .shared(acting: true)
            card.modeDecides = { mode in
                switch mode {
                case .readOnly: return .refuses
                case .askBeforeActing: return .asks
                case .actInAgentTabs: return actsWithoutCard ? .runs : .asks
                case .alwaysAllow: return .runs
                }
            }
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: handle, client: client) { return .outcome(ended) }
            guard !Task.isCancelled, client.isCurrent else { return .outcome(Self.ended) }
            return .value(approvalDecision(card))
        }
    }

    /// One of the user's tabs that close_tab closes as the mode decides: one the client's tab range or grant reaches, or one the user shared with it, while it is still the user's and in the client's reach.
    private func closableUserTab(_ id: UUID, _ client: AgentToolClient, state: AgentGrantState) -> AgentTabInfo? {
        if let user = reachableUserTabs(client).first(where: { $0.id == id }), user.agentOwnerID == nil { return user }
        guard state.handles.sharedTabIDs.contains(id), let tab = host.tabs(withIDs: [id]).first, tab.agentOwnerID == nil, client.isCurrent, isInScope(tab, client) else { return nil }
        return tab
    }

    /// close_tab on one of the user's tabs: it closes as the user closes it, into the closed tabs the user can reopen, as the mode decides (`userTabStep`).
    private func closeUserTab(_ tab: AgentTabInfo, handle: String, _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let name = Self.pageName(tab.title, url: tab.url)
        let sentence = "Close \(handle): \(name)"
        let decision: AgentActivityEntry.Decision?
        switch await userTabStep(tab, handle: handle, sentence: sentence, shown: localized("Close the tab \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D}"),
                                 readOnly: "Read Only does not close the user's tabs.", client, state: state, box: box) {
        case .value(let answered): decision = answered
        case .outcome(let refusal): return refusal
        }
        guard closableUserTab(tab.id, client, state: state) != nil else {
            return Self.error("tabNotFound", "\(handle) is closed or no longer in the session's reach.")
        }
        guard host.closePluginTab(tab.id) else { return Self.notAvailable("Arch could not close \(handle).") }
        acting?.clear(tabID: tab.id)
        state.endWrittenLoad(in: tab.id)
        // A private window's tab leaves no closed-tab record, so nothing reopens it.
        let text = tab.isPrivate ? "Closed \(handle)." : "Closed \(handle). The user can reopen it from the closed tabs."
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: ["tab": .string(handle), "closed": true]),
                       site: tab.url.flatMap(AgentActivityEntry.site(of:)), step: sentence, shownStep: localized("Close the tab \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D}"), decision: decision)
    }

    // MARK: Reading

    private func readText(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState) async -> Outcome {
        let tab: AgentTabInfo, handle: String
        switch readableTab(arguments["tab"]?.stringValue ?? "", client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        return await readText(arguments, tab: tab, handle: handle) { mayStillRead($0, as: tab, handle: handle, client, state: state) }
    }

    func readText(_ arguments: [String: AgentJSON], tab: AgentTabInfo, handle: String, mayReadTab: (AgentTabInfo) -> Bool) async -> Outcome {
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
        let content: EngineReadableContent
        switch await read(tab, handle: handle, mayReadTab: mayReadTab) {
        case .value(let read): content = read
        case .outcome(let failure):
            var outcome = failure
            outcome.site = site
            return outcome
        }
        let characters = Array(content.text)
        let offset = min(arguments["offset"].flatMap(Self.integer) ?? 0, characters.count)
        var count = min(arguments["max_chars"].flatMap(Self.integer) ?? AgentLimits.readTextCharactersPerCall, characters.count - offset)
        // The whole result's text stays within its limit, which a long page of wide characters can pass before the character limit; the room left covers the sentences around the text and the events.
        var block = AgentUntrusted.wrap(String(characters[offset ..< offset + count]), url: content.url)
        while count > 0, block.utf8.count + Self.resultRoom > AgentLimits.resultTextBytes {
            count = count * 3 / 4
            block = AgentUntrusted.wrap(String(characters[offset ..< offset + count]), url: content.url)
        }
        let end = offset + count
        var lines = ["\(handle): characters \(Self.number(offset)) to \(Self.number(end)) of \(Self.number(characters.count)) of the page's text.", block]
        var limits: [String: AgentJSON] = [:]
        if end < characters.count {
            lines.append("More follows: call read_text with offset \(end).")
            limits["readText"] = ["nextOffset": .number(Double(end))]
        }
        if content.isTruncated {
            lines.append("The page's text goes on past \(Self.number(AgentLimits.readTextMaximumCharacters)) characters, which is as far as read_text reads.")
            limits["readTextMaximum"] = .number(Double(AgentLimits.readTextMaximumCharacters))
        }
        var structured: [String: AgentJSON] = ["tab": .string(handle), "url": .string(AgentAddress.reduced(content.url).absoluteString),
                                               "title": .string(Self.pageName(content.title, url: content.url)), "offset": .number(Double(offset)),
                                               "end": .number(Double(end)), "length": .number(Double(characters.count)), "text": .string(block)]
        if !limits.isEmpty { structured["limits"] = .object(limits) }
        return Outcome(result: AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: .object(structured)), site: site)
    }

    /// The page's text, at most `AgentLimits.readTextMaximumCharacters`, refused when the tab, before or after the read, is no longer the client's to read (P17), as when the user takes it over meanwhile, and timed out when the page does not answer within `scriptWait`.
    func read(_ tab: AgentTabInfo, handle: String, mayReadTab: (AgentTabInfo) -> Bool) async -> Resolved<EngineReadableContent> {
        guard mayReadTab(tab) else { return .outcome(Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle))) }
        let activity = beginActing(on: tab.id)
        defer { acting?.finish(activity) }
        let host = host
        let wait = scriptWait
        let reply = AgentOnce<Result<EngineReadableContent, any Error>>()
        let timeout = Task {
            try await Task.sleep(for: .seconds(wait))
            reply.resume(with: nil)
        }
        defer { timeout.cancel() }
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard reply.begin(continuation) else { return }
                host.readableContent(of: tab.id, limit: AgentLimits.readTextMaximumCharacters) { reply.resume(with: $0) }
            }
        } onCancel: {
            reply.resume(with: nil)
        }
        guard !Task.isCancelled else { return .outcome(Self.ended) }
        switch answer {
        case nil:
            return .outcome(Outcome(result: AgentToolResult(status: .timeout, code: "notResponding", text: "\(handle) shows a dialog or does not respond. If it shows a dialog, answer it with answer_dialog; otherwise call wait_for and try again.")))
        case .failure?:
            return .outcome(Outcome(result: AgentToolResult(status: .error, code: "unreadable", text: "\(handle) has no document Arch can read, as while it shows an engine's error page.")))
        case .success(let content)?:
            guard let current = host.tabs(withIDs: [tab.id]).first else { return .outcome(Self.error("tabNotFound", "\(handle) is closed.")) }
            guard mayReadTab(current) else {
                return .outcome(Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle)))
            }
            guard current.documentID == tab.documentID, tab.url == content.url, current.url == content.url else {
                return .outcome(Self.error("pageChanged", "\(handle) changed pages during the read. Read the current page again."))
            }
            return .value(content)
        }
    }

    /// Whether the client may still read `tab`: one of its agent tabs, or one the user shared with it that is still the user's, in an in-app session also one of the user's open tabs of its Persona; and for a session, while the call's turn goes on and the user has not taken the session over.
    func mayStillRead(_ tab: AgentTabInfo, _ client: AgentToolClient, state: AgentGrantState) -> Bool {
        guard client.isCurrent else { return false }
        switch access(to: tab, client, state: state) {
        case .notTheClients: return false
        case .agentTab: return true
        case .shared: return client.session == nil || sessionUserTabs(client).contains { $0.id == tab.id }
        }
    }

    /// Whether the client may still read the tab that a read began on as `original`, as it is now: also under the same handle, which Stop Sharing removes, and with the same owner.
    func mayStillRead(_ current: AgentTabInfo, as original: AgentTabInfo, handle: String, _ client: AgentToolClient, state: AgentGrantState) -> Bool {
        current.agentOwnerID == original.agentOwnerID && state.handles.tabs.id(for: handle) == original.id && mayStillRead(current, client, state: state)
    }

    private func waitFor(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState) async -> Outcome {
        let given = ["load", "text", "url", "ref", "file_chooser"].filter { arguments[$0] != nil }
        guard given.count == 1 else { return Self.error("invalidArguments", "wait_for takes one of load, text, url, ref, or file_chooser.") }
        if given == ["load"], arguments["load"] != .bool(true) { return Self.error("invalidArguments", "load must be true.") }
        if given == ["file_chooser"], arguments["file_chooser"] != .bool(true) { return Self.error("invalidArguments", "file_chooser must be true.") }
        let tab: AgentTabInfo, handle: String
        switch readableTab(arguments["tab"]?.stringValue ?? "", client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
        let seconds = (arguments["timeout_ms"].flatMap(Self.integer).map { Double($0) / 1000 }) ?? Double(AgentLimits.toolWaitSeconds)
        let deadline = Date().addingTimeInterval(seconds)
        let waited: String
        var isMet = false
        // A tab the user takes over during the wait is no longer the client's to watch: the read, or the check after the poll, refuses it (P17).
        if let ref = arguments["ref"]?.stringValue {
            waited = "\(ref) to appear"
            guard let record = currentSnapshot(of: tab, state: state), let entry = record.refs[ref], let target = AgentRefTarget(ref, fingerprint: entry.fingerprint) else { return Self.stale(handle) }
            // Watching scrolls nothing, so that a wait leaves the user's shared tab where it is.
            while !isMet {
                guard let current = host.tabs(withIDs: [tab.id]).first else { return Self.error("tabNotFound", "\(handle) closed while it waited.") }
                guard mayStillRead(current, client, state: state) else { return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site) }
                if case .value(let reply) = await pageScript(.element(target, scroll: false), in: current, as: AgentElementReply.self) {
                    isMet = reply.facts != nil && !["notFound", "stale", "hidden", "detached"].contains(reply.problem ?? "")
                }
                if isMet || Date() >= deadline || Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
        } else if arguments["file_chooser"] != nil {
            // The chooser ends when choose_files answers it, recording fileChooserEnded, or when it closes otherwise, as when the user denies the agent's files on its card or the page moves on.
            waited = "its file chooser to end"
            let since = state.events.last?.sequence ?? 0
            let hadChooser = state.fileChoosers[tab.id] != nil
            isMet = await Self.poll(for: deadline.timeIntervalSinceNow) {
                guard let current = host.tabs(withIDs: [tab.id]).first, mayStillRead(current, client, state: state) else { return true }
                if hadChooser, state.fileChoosers[tab.id] == nil { return true }
                return state.events.contains { event in
                    guard event.sequence > since, event.tabID == tab.id, case .fileChooserEnded = event.kind else { return false }
                    return true
                }
            }
            guard let current = host.tabs(withIDs: [tab.id]).first else { return Self.error("tabNotFound", "\(handle) closed while it waited.") }
            guard mayStillRead(current, client, state: state) else { return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site) }
        } else if let text = arguments["text"]?.stringValue {
            waited = "the text \u{201C}\(text)\u{201D} to appear"
            while !isMet {
                guard let current = host.tabs(withIDs: [tab.id]).first else { return Self.error("tabNotFound", "\(handle) closed while it waited.") }
                let reading = await read(current, handle: handle) { mayStillRead($0, client, state: state) }
                switch reading {
                case .value(let content): isMet = content.text.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                case .outcome(let failure) where failure.result.status == .refused: return Outcome(result: failure.result, site: site)
                case .outcome: break
                }
                if isMet || Date() >= deadline || Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
        } else {
            let address = arguments["url"]?.stringValue
            waited = address.map { "its address to contain \u{201C}\($0)\u{201D}" } ?? "its document to load"
            isMet = await Self.poll(for: deadline.timeIntervalSinceNow) {
                guard let current = host.tabs(withIDs: [tab.id]).first, mayStillRead(current, client, state: state) else { return true }
                guard let address else { return !current.isLoading && current.url != nil }
                // The address as results show it, without its query and fragment, which agents never see.
                guard let url = current.url else { return false }
                return AgentAddress.reduced(url).absoluteString.contains(address)
            }
            guard let current = host.tabs(withIDs: [tab.id]).first else { return Self.error("tabNotFound", "\(handle) closed while it waited.") }
            guard mayStillRead(current, client, state: state) else { return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site) }
        }
        if Task.isCancelled { return Self.ended }
        let structured: AgentJSON = ["tab": .string(handle), "met": .bool(isMet)]
        if isMet { return Outcome(result: AgentToolResult(status: .ok, text: "\(handle): the wait for \(waited) is over; it happened.", structured: structured), site: site) }
        return Outcome(result: AgentToolResult(status: .timeout, text: "\(handle): the wait for \(waited) timed out after \(Self.seconds(seconds)).", structured: structured), site: site)
    }

    /// The downloads the client's agent tabs started once the user allowed them: name, size, and state, never a path.
    private func listDownloads(_ client: AgentToolClient) -> Outcome {
        let downloads = host.agentDownloads(of: client.id).filter { download in
            guard let scope = client.runScope else { return true }
            return download.sourceTabID.map { scope.contains($0, host: host) } ?? false
        }
        var rows: [AgentJSON] = []
        var lines: [String] = []
        for download in downloads {
            let name = Self.pageName(download.name, url: nil)
            let size = download.totalBytes > 0 ? download.totalBytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US"))) : "size unknown"
            rows.append(["name": .string(name), "completedBytes": .number(Double(download.completedBytes)), "totalBytes": .number(Double(download.totalBytes)), "state": .string(download.state.rawValue)])
            lines.append("\(name)  \(size)  \(download.state.rawValue)")
        }
        let summary = downloads.isEmpty ? "No downloads." : "\(downloads.count == 1 ? "1 download" : "\(downloads.count) downloads")."
        let list = Self.fitted(summary, lines, rows, noun: "download")
        var structured: [String: AgentJSON] = ["downloads": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return Outcome(result: AgentToolResult(status: .ok, text: list.text, structured: .object(structured)))
    }

    /// History pages of the Personas the client reaches (a grant's scope, or a session's tab range) whose title or address without query and fragment contains the query, at most `limit`, each address once. The store also matches queries and fragments, which agents never see, so it is asked for more.
    private func searchHistory(_ arguments: [String: AgentJSON], _ client: AgentToolClient) async -> Outcome {
        guard client.scopes.searchHistory else {
            return Outcome(result: AgentToolResult(status: .refused, code: "historyScope", text: "search_history needs the history scope, which the user gives on Arch's grant sheet."))
        }
        let query = (arguments["query"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = arguments["limit"].flatMap(Self.integer) ?? AgentLimits.historyResults
        var seen: Set<String> = []
        var rows: [AgentJSON] = []
        var lines: [String] = []
        var pages: [AgentHistoryPage] = []
        for persona in allowedPersonas(for: client) {
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            pages += await host.searchHistory(query, limit: AgentLimits.historyResults * 5, in: persona.id)
            guard !Task.isCancelled, client.isCurrent, allowedPersonas(for: client).contains(where: { $0.id == persona.id }) else { return Self.ended }
        }
        for page in pages where rows.count < limit {
            let address = AgentAddress.reduced(page.url).absoluteString
            guard address.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil || page.title.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil,
                  seen.insert(address).inserted else { continue }
            let title = Self.pageName(page.title, url: page.url)
            rows.append(["title": .string(title), "url": .string(address)])
            lines.append("\(title)  \(address)")
        }
        let summary = rows.isEmpty ? "No history page matches \u{201C}\(query)\u{201D}." : "\(rows.count == 1 ? "1 history page matches" : "\(rows.count) history pages match") \u{201C}\(query)\u{201D}."
        let list = Self.fitted(summary, lines, rows, noun: "history page")
        var structured: [String: AgentJSON] = ["pages": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return Outcome(result: AgentToolResult(status: .ok, text: list.text, structured: .object(structured)))
    }

    // MARK: Tabs

    /// One of the grant's agent tabs by handle: not found for a handle this client was not given or a tab that closed, and refused (P17) for a tab the user took over.
    func mayNavigate(_ tab: AgentTabInfo, _ client: AgentToolClient, state: AgentGrantState? = nil) -> Bool {
        if let scope = client.runScope {
            return client.isCurrent && scope.contains(tab, host: host)
        }
        // An in-app session also reaches the user's tabs its tab range reaches and those the user shared with it, and an outside client's grant those of its granted Personas and spaces; navigate moves them as the mode or level decides (`userTabStep`), and close_tab closes them as it decides too (`closeUserTab`).
        let sessionNavigatesUserTab = client.pluginLevel == nil && tab.agentOwnerID == nil
            && (reachableUserTabs(client).contains { $0.id == tab.id } || state?.handles.sharedTabIDs.contains(tab.id) == true)
        return client.isCurrent && (tab.agentOwnerID == client.id || sessionNavigatesUserTab
            || (client.pluginLevel == .actInAllTabs && tab.agentOwnerID == nil && userTabs(for: client).contains { $0.id == tab.id }))
    }

    func agentTab(_ handle: String, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<(AgentTabInfo, String)> {
        guard let id = state.handles.tabs.id(for: handle) else { return .outcome(Self.error("tabNotFound", "This client has no tab \(handle).")) }
        guard let tab = host.tabs(withIDs: [id]).first else { return .outcome(Self.error("tabNotFound", "\(handle) is closed.")) }
        guard mayNavigate(tab, client, state: state), isInScope(tab, client) else { return .outcome(Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle))) }
        return .value((tab, handle))
    }

    /// A tab the client may read: one of its agent tabs, or one the user shared with it that is still the user's, by the tab's current owner.
    func readableTab(_ handle: String, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<(AgentTabInfo, String)> {
        guard let id = state.handles.tabs.id(for: handle) else { return .outcome(Self.error("tabNotFound", "This client has no tab \(handle).")) }
        guard let tab = host.tabs(withIDs: [id]).first else { return .outcome(Self.error("tabNotFound", "\(handle) is closed.")) }
        guard mayStillRead(tab, client, state: state) else { return .outcome(Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle))) }
        return .value((tab, handle))
    }

    /// How the client may use the tab as it is now, on every call: its own agent tab while the tab is in its agent folder, and a tab the user shared while the tab is the user's. A shared tab that has moved into an agent folder is no longer shared, and leaves the shared list. A tab never changes Persona, and the user shared one of the grant's Persona.
    func access(to tab: AgentTabInfo, _ client: AgentToolClient, state: AgentGrantState) -> AgentTabAccess {
        guard client.isCurrent, isInScope(tab, client) else { return .notTheClients }
        if client.runScope != nil, state.handles.sharedTabIDs.contains(tab.id) {
            return .shared(acting: client.level == .alwaysAllow || client.pluginLevel == .actInAllTabs || state.handles.actingSharedTabIDs.contains(tab.id))
        }
        if let level = client.pluginLevel, tab.agentOwnerID == nil || client.privateSessionID != nil {
            guard userTabs(for: client).contains(where: { $0.id == tab.id }) else { return .notTheClients }
            return .shared(acting: level == .actInAllTabs)
        }
        let isShared = state.handles.sharedTabIDs.contains(tab.id)
        if isShared, tab.agentOwnerID != nil {
            state.handles.sharedTabIDs.removeAll { $0 == tab.id }
            state.handles.actingSharedTabIDs.remove(tab.id)
            state.handles.renamingSharedTabIDs.remove(tab.id)
        }
        if tab.agentOwnerID == client.id { return .agentTab }
        let isInRange = reachableUserTabs(client).contains { $0.id == tab.id }
        let isListed = isInRange && state.handles.listedUserTabIDs.contains(tab.id)
        // An in-app session in Always Allow acts in every user tab its tab range reaches, of its Space, its Persona, or every Persona, without the user sharing it, as the mode runs every step; an outside client's grant in Always Allow does so in every user tab of its granted Personas and spaces.
        let actsWithoutAsking = isInRange && client.level == .alwaysAllow
        guard isShared || isListed || actsWithoutAsking, tab.agentOwnerID == nil else { return .notTheClients }
        return .shared(acting: actsWithoutAsking || state.handles.actingSharedTabIDs.contains(tab.id))
    }

    private static func tabJSON(_ tab: AgentTabInfo, handle: String) -> [String: AgentJSON] {
        ["tab": .string(handle), "url": tab.url.map { .string(AgentAddress.reduced($0).absoluteString) } ?? .null, "title": .string(pageName(tab.title, url: tab.url)),
         "loading": .bool(tab.isLoading), "engine": .string(tab.engine.rawValue)]
    }

    /// The Personas the client reaches: a grant's scope, or an in-app session's tab range, its own Persona or every Persona with its own first. A private window's session reaches its private window always and, besides, the Personas its tab range names, counted from the Persona the user opened the window from: that Persona with a space or Persona range, whose tabs a space range narrows to the space the window was opened from, and every Persona with All Personas; another client in a private session reaches none.
    func allowedPersonas(for client: AgentToolClient) -> [AgentPersonaInfo] {
        if client.privateSessionID != nil {
            guard client.session != nil, client.grantScope == nil, client.pluginLevel == nil, client.runScope == nil else { return [] }
            let origin = privateOrigin(of: client)?.personaID
            switch client.tabRange {
            case .space, .persona: return host.personas.filter { $0.id == origin }
            case .allPersonas: return host.personas.filter { $0.id == origin } + host.personas.filter { $0.id != origin }
            }
        }
        if client.grantScope == nil, client.session != nil, client.tabRange == .allPersonas {
            return host.personas.filter { $0.id == client.personaID } + host.personas.filter { $0.id != client.personaID }
        }
        return host.personas.filter { persona in
            guard let scope = client.grantScope else { return persona.id == client.personaID }
            return scope.personaIDs?.contains(persona.id) ?? true
        }
    }

    /// The Persona and space a private window's session stands in for: those the user opened its private window from.
    func privateOrigin(of client: AgentToolClient) -> (personaID: UUID, spaceID: UUID?)? {
        client.privateSessionID.flatMap { host.privateSessionOrigin($0) }
    }

    /// The spaces of the Personas the client reaches, within a grant's chosen spaces. An in-app session with This Space's Tabs reaches its own space alone, a private window's session the space the user opened its private window from.
    func allowedSpaces(for client: AgentToolClient) -> [AgentSpaceInfo] {
        if client.session != nil, client.grantScope == nil, client.pluginLevel == nil, client.runScope == nil, client.tabRange == .space {
            let spaceID = client.privateSessionID != nil ? privateOrigin(of: client)?.spaceID : client.spaceID
            return host.personas.flatMap { host.spaces(in: $0.id) }.filter { $0.id == spaceID }
        }
        return allowedPersonas(for: client).flatMap { host.spaces(in: $0.id) }.filter { client.grantScope?.spaceIDs?.contains($0.id) ?? true }
    }

    /// The user's tabs an in-app session's tab range reaches: its space's, its Persona's, or every Persona's. A private window's session reaches that private session's tabs, whatever its range, and the tabs of the Personas its range names.
    func sessionUserTabs(_ client: AgentToolClient) -> [AgentTabInfo] {
        if let privateID = client.privateSessionID {
            var seen: Set<UUID> = []
            let originSpace = privateOrigin(of: client)?.spaceID
            let personaTabs = allowedPersonas(for: client).flatMap { host.userTabs(in: $0.id) }.filter { client.tabRange != .space || (originSpace != nil && $0.spaceID == originSpace) }
            return (host.userTabs(in: privateID) + personaTabs).filter { isInScope($0, client) && seen.insert($0.id).inserted }
        }
        let personaIDs = client.tabRange == .allPersonas ? host.personas.map(\.id) : [client.personaID]
        var seen: Set<UUID> = []
        return personaIDs.flatMap { host.userTabs(in: $0) }.filter { isInScope($0, client) && (client.tabRange != .space || $0.spaceID == client.spaceID) && seen.insert($0.id).inserted }
    }

    /// The user's tabs that `list_tabs` with scope all lists and Always Allow acts in: an in-app session's tab range, or an outside client's granted Personas and spaces. A plugin's grant reaches them through its own level instead.
    func reachableUserTabs(_ client: AgentToolClient) -> [AgentTabInfo] {
        if client.session != nil { return sessionUserTabs(client) }
        return client.pluginLevel == nil ? userTabs(for: client) : []
    }

    func userTabs(for client: AgentToolClient) -> [AgentTabInfo] {
        if let privateID = client.privateSessionID { return host.privateTabs(in: privateID).filter { isInScope($0, client) } }
        var seen: Set<UUID> = []
        return allowedPersonas(for: client).flatMap { host.userTabs(in: $0.id) }.filter { isInScope($0, client) && seen.insert($0.id).inserted }
    }

    func isInScope(_ tab: AgentTabInfo, _ client: AgentToolClient) -> Bool {
        if let scope = client.runScope, !scope.contains(tab, host: host) { return false }
        if let privateID = client.privateSessionID {
            if client.runScope != nil { return host.privateTabs(in: privateID).contains { $0.id == tab.id } }
            if (client.pluginLevel == nil ? host.userTabs(in: privateID) : host.privateTabs(in: privateID)).contains(where: { $0.id == tab.id })
                || host.agentTabs(of: client.id).contains(where: { $0.id == tab.id && $0.isPrivate }) { return true }
            // A private window's session also reaches the Personas its tab range names, their tabs and its agent tabs in their spaces.
            let personas = allowedPersonas(for: client)
            guard !personas.isEmpty else { return false }
            if let spaceID = tab.spaceID, personas.contains(where: { persona in host.spaces(in: persona.id).contains { $0.id == spaceID } }) { return true }
            return personas.contains { host.userTabs(in: $0.id).contains { $0.id == tab.id } }
        }
        // An owned private tab has no space, but remains inside the client that opened it.
        if tab.isPrivate, tab.agentOwnerID == client.id { return true }
        // Legacy clients and sessions retain the host's existing Persona checks, including small windows without a space.
        guard client.grantScope != nil else { return true }
        guard let spaceID = tab.spaceID else {
            guard client.grantScope?.spaceIDs == nil else { return false }
            return allowedPersonas(for: client).contains { host.userTabs(in: $0.id).contains { $0.id == tab.id } }
        }
        return allowedSpaces(for: client).contains { $0.id == spaceID }
    }

    /// The grant's or session's space, or the Persona's first space once that one is gone.
    func space(of client: AgentToolClient) -> AgentSpaceInfo? {
        let spaces = allowedSpaces(for: client)
        return spaces.first { $0.id == client.spaceID } ?? spaces.first
    }

    func space(of grant: AgentGrant) -> AgentSpaceInfo? {
        space(of: AgentToolClient(grant: grant))
    }

    func personaName(of client: AgentToolClient) -> String {
        let destination = space(of: client)?.id
        return allowedPersonas(for: client).first { host.spaces(in: $0.id).contains { $0.id == destination } }?.name ?? "deleted"
    }

    func personaName(of grant: AgentGrant) -> String {
        personaName(of: AgentToolClient(grant: grant))
    }

    /// The agent folder's name for a client: its name alone, since a grant and its folder serve the client in every app it runs in.
    nonisolated static func folderName(for client: AgentClientIdentity) -> String {
        client.shortName
    }

    // MARK: Events

    /// Keeps what happened in an agent tab for its client's next result, in `state`, which a grant has from its first call. A new page, which an address change counts before its document finishes loading, withdraws the cards about the tab's earlier one, and a tab that closed or left the client withdraws all of its cards. A download or a link to another app that a page started asks the user on a card of its own (P6, P11), one at a time per tab.
    func tab(_ tabID: UUID, of ownerID: UUID, didReport report: AgentTabReport, state: AgentGrantState?, client: AgentToolClient? = nil) {
        if case .dialogEnded = report { return withdrawDialogCards(in: tabID, of: ownerID) }
        if case .externalAppAsked(let url) = report, let state, !asksAboutExternalApp(url, in: tabID, state: state) { return }
        state?.record(.report(report), tab: tabID)
        switch report {
        case .addressChanged, .loaded: approvals.withdraw(tab: tabID, owner: ownerID, document: state?.activity(of: tabID).pages ?? Int.max)
        case .closed, .takenOver:
            acting?.clear(tabID: tabID)
            state?.endWrittenLoad(in: tabID)
            approvals.withdraw(tab: tabID, owner: ownerID, document: nil)
            if case .takenOver = report { releaseInputCheck(in: tabID) }
        case .downloadAsked(let url): if let state { askAboutDownload(url, in: tabID, of: ownerID, state: state, client: client) }
        case .externalAppAsked(let url): if let state { askAboutExternalApp(url, in: tabID, of: ownerID, state: state, client: client) }
        // A run reaches the popup as a tab it opened.
        case .extensionPopupOpened(let popupID): if let popup = host.tabs(withIDs: [popupID]).first { client?.runScope?.opened(popup) }
        default: break
        }
    }

    /// Rule P6 when a page in an agent tab starts a download: a download the user allowed once, or one from a site the user allowed downloads from for the session, goes ahead.
    func tab(_ tabID: UUID, mayDownload url: URL, state: AgentGrantState?) -> Bool {
        guard let state else { return false }
        if state.allowedDownloads.remove(url) != nil { return true }
        return url.host.map { state.downloadSites.contains($0.lowercased()) } ?? false
    }

    /// Each main frame navigation, redirect hop, and popup of an agent tab loads, on any site; for an in-app session, rule P13 at each server redirect of a navigation by an address its agent wrote (`writtenLoads`), never at a popup or a link that opens elsewhere: a hop to a site outside `scope` stops, and the call that waits for the navigation asks the user with the hop's full address (`heldHops`), or, once no call waits, the hop is refused and the agent hears so. The navigation's checks end once the tab commits another document than the one it showed at the navigation's first check.
    func tab(_ tabID: UUID, mayLoad url: URL, kind: AgentLoadKind, state: AgentGrantState?, scope: AgentSiteScope? = nil) -> Bool {
        guard kind != .popup, let state, var load = state.writtenLoads[tabID] else { return true }
        let document = host.tabs(withIDs: [tabID]).first?.documentID
        if load.documentID == nil {
            load.documentID = document
            state.writtenLoads[tabID] = load
        } else if load.documentID != document {
            state.writtenLoads[tabID] = nil
            return true
        }
        guard kind == .redirect, let scope, AgentSeenAddress(url) != AgentSeenAddress(load.url),
              case .asks(let question) = scope.hop(to: url, ofWrittenAddress: true) else { return true }
        if load.isAwaited {
            state.heldHops[tabID] = AgentHeldHop(loadID: load.id, question: question)
        } else {
            state.writtenLoads[tabID] = nil
            state.record(.hopStopped, tab: tabID)
        }
        return false
    }

    /// Adds the events since the client's previous call to the result, as sentences after its own and as `events` in its structured value, without the loads of the tab whose load the result reports. Events whose sentences would take the result past its limit are left out, oldest first, and the result says how many.
    private func attachEvents(to outcome: inout Outcome, since start: Int, state: AgentGrantState) {
        let events = state.takeEvents().filter { event in
            guard event.sequence > start, event.tabID == outcome.reportedTabID else { return true }
            if case .report(.loaded) = event.kind { return false }
            return true
        }
        var described = events.compactMap { describe($0, state: state) }
        guard !described.isEmpty else { return }
        var left = 0
        let base = outcome.result.text.utf8.count
        while !described.isEmpty, base + described.map({ $0.line.utf8.count + 3 }).reduce(0, +) > AgentLimits.resultTextBytes - 200 {
            described.removeFirst()
            left += 1
        }
        var lines = described.map { "- \($0.line)" }
        if left > 0 { lines.insert("- \(left) earlier \(left == 1 ? "event" : "events") left out to keep the result within its limit.", at: 0) }
        outcome.result.content.append(.text("Since your last call:\n" + lines.joined(separator: "\n")))
        var structured = outcome.result.structured?.objectValue ?? [:]
        structured["events"] = .array(described.map(\.json))
        outcome.result.structured = .object(structured)
    }

    /// An event's sentence and JSON. Whatever the page chose in it, its text and the names it gives, such as a title, a link's scheme, a download's file name, or the host that asks for a sign-in, is an untrusted block.
    private func describe(_ event: AgentEvent, state: AgentGrantState) -> (line: String, json: AgentJSON)? {
        let handle = state.handles.tabs.handle(for: event.tabID)
        let pageURL = host.tabs(withIDs: [event.tabID]).first?.url
        func pageText(_ text: String) -> String? { !text.isEmpty ? AgentUntrusted.wrap(text, url: pageURL) : nil }
        func pageName(_ name: String) -> String? { !name.isEmpty ? Self.pageName(name, url: pageURL) : nil }
        // A dialog's text comes only from a frame on the page's own site, as a snapshot reads no other site's frame; the engine names the frame's origin, and a dialog whose origin it does not name gives no text.
        func dialogText(_ text: String, frame: URL?) -> String? {
            guard let frame, let pageURL, let site = AgentSite.of(frame), site == AgentSite.of(pageURL) else { return nil }
            return pageText(text)
        }
        var json: [String: AgentJSON] = ["tab": .string(handle)]
        let line: String
        switch event.kind {
        case .report(.loaded(let url, let title)):
            json["kind"] = "loaded"
            if let url {
                let address = AgentAddress.reduced(url).absoluteString
                json["url"] = .string(address)
                let title = Self.pageName(title, url: url)
                json["title"] = .string(title)
                line = "\(handle) loaded \(title) at \(address)."
            } else {
                line = "\(handle) loaded a page."
            }
        case .report(.stoppedLoading), .report(.addressChanged):
            return nil
        case .report(.opened(let openedID)):
            let opened = state.handles.tabs.handle(for: openedID)
            json["kind"] = "opened"
            json["opened"] = .string(opened)
            line = "A page in \(handle) opened \(opened), which joined your agent folder."
        case .report(.closed):
            json["kind"] = "closed"
            line = "\(handle) closed: the user or its page closed it, or Arch did after it went unused."
        case .report(.takenOver):
            json["kind"] = "takenOver"
            line = "The user took over \(handle), which is no longer your agent tab."
        case .report(.permissionDenied(let types)):
            json["kind"] = "permissionDenied"
            json["rule"] = "P8"
            json["permissions"] = .array(types.map { .string($0.agentName) })
            line = "\(handle) asked for \(types.map(\.agentName).joined(separator: " and ")), which Arch denied (P8). \(AgentPolicy.permissionSentence)"
        case .report(.permissionGranted(let types)):
            json["kind"] = "permissionGranted"
            json["rule"] = "P8"
            json["permissions"] = .array(types.map { .string($0.agentName) })
            line = "\(handle) asked for \(types.map(\.agentName).joined(separator: " and ")), which Arch granted for this page, as the session's mode allows (P8)."
        case .report(.dialogForAgent(let dialog)):
            json["kind"] = "dialogForAgent"
            json["rule"] = "P9"
            json["dialog"] = .string(dialog.kind.rawValue)
            let text = dialog.kind == .passkey || dialog.kind == .federatedSignIn ? pageName(dialog.message) : dialogText(dialog.message, frame: dialog.frame)
            if let text { json["message"] = .string(text) }
            let defaultText = dialog.defaultText.flatMap { dialogText($0, frame: dialog.frame) }
            if let defaultText { json["defaultText"] = .string(defaultText) }
            let choices = dialog.choices.map { pageName($0) ?? "" }
            if !choices.isEmpty { json["choices"] = .array(choices.map { .string($0) }) }
            json["canAccept"] = .bool(dialog.canAccept)
            if let seconds = dialog.defaultAfter { json["defaultAfterSeconds"] = .number(seconds.rounded()) }
            let listed = choices.enumerated().map { "\($0.offset + 1): \($0.element)" }.joined(separator: "; ")
            let question: String
            switch dialog.kind {
            case .confirm: question = "\(handle) shows a confirm dialog\(text.map { ": \($0)" } ?? ""). Answer it with answer_dialog: accept true for OK, false for Cancel."
            case .prompt: question = "\(handle) shows a prompt dialog\(text.map { ": \($0)" } ?? "")\(defaultText.map { ", with the default text \($0)" } ?? ""). Answer it with answer_dialog: accept true with text, or false for Cancel."
            case .leavePage: question = "\(handle) asks whether to leave its page. Answer it with answer_dialog: accept true to leave, false to stay."
            case .passkey:
                question = dialog.canAccept
                    ? "\(handle) asks for a passkey\(text.map { " for \($0)" } ?? ""), with the choices \(listed). Answer it with answer_dialog: accept true with choice to use one, or false to cancel the request, after which the site can offer its other ways to sign in. If the chosen authenticator then needs user verification, such as Touch ID, the Mac's password, or a security key's touch, the authenticator asks the person at the Mac for it."
                    : "\(handle) asks for a passkey\(text.map { " for \($0)" } ?? ""), and the step waits for a security key, a phone or tablet, or a PIN, which only that key or device answers. answer_dialog with accept false cancels the request, after which the site can offer its other ways to sign in."
            case .federatedSignIn:
                question = !choices.isEmpty
                    ? "\(handle) asks to sign in\(text.map { " to \($0)" } ?? "") with one of the accounts \(listed). Answer it with answer_dialog: accept true with choice to sign in with one, or false to cancel the request."
                    : dialog.canAccept
                        ? "\(handle) asks to sign in\(text.map { " to \($0)" } ?? "") with an account, but none is signed in at the provider. answer_dialog with accept true opens the provider's sign-in page; accept false cancels the request."
                        : "\(handle) shows a step of a sign-in\(text.map { " to \($0)" } ?? "") with an account that offers nothing to choose. answer_dialog with accept false cancels the request."
            case .signIn, .signInForAgent: question = "\(handle) asks for a user name and password. Answer it with answer_sign_in, or cancel it with answer_dialog and accept false."
            }
            let after: String
            if let seconds = dialog.defaultAfter {
                let fallback = dialog.kind == .prompt ? "answers it with its default text" : dialog.kind == .leavePage ? "leaves the page" : "accepts it"
                after = " If you do not answer within \(Int(seconds)) seconds, Arch \(fallback) (P9)."
            } else {
                after = " The user sees it in Arch too, and the first answer counts; in Ask Before Acting, Arch gives your answer once the user allows it on a card in the panel (P9)."
            }
            line = question + after
        case .report(.dialogEnded(let kind)):
            // Not recorded: the report only withdraws the panel's card about the question (`tab(_:of:didReport:state:client:)`).
            json["kind"] = "dialogEnded"
            json["dialog"] = .string(kind.rawValue)
            line = "The page question in \(handle) ended."
        case .report(.dialogAnswered(let dialog, let answer, let byAgent)):
            json["kind"] = "dialogAnswered"
            json["rule"] = "P9"
            json["dialog"] = .string(dialog.kind.rawValue)
            let text = dialog.kind == .passkey || dialog.kind == .federatedSignIn ? pageName(dialog.message) : dialogText(dialog.message, frame: dialog.frame)
            if let text { json["message"] = .string(text) }
            json["accepted"] = .bool(answer.accepts)
            json["byAgent"] = .bool(byAgent)
            let choice = answer.choice.flatMap { dialog.choices.indices.contains($0) ? pageName(dialog.choices[$0]) : nil }
                ?? (answer.accepts && dialog.choices.count == 1 ? pageName(dialog.choices[0]) : nil)
            if let choice { json["choice"] = .string(choice) }
            // The agent's own text is its own; a prompt's default text is the page's.
            let answered = answer.text.map { "\u{201C}\(Self.quoted($0))\u{201D}" } ?? dialog.defaultText.flatMap { dialogText($0, frame: dialog.frame) }
            if dialog.kind == .prompt, answer.accepts { json["text"] = .string(answer.text ?? dialog.defaultText.flatMap { dialogText($0, frame: dialog.frame) } ?? "") }
            let what: String
            switch dialog.kind {
            case .confirm: what = "answered the confirm dialog in \(handle) with \(answer.accepts ? "OK" : "Cancel")"
            case .prompt: what = answer.accepts ? "answered the prompt dialog in \(handle) with \(answered ?? "its default text")" : "answered the prompt dialog in \(handle) with Cancel"
            case .leavePage: what = answer.accepts ? "left the page in \(handle)" : "kept the page in \(handle), which stays"
            case .passkey: what = answer.accepts ? (choice.map { "chose \($0) for the passkey request in \(handle)" } ?? "moved \(handle) to Chromium for its passkey request") : "cancelled the passkey request in \(handle)"
            case .federatedSignIn: what = answer.accepts ? (choice.map { "chose \($0) for the sign-in request in \(handle)" } ?? "opened the provider's sign-in page for the sign-in request in \(handle)") : "cancelled the sign-in request in \(handle)"
            case .signIn, .signInForAgent: what = "cancelled the sign-in in \(handle)"
            }
            let why = byAgent ? "as you asked" : "since you did not answer within \(Int(dialog.defaultAfter ?? 0)) seconds"
            line = "Arch \(what), \(why) (P9)" + (dialog.kind == .confirm || dialog.kind == .prompt ? (text.map { ": \($0)" } ?? ".") : ".")
        case .report(.dialogDismissed(let kind, let message, let frame)):
            json["kind"] = "dialogDismissed"
            json["rule"] = "P9"
            json["dialog"] = .string(kind.rawValue)
            let text = kind == .signIn || kind == .signInForAgent || kind == .passkey || kind == .federatedSignIn ? nil : dialogText(message, frame: frame)
            if let text { json["message"] = .string(text) }
            line = kind == .leavePage
                ? "\(handle) asked whether to leave its page, and Arch left it without asking, since the session is Read Only (P9)."
                : "Arch closed a \(kind.rawValue) dialog in \(handle) without answering it, since the session is Read Only (P9)" + (text.map { ": \($0)" } ?? ".")
        case .report(.dialogWaiting(let kind, let message, let frame)):
            json["kind"] = "dialogWaiting"
            json["rule"] = "P9"
            json["dialog"] = .string(kind.rawValue)
            // A sign-in names its host only when it is the page's own, so that neither a proxy's host nor another site's frame's reaches the agent.
            let text = kind != .signIn ? dialogText(message, frame: frame) : message.lowercased() == pageURL?.host?.lowercased() ? pageName(message) : nil
            if let text { json["message"] = .string(text) }
            switch kind {
            case .confirm, .prompt: line = "\(handle) shows a \(kind.rawValue) dialog, which waits for the user in Arch (P9)" + (text.map { ": \($0)" } ?? ".")
            case .signInForAgent: line = "\(handle) asks for a user name and password\(text.map { " for \($0)" } ?? ""). Answer it with answer_sign_in, or cancel it with answer_dialog and accept false; in Ask Before Acting, Arch gives your answer once the user allows it on a card in the panel. The user may answer in Arch first (P9)."
            case .leavePage: line = "\(handle) asks whether to leave its page, which waits for the user in Arch (P9)."
            case .signIn: line = "\(handle) asks for a user name and password\(text.map { " for \($0)" } ?? ""), which the user answers in Arch (P9)."
            case .passkey: line = "\(handle) asks for a passkey, which waits for the user in Arch (P9)."
            case .federatedSignIn: line = "\(handle) asks to sign in with an account, which waits for the user in Arch (P9)."
            }
        case .report(.alertDismissed(let message, let frame)):
            json["kind"] = "alertDismissed"
            json["rule"] = "P10"
            let text = dialogText(message, frame: frame)
            if let text { json["message"] = .string(text) }
            line = "\(handle) showed an alert, which Arch dismissed (P10)" + (text.map { ": \($0)" } ?? ".")
        case .report(.downloadAsked(let url)):
            json["kind"] = "downloadAsked"
            json["rule"] = "P6"
            let text = pageName(url.lastPathComponent)
            if let text { json["name"] = .string(text) }
            line = "\(handle) started a download\(text.map { " of \($0)" } ?? ""), which waits for the user in Arch (P6)."
        case .report(.downloadStarted(let url)):
            json["kind"] = "downloadStarted"
            let text = pageName(url.lastPathComponent)
            if let text { json["name"] = .string(text) }
            line = "\(handle) started a download\(text.map { " of \($0)" } ?? "") that the user allowed. list_downloads shows how it goes."
        case .report(.externalAppAsked(let url)):
            json["kind"] = "externalAppAsked"
            json["rule"] = "P11"
            let text = pageName(url.scheme ?? "")
            if let text { json["scheme"] = .string(text) }
            line = "\(handle) tried to open a link in another app\(text.map { " with the scheme \($0)" } ?? ""), which waits for the user in Arch (P11)."
        case .report(.extensionPopupOpened(let popupID)):
            let popup = state.handles.tabs.handle(for: popupID)
            json["kind"] = "extensionPopupOpened"
            json["popup"] = .string(popup)
            line = "The extension action you ran on \(handle) opened its popup as \(popup), out of the user's sight: read and act in it with snapshot, read_text, screenshot, click, type, press, and select_option, and close it with close_tab when done."
        case .report(.extensionPopupClosed(let popupID, let reason)):
            let popup = state.handles.tabs.handle(for: popupID)
            json["kind"] = "extensionPopupClosed"
            json["popup"] = .string(popup)
            json["reason"] = .string(reason.rawValue)
            let why = switch reason {
            case .outOfRange: "your tab range no longer reaches \(handle)"
            case .extensionOff: "its extension was turned off or removed"
            case .tabClosed: "\(handle), the tab its action ran on, closed"
            case .actionRanAgain: "the user or another session ran its extension's action on \(handle) again"
            }
            line = "Arch closed the extension popup \(popup), since \(why)."
        case .decided(let sentence):
            json["kind"] = "decided"
            line = sentence
        case .hopStopped:
            json["kind"] = "redirectStopped"
            json["rule"] = "P13"
            line = "Arch stopped \(handle)'s navigation at a redirect to a site outside the session's scope, since no call waited to ask the user (P13). Navigate to the address again to let the user decide."
        case .fileChooserForAgent(let mode, let accepts):
            json["kind"] = "fileChooserForAgent"
            json["rule"] = "P7"
            json["asks"] = .string(Self.chooserName(mode))
            if !accepts.isEmpty { json["accepts"] = .array(accepts.map(AgentJSON.string)) }
            line = "A page in \(handle) asks for \(Self.chooserObject(mode))\(accepts.isEmpty ? "" : " (\(accepts.joined(separator: ", ")))"). Answer it with choose_files and the paths of files on this Mac (P7)."
        case .fileChooserEnded(let mode, let chosen, let byAgent):
            json["kind"] = "fileChooserEnded"
            json["rule"] = "P7"
            json["asks"] = .string(Self.chooserName(mode))
            json["chosen"] = chosen.map { .number(Double($0)) } ?? .null
            json["chosenBy"] = byAgent ? "agent" : "user"
            switch chosen {
            case nil: line = "The file chooser in \(handle) ended before the user chose, so the page received no file (P7)."
            case 0? where !byAgent: line = "The user cancelled the file chooser in \(handle), so the page received no file (P7)."
            case let count?: line = byAgent ? "You chose \(Self.chosenItems(count, mode: mode)) for the page in \(handle) with choose_files (P7)." : "The user chose \(Self.chosenItems(count, mode: mode)) for the page in \(handle) (P7)."
            }
        case .watchFired(let id, let what, let note):
            json["kind"] = "watchFired"
            json["watch"] = .string(id)
            json["what"] = .string(what)
            if let note { json["note"] = .string(note) }
            line = "Watch \(id) on \(handle) fired: \(what)." + (note.map { " Your note: \($0)" } ?? "")
        }
        return (line, .object(json))
    }

    /// What a file chooser asks for, as an event names it.
    static func chooserName(_ mode: EngineFileChooserRequest.Mode) -> String {
        switch mode {
        case .openFile: return "file"
        case .openFiles: return "files"
        case .openFolder: return "folder"
        case .save: return "save"
        }
    }

    /// What a file chooser asks for, in a sentence.
    static func chooserObject(_ mode: EngineFileChooserRequest.Mode) -> String {
        switch mode {
        case .openFile: return "a file"
        case .openFiles: return "files"
        case .openFolder: return "a folder"
        case .save: return "a place to save a file"
        }
    }

    /// How many items the user chose, in a sentence: files, a folder, whose files the page receives, or a place to save.
    static func chosenItems(_ count: Int, mode: EngineFileChooserRequest.Mode) -> String {
        switch mode {
        case .openFolder: return "a folder, whose files the page received"
        case .save: return "a place to save the file"
        case .openFile, .openFiles: return count == 1 ? "1 file" : "\(count) files"
        }
    }

    // MARK: Helpers

    /// A name a page gives, such as its title, a link's scheme, or a download's file name, as an untrusted block of at most `AgentLimits.pageNameCharacters` characters; a longer one is cut and ends with an ellipsis. Pages choose them freely, and WebKit does not cut titles.
    static func pageName(_ name: String, url: URL?) -> String {
        return AgentUntrusted.wrap(shownPageName(name, url: url), url: url)
    }

    /// The same name for text the user sees, such as a card or a transcript step: cut as `pageName(_:url:)` cuts it, without the untrusted block, which is for the model.
    static func shownPageName(_ name: String, url: URL?) -> String {
        let displayName = reducedName(name, url: url)
        let cut = displayName.prefix(AgentLimits.pageNameCharacters)
        return cut.endIndex < displayName.endIndex ? String(cut) + "\u{2026}" : displayName
    }

    /// Some documents use their own address as the title. Reduce it wherever the browser reports that page name.
    private static func reducedName(_ name: String, url: URL?) -> String {
        guard let url, AgentAddress.isOwnAddress(name, of: url) else { return name }
        return AgentAddress.reduced(url).absoluteString
    }

    /// What a call answers in place of a result whose text would pass its limit; a tab's handle stays.
    static func tooLong(_ result: AgentToolResult, tool: String) -> AgentToolResult {
        var structured: [String: AgentJSON] = ["limits": ["resultTextBytes": .number(Double(AgentLimits.resultTextBytes))]]
        if let handle = result.structured?["tab"]?.stringValue, handle.count <= 16 { structured["tab"] = .string(handle) }
        return AgentToolResult(status: .error, code: "limitReached",
                               text: "\(tool)'s result would pass \(AgentLimits.resultTextBytes / 1024) KB of text, the most a result carries, as a page's very long address can make it.",
                               structured: .object(structured))
    }

    /// Waits until the call has its outcome, `seconds` pass, or the waiting task is cancelled, and says whether it has its outcome; the outcome answers at once, without polling.
    static func wait(for box: AgentCallBox, seconds: TimeInterval) async -> Bool {
        if box.outcome != nil { return true }
        let once = AgentOnce<Bool>()
        let timer = Task {
            try? await Task.sleep(for: .seconds(seconds))
            once.resume(with: false)
        }
        defer { timer.cancel() }
        _ = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard once.begin(continuation) else { return }
                box.whenFinished { _ in once.resume(with: true) }
            }
        } onCancel: {
            once.resume(with: false)
        }
        return box.outcome != nil && !Task.isCancelled
    }

    /// Polls `condition` on the main actor every 50 milliseconds until it holds, `seconds` pass, or the task is cancelled, and says whether it held.
    static func poll(for seconds: TimeInterval, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    static func integer(_ value: AgentJSON) -> Int? {
        guard case .number(let number) = value else { return nil }
        return Int(exactly: number)
    }

    /// A number as results write it, such as 16,000, whatever the Mac's region.
    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    static func seconds(_ value: Double) -> String {
        value == value.rounded() ? (value == 1 ? "1 second" : "\(Int(value)) seconds") : String(format: "%.1f seconds", value)
    }

    static func error(_ code: String, _ text: String) -> Outcome {
        Outcome(result: AgentToolResult(status: .error, code: code, text: text))
    }

    static func notAvailable(_ text: String) -> Outcome {
        error("notAvailable", text)
    }

    func approvePluginMutation(_ tool: String, arguments: [String: AgentJSON], tab: AgentTabInfo, client: AgentToolClient, box: AgentCallBox) async -> Outcome? {
        guard client.isCurrent, isInScope(tab, client),
              tab.agentOwnerID == client.id || (tab.agentOwnerID == nil && client.pluginLevel == .actInAllTabs && userTabs(for: client).contains(where: { $0.id == tab.id })) else {
            return Outcome(result: Self.refusal(.p17, AgentPolicy.entry(.p17).sentence))
        }
        let action = tool == "navigate" ? "Navigate this tab" : tool == "close_tab" ? "Close this tab" : "Rename this tab"
        var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: false, kind: .step, isSensitive: false,
                                 offers: [.allowOnce, .deny], action: NSLocalizedString(action, bundle: host.grantLocalizationBundle, comment: ""),
                                 tabID: tab.id, site: tab.url?.host, exactText: arguments["url"]?.stringValue ?? arguments["action"]?.stringValue ?? arguments["name"]?.stringValue,
                                 createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.documentID = tab.documentID
        box.approvalID = card.id
        let answer = await request(card, for: client)
        if let refusal = answerOutcome(answer, card: card, handle: "", client: client) { return refusal }
        box.pluginDecision = approvalDecision(card)
        guard client.isCurrent, !Task.isCancelled, let current = host.tabs(withIDs: [tab.id]).first,
              current.showsSameDocument(as: tab), isInScope(current, client) else { return Self.ended }
        return nil
    }

    func approvalDecision(_ card: AgentApproval) -> AgentActivityEntry.Decision {
        approvals.wasAutomaticallyApproved(card.id) ? .auto : (approvals.asksForAuthentication(card, for: .allowOnce) ? .approvedWithTouchID : .approved)
    }

    /// Shows a card for the client's call and waits for the user's answer, at most until the call's deadline. A session an outside client started with `--deny-approvals` gets a denial at once, and no card opens; nor does one for a call whose session's turn ended or that the user took over.
    func request(_ card: AgentApproval, for client: AgentToolClient) async -> AgentApprovalAnswer {
        guard !client.deniesApprovals else { return .ended(Self.deniedApprovalsReason) }
        guard client.isCurrent else { return .ended(Self.notCurrentReason) }
        var card = card
        if let callDeadline, callDeadline < card.deadline { card.deadline = callDeadline }
        return await approvals.request(card)
    }

    static let deniedApprovalsReason = "This task was started with approvals denied, so Arch denied the step without asking the user."
    static let notCurrentReason = "The session's turn ended or the user took the session over."


    /// A rule's refusal, named in its code and its text.
    static func refusal(_ rule: AgentRule, _ text: String, handle: String? = nil) -> AgentToolResult {
        var structured: [String: AgentJSON] = ["rule": .string(rule.rawValue)]
        if let handle { structured["tab"] = .string(handle) }
        return AgentToolResult(status: .refused, code: rule.rawValue, text: "\(text) (\(rule.rawValue))", structured: .object(structured))
    }

    /// A value a step needs, or the outcome that ends the call without it.
    enum Resolved<Value> {
        case value(Value)
        case outcome(Outcome)
    }
}

/// Who a call is for: an outside client's grant, or an in-app session. The host runs both on the same path and reads the same facts from both; a session adds its site scope (P13) and the turn and take-over the call belongs to.
struct AgentToolClient {
    /// What an in-app session adds to a call: its site scope, its reader excerpt, and the turn and take-over the call belongs to.
    struct Session {
        var siteScope: [String]
        var hasSearchResults: Bool
        var readerExcerpt: AgentReaderExcerpt?
        /// The turn and the take-over the call arrived in; a call whose turn ended or whose session the user took over meanwhile reads and acts on nothing more.
        var callEpoch = 0
        var takeoverGeneration = 0
    }

    /// The grant's or session's ID, which owns its agent tabs.
    var id: UUID
    var personaID: UUID
    var grantScope: AgentGrantScope?
    /// The space where its agent folder goes; one that is gone falls back to the Persona's first.
    var spaceID: UUID
    var level: AgentAccessLevel
    var scopes: AgentGrantScopes
    /// The name cards and Touch ID's reason give the client: an outside client's as Arch verified it, also for a session it started, or the title of a session the user started.
    var name: String
    /// The agent folder's name: the client's name, as "Claude Code", or the session's title (docs/agents.md, Agent folders).
    var folderName: String
    /// The policy's kind of client: an in-app session has a site scope, which applies to its navigation in Ask Before Acting (P13), also in a session an outside client started.
    var kind: AgentClientKind
    /// Whether the access comes from an outside client, whose sensitive Allow and Share count only after Touch ID or the login password: a grant, or a session an outside client started with `arch-cli task`.
    var isOutsideClient: Bool
    /// A session an outside client started with `--deny-approvals`: each card is denied at once, and none opens.
    var deniesApprovals = false
    var pluginLevel: AgentPluginGrantChoice.Level?
    var pluginAutomaticallyApproves = false
    var pluginIsCurrent: (@MainActor () -> Bool)?
    /// Set for an in-app session.
    var session: Session?
    /// The user's tabs an in-app session reaches: its Persona's, or every Persona's.
    var tabRange: AgentTabRange = .persona
    /// The private window's session an in-app session started there runs in: its agent tabs open there, and the user's tabs it reaches are that session's, whatever its tab range.
    var privateSessionID: UUID?
    /// The in-app session itself, whose scope the host checks written addresses and redirect hops against and adds the addresses the user allows to.
    var inAppSession: AgentSession?
    /// A bounded run limits normal tools to its supplied tabs and the tabs it opens.
    var runScope: AgentRunToolScope?

    init(grant: AgentGrant) {
        id = grant.id
        personaID = grant.personaID
        grantScope = grant.scope
        spaceID = grant.spaceID
        level = grant.level
        scopes = grant.scopes
        name = grant.client.displayName
        folderName = AgentToolHost.folderName(for: grant.client)
        kind = .outside
        isOutsideClient = true
    }

    @MainActor init(plugin access: AgentPluginAccess) {
        self.init(grant: access.grant)
        privateSessionID = access.privateSessionID
        pluginLevel = access.record.choice.level
        pluginAutomaticallyApproves = access.record.choice.approvals == .automatic
        pluginIsCurrent = { access.isCurrent() }
        isOutsideClient = false
    }

    /// An in-app session, whose `search_history` follows Let In-App Agents Search History and which starts no tasks of its own.
    @MainActor init(session: AgentSession, searchesHistory: Bool) {
        id = session.id
        personaID = session.personaID
        spaceID = session.spaceID
        level = session.mode
        scopes = AgentGrantScopes(searchHistory: searchesHistory, startTasks: false)
        // A session an outside client started names the client as Arch verified it, never words of the client's task.
        name = session.cardName
        folderName = session.title
        kind = .inApp
        isOutsideClient = session.isFromOutsideClient
        if case .outsideClient(_, _, true) = session.origin { deniesApprovals = true }
        tabRange = session.tabRange
        privateSessionID = session.privateSessionID
        self.session = Session(siteScope: session.scope.sites, hasSearchResults: session.scope.searchResults != nil,
                               readerExcerpt: session.readerExcerpt,
                               callEpoch: session.callEpoch, takeoverGeneration: session.takeoverGeneration)
        inAppSession = session
    }

    /// Whether the call's session still runs it: not ended, not taken over, and in the turn and take-over it arrived in. An outside client's grant always does.
    @MainActor var isCurrent: Bool {
        if let runScope, !runScope.isCurrent() { return false }
        if let pluginIsCurrent, !pluginIsCurrent() { return false }
        guard let owner = inAppSession, let session else { return true }
        return !owner.hasEnded && !owner.isTakenOver && owner.callEpoch == session.callEpoch && owner.takeoverGeneration == session.takeoverGeneration
    }
}

// MARK: In-app sessions

/// An in-app session's calls (docs/agents.md, In-app sessions; Site scope and navigation): every tool runs on the grant's path (`run(_:for:state:)`) with the session's own tool state (`AgentSession.toolState`), the session as the agent folder's owner, its site scope for written addresses and redirect hops (P13), and its cards in its panel. The session's details, lists, and guide are its own, a question waits only during a turn, and Take Over shows the tab a read is using.
extension AgentToolHost {
    /// The tools an in-app session runs: every served tool but `approval_wait`, since a session's call waits on its card instead of answering `approvalPending`.
    nonisolated static let sessionServedTools = servedTools.filter { $0 != "approval_wait" } + ["list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "rename_tab"]

    /// The tools an in-app session in `mode` with `scopes` can call, in catalog order, for its `tools/list`, then `propose_hook` and, outside Read Only, which refuses it, `rename_tab`.
    static func sessionTools(for mode: AgentAccessLevel, scopes: AgentGrantScopes) -> [AgentTool] {
        tools(for: mode, scopes: scopes, served: sessionServedTools) + [AgentToolCatalog.proposeHook] + (mode == .readOnly ? [] : [AgentToolCatalog.renameTab])
    }

    func run(_ call: AgentToolCall, in session: AgentSession, searchesHistory: Bool) async -> AgentToolResult {
        await runSession(call, in: session, searchesHistory: searchesHistory).result
    }

    /// Runs an in-app session's call, with its result, the step the transcript shows, the site the activity log records, and the user's decision when a card asked.
    func runSession(_ call: AgentToolCall, in session: AgentSession, searchesHistory: Bool) async -> Outcome {
        guard let tool = AgentToolCatalog.tool(named: call.name) else { return Self.error("unknownTool", "Arch has no tool named \(call.name).") }
        guard Self.sessionServedTools.contains(tool.name) else { return Self.notAvailable("In-app sessions do not run \(tool.name).") }
        // The harness checks guide's arguments itself, so an unknown topic is answered with the topic names, as arch-cli guide answers it, and a null topic gives the guide.
        if tool.name == "guide" { return Outcome(result: AgentHarness.guideResult(arguments: call.arguments, inSession: true)) }
        if let problem = Self.problem(with: call.arguments, for: tool) { return Self.error("invalidArguments", problem) }
        if tool.name == "ask_user" {
            guard session.isTurnRunning, !session.hasEnded, !session.isTakenOver, session.acceptsQuestions else {
                return Outcome(result: AgentToolResult(status: .refused, code: "stopped", text: "This session is not accepting questions for this turn."))
            }
            if case .outsideClient(_, _, true) = session.origin {
                return Outcome(result: AgentToolResult(status: .denied, code: "notAvailable", text: "This task was started with user prompts disabled."))
            }
        }
        let client = AgentToolClient(session: session, searchesHistory: searchesHistory)
        // Take Over shows the tab a read is using.
        var reading: UUID?
        if tool.name == "read_text" || tool.name == "snapshot", let id = call.arguments["tab"]?.stringValue.flatMap(session.handles.tabs.id(for:)) {
            reading = session.beganReading(id)
        }
        defer { if let reading { session.finishedReading(reading) } }
        let outcome = await run(call, for: client, state: session.toolState)
        // The full addresses behind a snapshot's link refs are seen, so that writing one of them opens it without asking.
        if tool.name == "snapshot", outcome.result.status == .ok, client.isCurrent,
           let id = call.arguments["tab"]?.stringValue.flatMap(session.handles.tabs.id(for:)), let record = session.toolState.snapshots.records[id] {
            var scope = session.scope
            record.refs.values.compactMap(\.href).forEach { scope.see($0) }
            if scope != session.scope { session.scope = scope }
        }
        return outcome
    }

    /// An in-app session's details (docs/agents.md, Tools ▸ Catalog): its mode, its Persona and space, its site scope, its tabs, and what asks. The Persona and space read as "Persona / Space".
    private func sessionInfo(ofSession client: AgentToolClient, handles: inout AgentGrantHandles) -> AgentToolResult {
        let session = client.session ?? AgentToolClient.Session(siteScope: [], hasSearchResults: false)
        let isPrivate = client.privateSessionID != nil
        let persona = isPrivate ? AgentService.privateWindowPlace : host.personas.first { $0.id == client.personaID }?.name ?? "deleted"
        let space = space(of: client)
        let spaceHandle = space.map { handles.spaces.handle(for: $0.id) }
        let place = isPrivate ? "a private window, whose storage is its own and in memory only, and of which Arch keeps nothing once it closes"
            : space.map { "\(persona) / \($0.name) (\(spaceHandle ?? ""))" } ?? "the \(persona) Persona"
        let openTabs = host.agentTabs(of: client.id).count
        let shared = handles.sharedTabIDs.map { handles.tabs.handle(for: $0) }
        let asks = Self.whatAsksInSession(client.level, tabRange: client.tabRange, isPrivate: isPrivate)
        let sites = session.siteScope.isEmpty ? "no sites yet" : session.siteScope.joined(separator: ", ")
        var lines = ["This session works in \(place), in \(client.level.title)."]
        // The site scope decides only what asks in Ask Before Acting; naming it in another mode reads as a limit that is not there.
        if client.level == .askBeforeActing {
            lines.append("Site scope: \(sites)\(session.hasSearchResults ? ", and the search engine's results address" : ""). It decides only which addresses you write open without asking.")
        } else {
            lines.append("Sites: every site.")
        }
        lines.append("Agent tabs: \(openTabs == 0 ? "none" : String(openTabs)) open, \(isPrivate ? "among the private window's tabs" : "in the agent folder \u{201C}\(client.folderName)\u{201D}"). Tabs the user shared: \(shared.isEmpty ? "none" : shared.joined(separator: ", ")).")
        lines.append(contentsOf: asks)
        if let excerpt = session.readerExcerpt, handles.sharedTabIDs.contains(excerpt.tabID),
           host.userTabs(in: client.personaID).contains(where: excerpt.matches) {
            if let text = excerpt.selection { lines.append("Selected text shared from the reader:\n" + AgentUntrusted.wrap(text, url: excerpt.url)) }
            if let reply = excerpt.reply { lines.append("Previous model answer shared from the reader:\n" + AgentUntrusted.wrap(reply, url: excerpt.url)) }
        }
        let structured: AgentJSON = [
            "mode": .string(client.level.rawValue),
            "persona": .string(persona),
            "private": .bool(isPrivate),
            "space": space.map { ["handle": .string(spaceHandle ?? ""), "name": .string($0.name)] } ?? .null,
            "siteScope": client.level == .askBeforeActing ? ["sites": .array(session.siteScope.map(AgentJSON.string)), "searchResults": .bool(session.hasSearchResults)] : .null,
            "agentTabs": .number(Double(openTabs)),
            "sharedTabs": .array(shared.map(AgentJSON.string)),
            "asks": .array(asks.map(AgentJSON.string)),
            "scopes": ["searchHistory": .bool(client.scopes.searchHistory)],
        ]
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: structured)
    }

    /// What asks the user or is refused at each mode in an in-app session (docs/agents.md, Modes; Site scope and navigation).
    static func whatAsksInSession(_ level: AgentAccessLevel, tabRange: AgentTabRange = .persona, isPrivate: Bool = false) -> [String] {
        let range = switch tabRange {
        case .space: "every tab of your space"
        case .persona: "every tab of your Persona"
        case .allPersonas: "every tab of every Persona"
        }
        let reach = !isPrivate ? range : "every tab of your private window and \(range)"
        let interactions: String
        switch level {
        case .readOnly: interactions = "Interactions other than scroll and hover are refused, and so are request_approval, run_script, the cookie changes, choose_files, answer_sign_in, answer_dialog, and a page's downloads, file choosers, dialogs, and links to other apps."
        case .askBeforeActing: interactions = "Each interaction asks the user first, and so do submissions, purchases, personal data, the files choose_files gives a page's file chooser, its permission requests, its downloads, and its links to other apps. You answer a page's dialogs, passkey requests, and account choosers with answer_dialog and an HTTP sign-in with answer_sign_in; Arch asks the user once on a card, then gives your answer."
        case .actInAgentTabs: interactions = "Interactions in your own agent tabs run without asking, also on sites outside the scope: you type into password, code, and payment fields, solve bot checks, answer a page's file chooser with choose_files, its dialogs, passkey requests, and account choosers with answer_dialog, and an HTTP sign-in with answer_sign_in, and Arch grants permission requests. Actions in a tab the user shared for acting run without asking too, and so do its dialogs, HTTP sign-ins, and file choosers while you act there."
        case .alwaysAllow: interactions = "The user chose Always Allow: nothing asks. You act without asking in \(reach) as well as your agent tabs, with no sharing needed: call list_tabs with scope all for their handles. Interactions run without asking in every one of them, you type into password, code, and payment fields, solve bot checks, answer a page's file chooser with choose_files, its dialogs, passkey requests, and account choosers with answer_dialog, and an HTTP sign-in with answer_sign_in, and Arch grants permission requests. Call request_approval only when you are unsure the user wants a step."
        }
        let addresses = level == .askBeforeActing
            ? "An address you write opens without asking only when a page or the user showed it, when it is the search engine's results address, or when it is the bare origin of a site in scope; any other address asks the user, and so does a redirect of it to a site outside the scope."
            : "An address you write opens without asking."
        return [
            "Reading runs without asking, and so does following a link by its ref. \(addresses) \(interactions)",
            "Arch refuses only tabs you were not given: you open and read any site, a local file, or an engine's internal page as the mode allows. Downloads and links to other apps are refused in Read Only, ask the user in Ask Before Acting, and go ahead in the other modes. list_tabs with scope all lets you read \(reach)\(level == .alwaysAllow ? "" : "; to act in one of the user's tabs, call request_tab with access act, and once the user shares it, act in it"). Navigating or closing one of the user's tabs follows the mode like any action. list_files and read_file read files on this Mac in every mode; write_file writes without asking in Act in Agent Tabs and Always Allow and asks in Ask Before Acting. When a step needs something only the user has, call hand_to_user.",
        ]
    }

    /// The spaces of the session's tab range: its Persona's, or every Persona's with its own first, each named "Persona / Space" when the range spans Personas. Agent tabs open only in the session's own space.
    private func listSpaces(ofSession client: AgentToolClient, handles: inout AgentGrantHandles) -> AgentToolResult {
        let personas = allowedPersonas(for: client)
        let spaces = allowedSpaces(for: client)
        let agentTabs = host.agentTabs(of: client.id)
        let namesPersonas = client.grantScope != nil || client.tabRange == .allPersonas
        var rows: [AgentJSON] = []
        var lines: [String] = []
        for space in spaces {
            let handle = handles.spaces.handle(for: space.id)
            let count = agentTabs.filter { $0.spaceID == space.id }.count
            var row: [String: AgentJSON] = ["handle": .string(handle), "name": .string(space.name), "agentTabs": .number(Double(count))]
            let persona = personas.first { host.spaces(in: $0.id).contains { $0.id == space.id } }?.name
            if namesPersonas { row["persona"] = persona.map(AgentJSON.string) }
            rows.append(.object(row))
            let place = namesPersonas ? "\(persona ?? "") / \(space.name)" : space.name
            let own = space.id == client.spaceID ? "  (this session's space, where open_tab opens agent tabs)" : ""
            lines.append("\(handle)  \(place)  \(count == 1 ? "1 agent tab" : "\(count) agent tabs")\(own)")
        }
        let persona = host.personas.first { $0.id == client.personaID }?.name ?? "deleted"
        let count = spaces.count == 1 ? "1 space" : "\(spaces.count) spaces"
        let summary = client.privateSessionID != nil
            ? (spaces.isEmpty ? "This session runs in a private window, which has no spaces; open_tab opens agent tabs in the private window."
                : "This session runs in a private window; open_tab opens agent tabs there unless you give one of these spaces of its tab range.")
            : client.grantScope != nil ? "This grant allows \(count)."
            : client.tabRange == .allPersonas ? "This session reaches every Persona: \(personas.count == 1 ? "1 Persona" : "\(personas.count) Personas") with \(count)."
            : spaces.isEmpty ? "The \(persona) Persona has no spaces." : "The \(persona) Persona has \(count)."
        let list = Self.fitted(summary, lines, rows, noun: "space")
        var structured: [String: AgentJSON] = ["spaces": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return AgentToolResult(status: .ok, text: list.text, structured: .object(structured))
    }

    /// The session's agent tabs, or the tabs the user shared, in sidebar order.
    private func listTabs(shared: Bool, ofSession client: AgentToolClient, handles: inout AgentGrantHandles) -> AgentToolResult {
        let sharedIDs = Set(handles.sharedTabIDs)
        let tabs = shared ? sessionUserTabs(client).filter { sharedIDs.contains($0.id) } : host.agentTabs(of: client.id)
        let viewedID = client.inAppSession?.viewedTabID?()
        var rows: [AgentJSON] = []
        var lines: [String] = []
        for tab in tabs {
            let handle = handles.tabs.handle(for: tab.id)
            var row: [String: AgentJSON] = ["handle": .string(handle), "viewed": .bool(tab.id == viewedID)]
            var line = handle + (tab.id == viewedID ? "  viewed by the user" : "")
            let reduced = tab.url.map(AgentAddress.reduced)
            let title = Self.pageName(tab.title, url: tab.url)
            row["title"] = .string(title)
            if shared {
                row["host"] = tab.url?.host.map(AgentJSON.string) ?? .null
                line += "  \(title)  \(tab.url?.host ?? "")"
            } else {
                row["url"] = reduced.map { .string($0.absoluteString) } ?? .null
                row["loading"] = .bool(tab.isLoading)
                row["engine"] = .string(tab.engine.rawValue)
                line += "  \(title)  \(reduced?.absoluteString ?? "")\(tab.isLoading ? "  loading" : "")"
            }
            rows.append(.object(row))
            lines.append(line)
        }
        let kind = shared ? "shared" : "agent"
        let summary: String
        switch tabs.count {
        case 0: summary = shared ? "The user has shared no tabs with this session." : "This session has no agent tabs open."
        case 1: summary = "1 \(kind) tab."
        default: summary = "\(tabs.count) \(kind) tabs."
        }
        let list = Self.fitted(summary, lines, rows, noun: "tab")
        var structured: [String: AgentJSON] = ["scope": .string(kind), "tabs": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return AgentToolResult(status: .ok, text: list.text, structured: .object(structured))
    }

    /// Every tab the session's tab range or the grant reaches, the user's and the agent's, with a handle each; the user's tabs become readable to the client without sharing.
    private func listAllTabs(_ client: AgentToolClient, handles: inout AgentGrantHandles) -> AgentToolResult {
        let users = client.pluginLevel == nil ? reachableUserTabs(client) : userTabs(for: client)
        var seen: Set<UUID> = []
        let tabs = (users + host.agentTabs(of: client.id)).filter { isInScope($0, client) && seen.insert($0.id).inserted }
        // The tab selected in the window the user last sent from, for "this page"; outside clients have none.
        let viewedID = client.inAppSession?.viewedTabID?()
        var rows: [AgentJSON] = []
        var lines: [String] = []
        for tab in tabs {
            let handle = handles.tabs.handle(for: tab.id)
            let isUsers = tab.agentOwnerID == nil
            if isUsers { handles.listedUserTabIDs.insert(tab.id) }
            var row: [String: AgentJSON] = ["handle": .string(handle), "owner": .string(isUsers ? "user" : "agent"), "viewed": .bool(tab.id == viewedID)]
            var line = "\(handle)  \(isUsers ? "user" : "agent")\(tab.id == viewedID ? "  viewed by the user" : "")"
            let title = Self.pageName(tab.title, url: tab.url)
            let address = tab.url.map { AgentAddress.reduced($0).absoluteString }
            row["title"] = .string(title)
            row["url"] = address.map(AgentJSON.string) ?? .null
            line += "  \(title)  \(address ?? "")"
            rows.append(.object(row))
            lines.append(line)
        }
        let persona = client.tabRange == .allPersonas ? "every Persona" : "its Persona"
        let range = client.privateSessionID == nil ? persona : "its private window and \(client.tabRange == .space ? "its space" : persona)"
        let reach = client.session == nil ? "the grant's Personas and spaces" : "the session's tab range (\(range))"
        let summary = "\(tabs.count) tabs in \(reach). Read any of them with snapshot, read_text, screenshot, read_cookies, or wait_for; \(client.level == .alwaysAllow ? "act in any of them without asking" : "to act in one of the user's tabs, call request_tab with access act")."
        let list = Self.fitted(summary, lines, rows, noun: "tab")
        var structured: [String: AgentJSON] = ["scope": "all", "tabs": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return AgentToolResult(status: .ok, text: list.text, structured: .object(structured))
    }

}

/// Resumes a continuation once, with the first of the answers that may come, as a page's answer and a timer, on whatever thread each comes.
final class AgentOnce<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value?, Never>?

    private var ended = false

    init(_ continuation: CheckedContinuation<Value?, Never>? = nil) {
        self.continuation = continuation
    }

    /// A cancellation or timeout can end a read before its continuation is installed.
    func begin(_ continuation: CheckedContinuation<Value?, Never>) -> Bool {
        let shouldStart = lock.withLock {
            guard !ended else { return false }
            self.continuation = continuation
            return true
        }
        if !shouldStart { continuation.resume(returning: nil) }
        return shouldStart
    }

    func resume(with value: Value?) {
        let waiting = lock.withLock {
            ended = true
            defer { continuation = nil }
            return continuation
        }
        waiting?.resume(returning: value)
    }
}
