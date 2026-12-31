// A browser window's state and commands live here. A main window shows a space, selected tab and split view, internal or fullscreen page, preview, reader, question popover, and prompt cards.
// It also holds the palette, find, renaming, region capture, tab switcher, docked developer tools, and sharing. A small window shows only its one tab.
// The session owns Personas, spaces, favorites, tabs, folders, split views, closed tabs, downloads, pending prompts, reader conversations, engines, and persistence.
import Agent
import AI
import AppKit
import ARCHEngine
import Combine
import Controls
import Foundation
import History
import PDFKit
import Plugins
import SwiftUI
import UniformTypeIdentifiers

/// Whether a browser window has a sidebar or shows a single tab on its own.
public enum BrowserWindowKind {
    /// A window with the sidebar. `session.json` keeps the main windows.
    case main
    /// A window without a sidebar for one tab, which `session.json` does not keep. It opens for a link from another app while Arch is in the background, for a page that a small window's page or preview opens, and for an extension's `windows.create`. Its tab stays out of its space's list until it moves to a main window, and the window closes with the tab.
    case small
}

/// The state of one browser window: what it shows and what the user is doing in it. Its commands read and change the user's data through the session.
@MainActor public final class BrowserWindowModel: ObservableObject {
    unowned let session: BrowserSession
    /// The swipe between spaces under way in the sidebar.
    let spaceSwipe = SpaceSwipe()
    /// The window's identity in `session.json`, which it keeps across launches.
    let id: UUID
    public let kind: BrowserWindowKind
    public let privateSessionID: UUID?
    /// An agent-owned private window never shares storage with tabs opened by the user or another agent.
    @Published var privateOwnerID: UUID?
    public var isPrivate: Bool { privateSessionID != nil }
    public var privateTabs: [Tab] {
        guard let privateSessionID else { return [] }
        return session.tabs.filter { $0.privateSessionID == privateSessionID && ($0.privateWindowID == nil || $0.privateWindowID == id) }
    }
    /// The AppKit window, set when it is created. Window sheets, printing, export, and sharing use it.
    public weak var nsWindow: NSWindow?
    private var recentPreviewSourceClick: (point: CGPoint, timestamp: TimeInterval, windowNumber: Int)?
    /// The window's frame outside full screen, in screen coordinates: the saved one, where the window opens, then the one the window controller records as the window moves and resizes. `nil` until the window opens, when the window has no saved frame.
    var restorableFrame: CGRect?

    // MARK: State: what the window shows

    /// The space the sidebar shows. A small window has no sidebar; its current space is the space its tab moves to, whose tint it shows.
    @Published public var currentSpaceID: UUID {
        didSet {
            if oldValue != currentSpaceID {
                selectionRevision += 1
                resetNumberShortcutScope()
                closeSidebarPanel()
            }
        }
    }
    /// The selected tab, or nil for the empty page. Only `selectTab(_:)` changes it, because a selection does more than show the tab.
    @Published public private(set) var selectedTabID: UUID?
    /// Leaving a handed tab and returning to it is a new choice, even if the final IDs match.
    private(set) var selectionRevision = 0
    /// Each window remembers its selected item separately for every space of each Persona.
    private enum SpaceSelection {
        case favorite(UUID), tab(UUID), empty
    }
    private var spaceSelections: [Persona.ID: [Space.ID: SpaceSelection]] = [:]
    /// Republishes the selected tab's changes, so that views that read the tab through the window refresh.
    private var selectedTabObserver: AnyCancellable?
    private var findDocumentObserver: AnyCancellable?
    /// Command-number stays inside a folder until Command is released.
    @Published private(set) var numberShortcutFolderID: UUID?
    private var commandKeyObserver: AnyCancellable?
    /// The tabs whose pages the window shows, left to right: its selected tab and each other pane of its split view that no other window shows. At most one window shows a tab (window rule 1), because a page's view has one superview. The list under Panes and split view tells it from the window's other lists of panes.
    @Published private(set) var shownTabIDs: [UUID] = [] {
        // Other windows read which tabs this window shows, as when they pick a tab to select or a pane to show, so the session announces the change too.
        willSet { session.objectWillChange.send() }
    }
    /// `hand_to_user`'s agent tab that the agent panel holds while the user acts in it, shown in the owner's conversation above the hand-off card. The panel counts as a place that shows the tab (window rules 1 to 3): and a pane that selects it shows the placeholder.
    @Published private(set) var agentPanelTabID: UUID? {
        willSet { session.objectWillChange.send() }
    }
    /// Whether the panel shows that tab's page now; false once an explicit selection took the tab elsewhere (window rule 2), where the panel shows the placeholder with Bring Back.
    @Published private(set) var agentPanelShowsTab = false {
        willSet { session.objectWillChange.send() }
    }
    /// The last look of each tab this window shows a placeholder for, dimmed under the placeholder's notice. Only those tabs keep one: it goes once the tab comes back, leaves the window's panes and panel, or closes.
    @Published private(set) var shownElsewhereImages: [UUID: NSImage] = [:]
    /// The last look of the docked developer tools of each tab whose placeholder this window shows beside them, taken as the page's is (`placeholderCoversTools`).
    @Published private(set) var shownElsewhereToolsImages: [UUID: DevToolsStill] = [:]
    /// The placeholder over the page and the docked tools' place as one (`placeholderCoversTools`), and as it leaves from there once the page is back: the tab's pane drives it, and the page area draws its dim and notice over both.
    @Published var toolsCover: ToolsCover? {
        didSet {
            // Keep the outgoing cover's own still through its departure, then release it.
            if let oldValue, oldValue.tabID != toolsCover?.tabID { dropUnusedShownElsewhereImages() }
        }
    }
    /// The tab this window selected while another window keeps its page until its last look is captured (`BrowserSession.release(_:except:then:)`); it keeps showing the panes it showed meanwhile (`panesUntilArrival`).
    @Published var arrival: (id: UUID, tabID: UUID)?
    var arrivingTabID: UUID? { arrival?.tabID }
    /// When Chromium moves between windows it drops the old surface before submitting its first frame in the new window. Keep this window's current pane in place until that frame is available.
    private(set) var pageLayer = UUID()
    struct FrozenCover {
        let page: NSImage
        let tools: DevToolsStill
        let phase: ShownElsewhereView.Phase
    }
    @Published private(set) var previousPane: (layer: UUID, tab: Tab, cover: FrozenCover?, frames: FrameWaiter?)? {
        didSet {
            oldValue?.frames?.stop()
            if previousPane == nil { pendingReveal = nil }
        }
    }
    private var pendingReveal: FrameWaiter? {
        didSet { oldValue?.stop() }
    }
    /// The most recent transfer out of this window, used to discard a late capture from an earlier one.
    var lastTransferID: UUID?

    /// The tab whose page this window is about to give up to another window: its pane, and the docked tools' place with it, show the page's still over the page already, sharp, before the page leaves (`coverBeforeGivingUp(_:lastLook:toolsLook:then:)`). The page's views leave the window at once, while a still that comes in with them draws only a few frames later.
    @Published private(set) var leavingTabID: UUID?
    /// What lets the page go once its still is on screen, with the wait for that.
    private var leaving: (id: UUID, proceed: () -> Void, frames: FrameWaiter?)?
    /// Whether a request to focus the page came while the selected tab was on its way, so the page takes the focus once it arrives.
    private var focusesArrivingPage = false
    /// The internal page that the selected tab shows: an ordinary page of the tab, loaded from the app's bundle (`InternalPage.url`), which the address pill, the window's title, and the palette name by its address.
    public var internalPage: InternalPage? { InternalPage(url: selectedTab?.url) }
    /// The tab whose page fills the window in fullscreen. Only engines that leave the transition to the app report it; WebKit shows fullscreen in its own window. The other panes of a split view leave the screen meanwhile, and their prompts wait until the panes return.
    @Published public private(set) var fullscreenTabID: UUID? {
        // A page in fullscreen takes the docked sidebar off the screen, and a sidebar panel's page ends with it.
        didSet { if fullscreenTabID != nil { closeSidebarPanel() } }
    }
    /// The page in the preview panel over the page area, or nil while no panel shows. Its web contents belongs to no tab.
    @Published private(set) var preview: PagePreview?
    /// The previews under `preview`, bottom first: each opened the popup above it, which shows in the panel until it closes and the one under it shows again. Their pages stay open, so a popup can report back to its opener.
    private var coveredPreviews: [PagePreview] = []
    /// The popups of a tab's page that wait while no window shows them over their tab, by the tab's ID, bottom first, with their pages open; the panel of the window that shows the tab selected shows them again (`PagePreview.hostTab`). The session keeps them, so they follow their tab to another window.
    private var parkedPopups: [UUID: [PagePreview]] {
        get { session.parkedPopups }
        set { session.parkedPopups = newValue }
    }
    /// User dismissal fades the panel before its live page closes. Programmatic teardown stays immediate.
    @Published private(set) var isPreviewDismissing = false
    private var previewDismissal: DispatchWorkItem?
    private var previewDismissalReleasedFocus = false
    /// Hiding the sidebar closes a sidebar panel: its page ends with the docked column, and the floating card does not take it over.
    @Published public var isSidebarVisible = true {
        didSet { if !isSidebarVisible { closeSidebarPanel() } }
    }
    /// The selected library tab. Each window keeps its choice; new windows and launches use the last saved choice.
    @Published var libraryTab: LibraryTab {
        didSet {
            session.userDefaults.set(libraryTab.rawValue, forKey: LibraryTab.defaultsKey)
            if isLibraryVisible && libraryTab == .downloads { session.markDownloadsSeen() }
        }
    }
    /// Requests focus in the library's history search without changing its query.
    @Published private(set) var libraryHistorySearchRequest = 0
    /// The current Persona's history state survives replacement of the sidebar's view host.
    private var retainedLibraryHistory: LibraryHistoryModel?
    /// Opening the library marks downloads as seen only when Downloads is selected.
    @Published public var isLibraryVisible = false {
        didSet {
            if isLibraryVisible {
                if libraryTab == .downloads { session.markDownloadsSeen() }
                closeSidebarPanel()
            }
        }
    }
    /// A plugin panel shown in place of the current space's tab list.
    @Published private(set) var sidebarPanel: SidebarPluginPanel?
    private var sidebarPanelObserver: AnyCancellable?
    /// Whether the page reader shows beside the page.
    @Published public private(set) var isPageReaderVisible = false
    /// What the agent panel shows in the trailing column in place of the page reader, or nil while it is hidden; only one of the two shows.
    @Published public private(set) var agentPanel: AgentPanelContent? {
        // The page the panel held goes back with the panel.
        didSet { if agentPanel == nil, let id = agentPanelTabID { releaseAgentPanelTab(id) } }
    }
    /// Whether the agent panel shows its sidebar of earlier conversations beside the composer or the conversation.
    @Published public internal(set) var showsAgentConversations = false
    /// Unsubmitted tasks belong to this window and their original spaces.
    private var agentDrafts: [Space.ID: AgentComposerContext] = [:]
    /// The Arch Changes proposal drafts, one per space, kept apart from `agentDrafts` so a proposal never replaces or resumes as the space's own task.
    private var featureDrafts: [Space.ID: AgentComposerContext] = [:]
    private var draftSpaceObserver: AnyCancellable?
    /// The question popover over the selected tab's page while it is open. It closes when another tab is selected or the tab loads another page.
    @Published private(set) var pageQuestion: PageQuestion?
    /// Where the selected tab's developer tools show, on the side and at the sizes of the session's shared dock settings.
    public let devToolsDock: DevToolsDock
    /// What tells the window that its tools' colors may have changed (`followDeveloperToolsColors()`).
    private var toolsColorObservers: Set<AnyCancellable> = []
    private var updatesToolsColorsSoon = false
    /// The file icons that fly from a page to the library button as downloads start (`DownloadFlight`).
    let downloadFlights = ArchFlightCenter(fallbackEnd: DownloadFlight.fallbackEnd(in:))
    /// Arch's questions about the whole window, which show as cards over it (`WindowCards`).
    let windowCards = WindowCardQueue()
    /// The room the tab-in-use banner keeps at the top of each pane, below which the pane's prompt card hangs (`PaneTopClearances`).
    let paneTopClearances = PaneTopClearances()

    /// Whether the window shows a sheet, such as the print panel, or one of Arch's window cards, which another sheet or card would wait behind.
    public var showsSheetOrCard: Bool {
        nsWindow?.attachedSheet != nil || WindowCards.isShowing(on: nsWindow)
    }

    // MARK: State: what the user does in the window

    /// `nil` when the command palette is hidden.
    @Published var siteRuleToast: SiteRuleToast?
    @Published public var commandPaletteMode: CommandPaletteMode? {
        // However the palette closes, the developer tools it prepared out of sight end with it.
        didSet { if commandPaletteMode == nil { endDevToolsCommandSearch() } }
    }
    /// The tab whose developer tools this window's palette prepared for a command search (`beginDevToolsCommandSearch()`), until the search ends.
    private var commandSearchTab: Tab?
    /// Counts palette openings and mode changes so each gets a fresh view.
    @Published public private(set) var commandPaletteGeneration = 0
    /// Where the open palette came from, which sets the direction it appears from.
    @Published public private(set) var commandPaletteOrigin = CommandPaletteOrigin.keyboard
    @Published public private(set) var isFindBarVisible = false
    /// Whether Find's shortcut was pressed once and waits for a second press (New Agent Task), during which the find bar shows collapsed to its magnifier at its corner; Find then grows it into the bar.
    @Published public private(set) var isFindPending = false
    /// Whether the closed find bar is still on its way out: the whole bar moves back out past the page's trailing edge, the side it came from, as it fades.
    @Published public private(set) var isFindBarLeaving = false
    /// Counts the find bar's closings and openings, so that the end of an earlier closing does nothing.
    private var findBarClosings = 0
    /// Counts the requests to focus the find bar's field, one for each time the bar opens.
    @Published public private(set) var findBarFocusRequests = 0
    /// The text in the find bar. Each change searches the selected tab while the bar is visible.
    @Published public var findText = "" {
        didSet { if findText != oldValue { runFind(forward: true) } }
    }
    /// The last search's result, which stays while the search for a changed `findText` is on its way, so that the bar does not blink as the user types. `nil` while no search has finished.
    @Published public private(set) var findResult: EngineFindResult?
    /// The text that `findResult` answers.
    private var findResultText = ""
    /// Advances with each search, so that only the latest search's result shows: an earlier one, as from the tab selected before, can arrive after it.
    private var findGeneration = 0
    /// The space whose name is being edited in the sidebar.
    @Published public var renamingSpaceID: UUID?
    /// The tab whose name is being edited in the sidebar.
    @Published public var renamingTabID: UUID?
    /// The folder whose name is being edited in the sidebar.
    @Published public var renamingFolderID: UUID?

    /// The tab whose page shows the region capture overlay, from Capture Region until the user drags out a region or cancels.
    @Published public private(set) var regionCaptureTabID: UUID?
    /// The tab whose prompt card has the keyboard focus, which the card's layer sets (`PanePromptLayer`).
    @Published var focusedPromptTabID: UUID?
    /// Counts the requests for the selected tab's card to take the focus, as `focusPage()` makes while the card shows.
    @Published private(set) var promptFocusRequests = 0
    /// The fields over the selected tab's page that have the keyboard focus, as they report it (`PageField`), which a card over that page counts as the page's.
    @Published private(set) var focusedPageFields: Set<PageField> = []

    /// Tab identifiers in the order the tabs were last selected, most recent first. Tabs not selected since launch are missing.
    private var activationOrder: [UUID] = []
    /// The tab the switcher highlights, which releasing Control selects. `nil` while the switcher is hidden.
    @Published public private(set) var tabSwitcherHighlightID: UUID?

    /// Set while the selected page renders as PDF for Print or Export as PDF, so a second request cannot start another.
    private var isRenderingPDF = false

    /// The share button in the address pill, set when it joins the window.
    weak var shareButtonView: NSView?
    /// The site settings button in the address pill, which web extensions' popups point at, set when it joins the window.
    weak var siteSettingsButtonView: NSView?
    /// The sidebar's or the small window's Back, Forward, and Reload, which act on the preview while one shows, so a click on them leaves it open. Set when they join the window.
    weak var navigationButtonsView: NSView?
    /// The picker holds its delegate weakly, so the last one stays here until the next share.
    private var sharePicker: PageSharePicker?

    /// A window of `kind` as `record` describes it: its ID, space, sidebar, and frame. The session selects its tab once the window exists.
    init(session: BrowserSession, record: SessionSnapshot.WindowRecord, kind: BrowserWindowKind, privateSessionID: UUID? = nil, privateOwnerID: UUID? = nil) {
        self.session = session
        // The library tab comes from the session's defaults and the dock follows the session's dock settings: the standard defaults and the shared settings in the app.
        libraryTab = LibraryTab(rawValue: session.userDefaults.string(forKey: LibraryTab.defaultsKey) ?? "") ?? .downloads
        devToolsDock = DevToolsDock(settings: session.devToolsDockSettings)
        id = record.id
        self.kind = kind
        self.privateSessionID = privateSessionID
        self.privateOwnerID = privateOwnerID
        currentSpaceID = record.currentSpaceID
        isSidebarVisible = record.isSidebarVisible
        restorableFrame = record.frame
        commandKeyObserver = CommandKeyState.shared.$isCommandDown.dropFirst().sink { [weak self] isDown in
            if !isDown { self?.resetNumberShortcutScope() }
        }
        draftSpaceObserver = session.$spaces.dropFirst().sink { [weak self] spaces in
            guard let self, !agentDrafts.isEmpty || !featureDrafts.isEmpty else { return }
            // A private window's draft belongs to its private session, which no space change touches.
            let isKept: (Space.ID, AgentComposerContext) -> Bool = { spaceID, draft in
                draft.privateSessionID != nil || spaces.contains { $0.id == spaceID && $0.resolvedPersonaID == draft.personaID }
            }
            agentDrafts = agentDrafts.filter { isKept($0.key, $0.value) }
            featureDrafts = featureDrafts.filter { isKept($0.key, $0.value) }
            if case .composer(let draft) = agentPanel,
               (draft.isFeatureRequest ? featureDrafts : agentDrafts)[draft.spaceID] == nil { hideAgentPanel() }
        }
        followDeveloperToolsColors()
    }

    // MARK: Selection

    // A redraw asks for the same selection from many controls. Recheck the slot on
    // each read so a move, close or replacement never returns a previous tab.
    private var selectedTabIndex: Int?
    public var selectedTab: Tab? {
        guard let id = selectedTabID else { return nil }
        let tabs = session.tabs
        if let index = selectedTabIndex, tabs.indices.contains(index), tabs[index].id == id {
            return tabs[index]
        }
        selectedTabIndex = tabs.firstIndex { $0.id == id }
        if let index = selectedTabIndex { return tabs[index] }
        return session.favoriteTabs.values.first { $0.id == id }
    }

    /// Selects the tab `id`, or the empty page for nil, and does what a selection does, in this order (`docs/windows-personas.md`, `BrowserWindowModel`). Selecting the tab already selected runs every step except the end of step 2.
    ///
    /// 1. Every other window that shows the tab gives it up (window rule 2): a main window keeps it selected behind a placeholder (open decision 5), and a small window closes. Then the window shows the tab. Selecting the tab already selected behind a placeholder takes it back so.
    /// 2. The window leaves another tab's page fullscreen, stamps the tab's activation, clears its unread dot, follows its space, and, while the agent panel shows an outside client, switches it to the client that owns the newly selected agent tab. Only for another tab, the command palette, the search, and the question popover, which belong to the old tab's page, close.
    /// 3. The session updates the focused tab.
    /// 4. The docked developer tools follow the tab.
    /// 5. The window republishes the tab's changes, the popups of a tab's page in Peek wait while another tab is selected and show again with their tab (`followPopupHost()`), and keyboard focus leaves another pane of the split view.
    ///
    /// The prompts of the tabs that left the screen wait, and the panes that show a tab with a prompt show its card (`PanePromptLayer`). Step 1 can close another window, so every step reads the selection as it is when the step runs, not `id`.
    public func selectTab(_ id: UUID?) {
        if let id, let tab = session.allTabs.first(where: { $0.id == id }), tab.privateSessionID != privateSessionID { return }
        // A tab this window's agent panel shows moves to the pane, as from another window (window rule 2).
        if let tab = session.allTabs.first(where: { $0.id == id }), showsInAgentPanel(tab) { giveUpFromAgentPanel(tab) }
        if let tab = session.allTabs.first(where: { $0.id == id }),
           tab.personaID != personaID || (tab.spaceID != nil && tab.spaceID != currentSpaceID) {
            rememberSpaceSelection()
        }
        let previousID = selectedTabID
        let outgoing = previousID != id ? frozenCover : nil
        // A command search belongs to the tab it began on, so it ends before the tab is released or replaced.
        if previousID != id { endDevToolsCommandSearch() }
        if previousID != id { selectionRevision += 1 }
        selectedTabID = id
        // 1. Another window that shows the tab lets go of its page fullscreen and docked tools, then the window shows its selected tab (`release` updates every window's panes, this one's too).
        focusesArrivingPage = false
        let waitsForPage = session.release(selectedTab, except: self) { [weak self] in self?.showArrivedTab() }
        if !waitsForPage, let outgoing, let next = shownSelectedTab, next.id == id,
           next.engineKind == .chromium, next.personaID == outgoing.tab.personaID,
           next.spaceID == outgoing.tab.spaceID, paneTabs.count == 1, next.webContents.view.window == nil {
            retainPane(outgoing.tab, cover: outgoing.cover, id: UUID())
        }
        // Another tab ends the fullscreen of the page that filled the window.
        if fullscreenTabID != nil, fullscreenTabID != selectedTabID { exitPageFullscreen() }
        selectedTab?.lastActivatedAt = Date()
        recordActivation()
        if previousID != selectedTabID, let previousID { session.agents?.userLeft(tab: previousID) }
        if previousID != selectedTabID, case .client = agentPanel, let owner = selectedTab?.agentOwnerID, session.agents?.panel.owners[owner] != nil {
            showClientPanel(owner)
        }
        if let tab = selectedTab, tab.isUnread { tab.isUnread = false }
        // A favorite can be shown in any space of its Persona, including when a session in another Persona links to it.
        if let tab = selectedTab, !isPrivate {
            if let spaceID = tab.spaceID, spaceID != currentSpaceID { currentSpaceID = spaceID }
            else if tab.spaceID == nil && personaID != tab.personaID { currentSpaceID = session.preferredSpace(in: tab.personaID).id }
        }
        // Only another tab.
        if previousID != selectedTabID {
            // Another tab takes the focus, so a palette left open over the old page closes, as when a link from another app or Move to Main Window selects a tab.
            if commandPaletteMode != nil { commandPaletteMode = nil }
            // Switching tabs ends the search because it belongs to one page, and a leaving bar goes with the page it closed over.
            stopClosingFindBar()
            if isFindBarVisible {
                session.allTabs.first { $0.id == previousID }?.webContents.stopFind()
                isFindBarVisible = false
                findResult = nil
            }
            // The question popover belongs to the page it opened over.
            closePageQuestion()
        }
        // 3.
        session.windowDidSelect(self)
        // 4. and 5. A tab whose page another window keeps until its last look is taken gets its tools, popups, and focus once it arrives (`showArrivedTab()`).
        if !waitsForPage { devToolsDock.track(shownSelectedTab) }
        followSelectedTab()
        if !waitsForPage {
            followPopupHost()
            focusSelectedPane()
        }
    }

    /// A return to the same pane already has its placeholder. Only a first arrival replaces a different page.
    func prepareForArrival(of tab: Tab, id: UUID) {
        guard tab.engineKind == .chromium, !isPageFullscreen, paneTabs.count == 1, devToolsDock.dockedSide == nil,
              let panes = panesUntilArrival, panes.count == 1, let previous = panes.first, previous !== tab,
              let nsWindow, previous.webContents.view.window === nsWindow else { return }
        retainPane(previous, cover: nil, id: id)
    }

    /// The old tab belongs to another window. Hold only the two stills already on screen.
    private var frozenCover: (tab: Tab, cover: FrozenCover)? {
        guard let tab = selectedTab, !shows(tab), placeholderCoversTools,
              let cover = toolsCover, cover.tabID == tab.id,
              let page = shownElsewhereImages[tab.id], let tools = shownElsewhereToolsImages[tab.id] else { return nil }
        return (tab, FrozenCover(page: page, tools: tools, phase: cover.phase))
    }

    private func retainPane(_ previous: Tab, cover: FrozenCover?, id: UUID) {
        previousPane = (pageLayer, previous, cover, nil)
        pageLayer = id
        // A renderer that has stopped responding must not keep its old pane indefinitely.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.leaveWait) { [weak self] in
            if self?.pageLayer == id, self?.previousPane != nil { self?.previousPane = nil }
        }
    }

    func arrivalDidMount(_ tab: Tab) {
        guard previousPane != nil, selectedTab === tab else { return }
        let id = pageLayer
        DispatchQueue.main.async { [weak self, weak tab] in
            guard let self, self.pageLayer == id, let pane = self.previousPane, let tab, self.selectedTab === tab,
                  let window = self.nsWindow, tab.webContents.view.window === window else { return }
            // Focus the arriving page only if the old pane or window still has the keys.
            if self.preview == nil { self.focusPage(leaving: pane.tab.webContents.view) }
            // A viewport capture waits for a frame from the compositor at the new size.
            tab.webContents.captureViewport { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.pageLayer == id, self.previousPane != nil, let view = self.nsWindow?.contentView else { return }
                    // A captured frame can precede its presentation. Keep a live outgoing
                    // pane visible until the compositor has presented the replacement.
                    if self.previousPane?.cover == nil {
                        self.pendingReveal = FrameWaiter(view: view, frames: 2) { [weak self, weak view] in
                            if let view { self?.revealArrival(id, in: view) }
                        }
                    } else {
                        self.revealArrival(id, in: view)
                    }
                }
            }
        }
    }

    private func revealArrival(_ id: UUID, in view: NSView) {
        guard pageLayer == id, previousPane != nil else { return }
        // Hide the outgoing pane as one layer before detaching its native view.
        previousPane?.frames = FrameWaiter(view: view, frames: 2) { [weak self] in
            if self?.pageLayer == id { self?.previousPane = nil }
        }
    }

    func cancelArrival() {
        if arrival != nil { arrival = nil }
        if previousPane != nil { previousPane = nil }
    }

    /// Steps 4 and 5 of `selectTab(_:)` for a tab whose page arrived after its last look was taken.
    private func showArrivedTab() {
        let focuses = focusesArrivingPage
        focusesArrivingPage = false
        devToolsDock.track(shownSelectedTab)
        scheduleDeveloperToolsColors()
        followPopupHost()
        focusSelectedPane()
        if focuses { focusPage(leaving: previousPane?.tab.webContents.view) }
    }

    /// Republishes changes from the selected tab through `selectedTabChanges`, not through the window model, so that a page's title or progress does not update every view of the window.
    private func followSelectedTab() {
        findDocumentObserver = selectedTab?.$documentID.dropFirst().sink { [weak self, weak tab = selectedTab] _ in
            guard let self, let tab, self.selectedTab === tab, self.isFindBarVisible, tab.engineKind == .webKit else { return }
            self.findResult = nil
        }
        selectedTabObserver = selectedTab?.objectWillChange.sink { [weak self] _ in self?.selectedTabChanges.objectWillChange.send() }
    }

    // MARK: Spaces

    public var currentSpace: Space {
        session.spaces.first { $0.id == currentSpaceID } ?? session.spaces[0]
    }

    /// The Persona whose favorites, tabs, and plugins the window offers: the current space's, which for a small window is its tab's.
    public var personaID: Persona.ID { privateSessionID ?? currentSpace.resolvedPersonaID }

    /// Adds a space to the window's Persona and shows it.
    public func addSpace() {
        guard !isPrivate else { return }
        switchToSpace(session.makeSpace(in: personaID).id)
    }

    /// Shows a space with this window's last selected item there, or its first free tab without a valid memory.
    public func switchToSpace(_ id: UUID) {
        guard !isPrivate else { return }
        guard let space = session.spaces.first(where: { $0.id == id }) else { return }
        isLibraryVisible = false
        guard currentSpaceID != id else { return }
        rememberSpaceSelection()
        currentSpaceID = id
        // Merging or deleting a space moves its tabs first; keep the selected tab as the window follows it.
        if selectedTab?.spaceID == id { return }
        if !restoreSelection(in: space) { selectTab(firstFreeTab(inSpace: id)?.id) }
    }

    private func rememberSpaceSelection() {
        guard kind == .main, let space = session.spaces.first(where: { $0.id == currentSpaceID }) else { return }
        let selection: SpaceSelection
        if let tab = selectedTab {
            guard tab.personaID == space.resolvedPersonaID else { return }
            if let favoriteID = selectedFavoriteID {
                selection = .favorite(favoriteID)
            } else {
                guard tab.spaceID == space.id, tab.isListedInSidebar else { return }
                selection = .tab(tab.id)
            }
        } else {
            selection = .empty
        }
        spaceSelections[space.resolvedPersonaID, default: [:]][space.id] = selection
    }

    private func restoreSelection(in space: Space) -> Bool {
        guard let selection = spaceSelections[space.resolvedPersonaID]?[space.id] else { return false }
        switch selection {
        case .favorite(let id):
            guard let favorite = session.favorites(in: space.resolvedPersonaID).first(where: { $0.id == id }) else { return false }
            openFavorite(favorite)
        case .tab(let id):
            guard let tab = session.tabs.first(where: {
                $0.id == id && $0.spaceID == space.id && $0.personaID == space.resolvedPersonaID && $0.isListedInSidebar
            }) else { return false }
            selectTab(tab.id)
        case .empty:
            selectTab(nil)
        }
        return true
    }

    /// The first tab row of the space that the sidebar shows and no other window shows, open tabs before pinned ones (window rule 3). Only a space whose free tabs all sit in collapsed folders gives a hidden tab.
    /// The tab a switch to the space would show, without opening a favorite or changing anything: the space's remembered tab, or its first free one; nil for a remembered favorite or empty selection, a tab another window shows, and a tab that is not loaded.
    func tabShown(onSwitchTo id: UUID) -> Tab? {
        guard let space = session.spaces.first(where: { $0.id == id }) else { return nil }
        let tab: Tab?
        switch spaceSelections[space.resolvedPersonaID]?[space.id] {
        case .tab(let tabID)?: tab = session.tabs.first { $0.id == tabID && $0.spaceID == id && $0.isListedInSidebar }
        case .favorite?, .empty?: tab = nil
        case nil: tab = firstFreeTab(inSpace: id)
        }
        guard let tab, tab.isLoaded, tab.id != selectedTabID, !isShownInAnotherWindow(tab) else { return nil }
        return tab
    }

    /// Announces each change of the selected tab. A view that reads the selected tab through this model, rather than observing the tab, observes this too (`SelectedTabRelay`).
    public let selectedTabChanges = SelectedTabRelay()

    /// The page that waits behind the shown one during a swipe. It lives apart from this model, so that a change redraws only the page pane and not the whole window, which a swipe's start and end would otherwise pay for.
    let standby = StandbyPage()

    func prepareStandby(forSpace id: UUID?) {
        let tab = id.flatMap(tabShown(onSwitchTo:))
        if standby.tab !== tab { standby.tab = tab }
    }

    func firstFreeTab(inSpace id: UUID) -> Tab? {
        let tree = session.folderTree
        let spaceTabs = (tree.tabs(in: id, pinned: false) + tree.tabs(in: id, pinned: true)).filter { $0.agentOwnerID == nil && $0.isListedInSidebar && !isShownInAnotherWindow($0) }
        return spaceTabs.first { !tree.isInCollapsedFolder($0) } ?? spaceTabs.first
    }

    /// Moves to the next or previous space, wrapping at either end.
    /// A number shortcut pressed twice: 1 through 8 pick the space at that place in the spaces' order, and 9 the last space, as the tab shortcuts pick tabs. A private window has no other spaces.
    public func switchToSpace(numbered number: Int) {
        guard !isPrivate, (1...9).contains(number) else { return }
        let spaces = session.spaces
        guard let space = number == 9 ? spaces.last : spaces.indices.contains(number - 1) ? spaces[number - 1] : nil else { return }
        if space.id != currentSpaceID { switchToSpace(space.id) }
    }

    public func switchToAdjacentSpace(forward: Bool) {
        let spaces = session.spaces
        guard let index = spaces.firstIndex(where: { $0.id == currentSpaceID }) else { return }
        let next = (index + (forward ? 1 : spaces.count - 1)) % spaces.count
        switchToSpace(spaces[next].id)
    }

    /// Keeps the old name when the new one is empty.
    public func renameSpace(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { session.updateSpace(id) { $0.name = trimmed } }
        renamingSpaceID = nil
    }

    /// The name the tab's row shows already (`Tab.shownTitle`), which its rename field starts with, changes nothing. An empty name or the page's own title as the row names the page (`Tab.shownPageTitle`), the extension's name for an extension's page without a title, restores the page's title, which hooks then leave until the tab moves to another address. The session saves the name, as it saves every change to a tab.
    public func renameTab(_ id: UUID, to name: String) {
        session.renameTab(id, to: name)
        endRenaming(id)
    }

    /// Does not interrupt renaming another tab that may have started meanwhile.
    public func endRenaming(_ id: UUID) {
        if renamingTabID == id { renamingTabID = nil }
    }

    // MARK: Personas

    /// Whether New Persona…, Rename Persona…, and Delete Persona… can ask with their card: the window shows no sheet or other card, which theirs would wait behind.
    public var canShowPersonaSheet: Bool { !isPrivate && !showsSheetOrCard }

    /// Asks for a name in a card over the window, then adds a Persona with that name and shows its space. Create stays disabled until the field holds a name.
    public func promptForNewPersona() {
        askForPersonaName(title: localized("New Persona"), message: localized("A Persona has its own spaces and plugins, and its tabs keep their own cookies and website data."), name: "", button: localized("Create")) { [weak self] name in
            guard let self else { return }
            let persona = self.session.addPersona(named: name)
            if let space = self.session.spaces(in: persona.id).first { self.switchToSpace(space.id) }
        }
    }

    /// Asks for the Persona's new name in a card over the window. Rename stays disabled while the field holds no name.
    public func promptToRenamePersona(_ id: Persona.ID) {
        guard let persona = session.persona(withID: id) else { return }
        askForPersonaName(title: localized("Rename Persona"), message: nil, name: persona.name, button: localized("Rename")) { [weak self] name in
            self?.session.renamePersona(id, to: name)
        }
    }

    /// Asks with a card over the window before deleting the Persona of `space`, the space menu's space or the window's current space, unless it is the default Persona, saying what goes with it.
    public func confirmDeletePersona(ofSpace space: Space) {
        let id = space.resolvedPersonaID
        guard canShowPersonaSheet, session.canDeletePersona(id), let persona = Self.sheetName(ofPersona: id, space: space, among: session.personas), let nsWindow else { return }
        let texts = Self.deletePersonaTexts(persona: persona, spaceCount: session.spaces(in: id).count, favoriteCount: session.favorites(in: id).count,
                                            tabCount: session.tabs.filter { $0.personaID == id }.count,
                                            downloadCount: session.downloads.count { $0.personaID == id && !$0.isFinished }, siteRuleCount: session.siteRules.rules.count { $0.personaID == id }, hasConversations: session.hasConversations(in: id), isSyncing: session.isSidebarSyncEnabled)
        WindowCards.show(.confirm(title: texts.message, message: texts.information, action: localized("Delete"), isDestructive: true, symbol: "trash"), on: nsWindow) { [weak self] answer in
            if answer?.isAction == true { self?.session.deletePersona(id) }
        }
    }

    /// The Delete Persona card's question and explanation, for `persona` as `sheetName(ofPersona:space:among:)` names it and the counts of what goes. The explanation leaves out what the Persona has none of, and names one space, tab, or download without a number, as the quit card names one download; every Persona has a space.
    nonisolated static func deletePersonaTexts(persona: String, spaceCount: Int, favoriteCount: Int, tabCount: Int, downloadCount: Int, siteRuleCount: Int = 0, hasConversations: Bool = false, isSyncing: Bool = false) -> (message: String, information: String) {
        // Each sentence is whole in the string catalog, so that a translation can order its parts.
        let removed: String
        if tabCount == 0 {
            removed = switch (spaceCount == 1, favoriteCount) {
            case (true, 0): localized("Its space is removed.")
            case (true, 1): localized("Its space and 1 pinned tab are removed.")
            case (true, _): localized("Its space and \(favoriteCount) pinned tabs are removed.")
            case (false, 0): localized("Its \(spaceCount) spaces are removed.")
            case (false, 1): localized("Its \(spaceCount) spaces and 1 pinned tab are removed.")
            case (false, _): localized("Its \(spaceCount) spaces and \(favoriteCount) pinned tabs are removed.")
            }
        } else {
            let spaces = switch (spaceCount == 1, favoriteCount) {
            case (true, 0): localized("Its space is removed")
            case (true, 1): localized("Its space and 1 pinned tab are removed")
            case (true, _): localized("Its space and \(favoriteCount) pinned tabs are removed")
            case (false, 0): localized("Its \(spaceCount) spaces are removed")
            case (false, 1): localized("Its \(spaceCount) spaces and 1 pinned tab are removed")
            case (false, _): localized("Its \(spaceCount) spaces and \(favoriteCount) pinned tabs are removed")
            }
            removed = tabCount == 1 ? localized("\(spaces), and its tab closes into the closed list.") : localized("\(spaces), and its \(tabCount) tabs close into the closed list.")
        }
        let downloads = downloadCount == 0 ? "" : downloadCount == 1 ? " " + localized("Its download in progress stops.") : " " + localized("Its \(downloadCount) downloads in progress stop.")
        var information = removed + downloads + " " + localized("Arch removes its plugins, cookies, and website data from this Mac the next time it opens.")
        if hasConversations { information += " " + localized("Its agent conversations are deleted too, with their scheduled pings.") }
        if siteRuleCount > 0 { information += " " + localized("Its \(siteRuleCount) site rules are deleted too.") }
        if isSyncing { information += " " + localized("It is also deleted on your other Macs that sync with iCloud, which remove its cookies, website data, and agent conversations too.") }
        return (localized("Delete \(persona)?"), information)
    }

    /// Merge Space Into…: a card over the window lists the spaces the space can merge into (`BrowserSession.spaceMergeTargets(for:)`), each as "Persona / Space" (Persona rule 7), says what moves and what is removed, and merges into the chosen space on Merge.
    public func confirmMergeSpace(_ space: Space) {
        let targets = session.spaceMergeTargets(for: space.id)
        guard canShowPersonaSheet, !targets.isEmpty else { return }
        let name = { (space: Space) in BrowserSession.displayedPlace(ofPersona: space.resolvedPersonaID, space: space, among: self.session.personas) ?? space.name }
        let texts = Self.mergeSpaceTexts(space: name(space), isSyncing: session.isSidebarSyncEnabled)
        askForMergeTarget(message: texts.message, information: texts.information, targets: targets.map { ($0.id, name($0)) }) { [weak self] target in
            self?.session.mergeSpace(space.id, into: target)
        }
    }

    /// Merge Persona Into…: a card over the window lists the Personas that the Persona of `space` can merge into (`BrowserSession.personaMergeTargets(for:)`), says what moves and that its cookies, sign-ins, and agent conversations are deleted, and merges on Merge. A failed plugin install stops the merge and shows its error.
    public func confirmMergePersona(ofSpace space: Space) {
        let id = space.resolvedPersonaID
        let targets = session.personaMergeTargets(for: id)
        guard canShowPersonaSheet, !targets.isEmpty, let persona = Self.sheetName(ofPersona: id, space: space, among: session.personas) else { return }
        let texts = Self.mergePersonaTexts(persona: persona, hasConversations: session.hasConversations(in: id), isSyncing: session.isSidebarSyncEnabled)
        askForMergeTarget(message: texts.message, information: texts.information, targets: targets.map { ($0.id, $0.name) }) { [weak self] target in
            Task { @MainActor [weak self] in
                guard let self else { return }
                do { try await self.session.mergePersona(id, into: target) } catch {
                    WindowCards.show(.notice(title: localized("The Persona could not be merged."), message: error.localizedDescription), on: self.nsWindow) { _ in }
                }
            }
        }
    }

    /// The Merge Space Into… card's question and explanation, for the space as "Persona / Space" names it.
    nonisolated static func mergeSpaceTexts(space: String, isSyncing: Bool = false) -> (message: String, information: String) {
        var information = localized("Its favorite tabs, folders, and open tabs move to the space you choose, after that space’s own, and \u{201C}\(space)\u{201D} is removed.")
            + " " + localized("In a space of another Persona, they reload in that Persona’s profile, without their pages’ sign-ins and back and forward history.")
        if isSyncing { information += " " + localized("Your other Macs that sync with iCloud make the same change.") }
        return (localized("Merge \u{201C}\(space)\u{201D} into another space?"), information)
    }

    /// The Merge Persona Into… card's question and explanation, for `persona` as `sheetName(ofPersona:space:among:)` names it. While this Mac syncs, the Persona can have agent conversations on another Mac, which that Mac deletes.
    nonisolated static func mergePersonaTexts(persona: String, hasConversations: Bool = false, isSyncing: Bool = false) -> (message: String, information: String) {
        var information = localized("Its spaces move to the Persona you choose with their names, and its pinned tabs follow that Persona’s. Its tabs reload in that Persona’s profile, and plugins and extensions it lacks are installed there with the permissions you gave them.")
            + " " + localized("Then the Persona is removed. Its cookies and sign-ins are not carried over: Arch deletes them and its website data from this Mac the next time it opens.")
        if hasConversations || isSyncing { information += " " + localized("Its agent conversations are deleted too, with their scheduled pings.") }
        if isSyncing { information += " " + localized("Your other Macs that sync with iCloud make the same change.") }
        return (localized("Merge \(persona) into another Persona?"), information)
    }

    /// Asks in a card over the window which of `targets` to merge into, with a pop-up button that starts at the first, and passes the chosen ID to `merge` on Merge. Two targets of the same name stay two options.
    private func askForMergeTarget(message: String, information: String, targets: [(id: UUID, name: String)], then merge: @escaping (UUID) -> Void) {
        guard let nsWindow else { return }
        let field = WindowCard.Field(id: "target", label: localized("Merge Into"), kind: .choice(targets.map(\.name), selected: 0))
        WindowCards.show(.confirm(title: message, message: information, action: localized("Merge"), symbol: "arrow.triangle.merge", fields: [field]), on: nsWindow) { answer in
            guard let answer, answer.isAction, let index = answer.choice("target"), targets.indices.contains(index) else { return }
            merge(targets[index].id)
        }
    }

    /// How a sheet or a card about a whole Persona names it from where it starts (Persona rule 7): "the Persona of “Work / Research”" from a place with a space, "the Persona “Work”" without one, or nil while the default Persona is the only one. A favorite's tab takes the window's current space (`sheetSpace(ofTabIn:personaID:spaces:currentSpace:)`), so the Persona alone remains only as a guard for a tab shown outside every space of its Persona.
    nonisolated static func sheetName(ofPersona id: Persona.ID, space: Space?, among personas: [Persona]) -> String? {
        guard let place = BrowserSession.displayedPlace(ofPersona: id, space: space, among: personas) else { return nil }
        return space == nil ? localized("the Persona \u{201C}\(place)\u{201D}") : localized("the Persona of \u{201C}\(place)\u{201D}")
    }

    /// Asks for a Persona's name in a card with a text field over the window, which starts with `name`, and passes the name without surrounding spaces to `use` unless the user cancels. The card's `button` stays dimmed while the field is empty or holds only spaces, so that Return cannot end the card without a name.
    private func askForPersonaName(title: String, message: String?, name: String, button: String, then use: @escaping (String) -> Void) {
        guard canShowPersonaSheet, let nsWindow else { return }
        WindowCards.show(.textInput(title: title, message: message, label: localized("Persona Name"), value: name, action: button), on: nsWindow) { answer in
            guard let answer, answer.isAction, !answer.text().isEmpty else { return }
            use(answer.text())
        }
    }

    // MARK: Home pages

    /// Whether the selected tab shows a web page that can become a space's home page.
    public var canSetCurrentPageAsHome: Bool {
        guard !isPrivate else { return false }
        guard let scheme = selectedTab?.url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// Makes the selected tab's page the home page of the space `id`, which need not be the current space.
    public func setCurrentPageAsHome(ofSpace id: UUID) {
        guard canSetCurrentPageAsHome, let url = selectedTab?.url else { return }
        session.updateSpace(id) { $0.homeURL = url }
    }

    /// Home needs a home page for the current space and no preview over the tab.
    public var canGoHome: Bool { !isPrivate && !isSelectedPageCovered && currentSpace.homeURL != nil }

    /// Loads the current space's home page in the selected tab, or in a new tab when no tab is selected.
    public func goHome() {
        guard canGoHome, let url = currentSpace.homeURL else { return }
        guard let tab = selectedTab else {
            openTab(url: url)
            return
        }
        tab.forgetExternalAppDecline()
        tab.userDidNavigate()
        tab.pendingCause = nil
        tab.webContents.navigationController.load(URLRequest(url: url))
    }

    // MARK: Favorites

    /// Selects the favorite's own tab, which the session opens if needed.
    public func openFavorite(_ favorite: Favorite) {
        guard !isPrivate else { return }
        selectTab(session.openTab(for: favorite).id)
    }

    /// The favorite whose tab is selected.
    public var selectedFavoriteID: UUID? {
        session.favoriteTabs.first { $0.value.id == selectedTabID }?.key
    }

    // MARK: Saved pages

    /// Tab ▸ Go Back to Saved Page: the selected tab, a pinned tab or a favorite's tab, is off its saved page (bookmark rule 3), and no preview covers it, as for Home.
    public var canGoBackToSavedPage: Bool {
        !isSelectedPageCovered && selectedTab.map(session.isOffSavedPage) == true
    }

    /// Returns the selected saved tab to its pinned or favorite address when it has moved away.
    public func goBackToSavedPage() {
        guard canGoBackToSavedPage, let tab = selectedTab else { return }
        session.goBackToSavedPage(tab)
    }

    /// Tab ▸ Use Current Page as Saved Page: the selected tab is pinned, or a favorite's tab whose page no other favorite of the Persona has, and has an address.
    public var canUseCurrentPageAsSavedPage: Bool {
        selectedTab.map(session.canUseCurrentPageAsSavedPage) == true
    }

    /// Replaces the selected saved tab's saved page with its current page when allowed.
    public func useCurrentPageAsSavedPage() {
        selectedTab.map(session.useCurrentPageAsSavedPage)
    }

    /// Tab ▸ Edit Saved Address…: the selected tab is pinned and the window shows no sheet or other card, which this one would wait behind. A favorite's tile has Edit Favorite… instead.
    public var canEditSavedAddress: Bool {
        selectedTab?.isPinned == true && !showsSheetOrCard
    }

    /// Opens the saved address sheet for the selected pinned tab when available.
    public func promptToEditSavedAddress() {
        guard canEditSavedAddress, let tab = selectedTab else { return }
        promptToEditSavedAddress(of: tab)
    }

    /// Edit Saved Address…: asks for a pinned tab's saved address in a card over the window, prefilled with it. Text that is no address beeps and changes nothing.
    func promptToEditSavedAddress(of tab: Tab) {
        guard tab.isPinned else { return }
        let address = (tab.savedPage?.url ?? tab.url)?.absoluteString ?? ""
        askForText(title: localized("Edit Saved Address"), message: localized("Go Back to Saved Page returns \u{201C}\(tab.shownTitle)\u{201D} to this address."), fields: [(localized("Address"), address)], button: localized("Save")) { [weak tab] texts in
            if tab?.setSavedAddress(fromInput: texts[0]) != true { NSSound.beep() }
        }
    }

    /// Edit Favorite…: asks for a favorite's name and address in a card over the window, prefilled with them. An empty name keeps the old one; an address that is no address, or another favorite's, beeps and changes nothing.
    func promptToEditFavorite(_ favorite: Favorite) {
        askForText(title: localized("Edit Pinned Tab"), message: nil, fields: [(localized("Name"), favorite.title), (localized("Address"), favorite.url.absoluteString)], button: localized("Save")) { [weak self] texts in
            if self?.session.editFavorite(favorite.id, name: texts[0], address: texts[1]) != true { NSSound.beep() }
        }
    }

    /// Duplicate: opens a copy of the tab after it and selects it here.
    func duplicate(_ tab: Tab) {
        if isPrivate {
            guard tab.privateSessionID == privateSessionID else { return }
            _ = session.openPrivateTab(url: tab.url, in: self, engine: tab.preferredEngine)
            return
        }
        guard let copy = session.duplicateTab(tab) else { return }
        selectTab(copy.id)
    }

    /// Asks in a card over the window with one labeled text field for each of `fields`, which starts with its value, and passes the fields' text to `use` when the user chooses `button`. Nothing shows while the window shows a sheet or another card.
    private func askForText(title: String, message: String?, fields: [(label: String, value: String)], button: String, then use: @escaping ([String]) -> Void) {
        guard let nsWindow, !showsSheetOrCard, !fields.isEmpty else { return }
        let cardFields = fields.enumerated().map { index, field in WindowCard.Field(id: "field\(index)", label: field.label, kind: .text(field.value)) }
        WindowCards.show(.confirm(title: title, message: message, action: button, fields: cardFields), on: nsWindow) { answer in
            guard let answer, answer.isAction else { return }
            use(cardFields.map { answer.fieldValues[$0.id] ?? "" })
        }
    }

    // MARK: Previews

    /// Preserve the input location while a renderer delivers the resulting navigation asynchronously.
    func recordPreviewSourceEvent(_ event: NSEvent) {
        guard let window = nsWindow, event.window === window,
              [.leftMouseDown, .leftMouseUp, .otherMouseDown, .otherMouseUp].contains(event.type) else {
            recentPreviewSourceClick = nil
            return
        }
        recentPreviewSourceClick = (event.locationInWindow, event.timestamp, window.windowNumber)
    }

    private func previewPresentationPoint() -> CGPoint? {
        guard let window = nsWindow else { return nil }
        if let event = NSApp.currentEvent, event.window === window,
           [.leftMouseDown, .leftMouseUp, .otherMouseDown, .otherMouseUp].contains(event.type) {
            let elapsed = ProcessInfo.processInfo.systemUptime - event.timestamp
            if elapsed >= 0 && elapsed <= 0.5 { return event.locationInWindow }
        }
        if let click = recentPreviewSourceClick, click.windowNumber == window.windowNumber {
            let elapsed = ProcessInfo.processInfo.systemUptime - click.timestamp
            if elapsed >= 0 && elapsed <= 0.5 { return click.point }
        }
        return window.mouseLocationOutsideOfEventStream
    }

    /// Whether the preview panel covers the selected tab's page, so that the commands for the page in front, and the site settings popover, leave the tab alone. An internal page is the tab's own page and covers nothing.
    var isSelectedPageCovered: Bool { preview != nil }

    /// Previews a favorite in the default engine and the favorite's Persona, which opening the favorite would use.
    func previewFavorite(_ favorite: Favorite) {
        showPreview(of: favorite.url, engine: session.defaultEngine, in: favorite.resolvedPersonaID)
    }

    /// Shows `url` in the panel, in place of any other preview, in a web contents of the Persona's runtime for `engine` that no tab owns. A preview opened with the same address, Persona and requested engine stays as it is. `sourcePage` is the page whose link it shows, which Google accounts read as where the navigation started; a favorite's preview has none. The preview refuses downloads. User dismissal closes its page after the fade; programmatic teardown is immediate.
    func showPreview(of url: URL, engine: EngineKind, in personaID: Persona.ID, from sourcePage: URL? = nil) {
        guard !isPrivate, session.personas.contains(where: { $0.id == personaID }) else { return }
        if let preview, preview.openedURL == url, preview.personaID == personaID, preview.requestedEngine == engine {
            cancelPreviewDismissal(restoringFocus: true)
            return
        }
        let sourcePoint = previewPresentationPoint()
        let source = previewPresentationSource(in: personaID, opener: nil, point: sourcePoint)
        guard let runtime = session.runtime(for: engine, in: personaID) else { return NSSound.beep() }
        // The preview shows the page as a tab would, with Arch's engine defaults.
        let defaults = EngineDefaultStyles.parts(for: runtime.browser, in: session.userDefaults)
        let webContents = runtime.browser.createWebContents(EngineWebContentsConfiguration(initialURL: session.googleAccountAddress(url, in: personaID, from: sourcePage),
                                                                                           pageScripts: defaults.pageScript.map { [$0] } ?? [], userStyleSheets: defaults.userStyleSheets))
        showPreview(webContents, openedURL: url, in: personaID, requestedEngine: engine,
                    presentationSourcePoint: sourcePoint, presentationSource: source)
        if preview?.webContents === webContents { preview?.sourcePage = sourcePage }
    }

    /// Takes an engine's new page into Peek without reloading, preserving the native request and opener.
    /// With `coveringPreview`, the page is a popup that the preview's page opened, which shows over it (`coveredPreviews`); otherwise it replaces every preview. `hostTab` is the tab whose page opened a popup; a popup over a preview has the preview's.
    func showPreview(_ webContents: any EngineWebContents, openedURL: URL, in personaID: Persona.ID,
                     requestedEngine: EngineKind, opener: (any EngineWebContents)? = nil, presentationSourcePoint: CGPoint? = nil,
                     presentationSource: PagePreview.PresentationSource? = nil, coveringPreview: Bool = false, hostTab: Tab? = nil) {
        guard !isPrivate, session.personas.contains(where: { $0.id == personaID }) else { return }
        let sourcePoint = presentationSourcePoint ?? previewPresentationPoint()
        let source = presentationSource ?? (presentationSourcePoint == nil ? previewPresentationSource(in: personaID, opener: opener, point: sourcePoint) : nil)
        let host = coveringPreview ? (tab: preview?.hostTab, id: preview?.hostTabID) : (tab: hostTab, id: hostTab?.id)
        if coveringPreview, let covered = preview {
            removePreview(closingPage: false)
            covered.settlePresentation()
            coveredPreviews.append(covered)
        } else {
            // A tab's popups wait under a link's preview, and show again when it closes.
            setAsidePreview()
        }
        // The panel covers the page that a search, a region capture, or the question popover belongs to, so all three end.
        hideFindBar()
        cancelRegionCapture()
        closePageQuestion()
        guard let runtime = session.runtime(for: webContents.engineKind, in: personaID) else { return NSSound.beep() }
        let preview = PagePreview(webContents: webContents, personaID: personaID, requestedEngine: requestedEngine, openedURL: openedURL)
        if let point = sourcePoint {
            preview.presentationSourceRectInWindow = CGRect(x: point.x - 40, y: point.y - 20, width: 80, height: 40)
        }
        preview.opener = opener
        preview.hostTab = host.tab
        preview.hostTabID = host.id
        configure(preview, personaID: personaID, runtime: runtime)
        preview.presentationDidBecomeReady = { [weak self, weak preview] in
            guard let self, let preview, self.preview === preview else { return }
            self.objectWillChange.send()
            if let window = self.nsWindow, window.firstResponder === window { self.focusPage() }
        }
        if let source {
            preview.preparePresentation(from: source) { [weak self, weak preview] in
                guard let self, let preview, self.preview === preview, !self.isPreviewDismissing,
                      let tab = source.tab else { return false }
                return self.shows(tab) && tab.personaID == personaID && self.nsWindow === source.window
            }
        }
        self.preview = preview
        nsWindow?.makeFirstResponder(nil)
        focusPage()
    }

    /// Sets how the preview's page asks and closes. A link's preview asks the user nothing, so its page's permission requests are denied without changing the profile's kept answers. A popup of a tab's page asks as its tab would, on its own card over the panel (`PagePreview.hostTab`). A page that closes itself takes only its own panel away: the preview it covered shows again.
    /// A tab's popup answers through the session and opens and closes pages in the window that holds it when it acts (`BrowserSession.window(holding:)`), since it follows its tab to other windows and outlives the window that opened it.
    private func configure(_ preview: PagePreview, personaID: Persona.ID, runtime: EngineRuntime) {
        if personaID != session.agentOnlyPersonaID { preview.googleAccounts = session.googleAccounts }
        // A page opened by the preview keeps the preview as its native opener.
        // A window that the session does not list, as one being made, answers for its own previews.
        preview.openNewTab = { [weak self, weak session, weak preview] page, disposition, targetURL in
            guard let session, let preview else { return }
            // A window that the session lists answers only through `window(holding:)`, so that a page of one Persona never opens in another's window.
            let unlisted = self.flatMap { window in session.windows.contains { $0 === window } ? nil : window }
            guard let window = session.window(holding: preview) ?? unlisted else { return session.openPageWithoutWindow(page, from: preview, runtime: runtime) }
            window.openPage(page, from: preview, disposition: disposition, targetURL: targetURL, runtime: runtime)
        }
        let isPrivate = isPrivate
        preview.popupChoice = { [weak session, weak preview] in
            guard let session, let preview, !isPrivate, personaID != session.agentOnlyPersonaID,
                  let origin = SitePermissionStore.origin(of: preview.committedURL ?? preview.url) else { return .ask }
            return PopupPolicy.Choice(session.sitePermissions.decision(for: .popups, origin: origin, in: personaID))
        }
        // The engine is still in its callback, so the window closes on the next turn.
        preview.refusePopup = { page in
            runtime.browser.takeOwnership(of: page)
            DispatchQueue.main.async { runtime.browser.closeWebContents(page) }
        }
        preview.didClose = { [weak self, weak session, weak preview] in
            guard let session, let preview else { return }
            guard let window = session.window(holding: preview) ?? self else { return session.dropParkedPopup(preview) }
            window.closeOwnPreview(preview)
        }
        if preview.isTabPopup, let tabID = preview.hostTabID {
            // The tab's row marks the popup's prompts, also while the popup waits for its tab.
            session.prompts.attachPopup(preview.promptID, toTab: tabID)
            preview.presentPrompt = { [weak session, weak preview] content, completion in
                guard let session, let preview else { return completion(.dismissed) }
                session.prompts.enqueue(content, for: preview.promptID, completion: completion)
            }
            preview.dismissPrompts = { [weak session, weak preview] matching in
                guard let session, let preview else { return }
                session.prompts.dismiss(tabID: preview.promptID, matching: matching)
            }
            preview.chooseFiles = { [weak session, weak preview] request, completion in
                guard let session, let preview else { return completion(nil) }
                session.chooseFiles(request, ofPopup: preview, completion: completion)
            }
            preview.requestPermission = { [weak session, weak preview] request, completion in
                guard let session, let preview, let tab = preview.hostTab else { return completion(false) }
                session.requestPermission(request, ofPopup: preview, of: tab, completion: completion)
            }
        } else {
            preview.requestPermission = { [weak self] request, completion in
                guard let self else { return completion(false) }
                if self.isPrivate { return completion(false) }
                self.session.permissionAnswers.denyWithoutAsking(request, personaID: personaID, in: runtime.context, completion: completion)
            }
        }
    }

    /// Whether the panel holds `preview`, shown or under another.
    func holdsPreview(_ preview: PagePreview) -> Bool {
        self.preview === preview || coveredPreviews.contains { $0 === preview }
    }

    /// Opens a page that `preview`'s page opened. A script's popup shows over the preview, as one from a tab does, also from a preview that another popup covers, and waits over a popup that waits for its tab; another page and the previews of the panel or of the waiting tab become tabs, and the panel leaves on the next run loop turn, after the engine's callback.
    func openPage(_ page: any EngineWebContents, from preview: PagePreview, disposition: EngineNavigationDisposition, targetURL: URL?, runtime: EngineRuntime) {
        runtime.browser.takeOwnership(of: page)
        if disposition == .newPopup, let url = targetURL ?? page.url {
            if holdsPreview(preview) {
                return showPreview(page, openedURL: url, in: preview.personaID, requestedEngine: preview.requestedEngine, opener: preview.webContents,
                                   coveringPreview: true)
            }
            if let id = preview.hostTabID, parkedPopups[id]?.contains(where: { $0 === preview }) == true {
                return park(makeParkedPopup(page, openedURL: url, over: preview, runtime: runtime), forTab: id)
            }
        }
        let shown = self.preview
        let adopted = adoptPreviews(around: preview)
        showOpenedPage(page, personaID: preview.personaID, opener: preview.webContents, preferredEngine: preview.requestedEngine)
        if let shown, adopted.contains(where: { $0 === shown }) {
            DispatchQueue.main.async { [weak self, weak shown] in
                if let self, let shown, self.preview === shown { self.removePreview(closingPage: false) }
            }
        }
    }

    /// A popup that a waiting popup's page opened, which waits over it with its tab.
    private func makeParkedPopup(_ webContents: any EngineWebContents, openedURL: URL, over opener: PagePreview, runtime: EngineRuntime) -> PagePreview {
        let popup = PagePreview(webContents: webContents, personaID: opener.personaID, requestedEngine: opener.requestedEngine, openedURL: openedURL)
        popup.opener = opener.webContents
        popup.hostTab = opener.hostTab
        popup.hostTabID = opener.hostTabID
        configure(popup, personaID: opener.personaID, runtime: runtime)
        return popup
    }

    private func park(_ popup: PagePreview, forTab id: UUID) {
        popup.settlePresentation()
        parkedPopups[id, default: []].append(popup)
    }

    /// The popups of a tab's page show only while the window shows their tab selected: they wait when another tab is selected or another window takes the tab (window rule 2), as their tab's prompts do, and show again in the window that shows it selected. The session closes the popups of a tab that closes (`BrowserSession.closePopups(ofTab:)`).
    func followPopupHost() {
        if let preview, let id = preview.hostTabID, !session.allTabs.contains(where: { $0.webContents === preview.webContents }) {
            let host = session.allTabs.first { $0.id == id }
            if id != selectedTabID || !(host.map(shows) ?? false) {
                setAsidePreview()
                // The window that took the tab shows its popups.
                if let host, let other = session.window(showing: host), other !== self { other.followPopupHost() }
            }
        }
        guard preview == nil, let id = selectedTabID, let tab = selectedTab, shows(tab),
              let stack = parkedPopups.removeValue(forKey: id), let top = stack.last else { return }
        coveredPreviews = Array(stack.dropLast())
        preview = top
        focusPage()
    }

    /// Takes the panel away without closing a tab's popups: they wait with their tab (`parkedPopups`). A link's preview closes, and so does a popup that the user is closing as its panel fades.
    private func setAsidePreview() {
        guard let preview, let id = preview.hostTabID, !isPreviewDismissing,
              !session.allTabs.contains(where: { $0.webContents === preview.webContents }) else { return closePreview() }
        let stack = coveredPreviews + [preview]
        coveredPreviews.removeAll()
        removePreview(closingPage: false)
        stack.forEach { $0.settlePresentation() }
        parkedPopups[id] = (parkedPopups[id] ?? []) + stack
    }

    /// Closes a link's preview to show the page under it, and the popups that waited under it show again. A tab's popups stay over their tab, as a popup window stays over its opener.
    private func closeLinkPreview() {
        guard preview?.hostTabID == nil else { return }
        closePreview()
        followPopupHost()
    }

    /// Closes the panel the user dismissed, after which the popups of the tab under it show again.
    private func closePreviewForUser() {
        closePreview()
        followPopupHost()
    }

    private func previewPresentationSource(in personaID: Persona.ID, opener: (any EngineWebContents)?, point: CGPoint?) -> PagePreview.PresentationSource? {
        guard preview == nil, let window = nsWindow, let point else { return nil }
        let tab = opener.flatMap { page in session.allTabs.first { $0.webContents === page } } ?? selectedTab
        guard let tab, tab.personaID == personaID, shows(tab) else { return nil }
        return PagePreview.PresentationSource(tab: tab, window: window, point: point)
    }

    /// Transfers the live page into a tab in the current space, retaining its form state, history, engine, and opener.
    func openPreviewInTab() {
        guard let tab = takePreviewAsTab() else { return }
        let destination = kind == .main ? self : session.regularWindow(in: tab.spaceID ?? currentSpaceID)
        destination.selectTab(tab.id)
        if destination !== self { destination.nsWindow?.makeKeyAndOrderFront(nil) }
        destination.focusPage()
    }

    /// Whether Open Here can load the preview's page in the tab behind it: a tab of the same Persona, not an agent's.
    var canOpenPreviewHere: Bool {
        guard let preview, let tab = selectedTab else { return false }
        return tab.personaID == preview.personaID && tab.agentOwnerID == nil && !tab.isPrivate
    }

    /// Open Here: the tab behind the preview loads the address the preview shows now, as a link followed in the tab would, and the preview closes.
    func openPreviewHere() {
        guard canOpenPreviewHere, let preview, let tab = selectedTab, !isPreviewDismissing else { return }
        let url = preview.url
        closePreview()
        followPopupHost()
        tab.forgetExternalAppDecline()
        tab.userDidNavigate()
        tab.pendingCause = nil
        tab.webContents.navigationController.load(URLRequest(url: url))
        focusPage()
    }

    /// Moves the same live page into a new regular window in its space.
    func openPreviewInNewWindow() {
        guard let tab = takePreviewAsTab(), let spaceID = tab.spaceID else { return }
        let destination = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: spaceID,
                                                         selectedTabID: tab.id, isSidebarVisible: true), kind: .main)
        destination.selectTab(tab.id)
        destination.nsWindow?.makeKeyAndOrderFront(nil)
        destination.focusPage()
    }

    /// Detaches the panel before the page gets another host. No navigation or engine recreation occurs.
    private func takePreviewAsTab() -> Tab? {
        guard !isPrivate, let preview, session.personas.contains(where: { $0.id == preview.personaID }) else { return nil }
        removePreview(closingPage: false)
        adoptCoveredPreviews()
        let tab = session.adopt(preview.webContents, spaceID: currentSpaceID, personaID: preview.personaID,
                                pinned: false, select: false, opener: preview.opener, preferredEngine: preview.requestedEngine)
        carryPrompts(of: preview)
        return tab
    }

    /// Dismisses a panel without retiring its page halfway through its presentation animation. A popup that covers another preview closes alone, and the preview under it shows again.
    func dismissPreview() {
        guard let preview, !isPreviewDismissing else { return }
        guard coveredPreviews.isEmpty else { return closeOwnPreview(preview) }
        guard preview.isPresentationReady else { return closePreviewForUser() }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return closePreviewForUser() }
        isPreviewDismissing = true
        let pageView = preview.webContents.view
        if let window = nsWindow, let responder = window.firstResponder as? NSView,
           responder.isDescendant(of: pageView) {
            // The fading page takes neither pointer events nor typing. App fields keep their own focus.
            previewDismissalReleasedFocus = window.makeFirstResponder(nil)
        }
        let dismissal = DispatchWorkItem { [weak self, weak preview] in
            guard let self, let preview, self.preview === preview, self.isPreviewDismissing else { return }
            self.closePreviewForUser()
        }
        previewDismissal = dismissal
        let duration = preview.presentationSourceRectInWindow == nil ? PagePreviewOverlay.fadeDuration : PagePreviewPanel.dismissalDuration
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: dismissal)
    }

    private func cancelPreviewDismissal(restoringFocus: Bool = false) {
        let shouldRestoreFocus = restoringFocus && previewDismissalReleasedFocus && previewDismissalStillOwnsFocus
        previewDismissal?.cancel()
        previewDismissal = nil
        isPreviewDismissing = false
        previewDismissalReleasedFocus = false
        if shouldRestoreFocus { focusPage() }
    }

    private var previewDismissalStillOwnsFocus: Bool {
        guard let window = nsWindow else { return false }
        return window.firstResponder === window
    }

    /// Closes the panel and its page immediately for engine and window teardown, with the previews it covered. The popups that wait for another tab stay.
    func closePreview() {
        removePreview(closingPage: true)
        let covered = coveredPreviews
        coveredPreviews.removeAll()
        covered.reversed().forEach { retirePage(of: $0) }
    }

    /// The page of `closing` closed itself, or the user closed its popup: its panel goes, and the preview it covered, if any, shows again. A covered or waiting preview whose page closed leaves its stack.
    func closeOwnPreview(_ closing: PagePreview) {
        guard preview === closing else {
            coveredPreviews.removeAll { $0 === closing }
            if let id = closing.hostTabID, var stack = parkedPopups[id] {
                stack.removeAll { $0 === closing }
                parkedPopups[id] = stack.isEmpty ? nil : stack
            }
            return retirePage(of: closing)
        }
        removePreview(closingPage: true)
        guard let previous = coveredPreviews.popLast() else { return followPopupHost() }
        preview = previous
        focusPage()
    }

    /// The previews under the panel's, whose pages opened it, become tabs behind it, so its opener stays open when it becomes a tab.
    private func adoptCoveredPreviews() {
        let covered = coveredPreviews
        coveredPreviews.removeAll()
        covered.forEach(adoptAsTab)
    }

    /// The previews of the stack that holds `preview`, the panel's or a tab's waiting popups, become tabs, so that the page a preview opens as a tab keeps its openers: the panel's own page as a page the window opened, which it selects, and the others behind it. Returns the previews that became tabs; the panel's stays in the panel until the caller removes it.
    private func adoptPreviews(around preview: PagePreview) -> [PagePreview] {
        if let shown = self.preview, shown === preview || coveredPreviews.contains(where: { $0 === preview }) {
            let covered = coveredPreviews
            coveredPreviews.removeAll()
            covered.forEach(adoptAsTab)
            showOpenedPage(shown.webContents, personaID: shown.personaID, opener: shown.opener, preferredEngine: shown.requestedEngine)
            carryPrompts(of: shown)
            return covered + [shown]
        }
        guard let id = preview.hostTabID, let stack = parkedPopups[id], stack.contains(where: { $0 === preview }) else { return [] }
        parkedPopups[id] = nil
        stack.forEach(adoptAsTab)
        return stack
    }

    /// A tab's popup becomes a tab in its tab's space, without switching the window's current space, and a link's preview in the current space.
    private func adoptAsTab(_ preview: PagePreview) {
        _ = session.adopt(preview.webContents, spaceID: preview.hostTab?.spaceID ?? currentSpaceID, personaID: preview.personaID, pinned: false, select: false,
                          opener: preview.opener, preferredEngine: preview.requestedEngine)
        carryPrompts(of: preview)
    }

    /// A popup's waiting prompts go with its page to the tab that took it (`BrowserSession.carryPrompts(of:)`).
    private func carryPrompts(of preview: PagePreview) {
        session.carryPrompts(of: preview)
    }

    /// Closes a preview's page unless a tab took it.
    private func retirePage(of preview: PagePreview) {
        session.retire(preview)
    }

    /// Removes the panel and, with `closingPage`, closes its page; without, a tab has taken the page. Keyboard focus returns to the selected tab's page when it was in the panel, unless the click that closed the panel gave it to a field.
    private func removePreview(closingPage: Bool) {
        let releasedFocus = previewDismissalReleasedFocus && previewDismissalStillOwnsFocus
        cancelPreviewDismissal()
        guard let preview else { return }
        let pendingPresentationOwnedFocus = !preview.isPresentationReady && previewDismissalStillOwnsFocus
        preview.cancelPresentationPreparation()
        preview.presentationDidBecomeReady = nil
        self.preview = nil
        let view = preview.webContents.view
        let hadFocus = (view.window?.firstResponder as? NSView)?.isDescendant(of: view) == true
        // A page that a tab took, as the preview's page does when it opens another, stays open with that tab, also when the panel closes before the next turn of the run loop removes it.
        if closingPage { retirePage(of: preview) }
        if hadFocus || releasedFocus || pendingPresentationOwnedFocus { focusPage(leaving: view) }
    }

    // MARK: Tabs

    /// Opens a tab at `url` in the current space and the default engine, and selects it.
    func openTab(url: URL) {
        if isPrivate { _ = session.openPrivateTab(url: url, in: self); return }
        selectTab(session.openTab(url: url, in: currentSpaceID, select: false).id)
    }

    /// Shows a page that one of the window's pages or its preview opened, which a runtime of the Persona created, in a new tab: selected in the current space of a main window, or in a small window of its own beside a small window, which shows only its tab (open decision 11). A page of another Persona, as from a preview that stayed open while the window moved to another Persona's space, goes to its Persona's preferred space instead. `opener` is the page that opened it, which the window returns to when the new page closes itself.
    func showOpenedPage(_ webContents: any EngineWebContents, personaID: Persona.ID, opener: (any EngineWebContents)? = nil, preferredEngine: EngineKind? = nil) {
        if let id = privateSessionID {
            guard personaID == id else { return }
            if privateOwnerID != nil {
                _ = session.openPrivateTab(url: webContents.url, in: self, engine: preferredEngine ?? webContents.engineKind)
                session.retire(webContents, of: id)
                return
            }
            let tab = session.adoptPrivate(webContents, sessionID: id, ownerID: nil, opener: opener)
            if let preferredEngine { tab.preferredEngine = preferredEngine }
            selectTab(tab.id)
            return
        }
        switch kind {
        case .main:
            selectTab(session.adopt(webContents, spaceID: currentSpaceID, personaID: personaID, pinned: false, select: false, opener: opener, preferredEngine: preferredEngine).id)
        case .small: session.openSmallWindow(webContents, spaceID: currentSpaceID, personaID: personaID, opener: opener, preferredEngine: preferredEngine)
        }
    }

    /// Whether the selected tab's page fills the window in fullscreen, without margins or the controls around the page.
    var isPageFullscreen: Bool { fullscreenTabID != nil && fullscreenTabID == selectedTabID }

    /// Records whether the tab's page fills the window.
    func setPageFullscreen(_ isFullscreen: Bool, of tab: Tab) {
        if isFullscreen {
            fullscreenTabID = tab.id
        } else if fullscreenTabID == tab.id {
            fullscreenTabID = nil
        }
    }

    /// The preview panel is what the user sees, so it closes instead of the tab under it. A window with no tab selected closes itself while another browser window stays open.
    public func closeSelectedTab() {
        if preview != nil { return dismissPreview() }
        if let tab = selectedTab { return session.requestCloseTab(tab) }
        if session.windows.count > 1 { nsWindow?.performClose(nil) }
    }

    /// Closes other tabs in the selected tab's space, keeping pinned tabs, the tabs of small windows, and agents' tabs. A small window has no other tabs.
    public func closeOtherTabs() {
        if isPrivate {
            privateTabs.filter { $0.id != selectedTabID }.forEach(session.requestCloseTab)
            return
        }
        guard kind == .main, let selected = selectedTab else { return }
        for tab in session.tabs where tab.spaceID == selected.spaceID && tab.isListedInSidebar && !tab.isPinned && tab.agentOwnerID == nil && tab.id != selected.id {
            session.requestCloseTab(tab)
        }
    }

    /// The current space's tab rows in sidebar order: pinned first, then open. A collapsed folder, at any level, shows only the selected tab. The selected tab keeps its place among them when the sidebar does not list it, as an agent's tab that `hand_to_user` moved to a small window, so that its neighbors can still be selected.
    private var orderedTabs: [Tab] {
        if isPrivate { return privateTabs }
        let tree = session.folderTree
        return (tree.tabs(in: currentSpaceID, pinned: true) + tree.tabs(in: currentSpaceID, pinned: false)).filter { $0.id == selectedTabID || ($0.isListedInSidebar && !tree.isInCollapsedFolder($0)) }
    }

    /// Numbered rows follow the visible outline. Expanded folder headers take no number.
    private var numberShortcutRows: [FolderTree.Row] {
        if isPrivate { return privateTabs.map { .tab($0, depth: 0) } }
        let tree = session.folderTree
        var rows = tree.rows(in: currentSpaceID, pinned: true, showingInCollapsedFolders: { $0.id == selectedTabID })
            + tree.rows(in: currentSpaceID, pinned: false, showingInCollapsedFolders: { $0.id == selectedTabID })
        if let folderID = numberShortcutFolderID,
           let index = rows.firstIndex(where: { $0.id == folderID }),
           let folder = tree.folder(folderID), !folder.isCollapsed {
            let depth = rows[index].depth
            rows = Array(rows.dropFirst(index + 1).prefix { $0.depth > depth })
        }
        return rows.filter { row in
            if case .folder(let folder, _) = row { return folder.isCollapsed }
            return true
        }
    }

    /// Selects a visible numbered tab, or opens a collapsed folder and numbers only its contents.
    public func selectTab(at index: Int) {
        lastNumberShortcutChange = nil
        let rows = numberShortcutRows
        guard rows.indices.contains(index) else { return }
        selectNumberShortcut(rows[index])
    }

    /// Command-9 selects the last numbered item in the current space or folder.
    public func selectLastTab() {
        lastNumberShortcutChange = nil
        if let last = numberShortcutRows.last { selectNumberShortcut(last) }
    }

    /// What the last number shortcut changed, which the same number pressed again undoes before it switches spaces (`undoLastNumberShortcut()`).
    private enum NumberShortcutChange {
        case tab(previous: UUID?)
        case folder(UUID)
    }
    private var lastNumberShortcutChange: NumberShortcutChange?

    /// Undoes what the last number shortcut changed, the selected tab or a folder it opened or closed, so that the same number pressed twice switches spaces as if it had been pressed only that way.
    public func undoLastNumberShortcut() {
        guard let change = lastNumberShortcutChange else { return }
        lastNumberShortcutChange = nil
        switch change {
        case .tab(let previous):
            if selectedTabID != previous { selectTab(previous) }
        case .folder(let id):
            session.toggleCollapsed(ofFolder: id)
            if numberShortcutFolderID == id { numberShortcutFolderID = nil }
        }
    }

    private func selectNumberShortcut(_ row: FolderTree.Row) {
        switch row {
        case .tab(let tab, _):
            lastNumberShortcutChange = .tab(previous: selectedTabID)
            selectTab(tab.id)
        case .folder(let folder, _):
            lastNumberShortcutChange = .folder(folder.id)
            withAnimation(SpaceTabsView.folderMotion) {
                session.toggleCollapsed(ofFolder: folder.id)
                numberShortcutFolderID = folder.id
            }
            CommandKeyState.shared.showFolderShortcuts()
        }
    }

    /// Releasing Command resets the numbering without collapsing folders opened by a shortcut.
    func resetNumberShortcutScope() {
        if numberShortcutFolderID != nil { numberShortcutFolderID = nil }
    }

    /// Whether this space has an expanded local or visible remote folder.
    public var canCollapseAllFolders: Bool {
        guard kind == .main, !isPrivate else { return false }
        return session.folders.contains { $0.spaceID == currentSpaceID && !$0.isCollapsed }
            || session.remoteTabs(in: currentSpace).contains { !session.collapsedRemoteTabGroupIDs.contains($0.id) }
    }

    /// Collapses this space's folders at every depth and leaves the selected page in place.
    public func collapseAllFolders() {
        guard kind == .main, !isPrivate else { return }
        resetNumberShortcutScope()
        withAnimation(SpaceTabsView.folderMotion) { session.collapseFolders(in: currentSpaceID) }
    }

    /// The first eight items use 1 through 8; a later last item uses 9.
    var shortcutNumbers: [UUID: Int] {
        let rows = numberShortcutRows
        var numbers: [UUID: Int] = [:]
        for (index, row) in rows.prefix(8).enumerated() {
            numbers[row.id] = index + 1
        }
        if rows.count > 8, let last = rows.last { numbers[last.id] = 9 }
        return numbers
    }

    public func shortcutNumber(for tab: Tab) -> Int? {
        shortcutNumbers[tab.id]
    }

    /// Selects the next or previous visible tab in sidebar order, wrapping at either end.
    public func selectAdjacentTab(forward: Bool) {
        let ordered = orderedTabs
        guard let index = ordered.firstIndex(where: { $0.id == selectedTabID }) else { return }
        selectTab(ordered[(index + (forward ? 1 : ordered.count - 1)) % ordered.count].id)
    }

    /// Swaps the selected tab with its neighbor in its folder, or among its space's pinned or open tabs outside folders.
    public func moveSelectedTab(up: Bool) {
        selectedTab.map { session.moveTab($0, up: up) }
    }

    /// Loads a URL when the text parses as one, otherwise runs a web search.
    public func navigate(to input: String) {
        guard let url = BrowserSession.destination(forInput: input, siteSearch: session.siteSearch) else { return }
        if let tab = selectedTab {
            tab.forgetExternalAppDecline()
            tab.userDidNavigate()
            tab.pendingCause = nil
            tab.webContents.navigationController.load(URLRequest(url: url))
        } else {
            openTab(url: url)
        }
    }

    // MARK: Command palette

    /// Opens the palette in a mode and records where it appeared from.
    public func showCommandPalette(_ mode: CommandPaletteMode, from origin: CommandPaletteOrigin = .keyboard) {
        commandPaletteOrigin = origin
        if commandPaletteMode != mode { commandPaletteGeneration += 1 }
        commandPaletteMode = mode
    }
    /// Closes the palette and returns keyboard focus to the page.
    public func dismissCommandPalette() {
        commandPaletteMode = nil
        focusPage()
    }

    /// Navigates the selected tab, or opens a new tab, for the submitted text. An internal page's address loads the page's file like any address (`BrowserSession.url(forInput:)`).
    public func submitCommandPalette(_ input: String, bypassSiteRules: Bool = false) {
        defer {
            commandPaletteMode = nil
            focusPage()
        }
        guard let mode = commandPaletteMode, let url = BrowserSession.destination(forInput: input, siteSearch: session.siteSearch) else { return }
        if !isPrivate, !bypassSiteRules, let destination = session.destination(forOpening: currentSpace, url: url) {
            session.googleAccounts.adoptAccount(named: url, in: destination.space.resolvedPersonaID)
            session.openRoutedTab(url: url, destination: destination, source: self, background: false)
            return followPopupHost()
        }
        // An account the typed address names is the user's choice: it becomes the Persona's current one, so the account rule keeps it, and later addresses without one follow it.
        if !isPrivate { session.googleAccounts.adoptAccount(named: url, in: mode == .editCurrent ? selectedTab?.personaID ?? personaID : personaID) }
        switch mode {
        case .editCurrent where selectedTab != nil:
            followPopupHost()
            navigate(to: input)
        case .editCurrent, .newTab: openTab(url: url)
        }
    }

    public func focusCommandBar(from origin: CommandPaletteOrigin = .keyboard) { showCommandPalette(selectedTab == nil ? .newTab : .editCurrent, from: origin) }

    /// Shows an internal page, as Help ▸ Arch Changes, the launch's Arch Changes, and an agent's step do: selects a tab of the window's Persona, or of its private session, that already shows it, one in the current space first, or else opens the page in a new tab of the window.
    public func showInternalPage(_ page: InternalPage) {
        let tabs = isPrivate ? privateTabs : kind == .main ? session.tabs.filter { $0.isListedInSidebar && $0.agentOwnerID == nil && $0.personaID == personaID && !$0.isPrivate } : []
        let destination = page.destination
        let showing = tabs.filter { tab in
            if page == .flags { return InternalPage(url: tab.url) == page }
            return tab.url?.withoutFragment == destination
        }
        // A tab of the current space before one of another space, which selecting would switch to.
        if let tab = showing.first(where: { $0.spaceID == currentSpaceID }) ?? showing.first {
            selectTab(tab.id)
            focusPage()
            return
        }
        openTab(url: destination)
    }

    /// Ends the fullscreen of the page that fills the window, as Escape does.
    public func exitPageFullscreen() {
        guard let id = fullscreenTabID else { return }
        fullscreenTabID = nil
        session.allTabs.first { $0.id == id }?.webContents.exitFullscreen()
    }

    /// Whether the selected tab has a prompt, which its card shows over the page. The page's own commands, such as find, printing, and Clear Site Data, wait for the answer.
    var hasPromptOnSelectedTab: Bool { session.prompts.hasPrompt(for: selectedTabID) }

    /// Returns keyboard focus to the page after the palette or the question popover closes. Runs after the next layout pass so a new tab's view is in the window, and leaves a page that another window has taken in the meantime alone. A newly opened agent panel keeps its focus, as when the second Find shortcut closes Find and opens a task. Given the view that focus is `leaving`, focus moves only while it is still there or nowhere, so a field the user clicked in the meantime keeps it.
    func focusPage(leaving previous: NSView? = nil) {
        // The page is still in the window that keeps it until its last look is taken.
        if arrivingTabID != nil, arrivingTabID == selectedTabID, preview == nil {
            focusesArrivingPage = true
            return
        }
        let agentPanelAtRequest = agentPanel
        DispatchQueue.main.async { [weak self] in
            guard let self, self.agentPanel == agentPanelAtRequest, !self.isPreviewDismissing, self.preview?.isPresentationReady != false,
                  let view = self.preview?.webContents.view ?? self.selectedTab?.webContents.view,
                  let window = view.window, window === self.nsWindow else { return }
            if let previous, let responder = window.firstResponder, responder !== window,
               (responder as? NSView)?.isDescendant(of: previous) != true { return }
            // A card over the page takes the keys in its place.
            if self.preview == nil, self.hasPromptOnSelectedTab {
                self.promptFocusRequests += 1
                return
            }
            // The notice over a page that stopped leaves the keys to the window (`PageCrashNoticeView`).
            let hasStopped = self.preview == nil && self.selectedTab?.hasCrashed == true
            window.makeFirstResponder(hasStopped ? nil : Self.viewTakingFocus(in: view))
        }
    }

    /// The view that takes the keys of a page whose engine view is `view`: the engine view when it takes focus, as WebKit's page view does, which passes it to its web view, or else the topmost visible view inside it that does. On Chromium that is the current page's view within CEF's view, the one CEF focuses, because CEF's view takes no focus: keys sent to it reach no view, and while it has the window's focus AppKit can hold it, though CEF closes the browser only once that view is released (`DetachBrowserView` in the bridge). Topmost first, because the page lies above views the adapter keeps below it, such as a Chromium video's picture-in-picture source view. Visible first, because Chromium adds each page's view below the others and only hides the view of a page it leaves for another site, which stays above while that page is in the back-forward cache. While every such view is hidden, as while Chromium has not shown a new page's view yet, the topmost one; `nil`, which leaves the focus to the window, while no view takes it, as before the engine has made the page's view.
    static func viewTakingFocus(in view: NSView) -> NSView? {
        viewTakingFocus(in: view, skippingHidden: true) ?? viewTakingFocus(in: view, skippingHidden: false)
    }

    /// Finds the frontmost descendant that accepts focus, optionally ignoring hidden views.
    private static func viewTakingFocus(in view: NSView, skippingHidden: Bool) -> NSView? {
        if view.acceptsFirstResponder { return view }
        return view.subviews.reversed().lazy
            .filter { !(skippingHidden && $0.isHidden) }
            .compactMap { viewTakingFocus(in: $0, skippingHidden: skippingHidden) }
            .first
    }

    /// Moves keyboard focus to the selected tab's page, or its card, from another pane of the split view on screen, whose page or card stays in the window and would keep the keys. Checks after the event that changed the selection, so a pane that a click selected has taken focus itself by then and keeps the element focused in it.
    private func focusSelectedPane() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let isFocusInOtherPane = self.tabsOnScreen.contains { pane in
                let view = pane.webContents.view
                return pane.id != self.selectedTabID && (view.window?.firstResponder as? NSView)?.isDescendant(of: view) == true
            }
            let isFocusOnOtherCard = self.focusedPromptTabID.map { $0 != self.selectedTabID && $0 != self.preview?.promptID } ?? false
            if isFocusInOtherPane || isFocusOnOtherCard { self.focusPage() }
        }
    }

    /// Records whether a field over the selected tab's page has the keyboard focus (`PageField`).
    func pageField(_ field: PageField, isFocused: Bool) {
        guard focusedPageFields.contains(field) != isFocused else { return }
        if isFocused { focusedPageFields.insert(field) } else { focusedPageFields.remove(field) }
    }

    // MARK: Plugins

    /// A plugin panel shown in the sidebar for one space.
    struct SidebarPluginPanel {
        let spaceID: Space.ID
        let title: String
        let controller: NSViewController
    }

    /// Shows a plugin's sidebar panel while its space and plugin remain active.
    func showSidebarPanel(_ controller: NSViewController, for item: Attributed<PluginSidebarItem>, in space: Space.ID, plugins: PluginManager) {
        guard currentSpaceID == space else { return }
        closeSidebarPanel()
        sidebarPanel = SidebarPluginPanel(spaceID: space, title: item.item.title, controller: controller)
        (controller as? any PluginEndingPanel)?.onEnd = { [weak self] in self?.closeSidebarPanel() }
        sidebarPanelObserver = plugins.$plugins.sink { [weak self] installed in
            guard let self, self.sidebarPanel?.controller === controller else { return }
            if !installed.contains(where: { $0.id == item.plugin && $0.isEnabled }) { self.closeSidebarPanel() }
        }
    }

    /// Detaches and dismisses the plugin panel shown in the sidebar. The panel's page ends when its view leaves the window, so the panel closes whenever the column that shows it goes: on Back, a change of space, the library, hiding the sidebar, a page entering fullscreen, or the floating card closing.
    func closeSidebarPanel() {
        (sidebarPanel?.controller as? any PluginEndingPanel)?.onEnd = nil
        sidebarPanelObserver = nil
        sidebarPanel = nil
    }

    /// The plugins of the window's Persona, whose contributions the window shows; for a private window, its copy of the plugins the user allows in private windows (`BrowserSession.plugins(in:)`).
    var plugins: PluginManager {
        session.plugins(in: personaID)
    }

    /// Runs a plugin command on the selected tab through the plugins of the window's Persona, as the palette, the Plugins menu, and sidebar items do.
    public func runPluginCommand(_ command: PluginCommandRef, source: PluginInvocation.Source = .menu, argument: String? = nil) {
        let invocation = PluginInvocation(tab: selectedPluginTab(of: personaID), source: source, argument: argument)
        let plugins = self.plugins
        Task { await plugins.run(command, invocation) }
    }

    /// Runs a plugin command from a tab row's context menu on that tab, with the plugins of the tab's Persona.
    func runPluginCommand(_ command: PluginCommandRef, onTab tab: Tab, argument: String? = nil) {
        let invocation = PluginInvocation(tab: session.pluginTab(tab), source: .contextMenu, argument: argument)
        let document = tab.documentID
        Task { [weak tab] in
            guard let tab, tab.documentID == document, session.allTabs.contains(where: { $0 === tab }) else { return }
            await session.plugins(in: tab.personaID).run(command, invocation)
        }
    }

    /// Runs a plugin command from a space's menu on the selected tab, with the space and the plugins of its Persona.
    func runPluginCommand(_ command: PluginCommandRef, inSpace space: Space, argument: String? = nil) {
        guard !isPrivate else { return }
        let invocation = PluginInvocation(tab: selectedPluginTab(of: space.resolvedPersonaID), spaceID: space.id, argument: argument)
        Task {
            guard session.spaces.contains(where: { $0.id == space.id && $0.resolvedPersonaID == space.resolvedPersonaID }) else { return }
            if let target = invocation.tab {
                guard let tab = selectedTab, tab.id == target.id, tab.documentID == target.documentID else { return }
            }
            await session.plugins(in: space.resolvedPersonaID).run(command, invocation)
        }
    }

    /// The selected tab, for the plugins of `personaID`, before the manager applies a plugin's grant: for their commands, and for their `selectedTab()` from the window that last became main. A plugin sees only its Persona's tabs, so it gets no tab of another Persona, such as a favorite's, and none while the preview panel covers the tab's page.
    func selectedPluginTab(of personaID: Persona.ID) -> PluginTab? {
        guard !isSelectedPageCovered, let tab = selectedTab, tab.personaID == personaID else { return nil }
        return session.pluginTab(tab)
    }

    // MARK: Page reader and questions

    /// The reader opens beside a selected tab, and closes at any time.
    public var canTogglePageReader: Bool {
        isPageReaderVisible || selectedTab != nil
    }

    /// Shows or hides the page reader. Showing it summarizes the selected tab's page unless its conversation has begun or AI is off for its site; hiding it has the session stop the reader's replies (`BrowserSession.pageReaderDidHide`). The agent panel, which takes the same place, closes.
    public func togglePageReader() {
        // Replacing the agent panel keeps the same column. Sliding both headers would overlap their controls.
        withAnimation(agentPanel == nil ? SidebarView.pageSpring : nil) {
            isPageReaderVisible.toggle()
            if isPageReaderVisible { agentPanel = nil }
        }
        if isPageReaderVisible {
            selectedTab.map(session.pageAssistant.readerDidShow)
        } else {
            session.pageReaderDidHide(in: self)
        }
    }

    // MARK: Agent panel

    /// Whether a connected model can run a session, for the palette's Ask Agent row and Continue as Agent Task. A private window that an agent opened belongs to that agent alone, so the user's tasks start in no such window, which keeps the agent's storage apart from every other session's.
    var canStartAgentTask: Bool {
        privateOwnerID == nil && !(session.agents?.agentModels().isEmpty ?? true)
    }

    /// Where a session started in this window goes and what it starts with: the window's current space, which for a small window is the space Move to Main Window would use, its Persona, and the selected tab unless the preview covers it. A private window's session runs in the window's private session instead.
    func agentComposerContext(text: String = "") -> AgentComposerContext {
        let selected = selectedTab.map(BrowserAgentHost.info(of:))
        if let privateSessionID {
            return Self.privateAgentComposerContext(privateSessionID, selectedTab: selected, isPageCovered: isSelectedPageCovered, text: text)
        }
        return Self.agentComposerContext(in: currentSpace, personas: session.personas, selectedTab: selected, isPageCovered: isSelectedPageCovered, text: text)
    }

    /// The context for a private window's session `id`, which stands in for the Persona and the space, with `selectedTab` unless the preview covers its page.
    static func privateAgentComposerContext(_ id: UUID, selectedTab: AgentTabInfo?, isPageCovered: Bool, text: String) -> AgentComposerContext {
        AgentComposerContext(personaID: id, spaceID: id, place: AgentService.privateWindowPlace, tab: isPageCovered ? nil : selectedTab, text: text, privateSessionID: id)
    }

    /// The context for `space` and its Persona among `personas`, named "Persona / Space", with `selectedTab` unless the preview covers its page.
    static func agentComposerContext(in space: Space, personas: [Persona], selectedTab: AgentTabInfo?, isPageCovered: Bool, text: String) -> AgentComposerContext {
        let persona = personas.first { $0.id == space.resolvedPersonaID }?.name ?? localized("Default")
        return AgentComposerContext(personaID: space.resolvedPersonaID, spaceID: space.id, place: "\(persona) / \(space.name)", tab: isPageCovered ? nil : selectedTab, text: text)
    }

    /// The sidebar command is about its row, including a background tab, while the window keeps its selected page.
    func sidebarAgentDraft(for tab: Tab, settings: AISettingsStore? = nil) -> AgentComposerContext? {
        // A private window's row is one of its own private session's tabs, in a window the user opened.
        guard tab.privateSessionID == privateSessionID, privateOwnerID == nil else { return nil }
        let settings = settings ?? session.ai.settings
        guard kind == .main, session.agents != nil, settings.route(for: .agent).isEnabled, tab.personaID == personaID, tab.isLoaded,
              session.allTabs.contains(where: { $0 === tab }) else { return nil }
        if let privateSessionID {
            let context = Self.privateAgentComposerContext(privateSessionID, selectedTab: BrowserAgentHost.info(of: tab), isPageCovered: false, text: "")
            return context.attachableTab == nil ? nil : context
        }
        return Self.sidebarAgentDraft(for: BrowserAgentHost.info(of: tab), in: currentSpace, personas: session.personas)
    }

    /// Builds a draft for a sidebar tab only when it belongs to the space and can be attached.
    static func sidebarAgentDraft(for tab: AgentTabInfo, in space: Space, personas: [Persona]) -> AgentComposerContext? {
        // An open favorite belongs to its Persona across spaces. Its window supplies the task's destination.
        guard tab.spaceID == nil || tab.spaceID == space.id else { return nil }
        let context = agentComposerContext(in: space, personas: personas, selectedTab: tab, isPageCovered: false, text: "")
        return context.attachableTab == nil ? nil : context
    }

    /// Opens a reviewed sidebar tab in the agent composer, dropping its attachment if the page changed.
    func askAgentAboutSidebarTab(_ tab: Tab, reviewed: AgentComposerContext, settings: AISettingsStore? = nil) {
        guard let context = sidebarAgentDraft(for: tab, settings: settings), context.spaceID == reviewed.spaceID, context.personaID == reviewed.personaID,
              let document = context.tab, let original = reviewed.tab, document.id == original.id else { return }
        // A page the user did not see while the menu showed is never attached, as with askAgent.
        if document.documentID != original.documentID || document.url != original.url {
            context.tab = nil
            context.problem = localized("The page changed. Review the task before starting.")
        }
        showAgentPanel(.composer(context))
    }

    /// File ▸ New Agent Task: the composer for this Persona and space, with an empty task and the selected tab available to attach.
    public func showAgentComposer() {
        dismissSurfacesOverAgentComposer()
        let context = agentComposerContext()
        context.attachesTab = false
        showAgentPanel(.composer(context))
    }

    /// Explicit new tasks dismiss the surfaces that would intercept the draft's clicks and keys.
    private func dismissSurfacesOverAgentComposer() {
        isLibraryVisible = false
        showsAgentConversations = false
        if commandPaletteMode != nil { dismissCommandPalette() }
        cancelTabSwitcher()
    }

    /// The Arch Changes feedback button: a dedicated composer that asks what would make Arch easier to use. It attaches no tab and sends nothing. An open proposal stays as it is, and the space's own draft is never stored over or replaced.
    func suggestFeatureWithAgent() {
        // Without a model the panel still shows its setup note, so only the window and the agent service are required.
        guard privateOwnerID == nil, session.agents != nil else { return }
        dismissSurfacesOverAgentComposer()
        let fresh = agentComposerContext()
        // A kept proposal returns on the next click, unless its Persona or place changed since.
        if let kept = featureDrafts[fresh.spaceID], kept.personaID == fresh.personaID, kept.privateSessionID == fresh.privateSessionID {
            showAgentPanel(.composer(kept))
            return
        }
        fresh.tab = nil
        fresh.attachesTab = false
        fresh.isFeatureRequest = true
        showAgentPanel(.composer(fresh))
    }

    /// Starts an agent session on `task` at once in this window's Persona and space, sharing no page, as the device preview does to download frames; the session runs under the mode new sessions take. Without a model that can run it, or when it cannot start, the composer opens with the task to review.
    func startAgentTask(_ task: String) {
        isLibraryVisible = false
        let context = agentComposerContext(text: task)
        context.attachesTab = false
        context.tab = nil
        guard let agents = session.agents, canStartAgentTask else {
            showAgentPanel(.composer(context))
            return
        }
        context.applyDefaults(from: agents)
        do {
            let started = try agents.startSession(context.sessionStart(task: task, mode: agents.newSessionMode))
            showAgentSession(started.id)
        } catch {
            context.problem = error.localizedDescription
            showAgentPanel(.composer(context))
        }
    }

    func askAgentOffer(for text: String) -> AskAgentOffer? {
        AskAgentOffer(text: text, canRunSession: canStartAgentTask, context: agentComposerContext())
    }

    /// Start only with the place and disclosure offered in the palette. A changed context leaves the task for review.
    func askAgent(_ offer: AskAgentOffer) {
        guard let agents = session.agents else { return }
        // The palette can open over the library; accepting its task reveals an interactive panel.
        isLibraryVisible = false
        let context = agentComposerContext(text: offer.task)
        guard offer.matches(context) else {
            context.tab = nil
            context.problem = localized("The page, sharing setting, or destination changed. Review the task before starting.")
            showAgentPanel(.composer(context))
            return
        }
        guard canStartAgentTask else {
            showAgentPanel(.composer(context))
            return
        }
        context.applyDefaults(from: agents)
        do {
            let started = try agents.startSession(context.sessionStart(task: offer.task, mode: agents.newSessionMode))
            showAgentSession(started.id)
        } catch {
            context.problem = error.localizedDescription
            showAgentPanel(.composer(context))
        }
    }

    /// Ask Agent beside the find bar's Not found (docs/agents.md, In the browser ▸ Starting a session): the palette's Ask Agent offer for a task that asks for what the search names on this page, with the selected tab attached. Nil while the search finds something or nothing is typed, while no connected model can run a session or the window cannot start one (`canStartAgentTask`), and while the page cannot be shared with an agent or AI is off for its site.
    func findAskAgentOffer() -> AskAgentOffer? {
        guard let url = selectedTab?.url,
              let task = Self.findAgentTask(isFindBarVisible: isFindBarVisible, numberOfMatches: findResult?.numberOfMatches, search: findText,
                                            pageAllowsAI: session.ai.settings.allowsAI(on: url)) else { return nil }
        let context = agentComposerContext()
        guard context.attachableTab != nil else { return nil }
        return AskAgentOffer(text: task, canRunSession: canStartAgentTask, context: context)
    }

    /// The task Ask Agent in the find bar starts with: find what the search names on this page. Nil unless the open bar's search found nothing, for a search of only spaces, and on a site where AI is off.
    static func findAgentTask(isFindBarVisible: Bool, numberOfMatches: Int?, search: String, pageAllowsAI: Bool) -> String? {
        let search = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isFindBarVisible, numberOfMatches == 0, pageAllowsAI, !search.isEmpty else { return nil }
        return localized("Find content related to \u{201C}\(search)\u{201D} on this page.")
    }

    /// Starts the find bar's Ask Agent at once, as the palette's does, and closes the bar, whose search the agent now carries. A click between a change of the text and its answer does nothing, since the bar still shows what the text before it found.
    func askAgentFromFindBar(_ offer: AskAgentOffer) {
        guard findResultText == findText else { return }
        hideFindBar()
        askAgent(offer)
    }

    /// Continue as Agent Task in the page reader and the question popover, whose questions are about the selected tab's page: the composer with the question and that tab.
    func continueAsAgentTask(_ question: String, from source: AgentHandoffSource, excerpt: AgentReaderExcerpt?) {
        let settings = session.ai.settings
        guard !isSelectedPageCovered, let tab = selectedTab, tab.id == source.tabID, tab.documentID == source.documentID,
              let url = tab.url, url == source.url, settings.allowsAI(on: url) else { return }
        if let id = source.questionID {
            guard pageQuestion?.id == id else { return }
        } else if !isPageReaderVisible {
            return
        }
        let context = agentComposerContext(text: question)
        if let excerpt, let attached = context.attachableTab, excerpt.matches(attached) {
            context.readerExcerpt = excerpt
        }
        closePageQuestion()
        showAgentPanel(.composer(context))
    }

    /// Resolve the live owner again when a menu action or its confirmation returns.
    func agentSession(of folder: TabFolder) -> AgentSession? {
        guard let id = folder.agentSessionID, let owner = session.agents?.session(withID: id),
              !owner.hasEnded, owner.spaceID == currentSpaceID, owner.personaID == personaID,
              session.folders.contains(where: { $0.id == folder.id && $0.agentSessionID == id && $0.spaceID == currentSpaceID }) else { return nil }
        return owner
    }

    /// Actions available for a folder owned by an agent session.
    enum AgentFolderAction { case show, stop, keepTabs, deleteSession }

    /// Performs an agent folder action only while the reviewed session still owns it.
    func perform(_ action: AgentFolderAction, on folder: TabFolder, reviewed owner: AgentSession) async {
        guard agentSession(of: folder) === owner else { return }
        switch action {
        case .show: showAgentSession(owner.id)
        case .stop: if owner.isTurnRunning { owner.stop() }
        case .keepTabs: session.keepTabs(ofFolder: folder.id)
        case .deleteSession: await session.agents?.deleteSession(owner.id)
        }
    }

    /// The panel's menu keeps only the folder it displayed in this window's conversation.
    var panelKeepTabsAction: (() -> Void)? {
        guard case .session(let id) = agentPanel, let folder = session.folders.first(where: { $0.agentSessionID == id }),
              let owner = agentSession(of: folder) else { return nil }
        return { [weak self] in
            guard let self, self.agentPanel == .session(owner.id), self.agentSession(of: folder) === owner else { return }
            self.session.keepTabs(ofFolder: folder.id)
        }
    }

    /// Shows a session in the panel, as a row or the indicator's menu does.
    public func showAgentSession(_ id: UUID) {
        showAgentPanel(.session(id))
    }

    /// A step's tab button: a small window's tab brings its small window forward, since another window that selected it would close that window and keep the tab out of every list; any other tab is selected here, or, since a small window shows only its own tab, in the main window, which comes forward. A tab that has closed shows nothing.
    func showAgentTab(_ id: UUID) {
        let id = session.agentExtensionPopups.shownTabID(for: id)
        guard let tab = session.allTabs.first(where: { $0.id == id }) else { return }
        guard !tab.isInSmallWindow else {
            session.window(showing: tab)?.nsWindow?.makeKeyAndOrderFront(nil)
            return
        }
        guard kind == .small else { return selectTab(id) }
        let target = session.sidebarTarget()
        target.selectTab(id)
        target.nsWindow?.makeKeyAndOrderFront(nil)
    }

    /// A page read this turn can already be on screen in another window, including a split pane.
    func showReadTab(_ id: UUID) {
        let id = session.agentExtensionPopups.shownTabID(for: id)
        guard let tab = session.allTabs.first(where: { $0.id == id }), tab.isLoaded else { return }
        let destination: BrowserWindowModel
        if let owner = session.window(showing: tab) {
            destination = owner
        } else {
            guard !tab.isInSmallWindow else { return }
            destination = kind == .main ? self : session.sidebarTarget()
        }
        destination.closeLinkPreview()
        destination.commandPaletteMode = nil
        if destination.selectedTabID != id { destination.selectTab(id) }
        if destination !== self { destination.nsWindow?.makeKeyAndOrderFront(nil) }
    }

    /// A reply link opens in the invoking Persona, in the current space or a small window of its own.
    func openReplyLink(_ url: URL, in personaID: Persona.ID) {
        // A private window's links stay in its private session.
        if isPrivate { _ = session.openPrivateTab(url: url, in: self); return }
        switch kind {
        case .main:
            let space = self.personaID == personaID ? currentSpaceID : session.preferredSpace(in: personaID).id
            selectTab(session.openTab(url: url, in: space, select: false).id)
        case .small: _ = session.openSmallWindow(url: url, engine: session.defaultEngine, spaceID: currentSpaceID, personaID: personaID)
        }
    }

    var resumableAgentDraft: AgentComposerContext? {
        guard let draft = agentDrafts[currentSpaceID], draft.personaID == personaID,
              !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.hasAttachments else { return nil }
        return draft
    }

    /// Each window has one local draft per space. A blank one gives way.
    func canReceiveAgentDraft(_ draft: AgentComposerContext) -> Bool {
        agentDrafts[draft.spaceID].map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true
    }

    /// A blank composer that shows for the same space gives way to the moved draft, so the panel shows the draft this window keeps.
    func receiveAgentDraft(_ draft: AgentComposerContext, showing: Bool) {
        if case .composer(let shown) = agentPanel, shown.spaceID == draft.spaceID {
            showAgentPanel(.composer(draft))
        } else if showing && agentPanel == nil && !isPageReaderVisible {
            showAgentPanel(.composer(draft))
        } else {
            agentDrafts[draft.spaceID] = draft
        }
    }

    /// An open panel and this space’s unfinished setup draft stay reachable before a model can run.
    public var canToggleAgentPanel: Bool { agentPanel != nil || (privateOwnerID == nil && resumableAgentDraft != nil) || canStartAgentTask }

    /// Hides the panel, or resumes its draft in this space before showing the most recent session or a new composer.
    /// View ▸ Show Earlier Agent Tasks: the panel's sidebar of earlier conversations, opening the panel first when it is closed.
    public func toggleAgentConversations() {
        if agentPanel == nil {
            // The panel opens with its sidebar already out, so that it draws it from the start.
            toggleAgentPanel()
            showsAgentConversations = agentPanel != nil
            return
        }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { showsAgentConversations.toggle() }
    }

    public func toggleAgentPanel() {
        guard agentPanel == nil else { return hideAgentPanel() }
        if let draft = resumableAgentDraft {
            // The draft was hidden with the panel. Released here rather than on hiding, since the composer can still draw during the closing animation.
            draft.releaseGreeting()
            showAgentPanel(.composer(draft))
        } else if let latest = session.agents?.sessions.last(where: { $0.spaceID == currentSpaceID }) {
            showAgentSession(latest.id)
        } else {
            showAgentComposer()
        }
    }

    /// Hides the agent column with the sidebar's spring animation.
    /// Shows a conversation from the agent panel's sidebar: an open session at once, or a kept one reopened. The sidebar closes, so that the conversation has the panel's width.
    func openAgentConversation(_ id: UUID) {
        guard let agents = session.agents else { return }
        do {
            let opened = try agents.reopenSession(id)
            showAgentSession(opened.id)
            showsAgentConversations = false
        } catch {
            let message = (error as? AgentService.SessionError)?.message ?? error.localizedDescription
            WindowCards.show(.notice(title: localized("The conversation could not open."), message: message), on: nsWindow) { _ in }
        }
    }

    public func hideAgentPanel() {
        withAnimation(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? nil : SidebarView.pageSpring) { agentPanel = nil }
    }

    /// Raised to put the keyboard in the agent panel's field again (`agentFieldFocusRequest`).
    @Published private(set) var agentFieldFocusRequests = 0
    /// The agent panel's frame in the window, which `AgentPanelFocusAnchor` keeps, for whether the keyboard is in the panel.
    weak var agentPanelAnchor: NSView?

    /// Whether the window's first responder lies in the open agent panel, as its task or message field, a card's answer field, or the title being renamed.
    var isAgentPanelFocused: Bool {
        guard agentPanel != nil, let window = nsWindow, let anchor = agentPanelAnchor, anchor.window === window,
              let responder = window.firstResponder as? NSView, responder.window === window else { return false }
        let panel = anchor.convert(anchor.bounds, to: nil)
        let field = responder.convert(responder.visibleRect, to: nil)
        return panel.contains(CGPoint(x: field.midX, y: field.midY))
    }

    /// Command-F pressed twice while the agent panel is open: a panel without the keyboard takes it back in its field, and a panel with it closes. An outside client's panel, which has no field, closes.
    public func focusOrHideAgentPanel() {
        guard let content = agentPanel else { return }
        if case .client = content { return hideAgentPanel() }
        guard !isAgentPanelFocused else { return hideAgentPanel() }
        // Release the engine's keyboard focus before the field asks for it, as Find does.
        nsWindow?.makeFirstResponder(nil)
        agentFieldFocusRequests += 1
    }

    /// Clears the submitted draft and shows its new agent session.
    func agentTaskDidStart(_ sessionID: UUID, from draft: AgentComposerContext) {
        if agentDrafts[draft.spaceID] === draft { agentDrafts[draft.spaceID] = nil }
        if featureDrafts[draft.spaceID] === draft { featureDrafts[draft.spaceID] = nil }
        showAgentSession(sessionID)
    }

    /// Shows agent content in the trailing column and preserves a composer's draft.
    private func showAgentPanel(_ content: AgentPanelContent) {
        if case .composer(let context) = content {
            if context.isFeatureRequest {
                featureDrafts[context.spaceID] = context
            } else {
                agentDrafts[context.spaceID] = context
            }
            // A reversal can keep the same editor. Leave its focus and selection intact.
            // A newly attached field asks for the keyboard on appearance.
            if agentPanel != nil || agentPanelAnchor?.window == nil {
                nsWindow?.makeFirstResponder(nil)
            }
        }
        if isPageReaderVisible { session.pageReaderDidHide(in: self) }
        let slide = !isPageReaderVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        withAnimation(slide ? SidebarView.pageSpring : nil) {
            isPageReaderVisible = false
            agentPanel = content
        }
    }

    /// Whether the palette offers Ask About This Page: a provider can answer, and the selected tab shows a page that the preview panel does not cover.
    var canAskAboutPage: Bool {
        guard !isSelectedPageCovered, !hasPromptOnSelectedTab, let url = selectedTab?.url else { return false }
        return session.ai.isAvailable(.pageQuestion) && PageAssistant.canRead(url)
    }

    /// Opens a question popover for the selected page when page questions are available.
    func askAboutPage() {
        guard canAskAboutPage, let tab = selectedTab else { return }
        openPageQuestion(in: tab, selection: nil)
    }

    /// From the page's context menu, so the tab is this window's selected tab: a click in another pane selects that pane's tab first.
    func askAboutSelection(_ selection: AISelection, in tab: Tab) {
        guard selectedTabID == tab.id, session.ai.isAvailable(.pageQuestion), !session.prompts.hasPrompt(for: tab.id),
              selection.pageURL == tab.url, PageAssistant.canRead(selection.pageURL) else { return }
        openPageQuestion(in: tab, selection: selection)
    }

    /// Closes the popover the user dismissed and gives the page keyboard focus again.
    func dismissPageQuestion(_ id: UUID) {
        guard pageQuestion?.id == id else { return }
        closePageQuestion()
        focusPage()
    }

    /// Closes the popover when it is about the tab's page.
    func closePageQuestion(ofTab id: UUID) {
        if pageQuestion?.tabID == id { closePageQuestion() }
    }

    /// Replaces the question popover with a conversation for the tab's current document.
    func openPageQuestion(in tab: Tab, selection: AISelection?) {
        pageQuestion?.conversation.cancel()
        pageQuestion = PageQuestion(tabID: tab.id, documentID: tab.documentID, selection: selection, conversation: session.pageAssistant.makeQuestionConversation(for: tab))
    }

    /// Cancels and removes the active page question conversation.
    private func closePageQuestion() {
        guard let pageQuestion else { return }
        pageQuestion.conversation.cancel()
        self.pageQuestion = nil
    }

    // MARK: Closing

    /// The agents indicator's row for a connected client: its panel, in place of whatever the column shows.
    func showClientPanel(_ ownerID: UUID) {
        showAgentPanel(.client(ownerID))
    }

    /// The window as `session.json` keeps it. The session also keeps it once the window closes.
    var record: SessionSnapshot.WindowRecord {
        SessionSnapshot.WindowRecord(id: id, frame: restorableFrame, currentSpaceID: currentSpaceID, selectedTabID: selectedTabID, isSidebarVisible: isSidebarVisible)
    }

    /// Lets go of what the window shows as it closes, so that other windows can show its tabs, which stay open (window rule 5): the page reader's replies about them, the palette, find, region capture, page fullscreen, the preview panel, the question popover, and the docked developer tools. The tabs' prompts stay with them and show in the next window that shows them.
    func prepareToClose() {
        cancelArrival()
        lastTransferID = nil
        if isPageReaderVisible { session.pageReaderDidHide(in: self) }
        commandPaletteMode = nil
        hideFindBar()
        cancelRegionCapture()
        exitPageFullscreen()
        // A tab's popups wait with their tab, which stays open.
        setAsidePreview()
        closePageQuestion()
        shownTabIDs = []
        // The panel's page takes its site's zoom with it.
        let panelTab = agentPanelTabID.flatMap { id in session.allTabs.first { $0.id == id } }
        agentPageCollapse?.cancel()
        agentPageExpansion = nil
        agentPanelTabID = nil
        agentPanelShowsTab = false
        panelTab?.webContents.endPlacementZoom()
        shownElsewhereImages = [:]
        shownElsewhereToolsImages = [:]
        devToolsDock.track(nil)
        endDevToolsCommandSearch()
    }

    /// Closes the window from code, as a small window does once its tab leaves or closes. AppKit would take an attached sheet away unanswered, so a sheet on the window, such as the print panel, Export as PDF's save panel, or a page's file chooser panel, ends first with Cancel; the window's cards end without an answer as it closes. The tab's other prompts wait for its next window.
    func close() {
        if let nsWindow, let sheet = nsWindow.attachedSheet {
            nsWindow.endSheet(sheet, returnCode: .cancel)
        }
        nsWindow?.close()
    }

    // MARK: Find in page

    /// Shows or drops the collapsed find bar while Find's first press waits for a second. It shows only where Find would open the bar.
    public func setFindPending(_ pending: Bool) {
        let shows = pending && !isFindBarVisible && shownSelectedTab != nil && preview == nil && !hasPromptOnSelectedTab
        // A new press keeps a leaving bar, which comes back as the magnifier.
        if shows { stopClosingFindBar() }
        if isFindPending != shows { isFindPending = shows }
    }

    /// Opens the bar and searches the current text. While the bar is open, this only returns focus to its field without moving the match. The bar does not open under the preview panel, whose page it would not search, while the page waits for the answer to its tab's prompt, or while another window shows the page.
    public func showFindBar() { showFindBar(forward: true) }

    private func showFindBar(forward: Bool) {
        // Find again, with the bar open, takes the keyboard back to its field with its text selected, as Find does in Mac apps; Escape and the close button close it.
        if isFindBarVisible {
            nsWindow?.makeFirstResponder(nil)
            findBarFocusRequests += 1
            return
        }
        guard shownSelectedTab != nil, preview == nil, !hasPromptOnSelectedTab else { return }
        // The page's engine view keeps the keyboard unless it lets go first, and the bar's field could not take it.
        nsWindow?.makeFirstResponder(nil)
        findBarFocusRequests += 1
        isFindPending = false
        // A bar that is still leaving comes back from where it is.
        stopClosingFindBar()
        isFindBarVisible = true
        runFind(forward: forward)
    }

    /// Stops the current search and returns keyboard focus to the selected page. The bar's close button, Escape, and every other way to close it go through here, so the bar always leaves the same way: whole, moving back out past the page's trailing edge as it fades, as long as a prompt card's departure. With Reduce Motion it leaves at once.
    public func hideFindBar() {
        guard isFindBarVisible else { return }
        isFindBarVisible = false
        findResult = nil
        selectedTab?.webContents.stopFind()
        focusPage()
        stopClosingFindBar()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let closing = findBarClosings
        isFindBarLeaving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + PromptMotion.departureDuration(reduceMotion: false)) { [weak self] in
            guard let self, findBarClosings == closing else { return }
            isFindBarLeaving = false
        }
    }

    /// Ends a leaving find bar's departure, as when the bar opens again or Find's first press shows the magnifier.
    private func stopClosingFindBar() {
        findBarClosings += 1
        if isFindBarLeaving { isFindBarLeaving = false }
    }

    /// Moves to the next match and shows the find bar if hidden so the user can see the search.
    public func findNext() {
        if !isFindBarVisible { showFindBar() } else { runFind(forward: true) }
    }

    /// Moves to the previous match, opening the find bar first if needed.
    public func findPrevious() {
        if !isFindBarVisible { showFindBar(forward: false) } else { runFind(forward: false) }
    }

    /// Searches the selected page and accepts only the latest search result.
    private func runFind(forward: Bool) {
        guard isFindBarVisible, let tab = selectedTab else { return }
        findGeneration += 1
        let generation = findGeneration
        let text = findText
        guard !text.isEmpty else {
            tab.webContents.stopFind()
            findResult = nil
            return
        }
        let page = tab.webContents
        page.find(text, forward: forward, matchCase: false) { [weak self, weak tab, weak page] result in
            guard let self, let tab, self.selectedTab === tab, tab.webContents === page,
                  self.isFindBarVisible, self.findGeneration == generation else { return }
            self.findResultText = text
            self.findResult = result
        }
    }

    // MARK: Sidebar and library

    var libraryHistoryModel: LibraryHistoryModel {
        if let model = retainedLibraryHistory, model.persona == personaID { return model }
        let model = LibraryHistoryModel(store: session.history, persona: personaID)
        retainedLibraryHistory = model
        return model
    }

    public func toggleSidebar() { isSidebarVisible.toggle() }

    /// Opens the library for its button or shortcut: on Downloads while the button marks new downloads, and otherwise on the tab the window shows last.
    private func openLibrary() {
        if !session.unseenDownloadIDs.isEmpty, libraryTab != .downloads {
            // The list is already there as the library comes in; only a choice between the tabs slides.
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { libraryTab = .downloads }
        }
        isLibraryVisible = true
    }

    /// Opens or closes the library where it is, as in the floating sidebar's card.
    func toggleLibraryInPlace() {
        if isLibraryVisible { isLibraryVisible = false } else { openLibrary() }
    }

    /// A small window shows the library in its main window. A main window with its sidebar hidden reveals both together.
    public func toggleLibrary() {
        guard !isPrivate else { return }
        if kind == .small {
            let main = session.sidebarTarget()
            main.isSidebarVisible = true
            main.openLibrary()
            main.nsWindow?.makeKeyAndOrderFront(nil)
            return
        }
        guard isSidebarVisible else {
            isSidebarVisible = true
            openLibrary()
            return
        }
        toggleLibraryInPlace()
    }

    /// History menu commands use the same list as the library's History tab.
    public func showHistoryInLibrary() {
        guard !isPrivate, kind == .main else { return }
        guard !showsSheetOrCard else { return }
        commandPaletteMode = nil
        exitPageFullscreen()
        libraryTab = .history
        isSidebarVisible = true
        isLibraryVisible = true
    }

    /// History ▸ Clear History…: asks in a card over the window for a time range and, with more than one Persona, whether to clear the window's Persona or every Persona, then clears it. Nothing shows while the window shows a sheet or another card.
    public func confirmClearHistory() {
        guard let nsWindow, !showsSheetOrCard else { return }
        let question = HistoryClearQuestion(persona: personaID, personas: session.personas.map { HistoryPersona(id: $0.id, name: $0.name) })
        var fields = [WindowCard.Field(id: "range", label: localized("Time Range"), kind: .choice(question.rangeTitles, selected: 0))]
        if let scopes = question.scopeTitles { fields.append(WindowCard.Field(id: "scope", label: localized("Persona"), kind: .choice(scopes, selected: 0))) }
        let store = session.history
        WindowCards.show(.confirm(title: question.title, message: question.message, action: question.action, isDestructive: true, symbol: "clock.arrow.circlepath", fields: fields), on: nsWindow) { answer in
            guard let answer, answer.isAction, let range = answer.choice("range") else { return }
            question.clear(store: store, rangeIndex: range, scopeIndex: answer.choice("scope"))
        }
    }

    /// Find searches history while that list is shown, otherwise the caller may search the page.
    public func focusLibraryHistorySearch() -> Bool {
        guard isShowingLibraryHistory else { return false }
        guard !showsSheetOrCard else { return true }
        libraryHistorySearchRequest &+= 1
        return true
    }

    public var isShowingLibraryHistory: Bool {
        !isPrivate && kind == .main && !isPageFullscreen && isSidebarVisible && isLibraryVisible && libraryTab == .history
    }

    // MARK: Navigation

    // While the preview panel shows, Back, Forward, and Reload act on its page instead of the tab under it. Each tells the tab that the user asked for the load (`Tab.userDidNavigate()`), Back and Forward only when there is a page to go to. The user's navigation drops the cause of one that code started (`Tab.pendingCause`).
    /// Goes back in the preview or selected tab. In a main window, a tab that a page opened and that has no earlier page closes instead, as ⌘W closes it, and the window selects the tab of the page that opened it (`Tab.closesOnBack`).
    public func goBack() {
        if let preview { return preview.webContents.navigationController.goBack() }
        if closesSelectedTabOnBack, let tab = selectedTab { return session.requestCloseTab(tab, returningToOpener: true) }
        guard let tab = selectedTab else { return }
        if tab.webContents.canGoBack { tab.userDidNavigate() }
        tab.pendingCause = nil
        tab.webContents.navigationController.goBack()
    }
    /// Whether Back closes the selected tab rather than going back (`goBack()`): in a main window, with no preview over the tab, which a page opened and which has no earlier page (`Tab.closesOnBack`). A back swipe over its page then closes it too, which the engine, with no earlier page, would ignore (`PageBackSwipe`).
    public var closesSelectedTabOnBack: Bool { preview == nil && kind == .main && selectedTab?.closesOnBack == true }
    /// `NSEvent.buttonNumber` of the mouse's back button, the fourth.
    static let backButtonNumber = 3
    /// Takes a release of the mouse's back button over the selected tab's page and acts as Back (`goBack()`) when Back acts on that tab: it goes back, or it closes a tab that a page opened. Chromium alone goes back on that release by itself, WebKit ignores it, and neither closes a tab, so the window takes it on both. Returns whether it took the release; any other press, and one while Back has nothing to do, stays with the engine.
    public func goBackOnBackButton(_ event: NSEvent) -> Bool {
        guard event.type == .otherMouseUp, event.buttonNumber == Self.backButtonNumber, preview == nil, let tab = selectedTab, canGoBack(in: tab), tabOnScreen(at: event) === tab else { return false }
        goBack()
        return true
    }
    /// Goes forward in the preview or selected tab.
    public func goForward() {
        if let preview { return preview.webContents.navigationController.goForward() }
        guard let tab = selectedTab else { return }
        if tab.webContents.canGoForward { tab.userDidNavigate() }
        tab.pendingCause = nil
        tab.webContents.navigationController.goForward()
    }
    /// The selected tab's earlier pages, most recent first, for the History menu.
    public func recentBackItems(limit: Int) -> [any EngineBackForwardListItem] {
        guard let list = selectedTab?.webContents.navigationController.backForwardList else { return [] }
        return Array(list.backList.reversed().prefix(limit))
    }
    /// Pages keep running while the menu is open. Use an item only in its original tab, while that tab is selected. The item is one of the tab's pages, so a link's preview closes to show it; the tab's own popups stay over it.
    public func go(to item: any EngineBackForwardListItem, inTab tabID: UUID) {
        guard let tab = selectedTab, tab.id == tabID else { return }
        closeLinkPreview()
        tab.userDidNavigate()
        tab.pendingCause = nil
        tab.webContents.navigationController.go(to: item)
    }
    /// How Reload loads the page again.
    public enum ReloadMode {
        /// Revalidates what the cache holds, as the Reload button does.
        case normal
        /// Loads every resource from the network for this load alone.
        case ignoringCache
        /// Empties the profile's HTTP cache for every site, then loads from the network.
        case emptyingCache
    }

    /// Reloads the preview or selected tab.
    public func reload() { reload(.normal) }

    /// Reloads the preview or selected tab in `mode`.
    public func reload(_ mode: ReloadMode) {
        let contents: any EngineWebContents
        let personaID: Persona.ID
        if let preview {
            contents = preview.webContents
            personaID = preview.personaID
        } else {
            guard let tab = selectedTab else { return }
            tab.userDidNavigate()
            tab.pendingCause = nil
            contents = tab.webContents
            personaID = tab.personaID
        }
        let navigation = contents.navigationController
        switch mode {
        case .normal: navigation.reload()
        case .ignoringCache: navigation.reloadWithoutCache()
        case .emptyingCache:
            session.removeHTTPCache(engine: contents.engineKind, personaID: personaID, privateSessionID: privateSessionID) {
                navigation.reloadWithoutCache()
            }
        }
    }
    /// Stops loading the preview or selected tab.
    public func stopLoading() {
        if let preview { return preview.webContents.navigationController.stop() }
        selectedTab?.webContents.navigationController.stop()
    }
    /// Whether the commands above have a page to act on, the preview's while the panel shows, for the menu bar and, for Reload, the sidebar's and the small window's buttons.
    public var canGoBack: Bool { preview?.webContents.canGoBack ?? canGoBack(in: selectedTab) }
    /// Whether Back acts on `tab`, the selected tab, for the sidebar's button: it goes back, or it closes a tab that a page opened (`goBack()`).
    public func canGoBack(in tab: Tab?) -> Bool {
        guard let tab else { return false }
        return tab.canGoBack || (kind == .main && tab.closesOnBack)
    }
    public var canGoForward: Bool { preview?.webContents.canGoForward ?? (selectedTab?.canGoForward == true) }
    public var canReload: Bool { preview != nil || selectedTab != nil }
    public var isLoadingPage: Bool { preview?.isLoading ?? (selectedTab?.isLoading == true) }

    // MARK: Developer tools

    /// The selected tab while the window shows its page, or nil while another window shows it and this one shows the placeholder in its place. Only the window that shows a page searches it and makes room for its docked tools, because the page's view, and the tools' view with it, has one superview; a window that shows the placeholder lets the placeholder cover the tools' place too (`showsDevToolsDock`).
    var shownSelectedTab: Tab? {
        selectedTab.flatMap { shows($0) ? $0 : nil }
    }

    /// Whether the page area makes room for the docked tools and holds their view: only while the window shows the selected tab's page. While another window shows it, the placeholder covers the whole page area, and the tools show beside the page in that window.
    var showsDevToolsDock: Bool { shownSelectedTab != nil }

    /// Whether the selected tab's engine offers developer tools.
    public var canShowDeveloperTools: Bool { selectedTab?.webContents.devTools != nil }
    public var isShowingDeveloperTools: Bool { selectedTab?.webContents.devTools?.isOpen == true }
    /// Whether the docking side applies to the selected tab's tools. Tools that dock inside the page have their own controls.
    public var canChooseDevToolsSide: Bool { selectedTab?.webContents.devTools?.isPlacedByApp == true }
    /// The tab whose open developer tools the command palette's command mode (`>`) lists the commands of: the selected tab, while the palette is open, no preview covers its page, and its open tools list commands (not WebKit's, and not Chromium's with the front-end's modules off). Nil otherwise, and command mode lists only Arch's and the plugins' commands.
    var devToolsCommandTab: Tab? {
        guard commandPaletteMode != nil, !isSelectedPageCovered, let tab = selectedTab, tab.webContents.devTools?.listsCommands == true else { return nil }
        return tab
    }

    /// The commands of the selected tab's open tools that `query` matches, with the tab they belong to. Nil when the tools are not open, do not answer, or the window's selected tab changed meanwhile: a list that arrives for another tab is not shown.
    func devToolsCommands(matching query: String, limit: Int) async -> (tabID: Tab.ID, commands: [EngineDevToolsCommand])? {
        for attempt in 0..<4 {
            guard !Task.isCancelled, let tab = devToolsCommandTab, let devTools = tab.webContents.devTools else { return nil }
            beginDevToolsCommandSearch()
            let commands: [EngineDevToolsCommand]? = await withCheckedContinuation { continuation in
                devTools.commands(matching: query, limit: limit) { continuation.resume(returning: $0) }
            }
            // A cancelled read stops here, so it never asks again over the newer read that cancelled it.
            guard !Task.isCancelled, devToolsCommandTab?.id == tab.id else { return nil }
            if let commands { return (tab.id, commands) }
            // Tools whose hidden front-end is still loading answer nil at first: ask again a few times.
            guard attempt < 3 else { return nil }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return nil
    }

    /// Has the selected tab's developer tools ready to list commands while closed, once for each search. Tools already prepared for this tab, or open, stay as they are; a search that began on another tab ends first.
    func beginDevToolsCommandSearch() {
        guard let tab = devToolsCommandTab, let devTools = tab.webContents.devTools else { return }
        if commandSearchTab === tab { return }
        endDevToolsCommandSearch()
        commandSearchTab = tab
        let tokens = (session.windows.first { $0.shows(tab) } ?? self).colorTokens
        devTools.prepareCommandSearch(colorTokens: tokens.engineTokens)
    }

    /// Ends the search the palette began: tools prepared out of sight are discarded, and tools that are open, or that a command opened in view, stay. Safe to call without a search.
    func endDevToolsCommandSearch() {
        guard let tab = commandSearchTab else { return }
        commandSearchTab = nil
        tab.webContents.devTools?.endCommandSearch()
    }

    /// Runs `command` in the tools of the tab `tabID`, and closes the palette. Does nothing when that tab is no longer the selected one with tools to list from, so a command listed for one tab never runs in another. Screenshots take Arch's own capture routes. A command that shows something opens the tools in view first, and the search ends only after, so the tools it opened stay and the command runs in them.
    func runDevToolsCommand(_ command: EngineDevToolsCommand, inTab tabID: Tab.ID) {
        guard let tab = devToolsCommandTab, tab.id == tabID, let devTools = tab.webContents.devTools else { return }
        switch command.actionID {
        case "emulation.capture-screenshot" where canCapture:
            dismissCommandPalette()
            return captureViewport()
        case "emulation.capture-full-height-screenshot" where canCapture:
            dismissCommandPalette()
            return captureFullPage()
        default: break
        }
        if command.requiresVisibleTools, !devTools.isOpen { toggleDeveloperTools() }
        // The run starts before the palette closes, so its pending run keeps the staged tools alive when the dismissal ends the search.
        devTools.runCommand(command.id) { _ in }
        dismissCommandPalette()
    }

    /// Opens or closes the selected tab's developer tools when its engine provides them. In a window that shows the tab's placeholder, they open beside the page in the window that shows it, since this window's placeholder covers their place.
    public func toggleDeveloperTools() {
        guard let tab = selectedTab, let devTools = tab.webContents.devTools else { return }
        devToolsDock.track(tab)
        guard !devTools.isOpen else { return devTools.close() }
        // The tools take the colors of the window that shows their tab, whose Space may be another than this window's while it shows the placeholder of a favorite.
        let tokens = (session.windows.first { $0.shows(tab) } ?? self).colorTokens
        DevToolsUndockedWindows.shared.setSurface(tokens.windowSurface, isPrivate: isPrivate, for: devTools)
        devTools.open(colorTokens: tokens.engineTokens)
    }

    /// Arch's color tokens for the current Space, which web screens such as the developer tools take when they open and again when the tokens change (`updateDeveloperToolsColors()`).
    var colorTokens: ArchColorTokens {
        ArchColorTokens(tint: currentSpace.tint, strength: tintStrength, isPrivate: isPrivate)
    }

    private var tintStrength: TintStrength {
        session.userDefaults.string(forKey: TintStrength.defaultsKey).flatMap(TintStrength.init(rawValue:)) ?? .subtle
    }

    /// Updates the open tools of the window's tabs (`updateDeveloperToolsColors()`) when what their colors come from may have changed: the window's Space or its tint, the tint's strength, the system's colors, or the tab the window shows, which may have come from a window of another Space with its tools open. The changes of one turn of the run loop make one update, after they have all been made.
    private func followDeveloperToolsColors() {
        let update: () -> Void = { [weak self] in self?.scheduleDeveloperToolsColors() }
        $currentSpaceID.dropFirst().sink { _ in update() }.store(in: &toolsColorObservers)
        $selectedTabID.dropFirst().sink { _ in update() }.store(in: &toolsColorObservers)
        // A selected tab's page can arrive after the selection, once the window that showed it let go of it.
        $shownTabIDs.dropFirst().sink { _ in update() }.store(in: &toolsColorObservers)
        session.$spaces.dropFirst().sink { _ in update() }.store(in: &toolsColorObservers)
        NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification).sink { _ in update() }.store(in: &toolsColorObservers)
        // The defaults announce every change of any key, so only a new strength counts.
        var strength = tintStrength
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: session.userDefaults)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.tintStrength != strength else { return }
                strength = self.tintStrength
                update()
            }
            .store(in: &toolsColorObservers)
    }

    private func scheduleDeveloperToolsColors() {
        guard !updatesToolsColorsSoon else { return }
        updatesToolsColorsSoon = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updatesToolsColorsSoon = false
            self.updateDeveloperToolsColors()
        }
    }

    /// Gives the open tools of the window's tabs its color tokens as they are now, and their own window, if they float, its surface: the tools of the selected tab while the window shows its page, and floating tools of the window's other tabs, which stay on screen while their tab is not selected. Tools that already have these tokens do nothing. A window that shows the placeholder of a tab leaves the tab's tools to the window that shows its page, since a favorite can be selected in windows of two Spaces at once.
    func updateDeveloperToolsColors() {
        var tools: [any EngineDevTools] = []
        if let devTools = shownSelectedTab?.webContents.devTools { tools.append(devTools) }
        for window in DevToolsUndockedWindows.shared.windows {
            guard let devTools = window.devTools, !tools.contains(where: { $0 === devTools }),
                  let tab = session.allTabs.first(where: { $0.webContents.devTools === devTools }),
                  takesToolsColorsFromWindow(tab) else { continue }
            tools.append(devTools)
        }
        let open = tools.filter(\.isOpen)
        guard !open.isEmpty else { return }
        let tokens = colorTokens
        for devTools in open {
            DevToolsUndockedWindows.shared.setSurface(tokens.windowSurface, isPrivate: isPrivate, for: devTools)
            devTools.setColorTokens(tokens.engineTokens)
        }
    }

    /// Whether floating tools of `tab`, which the window does not select, follow the window's colors: a tab of the window's Space, or of its private session, that no other window shows. Every window on a Space has the same tokens, so it does not matter which of them updates the tools. A favorite belongs to no Space and keeps its tools' colors until a window shows it.
    private func takesToolsColorsFromWindow(_ tab: Tab) -> Bool {
        guard tab.privateSessionID == privateSessionID, !isShownInAnotherWindow(tab) else { return false }
        return isPrivate ? privateTabs.contains { $0 === tab } : tab.spaceID == currentSpaceID
    }

    // MARK: Zoom

    /// The factors that zooming in and out steps through, alike on both engines.
    private static let zoomFactors: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    /// Zooming needs a selected tab that no preview covers.
    public var canZoom: Bool { selectedTab != nil && !isSelectedPageCovered }

    public func zoomIn() { changeZoom { Self.zoomFactor(after: $0, zoomingIn: true) } }
    public func zoomOut() { changeZoom { Self.zoomFactor(after: $0, zoomingIn: false) } }
    public func resetZoom() { changeZoom { _ in 1 } }

    /// The next step of `zoomFactors` in or out from `current`, or nil at a limit.
    static func zoomFactor(after current: Double, zoomingIn: Bool) -> Double? {
        zoomingIn ? zoomFactors.first { $0 > current + 0.01 } : zoomFactors.last { $0 < current - 0.01 }
    }

    /// The percentage bar that each zoom change shows over the selected page.
    lazy var zoomIndicator = PageZoomIndicator(selectedTabID: $selectedTabID)

    /// Sets the selected tab's zoom from its current factor. The session remembers it for the page's host. The zoom indicator shows the result, also at a limit.
    private func changeZoom(_ next: (Double) -> Double?) {
        guard canZoom, let tab = selectedTab else { return }
        let factor = next(tab.webContents.zoomFactor)
        if let factor { session.setZoom(factor, of: tab) }
        zoomIndicator.show(factor ?? tab.webContents.zoomFactor, for: tab.id)
    }

    // MARK: Printing

    /// Whether Print and Export as PDF can act: a page is selected with no preview over it and no prompt waiting, no PDF is rendering, and the window shows no sheet or card.
    public var canPrint: Bool {
        guard selectedTab != nil, !isSelectedPageCovered, !hasPromptOnSelectedTab, !isRenderingPDF else { return false }
        return !showsSheetOrCard
    }

    public var canSavePageAs: Bool {
        guard !isSelectedPageCovered, selectedTab?.isLoaded == true, let url = selectedTab?.committedURL, let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }

    /// View ▸ Picture in Picture and a tab row's menu: a loaded tab whose committed page is a web page or a file, and that no preview covers when it is the selected tab.
    public func canTogglePictureInPicture(_ tab: Tab) -> Bool {
        guard tab.isLoaded, ["http", "https", "file"].contains(tab.committedURL?.scheme?.lowercased() ?? "") else { return false }
        return tab !== selectedTab || !isSelectedPageCovered
    }

    /// Selects the tab first, so that only a page the user sees gets the user activation the request needs, then asks its video to enter picture in picture, or to leave it when one already shows. A beep reports a page without a video or one that refused.
    public func togglePictureInPicture(_ tab: Tab) {
        let document = tab.documentID
        Task { if await !togglePictureInPicture(tab, showing: document) { NSSound.beep() } }
    }

    /// Toggles as `togglePictureInPicture(_:)` does while the tab shows `document`, and returns whether the page's video followed, for an agent's call, which reports a refusal itself.
    func togglePictureInPicture(_ tab: Tab, showing document: UUID) async -> Bool {
        guard canTogglePictureInPicture(tab) else { return false }
        if tab !== selectedTab || !shows(tab) {
            selectTab(tab.id)
            // Another window may keep the page until its last look is taken, for a second at most (`BrowserSession.release(_:except:then:)`). A later selection or a close ends the wait without the page, which the check below finds.
            for await arrival in $arrival.timeout(.seconds(2), scheduler: DispatchQueue.main).values where arrival?.tabID != tab.id { break }
        }
        guard selectedTab === tab, shows(tab), tab.documentID == document, canTogglePictureInPicture(tab) else { return false }
        return await withCheckedContinuation { continuation in
            tab.webContents.togglePictureInPicture { continuation.resume(returning: $0) }
        }
    }

    /// Starts saving the selected web page through the session when available.
    public func savePageAs() {
        guard canSavePageAs, let tab = selectedTab, let url = tab.committedURL else { return }
        session.savePageAs(tab, url: url)
    }

    /// Prints the selected page through the system print panel, a sheet on the window. Both engines render the page as PDF first, so the panel and its preview work the same on either.
    public func printPage() {
        renderSelectedPageAsPDF(failureMessage: localized("The page could not be printed.")) { tab, document, window in
            guard let operation = document.printOperation(for: NSPrintInfo.shared, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return }
            operation.jobTitle = tab.shownTitle
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        }
    }

    /// Saves the selected page as a PDF file where the user chooses in a save panel on the window.
    public func exportPageAsPDF() {
        renderSelectedPageAsPDF(failureMessage: localized("The page could not be exported as PDF.")) { [weak self] tab, document, window in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.pdf]
            // A slash would name a folder, and a colon shows as a slash in the Finder.
            panel.nameFieldStringValue = tab.shownTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".pdf"
            panel.beginSheetModal(for: window) { response in
                guard response == .OK, let url = panel.url else { return }
                if !document.write(to: url) {
                    self?.showNotice(localized("The PDF could not be saved."), detail: url.path, detailIsPath: true, for: tab)
                }
            }
        }
    }

    /// Renders the selected page as PDF and passes it on with the window while that tab is still selected; a tab the user left in the meantime drops the request. A failure shows a notice card on the tab.
    private func renderSelectedPageAsPDF(failureMessage: String, then use: @escaping (Tab, PDFDocument, NSWindow) -> Void) {
        guard canPrint, let tab = selectedTab else { return }
        isRenderingPDF = true
        tab.webContents.createPDF { [weak self] result in
            guard let self else { return }
            self.isRenderingPDF = false
            guard self.selectedTab === tab, let window = self.nsWindow else { return }
            if case .success(let data) = result, let document = PDFDocument(data: data) {
                use(tab, document, window)
            } else {
                self.showNotice(failureMessage, for: tab)
            }
        }
    }

    // MARK: Capture

    /// Whether the capture commands can act: a page is selected and no preview covers it.
    public var canCapture: Bool { selectedTab != nil && !isSelectedPageCovered }

    /// Saves the visible part of the selected page as a PNG file in the captures folder and shows it in the Finder.
    public func captureViewport() {
        guard canCapture, let tab = selectedTab else { return }
        tab.webContents.captureViewport { [weak self] in self?.saveCapture($0, of: tab) }
    }

    /// Saves the whole selected page, including the parts scrolled out of view, as a PNG file in the captures folder and shows it in the Finder.
    public func captureFullPage() {
        guard canCapture, let tab = selectedTab else { return }
        tab.webContents.captureFullPage { [weak self] in self?.saveCapture($0, of: tab) }
    }

    /// Covers the selected page with an overlay where the user drags out the region to capture.
    public func beginRegionCapture() {
        guard canCapture, let tab = selectedTab else { return }
        regionCaptureTabID = tab.id
    }

    /// Captures the visible part of the page and keeps the region the user dragged out, given in the page view's coordinates.
    func finishRegionCapture(_ rect: CGRect) {
        guard let tab = selectedTab, tab.id == regionCaptureTabID else { return cancelRegionCapture() }
        regionCaptureTabID = nil
        focusPage()
        let view = tab.webContents.view
        let bounds = view.bounds
        let isFlipped = view.isFlipped
        tab.webContents.captureViewport { [weak self] image in
            self?.saveCapture(image.flatMap { PageCapture.crop($0, to: rect, of: bounds, isFlipped: isFlipped) }, of: tab)
        }
    }

    /// Removes the region capture overlay without capturing.
    func cancelRegionCapture() {
        guard regionCaptureTabID != nil else { return }
        regionCaptureTabID = nil
        focusPage()
    }

    /// Writes a capture to the captures folder and shows the file in the Finder. Encoding a long page takes a moment, so it runs off the main thread. A capture that failed or could not be written shows a notice card on its tab, if the tab is still open.
    private func saveCapture(_ image: NSImage?, of tab: Tab) {
        guard let image else { return showCaptureFailure(localized("The page could not be captured."), for: tab) }
        let title = tab.shownTitle
        let date = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try PageCapture.save(image, title: title, date: date) }
            DispatchQueue.main.async {
                switch result {
                case .success(let file): NSWorkspace.shared.activateFileViewerSelecting([file])
                case .failure(let error): self?.showCaptureFailure(localized("The capture could not be saved."), detail: error.localizedDescription, for: tab)
                }
            }
        }
    }

    /// Shows a capture failure on its tab only while that tab still exists.
    private func showCaptureFailure(_ message: String, detail: String? = nil, for tab: Tab) {
        guard session.allTabs.contains(where: { $0 === tab }) else { return }
        showNotice(message, detail: detail, for: tab)
    }

    /// Arch's notice about the tab's page, as a card over the tab's pane.
    private func showNotice(_ title: String, detail: String? = nil, detailIsPath: Bool = false, for tab: Tab) {
        let content = TabPromptContent.notice(title: title, detail: detail, detailIsPath: detailIsPath, identity: PromptSiteIdentity.make(for: tab.url, in: tab))
        session.enqueuePrompt(content, for: tab) { _ in }
    }

    // MARK: Sharing and site controls

    /// Whether the selected tab shows a page to share. An internal page has nothing to share, as its address is a file in the app, and the preview panel hides the tab's page.
    public var canShareSelectedPage: Bool { !isSelectedPageCovered && internalPage == nil && selectedTab?.url != nil }

    /// Shows the system share picker for the selected tab's address and title, below the share button, or from the top of the window while the sidebar or the library hides the button.
    public func shareSelectedPage() {
        guard canShareSelectedPage, let tab = selectedTab, let url = tab.url, let anchor = siteControlAnchor(shareButtonView) else { return }
        let picker = PageSharePicker(url: url, title: tab.shownPageTitle, icon: tab.favicon)
        sharePicker = picker
        picker.show(relativeTo: anchor.rect, of: anchor.view, preferredEdge: anchor.edge)
    }

    /// Where a picker or popover for one of the address pill's buttons points: below `button`, or below the top of the window's content while the sidebar or the library hides it. Nil before the window has content.
    func siteControlAnchor(_ button: NSView?) -> (view: NSView, rect: NSRect, edge: NSRectEdge)? {
        if let button, button.window != nil, !isLibraryVisible {
            return (button, button.bounds, button.isFlipped ? .maxY : .minY)
        }
        guard let content = nsWindow?.contentView else { return nil }
        let bounds = content.bounds
        return (content, NSRect(x: bounds.midX, y: content.isFlipped ? bounds.minY : bounds.maxY - 1, width: 1, height: 1), content.isFlipped ? .maxY : .minY)
    }

    // MARK: Tab switcher

    public var isTabSwitcherVisible: Bool { tabSwitcherHighlightID != nil }

    /// Resolve this window's activation order against one snapshot of its eligible tabs.
    private func activatedTabs(among candidates: [Tab]) -> [Tab] {
        guard !activationOrder.isEmpty else { return [] }
        var byID: [UUID: Tab] = [:]
        byID.reserveCapacity(candidates.count)
        for tab in candidates { byID[tab.id] = tab }
        return activationOrder.compactMap { byID[$0] }
    }

    private var switcherCandidates: [Tab] {
        let space = currentSpaceID
        return session.tabs.filter { $0.spaceID == space && $0.isListedInSidebar } + session.openFavoriteTabs.filter { $0.personaID == personaID }
    }

    /// The current space's listed tabs and the open tabs of the favorites that every space of the window's Persona shows, most recently selected first. Tabs not selected since launch follow by their last activation: restored tabs keep the one from the saved session, and tabs opened in the background count from their opening.
    public var recentTabs: [Tab] {
        if isPrivate { return privateTabs.sorted { $0.lastActivatedAt > $1.lastActivatedAt } }
        let candidates = switcherCandidates
        let selected = activatedTabs(among: candidates)
        if selected.count == candidates.count { return selected }
        let selectedIDs = Set(activationOrder)
        return selected + candidates.filter { !selectedIDs.contains($0.id) }.sorted { $0.lastActivatedAt > $1.lastActivatedAt }
    }

    /// The tabs of `recentTabs` that this window selected, most recent first, which a window returns to when its selected tab closes (`BrowserSession.tabToSelect`).
    var previouslySelectedTabs: [Tab] {
        activatedTabs(among: isPrivate ? privateTabs : switcherCandidates)
    }

    /// Moves the selected tab to the front of this window's recent selection order.
    private func recordActivation() {
        guard let id = selectedTabID else { return }
        activationOrder.removeAll { $0 == id }
        activationOrder.insert(id, at: 0)
    }

    /// Drops a closing tab from the switcher's order.
    func forgetActivation(of tabID: UUID) {
        activationOrder.removeAll { $0 == tabID }
    }

    /// Opens the switcher on the tab selected before the current one, or on the least recent tab when going backward. The current space needs a second tab.
    public func showTabSwitcher(backward: Bool) {
        let recent = recentTabs
        guard recent.count > 1 else { return }
        let others = recent.filter { $0.id != selectedTabID }
        tabSwitcherHighlightID = (backward ? others.last : others.first)?.id
    }

    /// Moves the highlight to the next less recent tab, or toward the current one when going backward, wrapping at either end.
    public func moveTabSwitcherHighlight(backward: Bool) {
        guard let id = tabSwitcherHighlightID else { return }
        let recent = recentTabs
        guard !recent.isEmpty else { return cancelTabSwitcher() }
        // A highlighted tab that closed meanwhile counts as the first.
        let index = recent.firstIndex { $0.id == id } ?? 0
        tabSwitcherHighlightID = recent[(index + (backward ? recent.count - 1 : 1)) % recent.count].id
    }

    /// Selects the highlighted tab and gives its page keyboard focus. An open command palette closes, as when the palette's own tab row is chosen.
    public func commitTabSwitcher() {
        guard let id = tabSwitcherHighlightID else { return }
        tabSwitcherHighlightID = nil
        guard session.allTabs.contains(where: { $0.id == id }) else { return }
        selectTab(id)
        if commandPaletteMode != nil { dismissCommandPalette() } else { focusPage() }
    }

    /// Closes the switcher and keeps the selected tab.
    public func cancelTabSwitcher() {
        if tabSwitcherHighlightID != nil { tabSwitcherHighlightID = nil }
    }

    // MARK: Site data

    /// Whether Clear Site Data can act: the selected tab shows a web page that no preview covers and whose tab has no prompt waiting, and the window shows no sheet or card.
    public var canClearSiteData: Bool {
        guard !isPrivate else { return false }
        guard !isSelectedPageCovered, !hasPromptOnSelectedTab, SiteDataScope(url: selectedTab?.url) != nil else { return false }
        return !showsSheetOrCard
    }

    /// Asks with a card over the selected tab before clearing the data of its page's host. With several Personas, the card's message names the Persona whose data goes from the tab's place, as "the Persona of “Work / Research”" (Persona rule 7): with the tab's space or, for a favorite's tab, the window's current one while it belongs to the tab's Persona (`sheetSpace(ofTabIn:personaID:spaces:currentSpace:)`). Only Clear clears.
    public func confirmClearSiteData() {
        guard canClearSiteData, let tab = selectedTab, let site = SiteDataScope(url: tab.url) else { return }
        let space = Self.sheetSpace(ofTabIn: tab.spaceID, personaID: tab.personaID, spaces: session.spaces, currentSpace: currentSpace)
        let persona = Self.sheetName(ofPersona: tab.personaID, space: space, among: session.personas)
        let content = TabPromptContent.clearSiteData(persona: persona, identity: PromptSiteIdentity.make(for: tab.url, in: tab))
        let personaID = tab.personaID
        session.enqueuePrompt(content, for: tab) { [weak session] response in
            if response.buttonID == "clear" { session?.clearSiteData(of: site, in: personaID) }
        }
    }

    /// The space a sheet or card about a tab's Persona names with it (Persona rule 7): the tab's space, or for a favorite's tab, which belongs to no space and shows in the window's current space, that space while it belongs to the tab's Persona, as the window title names it.
    nonisolated static func sheetSpace(ofTabIn spaceID: UUID?, personaID: Persona.ID, spaces: [Space], currentSpace: Space) -> Space? {
        if let space = spaces.first(where: { $0.id == spaceID }) { return space }
        return currentSpace.resolvedPersonaID == personaID ? currentSpace : nil
    }

    // MARK: Folders

    /// Adds an empty folder after the space's folders among its pinned tabs, shows the space, and starts renaming the folder.
    public func addFolder(toSpace spaceID: UUID) {
        guard session.spaces.contains(where: { $0.id == spaceID }) else { return }
        switchToSpace(spaceID)
        renamingFolderID = session.makeFolder(in: spaceID, pinned: true).id
    }

    /// New Folder Inside: adds an empty folder last among a folder's folders, below the fourth level only, expands the folders that hold it, and starts renaming it.
    public func addFolder(inside parentID: UUID) {
        guard session.folderTree.canAddFolder(inside: parentID), let parent = session.folders.first(where: { $0.id == parentID }) else { return }
        let folder = session.makeFolder(in: parent.spaceID, pinned: parent.isPinned, inside: parentID)
        session.expandFolders(holding: folder.id)
        renamingFolderID = folder.id
    }

    /// Add to New Folder: puts a tab in a new folder where the tab is, inside its folder or at the top of its space's pinned or open list, expands the folders that hold the new one, and starts renaming it. A tab in a folder at the fourth level has no room for one. A favorite's tab belongs to no space and stays out of folders.
    public func addToNewFolder(_ tab: Tab) {
        guard let spaceID = tab.spaceID, session.folderTree.canAddFolder(inside: tab.folderID) else { return }
        let folder = session.makeFolder(in: spaceID, pinned: tab.isPinned, inside: tab.folderID)
        session.moveTab(tab.id, toFolder: folder.id)
        session.expandFolders(holding: folder.id)
        renamingFolderID = folder.id
    }

    /// Keeps the old name when the new one is empty.
    public func renameFolder(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { session.updateFolder(id) { $0.name = trimmed } }
        endRenamingFolder(id)
    }

    /// Does not interrupt renaming another folder that may have started meanwhile.
    public func endRenamingFolder(_ id: UUID) {
        if renamingFolderID == id { renamingFolderID = nil }
    }

    // MARK: Panes and split view

    // The page area shows one pane or a split view of up to four. The session keeps each space's split view (`BrowserSession.splitTabIDs`), and these names tell the window's lists of panes apart:
    // - `splitOnScreen`: the selected tab's split view, or nil when the selected tab is in none. `isInSplitViewOnScreen(_:)` asks whether a tab is in it.
    // - `paneTabs`: the page area's panes, left to right: the tabs of `splitOnScreen`, or the selected tab alone.
    // - `shownTabIDs`: the panes whose pages this window shows. A pane that another window shows stays out, and the page area shows a placeholder in its place (window rule 1).
    // - `tabsOnScreen`: the shown panes, the selected tab first, or the selected tab alone while its page fills the window. Their prompts show over their panes.

    /// The split view the page area shows: the selected tab's, if it is in one.
    private var splitOnScreen: [UUID]? {
        guard let selected = selectedTab, let spaceID = selected.spaceID, let ids = session.splitTabIDs[spaceID], ids.contains(selected.id) else { return nil }
        return ids
    }

    /// The page area's panes, left to right: the selected tab's split view, or the selected tab alone. The window shows the pages of `shownTabIDs` among them.
    var paneTabs: [Tab] {
        guard let selected = selectedTab else { return [] }
        guard let ids = splitOnScreen else { return [selected] }
        return ids.compactMap { id in session.tabs.first { $0.id == id } }
    }

    /// While the selected tab's page is on its way from another window (`arrivingTabID`), the panes the page area showed until then, which it keeps showing so it never shows empty meanwhile; nil otherwise.
    var panesUntilArrival: [Tab]? {
        guard arrivingTabID != nil else { return nil }
        let tabs = shownTabIDs.compactMap { id in session.allTabs.first { $0.id == id } }
        return tabs.isEmpty ? nil : tabs
    }

    /// Whether `tab` is a pane of the split view the page area shows.
    func isInSplitViewOnScreen(_ tab: Tab) -> Bool {
        splitOnScreen?.contains(tab.id) == true
    }

    /// Whether the window shows `tab`, as its selected tab or a pane of its split view.
    func shows(_ tab: Tab) -> Bool {
        shownTabIDs.contains(tab.id)
    }

    /// Whether the agent panel shows `tab`'s page now (`agentPanelTabID`).
    func showsInAgentPanel(_ tab: Tab) -> Bool {
        agentPanelShowsTab && agentPanelTabID == tab.id
    }

    /// Whether another window shows `tab`, or an agent panel does, this window's included. Selection this window makes on its own passes such a tab by (window rule 3).
    func isShownInAnotherWindow(_ tab: Tab) -> Bool {
        session.windows.contains { ($0 !== self && $0.shows(tab)) || $0.showsInAgentPanel(tab) }
    }

    /// Whether the window shows the placeholder for `tab`: in a pane whose tab another place shows, or in the agent panel once its tab went elsewhere.
    func showsPlaceholder(for tab: Tab) -> Bool {
        (paneTabs.contains { $0 === tab } && !shows(tab)) || (agentPanelTabID == tab.id && !agentPanelShowsTab)
    }

    /// Takes a tab back at once with keyboard focus, as the placeholder's Bring Back and a click on it do (window rule 2): into the agent panel for the panel's placeholder, otherwise into the window's pane, as the tab's sidebar row does.
    func bringBack(_ tab: Tab, toAgentPanel: Bool = false) {
        if toAgentPanel {
            guard agentPanelTabID == tab.id else { return }
            holdInAgentPanel(tab)
        } else {
            selectTab(tab.id)
            focusPage()
        }
    }

    /// `hand_to_user` in the agent panel: the panel takes the agent tab from wherever it shows (window rule 2), without loading it again, and its page takes keyboard focus. The page shows in the conversation of the tab's owner, so the panel shows that session, or the client's panel, if it was hidden or showed something else; a composer's draft stays for its space.
    func holdInAgentPanel(_ tab: Tab, focusesPage: Bool = true) {
        if let owner = tab.agentOwnerID {
            if session.agents?.session(withID: owner) != nil {
                if agentPanel != .session(owner) { showAgentSession(owner) }
            } else if agentPanel != .client(owner) {
                showClientPanel(owner)
            }
        }
        for window in session.windows where window.shows(tab) || window.showsInAgentPanel(tab) { window.giveUp(tab) }
        agentPanelTabID = tab.id
        agentPanelShowsTab = true
        shownElsewhereImages[tab.id] = nil
        session.loadPage(of: tab)
        updatePlacementZoom(of: tab)
        session.windows.forEach { $0.updateShownTabs() }
        // A panel the user follows already keeps the focus where the user has it, as in its message field.
        guard focusesPage else { return }
        DispatchQueue.main.async { [weak self, weak tab] in
            guard let self, let tab, self.showsInAgentPanel(tab), let window = self.nsWindow, tab.webContents.view.window === window else { return }
            window.makeFirstResponder(tab.webContents.view)
        }
    }

    /// Ends the agent panel's hold on the tab, as when `hand_to_user`'s step ends: the tab stays in its folder, and a window that keeps it selected behind the placeholder shows it again. The page can no longer go back to the panel, so the engine lets go of the panel's zoom (`EngineWebContents.endPlacementZoom()`).
    func releaseAgentPanelTab(_ id: UUID) {
        guard agentPanelTabID == id else { return }
        endAgentPageExpansion(of: id)
        agentPanelTabID = nil
        agentPanelShowsTab = false
        if let tab = session.allTabs.first(where: { $0.id == id }) { tab.webContents.endPlacementZoom() }
        session.windows.forEach { $0.updateShownTabs() }
        dropUnusedShownElsewhereImages()
    }

    /// The panel lets its tab go to an explicit selection elsewhere (window rule 2), keeping its last look for the placeholder.
    private func giveUpFromAgentPanel(_ tab: Tab) {
        endAgentPageExpansion(of: tab.id)
        agentPanelShowsTab = false
        updatePlacementZoom(of: tab)
        keepLastLook(of: tab, inAgentPanel: true)
    }

    // MARK: Expanded agent page

    /// The agent panel's page expanded over the page area (`AgentPageExpansionOverlay`), or nil.
    @Published private(set) var agentPageExpansion: AgentPageExpansion?
    private var agentPageCollapse: DispatchWorkItem?

    /// Whether the expanded agent page covers the page area now, which recedes and dims under it as under Peek.
    var isAgentPageExpanded: Bool { agentPageExpansion?.isExpanded == true }

    /// The page takes the panel's zoom while the panel shows it in its block, and its site's zoom anywhere else, the expanded card included.
    private func updatePlacementZoom(of tab: Tab) {
        let zoom = AgentPageExpansion.placementZoom(of: tab.id, panelShowsTab: showsInAgentPanel(tab), expansion: agentPageExpansion)
        if tab.webContents.placementZoom != zoom { tab.webContents.placementZoom = zoom }
    }

    /// Expands the page the panel shows over the page area, growing from `sourceRectInWindow`, the panel block's frame in the window's coordinates, with `blockImage`, the block's look taken before the page left it (`agentPageBlockImage`); with it the page keeps the panel's zoom until the card holds it, so the block never shows it at its site's zoom. Nothing happens while Peek shows.
    func expandAgentPage(_ tab: Tab, from sourceRectInWindow: CGRect?, blockImage: NSImage? = nil) {
        guard preview == nil else { return }
        let next = AgentPageExpansion.expanding(agentPageExpansion, tabID: tab.id, from: sourceRectInWindow, panelShowsTab: showsInAgentPanel(tab), waitsForCard: blockImage != nil)
        guard next != agentPageExpansion else { return }
        agentPageCollapse?.cancel()
        agentPageCollapse = nil
        agentPageReturnImage = nil
        // A page turned around on its way back keeps the look of the block it left, and its card, which is in place already.
        if agentPageExpansion?.tabID != tab.id {
            agentPageBlockImage = blockImage
            isAgentPageCardPlaced = false
        }
        agentPageExpansion = next
        updatePlacementZoom(of: tab)
    }

    /// The expanded card holds the page: a page that kept the panel's zoom until then takes its site's zoom.
    func agentPageReachedCard(_ tab: Tab) {
        guard var current = agentPageExpansion, current.tabID == tab.id, current.waitsForCard else { return }
        current.waitsForCard = false
        agentPageExpansion = current
        updatePlacementZoom(of: tab)
    }

    /// Takes the expanded page back into the panel's block with the reverse motion; it shows there once the card has settled, at once with Reduce Motion. The page's last look, taken first (0.15 seconds at most), covers it on the way back, so that it takes the panel's zoom unseen, and gives way to it in the block at once once the page shows there; without a look in time, the page changes its zoom once it is back.
    func collapseAgentPage() {
        guard let current = agentPageExpansion, current.isExpanded, !isCapturingAgentPageReturn else { return }
        let id = current.tabID
        guard let tab = session.allTabs.first(where: { $0.id == id }) else { return endAgentPageExpansion(of: id) }
        isCapturingAgentPageReturn = true
        var hasStarted = false
        let start = { [weak self] (image: NSImage?) in
            guard let self, !hasStarted else { return }
            hasStarted = true
            self.isCapturingAgentPageReturn = false
            guard let current = self.agentPageExpansion, current.tabID == id, current.isExpanded else { return }
            self.agentPageReturnImage = image
            self.beginAgentPageCollapse(current, of: tab, hidesPage: image != nil)
        }
        tab.webContents.captureViewport { image in
            if Thread.isMainThread { start(image) } else { DispatchQueue.main.async { start(image) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { start(nil) }
    }

    /// Whether Close's capture of the page's last look is on its way.
    private var isCapturingAgentPageReturn = false

    /// The expanded page's last look while it goes back into the panel's block, and in the block until the page has drawn there at the panel's zoom.
    @Published private(set) var agentPageReturnImage: NSImage?

    /// Whether the expanded card has drawn at the block's frame, over the block; until then the block keeps showing its look, so the page never leaves both places for a frame.
    @Published private(set) var isAgentPageCardPlaced = false

    /// The expanded card stands over the block now.
    func agentPageCardDidPlace(_ tab: Tab) {
        guard agentPageExpansion?.tabID == tab.id, !isAgentPageCardPlaced else { return }
        isAgentPageCardPlaced = true
    }

    /// The panel block's look, taken before the page left the block, at the panel's zoom: the card leaves the block showing it and crosses over to the page at its site's zoom as it grows, crosses back to it as it lands, and the block shows it until the page has drawn there at the panel's zoom.
    @Published private(set) var agentPageBlockImage: NSImage?

    private func beginAgentPageCollapse(_ current: AgentPageExpansion, of tab: Tab, hidesPage: Bool) {
        agentPageExpansion = AgentPageExpansion.collapsing(current, hidesPage: hidesPage)
        updatePlacementZoom(of: tab)
        let id = current.tabID
        if let window = nsWindow, let responder = window.firstResponder as? NSView, responder.isDescendant(of: tab.webContents.view) {
            window.makeFirstResponder(nil)
        }
        let finish = DispatchWorkItem { [weak self] in self?.finishAgentPageCollapse(of: id) }
        agentPageCollapse = finish
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        DispatchQueue.main.asyncAfter(deadline: .now() + (reduceMotion ? 0 : PeekMotion.dismissalDuration), execute: finish)
    }

    private func finishAgentPageCollapse(of id: UUID) {
        agentPageCollapse = nil
        agentPageExpansion = AgentPageExpansion.finishing(agentPageExpansion, tabID: id)
        guard agentPageExpansion == nil, let tab = session.allTabs.first(where: { $0.id == id }) else { return }
        updatePlacementZoom(of: tab)
        // The looks give way to the page in the block at once once it has drawn at the panel's zoom behind them, as the stills of it they are.
        if agentPageReturnImage != nil || agentPageBlockImage != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, self.agentPageExpansion == nil else { return }
                self.agentPageReturnImage = nil
                self.agentPageBlockImage = nil
            }
        }
        // The page in the panel's block takes the keys again.
        DispatchQueue.main.async { [weak self, weak tab] in
            guard let self, let tab, self.showsInAgentPanel(tab), let window = self.nsWindow, tab.webContents.view.window === window else { return }
            window.makeFirstResponder(Self.viewTakingFocus(in: tab.webContents.view))
        }
    }

    /// Ends the expansion of `id` at once, without motion, as when the panel lets go of the tab.
    func endAgentPageExpansion(of id: UUID) {
        let next = AgentPageExpansion.ending(agentPageExpansion, tabID: id)
        guard next != agentPageExpansion else { return }
        agentPageCollapse?.cancel()
        agentPageCollapse = nil
        agentPageReturnImage = nil
        agentPageBlockImage = nil
        agentPageExpansion = next
        if let tab = session.allTabs.first(where: { $0.id == id }) { updatePlacementZoom(of: tab) }
    }

    /// The expanded page takes the keys once it shows.
    func focusAgentPage(_ tab: Tab) {
        DispatchQueue.main.async { [weak self, weak tab] in
            guard let self, let tab, self.agentPageExpansion?.tabID == tab.id, let window = self.nsWindow, tab.webContents.view.window === window else { return }
            window.makeFirstResponder(Self.viewTakingFocus(in: tab.webContents.view))
        }
    }

    /// Captures the page's last look for the placeholder after the page has left, which shows first; the selection never waits for it. A pane's placeholder takes the image at once, as the still of its page; the agent panel's uncovers it from its top (`PageLookMotion`).
    private func keepLastLook(of tab: Tab, inAgentPanel: Bool = false) {
        guard kind == .main, tab.isLoaded else { return }
        if !inAgentPanel, tab.id == selectedTabID, paneTabs.count <= 1, let placement = devToolsDock.stillPlacement {
            tab.webContents.devTools?.captureView { [weak self, weak tab] image in
                guard let self, let tab, let image else { return }
                self.showToolsLastLook(DevToolsStill(image: image, placement: placement), of: tab)
            }
        }
        tab.webContents.captureLastLook { [weak self, weak tab] image in
            guard let self, let tab, let image else { return }
            if inAgentPanel {
                guard self.showsPlaceholder(for: tab) else { return }
                withAnimation(PageLookMotion.animation(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)) { self.shownElsewhereImages[tab.id] = image }
            } else {
                self.showLastLook(image, of: tab)
            }
        }
    }

    /// Accept a delayed capture only once, while the page is leaving or its placeholder is still here.
    func showToolsLastLook(_ still: DevToolsStill, of tab: Tab) {
        guard kind == .main, tab.id == selectedTabID, leavingTabID == tab.id || showsPlaceholder(for: tab),
              shownElsewhereToolsImages[tab.id] == nil else { return }
        shownElsewhereToolsImages[tab.id] = still
    }

    /// The placeholder's state over the page and the docked tools' place, for the tab whose pane drives it (`toolsCover`).
    struct ToolsCover: Equatable {
        let tabID: UUID
        var phase: ShownElsewhereView.Phase
    }

    /// The cover preserves the tools that were docked when the page left. Changes in the new window affect only the live tools.
    var placeholderCoversTools: Bool {
        guard kind == .main, let tab = selectedTab, !shows(tab) || leavingTabID == tab.id, paneTabs.count <= 1, fullscreenTabID == nil else { return false }
        return shownElsewhereToolsImages[tab.id] != nil
    }

    /// Gives a pane's placeholder that has none yet the page's last look, at once.
    func showLastLook(_ image: NSImage, of tab: Tab) {
        guard kind == .main, showsPlaceholder(for: tab), shownElsewhereImages[tab.id] == nil else { return }
        shownElsewhereImages[tab.id] = image
    }

    /// Keeps only the images of tabs this window still shows a placeholder for.
    func dropUnusedShownElsewhereImages() {
        let kept = shownElsewhereImages.filter { id, _ in id == leavingTabID || session.allTabs.first { $0.id == id }.map(showsPlaceholder(for:)) ?? false }
        if kept.count != shownElsewhereImages.count { shownElsewhereImages = kept }
        let keptTools = shownElsewhereToolsImages.filter { id, _ in
            id == selectedTabID && (id == toolsCover?.tabID || id == leavingTabID || session.allTabs.first { $0.id == id }.map(showsPlaceholder(for:)) ?? false)
        }
        if keptTools.count != shownElsewhereToolsImages.count { shownElsewhereToolsImages = keptTools }
    }

    /// A closed tab leaves the agent panel and the placeholder images.
    func tabDidClose(_ id: UUID) {
        if arrivingTabID == id || previousPane?.tab.id == id { cancelArrival() }
        endAgentPageExpansion(of: id)
        if agentPanelTabID == id {
            agentPanelTabID = nil
            agentPanelShowsTab = false
        }
        shownElsewhereImages[id] = nil
        shownElsewhereToolsImages[id] = nil
    }

    /// Follows a change of the selection or of the split views: the window keeps its selected tab and the panes it shows already, and takes each other pane that no other window shows. A tab without its page gets it before the window shows it (`BrowserSession.loadPage(of:)`). A tab that leaves the window was in view until now, as archiving and automatic unloading count it.
    func updateShownTabs() {
        let shown = Self.panesToShow(paneTabs, shownTabIDs: shownTabIDs, isShownInAnotherWindow: isShownInAnotherWindow)
        shown.forEach(session.loadPage(of:))
        let ids = shown.map(\.id)
        guard ids != shownTabIDs else { return }
        let now = Date()
        for tab in session.allTabs where shownTabIDs.contains(tab.id) && !ids.contains(tab.id) { tab.lastActivatedAt = now }
        let showedSelected = selectedTabID.map(shownTabIDs.contains) == true
        shownTabIDs = ids
        // A selected tab that comes back, as when the window that took it closes, brings its docked tools back.
        if let selected = selectedTab, !showedSelected, ids.contains(selected.id) { devToolsDock.track(selected) }
        session.applyPendingSyncEngines()
        dropUnusedShownElsewhereImages()
        followPopupHost()
    }

    /// The panes of `panes` that a window shows, and so loads, after a change: the panes it shows already (`shownTabIDs`) and each other pane that no other window shows, its selected tab among them. A selected tab that another window took stays out until the user takes it back or the other window lets it go (open decision 5).
    static func panesToShow(_ panes: [Tab], shownTabIDs: [UUID], isShownInAnotherWindow: (Tab) -> Bool) -> [Tab] {
        panes.filter { shownTabIDs.contains($0.id) || !isShownInAnotherWindow($0) }
    }

    /// The page's last look for a placeholder, with the docked tools' beside it: captured here once the page has left (`capture`), or taken by the session before it left, each nil while its capture is still on its way (`showLastLook(_:of:)`, `showToolsLastLook(_:of:)`).
    enum LastLook {
        case capture
        case taken(NSImage?, tools: DevToolsStill?)
    }

    /// Puts the page's last look, and the docked tools' beside it, over the page that another window is about to take, as the placeholder's still before it dims (`leavingTabID`), and runs `proceed` once the still is on screen: once the view that draws it has come in (`stillDidAppear(_:)`) and two of the display's frames have passed since, or after `leaveWait` at most, as for a window whose display shows no frames. Returns false, and changes nothing, while the window does not show the page or has no look for it.
    func coverBeforeGivingUp(_ tab: Tab, lastLook: NSImage?, toolsLook: DevToolsStill?, then proceed: @escaping () -> Void) -> Bool {
        guard kind == .main, shows(tab), !showsInAgentPanel(tab), let lastLook else { return false }
        finishLeaving()
        let id = UUID()
        leaving = (id, proceed, nil)
        shownElsewhereImages[tab.id] = lastLook
        if tab.id == selectedTabID { shownElsewhereToolsImages[tab.id] = toolsLook }
        leavingTabID = tab.id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.leaveWait) { [weak self] in
            if self?.leaving?.id == id { self?.finishLeaving() }
        }
        return true
    }

    /// How long a page that leaves waits at most for its still to show over it.
    static let leaveWait: TimeInterval = 0.5

    /// The view that draws the still of the page that leaves has come in; the page goes two display frames later, once that frame is on screen.
    func stillDidAppear(_ tabID: UUID) {
        guard leavingTabID == tabID, let current = leaving, current.frames == nil, let view = nsWindow?.contentView else { return }
        let id = current.id
        leaving?.frames = FrameWaiter(view: view, frames: 2) { [weak self] in
            if self?.leaving?.id == id { self?.finishLeaving() }
        }
    }

    /// Lets the page go, once.
    private func finishLeaving() {
        guard let current = leaving else { return }
        leaving = nil
        current.frames?.stop()
        current.proceed()
    }

    /// Takes the still off a page that stays, as when another selection replaced the move it waited for.
    func endLeaving(_ tab: Tab) {
        guard leavingTabID == tab.id else { return }
        leavingTabID = nil
        dropUnusedShownElsewhereImages()
    }

    /// Calls `done` once `frames` frames of the display that shows `view` have passed.
    @MainActor final class FrameWaiter: NSObject {
        private var link: CADisplayLink?
        private var remaining: Int
        private let done: () -> Void

        init(view: NSView, frames: Int, done: @escaping () -> Void) {
            remaining = frames
            self.done = done
            super.init()
            let link = view.displayLink(target: self, selector: #selector(frameDidArrive))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stop() {
            link?.invalidate()
            link = nil
        }

        @objc private func frameDidArrive(_ link: CADisplayLink) {
            remaining -= 1
            guard remaining <= 0 else { return }
            stop()
            done()
        }
    }

    /// Lets another window take `tab` (window rule 2). A small window, which shows only its tab, closes, its tab joining its space's list where it stands in the session's tabs, letting go of the page's fullscreen and docked tools as it does. A main window keeps its selection, as for another pane of its split view (open decision 5): it ends the page's fullscreen here first, and for its selected tab lets go of the docked tools and closes the find bar and the question popover, which belong to the page. Its page area then shows a placeholder in the pane, and its sidebar dims the tab's row, until the user takes the tab back. The tab's prompt and its popups in Peek go with it.
    func giveUp(_ tab: Tab, lastLook: LastLook = .capture) {
        if leavingTabID == tab.id { leavingTabID = nil }
        if showsInAgentPanel(tab) { giveUpFromAgentPanel(tab) }
        let showed = shows(tab)
        // The still that lies over the page already (`coverBeforeGivingUp`) stays in the page's place as the page leaves.
        if showed, kind == .main, case .taken(let image, let tools) = lastLook {
            if let image { shownElsewhereImages[tab.id] = image }
            if let tools, tab.id == selectedTabID { shownElsewhereToolsImages[tab.id] = tools }
        }
        shownTabIDs.removeAll { $0 == tab.id }
        if tab.id == selectedTabID, kind == .small {
            // The tab joins the list that the taking window shows it in, at the place it kept there, and does not go out of every list with the window.
            tab.isInSmallWindow = false
            return close()
        }
        if showed, case .capture = lastLook { keepLastLook(of: tab) }
        if fullscreenTabID == tab.id { exitPageFullscreen() }
        guard tab.id == selectedTabID else { return }
        // The dock keeps following the tab's tools, whose view the window that shows the page holds (`showsDevToolsDock`), so that the placeholder covers their place here with their last look (`placeholderCoversTools`).
        if isFindBarVisible {
            tab.webContents.stopFind()
            isFindBarVisible = false
            findResult = nil
        }
        closePageQuestion(ofTab: tab.id)
        // The tab's popups go with it.
        followPopupHost()
    }

    /// The placeholder's notice: where the page is in use now.
    func shownElsewhereNotice(for tab: Tab) -> String {
        if agentPanelTabID == tab.id, !agentPanelShowsTab, shows(tab) { return localized("In use in this window") }
        if session.windows.contains(where: { $0.showsInAgentPanel(tab) }) { return localized("In use in the agent panel") }
        return localized("In use in another window")
    }

    /// The tabs whose pages the window shows now, the selected tab first: the panes of its split view that it shows, or the selected tab alone while its page fills the window. Their prompts show as cards over their panes. None once the window has let go of its tabs as it closes.
    var tabsOnScreen: [Tab] {
        guard let selected = selectedTab else { return [] }
        let first = shows(selected) ? [selected] : []
        if fullscreenTabID == selected.id { return first }
        return first + paneTabs.filter { $0.id != selected.id && shows($0) }
    }

    /// The tab of `tabsOnScreen` whose page the click at the event's place in the window reaches, as one in a pane of the split view that the click is about to select. A click on a prompt card, its dimming, or another view over the page reaches none (`NSView.takesClick(at:)`).
    public func tabOnScreen(at event: NSEvent) -> Tab? {
        tabsOnScreen.first { tab in
            let view = tab.webContents.view
            return view.window === event.window && view.takesClick(at: event.locationInWindow)
        }
    }

    /// Records a left or right click that reaches the page of a tab on screen, or a popup in Peek over one, on that tab, as the place a download it starts flies from (`DownloadFlight`). A right click, or a left click with Control, opens the page's context menu.
    public func recordPageClick(_ event: NSEvent) {
        guard event.type == .leftMouseDown || event.type == .rightMouseDown else { return }
        let tab: Tab?
        if let preview, let host = preview.hostTab, preview.webContents.view.window === event.window, preview.webContents.view.takesClick(at: event.locationInWindow) {
            tab = host
        } else {
            tab = tabOnScreen(at: event)
        }
        tab?.userDidClickInPage(at: event.locationInWindow, time: event.timestamp, windowNumber: event.windowNumber,
                                opensMenu: event.type == .rightMouseDown || event.modifierFlags.contains(.control))
    }

    /// The tab of `tabsOnScreen` whose page has the window's keys when `event` is a key press that activates the page's focused link or button, as a click does (`NSView.takesActivation(by:)`).
    public func tabOnScreen(activatedBy event: NSEvent) -> Tab? {
        tabsOnScreen.first { tab in
            let view = tab.webContents.view
            return view.window === event.window && view.takesActivation(by: event)
        }
    }

    /// Whether `tab` can open as a pane: it belongs to the selected tab's space, the page area does not show it yet, and the panes it joins have room.
    public func canOpenInSplitView(_ tab: Tab) -> Bool {
        let panes = panesJoined(by: tab)
        return !panes.isEmpty && !panes.contains(tab.id) && panes.count < BrowserSession.maximumPanes
    }

    /// Opens `tab` as a pane at `index` among the panes it joins, or after the last, and selects it. The result becomes the space's split view, in place of an earlier one. A tab that is already a pane on screen moves to `index`.
    public func openInSplitView(_ tab: Tab, at index: Int? = nil) {
        guard let spaceID = tab.spaceID else { return }
        var ids = panesJoined(by: tab)
        var position = min(index ?? ids.count, ids.count)
        if let current = ids.firstIndex(of: tab.id) {
            ids.remove(at: current)
            if current < position { position -= 1 }
        }
        ids.insert(tab.id, at: position)
        guard (2...BrowserSession.maximumPanes).contains(ids.count) else { return }
        session.setSplitView(ids, ofSpace: spaceID)
        if selectedTabID != tab.id { selectTab(tab.id) }
    }

    /// Whether the menu bar's Open in Split View can act: the selected tab can open as a pane.
    public var canOpenSelectedTabInSplitView: Bool {
        selectedTab.map(canOpenInSplitView) == true
    }

    /// Adds the selected tab to a split view when it can join another pane.
    public func openSelectedTabInSplitView() {
        guard canOpenSelectedTabInSplitView, let tab = selectedTab else { return }
        openInSplitView(tab)
    }

    /// Takes `tab` out of its split view and leaves the tab open. When it was the focused pane, the pane that takes its place is selected, or else another of the split view's panes, so the rest of the split view stays on screen. A pane that another window shows stays there (window rule 3); with no other pane free, `tab` stays selected on its own.
    func closePane(_ tab: Tab) {
        let panes = tab.spaceID.flatMap { session.splitTabIDs[$0] } ?? []
        let neighborID = session.leaveSplitView(tab)
        guard selectedTabID == tab.id else { return }
        let candidates = ([neighborID].compactMap { $0 } + panes).filter { $0 != tab.id }.compactMap { id in session.tabs.first { $0.id == id } }
        if let next = candidates.first(where: { !isShownInAnotherWindow($0) }) { selectTab(next.id) }
    }

    /// The panes `tab` joins, left to right: those on screen, which are a split view or the selected tab alone. The selected tab shown alone joins its space's split view instead or, without one, the tab selected before it. Empty when `tab` is in another space or has no tab to join.
    private func panesJoined(by tab: Tab) -> [UUID] {
        guard let selected = selectedTab, let spaceID = tab.spaceID, selected.spaceID == spaceID else { return [] }
        let onScreen = paneTabs.map(\.id)
        guard onScreen == [tab.id] else { return onScreen }
        if let split = session.splitTabIDs[spaceID] { return split }
        return recentTabs.first { $0.id != tab.id && $0.spaceID == tab.spaceID }.map { [$0.id] } ?? []
    }
}

/// A tab whose page waits behind the shown one during a swipe toward its space, so that its engine draws it in the window before the switch and the page area only uncovers it then.
final class StandbyPage: ObservableObject {
    @Published fileprivate(set) var tab: Tab?
}

/// Announces the changes of a window's selected tab, for the views that read it through the window model: the address field, its site settings, the navigation row, the page reader, the space menu, and the command palette. Every other view of the window observes the window model alone, which a change in the page, such as its loading progress, would otherwise update in full, for about 30 milliseconds each time.
public final class SelectedTabRelay: ObservableObject {}

extension EngineWebContents {
    /// The page's last look for a placeholder: the viewport, or, while developer tools attach inside the page's view, the view as it shows with them (`EngineDevTools.captureView`), so the placeholder keeps both.
    func captureLastLook(completion: @escaping (NSImage?) -> Void) {
        guard let devTools, devTools.isOpen, !devTools.isPlacedByApp else { return captureViewport(completion: completion) }
        devTools.captureView { [weak self] image in
            if let image { return completion(image) }
            guard let self else { return completion(nil) }
            self.captureViewport(completion: completion)
        }
    }
}
