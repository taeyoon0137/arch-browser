// `agent.json` holds Settings ▸ AI ▸ Agent Tasks and Settings ▸ Automation ▸ Other Programs, grants that outlive a launch, and the Agents Persona's ID (docs/agents.md, Storage).
// Grants that last only until Arch quits remain in memory. The file holds no secrets and is sealed by `AgentSettingsFile`.
import AgentControl
import AI
import Foundation

/// The agent settings and persistent grants stored in `agent.json`.
/// Which of the user's tabs an in-app session may reach: its own space's, its own Persona's, or every Persona's. Always Allow acts in each of them without asking; the other modes read them after list_tabs and act in one after the user shares it for acting with request_tab.
public enum AgentTabRange: String, Codable, CaseIterable, Sendable {
    /// The tabs of the session's own space.
    case space
    case persona
    case allPersonas

    public var localizedTitle: String {
        switch self {
        case .space: return localized("This Space\u{2019}s Tabs")
        case .persona: return localized("This Persona\u{2019}s Tabs")
        case .allPersonas: return localized("All Personas\u{2019} Tabs")
        }
    }
}

/// Where `hand_to_user` shows a page the agent opened, one of the session's own agent tabs, while the user acts in it. A tab of the user's always shows in the main window.
public enum AgentHandOffPlace: String, Codable, CaseIterable, Sendable {
    /// A small window of its own, leaving the main window as it was.
    case smallWindow
    /// Inside the agent panel, above the session's conversation and its card.
    case agentPanel
    /// The main window, which goes back to its earlier tab once the step ends.
    case mainWindow

    public var localizedTitle: String {
        switch self {
        case .smallWindow: return localized("Small Window")
        case .agentPanel: return localized("Agent Panel")
        case .mainWindow: return localized("Main Window")
        }
    }
}

public struct AgentSettings: Codable, Equatable, Sendable {
    /// Allow Outside Clients: whether `arch-cli` and `arch-mcp` may ask for grants. Off until the user turns it on.
    public var allowsOutsideClients = false
    /// Grants for 24 hours or until the user revokes them, oldest first.
    public var grants: [AgentGrant] = []
    /// Plugin grants lasting a day or always, under the same seal as outside-client grants.
    public var pluginGrants: [AgentPluginGrant] = []
    /// A grant that ended or was revoked needs a new explicit choice, including after Arch quits.
    public var configuredPluginGrants: Set<AgentPluginGrantKey> = []
    /// The Persona Arch created for outside clients, which stays agent-only (agent decision 9) while this file names it.
    public var agentsPersonaID: UUID?
    /// New sessions start in: the mode of an in-app session the user starts, and the ceiling of one that `arch-cli task` starts.
    public var newSessionMode = AgentAccessLevel.askBeforeActing
    /// The tabs a new in-app session reaches; the panel changes it for one session.
    public var newSessionTabRange = AgentTabRange.persona
    /// Nil follows the Agent Tasks route; an unavailable saved model also falls back to that route.
    public var newSessionModel: AIModelRef?
    /// Nil leaves effort to the selected model's default. Unsupported levels are left out of a request.
    public var newSessionEffort: String?
    /// An explicit saved choice is distinct from the factory value, including the model's default effort.
    public var hasNewSessionModeDefault = false
    public var hasNewSessionTabRangeDefault = false
    public var hasNewSessionEffortDefault = false
    /// Let In-App Agents Search History: whether in-app sessions may call `search_history`, over the history of the session's Persona.
    public var inAppAgentsSearchHistory = false
    /// Show Pages Handed to You In: where `hand_to_user` shows a page the agent opened.
    public var handOffPlace = AgentHandOffPlace.agentPanel
    /// Keep Codex's Copy of Agent Conversations: deleting a session then leaves its thread in Codex's folder.
    public var keepsCodexCopy = false
    /// Allow new agent tasks to load the global instruction file from Codex's home.
    public var readsCodexInstructions = false
    /// Let In-App Agents Use the Tool's Own MCP Servers: Claude Code sessions also load the servers the user connected to Claude Code, and their calls follow the session's mode: Read Only refuses them, Ask Before Acting asks on a card, and the other modes run them. On until the user turns it off.
    public var inAppAgentsUseToolServers = true
    /// Instructions: the user's text for every in-app task, and texts for pages that a pattern matches (`AgentInstructions.swift`).
    public var instructions = ""
    public var siteInstructions: [AgentSiteInstruction] = []
    /// How long an outside client's card and the grant and hook sheets stay open, in minutes, among `AgentLimits.outsideApprovalMinuteChoices`.
    public var outsideApprovalMinutes = AgentLimits.outsideApprovalDefaultMinutes
    /// How long an in-app session's card and its wait while the user holds the session stay open, in minutes, among `AgentLimits.inAppApprovalMinuteChoices`.
    public var inAppApprovalMinutes = AgentLimits.inAppApprovalMinutes
    /// How soon an outside client's call that waits for the user answers `approvalPending`, in seconds, among `AgentLimits.callAnswerSecondChoices`.
    public var callAnswerSeconds = AgentLimits.callAnswerSeconds
    /// How long an in-app session's CLI waits for Arch's tool server to start, in seconds, among `AgentLimits.toolServerStartSecondChoices`.
    public var toolServerStartSeconds = AgentLimits.toolServerStartSeconds
    /// Ask for Touch ID When Allowing Programs: whether Allow on the grant sheet asks for Touch ID or the login password, for the grants `AgentGrantChoice.needsAuthentication` names, and whether a scope change and Allow on an outside client's sensitive card, such as `request_tab`'s Share, ask for it outside Always Allow. Off until the user turns it on.
    public var grantsAskForTouchID = false
    /// Keep Mac Awake While Agents Work: while a session's turn, an outside program's call, or an agent run works, macOS does not idle-sleep; the display still may. On until the user turns it off, by the user's decision; onboarding's agent step offers it as recommended (`AgentKeepAwake`).
    public var keepsMacAwake = true

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case allowsOutsideClients, grants, scopedGrants, pluginGrants, configuredPluginGrants, agentsPersonaID, newSessionMode, newSessionTabRange, newSessionModel, newSessionEffort, inAppAgentsSearchHistory, keepsCodexCopy, readsCodexInstructions, inAppAgentsUseToolServers, instructions, siteInstructions, handOffPlace
        case outsideApprovalMinutes, inAppApprovalMinutes, callAnswerSeconds, toolServerStartSeconds, grantsAskForTouchID, keepsMacAwake
        case hasNewSessionModeDefault, hasNewSessionTabRangeDefault, hasNewSessionEffortDefault
    }

    /// A field that a hand-written file or an earlier build lacks takes its default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        allowsOutsideClients = try container.decodeIfPresent(Bool.self, forKey: .allowsOutsideClients) ?? false
        grants = try container.decodeIfPresent([AgentGrant].self, forKey: .grants) ?? []
        grants += try container.decodeIfPresent([AgentGrant].self, forKey: .scopedGrants) ?? []
        pluginGrants = try container.decodeIfPresent([AgentPluginGrant].self, forKey: .pluginGrants) ?? []
        configuredPluginGrants = try container.decodeIfPresent(Set<AgentPluginGrantKey>.self, forKey: .configuredPluginGrants) ?? []
        configuredPluginGrants.formUnion(pluginGrants.map(\.key))
        agentsPersonaID = try container.decodeIfPresent(UUID.self, forKey: .agentsPersonaID)
        newSessionMode = try container.decodeIfPresent(AgentAccessLevel.self, forKey: .newSessionMode) ?? .askBeforeActing
        newSessionTabRange = try container.decodeIfPresent(AgentTabRange.self, forKey: .newSessionTabRange) ?? .persona
        newSessionModel = try container.decodeIfPresent(AIModelRef.self, forKey: .newSessionModel)
        newSessionEffort = try container.decodeIfPresent(String.self, forKey: .newSessionEffort)
        hasNewSessionModeDefault = try container.decodeIfPresent(Bool.self, forKey: .hasNewSessionModeDefault) ?? container.contains(.newSessionMode)
        hasNewSessionTabRangeDefault = try container.decodeIfPresent(Bool.self, forKey: .hasNewSessionTabRangeDefault) ?? container.contains(.newSessionTabRange)
        hasNewSessionEffortDefault = try container.decodeIfPresent(Bool.self, forKey: .hasNewSessionEffortDefault) ?? container.contains(.newSessionEffort)
        inAppAgentsSearchHistory = try container.decodeIfPresent(Bool.self, forKey: .inAppAgentsSearchHistory) ?? false
        keepsCodexCopy = try container.decodeIfPresent(Bool.self, forKey: .keepsCodexCopy) ?? false
        readsCodexInstructions = try container.decodeIfPresent(Bool.self, forKey: .readsCodexInstructions) ?? false
        handOffPlace = (try? container.decodeIfPresent(AgentHandOffPlace.self, forKey: .handOffPlace)) ?? .agentPanel
        inAppAgentsUseToolServers = try container.decodeIfPresent(Bool.self, forKey: .inAppAgentsUseToolServers) ?? true
        instructions = try container.decodeIfPresent(String.self, forKey: .instructions) ?? ""
        siteInstructions = try container.decodeIfPresent([AgentSiteInstruction].self, forKey: .siteInstructions) ?? []
        outsideApprovalMinutes = try container.decodeIfPresent(Int.self, forKey: .outsideApprovalMinutes) ?? AgentLimits.outsideApprovalDefaultMinutes
        inAppApprovalMinutes = try container.decodeIfPresent(Int.self, forKey: .inAppApprovalMinutes) ?? AgentLimits.inAppApprovalMinutes
        callAnswerSeconds = try container.decodeIfPresent(Int.self, forKey: .callAnswerSeconds) ?? AgentLimits.callAnswerSeconds
        toolServerStartSeconds = try container.decodeIfPresent(Int.self, forKey: .toolServerStartSeconds) ?? AgentLimits.toolServerStartSeconds
        grantsAskForTouchID = try container.decodeIfPresent(Bool.self, forKey: .grantsAskForTouchID) ?? false
        keepsMacAwake = try container.decodeIfPresent(Bool.self, forKey: .keepsMacAwake) ?? true
    }
    /// Older builds ignore explicit scopes rather than widening them to the primary Persona.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(allowsOutsideClients, forKey: .allowsOutsideClients)
        try container.encode(grants.filter { $0.scope == nil }, forKey: .grants)
        try container.encode(grants.filter { $0.scope != nil }, forKey: .scopedGrants)
        try container.encode(pluginGrants.filter(\.isPersistent), forKey: .pluginGrants)
        try container.encode(configuredPluginGrants, forKey: .configuredPluginGrants)
        try container.encodeIfPresent(agentsPersonaID, forKey: .agentsPersonaID)
        try container.encode(newSessionMode, forKey: .newSessionMode)
        try container.encode(newSessionTabRange, forKey: .newSessionTabRange)
        try container.encodeIfPresent(newSessionModel, forKey: .newSessionModel)
        try container.encodeIfPresent(newSessionEffort, forKey: .newSessionEffort)
        try container.encode(hasNewSessionModeDefault, forKey: .hasNewSessionModeDefault)
        try container.encode(hasNewSessionTabRangeDefault, forKey: .hasNewSessionTabRangeDefault)
        try container.encode(hasNewSessionEffortDefault, forKey: .hasNewSessionEffortDefault)
        try container.encode(inAppAgentsSearchHistory, forKey: .inAppAgentsSearchHistory)
        try container.encode(keepsCodexCopy, forKey: .keepsCodexCopy)
        try container.encode(readsCodexInstructions, forKey: .readsCodexInstructions)
        try container.encode(handOffPlace, forKey: .handOffPlace)
        try container.encode(inAppAgentsUseToolServers, forKey: .inAppAgentsUseToolServers)
        try container.encode(instructions, forKey: .instructions)
        try container.encode(siteInstructions, forKey: .siteInstructions)
        try container.encode(outsideApprovalMinutes, forKey: .outsideApprovalMinutes)
        try container.encode(inAppApprovalMinutes, forKey: .inAppApprovalMinutes)
        try container.encode(callAnswerSeconds, forKey: .callAnswerSeconds)
        try container.encode(toolServerStartSeconds, forKey: .toolServerStartSeconds)
        try container.encode(grantsAskForTouchID, forKey: .grantsAskForTouchID)
        try container.encode(keepsMacAwake, forKey: .keepsMacAwake)
    }
}

/// Access the user gave one outside client: a ceiling for its calls, never an approval (docs/agents.md, Outside clients: identity, grants, revocation).
public struct AgentGrant: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var client: AgentClientIdentity
    public var personaID: UUID
    /// The space where the client's agent folder goes. A space that is gone falls back to the Persona's first.
    public var spaceID: UUID
    /// Explicit scope from the grant sheet. Older grants keep their one Persona and all its spaces.
    public var scope: AgentGrantScope?
    public var level: AgentAccessLevel
    public var scopes: AgentGrantScopes
    public var expiry: AgentGrantExpiry
    public var grantedAt: Date
    public var lastUsedAt: Date?
    /// The agent runs `arch-cli agent run` may start a day under Start Agent Tasks (`docs/hooks.md`, arch-cli agent run and rename), at least 1 and with no ceiling of Arch's own, which the grant's row in Settings ▸ Automation ▸ Other Programs changes. `ai-usage.json` keeps the day's count per grant.
    public var runsPerDay: Int

    /// A new grant's runs a day.
    public static let defaultRunsPerDay = 200
    public static let runsPerDayRange = 1...Int.max

    public init(id: UUID = UUID(), client: AgentClientIdentity, personaID: UUID, spaceID: UUID, level: AgentAccessLevel, scopes: AgentGrantScopes, expiry: AgentGrantExpiry, grantedAt: Date,
                scope: AgentGrantScope? = nil) {
        self.id = id
        self.client = client
        self.personaID = personaID
        self.spaceID = spaceID
        self.scope = scope
        self.level = level
        self.scopes = scopes
        self.expiry = expiry
        self.grantedAt = grantedAt
        self.lastUsedAt = nil
        self.runsPerDay = AgentGrant.defaultRunsPerDay
    }

    private enum CodingKeys: String, CodingKey {
        case id, client, personaID, spaceID, scope, level, scopes, expiry, grantedAt, lastUsedAt, runsPerDay
    }

    /// `runsPerDay` takes its default when absent, so that a grant written before it existed keeps working instead of setting the file aside.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        client = try container.decode(AgentClientIdentity.self, forKey: .client)
        personaID = try container.decode(UUID.self, forKey: .personaID)
        spaceID = try container.decode(UUID.self, forKey: .spaceID)
        scope = try container.decodeIfPresent(AgentGrantScope.self, forKey: .scope)
        level = try container.decode(AgentAccessLevel.self, forKey: .level)
        scopes = try container.decode(AgentGrantScopes.self, forKey: .scopes)
        expiry = try container.decode(AgentGrantExpiry.self, forKey: .expiry)
        grantedAt = try container.decode(Date.self, forKey: .grantedAt)
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        runsPerDay = try container.decodeIfPresent(Int.self, forKey: .runsPerDay) ?? Self.defaultRunsPerDay
    }

    /// Reports whether a time-limited grant has expired at the given date.
    public func hasExpired(at date: Date) -> Bool {
        if case .at(let end) = expiry { return end <= date }
        return false
    }
}

/// Selected IDs stay selected across launches; nil means the user explicitly chose all, including future additions.
public struct AgentGrantScope: Codable, Equatable, Sendable {
    public var personaIDs: Set<UUID>?
    public var spaceIDs: Set<UUID>?

    public init(personaIDs: Set<UUID>?, spaceIDs: Set<UUID>?) {
        self.personaIDs = personaIDs
        self.spaceIDs = spaceIDs
    }
}

@MainActor public extension AgentGrant {
    func allowedPersonas(in host: any AgentBrowserHost) -> [AgentPersonaInfo] {
        host.personas.filter { persona in
            guard let scope else { return persona.id == personaID }
            return scope.personaIDs?.contains(persona.id) ?? true
        }
    }

    func allowedSpaces(in host: any AgentBrowserHost) -> [AgentSpaceInfo] {
        allowedPersonas(in: host).flatMap { host.spaces(in: $0.id) }.filter { scope?.spaceIDs?.contains($0.id) ?? true }
    }

    func allows(persona id: UUID, space: UUID?, in host: any AgentBrowserHost) -> Bool {
        guard allowedPersonas(in: host).contains(where: { $0.id == id }) else { return false }
        guard let ids = scope?.spaceIDs else { return true }
        return space.map(ids.contains) ?? false
    }
}

/// The grant sheet's extra scopes, all off by default.
public struct AgentGrantScopes: Codable, Equatable, Sendable {
    /// `search_history`, over the history of the grant's Persona (Persona rule 6).
    public var searchHistory = false
    /// `task/start` and `agent/run`: in-app sessions and agent runs on the user's AI subscription.
    public var startTasks = false
    /// `events/subscribe` and `watch_events`: the grant's Persona's browser events through the outside view, with sites and never titles or pages (`docs/hooks.md`, Grants).
    public var watchEvents = false

    public init(searchHistory: Bool = false, startTasks: Bool = false) {
        self.searchHistory = searchHistory
        self.startTasks = startTasks
        self.watchEvents = false
    }

    public var isEmpty: Bool { !searchHistory && !startTasks && !watchEvents }

    private enum CodingKeys: String, CodingKey {
        case searchHistory, startTasks, watchEvents
    }

    /// A scope that an earlier build did not write is off, so that its grants keep working instead of setting the file aside.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        searchHistory = try container.decodeIfPresent(Bool.self, forKey: .searchHistory) ?? false
        startTasks = try container.decodeIfPresent(Bool.self, forKey: .startTasks) ?? false
        watchEvents = try container.decodeIfPresent(Bool.self, forKey: .watchEvents) ?? false
    }
}

/// Who an outside client is, from its process ancestry and signature (`AgentClientIdentifier`). Two connections share a grant when their keys are equal; the other fields describe the client.
public struct AgentClientIdentity: Codable, Equatable, Sendable {
    /// The verified identity used to share a grant across an outside client's connections.
    public enum Key: Codable, Hashable, Sendable {
        /// Code signed with a team: its signing identifier and team, which stay across updates.
        case signed(identifier: String, team: String)
        /// Any other signature, ad hoc ones included: the executable's path and code directory hash, which change with each update.
        case unsigned(path: String, codeHash: String)
        /// A process the walk took because launchd or Arch was next: also its process ID and start time, so that its grant ends with it.
        case process(path: String, codeHash: String, processID: Int32, start: AgentProcessStart)
    }

    public var key: Key
    /// The name the executable was started with, such as `claude` for a link to a file named after its version.
    public var name: String
    public var executablePath: String
    /// The app around the client or one of its ancestors, such as Terminal, or "Arch's terminal".
    public var host: String?
    /// An interpreter such as `node` is one identity for every script it runs, which the sheet says.
    public var isInterpreter: Bool
    /// The walk reached the client through a shell, `env`, `login`, or `sudo`, or took one as the client. Every program that runs in that shell can then take `arch-cli`'s place below it with `exec` and use the client's access, which the sheet and Settings say.
    public var reachedThroughShell: Bool
    /// The running program behind a connection, which `agent.json` leaves out.
    var process: AgentProcess?

    private enum CodingKeys: String, CodingKey {
        case key, name, executablePath, host, isInterpreter, reachedThroughShell
    }

    public init(key: Key, name: String, executablePath: String, host: String?, isInterpreter: Bool, reachedThroughShell: Bool = false) {
        self.key = key
        self.name = name
        self.executablePath = executablePath
        self.host = host
        self.isInterpreter = isInterpreter
        self.reachedThroughShell = reachedThroughShell
    }

    /// A field that an earlier build lacks takes its default.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(Key.self, forKey: .key)
        name = try container.decode(String.self, forKey: .name)
        executablePath = try container.decode(String.self, forKey: .executablePath)
        host = try container.decodeIfPresent(String.self, forKey: .host)
        isInterpreter = try container.decode(Bool.self, forKey: .isInterpreter)
        reachedThroughShell = try container.decodeIfPresent(Bool.self, forKey: .reachedThroughShell) ?? false
    }

    /// What the sheet and Settings say for a client reached through a shell.
    public static let shellNote = localized("Every program that runs in its shell can use this access too.")

    /// "Claude Code in Terminal", as the sheet and Settings name the client.
    public var displayName: String {
        host.map { localized("\(shortName) in \($0)") } ?? shortName
    }

    /// The same name in what the client itself reads, which is in English.
    var englishName: String { host.map { "\(shortName) in \($0)" } ?? shortName }

    /// The agent that a verified signature names, whatever its executable is called; the identifiers and teams were read from the tools' signatures.
    var agent: AIAgentKind? {
        guard case let .signed(identifier, team) = key else { return nil }
        return AIAgentKind(signingIdentifier: identifier, team: team)
    }

    public var shortName: String {
        if let agent { return agent.title }
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !executablePath.isEmpty else { return value }
        return ((value.isEmpty ? executablePath : value) as NSString).lastPathComponent
    }

    public var shortenedPath: String { (executablePath as NSString).abbreviatingWithTildeInPath }

    /// Whether the grant ends with one process.
    public var isBoundToProcess: Bool {
        if case .process = key { return true }
        return false
    }
}

extension AIAgentKind {
    init?(signingIdentifier: String?, team: String?) {
        switch (signingIdentifier, team) {
        case ("com.anthropic.claude-code", "Q6L2SF6YDW"): self = .claudeCode
        case ("codex", "2DC432GLL2"): self = .codex
        default: return nil
        }
    }
}

/// A running process, told apart from a later one that reuses its ID.
struct AgentProcess: Hashable, Sendable {
    var id: Int32
    var start: AgentProcessStart
}

/// A process's start time as the kernel keeps it (`kp_proc.p_starttime`), which with the process ID tells a process from a later one that reused its ID.
public struct AgentProcessStart: Codable, Hashable, Sendable {
    public var seconds: Int
    public var microseconds: Int32

    public init(seconds: Int, microseconds: Int32) {
        self.seconds = seconds
        self.microseconds = microseconds
    }
}
