// The plugin tools of an in-app session (docs/agents.md, Tools ▸ Plugins from agents), through a fake host: list_plugins lists a Persona's plugins in every mode; the switch, the removal, private windows, revocation, settings, extension site access and actions, and the Web Store install follow the mode alone (Read Only refuses, Ask Before Acting asks once on the card, the other modes act); another Persona is reached only with a tab range that covers it.
import AgentControl
import Foundation
import Testing
@testable import Agent

/// What the fake host's plugin side holds and was asked to do.
@MainActor final class FakePluginStore {
    var plugins: [UUID: [AgentPluginInfo]] = [:]
    var calls: [String] = []
    /// The Persona, or private window's session, whose plugins run on a tab; a tab not named here is the default Persona's.
    var tabOwners: [UUID: UUID] = [:]
    /// The extension IDs whose engine on the tab runs no version of them.
    var missingOnTab: Set<String> = []
    /// Whether the Web Store's extensions ask for agent.browse.
    var storeUsesAgentTools = false
    /// The address of the popup an action opens for an agent, as the WebKit engine gives its page; nil for none, as on Chromium.
    var popupURL: URL?
    /// Whether an action without a popup yet may still open one for the agent, as on WebKit.
    var popupMayFollow = false
    /// The agents' popups, with their owners and the tabs their actions ran on.
    var popupSources: [UUID: (owner: UUID, tab: UUID)] = [:]
    /// The owners whose popups the service ended.
    var endedPopupOwners: [UUID] = []
}

extension FakeHost: AgentPluginHost {
    static var pluginStore = FakePluginStore()

    func installedPlugins(inPersona personaID: UUID) -> [AgentPluginInfo] { Self.pluginStore.plugins[personaID] ?? [] }

    func setPluginEnabled(_ id: String, _ isEnabled: Bool, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal> {
        guard let index = Self.pluginStore.plugins[personaID]?.firstIndex(where: { $0.id == id }) else { return .failure(AgentPluginRefusal("missing")) }
        Self.pluginStore.plugins[personaID]?[index].isEnabled = isEnabled
        Self.pluginStore.calls.append("enable \(id) \(isEnabled)")
        return .success(())
    }

    func removePlugin(_ id: String, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal> {
        Self.pluginStore.plugins[personaID]?.removeAll { $0.id == id }
        Self.pluginStore.calls.append("remove \(id)")
        return .success(())
    }

    func setPluginAllowsPrivateWindows(_ id: String, _ isAllowed: Bool, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal> {
        Self.pluginStore.calls.append("private \(id) \(isAllowed)")
        return .success(())
    }

    func revokePluginAccess(_ id: String, site: String?, permission: String?, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal> {
        Self.pluginStore.calls.append("revoke \(id) \(site ?? permission ?? "")")
        return .success(())
    }

    func allowExtensionOnSite(_ id: String, tab tabID: UUID) -> Result<Void, AgentPluginRefusal> {
        if Self.pluginStore.missingOnTab.contains(id) { return .failure(AgentPluginRefusal("The tab's engine runs no version of the extension.")) }
        Self.pluginStore.calls.append("allow \(id)")
        return .success(())
    }

    func runExtensionAction(_ id: String, tab tabID: UUID) -> Result<Void, AgentPluginRefusal> {
        Self.pluginStore.calls.append("action \(id)")
        return .success(())
    }

    func runExtensionAction(_ id: String, tab tabID: UUID, for ownerID: UUID) async -> Result<AgentExtensionActionPopup, AgentPluginRefusal> {
        Self.pluginStore.calls.append("action \(id) for agent")
        guard let url = Self.pluginStore.popupURL else { return .success(Self.pluginStore.popupMayFollow ? .mayFollow(seconds: 30) : .forTheUser) }
        return .success(.opened(openPopup(at: url, from: tabID, for: ownerID)))
    }

    /// A popup that joins the host's tabs as one of its owner's.
    @discardableResult func openPopup(at url: URL, from tabID: UUID, for ownerID: UUID) -> AgentTabInfo {
        let popup = AgentTabInfo(id: UUID(), spaceID: tabs.first { $0.id == tabID }?.spaceID, title: "Popup", url: url, isLoading: false, engine: .webKit, agentOwnerID: ownerID)
        tabs.append(popup)
        Self.pluginStore.popupSources[popup.id] = (ownerID, tabID)
        return popup
    }

    func extensionPopupSources(of ownerID: UUID) -> [(popup: UUID, tab: UUID)] {
        let open = Set(tabs.map(\.id))
        return Self.pluginStore.popupSources.filter { $0.value.owner == ownerID && open.contains($0.key) }.map { ($0.key, $0.value.tab) }
    }

    func endExtensionPopups(of ownerID: UUID) {
        Self.pluginStore.endedPopupOwners.append(ownerID)
    }

    func setPluginSetting(_ id: String, key: String, value: String?, inPersona personaID: UUID) async -> Result<Void, AgentPluginRefusal> {
        Self.pluginStore.calls.append("setting \(id) \(key)=\(value ?? "nil")")
        return .success(())
    }

    func installFromWebStore(_ extensionID: String, inPersona personaID: UUID) async -> Result<AgentInstalledPlugin, AgentPluginRefusal> {
        Self.pluginStore.calls.append("store \(extensionID)")
        return .success(AgentInstalledPlugin(id: "store.\(extensionID)", name: "Store Extension", usesAgentTools: Self.pluginStore.storeUsesAgentTools))
    }

    func pluginOwnerID(ofTab tabID: UUID) -> UUID? {
        guard tabs.contains(where: { $0.id == tabID }) else { return nil }
        return Self.pluginStore.tabOwners[tabID] ?? FakeHost.defaultPersona.id
    }
}

@MainActor @Suite(.serialized) struct PluginManageToolTests {
    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Tidy my plugins", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    private static func plugin(_ id: String, _ name: String, kind: String = "extension") -> AgentPluginInfo {
        AgentPluginInfo(id: id, name: name, kind: kind, version: "1.0", isEnabled: true, isRemovable: true, allowsPrivateWindows: false,
                        permissions: ["tabs"], sites: ["https://*.example.com/*"], siteAccess: "listedSites", webStoreID: nil,
                        settings: [AgentPluginSettingInfo(key: "size", title: "Size", kind: "number", value: "3")], problem: nil)
    }

    @Test func pluginToolsFollowTheSessionsModeAndRange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakePluginStore()
        FakeHost.pluginStore = store
        store.plugins[FakeHost.defaultPersona.id] = [Self.plugin("org.example.reader", "Reader")]
        store.plugins[FakeHost.workPersona.id] = [Self.plugin("org.example.work", "Work Helper", kind: "script")]
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        // Read Only lists the plugins and changes none.
        let listed = await call(tools, "list_plugins")
        #expect(listed.status == .ok && listed.text.contains("Reader (org.example.reader)") && listed.text.contains("size (number) = 3"))
        let refused = await call(tools, "set_plugin_enabled", ["plugin": "Reader", "enabled": false])
        #expect(refused.status != .ok && store.calls.isEmpty)

        // Act in Agent Tabs switches it off and removes it at once, by name or id.
        session.setMode(.actInAgentTabs)
        let off = await call(tools, "set_plugin_enabled", ["plugin": "reader", "enabled": false])
        #expect(off.status == .ok && store.calls == ["enable org.example.reader false"] && service.approvals.pending.isEmpty)
        #expect(await call(tools, "set_plugin_setting", ["plugin": "org.example.reader", "setting": "size", "value": "5"]).status == .ok)
        #expect(await call(tools, "revoke_plugin_access", ["plugin": "org.example.reader", "site": "https://*.example.com/*"]).status == .ok)
        #expect(await call(tools, "revoke_plugin_access", ["plugin": "org.example.reader"]).code == "invalidArguments")
        #expect(await call(tools, "set_plugin_private_windows", ["plugin": "org.example.reader", "allowed": true]).status == .ok)
        #expect(await call(tools, "remove_plugin", ["plugin": "Missing"]).code == "pluginNotFound")

        // Ask Before Acting asks once on the card; Allow removes it.
        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "remove_plugin", ["plugin": "org.example.reader"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Remove \u{201C}Reader\u{201D}" && !store.calls.contains("remove org.example.reader"))
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && store.calls.last == "remove org.example.reader")

        // Another Persona needs a tab range that reaches it.
        session.setMode(.alwaysAllow)
        #expect(await call(tools, "list_plugins", ["persona": "Work"]).code == "personaNotFound")
        session.setTabRange(.allPersonas)
        #expect(await call(tools, "list_plugins", ["persona": "work"]).text.contains("Work Helper"))
        #expect(await call(tools, "set_plugin_enabled", ["plugin": "Work Helper", "enabled": false, "persona": "Work"]).status == .ok)
        let installed = await call(tools, "install_web_store_extension", ["extension": "abcdefghijklmnopabcdefghijklmnop"])
        #expect(installed.status == .ok && installed.structured?["plugin"] == "store.abcdefghijklmnopabcdefghijklmnop")
        #expect(store.calls.contains("enable org.example.work false") && store.calls.last == "store abcdefghijklmnopabcdefghijklmnop")
    }

    /// A tab without a space, as in a small window, reaches the plugins of its own Persona, not the session's; an extension its tab's engine does not run is reported as not allowed; a Web Store extension that asks for agent.browse gets the access the mode implies.
    @Test func aTabsOwnPersonaAndTheStoresAgentAccess() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakePluginStore()
        FakeHost.pluginStore = store
        store.plugins[FakeHost.defaultPersona.id] = [Self.plugin("org.example.reader", "Reader")]
        store.plugins[FakeHost.workPersona.id] = [Self.plugin("org.example.work", "Work Helper")]
        let tab = AgentTabInfo(id: UUID(), spaceID: nil, title: "Small window", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        harness.host.userTabPersonas[tab.id] = FakeHost.workPersona.id
        store.tabOwners[tab.id] = FakeHost.workPersona.id
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        session.setTabRange(.allPersonas)
        let handle = session.handles.tabs.handle(for: tab.id)
        let listed = await call(tools, "list_plugins", ["tab": .string(handle)])
        #expect(listed.text.contains("Work Helper") && !listed.text.contains("Reader"), "\(listed.text)")
        // Work Helper is installed only in the tab's Persona, so the tool finds it there.
        let allowed = await call(tools, "allow_extension_on_site", ["plugin": "Work Helper", "tab": .string(handle)])
        #expect(allowed.status == .ok && store.calls == ["allow org.example.work"], "\(allowed.text)")
        store.missingOnTab = ["org.example.work"]
        let missing = await call(tools, "allow_extension_on_site", ["plugin": "org.example.work", "tab": .string(handle)])
        #expect(missing.status != .ok && missing.text.contains("runs no version"))

        store.storeUsesAgentTools = true
        let installed = await call(tools, "install_web_store_extension", ["extension": "abcdefghijklmnopabcdefghijklmnop"])
        #expect(installed.status == .ok && installed.structured?["agentAccess"] == true)
        let grant = try #require(service.pluginGrant(pluginID: "store.abcdefghijklmnopabcdefghijklmnop", personaID: FakeHost.defaultPersona.id))
        #expect(grant.choice.level == .actInAllTabs && grant.choice.approvals == .automatic)
    }

    /// An action's popup comes back as a tab handle of the session's, which read_text reads and close_tab closes; without access to its page, the result says it shows for the user.
    @Test func anActionsPopupIsATabOfTheAgents() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakePluginStore()
        FakeHost.pluginStore = store
        store.plugins[FakeHost.defaultPersona.id] = [Self.plugin("org.example.reader", "Reader")]
        let space = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Article", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        let handle = session.handles.tabs.handle(for: tab.id)
        #expect(await call(tools, "list_tabs", ["scope": "all"]).status == .ok)

        let plain = await call(tools, "run_extension_action", ["plugin": "Reader", "tab": .string(handle)])
        #expect(plain.status == .ok && plain.structured?["popup"] == nil && plain.text.contains("shows it for the user"), "\(plain.text)")

        let popupURL = try #require(URL(string: "https://reader.example/popup.html"))
        store.popupURL = popupURL
        harness.host.pages[popupURL] = ("Popup", "Save this page for later")
        let opened = await call(tools, "run_extension_action", ["plugin": "Reader", "tab": .string(handle)])
        let popup = try #require(opened.structured?["popup"]?.stringValue, "\(opened.text)")
        #expect(opened.text.contains("Its popup is open as \(popup)") && store.calls.last == "action org.example.reader for agent")
        let read = await call(tools, "read_text", ["tab": .string(popup)])
        #expect(read.status == .ok && read.text.contains("Save this page for later"), "\(read.text)")
        #expect(await call(tools, "close_tab", ["tab": .string(popup)]).status == .ok)
        #expect(harness.host.closedTabIDs.count == 1 && !harness.host.tabs.contains { $0.url == popupURL })
    }

    /// A popup that opens after the call stopped waiting is still the agent's: the call says one may follow, and the next result names its handle among its events.
    @Test func aLatePopupReachesTheAgentAsAnEvent() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakePluginStore()
        FakeHost.pluginStore = store
        store.plugins[FakeHost.defaultPersona.id] = [Self.plugin("org.example.reader", "Reader")]
        store.popupMayFollow = true
        let space = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Article", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        let handle = session.handles.tabs.handle(for: tab.id)

        let ran = await call(tools, "run_extension_action", ["plugin": "Reader", "tab": .string(handle)])
        #expect(ran.status == .ok && ran.structured?["popup"] == nil && ran.text.contains("within 30 seconds is yours"), "\(ran.text)")

        let popupURL = try #require(URL(string: "https://reader.example/popup.html"))
        harness.host.pages[popupURL] = ("Popup", "Saved for later")
        let popup = harness.host.openPopup(at: popupURL, from: tab.id, for: session.id)
        harness.host.agentTabDidReport?(session.id, tab.id, .extensionPopupOpened(popup: popup.id))

        let next = await call(tools, "list_tabs", ["scope": "all"])
        guard case .array(let events)? = next.structured?["events"] else { Issue.record("No events: \(next.text)"); return }
        let event = try #require(events.first { $0["kind"] == "extensionPopupOpened" }, "\(next.text)")
        let popupHandle = try #require(event["popup"]?.stringValue)
        #expect(event["tab"]?.stringValue == handle && next.text.contains("opened its popup as \(popupHandle)"), "\(next.text)")
        let read = await call(tools, "read_text", ["tab": .string(popupHandle)])
        #expect(read.status == .ok && read.text.contains("Saved for later"), "\(read.text)")
    }

    /// A popup closes when the session's tab range no longer reaches the tab its action ran on, and every popup of the session ends with it.
    @Test func popupsCloseWithTheRangeAndTheSession() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakePluginStore()
        FakeHost.pluginStore = store
        store.plugins[FakeHost.defaultPersona.id] = [Self.plugin("org.example.reader", "Reader")]
        let spaces = harness.host.spaces(in: FakeHost.defaultPersona.id)
        let home = AgentTabInfo(id: UUID(), spaceID: spaces[0].id, title: "Home", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit)
        let reading = AgentTabInfo(id: UUID(), spaceID: spaces[1].id, title: "Reading", url: URL(string: "https://example.net/"), isLoading: false, engine: .webKit)
        harness.host.tabs = [home, reading]
        harness.host.userTabIDs = [home.id, reading.id]
        let (session, tools) = try await start(service, harness, mode: .alwaysAllow)
        #expect(session.spaceID == spaces[0].id && session.tabRange == .persona)
        let popupURL = try #require(URL(string: "https://reader.example/popup.html"))
        store.popupURL = popupURL
        let inHome = try #require(await call(tools, "run_extension_action", ["plugin": "Reader", "tab": .string(session.handles.tabs.handle(for: home.id))]).structured?["popup"]?.stringValue)
        let inReading = try #require(await call(tools, "run_extension_action", ["plugin": "Reader", "tab": .string(session.handles.tabs.handle(for: reading.id))]).structured?["popup"]?.stringValue)
        let homePopup = try #require(session.handles.tabs.id(for: inHome))
        let readingPopup = try #require(session.handles.tabs.id(for: inReading))

        // This Space's Tabs leaves the Reading space's tab out of reach, so its popup closes and the Home one stays.
        session.setTabRange(.space)
        #expect(harness.host.closedTabIDs == [readingPopup] && harness.host.tabs.contains { $0.id == homePopup })
        let next = await call(tools, "list_tabs")
        guard case .array(let events)? = next.structured?["events"] else { Issue.record("No events: \(next.text)"); return }
        let closed = try #require(events.first { $0["kind"] == "extensionPopupClosed" }, "\(next.text)")
        #expect(closed["popup"]?.stringValue == inReading && closed["reason"] == "outOfRange" && next.text.contains("Arch closed the extension popup \(inReading)"), "\(next.text)")

        // The session's end ends the rest.
        await service.deleteSession(session.id)
        #expect(store.endedPopupOwners.contains(session.id))
    }

    /// A plugin's grant decides by its level as a session's mode does: the default Read Only grant lists plugins and changes none, and a grant that acts with automatic approvals changes them without a card.
    @Test func aPluginsGrantChangesPluginsAsItsLevelAllows() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let store = FakePluginStore()
        FakeHost.pluginStore = store
        store.plugins[FakeHost.defaultPersona.id] = [Self.plugin("org.example.reader", "Reader")]
        func call(_ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
            await service.callPluginTool(AgentToolCall(name: name, arguments: arguments), accessID: UUID(), pluginID: "org.example.manager",
                                         name: "Plugin Manager", personaID: FakeHost.defaultPersona.id, searchesHistory: false)
        }
        #expect(await call("list_plugins").text.contains("Reader"))
        #expect(await call("set_plugin_enabled", ["plugin": "Reader", "enabled": false]).status != .ok && store.calls.isEmpty)
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAgentTabs
        choice.approvals = .automatic
        #expect(await service.setPluginGrant(choice, pluginID: "org.example.manager", name: "Plugin Manager", personaID: FakeHost.defaultPersona.id,
                                            spaceID: try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first?.id)))
        let off = await call("set_plugin_enabled", ["plugin": "Reader", "enabled": false])
        #expect(off.status == .ok && store.calls == ["enable org.example.reader false"])
        // The watch tools run for a plugin's grant as for any other client.
        let watches = await call("list_watches")
        #expect(watches.status == .ok && watches.text.contains("no watches"))
        #expect(await call("unwatch", ["watch": "w1"]).code == "watchNotFound")
    }

    /// list_plugins says on which engines' private tabs a plugin allowed in private windows runs: a web extension on the engines that run it, and an Arch plugin on both.
    @Test func theListSaysWherePrivateWindowsRunEachPlugin() {
        var webKitOnly = Self.plugin("org.example.reader", "Reader")
        webKitOnly.allowsPrivateWindows = true
        webKitOnly.privateWindowEngines = ["webKit"]
        var nowhere = Self.plugin("org.example.nowhere", "Nowhere")
        nowhere.allowsPrivateWindows = true
        nowhere.privateWindowEngines = []
        var script = Self.plugin("org.example.script", "Script", kind: "script")
        script.allowsPrivateWindows = true
        let notAllowed = Self.plugin("org.example.off", "Off")
        var checking = Self.plugin("org.example.checking", "Checking")
        checking.allowsPrivateWindows = true
        checking.privateWindowEngines = nil
        let result = AgentToolHost.pluginList([webKitOnly, nowhere, script, notAllowed, checking], personaName: "Default")
        let lines = result.text.components(separatedBy: "\n")
        #expect(lines[1].contains("allowed in private windows: runs in WebKit private tabs only"))
        #expect(lines[2].contains("runs in no private tab") && !lines[2].contains("runs in private tabs on both engines"))
        #expect(lines[3].contains("runs in private tabs on both engines"))
        #expect(!lines[4].contains("private"))
        // An extension whose engines are not checked yet is not reported as running in no private tab.
        #expect(lines[5].contains("still checking which engines run it") && !lines[5].contains("runs in no private tab"))
        guard case let .object(structured)? = result.structured, case let .array(rows)? = structured["plugins"], case let .object(first) = rows[0], case let .object(third) = rows[2], case let .object(fifth) = rows[4] else {
            Issue.record("list_plugins gave no rows.")
            return
        }
        #expect(first["privateWindowEngines"] == .array(["webKit"]))
        #expect(third["privateWindowEngines"] == .array(["webKit", "chromium"]))
        #expect(fifth["privateWindowEngines"] == .null)
    }
}
