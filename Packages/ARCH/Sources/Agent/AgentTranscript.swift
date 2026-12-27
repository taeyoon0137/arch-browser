// The in-app conversation shown in the agent panel (docs/agents.md, The agent panel).
// It holds user messages, CLI replies and thinking, host tool steps, notices, errors with one action, and each turn's model and tokens.
// It remains in memory until the session is deleted or Arch quits. Tool steps come from the host, so the panel shows what Arch did.
import AgentControl
import AI
import Foundation

/// A tool call as the panel names it: "Listed the agent tabs", with the tab it concerns and how it ended.
public struct AgentStep: Equatable, Sendable {
    public var tool: String
    public var sentence: String
    /// The handle of the tab the call named, such as `t1`, which the step's button shows.
    public var tabHandle: String?
    public var tabID: UUID?
    public var status: AgentResultStatus
    /// The sentence in English, for the task events that outside clients read; nil when it is `sentence`.
    public var sourceSentence: String? = nil
    /// The first `AgentStepText.resultLimit` bytes of the result's text, which the panel shows when the user opens the step. It stays in memory for display only: no task event, kept conversation, or model gets it.
    public var resultText: String? = nil
    /// An `ask_user` step's question and the user's answer, or what a step asked to do and the instruction the user wrote instead of allowing it. The panel keeps both in view as the conversation's own words (`AgentTurn.kept`); nil for every other step.
    public var question: AgentStepQuestion? = nil
}

/// The question an `ask_user` step asked and how the user answered it.
public struct AgentStepQuestion: Equatable, Sendable {
    /// The question as the agent wrote it.
    public var text: String
    /// The offered answer the user chose or the text they wrote; nil when the question ended without an answer, as after Cancel or when time ran out.
    public var answer: String?
}

/// A successful read's local document identity. These values never enter a model message.
struct AgentReadPage: Hashable {
    let tabID: UUID
    let handle: String
    let documentID: UUID
    let url: URL
    let ownerID: UUID?
}

/// What the panel offers beside an error, one action each (`docs/ai.md`, Errors).
public enum AgentErrorAction: Equatable, Sendable {
    /// Sends the last message again.
    case retry
    /// Opens the built-in terminal with the tool's sign-in typed.
    case signIn(AIProviderID)
    case openAISettings
}

/// One identified item shown in an in-app session's transcript.
public struct AgentTranscriptItem: Identifiable, Equatable, Sendable {
    /// The message, step, notice, error, or footer represented by an item.
    public enum Kind: Equatable, Sendable {
        case user(String)
        case reply(String)
        /// Shown collapsed.
        case thinking(String)
        case step(AgentStep)
        case notice(String)
        case error(String, AgentErrorAction?)
        /// The model and tokens under a turn; a subscription shows no cost.
        case turnFooter(model: AIModelRef?, usage: AIUsage?)
    }

    public let id: UUID
    public var kind: Kind
    /// When the item arrived, which the panel uses for how long a turn worked.
    public let date: Date
    /// Populated only on a turn footer, from successful host calls in that turn.
    var pagesRead: [AgentReadPage] = []

    init(_ kind: Kind) {
        id = UUID()
        self.kind = kind
        date = Date()
    }

    /// An item of a kept conversation, with its own identity and time.
    init(id: UUID, date: Date, kind: Kind) {
        self.id = id
        self.kind = kind
        self.date = date
    }
}

/// Builds one session's in-memory transcript and tracks its current turn.
struct AgentTranscript: Equatable {
    private(set) var items: [AgentTranscriptItem] = []
    private(set) var retryableErrorID: UUID?
    /// The current turn's usage and whether its reply or thinking is still growing.
    private var turnUsage: AIUsage?
    private var turnPages: [AgentReadPage] = []
    private var turnStartIndex = 0
    /// Where the turn before the running one began.
    private var previousTurnStartIndex = 0
    private var growing: Growing?
    var isStreaming: Bool { growing != nil }

    /// The kind of the last item while streamed text still grows it.
    private enum Growing: Equatable {
        case reply, thinking
    }

    /// The transcript of a kept conversation that reopens, with no turn running.
    mutating func restore(_ items: [AgentTranscriptItem]) {
        self.items = items
        turnStartIndex = items.count
    }

    /// Appends an item and tracks whether its error can be retried.
    mutating func append(_ kind: AgentTranscriptItem.Kind) {
        growing = nil
        let item = AgentTranscriptItem(kind)
        items.append(item)
        if case .error(_, let action) = kind {
            retryableErrorID = action == .retry ? item.id : nil
        }
    }

    /// Puts an item of a turn that already ended at the end of that turn, before its footer: the turn before the running one when `afterNewerTurn`, otherwise the last turn. A turn that failed has no footer, so the item goes after its last item. The item that grows streamed text stays the same.
    mutating func appendLate(_ kind: AgentTranscriptItem.Kind, afterNewerTurn: Bool) {
        let range = afterNewerTurn ? previousTurnStartIndex..<turnStartIndex : turnStartIndex..<items.count
        guard afterNewerTurn || !range.isEmpty else { return append(kind) }
        let index = items[range].lastIndex(where: { if case .turnFooter = $0.kind { return true } else { return false } }) ?? range.upperBound
        guard index < items.count else { return append(kind) }
        items.insert(AgentTranscriptItem(kind), at: index)
        if index < turnStartIndex { turnStartIndex += 1 }
    }

    /// Resets per-turn state and appends the user's message unless retrying.
    mutating func beginTurn(_ text: String, isRetry: Bool, notice: String? = nil) {
        previousTurnStartIndex = turnStartIndex
        turnStartIndex = items.count
        retryableErrorID = nil
        turnUsage = nil
        turnPages = []
        // A turn that Arch starts, as when a watch fires, shows Arch's notice instead of a message of the user's.
        if let notice { append(.notice(notice)) } else if !isRetry { append(.user(text)) }
    }

    /// Streamed text joins the reply it continues.
    mutating func replyText(_ text: String) {
        if growing == .reply, case .reply(let earlier)? = items.last?.kind {
            items[items.count - 1].kind = .reply(earlier + text)
        } else {
            append(.reply(text))
            growing = .reply
        }
    }

    /// Joins streamed thinking text to the current thinking item. Empty text begins a thinking item when none is growing, since a provider can report that it thought without sharing the text, which the panel then says.
    mutating func thinkingText(_ text: String) {
        if growing == .thinking, case .thinking(let earlier)? = items.last?.kind {
            guard !text.isEmpty else { return }
            items[items.count - 1].kind = .thinking(earlier + text)
        } else {
            append(.thinking(text))
            growing = .thinking
        }
    }

    mutating func usage(_ usage: AIUsage) {
        turnUsage = usage
    }

    /// Reports whether any completed transcript item records a read of the tab.
    func containsRead(of tabID: UUID) -> Bool {
        items.contains { $0.pagesRead.contains { $0.tabID == tabID } }
    }

    /// Records a distinct page read for the current turn.
    mutating func read(_ page: AgentReadPage) {
        if !turnPages.contains(page) { turnPages.append(page) }
    }

    /// The footer under a turn that ended, with the model that held it.
    mutating func endTurn(model: AIModelRef?) {
        append(.turnFooter(model: model, usage: turnUsage))
        if let index = (turnStartIndex..<items.count - 1).reversed().first(where: {
            if case .reply = items[$0].kind { return true }
            return false
        }) {
            items[index].pagesRead = turnPages
        } else {
            items[items.count - 1].pagesRead = turnPages
        }
        turnPages = []
        turnUsage = nil
    }

    /// The name of the current turn's latest stage, as the panel heads its steps, or nil before the agent names one.
    var currentStageTitle: String? {
        for item in items[min(turnStartIndex, items.count)...].reversed() {
            if case .step(let step) = item.kind, step.isStage { return step.sentence }
        }
        return nil
    }

    /// The last thing the user wrote, for Retry.
    var lastUserMessage: String? {
        items.reversed().lazy.compactMap { item -> String? in
            if case .user(let text) = item.kind { return text }
            return nil
        }.first
    }
}

/// The step sentences of the tools this build's host runs, and a plain one for the rest.
package enum AgentStepText {
    /// `hostStep` is the tool host's sentence for a step that acts or navigates, such as "Clicked “Next” on example.org", whose page names stand in quotes.
    static func step(for call: AgentToolCall, result: AgentToolResult, tabHandle: String?, tabID: UUID?, hostStep: String? = nil, shownStep: String? = nil) -> AgentStep {
        AgentStep(tool: call.name, sentence: sentence(for: call, result: result, hostStep: shownStep ?? hostStep), tabHandle: tabHandle, tabID: tabID, status: result.status,
                  sourceSentence: sentence(for: call, result: result, hostStep: hostStep, localizes: false), resultText: shownResult(result.text), question: question(for: call, result: result, shownStep: shownStep ?? hostStep))
    }

    /// An `ask_user` call's question and the answer its result carries, or, for a step whose card the user answered with an instruction, what the step asked to do and that instruction. Nil for any other call.
    static func question(for call: AgentToolCall, result: AgentToolResult, shownStep: String?) -> AgentStepQuestion? {
        if let reply = result.structured?.objectValue?["reply"]?.stringValue {
            return AgentStepQuestion(text: call.name == "request_approval" ? call.arguments["summary"]?.stringValue ?? "" : sentence(for: call, result: result, hostStep: shownStep, tellsOutcome: false), answer: reply)
        }
        guard call.name == "ask_user" else { return nil }
        let answer = result.status == .ok ? result.structured?.objectValue?["answer"]?.stringValue : nil
        return AgentStepQuestion(text: call.arguments["question"]?.stringValue ?? "", answer: answer)
    }

    /// The most of a result's text that a step keeps for the panel, in UTF-8 bytes.
    static let resultLimit = 20_000

    /// The result's text without its untrusted markers (`AgentUntrusted.unwrapped(_:)`), cut at a character within `resultLimit` bytes with a final ellipsis, or nil when it has none.
    static func shownResult(_ result: String) -> String? {
        let text = AgentUntrusted.unwrapped(result)
        guard !text.isEmpty else { return nil }
        guard text.utf8.count > resultLimit else { return text }
        var bytes = 0
        var kept = ""
        for character in text {
            bytes += character.utf8.count
            if bytes > resultLimit { break }
            kept.append(character)
        }
        return kept + "\u{2026}"
    }

    /// The step a tool names when the host gives no sentence of its own, as "Requested a command run".
    private static func requested(_ tool: String, _ text: (String.LocalizationValue) -> String) -> String {
        text("Requested \(name(of: tool, text))")
    }

    /// A tool's name in the language Arch runs in, for the actions that a proposed hook's sheet lists.
    package static func name(of tool: String) -> String {
        name(of: tool) { localized($0) }
    }

    /// What a tool lets an agent do, as a list of actions says it (`HookRegistry.actions(of:)`): a page tool in words of its own, any other tool by its name.
    package static func action(of tool: String) -> String {
        switch tool {
        case "screenshot": localized("Take a screenshot")
        case "click": localized("Click")
        case "type": localized("Type")
        case "fill_input": localized("Fill a field with protected input")
        case "press": localized("Press keys")
        case "select_option": localized("Choose an option")
        case "scroll": localized("Scroll")
        case "hover": localized("Hover")
        case "drag": localized("Drag")
        case "run_script": localized("Run a script")
        case "read_cookies": localized("Read cookies")
        case "set_cookie": localized("Change a cookie")
        case "delete_cookies": localized("Delete cookies")
        case "choose_files": localized("Choose files")
        case "answer_sign_in": localized("Answer a sign-in")
        case "answer_dialog": localized("Answer a dialog")
        case "wait_for": localized("Wait")
        case "watch_tab": localized("Watch a tab")
        case "read_site_storage": localized("Read site storage")
        case "set_site_storage": localized("Change site storage")
        case "clear_site_storage": localized("Clear site storage")
        case "read_network_log": localized("Read the network log")
        case "save_page": localized("Save the page")
        case "print_page": localized("Print the page")
        case "page_command": localized("Control the page (including printing)")
        case "go_home": localized("Open the home page")
        case "open_link": localized("Open a link")
        case "skip_media_track": localized("Skip a media track")
        default: name(of: tool)
        }
    }

    /// A readable name for each tool, never its identifier.
    private static func name(of tool: String, _ text: (String.LocalizationValue) -> String) -> String {
        let name: String
        switch tool {
        case "read_text": name = text("the page text")
        case "snapshot": name = text("the page outline")
        case "screenshot": name = text("a screenshot")
        case "click": name = text("a click")
        case "type": name = text("typing")
        case "fill_input": name = text("protected input")
        case "press": name = text("a key press")
        case "select_option": name = text("an option choice")
        case "scroll": name = text("a scroll")
        case "hover": name = text("a hover")
        case "drag": name = text("a drag")
        case "run_script": name = text("a script run")
        case "read_cookies": name = text("the cookies")
        case "set_cookie": name = text("a cookie change")
        case "delete_cookies": name = text("a cookie deletion")
        case "list_persona_cookies", "export_cookies": name = text("the cookies")
        case "set_persona_cookie", "copy_cookies", "import_cookies": name = text("a cookie change")
        case "delete_persona_cookies": name = text("a cookie deletion")
        case "choose_files": name = text("a file choice")
        case "answer_sign_in": name = text("a sign-in answer")
        case "answer_dialog": name = text("a dialog answer")
        case "list_files": name = text("a file list")
        case "read_file": name = text("a file read")
        case "write_file": name = text("a file write")
        case "run_command": name = text("a command run")
        case "install_plugin", "install_web_store_extension": name = text("a plugin install")
        case "list_plugins": name = text("the list of plugins")
        case "set_plugin_enabled", "set_plugin_private_windows", "revoke_plugin_access", "set_plugin_setting", "allow_extension_on_site": name = text("a plugin change")
        case "remove_plugin": name = text("a plugin removal")
        case "run_extension_action": name = text("an extension action")
        case "watch_tab": name = text("a tab watch")
        case "list_watches": name = text("the list of watches")
        case "unwatch": name = text("the end of a watch")
        case "watch_events": name = text("browser events")
        case "list_sessions": name = text("the list of sessions")
        case "read_session": name = text("another session\u{2019}s conversation")
        case "list_pings": name = text("the list of scheduled pings")
        case "wait_for": name = text("a wait")
        case "list_downloads": name = text("the list of downloads")
        case "search_history": name = text("a history search")
        case "request_approval": name = text("your approval")
        case "hand_to_user": name = text("your help in a tab")
        case "approval_wait": name = text("a wait for your answer")
        case "rename_tab": name = text("a tab name")
        case "set_keep_awake": name = text("a keep-awake change")
        case "propose_hook": name = text("a hook")
        case "list_hooks": name = text("the list of hooks")
        case "create_hook", "update_hook", "pause_hook", "resume_hook", "move_hook", "duplicate_hook": name = text("a hook change")
        case "delete_hook", "clear_hook_activity": name = text("a hook deletion")
        case "run_hook": name = text("a hook run")
        case "add_network_rule", "remove_network_rule": name = text("a network rule change")
        case "archive_session", "delete_session", "rename_session", "stop_session": name = text("a conversation change")
        case "cancel_ping", "schedule_ping": name = text("a scheduled ping change")
        case "clear_finished_downloads", "control_download": name = text("a download change")
        case "clear_history", "delete_history_entry": name = text("a history change")
        case "clear_http_cache", "clear_site_data", "clear_site_storage", "set_site_storage": name = text("a site data change")
        case "close_favorite", "close_other_tabs", "delete_pinned_tab", "duplicate_tab", "edit_favorite", "favorite_to_tab", "keep_agent_tabs", "move_tab_out_of_folder", "open_favorite", "open_remote_tab", "rename_user_tab": name = text("a tab change")
        case "close_window", "open_window", "small_window": name = text("a window change")
        case "create_persona", "delete_persona", "merge_persona", "rename_persona": name = text("a Persona change")
        case "data_folder": name = text("the data folder")
        case "delete_keychain_item", "set_keychain_item": name = text("a Keychain change")
        case "go_home", "open_link", "page_command", "print_page", "save_page", "skip_media_track": name = text("a page action")
        case "list_ai_providers": name = text("the AI provider list")
        case "list_all_downloads": name = text("the list of downloads")
        case "list_conversations": name = text("the conversation list")
        case "list_grants": name = text("the list of grants")
        case "list_keychain_items": name = text("the Keychain item list")
        case "list_network_rules": name = text("the network rules")
        case "list_personas": name = text("the Persona list")
        case "list_plugin_commands": name = text("the plugin commands")
        case "list_remote_tabs": name = text("the remote tabs")
        case "list_settings": name = text("the settings")
        case "list_shortcuts": name = text("the shortcuts")
        case "list_site_permissions": name = text("the site permissions")
        case "list_site_rules": name = text("the site rules")
        case "list_site_search": name = text("the site searches")
        case "list_windows": name = text("the window list")
        case "merge_space", "move_folder_out", "move_space", "place_folder", "set_folder_color", "set_sidebar_shown", "set_space_home", "set_space_style": name = text("a sidebar change")
        case "read_clipboard": name = text("the clipboard contents")
        case "read_history": name = text("the browsing history")
        case "read_keychain_item": name = text("a Keychain item")
        case "read_network_log": name = text("the network log")
        case "read_site_storage": name = text("the site storage")
        case "remove_ai_provider", "remove_site_permission", "remove_site_rule", "remove_site_search", "reset_shortcut", "run_settings_action", "save_ai_provider", "save_site_rule", "save_site_search", "set_remote_tabs_shown", "set_setting", "set_shortcut", "set_site_permission": name = text("a settings change")
        case "revoke_grant", "set_grant_access", "set_grant_scope": name = text("a grant change")
        case "run_plugin_command": name = text("a plugin command")
        case "saved_page": name = text("the saved page")
        case "write_clipboard": name = text("a clipboard change")
        // The steps of these tools have sentences of their own (`sentence(for:result:hostStep:localizes:)`), so only a list of actions names them.
        case "open_tab": name = text("Open a tab")
        case "navigate": name = text("Open a page")
        case "close_tab": name = text("Close a tab")
        case "list_sidebar": name = text("List your sidebar")
        case "move_tab": name = text("Move a tab")
        case "create_folder": name = text("Make a folder")
        case "rename_folder": name = text("Rename a folder")
        case "move_folder": name = text("Move a folder")
        case "delete_folder": name = text("Delete a folder")
        case "close_sidebar_tab": name = text("Close your tab")
        case "create_space": name = text("Make a space")
        case "rename_space": name = text("Rename a space")
        case "delete_space": name = text("Delete a space")
        case "show_space": name = text("Show a space")
        case "add_favorite": name = text("Add a pinned tab")
        case "remove_favorite": name = text("Remove a pinned tab")
        case "move_favorite": name = text("Move a pinned tab")
        case "show_tab": name = text("Show a tab")
        case "reopen_closed_tab": name = text("Reopen a closed tab")
        case "split_view": name = text("Show tabs side by side")
        case "end_split_view": name = text("End a split view")
        case "set_tab_engine": name = text("Switch a tab\u{2019}s engine")
        case "control_media": name = text("Control a tab\u{2019}s media")
        case "set_appearance": name = text("Change the appearance")
        case "list_tabs": name = text("the list of tabs")
        case "list_spaces": name = text("the list of spaces")
        case "session_info": name = text("the session\u{2019}s details")
        case "guide": name = text("the guide")
        case "ask_user": name = text("a question for you")
        case "request_tab": name = text("a request for a tab")
        case "begin_stage": name = text("a stage name")
        // A tool this list does not name yet reads as its words.
        default: name = tool.replacingOccurrences(of: "_", with: " ")
        }
        return name
    }

    /// Names the tool step and translates known result states into a short panel sentence, in the language Arch runs in, or in English with `localizes` false for the task events that outside clients read.
    static func sentence(for call: AgentToolCall, result: AgentToolResult, hostStep: String? = nil, localizes: Bool = true, tellsOutcome: Bool = true) -> String {
        func text(_ key: String.LocalizationValue) -> String { localizes ? localized(key) : sourceText(key) }
        let done: String
        switch call.name {
        // A stage's step reads as its name, which the panel shows as the heading of the steps under it.
        case AgentStage.tool: done = call.arguments["title"]?.stringValue.map(AgentStage.title(from:)) ?? text("Began a stage")
        case "ask_user": done = text("Asked you a question")
        case "request_tab": done = text("Asked you to share a tab")
        // A read that brought nothing back reads as what the agent asked for too, such as "Requested the page text: timed out".
        case "read_text" where result.status != .ok, "snapshot" where result.status != .ok, "session_info" where result.status != .ok,
             "list_spaces" where result.status != .ok, "list_tabs" where result.status != .ok, "guide" where result.status != .ok:
            done = requested(call.name, text)
        case "read_text": done = text("Read the page text")
        case "snapshot": done = text("Read the page outline")
        case "session_info": done = text("Read the session\u{2019}s details")
        case "list_spaces": done = text("Listed the spaces")
        case "list_tabs":
            switch call.arguments["scope"]?.stringValue {
            case "shared": done = text("Listed the tabs you shared")
            case "all": done = text("Listed the tabs in reach")
            default: done = text("Listed the agent tabs")
            }
        case "guide":
            // The model wrote the topic, so only a topic the guide has appears in the sentence.
            done = call.arguments["topic"]?.stringValue.flatMap(AgentGuideTopic.init(rawValue:)).map { text("Read the guide\u{2019}s \($0.rawValue) topic") } ?? text("Read the guide")
        // A step that did not happen reads as what the agent asked for, such as "Open a page: you said no".
        case "open_tab" where call.arguments["hidden"] == .bool(true): done = result.status == .ok ? text("Opened an internal tab") : text("Open an internal tab")
        case "open_tab": done = result.status == .ok ? text("Opened a tab") : text("Open a tab")
        case "navigate": done = result.status == .ok ? text("Opened a page") : text("Open a page")
        case "close_tab": done = result.status == .ok ? text("Closed a tab") : text("Close a tab")
        case "list_sidebar": done = result.status == .ok ? text("Listed your sidebar") : text("List your sidebar")
        case "move_tab": done = result.status == .ok ? text("Moved a tab") : text("Move a tab")
        case "create_folder": done = result.status == .ok ? text("Made a folder") : text("Make a folder")
        case "rename_folder": done = result.status == .ok ? text("Renamed a folder") : text("Rename a folder")
        case "move_folder": done = result.status == .ok ? text("Moved a folder") : text("Move a folder")
        case "delete_folder": done = result.status == .ok ? text("Deleted a folder") : text("Delete a folder")
        case "close_sidebar_tab": done = result.status == .ok ? text("Closed your tab") : text("Close your tab")
        case "create_space": done = result.status == .ok ? text("Made a space") : text("Make a space")
        case "rename_space": done = result.status == .ok ? text("Renamed a space") : text("Rename a space")
        case "delete_space": done = result.status == .ok ? text("Deleted a space") : text("Delete a space")
        case "show_space": done = result.status == .ok ? text("Showed a space") : text("Show a space")
        case "add_favorite": done = result.status == .ok ? text("Added a pinned tab") : text("Add a pinned tab")
        case "remove_favorite": done = result.status == .ok ? text("Removed a pinned tab") : text("Remove a pinned tab")
        case "move_favorite": done = result.status == .ok ? text("Moved a pinned tab") : text("Move a pinned tab")
        case "show_tab": done = result.status == .ok ? text("Showed a tab") : text("Show a tab")
        case "reopen_closed_tab": done = result.status == .ok ? text("Reopened a closed tab") : text("Reopen a closed tab")
        case "split_view": done = result.status == .ok ? text("Showed tabs side by side") : text("Show tabs side by side")
        case "end_split_view": done = result.status == .ok ? text("Ended a split view") : text("End a split view")
        case "set_tab_engine": done = result.status == .ok ? text("Switched a tab\u{2019}s engine") : text("Switch a tab\u{2019}s engine")
        case "control_media": done = result.status == .ok ? text("Controlled a tab\u{2019}s media") : text("Control a tab\u{2019}s media")
        case "set_appearance": done = result.status == .ok ? text("Changed the appearance") : text("Change the appearance")
        default:
            guard let tool = AgentToolCatalog.tool(named: call.name) else { return text("Unrecognized tool") }
            done = hostStep ?? requested(tool.name, text)
        }
        guard tellsOutcome else { return done }
        // A step that the user's Take Over cut off says so rather than naming the turn or a rule.
        let tookOver = result.code == "takenOver" || result.text.hasPrefix("The user took over")
        // The sentence names a known code in words and never quotes the result's text; the activity log keeps the code.
        let coded: String? = switch result.code {
        case "stopped", "ended": text("stopped with the turn")
        case "limitReached": text("the result was too long")
        // Arch tried and could not, which neither the user nor a rule refused.
        case "notChanged", "settingRefused": text("failed")
        case "tabNotFound": text("the tab is gone")
        case "pageChanged": text("the page changed")
        case "invalidArguments", "unknownTool", "notAvailable": text("not available in this session")
        case let code? where code.first == "P" && Int(code.dropFirst()) != nil: text("refused by an Arch rule")
        default: nil
        }
        let reason = tookOver ? text("you took over") : coded
        switch result.status {
        case .ok, .approvalPending: return done
        case .denied where result.code == nil && !tookOver: return text("\(done): you said no")
        case .refused, .denied: return text("\(done): \(reason ?? text("refused"))")
        case .timeout: return text("\(done): timed out")
        case .stale: return text("\(done): the page changed")
        case .error: return text("\(done): \(reason ?? text("failed"))")
        }
    }
}

/// A stage of a turn: the agent's `begin_stage` names it, and the panel lists the steps that follow under it (docs/agent-panel-design.md, As built).
enum AgentStage {
    static let tool = "begin_stage"

    /// The title as the panel shows it: one line, at most 60 characters, without a final period.
    static func title(from text: String) -> String {
        var line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        line = line.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: ".\u{3002}"))
        return line.count > 60 ? String(line.prefix(59)) + "\u{2026}" : line
    }
}

extension AgentStep {
    /// Whether the step only names a stage, which the panel shows as a heading and counts with no other step.
    var isStage: Bool { tool == AgentStage.tool }
}
