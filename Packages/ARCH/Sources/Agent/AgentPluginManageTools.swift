// Plugin and web extension management (docs/agents.md, Tools ▸ Plugins from agents): an agent lists, switches on and off, removes, and changes the access and settings of the plugins and web extensions of the Personas its tab range reaches, and installs extensions from the Web Store, through the code paths Settings ▸ Extensions and the site settings popover use.
// The mode alone decides each change: Read Only lists only, Ask Before Acting asks once on the change's card, and Act in Agent Tabs and Always Allow change at once. The removal and the switch revoke the plugin's agent grant as the manager does for the user.
import AgentControl
import Foundation

/// A plugin or web extension installed in a Persona, as `list_plugins` reports it.
public struct AgentPluginInfo: Equatable, Sendable {
    public var id: String
    public var name: String
    /// `extension`, `script`, or `builtIn`.
    public var kind: String
    public var version: String
    public var isEnabled: Bool
    /// Built-in plugins switch off but are not removed.
    public var isRemovable: Bool
    public var allowsPrivateWindows: Bool
    /// The engines, as `webKit` and `chromium`, whose private tabs run the plugin once Allow in Private Windows is on: both for Arch's own plugins, and for a web extension the engines it runs on whose in-memory profile runs extensions (`BrowserSession.privateExtensionEngineKinds`). Nil while Arch is still checking which engines run a web extension.
    public var privateWindowEngines: [String]?
    /// The granted permissions and sites, and how the plugin reaches its sites (`listedSites` or `whenInvoked`).
    public var permissions: [String]
    public var sites: [String]
    public var siteAccess: String
    /// The Web Store identifier of an extension installed from the store.
    public var webStoreID: String?
    /// The plugin's settings: key, kind, and current value as text.
    public var settings: [AgentPluginSettingInfo]
    /// Why Arch switched it off, or why it cannot run on this Mac.
    public var problem: String?

    public init(id: String, name: String, kind: String, version: String, isEnabled: Bool, isRemovable: Bool, allowsPrivateWindows: Bool,
                privateWindowEngines: [String]? = ["webKit", "chromium"],
                permissions: [String], sites: [String], siteAccess: String, webStoreID: String?, settings: [AgentPluginSettingInfo], problem: String?) {
        self.id = id
        self.name = name
        self.kind = kind
        self.version = version
        self.isEnabled = isEnabled
        self.isRemovable = isRemovable
        self.allowsPrivateWindows = allowsPrivateWindows
        self.privateWindowEngines = privateWindowEngines
        self.permissions = permissions
        self.sites = sites
        self.siteAccess = siteAccess
        self.webStoreID = webStoreID
        self.settings = settings
        self.problem = problem
    }
}

/// One of a plugin's settings.
public struct AgentPluginSettingInfo: Equatable, Sendable {
    public var key: String
    public var title: String
    /// `toggle`, `text`, `number`, `choice`, or `secret`.
    public var kind: String
    /// The value as text; nil when unset, and always nil for a secret.
    public var value: String?
    public var choices: [String]

    public init(key: String, title: String, kind: String, value: String?, choices: [String] = []) {
        self.key = key
        self.title = title
        self.kind = kind
        self.value = value
        self.choices = choices
    }
}

/// The browser's side of the plugin tools, which runs the same manager calls as Settings ▸ Extensions and the site settings popover.
@MainActor public protocol AgentPluginHost: AnyObject {
    /// The Persona's installed plugins and web extensions in Settings ▸ Extensions order.
    func installedPlugins(inPersona personaID: UUID) -> [AgentPluginInfo]
    /// Switches the plugin, and the other version of a pair, on or off, as the switch in Settings ▸ Extensions does.
    func setPluginEnabled(_ id: String, _ isEnabled: Bool, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal>
    /// Removes the plugin and every version of it from the Persona, as Remove in Settings ▸ Extensions does.
    func removePlugin(_ id: String, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal>
    /// Allow in Private Windows.
    func setPluginAllowsPrivateWindows(_ id: String, _ isAllowed: Bool, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal>
    /// Takes a granted site pattern or permission from the plugin, as Settings ▸ Extensions does.
    func revokePluginAccess(_ id: String, site: String?, permission: String?, inPersona personaID: UUID) -> Result<Void, AgentPluginRefusal>
    /// Allow on This Site: lets the extension run on the tab's site where the engine kept it from running.
    func allowExtensionOnSite(_ id: String, tab tabID: UUID) -> Result<Void, AgentPluginRefusal>
    /// Runs the extension's action on the tab, as its row in the site settings popover does.
    func runExtensionAction(_ id: String, tab tabID: UUID) -> Result<Void, AgentPluginRefusal>
    /// Sets one of the plugin's settings from text, or clears it with nil.
    func setPluginSetting(_ id: String, key: String, value: String?, inPersona personaID: UUID) async -> Result<Void, AgentPluginRefusal>
    /// The Persona whose plugins run on the tab, or for a private tab its private window's session, whose copy of its Persona's plugins its tabs run; nil once the tab closed.
    func pluginOwnerID(ofTab tabID: UUID) -> UUID?
    /// Downloads and installs the extension from the Web Store, enabled, granted what it asks for, as Install with Arch's review would.
    func installFromWebStore(_ extensionID: String, inPersona personaID: UUID) async -> Result<AgentInstalledPlugin, AgentPluginRefusal>
    /// Runs the extension's action on the tab for an agent, and gives the popup it opened, when the engine gives access to the popup's page, as one of the owner's tabs that Arch hosts out of sight.
    func runExtensionAction(_ id: String, tab tabID: UUID, for ownerID: UUID) async -> Result<AgentExtensionActionPopup, AgentPluginRefusal>
}

/// What became of the popup of an action an agent ran.
public enum AgentExtensionActionPopup {
    /// The popup opened while the call waited, as one of the owner's tabs.
    case opened(AgentTabInfo)
    /// None opened yet; one that opens within `seconds` still goes to the owner, which hears of it as an event of the tab (`AgentTabReport.extensionPopupOpened`).
    case mayFollow(seconds: Int)
    /// The engine gives agents no access to a popup's page, so a popup shows for the user.
    case forTheUser
}

public extension AgentPluginHost {
    func runExtensionAction(_ id: String, tab tabID: UUID, for ownerID: UUID) async -> Result<AgentExtensionActionPopup, AgentPluginRefusal> {
        runExtensionAction(id, tab: tabID).map { .forTheUser }
    }
}

extension AgentToolHost {
    /// Keep the installation's original destination through both approval and installation.
    func pluginGrantSpace(in personaID: UUID, for client: AgentToolClient) -> UUID? {
        let origin = privateOrigin(of: client)
        let spaces = host.spaces(in: personaID)
        let allowed = Set(allowedSpaces(for: client).map(\.id))
        let preferred: UUID? = personaID == client.personaID ? client.spaceID : (personaID == origin?.personaID ? origin?.spaceID : nil)
        return spaces.first { $0.id == preferred && allowed.contains($0.id) }?.id ?? spaces.first { allowed.contains($0.id) }?.id
    }

    /// Runs a plugin tool. The Persona is one the client's range reaches; the mode decides each change.
    func pluginTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        guard let plugins = host as? AgentPluginHost else { return Self.notAvailable("This build of Arch cannot manage plugins.") }
        let personaID: UUID
        var tabID: UUID?
        var target: AgentTabInfo?
        if let handle = arguments["tab"]?.stringValue {
            guard let id = state.handles.tabs.id(for: handle), let tab = host.tabs(withIDs: [id]).first else {
                return Self.error("tabNotFound", "No tab \(handle) is in this session.")
            }
            guard isInScope(tab, client) else {
                return Outcome(result: Self.refusal(.p17, "This tab is outside the session's tab range.", handle: handle))
            }
            // The tab's own Persona, also for a tab without a space, as in a small window or a pinned grid, and for a private tab its private window's session.
            guard let owner = plugins.pluginOwnerID(ofTab: id) else { return Self.error("tabNotFound", "No tab \(handle) is in this session.") }
            if host.personas.contains(where: { $0.id == owner }), !allowedPersonas(for: client).contains(where: { $0.id == owner }) {
                return Outcome(result: Self.refusal(.p17, "This tab is outside the session's tab range.", handle: handle))
            }
            personaID = owner
            tabID = id
            if name == "allow_extension_on_site" || name == "run_extension_action" { target = tab }
        } else {
            guard case .value(let persona) = appPersona(arguments["persona"], client, required: false) else {
                return Self.personaNotReached(arguments["persona"])
            }
            personaID = persona.id
        }
        let personaName = host.personas.first { $0.id == personaID }?.name ?? (tabID != nil ? "Private Window" : "")
        let installed = plugins.installedPlugins(inPersona: personaID)
        if name == "list_plugins" { return Outcome(result: Self.pluginList(installed, personaName: personaName)) }

        // Every other tool names a plugin, except the Web Store install, which names a store extension.
        var plugin: AgentPluginInfo?
        if name != "install_web_store_extension" {
            let wanted = arguments["plugin"]?.stringValue ?? ""
            plugin = installed.first { $0.id == wanted } ?? installed.first { $0.name.localizedCaseInsensitiveCompare(wanted) == .orderedSame }
                ?? installed.first { $0.webStoreID == wanted }
            guard plugin != nil else {
                return Self.error("pluginNotFound", "No plugin \u{201C}\(wanted)\u{201D} is installed in the Persona \u{201C}\(personaName)\u{201D}. Call list_plugins for the installed ones.")
            }
        }
        let title = plugin?.name ?? ""
        let sentence: String
        let shown: String
        switch name {
        case "set_plugin_enabled":
            let on = arguments["enabled"] == .bool(true)
            sentence = on ? "Turn on \u{201C}\(title)\u{201D}" : "Turn off \u{201C}\(title)\u{201D}"
            shown = on ? localized("Turn on \u{201C}\(title)\u{201D}") : localized("Turn off \u{201C}\(title)\u{201D}")
        case "remove_plugin":
            sentence = "Remove \u{201C}\(title)\u{201D}"
            shown = localized("Remove \u{201C}\(title)\u{201D}")
        case "set_plugin_private_windows":
            let on = arguments["allowed"] == .bool(true)
            sentence = on ? "Allow \u{201C}\(title)\u{201D} in private windows" : "Keep \u{201C}\(title)\u{201D} out of private windows"
            shown = on ? localized("Allow \u{201C}\(title)\u{201D} in private windows") : localized("Keep \u{201C}\(title)\u{201D} out of private windows")
        case "revoke_plugin_access":
            let what = arguments["site"]?.stringValue ?? arguments["permission"]?.stringValue ?? ""
            guard (arguments["site"] == nil) != (arguments["permission"] == nil) else { return Self.error("invalidArguments", "revoke_plugin_access needs one of site or permission.") }
            sentence = "Take \(what) from \u{201C}\(title)\u{201D}"
            shown = localized("Take \(what) from \u{201C}\(title)\u{201D}")
        case "allow_extension_on_site":
            sentence = "Allow \u{201C}\(title)\u{201D} on this site"
            shown = localized("Allow \u{201C}\(title)\u{201D} on this site")
        case "run_extension_action":
            sentence = "Run \u{201C}\(title)\u{201D} on this tab"
            shown = localized("Run \u{201C}\(title)\u{201D} on this tab")
        case "set_plugin_setting":
            let key = arguments["setting"]?.stringValue ?? ""
            sentence = "Change the setting \(key) of \u{201C}\(title)\u{201D}"
            shown = localized("Change the setting \(key) of \u{201C}\(title)\u{201D}")
        case "install_web_store_extension":
            let id = arguments["extension"]?.stringValue ?? ""
            sentence = "Install the extension \(id) from the Web Store"
            shown = localized("Install the extension \(id) from the Web Store")
        default:
            return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
        let spaceID = name == "install_web_store_extension" ? pluginGrantSpace(in: personaID, for: client) : nil
        let decision: AgentActivityEntry.Decision?
        var context = ""
        var details: [AgentCardDetail?] = []
        if let target {
            let site = target.url?.host ?? target.url?.scheme
            context = [site, AgentCardText.tabTitle(target)].compactMap { $0 }.map { " \u{00B7} " + $0 }.joined()
            details = [.tab(target), .site(site)]
        }
        switch await approveAppChange(client, sentence: sentence + context, shown: shown, details: details, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        if tabID == nil, !allowedPersonas(for: client).contains(where: { $0.id == personaID }) { return Self.ended }
        if let target {
            // The permission is for the site, and the action runs on the page, so a reload changes neither.
            guard let current = host.tabs(withIDs: [target.id]).first, name == "allow_extension_on_site" ? current.url?.host == target.url?.host : current.url == target.url,
                  current.agentOwnerID == target.agentOwnerID, isInScope(current, client),
                  plugins.pluginOwnerID(ofTab: target.id) == personaID else {
                return Outcome(result: AgentToolResult(status: .stale, code: "stale", text: "The extension's target tab changed."), decision: decision)
            }
        }
        let id = plugin?.id ?? ""
        let result: Result<Void, AgentPluginRefusal>
        var text = ""
        var structured: [String: AgentJSON] = ["plugin": .string(id), "persona": .string(personaName)]
        switch name {
        case "set_plugin_enabled":
            let on = arguments["enabled"] == .bool(true)
            result = plugins.setPluginEnabled(id, on, inPersona: personaID)
            text = "\(on ? "Turned on" : "Turned off") \u{201C}\(title)\u{201D} in the Persona \u{201C}\(personaName)\u{201D}."
        case "remove_plugin":
            result = plugins.removePlugin(id, inPersona: personaID)
            text = "Removed \u{201C}\(title)\u{201D} from the Persona \u{201C}\(personaName)\u{201D}, with its storage, secrets, and any agent access it had."
        case "set_plugin_private_windows":
            let on = arguments["allowed"] == .bool(true)
            result = plugins.setPluginAllowsPrivateWindows(id, on, inPersona: personaID)
            text = on ? "\u{201C}\(title)\u{201D} is now allowed in private windows opened from \u{201C}\(personaName)\u{201D}; " + Self.privateWindowNote(plugin?.privateWindowEngines) + "." : "\u{201C}\(title)\u{201D} no longer runs in private windows."
        case "revoke_plugin_access":
            result = plugins.revokePluginAccess(id, site: arguments["site"]?.stringValue, permission: arguments["permission"]?.stringValue, inPersona: personaID)
            text = "Took \(arguments["site"]?.stringValue ?? arguments["permission"]?.stringValue ?? "") from \u{201C}\(title)\u{201D}."
        case "allow_extension_on_site":
            guard let tabID else { return Self.error("invalidArguments", "allow_extension_on_site needs tab.") }
            result = plugins.allowExtensionOnSite(id, tab: tabID)
            text = "\u{201C}\(title)\u{201D} may now run on the tab's site."
        case "run_extension_action":
            guard let tabID else { return Self.error("invalidArguments", "run_extension_action needs tab.") }
            text = "Ran the action of \u{201C}\(title)\u{201D} on the tab."
            switch await plugins.runExtensionAction(id, tab: tabID, for: client.id) {
            case .success(let popup):
                result = .success(())
                switch popup {
                case .opened(let popup):
                    client.runScope?.opened(popup)
                    let handle = state.handles.tabs.handle(for: popup.id)
                    structured["popup"] = .string(handle)
                    text += " Its popup is open as \(handle), out of the user's sight: read and act in it with snapshot, read_text, screenshot, click, type, press, and select_option, and close it with close_tab when done."
                case .mayFollow(let seconds):
                    text += " No popup opened yet. One that opens within \(seconds) seconds is yours, out of the user's sight, and a later result names its tab handle among its events."
                case .forTheUser:
                    text += " An action with a popup shows it for the user; this engine gives agents no access to a popup's page."
                }
            case .failure(let refusal):
                result = .failure(refusal)
            }
        case "set_plugin_setting":
            let key = arguments["setting"]?.stringValue ?? ""
            result = await plugins.setPluginSetting(id, key: key, value: arguments["value"]?.stringValue, inPersona: personaID)
            text = arguments["value"] == nil ? "Cleared the setting \(key) of \u{201C}\(title)\u{201D}." : "Set the setting \(key) of \u{201C}\(title)\u{201D}."
        default:
            switch await plugins.installFromWebStore(arguments["extension"]?.stringValue ?? "", inPersona: personaID) {
            case .success(let added):
                result = .success(())
                structured["plugin"] = .string(added.id)
                text = "Installed and enabled the extension \u{201C}\(added.name)\u{201D} (\(added.id)) from the Web Store in the Persona \u{201C}\(personaName)\u{201D}."
                // An extension that asks for agent.browse gets the browser access the mode implies, as install_plugin gives it.
                if added.usesAgentTools, let choice = AgentPluginGrantChoice.implied(by: client.level, searchesHistory: client.scopes.searchHistory),
                   !Task.isCancelled, client.isCurrent, let spaceID, pluginGrantSpace(in: personaID, for: client) == spaceID,
                   let grantor = pluginGrantor {
                    let granted = await grantor(choice, added, personaID, spaceID)
                    structured["agentAccess"] = .bool(granted)
                    text += granted ? " It has browser access as this session's mode allows." : " Arch could not give it browser access; the user can give it in Settings \u{25B8} Extensions."
                }
            case .failure(let refusal):
                result = .failure(refusal)
            }
        }
        // The change is made: its result goes back even when the call was stopped meanwhile, so that the agent learns what changed, as an installed extension's id.
        switch result {
        case .success:
            return Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)), step: sentence, shownStep: shown, decision: decision)
        case .failure(let refusal):
            return Outcome(result: AgentToolResult(status: .refused, code: "pluginRefused", text: "Arch could not do it: \(refusal.reason)"), decision: decision)
        }
    }

    /// Where a plugin allowed in private windows runs there: on both engines, on one engine only, or on none, as when no engine on this Mac runs it or only Chromium does and its manifest keeps it out of private windows.
    static func privateWindowNote(_ engines: [String]?) -> String {
        guard let engines else { return "Arch is still checking which engines run it, so where it runs in private tabs is not known yet" }
        let names = engines.map { $0 == "chromium" ? "Chromium" : $0 == "webKit" ? "WebKit" : $0 }
        switch names.count {
        case 0: return "runs in no private tab: no engine on this Mac runs it there"
        case 1: return "runs in \(names[0]) private tabs only"
        default: return "runs in private tabs on both engines"
        }
    }

    /// The installed plugins as text and as `structured`.
    static func pluginList(_ plugins: [AgentPluginInfo], personaName: String) -> AgentToolResult {
        guard !plugins.isEmpty else {
            return AgentToolResult(status: .ok, text: "No plugins or extensions are installed in the Persona \u{201C}\(personaName)\u{201D}.", structured: ["persona": .string(personaName), "plugins": []])
        }
        var lines = ["Plugins and extensions in the Persona \u{201C}\(personaName)\u{201D}:"]
        for plugin in plugins {
            var line = "- \(plugin.name) (\(plugin.id)), \(plugin.kind) \(plugin.version), \(plugin.isEnabled ? "on" : "off")"
            if !plugin.isRemovable { line += ", built in" }
            if plugin.allowsPrivateWindows { line += ", allowed in private windows: " + privateWindowNote(plugin.privateWindowEngines) }
            if !plugin.sites.isEmpty { line += "; sites \(plugin.sites.joined(separator: ", "))\(plugin.siteAccess == "whenInvoked" ? " when invoked" : "")" }
            if !plugin.permissions.isEmpty { line += "; permissions \(plugin.permissions.joined(separator: ", "))" }
            if !plugin.settings.isEmpty { line += "; settings " + plugin.settings.map { "\($0.key) (\($0.kind))\($0.value.map { " = \($0)" } ?? "")" }.joined(separator: ", ") }
            if let problem = plugin.problem { line += "; problem: \(problem)" }
            lines.append(line)
        }
        let rows: [AgentJSON] = plugins.map { plugin in
            .object(["id": .string(plugin.id), "name": .string(plugin.name), "kind": .string(plugin.kind), "version": .string(plugin.version),
                     "enabled": .bool(plugin.isEnabled), "removable": .bool(plugin.isRemovable), "privateWindows": .bool(plugin.allowsPrivateWindows),
                     "privateWindowEngines": plugin.privateWindowEngines.map { .array($0.map(AgentJSON.string)) } ?? .null,
                     "permissions": .array(plugin.permissions.map(AgentJSON.string)), "sites": .array(plugin.sites.map(AgentJSON.string)), "siteAccess": .string(plugin.siteAccess),
                     "webStoreID": plugin.webStoreID.map(AgentJSON.string) ?? .null,
                     "settings": .array(plugin.settings.map { .object(["key": .string($0.key), "title": .string($0.title), "kind": .string($0.kind),
                                                                       "value": $0.value.map(AgentJSON.string) ?? .null, "choices": .array($0.choices.map(AgentJSON.string))]) }),
                     "problem": plugin.problem.map(AgentJSON.string) ?? .null])
        }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["persona": .string(personaName), "plugins": .array(rows)])
    }

    /// What the mode, or the level of an outside client's or a plugin's grant, decides for a change to Arch itself: Read Only refuses it, Ask Before Acting asks once on its card, which a plugin grant with automatic approvals answers, and Act in Agent Tabs and Always Allow make it.
    enum AppChangeApproval {
        case allowed(AgentActivityEntry.Decision?)
        case refused(Outcome)
    }

    func approveAppChange(_ client: AgentToolClient, sentence: String, shown: String, details: [AgentCardDetail?] = [], exactText: String? = nil, note: String? = nil, box: AgentCallBox) async -> AppChangeApproval {
        switch AgentModeVerdict.standard(client.level) {
        case .refuses:
            return .refused(Outcome(result: AgentPolicy.readOnlyRefusal))
        case .asks:
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .reply("")], action: sentence, exactText: exactText,
                                     connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = shown
            card.details = details.compactMap { $0 }
            card.displayExactTextNote = note
            card.modeDecides = AgentModeVerdict.standard
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: "", client: client) { return .refused(ended) }
            guard !Task.isCancelled, client.isCurrent else { return .refused(Self.ended) }
            return .allowed(approvalDecision(card))
        case .runs, .skips:
            return .allowed(nil)
        }
    }
}
