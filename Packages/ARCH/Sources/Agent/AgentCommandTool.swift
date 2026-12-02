// run_command (docs/agents.md, Terminal tool): an in-app session runs a shell command on this Mac, as the session's mode allows: without asking in Act in Agent Tabs and Always Allow, after a card that shows the command in Ask Before Acting, and never in Read Only, which does not offer it.
// The command runs in `zsh -lc`, so it has the user's login PATH, with empty standard input, inside `sandbox-exec` with a profile that denies reading and writing Arch's data folder and the keychains, the folders the file tools keep out of reach too. It runs in a process group of its own, which its timeout or the call's cancellation, as by Stop, ends with every process the command started.
import AgentControl
import Darwin
import Foundation

extension AgentToolHost {
    /// The sandbox profile: everything a command may do, except reach the protected folders.
    static func commandSandboxProfile(protecting folders: [URL]) -> String {
        // The sandbox matches a file's real path, such as /private/var for /var, which `realpath` gives and `resolvingSymlinksInPath` does not.
        let paths = folders.flatMap { folder -> [String] in
            let given = folder.standardizedFileURL.resolvingSymlinksInPath().path
            let real = realpath(given, nil).map { pointer in defer { free(pointer) }; return String(cString: pointer) }
            return [given, real].compactMap { $0 }
        }
        let denials = Array(Set(paths)).sorted().map { path -> String in
            let quoted = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            return "(deny file-read* file-write* (subpath \"\(quoted)\"))"
        }
        return "(version 1)(allow default)" + denials.joined()
    }

    /// run_command: runs the command and returns its exit status and output.
    func runCommand(_ arguments: [String: AgentJSON], _ client: AgentToolClient, box: AgentCallBox) async -> Outcome {
        guard let command = arguments["command"]?.stringValue, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Self.error("invalidArguments", "run_command needs a command.")
        }
        let folder: URL
        switch filePath(arguments["folder"]?.stringValue ?? "~", tool: "run_command") {
        case .value(let resolved): folder = resolved
        case .outcome(let failure): return failure
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
            return Self.error("notAFolder", "No folder is at \(folder.path).")
        }
        let seconds = arguments["timeout_seconds"].flatMap(Self.integer) ?? AgentLimits.commandDefaultSeconds
        guard seconds > 0 else { return Self.error("invalidArguments", "timeout_seconds must be a positive whole number.") }
        let sentence = "Run a command in \(folder.path)"
        var decision: AgentActivityEntry.Decision?
        switch client.level {
        case .readOnly:
            return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: "The session is Read Only, so agents do not run commands."))
        case .askBeforeActing:
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .denyAndStop, .reply("")], action: sentence, exactText: String(command.prefix(4_000)),
                                     connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = localized("Run a command in \(folder.path)")
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: "", client: client) { return ended }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            decision = approvalDecision(card)
        case .actInAgentTabs, .alwaysAllow:
            break
        }
        let profile = Self.commandSandboxProfile(protecting: protectedFolders)
        let run = await AgentCommandRun.run(command, in: folder, profile: profile, seconds: seconds)
        if run.wasCancelled || Task.isCancelled { return Self.ended }
        let output = Self.limited(run.output)
        var structured: [String: AgentJSON] = ["folder": .string(folder.path), "output": .string(output), "timedOut": .bool(run.timedOut)]
        structured["exitStatus"] = run.exitStatus.map { .number(Double($0)) } ?? .null
        let heading: String
        if run.timedOut {
            heading = "The command ran past \(seconds) seconds and was stopped."
        } else if let status = run.exitStatus {
            heading = "The command exited with status \(status)."
        } else {
            heading = "The command could not start: \(run.output)"
        }
        return Outcome(result: AgentToolResult(status: run.exitStatus == 0 ? .ok : .error, code: run.exitStatus == 0 ? nil : (run.timedOut ? "timeout" : "commandFailed"),
                                               text: heading + (output.isEmpty ? "" : "\n" + output), structured: .object(structured)),
                       step: sentence, shownStep: localized("Run a command in \(folder.path)"), decision: decision)
    }
}

/// One command's run: its process group inside the sandbox, its output up to `AgentLimits.commandOutputBytes`, and its end.
enum AgentCommandRun {
    struct Result: Equatable {
        /// Nil when the process did not start or was stopped.
        var exitStatus: Int32?
        var output: String
        var timedOut: Bool
        /// The call was cancelled, as by Stop, and the command's process group ended.
        var wasCancelled = false
    }

    /// Seconds between SIGTERM and SIGKILL to the command's process group.
    static let stopGrace: TimeInterval = 2

    /// Runs the command in a process group of its own. Its timeout or the task's cancellation ends the group, so every process the command started ends too: SIGTERM, then SIGKILL `stopGrace` later.
    static func run(_ command: String, in folder: URL, profile: String, seconds: Int, environment: [String: String] = ProcessInfo.processInfo.environment) async -> Result {
        let group = Group()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                group.start(["/usr/bin/sandbox-exec", "-p", profile, "/bin/zsh", "-lc", command], in: folder, environment: environment, seconds: seconds) {
                    continuation.resume(returning: $0)
                }
            }
        } onCancel: {
            group.stop(.cancelled)
        }
    }

    /// One command's process group: its start, its output, the wait for its end, and its stop.
    private final class Group: @unchecked Sendable {
        enum Stop { case timedOut, cancelled }

        private let lock = NSLock()
        private let queue = DispatchQueue(label: "xyz.taeyoon.arch.agent-command", qos: .userInitiated)
        // Read and written under `lock`.
        private var processID: pid_t = 0
        private var stopped: Stop?
        private var hasExited = false
        private var cancelledBeforeStart = false
        private var data = Data()

        func start(_ arguments: [String], in folder: URL, environment: [String: String], seconds: Int, finished: @escaping (Result) -> Void) {
            var descriptors: [Int32] = [0, 0]
            guard pipe(&descriptors) == 0 else {
                return finished(Result(exitStatus: nil, output: String(cString: strerror(errno)), timedOut: false))
            }
            descriptors.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
            let reading = descriptors[0], writing = descriptors[1]
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, writing, STDOUT_FILENO)
            posix_spawn_file_actions_adddup2(&actions, writing, STDERR_FILENO)
            posix_spawn_file_actions_addchdir_np(&actions, folder.path)
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            // A process group of its own, which `sandbox-exec` and zsh keep as they exec and every process they start inherits; default signal handling; and no other descriptor of this app.
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
            posix_spawnattr_setpgroup(&attributes, 0)
            var signals = sigset_t()
            sigfillset(&signals)
            posix_spawnattr_setsigdefault(&attributes, &signals)
            sigemptyset(&signals)
            posix_spawnattr_setsigmask(&attributes, &signals)

            // The spawn runs under the lock, so a cancellation either comes before it and keeps it from running, or after it and stops the group.
            lock.lock()
            var spawned: pid_t = 0
            let status: Int32
            if cancelledBeforeStart {
                status = ECANCELED
            } else {
                status = Self.withCStrings(arguments) { argv in
                    Self.withCStrings(environment.map { "\($0.key)=\($0.value)" }) { envp in
                        posix_spawn(&spawned, arguments[0], &actions, &attributes, argv, envp)
                    }
                }
                if status == 0 { processID = spawned }
            }
            lock.unlock()
            close(writing)
            guard status == 0 else {
                close(reading)
                return finished(Result(exitStatus: nil, output: status == ECANCELED ? "" : String(cString: strerror(status)), timedOut: false, wasCancelled: status == ECANCELED))
            }

            _ = fcntl(reading, F_SETFL, fcntl(reading, F_GETFL) | O_NONBLOCK)
            let source = DispatchSource.makeReadSource(fileDescriptor: reading, queue: queue)
            // Whether the source was cancelled, after which its descriptor closes and its number may belong to another file. Read and written only on `queue`.
            var isReading = true
            func endReading() {
                guard isReading else { return }
                isReading = false
                source.cancel()
            }
            source.setEventHandler { [self] in
                if isReading, !drain(reading) { endReading() }
            }
            source.setCancelHandler { close(reading) }
            source.resume()
            // Dispatch deadlines use nanoseconds; saturate an unrepresentable deadline without shortening the caller's timeout.
            let (nanoseconds, durationOverflow) = UInt64(seconds).multipliedReportingOverflow(by: 1_000_000_000)
            let (deadline, deadlineOverflow) = DispatchTime.now().uptimeNanoseconds.addingReportingOverflow(nanoseconds)
            let when = durationOverflow || deadlineOverflow ? DispatchTime.distantFuture : DispatchTime(uptimeNanoseconds: deadline)
            queue.asyncAfter(deadline: when) { [weak self] in self?.stop(.timedOut) }
            let processID = spawned
            // `waitpid` blocks until the process ends, so it gets a thread of its own.
            Thread.detachNewThread { [self] in
                var waitStatus: Int32 = 0
                while waitpid(processID, &waitStatus, 0) == -1, errno == EINTR {}
                let status = waitStatus
                let stop: Stop? = lock.withLock {
                    hasExited = true
                    return stopped
                }
                // A process the command left running can keep the pipe open, so reading ends a moment after the command does.
                queue.asyncAfter(deadline: .now() + 0.2) { [self] in
                    if isReading {
                        _ = drain(reading)
                        endReading()
                    }
                    let output = lock.withLock { String(decoding: data, as: UTF8.self) }
                    let signal = status & 0x7F
                    let exitStatus = signal == 0 ? (status >> 8) & 0xFF : signal
                    finished(Result(exitStatus: stop == nil ? exitStatus : nil, output: output, timedOut: stop == .timedOut, wasCancelled: stop == .cancelled))
                }
            }
        }

        /// Ends the process group: SIGTERM now, and SIGKILL `stopGrace` later to whatever of it still runs. Does nothing once the command has exited or after the first stop.
        func stop(_ reason: Stop) {
            lock.lock()
            var group: pid_t?
            if processID == 0 {
                if reason == .cancelled { cancelledBeforeStart = true }
            } else if !hasExited, stopped == nil {
                stopped = reason
                group = -processID
            }
            lock.unlock()
            guard let group else { return }
            kill(group, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + AgentCommandRun.stopGrace) { kill(group, SIGKILL) }
        }

        /// Reads what the pipe holds now, keeping output up to its limit. False at the end of the output.
        private func drain(_ descriptor: Int32) -> Bool {
            var buffer = [UInt8](repeating: 0, count: 16_384)
            while true {
                let count = read(descriptor, &buffer, buffer.count)
                if count > 0 {
                    lock.withLock {
                        let room = AgentLimits.commandOutputBytes - data.count
                        if room > 0 { data.append(contentsOf: buffer[..<min(count, room)]) }
                    }
                } else if count == -1, errno == EINTR {
                    continue
                } else {
                    return count == -1 && errno == EAGAIN
                }
            }
        }

        /// A NULL-terminated array of C strings for `posix_spawn`, valid during `body`.
        private static func withCStrings<Value>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> Value) -> Value {
            let pointers = strings.map { strdup($0) }
            defer { pointers.forEach { free($0) } }
            return body(pointers + [nil])
        }
    }
}
