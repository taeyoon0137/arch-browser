// Registers the engines and creates the browser session, agent service, and hook registry.
// The session opens browser windows. The menu bar connects to these parts.
import Agent
import AI
import AppKit
import ARCHEngine
import ARCHEngineChromium
import ARCHEngineWebKit
import Browsing
import CEFBridge
import Events
import History
import Hooks
import Import
import Onboarding
import os
import Plugins
import Preferences
import Sync
import Terminal

/// The app's delegate: it starts the engines, the browser session, and the services, and builds and runs the menu bar.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    /// Scripting reads it through the application.
    private(set) var session: BrowserSession!
    /// The agents' control endpoint and grants, which Settings ▸ Automation ▸ Other Programs shows.
    private var agents: AgentService?
    /// The hooks of `hooks.json`, which run on the session's browser events in the AI hook center's scheduler.
    private var hooks: HookRegistry?
    /// Runs the shell hooks' trusted scripts, whose processes end at quit.
    private var shellHooks: ShellHookRunner?
    private var sync: SyncController?
    /// Sparkle's updater, in an app bundle made with the update signing key (`docs/updates.md`).
    private var updates: AppUpdates?
    private let fieldFocus = WindowFieldFocus()
    /// Registered for remote notifications while sync runs or the release notice is on (`docs/updates.md`, Release notice).
    private let remoteNotifications = RemoteNotificationRegistration(register: { NSApp.registerForRemoteNotifications() },
                                                                     unregister: { NSApp.unregisterForRemoteNotifications() })
    /// Lists the selected tab's recent pages each time it opens.
    private var historyMenu: NSMenu?
    /// Lists the favorites and the spaces' pinned folders and tabs each time it opens (bookmark rule 7).
    private var bookmarksMenu: NSMenu?
    /// Tab ▸ Move Tab to Space, filled each time it opens for the sidebar target's selected tab.
    private var spaceMoveMenu: NSMenu?
    /// Names Undo Close Tab in its Undo item while ⌘Z reopens closed tabs.
    private var editMenu: NSMenu?
    /// Edit ▸ Undo, and File ▸ Close Tab, Close Other Tabs, and Reopen Last Closed Tab, whose shortcuts, which Settings ▸ Keyboard Shortcuts can change, the undo close monitor reads.
    private var undoItem: NSMenuItem?
    private var closingItems: [NSMenuItem] = []
    private static let recentPageTag = 9_100
    /// The longest title of a page in the History menu, which takes its width from its longest item.
    private static let recentPageTitleLength = 60
    /// The Window, Services, and Help menus, which become `NSApp.windowsMenu`, `servicesMenu`, and `helpMenu` once the shortcut settings have listed the menu bar.
    private var windowMenu: NSMenu?
    private var servicesMenu: NSMenu?
    private var helpMenu: NSMenu?
    /// Keeps the Plugins menu's controller, which its items target.
    private var pluginsMenu: PluginsMenu?
    /// Links and HTML documents received during launch open as main-window tabs, including any delivered while the queue is draining.
    private var pendingURLs: [URL] = []
    private var acceptsRunningLinks = false
    /// The session once it opens links from other apps, which the app intents wait for (`AppIntents.swift`); nil before then and when the launch is abandoned.
    var sessionForIntents: BrowserSession? { acceptsRunningLinks && !isAbandoningLaunch ? session : nil }
    // Held through quit-time writes and engine shutdown. Process exit releases the directory lock.
    private var profileOwnership: ProfileOwnership?
    private var isAbandoningLaunch = false
    /// When Arch last became active. A link that arrives just after came with the activation the sending app gave Arch, so it counts as arriving in the background.
    private var becameActiveAt: Date?
    private static let askedDefaultBrowserKey = "ARCHAskedDefaultBrowser"
    /// The menu commands that act on the app or open a window of their own, which a window card does not stop.
    private static let windowIndependentActions: Set<Selector> = [#selector(showAbout), #selector(newWindow), #selector(newPrivateWindow), #selector(showSettings),
                                                                  #selector(chooseAppearance(_:)), #selector(setAsDefaultBrowser), #selector(showTabCloseLog),
                                                                  #selector(stopAllAgents), #selector(pasteAndMatchStyle(_:))]
    /// The quit's questions on Arch's card, which AppKit's quit waits for (`applicationShouldTerminate`).
    private lazy var quitConfirmation = QuitConfirmation(
        work: { [weak self] in QuitConfirmation.Work(downloads: self?.session?.unfinishedDownloadCount ?? 0, runsProgram: TerminalWindowController.hasRunningProgram) },
        ask: { [weak self] work, answer in self?.confirmStoppingWorkAtQuit(work, answer: answer) ?? answer(true) },
        save: { [weak self] answer in self?.saveAtQuit(answer) ?? answer(true) })

    func applicationDidFinishLaunching(_ notification: Notification) {
        // The terminal asks before a running program stops on Arch's card over its window.
        TerminalWindowController.confirm = { window, title, message, action, answer in
            WindowCards.show(.confirm(title: title, message: message, action: action), on: window) { answer($0?.isAction == true) }
        }
        // The app's Application Support folder, which the session keeps its files and stores in (`BrowserSession.userDataDirectory`). Only `AIService.shared`, which views of several modules read, names it as well.
        let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Arch")
        startWithProfile(in: supportDirectory)
    }

    private func startWithProfile(in directory: URL) {
        guard profileOwnership == nil, !isAbandoningLaunch else { return }
        do {
            profileOwnership = try ProfileOwnership(directory: directory)
        } catch {
            // Leave AppKit's launch callback before asking. Incoming links can wait as at first launch.
            DispatchQueue.main.async { [weak self] in self?.offerProfileRetry(after: error, in: directory) }
            return
        }
        startSession(in: directory)
    }

    /// Asks in Arch's card, in its own panel since no window is open yet, whether to try the data folder again or quit.
    private func offerProfileRetry(after error: Error, in directory: URL) {
        guard profileOwnership == nil, !isAbandoningLaunch else { return }
        let title: String
        let message: String
        if let error = error as? POSIXError, error.code == .EWOULDBLOCK {
            title = localized("Another copy of Arch is open.")
            message = localized("Quit the other copy of Arch, then click Try Again. Links sent to this copy open once it starts.")
        } else {
            title = localized("Arch couldn’t open its data folder.")
            message = error.localizedDescription
        }
        let card = WindowCard(title: title, message: message, symbol: "exclamationmark.triangle.fill", tint: .warning,
                              buttons: [WindowCard.Button(id: WindowCard.cancelID, title: localized("Quit")), WindowCard.Button(id: WindowCard.actionID, title: localized("Try Again"))],
                              defaultButtonID: WindowCard.actionID, cancelButtonID: WindowCard.cancelID)
        WindowCards.show(card, on: nil) { [weak self] answer in
            // A card that ends without an answer ended because Arch quits already.
            guard let answer, let self, profileOwnership == nil, !isAbandoningLaunch else { return }
            if answer.isAction {
                startWithProfile(in: directory)
            } else {
                isAbandoningLaunch = true
                pendingURLs.removeAll()
                NSApp.terminate(nil)
            }
        }
    }

    private static let launchLog = Logger(subsystem: "xyz.taeyoon.arch", category: "Launch")
    /// Remote notification registration and receipt, which the release notice and sync share (`docs/updates.md`, Release notice).
    private static let pushLog = Logger(subsystem: "xyz.taeyoon.arch", category: "Updates")

    /// Says why Arch quits in its card, in its own panel since no window can open, and quits once the user closes it.
    private static func quit(afterSessionFailure error: Error) {
        let message: String
        if case BrowserSession.SessionError.noEngineStarted = error {
            message = localized("Neither Chromium nor WebKit could start, so Arch will quit. Reinstalling Arch may fix this. The system log lists the reason under Launch.")
        } else {
            message = error.localizedDescription
        }
        let card = WindowCard(title: localized("Arch couldn’t start a browser engine."), message: message, symbol: "exclamationmark.triangle.fill", tint: .warning,
                              buttons: [WindowCard.Button(id: WindowCard.actionID, title: localized("Quit"))])
        // A card that ends without an answer ended because Arch quits already.
        WindowCards.show(card, on: nil) { answer in
            if answer != nil { NSApp.terminate(nil) }
        }
    }

    private func startSession(in supportDirectory: URL) {
        // Data kept under the previous bundle identifier, then plugin data kept under the previous plugin identifiers, moves before the engines start and the preferences are read.
        BundleIdentifierMigration.runAtLaunch()
        PluginIdentifierMigration.runAtLaunch(in: supportDirectory)
        // Read before the session writes its file: onboarding shows at a new profile's first launch.
        let hadSavedSession = BrowserSession.hasSavedSession(in: supportDirectory)
        let registry = EngineRegistry.shared
        registry.register(WebKitEngine())
        let chromium = ChromiumEngine(frameworkPath: Self.cefFrameworkPath, helperPath: Self.cefHelperPath)
        if let chromium {
            registry.register(chromium)
        }
        // The session starts the default engine, or another one when the default fails to start, and starts the rest as tabs need them. Every Persona offers the built-in plugins that ship with the app. The Web Store asks for the Chromium version of Arch's engine, which its CEF version names, read without starting CEF. Web extensions reach native apps whose vendors install host manifests only for other browsers through links to those manifests, and the proof gate also counts the system folder that Chromium reads itself. The Agents Persona that `agent.json` records, read before its seal is checked, is agent-only from the start, before a restored favorite's tab can start one of its profiles.
        let session: BrowserSession
        do {
            session = try BrowserSession(registry: registry, userDataDirectory: supportDirectory, builtInPlugins: [PageAddressPlugin.self],
                                         cefVersion: chromium?.extensionRuntimeVersion, nativeMessagingHostFolders: BrowserSource.nativeMessagingHostFolders,
                                         chromiumNativeMessagingHosts: chromium?.systemNativeMessagingHosts,
                                         agentOnlyPersonaID: AgentService.recordedAgentsPersonaID(in: supportDirectory))
        } catch {
            // No engine could start, so the app cannot open a window. The reason goes to the system log and to an alert, after AppKit's launch callback, before the app quits.
            Self.launchLog.error("The browser session could not start: \(String(describing: error), privacy: .public)")
            isAbandoningLaunch = true
            pendingURLs.removeAll()
            DispatchQueue.main.async { Self.quit(afterSessionFailure: error) }
            return
        }
        self.session = session
        let sync = SyncController(sidebar: session, plugins: session, directory: supportDirectory)
        self.sync = sync
        PreferencesWindowController.syncController = sync
        session.isSyncing = sync.isEnabled
        sync.onEnabledChange = { [weak session] enabled in session?.isSyncing = enabled }
        sync.onRunningChange = { [remoteNotifications] running in remoteNotifications.set(.sync, needs: running) }
        sync.settings.onApplied = { key in
            if key == AppearanceSetting.defaultsKey { NSApp.appearance = AppearanceSetting.current.appearance }
        }
        Task { await sync.refreshIfRequested() }
        session.showSettings = { PreferencesWindowController.shared.show() }
        session.installEngineVersion = { PreferencesWindowController.shared.showPlugin($2, in: $0, space: $1, installingVersionFor: $3) }
        session.installFromWebStore = { PreferencesWindowController.shared.showWebStoreInstall(of: $2, in: $0, space: $1) }
        session.installAllFromWebStore = { PreferencesWindowController.shared.showWebStoreInstalls($0) }
        session.showAgentModelSettings = { PreferencesWindowController.shared.showAgentModelSettings($0) }
        session.showWebsiteSettings = { PreferencesWindowController.shared.showWebsiteSettings(origin: $1, in: $0) }
        session.pageAssistant.showAISettings = { PreferencesWindowController.shared.showAISection() }
        PreferencesWindowController.openTerminal = { TerminalWindowController.shared.show() }
        PreferencesWindowController.openTerminalTyping = { TerminalWindowController.shared.show(typing: $0) }
        PreferencesWindowController.session = session
        // Before the menu bar is built, so that the app menu offers Check for Updates… when there is an updater.
        let updates = AppUpdates(remoteNotifications: remoteNotifications) { session.readyUpdate = ReadyAppUpdate(version: $0, install: $1) }
        self.updates = updates
        PreferencesWindowController.updates = updates?.controls
        PreferencesWindowController.showOnboarding = { [weak self] in self?.showOnboarding() }
        PreferencesWindowController.imports = importController
        // Before the windows open. It checks the seal of `agent.json`, keeps the session's agent-only Persona in line with it, and listens only once Allow Outside Clients is on.
        let agents = AgentService(directory: supportDirectory, host: BrowserAgentHost(session: session),
                                  version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown")
        self.agents = agents
        PreferencesWindowController.agents = agents
        session.agents = agents
        // The settings tools reach Settings' own setters through it; the browser host serves the keychain tools itself.
        agents.settingsHost = SettingsAgentHost()
        // The new-task greeting refreshes in the background, so a draft never changes it while it is shown.
        AgentGreeting.shared.start(service: agents)
        // Grants with Watch Browser Events read the session's events through the outside view.
        agents.attach(events: session.events)
        agents.attachPrivateEvents(session.privateEvents)
        session.signInToAgentTool = { PreferencesWindowController.signInToAgentTool($0) }
        // Before the windows open, so that it hears the first tabs' events once `hooks.json` is read. It shares the AI hook center's scheduler, so one event's hooks run in one chain. JavaScript hooks run in the plugin sandbox, and shell hooks run their trusted copies with the bundle's tools first on PATH, binding `arch-cli` through the agents' socket.
        let scriptHost = session.pluginBrowserHost
        // A script's agent runs, `arch.agent.run` and a shell script's `arch-cli agent run`, rename under the hooks' rules with the run's cause.
        // A run on a private window's event keeps nothing: no activity entry, no kept session, and no content in the AI interface's records.
        let runAgent: HookScriptRunner.AgentCall = { request, invocation in
            var request = request
            if invocation.isPrivate {
                request.privateSessionID = invocation.personaID
                request.options.record = .none
                request.grant.minimumRecord = .none
                request.grant.maximumRecord = .none
            }
            return await agents.runs.run(request, personaID: invocation.personaID) { tab, name, document, applying in
                scriptHost.renameTab(tab, to: name, showing: document, cause: invocation.cause, applying: applying)
            }
        }
        let javaScript = HookScriptRunner(host: scriptHost, runAgent: runAgent)
        let shell = ShellHookRunner(host: scriptHost, channel: agents, helpers: HookShellScript.appHelpers, runAgent: runAgent)
        self.shellHooks = shell
        let hooks = HookRegistry(directory: supportDirectory, bus: session.events, host: BrowserHookHost(session: session),
                                 javaScript: javaScript, shell: shell)
        self.hooks = hooks
        // The private windows' events reach the user's hooks only while Allow in Private Windows is on, and never an outside client's `watch_events`, which reads `session.events` alone.
        hooks.attachPrivateWindows(session.privateEvents)
        session.privateSessionDidClose = { [weak hooks] id in hooks?.closePrivateSession(id) }
        PreferencesWindowController.hooks = hooks
        agents.didStopAll = { [weak hooks] in hooks?.stopAgentHooks() }
        agents.revokeHookAccess = { [weak hooks] in hooks?.pause($0) }
        agents.hookActivityName = { [weak hooks] id in hooks?.hooks.first { $0.id == id }?.name }
        // Hooks that outside programs propose show their sheet in the front main window, as the grant sheet does, and pause when the program's grant ends.
        hooks.proposalPrompt = HookProposalSheetPresenter(window: { [weak agents] in agents?.host.windowForSheet() },
                                                          approvalWindow: { [weak agents] in agents?.outsideApprovalWindow })
        // Outside hooks follow the places in the program's current grant.
        hooks.programFilter = { [weak agents] key in
            guard let grant = agents?.grants.first(where: { $0.client.key == key }) else { return nil }
            let scope: BrowserEventScope
            if let spaces = grant.scope?.spaceIDs {
                scope = .places(spaces.map(BrowserPlace.space))
            } else if let personas = grant.scope?.personaIDs {
                scope = .places(personas.map(BrowserPlace.persona))
            } else {
                scope = grant.scope == nil ? .places([.persona(grant.personaID)]) : .everywhere
            }
            return BrowserEventFilter(scope: scope, tabKinds: Set(BrowserTabKind.allCases))
        }
        agents.hookRegistrar = hooks
        // A plugin folder that a session installs, as its mode allows, installs in the session's Persona as one the user installs, enabled; the agent service then gives a plugin that uses agent tools the access the mode implies.
        agents.installPlugin = { [weak session] folder, personaID in
            guard let session else { return .failure(AgentPluginRefusal("Arch is closing.")) }
            do {
                let plugins = session.plugins(in: personaID)
                let id = try await plugins.installFromAgent(folder)
                let installed = plugins.plugins.first { $0.id == id }
                return .success(AgentInstalledPlugin(id: id.rawValue, name: installed?.manifest.name ?? id.rawValue,
                                                     usesAgentTools: installed?.grant.permissions.contains(.agentBrowse) == true))
            } catch {
                return .failure(AgentPluginRefusal((error as? LocalizedError)?.errorDescription ?? error.localizedDescription))
            }
        }
        hooks.featureDidEnd = { [weak agents] in agents?.runs.deleteKeptRuns(of: $0) }
        hooks.runsDidLeave = { [weak agents] in agents?.runs.deleteKeptRuns(ofHookRuns: $0) }
        hooks.activityDidClear = { [weak agents] in agents?.runs.deleteAllKeptRuns() }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.becameActiveAt = Date() }
            Task { @MainActor [weak self] in await self?.sync?.refreshIfRequested() }
        }
        // The sidebar takes the place of window tabs, so AppKit offers no tab bar or tab menu items.
        NSWindow.allowsAutomaticWindowTabbing = false
        let isFirstRun = OnboardingRecord().showsAtLaunch(hadSavedSession: hadSavedSession)
        if isFirstRun, UserDefaults.standard.object(forKey: AppearanceSetting.defaultsKey) == nil {
            UserDefaults.standard.set(AppearanceSetting.light.rawValue, forKey: AppearanceSetting.defaultsKey)
        }
        NSApp.appearance = AppearanceSetting.current.appearance
        NSApp.mainMenu = makeMainMenu()
        installUndoCloseShortcut()
        installFullscreenEscape()
        installTabSwitcher()
        installShortcuts()
        installDoublePressShortcuts()
        installPluginsMenu()
        // Set after the shortcut settings list the menu bar, so that the window list AppKit adds to the Window menu, the services it lists in the Services menu, and the search field it puts in the Help menu stay out of Settings ▸ Keyboard Shortcuts.
        NSApp.windowsMenu = windowMenu
        NSApp.servicesMenu = servicesMenu
        NSApp.helpMenu = helpMenu
        // The sidebar's and the small window's buttons name their command's shortcut, which Settings ▸ Keyboard Shortcuts can change, in their tooltips.
        session.menuShortcut = { name in
            NSApp.mainMenu.flatMap { Self.visibleItem(withAction: name, in: $0) }.flatMap(KeyShortcut.init(menuItem:))?.displayName
        }
        session.restoreWindows()
        let opensLaunchLinks = !pendingURLs.isEmpty
        if pendingURLs.isEmpty {
            if let startURL = ProcessInfo.processInfo.environment["ARCH_START_URL"].flatMap(URL.init(string:)) {
                session.openTab(url: startURL)
            } else if session.allTabs.isEmpty {
                session.openTab()
            }
        }
        while !pendingURLs.isEmpty {
            let batch = pendingURLs
            pendingURLs.removeAll()
            batch.forEach { session.openExternalLink($0, prefersSmallWindow: false) }
        }
        acceptsRunningLinks = true
        NSApp.activate(ignoringOtherApps: true)
        // The default browser question waits until onboarding ends, so that its sheet does not show beside onboarding's window.
        // New release notes open once after an update, unless links from another app opened at launch, which they would cover; they then wait for a later launch.
        let opensWhatsNew = !opensLaunchLinks && WhatsNewRecord().opensAtLaunch(.bundled, isFirstRun: isFirstRun)
        if isFirstRun {
            onboardingIsFirstRun = true
            onboarding.show(introducing: !opensLaunchLinks)
        } else {
            if opensWhatsNew { showWhatsNew() }
            promptForDefaultBrowserIfNeeded()
        }
    }

    /// HTML documents and launch links open as regular tabs. Later web links may use small windows while Arch is in the background.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard !isAbandoningLaunch else { return }
        let event = NSAppleEventManager.shared().currentAppleEvent
        let urls = urls.compactMap { BrowserSession.address(forOpened: $0, event: event) }
        guard !urls.isEmpty else { return }
        guard acceptsRunningLinks, let session else {
            pendingURLs += urls
            return
        }
        if allowsSmallWindowsForLinks, BrowserSession.opensLinkInSmallWindow(isAppActive: NSApp.isActive, becameActiveAt: becameActiveAt, now: Date()) {
            urls.forEach { session.openExternalLink($0, prefersSmallWindow: !$0.isFileURL) }
            // Without `.activateAllWindows`, only the key and main windows come forward.
            NSRunningApplication.current.activate(options: [])
            return
        }
        urls.forEach { session.openExternalLink($0, prefersSmallWindow: false) }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Continues a web page that another of the user's devices hands off (`NSUserActivityTypeBrowsingWeb`, which `NSUserActivityTypes` declares) in a tab of the main window, never a small window, since the user asked for it here. A page handed off at launch waits for the session as a launch link does.
    func application(_ application: NSApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard !isAbandoningLaunch, userActivity.activityType == NSUserActivityTypeBrowsingWeb,
              let url = userActivity.webpageURL.flatMap(BrowserSession.webAddress(forOpened:)) else { return false }
        guard acceptsRunningLinks, let session else {
            pendingURLs.append(url)
            return true
        }
        session.openExternalLink(url, prefersSmallWindow: false)
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    /// Settings ▸ General's preference, read for each link so that a change applies to the next one.
    private var allowsSmallWindowsForLinks: Bool {
        UserDefaults.standard.object(forKey: BrowserSession.opensLinksInSmallWindowKey) as? Bool ?? BrowserSession.opensLinksInSmallWindowByDefault
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { session != nil }

    /// The first item of `menu` or its submenus, in menu bar order, whose action has the name, leaving out hidden twins such as the second Zoom In.
    private static func visibleItem(withAction name: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items where !item.isHidden {
            if let action = item.action, NSStringFromSelector(action) == name { return item }
            if let submenu = item.submenu, let found = visibleItem(withAction: name, in: submenu) { return found }
        }
        return nil
    }

    /// The quit's order (`QuitFlow`): ⌘Q asks on Arch's card before anything ends, and AppKit's own question goes ahead after the yes, or asks for a logout or restart and answers later.
    private lazy var quitFlow = QuitFlow(confirmation: quitConfirmation, effects: QuitFlow.Effects(
        endsSheetsAtTerminate: { (NSApp as? ARCHCEFApplication)?.endsSheetsAtTerminate = $0 },
        endSheets: {
            for window in NSApp.windows {
                for _ in 0..<32 {
                    guard let sheet = window.attachedSheet else { break }
                    window.endSheet(sheet, returnCode: .cancel)
                }
            }
        },
        setQuitting: { [weak self] in self?.setQuitting($0) },
        endAgents: { [weak self] ended in
            guard let agents = self?.agents, agents.sessions.contains(where: { !$0.hasEnded }) else { return false }
            Task { @MainActor in
                await agents.endSessionsForQuit()
                ended()
            }
            return true
        },
        reply: { NSApp.reply(toApplicationShouldTerminate: $0) }))

    /// A quit from ⌘Q, the menu, or the last window closing (`ArchApplication.terminate`): asks first on Arch's card while every sheet and prompt stays as it was, so Cancel changes nothing, and calls `proceed` once the user agrees, or at once when nothing needs asking. Another quit while the question shows or the quit finishes does nothing.
    func requestQuit(_ proceed: @escaping () -> Void) {
        guard session != nil else { return proceed() }
        quitFlow.requestQuit(proceed)
    }

    /// AppKit returned from `terminate`: the app does not quit, unless it waits for the agent sessions, so the next quit asks again.
    func quitDidReturn() {
        quitFlow.quitDidReturn()
    }

    /// After the user's yes, the tabs' prompts and Arch's other cards end without an answer, and the agent sessions end, so that their CLI processes and folders go and Codex's copies of their threads are deleted unless the user keeps them; Arch waits at most five seconds for them. A quit that did not come through `ArchApplication.terminate`, as a logout or restart, asks here and answers later; one that comes while ⌘Q's question shows takes the same answer.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updates?.noteQuitRequest()
        guard session != nil else {
            isAbandoningLaunch = true
            pendingURLs.removeAll()
            return .terminateNow
        }
        switch quitFlow.shouldTerminate() {
        case .now: return .terminateNow
        case .cancel: return .terminateCancel
        case .later: return .terminateLater
        }
    }

    /// Saves while the user can still cancel quitting and keep working, and asks on Arch's card when saving fails.
    private func saveAtQuit(_ answer: @escaping (Bool) -> Void) {
        guard let session, case let .failure(error) = session.saveNow() else { return answer(true) }
        let card = WindowCard(title: localized("Arch couldn’t save your session."),
                              message: localized("\(error.localizedDescription)\n\nIf you quit now, changes to your tabs, windows, and sidebar since the last save may be lost."),
                              symbol: "exclamationmark.triangle.fill", tint: .warning,
                              buttons: [WindowCard.Button(id: WindowCard.actionID, title: localized("Quit Without Saving"), isDestructive: true),
                                        WindowCard.Button(id: WindowCard.cancelID, title: localized("Keep Working"))],
                              defaultButtonID: WindowCard.cancelID, cancelButtonID: WindowCard.cancelID)
        showQuitCard(card, answer: answer)
    }

    /// Quitting stops the downloads in progress or paused, which the next launch does not list, and a program running in the built-in terminal, which comes forward, so the user confirms first in one card that names both.
    private func confirmStoppingWorkAtQuit(_ work: QuitConfirmation.Work, answer: @escaping (Bool) -> Void) {
        if work.runsProgram { TerminalWindowController.bringForward() }
        showQuitCard(.confirm(title: localized("Quit Arch?"), message: Self.quitWarning(downloads: work.downloads, runsProgram: work.runsProgram), action: localized("Quit")),
                     answer: answer)
    }

    /// Shows a quit question in Arch's own panel, in front of every window and any sheet on one, and before the panel's other cards, which wait behind it, and answers true for its action. A card that ends without an answer keeps Arch running.
    private func showQuitCard(_ card: WindowCard, answer: @escaping (Bool) -> Void) {
        WindowCards.show(card, on: nil, inFront: true) { answer($0?.isAction == true) }
    }

    /// What stops when Arch quits.
    private static func quitWarning(downloads: Int, runsProgram: Bool) -> String {
        switch (downloads, runsProgram) {
        case (0, _): return localized("A program is running in the terminal. It stops when Arch quits.")
        case (1, false): return localized("A download has not finished. It stops when Arch quits.")
        case (_, false): return localized("\(downloads) downloads have not finished. They stop when Arch quits.")
        case (1, true): return localized("A download has not finished, and a program is running in the terminal. Both stop when Arch quits.")
        case (_, true): return localized("\(downloads) downloads have not finished, and a program is running in the terminal. They all stop when Arch quits.")
        }
    }

    /// A Dock click opens a main window where the last one was while Settings, History, or another of the app's windows keeps the app running without one. Otherwise AppKit brings the windows forward as usual.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard session != nil else { return nil }
        let menu = NSMenu()
        let regular = menu.addItem(withTitle: localized("New Window"), action: #selector(newWindow), keyEquivalent: "")
        regular.target = self
        menu.addItem(PrivateWindowCommand.menuItem(target: self, action: #selector(newPrivateWindow), withShortcut: false))
        return menu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let session, !session.isQuitting, !session.windows.contains(where: { $0.kind == .main && (!$0.isPrivate || $0.nsWindow?.isVisible == true || $0.nsWindow?.isMiniaturized == true) }) else { return true }
        // With no main window open, the sidebar target is a new one.
        _ = session.sidebarTarget()
        return false
    }

    func setQuitting(_ quitting: Bool) {
        session?.isQuitting = quitting
        // AppKit calls the quit on the main thread, where the agents' grant sheets show.
        if quitting {
            agents?.cancelQuestions()
            hooks?.proposalPrompt?.cancelAll()
            // Arch's window cards end without an answer, as the tabs' prompts do, so none keeps the app from quitting.
            WindowCards.dismissAll()
        }
    }

    /// Sync's engine handles its own pushes; a release notice starts an update check. The log names only the push's CloudKit subscription.
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        Self.pushLog.notice("Received a remote notification from the subscription \(AppUpdatePush.subscriptionID(userInfo) ?? "(none)", privacy: .public)")
        updates?.handleRemoteNotification(userInfo)
    }

    /// CloudKit registers the push token with its servers itself; the log records only that a token came, never the token.
    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Self.pushLog.notice("Registered for remote notifications: received a device token")
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        Self.pushLog.error("Could not register for remote notifications: \(String(describing: error), privacy: .public)")
    }

    /// Pages an import has not written yet, visits still on the history store's queue, and the Personas' cookie records go in before the app quits. The agents' socket goes with the app.
    func applicationWillTerminate(_ notification: Notification) {
        session?.finishWritesAtQuit()
        session?.history.finishWrites()
        agents?.stop()
        shellHooks?.endAll()
        sync?.applicationWillTerminate()
        updates?.reopenAfterInstaller()
    }

    // Inside an app bundle the CEF framework and helpers sit in Contents/Frameworks; a bare build reads the paths from the environment.
    private static var cefFrameworkPath: String {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["ARCH_CEF_FRAMEWORK_PATH"] { return path }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/Chromium Embedded Framework.framework").path
    }

    private static var cefHelperPath: String? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["ARCH_CEF_HELPER_PATH"] { return path }
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/Arch Helper.app/Contents/MacOS/Arch Helper").path
        return FileManager.default.fileExists(atPath: bundled) ? bundled : nil
    }

    /// Settings ▸ About Arch in place of the standard About window: the version, the build number, the build's time in UTC as YYYYMMDDHHMM, and its commit, which `scripts/bundle_app.sh` writes into Info.plist, with the engines, dates, and links.
    @objc private func showAbout() {
        PreferencesWindowController.shared.showAbout()
    }

    private func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()
        // The application menu has the items every Mac app's has, in their order. NSApplication answers and validates About, Hide, Hide Others, and Show All itself.
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: localized("About Arch"), action: #selector(showAbout), keyEquivalent: "")
        if let updates {
            appMenu.addItem(withTitle: localized("Check for Updates\u{2026}"), action: #selector(UpdateMenuTarget.checkForUpdates(_:)), keyEquivalent: "").target = updates.menuTarget
        }
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: localized("Settings\u{2026}"), action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(withTitle: localized("Set as Default Browser\u{2026}"), action: #selector(setAsDefaultBrowser), keyEquivalent: "")
        appMenu.addItem(.separator())
        let servicesMenu = NSMenu(title: localized("Services"))
        appMenu.addItem(submenu(servicesMenu, title: localized("Services")))
        self.servicesMenu = servicesMenu
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: localized("Hide Arch"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: localized("Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h").keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: localized("Show All"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: localized("Quit Arch"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        mainMenu.addItem(submenu(appMenu, title: localized("Arch")))

        // Open Location… asks for an address before it opens anything, so it sits with the New commands and ends with an ellipsis.
        let fileMenu = NSMenu(title: localized("File"))
        fileMenu.addItem(withTitle: localized("New Tab"), action: #selector(newTab), keyEquivalent: "t")
        fileMenu.addItem(withTitle: localized("New Window"), action: #selector(newWindow), keyEquivalent: "n")
        fileMenu.addItem(PrivateWindowCommand.menuItem(target: self, action: #selector(newPrivateWindow)))
        fileMenu.addItem(withTitle: localized("Open Location\u{2026}"), action: #selector(openLocation), keyEquivalent: "l")
        fileMenu.addItem(.separator())
        let closeTabItem = fileMenu.addItem(withTitle: localized("Close Tab"), action: #selector(closeTab), keyEquivalent: "w")
        let closeWindowItem = fileMenu.addItem(withTitle: localized("Close Window"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "W")
        closeWindowItem.keyEquivalentModifierMask = [.command, .shift]
        let closeOthersItem = fileMenu.addItem(withTitle: localized("Close Other Tabs"), action: #selector(closeOtherTabs), keyEquivalent: "w")
        closeOthersItem.keyEquivalentModifierMask = [.command, .option]
        let reopenItem = fileMenu.addItem(withTitle: localized("Reopen Last Closed Tab"), action: #selector(reopenClosedTab), keyEquivalent: "T")
        reopenItem.keyEquivalentModifierMask = [.command, .shift]
        closingItems = [closeTabItem, closeOthersItem, reopenItem]
        fileMenu.addItem(.separator())
        // A menu cannot show a double press as its key equivalent, so ⌘F pressed twice (`installDoublePressShortcuts`) is in the tooltip.
        fileMenu.addItem(withTitle: localized("New Agent Task"), action: #selector(newAgentTask), keyEquivalent: "").toolTip = localized("Press ⌘F twice to start a task.")
        fileMenu.addItem(withTitle: localized("Stop All Agents"), action: #selector(stopAllAgents), keyEquivalent: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: localized("Share\u{2026}"), action: #selector(sharePage), keyEquivalent: "")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: localized("Import from Browser\u{2026}"), action: #selector(importFromBrowser), keyEquivalent: "")
        fileMenu.addItem(withTitle: localized("Import Bookmarks and History\u{2026}"), action: #selector(importBookmarksAndHistory), keyEquivalent: "")
        fileMenu.addItem(withTitle: localized("Export as PDF\u{2026}"), action: #selector(exportAsPDF), keyEquivalent: "")
        // ⌘S stays Show Sidebar's.
        fileMenu.addItem(withTitle: localized("Save Page As\u{2026}"), action: #selector(savePageAs), keyEquivalent: "S").keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: localized("Print\u{2026}"), action: #selector(printPage), keyEquivalent: "p")
        mainMenu.addItem(submenu(fileMenu, title: localized("File")))

        // Undo becomes Undo Close Tab while ⌘Z reopens closed tabs (`menuNeedsUpdate(_:)`).
        let editMenu = NSMenu(title: localized("Edit"))
        undoItem = editMenu.addItem(withTitle: localized("Undo"), action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: localized("Redo"), action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: localized("Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: localized("Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: localized("Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: localized("Paste and Match Style"), action: #selector(pasteAndMatchStyle(_:)), keyEquivalent: "V").keyEquivalentModifierMask = [.command, .option, .shift]
        // SwiftUI's delete commands, such as the History list's, answer Delete.
        editMenu.addItem(withTitle: localized("Delete"), action: #selector(NSText.delete(_:)), keyEquivalent: "")
        editMenu.addItem(withTitle: localized("Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenu.addItem(.separator())
        findItem = editMenu.addItem(withTitle: localized("Find\u{2026}"), action: #selector(showFindBar), keyEquivalent: "f")
        editMenu.addItem(withTitle: localized("Find Next"), action: #selector(findNext), keyEquivalent: "g")
        let findPreviousItem = editMenu.addItem(withTitle: localized("Find Previous"), action: #selector(findPrevious), keyEquivalent: "G")
        findPreviousItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.delegate = self
        self.editMenu = editMenu
        mainMenu.addItem(submenu(editMenu, title: localized("Edit")))

        // The panels' toggles name what they will do, as the sidebar's button does; Settings ▸ Keyboard Shortcuts lists them by these launch titles. The library item keeps its `toggleDownloads` action, by which saved shortcuts know it.
        let viewMenu = NSMenu(title: localized("View"))
        viewMenu.addItem(withTitle: localized("Show Sidebar"), action: #selector(toggleSidebar), keyEquivalent: "s")
        let collapseFoldersItem = viewMenu.addItem(withTitle: localized("Collapse All Folders"), action: #selector(collapseAllFolders), keyEquivalent: "l")
        collapseFoldersItem.keyEquivalentModifierMask = [.command, .option]
        collapseFoldersItem.target = self
        let libraryItem = viewMenu.addItem(withTitle: localized("Show Library"), action: #selector(toggleDownloads), keyEquivalent: "J")
        libraryItem.keyEquivalentModifierMask = [.command, .shift]
        viewMenu.addItem(withTitle: localized("Show Page Reader"), action: #selector(togglePageReader), keyEquivalent: "")
        viewMenu.addItem(withTitle: localized("Show Agent Panel"), action: #selector(toggleAgentPanel), keyEquivalent: "")
        viewMenu.addItem(withTitle: localized("Show Earlier Agent Tasks"), action: #selector(toggleAgentConversations), keyEquivalent: "")
        // The mode of what the agent panel shows, a session's or the task form's, as the panel's own menu sets it, from the menu bar and the keyboard too.
        let agentModeMenu = NSMenu(title: localized("Agent Mode"))
        for (index, title) in AgentService.panelModeTitles.enumerated() {
            agentModeMenu.addItem(withTitle: title, action: #selector(setAgentMode(_:)), keyEquivalent: "").tag = index
        }
        viewMenu.addItem(submenu(agentModeMenu, title: localized("Agent Mode")))
        viewMenu.addItem(withTitle: localized("Picture in Picture"), action: #selector(startPictureInPicture), keyEquivalent: "")
        viewMenu.addItem(.separator())
        // Targeted, so that a focused web view, which answers `reload:` itself, cannot take it past the window's rules.
        viewMenu.addItem(withTitle: localized("Reload Page"), action: #selector(reload), keyEquivalent: "r").target = self
        // Without a shortcut of its own: ⌘. stays the terminal's, the sheets', and the prompt cards' cancel key. Settings ▸ Keyboard Shortcuts can give it one.
        viewMenu.addItem(withTitle: localized("Stop Loading"), action: #selector(stopLoading), keyEquivalent: "").target = self
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: localized("Actual Size"), action: #selector(resetZoom), keyEquivalent: "0")
        viewMenu.addItem(withTitle: localized("Zoom In"), action: #selector(zoomIn), keyEquivalent: "+")
        // A hidden twin takes ⌘=, so zooming in needs no Shift where + shares a key with =.
        let zoomInWithoutShift = viewMenu.addItem(withTitle: localized("Zoom In"), action: #selector(zoomIn), keyEquivalent: "=")
        zoomInWithoutShift.isHidden = true
        zoomInWithoutShift.allowsKeyEquivalentWhenHidden = true
        viewMenu.addItem(withTitle: localized("Zoom Out"), action: #selector(zoomOut), keyEquivalent: "-")
        viewMenu.addItem(.separator())
        viewMenu.addItem(withTitle: localized("Capture Viewport"), action: #selector(captureViewport), keyEquivalent: "")
        viewMenu.addItem(withTitle: localized("Capture Full Page"), action: #selector(captureFullPage), keyEquivalent: "")
        viewMenu.addItem(withTitle: localized("Capture Region\u{2026}"), action: #selector(captureRegion), keyEquivalent: "")
        viewMenu.addItem(.separator())
        let developerMenu = NSMenu(title: localized("Developer"))
        developerMenu.addItem(withTitle: localized("Show Developer Tools"), action: #selector(toggleDeveloperTools), keyEquivalent: "i").keyEquivalentModifierMask = [.command, .option]
        developerMenu.addItem(withTitle: localized("Device Preview"), action: #selector(toggleDevicePreview), keyEquivalent: "")
        developerMenu.addItem(.separator())
        for side in DevToolsSide.allCases {
            developerMenu.addItem(withTitle: side.title, action: #selector(chooseDevToolsSide(_:)), keyEquivalent: "").representedObject = side.rawValue
        }
        developerMenu.addItem(.separator())
        developerMenu.addItem(withTitle: localized("Show Tab Close Log"), action: #selector(showTabCloseLog), keyEquivalent: "")
        viewMenu.addItem(submenu(developerMenu, title: localized("Developer")))
        let appearanceMenu = NSMenu(title: localized("Appearance"))
        for (title, setting) in [(localized("System"), AppearanceSetting.system), (localized("Light"), .light), (localized("Dark"), .dark)] {
            appearanceMenu.addItem(withTitle: title, action: #selector(chooseAppearance(_:)), keyEquivalent: "").representedObject = setting.rawValue
        }
        viewMenu.addItem(submenu(appearanceMenu, title: localized("Appearance")))
        mainMenu.addItem(submenu(viewMenu, title: localized("View")))

        let tabMenu = NSMenu(title: localized("Tab"))
        // Unpin Tab while the selected tab is pinned (`validateMenuItem(_:)`), as in the tab row's context menu.
        tabMenu.addItem(withTitle: localized("Add to Favorite Tabs"), action: #selector(togglePinned), keyEquivalent: "d")
        let favoriteItem = tabMenu.addItem(withTitle: localized("Add to Pinned Tabs"), action: #selector(addFavorite), keyEquivalent: "D")
        favoriteItem.keyEquivalentModifierMask = [.command, .shift]
        let splitViewItem = tabMenu.addItem(withTitle: localized("Open in Split View"), action: #selector(openInSplitView), keyEquivalent: "=")
        splitViewItem.keyEquivalentModifierMask = [.command, .option]
        tabMenu.addItem(.separator())
        // The saved page items have no default shortcuts; Settings ▸ Keyboard Shortcuts can give them one.
        tabMenu.addItem(withTitle: localized("Go Back to Saved Page"), action: #selector(goBackToSavedPage), keyEquivalent: "")
        tabMenu.addItem(withTitle: localized("Use Current Page as Saved Page"), action: #selector(useCurrentPageAsSavedPage), keyEquivalent: "")
        tabMenu.addItem(withTitle: localized("Edit Saved Address\u{2026}"), action: #selector(editSavedAddress), keyEquivalent: "")
        tabMenu.addItem(.separator())
        let nextTabItem = tabMenu.addItem(withTitle: localized("Next Tab"), action: #selector(nextTab), keyEquivalent: "]")
        nextTabItem.keyEquivalentModifierMask = [.command, .shift]
        let previousTabItem = tabMenu.addItem(withTitle: localized("Previous Tab"), action: #selector(previousTab), keyEquivalent: "[")
        previousTabItem.keyEquivalentModifierMask = [.command, .shift]
        let moveUpItem = tabMenu.addItem(withTitle: localized("Move Tab Up"), action: #selector(moveTabUp), keyEquivalent: String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)))
        moveUpItem.keyEquivalentModifierMask = [.command, .option]
        let moveDownItem = tabMenu.addItem(withTitle: localized("Move Tab Down"), action: #selector(moveTabDown), keyEquivalent: String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)))
        moveDownItem.keyEquivalentModifierMask = [.command, .option]
        // Filled each time it opens (`menuWillOpen(_:)`), so Settings ▸ Keyboard Shortcuts lists none of its items.
        let spaceMoveMenu = NSMenu(title: localized("Move Tab to Space"))
        spaceMoveMenu.autoenablesItems = false
        spaceMoveMenu.delegate = self
        self.spaceMoveMenu = spaceMoveMenu
        tabMenu.addItem(submenu(spaceMoveMenu, title: localized("Move Tab to Space")))
        let siteRulesMenu = SiteRulesMenu(session: session)
        tabMenu.addItem(submenu(siteRulesMenu, title: siteRulesMenu.title))
        tabMenu.addItem(.separator())
        // Each number pressed twice switches to the space of that number instead (`installDoublePressShortcuts`).
        tabNumberItems = (1...8).map { number in
            let item = tabMenu.addItem(withTitle: localized("Select Tab \(number)"), action: #selector(selectTab(_:)), keyEquivalent: String(number))
            item.tag = number
            return item
        }
        tabNumberItems.append(tabMenu.addItem(withTitle: localized("Select Last Tab"), action: #selector(selectLastTab), keyEquivalent: "9"))
        mainMenu.addItem(submenu(tabMenu, title: localized("Tab")))

        let spacesMenu = NSMenu(title: localized("Spaces"))
        let newSpaceItem = spacesMenu.addItem(withTitle: localized("New Space"), action: #selector(newSpace), keyEquivalent: "n")
        newSpaceItem.keyEquivalentModifierMask = [.command, .control]
        let nextSpaceItem = spacesMenu.addItem(withTitle: localized("Next Space"), action: #selector(nextSpace), keyEquivalent: String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)))
        nextSpaceItem.keyEquivalentModifierMask = [.command, .control]
        let previousSpaceItem = spacesMenu.addItem(withTitle: localized("Previous Space"), action: #selector(previousSpace), keyEquivalent: String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)))
        previousSpaceItem.keyEquivalentModifierMask = [.command, .control]
        spacesMenu.addItem(.separator())
        spacesMenu.addItem(withTitle: localized("New Persona\u{2026}"), action: #selector(newPersona), keyEquivalent: "")
        spacesMenu.addItem(withTitle: localized("Rename Persona\u{2026}"), action: #selector(renamePersona), keyEquivalent: "")
        spacesMenu.addItem(withTitle: localized("Delete Persona\u{2026}"), action: #selector(deletePersona), keyEquivalent: "")
        spacesMenu.addItem(withTitle: localized("Merge Persona Into\u{2026}"), action: #selector(mergePersona), keyEquivalent: "")
        mainMenu.addItem(submenu(spacesMenu, title: localized("Spaces")))

        // Filled each time it opens (`menuWillOpen(_:)`). Until then it holds only No Bookmarks, so Settings ▸ Keyboard Shortcuts, which lists the menu bar at launch, lists none of its items.
        let bookmarksMenu = NSMenu(title: localized("Bookmarks"))
        bookmarksMenu.addItem(withTitle: localized("No Bookmarks"), action: nil, keyEquivalent: "")
        bookmarksMenu.delegate = self
        self.bookmarksMenu = bookmarksMenu
        mainMenu.addItem(submenu(bookmarksMenu, title: localized("Bookmarks")))

        // Back and Forward are targeted as Reload Page is: a focused web view answers `goBack:` and `goForward:` itself.
        let historyMenu = NSMenu(title: localized("History"))
        historyMenu.addItem(withTitle: localized("Back"), action: #selector(goBack), keyEquivalent: "[").target = self
        historyMenu.addItem(withTitle: localized("Forward"), action: #selector(goForward), keyEquivalent: "]").target = self
        let homeItem = historyMenu.addItem(withTitle: localized("Home"), action: #selector(goHome), keyEquivalent: "H")
        homeItem.keyEquivalentModifierMask = [.command, .shift]
        historyMenu.addItem(.separator())
        historyMenu.addItem(withTitle: localized("Show All History"), action: #selector(showHistory), keyEquivalent: "y")
        historyMenu.addItem(withTitle: localized("Clear History\u{2026}"), action: #selector(clearHistory), keyEquivalent: "")
        historyMenu.addItem(withTitle: localized("Clear Site Data\u{2026}"), action: #selector(clearSiteData), keyEquivalent: "")
        historyMenu.delegate = self
        self.historyMenu = historyMenu
        mainMenu.addItem(submenu(historyMenu, title: localized("History")))

        let windowMenu = NSMenu(title: localized("Window"))
        windowMenu.addItem(withTitle: localized("Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: localized("Zoom"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: localized("Open in Main Window"), action: #selector(moveToMainWindow), keyEquivalent: "o").keyEquivalentModifierMask = [.command]
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: localized("Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        self.windowMenu = windowMenu
        mainMenu.addItem(submenu(windowMenu, title: localized("Window")))

        // AppKit puts its menu search field in the Help menu, above onboarding, which shows again from here, and the release notes.
        let helpMenu = NSMenu(title: localized("Help"))
        helpMenu.addItem(withTitle: localized("Welcome to Arch"), action: #selector(showOnboarding), keyEquivalent: "")
        // The page's own name, Arch Changes, in every language, as its tab is named.
        helpMenu.addItem(withTitle: "Arch Changes", action: #selector(showWhatsNew), keyEquivalent: "")
        self.helpMenu = helpMenu
        mainMenu.addItem(submenu(helpMenu, title: localized("Help")))
        return mainMenu
    }

    private func submenu(_ menu: NSMenu, title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// Sidebar commands stay in the current private window; otherwise they use the session's regular sidebar target, bringing it forward from behind a small window.
    @discardableResult
    private func frontSidebarTarget() -> BrowserWindowModel {
        if let active = session.activeWindow, active.isPrivate { return active }
        let target = session.sidebarTarget()
        if session.activeWindow?.kind == .small { target.nsWindow?.makeKeyAndOrderFront(nil) }
        return target
    }

    // Page commands act on the active window, and sidebar commands, such as those of the Tab and Spaces menus, on the sidebar target.
    @objc private func newTab() { frontSidebarTarget().showCommandPalette(.newTab) }
    /// A new window shows no tab, so it opens with the new tab palette (open decision 8).
    @objc private func newWindow() { session.openWindow().showCommandPalette(.newTab) }
    @objc private func newPrivateWindow() { session.openPrivateWindow().showCommandPalette(.newTab) }
    /// ⌘W closes the window in front when it is another of the app's windows, such as History, Settings, or the developer tools, not a tab behind it. While such a window shows a sheet, the item is disabled (`showsSheetOfOtherWindow`). A browser window's sheets and popovers leave ⌘W to its tab.
    @objc private func closeTab() {
        if let key = NSApp.keyWindow, session.window(for: key) == nil, key.sheetParent == nil, key.styleMask.contains(.closable) { return key.performClose(nil) }
        session.activeWindow?.closeSelectedTab()
    }

    /// Whether the key window is a sheet, or a sheet on a sheet, of a window that is not a browser window, such as Settings' provider editor or History's Clear History…. The sheet ends through its own buttons, so ⌘W closes neither it, its window, nor a tab behind them.
    private var showsSheetOfOtherWindow: Bool {
        guard var window = NSApp.keyWindow, window.sheetParent != nil else { return false }
        while let parent = window.sheetParent { window = parent }
        return session?.window(for: window) == nil
    }

    @objc private func closeOtherTabs() { session.activeWindow?.closeOtherTabs() }
    /// The tab reopens in the sidebar target, which comes forward from behind a small window.
    @objc private func reopenClosedTab() {
        guard session.activeWindow?.isPrivate != true else { return }
        frontSidebarTarget()
        session.reopenLastClosedTab()
    }
    @objc private func nextTab() { frontSidebarTarget().selectAdjacentTab(forward: true) }
    @objc private func previousTab() { frontSidebarTarget().selectAdjacentTab(forward: false) }
    @objc private func moveTabUp() { frontSidebarTarget().moveSelectedTab(up: true) }
    @objc private func moveTabDown() { frontSidebarTarget().moveSelectedTab(up: false) }
    @objc private func selectTab(_ sender: NSMenuItem) { frontSidebarTarget().selectTab(at: sender.tag - 1) }
    @objc private func selectLastTab() { frontSidebarTarget().selectLastTab() }
    /// Open Location edits the address where the window shows it, so the palette comes out of the address pill as a click on it does.
    @objc private func openLocation() { session.activeWindow?.focusCommandBar(from: .addressPill) }
    // Not named `print(_:)`: windows and views answer that selector first in the responder chain.
    @objc private func printPage() { session.activeWindow?.printPage() }
    @objc private func exportAsPDF() { session.activeWindow?.exportPageAsPDF() }
    @objc private func savePageAs() { session.activeWindow?.savePageAs() }
    @objc private func sharePage() { session.activeWindow?.shareSelectedPage() }
    @objc private func toggleSidebar() { frontSidebarTarget().toggleSidebar() }
    @objc private func collapseAllFolders() { frontSidebarTarget().collapseAllFolders() }
    /// While the window of floating tools is key, ⌥⌘I closes those tools, whichever tab the active window shows.
    @objc private func toggleDeveloperTools() {
        if let devTools = DevToolsDock.floatingDevTools(in: NSApp.keyWindow) { return devTools.close() }
        session.activeWindow?.toggleDeveloperTools()
    }
    /// The tools the device preview command acts on: the floating tools while their window is key, whichever tab the active window shows, otherwise the active window's selected tab's, or nil with none.
    private var devicePreviewTools: (any EngineDevTools)? {
        DevToolsDock.floatingDevTools(in: NSApp.keyWindow) ?? session?.activeWindow?.selectedTab?.webContents.devTools
    }
    /// The device preview of the tools the command acts on, which shows while those tools are open; each tab's tools keep their own, and the tools' own toggle beside Select an Element does the same.
    @objc private func toggleDevicePreview() {
        guard let tools = devicePreviewTools else { return NSSound.beep() }
        DeviceSimulationSettings.forTools(tools).isOn.toggle()
    }
    /// Every window's tools follow the side. So do floating tools whose window is key, also while no window shows their tab: docked, they show once a window selects it.
    @objc private func chooseDevToolsSide(_ sender: NSMenuItem) {
        guard let side = (sender.representedObject as? String).flatMap(DevToolsSide.init(rawValue:)) else { return }
        let floatingDevTools = DevToolsDock.floatingDevTools(in: NSApp.keyWindow)
        DevToolsDockSettings.shared.side = side
        if side != .floating, let floatingDevTools { DevToolsDock.dock(floatingDevTools) }
    }
    @objc private func toggleDownloads() { frontSidebarTarget().toggleLibrary() }
    @objc private func togglePageReader() { session.activeWindow?.togglePageReader() }
    /// The agent panel shows in the active window, a small window included, whose session goes to the space Move to Main Window would use.
    @objc private func newAgentTask() {
        guard agents?.agentModels().isEmpty == false else { return showAgentModelSetup() }
        (session.activeWindow ?? frontSidebarTarget()).showAgentComposer()
    }
    /// An open panel hides, and a draft shows, also once no model is connected.
    /// What the front window's agent panel shows: a session, or the task form.
    private func agentPanelTarget() -> (UUID?, AgentComposerContext?) {
        switch (session?.activeWindow ?? session?.lastMainWindow)?.agentPanel {
        case .session(let id)?: return (id, nil)
        case .composer(let context)?: return (nil, context)
        default: return (nil, nil)
        }
    }

    @objc private func setAgentMode(_ item: NSMenuItem) {
        let (sessionID, composer) = agentPanelTarget()
        agents?.setPanelMode(index: item.tag, session: sessionID, composer: composer)
    }

    @objc private func toggleAgentConversations() {
        let window = session.activeWindow ?? frontSidebarTarget()
        guard window.canToggleAgentPanel else { return showAgentModelSetup() }
        window.toggleAgentConversations()
    }

    @objc private func toggleAgentPanel() {
        let window = session.activeWindow ?? frontSidebarTarget()
        guard window.canToggleAgentPanel else { return showAgentModelSetup() }
        window.toggleAgentPanel()
    }
    /// Leads to the setting that makes an agent model available, as the composer's own setup does: Features while Agent Tasks is off, Providers otherwise.
    private func showAgentModelSetup() {
        let isEnabled = AIService.shared.settings.route(for: .agent).isEnabled
        PreferencesWindowController.shared.showAgentModelSettings(isEnabled ? .providers : .features)
    }
    /// The agents' service pauses the agent hooks too (`AgentService.didStopAll`).
    @objc private func stopAllAgents() {
        agents?.stopAllAgents()
    }
    @objc private func reload() { session.activeWindow?.reload() }
    @objc private func stopLoading() { session.activeWindow?.stopLoading() }
    /// Named for what it first did: Settings ▸ Keyboard Shortcuts keeps a shortcut under the action's name.
    @objc private func startPictureInPicture() {
        guard let window = session.activeWindow, let tab = window.selectedTab else { return NSSound.beep() }
        window.togglePictureInPicture(tab)
    }
    @objc private func zoomIn() { session.activeWindow?.zoomIn() }
    @objc private func zoomOut() { session.activeWindow?.zoomOut() }
    @objc private func resetZoom() { session.activeWindow?.resetZoom() }
    /// Find searches the library's visible history before falling back to the page.
    @objc private func showFindBar() {
        if session.activeWindow?.focusLibraryHistorySearch() == true { return }
        session.activeWindow?.showFindBar()
    }
    @objc private func findNext() { session.activeWindow?.findNext() }
    @objc private func findPrevious() { session.activeWindow?.findPrevious() }
    /// Chromium's view answers Paste and Match Style itself. A WebKit page and AppKit's text views name the command `pasteAsPlainText:`, so it reaches them under that name.
    @objc private func pasteAndMatchStyle(_ sender: Any?) {
        NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: sender)
    }
    @objc private func goBack() { session.activeWindow?.goBack() }
    @objc private func goForward() { session.activeWindow?.goForward() }
    @objc private func goHome() { session.activeWindow?.goHome() }
    /// Uses the existing history scopes in a card over the browser window, without opening another window.
    @objc private func clearHistory() {
        let target = session.historyTarget()
        guard let window = target.nsWindow else { return }
        window.makeKeyAndOrderFront(nil)
        target.confirmClearHistory()
    }
    @objc private func clearSiteData() { session.activeWindow?.confirmClearSiteData() }

    @objc private func showHistory() {
        let target = session.historyTarget()
        target.showHistoryInLibrary()
        target.nsWindow?.makeKeyAndOrderFront(nil)
    }

    /// Fills the Bookmarks menu for the sidebar target, and lists the active window's selected tab's previous ten pages, most recent first, between Forward and Show All History. Both are made when their menu opens rather than in `menuNeedsUpdate(_:)`, which AppKit also calls to search the menu for each key equivalent the user presses; their items have no key equivalents.
    func menuWillOpen(_ menu: NSMenu) {
        if menu === bookmarksMenu, let session { return fillBookmarks(menu, with: session.activeWindow?.isPrivate == true ? [.noBookmarks] : session.bookmarkMenuEntries) }
        if menu === spaceMoveMenu { return fillSpaceMoves(menu) }
        guard menu === historyMenu else { return }
        for item in menu.items where item.tag == Self.recentPageTag { menu.removeItem(item) }
        let activeWindow = session?.activeWindow
        let pages = activeWindow?.recentBackItems(limit: 10) ?? []
        guard !pages.isEmpty, let tabID = activeWindow?.selectedTabID, let separator = menu.items.firstIndex(where: \.isSeparatorItem) else { return }
        var index = separator + 1
        let header = NSMenuItem.sectionHeader(title: localized("This Tab"))
        header.tag = Self.recentPageTag
        menu.insertItem(header, at: index)
        index += 1
        for page in pages {
            let fullTitle = page.title.isEmpty ? page.url.host ?? page.url.absoluteString : page.title
            let title = fullTitle.count > Self.recentPageTitleLength ? String(fullTitle.prefix(Self.recentPageTitleLength - 1)) + "\u{2026}" : fullTitle
            let item = NSMenuItem(title: title, action: #selector(goToRecentPage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = RecentPage(tabID: tabID, item: page)
            item.toolTip = [fullTitle, page.url.absoluteString].joined(separator: "\n")
            item.tag = Self.recentPageTag
            menu.insertItem(item, at: index)
            index += 1
        }
        let end = NSMenuItem.separator()
        end.tag = Self.recentPageTag
        menu.insertItem(end, at: index)
    }

    /// While ⌘Z reopens closed tabs (`installUndoCloseShortcut()`), Edit ▸ Undo is Undo Close Tab, so that choosing it does what pressing its shortcut does; otherwise it undoes in the first responder. AppKit calls this before the Edit menu shows and before it searches the menu for a key equivalent. The key monitor compares only the item's shortcut, which this leaves alone.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === editMenu, let undoItem else { return }
        if session?.activeWindow?.isPrivate != true, (session?.undoableCloseCount ?? 0) > 0 {
            undoItem.title = localized("Undo Close Tab")
            undoItem.target = self
            undoItem.action = #selector(reopenClosedTab)
        } else {
            undoItem.title = localized("Undo")
            undoItem.target = nil
            undoItem.action = Selector(("undo:"))
        }
    }

    /// A space Tab ▸ Move Tab to Space lists, for the tab it was filled for.
    private struct SpaceMove {
        let tabID: UUID
        let spaceID: UUID
    }

    /// New Space in Tab ▸ Move Tab to Space, for the tab it was filled for and the Persona whose section it ends.
    private struct NewSpaceMove {
        let tabID: UUID
        let personaID: Persona.ID
    }

    /// Lists Move to Space for the sidebar target's selected tab, as its row's context menu does (`MoveToSpaceMenu`): each Persona's spaces with their symbols under the Persona's name while there are several, the tab's own space checked and disabled, New Space with a plus below a separator at the end of each Persona's part, and the spaces of a Persona that refuses the tab disabled with the reason as their tooltip. Without a tab that a menu moves, such as a favorite's, it holds one disabled item.
    private func fillSpaceMoves(_ menu: NSMenu) {
        menu.removeAllItems()
        let tab = session?.activeWindow?.isPrivate == true ? nil : session?.lastMainWindow?.selectedTab
        guard let session, let tab, let currentSpaceID = tab.spaceID, case let sections = session.spaceMoveSections(forTab: tab), !sections.isEmpty else {
            menu.addItem(withTitle: localized("No Tab to Move"), action: nil, keyEquivalent: "").isEnabled = false
            return
        }
        for (index, section) in sections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            if let title = section.title { menu.addItem(.sectionHeader(title: title)) }
            for space in section.spaces {
                let item = NSMenuItem(title: space.name, action: #selector(moveTabToSpace(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = SpaceMove(tabID: tab.id, spaceID: space.id)
                item.image = NSImage(systemSymbolName: space.symbol, accessibilityDescription: nil)
                if space.id == currentSpaceID {
                    item.state = .on
                    item.isEnabled = false
                } else {
                    item.isEnabled = section.refusalHelp == nil
                    item.toolTip = section.refusalHelp
                }
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let newSpace = NSMenuItem(title: localized("New Space"), action: #selector(moveTabToNewSpace(_:)), keyEquivalent: "")
            newSpace.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)
            newSpace.target = self
            newSpace.representedObject = NewSpaceMove(tabID: tab.id, personaID: section.personaID)
            newSpace.isEnabled = section.refusalHelp == nil
            newSpace.toolTip = section.refusalHelp
            menu.addItem(newSpace)
        }
    }

    /// The sidebar target shows the tab's new space with the tab selected, as the tab row's Move to Space does.
    @objc private func moveTabToSpace(_ sender: NSMenuItem) {
        guard let move = sender.representedObject as? SpaceMove else { return }
        session.moveTab(move.tabID, toSpace: move.spaceID, windowsFollow: false, activating: session.lastMainWindow)
    }

    @objc private func moveTabToNewSpace(_ sender: NSMenuItem) {
        guard let move = sender.representedObject as? NewSpaceMove else { return }
        session.moveTabToNewSpace(move.tabID, in: move.personaID, activating: session.lastMainWindow)
    }

    @objc private func goToRecentPage(_ sender: NSMenuItem) {
        guard let page = sender.representedObject as? RecentPage else { return }
        session.activeWindow?.go(to: page.item, inTab: page.tabID)
    }

    /// A History menu page and its original tab.
    private final class RecentPage {
        let tabID: UUID
        let item: any EngineBackForwardListItem

        init(tabID: UUID, item: any EngineBackForwardListItem) {
            self.tabID = tabID
            self.item = item
        }
    }

    /// Replaces the menu's items with the entries, each space and folder as a submenu. The Bookmarks menu is built like the History menu's pages, when it opens, and its items have no key equivalents.
    private func fillBookmarks(_ menu: NSMenu, with entries: [BookmarkMenu.Entry]) {
        menu.removeAllItems()
        for entry in entries {
            switch entry {
            case .heading(let title):
                menu.addItem(.sectionHeader(title: title))
            case .favorite(let id, let title, let url):
                menu.addItem(bookmarkItem(title: title, url: url, choice: .favorite(id)))
            case .tab(let id, let title, let url):
                menu.addItem(bookmarkItem(title: title, url: url, choice: .tab(id)))
            case .submenu(let title, let entries):
                let folderMenu = NSMenu(title: title)
                fillBookmarks(folderMenu, with: entries)
                menu.addItem(submenu(folderMenu, title: title))
            case .divider:
                menu.addItem(.separator())
            case .noBookmarks:
                menu.addItem(withTitle: localized("No Bookmarks"), action: nil, keyEquivalent: "")
            }
        }
    }

    private func bookmarkItem(title: String, url: URL?, choice: BookmarkMenu.Choice) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(openBookmark(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = choice
        item.toolTip = url?.absoluteString
        return item
    }

    @objc private func openBookmark(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? BookmarkMenu.Choice else { return }
        session.openBookmark(choice)
    }
    @objc private func togglePinned() { frontSidebarTarget().selectedTab.map(session.togglePinned) }
    @objc private func addFavorite() { session.activeWindow?.selectedTab.map(session.addFavorite) }
    @objc private func openInSplitView() { frontSidebarTarget().openSelectedTabInSplitView() }
    // The saved page items act on the sidebar target's selected tab, a pinned tab or a favorite's tab.
    @objc private func goBackToSavedPage() { frontSidebarTarget().goBackToSavedPage() }
    @objc private func useCurrentPageAsSavedPage() { frontSidebarTarget().useCurrentPageAsSavedPage() }
    @objc private func editSavedAddress() { frontSidebarTarget().promptToEditSavedAddress() }
    @objc private func newSpace() { frontSidebarTarget().addSpace() }
    @objc private func nextSpace() { frontSidebarTarget().switchToAdjacentSpace(forward: true) }
    @objc private func previousSpace() { frontSidebarTarget().switchToAdjacentSpace(forward: false) }
    // The Persona items ask with a sheet on the sidebar target and act on its Persona.
    @objc private func newPersona() { frontSidebarTarget().promptForNewPersona() }
    @objc private func renamePersona() {
        let target = frontSidebarTarget()
        target.promptToRenamePersona(target.personaID)
    }
    @objc private func deletePersona() {
        let target = frontSidebarTarget()
        target.confirmDeletePersona(ofSpace: target.currentSpace)
    }
    @objc private func mergePersona() {
        let target = frontSidebarTarget()
        target.confirmMergePersona(ofSpace: target.currentSpace)
    }
    @objc private func moveToMainWindow() {
        guard let window = session.activeWindow, window.kind == .small else { return }
        session.moveToMainWindow(window)
    }

    // MARK: Appearance

    // Not named `setAppearance(_:)`: `NSApplication` answers that selector first in the responder chain and would take the menu item as its appearance.
    @objc private func chooseAppearance(_ sender: NSMenuItem) {
        let setting = (sender.representedObject as? String).flatMap(AppearanceSetting.init(rawValue:)) ?? .system
        UserDefaults.standard.set(setting.rawValue, forKey: AppearanceSetting.defaultsKey)
        NSApp.appearance = setting.appearance
    }

    /// Validates menu commands against the current page and window.
    /// The Appearance checkmark follows the stored value, which Settings can change. Only an app bundle can become the default browser.
    /// Developer tools need a capable engine or a floating tools window, which the Developer menu then controls.
    /// Zoom and capture need a selected tab uncovered by an internal page or preview.
    /// Print needs a front page, no pending prompt on its tab, and no sheet on its window. Share needs a page.
    /// Home needs a home page for the current space and no internal page or preview.
    /// Split View needs a selected tab that can open as a pane and has no internal page over it.
    /// Toggles name their next action. Page commands use the active window; sidebar commands use the last main window.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let activeWindow = session?.activeWindow
        // While a window card asks about the window that the commands act on, they wait; commands for the app or another window go on.
        if let action = item.action, !WindowCards.allowsCommand(action, on: activeWindow?.nsWindow, windowIndependent: Self.windowIndependentActions) {
            return false
        }
        // Reopening acts on the sidebar target, so from a small window it waits for that window's card too, which ⌘Z's monitor leaves to this check.
        if item.action == #selector(reopenClosedTab), WindowCards.isShowing(on: session?.lastMainWindow?.nsWindow) { return false }
        if activeWindow?.isPrivate == true {
            let unavailable: [Selector] = [#selector(newSpace), #selector(nextSpace), #selector(previousSpace),
                #selector(newPersona), #selector(renamePersona), #selector(deletePersona), #selector(mergePersona),
                #selector(togglePinned), #selector(addFavorite), #selector(openInSplitView), #selector(moveTabUp), #selector(moveTabDown),
                #selector(goBackToSavedPage), #selector(useCurrentPageAsSavedPage), #selector(editSavedAddress),
                #selector(toggleDownloads), #selector(reopenClosedTab),
                #selector(goHome), #selector(importBookmarksAndHistory), #selector(importFromBrowser)]
            if let action = item.action, unavailable.contains(action) { return false }
            if item.action == #selector(nextTab) || item.action == #selector(previousTab) || item.action == #selector(closeOtherTabs) {
                return activeWindow?.selectedTab != nil
            }
        }
        if item.action == #selector(zoomIn) || item.action == #selector(zoomOut) || item.action == #selector(resetZoom) {
            return activeWindow?.canZoom == true
        }
        if item.action == #selector(captureViewport) || item.action == #selector(captureFullPage) || item.action == #selector(captureRegion) {
            return activeWindow?.canCapture == true
        }
        if item.action == #selector(printPage) || item.action == #selector(exportAsPDF) {
            return activeWindow?.canPrint == true
        }
        if item.action == #selector(savePageAs) { return activeWindow?.canSavePageAs == true }
        if item.action == #selector(startPictureInPicture) {
            guard let activeWindow, let tab = activeWindow.selectedTab else { return false }
            return activeWindow.canTogglePictureInPicture(tab)
        }
        if item.action == #selector(chooseAppearance(_:)) {
            item.state = (item.representedObject as? String) == AppearanceSetting.current.rawValue ? .on : .off
        }
        if item.action == #selector(setAsDefaultBrowser) {
            return DefaultBrowser.canBecomeDefault && !DefaultBrowser.isDefault
        }
        if item.action == #selector(chooseDevToolsSide(_:)) {
            item.state = (item.representedObject as? String) == DevToolsDockSettings.shared.side.rawValue ? .on : .off
            return DevToolsDock.floatingDevTools(in: NSApp.keyWindow) != nil || activeWindow?.canChooseDevToolsSide == true
        }
        if item.action == #selector(toggleDevicePreview) {
            let tools = devicePreviewTools
            item.state = DeviceSimulationSettings.forTools(tools).isOn ? .on : .off
            return tools != nil
        }
        if item.action == #selector(toggleDeveloperTools) {
            let actsOnFloatingTools = DevToolsDock.floatingDevTools(in: NSApp.keyWindow) != nil
            item.title = actsOnFloatingTools || activeWindow?.isShowingDeveloperTools == true ? localized("Hide Developer Tools") : localized("Show Developer Tools")
            return actsOnFloatingTools || activeWindow?.canShowDeveloperTools == true
        }
        if item.action == #selector(sharePage) {
            return activeWindow?.canShareSelectedPage == true
        }
        if item.action == #selector(goHome) {
            return activeWindow?.canGoHome == true
        }
        // As the sidebar's buttons, Back, Forward, Reload Page, and Stop Loading need a page to act on, the preview's while the panel shows.
        if item.action == #selector(addFavorite) { return activeWindow?.selectedTab.map(session.canAddFavorite) == true }
        if item.action == #selector(goBack) { return activeWindow?.canGoBack == true }
        if item.action == #selector(goForward) { return activeWindow?.canGoForward == true }
        if item.action == #selector(reload) { return activeWindow?.canReload == true }
        if item.action == #selector(stopLoading) { return activeWindow?.isLoadingPage == true }
        // These commands work on the selected tab's place in its space's list. A favorite's tab is in no list. Pin Tab names what it will do, as the tab row's context menu does.
        if item.action == #selector(togglePinned) || item.action == #selector(moveTabUp) || item.action == #selector(moveTabDown)
            || item.action == #selector(nextTab) || item.action == #selector(previousTab) {
            if item.action == #selector(togglePinned) { item.title = session?.lastMainWindow?.selectedTab?.isPinned == true ? localized("Remove from Favorite Tabs") : localized("Add to Favorite Tabs") }
            return session?.lastMainWindow?.selectedTab?.spaceID != nil
        }
        // The sidebar and library toggles name what they will do, for the sidebar target, which they act on. With the sidebar hidden, the library always opens.
        if item.action == #selector(toggleSidebar) {
            let window = activeWindow?.isPrivate == true ? activeWindow : session?.lastMainWindow
            item.title = window?.isSidebarVisible == false ? localized("Show Sidebar") : localized("Hide Sidebar")
        }
        if item.action == #selector(collapseAllFolders) {
            let window = activeWindow?.isPrivate == true ? activeWindow : session?.lastMainWindow
            return window?.canCollapseAllFolders == true
        }
        if item.action == #selector(toggleDownloads) {
            let window = session?.lastMainWindow
            item.title = window?.isSidebarVisible == true && window?.isLibraryVisible == true ? localized("Hide Library") : localized("Show Library")
        }
        // History search filters its list rather than selecting next and previous page matches.
        if item.action == #selector(findNext) || item.action == #selector(findPrevious) {
            return activeWindow?.isShowingLibraryHistory != true
        }
        // Chromium's view answers the item before it reaches the app, so here it needs a web view or text view that answers `pasteAsPlainText:`.
        if item.action == #selector(pasteAndMatchStyle(_:)) {
            return NSApp.target(forAction: #selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: item) != nil
        }
        if item.action == #selector(closeTab) {
            return !showsSheetOfOtherWindow
        }
        // A small window has no other tabs.
        if item.action == #selector(closeOtherTabs) {
            return activeWindow?.kind == .main && activeWindow?.selectedTab?.spaceID != nil
        }
        if item.action == #selector(moveToMainWindow) {
            return activeWindow?.kind == .small
        }
        // The Persona items ask with a sheet on the sidebar target, so they wait while that window shows another sheet; without a main window, New and Rename open one. The default Persona stays.
        if item.action == #selector(newPersona) || item.action == #selector(renamePersona) {
            return session?.lastMainWindow?.canShowPersonaSheet ?? true
        }
        if item.action == #selector(deletePersona) {
            guard let session, let window = session.lastMainWindow else { return false }
            return window.canShowPersonaSheet && session.canDeletePersona(window.personaID)
        }
        if item.action == #selector(mergePersona) {
            guard let session, let window = session.lastMainWindow else { return false }
            return window.canShowPersonaSheet && !session.personaMergeTargets(for: window.personaID).isEmpty
        }
        if item.action == #selector(openInSplitView) {
            return session?.lastMainWindow?.canOpenSelectedTabInSplitView == true
        }
        // Go Back needs a tab off its saved page with no internal page or preview over it, Use Current Page a page to save, and Edit Saved Address a pinned tab and no other sheet on its window.
        if item.action == #selector(goBackToSavedPage) {
            return session?.lastMainWindow?.canGoBackToSavedPage == true
        }
        if item.action == #selector(useCurrentPageAsSavedPage) {
            return session?.lastMainWindow?.canUseCurrentPageAsSavedPage == true
        }
        if item.action == #selector(editSavedAddress) {
            return session?.lastMainWindow?.canEditSavedAddress == true
        }
        // Clearing site data needs a web page in front, no prompt waiting on its tab, and no sheet on its window.
        if item.action == #selector(clearSiteData) {
            return activeWindow?.canClearSiteData == true
        }
        // The page reader stays out of the menu until a provider can serve it, and opens only over a tab no internal page covers.
        if item.action == #selector(togglePageReader) {
            item.isHidden = !PageAssistant.isReaderAvailable
            item.title = activeWindow?.isPageReaderVisible == true ? localized("Hide Page Reader") : localized("Show Page Reader")
            return activeWindow?.canTogglePageReader == true
        }
        if item.action == #selector(toggleAgentConversations) {
            let window = activeWindow ?? session?.lastMainWindow
            item.title = window?.agentPanel != nil && window?.showsAgentConversations == true ? localized("Hide Earlier Agent Tasks") : localized("Show Earlier Agent Tasks")
            return agents?.agentModels().isEmpty != false || window?.canToggleAgentPanel == true
        }
        if item.action == #selector(toggleAgentPanel) {
            let window = activeWindow ?? session?.lastMainWindow
            item.title = window?.agentPanel != nil ? localized("Hide Agent Panel") : localized("Show Agent Panel")
            item.isHidden = false
            return agents?.agentModels().isEmpty != false || window?.canToggleAgentPanel == true
        }
        if item.action == #selector(setAgentMode(_:)) {
            let (sessionID, composer) = agentPanelTarget()
            let current = agents?.panelModeIndex(session: sessionID, composer: composer)
            item.state = current == item.tag ? .on : .off
            return current != nil
        }
        if item.action == #selector(newAgentTask) {
            item.isHidden = false
            return true
        }
        if item.action == #selector(stopAllAgents) {
            // It also disconnects outside clients that are connected without a call running.
            return agents.map { $0.isAnyAgentActing || !$0.connectedClients.isEmpty } ?? false
        }
        // Both imports wait while another import runs or the last main window shows a sheet, and open a main window when none is open. They touch no tab, so an internal page does not disable them.
        if item.action == #selector(importBookmarksAndHistory) || item.action == #selector(importFromBrowser) {
            guard let window = session?.lastMainWindow?.nsWindow else { return true }
            return importController.canImport(in: window)
        }
        return true
    }

    @objc private func showSettings() { PreferencesWindowController.shared.show() }

    // MARK: Capture

    @objc private func captureViewport() { session.activeWindow?.captureViewport() }
    @objc private func captureFullPage() { session.activeWindow?.captureFullPage() }
    @objc private func captureRegion() { session.activeWindow?.beginRegionCapture() }

    // MARK: Page fullscreen

    /// A page that fills its window in fullscreen leaves it on Escape in that window, as in full browsers. WebKit shows fullscreen in its own window and handles Escape itself. While the region capture overlay is up, Escape cancels the capture first. While the page composes text, Escape goes to the input method.
    private func installFullscreenEscape() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
                  (event.window?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true,
                  let windowModel = self?.session?.window(for: event.window), windowModel.fullscreenTabID != nil, windowModel.regionCaptureTabID == nil else { return event }
            windowModel.exitPageFullscreen()
            return nil
        }
    }

    // MARK: Undo close

    /// Edit ▸ Undo's shortcut, ⌘Z unless Settings ▸ Keyboard Shortcuts changed it, reopens the tabs the user just closed, newest first, until the user presses a different key or clicks in the page. It runs before the focused page can handle the shortcut as its own undo. The monitor reads each item's shortcut when a key is pressed, so it follows changes in Settings ▸ Keyboard Shortcuts.
    private func installUndoCloseShortcut() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let session = self.session, session.activeWindow?.isPrivate != true, session.undoableCloseCount > 0 else { return event }
            let pressed = KeyShortcut(event: event)
            if pressed != nil, pressed == self.undoItem.flatMap(KeyShortcut.init(menuItem:)) {
                guard !WindowCards.isShowing(on: session.activeWindow?.nsWindow),
                      !WindowCards.isShowing(on: session.lastMainWindow?.nsWindow) else { return event }
                self.reopenClosedTab()
                CommandKeyState.shared.noteCommandUse()
                return nil
            }
            // Closing and reopening tabs keep the count. Any other key, whether typing or a shortcut such as ⌘V, makes the shortcut undo where the user works.
            let closesOrReopens = pressed != nil && self.closingItems.contains { KeyShortcut(menuItem: $0) == pressed }
            if !closesOrReopens { session.forgetUndoableCloses() }
            return event
        }
        // A left or right click in the page of a window's selected tab can start an edit there, such as choosing a spelling suggestion, so ⌘Z then undoes in the page. The user acts in a page on the window's screen, also in a pane of its split view that a click is about to select, with any click that reaches the page, not one on a card or another view over it, and with Return, Enter, or Space while the page has the keys, which activate its focused link or button; each act lets that page start one more download without asking (`PageDownloadGate`).
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let session = self?.session, let windowModel = session.window(for: event.window) else { return event }
            if event.type == .keyDown {
                windowModel.tabOnScreen(activatedBy: event)?.userDidActInPage()
            } else if let tab = windowModel.tabOnScreen(at: event) {
                if tab === windowModel.selectedTab, event.type != .otherMouseDown { session.forgetUndoableCloses() }
                tab.userDidActInPage()
            }
            // A download that the click starts, or that the context menu of a right click starts, flies from it, also from a popup in Peek.
            if event.type != .keyDown { windowModel.recordPageClick(event) }
            return event
        }
        // The mouse's back button over the selected page acts as Back on both engines, which also closes a tab that a page opened and that has no earlier page (`BrowserWindowModel.goBackOnBackButton(_:)`).
        NSEvent.addLocalMonitorForEvents(matching: .otherMouseUp) { [weak self] event in
            guard let windowModel = self?.session?.window(for: event.window), windowModel.goBackOnBackButton(event) else { return event }
            return nil
        }
    }

    /// Edit ▸ Find…, whose shortcut Settings ▸ Keyboard Shortcuts can change.
    private var findItem: NSMenuItem?
    /// Tab ▸ Select Tab 1 through 8 and Select Last Tab, whose shortcuts pressed twice switch spaces.
    private var tabNumberItems: [NSMenuItem] = []
    private var shortcutPresses = DoublePressCounter()
    /// Find's first press, held while a second may follow, and the timer that lets it go.
    private var heldPress: NSEvent?
    private var heldTimer: Timer?
    /// Counts Find's first presses, so that a magnifier left waiting for an earlier press's hand-back does not drop a later one.
    private var findPresses = 0
    /// The window whose find bar shows collapsed while Find's first press is held.
    private weak var findPendingWindow: BrowserWindowModel?
    /// The window a tab number's first press acted on, which the same number pressed again undoes and moves to that space.
    private weak var numberPressWindow: BrowserWindowModel?
    /// Set while a held press goes on to its target, so the monitor lets it pass.
    private var isReleasingPress = false
    /// The timestamp of the last press let go, which passes again when WebKit hands it back unhandled, possibly much later.
    private var releasedTimestamp: TimeInterval?
    /// The last of these shortcuts pressed, which a second press must match.
    private var lastShortcut: DoublePressShortcut?

    /// The shortcuts that mean something else pressed twice.
    private enum DoublePressShortcut: Equatable {
        /// Find's shortcut, twice: New Agent Task.
        case find
        /// A tab number's shortcut, twice: the space of that number (9, the last).
        case number(Int)
    }

    /// The shortcut `event` presses, matched as the menu matches it, by the character the keyboard layout gives the key, so a shortcut changed in Settings ▸ Keyboard Shortcuts follows.
    private func doublePressShortcut(of event: NSEvent) -> DoublePressShortcut? {
        guard let pressed = KeyShortcut(event: event) else { return nil }
        if findItem.flatMap(KeyShortcut.init(menuItem:)) == pressed { return .find }
        if let index = tabNumberItems.firstIndex(where: { KeyShortcut(menuItem: $0) == pressed }) { return .number(index + 1) }
        return nil
    }

    /// Find's shortcut, ⌘F unless the user changed it, pressed twice within `DoublePressCounter.interval` opens New Agent Task, without Find; a tab number's shortcut, ⌘1 through ⌘9, pressed twice switches to the space of that number. Neither waits to show what the first press does: Find's first press shows the find bar collapsed to its magnifier at once and holds the press that long for a second, then goes on to its target, the page included, as if it had just been pressed, and the bar grows from its magnifier; another key down meanwhile lets it go first. A number's first press selects its tab at once, and the second undoes that before it switches spaces. WebKit hands a key its page leaves unhandled back through `NSApp.sendEvent`, so the monitor can see one press twice; the counter counts it once.
    private func installDoublePressShortcuts() {
        // Releasing Command resets the numbering, so a number pressed after it counts as a first press.
        CommandKeyState.shared.willReleaseCommand = { [weak self] in
            guard let self, case .number = lastShortcut else { return }
            shortcutPresses.reset()
            lastShortcut = nil
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !isReleasingPress, event.timestamp != releasedTimestamp else { return event }
            guard let shortcut = doublePressShortcut(of: event), !event.isARepeat,
                  !WindowCards.isShowing(on: (session.activeWindow ?? session.lastMainWindow)?.nsWindow) else {
                releaseHeldPress()
                shortcutPresses.reset()
                lastShortcut = nil
                return event
            }
            // Another of these shortcuts lets the held one go and counts as a first press itself.
            if let lastShortcut, lastShortcut != shortcut {
                releaseHeldPress()
                shortcutPresses.reset()
            }
            switch shortcutPresses.press(at: event.timestamp) {
            case .seenAgain:
                return event
            case .first:
                releaseHeldPress()
                lastShortcut = shortcut
                switch shortcut {
                case .find:
                    heldPress = event
                    findPresses += 1
                    findPendingWindow = session.activeWindow
                    findPendingWindow?.setFindPending(true)
                    heldTimer = Timer.scheduledTimer(withTimeInterval: DoublePressCounter.interval, repeats: false) { [weak self] _ in
                        MainActor.assumeIsolated {
                            self?.shortcutPresses.reset()
                            self?.lastShortcut = nil
                            self?.releaseHeldPress()
                        }
                    }
                    return nil
                case .number:
                    // The menu selects the tab at once; the window it acts on is kept for a second press.
                    numberPressWindow = frontSidebarTarget()
                    if WindowCards.isShowing(on: numberPressWindow?.nsWindow) {
                        shortcutPresses.reset()
                        lastShortcut = nil
                        numberPressWindow = nil
                    }
                    return event
                }
            case .second:
                heldTimer?.invalidate()
                heldTimer = nil
                heldPress = nil
                lastShortcut = nil
                switch shortcut {
                case .find:
                    findPendingWindow?.setFindPending(false)
                    findPendingWindow = nil
                    // With the agent panel open, the double press takes the keyboard to it, or closes a panel that has it.
                    if let window = session.activeWindow, window.agentPanel != nil {
                        window.focusOrHideAgentPanel()
                    } else {
                        newAgentTask()
                    }
                case .number(let number):
                    let window = numberPressWindow ?? frontSidebarTarget()
                    numberPressWindow = nil
                    guard !WindowCards.isShowing(on: window.nsWindow) else { return event }
                    window.undoLastNumberShortcut()
                    window.switchToSpace(numbered: number)
                }
                return nil
            }
        }
    }

    /// Sends the held first press on to its window, where the menu or the page handles it as usual, and drops the collapsed find bar unless Find opened the bar from it.
    private func releaseHeldPress() {
        heldTimer?.invalidate()
        heldTimer = nil
        guard let event = heldPress else { return }
        heldPress = nil
        releasedTimestamp = event.timestamp
        isReleasingPress = true
        defer { isReleasingPress = false }
        NSApp.sendEvent(event)
        // A focused page sees the press first and hands it back to the menu a moment later, so the magnifier waits for Find to grow it into the bar rather than leaving now and making the bar open anew. It leaves on its own if nothing opens the bar, as when the page keeps the press.
        guard let window = findPendingWindow else { return }
        findPendingWindow = nil
        let press = findPresses
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.findHandBackWait) { [weak self, weak window] in
            // A later first press shows its own magnifier, which this one leaves alone.
            guard let self, findPresses == press else { return }
            window?.setFindPending(false)
        }
    }

    /// How long the find bar's magnifier waits for a press the page hands back before Find opens the bar.
    private static let findHandBackWait: TimeInterval = 0.6

    // MARK: Tab switcher

    /// ⌃Tab in a main window opens that window's switcher on the tab selected before the current one. While Control stays down, Tab moves to the next less recent tab and ⇧Tab moves back; releasing Control selects the highlighted tab, and Escape closes the switcher without switching. Another key also closes it and goes on as usual. The monitors run before a focused page sees the keys.
    private func installTabSwitcher() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let session = self?.session else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            if event.keyCode == 48, modifiers == .control || modifiers == [.control, .shift], let windowModel = session.window(for: event.window), windowModel.kind == .main {
                guard !WindowCards.isShowing(on: windowModel.nsWindow) else { return event }
                let backward = modifiers.contains(.shift)
                if windowModel.isTabSwitcherVisible {
                    windowModel.moveTabSwitcherHighlight(backward: backward)
                } else {
                    windowModel.showTabSwitcher(backward: backward)
                }
                return nil
            }
            let switching = session.windows.filter(\.isTabSwitcherVisible)
            guard !switching.isEmpty else { return event }
            switching.forEach { $0.cancelTabSwitcher() }
            return event.keyCode == 53 ? nil : event
        }
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            if let session = self?.session, !event.modifierFlags.contains(.control) {
                for window in session.windows where window.isTabSwitcherVisible {
                    if WindowCards.isShowing(on: window.nsWindow) { window.cancelTabSwitcher() }
                    else { window.commitTabSwitcher() }
                }
            }
            return event
        }
        // A click also closes it. Monitors see no keys while a menu tracks, so a Control-click's context menu could otherwise hide Control's release.
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.session?.windows.forEach { $0.cancelTabSwitcher() }
            return event
        }
        // The app receives no key events while inactive, so it cannot see Control's release in another app.
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.session?.windows.forEach { $0.cancelTabSwitcher() } }
        }
    }

    // MARK: Shortcuts

    /// Applies the shortcuts chosen in Settings ▸ Keyboard Shortcuts to the menu bar and registers the global shortcut.
    private func installShortcuts() {
        let shortcuts = ShortcutSettings.shared
        shortcuts.onGlobalShortcut = { [weak self] in self?.openNewTabFromAnyApp() }
        if let menuBar = NSApp.mainMenu { shortcuts.manage(menuBar) }
    }

    /// The Plugins menu changes with the active window's Persona and its plugins, so the shortcut settings list its items each time they change.
    private func installPluginsMenu() {
        guard let menuBar = NSApp.mainMenu, let windowMenu else { return }
        let pluginsMenu = PluginsMenu(session: session)
        pluginsMenu.install(in: menuBar, before: windowMenu)
        self.pluginsMenu = pluginsMenu
    }

    /// The global shortcut brings the sidebar target forward, out of the Dock if it is minimized, and opens the new tab palette in it.
    private func openNewTabFromAnyApp() {
        guard let session else { return }
        NSApp.activate(ignoringOtherApps: true)
        let target = frontSidebarTarget()
        if let window = target.nsWindow {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
        target.showCommandPalette(.newTab)
    }

    // MARK: Tab close log

    private lazy var closeLogWindow = TabCloseLogWindowController(log: session.closeLog, startLog: session.engineStartLog)

    @objc private func showTabCloseLog() { closeLogWindow.show() }

    // MARK: Import

    private lazy var importController = ImportController(session: session)

    @objc private func importBookmarksAndHistory() {
        guard session.activeWindow?.isPrivate != true else { return }
        guard let window = frontSidebarTarget().nsWindow else { return }
        importController.chooseFiles(in: window)
    }

    @objc private func importFromBrowser() {
        guard session.activeWindow?.isPrivate != true else { return }
        guard let window = frontSidebarTarget().nsWindow else { return }
        importController.importFromBrowser(in: window)
    }

    // MARK: Onboarding

    /// Whether the onboarding that shows was shown at launch as a first run, not reopened from Help ▸ Welcome to Arch.
    private var onboardingIsFirstRun = false

    /// Onboarding's import step shows File ▸ Import from Browser…'s sheet on its own window. Its end opens the agent panel's new task in the sidebar target and then asks once to become the default browser; the end of a first run's onboarding also opens the setup suggestions' window.
    private lazy var onboarding = makeOnboarding()

    private func makeOnboarding() -> OnboardingWindowController {
        var actions = OnboardingActions(
            importFromBrowser: { [weak self] window in self?.importController.importFromBrowser(in: window) },
            importState: importController.$browserImportState.eraseToAnyPublisher(),
            cancelImport: { [weak self] in self?.importController.cancelBrowserImport() },
            findShortcut: { [weak self] in self?.findItem.flatMap(KeyShortcut.init(menuItem:))?.displayName ?? "\u{2318}F" },
            didFinish: { [weak self] in
                guard let self else { return }
                if onboardingIsFirstRun {
                    onboardingIsFirstRun = false
                    AgentSetupSuggestionWindow().open(at: Date())
                }
                frontSidebarTarget().showAgentComposer()
                promptForDefaultBrowserIfNeeded()
            })
        actions.importBusy = importController.$isImporting.eraseToAnyPublisher()
        return OnboardingWindowController(session: session, actions: actions)
    }

    @objc private func showOnboarding() { onboarding.show() }

    /// Help ▸ Arch Changes: the release notes on the Arch website (`whats-new://`) in the sidebar target's tab that shows them, or in a new tab of that window (`BrowserWindowModel.showInternalPage(_:)`).
    @objc private func showWhatsNew() { frontSidebarTarget().showInternalPage(.whatsNew) }

    // MARK: Default browser

    @objc private func setAsDefaultBrowser() { DefaultBrowser.makeDefault() }

    /// Prompts once per user on the front main window after it opens. Skips the prompt outside an app bundle or when the app is already the default browser.
    private func promptForDefaultBrowserIfNeeded() {
        let defaults = UserDefaults.standard
        guard let window = session.lastMainWindow?.nsWindow, DefaultBrowser.canBecomeDefault,
              !defaults.bool(forKey: Self.askedDefaultBrowserKey), !DefaultBrowser.isDefault else { return }
        defaults.set(true, forKey: Self.askedDefaultBrowserKey)
        let card = WindowCard(title: localized("Set Arch as your default browser?"), message: localized("Links from other apps will open in Arch."), symbol: "globe",
                              buttons: [WindowCard.Button(id: WindowCard.cancelID, title: localized("Not Now")), WindowCard.Button(id: WindowCard.actionID, title: localized("Set as Default"))],
                              defaultButtonID: WindowCard.actionID, cancelButtonID: WindowCard.cancelID)
        WindowCards.show(card, on: window) { [weak self] answer in
            if answer?.isAction == true { self?.setAsDefaultBrowser() }
        }
    }
}
