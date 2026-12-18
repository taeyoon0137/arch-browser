// One catalog serves `tools/list`, `arch-mcp`, `arch-cli`, and the API-key loop (docs/agents.md, Tools).
// It names each tool, describes its access class and parameters with limits, and gives its MCP annotations.
// The catalog describes tools; the tool host decides each call. Nothing here grants access.
import Foundation

/// A tool's access class, which the modes and rules gate (docs/agents.md, Permissions, approvals, and injection defenses ▸ Modes).
public enum AgentToolClass: String, Sendable, CaseIterable {
    /// R: reads.
    case reads = "R"
    /// N: navigates in agent tabs.
    case navigates = "N"
    /// I: interacts with a page.
    case interacts = "I"
    /// S: sensitive; always asks.
    case sensitive = "S"

    public var title: String {
        switch self {
        case .reads: return "reads"
        case .navigates: return "navigates"
        case .interacts: return "interacts"
        case .sensitive: return "sensitive"
        }
    }
}

/// One named tool parameter and the constraints exposed in its JSON Schema.
public struct AgentToolParameter: Sendable {
    /// The JSON value shape a tool parameter accepts.
    public enum Kind: Sendable, Equatable {
        case string
        case integer
        case boolean
        /// A string from a fixed set.
        case choice([String])
        /// A list of at least one string, from a fixed set when one is given.
        case list([String]?)
    }

    public var name: String
    public var kind: Kind
    public var isRequired: Bool
    public var description: String
    public var minimum: Int?
    public var maximum: Int?
    public var pattern: String?

    public init(_ name: String, _ kind: Kind, required: Bool = false, _ description: String, minimum: Int? = nil, maximum: Int? = nil, pattern: String? = nil) {
        self.name = name
        self.kind = kind
        self.isRequired = required
        self.description = description
        self.minimum = minimum
        self.maximum = maximum
        self.pattern = pattern
    }

    /// The parameter's JSON Schema.
    public var schema: AgentJSON {
        var schema: [String: AgentJSON] = ["description": .string(description)]
        switch kind {
        case .string: schema["type"] = "string"
        case .integer: schema["type"] = "integer"
        case .boolean: schema["type"] = "boolean"
        case .choice(let choices):
            schema["type"] = "string"
            schema["enum"] = .array(choices.map(AgentJSON.string))
        case .list(let choices):
            schema["type"] = "array"
            var items: [String: AgentJSON] = ["type": "string"]
            if let choices { items["enum"] = .array(choices.map(AgentJSON.string)) }
            schema["items"] = .object(items)
            schema["minItems"] = 1
        }
        if let minimum { schema["minimum"] = .number(Double(minimum)) }
        if let maximum { schema["maximum"] = .number(Double(maximum)) }
        if let pattern { schema["pattern"] = .string(pattern) }
        return .object(schema)
    }

    /// The type as `arch-cli tools` names it.
    public var typeName: String {
        switch kind {
        case .string: return "string"
        case .integer: return "integer"
        case .boolean: return "boolean"
        case .choice(let choices): return choices.joined(separator: "|")
        case .list(let choices): return "list of " + (choices?.joined(separator: "|") ?? "string")
        }
    }
}

/// A tool's catalog description, access class, parameters, and MCP annotations.
public struct AgentTool: Sendable {
    /// Notes the catalog's class column adds to a tool's class.
    public struct Traits: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        /// Always waits for the user, so the 30-second tool limit does not apply and the call answers `approvalPending` after 45 seconds.
        public static let waitsForUser = Traits(rawValue: 1 << 0)
        /// An interaction that changes no data and so runs in Read Only (`scroll`, `hover`).
        public static let allowedInReadOnly = Traits(rawValue: 1 << 1)
        /// Needs the history scope of a grant or the in-app setting (`search_history`).
        public static let needsHistoryScope = Traits(rawValue: 1 << 2)
        /// Removes something the agent had (`close_tab`), which the MCP annotations mark as destructive.
        public static let destructive = Traits(rawValue: 1 << 3)
    }

    /// 1 to 64 characters from `a-z`, `0-9`, and `_`, valid for MCP, `AITool`, and both CLIs.
    public var name: String
    public var description: String
    public var toolClass: AgentToolClass
    public var parameters: [AgentToolParameter]
    public var traits: Traits

    public init(_ name: String, _ toolClass: AgentToolClass, _ traits: Traits = [], _ description: String, _ parameters: [AgentToolParameter] = []) {
        self.name = name
        self.toolClass = toolClass
        self.traits = traits
        self.description = description
        self.parameters = parameters
    }

    /// The input's JSON Schema: an object of the parameters and no others. A choice between parameters, such as `url` or `ref`, is in their descriptions, since some providers refuse `oneOf` and `anyOf` at a schema's top level; the tool host checks it.
    public var inputSchema: AgentJSON {
        var schema: [String: AgentJSON] = [
            "type": "object",
            // A parameter listed twice is a mistake in the definition: debug builds stop on it, and a release build keeps the first.
            "properties": .object(Dictionary(parameters.map { ($0.name, $0.schema) }, uniquingKeysWith: { first, _ in
                assertionFailure("\(name) lists a parameter twice.")
                return first
            })),
            "additionalProperties": false,
        ]
        let required = parameters.filter(\.isRequired).map { AgentJSON.string($0.name) }
        if !required.isEmpty { schema["required"] = .array(required) }
        return .object(schema)
    }

    /// MCP's tool annotations: `readOnlyHint` for class R, `openWorldHint` for N and I, and `destructiveHint` for `close_tab`, each written out, since MCP's defaults for a missing hint are the opposite for the last two. Arch does not rely on a client honoring them.
    public var annotations: AgentJSON {
        [
            "readOnlyHint": .bool(toolClass == .reads),
            "destructiveHint": .bool(traits.contains(.destructive)),
            "openWorldHint": .bool(toolClass == .navigates || toolClass == .interacts),
        ]
    }

    /// The tool as an entry of MCP's `tools/list` result.
    public var mcpDefinition: AgentJSON {
        ["name": .string(name), "description": .string(description), "inputSchema": inputSchema, "annotations": annotations]
    }
}

/// The shared tool definitions used by agent sessions and local control clients.
public enum AgentToolCatalog {
    /// Tab handles: `t1`, `t2`, and so on, per session or per grant.
    static let tabPattern = "^t[1-9][0-9]*$"

    /// Defines a tab handle parameter with the catalog's handle pattern.
    static func tab(required: Bool = true, _ description: String = "The agent tab's handle, such as t1.") -> AgentToolParameter {
        AgentToolParameter("tab", .string, required: required, description, pattern: tabPattern)
    }

    /// A number formatted for descriptions and the harness, such as 16,000, regardless of the Mac's region.
    static func number(_ value: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")))
    }

    /// Defines a snapshot element reference parameter.
    private static func ref(required: Bool = true, _ description: String = "An element's ref from the tab's latest snapshot, such as e5.") -> AgentToolParameter {
        AgentToolParameter("ref", .string, required: required, description)
    }

    /// Every tool, in the catalog's order.
    /// Every tool of the catalog: the browser's own, then each area's in its own file (plugins, storage and cookies, Arch's state, history and downloads and agent sessions, settings, grants, hooks, network), so that each area's tools stay together.
    public static let tools: [AgentTool] = coreTools + pluginTools + storageTools + appTools + historyTools + settingsTools + grantTools + hookTools + networkTools

    /// The areas' paragraphs for the session's instructions, one per line.
    static var areaGuide: String {
        [pluginGuide, storageGuide, appGuide, historyGuide, settingsGuide, grantGuide, hookGuide, networkGuide].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The browser, page, file, command, watch, and sidebar tools.
    static let coreTools: [AgentTool] = [
        AgentTool("session_info", .reads, [], "Describes this session: its mode, Persona, space, and site scope, its agent tabs, the limits left, and which steps ask the user. Call it first."),
        AgentTool("begin_stage", .reads, [], "Names the stage of the task that your next calls serve, in a few words in the user's language, such as \u{201C}Check which tabs can close\u{201D}. Arch's panel lists the steps that follow under it and folds it when the next stage begins or your turn ends. Call it again whenever the purpose or what you check changes, such as moving from one site or repository to another. It changes nothing in the browser.", [
            AgentToolParameter("title", .string, required: true, "The stage's name in the user's language, at most 60 characters, without a period."),
        ]),
        AgentTool("list_spaces", .reads, [], "Lists the spaces of the session's Persona: handle, name, and number of agent tabs."),
        AgentTool("list_tabs", .reads, [], "Lists the session's agent tabs (handle, title, address, whether it is loading, and engine); with scope shared, the tabs the user shared with the session (handle, title, and host); or, with scope all, every tab the session reaches: a session started in Arch, its tab range; an outside client, the Personas and spaces of its grant. In a session started in Arch, the tab selected in the window the user last sent from is marked viewed.", [
            AgentToolParameter("scope", .choice(["agent", "shared", "all"]), "Which tabs to list: agent, the default; shared; or all, every tab the session reaches (its tab range, or an outside client's granted Personas and spaces), which the session may then read without the user sharing it, and in Always Allow act in."),
        ]),
        AgentTool("request_tab", .reads, [.waitsForUser], "Asks the user to pick one of their own tabs to share with the session, for reading or for acting, and returns that tab, or denied.", [
            AgentToolParameter("reason", .string, required: true, "Why the session needs the tab, in the user's language, shown to the user."),
            AgentToolParameter("access", .choice(["read", "act"]), required: true, "Whether the session only reads the tab or also acts in it. Ask for act only when you must act in it; in Always Allow the session acts in the tabs list_tabs with scope all lists without asking, and request_tab asks nothing."),
        ]),
        AgentTool("open_tab", .navigates, [], "Opens an agent tab in the background at a full address with a scheme, on any site, a local file, or an engine's internal page, or at the link a ref names in a snapshot, and returns the new tab.", [
            AgentToolParameter("url", .string, "A full address with a scheme, such as https:, file:, or an engine's internal page; http and https need a host. An Arch page, such as flags://, shows in the front window, not in a tab. Give url or ref."),
            ref(required: false, "A link's ref from a snapshot of the tab named by tab."),
            tab(required: false, "The tab whose snapshot holds ref."),
            AgentToolParameter("engine", .choice(["chromium", "webkit"]), "The new tab's engine; the default engine when absent."),
            AgentToolParameter("space", .string, "An allowed space handle from list_spaces; the client's default space when absent."),
            AgentToolParameter("private", .boolean, "Open in a private window with independent in-memory storage. Only this client or session can access this tab; false by default."),
            AgentToolParameter("hidden", .boolean, "Open an internal tab without a row in the user's sidebar, for checking a page while you work, such as whether one of the user's tabs is still needed. It signs in as the user's tabs do, stays your agent tab, and closes with the others; false by default."),
        ]),
        AgentTool("navigate", .navigates, [], "Loads an address or a link from the tab's snapshot in an agent tab, or in one of the user's tabs that an in-app session's tab range or an outside client's grant reaches or that the user shared with it, as the mode or the grant's level allows, or goes back, forward, or reloads, and returns the address and title once the document loads, or after 30 seconds.", [
            tab(),
            AgentToolParameter("url", .string, "A full address with a scheme, such as https:, file:, or an engine's internal page; http and https need a host. An Arch page, such as flags://, shows in the front window, not in the tab. Give one of url, ref, or action."),
            ref(required: false, "A link's ref from the tab's latest snapshot, whose address Arch keeps."),
            AgentToolParameter("action", .choice(["back", "forward", "reload"]), "Go back, go forward, or reload instead of loading an address."),
        ]),
        AgentTool("close_tab", .navigates, [.destructive], "Closes a tab: an agent tab this session or client opened, or one of the user's tabs that an in-app session's tab range or an outside client's grant reaches or that the user shared with it, which closes as the user closes it and can be reopened; the mode or the grant's level decides whether that asks.", [
            tab(),
        ]),
        AgentTool("snapshot", .reads, [], "Returns the page as an outline of roles and names, with a ref for each element an action can target, frames of other sites included, whose refs act on those frames as on the page. Interactive mode keeps those elements and the landmarks and headings around them; full mode adds the visible text.", [
            tab(),
            AgentToolParameter("mode", .choice(["interactive", "full"]), "What to outline: interactive, the default, or full."),
            ref(required: false, "Outline only this element and what it contains."),
            AgentToolParameter("max_chars", .integer, "The outline's length in characters, \(number(AgentLimits.snapshotDefaultCharacters)) by default and at most \(number(AgentLimits.snapshotMaximumCharacters)).", minimum: 1, maximum: AgentLimits.snapshotMaximumCharacters),
            AgentToolParameter("diff", .boolean, "Return only the lines added, removed, or changed since your last snapshot of the same document in the tab; a new document returns the whole outline."),
            AgentToolParameter("reveal", .boolean, "Include field values: Read Only refuses true; Ask Before Acting asks once for this call. Act in Agent Tabs and Always Allow reveal by default. False keeps values masked."),
        ]),
        AgentTool("read_text", .reads, [], "Returns the page's readable text from offset, at most max_chars characters per call, with the text's length so that further calls can read the rest.", [
            tab(),
            AgentToolParameter("offset", .integer, "The character to start from; 0 by default.", minimum: 0, maximum: AgentLimits.readTextMaximumCharacters),
            AgentToolParameter("max_chars", .integer, "At most \(number(AgentLimits.readTextCharactersPerCall)), the default.", minimum: 1, maximum: AgentLimits.readTextCharactersPerCall),
        ]),
        AgentTool("screenshot", .reads, [], "Captures the tab's viewport, its full page, or one element as an image. Fields whose values snapshots hide, and frames of other sites, are painted over.", [
            tab(),
            AgentToolParameter("area", .string, required: true, "viewport, full, or an element's ref."),
            AgentToolParameter("reveal", .boolean, "Show field values: Read Only refuses true; Ask Before Acting asks once for this call. Act in Agent Tabs and Always Allow reveal by default. False keeps values masked."),
        ]),
        AgentTool("click", .interacts, [], "Clicks an element by its ref, or the point x, y of the viewport, as the user's mouse does, for what a snapshot gives no ref, such as a canvas or a map; returns what it hit and the events that followed.", [
            tab(),
            ref(required: false, "An element's ref from the tab's latest snapshot, such as e5. Give ref, or x and y."),
            AgentToolParameter("x", .integer, "A point's distance from the viewport's left edge, in CSS pixels, as a viewport screenshot's text gives the viewport's size.", minimum: 0),
            AgentToolParameter("y", .integer, "A point's distance from the viewport's top edge, in CSS pixels.", minimum: 0),
            AgentToolParameter("count", .integer, "1, the default, or 2 for a double click.", minimum: 1, maximum: 2),
            AgentToolParameter("modifiers", .list(["Shift", "Control", "Alt", "Meta"]), "Keys held during the click."),
            AgentToolParameter("button", .choice(["left", "right", "middle"]), "The mouse button: left, the default; right fires the page's contextmenu event, for its own menu, and opens no menu of Arch's; middle fires auxclick."),
        ]),
        AgentTool("type", .interacts, [], "Types text into a field, after the text already there unless replace is true, and returns the field and the events that followed. Line breaks in a text area or an editable area go as Shift+Enter, a new line that does not send; emoji and any other characters go as typed.", [
            tab(),
            ref(),
            AgentToolParameter("text", .string, required: true, "The text to type."),
            AgentToolParameter("replace", .boolean, "Replace the field's text instead of adding to it."),
            AgentToolParameter("submit", .boolean, "Press Enter after typing, which submits the field's form."),
        ]),
        AgentTool("press", .interacts, [], "Presses keys in the focused element, or in the element a ref names, and returns the events that followed.", [
            tab(),
            AgentToolParameter("keys", .string, required: true, "A key or a combination, such as Enter, Escape, Meta+A, Meta+C, Meta+V, Meta+Z, or Meta+B, whose editing command runs as the Edit menu's does when the page leaves the key to it."),
            ref(required: false),
        ]),
        AgentTool("select_option", .interacts, [], "Selects options of a select element and returns the selected values.", [
            tab(),
            ref(),
            AgentToolParameter("values", .list(nil), required: true, "The options to select, by value or label."),
        ]),
        AgentTool("scroll", .interacts, [.allowedInReadOnly], "Scrolls an element into view, or scrolls the page in a direction, and returns the new position.", [
            tab(),
            ref(required: false, "An element to scroll into view. Give ref or direction."),
            AgentToolParameter("direction", .choice(["up", "down", "left", "right"]), "The direction to scroll the page."),
            AgentToolParameter("amount", .integer, "How far to scroll, in CSS pixels.", minimum: 1),
        ]),
        AgentTool("hover", .interacts, [.allowedInReadOnly], "Moves the pointer over an element by its ref, or to the point x, y of the viewport, and returns the events that followed.", [
            tab(),
            ref(required: false, "An element's ref from the tab's latest snapshot, such as e5. Give ref, or x and y."),
            AgentToolParameter("x", .integer, "A point's distance from the viewport's left edge, in CSS pixels.", minimum: 0),
            AgentToolParameter("y", .integer, "A point's distance from the viewport's top edge, in CSS pixels.", minimum: 0),
        ]),
        AgentTool("drag", .interacts, [], "Drags an element by its ref, or from the point x, y of the viewport, to the element to_ref or the point to_x, to_y, as the user's mouse does: a press, moves with the button held, and a release, or for the page's own drag and drop, its drag events with the data it sets; returns what lay at the end and, for drag and drop, whether the page took the drop.", [
            tab(),
            ref(required: false, "The element to drag, from the tab's latest snapshot. Give ref, or x and y."),
            AgentToolParameter("x", .integer, "Where the drag starts: the distance from the viewport's left edge, in CSS pixels.", minimum: 0),
            AgentToolParameter("y", .integer, "Where the drag starts: the distance from the viewport's top edge, in CSS pixels.", minimum: 0),
            AgentToolParameter("to_ref", .string, "The element to drop on. Give to_ref, or to_x and to_y."),
            AgentToolParameter("to_x", .integer, "Where the drag ends: the distance from the viewport's left edge, in CSS pixels.", minimum: 0),
            AgentToolParameter("to_y", .integer, "Where the drag ends: the distance from the viewport's top edge, in CSS pixels.", minimum: 0),
            AgentToolParameter("steps", .integer, "How many moves go on the way; 12 by default.", minimum: 1, maximum: 60),
            AgentToolParameter("hold_ms", .integer, "How long to hold the button before moving, in milliseconds, for pages that start a drag only after a press is held.", minimum: 0, maximum: 5000),
        ]),
        AgentTool("run_script", .interacts, [], "Runs JavaScript in the tab's page, in a world of its own that shares the page's document, cookies, storage, and origin, and returns what the script returns as JSON. The script is the body of an async function: use await, read document.cookie, localStorage, or sessionStorage, change the page, or send a request with fetch, which carries the page's cookies, with any method, headers, and body.", [
            tab(),
            AgentToolParameter("script", .string, required: true, "The body of an async function, such as: const r = await fetch('/api/me', {credentials: 'include'}); return {status: r.status, body: await r.text()};"),
            AgentToolParameter("timeout_ms", .integer, "How long to wait, in milliseconds; \(number(AgentLimits.toolWaitSeconds * 1000)) by default.", minimum: 1),
            AgentToolParameter("user_gesture", .boolean, "Start the script with the user's gesture, so that its click() on an upload button or a file input opens the page's file chooser, which choose_files then answers. Call click() before the script's first await."),
        ]),
        AgentTool("read_cookies", .reads, [], "Returns the cookies the tab's Persona keeps for the page's site and its parent domains, HttpOnly ones included, with their flags and expiry.", [
            tab(),
        ]),
        AgentTool("choose_files", .interacts, [], "Answers the file chooser a page in the tab opened, after a click on its upload button or its file input, hidden or not, with files on this Mac, in every mode but Read Only. In Ask Before Acting it asks the user once on a card that names the files and the site, and the page gets them on Allow Once and none on Deny; Act in Agent Tabs and Always Allow give them at once. When no chooser waits, click the upload button again or the file input itself. Returns how many items the page received.", [
            tab(),
            AgentToolParameter("paths", .list(nil), required: true, "Absolute paths of files on this Mac, or of a folder where the page asks for one, or where the page saves a file, a new file in a folder that exists; ~ stands for the home folder."),
        ]),
        AgentTool("answer_sign_in", .interacts, [], "Answers the HTTP sign-in (a site's or proxy's user name and password request) that waits in an agent tab, or in a user's tab a session started in Arch may act in: without asking in Act in Agent Tabs and Always Allow, and in Ask Before Acting once the user allows it on a card that names the user name. The credential lasts for this session only. answer_dialog with accept false cancels the sign-in.", [
            tab(),
            AgentToolParameter("user", .string, required: true, "The user name."),
            AgentToolParameter("password", .string, required: true, "The password."),
        ]),
        AgentTool("answer_dialog", .interacts, [], "Answers the page question that waits in an agent tab, or in a user's tab a session started in Arch may act in, as the events report it: a confirm, prompt, or leave-page dialog, a passkey request, or a sign-in with an account (an account chooser). It runs without asking in Act in Agent Tabs and Always Allow, and in Ask Before Acting once the user allows it on a card; Deny there answers Cancel. A dialog you do not answer in Act in Agent Tabs and Always Allow gets Arch's default answer after the time the event names. You choose the account or passkey yourself; user verification that a passkey's authenticator asks for, such as Touch ID or a security key's touch, is the authenticator's own.", [
            tab(),
            AgentToolParameter("accept", .boolean, required: true, "true for OK, leaving the page, a prompt's text, or signing in with the chosen account or passkey choice; false for Cancel, staying on the page, or cancelling the passkey or sign-in request, after which the site can offer its other ways to sign in."),
            AgentToolParameter("text", .string, "For a prompt, the text to answer with; its default text when you give none."),
            AgentToolParameter("choice", .integer, "For an account chooser or a passkey step with choices, the number of the account or choice to use, as the event lists them, from 1; needed when there is more than one.", minimum: 1),
        ]),
        AgentTool("set_cookie", .interacts, [], "Stores a cookie for the tab's site, or a parent domain of it, in the tab's Persona.", [
            tab(),
            AgentToolParameter("name", .string, required: true, "The cookie's name."),
            AgentToolParameter("value", .string, required: true, "The cookie's value."),
            AgentToolParameter("domain", .string, "The page's host, the default, or a parent domain of it."),
            AgentToolParameter("path", .string, "/ by default."),
            AgentToolParameter("expires_in_seconds", .integer, "Seconds until it expires; a session cookie when absent.", minimum: 1),
            AgentToolParameter("secure", .boolean, "Send it only over https; true on an https page."),
            AgentToolParameter("http_only", .boolean, "Hide it from page scripts."),
        ]),
        AgentTool("delete_cookies", .interacts, [.destructive], "Deletes the cookies of the tab's site and its parent domains from the tab's Persona: those with a name, or all of them.", [
            tab(),
            AgentToolParameter("name", .string, "Delete only cookies with this name."),
        ]),
        AgentTool("list_files", .reads, [], "Lists a folder on this Mac: each item's name, whether it is a folder, its size, and when it changed. A relative path starts at the home folder.", [
            AgentToolParameter("path", .string, required: true, "A folder's path; ~ stands for the home folder."),
        ]),
        AgentTool("read_file", .reads, [], "Returns a text file's contents from offset, \(number(AgentLimits.readTextCharactersPerCall)) characters at a time, as UTF-8. A file that is not text returns its size only.", [
            AgentToolParameter("path", .string, required: true, "A file's path; ~ stands for the home folder."),
            AgentToolParameter("offset", .integer, "The character to start from; 0 by default.", minimum: 0),
        ]),
        AgentTool("write_file", .interacts, [], "Writes text to a file on this Mac, replacing it or, with append, adding to its end, and creates the folders on its path. Act in Agent Tabs and Always Allow write without asking, Ask Before Acting asks the user, and Read Only does not offer it.", [
            AgentToolParameter("path", .string, required: true, "A file's path; ~ stands for the home folder. A file for the user goes in ~/Downloads unless the user names another folder."),
            AgentToolParameter("text", .string, required: true, "The text to write, as UTF-8."),
            AgentToolParameter("append", .boolean, "Add the text to the end of the file instead of replacing it."),
        ]),
        AgentTool("run_command", .interacts, [], "Runs a shell command on this Mac with zsh, in folder or the home folder, and returns its exit status and its output, standard output and errors together. Act in Agent Tabs and Always Allow run it without asking, Ask Before Acting asks the user with the command shown, and Read Only does not offer it. Standard input is empty; a command that waits for input or runs past timeout_seconds is stopped.", [
            AgentToolParameter("command", .string, required: true, "The command line, as zsh reads it, such as: ls -la ~/Downloads | head"),
            AgentToolParameter("folder", .string, "The folder the command starts in; ~ stands for the home folder, the default."),
            AgentToolParameter("timeout_seconds", .integer, "Positive seconds chosen for this command; \(AgentLimits.commandDefaultSeconds) by default.", minimum: 1),
        ]),
        AgentTool("install_plugin", .interacts, [], "Installs and enables a plugin you wrote with write_file in this session's Persona: a folder with manifest.json for a web extension (manifest_version 3), or with plugin.json for an Arch script plugin, whose keys are id (reverse DNS, such as org.example.reading-time), name, version, apiVersion 1, summary, background (a JavaScript file in the folder), and optionally permissions, sites, events, and contributes with commands, menus, sidebarItems, settings, and pageScripts. Arch checks the package as it checks one the user installs and grants what the package asks for; installing the same id again updates it. Act in Agent Tabs and Always Allow install without asking, Ask Before Acting asks the user, and Read Only does not offer it. A refusal names the field Arch does not accept.", [
            AgentToolParameter("path", .string, required: true, "The plugin's folder; ~ stands for the home folder."),
            AgentToolParameter("persona", .string, "The Persona to install it in, by name, among those the session's tab range reaches; the session's own when left out."),
        ]),
        AgentTool("watch_tab", .reads, [], "Watches a tab you may read and wakes you when its page changes as you name: a text appears or disappears, its address comes to contain a text, or its text changes at all. Arch checks the page each time it changes, as the page and the browser report it, not at intervals. While you work, the result of your next call carries the event; once your turn has ended, Arch starts a new turn that says which watch fired. A watch ends when it fires, unless repeat is true, and when its tab closes or the session ends.", [
            tab(),
            AgentToolParameter("text", .string, "Fire when this text appears in the page. Give one of text, text_gone, url, or changes."),
            AgentToolParameter("text_gone", .string, "Fire when this text is no longer in the page."),
            AgentToolParameter("url", .string, "Fire when the tab's address contains this text."),
            AgentToolParameter("changes", .boolean, "Fire when the page's text changes in any way."),
            AgentToolParameter("interval_seconds", .integer, "With repeat, the fewest seconds between two firings; also how long Arch waits before it tries a failed check again. Positive; \(AgentLimits.watchDefaultIntervalSeconds) by default.", minimum: 1),
            AgentToolParameter("repeat", .boolean, "Keep watching after it fires; with changes, each change fires."),
            AgentToolParameter("note", .string, "What to do when it fires; Arch repeats it to you then."),
        ]),
        AgentTool("list_watches", .reads, [], "Lists this session's watches: id, tab, condition, interval, and whether it repeats.", []),
        AgentTool("unwatch", .reads, [], "Ends one of this session's watches.", [
            AgentToolParameter("watch", .string, required: true, "A watch id from watch_tab or list_watches, such as w1."),
        ]),
        AgentTool("list_sessions", .reads, [], "Lists Arch's other agent sessions: id, title, state, mode, and Persona, newest first.", []),
        AgentTool("read_session", .reads, [], "Returns another agent session's transcript as text: the user's messages, the replies, and the steps, from offset.", [
            AgentToolParameter("session", .string, required: true, "A session id from list_sessions."),
            AgentToolParameter("offset", .integer, "The transcript item to start from; 0 by default.", minimum: 0),
        ]),
        AgentTool("schedule_ping", .reads, [], "Schedules a ping: at the time you name, Arch starts a turn in this session that carries your message, so that you can do a planned task then, such as checking the user's calendar every morning. Give one of at (once), every with unit (an interval of at least \(AgentLimits.pingMinimumIntervalMinutes) minutes), or time (every day, or with weekdays every week on those days). Arch reopens this conversation first when it is not open. Nothing runs while Arch is not running; a run missed then, or while the Mac slept, runs once at the next chance, and a repeating ping then keeps its schedule. The turn's steps follow the session's mode as any turn's do.", [
            AgentToolParameter("message", .string, required: true, "What you receive when the ping runs: the task to do then, in your own words."),
            AgentToolParameter("at", .string, "Run once at this ISO 8601 date and time, such as 2026-12-20T14:00 in the Mac's time zone, or with an offset, such as 2026-12-20T14:00:00+09:00. It must be after now."),
            AgentToolParameter("every", .integer, "Run every this many units, counted from now; give unit too.", minimum: 1),
            AgentToolParameter("unit", .choice(["minutes", "hours", "days"]), "The unit of every."),
            AgentToolParameter("time", .string, "Run every day at this local time, HH:MM in 24-hour time, such as 09:00; with weekdays, only on those days."),
            AgentToolParameter("weekdays", .list(["monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"]), "With time, the days of the week to run on."),
            AgentToolParameter("until", .string, "For a repeating ping, no run after this ISO 8601 date and time."),
            AgentToolParameter("count", .integer, "For a repeating ping, how many times it runs in all.", minimum: 1),
        ]),
        AgentTool("list_pings", .reads, [], "Lists this session's scheduled pings: id, schedule, next run, limits, whether the user paused it, and its message.", []),
        AgentTool("cancel_ping", .reads, [], "Cancels one of this session's scheduled pings.", [
            AgentToolParameter("ping", .string, required: true, "A ping id from schedule_ping or list_pings, such as p1."),
        ]),
        AgentTool("wait_for", .reads, [], "Waits until the tab's document loads, a text appears in the page, its address contains a text, an element appears, or the tab's file chooser ends because files were chosen or the chooser was cancelled, and says whether that happened before timeout_ms.", [
            tab(),
            AgentToolParameter("load", .boolean, "Wait for the document to load. Give one of load, text, url, ref, or file_chooser."),
            AgentToolParameter("file_chooser", .boolean, "Wait for the tab's file chooser to end: choose_files answers it, or the chooser closes. The result's events say how many items the page received."),
            AgentToolParameter("text", .string, "Wait for this text to appear in the page."),
            AgentToolParameter("url", .string, "Wait for the tab's address to contain this text."),
            ref(required: false, "Wait for this element to appear."),
            AgentToolParameter("timeout_ms", .integer, "How long to wait, in milliseconds; \(number(AgentLimits.toolWaitSeconds * 1000)) by default.", minimum: 1),
        ]),
        AgentTool("list_downloads", .reads, [], "Lists the downloads this session's tabs started: name, size, and state."),
        AgentTool("search_history", .reads, [.needsHistoryScope], "Searches the browsing history and returns titles and addresses without their queries and fragments. It needs the history scope.", [
            AgentToolParameter("query", .string, required: true, "Words to look for in titles and addresses."),
            AgentToolParameter("limit", .integer, "At most \(AgentLimits.historyResults), the default.", minimum: 1, maximum: AgentLimits.historyResults),
        ]),
        AgentTool("ask_user", .reads, [.waitsForUser], "Asks the user a question in Arch and returns the answer.", [
            AgentToolParameter("question", .string, required: true, "The question, in the user's language."),
            AgentToolParameter("choices", .list(nil), "Answers to offer as buttons, in the user's language; the user can also write an answer."),
        ]),
        AgentTool("request_approval", .sensitive, [.waitsForUser], "Asks the user to approve a step before it is taken, such as a submission, a purchase, a message, a deletion, or a download, and returns approved, denied, or the user's instruction.", [
            AgentToolParameter("summary", .string, required: true, "The step, in one sentence in the user's language."),
            AgentToolParameter("kind", .choice(["submit", "purchase", "send", "delete", "download", "other"]), required: true, "What kind of step it is."),
            tab(required: false, "The tab the step is in."),
        ]),
        AgentTool("hand_to_user", .reads, [.waitsForUser], "Hands a tab to the user for a step that needs something only the user has, such as a code sent to the user's phone, and returns the user's Done or Cancel with what the user wrote. With done_when_text, done_when_text_gone, or done_when_url, Arch also checks the tab each time its page changes, as watch_tab does, and ends the step as Done once the page meets any of them; the result then says which. A sign-in or verification step that names none of them ends as Done once the user has signed in: after Arch sees the tab on a sign-in screen, the tab settles on another address that is no sign-in screen and shows no password or code field.", [
            tab(),
            AgentToolParameter("reason", .choice(["sign_in", "verification", "payment", "other"]), required: true, "What the user needs to do."),
            AgentToolParameter("message", .string, required: true, "What to tell the user, in the user's language."),
            AgentToolParameter("done_when_text", .string, "The step is done when this text appears in the page."),
            AgentToolParameter("done_when_text_gone", .string, "The step is done when this text is no longer in the page, such as the heading of a prompt the user answers."),
            AgentToolParameter("done_when_url", .string, "The step is done when the tab's address contains this text."),
        ]),
        AgentTool("approval_wait", .reads, [.waitsForUser], "Waits for the result of a call that answered approvalPending.", [
            AgentToolParameter("approval", .string, required: true, "The approval ID that the approvalPending answer named."),
        ]),
        AgentTool("guide", .reads, [], "Returns Arch's guide for agents, or one of its topics.", [
            AgentToolParameter("topic", .choice(AgentGuideTopic.allCases.map(\.rawValue)), "A topic; the guide itself when absent."),
        ]),
        AgentTool("list_sidebar", .reads, [.waitsForUser], "Lists the user's own tabs and folders in the allowed spaces as the sidebar shows them: each space's pinned and open lists, folders with their handles (f1, f2) and nested contents, and tabs with handles, titles, and addresses. The sidebar's names differ from these tools': the user's Pinned Tabs, the grid at the top, are the favorites here, and each space's Favorite Tabs are its pinned list. An outside client's first sidebar call asks the user once. Agent folders and private tabs are left out.", [
            AgentToolParameter("space", .string, "A space handle from list_spaces; every allowed space when absent."),
        ]),
        AgentTool("move_tab", .interacts, [.waitsForUser], "Moves one of the user's tabs from list_sidebar, or one of your own agent tabs, which then becomes the user's tab outside your agent folder: next to another tab (before or after), into a folder, or to the end of a space's pinned or open list; pinned alone pins or unpins it in place.", [
            AgentToolParameter("tab", .string, required: true, "The tab's handle from list_sidebar or list_tabs."),
            AgentToolParameter("before", .string, "A tab handle to put the tab right before, in that tab's list and folder."),
            AgentToolParameter("after", .string, "A tab handle to put the tab right after, in that tab's list and folder."),
            AgentToolParameter("folder", .string, "A folder handle to put the tab last in."),
            AgentToolParameter("space", .string, "A space handle to move the tab to, last outside folders."),
            AgentToolParameter("pinned", .boolean, "Whether the tab goes among the pinned tabs (true) or the open tabs (false)."),
        ]),
        AgentTool("create_folder", .interacts, [.waitsForUser], "Makes a folder in the user's sidebar, last in a space's pinned or open list or inside another folder, and returns its handle. Folders nest at most four levels.", [
            AgentToolParameter("name", .string, required: true, "The folder's name, at most 60 characters."),
            AgentToolParameter("space", .string, "A space handle. Give space or inside."),
            AgentToolParameter("inside", .string, "A folder handle to make the folder in, in that folder's list."),
            AgentToolParameter("pinned", .boolean, "With space: the pinned list (true, the default) or the open list (false)."),
        ]),
        AgentTool("rename_folder", .interacts, [.waitsForUser], "Renames one of the user's folders.", [
            AgentToolParameter("folder", .string, required: true, "The folder's handle from list_sidebar."),
            AgentToolParameter("name", .string, required: true, "The new name, at most 60 characters."),
        ]),
        AgentTool("move_folder", .interacts, [.waitsForUser], "Moves one of the user's folders with everything in it: into another folder of its list, to the top level of its list, or to another space.", [
            AgentToolParameter("folder", .string, required: true, "The folder's handle from list_sidebar."),
            AgentToolParameter("into", .string, "A folder handle to move it into."),
            AgentToolParameter("top", .boolean, "true moves it out of every folder in its list."),
            AgentToolParameter("space", .string, "A space handle to move it to."),
        ]),
        AgentTool("delete_folder", .interacts, [.waitsForUser, .destructive], "Deletes one of the user's folders as Delete Folder does.", [
            AgentToolParameter("folder", .string, required: true, "The folder's handle from list_sidebar."),
        ]),
        AgentTool("close_sidebar_tab", .interacts, [.waitsForUser, .destructive], "Closes a tab from list_sidebar as the user closes it: an open tab joins the closed tabs, from which the user can reopen it, and a pinned tab only unloads its page and keeps its place, so unpin it first to remove it. The session's mode decides whether it asks.", [
            AgentToolParameter("tab", .string, required: true, "The tab's handle from list_sidebar."),
        ]),
        AgentTool("create_space", .interacts, [.waitsForUser], "Makes a space, last in its group, in the session's Persona or another Persona its tab range reaches, and returns its handle.", [
            AgentToolParameter("name", .string, required: true, "The space's name, at most 60 characters."),
            AgentToolParameter("persona", .string, "The Persona's name; the session's own when left out."),
        ]),
        AgentTool("rename_space", .interacts, [.waitsForUser], "Renames one of the user's spaces.", [
            AgentToolParameter("space", .string, required: true, "A space handle from list_spaces."),
            AgentToolParameter("name", .string, required: true, "The new name, at most 60 characters."),
        ]),
        AgentTool("delete_space", .interacts, [.waitsForUser, .destructive], "Deletes one of the user's spaces as Delete Space does: its tabs and folders move to the space next to it, and a Persona's last space stays.", [
            AgentToolParameter("space", .string, required: true, "A space handle from list_spaces."),
        ]),
        AgentTool("show_space", .interacts, [.waitsForUser], "Shows one of the user's spaces in the front window of its Persona.", [
            AgentToolParameter("space", .string, required: true, "A space handle from list_spaces."),
        ]),
        AgentTool("add_favorite", .interacts, [.waitsForUser], "Adds one of the user's tabs to its Persona's favorites as Add to Favorites does, which moves the tab out of its space's list into the favorites, and returns the favorite's handle.", [
            AgentToolParameter("tab", .string, required: true, "The tab's handle from list_sidebar."),
        ]),
        AgentTool("remove_favorite", .interacts, [.waitsForUser, .destructive], "Removes one of the user's favorites as Remove from Favorites does.", [
            AgentToolParameter("favorite", .string, required: true, "A favorite handle from list_sidebar, such as v1."),
        ]),
        AgentTool("move_favorite", .interacts, [.waitsForUser], "Moves one of the user's favorites to the place of another.", [
            AgentToolParameter("favorite", .string, required: true, "The favorite's handle from list_sidebar."),
            AgentToolParameter("to", .string, required: true, "The handle of the favorite whose place it takes."),
        ]),
        AgentTool("show_tab", .interacts, [.waitsForUser], "Selects one of the user's tabs in the front window, so the user sees it.", [
            AgentToolParameter("tab", .string, required: true, "The tab's handle from list_sidebar."),
        ]),
        AgentTool("reopen_closed_tab", .interacts, [.waitsForUser], "Reopens the most recently closed tab as Reopen Closed Tab does, when it belonged to a space the session may use, and returns its handle."),
        AgentTool("split_view", .interacts, [.waitsForUser], "Shows two to four of the user's tabs of one space side by side in a split view, left to right, and selects it in the front window.", [
            AgentToolParameter("tabs", .list(nil), required: true, "Two to four tab handles from list_sidebar, of one space."),
        ]),
        AgentTool("end_split_view", .interacts, [.waitsForUser], "Ends a space's split view.", [
            AgentToolParameter("space", .string, required: true, "A space handle from list_spaces."),
        ]),
        AgentTool("set_tab_engine", .interacts, [.waitsForUser], "Switches one of the user's tabs to the Chromium or WebKit engine, as the site settings' engine switch does.", [
            AgentToolParameter("tab", .string, required: true, "The tab's handle from list_sidebar."),
            AgentToolParameter("engine", .choice(["chromium", "webkit"]), required: true, "The engine to load the tab's page in."),
        ]),
        AgentTool("control_media", .interacts, [.waitsForUser], "Plays, pauses, mutes, or unmutes the media of one of the user's tabs or of one of your agent tabs, or toggles its picture in picture, which selects the tab in its window. play starts media that a page holds until a click, as the media controls do.", [
            AgentToolParameter("tab", .string, required: true, "The tab's handle from list_sidebar, or one of your agent tabs."),
            AgentToolParameter("action", .choice(["play", "pause", "mute", "unmute", "picture_in_picture"]), required: true, "What to do with the tab's media."),
        ]),
        AgentTool("set_appearance", .interacts, [.waitsForUser], "Sets Arch's appearance as View ▸ Appearance does.", [
            AgentToolParameter("appearance", .choice(["system", "light", "dark"]), required: true, "Follow the system, or always light or dark."),
        ]),
    ]

    /// Offered when a hook grants it, to outside clients, and to in-app sessions outside Read Only.
    public static let renameTab = AgentTool("rename_tab", .navigates, [], "Suggest a sidebar name for a run tab, one of your agent tabs, or a tab the user shared; the session's mode decides whether renaming a user's tab asks.", [
        AgentToolParameter("tab", .string, required: true, "The tab handle, such as t1."),
        AgentToolParameter("name", .string, required: true, "The suggested name, or an empty string to clear it.")
    ])

    /// Offered to an outside client whose grant has Watch Browser Events (`docs/hooks.md`, arch-mcp): events come as a tool, since MCP clients do not pass a server's notifications to their model (hook decision 11).
    public static let watchEvents = AgentTool("watch_events", .reads, [], "Returns the browser events of the grant's Persona after a sequence, up to \(AgentLimits.watchEventsPerCall) at a time, or waits up to timeout_ms for the first: tabs that open, load, change address or title, are selected, or close, downloads this client's tabs finished, and space switches. The user's own tabs show a watch ID such as w4 and their site only, never titles or pages; no tool accepts a watch ID.", [
        AgentToolParameter("kinds", .list(AgentEventFilter.kinds), "The event kinds to return; every kind when absent."),
        AgentToolParameter("after", .integer, "The last sequence of the previous result; replays the events Arch keeps after it. Without it, only new events.", minimum: 0),
        AgentToolParameter("timeout_ms", .integer, "How long to wait for a first event, in milliseconds; \(number(AgentLimits.toolWaitSeconds * 1000)) by default, or 0 to poll without waiting.", minimum: 0),
    ])

    /// Proposes a hook as `arch-cli hooks add` does (`docs/hooks.md`, Hooks from outside programs): for an outside program, the hook takes effect at once with Always Allow, and otherwise after the user allows it on the proposal sheet with the script; for a session started in Arch, the session's mode decides. Offered to in-app sessions and to outside clients.
    public static let proposeHook = AgentTool("propose_hook", .reads, [.waitsForUser], """
        Proposes a browser hook that runs a JavaScript script on an event, as the user asked; call it only when the user's own message asks for a hook. In a session started in Arch, the session's mode decides as for other steps: Read Only refuses it, Ask Before Acting asks on a card with the script, and the other modes add it at once. From an outside program, Always Allow adds it at once, and at the other levels Arch shows the proposal with its script to the user, who allows it. The result says whether it was added, declined, or refused.         The script calls arch.events.on(event, async (event) => { … }) once when it loads; the run ends when the listener's promise settles. event.tab is the event's tab ({id, spaceId, kind, engine, isPinned, isSelected}, never its title or address) and event.hook.agent the agent options.         With the permission tabs.rename, await arch.tabs.rename(event.tab.id, name) suggests the tab's name. With the permission agent and agent_options, await arch.agent.run({ ...event.hook.agent, tabs: [event.tab.id] }) runs an agent on the tabs the hook reaches with the tools its options name. A session started in Arch may also ask for tabs, agent tabs, page access, and record none; an outside program's agent runs see titles and addresses only and keep at least their activity.         A hook reaches the tabs its filter covers; its script has no network or storage.
        """, [
        AgentToolParameter("name", .string, required: true, "The hook's name in the user's language."),
        AgentToolParameter("event", .choice(AgentEventFilter.kinds), required: true, "The event that runs the hook."),
        AgentToolParameter("loads", .choice(AgentHookAdd.loads), "For pageLoaded: the first load after the tab opens, a new address (the default), or every load."),
        AgentToolParameter("spaces", .list(nil), "Space names, or Persona / Space names; the whole Persona when absent."),
        AgentToolParameter("sites", .list(nil), "Site patterns such as example.com or *.example.com; all sites when absent."),
        AgentToolParameter("except_sites", .list(nil), "Site patterns the hook skips."),
        AgentToolParameter("engines", .list(["webkit", "chromium"]), "The engines whose tabs run the hook; both when absent."),
        AgentToolParameter("tab_kinds", .list(nil), "Tab kinds, such as pinned or unpinned; all of the user's tabs when absent."),
        AgentToolParameter("delay_ms", .integer, "The wait after the event in milliseconds, 0 or more.", minimum: 0),
        AgentToolParameter("timeout_s", .integer, "The run's time limit in seconds, 1 or more.", minimum: 1),
        AgentToolParameter("script", .string, required: true, "The JavaScript script."),
        AgentToolParameter("permissions", .list(AgentHookAdd.permissions + ["tabs"]), "tabs.rename, agent, and, in a session started in Arch, tabs, which gives the script the titles and addresses of the tabs it reaches."),
        AgentToolParameter("agent_options", .string, #"With the agent permission: JSON as arch.agent.run takes it, such as {"prompt": "…", "model": {"tier": "fast"}, "tools": ["rename_tab"], "limits": {"timeout": 30, "rounds": 2, "toolCalls": 5}}. model is {"tier": "fast"|"standard"|"deep"}."#),
        AgentToolParameter("record", .choice(AgentHookAdd.records + ["none"]), "activity, the default, logs each run; session also keeps the agent's conversation; none, in a session started in Arch, keeps usage totals only."),
    ])

    /// The read-only tab request offered to an outside client's task session.
    public static let sessionTabRequest = AgentTool("request_tab", .reads, [.waitsForUser], "Asks the user to choose one of their tabs to share with this session, for reading or for acting in it, and returns that tab, or denied.", [
        AgentToolParameter("reason", .string, required: true, "Why this task needs the tab, shown to the user in the user's language."),
        AgentToolParameter("access", .choice(["read", "act"]), required: true, "read to read the tab; act to also act in it, which the session's mode then governs."),
    ])

    /// Finds a session tool, substituting its read-only tab request definition.
    public static func sessionTool(named name: String) -> AgentTool? {
        switch name {
        case sessionTabRequest.name: return sessionTabRequest
        default: return tool(named: name)
        }
    }

    /// Finds a shared tool or a tool offered only by a hook or outside client.
    public static func tool(named name: String) -> AgentTool? {
        if name == renameTab.name { return renameTab }
        if name == watchEvents.name { return watchEvents }
        if name == proposeHook.name { return proposeHook }
        return tools.first { $0.name == name }
    }

    /// The catalog as MCP's `tools/list` result, `{"tools": […]}`.
    public static var mcpToolList: AgentJSON {
        ["tools": .array(tools.map(\.mcpDefinition))]
    }
}
