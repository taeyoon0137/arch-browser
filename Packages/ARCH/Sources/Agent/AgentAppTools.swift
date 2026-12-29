// Tools for Arch's own state (docs/agents.md, Tools ▸ Arch's state): an agent lists windows, Personas, remote tabs, and plugin commands, and changes windows, Personas, spaces, tabs, pinned tabs of the grid, and folders through the calls Arch's menus, buttons, and sidebar make for the user (`BrowserAgentHost+App.swift`).
// The mode alone decides each change: Read Only does not offer the changes and refuses a call, Ask Before Acting asks once on the change's card, and Act in Agent Tabs and Always Allow change at once. The tab range decides what a call reaches: the session's space for Persona / Space, its Persona's spaces for Persona, and every Persona for All Personas, which making a Persona and reaching a private window need. No tool changes the session's own mode or tab range.
import AgentControl
import Foundation

/// A window of Arch, as `list_windows` reports it.
public struct AgentWindowInfo: Equatable, Sendable {
    public var id: UUID
    /// `main`, `small`, or `private`.
    public var kind: String
    /// The window's Persona and space; nil for a private window.
    public var personaID: UUID?
    public var spaceID: UUID?
    /// Identifies a private window even when it has no selected tab. Never included in tool output.
    package var privateSessionID: UUID?
    public var selectedTabID: UUID?
    public var isSidebarVisible: Bool

    public init(id: UUID, kind: String, personaID: UUID?, spaceID: UUID?, selectedTabID: UUID?, isSidebarVisible: Bool) {
        self.id = id
        self.kind = kind
        self.personaID = personaID
        self.spaceID = spaceID
        self.selectedTabID = selectedTabID
        self.isSidebarVisible = isSidebarVisible
    }
}

/// A space with what its menu sets.
public struct AgentSpaceDetail: Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var tint: String
    public var icon: String
    public var home: URL?

    public init(id: UUID, name: String, tint: String, icon: String, home: URL?) {
        self.id = id
        self.name = name
        self.tint = tint
        self.icon = icon
        self.home = home
    }
}

/// The tabs another Mac shares for a space.
public struct AgentRemoteTabGroupInfo: Equatable, Sendable {
    public var id: String
    public var device: String
    public var tabs: [(title: String, url: URL)]

    public init(id: String, device: String, tabs: [(title: String, url: URL)]) {
        self.id = id
        self.device = device
        self.tabs = tabs
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.device == rhs.device && lhs.tabs.map(\.url) == rhs.tabs.map(\.url) && lhs.tabs.map(\.title) == rhs.tabs.map(\.title)
    }
}

/// A plugin command and the places the menus show it.
public struct AgentPluginCommandInfo: Equatable, Sendable {
    public var plugin: String
    public var pluginName: String
    public var command: String
    public var title: String
    public var takesArgument: Bool
    /// `plugins_menu`, `tab_menu`, `space_menu`, `sidebar`, and `palette`.
    public var places: [String]

    public init(plugin: String, pluginName: String, command: String, title: String, takesArgument: Bool, places: [String]) {
        self.plugin = plugin
        self.pluginName = pluginName
        self.command = command
        self.title = title
        self.takesArgument = takesArgument
        self.places = places
    }
}

/// What the clipboard holds, as `read_clipboard` reads it and `write_clipboard` writes it.
public struct AgentClipboard: Equatable, Sendable {
    public var text: String?
    public var html: String?
    public var url: URL?

    public init(text: String?, html: String? = nil, url: URL? = nil) {
        self.text = text
        self.html = html
        self.url = url
    }
}

/// What `saved_page` does.
public enum AgentSavedPageAction: Equatable, Sendable {
    case goBack, useCurrentPage
    case setAddress(String)
}

/// What `small_window` does.
public enum AgentSmallWindowAction: String, Sendable {
    case openInMainWindow = "open_in_main_window"
    case alwaysOpenInRegularWindow = "always_open_in_regular_window"
    case moveToSpace = "move_to_space"
}

/// A page command of the View and File menus.
public enum AgentPageCommand: String, Sendable {
    case stop, reload, print
    case hardReload = "hard_reload"
    case emptyCacheAndReload = "empty_cache_and_reload"
    case zoomIn = "zoom_in"
    case zoomOut = "zoom_out"
    case zoomReset = "zoom_reset"
    case setZoom = "set_zoom"
    case toggleDeveloperTools = "toggle_developer_tools"
}

/// A change to Arch that the browser makes as the user's menu, button, or drag makes it.
public enum AgentAppCommand: Equatable, Sendable {
    case openWindow(isPrivate: Bool, spaceID: UUID?)
    case closeWindow(UUID)
    case setSidebarShown(UUID, Bool)
    case createPersona(String)
    case renamePersona(UUID, String)
    case deletePersona(UUID)
    case mergePersona(UUID, into: UUID)
    case setSpaceStyle(UUID, tint: String?, icon: String?)
    /// Sets the space's home page to the tab's page, or clears it for nil.
    case setSpaceHome(UUID, tab: UUID?)
    case goHome(tab: UUID)
    case moveSpace(UUID, to: UUID)
    case mergeSpace(UUID, into: UUID)
    case duplicateTab(UUID)
    case renameTab(UUID, String)
    /// On a pinned tab, or on a grid pinned tab's own tab.
    case savedPage(tab: UUID?, favorite: UUID?, AgentSavedPageAction)
    case deletePinnedTab(UUID)
    case page(UUID, AgentPageCommand, zoomPercent: Int?)
    case savePage(UUID, to: URL, asPDF: Bool)
    /// Prints the tab's page without the print panel: to the named printer, or the default one for nil, or into a PDF file for `pdf`.
    case printPage(UUID, printer: String?, copies: Int?, pdf: URL?)
    case closeOtherTabs(UUID)
    case moveTabOutOfFolder(UUID)
    /// Keeps the tabs of the owner's agent folders in these spaces.
    case keepAgentTabs(ownerID: UUID, spaceIDs: Set<UUID>)
    case smallWindow(UUID, AgentSmallWindowAction, spaceID: UUID?)
    case mediaTrack(UUID, next: Bool)
    /// Opens the address as a link from another app; a site rule's space outside `allowedSpaceIDs` gives way to `fallbackSpaceID`.
    case openLink(URL, spaceID: UUID?, smallWindow: Bool, allowedSpaceIDs: Set<UUID>?, fallbackSpaceID: UUID?)
    case openFavorite(UUID)
    case editFavorite(UUID, name: String, address: String)
    case closeFavorite(UUID)
    case favoriteToTab(UUID, spaceID: UUID, pinned: Bool)
    case setFolderColor(UUID, String?)
    case moveFolderOut(UUID)
    /// Before another folder, or last at the top level of the pinned (true) or open (false) list.
    case placeFolder(UUID, before: UUID?, pinned: Bool?)
    case setRemoteTabsShown(Bool)
    /// Opens the tab at `index` of another Mac's group only while it still has `expectedURL`, the address the step showed, since that Mac can change its list at any time.
    case openRemoteTab(spaceID: UUID, group: String, index: Int, expectedURL: URL)
    case runPluginCommand(plugin: String, command: String, personaID: UUID, tab: UUID?, spaceID: UUID?, argument: String?)
    /// Replaces what the clipboard holds.
    case writeClipboard(AgentClipboard)

    /// Whether this command, made again after the user answered, is the change that the card showed. The spaces in reach are no part of the card, and the newer command carries the ones of now.
    func isSameChange(as reviewed: AgentAppCommand) -> Bool {
        switch (self, reviewed) {
        case let (.openLink(url, space, small, _, _), .openLink(reviewedURL, reviewedSpace, reviewedSmall, _, _)):
            return url == reviewedURL && space == reviewedSpace && small == reviewedSmall
        case let (.keepAgentTabs(owner, _), .keepAgentTabs(reviewedOwner, _)): return owner == reviewedOwner
        default: return self == reviewed
        }
    }
}

/// What a change came to: a reason it did not happen, or the window, tab, or Persona it made.
public struct AgentAppResult: Equatable, Sendable {
    public var problem: String?
    public var windowID: UUID?
    public var tabID: UUID?
    public var personaID: UUID?

    public init(problem: String? = nil, windowID: UUID? = nil, tabID: UUID? = nil, personaID: UUID? = nil) {
        self.problem = problem
        self.windowID = windowID
        self.tabID = tabID
        self.personaID = personaID
    }

    public static let done = AgentAppResult()
    public static func failed(_ problem: String) -> Self { AgentAppResult(problem: problem) }
}

/// The browser's side of the app tools, which runs the calls of Arch's menus, buttons, and sidebar.
@MainActor public protocol AgentAppHost: AnyObject {
    /// The windows front to back.
    func appWindows() -> [AgentWindowInfo]
    func spaceDetails(inPersona personaID: UUID) -> [AgentSpaceDetail]
    /// `shown`, `hidden`, or `syncOff`.
    func remoteTabsState() -> String
    func remoteTabGroups(inSpace spaceID: UUID) -> [AgentRemoteTabGroupInfo]
    func pluginCommands(inPersona personaID: UUID) -> [AgentPluginCommandInfo]
    /// The tab's Persona, or its private window's session for a private tab; nil when the tab is gone.
    func personaID(ofTab id: UUID) -> UUID?
    /// What the clipboard holds now.
    func clipboard() -> AgentClipboard
    func perform(_ command: AgentAppCommand) async -> AgentAppResult
}

extension AgentToolHost {
    /// A planned change: the browser's command, its step in English and as the card shows it, and the result's first sentence.
    private struct AppChange {
        var command: AgentAppCommand
        var sentence: String
        var shown: String
        var done: String
        /// The target that the sentence leaves out, which the card names under it.
        var detail: AgentCardDetail?
        /// What else the change deletes, in the language Arch runs in, which the card shows under the target.
        var note: String?
    }

    /// Runs an app tool. Reads run in every mode; the mode decides each change.
    func appTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        guard let app = host as? AgentAppHost else { return Self.notAvailable("This build of Arch cannot reach its windows and Personas.") }
        switch name {
        case "list_windows": return Outcome(result: listWindows(app, client, state: state))
        case "list_personas": return Outcome(result: listPersonas(app, client, state: state))
        case "list_remote_tabs": return listRemoteTabs(arguments, app, client, state: state)
        case "list_plugin_commands":
            guard case .value(let persona) = appPersona(arguments["persona"], client, required: false) else { return Self.personaNotReached(arguments["persona"]) }
            return Outcome(result: Self.pluginCommandList(app.pluginCommands(inPersona: persona.id), personaName: persona.name))
        case "read_clipboard": return Outcome(result: Self.clipboardResult(app.clipboard()))
        default: break
        }
        let change: AppChange
        switch appChange(name, arguments, client, state: state, app: app) {
        case .outcome(let outcome): return outcome
        case .value(let value): change = value
        }
        let decision: AgentActivityEntry.Decision?
        var shown = change.shown
        var details = [change.detail]
        var exactText: String?
        var reviewedTab: AgentTabInfo?
        if let id = arguments["window"]?.stringValue.flatMap({ state.handles.windows.id(for: $0) }), let window = app.appWindows().first(where: { $0.id == id }) {
            // The card names a window by the page it shows, or by its place while it shows none.
            reviewedTab = window.selectedTabID.flatMap { host.tabs(withIDs: [$0]).first }
            details.append(.window(AgentCardText.rowName(reviewedTab) ?? window.personaID.map { placeNames(ofPersona: $0, spaceID: window.spaceID) }))
        }
        if let handle = arguments["tab"]?.stringValue, let id = state.handles.tabs.id(for: handle), let tab = host.tabs(withIDs: [id]).first {
            reviewedTab = tab
            if ["set_space_home", "saved_page", "run_plugin_command"].contains(name) { details.append(.tab(tab)) }
        }
        if ["small_window", "open_link", "run_plugin_command"].contains(name),
           let handle = arguments["space"]?.stringValue, let id = state.handles.spaces.id(for: handle),
           let space = appSpaces(client).first(where: { $0.id == id }) {
            details.append(.space(placeName(of: space)))
        }
        switch change.command {
        case .openLink(let url, _, _, _, _), .openRemoteTab(_, _, _, let url):
            exactText = url.absoluteString
        case .savedPage(_, _, .setAddress(let address)):
            exactText = address
        case .setSpaceHome, .savedPage(_, _, .useCurrentPage):
            exactText = reviewedTab?.url?.absoluteString
        case .renameTab(_, let newName):
            exactText = newName
        case .editFavorite(_, let newName, let address):
            exactText = [newName, address].filter { !$0.isEmpty }.joined(separator: "\n")
        case .runPluginCommand(_, _, _, _, _, let argument):
            exactText = argument
        case .writeClipboard(let clipboard):
            // The sentence quotes a short text whole. A longer text, or one with HTML or an address, is in the box instead of being quoted twice.
            let parts = [clipboard.text, clipboard.html, clipboard.url?.absoluteString].compactMap { $0 }.filter { !$0.isEmpty }
            if parts.count > 1 || !change.sentence.contains(parts.first ?? "") {
                shown = localized("Copy to the clipboard")
                exactText = parts.joined(separator: "\n")
            }
        default:
            break
        }
        if exactText?.isEmpty == true { exactText = nil }
        // Personas can share a name, so the card tells one chosen by its ID by its spaces.
        func spaces(ofPersona key: String) -> String? { arguments[key]?.stringValue.flatMap(UUID.init(uuidString:)).map { placeNames(ofPersona: $0) } }
        details += [.space(spaces(ofPersona: "persona")), .destination(spaces(ofPersona: "into"))]
        switch await approveAppChange(client, sentence: change.sentence, shown: shown, details: details, exactText: exactText, note: change.note, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        if let reviewedTab, !stillHas(reviewedTab, for: change.command) {
            return Self.error("stale", "The reviewed tab changed. Call list_tabs again.")
        }
        if case .openRemoteTab(let space, let group, let index, let expectedURL) = change.command {
            guard let current = app.remoteTabGroups(inSpace: space).first(where: { $0.id == group }),
                  current.tabs.indices.contains(index), current.tabs[index].url == expectedURL else {
                return Self.error("remoteTabNotFound", "The remote tab changed. Call list_remote_tabs again.")
            }
        }
        var command = change.command
        if decision != nil {
            guard case .value(let current) = appChange(name, arguments, client, state: state, app: app),
                  current.command.isSameChange(as: command) else {
                return Self.error("stale", "The target changed while waiting for approval.")
            }
            command = current.command
        }
        // The change is made, so its result goes back even when the turn ended meanwhile.
        let activity: UUID?
        switch command {
        case .page(let id, _, _), .goHome(let id):
            activity = beginActing(on: id, mayAnswer: false, drivesPage: true)
        default: activity = nil
        }
        defer { acting?.finish(activity) }
        let result = await app.perform(command)
        if let problem = result.problem {
            return Outcome(result: AgentToolResult(status: .refused, code: "notChanged", text: "Arch could not do it: \(problem)"),
                           step: change.sentence, shownStep: change.shown, decision: decision)
        }
        var text = change.done
        var structured: [String: AgentJSON] = [:]
        if let id = result.windowID {
            let handle = state.handles.windows.handle(for: id)
            structured["window"] = .string(handle)
            text += " The window is \(handle)."
        }
        if let id = result.tabID, let tab = host.tabs(withIDs: [id]).first {
            client.runScope?.opened(tab)
            let handle = state.handles.tabs.handle(for: id)
            // A tab of the range that the call made is read without sharing, as one that list_tabs with scope all named.
            if reachableUserTabs(client).contains(where: { $0.id == id }) { state.handles.listedUserTabIDs.insert(id) }
            structured["tab"] = .string(handle)
            text += " The tab is \(handle)."
        }
        if let id = result.personaID, let persona = host.personas.first(where: { $0.id == id }) {
            structured["persona"] = .string(persona.name)
            let spaces = host.spaces(in: id).map { state.handles.spaces.handle(for: $0.id) }
            structured["spaces"] = .array(spaces.map(AgentJSON.string))
            if !spaces.isEmpty { text += " Its space is \(spaces.joined(separator: ", "))." }
        }
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: structured.isEmpty ? nil : .object(structured)),
                       step: change.sentence, shownStep: change.shown, decision: decision)
    }

    /// Whether the tab still has the page or space the change takes from it. Any other change is the same whatever the tab or its window shows by the time the user answers.
    private func stillHas(_ reviewed: AgentTabInfo, for command: AgentAppCommand) -> Bool {
        let current = host.tabs(withIDs: [reviewed.id]).first
        return switch command {
        case .setSpaceHome, .savedPage(_, _, .useCurrentPage), .savePage, .printPage, .page(_, .print, _), .runPluginCommand: current?.url == reviewed.url
        case .smallWindow(_, .alwaysOpenInRegularWindow, _): current?.url?.host == reviewed.url?.host
        case .closeOtherTabs: current?.spaceID == reviewed.spaceID
        default: true
        }
    }

    /// A space as the interface names it, with its Persona, since Personas can have spaces of one name.
    func placeName(of space: AgentSpaceInfo) -> String {
        host.personas.first { persona in host.spaces(in: persona.id).contains { $0.id == space.id } }.map { "\($0.name) / \(space.name)" } ?? space.name
    }

    /// A Persona's spaces, or only the one with `spaceID`, as the interface names them.
    func placeNames(ofPersona id: UUID, spaceID: UUID? = nil) -> String {
        let persona = host.personas.first { $0.id == id }?.name ?? ""
        return host.spaces(in: id).filter { spaceID == nil || $0.id == spaceID }.map { "\(persona) / \($0.name)" }.joined(separator: ", ")
    }

    // MARK: Planning a change

    /// The change a call asks for, with its targets resolved within the tab range, or the error or refusal that answers it without a card.
    private func appChange(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, app: AgentAppHost) -> Resolved<AppChange> {
        func change(_ command: AgentAppCommand, _ sentence: String, _ shown: String, _ done: String, detail: AgentCardDetail? = nil, note: String? = nil) -> Resolved<AppChange> {
            .value(AppChange(command: command, sentence: sentence, shown: shown, done: done, detail: detail, note: note))
        }
        func text(_ key: String) -> String { Self.appName(arguments[key]) }
        switch name {
        // Windows
        case "open_window":
            if arguments["private"] == .bool(true) {
                return change(.openWindow(isPrivate: true, spaceID: nil), "Open a private window", localized("Open a private window"), "Opened a private window for the user.")
            }
            let space: AgentSpaceInfo
            if arguments["space"] != nil {
                guard case .value(let found) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
                space = found
            } else {
                guard let own = appSpaces(client).first(where: { $0.id == (privateOrigin(of: client)?.spaceID ?? client.spaceID) }) ?? appSpaces(client).first else { return .outcome(Self.appSpaceNotFound(nil)) }
                space = own
            }
            return change(.openWindow(isPrivate: false, spaceID: space.id), "Open a new window on \u{201C}\(space.name)\u{201D}", localized("Open a new window on \u{201C}\(space.name)\u{201D}"),
                          "Opened a new window on \u{201C}\(space.name)\u{201D}.")
        case "close_window":
            guard case .value(let window) = appWindow(arguments["window"], app, client, state: state) else { return .outcome(appWindowMissing(arguments["window"], app, client, state: state)) }
            return change(.closeWindow(window.id), "Close a window", localized("Close a window"), "Closed the window.")
        case "set_sidebar_shown":
            guard case .value(let window) = appWindow(arguments["window"], app, client, state: state) else { return .outcome(appWindowMissing(arguments["window"], app, client, state: state)) }
            let shown = arguments["shown"] == .bool(true)
            return change(.setSidebarShown(window.id, shown), shown ? "Show a window's sidebar" : "Hide a window's sidebar",
                          shown ? localized("Show a window's sidebar") : localized("Hide a window's sidebar"), shown ? "The window shows its sidebar." : "The window hides its sidebar.")
        // Personas
        case "create_persona":
            guard reachesEveryPersona(client) else {
                return .outcome(Outcome(result: Self.refusal(.p17, "Making a Persona needs a tab range that reaches every Persona.")))
            }
            let given = text("name")
            guard !given.isEmpty else { return .outcome(Self.error("invalidArguments", "create_persona needs a name that is not empty.")) }
            return change(.createPersona(given), "Make the Persona \u{201C}\(given)\u{201D}", localized("Make the Persona \u{201C}\(given)\u{201D}"), "Made the Persona \u{201C}\(given)\u{201D} with one space.")
        case "rename_persona":
            guard case .value(let persona) = appPersona(arguments["persona"], client, required: true) else { return .outcome(Self.personaNotReached(arguments["persona"])) }
            let given = text("name")
            guard !given.isEmpty else { return .outcome(Self.error("invalidArguments", "rename_persona needs a name that is not empty.")) }
            return change(.renamePersona(persona.id, given), "Rename the Persona \u{201C}\(persona.name)\u{201D} to \u{201C}\(given)\u{201D}",
                          localized("Rename the Persona \u{201C}\(persona.name)\u{201D} to \u{201C}\(given)\u{201D}"), "Renamed the Persona to \u{201C}\(given)\u{201D}.")
        case "delete_persona":
            guard case .value(let persona) = appPersona(arguments["persona"], client, required: true) else { return .outcome(Self.personaNotReached(arguments["persona"])) }
            return change(.deletePersona(persona.id), "Delete the Persona \u{201C}\(persona.name)\u{201D}", localized("Delete the Persona \u{201C}\(persona.name)\u{201D}"),
                          "Deleted the Persona \u{201C}\(persona.name)\u{201D} with its spaces, tabs, plugins, agent conversations, and website data.",
                          note: localized("Its agent conversations are deleted too, with their scheduled pings."))
        case "merge_persona":
            guard case .value(let persona) = appPersona(arguments["persona"], client, required: true) else { return .outcome(Self.personaNotReached(arguments["persona"])) }
            guard case .value(let target) = appPersona(arguments["into"], client, required: true), target.id != persona.id else { return .outcome(Self.personaNotReached(arguments["into"])) }
            return change(.mergePersona(persona.id, into: target.id), "Merge the Persona \u{201C}\(persona.name)\u{201D} into \u{201C}\(target.name)\u{201D}",
                          localized("Merge the Persona \u{201C}\(persona.name)\u{201D} into \u{201C}\(target.name)\u{201D}"), "Merged the Persona \u{201C}\(persona.name)\u{201D} into \u{201C}\(target.name)\u{201D} and deleted its agent conversations.",
                          note: localized("Its agent conversations are deleted too, with their scheduled pings."))
        // Spaces
        case "set_space_style":
            guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
            let tint = arguments["tint"]?.stringValue, icon = arguments["icon"]?.stringValue
            guard tint != nil || icon != nil else { return .outcome(Self.error("invalidArguments", "set_space_style needs tint, icon, or both.")) }
            return change(.setSpaceStyle(space.id, tint: tint, icon: icon), "Change the look of the space \u{201C}\(space.name)\u{201D}",
                          localized("Change the look of the space \u{201C}\(space.name)\u{201D}"), "Changed the space's tint or icon.")
        case "set_space_home":
            guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
            if arguments["clear"] == .bool(true) {
                guard arguments["tab"] == nil else { return .outcome(Self.error("invalidArguments", "set_space_home takes tab or clear, not both.")) }
                return change(.setSpaceHome(space.id, tab: nil), "Clear the home page of \u{201C}\(space.name)\u{201D}", localized("Clear the home page of \u{201C}\(space.name)\u{201D}"), "Cleared the space's home page.")
            }
            guard arguments["tab"] != nil else { return .outcome(Self.error("invalidArguments", "set_space_home needs tab or clear.")) }
            let tab: AgentTabInfo
            switch appTab(arguments["tab"], client, state: state) {
            case .outcome(let outcome): return .outcome(outcome)
            case .value(let found): tab = found
            }
            return change(.setSpaceHome(space.id, tab: tab.id), "Set the home page of \u{201C}\(space.name)\u{201D}", localized("Set the home page of \u{201C}\(space.name)\u{201D}"),
                          "The space's home page is the tab's page.")
        case "move_space", "merge_space":
            guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
            let key = name == "move_space" ? "to" : "into"
            guard case .value(let other) = appSpace(arguments[key], client, state: state), other.id != space.id else { return .outcome(Self.appSpaceNotFound(arguments[key])) }
            if name == "move_space" {
                return change(.moveSpace(space.id, to: other.id), "Move the space \u{201C}\(space.name)\u{201D}", localized("Move the space \u{201C}\(space.name)\u{201D}"), "Moved the space to the other space's place.")
            }
            return change(.mergeSpace(space.id, into: other.id), "Merge the space \u{201C}\(space.name)\u{201D} into \u{201C}\(other.name)\u{201D}",
                          localized("Merge the space \u{201C}\(space.name)\u{201D} into \u{201C}\(other.name)\u{201D}"), "Merged the space into \u{201C}\(other.name)\u{201D}; its tabs and folders moved there.")
        // Tabs
        case "go_home", "duplicate_tab", "rename_user_tab", "delete_pinned_tab", "page_command", "save_page", "print_page", "close_other_tabs", "move_tab_out_of_folder", "skip_media_track":
            let tab: AgentTabInfo
            switch appTab(arguments["tab"], client, state: state) {
            case .outcome(let outcome): return .outcome(outcome)
            case .value(let found): tab = found
            }
            return tabChange(name, arguments, tab: tab, client: client)
        case "saved_page":
            let actionName = arguments["action"]?.stringValue ?? ""
            let action: AgentSavedPageAction
            switch actionName {
            case "go_back": action = .goBack
            case "use_current_page": action = .useCurrentPage
            default:
                let address = (arguments["address"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !address.isEmpty else { return .outcome(Self.error("invalidArguments", "set_address needs an address.")) }
                action = .setAddress(address)
            }
            guard (arguments["tab"] == nil) != (arguments["favorite"] == nil) else { return .outcome(Self.error("invalidArguments", "saved_page needs one of tab or favorite.")) }
            let sentence = actionName == "go_back" ? "Go back to a pinned tab's saved page" : actionName == "use_current_page" ? "Use a pinned tab's current page as its saved page" : "Edit a pinned tab's saved address"
            let shown = actionName == "go_back" ? localized("Go back to a pinned tab's saved page")
                : actionName == "use_current_page" ? localized("Use a pinned tab's current page as its saved page") : localized("Edit a pinned tab's saved address")
            if arguments["favorite"] != nil {
                guard case .value(let favorite) = appFavorite(arguments["favorite"], client, state: state) else { return .outcome(Self.appFavoriteNotFound(arguments["favorite"])) }
                return change(.savedPage(tab: nil, favorite: favorite.id, action), sentence, shown, "Done.", detail: .tab(title: favorite.title, url: favorite.url))
            }
            switch appTab(arguments["tab"], client, state: state) {
            case .outcome(let outcome): return .outcome(outcome)
            case .value(let tab): return change(.savedPage(tab: tab.id, favorite: nil, action), sentence, shown, "Done.")
            }
        case "write_clipboard":
            let given = arguments["text"]?.stringValue ?? ""
            let html = arguments["html"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            var url: URL?
            if let address = arguments["url"]?.stringValue.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }), !address.isEmpty {
                guard let parsed = URL(string: address), parsed.scheme != nil else { return .outcome(Self.error("invalidArguments", "url must be a full web address.")) }
                url = parsed
            }
            let preview = given.count > 60 ? String(given.prefix(60)) + "\u{2026}" : given
            return change(.writeClipboard(AgentClipboard(text: given, html: html, url: url)), "Copy \u{201C}\(preview)\u{201D} to the clipboard",
                          localized("Copy \u{201C}\(preview)\u{201D} to the clipboard"), "The clipboard holds the text\(html != nil ? ", its HTML," : "")\(url != nil ? " and the address" : "").")
        case "keep_agent_tabs":
            var ownerID = client.id
            if let given = arguments["session"]?.stringValue {
                guard let id = UUID(uuidString: given) else { return .outcome(Self.error("sessionNotFound", "No session has that id. Call list_sessions.")) }
                ownerID = id
            }
            let folder = client.id == ownerID ? client.folderName
                : grantService?.session(withID: ownerID)?.title ?? grantService?.savedSessions.first { $0.id == ownerID }?.title
            return change(.keepAgentTabs(ownerID: ownerID, spaceIDs: Set(appSpaces(client).map(\.id))), "Keep an agent folder's tabs", localized("Keep an agent folder's tabs"),
                          "The agent folder is the user's folder now, with its tabs.", detail: .folder(folder))
        case "small_window":
            guard case .value(let window) = appWindow(arguments["window"], app, client, state: state) else { return .outcome(appWindowMissing(arguments["window"], app, client, state: state)) }
            guard window.kind == "small" else { return .outcome(Self.error("invalidArguments", "\(arguments["window"]?.stringValue ?? "") is not a small window.")) }
            let action = AgentSmallWindowAction(rawValue: arguments["action"]?.stringValue ?? "") ?? .openInMainWindow
            var spaceID: UUID?
            if action == .moveToSpace {
                guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
                spaceID = space.id
            }
            let (sentence, shown, done): (String, String, String) = switch action {
            case .openInMainWindow: ("Open a small window's tab in a main window", localized("Open a small window's tab in a main window"), "The tab moved into a main window.")
            case .alwaysOpenInRegularWindow: ("Always open a small window's site in regular windows", localized("Always open a small window's site in regular windows"), "The site opens in regular windows from now on, and the tab moved into a main window.")
            case .moveToSpace: ("Move a small window to another space", localized("Move a small window to another space"), "The small window belongs to the space now.")
            }
            return change(.smallWindow(window.id, action, spaceID: spaceID), sentence, shown, done)
        case "open_link":
            guard let url = arguments["url"]?.stringValue.flatMap(URL.init(string:)), url.scheme != nil else { return .outcome(Self.error("invalidArguments", "open_link needs a whole address, such as https://example.org.")) }
            var spaceID: UUID?
            if arguments["space"] != nil {
                guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
                spaceID = space.id
            }
            let spaces = appSpaces(client)
            guard !spaces.isEmpty else { return .outcome(Self.appSpaceNotFound(nil)) }
            let allowed: Set<UUID>? = reachesEveryPersona(client) ? nil : Set(spaces.map(\.id))
            let fallback = spaces.first { $0.id == (privateOrigin(of: client)?.spaceID ?? client.spaceID) }?.id ?? spaces.first?.id
            let site = url.host ?? url.absoluteString
            return change(.openLink(url, spaceID: spaceID, smallWindow: arguments["small_window"] == .bool(true), allowedSpaceIDs: allowed, fallbackSpaceID: fallback),
                          "Open \(site) in a tab of yours", localized("Open \(site) in a tab of yours"), "Opened the address as Arch opens a link.")
        // Pinned tabs of the grid
        case "open_favorite", "edit_favorite", "close_favorite", "favorite_to_tab":
            guard case .value(let favorite) = appFavorite(arguments["favorite"], client, state: state) else { return .outcome(Self.appFavoriteNotFound(arguments["favorite"])) }
            let title = Self.oneLine(favorite.title)
            switch name {
            case "open_favorite":
                return change(.openFavorite(favorite.id), "Open the pinned tab \u{201C}\(title)\u{201D}", localized("Open the pinned tab \u{201C}\(title)\u{201D}"), "The front window of its Persona shows the pinned tab.")
            case "edit_favorite":
                guard arguments["name"] != nil || arguments["address"] != nil else { return .outcome(Self.error("invalidArguments", "edit_favorite needs name, address, or both.")) }
                return change(.editFavorite(favorite.id, name: text("name"), address: arguments["address"]?.stringValue ?? favorite.url.absoluteString),
                              "Edit the pinned tab \u{201C}\(title)\u{201D}", localized("Edit the pinned tab \u{201C}\(title)\u{201D}"), "Changed the pinned tab.")
            case "close_favorite":
                return change(.closeFavorite(favorite.id), "Close the pinned tab \u{201C}\(title)\u{201D}", localized("Close the pinned tab \u{201C}\(title)\u{201D}"), "Closed the pinned tab's page; it opens at its own address again.")
            default:
                guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
                return change(.favoriteToTab(favorite.id, spaceID: space.id, pinned: arguments["pinned"] == .bool(true)), "Move the pinned tab \u{201C}\(title)\u{201D} to \u{201C}\(space.name)\u{201D}",
                              localized("Move the pinned tab \u{201C}\(title)\u{201D} to \u{201C}\(space.name)\u{201D}"), "The pinned tab is a tab of the space now.")
            }
        // Folders
        case "set_folder_color", "move_folder_out", "place_folder":
            guard case .value(let folder) = appFolder(arguments["folder"], client, state: state) else { return .outcome(Self.appFolderNotFound(arguments["folder"])) }
            let title = Self.oneLine(folder.name)
            switch name {
            case "set_folder_color":
                let color = arguments["color"]?.stringValue ?? "none"
                return change(.setFolderColor(folder.id, color == "none" ? nil : color), "Color the folder \u{201C}\(title)\u{201D}", localized("Color the folder \u{201C}\(title)\u{201D}"), "Changed the folder's color.")
            case "move_folder_out":
                guard folder.parentID != nil else { return .outcome(Self.error("invalidArguments", "The folder is at the top level of its list already.")) }
                return change(.moveFolderOut(folder.id), "Move the folder \u{201C}\(title)\u{201D} out one level", localized("Move the folder \u{201C}\(title)\u{201D} out one level"), "Moved the folder up one level.")
            default:
                guard (arguments["before"] == nil) != (arguments["list"] == nil) else { return .outcome(Self.error("invalidArguments", "place_folder needs one of before or list.")) }
                var before: UUID?
                if arguments["before"] != nil {
                    guard case .value(let other) = appFolder(arguments["before"], client, state: state), other.id != folder.id, other.spaceID == folder.spaceID else {
                        return .outcome(Self.appFolderNotFound(arguments["before"]))
                    }
                    before = other.id
                }
                let pinned = arguments["list"].map { $0.stringValue == "pinned" }
                return change(.placeFolder(folder.id, before: before, pinned: pinned), "Move the folder \u{201C}\(title)\u{201D}", localized("Move the folder \u{201C}\(title)\u{201D}"), "Moved the folder.")
            }
        // Remote tabs
        case "set_remote_tabs_shown":
            let shown = arguments["shown"] == .bool(true)
            return change(.setRemoteTabsShown(shown), shown ? "Show tabs from other Macs" : "Hide tabs from other Macs",
                          shown ? localized("Show tabs from other Macs") : localized("Hide tabs from other Macs"), shown ? "The sidebar shows tabs from other Macs." : "The sidebar hides tabs from other Macs.")
        case "open_remote_tab":
            guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
            let group = arguments["group"]?.stringValue ?? ""
            let index = arguments["index"].flatMap(Self.integer) ?? -1
            guard let found = app.remoteTabGroups(inSpace: space.id).first(where: { $0.id == group }), found.tabs.indices.contains(index) else {
                return .outcome(Self.error("remoteTabNotFound", "No tab from another Mac has that group and index in the space. Call list_remote_tabs."))
            }
            let url = found.tabs[index].url
            let site = url.host ?? url.absoluteString
            return change(.openRemoteTab(spaceID: space.id, group: group, index: index, expectedURL: url), "Open \(site) from \(found.device)",
                          localized("Open \(site) from \(found.device)"), "Opened the tab from \(found.device).")
        // Plugin commands
        case "run_plugin_command":
            let personaID: UUID
            var tabID: UUID?
            var spaceID: UUID?
            if arguments["tab"] != nil {
                switch appTab(arguments["tab"], client, state: state) {
                case .outcome(let outcome): return .outcome(outcome)
                case .value(let tab):
                    tabID = tab.id
                    personaID = appPersonaID(ofTab: tab, app, client)
                }
            } else if arguments["space"] != nil {
                guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return .outcome(Self.appSpaceNotFound(arguments["space"])) }
                spaceID = space.id
                personaID = allowedPersonas(for: client).first { persona in host.spaces(in: persona.id).contains { $0.id == space.id } }?.id ?? client.personaID
            } else {
                guard case .value(let persona) = appPersona(arguments["persona"], client, required: false) else { return .outcome(Self.personaNotReached(arguments["persona"])) }
                personaID = persona.id
            }
            let plugin = arguments["plugin"]?.stringValue ?? "", command = arguments["command"]?.stringValue ?? ""
            guard let found = app.pluginCommands(inPersona: personaID).first(where: { $0.plugin == plugin && $0.command == command }) else {
                return .outcome(Self.error("commandNotFound", "No enabled plugin of that Persona has the command \(plugin) \(command). Call list_plugin_commands."))
            }
            return change(.runPluginCommand(plugin: plugin, command: command, personaID: personaID, tab: tabID, spaceID: spaceID, argument: arguments["argument"]?.stringValue),
                          "Run \u{201C}\(found.title)\u{201D} of \(found.pluginName)", localized("Run \u{201C}\(found.title)\u{201D} of \(found.pluginName)"), "Ran the plugin's command.")
        default:
            return .outcome(Self.notAvailable("This build of Arch does not run \(name) yet."))
        }
    }

    /// The changes to one tab.
    private func tabChange(_ name: String, _ arguments: [String: AgentJSON], tab: AgentTabInfo, client: AgentToolClient) -> Resolved<AppChange> {
        let page = Self.shownPageName(tab.title, url: tab.url)
        func change(_ command: AgentAppCommand, _ sentence: String, _ shown: String, _ done: String) -> Resolved<AppChange> {
            .value(AppChange(command: command, sentence: sentence, shown: shown, done: done))
        }
        switch name {
        case "go_home":
            return change(.goHome(tab: tab.id), "Go to the home page in \u{201C}\(page)\u{201D}", localized("Go to the home page in \u{201C}\(page)\u{201D}"), "The tab loads its space's home page.")
        case "duplicate_tab":
            return change(.duplicateTab(tab.id), "Duplicate the tab \u{201C}\(page)\u{201D}", localized("Duplicate the tab \u{201C}\(page)\u{201D}"), "Opened a copy of the tab after it.")
        case "rename_user_tab":
            guard tab.agentOwnerID == nil else { return .outcome(Self.error("invalidArguments", "This is an agent tab; name it with rename_tab.")) }
            let given = Self.appName(arguments["name"])
            return change(.renameTab(tab.id, given), "Rename the tab \u{201C}\(page)\u{201D}", localized("Rename the tab \u{201C}\(page)\u{201D}"),
                          given.isEmpty ? "The tab shows its page's title again." : "The tab is named \u{201C}\(given)\u{201D}.")
        case "delete_pinned_tab":
            return change(.deletePinnedTab(tab.id), "Delete the pinned tab \u{201C}\(page)\u{201D}", localized("Delete the pinned tab \u{201C}\(page)\u{201D}"), "Deleted the pinned tab; it joined the closed tabs.")
        case "page_command":
            guard let command = AgentPageCommand(rawValue: arguments["command"]?.stringValue ?? "") else { return .outcome(Self.error("invalidArguments", "Unknown page command.")) }
            let percent = arguments["zoom_percent"].flatMap(Self.integer)
            if command == .setZoom, percent == nil { return .outcome(Self.error("invalidArguments", "set_zoom needs zoom_percent.")) }
            let shown = switch command {
            case .stop: localized("Stop loading \u{201C}\(page)\u{201D}")
            case .reload: localized("Reload \u{201C}\(page)\u{201D}")
            case .print: localized("Print \u{201C}\(page)\u{201D}")
            case .hardReload: localized("Hard reload \u{201C}\(page)\u{201D}")
            case .emptyCacheAndReload: localized("Empty the cache and reload \u{201C}\(page)\u{201D}")
            case .zoomIn: localized("Zoom in on \u{201C}\(page)\u{201D}")
            case .zoomOut: localized("Zoom out on \u{201C}\(page)\u{201D}")
            case .zoomReset: localized("Reset the zoom of \u{201C}\(page)\u{201D}")
            case .setZoom: localized("Zoom \u{201C}\(page)\u{201D} to \(percent ?? 100) percent")
            case .toggleDeveloperTools: localized("Show or hide the developer tools of \u{201C}\(page)\u{201D}")
            }
            return change(.page(tab.id, command, zoomPercent: percent), "Run \(command.rawValue) on \u{201C}\(page)\u{201D}", shown, "Ran \(command.rawValue) on the tab.")
        case "save_page":
            let path = (arguments["path"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else { return .outcome(Self.error("invalidArguments", "save_page needs an absolute path or one starting with ~/.")) }
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            let isPDF = arguments["format"]?.stringValue == "pdf"
            return change(.savePage(tab.id, to: url, asPDF: isPDF), "Save \u{201C}\(page)\u{201D} to \(url.path)", localized("Save \u{201C}\(page)\u{201D} to \(url.path)"),
                          isPDF ? "Saved the page as a PDF at \(url.path)." : "The page is downloading to \(url.path); list_all_downloads shows it.")
        case "print_page":
            let printer = (arguments["printer"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let copies = arguments["copies"].flatMap(Self.integer)
            guard let path = arguments["pdf"]?.stringValue else {
                let shown = printer.isEmpty ? localized("Print \u{201C}\(page)\u{201D}") : localized("Print \u{201C}\(page)\u{201D} on \(printer)")
                return change(.printPage(tab.id, printer: printer.isEmpty ? nil : printer, copies: copies, pdf: nil), printer.isEmpty ? "Print \u{201C}\(page)\u{201D}" : "Print \u{201C}\(page)\u{201D} on \(printer)", shown,
                              printer.isEmpty ? "Sent the page to the default printer." : "Sent the page to \(printer).")
            }
            guard printer.isEmpty, copies == nil else { return .outcome(Self.error("invalidArguments", "print_page takes pdf, or printer and copies, not both.")) }
            let expanded = (path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else { return .outcome(Self.error("invalidArguments", "print_page needs an absolute pdf path or one starting with ~/.")) }
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            return change(.printPage(tab.id, printer: nil, copies: nil, pdf: url), "Print \u{201C}\(page)\u{201D} as a PDF to \(url.path)",
                          localized("Print \u{201C}\(page)\u{201D} as a PDF to \(url.path)"), "Printed the page as a PDF at \(url.path).")
        case "close_other_tabs":
            guard tab.agentOwnerID == nil, tab.spaceID != nil else { return .outcome(Self.error("invalidArguments", "close_other_tabs needs one of the user's tabs of a space.")) }
            return change(.closeOtherTabs(tab.id), "Close the other tabs of the space", localized("Close the other tabs of the space"), "Closed the space's other open tabs; they joined the closed tabs.")
        case "move_tab_out_of_folder":
            return change(.moveTabOutOfFolder(tab.id), "Move the tab \u{201C}\(page)\u{201D} out of its folder", localized("Move the tab \u{201C}\(page)\u{201D} out of its folder"), "Moved the tab up one level.")
        default:
            let next = arguments["direction"]?.stringValue == "next"
            return change(.mediaTrack(tab.id, next: next), next ? "Skip to the next track" : "Go back to the previous track",
                          next ? localized("Skip to the next track") : localized("Go back to the previous track"), next ? "Skipped to the next track." : "Went back to the previous track.")
        }
    }

    // MARK: Lists

    /// The clipboard's text, HTML, and address, within the result's limit, which the structured copy shares.
    static func clipboardResult(_ clipboard: AgentClipboard) -> AgentToolResult {
        let room = (AgentLimits.resultTextBytes - resultRoom) / 2
        func bounded(_ text: String, _ share: Int) -> String {
            text.utf8.count <= share ? text : String(decoding: Data(text.utf8.prefix(share)), as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\u{FFFD}")) + "\u{2026}"
        }
        guard clipboard.text != nil || clipboard.html != nil || clipboard.url != nil else {
            return AgentToolResult(status: .ok, text: "The clipboard holds no text, HTML, or address.", structured: ["text": .null, "html": .null, "url": .null])
        }
        let text = clipboard.text.map { bounded($0, clipboard.html == nil ? room : room / 2) }
        let html = clipboard.html.map { bounded($0, room / 2) }
        var lines: [String] = []
        if let url = clipboard.url { lines.append("Address: \(url.absoluteString)") }
        if let text { lines.append("Text:\n\(text)") }
        if let html { lines.append("HTML:\n\(html)") }
        return AgentToolResult(status: .ok, text: AgentUntrusted.wrap(lines.joined(separator: "\n"), url: nil), structured: ["text": text.map(AgentJSON.string) ?? .null, "html": html.map(AgentJSON.string) ?? .null,
                                                                                            "url": clipboard.url.map { .string($0.absoluteString) } ?? .null])
    }

    private func listWindows(_ app: AgentAppHost, _ client: AgentToolClient, state: AgentGrantState) -> AgentToolResult {
        let windows = app.appWindows().filter { windowInRange($0, client) }
        guard !windows.isEmpty else { return AgentToolResult(status: .ok, text: "No window of the tab range is open.", structured: ["windows": []]) }
        var lines = ["Windows, front to back:"]
        var rows: [AgentJSON] = []
        for window in windows {
            let handle = state.handles.windows.handle(for: window.id)
            let persona = window.personaID.flatMap { id in host.personas.first { $0.id == id }?.name }
            let space = window.spaceID.flatMap { id in window.personaID.flatMap { host.spaces(in: $0).first { $0.id == id } } }
            let spaceHandle = space.map { state.handles.spaces.handle(for: $0.id) }
            let tabHandle = window.selectedTabID.flatMap { id in host.tabs(withIDs: [id]).first.map { _ in state.handles.tabs.handle(for: id) } }
            var line = "\(handle) \(window.kind)"
            if let persona, let space { line += " \u{201C}\(persona) / \(space.name)\u{201D} (\(spaceHandle ?? ""))" }
            if let tabHandle { line += ", shows \(tabHandle)" }
            if window.kind == "main" { line += window.isSidebarVisible ? ", sidebar shown" : ", sidebar hidden" }
            lines.append(line)
            rows.append(["window": .string(handle), "kind": .string(window.kind), "persona": persona.map(AgentJSON.string) ?? .null,
                         "space": spaceHandle.map(AgentJSON.string) ?? .null, "tab": tabHandle.map(AgentJSON.string) ?? .null, "sidebar": .bool(window.isSidebarVisible)])
        }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["windows": .array(rows)])
    }

    private func listPersonas(_ app: AgentAppHost, _ client: AgentToolClient, state: AgentGrantState) -> AgentToolResult {
        let reached = Set(appSpaces(client).map(\.id))
        var lines: [String] = []
        var rows: [AgentJSON] = []
        for persona in allowedPersonas(for: client) {
            let spaces = app.spaceDetails(inPersona: persona.id).filter { reached.contains($0.id) }
            guard !spaces.isEmpty else { continue }
            lines.append("Persona \u{201C}\(persona.name)\u{201D} \(persona.id.uuidString)\(persona.id == (privateOrigin(of: client)?.personaID ?? client.personaID) ? " (the session's)" : ""):")
            var spaceRows: [AgentJSON] = []
            for space in spaces {
                let handle = state.handles.spaces.handle(for: space.id)
                var line = "  \(handle) \u{201C}\(space.name)\u{201D} tint \(space.tint), icon \(space.icon)"
                if let home = space.home { line += ", home \(home.absoluteString)" }
                if space.id == (privateOrigin(of: client)?.spaceID ?? client.spaceID) { line += " (the session's)" }
                lines.append(line)
                spaceRows.append(["space": .string(handle), "name": .string(space.name), "tint": .string(space.tint), "icon": .string(space.icon),
                                  "home": space.home.map { .string($0.absoluteString) } ?? .null])
            }
            rows.append(["id": .string(persona.id.uuidString), "name": .string(persona.name), "spaces": .array(spaceRows)])
        }
        if lines.isEmpty { return AgentToolResult(status: .ok, text: "The tab range reaches no Persona.", structured: ["personas": []]) }
        return AgentToolResult(status: .ok, text: AgentUntrusted.wrap(lines.joined(separator: "\n"), url: nil), structured: ["personas": .array(rows)])
    }

    private func listRemoteTabs(_ arguments: [String: AgentJSON], _ app: AgentAppHost, _ client: AgentToolClient, state: AgentGrantState) -> Outcome {
        var spaces = appSpaces(client)
        if arguments["space"] != nil {
            guard case .value(let space) = appSpace(arguments["space"], client, state: state) else { return Self.appSpaceNotFound(arguments["space"]) }
            spaces = [space]
        }
        switch app.remoteTabsState() {
        case "syncOff": return Outcome(result: AgentToolResult(status: .ok, text: "Sync is off, so no tabs from other Macs show.", structured: ["groups": []]))
        case "hidden": return Outcome(result: AgentToolResult(status: .ok, text: "Show Tabs from Other Macs is off; set_remote_tabs_shown turns it on.", structured: ["groups": []]))
        default: break
        }
        var lines: [String] = []
        var rows: [AgentJSON] = []
        for space in spaces {
            let handle = state.handles.spaces.handle(for: space.id)
            for group in app.remoteTabGroups(inSpace: space.id) {
                lines.append("\(group.device) in \(handle) \u{201C}\(space.name)\u{201D}, group \(group.id):")
                var tabs: [AgentJSON] = []
                for (index, tab) in group.tabs.enumerated() {
                    lines.append("  \(index) \u{201C}\(Self.oneLine(tab.title))\u{201D} \(tab.url.absoluteString)")
                    tabs.append(["index": .number(Double(index)), "title": .string(tab.title), "url": .string(tab.url.absoluteString)])
                }
                rows.append(["group": .string(group.id), "device": .string(group.device), "space": .string(handle), "tabs": .array(tabs)])
            }
        }
        guard !lines.isEmpty else { return Outcome(result: AgentToolResult(status: .ok, text: "No other Mac shares tabs for these spaces.", structured: ["groups": []])) }
        return Outcome(result: AgentToolResult(status: .ok, text: AgentUntrusted.wrap(lines.joined(separator: "\n"), url: nil), structured: ["groups": .array(rows)]))
    }

    static func pluginCommandList(_ commands: [AgentPluginCommandInfo], personaName: String) -> AgentToolResult {
        guard !commands.isEmpty else {
            return AgentToolResult(status: .ok, text: "No enabled plugin of the Persona \u{201C}\(personaName)\u{201D} has commands.", structured: ["persona": .string(personaName), "commands": []])
        }
        var lines = ["Plugin commands of the Persona \u{201C}\(personaName)\u{201D}:"]
        for command in commands {
            lines.append("- \(command.pluginName) (\(command.plugin)): \(command.command) \u{201C}\(command.title)\u{201D}\(command.takesArgument ? ", takes text" : ""); \(command.places.joined(separator: ", "))")
        }
        let rows: [AgentJSON] = commands.map {
            ["plugin": .string($0.plugin), "pluginName": .string($0.pluginName), "command": .string($0.command), "title": .string($0.title),
             "takesArgument": .bool($0.takesArgument), "places": .array($0.places.map(AgentJSON.string))]
        }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["persona": .string(personaName), "commands": .array(rows)])
    }

    // MARK: Reach

    /// The spaces the tab range reaches: the session's own space for Persona / Space, otherwise the spaces of the Personas it reaches.
    func appSpaces(_ client: AgentToolClient) -> [AgentSpaceInfo] {
        let spaces = allowedSpaces(for: client)
        guard client.session != nil, client.grantScope == nil, client.tabRange == .space else { return spaces }
        let spaceID = client.privateSessionID == nil ? client.spaceID : privateOrigin(of: client)?.spaceID
        return spaces.filter { $0.id == spaceID }
    }

    /// Whether the client reaches every Persona: a session with All Personas, or an outside client's grant that names no Personas or spaces.
    func reachesEveryPersona(_ client: AgentToolClient) -> Bool {
        guard client.privateSessionID == nil else { return false }
        if client.session != nil, client.grantScope == nil { return client.tabRange == .allPersonas }
        guard let scope = client.grantScope else { return false }
        return scope.personaIDs == nil && scope.spaceIDs == nil
    }

    private func windowInRange(_ window: AgentWindowInfo, _ client: AgentToolClient) -> Bool {
        if window.kind == "private", let sessionID = client.privateSessionID {
            if let owner = window.privateSessionID { return owner == sessionID }
            return window.selectedTabID.map { selected in host.privateTabs(in: sessionID).contains { $0.id == selected } } ?? false
        }
        guard let spaceID = window.spaceID, window.personaID != nil else { return reachesEveryPersona(client) }
        return appSpaces(client).contains { $0.id == spaceID }
    }

    /// The tab's own Persona as the browser keeps it, or its private window's session for a private tab, whose plugins the tab's menu runs; a grid pinned tab has no space but has a Persona.
    private func appPersonaID(ofTab tab: AgentTabInfo, _ app: AgentAppHost, _ client: AgentToolClient) -> UUID {
        if let id = app.personaID(ofTab: tab.id) { return id }
        guard let spaceID = tab.spaceID else { return client.privateSessionID ?? client.personaID }
        return host.personas.first { persona in host.spaces(in: persona.id).contains { $0.id == spaceID } }?.id ?? client.personaID
    }

    static func uniquePersona(_ name: String, in personas: [AgentPersonaInfo]) -> AgentPersonaInfo? {
        if let id = UUID(uuidString: name) { return personas.first { $0.id == id } }
        let matches = personas.filter { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        return matches.count == 1 ? matches.first : nil
    }

    /// A Persona of the range by name, or the client's own when the call names none and none is required.
    func appPersona(_ value: AgentJSON?, _ client: AgentToolClient, required: Bool) -> Resolved<AgentPersonaInfo> {
        let personas = allowedPersonas(for: client)
        guard let named = value?.stringValue, !named.isEmpty else {
            guard !required, let own = personas.first(where: { $0.id == (privateOrigin(of: client)?.personaID ?? client.personaID) }) else { return .outcome(Self.personaNotReached(value)) }
            return .value(own)
        }
        guard let match = Self.uniquePersona(named, in: personas) else { return .outcome(Self.personaNotReached(value)) }
        return .value(match)
    }

    private func appSpace(_ value: AgentJSON?, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<AgentSpaceInfo> {
        guard let id = value?.stringValue.flatMap({ state.handles.spaces.id(for: $0) }), let space = appSpaces(client).first(where: { $0.id == id }) else {
            return .outcome(Self.appSpaceNotFound(value))
        }
        return .value(space)
    }

    /// A tab of the call: the client's own agent tab, a tab the user shared with it, or a user's tab its tab range reaches.
    func appTab(_ value: AgentJSON?, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<AgentTabInfo> {
        let handle = value?.stringValue ?? ""
        guard let id = state.handles.tabs.id(for: handle), let tab = host.tabs(withIDs: [id]).first else {
            return .outcome(Self.error("tabNotFound", "No open tab has the handle \(handle). Call list_tabs with scope all or list_sidebar for the handles."))
        }
        let reaches = tab.agentOwnerID == client.id || (tab.agentOwnerID == nil && state.handles.sharedTabIDs.contains(id))
            || (tab.agentOwnerID == nil && reachableUserTabs(client).contains { $0.id == id })
            || (client.pluginLevel == .actInAllTabs && tab.agentOwnerID == nil && userTabs(for: client).contains { $0.id == id })
        guard client.isCurrent, isInScope(tab, client), reaches else {
            return .outcome(Outcome(result: Self.refusal(.p17, "This tab is outside the session's tab range.", handle: handle)))
        }
        return .value(tab)
    }

    private func appWindow(_ value: AgentJSON?, _ app: AgentAppHost, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<AgentWindowInfo> {
        guard let id = value?.stringValue.flatMap({ state.handles.windows.id(for: $0) }), let window = app.appWindows().first(where: { $0.id == id }), windowInRange(window, client) else {
            return .outcome(appWindowMissing(value, app, client, state: state))
        }
        return .value(window)
    }

    private func appWindowMissing(_ value: AgentJSON?, _ app: AgentAppHost, _ client: AgentToolClient, state: AgentGrantState) -> Outcome {
        if let id = value?.stringValue.flatMap({ state.handles.windows.id(for: $0) }), let window = app.appWindows().first(where: { $0.id == id }), !windowInRange(window, client) {
            return Outcome(result: Self.refusal(.p17, "This window is outside the session's tab range."))
        }
        return Self.error("windowNotFound", "No open window has the handle \(value?.stringValue ?? ""). Call list_windows for the handles.")
    }

    /// A folder of the user's sidebar in a space of the range.
    private func appFolder(_ value: AgentJSON?, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<AgentSidebarFolder> {
        guard let sidebar = host as? AgentSidebarHost, let id = value?.stringValue.flatMap({ state.handles.folders.id(for: $0) }),
              let folder = appSpaces(client).lazy.compactMap({ sidebar.sidebar(ofSpace: $0.id)?.folders.first { $0.id == id } }).first else {
            return .outcome(Self.appFolderNotFound(value))
        }
        return .value(folder)
    }

    /// A pinned tab of the grid of a Persona of the range.
    private func appFavorite(_ value: AgentJSON?, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<AgentSidebarFavorite> {
        guard let sidebar = host as? AgentSidebarHost, let id = value?.stringValue.flatMap({ state.handles.favorites.id(for: $0) }),
              let favorite = allowedPersonas(for: client).lazy.compactMap({ persona in sidebar.favorites(inPersona: persona.id).first { $0.id == id } }).first else {
            return .outcome(Self.appFavoriteNotFound(value))
        }
        return .value(favorite)
    }

    /// A name's first line, trimmed and cut to 60 characters.
    static func appName(_ value: AgentJSON?) -> String {
        let text = value?.stringValue ?? ""
        return String(text.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces).prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    static func personaNotReached(_ value: AgentJSON?) -> Outcome {
        error("personaNotFound", "No unique Persona named \u{201C}\(value?.stringValue ?? "")\u{201D} is in this session's reach. Call list_personas for the Personas.")
    }

    static func appSpaceNotFound(_ value: AgentJSON?) -> Outcome {
        error("spaceNotFound", "No space of the tab range has the handle \(value?.stringValue ?? ""). Call list_personas or list_spaces for the handles.")
    }

    static func appFolderNotFound(_ value: AgentJSON?) -> Outcome {
        error("folderNotFound", "No folder of the user's sidebar in a space of the tab range has the handle \(value?.stringValue ?? ""). Call list_sidebar for the handles.")
    }

    static func appFavoriteNotFound(_ value: AgentJSON?) -> Outcome {
        error("favoriteNotFound", "No pinned tab of the grid in the tab range has the handle \(value?.stringValue ?? ""). Call list_sidebar for the handles.")
    }
}
