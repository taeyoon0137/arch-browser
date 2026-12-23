// Sidebar tools (docs/agents.md, Tools ▸ Sidebar): agents read the user's own tabs and folders in the spaces they may use and organize them as the user does by hand.
// An outside client's first sidebar call asks once on a card. In an in-app session the mode alone decides: Read Only lists only, Ask Before Acting asks once on each change's card, and the other modes change without asking. An in-app session closes none of the user's tabs.
// A session reaches the spaces and favorites of its tab range: its Persona's, or every Persona's.
// Agent folders and their tabs, private tabs, favorites' tabs, and small windows' tabs stay out of these tools.
import AgentControl
import ARCHEngine
import Foundation

/// A folder of the user's sidebar.
public struct AgentSidebarFolder: Equatable, Sendable {
    public var id: UUID
    public var spaceID: UUID
    public var parentID: UUID?
    public var name: String
    public var isPinned: Bool

    public init(id: UUID, spaceID: UUID, parentID: UUID?, name: String, isPinned: Bool) {
        self.id = id
        self.spaceID = spaceID
        self.parentID = parentID
        self.name = name
        self.isPinned = isPinned
    }
}

/// A tab of the user's sidebar with its place.
public struct AgentSidebarTab: Equatable, Sendable {
    public var info: AgentTabInfo
    public var folderID: UUID?
    public var isPinned: Bool

    public init(info: AgentTabInfo, folderID: UUID?, isPinned: Bool) {
        self.info = info
        self.folderID = folderID
        self.isPinned = isPinned
    }
}

/// One space's sidebar: its folders in the sidebar's order and its tabs in sidebar order.
public struct AgentSidebarSpace: Equatable, Sendable {
    public var folders: [AgentSidebarFolder]
    public var tabs: [AgentSidebarTab]

    public init(folders: [AgentSidebarFolder], tabs: [AgentSidebarTab]) {
        self.folders = folders
        self.tabs = tabs
    }
}

/// A favorite of the user's, with its open tab if it has one.
public struct AgentSidebarFavorite: Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var url: URL
    public var tabID: UUID?

    public init(id: UUID, title: String, url: URL, tabID: UUID?) {
        self.id = id
        self.title = title
        self.url = url
        self.tabID = tabID
    }
}

/// Where a moved tab goes.
public enum AgentTabPlacement: Equatable, Sendable {
    /// Right before or after another tab, in that tab's space, list, and folder.
    case before(UUID), after(UUID)
    /// Last in a folder, in the folder's list.
    case inFolder(UUID)
    /// Last among a space's pinned or open tabs outside folders.
    case endOfList(spaceID: UUID, pinned: Bool)
}

/// The browser's side of the sidebar tools. Every method acts only on the user's own tabs and folders, as the user's drags and menu commands do.
@MainActor public protocol AgentSidebarHost: AnyObject {
    /// The space's folders and tabs, without agent folders, their tabs, and private tabs; nil when the space is gone.
    func sidebar(ofSpace spaceID: UUID) -> AgentSidebarSpace?
    func moveUserTab(_ tabID: UUID, to placement: AgentTabPlacement) -> Bool
    func setUserTabPinned(_ tabID: UUID, _ isPinned: Bool) -> Bool
    /// Makes a folder last in the space's pinned or open list, or last inside `parentID`, and returns it.
    func makeUserFolder(named name: String, inSpace spaceID: UUID, pinned: Bool, inside parentID: UUID?) -> UUID?
    func renameUserFolder(_ folderID: UUID, to name: String) -> Bool
    /// Moves a folder with everything it holds into another folder of its list, or to the top level of `spaceID`'s list when `parentID` is nil.
    func moveUserFolder(_ folderID: UUID, into parentID: UUID?, space spaceID: UUID?) -> Bool
    /// Deletes a folder as Delete Folder does.
    func deleteUserFolder(_ folderID: UUID) -> Bool
    /// Closes a tab as the user closes it, so it joins the closed list.
    func closeUserTab(_ tabID: UUID) -> Bool
    /// Makes a space last in the Persona's group and returns it.
    func makeUserSpace(named name: String, inPersona personaID: UUID) -> AgentSpaceInfo?
    func renameUserSpace(_ spaceID: UUID, to name: String) -> Bool
    /// Deletes a space as Delete Space does, moving what it holds to its neighbor; a Persona's last space stays.
    func deleteUserSpace(_ spaceID: UUID) -> Bool
    /// Shows the space in the front main window of its Persona, or the front main window.
    func showUserSpace(_ spaceID: UUID) -> Bool
    /// The Persona's favorites in grid order.
    func favorites(inPersona personaID: UUID) -> [AgentSidebarFavorite]
    /// Adds a sidebar tab to its Persona's favorites as Add to Favorites does.
    func addUserFavorite(tab tabID: UUID) -> UUID?
    /// Removes a favorite as Remove from Pinned Tabs does and returns whether it went within a few seconds; one whose page asks before leaving stays until the user answers.
    func removeUserFavorite(_ favoriteID: UUID) async -> Bool
    /// Moves a favorite to the place of another of its Persona's favorites.
    func moveUserFavorite(_ favoriteID: UUID, to targetID: UUID) -> Bool
    /// Identifies the exact closed tab before reopening, or nil when its ID cannot be retained.
    func lastClosedTabID(within spaceIDs: Set<UUID>) -> UUID?
    /// The page of the tab that `reopenLastClosedTab(within:)` would reopen, for the card that asks.
    func lastClosedPage(within spaceIDs: Set<UUID>) -> (title: String, url: URL?)?
    /// Reopens the most recently closed tab when it belongs to one of `spaceIDs`, and returns it.
    func reopenLastClosedTab(within spaceIDs: Set<UUID>) -> AgentTabInfo?
    /// Makes two to four tabs of one space its split view, left to right.
    func splitUserTabs(_ tabIDs: [UUID]) -> Bool
    /// Ends the space's split view.
    func endSplitView(inSpace spaceID: UUID) -> Bool
    /// Switches a tab to the other engine as the site settings' engine switch does.
    func switchUserTab(_ tabID: UUID, to engine: EngineKind) -> Bool
    /// Plays, pauses, mutes, or unmutes a tab's media, or toggles its picture in picture in the window that shows it. False when the engine refuses the mute or the page's video does not enter or leave picture in picture.
    func controlUserMedia(_ tabID: UUID, _ action: String) async -> Bool
    /// Sets the app's appearance: `system`, `light`, or `dark`, as View ▸ Appearance does.
    func setAppearance(_ value: String) -> Bool
}

public extension AgentSidebarHost {
    func lastClosedTabID(within spaceIDs: Set<UUID>) -> UUID? { nil }
    func lastClosedPage(within spaceIDs: Set<UUID>) -> (title: String, url: URL?)? { nil }
}

extension AgentToolHost {
    static let sidebarToolNames: Set<String> = ["list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab",
                                                "create_space", "rename_space", "delete_space", "show_space", "add_favorite", "remove_favorite", "move_favorite",
                                                "show_tab", "reopen_closed_tab", "split_view", "end_split_view", "set_tab_engine",
                                                "control_media", "set_appearance"]

    /// Runs a sidebar tool after an outside client's one card. In an in-app session the mode alone decides each change: Read Only refuses it, Ask Before Acting asks once on its card, and Act in Agent Tabs and Always Allow run it, closing one of the user's tabs as close_tab does. A session closes only a user's tab its tab range reaches.
    func sidebarTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        guard let sidebar = host as? AgentSidebarHost else { return Self.notAvailable("This build of Arch cannot reach the sidebar.") }
        if let scope = client.runScope {
            let spaces = allowedSpaces(for: client)
            if name == "reopen_closed_tab" {
                guard let id = sidebar.lastClosedTabID(within: Set(spaces.map(\.id))), scope.contains(id, host: host) else {
                    return Outcome(result: Self.refusal(.p17, "The last closed tab is outside this run, or the host cannot identify it before reopening it."))
                }
            }
            if ["delete_space", "end_split_view"].contains(name),
               let id = arguments["space"]?.stringValue.flatMap({ state.handles.spaces.id(for: $0) }),
               let contents = sidebar.sidebar(ofSpace: id), contents.tabs.contains(where: { !scope.contains($0.info, host: host) }) {
                return Outcome(result: Self.refusal(.p17, "This operation would change tabs outside the run."))
            }
            if ["delete_folder", "move_folder"].contains(name),
               let id = arguments["folder"]?.stringValue.flatMap({ state.handles.folders.id(for: $0) }) {
                for space in spaces {
                    guard let contents = sidebar.sidebar(ofSpace: space.id), contents.folders.contains(where: { $0.id == id }) else { continue }
                    var folderIDs: Set<UUID> = [id]
                    while true {
                        let children = Set(contents.folders.filter { $0.parentID.map(folderIDs.contains) ?? false }.map(\.id))
                        let before = folderIDs.count
                        folderIDs.formUnion(children)
                        if folderIDs.count == before { break }
                    }
                    if contents.tabs.contains(where: { $0.folderID.map(folderIDs.contains) == true && !scope.contains($0.info, host: host) }) {
                        return Outcome(result: Self.refusal(.p17, "This folder contains tabs outside the run."))
                    }
                }
            }
        }
        let changes = AgentToolCatalog.tool(named: name).map { AgentPolicy.readOnlyRefuses($0) } ?? true
        if changes, client.level == .readOnly, client.pluginLevel == nil {
            return Outcome(result: AgentPolicy.readOnlyRefusal)
        }
        if let level = client.pluginLevel, level != .actInAllTabs {
            return Outcome(result: AgentToolResult(status: .refused, code: "notGranted", text: "This plugin's grant does not cover the user's sidebar. It needs Act in All Tabs."))
        }
        var resolved = arguments
        if name == "create_space" {
            guard case .value(let persona) = appPersona(arguments["persona"], client, required: false) else {
                return Self.personaNotReached(arguments["persona"])
            }
            resolved["persona"] = .string(persona.id.uuidString)
        }
        if let refusal = await approveSidebar(client, state: state, box: box) { return refusal }
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        let spaces = allowedSpaces(for: client)
        var decision: AgentActivityEntry.Decision?
        if name == "close_sidebar_tab", client.session != nil, let tab = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state),
           !sessionUserTabs(client).contains(where: { $0.id == tab.info.id }) {
            return Outcome(result: Self.refusal(.p17, "This tab is outside the session's tab range, so the session does not close it.", handle: arguments["tab"]?.stringValue ?? ""))
        }
        if changes, client.session != nil, client.level == .askBeforeActing {
            let value = arguments["tab"]
            switch name {
            case "move_tab", "add_favorite":
                guard userTab(value, spaces: spaces, sidebar: sidebar, state: state) != nil ||
                      ownAgentTab(value, client, spaces: spaces, state: state) != nil else { return Self.sidebarTabNotFound(value) }
            case "show_tab", "set_tab_engine", "control_media":
                if userTab(value, spaces: spaces, sidebar: sidebar, state: state) == nil {
                    guard name == "control_media", let handle = value?.stringValue, let id = state.handles.tabs.id(for: handle),
                          let tab = host.tabs(withIDs: [id]).first, tab.agentOwnerID == client.id, isInScope(tab, client) else { return Self.sidebarTabNotFound(value) }
                }
            case "split_view":
                guard case .array(let values)? = arguments["tabs"], (2...4).contains(values.count) else { return Self.error("invalidArguments", "split_view needs two to four tab handles.") }
                for item in values where userTab(item, spaces: spaces, sidebar: sidebar, state: state) == nil { return Self.sidebarTabNotFound(item) }
            case "move_favorite", "remove_favorite":
                for key in name == "move_favorite" ? ["favorite", "to"] : ["favorite"] {
                    guard let handle = arguments[key]?.stringValue, let id = state.handles.favorites.id(for: handle),
                          allowedPersonas(for: client).contains(where: { sidebar.favorites(inPersona: $0.id).contains { $0.id == id } }) else {
                        return Self.error("favoriteNotFound", "No favorite has the handle \(arguments[key]?.stringValue ?? ""). Call list_sidebar for the handles.")
                    }
                }
            default: break
            }
        }
        if changes, client.session != nil, client.level == .askBeforeActing,
           let step = sidebarStep(name, resolved, spaces: spaces, sidebar: sidebar, state: state) {
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .reply("")], action: step.sentence,
                                     connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = step.shown
            card.details = sidebarDetails(name, resolved, client, spaces: spaces, sidebar: sidebar, state: state)
            card.modeDecides = AgentModeVerdict.standard
            box.approvalID = card.id
            let spaceIDs = Set(spaces.map(\.id))
            let closedID = sidebar.lastClosedTabID(within: spaceIDs), closedURL = sidebar.lastClosedPage(within: spaceIDs)?.url
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: "", client: client) { return ended }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            // The card named the tab it reopens.
            if name == "reopen_closed_tab", sidebar.lastClosedTabID(within: spaceIDs) != closedID || sidebar.lastClosedPage(within: spaceIDs)?.url != closedURL {
                return Self.error("stale", "The most recently closed tab changed while waiting for approval.")
            }
            decision = approvalDecision(card)
        }
        var outcome = await runSidebarTool(name, resolved, client, spaces: allowedSpaces(for: client), sidebar: sidebar, state: state)
        if let decision { outcome.decision = decision }
        return outcome
    }

    /// The step an in-app session's sidebar change asks about in Ask Before Acting, in English and as the card shows it; nil when its target does not resolve, so the call answers its error without a card.
    private func sidebarStep(_ name: String, _ arguments: [String: AgentJSON], spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> (sentence: String, shown: String)? {
        func space() -> AgentSpaceInfo? {
            arguments["space"]?.stringValue.flatMap { state.handles.spaces.id(for: $0) }.flatMap { id in spaces.first { $0.id == id } }
        }
        let given = Self.folderName(arguments["name"])
        switch name {
        case "move_tab": return ("Move a tab in your sidebar", localized("Move a tab in your sidebar"))
        case "create_folder": return ("Make the folder \u{201C}\(given)\u{201D}", localized("Make the folder \u{201C}\(given)\u{201D}"))
        case "rename_folder":
            guard let folder = folder(arguments["folder"], spaces: spaces, sidebar: sidebar, state: state) else { return nil }
            return ("Rename the folder \u{201C}\(folder.name)\u{201D} to \u{201C}\(given)\u{201D}", localized("Rename the folder \u{201C}\(folder.name)\u{201D} to \u{201C}\(given)\u{201D}"))
        case "move_folder":
            guard let folder = folder(arguments["folder"], spaces: spaces, sidebar: sidebar, state: state) else { return nil }
            return ("Move the folder \u{201C}\(folder.name)\u{201D}", localized("Move the folder \u{201C}\(folder.name)\u{201D}"))
        case "delete_folder":
            guard let folder = folder(arguments["folder"], spaces: spaces, sidebar: sidebar, state: state) else { return nil }
            return ("Delete the folder \u{201C}\(folder.name)\u{201D}", localized("Delete the folder \u{201C}\(folder.name)\u{201D}"))
        case "create_space":
            let persona = arguments["persona"]?.stringValue.flatMap(UUID.init(uuidString:)).flatMap { id in host.personas.first { $0.id == id } }
            let place = persona.map { "\($0.name) / \(given)" } ?? given
            return ("Make the space \u{201C}\(given)\u{201D}", localized("Make the space \u{201C}\(place)\u{201D}"))
        case "rename_space":
            guard let target = space() else { return nil }
            return ("Rename the space \u{201C}\(target.name)\u{201D} to \u{201C}\(given)\u{201D}", localized("Rename the space \u{201C}\(placeName(of: target))\u{201D} to \u{201C}\(given)\u{201D}"))
        case "delete_space":
            guard let target = space() else { return nil }
            return ("Delete the space \u{201C}\(target.name)\u{201D}", localized("Delete the space \u{201C}\(placeName(of: target))\u{201D}"))
        case "show_space":
            guard let target = space() else { return nil }
            return ("Show the space \u{201C}\(target.name)\u{201D}", localized("Show the space \u{201C}\(placeName(of: target))\u{201D}"))
        case "end_split_view":
            guard let target = space() else { return nil }
            return ("End the split view of \u{201C}\(target.name)\u{201D}", localized("End the split view of \u{201C}\(placeName(of: target))\u{201D}"))
        case "close_sidebar_tab":
            guard let tab = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state) else { return nil }
            let name = Self.pageName(tab.info.title, url: tab.info.url)
            return ("Close \(arguments["tab"]?.stringValue ?? ""): \(name)", localized("Close the tab \u{201C}\(Self.shownPageName(tab.info.title, url: tab.info.url))\u{201D}"))
        case "add_favorite": return ("Add a tab to your pinned tabs", localized("Add a tab to your pinned tabs"))
        case "remove_favorite": return ("Remove a pinned tab", localized("Remove a pinned tab"))
        case "move_favorite": return ("Move a pinned tab", localized("Move a pinned tab"))
        case "show_tab": return ("Show a tab in the front window", localized("Show a tab in the front window"))
        case "reopen_closed_tab": return ("Reopen the most recently closed tab", localized("Reopen the most recently closed tab"))
        case "split_view": return ("Show tabs side by side in a split view", localized("Show tabs side by side in a split view"))
        case "set_tab_engine": return ("Switch a tab's engine", localized("Switch a tab's engine"))
        case "control_media": return ("Control a tab's media", localized("Control a tab's media"))
        case "set_appearance": return ("Change Arch's appearance", localized("Change Arch's appearance"))
        default: return ("Change your sidebar", localized("Change your sidebar"))
        }
    }

    /// What a sidebar change's sentence leaves out: its tabs and pinned tabs by name, where they go, the space of a folder, and the engine, media action, or appearance it sets.
    private func sidebarDetails(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> [AgentCardDetail] {
        func info(_ value: AgentJSON?) -> AgentTabInfo? {
            value?.stringValue.flatMap { state.handles.tabs.id(for: $0) }.flatMap { host.tabs(withIDs: [$0]).first }
        }
        func favorite(_ value: AgentJSON?) -> AgentCardDetail? {
            guard let id = value?.stringValue.flatMap({ state.handles.favorites.id(for: $0) }) else { return nil }
            return allowedPersonas(for: client).lazy.compactMap { persona in sidebar.favorites(inPersona: persona.id).first { $0.id == id } }.first
                .flatMap { .tab(title: Self.shownPageName($0.title, url: $0.url), url: $0.url) }
        }
        func place(_ id: UUID?) -> String? { spaces.first { $0.id == id }.map(placeName(of:)) }
        let space = place(arguments["space"]?.stringValue.flatMap { state.handles.spaces.id(for: $0) })
        let folder = folder(arguments["folder"], spaces: spaces, sidebar: sidebar, state: state)
        /// Next to a tab, or into a folder, a space, or one of its lists.
        func destination(folder: AgentSidebarFolder?) -> String? {
            if let neighbor = AgentCardText.tabName(info(arguments["before"] ?? arguments["after"])) { return localized("Next to \(neighbor)") }
            let list = Self.flag(arguments["pinned"]).map { $0 ? localized("Favorite Tabs") : localized("Open Tabs") }
            return [folder.map { "\u{201C}\($0.name)\u{201D}" }, space, list].compactMap { $0 }.joined(separator: ", ")
        }
        let tab = AgentCardDetail.tab(info(arguments["tab"]))
        let details: [AgentCardDetail?] = switch name {
        case "move_tab": [tab, .destination(destination(folder: folder))]
        case "add_favorite", "show_tab": [tab]
        case "set_tab_engine": [tab, .engine(arguments["engine"]?.stringValue == "webkit" ? .webKit : .chromium)]
        case "control_media": [tab, Self.mediaAction(arguments["action"]?.stringValue)]
        case "split_view":
            if case .array(let tabs)? = arguments["tabs"] { tabs.map { .tab(info($0)) } } else { [] }
        case "reopen_closed_tab": [sidebar.lastClosedPage(within: Set(spaces.map(\.id))).flatMap { .tab(title: Self.shownPageName($0.title, url: $0.url), url: $0.url) }]
        case "remove_favorite": [favorite(arguments["favorite"])]
        case "move_favorite":
            [favorite(arguments["favorite"]), .destination((favorite(arguments["to"])?.value).flatMap(AgentCardText.quotedTitle).map { localized("Next to \($0)") })]
        case "create_folder": [.space(space ?? place(self.folder(arguments["inside"], spaces: spaces, sidebar: sidebar, state: state)?.spaceID))]
        case "rename_folder", "delete_folder": [.space(place(folder?.spaceID))]
        case "move_folder": [.space(place(folder?.spaceID)), .destination(destination(folder: self.folder(arguments["into"], spaces: spaces, sidebar: sidebar, state: state)))]
        case "set_appearance": [.newValue(Self.shownAppearance(arguments["appearance"]?.stringValue))]
        default: []
        }
        return details.compactMap { $0 }
    }

    /// What `control_media` does, with the symbol of its button in a player.
    private static func mediaAction(_ action: String?) -> AgentCardDetail? {
        let shown: (title: String, symbol: String)? = switch action {
        case "play": (localized("Play"), "play.fill")
        case "pause": (localized("Pause"), "pause.fill")
        case "mute": (localized("Mute"), "speaker.slash.fill")
        case "unmute": (localized("Unmute"), "speaker.wave.2.fill")
        case "picture_in_picture": (localized("Picture in Picture"), "pip.enter")
        default: nil
        }
        return shown.map { AgentCardDetail(localized("Action"), $0.title, icon: .symbol($0.symbol)) }
    }

    private static func shownAppearance(_ appearance: String?) -> String? {
        switch appearance {
        case "system": localized("System")
        case "light": localized("Light")
        case "dark": localized("Dark")
        default: nil
        }
    }

    private func runSidebarTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) async -> Outcome {
        switch name {
        case "list_sidebar": return listSidebar(arguments, client, spaces: spaces, sidebar: sidebar, state: state)
        case "move_tab": return moveTab(arguments, client, spaces: spaces, sidebar: sidebar, state: state)
        case "create_folder": return createFolder(arguments, spaces: spaces, sidebar: sidebar, state: state)
        case "rename_folder":
            guard let folder = folder(arguments["folder"], spaces: spaces, sidebar: sidebar, state: state) else { return Self.folderNotFound(arguments["folder"]) }
            let given = Self.folderName(arguments["name"])
            guard !given.isEmpty else { return Self.error("invalidArguments", "rename_folder needs a name that is not empty.") }
            guard sidebar.renameUserFolder(folder.id, to: given) else { return Self.error("notChanged", "Arch could not rename the folder.") }
            return Self.changed("Renamed the folder to \u{201C}\(given)\u{201D}.")
        case "move_folder": return moveFolder(arguments, spaces: spaces, sidebar: sidebar, state: state)
        case "delete_folder":
            guard let folder = folder(arguments["folder"], spaces: spaces, sidebar: sidebar, state: state) else { return Self.folderNotFound(arguments["folder"]) }
            guard sidebar.deleteUserFolder(folder.id) else { return Self.error("notChanged", "Arch could not delete the folder.") }
            return Self.changed("Deleted the folder \u{201C}\(folder.name)\u{201D} as Delete Folder does.")
        case "close_sidebar_tab":
            guard let tab = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state) else { return Self.sidebarTabNotFound(arguments["tab"]) }
            guard sidebar.closeUserTab(tab.info.id) else { return Self.error("notChanged", "Arch could not close the tab.") }
            if tab.isPinned { return Self.changed("The pinned tab unloaded its page and keeps its place, as when the user closes it. Unpin it with move_tab first to remove it.") }
            return Self.changed("Closed the tab. The user can reopen it from the closed tabs.")
        default: return await browserTool(name, arguments, client, spaces: spaces, sidebar: sidebar, state: state)
        }
    }

    /// Spaces, favorites, and tab commands after the same card.
    private func browserTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) async -> Outcome {
        func space(_ key: String = "space") -> AgentSpaceInfo? {
            arguments[key]?.stringValue.flatMap { state.handles.spaces.id(for: $0) }.flatMap { id in spaces.first { $0.id == id } }
        }
        func spaceNotFound() -> Outcome { Self.error("spaceNotFound", "No allowed space has the handle \(arguments["space"]?.stringValue ?? ""). Call list_spaces for the handles.") }
        func favorite() -> AgentSidebarFavorite? {
            guard let id = arguments["favorite"]?.stringValue.flatMap({ state.handles.favorites.id(for: $0) }) else { return nil }
            return allowedPersonas(for: client).lazy.compactMap { persona in sidebar.favorites(inPersona: persona.id).first { $0.id == id } }.first
        }
        func favoriteNotFound() -> Outcome { Self.error("favoriteNotFound", "No favorite has the handle \(arguments["favorite"]?.stringValue ?? ""). Call list_sidebar for the handles.") }
        switch name {
        case "create_space":
            guard client.grantScope?.spaceIDs == nil else { return Outcome(result: AgentToolResult(status: .refused, code: "notGranted", text: "This grant covers chosen spaces only, so it does not make spaces.")) }
            let given = Self.folderName(arguments["name"])
            guard !given.isEmpty else { return Self.error("invalidArguments", "create_space needs a name that is not empty.") }
            // The space goes in the Persona the agent names among those its range reaches, or in the session's own.
            guard case .value(let persona) = appPersona(arguments["persona"], client, required: false) else {
                return Self.personaNotReached(arguments["persona"])
            }
            guard let made = sidebar.makeUserSpace(named: given, inPersona: persona.id) else { return Self.error("notChanged", "Arch could not make the space.") }
            let handle = state.handles.spaces.handle(for: made.id)
            return Outcome(result: AgentToolResult(status: .ok, text: "Made the space \(handle) \u{201C}\(made.name)\u{201D}.", structured: ["space": .string(handle)]))
        case "rename_space":
            guard let target = space() else { return spaceNotFound() }
            let given = Self.folderName(arguments["name"])
            guard !given.isEmpty, sidebar.renameUserSpace(target.id, to: given) else { return Self.error("notChanged", "Arch could not rename the space.") }
            return Self.changed("Renamed the space to \u{201C}\(given)\u{201D}.")
        case "delete_space":
            guard let target = space() else { return spaceNotFound() }
            guard sidebar.deleteUserSpace(target.id) else { return Self.error("notChanged", "Arch keeps a Persona's last space, so it did not delete this one.") }
            return Self.changed("Deleted the space \u{201C}\(target.name)\u{201D}. Its tabs and folders moved to the space next to it.")
        case "show_space":
            guard let target = space() else { return spaceNotFound() }
            guard sidebar.showUserSpace(target.id) else { return Self.error("notChanged", "No window could show the space.") }
            return Self.changed("The window shows \u{201C}\(target.name)\u{201D}.")
        case "add_favorite":
            guard let tab = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state) ?? ownAgentTab(arguments["tab"], client, spaces: spaces, state: state) else { return Self.sidebarTabNotFound(arguments["tab"]) }
            guard let id = sidebar.addUserFavorite(tab: tab.info.id) else { return Self.error("notChanged", "Arch could not add the tab to the favorites.") }
            let handle = state.handles.favorites.handle(for: id)
            let text = tab.info.agentOwnerID != nil
                ? "Added a copy to the favorites as \(handle). The original tab stays in its space."
                : "Added the tab to the favorites as \(handle). The tab left its space's list."
            return Outcome(result: AgentToolResult(status: .ok, text: text, structured: ["favorite": .string(handle)]))
        case "remove_favorite":
            guard let target = favorite() else { return favoriteNotFound() }
            guard await sidebar.removeUserFavorite(target.id) else { return Self.error("notChanged", "The favorite stays: its page asks before leaving, and the user answers it in the tab.") }
            return Self.changed("Removed the favorite \u{201C}\(Self.oneLine(target.title))\u{201D}.")
        case "move_favorite":
            guard let target = favorite() else { return favoriteNotFound() }
            guard let otherID = arguments["to"]?.stringValue.flatMap({ state.handles.favorites.id(for: $0) }), otherID != target.id,
                  sidebar.moveUserFavorite(target.id, to: otherID) else { return Self.error("notChanged", "Arch could not move the favorite there.") }
            return Self.changed("Moved the favorite.")
        case "show_tab":
            guard let tab = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state) else { return Self.sidebarTabNotFound(arguments["tab"]) }
            host.showTab(tab.info.id)
            return Self.changed("The front window shows the tab.")
        case "reopen_closed_tab":
            guard let tab = sidebar.reopenLastClosedTab(within: Set(spaces.map(\.id))) else {
                return Self.error("notChanged", "The most recently closed tab is not in a space this session may use, or no tab was closed.")
            }
            client.runScope?.opened(tab)
            let handle = state.handles.tabs.handle(for: tab.id)
            return Outcome(result: AgentToolResult(status: .ok, text: "Reopened the tab as \(handle).", structured: ["tab": .string(handle)]))
        case "split_view":
            guard case .array(let values)? = arguments["tabs"], (2...4).contains(values.count) else { return Self.error("invalidArguments", "split_view needs two to four tab handles.") }
            var ids: [UUID] = []
            for value in values {
                guard let tab = userTab(value, spaces: spaces, sidebar: sidebar, state: state) else { return Self.sidebarTabNotFound(value) }
                ids.append(tab.info.id)
            }
            guard sidebar.splitUserTabs(ids) else { return Self.error("notChanged", "The tabs must be different tabs of one space.") }
            host.showTab(ids[0])
            return Self.changed("The tabs share the page area in a split view, which the front window now shows.")
        case "end_split_view":
            guard let target = space() else { return spaceNotFound() }
            guard sidebar.endSplitView(inSpace: target.id) else { return Self.error("notChanged", "The space has no split view.") }
            return Self.changed("Ended the split view.")
        case "set_tab_engine":
            guard let tab = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state) else { return Self.sidebarTabNotFound(arguments["tab"]) }
            let engine: EngineKind = arguments["engine"]?.stringValue == "webkit" ? .webKit : .chromium
            guard sidebar.switchUserTab(tab.info.id, to: engine) else { return Self.error("notChanged", "Arch could not switch the tab's engine.") }
            return Self.changed("The tab loads its page in \(engine == .webKit ? "WebKit" : "Chromium").")
        case "control_media":
            // The user's tab, or one of the client's own agent tabs, whose media may wait for a gesture the agent gives this way.
            let ownTab = arguments["tab"]?.stringValue.flatMap { state.handles.tabs.id(for: $0) }.flatMap { host.tabs(withIDs: [$0]).first }
                .flatMap { $0.agentOwnerID == client.id && isInScope($0, client) ? $0 : nil }
            guard let tabID = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state)?.info.id ?? ownTab?.id else { return Self.sidebarTabNotFound(arguments["tab"]) }
            let action = arguments["action"]?.stringValue ?? ""
            guard await sidebar.controlUserMedia(tabID, action) else { return Self.error("notChanged", "The tab's media did not take \(action).") }
            return Self.changed("The tab's media took \(action).")
        case "set_appearance":
            let value = arguments["appearance"]?.stringValue ?? ""
            guard sidebar.setAppearance(value) else { return Self.error("invalidArguments", "appearance must be system, light, or dark.") }
            return Self.changed("Arch's appearance is \(value).")
        default: return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
    }

    /// The one card of an outside client's grant or session in Ask Before Acting before its first sidebar call; its level decides as for any step: Read Only reads the sidebar, whose changes its level refuses, and Act in Agent Tabs and Always Allow use it without asking. A session the user started in Arch asks nothing, since the user's request is the consent, and a plugin's grant with Act in All Tabs already covers the sidebar.
    private func approveSidebar(_ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome? {
        if state.handles.organizesSidebar || client.pluginLevel != nil || (client.kind == .inApp && !client.isOutsideClient) || client.level != .askBeforeActing { return nil }
        let names = allowedSpaces(for: client).map(placeName(of:))
        let place = names.isEmpty ? "your spaces" : names.joined(separator: ", ")
        let action = client.level == .readOnly
            ? "See the tabs, folders, and pinned tabs of your sidebar in \(place)"
            : "See and organize your tabs, folders, spaces, and pinned tabs in \(place)"
        var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .organizeSidebar, isSensitive: false,
                                 offers: [.allowForSession, .deny, .reply("")], action: action, connectionID: connectionID,
                                 createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.displayAction = AgentCardText.sidebar(readOnly: client.level == .readOnly, spaces: names)
        // Act in Agent Tabs and Always Allow use the sidebar without this card. Read Only refuses the waiting call, whose change the card would otherwise let through; a later call that only lists runs.
        card.modeDecides = AgentModeVerdict.standard
        box.approvalID = card.id
        let answer = await request(card, for: client)
        if answer.allows {
            state.handles.organizesSidebar = true
            return nil
        }
        return answerOutcome(answer, card: card, handle: "", client: client)
    }

    private func listSidebar(_ arguments: [String: AgentJSON], _ client: AgentToolClient, spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> Outcome {
        var chosen = spaces
        if let handle = arguments["space"]?.stringValue {
            guard let id = state.handles.spaces.id(for: handle), let space = spaces.first(where: { $0.id == id }) else { return Self.error("spaceNotFound", "No allowed space has the handle \(handle).") }
            chosen = [space]
        }
        var lines: [String] = []
        // The block's tags come once, around the whole list.
        let tags = AgentUntrusted.wrap("", url: nil).utf8.count
        var remaining = AgentLimits.resultTextBytes - Self.resultRoom - 100 - tags
        var omitted = 0
        @discardableResult func append(_ line: String) -> Bool {
            remaining -= AgentUntrusted.wrap(line, url: nil).utf8.count - tags + 1
            guard remaining >= 0 else { omitted += 1; return false }
            lines.append(line)
            return true
        }
        var structured: [AgentJSON] = []
        let inRange = client.session != nil ? Set(sessionUserTabs(client).map(\.id)) : []
        let personas = allowedPersonas(for: client)
        for space in chosen {
            guard let content = sidebar.sidebar(ofSpace: space.id) else { continue }
            let spaceHandle = state.handles.spaces.handle(for: space.id)
            let persona = personas.count > 1 ? personas.first { persona in host.spaces(in: persona.id).contains { $0.id == space.id } }?.name : nil
            let included = append("Space \(spaceHandle) \u{201C}\(persona.map { "\($0) / " } ?? "")\(space.name)\u{201D}")
            var folders: [AgentJSON] = []
            var tabs: [AgentJSON] = []
            for pinned in [true, false] {
                append(pinned ? "  Pinned:" : "  Open:")
                func walk(_ parent: UUID?, depth: Int) {
                    let indent = String(repeating: "  ", count: depth + 2)
                    for folder in content.folders where folder.parentID == parent && folder.isPinned == pinned {
                        let handle = state.handles.folders.handle(for: folder.id)
                        if append("\(indent)folder \(handle) \u{201C}\(Self.oneLine(folder.name))\u{201D}") {
                            folders.append(["handle": .string(handle), "name": .string(folder.name), "pinned": .bool(pinned),
                                            "parent": folder.parentID.map { .string(state.handles.folders.handle(for: $0)) } ?? .null, "space": .string(spaceHandle)])
                        }
                        walk(folder.id, depth: depth + 1)
                    }
                    for tab in content.tabs where tab.folderID == parent && tab.isPinned == pinned && (client.runScope?.contains(tab.info, host: host) ?? true) {
                        let handle = state.handles.tabs.handle(for: tab.info.id)
                        // A session reads a listed tab of its range without sharing, as list_tabs with scope all lets it.
                        if inRange.contains(tab.info.id) { state.handles.listedUserTabIDs.insert(tab.info.id) }
                        let title = Self.oneLine(Self.shownPageName(tab.info.title, url: tab.info.url))
                        let address = tab.info.url.map { AgentAddress.reduced($0).absoluteString } ?? ""
                        guard append("\(indent)tab \(handle) \u{201C}\(title)\u{201D} \(address)") else { continue }
                        tabs.append(["handle": .string(handle), "title": .string(title), "url": .string(address), "pinned": .bool(pinned),
                                     "folder": tab.folderID.map { .string(state.handles.folders.handle(for: $0)) } ?? .null, "space": .string(spaceHandle)])
                    }
                }
                walk(nil, depth: 0)
            }
            if included { structured.append(["handle": .string(spaceHandle), "name": .string(space.name), "folders": .array(folders), "tabs": .array(tabs)]) }
        }
        var favorites: [AgentJSON] = []
        for persona in personas {
            let items = sidebar.favorites(inPersona: persona.id).filter { item in
                guard let scope = client.runScope else { return true }
                return item.tabID.map { scope.contains($0, host: host) } ?? false
            }
            guard !items.isEmpty else { continue }
            append("Favorites of \(persona.name):")
            for item in items {
                let handle = state.handles.favorites.handle(for: item.id)
                let title = Self.oneLine(Self.shownPageName(item.title, url: item.url))
                let address = AgentAddress.reduced(item.url).absoluteString
                guard append("  favorite \(handle) \u{201C}\(title)\u{201D} \(address)") else { continue }
                favorites.append(["handle": .string(handle), "title": .string(title), "url": .string(address)])
            }
        }
        var result: [String: AgentJSON] = ["spaces": .array(structured), "favorites": .array(favorites)]
        if omitted > 0 {
            lines.append("\(omitted) sidebar lines left out to keep the result within its limit.")
            result["limits"] = ["resultTextBytes": .number(Double(AgentLimits.resultTextBytes)), "leftOut": .number(Double(omitted))]
        }
        return Outcome(result: AgentToolResult(status: .ok, text: AgentUntrusted.wrap(lines.joined(separator: "\n"), url: nil), structured: .object(result)))
    }

    private func moveTab(_ arguments: [String: AgentJSON], _ client: AgentToolClient, spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> Outcome {
        guard let tab = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state) ?? ownAgentTab(arguments["tab"], client, spaces: spaces, state: state) else { return Self.sidebarTabNotFound(arguments["tab"]) }
        let given = ["before", "after", "folder", "space", "pinned"].filter { arguments[$0] != nil }
        let placements = given.filter { ["before", "after", "folder"].contains($0) }
        guard placements.count <= 1 else { return Self.error("invalidArguments", "move_tab takes one of before, after, or folder.") }
        if let neighbor = arguments["before"] ?? arguments["after"] {
            guard let other = userTab(neighbor, spaces: spaces, sidebar: sidebar, state: state), other.info.id != tab.info.id else { return Self.sidebarTabNotFound(neighbor) }
            let placement: AgentTabPlacement = arguments["before"] != nil ? .before(other.info.id) : .after(other.info.id)
            guard sidebar.moveUserTab(tab.info.id, to: placement) else { return Self.error("notChanged", "Arch could not move the tab there.") }
            return Self.changed("Moved the tab next to the other tab.")
        }
        if let folderArgument = arguments["folder"] {
            guard let folder = folder(folderArgument, spaces: spaces, sidebar: sidebar, state: state) else { return Self.folderNotFound(folderArgument) }
            guard sidebar.moveUserTab(tab.info.id, to: .inFolder(folder.id)) else { return Self.error("notChanged", "Arch could not move the tab into the folder.") }
            return Self.changed("Moved the tab into \u{201C}\(folder.name)\u{201D}.")
        }
        guard !given.isEmpty else { return Self.error("invalidArguments", "move_tab needs before, after, folder, space, or pinned.") }
        var spaceID = tab.info.spaceID
        if let handle = arguments["space"]?.stringValue {
            guard let id = state.handles.spaces.id(for: handle), spaces.contains(where: { $0.id == id }) else { return Self.error("spaceNotFound", "No allowed space has the handle \(handle).") }
            spaceID = id
        }
        guard let spaceID else { return Self.error("notChanged", "This tab belongs to no space.") }
        let pinned = Self.flag(arguments["pinned"]) ?? tab.isPinned
        if pinned != tab.isPinned, spaceID == tab.info.spaceID, arguments["space"] == nil {
            guard sidebar.setUserTabPinned(tab.info.id, pinned) else { return Self.error("notChanged", "Arch could not change whether the tab is pinned.") }
            return Self.changed(pinned ? "Pinned the tab." : "Unpinned the tab.")
        }
        guard sidebar.moveUserTab(tab.info.id, to: .endOfList(spaceID: spaceID, pinned: pinned)) else { return Self.error("notChanged", "Arch could not move the tab there.") }
        return Self.changed("Moved the tab to the end of the space's \(pinned ? "pinned" : "open") tabs.")
    }

    private func createFolder(_ arguments: [String: AgentJSON], spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> Outcome {
        let name = Self.folderName(arguments["name"])
        guard !name.isEmpty else { return Self.error("invalidArguments", "create_folder needs a name that is not empty.") }
        var parent: AgentSidebarFolder?
        if let inside = arguments["inside"] {
            guard let found = folder(inside, spaces: spaces, sidebar: sidebar, state: state) else { return Self.folderNotFound(inside) }
            parent = found
        }
        let spaceID: UUID
        if let parent {
            spaceID = parent.spaceID
        } else if let handle = arguments["space"]?.stringValue {
            guard let id = state.handles.spaces.id(for: handle), spaces.contains(where: { $0.id == id }) else { return Self.error("spaceNotFound", "No allowed space has the handle \(handle).") }
            spaceID = id
        } else {
            return Self.error("invalidArguments", "create_folder needs space or inside.")
        }
        let pinned = parent?.isPinned ?? (Self.flag(arguments["pinned"]) ?? true)
        guard let id = sidebar.makeUserFolder(named: name, inSpace: spaceID, pinned: pinned, inside: parent?.id) else {
            return Self.error("notChanged", "Arch could not make the folder there. Folders nest at most four levels.")
        }
        let handle = state.handles.folders.handle(for: id)
        return Outcome(result: AgentToolResult(status: .ok, text: "Made the folder \(handle) \u{201C}\(name)\u{201D}.", structured: ["folder": .string(handle)]))
    }

    private func moveFolder(_ arguments: [String: AgentJSON], spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> Outcome {
        guard let moved = folder(arguments["folder"], spaces: spaces, sidebar: sidebar, state: state) else { return Self.folderNotFound(arguments["folder"]) }
        var parentID: UUID?
        if let into = arguments["into"] {
            guard let parent = folder(into, spaces: spaces, sidebar: sidebar, state: state), parent.id != moved.id else { return Self.folderNotFound(into) }
            parentID = parent.id
        }
        var spaceID: UUID?
        if let handle = arguments["space"]?.stringValue {
            guard let id = state.handles.spaces.id(for: handle), spaces.contains(where: { $0.id == id }) else { return Self.error("spaceNotFound", "No allowed space has the handle \(handle).") }
            spaceID = id
        }
        guard parentID != nil || spaceID != nil || Self.flag(arguments["top"]) == true else { return Self.error("invalidArguments", "move_folder needs into, space, or top.") }
        guard sidebar.moveUserFolder(moved.id, into: parentID, space: spaceID) else { return Self.error("notChanged", "Arch could not move the folder there. Folders nest at most four levels and stay in their list.") }
        return Self.changed("Moved the folder \u{201C}\(moved.name)\u{201D}.")
    }

    /// The user's tab a handle names, in an allowed space.
    private func userTab(_ value: AgentJSON?, spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> AgentSidebarTab? {
        guard let handle = value?.stringValue, let id = state.handles.tabs.id(for: handle) else { return nil }
        return spaces.lazy.compactMap { sidebar.sidebar(ofSpace: $0.id)?.tabs.first { $0.info.id == id } }.first
    }

    /// One of the client's own agent tabs in an allowed space, which a move out of its agent folder gives to the user, as Keep Tabs does.
    private func ownAgentTab(_ value: AgentJSON?, _ client: AgentToolClient, spaces: [AgentSpaceInfo], state: AgentGrantState) -> AgentSidebarTab? {
        guard let handle = value?.stringValue, let id = state.handles.tabs.id(for: handle),
              let info = host.tabs(withIDs: [id]).first, info.agentOwnerID == client.id, !info.isPrivate,
              let spaceID = info.spaceID, spaces.contains(where: { $0.id == spaceID }) else { return nil }
        return AgentSidebarTab(info: info, folderID: nil, isPinned: false)
    }

    /// The user's folder a handle names, in an allowed space.
    private func folder(_ value: AgentJSON?, spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> AgentSidebarFolder? {
        guard let handle = value?.stringValue, let id = state.handles.folders.id(for: handle) else { return nil }
        return spaces.lazy.compactMap { sidebar.sidebar(ofSpace: $0.id)?.folders.first { $0.id == id } }.first
    }

    private static func folderName(_ value: AgentJSON?) -> String {
        let text = value?.stringValue ?? ""
        return String(text.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces).prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    private static func flag(_ value: AgentJSON?) -> Bool? {
        switch value {
        case .bool(true)?: return true
        case .bool(false)?: return false
        default: return nil
        }
    }

    private static func changed(_ text: String) -> Outcome {
        Outcome(result: AgentToolResult(status: .ok, text: text))
    }

    private static func sidebarTabNotFound(_ value: AgentJSON?) -> Outcome {
        error("tabNotFound", "No tab of the user's sidebar in an allowed space has the handle \(value?.stringValue ?? ""). Call list_sidebar for the handles.")
    }

    private static func folderNotFound(_ value: AgentJSON?) -> Outcome {
        error("folderNotFound", "No folder of the user's sidebar in an allowed space has the handle \(value?.stringValue ?? ""). Call list_sidebar for the handles.")
    }
}
