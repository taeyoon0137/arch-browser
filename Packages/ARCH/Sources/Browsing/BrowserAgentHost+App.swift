// The app tools' browser side (docs/agents.md, Tools ▸ Arch's state): each change runs the session or window call that Arch's menus, buttons, and sidebar run for the user.
// Commands on a page leave the user's selection alone. Showing developer tools needs the tab in a window.
import Agent
import AppKit
import ARCHEngine
import Foundation
import PDFKit
import Plugins

extension BrowserAgentHost: AgentAppHost {
    public func appWindows() -> [AgentWindowInfo] {
        session.windows.map { window in
            var info = AgentWindowInfo(id: window.id, kind: window.isPrivate ? "private" : window.kind == .small ? "small" : "main",
                                       personaID: window.isPrivate ? nil : window.personaID, spaceID: window.isPrivate ? nil : window.currentSpaceID,
                                       selectedTabID: window.selectedTabID, isSidebarVisible: window.isSidebarVisible)
            info.privateSessionID = window.privateSessionID
            return info
        }
    }

    public func spaceDetails(inPersona personaID: UUID) -> [AgentSpaceDetail] {
        session.spaces(in: personaID).map { AgentSpaceDetail(id: $0.id, name: $0.name, tint: $0.tint.rawValue, icon: $0.symbol, home: $0.homeURL) }
    }

    public func remoteTabsState() -> String {
        guard session.isSyncing else { return "syncOff" }
        return session.showRemoteTabs ? "shown" : "hidden"
    }

    public func remoteTabGroups(inSpace spaceID: UUID) -> [AgentRemoteTabGroupInfo] {
        guard let space = session.spaces.first(where: { $0.id == spaceID }) else { return [] }
        return session.remoteTabs(in: space).map { group in
            AgentRemoteTabGroupInfo(id: group.id, device: group.deviceName, tabs: group.orderedTabs.map { ($0.title, $0.url) })
        }
    }

    public func pluginCommands(inPersona personaID: UUID) -> [AgentPluginCommandInfo] {
        guard session.personas.contains(where: { $0.id == personaID }) || session.hasPrivateSession(personaID) else { return [] }
        let contributions = session.plugins(in: personaID).contributions
        var places: [PluginCommandRef: [String]] = [:]
        for (location, place) in [(PluginMenuLocation.pluginsMenu, "plugins_menu"), (.tabContextMenu, "tab_menu"), (.spaceMenu, "space_menu")] {
            for section in contributions.menuSections(at: location) {
                for entry in section.items where places[entry.command]?.contains(place) != true { places[entry.command, default: []].append(place) }
            }
        }
        for item in contributions.sidebarItems {
            guard case let .command(id) = item.item.action else { continue }
            let ref = PluginCommandRef(plugin: item.plugin, command: id)
            if places[ref]?.contains("sidebar") != true { places[ref, default: []].append("sidebar") }
        }
        return contributions.allCommands.map { command in
            AgentPluginCommandInfo(plugin: command.plugin.rawValue, pluginName: command.pluginName, command: command.item.id, title: command.item.title,
                                   takesArgument: command.item.takesArgument, places: (places[command.ref] ?? []) + ["palette"])
        }
    }

    public func perform(_ command: AgentAppCommand) async -> AgentAppResult {
        guard !session.isQuitting else { return .failed("Arch is quitting.") }
        switch command {
        // Windows
        case let .openWindow(isPrivate, spaceID):
            if isPrivate { return AgentAppResult(windowID: session.openPrivateWindow().id) }
            let window = session.openWindow()
            if let spaceID, window.currentSpaceID != spaceID { window.switchToSpace(spaceID) }
            return AgentAppResult(windowID: window.id)
        case .closeWindow(let id):
            guard let window = session.windows.first(where: { $0.id == id }), let nsWindow = window.nsWindow else { return .failed("The window is not on the screen.") }
            // The close button's path, so that a question about the window or a page that asks before leaving holds it as for the user.
            nsWindow.performClose(nil)
            return await gone({ !self.session.windows.contains { $0.id == id } }) ? .done
                : .failed("The window is still open: a page that asks before leaving, or a question about the window, holds it until the user answers.")
        case let .setSidebarShown(id, isShown):
            guard let window = session.windows.first(where: { $0.id == id }), window.kind == .main else { return .failed("Only a main window has a sidebar.") }
            if window.isSidebarVisible != isShown { window.toggleSidebar() }
            return .done
        // Personas
        case .createPersona(let name):
            return AgentAppResult(personaID: session.addPersona(named: name).id)
        case let .renamePersona(id, name):
            guard session.persona(withID: id) != nil else { return .failed("The Persona is gone.") }
            session.renamePersona(id, to: name)
            return .done
        case .deletePersona(let id):
            guard session.canDeletePersona(id) else { return .failed("The default Persona stays.") }
            session.deletePersona(id)
            return session.persona(withID: id) == nil ? .done : .failed("The Persona stayed.")
        case let .mergePersona(id, targetID):
            guard session.personaMergeTargets(for: id).contains(where: { $0.id == targetID }) else { return .failed("This Persona cannot merge into that one.") }
            do {
                try await session.mergePersona(id, into: targetID)
            } catch {
                return .failed(error.localizedDescription)
            }
            return session.persona(withID: id) == nil ? .done : .failed("The Persona stayed.")
        // Spaces
        case let .setSpaceStyle(id, tint, icon):
            guard session.spaces.contains(where: { $0.id == id }) else { return .failed("The space is gone.") }
            if let tint = tint.flatMap(SpaceTint.init(rawValue:)) { session.setTint(tint, ofSpace: id) }
            if let icon { session.setSymbol(icon, ofSpace: id) }
            return .done
        case let .setSpaceHome(id, tabID):
            guard session.spaces.contains(where: { $0.id == id }) else { return .failed("The space is gone.") }
            guard let tabID else {
                session.clearHome(ofSpace: id)
                return .done
            }
            // Set Current Page as Home takes a web page only, as `BrowserWindowModel.canSetCurrentPageAsHome` does.
            guard let tab = anyTab(tabID), !tab.isPrivate, let url = tab.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else {
                return .failed("Only a web page of a tab outside private windows can be a home page.")
            }
            session.updateSpace(id) { $0.homeURL = url }
            return .done
        case .goHome(let tabID):
            guard let tab = anyTab(tabID) else { return .failed("The tab is gone.") }
            // A grid pin has no space of its own. Use the space its Persona would show it in.
            guard !tab.isPrivate else { return .failed("A private tab has no home page.") }
            let window = session.window(showing: tab)
            let spaceID = tab.spaceID ?? window?.currentSpaceID
                ?? session.windows.first(where: { $0.kind == .main && $0.personaID == tab.personaID })?.currentSpaceID
                ?? session.preferredSpace(in: tab.personaID).id
            guard window?.isSelectedPageCovered != true,
                  let url = session.spaces.first(where: { $0.id == spaceID && $0.resolvedPersonaID == tab.personaID })?.homeURL else {
                return .failed("The tab's space has no home page, or something covers the page.")
            }
            session.loadPage(of: tab)
            guard tab.isLoaded else { return .failed("The tab has no page loaded.") }
            tab.forgetExternalAppDecline()
            tab.pendingCause = nil
            tab.webContents.navigationController.load(URLRequest(url: url))
            return .done
        case let .moveSpace(id, targetID):
            guard let space = session.spaces.first(where: { $0.id == id }), let target = session.spaces.first(where: { $0.id == targetID }),
                  space.resolvedPersonaID == target.resolvedPersonaID else { return .failed("A space moves only among its own Persona's spaces.") }
            session.moveSpace(id, to: target)
            return .done
        case let .mergeSpace(id, targetID):
            guard session.spaceMergeTargets(for: id).contains(where: { $0.id == targetID }) else { return .failed("This space cannot merge into that one.") }
            session.mergeSpace(id, into: targetID)
            return session.spaces.contains(where: { $0.id == id }) ? .failed("The space stayed.") : .done
        // Tabs
        case .duplicateTab(let id):
            guard let tab = anyTab(id) else { return .failed("The tab is gone.") }
            guard let copy = session.duplicateTab(tab) else { return .failed("A grid pinned tab's tab and a small window's tab have no row to duplicate.") }
            return AgentAppResult(tabID: copy.id)
        case let .renameTab(id, name):
            guard let tab = anyTab(id) else { return .failed("The tab is gone.") }
            if let favorite = session.favorite(ofTab: tab) {
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return .failed("Use edit_favorite to edit the favorite.") }
                session.updateFavorite(favorite.id) { $0.title = title }
                return .done
            }
            session.renameTab(id, to: name)
            return .done
        case let .savedPage(tabID, favoriteID, action):
            return savedPage(tabID: tabID, favoriteID: favoriteID, action)
        case .deletePinnedTab(let id):
            guard let tab = anyTab(id), tab.isPinned, tab.spaceID != nil else { return .failed("Only a pinned tab of a space is deleted; close other tabs with close_sidebar_tab.") }
            session.requestDeleteTab(tab)
            return await gone({ self.anyTab(id) == nil }) ? .done
                : .failed("The pinned tab stays: its page asks before leaving, and the user answers it in the tab.")
        case let .page(id, command, percent):
            guard let tab = anyTab(id) else { return .failed("The tab is gone.") }
            if command == .print { return await printWithoutPanel(tab, printer: nil, copies: nil, to: nil) }
            return await pageCommand(command, on: tab, percent: percent)
        case let .printPage(id, printer, copies, file):
            guard let tab = anyTab(id) else { return .failed("The tab is gone.") }
            return await printWithoutPanel(tab, printer: printer, copies: copies, to: file)
        case let .savePage(id, destination, asPDF):
            guard let tab = anyTab(id), tab.isLoaded else { return .failed("The tab has no page loaded.") }
            guard !FileManager.default.fileExists(atPath: destination.path) else { return .failed("A file is already at \(destination.path).") }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().path, isDirectory: &isFolder), isFolder.boolValue else {
                return .failed("There is no folder at \(destination.deletingLastPathComponent().path).")
            }
            // A download holds its path before its file is there, and one that failed keeps it for a retry.
            guard !DownloadEntry.isReserved(destination, by: session.downloads + session.privateDownloads) else {
                return .failed("Another download in the list has the name \(destination.path). Use another name.")
            }
            guard asPDF else {
                guard let url = tab.committedURL, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .failed("Only a web page is saved as a page.") }
                session.savePageAs(tab, url: url, to: destination)
                return .done
            }
            let rendered = await withCheckedContinuation { continuation in tab.webContents.createPDF { continuation.resume(returning: $0) } }
            guard case .success(let data) = rendered, let document = PDFDocument(data: data) else { return .failed("The page could not be rendered as PDF.") }
            return document.write(to: destination) ? .done : .failed("The PDF could not be saved at \(destination.path).")
        case .closeOtherTabs(let id):
            guard let tab = anyTab(id), let space = tab.spaceID, !tab.isInSmallWindow else { return .failed("No window can show the tab.") }
            let others = session.tabs.filter {
                $0.spaceID == space && $0.isListedInSidebar && !$0.isPinned && $0.agentOwnerID == nil && $0 !== tab
            }
            others.forEach(session.requestCloseTab)
            var staying: [Tab] { others.filter { other in session.tabs.contains { $0 === other } } }
            return await gone({ staying.isEmpty }) ? .done
                : .failed("Closed \(others.count - staying.count) of \(others.count) other tabs. The rest stay: their pages ask before leaving, and the user answers each in its tab.")
        case .moveTabOutOfFolder(let id):
            guard let tab = anyTab(id), tab.folderID != nil else { return .failed("The tab is in no folder.") }
            session.moveOutOfFolder(tab)
            return .done
        case let .keepAgentTabs(ownerID, spaceIDs):
            let folders = session.folders.filter { $0.agentSessionID == ownerID && spaceIDs.contains($0.spaceID) }
            guard !folders.isEmpty else { return .failed("That session has no agent folder in the tab range.") }
            folders.forEach { session.keepTabs(ofFolder: $0.id) }
            return .done
        case let .smallWindow(id, action, spaceID):
            guard let window = session.windows.first(where: { $0.id == id }), window.kind == .small, !window.isPrivate else { return .failed("The small window is gone.") }
            switch action {
            case .openInMainWindow:
                session.moveToMainWindow(window)
            case .alwaysOpenInRegularWindow:
                guard RegularWindowSites.host(from: window.selectedTab?.url) != nil, !window.isSelectedPageCovered else { return .failed("The small window shows no site to remember.") }
                session.alwaysOpenSmallWindowSiteInRegularWindow(window)
            case .moveToSpace:
                guard let spaceID, session.spaces.contains(where: { $0.id == spaceID }) else { return .failed("The space is gone.") }
                session.moveSmallWindow(window, toSpace: spaceID)
            }
            return .done
        case let .mediaTrack(id, next):
            guard let tab = anyTab(id), tab.isLoaded else { return .failed("The tab has no page loaded.") }
            if next { tab.webContents.mediaSession.nextTrack() } else { tab.webContents.mediaSession.previousTrack() }
            return .done
        case let .openLink(url, spaceID, smallWindow, allowedSpaceIDs, fallbackSpaceID):
            var destination = spaceID
            // Where Arch would open the link: a site rule's space, or the front main window's. One outside the tab range gives way to the session's space.
            if destination == nil, let allowedSpaceIDs, let base = session.lastMainWindow?.currentSpace ?? session.spaces.first {
                let routed = session.destination(forOpening: base, url: url)?.space.id ?? base.id
                if !allowedSpaceIDs.contains(routed) { destination = fallbackSpaceID }
            }
            let window = session.openExternalLink(url, prefersSmallWindow: smallWindow, destinationSpaceID: destination)
            return AgentAppResult(windowID: window.id, tabID: window.selectedTab?.id)
        // Pinned tabs of the grid
        case .openFavorite(let id):
            guard let favorite = session.favorites.first(where: { $0.id == id }) else { return .failed("The pinned tab is gone.") }
            let personaID = favorite.resolvedPersonaID
            let window = session.windows.first { $0.kind == .main && !$0.isPrivate && $0.personaID == personaID } ?? session.regularWindow(in: session.preferredSpace(in: personaID).id)
            window.openFavorite(favorite)
            window.nsWindow?.makeKeyAndOrderFront(nil)
            return AgentAppResult(windowID: window.id, tabID: session.favoriteTabs[id]?.id)
        case let .editFavorite(id, name, address):
            guard session.editFavorite(id, name: name, address: address) else { return .failed("That is no address, or another pinned tab of the Persona has it.") }
            return .done
        case .closeFavorite(let id):
            guard let favorite = session.favorites.first(where: { $0.id == id }) else { return .failed("The pinned tab is gone.") }
            guard session.hasTab(favorite) else { return .failed("The pinned tab has no page open.") }
            session.closeFavorite(favorite)
            return await gone({ !self.session.hasTab(favorite) }) ? .done
                : .failed("The pinned tab's page stays open: it asks before leaving, and the user answers it in the tab.")
        case let .favoriteToTab(id, spaceID, pinned):
            guard let favorite = session.favorites.first(where: { $0.id == id }), let space = session.spaces.first(where: { $0.id == spaceID }) else { return .failed("The pinned tab or the space is gone.") }
            guard let tab = session.moveFavoriteToTab(favorite, in: space, pinned: pinned) else { return .failed("The space belongs to another Persona.") }
            return AgentAppResult(tabID: tab.id)
        // Folders
        case let .setFolderColor(id, color):
            guard session.folders.contains(where: { $0.id == id && $0.agentSessionID == nil }) else { return .failed("The folder is gone.") }
            session.setTint(color.flatMap(SpaceTint.init(rawValue:)), ofFolder: id)
            return .done
        case .moveFolderOut(let id):
            guard let folder = session.folders.first(where: { $0.id == id && $0.agentSessionID == nil }), folder.parentID != nil else { return .failed("The folder is at the top level already.") }
            session.moveFolderOut(id)
            return session.folders.first(where: { $0.id == id })?.parentID != folder.parentID ? .done : .failed("The folder stayed.")
        case let .placeFolder(id, beforeID, pinned):
            guard let folder = session.folders.first(where: { $0.id == id && $0.agentSessionID == nil }) else { return .failed("The folder is gone.") }
            let target: FolderTree.DropTarget
            if let beforeID {
                guard let next = session.folders.first(where: { $0.id == beforeID && $0.spaceID == folder.spaceID }) else { return .failed("The other folder is not in the same space.") }
                target = .between(parentID: next.parentID, beforeID: next.id, pinned: next.isPinned == folder.isPinned ? nil : next.isPinned)
            } else {
                target = .between(parentID: nil, beforeID: nil, pinned: pinned == folder.isPinned ? nil : pinned)
            }
            guard session.folderTree.canMoveFolder(id, to: target) else { return .failed("The folder cannot go there: it is there already, would go into itself, or would nest past four levels.") }
            session.moveFolder(id, to: target)
            return .done
        // Remote tabs
        case .setRemoteTabsShown(let isShown):
            session.showRemoteTabs = isShown
            return .done
        case let .openRemoteTab(spaceID, groupID, index, expectedURL):
            guard let space = session.spaces.first(where: { $0.id == spaceID }), let group = session.remoteTabs(in: space).first(where: { $0.id == groupID }),
                  group.orderedTabs.indices.contains(index), group.orderedTabs[index].url == expectedURL,
                  let tab = session.openRemoteTab(group.orderedTabs[index], from: group, select: false) else { return .failed("The tab from the other Mac is gone.") }
            return AgentAppResult(tabID: tab.id)
        // Plugin commands
        case let .runPluginCommand(plugin, commandID, personaID, tabID, spaceID, argument):
            guard session.personas.contains(where: { $0.id == personaID }) || session.hasPrivateSession(personaID),
                  let ref = session.plugins(in: personaID).contributions.allCommands.first(where: { $0.plugin.rawValue == plugin && $0.item.id == commandID })?.ref else {
                return .failed("The command is gone.")
            }
            let invocation: PluginInvocation
            if let tabID {
                guard let tab = anyTab(tabID), tab.personaID == personaID else { return .failed("The tab is gone.") }
                session.loadPage(of: tab)
                invocation = PluginInvocation(tab: session.pluginTab(tab), source: .contextMenu, argument: argument)
            } else {
                if let spaceID, !session.spaces.contains(where: { $0.id == spaceID && $0.resolvedPersonaID == personaID }) {
                    return .failed("The space is gone.")
                }
                let window = session.windows.first { $0.kind == .main && $0.personaID == personaID && (spaceID == nil || $0.currentSpaceID == spaceID) }
                invocation = PluginInvocation(tab: window?.selectedPluginTab(of: personaID), spaceID: spaceID,
                                              source: spaceID == nil ? .palette : .menu, argument: argument)
            }
            await session.plugins(in: personaID).run(ref, invocation)
            return .done
        case .writeClipboard(let clipboard):
            let board = NSPasteboard.general
            board.clearContents()
            var wrote = board.setString(clipboard.text ?? "", forType: .string)
            if let html = clipboard.html { wrote = board.setString(html, forType: .html) && wrote }
            if let url = clipboard.url { wrote = board.setString(url.absoluteString, forType: .URL) && wrote }
            return wrote ? .done : .failed("The clipboard did not take it.")
        }
    }

    public func clipboard() -> AgentClipboard {
        let board = NSPasteboard.general
        return AgentClipboard(text: board.string(forType: .string), html: board.string(forType: .html), url: board.string(forType: .URL).flatMap(URL.init(string:)))
    }

    // MARK: Helpers

    /// Whether a close the user's path asked for happened within a few seconds; a page's leave question or a window's card holds it until the user answers.
    func gone(_ isGone: @escaping @MainActor () -> Bool) async -> Bool {
        for _ in 0..<30 {
            if isGone() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return isGone()
    }

    public func personaID(ofTab id: UUID) -> UUID? {
        anyTab(id).map { $0.privateSessionID ?? $0.personaID }
    }

    /// A tab of a space, a grid pinned tab's tab, or a private window's tab.
    private func anyTab(_ id: UUID) -> Tab? {
        session.allTabs.first { $0.id == id }
    }

    private func pageCommand(_ command: AgentPageCommand, on tab: Tab, percent: Int?) async -> AgentAppResult {
        switch command {
        case .zoomIn, .zoomOut, .zoomReset, .setZoom:
            let current = tab.webContents.zoomFactor
            let factor: Double? = switch command {
            case .zoomIn: BrowserWindowModel.zoomFactor(after: current, zoomingIn: true)
            case .zoomOut: BrowserWindowModel.zoomFactor(after: current, zoomingIn: false)
            case .setZoom: percent.map { Double($0) / 100 }
            default: 1
            }
            guard let factor else { return .failed("The zoom is at its limit.") }
            session.setZoom(factor, of: tab)
            session.windows.first { $0.shows(tab) }?.zoomIndicator.show(factor, for: tab.id)
            return .done
        default: break
        }
        guard session.window(showing: tab)?.isSelectedPageCovered != true else { return .failed("A preview covers the tab's page.") }
        switch command {
        case .stop:
            tab.webContents.navigationController.stop()
        case .reload, .hardReload, .emptyCacheAndReload:
            session.loadPage(of: tab)
            guard tab.isLoaded else { return .failed("The tab has no page loaded.") }
            if command == .emptyCacheAndReload {
                let contents = tab.webContents, document = tab.documentID
                await withCheckedContinuation { done in
                    session.removeHTTPCache(engine: tab.engineKind, personaID: tab.personaID, privateSessionID: tab.privateSessionID) { done.resume() }
                }
                guard !Task.isCancelled, !session.isQuitting, anyTab(tab.id) === tab,
                      tab.webContents === contents, tab.documentID == document else { return .failed("The reload ended or the page changed.") }
            }
            tab.pendingCause = nil
            let navigation = tab.webContents.navigationController
            if command == .reload { navigation.reload() } else { navigation.reloadWithoutCache() }
        case .toggleDeveloperTools:
            guard let window = session.window(showing: tab), window.shownSelectedTab === tab else {
                return .failed("Show the tab before toggling its developer tools.")
            }
            guard window.canShowDeveloperTools else { return .failed("The tab's engine offers no developer tools for it.") }
            window.toggleDeveloperTools()
        default: break
        }
        return .done
    }

    /// Prints the tab's page as the print panel's Print does, without the panel: rendered as PDF, as File ▸ Print renders it, then sent to the named printer or the default one, or saved as a PDF file, as the panel's Save as PDF does. No window needs to show the tab.
    private func printWithoutPanel(_ tab: Tab, printer name: String?, copies: Int?, to file: URL?) async -> AgentAppResult {
        guard tab.isLoaded else { return .failed("The tab has no page loaded.") }
        guard let info = NSPrintInfo.shared.copy() as? NSPrintInfo else { return .failed("The print settings could not be read.") }
        if let file {
            guard !FileManager.default.fileExists(atPath: file.path) else { return .failed("A file is already at \(file.path).") }
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL.rawValue] = file
        } else if let name {
            guard let printer = NSPrinter(name: name) else {
                let names = NSPrinter.printerNames
                return .failed(names.isEmpty ? "This Mac has no printer set up." : "No printer is named \(name); the printers are \(names.joined(separator: ", ")).")
            }
            info.printer = printer
        } else if NSPrinter.printerNames.isEmpty {
            return .failed("This Mac has no printer set up; print_page with pdf saves the page as a PDF instead.")
        }
        if let copies { info.dictionary()[NSPrintInfo.AttributeKey.copies.rawValue] = copies }
        giveViewport(to: tab)
        let rendered = await withCheckedContinuation { continuation in tab.webContents.createPDF { continuation.resume(returning: $0) } }
        guard case .success(let data) = rendered, let document = PDFDocument(data: data),
              let operation = document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return .failed("The page could not be rendered for printing.") }
        operation.jobTitle = tab.shownTitle
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        return operation.run() ? .done : .failed(file == nil ? "The printer did not take the job." : "The PDF could not be saved at \(file?.path ?? "").")
    }

    private func savedPage(tabID: UUID?, favoriteID: UUID?, _ action: AgentSavedPageAction) -> AgentAppResult {
        let tab: Tab
        if let favoriteID {
            guard let open = session.favoriteTabs[favoriteID] else { return .failed("The pinned tab has no page open; open it with open_favorite.") }
            tab = open
        } else {
            guard let tabID, let found = anyTab(tabID) else { return .failed("The tab is gone.") }
            tab = found
        }
        switch action {
        case .goBack:
            guard session.isOffSavedPage(tab) else { return .failed("The tab shows its saved page already, or has none.") }
            session.goBackToSavedPage(tab)
        case .useCurrentPage:
            guard session.canUseCurrentPageAsSavedPage(tab) else { return .failed("The tab is no pinned tab, has no address, or another pinned tab of the Persona has it.") }
            session.useCurrentPageAsSavedPage(tab)
        case .setAddress(let text):
            guard tab.isPinned else { return .failed("Only a pinned tab of a space has a saved address; a grid pinned tab changes with edit_favorite.") }
            guard tab.setSavedAddress(fromInput: text) else { return .failed("That is no address.") }
        }
        return .done
    }
}
