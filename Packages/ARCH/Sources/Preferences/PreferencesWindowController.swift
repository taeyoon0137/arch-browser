// The Settings window uses a system-style toolbar for About Arch, General, Sync, Site Search, Sidebar, Appearance, Shortcuts, Websites, Plugins, and AI.
// Site Search saves shortcuts in its own file. Websites saves to `permissions.json`.
// Plugins saves to each Persona's plugin files and the Keychain. AI saves to its own files and the Keychain. Other sections use `UserDefaults`.
import Agent
import AI
import AppKit
import ARCHEngine
import Browsing
import Hooks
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

/// Owns the single Settings window, which stays in memory when closed. Its toolbar switches between sections, and the window takes each section's title and size.
public final class PreferencesWindowController: NSWindowController {
    public static let shared = PreferencesWindowController()
    /// Opens the built-in terminal, where the user installs and signs in to command-line tools for Settings ▸ AI. The app shell sets it, so this module does not depend on the terminal's.
    public static var openTerminal: (() -> Void)?
    /// Opens the built-in terminal with a command typed at the prompt but not run, such as a tool's sign-in for Sign In in Settings ▸ AI. The app shell sets it beside `openTerminal`.
    public static var openTerminalTyping: ((String) -> Void)?
    /// The session whose shortcuts Settings ▸ Site Search edits, whose remembered permissions Settings ▸ Websites shows, and whose Personas' plugins Settings ▸ Plugins shows. The app shell sets it at launch, before Settings first opens; without it those sections are left out.
    public static var session: BrowserSession?
    public static var syncController: SyncController?
    /// The agents' service whose outside access, grants, and activity Settings ▸ AI ▸ Agents shows. The app shell sets it at launch, before Settings first opens; without it the page is left out.
    public static var agents: AgentService?
    /// The hook registry whose hooks Settings ▸ AI ▸ Hooks lists. The app shell sets it at launch, before Settings first opens; without it the page is left out.
    public static var hooks: HookRegistry?
    /// The updater's controls, which Settings ▸ General shows. The app shell sets them at launch, before Settings first opens, when it has an updater; without them the section leaves updates out.
    public static var updates: AppUpdateControls?
    /// Help ▸ Welcome to Arch, which Settings ▸ About Arch offers again. The app shell sets it at launch, before Settings first opens; without it the button is left out.
    public static var showOnboarding: (() -> Void)?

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

    private let aiNavigation: AISettingsView.Navigation
    /// Settings ▸ About Arch, the first section, which the app menu's About Arch opens.
    private let aboutSection: NSTabViewItem
    /// Settings ▸ AI, where the errors of AI features about models, keys, and limits send the user.
    private let aiSection: NSTabViewItem
    /// Settings ▸ Plugins, while the app shell has set `session`.
    private var pluginsSection: NSTabViewItem?
    /// Drops the Plugins requests still waiting when the window closes.
    private var closeObserver: NSObjectProtocol?

    private init() {
        let sections = NSTabViewController()
        sections.tabStyle = .toolbar
        let session = Self.session
        aboutSection = Self.section(localized("About Arch"), symbol: "info.circle", AboutSection(updates: Self.updates, showOnboarding: Self.showOnboarding))
        sections.addTabViewItem(aboutSection)
        sections.addTabViewItem(Self.section(localized("General"), symbol: "gearshape", GeneralSection(updates: Self.updates)))
        if let sync = Self.syncController {
            sections.addTabViewItem(Self.section(localized("Sync"), symbol: "icloud", SyncSection(controller: sync)))
        }
        if let session {
            sections.addTabViewItem(Self.section(localized("Site Search"), symbol: "magnifyingglass", SiteSearchSection(store: session.siteSearch)))
        }
        if let session {
            sections.addTabViewItem(Self.section(localized("Sidebar"), symbol: "sidebar.left", SidebarSection(session: session)))
        }
        sections.addTabViewItem(Self.section(localized("Appearance"), symbol: "paintpalette", AppearanceSection()))
        sections.addTabViewItem(Self.section(localized("Shortcuts"), symbol: "keyboard", ShortcutsSection()))
        if let session {
            sections.addTabViewItem(Self.section(localized("Websites"), symbol: "globe", WebsitesSection(store: session.sitePermissions, notifications: session.notificationAuthorization, session: session)))
            // AI writes plugins only from Settings ▸ Plugins, so its feature joins Settings ▸ AI with the section.
            AIService.shared.register(.pluginComposer)
            let plugins = Self.section(localized("Plugins"), symbol: "puzzlepiece.extension", PluginsSection(session: session))
            pluginsSection = plugins
            sections.addTabViewItem(plugins)
            PluginsRequests.shared.follow(session.$personas)
        }
        let navigation = AISettingsView.Navigation()
        aiNavigation = navigation
        aiSection = Self.section(localized("AI"), symbol: "sparkles", AISettingsView(agents: Self.agents, hooks: Self.hooks, navigation: navigation))
        sections.addTabViewItem(aiSection)
        // Settings… opens on General, as before About Arch came first; About Arch opens its own section.
        sections.selectedTabViewItemIndex = 1
        let window = NSWindow(contentViewController: sections)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        super.init(window: window)
        // A review sheet keeps the window from closing, so closing it ends the reviews that wait, as Skip Remaining does; the user starts them again from the Web Store.
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { PluginsRequests.shared.skipQueued() }
        }
    }

    /// A toolbar section whose hosting controller reports the form's size, so the window fits each section.
    private static func section(_ title: String, symbol: String, _ form: some View) -> NSTabViewItem {
        let controller = NSHostingController(rootView: form)
        controller.sizingOptions = .preferredContentSize
        controller.title = title
        let item = NSTabViewItem(viewController: controller)
        item.label = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        return item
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
        aboutSection.tabView?.selectTabViewItem(aboutSection)
        show()
    }

    /// Brings the Settings window to the front on the AI section. The tab view controller follows its tab view's selection.
    public func showAISection() {
        aiSection.tabView?.selectTabViewItem(aiSection)
        show()
    }

    public func showAgentModelSettings(_ page: AgentModelSettingsPage) {
        aiNavigation.page = page == .features ? .features : .providers
        showAISection()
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
        if let pluginsSection { pluginsSection.tabView?.selectTabViewItem(pluginsSection) }
        show()
    }

    private func showPlugins(_ request: PluginsRequest) {
        PluginsRequests.shared.request(request)
        if let pluginsSection { pluginsSection.tabView?.selectTabViewItem(pluginsSection) }
        show()
    }
}
