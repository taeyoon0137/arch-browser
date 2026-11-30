// Sidebar tools (docs/agents.md, Tools ▸ Sidebar): agents read the user's own tabs and folders in the spaces they may use and organize them as the user does by hand.
// The first sidebar call of a session or grant asks once on a card. Read Only lists only; the other modes also move tabs, pin and unpin them, and make, rename, move, and delete folders.
// Agent folders and their tabs, private tabs, favorites' tabs, and small windows' tabs stay out of these tools.
import AgentControl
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
}

extension AgentToolHost {
    static let sidebarToolNames: Set<String> = ["list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab"]

    /// Runs a sidebar tool after the session's one card.
    func sidebarTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        guard let sidebar = host as? AgentSidebarHost else { return Self.notAvailable("This build of Arch cannot reach the sidebar.") }
        let changes = name != "list_sidebar"
        if changes, client.level == .readOnly, client.pluginLevel == nil {
            return Outcome(result: AgentToolResult(status: .refused, code: "readOnly", text: "This session is in Read Only, so it lists the sidebar but does not change it."))
        }
        if let level = client.pluginLevel, level != .actInAllTabs {
            return Outcome(result: AgentToolResult(status: .refused, code: "notGranted", text: "This plugin's grant does not cover the user's sidebar. It needs Act in All Tabs."))
        }
        if let refusal = await approveSidebar(client, state: state, box: box) { return refusal }
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        let spaces = allowedSpaces(for: client)
        switch name {
        case "list_sidebar": return listSidebar(arguments, spaces: spaces, sidebar: sidebar, state: state)
        case "move_tab": return moveTab(arguments, spaces: spaces, sidebar: sidebar, state: state)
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
        default: return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
    }

    /// The one card of a session or grant before its first sidebar call. A plugin's grant with Act in All Tabs already covers the sidebar.
    private func approveSidebar(_ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome? {
        if state.handles.organizesSidebar || client.pluginLevel != nil { return nil }
        let names = allowedSpaces(for: client).map(\.name)
        let place = names.isEmpty ? "your spaces" : names.joined(separator: ", ")
        let action = client.level == .readOnly
            ? "See the tabs and folders of your sidebar in \(place)"
            : "See and organize the tabs and folders of your sidebar in \(place)"
        let card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .organizeSidebar, isSensitive: false,
                                 offers: [.allowForSession, .deny, .denyAndStop, .reply("")], action: action, connectionID: connectionID,
                                 createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        box.approvalID = card.id
        let answer = await request(card, for: client)
        if answer.allows {
            state.handles.organizesSidebar = true
            return nil
        }
        return answerOutcome(answer, card: card, handle: "", client: client)
    }

    private func listSidebar(_ arguments: [String: AgentJSON], spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> Outcome {
        var chosen = spaces
        if let handle = arguments["space"]?.stringValue {
            guard let id = state.handles.spaces.id(for: handle), let space = spaces.first(where: { $0.id == id }) else { return Self.error("spaceNotFound", "No allowed space has the handle \(handle).") }
            chosen = [space]
        }
        var lines: [String] = []
        var structured: [AgentJSON] = []
        for space in chosen {
            guard let content = sidebar.sidebar(ofSpace: space.id) else { continue }
            let spaceHandle = state.handles.spaces.handle(for: space.id)
            lines.append("Space \(spaceHandle) \u{201C}\(space.name)\u{201D}")
            var folders: [AgentJSON] = []
            var tabs: [AgentJSON] = []
            for pinned in [true, false] {
                lines.append(pinned ? "  Pinned:" : "  Open:")
                func walk(_ parent: UUID?, depth: Int) {
                    let indent = String(repeating: "  ", count: depth + 2)
                    for folder in content.folders where folder.parentID == parent && folder.isPinned == pinned {
                        let handle = state.handles.folders.handle(for: folder.id)
                        lines.append("\(indent)folder \(handle) \u{201C}\(Self.oneLine(folder.name))\u{201D}")
                        folders.append(["handle": .string(handle), "name": .string(folder.name), "pinned": .bool(pinned),
                                        "parent": folder.parentID.map { .string(state.handles.folders.handle(for: $0)) } ?? .null, "space": .string(spaceHandle)])
                        walk(folder.id, depth: depth + 1)
                    }
                    for tab in content.tabs where tab.folderID == parent && tab.isPinned == pinned {
                        let handle = state.handles.tabs.handle(for: tab.info.id)
                        let shows = tab.info.url.map { AgentPolicy.showsTitle(of: $0, allowsAI: allowsAI) } ?? true
                        let title = shows ? Self.oneLine(tab.info.title) : "(a site excluded from AI)"
                        let address = shows ? (tab.info.url?.absoluteString ?? "") : (tab.info.url?.host ?? "")
                        lines.append("\(indent)tab \(handle) \u{201C}\(title)\u{201D} \(address)")
                        tabs.append(["handle": .string(handle), "title": .string(title), "url": .string(address), "pinned": .bool(pinned),
                                     "folder": tab.folderID.map { .string(state.handles.folders.handle(for: $0)) } ?? .null, "space": .string(spaceHandle)])
                    }
                }
                walk(nil, depth: 0)
            }
            structured.append(["handle": .string(spaceHandle), "name": .string(space.name), "folders": .array(folders), "tabs": .array(tabs)])
        }
        let text = AgentUntrusted.wrap(lines.joined(separator: "\n"), url: nil)
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: ["spaces": .array(structured)]))
    }

    private func moveTab(_ arguments: [String: AgentJSON], spaces: [AgentSpaceInfo], sidebar: AgentSidebarHost, state: AgentGrantState) -> Outcome {
        guard let tab = userTab(arguments["tab"], spaces: spaces, sidebar: sidebar, state: state) else { return Self.sidebarTabNotFound(arguments["tab"]) }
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
