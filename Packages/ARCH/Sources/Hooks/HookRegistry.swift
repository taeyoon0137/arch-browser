// The hook registry (`docs/hooks.md`, Hook registry) stores hooks from `hooks.json` and matches browser events to them.
// It runs each match after the AI hook center's hooks for the same event, as a step in the shared scheduler.
// It starts every match at once, skips a hook's own effects, applies the runs a day the user set, and keeps pauses and the run log.
// A `HookScriptRunning` runs the script; the registry does not run an agent itself.
import Agent
import AgentControl
import AI
import Combine
import Events
import Foundation

// MARK: - The browser side and the runners

/// The browser side the registry needs, which `Browsing` provides.
@MainActor
public protocol HookBrowserHost: AnyObject {
    /// Every Persona with its spaces, in the session's order, for filters and their names.
    var places: [HookPersonaPlaces] { get }
    /// The tab as the bus would describe it now, or nil once it is gone.
    func tab(_ id: UUID) -> BrowserTabRef?
    /// The Persona's open tabs in sidebar order, never agent tabs. A run's tabs are those of them its hook's filter covers (`docs/hooks.md`, Run tabs).
    func tabs(inPersona id: UUID) -> [BrowserTabRef]
    /// A listed tab's shown name and committed address, which while its `tabClosed` is delivered are the closing tab's last ones; nil once the tab is gone. The registry asks only at a close and for a test that treats an open tab as closed.
    func closingTab(_ id: UUID) -> AgentRunClosedTab?
    /// Places whose private-window settings apply to this isolated session; nil for a regular Persona.
    func privatePlaces(in sessionID: UUID) -> Set<BrowserPlace>?
    /// Set by the registry; called after Personas or spaces change.
    var placesDidChange: (() -> Void)? { get set }
}

extension HookBrowserHost {
    public func privatePlaces(in sessionID: UUID) -> Set<BrowserPlace>? { nil }
}

/// A Persona and its spaces, which filters name as "Persona" and "Persona / Space".
public struct HookPersonaPlaces: Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var spaces: [HookSpace]

    public init(id: UUID, name: String, spaces: [HookSpace]) {
        self.id = id
        self.name = name
        self.spaces = spaces
    }
}

/// A space in a Persona, named by hook place filters.
public struct HookSpace: Hashable, Sendable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// Runs one script for one event. The JavaScript and shell runners conform.
@MainActor
public protocol HookScriptRunning: AnyObject {
    /// Runs the invocation's script until it ends, its deadline passes, or `cancel(run:)` stops it.
    func run(_ invocation: HookInvocation) async -> HookRunOutcome
    func cancel(run: UUID)
    /// The end of what the run's script wrote to standard error, once, after the run returned; nil for a runner without one.
    func takeErrorOutput(of run: UUID) -> String?
}

extension HookScriptRunning {
    public func takeErrorOutput(of run: UUID) -> String? { nil }
}

/// One run of a hook's script.
public struct HookInvocation: Sendable {
    public var hook: Hook
    public var run: UUID
    /// The event's Persona, used as the default place for new tabs.
    public var personaID: UUID
    /// The event in the hook's script view: addresses and download details with `tabs`, from any site, one excluded from AI included.
    public var event: BrowserEventScriptView
    /// What the run's actions carry: the run, and the triggering event's hook chain followed by the hook (Loop protection).
    public var cause: BrowserEventCause
    /// The hook's timeout from the run's start; the scheduler cancels the run then.
    public var deadline: ContinuousClock.Instant
    /// An editor test can either preview actions or apply them.
    public var isTest = false
    /// False for a test without Apply Changes.
    public var appliesActions: Bool
    /// The script's bytes, checked against the digest in `hooks.json`.
    public var script: Data
    /// The run's tabs: the open tabs its filters and current grant cover; private runs stay in their session.
    public var tabs: Set<UUID>
    public var tabPersonas: [UUID: UUID] = [:]
    public var tabPersonaIDs: [UUID] { [personaID] + Set(tabPersonas.values).filter { $0 != personaID }.sorted { $0.uuidString < $1.uuidString } }
    /// The event's tab among the run's tabs: a tab event's tab, or a finished download's tab while it is open; nil for a close and a space switch.
    public var eventTab: UUID?
    /// The document each run tab's renames belong to: the event's address for the event's tab of a page, address, or title event, and each other run tab's committed address as the run starts. A tab without a committed address has none and takes no name.
    public var documents: [UUID: URL]
    public var documentIDs: [UUID: UUID] = [:]
    /// Whether the run keeps the program caps: a program's hook while its grant is below Always Allow.
    public var programCapsApply = true
    /// A close run's closed tab, kept in memory only.
    public var closedTab: AgentRunClosedTab?
    /// `knownProviders` by provider, for the run's agent runs (`docs/hooks.md`, Known providers).
    public var knownProviders: [AIProviderID: String]
    /// Reports each AI request's end, nil for a reply, so the scheduler can pause the hook after consecutive authentication or provider errors.
    public var requestDidEnd: @MainActor @Sendable ((any Error)?) -> Void
    /// Whether the event is a private window's, whose run keeps its records in memory only, so that its agent runs keep nothing (`AgentRunRecord.none`).
    public var isPrivate = false
}

/// How a script's run ended.
public enum HookRunOutcome: Sendable {
    /// With the actions applied or, in a test, proposed, and the run's agent use.
    case completed(actions: [AgentRunAction], agent: HookAgentUse?)
    /// With a code and a sentence, such as a thrown error's message.
    case failed(code: String, message: String)
    case timedOut
    case cancelled
}

/// The model of a run's last agent run and the tokens of all of them.
public struct HookAgentUse: Equatable, Sendable {
    public var model: AIModelRef?
    public var usage: AIUsage
    /// Shown only in the editor for its own explicit test.
    public var reply: String? = nil

    public init(model: AIModelRef?, usage: AIUsage) {
        self.model = model
        self.usage = usage
    }
}

/// What a test run gives the editor.
public enum HookRunResult: Sendable {
    case finished(HookRunOutcome)
    /// The test could not start, with the sentence the editor shows.
    case notRun(String)
}

/// A hook's script file as it is now.
public struct HookScriptFile: Equatable, Sendable {
    public var contents: Data
    /// false for a file changed outside Arch, which the editor opens only for review and no copy takes (hook decision 8).
    public var matchesDigest: Bool

    public init(contents: Data, matchesDigest: Bool) {
        self.contents = contents
        self.matchesDigest = matchesDigest
    }
}

/// A run as a hook's row shows it, in memory only.
public struct HookRunSummary: Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    public var outcome: HookRunEntry.Outcome
    public var code: String?
    public var reason: HookRunEntry.SkipReason?
    /// In seconds.
    public var duration: Double?
    public var actions: [String: Int]?
    /// A failed run's message, its first 200 characters; never on disk. At Keep Nothing only Arch's own sentences stay.
    public var message: String?
    /// The last 4 KB a shell script wrote to standard error, in memory only and never at Keep Nothing.
    public var errorOutput: String?
    public var test: Bool
    var privateSessionID: UUID?

    init(_ entry: HookRunEntry, message: String?, errorOutput: String? = nil) {
        id = entry.id
        date = entry.date
        outcome = entry.outcome
        code = entry.code
        reason = entry.reason
        duration = entry.duration
        actions = entry.actions
        self.message = message
        self.errorOutput = errorOutput
        test = entry.test
    }

    /// The failures whose message is Arch's own sentence, never a script's or a model's words.
    static let archSentenceCodes: Set<String> = ["notConfigured", "unknownProvider", "scriptChanged", "notStarted", "loginShell",
                                                 "notGranted", "noModel", "stale", "noTab", "notAvailable", "dailyRuns"]

    /// What Keep Nothing keeps of the last run or skip: its time, outcome, code, and reason, and Arch's own sentence for a failure.
    var reduced: HookRunSummary {
        var summary = self
        summary.duration = nil
        summary.actions = nil
        summary.errorOutput = nil
        if !Self.archSentenceCodes.contains(code ?? "") { summary.message = nil }
        return summary
    }
}

/// A hook's runs and failures on one day, which its row shows and the runs a day the user set limit.
public struct HookDayCount: Hashable, Sendable {
    /// The day's start.
    public var day: Date
    public var runs: Int
    public var failures: Int
}

/// A validation error returned while adding or editing a hook.
public enum HookRegistryError: LocalizedError, Equatable {
    case duplicate
    case unknownHook
    case invalidAgentOptions(String)
    /// Allow Shell Scripts is off.
    case shellScriptsOff
    case invalidScript(String)
    /// An edit would lift a cap of a hook from an outside program (`docs/hooks.md`, Hooks from outside programs).
    case outsideCaps(String)

    public var errorDescription: String? {
        switch self {
        case .duplicate: return "A hook with this identifier exists already."
        case .unknownHook: return "Arch has no hook it can change with this identifier."
        case .invalidAgentOptions(let reason), .invalidScript(let reason), .outsideCaps(let reason): return reason
        case .shellScriptsOff: return "Turn on Allow Shell Scripts first."
        }
    }
}

// MARK: - Registry

@MainActor
/// Stores, schedules, limits, and records hooks matched to browser events.
public final class HookRegistry: ObservableObject {
    /// The runs each hook's row keeps.
    public static let keptRunSummaries = 20
    /// The registry's steps run after built-in hooks (100) and plugin hooks (200), at this order plus their place in the list.
    public static let firstOrder = 1_000

    /// In run order.
    @Published public private(set) var hooks: [Hook] = []
    /// Settings ▸ Automation ▸ Run Hooks. While it is off, no event reaches a hook; turning it off stops running runs without changing the hooks' states.
    @Published public var runsHooks = true {
        didSet { runsHooksDidChange(from: oldValue) }
    }
    /// Settings ▸ Automation ▸ Allow Shell Scripts, off by default, which `setAllowsShellScripts(_:)` changes.
    @Published public private(set) var allowsShellScripts = false
    /// Settings ▸ Automation ▸ Allow in Private Windows, off by default, which `setAllowsPrivateWindows(_:)` changes: whether the events of the tabs in private windows that the user opened reach the user's hooks (`attachPrivateWindows(_:)`). Outside programs' hooks never get them, and their runs' records stay in memory.
    @Published public private(set) var allowsPrivateWindows = false
    private var endedPrivateSessions: Set<UUID> = []
    /// Settings ▸ Automation ▸ Confirm with Touch ID, off by default, which `setConfirmsWithTouchID(_:)` changes: while it is on, a program's hook and a shell script the user trusts are added only after Touch ID or the login password.
    @Published public private(set) var confirmsWithTouchID = false
    /// The last runs of each hook, newest last, in memory (`docs/hooks.md`, Run log).
    @Published public private(set) var lastRuns: [UUID: [HookRunSummary]] = [:]
    /// Each hook's runs and failures today.
    @Published public private(set) var dayCounts: [UUID: HookDayCount] = [:]
    /// A file set aside, a key the Keychain did not give, a file from a newer Arch, or a change not written, for Settings.
    @Published public private(set) var notice: HookStoreNotice?
    /// Whether `hooks.json` has been read. Until then no event reaches a hook and no change is accepted.
    @Published public private(set) var isReady = false
    /// A hook's feature ended: the hook was removed, or an editor test of edited settings ended. The app shell deletes the feature's kept runs.
    public var featureDidEnd: ((AIFeatureID) -> Void)?
    /// Runs that left a hook's last runs, pushed out by later runs and skips or replaced at Keep Nothing. No row reaches their kept agent runs, so the app shell deletes them.
    public var runsDidLeave: ((Set<UUID>) -> Void)?
    /// Clear Activity emptied every row's last runs. The app shell deletes every kept agent run.
    public var activityDidClear: (() -> Void)?
    public let log: HookRunLog
    /// Shows the proposal sheet of hooks from outside programs in Ask Before Acting; the app shell sets it.
    public var proposalPrompt: (any HookProposalPrompting)?
    /// Touch ID or the login password, which Confirm with Touch ID asks for.
    public var authenticator: any AgentAuthenticating = AgentDeviceOwnerAuthentication()
    /// The places an outside program's current grant reaches; the app shell reads the agents' grants.
    public var programFilter: @MainActor (AgentClientIdentity.Key) -> BrowserEventFilter? = { _ in nil }

    private let store: HookStore
    private let ai: AIService
    private let scheduler: AIHookScheduler
    private let host: any HookBrowserHost
    private let javaScript: any HookScriptRunning
    private let shell: any HookScriptRunning
    private var knownProviders: [HookKnownProvider] = []
    /// Each provider's destination as last seen, from launch on: one that differs when `ai.json` changes is one the user set up in Arch.
    private var seenProviders: [AIProviderID: String]
    private var subscription: BrowserEventSubscription?
    /// The private windows' bus, whose events reach the hooks only while `allowsPrivateWindows` is on.
    private var privateSubscription: BrowserEventSubscription?
    private var cancellables: Set<AnyCancellable> = []
    /// The edited hook for each draft test, so changing its grant also ends its preview.
    private var draftOwner: [UUID: UUID] = [:]
    /// Scripts that must stop immediately when their grant changes, including tests outside the scheduler.
    private var activeRuns: [UUID: HookRun] = [:]
    /// Each tab's last loaded document, which `newAddress` compares.
    private var lastDocuments: [UUID: URL] = [:]
    /// The `firstAfterOpen` hooks of each tab whose run has not completed: a new document or a newer load that ended it lets the tab's next load count as its first.
    private var firstLoadCarryOvers: [UUID: Set<UUID>] = [:]
    /// The routes in `ai.json` as last seen, to notice the tier routes the user changes.
    private var seenRoutes: [String: AIRoute]
    /// When each hook last logged a skip for each limit, so a hook past a limit logs one skip a minute, or a day for its runs a day.
    private var loggedSkips: [UUID: [HookRunEntry.SkipReason: Date]] = [:]
    private var isLoading = false
    private var isApplyingSettings = false
    private var isPreparingKey = false
    /// The identities with a grant in force, as the agents' service last said, and as the registry last applied them.
    private var reportedPrograms: Set<AgentClientIdentity.Key>?
    private var appliedPrograms: Set<AgentClientIdentity.Key>?

    /// The app's registry: `hooks.json` and the scripts in `directory`, the session's bus and host, and the shared AI service, whose hook scheduler the AI hook center's hooks run on too.
    public init(directory: URL, bus: BrowserEventBus, host: any HookBrowserHost, javaScript: any HookScriptRunning, shell: any HookScriptRunning) {
        let store = HookStore(directory: directory)
        let ai = AIService.shared
        self.store = store
        self.ai = ai
        scheduler = ai.hooks.scheduler
        self.host = host
        self.javaScript = javaScript
        self.shell = shell
        log = HookRunLog(fileURL: store.directory.appendingPathComponent("hooks-activity.json"))
        seenProviders = Self.destinations(of: ai.settings.providers)
        seenRoutes = ai.settings.routes
        subscription = bus.subscribe(BrowserEventFilter(tabKinds: Set(BrowserTabKind.allCases))) { [weak self] event in self?.handle(event) }
        host.placesDidChange = { [weak self] in self?.placesDidChange() }
        // A published value reaches its subscribers before the store holds it, so each change comes with its new value.
        ai.settings.$providers.dropFirst()
            .sink { [weak self] providers in MainActor.assumeIsolated { self?.providersDidChange(providers) } }
            .store(in: &cancellables)
        ai.settings.$routes.dropFirst()
            .sink { [weak self] routes in MainActor.assumeIsolated { self?.routesDidChange(routes) } }
            .store(in: &cancellables)
        scheduler.$pausedOwners
            .sink { [weak self] owners in MainActor.assumeIsolated { self?.schedulerPausesDidChange(owners) } }
            .store(in: &cancellables)
        Task { await load() }
    }

    // MARK: Loading and saving

    /// Settings' Try Again after the Keychain did not give the key.
    public func retryLoading() {
        guard !isReady else { return }
        Task { await load() }
    }

    /// Loads saved hooks and run summaries, registers AI features, and reconciles current settings.
    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        guard let settings = await store.load() else {
            notice = store.notice
            return
        }
        isApplyingSettings = true
        runsHooks = settings.runsHooks
        isApplyingSettings = false
        allowsShellScripts = settings.allowsShellScripts
        allowsPrivateWindows = settings.allowsPrivateWindows
        confirmsWithTouchID = settings.confirmsWithTouchID
        knownProviders = settings.knownProviders
        hooks = settings.hooks.map(Self.withPageAccess)
        notice = store.notice
        isReady = true
        hooks.forEach(register)
        lastRuns = Self.summaries(of: log.entries, for: hooks)
        var changed = recordProviders(ai.settings.providers)
        changed = pauseChangedScripts() || changed
        if !allowsShellScripts { changed = pauseShellHooks() || changed }
        changed = applyPlaces() || changed
        if changed, store.hasFile { persist() }
        applyProgramGrants()
    }

    /// A hook of the user's own with an agent tool that needs page access only since a later release, as `save_page`, gets that access, as saving the hook again gives it. A shell hook keeps what Let Agent Runs Read Pages says, and an outside program's hook what the user allowed it.
    private static func withPageAccess(_ hook: Hook) -> Hook {
        guard !hook.script.isShell, hook.origin.programKey == nil else { return hook }
        var hook = hook
        if let agent = hook.agent, !AgentRunGrant.pageTools.isDisjoint(with: agent.tools) { hook.agent?.tabAccess = .page }
        if let grant = hook.grant.agent, !AgentRunGrant.pageTools.isDisjoint(with: grant.tools) { hook.grant.agent?.tabAccess = .page }
        return hook
    }

    /// Writes `hooks.json` now when the key is in, or once the Keychain gives it.
    private func persist() {
        guard store.isReady else { return }
        if store.hasKey { try? write(); return }
        guard !isPreparingKey else { return }
        isPreparingKey = true
        Task {
            defer { isPreparingKey = false }
            do {
                try await store.prepareKey()
                try? write()
            } catch {
                store.didNotSave(error.localizedDescription)
                notice = store.notice
            }
        }
    }

    /// The first write records the providers `ai.json` holds then, unless an earlier `hooks.json` was sealed (`docs/hooks.md`, Known providers).
    private func write(_ proposed: [Hook]? = nil) throws {
        if store.trustsCurrentProviders {
            knownProviders = ai.settings.providers.map(HookKnownProvider.init)
        }
        var settings = HookSettings()
        settings.runsHooks = runsHooks
        settings.allowsShellScripts = allowsShellScripts
        settings.allowsPrivateWindows = allowsPrivateWindows
        settings.confirmsWithTouchID = confirmsWithTouchID
        settings.knownProviders = knownProviders
        settings.hooks = proposed ?? hooks
        do {
            let record = try store.save(settings)
            notice = store.notice
            Task {
                do {
                    try await record.value
                } catch {
                    store.didNotSave(localized("The Keychain did not record this change, so an earlier copy of hooks.json would still open: \(error.localizedDescription)"))
                    notice = store.notice
                }
            }
        } catch {
            store.didNotSave(error.localizedDescription)
            notice = store.notice
            throw error
        }
    }

    // MARK: Changes

    private func commit(_ proposed: [Hook]) throws {
        if store.hasFile || store.hasKey {
            try write(proposed)
            hooks = proposed
        } else {
            // The first save still needs asynchronous key preparation.
            hooks = proposed
            persist()
        }
    }

    /// Adds the hook at the end of the list with its script, whose digest the registry records. Its filter's kinds become its trigger's. A shell hook needs Allow Shell Scripts and the user as its origin, and its file must pass the shell runner's check; the trust sheet asks for Touch ID first.
    public func add(_ hook: Hook, script: Data) throws {
        guard isReady else { throw HookStoreError.notReady }
        guard index(of: hook.id) == nil else { throw HookRegistryError.duplicate }
        try checkShellScript(of: hook, script: script)
        var added = try Self.checked(hook)
        try store.replacingScript(script, for: added) { recorded in
            added.script = recorded
            try commit(hooks + [added])
        }
        register(added)
    }

    /// Replaces the hook's settings, and its script when `script` is given; the hook keeps its origin, creation date, state, and, without a script, its recorded script. Only `pause(_:)`, `resume(_:)`, the registry's own pauses, and a shell script that the user trusts again, which lifts its `scriptChanged` pause, change a hook's state.
    public func update(_ hook: Hook, script: Data?) throws {
        guard isReady else { throw HookStoreError.notReady }
        guard let index = index(of: hook.id), !store.isUnreadable(hook.id) else { throw HookRegistryError.unknownHook }
        let stored = hooks[index]
        if let script { try checkShellScript(of: hook, script: script, origin: stored.origin) }
        var updated = try Self.checked(hook)
        updated.origin = stored.origin
        updated.created = stored.created
        updated.state = stored.state
        if script == nil {
            if case .javaScript(_, let generated) = updated.script, !stored.script.isShell {
                updated.script = .javaScript(digest: stored.script.digest, generated: generated)
            } else {
                updated.script = stored.script
            }
        }
        if script != nil, updated.script.isShell, stored.state == .paused(.scriptChanged) {
            updated.state = .active
        }
        var proposed = hooks
        if let script {
            try store.replacingScript(script, for: updated) { recorded in
                updated.script = recorded
                proposed[index] = updated
                try commit(proposed)
            }
        } else {
            proposed[index] = updated
            try commit(proposed)
        }
        register(updated)
        // A running script keeps the grant and tabs it started with.
        cancelRuns(of: updated)
    }

    /// Removes the hook, its folder, and its feature; usage totals stay under the feature's identifier.
    public func remove(_ id: UUID) {
        try? removeSavedHook(id)
    }

    func removeSavedHook(_ id: UUID) throws {
        guard let index = index(of: id) else { throw HookRegistryError.unknownHook }
        var proposed = hooks
        let hook = proposed.remove(at: index)
        try commit(proposed)
        cancelRuns(of: hook)
        store.removeScripts(of: id)
        ai.unregister(.agentHook(id))
        featureDidEnd?(.agentHook(id))
        lastRuns[id] = nil
        dayCounts[id] = nil
        loggedSkips[id] = nil
        for tab in firstLoadCarryOvers.keys { firstLoadCarryOvers[tab]?.remove(id) }
    }

    /// Refuses a shell script while Allow Shell Scripts is off, and when the shell runner would not run its bytes.
    private func checkShellScript(of hook: Hook, script: Data, origin: HookOrigin? = nil) throws {
        guard hook.script.isShell else { return }
        guard allowsShellScripts else { throw HookRegistryError.shellScriptsOff }
        if let problem = HookShellScript.problem(in: script) { throw HookRegistryError.invalidScript(problem) }
    }

    /// The paused shell hooks that turning Allow Shell Scripts on resumes: those it paused, which no other reason holds.
    public var shellHooksWaitingForShellScripts: Int {
        hooks.filter { hook in
            guard hook.state == .paused(.shellScriptsOff) else { return false }
            // As `mayResume(_:from:)` decides once the switch is on: a hook with no place left stays paused.
            if case .places(let places) = hook.filter.scope, places.isEmpty { return false }
            return true
        }.count
    }

    /// Allow Shell Scripts: turning it off stops every shell hook's runs and pauses each active one with `shellScriptsOff`; turning it on resumes the shell hooks it paused.
    public func setAllowsShellScripts(_ isOn: Bool) {
        guard isReady, isOn != allowsShellScripts else { return }
        allowsShellScripts = isOn
        if isOn {
            for index in hooks.indices where hooks[index].state == .paused(.shellScriptsOff) && mayResume(hooks[index], from: .shellScriptsOff) {
                hooks[index].state = .active
            }
        } else {
            _ = pauseShellHooks()
        }
        persist()
    }

    /// Hears the events of the tabs in the private windows the user opened, which their own bus carries apart from the session's, so that no outside client's `watch_events` and no plugin of a Persona reads them. They reach the user's hooks while `allowsPrivateWindows` is on.
    public func attachPrivateWindows(_ bus: BrowserEventBus) {
        privateSubscription = bus.subscribe(BrowserEventFilter(tabKinds: Set(BrowserTabKind.allCases))) { [weak self] event in self?.handle(event, isPrivate: true) }
    }

    /// Closing the last window forgets this session's activity and stops its remaining runs.
    public func closePrivateSession(_ id: UUID) {
        endedPrivateSessions.insert(id)
        for run in activeRuns.values where run.isPrivate && run.event.personaID == id { run.cancelScript() }
        for hook in lastRuns.keys {
            lastRuns[hook]?.removeAll { $0.privateSessionID == id }
        }
    }

    /// Allow in Private Windows: turning it off stops every run of a private window's event at once.
    public func setAllowsPrivateWindows(_ isOn: Bool) {
        guard isReady, isOn != allowsPrivateWindows else { return }
        allowsPrivateWindows = isOn
        if !isOn {
            for run in activeRuns.values where run.isPrivate { run.cancelScript() }
        }
        persist()
    }

    /// Confirm with Touch ID, which the user turns on or off.
    public func setConfirmsWithTouchID(_ isOn: Bool) {
        guard isReady, isOn != confirmsWithTouchID else { return }
        confirmsWithTouchID = isOn
        persist()
    }

    /// Stops every shell hook's runs and pauses each active one with `shellScriptsOff`.
    private func pauseShellHooks() -> Bool {
        var changed = false
        for index in hooks.indices where hooks[index].script.isShell {
            cancelRuns(of: hooks[index])
            if hooks[index].state == .active {
                hooks[index].state = .paused(.shellScriptsOff)
                changed = true
            }
        }
        return changed
    }

    /// Settings' Clear Activity: empties the run log and every row's last runs.
    public func clearActivity() {
        log.clear()
        lastRuns = [:]
        activityDidClear?()
    }

    /// Moves a hook within the run order and saves the new order.
    public func move(_ id: UUID, to index: Int) {
        guard let from = self.index(of: id) else { return }
        let hook = hooks.remove(at: from)
        hooks.insert(hook, at: min(max(index, 0), hooks.count))
        persist()
    }

    /// Every Persona with its spaces, in the session's order, for filters and the names Settings gives them.
    public var places: [HookPersonaPlaces] { host.places }

    /// The hook's script file as it is now, also when it no longer matches its digest, for the editor's Edit, Review, and Duplicate; nil when the file is missing. An active hook whose file no longer matches pauses with `scriptChanged`, as its next run would, so that its row offers Review.
    public func scriptFile(of id: UUID) -> HookScriptFile? {
        guard let hook = hook(withID: id), let contents = try? Data(contentsOf: store.scriptURL(of: hook)) else { return nil }
        let matchesDigest = HookStore.digest(of: contents) == hook.script.digest
        if !matchesDigest { pauseHook(id, .scriptChanged) }
        return HookScriptFile(contents: contents, matchesDigest: matchesDigest)
    }

    /// The scheduler owns event runs. The registry owns the editor’s test runs.
    private func cancelRuns(of hook: Hook) {
        for run in activeRuns.values where run.hookID == hook.id || draftOwner[run.hookID] == hook.id { run.cancelScript() }
        scheduler.cancel(owner: hook.owner)
    }

    /// Provider destinations on this hook’s current route that the user has not yet approved, which its runs wait for while the hook stays active.
    public func providersForReview(of id: UUID) -> [HookKnownProvider] {
        guard let hook = hook(withID: id), let route = hook.agent?.model,
              let models = try? ai.resolvedModels(for: .agentHook(id), route: route) else { return [] }
        let ids = Set(models.map(\.provider))
        return ai.settings.providers.filter { ids.contains($0.id) }.map(HookKnownProvider.init).filter { !knownProviders.contains($0) }
    }

    /// Records only destinations that still match the review the user just confirmed.
    public func approveProviders(_ reviewed: [HookKnownProvider], for id: UUID) {
        guard isReady, !reviewed.isEmpty, providersForReview(of: id) == reviewed else { return }
        let ids = Set(reviewed.map(\.id))
        knownProviders.removeAll { ids.contains($0.id) }
        knownProviders += reviewed
        // A hook that stays paused, as one left without a place, still keeps the approval.
        persist()
        resume(id)
    }

    /// A paused hook stops its runs and skips waiting events.
    public func pause(_ id: UUID) {
        guard let index = index(of: id), hooks[index].state == .active else { return }
        hooks[index].state = .paused(.user)
        cancelRuns(of: hooks[index])
        persist()
    }

    /// Resumes a paused hook. A hook from a newer Arch, one whose script still differs from its digest, one with no place left, and a shell hook while shell scripts are off stay paused.
    public func resume(_ id: UUID) {
        guard let index = index(of: id), let reason = hooks[index].state.pauseReason, mayResume(hooks[index], from: reason) else { return }
        hooks[index].state = .active
        scheduler.resume(owner: hooks[index].owner)
        persist()
    }

    /// Stop All Agents: stops the running runs of every hook with `agent` and pauses each active one, or one paused after provider errors, which a route change would resume, until the user resumes it.
    public func stopAgentHooks() {
        for run in activeRuns.values {
            if let owner = draftOwner[run.hookID], hook(withID: owner)?.usesAgent != true { run.cancelScript() }
        }
        var changed = false
        for index in hooks.indices where hooks[index].usesAgent {
            cancelRuns(of: hooks[index])
            if hooks[index].state == .active || hooks[index].state == .paused(.providerErrors) {
                hooks[index].state = .paused(.stopAllAgents)
                changed = true
            }
        }
        if changed { persist() }
    }

    /// Checks whether the condition that paused a hook has cleared.
    private func mayResume(_ hook: Hook, from reason: HookPauseReason) -> Bool {
        if case .places(let places) = hook.filter.scope, places.isEmpty { return false }
        switch reason {
        case .needsNewerArch: return false
        case .unknownProvider: return providersForReview(of: hook.id).isEmpty && !store.isUnreadable(hook.id)
        // A shell hook runs again only once the user trusts its file again, which `update(_:script:)` records.
        case .scriptChanged: return !hook.script.isShell && (try? store.script(for: hook)) != nil
        case .shellScriptsOff: return allowsShellScripts
        default: return !store.isUnreadable(hook.id)
        }
    }

    /// Pauses an active hook for a reason Arch found. Its waiting runs then decline; `stopping` also stops its running run.
    private func pauseHook(_ id: UUID, _ reason: HookPauseReason, stopping: Bool = false) {
        guard let index = index(of: id), hooks[index].state == .active else { return }
        hooks[index].state = .paused(reason)
        if stopping { cancelRuns(of: hooks[index]) }
        persist()
    }

    /// Cancels active runs when Run Hooks turns off, then saves the setting.
    private func runsHooksDidChange(from wasOn: Bool) {
        guard !isApplyingSettings, runsHooks != wasOn else { return }
        if !runsHooks {
            for hook in hooks { cancelRuns(of: hook) }
        }
        persist()
    }

    /// The hook as the registry keeps it: its filter's kinds are its trigger's, and its agent options are within its grant.
    static func checked(_ hook: Hook) throws -> Hook {
        if let options = hook.agent {
            guard hook.usesAgent, let grant = hook.grant.agent else { throw HookRegistryError.invalidAgentOptions("Agent options need an agent grant.") }
            if let reason = grant.refusal(for: options) { throw HookRegistryError.invalidAgentOptions(reason) }
        }
        var checked = hook
        checked.filter.kinds = [hook.trigger.kind]
        return checked
    }

    private func index(of id: UUID) -> Int? {
        hooks.firstIndex { $0.id == id }
    }

    private func hook(withID id: UUID) -> Hook? {
        hooks.first { $0.id == id }
    }

    /// A hook with `agent` has the automatic, `perRequest` feature `agentHook.<id>`, named after it, whose page data carries no text unless its grant reads pages.
    private func register(_ hook: Hook) {
        let id = AIFeatureID.agentHook(hook.id)
        guard hook.usesAgent else { return ai.unregister(id) }
        let readsPages = hook.grant.agent?.tabAccess == .page
        ai.register(AIFeature(id: id, name: hook.name,
                              summary: readsPages ? localized("Runs an agent for this hook with the titles, addresses, and text of the tabs it reaches.")
                                                  : localized("Runs an agent for this hook with the titles and addresses of the tabs it reaches."),
                              trigger: .automatic, data: AIDataScope(kinds: [.page], pageTextLimit: readsPages ? nil : 0, keepsToAISites: false), requirements: [.agent], routing: .perRequest))
    }

    // MARK: Places, scripts, providers, and the scheduler's pauses

    /// Updates filters after Personas or spaces change and saves any repairs.
    private func placesDidChange() {
        guard isReady, applyPlaces() else { return }
        persist()
    }

    /// Removes deleted Personas and spaces from every filter; a hook left with no place pauses with `placeDeleted`.
    private func applyPlaces() -> Bool {
        let places = host.places
        // The session always has a Persona, so an empty list is no deletion.
        guard !places.isEmpty else { return false }
        let personas = Set(places.map(\.id))
        let spaces = Set(places.flatMap { $0.spaces.map(\.id) })
        var changed = false
        for index in hooks.indices where !store.isUnreadable(hooks[index].id) {
            guard case .places(let scope) = hooks[index].filter.scope else { continue }
            let kept = scope.filter { place in
                switch place {
                case .persona(let id): return personas.contains(id)
                case .space(let id): return spaces.contains(id)
                }
            }
            guard kept.count != scope.count else { continue }
            hooks[index].filter.scope = .places(kept)
            if kept.isEmpty, hooks[index].state == .active {
                hooks[index].state = .paused(.placeDeleted)
                cancelRuns(of: hooks[index])
            }
            changed = true
        }
        return changed
    }

    /// Pauses each active hook whose script no longer matches its digest, as after an edit outside Arch. One whose script Arch could not read stays active, and its next run reads it again.
    private func pauseChangedScripts() -> Bool {
        var changed = false
        for index in hooks.indices where hooks[index].state == .active {
            guard case .success(nil) = Result(catching: { try store.script(for: hooks[index]) }) else { continue }
            hooks[index].state = .paused(.scriptChanged)
            changed = true
        }
        return changed
    }

    /// Records provider destinations after the registry has loaded.
    private func providersDidChange(_ providers: [AIProviderConfiguration]) {
        // The launch's load records the changes made before it.
        guard isReady else { return }
        if recordProviders(providers), store.hasFile { persist() }
    }

    /// Records each provider whose destination differs from the one last seen: `ai.json` is read only at launch, so such a change is one made through Arch while it runs, by the user in Settings ▸ AI ▸ Connections or by an agent's `save_ai_provider` as the session's mode or the grant's level decided.
    private func recordProviders(_ providers: [AIProviderConfiguration]) -> Bool {
        var changed = false
        for provider in providers.map(HookKnownProvider.init) where seenProviders[provider.id] != provider.destination {
            seenProviders[provider.id] = provider.destination
            if let index = knownProviders.firstIndex(where: { $0.id == provider.id }) {
                guard knownProviders[index] != provider else { continue }
                knownProviders[index] = provider
            } else {
                knownProviders.append(provider)
            }
            changed = true
        }
        return changed
    }

    /// Maps each provider to the destination that hooks recognize for review.
    private static func destinations(of providers: [AIProviderConfiguration]) -> [AIProviderID: String] {
        Dictionary(providers.map { ($0.id, HookKnownProvider($0).destination) }, uniquingKeysWith: { first, _ in first })
    }

    /// The scheduler pauses an owner after consecutive authentication or provider errors; the hook follows with `providerErrors`, which `hooks.json` keeps, so that a change to its tier's route resumes it also after a relaunch, when the scheduler no longer holds the pause.
    private func schedulerPausesDidChange(_ owners: Set<String>) {
        var changed = false
        for index in hooks.indices where owners.contains(hooks[index].owner) && hooks[index].state == .active {
            hooks[index].state = .paused(.providerErrors)
            changed = true
        }
        if changed { persist() }
    }

    /// Resumes each hook paused with `providerErrors` whose agent options name a tier whose route changed, as the scheduler resumes its owner.
    private func routesDidChange(_ newRoutes: [String: AIRoute]) {
        let changed = Set(seenRoutes.keys).union(newRoutes.keys).filter { seenRoutes[$0] != newRoutes[$0] }
        seenRoutes = newRoutes
        guard isReady, !changed.isEmpty else { return }
        for hook in hooks where hook.state == .paused(.providerErrors) && !Self.routes(of: hook).isDisjoint(with: changed) {
            resume(hook.id)
        }
    }

    /// The tier route in `ai.json` that an agent hook's route resolves through.
    static func routes(of hook: Hook) -> Set<String> {
        guard hook.usesAgent, case .tier(let tier)? = hook.agent?.model else { return [] }
        return [AIFeatureID.tier(tier).rawValue]
    }

    // MARK: Matching

    /// Matches the event to the active hooks in list order and posts one step for each to the event's chain. A close and a new document end the tab's other chains, as `BrowserHooks` does for every owner, so the registry's runs end without it too.
    private func handle(_ event: BrowserEvent, isPrivate: Bool = false) {
        let previousDocument = event.tab.flatMap { lastDocuments[$0.id] }
        let carryOvers = event.tab.flatMap { firstLoadCarryOvers[$0.id] } ?? []
        let closedTab = event.kind == .tabClosed ? host.closingTab(event.subject) : nil
        switch event.payload {
        case .pageLoaded(let tab, _, _):
            scheduler.cancel(subject: tab.id, otherThan: tab.url, documentID: tab.documentID)
            lastDocuments[tab.id] = tab.url
        case .addressChanged(let tab, _):
            scheduler.cancel(subject: tab.id, otherThan: tab.url, documentID: tab.documentID)
        case .tabClosed(let tab, _):
            lastDocuments[tab.id] = nil
            firstLoadCarryOvers[tab.id] = nil
            scheduler.cancel(subject: tab.id, except: event.id)
        default:
            break
        }
        guard isReady, runsHooks, !isPrivate || allowsPrivateWindows else { return }
        var steps: [AIHookStep] = []
        for (index, hook) in hooks.enumerated() where hook.state == .active && hook.trigger.kind == event.kind {
            guard filter(hook.filter, in: event.personaID).matches(event), programAllows(hook, event: event),
                  hook.trigger.matches(event, previousDocument: previousDocument, carriesFirstLoad: carryOvers.contains(hook.id)) else { continue }
            if !mayRunProgramHook(hook) { continue }
            // A hook never runs for its own run's effect, or for an effect of a chain it is already in; a chain of other hooks runs at any length.
            if (event.cause?.hookChain ?? []).contains(hook.id) {
                recordSkip(of: hook, event: event, .loop, isPrivate: isPrivate)
                continue
            }
            if case .pageLoaded(.firstAfterOpen, _) = hook.trigger, let tab = event.tab {
                firstLoadCarryOvers[tab.id, default: []].insert(hook.id)
            }
            steps.append(step(for: hook, at: index, event: event, closedTab: closedTab, isPrivate: isPrivate))
        }
        guard !steps.isEmpty else { return }
        // The effect of a running hook's own run, such as its rename's title change, joins that run's chain rather than stopping the run, and so does the effect of a plugin's call, such as a plugin hook's rename, for the plugin's running step.
        var causes = Set((event.cause?.hookChain ?? []).map(Hook.owner(of:)))
        if case .plugin(let id)? = event.cause?.origin { causes.insert(AIFeatureID.plugin(id).rawValue) }
        scheduler.post(steps, kind: event.kind.rawValue, subject: event.subject, event: event.id, document: Self.document(of: event), documentID: event.tab?.documentID, urls: event.urls, causes: causes)
    }

    /// The address a page, address, or title event belongs to, whose chain ends when the tab commits another document.
    static func document(of event: BrowserEvent) -> URL? {
        switch event.payload {
        case .pageLoaded(let tab, _, _), .addressChanged(let tab, _), .titleChanged(let tab, _): return tab.url
        default: return nil
        }
    }

    /// A hook with agent options names its feature, its route, and the tier route in `ai.json` that its route resolves through, so the scheduler applies the feature's checks and pauses.
    private func step(for hook: Hook, at index: Int, event: BrowserEvent, closedTab: AgentRunClosedTab?, isPrivate: Bool) -> AIHookStep {
        let run = HookRun(hookID: hook.id, event: event, closedTab: closedTab, isTest: false, isPrivate: isPrivate)
        let route = hook.usesAgent ? hook.agent?.model : nil
        return AIHookStep(owner: hook.owner, order: Self.firstOrder + index, feature: route == nil ? nil : .agentHook(hook.id), routes: Self.routes(of: hook), route: route,
                          delay: hook.timing.delay, timeout: hook.timing.timeout,
                          mayRun: { [weak self] in self?.mayStart(run) ?? false },
                          run: { [weak self] requestDidEnd in await self?.execute(run, requestDidEnd: requestDidEnd) },
                          didEnd: { [weak self] outcome in self?.runDidEnd(run, outcome) })
    }

    // MARK: Running

    /// The registry's checks after the delay (`docs/hooks.md`, Running, step 6).
    private func mayStart(_ run: HookRun) -> Bool {
        guard !run.isPrivate || !endedPrivateSessions.contains(run.event.personaID),
              isReady, runsHooks, let hook = hook(withID: run.hookID), hook.state == .active, !hook.script.isShell || allowsShellScripts, mayRunProgramHook(hook),
              !run.isPrivate || allowsPrivateWindows else {
            return decline(run, .inactive)
        }
        if let runsPerDay = hook.timing.runsPerDay, dayCount(of: hook.id).runs >= runsPerDay { return decline(run, .dailyLimit) }
        let event = run.event
        guard programAllows(hook, event: event) else { return decline(run, .inactive) }
        // A close's subject is gone by design.
        if let tab = event.tab, event.kind != .tabClosed {
            guard let current = host.tab(tab.id) else { return decline(run, .subjectGone) }
            if let document = Self.document(of: event), current.url?.hookDocument != document.hookDocument || tab.documentID != current.documentID {
                return decline(run, .documentChanged)
            }
        }
        return true
    }

    private func decline(_ run: HookRun, _ reason: HookRun.Decline) -> Bool {
        run.declined = reason
        return false
    }

    /// Why a run did not start when Arch could not read the hook's script, which pauses nothing.
    private static func unreadScriptSentence(of hook: Hook) -> String {
        let quoted = "\u{201C}\(hook.name)\u{201D}"
        return localized("Arch cannot read the script of \(quoted).")
    }

    /// Checks the script against its digest and runs it at once; every run starts without waiting for another.
    private func execute(_ run: HookRun, requestDidEnd: @escaping @MainActor @Sendable ((any Error)?) -> Void) async {
        guard let hook = hook(withID: run.hookID) else { return }
        let deadline = ContinuousClock.now + hook.timing.timeout
        guard !Task.isCancelled, let current = self.hook(withID: run.hookID), current.state == .active else { return }
        // Runs of other chains may have used up the runs a day the user set since this step's check.
        guard mayStart(run) else { return }
        run.startedAt = .now
        countRun(of: current.id)
        let script: Data
        do {
            guard let stored = try store.script(for: current) else {
                pauseHook(current.id, .scriptChanged)
                run.outcome = .failed(code: "scriptChanged", message: localized("Its script changed outside Arch."))
                return
            }
            script = stored
        } catch {
            run.outcome = .failed(code: "notStarted", message: Self.unreadScriptSentence(of: current))
            return
        }
        let invocation = self.invocation(for: current, run: run, script: script, deadline: deadline, applying: true, requestDidEnd: requestDidEnd)
        let runner = runner(for: current)
        let outcome = await perform(invocation, run: run, on: runner)
        run.errorOutput = runner.takeErrorOutput(of: run.id)
        run.outcome = outcome
        attachErrorOutput(of: run)
    }

    /// The scheduler records a run whose time passed, or that it stopped and that did not end within its time, as that happens, before the script has ended and its standard error is read; the error output then joins the run's summary in the hook's last runs.
    private func attachErrorOutput(of run: HookRun) {
        guard let output = run.errorOutput, let hook = hook(withID: run.hookID), hook.record != .none,
              let index = lastRuns[run.hookID]?.lastIndex(where: { $0.id == run.id }) else { return }
        lastRuns[run.hookID]?[index].errorOutput = output
    }

    private func runner(for hook: Hook) -> any HookScriptRunning {
        hook.script.isShell ? shell : javaScript
    }

    /// Runs the script, canceling it in its runner when the step's task is canceled, as at a timeout, a newer event, or a close.
    private func perform(_ invocation: HookInvocation, run: HookRun, on runner: any HookScriptRunning) async -> HookRunOutcome {
        run.runner = runner
        activeRuns[run.id] = run
        defer { activeRuns[run.id] = nil }
        return await withTaskCancellationHandler {
            await runner.run(invocation)
        } onCancel: {
            Task { @MainActor in run.cancelScript() }
        }
    }

    /// The run's invocation, with the event in the hook's script view, which every event reaches, from any site (hook decision 14).
    private func invocation(for hook: Hook, run: HookRun, script: Data, deadline: ContinuousClock.Instant, applying: Bool,
                            requestDidEnd: @escaping @MainActor @Sendable ((any Error)?) -> Void) -> HookInvocation {
        let event = run.event
        let view = event.view(.hook(tabs: hook.grant.permissions.contains(.tabs)))
        // A close's own tab is gone, and a test treats it as closed.
        let closedID = event.kind == .tabClosed ? event.subject : nil
        let personas = run.isPrivate ? [event.personaID] : host.places.map(\.id)
        let covered = personas.flatMap { host.tabs(inPersona: $0) }.filter { $0.id != closedID && covers(hook, tab: $0) }
        var eventTab: UUID?
        switch event.payload {
        case .downloadFinished(let download): eventTab = download.tabID
        case .tabClosed, .spaceSwitched: eventTab = nil
        default: eventTab = event.tab?.id
        }
        let runTabs = Set(covered.map(\.id))
        if let id = eventTab, !runTabs.contains(id) { eventTab = nil }
        var documents: [UUID: URL] = [:]
        var documentIDs: [UUID: UUID] = [:]
        for tab in covered where runTabs.contains(tab.id) {
            documents[tab.id] = tab.url
            documentIDs[tab.id] = tab.documentID
        }
        if let id = eventTab, let document = Self.document(of: event) { documents[id] = document }
        let chain = (event.cause?.hookChain ?? []) + [hook.id]
        return HookInvocation(hook: hook, run: run.id, personaID: event.personaID, event: view, cause: BrowserEventCause(origin: .hookRun(hook: hook.id, run: run.id), hookChain: chain),
                              deadline: deadline, isTest: run.isTest, appliesActions: applying, script: script, tabs: runTabs, tabPersonas: Dictionary(uniqueKeysWithValues: covered.map { ($0.id, $0.personaID) }), eventTab: eventTab, documents: documents, documentIDs: documentIDs,
                              closedTab: run.closedTab, knownProviders: Dictionary(knownProviders.map { ($0.id, $0.destination) }, uniquingKeysWith: { first, _ in first }),
                              requestDidEnd: requestDidEnd, isPrivate: run.isPrivate)
    }

    private func programAllows(_ hook: Hook, event: BrowserEvent) -> Bool {
        guard let key = hook.origin.programKey, let grant = programFilter(key) else { return true }
        return filter(grant, in: event.personaID).matches(event)
    }

    private func covers(_ hook: Hook, tab: BrowserTabRef) -> Bool {
        guard Self.covers(filter(hook.filter, in: tab.personaID), tab) else { return false }
        guard let key = hook.origin.programKey, let grant = programFilter(key) else { return true }
        return Self.covers(filter(grant, in: tab.personaID), tab)
    }

    /// Private tabs keep their session identity while matching the places they were opened from.
    private func filter(_ source: BrowserEventFilter, in personaID: UUID) -> BrowserEventFilter {
        guard let origins = host.privatePlaces(in: personaID), case .places(let places) = source.scope else { return source }
        var result = source
        if !origins.isDisjoint(with: places) { result.scope = .places([.persona(personaID)]) }
        return result
    }

    /// Whether the filter covers the tab: its places, sites, engines, and tab kinds, applied to the tab as to an event about it.
    static func covers(_ filter: BrowserEventFilter, _ tab: BrowserTabRef) -> Bool {
        var reach = filter
        reach.kinds = []
        return reach.matches(BrowserEvent(id: UUID(), sequence: 0, date: .distantPast, payload: .tabOpened(tab: tab, openerTabID: nil), cause: nil))
    }

    /// Logs the step's end and counts it toward the hook's failures. A run that never started is logged only when a limit stopped it, and a new document or a newer load keeps a `firstAfterOpen` hook's carry-over.
    private func runDidEnd(_ run: HookRun, _ outcome: AIHookStepOutcome) {
        var keepsCarryOver = false
        switch outcome {
        case .finished:
            if let result = run.outcome {
                record(result, of: run)
            } else if run.declined == .documentChanged {
                keepsCarryOver = true
            } else if run.declined == .dailyLimit {
                recordSkip(of: run, .dailyLimit)
            }
        case .failed(let error):
            record(.failed(code: "error", message: error.localizedDescription), of: run)
        case .timedOut:
            if run.startedAt != nil { record(.timedOut, of: run) }
        case .stopped:
            if run.startedAt != nil { record(.cancelled, of: run) }
            keepsCarryOver = true
        case .skipped(let reason):
            switch reason {
            case .canceled:
                keepsCarryOver = true
            case .declinedByOwner:
                if run.declined == .dailyLimit { recordSkip(of: run, .dailyLimit) }
                keepsCarryOver = run.declined == .documentChanged
            case .budgetReached:
                recordSkip(of: run, .budget)
            case .unavailable:
                // As an empty tier: the hook's row shows the sentence.
                record(.failed(code: "notConfigured", message: unavailableMessage(for: run)), of: run)
            case .paused, .excludedSite:
                break
            }
        }
        if !keepsCarryOver, let tab = run.event.tab { firstLoadCarryOvers[tab.id]?.remove(run.hookID) }
    }

    /// Explains why the hook's chosen agent model cannot run.
    private func unavailableMessage(for run: HookRun) -> String {
        guard let hook = hook(withID: run.hookID) else { return "" }
        do {
            _ = try ai.resolvedModels(for: .agentHook(hook.id), route: hook.agent?.model)
            return localized("This hook's model is not available.")
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Test

    /// Runs the hook once for the tab as if its event had happened: the editor's Test and a row's Run on Current Tab. A tab the hook's filter does not cover, such as an agent tab for a filter that does not name agent tabs, is not run. Without `applying`, actions are reported, not applied. A close hook treats the tab as closed without closing it, with the rest of the tabs it reaches as the run's tabs (`docs/hooks.md`, Closed tabs). A test runs at once, outside the scheduler, within the hook's timeout, and counts toward neither the runs a day nor the hook's failures; it is logged with `test` at the first two record levels.
    public func test(_ id: UUID, onTab tabID: UUID, applying: Bool) async -> HookRunResult {
        guard isReady, let hook = hook(withID: id), !store.isUnreadable(id) else { return .notRun(localized("Arch cannot run this hook.")) }
        guard !hook.script.isShell || allowsShellScripts else { return .notRun(localized("Shell scripts are off.")) }
        let script: Data
        do {
            guard let stored = try store.script(for: hook) else {
                pauseHook(id, .scriptChanged)
                return .notRun(localized("Its script changed outside Arch."))
            }
            script = stored
        } catch {
            return .notRun(Self.unreadScriptSentence(of: hook))
        }
        return await test(hook, script: script, onTab: tabID, applying: applying)
    }

    /// Runs the editor's checked bytes in memory. A separate ID gives the draft its own AI scope while a saved hook remains active.
    public func testDraft(_ draft: Hook, script: Data, onTab tabID: UUID, applying: Bool) async -> HookRunResult {
        guard isReady, case .javaScript = draft.script, draft.usesAgent, draft.agent != nil else { return .notRun(localized("Choose an agent model first.")) }
        var preview = draft
        if hook(withID: preview.id) != nil { preview.id = UUID() }
        guard draftOwner[preview.id] == nil else { return .notRun(localized("This draft is already running a test.")) }
        preview.script = preview.script.withDigest(HookStore.digest(of: script))
        do { preview = try Self.checked(preview) } catch { return .notRun(error.localizedDescription) }
        // Before the first save, the key's generation tells whether the providers in `ai.json` count as the user's.
        if !store.hasFile, !store.hasKey { try? await store.prepareKey() }
        register(preview)
        draftOwner[preview.id] = draft.id
        defer {
            draftOwner[preview.id] = nil
            if let saved = hook(withID: preview.id) {
                register(saved)
            } else {
                ai.unregister(.agentHook(preview.id))
                featureDidEnd?(.agentHook(preview.id))
            }
        }
        return await test(preview, script: script, onTab: tabID, applying: applying)
    }

    /// Tests checked script bytes on a covered tab without charging the hook's daily run count.
    private func test(_ hook: Hook, script: Data, onTab tabID: UUID, applying: Bool) async -> HookRunResult {
        let id = hook.id
        guard let tab = host.tab(tabID) else { return .notRun(localized("The tab is no longer open.")) }
        let isPrivate = host.privatePlaces(in: tab.personaID) != nil
        guard !isPrivate || allowsPrivateWindows else { return .notRun(localized("Allow in Private Windows is off.")) }
        // As for its events, a hook reaches only the tabs its filter covers (hook decision 16).
        guard covers(hook, tab: tab) else { return .notRun(localized("This hook's filter does not cover this tab.")) }
        guard let event = Self.testEvent(for: hook.trigger, tab: tab) else {
            if case .spaceSwitched = hook.trigger { return .notRun(localized("Choose a tab in a Space to test a Space switch.")) }
            return .notRun(localized("A test on a tab cannot stand in for a finished download."))
        }
        let run = HookRun(hookID: id, event: event, closedTab: hook.trigger.kind == .tabClosed ? host.closingTab(tabID) : nil, isTest: true, isPrivate: isPrivate)
        let deadline = ContinuousClock.now + hook.timing.timeout
        var invocation = self.invocation(for: hook, run: run, script: script, deadline: deadline, applying: applying, requestDidEnd: { _ in })
        if draftOwner[id] != nil, !store.hasFile, store.trustsCurrentProviders {
            invocation.knownProviders = Dictionary(ai.settings.providers.map { ($0.id, HookKnownProvider($0).destination) }, uniquingKeysWith: { first, _ in first })
        }
        let runner = runner(for: hook)
        run.startedAt = .now
        run.runner = runner
        let watchdog = Task { @MainActor in
            try await AIClock.sleep(until: deadline)
            run.didTimeOut = true
            run.cancelScript()
        }
        let ended = await perform(invocation, run: run, on: runner)
        run.errorOutput = runner.takeErrorOutput(of: run.id)
        watchdog.cancel()
        let outcome = run.didTimeOut ? .timedOut : ended
        // The log says what changed, and a test that only proposes changes nothing.
        if !applying, case .completed(_, let agent) = outcome { record(.completed(actions: [], agent: agent), of: run) } else { record(outcome, of: run) }
        return .finished(outcome)
    }

    /// The event a test stands in for; nil for a download hook or a space switch without a space. A selection's and a space switch's window is a new identifier.
    static func testEvent(for trigger: HookTrigger, tab: BrowserTabRef) -> BrowserEvent? {
        let payload: BrowserEventPayload
        switch trigger {
        case .tabOpened: payload = .tabOpened(tab: tab, openerTabID: nil)
        case .tabClosed: payload = .tabClosed(tab: tab, reason: .user)
        case .pageLoaded: payload = .pageLoaded(tab: tab, isRestore: false, isFirstLoadAfterOpen: true)
        case .addressChanged: payload = .addressChanged(tab: tab, previousURL: nil)
        case .titleChanged: payload = .titleChanged(tab: tab, source: .page)
        case .tabSelected: payload = .tabSelected(tab: tab, windowID: UUID())
        case .downloadFinished: return nil
        case .spaceSwitched:
            guard let spaceID = tab.spaceID else { return nil }
            payload = .spaceSwitched(windowID: UUID(), spaceID: spaceID, personaID: tab.personaID, previousSpaceID: nil, previousPersonaID: nil)
        }
        return BrowserEvent(id: UUID(), sequence: 0, date: Date(), payload: payload, cause: nil)
    }

    // MARK: Records

    /// Logs a run's outcome and counts a failure in the hook's row. Failures pause no hook: a run that would reach a provider Arch did not see the user set up fails alone, and the hook's row offers the review.
    private func record(_ outcome: HookRunOutcome, of run: HookRun) {
        guard let hook = hook(withID: run.hookID) else { return }
        var entry = Self.entry(for: hook, event: run.event, outcome: .completed, date: Date(), isTest: run.isTest)
        // The run's ID, which its kept agent runs name, so that the row can offer Show Session on this run.
        entry.id = run.id
        entry.duration = run.startedAt.map { (ContinuousClock.now - $0).hookSeconds }
        var message: String?
        var failed = false
        switch outcome {
        case .completed(let actions, let agent):
            entry.actions = actions.isEmpty ? nil : actions.reduce(into: [:]) { counts, action in counts[action.kind, default: 0] += 1 }
            if let agent, let model = agent.model {
                entry.agent = HookRunEntry.AgentUse(provider: model.provider, model: model.model, inputTokens: agent.usage.inputTokens, outputTokens: agent.usage.outputTokens)
            }
        case .failed(let code, let text):
            entry.outcome = .failed
            entry.code = code
            message = String(text.prefix(200))
            failed = true
        case .timedOut:
            entry.outcome = .timedOut
            failed = true
        case .cancelled:
            entry.outcome = .cancelled
        }
        note(entry, message: message, errorOutput: run.errorOutput, of: hook, isPrivate: run.isPrivate)
        // A shell hook whose interpreter changed pauses for Review, also after a test.
        if entry.code == "scriptChanged" { pauseHook(hook.id, .scriptChanged, stopping: true) }
        guard failed, !run.isTest else { return }
        dayCounts[hook.id] = dayCount(of: hook.id).adding(failures: 1)
    }

    private func recordSkip(of run: HookRun, _ reason: HookRunEntry.SkipReason) {
        guard let hook = hook(withID: run.hookID) else { return }
        recordSkip(of: hook, event: run.event, reason, isPrivate: run.isPrivate)
    }

    /// A hook past a limit notes one skip of it a minute, or a day for its runs a day, since a page that reloads itself would otherwise note one at each load. Keep Nothing keeps the skip in memory only, as for a run.
    private func recordSkip(of hook: Hook, event: BrowserEvent, _ reason: HookRunEntry.SkipReason, isPrivate: Bool = false) {
        let date = Date()
        switch reason {
        case .rateLimit, .budget:
            if let last = loggedSkips[hook.id]?[reason], date.timeIntervalSince(last) < 60 { return }
        case .dailyLimit:
            if let last = loggedSkips[hook.id]?[reason], Calendar.current.isDate(last, inSameDayAs: date) { return }
        case .loop, .dropped:
            break
        }
        loggedSkips[hook.id, default: [:]][reason] = date
        var entry = Self.entry(for: hook, event: event, outcome: .skipped, date: date, isTest: false)
        entry.reason = reason
        note(entry, message: nil, of: hook, isPrivate: isPrivate)
    }

    /// Keep the Session and Keep Activity Only log the entry and keep it in the hook's last runs, with a shell script's standard error in memory; Keep Nothing keeps the last run's reduced summary in memory only. A private window's run is kept in the hook's last runs in memory only, whatever the hook keeps, and never reaches `hooks-activity.json`.
    private func note(_ entry: HookRunEntry, message: String?, errorOutput: String? = nil, of hook: Hook, isPrivate: Bool = false) {
        guard !isPrivate || !endedPrivateSessions.contains(entry.persona) else { return }
        var summary = HookRunSummary(entry, message: message, errorOutput: errorOutput)
        summary.privateSessionID = isPrivate ? entry.persona : nil
        let previous = lastRuns[hook.id] ?? []
        let runs: [HookRunSummary]
        if hook.record == .none {
            runs = [summary.reduced]
        } else {
            if !isPrivate { log.record(entry) }
            runs = Array((previous + [summary]).suffix(Self.keptRunSummaries))
        }
        lastRuns[hook.id] = runs
        let left = Set(previous.map(\.id)).subtracting(runs.map(\.id))
        if !left.isEmpty { runsDidLeave?(left) }
    }

    /// The entry's event, subject, site, and Persona; never a title, a name, a path, or a query.
    static func entry(for hook: Hook, event: BrowserEvent, outcome: HookRunEntry.Outcome, date: Date, isTest: Bool) -> HookRunEntry {
        HookRunEntry(date: date, hook: hook.id, event: event.kind, subject: HookRunEntry.subject(of: event), site: event.urls.first.flatMap(AgentActivityEntry.site(of:)),
                     persona: event.personaID, outcome: outcome, test: isTest)
    }

    /// The last runs that the run log holds for hooks at the first two record levels.
    private static func summaries(of entries: [HookRunEntry], for hooks: [Hook]) -> [UUID: [HookRunSummary]] {
        let logged = Set(hooks.filter { $0.record != .none }.map(\.id))
        var summaries: [UUID: [HookRunSummary]] = [:]
        for entry in entries where logged.contains(entry.hook) {
            summaries[entry.hook, default: []].append(HookRunSummary(entry, message: nil))
        }
        return summaries.mapValues { Array($0.suffix(keptRunSummaries)) }
    }

    /// Returns only today's run and failure counts for a hook.
    private func dayCount(of id: UUID) -> HookDayCount {
        let today = Calendar.current.startOfDay(for: Date())
        guard let count = dayCounts[id], count.day == today else { return HookDayCount(day: today, runs: 0, failures: 0) }
        return count
    }

    /// Increments a hook's run count for today.
    private func countRun(of id: UUID) {
        dayCounts[id] = dayCount(of: id).adding(runs: 1)
    }
}

extension HookDayCount {
    func adding(runs: Int = 0, failures: Int = 0) -> HookDayCount {
        HookDayCount(day: day, runs: self.runs + runs, failures: self.failures + failures)
    }
}

// MARK: - Runs

/// One match of a hook to an event, from its step's post to its end.
@MainActor
final class HookRun {
    /// Why the registry's own checks declined the run after its delay.
    enum Decline {
        case inactive, dailyLimit, subjectGone, documentChanged
    }

    let id = UUID()
    let hookID: UUID
    let event: BrowserEvent
    let closedTab: AgentRunClosedTab?
    let isTest: Bool
    var declined: Decline?
    /// When its script started.
    var startedAt: ContinuousClock.Instant?
    var outcome: HookRunOutcome?
    /// The end of a shell script's standard error, for the hook's last runs.
    var errorOutput: String?
    var runner: (any HookScriptRunning)?
    var didTimeOut = false

    /// Whether the event is a private window's, whose records stay in memory.
    let isPrivate: Bool

    init(hookID: UUID, event: BrowserEvent, closedTab: AgentRunClosedTab?, isTest: Bool, isPrivate: Bool = false) {
        self.hookID = hookID
        self.event = event
        self.closedTab = closedTab
        self.isTest = isTest
        self.isPrivate = isPrivate
    }

    func cancelScript() {
        runner?.cancel(run: id)
        runner = nil
    }
}

// MARK: - Hooks from outside programs

extension HookOrigin {
    /// The identity of the outside program that added the hook.
    var programKey: AgentClientIdentity.Key? {
        if case .outsideClient(let key, _) = self { return key }
        return nil
    }
}

extension HookRegistry: AgentHookRegistrar {
    /// Lists only the hooks added by this outside program.
    public func hooks(addedBy client: AgentClientIdentity.Key) -> [AgentHookSummary] {
        hooks.filter { $0.origin.programKey == client }.map { hook in
            let state: String
            switch hook.state {
            case .active: state = "active"
            case .paused(let reason): state = "paused (\(reason.rawValue))"
            }
            let lastRun = lastRuns[hook.id]?.last.map { "\($0.date.ISO8601Format()) \($0.outcome.rawValue)" }
            return AgentHookSummary(id: hook.id, name: hook.name, trigger: hook.trigger.situationSentence, state: state, lastRun: lastRun)
        }
    }

    /// Removes a hook only when this outside program added it. Throws when the removal could not be saved, which leaves the hook in place.
    public func remove(_ id: UUID, addedBy client: AgentClientIdentity.Key) throws -> Bool {
        guard isReady, hooks.contains(where: { $0.id == id && $0.origin.programKey == client }) else { return false }
        try removeSavedHook(id)
        return true
    }

    /// Rechecks outside programs' hooks against the grants now in force.
    public func grantsDidChange(inForce clients: Set<AgentClientIdentity.Key>) {
        reportedPrograms = clients
        applyProgramGrants()
    }

    /// Whether the hook's origin lets it run now: an outside program's hook waits for the first report of the grants in force, which the agents' service sends once it has checked `agent.json`, so that a hook whose grant ended while Arch was closed never runs before it pauses.
    func mayRunProgramHook(_ hook: Hook) -> Bool {
        hook.origin.programKey == nil || appliedPrograms != nil
    }

    /// Whether the program had a grant in force at the last report.
    private func hasGrant(_ client: AgentClientIdentity.Key) -> Bool {
        appliedPrograms?.contains(client) == true
    }

    /// Pauses with `grantEnded` each active hook whose program had a grant in force and now has none. The first time after launch, every program that added a hook counts as having had one, so that a hook whose grant ended while Arch was closed, as one until Arch quits does, pauses then.
    private func applyProgramGrants() {
        guard isReady, let clients = reportedPrograms else { return }
        let before = appliedPrograms ?? Set(hooks.compactMap(\.origin.programKey))
        appliedPrograms = clients
        var changed = false
        for index in hooks.indices where hooks[index].state == .active {
            guard let key = hooks[index].origin.programKey, before.contains(key), !clients.contains(key) else { continue }
            hooks[index].state = .paused(.grantEnded)
            cancelRuns(of: hooks[index])
            changed = true
        }
        if changed { persist() }
    }

    /// Adds the hook as the program's grant level decides: Read Only refuses, Ask Before Acting shows a proposal sheet, and Act in Agent Tabs and Always Allow add it at once. While Confirm with Touch ID is on, Touch ID or the login password confirms it first. The calling task's cancellation, as when the program's connection closes, closes the sheet as unanswered, and a program whose access ended or that left while the sheet showed adds nothing.
    public func propose(_ proposal: AgentHookProposal, from client: AgentClientIdentity, grant: AgentGrant) async -> AgentHookDecision {
        guard isReady else { return .refused("Arch has not read its hooks yet. Try again in a moment.") }
        if let problem = HookScriptRunner.problem(in: proposal.script) { return .refused(problem) }
        let hook: Hook
        do {
            hook = try Self.checked(Self.hook(from: proposal, client: client))
        } catch {
            return .refused(error.localizedDescription)
        }
        guard AgentModeVerdict.standard(grant.level) != .refuses else { return .refused("Read Only does not add hooks.") }
        if AgentModeVerdict.standard(grant.level) == .asks {
            guard let proposalPrompt else { return .refused("Arch cannot show the proposal now.") }
            let allowed = await proposalPrompt.ask(review(of: hook, script: proposal.script, client: client))
            // The program's access may have ended, or the program left, while the sheet showed.
            guard hasGrant(client.key) else { return .refused("The program's access to Arch ended while you answered.") }
            guard allowed, !Task.isCancelled else {
                return .declined(Task.isCancelled ? "The program left before you answered." : "You did not allow the hook \u{201C}\(hook.name)\u{201D}.")
            }
        }
        if confirmsWithTouchID {
            guard await authenticator.authenticate(reason: localized("add the hook \u{201C}\(hook.name)\u{201D} from \u{201C}\(client.displayName)\u{201D}")) else {
                return .declined("Arch did not add the hook, since Touch ID or the login password did not confirm it.")
            }
            guard hasGrant(client.key) else { return .refused("The program's access to Arch ended while you answered.") }
            guard !Task.isCancelled else { return .declined("The program left before Arch added the hook.") }
        }
        do {
            try add(hook, script: proposal.script)
        } catch {
            return .refused(error.localizedDescription)
        }
        return .added(hook.id)
    }

    /// An in-app session's proposal, which the session's mode already allowed: added at once without a sheet as a hook of the user's own, since the user asked for it in Arch and may edit it freely.
    public func addFromSession(_ proposal: AgentHookProposal, sessionTitle: String) async -> AgentHookDecision {
        guard isReady else { return .refused("Arch has not read its hooks yet. Try again in a moment.") }
        let client = AgentClientIdentity(key: .unsigned(path: "arch-agent-session", codeHash: ""), name: sessionTitle,
                                         executablePath: localized("A session in Arch\u{2019}s agent panel"), host: nil, isInterpreter: false)
        if let problem = HookScriptRunner.problem(in: proposal.script) { return .refused(problem) }
        var hook: Hook
        do {
            hook = Self.hook(from: proposal, client: client)
            hook.origin = .user
            hook = try Self.checked(hook)
            try add(hook, script: proposal.script)
        } catch {
            return .refused(error.localizedDescription)
        }
        return .added(hook.id)
    }

    /// The hook a proposal describes: its event's trigger with the defaults, the proposal's filter, `tabs`, `tabs.rename`, and `agent` with the proposal's agent grant, its agent run, record, delay, and time limit, which for an agent hook stays above the run's by 5 seconds, no runs a day, and the program as its origin.
    static func hook(from proposal: AgentHookProposal, client: AgentClientIdentity) -> Hook {
        let trigger: HookTrigger
        switch proposal.event {
        case .tabOpened: trigger = .tabOpened
        case .tabClosed: trigger = .tabClosed(reasons: [])
        case .pageLoaded: trigger = .pageLoaded(loads: proposal.loads == "first" ? .firstAfterOpen : proposal.loads == "every" ? .every : .newAddress, includesRestoredTabs: false)
        case .addressChanged: trigger = .addressChanged(changes: .newHost)
        case .titleChanged: trigger = .titleChanged(sources: [.page])
        case .tabSelected: trigger = .tabSelected
        case .downloadFinished: trigger = .downloadFinished
        case .spaceSwitched: trigger = .spaceSwitched(personaChangesOnly: false)
        }
        var permissions: Set<HookPermission> = proposal.renamesTabs ? [.tabsRename] : []
        if proposal.readsTabs { permissions.insert(.tabs) }
        var agentGrant: AgentRunGrant?
        var timing = HookTiming(for: trigger)
        if let delay = proposal.delay { timing.delay = delay }
        if let timeout = proposal.timeout { timing.timeout = timeout }
        if let options = proposal.agent {
            permissions.insert(.agent)
            agentGrant = AgentHookProposal.agentGrant(for: options)
            timing.timeout = max(proposal.timeout ?? .zero, HookTiming.timeoutIncludingStartup(options.limits.timeout))
        }
        return Hook(name: proposal.name, trigger: trigger, filter: proposal.filter, grant: HookGrant(permissions: permissions, agent: agentGrant), agent: proposal.agent,
                    record: proposal.record, timing: timing, origin: .outsideClient(client.key, name: client.displayName))
    }

    /// What an agent run's tools do, as the proposal sheet and the editor list it. Tools that change the same thing share a name.
    public static func actions(of tools: [String]) -> [String] {
        var actions: [String] = []
        for tool in tools {
            let action = switch tool {
            case AgentToolCatalog.renameTab.name: localized("Rename the tab")
            case "read_text": localized("Read the page text")
            case "snapshot": localized("Read the page outline")
            default: AgentStepText.action(of: tool)
            }
            if !actions.contains(action) { actions.append(action) }
        }
        return actions
    }

    /// What the proposal sheet shows of the hook.
    private func review(of hook: Hook, script: Data, client: AgentClientIdentity) -> HookProposalReview {
        let places: String
        if case .places(let chosen) = hook.filter.scope {
            places = chosen.map { place -> String in
                switch place {
                case .persona(let id): return host.places.first { $0.id == id }?.name ?? localized("Deleted Persona")
                case .space(let id):
                    guard let persona = host.places.first(where: { $0.spaces.contains { $0.id == id } }), let space = persona.spaces.first(where: { $0.id == id }) else { return localized("Deleted Space") }
                    return "\(persona.name) / \(space.name)"
                }
            }.joined(separator: ", ")
        } else {
            places = localized("Everywhere")
        }
        let only = hook.filter.sites.map(\.value).joined(separator: ", "), except = hook.filter.exceptSites.map(\.value).joined(separator: ", ")
        let sites = switch (only.isEmpty, except.isEmpty) {
        case (false, false): localized("only \(only) except \(except)")
        case (false, true): localized("only \(only)")
        case (true, false): localized("all sites except \(except)")
        case (true, true): localized("all sites")
        }
        var permissions: [String] = [hook.grant.permissions.contains(.tabs)
            ? localized("It receives each matching event with tab titles and addresses, and reaches the tabs its situation covers.")
            : localized("It receives each event of its situation without tab titles or addresses, and reaches the tabs its situation covers.")]
        if hook.grant.permissions.contains(.tabsRename) { permissions.append(localized("It can suggest names for the tabs it reaches. Your own names always win.")) }
        var agent: [String] = []
        if let options = hook.agent {
            let record: String
            switch options.record {
            case .none: record = localized("Keeps nothing")
            case .activity: record = localized("Keeps activity only")
            case .session: record = localized("Keeps the session")
            }
            let access = options.tabAccess == .page
                ? localized("Runs an agent for this hook with the titles, addresses, and text of the tabs it reaches.")
                : localized("Runs an agent for this hook with the titles and addresses of the tabs it reaches.")
            let logging = options.record == .none
                ? localized("The agent replies to the script. Arch does not log agent activity.")
                : localized("The agent replies to the script. Arch logs each run and tool call.")
            permissions.append([access, logging].joined(separator: " "))
            let actions = Self.actions(of: options.tools)
            let model: String
            switch options.model {
            case .tier(let tier):
                let first = ai.settings.route(for: .tier(tier)).models.first.map { ai.settings.title(of: $0) }
                model = first.map { localized("\(tier.title) tier \u{00B7} \($0)") } ?? localized("\(tier.title) tier, which has no model yet")
            case .models(let models):
                model = models.first.map { ai.settings.title(of: $0) } ?? localized("No model")
            }
            agent = [
                localized("Model: \(model)"),
                localized("Record: \(record)"),
                localized("Actions: \(actions.isEmpty ? localized("None") : actions.joined(separator: ", "))"),
                localized("Limits: \(Int(options.limits.timeout.components.seconds)) seconds, \(options.limits.rounds == 1 ? localized("1 round") : localized("\(options.limits.rounds) rounds")), \(options.limits.toolCalls == 1 ? localized("1 tool call") : localized("\(options.limits.toolCalls) tool calls"))"),
            ]
        }
        return HookProposalReview(clientName: client.displayName, clientPath: client.executablePath, name: hook.name,
                                  situation: "\(hook.trigger.localizedSituationSentence) \u{00B7} \(places) \u{00B7} \(sites)", permissions: permissions, agent: agent,
                                  prompt: hook.agent?.prompt, script: String(decoding: script, as: UTF8.self), asksForTouchID: confirmsWithTouchID)
    }
}
