// The sidebar tools' browser side (docs/agents.md, Tools ▸ Sidebar): an agent's moves run the commands that the user's drags and menus run, on the user's own tabs and folders.
// Moves stay within the tab's Persona, since a move to another Persona makes a new tab, and no window follows a moved tab.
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
        guard let tab = movableSidebarTab(tabID) else { return false }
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

    public func removeUserFavorite(_ favoriteID: UUID) -> Bool {
        guard let favorite = session.favorites.first(where: { $0.id == favoriteID }) else { return false }
        session.removeFavorite(favorite)
        return true
    }

    public func moveUserFavorite(_ favoriteID: UUID, to targetID: UUID) -> Bool {
        guard let favorite = session.favorites.first(where: { $0.id == favoriteID }), let target = session.favorites.first(where: { $0.id == targetID }),
              favorite.resolvedPersonaID == target.resolvedPersonaID else { return false }
        session.moveFavorite(favoriteID, to: target)
        return true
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
        if tab.engineKind != engine { session.switchEngine(of: tab, to: engine) }
        return true
    }

    public func controlUserMedia(_ tabID: UUID, _ action: String) -> Bool {
        guard let tab = userSidebarTab(tabID) else { return false }
        switch action {
        case "play": tab.webContents.mediaSession.play()
        case "pause": tab.webContents.mediaSession.pause()
        case "mute": tab.setAudioMuted(true)
        case "unmute": tab.setAudioMuted(false)
        case "picture_in_picture":
            let mains = session.windows.filter { !$0.isPrivate && $0.kind == .main }
            guard let window = mains.first(where: { $0.shows(tab) }) ?? mains.first(where: { $0.personaID == tab.personaID }) ?? mains.first,
                  window.canTogglePictureInPicture(tab) else { return false }
            window.togglePictureInPicture(tab)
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
