// The sidebar tools' browser side (docs/agents.md, Tools ▸ Sidebar): an agent's moves run the commands that the user's drags and menus run, on the user's own tabs and folders.
// A move to a space of another Persona runs as Move to Space does there: a new tab of that Persona, or a folder with new IDs, takes the moved one's place. No window follows a moved tab.
import Agent
import ARCHEngine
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
        // The tool host has checked that an agent tab is the caller's own; leaving its agent folder makes it the user's, as a drag out of the folder does.
        guard let moving = movableSidebarTab(tabID) else { return false }
        switch placement {
        case let .before(neighborID), let .after(neighborID):
            guard let neighbor = userSidebarTab(neighborID), neighbor.id != moving.id, let spaceID = neighbor.spaceID, let tab = carry(moving, toSpace: spaceID) else { return false }
            // Pinning keeps the page as the tab's saved page, which a direct move would skip.
            if tab.isPinned != neighbor.isPinned { session.togglePinned(tab) }
            session.moveTab(tab.id, to: neighbor, after: { if case .after = placement { return true } else { return false } }())
            return tab.spaceID == spaceID && tab.isPinned == neighbor.isPinned && tab.folderID == neighbor.folderID
        case .inFolder(let folderID):
            guard let folder = session.folders.first(where: { $0.id == folderID && $0.agentSessionID == nil }), let tab = carry(moving, toSpace: folder.spaceID) else { return false }
            if tab.isPinned != folder.isPinned { session.togglePinned(tab) }
            session.moveTab(tab.id, toFolder: folderID)
            return tab.folderID == folderID
        case let .endOfList(spaceID, pinned):
            guard let tab = carry(moving, toSpace: spaceID) else { return false }
            if tab.isPinned != pinned { session.togglePinned(tab) }
            session.moveTabToListEnd(tab.id, pinned: pinned)
            return tab.spaceID == spaceID && tab.isPinned == pinned && tab.folderID == nil
        }
    }

    /// Moves the tab to the space as Move to Space does, also to a space of another Persona, and returns the tab that holds its place there: the same tab within its Persona, or the new tab of the other Persona, which joins the end of the session's tabs; nil when the tab cannot move there.
    private func carry(_ tab: Tab, toSpace spaceID: UUID) -> Tab? {
        if tab.spaceID == spaceID { return tab }
        guard session.canCarryTab(tab.id, toSpace: spaceID) else { return nil }
        let personaID = session.personaID(ofSpace: spaceID)
        let samePersona = tab.personaID == personaID
        session.moveTab(tab.id, toSpace: spaceID, windowsFollow: false)
        if samePersona { return tab.spaceID == spaceID ? tab : nil }
        return session.tabs.last.flatMap { $0.spaceID == spaceID && $0.personaID == personaID ? $0 : nil }
    }

    public func setUserTabPinned(_ tabID: UUID, _ isPinned: Bool) -> Bool {
        guard let tab = movableSidebarTab(tabID) else { return false }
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
        var folderID = folderID
        if let spaceID, spaceID != folder.spaceID {
            guard session.canMoveFolder(folderID, toSpace: spaceID) else { return false }
            if let parentID {
                var projected = FolderTree(folders: session.folders, tabs: [])
                projected.moveFolder(folderID, toSpace: spaceID)
                guard projected.canMoveFolder(folderID, into: parentID) else { return false }
            }
            // In a space of another Persona the folder takes a new ID, which the rest of the move follows.
            let before = Set(session.folders.map(\.id))
            session.moveFolder(folderID, toSpace: spaceID, windowsFollow: false)
            if !session.folders.contains(where: { $0.id == folderID }) {
                guard let moved = session.folders.first(where: { !before.contains($0.id) && $0.spaceID == spaceID && $0.parentID == nil }) else { return false }
                folderID = moved.id
            }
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

    public func makeUserSpace(named name: String, inPersona personaID: UUID) -> AgentSpaceInfo? {
        guard session.persona(withID: personaID) != nil else { return nil }
        let space = session.makeSpace(in: personaID, named: name)
        return AgentSpaceInfo(id: space.id, name: space.name)
    }

    public func renameUserSpace(_ spaceID: UUID, to name: String) -> Bool {
        guard session.spaces.contains(where: { $0.id == spaceID }), !name.isEmpty else { return false }
        session.updateSpace(spaceID) { $0.name = name }
        return session.spaces.first { $0.id == spaceID }?.name == name
    }

    public func deleteUserSpace(_ spaceID: UUID) -> Bool {
        guard session.canDeleteSpace(spaceID) else { return false }
        session.deleteSpace(spaceID)
        return !session.spaces.contains { $0.id == spaceID }
    }

    public func showUserSpace(_ spaceID: UUID) -> Bool {
        guard let space = session.spaces.first(where: { $0.id == spaceID }) else { return false }
        let mains = session.windows.filter { !$0.isPrivate && $0.kind == .main }
        guard let window = mains.first(where: { $0.personaID == space.resolvedPersonaID }) ?? mains.first else { return false }
        window.switchToSpace(spaceID)
        return window.currentSpaceID == spaceID
    }

    public func favorites(inPersona personaID: UUID) -> [AgentSidebarFavorite] {
        session.favorites(in: personaID).map { AgentSidebarFavorite(id: $0.id, title: $0.title, url: $0.url, tabID: session.favoriteTabs[$0.id]?.id) }
    }

    public func addUserFavorite(tab tabID: UUID) -> UUID? {
        guard let tab = movableSidebarTab(tabID) else { return nil }
        let before = Set(session.favorites.map(\.id))
        session.addFavorite(tab)
        return session.favorites.first { !before.contains($0.id) }?.id
    }

    public func removeUserFavorite(_ favoriteID: UUID) async -> Bool {
        guard let favorite = session.favorites.first(where: { $0.id == favoriteID }) else { return false }
        session.removeFavorite(favorite)
        return await gone { !self.session.favorites.contains { $0.id == favoriteID } }
    }

    public func moveUserFavorite(_ favoriteID: UUID, to targetID: UUID) -> Bool {
        guard let favorite = session.favorites.first(where: { $0.id == favoriteID }), let target = session.favorites.first(where: { $0.id == targetID }),
              favorite.resolvedPersonaID == target.resolvedPersonaID else { return false }
        session.moveFavorite(favoriteID, to: target)
        return true
    }

    public func lastClosedTabID(within spaceIDs: Set<UUID>) -> UUID? {
        guard let spaceID = session.lastClosedTabSpaceID, spaceIDs.contains(spaceID) else { return nil }
        return session.lastClosedTabID
    }

    public func lastClosedPage(within spaceIDs: Set<UUID>) -> (title: String, url: URL?)? {
        guard let spaceID = session.lastClosedTabSpaceID, spaceIDs.contains(spaceID) else { return nil }
        return session.lastClosedPage
    }

    public func reopenLastClosedTab(within spaceIDs: Set<UUID>) -> AgentTabInfo? {
        guard let spaceID = session.lastClosedTabSpaceID, spaceIDs.contains(spaceID) else { return nil }
        let before = Set(session.tabs.map(\.id))
        session.reopenLastClosedTab()
        return session.tabs.first { !before.contains($0.id) }.map(Self.info(of:))
    }

    public func splitUserTabs(_ tabIDs: [UUID]) -> Bool {
        let tabs = tabIDs.compactMap(userSidebarTab)
        guard tabs.count == tabIDs.count, Set(tabIDs).count == tabIDs.count, (2...BrowserSession.maximumPanes).contains(tabs.count),
              let spaceID = tabs[0].spaceID, tabs.allSatisfy({ $0.spaceID == spaceID }) else { return false }
        session.setSplitView(tabIDs, ofSpace: spaceID)
        return true
    }

    public func endSplitView(inSpace spaceID: UUID) -> Bool {
        guard session.splitTabIDs[spaceID] != nil else { return false }
        while let first = session.splitTabIDs[spaceID]?.first, let tab = session.tabs.first(where: { $0.id == first }) {
            session.leaveSplitView(tab)
        }
        return session.splitTabIDs[spaceID] == nil
    }

    public func switchUserTab(_ tabID: UUID, to engine: EngineKind) -> Bool {
        guard let tab = userSidebarTab(tabID), tab.isLoaded else { return false }
        session.switchEngine(of: tab, to: engine)
        return tab.engineKind == engine || tab.requestedEngineSwitch == engine
    }

    /// On a user's tab, or on an agent's tab that the tool host checked is the caller's.
    public func controlUserMedia(_ tabID: UUID, _ action: String) async -> Bool {
        guard let tab = userSidebarTab(tabID) ?? session.allTabs.first(where: { $0.id == tabID && $0.agentOwnerID != nil }) else { return false }
        switch action {
        case "play": tab.webContents.mediaSession.play()
        case "pause": tab.webContents.mediaSession.pause()
        case "mute", "unmute": return tab.webContents.setAudioMuted(action == "mute")
        case "picture_in_picture":
            let mains = session.windows.filter { !$0.isPrivate && $0.kind == .main }
            guard let window = mains.first(where: { $0.shows(tab) }) ?? mains.first(where: { $0.personaID == tab.personaID }) ?? mains.first else { return false }
            return await window.togglePictureInPicture(tab, showing: tab.documentID)
        default: return false
        }
        return true
    }

    /// The key that View ▸ Appearance and Settings write, which the app observes.
    static let appearanceDefaultsKey = "ARCHAppearance"

    public func setAppearance(_ value: String) -> Bool {
        guard ["system", "light", "dark"].contains(value) else { return false }
        UserDefaults.standard.set(value, forKey: Self.appearanceDefaultsKey)
        return true
    }

    /// A tab of a space's lists that belongs to the user: not an agent's, not private, not in a small window.
    private static func isUserSidebarTab(_ tab: Tab) -> Bool {
        !tab.isPrivate && tab.agentOwnerID == nil && tab.spaceID != nil && tab.isListedInSidebar
    }

    /// A space's listed tab that is not private: the user's, or an agent's that the tool host checked is the caller's.
    private func movableSidebarTab(_ id: UUID) -> Tab? {
        session.tabs.first { $0.id == id && !$0.isPrivate && $0.spaceID != nil && $0.isListedInSidebar }
    }

    private func userSidebarTab(_ id: UUID) -> Tab? {
        session.tabs.first { $0.id == id && Self.isUserSidebarTab($0) }
    }
}
