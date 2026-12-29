// The browser side of the agent service exposes Personas, spaces, tabs, and their sidebar order (docs/agents.md, Parts and modules).
// It creates the agent-only Agents Persona on demand and supplies the front main window for the grant sheet and the search-results address for session scope.
// It opens, navigates, reads, captures, and closes agent tabs. A hidden tab gets a viewport before capture. The host runs their page scripts and supplies trusted input.
// It reports tab events, checks their navigations and downloads with the service, and hands over their file choosers.
// It also offers user tabs for `request_tab`, shows tabs, opens allowed external links, and places the agent panel in a window.
import Agent
import AppKit
import ARCHEngine
import Combine
import Events
import Foundation

/// Adapts a browser session's Personas, tabs, pages, and windows to the agent service.
@MainActor public final class BrowserAgentHost: AgentBrowserHost {
    static let agentsPersonaName = localized("Agents")

    unowned let session: BrowserSession
    public var personasDidChange: (() -> Void)?
    public var userDocumentDidEnd: ((_ tabID: UUID, _ documentID: UUID) -> Void)?
    public var userTabAddressDidChange: ((_ tabID: UUID) -> Void)?
    public var agentTabDidReport: ((_ ownerID: UUID, _ tabID: UUID, _ report: AgentTabReport) -> Void)?
    public var agentTabMayLoad: ((_ ownerID: UUID, _ tabID: UUID, _ url: URL, _ kind: AgentLoadKind) -> Bool)?
    public var agentTabMayDownload: ((_ ownerID: UUID, _ tabID: UUID, _ url: URL) -> Bool)?
    public var agentTabDecides: ((_ ownerID: UUID, _ tabID: UUID, _ step: AgentPolicyStep) -> AgentDecision)?
    public var agentTabChoosesFiles: ((_ ownerID: UUID, _ tabID: UUID, _ chooser: AgentFileChooser) -> Void)?
    public var agentPanel: AgentPanelModel?
    /// The source tabs whose downloads each owner was allowed to start, which `list_downloads` follows in the session's downloads.
    private var downloadTabsByOwner: [UUID: Set<UUID>] = [:]
    private var cancellables: Set<AnyCancellable> = []
    /// The agent tabs this host follows, each with its owner, until it closes or the user takes it over.
    private var followed: [UUID: (owner: UUID, observer: AnyCancellable)] = [:]
    /// The tab `closeAgentTab(_:)` is closing, whose close the agent asked for and so hears nothing of.
    private var closingTabID: UUID?
    /// The tabs whose pages watches follow, each with its watchers and its subscriptions (`BrowserAgentHost+PageChanges.swift`).
    var pageObservations: [UUID: PageObservation] = [:]

    public init(session: BrowserSession) {
        self.session = session
        // On the next turn, once the session has finished a change that touches both lists, as deleting a Persona does.
        session.$personas.combineLatest(session.$spaces)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.personasDidChange?() } }
            .store(in: &cancellables)
        session.agentMonitor = self
        // A session's sound effect stays quiet while its panel shows in the key window (`AgentSounds`).
        AgentSounds.viewsOwner = { [weak session] ownerID in
            session?.windows.contains { $0.agentPanel == .session(ownerID) && $0.nsWindow?.isKeyWindow == true } ?? false
        }
    }

    public var personas: [AgentPersonaInfo] {
        session.personas.map { AgentPersonaInfo(id: $0.id, name: $0.name) }
    }

    public func spaces(in personaID: UUID) -> [AgentSpaceInfo] {
        session.spaces(in: personaID).map { AgentSpaceInfo(id: $0.id, name: $0.name) }
    }

    public var grantLocalizationBundle: Bundle { .module }

    public func makeAgentSpace(in personaID: UUID, named name: String) -> AgentSpaceInfo? {
        guard session.personas.contains(where: { $0.id == personaID }) else { return nil }
        let space = session.makeSpace(in: personaID, named: name)
        return AgentSpaceInfo(id: space.id, name: space.name)
    }

    public func tabs(withIDs ids: Set<UUID>) -> [AgentTabInfo] {
        guard !ids.isEmpty else { return [] }
        return agentVisibleTabs.filter { ids.contains($0.id) }.map(Self.info(of:))
            + session.agentExtensionPopups.popups.filter { ids.contains($0.id) }.map(AgentExtensionPopups.info(of:))
    }

    public func agentTabs(of ownerID: UUID) -> [AgentTabInfo] {
        agentVisibleTabs.filter { $0.agentOwnerID == ownerID }.map(Self.info(of:))
    }

    public func openAgentTabs() -> [AgentOpenTab] {
        session.allTabs.compactMap { tab in
            tab.agentOwnerID.map { AgentOpenTab(id: tab.id, ownerID: $0, isInUse: session.window(showing: tab) != nil || tab.hasLiveMedia || tab.isUnread || tab.hasNoTimeLimit, lastTypedAt: tab.lastTypedAt) }
        }
    }

    /// The tabs of the Personas in sidebar order, then the tabs of the private windows. The tool service lets a session reach a private window's tab only as its own agent tab or, for a session started in that private window, as one of that window's tabs (`userTabs(in:)`).
    var agentVisibleTabs: [Tab] {
        session.tabsInSidebarOrder.filter { !$0.isPrivate } + session.allTabs.filter(\.isPrivate)
    }

    /// A tab as the agents' service sees it.
    static func info(of tab: Tab) -> AgentTabInfo {
        AgentTabInfo(id: tab.id, spaceID: tab.spaceID, title: tab.displayTitle, url: tab.url, isLoading: tab.isLoading, canGoBack: tab.canGoBack, canGoForward: tab.canGoForward,
                     engine: tab.engineKind, agentOwnerID: tab.agentOwnerID, documentID: tab.documentID, isLoaded: tab.isLoaded, isPrivate: tab.isPrivate)
    }

    /// The results page of the search engine chosen in Settings ▸ General, which takes the terms in `q`.
    public var searchResultsAddress: AgentSearchResultsAddress? {
        AgentSearchResultsAddress(base: SearchEngine.current.resultsURL)
    }

    /// A Persona of its own named Agents, with one space and storage of its own on both engines (Persona rule 2), so it holds no sign-ins.
    public func makeAgentsPersona() -> UUID {
        session.addPersona(named: Self.agentsPersonaName).id
    }

    public func setAgentOnlyPersona(_ id: UUID?) {
        session.agentOnlyPersonaID = id
    }

    public func windowForSheet() -> NSWindow? {
        session.sidebarTarget().nsWindow
    }

    // MARK: Agent tabs

    /// Opens and follows an agent-owned tab, returning its current browser facts.
    public func openAgentTab(at url: URL, engine: EngineKind?, for owner: AgentTabOwner) -> AgentTabInfo? {
        guard !session.isQuitting else { return nil }
        let opened: Tab?
        if owner.isPrivate {
            opened = session.openPrivateAgentTab(url: url, engine: engine, owner: owner)
        } else if let privateID = owner.privateSessionID {
            opened = session.openAgentTab(url: url, engine: engine, owner: owner.id, inPrivateSession: privateID)
        } else {
            opened = session.openAgentTab(url: url, engine: engine, owner: owner.id, folderName: owner.folderName, in: owner.spaceID, hidden: owner.isHidden)
        }
        guard let tab = opened else { return nil }
        tab.hasNoTimeLimit = owner.hasNoTimeLimit
        follow(tab, owner: owner.id)
        return Self.info(of: tab)
    }

    public func navigate(_ tabID: UUID, _ navigation: AgentNavigation) {
        guard let tab = agentTab(tabID) else { return }
        let controller = tab.webContents.navigationController
        switch navigation {
        case .load(let url): controller.load(URLRequest(url: url))
        case .back: controller.goBack()
        case .forward: controller.goForward()
        case .reload: controller.reload()
        }
    }

    public func navigatePluginTab(_ tabID: UUID, _ navigation: AgentNavigation) -> Bool {
        guard let tab = session.allTabs.first(where: { $0.id == tabID && $0.agentOwnerID == nil }) else { return false }
        let controller = tab.webContents.navigationController
        switch navigation {
        case .load(let url): controller.load(URLRequest(url: url))
        case .back: controller.goBack()
        case .forward: controller.goForward()
        case .reload: controller.reload()
        }
        return true
    }

    public func closePluginTab(_ tabID: UUID) -> Bool {
        guard let tab = session.allTabs.first(where: { $0.id == tabID && $0.agentOwnerID == nil }) else { return false }
        return session.closeTab(tab, reason: .plugin)
    }

    public func closeAgentTab(_ tabID: UUID) {
        if session.agentExtensionPopups.popup(tabID) != nil { return session.agentExtensionPopups.close(tabID) }
        guard let tab = agentTab(tabID) else { return }
        closingTabID = tabID
        session.closeAgentTab(tab, reason: .user)
        closingTabID = nil
    }

    public func readableContent(of tabID: UUID, limit: Int, completion: @escaping (Result<EngineReadableContent, any Error>) -> Void) {
        if let popup = session.agentExtensionPopups.popup(tabID) { return popup.page.readableContent(limit: limit, completion: completion) }
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }) else { return completion(.failure(EngineReadableContentError.unreadable)) }
        tab.webContents.readableContentIncludingEnginePages(limit: limit, completion: completion)
    }

    /// Gives a hidden tab a viewport before running an agent page script.
    public func runPageScript(_ source: String, world: String, in tabID: UUID, completion: @escaping (Result<String?, any Error>) -> Void) {
        if let popup = session.agentExtensionPopups.popup(tabID) { return popup.page.executeJavaScript(source, inWorld: world, completion: completion) }
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }) else { return completion(.failure(EngineReadableContentError.unreadable)) }
        giveViewport(to: tab)
        tab.webContents.executeJavaScript(source, inWorld: world, completion: completion)
    }

    public func cookies(of tabID: UUID, completion: @escaping ([EngineCookie]) -> Void) {
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }), let runtime = session.runtime(of: tab) else { return completion([]) }
        runtime.browser.allCookies(completion: completion)
    }

    /// Gives a hidden tab a viewport before running an agent page script with the user's gesture.
    public func runPageScriptWithUserGesture(_ source: String, world: String, in tabID: UUID, completion: @escaping (Result<String?, any Error>) -> Void) {
        if let popup = session.agentExtensionPopups.popup(tabID) { return popup.page.executeJavaScript(source, inWorld: world, completion: completion) }
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }) else { return completion(.failure(EngineReadableContentError.unreadable)) }
        giveViewport(to: tab)
        tab.webContents.executeJavaScriptWithUserGesture(source, inWorld: world, completion: completion)
    }

    /// An extension's popup runs scripts in its main frame alone.
    public func pageFrames(of tabID: UUID, completion: @escaping ([EngineFrame]) -> Void) {
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }) else { return completion([]) }
        tab.webContents.subframes(completion: completion)
    }

    public func runPageScript(_ source: String, world: String, in tabID: UUID, frame: String, userGesture: Bool, completion: @escaping (Result<String?, any Error>) -> Void) {
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }) else { return completion(.failure(EngineReadableContentError.unreadable)) }
        giveViewport(to: tab)
        tab.webContents.executeJavaScript(source, inWorld: world, inFrame: frame, withUserGesture: userGesture, completion: completion)
    }

    public func answerSignIn(in tabID: UUID, user: String, password: String) -> Bool {
        // An agent tab, or a user's tab an in-app session may act in, whose sign-in waits for the agent only where its mode accepts dialogs (`Tab.dialogOwnerID`).
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }), tab.answerAgentSignIn(user: user, password: password) else { return false }
        session.prompts.dismiss(tabID: tabID) { $0 == .signIn }
        return true
    }

    /// An agent tab's, or a user's tab's an in-app session may act in, page question that waits for the agent (`Tab.waitingAgentDialog`).
    public func waitingDialog(in tabID: UUID) -> AgentWaitingDialog? {
        agentVisibleTabs.first { $0.id == tabID }?.waitingAgentDialog
    }

    public func answerDialog(in tabID: UUID, _ answer: AgentDialogAnswer) -> Bool {
        agentVisibleTabs.first { $0.id == tabID }?.answerAgentDialog(answer) ?? false
    }

    public func endSignIns(of ownerID: UUID) {
        session.agentSignIns.end(owner: ownerID)
    }

    /// Every tab's page questions that the owner's mode left to the user follow its new mode (`Tab.agentModeDidChange(owner:)`): its own agent tabs, and a user's tab its in-app session acts in.
    public func agentModeDidChange(ownerID: UUID) {
        for tab in agentVisibleTabs { tab.agentModeDidChange(owner: ownerID) }
    }

    public func setCookies(_ cookies: [EngineCookie], for tabID: UUID, completion: @escaping () -> Void) {
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }), let runtime = session.runtime(of: tab) else { return completion() }
        if tab.isPrivate { return runtime.browser.setCookies(cookies, completion: completion) }
        // The tab's own engine takes the write itself: a copy leaves out a cookie that matches what the stores last agreed on, even when the tab's page changed it since.
        session.setCookies(cookies, in: tab.personaID, engine: runtime.kind) { _ in completion() }
    }

    public func removeCookies(for tabID: UUID, where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping () -> Void) {
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }), let runtime = session.runtime(of: tab) else { return completion() }
        if tab.isPrivate { return runtime.browser.removeCookies(where: shouldRemove, completion: completion) }
        session.removeCookies(in: tab.personaID, where: shouldRemove) { _ in completion() }
    }

    /// Gives a hidden tab a viewport and captures its page or viewport.
    public func capture(_ tabID: UUID, fullPage: Bool, completion: @escaping (NSImage?) -> Void) {
        if let popup = session.agentExtensionPopups.popup(tabID) { return popup.page.captureViewport(completion: completion) }
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }) else { return completion(nil) }
        giveViewport(to: tab)
        if fullPage { tab.webContents.captureFullPage(completion: completion) } else { tab.webContents.captureViewport(completion: completion) }
    }

    /// The tool host checks access before using a tab's input; every tab runs the target check from document start. A page that no window shows goes into a window of its own that is never ordered in (`AgentInputWindows`), since trusted input needs a window, and stays there until a window of Arch shows it or it retires.
    public func trustedInput(of tabID: UUID) -> AgentTabInput? {
        if let popup = session.agentExtensionPopups.popup(tabID) { return popup.page.input.map { AgentTabInput(input: $0, zoomFactor: 1) } }
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }), let input = tab.webContents.input else { return nil }
        giveViewport(to: tab)
        AgentInputWindows.host(tab.webContents.view)
        return AgentTabInput(input: input, zoomFactor: tab.webContents.zoomFactor)
    }

    /// The longest an agent's call waits for a tab's page to load before it goes on with what the page has.
    static let pageLoadWait = 20.0

    public func loadPage(of tabID: UUID) async {
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }), !tab.isLoaded else { return }
        session.loadPage(of: tab)
        guard tab.isLoaded else { return }
        giveViewport(to: tab)
        var stopped: AnyCancellable?
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            var resumed = false
            let finish = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            // The page starts loading now or soon after; the call goes on when it next stops.
            stopped = tab.$isLoading.dropFirst().filter { !$0 }.first().sink { _ in finish() }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.pageLoadWait) { finish() }
        }
        stopped?.cancel()
    }

    /// A page whose view no window shows and has never been sized lays out in a viewport of nothing, where no element is visible or reachable, so it gets the size of the front window's content first.
    func giveViewport(to tab: Tab) {
        let view = tab.webContents.view
        guard view.window == nil || AgentInputWindows.hosts(view), view.frame.width < 1 || view.frame.height < 1 else { return }
        let size = session.lastMainWindow?.nsWindow?.contentView?.bounds.size ?? NSSize(width: 1280, height: 800)
        view.setFrameSize(NSSize(width: max(size.width, 800), height: max(size.height, 600)))
    }

    /// A private window's session ID stands in for a Persona there, as `BrowserWindowModel.personaID` does: its user's tabs are that private window's, and no Persona's include a private tab. Only a private window the user opened counts; an agent's private window has no user's tabs.
    public func userTabs(in personaID: UUID) -> [AgentTabInfo] {
        if session.isUserPrivateSession(personaID) {
            return session.tabs.filter { $0.privateSessionID == personaID && $0.agentOwnerID == nil }.map(Self.info(of:))
        }
        return session.tabsInSidebarOrder.filter { !$0.isPrivate && $0.agentOwnerID == nil && $0.personaID == personaID }.map(Self.info(of:))
    }

    public func hasPrivatePluginSession(_ id: UUID) -> Bool { session.hasPrivateSession(id) }

    public func privateTabs(in sessionID: UUID) -> [AgentTabInfo] {
        guard session.hasPrivateSession(sessionID) else { return [] }
        return session.tabs.filter { $0.privateSessionID == sessionID }.map(Self.info(of:))
    }

    /// Whether the private window that the user opened with this session is open; an agent's private window is no place for a session of its own.
    public func hasPrivateSession(_ id: UUID) -> Bool {
        session.isUserPrivateSession(id)
    }

    public func privateSessionOrigin(_ id: UUID) -> (personaID: UUID, spaceID: UUID?)? {
        guard session.isUserPrivateSession(id) else { return nil }
        return session.privateOrigin(of: id).map { ($0, session.privateOriginSpace(of: id)) }
    }

    /// Shows a tab by the rule a step's tab button follows (`BrowserWindowModel.showAgentTab(_:)`): a small window's tab brings its small window forward, since the main window selecting it would close that window and leave the tab out of every list; any other tab is selected in the front main window, which comes forward. A tab that has closed shows nothing.
    public func showTab(_ tabID: UUID) {
        guard !session.isQuitting else { return }
        let tabID = session.agentExtensionPopups.shownTabID(for: tabID)
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }) else { return }
        if tab.isPrivate {
            let window = session.windows.first { $0.privateSessionID == tab.privateSessionID && $0.privateTabs.contains { $0.id == tab.id } }
            window?.selectTab(tabID)
            window?.nsWindow?.makeKeyAndOrderFront(nil)
            return
        }
        let window = session.sidebarTarget()
        window.showAgentTab(tabID)
        if !tab.isInSmallWindow { window.nsWindow?.makeKeyAndOrderFront(nil) }
    }

    public func internalPageAddress(_ text: String) -> String? {
        InternalPage(address: text)?.address
    }

    public func showInternalPage(_ text: String) -> String? {
        guard !session.isQuitting, let page = InternalPage(address: text) else { return nil }
        let window = session.sidebarTarget()
        window.showInternalPage(page)
        window.nsWindow?.makeKeyAndOrderFront(nil)
        return page.address
    }

    /// `hand_to_user`'s `showTab`: a tab the front main window selects comes back with what that window showed before, its tab and space, once the step ends, unless the window has left the handed tab meanwhile; a remembered tab that closed or moved to a small window stays where it is. A small window's or private window's tab, and a tab the window already showed, need no restore.
    public func showTabRestorably(_ tabID: UUID) -> (@MainActor () -> Void)? {
        guard !session.isQuitting else { return nil }
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }), !tab.isPrivate, !tab.isInSmallWindow else {
            showTab(tabID)
            return nil
        }
        let window = session.sidebarTarget()
        let previous = window.selectedTab, previousSpaceID = window.currentSpaceID
        window.showAgentTab(tabID)
        window.nsWindow?.makeKeyAndOrderFront(nil)
        guard previous !== tab, window.selectedTab === tab else { return nil }
        let revision = window.selectionRevision
        return { [weak self, weak window, weak tab, weak previous] in
            guard let self, !self.session.isQuitting, let window, let tab,
                  self.session.windows.contains(where: { $0 === window }),
                  window.selectionRevision == revision, window.shownSelectedTab === tab,
                  let space = self.session.spaces.first(where: { $0.id == previousSpaceID }) else { return }
            let target = previous.flatMap { old in
                self.session.allTabs.first {
                    $0 === old && !$0.isInSmallWindow && $0.personaID == space.resolvedPersonaID &&
                    ($0.spaceID == nil || $0.spaceID == space.id) && !window.isShownInAnotherWindow($0)
                }
            }
            window.currentSpaceID = space.id
            window.selectTab(target?.id)
        }
    }

    /// `hand_to_user` on an agent tab, which keeps its folder and its place there throughout: `.smallWindow` shows it in a small window of its own (`BrowserSession.showAgentTabInSmallWindow(_:)`), whose closing the returned closure does once the step ends, unless the user moved or closed the tab meanwhile; `.agentPanel` shows it in the front main window's agent panel (`BrowserSession.showAgentTabInAgentPanel(_:in:)`), in the conversation of the session that hands it over, whose hold the closure ends, putting the tab back from a small window if the panel's Open in Small Window moved it there. Nil for `.mainWindow` and any other tab.
    /// A second hand-off of a tab that one already holds, as an outside client's second `hand_to_user`, shares it: the tab stays where the first put it, and only the last to end puts it back (`handOffs`).
    public func handAgentTab(_ tabID: UUID, to place: AgentHandOffPlace) -> (@MainActor () -> Void)? {
        guard !session.isQuitting else { return nil }
        if handOffs[tabID] != nil {
            handOffs[tabID]?.count += 1
            return endingHandOff(of: tabID)
        }
        guard let putBack = takeAgentTab(tabID, to: place) else { return nil }
        handOffs[tabID] = (1, putBack)
        return endingHandOff(of: tabID)
    }

    /// Whether a window is on screen, where the user can follow its agent panel.
    private func isOnScreen(_ window: BrowserWindowModel) -> Bool {
        window.nsWindow?.isVisible == true && window.nsWindow?.isMiniaturized == false
    }

    /// The hand-offs that wait on each agent tab, with how the first puts the tab back.
    private var handOffs: [UUID: (count: Int, putBack: @MainActor () -> Void)] = [:]

    /// Ends one hand-off of the tab, once: the last to end puts the tab back.
    private func endingHandOff(of tabID: UUID) -> @MainActor () -> Void {
        var ended = false
        return { [weak self] in
            guard !ended, let self, var entry = self.handOffs[tabID] else { return }
            ended = true
            entry.count -= 1
            guard entry.count == 0 else { self.handOffs[tabID] = entry; return }
            self.handOffs[tabID] = nil
            entry.putBack()
        }
    }

    private func takeAgentTab(_ tabID: UUID, to place: AgentHandOffPlace) -> (@MainActor () -> Void)? {
        guard let tab = session.tabs.first(where: { $0.id == tabID }) else { return nil }
        switch place {
        case .mainWindow:
            return nil
        case .smallWindow:
            let folderID = tab.folderID, spaceID = tab.spaceID
            guard let window = session.showAgentTabInSmallWindow(tab) else { return nil }
            return { [weak self, weak tab, weak window] in
                guard let self, let tab, let window else { return }
                self.session.returnAgentTab(tab, from: window, folderID: folderID, spaceID: spaceID)
            }
        case .agentPanel:
            // A window that shows the session's panel already, on screen, takes the page into the panel where the user follows the session, without taking focus or bringing a window forward. Otherwise the front main window's panel takes it and it opens expanded over the page area with Peek's interaction, in front of the user, who closes it back into the panel.
            let showing = tab.agentOwnerID.flatMap { owner in
                session.windows.first { $0.kind == .main && !$0.isPrivate && $0.agentPanel == .session(owner) && isOnScreen($0) }
            }
            let window = showing ?? session.sidebarTarget()
            let folderID = tab.folderID, spaceID = tab.spaceID
            guard session.showAgentTabInAgentPanel(tab, in: window, focusesPage: showing == nil) else { return nil }
            if showing == nil {
                window.nsWindow?.makeKeyAndOrderFront(nil)
                window.expandAgentPage(tab, from: nil)
            }
            // The panel's Open in Small Window may have moved the tab meanwhile, and the step's end then puts it back from there.
            return { [weak self, weak tab, weak window] in
                guard let self, let tab else { window?.releaseAgentPanelTab(tabID); return }
                self.session.endAgentPanelHandOff(of: tab, in: window, folderID: folderID, spaceID: spaceID)
            }
        }
    }

    /// The user keeps a private window's agent tab, whose owner hears of it as of any tab the user takes over.
    func keepPrivateTab(_ tab: Tab) {
        guard let owner = tab.privateAgentOwnerID else { return }
        tab.objectWillChange.send()
        tab.privateAgentOwnerID = nil
        followed[tab.id] = nil
        // The window is the user's once it holds no agent's tab, so that what they open there shares its session.
        if !session.tabs.contains(where: { $0.privateSessionID == tab.privateSessionID && $0.privateAgentOwnerID != nil }) {
            for window in session.windows where window.privateSessionID == tab.privateSessionID { window.privateOwnerID = nil }
        }
        agentTabDidReport?(owner, tab.id, .takenOver)
    }

    /// A finished hook leaves its tabs for the user, preserving each private tab's isolated context.
    public func releaseAgentTabs(of ownerID: UUID) {
        for folder in session.folders where folder.agentSessionID == ownerID { session.keepTabs(ofFolder: folder.id) }
        for tab in session.tabs where tab.privateAgentOwnerID == ownerID {
            tab.objectWillChange.send()
            tab.privateAgentOwnerID = nil
            followed[tab.id] = nil
        }
        for window in session.windows where window.privateOwnerID == ownerID {
            // Empty windows still belong to the download cleanup path.
            guard let first = window.privateTabs.first else { continue }
            window.privateOwnerID = nil
            guard !session.isQuitting, let native = window.nsWindow, !native.isVisible, !native.isMiniaturized else { continue }
            if window.selectedTabID == nil { window.selectTab(first.id) }
            native.orderBack(nil)
        }
    }

    /// Lists downloads started by this owner's allowed source tabs, including its private sessions, without matching unrelated downloads of the same address.
    public func agentDownloads(of ownerID: UUID) -> [AgentDownloadInfo] {
        let tabs = downloadTabsByOwner[ownerID] ?? []
        return (session.downloads + session.privateDownloads).filter { $0.sourceTabID.map(tabs.contains) ?? false }
            .map { AgentDownloadInfo(name: $0.filename, completedBytes: $0.completedBytes, totalBytes: $0.totalBytes, state: $0.state, sourceTabID: $0.sourceTabID) }
    }

    public func appName(forOpening url: URL) -> String? {
        NSWorkspace.shared.urlForApplication(toOpen: url).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
    }

    public func openExternally(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    public func showOutsideCard(_ approval: AgentApproval) {
        guard !session.isQuitting else { return }
        // The page of the tab it names shows it while a window shows that tab (`AgentOutsideCardLayer`).
        if let tabID = approval.tabID, let tab = session.allTabs.first(where: { $0.id == tabID }), session.window(showing: tab) != nil { return }
        session.outsideCardWindowID = session.sidebarTarget().id
    }

    public func focusHandedTab(_ tabID: UUID) {
        guard !session.isQuitting else { return }
        guard let tab = session.allTabs.first(where: { $0.id == tabID }), let window = session.window(showing: tab) else { return }
        if window.selectedTabID != tabID { window.selectTab(tabID) }
        if let nsWindow = window.nsWindow {
            if nsWindow.isMiniaturized { nsWindow.deminiaturize(nil) }
            nsWindow.makeKeyAndOrderFront(nil)
        }
        NSApp.activate()
        window.focusPage()
    }

    public func searchHistory(_ query: String, limit: Int, in persona: UUID) async -> [AgentHistoryPage] {
        await session.history.suggestions(for: query, limit: limit, in: persona).map { AgentHistoryPage(url: $0.url, title: $0.title) }
    }

    /// An open tab that an agent folder holds.
    private func agentTab(_ id: UUID) -> Tab? {
        session.allTabs.first { $0.id == id && $0.agentOwnerID != nil }
    }

    /// Follows an agent tab's folder, so that the owner hears when the user takes the tab over: by moving it out of the folder, deleting the folder, or keeping its tabs. The tab's next documents then run the target check only while an agent folder still holds it.
    private func follow(_ tab: Tab, owner: UUID) {
        if tab.isPrivate {
            followed[tab.id] = (owner, AnyCancellable {})
            return
        }
        let tabID = tab.id
        let observer = tab.$folderID.combineLatest(session.$folders)
            .dropFirst()
            .sink { [weak self] folderID, folders in
                guard folders.first(where: { $0.id == folderID })?.agentSessionID != owner else { return }
                // Published values arrive before storage changes. Deliver the takeover afterwards, even if the user immediately closes their tab.
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self, self.followed[tabID]?.owner == owner else { return }
                        self.followed[tabID] = nil
                        if let tab = self.agentVisibleTabs.first(where: { $0.id == tabID }) {
                            let plugins = self.session.plugins(in: tab.personaID).contributions.pageScripts
                            tab.webContents.setPageScripts(TabUnloading.pageScripts(withPluginScripts: plugins, inAgentTab: tab.agentOwnerID != nil, engineDefaults: EngineDefaultStyles.pageScript(for: tab, in: self.session.userDefaults)) + self.session.agentNetwork.pageScripts(for: tab))
                        }
                        self.agentTabDidReport?(owner, tabID, .takenOver)
                    }
                }
            }
        followed[tab.id] = (owner, observer)
    }
}

extension BrowserAgentHost: AgentTabMonitor {
    /// Also for a private window's tab, which a session started in that window may have been given.
    func userDocumentDidEnd(in tabID: UUID, document: UUID) {
        userDocumentDidEnd?(tabID, document)
    }

    func userTabAddressDidChange(_ tabID: UUID) {
        userTabAddressDidChange?(tabID)
    }

    func agentTab(_ tab: Tab, owner: UUID, mayLoad url: URL, kind: AgentLoadKind) -> Bool {
        agentTabMayLoad?(owner, tab.id, url, kind) ?? false
    }

    /// Records an approved agent-tab download so the owner can list it later.
    func agentTab(_ tab: Tab, owner: UUID, mayDownload url: URL) -> Bool {
        guard agentTabMayDownload?(owner, tab.id, url) == true else { return false }
        downloadTabsByOwner[owner, default: []].insert(tab.id)
        return true
    }

    func agentTab(_ tab: Tab, owner: UUID, decides step: AgentPolicyStep) -> AgentDecision {
        agentTabDecides?(owner, tab.id, step) ?? (step == .permissionRequest ? .deny(.p8) : .leaveToUser(.p9))
    }

    func agentTab(_ tab: Tab, owner: UUID, choosesFiles chooser: AgentFileChooser) {
        guard let agentTabChoosesFiles else { return chooser.deny() }
        agentTabChoosesFiles(owner, tab.id, chooser)
    }

    /// Follows a newly opened popup, then forwards the tab's report to the agent service.
    func agentTab(_ tab: Tab, owner: UUID, didReport report: AgentTabReport) {
        if case .opened(let openedID) = report, let opened = session.tabs.first(where: { $0.id == openedID }) { follow(opened, owner: owner) }
        agentTabDidReport?(owner, tab.id, report)
    }

    func agentTabDidClose(_ tab: Tab, owner: UUID) {
        guard followed.removeValue(forKey: tab.id) != nil, closingTabID != tab.id else { return }
        agentTabDidReport?(owner, tab.id, .closed)
    }
}

// MARK: - Names from outside clients

extension BrowserAgentHost: AgentTabNaming {
    /// An outside client's or its run's `rename_tab`: the suggested name under `BrowserHooks.suggest(_:for:to:applying:)`, whose title change names the client's grant as its cause.
    public func suggestName(_ name: String?, forTab id: UUID, showing document: URL, byGrant grant: UUID, applying: Bool) -> Bool {
        guard let tab = session.tabs.first(where: { $0.id == id && !$0.isPrivate }) else { return false }
        return session.events.withCause(BrowserEventCause(origin: .outsideClient(grant: grant))) { BrowserHooks.suggest(name, for: document, to: tab, applying: applying) }
    }

    public func committedAddress(ofTab id: UUID) -> URL? {
        session.tabs.first { $0.id == id && !$0.isPrivate }?.committedURL
    }
}
