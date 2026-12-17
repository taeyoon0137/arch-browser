// The Settings window shows a sidebar of sections with Search Settings and the chosen section's page (`SettingsShell.swift`), opened by the app menu and by features that send the user to a setting.
// Site Search saves shortcuts in its own file. Websites saves to `permissions.json`.
// Plugins saves to each Persona's plugin files and the Keychain. AI saves to its own files and the Keychain. Other sections use `UserDefaults`.
import Agent
import AI
import AppKit
import ARCHEngine
import Browsing
import Hooks
import Import
import Plugins
import SwiftUI
import Sync

/// An appearance choice stored as a raw string under `ARCHAppearance`.
public enum AppearanceSetting: String, CaseIterable {
    case system
    case light
    case dark

    public static let defaultsKey = "ARCHAppearance"

    /// The saved appearance choice, or `system` if none is saved.
    public static var current: AppearanceSetting {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(AppearanceSetting.init(rawValue:)) ?? .system
    }

    /// The value for `NSApp.appearance`; `nil` follows the system appearance.
    public var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    var title: String {
        switch self {
        case .system: return localized("System")
        case .light: return localized("Light")
        case .dark: return localized("Dark")
        }
    }
}

/// Owns the single Settings window, which stays in memory when closed, with its size and the section it shows.
public final class PreferencesWindowController: NSWindowController {
    public static let shared = PreferencesWindowController()
    /// Opens the built-in terminal, where the user installs and signs in to command-line tools for Settings ▸ AI. The app shell sets it, so this module does not depend on the terminal's.
    public static var openTerminal: (() -> Void)?
    /// Opens the built-in terminal with a command typed at the prompt but not run, such as a tool's sign-in for Sign In in Settings ▸ AI. The app shell sets it beside `openTerminal`.
    public static var openTerminalTyping: ((String) -> Void)?
    /// The session whose shortcuts Settings ▸ Search ▸ Site Search Shortcuts edits, whose remembered permissions Settings ▸ Websites shows, and whose Personas' plugins Settings ▸ Extensions shows. The app shell sets it at launch, before Settings first opens; without it those sections are left out.
    public static var session: BrowserSession?
    public static var syncController: SyncController?
    /// The agents' service whose outside access, grants, and activity Settings ▸ Automation ▸ Other Programs shows. The app shell sets it at launch, before Settings first opens; without it the page is left out.
    public static var agents: AgentService?
    /// The hook registry whose hooks Settings ▸ Automation lists. The app shell sets it at launch, before Settings first opens; without it the page is left out.
    public static var hooks: HookRegistry?
    /// The updater's controls, which Settings ▸ General shows. The app shell sets them at launch, before Settings first opens, when it has an updater; without them the section leaves updates out.
    public static var updates: AppUpdateControls?
    /// Help ▸ Welcome to Arch, which Settings ▸ About Arch offers again. The app shell sets it at launch, before Settings first opens; without it the button is left out.
    public static var showOnboarding: (() -> Void)?
    /// The imports of File ▸ Import from Browser… and Import Bookmarks and History…, which Settings ▸ General also starts.
    public static var imports: ImportController?

    /// Sign In for a Claude Code or Codex provider outside Settings, as from the agent panel: the built-in terminal with the tool's sign-in typed, as the provider's editor types it.
    @MainActor public static func signInToAgentTool(_ providerID: AIProviderID) {
        guard let provider = AIService.shared.settings.providers.first(where: { $0.id == providerID }), case .commandLine(let tool) = provider.kind,
              let agent = tool.agent, let type = openTerminalTyping else { return shared.showAISection() }
        Task {
            let found = await AICommandLineConfiguration.locateExecutable(named: agent.executableName)
            let program = found?.resolvingSymlinksInPath() == tool.executable.resolvingSymlinksInPath() ? agent.executableName : AICommandLineEditor.shellQuoted(tool.executable.path)
            type(AICommandLineEditor.signInCommand(program: program, arguments: agent.signInArguments, environment: tool.environment))
        }
    }

    /// What the window shows: its section, detail screens, and search.
    private let model: SettingsModel
    /// Drops the Plugins requests still waiting when the window closes.
    private var closeObserver: NSObjectProtocol?

    private init() {
        let session = Self.session
        if session != nil {
            // AI writes plugins only from Settings ▸ Extensions, so its feature joins Settings ▸ AI with the section.
            AIService.shared.register(.pluginComposer)
        }
        if let session { PluginsRequests.shared.follow(session.$personas) }
        let model = SettingsModel()
        self.model = model
        let services = SettingsServices(session: session, sync: Self.syncController, agents: Self.agents, hooks: Self.hooks, updates: Self.updates,
                                        showOnboarding: Self.showOnboarding, imports: Self.imports)
        let root = SettingsRootView(model: model, services: services) { section, route in
            SettingsPages.page(section, route: route, services: services)
        }
        let controller = NSHostingController(rootView: root)
        // The view fills the card container that holds it, as a browser window's view does, so the hosting controller sets no size of its own on the window; the window's own content sizes below bound it.
        controller.sizingOptions = []
        // Cards over Settings, as the import's summary and the connection editor's questions, need a layer of their own above the SwiftUI content.
        let window = NSWindow(contentViewController: WindowCardContainerController(content: controller))
        window.title = localized("Settings")
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        // As the browser windows do: the content reaches under a clear title bar, whose empty unified toolbar gives it the standard height and centers the traffic lights over the sidebar, and the title shows only in the Window menu.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.toolbar = NSToolbar(identifier: "Settings")
        window.toolbarStyle = .unified
        window.titlebarSeparatorStyle = .none
        window.setContentSize(NSSize(width: 960, height: 720))
        window.contentMinSize = NSSize(width: 800, height: 600)
        // A grouped form centers its rows once the card is wider than they grow, and then the leading part of a row no longer takes clicks, so the window stops widening before that.
        window.contentMaxSize = NSSize(width: 1100, height: CGFloat.greatestFiniteMagnitude)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        // A review sheet keeps the window from closing, so closing it ends the reviews that wait, as Skip Remaining does; the user starts them again from the Web Store.
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { PluginsRequests.shared.skipQueued() }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    /// Brings the Settings window to the front, centering it if it was hidden.
    public func show() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Brings the Settings window to the front on About Arch, for the app menu's About Arch.
    public func showAbout() {
        model.select(.about)
        show()
    }

    /// Brings the Settings window to the front on the AI section.
    public func showAISection() {
        model.select(.ai)
        show()
    }

    /// Brings the Settings window to the front on AI, at Connections for `.providers`, or with the features' models pointed at for `.features`, for the agent panel's model choices.
    public func showAgentModelSettings(_ page: AgentModelSettingsPage) {
        model.select(.ai)
        switch page {
        case .providers: model.push(.aiConnections)
        case .features: model.reveal(AISettingsView.Anchor.feature(.agent))
        }
        show()
    }

    /// Brings the Settings window to the front on Websites ▸ Website Permissions in the Persona, with the site's screen open over the list when the Persona remembers answers for `origin`, for the Site Settings tile in the site settings popover. Back returns to the list, which shows the Persona.
    public func showWebsiteSettings(origin: String, in persona: Persona.ID) {
        model.select(.websites)
        model.push(.websitePermissions)
        if Self.session?.sitePermissions.decisions(in: persona)[origin]?.isEmpty == false {
            model.push(.websitePermissionSite(origin: origin, personaID: persona))
        }
        show()
    }

    /// Brings the Settings window to the front on Plugins at the plugin in the Persona, with the open panel for the plugin's version for the engine, for Install Package for <Engine>… in the site settings popover. The review names the Persona with `space`, the tab's.
    public func showPlugin(_ plugin: PluginID, in persona: Persona.ID, space: Space.ID?, installingVersionFor engine: EngineKind) {
        showPlugins(PluginsRequest(persona: persona, space: space, action: .installVersion(plugin, engine)))
    }

    /// Brings the Settings window to the front on Plugins in the Persona, with the store sheet started for the extension `id`, for the Web Store's entry points in tabs and the palette. The review names the Persona with `space`, the tab's or the window's.
    public func showWebStoreInstall(of id: String, in persona: Persona.ID, space: Space.ID?) {
        showPlugins(PluginsRequest(persona: persona, space: space, action: .installFromWebStore(id)))
    }

    /// Brings the Settings window to the front on Plugins with the store sheet started for each install, one after another: the next opens once the review before it closes, installed or not. For the extensions a browser import brings. Each review names its Persona with the install's space and checks its other Personas under Also Install In.
    public func showWebStoreInstalls(_ installs: [WebStoreInstall]) {
        guard !installs.isEmpty else { return }
        PluginsRequests.shared.enqueue(installs.map { PluginsRequest(persona: $0.persona, space: $0.space, action: .installFromWebStore($0.storeID), alsoIn: $0.alsoIn) })
        showExtensions()
        show()
    }

    /// Shows Extensions without leaving an extension's screen already open there, whose sheets would close with it; the request waits for them (`PluginList.isBusy`).
    private func showExtensions() {
        if model.section != .extensions || model.isSearching { model.select(.extensions) }
    }

    private func showPlugins(_ request: PluginsRequest) {
        PluginsRequests.shared.request(request)
        showExtensions()
        show()
    }
}
