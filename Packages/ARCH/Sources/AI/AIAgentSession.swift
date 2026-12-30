// Agent sessions on the user's CLI (`docs/agents.md`, Sessions on the user's CLI ▸ The runner): `AIAgentSession` runs Claude Code as one long-lived process or Codex as one process per turn, with Arch's MCP server as the only source of tools, and turns their streams into `AIAgentEvent`s. The `Agent` module (VII.11 and VII.17) gives it the server to start, the tool lists the server offers, and the host's tool calls; the AI module depends on nothing of it.
import Darwin
import Foundation

extension AIFeatureID {
    /// Agent sessions, which `AgentService` registers.
    public static let agent = AIFeatureID(rawValue: "agent")
}

/// The MCP server a session's CLI starts: `arch-mcp --session` with the session's ticket, which the `Agent` module makes.
public struct AIAgentToolServer: Sendable, Equatable {
    /// `Contents/Helpers/arch-mcp`.
    public var executable: URL
    /// `["--session"]`.
    public var arguments: [String]
    /// `ARCH_AGENT_TICKET`. Claude Code gets it through `mcp.json` in the session folder, Codex through its environment and `env_vars`, never through an argument.
    public var environment: [String: String]
    /// The tools of the server's first `tools/list` answer on the session's connection, by MCP name, such as `session_info`. Claude Code's first `init` must list each as `mcp__arch__<name>`.
    public var tools: [String]
    /// How long the CLI waits for the server to start, in seconds, from Arch's settings. Tool-call deadlines use each CLI's supported transport range.
    public var startupTimeoutSeconds: Int

    public init(executable: URL, arguments: [String], environment: [String: String], tools: [String], startupTimeoutSeconds: Int = 20) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.tools = tools
        self.startupTimeoutSeconds = startupTimeoutSeconds
    }
}

/// Arch's skills for one session, in a folder that only that session reads (agent decision 16). The folder is a Claude Code plugin: `.claude-plugin/plugin.json` names `plugin`, and `skills/<name>/SKILL.md` holds each of `names`. Claude Code loads it with `--plugin-dir` and its skill tool, beside the user's own skills (`ClaudeCodeAgent.UserSkills`). Codex lists the user's skills, which the agent reads with `read_file`, and keeps the `guide` topics for Arch's own.
public struct AIAgentSkills: Sendable, Equatable {
    public var folder: URL
    public var plugin: String
    public var names: [String]

    public init(folder: URL, plugin: String, names: [String]) {
        self.folder = folder
        self.plugin = plugin
        self.names = names
    }
}

/// The model route, tool server, limits, and working folder for one CLI agent session.
public struct AIAgentSessionRequest: Sendable {
    public var feature: AIFeatureID
    /// The session's model, a route of that one model under the rules for `route`; nil uses `route`, or the feature's route without one, whose later models serve only when the earlier fail before `ready`, the first model output.
    public var model: AIModelRef?
    /// The route the session names for itself when `model` is nil: a tier or models of its own, under the rules for `AIRequest.route`. A session makes no Activity entry, so it has no `recordsContent`.
    public var route: AIRouteChoice?
    /// The static harness, which holds no session facts (agent decision 12).
    public var instructions: String
    public var toolServer: AIAgentToolServer
    public var id: UUID
    /// The CLI's working folder, which the session makes with mode 0700 and removes at its end.
    public var folder: URL
    /// An effort level the model takes: Claude Code's `--effort`, or one that Codex's catalog lists for the model (`AIService.agentEffortLevels(for:)`). Others are left out.
    public var effort: String?
    public var skills: AIAgentSkills?
    /// Claude Code's model requests per message. Codex relies on the tool host's call and time limits.
    public var maxTurns: Int?
    /// A single message with no persistent CLI thread. The session closes after the turn.
    public var ephemeral: Bool
    /// The hook's approved executable paths and invocation digests.
    public var knownProviders: [AIProviderID: String]? = nil
    /// Claude Code also loads the user's own MCP servers, and asks `AIAgentSession.toolPermission` before each call of their tools. Codex ignores it.
    public var usesToolServers = false
    /// Keep a single instruction policy for the lifetime of a Codex thread.
    public var readsCodexInstructions = false

    public init(feature: AIFeatureID = .agent, model: AIModelRef? = nil, route: AIRouteChoice? = nil, instructions: String, toolServer: AIAgentToolServer,
                id: UUID = UUID(), folder: URL? = nil, effort: String? = nil, skills: AIAgentSkills? = nil, maxTurns: Int? = nil, ephemeral: Bool = false) {
        self.feature = feature
        self.model = model
        self.route = route
        self.instructions = instructions
        self.toolServer = toolServer
        self.id = id
        self.folder = folder ?? AIAgentSession.folder(for: id)
        self.effort = effort
        self.skills = skills
        self.maxTurns = maxTurns
        self.ephemeral = ephemeral
    }
}

/// A call of a tool on one of the user's own MCP servers, which Claude Code asks Arch about before it runs.
public struct AIAgentToolPermission: Sendable, Equatable {
    /// The tool's full name, as `mcp__claude_ai_Notion__notion-search`.
    public var tool: String
    /// The server's name as the tool lists it, as "claude.ai Notion".
    public var server: String
    /// The tool's own name on its server, as `notion-search`.
    public var name: String
    /// The tool's name for people, as "Notion-Search", when it gives one.
    public var displayName: String?
    /// The call's input as indented JSON.
    public var input: String

    public init(tool: String, server: String, name: String, displayName: String?, input: String) {
        self.tool = tool
        self.server = server
        self.name = name
        self.displayName = displayName
        self.input = input
    }

    public enum Answer: Sendable, Equatable {
        case allow
        /// The sentence the model reads.
        case deny(String)
    }
}

/// The reason a CLI agent turn ended without an error.
public enum AIAgentTurnEnd: Sendable, Equatable {
    case completed
    /// Stop ended the turn.
    case stopped
    /// The tool's own limit of model requests per message.
    case turnLimit
}

/// Session events delivered to the caller as the CLI starts, replies, and ends a turn.
public enum AIAgentEvent: Sendable {
    /// The model's first output in the session (Claude Code's first `message_start` after an `init` that passed the start check, or Codex's first item other than an error), with the model that now holds the conversation. A model that fails before it gives way to the route's next.
    case ready(AIModelRef)
    /// The first output of a later CLI process, after its own start check passed, as `ready` is the first process's: a new Claude Code process after one that stopped, or each Codex turn after the first. The `Agent` module holds a session's calls again from each process start until it.
    case processReady
    /// The model the CLI subsequently reports for a reply on the same provider.
    case modelChanged(AIModelRef)
    case text(String)
    case thinking(String)
    /// A turn's tokens, also recorded under the session's feature and model. For Codex, what the turn added to the thread's running total.
    case usage(AIUsage)
    case notice(String)
    case turnFinished(AIAgentTurnEnd)
    /// The turn failed after `ready`; the session goes on with the next message.
    case turnFailed(AIError)
}

/// What a CLI's decoder reads from one line.
enum AIAgentStreamEvent {
    /// Claude Code's `init` that passed the start check, or Codex's `thread.started`.
    case started(threadID: String?)
    /// The model's output: Claude Code's `message_start`, or a Codex item other than an error.
    case output
    case reportedModel(String)
    /// A rejected Claude Code model change; the running process still uses its previous model.
    case modelSwitchRefused(String)
    case text(String)
    case thinking(String)
    case notice(String)
    case usage(AIUsage)
    case turnEnded(AIAgentTurnEnd)
    case turnFailed(AIError)
    /// Claude Code's `can_use_tool` request: a call of one of the user's servers' tools, or nil for one Arch denies without asking.
    case permission(requestID: String, permission: AIAgentToolPermission?, input: [String: Any])
    /// The `skills` of a Claude Code `init` that passed the start check, in a session with a skill folder.
    case skills([String])
}

/// A control request's input, which goes back unchanged in an allow answer.
struct AIAgentSendable: @unchecked Sendable {
    let value: [String: Any]
    init(_ value: [String: Any]) { self.value = value }
}

/// Runs CLI agent turns and translates their output into session events.
@MainActor
public final class AIAgentSession {
    /// Ends when the session ends: without an error after `end(keepingThread:)`, and with one when no model produced output in the first turn or a start check refused the tool.
    public nonisolated let events: AsyncThrowingStream<AIAgentEvent, any Error>
    public let id: UUID
    public let folder: URL
    /// The model that holds the conversation, from `ready` on.
    public private(set) var model: AIModelRef?
    /// The running CLI process, which the `Agent` module checks as an ancestor of the session's `arch-mcp`.
    public private(set) var processID: pid_t?
    /// Codex's thread, which follow-up turns resume.
    public private(set) var threadID: String?
    public private(set) var isTurnRunning = false
    /// Messages sent while a turn runs, which start in order after it.
    public private(set) var queuedMessages: [String] = []
    public private(set) var hasEnded = false
    /// Called right after each CLI process starts, with its process ID, so that the `Agent` module reads its start time for the ticket check as close to the start as it can.
    public var processDidStart: ((pid_t) -> Void)?
    /// Answers a call of a tool on one of the user's own MCP servers (`AIAgentSessionRequest.usesToolServers`); without it, every such call is denied.
    public var toolPermission: ((AIAgentToolPermission) async -> AIAgentToolPermission.Answer)?
    /// The skills the current Claude Code process reported in its `init`, with descriptions (`AIAgentSkillList`), for the panel's "/" list. Called again when a later `init` lists others.
    public var skillsDidChange: (([AIAgentSkill]) -> Void)?
    /// The last list given to `skillsDidChange`.
    public private(set) var skills: [AIAgentSkill]?
    /// The plugin folders and tool of the running Claude Code process, which describe the skills its `init` names.
    private var skillSources: (plugins: [String: URL], tool: AICommandLineConfiguration)?

    /// How long the turn waits for output to start, and then to continue, before it checks its process; the latter pauses while a host tool call runs. A turn whose process is still alive keeps waiting (`idleTimedOut`).
    let firstOutputTimeout: Duration = .seconds(120)
    let outputTimeout: Duration = .seconds(180)
    /// How long Stop waits for Claude Code to end the turn after the interrupt before it ends the process group.
    let stopGrace: Duration = .seconds(3)
    /// How long a Codex process may take to exit after `turn.completed`.
    let exitGrace: Duration = .seconds(5)

    private let continuation: AsyncThrowingStream<AIAgentEvent, any Error>.Continuation
    private let request: AIAgentSessionRequest
    private let feature: AIFeature
    private let service: AIService
    /// The models that may still start the session; from `ready` on, only the one that holds it.
    private var candidates: [AIRouteModel]
    /// The model the user chose for the next message (`changeModel(to:)`).
    private var pendingCandidate: AIRouteModel?
    /// The model name the running Claude Code process serves, from its `--model` or the last `set_model`.
    private var processModel: String?
    private var modelRequestCount = 0
    private var signedInChecked: Set<AIModelRef> = []
    /// The user's messages and the agent's replies, for a new Claude Code process after the previous one stopped.
    private var transcript: [(role: AIMessage.Role, text: String)] = []
    /// The server's latest `tools/list` answer, and the answers on the running process's connection.
    private var currentTools: [String]
    private var offeredTools: [[String]] = []

    private var process: CommandLineProcess?
    private var processKind: AIAgentKind?
    /// Whether the running process has produced output, which `ready` or `processReady` reports once per process.
    private var processHasOutput = false
    /// Held while the session lives, so that another Arch's sweep of leftover folders leaves its folder alone.
    private var folderLock: AIAgentFolderLock?
    /// Counts process starts and ends, so the end of a process Arch already let go reports nothing.
    private var processRun = 0
    private var lines = AIAgentLineBuffer()
    private var claude: ClaudeCodeStreamDecoder?
    private var codex: CodexStreamDecoder?
    private var turn: Turn?
    /// The task that runs the current message, which Stop and `end` cancel while it waits for a slot or the probes.
    private var turnTask: Task<Void, Never>?
    /// Codex's running total for the thread from its last `turn.completed`.
    private var threadUsage: AIUsage?
    /// Whether `exec resume` can find the thread: Codex writes its rollout file at the thread's first `turn.started`, so a process that Stop ended before then leaves a thread that no resume finds (`docs/agents.md`, Codex).
    private var threadIsResumable = false
    /// The running resume's start, which a new thread takes over when Codex finds no rollout for the thread.
    private var runningResume: (message: String, candidate: AIRouteModel, tool: AICommandLineConfiguration, environment: [String: String], probe: AIAgentProbeResult)?
    private var activeToolCalls = 0
    private var idleTimer: Task<Void, Never>?
    private var stopTimer: Task<Void, Never>?
    private var stopCount = 0
    private var isClosed = false

    /// Creates the session folder and locks it before any turn starts.
    init(request: AIAgentSessionRequest, feature: AIFeature, candidates: [AIRouteModel], service: AIService) throws {
        (events, continuation) = AsyncThrowingStream.makeStream()
        self.request = request
        self.feature = feature
        self.candidates = candidates
        self.service = service
        id = request.id
        folder = request.folder
        currentTools = request.toolServer.tools
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            folderLock = try AIAgentFolderLock(folder: folder)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// `$TMPDIR/Arch-Agent-<session UUID>/`.
    public nonisolated static func folder(for id: UUID) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("\(folderPrefix)\(id.uuidString)", isDirectory: true)
    }

    nonisolated static let folderPrefix = "Arch-Agent-"

    /// Removes the session folders an earlier run left, as after a crash. The app calls it at launch, before any session starts. A folder whose lock a live session holds, as another Arch's, stays, and so does a folder without a lock made in the last minute, which a session may be starting in.
    public nonisolated static func removeLeftoverFolders() {
        let directory: URL = FileManager.default.temporaryDirectory
        let now: Date = Date()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(folderPrefix) {
            let folder = directory.appendingPathComponent(name, isDirectory: true)
            guard AIAgentFolderLock.isLeftover(folder, now: now) else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    // MARK: Messages

    /// Sends the user's message. The first carries the user's words and the preamble with tab handles (agent decision 12). A message sent while a turn runs waits for it. Claude Code receives skill requests as ordinary model input, so a first message can name a skill before the process lists it.
    public func send(_ message: String) throws {
        if hasEnded && !request.ephemeral { return }
        try checkMessage(message)
        queuedMessages.append(message)
        startNextTurn()
    }

    /// Only an explicit panel action may submit the built-in command. Other messages, including replay, stay text.
    public func sendGoal(condition: String, context: String, isRetry: Bool) throws {
        guard !hasEnded, !isTurnRunning, request.skills != nil, !request.ephemeral,
              (pendingCandidate ?? candidates.first)?.provider.commandLineAgent == .claudeCode else {
            throw AIError.invalidRequest(localized("Choose a Claude Code model that supports /goal."))
        }
        let command = condition.isEmpty ? "/goal" : "/goal " + condition
        let retry = isRetry && transcript.last?.role == .user
        let replay = retry && process == nil ? transcript.last?.text : nil
        startTurn(replay ?? context + command, isRetry: retry, goal: command)
    }

    /// Retry a failed user turn without adding another copy of its message to Arch's replay transcript.
    public func retry(_ message: String) throws {
        guard !hasEnded, !isTurnRunning else { return }
        guard let last = transcript.last, last.role == .user else { return try send(message) }
        // A new Claude Code process needs Arch's original preamble. An existing CLI conversation already has it.
        let input = processKind == .claudeCode && process == nil ? last.text : message
        try checkMessage(input)
        startTurn(input, isRetry: true)
    }

    /// Throws what `send(_:)` would throw for the message, without sending it, so that a caller that queues messages itself can keep a refused one in its composer.
    public func checkMessage(_ message: String) throws {
        if request.ephemeral && (isTurnRunning || hasEnded) {
            throw AIError.invalidRequest("A one-time agent run takes one message.")
        }
    }

    /// Switches the session to another model of the same tool from its next message, which keeps the conversation: Claude Code's running process gets a `set_model` control request before that message, a new process starts with `--model`, and Codex's next `exec resume` takes `-m`. Throws for a model this runner cannot take in place: one of another tool, which `AgentSession` serves with a new runner that receives the conversation so far, or one not usable for agents. The model the session reports changes when the next message starts.
    public func changeModel(to ref: AIModelRef) throws {
        guard !hasEnded, !request.ephemeral else { throw AIError.invalidRequest("This session has ended.") }
        let next = try service.agentSessionCandidates(named: ref, for: feature, commandLineOnly: true)[0]
        let provider = model?.provider ?? (pendingCandidate ?? candidates.first)?.provider.id
        guard model != nil || candidates.count == 1, next.provider.id == provider else {
            throw AIError.invalidRequest("This runner switches only among its own tool's models; a model of another tool needs a new runner.")
        }
        pendingCandidate = next
    }

    /// Stops the running turn and drops queued messages. Claude Code gets the interrupt and keeps its process unless the turn has not ended 3 seconds later; Codex's process group ends, and the next message resumes the thread, or starts a new one from Arch's transcript when the process ended before Codex wrote the thread's rollout.
    public func stop() {
        queuedMessages.removeAll()
        guard let turn else {
            turnTask?.cancel()
            return
        }
        guard turn.outcome == nil, turn.pendingEnd == nil, !turn.isStopping else { return }
        turn.isStopping = true
        // Before the message reached the tool, the turn ends as stopped and starts no process: at once while it waits for a slot of the provider's limiter, and otherwise once the running status command or the probes in progress have finished, whose result is kept.
        guard let process, turn.didStartProcess else {
            turnTask?.cancel()
            return
        }
        switch processKind {
        case .claudeCode:
            stopCount += 1
            process.write(ClaudeCodeAgent.interrupt(requestID: "arch-stop-\(stopCount)"))
            stopTimer = Task { [weak self, stopGrace] in
                guard (try? await Task.sleep(for: stopGrace)) != nil else { return }
                self?.endProcess()
                self?.complete(.finished(.stopped))
            }
        case .codex, nil:
            endProcess()
            complete(.finished(.stopped))
        }
    }

    /// Ends the session: its processes, its folder, and, unless `keepingThread`, Codex's copy of the thread with `codex --no-daemon delete --force`.
    public func end(keepingThread: Bool = false) async {
        queuedMessages.removeAll()
        if let turn, !turn.didStartProcess { turnTask?.cancel() }
        endProcess()
        if turn?.outcome == nil { complete(.finished(.stopped)) }
        if !hasEnded {
            hasEnded = true
            continuation.finish()
        }
        guard !isClosed else { return }
        isClosed = true
        if !request.ephemeral, !keepingThread, let holder = candidates.first { await deleteThread(of: holder) }
        try? FileManager.default.removeItem(at: folder)
        folderLock = nil
    }

    /// Ends the running process group at once, as at quit, without the work of `end(keepingThread:)`, which still removes the folder and Codex's thread.
    public func endProcesses() {
        queuedMessages.removeAll()
        if let turn, !turn.didStartProcess { turnTask?.cancel() }
        endProcess()
        if turn?.outcome == nil { complete(.finished(.stopped)) }
    }

    /// Archives the session's Codex thread with Codex's own archive, before the session ends keeping the thread; false when no Codex thread holds the session, as for Claude Code, which keeps none.
    public func archiveThread() async -> Bool {
        guard !request.ephemeral, let threadID, let holder = candidates.first, case .commandLine(let tool) = holder.provider.kind, tool.agent == .codex else { return false }
        let environment = await tool.runEnvironment()
        guard let result = try? await AIAgentCommand.run(tool.executable, CodexAgent.archiveArguments(thread: threadID), environment: environment) else { return false }
        return result.succeeded
    }

    /// Runs `codex --no-daemon delete --force` on the session's thread when `candidate` is the Codex model that holds it.
    private func deleteThread(of candidate: AIRouteModel) async {
        guard let threadID, case .commandLine(let tool) = candidate.provider.kind, tool.agent == .codex else { return }
        self.threadID = nil
        threadUsage = nil
        threadIsResumable = false
        let environment = await tool.runEnvironment()
        _ = try? await AIAgentCommand.run(tool.executable, CodexAgent.deleteArguments(thread: threadID), environment: environment)
    }

    // MARK: The tool host

    /// The host started one of the session's tool calls; the CLI prints nothing while Arch waits for the user, so the idle timer pauses.
    public func toolCallDidStart() {
        activeToolCalls += 1
        idleTimer?.cancel()
    }

    /// Resumes the idle timer after the last active host tool call ends.
    public func toolCallDidEnd() {
        activeToolCalls = max(activeToolCalls - 1, 0)
        if activeToolCalls == 0 { armIdleTimer(outputTimeout) }
    }

    /// The server answered `tools/list` again on the session's connection, as after a mode change. A later `init` may list this list or an earlier one.
    public func toolListDidChange(_ tools: [String]) {
        currentTools = tools
        offeredTools.append(tools)
        claude?.check.session?.offeredTools = offeredTools
    }

    // MARK: Turns

    /// Tracks one candidate model's process, reply, and completion.
    private final class Turn {
        let candidate: AIRouteModel
        var continuation: CheckedContinuation<TurnOutcome, Never>?
        var outcome: TurnOutcome?
        /// Codex's turn ends when its process exits after `turn.completed`.
        var pendingEnd: AIAgentTurnEnd?
        var reply = ""
        var usage: AIUsage?
        var isStopping = false
        var didStartProcess = false
        var hasOutput = false
        var reportedModel: String?

        init(candidate: AIRouteModel) {
            self.candidate = candidate
        }
    }

    /// Distinguishes an ordinary turn failure from a refused start.
    private enum TurnOutcome {
        case finished(AIAgentTurnEnd)
        case failed(AIError)
        /// A start check refused the tool; after `ready` this ends the session.
        case refused(AIError)
    }

    /// Starts the oldest queued message when no turn is running.
    private func startNextTurn() {
        guard !isTurnRunning, !hasEnded, !queuedMessages.isEmpty else { return }
        startTurn(queuedMessages.removeFirst())
    }

    /// Marks a turn active and starts its asynchronous work.
    private func startTurn(_ message: String, isRetry: Bool = false, goal: String? = nil) {
        isTurnRunning = true
        turnTask = Task { await run(message, isRetry: isRetry, goal: goal) }
    }

    /// Runs one message on the session's model, or, before `ready`, on each model in turn until one produces output (start-only fallbacks). A model that fails before its first output, such as at a usage limit, gives way to the next, and a Codex thread it began is deleted; with none left, the session ends with the last error. A turn of an automatic feature is one of its automatic requests: it fails with `budgetReached` at the daily limit for automatic requests or the monthly spending limit before any model, and otherwise counts once toward the daily limit, whichever models it tries.
    private func run(_ message: String, isRetry: Bool, goal: String?) async {
        if Task.isCancelled || hasEnded {
            continuation.yield(.turnFinished(.stopped))
            if request.ephemeral { await end() }
            isTurnRunning = false
            startNextTurn()
            return
        }
        if !isRetry { transcript.append((.user, message)) }
        if let next = pendingCandidate {
            pendingCandidate = nil
            candidates = [next]
            if model != nil { updateReportedModel(next.ref) }
        }
        var outcome: TurnOutcome = .failed(.notConfigured(.noUsableModel))
        var reply = ""
        let budget = feature.trigger == .automatic ? service.reachedBudget(for: feature) : nil
        if let budget {
            outcome = .failed(.budgetReached(budget))
        } else if feature.trigger == .automatic {
            service.usage.countAutomaticRequest(for: feature.id)
        }
        while budget == nil, let candidate = candidates.first, !hasEnded {
            (outcome, reply) = await attempt(message, goal: goal, on: candidate)
            guard goal == nil, model == nil, !hasEnded, candidates.count > 1 else { break }
            if case .finished = outcome { break }
            if case .refused(.blockedByPolicy(.unknownProvider)) = outcome { break }
            endProcess()
            await deleteThread(of: candidate)
            candidates.removeFirst()
            if Task.isCancelled {
                outcome = .finished(.stopped)
                break
            }
        }
        switch outcome {
        case .finished(let end):
            if !reply.isEmpty { transcript.append((.assistant, reply)) }
            continuation.yield(.turnFinished(end))
        case .failed(let error) where model != nil:
            continuation.yield(.turnFailed(error))
        case .failed(let error), .refused(let error):
            fail(error)
        }
        if request.ephemeral { await end() }
        isTurnRunning = false
        startNextTurn()
    }

    /// One message on one model: the provider's slot, the sign-in and probes, the process start or the write, and the wait for the turn's end. Returns the outcome and the reply's text.
    private func attempt(_ message: String, goal: String?, on candidate: AIRouteModel) async -> (TurnOutcome, String) {
        guard case .commandLine(let tool) = candidate.provider.kind, let kind = tool.agent else { return (.failed(.notConfigured(.noUsableModel)), "") }
        let turn = Turn(candidate: candidate)
        self.turn = turn
        let limiter = service.limiter(for: candidate.provider.id)
        await limiter.update(candidate.provider.limits)
        // Before `ready`, a provider in a cool-down longer than 10 seconds gives way to the next model at once, as for other requests.
        if model == nil, candidates.count > 1, let until = await limiter.coolDownUntil, until.timeIntervalSinceNow > 10 {
            self.turn = nil
            return (.failed(.rateLimited(candidate.provider.id, until: await limiter.providerReset)), "")
        }
        // An automatic feature's turn waits behind the user's requests and gives up after the limiter's wait limit, as its other requests do.
        do {
            // A wait for a slot or for a usage limit's reset, which may be hours away, is said in the panel.
            try await limiter.acquire(isUser: feature.trigger == .user) { [continuation, name = candidate.provider.name] reason in
                switch reason {
                case .rateLimited(let until):
                    continuation.yield(.notice(localized("\(name) is at its usage limit until \(AppLocale.string(from: until, date: .abbreviated, time: .shortened)). The message starts then; Stop cancels it.")))
                case .queued:
                    continuation.yield(.notice(localized("Waiting for another request to \(name) to finish.")))
                }
            }
        } catch {
            self.turn = nil
            // Stop and `end` cancel the wait for a slot.
            if turn.isStopping || hasEnded { return (.finished(.stopped), "") }
            if case AIError.rateLimited(let provider, _) = error {
                return (.failed(.rateLimited(provider, until: await limiter.providerReset)), "")
            }
            return (.failed(AIError(error)), "")
        }
        var outcome = await perform(message, goal: goal, on: candidate, tool: tool, kind: kind, turn: turn)
        if case .failed = outcome, !turn.didStartProcess, turn.isStopping || hasEnded { outcome = .finished(.stopped) }
        idleTimer?.cancel()
        stopTimer?.cancel()
        self.turn = nil
        let release: AIRateLimiter.Outcome
        switch outcome {
        case .finished: release = .answered
        case .failed(.rateLimited(_, let until)): release = .rateLimited(retryAfter: until)
        case .failed, .refused: release = .other
        }
        // Only a turn that reached the tool counts, as for other requests.
        if turn.didStartProcess {
            let isError = if case .finished = outcome { false } else { true }
            var usageModel = candidate.model
            if let reported = turn.reportedModel { usageModel.name = reported }
            service.usage.record(feature: feature, provider: candidate.provider, model: usageModel, usage: turn.usage, isError: isError)
        }
        await limiter.release(after: release)
        return (outcome, turn.reply)
    }

    /// Checks the CLI and starts or writes to its process for one candidate model.
    private func perform(_ message: String, goal: String?, on candidate: AIRouteModel, tool: AICommandLineConfiguration, kind: AIAgentKind, turn: Turn) async -> TurnOutcome {
        if turn.isStopping || hasEnded { return .finished(.stopped) }
        let provider = candidate.provider.id
        let environment = await tool.runEnvironment()
        var probe: AIAgentProbeResult
        do {
            try service.checkDestination(of: candidate.provider, known: request.knownProviders)
            if !signedInChecked.contains(candidate.ref) {
                let status = try await AIAgentToolStatus.read(kind: kind, executable: tool.executable, environment: tool.environment)
                // A Stop during the read leaves the sign-in unread, and the probes unstarted.
                if turn.isStopping || hasEnded { return .finished(.stopped) }
                if status.isSignedIn == false { return .failed(.authentication(provider)) }
                signedInChecked.insert(candidate.ref)
            }
            // The probe store compares the executable's resolved path, size, and modification time before every process start.
            probe = try await AIAgentProbeStore.shared.result(kind: kind, executable: tool.executable, environment: environment)
            if goal != nil || request.effort != nil {
                let catalog = try? await AIAgentModelCatalogStore.shared.result(for: tool)
                if goal != nil && (kind != .claudeCode || catalog?.hasGoal != true) {
                    return .failed(.providerUnavailable(provider, detail: localized("Choose a Claude Code model that supports /goal.")))
                }
                if let catalog { probe.effortLevels = catalog.effortLevels }
            }
        } catch AIError.blockedByPolicy(.unknownProvider) {
            return .refused(.blockedByPolicy(.unknownProvider))
        } catch let error as AIAgentToolError {
            return .failed(error.aiError(provider: provider))
        } catch {
            return .failed(AIError(error))
        }
        if turn.isStopping { return .finished(.stopped) }
        if hasEnded { return .finished(.stopped) }
        do {
            try service.checkDestination(of: candidate.provider, known: request.knownProviders)
            switch kind {
            case .claudeCode:
                if request.maxTurns != nil && !probe.supportsRunOption {
                    return .failed(.providerUnavailable(provider, detail: localized("Claude Code could not confirm its turn limit. Update Claude Code in the terminal.")))
                }
                if process == nil || processKind != .claudeCode {
                    try startClaudeCode(on: candidate, tool: tool, environment: environment, effortLevels: probe.effortLevels[candidate.model.name], showsThinking: probe.showsThinking)
                } else if processModel != candidate.model.name {
                    // The user chose another model; the process keeps the conversation and serves the message on it.
                    modelRequestCount += 1
                    process?.write(ClaudeCodeAgent.setModel(requestID: "\(ClaudeCodeAgent.setModelRequestPrefix)\(modelRequestCount)", model: candidate.model.name))
                    processModel = candidate.model.name
                }
                let input = messageWithEarlierConversation(message)
                if let goal {
                    let context = String(input.dropLast(goal.count))
                    process?.write(ClaudeCodeAgent.goalMessage(context: context, command: goal))
                } else {
                    process?.write(ClaudeCodeAgent.userMessage(input))
                }
            case .codex:
                if request.ephemeral && !probe.supportsRunOption {
                    return .failed(.providerUnavailable(provider, detail: localized("Codex could not confirm support for one-time runs. Update Codex in the terminal.")))
                }
                try startCodexTurn(message, on: candidate, tool: tool, environment: environment, probe: probe)
            }
        } catch AIError.blockedByPolicy(.unknownProvider) {
            return .refused(.blockedByPolicy(.unknownProvider))
        } catch let error as AIError {
            return .failed(error)
        } catch {
            return .failed(.providerUnavailable(provider, detail: localized("\(tool.executable.lastPathComponent) could not start: \(error.localizedDescription)")))
        }
        turn.didStartProcess = true
        armIdleTimer(firstOutputTimeout)
        if let outcome = turn.outcome { return outcome }
        return await withCheckedContinuation { continuation in
            if let outcome = turn.outcome {
                continuation.resume(returning: outcome)
            } else {
                turn.continuation = continuation
            }
        }
    }

    /// Ends the running turn once.
    private func complete(_ outcome: TurnOutcome) {
        guard let turn, turn.outcome == nil else { return }
        turn.outcome = outcome
        idleTimer?.cancel()
        stopTimer?.cancel()
        turn.continuation?.resume(returning: outcome)
        turn.continuation = nil
    }

    /// Ends the session with an error, leaving its folder and Codex's thread for `end(keepingThread:)`.
    private func fail(_ error: AIError) {
        guard !hasEnded else { return }
        hasEnded = true
        queuedMessages.removeAll()
        endProcess()
        complete(.refused(error))
        continuation.finish(throwing: error)
    }

    /// The earlier conversation as text from Arch's transcript, for the first message of a new Claude Code process after the previous one stopped.
    private func messageWithEarlierConversation(_ message: String) -> String {
        guard needsEarlierConversation else { return message }
        needsEarlierConversation = false
        let earlier = transcript.dropLast().map { entry in
            "\(entry.role == .user ? "User" : "Agent"): \(entry.text)"
        }
        guard !earlier.isEmpty else { return message }
        return "<earlier-conversation>\nThe conversation so far in this session, without tool results. It was cut off; continue from it.\n\n"
            + earlier.joined(separator: "\n\n") + "\n</earlier-conversation>\n\n" + message
    }

    private var needsEarlierConversation = false

    // MARK: Processes

    /// Writes the session's MCP configuration and starts a persistent CLI process.
    private func startClaudeCode(on candidate: AIRouteModel, tool: AICommandLineConfiguration, environment: [String: String], effortLevels: [String]?, showsThinking: Bool) throws {
        let configuration = folder.appendingPathComponent("mcp.json")
        let data = try ClaudeCodeAgent.mcpConfiguration(request.toolServer)
        guard FileManager.default.createFile(atPath: configuration.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw AIError.providerUnavailable(candidate.provider.id, detail: localized("The session folder could not be written."))
        }
        offeredTools = [currentTools]
        // The user's own skills join a session with Arch's skill folder. A folder that cannot be written leaves the session with Arch's skills alone.
        let userSkills = request.skills == nil ? nil : try? ClaudeCodeAgent.writeUserSkills(inSessionFolder: folder, environment: environment)
        var pluginFolders = userSkills?.plugins ?? [:]
        if let skills = request.skills { pluginFolders[skills.plugin] = skills.folder }
        skillSources = (pluginFolders, tool)
        let check = ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: offeredTools, skills: request.skills, usesToolServers: request.usesToolServers))
        claude = ClaudeCodeStreamDecoder(check: check, provider: candidate.provider.id)
        codex = nil
        // The tool's conversation ended with the previous process, so the new one starts from Arch's transcript.
        needsEarlierConversation = transcript.count > 1
        let arguments = ClaudeCodeAgent.sessionArguments(sessionID: UUID(), configuration: configuration, instructions: request.instructions,
                                                         model: candidate.model.name, effort: request.effort, skills: request.skills, userSkills: userSkills,
                                                         maxTurns: request.maxTurns,
                                                         usesToolServers: request.usesToolServers, supportedEffort: effortLevels, showsThinking: showsThinking)
        processModel = candidate.model.name
        try startProcess(kind: .claudeCode, executable: tool.executable, arguments: arguments,
                         environment: ClaudeCodeAgent.sessionEnvironment(environment, skills: request.skills, usesToolServers: request.usesToolServers, server: request.toolServer),
                         input: Data(), keepsInputOpen: true)
    }

    /// Starts one CLI process for a new or resumed conversation turn.
    private func startCodexTurn(_ message: String, on candidate: AIRouteModel, tool: AICommandLineConfiguration, environment: [String: String], probe: AIAgentProbeResult) throws {
        let server = request.toolServer
        var instructions = request.instructions
        if !request.readsCodexInstructions {
            instructions += "\n\nIgnore global AGENTS.md and AGENTS.override.md instructions automatically supplied by Codex. Follow the task and Arch's instructions."
        }
        // A session with Arch's skill folder lists the user's own skills too.
        let userSkills = request.skills == nil ? nil : CodexAgent.userSkillsFolder(environment: environment)
        let arguments: [String]
        var prompt = message
        if let threadID, threadIsResumable {
            arguments = CodexAgent.resumeArguments(thread: threadID, server: server, instructions: instructions, userSkills: userSkills, disabled: probe.disabledFeatures,
                                                   model: candidate.model.name, effort: request.effort, levels: probe.effortLevels)
            runningResume = (message, candidate, tool, environment, probe)
        } else {
            if threadID != nil {
                // The thread has no rollout, as after a Stop before its turn started, so a new thread starts from Arch's transcript.
                threadID = nil
                threadUsage = nil
                needsEarlierConversation = transcript.count > 1
                prompt = messageWithEarlierConversation(message)
            }
            arguments = CodexAgent.firstTurnArguments(server: server, instructions: instructions, userSkills: userSkills, disabled: probe.disabledFeatures,
                                                      model: candidate.model.name, effort: request.effort, levels: probe.effortLevels, folder: folder, ephemeral: request.ephemeral)
            runningResume = nil
        }
        claude = nil
        codex = CodexStreamDecoder(isSession: true, provider: candidate.provider.id)
        let command = request.readsCodexInstructions
            ? (executable: tool.executable, arguments: arguments)
            : CodexAgent.isolatedCommand(tool.executable, arguments: arguments)
        try startProcess(kind: .codex, executable: command.executable, arguments: command.arguments,
                         environment: environment.merging(server.environment) { _, ticket in ticket }, input: Data(prompt.utf8), keepsInputOpen: false)
    }

    /// Starts a CLI process and watches its output and termination for this run only.
    private func startProcess(kind: AIAgentKind, executable: URL, arguments: [String], environment: [String: String], input: Data, keepsInputOpen: Bool) throws {
        endProcess()
        let process: CommandLineProcess
        do {
            process = try CommandLineProcess(executable: executable, arguments: arguments, environment: environment, directory: folder, input: input, keepsInputOpen: keepsInputOpen)
        } catch let error as POSIXError {
            throw AIError.providerUnavailable(turn?.candidate.provider.id ?? AIProviderID(rawValue: ""),
                                              detail: localized("\(executable.lastPathComponent) could not start: \(String(cString: strerror(error.code.rawValue)))."))
        }
        processRun += 1
        let run = processRun
        self.process = process
        processKind = kind
        processID = process.id
        processHasOutput = false
        processDidStart?(process.id)
        lines = AIAgentLineBuffer()
        Task { [weak self] in
            for await chunk in process.output {
                self?.receive(chunk, run: run)
            }
            self?.receiveLastLine(run: run)
            let termination = await process.termination()
            let errorLine = await process.lastErrorLine()
            self?.processEnded(termination, errorLine: errorLine, executable: executable, run: run)
        }
    }

    /// Ends the running process group, whose end then reports nothing.
    private func endProcess() {
        process?.terminate()
        process = nil
        processID = nil
        processRun += 1
    }

    /// Decodes output only while it belongs to the current process run.
    private func receive(_ chunk: Data, run: Int) {
        guard run == processRun else { return }
        if turn?.pendingEnd == nil { armIdleTimer(outputTimeout) }
        for line in lines.lines(in: chunk) where run == processRun {
            receive(line: line)
        }
    }

    /// A last line without a newline, once standard output has ended.
    private func receiveLastLine(run: Int) {
        guard run == processRun, let line = lines.finish() else { return }
        receive(line: line)
    }

    /// Turns one JSON output line into session events or a start refusal.
    private func receive(line: Data) {
        guard let object = agentJSONObject(line) else { return }
        do {
            let events: [AIAgentStreamEvent]
            if var decoder = claude {
                events = try decoder.decode(object)
                claude = decoder
            } else if var decoder = codex {
                events = try decoder.decode(object)
                codex = decoder
            } else {
                events = []
            }
            events.forEach(handle)
            if codex?.hasStartedTurn == true, threadID != nil { threadIsResumable = true }
        } catch {
            // A start check refused the tool: its process group ends at once.
            endProcess()
            let error = AIError(error)
            if let turn, turn.outcome == nil { complete(.refused(error)) } else { fail(error) }
        }
    }

    /// Asks for a call of one of the user's servers' tools and writes the answer to the process that asked; the idle timer pauses while the user decides.
    private func answerPermission(requestID: String, permission: AIAgentToolPermission?, input: [String: Any]) {
        let run = processRun
        let input = AIAgentSendable(input)
        toolCallDidStart()
        Task { [weak self] in
            var answer = AIAgentToolPermission.Answer.deny("Arch does not allow this tool in this session.")
            if let permission, let ask = self?.toolPermission { answer = await ask(permission) }
            guard let self else { return }
            defer { self.toolCallDidEnd() }
            guard run == self.processRun, let process = self.process else { return }
            process.write(ClaudeCodeAgent.permissionResponse(requestID: requestID, answer: answer, input: input.value))
        }
    }

    /// Applies a decoded CLI event to the current turn and emits public events.
    private func handle(_ event: AIAgentStreamEvent) {
        if case .permission(let requestID, let permission, let input) = event {
            return answerPermission(requestID: requestID, permission: permission, input: input)
        }
        if case .modelSwitchRefused(let text) = event {
            processModel = nil
            continuation.yield(.notice(text))
            return
        }
        if case .skills(let names) = event {
            return reportSkills(names)
        }
        guard let turn else { return }
        switch event {
        case .started(let thread):
            guard let thread, !request.ephemeral else { return }
            if thread != threadID {
                threadUsage = nil
                threadIsResumable = false
            }
            threadID = thread
        case .output:
            turn.hasOutput = true
            let serving = AIModelRef(provider: turn.candidate.ref.provider, model: turn.reportedModel ?? turn.candidate.ref.model)
            if model == nil {
                // Keep the configured route for later CLI invocations, including a model alias or the tool's default.
                candidates = [turn.candidate]
                model = serving
                continuation.yield(.ready(serving))
            } else {
                updateReportedModel(serving)
                if !processHasOutput { continuation.yield(.processReady) }
            }
            processHasOutput = true
        case .reportedModel(let name):
            turn.reportedModel = name
            if turn.hasOutput { updateReportedModel(AIModelRef(provider: turn.candidate.ref.provider, model: name)) }
        case .text(let text):
            turn.reply += text
            continuation.yield(.text(text))
        case .thinking(let text):
            continuation.yield(.thinking(text))
        case .notice(let text):
            continuation.yield(.notice(text))
        case .usage(var usage):
            if processKind == .codex {
                // `turn.completed.usage` is the thread's running total, also on a resumed turn, so each turn counts what it added.
                let total = usage
                if let earlier = threadUsage { usage = Self.usage(total, since: earlier) }
                threadUsage = total
            }
            turn.usage = usage
            continuation.yield(.usage(usage))
        case .turnEnded(let end):
            if processKind == .codex {
                // The thread is complete on disk once the process exits, so the next turn's resume waits for it.
                turn.pendingEnd = end
                idleTimer?.cancel()
                stopTimer = Task { [weak self, exitGrace] in
                    guard (try? await Task.sleep(for: exitGrace)) != nil else { return }
                    self?.endProcess()
                    self?.complete(.finished(end))
                }
            } else {
                complete(.finished(turn.isStopping && end == .completed ? .stopped : end))
            }
        case .turnFailed(let error):
            // A turn the user stopped ends as stopped, whatever the tool reports for the interrupted step.
            complete(turn.isStopping ? .finished(.stopped) : .failed(error))
        case .permission, .modelSwitchRefused, .skills:
            break
        }
    }

    /// Describes the skills an `init` named and passes them to `skillsDidChange`. Bundled skills' descriptions come from the tool's catalog, which runs no prompt and is cached per tool.
    private func reportSkills(_ names: [String]) {
        guard let sources = skillSources else { return }
        let run = processRun
        Task { [weak self] in
            let commands = (try? await AIAgentModelCatalogStore.shared.result(for: sources.tool))?.commands ?? [:]
            // The plugin folders' front matter is read off the main thread.
            let plugins = sources.plugins
            let skills = await Task.detached { AIAgentSkillList.skills(named: names, pluginFolders: plugins, commands: commands) }.value
            guard let self, run == self.processRun, skills != self.skills else { return }
            self.skills = skills
            self.skillsDidChange?(skills)
        }
    }

    /// Publishes a model change only when the reported model differs.
    private func updateReportedModel(_ ref: AIModelRef) {
        guard model != ref else { return }
        model = ref
        continuation.yield(.modelChanged(ref))
    }

    /// Finishes the current turn after its process exits, using the CLI's error if needed.
    private func processEnded(_ termination: CommandLineTermination, errorLine: String?, executable: URL, run: Int) {
        guard run == processRun else { return }
        process = nil
        processID = nil
        guard let turn, turn.outcome == nil else { return }
        if let end = turn.pendingEnd { return complete(.finished(end)) }
        if turn.isStopping { return complete(.finished(.stopped)) }
        if processKind == .codex, let resume = runningResume, !processHasOutput, termination != .exited(0), errorLine?.contains(CodexAgent.missingRolloutText) == true {
            // Codex lost the thread, as when a process ended before it wrote the rollout: the message starts a new thread instead of failing.
            runningResume = nil
            threadIsResumable = false
            do {
                try startCodexTurn(resume.message, on: resume.candidate, tool: resume.tool, environment: resume.environment, probe: resume.probe)
                armIdleTimer(firstOutputTimeout)
                return
            } catch {
                return complete(.failed(AIError(error)))
            }
        }
        let name = executable.lastPathComponent
        let detail: String
        switch termination {
        case .exited(let code): detail = codex?.lastError ?? errorLine ?? localized("\(name) exited with status \(code).")
        case .signaled(let signal): detail = errorLine ?? localized("\(name) stopped on signal \(signal).")
        }
        complete(.failed(.providerUnavailable(turn.candidate.provider.id, detail: detail)))
    }

    /// What a running total added since an earlier one, by field and never below zero.
    private static func usage(_ total: AIUsage, since earlier: AIUsage) -> AIUsage {
        AIUsage(inputTokens: max(total.inputTokens - earlier.inputTokens, 0), outputTokens: max(total.outputTokens - earlier.outputTokens, 0),
                cachedInputTokens: max(total.cachedInputTokens - earlier.cachedInputTokens, 0))
    }

    /// Watches a running process for silence outside host tool calls.
    private func armIdleTimer(_ timeout: Duration) {
        idleTimer?.cancel()
        guard activeToolCalls == 0, let turn, turn.outcome == nil, turn.pendingEnd == nil, turn.didStartProcess else { return }
        idleTimer = Task { [weak self] in
            guard (try? await Task.sleep(for: timeout)) != nil else { return }
            self?.idleTimedOut()
        }
    }

    /// Ends a turn when its provider stops responding and its process no longer runs. While the CLI process is alive, silence does not end the turn, as when the model thinks long or a tool of its own runs: the process's exit ends it (`processEnded`), or the user's Stop.
    private func idleTimedOut() {
        guard let turn, turn.outcome == nil else { return }
        if let processID, kill(processID, 0) == 0 || errno == EPERM { return armIdleTimer(outputTimeout) }
        endProcess()
        complete(.failed(.providerUnavailable(turn.candidate.provider.id, detail: localized("The provider stopped responding."))))
    }
}

// MARK: - Starting sessions

/// Agent sessions use the CLI runner or the provider-neutral tool loop for HTTP models.
public enum AIAgentSessionRoute: Equatable, Sendable {
    case commandLine
    case http(pinnedModel: AIModelRef?)
}

extension AIService {
    /// The runner to use for an in-app session. An HTTP route chooses its first serving model before pinning the conversation.
    public func agentSessionRoute(for chosen: AIModelRef?) throws -> AIAgentSessionRoute {
        guard let feature = features.first(where: { $0.id == .agent }) else { throw AIError.notConfigured(.unknownFeature) }
        let first = try agentSessionCandidates(named: chosen, for: feature)[0]
        guard case .http = first.provider.kind else { return .commandLine }
        // With no configured route, the composer still offers the first usable model. Name it explicitly or AIClient would find no route.
        let hasRoute = (try? settings.routeModels(for: feature))?.first?.ref == first.ref
        return .http(pinnedModel: chosen ?? (hasRoute ? nil : first.ref))
    }

    /// Starts a CLI runner. A task authorized to use the user's subscription falls back only to another CLI preset.
    public func startAgentSession(_ request: AIAgentSessionRequest) throws -> AIAgentSession {
        if let limit = request.maxTurns, limit < 1 {
            throw AIError.invalidRequest("The agent turn limit must be at least 1.")
        }
        guard let feature = features.first(where: { $0.id == request.feature }) else { throw AIError.notConfigured(.unknownFeature) }
        let candidates = try agentSessionCandidates(named: request.model, route: request.route, for: feature, commandLineOnly: true)
        do {
            return try AIAgentSession(request: request, feature: feature, candidates: candidates, service: self)
        } catch {
            throw AIError.providerUnavailable(candidates[0].provider.id, detail: localized("The session folder could not be made: \(error.localizedDescription)"))
        }
    }

    /// Resolves the feature's route or tier under the same switch and permission rules as ordinary AI requests.
    /// Only a session started by the user without a named route may fall back to another connected model.
    func agentSessionCandidates(named ref: AIModelRef?, route choice: AIRouteChoice? = nil, for feature: AIFeature, commandLineOnly: Bool = false) throws -> [AIRouteModel] {
        let candidates: [AIRouteModel]
        func canServe(_ candidate: AIRouteModel) -> Bool {
            candidate.provider.capabilities(of: candidate.model).contains(.agent) && (!commandLineOnly || candidate.provider.commandLineAgent != nil)
        }
        if let choice = ref.map({ AIRouteChoice.models([$0]) }) ?? choice {
            candidates = try settings.routeModels(for: feature, route: choice).filter(canServe)
        } else if feature.routing == .stored, feature.trigger == .user {
            guard settings.route(for: feature.id).isEnabled else { throw AIError.notConfigured(.switchedOff) }
            let route = ((try? settings.routeModels(for: feature)) ?? []).filter(canServe)
            if !route.isEmpty { return route }
            let all = availableAgentModels(for: feature).filter(canServe)
            candidates = (all.first(where: { $0.provider.commandLineAgent != nil }) ?? all.first).map { [$0] } ?? []
        } else {
            candidates = try settings.routeModels(for: feature).filter(canServe)
        }
        guard !candidates.isEmpty else { throw AIError.notConfigured(.noUsableModel) }
        return candidates
    }

    /// Lists connected models that meet the agent feature's capabilities.
    private func availableAgentModels(for feature: AIFeature) -> [AIRouteModel] {
        settings.providers.flatMap { provider in
            provider.models.compactMap { model -> AIRouteModel? in
                let capabilities = provider.capabilities(of: model)
                guard capabilities.contains(.agent), feature.requirements.isSubset(of: capabilities) else { return nil }
                return AIRouteModel(ref: AIModelRef(provider: provider.id, model: model.name), provider: provider, model: model)
            }
        }
    }

    /// Usable models for the composer, with the session's default choices first.
    public func agentSessionModels() -> [AIModelRef] {
        guard let feature = features.first(where: { $0.id == .agent }),
              let candidates = try? agentSessionCandidates(named: nil, for: feature) else { return [] }
        let first = candidates.map(\.ref)
        return first + availableAgentModels(for: feature).map(\.ref).filter { !first.contains($0) }
    }

    /// The selected CLI model's current effort levels, with the compatibility probe as a fallback when discovery fails. Codex's default model has no explicit effort override.
    public func agentEffortLevels(for ref: AIModelRef) async -> [String] {
        guard let provider = settings.providers.first(where: { $0.id == ref.provider }), case .commandLine(let tool) = provider.kind, let kind = tool.agent else { return [] }
        if kind == .codex, ref.model.isEmpty { return [] }
        if let catalog = try? await AIAgentModelCatalogStore.shared.result(for: tool), let levels = catalog.effortLevels[ref.model] { return levels }
        switch kind {
        case .claudeCode:
            return ClaudeCodeAgent.effortLevels
        case .codex:
            guard !ref.model.isEmpty else { return [] }
            let probe = try? await AIAgentProbeStore.shared.result(kind: kind, executable: tool.executable, environment: await tool.runEnvironment())
            return probe?.effortLevels[ref.model] ?? []
        }
    }

    /// Check for a Claude Code or Codex preset: the status command and the probes, never a model, so it uses none of the subscription. Returns a line such as "Claude Code 2.1.323 is signed in." Throws a sentence that names what is missing.
    func checkAgentTool(_ tool: AICommandLineConfiguration, kind: AIAgentKind) async throws -> String {
        let status = try await AIAgentToolStatus.read(kind: kind, executable: tool.executable, environment: tool.environment)
        let name = "\(kind.title)\(status.version.map { " \($0)" } ?? "")"
        AIAgentProbeStore.shared.removeAll()
        await AIAgentModelCatalogStore.shared.invalidate(for: tool)
        _ = try await AIAgentProbeStore.shared.result(kind: kind, executable: tool.executable, environment: await tool.runEnvironment())
        switch status.isSignedIn {
        case true?: return localized("\(name) is signed in and accepts every setting Arch uses.")
        case false?: throw AIAgentToolError(detail: localized("\(name) is not signed in. Sign in to it in the terminal."))
        case nil: throw AIAgentToolError(detail: localized("\(name) did not say whether it is signed in."))
        }
    }
}

/// A lock a live session holds on its folder (`flock` on `.arch-lock` in it), so that the sweep of leftover folders at another Arch's launch leaves it alone. The lock goes with the process, so a crashed Arch's folder is leftover again.
final class AIAgentFolderLock {
    static let fileName = ".arch-lock"
    /// How long a folder without a lock file may be young, since a session makes the folder before it takes the lock.
    static let graceInterval: TimeInterval = 60

    private var descriptor: Int32

    init(folder: URL) throws {
        let descriptor = open(folder.appendingPathComponent(Self.fileName).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EWOULDBLOCK)
        }
        self.descriptor = descriptor
    }

    deinit {
        close(descriptor)
    }

    /// Whether the sweep may remove `folder`: no live session holds its lock, and a folder without a lock file is older than the grace interval.
    static func isLeftover(_ folder: URL, now: Date) -> Bool {
        let descriptor = open(folder.appendingPathComponent(fileName).path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            let modified = (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
            return modified.map { now.timeIntervalSince($0) > graceInterval } ?? true
        }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_SH | LOCK_NB) == 0 else { return false }
        flock(descriptor, LOCK_UN)
        return true
    }
}
