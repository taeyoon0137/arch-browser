// Settings, site permissions, site rules, site search, shortcuts, and data folder tools (docs/agents.md, Tools ▸ Settings): an agent reads and changes every setting the user changes in Settings and on flags://, through the setters Settings' controls call.
// The app shell gives the service an `AgentSettingsHost` that lists the settings as an explicit registry: each entry reads its value and writes it through the same call its control makes. The mode alone decides each change: Read Only lists only, Ask Before Acting asks once on the change's card, and Act in Agent Tabs and Always Allow change at once. The tab range limits the Personas whose favorites layout and site permissions an agent reaches, and the Personas of the spaces its site rules name.
// The running session's own mode and tab range are not in the registry: the user changes them on the session. The defaults for new sessions are.
import AgentControl
import ARCHEngine
import Foundation

/// What kind of value a setting takes, as `list_settings` names it.
public enum AgentSettingKind: Sendable, Equatable {
    /// true or false.
    case toggle
    /// One of the setting's choices.
    case choice
    /// A whole number, within the range when one is given.
    case number(ClosedRange<Int>?)
    case text
    /// A list of texts, such as sites.
    case list
    /// A folder's path on this Mac.
    case folder

    var name: String {
        switch self {
        case .toggle: "toggle"
        case .choice: "choice"
        case .number: "number"
        case .text: "text"
        case .list: "list"
        case .folder: "folder"
        }
    }
}

/// A setting's value, as an entry reads it and as `set_setting` gives it.
public enum AgentSettingValue: Equatable, Sendable {
    case bool(Bool)
    case number(Int)
    case text(String)
    case list([String])
    /// Back to the default, for an entry that has one.
    case reset

    var json: AgentJSON {
        switch self {
        case .bool(let value): .bool(value)
        case .number(let value): .number(Double(value))
        case .text(let value): .string(value)
        case .list(let values): .array(values.map(AgentJSON.string))
        case .reset: .null
        }
    }

    var text: String {
        switch self {
        case .bool(let value): value ? "true" : "false"
        case .number(let value): String(value)
        case .text(let value): value.count > 300 ? String(value.prefix(300)) + "\u{2026}" : value
        case .list(let values): "[" + values.joined(separator: ", ") + "]"
        case .reset: "default"
        }
    }
}

/// One of a choice setting's values, with the name its control shows.
public struct AgentSettingChoice: Equatable, Sendable {
    public var value: String
    public var title: String

    public init(_ value: String, _ title: String) {
        self.value = value
        self.title = title
    }
}

/// Why Arch did not change a setting or an item, as one sentence.
public struct AgentSettingRefusal: Error, Equatable, Sendable {
    public var reason: String

    public init(_ reason: String) {
        self.reason = reason
    }
}

/// One entry of the settings registry: its key, where Settings shows it, its kind and choices, and the calls that read and write it as its control does.
@MainActor public struct AgentSetting {
    public var key: String
    public var title: String
    /// Where Settings shows it, such as `General` or `AI ▸ Agents`, or `flags://`.
    public var pane: String
    public var kind: AgentSettingKind
    /// For a choice: its values; for a list, the values its items take when they are fixed.
    public var choices: () -> [AgentSettingChoice]
    /// Whether the value belongs to one Persona, which `persona` names.
    public var isPerPersona: Bool
    /// Whether leaving out the value puts the default back.
    public var canReset: Bool
    /// What the user should know, such as a change that applies from the next launch.
    public var note: String?
    /// The current value in the Persona, nil when it has none, as for a folder never chosen.
    public var read: (UUID) -> AgentSettingValue?
    /// Writes the value in the Persona through the control's own call; a refusal says why.
    public var write: (AgentSettingValue, UUID) async throws -> Void

    public init(_ key: String, _ title: String, pane: String, kind: AgentSettingKind, choices: @escaping () -> [AgentSettingChoice] = { [] }, isPerPersona: Bool = false,
                canReset: Bool = false, note: String? = nil, read: @escaping (UUID) -> AgentSettingValue?, write: @escaping (AgentSettingValue, UUID) async throws -> Void) {
        self.key = key
        self.title = title
        self.pane = pane
        self.kind = kind
        self.choices = choices
        self.isPerPersona = isPerPersona
        self.canReset = canReset
        self.note = note
        self.read = read
        self.write = write
    }
}

/// A Persona's remembered answer to a site's permission request, as Settings ▸ Websites lists it.
public struct AgentSitePermissionInfo: Equatable, Sendable {
    public var origin: String
    /// `camera`, `microphone`, `geolocation`, `notifications`, `clipboard`, `midi`, `screenCapture`, or `popups`.
    public var permission: String
    /// `allow` or `deny`.
    public var decision: String

    public init(origin: String, permission: String, decision: String) {
        self.origin = origin
        self.permission = permission
        self.decision = decision
    }
}

/// A site rule, as Settings ▸ Tabs & Appearance ▸ Where Sites Open lists it.
public struct AgentSiteRuleInfo: Equatable, Sendable {
    public var id: UUID
    /// The site as the list shows it: a host, `*.` and a host, and a path.
    public var site: String
    public var spaceID: UUID
    public var personaID: UUID
    /// `space` or `newWindow`.
    public var window: String

    public init(id: UUID, site: String, spaceID: UUID, personaID: UUID, window: String) {
        self.id = id
        self.site = site
        self.spaceID = spaceID
        self.personaID = personaID
        self.window = window
    }
}

/// A site search shortcut, as Settings ▸ Search ▸ Site Search Shortcuts lists it.
public struct AgentSiteSearchInfo: Equatable, Sendable {
    public var id: UUID
    public var keyword: String
    public var name: String
    /// The results address with `%s` for the query.
    public var url: String

    public init(id: UUID, keyword: String, name: String, url: String) {
        self.id = id
        self.keyword = keyword
        self.name = name
        self.url = url
    }
}

/// A command whose shortcut Settings ▸ Keyboard Shortcuts changes.
public struct AgentShortcutInfo: Equatable, Sendable {
    public var id: String
    /// The menu and the item's title, as Settings ▸ Keyboard Shortcuts shows them.
    public var menu: String
    public var title: String
    /// As menus show it, such as ⇧⌘T; nil for none.
    public var shortcut: String?
    public var defaultShortcut: String?
    public var isChanged: Bool

    public init(id: String, menu: String, title: String, shortcut: String?, defaultShortcut: String?, isChanged: Bool) {
        self.id = id
        self.menu = menu
        self.title = title
        self.shortcut = shortcut
        self.defaultShortcut = defaultShortcut
        self.isChanged = isChanged
    }
}

/// A button Settings offers that is no setting: Relaunch after a language change, Check Now, Set as Default, Resume a feature's paused hooks, and Delete iCloud Data.
public struct AgentSettingsAction: Equatable, Sendable {
    public var id: String
    public var title: String
    public var pane: String
    /// Whether Settings offers it now, as its button is shown and enabled.
    public var isOffered: Bool
    /// Whether it quits Arch, which ends the session.
    public var endsSession: Bool

    public init(id: String, title: String, pane: String, isOffered: Bool, endsSession: Bool = false) {
        self.id = id
        self.title = title
        self.pane = pane
        self.isOffered = isOffered
        self.endsSession = endsSession
    }
}

/// The app's side of the settings tools, which runs the calls Settings' controls make. The app shell sets one on `AgentService.settingsHost`; a browser host that conforms itself serves when none is set.
@MainActor public protocol AgentSettingsHost: AnyObject {
    /// Every setting, in Settings' order.
    func settingsRegistry() -> [AgentSetting]
    /// The buttons Settings offers, with whether each is offered now.
    func settingsActions() -> [AgentSettingsAction]
    /// Runs one; `argument` names the feature for `resumeAIFeature`.
    func runSettingsAction(_ id: String, argument: String?) async -> Result<String, AgentSettingRefusal>

    func sitePermissions(inPersona personaID: UUID) -> [AgentSitePermissionInfo]
    /// Sets the answer, or forgets it with nil, as the Websites row's menu and its remove button do.
    func setSitePermission(_ decision: String?, permission: String, origin: String, inPersona personaID: UUID) -> Result<String, AgentSettingRefusal>

    func siteRules() -> [AgentSiteRuleInfo]
    /// Adds a rule, or changes the one with `id`, as the rule sheet's Save does; returns its ID.
    func saveSiteRule(id: UUID?, site: String, spaceID: UUID, window: String) -> Result<UUID, AgentSettingRefusal>
    func removeSiteRule(_ id: UUID) -> Result<Void, AgentSettingRefusal>

    func siteSearchShortcuts() -> [AgentSiteSearchInfo]
    /// Adds a shortcut, or changes the one with `id`, as Settings ▸ Search ▸ Site Search Shortcuts's sheet does; returns its ID.
    func saveSiteSearch(id: UUID?, keyword: String, name: String, url: String) -> Result<UUID, AgentSettingRefusal>
    func removeSiteSearch(_ id: UUID) -> Result<Void, AgentSettingRefusal>

    func keyboardShortcuts() -> [AgentShortcutInfo]
    /// Gives the command a shortcut written as `cmd+shift+t`, or none with nil, as recording one in Settings ▸ Keyboard Shortcuts does.
    func setKeyboardShortcut(_ commandID: String, shortcut: String?) -> Result<String, AgentSettingRefusal>
    /// A shortcut written that way, with the symbols menus show; nil when it is not a shortcut.
    func shownShortcut(_ written: String) -> String?
    /// Restore Default, as Settings ▸ Keyboard Shortcuts does.
    func resetKeyboardShortcut(_ commandID: String) -> Result<String, AgentSettingRefusal>

    /// Arch's data folder.
    var dataFolder: URL { get }
}

extension AgentSettingsHost {
    public func shownShortcut(_ written: String) -> String? { nil }
}

/// An item Arch keeps in the login keychain, as `list_keychain_items` reports it.
public struct AgentKeychainItem: Equatable, Sendable {
    /// `ai/<provider id>`, `plugin/<persona id>/<plugin id>/<setting key>`, or `seal/<file>`.
    public var id: String
    /// `aiProviderKey`, `pluginSecret`, or `sealKey`.
    public var kind: String
    public var name: String
    /// What it is for.
    public var detail: String
    /// The Persona of a plugin's secret.
    public var personaID: UUID?
    /// Whether the Keychain holds a value, when Arch knows without reading it.
    public var isSet: Bool?
    /// Whether Arch has a call that writes and deletes it: provider keys and plugin secrets.
    public var isWritable: Bool

    public init(id: String, kind: String, name: String, detail: String, personaID: UUID? = nil, isSet: Bool?, isWritable: Bool) {
        self.id = id
        self.kind = kind
        self.name = name
        self.detail = detail
        self.personaID = personaID
        self.isSet = isSet
        self.isWritable = isWritable
    }
}

/// The browser's side of the keychain tools, which reads and writes the items through the stores that keep them: the AI module's provider keys and the plugin manager's secrets.
@MainActor public protocol AgentKeychainHost: AnyObject {
    /// The items of the app, with plugin secrets of these Personas only.
    func keychainItems(inPersonas personaIDs: [UUID]) async -> [AgentKeychainItem]
    func readKeychainItem(_ id: String) async -> Result<String?, AgentSettingRefusal>
    func writeKeychainItem(_ id: String, value: String) async -> Result<Void, AgentSettingRefusal>
    func deleteKeychainItem(_ id: String) async -> Result<Void, AgentSettingRefusal>
}

extension AgentToolHost {
    /// The settings host: the one the app shell gave the service, or a browser host that conforms itself.
    var settings: (any AgentSettingsHost)? { settingsHost ?? host as? AgentSettingsHost }

    /// Runs a settings or keychain tool. A Persona is one the client's range reaches; the mode decides each change.
    func settingsTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        if name.contains("keychain") { return await keychainTool(name, arguments, client, box: box) }
        if Self.aiSettingsToolNames.contains(name) { return await aiSettingsTool(name, arguments, client, box: box) }
        guard let settings else { return Self.notAvailable("This build of Arch cannot reach its settings.") }
        let reachable = allowedPersonas(for: client)
        var personaID = privateOrigin(of: client)?.personaID ?? client.personaID
        if let named = arguments["persona"]?.stringValue, !named.isEmpty {
            guard let match = Self.uniquePersona(named, in: reachable) else { return Self.personaNotReached(arguments["persona"]) }
            personaID = match.id
        }
        let personaIDs = Set(reachable.map(\.id))
        // With no Persona in reach, per-Persona settings, site permissions, and secrets stay out (P17).
        let reachesPersona = personaIDs.contains(personaID)
        let personaName = reachesPersona ? host.personas.first { $0.id == personaID }?.name ?? "" : ""
        let outOfRange = Self.refusal(.p17, "No Persona is in this session's tab range, so its per-Persona settings and site permissions are out of reach.")

        // Reads.
        switch name {
        case "list_settings":
            return Outcome(result: Self.settingsList(settings.settingsRegistry(), actions: settings.settingsActions(), pane: arguments["pane"]?.stringValue, personaID: reachesPersona ? personaID : nil, personaName: personaName))
        case "list_site_permissions":
            guard reachesPersona else { return Outcome(result: outOfRange) }
            return Outcome(result: Self.sitePermissionList(settings.sitePermissions(inPersona: personaID), personaName: personaName))
        case "list_site_rules":
            return Outcome(result: siteRuleList(settings.siteRules().filter { personaIDs.contains($0.personaID) }))
        case "list_site_search":
            return Outcome(result: Self.siteSearchList(settings.siteSearchShortcuts()))
        case "list_shortcuts":
            return Outcome(result: Self.shortcutList(settings.keyboardShortcuts()))
        case "data_folder":
            return Outcome(result: Self.dataFolderResult(settings.dataFolder))
        default:
            break
        }

        // Changes: the step's sentence, checked before the card asks.
        var sentence = ""
        var shown = ""
        /// What the card shows under the sentence: the Persona the change goes to and a value Arch names, and in its box the text the agent wrote.
        var details: [AgentCardDetail?] = []
        var written: String?
        var change: () async -> Result<(String, [String: AgentJSON]), AgentSettingRefusal>
        var afterRecord: (@MainActor () -> Void)?
        switch name {
        case "set_setting":
            let key = arguments["key"]?.stringValue ?? ""
            guard let setting = settings.settingsRegistry().first(where: { $0.key == key }) else {
                return Self.error("settingNotFound", "Arch has no setting \(key). Call list_settings for the keys.")
            }
            if setting.isPerPersona, !reachesPersona { return Outcome(result: outOfRange) }
            let value: AgentSettingValue
            switch Self.parse(arguments["value"]?.stringValue, for: setting) {
            case .success(let parsed): value = parsed
            case .failure(let refusal): return Self.error("invalidArguments", refusal.reason)
            }
            sentence = "Change the setting \u{201C}\(setting.title)\u{201D}"
            shown = localized("Change the setting \u{201C}\(setting.title)\u{201D}")
            if setting.isPerPersona { details = [.space(placeNames(ofPersona: personaID))] }
            switch value {
            case .bool(let isOn): details.append(.newValue(isOn ? localized("On") : localized("Off")))
            case .number(let number): details.append(.newValue(number.formatted()))
            case .reset: details.append(.newValue(localized("Default")))
            case .list(let items): written = items.joined(separator: "\n")
            case .text(let text):
                if let choice = setting.choices().first(where: { $0.value == text }) { details.append(.newValue(choice.title)) } else { written = text }
            }
            change = {
                do {
                    try await setting.write(value, personaID)
                } catch {
                    return .failure(AgentSettingRefusal((error as? AgentSettingRefusal)?.reason ?? error.localizedDescription))
                }
                let now = setting.read(personaID)
                var text = "Set \u{201C}\(setting.title)\u{201D} (\(key)) to \(now?.text ?? "nothing")"
                if setting.isPerPersona { text += " in the Persona \u{201C}\(personaName)\u{201D}" }
                text += "."
                if let note = setting.note { text += " \(note)" }
                return .success((text, ["key": .string(key), "value": now?.json ?? .null]))
            }
        case "run_settings_action":
            let id = arguments["action"]?.stringValue ?? ""
            guard let action = settings.settingsActions().first(where: { $0.id == id }) else {
                return Self.error("actionNotFound", "Settings has no action \(id). Call list_settings for the actions.")
            }
            guard action.isOffered else { return Self.notAvailable("Settings does not offer this action now.") }
            sentence = "\(action.title) in Settings"
            shown = localized("\(action.title) in Settings")
            let argument = arguments["feature"]?.stringValue
            if action.endsSession {
                // An action that quits Arch, such as Relaunch, runs once the caller has recorded its result, so the session and the activity log keep it before Arch quits.
                afterRecord = { Task { @MainActor in _ = await settings.runSettingsAction(id, argument: argument) } }
                change = {
                    .success(("\(action.title) runs now; it quits Arch and so ends this session.", ["action": .string(id), "endsSession": .bool(true)]))
                }
            } else {
                change = {
                    await settings.runSettingsAction(id, argument: argument).map { ($0, ["action": .string(id), "endsSession": .bool(false)]) }
                }
            }
        case "set_site_permission", "remove_site_permission":
            let origin = arguments["site"]?.stringValue ?? ""
            let permission = arguments["permission"]?.stringValue ?? ""
            guard reachesPersona else { return Outcome(result: outOfRange) }
            let decision = name == "set_site_permission" ? arguments["decision"]?.stringValue : nil
            let permissionName = sitePermissionName(permission)
            details = [.space(placeNames(ofPersona: personaID))]
            if let decision {
                sentence = "Set \(permission) to \(decision) for \(origin)"
                shown = switch decision {
                case "allow": localized("Allow \(permissionName) for \(origin)")
                case "deny": localized("Deny \(permissionName) for \(origin)")
                default: localized("Set \(permissionName) to \(decision) for \(origin)")
                }
            } else {
                sentence = "Forget the \(permission) answer for \(origin)"
                shown = localized("Forget the \(permissionName) answer for \(origin)")
            }
            change = {
                settings.setSitePermission(decision, permission: permission, origin: origin, inPersona: personaID)
                    .map { ($0, ["site": .string(origin), "permission": .string(permission), "decision": decision.map(AgentJSON.string) ?? .null, "persona": .string(personaName)]) }
            }
        case "save_site_rule":
            let site = arguments["site"]?.stringValue ?? ""
            let window = arguments["window"]?.stringValue ?? "space"
            var ruleID: UUID?
            if let given = arguments["rule"]?.stringValue {
                guard let id = UUID(uuidString: given), settings.siteRules().contains(where: { $0.id == id && personaIDs.contains($0.personaID) }) else {
                    return Self.error("ruleNotFound", "No site rule \(given) is in this session's reach. Call list_site_rules for the rules.")
                }
                ruleID = id
            }
            let wanted = arguments["space"]?.stringValue ?? ""
            let spaces = allowedSpaces(for: client)
            let id = state.handles.spaces.id(for: wanted) ?? UUID(uuidString: wanted)
            var matches = spaces.filter { $0.id == id }
            if matches.isEmpty, id == nil {
                matches = spaces.filter { space in
                    guard let persona = reachable.first(where: { host.spaces(in: $0.id).contains { $0.id == space.id } }) else { return false }
                    return "\(persona.name) / \(space.name)".localizedCaseInsensitiveCompare(wanted) == .orderedSame
                }
                if matches.isEmpty { matches = spaces.filter { $0.name.localizedCaseInsensitiveCompare(wanted) == .orderedSame } }
            }
            guard matches.count <= 1 else { return Self.error("invalidArguments", "Several spaces match. Use a handle from list_spaces.") }
            guard let space = matches.first else {
                return Outcome(result: Self.refusal(.p17, "No space \u{201C}\(wanted)\u{201D} is in this session's tab range. Call list_spaces for the spaces."))
            }
            sentence = "Open \(site) in the space \u{201C}\(space.name)\u{201D}"
            shown = localized("Open \(site) in the space \u{201C}\(placeName(of: space))\u{201D}")
            if window == "newWindow" { details = [.window(localized("New window"))] }
            change = {
                settings.saveSiteRule(id: ruleID, site: site, spaceID: space.id, window: window).map { id in
                    ("Links to \(site) now open in the space \u{201C}\(space.name)\u{201D}\(window == "newWindow" ? " in a new window" : "").", ["rule": .string(id.uuidString)])
                }
            }
        case "remove_site_rule":
            let given = arguments["rule"]?.stringValue ?? ""
            guard let rule = settings.siteRules().first(where: { $0.id.uuidString == given && personaIDs.contains($0.personaID) }) else {
                return Self.error("ruleNotFound", "No site rule \(given) is in this session's reach. Call list_site_rules for the rules.")
            }
            sentence = "Remove the site rule for \(rule.site)"
            shown = localized("Remove the site rule for \(rule.site)")
            change = { settings.removeSiteRule(rule.id).map { ("Removed the site rule for \(rule.site).", ["rule": .string(given)]) } }
        case "save_site_search":
            var shortcutID: UUID?
            if let given = arguments["shortcut"]?.stringValue {
                guard let id = UUID(uuidString: given), settings.siteSearchShortcuts().contains(where: { $0.id == id }) else {
                    return Self.error("shortcutNotFound", "No site search shortcut \(given). Call list_site_search for them.")
                }
                shortcutID = id
            }
            let keyword = arguments["keyword"]?.stringValue ?? ""
            let title = arguments["name"]?.stringValue ?? keyword
            let url = arguments["url"]?.stringValue ?? ""
            sentence = "Save the site search \u{201C}\(keyword)\u{201D}"
            shown = localized("Save the site search \u{201C}\(keyword)\u{201D}")
            written = [title == keyword ? "" : title, url].filter { !$0.isEmpty }.joined(separator: "\n")
            change = {
                settings.saveSiteSearch(id: shortcutID, keyword: keyword, name: title, url: url).map { id in
                    ("Typing \(keyword) and a query in the address field now searches \(title).", ["shortcut": .string(id.uuidString)])
                }
            }
        case "remove_site_search":
            let given = arguments["shortcut"]?.stringValue ?? ""
            guard let shortcut = settings.siteSearchShortcuts().first(where: { $0.id.uuidString == given || $0.keyword.localizedCaseInsensitiveCompare(given) == .orderedSame }) else {
                return Self.error("shortcutNotFound", "No site search shortcut \(given). Call list_site_search for them.")
            }
            sentence = "Remove the site search \u{201C}\(shortcut.keyword)\u{201D}"
            shown = localized("Remove the site search \u{201C}\(shortcut.keyword)\u{201D}")
            change = { settings.removeSiteSearch(shortcut.id).map { ("Removed the site search \(shortcut.keyword).", ["shortcut": .string(shortcut.id.uuidString)]) } }
        case "set_shortcut", "reset_shortcut":
            let given = arguments["command"]?.stringValue ?? ""
            guard let command = settings.keyboardShortcuts().first(where: { $0.id == given }) else {
                return Self.error("commandNotFound", "No command \(given). Call list_shortcuts for the commands.")
            }
            let shortcut = arguments["shortcut"]?.stringValue
            if name == "reset_shortcut" {
                sentence = "Restore the shortcut of \u{201C}\(command.title)\u{201D}"
                shown = localized("Restore the shortcut of \u{201C}\(command.title)\u{201D}")
                change = { settings.resetKeyboardShortcut(command.id).map { ($0, ["command": .string(command.id)]) } }
            } else {
                sentence = "Change the shortcut of \u{201C}\(command.title)\u{201D}"
                shown = localized("Change the shortcut of \u{201C}\(command.title)\u{201D}")
                details = [.newValue(shortcut.map { settings.shownShortcut($0) ?? $0 } ?? localized("No shortcut"))]
                change = { settings.setKeyboardShortcut(command.id, shortcut: shortcut).map { ($0, ["command": .string(command.id)]) } }
            }
        default:
            return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
        if written?.isEmpty == true {
            written = nil
            details.append(.newValue(localized("None")))
        }
        let decision: AgentActivityEntry.Decision?
        switch await approveAppChange(client, sentence: sentence, shown: shown, details: details, exactText: written, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        if reachesPersona, !allowedPersonas(for: client).contains(where: { $0.id == personaID }) { return Self.ended }
        if name == "run_settings_action", !settings.settingsActions().contains(where: { $0.id == arguments["action"]?.stringValue && $0.isOffered }) {
            return Self.notAvailable("Settings does not offer this action now.")
        }
        // The change ran, so its result goes back even when the turn ended meanwhile.
        let result = await change()
        switch result {
        case .success(let (text, structured)):
            var outcome = Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)), step: sentence, shownStep: shown, decision: decision)
            outcome.afterRecord = afterRecord
            return outcome
        case .failure(let refusal):
            return Outcome(result: AgentToolResult(status: .refused, code: "settingRefused", text: "Arch could not do it: \(refusal.reason)"), step: sentence, shownStep: shown, decision: decision)
        }
    }

    /// The value `set_setting` gives, read as the setting's kind takes it; none puts the default back where there is one.
    static func parse(_ given: String?, for setting: AgentSetting) -> Result<AgentSettingValue, AgentSettingRefusal> {
        guard let given else {
            return setting.canReset ? .success(.reset) : .failure(AgentSettingRefusal("\(setting.key) has no default to go back to; give a value."))
        }
        let trimmed = given.trimmingCharacters(in: .whitespacesAndNewlines)
        switch setting.kind {
        case .toggle:
            switch trimmed.lowercased() {
            case "true", "on", "yes", "1": return .success(.bool(true))
            case "false", "off", "no", "0": return .success(.bool(false))
            default: return .failure(AgentSettingRefusal("\(setting.key) takes true or false."))
            }
        case .number(let range):
            guard let number = Int(trimmed), range.map({ $0.contains(number) }) ?? true else {
                return .failure(AgentSettingRefusal("\(setting.key) takes a whole number\(range.map { " from \($0.lowerBound) to \($0.upperBound)" } ?? "")."))
            }
            return .success(.number(number))
        case .choice:
            let choices = setting.choices()
            guard let choice = choices.first(where: { $0.value == trimmed }) ?? choices.first(where: { $0.value.localizedCaseInsensitiveCompare(trimmed) == .orderedSame || $0.title.localizedCaseInsensitiveCompare(trimmed) == .orderedSame }) else {
                return .failure(AgentSettingRefusal("\(setting.key) takes one of \(choices.map(\.value).joined(separator: ", "))."))
            }
            return .success(.text(choice.value))
        case .text, .folder:
            return .success(.text(setting.kind == .folder ? trimmed : given))
        case .list:
            var items: [String]
            if trimmed.hasPrefix("["), let data = trimmed.data(using: .utf8), let decoded = try? JSONDecoder().decode([String].self, from: data) {
                items = decoded
            } else {
                items = trimmed.split(whereSeparator: { $0 == "\n" || $0 == "," }).map(String.init)
            }
            items = items.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return .success(.list(items))
        }
    }

    /// The registry as text, grouped by pane, and as `structured`, with the actions Settings offers.
    static func settingsList(_ registry: [AgentSetting], actions: [AgentSettingsAction], pane: String?, personaID: UUID?, personaName: String) -> AgentToolResult {
        let shown = registry.filter { setting in pane.map { setting.pane.localizedCaseInsensitiveContains($0) } ?? true }
        var lines = ["Arch's settings\(pane.map { " in \($0)" } ?? "")" + (personaID == nil ? "; per-Persona values are out of this session's reach:" : "; per-Persona values are the Persona \u{201C}\(personaName)\u{201D}'s:")]
        var lastPane = ""
        var rows: [AgentJSON] = []
        for setting in shown {
            if setting.pane != lastPane {
                lines.append("\(setting.pane):")
                lastPane = setting.pane
            }
            let value = setting.isPerPersona ? personaID.flatMap { setting.read($0) } : setting.read(personaID ?? UUID())
            let choices = setting.choices()
            var line = "- \(setting.key) (\(setting.kind.name)): \(setting.title) = \(value?.text ?? "none")"
            if case .number(let range?) = setting.kind { line += "; \(range.lowerBound) to \(range.upperBound)" }
            if !choices.isEmpty { line += "; choices " + choices.map { $0.value == $0.title ? $0.value : "\($0.value) (\($0.title))" }.joined(separator: ", ") }
            if setting.isPerPersona { line += "; per Persona" }
            if let note = setting.note { line += "; \(note)" }
            lines.append(line)
            var row: [String: AgentJSON] = ["key": .string(setting.key), "title": .string(setting.title), "pane": .string(setting.pane), "type": .string(setting.kind.name),
                                            "value": value?.json ?? .null, "perPersona": .bool(setting.isPerPersona), "resettable": .bool(setting.canReset),
                                            "choices": .array(choices.map { .object(["value": .string($0.value), "title": .string($0.title)]) })]
            if case .number(let range?) = setting.kind {
                row["minimum"] = .number(Double(range.lowerBound))
                row["maximum"] = .number(Double(range.upperBound))
            }
            if let note = setting.note { row["note"] = .string(note) }
            rows.append(.object(row))
        }
        let listedActions = actions.filter { action in pane.map { action.pane.localizedCaseInsensitiveContains($0) } ?? true }
        if !listedActions.isEmpty {
            lines.append("Actions (run_settings_action):")
            for action in listedActions {
                lines.append("- \(action.id): \(action.title) (\(action.pane))\(action.isOffered ? "" : ", not offered now")\(action.endsSession ? ", quits Arch and ends this session" : "")")
            }
        }
        let actionRows: [AgentJSON] = listedActions.map {
            .object(["id": .string($0.id), "title": .string($0.title), "pane": .string($0.pane), "offered": .bool($0.isOffered), "endsSession": .bool($0.endsSession)])
        }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["persona": .string(personaName), "settings": .array(rows), "actions": .array(actionRows)])
    }

    static func sitePermissionList(_ answers: [AgentSitePermissionInfo], personaName: String) -> AgentToolResult {
        let rows: [AgentJSON] = answers.map { .object(["site": .string($0.origin), "permission": .string($0.permission), "decision": .string($0.decision)]) }
        guard !answers.isEmpty else {
            return AgentToolResult(status: .ok, text: "The Persona \u{201C}\(personaName)\u{201D} has no remembered site permissions.", structured: ["persona": .string(personaName), "permissions": []])
        }
        let lines = ["Remembered site permissions in the Persona \u{201C}\(personaName)\u{201D}:"] + answers.map { "- \($0.origin): \($0.permission) \($0.decision)" }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["persona": .string(personaName), "permissions": .array(rows)])
    }

    func siteRuleList(_ rules: [AgentSiteRuleInfo]) -> AgentToolResult {
        let personas = host.personas
        func place(_ rule: AgentSiteRuleInfo) -> String {
            let persona = personas.first { $0.id == rule.personaID }?.name ?? ""
            let space = host.spaces(in: rule.personaID).first { $0.id == rule.spaceID }?.name ?? ""
            return "\(persona) / \(space)"
        }
        let rows: [AgentJSON] = rules.map {
            .object(["rule": .string($0.id.uuidString), "site": .string($0.site), "space": .string($0.spaceID.uuidString), "place": .string(place($0)), "window": .string($0.window)])
        }
        guard !rules.isEmpty else { return AgentToolResult(status: .ok, text: "No site rules are in this session's reach.", structured: ["rules": []]) }
        let lines = ["Site rules:"] + rules.map { "- \($0.site) opens in \(place($0))\($0.window == "newWindow" ? " in a new window" : "") (rule \($0.id.uuidString))" }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["rules": .array(rows)])
    }

    static func siteSearchList(_ shortcuts: [AgentSiteSearchInfo]) -> AgentToolResult {
        let rows: [AgentJSON] = shortcuts.map { .object(["shortcut": .string($0.id.uuidString), "keyword": .string($0.keyword), "name": .string($0.name), "url": .string($0.url)]) }
        guard !shortcuts.isEmpty else { return AgentToolResult(status: .ok, text: "There are no site search shortcuts.", structured: ["shortcuts": []]) }
        let lines = ["Site search shortcuts:"] + shortcuts.map { "- \($0.keyword): \($0.name), \($0.url) (shortcut \($0.id.uuidString))" }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["shortcuts": .array(rows)])
    }

    static func shortcutList(_ commands: [AgentShortcutInfo]) -> AgentToolResult {
        let rows: [AgentJSON] = commands.map {
            .object(["command": .string($0.id), "menu": .string($0.menu), "title": .string($0.title), "shortcut": $0.shortcut.map(AgentJSON.string) ?? .null,
                     "default": $0.defaultShortcut.map(AgentJSON.string) ?? .null, "changed": .bool($0.isChanged)])
        }
        let lines = ["Commands and their shortcuts:"] + commands.map { command in
            "- \(command.menu.isEmpty ? "" : "\(command.menu) ▸ ")\(command.title) (\(command.id)): \(command.shortcut ?? "none")\(command.isChanged ? ", changed from \(command.defaultShortcut ?? "none")" : "")"
        }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["commands": .array(rows)])
    }

    /// The main files of Arch's data folder and what each holds (docs/agents.md, docs/ai.md, docs/hooks.md, docs/plugins.md).
    static let dataFolderFiles: [(String, String)] = [
        ("session.json", "The windows, Personas, spaces, sidebars, and tabs."),
        ("history.sqlite", "Browsing history."),
        ("permissions.json", "Each Persona's remembered answers to sites' permission requests (Settings ▸ Websites)."),
        ("site-rules.json", "Site rules (Settings ▸ Tabs & Appearance ▸ Where Sites Open)."),
        ("site-search.json", "Site search shortcuts (Settings ▸ Search ▸ Site Search Shortcuts)."),
        ("ai.json", "AI providers, routes and model tiers, sites where AI is off, and limits; keys are in the Keychain."),
        ("ai-usage.json", "AI usage totals by month, feature, provider, and model."),
        ("agent.json", "Settings ▸ AI ▸ Agent Tasks and Settings ▸ Automation ▸ Other Programs with outside programs' grants, sealed with a key in the Keychain."),
        ("agent-activity.json", "The agents' activity log."),
        ("Agent/", "The control socket and kept agent sessions (Agent/Sessions)."),
        ("hooks.json", "Hooks and Settings ▸ Automation' switches, sealed with a key in the Keychain."),
        ("hooks-activity.json", "Hook runs of the last 30 days."),
        ("Hooks/", "Each hook's script."),
        ("Plugins/", "Each Persona's plugins and web extensions, their settings, and their storage."),
        ("sync.json", "iCloud sync's state."),
        ("Cache/", "Chromium's profiles and caches."),
        ("SiteIcons/", "Sites' icons."),
        ("NativeMessagingHosts/", "Web extensions' native messaging hosts."),
    ]

    static func dataFolderResult(_ folder: URL) -> AgentToolResult {
        let lines = ["Arch's data folder is \(folder.path). Its main files:"] + dataFolderFiles.map { "- \($0.0): \($0.1)" }
        let rows: [AgentJSON] = dataFolderFiles.map { .object(["name": .string($0.0), "purpose": .string($0.1)]) }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n") + "\nRead them with list_files and read_file. Change settings with the settings tools rather than by editing the files: sealed files that change outside Arch are set aside.",
                               structured: ["path": .string(folder.path), "files": .array(rows)])
    }

    // MARK: Keychain

    /// A plugin secret the list does not name, as one whose plugin's manifest could not be read, in a Persona in reach, which a write creates: `plugin/<persona id>/<plugin id>/<key>`.
    static func unlistedPluginSecret(_ id: String, inPersonas personaIDs: Set<UUID>) -> AgentKeychainItem? {
        guard id.hasPrefix("plugin/") else { return nil }
        let parts = id.dropFirst("plugin/".count).split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, let personaID = UUID(uuidString: String(parts[0])), personaIDs.contains(personaID), !parts[1].isEmpty, !parts[2].isEmpty else { return nil }
        return AgentKeychainItem(id: id, kind: "pluginSecret", name: "\(parts[1]): \(parts[2])", detail: "A new secret of the plugin \(parts[1]).", personaID: personaID, isSet: false, isWritable: true)
    }

    /// Lists, reads, writes, and deletes the app's keychain items through their stores. Reading is a read in every mode; writing and deleting follow the mode.
    func keychainTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, box: AgentCallBox) async -> Outcome {
        guard let keychain = host as? AgentKeychainHost else { return Self.notAvailable("This build of Arch cannot reach its keychain items.") }
        let items = await keychain.keychainItems(inPersonas: allowedPersonas(for: client).map(\.id))
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        if name == "list_keychain_items" {
            let rows: [AgentJSON] = items.map {
                .object(["item": .string($0.id), "kind": .string($0.kind), "name": .string($0.name), "detail": .string($0.detail),
                         "persona": $0.personaID.map { .string($0.uuidString) } ?? .null, "set": $0.isSet.map(AgentJSON.bool) ?? .null, "writable": .bool($0.isWritable)])
            }
            let lines = ["Arch's keychain items:"] + items.map { item in
                "- \(item.id): \(item.name), \(item.detail)\(item.isSet == false ? " (empty)" : "")\(item.isWritable ? "" : " (read only)")"
            }
            return Outcome(result: AgentToolResult(status: .ok, text: items.isEmpty ? "Arch keeps no keychain items in this session's reach." : lines.joined(separator: "\n"), structured: ["items": .array(rows)]))
        }
        let given = arguments["item"]?.stringValue ?? ""
        let isWrite = name != "read_keychain_item" && name != "delete_keychain_item"
        let unlisted = isWrite ? Self.unlistedPluginSecret(given, inPersonas: Set(allowedPersonas(for: client).map(\.id))) : nil
        guard let item = items.first(where: { $0.id == given }) ?? unlisted else {
            return Self.error("itemNotFound", "No keychain item \(given) is in this session's reach. Call list_keychain_items for the items.")
        }
        if name == "read_keychain_item" {
            switch await keychain.readKeychainItem(item.id) {
            case .success(let value):
                guard !Task.isCancelled, client.isCurrent else { return Self.ended }
                return Outcome(result: AgentToolResult(status: .ok, text: value.map { "\(item.name): \($0)" } ?? "The Keychain holds no value for \(item.name).",
                                                       structured: ["item": .string(item.id), "value": value.map(AgentJSON.string) ?? .null]))
            case .failure(let refusal):
                return Outcome(result: AgentToolResult(status: .refused, code: "keychainRefused", text: "Arch could not read it: \(refusal.reason)"))
            }
        }
        guard item.isWritable else {
            return Outcome(result: AgentToolResult(status: .refused, code: "keychainRefused", text: "Arch has no call that changes \(item.name): \(item.detail)"))
        }
        let isDelete = name == "delete_keychain_item"
        let sentence = isDelete ? "Delete the keychain item \u{201C}\(item.name)\u{201D}" : "Change the keychain item \u{201C}\(item.name)\u{201D}"
        let shown = isDelete ? localized("Delete the keychain item \u{201C}\(item.name)\u{201D}") : localized("Change the keychain item \u{201C}\(item.name)\u{201D}")
        let decision: AgentActivityEntry.Decision?
        switch await approveAppChange(client, sentence: sentence, shown: shown, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        let result = isDelete ? await keychain.deleteKeychainItem(item.id) : await keychain.writeKeychainItem(item.id, value: arguments["value"]?.stringValue ?? "")
        switch result {
        case .success:
            return Outcome(result: AgentToolResult(status: .ok, text: isDelete ? "Deleted \(item.name) from the Keychain." : "Saved \(item.name) in the Keychain.", structured: ["item": .string(item.id)]),
                           step: sentence, shownStep: shown, decision: decision)
        case .failure(let refusal):
            return Outcome(result: AgentToolResult(status: .refused, code: "keychainRefused", text: "Arch could not do it: \(refusal.reason)"), decision: decision)
        }
    }
}

/// The name the step's card shows for a site permission the tool names by its raw value, as Settings ▸ Websites names it. An unknown name shows as given.
private func sitePermissionName(_ raw: String) -> String {
    switch EnginePermissionType(rawValue: raw) {
    case .camera: return localized("Camera")
    case .microphone: return localized("Microphone")
    case .screenCapture: return localized("Screen recording")
    case .geolocation: return localized("Location")
    case .notifications: return localized("Notifications")
    case .clipboard: return localized("Clipboard")
    case .midi: return localized("MIDI devices")
    case .popups: return localized("Pop-ups")
    case nil: return raw
    }
}
