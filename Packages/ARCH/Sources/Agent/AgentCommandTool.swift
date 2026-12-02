// run_command (docs/agents.md, Terminal tool): an in-app session runs a shell command on this Mac, as the session's mode allows: without asking in Act in Agent Tabs and Always Allow, after a card that shows the command in Ask Before Acting, and never in Read Only, which does not offer it.
// The command runs in `zsh -lc`, so it has the user's login PATH, with empty standard input, inside `sandbox-exec` with a profile that denies reading and writing Arch's data folder and the keychains, the folders the file tools keep out of reach too.
import AgentControl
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
        let range = AgentLimits.commandSeconds
        let seconds = min(max(arguments["timeout_seconds"].flatMap(Self.integer) ?? AgentLimits.commandDefaultSeconds, range.lowerBound), range.upperBound)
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

/// One command's run: its process inside the sandbox, its output up to `AgentLimits.commandOutputBytes`, and its end.
enum AgentCommandRun {
    struct Result: Equatable {
        /// Nil when the process did not start or was stopped.
        var exitStatus: Int32?
        var output: String
        var timedOut: Bool
    }

    static func run(_ command: String, in folder: URL, profile: String, seconds: Int) async -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", profile, "/bin/zsh", "-lc", command]
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let buffer = OutputBuffer()
        pipe.fileHandleForReading.readabilityHandler = { handle in buffer.append(handle.availableData) }
        let result: Result? = await withCheckedContinuation { continuation in
            let finished = AgentOnce<Result>()
            guard finished.begin(continuation) else { return }
            process.terminationHandler = { process in
                // A child the command left running can keep the pipe open, so the run does not read it to its end; the last output arrives within a moment.
                let stopped = process.terminationReason == .uncaughtSignal && buffer.wasStopped
                let status = process.terminationStatus
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                    pipe.fileHandleForReading.readabilityHandler = nil
                    finished.resume(with: Result(exitStatus: stopped ? nil : status, output: buffer.text, timedOut: stopped))
                }
            }
            do {
                try process.run()
            } catch {
                pipe.fileHandleForReading.readabilityHandler = nil
                finished.resume(with: Result(exitStatus: nil, output: error.localizedDescription, timedOut: false))
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds)) {
                guard process.isRunning else { return }
                buffer.wasStopped = true
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        return result ?? Result(exitStatus: nil, output: "The command did not run.", timedOut: false)
    }

    /// The output so far, kept up to its limit from any thread.
    private final class OutputBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var stopped = false

        var wasStopped: Bool {
            get { lock.withLock { stopped } }
            set { lock.withLock { stopped = newValue } }
        }

        func append(_ more: Data) {
            lock.withLock {
                let room = AgentLimits.commandOutputBytes - data.count
                if room > 0 { data.append(more.prefix(room)) }
            }
        }

        var text: String {
            lock.withLock { String(decoding: data, as: UTF8.self) }
        }
    }
}
