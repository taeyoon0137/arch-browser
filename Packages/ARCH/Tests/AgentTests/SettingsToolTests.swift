// The settings and keychain tools of an in-app session (docs/agents.md, Tools ▸ Settings), through a fake host: the reads run in every mode; set_setting, the site permission, site rule, site search, and shortcut changes, the settings actions, and the keychain writes follow the mode alone (Read Only refuses, Ask Before Acting asks once on the card, the other modes act); another Persona is reached only with a tab range that covers it.
import AgentControl
import AI
import Combine
import Foundation
import Testing
@testable import Agent

/// What the fake host's settings side holds and was asked to do.
@MainActor final class FakeSettingsStore: ObservableObject {
    var values: [String: AgentSettingValue] = ["general.searchEngine": .text("google"), "hooks.allowShellScripts": .bool(false)]
    var rows: [UUID: [Int]] = [:]
    var permissions: [UUID: [AgentSitePermissionInfo]] = [:]
    var rules: [AgentSiteRuleInfo] = []
    var searches: [AgentSiteSearchInfo] = []
    var keys: [String: String] = ["ai/provider-1": "sk-test"]
    @Published var calls: [String] = []
    /// Runs inside a setting's write, such as to end the turn while the change runs.
    var onWrite: (() -> Void)?
    var providers: [AIProviderConfiguration] = []
    var providerKeys: [AIProviderID: String] = [:]
    /// Makes a provider's key fail after the provider is saved, as the Keychain can.
    var failsKey = false
    /// Read when Relaunch runs: whether the activity log already held its call.
    var recordCheck: (() -> Bool)?
    var sawRecordBeforeRelaunch: Bool?
}

extension FakeHost: AgentAISettingsHost {
    func aiProviders() -> [AIProviderConfiguration] { Self.settingsStore.providers }

    func saveAIProvider(_ provider: AIProviderConfiguration, key: String?) async -> Result<String, AgentSettingRefusal> {
        let store = Self.settingsStore
        if let index = store.providers.firstIndex(where: { $0.id == provider.id }) { store.providers[index] = provider } else { store.providers.append(provider) }
        if store.failsKey {
            store.onWrite?()
            return .failure(AgentSettingRefusal("The Keychain refused the key.", didChange: true))
        }
        if let key { store.providerKeys[provider.id] = key.isEmpty ? nil : key }
        store.calls.append("provider \(provider.name)")
        return .success("Saved.")
    }

    func removeAIProvider(_ id: AIProviderID) async -> Result<String, AgentSettingRefusal> {
        Self.settingsStore.providers.removeAll { $0.id == id }
        Self.settingsStore.calls.append("remove provider")
        return .success("Removed.")
    }

    func presetAIProvider(_ kind: AIAgentKind) async -> AIProviderConfiguration { kind.preset(executable: URL(fileURLWithPath: "/usr/local/bin/\(kind.executableName)")) }
}

extension FakeHost: AgentSettingsHost, AgentKeychainHost {
    static var settingsStore = FakeSettingsStore()

    func settingsRegistry() -> [AgentSetting] {
        let store = Self.settingsStore
        return [
            AgentSetting("general.searchEngine", "Search engine", pane: "General", kind: .choice, choices: { [AgentSettingChoice("google", "Google"), AgentSettingChoice("duckDuckGo", "DuckDuckGo")] },
                         canReset: true, read: { _ in store.values["general.searchEngine"] },
                         write: { value, _ in
                             store.values["general.searchEngine"] = value == .reset ? .text("google") : value
                             store.calls.append("set general.searchEngine")
                         }),
            AgentSetting("hooks.allowShellScripts", "Allow Shell Scripts", pane: "AI ▸ Hooks", kind: .toggle, read: { _ in store.values["hooks.allowShellScripts"] },
                         write: { value, _ in
                             store.onWrite?()
                             store.values["hooks.allowShellScripts"] = value
                             store.calls.append("set hooks.allowShellScripts")
                         }),
            AgentSetting("sidebar.archiveAfterHours", "Archive open tabs", pane: "Sidebar", kind: .number(0...100), read: { _ in .number(12) },
                         write: { _, _ in store.calls.append("set sidebar.archiveAfterHours") }),
            AgentSetting("sidebar.favoriteRows", "Pinned tabs per row", pane: "Sidebar", kind: .list, isPerPersona: true,
                         read: { personaID in .list((store.rows[personaID] ?? []).map(String.init)) },
                         write: { value, personaID in
                             guard case .list(let items) = value else { return }
                             store.rows[personaID] = items.compactMap { Int($0) }
                             store.calls.append("set rows")
                         }),
            AgentSetting("ai.excludedSites", "AI Is Off on These Sites", pane: "AI ▸ Sites", kind: .list, read: { _ in .list([]) },
                         write: { _, _ in throw AgentSettingRefusal("nope is not a site.") }),
        ]
    }

    func settingsActions() -> [AgentSettingsAction] {
        [AgentSettingsAction(id: "relaunch", title: "Relaunch", pane: "General", isOffered: false, endsSession: true),
         AgentSettingsAction(id: "checkForUpdates", title: "Check Now", pane: "General ▸ Updates", isOffered: true)]
    }

    func runSettingsAction(_ id: String, argument: String?) async -> Result<String, AgentSettingRefusal> {
        if id == "relaunch" { Self.settingsStore.sawRecordBeforeRelaunch = Self.settingsStore.recordCheck?() }
        Self.settingsStore.calls.append("action \(id)")
        return .success("Checking.")
    }

    func sitePermissions(inPersona personaID: UUID) -> [AgentSitePermissionInfo] { Self.settingsStore.permissions[personaID] ?? [] }

    func setSitePermission(_ decision: String?, permission: String, origin: String, inPersona personaID: UUID) -> Result<String, AgentSettingRefusal> {
        Self.settingsStore.permissions[personaID, default: []].removeAll { $0.origin == origin && $0.permission == permission }
        if let decision { Self.settingsStore.permissions[personaID, default: []].append(AgentSitePermissionInfo(origin: origin, permission: permission, decision: decision)) }
        Self.settingsStore.calls.append("permission \(origin) \(permission) \(decision ?? "nil")")
        return .success("Done.")
    }

    func siteRules() -> [AgentSiteRuleInfo] { Self.settingsStore.rules }

    func saveSiteRule(id: UUID?, site: String, spaceID: UUID, window: String) -> Result<UUID, AgentSettingRefusal> {
        let id = id ?? UUID()
        let personaID = Self.workPersona.id == spaceID ? Self.workPersona.id : Self.defaultPersona.id
        Self.settingsStore.rules.removeAll { $0.id == id }
        Self.settingsStore.rules.append(AgentSiteRuleInfo(id: id, site: site, spaceID: spaceID, personaID: personaID, window: window))
        Self.settingsStore.calls.append("rule \(site)")
        return .success(id)
    }

    func removeSiteRule(_ id: UUID) -> Result<Void, AgentSettingRefusal> {
        Self.settingsStore.rules.removeAll { $0.id == id }
        Self.settingsStore.calls.append("remove rule")
        return .success(())
    }

    func siteSearchShortcuts() -> [AgentSiteSearchInfo] { Self.settingsStore.searches }

    func saveSiteSearch(id: UUID?, keyword: String, name: String, url: String) -> Result<UUID, AgentSettingRefusal> {
        let id = id ?? UUID()
        Self.settingsStore.searches.append(AgentSiteSearchInfo(id: id, keyword: keyword, name: name, url: url))
        Self.settingsStore.calls.append("search \(keyword)")
        return .success(id)
    }

    func removeSiteSearch(_ id: UUID) -> Result<Void, AgentSettingRefusal> {
        Self.settingsStore.searches.removeAll { $0.id == id }
        Self.settingsStore.calls.append("remove search")
        return .success(())
    }

    func keyboardShortcuts() -> [AgentShortcutInfo] {
        [AgentShortcutInfo(id: "newTab:", menu: "File", title: "New Tab", shortcut: "⌘T", defaultShortcut: "⌘T", isChanged: false)]
    }

    func setKeyboardShortcut(_ commandID: String, shortcut: String?) -> Result<String, AgentSettingRefusal> {
        Self.settingsStore.calls.append("shortcut \(commandID) \(shortcut ?? "nil")")
        return .success("Done.")
    }

    func resetKeyboardShortcut(_ commandID: String) -> Result<String, AgentSettingRefusal> {
        Self.settingsStore.calls.append("reset \(commandID)")
        return .success("Done.")
    }

    var dataFolder: URL { URL(fileURLWithPath: "/tmp/ArchTestData", isDirectory: true) }

    func keychainItems(inPersonas personaIDs: [UUID]) async -> [AgentKeychainItem] {
        var items = [AgentKeychainItem(id: "ai/provider-1", kind: "aiProviderKey", name: "Provider", detail: "An API key.", isSet: Self.settingsStore.keys["ai/provider-1"] != nil, isWritable: true),
                     AgentKeychainItem(id: "seal/agent.json", kind: "sealKey", name: "agent.json seal", detail: "Seals agent.json.", isSet: nil, isWritable: false)]
        if personaIDs.contains(Self.workPersona.id) {
            items.append(AgentKeychainItem(id: "plugin/work/token", kind: "pluginSecret", name: "Work token", detail: "A plugin's secret.", personaID: Self.workPersona.id, isSet: true, isWritable: true))
        }
        return items
    }

    func readKeychainItem(_ id: String) async -> Result<String?, AgentSettingRefusal> { .success(Self.settingsStore.keys[id]) }

    func writeKeychainItem(_ id: String, value: String) async -> Result<Void, AgentSettingRefusal> {
        Self.settingsStore.keys[id] = value
        Self.settingsStore.calls.append("write \(id)")
        return .success(())
    }

    func deleteKeychainItem(_ id: String) async -> Result<Void, AgentSettingRefusal> {
        Self.settingsStore.keys[id] = nil
        Self.settingsStore.calls.append("delete \(id)")
        return .success(())
    }
}

/// Waits until `condition` holds, checking it after each change `changes` announce, with no time limit, so that a loaded machine does not fail the wait.
@MainActor func whenTrue(after changes: [AnyPublisher<Void, Never>], _ condition: @escaping @MainActor () -> Bool) async {
    if condition() { return }
    /// Touched on the main actor only: the changes are received there.
    final class Wait: @unchecked Sendable {
        var continuation: CheckedContinuation<Void, Never>?
        var subscription: AnyCancellable?
    }
    let wait = Wait()
    await withCheckedContinuation { continuation in
        wait.continuation = continuation
        // An object announces a change before it makes it, so the check runs on the main queue's next turn, after it.
        wait.subscription = Publishers.MergeMany(changes).receive(on: DispatchQueue.main).sink { _ in
            MainActor.assumeIsolated {
                guard condition(), let continuation = wait.continuation else { return }
                wait.continuation = nil
                wait.subscription?.cancel()
                wait.subscription = nil
                continuation.resume()
            }
        }
    }
}

/// Waits for a card of `ownerID` or for `call` to end, whichever comes first, with no time limit, so that a loaded machine does not fail the wait; nil when the call ended without a card.
@MainActor func firstCard(of ownerID: UUID, in approvals: AgentApprovals, or call: Task<AgentToolResult, Never>) async -> AgentApproval? {
    /// Touched on the main actor only: `pending` publishes there, and the watcher runs there.
    final class Wait: @unchecked Sendable {
        var continuation: CheckedContinuation<AgentApproval?, Never>?
        var subscription: AnyCancellable?
        var isDone = false
        var card: AgentApproval?
        func finish(_ card: AgentApproval?) {
            guard !isDone else { return }
            isDone = true
            self.card = card
            subscription?.cancel()
            subscription = nil
            continuation?.resume(returning: card)
            continuation = nil
        }
        func attach(_ continuation: CheckedContinuation<AgentApproval?, Never>) {
            if isDone { continuation.resume(returning: card) } else { self.continuation = continuation }
        }
    }
    let wait = Wait()
    // `pending` publishes before the value is set, with the new cards, and with the current ones at once.
    wait.subscription = approvals.$pending.sink { cards in
        if let card = cards.first(where: { $0.ownerID == ownerID }) { wait.finish(card) }
    }
    let watcher = Task { @MainActor in
        _ = await call.value
        wait.finish(approvals.pending.first { $0.ownerID == ownerID })
    }
    let card = await withCheckedContinuation { wait.attach($0) }
    watcher.cancel()
    return card
}

@MainActor @Suite(.serialized) struct SettingsToolTests {
    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Change my settings", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        await whenTrue(after: [session.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    @Test func settingsToolsFollowTheSessionsModeAndRange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        store.recordCheck = { service.activity.entries.contains { $0.tool == "run_settings_action" } }
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        // Read Only reads every setting, the structured ones, and the data folder, and changes none.
        let listed = await call(tools, "list_settings")
        #expect(listed.status == .ok && listed.text.contains("general.searchEngine (choice): Search engine = google") && listed.text.contains("hooks.allowShellScripts (toggle)"))
        #expect(listed.text.contains("relaunch: Relaunch (General), not offered now, quits Arch and ends this session"))
        #expect(await call(tools, "list_settings", ["pane": "hooks"]).text.contains("general.searchEngine") == false)
        #expect(await call(tools, "data_folder").text.contains("/tmp/ArchTestData"))
        #expect(await call(tools, "list_shortcuts").text.contains("New Tab (newTab:): ⌘T"))
        let refused = await call(tools, "set_setting", ["key": "hooks.allowShellScripts", "value": "true"])
        #expect(refused.status != .ok && store.calls.isEmpty)

        // Act in Agent Tabs changes at once: Allow Shell Scripts, a choice by its title, a reset, and the structured settings.
        session.setMode(.actInAgentTabs)
        let shell = await call(tools, "set_setting", ["key": "hooks.allowShellScripts", "value": "true"])
        #expect(shell.status == .ok && store.values["hooks.allowShellScripts"] == .bool(true) && service.approvals.pending.isEmpty)
        #expect(await call(tools, "set_setting", ["key": "general.searchEngine", "value": "DuckDuckGo"]).status == .ok && store.values["general.searchEngine"] == .text("duckDuckGo"))
        #expect(await call(tools, "set_setting", ["key": "general.searchEngine"]).status == .ok && store.values["general.searchEngine"] == .text("google"))
        #expect(await call(tools, "set_setting", ["key": "hooks.allowShellScripts"]).code == "invalidArguments")
        #expect(await call(tools, "set_setting", ["key": "sidebar.archiveAfterHours", "value": "500"]).code == "invalidArguments")
        #expect(await call(tools, "set_setting", ["key": "general.searchEngine", "value": "bing"]).code == "invalidArguments")
        #expect(await call(tools, "set_setting", ["key": "missing", "value": "1"]).code == "settingNotFound")
        #expect(await call(tools, "set_setting", ["key": "ai.excludedSites", "value": "[\"nope\"]"]).code == "settingRefused")
        #expect(await call(tools, "set_setting", ["key": "sidebar.favoriteRows", "value": "[\"3\", \"2\"]"]).status == .ok && store.rows[FakeHost.defaultPersona.id] == [3, 2])
        // An action that quits Arch answers first and runs a moment later; an action Settings dims still runs, as the mode decides.
        let relaunch = await call(tools, "run_settings_action", ["action": "relaunch"])
        #expect(relaunch.status == .ok && relaunch.structured?["endsSession"] == .bool(true) && !store.calls.contains("action relaunch"))
        await whenTrue(after: [store.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { store.calls.contains("action relaunch") }
        #expect(store.sawRecordBeforeRelaunch == true)
        #expect(await call(tools, "run_settings_action", ["action": "checkForUpdates"]).status == .ok && store.calls.last == "action checkForUpdates")
        #expect(await call(tools, "set_site_permission", ["site": "https://example.com", "permission": "popups", "decision": "allow"]).status == .ok)
        #expect(await call(tools, "list_site_permissions").text.contains("https://example.com: popups allow"))
        #expect(await call(tools, "remove_site_permission", ["site": "https://example.com", "permission": "popups"]).status == .ok)
        let space = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let saved = await call(tools, "save_site_rule", ["site": "example.org", "space": .string(space.name)])
        #expect(saved.status == .ok && store.rules.count == 1)
        #expect(await call(tools, "list_site_rules").text.contains("example.org opens in Default / \(space.name)"))
        #expect(await call(tools, "remove_site_rule", ["rule": .string(store.rules[0].id.uuidString)]).status == .ok && store.rules.isEmpty)
        #expect(await call(tools, "save_site_search", ["keyword": "ex", "url": "https://example.com/?q=%s"]).status == .ok)
        #expect(await call(tools, "remove_site_search", ["shortcut": "ex"]).status == .ok && store.searches.isEmpty)
        #expect(await call(tools, "set_shortcut", ["command": "newTab:", "shortcut": "cmd+shift+n"]).status == .ok && store.calls.last == "shortcut newTab: cmd+shift+n")
        #expect(await call(tools, "reset_shortcut", ["command": "newTab:"]).status == .ok)

        // Ask Before Acting asks once on the card; Allow changes it.
        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "set_setting", ["key": "hooks.allowShellScripts", "value": "false"]) }
        await whenTrue(after: [service.approvals.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Change the setting \u{201C}Allow Shell Scripts\u{201D}" && store.values["hooks.allowShellScripts"] == .bool(true))
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && store.values["hooks.allowShellScripts"] == .bool(false))

        // A per-Persona setting of another Persona, and a site rule in its space, need a tab range that reaches it.
        session.setMode(.alwaysAllow)
        #expect(await call(tools, "list_settings", ["persona": "Work"]).code == "personaNotFound")
        let workSpace = try #require(harness.host.spaces(in: FakeHost.workPersona.id).first)
        #expect(await call(tools, "save_site_rule", ["site": "work.example", "space": .string(workSpace.id.uuidString)]).code == AgentRule.p17.rawValue)
        session.setTabRange(.allPersonas)
        #expect(await call(tools, "set_setting", ["key": "sidebar.favoriteRows", "value": "4", "persona": "work"]).status == .ok && store.rows[FakeHost.workPersona.id] == [4])
    }

    @Test func keychainToolsReadInEveryModeAndChangeAsTheModeAllows() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        let listed = await call(tools, "list_keychain_items")
        #expect(listed.status == .ok && listed.text.contains("ai/provider-1") && !listed.text.contains("plugin/work/token"))
        let read = await call(tools, "read_keychain_item", ["item": "ai/provider-1"])
        #expect(read.status == .ok && read.structured?["value"] == "sk-test")
        #expect(await call(tools, "set_keychain_item", ["item": "ai/provider-1", "value": "sk-new"]).status != .ok && store.calls.isEmpty)

        session.setMode(.actInAgentTabs)
        #expect(await call(tools, "set_keychain_item", ["item": "ai/provider-1", "value": "sk-new"]).status == .ok && store.keys["ai/provider-1"] == "sk-new")
        #expect(await call(tools, "set_keychain_item", ["item": "seal/agent.json", "value": "x"]).code == "keychainRefused")
        #expect(await call(tools, "read_keychain_item", ["item": "plugin/work/token"]).code == "itemNotFound")
        session.setTabRange(.allPersonas)
        #expect(await call(tools, "delete_keychain_item", ["item": "plugin/work/token"]).status == .ok && store.calls.last == "delete plugin/work/token")
    }

    /// The settings tool answers a change that ran with its result even when the turn ended while it ran.
    @Test func aChangeThatRanAnswersAfterTheTurnEnds() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        let (session, _) = try await start(service, harness, mode: .alwaysAllow)
        store.onWrite = { session.stop() }
        let tools = AgentToolHost(host: harness.host)
        let changed = await tools.runSession(AgentToolCall(name: "set_setting", arguments: ["key": "hooks.allowShellScripts", "value": "true"]), in: session, searchesHistory: false)
        #expect(changed.result.status == .ok && changed.result.structured?["value"] == .bool(true) && store.values["hooks.allowShellScripts"] == .bool(true))
        #expect(changed.step == "Change the setting \u{201C}Allow Shell Scripts\u{201D}")
    }

    /// In the session itself, a change that ran keeps its result and its step when Stop ends the turn while it runs.
    @Test func aSessionKeepsTheResultOfAChangeStopInterrupted() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        store.onWrite = { session.stop() }
        let changed = await call(tools, "set_setting", ["key": "hooks.allowShellScripts", "value": "true"])
        #expect(changed.status == .ok && changed.structured?["value"] == .bool(true) && store.values["hooks.allowShellScripts"] == .bool(true))
        #expect(service.activity.entries.contains { $0.event == .toolCall && $0.tool == "set_setting" })
    }

    /// A session whose range reaches no Persona, as a private window's with This Space's Tabs: per-Persona settings, site permissions, and plugin secrets are refused with P17, while app-wide settings follow the mode.
    @Test func aPrivateWindowsSessionReachesNoPersonasSettings() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        let privateID = UUID()
        harness.host.privateSessions.insert(privateID)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        var request = AgentService.SessionStart(task: "Change my settings", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .alwaysAllow, model: nil, effort: nil)
        request.privateSessionID = privateID
        request.tabRange = .space
        let session = try service.startSession(request)
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        await whenTrue(after: [session.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { session.model != nil }
        let tools = service.sessionTools(for: session)

        #expect(await call(tools, "set_setting", ["key": "sidebar.favoriteRows", "value": "3"]).code == AgentRule.p17.rawValue && store.rows.isEmpty)
        #expect(await call(tools, "list_site_permissions").code == AgentRule.p17.rawValue)
        #expect(await call(tools, "set_site_permission", ["site": "https://example.com", "permission": "popups", "decision": "allow"]).code == AgentRule.p17.rawValue)
        #expect(await call(tools, "list_settings").text.contains("per-Persona values are out of this session's reach"))
        #expect(await call(tools, "set_setting", ["key": "hooks.allowShellScripts", "value": "true"]).status == .ok)
        #expect(await call(tools, "list_keychain_items").text.contains("plugin/work/token") == false)
    }

    /// A session with This Space's Tabs saves site rules for its own space alone.
    @Test func aSpaceRangeSavesSiteRulesForItsOwnSpaceAlone() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        session.setTabRange(.space)
        let spaces = harness.host.spaces(in: FakeHost.defaultPersona.id)
        #expect(await call(tools, "save_site_rule", ["site": "example.org", "space": .string(spaces[1].name)]).code == AgentRule.p17.rawValue && store.rules.isEmpty)
        #expect(await call(tools, "save_site_rule", ["site": "example.org", "space": .string(spaces[0].name)]).status == .ok && store.rules.count == 1)
    }

    /// Providers follow the mode alone: Read Only lists them, the acting modes add, change, and remove them, and a key goes to the store's Keychain call.
    @Test func providerToolsFollowTheMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        #expect(await call(tools, "list_ai_providers").text.contains("No AI providers"))
        #expect(await call(tools, "save_ai_provider", ["preset": "claudeCode"]).status != .ok && store.providers.isEmpty)
        session.setMode(.actInAgentTabs)
        let added = await call(tools, "save_ai_provider", ["provider": #"{"name": "Local", "kind": {"http": {"format": "chatCompletions", "baseURL": "http://localhost:8080/v1"}}, "models": [{"name": "small", "inputCharacterLimit": 5000}], "limits": {"concurrentRequests": 2, "requestsPerMinute": 30}}"#, "key": "sk-local"])
        #expect(added.status == .ok && store.providers.count == 1 && store.providers[0].limits.requestsPerMinute == 30 && store.providers[0].models[0].inputCharacterLimit == 5000)
        let id = store.providers[0].id
        #expect(store.providerKeys[id] == "sk-local")
        #expect(await call(tools, "list_ai_providers").text.contains("\"baseURL\":\"http://localhost:8080/v1\""))
        #expect(await call(tools, "save_ai_provider", ["id": .string(id.rawValue), "provider": #"{"name": "Renamed"}"#]).status == .ok && store.providers[0].name == "Renamed" && store.providers[0].models.count == 1)
        #expect(await call(tools, "save_ai_provider", ["provider": "not json"]).code == "invalidArguments")
        #expect(await call(tools, "save_ai_provider", ["preset": "codex"]).status == .ok && store.providers.count == 2)
        #expect(await call(tools, "remove_ai_provider", ["id": "Renamed"]).status == .ok && store.providers.count == 1)
    }

    /// What the review found: a card that waited keeps the user's own edits made meanwhile and the store's key state, a new provider needs its kind, a name two providers share asks for an id, and a change that failed halfway keeps its result when Stop ends the turn.
    @Test func providerChangesFollowTheStoreAsItStands() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        let local = AIProviderConfiguration(name: "Local", kind: .http(AIHTTPConfiguration(format: .chatCompletions, baseURL: URL(string: "https://example.com/v1")!)), models: [AIModelConfiguration(name: "small")])
        store.providers = [local]
        let (session, tools) = try await start(service, harness, mode: .askBeforeActing)

        let asking = Task { await call(tools, "save_ai_provider", ["id": .string(local.id.rawValue), "provider": #"{"limits": {"concurrentRequests": 2}}"#]) }
        // The card, or the call's answer when it asked nothing, whatever the machine's load.
        guard let card = await firstCard(of: session.id, in: service.approvals, or: asking) else {
            let answer = await asking.value
            Issue.record("The change answered without a card: \(answer.status) \(answer.code ?? "") \(answer.text)")
            return
        }
        // The user edits the provider in Settings and saves its key while the card waits.
        store.providers[0].name = "Edited"
        store.providers[0].kind = .http(AIHTTPConfiguration(format: .chatCompletions, baseURL: URL(string: "https://example.com/v1")!, hasKey: true))
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok)
        #expect(store.providers[0].name == "Edited" && store.providers[0].limits.concurrentRequests == 2)
        guard case .http(let http) = store.providers[0].kind else { Issue.record("not http"); return }
        #expect(http.hasKey)

        session.setMode(.alwaysAllow)
        #expect(await call(tools, "save_ai_provider", ["provider": #"{"name": "No kind"}"#]).code == "invalidArguments" && store.providers.count == 1)
        store.providers.append(AIProviderConfiguration(name: "Edited", kind: .http(AIHTTPConfiguration(format: .messages, baseURL: URL(string: "https://example.org/")!))))
        #expect(await call(tools, "remove_ai_provider", ["id": "edited"]).code == "invalidArguments" && store.providers.count == 2)

        // A provider saved whose key then failed keeps its result, a refusal that says so, when Stop ends the turn meanwhile.
        store.failsKey = true
        store.onWrite = { session.stop() }
        let halfway = await call(tools, "save_ai_provider", ["id": .string(local.id.rawValue), "provider": #"{"name": "Renamed"}"#, "key": "sk"])
        #expect(halfway.code == "settingRefused" && halfway.text.contains("Keychain") && store.providers[0].name == "Renamed")
    }

    /// A command-line session's calls come over the control socket: Relaunch runs once its call is recorded, and a change that ran is recorded when Stop ends the turn while it runs.
    @Test func aSocketSessionRecordsBeforeRelaunchAndKeepsAStoppedChange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        store.recordCheck = { service.activity.entries.contains { $0.tool == "run_settings_action" } }
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Change my settings", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .alwaysAllow, model: nil, effort: nil))
        let cli = try #require(harness.runners.last)
        let pid: pid_t = 4343
        harness.addProcess(pid, parent: 1)
        harness.addProcess(getpid(), parent: pid)
        cli.startProcess(pid)
        cli.emit(.ready(SessionToolTests.model))
        // The socket appears on disk, which announces nothing, so a tick checks it again besides the session's changes; no time limit applies.
        await whenTrue(after: [session.objectWillChange.map { _ in }.eraseToAnyPublisher(), Timer.publish(every: 0.01, on: .main, in: .common).autoconnect().map { _ in }.eraseToAnyPublisher()]) { harness.socketExists && session.state == .running }
        let peer = try TestClient(harness.location)
        #expect(try await peer.hello(ticket: session.ticket?.text).status == .bound)

        let relaunch = try await peer.callTool("run_settings_action", ["action": "relaunch"])
        #expect(relaunch.status == .ok)
        await whenTrue(after: [store.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { store.calls.contains("action relaunch") }
        #expect(store.sawRecordBeforeRelaunch == true)

        store.onWrite = { session.stop() }
        try peer.connection.send(.request(id: .number(77), method: AgentControlMethod.toolsCall, params: AgentToolCall(name: "set_setting", arguments: ["key": "hooks.allowShellScripts", "value": "true"]).params))
        await whenTrue(after: [service.activity.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { service.activity.entries.contains { $0.tool == "set_setting" } }
        #expect(store.values["hooks.allowShellScripts"] == .bool(true))
    }

    /// A plugin's call runs Relaunch only once the call is recorded.
    @Test func aPluginsRelaunchRunsAfterItsRecord() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        store.recordCheck = { service.activity.entries.contains { $0.tool == "run_settings_action" } }
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        choice.approvals = .automatic
        #expect(await service.setPluginGrant(choice, pluginID: "org.example.settings", name: "Settings Plugin", personaID: FakeHost.defaultPersona.id,
                                            spaceID: try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first?.id)))
        let result = await service.callPluginTool(AgentToolCall(name: "run_settings_action", arguments: ["action": "relaunch"]), accessID: UUID(), pluginID: "org.example.settings",
                                                  name: "Settings Plugin", personaID: FakeHost.defaultPersona.id, searchesHistory: false)
        #expect(result.status == .ok)
        await whenTrue(after: [store.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { store.calls.contains("action relaunch") }
        #expect(store.sawRecordBeforeRelaunch == true)
    }

    /// A plugin's call that answered `approvalPending` runs Relaunch once its record is made, and still runs it when the plugin's access ended while the card waited.
    @Test func aPluginsWaitingRelaunchRunsAfterItsRecordEvenWhenTheAccessEnded() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.answerWait = 0.2
        let service = try await harness.makeOpenService()
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        func recorded() -> Int { service.activity.entries.filter { $0.tool == "run_settings_action" }.count }
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        choice.approvals = .ask
        #expect(await service.setPluginGrant(choice, pluginID: "org.example.settings", name: "Settings Plugin", personaID: FakeHost.defaultPersona.id,
                                            spaceID: try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first?.id)))
        let accessID = UUID()
        func relaunch() async -> AgentToolResult {
            await service.callPluginTool(AgentToolCall(name: "run_settings_action", arguments: ["action": "relaunch"]), accessID: accessID, pluginID: "org.example.settings",
                                         name: "Settings Plugin", personaID: FakeHost.defaultPersona.id, searchesHistory: false)
        }

        // The access is current: the record comes first, then Relaunch.
        store.recordCheck = { recorded() == 1 }
        #expect(await relaunch().status == .approvalPending)
        let card = try #require(service.approvals.pending.first)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        await whenTrue(after: [store.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { store.calls.contains("action relaunch") }
        #expect(store.sawRecordBeforeRelaunch == true && recorded() == 1)

        // The access ends once the call has run and before its record: nothing is recorded for it, and Relaunch still runs.
        store.calls = []
        store.sawRecordBeforeRelaunch = nil
        store.recordCheck = { recorded() == 1 }
        #expect(await relaunch().status == .approvalPending)
        let later = try #require(service.approvals.pending.first)
        let access = try #require(service.pluginAccesses[accessID])
        let box = try #require(access.state.pendingCalls.values.first { $0.outcome == nil })
        let wasCurrent = access.isCurrent
        access.isCurrent = { box.outcome == nil && wasCurrent() }
        #expect(await service.approvals.answer(later.id, with: .allowOnce))
        await whenTrue(after: [store.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { store.calls.contains("action relaunch") }
        #expect(store.sawRecordBeforeRelaunch == true && recorded() == 1)
    }

    /// An outside client's call that answered `approvalPending`: the `approval_wait` waiting on it replies before Relaunch runs, and with none waiting, Relaunch runs once the call is recorded.
    @Test func anOutsideClientsApprovalWaitRepliesBeforeRelaunch() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        // A short answer wait, so that each call answers approvalPending; the approval_wait gets a long one, which the card's answer ends at once.
        service.setCallAnswerSeconds(1)
        #expect(service.settings.callAnswerSeconds == 1)
        let store = FakeSettingsStore()
        FakeHost.settingsStore = store
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, duration: .day)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        func recordedRelaunch() -> Bool { service.activity.entries.contains { $0.tool == "run_settings_action" && $0.outcome == "ok" } }

        // An approval_wait waits on the call when the user answers: its reply goes before Relaunch, which still follows the call's record.
        store.recordCheck = { recordedRelaunch() && service.activity.entries.contains { $0.tool == "approval_wait" } }
        let first = try await client.callTool("run_settings_action", ["action": "relaunch"])
        #expect(first.status == .approvalPending)
        let handle = try #require(first.approval)
        let card = try #require(service.approvals.pending.first)
        service.setCallAnswerSeconds(600)
        try client.connection.send(.request(id: .number(91), method: AgentControlMethod.toolsCall, params: AgentToolCall(name: "approval_wait", arguments: ["approval": .string(handle)]).params))
        // The answer comes once the approval_wait waits on the call.
        let grant = try #require(service.grants.first)
        try await waitUntil { (service.state(for: grant).pendingCalls[handle]?.waiters ?? 0) > 0 }
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        var answer: AgentToolResult?
        while answer == nil {
            if case .result(.number(91), let payload) = try await client.receive() { answer = try payload.decode(as: AgentToolResult.self) }
        }
        #expect(answer?.status == .ok && answer?.structured?["endsSession"] == .bool(true))
        await whenTrue(after: [store.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { store.calls.contains("action relaunch") }
        #expect(store.sawRecordBeforeRelaunch == true && store.calls.filter { $0 == "action relaunch" }.count == 1)

        // No approval_wait waits: Relaunch runs once the call is recorded, without one.
        store.calls = []
        store.sawRecordBeforeRelaunch = nil
        store.recordCheck = { service.activity.entries.filter { $0.tool == "run_settings_action" && $0.outcome == "ok" }.count == 2 }
        service.setCallAnswerSeconds(1)
        #expect(try await client.callTool("run_settings_action", ["action": "relaunch"]).status == .approvalPending)
        let later = try #require(service.approvals.pending.first)
        #expect(await service.approvals.answer(later.id, with: .allowOnce))
        await whenTrue(after: [store.objectWillChange.map { _ in }.eraseToAnyPublisher()]) { store.calls.contains("action relaunch") }
        #expect(store.sawRecordBeforeRelaunch == true && store.calls.count == 1)
    }

    /// Reads are offered in Read Only; changes wait for the user and deletions are destructive.
    @Test func catalogClassesTheSettingsTools() {
        let tools = Dictionary(uniqueKeysWithValues: AgentToolCatalog.settingsTools.map { ($0.name, $0) })
        for name in ["list_settings", "list_site_permissions", "list_site_rules", "list_site_search", "list_shortcuts", "list_keychain_items", "read_keychain_item", "data_folder", "list_ai_providers"] {
            #expect(tools[name]?.toolClass == .reads)
        }
        for name in ["set_setting", "run_settings_action", "set_site_permission", "remove_site_permission", "save_site_rule", "remove_site_rule", "save_site_search", "remove_site_search",
                     "set_shortcut", "reset_shortcut", "set_keychain_item", "delete_keychain_item", "save_ai_provider", "remove_ai_provider"] {
            #expect(tools[name]?.toolClass == .interacts && tools[name]?.traits.contains(.waitsForUser) == true)
        }
        for name in ["run_settings_action", "remove_site_permission", "remove_site_rule", "remove_site_search", "delete_keychain_item", "remove_ai_provider"] {
            #expect(tools[name]?.traits.contains(.destructive) == true)
        }
        #expect(AgentToolCatalog.settingsTools.allSatisfy { AgentToolHost.servedTools.contains($0.name) })
    }
}
