// Hook tools (docs/agents.md, Tools ▸ Hooks from agents): an agent lists, creates, edits, pauses, resumes, reorders, duplicates, runs, and deletes the user's hooks, and clears their activity, through the registry calls Settings ▸ Automation makes.
// Hooks are the user's own and not a Persona's, so a hook is in a session's reach when every place its filter can reach lies in the session's tab range: Everywhere needs every Persona and space, a Persona needs all its spaces, and a space itself. Hooks outside it are neither listed nor changed.
// The mode alone decides each change: Read Only lists only, Ask Before Acting asks once on the change's card, and Act in Agent Tabs and Always Allow change at once, with no proposal sheet and no Touch ID, also while Confirm with Touch ID is on.
import AgentControl
import AI
import ARCHEngine
import Events
import Foundation

/// A hook as `list_hooks` reports it.
public struct AgentHookInfo: Equatable, Sendable {
    public var id: UUID
    public var name: String
    /// From 1, in the whole run order.
    public var position: Int
    public var event: BrowserEventKind
    /// The situation in words, such as "When a page loads".
    public var situation: String
    /// The trigger's options: `first`, `new`, or `every` for page loads; `new_host` or `any` for address changes; title sources and close reasons; Persona changes only.
    public var loads: String?
    public var includesRestoredTabs: Bool
    public var addressChanges: String?
    public var titleSources: [String]
    public var closeReasons: [String]
    public var personaChangesOnly: Bool
    /// Its places, sites, engines, and tab kinds.
    public var filter: BrowserEventFilter
    /// `javaScript` or `shell`.
    public var scriptKind: String
    /// Arch's script generated from the agent options.
    public var isGenerated: Bool
    /// The text of Arch's copy of the script; nil when it cannot be read.
    public var script: String?
    /// false when the copy changed outside Arch since it was saved or trusted.
    public var scriptMatches: Bool
    /// A shell script's file and its interpreter.
    public var shellSource: String?
    public var interpreter: String?
    /// `tabs`, `tabs.rename`, and `agent`.
    public var permissions: [String]
    public var agent: AgentRunOptions?
    /// Whether the agent runs may read pages: the agent grant's tab access.
    public var agentReadsPages: Bool
    public var record: AgentRunRecord
    /// In seconds.
    public var delay: Double
    public var timeout: Double
    public var runsPerDay: Int?
    public var isActive: Bool
    /// The pause's reason, such as `user` or `scriptChanged`, and its sentence.
    public var pauseReason: String?
    public var pauseSentence: String?
    /// `user`, `preset`, or `program`, and the preset's or program's name.
    public var origin: String
    public var originName: String?
    public var runsToday: Int
    public var failuresToday: Int
    public var lastRun: AgentHookLastRun?
    /// Provider destinations its runs wait for the user to allow.
    public var providersForReview: [String]

    public init(id: UUID, name: String, position: Int, event: BrowserEventKind, situation: String) {
        self.id = id
        self.name = name
        self.position = position
        self.event = event
        self.situation = situation
        self.loads = nil
        self.includesRestoredTabs = false
        self.addressChanges = nil
        self.titleSources = []
        self.closeReasons = []
        self.personaChangesOnly = false
        self.filter = .everything
        self.scriptKind = "javaScript"
        self.isGenerated = false
        self.script = nil
        self.scriptMatches = true
        self.shellSource = nil
        self.interpreter = nil
        self.permissions = []
        self.agent = nil
        self.agentReadsPages = false
        self.record = .activity
        self.delay = 0
        self.timeout = 30
        self.runsPerDay = nil
        self.isActive = true
        self.pauseReason = nil
        self.pauseSentence = nil
        self.origin = "user"
        self.originName = nil
        self.runsToday = 0
        self.failuresToday = 0
        self.lastRun = nil
        self.providersForReview = []
    }
}

/// A hook's last run or skip, as its row shows it.
public struct AgentHookLastRun: Equatable, Sendable {
    public var date: Date
    /// `completed`, `failed`, `timedOut`, `cancelled`, or `skipped`.
    public var outcome: String
    public var code: String?
    public var message: String?
    public var isTest: Bool

    public init(date: Date, outcome: String, code: String? = nil, message: String? = nil, isTest: Bool = false) {
        self.date = date
        self.outcome = outcome
        self.code = code
        self.message = message
        self.isTest = isTest
    }
}

/// The fields `create_hook` and `update_hook` give, checked for their words; nil leaves a field as it is, or at the editor's default for a new hook.
public struct AgentHookChange: Sendable {
    public var name: String?
    public var event: BrowserEventKind?
    /// `first`, `new`, or `every`.
    public var loads: String?
    public var includesRestoredTabs: Bool?
    /// `new_host` or `any`.
    public var addressChanges: String?
    public var titleSources: Set<BrowserTitleSource>?
    /// Empty: every reason.
    public var closeReasons: Set<BrowserTabCloseReason>?
    public var personaChangesOnly: Bool?
    public var scope: BrowserEventScope?
    public var sites: [AISitePattern]?
    public var exceptSites: [AISitePattern]?
    /// Empty: both engines.
    public var engines: Set<EngineKind>?
    /// Empty: every kind but agent tabs.
    public var tabKinds: Set<BrowserTabKind>?
    /// `tabs`, `tabs.rename`, and `agent`.
    public var permissions: Set<String>?
    /// The agent options' fields to change, as `arch.agent.run` names them.
    public var agentOptions: [String: AgentJSON]?
    public var agentReadsPages: Bool?
    public var record: AgentRunRecord?
    public var delay: Duration?
    public var timeout: Duration?
    /// 0: no limit.
    public var runsPerDay: Int?
    /// A JavaScript hook's script.
    public var script: String?
    /// A shell hook's file.
    public var shellScriptPath: String?
    public var generatedScript: Bool?

    public init() {}
}

/// What `run_hook` reports of a run.
public struct AgentHookRunReport: Equatable, Sendable {
    /// `completed`, `failed`, `timedOut`, `cancelled`, or `notRun`.
    public var outcome: String
    /// Why it did not run or failed.
    public var message: String?
    /// The names the run suggested for tabs, applied or, without apply, proposed.
    public var renamedTabs: [String]

    public init(outcome: String, message: String? = nil, renamedTabs: [String] = []) {
        self.outcome = outcome
        self.message = message
        self.renamedTabs = renamedTabs
    }
}

/// The hook registry's side of the hook tools, which runs the calls Settings ▸ Automation makes. `HookRegistry` conforms; the pane's global switches (Run Hooks, Allow Shell Scripts, Allow in Private Windows, Confirm with Touch ID) are settings, which the settings tools change.
@MainActor public protocol AgentHookManaging: AgentHookRegistrar {
    /// Every hook in run order.
    func listedHooks() -> [AgentHookInfo]
    /// Allow Shell Scripts, which a step that makes or changes a shell hook turns on.
    var allowsShellScripts: Bool { get }
    /// The paused shell hooks that turning Allow Shell Scripts on resumes.
    var shellHooksWaitingForShellScripts: Int { get }
    /// Adds the hook at the end of the list as the user's own, as the editor's Add does, without Touch ID.
    func createHook(_ change: AgentHookChange) async -> Result<UUID, AgentHookRefusal>
    /// Changes the given fields, as the editor's Save does, without Touch ID.
    func editHook(_ id: UUID, _ change: AgentHookChange) async -> Result<Void, AgentHookRefusal>
    /// Delete….
    func deleteHook(_ id: UUID) -> Result<Void, AgentHookRefusal>
    /// The row's switch off.
    func pauseUserHook(_ id: UUID) -> Result<Void, AgentHookRefusal>
    /// The row's switch on, or Resume. It never allows provider destinations, which only the user's Review ▸ Allow does; the hook's state afterwards says whether it runs, and its `providersForReview` what its runs still wait for.
    func resumeUserHook(_ id: UUID) -> Result<Void, AgentHookRefusal>
    /// Dragging the row; `index` from 0.
    func moveHook(_ id: UUID, to index: Int) -> Result<Void, AgentHookRefusal>
    /// Duplicate, which returns the copy's ID.
    func duplicateHook(_ id: UUID) -> Result<UUID, AgentHookRefusal>
    /// Run on Current Tab, or the editor's Test without Apply Changes.
    func runHook(_ id: UUID, onTab tabID: UUID, applying: Bool) async -> AgentHookRunReport
    /// Clear Activity.
    func clearHookActivity()
}

extension AgentToolHost {
    /// Runs a hook tool on the hooks in the client's reach; the mode decides each change.
    func hookTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        guard let registry = hookRegistrar as? AgentHookManaging else { return Self.notAvailable("This build of Arch cannot manage hooks.") }
        let all = registry.listedHooks()
        let reachable = all.filter { reaches($0.filter.scope, client) }

        var hook: AgentHookInfo?
        if let wanted = arguments["hook"]?.stringValue {
            let matches = reachable.filter { $0.id.uuidString.caseInsensitiveCompare(wanted) == .orderedSame }
            let named = matches.isEmpty ? reachable.filter { $0.name.localizedCaseInsensitiveCompare(wanted) == .orderedSame } : matches
            guard named.count < 2 else { return Self.error("ambiguousHook", "\(named.count) hooks are named \u{201C}\(wanted)\u{201D}. Name the hook by its id from list_hooks.") }
            guard let found = named.first else {
                return Self.error("hookNotFound", "No hook \u{201C}\(wanted)\u{201D} is in this session's reach. Call list_hooks for the hooks in reach.")
            }
            hook = found
        }
        if name == "list_hooks" { return Outcome(result: hookListResult(hook.map { [$0] } ?? reachable, whole: hook != nil, hiddenCount: hook == nil ? all.count - reachable.count : 0)) }

        // A change's fields, checked before any card asks about it.
        var change: AgentHookChange?
        if name == "create_hook" || name == "update_hook" {
            switch hookChange(arguments, client) {
            case .value(let made): change = made
            case .outcome(let outcome): return outcome
            }
            // A new hook without places runs in the session's tab range, not Everywhere; a range with no place a hook can run in, as a private window's session with a space range, fails before any card.
            if name == "create_hook", change?.scope == nil {
                let scope = defaultHookScope(for: client)
                if case .places(let places) = scope, places.isEmpty {
                    return Outcome(result: Self.refusal(.p17, "The session's tab range holds no Persona or space a hook runs in. Widen the tab range to a Persona or All Personas."))
                }
                change?.scope = scope
            }
        }
        var tabID: UUID?
        if name == "run_hook" {
            let handle = arguments["tab"]?.stringValue ?? ""
            guard let id = state.handles.tabs.id(for: handle), let tab = host.tabs(withIDs: [id]).first else {
                return Self.error("tabNotFound", "No tab \(handle) is in this session.")
            }
            guard isInScope(tab, client) else { return Outcome(result: Self.refusal(.p17, "This tab is outside the session's tab range.", handle: handle)) }
            tabID = id
        }
        // A move without a position fails before any card asks the user.
        if name == "move_hook", arguments["position"].map({ if case .number = $0 { return false }; return true }) ?? true {
            return Self.error("invalidArguments", "move_hook needs position.")
        }
        if name == "clear_hook_activity", reachable.count != all.count {
            return Outcome(result: Self.refusal(.p17, "Some hooks run in places outside the session's tab range, and Clear Activity empties their runs too."))
        }
        let title = hook?.name ?? change?.name ?? ""
        // A shell hook's file turns on Allow Shell Scripts within the step the mode allows, so the card says so.
        let turnsOnShellScripts = change?.shellScriptPath != nil && !registry.allowsShellScripts
        // Turning the switch on resumes the shell hooks it paused, so the card counts them.
        let resumed = turnsOnShellScripts ? registry.shellHooksWaitingForShellScripts : 0
        let resumedSentence = resumed == 0 ? "" : resumed == 1 ? "; 1 paused shell hook runs again too" : "; \(resumed) paused shell hooks run again too"
        let resumedShown = resumed == 0 ? "" : localized("; \(resumed) paused shell hooks run again too")
        let sentence: String
        let shown: String
        var details: [AgentCardDetail?] = []
        switch name {
        case "create_hook" where turnsOnShellScripts:
            sentence = "Add the hook \u{201C}\(title)\u{201D} and turn on Allow Shell Scripts" + resumedSentence
            shown = localized("Add the hook \u{201C}\(title)\u{201D} and turn on Allow Shell Scripts") + resumedShown
        case "create_hook":
            sentence = "Add the hook \u{201C}\(title)\u{201D}"
            shown = localized("Add the hook \u{201C}\(title)\u{201D}")
        case "update_hook" where turnsOnShellScripts:
            sentence = "Change the hook \u{201C}\(title)\u{201D} and turn on Allow Shell Scripts" + resumedSentence
            shown = localized("Change the hook \u{201C}\(title)\u{201D} and turn on Allow Shell Scripts") + resumedShown
        case "update_hook":
            sentence = "Change the hook \u{201C}\(title)\u{201D}"
            shown = localized("Change the hook \u{201C}\(title)\u{201D}")
        case "pause_hook":
            sentence = "Pause the hook \u{201C}\(title)\u{201D}"
            shown = localized("Pause the hook \u{201C}\(title)\u{201D}")
        case "resume_hook":
            sentence = "Resume the hook \u{201C}\(title)\u{201D}"
            shown = localized("Resume the hook \u{201C}\(title)\u{201D}")
        case "move_hook":
            sentence = "Move the hook \u{201C}\(title)\u{201D}"
            shown = localized("Move the hook \u{201C}\(title)\u{201D}")
        case "duplicate_hook":
            sentence = "Duplicate the hook \u{201C}\(title)\u{201D}"
            shown = localized("Duplicate the hook \u{201C}\(title)\u{201D}")
        case "run_hook":
            sentence = "Run the hook \u{201C}\(title)\u{201D} on this tab"
            shown = localized("Run the hook \u{201C}\(title)\u{201D} on this tab")
            details = [.tab(tabID.flatMap { host.tabs(withIDs: [$0]).first })]
        case "delete_hook":
            sentence = "Delete the hook \u{201C}\(title)\u{201D}"
            shown = localized("Delete the hook \u{201C}\(title)\u{201D}")
        case "clear_hook_activity":
            sentence = "Clear the hooks' activity"
            shown = localized("Clear the hooks\u{2019} activity")
        default:
            return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
        let decision: AgentActivityEntry.Decision?
        // What an added or changed hook runs: its script, its file, or its agent's instructions.
        let runs = change?.script ?? change?.shellScriptPath ?? change?.agentOptions?["prompt"]?.stringValue
        switch await approveAppChange(client, sentence: sentence, shown: shown, details: details, exactText: runs, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }

        let id = hook?.id ?? UUID()
        var structured: [String: AgentJSON] = ["hook": .string(id.uuidString)]
        var text: String
        let result: Result<Void, AgentHookRefusal>
        switch name {
        case "create_hook":
            switch await registry.createHook(change ?? AgentHookChange()) {
            case .success(let added):
                structured["hook"] = .string(added.uuidString)
                result = .success(())
            case .failure(let refusal):
                result = .failure(refusal)
            }
            text = "Added the hook \u{201C}\(title)\u{201D}. It runs from now on." + (turnsOnShellScripts ? " Allow Shell Scripts is on now\(resumed > 0 ? ", and \(resumed) paused shell hooks run again" : "")." : "")
        case "update_hook":
            result = await registry.editHook(id, change ?? AgentHookChange())
            text = "Changed the hook \u{201C}\(title)\u{201D}." + (turnsOnShellScripts ? " Allow Shell Scripts is on now\(resumed > 0 ? ", and \(resumed) paused shell hooks run again" : "")." : "")
        case "pause_hook":
            result = registry.pauseUserHook(id)
            text = "Paused the hook \u{201C}\(title)\u{201D}."
        case "resume_hook":
            result = registry.resumeUserHook(id)
            let now = registry.listedHooks().first(where: { $0.id == id })
            if let now, !now.isActive {
                text = "The hook \u{201C}\(title)\u{201D} stays paused: \(now.pauseSentence ?? now.pauseReason ?? "")"
                structured["active"] = .bool(false)
            } else {
                text = "Resumed the hook \u{201C}\(title)\u{201D}."
                structured["active"] = .bool(true)
            }
            // resume_hook never allows provider destinations, so the agent learns which ones its runs still wait for; a pause for them already says so.
            if let now, !now.providersForReview.isEmpty, now.pauseReason != "unknownProvider" {
                text += " Its runs wait for provider destinations that only the user can allow, with Review ▸ Allow in Settings ▸ Automation: \(now.providersForReview.joined(separator: ", "))."
            }
        case "move_hook":
            guard case .number(let position)? = arguments["position"] else { return Self.error("invalidArguments", "move_hook needs position.") }
            let index = min(max(Int(position), 1), all.count) - 1
            result = registry.moveHook(id, to: index)
            structured["position"] = .number(Double(index + 1))
            text = "Moved the hook \u{201C}\(title)\u{201D} to position \(index + 1) of \(all.count)."
        case "duplicate_hook":
            switch registry.duplicateHook(id) {
            case .success(let copy):
                structured["copy"] = .string(copy.uuidString)
                result = .success(())
            case .failure(let refusal):
                result = .failure(refusal)
            }
            text = "Added a copy of the hook \u{201C}\(title)\u{201D} after the last hook."
        case "run_hook":
            let applying = arguments["apply"] != .bool(false)
            // The hook ran: its result goes back even when the session stopped or moved on meanwhile, since the change already happened.
            let report = await registry.runHook(id, onTab: tabID ?? UUID(), applying: applying)
            structured["outcome"] = .string(report.outcome)
            structured["names"] = .array(report.renamedTabs.map(AgentJSON.string))
            if let message = report.message { structured["message"] = .string(message) }
            guard report.outcome != "notRun" else {
                return Outcome(result: AgentToolResult(status: .refused, code: "hookRefused", text: "The hook \u{201C}\(title)\u{201D} did not run. \(report.message ?? "")",
                                                       structured: .object(structured)), decision: decision)
            }
            result = .success(())
            text = Self.runSentence(report, title: title, applying: applying)
        case "delete_hook":
            result = registry.deleteHook(id)
            text = "Deleted the hook \u{201C}\(title)\u{201D} and its script."
        default:
            registry.clearHookActivity()
            result = .success(())
            text = "Cleared the hooks' run log and last runs."
            structured = [:]
        }
        // The step already ran, so its result goes back whether or not the session is still current.
        switch result {
        case .success:
            return Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)), step: sentence, shownStep: shown, decision: decision)
        case .failure(let refusal):
            return Outcome(result: AgentToolResult(status: .refused, code: "hookRefused", text: "Arch could not do it: \(refusal.message)"), decision: decision)
        }
    }

    /// The spaces of the client's tab range: a session in its own space's range reaches that space only.
    func hookSpaces(for client: AgentToolClient) -> [AgentSpaceInfo] {
        let spaces = allowedSpaces(for: client)
        guard client.session != nil, client.tabRange == .space else { return spaces }
        // A private window's session has the space its window was opened from.
        let spaceID = client.privateSessionID == nil ? client.spaceID : privateOrigin(of: client)?.spaceID
        return spaces.filter { $0.id == spaceID }
    }

    /// The places a new hook runs in when the call names none: the client's tab range, as Everywhere when it covers every Persona, each Persona it covers whole, and each other space it reaches.
    func defaultHookScope(for client: AgentToolClient) -> BrowserEventScope {
        if reaches(.everywhere, client) { return .everywhere }
        let spaces = hookSpaces(for: client)
        var places: [BrowserPlace] = []
        var covered: Set<UUID> = []
        for persona in allowedPersonas(for: client) where reaches(.places([.persona(persona.id)]), client) {
            places.append(.persona(persona.id))
            covered.formUnion(host.spaces(in: persona.id).map(\.id))
        }
        places += spaces.filter { !covered.contains($0.id) }.map { .space($0.id) }
        return .places(places)
    }

    /// Whether every place the scope can reach lies in the client's tab range: Everywhere needs every Persona with all its spaces, a Persona all its spaces, and a space itself.
    func reaches(_ scope: BrowserEventScope, _ client: AgentToolClient) -> Bool {
        let personas = Set(allowedPersonas(for: client).map(\.id))
        let spaces = Set(hookSpaces(for: client).map(\.id))
        func covers(persona id: UUID) -> Bool { personas.contains(id) && host.spaces(in: id).allSatisfy { spaces.contains($0.id) } }
        switch scope {
        case .everywhere:
            return !host.personas.isEmpty && host.personas.allSatisfy { covers(persona: $0.id) }
        case .places(let places):
            return places.allSatisfy { place in
                switch place {
                case .persona(let id): return covers(persona: id)
                case .space(let id): return spaces.contains(id)
                }
            }
        }
    }

    /// The change `create_hook` or `update_hook` gives, with its places resolved in the client's reach, or the error of the first field Arch does not accept.
    func hookChange(_ arguments: [String: AgentJSON], _ client: AgentToolClient) -> Resolved<AgentHookChange> {
        func strings(_ key: String) -> [String]? {
            guard case .array(let items)? = arguments[key] else { return nil }
            return items.compactMap(\.stringValue)
        }
        func integer(_ key: String) -> Int? {
            guard case .number(let number)? = arguments[key] else { return nil }
            return Int(number)
        }
        func flag(_ key: String) -> Bool? {
            guard case .bool(let value)? = arguments[key] else { return nil }
            return value
        }
        func invalid(_ text: String) -> Resolved<AgentHookChange> { .outcome(Self.error("invalidArguments", text)) }
        var change = AgentHookChange()
        if let name = arguments["name"]?.stringValue {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return invalid("A hook's name must not be empty.") }
            change.name = trimmed
        }
        if let event = arguments["event"]?.stringValue {
            guard let kind = BrowserEventKind(rawValue: event) else { return invalid("Arch has no event named \(event).") }
            change.event = kind
        }
        change.loads = arguments["loads"]?.stringValue
        change.includesRestoredTabs = flag("include_restored_tabs")
        change.addressChanges = arguments["address_changes"]?.stringValue
        if let sources = strings("title_sources") { change.titleSources = Set(sources.compactMap(BrowserTitleSource.init(rawValue:))) }
        if let reasons = strings("close_reasons") { change.closeReasons = reasons.contains("any") ? [] : Set(reasons.compactMap(BrowserTabCloseReason.init(rawValue:))) }
        change.personaChangesOnly = flag("persona_changes_only")
        if let places = strings("places") {
            switch hookScope(places, client) {
            case .success(let scope): change.scope = scope
            case .failure(let refusal): return .outcome(Outcome(result: Self.refusal(.p17, refusal.message)))
            }
        }
        var patterns: [AISitePattern]?
        if let sites = strings("sites") {
            var parsed: [AISitePattern] = []
            for site in sites {
                guard let pattern = AISitePattern(parsing: site) else { return invalid("\u{201C}\(site)\u{201D} is not a site.") }
                parsed.append(pattern)
            }
            patterns = parsed
        }
        switch arguments["site_rule"]?.stringValue {
        case "all":
            change.sites = []
            change.exceptSites = []
        case "except":
            guard let patterns else { return invalid("site_rule except needs sites.") }
            change.sites = []
            change.exceptSites = patterns
        default:
            if let patterns {
                change.sites = patterns
                change.exceptSites = []
            } else if arguments["site_rule"] != nil {
                return invalid("site_rule only needs sites.")
            }
        }
        switch arguments["engines"]?.stringValue {
        case "both": change.engines = []
        case "webkit": change.engines = [.webKit]
        case "chromium": change.engines = [.chromium]
        default: break
        }
        if let kinds = strings("tab_kinds") {
            change.tabKinds = kinds.contains("all") ? [] : Set(kinds.compactMap { name -> BrowserTabKind? in name == "small-window" ? .smallWindow : BrowserTabKind(rawValue: name) })
        }
        if let permissions = strings("permissions") { change.permissions = Set(permissions).subtracting(["none"]) }
        if let text = arguments["agent_options"]?.stringValue, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard case .object(let fields)? = try? AgentJSON.decode(Data(text.utf8)) else { return invalid("agent_options must be a JSON object, as arch.agent.run takes it.") }
            change.agentOptions = fields
        }
        change.agentReadsPages = flag("agent_reads_pages")
        change.record = arguments["record"]?.stringValue.flatMap(AgentRunRecord.init(rawValue:))
        change.delay = integer("delay_ms").map { .milliseconds($0) }
        change.timeout = integer("timeout_s").map { .seconds($0) }
        change.runsPerDay = integer("runs_per_day")
        change.script = arguments["script"]?.stringValue
        if let path = arguments["script_path"]?.stringValue {
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else { return invalid("script_path must be an absolute path.") }
            change.shellScriptPath = expanded
        }
        change.generatedScript = flag("generated_script")
        let scripts = [change.script != nil, change.shellScriptPath != nil, change.generatedScript == true].filter { $0 }.count
        guard scripts < 2 else { return invalid("Give one of script, script_path, or generated_script.") }
        return .value(change)
    }

    /// The places a list names, each in the client's reach: Everywhere, a Persona, a Persona / Space, or a space of the client's Persona.
    func hookScope(_ names: [String], _ client: AgentToolClient) -> Result<BrowserEventScope, AgentHookRefusal> {
        if names.contains(where: { $0.caseInsensitiveCompare("everywhere") == .orderedSame }) {
            guard reaches(.everywhere, client) else { return .failure(AgentHookRefusal("Everywhere reaches places outside the session's tab range.")) }
            return .success(.everywhere)
        }
        var places: [BrowserPlace] = []
        let personas = allowedPersonas(for: client)
        for name in names {
            let parts = name.components(separatedBy: " / ")
            let place: BrowserPlace?
            if parts.count == 2 {
                let persona = Self.uniquePersona(parts[0].trimmingCharacters(in: .whitespaces), in: personas)
                let matches = persona.map { host.spaces(in: $0.id).filter { space in
                    space.name.localizedCaseInsensitiveCompare(parts[1].trimmingCharacters(in: .whitespaces)) == .orderedSame
                } } ?? []
                place = matches.count == 1 ? .space(matches[0].id) : nil
            } else if let persona = Self.uniquePersona(name, in: personas) {
                place = .persona(persona.id)
            } else if personas.contains(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                return .failure(AgentHookRefusal("More than one Persona has that name. Use its ID from list_personas."))
            } else {
                // Every new Persona starts with a space of the same name, so a name alone means a space of the client's own Persona.
                let matches = host.spaces(in: privateOrigin(of: client)?.personaID ?? client.personaID).filter { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
                place = matches.count == 1 ? .space(matches[0].id) : nil
            }
            guard let place else { return .failure(AgentHookRefusal("Arch has no unique Persona or space named \u{201C}\(name)\u{201D}. Call list_spaces for the names.")) }
            guard reaches(.places([place]), client) else { return .failure(AgentHookRefusal("\u{201C}\(name)\u{201D} is outside the session's tab range.")) }
            if !places.contains(place) { places.append(place) }
        }
        return .success(.places(places))
    }

    /// A place's name as the user sees it: a Persona, or Persona / Space.
    func hookPlaceName(_ place: BrowserPlace) -> String {
        switch place {
        case .persona(let id): return host.personas.first { $0.id == id }?.name ?? "a deleted Persona"
        case .space(let id):
            for persona in host.personas {
                if let space = host.spaces(in: persona.id).first(where: { $0.id == id }) { return "\(persona.name) / \(space.name)" }
            }
            return "a deleted space"
        }
    }

    /// What run_hook says of a run.
    static func runSentence(_ report: AgentHookRunReport, title: String, applying: Bool) -> String {
        let name = "The hook \u{201C}\(title)\u{201D}"
        switch report.outcome {
        case "completed":
            guard !report.renamedTabs.isEmpty else { return "\(name) ran and changed nothing." }
            let names = report.renamedTabs.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
            return applying ? "\(name) ran and named tabs \(names)." : "\(name) ran and would name tabs \(names); nothing was applied."
        case "failed": return "\(name) failed: \(report.message ?? "")"
        case "timedOut": return "\(name) ran out of time."
        default: return "\(name) was stopped."
        }
    }

    /// The hooks as text and as `structured`; the whole script only for one hook.
    func hookListResult(_ hooks: [AgentHookInfo], whole: Bool, hiddenCount: Int) -> AgentToolResult { Self.hookList(hooks, whole: whole, hiddenCount: hiddenCount, placeName: hookPlaceName) }

    static func hookList(_ hooks: [AgentHookInfo], whole: Bool, hiddenCount: Int, placeName: ((BrowserPlace) -> String)? = nil) -> AgentToolResult {
        let shownLimit = whole ? Int.max : 2_000
        var lines: [String] = []
        if hooks.isEmpty { lines.append("No hooks are in this session's reach.") }
        if hiddenCount > 0 { lines.append("\(hiddenCount) more hooks run in places outside the session's tab range and are not listed.") }
        var rows: [AgentJSON] = []
        for hook in hooks {
            var parts = ["\(hook.position). \(hook.name) (\(hook.id.uuidString))", hook.isActive ? "on" : "paused: \(hook.pauseSentence ?? hook.pauseReason ?? "")", hook.situation]
            switch hook.filter.scope {
            case .everywhere: parts.append("everywhere")
            case .places(let places): parts.append("in " + (places.isEmpty ? "no place" : places.map { placeName?($0) ?? "\($0)" }.joined(separator: ", ")))
            }
            if !hook.filter.sites.isEmpty { parts.append("only \(hook.filter.sites.map(\.value).joined(separator: ", "))") }
            if !hook.filter.exceptSites.isEmpty { parts.append("except \(hook.filter.exceptSites.map(\.value).joined(separator: ", "))") }
            if !hook.filter.engines.isEmpty { parts.append("engines \(hook.filter.engines.map(\.rawValue).sorted().joined(separator: ", "))") }
            if !hook.filter.tabKinds.isEmpty { parts.append("tab kinds \(hook.filter.tabKinds.map(\.rawValue).sorted().joined(separator: ", "))") }
            parts.append(hook.scriptKind == "shell" ? "shell script \(hook.shellSource ?? "")\(hook.interpreter.map { " run by \($0)" } ?? "")" : hook.isGenerated ? "Arch's agent script" : "JavaScript")
            if !hook.scriptMatches { parts.append("its script changed outside Arch") }
            if !hook.permissions.isEmpty { parts.append("permissions \(hook.permissions.joined(separator: ", "))") }
            if let agent = hook.agent {
                parts.append("agent: \(agent.prompt) · tools \(agent.tools.joined(separator: ", ")) · \(Int(agent.limits.timeout.components.seconds)) s, \(agent.limits.rounds) rounds, \(agent.limits.toolCalls) tool calls\(hook.agentReadsPages ? " · reads pages" : "")")
            }
            parts.append("record \(hook.record.rawValue), delay \(seconds(hook.delay)), timeout \(seconds(hook.timeout))\(hook.runsPerDay.map { ", \($0) runs a day" } ?? "")")
            parts.append("today \(hook.runsToday) runs, \(hook.failuresToday) failures")
            if let last = hook.lastRun { parts.append("last run \(last.date.ISO8601Format()) \(last.outcome)\(last.code.map { " (\($0))" } ?? "")\(last.message.map { ": \($0)" } ?? "")") }
            if !hook.providersForReview.isEmpty { parts.append("waits for provider destinations \(hook.providersForReview.joined(separator: ", "))") }
            if hook.origin != "user" { parts.append("added by \(hook.origin == "program" ? "the program" : "the preset") \(hook.originName ?? "")") }
            lines.append("- " + parts.joined(separator: "; "))
            var script = hook.script ?? ""
            if script.count > shownLimit { script = String(script.prefix(shownLimit)) + "\n… (call list_hooks with this hook for the whole script)" }
            if hook.script != nil { lines.append("```\n\(script)\n```") }

            var row: [String: AgentJSON] = [
                "id": .string(hook.id.uuidString), "name": .string(hook.name), "position": .number(Double(hook.position)), "event": .string(hook.event.rawValue),
                "situation": .string(hook.situation), "includeRestoredTabs": .bool(hook.includesRestoredTabs), "personaChangesOnly": .bool(hook.personaChangesOnly),
                "titleSources": .array(hook.titleSources.map(AgentJSON.string)), "closeReasons": .array(hook.closeReasons.map(AgentJSON.string)),
                "sites": .array(hook.filter.sites.map { .string($0.value) }), "exceptSites": .array(hook.filter.exceptSites.map { .string($0.value) }),
                "engines": .array(hook.filter.engines.map(\.rawValue).sorted().map(AgentJSON.string)),
                "tabKinds": .array(hook.filter.tabKinds.map(\.rawValue).sorted().map(AgentJSON.string)),
                "scriptKind": .string(hook.scriptKind), "generated": .bool(hook.isGenerated), "scriptMatches": .bool(hook.scriptMatches),
                "script": hook.script.map { .string(String($0.prefix(shownLimit))) } ?? .null,
                "permissions": .array(hook.permissions.map(AgentJSON.string)), "agentReadsPages": .bool(hook.agentReadsPages), "record": .string(hook.record.rawValue),
                "delay": .number(hook.delay), "timeout": .number(hook.timeout), "runsPerDay": hook.runsPerDay.map { .number(Double($0)) } ?? .null,
                "active": .bool(hook.isActive), "pauseReason": hook.pauseReason.map(AgentJSON.string) ?? .null, "origin": .string(hook.origin),
                "runsToday": .number(Double(hook.runsToday)), "failuresToday": .number(Double(hook.failuresToday)),
                "providersForReview": .array(hook.providersForReview.map(AgentJSON.string)),
            ]
            if let loads = hook.loads { row["loads"] = .string(loads) }
            if let changes = hook.addressChanges { row["addressChanges"] = .string(changes) }
            switch hook.filter.scope {
            case .everywhere: row["places"] = .array([.string("Everywhere")])
            case .places(let places): row["places"] = .array(places.map { .string(placeName?($0) ?? "\($0)") })
            }
            if let source = hook.shellSource { row["scriptPath"] = .string(source) }
            if let interpreter = hook.interpreter { row["interpreter"] = .string(interpreter) }
            if let agent = hook.agent, let options = try? AgentJSON(encoding: agent) { row["agentOptions"] = options }
            if let name = hook.originName { row["originName"] = .string(name) }
            if let last = hook.lastRun {
                row["lastRun"] = .object(["date": .string(last.date.ISO8601Format()), "outcome": .string(last.outcome), "code": last.code.map(AgentJSON.string) ?? .null,
                                          "message": last.message.map(AgentJSON.string) ?? .null, "test": .bool(last.isTest)])
            }
            rows.append(.object(row))
        }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["hooks": .array(rows)])
    }
}
