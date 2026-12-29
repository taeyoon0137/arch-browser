// The session owns each engine application and one runtime per engine for each Persona: its profile and browser. A runtime starts when a tab first needs it, so both engines can run beside each other.
// It also owns each Persona's plugins and sidebar state: Personas, spaces, favorites and their tabs, open tabs, folders, split views, and closed tabs.
// Stores in its folder hold history and remembered site permissions, both kept per Persona, and site search.
// A timer archives inactive tabs and unloads inactive pinned tabs and favorites. Memory pressure unloads tabs no window shows.
// The session opens main windows with a sidebar and small windows for links from other apps, then tracks which becomes main or closes.
// Each window's state and commands live in `BrowserWindowModel`. Views, menus, and scripts reach them through `activeWindow` or `sidebarTarget()`.
import Agent
import AI
import AppKit
import ARCHEngine
import Combine
import Events
import Extensions
import Foundation
import History
import Plugins

/// One engine's running pieces for one Persona: the Persona's profile in the engine and the browser that owns the web contents of the Persona's tabs in that engine. The session keeps the engine's application.
final class EngineRuntime {
    let kind: EngineKind
    let personaID: Persona.ID
    let context: any EngineBrowserContext
    let browser: any EngineBrowser

    init(kind: EngineKind, personaID: Persona.ID, context: any EngineBrowserContext, browser: any EngineBrowser) {
        self.kind = kind
        self.personaID = personaID
        self.context = context
        self.browser = browser
    }
}

/// Owns engine runtimes, browser state, windows, downloads, and the session's feature hosts.
@MainActor public final class BrowserSession: ObservableObject {
    private let registry: EngineRegistry
    /// Makes the AI service on first use, so that the service starts where the session first needs it, as the shared one always did in the app.
    private let makeAI: @MainActor () -> AIService
    /// The AI service the session's features register with and its hooks run through: the shared one in the app.
    private(set) lazy var ai: AIService = makeAI()
    /// The defaults the session reads its settings from: the standard defaults in the app.
    let userDefaults: UserDefaults
    /// Makes the developer tools' dock settings on first use, when the first window's dock needs them.
    private let makeDevToolsDockSettings: @MainActor () -> DevToolsDockSettings
    /// The developer tools' dock settings that every window's dock shares: the shared ones in the app.
    private(set) lazy var devToolsDockSettings: DevToolsDockSettings = makeDevToolsDockSettings()
    /// Whether this Mac has opted into iCloud sync, including while offline.
    @Published public var isSyncing = false
    /// Whether sidebar edits and Persona deletions participate in that sync.
    @Published public var isSidebarSyncEnabled = false
    @Published public var remoteTabGroups: [RemoteTabGroup] = []
    @Published public var showRemoteTabs = true {
        didSet { if showRemoteTabs != oldValue { onShowRemoteTabsChange?(showRemoteTabs) } }
    }
    public var onShowRemoteTabsChange: ((Bool) -> Void)?
    @Published var collapsedRemoteTabGroupIDs = Set<String>()
    /// The window over whose page area an outside call's card shows when no window shows the tab it names, or when it names none: the front main window as the card opened (`BrowserAgentHost.showOutsideCard(_:)`, `AgentOutsideCardLayer`).
    @Published var outsideCardWindowID: UUID?
    public private(set) var needsFullSidebarSync: Bool
    /// The folder that holds every file the session keeps: `session.json`, Chromium's profiles in `Cache/Chromium`, the plugins, the browser import's record, and the files of `history`, `sitePermissions`, and `siteSearch`. WebKit keeps its website data where the system puts it for the app.
    public let userDataDirectory: URL
    /// Whether the profile folder `directory` holds a saved session, read before a session starts there: false for a new profile, as at Arch's first launch.
    nonisolated public static func hasSavedSession(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: SessionStore.fileURL(in: directory).path)
    }
    /// The pages visited in each Persona, apart. The tabs record their pages in their own Persona, and the palette, the History window, agents, plugins, and imports read and add pages of one Persona.
    public let history: HistoryStore
    /// The remembered answers to websites' permission requests, each Persona's own (Persona rule 6), which Settings ▸ Websites changes.
    public let sitePermissions: SitePermissionStore
    /// Each Persona's current Google account and its signed-in accounts (`docs/google-accounts.md`).
    public let googleAccounts: GoogleAccounts
    /// The keyword shortcuts that the palette searches and Settings ▸ Search ▸ Site Search Shortcuts and imports change.
    public let siteSearch: SiteSearchStore
    public let siteRules: SiteRuleStore
    /// The icons that each Persona's pages showed, which tabs without their page, favorites, and history rows show.
    public let siteIcons: SiteIconStore
    /// Whether macOS lets Arch show notifications, which the download notifier, the permission card, and Settings ▸ Websites share.
    public let notificationAuthorization = NotificationAuthorization()
    /// Each running engine's application, started once.
    private var applications: [EngineKind: any EngineApplication] = [:]
    /// The engines whose application did not start the last time the session tried, which run no web extensions meanwhile.
    private var enginesThatDidNotStart: Set<EngineKind> = []
    /// Each Persona's runtimes, from the Persona's first tab until quit, and its plugins.
    private var personaEngines: [Persona.ID: PersonaEngines] = [:]
    /// Private runtime keys are never Persona IDs in `personas`, and never acquire a profile folder.
    private var privateRuntimes: [UUID: [EngineKind: EngineRuntime]] = [:]
    /// The downloads of the private windows' sessions, which leave no record. The private windows' event source follows them.
    @Published private(set) var privateDownloads: [DownloadEntry] = []
    /// The Persona each private window that the user opened was opened from, by its session: the Persona of the window that was in front, else of the last main window, else the default Persona. The allowed plugins, extensions, and hooks run in each window's isolated session.
    private var privateOrigins: [UUID: Persona.ID] = [:]
    private var privateOriginSpaces: [UUID: Space.ID] = [:]
    /// Keeps each private session's Chromium profile from its Persona's pop-up blocks until the session ends (`SitePermissionAnswers.liftPopupBlocks(of:in:)`).
    private var privatePopupBlockLifts: [UUID: AnyCancellable] = [:]
    /// Each private window's copy of its Persona's plugins, with the plugins the user allows in private windows (`PluginManager.init(privateWindow:of:runtimes:events:browserHost:)`), by session.
    private var privatePlugins: [UUID: PluginManager] = [:]
    /// Each private window's runtime of the web extensions the user allows in private windows, over the session's in-memory profiles, by session.
    private var privateWebExtensions: [UUID: WebExtensionRuntime] = [:]
    /// The private windows' sessions that closed, whose identifiers still name no Persona: a late call for their plugins gets a closed copy rather than a Persona's manager.
    private var endedPrivateSessions: Set<UUID> = []
    /// The runtimes of Personas deleted since launch, kept without tabs until quit, because the download items in their rows refer to their download lists and profiles unowned.
    private var retiredPersonaEngines: [PersonaEngines] = []
    /// The deleted Personas whose stored data is still on disk.
    private let personaDataRemoval: PersonaDataRemoval
    /// The spaces' tabs. Favorites keep their own tabs in `favoriteTabs`.
    @Published public private(set) var tabs: [Tab] = []
    /// Every Persona, the default one among them. Each space, favorite, and tab belongs to one.
    @Published public private(set) var personas: [Persona] = []
    @Published public private(set) var spaces: [Space] = []
    @Published public private(set) var favorites: [Favorite] = []
    /// The active window's selected tab. Now Playing and AppleScript's `active tab` follow it.
    @Published public private(set) var focusedTabID: UUID?
    /// Downloads reported by the engine and not removed by the user, oldest first.
    @Published public private(set) var downloads: [DownloadEntry] = [] {
        didSet { downloadSummary.refresh(from: downloads) }
    }
    /// What the library button and the downloads list's Clear button show of `downloads`. Their progress publishes there rather than from the session, so that it does not redraw every view that follows the session.
    let downloadSummary = DownloadSummary()
    /// The entries of downloads that finished while no window showed the library. The library button shows their count.
    @Published public private(set) var unseenDownloadIDs: Set<UUID> = []
    /// Counts the most recently closed tabs the user closed since they last pressed another key or clicked in the page. ⌘Z reopens them one at a time, newest first.
    public private(set) var undoableCloseCount = 0
    /// The app sets this to open its Settings window from the library.
    public var showSettings: (() -> Void)?
    /// An app update that the updater downloaded and prepared in the background, which the sidebar offers to install by relaunching (`docs/updates.md`). The app sets it.
    @Published public var readyUpdate: ReadyAppUpdate?
    /// The agents' service, which the app sets once it has made it; the agent panel and the bottom bar's indicator show its sessions.
    public var agents: AgentService? {
        didSet {
            allTabs.forEach { $0.agentActivity = agents?.acting }
            guard agents != nil else { return }
            for id in pendingConversationRemovals { deleteConversations(in: id) }
            pendingConversationRemovals.removeAll()
        }
    }
    private var pendingConversationRemovals: Set<UUID> = []
    /// The app sets this to open the built-in terminal with a Claude Code or Codex provider's sign-in typed, for the agent panel's Sign In.
    public var signInToAgentTool: ((AIProviderID) -> Void)?
    public var showAgentModelSettings: ((AgentModelSettingsPage) -> Void)?
    /// The app sets this to open Settings ▸ Websites at a site's remembered answers in a Persona, by its origin, for the Site Settings tile in the site settings popover.
    public var showWebsiteSettings: ((Persona.ID, String) -> Void)?
    /// The app sets this to open Settings ▸ Extensions at a plugin in a Persona with the open panel for the plugin's version for an engine, for Install Package for <Engine>… in the site settings popover, with the tab's space, which the review names with the Persona.
    public var installEngineVersion: ((Persona.ID, Space.ID?, PluginID, EngineKind) -> Void)?
    /// The app sets this to open Settings ▸ Extensions at a Persona with the store sheet started for an extension identifier, for the Web Store's entry points in the site settings popover and the palette (`docs/web-store.md`, Entry points), with the space of the tab or the window, which the review names with the Persona.
    public var installFromWebStore: ((Persona.ID, Space.ID?, String) -> Void)?
    /// The app sets this to open Settings ▸ Extensions with the store sheet started for each install in turn, the next once the review before it closes, for the extensions a browser import brings.
    public var installAllFromWebStore: (([WebStoreInstall]) -> Void)?
    /// Posted when the store sheet that `installFromWebStore` started closes, installed, cancelled, or failed, with the extension identifier under `storeID` and the Persona under `persona` in its user info.
    public static let webStoreInstallDidEndNotification = Notification.Name("ARCHWebStoreInstallDidEnd")
    /// Downloads extensions from the Web Store and stages them in any Persona's plugins, and keeps each Persona's update check for the run (`docs/web-store.md`).
    public let webStore: WebStoreInstaller
    /// `NativeMessagingHosts/` in `userDataDirectory`, which every Persona's web extensions reach native apps through, with Arch's links to the host manifests that native app vendors install for other browsers, and the proof gate on them (`docs/password-managers.md`).
    public let nativeMessagingHosts: NativeMessagingHostLinks
    /// The last `SessionSnapshot.maximumClosedTabs` closed or archived tabs, oldest first. The newest reopens first.
    @Published private var closedTabs: [SessionSnapshot.TabRecord] = []
    /// Archives inactive tabs and unloads inactive bookmarks every 30 minutes.
    private var archiveTimer: Timer?
    /// Unloads tabs that no window shows when macOS reports memory pressure (bookmark rule 5).
    private var memoryPressure: MemoryPressureMonitor?
    let automaticPictureInPicture = AutomaticPictureInPicture()

    /// The results page of the search engine chosen in Settings.
    public nonisolated static var searchURL: URL { SearchEngine.current.resultsURL }
    /// The page a tab opens without an address: the home page of the search engine chosen in Settings.
    public nonisolated static var newTabURL: URL { SearchEngine.current.homeURL }

    private var siteRuleSyncError: Error?
    private let store: SessionStore
    private var cancellables: Set<AnyCancellable> = []
    private var tabObservers: [UUID: AnyCancellable] = [:]
    /// Each engine's running total of page process crashes.
    private var crashCounts: [EngineKind: Int] = [:]
    /// The engines' total of page process crashes, kept for the tab close log.
    public var rendererCrashCount: Int { crashCounts.values.reduce(0, +) }
    /// Tabs that only ever pointed at a file. Each closes once the engine creates the download its page started.
    private var downloadOnlyTabIDs: Set<UUID> = []
    /// The popups in Peek of each tab's page that wait while no window shows them over their tab, by the tab's ID, bottom first (`BrowserWindowModel.followPopupHost()`). They follow their tab from window to window and close with its page (`closePopups(ofTab:)`).
    var parkedPopups: [UUID: [PagePreview]] = [:]
    /// The tabs whose popups close with them now, so that a popup's question does not move to its tab's card.
    private var tabsClosingPopups: Set<UUID> = []
    /// The downloads a page's `PageDownloadGate` let through. WebKit asks for a destination again when Resume starts a download over without resume data, which the gate does not count again.
    private let admittedDownloads = NSHashTable<AnyObject>.weakObjects()
    let explicitlyNamedDownloads = NSHashTable<DownloadEntry>.weakObjects()

    /// Downloads the tab's committed address and asks where to save it, or saves it at `destination` without asking (`Tab.download(_:savingPage:to:)`).
    public func savePageAs(_ tab: Tab, url: URL, to destination: URL? = nil) {
        tab.download(url, savingPage: true, to: destination)
    }
    /// Pages of closed or engine-switched tabs whose downloads would stop if the pages closed, as on Chromium, each with the runtime that created it. Each stays open without a tab, on a blank page, until its own downloads are no longer in progress, paused, or interrupted.
    private var downloadPages: [(runtime: EngineRuntime, webContents: any EngineWebContents)] = []
    /// Created with the session at launch, so that clicking a notification from an earlier run still reveals its file.
    private let downloadNotifier: DownloadNotifier

    func postPluginNotification(pluginName: String, title: String, body: String) {
        downloadNotifier.pluginNotification(name: pluginName, title: title, body: body)
    }
    /// The prompts that tabs asked for, which a window shows as cards over their tabs' panes.
    let prompts = TabPromptQueue()
    /// The HTTP sign-ins agents answered, which last for each agent's session at most.
    let agentSignIns = AgentSignIns()
    /// The extension popups agents opened, which Arch hosts for them out of sight.
    let agentExtensionPopups = AgentExtensionPopups()
    /// Set while the app quits. Every prompt ends at once without the user, so that a page's next dialog cannot hold the quit and every engine callback has its answer before the engines shut down. A quit that does not happen, as when a window's own sheet holds it, opens the prompt queue again.
    public var isQuitting = false {
        didSet {
            if isQuitting {
                prompts.close()
                DevToolsRequests.shared.endAll()
                Array(agentFileChoosers.keys).forEach(endAgentFileChoosers(of:))
            } else {
                prompts.reopen()
            }
        }
    }

    /// Loads the saved session and the stores in `userDataDirectory`, removes deleted Personas' stored data, then starts the default engine, or the first registered engine that starts when the default cannot. The other engines start when a tab first needs them. Every Persona's plugin manager offers `builtInPlugins`, the plugins the app ships. `cefVersion` is the CEF version of Arch's Chromium engine, whose Chromium version `webStore` asks the Web Store with, or nil without that engine. `nativeMessagingHostFolders` are the folders where native app vendors install host manifests for other browsers, which `nativeMessagingHosts` reads without changing them, and `chromiumNativeMessagingHosts` is the system folder that Arch's Chromium engine reads host manifests from itself, which its gate counts, or nil without that engine. `agentOnlyPersonaID` is the Agents Persona that `agent.json` records, which is agent-only before any engine starts, so that a profile that a restored favorite's tab starts here takes no remembered answers.
    public convenience init(registry: EngineRegistry = .shared, userDataDirectory: URL, builtInPlugins: [any BuiltInPlugin.Type], cefVersion: String?, nativeMessagingHostFolders: [URL] = [],
                            chromiumNativeMessagingHosts: URL? = nil, agentOnlyPersonaID: Persona.ID? = nil) throws {
        try self.init(registry: registry, userDataDirectory: userDataDirectory, builtInPlugins: builtInPlugins, cefVersion: cefVersion,
                      nativeMessagingHostFolders: nativeMessagingHostFolders, chromiumNativeMessagingHosts: chromiumNativeMessagingHosts, agentOnlyPersonaID: agentOnlyPersonaID,
                      sessionSeal: .keychain, pluginSecrets: .loginKeychain, removeLiveFolderKeychainItems: { RemovedLiveFolders.removeKeychainItems() },
                      ai: { .shared }, userDefaults: .standard, devToolsDockSettings: { .shared })
    }

    /// Restores browser state, starts an available engine, and attaches the session's feature hosts. `pluginSecrets` is where the Personas' plugin secrets live. `removeLiveFolderKeychainItems` deletes the removed live folders' Keychain items (`RemovedLiveFolders`). `ai` makes the AI service that the session's features register with and its hooks and plugins run through, `userDefaults` is the defaults it reads its settings from, and `devToolsDockSettings` makes the developer tools' dock settings that its windows share. The session calls each maker once, at the first use, so the app, which passes the shared service, the standard defaults, and the shared settings, creates the shared objects exactly where it did before they were parameters. None has a default, so a test names each. Tests pass a seal, a place for plugin secrets, and a removal that touch no Keychain, makers of an AI service and dock settings over a temporary folder and a temporary defaults suite, and that suite.
    init(registry: EngineRegistry, userDataDirectory: URL, builtInPlugins: [any BuiltInPlugin.Type], cefVersion: String?, nativeMessagingHostFolders: [URL] = [],
         chromiumNativeMessagingHosts: URL? = nil, agentOnlyPersonaID: Persona.ID? = nil, sessionSeal: SessionStateSeal, pluginSecrets: PluginSecretsLocation,
         removeLiveFolderKeychainItems: @escaping @Sendable () -> Void, ai: @escaping @MainActor () -> AIService, userDefaults: UserDefaults,
         devToolsDockSettings: @escaping @MainActor () -> DevToolsDockSettings) throws {
        self.registry = registry
        makeAI = ai
        self.userDefaults = userDefaults
        makeDevToolsDockSettings = devToolsDockSettings
        self.pluginSecrets = pluginSecrets
        self.userDataDirectory = userDataDirectory
        self.builtInPlugins = builtInPlugins
        webStore = WebStoreInstaller(client: WebStoreClient(productVersion: cefVersion.flatMap(WebStoreClient.chromiumVersion(inCEFVersion:)) ?? ""))
        nativeMessagingHosts = NativeMessagingHostLinks(directory: userDataDirectory.appendingPathComponent("NativeMessagingHosts", isDirectory: true), folders: nativeMessagingHostFolders,
                                     chromiumFolder: chromiumNativeMessagingHosts)
        store = SessionStore(directory: userDataDirectory, seal: sessionSeal)
        let history = HistoryStore(directory: userDataDirectory, legacyPersona: Persona.defaultID)
        self.history = history
        sitePermissions = SitePermissionStore(directory: userDataDirectory)
        googleAccounts = GoogleAccounts(directory: userDataDirectory, defaults: userDefaults)
        siteSearch = SiteSearchStore(directory: userDataDirectory)
        siteRules = SiteRuleStore(directory: userDataDirectory)
        siteIcons = SiteIconStore(directory: userDataDirectory)
        permissionAnswers = SitePermissionAnswers(store: sitePermissions, notifications: notificationAuthorization, agentOnlyPersonaID: Self.agentOnly(agentOnlyPersonaID))
        downloadNotifier = DownloadNotifier(authorization: notificationAuthorization)
        // Without a saved session, or with a file that did not load, the session starts from an empty snapshot. Normalizing gives every Persona a space, so there is always a current space.
        let loaded = store.load()
        needsFullSidebarSync = loaded?.needsFullSidebarSync == true || loaded == nil
        var snapshot = loaded ?? SessionSnapshot.empty.normalized()
        // Each older Persona adopts the shared rows once. Saving even an empty layout prevents later launches from adopting them again.
        let legacyRows = FavoriteTileLayout.rowSizes(from: userDefaults.data(forKey: FavoriteTileLayout.rowSizesKey) ?? Data())
        let columns = userDefaults.object(forKey: FavoriteTileLayout.columnsKey) as? Int ?? FavoriteTileLayout.defaultColumns
        let repairedPersonas = snapshot.personas?.map { persona in
            var persona = persona
            persona.favoriteRows = FavoriteTileLayout.normalizedRows(for: snapshot.favorites.filter { $0.resolvedPersonaID == persona.id }.count,
                                                                    rowSizes: persona.favoriteRows ?? legacyRows, defaultColumns: columns)
            return persona
        }
        let repairsFavoriteRows = repairedPersonas != snapshot.personas
        snapshot.personas = repairedPersonas
        // Live folders were removed: once `session.json` holds a loaded file's live folders as ordinary folders without their item tabs, their stored items and Keychain items go (`RemovedLiveFolders`). The save comes at the end of startup.
        let removesLiveFolderData = store.loadedLiveFolders || RemovedLiveFolders.hasStoredFiles(in: userDataDirectory)
        if removesLiveFolderData {
            store.runAfterNextWrite {
                RemovedLiveFolders.removeFiles(in: userDataDirectory)
                removeLiveFolderKeychainItems()
            }
        }
        // An engine cannot remove the storage of a profile it has loaded, so the removal comes before any engine starts.
        let permissions = sitePermissions
        let icons = siteIcons
        let googleAccounts = googleAccounts
        pendingConversationRemovals = Set(snapshot.removedPersonaIDs ?? [])
        personaDataRemoval = PersonaDataRemoval(ids: snapshot.removedPersonaIDs ?? [], registry: registry,
                                                configuration: Self.engineConfiguration(userDataDirectory: userDataDirectory)) {
            let pluginDataRemoved = PluginManager.removeData(ofPersona: $0, in: userDataDirectory, secrets: pluginSecrets)
            let cookieRecordRemoved = CookieSync.removeRecord(ofPersona: $0, in: userDataDirectory)
            let permissionsRemoved = permissions.removeAnswers(ofPersona: $0)
            let googleAccountRemoved = googleAccounts.removeData(ofPersona: $0)
            let iconsRemoved = icons.removeAll(ofPersona: $0)
            // The store removes the visits on its queue and logs a failure; the Persona's pages show nowhere once it is gone.
            history.clear(persona: $0)
            return pluginDataRemoved && cookieRecordRemoved && permissionsRemoved && googleAccountRemoved && iconsRemoved
        }
        let candidates = [registry.defaultKind] + registry.registeredKinds.filter { $0 != registry.defaultKind }
        var primary: (any EngineApplication)?
        for kind in candidates where primary == nil {
            do {
                primary = try Self.makeApplication(kind, registry: registry, userDataDirectory: userDataDirectory)
            } catch {
                engineStartLog.record(EngineStartFailure(engine: kind, persona: nil, error: error))
            }
            if primary == nil { enginesThatDidNotStart.insert(kind) }
        }
        guard let primary else { throw SessionError.noEngineStarted }
        // The windows open once the app has built its menus (`restoreWindows()`). Normalizing gives every snapshot a window.
        windowsToReopen = snapshot.windows ?? []
        personas = snapshot.personas ?? []
        // A `permissions.json` from before Personas kept their own answers gives its app-wide answers to every Persona but the Agents Persona once, before any profile starts (Persona rule 6).
        permissions.adoptAppWideAnswers(into: (snapshot.personas.map { $0.map(\.id) } ?? [Persona.defaultID]).filter { $0 != Self.agentOnly(agentOnlyPersonaID) })
        spaces = snapshot.spaces
        favorites = snapshot.favorites
        folders = snapshot.folders?.filter { folder in snapshot.spaces.contains { $0.id == folder.spaceID } } ?? []
        closedTabs = snapshot.closedTabs ?? []
        downloadNotifier.showWaitingAgent = { [weak self] owner in self?.showWaitingAgent(owner) }
        downloadNotifier.showEndedAgent = { [weak self] owner in self?.showEndedAgent(owner) }
        downloadNotifier.replyToAgent = { [weak self] reply in self?.takeAgentReply(reply) }
        WebNotificationSenders.install(for: self)
        start(primary)
        nativeMessagingHosts.gateWidens = { [weak self] in await self?.takeGatedVersionsOutOfChromium() }
        // The default Persona's runtime of the primary engine starts with the session, so the other engine's runtime in that Persona, whenever it starts, takes its cookies from the primary engine.
        _ = runtime(for: primary.engineKind, in: Persona.defaultID)
        restoreTabs(snapshot)
        restoreFavoriteTabs(snapshot)
        observeChanges()
        siteRules.didChange.sink { [weak self] in
            self?.objectWillChange.send()
            self?.scheduleSave()
        }.store(in: &cancellables)
        personaDataRemoval.didRemove = { [weak self] in self?.scheduleSave() }
        archiveTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.archiveInactiveTabs()
                self?.unloadInactiveTabs(pressure: nil)
            }
        }
        memoryPressure = MemoryPressureMonitor { [weak self] in self?.unloadInactiveTabs(pressure: $0) }
        nowPlaying = NowPlaying(session: self)
        automaticPictureInPicture.observe(self)
        pageAssistant.attach(to: self)
        pluginPages.attach(to: self)
        followEngineDefaultsFlags().store(in: &cancellables)
        agentNetwork.attach(to: self)
        // A Persona's Google accounts are read in its own profile; private sessions and the Agents Persona have none to keep.
        googleAccounts.runtime = { [weak self] personaID, engine in
            guard let self, personaID != agentOnlyPersonaID, personas.contains(where: { $0.id == personaID }) else { return nil }
            return runtime(for: engine ?? defaultEngine, in: personaID)
        }
        hooks.attach(to: self)
        pluginBrowserHost.attach(to: self)
        eventSource.documentDidChange = { [ai = self.ai] tab, address, documentID in
            ai.hooks.scheduler.cancel(subject: tab, otherThan: address, documentID: documentID)
        }
        eventSource.attach(to: self)
        privateEventSource.documentDidChange = eventSource.documentDidChange
        privateEventSource.attach(to: self)
        agentSignIns.browser = { [weak self] tab in self?.runtime(of: tab)?.browser }
        if removesLiveFolderData || repairsFavoriteRows { scheduleSave() }
    }

    /// An error that prevents a browser session from starting.
    public enum SessionError: Error {
        case noEngineStarted
    }

    // MARK: Private windows

    /// Opens independent in-memory storage, with no Persona, space, or saved window record; allowed plugins use an isolated copy.
    @discardableResult
    public func openPrivateWindow() -> BrowserWindowModel {
        let window = makePrivateWindow(createsNativeWindow: true)
        window.nsWindow?.makeKeyAndOrderFront(nil)
        window.showCommandPalette(.newTab)
        return window
    }

    /// Opens a private window as `openPrivateWindow()` does for the user, from the Persona `origin`, as for a private window that an extension of another private window asks for.
    @discardableResult
    func openPrivateWindow(from origin: Persona.ID) -> BrowserWindowModel {
        let window = makePrivateWindow(createsNativeWindow: true, origin: origin)
        window.nsWindow?.makeKeyAndOrderFront(nil)
        return window
    }

    /// The headless form lets session tests verify isolation without opening an AppKit window. A window the user opens records the Persona it was opened from, `origin` or else that of the window in front, whose plugins, web extensions, and hooks that the user allows in private windows run in it.
    func makePrivateWindow(ownerID: UUID? = nil, createsNativeWindow: Bool = false, origin: Persona.ID? = nil, originSpace: Space.ID? = nil) -> BrowserWindowModel {
        let id = UUID()
        privateOrigins[id] = origin ?? activeWindow.flatMap { $0.isPrivate ? privateOrigins[$0.privateSessionID ?? id] : $0.personaID } ?? lastMainWindow?.personaID ?? Persona.defaultID
        privateOriginSpaces[id] = originSpace ?? activeWindow.flatMap { $0.isPrivate ? privateOriginSpaces[$0.privateSessionID ?? id] : $0.currentSpaceID }
        privateRuntimes[id] = [:]
        let record = SessionSnapshot.WindowRecord(id: UUID(), frame: nil, currentSpaceID: id, selectedTabID: nil, isSidebarVisible: true)
        let window = BrowserWindowModel(session: self, record: record, kind: .main, privateSessionID: id, privateOwnerID: ownerID)
        if ownerID == nil { windows.insert(window, at: 0) } else { windows.append(window) }
        if createsNativeWindow { windowControllers.append(BrowserWindowController(model: window, cascadingFrom: nil)) }
        updateFocusedTab()
        return window
    }

    /// A web extension can open another window within its existing isolated session.
    func makeWindow(inPrivateSession id: UUID) -> BrowserWindowModel? {
        guard hasPrivateSession(id), let existing = windows.first(where: { $0.privateSessionID == id }) else { return nil }
        let record = SessionSnapshot.WindowRecord(id: UUID(), frame: nil, currentSpaceID: id, selectedTabID: nil, isSidebarVisible: true)
        let window = BrowserWindowModel(session: self, record: record, kind: .main, privateSessionID: id, privateOwnerID: existing.privateOwnerID)
        windows.insert(window, at: 0)
        if existing.nsWindow != nil { windowControllers.append(BrowserWindowController(model: window, cascadingFrom: existing.nsWindow)) }
        updateFocusedTab()
        return window
    }

    /// Adds a tab to exactly this private window. A failed ephemeral context leaves a blank stand-in and never opens a persistent profile.
    @discardableResult
    func openPrivateTab(url: URL?, in window: BrowserWindowModel, ownerID: UUID? = nil, engine: EngineKind? = nil, select: Bool = true) -> Tab? {
        guard let id = window.privateSessionID, privateRuntimes[id] != nil else { return nil }
        if ownerID != window.privateOwnerID {
            let isolated = makePrivateWindow(ownerID: ownerID, createsNativeWindow: window.nsWindow != nil)
            if ownerID == nil { isolated.nsWindow?.makeKeyAndOrderFront(nil) }
            return openPrivateTab(url: url, in: isolated, ownerID: ownerID, engine: engine, select: select)
        }
        let preferred = engine ?? defaultEngine
        let page = makeWebContents(url: url, engine: preferred, state: nil, in: id, agentTab: ownerID != nil)
        let tab = adoptPrivate(page, sessionID: id, ownerID: ownerID)
        tab.privateWindowID = window.id
        tab.preferredEngine = preferred
        if select { window.selectTab(tab.id) }
        return tab
    }

    /// Whether the private window's session with this ID is open.
    func hasPrivateSession(_ id: UUID) -> Bool {
        privateRuntimes[id] != nil
    }

    /// Whether the private window's session with this ID is open and the user opened its window, not an agent.
    func isUserPrivateSession(_ id: UUID) -> Bool {
        privateRuntimes[id] != nil && windows.contains { $0.privateSessionID == id && $0.privateOwnerID == nil }
    }

    /// The Persona whose private-window settings this session uses; nil once the session closed.
    func privateOrigin(of id: UUID) -> Persona.ID? {
        privateRuntimes[id] == nil ? nil : privateOrigins[id]
    }

    func privateOriginSpace(of id: UUID) -> Space.ID? {
        privateRuntimes[id] == nil ? nil : privateOriginSpaces[id]
    }

    /// The private window's copy of the plugins of the Persona it was opened from, made at first use with a runtime of web extensions over the session's in-memory profiles. A session that has closed gets a copy that is closed at once and runs nothing.
    private func privatePluginManager(of id: UUID) -> PluginManager {
        if let plugins = privatePlugins[id] { return plugins }
        let origin = privateOrigin(of: id)
        let source = plugins(in: origin ?? Persona.defaultID)
        let webExtensions = WebExtensionRuntime(persona: id, host: webExtensionHost, hostLinks: nativeMessagingHosts)
        let plugins = PluginManager(privateWindow: id, of: source, runtimes: origin == nil ? [] : [webExtensions], events: privateEvents, browserHost: pluginBrowserHost)
        guard origin != nil else {
            plugins.close()
            if privateRuntimes[id] != nil { privatePlugins[id] = plugins }
            return plugins
        }
        plugins.nativeAppGate = nativeMessagingHosts
        privatePlugins[id] = plugins
        privateWebExtensions[id] = webExtensions
        webExtensionHost.follow(webExtensions, of: id, in: self)
        for runtime in (privateRuntimes[id] ?? [:]).values {
            if let extensions = runtime.context.extensions { webExtensions.profileDidStart(with: extensions, of: runtime.kind) }
        }
        pluginPages.follow(plugins, of: id)
        return plugins
    }

    /// The engines whose in-memory profile runs extensions: WebKit's (`WKWebExtensionController` over a non-persistent configuration), and Chromium's, an off-the-record profile of the originating Persona's, where the Persona's extensions that the user allows in private windows run with the Persona's extension state (`ChromiumApplication.createEphemeralBrowserContext(runsExtensions:of:completion:)`, `docs/plugins.md`, Private windows).
    public static let privateExtensionEngineKinds: Set<EngineKind> = [.webKit, .chromium]

    /// The private session's in-memory profiles in the engines whose extension runtime runs in one (`privateExtensionEngineKinds`), by engine, which start if they have not.
    private func privateExtensionEngines(of id: UUID) -> [EngineKind: any EngineExtensions] {
        guard hasPrivateSession(id) else { return [:] }
        var engines: [EngineKind: any EngineExtensions] = [:]
        for kind in extensionRuntimeVersions.keys where Self.privateExtensionEngineKinds.contains(kind) {
            let runtime = privateRuntimes[id]?[kind] ?? privateRuntime(exactly: kind, sessionID: id)
            if let extensions = runtime?.context.extensions { engines[kind] = extensions }
        }
        return engines
    }

    /// An agent tab of a session started in a private window: in that window's session, with its in-memory storage, among the window's tabs without selecting it. It keeps no history or favicon, as every private tab.
    func openAgentTab(url: URL, engine: EngineKind?, owner: UUID, inPrivateSession id: UUID) -> Tab? {
        guard hasPrivateSession(id) else { return nil }
        let preferred = engine ?? defaultEngine
        let page = makeWebContents(url: url, engine: preferred, state: nil, in: id, agentTab: true)
        let tab = adoptPrivate(page, sessionID: id, ownerID: owner)
        tab.preferredEngine = preferred
        return tab
    }

    func openPrivateAgentTab(url: URL, engine: EngineKind?, owner: AgentTabOwner) -> Tab? {
        let origin = spaces.first { $0.id == owner.spaceID }?.resolvedPersonaID ?? privateOrigin(of: owner.spaceID)
        let window = makePrivateWindow(ownerID: owner.id, createsNativeWindow: true, origin: origin, originSpace: owner.spaceID)
        return openPrivateTab(url: url, in: window, ownerID: owner.id, engine: engine, select: false)
    }

    @discardableResult
    func adoptPrivate(_ page: any EngineWebContents, sessionID: UUID, ownerID: UUID?, opener: (any EngineWebContents)? = nil) -> Tab {
        let tab = makeTab(page, id: UUID(), spaceID: nil, personaID: sessionID, pinned: false)
        tab.privateAgentOwnerID = ownerID
        tab.privateWindowID = opener.flatMap { page in tabs.first { $0.webContents === page }?.privateWindowID }
            ?? windows.first { $0.privateSessionID == sessionID }?.id
        tab.opener = opener
        tabs.append(tab)
        return tab
    }

    private func privateRuntime(for kind: EngineKind, sessionID: UUID) -> EngineRuntime? {
        if let existing = privateRuntimes[sessionID]?[kind] { return existing }
        for candidate in [kind] + registry.registeredKinds.filter({ $0 != kind }) {
            if let runtime = privateRuntimes[sessionID]?[candidate] ?? privateRuntime(exactly: candidate, sessionID: sessionID) { return runtime }
        }
        return nil
    }

    /// Starts the private session's in-memory profile in the engine `kind` only. A private session asks for one with extensions, which the engine gives where its extension runtime runs in memory, and the window's runtime of web extensions, once it exists, attaches it (`WebExtensionRuntime.profileDidStart(with:of:)`). On Chromium, the request includes the originating Persona's profile, starting it if needed, since Chromium runs a private window's extensions from that profile; without it, as when the Persona has gone or its profile does not open, Chromium makes a private profile that runs no Persona's extensions. WebKit's private profile uses no Persona's profile, so none starts for it.
    private func privateRuntime(exactly kind: EngineKind, sessionID: UUID) -> EngineRuntime? {
        guard privateRuntimes[sessionID] != nil, let application = application(for: kind) else { return nil }
        var origin: (any EngineBrowserContext)?
        if kind == .chromium, let personaID = privateOrigin(of: sessionID), personas.contains(where: { $0.id == personaID }) {
            let personaEngines = engines(of: personaID)
            origin = (personaEngines.runtimes[kind] ?? startRuntime(kind, in: personaEngines))?.context
        }
        var created: Result<any EngineBrowserContext, Error>?
        application.createEphemeralBrowserContext(runsExtensions: hasPrivateSession(sessionID), of: origin) { created = $0 }
        guard let context = try? created?.get() else { return nil }
        let runtime = EngineRuntime(kind: kind, personaID: sessionID, context: context, browser: application.createBrowser(context: context))
        privateRuntimes[sessionID]?[kind] = runtime
        context.downloads.delegate = self
        context.delegate = self
        // One copy of global download preferences, without a subscription retaining this private context after close.
        context.preferences.downloadFilePath = Self.savedDownloadsFolder(in: userDefaults)
        context.preferences.promptForDownloadPath = userDefaults.bool(forKey: Self.asksWhereToSaveDownloadsKey)
        if let extensions = context.extensions { privateWebExtensions[sessionID]?.profileDidStart(with: extensions, of: kind) }
        // Chromium's private profile of the Persona's inherits the Persona's pop-up blocks, while a private tab keeps no answer and asks.
        if origin != nil, let personaID = privateOrigin(of: sessionID) {
            privatePopupBlockLifts[sessionID] = permissionAnswers.liftPopupBlocks(of: personaID, in: context)
        }
        return runtime
    }

    private func closePrivateSession(_ id: UUID) {
        // The agent sessions that ran in the window go with it. Their end runs in a task, which starts after this close, so the window's tabs close first and the sessions find them gone.
        if let agents { Task { await agents.closePrivateSessions(id) } }
        for tab in tabs where tab.privateSessionID == id { removeTab(tab, closedRecord: nil, reason: .user) }
        privateDownloads.filter { $0.personaID == id && $0.canCancel }.forEach { $0.item.cancel() }
        privateDownloads.removeAll { $0.personaID == id }
        for page in downloadPages where page.runtime.personaID == id { page.runtime.browser.closeWebContents(page.webContents) }
        downloadPages.removeAll { $0.runtime.personaID == id }
        // The plugins and web extensions that ran in the window stop, and what they kept in memory goes with them.
        pluginPages.stopFollowing(id)
        webExtensionHost.stopFollowing(id)
        privatePlugins.removeValue(forKey: id)?.close()
        privateWebExtensions[id] = nil
        privateOrigins[id] = nil
        privateOriginSpaces[id] = nil
        privatePopupBlockLifts[id] = nil
        endedPrivateSessions.insert(id)
        privateSessionDidClose?(id)
        privateRuntimes.removeValue(forKey: id)?.values.forEach {
            $0.context.downloads.delegate = nil
            $0.context.delegate = nil
            $0.browser.closeAllWebContents()
        }
    }

    // MARK: Windows

    /// The open browser windows, the most recently main first.
    @Published public private(set) var windows: [BrowserWindowModel] = []
    /// The AppKit side of each open window, which owns the window.
    private var windowControllers: [BrowserWindowController] = []
    /// The main windows that open while none is open, front to back: the saved session's until they open, then the last main window that closed. The saved session keeps them while no main window is open. Never empty.
    private var windowsToReopen: [SessionSnapshot.WindowRecord]

    /// The browser window that page commands act on: the one of either kind that last became main, which stays the target while Settings or History is key (window rule 7). Nil while no browser window is open.
    public var activeWindow: BrowserWindowModel? { windows.first }

    /// The main window that last became main, or nil while none is open. Menu validation and other checks read it, because they must not create a window.
    public var lastMainWindow: BrowserWindowModel? { windows.first { $0.kind == .main && !$0.isPrivate } }

    /// The window that sidebar commands act on: the last main window, or, while none is open, the front one of the main windows that reopen from `windowsToReopen` (window rule 7).
    public func sidebarTarget() -> BrowserWindowModel { lastMainWindow ?? reopenWindows(windowsToReopen)[0] }

    /// History stays in the requesting Persona, including requests from a small window.
    /// Private windows read the default Persona's saved history in a regular window.
    public func historyTarget() -> BrowserWindowModel {
        let persona = activeWindow.flatMap { $0.isPrivate ? nil : $0.personaID } ?? Persona.defaultID
        if let window = windows.first(where: { $0.kind == .main && !$0.isPrivate && $0.personaID == persona }) { return window }
        let space = preferredSpace(in: persona)
        let record = SessionSnapshot.WindowRecord(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true)
        return makeWindow(from: record, kind: .main)
    }

    /// Opening a notification selects its still-waiting conversation without navigating the user's page: in a window that already shows it, else in a main window of the owner's Persona, one without a panel first, whose composer draft stays kept otherwise.
    /// A task-ended notice's click: the conversation opens, the running session or the one Arch kept, in a window already showing it, or else a main window of its Persona, as for a waiting agent; no card needs to wait.
    func showEndedAgent(_ ownerID: UUID) {
        guard let agents else { return }
        if let privateID = agents.session(withID: ownerID)?.privateSessionID {
            // A private window's session opens in its own private window, which it never leaves.
            guard let window = windows.first(where: { $0.privateSessionID == privateID && $0.privateOwnerID == nil }) else { return }
            window.openAgentConversation(ownerID)
            window.nsWindow?.makeKeyAndOrderFront(nil)
            return
        }
        guard let personaID = agents.session(withID: ownerID)?.personaID ?? agents.savedSessions.first(where: { $0.id == ownerID })?.personaID else { return }
        let ownMain = windows.filter { $0.kind == .main && !$0.isPrivate && $0.personaID == personaID }
        let window = windows.first { !$0.isPrivate && $0.agentPanel == .session(ownerID) } ?? ownMain.first { $0.agentPanel == nil } ?? ownMain.first
            ?? windows.first { !$0.isPrivate } ?? sidebarTarget()
        window.openAgentConversation(ownerID)
        window.nsWindow?.makeKeyAndOrderFront(nil)
    }

    /// A reply typed in an agent notice goes to its session without bringing Arch forward; one that could not go waits in the conversation's message field, which then opens as at a click on the notice.
    func takeAgentReply(_ reply: AgentAttention.Reply) {
        guard let agents else { return }
        Task { @MainActor [weak self] in
            guard await !agents.takeNotificationReply(reply), agents.session(withID: reply.ownerID) != nil else { return }
            NSApp.activate()
            self?.showEndedAgent(reply.ownerID)
        }
    }

    func showWaitingAgent(_ ownerID: UUID) {
        guard let agents, agents.pendingAttention(for: ownerID) else { return }
        // An outside call's card waits on the tab or window it concerns, never in the agent panel: that window comes forward.
        guard let session = agents.session(withID: ownerID) else {
            guard let card = agents.outsideCards.first(where: { $0.ownerID == ownerID }) else { return }
            let tab = card.tabID.flatMap { id in allTabs.first { $0.id == id } }
            let target = tab.flatMap { self.window(showing: $0) } ?? outsideCardWindow
            if let nsWindow = target?.nsWindow {
                if nsWindow.isMiniaturized { nsWindow.deminiaturize(nil) }
                nsWindow.makeKeyAndOrderFront(nil)
            }
            return
        }
        if let privateID = session.privateSessionID {
            guard let window = windows.first(where: { $0.privateSessionID == privateID && $0.privateOwnerID == nil }) else { return }
            window.showAgentSession(ownerID)
            window.nsWindow?.makeKeyAndOrderFront(nil)
            return
        }
        let panel = AgentPanelContent.session(ownerID)
        let ownMain = windows.filter { $0.kind == .main && !$0.isPrivate && $0.personaID == session.personaID }
        let window = windows.first { !$0.isPrivate && $0.agentPanel == panel } ?? ownMain.first { $0.agentPanel == nil } ?? ownMain.first
            ?? windows.first { !$0.isPrivate && $0.agentPanel == nil } ?? windows.first { !$0.isPrivate } ?? sidebarTarget()
        window.showAgentSession(ownerID)
        window.nsWindow?.makeKeyAndOrderFront(nil)
    }

    /// The Persona of the sidebar target, read without opening a window: the last main window's, or, while none is open, that of the space the front window of `windowsToReopen` would open on, or of the first space once that one is gone, as `currentSpace` falls back. The Bookmarks menu lists its favorites, and the imports go to it unless the user picks another.
    package var sidebarTargetPersonaID: Persona.ID {
        if let window = lastMainWindow { return window.personaID }
        return (spaces.first { $0.id == windowsToReopen[0].currentSpaceID } ?? spaces[0]).resolvedPersonaID
    }

    /// Opens the saved session's main windows once at launch, after the app has built its menus.
    public func restoreWindows() {
        if !isQuitting, windows.allSatisfy({ $0.privateOwnerID != nil && $0.nsWindow?.isVisible != true }) { reopenWindows(windowsToReopen) }
    }

    /// New Window: opens a main window on the active window's current space, or on the last main window's while none is open, with no tab selected (open decision 8).
    @discardableResult
    public func openWindow() -> BrowserWindowModel {
        let spaceID = windows.first { !$0.isPrivate }?.currentSpaceID ?? windowsToReopen[0].currentSpaceID
        let window = makeWindow(from: SessionSnapshot.WindowRecord(id: UUID(), frame: nil, currentSpaceID: spaceID, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        window.nsWindow?.makeKeyAndOrderFront(nil)
        return window
    }

    /// Opens main windows as their records describe them, front to back, and returns them in that order. Each shows its saved tab, which a window in front of it then gives up when it shows the tab as a pane of its split view (window rule 2), or its space's first free tab when the tab has closed (window rule 3).
    @discardableResult
    private func reopenWindows(_ records: [SessionSnapshot.WindowRecord]) -> [BrowserWindowModel] {
        var reopened: [BrowserWindowModel] = []
        // The windows' selections and spaces, and what other windows give up for them, post no events.
        eventSource.restoringWindows {
            // Created back to front, so that `windows` lists them front to back.
            reopened = Array(records.reversed().map { makeWindow(from: $0, kind: .main) }.reversed())
            // Selecting before the windows show puts the pages in place when they first draw. Every window takes its own tab before any window falls back, so that no window falls back to a tab that another one had.
            for (window, record) in zip(reopened, records) {
                if let tab = allTabs.first(where: { $0.id == record.selectedTabID }) { window.selectTab(tab.id) }
            }
            for window in reopened where window.selectedTabID == nil {
                window.selectTab(window.firstFreeTab(inSpace: window.currentSpaceID)?.id)
            }
        }
        // The front window comes forward last, so it becomes key.
        reopened.reversed().forEach { $0.nsWindow?.makeKeyAndOrderFront(nil) }
        return reopened
    }

    /// Creates a hidden window of `kind` as `record` describes it, on the first space when the record's space is gone. A main window without a frame cascades from the main window that last became main; a small window centers its remembered size on the opening pointer or cascades from another small window. It goes first in `windows`, as it is about to come to the front, before its views exist.
    func makeWindow(from record: SessionSnapshot.WindowRecord, kind: BrowserWindowKind) -> BrowserWindowModel {
        let source = windows.first { $0.kind == kind }?.nsWindow
        var record = record
        if !spaces.contains(where: { $0.id == record.currentSpaceID }) { record.currentSpaceID = spaces[0].id }
        let window = BrowserWindowModel(session: self, record: record, kind: kind)
        windows.insert(window, at: 0)
        windowControllers.append(BrowserWindowController(model: window, cascadingFrom: source))
        updateFocusedTab()
        return window
    }

    /// Makes `window` the active window.
    func windowDidBecomeMain(_ window: BrowserWindowModel) {
        if let index = windows.firstIndex(where: { $0 === window }), index > 0 {
            var reordered = windows
            reordered.insert(reordered.remove(at: index), at: 0)
            windows = reordered
        }
        updateFocusedTab()
        automaticPictureInPicture.refresh(self)
    }

    /// Window rule 5: a main window's tabs stay open, and a small window closes with its tab or once a main window takes it. The window lets go of what it shows and leaves the list, and the panes it showed go to the windows whose split views have them, with their prompts. A main window's record stays for the next main window and, while no main window is open, the saved session, which the change of `windows` saves.
    func windowWillClose(_ window: BrowserWindowModel) {
        automaticPictureInPicture.windowWillClose(window)
        // The tabs the window showed were in view until now, as the archive timer and the saved session count the tabs of open windows, also when closing the last main window quits.
        window.paneTabs.forEach { $0.lastActivatedAt = Date() }
        window.prepareToClose()
        if window.kind == .main, !window.isPrivate { windowsToReopen = [window.record] }
        windows.removeAll { $0 === window }
        if let id = window.privateSessionID {
            if windows.contains(where: { $0.privateSessionID == id }) {
                for tab in window.privateTabs { removeTab(tab, closedRecord: nil, reason: .user) }
            } else {
                closePrivateSession(id)
            }
        }
        applyPendingSyncEngines()
        windows.forEach { $0.updateShownTabs() }
        updateFocusedTab()
        // AppKit goes on closing the window after this, so its controller, which owns it, goes on the next turn of the run loop.
        if let index = windowControllers.firstIndex(where: { $0.model === window }) {
            let controller = windowControllers.remove(at: index)
            DispatchQueue.main.async { withExtendedLifetime(controller) {} }
        }
    }

    /// The window that shows the tab, as its selected tab or a pane of its split view, or nil while no window shows it.
    func window(showing tab: Tab) -> BrowserWindowModel? {
        windows.first { $0.shows(tab) || $0.showsInAgentPanel(tab) }
    }

    /// The window whose page area shows outside calls' cards that no tab's page shows: the one the last such card opened in, or, once it closed, the first main window that is not private.
    var outsideCardWindow: BrowserWindowModel? {
        windows.first { $0.id == outsideCardWindowID } ?? windows.first { $0.kind == .main && !$0.isPrivate }
    }

    /// The browser window whose AppKit window is `nsWindow`, or nil for any other window, such as Settings or the developer tools.
    public func window(for nsWindow: NSWindow?) -> BrowserWindowModel? {
        guard let nsWindow else { return nil }
        return windows.first { $0.nsWindow === nsWindow }
    }

    /// Window rule 2: before `window` shows the tab it selected, every other window that shows the tab gives it up (`BrowserWindowModel.giveUp(_:lastLook:)`). Then every window updates its panes: `window` shows the tab, and the panes that no window shows any longer, the ones `window` left among them, show again in the windows whose split views or selections have them (window rule 1).
    ///
    /// A main window that shows the loaded page on screen keeps it until its viewport is captured, and its docked tools' with it, so that the placeholder puts that still over the page at its size before the page leaves, once the still is on screen, and nothing about the pane changes as it stops moving. `window` keeps showing the panes it showed meanwhile (`BrowserWindowModel.panesUntilArrival`). A capture that takes longer than `lastLookWait` does not hold the move back; the placeholder then takes the still when it arrives. Returns whether the move waits; `then` runs once it has happened, and not when another selection replaced it meanwhile.
    @discardableResult
    func release(_ tab: Tab?, except window: BrowserWindowModel, then: (() -> Void)? = nil) -> Bool {
        window.cancelArrival()
        // A later selection of the same tab supersedes a pending move to another window.
        // Invalidate its request before either capture or its display callback can move the tab.
        if let tab, let superseded = windows.first(where: { $0.arrivingTabID == tab.id }) {
            superseded.cancelArrival()
            superseded.updateShownTabs()
        }
        guard let tab, tab.isLoaded, tab.webContents.view.window != nil,
              let holder = windows.first(where: { $0 !== window && $0.kind == .main && $0.shows(tab) && !$0.showsInAgentPanel(tab) }) else {
            releaseNow(tab, except: window)
            return false
        }
        let arrivalID = UUID()
        window.arrival = (arrivalID, tab.id)
        holder.lastTransferID = arrivalID
        // The tools docked beside the page leave with it, so their last look is taken with the page's, in the same wait (`BrowserWindowModel.placeholderCoversTools`).
        let takesTools = holder.selectedTabID == tab.id && holder.paneTabs.count <= 1 && holder.devToolsDock.dockedSide != nil && tab.webContents.devTools?.isOpen == true
        var hasMoved = false
        var page: NSImage?? = nil
        let placement = takesTools ? holder.devToolsDock.stillPlacement : nil
        var tools: DevToolsStill?? = placement == nil ? .some(nil) : nil
        let move = { [weak self, weak window, weak holder, weak tab] in
            guard !hasMoved else { return }
            hasMoved = true
            guard let self, let window, window.arrival?.id == arrivalID else { return }
            guard let tab, self.allTabs.contains(where: { $0 === tab }) else {
                window.arrival = nil
                return window.updateShownTabs()
            }
            let lastLook = page ?? nil, toolsLook = tools ?? nil
            // The window that shows the page puts its still over it first, and gives the page up only once the still is on screen (`BrowserWindowModel.coverBeforeGivingUp(_:lastLook:toolsLook:then:)`): the page's views leave at once, and a still that came in with them would draw only a few frames after, leaving the page's place empty meanwhile.
            let proceed = { [weak self, weak window, weak holder, weak tab] in
                guard let self, let window, window.arrival?.id == arrivalID, let tab, self.allTabs.contains(where: { $0 === tab }) else {
                    if let tab { holder?.endLeaving(tab) }
                    if let window, window.arrival?.id == arrivalID {
                        window.arrival = nil
                        window.updateShownTabs()
                    }
                    return
                }
                window.prepareForArrival(of: tab, id: arrivalID)
                window.arrival = nil
                self.releaseNow(tab, except: window, holder: holder, lastLook: lastLook, toolsLook: toolsLook)
                // A holder that stopped showing the page meanwhile, as when it selected another tab, gave nothing up, and keeps no still for it.
                holder?.endLeaving(tab)
                then?()
            }
            guard let holder, holder.coverBeforeGivingUp(tab, lastLook: lastLook, toolsLook: toolsLook, then: proceed) else {
                return proceed()
            }
        }
        let arrive = { [weak holder, weak tab] in
            // A capture after the move goes to the placeholder that waits for it.
            guard !hasMoved else {
                if let holder, holder.lastTransferID == arrivalID, let tab {
                    if case .some(let image?) = page { holder.showLastLook(image, of: tab) }
                    if case .some(let image?) = tools { holder.showToolsLastLook(image, of: tab) }
                }
                return
            }
            if page != nil, tools != nil { move() }
        }
        tab.webContents.captureLastLook { image in
            DispatchQueue.main.async { page = .some(image); arrive() }
        }
        if let placement {
            tab.webContents.devTools?.captureView { image in
                DispatchQueue.main.async {
                    tools = .some(image.map { DevToolsStill(image: $0, placement: placement) })
                    arrive()
                }
            }
        }
        // Open tools, beside the page or inside its view, take longer to capture, and the page waits for them, so that the placeholder never shows their place empty.
        let wait = takesTools || tab.webContents.devTools?.isOpen == true ? Self.toolsLookWait : Self.lastLookWait
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { move() }
        return true
    }

    /// How long a move waits for the page's last look at most: one capture usually arrives within a few frames.
    static let lastLookWait: TimeInterval = 0.15
    /// How long a move waits for the last look of a page with open developer tools at most, which their capture usually takes a little longer than the page's.
    static let toolsLookWait: TimeInterval = 0.5

    private func releaseNow(_ tab: Tab?, except window: BrowserWindowModel, holder: BrowserWindowModel? = nil, lastLook: NSImage? = nil, toolsLook: DevToolsStill? = nil) {
        if let tab {
            for other in windows where other !== window && (other.shows(tab) || other.showsInAgentPanel(tab)) {
                other.giveUp(tab, lastLook: other === holder ? .taken(lastLook, tools: toolsLook) : .capture)
            }
        }
        // `window` first, so that a window that gave the tab up and keeps it selected does not take it straight back.
        window.updateShownTabs()
        windows.forEach { if $0 !== window { $0.updateShownTabs() } }
    }

    /// The tab of `focusedTabID`.
    public var focusedTab: Tab? { allTabs.first { $0.id == focusedTabID } }

    /// Follows a window's new selection.
    func windowDidSelect(_ window: BrowserWindowModel) {
        if window === activeWindow {
            updateFocusedTab()
            automaticPictureInPicture.refresh(self)
        }
    }

    /// Makes the active window's selected tab the focused tab. Every change of the active window or of its selection goes through here, so `focusedTabID` publishes each one.
    private func updateFocusedTab() {
        let id = activeWindow?.selectedTabID
        if focusedTabID != id { focusedTabID = id }
    }

    /// Stops the page reader's replies after `window`'s reader hides or the window closes: those about the tabs the window shows while another window shows the reader, or every reply once no other window does.
    func pageReaderDidHide(in window: BrowserWindowModel) {
        if windows.contains(where: { $0 !== window && $0.isPageReaderVisible }) {
            pageAssistant.stopReaderReplies(ofTabs: window.shownTabIDs)
        } else {
            pageAssistant.stopReaderReplies()
        }
    }

    /// Closes the question popovers that windows show about the tab's page, which the tab has left.
    func closePageQuestions(ofTab id: UUID) {
        windows.forEach { $0.closePageQuestion(ofTab: id) }
    }

    // MARK: Small windows

    /// Settings ▸ General saves under this key whether links from other apps may open in small windows.
    public static let opensLinksInSmallWindowKey = "ARCHOpensLinksInSmallWindow"

    /// Whether links from other apps may open in small windows while nothing is saved under `opensLinksInSmallWindowKey`.
    public static let opensLinksInSmallWindowByDefault = true

    /// How long after Arch becomes active a link still counts as arriving while Arch was in the background, because the app that sends a link can activate Arch just before the link arrives. `docs/windows-personas.md` (Small window) says how the value was chosen.
    nonisolated static let smallWindowActivationGrace: TimeInterval = 0.5

    /// Whether a link from another app opens in a small window, judged by timing alone, so the caller checks the preference under `opensLinksInSmallWindowKey` first: Arch was not active when the link arrived, or became active at `becameActiveAt`, less than `smallWindowActivationGrace` before `now`. A nil `becameActiveAt` means Arch has been active since it launched.
    public nonisolated static func opensLinkInSmallWindow(isAppActive: Bool, becameActiveAt: Date?, now: Date) -> Bool {
        guard isAppActive else { return true }
        guard let becameActiveAt else { return false }
        return now.timeIntervalSince(becameActiveAt) < smallWindowActivationGrace
    }

    /// AppKit delivers documents and `open location` to the same delegate method. Only an Open Documents event can open a local HTML file.
    public nonisolated static func address(forOpened opened: URL, event: NSAppleEventDescriptor?) -> URL? {
        guard opened.isFileURL else { return webAddress(forOpened: opened) }
        guard event?.eventClass == kCoreEventClass, event?.eventID == kAEOpenDocuments,
              opened.host?.isEmpty != false, ["html", "htm"].contains(opened.pathExtension.lowercased()),
              (try? opened.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return opened
    }

    /// The web address that a link from another app or an `open location` script names, or `nil` when it names none: only an http or https address opens, so a file, `mailto:`, or other address is dropped. A script's text may lack a scheme, so it is read as the address field reads it. AppKit escapes that text, spaces among them, so it is read with its escapes decoded first, then as it came for escapes the script wrote itself, as in a query's `%20`; escapes in a host stand for text that is no address.
    public nonisolated static func webAddress(forOpened opened: URL) -> URL? {
        let address: URL?
        if opened.scheme != nil {
            address = opened
        } else {
            let text = opened.absoluteString
            address = text.removingPercentEncoding.flatMap(url(forInput:))
                ?? url(forInput: text).flatMap { $0.host(percentEncoded: true)?.contains("%") == false ? $0 : nil }
        }
        guard let scheme = address?.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return address
    }

    /// The app sets this to name the shortcut of the menu bar command whose action has the given name, such as `goBack`, which Settings can change, in the tooltips of the buttons that run the same command. Nil for a command without a shortcut.
    public var menuShortcut: (String) -> String? = { _ in nil }

    /// Opens `url` in a small window of its own, made key and ordered front, in a new tab of the default engine. The tab belongs to the space it moves to: the last main window's current space, or the last closed main window's, or the first space once that one is gone, and to that space's Persona (open decision 6).
    @discardableResult
    public func openSmallWindow(url: URL) -> BrowserWindowModel {
        let lastSpaceID = lastMainWindow?.currentSpaceID ?? windowsToReopen[0].currentSpaceID
        let spaceID = spaces.contains { $0.id == lastSpaceID } ? lastSpaceID : spaces[0].id
        let origin = spaces.first { $0.id == spaceID } ?? spaces[0]
        let source = lastMainWindow
        guard let destination = destination(forOpening: origin, url: url) else {
            return openSmallWindow(url: url, engine: defaultEngine, spaceID: spaceID, personaID: origin.resolvedPersonaID)
        }
        let opened = openSmallWindow(url: url, engine: defaultEngine, spaceID: destination.space.id, personaID: destination.space.resolvedPersonaID)
        if let tab = opened.selectedTab { showSiteRuleToast(for: tab, destination: destination, source: source, target: opened) }
        return opened
    }

    /// A resolved site-rule destination takes precedence over small windows and their host exceptions.
    @discardableResult
    public func openExternalLink(_ url: URL, prefersSmallWindow: Bool, destinationSpaceID: UUID? = nil) -> BrowserWindowModel {
        let spaceID = destinationSpaceID ?? lastMainWindow?.currentSpaceID ?? windowsToReopen[0].currentSpaceID
        let space = spaces.first { $0.id == spaceID } ?? spaces[0]
        if destinationSpaceID == nil, let destination = destination(forOpening: space, url: url) {
            let tab = openRoutedTab(url: url, destination: destination, source: lastMainWindow, background: false)
            return window(showing: tab) ?? regularWindow(in: destination.space.id)
        }
        let hasDestination = destinationSpaceID != nil || siteRule(for: url).flatMap(siteRuleDestination) != nil
        if RegularWindowSites(in: userDefaults).opensInSmallWindow(url, prefersSmallWindow: prefersSmallWindow, hasSiteRuleDestination: hasDestination) {
            return openSmallWindow(url: url, engine: defaultEngine, spaceID: space.id, personaID: space.resolvedPersonaID)
        }
        let target = regularWindow(in: space.id)
        let tab = openTab(url: url, in: space.id, select: false)
        target.selectTab(tab.id)
        target.nsWindow?.makeKeyAndOrderFront(nil)
        target.focusPage()
        return target
    }

    /// Prefer the frontmost regular window in the space, then one in that space's Persona.
    public func regularWindow(in spaceID: UUID) -> BrowserWindowModel {
        let personaID = personaID(ofSpace: spaceID)
        return windows.first { $0.kind == .main && !$0.isPrivate && $0.currentSpaceID == spaceID }
            ?? windows.first { $0.kind == .main && !$0.isPrivate && $0.personaID == personaID }
            ?? makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: spaceID, selectedTabID: nil, isSidebarVisible: true), kind: .main)
    }

    func alwaysOpenSmallWindowSiteInRegularWindow(_ window: BrowserWindowModel) {
        guard window.kind == .small, !window.isPrivate, !window.isSelectedPageCovered,
              let host = RegularWindowSites.host(from: window.selectedTab?.url) else { return }
        var sites = RegularWindowSites(in: userDefaults)
        _ = sites.add(host.contains(":") ? "[\(host)]" : host)
        sites.save()
        moveToMainWindow(window, destination: regularWindow(in: window.currentSpaceID))
    }

    /// An address Arch opens keeps its requested engine if this Persona temporarily needs a fallback.
    func openSmallWindow(url: URL?, engine: EngineKind, spaceID: UUID, personaID: Persona.ID) -> BrowserWindowModel {
        let contents = makeWebContents(url: url, engine: engine, state: nil, in: personaID)
        return openSmallWindow(contents, spaceID: spaceID, personaID: personaID, preferredEngine: engine, isInitialPresentation: true)
    }

    /// Opens a small window, made key and ordered front, on a new tab for `webContents`, which a runtime of the Persona created. The tab moves to the space `spaceID`, or to the Persona's preferred space when that space belongs to another Persona. It stays in `tabs`, so that sheets, permissions, downloads, Now Playing, and `session.json` handle it as any other, while its space's list leaves it out.
    @discardableResult
    func openSmallWindow(_ webContents: any EngineWebContents, spaceID: UUID, personaID: Persona.ID, opener: (any EngineWebContents)? = nil, preferredEngine: EngineKind? = nil, isInitialPresentation: Bool = false) -> BrowserWindowModel {
        if let window = windows.first(where: { $0.privateSessionID == personaID }) {
            window.showOpenedPage(webContents, personaID: personaID, opener: opener, preferredEngine: preferredEngine)
            return window
        }
        let spaceID = self.spaceID(spaceID, orPreferredIn: personaID)
        let tab = makeTab(webContents, id: UUID(), spaceID: spaceID, personaID: personaID, pinned: false)
        if let preferredEngine { tab.preferredEngine = preferredEngine }
        tab.isInSmallWindow = true
        tab.opener = opener
        tabs.append(tab)
        let window = makeWindow(from: SessionSnapshot.WindowRecord(id: UUID(), frame: nil, currentSpaceID: spaceID, selectedTabID: nil, isSidebarVisible: false), kind: .small)
        window.selectTab(tab.id)
        if let controller = windowControllers.first(where: { $0.model === window }) {
            controller.isInitialSmallPresentation = isInitialPresentation
            controller.showWindow(nil)
        }
        window.nsWindow?.makeKeyAndOrderFront(nil)
        window.focusPage()
        return window
    }

    /// Open in Main Window: the small window's tab joins the end of its space's open tabs, and the sidebar target selects it, which takes it from the small window (window rule 2) and so closes that window, then comes forward with the page focused. The page moves without loading again. The tab's space is still there, because deleting a space moves its tabs, a small window's among them.
    public func moveToMainWindow(_ smallWindow: BrowserWindowModel, destination: BrowserWindowModel? = nil) {
        guard smallWindow.kind == .small, !smallWindow.isPrivate, let tab = smallWindow.selectedTab, !tab.isPrivate,
              destination?.isPrivate != true, let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.isInSmallWindow = false
        var reordered = tabs
        reordered.append(reordered.remove(at: index))
        tabs = reordered
        let panel = smallWindow.agentPanel
        let draft = smallWindow.resumableAgentDraft
        var target = destination ?? sidebarTarget()
        if let draft, !target.canReceiveAgentDraft(draft) {
            // Another window can hold this space's second draft without replacing the first.
            target = windows.first { $0.kind == .main && $0.personaID == draft.personaID && $0.canReceiveAgentDraft(draft) }
                ?? makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: draft.spaceID, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        }
        target.selectTab(tab.id)
        if let draft { target.receiveAgentDraft(draft, showing: panel == .composer(draft)) }
        if case .session(let id) = panel, target.agentPanel == nil {
            target.showAgentSession(id)
        }
        target.nsWindow?.makeKeyAndOrderFront(nil)
        target.focusPage()
    }

    /// `hand_to_user` on an agent tab: the tab shows in a small window of its own, made key and ordered front, without loading again and without changing what a main window selects. It keeps its space, Persona, and folder, and its place among the folder's tabs, so the folder stays while the tab is away, and the agent still reaches it. Returns the window, or nil for a tab that is not an agent tab of a space, already in a small window, or private.
    /// `sourceFrame`, a frame on the screen, is where the window grows from instead of the pointer, as for the agent panel's Open in Small Window, and `snapshot`, the page's last look there, covers the page while the window grows, since the growing image cannot draw the engine's pixels. Without a snapshot the window fades in with its live page instead of growing.
    func showAgentTabInSmallWindow(_ tab: Tab, growingFrom sourceFrame: CGRect? = nil, snapshot: NSImage? = nil) -> BrowserWindowModel? {
        guard canShowInSmallWindow(tab), let spaceID = tab.spaceID else { return nil }
        tab.isInSmallWindow = true
        let window = makeWindow(from: SessionSnapshot.WindowRecord(id: UUID(), frame: nil, currentSpaceID: spaceID, selectedTabID: nil, isSidebarVisible: false), kind: .small)
        window.selectTab(tab.id)
        if let controller = windowControllers.first(where: { $0.model === window }) {
            controller.isInitialSmallPresentation = snapshot != nil
            controller.presentationSourceFrame = sourceFrame
            controller.presentationPageImage = snapshot
            controller.showWindow(nil)
        }
        window.nsWindow?.makeKeyAndOrderFront(nil)
        window.focusPage()
        return window
    }

    /// Whether `showAgentTabInSmallWindow(_:growingFrom:snapshot:)` shows the tab: an agent tab of a space of this session, not private and not in a small window already.
    private func canShowInSmallWindow(_ tab: Tab) -> Bool {
        tab.agentOwnerID != nil && !tab.isPrivate && !tab.isInSmallWindow && tab.spaceID != nil && tabs.contains(where: { $0 === tab })
    }

    /// `hand_to_user` in the agent panel: `window`'s panel holds the agent tab (`BrowserWindowModel.holdInAgentPanel(_:)`), which keeps its folder and place there. False for a tab that is not an agent tab of a space, is in a small window, or is private, or for a window that is not a main window of a Persona.
    func showAgentTabInAgentPanel(_ tab: Tab, in window: BrowserWindowModel, focusesPage: Bool = true) -> Bool {
        guard tab.agentOwnerID != nil, !tab.isPrivate, !tab.isInSmallWindow, tab.spaceID != nil, window.kind == .main, !window.isPrivate,
              windows.contains(where: { $0 === window }), tabs.contains(where: { $0 === tab }) else { return false }
        window.holdInAgentPanel(tab, focusesPage: focusesPage)
        return true
    }

    /// The agent tabs that the agent panel's Open in Small Window moved into a small window while `hand_to_user`'s step goes on, which the step's end puts back in their folders as the Small Window host does (`BrowserAgentHost.handAgentTab(_:to:)`).
    private(set) var agentTabsMovedFromPanel: Set<UUID> = []

    /// The agent panel's Open in Small Window: `window`'s panel lets go of the tab it holds for `hand_to_user`, and the tab shows in a small window of its own (`showAgentTabInSmallWindow(_:growingFrom:)`), which grows from `sourceFrame` on the screen showing `snapshot` over its page. The page leaves the panel before the small window shows it (window rule 1). Nil, leaving the panel as it is, for a tab the panel does not hold or show, as after an explicit selection elsewhere, or one a small window cannot show.
    @discardableResult
    func moveAgentPanelTabToSmallWindow(_ tab: Tab, from window: BrowserWindowModel, growingFrom sourceFrame: CGRect? = nil, snapshot: NSImage? = nil) -> BrowserWindowModel? {
        guard window.agentPanelTabID == tab.id, window.showsInAgentPanel(tab), windows.contains(where: { $0 === window }), canShowInSmallWindow(tab) else { return nil }
        window.releaseAgentPanelTab(tab.id)
        guard let small = showAgentTabInSmallWindow(tab, growingFrom: sourceFrame, snapshot: snapshot) else { return nil }
        agentTabsMovedFromPanel.insert(tab.id)
        return small
    }

    /// Ends `hand_to_user`'s hold for the Agent Panel host once the step ends: the panel's hold ends, and a tab that Open in Small Window moved goes back to its folder from the small window, as `returnAgentTab(_:from:folderID:spaceID:)` does.
    func endAgentPanelHandOff(of tab: Tab, in window: BrowserWindowModel?, folderID: UUID?, spaceID: UUID?) {
        window?.releaseAgentPanelTab(tab.id)
        guard agentTabsMovedFromPanel.remove(tab.id) != nil, let small = windows.first(where: { $0.kind == .small && $0.shows(tab) }) else { return }
        returnAgentTab(tab, from: small, folderID: folderID, spaceID: spaceID)
    }

    /// Puts a tab that `showAgentTabInSmallWindow(_:)` showed back in its folder, at the place it kept, and closes the small window, which then shows nothing. A tab the user moved meanwhile, to a main window or another space, or closed with its window, stays where it is.
    func returnAgentTab(_ tab: Tab, from window: BrowserWindowModel, folderID: UUID?, spaceID: UUID?) {
        guard tab.isInSmallWindow, tab.folderID == folderID, tab.spaceID == spaceID, window.kind == .small, window.selectedTabID == tab.id,
              windows.contains(where: { $0 === window }), tabs.contains(where: { $0 === tab }) else { return }
        tab.isInSmallWindow = false
        window.close()
    }

    /// The space a small window's tab moves to when the window switches to the Persona `personaID` (open decision 6): the current space of the Persona's front main window, or the Persona's first space.
    func smallWindowDestination(in personaID: Persona.ID) -> Space {
        windows.first { $0.kind == .main && $0.personaID == personaID }?.currentSpace ?? spaces(in: personaID).first ?? preferredSpace(in: personaID)
    }

    /// Switching Personas uses its preferred destination; the place menu can also choose a specific space.
    public func moveSmallWindow(_ window: BrowserWindowModel, toPersona personaID: Persona.ID) {
        guard personas.contains(where: { $0.id == personaID }) else { return }
        moveSmallWindow(window, toSpace: smallWindowDestination(in: personaID).id)
    }

    /// Within a Persona the live page moves without reloading. A different Persona creates a new page in its own profile.
    func moveSmallWindow(_ window: BrowserWindowModel, toSpace spaceID: UUID) {
        guard window.kind == .small, let old = window.selectedTab,
              let space = spaces.first(where: { $0.id == spaceID }), old.spaceID != spaceID else { return }
        let personaID = space.resolvedPersonaID
        if old.personaID == personaID {
            old.folderID = nil
            old.spaceID = spaceID
            removeEmptyAgentFolders()
            agentNetwork.scheduleRefresh()
            window.currentSpaceID = spaceID
            scheduleSave()
            return
        }
        let engine = old.preferredEngine
        let tab = makeTab(makeWebContents(url: old.url, engine: engine, state: nil, in: personaID), id: UUID(), spaceID: space.id, personaID: personaID, pinned: false)
        tab.preferredEngine = engine
        tab.isInSmallWindow = true
        tabs.append(tab)
        window.selectTab(tab.id)
        removeTab(old, closedRecord: nil, reason: .user)
        window.focusPage()
    }

    // MARK: Engines

    /// The engines a tab can use.
    public var availableEngines: [EngineKind] { registry.registeredKinds }

    /// The engine for new tabs that no page opened. Settings changes it, and the change applies to the next new tab.
    public var defaultEngine: EngineKind {
        get { registry.defaultKind }
        set {
            objectWillChange.send()
            registry.defaultKind = newValue
        }
    }

    /// Where every engine keeps its data.
    private static func engineConfiguration(userDataDirectory: URL) -> EngineApplicationConfiguration {
        EngineApplicationConfiguration(userDataDirectory: userDataDirectory, cacheDirectory: userDataDirectory.appendingPathComponent("Cache"))
    }

    /// Creates an engine's application, or nil for an engine that is not registered. Throws the engine's reason when it cannot start.
    private static func makeApplication(_ kind: EngineKind, registry: EngineRegistry, userDataDirectory: URL) throws -> (any EngineApplication)? {
        guard let engine = registry.engine(for: kind) else { return nil }
        return try engine.makeApplication(configuration: engineConfiguration(userDataDirectory: userDataDirectory))
    }

    /// Makes the session the application's delegate and keeps the application for the engine's runtimes.
    private func start(_ application: any EngineApplication) {
        application.delegate = self
        applications[application.engineKind] = application
    }

    /// The engine's application, started on first use. Returns nil when the engine cannot start, and the engine start log keeps its reason.
    private func application(for kind: EngineKind) -> (any EngineApplication)? {
        if let application = applications[kind] { return application }
        var started: (any EngineApplication)?
        do {
            started = try Self.makeApplication(kind, registry: registry, userDataDirectory: userDataDirectory)
        } catch {
            engineStartLog.record(EngineStartFailure(engine: kind, persona: nil, error: error))
        }
        guard let application = started else {
            enginesThatDidNotStart.insert(kind)
            return nil
        }
        enginesThatDidNotStart.remove(kind)
        start(application)
        return application
    }

    /// The Persona's runtimes and plugins, created empty on first use.
    private func engines(of personaID: Persona.ID) -> PersonaEngines {
        if let engines = personaEngines[personaID] { return engines }
        let engines = PersonaEngines(personaID: personaID, cookieRecord: CookieSync.recordURL(ofPersona: personaID, in: userDataDirectory))
        personaEngines[personaID] = engines
        return engines
    }

    /// Uses the requested engine when its profile opens, otherwise another registered engine in the same Persona. Nil when no engine opens a profile for the Persona, as when its profile folder cannot open or a synced deletion has removed the Persona while one of its pages still asks; each caller then leaves the page unopened instead of stopping the app.
    func runtime(for kind: EngineKind, in personaID: Persona.ID) -> EngineRuntime? {
        if privateRuntimes[personaID] != nil { return privateRuntime(for: kind, sessionID: personaID) }
        let engines = engines(of: personaID)
        if let runtime = engines.runtimes[kind] ?? startRuntime(kind, in: engines) { return runtime }
        for fallback in registry.registeredKinds where fallback != kind {
            if let runtime = engines.runtimes[fallback] ?? startRuntime(fallback, in: engines) { return runtime }
        }
        return nil
    }

    /// Creates the Persona's profile and browser in the engine and connects them to the session: the Persona's web extensions, their downloads, the download settings, the remembered permissions, and the Persona's cookie copies. Returns nil when the engine cannot start or the Persona is not listed; the engine start log keeps the reason of a profile that did not open.
    private func startRuntime(_ kind: EngineKind, in engines: PersonaEngines) -> EngineRuntime? {
        guard let application = application(for: kind), let persona = personas.first(where: { $0.id == engines.personaID }) else { return nil }
        // Both engines create a profile before `createBrowserContext` returns.
        var created: Result<any EngineBrowserContext, any Error>?
        application.createBrowserContext(storageIdentifier: persona.storageIdentifier) { created = $0 }
        if case .failure(let error)? = created { engineStartLog.record(EngineStartFailure(engine: kind, persona: persona, error: error)) }
        guard let context = try? created?.get() else { return nil }
        let browser = application.createBrowser(context: context)
        let runtime = EngineRuntime(kind: kind, personaID: persona.id, context: context, browser: browser)
        engines.runtimes[kind] = runtime
        if let extensions = context.extensions { engines.webExtensions?.profileDidStart(with: extensions, of: kind) }
        context.downloads.delegate = self
        context.delegate = self
        followDownloadSettings(of: context)
        permissionAnswers.follow(context, of: persona.id)
        downloads += context.downloads.items.map { DownloadEntry(item: $0, personaID: persona.id, session: self) }
        let personaID = persona.id
        browser.cookiesDidChange = { [weak engines, weak self] in
            engines?.cookieSync.scheduleCopy(from: kind)
            self?.googleAccounts.cookiesDidChange(in: personaID)
        }
        // An engine that starts after another in the Persona takes what the running engine changed since the two stores last agreed. This first copy of a launch reads the Persona's record of that agreement, so it also carries what one engine changed while the other was not running (`CookieSync`).
        if let source = engines.runtimes.values.first(where: { $0.kind != kind }) {
            engines.cookieSync.copy(from: source, to: runtime) {}
        }
        return runtime
    }

    /// The runtime that created the tab's web contents.
    func runtime(of tab: Tab) -> EngineRuntime? {
        privateRuntimes[tab.personaID]?[tab.engineKind] ?? personaEngines[tab.personaID]?.runtimes[tab.engineKind]
    }

    /// The runtime whose profile keeps the download list.
    private func runtime(owning downloads: any EngineDownloads) -> EngineRuntime? {
        (personaEngines.values.flatMap(\.runtimes.values) + privateRuntimes.values.flatMap { Array($0.values) }).first { ($0.context.downloads as AnyObject) === (downloads as AnyObject) }
    }

    // MARK: Spaces

    /// A space's pinned or open tabs in sidebar order: the tabs inside each folder, at every level, then the tabs outside folders (`FolderTree.tabs(in:pinned:)`).
    public func tabs(in spaceID: UUID, pinned: Bool) -> [Tab] {
        folderTree.tabs(in: spaceID, pinned: pinned)
    }

    /// Adds a space to the Persona and returns it, named `name` or else as `newSpaceName(among:)` names it, and with the next tint of the rotation.
    func makeSpace(in personaID: Persona.ID, named name: String? = nil) -> Space {
        let space = Space(name: name ?? Self.newSpaceName(among: spaces), tint: Self.newSpaceTint(among: spaces), personaID: personaID)
        insert(space)
        return space
    }

    /// The name of a new space without one: "Space" with the lowest number no space in `spaces` uses, so names do not repeat after a deletion.
    nonisolated static func newSpaceName(among spaces: [Space]) -> String {
        (1...).lazy.map { localized("Space \($0)") }.first { name in !spaces.contains { $0.name == name } }!
    }

    /// The tint of a new space: the next of the rotation after `spaces`.
    nonisolated static func newSpaceTint(among spaces: [Space]) -> SpaceTint {
        SpaceTint.colors[spaces.count % SpaceTint.colors.count]
    }

    /// Puts the space last in its Persona's group, because each Persona's spaces stay together in the order `normalized()` restores at launch.
    private func insert(_ space: Space) {
        let groupEnd = spaces.lastIndex { $0.resolvedPersonaID == space.resolvedPersonaID }.map { $0 + 1 } ?? spaces.endIndex
        spaces.insert(space, at: groupEnd)
    }

    public func setTint(_ tint: SpaceTint, ofSpace id: UUID) {
        updateSpace(id) { $0.tint = tint }
    }

    public func setSymbol(_ symbol: String, ofSpace id: UUID) {
        updateSpace(id) { $0.symbol = symbol }
    }

    /// Moves a space one place left (`-1`) or right (`1`) in the switcher, within its Persona's group.
    public func moveSpace(_ id: UUID, by offset: Int) {
        guard let index = spaces.firstIndex(where: { $0.id == id }), spaces.indices.contains(index + offset),
              spaces[index + offset].resolvedPersonaID == spaces[index].resolvedPersonaID else { return }
        spaces.swapAt(index, index + offset)
    }

    /// Whether the space can go: every Persona keeps at least one space.
    func canDeleteSpace(_ id: UUID) -> Bool {
        spaces.first { $0.id == id }.map { spaces(in: $0.resolvedPersonaID).count > 1 } == true
    }

    /// Removes a space, unless it is its Persona's last. Its tabs and nested folders move to the space before it in its Persona's group, or to the next one for the group's first space, so no tab closes or leaves its Persona, and every window on the space switches there.
    public func deleteSpace(_ id: UUID) {
        guard canDeleteSpace(id), let destination = neighbor(ofSpace: id) else { return }
        removeSpace(id, movingContentsTo: destination)
    }

    /// The space before `id` in its Persona's group, or the next one for the group's first space; nil for a Persona's only space.
    private func neighbor(ofSpace id: UUID) -> UUID? {
        guard let space = spaces.first(where: { $0.id == id }) else { return nil }
        let group = spaces(in: space.resolvedPersonaID)
        guard group.count > 1, let index = group.firstIndex(where: { $0.id == id }) else { return nil }
        return group[index == 0 ? 1 : index - 1].id
    }

    /// Removes the space `id` after moving its tabs and folders, with their folders and parents, after those of `destination`, a space of the same Persona, and switching every window on it there.
    private func removeSpace(_ id: UUID, movingContentsTo destination: UUID) {
        // The space's split view goes with it; its tabs join the destination as separate tabs.
        splitTabIDs[id] = nil
        // The moved tabs and folders go after the destination's own instead of among them. The tabs keep their folders, and the folders their parents, so the tree moves whole.
        let moved = tabs.filter { $0.spaceID == id }
        let movedIDs = Set(moved.map(\.id))
        moved.forEach { $0.spaceID = destination }
        // One change, so that what follows the session's tabs never sees the moved ones leave.
        tabs = tabs.filter { !movedIDs.contains($0.id) } + moved
        var movedFolders = folders.filter { $0.spaceID == id }
        for folderIndex in movedFolders.indices { movedFolders[folderIndex].spaceID = destination }
        folders = folders.filter { $0.spaceID != id } + movedFolders
        for window in windows where window.currentSpaceID == id { window.switchToSpace(destination) }
        spaces.removeAll { $0.id == id }
    }

    func updateSpace(_ id: UUID, _ change: (inout Space) -> Void) {
        guard let index = spaces.firstIndex(where: { $0.id == id }) else { return }
        change(&spaces[index])
    }

    // MARK: Personas

    /// The Persona's spaces in switcher order.
    public func spaces(in personaID: Persona.ID) -> [Space] {
        spaces.filter { $0.resolvedPersonaID == personaID }
    }

    /// The Persona's favorites in their order.
    public func favorites(in personaID: Persona.ID) -> [Favorite] {
        favorites.filter { $0.resolvedPersonaID == personaID }
    }

    /// The listed Persona with the ID, or nil once it is deleted.
    func persona(withID id: Persona.ID) -> Persona? {
        personas.first { $0.id == id }
    }

    /// The Persona's name alone, as the space header's prefix before the space's name, or nil while the default Persona is the only one, so that nothing names Personas until the user adds one. The Persona pickers of Settings ▸ Extensions and the import sheet, which show no space, list `Persona.name`.
    func displayedName(ofPersona id: Persona.ID) -> String? {
        displayedPlace(ofPersona: id, space: nil)
    }

    /// How the interface names a Persona from a place (Persona rule 7 in `docs/windows-personas.md`): "Work / Research" for the Persona and `space`, the Persona's name alone without a space, or nil while the default Persona is the only one.
    func displayedPlace(ofPersona id: Persona.ID, space: Space?) -> String? {
        Self.displayedPlace(ofPersona: id, space: space, among: personas)
    }

    /// `displayedPlace(ofPersona:space:)` among `personas`, also nil for a Persona that is no longer listed, for callers that hold the Personas, such as the sheets' texts and Settings ▸ Extensions' reviews.
    nonisolated public static func displayedPlace(ofPersona id: Persona.ID, space: Space?, among personas: [Persona]) -> String? {
        guard personas.count > 1, let persona = personas.first(where: { $0.id == id }) else { return nil }
        return space.map { "\(persona.name) / \($0.name)" } ?? persona.name
    }

    /// The spaces among `spaces` whose place, as `displayedPlace(ofPersona:space:among:)` names it, or else whose name contains `text`, ignoring case and diacritics, in the order given; all of them for empty text. Shortcuts' space picker searches with it, so a Persona's name finds its spaces.
    nonisolated public static func spaces(matching text: String, in spaces: [Space], personas: [Persona]) -> [Space] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return spaces }
        return spaces.filter { space in
            let place = displayedPlace(ofPersona: space.resolvedPersonaID, space: space, among: personas) ?? space.name
            return place.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// The space a tab of the Persona joins when no space of the Persona is given: the last main window's current space while it belongs to the Persona, else the Persona's first space. Every listed Persona has a space; for one that is gone, the first space.
    public func preferredSpace(in personaID: Persona.ID) -> Space {
        if let space = lastMainWindow?.currentSpace, space.resolvedPersonaID == personaID { return space }
        return spaces.first { $0.resolvedPersonaID == personaID } ?? spaces[0]
    }

    /// The guard of every move of a tab to another space, drop targets included: a tab's pages keep their Persona's storage, so the tab moves only to a space of its Persona (Persona rule 3).
    func canMoveTab(_ id: UUID, toSpace spaceID: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }), let space = spaces.first(where: { $0.id == spaceID }) else { return false }
        return space.resolvedPersonaID == tab.personaID
    }

    /// The name of the one space a new Persona starts with.
    nonisolated static let newPersonaSpaceName = localized("Personal")

    /// Appends a Persona with one space named Personal and returns it. Its profiles and plugins start when a window of it first needs them.
    func addPersona(named name: String) -> Persona {
        let persona = Persona(name: name)
        add(persona, spaces: [Space(name: Self.newPersonaSpaceName, tint: Self.newSpaceTint(among: spaces), personaID: persona.id)])
        return persona
    }

    /// Appends `persona` with its spaces, of which every Persona has at least one.
    private func add(_ persona: Persona, spaces: [Space]) {
        personas.append(persona)
        spaces.forEach(insert)
    }

    /// The window's sheet passes only a name with text in it.
    func renamePersona(_ id: Persona.ID, to name: String) {
        guard let index = personas.firstIndex(where: { $0.id == id }) else { return }
        personas[index].name = name
    }

    /// Every Persona but the default one can go.
    public func canDeletePersona(_ id: Persona.ID) -> Bool {
        id != Persona.defaultID && persona(withID: id) != nil
    }

    /// Removes a Persona other than the default one with everything it owns. Its tabs close without asking their pages. Agent tabs and live items leave no closed record. Its cookies, website data, and plugin data leave the Mac at the next launch, before loading its profiles.
    func deletePersona(_ id: Persona.ID) {
        guard canDeletePersona(id), let destination = spaces.first(where: { $0.resolvedPersonaID != id }) else { return }
        // Its previews close, and every main window on its spaces moves to the first space of the first remaining Persona, where window rule 3 picks the tab. A small window closes below with its tab.
        for (tabID, stack) in parkedPopups where stack.first?.personaID == id { closePopups(ofTab: tabID) }
        for window in windows {
            // A tab's popups close through `closePopups(ofTab:)`, so that what they asked ends without a refusal.
            if let preview = window.preview, preview.personaID == id {
                if let tabID = preview.hostTabID { closePopups(ofTab: tabID) } else { window.closePreview() }
            }
            if window.kind == .main, window.personaID == id { window.switchToSpace(destination.id) }
        }
        for tab in allTabs where tab.personaID == id { closeTab(tab, reason: .persona) }
        undoableCloseCount = 0
        // A failed transfer can still retry in this profile. Cancel it with the active and paused transfers before retiring the profile.
        downloads.filter { $0.personaID == id && $0.canCancel }.forEach { $0.item.cancel() }
        for page in downloadPages where page.runtime.personaID == id { page.runtime.browser.closeWebContents(page.webContents) }
        downloadPages.removeAll { $0.runtime.personaID == id }
        // Its spaces go with their folders and split views, and its favorites with the tabs saved for them.
        let spaceIDs = Set(spaces(in: id).map(\.id))
        spaceIDs.forEach { splitTabIDs[$0] = nil }
        folders.removeAll { spaceIDs.contains($0.spaceID) }
        favorites(in: id).forEach { savedFavoriteTabs[$0.id] = nil }
        favorites.removeAll { $0.resolvedPersonaID == id }
        spaces.removeAll { $0.resolvedPersonaID == id }
        personas.removeAll { $0.id == id }
        siteRules.rules.filter { $0.personaID == id }.forEach { siteRules.remove(id: $0.id) }
        // Its browsers close, and its plugins stop. Download items refer to their lists and profiles unowned, so its runtimes stay until quit.
        if let engines = personaEngines.removeValue(forKey: id) {
            closePlugins(of: engines)
            engines.runtimes.values.forEach { $0.browser.closeAllWebContents() }
            retiredPersonaEngines.append(engines)
        }
        // The Web Store's update results for its plugins go with them.
        webStore.forget(id)
        pluginSync.cancel(in: id)
        personaDataRemoval.removeAtNextLaunch(id)
        deleteConversations(in: id)
        saveNow()
    }

    /// Only an explicit deletion, including one resumed from the session file, retires conversations and their pings.
    private func deleteConversations(in id: Persona.ID) {
        guard let agents else {
            pendingConversationRemovals.insert(id)
            return
        }
        // AgentService already closes open sessions on a Persona change. Include archived conversations and pings whose files could not be read.
        var ids = Set(agents.savedSessions.filter { $0.personaID == id }.map(\.id))
        ids.formUnion(agents.pings.filter { $0.personaID == id }.map(\.sessionID))
        ids.subtract(agents.sessions.map(\.id))
        guard !ids.isEmpty else { return }
        Task {
            for sessionID in ids { await agents.deleteSession(sessionID) }
        }
    }

    /// Whether the Persona has agent conversations on this Mac, open or kept, which its Delete and Merge cards then name.
    func hasConversations(in id: Persona.ID) -> Bool {
        guard let agents else { return false }
        return agents.savedSessions.contains { $0.personaID == id } || agents.sessions.contains { $0.personaID == id }
    }

    // MARK: Home pages

    public func clearHome(ofSpace id: UUID) {
        updateSpace(id) { $0.homeURL = nil }
    }

    // MARK: Favorites

    /// The tab each opened favorite keeps alive, by favorite ID. Every space shows these tabs through their favorites instead of in its list, so a favorite's page stays the same across spaces, and archiving passes them by.
    @Published private(set) var favoriteTabs: [UUID: Tab] = [:]
    /// The favorites' tabs from the last session, by favorite ID. Each opens where it was when its favorite is next opened, so launching loads none of them.
    @Published private var savedFavoriteTabs: [UUID: SessionSnapshot.FavoriteTabRecord] = [:]

    /// Where a tab that Add to Favorites moved came from, so that Remove from Favorites gives it back: its space, and its saved page while it was pinned.
    private struct MovedFavoriteSource {
        var spaceID: UUID
        let savedPage: SavedPage?
    }

    // The two published lists briefly omit the live tab during a transfer.
    private(set) weak var transferringFavoriteTab: Tab?
    /// The favorites made by moving a tab into them in this session, by favorite ID.
    private var movedFavoriteSources: [UUID: MovedFavoriteSource] = [:]

    /// The address a favorite made from the tab takes: a pinned tab's saved page, which the tab may be off, or else the page it shows.
    private func favoriteAddress(of tab: Tab) -> URL? {
        tab.isPinned ? tab.savedPage?.url ?? tab.url : tab.url
    }

    /// Whether Add to Favorites moves the tab itself into the favorites: the user's own tab in a space's list. A small window's tab, an agent's tab, and a favorite's own tab keep their place, and the favorite gets a copy of the page.
    private func movesIntoFavorites(_ tab: Tab) -> Bool {
        tab.spaceID != nil && tab.isListedInSidebar && tab.agentOwnerID == nil && tabs.contains { $0 === tab }
    }

    /// Whether the tab's page, a pinned tab's saved page, is not yet a favorite of the tab's Persona, which the menu bar and the tab's context menu check.
    public func canAddFavorite(_ tab: Tab) -> Bool {
        guard !tab.isPrivate else { return false }
        guard let url = favoriteAddress(of: tab) else { return false }
        return !favorites.contains { $0.url == url && $0.resolvedPersonaID == tab.personaID }
    }

    /// Moves the tab and its live page into the favorites of its Persona, at its saved page's address for a pinned tab, or adds a copy of the page for a tab that stays (`movesIntoFavorites`). The favorite follows the Persona's others.
    public func addFavorite(_ tab: Tab) {
        addFavorite(tab, at: nil)
    }

    /// Adds the tab's favorite as `addFavorite(_:)` does, at the grid gap's `index` among its Persona's favorites, or after them for nil.
    func addFavorite(_ tab: Tab, at index: Int?, rowSizes: [Int]? = nil) {
        guard canAddFavorite(tab), let url = favoriteAddress(of: tab) else { return }
        let favorite = Favorite(url: url, title: tab.shownTitle, personaID: tab.personaID)
        saveFavoriteAddition(1, in: tab.personaID, rowSizes: rowSizes)
        guard movesIntoFavorites(tab), let spaceID = tab.spaceID else { return favorites = Self.inserting(favorite, at: index, into: favorites) }
        transferringFavoriteTab = tab
        defer { transferringFavoriteTab = nil }
        movedFavoriteSources[favorite.id] = MovedFavoriteSource(spaceID: spaceID, savedPage: tab.isPinned ? tab.savedPage : nil)
        leaveSplitView(tab)
        tabs.removeAll { $0 === tab }
        tab.spaceID = nil
        tab.folderID = nil
        tab.isPinned = false
        favoriteTabs[favorite.id] = tab
        favorites = Self.inserting(favorite, at: index, into: favorites)
    }

    /// The saved layout shared by every window and space of this Persona.
    public func favoriteRows(in personaID: Persona.ID) -> [Int] {
        persona(withID: personaID)?.favoriteRows ?? []
    }

    /// Saves a row-only edit through the same session change stream as the favorites.
    public func setFavoriteRows(_ rows: [Int], in personaID: Persona.ID) {
        storeFavoriteRows(FavoriteTileLayout.normalizedRows(for: favorites(in: personaID).count, rowSizes: rows,
                                                           defaultColumns: favoriteSlots(in: personaID).defaultColumns), in: personaID)
    }

    private func storeFavoriteRows(_ rows: [Int], in personaID: Persona.ID) {
        guard let index = personas.firstIndex(where: { $0.id == personaID }), personas[index].favoriteRows != rows else { return }
        personas[index].favoriteRows = rows
    }

    private func favoriteSlots(in personaID: Persona.ID) -> FavoriteGridSlots {
        FavoriteGridSlots(rowSizes: favoriteRows(in: personaID),
                          defaultColumns: userDefaults.object(forKey: FavoriteTileLayout.columnsKey) as? Int ?? FavoriteTileLayout.defaultColumns)
    }

    /// A drop saves its displayed rows; commands fill only the last row. Both discard stale saved entries.
    private func saveFavoriteAddition(_ additions: Int, in personaID: Persona.ID, rowSizes: [Int]? = nil) {
        guard additions > 0 else { return }
        let count = favorites(in: personaID).count
        let slots = favoriteSlots(in: personaID)
        let sizes = rowSizes.map { FavoriteTileLayout.counts(for: count + additions, rowSizes: $0, defaultColumns: slots.defaultColumns) }
            ?? slots.appending(additions, count: count).rowSizes
        storeFavoriteRows(sizes, in: personaID)
    }

    /// Keep every other row intact when a favorite is removed or becomes a tab again.
    private func removeFavoriteEntry(_ favorite: Favorite) {
        let local = favorites(in: favorite.resolvedPersonaID)
        guard let index = local.firstIndex(where: { $0.id == favorite.id }) else { return }
        let sizes = favoriteSlots(in: favorite.resolvedPersonaID).removing(at: index, count: local.count).rowSizes
        storeFavoriteRows(sizes, in: favorite.resolvedPersonaID)
        favorites.removeAll { $0.id == favorite.id }
    }

    /// `list` with `favorite` inserted at `index` among its Persona's favorites: before that favorite, after the Persona's last for nil or a later index, or at the list's end if the Persona has none.
    static func inserting(_ favorite: Favorite, at index: Int?, into list: [Favorite]) -> [Favorite] {
        let places = list.indices.filter { list[$0].resolvedPersonaID == favorite.resolvedPersonaID }
        var list = list
        if let index, index < places.count {
            list.insert(favorite, at: places[max(0, index)])
        } else {
            list.insert(favorite, at: places.last.map { $0 + 1 } ?? list.endIndex)
        }
        return list
    }

    /// Gives a favorite's tab back to the space it was moved from, at the end of the list it left, pinned with its saved page if it was pinned. False when the favorite was not made by a move in this session, has no open tab, or its space has gone or belongs to another Persona.
    private func returnMovedFavoriteTab(_ favorite: Favorite) -> Bool {
        guard let source = movedFavoriteSources.removeValue(forKey: favorite.id), let tab = favoriteTabs[favorite.id],
              spaces.contains(where: { $0.id == source.spaceID && $0.resolvedPersonaID == tab.personaID }) else { return false }
        transferringFavoriteTab = tab
        defer { transferringFavoriteTab = nil }
        favoriteTabs[favorite.id] = nil
        savedFavoriteTabs[favorite.id] = nil
        removeFavoriteEntry(favorite)
        tab.spaceID = source.spaceID
        if let savedPage = source.savedPage {
            tab.isPinned = true
            tab.savedPage = savedPage
        }
        tabs.append(tab)
        return true
    }

    /// Appends, in order, the favorites whose addresses are not favorites of the Persona yet, as favorites of that Persona, and returns how many it added. Import uses it for bookmarks.
    @discardableResult
    public func addFavorites(_ candidates: [Favorite], in personaID: Persona.ID) -> Int {
        var addresses = Set(favorites.filter { $0.resolvedPersonaID == personaID }.map(\.url))
        let added = candidates.filter { addresses.insert($0.url).inserted }.map { candidate in
            var favorite = candidate
            favorite.personaID = personaID
            return favorite
        }
        saveFavoriteAddition(added.count, in: personaID)
        favorites += added
        return added.count
    }

    /// Changes the favorite with the ID, as Use Current Page as Saved Page and Edit Favorite… do (`SavedPage.swift`).
    func updateFavorite(_ id: UUID, _ change: (inout Favorite) -> Void) {
        guard let index = favorites.firstIndex(where: { $0.id == id }) else { return }
        change(&favorites[index])
    }

    /// Removes a favorite once its tab, if it has one, agrees to close. A tab that Add to Favorites moved into the favorites in this session goes back to its space instead, so that adding and removing a favorite loses no page.
    public func removeFavorite(_ favorite: Favorite) {
        if returnMovedFavoriteTab(favorite) { return }
        endFavoriteTab(favorite) { [weak self] in
            self?.removeFavoriteEntry(favorite)
        }
    }

    /// Moves a favorite's page into a space's pinned or open list, keeping its live tab or restoring its saved tab. A pinned destination keeps the favorite's saved page even while its tab shows another address.
    func moveFavoriteToTab(_ favorite: Favorite, in space: Space, pinned: Bool) -> Tab? {
        guard let favorite = favorites.first(where: { $0.id == favorite.id }),
              space.resolvedPersonaID == favorite.resolvedPersonaID,
              spaces.contains(where: { $0.id == space.id && $0.resolvedPersonaID == favorite.resolvedPersonaID }) else { return nil }
        let tab = openTab(for: favorite)
        leaveSplitView(tab)
        transferringFavoriteTab = tab
        defer { transferringFavoriteTab = nil }
        favoriteTabs[favorite.id] = nil
        savedFavoriteTabs[favorite.id] = nil
        movedFavoriteSources[favorite.id] = nil
        removeFavoriteEntry(favorite)
        tab.spaceID = space.id
        tab.folderID = nil
        tab.isPinned = pinned
        tab.savedPage = pinned ? SavedPage(url: favorite.url, title: favorite.title) : nil
        tab.lastActivatedAt = Date()
        tabs.append(tab)
        return tab
    }

    /// The favorite's own tab, opened if needed: where it was when Arch last quit, or else at the favorite's address in the default engine.
    func openTab(for favorite: Favorite) -> Tab {
        if let tab = favoriteTabs[favorite.id] { return tab }
        let saved = savedFavoriteTabs.removeValue(forKey: favorite.id)
        // A pin that sync added since launch can carry the saved tab's ID, as when this Mac's data came from the Mac that pinned the tab; the favorite's tab then takes a new one, so no two tabs share an ID.
        let id = saved?.id.flatMap { id in allTabs.contains { $0.id == id } ? nil : id } ?? UUID()
        let tab = makeTab(makeWebContents(url: saved?.url ?? favorite.url, engine: saved?.engine, state: saved?.state, in: favorite.resolvedPersonaID), id: id, spaceID: nil, personaID: favorite.resolvedPersonaID, pinned: false)
        tab.restoreEngine(saved?.engine ?? defaultEngine, state: saved?.state, at: saved?.url)
        if let saved {
            tab.isRestored = true
            // Loading a restored page does not count as a visit.
            tab.recordedURL = saved.url
        }
        favoriteTabs[favorite.id] = tab
        return tab
    }

    /// Ends the favorite's tab, as its Close menu item does. The favorite then opens at its own address again.
    public func closeFavorite(_ favorite: Favorite) {
        endFavoriteTab(favorite) {}
    }

    /// Whether the favorite's page is open: its tab exists and has its engine's page, which an automatic unload takes away until a window shows the tab again (bookmark rule 5). A tab saved from the last session does not count until the favorite is opened.
    public func hasOpenPage(_ favorite: Favorite) -> Bool {
        favoriteTabs[favorite.id]?.isLoaded == true
    }

    /// Whether the favorite has a tab of its own: an open one, or one saved from the last session.
    public func hasTab(_ favorite: Favorite) -> Bool {
        favoriteTabs[favorite.id] != nil || savedFavoriteTabs[favorite.id] != nil
    }

    /// The favorites' open tabs, in favorite order.
    public var openFavoriteTabs: [Tab] {
        favorites.compactMap { favoriteTabs[$0.id] }
    }

    /// Forgets the favorite's saved tab and closes its open one once the page agrees, then runs `didEnd`. As with ⌘W on the tab, ⌘Z then reopens none of the tabs closed before it.
    private func endFavoriteTab(_ favorite: Favorite, then didEnd: @escaping () -> Void) {
        savedFavoriteTabs[favorite.id] = nil
        guard let tab = favoriteTabs[favorite.id] else { return didEnd() }
        whenPageAgreesToLeave(tab) { [weak self] tab in
            self?.closeTab(tab)
            self?.forgetUndoableCloses()
            didEnd()
        }
    }

    // MARK: Tabs

    /// Every open tab: the spaces' tabs, then the favorites' tabs.
    public var allTabs: [Tab] { tabs + openFavoriteTabs }

    /// Every open tab in sidebar order: the favorites' open tabs, then each space's pinned tabs and its open tabs, then the small windows' tabs. AppleScript's `tabs` and the agents' `list_tabs` read this one order.
    public var tabsInSidebarOrder: [Tab] {
        Self.sidebarOrder(favoriteTabs: openFavoriteTabs, spaces: spaces, folders: folders, tabs: tabs)
    }

    /// Orders favorite tabs before each space's pinned and unpinned tabs, then the small windows' tabs that no list holds.
    static func sidebarOrder(favoriteTabs: [Tab], spaces: [Space], folders: [TabFolder], tabs: [Tab]) -> [Tab] {
        let tree = FolderTree(folders: folders, tabs: tabs)
        let spaceTabs = spaces.flatMap { space in
            tree.tabs(in: space.id, pinned: true) + tree.tabs(in: space.id, pinned: false)
        }
        // A folder's tab that a small window shows, as `hand_to_user` puts an agent tab there, keeps its place in the folder's order and comes once.
        let listed = Set(spaceTabs.map(ObjectIdentifier.init))
        return favoriteTabs + spaceTabs + tabs.filter { $0.isInSmallWindow && !listed.contains(ObjectIdentifier($0)) }
    }

    /// Opens a tab in `engine`, or in the default engine when no engine is given, in the space `spaceID` or the sidebar target's current space. `select` selects it in the sidebar target. Views and menus that act on a window open tabs through `BrowserWindowModel` instead.
    @discardableResult
    public func openTab(url: URL? = nil, in spaceID: UUID? = nil, select: Bool = true, engine: EngineKind? = nil) -> Tab {
        let spaceID = spaceID ?? sidebarTarget().currentSpaceID
        let personaID = personaID(ofSpace: spaceID)
        let preferred = engine ?? defaultEngine
        return adopt(makeWebContents(url: url, engine: preferred, state: nil, in: personaID), spaceID: spaceID, personaID: personaID, pinned: false, select: select, preferredEngine: preferred)
    }

    /// A web contents of the Persona in `engine`, or in the default engine, that opens `url` or the new tab page and restores `state` when given. Its first document runs the app's page scripts, with the agents' target check for an agent tab, and those of the Persona's enabled plugins (`TabUnloading.pageScripts(withPluginScripts:inAgentTab:engineDefaults:)`), which Chromium receives only with the browser it creates. Arch's engine defaults go in as a user style sheet on an engine that applies them, and as a page script otherwise (`EngineDefaultStyles`).
    func makeWebContents(url: URL?, engine: EngineKind?, state: Data?, in personaID: Persona.ID, agentTab: Bool = false, replacing tab: Tab? = nil) -> any EngineWebContents {
        let requested = engine ?? defaultEngine
        // Internal pages open fresh from this copy of the app, with access to its resources.
        let internalPage = InternalPage(url: url)
        let originalURL = internalPage?.url ?? url
        let state = internalPage == nil ? state : nil
        // A stand-in defers the account choice until the engine can open the page.
        guard let runtime = runtime(for: requested, in: personaID) else {
            return UnloadedWebContents(url: originalURL, title: "", engine: requested, state: state)
        }
        let initialURL = state == nil && !agentTab ? originalURL.map { googleAccountAddress($0, in: personaID) } : originalURL
        let defaults = EngineDefaultStyles.parts(for: runtime.browser, in: userDefaults)
        let pluginScripts = plugins(in: personaID).contributions.pageScripts
        let pageScripts = TabUnloading.pageScripts(withPluginScripts: pluginScripts, inAgentTab: agentTab, engineDefaults: defaults.pageScript)
            + (runtime.kind == .webKit ? tab.map { agentNetwork.initialScripts(for: $0) } ?? [] : [])
        let sheets = defaults.userStyleSheets
        let page = runtime.browser.createWebContents(EngineWebContentsConfiguration(initialURL: initialURL ?? Self.newTabURL, restorableState: runtime.kind == requested ? state : nil,
                                                                                    pageScripts: pageScripts, userStyleSheets: sheets))
        if let initialURL, initialURL != originalURL {
            googleAccounts.rememberRequest(initialURL, for: page)
        }
        return page
    }

    /// The Persona of the space `id`, or of the sidebar target's current space when no space has that ID.
    func personaID(ofSpace id: UUID) -> Persona.ID {
        (spaces.first { $0.id == id } ?? sidebarTarget().currentSpace).resolvedPersonaID
    }

    /// The space `id` while it belongs to the Persona, or else the Persona's preferred space, so that a page's tab joins only a space of the page's Persona (Persona rule 3).
    private func spaceID(_ id: UUID, orPreferredIn personaID: Persona.ID) -> UUID {
        spaces.first { $0.id == id }?.resolvedPersonaID == personaID ? id : preferredSpace(in: personaID).id
    }

    /// Adds a tab for `webContents`, which a runtime of the Persona `personaID` created or which stands in for a restored tab's page, to the list of the space `spaceID` or, when that space belongs to another Persona, of the Persona's preferred space. A tab that restores or reopens passes its saved `id`. `select` selects it in the sidebar target. `opener` is the page that opened it and `folderID` the folder that holds it, both set before the tab joins the list so that its `tabOpened` event names the opening tab and, for an agent folder, carries the kind `agent`.
    func adopt(_ webContents: any EngineWebContents, id: UUID = UUID(), spaceID: UUID, personaID: Persona.ID, pinned: Bool, select: Bool, opener: (any EngineWebContents)? = nil,
               folderID: UUID? = nil, preferredEngine: EngineKind? = nil) -> Tab {
        let spaceID = self.spaceID(spaceID, orPreferredIn: personaID)
        let tab = makeTab(webContents, id: id, spaceID: spaceID, personaID: personaID, pinned: pinned)
        tab.opener = opener
        tab.folderID = folderID
        if let preferredEngine { tab.preferredEngine = preferredEngine }
        tabs.append(tab)
        if select { sidebarTarget().selectTab(tab.id) }
        return tab
    }

    /// Wraps `webContents` in a tab whose popups, dialogs, permission requests, and closing go through the session. The caller adds it to a space's list or gives it to a favorite.
    func makeTab(_ webContents: any EngineWebContents, id: UUID, spaceID: UUID?, personaID: UUID, pinned: Bool) -> Tab {
        let tab = Tab(id: id, webContents: webContents, spaceID: spaceID, isPinned: pinned, personaID: personaID)
        tab.userDefaults = userDefaults
        // The page may already be at its address, whose commit then changes no site.
        tab.followCompatibilityMode(in: userDefaults)
        if privateRuntimes[personaID] != nil { tab.privateSessionID = personaID }
        if !tab.isPrivate {
            tab.storedSiteIcon = { [weak self] url in self?.siteIcons.icon(for: url, in: personaID) }
            if personaID != agentOnlyPersonaID {
                tab.googleAccounts = googleAccounts
                tab.googleAccountRequest = googleAccounts.takeRequest(for: webContents)
            }
        }
        // A private window's pages leave no record, so their icons are not stored.
        tab.didChangeFavicon = { [weak self, weak tab] in
            guard let self, let tab, !tab.isPrivate, let icon = tab.favicon, let url = tab.url else { return }
            self.siteIcons.remember(icon, for: url, in: tab.personaID)
        }
        // A tab a page opens comes from the page's runtime, so it belongs to the page's Persona, and it keeps the page as its opener. The window that shows the page shows the new tab, in the page's space, which is that window's current space, or in another small window beside a small window. A page that no window shows opens it behind, marked unread, in the page's space or, for a favorite's page, its Persona's preferred space. A page of a tab that a script plugin opened, before the user acted in it, opens its tab held as theirs (`PageDownloadGate.holdUntilUserActs()`), so that their own pages cannot download through the tabs they open.
        tab.routeNewTabLink = { [weak self, weak tab] action in
            guard let self, let tab, self.allTabs.contains(where: { $0 === tab }) else { return .cancel }
            guard !self.isQuitting else { return .cancel }
            guard !tab.isPrivate else { return .openLinkInNewTab }
            let source = self.window(showing: tab)
            let origin = source?.currentSpace ?? self.spaces.first { $0.id == tab.spaceID } ?? self.preferredSpace(in: tab.personaID)
            guard let destination = self.destination(forOpening: origin, url: action.url) else { return .openLinkInNewTab }
            let automated = tab.isAgentDriven
            if destination.space.resolvedPersonaID == tab.personaID {
                tab.pendingSiteRuleOpenings.append((action.url, action.disposition, destination, source?.id, automated))
                return .openLinkInNewTab
            }
            let background = automated || action.disposition == .newBackgroundTab
            // Cancel before the source engine creates or loads a page with its profile and referrer.
            DispatchQueue.main.async { [weak self, weak tab, weak source] in
                guard let self, !self.isQuitting, let tab, self.allTabs.contains(where: { $0 === tab }),
                      let space = self.siteRuleDestination(destination.rule), space.resolvedPersonaID == destination.rule.personaID else { return }
                let resolved = SiteRuleDestination(rule: destination.rule, space: space, originSpaceID: destination.originSpaceID,
                                                   originPersonaID: destination.originPersonaID)
                let source = source.flatMap { self.window(showing: tab) === $0 ? $0 : nil }
                let opened = self.openRoutedTab(url: action.url, destination: resolved, source: source,
                                                background: background || source == nil)
                opened.openedByAutomation = automated
                if tab.pageDownloads.isHeldUntilUserActs { opened.pageDownloads.holdUntilUserActs() }
            }
            return .cancel
        }
        tab.openNewTab = { [weak self, weak tab] popup, targetURL, disposition, isUserInitiatedLink, isUserInitiated in
            guard let self, let tab, self.allTabs.contains(where: { $0 === tab }) else { return }
            // A Persona without a profile, such as one a synced deletion removed, cannot own the popup, which no tab then takes.
            guard let runtime = self.runtime(for: popup.engineKind, in: personaID) else { return }
            runtime.browser.takeOwnership(of: popup)
            guard !self.isQuitting else { return self.retire(popup, of: personaID) }
            // Trusted input also looks like a gesture to the engine. Keep the opener and policy checks.
            var automated = tab.isAgentDriven
            let isUserInitiated = isUserInitiated && !automated
            let isHeld = tab.pageDownloads.isHeldUntilUserActs
            defer {
                if automated || isHeld, let opened = self.tabs.first(where: { $0.webContents === popup }) {
                    opened.openedByAutomation = automated
                    if isHeld { opened.pageDownloads.holdUntilUserActs() }
                }
            }
            if let id = tab.privateSessionID {
                let opened = self.adoptPrivate(popup, sessionID: id, ownerID: tab.agentOwnerID, opener: tab.webContents)
                if let owner = tab.agentOwnerID {
                    if let url = popup.url ?? targetURL, self.agentMonitor?.agentTab(tab, owner: owner, mayLoad: url, kind: .popup) == false {
                        DispatchQueue.main.async { [weak self, weak opened] in
                            if let self, let opened { self.closeAgentTab(opened, reason: .page) }
                        }
                        return
                    }
                    self.agentMonitor?.agentTab(tab, owner: owner, didReport: .opened(tab: opened.id))
                    // A popup the user's click or key opened from a page the user sees shows where that page is, as a private tab's popup does below; one the page opened on its own stays in the background (`adoptAgentPopup`).
                    if isUserInitiated, disposition != .newBackgroundTab, let window = self.windows.first(where: { $0.privateSessionID == id && $0.shows(tab) }) {
                        window.selectTab(opened.id)
                        window.focusPage()
                    } else if isUserInitiated, disposition == .newBackgroundTab {
                        // Waits for the user, as in `adoptAgentPopup`.
                        opened.isUnread = true
                    }
                    return
                }
                if !automated, disposition != .newBackgroundTab { self.windows.first { $0.privateSessionID == id && $0.privateTabs.contains { $0.id == opened.id } }?.selectTab(opened.id) }
                return
            }
            if let owner = tab.agentOwnerID { return self.adoptAgentPopup(popup, targetURL: targetURL, disposition: disposition, isUserInitiated: isUserInitiated, opener: tab, owner: owner) }
            if let index = tab.pendingSiteRuleOpenings.firstIndex(where: { $0.url == targetURL && $0.disposition == disposition }) {
                let pending = tab.pendingSiteRuleOpenings.remove(at: index)
                automated = automated || pending.automated
                let window = automated ? nil : self.window(showing: tab)
                let source = window?.id == pending.sourceWindowID ? window : nil
                // The space may have been deleted while the engine created the page. The page's profile is already fixed.
                if let space = self.siteRuleDestination(pending.destination.rule), space.resolvedPersonaID == personaID {
                    let opened = self.adopt(popup, spaceID: space.id, personaID: personaID, pinned: false, select: false,
                                            opener: tab.webContents, preferredEngine: tab.preferredEngine)
                    let background = disposition == .newBackgroundTab || source == nil
                    if space.id != pending.destination.originSpaceID {
                        let destination = SiteRuleDestination(rule: pending.destination.rule, space: space,
                                                              originSpaceID: pending.destination.originSpaceID,
                                                              originPersonaID: pending.destination.originPersonaID)
                        self.finishSiteRuleOpening(opened, destination: destination, source: source, background: background)
                    } else if background {
                        opened.isUnread = true
                    } else {
                        source?.selectTab(opened.id)
                        source?.nsWindow?.makeKeyAndOrderFront(nil)
                        source?.focusPage()
                    }
                    return
                }
            }
            let window = automated ? nil : self.window(showing: tab)
            // A popup that a script opens, as `window.open` with a popup's features or a site's sign-in request does, shows in Peek over its tab, with the tab's page as its opener, so it can report back; it closes with the panel, and the panel with it when it closes itself. A popup to an address that a site rule names opens as a tab of the opener's space instead, as below, since its page already has the opener's profile; so does one of a tab held for a script plugin.
            if disposition == .newPopup, !isHeld, let window, window.shows(tab), let url = targetURL ?? popup.url,
               self.siteRule(for: url).flatMap(self.siteRuleDestination) == nil {
                return window.showPreview(popup, openedURL: url, in: personaID, requestedEngine: tab.preferredEngine, opener: tab.webContents, hostTab: tab)
            }
            if !isHeld, let window, let url = targetURL ?? popup.url,
               self.siteRule(for: url).flatMap(self.siteRuleDestination) == nil,
               PeekPolicy.shouldPeek(from: tab.url, to: url, isPinnedOrFavorite: tab.isPinned || tab.spaceID == nil,
                                     disposition: disposition, isUserInitiatedLink: isUserInitiatedLink, enabled: PeekPolicy.automaticallyPeeks) {
                return window.showPreview(popup, openedURL: url, in: personaID, requestedEngine: tab.preferredEngine, opener: tab.webContents)
            }
            if disposition != .newBackgroundTab, let window { return window.showOpenedPage(popup, personaID: personaID, opener: tab.webContents, preferredEngine: tab.preferredEngine) }
            let opened = self.adopt(popup, spaceID: tab.spaceID ?? window?.currentSpaceID ?? self.preferredSpace(in: personaID).id, personaID: personaID, pinned: false, select: false, opener: tab.webContents, preferredEngine: tab.preferredEngine)
            opened.isUnread = true
        }
        // The site's Pop-ups answer in the tab's Persona decides the windows its page opens (`PopupPolicy`): a refused window closes on the next turn, as the engine is still in its callback, and a held one waits, unseen and with the page as its opener, until the user opens it from the pane's notice. A private tab and the Agents Persona's keep no answer, so their sites ask.
        tab.popupChoice = { [weak self, weak tab] in
            guard let self, let tab, let origin = self.popupAnswerOrigin(of: tab) else { return .ask }
            return PopupPolicy.Choice(self.sitePermissions.decision(for: .popups, origin: origin, in: tab.personaID))
        }
        tab.keepPopup = { [weak self, weak tab] popup, targetURL, disposition, action in
            // Without a profile of the Persona nothing owns the popup, whose page closes once it is let go here, as one `openNewTab` takes no tab for.
            guard let self, let runtime = self.runtime(for: popup.engineKind, in: personaID) else { return }
            runtime.browser.takeOwnership(of: popup)
            // A refused window, and one held for a tab that has closed meanwhile, closes too.
            guard action == .hold, let tab, self.allTabs.contains(where: { $0 === tab }) else {
                DispatchQueue.main.async { [weak self] in self?.retire(popup, of: personaID) }
                return
            }
            tab.heldPopups.hold(popup, targetURL: targetURL, disposition: disposition)
        }
        tab.heldPopups.close = { [weak self] page in
            guard let self, let runtime = self.runtime(for: page.engineKind, in: personaID) else { return }
            runtime.browser.takeOwnership(of: page)
            self.retire(page, of: personaID)
        }
        // A page that the engine loads only in another web contents of the tab's profile, as WebKit loads a web extension's pages, takes the tab's place as on an engine switch. A tab that has closed drops it.
        tab.takeReplacement = { [weak self, weak tab] replacement in
            guard let self, let tab, self.allTabs.contains(where: { $0.id == tab.id }) else { return }
            guard let runtime = self.runtime(for: replacement.engineKind, in: personaID) else { return }
            runtime.browser.takeOwnership(of: replacement)
            self.replaceWebContents(of: tab, with: replacement)
        }
        // The user cannot undo a tab closed by its page. A page also reports closing after the user closes its tab, when the tab is no longer in the list.
        tab.didClose = { [weak self, weak tab] in
            guard let self, let tab, self.allTabs.contains(where: { $0.id == tab.id }) else { return }
            self.closeTab(tab, reason: tab.hasCrashed ? .crash : .page)
            self.undoableCloseCount = 0
        }
        tab.didCommitDocument = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.endAgentFileChoosers(of: tab.id)
            guard self.prompts.current(for: tab.id) != nil, self.allTabs.contains(where: { $0 === tab }) else { return }
            self.prompts.dismiss(tabID: tab.id, matching: \.endsWithDocument)
        }
        // Only the page's own dialogs go: a permission, sign-in, or leave-page question still applies.
        tab.didCancelDialogs = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.prompts.dismiss(tabID: tab.id, matching: \.isPageDialog)
        }
        tab.dismissPromptKinds = { [weak self, weak tab] matching in
            guard let self, let tab else { return }
            self.prompts.dismiss(tabID: tab.id, matching: matching)
        }
        tab.endPasskeyPrompts = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.prompts.dismiss(tabID: tab.id) { $0 == .passkey }
        }
        // A passkey request that WebKit cannot make goes to Chromium with the tab's cookies, and the tab comes back with Chromium's once the request finishes.
        tab.handPasskeyToChromium = { [weak self, weak tab] in
            guard let self, let tab, !tab.isPrivate, tab.engineKind != .chromium, self.runtime(for: .chromium, in: tab.personaID)?.kind == .chromium else { return false }
            let returnEngine = tab.engineKind
            self.switchEngine(of: tab, to: .chromium)
            guard tab.requestedEngineSwitch == .chromium || tab.engineKind == .chromium else { return false }
            tab.passkeyReturnEngine = returnEngine
            return true
        }
        tab.returnFromPasskey = { [weak self, weak tab] engine in
            guard let self, let tab else { return }
            self.switchEngine(of: tab, to: engine)
        }
        tab.endSignInPrompts = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.prompts.dismiss(tabID: tab.id) { $0 == .federatedSignIn }
        }
        // A leave-page card shows over its page. The window that shows the tab makes it the focused pane, and another window selects a tab that no window shows.
        tab.requestSelection = { [weak self, weak tab] in
            guard let self, !self.isQuitting, let tab else { return }
            guard let window = self.window(showing: tab) else { return self.selectUnshownTab(tab) }
            if window.selectedTabID != tab.id { window.selectTab(tab.id) }
        }
        // The page asks to be seen, as the return button of its picture-in-picture window does: the tab is selected as above, and its window comes forward, out of the Dock if it is minimized, with the app.
        tab.requestActivation = { [weak self, weak tab] in
            guard let self, !self.isQuitting, let tab, self.allTabs.contains(where: { $0 === tab }) else { return }
            tab.requestSelection?()
            guard let window = self.window(showing: tab)?.nsWindow else { return }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
        // An internal page's script asks for what the page shows and acts through the session (`InternalPageBridge`).
        tab.receiveInternalPageMessage = { [weak self, weak tab] message, reply in
            guard let self, let tab else { return reply(nil) }
            self.internalPages.receive(message, from: tab, reply: reply)
        }
        // Chromium does not report cookie changes, so a finished load is the moment to copy them.
        // Saving after each load keeps the page state that a crash would otherwise lose.
        // The page takes its host's remembered zoom.
        tab.didFinishLoad = { [weak self, weak tab] in
            guard let self, let tab else { return }
            guard !tab.isPrivate else { return }
            self.personaEngines[tab.personaID]?.cookieSync.scheduleCopy(from: tab.engineKind)
            self.scheduleSave()
            self.applyZoom(to: tab)
        }
        // Closing a tab whose download has not started yet would cancel it, so such a tab waits for its download to appear. The engine is still inside its callback, so closing happens on the next turn of the run loop. A pinned tab unloads to its saved page and keeps its place.
        tab.didOpenOnlyDownload = { [weak self, weak tab] downloads in
            guard let self, let tab else { return }
            if downloads {
                self.downloadOnlyTabIDs.insert(tab.id)
            } else {
                DispatchQueue.main.async { [weak self, weak tab] in
                    if let self, let tab { self.closeTab(tab, reason: .download) }
                }
            }
        }
        tab.requestPermission = { [weak self, weak tab] request, completion in
            guard let self, let tab else { return completion(false) }
            if tab.isPrivate {
                let content = SitePermissionAnswers.content(for: request, remembersAnswer: false, identity: PromptSiteIdentity.make(for: request.origin, in: tab))
                return self.enqueuePrompt(content, for: tab) { completion($0.buttonID == "allow") }
            }
            self.permissionAnswers.answer(request, forTab: tab.id, personaID: tab.personaID, in: self.runtime(of: tab)?.context, identity: PromptSiteIdentity.make(for: request.origin, in: tab), persona: self.permissionCardPersonaName(for: tab), ask: { makeContent, response in
                self.enqueuePrompt(making: makeContent, for: tab, completion: response)
            }, completion: completion)
        }
        tab.denyPermission = { [weak self, weak tab] request, completion in
            guard let self, let tab else { return completion(false) }
            if tab.isPrivate { return completion(false) }
            self.permissionAnswers.denyWithoutAsking(request, personaID: tab.personaID, in: self.runtime(of: tab)?.context, completion: completion)
        }
        // A tab keeps its Persona for its whole life, so its visits go to that Persona's history.
        tab.recordVisit = { [weak self, weak tab] url, title in
            guard let tab, !tab.isPrivate else { return }
            self?.history.record(url, title: title, persona: tab.personaID)
        }
        tab.retitleVisit = { [weak self, weak tab] url, title in
            guard let tab, !tab.isPrivate else { return }
            self?.history.retitle(url, title: title, persona: tab.personaID)
        }
        // The page fills the window that shows it. A page that no window shows leaves fullscreen; the engine is still in its callback, so that happens on the next turn of the run loop.
        tab.didChangeFullscreen = { [weak self, weak tab] isFullscreen in
            guard let self, let tab else { return }
            if let window = self.window(showing: tab), !isFullscreen || (!tab.isAgentDriven && !self.isQuitting) {
                window.setPageFullscreen(isFullscreen, of: tab)
            } else if isFullscreen {
                DispatchQueue.main.async { [weak tab] in tab?.webContents.exitFullscreen() }
            }
        }
        // Context-menu links follow automatic Peek; other links open in the background in the source Persona and engine. Command-click and middle-click use `openNewTab`.
        tab.openURLInNewTab = { [weak self, weak tab] url in
            guard let self, !self.isQuitting, let tab, self.allTabs.contains(where: { $0 === tab }) else { return }
            if tab.isPrivate {
                if let window = self.windows.first(where: { $0.privateSessionID == tab.privateSessionID && $0.privateTabs.contains { $0.id == tab.id } }) {
                    _ = self.openPrivateTab(url: url, in: window, engine: tab.preferredEngine, select: false)
                }
                return
            }
            let source = self.window(showing: tab)
            let origin = source?.currentSpace ?? self.spaces.first { $0.id == tab.spaceID } ?? self.preferredSpace(in: tab.personaID)
            if tab.agentOwnerID == nil, let destination = self.destination(forOpening: origin, url: url) {
                let opened = self.openRoutedTab(url: url, destination: destination, source: source, background: true,
                                               engine: destination.space.resolvedPersonaID == tab.personaID ? tab.preferredEngine : self.defaultEngine)
                if opened.personaID == tab.personaID { opened.opener = tab.webContents }
            } else if !tab.isAgentDriven, !tab.pageDownloads.isHeldUntilUserActs, let window = self.window(showing: tab),
               self.siteRule(for: url).flatMap(self.siteRuleDestination) == nil,
               PeekPolicy.shouldPeek(from: tab.url, to: url, isPinnedOrFavorite: tab.isPinned || tab.spaceID == nil,
                                     disposition: .newBackgroundTab, isUserInitiatedLink: true, enabled: PeekPolicy.automaticallyPeeks) {
                return window.showPreview(of: url, engine: tab.preferredEngine, in: tab.personaID, from: tab.url)
            } else {
                let opened = self.openTab(url: url, in: origin.id, select: false, engine: tab.preferredEngine)
                opened.isUnread = true
                opened.opener = tab.webContents
            }
        }
        // Search with in a page's context menu shows the results for the page's selection as a page the tab opens: in a new tab that the window showing the page selects, in the page's engine and Persona, or behind, marked unread, when no window shows the page.
        tab.searchInNewTab = { [weak self, weak tab] text in
            guard let self, let tab else { return }
            let url = Self.searchResultsURL(for: text)
            if tab.isPrivate {
                if let window = self.windows.first(where: { $0.privateSessionID == tab.privateSessionID && $0.privateTabs.contains { $0.id == tab.id } }) {
                    _ = self.openPrivateTab(url: url, in: window, engine: tab.preferredEngine)
                }
                return
            }
            if let window = self.window(showing: tab) {
                let page = self.makeWebContents(url: url, engine: tab.preferredEngine, state: nil, in: tab.personaID)
                return window.showOpenedPage(page, personaID: tab.personaID, preferredEngine: tab.preferredEngine)
            }
            self.openTab(url: url, in: tab.spaceID ?? self.preferredSpace(in: tab.personaID).id, select: false, engine: tab.preferredEngine).isUnread = true
        }
        // Automatic Peek leaves private pages and links with a matching site rule in their existing navigation paths.
        tab.shouldPreviewNavigation = { [weak self, weak tab] action in
            guard let self, let tab, !tab.isPrivate, self.window(showing: tab) != nil,
                  !tab.pageDownloads.isHeldUntilUserActs,
                  self.siteRule(for: action.url).flatMap(self.siteRuleDestination) == nil else { return false }
            return PeekPolicy.shouldPeek(from: tab.url, to: action.url, isPinnedOrFavorite: tab.isPinned || tab.spaceID == nil,
                                         disposition: action.disposition, isUserInitiatedLink: action.isUserInitiated && action.isLinkActivation,
                                         enabled: PeekPolicy.automaticallyPeeks)
        }
        // Explicit Peek follows a matching site rule first; private pages never enter the preview panel.
        tab.previewLink = { [weak self, weak tab] url in
            guard let self, !self.isQuitting, let tab, !tab.isPrivate, tab.agentOwnerID == nil,
                  self.allTabs.contains(where: { $0 === tab }), let window = self.window(showing: tab) else { return }
            if let destination = self.destination(forOpening: window.currentSpace, url: url) {
                let opened = self.openRoutedTab(url: url, destination: destination, source: window, background: false,
                                               engine: destination.space.resolvedPersonaID == tab.personaID ? tab.preferredEngine : self.defaultEngine)
                if opened.personaID == tab.personaID { opened.opener = tab.webContents }
            } else if self.siteRule(for: url).flatMap(self.siteRuleDestination) != nil {
                let opened = self.openTab(url: url, in: window.currentSpaceID, select: false, engine: tab.preferredEngine)
                opened.opener = tab.webContents
                window.selectTab(opened.id)
            } else {
                window.showPreview(of: url, engine: tab.preferredEngine, in: tab.personaID, from: tab.url)
            }
        }
        tab.presentPrompt = { [weak self, weak tab] content, completion in
            guard let self, let tab else { return completion(.dismissed) }
            self.enqueuePrompt(content, for: tab, completion: completion)
        }
        // The tab's prompts, its title where its row shows it (`Tab.shownTitle`), and Now Playing name an extension's page by the extension, as the address pill does.
        tab.extensionName = { [weak self] url in self?.extensionName(ofPageAt: url, in: personaID) }
        // A page's file chooser opens Arch's panel on both engines, after the tab's prompts before it, as a sheet on the window that shows the tab (`PanePromptLayer`), naming who asks from the engine's report rather than from the tab's address; Cancel, the tab leaving the screen, a closed tab, or quitting gives the page no file. An agent tab's chooser asks on the tool host's card first (P7).
        tab.chooseFiles = { [weak self, weak tab] request, completion in
            guard let self, let tab else { return completion(nil) }
            if let owner = tab.agentOwnerID { return self.chooseFiles(inAgentTab: tab, owner: owner, request: request, completion: completion) }
            // A chooser that opens after an agent's click in the user's tab, or while an agent that may act there acts in it, goes to that agent, as in its own agent tabs (P7): its mode or grant decides, and the agent answers with choose_files, so no panel the agent cannot answer opens on the user's screen.
            if let owner = self.agents?.fileChooserOwner(onUserTab: tab.id) {
                return self.chooseFiles(inAgentTab: tab, owner: owner, request: request, completion: completion)
            }
            let panel = FileChooserPanel.make(for: request)
            let content = TabPromptContent.fileChooser(identity: PromptSiteIdentity.make(for: request.origin ?? request.pageOrigin, in: tab))
            self.enqueuePrompt(content, panel: panel, for: tab) { completion(TabPromptContent.fileChooserResult($0) ? FileChooserPanel.chosenURLs(of: panel) : nil) }
        }
        // A page's dialogs and HTTP sign-ins in the user's tab follow the mode of an in-app session that may act there while it acts in it, as in its own agent tabs (P9, P10).
        tab.actingSessionOwner = { [weak self, weak tab] in
            guard let self, let tab, tab.agentOwnerID == nil else { return nil }
            return self.agents?.actingSession(onUserTab: tab.id)
        }
        tab.agentSignIns = agentSignIns
        // A tab is an agent's while an agent folder holds it.
        tab.agentOwnerOfFolder = { [weak self] id in self?.folders.first { $0.id == id }?.agentSessionID }
        tab.agentActivity = agents?.acting
        tab.agentMonitor = agentMonitor
        // Every change to what `session.json` keeps of a tab, such as a new address or name, is saved.
        if !tab.isPrivate { tabObservers[tab.id] = tab.persistedChanges.sink { [weak self] in self?.scheduleSave() } }
        return tab
    }

    /// Creates the page of a tab that has none, as a window does before it first shows the tab: a web contents of the tab's Persona at the address, in the engine, and with the page state that its stand-in keeps (`UnloadedWebContents`). A tab that has its page keeps it.
    func loadPage(of tab: Tab) {
        guard !tab.isLoaded else { return }
        tab.loadPage { makeWebContents(url: $0, engine: $1, state: $2, in: tab.personaID, agentTab: tab.agentOwnerID != nil, replacing: tab) }
        if tab.isLoaded { agentNetwork.contentsChanged(tab) }
    }

    /// Selects a tab that no window shows. A space's tab goes to the front main window on its space, or else to the front main window of its Persona, which then shows the tab's space, so that a window of another Persona keeps its Persona / Space while one of the tab's Persona is open; only without either does it go to the sidebar target. A favorite's tab belongs to no space and leaves a window on its current space, so it goes to the front main window of its Persona, or else to the sidebar target moved to the Persona's preferred space, so that the window offers the tab's favorites and plugins.
    func selectUnshownTab(_ tab: Tab) {
        if let id = tab.privateSessionID {
            windows.first { $0.privateSessionID == id && $0.privateTabs.contains { $0.id == tab.id } }?.selectTab(tab.id)
            return
        }
        let window = windows.first { $0.kind == .main && !$0.isPrivate && tab.spaceID != nil && $0.currentSpaceID == tab.spaceID }
            ?? windows.first { $0.kind == .main && !$0.isPrivate && $0.personaID == tab.personaID } ?? sidebarTarget()
        window.selectTab(tab.id)
    }

    /// Moves a tab to another engine: a web contents from the Persona's runtime for `kind` loads the tab's address and takes the old one's place, and the tab keeps its place, pin, space, and selection. Nothing changes when `kind` cannot start, or for a tab without its page: a tab that no window has shown since launch or whose page unloaded lacks one, and the site settings popover offers the switch for a shown tab only. A switch ends a pending return from a passkey's move to Chromium, which sets its own afterwards.
    public func switchEngine(of tab: Tab, to kind: EngineKind) {
        tab.pendingSyncEngine = nil
        tab.passkeyReturnEngine = nil
        guard tab.isLoaded, allTabs.contains(where: { $0 === tab }) else { return }
        tab.requestedEngineSwitch = nil
        if tab.engineKind == kind {
            tab.preferredEngine = kind
            return
        }
        guard let source = runtime(of: tab) else { return }
        tab.requestedEngineSwitch = kind
        switchLoadedEngine(of: tab, to: kind, source: source) { [weak tab] in tab?.requestedEngineSwitch == kind }
    }

    /// Copies cookies, then replaces a still-open tab's page with one from the requested engine.
    private func switchLoadedEngine(of tab: Tab, to kind: EngineKind, source: EngineRuntime, permits: @escaping () -> Bool) {
        if tab.isPrivate {
            guard permits(), let target = runtime(for: kind, in: tab.personaID), target.kind == kind else {
                if tab.requestedEngineSwitch == kind { tab.requestedEngineSwitch = nil }
                return
            }
            let page = makeWebContents(url: tab.url, engine: kind, state: nil, in: tab.personaID, agentTab: tab.agentOwnerID != nil, replacing: tab)
            replaceWebContents(of: tab, with: page)
            tab.preferredEngine = kind
            tab.requestedEngineSwitch = nil
            return
        }
        guard let target = runtime(for: kind, in: tab.personaID), target.kind == kind else {
            if tab.requestedEngineSwitch == kind { tab.requestedEngineSwitch = nil }
            return
        }
        let original = tab.webContents
        // The page loads in the other engine once it has this engine's cookies, so the site stays signed in.
        engines(of: tab.personaID).cookieSync.copy(from: source, to: target) { [weak self, weak tab, weak original] in
            guard let self, let tab, permits() else { return }
            if tab.requestedEngineSwitch == kind { tab.requestedEngineSwitch = nil }
            guard tab.webContents === original, tab.engineKind != kind, self.allTabs.contains(where: { $0 === tab }) else { return }
            if tab.pendingSyncEngine == kind { tab.pendingSyncEngine = nil }
            let state = tab.preferredEngine == kind ? tab.restorableStateForPreferredEngine : nil
            let replacement = self.makeWebContents(url: tab.url, engine: kind, state: state, in: tab.personaID, agentTab: tab.agentOwnerID != nil, replacing: tab)
            self.replaceWebContents(of: tab, with: replacement)
            tab.preferredEngine = kind
        }
    }

    /// Puts `replacement`, which the Persona's runtime for its engine owns, in place of the tab's web contents and closes the old one. Prompts and searches belong to the old page, and the window that selects and shows the tab docks the new page's tools; a window that keeps the tab selected behind the placeholder has neither.
    func replaceWebContents(of tab: Tab, with replacement: any EngineWebContents) {
        let old = tab.webContents
        closePopups(ofTab: tab.id)
        abandonPageDownloads(of: tab)
        prompts.dismiss(tabID: tab.id)
        endAgentFileChoosers(of: tab.id)
        let window = windows.first { $0.shownSelectedTab === tab }
        if window?.isFindBarVisible == true { window?.hideFindBar() }
        tab.replaceWebContents(with: replacement)
        agentNetwork.contentsChanged(tab)
        window?.devToolsDock.track(tab)
        automaticPictureInPicture.contentsWillBeReplaced(old, with: replacement)
        retire(old, of: tab.personaID)
        scheduleSave()
    }

    /// Closes a tab once its page agrees to leave. The tab's kind decides whether it joins the closed list, unloads, ends, is dismissed, or is forgotten (`TabCloseAction`).
    public func requestCloseTab(_ tab: Tab) {
        requestCloseTab(tab, returningToOpener: false)
    }

    /// Closes a tab as `requestCloseTab(_:)` does. With `returningToOpener`, as Back on a tab that a page opened asks (`Tab.closesOnBack`), each window that selected the tab selects the tab of its opener first, as when its page closes itself.
    public func requestCloseTab(_ tab: Tab, returningToOpener: Bool) {
        whenPageAgreesToLeave(tab) { [weak self] tab in
            guard let self else { return }
            let action = TabCloseAction.of(tab, reason: .user)
            self.tabReturningToOpener = returningToOpener ? tab.id : nil
            defer { self.tabReturningToOpener = nil }
            guard self.perform(action, on: tab, reason: .user) else { return }
            // ⌘Z reopens only a tab that joined the closed list, so after an unload or a favorite's end it reopens none of the tabs closed before either, rather than an older tab in its place.
            if !tab.isPrivate, action == .close(remember: true) { self.undoableCloseCount += 1 } else { self.forgetUndoableCloses() }
        }
    }

    /// Delete Tab: takes a pinned tab out of its list into the closed list once its page agrees, where closing it only unloads it (bookmark rule 4). ⌘Z reopens it pinned in its folder with its saved page. A favorite's tab has no row to delete.
    public func requestDeleteTab(_ tab: Tab) {
        guard tab.spaceID != nil else { return }
        whenPageAgreesToLeave(tab) { [weak self] tab in
            guard let self, self.perform(.close(remember: true), on: tab, reason: .user) else { return }
            // As with Close Tab, a private tab is never reopened, so ⌘Z forgets the closes before it rather than reaching past it.
            if !tab.isPrivate { self.undoableCloseCount += 1 } else { self.forgetUndoableCloses() }
        }
    }

    /// Runs `leave` with the tab once its page agrees to leave, which a page with a `beforeunload` handler can refuse, for a close the user asked for from the tab's row, its favorite, or a menu. While the tab's leave-page card shows, that card is the question, so the tab only comes forward to show it; otherwise the tab's prompts end first (`TabPromptQueue.endForClose`), all but its download question, which stays for a page that answers Stay and otherwise ends without a refusal as the tab leaves (`removeTab`, `unloadToSavedPage`). The user's request replaces an automatic unload's that waits for the page, so the page's question shows.
    func whenPageAgreesToLeave(_ tab: Tab, then leave: @escaping (Tab) -> Void) {
        guard prompts.endForClose(tabID: tab.id) else {
            tab.requestSelection?()
            return
        }
        tab.answersBeforeUnloadWithStay = false
        // Asking means closing the browser, which would stop its downloads, so such a tab leaves at once; its kept page answers the handlers with Leave when it moves to a blank page.
        guard !tab.webContents.closingStopsDownloads else { return leave(tab) }
        let page = tab.webContents
        // Only a page that the tab replaced meanwhile, as in an engine switch, has no say. Chromium already closes the browser of one that agrees, whatever document or space the tab has by then.
        page.tryToClose { [weak tab, weak page] agrees in
            guard agrees, let tab, tab.webContents === page else { return }
            leave(tab)
        }
    }

    /// Closes a tab without asking its page, as `TabCloseAction.of(_:reason:)` decides for the tab and `reason`, and returns whether the tab was still open: a pinned tab unloads, a favorite's tab ends, an agent tab is forgotten, and any other tab leaves its list, into the closed list unless it only pointed at a file. Every path that closes a tab comes here: the user's closes once the page agrees, the page's own `window.close()` and a crashed page that the engine closes, an extension's `tabs.remove`, a plugin's `closeTab(_:)`, a tab that only pointed at a file, Delete Persona, and archiving. The one other entry is `closeAgentTab(_:reason:)`, which forgets an agent's own tab, as `TabCloseAction.forget` does, and posts the `agent` reason. `reason` goes to the tab close log when the tab leaves its list.
    @discardableResult
    public func closeTab(_ tab: Tab, reason: TabCloseReason = .user) -> Bool {
        perform(TabCloseAction.of(tab, reason: reason), on: tab, reason: reason)
    }

    /// Does what `action` does to the tab and returns whether the tab was still open for it, as a page that agrees to close late can find its tab closed meanwhile.
    @discardableResult
    func perform(_ action: TabCloseAction, on tab: Tab, reason: TabCloseReason) -> Bool {
        if tab.isPrivate { return removeTab(tab, closedRecord: nil, reason: reason) }
        switch action {
        case .unload: return unloadToSavedPage(tab, reason: reason)
        case .end, .close, .forget: return removeTab(tab, closedRecord: action.closedRecord(of: tab), reason: reason)
        }
    }

    /// Only an agent's own tab leaves as an agent close. A tab taken over in the meantime stays open.
    func closeAgentTab(_ tab: Tab, reason: TabCloseReason) {
        guard tab.agentOwnerID != nil else { return }
        removeTab(tab, closedRecord: nil, reason: reason, eventReason: .agent)
    }

    /// Takes a tab out of its space's list or its favorite and returns whether it was still there: a window that shows its page in fullscreen leaves it, its prompts end, it leaves the tab close log's `reason` and each window's switcher order, its page closes (`retire`), `closedRecord` joins the closed list, and each window that selected it selects another tab (`moveSelections(awayFrom:reason:)`).
    @discardableResult
    func removeTab(_ tab: Tab, closedRecord: SessionSnapshot.TabRecord?, reason: TabCloseReason, eventReason: BrowserTabCloseReason? = nil, movedToAnotherPersona: Bool = false) -> Bool {
        guard tabs.contains(where: { $0.id == tab.id }) || favoriteTabs.values.contains(where: { $0 === tab }) else { return false }
        windows.forEach { $0.setPageFullscreen(false, of: tab) }
        // Its popups close first, so that what they asked ends with the tab. Ending the tab's prompts runs the code that asked for them before `dismiss` returns. The lists are read afterwards, and a tab that closed meanwhile is left alone.
        closePopups(ofTab: tab.id)
        abandonPageDownloads(of: tab)
        prompts.dismiss(tabID: tab.id)
        endAgentFileChoosers(of: tab.id)
        let index = tabs.firstIndex(where: { $0.id == tab.id })
        let favoriteID = favoriteTabs.first { $0.value === tab }?.key
        guard index != nil || favoriteID != nil else { return false }
        eventSource.tabWillClose(tab, reason: eventReason ?? BrowserTabCloseReason(reason))
        privateEventSource.tabWillClose(tab, reason: eventReason ?? BrowserTabCloseReason(reason))
        let owner = tab.agentOwnerID
        let logs = owner == nil && !tab.isPrivate
        recordClose(of: tab, reason: reason, logs: logs, movedToAnotherPersona: movedToAnotherPersona)
        if let index { tabs.remove(at: index) }
        if let favoriteID { favoriteTabs[favoriteID] = nil }
        if owner == nil { agentMonitor?.userDocumentDidEnd(in: tab.id, document: tab.documentID) }
        tabObservers[tab.id] = nil
        downloadOnlyTabIDs.remove(tab.id)
        retire(tab.webContents, of: tab.personaID)
        if logs, let closedRecord { addToClosedList(closedRecord) }
        if let owner {
            agentMonitor?.agentTabDidClose(tab, owner: owner)
            removeEmptyAgentFolders()
        }
        windows.forEach { $0.tabDidClose(tab.id) }
        moveSelections(awayFrom: tab, reason: reason)
        if let id = tab.privateSessionID { closeIdlePrivateAgentWindows(in: id) }
        return true
    }

    /// An unseen window has no close button. Keep its profile alive while a download still needs it.
    private func closeIdlePrivateAgentWindows(in id: UUID) {
        guard privateRuntimes[id] != nil,
              !privateDownloads.contains(where: { $0.personaID == id && !$0.isFinished }) else { return }
        for window in windows where window.privateSessionID == id && window.privateOwnerID != nil
            && window.privateTabs.isEmpty && window.nsWindow?.isVisible == false {
            window.close()
        }
    }

    /// Closing a pinned tab (bookmark rule 4), which returns whether the tab was still listed: its page closes as a closed tab's does, but the tab keeps its place, folder, and ID with a stand-in at its saved page, without page state, that shows the site's icon. A window that shows its page in fullscreen leaves it, its prompts end, and it leaves its split view; each window that selected it selects another tab before the stand-in takes its place, so that no window loads the page again. Nothing joins the closed list or the tab close log.
    @discardableResult
    private func unloadToSavedPage(_ tab: Tab, reason: TabCloseReason) -> Bool {
        guard tabs.contains(where: { $0 === tab }) else { return false }
        windows.forEach { $0.setPageFullscreen(false, of: tab) }
        // Its popups close first. Ending the tab's prompts runs the code that asked for them, which can close the tab, so the list is read again afterwards.
        closePopups(ofTab: tab.id)
        abandonPageDownloads(of: tab)
        prompts.dismiss(tabID: tab.id)
        guard tabs.contains(where: { $0 === tab }) else { return false }
        downloadOnlyTabIDs.remove(tab.id)
        moveSelections(awayFrom: tab, reason: reason)
        retire(tab.unloadToSavedPage(), of: tab.personaID)
        (tab.webContents as? UnloadedWebContents)?.loadSiteIcon()
        loadPageIfShown(tab)
        return true
    }

    /// The tab whose close Back asked for, whose windows return to its opener (`requestCloseTab(_:returningToOpener:)`), only while it closes.
    private var tabReturningToOpener: UUID?

    /// Each main window that selected a tab that closes or unloads selects another: the tab it selected before, a pinned tab and a favorite's tab too, or with a download-only tab any tab by its last selection. A popup that closes itself or starts a download, and a tab that Back closes, return to the tab of their opener first. A favorite's tab leaves the selection to a tab of the window's current space. A small window closes with its tab. The tab leaves its split view first, and the opener is read after it.
    private func moveSelections(awayFrom tab: Tab, reason: TabCloseReason) {
        let splitNeighbor = leaveSplitView(tab).flatMap { id in tabs.first { $0.id == id } }
        let returnsToOpener = reason == .page || reason == .download || tabReturningToOpener == tab.id
        let opener = returnsToOpener ? allTabs.first { $0.webContents === tab.opener && $0.isListedInSidebar } : nil
        for window in windows where window.selectedTabID == tab.id {
            if window.isPrivate {
                let candidates = [opener].compactMap { $0 } + window.previouslySelectedTabs + window.privateTabs.filter { $0.agentOwnerID == nil }
                window.selectTab(candidates.first { candidate in candidate !== tab && window.privateTabs.contains { $0 === candidate } }?.id)
                continue
            }
            guard window.kind == .main else {
                window.close()
                continue
            }
            let next = Self.tabToSelect(after: tab, opener: opener, splitNeighbor: splitNeighbor, among: tabs, spaceID: tab.spaceID ?? window.currentSpaceID,
                                        recentTabs: reason == .download ? window.recentTabs.filter { $0.agentOwnerID == nil } : window.previouslySelectedTabs, isShownInAnotherWindow: window.isShownInAnotherWindow)
            window.selectTab(next?.id)
        }
    }

    /// The tab that a window selects after its selected `tab` closes or unloads, one that no other window shows (window rule 3): `opener`, then `splitNeighbor`, so the rest of a split view stays on screen, then `recentTabs`, the tabs the window selected before, most recent first, which include a pinned tab and a favorite's tab, or else a listed open tab of `spaceID` among `tabs` before a pinned one, or nil for the empty page. A pinned tab without its page is passed over: it is closed (bookmark rule 4), so selecting it would load a page the user closed or has not opened since launch, and two pinned tabs whose saved pages are files would download them in turn.
    static func tabToSelect(after tab: Tab, opener: Tab?, splitNeighbor: Tab?, among tabs: [Tab], spaceID: UUID?, recentTabs: [Tab] = [], isShownInAnotherWindow: (Tab) -> Bool) -> Tab? {
        let siblings = tabs.filter { $0 !== tab && $0.spaceID == spaceID && $0.agentOwnerID == nil && $0.isListedInSidebar }
        let candidates = [opener, splitNeighbor].compactMap { $0 } + recentTabs + siblings.filter { !$0.isPinned } + siblings
        return candidates.first { $0 !== tab && ($0.isLoaded || !$0.isPinned) && !isShownInAnotherWindow($0) }
    }

    /// Gives an unloaded tab its page again at once when a window shows it after all, as one that a window selected while its page was asked to leave.
    private func loadPageIfShown(_ tab: Tab) {
        if window(showing: tab) != nil { loadPage(of: tab) }
    }

    /// Closes a preview's page unless a tab took it, ending the prompts of a tab's popup first.
    func retire(_ preview: PagePreview) {
        if preview.isTabPopup {
            prompts.detachPopup(preview.promptID)
            prompts.dismiss(tabID: preview.promptID)
            endAgentFileChoosers(of: preview.promptID)
        }
        guard !allTabs.contains(where: { $0.webContents === preview.webContents }) else { return }
        // The page stops reporting to the panel before it closes.
        preview.webContents.uiDelegate = nil
        retire(preview.webContents, of: preview.personaID)
    }

    /// The popups of a tab's page close with the page, from whichever path closes, archives, or unloads it: those that wait for the tab and those in a window's panel. What they asked ends without asking the tab again (`tabsClosingPopups`).
    func closePopups(ofTab id: UUID) {
        tabsClosingPopups.insert(id)
        defer { tabsClosingPopups.remove(id) }
        allTabs.first { $0.id == id }?.heldPopups.discardAll()
        if let stack = parkedPopups.removeValue(forKey: id) { stack.reversed().forEach(retire) }
        for window in windows where window.preview?.hostTabID == id { window.closePreview() }
        agentExtensionPopups.tabDidClose(id)
    }

    /// The origin a tab's Pop-ups answer is kept under: its page's site, in a Persona that remembers answers. A private tab and the Agents Persona's keep none, nor does a page without a web address.
    func popupAnswerOrigin(of tab: Tab) -> String? {
        guard !tab.isPrivate, tab.personaID != agentOnlyPersonaID else { return nil }
        return (tab.committedURL ?? tab.url).flatMap(SitePermissionStore.origin(of:))
    }

    /// Always Allow on the pane's notice: saves Allow for the tab's site in its Persona, as the site settings popover does, and opens the windows it holds.
    func alwaysAllowPopups(of tab: Tab) {
        if let origin = popupAnswerOrigin(of: tab) { sitePermissions.set(.allow, for: [.popups], origin: origin, in: tab.personaID) }
        tab.openHeldPopups()
    }

    /// Whether a tab's page has popups in Peek, shown or waiting.
    func hasPopups(_ tabID: UUID) -> Bool {
        parkedPopups[tabID] != nil || windows.contains { $0.preview?.hostTabID == tabID }
    }

    /// The window whose panel holds `preview`, shown or under another, or else the window that shows its tab, an agent panel only in a window of the tab's Persona, or else a main window in its tab's space: where a popup's page opens pages and closes, also after its tab moved to another window or its window closed. Nil when no such window is open, so that no window switches its space for the popup (`openPageWithoutWindow(_:from:runtime:)`).
    func window(holding preview: PagePreview) -> BrowserWindowModel? {
        if let window = windows.first(where: { $0.holdsPreview(preview) }) { return window }
        guard let tab = preview.hostTab else { return nil }
        return windows.first { $0.shows(tab) || ($0.showsInAgentPanel(tab) && $0.personaID == tab.personaID) }
            ?? windows.first { $0.kind == .main && !$0.isPrivate && tab.spaceID != nil && $0.currentSpaceID == tab.spaceID }
    }

    /// A page that a tab's popup in Peek opened while no window shows its tab's space becomes a tab in that space, or the Persona's preferred space for a favorite's tab, without selecting it or switching any window's space. The popups that wait with the tab become tabs there first, the opener's page among them, so the opened page keeps its opener, as when a page under the top one opens a tab.
    func openPageWithoutWindow(_ page: any EngineWebContents, from preview: PagePreview, runtime: EngineRuntime) {
        runtime.browser.takeOwnership(of: page)
        let spaceID = preview.hostTab?.spaceID ?? preferredSpace(in: preview.personaID).id
        if let id = preview.hostTabID, let stack = parkedPopups[id], stack.contains(where: { $0 === preview }) {
            parkedPopups[id] = nil
            for popup in stack {
                _ = adopt(popup.webContents, spaceID: spaceID, personaID: popup.personaID, pinned: false, select: false, opener: popup.opener, preferredEngine: popup.requestedEngine)
                carryPrompts(of: popup)
            }
        }
        _ = adopt(page, spaceID: spaceID, personaID: preview.personaID, pinned: false, select: false, opener: preview.webContents, preferredEngine: preview.requestedEngine)
    }

    /// A popup's waiting prompts, an agent's file choosers, and its waiting downloads go with its page to the tab that took it, so that an open `confirm()` stays the page's question; without such a tab its prompts end.
    func carryPrompts(of preview: PagePreview) {
        guard preview.isTabPopup else { return }
        prompts.detachPopup(preview.promptID)
        guard let tab = allTabs.first(where: { $0.webContents === preview.webContents }) else { return prompts.dismiss(tabID: preview.promptID) }
        prompts.move(from: preview.promptID, to: tab.id)
        moveAgentFileChoosers(from: preview.promptID, to: tab.id)
        movePopupDownloads(of: preview, to: tab)
    }

    /// The page of a popup that waits for its tab closed itself, with no window to take it: it leaves its stack.
    func dropParkedPopup(_ preview: PagePreview) {
        if let id = preview.hostTabID, var stack = parkedPopups[id] {
            stack.removeAll { $0 === preview }
            parkedPopups[id] = stack.isEmpty ? nil : stack
        }
        retire(preview)
    }

    /// Closes a page of the Persona that no tab shows any more, through the runtime that created it. A page whose downloads would stop with it stays open on a blank page until they finish. A tab without its page has none to close.
    func retire(_ webContents: any EngineWebContents, of personaID: Persona.ID) {
        defer { automaticPictureInPicture.contentsDidRetire(webContents) }
        agentNetwork.scheduleRefresh()
        AgentInputWindows.release(webContents.view)
        guard !(webContents is UnloadedWebContents), let runtime = privateRuntimes[personaID]?[webContents.engineKind] ?? personaEngines[personaID]?.runtimes[webContents.engineKind] else { return }
        if webContents.closingStopsDownloads {
            // Without a delegate the page's own questions, such as its leave-page check on the way to the blank page, get their default answers. Its developer tools close with its tab.
            webContents.uiDelegate = nil
            webContents.devTools?.close()
            webContents.navigationController.load(URLRequest(url: URL(string: "about:blank")!))
            downloadPages.append((runtime, webContents))
        } else {
            runtime.browser.closeWebContents(webContents)
        }
    }

    /// Adds a closed or archived tab's record to the closed list as the list keeps it (`SessionSnapshot.TabRecord.closed`), dropping the oldest beyond `SessionSnapshot.maximumClosedTabs`.
    private func addToClosedList(_ record: SessionSnapshot.TabRecord) {
        closedTabs.append(record.closed)
        if closedTabs.count > SessionSnapshot.maximumClosedTabs { closedTabs.removeFirst(closedTabs.count - SessionSnapshot.maximumClosedTabs) }
    }

    public var hasClosedTabs: Bool { !closedTabs.isEmpty }

    /// Reopens the newest closed tab in its original space and folder, keeping its ID when available and its saved page when pinned, and selects it in the sidebar target. When its space is gone, it reopens in its Persona's preferred space, or in the sidebar target's current space once its Persona is gone too.
    /// The space of the tab that Reopen Closed Tab would reopen, for agents' `reopen_closed_tab`.
    var lastClosedTabSpaceID: UUID? { closedTabs.last?.spaceID }
    /// Its page, for the card that asks about it.
    var lastClosedPage: (title: String, url: URL?)? { closedTabs.last.map { ($0.title, $0.url) } }
    /// A preflight ID only when reopening will preserve it; a collision would create a different tab.
    var lastClosedTabID: UUID? {
        guard let id = closedTabs.last?.id, !allTabs.contains(where: { $0.id == id }), !savedFavoriteTabs.values.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    public func reopenLastClosedTab() {
        reopenLastClosedTab(select: true)
    }

    @discardableResult
    func reopenLastClosedTab(select: Bool) -> Tab? {
        guard !isQuitting, let record = closedTabs.popLast() else { return nil }
        undoableCloseCount = max(0, undoableCloseCount - 1)
        let spaceID = if spaces.contains(where: { $0.id == record.spaceID }) {
            record.spaceID
        } else if let personaID = record.personaID, persona(withID: personaID) != nil {
            preferredSpace(in: personaID).id
        } else {
            sidebarTarget().currentSpaceID
        }
        let personaID = personaID(ofSpace: spaceID)
        // Sync can reinstate a pin while its local closed record still waits. Open tabs keep their IDs, as they do when loading a snapshot.
        let id = record.id ?? UUID()
        let idInUse = allTabs.contains { $0.id == id } || savedFavoriteTabs.values.contains { $0.id == id }
        let tab = adopt(makeWebContents(url: record.url, engine: record.engine, state: nil, in: personaID), id: idInUse ? UUID() : id, spaceID: spaceID, personaID: personaID, pinned: record.isPinned, select: select, preferredEngine: record.engine ?? defaultEngine)
        tab.reopen(record, folderID: existingFolderID(record.folderID, spaceID: spaceID, pinned: record.isPinned))
        return tab
    }

    /// Duplicate: opens a copy of a space's tab right after it, in its list and folder, at its current address in its engine, and returns it for the window to select. A copy of an agent tab goes outside its agent folder as the user's own tab. A pinned copy keeps the original's saved page (bookmark rule 2). A favorite's tab and a small window's tab have no row to duplicate.
    func duplicateTab(_ tab: Tab) -> Tab? {
        guard let spaceID = tab.spaceID, tab.isListedInSidebar, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return nil }
        let copy = makeTab(makeWebContents(url: tab.url, engine: tab.preferredEngine, state: nil, in: tab.personaID), id: UUID(), spaceID: spaceID, personaID: tab.personaID, pinned: tab.isPinned)
        copy.preferredEngine = tab.preferredEngine
        copy.folderID = tab.agentOwnerID == nil ? tab.folderID : nil
        copy.savedPage = tab.savedPage
        tabs.insert(copy, at: index + 1)
        return copy
    }

    /// The tab row's Rename, as `BrowserWindowModel.renameTab(_:to:)` describes it: the name the row shows already changes nothing, and an empty name or the page's own title restores the page's title.
    func renameTab(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tab = tabs.first(where: { $0.id == id }), trimmed != tab.shownTitle else { return }
        if trimmed.isEmpty || trimmed == tab.shownPageTitle {
            tab.customTitle = nil
            tab.suggestedTitle = tab.url.map { SuggestedTitle(title: nil, url: $0) }
        } else {
            tab.customTitle = trimmed
        }
    }

    /// Pressing another key or clicking in the page makes ⌘Z undo there instead of reopening tabs.
    public func forgetUndoableCloses() {
        undoableCloseCount = 0
    }

    /// Moves a tab next to `neighbor`, before or after it, while both are open tabs of one space outside folders, as for a tab a web extension opens, and reports whether it moved; otherwise the tab stays where it is.
    @discardableResult
    func placeTab(_ tab: Tab, nextTo neighbor: Tab, after: Bool) -> Bool {
        guard tab.id != neighbor.id, neighbor.spaceID == tab.spaceID, !tab.isPinned, !neighbor.isPinned, tab.folderID == nil, neighbor.folderID == nil, neighbor.isListedInSidebar,
              let from = tabs.firstIndex(where: { $0.id == tab.id }) else { return false }
        var reordered = tabs
        reordered.remove(at: from)
        guard let to = reordered.firstIndex(where: { $0.id == neighbor.id }) else { return false }
        reordered.insert(tab, at: after ? to + 1 : to)
        tabs = reordered
        return true
    }

    /// Swaps a space's tab with its neighbor in its folder, or among its space's pinned or open tabs outside folders.
    func moveTab(_ tab: Tab, up: Bool) {
        guard let spaceID = tab.spaceID, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let siblings = tab.folderID == nil ? tabsOutsideFolders(in: spaceID, pinned: tab.isPinned) : tabs.filter { $0.folderID == tab.folderID }
        guard let position = siblings.firstIndex(where: { $0.id == tab.id }) else { return }
        let target = up ? position - 1 : position + 1
        guard siblings.indices.contains(target), let neighborIndex = tabs.firstIndex(where: { $0.id == siblings[target].id }) else { return }
        tabs.swapAt(index, neighborIndex)
    }

    /// Moves a dragged tab to `target`'s place and adopts its space, pinned state, and folder, allowing moves between pinned and open lists and into and out of folders. An explicit side places the tab at its previewed slot. Otherwise, within a list, dragging from above places the tab below the target. A target in a space of another Persona or in an agent folder that does not already hold the tab, since a tab reaches an agent only when the agent opens it, leaves the tab where it is.
    public func moveTab(_ id: UUID, to target: Tab, after: Bool? = nil) {
        guard id != target.id, let spaceID = target.spaceID, canMoveTab(id, toSpace: spaceID),
              let from = tabs.firstIndex(where: { $0.id == id }), let to = tabs.firstIndex(where: { $0.id == target.id }) else { return }
        let tab = tabs[from]
        if target.agentOwnerID != nil, tab.folderID != target.folderID { return }
        let isSameList = tab.spaceID == target.spaceID && tab.isPinned == target.isPinned && tab.folderID == target.folderID
        var reordered = tabs
        reordered.remove(at: from)
        guard let targetIndex = reordered.firstIndex(where: { $0.id == target.id }) else { return }
        movingTabs {
            tab.spaceID = spaceID
            tab.isPinned = target.isPinned
            tab.folderID = target.folderID
            reordered.insert(tab, at: (after ?? (isSameList && from < to)) ? targetIndex + 1 : targetIndex)
            tabs = reordered
        }
    }

    /// Runs a change of tabs' places, then removes each agent folder that the change emptied. Every move of a tab goes through here, whether it is dragged, moved to another folder or space, or unpinned.
    private func movingTabs(_ change: () -> Void) {
        change()
        removeEmptyAgentFolders()
    }

    /// Settings ▸ Tabs & Appearance saves under this key how many hours an unpinned tab stays open without being selected; 0 turns archiving off.
    public static let archiveAfterHoursKey = "ARCHArchiveAfterHours"

    /// The hours while nothing is saved under `archiveAfterHoursKey`.
    public static let archiveAfterHoursByDefault = 12

    /// Closes unpinned listed tabs inactive for the hours saved under `archiveAfterHoursKey` (`archiveAfterHoursByDefault` while none are; 0 disables), so a small window's tab stays, and so does an agent's tab, which closes with its agent or at quit. The tabs windows show, each window's selected tab and the other panes of its split view, count as active now. Background drafts, playback and capture also count as active.
    public func archiveInactiveTabs() {
        let now = Date()
        guard let cutoff = Self.archiveCutoff(now: now, in: userDefaults) else { return }
        windows.flatMap(\.paneTabs).forEach { $0.lastActivatedAt = now }
        for tab in tabs where tab.isListedInSidebar && !tab.isPinned && tab.agentOwnerID == nil {
            if tab.hasActivityToPreserve {
                tab.lastActivatedAt = now
            } else if tab.lastActivatedAt < cutoff {
                closeTab(tab, reason: .archive)
                undoableCloseCount = 0
            }
        }
    }

    /// `nil` when archiving is disabled.
    private static func archiveCutoff(now: Date, in defaults: UserDefaults) -> Date? {
        let hours = defaults.object(forKey: archiveAfterHoursKey) == nil ? archiveAfterHoursByDefault : defaults.integer(forKey: archiveAfterHoursKey)
        guard hours > 0 else { return nil }
        return now.addingTimeInterval(-TimeInterval(hours) * 3600)
    }

    /// The tab stores the pinned flag; the session republishes changes for views that group tabs by it. A tab in a folder leaves it, because the folder stays in the other list.
    public func togglePinned(_ tab: Tab) {
        guard !tab.isPrivate else { return }
        objectWillChange.send()
        movingTabs {
            tab.folderID = nil
            tab.isPinned.toggle()
        }
    }

    /// Accepts only a full URL with a scheme and host, a file URL, which has no host, or an address without spaces whose host is dotted, `localhost` or a name under it, or an IPv6 address in brackets. Adds `http://` to an address on this Mac, where development servers run without TLS, and `https://` to the others. `localhost:3000` is thus an address, though it parses as a URL whose scheme is `localhost`. A file URL loads as typed, so the address of a dropped file that the palette shows reloads the file instead of sending its path to the search engine. Arch addresses resolve to their destination (`InternalPage.destination`).
    public nonisolated static func url(forInput input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let page = InternalPage(address: text) { return page.destination }
        if let parsed = URL(string: text), let scheme = parsed.scheme, parsed.host != nil || scheme.lowercased() == "file" { return parsed }
        guard !text.contains(" "), let parsed = URL(string: "https://\(text)"), let host = parsed.host?.lowercased(), !host.isEmpty else { return nil }
        if isOnThisMac(host) { return URL(string: "http://\(text)") }
        return host.contains(".") || host.contains(":") ? parsed : nil
    }

    /// Whether `host`, in lowercase, names this Mac: `localhost`, a name under it, or a loopback address (127.0.0.0/8 or ::1).
    nonisolated private static func isOnThisMac(_ host: String) -> Bool {
        if host == "localhost" || host.hasSuffix(".localhost") { return true }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 { return withUnsafeBytes(of: &ipv4) { $0[0] } == 127 }
        var ipv6 = in6_addr()
        return inet_pton(AF_INET6, host, &ipv6) == 1 && withUnsafeBytes(of: &ipv6) { Array($0) } == [UInt8](repeating: 0, count: 15) + [1]
    }

    /// Returns a site's results page for text that starts with a site search keyword and a space, the input URL, a web search URL for other text, such as a keyword whose template makes no web address, or `nil` for empty text.
    nonisolated static func destination(forInput input: String, siteSearch: SiteSearchStore) -> URL? {
        if let search = siteSearch.match(input), let url = search.shortcut.resultsURL(for: search.query) { return url }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = url(forInput: text) { return url }
        return searchResultsURL(for: text)
    }

    /// The results page of the search engine chosen in Settings for `text`.
    nonisolated public static func searchResultsURL(for text: String) -> URL {
        var components = URLComponents(url: searchURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "q", value: text)]
        return components.url!
    }

    // MARK: Plugins

    /// The plugins the app ships, which every Persona's manager offers.
    let builtInPlugins: [any BuiltInPlugin.Type]
    /// Where the Personas' plugin secrets live: the login keychain in the app, memory in the tests.
    let pluginSecrets: PluginSecretsLocation
    /// Connects each tab to its Persona's plugins.
    private let pluginPages = PluginPages()
    /// Answers the internal pages' script in every tab (`InternalPageBridge`), made when a page first asks.
    lazy var internalPages = InternalPageBridge(session: self)
    /// The agents' request rules, whose page script `pluginPages` gives each tab they reach (docs/agents.md, Tools ▸ Network).
    let agentNetwork = AgentNetworkRules()

    /// Gives the tabs their page scripts again, from each page's next document on, as when the agents' request rules that reach them change.
    func refreshPageScripts(ofTabs ids: Set<UUID>) {
        pluginPages.refreshPageScripts(ofTabs: ids)
    }
    /// Downloads missing synced packages and reports their local installation status.
    public let pluginSync = PluginSyncCoordinator()
    /// Hosts each Persona's web extensions in the windows and tabs.
    let webExtensionHost = SessionWebExtensionHost()

    /// A sidebar page can continue displaying its existing plugin rows while it slides offscreen.
    func loadedPlugins(in personaID: Persona.ID) -> PluginManager? {
        personaEngines[personaID]?.plugins
    }

    /// The Persona's plugins, kept in its folder under the app's Application Support folder, created on first use, with the runtime of its web extensions, which reach the native apps that the host manifests in `nativeMessagingHosts` name, under the proof gate that staging and the review also follow. For a private window's session, its copy of the plugins of the Persona it was opened from (`privatePluginManager(of:)`).
    public func plugins(in personaID: Persona.ID) -> PluginManager {
        if privateRuntimes[personaID] != nil || endedPrivateSessions.contains(personaID) { return privatePluginManager(of: personaID) }
        let engines = engines(of: personaID)
        if let plugins = engines.plugins { return plugins }
        let webExtensions = WebExtensionRuntime(persona: personaID, host: webExtensionHost, hostLinks: nativeMessagingHosts)
        // The host knows the session before the manager asks the runtime which engines run extensions.
        webExtensionHost.follow(webExtensions, of: personaID, in: self)
        let plugins = PluginManager(persona: personaID, directory: userDataDirectory, builtIns: builtInPlugins, runtimes: [webExtensions], events: events, browserHost: pluginBrowserHost,
                                    ai: ai, secrets: pluginSecrets)
        plugins.nativeAppGate = nativeMessagingHosts
        plugins.onSyncChange = { [weak self] in
            guard let self else { return }
            pluginSync.reconcile(in: self)
            onPluginSyncChange?()
        }
        engines.plugins = plugins
        engines.webExtensions = webExtensions
        // The session compares each change of the names with the names before it, starting from none, as before the runtime, so that the names of the manager's first list also reach a tab that showed an extension's page before the runtime named it, and a first list that names nothing announces nothing. The manager lists its first plugins as it is made, which a view body can do, so each change reaches the session on the next turn of the run loop, after that body has drawn.
        engines.webExtensionNames = webExtensions.$pageNames
            .scan(([String: String](), [String: String]())) { ($0.1, $1) }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] names in self?.extensionNamesDidChange(from: names.0, to: names.1, in: personaID) }
        // Profiles that started before the runtime, as the default Persona's in the primary engine at launch.
        for runtime in engines.runtimes.values {
            if let extensions = runtime.context.extensions { webExtensions.profileDidStart(with: extensions, of: runtime.kind) }
        }
        pluginPages.follow(plugins, of: personaID)
        return plugins
    }

    /// Has every Persona's web extension runtime take out of Chromium the versions that the proof gate comes to refuse, as under the links a pass is about to make (`NativeMessagingHostLinks.gateWidens`). A Persona whose runtime the session has not made yet does so when it makes it, as its profiles' starts reach the runtime.
    private func takeGatedVersionsOutOfChromium() async {
        for runtime in personaEngines.values.compactMap(\.webExtensions) {
            await runtime.takeGatedVersionsOutOfChromium()
        }
    }

    /// The name of the Persona's installed web extension whose page is at `url` (`WebExtensionRuntime.name(ofPageAt:)`), or nil for another address. It makes no runtime, since a Persona without one has no extension's page open.
    func extensionName(ofPageAt url: URL, in personaID: Persona.ID) -> String? {
        (privateWebExtensions[personaID] ?? personaEngines[personaID]?.webExtensions)?.name(ofPageAt: url)
    }

    /// Has the views that name the Persona's extension pages by their extensions read the names again, after an install, an update that renames an extension, or a removal changes `WebExtensionRuntime.pageNames` from `old` to `new`. Each of the Persona's tabs on a page outside the web schemes whose host is an identifier whose name changed announces a change, which the views that name the page follow: the address pill, a small window's top row, the sidebar's row, the tab switcher's and the palette's rows, the site settings popover's header, and floating developer tools each follow the tab, and the window's title follows the window's selected tab, which the window model passes on. Each of the Persona's windows whose palette is open announces one too, since the palette's Go to row names a typed address and its matches filter every tab by its name, which no tab's change reaches. A change that names no identifier differently, as a first list that names nothing, announces nothing.
    private func extensionNamesDidChange(from old: [String: String], to new: [String: String], in personaID: Persona.ID) {
        let hosts = Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }
        guard !hosts.isEmpty else { return }
        for tab in allTabs where tab.personaID == personaID {
            guard let url = tab.url, let scheme = url.scheme?.lowercased(), !EngineURLSchemes.web.contains(scheme), let host = url.host?.lowercased(), hosts.contains(host) else { continue }
            tab.objectWillChange.send()
        }
        for window in windows where window.personaID == personaID && window.commandPaletteMode != nil { window.objectWillChange.send() }
    }

    /// The runtime of the Persona's web extensions, for their actions in the site settings popover.
    public func webExtensions(in personaID: Persona.ID) -> WebExtensionRuntime? {
        _ = plugins(in: personaID)
        if privateRuntimes[personaID] != nil { return privateWebExtensions[personaID] }
        return engines(of: personaID).webExtensions
    }

    /// The registered engines that run web extensions on this Mac, each with its extension runtime's version, without starting any of them. An engine whose application did not start is not one of them.
    var extensionRuntimeVersions: [EngineKind: String] {
        var versions: [EngineKind: String] = [:]
        for kind in registry.registeredKinds where !enginesThatDidNotStart.contains(kind) {
            guard let engine = registry.engine(for: kind), engine.capabilities.contains(.extensions), let version = engine.extensionRuntimeVersion else { continue }
            versions[kind] = version
        }
        return versions
    }

    /// The Persona's profiles in the engines that run web extensions, by engine, which start if they have not started. An engine whose application or profile does not start is left out: unlike a tab's runtime, it takes no other engine's profile, which would run each extension twice there.
    func extensionEngines(in personaID: Persona.ID) -> [EngineKind: any EngineExtensions] {
        if privateRuntimes[personaID] != nil { return privateExtensionEngines(of: personaID) }
        guard personas.contains(where: { $0.id == personaID }) else { return [:] }
        let personaEngines = engines(of: personaID)
        var engines: [EngineKind: any EngineExtensions] = [:]
        for kind in extensionRuntimeVersions.keys {
            engines[kind] = (personaEngines.runtimes[kind] ?? startRuntime(kind, in: personaEngines))?.context.extensions
        }
        return engines
    }

    /// Stops a deleted Persona's plugins for good and drops its manager, so that they write nothing more to the Persona's folder, which goes at the next launch. Its web extensions leave the engines with them.
    private func closePlugins(of engines: PersonaEngines) {
        pluginPages.stopFollowing(engines.personaID)
        webExtensionHost.stopFollowing(engines.personaID)
        engines.plugins?.close()
        engines.plugins = nil
        engines.webExtensions = nil
        engines.webExtensionNames = nil
    }

    /// Reloads the Persona's tabs whose pages the plugin's page scripts cover, so that the scripts of a plugin the user just switched on run there.
    public func reloadTabs(coveredByPageScriptsOf id: PluginID, in personaID: Persona.ID) {
        let plugins = plugins(in: personaID)
        for tab in allTabs where tab.personaID == personaID && tab.url.map({ plugins.pageScriptsCover($0, of: id) }) == true {
            tab.webContents.navigationController.reload()
        }
    }

    // MARK: Site permissions

    /// Answers the tabs' permission requests from their Persona's answers in `sitePermissions` or with a card on the tab, and keeps each profile's own kept answers in line with its Persona's answers.
    let permissionAnswers: SitePermissionAnswers

    /// The Agents Persona, which the session takes from `agent.json` when it is created and the agents' service then names through `BrowserAgentHost`: its profiles get no remembered answers, and its requests are denied without a card (agent decision 9). Never the default Persona, whose profile follows the answers from launch.
    var agentOnlyPersonaID: Persona.ID? {
        get { permissionAnswers.agentOnlyPersonaID }
        set { permissionAnswers.agentOnlyPersonaID = Self.agentOnly(newValue) }
    }

    /// Whether several Personas keep remembered site answers of their own, so that the permission card and Settings ▸ Websites name the Persona. The Agents Persona does not count.
    public var remembersAnswersInSeveralPersonas: Bool {
        permissionAnswers.holdsInSeveralPersonas(personas)
    }

    /// The Personas whose remembered answers Settings ▸ Websites shows: every Persona but the Agents Persona, which remembers none.
    public var personasWithRememberedAnswers: [Persona] {
        personas.filter { $0.id != agentOnlyPersonaID }
    }

    /// The Persona whose answers Settings ▸ Websites shows first: the active window's, unless it is the Agents Persona, else the default Persona.
    public var personaForWebsiteSettings: Persona.ID {
        let id = activeWindow?.currentSpace.resolvedPersonaID ?? Persona.defaultID
        return personasWithRememberedAnswers.contains { $0.id == id } ? id : Persona.defaultID
    }

    /// How a tab's permission card names the Persona that remembers its answer (Persona rule 7), as "the Persona of “Work / Research”", or nil while only one Persona keeps answers.
    private func permissionCardPersonaName(for tab: Tab) -> String? {
        guard remembersAnswersInSeveralPersonas else { return nil }
        let space = BrowserWindowModel.sheetSpace(ofTabIn: tab.spaceID, personaID: tab.personaID, spaces: spaces,
                                                  currentSpace: window(showing: tab)?.currentSpace ?? preferredSpace(in: tab.personaID))
        return BrowserWindowModel.sheetName(ofPersona: tab.personaID, space: space, among: personas)
    }

    /// The rule of `agentOnlyPersonaID`: the default Persona is never agent-only.
    private static func agentOnly(_ id: Persona.ID?) -> Persona.ID? {
        id == Persona.defaultID ? nil : id
    }

    // MARK: Prompts

    /// Queues a prompt for a tab, which a card shows over the tab's pane while a window shows the tab (`TabPromptQueue`), or `panel` as a sheet on that window for a file chooser. While the app quits, it ends at once without the user.
    func enqueuePrompt(_ content: PromptContent, panel: NSSavePanel? = nil, for tab: Tab, completion: @escaping (PromptResponse) -> Void) {
        prompts.enqueue(content, panel: panel, for: tab.id, completion: completion)
    }

    /// Queues a prompt whose content `makeContent` makes again each time a card shows it, from what is true then.
    func enqueuePrompt(making makeContent: @escaping () -> PromptContent, for tab: Tab, completion: @escaping (PromptResponse) -> Void) {
        prompts.enqueue(makeContent(), for: tab.id, makeContent: makeContent, completion: completion)
    }

    /// Answers a permission request of a popup in Peek that `tab`'s page opened as the tab's own request would be answered, from the Persona's remembered answers or on the popup's card, under the site that asks.
    func requestPermission(_ request: EnginePermissionRequest, ofPopup popup: PagePreview, of tab: Tab, completion: @escaping (Bool) -> Void) {
        let identity = PromptSiteIdentity.make(for: request.origin, tabURL: popup.url, favicon: nil)
        permissionAnswers.answer(request, forTab: popup.promptID, personaID: tab.personaID, in: runtime(of: tab)?.context, identity: identity,
                                 persona: permissionCardPersonaName(for: tab), ask: { [weak self] makeContent, response in
            guard let self else { return response(.dismissed) }
            self.prompts.enqueue(makeContent(), for: popup.promptID, makeContent: makeContent, completion: response)
        }, completion: completion)
    }

    /// Shows a file chooser of a popup in Peek as a sheet on the window, after the popup's prompts before it, naming who asks from the engine's report.
    func chooseFiles(_ request: EngineFileChooserRequest, ofPopup popup: PagePreview, completion: @escaping ([URL]?) -> Void) {
        // An agent that decides the tab's choosers decides the popup's, which a new document in the tab does not end.
        if let tab = popup.hostTab, let owner = tab.agentOwnerID ?? agents?.actingSession(onUserTab: tab.id) {
            return chooseFiles(inAgentTab: tab, owner: owner, request: request, key: popup.promptID, completion: completion)
        }
        let panel = FileChooserPanel.make(for: request)
        let content = TabPromptContent.fileChooser(identity: PromptSiteIdentity.make(for: request.origin ?? request.pageOrigin, tabURL: popup.url, favicon: nil))
        prompts.enqueue(content, panel: panel, for: popup.promptID) { completion(TabPromptContent.fileChooserResult($0) ? FileChooserPanel.chosenURLs(of: panel) : nil) }
    }

    // MARK: Zoom

    /// Each site's zoom factor other than 1, as a `UserDefaults` dictionary keyed by the site's host as `SiteEquivalents.canonicalSite(for:)` names it. A key written before sites were named so is a page's exact host, which a page of that host still reads while its site has no key of its own.
    private static let zoomFactorsKey = "ARCHZoomFactorsByHost"

    /// The remembered factor for a page of `host`: its site's, else its exact host's from before sites were named, else nil.
    nonisolated static func zoomFactor(forHost host: String, in factors: [String: Double]) -> Double? {
        factors[SiteEquivalents.canonicalSite(for: host)] ?? factors[host]
    }

    /// `factors` after remembering `factor` for `host`'s site: the site's key holds it, or nothing at 1, and every older key of the same site goes, so none of them can apply later.
    nonisolated static func zoomFactors(_ factors: [String: Double], setting factor: Double, forHost host: String) -> [String: Double] {
        let site = SiteEquivalents.canonicalSite(for: host)
        var factors = factors.filter { $0.key == site || SiteEquivalents.canonicalSite(for: $0.key) != site }
        factors[site] = abs(factor - 1) < 0.001 ? nil : factor
        return factors
    }

    /// Sets a tab's zoom and remembers it for the page's site, so that the site's other open tabs follow: the same host, or a host of the same `SiteEquivalents` group, but not another subdomain. A page without a host keeps the factor until its next load.
    func setZoom(_ factor: Double, of tab: Tab) {
        if tab.isPrivate { tab.webContents.zoomFactor = factor; return }
        guard let host = tab.webContents.url?.host, !host.isEmpty else {
            tab.webContents.zoomFactor = factor
            return
        }
        let site = SiteEquivalents.canonicalSite(for: host)
        let defaults = userDefaults
        let factors = defaults.dictionary(forKey: Self.zoomFactorsKey) as? [String: Double] ?? [:]
        defaults.set(Self.zoomFactors(factors, setting: factor, forHost: host), forKey: Self.zoomFactorsKey)
        for tab in allTabs where tab.webContents.url?.host.map(SiteEquivalents.canonicalSite(for:)) == site { applyZoom(to: tab) }
    }

    /// Gives a tab its site's remembered zoom factor, then its host's from before sites were named, or 1 for neither.
    private func applyZoom(to tab: Tab) {
        guard !tab.isPrivate else { return }
        let factors = userDefaults.dictionary(forKey: Self.zoomFactorsKey) as? [String: Double] ?? [:]
        let factor = tab.webContents.url?.host.flatMap { Self.zoomFactor(forHost: $0, in: factors) } ?? 1
        if abs(tab.webContents.zoomFactor - factor) > 0.001 { tab.webContents.zoomFactor = factor }
    }

    // MARK: Tab close log

    /// Why each tab closed this launch, for the tab close log window.
    public let closeLog = TabCloseLog()
    /// Which engines and profiles did not start this launch, and why, which the same window shows.
    public let engineStartLog = EngineStartLog()

    /// Drops a closing tab from each window's switcher order and, when `logs` holds, logs it with its crash count and the engines' total.
    private func recordClose(of tab: Tab, reason: TabCloseReason, logs: Bool, movedToAnotherPersona: Bool) {
        windows.forEach { $0.forgetActivation(of: tab.id) }
        if logs { closeLog.record(TabCloseLogEntry(reason: reason, tab: tab, sessionCrashCount: rendererCrashCount, movedToAnotherPersona: movedToAnotherPersona)) }
    }

    // MARK: Site data

    /// Deletes the site's cookies from every engine of the Persona at once, then each engine's other data for the site's origins, then reloads the Persona's tabs of the site, and calls `completion` once that data is gone. An engine that has not started for the Persona yet starts first, so that the cookies it keeps on disk cannot come back through a later copy. A private window's session clears its own engines.
    func clearSiteData(of site: SiteDataScope, in personaID: Persona.ID, completion: (() -> Void)? = nil) {
        let isPrivate = privateRuntimes[personaID] != nil
        let isSiteTab = { (tab: Tab) in
            (isPrivate ? tab.privateSessionID == personaID : tab.personaID == personaID && !tab.isPrivate) && tab.url?.host.map(site.contains(host:)) == true
        }
        let clearOtherData = { [weak self] in
            guard let self else { completion?(); return }
            let pages = self.allTabs.filter(isSiteTab).compactMap(\.url)
            let origins = Array(Set(site.origins + pages.compactMap(SiteDataScope.origin(of:))))
            let group = DispatchGroup()
            for runtime in self.cookieRuntimes(of: personaID) {
                group.enter()
                runtime.browser.removeSiteData(for: origins) { group.leave() }
            }
            group.notify(queue: .main) { [weak self] in
                defer { completion?() }
                guard let self else { return }
                for tab in self.allTabs where isSiteTab(tab) {
                    tab.webContents.navigationController.reloadWithoutCache()
                }
            }
        }
        if isPrivate {
            return removeCookies(in: personaID, where: { site.contains($0) }) { _ in clearOtherData() }
        }
        availableEngines.forEach { _ = runtime(for: $0, in: personaID) }
        engines(of: personaID).cookieSync.removeCookies(where: { site.contains($0) }, completion: clearOtherData)
    }

    /// The running engines that keep the cookies of a Persona, or of a private window's session, whose engines keep its own.
    private func cookieRuntimes(of id: UUID) -> [EngineRuntime] {
        if let runtimes = privateRuntimes[id] { return Array(runtimes.values) }
        return personaEngines[id].map { Array($0.runtimes.values) } ?? []
    }

    /// The cookies of a Persona, or of a private window's session, in every engine running for it, starting the default engine when none runs. A cookie more than one engine holds lists once, as the default engine keeps it, since the Persona's cookie copies keep the stores in step.
    func cookies(of id: UUID, completion: @escaping ([EngineCookie]) -> Void) {
        if cookieRuntimes(of: id).isEmpty, privateRuntimes[id] == nil, personas.contains(where: { $0.id == id }) { _ = runtime(for: defaultEngine, in: id) }
        let running = cookieRuntimes(of: id)
        let runtimes = running.filter { $0.kind == defaultEngine } + running.filter { $0.kind != defaultEngine }
        guard !runtimes.isEmpty else { return completion([]) }
        var stores = Array(repeating: [EngineCookie](), count: runtimes.count)
        let group = DispatchGroup()
        for (index, runtime) in runtimes.enumerated() {
            group.enter()
            runtime.browser.allCookies { cookies in
                stores[index] = cookies
                group.leave()
            }
        }
        group.notify(queue: .main) {
            var seen: Set<CookieSync.CookieKey> = []
            completion(stores.flatMap { $0 }.filter { seen.insert(CookieSync.CookieKey($0)).inserted })
        }
    }

    /// Stores cookies in a Persona, replacing those with the same name, domain, and path, in `engine`, or as `importCookies` does in its default engine when nil, whose cookie copies carry them to its other engine. A private window's session stores them in each of its engines. Completes with false when no engine runs to store them.
    func setCookies(_ cookies: [EngineCookie], in id: UUID, engine: EngineKind? = nil, completion: @escaping (Bool) -> Void) {
        guard !cookies.isEmpty else { return completion(true) }
        if let runtimes = privateRuntimes[id] {
            let group = DispatchGroup()
            for runtime in runtimes.values {
                group.enter()
                runtime.browser.setCookies(cookies) { group.leave() }
            }
            return group.notify(queue: .main) { completion(!runtimes.isEmpty) }
        }
        guard personas.contains(where: { $0.id == id }), let runtime = runtime(for: engine ?? defaultEngine, in: id) else { return completion(false) }
        runtime.browser.setCookies(cookies) { [weak self] in
            guard let engines = self?.personaEngines[id], engines.runtimes[runtime.kind] === runtime else { return completion(false) }
            // A tab in another engine may read the cookie as soon as this call returns.
            let group = DispatchGroup()
            for target in engines.runtimes.values where target !== runtime {
                group.enter()
                engines.cookieSync.copy(from: runtime, to: target) { group.leave() }
            }
            group.notify(queue: .main) { completion(true) }
        }
    }

    /// Deletes the cookies `shouldRemove` accepts from every engine of a Persona as Clear Site Data does, starting each engine first so that cookies it keeps on disk cannot come back, and completes with how many it found. A private window's session deletes them from each of its engines.
    func removeCookies(in id: UUID, where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping (Int) -> Void) {
        let isPrivate = privateRuntimes[id] != nil
        if !isPrivate {
            guard personas.contains(where: { $0.id == id }) else { return completion(0) }
            availableEngines.forEach { _ = runtime(for: $0, in: id) }
        }
        cookies(of: id) { [weak self] held in
            guard let self else { return completion(0) }
            let count = held.filter(shouldRemove).count
            if isPrivate {
                let group = DispatchGroup()
                for runtime in self.cookieRuntimes(of: id) {
                    group.enter()
                    runtime.browser.removeCookies(where: shouldRemove) { group.leave() }
                }
                return group.notify(queue: .main) { completion(count) }
            }
            guard let engines = self.personaEngines[id] else { return completion(0) }
            engines.cookieSync.removeCookies(where: shouldRemove) { completion(count) }
        }
    }

    /// Empties the HTTP cache of each engine running for a Persona, or a private window's session, and completes with those engines.
    func removeHTTPCaches(of id: UUID, completion: @escaping ([EngineKind]) -> Void) {
        let runtimes = cookieRuntimes(of: id)
        let group = DispatchGroup()
        for runtime in runtimes {
            group.enter()
            runtime.browser.removeHTTPCache { group.leave() }
        }
        group.notify(queue: .main) { completion(runtimes.map(\.kind)) }
    }

    /// Empties the HTTP cache of the profile a page loads in, the private window's own context or the Persona's profile in `engine`, for every site, then calls `completion` on the main thread. An engine that has not started for the Persona has no cache to empty.
    func removeHTTPCache(engine: EngineKind, personaID: Persona.ID, privateSessionID: UUID?, completion: @escaping () -> Void) {
        let runtime: EngineRuntime?
        if let privateSessionID {
            runtime = privateRuntimes[privateSessionID]?[engine]
        } else {
            runtime = personaEngines[personaID]?.runtimes[engine]
        }
        guard let runtime else { return completion() }
        runtime.browser.removeHTTPCache(completion: completion)
    }

    // MARK: Now Playing

    /// Shows the media of the focused or most recently audible tab in Now Playing and sends the media keys to it.
    private(set) var nowPlaying: NowPlaying?

    // MARK: Page reader and questions

    /// The conversations of the page reader and the question popover, which windows show. It follows the session's tabs once the session exists.
    public let pageAssistant = PageAssistant()
    /// The browser event bus (`docs/hooks.md`, Browser events), which `eventSource` posts to and the app shell passes to the consumers it creates.
    public let events = BrowserEventBus()
    private lazy var eventSource = BrowserEventSource(bus: events, userDefaults: userDefaults)
    /// The events of the tabs, windows, and downloads of the private windows that the user opened, apart from `events`, so that no outside client's `watch_events`, Persona's plugin, or built-in hook reads them. The app shell passes it to the hook registry, whose hooks get them while the user allows hooks in private windows, and each private window's copy of its plugins reads its own session's (`docs/agents.md`, Private windows).
    public let privateEvents = BrowserEventBus()
    public var privateSessionDidClose: ((UUID) -> Void)?
    private lazy var privateEventSource = BrowserEventSource(bus: privateEvents, userDefaults: userDefaults, followsPrivateWindows: true)
    /// Turns the bus's events into the AI interface's hook events and applies their actions, once the session exists.
    private let hooks = BrowserHooks()
    /// Reaches the tabs for the plugins' and hook scripts' tab calls, once the session exists.
    public let pluginBrowserHost = SessionPluginBrowserHost()

    // MARK: Drag and drop

    /// Moves a dragged favorite to `target`'s place.
    public func moveFavorite(_ id: UUID, to target: Favorite) {
        guard let from = favorites.firstIndex(where: { $0.id == id }), let to = favorites.firstIndex(where: { $0.id == target.id }), from != to else { return }
        var reordered = favorites
        reordered.insert(reordered.remove(at: from), at: to)
        favorites = reordered
    }

    /// Moves a dragged favorite to the gap's index among its Persona's other favorites, saving the preview's rows before publishing the order.
    public func moveFavorite(_ id: UUID, toIndex index: Int, rowSizes: [Int]? = nil) {
        guard let favorite = favorites.first(where: { $0.id == id }) else { return }
        let reordered = Self.inserting(favorite, at: index, into: favorites.filter { $0.id != id })
        if let rowSizes {
            setFavoriteRows(rowSizes, in: favorite.resolvedPersonaID)
        }
        if reordered != favorites { favorites = reordered }
    }

    /// Moves a dragged space to `target`'s place in the switcher, when both belong to the same Persona.
    public func moveSpace(_ id: UUID, to target: Space) {
        guard let from = spaces.firstIndex(where: { $0.id == id }), let to = spaces.firstIndex(where: { $0.id == target.id }), from != to,
              spaces[from].resolvedPersonaID == spaces[to].resolvedPersonaID else { return }
        var reordered = spaces
        reordered.insert(reordered.remove(at: from), at: to)
        spaces = reordered
    }

    /// Why Move to Space cannot move a tab or folder to the spaces of a Persona, which the menus show as the disabled items' help (`docs/windows-personas.md`, Moving tabs between spaces).
    enum SpaceMoveRefusal: Equatable {
        /// An agent's tab moves only within its Persona, where it leaves its agent folder as a dragged one does.
        case agentTab

        var help: String {
            switch self {
            case .agentTab: localized("An agent's tab stays in its Persona. Choose Keep Tabs on its folder first.")
            }
        }
    }

    /// Whether Move to Space and a drop on a space's symbol can take the tab anywhere: a tab in a space's list. A favorite's tab belongs to no space, and a small window's tab moves with its window's own Persona menu.
    func canMoveToAnotherSpace(_ tab: Tab) -> Bool {
        tab.spaceID != nil && tab.isListedInSidebar && tabs.contains { $0 === tab }
    }

    /// Why the tab cannot move to the spaces of the Persona `personaID`, or nil when it can. Its own Persona's spaces take any tab that `canMoveToAnotherSpace(_:)` allows.
    func spaceMoveRefusal(ofTab tab: Tab, toPersona personaID: Persona.ID) -> SpaceMoveRefusal? {
        personaID != tab.personaID && tab.agentOwnerID != nil ? .agentTab : nil
    }

    /// The guard of Move to Space and of a tab's drop on a space's symbol: another space, of any Persona, as `spaceMoveRefusal(ofTab:toPersona:)` allows.
    func canCarryTab(_ id: UUID, toSpace spaceID: UUID) -> Bool {
        guard let tab = tabs.first(where: { $0.id == id }), canMoveToAnotherSpace(tab), tab.spaceID != spaceID,
              let space = spaces.first(where: { $0.id == spaceID }) else { return false }
        return spaceMoveRefusal(ofTab: tab, toPersona: space.resolvedPersonaID) == nil
    }

    /// Move to Space, and a tab dropped on a space's symbol: the tab goes after that space's own pinned or open tabs, outside its folders, with its name, pinned state, and saved page. Within its Persona it keeps its ID and page. In a space of another Persona a new tab of that Persona takes its place (`replacingInPersona(_:_:folderIDs:)`). With `windowsFollow`, as for a drop, a window that selects the tab follows it to its new space, so the sidebar keeps showing the page's tab. Otherwise, as for the menus, each window keeps its space, and one that selected the tab selects another as closing the tab would, unless its space is the tab's new one. `activating`, the main window where the user moved the tab through a menu, the palette, or a drop, then shows its new space, selects the tab, and loads its page; moves the user did not start, such as a plugin's, pass none.
    public func moveTab(_ id: UUID, toSpace spaceID: UUID, windowsFollow: Bool = true, activating window: BrowserWindowModel? = nil) {
        guard canCarryTab(id, toSpace: spaceID), let moving = tabs.first(where: { $0.id == id }) else { return }
        // The other panes of its split view stay together in the space it leaves.
        let splitNeighbor = leaveSplitView(moving).flatMap { neighbor in tabs.first { $0.id == neighbor } }
        guard let index = tabs.firstIndex(where: { $0 === moving }) else { return }
        var reordered = tabs
        let tab = reordered.remove(at: index)
        movingTabs {
            tab.spaceID = spaceID
            tab.folderID = nil
            reordered.append(tab)
            tabs = reordered
        }
        let personaID = self.personaID(ofSpace: spaceID)
        let moved = tab.personaID == personaID ? [(old: tab, new: tab)] : replacingInPersona([tab], personaID, folderIDs: [:])
        finishMove(moved, toSpace: spaceID, windowsFollow: windowsFollow, splitNeighbor: splitNeighbor, activating: window)
    }

    /// Move to Space ▸ New Space: makes a space in the Persona, named as a new space is, and moves the tab there as `moveTab(_:toSpace:windowsFollow:activating:)` does for the menus, with `activating` showing the new space and selecting the tab. Nothing is made for a tab that cannot move there.
    public func moveTabToNewSpace(_ id: UUID, in personaID: Persona.ID, activating window: BrowserWindowModel? = nil) {
        guard let tab = tabs.first(where: { $0.id == id }), canMoveToAnotherSpace(tab), persona(withID: personaID) != nil,
              spaceMoveRefusal(ofTab: tab, toPersona: personaID) == nil else { return }
        moveTab(id, toSpace: makeSpace(in: personaID).id, windowsFollow: false, activating: window)
    }

    /// For tabs that a move put in a space of the Persona `personaID`: a new tab of that Persona with a new ID takes each one's place in the list, as Merge Into… makes them (`carryContents(ofSpace:toSpace:persona:)`), so sync deletes the old record and uploads a new one in that Persona. It has a stand-in at the old tab's address in the same engine, which loads in the Persona's profile once a window shows it, so the page state, the back and forward list, and the sign-in stay behind, and it keeps the saved page, name, pinned state, and the folder that `folderIDs` maps its old one to. The caller removes the old tabs once the windows have moved their selection (`finishMove(_:toSpace:windowsFollow:splitNeighbor:)`).
    private func replacingInPersona(_ olds: [Tab], _ personaID: Persona.ID, folderIDs: [UUID: UUID]) -> [(old: Tab, new: Tab)] {
        let pairs = olds.map { old in
            let page = UnloadedWebContents(url: old.url, title: old.title, engine: old.preferredEngine, state: nil)
            let tab = makeTab(page, id: UUID(), spaceID: old.spaceID, personaID: personaID, pinned: old.isPinned)
            tab.preferredEngine = old.preferredEngine
            tab.folderID = old.folderID.flatMap { folderIDs[$0] }
            tab.savedPage = old.savedPage
            tab.customTitle = old.customTitle
            tab.suggestedTitle = old.suggestedTitle
            tab.lastActivatedAt = old.lastActivatedAt
            return (old: old, new: tab)
        }
        // They join right after the tabs they replace, as restored tabs do, so the hooks post no new tab for them.
        pairs.forEach { $0.new.isRestored = true }
        let replacements = Dictionary(uniqueKeysWithValues: pairs.map { (ObjectIdentifier($0.old), $0.new) })
        tabs = tabs.flatMap { tab in
            if let replacement = replacements[ObjectIdentifier(tab)] { return [tab, replacement] }
            return [tab]
        }
        pairs.forEach { $0.new.isRestored = false }
        return pairs
    }

    /// Ends a move of tabs to the space `spaceID`, given as each old tab with the tab that now holds its place, itself within a Persona. With `windowsFollow`, each window that selects an old tab shows that space and selects its tab. Otherwise each main window that selects one, on another space, selects another tab as closing the tab would (`tabToSelect(after:opener:splitNeighbor:among:spaceID:recentTabs:isShownInAnotherWindow:)`), and one on that space selects its new tab. A window to reopen selects the new tab where it selected the old. `activating`, a main window where the user made the move, instead shows that space, selects the first moved tab, and loads its page. The replaced old tabs then close without joining the closed list, and their pages close through their Persona's runtime, where a page whose downloads still need it stays open on a blank page until they finish (`retire`).
    private func finishMove(_ moved: [(old: Tab, new: Tab)], toSpace spaceID: UUID, windowsFollow: Bool, splitNeighbor: Tab? = nil, activating: BrowserWindowModel? = nil) {
        let activating = activating.flatMap { window in window.kind == .main && windows.contains { $0 === window } ? window : nil }
        for window in windows where window !== activating {
            guard let pair = moved.first(where: { $0.old.id == window.selectedTabID }) else { continue }
            if windowsFollow || window.currentSpaceID == spaceID {
                window.currentSpaceID = spaceID
                if pair.new !== pair.old { window.selectTab(pair.new.id) }
            } else if window.kind == .main {
                let next = Self.tabToSelect(after: pair.old, opener: nil, splitNeighbor: splitNeighbor, among: tabs, spaceID: window.currentSpaceID, isShownInAnotherWindow: window.isShownInAnotherWindow)
                window.selectTab(next?.id)
            }
        }
        if let activating, let first = moved.first?.new {
            activating.selectTab(first.id)
        }
        for (old, new) in moved where new !== old {
            for index in windowsToReopen.indices where windowsToReopen[index].selectedTabID == old.id { windowsToReopen[index].selectedTabID = new.id }
            _ = removeTab(old, closedRecord: nil, reason: .persona, movedToAnotherPersona: true)
        }
    }

    /// Moves a dragged tab after its space's pinned or open tabs outside folders, so that a drag can take a tab out of a folder even when no other tab sits outside folders in that list.
    public func moveTabToListEnd(_ id: UUID, pinned: Bool) {
        guard let index = tabs.firstIndex(where: { $0.id == id }), let spaceID = tabs[index].spaceID,
              tabsOutsideFolders(in: spaceID, pinned: pinned).last?.id != id else { return }
        var reordered = tabs
        let tab = reordered.remove(at: index)
        movingTabs {
            tab.isPinned = pinned
            tab.folderID = nil
            reordered.append(tab)
            tabs = reordered
        }
    }

    // MARK: Folders

    /// Every space's folders. Among the folders of each parent, or at the top of each space's pinned or open list, the sidebar shows them in this order.
    @Published public private(set) var folders: [TabFolder] = []

    /// The folders and tabs as the sidebar nests them (bookmark rule 6), which the rows, the folder menus, and the moves below ask.
    var folderTree: FolderTree {
        FolderTree(folders: folders, tabs: tabs)
    }

    /// A space's folders in its pinned or open list, at every level.
    public func folders(in spaceID: UUID, pinned: Bool) -> [TabFolder] {
        folders.filter { $0.spaceID == spaceID && $0.isPinned == pinned }
    }

    /// A space's folders at every level: those among its pinned tabs, then those among its open tabs.
    public func folders(in spaceID: UUID) -> [TabFolder] {
        folders(in: spaceID, pinned: true) + folders(in: spaceID, pinned: false)
    }

    /// A space's pinned or open tabs that are in no folder, in sidebar order. A small window's tab, which is in no folder, is left out until it moves to a main window.
    public func tabsOutsideFolders(in spaceID: UUID, pinned: Bool) -> [Tab] {
        tabs.filter { $0.spaceID == spaceID && $0.isPinned == pinned && $0.folderID == nil && $0.isListedInSidebar }
    }

    /// Moves a tab into an ordinary folder of its space, at any level, after the folder's own tabs. The tab joins the folder's pinned or open list.
    public func moveTab(_ id: UUID, toFolder folderID: UUID) {
        guard let folder = folders.first(where: { $0.id == folderID }), !folder.isAgentFolder else { return }
        guard let index = tabs.firstIndex(where: { $0.id == id }), tabs[index].spaceID == folder.spaceID, tabs[index].folderID != folder.id else { return }
        var reordered = tabs
        let tab = reordered.remove(at: index)
        movingTabs {
            tab.isPinned = folder.isPinned
            tab.folderID = folderID
            reordered.append(tab)
            tabs = reordered
        }
    }

    /// Move Out of Folder: moves a tab into its folder's parent, or out of folders, first among the tabs there.
    public func moveOutOfFolder(_ tab: Tab) {
        changeFolderTree { $0.moveTabOut(tab) }
    }

    /// Move to Folder for a folder: moves it with everything it holds into another folder of its list, last among that folder's folders, as `FolderTree.canMoveFolder(_:into:)` allows.
    public func moveFolder(_ id: UUID, into parentID: UUID) {
        changeFolderTree { $0.moveFolder(id, into: parentID) }
    }

    /// Move Out of Folder for a folder: moves it with everything it holds up one level, right after the folder it leaves.
    public func moveFolderOut(_ id: UUID) {
        changeFolderTree { $0.moveFolderOut(id) }
    }

    /// A folder's drag among the rows: moves it with everything it holds to where `FolderTree.dropTarget(for:at:)` put it. A move into the space's other list pins or unpins the folder, its nested folders, and their tabs, so sync adds or removes their `Folder` and `Tab` records on the next save.
    func moveFolder(_ id: UUID, to target: FolderTree.DropTarget) {
        changeFolderTree { $0.moveFolder(id, to: target) }
    }

    /// Why the folder cannot move to the spaces of the Persona `personaID`, or nil when it can: a folder that holds an agent's tab stays in its Persona, as the tab does. An agent folder has no Move to Space and refuses every space (`canMoveFolder(_:toSpace:)`).
    func spaceMoveRefusal(ofFolder id: UUID, toPersona personaID: Persona.ID) -> SpaceMoveRefusal? {
        guard let folder = folders.first(where: { $0.id == id }), self.personaID(ofSpace: folder.spaceID) != personaID else { return nil }
        return folderTree.tabs(inside: id).lazy.compactMap { self.spaceMoveRefusal(ofTab: $0, toPersona: personaID) }.first
    }

    /// The guard of Move to Space for a folder and of a folder's drop on another space's symbol: a space other than its own, of any Persona, as `spaceMoveRefusal(ofFolder:toPersona:)` allows. An agent folder stays where its agent works.
    func canMoveFolder(_ id: UUID, toSpace spaceID: UUID) -> Bool {
        guard let folder = folders.first(where: { $0.id == id }), !folder.isAgentFolder, folder.spaceID != spaceID,
              let to = spaces.first(where: { $0.id == spaceID }) else { return false }
        return spaceMoveRefusal(ofFolder: id, toPersona: to.resolvedPersonaID) == nil
    }

    /// Moves a folder by Move to Space or a drop on another space's symbol, with the folders and tabs inside it, last among the folders at the top of that space's list of its kind (`FolderTree.moveFolder(_:toSpace:)`). In a space of another Persona the folder and every folder inside it take new IDs, and each of its tabs is replaced by a new tab of that Persona, as a moved tab is (`replacingInPersona(_:_:folderIDs:)`). As for a moved tab, its tabs leave the split view of the space they leave, and `windowsFollow` decides what the windows that select one of them do (`moveTab(_:toSpace:windowsFollow:)`).
    public func moveFolder(_ id: UUID, toSpace spaceID: UUID, windowsFollow: Bool = true) {
        guard canMoveFolder(id, toSpace: spaceID) else { return }
        let personaID = self.personaID(ofSpace: spaceID)
        guard let source = folders.first(where: { $0.id == id }), self.personaID(ofSpace: source.spaceID) != personaID else {
            if windowsFollow { return carryFolder(id, toSpace: spaceID) }
            let carried = folderTree.tabs(inside: id)
            carried.forEach { leaveSplitView($0) }
            changeFolderTree { $0.moveFolder(id, toSpace: spaceID) }
            return finishMove(carried.map { (old: $0, new: $0) }, toSpace: spaceID, windowsFollow: false)
        }
        let carried = folderTree.tabs(inside: id)
        var folderIDs: [UUID: UUID] = [:]
        for folder in [id] + folderTree.descendants(of: id).map(\.id) { folderIDs[folder] = UUID() }
        carried.forEach { leaveSplitView($0) }
        changeFolderTree { $0.moveFolder(id, toSpace: spaceID) }
        folders = folders.map { folder in
            guard let newID = folderIDs[folder.id] else { return folder }
            var renumbered = folder
            renumbered.id = newID
            renumbered.parentID = folder.parentID.flatMap { folderIDs[$0] }
            return renumbered
        }
        finishMove(replacingInPersona(carried, personaID, folderIDs: folderIDs), toSpace: spaceID, windowsFollow: windowsFollow)
    }

    /// Move to Space ▸ New Space for a folder: makes a space in the Persona and moves the folder there as the menus do. Nothing is made for a folder that cannot move there.
    public func moveFolderToNewSpace(_ id: UUID, in personaID: Persona.ID) {
        guard let folder = folders.first(where: { $0.id == id }), !folder.isAgentFolder, persona(withID: personaID) != nil,
              spaceMoveRefusal(ofFolder: id, toPersona: personaID) == nil else { return }
        moveFolder(id, toSpace: makeSpace(in: personaID).id, windowsFollow: false)
    }

    /// The move of `moveFolder(_:toSpace:)` without its checks, which a folder that sync moves passed on the Mac that moved it.
    private func carryFolder(_ id: UUID, toSpace spaceID: UUID) {
        let carried = folderTree.tabs(inside: id)
        carried.forEach { leaveSplitView($0) }
        changeFolderTree { $0.moveFolder(id, toSpace: spaceID) }
        for window in windows where carried.contains(where: { $0.id == window.selectedTabID }) { window.currentSpaceID = spaceID }
    }

    public func toggleCollapsed(ofFolder id: UUID) {
        updateFolder(id) { $0.isCollapsed.toggle() }
    }

    /// Collapses the local outline and visible remote folders of one space, including hidden descendants.
    func collapseFolders(in spaceID: UUID) {
        if folders.contains(where: { $0.spaceID == spaceID && !$0.isCollapsed }) {
            folders = folders.map { folder in
                var folder = folder
                if folder.spaceID == spaceID { folder.isCollapsed = true }
                return folder
            }
        }
        if let space = spaces.first(where: { $0.id == spaceID }) {
            let remoteIDs = Set(remoteTabs(in: space).map(\.id))
            if !remoteIDs.isSubset(of: collapsedRemoteTabGroupIDs) { collapsedRemoteTabGroupIDs.formUnion(remoteIDs) }
        }
        for window in windows where window.currentSpaceID == spaceID { window.resetNumberShortcutScope() }
    }

    /// The folder menu's Color: one of the space tints, or `nil` for none.
    public func setTint(_ tint: SpaceTint?, ofFolder id: UUID) {
        updateFolder(id) { $0.tint = tint }
    }

    /// Expands every collapsed folder that holds the folder `id`, so that the folder's row shows.
    func expandFolders(holding id: UUID) {
        for ancestor in folderTree.ancestors(of: id) where ancestor.isCollapsed {
            updateFolder(ancestor.id) { $0.isCollapsed = false }
        }
    }

    /// Delete Folder: removes a folder and keeps what it holds. Its folders take its place in its parent, or at the top of its list, and its tabs go first among the tabs there.
    public func deleteFolder(_ id: UUID) {
        guard folders.contains(where: { $0.id == id }) else { return }
        changeFolderTree { $0.deleteFolder(id) }
        windows.forEach { $0.endRenamingFolder(id) }
    }

    /// Keep Tabs: the agent folder becomes an ordinary folder, and its tabs the user's, which `session.json` keeps and which record visits from then on.
    public func keepTabs(ofFolder id: UUID) {
        updateFolder(id) { $0.agentSessionID = nil }
    }

    /// Keep for one agent tab: it leaves its folder and becomes the user's, as when the user drags it out, so Arch no longer closes it. A private window's tab has no folder to leave.
    func keepTab(_ tab: Tab) {
        if tab.privateAgentOwnerID != nil { (agentMonitor as? BrowserAgentHost)?.keepPrivateTab(tab) } else { moveOutOfFolder(tab) }
    }

    /// Removes the agent folders whose last tab has closed or left them, by a drag, a pin, or a move to another folder or space. Each change that takes a tab out of a folder calls it.
    private func removeEmptyAgentFolders() {
        let empty = Self.emptyAgentFolderIDs(in: folders, tabs: tabs)
        guard !empty.isEmpty else { return }
        folders.removeAll { empty.contains($0.id) }
        for id in empty { windows.forEach { $0.endRenamingFolder(id) } }
    }

    /// Agent folders without a tab or a child folder.
    static func emptyAgentFolderIDs(in folders: [TabFolder], tabs: [Tab]) -> Set<UUID> {
        let held = Set(tabs.compactMap(\.folderID)).union(folders.compactMap(\.parentID))
        return Set(folders.filter { $0.isAgentFolder && !held.contains($0.id) }.map(\.id))
    }

    /// Appends a folder to a space's pinned or open list: at the top of the list, or last among the folders of `parentID`, a folder of that list in which `FolderTree.canAddFolder(inside:)` allows one.
    func makeFolder(in spaceID: UUID, pinned: Bool, inside parentID: UUID? = nil) -> TabFolder {
        var folder = TabFolder(spaceID: spaceID, name: localized("New Folder"), isPinned: pinned)
        folder.parentID = parentID
        folders.append(folder)
        return folder
    }

    /// Appends a folder made elsewhere, such as one that sync brings, which then follows its space's other folders in its list.
    func appendFolder(_ folder: TabFolder) {
        folders.append(folder)
    }

    /// Applies a change of the folder tree to the session's folders and tabs. Both are set, so that the session publishes a change even when only a tab's folder changed.
    func changeFolderTree(_ change: (inout FolderTree) -> Void) {
        // The tree's changes set the moved tabs' folders as they run.
        movingTabs {
            var tree = folderTree
            change(&tree)
            folders = tree.folders
            tabs = tree.tabs
        }
    }

    func updateFolder(_ id: UUID, _ change: (inout TabFolder) -> Void) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        change(&folders[index])
    }

    /// `id` while it names a folder in that space's pinned or open list, so that a saved or closed tab returns to its folder unless the folder has gone or moved.
    private func existingFolderID(_ id: UUID?, spaceID: UUID, pinned: Bool) -> UUID? {
        folders.first { $0.id == id && $0.spaceID == spaceID && $0.isPinned == pinned }?.id
    }

    // MARK: Agent tabs

    /// Where agent tabs ask about their navigations and file choosers and report what their rules did: `BrowserAgentHost` sets itself.
    weak var agentMonitor: (any AgentTabMonitor)? {
        didSet { allTabs.forEach { $0.agentMonitor = agentMonitor } }
    }

    /// The file choosers of agent tabs that wait for the agent's choose_files, by tab.
    private var agentFileChoosers: [UUID: [AgentFileChooser]] = [:]

    /// Rule P7, the seam in place of the agent tab's answer of no file: the chooser queues no panel among the tab's prompts, since no window shows the tab, and waits for the agent's choose_files, which the session's mode decides on (`AgentFileChooser`). A new document in the tab, a change of its engine, its close, and quitting end the chooser with no file, and so does a session without a monitor.
    /// `key` names the page that asks when it is not the tab's own: a popup's in Peek, whose choosers end with it.
    func chooseFiles(inAgentTab tab: Tab, owner: UUID, request: EngineFileChooserRequest, key: UUID? = nil, completion: @escaping ([URL]?) -> Void) {
        let tabID = key ?? tab.id
        let chooser = AgentFileChooser(request: request, asker: FileChooserPanel.asker(of: request), answer: { [weak self] files in
            // The chooser may have moved with a popup's page to a tab (`moveAgentFileChoosers`), so every list drops what ended.
            self?.agentFileChoosers = self?.agentFileChoosers.compactMapValues { waiting in
                let open = waiting.filter { !$0.hasEnded }
                return open.isEmpty ? nil : open
            } ?? [:]
            completion(files)
        })
        agentFileChoosers[tabID, default: []].append(chooser)
        guard let agentMonitor, !isQuitting else { return chooser.deny() }
        agentMonitor.agentTab(tab, owner: owner, choosesFiles: chooser)
    }

    /// The file choosers of a popup's page go with it to the tab that took it, as its prompts do.
    func moveAgentFileChoosers(from key: UUID, to tabID: UUID) {
        guard let moving = agentFileChoosers.removeValue(forKey: key) else { return }
        agentFileChoosers[tabID, default: []] += moving
    }

    /// Ends an agent tab's file choosers with no file: a panel that shows closes with Cancel, and a card that waits goes.
    private func endAgentFileChoosers(of tabID: UUID) {
        agentFileChoosers.removeValue(forKey: tabID)?.forEach { $0.end() }
    }

    /// Opens an agent's tab at `url` in the background, in `engine` or the default engine, in the agent folder of `owner`, which it makes named `folderName` among the open tabs of the space `spaceID` when there is none (docs/agents.md, In the browser ▸ Agent folders). It selects nothing and switches no window's space. Nil when no space has that ID.
    func openAgentTab(url: URL, engine: EngineKind?, owner: UUID, folderName: String, in spaceID: UUID, hidden: Bool = false) -> Tab? {
        let folder: TabFolder
        if let existing = folders.first(where: { $0.agentSessionID == owner && $0.spaceID == spaceID }) {
            folder = existing
        } else {
            guard spaces.contains(where: { $0.id == spaceID }) else { return nil }
            folder = TabFolder(spaceID: spaceID, name: folderName, isPinned: false, agentSessionID: owner)
            folders.append(folder)
        }
        guard let space = spaces.first(where: { $0.id == folder.spaceID }) else { return nil }
        let preferred = engine ?? defaultEngine
        let page = makeWebContents(url: url, engine: preferred, state: nil, in: space.resolvedPersonaID, agentTab: true)
        let tab = adopt(page, spaceID: space.id, personaID: space.resolvedPersonaID, pinned: false, select: false, folderID: folder.id, preferredEngine: preferred)
        tab.isHiddenAgentTab = hidden
        return tab
    }

    /// A page in an agent's tab opened `popup`, which joins the opener's agent folder, in the opener's engine, so the agent still reaches it. One whose first address the agent monitor refuses closes again; the engine is still in its callback, so that happens on the next turn of the run loop, while the popup's own navigation check refuses the address meanwhile.
    /// While the user sees the opener, a popup that the user's click or key opened (`isUserInitiated`) and that does not ask for the background shows too, so that a sign-in or a site's own window that the user must answer does not open out of sight: a new tab from a page a main window's pane shows becomes that window's selected tab, and a popup window, or anything that the agent panel's block or a small window's page opened, shows in a small window of its own over the opener (`showAgentTabInSmallWindow(_:growingFrom:snapshot:)`), which closes with the popup's page. Out of the user's sight it stays behind, as before, and so does one the page opened on its own, which takes neither the window nor the keys from the user.
    private func adoptAgentPopup(_ popup: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiated: Bool, opener: Tab, owner: UUID) {
        guard let folder = folders.first(where: { $0.id == opener.folderID && $0.agentSessionID == owner }), let spaceID = opener.spaceID else { return retire(popup, of: opener.personaID) }
        let opened = adopt(popup, spaceID: spaceID, personaID: opener.personaID, pinned: false, select: false, opener: opener.webContents, folderID: folder.id, preferredEngine: opener.preferredEngine)
        if let url = popup.url ?? targetURL, agentMonitor?.agentTab(opener, owner: owner, mayLoad: url, kind: .popup) == false {
            DispatchQueue.main.async { [weak self, weak opened] in
                if let self, let opened, opened.agentOwnerID == owner { self.closeAgentTab(opened, reason: .page) }
            }
            return
        }
        agentMonitor?.agentTab(opener, owner: owner, didReport: .opened(tab: opened.id))
        guard isUserInitiated, let window = window(showing: opener) else { return }
        if disposition == .newBackgroundTab {
            opened.isUnread = true
            return
        }
        if disposition != .newPopup, window.kind == .main, window.shows(opener), !window.showsInAgentPanel(opener) {
            window.selectTab(opened.id)
            window.focusPage()
        } else {
            showAgentTabInSmallWindow(opened)
        }
    }

    // MARK: Browser import

    /// Adds what a profile of another browser brings to `destination`, leaving out what is there already (see `SidebarImport.Plan`): the Persona when it is new, the spaces, pinned folders, tab groups' folders, and favorites, the pinned tabs, each saved at its imported address (bookmark rule 2), and the open tabs, all in the default engine without their pages until the user opens them, as restored tabs wait. `record` then holds what the row brought in place of the profile's earlier entry, and no longer the IDs of items that are gone; the caller writes it once every row is in. Returns what the row added.
    public func addImport(_ row: SidebarImport, to destination: SidebarImport.Destination, record: inout SidebarImport.Record) -> SidebarImport.Counts {
        let plan = SidebarImport.Plan(row, to: destination, entry: record.entry(for: row.profile), in: importSidebar)
        if let persona = plan.newPersona {
            add(persona, spaces: plan.spaces)
        } else {
            plan.spaces.forEach(insert)
        }
        folders += plan.folders
        addFavorites(plan.favorites, in: plan.personaID)
        let engine = defaultEngine
        let importedTabs = plan.pinnedTabs.map { pinned in
            let page = UnloadedWebContents(url: pinned.url, title: pinned.title, engine: engine, state: nil)
            let tab = makeTab(page, id: pinned.id, spaceID: spaceID(pinned.spaceID, orPreferredIn: plan.personaID), personaID: plan.personaID, pinned: true)
            tab.takeImport(pinned)
            return tab
        }
        let openedTabs = plan.openTabs.map { open in
            let page = UnloadedWebContents(url: open.url, title: open.title, engine: engine, state: nil)
            let tab = makeTab(page, id: open.id, spaceID: spaceID(open.spaceID, orPreferredIn: plan.personaID), personaID: plan.personaID, pinned: false)
            tab.folderID = open.folderID
            return tab
        }
        appendJoiningPins(importedTabs + openedTabs)
        record.update(plan.entry)
        record.removeGoneItems(in: importSidebar)
        return plan.counts
    }

    /// Appends pinned tabs that join at their saved pages, from browser import or sidebar sync, and the open tabs that browser import brings. The hooks post no new tab for them: the event source passes over restored tabs as they join, which `tabs` reports before it changes. Their first load is then the user's, as a closed pinned tab's is: a visit, and a file downloads.
    private func appendJoiningPins(_ joining: [Tab]) {
        guard !joining.isEmpty else { return }
        joining.forEach { $0.isRestored = true }
        tabs.append(contentsOf: joining)
        joining.forEach { $0.isRestored = false }
    }

    /// Adds imported cookies to the Persona's store in its default engine, which its cookie copies carry to its other engine: those whose name, domain, and path the store lacks, so that a sign-in the Persona has stays. Completes with how many it added, 0 when no engine starts for the Persona.
    public func importCookies(_ cookies: [EngineCookie], into personaID: Persona.ID, completion: @escaping (Int) -> Void) {
        guard !cookies.isEmpty, persona(withID: personaID) != nil, let runtime = runtime(for: defaultEngine, in: personaID) else { return completion(0) }
        runtime.browser.allCookies { [weak self] held in
            guard self?.personaEngines[personaID]?.runtimes[runtime.kind] === runtime else { return completion(0) }
            let heldKeys = Set(held.map(CookieSync.CookieKey.init))
            var added: Set<CookieSync.CookieKey> = []
            let adding = cookies.filter { added.insert(CookieSync.CookieKey($0)).inserted && !heldKeys.contains(CookieSync.CookieKey($0)) }
            guard !adding.isEmpty else { return completion(0) }
            runtime.browser.setCookies(adding) {
                guard let engines = self?.personaEngines[personaID], engines.runtimes[runtime.kind] === runtime else { return completion(0) }
                engines.cookieSync.scheduleCopy(from: runtime.kind)
                completion(adding.count)
            }
        }
    }

    /// Adds imported answers to websites' permission requests to the Persona: each origin's answer for a type the Persona has not answered. Returns how many it saved, and whether any could not be saved.
    public func importPermissionAnswers(_ answers: [(origin: String, type: EnginePermissionType, decision: SitePermissionStore.Decision)], into personaID: Persona.ID) -> (added: Int, failed: Bool) {
        guard !answers.isEmpty else { return (0, false) }
        // An answer that an earlier import could not save counts as answered below.
        var added = 0, failed = !sitePermissions.retrySave()
        for answer in answers where SitePermissionStore.remembers(answer.type) && sitePermissions.decision(for: answer.type, origin: answer.origin, in: personaID) == nil {
            if sitePermissions.set(answer.decision, for: [answer.type], origin: answer.origin, in: personaID) { added += 1 } else { failed = true }
        }
        return (added, failed)
    }

    /// Remembers imported zoom factors for the hosts that have none, as zooming a page there would, and applies them to open tabs. Returns how many it added.
    public func importZoomFactors(_ imported: [String: Double]) -> Int {
        let defaults = userDefaults
        var factors = defaults.dictionary(forKey: Self.zoomFactorsKey) as? [String: Double] ?? [:]
        var added = 0
        for (host, factor) in imported where factors[host] == nil && abs(factor - 1) >= 0.001 && factor > 0 {
            factors[host] = factor
            added += 1
        }
        guard added > 0 else { return 0 }
        defaults.set(factors, forKey: Self.zoomFactorsKey)
        allTabs.forEach(applyZoom)
        return added
    }

    /// The sidebar as the browser import's plan resolves a row against it.
    private var importSidebar: SidebarImport.Sidebar {
        SidebarImport.Sidebar(personas: personas, spaces: spaces, folders: folders, favorites: favorites, tabs: tabs.compactMap(SidebarImport.Sidebar.TabState.init))
    }

    // MARK: Split view

    /// The most tabs a split view shows side by side.
    static let maximumPanes = 4
    /// Each space's split view: two to four of its tabs that share the page area, left to right. The page area shows a space's split view while one of its tabs is selected, and the selected tab is the focused pane.
    @Published private(set) var splitTabIDs: [UUID: [UUID]] = [:] {
        didSet {
            // The panes on screen change with the split views, and the prompt cards that show change with them. A pane that joins a window's split view while another window shows its tab stays with that window.
            windows.forEach { $0.updateShownTabs() }
        }
    }

    /// Makes `tabIDs` the space's split view, in place of an earlier one.
    func setSplitView(_ tabIDs: [UUID], ofSpace spaceID: UUID) {
        splitTabIDs[spaceID] = tabIDs
    }

    /// Removes `tab` from its space's split view, which ends once fewer than two tabs remain. Returns the pane that takes its place: the one after it, or the one before for the last pane.
    @discardableResult
    func leaveSplitView(_ tab: Tab) -> UUID? {
        guard let spaceID = tab.spaceID, var ids = splitTabIDs[spaceID], let index = ids.firstIndex(of: tab.id) else { return nil }
        ids.remove(at: index)
        splitTabIDs[spaceID] = ids.count >= 2 ? ids : nil
        return ids.indices.contains(index) ? ids[index] : ids.last
    }

    /// The split views for `session.json`, in the order of their spaces, each as indexes into `saved`, the tabs it keeps.
    private func splitViewRecords(among saved: [Tab]) -> [[Int]] {
        spaces.compactMap { splitTabIDs[$0.id] }.map { ids in ids.compactMap { id in saved.firstIndex { $0.id == id } } }
    }

    /// Rebuilds the split views `session.json` recorded from the tabs that reopened, keyed by their records' indexes. A split view returns while two to four of its tabs reopened in one space.
    private func restoreSplitViews(_ records: [[Int]], from restored: [Int: Tab]) {
        for record in records {
            let panes = record.compactMap { restored[$0] }
            guard let spaceID = panes.first?.spaceID, (2...Self.maximumPanes).contains(panes.count), splitTabIDs[spaceID] == nil,
                  panes.allSatisfy({ $0.spaceID == spaceID }), Set(panes.map(\.id)).count == panes.count else { continue }
            splitTabIDs[spaceID] = panes.map(\.id)
        }
    }

    // MARK: Persistence

    /// Reopens the saved tabs and their split views. A tab gets its page as a window first shows it (`loadPage(of:)`), so launching starts no page for a tab that no window shows; until then its stand-in keeps the record's address, title, engine, and page state, which saving writes back unchanged.
    private func restoreTabs(_ snapshot: SessionSnapshot) {
        // Archive stale unpinned records before they have web contents.
        let cutoff = Self.archiveCutoff(now: Date(), in: userDefaults)
        // The reopened tabs by their records' indexes, which the split views refer to.
        var restored: [Int: Tab] = [:]
        for (index, record) in snapshot.tabs.enumerated() where spaces.contains(where: { $0.id == record.spaceID }) {
            if !record.isPinned, let cutoff, let last = record.lastActivatedAt, last < cutoff {
                addToClosedList(record)
                closeLog.record(TabCloseLogEntry(archived: record))
                continue
            }
            let personaID = personaID(ofSpace: record.spaceID)
            let page: UnloadedWebContents
            if record.isPinned, let target = record.pendingSyncEngine, target != record.engine {
                page = UnloadedWebContents(url: record.url, title: record.title, engine: target, state: nil)
            } else {
                page = UnloadedWebContents(record: record, defaultEngine: defaultEngine)
            }
            page.loadSiteIcon(stored: record.url.flatMap { siteIcons.icon(for: $0, in: personaID) })
            let tab = adopt(page, id: record.id ?? UUID(), spaceID: record.spaceID, personaID: personaID, pinned: record.isPinned, select: false)
            tab.restore(record, folderID: existingFolderID(record.folderID, spaceID: record.spaceID, pinned: record.isPinned))
            restored[index] = tab
        }
        restoreSplitViews(snapshot.splitViews ?? [], from: restored)
    }

    /// Keeps the favorites' tabs from the last session until their favorites open them. The tabs that saved windows selected open now, so that those windows show the pages they showed.
    private func restoreFavoriteTabs(_ snapshot: SessionSnapshot) {
        let selectedIDs = Set((snapshot.windows ?? []).compactMap(\.selectedTabID))
        for record in snapshot.favoriteTabs ?? [] where favorites.contains(where: { $0.id == record.favoriteID }) {
            savedFavoriteTabs[record.favoriteID] = record
        }
        for favorite in favorites {
            guard let id = savedFavoriteTabs[favorite.id]?.id, selectedIDs.contains(id) else { continue }
            _ = openTab(for: favorite)
        }
    }

    /// Observes published browser and window state and schedules a session save after changes.
    private func observeChanges() {
        // Opening, closing, and bringing a window forward change the windows the file keeps and their order. The window controllers save frame changes themselves.
        let windowChanges = $windows.map { windows in
            Publishers.MergeMany(windows.map { Publishers.Merge3($0.$currentSpaceID.map { _ in () }, $0.$selectedTabID.map { _ in () }, $0.$isSidebarVisible.map { _ in () }) })
        }.switchToLatest()
        Publishers.Merge4($tabs.map { _ in () }, $spaces.map { _ in () }, $favorites.map { _ in () }, windowChanges)
            .merge(with: $personas.map { _ in () }, $closedTabs.map { _ in () })
            .merge(with: $favoriteTabs.map { _ in () }, $savedFavoriteTabs.map { _ in () }, $folders.map { _ in () }, $splitTabIDs.map { _ in () })
            .dropFirst()
            .sink { [weak self] in self?.scheduleSave() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: HistoryStore.didChange, object: history)
            .filter { $0.userInfo?["removal"] as? Bool == true }
            .sink { [weak self] in self?.pruneSiteIcons(of: $0.userInfo?["persona"] as? UUID) }
            .store(in: &cancellables)
    }

    /// After history loses pages, each affected Persona, or every one for nil, keeps only the icons of hosts that its remaining history, tabs, pinned tabs' saved pages, and favorites still name.
    private func pruneSiteIcons(of persona: UUID?) {
        for id in persona.map({ [$0] }) ?? personas.map(\.id) {
            history.entries(since: .distantPast, in: id) { [weak self] entries in
                guard let self else { return }
                var urls = entries.map(\.url)
                for tab in self.allTabs where tab.personaID == id { urls += [tab.url, tab.savedPage?.url].compactMap { $0 } }
                urls += self.favorites.filter { $0.resolvedPersonaID == id }.map(\.url)
                self.siteIcons.prune(persona: id, keeping: Set(urls.compactMap(SiteIconStore.host)))
            }
        }
    }

    /// Saves the session once changes stop for half a second. The window controllers call it for frame changes, which no published value reports.
    func scheduleSave() {
        store.scheduleSave { [weak self] in self?.snapshot() }
    }

    /// The syncable sidebar of this session, for the first sync or when enabling sync.
    public var sidebarSyncState: SidebarSyncState { SidebarSyncState(snapshot: snapshot().withoutAgentOnlyPersona(agentOnlyPersonaID), defaultEngine: defaultEngine, siteRules: siteRules.rules, canSyncSiteRules: !siteRules.isReadOnly) }

    /// Observes successful saves on the main queue in file order. With no observer, saving does
    /// not construct the projection. Replacing the observer drops its outstanding callbacks.
    public var onSidebarSyncSave: ((SidebarSyncState) -> Void)? {
        didSet { observeSyncSaves() }
    }

    public var openTabsSyncState: [OpenTabsSpace] { OpenTabsSpace.project(snapshot().withoutAgentOnlyPersona(agentOnlyPersonaID), defaultEngine: defaultEngine) }

    /// Captures only the open-tab fields after the same successful write as the sidebar observer.
    public var onOpenTabsSyncSave: (([OpenTabsSpace]) -> Void)? {
        didSet { observeSyncSaves() }
    }

    private func observeSyncSaves() {
        let sidebar = onSidebarSyncSave, openTabs = onOpenTabsSyncSave
        guard sidebar != nil || openTabs != nil else { store.didWrite = nil; return }
        store.didWrite = { [weak self] captured in
            guard let self else { return }
            // The Agents Persona stays on this Mac.
            let snapshot = captured.withoutAgentOnlyPersona(self.agentOnlyPersonaID)
            // Rules save separately and may be newer than this captured session.
            // Wait for the next save when their new destination is not in this capture.
            let ready = !self.siteRules.isReadOnly && self.siteRules.rules.allSatisfy { rule in
                (snapshot.personas ?? []).contains { $0.id == rule.personaID }
                    && (!self.spaces.contains { $0.id == rule.spaceID } || snapshot.spaces.contains { $0.id == rule.spaceID })
            }
            sidebar?(SidebarSyncState(snapshot: snapshot, defaultEngine: self.defaultEngine, siteRules: self.siteRules.rules, canSyncSiteRules: ready))
            if self.showRemoteTabs {
                openTabs?(OpenTabsSpace.project(snapshot, defaultEngine: self.defaultEngine))
            }
        }
    }

    /// Writes the current browser snapshot immediately and returns the save result.
    @discardableResult
    public func saveNow() -> Result<Void, Error> {
        if let siteRuleSyncError { return .failure(siteRuleSyncError) }
        return store.saveNow(snapshot())
    }

    /// Clear the recovery marker only after the full fetch and its mirror checkpoint have been
    /// saved. If this final write fails, the next launch safely repeats the fetch.
    public func finishSidebarSyncRecovery() {
        guard needsFullSidebarSync else { return }
        needsFullSidebarSync = false
        if case .failure = saveNow() { needsFullSidebarSync = true }
    }

    /// Writes the session again now that the quit is going ahead, and flushes each Persona's cookie record.
    public func finishWritesAtQuit() {
        // A failure is logged, and the previous file stays.
        saveNow()
        personaEngines.values.forEach { $0.cookieSync.saveAtQuit() }
        CookieSync.finishWrites()
    }

    /// The session as `session.json` keeps it, without agent folders and their tabs, which are gone after quit unless the user kept them. The windows are the open main windows, front to back, or the last main window while none is open, so that the next launch opens them. The front one's space and selection also go where older builds read them. Small windows are not kept: their tabs are saved as open tabs of their spaces (open decision 4). The tabs windows show are recorded as active now, as the archive timer counts them, so that the next launch does not archive a tab that was in view until the app quit.
    private func snapshot() -> SessionSnapshot {
        let mainWindows = windows.filter { $0.kind == .main && !$0.isPrivate }
        let windowRecords = mainWindows.isEmpty ? windowsToReopen : mainWindows.map(\.record)
        let now = Date()
        let shownIDs = Set(windows.flatMap(\.paneTabs).map(\.id))
        let kept = SessionSnapshot.keptSidebar(tabs: tabs.filter { !$0.isPrivate }, folders: folders)
        let front = windowRecords[0]
        return SessionSnapshot(version: SessionSnapshot.currentVersion, needsFullSidebarSync: needsFullSidebarSync ? true : nil, personas: personas, removedPersonaIDs: personaDataRemoval.pendingIDs, spaces: spaces, currentSpaceID: front.currentSpaceID, favorites: favorites,
                               tabs: kept.tabs.map { SessionSnapshot.TabRecord($0, spaceID: $0.spaceID ?? front.currentSpaceID, lastActivatedAt: shownIDs.contains($0.id) || $0.hasActivityToPreserve ? now : $0.lastActivatedAt) },
                               folders: kept.folders, selectedTabIndex: kept.tabs.firstIndex { $0.id == front.selectedTabID }, closedTabs: closedTabs,
                               splitViews: splitViewRecords(among: kept.tabs), favoriteTabs: favoriteTabRecords, selectedFavoriteID: favoriteTabs.first { $0.value.id == front.selectedTabID }?.key, windows: windowRecords)
    }

    /// The favorites' open tabs and the saved ones not opened since launch, in favorite order.
    private var favoriteTabRecords: [SessionSnapshot.FavoriteTabRecord] {
        favorites.compactMap { favorite in
            guard let tab = favoriteTabs[favorite.id] else { return savedFavoriteTabs[favorite.id] }
            return SessionSnapshot.FavoriteTabRecord(id: tab.id, favoriteID: favorite.id, url: tab.url, engine: tab.preferredEngine, state: tab.restorableStateForPreferredEngine)
        }
    }
}

// MARK: Incoming sidebar sync

extension BrowserSession {
    /// Applies both sides of the first-sync plan before saving. Only IDs captured as syncable
    /// can be replaced; an open tab or a private/agent folder cannot be claimed by a remote match.
    /// An ID listed twice, in `state` or in this session, counts by its first copy.
    public func applyFirstSidebarSync(_ state: SidebarSyncState, replacements: SidebarSyncReplacements) {
        let state = state.withFirstCopies
        let before = sidebarSyncState
        let selections = windows.compactMap { window in window.selectedTabID.flatMap { replacements.tabs[$0] }.map { (window, $0) } }
        applySidebarSync(state, deletions: SidebarSyncDeletions())
        guard siteRuleSyncError == nil else { return }
        let oldSpaceOwners = Dictionary(before.spaces.map { ($0.id, $0.resolvedPersonaID) }, uniquingKeysWith: { first, _ in first })
        let newSpaceOwners = Dictionary(state.spaces.map { ($0.id, $0.resolvedPersonaID) }, uniquingKeysWith: { first, _ in first })
        var changedSpaces: [UUID: UUID] = [:]
        for (old, new) in replacements.spaces {
            guard old != new, let owner = oldSpaceOwners[old], newSpaceOwners[new] == owner,
                  spaces.contains(where: { $0.id == new && $0.resolvedPersonaID == owner }) else { continue }
            for tab in tabs where tab.spaceID == old { tab.spaceID = new }
            for index in folders.indices where folders[index].spaceID == old { folders[index].spaceID = new }
            if let panes = splitTabIDs.removeValue(forKey: old), splitTabIDs[new] == nil { splitTabIDs[new] = panes }
            for window in windows where window.currentSpaceID == old { window.currentSpaceID = new }
            for index in windowsToReopen.indices where windowsToReopen[index].currentSpaceID == old { windowsToReopen[index].currentSpaceID = new }
            for (id, source) in movedFavoriteSources where source.spaceID == old {
                movedFavoriteSources[id]?.spaceID = new
            }
            agentNetwork.scheduleRefresh()
            changedSpaces[old] = new
        }
        let oldFolders = Dictionary(before.folders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (old, new) in replacements.folders {
            guard old != new, let source = oldFolders[old], let target = state.folders.first(where: { $0.id == new }),
                  target.personaID == source.personaID, folders.contains(where: { $0.id == new && !$0.isAgentFolder }),
                  // A server folder that this Mac keeps inside the local one would become its own parent.
                  !folderTree.ancestors(of: new).contains(where: { $0.id == old }) else { continue }
            for index in folders.indices where folders[index].parentID == old { folders[index].parentID = new }
            for tab in tabs where tab.folderID == old { tab.folderID = new }
            folders.removeAll { $0.id == old }
        }
        for (old, new) in replacements.favorites {
            guard old != new, let source = before.favorites.first(where: { $0.id == old }),
                  favorites.contains(where: { $0.id == new && $0.resolvedPersonaID == source.resolvedPersonaID }) else { continue }
            transferringFavoriteTab = favoriteTabs[old]
            defer { transferringFavoriteTab = nil }
            if let tab = favoriteTabs.removeValue(forKey: old) {
                favoriteTabs[new] = tab
                movedFavoriteSources[new] = movedFavoriteSources.removeValue(forKey: old)
            }
            if var saved = savedFavoriteTabs.removeValue(forKey: old) { saved.favoriteID = new; savedFavoriteTabs[new] = saved }
            favorites.removeAll { $0.id == old }
        }
        let oldPins = Set(before.pinnedTabs.map(\.id))
        var replacedTabs: [UUID: UUID] = [:]
        for (old, new) in replacements.tabs {
            guard old != new, oldPins.contains(old), let local = tabs.first(where: { $0.id == old }),
                  let remote = tabs.first(where: { $0.id == new && $0.isPinned && $0.agentOwnerID == nil }),
                  remote.personaID == local.personaID else { continue }
            replacedTabs[old] = new
        }
        for (space, panes) in splitTabIDs {
            var seen = Set<UUID>()
            let ids = panes.map { replacedTabs[$0] ?? $0 }.filter { seen.insert($0).inserted }
            if ids != panes { splitTabIDs[space] = ids.count > 1 ? ids : nil }
        }
        for index in windowsToReopen.indices {
            if let id = windowsToReopen[index].selectedTabID, let target = replacedTabs[id] { windowsToReopen[index].selectedTabID = target }
        }
        // A loaded local pin's page, with its history and typed input, moves to the server's tab before a window selects that tab, so the server's saved page never loads in its place. The local tab closes on a stand-in.
        for (old, new) in replacedTabs {
            guard let local = tabs.first(where: { $0.id == old }), local.isLoaded, let remote = tabs.first(where: { $0.id == new }) else { continue }
            let page = local.webContents
            let synced = remote.preferredEngine
            // The page's passkey and federated sign-in requests end with their cards, which belong to the tab that closes.
            prompts.dismiss(tabID: local.id) { $0 == .passkey || $0 == .federatedSignIn }
            local.replaceWebContents(with: UnloadedWebContents(url: local.savedPage?.url, title: local.title, engine: local.engineKind, state: nil))
            replaceWebContents(of: remote, with: page)
            remote.webContentsDidChangeTitle(page)
            remote.webContentsDidChangeFavicon(page)
            remote.pendingSyncEngine = synced == page.engineKind ? nil : synced
        }
        for (window, target) in selections where window.selectedTabID.flatMap({ replacedTabs[$0] }) == target { window.selectTab(target) }
        for tab in tabs where replacedTabs[tab.id] != nil { _ = removeTab(tab, closedRecord: nil, reason: .sync) }
        spaces.removeAll { changedSpaces[$0.id] != nil }
        let joinedRules = siteRules.rules.filter { replacements.siteRules[$0.id] == nil }.map { rule in
            var rule = rule
            if let space = changedSpaces[rule.spaceID] { rule.spaceID = space }
            return rule
        }
        saveSyncedSiteRules(joinedRules)
        // Matched favorites temporarily existed under both IDs. Repair the original winning layout against the final set.
        for persona in state.personas {
            let rows = persona.favoriteRows ?? before.personas.first { $0.id == persona.id }?.favoriteRows ?? []
            setFavoriteRows(rows, in: persona.id)
        }
    }

    private func saveSyncedSiteRules(_ rules: [SiteRule]) {
        guard !siteRules.isReadOnly else { return }
        do {
            try siteRules.replaceFromSync(rules)
            siteRuleSyncError = nil
        } catch {
            // A failed rule write must not advance the sync mirror's checkpoint.
            siteRuleSyncError = error
        }
    }

    /// Applies a complete, repaired sidebar and its explicit tombstones. Items kept on this Mac
    /// retain their slots among the synced rows. A replay makes no additional closed records.
    /// An ID that `state` lists twice applies once, as its first copy, so no pass adds it twice.
    public func applySidebarSync(_ state: SidebarSyncState, deletions: SidebarSyncDeletions) {
        let state = state.withFirstCopies
        let current = sidebarSyncState
        yieldIDs(to: state, current: current)
        guard state != current || siteRuleSyncError != nil || !deletions.personas.isDisjoint(with: personas.map(\.id))
                || !deletions.spaces.isDisjoint(with: current.spaces.map(\.id))
                || !deletions.folders.isDisjoint(with: current.folders.map(\.id))
                || !deletions.favorites.isDisjoint(with: current.favorites.map(\.id))
                || !deletions.tabs.isDisjoint(with: current.pinnedTabs.map(\.id))
                || !deletions.siteRules.isDisjoint(with: current.siteRules.map(\.id)) else { return }
        let eligibleFolders = Set(current.folders.map(\.id))
        let eligibleTabs = Set(current.pinnedTabs.map(\.id))
        for persona in state.personas {
            if let existing = self.persona(withID: persona.id) {
                if existing.name != persona.name { renamePersona(persona.id, to: persona.name) }
            } else { personas.append(persona) }
        }
        for space in state.spaces where persona(withID: space.resolvedPersonaID) != nil {
            if let existing = spaces.first(where: { $0.id == space.id }) {
                guard existing.resolvedPersonaID == space.resolvedPersonaID else { continue }
                if existing != space { updateSpace(space.id) { $0 = space } }
            } else { insert(space) }
        }
        for id in deletions.personas.sorted(by: { $0.uuidString < $1.uuidString }) { deletePersona(id) }
        for tab in tabs where eligibleTabs.contains(tab.id) && deletions.tabs.contains(tab.id) {
            if perform(.close(remember: true), on: tab, reason: .sync) { undoableCloseCount += 1 }
        }
        for favorite in favorites where deletions.favorites.contains(favorite.id) {
            if let tab = favoriteTabs[favorite.id] { _ = removeTab(tab, closedRecord: nil, reason: .sync) }
            savedFavoriteTabs[favorite.id] = nil
            favorites.removeAll { $0.id == favorite.id }
        }
        for folder in folders.reversed() where eligibleFolders.contains(folder.id) && deletions.folders.contains(folder.id) {
            deleteFolder(folder.id)
        }
        for space in spaces.reversed() where deletions.spaces.contains(space.id) { deleteSpace(space.id) }

        var appliedFolders = Set<UUID>()
        for incoming in state.folders {
            guard spaces.contains(where: { $0.id == incoming.spaceID && $0.resolvedPersonaID == incoming.personaID }),
                  incoming.parentID.map(appliedFolders.contains) ?? true else { continue }
            if let old = folders.first(where: { $0.id == incoming.id }) {
                guard eligibleFolders.contains(old.id), spaces.first(where: { $0.id == old.spaceID })?.resolvedPersonaID == incoming.personaID else { continue }
                // A folder that moves to another space takes along what it holds that does not sync, as a drop on the space's symbol does. A synced folder inside it that stays behind moves back when its own record comes.
                if old.spaceID != incoming.spaceID { carryFolder(old.id, toSpace: incoming.spaceID) }
                guard let moved = folders.first(where: { $0.id == incoming.id }) else { continue }
                var updated = moved
                updated.name = incoming.name
                updated.parentID = incoming.parentID
                updated.tint = incoming.tint
                if moved != updated { updateFolder(moved.id) { $0 = updated } }
            } else {
                appendFolder(TabFolder(id: incoming.id, spaceID: incoming.spaceID, name: incoming.name, isPinned: true,
                                       parentID: incoming.parentID, tint: incoming.tint))
            }
            appliedFolders.insert(incoming.id)
        }
        var appliedFavorites = Set<UUID>()
        for favorite in state.favorites where persona(withID: favorite.resolvedPersonaID) != nil {
            if let index = favorites.firstIndex(where: { $0.id == favorite.id }) {
                guard favorites[index].resolvedPersonaID == favorite.resolvedPersonaID else { continue }
                if favorites[index] != favorite { favorites[index] = favorite }
            } else { favorites.append(favorite) }
            appliedFavorites.insert(favorite.id)
        }
        var appliedTabs = Set<UUID>()
        var addedTabs: [Tab] = []
        // The sidebar's rows follow the session, which a tab's own placement does not publish.
        var publishedPlacement = false
        defer { if publishedPlacement { agentNetwork.scheduleRefresh() } }
        for incoming in state.pinnedTabs {
            guard spaces.contains(where: { $0.id == incoming.spaceID && $0.resolvedPersonaID == incoming.personaID }),
                  incoming.folderID.map(appliedFolders.contains) ?? true else { continue }
            let tab: Tab
            if let old = allTabs.first(where: { $0.id == incoming.id }) {
                guard eligibleTabs.contains(old.id), old.personaID == incoming.personaID else { continue }
                tab = old
                if !publishedPlacement, tab.spaceID != incoming.spaceID || tab.folderID != incoming.folderID {
                    objectWillChange.send()
                    publishedPlacement = true
                }
            } else {
                // A pin from another Mac joins as browser import's pins do, after the loop (`appendJoiningPins`).
                let page = UnloadedWebContents(url: incoming.savedPage?.url, title: incoming.savedPage?.title ?? "", engine: incoming.engine, state: nil)
                tab = makeTab(page, id: incoming.id, spaceID: incoming.spaceID, personaID: incoming.personaID, pinned: true)
                tab.savedPage = incoming.savedPage
                page.loadSiteIcon()
                addedTabs.append(tab)
            }
            if tab.spaceID != incoming.spaceID {
                _ = leaveSplitView(tab)
                tab.spaceID = incoming.spaceID
                for window in windows where window.selectedTabID == tab.id { window.currentSpaceID = incoming.spaceID }
            }
            if tab.folderID != incoming.folderID { tab.folderID = incoming.folderID }
            if tab.customTitle != incoming.customTitle { tab.customTitle = incoming.customTitle }
            let changedAddress = tab.savedPage?.url != incoming.savedPage?.url
            let changedTitle = tab.savedPage?.title != incoming.savedPage?.title
            if changedAddress || changedTitle { tab.savedPage = incoming.savedPage }
            if let current = tab.webContents as? UnloadedWebContents {
                if changedAddress || tab.engineKind != incoming.engine {
                    let page = UnloadedWebContents(url: incoming.savedPage?.url, title: incoming.savedPage?.title ?? "", engine: incoming.engine,
                                                   state: nil, isAudioMuted: current.isAudioMuted)
                    tab.replaceWebContents(with: page)
                    page.loadSiteIcon()
                } else if changedTitle, current.url == incoming.savedPage?.url {
                    current.updateTitle(incoming.savedPage?.title ?? "")
                }
            }
            if tab.engineKind == incoming.engine { tab.preferredEngine = incoming.engine }
            tab.pendingSyncEngine = tab.preferredEngine == incoming.engine ? nil : incoming.engine
            appliedTabs.insert(tab.id)
        }
        appendJoiningPins(addedTabs)
        if let reordered = Self.orderedSynced(personas, by: state.personas.map(\.id)) { personas = reordered }
        if let reordered = Self.orderedSynced(spaces, by: state.spaces.map(\.id)) { spaces = reordered }
        if let reordered = Self.orderedSynced(folders, by: state.folders.map(\.id).filter(appliedFolders.contains)) { folders = reordered }
        if let reordered = Self.orderedSynced(favorites, by: state.favorites.map(\.id).filter(appliedFavorites.contains)) { favorites = reordered }
        if let reordered = Self.orderedSynced(tabs, by: state.pinnedTabs.map(\.id).filter(appliedTabs.contains)) { tabs = reordered }
        var rules = siteRules.rules.filter { !deletions.siteRules.contains($0.id) && !deletions.personas.contains($0.personaID) }
        for incoming in state.siteRules where !deletions.siteRules.contains(incoming.id) && !deletions.personas.contains(incoming.personaID) {
            if let index = rules.firstIndex(where: { $0.id == incoming.id }) { rules[index] = incoming }
            else { rules.append(incoming) }
        }
        saveSyncedSiteRules(rules)
        // Normalize only after all favorite additions and deletions. An older sender has no layout to replace ours with.
        let incomingRows = Dictionary(uniqueKeysWithValues: state.personas.compactMap { persona in persona.favoriteRows.map { (persona.id, $0) } })
        for persona in personas {
            setFavoriteRows(incomingRows[persona.id] ?? favoriteRows(in: persona.id), in: persona.id)
        }
        applyPendingSyncEngines()
    }

    /// An open tab or open folder of this Mac whose ID an incoming pinned tab or pinned folder carries, as when this Mac's data came from the Mac that pinned it, is another item, which never syncs: it takes a new ID and keeps its page, place, contents, and selection, so the pin joins beside it and no comparison takes the pin for one deleted here (`docs/sync.md`, Mapping the session store to records ▸ IDs listed twice). Agent tabs and folders, which `session.json` never keeps, are left alone.
    private func yieldIDs(to state: SidebarSyncState, current: SidebarSyncState) {
        let pinIDs = Set(state.pinnedTabs.map(\.id)).subtracting(current.pinnedTabs.map(\.id))
        for old in allTabs where pinIDs.contains(old.id) && !old.isPrivate && !old.isPinned && old.agentOwnerID == nil {
            let page = old.webContents
            // The page's passkey and federated sign-in requests end with their cards, which belong to the tab that stays behind.
            prompts.dismiss(tabID: old.id) { $0 == .passkey || $0 == .federatedSignIn }
            old.replaceWebContents(with: UnloadedWebContents(url: old.url, title: old.title, engine: old.engineKind, state: nil))
            let copy = makeTab(page, id: UUID(), spaceID: old.spaceID, personaID: old.personaID, pinned: false)
            copy.webContentsDidChangeFavicon(page)
            copy.folderID = old.folderID
            copy.customTitle = old.customTitle
            copy.suggestedTitle = old.suggestedTitle
            copy.preferredEngine = old.preferredEngine
            copy.lastActivatedAt = old.lastActivatedAt
            copy.isInSmallWindow = old.isInSmallWindow
            for (space, panes) in splitTabIDs where panes.contains(old.id) { splitTabIDs[space] = panes.map { $0 == old.id ? copy.id : $0 } }
            for index in windowsToReopen.indices where windowsToReopen[index].selectedTabID == old.id { windowsToReopen[index].selectedTabID = copy.id }
            let showing = windows.filter { $0.selectedTabID == old.id }
            if let favorite = favoriteTabs.first(where: { $0.value === old })?.key {
                favoriteTabs[favorite] = copy
                showing.forEach { $0.selectTab(copy.id) }
                // The old tab goes without `removeTab`, so its popups close here, as they do with a tab that closes, and its waiting downloads go with its page to the copy.
                closePopups(ofTab: old.id)
                carryPageDownloads(from: old, to: copy)
                prompts.dismiss(tabID: old.id)
                tabObservers[old.id] = nil
                retire(old.webContents, of: old.personaID)
            } else if let index = tabs.firstIndex(where: { $0 === old }) {
                // It joins as a restored tab does, so the hooks post no new tab for it.
                copy.isRestored = true
                tabs.insert(copy, at: index)
                copy.isRestored = false
                showing.forEach { $0.selectTab(copy.id) }
                // Its waiting downloads go with its page to the copy, after its popups close with it.
                closePopups(ofTab: old.id)
                carryPageDownloads(from: old, to: copy)
                _ = removeTab(old, closedRecord: nil, reason: .sync)
            }
        }
        let pinnedFolderIDs = Set(state.folders.map(\.id)).subtracting(current.folders.map(\.id))
        for index in folders.indices where pinnedFolderIDs.contains(folders[index].id) && !folders[index].isPinned && !folders[index].isAgentFolder {
            let old = folders[index].id, new = UUID()
            folders[index].id = new
            for child in folders.indices where folders[child].parentID == old { folders[child].parentID = new }
            for tab in tabs where tab.folderID == old { tab.folderID = new }
            windows.forEach { $0.endRenamingFolder(old) }
        }
    }

    /// Reorders only items named by synced IDs while preserving all other positions.
    private static func orderedSynced<Item: Identifiable>(_ items: [Item], by ids: [Item.ID]) -> [Item]? {
        let target = Set(ids)
        let slots = items.indices.filter { target.contains(items[$0].id) }
        let old = slots.map { items[$0].id }
        guard old != ids else { return nil }
        let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = ids.compactMap { byID[$0] }
        guard old != ordered.map(\.id) else { return nil }
        var result = items
        for (slot, item) in zip(slots, ordered) { result[slot] = item }
        return result
    }

    /// Applies deferred engine changes to pinned tabs that no window is showing.
    func applyPendingSyncEngines() {
        for tab in tabs {
            guard tab.isPinned, let target = tab.pendingSyncEngine, target != tab.engineKind, window(showing: tab) == nil,
                  let source = runtime(of: tab) else { continue }
            switchLoadedEngine(of: tab, to: target, source: source) { [weak self, weak tab] in
                guard let self, let tab else { return false }
                return tab.pendingSyncEngine == target && self.window(showing: tab) == nil
            }
        }
    }
}

// MARK: Merge Into…

extension BrowserSession {
    /// The spaces that Merge Space Into… offers for the space `id`, in switcher order: every other space outside the Agents Persona. None for a Persona's only space, since every Persona keeps one (merging it is Merge Persona Into…), or for a space of the Agents Persona (`docs/windows-personas.md`, Merge Into…).
    public func spaceMergeTargets(for id: UUID) -> [Space] {
        guard canDeleteSpace(id), let source = spaces.first(where: { $0.id == id }), source.resolvedPersonaID != agentOnlyPersonaID else { return [] }
        return spaces.filter { $0.id != id && $0.resolvedPersonaID != agentOnlyPersonaID }
    }

    /// The Personas that Merge Persona Into… offers for `id`, in order: every other Persona but the Agents Persona. None for the default Persona or the Agents Persona, which cannot be merged away.
    public func personaMergeTargets(for id: Persona.ID) -> [Persona] {
        guard canDeletePersona(id), id != agentOnlyPersonaID else { return [] }
        return personas.filter { $0.id != id && $0.id != agentOnlyPersonaID }
    }

    /// Merge Space Into…: moves the space's pinned tabs, folders with their tree, and open tabs after those of `targetID`, pinned tabs staying pinned, then removes the space. Within one Persona they keep their IDs, as Delete Space moves them. Into another Persona's space they take new IDs and reload in that Persona's profile (`carryContents(ofSpace:toSpace:persona:)`), while agents' folders and small windows' tabs, which stay with their Persona, go to the space's neighbor, as Delete Space moves them.
    public func mergeSpace(_ id: UUID, into targetID: UUID) {
        guard let target = spaceMergeTargets(for: id).first(where: { $0.id == targetID }), let source = spaces.first(where: { $0.id == id }),
              let neighbor = neighbor(ofSpace: id) else { return }
        guard source.resolvedPersonaID != target.resolvedPersonaID else { return removeSpace(id, movingContentsTo: targetID) }
        carryContents(ofSpace: id, toSpace: targetID, persona: target.resolvedPersonaID)
        for window in windows where window.kind == .main && window.currentSpaceID == id { window.switchToSpace(targetID) }
        removeSpace(id, movingContentsTo: neighbor)
    }

    /// Merge Persona Into…: installs in `targetID` the Persona's plugins and extensions that it lacks, moves each of its spaces, with the space's name, symbol, tint, and home page and with its tabs and folders, to the end of the target's spaces, and its favorites whose addresses the target lacks after the target's, all under new IDs, moves its history and remembered site permissions to the target, then removes the Persona as Delete Persona does, with its agent conversations, cookies, and website data. Its tabs reload in the target's profile. Its agents' tabs and small windows' tabs close with it. A plugin that cannot install stops the merge before anything moves, with its error.
    public func mergePersona(_ id: Persona.ID, into targetID: Persona.ID) async throws {
        guard personaMergeTargets(for: id).contains(where: { $0.id == targetID }) else { return }
        try await copyPlugins(from: id, to: targetID)
        // The install awaited, so the Personas are checked again.
        guard personaMergeTargets(for: id).contains(where: { $0.id == targetID }) else { return }
        for space in spaces(in: id) {
            var moved = space
            moved.id = UUID()
            moved.personaID = targetID
            insert(moved)
            carryContents(ofSpace: space.id, toSpace: moved.id, persona: targetID)
            for window in windows where window.kind == .main && window.currentSpaceID == space.id { window.switchToSpace(moved.id) }
            for index in windowsToReopen.indices where windowsToReopen[index].currentSpaceID == space.id { windowsToReopen[index].currentSpaceID = moved.id }
        }
        let addresses = Set(favorites(in: targetID).map(\.url))
        var joining: [Favorite] = []
        for favorite in favorites(in: id) {
            if let tab = favoriteTabs[favorite.id] { _ = removeTab(tab, closedRecord: nil, reason: .persona) }
            savedFavoriteTabs[favorite.id] = nil
            guard !addresses.contains(favorite.url), !joining.contains(where: { $0.url == favorite.url }) else { continue }
            joining.append(Favorite(url: favorite.url, title: favorite.title, personaID: targetID))
        }
        favorites.removeAll { $0.resolvedPersonaID == id }
        saveFavoriteAddition(joining.count, in: targetID)
        favorites += joining
        // History and remembered site permissions are kept per Persona (Persona rule 6), so they join the target's before the Persona's data goes.
        history.moveVisits(from: id, to: targetID)
        sitePermissions.moveAnswers(from: id, to: targetID)
        deletePersona(id)
    }

    /// Installs in `target` each plugin and extension of `source` that another Persona can install from its package (`PluginManager.packageForCopy(of:)`) and that `target` has none of by identifier, with the grant and the on or off choice it has in `source`. Its storage and secrets stay behind. Bundled plugins are in every Persona already, and those that AI wrote or that pair two engines' versions cannot be copied from their package, so they go with the source.
    private func copyPlugins(from source: Persona.ID, to target: Persona.ID) async throws {
        let from = plugins(in: source), into = plugins(in: target)
        for plugin in from.plugins where !into.plugins.contains(where: { $0.manifest.id == plugin.manifest.id }) {
            try await copy(plugin, from: from, into: into)
        }
    }

    /// Installs `plugin` of `from` in `into` from its package, with its grant, its on or off choice, and the origin and proof its install recorded, so that an extension from the Web Store stays one, with its updates, and does not point at `from`'s folder. Returns false, installing nothing, for a plugin that cannot be copied from its package.
    @discardableResult
    private func copy(_ plugin: InstalledPlugin, from: PluginManager, into: PluginManager) async throws -> Bool {
        guard let copy = from.packageForCopy(of: plugin.id) else { return false }
        let package = try await into.stage(copy)
        do {
            try into.install(package, grant: plugin.grant, isEnabled: plugin.isEnabled)
        } catch {
            into.discard(package)
            throw error
        }
        return true
    }

    /// The Personas that onboarding's Install in Every Persona copies a plugin to from `source`: every other Persona but the Agents Persona, in order.
    public func pluginCopyTargets(from source: Persona.ID) -> [Persona] {
        personas.filter { $0.id != source && $0.id != agentOnlyPersonaID }
    }

    /// Installs the Web Store extension `storeID` of `source`, a pair with both packages, in each of `pluginCopyTargets(from:)` through `copyPlugin(_:from:to:)`: with its grant and its on or off choice, without its storage or secrets. Returns what each Persona got, with the reason of each failure; nothing when `source` lacks the extension.
    public func copyStoreExtension(_ storeID: String, from source: Persona.ID) async -> PluginCopyResult {
        guard let plugin = WebStoreInstaller.installedPlugin(of: storeID, among: plugins(in: source).plugins) else { return PluginCopyResult() }
        return await copyPlugin(plugin.id, from: source, to: pluginCopyTargets(from: source).map(\.id))
    }

    /// Whether the Persona has the Web Store extension `storeID`.
    public func hasStoreExtension(_ storeID: String, in persona: Persona.ID) -> Bool {
        WebStoreInstaller.installedPlugin(of: storeID, among: plugins(in: persona).plugins) != nil
    }

    /// The Personas among `pluginCopyTargets(from:)` that lack the Web Store extension `storeID`.
    public func personasLacking(storeExtension storeID: String, besides source: Persona.ID) -> [Persona] {
        pluginCopyTargets(from: source).filter { !hasStoreExtension(storeID, in: $0.id) }
    }

    /// Moves the pinned and open tabs and the folders of the space `sourceID`, except agents' folders and tabs and small windows' tabs, to `spaceID` of the Persona `personaID`, after its own, as other items: each folder takes a new ID with its tree, and each tab a new ID with a stand-in at its address in that Persona, which loads in the Persona's profile once a window shows it, so a tab's page and its back and forward list stay behind. A tab keeps its saved page, name, folder, and engine, and a window that selected it selects its new tab. A tab's Persona never changes (risk R11 of `docs/windows-personas.md`), and new IDs make the move a sync's new records and deletions.
    private func carryContents(ofSpace sourceID: UUID, toSpace spaceID: UUID, persona personaID: Persona.ID) {
        let movedFolders = folders.filter { $0.spaceID == sourceID && !$0.isAgentFolder }
        var folderIDs: [UUID: UUID] = [:]
        for folder in movedFolders { folderIDs[folder.id] = UUID() }
        let carriedFolders = movedFolders.map { folder in
            var carried = folder
            carried.id = folderIDs[folder.id] ?? UUID()
            carried.spaceID = spaceID
            carried.parentID = folder.parentID.flatMap { folderIDs[$0] }
            return carried
        }
        folders = folders.filter { folderIDs[$0.id] == nil } + carriedFolders
        let moving = tabs.filter { $0.spaceID == sourceID && $0.agentOwnerID == nil && !$0.isInSmallWindow }
        let carried = moving.map { old in
            _ = leaveSplitView(old)
            let tab = makeTab(UnloadedWebContents(url: old.url, title: old.title, engine: old.preferredEngine, state: nil), id: UUID(), spaceID: spaceID, personaID: personaID, pinned: old.isPinned)
            tab.folderID = old.folderID.flatMap { folderIDs[$0] }
            tab.savedPage = old.savedPage
            tab.customTitle = old.customTitle
            tab.suggestedTitle = old.suggestedTitle
            tab.lastActivatedAt = old.lastActivatedAt
            return (old: old, new: tab)
        }
        // They join as restored tabs do, so the hooks post no new tab for them.
        carried.forEach { $0.new.isRestored = true }
        tabs.append(contentsOf: carried.map(\.new))
        carried.forEach { $0.new.isRestored = false }
        for (old, new) in carried {
            for window in windows where window.selectedTabID == old.id { window.selectTab(new.id) }
            for index in windowsToReopen.indices where windowsToReopen[index].selectedTabID == old.id { windowsToReopen[index].selectedTabID = new.id }
            _ = removeTab(old, closedRecord: nil, reason: .persona, movedToAnotherPersona: true)
        }
    }
}

// MARK: Unloading

extension BrowserSession {
    /// Unloads the loaded tabs that no window shows and that `TabUnloading.tabsToUnload` picks (bookmark rule 5): for the archive timer without `pressure`, after the hours that Settings ▸ Tabs & Appearance saves under `TabUnloading.unloadAfterHoursKey`, or at the memory pressure source's level.
    func unloadInactiveTabs(pressure: UnloadPressure?) {
        let snapshot = allTabs
        let byID = Dictionary(snapshot.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let openers = Set(snapshot.compactMap { tab -> ObjectIdentifier? in
            guard let opener = tab.opener, window(showing: tab) != nil else { return nil }
            return ObjectIdentifier(opener)
        })
        let candidates = snapshot.compactMap { unloadCandidate($0, visibleOpeners: openers) }
        for id in TabUnloading.tabsToUnload(candidates, after: TabUnloading.unloadAfterHours(in: userDefaults), pressure: pressure) {
            guard let tab = byID[id], tab.isLoaded, window(showing: tab) == nil,
                  (tab.isPrivate ? privateEventSource : eventSource).contains(tab) else { continue }
            unloadAutomatically(tab)
        }
    }

    /// The tab as automatic unloading weighs it, with what keeps it loaded, or nil for a tab without its page, one that a window shows, and one whose page has not answered an earlier unload yet.
    private func unloadCandidate(_ tab: Tab, visibleOpeners: Set<ObjectIdentifier>) -> UnloadCandidate? {
        guard tab.isLoaded, window(showing: tab) == nil, !tab.answersBeforeUnloadWithStay else { return nil }
        let page = tab.webContents
        var exclusions: Set<UnloadExclusion> = []
        if tab.agentOwnerID != nil { exclusions.insert(.agent) }
        if tab.hasPlayingMedia { exclusions.insert(.media) }
        if page.isInPictureInPicture { exclusions.insert(.pictureInPicture) }
        if tab.webContents.isCapturingMedia { exclusions.insert(.capture) }
        if tab.hasTypedInput { exclusions.insert(.typedInput) }
        if let origin = tab.url.flatMap(SitePermissionStore.origin(of:)), sitePermissions.decision(for: .notifications, origin: origin, in: tab.personaID) == .allow {
            exclusions.insert(.notifications)
        }
        if prompts.hasPrompt(for: tab.id) { exclusions.insert(.prompt) }
        if page.closingStopsDownloads || downloadOnlyTabIDs.contains(tab.id) { exclusions.insert(.downloads) }
        if tab.isInSmallWindow { exclusions.insert(.smallWindow) }
        if page.devTools?.isOpen == true { exclusions.insert(.developerTools) }
        // A page whose popups are open in Peek, shown or waiting, keeps them their opener.
        if visibleOpeners.contains(ObjectIdentifier(page)) || hasPopups(tab.id) { exclusions.insert(.opener) }
        let kind: UnloadCandidate.Kind = tab.isPrivate ? .open : tab.spaceID == nil ? .favorite : tab.isPinned ? .pinned : .open
        return UnloadCandidate(id: tab.id, kind: kind, lastActivatedAt: tab.lastActivatedAt, exclusions: exclusions)
    }

    /// Asks the tab's page to leave as closing does, but answers a Chromium page's leave-page question with Stay without a card, and unloads the tab in place once the page agrees; a page that stays keeps its tab loaded until the next try. WebKit agrees at once, so there its typed text exclusion keeps a draft. A close the user asks for meanwhile takes over the question (`whenPageAgreesToLeave`), and the page's answer then reaches only that close. A Chromium tab that a window starts to show meanwhile still unloads once its page agrees, since CEF is already closing the browser, and loads again at once without its page state (`docs/bookmarks.md`, risk 9).
    private func unloadAutomatically(_ tab: Tab) {
        let page = tab.webContents
        tab.answersBeforeUnloadWithStay = true
        page.tryToClose { [weak self, weak tab] agrees in
            guard let self, let tab, tab.webContents === page, tab.answersBeforeUnloadWithStay else { return }
            tab.answersBeforeUnloadWithStay = false
            if agrees { self.unloadKeepingPage(tab) }
        }
    }

    /// An automatic unload: the tab keeps its place, folder, split view, and ID, and a favorite's tab its favorite, with a stand-in that keeps its address, title, icon, and its engine's page state (`Tab.unloadKeepingPage()`), while its page closes. Nothing joins the closed list or the tab close log, and its row keeps its icon, so it requests none. A window loads each pane again as it shows the split view.
    func unloadKeepingPage(_ tab: Tab) {
        let source = tab.isPrivate ? privateEventSource : eventSource
        guard source.contains(tab) else { return }
        let page = tab.webContents
        // A popup that the page opened after it was asked to leave closes, and a prompt that came meanwhile ends; their code can close the tab, so the lists are read again afterwards.
        closePopups(ofTab: tab.id)
        abandonPageDownloads(of: tab)
        prompts.dismiss(tabID: tab.id)
        guard source.contains(tab), tab.webContents === page, tab.isLoaded else { return }
        // The favorites grid reads from the session whether a favorite's page is open (`hasOpenPage(_:)`).
        if tab.spaceID == nil { objectWillChange.send() }
        retire(tab.unloadKeepingPage(), of: tab.personaID)
        loadPageIfShown(tab)
    }
}

/// Whether the command palette edits the current tab or opens a new one.
public enum CommandPaletteMode {
    case editCurrent
    case newTab
}

/// Where the command palette's opening animation begins.
public enum CommandPaletteOrigin {
    /// A shortcut or menu command: the palette rises from below.
    case keyboard
    /// A control in the sidebar: the palette comes in from the sidebar's side.
    case sidebar
    /// The address pill, clicked or through Open Location (⌘L): the palette comes out of the pill, and the pill's contents move toward it. Without the pill on screen, as in a small window or with the sidebar hidden, the palette opens as from the keyboard.
    case addressPill
}

extension BrowserSession: @preconcurrency EngineApplicationDelegate {
    public func application(_ application: any EngineApplication, didReceiveRendererProcessCrash count: Int) { crashCounts[application.engineKind] = count }
}

extension BrowserSession: @preconcurrency EngineBrowserContextDelegate {
    /// A service worker of a Persona's profile opens a page, as `clients.openWindow()` does after a click on its notification: in a new tab of that Persona in the profile's engine, in the current space of the Persona's front main window, or without one in the Persona's preferred space, selected, with its window and the app in front, as the page's own `focus()` brings its tab. A window of another Persona keeps its Persona / Space while one of the Persona is open. A quit opens none.
    public func browserContext(_ context: any EngineBrowserContext, openTabWith url: URL, completion: @escaping ((any EngineWebContents)?) -> Void) {
        guard !isQuitting else { return completion(nil) }
        if let runtime = privateRuntimes.values.flatMap({ Array($0.values) }).first(where: { ($0.context as AnyObject) === (context as AnyObject) }) {
            guard let window = windows.first(where: { $0.privateSessionID == runtime.personaID }),
                  let tab = openPrivateTab(url: nil, in: window, ownerID: window.privateOwnerID, engine: runtime.kind, select: false) else { return completion(nil) }
            if let owner = window.privateOwnerID {
                guard agentMonitor?.agentTab(tab, owner: owner, mayLoad: url, kind: .popup) != false else {
                    closeAgentTab(tab, reason: .page)
                    return completion(nil)
                }
                agentMonitor?.agentTab(tab, owner: owner, didReport: .opened(tab: tab.id))
            }
            tab.webContents.navigationController.load(URLRequest(url: url))
            if window.privateOwnerID == nil { window.selectTab(tab.id) }
            completion(tab.webContents)
            return
        }
        guard !isQuitting,
              let runtime = personaEngines.values.lazy.flatMap(\.runtimes.values).first(where: { ($0.context as AnyObject) === (context as AnyObject) }) else {
            return completion(nil)
        }
        let spaceID = windows.first { $0.kind == .main && $0.personaID == runtime.personaID }?.currentSpaceID ?? preferredSpace(in: runtime.personaID).id
        let tab = openTab(url: url, in: spaceID, select: false, engine: runtime.kind)
        tab.requestActivation?()
        completion(tab.webContents)
    }
}

// MARK: Downloads

extension BrowserSession {
    /// Showing the library's Downloads tab clears the library button's count.
    func markDownloadsSeen() {
        unseenDownloadIDs.removeAll()
    }

    public func removeDownload(_ entry: DownloadEntry) {
        entry.item.remove()
    }

    public func clearFinishedDownloads() {
        downloads.filter(\.isFinished).forEach { $0.item.remove() }
    }

    /// The downloads in progress or paused. Quitting stops them, and the next launch does not list them.
    public var unfinishedDownloadCount: Int {
        downloads.count { !$0.isFinished } + privateDownloads.count { !$0.isFinished }
    }

    /// Checks again for a folder removed since the engine's preferences last changed.
    private func downloadsDirectory(for preferences: EnginePreferences) -> URL {
        if let url = preferences.downloadFilePath, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return url }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    // MARK: Download settings

    /// Settings saves the downloads folder's path and whether to ask where to save each download under these keys.
    public static let downloadsFolderKey = "ARCHDownloadsFolder"
    public static let asksWhereToSaveDownloadsKey = "ARCHAskWhereToSaveDownloads"

    /// The downloads folder saved in Settings, or nil when none is saved or the saved folder no longer exists.
    private static func savedDownloadsFolder(in defaults: UserDefaults) -> URL? {
        var isDirectory: ObjCBool = false
        return defaults.string(forKey: downloadsFolderKey).flatMap { path in
            FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue ? URL(fileURLWithPath: path, isDirectory: true) : nil
        }
    }

    /// Copies the saved download settings into a profile's preferences, which choose each download's destination, now and after every change to the defaults. A saved folder that no longer exists leaves the user's Downloads folder in use.
    private func followDownloadSettings(of context: any EngineBrowserContext) {
        let apply = { [userDefaults] in
            context.preferences.downloadFilePath = Self.savedDownloadsFolder(in: userDefaults)
            context.preferences.promptForDownloadPath = userDefaults.bool(forKey: Self.asksWhereToSaveDownloadsKey)
        }
        apply()
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { _ in apply() }
            .store(in: &cancellables)
    }

    /// Each kept page closes once its own downloads no longer need it.
    private func closeDownloadPagesIfIdle() {
        let idle = downloadPages.filter { !$0.webContents.closingStopsDownloads }
        guard !idle.isEmpty else { return }
        downloadPages.removeAll { page in idle.contains { $0.webContents === page.webContents } }
        for page in idle { page.runtime.browser.closeWebContents(page.webContents) }
    }
}

extension BrowserSession: @preconcurrency EngineDownloadsDelegate {
    /// The download's entry. Engines number downloads per profile, so the item, not its ID, names one download among every Persona's.
    private func entry(for item: any EngineDownloadItem) -> DownloadEntry? {
        (downloads + privateDownloads).first { $0.item === item }
    }

    /// The library button shows a new download's progress, so the library itself stays as it is. The tab that only pointed at the file closes; another such tab waits for its own download, which closing it first would cancel.
    public func downloads(_ downloads: any EngineDownloads, didCreate item: any EngineDownloadItem) {
        guard let personaID = runtime(owning: downloads)?.personaID else { return }
        let sourceTabID = allTabs.first { $0.webContents === item.webContents }?.id
        let entry = DownloadEntry(item: item, personaID: personaID, session: self, sourceTabID: sourceTabID)
        // The tab that a download's start flies from, and the click that started it, before a tab that only pointed at the file closes and before a card or a save panel holds the download past the click's time.
        if let source = DownloadFlight.source(of: item.webContents, in: allTabs, isDownloadOnly: { [downloadOnlyTabIDs] in $0.isDownloadOnly || downloadOnlyTabIDs.contains($0.id) }) {
            entry.flightTab = source.tab
            entry.flightPageView = source.pageView
            let clickView = source.pageView ?? source.tab.webContents.view
            if let click = DownloadFlight.recentClick(source.tab.lastPageClick, now: ProcessInfo.processInfo.systemUptime) {
                entry.flightClick = click
                if clickView.window?.windowNumber == click.windowNumber {
                    entry.flightClickInView = clickView.convert(click.location, from: nil)
                    entry.flightClickView = clickView
                }
            }
        }
        if privateRuntimes[personaID] != nil { privateDownloads.append(entry) } else { self.downloads.append(entry) }
        // A popup in Peek that only pointed at the file closes as such a tab does, once the engine has chosen the destination.
        if let popup = item.webContents?.uiDelegate as? PagePreview, popup.isDownloadOnly, let page = item.webContents {
            DispatchQueue.main.async { [weak page] in
                guard let page, let popup = page.uiDelegate as? PagePreview else { return }
                popup.didClose?()
            }
            return
        }
        guard let tab = allTabs.first(where: { downloadOnlyTabIDs.contains($0.id) && $0.webContents === item.webContents }) else { return }
        downloadOnlyTabIDs.remove(tab.id)
        // The engine is still choosing the file's destination, so the tab closes once that callback returns.
        DispatchQueue.main.async { [weak self, weak tab] in
            if let self, let tab { self.closeTab(tab, reason: .download) }
        }
    }

    /// The entry's row and `downloadSummary` show the change; the session itself publishes nothing for it.
    public func downloads(_ downloads: any EngineDownloads, didUpdate item: any EngineDownloadItem) {
        guard let entry = entry(for: item) else { return }
        let wasFinished = entry.isFinished
        entry.refresh()
        downloadSummary.refresh(from: self.downloads)
        if !wasFinished, entry.state == .completed, privateRuntimes[entry.personaID] == nil, !windows.contains(where: { $0.isLibraryVisible && $0.libraryTab == .downloads }) { unseenDownloadIDs.insert(entry.id) }
        if !wasFinished, entry.state == .completed, privateRuntimes[entry.personaID] == nil { downloadNotifier.downloadDidFinish(entry) }
        closeDownloadPagesIfIdle()
        if entry.isFinished { closeIdlePrivateAgentWindows(in: entry.personaID) }
    }

    public func downloads(_ downloads: any EngineDownloads, didRemove item: any EngineDownloadItem) {
        let removed = entry(for: item)
        if let removed { unseenDownloadIDs.remove(removed.id) }
        self.downloads.removeAll { $0.item === item }
        privateDownloads.removeAll { $0.item === item }
        closeDownloadPagesIfIdle()
        if let removed { closeIdlePrivateAgentWindows(in: removed.personaID) }
    }

    /// A download from a tab's page that `PageDownloadGate` holds waits for the answer to a card over the tab, and a refused one ends and leaves the downloads list, so that a page that keeps trying adds no rows. A tab that only pointed at the file downloads as a download of the page that opened it, through that page's gate and with the card over that page's tab, so that a page cannot open file after file in new tabs without asking, as with `window.open`; one that no tab's page opened, as one the user opened, or a page without a tab, has nothing to ask about, and an agent tab's download has had the user's answer on the agent's card (rule P6), so no card over a tab that the user may not be looking at holds it. The others go on as `chooseDestination` says.
    public func downloads(_ downloads: any EngineDownloads, determineFilenameFor item: any EngineDownloadItem, defaultFilename: String, completion finish: @escaping (URL?) -> Void) {
        // A download that gets a destination starts, and its window shows it.
        let completion = { [weak self] (url: URL?) in
            if let url, let self, let entry = self.entry(for: item) { self.showDownloadStart(entry, savingTo: url) }
            finish(url)
        }
        // A download the user asked for in the tab's own menus goes on outside the page's gate, also after the user refused the page's downloads.
        if let request = allTabs.first(where: { $0.webContents === item.webContents })?.takeUserDownloadRequest(for: item) {
            admittedDownloads.add(item)
            // A file the request names takes the download when no other download holds it. When something took its path since the agent asked, the download ends, as nobody waits for a save panel.
            if let destination = request.destination {
                guard !FileManager.default.fileExists(atPath: destination.path), let entry = entry(for: item), entry.reserveDestination(destination) else { return completion(nil) }
                explicitlyNamedDownloads.add(entry)
                return completion(destination)
            }
            return chooseDestination(for: item, in: downloads, defaultFilename: defaultFilename, alwaysAsks: request.savesPage, completion: completion)
        }
        // What the developer tools save, as a screenshot, the user asked for there, so it goes on outside the page's gate too.
        if item.sourceURL.isMadeByDeveloperTools {
            admittedDownloads.add(item)
            return chooseDestination(for: item, in: downloads, defaultFilename: defaultFilename, completion: completion)
        }
        // An agent's download, from its agent tab or a user's tab while an in-app session that may act there acts in it, has had the session's mode (rule P6), so it saves in the downloads folder without a save panel that only the user could answer.
        let source = allTabs.first { $0.webContents === item.webContents }
        let agentDecides = source.map(agentDecidesDownloads(of:)) ?? false
        let choose = { [weak self] in self?.chooseDestination(for: item, in: downloads, defaultFilename: defaultFilename, neverAsks: agentDecides, completion: completion) ?? completion(nil) }
        // A popup in Peek that a tab's page opened downloads through that tab's gate, asking on the popup's card.
        if let popup = item.webContents?.uiDelegate as? PagePreview, let tab = popup.hostTab, tab.agentOwnerID == nil, !admittedDownloads.contains(item) {
            let decide = { [weak self] (allowed: Bool) in
                guard allowed else {
                    completion(nil)
                    return item.remove()
                }
                self?.admittedDownloads.add(item)
                choose()
            }
            switch tab.pageDownloads.admit(from: popup.isDownloadOnly ? nil : popup.promptID, decide) {
            case .allow: decide(true)
            case .deny: decide(false)
            case .wait: break
            // A popup that only pointed at the file closes on its own, so the question goes on the tab's card, as for a tab that only pointed at one.
            case .ask: askToAllowDownloads(from: tab, popup: popup.isDownloadOnly ? nil : popup)
            }
            return
        }
        guard let source, !agentDecides, !admittedDownloads.contains(item),
              let tab = source.isDownloadOnly ? allTabs.first(where: { $0.webContents === source.opener }) ?? (source.opener?.uiDelegate as? PagePreview)?.hostTab : source,
              tab.agentOwnerID == nil else { return choose() }
        let decide = { [weak self] (allowed: Bool) in
            guard allowed else {
                completion(nil)
                return item.remove()
            }
            self?.admittedDownloads.add(item)
            choose()
        }
        switch tab.pageDownloads.admit(decide) {
        case .allow: decide(true)
        case .deny: decide(false)
        case .wait: break
        case .ask: askToAllowDownloads(from: tab)
        }
    }

    /// Asks with a card over the tab, or over its popup in Peek, whether its page may download more files (`TabPromptContent.pageDownloads`). Only Allow allows; Don't Allow and a tab's card that ended without the user, as when the tab closes, answer no. A popup's card that ends without the user refuses nothing: it asks again on the tab's card when only the popup closed. A tab that takes the popup's page takes its card and its waiting downloads (`movePopupDownloads(of:to:)`), and its answer decides that tab's downloads.
    private func askToAllowDownloads(from tab: Tab, popup: PagePreview? = nil) {
        let identity = popup.map { PromptSiteIdentity.make(for: $0.url, tabURL: $0.url, favicon: nil) } ?? PromptSiteIdentity.make(for: tab.url, in: tab)
        let content = TabPromptContent.pageDownloads(identity: identity)
        let popupID = popup?.promptID
        prompts.enqueue(content, for: popupID ?? tab.id) { [weak self, weak tab, weak popupPage = popup?.webContents] response in
            guard let self else { return }
            let taker = popupPage.flatMap { page in self.allTabs.first { $0.webContents === page } }
            if let popupID, taker == nil, response == .dismissed {
                // A popup's card that ended without the user decides nothing. It asks again on the tab's card when only the popup closed. When the popups close with the tab's page, the popup's own downloads end as not now, without a refusal, and the path that closes them ends the tab's own.
                guard let tab else { return }
                let isOpen = self.allTabs.contains { $0 === tab }
                let (ended, asksAgain) = tab.pageDownloads.popupCardDidEnd(source: popupID, abandoning: !isOpen || self.tabsClosingPopups.contains(tab.id))
                ended.forEach { $0(false) }
                // A tab whose page goes with its popups ends its own downloads too (`abandonPageDownloads(of:)`), so it asks only when the popup alone closed.
                if asksAgain, isOpen, !self.tabsClosingPopups.contains(tab.id) { self.askToAllowDownloads(from: tab) }
                return
            }
            guard let answering = taker ?? tab else { return }
            let allowed = TabPromptContent.pageDownloadsResult(response)
            answering.pageDownloads.answer(allowed).forEach { $0(allowed) }
        }
    }

    /// A tab took the page of a tab's popup in Peek, with its prompts: the popup's waiting downloads leave its tab's gate for the new tab's, so that they end with the new tab and its answer decides them. The new tab asks on its own card when the popup's card did not ask, and the popup's tab asks again on its card for its own downloads that waited on the popup's.
    func movePopupDownloads(of popup: PagePreview, to tab: Tab) {
        guard let host = popup.hostTab, host !== tab else { return }
        let handOff = host.pageDownloads.handOff(source: popup.promptID)
        if handOff.asksAgain { askToAllowDownloads(from: host) }
        if !handOff.decisions.isEmpty { endEmptyDownloadQuestion(of: host) }
        if tab.pageDownloads.receive(handOff.decisions, asked: handOff.carriesQuestion) { askToAllowDownloads(from: tab) }
    }

    /// A tab whose gate no longer holds a waiting download after a hand-off ends its download card, which would ask about nothing. The gate has ended the question, so the card's end records no answer.
    private func endEmptyDownloadQuestion(of tab: Tab) {
        guard !tab.pageDownloads.hasWaiting else { return }
        prompts.dismiss(tabID: tab.id) { $0 == .pageDownloads }
    }

    /// The downloads that wait on a tab's gate end as not now, without a refusal, when its page goes: a closing tab's card no longer asks for them, and one that a popup's card carried to the tab would otherwise wait for good.
    private func abandonPageDownloads(of tab: Tab) {
        tab.pageDownloads.abandon().forEach { $0(false) }
    }

    /// The page of `old` moved to `copy`: the downloads that wait on the old tab's gate move to the copy's, which asks on its card, so that they neither end nor wait for good.
    private func carryPageDownloads(from old: Tab, to copy: Tab) {
        if copy.pageDownloads.receive(old.pageDownloads.abandon(), asked: false) { askToAllowDownloads(from: copy) }
        endEmptyDownloadQuestion(of: old)
    }

    /// Saves in the downloads folder with an unused name, or opens a save panel when the profile is set to ask or `alwaysAsks`, as for Save Page As…: a sheet on the key window, or a panel of its own over a small window. A small window closes with its tab, which a tab that only downloads does on the next turn of the run loop, and closing would cancel a sheet on it.
    private func chooseDestination(for item: any EngineDownloadItem, in downloads: any EngineDownloads, defaultFilename: String, alwaysAsks: Bool = false, neverAsks: Bool = false,
                                   completion: @escaping (URL?) -> Void) {
        guard let entry = entry(for: item), var preferences = runtime(owning: downloads)?.context.preferences else { return completion(nil) }
        // A restarted transfer keeps its accepted name unless a file now occupies it.
        if let url = entry.chosenDestination, !FileManager.default.fileExists(atPath: url.path), entry.reserveDestination(url) {
            return completion(url)
        }
        if privateRuntimes[entry.personaID] != nil {
            preferences.downloadFilePath = Self.savedDownloadsFolder(in: userDefaults)
            preferences.promptForDownloadPath = userDefaults.bool(forKey: Self.asksWhereToSaveDownloadsKey)
        }
        let directory = downloadsDirectory(for: preferences)
        guard preferences.promptForDownloadPath || alwaysAsks, !neverAsks else {
            let url = entry.unusedDestination(for: defaultFilename, in: directory)
            return completion(entry.reserveDestination(url) ? url : nil)
        }
        showDownloadPanel(for: entry, suggested: directory.appendingPathComponent(defaultFilename), completion: completion)
    }

    /// Whether an agent's session decides the tab's downloads (rule P6): the tab is an agent tab, or a user's tab that an in-app session that may act there acts in now.
    func agentDecidesDownloads(of tab: Tab) -> Bool {
        tab.agentOwnerID != nil || agents?.actingSession(onUserTab: tab.id) != nil
    }

    /// Asks for a download destination and retries when another download reserved the chosen name.
    private func showDownloadPanel(for entry: DownloadEntry, suggested: URL, message: String? = nil, completion: @escaping (URL?) -> Void) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggested.lastPathComponent
        panel.directoryURL = suggested.deletingLastPathComponent()
        if let message { panel.message = message }
        let finish = { [weak self] (response: NSApplication.ModalResponse) in
            guard let self, response == .OK, let url = panel.url, self.entry(for: entry.item) === entry,
                  entry.item.state != .completed, entry.item.state != .cancelled else { return completion(nil) }
            if entry.reserveDestination(url) {
                self.explicitlyNamedDownloads.add(entry)
                return completion(url)
            }
            let suggested = entry.unusedDestination(for: url.lastPathComponent, in: url.deletingLastPathComponent())
            self.showDownloadPanel(for: entry, suggested: suggested, message: localized("Another download is saving to that name. Choose a different name."), completion: completion)
        }
        if let window = NSApp.keyWindow, self.window(for: window)?.kind != .small {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}
