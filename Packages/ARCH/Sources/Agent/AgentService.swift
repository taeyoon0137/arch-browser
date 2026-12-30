// The app's agent service owns `agent.json`, activity, grants, in-app sessions, pending cards, the panel model, and the local control endpoint (docs/agents.md).
// The endpoint listens only while outside clients are allowed or an in-app session needs it. The service answers `hello` and binds a session's `arch-mcp` by its ticket.
// It asks for a grant on an outside client's first tool call, sends calls to the tool host, and starts user sessions or client sessions with Start Agent Tasks.
// A revoked, released, or expired grant loses its connections. Those events, Stop All Agents, a client's Stop or exit, and quit deny the cards they concern.
// All but quit also cancel the outside client's running calls they concern. A call that answers `approvalPending` records its entry and step when it ends.
// The service and tool host decide every call. `arch-cli` and `arch-mcp` make no access decision.
import AgentControl
import Controls
import AI
import AppKit
import Combine
import Events
import Foundation

/// Owns agent settings, grants, sessions, approvals, activity, and the local control endpoint.
@MainActor public final class AgentService: ObservableObject {
    /// How `agent.json` read at launch.
    public enum SettingsState: Equatable, Sendable {
        /// The seal is being checked; outside access stays off meanwhile.
        case reading
        case ready
        /// The seal did not match or the file did not read, so Arch renamed it `agent.json.unreadable` and started with the defaults.
        case replacedUnreadable
        /// The Keychain did not give the seal's key, for this reason. The file stays as it was; outside access stays off and no grant is used.
        case keyUnavailable(String)
    }

    @Published public private(set) var settings = AgentSettings() {
        didSet { keepAwake.isEnabled = settings.keepsMacAwake }
    }
    @Published public private(set) var state: SettingsState
    /// Grants until Arch quits, which `agent.json` never keeps.
    @Published public internal(set) var launchGrants: [AgentGrant] = []
    private var onceConnections: [UUID: UUID] = [:]
    /// Why the control socket does not listen while it should, as when another Arch uses it.
    @Published public private(set) var channelProblem: String?
    /// Why the last change to `agent.json` was not written.
    @Published public private(set) var saveProblem: String?
    /// The grants whose clients are connected now.
    @Published public private(set) var connectedGrantIDs: Set<UUID> = []
    /// In-app sessions in the order they started, until the user deletes them or Arch quits.
    @Published public internal(set) var sessions: [AgentSession] = []
    public let activity: AgentActivityLog
    public let acting = AgentActingState()
    /// Keep Mac Awake While Agents Work and the agents' own holds (`AgentKeepAwake.swift`).
    public let keepAwake: AgentKeepAwake
    /// Outside programs' calls that run now, by grant, which count as work for Keep Mac Awake While Agents Work and show the client as working in the agents indicator and the agent panel's list.
    @Published private var outsideWork: [UUID: Int] = [:]
    private var hookCLIs: [UUID: AgentHookCLIRun] = [:]
    /// Shell hook runs by their run's ID, whose `arch-cli` presents `ARCH_HOOK_TICKET` (`docs/hooks.md`, Shell scripts).
    private var shellHookRuns: [UUID: ShellHookRunAccess] = [:]
    /// Outside programs' event buffers and subscriptions (`docs/hooks.md`, Outside programs).
    let outsidePrograms = AgentOutsidePrograms()
    private var privatePluginEvents: BrowserEventSubscription?
    /// The hook registry, for hooks that outside programs propose; the app shell sets it once both exist.
    public weak var hookRegistrar: (any AgentHookRegistrar)? {
        didSet { grantsInForceDidChange() }
    }
    /// The settings tools' side of the app: Settings' own setters, site permissions and rules, shortcuts, and the app's keychain items (`AgentSettingsTools.swift`); the app shell sets it.
    public var settingsHost: (any AgentSettingsHost)?
    private var runObserver: AnyCancellable?
    private var runWorkObserver: AnyCancellable?
    /// The agent runner, made at first use.
    var runService: AgentRunner? {
        didSet {
            let browser = host
            // Agent runs, such as hooks' and outside programs' agent/run, count as work while they run.
            runWorkObserver = runService?.$isRunning.removeDuplicates().sink { [weak self] running in
                self?.keepAwake.setWorking(AgentKeepAwake.runnerOwnerID, running)
            }
            runService?.toolHost = { [weak self] in self?.toolHost() ?? AgentToolHost(host: browser) }
            runService?.didCall = { [weak self] in self?.noteTabUse(by: $0, result: $1, handles: $2, typedAt: $3) }
            runService?.lastTyping = { [weak self] in self?.lastTyping(before: $0, handles: $1) }
            runService?.acting = acting
            runService?.hookActivityName = { [weak self] in self?.hookActivityName?($0) }
        }
    }
    public var hookActivityName: ((UUID) -> String?)?
    /// Ends a saved hook's permission and current work; the hook registry owns its persisted pause.
    public var revokeHookAccess: ((UUID) -> Void)?
    public var runs: AgentRunner {
        if let runService { return runService }
        let runner = AgentRunner(host: host, ai: .shared, activity: activity)
        runObserver = runner.$isRunning.dropFirst().removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() }
        runner.startCLI = { [weak self] binding, feature, models, turns, instructions in
            guard let self else { throw AIError.cancelled }
            return try self.startHookCLI(binding, feature: feature, models: models, turns: turns, instructions: instructions)
        }
        runner.finishCLI = { [weak self] in self?.finishHookCLI($0) }
        runService = runner
        return runner
    }
    public let host: any AgentBrowserHost
    /// The cards that wait for the user, and the agent panel that shows them with each client's steps.
    public let approvals = AgentApprovals()
    public let panel: AgentPanelModel
    /// Arch's version, which `hello`'s answer names.
    public let version: String

    /// The grants in force: those `agent.json` keeps, then those until quit.
    public var grants: [AgentGrant] { settings.grants + launchGrants }

    /// Connected programs in the same order as their grants, shown in the sidebar and the agents menu.
    public var connectedGrants: [AgentGrant] { grants.filter { connectedGrantIDs.contains($0.id) } }

    /// The browser, identity, AI, and endpoint operations supplied to the service; tests replace them.
    struct Dependencies {
        var location: AgentSocketLocation?
        var keys: any AgentSealKeyStore
        var peerChecks: AgentEndpoint.PeerChecks
        /// The client of a connection, from its peer's process ID; runs off the main thread.
        var identify: @Sendable (pid_t) throws -> AgentClientIdentity
        /// A process's start time while it runs, for grants bound to a process.
        var processStart: (pid_t) -> AgentProcessStart?
        var prompt: any AgentGrantPrompting
        var authenticator: any AgentAuthenticating
        var now: () -> Date
        /// A process's parent and start time, for the tickets' ancestry check.
        var processRecord: @Sendable (pid_t) -> AgentProcessRecord?
        /// Starts a session's runner on the user's CLI: `AIService.startAgentSession(_:)` in the app.
        var startRunner: @MainActor (AIAgentSessionRequest) throws -> any AgentCommandLineRunning
        var sessionRoute: @MainActor (AIModelRef?) throws -> AIAgentSessionRoute
        var apiClient: any AIClient
        /// Writes a session's title from its task; nil keeps the title cut from the task.
        var titleClient: (any AIClient)? = nil
        /// Whether the composer's task suggestions, an AI feature that runs on its own rather than a step the user asked for, may send a page's title and address: the sites AI may read.
        var suggestsTasks: @MainActor (URL) -> Bool = { _ in true }
        /// The bundled `arch-mcp` that each session's CLI starts.
        var mcpExecutable: URL
        /// Where a session's CLI works: `$TMPDIR/Arch-Agent-<session UUID>/` in the app.
        var sessionFolder: (UUID) -> URL
        /// The models that can run a session, in the `agent` route's order first, and a provider's tool name for errors, such as "Claude Code".
        var agentModels: @MainActor () -> [AIModelRef]
        var subscriptionToolName: @MainActor (AIProviderID) -> String?
        var providerMessage: @MainActor (AIError) -> String = { $0.localizedDescription }
        /// How long a call waits for the user before it answers `approvalPending`; nil follows Settings ▸ AI ▸ Agent Tasks, and tests shorten it.
        var answerWait: TimeInterval?
        /// Called when a card opens, for the notification without content while Arch is in the background.
        var attention: (UUID) -> Void = AgentAttention.notify
        var withdrawAttention: (UUID) -> Void = AgentAttention.withdraw
        /// Plays the sound effect for a session's or client's moment (`AgentSounds`) in the app; tests stay silent. It has no default, so that no test plays a real sound.
        var sound: @MainActor (AgentSoundMoment, UUID) -> Void
        /// The power assertion that keeps the Mac awake: the system's in the app, none elsewhere, so that a test never holds one.
        var powerAssertions = AgentPowerAssertions.none
    }

    static let settingsFileName = "agent.json"
    static let activityFileName = "agent-activity.json"

    let dependencies: Dependencies
    private let file: AgentSettingsFile
    private var endpoint: AgentEndpoint?
    private var connections: [UUID: ClientConnection] = [:]
    private struct PendingInput {
        let origin: String
        let kind: AgentInputKind
        let value: String
        let deadline: ContinuousClock.Instant
    }
    private var pendingInputs: [String: PendingInput] = [:]
    /// The Persona that `agent.json` names while its seal cannot be checked, which stays agent-only: an unverified ID only restricts a Persona, never widens one.
    private var unverifiedAgentsPersonaID: UUID?
    /// The grant sheet each client waits on, so that its calls share one sheet.
    private var questions: [AgentClientIdentity.Key: Task<AgentGrant?, Never>] = [:]
    /// The last grant question asked or queued: Arch shows one grant sheet at a time, and a program that asks meanwhile waits in line for its own sheet instead of being refused.
    private var lastQuestion: Task<Void, Never>?
    /// The connections whose calls wait on each program's grant sheet.
    private var questionWaiters: [AgentClientIdentity.Key: Set<UUID>] = [:]
    /// What the tool host keeps for each grant in force since its first call this launch.
    private var states: [UUID: AgentGrantState] = [:]
    @Published var pluginAccesses: [UUID: AgentPluginAccess] = [:]
    @Published var launchPluginGrants: [AgentPluginGrant] = []
    @Published public internal(set) var pluginGrantProblem: String?
    var pluginGrantChanges: [AgentPluginGrantKey: UUID] = [:]
    var oncePluginAccesses: [UUID: UUID] = [:]
    private var usedThisLaunch: Set<UUID> = []
    private var expiryTimer: Timer?
    /// The write that Settings' agent runs a day waits to make.
    private var runsPerDaySave: Task<Void, Never>?
    /// How long a session's call waits while the user holds the session, and how long its cards stay open: Settings' in-app approval window.
    var sessionTakeOverWait: Duration { AIClock.duration(seconds: Double(settings.inAppApprovalMinutes) * 60) }
    var sessionQuestionWindow: TimeInterval { TimeInterval(settings.inAppApprovalMinutes) * 60 }
    /// How long an outside client's card and the grant and hook sheets stay open: Settings' outside approval window.
    public var outsideApprovalWindow: TimeInterval { TimeInterval(settings.outsideApprovalMinutes * 60) }
    /// Republish each session's turn starting and ending, which the bottom bar's indicator reads, and its waiting for the user starting and ending, which the bar's space symbols read.
    private var sessionObservers: [UUID: AnyCancellable] = [:]
    private var restartingSessions: Set<UUID> = []

    /// Set while an in-app session on a CLI lives, which then keeps the channel listening with outside access off.
    var sessionsNeedChannel = false {
        didSet { if sessionsNeedChannel != oldValue { updateListening() } }
    }

    /// The service for the app: its files in `directory`, the socket where `AgentSocketLocation` puts it, the seal key in the Keychain, and the peer checks against the bundled `arch-cli`, whose hash it reads now.
    public convenience init(directory: URL, host: any AgentBrowserHost, version: String) {
        // Folders a session of an earlier run left, as after a crash, go before any session starts.
        AIAgentSession.removeLeftoverFolders()
        let toolHash = try? AgentCodeIdentity.uniqueHash(ofFileAt: AgentBundleLayout(bundleURL: Bundle.main.bundleURL).cliExecutableURL)
        let identifier = AgentClientIdentifier(archProcessID: getpid(), toolHash: toolHash, passedOverPaths: AgentClientIdentifier.systemPassedOverPaths())
        let check = AgentPeerCheck(expectedHash: toolHash)
        var dependencies = Dependencies(
            location: AgentSocketLocation.current(),
            keys: AgentKeychainSealKey(),
            peerChecks: AgentEndpoint.PeerChecks(read: { try AgentPeer.read(socket: $0) }, verify: { try check.verify($0) }),
            identify: { try identifier.identify(peer: $0) },
            processStart: { AgentSystemProcessInspector().record(of: $0)?.start },
            prompt: AgentGrantSheetPresenter(host: host),
            authenticator: AgentDeviceOwnerAuthentication(),
            now: Date.init,
            processRecord: { AgentSystemProcessInspector().record(of: $0) },
            startRunner: { try AIService.shared.startAgentSession($0) },
            sessionRoute: AIService.shared.agentSessionRoute(for:),
            apiClient: AIService.shared,
            titleClient: AIService.shared,
            suggestsTasks: { AIService.shared.settings.allowsAI(on: $0) },
            mcpExecutable: AgentBundleLayout(bundleURL: Bundle.main.bundleURL).mcpExecutableURL,
            sessionFolder: AIAgentSession.folder(for:),
            agentModels: { AIService.shared.agentSessionModels() },
            subscriptionToolName: { id in AIService.shared.settings.providers.first { $0.id == id }.flatMap { $0.commandLineAgent?.title } },
            providerMessage: { AIService.shared.settings.message(for: $0) },
            sound: AgentSounds.play)
        dependencies.powerAssertions = .system
        self.init(directory: directory, host: host, version: version, dependencies: dependencies)
        AIService.shared.register(.agent)
        AIService.shared.register(.agentRun)
        AgentAttention.sender = { [weak self] in self?.notificationSender(for: $0) }
        AgentAttention.replyTarget = { [weak self] in self?.notificationReplyTarget(for: $0, ended: $1) }
    }

    /// Where a reply typed in an in-app session's notice goes: after a task ended, the session's next message; while it waits, the `ask_user` card it waits on, and only while every card it waits on is a question, since an approval takes only a real click. A private window's session offers no Reply: its tasks keep nothing outside the window, and a reply's text would pass through the system's notification service. An outside client's notice offers none either.
    func notificationReplyTarget(for ownerID: UUID, ended: Bool) -> AgentAttention.ReplyTarget? {
        guard let session = session(withID: ownerID), !session.isPrivate, !session.hasEnded else { return nil }
        if ended { return .message }
        let cards = approvals.pending.filter { $0.ownerID == ownerID }
        guard let first = cards.first, cards.allSatisfy({ if case .question = $0.kind { return true } else { return false } }) else { return nil }
        return .question(first.id)
    }

    /// Takes a reply typed in a session's notice as the user's own words, which follow the session's mode as a message from the panel does: it answers the `ask_user` card the notice named while that card still waits, or goes to the session as its next message. A reply that cannot go, as to a question answered meanwhile or a session that refuses the message, waits in the conversation's message field; says whether it went, so that the caller then shows the conversation.
    @discardableResult
    public func takeNotificationReply(_ reply: AgentAttention.Reply) async -> Bool {
        guard let session = session(withID: reply.ownerID), !session.isPrivate, !session.hasEnded else { return false }
        switch reply.target {
        case .question(let id):
            if let card = approvals.pending.first(where: { $0.id == id }), card.ownerID == reply.ownerID, case .question = card.kind,
               await approvals.answer(id, with: .answer(reply.text)) {
                return true
            }
        case .message:
            if (try? session.send(reply.text)) != nil { return true }
        }
        let draft = session.messageDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        session.messageDraft = draft.isEmpty ? reply.text : draft + "\n" + reply.text
        return false
    }

    /// The sender a session's notices name: its model's provider, by the provider's name, with the icon of the provider's own app where it is installed, else the provider's mark in its own colors, as its picture. Nil for an outside client, for a private window's session, whose notice donates no message to the system, for the automatic route, and for a provider without a mark of its own.
    func notificationSender(for ownerID: UUID) -> SenderNotification.Sender? {
        guard let session = session(withID: ownerID), !session.isPrivate, let id = (session.model ?? session.requestedModel)?.provider,
              let provider = AIService.shared.settings.providers.first(where: { $0.id == id }),
              let mark = AgentModelPresentation.logo(for: AgentModelPresentation.providerBrand(for: provider)) else { return nil }
        let brand = AgentModelPresentation.providerBrand(for: provider)
        let picture = AgentModelPresentation.installedAppIcon(for: brand).map(SenderNotification.picture(ofAppIcon:))
            ?? AgentModelPresentation.artwork(for: brand).map(SenderNotification.picture(ofArtwork:))
            ?? SenderNotification.picture(ofMark: mark)
        return SenderNotification.Sender(id: "arch.provider.\(id)", name: provider.name, picture: picture)
    }

    init(directory: URL, host: any AgentBrowserHost, version: String, dependencies: Dependencies) {
        dataDirectory = directory
        archive = AgentSessionArchive(folder: directory.appendingPathComponent("Agent/Sessions", isDirectory: true))
        savedSessions = archive.load()
        pingStore = AgentPingStore(fileURL: directory.appendingPathComponent("Agent/Pings.json"))
        self.host = host
        self.version = version
        self.dependencies = dependencies
        panel = AgentPanelModel(approvals: approvals)
        keepAwake = AgentKeepAwake(assertions: dependencies.powerAssertions, now: dependencies.now)
        // The default holds until agent.json is read: on, unless the user turned it off.
        keepAwake.isEnabled = AgentSettings().keepsMacAwake
        file = AgentSettingsFile(fileURL: directory.appendingPathComponent(Self.settingsFileName), keys: dependencies.keys)
        activity = AgentActivityLog(fileURL: directory.appendingPathComponent(Self.activityFileName), now: dependencies.now)
        // Until the seal is checked, the Persona the file names stays agent-only, before any of its profiles starts.
        unverifiedAgentsPersonaID = file.unverifiedAgentsPersonaID()
        state = FileManager.default.fileExists(atPath: file.fileURL.path) ? .reading : .ready
        applyAgentOnlyPersona()
        configurePluginApprovals()
        configureAlwaysAllowCards()
        host.personasDidChange = { [weak self] in self?.personasDidChange() }
        host.userDocumentDidEnd = { [weak self] tabID, documentID in
            guard let self else { return }
            self.acting.clear(tabID: tabID)
            for card in self.approvals.pending where card.tabID == tabID && card.documentID == documentID {
                self.approvals.withdraw(card.id)
            }
            for session in self.sessions where session.handles.sharedTabIDs.contains(tabID) {
                session.objectWillChange.send()
            }
        }
        host.userTabAddressDidChange = { [weak self] tabID in
            guard let self else { return }
            for session in self.sessions where session.origin == .app && !session.hasEnded && session.handles.sharedTabIDs.contains(tabID) {
                session.objectWillChange.send()
            }
        }
        host.agentTabDidReport = { [weak self] owner, tab, report in self?.agentTab(tab, of: owner, didReport: report) }
        host.agentTabMayLoad = { [weak self] owner, tab, url, kind in self?.agentTab(tab, of: owner, mayLoad: url, kind: kind) ?? false }
        host.agentTabMayDownload = { [weak self] owner, tab, url in
            guard let self, self.pluginTabIsInScope(tab, ownerID: owner) else { return false }
            if let client = self.toolClient(of: owner, tabID: tab), AgentPolicy.decide(.download, client: client.kind, mode: client.level) == .allow { return true }
            return self.toolHost().tab(tab, mayDownload: url, state: self.toolState(of: owner, tabID: tab))
        }
        host.agentTabDecides = { [weak self] owner, tab, step in
            guard let self, let client = self.toolClient(of: owner, tabID: tab) else { return AgentPolicy.decide(step, client: .outside, mode: .readOnly) }
            return AgentPolicy.decide(step, client: client.kind, mode: client.level)
        }
        host.agentTabChoosesFiles = { [weak self] owner, tab, chooser in
            guard let self else { return chooser.deny() }
            self.agentTab(tab, of: owner, choosesFiles: chooser)
        }
        approvals.authenticator = dependencies.authenticator
        // Touch ID on an outside client's card follows the user's setting and its grant: none while Ask for Touch ID When Allowing Programs is off, and none for a grant, or a session it started, in Always Allow.
        approvals.skipsAuthentication = { [weak self] ownerID in
            guard let self else { return false }
            guard self.settings.grantsAskForTouchID else { return true }
            return (self.session(withID: ownerID)?.mode ?? self.grants.first { $0.id == ownerID }?.level) == .alwaysAllow
        }
        approvals.tab = { [host] id in host.tabs(withIDs: [id]).first }
        approvals.didAdd = { [weak self] approval in self?.cardDidOpen(approval) }
        approvals.didEnd = { [weak self] ownerID in
            // A session waits for the user while one of its cards waits, also a card a page in its agent tab opened.
            self?.session(withID: ownerID)?.setWaitingForAnswer(false)
            self?.dependencies.withdrawAttention(ownerID)
        }
        panel.showTab = { [weak host] in host?.showTab($0) }
        panel.tab = { [weak host] in host?.tabs(withIDs: [$0]).first }
        panel.stop = { [weak self] in self?.stopClient($0) }
        host.agentPanel = panel
        expiryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.expireGrants()
                self?.closeUnusedAgentTabs()
            }
        }
        if state == .reading {
            Task { await readSettings() }
        }
        loadPings()
    }

    // MARK: Settings

    /// The Agents Persona that `agent.json` in `directory` names, read without the key. The app hands it to the browser session when it creates it, so that the Persona is agent-only before any of its profiles starts, as one a restored favorite's tab starts; the service then keeps the session's choice in line with the checked seal. An unverified ID only restricts a Persona, never widens one.
    public static func recordedAgentsPersonaID(in directory: URL) -> UUID? {
        AgentSettingsFile.unverifiedAgentsPersonaID(at: directory.appendingPathComponent(settingsFileName))
    }

    /// Whether outside clients may connect now: Allow Outside Clients is on in settings whose seal matched.
    var acceptsOutsideClients: Bool {
        switch state {
        case .ready, .replacedUnreadable: return settings.allowsOutsideClients
        case .reading, .keyUnavailable: return false
        }
    }

    /// Whether Settings can change outside access and grants now.
    public var canChangeSettings: Bool {
        state == .ready || state == .replacedUnreadable
    }

    /// The highest mode a new session starts in: Settings' mode, or Read Only while the seal is not checked, since the defaults then stand in for the user's choice and must not raise it.
    public var newSessionMode: AgentAccessLevel {
        canChangeSettings ? settings.newSessionMode : .readOnly
    }

    /// A saved, available model for a new task; nil leaves the existing route in charge.
    public var newSessionModel: AIModelRef? {
        guard canChangeSettings, let model = settings.newSessionModel, agentModels().contains(model) else { return nil }
        return model
    }

    public var newSessionEffort: String? { canChangeSettings ? settings.newSessionEffort : nil }

    /// Whether a session's end keeps Codex's copy of its thread: Keep Codex's Copy of Agent Conversations, and always while the seal is not checked, since the setting is not known then and a deleted thread does not come back.
    public var keepsCodexCopy: Bool {
        settings.keepsCodexCopy || !canChangeSettings
    }

    /// Whether this session's end keeps Codex's copy of its thread: never for a private window's session, of which Arch keeps nothing.
    func keepsCodexCopy(of session: AgentSession) -> Bool {
        !session.isPrivate && keepsCodexCopy
    }

    /// Reads sealed agent settings and keeps outside access off when the file or its key cannot be trusted.
    private func readSettings() async {
        switch await file.read() {
        case .none:
            state = .ready
            unverifiedAgentsPersonaID = nil
        case .verified(let read):
            settings = read
            state = .ready
            unverifiedAgentsPersonaID = nil
            dropEndedGrants()
        case .replaced:
            settings = AgentSettings()
            state = .replacedUnreadable
            unverifiedAgentsPersonaID = nil
        case .keyUnavailable(let reason, let personaID):
            settings = AgentSettings()
            state = .keyUnavailable(reason)
            unverifiedAgentsPersonaID = personaID
        }
        applyAgentOnlyPersona()
        updateListening()
        grantsInForceDidChange()
    }

    /// Settings' Try Again after the Keychain did not give the key.
    public func retryReadingSettings() {
        guard case .keyUnavailable = state else { return }
        state = .reading
        Task { await readSettings() }
    }

    /// Settings' Allow Outside Clients. Writing needs the seal key, which the Keychain may first ask the user for; turning access off closes outside clients' connections and keeps their grants.
    public func setAllowsOutsideClients(_ isOn: Bool) async throws {
        guard canChangeSettings else { throw SealedSettingsFileError.noKey }
        try await file.prepareKey()
        var changed = settings
        changed.allowsOutsideClients = isOn
        let record = try file.write(changed)
        settings = changed
        saveProblem = nil
        watch(record)
        updateListening()
    }

    /// Writes changed settings after obtaining the seal key when needed.
    private func save() {
        guard canChangeSettings else { return }
        if file.hasKey { return write() }
        Task {
            do {
                try await file.prepareKey()
                write()
            } catch {
                saveProblem = error.localizedDescription
            }
        }
    }

    /// Saves a reviewed plugin grant before enabling it; its caller checks whether it was revoked during authentication.
    func persistPluginGrant(_ grant: AgentPluginGrant, revision: UUID) async throws -> Bool {
        guard canChangeSettings else { throw SealedSettingsFileError.noKey }
        try await file.prepareKey()
        guard pluginGrantChanges[grant.key] == revision else { return false }
        var changed = settings
        changed.configuredPluginGrants.insert(grant.key)
        changed.pluginGrants.removeAll { $0.key == grant.key }
        if grant.isPersistent { changed.pluginGrants.append(grant) }
        let record = try file.write(changed)
        settings = changed
        saveProblem = nil
        watch(record)
        return true
    }

    /// The denial marker is retained when the authority ends, so a later instance cannot renew it by calling a tool.
    func persistPluginRevocation(_ key: AgentPluginGrantKey) {
        settings.configuredPluginGrants.insert(key)
        settings.pluginGrants.removeAll { $0.key == key }
        save()
    }

    /// Seals and writes agent settings, then updates the file watch or save error.
    private func write() {
        do {
            let record = try file.write(settings)
            saveProblem = nil
            watch(record)
        } catch {
            saveProblem = error.localizedDescription
        }
    }

    /// Says so when the Keychain did not record a write's generation, which leaves the file before it opening until a later write's record.
    private func watch(_ record: Task<Void, any Error>) {
        Task {
            do {
                try await record.value
            } catch {
                saveProblem = localized("The Keychain did not record this change, so an earlier copy of agent.json would still open: \(error.localizedDescription)")
            }
        }
    }

    /// The Persona whose profiles get no remembered answers: the recorded Agents Persona, or while the seal cannot be checked, the one the file names. The session never makes the default Persona agent-only, since its profile follows the answers from launch.
    private var agentOnlyPersonaID: UUID? {
        settings.agentsPersonaID ?? unverifiedAgentsPersonaID
    }

    /// Applies the saved Agents Persona restriction to the browser host.
    private func applyAgentOnlyPersona() {
        host.setAgentOnlyPersona(agentOnlyPersonaID)
    }

    // MARK: Listening

    /// Listens while outside clients may connect or a session needs the channel, and otherwise removes the socket, so that clients report that agent access is off.
    func updateListening() {
        // A grant sheet open when outside access goes off closes without a decline.
        if !acceptsOutsideClients {
            pendingInputs.removeAll()
            dependencies.prompt.cancelAll()
            endClientSessions(of: nil, because: "Outside access was turned off in Arch.")
        }
        let isNeeded = acceptsOutsideClients || sessionsNeedChannel || !hookCLIs.isEmpty || !shellHookRuns.isEmpty
        if isNeeded, endpoint == nil {
            guard let location = dependencies.location else {
                channelProblem = localized("The home folder's path is too long for the agent socket, and so is the temporary folder's.")
                return
            }
            let endpoint = AgentEndpoint(location: location, checks: dependencies.peerChecks)
            endpoint.delegate = self
            do {
                try endpoint.start()
                self.endpoint = endpoint
                channelProblem = nil
            } catch {
                channelProblem = (error as? AgentEndpointError)?.message ?? "\(error)"
            }
        } else if !isNeeded, let endpoint {
            // The endpoint reports no close once it stops, so its connections' calls and cards end here.
            for (id, connection) in connections {
                dropConnection(id, because: connection.identity == nil ? Self.clientLeft : "Outside access was turned off in Arch.")
            }
            endpoint.stop()
            self.endpoint = nil
            updateConnectedGrants()
        } else if isNeeded, !acceptsOutsideClients {
            // Outside access went off while a session keeps the channel: only the sessions' own connections stay.
            for connection in connections.values where connection.sessionID == nil { endpoint?.close(connection.id) }
        }
    }

    private static let clientLeft = "The client left before the user answered."

    /// Ends a closed connection's calls and cards and forgets it.
    private func dropConnection(_ id: UUID, because reason: String) {
        outsidePrograms.connectionDidClose(id)
        for state in states.values { state.cancelCalls(onConnection: id) }
        approvals.end(connection: id, because: reason)
        let dropped = connections.removeValue(forKey: id)
        dropped?.cancelCalls()
        // An outside client's HTTP sign-ins last while it stays connected: its session ends with its last connection.
        if let dropped, dropped.sessionID == nil, let key = dropped.identity?.key, !connections.values.contains(where: { $0.sessionID == nil && $0.identity?.key == key }) {
            for grant in grants where grant.client.key == key { host.endSignIns(of: grant.id) }
        }
        // A grant sheet closes once no connection that waits on it remains to receive the answer.
        for (key, waiting) in questionWaiters where waiting.contains(id) {
            questionWaiters[key]?.remove(id)
            if questionWaiters[key]?.isEmpty == true { questions.removeValue(forKey: key)?.cancel() }
        }
        for grant in launchGrants where onceConnections[grant.id] == id {
            end(grant, as: .expired, telling: "This one-time connection ended.", except: id)
        }
    }

    /// Ends the sessions an outside client started, those of one grant or all of them, with their connections: a session never outlives the access that started it.
    private func endClientSessions(of grantID: UUID?, because reason: String) {
        for session in sessions where session.isFromOutsideClient && !session.hasEnded && (grantID == nil || session.grantID == grantID) {
            for connection in connections.values where connection.sessionID == session.id { endpoint?.close(connection.id) }
            guard session.endAccess(because: reason) else { continue }
            Task {
                await session.finishEnding(keepingThread: keepsCodexCopy)
                updateSessionsChannel()
            }
        }
    }

    /// Settings' Try Again after the socket could not listen.
    public func retryChannel() {
        guard endpoint == nil else { return }
        updateListening()
    }

    /// At quit: closes the grant sheets as Don't Allow, writes the grants' last-use dates, and removes the socket. Grants exist only once the key is in, so a launch without one writes nothing, and no write waits for the Keychain past quit. The Keychain may not record this last write's generation before Arch exits; the file before it then still opens, and it differs only in those dates, since every other change writes at once.
    public func stop() {
        pendingInputs.removeAll()
        for id in Array(pluginAccesses.keys) { endPluginAccess(id) }
        for state in states.values { state.cancelCalls() }
        for connection in connections.values { connection.cancelCalls() }
        acting.clear()
        keepAwake.endAll()
        expiryTimer?.invalidate()
        stopPingTimer()
        runsPerDaySave?.cancel()
        dependencies.prompt.cancelAll()
        runService?.cancelAll()
        for binding in hookCLIs.values {
            binding.finish()
            binding.runner?.endProcesses()
        }
        for session in sessions where !session.isCleanedUp { session.endProcessesAtQuit() }
        for images in privateDropImages.values { images.forEach { $0.remove() } }
        privateDropImages.removeAll()
        approvals.end(because: "Arch quit.")
        if canChangeSettings, file.hasKey, !settings.grants.isEmpty { write() }
        activity.saveNow()
        endpoint?.stop()
        endpoint = nil
        connections = [:]
    }

    /// Closes the grant sheets as Don't Allow, so that AppKit can quit.
    public func cancelQuestions() {
        dependencies.prompt.cancelAll()
    }

    // MARK: Grants

    /// The grant in force for a client: same identity, not expired, bound to no process that has ended, and its Persona still there, so that a grant ends at once rather than at the next expiry check.
    func grant(for identity: AgentClientIdentity, connectionID: UUID? = nil) -> AgentGrant? {
        let isInForce = grantsInForce()
        return grants.first { $0.client.key == identity.key && isInForce($0) && ($0.expiry != .once || onceConnections[$0.id] == connectionID) }
    }

    /// Whether a grant is in force now, as `grant(for:)` reads it, for the grants that events and hooks reach between expiry checks.
    func grantsInForce() -> (AgentGrant) -> Bool {
        let now = dependencies.now()
        return { [unowned self] grant in
            !grant.hasExpired(at: now) && !hasProcessEnded(grant) && !grant.allowedSpaces(in: host).isEmpty
                && (grant.expiry != .once || onceConnections[grant.id].flatMap { connections[$0] } != nil)
        }
    }

    /// Settings' Revoke.
    public func revoke(_ grantID: UUID) {
        guard let grant = grants.first(where: { $0.id == grantID }) else { return }
        end(grant, as: .revoked, telling: "The user revoked this client's access in Arch.")
    }

    /// Settings' Revoke All.
    public func revokeAll() {
        for grant in grants { end(grant, as: .revoked, telling: "The user revoked this client's access in Arch.") }
    }

    /// Settings' agent runs a day for a grant with Start Agent Tasks, at least 1. The sealed file is written once the number has not changed for a second, so that stepping writes it once; quit writes what is still waiting.
    public func setRunsPerDay(_ runs: Int, for grantID: UUID) {
        let runs = min(max(runs, AgentGrant.runsPerDayRange.lowerBound), AgentGrant.runsPerDayRange.upperBound)
        if let index = settings.grants.firstIndex(where: { $0.id == grantID }) {
            settings.grants[index].runsPerDay = runs
            runsPerDaySave?.cancel()
            runsPerDaySave = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.save()
            }
        } else if let index = launchGrants.firstIndex(where: { $0.id == grantID }) {
            launchGrants[index].runsPerDay = runs
        }
    }

    /// Settings' Access and extra scopes on a grant's row: the user changes a program's level and its Search History, Start Agent Tasks, and Watch Browser Events without revoking it. The client's next call works at the new level, its connections get `tools/changed`, and turning Watch Browser Events off ends its event subscriptions.
    /// Settings' Personas and Spaces on a grant's row: the user changes which Personas and spaces a program reaches, All included (nil), without revoking it. It applies at once, after Touch ID or the login password only while Ask for Touch ID When Allowing Programs is on. A selection that leaves no space changes nothing. The grant's destination moves to the first allowed space when its own is no longer in the scope; tabs, watches, and events outside the new scope stop reaching the client at their next check. Says whether the scope changed.
    @discardableResult
    /// The grant tools pass `authenticating: false`: the session's mode decides their change, as it does for the hook tools (docs/agents.md, Tools ▸ Settings).
    public func setScope(personaIDs: Set<UUID>?, spaceIDs: Set<UUID>?, for grantID: UUID, authenticating: Bool = true) async -> Bool {
        guard canChangeSettings, let old = grants.first(where: { $0.id == grantID }) else { return false }
        let personas = Set(host.personas.map(\.id))
        if let personaIDs, personaIDs.isEmpty || !personaIDs.isSubset(of: personas) { return false }
        if let spaceIDs, spaceIDs.isEmpty { return false }
        var changed = old
        changed.scope = AgentGrantScope(personaIDs: personaIDs, spaceIDs: spaceIDs)
        guard !changed.allowedSpaces(in: host).isEmpty, changed.scope != old.scope else { return false }
        let asksForTouchID = authenticating && settings.grantsAskForTouchID
        if asksForTouchID {
            guard await dependencies.authenticator.authenticate(reason: localized("change where \u{201C}\(old.client.displayName)\u{201D} can browse")) else { return false }
        }
        // The grant may have ended or changed while Touch ID asked.
        guard canChangeSettings, !Task.isCancelled,
              let current = grants.first(where: { $0.id == grantID && $0.scope == old.scope }),
              personaIDs?.isSubset(of: Set(host.personas.map(\.id))) ?? true else { return false }
        let requestedScope = changed.scope
        changed = current
        changed.scope = requestedScope
        let allowed = changed.allowedSpaces(in: host)
        guard !allowed.isEmpty else { return false }
        if !allowed.contains(where: { $0.id == changed.spaceID }), let first = allowed.first,
           let persona = changed.allowedPersonas(in: host).first(where: { host.spaces(in: $0.id).contains { $0.id == first.id } }) {
            changed.spaceID = first.id
            changed.personaID = persona.id
        }
        if let index = settings.grants.firstIndex(where: { $0.id == grantID }) {
            settings.grants[index] = changed
            save()
        } else if let index = launchGrants.firstIndex(where: { $0.id == grantID }) {
            launchGrants[index] = changed
        } else {
            return false
        }
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .granted, grantID: grantID, clientName: old.client.displayName, personaID: changed.personaID,
                                           decision: asksForTouchID ? .approvedWithTouchID : .approved))
        describeInPanel(changed)
        toolsDidChange(for: old.client.key)
        grantsInForceDidChange()
        objectWillChange.send()
        return true
    }

    public func setAccess(_ level: AgentAccessLevel, scopes: AgentGrantScopes, for grantID: UUID) {
        guard canChangeSettings else { return }
        let old: AgentGrant
        if let index = settings.grants.firstIndex(where: { $0.id == grantID }) {
            old = settings.grants[index]
            guard old.level != level || old.scopes != scopes else { return }
            settings.grants[index].level = level
            settings.grants[index].scopes = scopes
            save()
        } else if let index = launchGrants.firstIndex(where: { $0.id == grantID }) {
            old = launchGrants[index]
            guard old.level != level || old.scopes != scopes else { return }
            launchGrants[index].level = level
            launchGrants[index].scopes = scopes
        } else {
            return
        }
        if old.scopes.watchEvents, !scopes.watchEvents { outsidePrograms.grantDidEnd(grantID) }
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .granted, grantID: grantID, clientName: old.client.displayName, personaID: old.personaID, decision: .approved))
        if let grant = grants.first(where: { $0.id == grantID }) { describeInPanel(grant) }
        toolsDidChange(for: old.client.key)
        if old.level != level {
            // The grant's waiting cards follow its new level, as a session's follow its mode.
            cardsFollowMode(of: grantID)
            // The sessions the client started with `arch-cli task` run at most at the grant's level (`AgentTaskPlan.mode`): a lower level lowers them, which decides their waiting cards again (`modeDidChange`), and a higher one leaves each at its own mode.
            for session in sessions where session.grantID == grantID && !session.hasEnded && session.mode.rank > level.rank {
                session.setMode(level)
            }
        }
        objectWillChange.send()
    }

    /// Ends a grant: its running calls stop, the client's connections get `revoked` and close, and its handles and events go. Its agent tabs close soon after (`AgentServiceTabCleanup.swift`).
    private func end(_ grant: AgentGrant, as event: AgentActivityEntry.Event, telling message: String, except connectionID: UUID? = nil) {
        let wasKept = settings.grants.contains { $0.id == grant.id }
        let onceConnection = onceConnections[grant.id]
        settings.grants.removeAll { $0.id == grant.id }
        launchGrants.removeAll { $0.id == grant.id }
        onceConnections[grant.id] = nil
        states[grant.id]?.cancelCalls()
        endWatches(of: grant.id)
        keepAwake.end(ownerID: grant.id)
        outsideWork[grant.id] = nil
        runService?.cancel(ownerID: grant.id)
        states[grant.id] = nil
        host.endSignIns(of: grant.id)
        host.endExtensionPopups(of: grant.id)
        programGrantDidEnd(grant.id)
        approvals.end(owner: grant.id, because: message)
        if wasKept { save() }
        record(event, grant: grant)
        endClientSessions(of: grant.id, because: message)
        for connection in connections.values where connection.identity?.key == grant.client.key && connection.id != connectionID && (grant.expiry != .once || connection.id == onceConnection) {
            endpoint?.send(.notification(method: AgentControlMethod.revokedNotification, params: ["message": .string(message)]), to: connection.id)
            endpoint?.close(connection.id)
        }
        updateConnectedGrants()
        endedClients[grant.id] = grant.client
    }

    /// Ends grants whose time is up and grants bound to a process that has ended.
    func expireGrants() {
        expirePluginGrants()
        let now = dependencies.now()
        for grant in grants where grant.hasExpired(at: now) || hasProcessEnded(grant) || (grant.expiry == .once && onceConnections[grant.id].flatMap { connections[$0] } == nil) {
            end(grant, as: .expired, telling: "This client's access to Arch expired.")
        }
    }

    /// Checks whether a process-bound grant's original process has ended or changed.
    private func hasProcessEnded(_ grant: AgentGrant) -> Bool {
        guard case .process(_, _, let processID, let start) = grant.client.key else { return false }
        return dependencies.processStart(processID) != start
    }

    /// Grants from `agent.json` that ended while Arch was not running, or whose Persona is gone, go without a sheet.
    private func dropEndedGrants() {
        expireGrants()
        personasDidChange()
    }

    /// A deleted Persona takes its grants with it, and a deleted Agents Persona leaves none recorded.
    private func personasDidChange() {
        // A rename changes the destination shown by an open draft or conversation.
        objectWillChange.send()
        let personas = Set(host.personas.map(\.id))
        expirePluginGrants()
        for grant in grants where grant.allowedSpaces(in: host).isEmpty {
            end(grant, as: .revoked, telling: "The Persona of this client's access was deleted.")
        }
        sessionsPlacesDidChange(personas: personas)
        if let id = settings.agentsPersonaID, !personas.contains(id) {
            settings.agentsPersonaID = nil
            save()
            applyAgentOnlyPersona()
        } else if let id = unverifiedAgentsPersonaID, !personas.contains(id) {
            unverifiedAgentsPersonaID = nil
            applyAgentOnlyPersona()
        }
    }

    /// The grant for a call from a client without one: the sheet, one at a time, with programs that ask meanwhile waiting in line for their own, then Touch ID where the user turned it on and the choice needs it. Replies the error itself when there is none.
    private func grantForCall(from connection: ClientConnection, _ identity: AgentClientIdentity, requestID: AgentRPCID, call: ConnectionCall? = nil) async -> AgentGrant? {
        if let grant = grant(for: identity, connectionID: connection.id) { return grant }
        guard acceptsOutsideClients else {
            replyError(connection, requestID, Self.noGrantError("Outside access is off. Turn on Allow Other Programs to Use Arch in Settings \u{25B8} Automation \u{25B8} Other Programs."))
            return nil
        }
        endpoint?.send(.notification(method: AgentControlMethod.progressNotification, params: ["call": requestID.json, "message": "Waiting for your answer in Arch\u{2026}"]), to: connection.id)
        let question: Task<AgentGrant?, Never>
        if let waiting = questions[identity.key] {
            question = waiting
        } else {
            // The sheet waits for the one before it; a program whose connections all leave while it waits in line is never asked about.
            let previous = lastQuestion
            question = Task {
                await previous?.value
                let grant = Task.isCancelled ? nil : await self.askForGrant(identity, connectionID: connection.id)
                if !Task.isCancelled { self.questions[identity.key] = nil }
                return grant
            }
            questions[identity.key] = question
            lastQuestion = Task { _ = await question.value }
        }
        questionWaiters[identity.key, default: []].insert(connection.id)
        let answer = await question.value
        questionWaiters[identity.key]?.remove(connection.id)
        if questionWaiters[identity.key]?.isEmpty == true { questionWaiters[identity.key] = nil }
        guard let grant = answer else {
            // A call the client cancelled while it waited on the sheet was answered then.
            if call?.isCancelled != true { replyError(connection, requestID, Self.noGrantError("You did not allow \(identity.englishName) to use Arch. " + AgentHarness.ownCommandRule)) }
            return nil
        }
        guard grant.expiry != .once || onceConnections[grant.id] == connection.id else {
            replyError(connection, requestID, Self.noGrantError("This one-time grant belongs to another connection. Try again after it ends."))
            return nil
        }
        return grant
    }

    /// Shows one grant request with available Personas and spaces and returns the approved grant.
    private func askForGrant(_ identity: AgentClientIdentity, connectionID: UUID) async -> AgentGrant? {
        let agentsID = settings.agentsPersonaID.flatMap { id in host.personas.contains { $0.id == id } ? id : nil }
        let personas = host.personas.filter { $0.id != agentsID }
        var request = AgentGrantRequest(client: identity, personas: personas, agentsSpaces: agentsID.map(host.spaces(in:)) ?? [],
                                        spacesByPersona: Dictionary(personas.map { ($0.id, host.spaces(in: $0.id)) }, uniquingKeysWith: { first, _ in first }),
                                        agentsPersona: host.personas.first { $0.id == agentsID }, personaOrder: host.personas.map(\.id))
        request.asksForTouchID = settings.grantsAskForTouchID
        request.window = outsideApprovalWindow
        let answer = await dependencies.prompt.ask(request)
        // A sheet closed because the program left records no decline and asks for no Touch ID.
        guard !Task.isCancelled else { return nil }
        // A sheet that closed because outside access went off records no decline and asks for no Touch ID.
        guard acceptsOutsideClients else { return nil }
        guard let choice = answer else {
            decline(identity)
            return nil
        }
        if asksForTouchID(choice) {
            guard await dependencies.authenticator.authenticate(reason: localized("give \u{201C}\(identity.displayName)\u{201D} access to its agent tools")) else {
                decline(identity)
                return nil
            }
        }
        // Outside access, or the Persona chosen, may have gone while the sheet showed.
        guard !Task.isCancelled, acceptsOutsideClients, let waiting = questionWaiters[identity.key],
              let connectionID = waiting.contains(connectionID) ? connectionID : waiting.first,
              connections[connectionID] != nil, let grant = makeGrant(choice, for: identity, connectionID: connectionID) else { return nil }
        // The client shows as connected now, also when the only call that waited on the sheet was cancelled meanwhile.
        updateConnectedGrants()
        toolsDidChange(for: identity.key)
        return grant
    }

    /// Sends `tools/changed` to the client's connections after a grant: their list before it named every served tool, and the grant's level and scopes may leave some out.
    private func toolsDidChange(for key: AgentClientIdentity.Key) {
        for connection in connections.values where connection.stage == .ready && connection.identity?.key == key {
            endpoint?.send(.notification(method: AgentControlMethod.toolsChangedNotification, params: nil), to: connection.id)
        }
    }

    /// Whether Allow on the grant sheet asks for Touch ID or the login password: only when the user turned on Ask for Touch ID When Allowing Programs, for a choice that `AgentGrantChoice.needsAuthentication` names.
    func asksForTouchID(_ choice: AgentGrantChoice) -> Bool {
        settings.grantsAskForTouchID && choice.needsAuthentication
    }

    /// Records a declined grant. The program may ask again at once; its next sheet waits in line behind any other.
    private func decline(_ identity: AgentClientIdentity) {
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .declined, clientName: identity.displayName))
    }

    /// Creates only the scope the user approved; deleted selected IDs never widen it.
    private func makeGrant(_ choice: AgentGrantChoice, for identity: AgentClientIdentity, connectionID: UUID) -> AgentGrant? {
        let personaIDs: Set<UUID>?
        switch choice.persona {
        case .agents: personaIDs = [agentsPersona(saving: false)]
        case .existing(let id): personaIDs = [id]
        case .selected(let ids): personaIDs = ids
        case .all: personaIDs = nil
        }
        let personas = host.personas.filter { personaIDs?.contains($0.id) ?? true }
        guard let personaID = personas.first?.id,
              personaIDs == nil || Set(personas.map(\.id)) == personaIDs else { return nil }
        let available = personas.flatMap { host.spaces(in: $0.id) }
        let spaces: [AgentSpaceInfo]
        let scope: AgentGrantScope?
        switch choice.spaces {
        case .own:
            guard let own = host.makeAgentSpace(in: personaID, named: identity.shortName) else { return nil }
            spaces = [own]
            scope = AgentGrantScope(personaIDs: personaIDs, spaceIDs: [own.id])
        case .selected(let ids):
            spaces = available.filter { ids.contains($0.id) }
            guard !ids.isEmpty, Set(spaces.map(\.id)) == ids else { return nil }
            scope = AgentGrantScope(personaIDs: personaIDs, spaceIDs: ids)
        case .all:
            spaces = available
            scope = AgentGrantScope(personaIDs: personaIDs, spaceIDs: nil)
        case nil:
            spaces = available
            scope = choice.persona == .existing(personaID) || choice.persona == .agents ? nil : AgentGrantScope(personaIDs: personaIDs, spaceIDs: nil)
        }
        guard let destination = spaces.first,
              let destinationPersona = personas.first(where: { host.spaces(in: $0.id).contains(where: { $0.id == destination.id }) }) else { return nil }
        let now = dependencies.now()
        let grant = AgentGrant(client: identity, personaID: destinationPersona.id, spaceID: destination.id, level: choice.level, scopes: choice.scopes,
                               expiry: choice.duration.expiry(from: now), grantedAt: now, scope: scope)
        if choice.duration == .untilQuit || choice.duration == .once {
            launchGrants.append(grant)
            if choice.duration == .once { onceConnections[grant.id] = connectionID }
        } else {
            settings.grants.append(grant)
        }
        save()
        record(.granted, grant: grant, decision: asksForTouchID(choice) ? .approvedWithTouchID : .approved)
        grantsInForceDidChange()
        return grant
    }

    /// The Agents Persona, made with one space on first use. Recorded before its first profile starts, so that its profiles never take the remembered answers.
    private func agentsPersona(saving: Bool) -> UUID {
        if let id = settings.agentsPersonaID, host.personas.contains(where: { $0.id == id }) { return id }
        let id = host.makeAgentsPersona()
        settings.agentsPersonaID = id
        if saving { save() }
        applyAgentOnlyPersona()
        return id
    }

    private func record(_ event: AgentActivityEntry.Event, grant: AgentGrant, decision: AgentActivityEntry.Decision? = nil) {
        activity.record(AgentActivityEntry(date: dependencies.now(), event: event, grantID: grant.id, clientName: grant.client.displayName, personaID: grant.personaID, decision: decision))
    }

    /// Marks the grant used now. `agent.json` gets the date with its next write, at quit at the latest.
    private func touch(_ grant: AgentGrant) {
        let now = dependencies.now()
        if let index = settings.grants.firstIndex(where: { $0.id == grant.id }) { settings.grants[index].lastUsedAt = now }
        if let index = launchGrants.firstIndex(where: { $0.id == grant.id }) { launchGrants[index].lastUsedAt = now }
    }

    /// A client's Stop: cancels its running calls, denies its waiting cards, and disconnects it. Its grant stays.
    public func stopClient(_ grantID: UUID) {
        if pluginAccesses[grantID] != nil { stopPluginAccess(grantID); return }
        states[grantID]?.cancelCalls()
        // The user's Stop takes the client's hold on keeping the Mac awake away too.
        keepAwake.end(ownerID: grantID)
        approvals.end(owner: grantID, because: "The user stopped this client's work in Arch.")
        guard let grant = grants.first(where: { $0.id == grantID }) else { return }
        for connection in connections.values where connection.identity?.key == grant.client.key && (grant.expiry != .once || onceConnections[grant.id] == connection.id) { endpoint?.close(connection.id) }
    }

    /// The activity capsule's Stop leaves permission in place and cancels this owner's work on the tab.
    public func stopActing(ownerID: UUID, tabID: UUID) {
        runService?.cancel(ownerID: ownerID, tabID: tabID)
        if let session = session(withID: ownerID) {
            // The model's turn must stop too, or it could issue another call after its current one is cancelled.
            session.stop()
        } else if let state = pluginAccesses[ownerID]?.state ?? states[ownerID] {
            for card in state.cancelCalls(onTab: tabID) { approvals.end(card, because: "The user stopped this agent's work on the tab.") }
        }
        acting.clear(ownerID: ownerID, tabID: tabID)
    }

    /// Ends the authority named by the capsule, including calls on its other tabs.
    public func revokeActingAccess(ownerID: UUID, tabID: UUID) {
        if let hook = runService?.savedHook(for: ownerID) { revokeHookAccess?(hook) }
        runService?.cancel(ownerID: ownerID)
        if let access = pluginAccesses[ownerID] {
            revokePluginGrant(pluginID: access.record.pluginID, personaID: access.record.personaID)
        } else if let session = session(withID: ownerID) {
            if case .outsideClient(let grantID, _, _) = session.origin {
                revoke(grantID)
                return
            }
            guard session.endAccess(because: "The user revoked this session's access.") else { return }
            for connection in connections.values where connection.sessionID == ownerID { endpoint?.close(connection.id) }
            Task {
                await session.finishEnding(keepingThread: keepsCodexCopy(of: session))
                updateSessionsChannel()
            }
        } else {
            revoke(ownerID)
        }
        acting.clear(ownerID: ownerID)
    }

    /// Shows a new card in the agent panel of the front main window, with its client's name, access, and place, and notifies while Arch is in the background, once while the client's cards wait.
    private func cardDidOpen(_ approval: AgentApproval) {
        if let session = session(withID: approval.ownerID) {
            session.setWaitingForAnswer(true)
        } else {
            // An outside call's card shows on the tab or window it concerns, never in the agent panel, whose client panel only records the call's steps.
            if let grant = grants.first(where: { $0.id == approval.ownerID }) { describeInPanel(grant) }
            host.showOutsideCard(approval)
        }
        if approvals.pending.allSatisfy({ $0.ownerID != approval.ownerID || $0.id == approval.id }) {
            dependencies.attention(approval.ownerID)
            dependencies.sound(.waiting, approval.ownerID)
        }
    }

    public func pendingAttention(for ownerID: UUID) -> Bool {
        approvals.pending.contains { $0.ownerID == ownerID }
    }

    /// The panel's header for a grant: the client, its access, and its place as "Persona / Space".
    private func describeInPanel(_ grant: AgentGrant) {
        panel.describe(AgentPanelOwner(name: grant.client.displayName, access: grant.level.localizedTitle, place: place(of: grant)), for: grant.id)
    }

    /// The grant's "Persona / Space", or its Persona alone while the Persona has no space.
    public func place(of grant: AgentGrant) -> String {
        let tools = toolHost()
        let persona = tools.personaName(of: grant)
        return tools.space(of: grant).map { "\(persona) / \($0.name)" } ?? persona
    }

    /// Arch's data folder, which holds `agent.json`, `ai.json`, and the browsing data.
    let dataDirectory: URL
    /// Each in-app session's watches on tabs, their checking tasks by session and watch, and how many watches each session has set (`AgentServiceWatches.swift`).
    /// Published, so that the session panel's watch strip follows them.
    @Published var tabWatches: [UUID: [AgentTabWatch]] = [:]
    var watchTasks: [String: Task<Void, Never>] = [:]
    /// The last use of each open agent tab (`AgentServiceTabCleanup.swift`).
    var tabUses: [UUID: AgentTabUse] = [:]
    public let tabClosings = AgentTabClosings()
    /// The clients of ended grants whose agent tabs are still open, for the mark of their folders.
    var endedClients: [UUID: AgentClientIdentity] = [:]
    /// When the unused agent tabs were last looked for.
    var lastTabCheck: Date?
    var watchCounts: [UUID: Int] = [:]
    /// The conversations of the sessions the user started in Arch, kept after each turn (`AgentSessionArchive.swift`), newest first.
    let archive: AgentSessionArchive
    @Published public internal(set) var savedSessions: [AgentSavedSession] = []
    /// The sessions' scheduled pings, soonest first (`AgentServicePings.swift`): those of kept conversations in `Agent/Pings.json`, the others in memory only. Published, so that the panel sidebar's list of scheduled pings follows them.
    @Published public internal(set) var pings: [AgentPing] = []
    let pingStore: AgentPingStore
    var pingHandleCounts: [UUID: Int] = [:]
    /// The one timer that wakes at the next due ping, and the system notices that set it again: wake from sleep, a clock change, and a time zone change.
    var pingTimer: Timer?
    var pingObservers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Set by the app: stages, checks, grants, installs, and enables a plugin folder in a Persona (`AgentPluginInstall.swift`), with the installed plugin or Arch's refusal.
    public var installPlugin: ((_ folder: URL, _ personaID: UUID) async -> Result<AgentInstalledPlugin, AgentPluginRefusal>)?
    /// The composer's model-written suggestions by page address, for this launch (`AgentTaskSuggestions.swift`).
    var suggestionCache: [String: [String]] = [:]

    /// The tool host for a call on a connection, or for what agent tabs report, with the service's cards and waits.
    func toolHost(connectionID: UUID? = nil, callID: Int? = nil) -> AgentToolHost {
        var tools = AgentToolHost(host: host, now: dependencies.now)
        tools.pluginInstaller = installPlugin
        tools.hookRegistrar = hookRegistrar
        tools.settingsHost = settingsHost
        tools.grantService = self
        tools.pluginGrantor = { [weak self] choice, plugin, personaID, spaceID in
            await self?.grantInstalledPlugin(choice, plugin: plugin, personaID: personaID, spaceID: spaceID) ?? false
        }
        tools.acting = acting
        tools.keepAwake = keepAwake
        tools.approvals = approvals
        tools.answerWait = dependencies.answerWait ?? TimeInterval(settings.callAnswerSeconds)
        tools.approvalWindow = outsideApprovalWindow
        tools.handOffPlace = settings.handOffPlace
        tools.connectionID = connectionID
        tools.callID = callID
        return tools
    }

    private func updateConnectedGrants() {
        let keys = Set(connections.values.compactMap(\.identity?.key))
        connectedGrantIDs = Set(grants.filter { keys.contains($0.client.key) && ($0.expiry != .once || onceConnections[$0.id].flatMap { connections[$0] } != nil) }.map(\.id))
    }

    static func noGrantError(_ message: String) -> AgentRPCError {
        AgentRPCError(code: AgentControlErrorCode.noGrant, message: message)
    }


    // MARK: Sessions

    /// What starts an in-app session.
    public struct SessionStart {
        /// The task in the user's words, the session's first message.
        public var task: String
        public var personaID: UUID
        public var spaceID: UUID
        /// Tabs shared with the session from the start, such as the selected tab, on any site.
        public var attachedTabIDs: [UUID]
        /// When a composer showed a specific document, refuse a changed page until the user reviews or removes the chip.
        var reviewedDocument: AgentTabInfo?
        /// Documents explicitly chosen through @; every snapshot must still match at submission.
        var reviewedDocuments: [AgentTabInfo] = []
        var readerExcerpt: AgentReaderExcerpt?
        /// The tab selected in the composer's window, which the first message names when the session reaches it.
        var viewedTabID: (() -> UUID?)?
        public var mode: AgentAccessLevel
        /// The user's tabs the session reaches; nil takes Settings' range.
        public var tabRange: AgentTabRange?
        /// Nil uses the `agent` route, or the first preset model when the route has none (`AIService.startAgentSession(_:)`).
        public var model: AIModelRef?
        public var effort: String?
        /// The composer's Use the Agents Persona: the session goes to the Agents Persona's first space instead.
        public var usesAgentsPersona: Bool
        /// The private window's session a task started there runs in, whose ID `personaID` and `spaceID` then hold; nil for a Persona's space.
        public var privateSessionID: UUID?
        var origin = AgentSession.Origin.app
        /// The composer's feature request: the session's instructions carry the `arch-feature-request` skill.
        public var isFeatureRequest = false

        public init(task: String, personaID: UUID, spaceID: UUID, attachedTabIDs: [UUID], mode: AgentAccessLevel, model: AIModelRef?, effort: String?, usesAgentsPersona: Bool = false) {
            self.task = task
            self.personaID = personaID
            self.spaceID = spaceID
            self.attachedTabIDs = attachedTabIDs
            self.mode = mode
            self.model = model
            self.effort = effort
            self.usesAgentsPersona = usesAgentsPersona
        }
    }

    /// A session-start refusal shown to the user as its message.
    public struct SessionError: LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    public func session(withID id: UUID) -> AgentSession? {
        sessions.first { $0.id == id }
    }

    /// The in-app session acting in one of the user's tabs now that may act there: a tab the user shared with it for acting, or in Always Allow one its tab range reaches. Its mode decides the page's dialogs, HTTP sign-ins, and file choosers there as in its own agent tabs (P7, P9); nil when no such session acts in the tab.
    public func actingSession(onUserTab tabID: UUID) -> UUID? {
        guard let tab = host.tabs(withIDs: [tabID]).first, tab.agentOwnerID == nil else { return nil }
        let tools = toolHost()
        for actor in acting.answeringActors(on: tabID) {
            guard let session = session(withID: actor.id), !session.hasEnded else { continue }
            if tools.actsAsInItsOwnTab(tab, AgentToolClient(session: session, searchesHistory: false), state: session.toolState) { return session.id }
        }
        return nil
    }

    /// Who answers a file chooser that a page opens in one of the user's tabs (P7): the client whose click there may have opened it, while the tab shows the document it clicked in and for `AgentLimits.toolWaitSeconds` at most, or else a client acting there now, an in-app session or an outside client, which may act there by its mode or grant: a tab the user shared with it for acting, or in Always Allow one its tab range or grant reaches. Nil leaves the chooser to the user's own panel.
    public func fileChooserOwner(onUserTab tabID: UUID) -> UUID? {
        guard let tab = host.tabs(withIDs: [tabID]).first, tab.agentOwnerID == nil else { return nil }
        let tools = toolHost()
        let answers = { (ownerID: UUID) -> Bool in
            guard self.session(withID: ownerID)?.hasEnded != true, let client = self.toolClient(of: ownerID), let state = self.toolState(of: ownerID) else { return false }
            return tools.answersFileChoosers(in: tab, client, state: state)
        }
        if let clicked = acting.takeFileChooserClick(on: tabID, documentID: tab.documentID), answers(clicked) { return clicked }
        return acting.answeringActors(on: tabID).map(\.id).first(where: answers)
    }

    /// The user's tabs the session's tab range reaches, as the tool host's `sessionUserTabs` counts them for the session: its space's, its Persona's, or every Persona's. A session of a private window reaches that private session's tabs and the tabs its range names, counted from the Persona and space the user opened the window from.
    func userTabsInRange(of session: AgentSession) -> [AgentTabInfo] {
        toolHost().sessionUserTabs(AgentToolClient(session: session, searchesHistory: false))
    }

    /// The panel lists the user's eligible tabs that this app-started session's tab range reaches.
    func shareableTabs(for session: AgentSession) -> [AgentTabInfo] {
        guard canEditAttachments(of: session) else { return [] }
        return userTabsInRange(of: session).filter { tab in
            !session.handles.sharedTabIDs.contains(tab.id) && tab.canShareWithAgent
        }
    }

    func canEditAttachments(of session: AgentSession) -> Bool {
        self.session(withID: session.id) === session && session.origin == .app && !session.hasEnded
    }

    /// Recheck the choice against the live tab and document when the user picks it from the panel. A tab the user shares is shared for acting.
    @discardableResult func share(_ choice: AgentTabInfo, with session: AgentSession) -> Bool {
        guard let current = shareableTabs(for: session).first(where: { $0.showsSameDocument(as: choice) }) else { return false }
        _ = session.share(tabID: current.id, url: current.url, acting: true)
        return true
    }

    /// Removal works even after the tab closes or becomes ineligible for reading.
    func stopSharing(_ tabID: UUID, with session: AgentSession) {
        guard canEditAttachments(of: session) else { return }
        session.unshare(tabID: tabID)
    }

    /// A read source remains local to its session. Choosing it can only select the same live document. Take Over and Hand Back change nothing here: they only refuse a read in progress, so the panel keeps listing what the session read, and a result an HTTP model's conversation already holds outlives them.
    func currentReadPage(_ page: AgentReadPage, in session: AgentSession, needsPage: Bool = true) -> AgentTabInfo? {
        currentReadPages([page], in: session, needsPage: needsPage)[page.handle]
    }

    /// The pages among `pages` that `currentReadPage(_:in:needsPage:)` allows, by handle. It looks at the tabs once for all of them, since each look reads every tab.
    func currentReadPages(_ pages: [AgentReadPage], in session: AgentSession, needsPage: Bool = true) -> [String: AgentTabInfo] {
        guard canEditAttachments(of: session) else { return [:] }
        let tabs = Dictionary(host.tabs(withIDs: Set(pages.map(\.tabID))).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        lazy var inRange = Set(userTabsInRange(of: session).map(\.id))
        var current: [String: AgentTabInfo] = [:]
        for page in pages {
            guard session.handles.tabs.id(for: page.handle) == page.tabID, let tab = tabs[page.tabID], tab.documentID == page.documentID,
                  tab.url == page.url, tab.url != nil, tab.isLoaded || !needsPage, tab.agentOwnerID == page.ownerID else { continue }
            // The session's own tabs and extension popups need nothing more.
            if page.ownerID != session.id {
                // A user tab the session was given: shared, listed with list_tabs scope all, or any tab in range in Always Allow.
                let given = session.handles.sharedTabIDs.contains(tab.id) || session.handles.listedUserTabIDs.contains(tab.id) || session.mode == .alwaysAllow
                guard page.ownerID == nil, given, inRange.contains(tab.id) else { continue }
            }
            current[page.handle] = tab
        }
        return current
    }

    /// The panel pauses its session and shows a tab it can still reach. An ended or detached session cannot change the visible tab.
    func takeOver(_ session: AgentSession, showTab: (UUID) -> Void) {
        guard self.session(withID: session.id) === session, !session.hasEnded, !session.isTakenOver else { return }
        session.takeOver()
        let owned = host.agentTabs(of: session.id)
        let shared = userTabsInRange(of: session).filter { $0.agentOwnerID == nil && session.handles.sharedTabIDs.contains($0.id) }
        // The user acts in the session's tabs now, including shared tabs, where no target check of an action that ended `stale` may cancel the user's input.
        let tools = toolHost()
        for tab in owned + shared { tools.releaseInputCheck(in: tab.id) }
        let eligible = Set((owned + shared).map(\.id))
        let recent = session.items.reversed().lazy.compactMap { item -> UUID? in
            guard case .step(let step) = item.kind, step.status == .ok else { return nil }
            return step.tabID
        }
        if let tab = session.latestActiveTab, eligible.contains(tab) { showTab(tab) }
        else if let tab = recent.first(where: eligible.contains) ?? owned.first?.id ?? shared.first?.id { showTab(tab) }
    }

    /// The models that can run a session, the `agent` route's first, for the composer's menu.
    public func agentModels() -> [AIModelRef] {
        dependencies.agentModels()
    }

    /// The composer's models that a running session can move to: every model the composer offers for agents, of any tool or provider. Empty for a session that ended.
    public func models(for session: AgentSession) -> [AIModelRef] {
        guard !session.hasEnded, session.runner != nil else { return [] }
        return agentModels()
    }

    /// Changes a running session's model from its next message and keeps the choice with the conversation. A model the session's runner serves switches in place: another model of the same CLI tool, or another HTTP model for an API-key session. Any other model, or any model for a session whose runner failed, moves the conversation to a new runner at the next message (`AgentSession.changeModel(to:inPlace:)`). Throws a sentence for a model `models(for:)` does not offer.
    public func changeModel(of session: AgentSession, to ref: AIModelRef) throws {
        guard models(for: session).contains(ref) else { throw SessionError(message: localized("This session cannot use that model.")) }
        session.changeModel(to: ref, inPlace: runnerServes(ref, in: session))
        keep(session)
    }

    /// A reasoning choice applies to the next message through a runner made with that effort.
    public func changeEffort(of session: AgentSession, to effort: String?) throws {
        guard self.session(withID: session.id) === session, !session.hasEnded, session.runner != nil else {
            throw SessionError(message: localized("This session cannot change its reasoning level."))
        }
        session.changeEffort(to: effort)
        keep(session)
    }

    /// Whether the session's current runner can serve `ref` itself: a CLI runner a model of its own tool, known from the model that answered or the one it started on, and an API-key runner another HTTP model. A failed runner serves none.
    private func runnerServes(_ ref: AIModelRef, in session: AgentSession) -> Bool {
        guard let runner = session.runner else { return false }
        if case .failed = session.state { return false }
        let route = (try? dependencies.sessionRoute(ref)) ?? .commandLine
        if runner is any AgentCommandLineRunning {
            guard route == .commandLine, let provider = (session.model ?? session.runnerModel)?.provider else { return false }
            return provider == ref.provider
        }
        if case .http = route { return true }
        return false
    }

    /// Gives a session a new runner for its chosen model, in a folder of its own since the old runner removes its folder as it ends, and ends the old runner, whose Codex thread stays only under Keep Codex's Copy of Agent Conversations; true then. A runner that serves the model after all, as one on the route's default whose first reply named its tool, switches in place and stays, and the result is false.
    private func switchRunner(of session: AgentSession) throws -> Bool {
        guard let old = session.runner else { return false }
        if let ref = session.requestedModel, runnerServes(ref, in: session), session.switchInPlace(to: ref) { return false }
        // The old runner keeps its ticket when the new one cannot start, since a process it starts later presents that ticket.
        let ticket = session.ticket
        let runner: any AgentSessionRunning
        do {
            runner = try makeRunner(for: session, folderID: UUID())
        } catch {
            session.ticket = ticket
            throw error
        }
        session.replaceRunner(runner, processRecord: dependencies.processRecord)
        updateSessionsChannel()
        let keepsThread = keepsCodexCopy(of: session)
        Task { await old.end(keepingThread: keepsThread) }
        return true
    }

    /// Starts a session on the chosen model and sends its first message, which holds the task and the handles of the attached tabs. Throws a sentence when the space is gone or the Agents Persona cannot be recorded, and the runner's refusals, such as for an unavailable `/goal` command, which then stays in the composer.
    @discardableResult public func startSession(_ start: SessionStart) throws -> AgentSession {
        if start.origin == .app {
            try AgentSkillChoices.checkGoal(start.task, model: start.model)
        }
        var personaID = start.personaID
        var spaceID = start.spaceID
        var attached = start.attachedTabIDs
        if let privateID = start.privateSessionID {
            // A private window's session stands in for the Persona and the space, and has neither.
            guard host.hasPrivateSession(privateID) else { throw SessionError(message: localized("The private window was closed.")) }
            personaID = privateID
            spaceID = privateID
        } else if start.usesAgentsPersona {
            guard canChangeSettings else { throw SessionError(message: localized("Arch cannot record the Agents Persona until it reads its agent settings.")) }
            personaID = agentsPersona(saving: true)
            guard let first = host.spaces(in: personaID).first else { throw SessionError(message: localized("The Agents Persona has no space.")) }
            spaceID = first.id
            // The selected tab belongs to another Persona, so the session reads it only once the user shares it.
            attached = []
        }
        guard start.privateSessionID != nil || host.spaces(in: personaID).contains(where: { $0.id == spaceID }) else { throw SessionError(message: localized("The session's space was deleted.")) }
        // The session starts in the mode its start names: the one the user picked in the panel, or an outside client's within its grant (`AgentTaskPlan`). Settings' mode is only the panel's first choice.
        let mode = start.mode
        let tabRange = start.tabRange ?? settings.newSessionTabRange
        var scope = AgentSiteScope(searchResults: host.searchResultsAddress)
        let attachedIDs = Set(attached)
        let personaIDs = start.privateSessionID == nil && tabRange == .allPersonas ? host.personas.map(\.id) : [personaID]
        var seen: Set<UUID> = []
        let tabs = personaIDs.flatMap { host.userTabs(in: $0) }.filter { tab in
            attachedIDs.contains(tab.id) && (start.privateSessionID != nil || tabRange != .space || tab.spaceID == spaceID)
                && tab.canShareWithAgent && seen.insert(tab.id).inserted
        }
        let reviewed = start.reviewedDocuments + (start.reviewedDocument.map { [$0] } ?? [])
        if !reviewed.allSatisfy({ choice in tabs.contains { $0.showsSameDocument(as: choice) } }) {
            throw SessionError(message: localized("The attached page changed or is no longer available. Remove the attachment or reopen the composer for the current page."))
        }
        if let excerpt = start.readerExcerpt, !tabs.contains(where: excerpt.matches) {
            throw SessionError(message: localized("The source page changed or is no longer shared. Turn off Share reader excerpt to continue."))
        }
        tabs.compactMap(\.url).forEach { scope.add($0) }
        let session = AgentSession(title: AgentSession.title(forTask: start.task), personaID: personaID, spaceID: spaceID, privateSessionID: start.privateSessionID, origin: start.origin, mode: mode,
                                   model: start.model, effort: start.effort, scope: scope, attachedTabIDs: tabs.map(\.id), tools: [])
        session.readerExcerpt = start.readerExcerpt
        session.isFeatureRequest = start.isFeatureRequest
        session.viewedTabID = start.viewedTabID
        session.tabRange = tabRange
        session.reportedTools = listedTools(for: session)
        let runner = try makeRunner(for: session)
        do {
            try runner.checkMessage(start.task)
        } catch {
            Task { await runner.end(keepingThread: false) }
            throw error
        }
        session.attach(runner, processRecord: dependencies.processRecord)
        configure(session)
        sessions.append(session)
        updateSessionsChannel()
        try session.send(start.task)
        retitle(session, task: start.task)
        return session
    }

    /// Asks the session's model for a short title in the task's language, which replaces the one cut from the task; on any failure the cut title stays.
    private func retitle(_ session: AgentSession, task: String) {
        let request = AIRequest(feature: .agent, instructions: AgentHarness.titleInstructions,
                                messages: [AIMessage(role: .user, parts: [.text(task)])],
                                maxOutputTokens: 64, pinnedModel: session.requestedModel, recordsContent: false)
        guard let client = dependencies.titleClient else { return }
        Task { @MainActor [weak session] in
            var reply = ""
            do {
                for try await event in client.stream(request) {
                    if case .text(let text) = event { reply += text }
                }
            } catch {
                return
            }
            guard let session, self.session(withID: session.id) === session, session.title == AgentSession.title(forTask: task),
                  let title = AgentSession.title(fromReply: reply) else { return }
            session.title = title
            self.keep(session)
        }
    }

    /// Chooses the session runner. Only a CLI runner receives a ticket, a working directory, and the bundled MCP tool.
    func makeRunner(for session: AgentSession, folderID: UUID? = nil) throws -> any AgentSessionRunning {
        if case .http(let model) = try dependencies.sessionRoute(session.requestedModel) {
            session.ticket = nil
            return AgentAPISession(client: dependencies.apiClient, tools: SessionTools(service: self, session: session), model: model,
                                   instructions: sessionInstructions(for: session), id: session.id, isPrivate: session.isPrivate)
        }
        guard let ticket = AgentSessionTicket.make() else { throw SessionError(message: localized("The session ticket could not be created.")) }
        session.ticket = ticket
        let folder = dependencies.sessionFolder(folderID ?? session.id)
        let skills = AgentSessionSkills.skills(inSessionFolder: folder)
        let server = AIAgentToolServer(executable: dependencies.mcpExecutable, arguments: ["--session"], environment: [AgentMCPServer.ticketVariable: ticket.text], tools: session.reportedTools,
                                       startupTimeoutSeconds: settings.toolServerStartSeconds)
        var request = AIAgentSessionRequest(model: session.requestedModel, instructions: sessionInstructions(for: session), toolServer: server, id: session.id, folder: folder, effort: session.effort, skills: skills)
        request.usesToolServers = settings.inAppAgentsUseToolServers
        request.readsCodexInstructions = canChangeSettings && settings.readsCodexInstructions
        var runner = try dependencies.startRunner(request)
        if var commandLine = runner as? any AgentCommandLineRunning {
            commandLine.toolPermission = { [weak self, weak session] permission in
                guard let self, let session else { return .deny("The session ended.") }
                return await self.answerToolServerCall(permission, in: session)
            }
            runner = commandLine
        }
        do {
            try AgentSessionSkills.write(skills)
        } catch {
            Task { await runner.end(keepingThread: false) }
            throw SessionError(message: localized("The session's skills could not be written: \(error.localizedDescription)"))
        }
        return runner
    }

    /// Connects a session's attachment, mode, and task events to the service and its approvals.
    func configure(_ session: AgentSession) {
        // Each turn's end keeps the conversation (`AgentServiceHistory.swift`).
        session.tabRangeDidChange = { [weak self, weak session] in
            guard let self, let session else { return }
            self.keep(session)
            self.closeUnreachedExtensionPopups(of: session)
        }
        session.turnDidSettle = { [weak self, weak session] in
            guard let self, let session else { return }
            self.keep(session)
            // A scheduled ping that came due during the turn runs now.
            self.sessionMayTakePings(session)
            // A task that ends while Arch is in the background says so, as a waiting card does; Stop is the user's own and says nothing.
            // The sound effect follows the same moments; the notice carries no sound of its own.
            switch session.state {
            case .done:
                AgentAttention.notifyEnded(session.id, failed: false)
                self.dependencies.sound(.finished, session.id)
            case .turnFailed, .failed:
                AgentAttention.notifyEnded(session.id, failed: true)
                self.dependencies.sound(.failed, session.id)
            default: break
            }
        }
        session.toolState.acting = acting
        session.toolState.actingOwnerID = session.id
        session.attachmentDidChange = { [weak approvals, id = session.id] tabID in
            guard let approvals else { return }
            for card in approvals.pending where card.ownerID == id {
                if case .shareSessionTab(let choices) = card.kind, choices.contains(where: { $0.id == tabID }) {
                    approvals.end(card.id, because: "The tabs available to share changed.")
                }
            }
        }
        session.dismissQuestions = { [weak approvals, id = session.id] in
            approvals?.end(owner: id, because: "The session stopped waiting for this answer.")
        }
        session.closeOwnedTabs = { [weak host, id = session.id] in
            guard let host else { return }
            for tab in host.agentTabs(of: id) { host.closeAgentTab(tab.id) }
            host.endExtensionPopups(of: id)
        }
        session.endSignIns = { [weak host, id = session.id] in host?.endSignIns(of: id) }
        session.modeDidChange = { [weak self, weak session] in
            guard let self, let session else { return }
            self.toolsDidChange(forSession: session.id)
            // The cards already waiting follow the new mode too.
            self.cardsFollowMode(of: session.id)
        }
        session.describe = { [weak self] error in self?.describe(error) ?? (error.localizedDescription, .retry) }
        // The viewed tab counts only when the session reaches it, as list_tabs with scope all would list it; it then reads as a listed tab.
        session.viewedTabHandle = { [weak self, weak session] tabID in
            guard let self, let session else { return nil }
            let tools = self.toolHost()
            let client = AgentToolClient(session: session, searchesHistory: false)
            let tab = tools.reachableUserTabs(client).first { $0.id == tabID } ?? self.host.agentTabs(of: session.id).first { $0.id == tabID }
            guard let tab else { return nil }
            if tab.agentOwnerID == nil { session.handles.listedUserTabIDs.insert(tab.id) }
            return session.handles.tabs.handle(for: tab.id)
        }
        session.switchRunner = { [weak self, weak session] in
            guard let self, let session else { return false }
            return try self.switchRunner(of: session)
        }
        let indicator = session.$isTurnRunning.combineLatest(session.$state.map { $0 == .waitingForUser })
            .removeDuplicates(by: ==)
            .dropFirst()
            .sink { [weak self] _ in self?.objectWillChange.send() }
        // A turn that runs is work for Keep Mac Awake While Agents Work; the session's end takes its hold away.
        let work = session.$isTurnRunning.combineLatest(session.$hasEnded)
            .removeDuplicates(by: ==)
            .sink { [weak self, id = session.id] running, ended in
                guard let self else { return }
                if ended { self.keepAwake.end(ownerID: id) } else { self.keepAwake.setWorking(id, running) }
            }
        sessionObservers[session.id] = AnyCancellable { indicator.cancel(); work.cancel() }
        // Stop takes the session's own hold away, as it ends its watches.
        session.didStopKeepingAwake = { [weak self, id = session.id] in self?.keepAwake.end(ownerID: id) }
    }

    /// One sentence and one action for an error in a session (docs/agents.md, Errors).
    private func describe(_ error: AIError) -> (String, AgentErrorAction?) {
        switch error {
        case .authentication(let provider):
            if let name = dependencies.subscriptionToolName(provider) { return (localized("\(name) is not signed in."), .signIn(provider)) }
            return (error.localizedDescription, .openAISettings)
        case .rateLimited:
            return (dependencies.providerMessage(error), .retry)
        case .notConfigured, .budgetReached:
            return (error.localizedDescription, .openAISettings)
        default:
            return (error.localizedDescription, .retry)
        }
    }

    /// Retry of the current failed message: a failed turn resends it on the same runner; a session that failed before any model held it gets a new runner first.
    public func retry(_ session: AgentSession, errorID: UUID? = nil) async {
        guard let currentError = session.transcript.retryableErrorID, errorID == nil || errorID == currentError else { return }
        guard !session.hasEnded, !restartingSessions.contains(session.id) else { return }
        guard case .failed = session.state else { return session.retryLastMessage() }
        guard session.model == nil, let old = session.runner else { return }
        restartingSessions.insert(session.id)
        defer { restartingSessions.remove(session.id) }
        let epoch = session.callEpoch
        await old.end(keepingThread: false)
        guard !session.hasEnded, session.callEpoch == epoch, !Task.isCancelled else { return }
        do {
            // A folder of its own, since a runner the session left for another model may still be removing the session's first folder.
            session.replaceRunner(try makeRunner(for: session, folderID: UUID()), processRecord: dependencies.processRecord)
            updateSessionsChannel()
            session.retryLastMessage()
        } catch {
            session.noteError(error)
        }
    }

    /// Delete Session: its connections close, its CLI processes and folder go, and Codex's copy of its thread unless Keep Codex's Copy of Agent Conversations is on.
    public func deleteSession(_ id: UUID) async {
        // A kept conversation goes too, open or not.
        archive.remove(id)
        savedSessions.removeAll { $0.id == id }
        // Its scheduled pings go with it.
        deletePings(ofSession: id)
        guard let session = session(withID: id) else { return }
        sessions.removeAll { $0.id == id }
        sessionObservers[id] = nil
        endWatches(of: id)
        keepAwake.end(ownerID: id)
        for connection in connections.values where connection.sessionID == id { endpoint?.close(connection.id) }
        await session.end(keepingThread: keepsCodexCopy(of: session))
        updateSessionsChannel()
    }

    /// Ends a session the user archived: it leaves the open sessions as Delete does, but Arch keeps its conversation, and the agent keeps its thread when it archived it.
    func closeForArchive(_ session: AgentSession, keepingThread: Bool) async {
        let id = session.id
        sessions.removeAll { $0.id == id }
        sessionObservers[id] = nil
        endWatches(of: id)
        keepAwake.end(ownerID: id)
        for connection in connections.values where connection.sessionID == id { endpoint?.close(connection.id) }
        await session.end(keepingThread: !session.isPrivate && (keepingThread || keepsCodexCopy))
        updateSessionsChannel()
    }

    /// Takes an ended session that the panel still lists out of the open sessions, without ending anything more, so that a scheduled ping can reopen its kept conversation as choosing it in the sidebar does after a launch.
    func retireEndedSession(_ id: UUID) {
        guard let session = session(withID: id), session.hasEnded else { return }
        sessions.removeAll { $0.id == id }
        sessionObservers[id] = nil
        endWatches(of: id)
        keepAwake.end(ownerID: id)
        updateSessionsChannel()
    }

    /// Stop All Agents: every session's turn stops, its queued messages go, its running calls are cancelled, and its cards are denied; every outside client's running call is cancelled, every card that waits for the user is denied, which ends the calls waiting on it, and every outside client is disconnected; the grants stay.
    public func stopAllAgents() {
        pendingInputs.removeAll()
        for id in Array(pluginAccesses.keys) { stopPluginAccess(id) }
        acting.clear()
        keepAwake.endHolds()
        runService?.cancelAll()
        for session in sessions where !session.hasEnded { session.stop() }
        for state in states.values { state.cancelCalls() }
        approvals.end(because: "The user stopped all agents in Arch.")
        for connection in connections.values where connection.sessionID == nil { endpoint?.close(connection.id) }
        didStopAll?()
    }

    /// Called at the end of Stop All Agents, from any menu, so that the app shell pauses the agent hooks too.
    public var didStopAll: (() -> Void)?

    /// Whether any agent acts now, for the agents indicator: a session's turn runs, an outside client's call runs, or an outside client's card waits. A client that is only connected does not act.
    public var isAnyAgentActing: Bool {
        runService?.isRunning == true || sessions.contains { $0.isTurnRunning } || !outsideWork.isEmpty || !outsideCards.isEmpty
    }

    /// The outside clients whose calls run now, by grant.
    public var workingClientIDs: Set<UUID> { Set(outsideWork.keys) }

    /// The spaces with a session that waits for the user, whose symbols in the bottom bar show a dot.
    public var spacesWaitingForUser: Set<UUID> {
        Set(sessions.filter { !$0.hasEnded && $0.state == .waitingForUser }.map(\.spaceID))
    }

    /// At quit, before the endpoint stops: every session ends, with its folder and Codex's thread, within five seconds; whatever is left ends its processes at `stop()`.
    public func endSessionsForQuit() async {
        // A turn that runs at quit keeps what it reached.
        sessions.forEach(keep)
        archive.finishWrites()
        pingStore.finishWrites()
        let live = sessions.filter { !$0.hasEnded }
        guard !live.isEmpty else { return }
        let keepsCopy = keepsCodexCopy
        // The first of the endings and the time limit returns; an ending that has not finished by then ends its processes at `stop()`.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = Once(continuation)
            let ending = Task { @MainActor in
                await withTaskGroup(of: Void.self) { group in
                    for session in live {
                        // A private window's session keeps nothing, Codex's copy of its thread included.
                        let keeps = keepsCopy && !session.isPrivate
                        group.addTask { await session.end(keepingThread: keeps) }
                    }
                }
                once.resume()
            }
            Task {
                try? await Task.sleep(for: Duration.seconds(5))
                once.resume()
                ending.cancel()
            }
        }
    }

    /// A deleted Persona takes its sessions with it; a deleted space stops its sessions, which stay in the panel until deleted.
    private func sessionsPlacesDidChange(personas: Set<UUID>) {
        // A private window's session has no Persona or space; it ends with its window (`closePrivateSessions(_:)`).
        for session in sessions where !session.isPrivate && !personas.contains(session.personaID) {
            Task { await deleteSession(session.id) }
        }
        for session in sessions where personas.contains(session.personaID) && !session.hasEnded && !host.spaces(in: session.personaID).contains(where: { $0.id == session.spaceID }) {
            for connection in connections.values where connection.sessionID == session.id { endpoint?.close(connection.id) }
            Task {
                await session.end(keepingThread: keepsCodexCopy)
                updateSessionsChannel()
            }
        }
    }

    /// Keeps the local endpoint available while a live CLI session needs it.
    func updateSessionsChannel() {
        sessionsNeedChannel = sessions.contains { !$0.hasEnded && $0.commandLineRunner != nil }
    }

    /// Where Use the Agents Persona starts a session, as "Persona / Space": the Agents Persona's first space, or the one Arch makes with it.
    public var agentsPersonaPlace: String {
        let id = settings.agentsPersonaID
        let persona = id.flatMap { id in host.personas.first { $0.id == id }?.name } ?? localized("Agents")
        let space = id.flatMap { host.spaces(in: $0).first?.name } ?? localized("Personal")
        return "\(persona) / \(space)"
    }

    /// The current names for these IDs. A session keeps its place after its Persona or space is deleted.
    private func place(personaID: UUID, spaceID: UUID, fallback: String? = nil) -> String {
        let persona = host.personas.first { $0.id == personaID }?.name
        let space = host.spaces(in: personaID).first { $0.id == spaceID }?.name
        if let fallback, persona == nil || space == nil { return fallback }
        return "\(persona ?? localized("Deleted Persona")) / \(space ?? localized("Deleted Space"))"
    }

    public func place(of session: AgentSession) -> String {
        session.isPrivate ? Self.privateWindowPlace : place(personaID: session.personaID, spaceID: session.spaceID)
    }

    func place(of draft: AgentComposerContext) -> String {
        if draft.privateSessionID != nil { return Self.privateWindowPlace }
        return draft.usesAgentsPersona ? agentsPersonaPlace : place(personaID: draft.personaID, spaceID: draft.spaceID, fallback: draft.place)
    }

    /// Where a private window's session works, in place of "Persona / Space".
    public static var privateWindowPlace: String { localized("Private Window") }

    /// Only PNGs created from image data, including drops before the first task starts.
    var privateDropImages: [UUID: [AgentDropImage]] = [:]

    /// A private window closed: each session that ran in its session ends and goes, with its agent tabs, its watches, the CLI's thread, and its activity entries, which never reached the disk.
    public func closePrivateSessions(_ privateSessionID: UUID) async {
        defer {
            privateDropImages.removeValue(forKey: privateSessionID)?.forEach { $0.remove() }
        }
        let closing = sessions.filter { $0.privateSessionID == privateSessionID }
        guard !closing.isEmpty else { return }
        sessions.removeAll { $0.privateSessionID == privateSessionID }
        for session in closing {
            sessionObservers[session.id] = nil
            endWatches(of: session.id)
            keepAwake.end(ownerID: session.id)
            deletePings(ofSession: session.id)
            approvals.end(owner: session.id, because: "The private window closed.")
            for connection in connections.values where connection.sessionID == session.id { endpoint?.close(connection.id) }
            session.endAccess(because: "The private window closed.")
        }
        updateSessionsChannel()
        for session in closing { await session.finishEnding(keepingThread: false) }
        // After the turns end, so that an entry a step records as its turn stops goes too.
        activity.forget(sessions: Set(closing.map(\.id)))
        updateSessionsChannel()
    }

    // MARK: Session settings

    public func setNewSessionTabRange(_ range: AgentTabRange) {
        guard canChangeSettings else { return }
        settings.newSessionTabRange = range
        settings.hasNewSessionTabRangeDefault = true
        save()
    }

    public func clearNewSessionTabRange() {
        guard canChangeSettings else { return }
        settings.newSessionTabRange = .persona
        settings.hasNewSessionTabRangeDefault = false
        save()
    }

    public func setNewSessionMode(_ mode: AgentAccessLevel) {
        guard canChangeSettings else { return }
        settings.newSessionMode = mode
        settings.hasNewSessionModeDefault = true
        save()
    }

    public func clearNewSessionMode() {
        guard canChangeSettings else { return }
        settings.newSessionMode = .askBeforeActing
        settings.hasNewSessionModeDefault = false
        save()
    }

    public func setNewSessionModel(_ model: AIModelRef?) {
        guard canChangeSettings else { return }
        if let model, !agentModels().contains(model) { return }
        settings.newSessionModel = model
        save()
    }

    public func setNewSessionEffort(_ effort: String?) {
        guard canChangeSettings else { return }
        settings.newSessionEffort = effort
        settings.hasNewSessionEffortDefault = true
        save()
    }

    public func clearNewSessionEffort() {
        guard canChangeSettings else { return }
        settings.newSessionEffort = nil
        settings.hasNewSessionEffortDefault = false
        save()
    }

    /// Settings ▸ AI ▸ Agent Tasks ▸ Show Pages Handed to You In, for the next `hand_to_user`.
    public func setHandOffPlace(_ place: AgentHandOffPlace) {
        guard canChangeSettings else { return }
        settings.handOffPlace = place
        save()
    }

    public func setInAppAgentsSearchHistory(_ isOn: Bool) {
        guard canChangeSettings else { return }
        settings.inAppAgentsSearchHistory = isOn
        save()
    }

    /// Settings ▸ AI ▸ Agent Tasks ▸ Instructions (`AgentInstructions.swift`): the text for every task takes effect for sessions that start after the change, and a page's texts for the next tool on a page they match.
    public func setInstructions(_ text: String) {
        guard canChangeSettings else { return }
        settings.instructions = text
        save()
    }

    public func setSiteInstructions(_ rules: [AgentSiteInstruction]) {
        guard canChangeSettings else { return }
        settings.siteInstructions = rules
        save()
    }

    public func setReadsCodexInstructions(_ isOn: Bool) {
        guard canChangeSettings else { return }
        settings.readsCodexInstructions = isOn
        save()
    }

    public func setKeepsCodexCopy(_ isOn: Bool) {
        guard canChangeSettings else { return }
        settings.keepsCodexCopy = isOn
        save()
    }

    /// Keep Mac Awake While Agents Work: takes effect at once, for work that runs now too.
    public func setKeepsMacAwake(_ isOn: Bool) {
        guard canChangeSettings else { return }
        settings.keepsMacAwake = isOn
        save()
    }

    /// An outside program's call starts: work for Keep Mac Awake While Agents Work until its last call ends.
    private func beginOutsideWork(_ grantID: UUID) {
        outsideWork[grantID, default: 0] += 1
        keepAwake.setWorking(grantID, true)
    }

    private func endOutsideWork(_ grantID: UUID) {
        guard let count = outsideWork[grantID] else { return }
        outsideWork[grantID] = count > 1 ? count - 1 : nil
        if count <= 1 { keepAwake.setWorking(grantID, false) }
    }

    /// Takes effect for sessions that start, or whose Claude Code process starts again, after the change.
    public func setInAppAgentsUseToolServers(_ isOn: Bool) {
        guard canChangeSettings else { return }
        settings.inAppAgentsUseToolServers = isOn
        save()
    }

    /// Settings' approval windows and waits (`AgentLimits`): each takes effect for the cards, sheets, and calls that start after the change; the tool server's start timeout applies to sessions whose CLI starts after it. CLI tool-call deadlines follow the CLI's technical range independently.
    public func setOutsideApprovalMinutes(_ minutes: Int) {
        guard canChangeSettings, minutes > 0 else { return }
        settings.outsideApprovalMinutes = minutes
        save()
    }

    public func setInAppApprovalMinutes(_ minutes: Int) {
        guard canChangeSettings, minutes > 0 else { return }
        settings.inAppApprovalMinutes = minutes
        save()
    }

    public func setCallAnswerSeconds(_ seconds: Int) {
        guard canChangeSettings, seconds > 0 else { return }
        settings.callAnswerSeconds = seconds
        save()
    }

    public func setToolServerStartSeconds(_ seconds: Int) {
        guard canChangeSettings, seconds > 0 else { return }
        settings.toolServerStartSeconds = seconds
        save()
    }

    /// Ask for Touch ID When Allowing Programs: the grant sheets that open after the change follow it.
    public func setGrantsAskForTouchID(_ isOn: Bool) {
        guard canChangeSettings else { return }
        settings.grantsAskForTouchID = isOn
        save()
    }

    // MARK: Session connections

    func startHookCLI(_ binding: AgentHookCLIRun, feature: AIFeatureID, models: [AIModelRef], turns: Int, instructions: String) throws -> any AgentSessionRunning {
        let server = AIAgentToolServer(executable: dependencies.mcpExecutable, arguments: ["--session"],
                                      environment: [AgentMCPServer.ticketVariable: binding.ticket.text], tools: binding.tools.map(\.name),
                                      startupTimeoutSeconds: settings.toolServerStartSeconds)
        // A hook's agent gets Arch's skills and the user's own, as a task does; a skill runs only with the tools the hook's grant lists.
        let folder = dependencies.sessionFolder(binding.id)
        let skills = AgentSessionSkills.skills(inSessionFolder: folder)
        var request = AIAgentSessionRequest(feature: feature, route: .models(models), instructions: instructions, toolServer: server, id: binding.id,
                                            folder: folder, skills: skills, maxTurns: turns, ephemeral: true)
        // A hook's run checks its known providers; an outside client's, which has none, checks none (`docs/hooks.md`, Known providers).
        request.knownProviders = binding.knownProviders.isEmpty ? nil : binding.knownProviders
        hookCLIs[binding.id] = binding
        if endpoint == nil { updateListening() }
        do {
            guard endpoint != nil else { throw AIError.invalidRequest(channelProblem ?? "The hook could not open its local tool connection.") }
            let runner = try dependencies.startRunner(request)
            do {
                try AgentSessionSkills.write(skills)
            } catch {
                Task { await runner.end(keepingThread: false) }
                throw SessionError(message: localized("The session's skills could not be written: \(error.localizedDescription)"))
            }
            runner.processDidStart = { [weak binding, record = dependencies.processRecord] pid in
                binding?.spawnedProcess = record(pid)
                binding?.ready.close()
            }
            binding.runner = runner
            return runner
        } catch {
            finishHookCLI(binding)
            throw error
        }
    }

    func finishHookCLI(_ binding: AgentHookCLIRun) {
        binding.finish()
        hookCLIs.removeValue(forKey: binding.id)
        for connection in connections.values where connection.sessionID == binding.id { endpoint?.close(connection.id) }
        if !acceptsOutsideClients, !sessionsNeedChannel, hookCLIs.isEmpty, shellHookRuns.isEmpty { updateListening() }
    }

    /// A ticket binds the connection to its session only when it matches one, compared with every session's and every hook run's in constant time, and the session's running CLI process, or the shell hook run's script process, is an ancestor of the peer by process ID and start time. Only `arch-mcp` presents a session's ticket and only `arch-cli` a shell hook run's. A ticket used from outside that tree is refused, logged, and noted in the session.
    private func bind(_ connection: ClientConnection, _ requestID: AgentRPCID, hello: AgentHello, ticket: String) {
        var matched: AgentSession?
        for session in sessions where session.ticket?.matches(ticket) == true && matched == nil { matched = session }
        var hookRun: AgentHookCLIRun?
        for binding in hookCLIs.values where binding.ticket.matches(ticket) && hookRun == nil { hookRun = binding }
        var shellRun: (id: UUID, access: ShellHookRunAccess)?
        for (id, access) in shellHookRuns where access.ticket.matches(ticket) && shellRun == nil { shellRun = (id, access) }
        let process = hookRun?.liveProcess ?? shellRun?.access.process ?? matched.flatMap { $0.hasEnded ? nil : $0.liveProcess }
        let id = hookRun?.id ?? shellRun?.id ?? matched?.id
        let presenter: AgentControl.AgentClientKind = shellRun == nil ? .mcp : .cli
        guard hello.client == presenter, let id, let process,
              AgentProcessAncestry.isProcess(connection.peer.processID, descendedFrom: process, records: dependencies.processRecord) else {
            if let session = matched, !session.hasEnded, hello.client == .mcp { session.noteForeignTicketUse() }
            activity.record(AgentActivityEntry(date: dependencies.now(), event: .refusedPeer, sessionID: id, clientName: hello.client.rawValue,
                                               outcome: id == nil ? "the ticket names no session" : "the ticket's program is not the session's"))
            // Only a shell hook's run gives `arch-cli` a ticket.
            let message = hello.client == .cli ? "No hook run in Arch has this ticket for this program." : "No agent session in Arch has this ticket for this program."
            return refuse(connection, requestID, AgentRefusal(reason: .ticket, message: message))
        }
        connection.hello = hello
        connection.sessionID = id
        connection.stage = .ready
        reply(connection, requestID, Self.json(AgentHelloAnswer(version: version, status: .bound)))
    }

    /// Whether a session may search history: Let In-App Agents Search History, and for a session an outside client started also its grant's Search History scope, which a revoked grant no longer has.
    private func searchesHistory(_ session: AgentSession) -> Bool {
        guard settings.inAppAgentsSearchHistory else { return false }
        guard let grantID = session.grantID else { return true }
        return grants.first { $0.id == grantID }?.scopes.searchHistory ?? false
    }

    func listedTools(for session: AgentSession) -> [String] {
        AgentToolHost.sessionTools(for: session.mode, scopes: AgentGrantScopes(searchHistory: searchesHistory(session), startTasks: false)).map(\.name)
    }

    /// `tools/list` on a session's connection: the tools its mode allows. A list that differs from the last one reported, as after a mode change, reaches the runner, whose start check accepts it in a later `init`.
    private func listTools(for session: AgentSession) -> [String] {
        let tools = listedTools(for: session)
        if tools != session.reportedTools {
            session.reportedTools = tools
            session.commandLineRunner?.toolListDidChange(tools)
        }
        return tools
    }

    /// Sends `tools/changed` on the session's connections after its mode changed.
    private func toolsDidChange(forSession id: UUID) {
        for connection in connections.values where connection.stage == .ready && connection.sessionID == id {
            endpoint?.send(.notification(method: AgentControlMethod.toolsChangedNotification, params: nil), to: connection.id)
        }
    }

    /// A shell hook run's call, which the run's handler answers with the hook's grant and the run's tabs.
    private func callShellHook(_ run: ShellHookRunAccess, params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let call = try? params?.decode(as: AgentToolCall.self) else {
            return replyError(connection, requestID, .invalidParams("tools/call needs a tool's name and its arguments."))
        }
        let running = connection.startCall(requestID)
        running.task = Task {
            defer { connection.endCall(running) }
            let result = run.tools.contains(call.name) ? await run.call(call)
                : AgentToolResult(status: .refused, code: "notGranted", text: "This hook's run cannot call \(call.name).")
            guard !running.isCancelled, connections[connection.id] != nil else { return }
            reply(connection, requestID, Self.json(result))
        }
    }

    /// Dispatches a shell hook's call within its connection limit and run grant.
    private func callHook(_ hook: AgentHookCLIRun, params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let call = try? params?.decode(as: AgentToolCall.self) else {
            return replyError(connection, requestID, .invalidParams("tools/call needs a tool's name and its arguments."))
        }
        let running = connection.startCall(requestID)
        running.task = Task {
            defer { connection.endCall(running) }
            let result = await hook.call(call)
            guard !running.isCancelled, connections[connection.id] != nil else { return }
            reply(connection, requestID, Self.json(result))
        }
    }

    /// A session's call: held until the model's first output for at most 10 seconds, then refused, so that no page data flows before the start check passed; held while the user has taken the session over; run by the tool host; and shown as a step. The runner's idle timer pauses meanwhile.
    private func sessionCall(_ params: AgentJSON?, of session: AgentSession, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let call = try? params?.decode(as: AgentToolCall.self) else {
            return replyError(connection, requestID, .invalidParams("tools/call needs a tool's name and its arguments."))
        }
        let running = connection.startCall(requestID)
        let runner = session.commandLineRunner
        let epoch = session.callEpoch
        runner?.toolCallDidStart()
        running.task = Task {
            defer {
                connection.endCall(running)
                runner?.toolCallDidEnd()
            }
            // A call the client cancelled was answered then, and one cancelled before it ran ran nothing.
            let typedAt = lastTyping(before: call, handles: session.toolState)
            let outcome = await sessionResult(of: call, in: session, arrivedAt: epoch, connectionID: connection.id, callID: running.callID) {
                !running.isCancelled && self.connections[connection.id] != nil
            }
            // A step that ran is recorded even when the client cancelled or the connection closed meanwhile; only a live call gets a reply. What waits for the record, such as Relaunch, runs last.
            let isLive = !running.isCancelled && connections[connection.id] != nil
            if isLive || outcome.step != nil || outcome.ran { record(call, outcome: outcome, in: session, arrivedAt: epoch, typedAt: typedAt) }
            if isLive { reply(connection, requestID, Self.json(outcome.result)) }
            outcome.afterRecord?()
        }
    }

    /// A session's call as a step in its transcript, with the host's sentence for the tools that act, and as an entry in the activity log with its site and the user's decision.
    private func record(_ call: AgentToolCall, outcome: AgentToolHost.Outcome, in session: AgentSession, arrivedAt epoch: Int, typedAt: Date?) {
        let result = outcome.result
        let tool = AgentToolCatalog.sessionTool(named: call.name)
        noteTabUse(by: call, result: result, handles: session.toolState, typedAt: typedAt)
        let tabHandle = result.structured?["tab"]?.stringValue ?? call.arguments["tab"]?.stringValue
        session.record(AgentStepText.step(for: call, result: result, tabHandle: tabHandle, tabID: tabHandle.flatMap(session.handles.tabs.id(for:)), hostStep: outcome.step, shownStep: outcome.shownStep), arrivedAt: epoch)
        let decision: AgentActivityEntry.Decision
        switch (call.name, result.status) {
        case (_, .refused): decision = .refused
        case ("ask_user", .ok), ("request_tab", .ok): decision = .approved
        case ("ask_user", .denied), ("request_tab", .denied): decision = .denied
        case ("ask_user", .timeout), ("request_tab", .timeout): decision = .timedOut
        default: decision = outcome.decision ?? .auto
        }
        // A private window's session keeps its entries in memory only, and they go with the window.
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .toolCall, grantID: session.grantID, sessionID: session.id, clientName: session.clientName,
                                           personaID: session.isPrivate ? nil : session.personaID, tool: tool?.name, toolClass: tool?.toolClass.rawValue, site: outcome.site,
                                           decision: decision, rule: result.status == .refused ? result.code : nil, outcome: result.status.rawValue),
                        persisted: !session.isPrivate)
    }

    /// The tool host bound to a session, as an HTTP session's loop runs it.
    func sessionTools(for session: AgentSession) -> any AgentSessionTools {
        SessionTools(service: self, session: session)
    }

    /// Binds the HTTP tool loop to this session for its full lifetime, without a peer, a ticket, or a socket.
    @MainActor private final class SessionTools: AgentSessionTools {
        weak var service: AgentService?
        weak var session: AgentSession?

        init(service: AgentService, session: AgentSession) {
            self.service = service
            self.session = session
        }

        var tools: [AgentTool] {
            guard let service, let session else { return [] }
            return service.listedTools(for: session).compactMap(AgentToolCatalog.sessionTool(named:))
        }

        func historyCheck(for call: AgentToolCall) -> (@MainActor @Sendable (AIToolResult) -> AIToolResult)? {
            guard let service, let session else { return nil }
            let host = service.host
            let tabs: [AgentTabInfo]
            switch call.name {
            case "read_text", "snapshot":
                tabs = call.arguments["tab"]?.stringValue.flatMap(session.handles.tabs.id(for:)).map { host.tabs(withIDs: [$0]) } ?? []
            case "session_info":
                tabs = session.readerExcerpt.map { host.tabs(withIDs: [$0.tabID]) } ?? []
            case "list_tabs":
                let shared = Set(session.handles.sharedTabIDs)
                switch call.arguments["scope"]?.stringValue {
                case "shared": tabs = service.userTabsInRange(of: session).filter { shared.contains($0.id) }
                // scope all lists every tab in range, the user's and the session's own.
                case "all": tabs = service.userTabsInRange(of: session) + host.agentTabs(of: session.id)
                default: tabs = host.agentTabs(of: session.id)
                }
            default: return nil
            }
            // Handles are never reused, including when the user shares the same tab again.
            let pages = tabs.compactMap { tab -> AgentReadPage? in
                guard let url = tab.url else { return nil }
                return AgentReadPage(tabID: tab.id, handle: session.handles.tabs.handle(for: tab.id), documentID: tab.documentID,
                                     url: url, ownerID: tab.agentOwnerID)
            }
            let sources = Dictionary(pages.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
            return { [weak service, weak session] result in
                guard let service, let session else { return Self.withheld(result) }
                // A list names the tabs without their page too.
                let current = service.currentReadPages(Array(sources.values), in: session, needsPage: call.name != "list_tabs")
                if call.name == "list_tabs" {
                    return Self.checkedList(result, permits: { current[$0] != nil })
                }
                if let handle = sources.keys.first, current[handle] != nil { return result }
                return Self.withheld(result)
            }
        }

        private static func withheld(_ result: AIToolResult) -> AIToolResult {
            AIToolResult(callID: result.callID, parts: [.text("Arch withheld this earlier result because access to its page changed.")], isError: true)
        }

        /// The host emits one marked title per visible row. The row starts with the tab's handle, and
        /// the host or address follows the title. Keep these together when a grant changes.
        private static func checkedList(_ result: AIToolResult, permits: (String) -> Bool) -> AIToolResult {
            var copy = result
            var changed = false
            for index in result.parts.indices {
                guard case .page = result.parts[index] else { continue }
                guard index > 0, index + 1 < result.parts.count, case .text(let prefix) = result.parts[index - 1],
                      case .text(let suffix) = result.parts[index + 1],
                      let handle = prefix.components(separatedBy: "\n").last?.split(separator: " ").first else { return withheld(result) }
                if !permits(String(handle)) {
                    copy.parts[index] = .text("(page access changed)")
                    copy.parts[index + 1] = .text(suffix.firstIndex(of: "\n").map { String(suffix[$0...]) } ?? "")
                    changed = true
                }
            }
            return changed ? copy : result
        }

        func run(_ call: AgentToolCall) async -> AgentToolResult {
            guard let service, let session, !session.hasEnded else { return AgentToolResult(status: .refused, code: "stopped", text: "The session ended.") }
            let epoch = session.callEpoch
            let typedAt = service.lastTyping(before: call, handles: session.toolState)
            let outcome = await service.sessionResult(of: call, in: session, arrivedAt: epoch)
            // A step that ran is recorded even when Stop cancelled its call meanwhile, in the turn it belongs to.
            if !Task.isCancelled || outcome.step != nil || outcome.ran { service.record(call, outcome: outcome, in: session, arrivedAt: epoch, typedAt: typedAt) }
            outcome.afterRecord?()
            return outcome.result
        }
    }

    /// Shared permission, turn, and budget checks for CLI and HTTP sessions.
    private func sessionResult(of call: AgentToolCall, in session: AgentSession, arrivedAt epoch: Int, connectionID: UUID? = nil, callID: Int? = nil,
                               isConnected: () -> Bool = { true }) async -> AgentToolHost.Outcome {
        // The call's waits for the user, while the session is taken over and on its cards, share the user's chosen approval window from its arrival.
        let deadline = dependencies.now().addingTimeInterval(sessionQuestionWindow)
        guard await session.ready.wait(timeout: AgentSession.readyWait) else {
            if Task.isCancelled { return AgentToolHost.ended }
            if let stale = session.staleCallResult(arrivedAt: epoch) { return AgentToolHost.Outcome(result: stale) }
            return AgentToolHost.Outcome(result: AgentToolResult(status: .refused, code: "notReady", text: "Arch did not see the session's tool start as it asked, so it runs none of this session's tool calls."))
        }
        // A call the turn's end or Stop cut off, or whose connection closed while it waited, runs nothing.
        if let stale = session.staleCallResult(arrivedAt: epoch) { return AgentToolHost.Outcome(result: stale) }
        guard await session.handedBack.wait(timeout: min(sessionTakeOverWait, .seconds(max(0, deadline.timeIntervalSince(dependencies.now()))))) else {
            if Task.isCancelled { return AgentToolHost.ended }
            if let stale = session.staleCallResult(arrivedAt: epoch) { return AgentToolHost.Outcome(result: stale) }
            return AgentToolHost.Outcome(result: AgentToolResult(status: .timeout, text: session.hasEnded ? "The session ended." : "The user took the session over and has not handed it back. Wait for the user's next message."))
        }
        if let stale = session.staleCallResult(arrivedAt: epoch) { return AgentToolHost.Outcome(result: stale) }
        guard !Task.isCancelled, isConnected() else {
            return AgentToolHost.Outcome(result: AgentToolResult(status: .refused, code: "stopped", text: "The call was cancelled."))
        }
        session.countCall()
        var toolHost = toolHost(connectionID: connectionID, callID: callID)
        toolHost.approvalWindow = sessionQuestionWindow
        toolHost.callDeadline = deadline
        let generation = session.takeoverGeneration
        let read: AgentReadPage?
        if session.origin == .app, call.name == "snapshot" || call.name == "read_text",
           let handle = call.arguments["tab"]?.stringValue, let id = session.handles.tabs.id(for: handle),
           let tab = host.tabs(withIDs: [id]).first, let url = tab.url {
            read = AgentReadPage(tabID: id, handle: handle, documentID: tab.documentID, url: url, ownerID: tab.agentOwnerID)
        } else {
            read = nil
        }
        let outcome: AgentToolHost.Outcome
        if call.name == "request_tab" {
            outcome = AgentToolHost.Outcome(result: await requestSharedTab(call, in: session, epoch: epoch, generation: generation, connectionID: connectionID, deadline: deadline, isConnected: isConnected))
        } else if call.name == AgentToolCatalog.proposeHook.name {
            outcome = await proposeSessionHook(call, in: session)
        } else if call.name == "watch_tab" {
            outcome = await watchTab(call.arguments, in: session)
        } else if call.name == "list_watches" {
            outcome = AgentToolHost.Outcome(result: listWatches(of: session))
        } else if call.name == "unwatch" {
            outcome = AgentToolHost.Outcome(result: unwatch(call.arguments, in: session))
        } else if let pinged = pingTool(call, in: session) {
            outcome = pinged
        } else if (call.name == "list_sessions" || call.name == "read_session"),
                  let tool = AgentToolCatalog.sessionTool(named: call.name),
                  let problem = AgentToolHost.problem(with: call.arguments, for: tool) {
            outcome = AgentToolHost.error("invalidArguments", problem)
        } else if call.name == "list_sessions" {
            outcome = AgentToolHost.Outcome(result: listSessions(besides: session))
        } else if call.name == "read_session" {
            outcome = AgentToolHost.Outcome(result: readSession(call.arguments, from: session))
        } else if AgentToolHost.sessionManageToolNames.contains(call.name) {
            outcome = await manageSession(call, in: session, toolHost: toolHost, searchesHistory: searchesHistory(session))
        } else {
            outcome = await toolHost.runSession(call, in: session, searchesHistory: searchesHistory(session))
        }
        if !approvals.pending.contains(where: { $0.ownerID == session.id }) {
            session.setWaitingForAnswer(false)
        }
        // The decision stays with a call whose card the user answered before its turn ended.
        func refused(_ result: AgentToolResult) -> AgentToolHost.Outcome {
            // A step that ran keeps its result even if the turn ended or the user took over.
            if outcome.step != nil || outcome.ran { return outcome }
            return AgentToolHost.Outcome(result: result, site: outcome.site, decision: outcome.decision)
        }
        if (outcome.step != nil || outcome.ran) && outcome.result.status != .ok { return outcome }
        if Task.isCancelled || !isConnected() { return refused(AgentToolHost.ended.result) }
        if let stale = session.staleCallResult(arrivedAt: epoch) { return refused(stale) }
        if session.isTakenOver || generation != session.takeoverGeneration {
            return refused(AgentToolResult(status: .refused, code: "stopped", text: "The user took over while this call was running. Request the step again when the user hands the session back."))
        }
        if outcome.result.status == .ok, let read, currentReadPage(read, in: session) != nil {
            session.recordRead(read)
        }
        var withInstructions = outcome
        addReplyLanguage(to: &withInstructions, call: call, in: session)
        addSiteInstructions(to: &withInstructions, call: call, in: session)
        if withInstructions.result != outcome.result {
            withInstructions.result.content += outcome.result.content.filter { $0.text == nil }
        }
        return withInstructions
    }

    /// A private window's session stays inside its private session: only sessions of the same private window list or read it.
    static func mayRead(_ session: AgentSession, from current: AgentSession) -> Bool {
        session.privateSessionID == nil || session.privateSessionID == current.privateSessionID
    }

    /// `list_sessions`: the other sessions, newest first.
    private func listSessions(besides current: AgentSession) -> AgentToolResult {
        let others = Array(sessions.filter { $0.id != current.id && Self.mayRead($0, from: current) }.reversed())
        let names = Dictionary(host.personas.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var rows: [AgentJSON] = []
        var lines: [String] = []
        for session in others {
            let state = session.hasEnded ? "ended" : "\(session.state)"
            // A private window's session belongs to no Persona; its place is its window.
            let persona = session.isPrivate ? "Private Window" : names[session.personaID] ?? ""
            rows.append(["id": .string(session.id.uuidString), "title": .string(session.title), "state": .string(state), "mode": .string(session.mode.rawValue), "persona": .string(persona)])
            lines.append("\(session.id.uuidString)  \(session.title)  \(state)  \(session.mode.rawValue)  \(persona)")
        }
        let summary = others.isEmpty ? "Arch has no other agent sessions." : "\(others.count) other sessions. Read one with read_session."
        return AgentToolResult(status: .ok, text: ([summary] + lines).joined(separator: "\n"), structured: ["sessions": .array(rows)])
    }

    /// `read_session`: another session's transcript as text.
    private func readSession(_ arguments: [String: AgentJSON], from current: AgentSession) -> AgentToolResult {
        guard let text = arguments["session"]?.stringValue, let id = UUID(uuidString: text), let session = session(withID: id), Self.mayRead(session, from: current) else {
            return AgentToolResult(status: .error, code: "sessionNotFound", text: "No session has that id. Call list_sessions.")
        }
        let items = session.transcript.items
        let offset = min(max(0, arguments["offset"].flatMap(AgentToolHost.integer) ?? 0), items.count)
        var lines: [String] = []
        var end = offset
        var size = 0
        for item in items[offset...] {
            let line: String
            switch item.kind {
            case .user(let message): line = "User: \(message)"
            case .reply(let reply): line = "Agent: \(reply)"
            case .step(let step): line = "Step: \(step.sentence)"
            case .notice(let notice): line = "Notice: \(notice)"
            case .error(let error, _): line = "Error: \(error)"
            case .thinking, .turnFooter:
                end += 1
                continue
            }
            size += line.utf8.count
            if size > AgentLimits.resultTextBytes / 2, !lines.isEmpty { break }
            lines.append(line)
            end += 1
        }
        var header = "Session \(session.title), items \(offset) to \(end) of \(items.count)."
        if end < items.count { header += " More follows: call read_session with offset \(end)." }
        return AgentToolResult(status: .ok, text: ([header] + lines).joined(separator: "\n"),
                               structured: ["session": .string(id.uuidString), "title": .string(session.title), "offset": .number(Double(offset)), "end": .number(Double(end)), "count": .number(Double(items.count))])
    }

    private func eventSpaces(_ spaces: [AgentSpaceInfo]) -> [AgentEventSpace] {
        let ids = Set(spaces.map(\.id))
        return host.personas.flatMap { persona in
            host.spaces(in: persona.id).filter { ids.contains($0.id) }.map { AgentEventSpace(persona: persona, space: $0) }
        }
    }

    /// An in-app session's `propose_hook`, as the session's mode decides: Read Only refuses it, Ask Before Acting asks once on the panel's card with the script, and Act in Agent Tabs and Always Allow add it at once as the user's own hook.
    private func proposeSessionHook(_ call: AgentToolCall, in session: AgentSession) async -> AgentToolHost.Outcome {
        if let problem = AgentToolHost.problem(with: call.arguments, for: AgentToolCatalog.proposeHook) { return AgentToolHost.error("invalidArguments", problem) }
        guard let registrar = hookRegistrar else { return AgentToolHost.error("notAvailable", "Arch cannot reach its hooks now.") }
        let add: AgentHookAdd
        do { add = try AgentHookAdd.fromToolArguments(call.arguments) } catch { return AgentToolHost.error("invalidArguments", error.message) }
        let identity = AgentClientIdentity(key: .unsigned(path: "arch-session:\(session.id.uuidString)", codeHash: ""), name: session.title,
                                           executablePath: "", host: nil, isInterpreter: false)
        let grant = AgentGrant(client: identity, personaID: session.personaID, spaceID: session.spaceID, level: session.mode, scopes: AgentGrantScopes(),
                               expiry: .once, grantedAt: dependencies.now())
        // A hook Arch refuses is refused before any card asks about it.
        let client = AgentToolClient(session: session, searchesHistory: false)
        var tools = toolHost()
        let spaces = eventSpaces(tools.hookSpaces(for: client))
        let scope = add.filter.spaces.isEmpty ? tools.defaultHookScope(for: client) : nil
        if case .places(let places)? = scope, places.isEmpty {
            return AgentToolHost.Outcome(result: AgentToolHost.refusal(.p17, "The session's tab range holds no Persona or space a hook runs in."))
        }
        do {
            _ = try AgentHookProposal.make(add, grant: grant, spaces: spaces)
        } catch {
            return AgentToolHost.Outcome(result: Self.proposeHookResult(AgentHookAddResult(status: .refused, message: (error as? AgentHookRefusal)?.message ?? "\(error)")))
        }
        var decision: AgentActivityEntry.Decision?
        switch AgentModeVerdict.standard(session.mode) {
        case .refuses:
            return AgentToolHost.Outcome(result: AgentPolicy.readOnlyRefusal)
        case .asks:
            tools.approvalWindow = sessionQuestionWindow
            let name = call.arguments["name"]?.stringValue ?? ""
            var card = AgentApproval(ownerID: session.id, clientName: session.title, isOutsideClient: false, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .reply("")], action: "Add the hook \u{201C}\(name)\u{201D}",
                                     exactText: call.arguments["script"]?.stringValue,
                                     createdAt: dependencies.now(), deadline: dependencies.now().addingTimeInterval(sessionQuestionWindow))
            card.displayAction = localized("Add the hook \u{201C}\(name)\u{201D}")
            card.modeDecides = AgentModeVerdict.standard
            let answer = await tools.request(card, for: client)
            if let ended = tools.answerOutcome(answer, card: card, handle: "", client: client) { return ended }
            decision = tools.approvalDecision(card)
        case .runs, .skips:
            break
        }
        guard !Task.isCancelled, client.isCurrent, self.session(withID: session.id) === session else { return AgentToolHost.ended }
        // The user may have narrowed the tab range while the card waited.
        let current = AgentToolClient(session: session, searchesHistory: false)
        if let scope, !tools.reaches(scope, current) {
            return AgentToolHost.Outcome(result: AgentToolHost.refusal(.p17, "The session's tab range no longer holds every place the hook runs in."), decision: decision)
        }
        let answer = await proposeHook(add, registrar: registrar, grant: grant, spaces: eventSpaces(tools.hookSpaces(for: current)), propose: { proposal in
            var proposal = proposal
            if let scope { proposal.filter.scope = scope }
            return await registrar.addFromSession(proposal, sessionTitle: session.title)
        })
        var outcome = AgentToolHost.Outcome(result: Self.proposeHookResult(answer))
        outcome.decision = decision
        return outcome
    }

    /// The card keeps local titles and addresses. Only the resulting read handle goes to the model.
    private func requestSharedTab(_ call: AgentToolCall, in session: AgentSession, epoch: Int, generation: Int,
                                  connectionID: UUID?, deadline: Date, isConnected: () -> Bool) async -> AgentToolResult {
        guard self.session(withID: session.id) === session, !session.hasEnded else { return AgentToolHost.ended.result }
        if let problem = AgentToolHost.problem(with: call.arguments, for: AgentToolCatalog.sessionTabRequest) {
            return AgentToolResult(status: .error, code: "invalidArguments", text: problem)
        }
        // In Always Allow the session already acts in every tab its range reaches, so no card asks the user to share one.
        if session.mode == .alwaysAllow { return AgentToolHost.alwaysAllowTabRequest }
        if case .outsideClient(_, _, true) = session.origin {
            return AgentToolResult(status: .denied, code: "notAvailable", text: AgentToolHost.deniedApprovalsReason)
        }
        guard session.acceptsQuestions, session.isTurnRunning else { return AgentToolHost.ended.result }
        let acting = call.arguments["access"]?.stringValue == "act"
        // A tab already shared for reading may be asked for again for acting.
        let choices = userTabsInRange(of: session).filter { tab in
            tab.canShareWithAgent && (!session.handles.sharedTabIDs.contains(tab.id) || (acting && !session.handles.actingSharedTabIDs.contains(tab.id)))
        }
        // No card asked the user, so nothing reads as their refusal.
        guard !choices.isEmpty else { return AgentToolResult(status: .refused, code: "notAvailable", text: "No other eligible tab is open in the tabs this session reaches.") }
        let now = dependencies.now()
        var card = AgentApproval(ownerID: session.id, clientName: session.cardName, isOutsideClient: session.isFromOutsideClient,
                                 kind: .shareSessionTab(choices), isSensitive: false, offers: [.deny],
                                 action: acting ? localized("Choose a tab for this session to read and act in") : localized("Choose a tab for this session to read"), agentSays: call.arguments["reason"]?.stringValue,
                                 connectionID: connectionID, createdAt: now, deadline: min(now.addingTimeInterval(sessionQuestionWindow), deadline))
        // Always Allow asks no tab request (above), so one that waits when the user raises the session there answers as Always Allow does.
        card.modeDecides = { $0 == .alwaysAllow ? .skips : .asks }
        let answer = await approvals.request(card)
        guard !Task.isCancelled, isConnected(), session.callEpoch == epoch, session.takeoverGeneration == generation,
              session.acceptsQuestions, !session.isTakenOver, !session.hasEnded else { return AgentToolHost.ended.result }
        if answer == .notAsked { return AgentToolHost.alwaysAllowTabRequest }
        if answer == .timedOut { return AgentToolResult(status: .timeout, code: "notAnswered", text: "The user did not answer the tab request in time.") }
        if case .ended = answer { return AgentToolResult(status: .stale, code: "stale", text: "The tabs available to share changed. No tab was shared.") }
        guard case .tab(let id) = answer else { return AgentToolResult(status: .denied, text: "No tab was shared.") }
        guard let choice = choices.first(where: { $0.id == id }),
              let current = userTabsInRange(of: session).first(where: { $0.showsSameDocument(as: choice) && $0.canShareWithAgent }) else {
            return AgentToolResult(status: .stale, code: "stale", text: "The reviewed tab changed. No tab was shared.")
        }
        let handle = session.share(tabID: current.id, url: current.url, acting: acting || session.handles.actingSharedTabIDs.contains(current.id))
        return AgentToolResult(status: .ok, text: "The user shared \(handle) for \(acting ? "reading and acting; the session's mode decides whether each action asks" : "reading").",
                               structured: ["tab": .string(handle), "access": .string(acting ? "act" : "read")])
    }

    /// Closes the local endpoint connection and its associated work.
    private func closeConnection(_ connection: ClientConnection) {
        endpoint?.close(connection.id)
    }

    // MARK: Tasks from outside clients

    /// `task/start`: a session for an outside client whose grant has the Start Agent Tasks scope, as `AgentTaskPlan` resolves it: in the grant's Persona and the space it names among that Persona's spaces, at most at the lower of the grant's level and the Settings default. A client without a grant is asked for one first, as at its first tool call. The client's text adds nothing to the site scope, and the session's `task/event` notifications go to this connection.
    private func startTask(_ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let identity = connection.identity else { return }
        connection.runningCalls += 1
        Task {
            defer { connection.runningCalls -= 1 }
            guard let grant = await grantForCall(from: connection, identity, requestID: requestID), connections[connection.id] != nil else { return }
            startTask(params, for: grant, identity: identity, on: connection, requestID: requestID)
        }
    }

    /// Starts an outside client's session only when its grant permits agent tasks.
    private func startTask(_ params: AgentJSON?, for grant: AgentGrant, identity: AgentClientIdentity, on connection: ClientConnection, requestID: AgentRPCID) {
        guard grant.scopes.startTasks else {
            return replyError(connection, requestID, Self.noGrantError("This client's grant does not include Start Agent Tasks. Turn it on in the program's access in Settings \u{25B8} Automation \u{25B8} Other Programs."))
        }
        guard let start = try? params?.decode(as: AgentTaskStart.self), !start.task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return replyError(connection, requestID, .invalidParams("task/start needs the task's text."))
        }
        let plan: AgentTaskPlan
        do {
            plan = try AgentTaskPlan.make(for: start, grant: grant, spaces: grant.allowedSpaces(in: host), models: dependencies.agentModels())
        } catch {
            return replyError(connection, requestID, .invalidParams((error as? AgentTaskPlan.Refusal)?.message ?? "\(error)"))
        }
        guard let personaID = grant.allowedPersonas(in: host).first(where: { host.spaces(in: $0.id).contains(where: { $0.id == plan.spaceID }) })?.id else { return replyError(connection, requestID, .invalidParams("The chosen space is no longer allowed.")) }
        var session = SessionStart(task: start.task, personaID: personaID, spaceID: plan.spaceID, attachedTabIDs: [], mode: plan.mode, model: plan.model, effort: nil)
        session.origin = .outsideClient(grantID: grant.id, clientName: identity.displayName, deniesApprovals: start.deniesApprovals)
        do {
            let started = try startSession(session)
            // Only the IDs, so that the closure does not keep the session and its transcript alive.
            let sessionID = started.id
            let connectionID = connection.id
            started.taskEvent = { [weak self] kind, text in
                self?.endpoint?.send(.notification(method: AgentControlMethod.taskEventNotification, params: Self.json(AgentTaskEvent(session: sessionID, kind: kind, text: text))), to: connectionID)
            }
            reply(connection, requestID, Self.json(summary(of: started)))
        } catch {
            replyError(connection, requestID, .invalidParams(error.localizedDescription))
        }
    }

    private func clientSessions(of connection: ClientConnection) -> [AgentSession]? {
        guard let identity = connection.identity, let grant = grant(for: identity, connectionID: connection.id) else { return nil }
        return sessions.filter { $0.grantID == grant.id }
    }

    /// Lists only the sessions started under this connection's current grant.
    private func listSessions(_ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard var mine = clientSessions(of: connection) else { return replyError(connection, requestID, Self.noGrantError("This client has no grant.")) }
        if let reference = try? params?.decode(as: AgentSessionReference.self) {
            mine = mine.filter { $0.id == reference.session }
            guard !mine.isEmpty else { return replyError(connection, requestID, .invalidParams("This client started no session with that ID.")) }
        }
        reply(connection, requestID, Self.json(AgentSessionList(sessions: mine.map(summary(of:)))))
    }

    /// Stops one session started under this connection's current grant.
    private func stopTask(_ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let mine = clientSessions(of: connection) else { return replyError(connection, requestID, Self.noGrantError("This client has no grant.")) }
        guard let reference = try? params?.decode(as: AgentSessionReference.self), let session = mine.first(where: { $0.id == reference.session }) else {
            return replyError(connection, requestID, .invalidParams("This client started no session with that ID."))
        }
        let wasRunning = session.isTurnRunning
        session.stop()
        reply(connection, requestID, ["stopped": .bool(wasRunning)])
    }

    func summary(of session: AgentSession) -> AgentSessionSummary {
        AgentSessionSummary(id: session.id, title: session.title, state: session.state.name, mode: session.mode, place: place(of: session),
                            model: session.model.map { "\(dependencies.subscriptionToolName($0.provider) ?? $0.provider.rawValue) \u{2014} \(aiModelTitle($0.model))" })
    }

    // MARK: Messages

    /// Dispatches a client's control message after applying connection and ticket checks.
    private func handle(_ message: AgentRPCMessage, on connection: ClientConnection) {
        // Arch acts on a client's `tools/cancel` and asks clients nothing.
        if case .notification(let method, let params) = message, method == AgentControlMethod.toolsCancelNotification, connection.stage == .ready {
            return cancelCall(params, on: connection)
        }
        guard case .request(let requestID, let method, let params) = message else { return }
        switch (connection.stage, method) {
        case (.new, AgentControlProtocol.helloMethod):
            connection.stage = .greeting
            Task { await greet(connection, requestID, params) }
        case (.new, _), (.greeting, _):
            replyError(connection, requestID, .invalidRequest("Say hello first, once."))
            endpoint?.close(connection.id)
        case (.ready, AgentControlProtocol.helloMethod):
            replyError(connection, requestID, .invalidRequest("hello comes once per connection."))
        case (.ready, AgentControlMethod.toolsList):
            if let sessionID = connection.sessionID {
                if let hook = hookCLIs[sessionID] {
                    return reply(connection, requestID, Self.json(AgentToolList(tools: hook.tools.map(\.name))))
                }
                if let run = shellHookRuns[sessionID] { return reply(connection, requestID, Self.json(AgentToolList(tools: run.tools))) }
                guard let session = session(withID: sessionID) else { return closeConnection(connection) }
                return reply(connection, requestID, Self.json(AgentToolList(tools: listTools(for: session))))
            }
            let grant = connection.identity.flatMap { grant(for: $0, connectionID: connection.id) }
            let tools = grant.map { AgentToolHost.tools(for: $0.level, scopes: $0.scopes) } ?? AgentToolHost.toolsBeforeGrant
            reply(connection, requestID, Self.json(AgentToolList(tools: tools.map(\.name) + Self.programTools(for: grant))))
        case (.ready, AgentControlMethod.provideInput):
            // Only the checked CLI may supply a value. This method grants no page access and has no read counterpart.
            guard acceptsOutsideClients, connection.hello?.client == .cli, connection.identity != nil, connection.sessionID == nil,
                  let input = provideInput(params) else {
                return replyError(connection, requestID, .invalidParams("Arch could not accept the input. Check the HTTPS origin and field type, or try again later."))
            }
            reply(connection, requestID, ["input": .string(input)])
        case (.ready, AgentControlMethod.toolsCall):
            if let sessionID = connection.sessionID {
                if let hook = hookCLIs[sessionID] { return callHook(hook, params: params, on: connection, requestID: requestID) }
                if let run = shellHookRuns[sessionID] { return callShellHook(run, params: params, on: connection, requestID: requestID) }
                guard let session = session(withID: sessionID) else { return closeConnection(connection) }
                return sessionCall(params, of: session, on: connection, requestID: requestID)
            }
            call(params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.taskStart) where connection.sessionID == nil:
            startTask(params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.taskStop) where connection.sessionID == nil:
            stopTask(params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.sessionsList) where connection.sessionID == nil:
            listSessions(params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.eventsSubscribe) where connection.sessionID == nil:
            subscribeEvents(params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.eventsUnsubscribe) where connection.sessionID == nil:
            unsubscribeEvents(params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.hooksList) where connection.sessionID == nil, (.ready, AgentControlMethod.hooksAdd) where connection.sessionID == nil,
             (.ready, AgentControlMethod.hooksRemove) where connection.sessionID == nil:
            hookCall(method, params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.agentRun) where connection.sessionID == nil:
            runAgent(params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.agentRun):
            runShellHookAgent(params, on: connection, requestID: requestID)
        case (.ready, AgentControlMethod.grantShow):
            // A session's connection is bound; it has no grant to show.
            let answer = connection.identity.map { answer(for: $0, connectionID: connection.id) } ?? AgentHelloAnswer(version: version, status: .bound)
            reply(connection, requestID, Self.json(answer))
        case (.ready, AgentControlMethod.grantRelease):
            guard let identity = connection.identity, let grant = grant(for: identity, connectionID: connection.id) else { return reply(connection, requestID, ["released": false]) }
            end(grant, as: .released, telling: "This client gave up its access to Arch.", except: connection.id)
            reply(connection, requestID, ["released": true])
        default:
            replyError(connection, requestID, .methodNotFound(method))
        }
    }

    /// Kept out of tool calls, settings and activity. Expiry work captures the reference alone.
    private func provideInput(_ params: AgentJSON?) -> String? {
        guard let kind = params?["kind"]?.stringValue.flatMap(AgentInputKind.init(rawValue:)),
              let origin = params?["origin"]?.stringValue.flatMap(AgentInputKind.origin),
              let value = params?["value"]?.stringValue, AgentInputKind.accepts(value),
              pendingInputs.count < 16, let random = AgentSessionTicket.make() else { return nil }
        let input = "input_" + random.text
        let deadline = ContinuousClock.now.advanced(by: .seconds(outsideApprovalWindow))
        pendingInputs[input] = PendingInput(origin: origin, kind: kind, value: value, deadline: deadline)
        Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            self?.pendingInputs[input] = nil
        }
        return input
    }

    /// Called only after the normal permission and target checks. No suspension between validation and removal.
    func takeInput(_ input: String, for url: URL, kind: AgentInputKind) -> String? {
        guard let pending = pendingInputs[input], pending.deadline > .now,
              pending.kind == kind, pending.origin == AgentInputKind.origin(of: url) else { return nil }
        return pendingInputs.removeValue(forKey: input)?.value
    }

    /// Answers `hello`: another protocol version, a ticket that binds no session, and outside access off are refused and the connection closes; otherwise the client learns its grant, or that its first call asks for one.
    private func greet(_ connection: ClientConnection, _ requestID: AgentRPCID, _ params: AgentJSON?) async {
        guard let hello = try? params?.decode(as: AgentHello.self) else {
            replyError(connection, requestID, .invalidParams("hello needs protocol, client, and version."))
            endpoint?.close(connection.id)
            return
        }
        guard hello.protocol == AgentControlProtocol.version else {
            return refuse(connection, requestID, AgentRefusal(reason: .protocolMismatch, message: "Arch speaks version \(AgentControlProtocol.version) of the control protocol, and this client version \(hello.protocol)."))
        }
        if let ticket = hello.ticket {
            return bind(connection, requestID, hello: hello, ticket: ticket)
        }
        // A shell hook's run reaches Arch only through its ticket, so a command in the run that dropped `ARCH_HOOK_TICKET`, as `env -i` does, never becomes an outside client shown as Arch's terminal.
        if let run = shellHookRun(containing: connection.peer.processID) {
            activity.record(AgentActivityEntry(date: dependencies.now(), event: .refusedPeer, sessionID: run, clientName: hello.client.rawValue,
                                               outcome: "a program in a hook's run presented no ticket"))
            return refuse(connection, requestID, AgentRefusal(reason: .ticket, message: "Programs in a hook's run reach Arch only with the run's ticket."))
        }
        guard acceptsOutsideClients else {
            return refuse(connection, requestID, AgentRefusal(reason: .outsideAccessOff, message: "Outside access is off. Turn on Allow Other Programs to Use Arch in Settings \u{25B8} Automation \u{25B8} Other Programs."))
        }
        let identify = dependencies.identify
        let processID = connection.peer.processID
        let identity: AgentClientIdentity
        do {
            identity = try await Task.detached { try identify(processID) }.value
        } catch {
            return refuse(connection, requestID, AgentRefusal(reason: .unidentified, message: "Arch could not tell which program this is."))
        }
        guard connections[connection.id] != nil else { return }
        connection.hello = hello
        connection.identity = identity
        connection.stage = .ready
        refreshClient(identity)
        updateConnectedGrants()
        reply(connection, requestID, Self.json(answer(for: identity, connectionID: connection.id)))
    }

    /// A grant shows its client as the latest connection names it, so a name that an earlier build read wrong does not stay; that it once came through a shell stays, as every program there can use the access. The next write of `agent.json` keeps it.
    private func refreshClient(_ identity: AgentClientIdentity) {
        func refreshed(_ grant: AgentGrant) -> AgentGrant? {
            guard grant.client.key == identity.key else { return nil }
            var new = grant
            (new.client.name, new.client.host, new.client.executablePath) = (identity.name, identity.host, identity.executablePath)
            new.client.reachedThroughShell = grant.client.reachedThroughShell || identity.reachedThroughShell
            return new == grant ? nil : new
        }
        for (index, grant) in settings.grants.enumerated() { if let new = refreshed(grant) { settings.grants[index] = new } }
        for (index, grant) in launchGrants.enumerated() { if let new = refreshed(grant) { launchGrants[index] = new } }
    }

    /// Builds the hello response from the client's current grant and Persona.
    private func answer(for identity: AgentClientIdentity, connectionID: UUID) -> AgentHelloAnswer {
        guard let grant = grant(for: identity, connectionID: connectionID) else { return AgentHelloAnswer(version: version, status: .noGrant) }
        let destination = toolHost().space(of: grant)
        let persona = toolHost().personaName(of: grant)
        return AgentHelloAnswer(version: version, status: .granted(AgentGrantSummary(level: grant.level, persona: persona, space: destination?.name, expiry: grant.expiry)))
    }

    /// Checks and dispatches one outside-client tool call within the connection's limits.
    private func call(_ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let identity = connection.identity else { return }
        guard let call = try? params?.decode(as: AgentToolCall.self) else {
            return replyError(connection, requestID, .invalidParams("tools/call needs a tool's name and its arguments."))
        }
        let running = connection.startCall(requestID)
        if call.name == "approval_wait" { running.waitsOn = call.arguments["approval"]?.stringValue }
        running.task = Task {
            defer { connection.endCall(running) }
            guard let grant = await grantForCall(from: connection, identity, requestID: requestID, call: running), connections[connection.id] != nil, !running.isCancelled else { return }
            beginOutsideWork(grant.id)
            defer { endOutsideWork(grant.id) }
            updateConnectedGrants()
            if usedThisLaunch.insert(grant.id).inserted { record(.firstUse, grant: grant) }
            touch(grant)
            describeInPanel(grant)
            let typedAt = lastTyping(before: call, handles: states[grant.id])
            let outcome = await runOutsideCall(call, for: grant, connectionID: connection.id, callID: running.callID)
            let result = outcome.result
            noteTabUse(by: call, result: result, handles: states[grant.id], typedAt: typedAt, program: identity.process)
            // What waits for the record, such as Relaunch, runs after the reply, so that the client receives it first.
            var afterReply: (@MainActor () -> Void)?
            if call.name == "approval_wait" {
                // A plain read: the call it waited on records its own entry and step when it ends, and holds what waits for that record for this reply.
                recordCall(outcome, of: call, for: grant, client: identity.displayName, decision: .auto)
                afterReply = outcome.waitedCall?.takeAfterRecord()
            } else if result.status == .approvalPending, let waiting = outcome.waitingCall {
                // The call goes on: it records what it did, with the user's decision, when it ends, whether or not the client calls approval_wait. An approval_wait waiting on it then runs what waits for the record after its reply; with none waiting, it runs at once.
                recordCall(outcome, of: call, for: grant, client: identity.displayName, decision: .pending)
                waiting.whenFinished { final in
                    self.noteTabUse(by: call, result: final.result, handles: self.states[grant.id], typedAt: typedAt, program: identity.process)
                    self.recordCall(final, of: call, for: grant, client: identity.displayName)
                    self.recordStep(final, of: call, for: grant)
                    waiting.runOrHold(final.afterRecord)
                }
            } else {
                recordCall(outcome, of: call, for: grant, client: identity.displayName)
                recordStep(outcome, of: call, for: grant)
                afterReply = outcome.afterRecord
            }
            // A call the client cancelled was answered then.
            if !running.isCancelled { reply(connection, requestID, Self.json(result)) }
            afterReply?()
        }
    }

    /// A client's `tools/cancel` for a call on this connection: the call stops waiting, whether on its card, which is withdrawn, on the grant sheet, which stays open for the client's next call, or on an in-app session's gates, runs no further step, ends with status `error` and code `cancelled`, which `arch-mcp` drops, and frees its slot. An `approval_wait` cancels the call it waits on too, whose card is withdrawn, so that the step never runs once the client stopped waiting for it. A call that has ended, or one of another connection, is left alone.
    private func cancelCall(_ params: AgentJSON?, on connection: ClientConnection) {
        guard let cancel = try? params?.decode(as: AgentToolCancel.self), let running = connection.cancelCall(cancel.call) else { return }
        for state in Array(states.values) + sessions.map(\.toolState) {
            for card in state.cancelCall(cancel.call, onConnection: connection.id) { approvals.end(card, because: "The client cancelled the call.") }
        }
        // Handles are the grant's, so the call waited on is one of this client's.
        if let handle = running.waitsOn, let grant = connection.identity.flatMap { grant(for: $0, connectionID: connection.id) }, let card = states[grant.id]?.cancelPendingCall(handle) {
            approvals.end(card, because: "The client cancelled the call.")
        }
        reply(connection, .number(cancel.call), Self.json(AgentToolResult(status: .error, code: "cancelled", text: "The client cancelled the call, so Arch stopped it.")))
        running.task?.cancel()
    }

    /// A call's entry in the activity log: its tool and class, the site, and the decision, the given one or else the refusal's or the outcome's.
    func recordCall(_ outcome: AgentToolHost.Outcome, of call: AgentToolCall, for grant: AgentGrant, client: String, decision given: AgentActivityEntry.Decision? = nil, privateSessionID: UUID? = nil) {
        let result = outcome.result
        let tool = AgentToolCatalog.tool(named: call.name)
        let decision = given ?? (result.status == .refused ? .refused : outcome.decision ?? .auto)
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .toolCall, grantID: grant.id, clientName: client, personaID: privateSessionID == nil ? grant.personaID : nil,
                                           tool: tool?.name, toolClass: tool?.toolClass.rawValue, site: privateSessionID == nil ? outcome.site : nil, decision: decision,
                                           rule: decision == .refused ? result.code : nil, outcome: result.status.rawValue), persisted: privateSessionID == nil)
    }

    // MARK: Agent tabs

    /// The tool host's record of a grant, made at its first call this launch.
    func state(for grant: AgentGrant) -> AgentGrantState {
        if let state = states[grant.id] { return state }
        let state = AgentGrantState()
        states[grant.id] = state
        return state
    }

    /// What the tool host keeps for an owner of agent tabs: a grant's state from its first call, or a session's own.
    private func toolState(of ownerID: UUID, tabID: UUID? = nil) -> AgentGrantState? {
        if let tabID, let run = runService?.toolAccess(of: ownerID, tabID: tabID) { return run.state }
        return states[ownerID] ?? pluginAccesses[ownerID].flatMap { $0.isCurrent() ? $0.state : nil } ?? session(withID: ownerID)?.toolState ?? runService?.toolAccess(of: ownerID)?.state
    }

    /// Who owns an agent tab, as a tool client with its kind and mode: a session, a plugin's access, or a grant.
    private func toolClient(of ownerID: UUID, tabID: UUID? = nil) -> AgentToolClient? {
        if let tabID, let run = runService?.toolAccess(of: ownerID, tabID: tabID) { return run.client }
        return session(withID: ownerID).map { AgentToolClient(session: $0, searchesHistory: false) } ?? pluginToolClient(ownerID) ?? grants.first { $0.id == ownerID }.map(AgentToolClient.init(grant:)) ?? runService?.toolAccess(of: ownerID)?.client
    }

    /// The session's extension popups whose action ran on a tab that its tab range, its shared tabs, and its agent tabs no longer reach close (docs/agents.md, Tools ▸ Plugins from agents).
    func closeUnreachedExtensionPopups(of session: AgentSession) {
        let popups = host.extensionPopupSources(of: session.id)
        guard !popups.isEmpty else { return }
        let reached = Set(toolHost().reachableUserTabs(AgentToolClient(session: session, searchesHistory: false)).map(\.id))
            .union(host.agentTabs(of: session.id).map(\.id)).union(session.handles.sharedTabIDs)
        for popup in popups where !reached.contains(popup.tab) {
            host.closeAgentTab(popup.popup)
            agentTab(popup.tab, of: session.id, didReport: .extensionPopupClosed(popup: popup.popup, reason: .outOfRange))
        }
    }

    /// What an agent tab reported, for its owner's next result and cards. Each document a session's agent tab finishes is an address the session has seen (Site scope and navigation).
    func agentTab(_ tabID: UUID, of ownerID: UUID, didReport report: AgentTabReport) {
        switch report {
        case .downloadAsked, .externalAppAsked:
            guard pluginTabIsInScope(tabID, ownerID: ownerID) else { return }
        default: break
        }
        let session = session(withID: ownerID)
        switch report {
        case .takenOver, .closed, .loaded, .addressChanged:
            if let session, session.transcript.containsRead(of: tabID) { session.objectWillChange.send() }
        default: break
        }
        if let session, !session.hasEnded, case .loaded(let url?, _) = report { session.scope.see(url) }
        let client = toolClient(of: ownerID, tabID: tabID)
        var tools = toolHost()
        // A session's cards about its pages' downloads and links to other apps wait as long as its other cards.
        if session != nil { tools.approvalWindow = sessionQuestionWindow }
        let state = toolState(of: ownerID, tabID: tabID)
        if let owner = states[ownerID] ?? pluginAccesses[ownerID].flatMap({ $0.isCurrent() ? $0.state : nil }), owner !== state {
            owner.record(.report(report), tab: tabID)
        }
        tools.tab(tabID, of: ownerID, didReport: report, state: state, client: client)
    }

    /// A file chooser of a page in an agent tab, which asks on its owner's P7 card and waits as long as the owner's other cards that a page starts. A session that has ended gives the page no file.
    private func agentTab(_ tabID: UUID, of ownerID: UUID, choosesFiles chooser: AgentFileChooser) {
        guard pluginTabIsInScope(tabID, ownerID: ownerID) else { return chooser.deny() }
        let session = session(withID: ownerID)
        if session?.hasEnded == true { return chooser.deny() }
        let client = toolClient(of: ownerID, tabID: tabID)
        var tools = toolHost()
        if session != nil { tools.approvalWindow = sessionQuestionWindow }
        tools.askAboutFileChooser(chooser, in: tabID, of: ownerID, state: toolState(of: ownerID, tabID: tabID), client: client)
    }

    /// Lets the tool host decide whether an agent tab may load this address.
    private func agentTab(_ tabID: UUID, of ownerID: UUID, mayLoad url: URL, kind: AgentLoadKind) -> Bool {
        if let access = pluginAccesses[ownerID] {
            guard access.isCurrent() else { return false }
            if let tab = host.tabs(withIDs: [tabID]).first,
               !toolHost().isInScope(tab, AgentToolClient(plugin: access)) { return false }
        }
        // The site scope holds a redirect back only in Ask Before Acting; the other modes follow it, as they open any address the agent writes.
        let session = session(withID: ownerID)
        return toolHost().tab(tabID, mayLoad: url, kind: kind, state: toolState(of: ownerID, tabID: tabID), scope: session?.mode == .askBeforeActing ? session?.scope : nil)
    }

    /// A call's step in the agent panel: the tool host's sentence for the user, or the tool and its tab, with how it ended.
    func recordStep(_ outcome: AgentToolHost.Outcome, of call: AgentToolCall, for grant: AgentGrant) {
        let handle = call.arguments["tab"]?.stringValue ?? outcome.result.structured?["tab"]?.stringValue
        let tabID = handle.flatMap { toolState(of: grant.id)?.handles.tabs.id(for: $0) }
        // The same plain sentence a session's transcript shows, in Arch's language, without handles or rule codes, saying why a step did not go through.
        let sentence = AgentStepText.sentence(for: call, result: outcome.result, hostStep: outcome.shownStep ?? outcome.step)
        panel.record(AgentStepRecord(date: dependencies.now(), sentence: sentence, tabID: tabID, tabHandle: handle, status: outcome.result.status,
                                     addressesAgents: outcome.result.structured?["addressesAgents"] == .bool(true), tool: call.name), for: grant.id)
    }

    private func reply(_ connection: ClientConnection, _ requestID: AgentRPCID, _ result: AgentJSON) {
        endpoint?.send(.result(id: requestID, result: result), to: connection.id)
    }

    private func replyError(_ connection: ClientConnection, _ requestID: AgentRPCID, _ error: AgentRPCError) {
        endpoint?.send(.error(id: requestID, error: error), to: connection.id)
    }

    /// Answers `hello` with a refusal and closes the connection after it.
    private func refuse(_ connection: ClientConnection, _ requestID: AgentRPCID, _ refusal: AgentRefusal) {
        reply(connection, requestID, Self.json(AgentHelloAnswer(version: version, status: .refused(refusal))))
        endpoint?.close(connection.id)
    }

    static func json<Value: Encodable>(_ value: Value) -> AgentJSON {
        (try? AgentJSON(encoding: value)) ?? .null
    }
}

/// Resumes a continuation once, whichever of two tasks comes first.
@MainActor private final class Once {
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

/// One accepted connection as the service sees it.
private final class ClientConnection {
    /// Where the connection is in its greeting.
    enum Stage {
        case new
        /// `hello` arrived and Arch is answering it.
        case greeting
        case ready
    }

    let id: UUID
    let peer: AgentPeer
    var stage = Stage.new
    var hello: AgentHello?
    /// An outside client's identity; nil for a session's connection.
    var identity: AgentClientIdentity?
    /// The in-app session whose ticket the connection presented.
    var sessionID: UUID?
    var runningCalls = 0
    /// The calls that run on the connection by their request ID, which a client's `tools/cancel` names.
    private var calls: [AgentRPCID: ConnectionCall] = [:]

    init(id: UUID, peer: AgentPeer) {
        self.id = id
        self.peer = peer
    }

    /// A call takes one of the connection's slots until it ends or the client cancels it.
    func startCall(_ requestID: AgentRPCID) -> ConnectionCall {
        let call = ConnectionCall(requestID: requestID)
        runningCalls += 1
        calls[requestID] = call
        return call
    }

    /// Frees the call's slot unless `tools/cancel` freed it.
    func endCall(_ call: ConnectionCall) {
        guard !call.isCancelled else { return }
        runningCalls -= 1
        if calls[call.requestID] === call { calls[call.requestID] = nil }
    }

    func cancelCalls() {
        for call in calls.values {
            call.isCancelled = true
            call.task?.cancel()
        }
        calls.removeAll()
        runningCalls = 0
    }

    /// The running call that `tools/cancel` names, marked cancelled with its slot freed, or nil once it has ended.
    func cancelCall(_ callID: Int) -> ConnectionCall? {
        guard let call = calls.removeValue(forKey: .number(callID)), !call.isCancelled else { return nil }
        call.isCancelled = true
        runningCalls -= 1
        return call
    }
}

/// One `tools/call` on a connection, which its client may cancel.
private final class ConnectionCall {
    /// The call's JSON-RPC request ID, by which the connection tracks it.
    let requestID: AgentRPCID
    /// The request ID, when it is a number, as `tools/cancel` names calls.
    let callID: Int?
    var task: Task<Void, Never>?
    var isCancelled = false
    /// For `approval_wait`, the handle of the call it waits on, which the client's `tools/cancel` of it cancels too.
    var waitsOn: String?

    init(requestID: AgentRPCID) {
        self.requestID = requestID
        if case .number(let number) = requestID { callID = number } else { callID = nil }
    }
}

extension AIFeature {
    /// Agent Tasks (docs/agents.md, Model choice and fallbacks): sessions the user starts, whose page data reaches the model only as tool results that Arch checks. Its route lists only models that can run a session.
    public static let agent = AIFeature(id: .agent, name: localized("Agent Tasks"),
                                        summary: localized("Runs browser sessions on your connected model with Arch’s tools and permissions."),
                                        trigger: .user, data: AIDataScope(kinds: [.page, .selection, .file], keepsToAISites: false), requirements: [.agent])
}

// MARK: - Shell hook runs

/// A shell hook run's access to Arch through `arch-cli` (`docs/hooks.md`, Shell scripts ▸ Acting): the run's ticket, which the script's environment carries as `ARCH_HOOK_TICKET`, binds a connection only from the run's script process or its descendants, and only while the run lasts. The socket listens meanwhile, as for an in-app session on a CLI. `Hooks` runs the scripts and answers their calls; `AgentService` keeps the tickets and binds the connections.
@MainActor
public protocol AgentHookRunChannel: AnyObject {
    /// Opens the run's access and returns its ticket: its connections list `tools`, `call` answers each of their calls to one of them, and `agentRun` answers their `agent/run` under the hook's grant, feature, and run tabs (`docs/hooks.md`, arch-cli agent run and rename), whose answer names each renamed tab by its handle in `handles`, the run tabs' handles; without `agentRun`, `agent/run` is refused. Nil when Arch could not make a ticket; the run then does not start.
    func openHookRun(_ run: UUID, tools: [String], handles: [UUID: String], call: @escaping @MainActor (AgentToolCall) async -> AgentToolResult,
                     agentRun: (@MainActor ([String: AgentJSON]) async -> AgentRunResult)?) -> String?
    /// The run's script process started; connections bind only from it and its descendants.
    func hookRun(_ run: UUID, didStart processID: pid_t)
    /// The run ended: its ticket binds nothing more, and its connections close.
    func closeHookRun(_ run: UUID)
}

/// A shell hook run as the service keeps it.
@MainActor
private final class ShellHookRunAccess {
    let ticket: AgentSessionTicket
    let tools: [String]
    let call: @MainActor (AgentToolCall) async -> AgentToolResult
    /// The run's `agent/run`, when its hook may start agent runs.
    let agentRun: (@MainActor ([String: AgentJSON]) async -> AgentRunResult)?
    /// The run tabs' handles, by which `agent/run`'s answer names the tabs it renamed.
    let handles: [UUID: String]
    /// The script process, as it was right after it started.
    var process: AgentProcessRecord?

    init?(tools: [String], handles: [UUID: String] = [:], call: @escaping @MainActor (AgentToolCall) async -> AgentToolResult,
         agentRun: (@MainActor ([String: AgentJSON]) async -> AgentRunResult)? = nil) {
        guard let ticket = AgentSessionTicket.make() else { return nil }
        self.ticket = ticket
        self.tools = tools
        self.handles = handles
        self.call = call
        self.agentRun = agentRun
    }
}

extension AgentService {
    /// The shell hook run whose script process is the peer or one of its ancestors, by process ID and start time.
    func shellHookRun(containing processID: pid_t) -> UUID? {
        shellHookRuns.first { _, access in
            access.process.map { AgentProcessAncestry.isProcess(processID, descendedFrom: $0, records: dependencies.processRecord) } ?? false
        }?.key
    }
}

extension AgentService: AgentHookRunChannel {
    public func openHookRun(_ run: UUID, tools: [String], handles: [UUID: String], call: @escaping @MainActor (AgentToolCall) async -> AgentToolResult,
                            agentRun: (@MainActor ([String: AgentJSON]) async -> AgentRunResult)?) -> String? {
        guard let access = ShellHookRunAccess(tools: tools, handles: handles, call: call, agentRun: agentRun) else { return nil }
        shellHookRuns[run] = access
        if endpoint == nil { updateListening() }
        return access.ticket.text
    }

    public func hookRun(_ run: UUID, didStart processID: pid_t) {
        shellHookRuns[run]?.process = dependencies.processRecord(processID)
    }

    public func closeHookRun(_ run: UUID) {
        guard shellHookRuns.removeValue(forKey: run) != nil else { return }
        for connection in connections.values where connection.sessionID == run { endpoint?.close(connection.id) }
        if !acceptsOutsideClients, !sessionsNeedChannel, hookCLIs.isEmpty, shellHookRuns.isEmpty { updateListening() }
    }
}

extension AgentService: AgentEndpointDelegate {
    func endpoint(_ endpoint: AgentEndpoint, didAccept connection: UUID, peer: AgentPeer) {
        guard endpoint === self.endpoint else { return }
        connections[connection] = ClientConnection(id: connection, peer: peer)
    }

    func endpoint(_ endpoint: AgentEndpoint, connection id: UUID, didReceive message: AgentRPCMessage) {
        guard endpoint === self.endpoint, let connection = connections[id] else { return }
        handle(message, on: connection)
    }

    func endpoint(_ endpoint: AgentEndpoint, didClose connection: UUID) {
        guard endpoint === self.endpoint else { return }
        dropConnection(connection, because: Self.clientLeft)
        updateConnectedGrants()
    }

    func endpoint(_ endpoint: AgentEndpoint, didRefusePeer name: String, reason: String) {
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .refusedPeer, clientName: name, outcome: reason))
    }
}

// MARK: - Outside programs

extension AgentService {
    /// The session's bus, whose events reach the grants with Watch Browser Events through the outside view (`docs/hooks.md`, Outside programs). The app shell attaches it once both exist.
    public func attach(events bus: BrowserEventBus) {
        outsidePrograms.busSubscription?.cancel()
        outsidePrograms.busSubscription = bus.subscribe(BrowserEventFilter(tabKinds: Set(BrowserTabKind.allCases))) { [weak self] event in self?.deliver(event) }
    }

    /// Private events reach only plugin instances running in that private session.
    public func attachPrivateEvents(_ bus: BrowserEventBus) {
        privatePluginEvents?.cancel()
        privatePluginEvents = bus.subscribe(BrowserEventFilter(tabKinds: Set(BrowserTabKind.allCases))) { [weak self] event in
            self?.deliverPluginEvent(event, isPrivate: true)
        }
    }

    /// The tools of outside programs beside the tool host's: `watch_events` with Watch Browser Events, and before a grant, since the grant sheet may allow it.
    static func programTools(for grant: AgentGrant?) -> [String] {
        [AgentToolCatalog.renameTab.name] + (grant.map { $0.scopes.watchEvents } ?? true ? [AgentToolCatalog.watchEvents.name] : []) + [AgentToolCatalog.proposeHook.name]
    }

    /// Records the event in each watching grant's buffer and queues it for that grant's subscriptions that take it. While outside access is off, no grant records anything.
    private func deliver(_ event: BrowserEvent) {
        deliverPluginEvent(event)
        guard acceptsOutsideClients else { return }
        // A grant whose time is up gets nothing more, also before the next expiry check ends it.
        let isInForce = grantsInForce()
        for grant in grants where grant.scopes.watchEvents && isInForce(grant) {
            let buffer = outsidePrograms.buffer(for: grant.id)
            let reader = AgentEventReader(grant: grant, state: state(for: grant), buffer: buffer, ownTabs: Set(host.agentTabs(of: grant.id).map(\.id)), personaID: event.personaID,
                                          allowsPlace: { [host] persona, space in grant.allows(persona: persona, space: space, in: host) })
            guard let view = reader.view(of: event) else {
                buffer.passed(event.sequence)
                continue
            }
            let buffered = AgentBufferedEvent(event: event, view: view)
            buffer.append(buffered)
            for (connectionID, events) in outsidePrograms.subscriptions where events.grantID == grant.id {
                events.enqueue(buffered)
                scheduleFlush(of: connectionID, events)
            }
        }
    }

    /// `events/subscribe`: asks for a grant first, as a tool call does, needs Watch Browser Events, checks the filter against the grant's Persona, and answers with the subscription and the last sequence before replaying the buffered events after `after`.
    private func subscribeEvents(_ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let identity = connection.identity else { return }
        guard let subscribe = try? (params ?? .object([:])).decode(as: AgentEventSubscribe.self) else {
            return replyError(connection, requestID, .invalidParams("events/subscribe takes a filter object and an optional after."))
        }
        connection.runningCalls += 1
        Task {
            defer { connection.runningCalls -= 1 }
            guard let grant = await grantForCall(from: connection, identity, requestID: requestID), connections[connection.id] != nil else { return }
            guard grant.scopes.watchEvents else {
                return replyError(connection, requestID, Self.noGrantError("This client's grant does not include Watch Browser Events. Turn it on in the program's access in Settings \u{25B8} Automation \u{25B8} Other Programs."))
            }
            let match: AgentEventMatch
            switch AgentEventMatch.make(subscribe.filter, spaces: eventSpaces(grant.allowedSpaces(in: host))) {
            case .success(let made): match = made
            case .failure(let error): return replyError(connection, requestID, error)
            }
            let events = outsidePrograms.subscriptions[connection.id] ?? AgentConnectionEvents(grantID: grant.id)
            guard events.grantID == grant.id else {
                return replyError(connection, requestID, .invalidRequest("This connection's subscriptions belong to another grant."))
            }
            outsidePrograms.subscriptions[connection.id] = events
            let id = events.add(match)
            if usedThisLaunch.insert(grant.id).inserted { record(.firstUse, grant: grant) }
            touch(grant)
            let buffer = outsidePrograms.buffer(for: grant.id)
            reply(connection, requestID, Self.json(AgentEventSubscription(subscription: id, sequence: buffer.lastSequence)))
            guard let after = subscribe.after else { return }
            for buffered in buffer.events(after: after, matching: { match.matches($0.event) }) {
                events.enqueue(buffered.view, for: id)
            }
            scheduleFlush(of: connection.id, events)
        }
    }

    /// Removes the numbered event subscription from this connection and replies with its result.
    private func unsubscribeEvents(_ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard case .number(let number)? = params?["subscription"], let id = Int(exactly: number) else {
            return replyError(connection, requestID, .invalidParams("events/unsubscribe takes the subscription's number."))
        }
        reply(connection, requestID, ["unsubscribed": .bool(outsidePrograms.subscriptions[connection.id]?.remove(id) ?? false)])
    }

    /// Writes the connection's queued events after the current event has reached every subscriber, in their arrival order.
    private func scheduleFlush(of connectionID: UUID, _ events: AgentConnectionEvents) {
        guard !events.flushScheduled else { return }
        events.flushScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let events = self.outsidePrograms.subscriptions[connectionID] else { return }
                events.flushScheduled = false
                let queued = events.queue
                events.queue = []
                for item in queued {
                    self.endpoint?.send(.notification(method: AgentControlMethod.eventNotification, params: ["subscription": .number(Double(item.subscription)), "event": item.view]), to: connectionID)
                }
            }
        }
    }

    /// A grant ended: its events go, and the hooks its program added pause unless the identity has another grant in force.
    private func programGrantDidEnd(_ grantID: UUID) {
        outsidePrograms.grantDidEnd(grantID)
        grantsInForceDidChange()
    }

    /// Tells the hook registry which identities have a grant in force, once `agent.json` was checked, so that the hooks of a program whose grant ended pause with `grantEnded`.
    func grantsInForceDidChange() {
        guard canChangeSettings, let hookRegistrar else { return }
        hookRegistrar.grantsDidChange(inForce: Set(grants.filter(grantsInForce()).map(\.client.key)))
    }

    /// Hook reads follow the grant; adding and removing refuse Read Only, ask in Ask Before Acting, and run directly in automatic modes.
    private func hookCall(_ method: String, _ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let identity = connection.identity else { return }
        // The connection's close cancels the call, which closes an open proposal sheet unanswered.
        let running = connection.startCall(requestID)
        running.task = Task {
            defer { connection.endCall(running) }
            guard let grant = await grantForCall(from: connection, identity, requestID: requestID, call: running), connections[connection.id] != nil, !running.isCancelled else { return }
            guard let registrar = hookRegistrar else {
                return replyError(connection, requestID, .internalError("Arch cannot reach its hooks now."))
            }
            touch(grant)
            switch method {
            case AgentControlMethod.hooksList:
                var hooks = registrar.hooks(addedBy: identity.key)
                // A last run's time would tell when the user visited the hook's sites, which only Watch Browser Events shows.
                if !grant.scopes.watchEvents { hooks = hooks.map { var hook = $0; hook.lastRun = nil; return hook } }
                reply(connection, requestID, Self.json(AgentHookListing(hooks: hooks)))
            case AgentControlMethod.hooksRemove:
                guard let text = params?["hook"]?.stringValue, let id = UUID(uuidString: text) else {
                    return replyError(connection, requestID, .invalidParams("hooks/remove takes the hook's ID, as hooks list shows it."))
                }
                guard AgentModeVerdict.standard(grant.level) != .refuses else {
                    return replyError(connection, requestID, Self.noGrantError("Read Only does not remove hooks."))
                }
                guard let hook = registrar.hooks(addedBy: identity.key).first(where: { $0.id == id }) else {
                    return reply(connection, requestID, ["removed": false])
                }
                if AgentModeVerdict.standard(grant.level) == .asks {
                    let tools = toolHost(connectionID: connection.id)
                    let now = dependencies.now()
                    var card = AgentApproval(ownerID: grant.id, clientName: identity.displayName, isOutsideClient: true, kind: .step,
                                             isSensitive: false, offers: [.allowOnce, .deny], action: "Remove the hook \u{201C}\(hook.name)\u{201D}",
                                             connectionID: connection.id, createdAt: now, deadline: now.addingTimeInterval(tools.approvalWindow))
                    card.displayAction = localized("Remove the hook \u{201C}\(hook.name)\u{201D}")
                    card.modeDecides = AgentModeVerdict.standard
                    let answer = await tools.request(card, for: AgentToolClient(grant: grant))
                    guard connections[connection.id] != nil, !running.isCancelled else { return }
                    guard answer.allows else {
                        return replyError(connection, requestID, Self.noGrantError("The hook was not removed because its approval was not granted."))
                    }
                }
                var currentGrant = self.grant(for: identity, connectionID: connection.id)
                currentGrant?.lastUsedAt = grant.lastUsedAt
                // Another connection of the program may have refreshed its name and app.
                currentGrant?.client = grant.client
                guard currentGrant == grant else {
                    return replyError(connection, requestID, Self.noGrantError("The client's grant changed before the hook could be removed. Try again."))
                }
                do {
                    reply(connection, requestID, ["removed": .bool(try registrar.remove(id, addedBy: identity.key))])
                } catch {
                    replyError(connection, requestID, .internalError("Arch could not remove the hook: \(error.localizedDescription)"))
                }
            default:
                guard let add = try? params?.decode(as: AgentHookAdd.self) else {
                    return replyError(connection, requestID, .invalidParams("hooks/add takes the hook's name, event, filter, script, permissions, and agent options."))
                }
                let answer = await proposeHook(add, registrar: registrar, grant: grant, waiting: { [weak self] in
                    self?.endpoint?.send(.notification(method: AgentControlMethod.progressNotification, params: ["call": requestID.json, "message": "Waiting for your approval in Arch\u{2026}"]), to: connection.id)
                }, propose: { proposal in
                    await registrar.propose(proposal, from: identity, grant: grant)
                })
                guard connections[connection.id] != nil, !running.isCancelled else { return }
                reply(connection, requestID, Self.json(answer))
            }
        }
    }

    /// Checks a proposal against its grant, within the grant's Persona and spaces, and returns the registrar's answer as `hooks/add` and `propose_hook` report it. `waiting` runs once the proposal passed the checks, before the registrar adds it or shows the sheet.
    func proposeHook(_ add: AgentHookAdd, registrar: any AgentHookRegistrar, grant: AgentGrant, spaces: [AgentEventSpace]? = nil, waiting: () -> Void = {},
                     propose: (AgentHookProposal) async -> AgentHookDecision) async -> AgentHookAddResult {
        guard AgentModeVerdict.standard(grant.level) != .refuses else { return AgentHookAddResult(status: .refused, message: "Read Only does not add hooks.") }
        do {
            let proposal = try AgentHookProposal.make(add, grant: grant, spaces: spaces ?? eventSpaces(grant.allowedSpaces(in: host)))
            if AgentModeVerdict.standard(grant.level) == .asks { waiting() }
            switch await propose(proposal) {
            case .added(let id): return AgentHookAddResult(status: .added, hook: id)
            case .declined(let reason): return AgentHookAddResult(status: .declined, message: reason)
            case .refused(let reason): return AgentHookAddResult(status: .refused, message: reason)
            }
        } catch {
            return AgentHookAddResult(status: .refused, message: (error as? AgentHookRefusal)?.message ?? "\(error)")
        }
    }

    /// `propose_hook`'s result: `ok` with the hook's ID once added, `denied` when the user did not allow it, `refused` with the rule's sentence.
    static func proposeHookResult(_ answer: AgentHookAddResult) -> AgentToolResult {
        switch answer.status {
        case .added:
            return AgentToolResult(status: .ok, text: "Arch added the hook. It runs from now on.", structured: ["hook": .string(answer.hook?.uuidString ?? "")])
        case .declined:
            return AgentToolResult(status: .denied, text: answer.message ?? "The user did not allow the hook.")
        case .refused:
            return AgentToolResult(status: .refused, code: "hookRefused", text: answer.message ?? "Arch refused the hook.")
        }
    }

    /// An outside client's `propose_hook`, as `hooks/add` with the client's identity and grant.
    private func proposeHookCall(_ call: AgentToolCall, for grant: AgentGrant) async -> AgentToolHost.Outcome {
        if let problem = AgentToolHost.problem(with: call.arguments, for: AgentToolCatalog.proposeHook) { return AgentToolHost.error("invalidArguments", problem) }
        guard let registrar = hookRegistrar else { return AgentToolHost.error("notAvailable", "Arch cannot reach its hooks now.") }
        let add: AgentHookAdd
        do { add = try AgentHookAdd.fromToolArguments(call.arguments) } catch { return AgentToolHost.error("invalidArguments", error.message) }
        // Read Only answers as for every tool it refuses; `hooks/add` keeps the proposal's own answer (docs/agents.md, Results).
        guard AgentModeVerdict.standard(grant.level) != .refuses else { return AgentToolHost.Outcome(result: AgentPolicy.readOnlyRefusal) }
        let answer = await proposeHook(add, registrar: registrar, grant: grant, propose: { proposal in
            await registrar.propose(proposal, from: grant.client, grant: grant)
        })
        return AgentToolHost.Outcome(result: Self.proposeHookResult(answer))
    }

    /// An outside client's call: `watch_events` reads the grant's event buffer here, with the tool host's argument check and daily count, and every other tool, `rename_tab` with P19's card among them, runs in the tool host.
    private func runOutsideCall(_ call: AgentToolCall, for grant: AgentGrant, connectionID: UUID, callID: Int?) async -> AgentToolHost.Outcome {
        if call.name == AgentToolCatalog.proposeHook.name { return await proposeHookCall(call, for: grant) }
        if let watched = await runGrantWatchTool(call, for: grant) { return watched }
        guard call.name == AgentToolCatalog.watchEvents.name else {
            return await toolHost(connectionID: connectionID, callID: callID).run(call, for: grant, state: state(for: grant))
        }
        if let problem = AgentToolHost.problem(with: call.arguments, for: AgentToolCatalog.watchEvents) { return AgentToolHost.error("invalidArguments", problem) }
        guard grant.scopes.watchEvents else {
            return AgentToolHost.Outcome(result: AgentToolResult(status: .refused, code: "eventsScope", text: "This client's grant does not include Watch Browser Events, so it cannot watch events."))
        }
        return await AgentToolHost.watchEvents(call.arguments, buffer: outsidePrograms.buffer(for: grant.id))
    }
}

// MARK: - Outside programs' runs

extension AgentService {
    /// `agent/run` from an outside client with Start Agent Tasks, asked for a grant first as a tool call is: one run under `agentRun` with `AgentRunGrant.forClient(_:)`, recorded with its model and outcome in the activity log, whose tool calls the runner records too. The client's connection closing cancels it.
    private func runAgent(_ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let identity = connection.identity else { return }
        guard case .object(let fields)? = params else { return replyError(connection, requestID, .invalidParams("agent/run takes the run's options as one object.")) }
        let running = connection.startCall(requestID)
        running.task = Task {
            defer { connection.endCall(running) }
            guard let grant = await grantForCall(from: connection, identity, requestID: requestID, call: running), connections[connection.id] != nil, !running.isCancelled else { return }
            beginOutsideWork(grant.id)
            defer { endOutsideWork(grant.id) }
            guard grant.scopes.startTasks else {
                return replyError(connection, requestID, Self.noGrantError("This client's grant does not include Start Agent Tasks. Turn it on in the program's access in Settings \u{25B8} Automation \u{25B8} Other Programs."))
            }
            if usedThisLaunch.insert(grant.id).inserted { record(.firstUse, grant: grant) }
            touch(grant)
            endpoint?.send(.notification(method: AgentControlMethod.progressNotification, params: ["call": requestID.json, "message": "The agent runs in Arch\u{2026}"]), to: connection.id)
            let runID = UUID()
            let result = await outsideRun(fields, for: grant, identity: identity, run: runID)
            if fields["record"] != .string(AgentRunRecord.none.rawValue) {
                activity.record(AgentActivityEntry(date: dependencies.now(), event: .agentRun, grantID: grant.id, clientName: identity.displayName, personaID: grant.personaID,
                                                   decision: result.status == .refused ? .refused : .auto, rule: result.status == .refused ? result.code : nil, outcome: result.status.rawValue,
                                                   model: result.model.map { "\($0.provider.rawValue)/\($0.model)" }, runID: runID))
            }
            guard !running.isCancelled, connections[connection.id] != nil else { return }
            reply(connection, requestID, clientJSON(of: result, for: grant))
        }
    }

    /// An outside run's result as its client reads it: each renamed tab by the client's handle, never by Arch's identifier.
    func clientJSON(of result: AgentRunResult, for grant: AgentGrant) -> AgentJSON {
        let state = state(for: grant)
        return Self.json(of: result) { state.handles.tabs.handle(for: $0) }
    }

    /// A run's result as its caller reads it: each renamed tab by the caller's handle for it, never by Arch's identifier, and a tab the caller has no handle for left out.
    static func json(of result: AgentRunResult, handle: (UUID) -> String?) -> AgentJSON {
        guard case .object(var fields) = json(result) else { return json(result) }
        fields["actions"] = .array(result.actions.compactMap { action in
            switch action {
            case .renamedTab(let tab, let name): return handle(tab).map { ["renamedTab": ["tab": .string($0), "name": .string(name)]] }
            }
        })
        return .object(fields)
    }

    /// `agent/run` on a shell hook run's connection: the run's handler runs it under the hook's grant, feature, and run tabs, or refuses it with -32601 when the hook may start no agent runs, and the answer names each renamed tab by its run handle, as `arch-cli rename` inside the run names it. The run's end cancels it.
    private func runShellHookAgent(_ params: AgentJSON?, on connection: ClientConnection, requestID: AgentRPCID) {
        guard let id = connection.sessionID, let run = shellHookRuns[id], let agentRun = run.agentRun else {
            return replyError(connection, requestID, .methodNotFound(AgentControlMethod.agentRun))
        }
        guard case .object(let fields)? = params else { return replyError(connection, requestID, .invalidParams("agent/run takes the run's options as one object.")) }
        let running = connection.startCall(requestID)
        running.task = Task {
            defer { connection.endCall(running) }
            let result = await agentRun(fields)
            guard !running.isCancelled, connections[connection.id] != nil else { return }
            reply(connection, requestID, Self.json(of: result) { run.handles[$0] })
        }
    }

    /// The run of an outside client's options: its tabs by the client's handles, or else every agent tab of the client and tab shared with it, the Standard tier, Keep Activity Only, tab access `title` with `rename_tab` or `page` with the read tools too, and the program's label. Each run tab's document is the address it has committed, as for `rename_tab`, so a tab that loads another address joins no run until the load commits; the shared tabs the user let the client rename on P19's card rename in the run too.
    func outsideRun(_ given: [String: AgentJSON], for grant: AgentGrant, identity: AgentClientIdentity, run: UUID, plugin: AgentPluginAccess? = nil) async -> AgentRunResult {
        func refused(_ code: String, _ message: String) -> AgentRunResult { AgentRunResult(status: .refused, code: code, message: message) }
        var fields = given
        let state = plugin?.state ?? state(for: grant)
        let privateID = plugin?.privateSessionID
        let client = plugin.map(AgentToolClient.init(plugin:)) ?? AgentToolClient(grant: grant)
        let tools = toolHost()
        let own = host.agentTabs(of: grant.id).filter { tools.isInScope($0, client) }
        let shared = (plugin != nil || grant.level == .alwaysAllow
            ? tools.userTabs(for: client)
            : host.tabs(withIDs: Set(state.handles.sharedTabIDs)).filter { $0.agentOwnerID == nil })
            .filter { tools.isInScope($0, client) }
        let reachable = own + shared
        var ids = reachable.map(\.id)
        if let value = fields.removeValue(forKey: "tabs") {
            guard case .array(let items) = value else { return refused("invalidArguments", "tabs takes a list of this client's tab handles, such as [\"t1\"].") }
            ids = []
            for item in items {
                guard let handle = item.stringValue, let id = state.handles.tabs.id(for: handle) else { return refused("tabNotFound", "This client has no tab \(item.stringValue ?? "").") }
                guard reachable.contains(where: { $0.id == id }) else { return refused(AgentRule.p17.rawValue, AgentPolicy.entry(.p17).sentence) }
                if !ids.contains(id) { ids.append(id) }
            }
        }
        guard !ids.isEmpty else { return refused("noTab", "This client has no agent tab or shared tab to run on. Open one with open_tab first.") }
        let page = fields["tabAccess"] == .string(AgentRunTabAccess.page.rawValue)
        fields["tabAccess"] = fields["tabAccess"] ?? .string(AgentRunTabAccess.title.rawValue)
        // `rename_tab` is offered in every mode: the grant at each call decides it, so Read Only refuses it until the user raises the level.
        let defaultTools = page ? [AgentToolCatalog.renameTab.name, "read_text", "snapshot"] : [AgentToolCatalog.renameTab.name]
        fields["tools"] = fields["tools"] ?? .array(defaultTools.map(AgentJSON.string))
        fields["record"] = fields["record"] ?? .string(AgentRunRecord.activity.rawValue)
        fields["model"] = fields["model"] ?? ["tier": .string(AIModelTier.standard.rawValue)]
        guard let options = try? AgentJSON.object(fields).decode(as: AgentRunOptions.self) else {
            return refused("invalidArguments", "agent/run takes prompt, and optionally model, tabAccess, tools, record, limits, tabs, and dryRun, as arch.agent.run does.")
        }
        let naming = host as? AgentTabNaming
        var documents: [UUID: URL] = [:]
        var documentIDs: [UUID: UUID] = [:]
        for tab in reachable where ids.contains(tab.id) {
            // A name belongs to the document the tab has committed; the runner leaves out a tab whose shown address differs, as while it loads another address. A host that gives no names has no committed address to bind.
            guard let url = naming.map({ $0.committedAddress(ofTab: tab.id) }) ?? tab.url else { continue }
            documents[tab.id] = url
            documentIDs[tab.id] = tab.documentID
        }
        var request = AgentRunRequest(options: options, tabs: ids, allowedTabs: Set(reachable.map(\.id)), documents: documents, documentIDs: documentIDs, knownProviders: nil,
                                      origin: .outsideClient(grant: grant.id, run: run), promptSource: .program(name: identity.displayName), feature: .agentRun, grant: .forClient(grant))
        // The run follows the grant as it is now, by its id: raising or lowering its level or scopes and the user's edits to its places apply to the run's next call, since the run offers every tool a grant can hold (`AgentRunGrant.forClient(_:)`) and the live grant decides each call; the program's other calls that mark it used leave the run going, and only its end ends the run.
        let liveGrant: @MainActor @Sendable () -> AgentGrant? = { [weak self] in self?.grants.first { $0.id == grant.id } }
        let liveClient: @MainActor @Sendable () -> AgentToolClient? = {
            if let plugin { return plugin.isCurrent() ? AgentToolClient(plugin: plugin) : nil }
            return liveGrant().map(AgentToolClient.init(grant:))
        }
        request.isCurrent = { liveClient() != nil }
        request.makeToolClient = { liveClient() }
        request.actingSharedTabs = state.handles.actingSharedTabIDs.intersection(ids)
        request.currentTabAccess = { [weak self] tab in
            guard let self, let client = liveClient() else { return .notTheClients }
            return self.toolHost().access(to: tab, client, state: plugin?.state ?? self.state(for: grant))
        }
        request.browserGrant = grant
        request.snapshotValues = { [weak self] arguments, tab, _ in
            guard let self, let client = liveClient() else { return (false, AgentToolHost.ended.result) }
            let liveState = plugin?.state ?? self.state(for: grant)
            let handle = liveState.handles.tabs.handle(for: tab.id)
            let resolved = await self.toolHost().revealValues(arguments, tab: tab, handle: handle, client: client, state: liveState, box: nil)
            guard liveClient() != nil else { return (false, AgentToolHost.ended.result) }
            switch resolved {
            case .value(let reveal): return (reveal, nil)
            case .outcome(let failure): return (false, failure.result)
            }
        }
        request.privateSessionID = privateID
        if privateID != nil {
            request.options.record = .none
            request.grant.minimumRecord = .none
            request.grant.maximumRecord = .none
        }
        request.sharedTabs = Set(shared.map(\.id)).intersection(ids)
        request.renamingSharedTabs = state.handles.renamingSharedTabIDs.intersection(request.sharedTabs)
        if grant.level == .alwaysAllow || (plugin?.record.choice.level == .actInAllTabs && plugin?.record.choice.approvals == .automatic) {
            request.renamingSharedTabs = request.sharedTabs
        }
        if !options.dryRun, options.tools.contains(AgentToolCatalog.renameTab.name), AgentModeVerdict.standard(grant.level) != .refuses,
           plugin?.record.choice.approvals == .ask || (grant.level == .askBeforeActing && !request.sharedTabs.isSubset(of: request.renamingSharedTabs)) {
            let now = dependencies.now()
            var card = AgentApproval(ownerID: grant.id, clientName: identity.displayName, isOutsideClient: true, kind: .step,
                                     rules: [.p19], isSensitive: false, offers: [.allowOnce, .deny],
                                     action: "Let this agent run rename the tabs it reaches", createdAt: now, deadline: now.addingTimeInterval(tools.approvalWindow))
            card.displayAction = localized("Let this agent run rename the tabs it reaches")
            // The grant's level decides as when the run starts: Read Only asks nothing and the run renames nothing, Ask Before Acting asks, and the other levels rename without asking.
            card.modeDecides = AgentModeVerdict.standard
            let answer = await tools.request(card, for: client)
            if case .refused = answer, !Task.isCancelled, client.isCurrent {
                // Lowered to Read Only while the card waited: the run starts as a Read Only grant's run would, renaming nothing.
            } else {
                guard answer.allows, !Task.isCancelled, client.isCurrent else {
                    return refused("approvalDenied", "The agent run was not started because its approval was not granted.")
                }
                request.renamingSharedTabs = request.sharedTabs
            }
        }
        let personas = grant.allowedPersonas(in: host).filter { persona in
            let spaces = Set(host.spaces(in: persona.id).map(\.id))
            return reachable.contains { tab in
                ids.contains(tab.id) && (tab.spaceID.map(spaces.contains) ?? host.userTabs(in: persona.id).contains { $0.id == tab.id })
            }
        }
        let personaID = privateID ?? personas.first?.id ?? grant.personaID
        return await runs.run(request, personaID: personaID) { id, name, document, applying in
            naming?.suggestName(name, forTab: id, showing: document, byGrant: grant.id, applying: applying) ?? false
        }
    }
}
