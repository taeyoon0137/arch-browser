// The sidebar tools' browser side (docs/agents.md, Tools ▸ Sidebar): an agent's moves run the commands that the user's drags and menus run, on the user's own tabs and folders.
// Moves stay within the tab's Persona, since a move to another Persona makes a new tab, and no window follows a moved tab.
import Agent
import Foundation

extension BrowserAgentHost: AgentSidebarHost {
    public func sidebar(ofSpace spaceID: UUID) -> AgentSidebarSpace? {
        guard session.spaces.contains(where: { $0.id == spaceID }) else { return nil }
        let folders = session.folders.filter { $0.spaceID == spaceID && $0.agentSessionID == nil }
        let folderIDs = Set(folders.map(\.id))
        let tabs = session.tabsInSidebarOrder.filter { tab in
            tab.spaceID == spaceID && Self.isUserSidebarTab(tab) && (tab.folderID.map(folderIDs.contains) ?? true)
        }
        return AgentSidebarSpace(folders: folders.map { AgentSidebarFolder(id: $0.id, spaceID: $0.spaceID, parentID: $0.parentID, name: $0.name, isPinned: $0.isPinned) },
                                 tabs: tabs.map { AgentSidebarTab(info: Self.info(of: $0), folderID: $0.folderID, isPinned: $0.isPinned) })
    }

    public func moveUserTab(_ tabID: UUID, to placement: AgentTabPlacement) -> Bool {
        guard let tab = userSidebarTab(tabID) else { return false }
        switch placement {
        case let .before(neighborID), let .after(neighborID):
            guard let neighbor = userSidebarTab(neighborID), neighbor.id != tab.id, let spaceID = neighbor.spaceID, session.canMoveTab(tab.id, toSpace: spaceID) else { return false }
            if tab.spaceID != spaceID { session.moveTab(tab.id, toSpace: spaceID, windowsFollow: false) }
            // Pinning keeps the page as the tab's saved page, which a direct move would skip.
            if tab.isPinned != neighbor.isPinned { session.togglePinned(tab) }
            session.moveTab(tab.id, to: neighbor, after: { if case .after = placement { return true } else { return false } }())
            return tab.spaceID == spaceID && tab.isPinned == neighbor.isPinned && tab.folderID == neighbor.folderID
        case .inFolder(let folderID):
            guard let folder = session.folders.first(where: { $0.id == folderID && $0.agentSessionID == nil }), session.canMoveTab(tab.id, toSpace: folder.spaceID) else { return false }
            if tab.spaceID != folder.spaceID { session.moveTab(tab.id, toSpace: folder.spaceID, windowsFollow: false) }
            if tab.isPinned != folder.isPinned { session.togglePinned(tab) }
            session.moveTab(tab.id, toFolder: folderID)
            return tab.folderID == folderID
        case let .endOfList(spaceID, pinned):
            guard session.canMoveTab(tab.id, toSpace: spaceID) else { return false }
            if tab.spaceID != spaceID { session.moveTab(tab.id, toSpace: spaceID, windowsFollow: false) }
            if tab.isPinned != pinned { session.togglePinned(tab) }
            session.moveTabToListEnd(tab.id, pinned: pinned)
            return tab.spaceID == spaceID && tab.isPinned == pinned && tab.folderID == nil
        }
    }

    public func setUserTabPinned(_ tabID: UUID, _ isPinned: Bool) -> Bool {
        guard let tab = userSidebarTab(tabID) else { return false }
        if tab.isPinned != isPinned { session.togglePinned(tab) }
        return tab.isPinned == isPinned
    }

    public func makeUserFolder(named name: String, inSpace spaceID: UUID, pinned: Bool, inside parentID: UUID?) -> UUID? {
        guard session.spaces.contains(where: { $0.id == spaceID }), session.folderTree.canAddFolder(inside: parentID) else { return nil }
        if let parentID {
            guard let parent = session.folders.first(where: { $0.id == parentID }), parent.agentSessionID == nil, parent.spaceID == spaceID, parent.isPinned == pinned else { return nil }
        }
        let folder = session.makeFolder(in: spaceID, pinned: pinned, inside: parentID)
        session.updateFolder(folder.id) { $0.name = name }
        return folder.id
    }

    public func renameUserFolder(_ folderID: UUID, to name: String) -> Bool {
        guard session.folders.contains(where: { $0.id == folderID && $0.agentSessionID == nil }), !name.isEmpty else { return false }
        session.updateFolder(folderID) { $0.name = name }
        return session.folders.first { $0.id == folderID }?.name == name
    }

    public func moveUserFolder(_ folderID: UUID, into parentID: UUID?, space spaceID: UUID?) -> Bool {
        guard let folder = session.folders.first(where: { $0.id == folderID && $0.agentSessionID == nil }) else { return false }
        if let spaceID, spaceID != folder.spaceID {
            guard session.personaID(ofSpace: spaceID) == session.personaID(ofSpace: folder.spaceID), session.canMoveFolder(folderID, toSpace: spaceID) else { return false }
            session.moveFolder(folderID, toSpace: spaceID, windowsFollow: false)
        }
        if let parentID {
            guard session.folderTree.canMoveFolder(folderID, into: parentID) else { return false }
            session.moveFolder(folderID, into: parentID)
            return session.folders.first { $0.id == folderID }?.parentID == parentID
        }
        // Up one level at a time until it leaves every folder of its list.
        while let current = session.folders.first(where: { $0.id == folderID }), current.parentID != nil {
            session.moveFolderOut(folderID)
            if session.folders.first(where: { $0.id == folderID })?.parentID == current.parentID { return false }
        }
        return session.folders.first { $0.id == folderID }.map { spaceID == nil || $0.spaceID == spaceID } ?? false
    }

    public func deleteUserFolder(_ folderID: UUID) -> Bool {
        guard session.folders.contains(where: { $0.id == folderID && $0.agentSessionID == nil }) else { return false }
        session.deleteFolder(folderID)
        return !session.folders.contains { $0.id == folderID }
    }

    public func closeUserTab(_ tabID: UUID) -> Bool {
        guard let tab = userSidebarTab(tabID) else { return false }
        return session.closeTab(tab, reason: .user)
    }

    /// A tab of a space's lists that belongs to the user: not an agent's, not private, not in a small window.
    private static func isUserSidebarTab(_ tab: Tab) -> Bool {
        !tab.isPrivate && tab.agentOwnerID == nil && tab.spaceID != nil && tab.isListedInSidebar
    }

    private func userSidebarTab(_ id: UUID) -> Tab? {
        session.tabs.first { $0.id == id && Self.isUserSidebarTab($0) }
    }
}
