// Each tab wraps an engine web contents instance. It publishes the state shown in the sidebar and command bar. A tab in an agent folder is an agent's (docs/agents.md, In the browser ▸ Agent folders): it records no visits, and it applies the rules of agent tabs to its page's requests and reports what they did.
import Agent
import AI
import AppKit
import ARCHEngine
import Combine
import Events
import Extensions
import Foundation

/// A tab's engine contents, sidebar state, page prompts, and navigation reports.
@MainActor public final class Tab: ObservableObject, Identifiable {
    /// Kept across launches: `session.json` saves it with the tab, and the tab restores and reopens under it.
    public let id: UUID
    /// Replaced when the tab switches engines, and when a tab restored without its page gets it (`isLoaded`).
    @Published public private(set) var webContents: any EngineWebContents
    /// The space whose list shows the tab, or `nil` for a favorite's tab, which its favorite shows in every space of its Persona. A small window's tab joins this space's list when it moves to a main window. The session moves a tab only to a space of its Persona.
    @Published public internal(set) var spaceID: UUID?
    /// Set while a small window shows the tab, which keeps it out of its space's list until Move to Main Window clears it.
    @Published public internal(set) var isInSmallWindow = false
    /// An agent's internal tab, which `open_tab` with `hidden` opens for checking pages, without a row in the sidebar. It counts only while the tab is an agent's, so a tab the user keeps, or that leaves its agent folder, shows again.
    @Published public internal(set) var isHiddenAgentTab = false
    /// The agent opened the tab to stay however long nobody uses it.
    @Published public internal(set) var hasNoTimeLimit = false
    /// The Persona of the space or favorite the tab opened in. It never changes, because the tab's pages keep one Persona's engine storage.
    public let personaID: UUID
    /// The in-memory window session, independent of every Persona and space. `personaID` is only an internal runtime lookup key for these tabs.
    public internal(set) var privateSessionID: UUID?
    /// The window whose private tab list contains this tab.
    var privateWindowID: UUID?
    public var isPrivate: Bool { privateSessionID != nil }
    /// A private tab has no agent folder; ownership stays with the client that opened it.
    var privateAgentOwnerID: UUID?
    /// The current main document, including reloads at the same address. Never stored or sent to a model.
    @Published private(set) var documentID = UUID() {
        didSet {
            if agentOwnerID == nil { agentMonitor?.userDocumentDidEnd(in: id, document: oldValue) }
        }
    }
    /// Pinning saves the page the tab shows as its saved page, or the first address its page reports when it shows none yet, and unpinning forgets it (bookmark rule 2). Pin Tab, Unpin Tab, and drops among the pinned or open tabs or into a folder of either list all set it, so each follows the rule; a tab made pinned, as one that restores or reopens, takes its saved page from the caller.
    @Published public var isPinned: Bool {
        didSet {
            guard isPinned != oldValue else { return }
            savedPage = isPinned ? currentPage : nil
            // Pinning or unpinning is the user's own act on the tab, so the archive and unload timers count from it; otherwise a pin left alone for days, once unpinned, would be archived at the next check.
            lastActivatedAt = Date()
            if !isPinned { pendingSyncEngine = nil }
        }
    }
    /// A synced engine choice waits while a window shows this page. Only a pinned tab syncs, so unpinning drops it.
    var pendingSyncEngine: EngineKind?
    /// A newer site-settings choice cancels an engine switch still copying cookies.
    var requestedEngineSwitch: EngineKind?
    /// The page a pinned tab returns to (bookmark rule 2): set as the tab becomes pinned, from its record when it restores or reopens, and by Use Current Page as Saved Page and Edit Saved Address…. Nil for every other tab. `docs/bookmarks.md`, Saved pages, describes the rest.
    @Published public internal(set) var savedPage: SavedPage?
    /// The folder that holds the tab, always one in the tab's space and pinned or open list. The session sets it and clears it when the tab leaves that list.
    @Published public internal(set) var folderID: UUID?
    /// The window that selects the tab updates this, and so does a window that stops showing it. Archiving closes unpinned tabs whose dates are too old, and automatic unloading unloads tabs that no window shows (`TabUnloading.tabsToUnload`).
    var lastActivatedAt = Date()
    @Published public private(set) var title: String
    /// The name the user gave the tab, shown in place of the page's title. A window's rename sets it, and the session restores it.
    @Published public internal(set) var customTitle: String?
    /// The name a hook gave the tab's document, shown while the user has not named the tab, or a mark that the user turned it down. Another address clears it once the tab commits it (`committedURL`), even one a single-page site sets within its document, since the name may no longer fit; another fragment does not. The session restores it.
    @Published var suggestedTitle: SuggestedTitle?
    @Published public private(set) var url: URL?
    /// The address of the document the tab shows, which its events carry and a hook's name goes by. WebKit reports a navigation's address before it commits and the earlier address again once the navigation fails, stops, or becomes a download, so the tab takes a new document's address when the engine commits it, and `url` at once when it changes while the page does not load, as within the document, and otherwise once the load or its document's load ends.
    @Published private(set) var committedURL: URL? {
        didSet { if EngineDefaultsCompatibility.host(of: committedURL) != EngineDefaultsCompatibility.host(of: oldValue) { followCompatibilityMode(in: userDefaults) } }
    }
    /// The session's settings, which the session hands the tab as it makes it (`BrowserSession.makeTab`). Compatibility mode reads them when the committed site changes.
    var userDefaults: UserDefaults = .standard
    /// The web contents that compatibility mode took the engine defaults' sheet out of (`followCompatibilityMode(in:)`).
    var withheldEngineDefaultsFrom: ObjectIdentifier?
    @Published public private(set) var isLoading: Bool
    @Published public private(set) var canGoBack: Bool
    @Published public private(set) var canGoForward: Bool
    @Published public private(set) var favicon: NSImage?
    /// The page's sound, which views that show it observe on their own (`TabAudio`), so that a tab's row is not redrawn each time a call's sound starts or stops.
    public let audio = TabAudio()
    /// Whether the page plays sound.
    public var isAudible: Bool { audio.isAudible }
    /// Output muting belongs to this tab's engine page, without changing site media settings.
    public var isAudioMuted: Bool { audio.isMuted }
    public var canSetAudioMuted: Bool { webContents.canSetAudioMuted }

    public func setAudioMuted(_ muted: Bool) {
        guard webContents.setAudioMuted(muted) else { return }
        audio.update(isAudible: webContents.isAudible, isMuted: webContents.isAudioMuted, holdsAudio: webContents.isCapturingMedia)
    }

    /// Whether the user typed into the page since its main frame's document loaded, as `TabUnloading.inputScript` reports, which keeps the tab loaded (bookmark rule 5). A main document's commit clears it, and another web contents starts without.
    var hasTypedInput: Bool { lastTypedAt != nil }
    /// The latest typing in that document, an agent's included, which tells the user's typing from an agent's by the time of the agent's last call.
    private(set) var lastTypedAt: Date?
    /// Set by the session while an automatic unload asks the page to leave, until the page answers, the user asks it to leave, or another web contents takes its place: a Chromium page's leave-page question then gets Stay without a card, which keeps the page (bookmark rule 5).
    var answersBeforeUnloadWithStay = false
    /// Set for a tab that a page opened behind the selected tab, until the user selects it, for a dot on its row. The session sets it, and the window that selects the tab clears it.
    @Published public internal(set) var isUnread = false
    /// Set when the page's process quit and nothing has loaded since. The window covers such a page with a notice and a Reload button.
    @Published public private(set) var hasCrashed = false
    /// The page's reports that its text changed, which it sends while an agent's watch has armed them (`BrowserAgentHost.observePage(of:_:)`).
    let agentPageChanges = PassthroughSubject<Void, Never>()
    /// How many times this tab's page process quit, kept for the tab close log.
    public private(set) var crashCount = 0
    /// The session's Google accounts, which keep the Persona's account in the tab's Google service pages (`docs/google-accounts.md`). Nil for a private tab and the Agents Persona's.
    weak var googleAccounts: GoogleAccounts?
    /// The state of the Google account tab that hangs over the tab's pane on a Google service page.
    let googleAccountTab = GoogleAccountTabModel()
    /// The page a navigation of the tab starts from, for Google accounts: the document the engine last committed in the tab, or before its first commit the page that opened it. The engine's address, and the tab's first `committedURL`, which takes it, are no guide, since Chromium reports a new page's address before it loads.
    var googleAccountSourcePage: URL? { engineCommittedURL ?? opener?.url }
    /// The address Arch's account rule last moved the tab's navigation to, until that navigation commits.
    var googleAccountRequest: URL?
    /// Rules decide explicit new-tab links before the source engine creates their pages.
    var routeNewTabLink: ((EngineNavigationAction) -> EngineNavigationPolicy)?
    var pendingSiteRuleOpenings: [(url: URL, disposition: EngineNavigationDisposition, destination: SiteRuleDestination, sourceWindowID: UUID?, automated: Bool)] = []
    /// The session sets this callback so popups from this tab open as new tabs, with the address the page opened when the engine reports one, whether the user opened it as a link (`isUserInitiatedLink`), and whether the user's click or key opened it (`isUserInitiated`); a held window the user opens from the notice counts as the user's.
    var openNewTab: ((_ page: any EngineWebContents, _ targetURL: URL?, _ disposition: EngineNavigationDisposition, _ isUserInitiatedLink: Bool, _ isUserInitiated: Bool) -> Void)?
    /// The windows the tab's page opened without the user's click or key that the site's Ask holds until the user opens them from the pane's notice.
    let heldPopups = HeldPopups()
    /// The site's Pop-ups answer for the tab's page, which the session sets; without it the tab asks, as a site without an answer does.
    var popupChoice: (() -> PopupPolicy.Choice)?
    /// Takes a window that the site's Pop-ups answer keeps from opening: the session closes a refused one and holds a held one in `heldPopups`. Without it, every window opens through `openNewTab`.
    var keepPopup: ((any EngineWebContents, URL?, EngineNavigationDisposition, PopupPolicy.Action) -> Void)?
    /// The session sets this callback to put in the tab's place a web contents that the engine made to load a page the tab's web contents cannot, as WebKit does for a web extension's pages.
    var takeReplacement: ((any EngineWebContents) -> Void)?
    /// The page that opened this tab, which the window returns to when the tab's page closes itself, as a sign-in popup does once it has reported back, or when Back closes the tab (`closesOnBack`). The session sets it for a tab a page opens. It lets go once that page closes; a tab's page that unloads is another page, so the tab no longer finds its opener.
    weak var opener: (any EngineWebContents)? {
        didSet { if opener != nil { wasOpenedByPage = true } }
    }
    /// Whether a page opened the tab, as a link to a new tab, ⌘-click, `window.open`, or Open Link in New Tab does, which stays after the opener closes.
    @Published private(set) var wasOpenedByPage = false
    /// Whether Back closes the tab instead of going back: a page opened it as a tab of a space or a private window, and its page has no earlier entry to go back to. The window then selects the tab of its opener while that tab is open (`BrowserSession.requestCloseTab(_:returningToOpener:)`). A tab the user opened, a pinned tab, a favorite's tab, and a small window's tab go back as before.
    public var closesOnBack: Bool { wasOpenedByPage && !canGoBack && !isPinned && !isInSmallWindow && (spaceID != nil || isPrivate) }
    /// Closes the tab, as `TabCloseAction` decides, when its page closes itself with `window.close()` or the engine closes its crashed page. Set by the session.
    var didClose: (() -> Void)?
    /// Ends outstanding requests that belonged to the previous main document.
    var didCommitDocument: (() -> Void)?
    /// The session sets this callback to learn that a page finished loading.
    var didFinishLoad: (() -> Void)?
    /// Sends each time the main frame finishes loading a document, for the AI interface's hooks. Loads of frames inside the page and navigations within the document send nothing.
    let didLoadDocument = PassthroughSubject<Void, Never>()
    /// The session sets this callback to end the prompts of a page whose dialogs no longer apply.
    var didCancelDialogs: (() -> Void)?
    /// The session sets this callback to end the card of the page's passkey request, as its next step replaces it or the request ends.
    var endPasskeyPrompts: (() -> Void)?
    /// The session sets this callback to move the tab to Chromium for a passkey request that its engine cannot make, and to set `passkeyReturnEngine`; false when it cannot.
    var handPasskeyToChromium: (() -> Bool)?
    /// The session sets this callback to move the tab back to the engine it left for a passkey.
    var returnFromPasskey: ((EngineKind) -> Void)?
    /// The engine the tab goes back to once a passkey request finishes in Chromium. The session sets it when it hands the tab to Chromium and clears it when anything else switches the tab's engine.
    var passkeyReturnEngine: EngineKind?
    /// Whether the user or the mode cancelled the current passkey request, after which the tab stays in Chromium.
    private var passkeyRequestCancelled = false
    /// Set once a passkey request finished in Chromium, until the tab goes back: when the page has no load in progress.
    private var awaitsPasskeyReturn = false
    /// The state of the tab's own page's requests. A popup's in Peek has its own (`PagePreview.requests`).
    private let ownRequests = PageRequestState()
    /// The session sets this callback to end the card of the page's federated sign-in request, as its next step replaces it or the request ends.
    var endSignInPrompts: (() -> Void)?
    /// Counts the steps of the page's federated sign-in requests, so that the card of a step that a later step or the request's end replaced gives no answer.
    fileprivate var signInStepCount = 0
    /// Whether a step of the page's federated sign-in request shows, so that an agent hears of a request once.
    fileprivate var isSignInRequestShown = false
    /// The session sets this callback to bring the tab forward, so that a prompt it needs can show.
    var requestSelection: (() -> Void)?
    /// The session sets this callback to show the tab and bring its window and the app forward, as the return button of the page's picture-in-picture window asks.
    var requestActivation: (() -> Void)?
    /// The session sets this callback to ask the user before a site gets a permission. Without it every request is denied.
    var requestPermission: ((EnginePermissionRequest, @escaping (Bool) -> Void) -> Void)?
    /// Denies an agent tab's request without asking, as the session's permission answers do.
    var denyPermission: ((EnginePermissionRequest, @escaping (Bool) -> Void) -> Void)?
    /// The session sets this callback to answer the page's file chooser: with Arch's open or save panel as a sheet that waits in the tab's prompts until a window shows the page, or in an agent tab with the agent monitor's P7 card first (`BrowserSession.chooseFiles(inAgentTab:owner:request:completion:)`). Without it the page gets no file.
    var chooseFiles: ((EngineFileChooserRequest, @escaping ([URL]?) -> Void) -> Void)?
    /// The session sets this callback to show a prompt as a card over the tab's pane, which waits until a window shows the tab (`TabPromptQueue`). Without it the prompt ends at once without the user, which gives the page the safe answer.
    var presentPrompt: ((PromptContent, @escaping (PromptResponse) -> Void) -> Void)?
    /// The session sets this callback to name the web extension of the tab's Persona whose page is at an address (`BrowserSession.extensionName(ofPageAt:in:)`), which the tab's prompts name in place of the identifier that the address has as its host (`PromptSiteIdentity`), `shownTitle` and `shownPageTitle` put in place of a title that only repeats such a page's address, and Now Playing names as the page's site. Without it they show the identifier, or the address that Chromium reports as the title. The session has a tab on such a page announce a change when its extension's name changes (`BrowserSession.extensionNamesDidChange(from:to:in:)`).
    var extensionName: ((URL) -> String?)?
    /// Opens a link from the context menu in a new tab behind the selected one.
    var openURLInNewTab: ((URL) -> Void)?
    /// The session sets this callback to show the search engine's results for text selected in the page in a new tab, for the context menu's Search with.
    var searchInNewTab: ((String) -> Void)?
    /// The page assistant sets this callback to ask about text selected in the page. The context menu offers it while a provider can answer questions about pages.
    var askAboutSelection: ((String, URL) -> Void)?
    /// The page assistant sets this callback to say whether a provider of the session's AI service can answer questions about pages now.
    var canAskAboutSelection: (() -> Bool)?
    /// The session's plugins set this callback to pass a value one of the page's scripts sent to the plugin it belongs to, with the reply. Without it, the script's promise settles with nothing.
    var receivePageScriptMessage: ((EnginePageScriptMessage, @escaping (String?) -> Void) -> Void)?
    /// Starts Arch's store install for an extension identifier, which the session sets: the install button of a store page in a WebKit tab asks for it (`WebStore.pageScript`).
    var installFromWebStore: ((String) -> Void)?
    /// The session sets this callback to answer the script of an internal page, such as `flags://`, with the reply (`InternalPageBridge`). Without it, the script's promise settles with nothing.
    var receiveInternalPageMessage: ((EnginePageScriptMessage, @escaping (String?) -> Void) -> Void)?
    /// The session's plugins set this callback to add their items for what the user clicked on to the end of the page's context menu.
    var addPluginMenuItems: ((EngineContextMenuElement, NSMenu) -> Void)?
    /// The session sets this callback to show a web link the user clicked with Shift in the preview panel instead of opening it.
    var previewLink: ((URL) -> Void)?
    /// The session permits automatic Peek only while this tab is visible and belongs to the user.
    var shouldPreviewNavigation: ((EngineNavigationAction) -> Bool)?
    /// The session sets this callback to fill the window with the page while it is in fullscreen. Only engines that leave the transition to the app report it.
    var didChangeFullscreen: ((Bool) -> Void)?
    /// The last page recorded in history, so it counts only once until the tab moves to another page. Restored tabs use their saved page as the initial value.
    var recordedURL: URL?
    /// The session sets this callback to record a visit to a page, with its title, in its history store.
    var recordVisit: ((URL, String) -> Void)?
    /// The session sets this callback to correct the title of the visit it recorded last.
    var retitleVisit: ((URL, String) -> Void)?
    /// The title the tab showed when its address last changed, which is the page's own only if the page has no other.
    private var titleBeforeAddress = ""
    /// The page whose visit was recorded without a title or with the last page's, as when WebKit ends a load before the title arrives or Chromium goes back to a page it kept. The page's next title goes to that visit.
    private var visitAwaitingTitle: URL?
    /// The session sets this for tabs it restores from the saved session, and for the pinned tabs that browser import or sidebar sync adds only while they join the list (`BrowserSession.appendJoiningPins(_:)`). Closing a pinned tab clears it (`unloadToSavedPage()`).
    var isRestored = false
    /// The cause of a navigation or new tab that code started, which the event source attaches to the tab's next `addressChanged` events and `pageLoaded`, which uses it up (`docs/hooks.md`, Causes). A load that ends without a `pageLoaded` drops it, and so does a navigation the user starts in the tab from the app.
    var pendingCause: BrowserEventCause?
    /// The session sets this callback to learn that the tab only ever pointed at a file. The argument tells whether the file downloads; the session then closes the tab as `TabCloseAction` decides for such a tab: a pinned tab unloads, and any other leaves without a closed-list entry.
    var didOpenOnlyDownload: ((Bool) -> Void)?
    /// Set when the tab turned out to point at a file, so the file's address does not enter history.
    private(set) var isDownloadOnly = false
    /// Whether the page may start downloads without asking (`BrowserSession`'s download delegate).
    var pageDownloads = PageDownloadGate()
    /// Downloads the user asked for in this tab, from the page's context menu or File ▸ Save Page As…, each until the engine asks for its file name or the tab commits another document. The session admits a matching download outside `pageDownloads`, so that a refusal of the page's own downloads does not stop the user's and the page cannot use the user's up first.
    private var userDownloadRequests: [(url: URL, savesPage: Bool, destination: URL?)] = []
    /// The address of the document the main frame last committed, as the engine reports the commit, or nil before the web contents commits one. A page's dialogs name it as their page: `url` can already be the address of a navigation the page started and has not committed, as WebKit gives it. The tab's events and a hook's name go by `committedURL` instead.
    private var engineCommittedURL: URL?
    /// The session sets this to name the agent whose agent folder has the given ID, or nil for a folder of the user's.
    var agentOwnerOfFolder: ((UUID) -> UUID?)?
    weak var agentActivity: AgentActingState?
    /// Background popups have their own ID and no activity of their own. This grants no access.
    var openedByAutomation = false
    var isAgentDriven: Bool { openedByAutomation || agentActivity?.drivesPage(id) == true }
    /// Where an agent tab asks about its navigations and reports what its rules did. The session sets it.
    weak var agentMonitor: (any AgentTabMonitor)?
    /// The session sets this to name the in-app session acting now in this user's tab that may act there, whose mode decides the page's dialogs and sign-ins as in its own agent tabs; nil when none does.
    var actingSessionOwner: (() -> UUID?)?
    /// The HTTP sign-in that waits for the agent's answer, where the session's mode accepts dialogs: its protection space, the agent whose mode decided it, and the answer.
    private var agentSignIn: (space: URLProtectionSpace, owner: UUID, answer: (URLCredential?) -> Void)?
    /// The sign-ins agents answered, which the same agent's later challenges of a space get again. The session sets it.
    weak var agentSignIns: AgentSignIns?
    /// The page questions an agent's mode left to the user, which a later mode decides again (`agentModeDidChange(owner:)`), until each ends.
    private var modeQuestions: [UUID: ModeQuestion] = [:]
    /// The page question that waits for the agent's answer (`answer_dialog`, rule P9): the token of its answer, the agent whose mode decided it, what it asks, and what gives the agent's answer, which says whether it fit.
    private var agentDialog: (token: UUID, owner: UUID, dialog: AgentWaitingDialog, answer: (AgentDialogAnswer) -> Bool)? {
        // A question that ends, however it ends, or gives way to its request's next step, takes the panel's waiting card about it along (rule P9).
        didSet {
            guard let old = oldValue, old.token != agentDialog?.token else { return }
            reportDialog(.dialogEnded(old.dialog.kind), to: old.owner)
        }
    }
    /// The session sets this callback to end the tab's own prompts of the kinds that match.
    var dismissPromptKinds: ((@escaping (PromptKind) -> Bool) -> Void)?
    /// Called after the page reports a new icon, which the session stores for its site (`SiteIconStore`).
    var didChangeFavicon: (() -> Void)?
    var storedSiteIcon: ((URL) -> NSImage?)? {
        didSet { (webContents as? UnloadedWebContents)?.storedSiteIcon = storedSiteIcon }
    }

    /// Wraps engine contents and observes its UI, navigation, and page script events.
    init(id: UUID, webContents: any EngineWebContents, spaceID: UUID?, isPinned: Bool, personaID: UUID) {
        self.id = id
        self.webContents = webContents
        self.spaceID = spaceID
        self.isPinned = isPinned
        self.personaID = personaID
        self.title = webContents.title
        self.url = webContents.url?.withoutCredentials
        self.committedURL = webContents.url?.withoutCredentials
        self.isLoading = webContents.isLoading
        self.canGoBack = webContents.canGoBack
        self.canGoForward = webContents.canGoForward
        self.favicon = webContents.favicon
        audio.update(isAudible: webContents.isAudible, isMuted: webContents.isAudioMuted, holdsAudio: webContents.isCapturingMedia)
        webContents.uiDelegate = self
        webContents.navigationDelegate = self
        webContents.pageScriptDelegate = self
    }

    /// The engine that renders the tab.
    public var engineKind: EngineKind { webContents.engineKind }

    /// The engine to use again when the page is restored. During a temporary fallback the visible page still reports its actual engine.
    public internal(set) var preferredEngine: EngineKind {
        get { fallbackPreference ?? engineKind }
        set {
            let preference = newValue == engineKind ? nil : newValue
            if fallbackPreference != preference {
                originalEngineState = nil
                fallbackPreference = preference
            }
        }
    }
    @Published private var fallbackPreference: EngineKind?
    private var originalEngineState: (url: URL, data: Data)?

    /// Keeps the preferred engine's page state only when it still belongs to this address.
    var restorableStateForPreferredEngine: Data? {
        guard preferredEngine != engineKind else { return webContents.restorableState }
        return originalEngineState?.url == url ? originalEngineState?.data : nil
    }

    /// A fallback may show the saved address but cannot interpret or update the original renderer's history.
    func restoreEngine(_ kind: EngineKind, state: Data?, at savedURL: URL?) {
        preferredEngine = kind
        originalEngineState = nil
        guard kind != engineKind, let state, let savedURL, url == nil || savedURL == url else { return }
        originalEngineState = (savedURL, state)
    }

    /// Whether the tab has its engine's page. A tab restored from `session.json` has an `UnloadedWebContents` in its place until a window first shows it, and so does a tab whose page unloaded until a window next shows it (`BrowserSession.loadPage(of:)`).
    var isLoaded: Bool { !(webContents is UnloadedWebContents) }

    /// Puts the engine's page in place of the stand-in of a tab without one: `make` creates it at the address, in the engine, and with the page state that the stand-in keeps. A tab that has its page keeps it.
    func loadPage(_ make: (_ url: URL?, _ engine: EngineKind, _ state: Data?) -> any EngineWebContents) {
        guard let unloaded = webContents as? UnloadedWebContents else { return }
        let engine = preferredEngine
        let state = restorableStateForPreferredEngine
        replaceWebContents(with: make(unloaded.url, engine, state))
        restoreEngine(engine, state: state, at: unloaded.url)
    }

    /// Takes what a saved tab's record keeps besides its page and place, as relaunching reopens the tab: when it was last active, its names, its saved page, and its folder, `folderID` being the record's folder while that folder exists. The tab counts as restored, and loading its saved page does not count as a visit.
    func restore(_ record: SessionSnapshot.TabRecord, folderID: UUID?) {
        lastActivatedAt = record.lastActivatedAt ?? Date()
        customTitle = record.customTitle
        suggestedTitle = record.suggestedTitle
        savedPage = record.savedPage
        self.folderID = folderID
        isRestored = true
        recordedURL = record.url?.withoutCredentials
    }

    /// Takes what a closed tab's record keeps besides its page and place, as ⌘Z reopens the tab: the user's name for it, its saved page, and its folder, `folderID` being the record's folder while that folder exists.
    func reopen(_ record: SessionSnapshot.TabRecord, folderID: UUID?) {
        customTitle = record.customTitle
        savedPage = record.savedPage
        self.folderID = folderID
    }

    /// Takes what a pinned tab that browser import adds keeps besides its page and place: its folder, the name the user gave it in the other browser, and its imported address and title as its saved page (bookmark rule 2).
    func takeImport(_ pinned: SidebarImport.Plan.PinnedTab) {
        folderID = pinned.folderID
        customTitle = pinned.customTitle
        savedPage = SavedPage(url: pinned.url, title: pinned.title)
    }

    /// Sends with each change to what `session.json` keeps of the tab: its page, engine, space, pin, saved page, folder, title, and names. The page's loading state, icon, sound, and crash notice are left out, because each save reads every tab's restorable page state.
    var persistedChanges: AnyPublisher<Void, Never> {
        func changes<Value>(_ publisher: Published<Value>.Publisher) -> AnyPublisher<Void, Never> {
            // A published value also sends its current value to each new subscriber, which is no change.
            publisher.dropFirst().map { _ in () }.eraseToAnyPublisher()
        }
        return Publishers.MergeMany(changes($webContents), changes($spaceID), changes($isPinned), changes($savedPage), changes($folderID), changes($url),
                                    changes($title), changes($customTitle), changes($suggestedTitle), changes($fallbackPreference))
            .eraseToAnyPublisher()
    }

    /// Whether its space's list shows the tab. Everything that lists, picks, or closes a space's tabs, such as the sidebar, ⌘-numbers, the tab switcher, the palette, Close Other Tabs, the selection after a tab closes, and archiving, passes over a tab it does not show.
    var isListedInSidebar: Bool { !isInSmallWindow && !(isHiddenAgentTab && agentOwnerID != nil) }

    /// The user's name for the tab, a hook's name for its page, or the page's title.
    public var displayTitle: String { Self.displayTitle(customTitle: customTitle, suggestedTitle: suggestedTitle, title: title, url: url) }

    /// The page's title, or its host if it has no title.
    public var pageTitle: String { Self.pageTitle(title: title, url: url) }

    /// `displayTitle`, with the name of the web extension whose own page the tab shows (`extensionName`), as its options page in a tab, in place of a page title that only repeats the address (`titleRepeatsAddress(_:of:)`), which would show the extension's identifier. A user's name, a hook's name, and a page's own title stay. The sidebar's rows, the window's title, the tab switcher, the palette's tab rows, the pane of a tab shown in another window, the Bookmarks menu, floating developer tools, Edit Saved Address…, a new favorite, the print job, and the file names of Export as PDF and a capture show it; plugins, hooks, agents, scripts, and the tab close log read `displayTitle`.
    var shownTitle: String {
        guard let name = extensionPageName else { return displayTitle }
        return Self.displayTitle(customTitle: customTitle, suggestedTitle: suggestedTitle, title: name, url: url)
    }

    /// `pageTitle` as `shownTitle` names the page: the extension's name in place of a title that only repeats the address of the extension's page. Renaming the tab to it restores the page's title, as renaming it to `pageTitle` does for any other page (`BrowserWindowModel.renameTab(_:to:)`). Sharing the page, Now Playing without the page's media metadata, and Use Current Page as Saved Page on a favorite's tab take it; on a pinned tab the command saves the page's own title (`currentPage`).
    var shownPageTitle: String { extensionPageName ?? pageTitle }

    /// The name of the web extension whose own page the tab shows (`extensionName`), while the page's title only repeats its address; nil otherwise.
    private var extensionPageName: String? {
        guard let url, Self.titleRepeatsAddress(title, of: url) else { return nil }
        return extensionName?(url)
    }

    /// Whether `title` names the page at `url` by nothing but its address: empty, as WebKit reports a page without a title and `pageTitle` then shows the host, the host itself, or the address, as Chromium reports a page without a title (`NavigationEntryImpl::GetTitleForDisplay`), compared without percent escapes and a trailing `/`.
    nonisolated static func titleRepeatsAddress(_ title: String, of url: URL) -> Bool {
        let plain = { (text: String) -> String in
            let decoded = text.removingPercentEncoding ?? text
            return decoded.hasSuffix("/") ? String(decoded.dropLast()) : decoded
        }
        return title.isEmpty || title == url.host || plain(title) == plain(url.absoluteString)
    }

    /// The name a tab with these inputs shows, which the event source computes from a change's new value before the tab publishes it.
    nonisolated static func displayTitle(customTitle: String?, suggestedTitle: SuggestedTitle?, title: String, url: URL?) -> String {
        if let customTitle { return customTitle }
        if let name = suggestedTitle?.title { return name }
        return pageTitle(title: title, url: url)
    }

    nonisolated private static func pageTitle(title: String, url: URL?) -> String {
        if !title.isEmpty { return title }
        return url?.host ?? localized("New Tab")
    }

    /// The user acted in the tab's page, with a click that reaches it or a key that activates its focused link or button (`PageDownloadGate`), which lets the page start one more download without asking, as for the link of a file.
    public func userDidActInPage() {
        openedByAutomation = false
        agentActivity?.userDidAct(in: id)
        pageDownloads.userDidAct()
    }

    /// The last left or right click that reached the page, where a download it starts flies from (`DownloadFlight`).
    private(set) var lastPageClick: PageClick?

    /// A left or right click reached the page at `location` in the window numbered `windowNumber`, at `time`, the event's time since the system started. `opensMenu` is set for a click that opens the page's context menu: a right click or a left click with Control.
    public func userDidClickInPage(at location: CGPoint, time: TimeInterval, windowNumber: Int, opensMenu: Bool) {
        lastPageClick = PageClick(location: location, time: time, windowNumber: windowNumber, opensMenu: opensMenu)
    }

    /// A download chosen in the page's context menu flies from the click that opened the menu, however long the menu stayed open: that click counts as made now. A menu opened from the keyboard has no such click, and its download starts at the middle of the page.
    func renewPageClickForMenuDownload() {
        let now: TimeInterval = ProcessInfo.processInfo.systemUptime
        guard let click = lastPageClick, click.opensMenu else { return }
        lastPageClick = PageClick(location: click.location, time: now, windowNumber: click.windowNumber, opensMenu: true)
    }

    /// Arch loads a page in the tab for the user, as an address typed in the palette, Back, or Reload, so a download it starts is not the page's (`PageDownloadGate`).
    func userDidNavigate() {
        openedByAutomation = false
        pageDownloads.userDidNavigate()
    }

    /// The agent session or outside client's grant whose agent folder holds the tab, or nil for the user's own tab. It follows the folder: a tab the user drags out of its folder, or whose folder's tabs the user keeps, is the user's from then on.
    public var agentOwnerID: UUID? {
        privateAgentOwnerID ?? folderID.flatMap { agentOwnerOfFolder?($0) }
    }

    /// Reports to the agent monitor when the tab is an agent's.
    private func reportToAgent(_ report: AgentTabReport) {
        guard let owner = agentOwnerID else { return }
        agentMonitor?.agentTab(self, owner: owner, didReport: report)
    }
}

/// Where agent tabs report what happened in them and ask about their navigations (docs/agents.md, Permissions, approvals, and injection defenses). `BrowserAgentHost` is the session's.
@MainActor protocol AgentTabMonitor: AnyObject {
    func userDocumentDidEnd(in tabID: UUID, document: UUID)
    func userTabAddressDidChange(_ tabID: UUID)
    /// Whether the agent tab's main frame may load `url`, asked before each navigation, again before each redirect hop's request, and for a popup's first address, which `kind` tells apart (rule P13).
    func agentTab(_ tab: Tab, owner: UUID, mayLoad url: URL, kind: AgentLoadKind) -> Bool
    /// Whether a download the agent tab's page started from `url` may go ahead, because the user allowed it (rule P6).
    func agentTab(_ tab: Tab, owner: UUID, mayDownload url: URL) -> Bool
    /// What the session's mode decides about a permission request or a dialog of the agent tab's page (rules P8 and P9).
    func agentTab(_ tab: Tab, owner: UUID, decides step: AgentPolicyStep) -> AgentDecision
    /// The agent tab's page opened a file chooser, which the monitor ends through its P7 card before any panel opens (`AgentFileChooser`).
    func agentTab(_ tab: Tab, owner: UUID, choosesFiles chooser: AgentFileChooser)
    /// What happened in an agent tab, for its agent's next result.
    func agentTab(_ tab: Tab, owner: UUID, didReport report: AgentTabReport)
    /// The agent tab closed, before the session removes an agent folder it leaves empty.
    func agentTabDidClose(_ tab: Tab, owner: UUID)
}

extension Tab: @preconcurrency EngineWebContentsUIDelegate {
    /// A saved page taken before its page showed a title takes the first title the page shows at the saved address.
    public func webContentsDidChangeTitle(_ webContents: any EngineWebContents) {
        title = webContents.title
        if let saved = savedPage, saved.title.isEmpty, !title.isEmpty, url.map({ $0.isSamePage(as: saved.url) }) == true { savedPage?.title = title }
        if let visit = visitAwaitingTitle, !title.isEmpty {
            visitAwaitingTitle = nil
            if visit == webContents.url?.withoutCredentials { retitleVisit?(visit, title) }
        }
    }
    /// A pinned tab without a saved page, as one pinned before its page reported an address, takes the first address its page reports (bookmark rule 2), with an empty title: the tab's title is still the previous page's, and the new page's first title fills it.
    public func webContentsDidChangeURL(_ webContents: any EngineWebContents) {
        let previous = url
        url = webContents.url?.withoutCredentials
        if url != previous { titleBeforeAddress = title }
        if agentOwnerID == nil, url != previous { agentMonitor?.userTabAddressDidChange(id) }
        if let originalEngineState, let url, originalEngineState.url != url { self.originalEngineState = nil }
        reportToAgent(.addressChanged(url))
        if Self.declineSite(of: url) != ownRequests.declinedExternalAppSite { ownRequests.declinedExternalAppSite = nil }
        if !webContents.isLoading { commit(url) }
        // An address that changes without a load, as a Google service's own account switch can, names the account the page now shows.
        if isLoaded, !webContents.isLoading, googleAccountRequest == nil, let url, let googleAccounts, googleAccounts.adoptAccount(named: url, in: personaID) {
            googleAccountTab.pageDidCommit(isServicePage: true, account: googleAccounts.currentIndex(in: personaID))
        }
        if isPinned, savedPage == nil, let url { savedPage = SavedPage(url: url, title: "") }
    }
    public func webContentsDidChangeFavicon(_ webContents: any EngineWebContents) {
        favicon = webContents.favicon
        didChangeFavicon?()
    }
    public func webContentsDidChangeAudibleState(_ webContents: any EngineWebContents) {
        audio.update(isAudible: webContents.isAudible, isMuted: webContents.isAudioMuted, holdsAudio: webContents.isCapturingMedia)
    }
    public func webContentsDidClose(_ webContents: any EngineWebContents) { didClose?() }
    /// The system PiP button is a user action, independent of a page script asking for focus.
    public func webContentsDidRequestPictureInPictureReturn(_ webContents: any EngineWebContents) {
        guard agentOwnerID == nil else { return }
        openedByAutomation = false
        requestActivation?()
    }
    public func webContentsDidRequestActivation(_ webContents: any EngineWebContents) {
        guard agentOwnerID == nil, !isAgentDriven else { return }
        requestActivation?()
    }
    public func webContentsDidRequestEnterFullscreen(_ webContents: any EngineWebContents) { didChangeFullscreen?(true) }
    public func webContentsDidRequestExitFullscreen(_ webContents: any EngineWebContents) { didChangeFullscreen?(false) }
    /// Updates navigation state and records a finished page visit outside agent tabs.
    public func webContentsDidChangeLoadingState(_ webContents: any EngineWebContents) {
        let wasLoading = isLoading
        isLoading = webContents.isLoading
        // The Chromium engine reloads a page after a crash unless it crashed just after its last reload; any new load clears the notice.
        if isLoading { hasCrashed = false }
        canGoBack = webContents.canGoBack
        canGoForward = webContents.canGoForward
        if !isLoading {
            commit(url)
            didFinishLoad?()
            if awaitsPasskeyReturn { returnFromPasskeyWhenIdle() }
        }
        if wasLoading, !isLoading {
            reportToAgent(.stoppedLoading)
            // The load that used an agent's sign-in is over, so the profile's engine sends the answer with no other tab's requests.
            agentSignIns?.loadDidStop(in: self)
        }
        // Record a page when it finishes loading, when its title is usually known, in the tab's Persona. An agent's tab records none (`docs/agents.md`, agent decision 10), so an agent's pages enter no Persona's suggestions.
        if !isPrivate, !isLoading, !isDownloadOnly, agentOwnerID == nil, let url = webContents.url?.withoutCredentials, url != recordedURL, url.scheme == "http" || url.scheme == "https" {
            recordedURL = url
            recordVisit?(url, webContents.title)
            visitAwaitingTitle = webContents.title.isEmpty || webContents.title == titleBeforeAddress ? url : nil
        }
    }
    /// Starts a new document identity, clears typed-input state, and ends old requests.
    public func webContents(_ webContents: any EngineWebContents, didCommitDocumentAt url: URL?) {
        guard webContents === self.webContents else { return }
        // The windows the old document opened go with it.
        heldPopups.discardAll()
        documentID = UUID()
        lastTypedAt = nil
        engineCommittedURL = url
        let requestedIndex = googleAccountRequest.flatMap { GoogleAccountAddress.explicitIndex(in: $0) }
        googleAccountRequest = nil
        // The commit can come long before the load ends, and before the engine reports the address as `url`.
        if let url = url?.withoutCredentials {
            commit(url)
            if let googleAccounts {
                googleAccounts.didCommit(url, in: personaID, engine: webContents.engineKind, requested: requestedIndex)
                googleAccountTab.pageDidCommit(isServicePage: GoogleAccountAddress.isServicePage(url), account: googleAccounts.currentIndex(in: personaID))
            }
        }
        pageDownloads.documentDidCommit(site: Self.site(of: url))
        userDownloadRequests.removeAll()
        didCommitDocument?()
    }
    /// Reports a finished main document to page listeners and an agent owner.
    public func webContentsDidFinishLoadingDocument(_ webContents: any EngineWebContents) {
        commit(url)
        didLoadDocument.send()
        reportToAgent(.loaded(url: webContents.url, title: webContents.title))
    }

    /// Takes `address` as the committed address, then drops a hook's name, or its refusal, that is not for it.
    private func commit(_ address: URL?) {
        if committedURL != address { committedURL = address }
        if let address, let suggested = suggestedTitle, !suggested.isFor(address) { suggestedTitle = nil }
    }

    /// A report without the gesture counts as the user's, so it opens unless the site blocks pop-ups.
    public func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool = false) {
        self.webContents(webContents, didCreateNewWebContents: newWebContents, targetURL: targetURL, disposition: disposition, isUserInitiatedLink: isUserInitiatedLink, isUserInitiated: true)
    }
    /// A window the page opened opens, waits in `heldPopups`, or closes, as the site's Pop-ups answer says (`PopupPolicy`); an agent's tab opens every one, as its session's mode decides its steps.
    public func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool, isUserInitiated: Bool) {
        guard webContents === self.webContents else { return }
        let action = PopupPolicy.action(for: popupChoice?() ?? .ask, isAgentTab: agentOwnerID != nil, isUserInitiatedLink: isUserInitiatedLink, isUserInitiated: isUserInitiated)
        if action != .open, let keepPopup {
            keepPopup(newWebContents, targetURL, disposition, action)
        } else {
            openNewTab?(newWebContents, targetURL, disposition, isUserInitiatedLink, isUserInitiated)
        }
    }

    /// Opens the held window `id` as the page's window would have opened with the user's click: in Peek for a popup window, as a tab otherwise, with the page as its opener.
    func openHeldPopup(_ id: HeldPopups.Entry.ID) {
        guard let entry = heldPopups.take(id) else { return }
        openNewTab?(entry.page, entry.targetURL, entry.disposition, false, true)
    }

    /// Opens every held window, oldest first.
    func openHeldPopups() {
        for entry in heldPopups.takeAll() { openNewTab?(entry.page, entry.targetURL, entry.disposition, false, true) }
    }
    public func webContents(_ webContents: any EngineWebContents, didCreateReplacement replacement: any EngineWebContents) {
        guard webContents === self.webContents else { return }
        takeReplacement?(replacement)
    }
    /// An agent's tab, and a user's tab while an in-app session that may act there acts in it, follows the session's mode (rule P8): Act in Agent Tabs and Always Allow grant the request for this page, Ask Before Acting asks the user as for any tab, and Read Only denies it without asking, which leaves the Persona's kept answers as they were (`denyPermission`). The agent hears what happened.
    public func webContents(_ webContents: any EngineWebContents, requestPermission request: EnginePermissionRequest, completion: @escaping (Bool) -> Void) {
        if let owner = dialogOwnerID {
            switch agentMonitor?.agentTab(self, owner: owner, decides: .permissionRequest) {
            case .allow?:
                reportDialog(.permissionGranted(request.types), to: owner)
                return completion(true)
            case .ask?:
                if let requestPermission {
                    // A later mode decides the waiting request again, as it would on its arrival (`agentModeDidChange(owner:)`).
                    let (token, answer) = answeredOnce(completion)
                    awaitMode(token, owner: owner, step: .permissionRequest, kind: .sitePermission, in: webContents) { [weak self] decision in
                        switch decision {
                        case .ask: return false
                        case .allow:
                            self?.reportDialog(.permissionGranted(request.types), to: owner)
                            answer(true)
                        default:
                            self?.reportDialog(.permissionDenied(request.types), to: owner)
                            answer(false)
                        }
                        return true
                    }
                    return requestPermission(request, answer)
                }
            default: break
            }
            reportDialog(.permissionDenied(request.types), to: owner)
            guard let denyPermission else { return completion(false) }
            return denyPermission(request, completion)
        }
        guard let requestPermission else { return completion(false) }
        requestPermission(request, completion)
    }

    /// A tab that opened straight onto a file closes once its download starts. A restored tab like that does not fetch the file again, and a tab that a script plugin opened onto a file, or that a page of such a tab opened onto one, before the user acted in it or loaded an address there, downloads nothing and closes at once (`PageDownloadGate.isHeldUntilUserActs`). An agent's tab downloads only what the session's mode allows (rule P6): any other download stops, and the user's card about it asks for the address again after Allow. A user's tab while an in-app session that may act there acts in it follows that session's mode the same way, then downloads as the user's tab would, without the page's download card or a save panel (`BrowserSession.agentDecidesDownloads(of:)`).
    public func webContents(_ webContents: any EngineWebContents, shouldDownload url: URL, hasPage: Bool) -> Bool {
        // The user's own act in the developer tools, not the page's.
        if url.isMadeByDeveloperTools { return true }
        if let owner = agentOwnerID {
            guard agentMonitor?.agentTab(self, owner: owner, mayDownload: url) == true else {
                reportToAgent(.downloadAsked(url))
                return false
            }
            reportToAgent(.downloadStarted(url))
            return true
        }
        if let owner = actingSessionOwner?() {
            guard agentMonitor?.agentTab(self, owner: owner, mayDownload: url) == true else {
                reportDialog(.downloadAsked(url), to: owner)
                return false
            }
            reportDialog(.downloadStarted(url), to: owner)
        }
        // The engine can report no current document while a link to an attachment navigates away.
        guard !hasPage, engineCommittedURL == nil else { return true }
        isDownloadOnly = true
        let downloads = !isRestored && !pageDownloads.isHeldUntilUserActs
        didOpenOnlyDownload?(downloads)
        return downloads
    }

    public func webContentsProcessDidTerminate(_ webContents: any EngineWebContents) {
        crashCount += 1
        hasCrashed = true
    }

    /// Swaps in another web contents: one from another engine, one that the engine made to load a page the old one cannot, or the page of a tab that had none. The old one stops reporting to the tab before the session closes it, and the tab keeps its title and icon until the new page reports its own, and its address unless the new web contents already has one, which it may have set before it reported to the tab.
    func replaceWebContents(with replacement: any EngineWebContents) {
        requestedEngineSwitch = nil
        awaitsPasskeyReturn = false
        pendingSiteRuleOpenings.removeAll()
        webContents.uiDelegate = nil
        webContents.navigationDelegate = nil
        webContents.pageScriptDelegate = nil
        // The old page's passkey request ends with it, though its end no longer reaches the tab.
        ownRequests.passkeyStepCount += 1
        ownRequests.isPasskeyRequestShown = false
        // So does its federated sign-in request.
        signInStepCount += 1
        isSignInRequestShown = false
        documentID = UUID()
        if isAudioMuted, replacement.canSetAudioMuted { replacement.setAudioMuted(true) }
        googleAccountRequest = googleAccounts?.takeRequest(for: replacement)
        webContents = replacement
        replacement.uiDelegate = self
        replacement.navigationDelegate = self
        replacement.pageScriptDelegate = self
        if let standIn = replacement as? UnloadedWebContents {
            standIn.storedSiteIcon = storedSiteIcon
            webContentsDidChangeURL(standIn)
            webContentsDidChangeTitle(standIn)
            webContentsDidChangeFavicon(standIn)
        } else if replacement.url != nil {
            webContentsDidChangeURL(replacement)
        }
        isLoading = replacement.isLoading
        canGoBack = replacement.canGoBack
        canGoForward = replacement.canGoForward
        audio.update(isAudible: replacement.isAudible, isMuted: replacement.isAudioMuted, holdsAudio: replacement.isCapturingMedia)
        lastTypedAt = nil
        answersBeforeUnloadWithStay = false
        hasCrashed = false
        isDownloadOnly = false
        engineCommittedURL = nil
        followCompatibilityMode(in: userDefaults)
    }

    /// Loads the crashed page's address again, which starts a new page process.
    public func reloadAfterCrash() {
        userDidNavigate()
        pendingCause = nil
        guard engineKind != .webKit, let url else { return webContents.navigationController.reload() }
        webContents.navigationController.load(URLRequest(url: url))
    }

    // MARK: JavaScript dialogs

    // A page's own dialogs show its words under its site, which a page cannot choose, so that a page cannot pass its dialog off as one from the app. The site is that of the document the main frame last committed, so that a page cannot show its dialog under the site of an address it starts to load. Words from a frame on another host, or from one without a host while the page has one, say so, so that an embedded page cannot pass its words off as the page's (`PromptSiteIdentity.embeddedFrame`).

    /// An agent's tab, and a user's tab while an in-app session that may act there acts in it, dismisses its page's alert at once and reports its text with the frame's origin (rule P10).
    public func webContents(_ webContents: any EngineWebContents, runJavaScriptAlert message: String, frameOrigin: URL?, completion: @escaping () -> Void) {
        if let owner = dialogOwnerID {
            reportDialog(.alertDismissed(message: message, frame: frameOrigin), to: owner)
            return completion()
        }
        showPrompt(TabPromptContent.alert(message: message, embeddedFrame: embeddedFrame(of: frameOrigin, in: webContents), identity: dialogIdentity(frameOrigin, in: webContents)), in: webContents) { _ in completion() }
    }

    /// The agent whose mode decides the page's dialogs and HTTP sign-ins (rule P9): the agent tab's owner, or the in-app session acting now in the user's tab that may act there, as in its own agent tabs.
    private var dialogOwnerID: UUID? {
        agentOwnerID ?? actingSessionOwner?()
    }

    /// What the owner's mode decides about the page's dialogs (rule P9): let the agent answer them without asking, close them without showing them (Read Only), or ask once about the agent's answer while the user's card shows (Ask Before Acting).
    private func dialogDecision(of owner: UUID?) -> AgentDecision? {
        guard let owner else { return nil }
        return agentMonitor?.agentTab(self, owner: owner, decides: .dialog)
    }

    private static func refuses(_ decision: AgentDecision?) -> Bool {
        if case .refuse = decision { return true }
        return false
    }

    private static func asks(_ decision: AgentDecision?) -> Bool {
        if case .ask = decision { return true }
        return false
    }

    /// Reports what a dialog did to the agent whose mode decided it.
    private func reportDialog(_ report: AgentTabReport, to owner: UUID?) {
        guard let owner else { return }
        agentMonitor?.agentTab(self, owner: owner, didReport: report)
    }

    /// A confirm follows the mode of the agent that decides the page's dialogs (rule P9), as `askPageQuestion` says; without one, the user answers on this card.
    public func webContents(_ webContents: any EngineWebContents, runJavaScriptConfirm message: String, frameOrigin: URL?, completion: @escaping (Bool) -> Void) {
        let card = TabPromptContent.confirm(message: message, embeddedFrame: embeddedFrame(of: frameOrigin, in: webContents), identity: dialogIdentity(frameOrigin, in: webContents))
        askPageQuestion(AgentWaitingDialog(kind: .confirm, message: message, frame: frameOrigin), card: card, kind: .pageConfirm, in: webContents, refused: false,
                        value: { $0.accepts }, cardValue: TabPromptContent.confirmResult, completion: completion)
    }

    /// Shows a page's text prompt under its committed site's identity, or hands it to the agent that decides the page's dialogs (rule P9), as `askPageQuestion` says. The agent's answer gives its text, or the prompt's default text when it gives none.
    public func webContents(_ webContents: any EngineWebContents, runJavaScriptPrompt message: String, defaultText: String?, frameOrigin: URL?, completion: @escaping (String?) -> Void) {
        let card = TabPromptContent.textInput(message: message, defaultText: defaultText, embeddedFrame: embeddedFrame(of: frameOrigin, in: webContents), identity: dialogIdentity(frameOrigin, in: webContents))
        askPageQuestion(AgentWaitingDialog(kind: .prompt, message: message, frame: frameOrigin, defaultText: defaultText), card: card, kind: .pageTextInput, in: webContents, refused: nil,
                        value: { $0.accepts ? ($0.text ?? defaultText ?? "") : nil }, cardValue: TabPromptContent.textInputResult, completion: completion)
    }

    /// Asks before the page is left. A page cannot choose this card's text, so the message is ignored, as in other browsers. Closing a background tab brings it forward so the question can show, unless the agent whose mode decides the page's dialogs answers it without a card; an agent's tab stays where it is (rule P9). Only Stay keeps the page, so a card that ends without the user, as when Arch quits, leaves it. An automatic unload stays without asking.
    public func webContents(_ webContents: any EngineWebContents, runBeforeUnloadPanel message: String, completion: @escaping (Bool) -> Void) {
        let popup = popup(of: webContents)
        if answersBeforeUnloadWithStay, popup == nil { return completion(false) }
        if agentOwnerID == nil, !isAgentDriven, popup == nil, dialogDecision(of: dialogOwnerID) != .allow { requestSelection?() }
        // Read Only leaves the page, as on a card that ends without the user.
        askPageQuestion(AgentWaitingDialog(kind: .leavePage, message: ""), card: TabPromptContent.leavePage(identity: pageIdentity(of: webContents)), kind: .leavePage, in: webContents,
                        refused: true, value: { $0.accepts }, cardValue: TabPromptContent.leavePageResult, completion: completion)
    }

    /// A confirm, prompt, or leave-page question under the mode of the agent that decides the page's dialogs (rule P9). Read Only closes it without a card as `refused`. Act in Agent Tabs and Always Allow show no card: the question waits for the agent's `answer_dialog` for `AgentWaitingDialog.defaultAnswerSeconds` seconds, then takes the default answer, accept or the prompt's default text, and the agent hears what was answered. Ask Before Acting shows the user's card as for any tab, and the agent may answer too, once the user allows its answer on a card in the panel. The first answer counts and ends the card. A later mode decides the question again (`agentModeDidChange(owner:)`): Read Only closes it, a mode that answers without a card starts the wait for the default answer of a question Ask Before Acting showed, its card staying until the first answer, and another mode leaves it waiting. Without an agent, the user's card shows.
    private func askPageQuestion<Value>(_ dialog: AgentWaitingDialog, card: PromptContent, kind: PromptKind, in webContents: any EngineWebContents, refused: Value,
                                        value: @escaping (AgentDialogAnswer) -> Value, cardValue: @escaping (PromptResponse) -> Value, completion: @escaping (Value) -> Void) {
        let owner = dialogOwnerID
        let decision = dialogDecision(of: owner)
        if Self.refuses(decision) {
            reportDialog(.dialogDismissed(dialog.kind, message: dialog.message, frame: dialog.frame), to: owner)
            return completion(refused)
        }
        let (token, answer) = answeredOnce(completion)
        var showsCard = false
        let showCard = { [weak self, weak webContents] in
            guard let self, let webContents, !showsCard else { return }
            showsCard = true
            self.showPrompt(card, in: webContents) { answer(cardValue($0)) }
        }
        var waiting = dialog
        var timerStarted = false
        // The wait's end decides again: the mode that answers without a card gives the default answer, and Ask Before Acting, lowered to meanwhile, shows the user's card unless it shows already.
        let startTimer = { [weak self, weak webContents] in
            guard let self, !timerStarted, let owner else { return }
            timerStarted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + AgentWaitingDialog.defaultAnswerSeconds) { [weak self, weak webContents] in
                guard let self, self.agentDialog?.token == token else { return }
                let now = self.dialogDecision(of: owner)
                if now == .allow {
                    let fallback = AgentDialogAnswer(accepts: true)
                    self.reportDialog(.dialogAnswered(waiting, fallback, byAgent: false), to: owner)
                    answer(value(fallback))
                    // The user's card, which shows when Ask Before Acting was raised meanwhile, goes with the answer.
                    if showsCard, let webContents { self.dismissCards(kind, of: webContents) }
                } else if Self.asks(now) {
                    showCard()
                }
            }
        }
        awaitMode(token, owner: owner, kind: kind, in: webContents) { [weak self] decision in
            guard let self else { return false }
            if Self.refuses(decision) {
                self.reportDialog(.dialogDismissed(dialog.kind, message: dialog.message, frame: dialog.frame), to: owner)
                answer(refused)
                return true
            }
            // Ask Before Acting raised to a mode that answers without a card: the question now takes the default answer at the wait's end unless the agent, or the user on the card that shows, answers first.
            if decision == .allow, !timerStarted, let owner, var current = self.agentDialog, current.token == token {
                waiting.defaultAfter = AgentWaitingDialog.defaultAnswerSeconds
                current.dialog = waiting
                self.agentDialog = current
                self.reportDialog(.dialogForAgent(waiting), to: owner)
                startTimer()
            }
            return false
        }
        guard let owner, decision == .allow || Self.asks(decision) else {
            reportDialog(.dialogWaiting(dialog.kind, message: dialog.message, frame: dialog.frame), to: owner)
            return showCard()
        }
        if decision == .allow { waiting.defaultAfter = AgentWaitingDialog.defaultAnswerSeconds }
        agentDialog = (token, owner, waiting, { [weak self, weak webContents] reply in
            self?.reportDialog(.dialogAnswered(waiting, reply, byAgent: true), to: owner)
            answer(value(reply))
            if let self, let webContents { self.dismissCards(kind, of: webContents) }
            return true
        })
        reportDialog(.dialogForAgent(waiting), to: owner)
        guard decision == .allow else { return showCard() }
        startTimer()
    }

    public func webContentsDidCancelDialogs(_ webContents: any EngineWebContents) {
        if let popup = popup(of: webContents) { return popup.dismissPrompts?(\.isPageDialog) ?? () }
        didCancelDialogs?()
    }

    // MARK: File choosers

    /// The session answers every chooser, and in an agent tab asks the agent monitor first, whatever started it, including a DOM `click()` from the agents' world (rule P7).
    public func webContents(_ webContents: any EngineWebContents, runFileChooser request: EngineFileChooserRequest, completion: @escaping ([URL]?) -> Void) {
        // A popup's chooser shows over the popup, or goes to the agent that decides the tab's, keyed by the popup's page (`BrowserSession.chooseFiles(_:ofPopup:completion:)`).
        if let popup = popup(of: webContents) {
            guard let choose = popup.chooseFiles else { return completion(nil) }
            return choose(request, completion)
        }
        guard let chooseFiles else { return completion(nil) }
        chooseFiles(request, completion)
    }

    // MARK: Context menus

    /// Builds the same menu on both engines, in the composition, order, titles, and symbols of WebKit's own menu: the sections of the items the engine hands (`PageContextMenuSections`) with the tab's own between them, separated by lines: spelling suggestions; Ignore and Learn Spelling; Open Link, Open Link in New Tab, Open in Peek, Download Linked File, and Copy Link; Open Image in New Tab, Download Image, Copy Image, Copy Subject, Copy Text in Image (once VisionKit finds text), and Copy Image Address; the media controls; Copy, Open in New Tab, and Download for the media's address; Look Up and Translate; Search with and Ask About Selection; editing, or Copy and Copy Link with Highlight; the field's text submenus; Share…; and Speech outside a field. Back (when the page can go back), Forward (when it can go forward), and Reload show only when none of those apply. The plugins' items follow.
    public func webContents(_ webContents: any EngineWebContents, willShowContextMenuFor element: EngineContextMenuElement, menu: NSMenu) {
        let handed = PageContextMenuSections(takingItemsOf: menu, for: element)
        var sections = [handed.suggestions, handed.spelling]
        // WebKit puts a link's items before the selection's in a field; outside one, a click on a link or image gets no selection items.
        if let link = element.linkURL {
            sections.append([openLinkItem(link), newTabItem(localized("Open Link in New Tab"), PageContextMenuItem.openLinkInNewTab, for: link), peekItem(for: link),
                             downloadItem(localized("Download Linked File"), PageContextMenuItem.downloadLinkedFile, for: link),
                             copyItem(localized("Copy Link"), PageContextMenuItem.copyLink, link)].compactMap { $0 })
        }
        if let image = element.imageURL {
            sections.append([newTabItem(localized("Open Image in New Tab"), PageContextMenuItem.openImageInNewTab, for: image),
                             downloadItem(localized("Download Image"), PageContextMenuItem.downloadImage, for: image), handed.copyImage, handed.copySubject, handed.copyTextInImage,
                             copyItem(localized("Copy Image Address"), PageContextMenuItem.copyImageAddress, image)].compactMap { $0 })
        }
        sections.append(handed.media)
        if let media = element.media, let address = element.mediaURL {
            let video = media.kind == .video
            sections.append([copyItem(video ? localized("Copy Video Address") : localized("Copy Audio Address"), PageContextMenuItem.copyMediaAddress, address),
                             newTabItem(video ? localized("Open Video in New Tab") : localized("Open Audio in New Tab"), PageContextMenuItem.openMediaInNewTab, for: address),
                             media.canSave ? downloadItem(video ? localized("Download Video") : localized("Download Audio"), PageContextMenuItem.downloadMedia, for: address) : nil,
                            ].compactMap { $0 })
        }
        sections.append(handed.lookUp)
        // The selection's items need a selection for which WebKit's menu offers them: not in a password field, and outside a field not on a link, image, or media.
        let selection = EngineTextMenuItems.selection(of: element)
        var search: [NSMenuItem] = []
        if let selection, let searchInNewTab {
            search.append(Self.menuItem(localized("Search with \(SearchEngine.current.title)"), PageContextMenuItem.searchWeb) { searchInNewTab(selection) })
        }
        // Text in a field is never sent, so the question needs a selection outside one. The question goes out under the page's site, so a selection in a frame inside the page, which can come from another site, gets none.
        if let selection, !element.isEditable, element.isInMainFrame, let sourceURL = url, let askAboutSelection, canAskAboutSelection?() == true {
            let sourceDocument = documentID
            search.append(Self.menuItem(localized("Ask About Selection\u{2026}"), PageContextMenuItem.askAboutSelection) { [weak self] in
                guard self?.documentID == sourceDocument else { return }
                askAboutSelection(selection, sourceURL)
            })
        }
        sections.append(search)
        var editing = handed.editing
        // A link to the page that scrolls to the selection and marks it (a text fragment), for a selection in the page itself.
        if let selection, !element.isEditable, element.isInMainFrame, let highlight = Self.linkWithHighlight(to: url, quoting: selection) {
            editing.append(copyItem(localized("Copy Link with Highlight"), PageContextMenuItem.copyLinkWithHighlight, highlight))
        }
        sections += [editing, handed.fieldSubmenus, handed.share, handed.speech]
        if sections.allSatisfy(\.isEmpty) {
            // WebKit shows Back and Forward only when the page can go that way.
            var navigation: [NSMenuItem] = []
            if webContents.canGoBack {
                navigation.append(Self.menuItem(localized("Back"), PageContextMenuItem.back) { [weak self, weak webContents] in
                    self?.pendingCause = nil
                    webContents?.navigationController.goBack()
                })
            }
            if webContents.canGoForward {
                navigation.append(Self.menuItem(localized("Forward"), PageContextMenuItem.forward) { [weak self, weak webContents] in
                    self?.pendingCause = nil
                    webContents?.navigationController.goForward()
                })
            }
            navigation.append(Self.menuItem(localized("Reload"), PageContextMenuItem.reload) { [weak self, weak webContents] in
                self?.pendingCause = nil
                webContents?.navigationController.reload()
            })
            sections = [navigation]
        }
        PageContextMenuSections.show(sections, in: menu)
        addPluginMenuItems?(element, menu)
    }

    /// The page's address with a text fragment (`#:~:text=`), which both engines scroll to and mark: the whole selection up to ten words, or its first and last five words. Nil for a page that is not on the web.
    static func linkWithHighlight(to page: URL?, quoting text: String) -> URL? {
        guard let page, ["http", "https"].contains(page.scheme?.lowercased() ?? ""),
              var components = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return nil }
        // The directive's own separators, `-`, `,`, and `&`, are escaped in the text.
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.remove(charactersIn: "-,&")
        func encoded(_ words: [String]) -> String {
            let text = words.joined(separator: " ")
            return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        }
        let directive = words.count <= 10 ? encoded(words) : encoded(Array(words.prefix(5))) + "," + encoded(Array(words.suffix(5)))
        components.fragment = nil
        guard let address = components.url?.absoluteString else { return nil }
        return URL(string: address + "#:~:text=" + directive)
    }

    private static func menuItem(_ title: String, _ identifier: NSUserInterfaceItemIdentifier, handler: @escaping () -> Void) -> NSMenuItem {
        let item = EngineActionMenuItem(title, handler: handler)
        item.identifier = identifier
        return item
    }

    /// Opens a web link in this tab, as a click on it would.
    private func openLinkItem(_ url: URL) -> NSMenuItem? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return Self.menuItem(localized("Open Link"), PageContextMenuItem.openLink) { [weak self] in
            guard let self else { return }
            self.pendingCause = nil
            self.webContents.navigationController.load(URLRequest(url: url))
        }
    }

    /// Only web addresses open in a tab; a link for another app offers just Copy Link.
    private func newTabItem(_ title: String, _ identifier: NSUserInterfaceItemIdentifier, for url: URL) -> NSMenuItem? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return Self.menuItem(title, identifier) { [weak self] in self?.openURLInNewTab?(url) }
    }

    private func peekItem(for url: URL) -> NSMenuItem? {
        guard !isPrivate, agentOwnerID == nil, previewLink != nil,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return Self.menuItem(localized("Open in Peek"), PageContextMenuItem.openInPeek) { [weak self] in self?.previewLink?(url) }
    }

    /// Offers an explicit download for an HTTP link, image, or media in the context menu.
    private func downloadItem(_ title: String, _ identifier: NSUserInterfaceItemIdentifier, for url: URL) -> NSMenuItem? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return Self.menuItem(title, identifier) { [weak self] in
            self?.renewPageClickForMenuDownload()
            self?.download(url, savingPage: false)
        }
    }

    private func copyItem(_ title: String, _ identifier: NSUserInterfaceItemIdentifier, _ url: URL) -> NSMenuItem {
        Self.menuItem(title, identifier) { Self.copyToPasteboard(url) }
    }

    /// Downloads the address for the user through the tab's engine. Saving the page asks where to save it, unless `destination` names the file, as an agent's `save_page` does.
    func download(_ url: URL, savingPage: Bool, to destination: URL? = nil) {
        userDownloadRequests.append((url, savingPage, destination))
        webContents.download(url)
    }

    /// Takes the user's request that the download answers, matched by the address the download was requested at, and returns whether it saves the page and the file it names; nil when the user asked for no such download. The latest request goes first: one whose server never answered stays until the tab commits another document, and must not take the next one's download.
    func takeUserDownloadRequest(for item: any EngineDownloadItem) -> (savesPage: Bool, destination: URL?)? {
        guard item.webContents === webContents,
              let index = userDownloadRequests.lastIndex(where: { $0.url == item.requestURL || $0.url == item.sourceURL }) else { return nil }
        let request = userDownloadRequests.remove(at: index)
        return (request.savesPage, request.destination)
    }

    /// Puts the address on the pasteboard as a URL and as text, for Copy Link, Copy Image Address, and Copy Address.
    static func copyToPasteboard(_ url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .URL)
        item.setString(url.absoluteString, forType: .string)
        pasteboard.writeObjects([item])
    }

    // MARK: Links for other apps

    /// An agent's tab hands a link to another app only after the user allows it on a card in the agent panel, which names the app (rule P11).
    public func webContents(_ webContents: any EngineWebContents, openExternally url: URL, isUserInitiated: Bool) {
        if agentOwnerID != nil { return reportToAgent(.externalAppAsked(url)) }
        if isUserInitiated { forgetExternalAppDecline() }
        offerExternalApp(for: url, from: webContents)
    }

    /// The user asked for the next page, as by typing its address, so a site's earlier decline no longer applies.
    func forgetExternalAppDecline() {
        ownRequests.declinedExternalAppSite = nil
    }

    /// The site the download gate compares: the exact host, or the scheme for a page without one.
    private static func site(of url: URL?) -> String? {
        guard let url else { return nil }
        return url.host ?? "\(url.scheme ?? ""):"
    }

    /// The site a declined request to open another app holds for: the host as `SiteEquivalents` compares sites, or the scheme for a page without one.
    nonisolated static func declineSite(of url: URL?) -> String? {
        guard let url else { return nil }
        return SiteEquivalents.canonicalSite(of: url) ?? "\(url.scheme ?? ""):"
    }

    /// Asks before a page hands a link to another app, with the app's name and icon, then opens the link there. Nothing happens without an app for the link. One question shows at a time, and a site the user said no to asks no more.
    private func offerExternalApp(for url: URL, from webContents: any EngineWebContents) {
        let pageURL = pageURL(of: webContents)
        let requests = requests(of: webContents)
        guard !requests.isOfferingExternalApp, requests.declinedExternalAppSite == nil || requests.declinedExternalAppSite != Self.declineSite(of: pageURL),
              let appURL = NSWorkspace.shared.urlForApplication(toOpen: url) else { return }
        requests.isOfferingExternalApp = true
        let appName = FileManager.default.displayName(atPath: appURL.path).replacingOccurrences(of: ".app", with: "")
        let content = TabPromptContent.openInApp(appName: appName, appIcon: NSWorkspace.shared.icon(forFile: appURL.path),
                                                 hasHost: pageURL?.host?.isEmpty == false, identity: pageIdentity(of: webContents))
        let pageSite = Self.declineSite(of: pageURL)
        showPrompt(content, in: webContents) { [weak self, weak webContents] response in
            requests.isOfferingExternalApp = false
            switch TabPromptContent.openInAppResult(response) {
            case .open:
                NSWorkspace.shared.open(url)
            case .decline:
                // Only Cancel, clicked or through Escape, counts as an answer; a card that ended without the user, as for an engine switch, does not.
                if let self, let webContents, Self.declineSite(of: self.pageURL(of: webContents)) == pageSite { requests.declinedExternalAppSite = pageSite }
            case .none:
                break
            }
        }
    }

    // MARK: HTTP authentication

    /// Asks for a user name and password for a site or proxy, in a card whose password field is secure. The user's answer lasts for this app session only and is never saved. In an agent's tab, and in a user's tab while an in-app session that may act there acts in it, the agent hears that the question waits (rule P9); where the session's mode lets the agent answer dialogs, in Ask Before Acting once the user allows the answer on a card in the panel, the agent may answer it with `answer_sign_in`, or cancel it with `answer_dialog`, before the user does (`answerAgentSignIn`), and the first answer counts. The agent's answer lasts for its session at most (`AgentSignIns`): a later challenge of the same space where the same agent may answer gets it again without a card, unless the challenge says that an earlier answer failed.
    public func webContents(_ webContents: any EngineWebContents, didReceiveAuthenticationChallenge challenge: URLAuthenticationChallenge, completion: @escaping (URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let owner = dialogOwnerID
        let decision = dialogDecision(of: owner)
        // A remembered answer counts only while the owner's mode lets the agent answer now.
        let forAgent = decision == .allow || Self.asks(decision)
        if let owner, forAgent, let agentSignIns {
            if challenge.previousFailureCount > 0 {
                agentSignIns.forget(space, owner: owner)
            } else if let credential = agentSignIns.credential(for: space, owner: owner) {
                agentSignIns.didAnswer(for: owner, in: self)
                return completion(credential)
            }
        }
        let (token, answerOnce) = answeredOnce { [weak self] (credential: URLCredential?) in
            self?.agentSignIn = nil
            completion(credential)
        }
        // answer_dialog cancels the sign-in; only answer_sign_in gives a user name and password.
        let cancelling = { [weak self, weak webContents] (_: AgentDialogAnswer) -> Bool in
            answerOnce(nil)
            if let self, let webContents { self.dismissCards(.signIn, of: webContents) }
            return true
        }
        let dialog = AgentWaitingDialog(kind: .signInForAgent, message: space.host, canAccept: false)
        if let owner, forAgent {
            agentSignIn = (space, owner, answerOnce)
            agentDialog = (token, owner, dialog, cancelling)
            reportDialog(.dialogWaiting(.signInForAgent, message: space.host), to: owner)
        } else {
            reportDialog(.dialogWaiting(.signIn, message: space.host), to: owner)
        }
        // The card waits for the user in every mode; a later mode decides only whether the agent may answer it too, as on its arrival.
        awaitMode(token, owner: owner, kind: .signIn, in: webContents) { [weak self] decision in
            guard let self, let owner else { return false }
            let forAgent = decision == .allow || Self.asks(decision)
            if forAgent != (self.agentSignIn != nil) {
                self.agentSignIn = forAgent ? (space, owner, answerOnce) : nil
                if forAgent { self.agentDialog = (token, owner, dialog, cancelling) } else if self.agentDialog?.token == token { self.agentDialog = nil }
                self.reportDialog(.dialogWaiting(forAgent ? .signInForAgent : .signIn, message: space.host), to: owner)
            }
            return false
        }
        let isOwnPage = popup(of: webContents) == nil
        let identity = PromptSiteIdentity.signIn(space, tabURL: pageURL(of: webContents), favicon: isOwnPage ? favicon : nil)
        let content = TabPromptContent.signIn(space, proposedUser: challenge.proposedCredential?.user, failed: challenge.previousFailureCount > 0, identity: identity)
        showPrompt(content, in: webContents) { answerOnce(TabPromptContent.signInCredential($0)) }
    }

    // MARK: Passkeys

    /// Shows a step of the page's passkey request on the Chromium engine in a card under the page's identity, in place of the step before. A PIN the card's own check refuses shows the step again with what was wrong. The card ends with the request; one that ends without the user, as when the tab closes or its page is replaced, cancels the request. Read Only cancels the request without showing it. In other modes the card shows, and the agent whose mode decides the page's dialogs hears of the request and of each step with choices, and may answer the step with `answer_dialog` before the user does, in Ask Before Acting once the user allows the answer on a card in the panel (rule P9): it cancels the request, picks one of the step's choices, or moves a WebKit tab to Chromium for it. User verification that the chosen authenticator then asks for, such as Touch ID or a security key's touch, is the authenticator's own. The tab takes every step.
    public func webContents(_ webContents: any EngineWebContents, showPasskeyStep step: EnginePasskeyStep, answer: @escaping (EnginePasskeyAnswer) -> Void) -> Bool {
        let requests = requests(of: webContents)
        requests.passkeyStepCount += 1
        endPasskeyPrompts(of: webContents)
        let owner = dialogOwnerID
        let isOwnPage = webContents === self.webContents
        if isOwnPage, !requests.isPasskeyRequestShown {
            awaitsPasskeyReturn = false
            passkeyRequestCancelled = false
        }
        if Self.refuses(dialogDecision(of: owner)) {
            if isOwnPage { passkeyRequestCancelled = true }
            requests.isPasskeyRequestShown = false
            reportDialog(.dialogDismissed(.passkey, message: step.relyingPartyID), to: owner)
            answer(.cancel)
            return true
        }
        let isNewRequest = !requests.isPasskeyRequestShown
        requests.isPasskeyRequestShown = true
        offerPasskeyStep(step, isNewRequest: isNewRequest, owner: owner, count: requests.passkeyStepCount, in: webContents, answer: answer)
        // Lowered to Read Only, the request is cancelled as on its arrival: the step's card ends, which cancels it, and the agent can no longer answer it. The other modes leave the card and the agent's answer as they were.
        awaitMode(UUID(), owner: owner, kind: .passkey, in: webContents) { [weak self] decision in
            guard Self.refuses(decision) else { return false }
            if self?.agentDialog?.dialog.kind == .passkey { self?.agentDialog = nil }
            self?.reportDialog(.dialogDismissed(.passkey, message: step.relyingPartyID), to: owner)
            return true
        }
        showPasskeyStep(step, problem: nil, count: requests.passkeyStepCount, in: webContents, answer: answer)
        return true
    }

    /// Lets the agent answer the passkey step where its mode lets it answer dialogs, and tells it of a new request, or of a step whose choices differ from the one before.
    private func offerPasskeyStep(_ step: EnginePasskeyStep, isNewRequest: Bool, owner: UUID?, count: Int, in webContents: any EngineWebContents, answer: @escaping (EnginePasskeyAnswer) -> Void) {
        let decision = dialogDecision(of: owner)
        let previous = agentDialog?.dialog.kind == .passkey ? agentDialog?.dialog : nil
        if agentDialog?.dialog.kind == .passkey { agentDialog = nil }
        guard let owner, decision == .allow || Self.asks(decision) else {
            if isNewRequest { reportDialog(.dialogWaiting(.passkey, message: step.relyingPartyID), to: owner) }
            return
        }
        let movesToChromium = step.kind == .unavailable && webContents === self.webContents && !isPrivate && handPasskeyToChromium != nil
        let choices = movesToChromium ? ["Continue in Chromium"] : Self.passkeyChoiceNames(step)
        // A PIN, a security key's touch, a phone's scan, and a wait offer no answer but cancelling: they need the key or the device itself.
        let dialog = AgentWaitingDialog(kind: .passkey, message: step.relyingPartyID, choices: choices, canAccept: !choices.isEmpty)
        let requests = requests(of: webContents)
        agentDialog = (UUID(), owner, dialog, { [weak self, weak webContents] reply in
            guard let self, let webContents, requests.passkeyStepCount == count else { return false }
            if reply.accepts, movesToChromium {
                guard self.handPasskeyToChromium?() == true else { return false }
                self.reportDialog(.dialogAnswered(dialog, reply, byAgent: true), to: owner)
                return true
            }
            // The step's card ends without answering again.
            requests.passkeyStepCount += 1
            self.agentDialog = nil
            self.endPasskeyPrompts(of: webContents)
            self.reportDialog(.dialogAnswered(dialog, reply, byAgent: true), to: owner)
            if reply.accepts, let choice = reply.choice ?? (dialog.choices.count == 1 ? 0 : nil) {
                answer(.select(choice))
            } else {
                if !reply.accepts, webContents === self.webContents { self.passkeyRequestCancelled = true }
                requests.isPasskeyRequestShown = false
                answer(.cancel)
            }
            return true
        })
        if isNewRequest || previous?.choices != choices { reportDialog(.dialogForAgent(dialog), to: owner) }
    }

    /// The names of a passkey step's choices, as the agent reads them.
    private static func passkeyChoiceNames(_ step: EnginePasskeyStep) -> [String] {
        guard step.kind == .selectAccount || step.kind == .selectMechanism else { return [] }
        return step.choices.map { choice in
            switch choice.kind {
            case .passkey: "A passkey for \(choice.name)" + (choice.store == .iCloudKeychain ? " in iCloud Keychain" : choice.store == .device ? " on a phone or tablet" : "")
            case .password: "The saved password for \(choice.name)"
            case .securityKey: "A security key"
            case .device: "A phone or tablet"
            case .browserProfile: "A passkey in this browser profile"
            case .iCloudKeychain: "iCloud Keychain"
            case .cloudService, .other: choice.name
            }
        }
    }

    public func webContentsDidEndPasskeyRequest(_ webContents: any EngineWebContents) {
        if agentDialog?.dialog.kind == .passkey { agentDialog = nil }
        let requests = requests(of: webContents)
        requests.passkeyStepCount += 1
        requests.isPasskeyRequestShown = false
        endPasskeyPrompts(of: webContents)
        // A request that the tab moved to Chromium for and that nobody cancelled finished: the tab goes back once the page that it leads to loads, or after two seconds for a page that loads nothing after it.
        guard webContents === self.webContents, webContents.engineKind == .chromium, passkeyReturnEngine != nil, !passkeyRequestCancelled else { return }
        awaitsPasskeyReturn = true
        let count = requests.passkeyStepCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak webContents] in
            guard let self, self.webContents === webContents, self.ownRequests.passkeyStepCount == count else { return }
            self.returnFromPasskeyWhenIdle()
        }
    }

    /// Moves the tab back to the engine it left for a passkey, once nothing loads, with the cookies the sign-in set.
    private func returnFromPasskeyWhenIdle() {
        guard awaitsPasskeyReturn, !passkeyRequestCancelled, !ownRequests.isPasskeyRequestShown,
              !webContents.isLoading, webContents.engineKind == .chromium, let engine = passkeyReturnEngine else { return }
        awaitsPasskeyReturn = false
        passkeyReturnEngine = nil
        returnFromPasskey?(engine)
    }

    /// Ends the passkey cards of the page that asks: the tab's own, or a popup's on its card.
    private func endPasskeyPrompts(of webContents: any EngineWebContents) {
        modeQuestions = modeQuestions.filter { $0.value.kind != .passkey }
        if let popup = popup(of: webContents) { return popup.dismissPrompts?({ $0 == .passkey }) ?? () }
        endPasskeyPrompts?()
    }

    private func showPasskeyStep(_ step: EnginePasskeyStep, problem: TabPromptContent.PasskeyPINProblem?, count: Int, in webContents: any EngineWebContents, answer: @escaping (EnginePasskeyAnswer) -> Void) {
        let requests = requests(of: webContents)
        // Only the tab's own page, outside a private window whose sign-in would not come back, can move to Chromium for the passkey.
        let offersChromium = step.kind == .unavailable && webContents === self.webContents && !isPrivate && handPasskeyToChromium != nil
        showPrompt(TabPromptContent.passkey(step, problem: problem, identity: pageIdentity(of: webContents), offersChromium: offersChromium), in: webContents) { [weak self, weak webContents] response in
            guard let self, let webContents, requests.passkeyStepCount == count else { return }
            // The user's answer is the step's, so the agent's can no longer be.
            if self.agentDialog?.dialog.kind == .passkey { self.agentDialog = nil }
            // A card that ends without the user cancels the request, so the next request is new to an agent.
            if response == .dismissed { requests.isPasskeyRequestShown = false }
            if let problem = TabPromptContent.passkeyPINProblem(response, step: step) {
                return self.showPasskeyStep(step, problem: problem, count: count, in: webContents, answer: answer)
            }
            // The page that asked goes away with the move, so its request needs no answer.
            if offersChromium, TabPromptContent.passkeyChoosesChromium(response), self.handPasskeyToChromium?() == true { return }
            let engineAnswer = TabPromptContent.passkeyAnswer(response)
            if engineAnswer == .cancel, webContents === self.webContents { self.passkeyRequestCancelled = true }
            answer(engineAnswer)
        }
    }

    // MARK: Federated sign-in

    /// Shows a step of the page's federated sign-in request (FedCM) on the Chromium engine in a card under the page's identity, in place of the step before. A request that the user's click on the page's button started dims the page as other prompts do; one that the page started by itself, as it loads, shows at the pane's top trailing corner and leaves the page working (`PromptContent.blocksPage`). Signing in to another account of a provider opens the provider's page in a popup and shows the step again, so the user may still choose an account. The card ends with the request. The user closing it ends the request as a close, after which the engine holds back a site that asked by itself for a while, except for the error step, which closes as acknowledged, and the step that signs in by itself, which only hides; one that ends without the user, as when the tab closes or its page is replaced, dismisses the request without holding the site back. Read Only declines every step without showing it, the one that signs in by itself included, which ends the request without holding the site back; in other modes the card shows, and the agent whose mode decides the page's dialogs hears of the request and may answer each step with `answer_dialog` before the user does, in Ask Before Acting once the user allows the answer on a card in the panel (rule P9): it signs in with one of the accounts, signs in to the provider where no account is signed in, or cancels the request.
    public func webContents(_ webContents: any EngineWebContents, showSignInStep step: EngineSignInStep, answer: @escaping (EngineSignInAnswer) -> Void) -> Bool {
        signInStepCount += 1
        endSignInPrompts?()
        let owner = dialogOwnerID
        if Self.refuses(dialogDecision(of: owner)) {
            isSignInRequestShown = false
            reportDialog(.dialogDismissed(.federatedSignIn, message: step.relyingParty), to: owner)
            return false
        }
        let isNewRequest = !isSignInRequestShown
        isSignInRequestShown = true
        offerSignInStep(step, isNewRequest: isNewRequest, owner: owner, count: signInStepCount, answer: answer)
        showSignInStep(step, count: signInStepCount, answer: answer)
        return true
    }

    /// Lets the agent answer the federated sign-in step where its mode lets it answer dialogs, and tells it of a new request, or of a step whose accounts differ from the one before.
    private func offerSignInStep(_ step: EngineSignInStep, isNewRequest: Bool, owner: UUID?, count: Int, answer: @escaping (EngineSignInAnswer) -> Void) {
        let decision = dialogDecision(of: owner)
        let previous = agentDialog?.dialog.kind == .federatedSignIn ? agentDialog?.dialog : nil
        if agentDialog?.dialog.kind == .federatedSignIn { agentDialog = nil }
        guard let owner, decision == .allow || Self.asks(decision) else {
            if isNewRequest { reportDialog(.dialogWaiting(.federatedSignIn, message: step.relyingParty), to: owner) }
            return
        }
        let accounts: [String] = step.kind == .accounts ? step.accounts.map { account in
            let provider = step.providers.indices.contains(account.provider) ? " with \(step.providers[account.provider].name)" : ""
            return "\(account.name) (\(account.identifier))\(provider)"
        } : []
        // An account to choose, or a provider to sign in to where none is signed in; the other steps can only be cancelled.
        let canAccept = !accounts.isEmpty || (step.kind == .signedOut && step.providers.first?.canSignIn == true)
        let dialog = AgentWaitingDialog(kind: .federatedSignIn, message: step.relyingParty, choices: accounts, canAccept: canAccept)
        agentDialog = (UUID(), owner, dialog, { [weak self] reply in
            guard let self, self.signInStepCount == count else { return false }
            let engineAnswer: EngineSignInAnswer
            if !reply.accepts {
                engineAnswer = .cancel
            } else if step.kind == .signedOut {
                engineAnswer = .signIn(provider: 0)
            } else if let choice = reply.choice ?? (accounts.count == 1 ? 0 : nil) {
                engineAnswer = .selectAccount(choice)
            } else {
                return false
            }
            // The step's card ends without answering again; signing in to the provider shows the step again, as the card does.
            self.signInStepCount += 1
            self.agentDialog = nil
            self.endSignInPrompts?()
            if !reply.accepts { self.isSignInRequestShown = false }
            self.reportDialog(.dialogAnswered(dialog, reply, byAgent: true), to: owner)
            answer(engineAnswer)
            return true
        })
        // The same accounts again, as after the user signed in to a provider on the card, are nothing new to the agent.
        if isNewRequest || (previous.map { $0.choices != accounts } ?? false) { reportDialog(.dialogForAgent(dialog), to: owner) }
    }

    public func webContentsDidEndSignInRequest(_ webContents: any EngineWebContents) {
        if agentDialog?.dialog.kind == .federatedSignIn { agentDialog = nil }
        signInStepCount += 1
        isSignInRequestShown = false
        endSignInPrompts?()
    }

    private func showSignInStep(_ step: EngineSignInStep, count: Int, answer: @escaping (EngineSignInAnswer) -> Void) {
        showPrompt(TabPromptContent.signIn(step, identity: pageIdentity), in: self.webContents) { [weak self] response in
            guard let self, self.signInStepCount == count else { return }
            // The user's answer is the step's, so the agent's can no longer be, until the step shows again.
            if self.agentDialog?.dialog.kind == .federatedSignIn { self.agentDialog = nil }
            // A card that ends without the user dismisses the request, so the next request is new to an agent.
            if response == .dismissed { self.isSignInRequestShown = false }
            let reply = TabPromptContent.signInAnswer(response)
            answer(reply)
            // The accounts stay on offer while the provider's page signs in to another account.
            if case .signIn = reply, step.kind == .accounts {
                self.offerSignInStep(step, isNewRequest: false, owner: self.dialogOwnerID, count: count, answer: answer)
                self.showSignInStep(step, count: count, answer: answer)
            }
        }
    }

    // MARK: Mode changes

    /// A page question that an agent's mode left to the user (P8, P9): whose mode decides it, about what, and how it ends under a new decision.
    private struct ModeQuestion {
        let owner: UUID
        let step: AgentPolicyStep
        let kind: PromptKind
        /// Ends the question as the decision says, and says whether it ended.
        let decide: (AgentDecision) -> Bool
        /// Ends the question's card, once every question has been decided.
        let dismissCard: () -> Void
    }

    /// The owner's mode changed (docs/agents.md, Modes): each page question its mode left to the user is decided again as on its arrival. A question the new mode accepts, grants, or refuses ends with that answer and its card goes; one the new mode still leaves to the user waits.
    func agentModeDidChange(owner: UUID) {
        var ended: [() -> Void] = []
        for (id, question) in modeQuestions where question.owner == owner {
            guard let decision = agentMonitor?.agentTab(self, owner: owner, decides: question.step), question.decide(decision) else { continue }
            modeQuestions[id] = nil
            ended.append(question.dismissCard)
        }
        // A card's completion that runs as it goes finds its question already answered.
        ended.forEach { $0() }
    }

    /// A completion that runs once, the first answer counting, with the token under which a later mode may answer it (`awaitMode`).
    private func answeredOnce<Value>(_ completion: @escaping (Value) -> Void) -> (UUID, (Value) -> Void) {
        let token = UUID()
        var isAnswered = false
        return (token, { [weak self] value in
            guard !isAnswered else { return }
            isAnswered = true
            self?.modeQuestions[token] = nil
            if self?.agentDialog?.token == token { self?.agentDialog = nil }
            completion(value)
        })
    }

    /// Keeps the question that `owner`'s mode left to the user, for a later mode to decide; nothing without an owner.
    private func awaitMode(_ token: UUID, owner: UUID?, step: AgentPolicyStep = .dialog, kind: PromptKind, in webContents: any EngineWebContents, decide: @escaping (AgentDecision) -> Bool) {
        guard let owner else { return }
        let page = popup(of: webContents)
        modeQuestions[token] = ModeQuestion(owner: owner, step: step, kind: kind, decide: decide) { [weak self, weak page] in
            if let page { return page.dismissPrompts?({ $0 == kind }) ?? () }
            self?.dismissPromptKinds?({ $0 == kind })
        }
    }

    /// The page question that waits for the agent's answer, if any (rule P9).
    var waitingAgentDialog: AgentWaitingDialog? { agentDialog?.dialog }

    /// Gives the agent's answer to the page question that waits for it; false when none waits or the answer does not fit it, as accepting a step that offers nothing to accept.
    func answerAgentDialog(_ answer: AgentDialogAnswer) -> Bool {
        guard let agentDialog else { return false }
        if answer.accepts, !agentDialog.dialog.canAccept { return false }
        if let choice = answer.choice, !agentDialog.dialog.choices.indices.contains(choice) { return false }
        return agentDialog.answer(answer)
    }

    /// Ends the tab's own cards of `kind`, or a popup's when `webContents` is its page.
    private func dismissCards(_ kind: PromptKind, of webContents: any EngineWebContents) {
        if let page = popup(of: webContents) { return page.dismissPrompts?({ $0 == kind }) ?? () }
        dismissPromptKinds?({ $0 == kind })
    }

    /// Answers the waiting HTTP sign-in with the agent's user name and password, for the agent's session at most (`AgentSignIns`); false when none waits for the agent.
    func answerAgentSignIn(user: String, password: String) -> Bool {
        guard let agentSignIn else { return false }
        let credential = AgentSignIns.credential(user: user, password: password)
        agentSignIns?.remember(credential, for: agentSignIn.space, owner: agentSignIn.owner)
        agentSignIns?.didAnswer(for: agentSignIn.owner, in: self)
        agentSignIn.answer(credential)
        return true
    }

    /// The tab's page as the asker of its own prompts.
    private var pageIdentity: PromptIdentity {
        PromptSiteIdentity.make(for: url, in: self)
    }

    /// The popup in Peek that the tab's page opened (`PagePreview.hostTab`) when `webContents` is its page, or nil for the tab's own page. A popup asks under its own site, on its own card over the panel, by the tab's rules.
    private func popup(of webContents: any EngineWebContents) -> PagePreview? {
        guard webContents !== self.webContents, let popup = webContents.uiDelegate as? PagePreview, popup.hostTab === self else { return nil }
        return popup
    }

    /// The request state of the page that asks: the tab's own, or a popup's.
    private func requests(of webContents: any EngineWebContents) -> PageRequestState {
        popup(of: webContents)?.requests ?? ownRequests
    }

    /// The address of the page that asks: the tab's, or a popup's.
    private func pageURL(of webContents: any EngineWebContents) -> URL? {
        guard let popup = popup(of: webContents) else { return url }
        return popup.url
    }

    /// The page that asks as the asker of its prompts.
    private func pageIdentity(of webContents: any EngineWebContents) -> PromptIdentity {
        guard let popup = popup(of: webContents) else { return pageIdentity }
        return PromptSiteIdentity.make(for: popup.url, tabURL: popup.url, favicon: nil) { self.extensionName?($0) }
    }

    /// The page that shows a dialog of the frame at `frameOrigin`: the document the main frame last committed, or before the first one, the frame's own, as for the empty page of a new tab whose opener's script runs it. A popup's dialog names the popup's document the same way.
    private func dialogPage(of frameOrigin: URL?, in webContents: any EngineWebContents) -> URL? {
        guard let popup = popup(of: webContents) else { return engineCommittedURL ?? frameOrigin }
        return popup.committedURL ?? frameOrigin
    }

    /// The page of a dialog as its asker.
    private func dialogIdentity(_ frameOrigin: URL?, in webContents: any EngineWebContents) -> PromptIdentity {
        let page = dialogPage(of: frameOrigin, in: webContents)
        return PromptSiteIdentity.make(for: page, tabURL: page, favicon: popup(of: webContents) == nil ? favicon : nil) { self.extensionName?($0) }
    }

    /// The frame that shows a page dialog when it is not the page's own (`PromptSiteIdentity.embeddedFrame`).
    private func embeddedFrame(of frameOrigin: URL?, in webContents: any EngineWebContents) -> PromptSiteIdentity.EmbeddedFrame? {
        PromptSiteIdentity.embeddedFrame(of: frameOrigin, pageURL: dialogPage(of: frameOrigin, in: webContents))
    }

    /// Shows a prompt of the page that asks: the tab's on the tab's card, a popup's on the popup's.
    private func showPrompt(_ content: PromptContent, in webContents: any EngineWebContents, completion: @escaping (PromptResponse) -> Void) {
        if let popup = popup(of: webContents) {
            guard let present = popup.presentPrompt else { return completion(.dismissed) }
            return present(content, completion)
        }
        guard let presentPrompt else { return completion(.dismissed) }
        presentPrompt(content, completion)
    }

}

// MARK: Page scripts

extension Tab: @preconcurrency EnginePageScriptDelegate {
    /// `TabUnloading.inputScript`'s reports set `hasTypedInput`, a store page's install button in a WebKit tab starts Arch's store install, an internal page's script reaches the session (`InternalPageBridge`), and the main frame's change reports for agents' watches go to `agentPageChanges`; every other world's values go to the plugins.
    public func webContents(_ webContents: any EngineWebContents, didReceive message: EnginePageScriptMessage, reply: @escaping (String?) -> Void) {
        if message.world == TabUnloading.inputWorld {
            if webContents === self.webContents, let event = TabUnloading.InputEvent(message) { lastTypedAt = event == .typed ? Date() : nil }
            return reply(nil)
        }
        if message.world == WebStore.pageWorld {
            // The identifier comes from the tab's own address, never from the page; Chromium's button reaches the runtime through its install prompt instead.
            if webContents === self.webContents, message.isMainFrame, webContents.engineKind == .webKit, message.json == "\"\(WebStore.installMessage)\"",
               let id = url.flatMap(WebStore.extensionID(in:)) {
                installFromWebStore?(id)
            }
            return reply(nil)
        }
        if message.world == InternalPageBridge.world {
            guard webContents === self.webContents, let receiveInternalPageMessage else { return reply(nil) }
            return receiveInternalPageMessage(message, reply)
        }
        if message.world == AgentPageScripts.changesWorld {
            if webContents === self.webContents, message.isMainFrame { agentPageChanges.send() }
            return reply(nil)
        }
        guard let receivePageScriptMessage else { return reply(nil) }
        receivePageScriptMessage(message, reply)
    }
}

// MARK: Navigation checks and link previews

extension Tab: @preconcurrency EngineWebContentsNavigationDelegate {
    /// An agent's tab loads each address in its main frame, and each redirect hop, only once the agent monitor allows it (rule P13), whoever started the navigation; a link or window that opens elsewhere is asked about as a popup, not as a hop of the tab's navigation. A web or file link clicked with Command or the middle button goes back to the engine, which opens it in a new web contents with the page's referrer and reports it as the page's new tab (`openNewTab`), on both engines; an agent's tab opens none. A Shift-clicked web link opens a preview after the engine's policy callback returns.
    public func webContents(_ webContents: any EngineWebContents, decidePolicyFor action: EngineNavigationAction) -> EngineNavigationPolicy {
        guard webContents === self.webContents else { return .cancel }
        let kind: AgentLoadKind = action.disposition != .currentTab ? .popup : action.isRedirect ? .redirect : .navigation
        if let owner = agentOwnerID, agentMonitor?.agentTab(self, owner: owner, mayLoad: action.url, kind: kind) == false { return .cancel }
        // A site that blocks pop-ups opens no window but a link the user opens, before the engine makes it; WebKit makes a page's window without asking, which the tab then refuses (`keepPopup`).
        if PopupPolicy.refuses(action, choice: popupChoice?() ?? .ask, isAgentTab: agentOwnerID != nil) { return .cancel }
        if agentOwnerID == nil, action.disposition == .currentTab, !action.isRedirect,
           shouldPreviewNavigation?(action) == true { return .openLinkInNewTab }
        // A Google service address that would lose the Persona's account loads again under it, as the app's own load, which then goes ahead. A link that opens in Peek is the preview's to keep (`PagePreview`).
        if let destination = googleAccounts?.destination(for: action, from: googleAccountSourcePage, in: personaID) {
            // The pane's account tab shows which account the page went to once it commits.
            googleAccountTab.navigationMovedToAccount()
            googleAccountRequest = destination
            DispatchQueue.main.async { [weak self] in
                guard let self, self.webContents === webContents, self.googleAccountRequest == destination,
                      webContents.navigationDelegate === self else { return }
                webContents.navigationController.load(URLRequest(url: destination))
            }
            return .cancel
        }
        // Another navigation of the tab's page than the load of the moved address ends the request; its redirects keep it.
        if action.disposition == .currentTab, !action.isRedirect, let request = googleAccountRequest,
           !action.isPlainGET || action.isHistoryNavigation || action.url.appLoadAddress != request.appLoadAddress {
            googleAccountRequest = nil
        }
        if action.opensLinkInNewTab, action.isUserInitiated, let scheme = action.url.scheme?.lowercased(),
           ["http", "https", "file"].contains(scheme), openNewTab != nil {
            return agentOwnerID == nil ? (routeNewTabLink?(action) ?? .openLinkInNewTab) : .cancel
        }
        guard !isPrivate, agentOwnerID == nil, !isAgentDriven, action.disposition == .newWindow, action.isUserInitiated, action.isLinkActivation, let previewLink,
              let scheme = action.url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return .allow }
        let url = action.url
        DispatchQueue.main.async { previewLink(url) }
        return .cancel
    }
}

/// A hook's name for a tab's document, with the document's address, so that the name goes when the tab moves to another address.
struct SuggestedTitle: Codable, Equatable {
    /// Nil once the user turned the name down: the tab shows the page's title, and hooks leave the document unnamed.
    var title: String?
    var url: URL

    /// Whether the name or its refusal is about the document at `url`, whose fragment only names a place in it.
    func isFor(_ url: URL) -> Bool {
        self.url.withoutFragment == url.withoutFragment
    }
}

extension URL {
    /// The address without its fragment, which only names a place in the document.
    var withoutFragment: URL {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false), components.fragment != nil else { return self }
        components.fragment = nil
        return components.url ?? self
    }

    /// The address without a user name and password, as a page's own `location.href` has it. WebKit reports the address it loaded with them, and the sidebar, the history, and `session.json` keep the address without them.
    var withoutCredentials: URL {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false), components.user != nil || components.password != nil else { return self }
        components.user = nil
        components.password = nil
        return components.url ?? self
    }
}

/// What one page's requests have going: the tab's own page's or a popup's in Peek (`PagePreview.requests`), so that one page's request does not change another's.
final class PageRequestState {
    /// Counts the steps of the page's passkey requests, so that the card of a step that a later step or the request's end replaced gives no answer.
    var passkeyStepCount = 0
    /// Whether a step of the page's passkey request shows, so that an agent hears of a request once.
    var isPasskeyRequestShown = false
    /// Set while a card asks to open a link in another app, so that a page cannot queue more of them.
    var isOfferingExternalApp = false
    /// The site whose own request to open another app the user declined: its host as `SiteEquivalents` compares sites, or its scheme for a page without one, such as a file. The page asks no more until it moves to another site, so changing its own address or reloading does not bring the question back. A link the user clicks or an address the user types still asks.
    var declinedExternalAppSite: String?
}
