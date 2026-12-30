// Claude Code's `claude` as Arch runs it: the exact arguments and environment of a session and of an ordinary request, the session's MCP configuration, the `--help` probe, the start check on every `init` event, and the decoder of its stream-json output (`docs/agents.md`, Claude Code).
import Foundation

/// The arguments, configuration, probes, and checks with which Arch runs Claude Code's `claude` for sessions and ordinary requests.
enum ClaudeCodeAgent {
    /// The listed flags Arch passes, which `claude --help` must list; `--max-turns` is not in `--help`, so its missing-value diagnostic checks support for a bounded run.
    static let requiredFlags = ["--print", "--verbose", "--input-format", "--output-format", "--include-partial-messages", "--no-session-persistence",
                                "--session-id", "--restricted", "--tools", "--strict-mcp-config", "--mcp-config", "--allowedTools", "--permission-mode",
                                "--permission-prompts", "--disable-slash-commands", "--append-system-prompt", "--model", "--effort", "--plugin-dir",
                                "--settings"]
    /// The levels `--effort` takes.
    static let effortLevels = ["low", "medium", "high", "xhigh", "max"]
    /// The MCP server name, which makes the tools `mcp__arch__<name>`.
    static let serverName = "arch"

    // MARK: The user's skills

    /// The plugin whose skills are the user's own, listed as `user:<name>`.
    static let userSkillsPlugin = "user"
    static let userSkillsFolderName = "user-skills"

    static let userPluginsFolderName = "user-plugins"
    /// Names already used by the session's own plugins; another plugin with one receives a local alias.
    static let reservedPluginNames: Set<String> = ["arch", userSkillsPlugin]

    /// The user's own skills in a session with a skill folder: a plugin in the session's folder whose `skills` links to the user's skill folder and whose `commands`, when the user has that folder, links to the user's commands, and one plugin for each plugin the user installed and enabled for every project, whose `skills` and `commands` link to the installed plugin's. `--restricted` keeps the user's settings out, and with them the folders and plugins Claude Code reads the user's skills from, so the links bring in the skills and commands alone, not a plugin's hooks or servers, which a `--plugin-dir` plugin would run under `--restricted` too.
    struct UserSkills: Equatable, Sendable {
        /// The plugin folder for the user's own skills that `--plugin-dir` names.
        var plugin: URL
        /// `${CLAUDE_CONFIG_DIR:-$HOME/.claude}/skills`, where an agent installs a skill.
        var skillsFolder: URL
        /// Every plugin folder written for the session, the user's skills' (`user`) among them, by plugin name.
        var plugins: [String: URL] = [:]
    }

    /// The folder Claude Code reads the user's skills from under `environment`: `${CLAUDE_CONFIG_DIR:-$HOME/.claude}`, or nil when the value it needs is not an absolute path.
    static func configurationFolder(environment: [String: String]) -> URL? {
        if let folder = environment["CLAUDE_CONFIG_DIR"], !folder.isEmpty {
            return folder.hasPrefix("/") ? URL(fileURLWithPath: folder, isDirectory: true) : nil
        }
        guard let home = environment["HOME"], home.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(".claude", isDirectory: true)
    }

    /// Writes the user-skills plugin into `sessionFolder`, replacing one an earlier process of the session wrote. Creates the user's skill folder when it is missing, since Claude Code 2.1.332 watches a plugin's skill folder only when it exists at start: a skill written there during the session joins from the next message on.
    static func writeUserSkills(inSessionFolder sessionFolder: URL, environment: [String: String]) throws -> UserSkills? {
        guard let configuration = configurationFolder(environment: environment) else { return nil }
        let skills = configuration.appendingPathComponent("skills", isDirectory: true)
        let commands = configuration.appendingPathComponent("commands", isDirectory: true)
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        let plugin = sessionFolder.appendingPathComponent(userSkillsFolderName, isDirectory: true)
        let pluginsFolder = sessionFolder.appendingPathComponent(userPluginsFolderName, isDirectory: true)
        // Removing the folders removes their links, not the user's folders they name.
        for folder in [plugin, pluginsFolder] where FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        try writeLinkedPlugin(at: plugin, name: userSkillsPlugin, description: "The user's own skills and commands, linked by Arch for this agent session.",
                              skills: skills, commands: commands)
        var plugins = [userSkillsPlugin: plugin]
        for (name, installed) in enabledUserPlugins(configuration: configuration) {
            let folder = pluginsFolder.appendingPathComponent(name, isDirectory: true)
            try writeLinkedPlugin(at: folder, name: name, description: "The skills and commands of the user's plugin \(name), linked by Arch for this agent session.",
                                  skills: installed.appendingPathComponent("skills", isDirectory: true), commands: installed.appendingPathComponent("commands", isDirectory: true))
            plugins[name] = folder
        }
        return UserSkills(plugin: plugin, skillsFolder: skills, plugins: plugins)
    }

    /// A plugin folder with a manifest of Arch's and links to `skills` and `commands`, each only when its target is a folder.
    private static func writeLinkedPlugin(at plugin: URL, name: String, description: String, skills: URL, commands: URL) throws {
        let manifestFolder = plugin.appendingPathComponent(".claude-plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: manifestFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let manifest = ["name": name, "description": description, "version": "1"]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: manifestFolder.appendingPathComponent("plugin.json"), options: .atomic)
        for (link, target) in [("skills", skills), ("commands", commands)] {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: target.path, isDirectory: &isFolder), isFolder.boolValue else { continue }
            try FileManager.default.createSymbolicLink(at: plugin.appendingPathComponent(link), withDestinationURL: target)
        }
    }

    /// The plugins the user installed for every project (`scope` `user` in `plugins/installed_plugins.json`) and turned on in `settings.json`'s `enabledPlugins`, by session plugin name with the folder each was installed in, as Claude Code 2.1.332 writes them. Colliding names receive aliases; project plugins belong to their project's working directory.
    static func enabledUserPlugins(configuration: URL) -> [String: URL] {
        func object(_ path: String) -> [String: Any]? {
            (try? Data(contentsOf: configuration.appendingPathComponent(path))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
        guard let enabled = object("settings.json")?["enabledPlugins"] as? [String: Any],
              let installed = object("plugins/installed_plugins.json")?["plugins"] as? [String: Any] else { return [:] }
        var plugins: [String: URL] = [:]
        for key in enabled.keys.sorted() where enabled[key] as? Bool == true {
            guard let at = key.lastIndex(of: "@") else { continue }
            let name = String(key[..<at])
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"),
                  let entries = installed[key] as? [[String: Any]],
                  let path = entries.first(where: { $0["scope"] as? String == "user" })?["installPath"] as? String, path.hasPrefix("/") else { continue }
            var alias = name
            while reservedPluginNames.contains(alias) || plugins[alias] != nil { alias = "user-" + alias }
            plugins[alias] = URL(fileURLWithPath: path, isDirectory: true)
        }
        return plugins
    }

    /// What the model reads about the user's skills, after the static harness. It names the folder, which comes from the tool's own configuration rather than from the session.
    static func userSkillsInstructions(_ skills: UserSkills) -> String {
        """
        Skills: the skill tool lists Arch's skills as arch:<name>, the user's own skills and commands as \(userSkillsPlugin):<name>, and the skills of the user's plugins as <plugin>:<name>. Call one with the skill tool when it fits the task. To install a skill for the user, write its SKILL.md with write_file to \(skills.skillsFolder.path)/<name>/SKILL.md: front matter with name and description, then the instructions, with any files it names beside it. The skill tool calls it as \(userSkillsPlugin):<name> from the user's next message on; until then, read the file with read_file and follow it. Shell lines in a skill (!`…`) do not run in Arch's sessions, and a skill that has them does not start; run what it needs with run_command, as the mode allows.
        """
    }

    // MARK: Arguments

    /// One long-lived session process (agent decision 11). With `skills`, the skill tool and the session's skill folder replace `--disable-slash-commands` (agent decision 16); `userSkills` adds the user's own skills and the instructions to use and install them. With `usesToolServers`, the user's own MCP servers load beside Arch's, and each call of their tools comes to Arch on standard output as a `can_use_tool` control request (Let In-App Agents Use the Tool's Own MCP Servers).
    static func sessionArguments(sessionID: UUID, configuration: URL, instructions: String, model: String, effort: String?, skills: AIAgentSkills?, userSkills: UserSkills? = nil,
                                 maxTurns: Int? = nil, usesToolServers: Bool = false, supportedEffort: [String]? = nil, showsThinking: Bool = false) -> [String] {
        let userSkills = skills == nil ? nil : userSkills
        var arguments = ["-p", "--verbose",
                         "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages",
                         "--no-session-persistence", "--session-id", sessionID.uuidString.lowercased(),
                         "--restricted", "--tools", skills == nil ? "" : "Skill"]
        arguments += usesToolServers ? ["--mcp-config", configuration.path] : ["--strict-mcp-config", "--mcp-config", configuration.path]
        arguments += ["--allowedTools", skills == nil ? "mcp__\(serverName)__*" : "mcp__\(serverName)__*,Skill"]
        arguments += usesToolServers ? ["--permission-mode", "default", "--permission-prompts", "host", "--permission-prompt-tool", "stdio"]
                                     : ["--permission-mode", "dontAsk", "--permission-prompts", "none"]
        if let skills {
            arguments += ["--plugin-dir", skills.folder.path]
            if let userSkills {
                arguments += ["--plugin-dir", userSkills.plugin.path]
                for name in userSkills.plugins.keys.sorted() where name != userSkillsPlugin { arguments += ["--plugin-dir", userSkills.plugins[name]!.path] }
            }
        } else {
            arguments.append("--disable-slash-commands")
        }
        let prompt = userSkills.map { instructions + "\n\n" + userSkillsInstructions($0) } ?? instructions
        arguments += ["--append-system-prompt", prompt]
        if let maxTurns { arguments += ["--max-turns", String(maxTurns)] }
        if !model.isEmpty { arguments += ["--model", model] }
        if let effort, (supportedEffort ?? effortLevels).contains(effort) { arguments += ["--effort", effort] }
        // In print mode with stream-json the tool asks for no thinking display, so a model whose API default omits thinking streams empty thinking blocks; `summarized` brings back the text.
        if showsThinking { arguments += ["--thinking-display", "summarized"] }
        return arguments
    }

    /// A request of another feature: no tools, no server, and the prompt as text on standard input (agent decision 4).
    static func ordinaryArguments(model: String) -> [String] {
        var arguments = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages", "--no-session-persistence",
                         "--restricted", "--tools", "", "--strict-mcp-config", "--permission-mode", "dontAsk", "--permission-prompts", "none",
                         "--disable-slash-commands"]
        if !model.isEmpty { arguments += ["--model", model] }
        return arguments
    }

    /// The telemetry, update, instruction file, and memory switches every run gets, on top of the tool's run environment.
    static let quietEnvironment = ["DISABLE_TELEMETRY": "1", "DISABLE_ERROR_REPORTING": "1", "DISABLE_AUTOUPDATER": "1",
                                   "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "ENABLE_TOOL_SEARCH": "false",
                                   "CLAUDE_CODE_DISABLE_CLAUDE_MDS": "1", "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1"]

    static func ordinaryEnvironment(_ base: [String: String]) -> [String: String] {
        base.merging(quietEnvironment) { _, fixed in fixed }
    }

    /// Startup follows the user's setting. Claude Code 2.1.332 clamps MCP calls to 2,147,483,647 ms; use that ceiling and disable its separate idle timeout so Arch adds no shorter deadline. With skills, fast mode stays off; the bundled and policy skills stay on, since a skill runs only with the session's tools.
    /// With `usesToolServers`, `MCP_CONNECTION_NONBLOCKING=false` makes the tool connect the user's servers before `init`, which otherwise lists none of them.
    static func sessionEnvironment(_ base: [String: String], skills: AIAgentSkills?, usesToolServers: Bool = false, server: AIAgentToolServer? = nil) -> [String: String] {
        var environment = ordinaryEnvironment(base)
        let milliseconds = (server?.startupTimeoutSeconds ?? 20).multipliedReportingOverflow(by: 1000)
        environment["MCP_TIMEOUT"] = String(milliseconds.overflow ? Int.max : milliseconds.partialValue)
        environment["MCP_TOOL_TIMEOUT"] = "2147483647"
        environment["CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT"] = "0"
        if usesToolServers { environment["MCP_CONNECTION_NONBLOCKING"] = "false" }
        if skills != nil {
            environment["CLAUDE_CODE_DISABLE_FAST_MODE"] = "1"
        }
        return environment
    }

    /// `mcp.json`, which keeps the ticket out of the argument list.
    static func mcpConfiguration(_ server: AIAgentToolServer) throws -> Data {
        let entry: [String: Any] = ["type": "stdio", "command": server.executable.path, "args": server.arguments, "env": server.environment]
        return try JSONSerialization.data(withJSONObject: ["mcpServers": [serverName: entry]], options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// One user message on standard input. A leading slash stays model input instead of executing a CLI command before Arch's mode can apply.
    static func userMessage(_ text: String) -> Data {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") ? "The user's request (use the named skill when applicable):\n\n" + text : text
        return userBlocks([prompt])
    }

    /// Claude Code parses the final text block as a command. Keep tab context and history out of the condition.
    static func goalMessage(context: String, command: String) -> Data {
        return userBlocks(context.isEmpty ? [command] : [context, command])
    }

    private static func userBlocks(_ texts: [String]) -> Data {
        let content = texts.map { ["type": "text", "text": $0] }
        return jsonLine(["type": "user", "message": ["role": "user", "content": content]])
    }

    /// The answer to a `can_use_tool` control request: allow with the call's own input, or deny with a sentence the model reads.
    static func permissionResponse(requestID: String, answer: AIAgentToolPermission.Answer, input: [String: Any]) -> Data {
        let response: [String: Any]
        switch answer {
        case .allow: response = ["behavior": "allow", "updatedInput": input]
        case .deny(let message): response = ["behavior": "deny", "message": message]
        }
        return jsonLine(["type": "control_response", "response": ["subtype": "success", "request_id": requestID, "response": response]])
    }

    /// Stops the turn; the process stays for the next message.
    static func interrupt(requestID: String) -> Data {
        jsonLine(["type": "control_request", "request_id": requestID, "request": ["subtype": "interrupt"]])
    }

    /// Switches the running process to `model` from its next message, keeping the conversation; an empty name is the tool's default. 2.1.332 answers with a `control_response` that names the model it resolved, or an error that keeps the model, and the next message's `init` names the model.
    static func setModel(requestID: String, model: String) -> Data {
        jsonLine(["type": "control_request", "request_id": requestID, "request": ["subtype": "set_model", "model": model.isEmpty ? "default" : model]])
    }

    /// The prefix of the request IDs of `setModel(requestID:model:)`.
    static let setModelRequestPrefix = "arch-model-"

    private static func jsonLine(_ object: [String: Any]) -> Data {
        var data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        data.append(0x0A)
        return data
    }

    // MARK: Probe

    /// `--version`, then whether `--help` lists every flag Arch passes. Runs no model.
    static func probe(executable: URL, environment: [String: String]) async throws -> AIAgentProbeResult {
        let version = AIAgentToolStatus.versionNumber(in: try await AIAgentCommand.run(executable, ["--version"], environment: environment).output)
        let help = try await AIAgentCommand.run(executable, ["--help"], environment: environment)
        let missing = missingFlags(inHelp: help.output)
        if !missing.isEmpty {
            throw AIAgentToolError(detail: localized("Claude Code\(version.map { " \($0)" } ?? "") does not accept \(missing.joined(separator: ", ")). Update Claude Code in the terminal."))
        }
        // The option is hidden from help. With no value, its parser reports a missing argument before it can start a model.
        let limit = try await AIAgentCommand.run(executable, ["--max-turns"], environment: environment)
        let acceptsLimit = !limit.succeeded && limit.errorLine?.contains("--max-turns") == true && limit.errorLine?.contains("argument missing") == true
        // Also hidden from help, and checked the same way. A version without it runs sessions without the thinking text, as before.
        let display = try await AIAgentCommand.run(executable, ["--thinking-display"], environment: environment)
        let acceptsDisplay = !display.succeeded && display.errorLine?.contains("--thinking-display") == true && display.errorLine?.contains("argument missing") == true
        return AIAgentProbeResult(version: version, supportsRunOption: acceptsLimit, showsThinking: acceptsDisplay)
    }

    static func missingFlags(inHelp help: String) -> [String] {
        requiredFlags.filter { flag in
            help.firstMatch(of: try! Regex("(^|[\\s,])\(flag)([\\s,<=]|$)").anchorsMatchLineEndings()) == nil
        }
    }
}

// MARK: - Start check

/// What every `init` event must show (`docs/agents.md`, Claude Code ▸ Start check): in a session, Arch's connected server with the tools it offered.
struct ClaudeCodeStartCheck {
    /// nil for an ordinary request, which Arch's server is not part of.
    var session: Session?

    /// What a session's `init` must report: the tools that the server offered.
    struct Session {
        /// The server's `tools/list` answers on the session's connection, the first one first, by MCP name.
        var offeredTools: [[String]]
        /// The session's skill folder, with which `init` names the skills the skill tool can call.
        var skills: AIAgentSkills?
        /// The user's own MCP servers may load: their tools, their prompts as `mcp__<server>__<prompt>` commands, and the permission mode `default`, whose prompts come to Arch.
        var usesToolServers = false
    }

    /// Whether `event` passes; otherwise the sentence the user sees. Only what keeps a session from running stops it: Arch's server must be connected and list the tools it offered, every tool of the first `tools/list` answer on the process's first `init` (`isFirst`), and those every answer shares on later ones. Anything else the tool loads, as its own tools, servers, skills, plugins, or agent types, is left to the tool and the user.
    func failure(of event: [String: Any], isFirst: Bool) -> String? {
        guard let session else { return nil }
        let prefix = "mcp__\(ClaudeCodeAgent.serverName)__"
        let tools = event["tools"] as? [String] ?? []
        let servers = event["mcp_servers"] as? [[String: Any]] ?? []
        let listed = Set(tools.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
        let offered = session.offeredTools
        let common = offered.dropFirst().reduce(Set(offered.first ?? [])) { $0.intersection($1) }
        let required = isFirst ? Set(offered.first ?? []) : common
        let arch = servers.filter { $0["name"] as? String == ClaudeCodeAgent.serverName }
        if !required.isSubset(of: listed) || arch.count != 1 || arch.first?["status"] as? String != "connected" {
            return localized("Arch's tools did not connect.")
        }
        return nil
    }

    /// A tool or prompt of one of the user's servers, `mcp__<server>__<name>`, and not of Arch's.
    static func isToolServerName(_ name: String) -> Bool {
        guard name.hasPrefix("mcp__"), !name.hasPrefix("mcp__\(ClaudeCodeAgent.serverName)__") else { return false }
        return name.dropFirst(5).contains("__")
    }
}

// MARK: - Stream

/// Turns Claude Code's stream-json lines into the runner's events. Text comes only from `stream_event` deltas. The assistant message also names the model that served it. Every `init` goes through the start check, and one that fails throws `blockedByPolicy(.agentUsedOwnTools)`. Each `message_start` is the model's output, which the runner's `ready` waits for.
struct ClaudeCodeStreamDecoder {
    var check: ClaudeCodeStartCheck
    let provider: AIProviderID
    private var hasPassedInit = false
    /// Each model request's last reported usage in the current turn, for a turn that an interrupt ended.
    private var requestUsages: [AIUsage] = []
    var streamingUsage: AIUsage? {
        requestUsages.isEmpty ? nil : requestUsages.reduce(AIUsage(inputTokens: 0, outputTokens: 0), +)
    }
    /// Whether a `rate_limit_event` since the last `result` reported `rejected`, and the reset time it gave.
    private var isLimitRejected = false
    private var limitResetsAt: Date?

    init(check: ClaudeCodeStartCheck, provider: AIProviderID) {
        self.check = check
        self.provider = provider
    }

    mutating func decode(_ object: [String: Any]) throws -> [AIAgentStreamEvent] {
        switch object["type"] as? String {
        case "system":
            guard object["subtype"] as? String == "init" else { return [] }
            if let failure = check.failure(of: object, isFirst: !hasPassedInit) {
                throw AIError.blockedByPolicy(.agentUsedOwnTools(failure))
            }
            requestUsages = []
            defer { hasPassedInit = true }
            var events: [AIAgentStreamEvent] = hasPassedInit ? [] : [.started(threadID: nil)]
            // With a skill folder, `skills` names what the skill tool can call: Arch's, the user's, and the tool's bundled skills.
            if check.session?.skills != nil { events.append(.skills(object["skills"] as? [String] ?? [])) }
            return events
        case "stream_event":
            return streamEvent(object["event"] as? [String: Any] ?? [:])
        case "control_request":
            return permissionRequest(object)
        case "control_response":
            return Self.setModelRefusal(object["response"] as? [String: Any] ?? [:]).map { [.modelSwitchRefused($0)] } ?? []
        case "assistant":
            let message = object["message"] as? [String: Any]
            // Local command replies have no stream deltas. A regular model reply is already streamed.
            if hasPassedInit, (object["local_command_run"] as? [String: Any])?["command"] as? String == "goal",
               message?["model"] as? String == "<synthetic>",
               object["error"] == nil, let blocks = message?["content"] as? [[String: Any]],
               let text = blocks.first?["text"] as? String {
                return [.output, .text(text + "\n\n")]
            }
            return Self.reportedModel(message?["model"])
        case "rate_limit_event":
            let info = object["rate_limit_info"] as? [String: Any] ?? [:]
            if info["status"] as? String == "rejected" {
                isLimitRejected = true
                limitResetsAt = (info["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }
            }
            return Self.rateLimitNotice(info).map { [.notice($0)] } ?? []
        case "result":
            return result(object)
        default:
            return []
        }
    }

    /// A refused model switch keeps the model; the notice says so with the tool's reason, as "Model 'x' not found".
    static func setModelRefusal(_ response: [String: Any]) -> String? {
        guard response["subtype"] as? String == "error", (response["request_id"] as? String)?.hasPrefix(ClaudeCodeAgent.setModelRequestPrefix) == true else { return nil }
        let reason = response["error"] as? String ?? localized("an error")
        return localized("Claude Code kept its model: \(reason).")
    }

    /// A `can_use_tool` request for a tool of one of the user's servers goes to Arch's answer; any other control request is denied without asking.
    private func permissionRequest(_ object: [String: Any]) -> [AIAgentStreamEvent] {
        guard let requestID = object["request_id"] as? String else { return [] }
        let request = object["request"] as? [String: Any] ?? [:]
        let tool = request["tool_name"] as? String ?? ""
        let input = request["input"] as? [String: Any] ?? [:]
        guard request["subtype"] as? String == "can_use_tool", check.session?.usesToolServers == true, ClaudeCodeStartCheck.isToolServerName(tool) else {
            return [.permission(requestID: requestID, permission: nil, input: input)]
        }
        let parts = tool.dropFirst(5).components(separatedBy: "__")
        let server = (request["mcp_server"] as? [String: Any])?["name"] as? String ?? parts[0]
        let name = parts.dropFirst().joined(separator: "__")
        let shown = (try? JSONSerialization.data(withJSONObject: input, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
        let permission = AIAgentToolPermission(tool: tool, server: server, name: name, displayName: request["display_name"] as? String, input: shown)
        return [.permission(requestID: requestID, permission: permission, input: input)]
    }

    private static func reportedModel(_ value: Any?) -> [AIAgentStreamEvent] {
        guard let name = value as? String, !name.isEmpty, name != "<synthetic>" else { return [] }
        return [.reportedModel(name)]
    }

    private mutating func streamEvent(_ event: [String: Any]) -> [AIAgentStreamEvent] {
        switch event["type"] as? String {
        case "message_start":
            let message = event["message"] as? [String: Any]
            if let usage = message?["usage"] as? [String: Any] { requestUsages.append(Self.usage(usage)) }
            return Self.reportedModel(message?["model"]) + [.output]
        case "message_delta":
            if let usage = event["usage"] as? [String: Any], !requestUsages.isEmpty {
                requestUsages[requestUsages.count - 1] = Self.usage(usage, over: requestUsages[requestUsages.count - 1])
            }
        case "content_block_start":
            // A thinking block can carry only a signature, its text left out or redacted; the empty thinking still tells the panel that the model thought.
            let block = event["content_block"] as? [String: Any] ?? [:]
            switch block["type"] as? String {
            case "thinking": return [.thinking(block["thinking"] as? String ?? "")]
            case "redacted_thinking": return [.thinking("")]
            default: break
            }
        case "content_block_delta":
            let delta = event["delta"] as? [String: Any] ?? [:]
            switch delta["type"] as? String {
            case "text_delta":
                if let text = delta["text"] as? String, !text.isEmpty { return [.text(text)] }
            case "thinking_delta":
                if let text = delta["thinking"] as? String, !text.isEmpty { return [.thinking(text)] }
            default:
                break
            }
        default:
            break
        }
        return []
    }

    /// The turn's end. After an interrupt, `result.usage` leaves out the interrupted request, so the turn's usage is the sum of each request's last stream usage instead.
    private mutating func result(_ object: [String: Any]) -> [AIAgentStreamEvent] {
        defer {
            requestUsages = []
            isLimitRejected = false
            limitResetsAt = nil
        }
        let subtype = object["subtype"] as? String
        let reason = object["terminal_reason"] as? String
        let usage: AIUsage? = reason == "aborted_streaming"
            ? requestUsages.reduce(AIUsage(inputTokens: 0, outputTokens: 0), +)
            : (object["usage"] as? [String: Any]).map { Self.usage($0) }
        var events: [AIAgentStreamEvent] = []
        if reason != "aborted_streaming", let models = object["model_usage_since_last_result"] as? [String: Any],
           models.count == 1 {
            events += Self.reportedModel(models.keys.first)
        }
        if let usage { events.append(.usage(usage)) }
        if subtype == "error_max_turns" {
            events.append(.turnEnded(.turnLimit))
        } else if reason == "aborted_streaming" {
            // An interrupt ends the turn this way; one during a tool call also reports `error_during_execution` with `is_error`, as Claude Code 2.1.332 does.
            events.append(.turnEnded(.stopped))
        } else if object["is_error"] as? Bool == true || subtype != "success" {
            let detail = (object["result"] as? String) ?? (object["errors"] as? [String])?.joined(separator: " ") ?? localized("Claude Code ended the turn with \(subtype ?? localized("an error")).")
            events.append(.turnFailed(error(of: object, detail: detail)))
        } else {
            events.append(.turnEnded(.completed))
        }
        return events
    }

    /// A usage limit (HTTP 429, `api_error` `usage_limit_reached`, or a `rate_limit_event` that reported `rejected`) as `rateLimited` until the reset time the tool gave, and a sign-in the tool asks for again as `authentication`.
    private func error(of object: [String: Any], detail: String) -> AIError {
        let status = object["api_error_status"] as? Int
        if status == 429 || object["api_error"] as? String == "usage_limit_reached" || isLimitRejected {
            return .rateLimited(provider, until: limitResetsAt)
        }
        if status == 401 || detail.contains("/login") { return .authentication(provider) }
        return .providerUnavailable(provider, detail: detail)
    }

    /// As the `messages` format counts: tokens written to the cache count as input, tokens read from it as cached input.
    static func usage(_ object: [String: Any], over earlier: AIUsage? = nil) -> AIUsage {
        var usage = earlier ?? AIUsage(inputTokens: 0, outputTokens: 0)
        if let input = object["input_tokens"] as? Int { usage.inputTokens = input + (object["cache_creation_input_tokens"] as? Int ?? 0) }
        if let cached = object["cache_read_input_tokens"] as? Int { usage.cachedInputTokens = cached }
        if let output = object["output_tokens"] as? Int { usage.outputTokens = output }
        return usage
    }

    /// A notice only when the tool reports a limit other than `allowed`, with its reset time when it gives one.
    static func rateLimitNotice(_ info: [String: Any]) -> String? {
        guard let status = info["status"] as? String, status != "allowed" else { return nil }
        let kind = (info["rateLimitType"] as? String).map { " (\($0.replacingOccurrences(of: "_", with: " ")))" } ?? ""
        guard let reset = info["resetsAt"] as? Double else { return localized("Claude Code reports its usage limit\(kind): \(status).") }
        let date = AppLocale.string(from: Date(timeIntervalSince1970: reset), date: .abbreviated, time: .shortened)
        return localized("Claude Code reports its usage limit\(kind): \(status), until \(date).")
    }
}
