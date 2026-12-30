// An in-app agent session (docs/agents.md, In the browser; Sessions on the user's CLI): one conversation bound to a space and its Persona, through `AIAgentSession` on the user’s CLI or `AgentAPISession` on a connected HTTP model, with Arch's tools as its only tools. It keeps the transcript, the messages the user queued during a turn, the mode, the site scope, the tab handles, and its ticket, and it holds the tool host's calls until the model's first output and while the user has taken the session over. `AgentService` starts it, binds its `arch-mcp` connections, and runs its calls; the panel shows it.
import AgentControl
import AI
import Darwin
import Foundation

/// The conversation, its streamed events, and its lifetime are common to every in-app session.
@MainActor public protocol AgentSessionRunning: AnyObject {
    var events: AsyncThrowingStream<AIAgentEvent, any Error> { get }
    func checkMessage(_ message: String) throws
    func send(_ message: String) throws
    func retry(_ message: String) throws
    func stop()
    func end(keepingThread: Bool) async
    /// Archives the conversation with the agent's own archive where it has one, as Codex's; false otherwise.
    func archiveThread() async -> Bool
    /// Serves the conversation on another model of the same tool, or another HTTP model, from the next message (`AgentSession.changeModel(to:inPlace:)`).
    func changeModel(to ref: AIModelRef) throws
}

extension AgentSessionRunning {
    public func retry(_ message: String) throws { try send(message) }
}

/// Only a command-line runner binds an MCP ticket and manages child processes.
@MainActor protocol AgentCommandLineRunning: AgentSessionRunning {
    var processID: pid_t? { get }
    var processDidStart: ((pid_t) -> Void)? { get set }
    func toolCallDidStart()
    func toolCallDidEnd()
    func toolListDidChange(_ tools: [String])
    func endProcesses()
    var toolPermission: ((AIAgentToolPermission) async -> AIAgentToolPermission.Answer)? { get set }
}

extension AIAgentSession: AgentCommandLineRunning {}

extension AgentAPISession: AgentSessionRunning {
    public func checkMessage(_ message: String) throws {}
    public func end(keepingThread: Bool) async { end() }
    public func archiveThread() async -> Bool { false }
}

/// Keeps one in-app agent conversation, its runner, tools, transcript, and lifetime.
@MainActor public final class AgentSession: ObservableObject, Identifiable {
    /// Whether Arch or an outside client started the session.
    public enum Origin: Equatable, Sendable {
        /// The user started it in Arch.
        case app
        /// An outside client started it with `arch-cli task` under this grant: the client's text adds nothing to the site scope, Allow follows the grant's Touch ID setting, and `deniesApprovals` denies each approval at once without a card.
        case outsideClient(grantID: UUID, clientName: String, deniesApprovals: Bool)
    }

    /// The current turn or session state shown in the panel.
    public enum State: Equatable, Sendable {
        /// The first turn runs, before the model's first output.
        case starting
        case running
        /// An approval or a question waits for the user.
        case waitingForUser
        /// The last turn ended; the next message continues the session.
        case done
        /// The last turn failed. The same session still accepts messages.
        case turnFailed
        case stopped
        /// The session cannot go on, with the sentence and the panel's action.
        case failed(String, AgentErrorAction?)

        /// The word `sessions/list` and `task/start` report.
        public var name: String {
            switch self {
            case .starting, .running: return "running"
            case .waitingForUser: return "waitingForUser"
            case .done: return "done"
            case .stopped: return "stopped"
            case .turnFailed, .failed: return "failed"
            }
        }
    }

    /// How long a call waits for the model's first output after the start check. The wait while the user has taken the session over follows Settings' in-app approval window (`AgentService.sessionTakeOverWait`).
    static let readyWait: Duration = .seconds(10)

    public let id: UUID
    public let personaID: UUID
    public let spaceID: UUID
    /// The private window's session a task started in a private window runs in, or nil. Its `personaID` and `spaceID` are this ID, its agent tabs open in that private session, the user's tabs it reaches are that session's, and nothing of it is written to disk.
    public let privateSessionID: UUID?
    public var isPrivate: Bool { privateSessionID != nil }
    public let origin: Origin
    /// Set when the composer's feature request started this session, so every runner made for it gets the `arch-feature-request` skill.
    var isFeatureRequest = false
    /// The model the user chose, at the start or later in the panel; nil uses the `agent` route.
    @Published public private(set) var requestedModel: AIModelRef?
    @Published public private(set) var effort: String?
    /// The agent folder's name, from the task's first words; the user can rename it.
    @Published public var title: String
    @Published public private(set) var mode: AgentAccessLevel
    /// The user's tabs the session reaches (`AgentTabRange`), which the panel's mode menu changes at once.
    @Published public internal(set) var tabRange: AgentTabRange = .persona
    /// Called when the user changes the tab range, so that the service keeps it.
    var tabRangeDidChange: (() -> Void)?
    /// The model that holds the conversation, from its first output on.
    @Published public private(set) var model: AIModelRef?
    @Published public private(set) var state = State.starting
    // Keep every delta available to tools and archives immediately. Only coalesce redraws
    // of a growing row. Its first text, new rows and turn boundaries publish synchronously.
    private var pendingRedraw: Task<Void, Never>?
    private var nextRedraw = ContinuousClock.now
    private(set) var transcript = AgentTranscript() {
        willSet {
            if newValue.isStreaming, newValue.items.count == transcript.items.count, .now < nextRedraw {
                guard pendingRedraw == nil else { return }
                pendingRedraw = Task { [weak self, nextRedraw] in
                    do { try await Task.sleep(until: nextRedraw, clock: .continuous) } catch { return }
                    guard !Task.isCancelled else { return }
                    self?.publishTranscript()
                }
            } else {
                pendingRedraw?.cancel()
                publishTranscript()
            }
        }
    }

    private func publishTranscript() {
        pendingRedraw = nil
        nextRedraw = .now + .milliseconds(16)
        objectWillChange.send()
    }

    /// Unsent text shared by the windows showing this conversation, held only for the session's lifetime.
    @Published var messageDraft = ""
    /// The card that was up when the user began the message in the field, which the message then answers.
    @Published var draftReplyCardID: UUID?
    /// The files attached to the message field's draft, which Send adds to the message as paths (`AgentAttachedFiles.message`).
    @Published var messageAttachments: [AgentAttachment] = []
    @Published var messageMentionedTabs: [AgentTabInfo] = []
    /// The skills the running Claude Code process reported, for the message field's "/" list; nil until one does (`AgentSkillChoices`).
    @Published private(set) var skills: [AIAgentSkill]?
    let messageMentionDraft = AgentMentionDraft()
    /// Messages submitted during a turn, which go in order when it ends.
    @Published public private(set) var queuedMessages: [String] = []
    @Published public private(set) var isTurnRunning = false
    /// When the running turn, or the last one, started: the agents indicator's card counts the time from it.
    @Published public private(set) var turnStartedAt: Date?
    /// Take Over: the session's calls wait until Hand Back.
    @Published public private(set) var isTakenOver = false
    @Published public private(set) var hasEnded = false
    /// Set once the runner's end finished, with its processes, folder, and Codex's thread; a quit that ran out of time ends the processes of a session without it.
    private(set) var isCleanedUp = false
    /// The scope's sites, for the panel's header and `session_info`.
    @Published public private(set) var siteScope: [String] = []

    var ticket: AgentSessionTicket?
    /// The tab selected in the window the user last sent from, which the panel or composer sets; nil when no window named one.
    var viewedTabID: (() -> UUID?)?
    /// The handle of a tab the session reaches and agents may read, which the service gives (`AgentService.configure(_:)`); nil for any other tab.
    var viewedTabHandle: ((UUID) -> String?)?
    var scope: AgentSiteScope {
        didSet { siteScope = scope.sites }
    }
    /// What the tool host keeps for the session, as for a grant: its handles, its agent tabs' events and activity, its snapshots, what the user allowed, and the calls that run, which the end of a turn cancels.
    let toolState = AgentGrantState()
    var handles: AgentGrantHandles {
        get { toolState.handles }
        set { toolState.handles = newValue }
    }
    var snapshots: AgentSnapshotStore {
        get { toolState.snapshots }
        set { toolState.snapshots = newValue }
    }
    let ready = AgentGate(isOpen: false)
    let handedBack = AgentGate(isOpen: true)
    private(set) var runner: (any AgentSessionRunning)?
    /// The model Arch last asked the current runner to serve: the one it started on, or the last one it switched to in place. It tells the service whether a model change stays with this runner (`AgentService.changeModel(of:to:)`).
    private(set) var runnerModel: AIModelRef?
    /// Effort is fixed when a runner starts; a different choice requires the next message to use a new one.
    private(set) var runnerEffort: String?
    /// Whether the next message moves the conversation to a new runner for `requestedModel`, as after the user chose a model of another tool or provider.
    private(set) var switchesRunner = false
    /// The service's: gives the session a new runner for `requestedModel` through `replaceRunner(_:processRecord:)` and ends the one it had, and returns true; returns false when the runner turned out to serve the model itself, as once a session on the route's default learned its tool from its first reply, and switched it in place (`switchInPlace(to:)`).
    var switchRunner: (() throws -> Bool)?
    /// The CLI process Arch started last, as it was right after it started.
    private(set) var spawnedProcess: AgentProcessRecord?
    /// Counts what ends the calls of the turn before: a new turn, Stop, a new runner, and the end. A call that waited at a gate runs only when the count is still the one it arrived with.
    private(set) var callEpoch = 0
    /// `callEpoch` as the running turn, or the turn that ran last, began with: a call that arrived with an earlier count belongs to an earlier turn.
    private var turnStartEpoch = 0
    /// A page result started before the user took over stays invalid after Hand Back.
    private(set) var takeoverGeneration = 0
    /// The tab currently being read, keyed by each host call so overlapping reads retain their own lifetime.
    private var readingTabs: [(call: UUID, tab: UUID)] = []
    var latestActiveTab: UUID? { readingTabs.last?.tab }

    func beganReading(_ tabID: UUID) -> UUID {
        let call = UUID()
        readingTabs.append((call, tabID))
        return call
    }

    func recordRead(_ page: AgentReadPage) {
        transcript.read(page)
    }

    func finishedReading(_ call: UUID) { readingTabs.removeAll { $0.call == call } }

    private(set) var callsThisTurn = 0
    private(set) var callsThisSession = 0
    /// The last tool list reported to the runner, so that a later `tools/list` answer that differs reaches it once.
    var reportedTools: [String]
    /// The service's: tells the session's connections that their tools changed, after a mode change.
    var modeDidChange: (() -> Void)?
    /// The tools of the user's own MCP servers that the user allowed for this session, by full name.
    var allowedToolServerTools: Set<String> = []
    /// Ends every card this session owns, questions and tab requests, when its turn ends, it is stopped or taken over, or it ends.
    var dismissQuestions: (() -> Void)?
    /// Withdraw outstanding tab requests that display a tab whose sharing has changed.
    var attachmentDidChange: ((UUID) -> Void)?
    private(set) var acceptsQuestions = false

    func setWaitingForAnswer(_ waiting: Bool) {
        guard isTurnRunning, !hasEnded, !isTakenOver, acceptsQuestions else { return }
        if waiting { state = .waitingForUser }
        else if state == .waitingForUser { state = .running }
    }
    /// Closes the browser tabs the session still owns before waiting for its model to end.
    var closeOwnedTabs: (() -> Void)?
    /// Forgets the HTTP sign-ins the session's agent answered, which last for the session at most.
    var endSignIns: (() -> Void)?
    /// The service's: what the session did, for the `task/event` notifications of the client that started it.
    var taskEvent: ((AgentTaskEvent.Kind, String) -> Void)?
    /// The service's: one sentence and an action for an error, with the tool's name.
    var describe: (AIError) -> (String, AgentErrorAction?) = { ($0.localizedDescription, .retry) }
    /// Available through session_info after the model starts, while the user still shares the source page.
    var readerExcerpt: AgentReaderExcerpt?
    private var hasSentFirstMessage = false
    /// When the session started, which a kept conversation keeps.
    var createdAt = Date()
    /// The conversation so far, which the first message to a new runner carries: after the session reopens (`AgentSavedSession.earlierConversation`), or after the user moved it to a model of another tool or provider.
    var earlierConversation: String?
    /// The earlier conversation the runner received but has not answered yet, which a runner that replaces it receives again.
    private var undeliveredConversation: String?
    /// The user's page instructions the agent already had in this session (`AgentInstructions.swift`).
    var deliveredSiteInstructions: Set<UUID> = []
    /// Called after each turn ends, so that the service keeps the conversation.
    var turnDidSettle: (() -> Void)?
    /// Called when the user stops the session, so that its watches end too.
    var didStop: (() -> Void)?
    /// Called on Stop, so that the session's hold on keeping the Mac awake ends (`AgentKeepAwake`).
    var didStopKeepingAwake: (() -> Void)?
    /// What the session's own call asked for itself (stop, archive, or delete), which runs once the turn ends, after the call's result went to the model.
    private var afterTurn: [() -> Void] = []
    private var hasNotedForeignTicket = false

    /// The status shown beside the conversation and its sidebar folder.
    public var statusText: String {
        if isTakenOver && !hasEnded { return localized("You have control") }
        switch state {
        case .starting: return localized("Starting")
        case .running: return localized("Working")
        case .waitingForUser: return localized("Waiting for you")
        case .done: return localized("Done")
        case .turnFailed: return localized("Turn failed")
        case .stopped: return localized("Stopped")
        case .failed: return localized("Failed")
        }
    }

    public var items: [AgentTranscriptItem] { transcript.items }

    /// The name of the running turn's latest stage (`begin_stage`), or nil while no turn runs or before the agent names one.
    public var currentStageTitle: String? { isTurnRunning ? transcript.currentStageTitle : nil }

    init(id: UUID = UUID(), title: String, personaID: UUID, spaceID: UUID, privateSessionID: UUID? = nil, origin: Origin, mode: AgentAccessLevel, model: AIModelRef?, effort: String?,
         scope: AgentSiteScope, attachedTabIDs: [UUID], tools: [String]) {
        self.id = id
        self.title = title
        self.personaID = personaID
        self.spaceID = spaceID
        self.privateSessionID = privateSessionID
        self.origin = origin
        self.mode = mode
        requestedModel = model
        self.effort = effort
        self.scope = scope
        siteScope = scope.sites
        reportedTools = tools
        handles.sharedTabIDs = attachedTabIDs
        // A tab the user attached or shares from the panel is one the agent may act in, as far as the session's mode lets it: Read Only refuses and the asking modes ask.
        handles.actingSharedTabIDs = Set(attachedTabIDs)
        for tabID in attachedTabIDs { _ = handles.tabs.handle(for: tabID) }
    }

    /// The title and folder name from the task: its first sentence when it fits in 40 characters, otherwise its first six words, at most 40 characters.
    static func title(forTask task: String) -> String {
        let firstLine = task.split(whereSeparator: \.isNewline).first.map(String.init) ?? task
        if let end = firstLine.indices.first(where: { index in
            let next = firstLine.index(after: index)
            return firstLine[index] == "\u{3002}" || (".?!".contains(firstLine[index]) && (next == firstLine.endIndex || firstLine[next].isWhitespace))
        }) {
            let sentence = firstLine[...end].trimmingCharacters(in: .whitespaces)
            if !sentence.isEmpty, sentence.count <= 40 { return sentence }
        }
        let words = task.split(whereSeparator: \.isWhitespace).prefix(6).joined(separator: " ")
        guard !words.isEmpty else { return localized("Agent Task") }
        return words.count > 40 ? String(words.prefix(39)) + "\u{2026}" : words
    }

    /// A model's title reply as a title: its first line without quotes or a closing period, at most 40 characters; nil when nothing is left.
    static func title(fromReply reply: String) -> String? {
        var line = reply.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        line = line.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'\u{201C}\u{201D}\u{2018}\u{2019}`*#.\u{3002}")))
        guard !line.isEmpty else { return nil }
        return line.count > 40 ? String(line.prefix(39)) + "\u{2026}" : line
    }

    /// The AI interface's error, as its streams end with one.
    static func aiError(_ error: Error) -> AIError {
        error as? AIError ?? .invalidRequest(error.localizedDescription)
    }

    var isFromOutsideClient: Bool {
        if case .outsideClient = origin { return true }
        return false
    }

    /// The grant of the outside client that started the session.
    var grantID: UUID? {
        if case .outsideClient(let grantID, _, _) = origin { return grantID }
        return nil
    }

    /// Who started the session, as the activity log names it.
    var clientName: String {
        if case .outsideClient(_, let name, _) = origin { return name }
        return "Arch"
    }

    /// The name the session's cards lead with, which Touch ID's reason repeats: the outside client's name as Arch verified it for a session the client started, whose title is the client's own words, and otherwise the title.
    var cardName: String {
        isFromOutsideClient ? clientName : title
    }

    // MARK: Runner

    var commandLineRunner: (any AgentCommandLineRunning)? { runner as? any AgentCommandLineRunning }

    /// Starts driving `runner`, whose events the session reads until it ends. `processRecord` reads each CLI process's start time right after it starts.
    func attach(_ runner: any AgentSessionRunning, processRecord: @escaping (pid_t) -> AgentProcessRecord?) {
        self.runner = runner
        runnerModel = requestedModel
        runnerEffort = effort
        // Calls wait again from each CLI process's start until its start check passed and it gave its first output (`ready` or `processReady`), as after a Retry or a Stop's new process.
        commandLineRunner?.processDidStart = { [weak self] processID in
            self?.spawnedProcess = processRecord(processID)
            self?.ready.close()
        }
        if let reporting = runner as? AIAgentSession {
            reporting.skillsDidChange = { [weak self, weak reporting] skills in
                guard let self, let reporting, reporting === self.runner else { return }
                self.skills = skills
                AgentSkillChoices.lastReported = skills
            }
        }
        let events = runner.events
        Task { [weak self] in
            do {
                for try await event in events {
                    guard let self else { return }
                    self.handle(event, from: runner)
                }
                self?.runnerEnded(runner, error: nil)
            } catch {
                self?.runnerEnded(runner, error: Self.aiError(error))
            }
        }
    }

    /// The CLI process that a ticket's peer must descend from: the one running now, as it was when it started.
    var liveProcess: AgentProcessRecord? {
        guard let spawnedProcess, commandLineRunner?.processID == spawnedProcess.processID else { return nil }
        return spawnedProcess
    }

    /// Applies one runner event to the model, transcript, task stream, and turn state.
    private func handle(_ event: AIAgentEvent, from runner: any AgentSessionRunning) {
        guard runner === self.runner else { return }
        switch event {
        case .ready(let ref):
            model = ref
            undeliveredConversation = nil
            ready.open()
            if state == .starting { state = .running }
        case .modelChanged(let ref):
            model = ref
        case .processReady:
            ready.open()
        case .text(let text):
            transcript.replyText(text)
            taskEvent?(.text, text)
        case .thinking(let text):
            transcript.thinkingText(text)
        case .usage(let usage):
            transcript.usage(usage)
        case .notice(let text):
            transcript.append(.notice(text))
            taskEvent?(.notice, text)
        case .turnFinished(let end):
            transcript.endTurn(model: model)
            switch end {
            case .completed: taskEvent?(.turnFinished, "The turn ended.")
            case .stopped: taskEvent?(.turnFinished, "The turn was stopped.")
            case .turnLimit:
                transcript.append(.notice(localized("The tool's limit of model requests for one message ended the turn.")))
                taskEvent?(.turnFinished, "The tool's limit of model requests for one message ended the turn.")
            }
            turnEnded(end == .stopped ? .stopped : .done)
        case .turnFailed(let error):
            let (sentence, action) = describe(error)
            transcript.append(.error(sentence, action))
            taskEvent?(.failed, sentence)
            turnEnded(.turnFailed)
        }
    }

    /// The runner's events ended: after `end(keepingThread:)` without an error, or with the error that ended the session, as when no model started it or a start check refused the tool.
    private func runnerEnded(_ runner: any AgentSessionRunning, error: AIError?) {
        guard runner === self.runner else { return }
        isTurnRunning = false
        if error == nil { queuedMessages = [] }
        endCallsOfTheTurn()
        _ = runAfterTurn()
        guard let error, !hasEnded else { return }
        var (sentence, action) = describe(error)
        // A conversation never moves to another model on its own, so Retry stays for a session no model held; the model menu moves it to a new runner.
        if model != nil, action == .retry { action = nil }
        transcript.append(.error(sentence, action))
        state = .failed(sentence, action)
        taskEvent?(.failed, sentence)
        turnDidSettle?()
        // A failed process must not discard unsent messages, including those already waiting for a chosen replacement model.
        if switchesRunner, !queuedMessages.isEmpty { startTurn(queuedMessages.removeFirst()) }
    }

    // MARK: Messages

    /// Sends the user's message, or queues it while a turn runs. A refused message stays in the composer.
    public func send(_ text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !hasEnded, runner != nil else { return }
        if !isFromOutsideClient { try AgentSkillChoices.checkGoal(text, model: requestedModel ?? model) }
        // A message after the user chose a model of another tool or provider goes to a new runner, which checks it; a running turn finishes on the old one, and the switch waits for the queued message.
        if switchesRunner, !isTurnRunning { try moveToNewRunner() }
        guard let runner else { return }
        if case .failed(let sentence, _) = state { throw AgentService.SessionError(message: sentence) }
        try runner.checkMessage(text)
        if isTurnRunning {
            queuedMessages.append(text)
        } else if !queuedMessages.isEmpty {
            // Messages still queued, as after a move to another model that could not start, go first.
            queuedMessages.append(text)
            startTurn(queuedMessages.removeFirst())
        } else {
            startTurn(text)
        }
    }

    /// Starts a turn that Arch sends, as when one of the session's watches fires: the transcript shows `notice`, and the model receives `message`. Nothing starts while a turn runs, the user has taken the session over, or the session has ended or failed; the caller then tells the agent another way.
    @discardableResult
    func startArchTurn(notice: String, message: String) -> Bool {
        guard !hasEnded, !isTurnRunning, !isTakenOver, runner != nil else { return false }
        if case .failed = state { return false }
        startTurn(message, notice: notice)
        return isTurnRunning
    }

    /// Serves the conversation on another model from the next message; a running turn finishes on its model, and the model the session reports follows once that message starts. `inPlace` keeps the runner, which switches itself (`AgentSessionRunning.changeModel(to:)`): Claude Code's `set_model`, Codex's `resume -m`, or the next HTTP request. Otherwise, or when the runner cannot take the model, the next message goes to a new runner for it, which receives the conversation so far first (`moveToNewRunner()`).
    func changeModel(to ref: AIModelRef, inPlace: Bool) {
        guard !hasEnded, runner != nil else { return }
        if inPlace, ref == requestedModel, effort == runnerEffort, !switchesRunner { return }
        switchesRunner = !(inPlace && switchInPlace(to: ref))
        requestedModel = ref
    }

    func changeEffort(to effort: String?) {
        guard !hasEnded, runner != nil, self.effort != effort else { return }
        self.effort = effort
        switchesRunner = true
    }

    /// Has the current runner serve `ref` from the next message, without asking it when Arch already asked it for that model. False when the runner refuses.
    func switchInPlace(to ref: AIModelRef) -> Bool {
        guard let runner, effort == runnerEffort else { return false }
        if ref == runnerModel { return true }
        guard (try? runner.changeModel(to: ref)) != nil else { return false }
        runnerModel = ref
        return true
    }

    /// Gives the session a new runner for `requestedModel` and has its first message carry the conversation so far, since the old runner's own does not move. A conversation reopened after Arch quit that no runner received yet keeps its own text. A retry leaves out the message it sends again.
    private func moveToNewRunner(retrying: Bool = false) throws {
        guard let switchRunner else { throw AgentService.SessionError(message: localized("This session cannot move to another model.")) }
        var items = transcript.items
        // A retry's message and what its failed turn added after it go with the message, not before it.
        if retrying, let last = items.lastIndex(where: { if case .user = $0.kind { return true } else { return false } }) { items.removeSubrange(last...) }
        let carried = earlierConversation ?? AgentSavedSession.earlierConversation(
            items, context: "which another model held until the user moved it to you, without tool results. The session's tabs and tab handles still stand, and session_info lists them; continue from it.")
        let moved = try switchRunner()
        switchesRunner = false
        if moved { earlierConversation = carried }
    }

    /// Archives the conversation with the agent's own archive where it has one (`AgentSessionRunning.archiveThread()`).
    func archiveThread() async -> Bool {
        await runner?.archiveThread() ?? false
    }

    /// Fills a reopened session with its kept conversation and the time it started.
    func restore(_ saved: AgentSavedSession) {
        transcript.restore(saved.transcriptItems)
        createdAt = saved.createdAt
        earlierConversation = saved.earlierConversation
        if let range = saved.tabRange { tabRange = range }
        isFeatureRequest = saved.isFeatureRequest == true
    }

    /// The conversation as Arch keeps it.
    func saved(at date: Date) -> AgentSavedSession {
        // The model the user chose, or nil for the route's default; the model that answered may not be one the route offers.
        AgentSavedSession(id: id, title: title, personaID: personaID, spaceID: spaceID, mode: mode, tabRange: tabRange, model: requestedModel,
                          effort: effort, isFeatureRequest: isFeatureRequest ? true : nil, createdAt: createdAt, updatedAt: date, archivedAt: nil, items: items.map(AgentSavedSession.Item.init))
    }

    /// Whether the message field holds text or an attached file to send.
    var hasDraft: Bool {
        !messageDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !messageAttachments.isEmpty
    }

    func sendDraft() throws {
        guard hasDraft, !hasEnded, runner != nil else { return }
        try send(AgentAttachedFiles.message(messageDraft, attaching: messageAttachments))
        clearDraft()
    }

    /// Takes the message field's text and files as the user's instruction for a waiting card. Its addresses stay out of the scope, since it may name the very address it turns down.
    func takeDraftAsReply() -> String {
        let message = AgentAttachedFiles.message(messageDraft, attaching: messageAttachments).trimmingCharacters(in: .whitespacesAndNewlines)
        clearDraft()
        return message
    }

    private func clearDraft() {
        messageDraft = ""
        messageAttachments = []
        messageMentionedTabs = []
        messageMentionDraft.document = AgentMentionDocument(text: "")
    }

    /// Removes a queued message only when its index is still valid.
    public func removeQueuedMessage(at index: Int) {
        guard queuedMessages.indices.contains(index) else { return }
        queuedMessages.remove(at: index)
    }

    /// Send Now: the queued message at `index` goes ahead of the others, and the running turn stops as at Stop but keeps the queue, so the message starts the next turn when the stopped turn ends and the other queued messages follow in their order. With no turn running, it starts at once. Throws the reason in a session that failed, unless the user chose another model for it; the message then stays queued.
    public func sendQueuedMessageNow(at index: Int) throws {
        guard queuedMessages.indices.contains(index), !hasEnded, runner != nil else { return }
        if case .failed(let sentence, _) = state, !switchesRunner { throw AgentService.SessionError(message: sentence) }
        if !isFromOutsideClient { try AgentSkillChoices.checkGoal(queuedMessages[index], model: requestedModel ?? model) }
        if index > 0 { queuedMessages.insert(queuedMessages.remove(at: index), at: 0) }
        if isTurnRunning {
            stopRunningTurn()
        } else {
            startTurn(queuedMessages.removeFirst())
        }
    }

    /// Sends one message to the runner; a retry sends the last one again without showing it twice.
    private func startTurn(_ text: String, isRetry: Bool = false, notice: String? = nil) {
        let goal = notice == nil && !isFromOutsideClient ? AgentSkillChoices.goalCondition(in: text) : nil
        if switchesRunner || goal != nil {
            do {
                if goal != nil { try AgentSkillChoices.checkGoal(text, model: requestedModel ?? model) }
                if switchesRunner { try moveToNewRunner(retrying: isRetry) }
            } catch {
                if isRetry { return noteError(error) }
                // Retry would resend an earlier message, so the error offers none. A queued message waits at the front of the queue, where Send Now tries the move again; Arch's own message, as a watch's, is not the user's to send.
                if notice == nil { queuedMessages.insert(text, at: 0) }
                let message = describe(Self.aiError(error)).0
                if notice != nil, case .error(let last, nil)? = items.last?.kind, last == message { return }
                transcript.append(.error(message, nil))
                return
            }
        }
        guard let runner else { return }
        transcript.beginTurn(text, isRetry: isRetry, notice: notice)
        // The user's own addresses join the scope; an outside client's never do, nor Arch's.
        if !isFromOutsideClient, notice == nil { scope.addAddresses(inUserText: text) }
        callsThisTurn = 0
        callEpoch += 1
        turnStartEpoch = callEpoch
        let words = goal == nil ? text : ""
        var message = hasSentFirstMessage ? words : AgentSessionPreamble.firstMessage(words, attachedTabHandles: handles.sharedTabIDs.map { handles.tabs.handle(for: $0) })
        // The user's own message says which tab they are looking at, by handle only, so "this page" has a referent; Arch's own turns and outside clients' do not.
        if notice == nil, !isFromOutsideClient, let tabID = viewedTabID?(), let handle = viewedTabHandle?(tabID) {
            message = AgentSessionPreamble.viewedTab(handle) + message
        }
        let earlier = earlierConversation
        if let earlier {
            message = earlier + message
            earlierConversation = nil
            undeliveredConversation = earlier
        }
        do {
            if let goal {
                // A queued command may now be on another provider. Never deliver it as a prompt.
                guard let cli = runner as? AIAgentSession else {
                    throw AgentService.SessionError(message: localized("Choose a Claude Code model that supports /goal."))
                }
                try cli.sendGoal(condition: goal, context: message, isRetry: isRetry)
            } else if isRetry {
                try runner.retry(message)
            } else {
                try runner.send(message)
            }
            hasSentFirstMessage = true
            acceptsQuestions = true
            turnStartedAt = Date()
            isTurnRunning = true
            state = model == nil ? .starting : .running
        } catch {
            // The runner did not take the message, so the next one carries the earlier conversation.
            if let earlier {
                earlierConversation = earlier
                undeliveredConversation = nil
            }
            let (sentence, action) = describe(Self.aiError(error))
            transcript.append(.error(sentence, action))
        }
    }

    /// Ends this turn's calls and starts the next queued message if the session remains open.
    private func turnEnded(_ next: State) {
        endCallsOfTheTurn()
        isTurnRunning = false
        state = next
        turnDidSettle?()
        guard !runAfterTurn(), !queuedMessages.isEmpty, !hasEnded else { return }
        startTurn(queuedMessages.removeFirst())
    }

    /// Runs `action` once the running turn ends, or at once when no turn runs; a turn that ran it starts no queued message.
    func whenTurnEnds(_ action: @escaping () -> Void) {
        if isTurnRunning, !hasEnded { afterTurn.append(action) } else { action() }
    }

    /// Runs the actions waiting for the turn's end; true when there were any.
    private func runAfterTurn() -> Bool {
        let actions = afterTurn
        afterTurn = []
        for action in actions { action() }
        return !actions.isEmpty
    }

    /// Stop: the running turn ends and the queued messages go; the next message continues the session.
    public func stop() {
        queuedMessages = []
        stopRunningTurn()
        didStop?()
        didStopKeepingAwake?()
    }

    /// Ends the running turn and its calls, leaving the queued messages to `turnEnded(_:)`.
    private func stopRunningTurn() {
        snapshots = AgentSnapshotStore()
        endCallsOfTheTurn()
        runner?.stop()
    }

    /// The calls waiting at a gate from the turn that ended go on with a refusal, and none of them runs later, as at a Hand Back after Stop. The calls the tool host still runs are cancelled and its cards withdrawn, so that no step the user allows runs after its turn.
    private func endCallsOfTheTurn() {
        if state == .waitingForUser { state = .running }
        acceptsQuestions = false
        dismissQuestions?()
        toolState.cancelCalls()
        // The navigations of written addresses go on, but a hop of one that leaves the scope is refused from now on, since no call asks the user.
        toolState.stopAwaitingLoads()
        callEpoch += 1
        ready.release()
        handedBack.release()
    }

    /// The refusal of a call that arrived at `epoch` after its turn ended or its session was stopped, which also stands for a call Stop ended while it ran, such as a command run_command stopped.
    func staleCallResult(arrivedAt epoch: Int) -> AgentToolResult? {
        guard epoch != callEpoch || hasEnded else { return nil }
        return AgentToolResult(status: .refused, code: "stopped", text: "The turn this call belonged to ended, so Arch did not run it, or stopped it if it was already running.")
    }

    /// Retry after a failed turn: the last message again.
    public func retryLastMessage() {
        guard !isTurnRunning, !hasEnded, let text = transcript.lastUserMessage else { return }
        startTurn(text, isRetry: true)
    }

    /// An error that is not the runner's, such as a skill folder that could not be written for a retry.
    func noteError(_ error: Error) {
        // Retry fits only an error that another try can get past; Agent Tasks switched off or a removed model offers AI Settings.
        let (sentence, action) = describe(Self.aiError(error))
        transcript.append(.error(sentence, action))
    }

    // MARK: Mode and take-over

    /// The panel's mode menu, which raises the mode only after the user confirms it. The session's connections learn that their tools changed.
    public func setTabRange(_ range: AgentTabRange) {
        guard range != tabRange, !hasEnded else { return }
        tabRange = range
        tabRangeDidChange?()
    }

    public func setMode(_ newMode: AgentAccessLevel) {
        guard newMode != mode, !hasEnded else { return }
        mode = newMode
        modeDidChange?()
    }

    /// Take Over: the session pauses, and its calls wait until Hand Back.
    public func takeOver() {
        guard !hasEnded, !isTakenOver else { return }
        toolState.acting?.clear(ownerID: id)
        takeoverGeneration += 1
        if state == .waitingForUser { state = .running }
        isTakenOver = true
        dismissQuestions?()
        snapshots = AgentSnapshotStore()
        handedBack.close()
    }

    /// Resumes calls paused when the user took over the session.
    public func handBack() {
        guard !hasEnded, isTakenOver else { return }
        isTakenOver = false
        handedBack.open()
    }

    // MARK: The tool host

    /// Counts a call that reaches the tool host, for this user turn and for the session; no count stops a call.
    func countCall() {
        callsThisTurn += 1
        callsThisSession += 1
    }

    /// A tool step from the host, for a call that arrived at `epoch`. A call that Stop or Send Now ended may finish after its turn ended, and after the next turn began: its step joins the turn it belongs to, before that turn's footer, so the stopped turn folds with all its steps and the new message's turn does not start with an old step.
    func record(_ step: AgentStep, arrivedAt epoch: Int? = nil) {
        if let epoch, epoch < turnStartEpoch || !isTurnRunning {
            transcript.appendLate(.step(step), afterNewerTurn: isTurnRunning)
        } else {
            transcript.append(.step(step))
        }
        taskEvent?(.step, step.sourceSentence ?? step.sentence)
    }

    /// A notice of Arch's in the transcript, such as for a watch the user's action ended.
    func note(_ text: String) {
        transcript.append(.notice(text))
    }

    /// A ticket from a process outside the session's tree, once per session.
    func noteForeignTicketUse() {
        guard !hasNotedForeignTicket else { return }
        hasNotedForeignTicket = true
        transcript.append(.notice(localized("Another program tried to use this session\u{2019}s access.")))
    }

    /// A tab the user shares later, with its handle; its site joins the scope.
    func share(tabID: UUID, url: URL?, acting: Bool = true) -> String {
        if acting { handles.actingSharedTabIDs.insert(tabID) } else { handles.actingSharedTabIDs.remove(tabID) }
        if !handles.sharedTabIDs.contains(tabID) {
            objectWillChange.send()
            handles.sharedTabIDs.append(tabID)
            attachmentDidChange?(tabID)
        }
        if let url { scope.add(url) }
        return handles.tabs.handle(for: tabID)
    }

    /// Removes a shared tab, its handles and snapshots, and any reader excerpt from the session.
    func unshare(tabID: UUID) {
        guard handles.sharedTabIDs.contains(tabID) else { return }
        objectWillChange.send()
        snapshots.remove(tabID)
        handles.sharedTabIDs.removeAll { $0 == tabID }
        handles.actingSharedTabIDs.remove(tabID)
        attachmentDidChange?(tabID)
        handles.actingSharedTabIDs.remove(tabID)
        handles.tabs.remove(tabID)
        if readerExcerpt?.tabID == tabID { readerExcerpt = nil }
    }

    // MARK: Ending

    /// Ends the session: its calls stop waiting, and its CLI processes and folder go, with Codex's copy of the thread unless `keepingThread`.
    func end(keepingThread: Bool) async {
        guard endAccess(because: "The session was deleted.") else { return }
        await finishEnding(keepingThread: keepingThread)
    }

    /// Ends authority synchronously before process cleanup can suspend.
    @discardableResult func endAccess(because reason: String) -> Bool {
        guard !hasEnded else { return false }
        hasEnded = true
        snapshots = AgentSnapshotStore()
        readerExcerpt = nil
        messageDraft = ""
        messageAttachments = []
        messageMentionedTabs = []
        messageMentionDraft.document = AgentMentionDocument(text: "")
        queuedMessages = []
        endCallsOfTheTurn()
        taskEvent?(.failed, reason)
        ready.shut()
        handedBack.shut()
        if isTurnRunning || state == .starting || state == .running { state = .stopped }
        isTurnRunning = false
        closeOwnedTabs?()
        endSignIns?()
        return true
    }

    func finishEnding(keepingThread: Bool) async {
        await runner?.end(keepingThread: keepingThread)
        isCleanedUp = true
    }

    /// At quit, after the time to end the session ran out: the CLI's process group ends at once.
    func endProcessesAtQuit() {
        commandLineRunner?.endProcesses()
    }

    /// Gives the session a new runner: after one that failed, as Retry does when no model started it, or for a model of another tool or provider. The first message goes again with the preamble, and with the earlier conversation the old runner never answered.
    func replaceRunner(_ newRunner: any AgentSessionRunning, processRecord: @escaping (pid_t) -> AgentProcessRecord?) {
        hasSentFirstMessage = false
        if earlierConversation == nil { earlierConversation = undeliveredConversation }
        undeliveredConversation = nil
        // The service makes every runner for `requestedModel`, so a Retry's new runner also completes a pending switch.
        switchesRunner = false
        model = nil
        spawnedProcess = nil
        snapshots = AgentSnapshotStore()
        callEpoch += 1
        ready.close()
        state = .starting
        attach(newRunner, processRecord: processRecord)
    }
}
