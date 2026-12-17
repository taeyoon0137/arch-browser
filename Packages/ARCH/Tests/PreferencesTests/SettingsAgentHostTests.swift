// The settings host: its shortcut parser, its registry's keys, and that each entry kept in UserDefaults reads and writes the key Settings' control stores (@AppStorage) and resets to the control's default.
import Agent
import AppKit
import ARCHEngine
import ARCHTestSupport
import Browsing
import Plugins
import Testing
@testable import Preferences

@MainActor
@Suite(.serialized) struct SettingsAgentHostTests {
    private let host = SettingsAgentHost()

    private func entry(_ key: String) throws -> AgentSettingProbe {
        AgentSettingProbe(setting: try #require(host.settingsRegistry().first { $0.key == key }))
    }

    /// Runs the body with the defaults key as it was put back afterwards.
    /// Runs `body` and puts back what the standard defaults held under each key, since the registry's entries write the standard defaults, as the controls do.
    private func keeping(_ defaultsKeys: String..., body: () async throws -> Void) async rethrows {
        let saved = defaultsKeys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(defaultsKeys, saved) { UserDefaults.standard.set(value, forKey: key) } }
        try await body()
    }

    @Test func parsesWrittenShortcuts() {
        let shortcut = KeyShortcut(writing: "cmd+shift+k")
        #expect(shortcut?.modifiers == [.command, .shift])
        #expect(shortcut?.key == "k")
        #expect(KeyShortcut(writing: "ctrl+opt+space")?.key == " ")
        #expect(KeyShortcut(writing: "f5")?.keyCode == 96)
        #expect(KeyShortcut(writing: "hyper+k") == nil)
        #expect(KeyShortcut(writing: "cmd+") == nil)
    }

    @Test func registryKeysAreUniqueAndIncludeEveryPane() {
        let keys = host.settingsRegistry().map(\.key)
        #expect(Set(keys).count == keys.count)
        for key in ["general.openLinksInSmallWindow", "general.automaticPictureInPicture", "general.defaultEngine", "general.searchEngine", "general.automaticPeek",
                    "general.regularWindowSites", "general.downloadsFolder", "general.askWhereToSaveDownloads", "general.language", "sidebar.favoriteColumns",
                    "sidebar.archiveAfterHours", "sidebar.unloadAfterHours", "appearance.appearance", "appearance.spaceTint", "plugins.askForTouchIDWhenGrantingBroadAccess",
                    "plugins.redirectsToFollow", "ai.default.models", "ai.automaticRequestsPerDay", "ai.monthlySpendingLimit", "ai.excludedSites", "flags.privateAPIs"] {
            #expect(keys.contains(key), "\(key)")
        }
    }

    @Test(arguments: [
        ("general.openLinksInSmallWindow", BrowserSession.opensLinksInSmallWindowKey, BrowserSession.opensLinksInSmallWindowByDefault),
        ("general.automaticPictureInPicture", AutomaticPictureInPictureSetting.defaultsKey, AutomaticPictureInPictureSetting.enabledByDefault),
        ("general.askWhereToSaveDownloads", BrowserSession.asksWhereToSaveDownloadsKey, false),
        ("general.automaticPeek", PeekPolicy.automaticPeekKey, PeekPolicy.automaticPeekByDefault),
        ("plugins.askForTouchIDWhenGrantingBroadAccess", PluginInstallTouchID.key, false),
    ])
    func togglesWriteTheControlsKey(key: String, defaultsKey: String, fallback: Bool) async throws {
        let probe = try entry(key)
        try await keeping(defaultsKey) {
            for isOn in [!fallback, fallback] {
                try await probe.setting.write(.bool(isOn), Persona.defaultID)
                #expect(UserDefaults.standard.object(forKey: defaultsKey) as? Bool == isOn)
                #expect(probe.setting.read(Persona.defaultID) == .bool(isOn))
            }
            try await probe.setting.write(.reset, Persona.defaultID)
            #expect(UserDefaults.standard.object(forKey: defaultsKey) == nil)
            #expect(probe.setting.read(Persona.defaultID) == .bool(fallback))
        }
    }

    @Test(arguments: [
        ("general.searchEngine", SearchEngine.defaultsKey, SearchEngine.bing.rawValue, SearchEngine.google.rawValue),
        ("appearance.spaceTint", TintStrength.defaultsKey, TintStrength.strong.rawValue, TintStrength.subtle.rawValue),
        ("appearance.appearance", AppearanceSetting.defaultsKey, AppearanceSetting.dark.rawValue, AppearanceSetting.system.rawValue),
    ])
    func choicesWriteTheControlsKey(key: String, defaultsKey: String, value: String, fallback: String) async throws {
        let probe = try entry(key)
        #expect(probe.setting.choices().contains { $0.value == value })
        try await keeping(defaultsKey) {
            try await probe.setting.write(.text(value), Persona.defaultID)
            #expect(UserDefaults.standard.string(forKey: defaultsKey) == value)
            #expect(probe.setting.read(Persona.defaultID) == .text(value))
            try await probe.setting.write(.reset, Persona.defaultID)
            #expect(UserDefaults.standard.object(forKey: defaultsKey) == nil)
            #expect(probe.setting.read(Persona.defaultID) == .text(fallback))
        }
        if key == "appearance.appearance" { NSApplication.shared.appearance = nil }
    }

    @Test(arguments: [
        ("sidebar.favoriteColumns", FavoriteTileLayout.columnsKey, FavoriteTileLayout.choices.lowerBound),
        ("plugins.redirectsToFollow", PluginRedirectSetting.key, 7),
    ])
    func numbersWriteTheControlsKey(key: String, defaultsKey: String, value: Int) async throws {
        let probe = try entry(key)
        try await keeping(defaultsKey) {
            try await probe.setting.write(.number(value), Persona.defaultID)
            #expect(UserDefaults.standard.object(forKey: defaultsKey) as? Int == value)
            #expect(probe.setting.read(Persona.defaultID) == .number(value))
            try await probe.setting.write(.reset, Persona.defaultID)
            #expect(UserDefaults.standard.object(forKey: defaultsKey) == nil)
        }
    }

    @Test func downloadsFolderStoresTheControlsPathAndRefusesAFile() async throws {
        let probe = try entry("general.downloadsFolder")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await keeping(BrowserSession.downloadsFolderKey) {
            try await probe.setting.write(.text(folder.path), Persona.defaultID)
            #expect(UserDefaults.standard.string(forKey: BrowserSession.downloadsFolderKey) == folder.standardizedFileURL.path)
            await #expect(throws: AgentSettingRefusal.self) { try await probe.setting.write(.text(folder.appendingPathComponent("none").path), Persona.defaultID) }
        }
    }

    @Test func regularWindowSitesSaveTheSectionsList() async throws {
        let probe = try entry("general.regularWindowSites")
        // Reading the list also records that it uses `*.` for subdomains (`RegularWindowSites.exactHostsKey`), which goes back too.
        try await keeping("ARCHRegularWindowSites", "ARCHRegularWindowSitesExactHosts") {
            try await probe.setting.write(.list(["example.com", "*.example.org"]), Persona.defaultID)
            #expect(RegularWindowSites().hosts == ["example.com", "*.example.org"])
            #expect(probe.setting.read(Persona.defaultID) == .list(["example.com", "*.example.org"]))
        }
    }

    /// The sidebar's hours are choices that write the hours as the pickers store them and reset to the default hours.
    @Test(arguments: [
        ("sidebar.archiveAfterHours", BrowserSession.archiveAfterHoursKey, 168, BrowserSession.archiveAfterHoursByDefault),
        ("sidebar.unloadAfterHours", TabUnloading.unloadAfterHoursKey, 24, TabUnloading.unloadAfterHoursByDefault),
    ])
    func hoursWriteTheControlsKey(key: String, defaultsKey: String, value: Int, fallback: Int) async throws {
        let probe = try entry(key)
        try await keeping(defaultsKey) {
            try await probe.setting.write(.text(String(value)), Persona.defaultID)
            #expect(UserDefaults.standard.object(forKey: defaultsKey) as? Int == value)
            #expect(probe.setting.read(Persona.defaultID) == .text(String(value)))
            try await probe.setting.write(.reset, Persona.defaultID)
            #expect(UserDefaults.standard.object(forKey: defaultsKey) == nil)
            #expect(probe.setting.read(Persona.defaultID) == .text(String(fallback)))
        }
    }
}

/// Wraps an entry so that the arguments' tests read it by name.
@MainActor struct AgentSettingProbe {
    let setting: AgentSetting
}

/// The shortcut tools follow Settings ▸ Keyboard Shortcuts: a shortcut another command uses moves to the command, as Replace does, and a shortcut the recorder does not take fails.
@MainActor
@Suite struct SettingsAgentHostShortcutTests {
    private let suite = TestDefaults()
    private let store: UserDefaults
    private let settings: ShortcutSettings
    private let host: SettingsAgentHost
    private let menuBar = NSMenu()

    init() {
        store = suite.defaults
        // Without a global shortcut, the tests register no hot key.
        store.set(["newTabFromAnyApp": [String: Any]()], forKey: ShortcutSettings.defaultsKey)
        settings = ShortcutSettings(defaults: store)
        let edit = NSMenu(title: "Edit")
        let copy = NSMenuItem(title: "Copy", action: Selector("copy:"), keyEquivalent: "c")
        copy.keyEquivalentModifierMask = .command
        edit.addItem(copy)
        let minimize = NSMenuItem(title: "Minimize", action: Selector("minimize:"), keyEquivalent: "m")
        minimize.keyEquivalentModifierMask = .command
        edit.addItem(minimize)
        let item = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        item.submenu = edit
        menuBar.addItem(item)
        settings.manage(menuBar)
        host = SettingsAgentHost(shortcuts: settings)
    }

    private func shortcut(_ title: String) -> String? {
        host.keyboardShortcuts().first { $0.title == title }?.shortcut
    }

    private func id(_ title: String) throws -> String {
        try #require(host.keyboardShortcuts().first { $0.title == title }?.id)
    }

    @Test func takesAShortcutFromTheCommandThatUsedItAndRestoresTheDefaultBack() throws {
        let copyShortcut = shortcut("Copy")
        let result = host.setKeyboardShortcut(try id("Minimize"), shortcut: "cmd+c")
        guard case .success(let text) = result else { Issue.record("\(result)"); return }
        #expect(text.contains("Copy"))
        #expect(shortcut("Minimize") == copyShortcut)
        #expect(shortcut("Copy") == nil)

        let reset = host.resetKeyboardShortcut(try id("Copy"))
        guard case .success = reset else { Issue.record("\(reset)"); return }
        #expect(shortcut("Copy") == copyShortcut)
        #expect(shortcut("Minimize") == nil)
    }

    @Test func failsForAShortcutTheRecorderDoesNotTake() throws {
        guard case .failure = host.setKeyboardShortcut(try id("Minimize"), shortcut: "k") else { Issue.record("A menu command took a key without Command or Control."); return }
        guard case .failure = host.setKeyboardShortcut(try id("Minimize"), shortcut: "hyper+k") else { Issue.record("An unknown modifier was taken."); return }
        #expect(shortcut("Minimize") != nil)
    }

    /// The sidebar's hours take only the values the pickers offer, as choices.
    @Test func sidebarHoursAreThePickersChoices() {
        let registry = SettingsAgentHost().settingsRegistry()
        for key in ["sidebar.archiveAfterHours", "sidebar.unloadAfterHours"] {
            let setting = registry.first { $0.key == key }
            guard case .choice = setting?.kind else { Issue.record("\(key) is not a choice"); continue }
            #expect(Set(["0", "1", "12", "24", "168"]).isSubset(of: Set(setting?.choices().map(\.value) ?? [])))
        }
    }
}
