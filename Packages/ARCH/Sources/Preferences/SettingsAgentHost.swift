// The settings tools' side of the app (docs/agents.md, Tools ▸ Settings): an explicit registry of every setting in Settings and on flags://, each entry reading its value and writing it through the call its control makes, and the structured settings (site permissions, site rules, site search, and shortcuts) through the stores their sections use.
// The app shell gives it to `AgentService.settingsHost`. It reads the session, the agents' service, the hook registry, the sync controller, and the updater from `PreferencesWindowController`, as Settings' sections do, when a call comes, so that it follows what the app has set up.
// The running session's own mode and tab range are not here: the user changes them on the session. Settings ▸ AI ▸ Connections and Settings ▸ Automation ▸ Other Programs are not here either (docs/agents.md, Tools ▸ Settings).
import Agent
import AgentControl
import AI
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import Browsing
import Controls
import Foundation
import Hooks
import Plugins
import Sync

@MainActor public final class SettingsAgentHost: AgentSettingsHost {
    private let shortcuts: ShortcutSettings
    let ai: AIService
    /// The language Arch runs in, which Relaunch changes once the choice differs.
    static let launchLanguage = LanguageSetting().chosen

    private var canRelaunch: Bool {
        DefaultBrowser.canBecomeDefault && LanguageSetting().chosen != Self.launchLanguage
    }

    public init() {
        _ = Self.launchLanguage
        self.shortcuts = .shared
        self.ai = .shared
    }

    private var session: BrowserSession? { PreferencesWindowController.session }
    private var agents: AgentService? { PreferencesWindowController.agents }
    private var hooks: HookRegistry? { PreferencesWindowController.hooks }
    private var sync: SyncController? { PreferencesWindowController.syncController }
    private var updates: AppUpdateControls? { PreferencesWindowController.updates }

    public var dataFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Arch", isDirectory: true)
    }

    // MARK: Registry

    public func settingsRegistry() -> [AgentSetting] {
        general() + linkOpening() + downloadsAndLanguage() + sidebar() + appearance() + syncSettings() + plugins()
            + aiFeatures() + aiUsage() + agentSettings() + hookSettings() + flags()
    }

    private static func defaultsBool(_ key: String, _ fallback: Bool) -> AgentSettingValue {
        .bool(UserDefaults.standard.object(forKey: key) as? Bool ?? fallback)
    }

    private static func toggle(_ key: String, _ title: String, pane: String, defaultsKey: String, default fallback: Bool) -> AgentSetting {
        AgentSetting(key, title, pane: pane, kind: .toggle, canReset: true, read: { _ in defaultsBool(defaultsKey, fallback) }, write: { value, _ in
            if case .bool(let isOn) = value { UserDefaults.standard.set(isOn, forKey: defaultsKey) } else { UserDefaults.standard.removeObject(forKey: defaultsKey) }
        })
    }

    private func general() -> [AgentSetting] {
        [
            Self.toggle("general.soundEffects", localized("Play Sound Effects"), pane: "General ▸ Sound",
                        defaultsKey: SoundEffects.defaultsKey, default: SoundEffects.enabledByDefault),
            Self.toggle("general.openLinksInSmallWindow", localized("Open Links from Other Apps in a Small Window"), pane: "Tabs & Appearance ▸ Opening Links",
                        defaultsKey: BrowserSession.opensLinksInSmallWindowKey, default: BrowserSession.opensLinksInSmallWindowByDefault),
            Self.toggle("general.automaticPictureInPicture", AutomaticPictureInPictureSetting.title, pane: "Tabs & Appearance ▸ Video",
                        defaultsKey: AutomaticPictureInPictureSetting.defaultsKey, default: AutomaticPictureInPictureSetting.enabledByDefault),
            AgentSetting("general.defaultEngine", localized("Engine for New Tabs"), pane: "Tabs & Appearance ▸ Page Engine", kind: .choice,
                         choices: { EngineRegistry.shared.registeredKinds.map { AgentSettingChoice($0.rawValue, $0.displayName) } },
                         read: { _ in .text(EngineRegistry.shared.defaultKind.rawValue) },
                         write: { value, _ in
                             guard case .text(let raw) = value, let kind = EngineKind(rawValue: raw) else { return }
                             EngineRegistry.shared.defaultKind = kind
                         }),
            AgentSetting("general.searchEngine", localized("Search Engine"), pane: "Search ▸ Default Search", kind: .choice,
                         choices: { SearchEngine.allCases.map { AgentSettingChoice($0.rawValue, $0.title) } }, canReset: true,
                         read: { _ in .text(SearchEngine.current.rawValue) },
                         write: { value, _ in
                             if case .text(let raw) = value { UserDefaults.standard.set(raw, forKey: SearchEngine.defaultsKey) } else { UserDefaults.standard.removeObject(forKey: SearchEngine.defaultsKey) }
                         }),
        ]
    }

    /// Settings ▸ Tabs & Appearance ▸ Opening Links, which Browsing's `LinkOpeningSettings` shows.
    private func linkOpening() -> [AgentSetting] {
        [
            AgentSetting("general.automaticPeek", localized("Preview Links from Pinned and Favorite Tabs"), pane: "Tabs & Appearance ▸ Opening Links", kind: .toggle, canReset: true,
                         read: { _ in .bool(PeekPolicy.automaticallyPeeks) },
                         write: { value, _ in
                             if case .bool(let isOn) = value { UserDefaults.standard.set(isOn, forKey: PeekPolicy.automaticPeekKey) } else { UserDefaults.standard.removeObject(forKey: PeekPolicy.automaticPeekKey) }
                         }),
            AgentSetting("general.regularWindowSites", localized("Sites That Open in a Regular Window"), pane: "Tabs & Appearance ▸ Opening Links", kind: .list,
                         note: "Links from other apps open in a regular window for these sites; *. before a host includes its subdomains.",
                         read: { _ in .list(RegularWindowSites().hosts) },
                         write: { value, _ in
                             guard case .list(let items) = value else { return }
                             var sites = RegularWindowSites()
                             for host in sites.hosts { sites.remove(host) }
                             let refused = items.filter { RegularWindowSites.host(parsing: $0) == nil }
                             guard refused.isEmpty else { throw AgentSettingRefusal("These are not sites: \(refused.joined(separator: ", ")).") }
                             for item in items { sites.add(item) }
                             sites.save()
                         }),
        ]
    }

    /// flags://'s switches in the page's order, as its toggles set them.
    private func flags() -> [AgentSetting] {
        let flags = PrivateAPIFlags.shared
        var entries = [
            AgentSetting("flags.privateAPIs", localized("Use private APIs"), pane: "flags://", kind: .toggle,
                         read: { _ in .bool(flags.allowsPrivateAPIs) },
                         write: { value, _ in if case .bool(let isOn) = value { flags.allowsPrivateAPIs = isOn } }),
        ]
        for api in flags.apis {
            let id = api.id
            entries.append(AgentSetting("flags.api.\(id)", api.name, pane: "flags:// ▸ Private APIs", kind: .toggle,
                                        note: "\(api.framework); \(flags.availability[id].map { $0 ? "available on this Mac" : "not available on this Mac" } ?? "not checked yet"). Applies while Use private APIs is on.",
                                        read: { _ in .bool(flags.isOn(api: id)) },
                                        write: { value, _ in if case .bool(let isOn) = value { flags.setOn(isOn, api: id) } }))
        }
        for feature in flags.features {
            let id = feature.id
            entries.append(AgentSetting("flags.feature.\(id)", feature.name, pane: "flags:// ▸ Features", kind: .toggle,
                                        note: "Uses \(feature.apiIDs.joined(separator: ", ")). Applies while Use private APIs is on.",
                                        read: { _ in .bool(flags.isOn(feature: id)) },
                                        write: { value, _ in if case .bool(let isOn) = value { flags.setOn(isOn, feature: id) } }))
        }
        return entries
    }

    private func downloadsAndLanguage() -> [AgentSetting] {
        var entries = [
            AgentSetting("general.downloadsFolder", localized("Save Downloads To"), pane: "General ▸ Downloads", kind: .folder, canReset: true,
                         note: "Without a folder chosen, downloads go to the Downloads folder.",
                         read: { _ in
                             UserDefaults.standard.string(forKey: BrowserSession.downloadsFolderKey).map(AgentSettingValue.text)
                                 ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first.map { .text($0.path) }
                         },
                         write: { value, _ in
                             guard case .text(let path) = value else { return UserDefaults.standard.removeObject(forKey: BrowserSession.downloadsFolderKey) }
                             let expanded = (path as NSString).expandingTildeInPath
                             var isDirectory: ObjCBool = false
                             guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory), isDirectory.boolValue else {
                                 throw AgentSettingRefusal("\(path) is not a folder on this Mac.")
                             }
                             UserDefaults.standard.set(URL(fileURLWithPath: expanded).standardizedFileURL.path, forKey: BrowserSession.downloadsFolderKey)
                         }),
            Self.toggle("general.askWhereToSaveDownloads", localized("Ask Where to Save Each Download"), pane: "General ▸ Downloads",
                        defaultsKey: BrowserSession.asksWhereToSaveDownloadsKey, default: false),
            AgentSetting("general.language", localized("Language"), pane: "General ▸ Browser and Language", kind: .choice,
                         choices: { [AgentSettingChoice("system", localized("System (default)"))] + LanguageSetting.languages.map { AgentSettingChoice($0, LanguageSetting.name(of: $0)) } },
                         canReset: true, note: "Arch uses this language the next time it opens; run_settings_action relaunch opens it again now.",
                         read: { _ in .text(LanguageSetting().chosen ?? "system") },
                         write: { value, _ in
                             guard case .text(let code) = value, code != "system" else { return LanguageSetting().choose(nil) }
                             LanguageSetting().choose(code)
                         }),
        ]
        if let updates {
            entries.append(AgentSetting("updates.automaticChecks", localized("Check for Updates Automatically"), pane: "General ▸ Updates", kind: .toggle,
                                        read: { _ in .bool(updates.automaticallyChecks) },
                                        write: { value, _ in if case .bool(let isOn) = value { updates.setAutomaticallyChecks(isOn) } }))
        }
        return entries
    }

    private func sidebar() -> [AgentSetting] {
        let columns = { FavoriteTileLayout.columnCount(UserDefaults.standard.object(forKey: FavoriteTileLayout.columnsKey) as? Int ?? FavoriteTileLayout.defaultColumns) }
        let range = FavoriteTileLayout.choices
        return [
            AgentSetting("sidebar.favoriteRows", localized("Rows in a Persona"), pane: "Tabs & Appearance ▸ Pinned Tab Layout", kind: .list, isPerPersona: true,
                         note: "Each row's count from the top, \(range.lowerBound) to \(range.upperBound); rows after these take sidebar.favoriteColumns.",
                         read: { [weak self] personaID in .list(self?.session?.favoriteRows(in: personaID).map(String.init) ?? []) },
                         write: { [weak self] value, personaID in
                             guard case .list(let items) = value, let session = self?.session else { return }
                             let rows = items.compactMap { Int($0) }
                             guard rows.count == items.count, rows.allSatisfy(range.contains) else {
                                 throw AgentSettingRefusal("sidebar.favoriteRows takes numbers from \(range.lowerBound) to \(range.upperBound).")
                             }
                             session.setFavoriteRows(FavoriteTileLayout.counts(for: session.favorites(in: personaID).count, rowSizes: rows, defaultColumns: columns()), in: personaID)
                         }),
            AgentSetting("sidebar.favoriteColumns", localized("Default Tabs per Row"), pane: "Tabs & Appearance ▸ Pinned Tab Layout", kind: .number(range), canReset: true,
                         note: "Pinned tabs in each row the Persona's rows do not set.",
                         read: { _ in .number(columns()) },
                         write: { value, _ in
                             if case .number(let count) = value { UserDefaults.standard.set(count, forKey: FavoriteTileLayout.columnsKey) } else { UserDefaults.standard.removeObject(forKey: FavoriteTileLayout.columnsKey) }
                         }),
            AgentSetting("sidebar.archiveAfterHours", localized("Automatically Close Inactive Open Tabs"), pane: "Tabs & Appearance ▸ Keeping Tabs", kind: .choice,
                         choices: { Self.hourChoices(current: max(UserDefaults.standard.object(forKey: BrowserSession.archiveAfterHoursKey) as? Int ?? BrowserSession.archiveAfterHoursByDefault, 0)) }, canReset: true,
                         note: "Hours an open tab stays unselected before it moves to the closed list; 0 never archives.",
                         read: { _ in .text(String(max(UserDefaults.standard.object(forKey: BrowserSession.archiveAfterHoursKey) as? Int ?? BrowserSession.archiveAfterHoursByDefault, 0))) },
                         write: { value, _ in
                             if case .text(let text) = value, let hours = Int(text) { UserDefaults.standard.set(hours, forKey: BrowserSession.archiveAfterHoursKey) } else { UserDefaults.standard.removeObject(forKey: BrowserSession.archiveAfterHoursKey) }
                         }),
            AgentSetting("sidebar.unloadAfterHours", localized("Free Memory from Pinned and Favorite Tabs"), pane: "Tabs & Appearance ▸ Keeping Tabs", kind: .choice,
                         choices: { Self.hourChoices(current: max(UserDefaults.standard.object(forKey: TabUnloading.unloadAfterHoursKey) as? Int ?? TabUnloading.unloadAfterHoursByDefault, 0)) }, canReset: true,
                         note: "Hours before favorite and pinned tabs not shown close their pages; 0 never unloads.",
                         read: { _ in .text(String(max(UserDefaults.standard.object(forKey: TabUnloading.unloadAfterHoursKey) as? Int ?? TabUnloading.unloadAfterHoursByDefault, 0))) },
                         write: { value, _ in
                             if case .text(let text) = value, let hours = Int(text) { UserDefaults.standard.set(hours, forKey: TabUnloading.unloadAfterHoursKey) } else { UserDefaults.standard.removeObject(forKey: TabUnloading.unloadAfterHoursKey) }
                         }),
        ]
    }

    /// The hours Settings ▸ Tabs & Appearance's pickers offer, with a value set elsewhere among them, as the pickers show it.
    private static func hourChoices(current: Int) -> [AgentSettingChoice] {
        Set([0, 1, 12, 24, 168, current]).sorted().map { AgentSettingChoice(String($0), TabsAndAppearancePage.title(for: $0)) }
    }

    private func appearance() -> [AgentSetting] {
        [
            AgentSetting("appearance.appearance", localized("Appearance"), pane: "Tabs & Appearance ▸ Appearance", kind: .choice,
                         choices: { AppearanceSetting.allCases.map { AgentSettingChoice($0.rawValue, $0.title) } }, canReset: true,
                         read: { _ in .text(AppearanceSetting.current.rawValue) },
                         write: { value, _ in
                             if case .text(let raw) = value { UserDefaults.standard.set(raw, forKey: AppearanceSetting.defaultsKey) } else { UserDefaults.standard.removeObject(forKey: AppearanceSetting.defaultsKey) }
                             // As the section's picker does.
                             NSApplication.shared.appearance = AppearanceSetting.current.appearance
                         }),
            AgentSetting("appearance.spaceTint", localized("Space Tint"), pane: "Tabs & Appearance ▸ Appearance", kind: .choice,
                         choices: { TintStrength.allCases.map { AgentSettingChoice($0.rawValue, $0.title) } }, canReset: true,
                         read: { _ in .text(UserDefaults.standard.string(forKey: TintStrength.defaultsKey).flatMap(TintStrength.init(rawValue:))?.rawValue ?? TintStrength.subtle.rawValue) },
                         write: { value, _ in
                             if case .text(let raw) = value { UserDefaults.standard.set(raw, forKey: TintStrength.defaultsKey) } else { UserDefaults.standard.removeObject(forKey: TintStrength.defaultsKey) }
                         }),
        ]
    }

    private func syncSettings() -> [AgentSetting] {
        guard let sync else { return [] }
        /// Settings lets the user change the choices while sync is off; an agent that turns one on also turns on Sync This Mac in the same step, as the note says.
        func choice(_ key: String, _ title: String, read: @escaping () -> Bool, write: @escaping (Bool) async -> Void) -> AgentSetting {
            AgentSetting(key, title, pane: "Sync ▸ What Syncs", kind: .toggle, note: "Turning it on also turns on Sync This Mac (sync.enabled) when it is off.", read: { _ in .bool(read()) }, write: { value, _ in
                guard case .bool(let isOn) = value else { return }
                if isOn, !sync.isEnabled {
                    await sync.setEnabled(true)
                    guard sync.isEnabled else { throw AgentSettingRefusal(sync.offReason?.message ?? "iCloud sync is not available on this Mac now.") }
                }
                await write(isOn)
            })
        }
        return [
            AgentSetting("sync.enabled", localized("Sync This Mac"), pane: "Sync", kind: .toggle, read: { _ in .bool(sync.isEnabled) }, write: { value, _ in
                guard case .bool(let isOn) = value else { return }
                await sync.setEnabled(isOn)
                if isOn, !sync.isEnabled { throw AgentSettingRefusal(sync.offReason?.message ?? "iCloud sync is not available on this Mac now.") }
            }),
            choice("sync.sidebar", SyncChoiceLabels.sidebar, read: { sync.isSidebarEnabled }, write: { await sync.setSidebarEnabled($0) }),
            choice("sync.settings", SyncChoiceLabels.settings, read: { sync.isSettingsEnabled }, write: { await sync.setSettingsEnabled($0) }),
            choice("sync.siteRules", SyncChoiceLabels.siteRules, read: { sync.isSiteRulesEnabled }, write: { await sync.setSiteRulesEnabled($0) }),
            choice("sync.openTabs", SyncChoiceLabels.openTabs, read: { sync.showRemoteTabs }, write: { sync.setShowRemoteTabs($0) }),
            choice("sync.plugins", SyncChoiceLabels.plugins, read: { sync.isPluginsEnabled }, write: { await sync.setPluginsEnabled($0) }),
        ]
    }

    private func plugins() -> [AgentSetting] {
        [
            Self.toggle("plugins.askForTouchIDWhenGrantingBroadAccess", localized("Ask for Touch ID Before Broad Plugin Access"), pane: "Extensions ▸ Installation and Redirect Access",
                        defaultsKey: PluginInstallTouchID.key, default: false),
            AgentSetting("plugins.redirectsToFollow", localized("Redirects to Follow"), pane: "Extensions ▸ Installation and Redirect Access", kind: .number(0...1_000), canReset: true,
                         note: "How many redirects a plugin's network request follows; 0 follows any number.",
                         read: { _ in .number(UserDefaults.standard.object(forKey: PluginRedirectSetting.key) as? Int ?? PluginRedirectSetting.defaultValue) },
                         write: { value, _ in
                             if case .number(let count) = value { UserDefaults.standard.set(count, forKey: PluginRedirectSetting.key) } else { UserDefaults.standard.removeObject(forKey: PluginRedirectSetting.key) }
                         }),
        ]
    }

    // MARK: AI

    /// A model as `provider id/model name`, which the AI section's pickers list by the provider's name.
    private static func text(of ref: AIModelRef) -> String { "\(ref.provider.rawValue)/\(ref.model)" }

    private func modelChoices() -> [AgentSettingChoice] {
        let settings = ai.settings
        return settings.providers.flatMap { provider in provider.models.map { AIModelRef(provider: provider.id, model: $0.name) } }.map { AgentSettingChoice(Self.text(of: $0), settings.title(of: $0)) }
    }

    /// The models of a route: up to three, the first and its fallbacks, from the connected providers, as the AI section's pickers allow.
    private func modelsEntry(_ key: String, _ title: String, feature: AIFeatureID, note: String) -> AgentSetting {
        let settings = ai.settings
        return AgentSetting(key, title, pane: "AI", kind: .list, choices: { [weak self] in self?.modelChoices() ?? [] }, canReset: true, note: note,
                            read: { _ in .list(settings.route(for: feature).models.map(Self.text(of:))) },
                            write: { [weak self] value, _ in
                                var route = settings.route(for: feature)
                                guard case .list(let items) = value else {
                                    route.models = []
                                    return settings.setRoute(route, for: feature)
                                }
                                let choices = self?.modelChoices().map(\.value) ?? []
                                let unknown = items.filter { !choices.contains($0) }
                                guard unknown.isEmpty else { throw AgentSettingRefusal("No connected provider has \(unknown.joined(separator: ", ")); the choices are provider id/model name, from list_settings.") }
                                guard items.count <= AIRoute.maximumModels else { throw AgentSettingRefusal("A route takes a model and up to two fallbacks.") }
                                route.models = items.compactMap { item in
                                    guard let slash = item.firstIndex(of: "/") else { return nil }
                                    return AIModelRef(provider: AIProviderID(rawValue: String(item[..<slash])), model: String(item[item.index(after: slash)...]))
                                }
                                settings.setRoute(route, for: feature)
                            })
    }

    private func aiFeatures() -> [AgentSetting] {
        let settings = ai.settings
        var entries = [modelsEntry("ai.default.models", localized("Default Model"), feature: .defaultRoute,
                                   note: "Features you start use these models unless they have their own; empty uses the first connected model.")]
        for feature in ai.features where feature.routing == .stored {
            let id = feature.id
            entries.append(AgentSetting("ai.feature.\(id.rawValue).enabled", localized("Use \(feature.name)"), pane: "AI", kind: .toggle,
                                        read: { _ in .bool(settings.route(for: id).isEnabled) },
                                        write: { value, _ in
                                            guard case .bool(let isOn) = value else { return }
                                            var route = settings.route(for: id)
                                            route.isEnabled = isOn
                                            settings.setRoute(route, for: id)
                                        }))
            entries.append(modelsEntry("ai.feature.\(id.rawValue).models", "\(feature.name): \(localized("Model"))", feature: id,
                                       note: feature.trigger == .user ? "Empty uses the Default Model." : "Empty runs none."))
        }
        for tier in AIModelTier.allCases {
            entries.append(modelsEntry("ai.tier.\(tier.rawValue).models", tier.title, feature: .tier(tier), note: "The models of the \(tier.rawValue) tier that hooks and plugins name."))
        }
        return entries
    }

    private func aiUsage() -> [AgentSetting] {
        let settings = ai.settings
        return [
            AgentSetting("ai.automaticRequestsPerDay", localized("Automatic Requests per Day"), pane: "AI ▸ Usage and Limits", kind: .number(10...10_000), canReset: true,
                         note: "For each feature that runs on its own; a multiple of 10.",
                         read: { _ in .number(settings.limits.automaticRequestsPerDay) },
                         write: { value, _ in
                             guard case .number(let count) = value else { settings.limits.automaticRequestsPerDay = AILimits.defaultAutomaticRequestsPerDay; return }
                             guard count % 10 == 0 else { throw AgentSettingRefusal("Settings steps automatic requests per day by 10; give a multiple of 10 from 10 to 10,000.") }
                             settings.limits.automaticRequestsPerDay = count
                         }),
            AgentSetting("ai.monthlySpendingLimit", localized("Monthly Spending Limit"), pane: "AI ▸ Usage and Limits", kind: .text, canReset: true,
                         note: "An amount and a currency code, such as 20 USD; none or no value for no limit.",
                         read: { _ in settings.limits.monthlySpendingLimit.map { .text("\($0.amount) \($0.currency)") } },
                         write: { value, _ in
                             guard case .text(let text) = value, text.lowercased() != "none", !text.isEmpty else { settings.limits.monthlySpendingLimit = nil; return }
                             let parts = text.split(separator: " ")
                             guard parts.count == 2, let amount = Decimal(string: String(parts[0])), amount >= 0 else {
                                 throw AgentSettingRefusal("ai.monthlySpendingLimit takes an amount and a currency code, such as 20 USD.")
                             }
                             settings.limits.monthlySpendingLimit = AIMoney(currency: AIMoney.normalizedCurrency(String(parts[1])), amount: amount)
                         }),
            AgentSetting("ai.excludedSites", localized("Sites Excluded from AI Features"), pane: "AI ▸ Sites Excluded from AI Features", kind: .list, canReset: true,
                         note: "Hosts, which include their subdomains, and file: for local files and local-network for this Mac and the local network. These exclusions apply to AI features. They do not block Agent Tasks or agent runs.",
                         read: { _ in .list(settings.excludedSites.map(\.value)) },
                         write: { value, _ in
                             guard case .list(let items) = value else { settings.excludedSites = AISitePattern.defaultExclusions; return }
                             var patterns: [AISitePattern] = []
                             for item in items {
                                 guard let pattern = AISitePattern(parsing: item) else { throw AgentSettingRefusal("\(item) names no site.") }
                                 if !patterns.contains(pattern) { patterns.append(pattern) }
                             }
                             settings.excludedSites = patterns
                         }),
        ]
    }

    // MARK: Agents and hooks

    private func agentSettings() -> [AgentSetting] {
        guard let agents else { return [] }
        let pane = "AI ▸ Agent Tasks"
        /// Settings dims these controls while `agent.json` cannot be written; the step first reads it again, as Try Again does (`prepare`).
        func entry(_ key: String, _ title: String, pane: String = pane, kind: AgentSettingKind, choices: @escaping () -> [AgentSettingChoice] = { [] }, note: String? = nil,
                   read: @escaping () -> AgentSettingValue, write: @escaping (AgentSettingValue) async throws -> Void) -> AgentSetting {
            AgentSetting(key, title, pane: pane, kind: kind, choices: choices, note: note, read: { _ in read() }, write: { value, _ in
                try await Self.prepare(agents)
                try await write(value)
            })
        }
        func numbers(_ values: [Int], current: Int, unit: String) -> () -> [AgentSettingChoice] {
            { (values.contains(current) ? values : (values + [current]).sorted()).map { AgentSettingChoice(String($0), "\($0) \(unit)") } }
        }
        func number(_ value: AgentSettingValue) -> Int? { if case .text(let text) = value { Int(text) } else { nil } }
        func bool(_ value: AgentSettingValue) -> Bool? { if case .bool(let isOn) = value { isOn } else { nil } }
        func text(_ value: AgentSettingValue) -> String? { if case .text(let text) = value { text } else { nil } }
        let settings = agents.settings
        return [
            entry("agents.newSessionMode", localized("Default Permission Mode"), kind: .choice, choices: { AgentAccessLevel.allCases.map { AgentSettingChoice($0.rawValue, $0.localizedTitle) } },
                  note: "The mode new sessions start in; a running session keeps its own.",
                  read: { .text(agents.newSessionMode.rawValue) }, write: { _ = text($0).flatMap(AgentAccessLevel.init(rawValue:)).map(agents.setNewSessionMode) }),
            entry("agents.newSessionTabRange", localized("Tabs New Tasks Can Access"), kind: .choice, choices: { AgentTabRange.allCases.map { AgentSettingChoice($0.rawValue, $0.localizedTitle) } },
                  note: "The tab range new sessions start with; a running session keeps its own.",
                  read: { .text(agents.settings.newSessionTabRange.rawValue) }, write: { _ = text($0).flatMap(AgentTabRange.init(rawValue:)).map(agents.setNewSessionTabRange) }),
            entry("agents.handOffPlace", localized("Show Pages Handed to You In"), kind: .choice, choices: { AgentHandOffPlace.allCases.map { AgentSettingChoice($0.rawValue, $0.localizedTitle) } },
                  read: { .text(agents.settings.handOffPlace.rawValue) }, write: { _ = text($0).flatMap(AgentHandOffPlace.init(rawValue:)).map(agents.setHandOffPlace) }),
            entry("agents.searchHistory", localized("Let Agents Search Your History"), kind: .toggle,
                  read: { .bool(agents.settings.inAppAgentsSearchHistory) }, write: { _ = bool($0).map(agents.setInAppAgentsSearchHistory) }),
            entry("agents.keepCodexCopy", localized("Keep a Copy of Agent Chats in Codex"), kind: .toggle,
                  read: { .bool(agents.keepsCodexCopy) }, write: { _ = bool($0).map(agents.setKeepsCodexCopy) }),
            entry("agents.readCodexInstructions", localized("Let Codex Read Your Personal Instructions"), kind: .toggle,
                  read: { .bool(agents.settings.readsCodexInstructions) }, write: { _ = bool($0).map(agents.setReadsCodexInstructions) }),
            entry("agents.useClaudeCodeMCPServers", localized("Let Agents Use Claude Code\u{2019}s Connected Apps"), kind: .toggle,
                  read: { .bool(agents.settings.inAppAgentsUseToolServers) }, write: { _ = bool($0).map(agents.setInAppAgentsUseToolServers) }),
            entry("agents.keepMacAwake", localized("Keep Mac Awake While Agents Work"), kind: .toggle,
                  note: "While a task, a program's call, or an agent run works, the Mac does not go to sleep on its own; the display still may.",
                  read: { .bool(agents.settings.keepsMacAwake) }, write: { _ = bool($0).map(agents.setKeepsMacAwake) }),
            entry("agents.inAppCardMinutes", localized("Task Approval Wait"), kind: .choice, choices: numbers(AgentLimits.inAppApprovalMinuteChoices, current: settings.inAppApprovalMinutes, unit: "minutes"),
                  read: { .text(String(agents.settings.inAppApprovalMinutes)) }, write: { _ = number($0).map(agents.setInAppApprovalMinutes) }),
            entry("agents.toolServerStartSeconds", localized("Arch Tool Startup Timeout"), kind: .choice,
                  choices: numbers(AgentLimits.toolServerStartSecondChoices, current: settings.toolServerStartSeconds, unit: "seconds"),
                  read: { .text(String(agents.settings.toolServerStartSeconds)) }, write: { _ = number($0).map(agents.setToolServerStartSeconds) }),
            entry("agents.instructions", localized("Instructions for Every Task"), kind: .text,
                  read: { .text(agents.settings.instructions) }, write: { _ = text($0).map(agents.setInstructions) }),
            entry("agents.siteInstructions", localized("Page-Specific Instructions"), kind: .text,
                  note: "A JSON array of rules, each with kind (glob or regex), pattern, and text, as Settings ▸ AI ▸ Agent Tasks ▸ Page-Specific Instructions lists them.",
                  read: {
                      let rules = agents.settings.siteInstructions.map { ["kind": $0.kind.rawValue, "pattern": $0.pattern, "text": $0.text] }
                      return .text((try? JSONSerialization.data(withJSONObject: rules, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "[]")
                  },
                  write: { value in
                      guard let given = text(value), let data = given.data(using: .utf8),
                            let rules = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
                          throw AgentSettingRefusal("agents.siteInstructions takes a JSON array of objects with kind, pattern, and text.")
                      }
                      let old = agents.settings.siteInstructions
                      let made = try rules.enumerated().map { index, rule -> AgentSiteInstruction in
                          guard let kind = rule["kind"].flatMap(AgentSiteInstruction.Kind.init(rawValue:)), let pattern = rule["pattern"], let text = rule["text"] else {
                              throw AgentSettingRefusal("Each rule needs kind (glob or regex), pattern, and text.")
                          }
                          var instruction = index < old.count ? old[index] : AgentSiteInstruction()
                          instruction.kind = kind
                          instruction.pattern = pattern
                          instruction.text = text
                          return instruction
                      }
                      agents.setSiteInstructions(made)
                  }),
            AgentSetting("agents.allowOutsideClients", localized("Allow Other Programs to Use Arch"), pane: "Automation ▸ Other Programs", kind: .toggle,
                         note: "Turning it off closes outside programs' connections and keeps their grants.",
                         read: { _ in .bool(agents.settings.allowsOutsideClients) },
                         write: { value, _ in
                             try await Self.prepare(agents)
                             if let isOn = bool(value) { try await agents.setAllowsOutsideClients(isOn) }
                         }),
            entry("agents.askTouchIDWhenAllowingPrograms", localized("Ask for Touch ID When Allowing Programs"), pane: "Automation ▸ Other Programs", kind: .toggle,
                  read: { .bool(agents.settings.grantsAskForTouchID) }, write: { _ = bool($0).map(agents.setGrantsAskForTouchID) }),
            entry("agents.outsideCardMinutes", localized("Program Approval Wait"), pane: "Automation ▸ Other Programs", kind: .choice,
                  choices: numbers(AgentLimits.outsideApprovalMinuteChoices, current: settings.outsideApprovalMinutes, unit: "minutes"),
                  read: { .text(String(agents.settings.outsideApprovalMinutes)) }, write: { _ = number($0).map(agents.setOutsideApprovalMinutes) }),
            entry("agents.callAnswerSeconds", localized("Waiting Call Response Timeout"), pane: "Automation ▸ Other Programs", kind: .choice,
                  choices: numbers(AgentLimits.callAnswerSecondChoices, current: settings.callAnswerSeconds, unit: "seconds"),
                  read: { .text(String(agents.settings.callAnswerSeconds)) }, write: { _ = number($0).map(agents.setCallAnswerSeconds) }),
        ]
    }

    /// Reads `agent.json` again when the Keychain did not give its key, as Settings' Try Again does, and waits up to five seconds for it, so that a change does not stop at a control Settings dims.
    private static func prepare(_ agents: AgentService) async throws {
        guard !agents.canChangeSettings else { return }
        agents.retryReadingSettings()
        for _ in 0..<50 where !agents.canChangeSettings {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard agents.canChangeSettings else {
            throw AgentSettingRefusal("Arch could not read agent.json: \(agents.saveProblem ?? "the Keychain did not give its key").")
        }
    }

    /// The switches of Settings ▸ Automation; the hooks themselves are the hook tools' (docs/agents.md, Tools ▸ Hooks from agents).
    private func hookSettings() -> [AgentSetting] {
        guard let hooks else { return [] }
        func entry(_ key: String, _ title: String, note: String? = nil, read: @escaping () -> Bool, write: @escaping (Bool) -> Void) -> AgentSetting {
            AgentSetting(key, title, pane: "Automation", kind: .toggle, note: note, read: { _ in .bool(read()) }, write: { value, _ in
                // Waits for hooks.json as Settings does before it enables the switches.
                for _ in 0..<50 where !hooks.isReady { try await Task.sleep(for: .milliseconds(100)) }
                guard hooks.isReady else { throw AgentSettingRefusal("Arch could not read hooks.json.") }
                if case .bool(let isOn) = value { write(isOn) }
            })
        }
        return [
            entry("hooks.runHooks", localized("Run Automations Automatically"), read: { hooks.runsHooks }, write: { hooks.runsHooks = $0 }),
            entry("hooks.allowShellScripts", localized("Allow Shell Scripts"), note: "Turning it off pauses every shell hook; turning it on resumes the hooks it paused.",
                  read: { hooks.allowsShellScripts }, write: hooks.setAllowsShellScripts),
            entry("hooks.allowPrivateWindows", localized("Allow Automations in Private Windows"), read: { hooks.allowsPrivateWindows }, write: hooks.setAllowsPrivateWindows),
            entry("hooks.confirmWithTouchID", localized("Confirm Script Trust with Touch ID"), read: { hooks.confirmsWithTouchID }, write: hooks.setConfirmsWithTouchID),
        ]
    }

    // MARK: Actions

    public func settingsActions() -> [AgentSettingsAction] {
        var actions = [
            AgentSettingsAction(id: "relaunch", title: localized("Relaunch"), pane: "General ▸ Browser and Language", isOffered: canRelaunch, endsSession: true),
            AgentSettingsAction(id: "setDefaultBrowser", title: localized("Set as Default\u{2026}"), pane: "General ▸ Browser and Language", isOffered: DefaultBrowser.canBecomeDefault && !DefaultBrowser.isDefault),
        ]
        if let updates {
            actions.append(AgentSettingsAction(id: "checkForUpdates", title: localized("Check for Updates"), pane: "About Arch", isOffered: updates.canCheckNow))
        }
        actions.append(AgentSettingsAction(id: "resumeAIFeature", title: localized("Resume"), pane: "AI", isOffered: !ai.hooks.pausedFeatures.isEmpty))
        if let sync {
            let state = SyncSectionState(availability: sync.availability, checked: sync.hasCheckedAvailability, checking: sync.isCheckingAvailability, enabled: sync.isEnabled,
                                         deleting: sync.isDeletingCloudData, offReason: sync.offReason)
            actions.append(AgentSettingsAction(id: "deleteICloudData", title: localized("Delete iCloud Data\u{2026}"), pane: "Sync ▸ iCloud Data", isOffered: state.canDelete))
        }
        return actions
    }

    public func runSettingsAction(_ id: String, argument: String?) async -> Result<String, AgentSettingRefusal> {
        switch id {
        case "relaunch":
            guard canRelaunch else { return .failure(AgentSettingRefusal("Relaunch is not offered now.")) }
            // After the step's result, so that the session reports it before Arch quits.
            DispatchQueue.main.async { if self.canRelaunch { LanguageSetting.relaunch() } }
            return .success("Arch is quitting and opening again in the chosen language, which ends this session.")
        case "setDefaultBrowser":
            DefaultBrowser.makeDefault()
            return .success("macOS asks the user to confirm Arch as the default browser.")
        case "checkForUpdates":
            guard let updates else { return .failure(AgentSettingRefusal("This build of Arch has no updater.")) }
            updates.checkNow()
            return .success("Arch is checking for updates and shows what it finds.")
        case "resumeAIFeature":
            let paused = ai.hooks.pausedFeatures
            guard let feature = paused.first(where: { $0.rawValue == argument }) ?? (argument == nil && paused.count == 1 ? paused.first : nil) else {
                return .failure(AgentSettingRefusal("Name the feature: \(paused.map(\.rawValue).sorted().joined(separator: ", "))."))
            }
            ai.hooks.resume(feature)
            return .success("Resumed the hooks of \(feature.rawValue).")
        case "deleteICloudData":
            guard let sync else { return .failure(AgentSettingRefusal("Sync is not set up.")) }
            // Says what happened. Before: the conditions under which Settings offers the button, as the controller deletes only then. After: the controller's state.
            let state = SyncSectionState(availability: sync.availability, checked: sync.hasCheckedAvailability, checking: sync.isCheckingAvailability, enabled: sync.isEnabled,
                                         deleting: sync.isDeletingCloudData, offReason: sync.offReason)
            if let answer = Self.iCloudDeletionBefore(state, deleting: sync.isDeletingCloudData, checking: sync.isCheckingAvailability, enabled: sync.isEnabled) { return answer }
            await sync.deleteCloudData()
            return Self.iCloudDeletionAfter(deleting: sync.isDeletingCloudData, enabled: sync.isEnabled, lastError: sync.lastError, offReason: sync.offReason)
        default:
            return .failure(AgentSettingRefusal("Settings has no action \(id)."))
        }
    }

    /// Why Delete iCloud Data does nothing now, under the conditions Settings offers its button by, or nil when it may delete.
    static func iCloudDeletionBefore(_ state: SyncSectionState, deleting: Bool, checking: Bool, enabled: Bool) -> Result<String, AgentSettingRefusal>? {
        guard !state.canDelete else { return nil }
        if deleting { return .success("A deletion of Arch's iCloud data is already under way; Arch started no other.") }
        if checking { return .success("Arch is checking this Mac's iCloud account, so it deleted nothing; ask again once the check ends.") }
        if !enabled { return .success("Sync is off, so Arch deleted nothing; its iCloud data, if any, stays until sync is on again.") }
        return .success("iCloud is not available now (\(state.account)), so Arch deleted nothing.\(state.explanation.map { " \($0)" } ?? "")")
    }

    /// What the controller's state says after a deletion: under way or waiting, failed with sync going on, done only when sync turned off because the data was deleted, or failed with sync turned off for another reason, such as an account change meanwhile.
    static func iCloudDeletionAfter(deleting: Bool, enabled: Bool, lastError: String?, offReason: SyncOffReason?) -> Result<String, AgentSettingRefusal> {
        if deleting {
            if let lastError { return .success("Arch asked iCloud to delete its data and is waiting: \(lastError)") }
            return .success("Arch asked iCloud to delete its data; the deletion is under way.")
        }
        if enabled { return .failure(AgentSettingRefusal(lastError ?? "Arch could not delete its iCloud data; sync goes on.")) }
        guard offReason == .zoneDeleted else {
            let reason = offReason?.message ?? lastError ?? "Sync turned off."
            return .failure(AgentSettingRefusal("Arch could not delete its iCloud data, and sync turned off: \(reason)"))
        }
        return .success("Deleted Arch's data from iCloud; sync is off on the user's Macs, which keep their local data.")
    }

    // MARK: Site permissions

    public func sitePermissions(inPersona personaID: UUID) -> [AgentSitePermissionInfo] {
        guard let store = session?.sitePermissions else { return [] }
        return store.decisions(in: personaID).sorted { $0.key < $1.key }.flatMap { origin, answers in
            answers.sorted { $0.key.rawValue < $1.key.rawValue }.map { AgentSitePermissionInfo(origin: origin, permission: $0.key.rawValue, decision: $0.value.rawValue) }
        }
    }

    public func setSitePermission(_ decision: String?, permission: String, origin: String, inPersona personaID: UUID) -> Result<String, AgentSettingRefusal> {
        guard let session else { return .failure(AgentSettingRefusal("Arch is not ready.")) }
        guard let type = EnginePermissionType(rawValue: permission) else { return .failure(AgentSettingRefusal("Arch has no permission named \(permission).")) }
        let canonical = URL(string: origin.contains("://") ? origin : "https://\(origin)").flatMap(SitePermissionStore.origin(of:))
        guard let decision else {
            let answers = session.sitePermissions.decisions(in: personaID)
            let site = canonical ?? origin
            let matches = answers.keys.filter { key in
                guard answers[key]?[type] != nil else { return false }
                return key == site || URL(string: key).flatMap(SitePermissionStore.origin(of:)) == site
            }
            guard !matches.isEmpty else {
                return .failure(AgentSettingRefusal("The Persona has no remembered \(permission) answer for \(site)."))
            }
            for key in matches {
                session.sitePermissions.set(nil, for: [type], origin: key, in: personaID)
            }
            return .success("Forgot the \(permission) answer for \(site); the site asks again.")
        }
        guard let site = canonical else { return .failure(AgentSettingRefusal("\(origin) is not a site's origin.")) }
        guard session.personasWithRememberedAnswers.contains(where: { $0.id == personaID }) else {
            return .failure(AgentSettingRefusal("This Persona does not remember site permissions."))
        }
        guard SitePermissionStore.remembers(type) else {
            return .failure(AgentSettingRefusal("Arch asks every time for \(permission)."))
        }
        guard let answer = SitePermissionStore.Decision(rawValue: decision) else { return .failure(AgentSettingRefusal("decision takes allow or deny.")) }
        session.sitePermissions.set(answer, for: [type], origin: site, in: personaID)
        // The store takes no answer while it cannot read the ones it saved.
        guard session.sitePermissions.decision(for: type, origin: site, in: personaID) == answer else {
            return .failure(AgentSettingRefusal("Arch could not read permissions.json, so it did not save the answer."))
        }
        // Allowing notifications asks macOS too, as the Websites row does.
        if type == .notifications, answer == .allow { session.notificationAuthorization.request { _ in } }
        return .success("\(site) is now \(answer == .allow ? "allowed" : "not allowed") \(permission).")
    }

    // MARK: Site rules

    public func siteRules() -> [AgentSiteRuleInfo] {
        session?.siteRules.rules.map { AgentSiteRuleInfo(id: $0.id, site: $0.displayedSite, spaceID: $0.spaceID, personaID: $0.personaID, window: $0.window.rawValue) } ?? []
    }

    public func saveSiteRule(id: UUID?, site: String, spaceID: UUID, window: String) -> Result<UUID, AgentSettingRefusal> {
        guard let session else { return .failure(AgentSettingRefusal("Arch is not ready.")) }
        guard let destination = session.siteRuleDestinations.first(where: { $0.id == spaceID }) else {
            return .failure(AgentSettingRefusal("Site rules do not open links in that space."))
        }
        guard let place = SiteRule.Window(rawValue: window) else { return .failure(AgentSettingRefusal("window takes space or newWindow.")) }
        do {
            // As the rule sheet's Save does.
            let parsed = try SiteRuleSite(parsing: site)
            let rule = SiteRule(id: id ?? UUID(), host: parsed.host, includesSubdomains: parsed.includesSubdomains, pathPrefix: parsed.pathPrefix,
                                spaceID: destination.id, personaID: destination.resolvedPersonaID, window: place)
            try session.siteRules.save(rule)
            return .success(rule.id)
        } catch {
            return .failure(AgentSettingRefusal(error.localizedDescription))
        }
    }

    public func removeSiteRule(_ id: UUID) -> Result<Void, AgentSettingRefusal> {
        guard let session else { return .failure(AgentSettingRefusal("Arch is not ready.")) }
        return session.siteRules.remove(id: id) ? .success(()) : .failure(AgentSettingRefusal("Arch could not remove the rule."))
    }

    // MARK: Site search

    public func siteSearchShortcuts() -> [AgentSiteSearchInfo] {
        session?.siteSearch.shortcuts.map { AgentSiteSearchInfo(id: $0.id, keyword: $0.keyword, name: $0.name, url: $0.template) } ?? []
    }

    public func saveSiteSearch(id: UUID?, keyword: String, name: String, url: String) -> Result<UUID, AgentSettingRefusal> {
        guard let store = session?.siteSearch else { return .failure(AgentSettingRefusal("Arch is not ready.")) }
        var shortcut = SiteSearchShortcut(keyword: keyword, name: name, template: url)
        if let id { shortcut.id = id }
        // As the sheet's Add and Save, which `canSave` enables.
        guard store.canSave(shortcut) else {
            if store.isKeywordInUse(keyword, except: shortcut.id) { return .failure(AgentSettingRefusal("Another shortcut uses the keyword \(keyword).")) }
            return .failure(AgentSettingRefusal("A shortcut needs a name, a keyword without spaces, and a web address with \(SiteSearchShortcut.placeholder) where the query goes."))
        }
        store.save(shortcut)
        if let error = store.writeError { return .failure(AgentSettingRefusal("Arch could not save the shortcut: \(error.localizedDescription)")) }
        return .success(shortcut.id)
    }

    public func removeSiteSearch(_ id: UUID) -> Result<Void, AgentSettingRefusal> {
        guard let store = session?.siteSearch, let shortcut = store.shortcuts.first(where: { $0.id == id }) else { return .failure(AgentSettingRefusal("No such shortcut.")) }
        store.remove(shortcut)
        if let error = store.writeError { return .failure(AgentSettingRefusal("Arch could not remove the shortcut: \(error.localizedDescription)")) }
        return .success(())
    }

    // MARK: Shortcuts

    private var shortcutCommands: [ShortcutCommand] { [ShortcutSettings.globalCommand] + shortcuts.commands }

    public func keyboardShortcuts() -> [AgentShortcutInfo] {
        shortcutCommands.map { command in
            AgentShortcutInfo(id: command.id, menu: command.menu, title: command.title, shortcut: shortcuts.shortcut(for: command)?.displayName,
                              defaultShortcut: command.defaultShortcut?.displayName, isChanged: shortcuts.isChanged(command))
        }
    }

    public func shownShortcut(_ written: String) -> String? { KeyShortcut(writing: written)?.displayName }

    public func setKeyboardShortcut(_ commandID: String, shortcut text: String?) -> Result<String, AgentSettingRefusal> {
        guard let command = shortcutCommands.first(where: { $0.id == commandID }) else { return .failure(AgentSettingRefusal("No command \(commandID).")) }
        guard let text else {
            shortcuts.setShortcut(nil, for: command)
            return .success("\u{201C}\(command.title)\u{201D} has no shortcut now.")
        }
        guard let shortcut = KeyShortcut(writing: text) else {
            return .failure(AgentSettingRefusal("\(text) is not a shortcut; write modifiers and a key joined by +, such as cmd+shift+k."))
        }
        // As recording one does: a menu command needs Command or Control, or a function key; the global shortcut needs Command, Option, or Control.
        guard command.accepts(shortcut) else {
            return .failure(AgentSettingRefusal(command.isGlobal ? "The global shortcut needs Command, Option, or Control with a key." : "A menu command's shortcut needs Command or Control, or is a function key."))
        }
        // As the section's Replace does: the shortcut moves from the command that used it, which is left without one.
        if let owner = shortcuts.command(using: shortcut, except: command) {
            shortcuts.setShortcut(nil, for: owner)
            shortcuts.setShortcut(shortcut, for: command)
            return .success("\u{201C}\(command.title)\u{201D} now has the shortcut \(shortcut.displayName), which \u{201C}\(owner.title)\u{201D} (\(owner.id)) used; that command has no shortcut now.")
        }
        shortcuts.setShortcut(shortcut, for: command)
        return .success("\u{201C}\(command.title)\u{201D} now has the shortcut \(shortcut.displayName).")
    }

    public func resetKeyboardShortcut(_ commandID: String) -> Result<String, AgentSettingRefusal> {
        guard let command = shortcutCommands.first(where: { $0.id == commandID }) else { return .failure(AgentSettingRefusal("No command \(commandID).")) }
        // As the section's Restore Default and Replace do: the default moves from the command that used it, which is left without a shortcut.
        if let owner = shortcuts.resetShortcut(for: command), let shortcut = command.defaultShortcut {
            shortcuts.setShortcut(nil, for: owner)
            shortcuts.setShortcut(shortcut, for: command)
            return .success("\u{201C}\(command.title)\u{201D} has its default shortcut \(shortcut.displayName) again, which \u{201C}\(owner.title)\u{201D} (\(owner.id)) used; that command has no shortcut now.")
        }
        return .success("\u{201C}\(command.title)\u{201D} has its default shortcut \(command.defaultShortcut?.displayName ?? "none") again.")
    }
}

extension KeyShortcut {
    /// The ANSI key codes of the keys a written shortcut names, which the global shortcut registers.
    private static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33,
        "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        "\r": 36, "\t": 48, " ": 49, "\u{7F}": 51, "\u{1B}": 53,
        "\u{F700}": 126, "\u{F701}": 125, "\u{F702}": 123, "\u{F703}": 124,
    ]

    /// A shortcut written as modifiers and a key joined by +, such as `cmd+shift+k`, `ctrl+opt+space`, or `f5`.
    init?(writing text: String) {
        let parts = text.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let last = parts.last, !last.isEmpty else { return nil }
        var modifiers: NSEvent.ModifierFlags = []
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command", "\u{2318}": modifiers.insert(.command)
            case "shift", "\u{21E7}": modifiers.insert(.shift)
            case "opt", "option", "alt", "\u{2325}": modifiers.insert(.option)
            case "ctrl", "control", "\u{2303}": modifiers.insert(.control)
            default: return nil
            }
        }
        let key: String
        switch last {
        case "space": key = " "
        case "tab": key = "\t"
        case "return", "enter": key = "\r"
        case "escape", "esc": key = "\u{1B}"
        case "delete", "backspace": key = "\u{7F}"
        case "up": key = "\u{F700}"
        case "down": key = "\u{F701}"
        case "left": key = "\u{F702}"
        case "right": key = "\u{F703}"
        default:
            if last.count > 1, last.hasPrefix("f"), let number = Int(last.dropFirst()), (1...35).contains(number) {
                key = String(UnicodeScalar(0xF704 + number - 1).map(Character.init) ?? " ")
            } else if last.count == 1 {
                key = last
            } else {
                return nil
            }
        }
        self.init(key: key, modifiers: modifiers, keyCode: Self.keyCodes[key] ?? (key.unicodeScalars.first.flatMap { scalar -> UInt16? in
            // F1 to F12, which the global shortcut can also take.
            let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
            let index = Int(scalar.value) - 0xF704
            return functionKeys.indices.contains(index) ? functionKeys[index] : nil
        }))
    }
}
