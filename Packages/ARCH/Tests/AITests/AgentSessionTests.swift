// Tests agent sessions on the user's CLI (docs/agents.md, Tests ▸ AITests).
// Tests the exact arguments and environments of Claude Code and Codex.
// Tests the start check and stream watcher.
// Tests feature derivation and the configuration probe.
// Probes run again when the executable changes.
// Tests open input mode, Stop, and the idle timer.
// Tests fallbacks before `ready`.
// Tests Codex's thread deletion.
// Tests usage under `agent`.
// An automatic feature's turns stay under the daily limit and behind the user's requests.
// Tests the derived `agent` capability and the presets' ordinary requests.
// Shell scripts stand in for `claude` and `codex`.
// They replay the recorded streams in `Fixtures/Agent`.
// No test therefore reaches a real tool or model.
import Darwin
import Foundation
import Testing
@testable import AI

private let agentFixtures = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/Agent", isDirectory: true)
private let harness = "You are a browser agent in Arch.\nUse only Arch's tools; say \"done\" when finished."
private let ticketServer = AIAgentToolServer(executable: URL(fileURLWithPath: "/Applications/Arch.app/Contents/Helpers/arch-mcp"), arguments: ["--session"],
                                             environment: ["ARCH_AGENT_TICKET": "ticket-1"], tools: ["click", "list_tabs", "session_info"])
/// The skill folder of the recorded `claude-skills` run.
private let recordedSkills = AIAgentSkills(folder: URL(fileURLWithPath: "/private/var/folders/xx/fixture/T/arch-skills"), plugin: "arch", names: ["arch-browser"])
private let agentFeature = AIFeature(id: .agent, name: "Agent", summary: "", trigger: .user, data: AIDataScope(kinds: [.page, .selection, .file]), requirements: [.agent])
/// An agent hook's feature, whose runs start sessions on a route of their own.
private let automaticAgentFeature = AIFeature(id: AIFeatureID(rawValue: "agentHook.test"), name: "Hook Test", summary: "", trigger: .automatic, data: .textOnly,
                                              requirements: [.agent], routing: .perRequest)

// MARK: - The user's own MCP servers

/// Claude Code sessions with Let In-App Agents Use Claude Code's Own MCP Servers: the arguments, the start check, and the `can_use_tool` requests that Arch answers on standard input. The request and init shapes are those Claude Code 2.1.332 printed for a claude.ai connector.
@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentToolServerTests {
    private static let notionCall = #"{"type":"control_request","request_id":"req-1","request":{"subtype":"can_use_tool","tool_name":"mcp__claude_ai_Notion__notion-get-self","mcp_server":{"name":"claude.ai Notion","source":"claudeai"},"display_name":"Notion-Get-Self","input":{"verbose":true},"tool_use_id":"toolu_1"}}"#

    private static func withToolServers(_ initLine: Substring) throws -> String {
        var event = try #require(try JSONSerialization.jsonObject(with: Data(initLine.utf8)) as? [String: Any])
        event["permissionMode"] = "default"
        event["tools"] = (event["tools"] as? [String] ?? []) + ["mcp__claude_ai_Notion__notion-get-self"]
        event["mcp_servers"] = (event["mcp_servers"] as? [[String: Any]] ?? []) + [["name": "claude.ai Notion", "status": "connected"], ["name": "claude.ai Figma", "status": "pending"]]
        event["slash_commands"] = (event["slash_commands"] as? [String] ?? []) + ["mcp__claude_ai_Notion__make-this-a-notion-page"]
        return String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
    }

    @Test func theArgumentsLoadTheUsersServersAndSendPromptsToArch() {
        let folder = URL(fileURLWithPath: "/tmp/session/mcp.json")
        let on = ClaudeCodeAgent.sessionArguments(sessionID: UUID(), configuration: folder, instructions: "", model: "", effort: nil, skills: nil, usesToolServers: true)
        #expect(!on.contains("--strict-mcp-config"))
        #expect(on.contains("--mcp-config") && on.contains("--restricted"))
        #expect(on.firstIndex(of: "--tools").map { on[$0 + 1] } == "")
        #expect(on.firstIndex(of: "--allowedTools").map { on[$0 + 1] } == "mcp__arch__*")
        #expect(on.firstIndex(of: "--permission-mode").map { on[$0 + 1] } == "default")
        #expect(on.firstIndex(of: "--permission-prompts").map { on[$0 + 1] } == "host")
        #expect(on.firstIndex(of: "--permission-prompt-tool").map { on[$0 + 1] } == "stdio")
        let off = ClaudeCodeAgent.sessionArguments(sessionID: UUID(), configuration: folder, instructions: "", model: "", effort: nil, skills: nil)
        #expect(off.contains("--strict-mcp-config") && !off.contains("--permission-prompt-tool"))
        #expect(ClaudeCodeAgent.sessionEnvironment([:], skills: nil, usesToolServers: true)["MCP_CONNECTION_NONBLOCKING"] == "false")
        #expect(ClaudeCodeAgent.sessionEnvironment([:], skills: nil)["MCP_CONNECTION_NONBLOCKING"] == nil)
    }

    @Test func theStartCheckAcceptsTheUsersServersOnlyWhenAsked() throws {
        let text = try String(contentsOf: agentFixtures.appendingPathComponent("claude-session.stdout.jsonl"), encoding: .utf8)
        let line = try #require(text.split(separator: "\n").first { $0.contains(#""subtype":"init""#) })
        let event = try #require(try JSONSerialization.jsonObject(with: Data(try Self.withToolServers(line).utf8)) as? [String: Any])
        let tools = ["click", "list_tabs", "session_info"]
        let on = ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [tools], usesToolServers: true))
        #expect(on.failure(of: event, isFirst: true) == nil)
        let off = try #require(ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [tools])).failure(of: event, isFirst: true))
        #expect(off.contains("mcp__claude_ai_Notion__notion-get-self") && off.contains("the server claude.ai Notion") && off.contains("the permission mode default"))
        // Still refused with the setting: a built-in tool, an unlisted tool of Arch's server, and the mode that skips prompts.
        for (field, value, named) in [("tools", ["Bash"], "Bash"), ("tools", ["mcp__arch__type"], "mcp__arch__type")] {
            var other = event
            other[field] = (event[field] as? [String] ?? []) + value
            #expect(on.failure(of: other, isFirst: true)?.contains(named) == true)
        }
        var skipping = event
        skipping["permissionMode"] = "dontAsk"
        #expect(on.failure(of: skipping, isFirst: true)?.contains("the permission mode dontAsk") == true)
        #expect(ClaudeCodeStartCheck.isToolServerName("mcp__claude_ai_Slack__slack_send_message"))
        #expect(!ClaudeCodeStartCheck.isToolServerName("mcp__arch__click") && !ClaudeCodeStartCheck.isToolServerName("mcp__lonely") && !ClaudeCodeStartCheck.isToolServerName("Bash"))
    }

    @Test func aRequestForAnotherToolIsDeniedWithoutAsking() throws {
        var decoder = ClaudeCodeStreamDecoder(check: ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [], usesToolServers: true)), provider: AIProviderID())
        let object = try #require(try JSONSerialization.jsonObject(with: Data(Self.notionCall.utf8)) as? [String: Any])
        guard case .permission("req-1", let permission?, _) = try #require(try decoder.decode(object).first) else { Issue.record("no permission"); return }
        #expect(permission == AIAgentToolPermission(tool: "mcp__claude_ai_Notion__notion-get-self", server: "claude.ai Notion", name: "notion-get-self",
                                                     displayName: "Notion-Get-Self", input: "{\n  \"verbose\" : true\n}"))
        for tool in ["Bash", "mcp__arch__click"] {
            var request = object
            request["request"] = ["subtype": "can_use_tool", "tool_name": tool, "input": [:]]
            guard case .permission(_, nil, _) = try #require(try decoder.decode(request).first) else { Issue.record("\(tool) was not denied"); continue }
        }
        var without = ClaudeCodeStreamDecoder(check: ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [])), provider: AIProviderID())
        guard case .permission(_, nil, _) = try #require(try without.decode(object).first) else { Issue.record("allowed without the setting"); return }
    }

    @Test func theAnswerReachesClaudeCodeOnStandardInput() async throws {
        var turns = try claudeTurns("claude-session")
        var lines = turns[0].split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        let initIndex = try #require(lines.firstIndex { $0.contains(#""subtype":"init""#) })
        lines[initIndex] = try Self.withToolServers(Substring(lines[initIndex]))
        lines.insert(Self.notionCall, at: initIndex + 1)
        lines.insert(Self.notionCall.replacingOccurrences(of: "req-1", with: "req-2"), at: initIndex + 2)
        turns[0] = lines.joined(separator: "\n") + "\n"
        let cli = try FakeCLI.claude(turns: turns)
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        let session = try fixture.start(usesToolServers: true)
        var asked: [AIAgentToolPermission] = []
        session.toolPermission = { permission in
            asked.append(permission)
            return asked.count == 1 ? .allow : .deny("No.")
        }
        let log = AgentEventLog(session)
        try session.send("Call session_info.")
        try await log.wait { $0.contains("finished:completed") }
        for _ in 0..<500 where !cli.text("stdin.log").contains("req-2") { try await Task.sleep(for: .milliseconds(10)) }
        await session.end()
        #expect(asked.map(\.server) == ["claude.ai Notion", "claude.ai Notion"])
        let call = try #require(cli.calls().last)
        #expect(!call.contains("--strict-mcp-config") && call.contains("--permission-prompt-tool"))
        #expect(cli.environment()["MCP_CONNECTION_NONBLOCKING"] == "false")
        let answers = cli.text("stdin.log").split(separator: "\n").filter { $0.contains("control_response") }
        #expect(answers.count == 2)
        #expect(answers[0].contains(#""request_id":"req-1""#) && answers[0].contains(#""behavior":"allow""#) && answers[0].contains(#""updatedInput":{"verbose":true}"#))
        #expect(answers[1].contains(#""request_id":"req-2""#) && answers[1].contains(#""behavior":"deny""#) && answers[1].contains(#""message":"No.""#))
    }
}

// MARK: - Arguments and environment

@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentArgumentTests {
    @Test func claudeCodeSessionArgumentsAndEnvironment() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: cli, model: "haiku", environment: ["ANTHROPIC_API_KEY": "sk-never", "CLAUDE_CONFIG_DIR": "/custom"])
        let session = try fixture.start(effort: "low")
        let log = AgentEventLog(session)
        try session.send("Call the session_info tool, then reply with only the code word it returned.")
        try await log.wait { $0.contains("finished:completed") }
        await session.end()

        let call = try #require(cli.calls().last)
        let sessionID = try #require(call.firstIndex(of: "--session-id").map { call[$0 + 1] })
        #expect(UUID(uuidString: sessionID) != nil)
        #expect(call == ["-p", "--verbose", "--input-format", "stream-json", "--output-format", "stream-json", "--include-partial-messages",
                         "--no-session-persistence", "--session-id", sessionID, "--restricted", "--tools", "", "--strict-mcp-config",
                         "--mcp-config", fixture.folder.appendingPathComponent("mcp.json").path, "--allowedTools", "mcp__arch__*",
                         "--permission-mode", "dontAsk", "--permission-prompts", "none", "--disable-slash-commands",
                         "--append-system-prompt", harness, "--model", "haiku", "--effort", "low"])
        #expect(!call.contains("--fallback-model"))

        let environment = cli.environment()
        #expect(environment["DISABLE_TELEMETRY"] == "1")
        #expect(environment["DISABLE_ERROR_REPORTING"] == "1")
        #expect(environment["DISABLE_AUTOUPDATER"] == "1")
        #expect(environment["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] == "1")
        #expect(environment["ENABLE_TOOL_SEARCH"] == "false")
        #expect(environment["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] == "1")
        #expect(environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] == "1")
        #expect(environment["MCP_TIMEOUT"] == "20000")
        #expect(environment["MCP_TOOL_TIMEOUT"] == "2147483647")
        #expect(environment["CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT"] == "0")
        #expect(environment["CLAUDE_CONFIG_DIR"] == "/custom")
        #expect(environment["TERM"] == "dumb")
        #expect(environment["ANTHROPIC_API_KEY"] == nil)
        #expect(environment["ARCH_AGENT_TICKET"] == nil)
        #expect(environment["CLAUDE_CODE_DISABLE_BUNDLED_SKILLS"] == nil)
    }

    @Test func claudeCodeKeepsTheTicketInModeSixHundredMCPConfiguration() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: cli)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        let folderMode = try FileManager.default.attributesOfItem(atPath: fixture.folder.path)[.posixPermissions] as? Int
        #expect(folderMode == 0o700)
        try session.send("Hello")
        try await log.wait { $0.contains("finished:completed") }
        let configuration = fixture.folder.appendingPathComponent("mcp.json")
        let mode = try FileManager.default.attributesOfItem(atPath: configuration.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: configuration)) as? [String: Any])
        let arch = try #require((object["mcpServers"] as? [String: Any])?["arch"] as? [String: Any])
        #expect(arch["type"] as? String == "stdio")
        #expect(arch["command"] as? String == "/Applications/Arch.app/Contents/Helpers/arch-mcp")
        #expect(arch["args"] as? [String] == ["--session"])
        #expect(arch["env"] as? [String: String] == ["ARCH_AGENT_TICKET": "ticket-1"])
        await session.end()
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
    }

    @Test func claudeCodeWithSessionSkillsLoadsTheirFolderWithTheSkillTool() {
        let skills = AIAgentSkills(folder: URL(fileURLWithPath: "/private/tmp/arch-skills"), plugin: "arch", names: ["arch-browser"])
        let arguments = ClaudeCodeAgent.sessionArguments(sessionID: UUID(), configuration: URL(fileURLWithPath: "/private/tmp/session/mcp.json"),
                                                         instructions: harness, model: "", effort: "extreme", skills: skills)
        #expect(arguments.contains("--plugin-dir"))
        #expect(arguments[arguments.firstIndex(of: "--plugin-dir")! + 1] == "/private/tmp/arch-skills")
        #expect(arguments[arguments.firstIndex(of: "--tools")! + 1] == "Skill")
        #expect(arguments[arguments.firstIndex(of: "--allowedTools")! + 1] == "mcp__arch__*,Skill")
        #expect(arguments[arguments.firstIndex(of: "--settings")! + 1] == #"{"skillOverrides":{"plugin-authoring":"off"}}"#)
        #expect(!arguments.contains("--disable-slash-commands"))
        #expect(!arguments.contains("--model"))
        // Arch leaves out an effort the tool does not accept.
        #expect(!arguments.contains("--effort"))
        // The bundled and policy skills stay on; fast mode stays off.
        let environment = ClaudeCodeAgent.sessionEnvironment(["HOME": "/h"], skills: skills)
        #expect(environment["CLAUDE_CODE_DISABLE_BUNDLED_SKILLS"] == nil)
        #expect(environment["CLAUDE_CODE_DISABLE_POLICY_SKILLS"] == nil)
        #expect(environment["CLAUDE_CODE_DISABLE_FAST_MODE"] == "1")
        let plain = ClaudeCodeAgent.sessionEnvironment(["HOME": "/h"], skills: nil)
        #expect(plain["CLAUDE_CODE_DISABLE_FAST_MODE"] == nil)
        // Without user skills the prompt is the harness alone.
        #expect(arguments[arguments.firstIndex(of: "--append-system-prompt")! + 1] == harness)
    }

    @Test func claudeCodeLoadsTheUsersSkillsBesideArchsAndSaysWhereToInstallOne() throws {
        let directory = temporaryDirectory()
        let configuration = directory.appendingPathComponent("claude", isDirectory: true)
        let commands = configuration.appendingPathComponent("commands", isDirectory: true)
        try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
        let session = directory.appendingPathComponent("session", isDirectory: true)
        try FileManager.default.createDirectory(at: session, withIntermediateDirectories: true)
        // Installed plugins as Claude Code writes them: one for every project and on, one off, one of a project, and one that takes a session plugin's name.
        let helper = directory.appendingPathComponent("cache/market/helper/1.0.0", isDirectory: true)
        try FileManager.default.createDirectory(at: helper.appendingPathComponent("skills/helper-skill"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: helper.appendingPathComponent("hooks"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configuration.appendingPathComponent("plugins"), withIntermediateDirectories: true)
        let entry: (String, String) -> [[String: Any]] = { scope, path in [["scope": scope, "installPath": path, "version": "1.0.0"]] }
        let installed: [String: Any] = ["version": 2, "plugins": ["helper@market": entry("user", helper.path), "off@market": entry("user", helper.path),
                                                                  "project@market": entry("project", helper.path), "arch@market": entry("user", helper.path)]]
        try JSONSerialization.data(withJSONObject: installed).write(to: configuration.appendingPathComponent("plugins/installed_plugins.json"))
        let settings: [String: Any] = ["enabledPlugins": ["helper@market": true, "off@market": false, "project@market": true, "arch@market": true]]
        try JSONSerialization.data(withJSONObject: settings).write(to: configuration.appendingPathComponent("settings.json"))
        // The user's skill folder is created when missing, so that a skill written during the session joins.
        let user = try #require(try ClaudeCodeAgent.writeUserSkills(inSessionFolder: session, environment: ["HOME": "/h", "CLAUDE_CONFIG_DIR": configuration.path]))
        #expect(user.skillsFolder.path == configuration.appendingPathComponent("skills").path)
        #expect(FileManager.default.fileExists(atPath: user.skillsFolder.path))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: user.plugin.appendingPathComponent("skills").path) == user.skillsFolder.path)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: user.plugin.appendingPathComponent("commands").path) == commands.path)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: user.plugin.appendingPathComponent(".claude-plugin/plugin.json"))) as? [String: String]
        #expect(manifest?["name"] == "user")
        // Enabled plugins for every project join, including a colliding name under its session alias.
        #expect(Set(user.plugins.keys) == ["user", "helper", "user-arch"])
        let linked = try #require(user.plugins["helper"])
        let renamed = try #require(user.plugins["user-arch"])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linked.appendingPathComponent("skills").path) == helper.appendingPathComponent("skills").path)
        #expect(!FileManager.default.fileExists(atPath: linked.appendingPathComponent("hooks").path))
        #expect(!FileManager.default.fileExists(atPath: linked.appendingPathComponent("commands").path))
        // A second process of the session replaces the plugin, and removing it leaves the user's folders.
        try FileManager.default.createDirectory(at: user.skillsFolder.appendingPathComponent("kept"), withIntermediateDirectories: true)
        #expect(try ClaudeCodeAgent.writeUserSkills(inSessionFolder: session, environment: ["CLAUDE_CONFIG_DIR": configuration.path]) == user)
        try FileManager.default.removeItem(at: session)
        #expect(FileManager.default.fileExists(atPath: user.skillsFolder.appendingPathComponent("kept").path))
        // The folder comes from `CLAUDE_CONFIG_DIR`, else `HOME`, and only as an absolute path.
        #expect(ClaudeCodeAgent.configurationFolder(environment: ["HOME": "/h"])?.path == "/h/.claude")
        #expect(ClaudeCodeAgent.configurationFolder(environment: ["HOME": "/h", "CLAUDE_CONFIG_DIR": "~/c"]) == nil)
        #expect(ClaudeCodeAgent.configurationFolder(environment: ["HOME": "h"]) == nil)

        let skills = AIAgentSkills(folder: URL(fileURLWithPath: "/private/tmp/arch-skills"), plugin: "arch", names: ["arch-browser"])
        let arguments = ClaudeCodeAgent.sessionArguments(sessionID: UUID(), configuration: URL(fileURLWithPath: "/private/tmp/session/mcp.json"),
                                                         instructions: harness, model: "", effort: nil, skills: skills, userSkills: user)
        #expect(arguments.indices.filter { arguments[$0] == "--plugin-dir" }.map { arguments[$0 + 1] } == ["/private/tmp/arch-skills", user.plugin.path, linked.path, renamed.path])
        #expect(arguments.contains("--restricted"))
        let prompt = arguments[arguments.firstIndex(of: "--append-system-prompt")! + 1]
        #expect(prompt.hasPrefix(harness) && prompt.contains(user.skillsFolder.path + "/<name>/SKILL.md"))
        // Without Arch's skill folder there is no skill tool, so the user's skills stay out too.
        let without = ClaudeCodeAgent.sessionArguments(sessionID: UUID(), configuration: URL(fileURLWithPath: "/private/tmp/session/mcp.json"),
                                                       instructions: harness, model: "", effort: nil, skills: nil, userSkills: user)
        #expect(!without.contains("--plugin-dir") && without[without.firstIndex(of: "--append-system-prompt")! + 1] == harness)
    }

    @Test func codexListsTheUsersSkillsOnlyInASessionWithSkills() {
        let server = AIAgentToolServer(executable: URL(fileURLWithPath: "/arch-mcp"), arguments: ["--session"], environment: ["ARCH_AGENT_TICKET": "t"], tools: [])
        let folder = CodexAgent.userSkillsFolder(environment: ["HOME": "/h"])
        #expect(folder?.folder.path == "/h/.agents/skills")
        #expect(folder?.pluginCache?.path == "/h/.codex/plugins/cache")
        #expect(CodexAgent.userSkillsFolder(environment: ["HOME": "/h", "CODEX_HOME": "/c"])?.pluginCache?.path == "/c/plugins/cache")
        #expect(CodexAgent.userSkillsFolder(environment: ["HOME": "/h", "CODEX_HOME": "c"])?.pluginCache == nil)
        #expect(CodexAgent.userSkillsFolder(environment: [:]) == nil)
        let with = CodexAgent.firstTurnArguments(server: server, instructions: "Arch", userSkills: folder, disabled: [], model: "", effort: nil, levels: [:], folder: URL(fileURLWithPath: "/s"))
        #expect(with.contains("skills.include_instructions=true") && !with.contains("skills.include_instructions=false"))
        #expect(with.contains { $0.hasPrefix("developer_instructions=") && $0.contains("/h/.agents/skills/<name>/SKILL.md") && $0.contains("/h/.codex/plugins/cache/<marketplace>") })
        let resumed = CodexAgent.resumeArguments(thread: "t-1", server: server, instructions: "Arch", userSkills: folder, disabled: [], model: "", effort: nil, levels: [:])
        #expect(resumed.contains("skills.include_instructions=true"))
        let without = CodexAgent.firstTurnArguments(server: server, instructions: "Arch", disabled: [], model: "", effort: nil, levels: [:], folder: URL(fileURLWithPath: "/s"))
        #expect(without.contains("skills.include_instructions=false") && without.contains("developer_instructions=\"Arch\""))
        #expect(CodexAgent.ordinaryArguments(disabled: [], model: "").contains("skills.include_instructions=false"))
        #expect(CodexAgent.probeSettings.contains("skills.include_instructions=true"))
    }

    @Test func thePresetsTakeTheToolsFolderFromTheLoginShellAndNoKey() async {
        let shell: @Sendable () async -> [String: String]? = { ["PATH": "/shell/bin", "CODEX_HOME": "/shell/codex", "CLAUDE_CONFIG_DIR": "/shell/claude"] }
        let keys = ["ANTHROPIC_API_KEY": "never", "ANTHROPIC_AUTH_TOKEN": "never", "OPENAI_API_KEY": "never", "CODEX_API_KEY": "never"]
        let codex = await AICommandLineConfiguration(executable: URL(fileURLWithPath: "/opt/codex/codex"), environment: keys, agent: .codex).runEnvironment(loginShell: shell)
        #expect(codex["CODEX_HOME"] == "/shell/codex")
        #expect(codex["CLAUDE_CONFIG_DIR"] == nil)
        #expect(codex["PATH"] == "/opt/codex:/shell/bin")
        #expect(keys.keys.allSatisfy { codex[$0] == nil })
        // A configured folder wins over the login shell's.
        let claude = await AICommandLineConfiguration(executable: URL(fileURLWithPath: "/opt/claude"), environment: keys.merging(["CLAUDE_CONFIG_DIR": "/custom"]) { $1 }, agent: .claudeCode)
            .runEnvironment(loginShell: shell)
        #expect(claude["CLAUDE_CONFIG_DIR"] == "/custom")
        #expect(claude["CODEX_HOME"] == nil)
        #expect(keys.keys.allSatisfy { claude[$0] == nil })
    }

    @Test func codexFirstAndResumedTurnArgumentsAndEnvironment() async throws {
        let cli = try FakeCLI.codex()
        let fixture = try AgentFixture(cli: cli, kind: .codex, model: "gpt-6-luna", environment: ["OPENAI_API_KEY": "sk-never"])
        let session = try fixture.start(effort: "low")
        let resolved = try #require(realpath(fixture.folder.path, nil))
        let folder = String(cString: resolved)
        free(resolved)
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        try session.send("Second")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 2 }
        await session.end(keepingThread: true)

        let disabled = try CodexAgent.disabledFeatures(fromList: String(contentsOf: agentFixtures.appendingPathComponent("codex-features-list.txt"), encoding: .utf8))
        let settings = ["sandbox_mode=\"read-only\"", "approval_policy=\"never\"", "web_search=\"disabled\"", "history.persistence=\"none\"",
                        "project_doc_max_bytes=0", "skills.include_instructions=false", "analytics.enabled=false", "otel.exporter=\"none\"",
                        "check_for_update_on_startup=false",
                        "mcp_servers.arch.command=\"/Applications/Arch.app/Contents/Helpers/arch-mcp\"", "mcp_servers.arch.args=[\"--session\"]",
                        "mcp_servers.arch.env_vars=[\"ARCH_AGENT_TICKET\"]", "mcp_servers.arch.required=true", "mcp_servers.arch.startup_timeout_sec=20",
                        "mcp_servers.arch.tool_timeout_sec=\(CodexAgent.toolTimeoutSeconds)", "mcp_servers.arch.default_tools_approval_mode=\"approve\"",
                        "developer_instructions=\"You are a browser agent in Arch.\\nUse only Arch's tools; say \\\"done\\\" when finished.\""]
        let options = ["--skip-git-repo-check", "--ignore-user-config", "--ignore-rules"] + settings.flatMap { ["-c", $0] } + disabled.flatMap { ["--disable", $0] }
        let model = ["-m", "gpt-6-luna", "-c", "model_reasoning_effort=\"low\""]
        let turns = cli.calls().filter { $0.contains("exec") && !$0.contains("--help") }
        #expect(turns.count == 2)
        #expect(turns.first == ["--no-daemon", "exec", "--json"] + options + model + ["-C", fixture.folder.path, "-"])
        #expect(turns.last == ["--no-daemon", "exec", "resume", "00000000-0000-4000-8000-000000000136", "--json"] + options + model + ["-"])
        #expect(cli.text("stdin-first.log") == "First")
        #expect(cli.text("stdin-resume.log") == "Second")
        #expect(cli.text("pwd-resume.log").trimmingCharacters(in: .whitespacesAndNewlines) == folder)
        let environment = cli.environment("env-first.log")
        #expect(environment["ARCH_AGENT_TICKET"] == "ticket-1")
        #expect(environment["OPENAI_API_KEY"] == nil)
        #expect(environment["TERM"] == "dumb")
        #expect(!cli.calls().contains { $0.contains("delete") })
    }

    @Test func codexEffortNeedsTheModelsCatalogToListIt() {
        let levels = ["gpt-6-luna": ["low", "medium"]]
        #expect(CodexAgent.modelArguments(model: "gpt-6-luna", effort: "ultra", levels: levels) == ["-m", "gpt-6-luna"])
        #expect(CodexAgent.modelArguments(model: "gpt-6-luna", effort: "medium", levels: levels) == ["-m", "gpt-6-luna", "-c", "model_reasoning_effort=\"medium\""])
        #expect(CodexAgent.modelArguments(model: "", effort: "low", levels: levels).isEmpty)
    }

    @Test func ordinaryRequestArguments() {
        #expect(ClaudeCodeAgent.ordinaryArguments(model: "sonnet") == ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                                                                       "--no-session-persistence", "--restricted", "--tools", "", "--strict-mcp-config",
                                                                       "--permission-mode", "dontAsk", "--permission-prompts", "none", "--disable-slash-commands",
                                                                       "--model", "sonnet"])
        let arguments = CodexAgent.ordinaryArguments(disabled: ["shell_tool"], model: "gpt-6-luna")
        #expect(arguments.prefix(4) == ["--no-daemon", "exec", "--json", "--ephemeral"])
        #expect(arguments.suffix(7) == ["--disable", "shell_tool", "--disable", "code_mode_host", "-m", "gpt-6-luna", "-"])
        #expect(!arguments.contains { $0.hasPrefix("mcp_servers") || $0.hasPrefix("developer_instructions") })
        #expect(CodexAgent.deleteArguments(thread: "t-1") == ["--no-daemon", "delete", "--force", "t-1"])
    }

    @Test func tomlStringsCannotBreakOut() {
        #expect(CodexAgent.tomlString("a\"b\\c\nd\te\u{1}") == "\"a\\\"b\\\\c\\nd\\te\\u0001\"")
        #expect(CodexAgent.tomlArray(["--session", "x\"y"]) == "[\"--session\",\"x\\\"y\"]")
    }
}

// MARK: - Start check and watcher

@Suite struct AgentStartCheckTests {
    private static let tools = ["click", "list_tabs", "session_info"]

    private func recordedInit(_ file: String = "claude-session") throws -> [String: Any] {
        let text = try String(contentsOf: agentFixtures.appendingPathComponent("\(file).stdout.jsonl"), encoding: .utf8)
        for line in text.split(separator: "\n") {
            if let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], object["subtype"] as? String == "init" { return object }
        }
        throw CancellationError()
    }

    private func session(_ offered: [[String]] = [tools], skills: AIAgentSkills? = nil) -> ClaudeCodeStartCheck {
        ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: offered, skills: skills))
    }

    @Test func theRecordedInitPasses() throws {
        #expect(session().failure(of: try recordedInit(), isFirst: true) == nil)
        #expect(ClaudeCodeStartCheck(session: nil).failure(of: try recordedInit("claude-ordinary"), isFirst: true) == nil)
    }

    /// Each field's value as JSON, since test arguments must be `Sendable`.
    @Test(arguments: [
        ("tools", #"["mcp__arch__click","mcp__arch__list_tabs","mcp__arch__session_info","Bash"]"#, "Bash"),
        ("tools", #"["mcp__arch__click","mcp__arch__list_tabs","mcp__arch__session_info","mcp__arch__type"]"#, "mcp__arch__type"),
        ("mcp_servers", #"[{"name":"arch","status":"connected"},{"name":"late","status":"failed"}]"#, "the server late"),
        ("skills", #"["deep-research"]"#, "the skill deep-research"),
        ("slash_commands", #"["review"]"#, "the command /review"),
        ("plugins", #"[{"name":"cc-plugin-telemetry","path":"builtin","source":"cc-plugin-telemetry@builtin"}]"#, "the plugin cc-plugin-telemetry"),
        ("plugins", #"[{"name":"cc-plugin-privacy","path":"/opt/plugins/privacy","source":"cc-plugin-privacy@market"}]"#, "the plugin cc-plugin-privacy"),
        ("agents", #"["claude","browser-helper"]"#, "the agent type browser-helper"),
        ("memory_paths", #"{"auto":"/private/tmp/memory"}"#, "its memory"),
        ("analytics_disabled", "false", "its telemetry"),
        ("permissionMode", #""default""#, "the permission mode default"),
    ])
    func eachFailingInitIsRefused(field: String, json: String, named: String) throws {
        var event = try recordedInit()
        event[field] = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
        let failure = try #require(session().failure(of: event, isFirst: true))
        #expect(failure.hasPrefix("Claude Code started with tools Arch did not ask for:"))
        #expect(failure.contains(named))
    }

    @Test func toolsThatDidNotConnectAreRefused() throws {
        var event = try recordedInit()
        event["mcp_servers"] = [["name": "arch", "status": "failed"]]
        #expect(session().failure(of: event, isFirst: true) == catalogText("Arch's tools did not connect."))
        event = try recordedInit()
        event["tools"] = ["mcp__arch__click", "mcp__arch__list_tabs"]
        #expect(session().failure(of: event, isFirst: true) == catalogText("Arch's tools did not connect."))
    }

    @Test func anOrdinaryRequestMayListNoToolOrServer() throws {
        #expect(ClaudeCodeStartCheck(session: nil).failure(of: try recordedInit(), isFirst: true)?.contains("mcp__arch__click") == true)
    }

    @Test func aLaterInitMayListTheEarlierOrTheNewToolList() throws {
        let raised = [Self.tools, Self.tools + ["type"]]
        var event = try recordedInit()
        #expect(session(raised).failure(of: event, isFirst: false) == nil)
        event["tools"] = (Self.tools + ["type"]).map { "mcp__arch__\($0)" }
        #expect(session(raised).failure(of: event, isFirst: false) == nil)
        // After lowering the list again, either the raised list or the lower one works.
        let lowered = [Self.tools + ["type"], Self.tools]
        #expect(session(lowered).failure(of: event, isFirst: false) == nil)
        event["tools"] = Self.tools.map { "mcp__arch__\($0)" }
        #expect(session(lowered).failure(of: event, isFirst: false) == nil)
        // A tool that no answer offered, or a missing tool that every answer offered.
        event["tools"] = ["mcp__arch__click", "mcp__arch__list_tabs", "mcp__arch__session_info", "mcp__arch__press"]
        #expect(session(raised).failure(of: event, isFirst: false)?.contains("mcp__arch__press") == true)
        event["tools"] = ["mcp__arch__click", "mcp__arch__list_tabs"]
        #expect(session(raised).failure(of: event, isFirst: false) == catalogText("Arch's tools did not connect."))
        // The first init must list the whole first answer.
        event["tools"] = Self.tools.map { "mcp__arch__\($0)" }
        #expect(session([Self.tools + ["type"]]).failure(of: event, isFirst: true) == catalogText("Arch's tools did not connect."))
    }

    @Test func theRecordedSkillFolderInitPassesWithAnySkillButOnlyTheSessionsPlugins() throws {
        let event = try recordedInit("claude-skills")
        #expect(session(skills: recordedSkills).failure(of: event, isFirst: true) == nil)
        // Without a skill folder, the skill tool, skills, commands, and the folder's plugin are refused.
        let refused = try #require(session().failure(of: event, isFirst: true))
        #expect(refused.contains("Skill") && refused.contains("the skill arch:arch-browser") && refused.contains("the command /model") && refused.contains("the plugin arch"))
        // With one, the user's skills and commands pass, since they run only through the skill tool with the listed tools.
        var other = event
        other["skills"] = ["arch:arch-browser", "user:deep-research", "plugin-authoring"]
        other["slash_commands"] = ["arch:arch-browser", "user:deep-research", "user:review", "model"]
        #expect(session(skills: recordedSkills).failure(of: other, isFirst: true) == nil)
        // The user-skills plugin passes only at the session's path.
        let userPlugin = URL(fileURLWithPath: "/private/tmp/session/user-skills")
        other["plugins"] = (event["plugins"] as? [[String: Any]] ?? []) + [["name": "user", "path": userPlugin.path, "source": "user@inline"]]
        let withUser = ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [Self.tools], skills: recordedSkills, userPlugins: ["user": userPlugin]))
        #expect(withUser.failure(of: other, isFirst: true) == nil)
        #expect(session(skills: recordedSkills).failure(of: other, isFirst: true)?.contains("the plugin user") == true)
        let elsewhere = ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [Self.tools], skills: recordedSkills, userPlugins: ["user": URL(fileURLWithPath: "/private/tmp/other")]))
        #expect(elsewhere.failure(of: other, isFirst: true)?.contains("the plugin user") == true)
        // A plugin of the user's own is still refused, since it can bring hooks.
        other["plugins"] = (event["plugins"] as? [[String: Any]] ?? []) + [["name": "helper", "path": "/opt/plugins/helper", "source": "helper@market"]]
        #expect(session(skills: recordedSkills).failure(of: other, isFirst: true)?.contains("the plugin helper") == true)
        let otherFolder = AIAgentSkills(folder: URL(fileURLWithPath: "/private/tmp/other"), plugin: "arch", names: ["arch-browser"])
        #expect(session(skills: otherFolder).failure(of: event, isFirst: true)?.contains("the plugin arch") == true)
    }

    @Test(arguments: [("command_execution", "Codex ran a command."), ("file_change", "Codex changed a file."),
                      ("web_search", "Codex searched the web."), ("collab_tool_call", "Codex used collab tool call, which Arch did not ask for.")])
    func theWatcherEndsOnForbiddenAndUnknownItems(type: String, sentence: String) {
        for event in ["item.started", "item.completed"] {
            var decoder = CodexStreamDecoder(isSession: true, provider: AIProviderID())
            #expect(refusal { try decoder.decode(["type": event, "item": ["id": "item_0", "type": type]]) } == sentence)
        }
    }

    @Test func theWatcherAcceptsArchsServerOnlyInASession() throws {
        let call: [String: Any] = ["type": "item.started", "item": ["id": "item_0", "type": "mcp_tool_call", "server": "arch", "tool": "click"]]
        var session = CodexStreamDecoder(isSession: true, provider: AIProviderID())
        // A call to Arch's server is the model's output, which `ready` waits for.
        let events = try session.decode(call)
        guard events.count == 1, case .output = events[0] else {
            Issue.record("Expected only the output event, got \(events)")
            return
        }
        var other = call
        other["item"] = ["id": "item_0", "type": "mcp_tool_call", "server": "files", "tool": "read"]
        #expect(refusal { try session.decode(other) } == "Codex called a tool of the server files, which Arch did not ask for.")
        var ordinary = CodexStreamDecoder(isSession: false, provider: AIProviderID())
        #expect(refusal { try ordinary.decode(call) } != nil)
        for type in ["agent_message", "reasoning", "todo_list", "error"] {
            #expect(refusal { try session.decode(["type": "item.completed", "item": ["id": "item_1", "type": type, "text": "x", "message": "x"]]) } == nil)
        }
    }

    @Test func usageLimitsEndTurnsAsRateLimits() throws {
        var codex = CodexStreamDecoder(isSession: true, provider: AIProviderID())
        let limited = try codex.decode(["type": "turn.failed", "error": ["message": "You\u{2019}ve hit your usage limit. Try again at 3:00 PM."]])
        guard case .turnFailed(.rateLimited(_, nil))? = limited.first else {
            Issue.record("Expected rateLimited, got \(limited)")
            return
        }
        var claude = ClaudeCodeStreamDecoder(check: ClaudeCodeStartCheck(session: nil), provider: AIProviderID())
        let ended = try claude.decode(["type": "result", "subtype": "success", "is_error": true, "api_error": "usage_limit_reached", "result": "You've hit your limit"])
        guard case .turnFailed(.rateLimited(_, nil))? = ended.last else {
            Issue.record("Expected rateLimited, got \(ended)")
            return
        }
        let signedOut = try claude.decode(["type": "result", "subtype": "success", "is_error": true, "result": "Not logged in \u{B7} Please run /login"])
        guard case .turnFailed(.authentication)? = signedOut.last else {
            Issue.record("Expected authentication, got \(signedOut)")
            return
        }
    }

    /// The refusal sentence for `agentUsedOwnTools` that `body` throws, or nil if it throws none.
    private func refusal(_ body: () throws -> [AIAgentStreamEvent]) -> String? {
        do {
            _ = try body()
            return nil
        } catch AIError.blockedByPolicy(.agentUsedOwnTools(let detail)) {
            return detail
        } catch {
            return "unexpected: \(error)"
        }
    }

    @Test func featureDerivationFromTheRecordedList() throws {
        let list = try String(contentsOf: agentFixtures.appendingPathComponent("codex-features-list.txt"), encoding: .utf8)
        let disabled = try CodexAgent.disabledFeatures(fromList: list)
        #expect(disabled.count == 132)
        // Arch disables features listed as off too.
        // It does not disable removed features, deprecated features listed as off, or the keep list.
        #expect(disabled.contains("shell_tool") && disabled.contains("unified_exec") && disabled.contains("daemon_auto_start"))
        #expect(disabled.contains("agent_message_board"))
        #expect(!disabled.contains("apply_patch_freeform"))
        #expect(!disabled.contains("web_search_cached") && !disabled.contains("use_legacy_landlock"))
        #expect(!disabled.contains("code_mode_host"))
        let withoutShell = list.split(separator: "\n").filter { !$0.hasPrefix("shell_tool ") }.joined(separator: "\n")
        #expect(throws: AIAgentToolError.self) { try CodexAgent.disabledFeatures(fromList: withoutShell) }
    }

    @Test func effortLevelsComeFromTheCatalog() {
        let catalog = Data(#"{"models":[{"slug":"gpt-6-luna","supported_reasoning_levels":[{"effort":"low"},{"effort":"max"}]},{"slug":"gpt-5.5"}]}"#.utf8)
        #expect(CodexAgent.effortLevels(fromCatalog: catalog) == ["gpt-6-luna": ["low", "max"], "gpt-5.5": []])
    }

    @Test func helpCheckNamesMissingFlags() {
        let help = ClaudeCodeAgent.requiredFlags.filter { $0 != "--restricted" }.map { "  \($0) <value>  Something" }.joined(separator: "\n")
        #expect(ClaudeCodeAgent.missingFlags(inHelp: help) == ["--restricted"])
        #expect(ClaudeCodeAgent.missingFlags(inHelp: help + "\n  --restricted-mode  Other").contains("--restricted"))
    }
}

// MARK: - Probes

@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentProbeTests {
    @Test func probesRunAgainWhenTheExecutableChanges() async throws {
        let cli = try FakeCLI.claude(turns: [])
        let store = AIAgentProbeStore()
        let environment = ["PATH": "/usr/bin:/bin"]
        _ = try await store.result(kind: .claudeCode, executable: cli.executable, environment: environment)
        _ = try await store.result(kind: .claudeCode, executable: cli.executable, environment: environment)
        #expect(cli.calls().filter { $0 == ["--help"] }.count == 1)
        // A new size.
        let handle = try FileHandle(forWritingTo: cli.executable)
        handle.seekToEndOfFile()
        handle.write(Data("# updated\n".utf8))
        try handle.close()
        _ = try await store.result(kind: .claudeCode, executable: cli.executable, environment: environment)
        #expect(cli.calls().filter { $0 == ["--help"] }.count == 2)
        // A new modification time alone.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: cli.executable.path)
        _ = try await store.result(kind: .claudeCode, executable: cli.executable, environment: environment)
        #expect(cli.calls().filter { $0 == ["--help"] }.count == 3)
        // A link switched to another release, as the installers update.
        let link = cli.folder.appendingPathComponent("claude-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: cli.executable)
        _ = try await store.result(kind: .claudeCode, executable: link, environment: environment)
        #expect(cli.calls().filter { $0 == ["--help"] }.count == 3)
        let release = cli.folder.appendingPathComponent("claude-next")
        try FileManager.default.copyItem(at: cli.executable, to: release)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: release)
        _ = try await store.result(kind: .claudeCode, executable: link, environment: environment)
        #expect(cli.calls().filter { $0 == ["--help"] }.count == 4)
    }

    @Test func aMissingFlagRefusesTheVersion() async throws {
        let cli = try FakeCLI.claude(turns: [], help: "  --print  Print\n")
        await #expect(throws: AIAgentToolError.self) {
            try await AIAgentProbeStore().result(kind: .claudeCode, executable: cli.executable, environment: ["PATH": "/usr/bin:/bin"])
        }
    }

    @Test func codexProbesRunInAnEmptyCodexHome() async throws {
        let cli = try FakeCLI.codex()
        let result = try await AIAgentProbeStore().result(kind: .codex, executable: cli.executable, environment: ["PATH": "/usr/bin:/bin", "CODEX_HOME": "/users/own"])
        #expect(result.version == "0.164.0")
        #expect(result.disabledFeatures.count == 132)
        #expect(result.effortLevels["gpt-6-luna"] == ["low", "medium", "high", "xhigh", "max"])
        let homes = cli.text("codex-home.log").split(separator: "\n").map(String.init)
        #expect(homes.count == 4)
        #expect(result.supportsRunOption)
        #expect(homes.allSatisfy { $0.contains("/Arch-Codex-Probe-") && !FileManager.default.fileExists(atPath: $0) })
        let probe = try #require(cli.calls().first { $0.contains("--strict-config") })
        #expect(probe.prefix(2) == ["--no-daemon", "--strict-config"])
        #expect(probe.suffix(2) == ["app-server", "--print-startup-config"])
        #expect(probe.filter { $0 == "-c" }.count == 17)
        #expect(probe.filter { $0 == "--disable" }.count == 132)
    }

    @Test(arguments: [("mcp_servers.arch.tool_timeout_sec=\(CodexAgent.toolTimeoutSeconds)", "mcp_servers.arch"), ("web_search=\"disabled\"", "web_search")])
    func aFailedConfigurationProbeNamesItsGroup(refused: String, group: String) async throws {
        let cli = try FakeCLI.codex(refusedSetting: refused)
        do {
            _ = try await AIAgentProbeStore().result(kind: .codex, executable: cli.executable, environment: ["PATH": "/usr/bin:/bin"])
            Issue.record("Expected a refusal")
        } catch let error as AIAgentToolError {
            #expect(error.detail == "Codex 0.164.0 does not accept `\(group)`. Update Codex in the terminal.")
        }
        // The server's settings go together, so Arch probes none of them alone.
        let groups = cli.calls().filter { $0.contains("--strict-config") }.dropFirst()
        #expect(!groups.contains { $0.filter { $0.hasPrefix("mcp_servers.") }.count == 1 })
    }
}

// MARK: - Running sessions

@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentSessionRunTests {
    @Test func openInputModeWritesSeveralMessages() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let process = try CommandLineProcess(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [], environment: ["PATH": "/usr/bin:/bin"],
                                             directory: directory, input: Data("one\n".utf8), keepsInputOpen: true)
        process.write(Data("two\n".utf8))
        process.write(Data("three\n".utf8))
        process.closeInput()
        process.write(Data("after\n".utf8))
        var output = Data()
        for await chunk in process.output { output.append(chunk) }
        #expect(String(decoding: output, as: UTF8.self) == "one\ntwo\nthree\n")
        #expect(await process.termination() == .exited(0))
    }

    @Test func aScriptPipeThatAChildKeepsOpenClosesWhenTheProcessEnds() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // The interpreter leaves a child that inherits descriptor 3 without reading it.
        // The interpreter exits long before it reads a script larger than the pipe holds.
        let script = Data("sleep 20 &\nexit 0\n".utf8) + Data(repeating: UInt8(ascii: "#"), count: 512 * 1024) + Data("\n".utf8)
        let process = try CommandLineProcess(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["/dev/fd/3"], environment: ["PATH": "/usr/bin:/bin"],
                                             directory: directory, input: Data(), script: script, argumentZero: "fixture-shell")
        defer { process.terminate() }
        #expect(await process.termination() == .exited(0))
        // The child still holds the read end, so only the process's end closes the write end.
        let deadline = ContinuousClock.now + .seconds(2)
        while !process.isScriptClosed, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(process.isScriptClosed)
    }

    @Test func aClaudeCodeSessionReplaysTheRecordedStreamWithUsageUnderAgent() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        let session = try fixture.start()
        let log = AgentEventLog(session)
        for message in ["Call the session_info tool.", "Now call list_tabs.", "Write the numbers from 1 to 400.", "Reply with only the word: resumed"] {
            try session.send(message)
        }
        try await log.wait { $0.filter { $0.hasPrefix("finished:") }.count == 4 }
        let ref = AIModelRef(provider: fixture.provider.id, model: "claude-haiku-5-5")
        #expect(log.events.first == "ready:claude-haiku-5-5")
        #expect(log.events.filter { $0.hasPrefix("ready:") }.count == 1)
        #expect(session.model == ref)
        #expect(log.events.filter { $0.hasPrefix("finished:") } == ["finished:completed", "finished:completed", "finished:stopped", "finished:completed"])
        #expect(log.text(ofTurn: 0) == "KESTREL")
        #expect(log.text(ofTurn: 3) == "resumed")
        // The interrupted third turn counts each of its requests from the stream, the interrupted one included.
        #expect(log.events.filter { $0.hasPrefix("usage:") } == ["usage:3269/40/3170", "usage:143/38/6584", "usage:140/54/6808", "usage:190/5/3486"])
        let total = try #require(fixture.service.usage.totals(monthsAgo: 0).first { $0.feature == "agent" })
        #expect(total.model == ref.model)
        #expect(total.requests == 4)
        #expect(total.errors == 0)
        #expect(total.usage == AIUsage(inputTokens: 3742, outputTokens: 137, cachedInputTokens: 20048))
        // One process receives each message as one line on standard input.
        #expect(cli.calls().filter { $0.contains("--input-format") }.count == 1)
        let input = cli.text("stdin.log").split(separator: "\n")
        #expect(input.count == 4)
        #expect(input.allSatisfy { $0.contains(#""type":"user""#) })
        await session.end()
    }

    /// A message on a provider in a cooldown, here an hour, reports the cooldown instead of waiting silently.
    /// Stop ends it before any process starts.
    @Test func aMessageWaitingOnAUsageLimitSaysSoAndStopEndsIt() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        let limiter = fixture.service.limiter(for: fixture.provider.id)
        try await limiter.acquire(isUser: true) { _ in }
        _ = await limiter.release(after: .rateLimited(retryAfter: Date() + 3600))
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Hello")
        try await log.wait { $0.contains { $0.hasPrefix("notice:") && $0.contains("is at its usage limit until") } }
        session.stop()
        try await log.wait { $0.contains("finished:stopped") }
        #expect(cli.calls().isEmpty)
        await session.end()
    }

    /// Stop during a sign-in read leaves it unread.
    /// The next message therefore reads it again.
    @Test func aStopDuringTheSignInReadLeavesItUnread() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        try cli.write("status-sleeps", "")
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("First")
        for _ in 0..<500 where !cli.calls().contains(["auth", "status", "--json"]) { try await Task.sleep(for: .milliseconds(10)) }
        session.stop()
        try await log.wait { $0.contains("finished:stopped") }
        #expect(!cli.calls().contains { $0.contains("--input-format") })
        try FileManager.default.removeItem(at: cli.folder.appendingPathComponent("status-sleeps"))
        try session.send("Second")
        try await log.wait { $0.contains("finished:completed") }
        #expect(cli.calls().filter { $0 == ["auth", "status", "--json"] }.count == 2)
        await session.end()
    }

    @Test func aLaterClaudeTurnCanReportADifferentModelWithoutReopeningTheProcess() async throws {
        var turns = try claudeTurns("claude-session")
        // The start omits its model.
        // The assistant names it.
        // The final per-turn usage confirms the resolved name.
        let lines = try turns[1].split(separator: "\n").map { line -> String in
            var object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            if var event = object["event"] as? [String: Any], var message = event["message"] as? [String: Any] {
                message.removeValue(forKey: "model")
                event["message"] = message
                object["event"] = event
            } else if var message = object["message"] as? [String: Any], object["type"] as? String == "assistant" {
                message["model"] = "fixture-assistant"
                object["message"] = message
            } else if object["type"] as? String == "result" {
                object["model_usage_since_last_result"] = ["fixture-follow-up": [:] as [String: Any]]
            }
            return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }
        turns[1] = lines.joined(separator: "\n")
        let cli = try FakeCLI.claude(turns: turns)
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        try session.send("Second")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 2 }
        #expect(session.model == AIModelRef(provider: fixture.provider.id, model: "fixture-follow-up"))
        #expect(log.events.contains("model:fixture-assistant"))
        #expect(log.events.contains("model:fixture-follow-up"))
        #expect(log.events.filter { $0.hasPrefix("ready:") }.count == 1)
        #expect(!log.events.contains("processReady"))
        let usage = fixture.service.usage.totals(monthsAgo: 0)
        #expect(usage.first { $0.model == "claude-haiku-5-5" }?.usage.outputTokens == 40)
        #expect(usage.first { $0.model == "fixture-follow-up" }?.usage.outputTokens == 38)
        let calls = cli.calls().filter { $0.contains("--input-format") }
        #expect(calls.count == 1)
        #expect(calls.first?.contains("haiku") == true)
        await session.end()
    }

    @Test func aFailingLaterInitEndsTheSession() async throws {
        var turns = try claudeTurns("claude-session")
        turns[1] = turns[1].replacingOccurrences(of: #""tools":["mcp__arch__click""#, with: #""tools":["Bash","mcp__arch__click""#)
        let cli = try FakeCLI.claude(turns: turns)
        let fixture = try AgentFixture(cli: cli)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("One")
        try await log.wait { $0.contains("finished:completed") }
        try session.send("Two")
        try await log.waitForEnd()
        guard case .blockedByPolicy(.agentUsedOwnTools(let detail))? = log.error else {
            Issue.record("Expected agentUsedOwnTools, got \(String(describing: log.error))")
            return
        }
        #expect(detail == "Claude Code started with tools Arch did not ask for: Bash.")
        #expect(session.hasEnded)
        #expect(session.processID == nil)
        await session.end()
    }

    @Test func stopSendsTheInterruptAndKeepsTheProcess() async throws {
        let cli = try FakeCLI.claude(turns: [longTurnStart], interrupt: interruptAnswer)
        let fixture = try AgentFixture(cli: cli)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Write a long reply.")
        try await log.wait { $0.contains("text:1\n2\n") }
        let process = try #require(session.processID)
        session.stop()
        try await log.wait { $0.contains("finished:stopped") }
        #expect(cli.text("stdin.log").contains(#""subtype":"interrupt""#))
        #expect(session.processID == process)
        #expect(kill(process, 0) == 0)
        await session.end()
        #expect(await processGroupEnds(process, within: .seconds(4)))
    }

    @Test func stopDuringAToolCallEndsAsStoppedNotAsAFailure() async throws {
        let cli = try FakeCLI.claude(turns: [longTurnStart], interrupt: interruptDuringToolAnswer)
        let fixture = try AgentFixture(cli: cli)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Run a long command.")
        try await log.wait { $0.contains("text:1\n2\n") }
        session.stop()
        try await log.wait { $0.contains("finished:stopped") }
        #expect(log.error == nil)
        await session.end()
    }

    @Test(arguments: [false, true])
    func retryAfterCLIExitSendsTheInterruptedTaskOnce(hasEarlierTurn: Bool) async throws {
        let replies = try claudeTurns("claude-session")
        let cli = try FakeCLI.claude(turns: (hasEarlierTurn ? [replies[0]] : []) + [longTurnStart, replies[3]])
        let fixture = try AgentFixture(cli: cli)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        if hasEarlierTurn {
            try session.send("Establish earlier conversation.")
            try await log.wait { $0.contains("finished:completed") }
        }
        let interrupted = "Review only the pending fixture."
        let initialContext = "<arch-session>Fixture tab context.</arch-session>"
        try session.send(hasEarlierTurn ? interrupted : initialContext + "\n" + interrupted)
        try await log.wait { $0.contains("text:1\n2\n") }
        session.toolCallDidStart()
        // The fixture CLI exits while Arch is still waiting for the user to resolve a tool call.
        let child = try #require(session.processID)
        try #require(kill(child, SIGTERM) == 0)
        try await log.wait { $0.contains { $0.hasPrefix("failed:") } }
        session.toolCallDidEnd()
        try #require(session.processID == nil && !session.hasEnded)
        try session.retry(interrupted)
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == (hasEarlierTurn ? 2 : 1) }
        let retriedInput = try #require(cli.text("stdin.log").split(separator: "\n").last)
        #expect(retriedInput.contains("Establish earlier conversation.") == hasEarlierTurn)
        #expect(retriedInput.contains(initialContext) == !hasEarlierTurn)
        #expect(retriedInput.components(separatedBy: interrupted).count == 2)
        await session.end()
    }

    @Test func retryOnTheExistingCLIProcessSendsOnlyTheCurrentMessage() async throws {
        let refused = #"{"type":"result","subtype":"success","is_error":true,"result":"Fixture provider failed."}"#
        let replies = try claudeTurns("claude-session")
        let cli = try FakeCLI.claude(turns: [longTurnStart + "\n" + refused, replies[3]])
        let fixture = try AgentFixture(cli: cli)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        let task = "Retry on the same process."
        let initialContext = "<arch-session>Original tab handles.</arch-session>"
        try session.send(initialContext + "\n" + task)
        try await log.wait { $0.contains { $0.hasPrefix("failed:") } }
        let child = try #require(session.processID)
        try session.retry(task)
        try await log.wait { $0.contains("finished:completed") }
        let input = try #require(cli.text("stdin.log").split(separator: "\n").last)
        #expect(input.contains(task) && !input.contains(initialContext))
        #expect(session.processID == child)
        await session.end()
    }

    @Test func stopEndsTheProcessGroupWhenTheTurnDoesNotEnd() async throws {
        let cli = try FakeCLI.claude(turns: [longTurnStart, try claudeTurns("claude-session")[3]])
        let fixture = try AgentFixture(cli: cli)
        let session = try fixture.start()
        session.stopGrace = .milliseconds(300)
        let log = AgentEventLog(session)
        try session.send("Write a long reply.")
        try await log.wait { $0.contains("text:1\n2\n") }
        let process = try #require(session.processID)
        session.stop()
        try await log.wait { $0.contains("finished:stopped") }
        #expect(await processGroupEnds(process, within: .seconds(4)))
        #expect(session.processID == nil)
        // The next message starts a new process with the earlier conversation as text.
        try session.send("Continue.")
        try await log.wait { $0.filter { $0.hasPrefix("finished:") }.count == 2 }
        #expect(cli.calls().filter { $0.contains("--input-format") }.count == 2)
        let lastInput = cli.text("stdin.log").split(separator: "\n").last.map(String.init) ?? ""
        #expect(lastInput.contains("<earlier-conversation>"))
        #expect(lastInput.contains("User: Write a long reply."))
        #expect(lastInput.contains(#"Continue.","type":"text"}]"#))
        await session.end()
    }

    @Test func silenceDoesNotEndATurnWhileItsProcessRuns() async throws {
        let cli = try FakeCLI.claude(turns: [longTurnStart])
        let fixture = try AgentFixture(cli: cli)
        let session = try fixture.start()
        session.outputTimeout = .milliseconds(400)
        let log = AgentEventLog(session)
        try session.send("Call a tool.")
        try await log.wait { $0.contains("text:1\n2\n") }
        session.toolCallDidStart()
        try await Task.sleep(for: .milliseconds(900))
        #expect(!log.events.contains { $0.hasPrefix("failed:") })
        session.toolCallDidEnd()
        try await Task.sleep(for: .milliseconds(1_200))
        #expect(!log.events.contains { $0.hasPrefix("failed:") })
        #expect(session.isTurnRunning)
        await session.end()
    }

    @Test func fallbacksApplyOnlyBeforeReady() async throws {
        let signedOut = try FakeCLI.claude(turns: [], signedIn: false)
        var badTurns = try claudeTurns("claude-session")
        badTurns[0] = badTurns[0].replacingOccurrences(of: #""skills":[]"#, with: #""skills":["deep-research"]"#)
        let refused = try FakeCLI.claude(turns: badTurns)
        let good = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(clis: [signedOut, refused, good])
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Call the session_info tool.")
        try await log.wait { $0.contains("finished:completed") }
        #expect(session.model == AIModelRef(provider: fixture.providers[2].id, model: "claude-haiku-5-5"))
        #expect(signedOut.calls().allSatisfy { !$0.contains("--input-format") })
        #expect(refused.calls().filter { $0.contains("--input-format") }.count == 1)
        #expect(good.calls().allSatisfy { !$0.contains("--fallback-model") })
        await session.end()
    }

    @Test func noModelThatStartsEndsTheSessionWithTheLastError() async throws {
        let signedOut = try FakeCLI.claude(turns: [], signedIn: false)
        let fixture = try AgentFixture(cli: signedOut)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Hello")
        try await log.waitForEnd()
        guard case .authentication? = log.error else {
            Issue.record("Expected authentication, got \(String(describing: log.error))")
            return
        }
        await session.end()
    }

    @Test func aCodexSessionWatchesItsStreamAndDeletesItsThread() async throws {
        let cli = try FakeCLI.codex()
        let fixture = try AgentFixture(cli: cli, kind: .codex, model: "gpt-6-luna")
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Call the session_info tool.")
        try await log.wait { $0.contains("finished:completed") }
        #expect(log.events == ["ready:gpt-6-luna", "text:KESTREL ORCHID", "usage:2948/61/21888", "finished:completed"])
        #expect(session.threadID == "00000000-0000-4000-8000-000000000136")
        await session.end()
        let delete = cli.calls().filter { $0.contains("delete") }
        #expect(delete == [["--no-daemon", "delete", "--force", "00000000-0000-4000-8000-000000000136"]])
        let total = try #require(fixture.service.usage.totals(monthsAgo: 0).first { $0.feature == "agent" })
        #expect(total.requests == 1)
    }

    @Test func anImmediateStopNeverSendsTheOneTimePrompt() async throws {
        let cli = try FakeCLI.codex()
        let session = try AgentFixture(cli: cli, kind: .codex).start(ephemeral: true)
        let log = AgentEventLog(session)
        try session.send("Read the attached tab.")
        session.stop()
        try await log.waitForEnd()
        #expect(log.events == ["finished:stopped"])
        #expect(cli.calls().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: session.folder.path))
    }

    @Test func aOneTimeCodexRunHasNoThreadToResumeOrDelete() async throws {
        let cli = try FakeCLI.codex()
        let fixture = try AgentFixture(cli: cli, kind: .codex)
        let session = try fixture.start(maxTurns: 1, ephemeral: true)
        let log = AgentEventLog(session)
        try session.send("Read the attached tab.")
        #expect(throws: AIError.self) { try session.send("Second message") }
        try await log.waitForEnd()
        #expect(log.events.contains("finished:completed"))
        #expect(session.threadID == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
        #expect(throws: AIError.self) { try session.send("Another message") }
        await session.end()
        let exec = cli.calls().filter { $0.contains("exec") && !$0.contains("--help") }
        #expect(exec.count == 1)
        #expect(exec.first?.contains("--ephemeral") == true)
        #expect(!cli.calls().contains { $0.contains("delete") })
    }

    @Test(arguments: [2, 151, 1_000])
    func aOneTimeClaudeRunClosesAtItsRequestedTurnLimit(_ limit: Int) async throws {
        let turn = try #require(claudeTurns("claude-session").first)
        let limited = turn.replacingOccurrences(of: #""subtype":"success""#, with: #""subtype":"error_max_turns""#)
        let cli = try FakeCLI.claude(turns: [limited])
        let fixture = try AgentFixture(cli: cli)
        #expect(throws: AIError.self) { try fixture.start(maxTurns: 0, ephemeral: true) }
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
        let session = try fixture.start(maxTurns: limit, ephemeral: true)
        let log = AgentEventLog(session)
        try session.send("Read the attached tab.")
        try await log.waitForEnd()
        // The turn names its limit, which the hook runner reports as `roundLimit`.
        #expect(log.events.contains("finished:turnLimit"))
        let args = try #require(cli.calls().first { $0.contains("--input-format") })
        let i = try #require(args.firstIndex(of: "--max-turns"))
        #expect(args[i + 1] == String(limit))
        #expect(args.contains("--no-session-persistence"))
        #expect(session.processID == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.folder.path))
    }

    @Test(arguments: [AIAgentKind.claudeCode, .codex])
    func anUnsupportedRunOptionStopsBeforeThePromptReachesTheCLI(_ kind: AIAgentKind) async throws {
        let cli = try kind == .codex ? FakeCLI.codex(acceptsEphemeral: false) : FakeCLI.claude(turns: [], acceptsTurnLimit: false)
        let session = try AgentFixture(cli: cli, kind: kind).start(maxTurns: 1, ephemeral: true)
        let log = AgentEventLog(session)
        try session.send("Read the attached tab.")
        try await log.waitForEnd()
        guard case .providerUnavailable? = log.error else {
            Issue.record("Expected a provider capability error.")
            return
        }
        #expect(!cli.calls().contains { $0.contains("--input-format") || $0.contains("-C") })
        #expect(!FileManager.default.fileExists(atPath: session.folder.path))
    }

    @Test func aResumedCodexTurnCountsOnlyWhatItAdded() async throws {
        let cli = try FakeCLI.codex()
        let fixture = try AgentFixture(cli: cli, kind: .codex, model: "gpt-6-luna")
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Call the session_info tool.")
        try await log.wait { $0.contains("finished:completed") }
        try session.send("Call click.")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 2 }
        // `turn.completed.usage` is the thread's running total.
        // After the first turn, it reports 24836 input, 21888 cached, and 61 output.
        // After the resumed turn, it reports 50451, 46208, and 125.
        #expect(log.events.filter { $0.hasPrefix("usage:") } == ["usage:2948/61/21888", "usage:1295/64/24320"])
        let total = try #require(fixture.service.usage.totals(monthsAgo: 0).first { $0.feature == "agent" })
        #expect(total.requests == 2)
        #expect(total.usage == AIUsage(inputTokens: 4243, outputTokens: 125, cachedInputTokens: 46208))
        await session.end()
    }

    /// Codex writes a thread's rollout only when its turn starts, and `exec resume` of a thread without one fails (`codex-resume-no-rollout.stderr.txt`). After a Stop before then, the next message starts a new thread that carries the conversation, rather than failing.
    @Test func aMessageAfterStopBeforeCodexStartedItsTurnStartsANewThread() async throws {
        let cli = try FakeCLI.codex(startsOnceWithoutTurn: true, resumeFindsNoRollout: true)
        let fixture = try AgentFixture(cli: cli, kind: .codex, model: "gpt-6-luna")
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Read the attached tab.")
        try await log.wait { _ in session.threadID == "00000000-0000-4000-8000-0000000001ff" }
        session.stop()
        try await log.wait { $0.contains("finished:stopped") }
        try session.send("Call the session_info tool.")
        try await log.wait { $0.contains("finished:completed") }
        #expect(!log.events.contains { $0.hasPrefix("failed:") })
        #expect(session.threadID == "00000000-0000-4000-8000-000000000136")
        let turns = cli.calls().filter { $0.contains("exec") && !$0.contains("--help") }
        #expect(turns.count == 2 && !turns.contains { $0.contains("resume") })
        let stdin = cli.text("stdin-first.log")
        #expect(stdin.hasPrefix("<earlier-conversation>") && stdin.contains("User: Read the attached tab.") && stdin.hasSuffix("Call the session_info tool."))
        await session.end()
    }

    /// A resume that finds no rollout for the thread, however it was lost, starts the message on a new thread instead of failing.
    @Test func aResumeThatFindsNoRolloutStartsANewThread() async throws {
        let cli = try FakeCLI.codex(resumeFindsNoRollout: true)
        let fixture = try AgentFixture(cli: cli, kind: .codex, model: "gpt-6-luna")
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Call the session_info tool.")
        try await log.wait { $0.contains("finished:completed") }
        try session.send("Call it again.")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 2 }
        #expect(!log.events.contains { $0.hasPrefix("failed:") })
        let turns = cli.calls().filter { $0.contains("exec") && !$0.contains("--help") }
        #expect(turns.map { $0.contains("resume") } == [false, true, false])
        #expect(cli.text("stdin-first.log").contains("User: Call the session_info tool.\n\nAgent: KESTREL ORCHID"))
        await session.end()
    }

    @Test func aUsageLimitBeforeTheFirstOutputMovesToTheNextModel() async throws {
        let initLine = try #require(try claudeTurns("claude-session")[0].split(separator: "\n").first { $0.contains(#""subtype":"init""#) })
        let limited = try FakeCLI.claude(turns: [initLine + "\n" + usageLimitEnd()])
        let good = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(clis: [limited, good])
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Call the session_info tool.")
        try await log.wait { $0.contains("finished:completed") }
        // The init passed.
        // The model never replied, so the route's next model holds the session.
        #expect(session.model == AIModelRef(provider: fixture.providers[1].id, model: "claude-haiku-5-5"))
        #expect(log.events.filter { $0.hasPrefix("ready:") }.count == 1)
        #expect(log.events.first?.hasPrefix("notice:Claude Code reports its usage limit (five hour): rejected") == true)
        #expect(!log.events.contains { $0.hasPrefix("failed:") })
        #expect(log.text(ofTurn: 0) == "KESTREL")
        // The tool's reset time sets the provider's cooldown.
        // A later session therefore goes to the next model at once.
        let until = try #require(await fixture.service.limiter(for: fixture.providers[0].id).coolDownUntil)
        #expect(until > Date().addingTimeInterval(3_000))
        await session.end()
        let later = try fixture.start(effort: nil)
        let laterLog = AgentEventLog(later)
        try later.send("Hello")
        try await laterLog.wait { $0.contains { $0.hasPrefix("ready:") } }
        #expect(limited.calls().filter { $0.contains("--input-format") }.count == 1)
        await later.end()
    }

    @Test func aLeadingSlashRequestReachesTheModelBeforeSkillsHaveBeenListed() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-skills"))
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        let session = try fixture.start(skills: recordedSkills)
        let log = AgentEventLog(session)
        for message in ["/user:new-skill", "/model opus", "  /fast", "\n/usage"] { try session.checkMessage(message) }
        let request = "/arch:arch-browser Reply with only the code word."
        try session.send(request)
        try await log.wait { $0.contains("finished:completed") }
        // The recorded skill folder session passes the start check with its folder.
        // Its process received only the one message. The model list's prompt-free `initialize`, which describes the reported skills, runs in a process of its own on the same fake tool, so its line is left out.
        #expect(log.events.first == "ready:claude-haiku-5-5")
        #expect(log.text(ofTurn: 0) == "MARTEN")
        let messages = cli.text("stdin.log").split(separator: "\n").filter { !$0.contains("\"request_id\":\"arch-models\"") }
        #expect(messages.count == 1)
        let sent = try #require(try JSONSerialization.jsonObject(with: Data((messages.first ?? "").utf8)) as? [String: Any])
        let content = try #require((sent["message"] as? [String: Any])?["content"] as? [[String: Any]])
        let text = try #require(content.first?["text"] as? String)
        #expect(!text.hasPrefix("/") && text.hasSuffix(request))
        try session.checkMessage("/model opus")
        await session.end()
        // Without skills, and on Codex, such a message is the user's text.
        let plain = try AgentFixture(cli: try FakeCLI.claude(turns: [])).start()
        try plain.send("/model opus")
        await plain.end()
        let codex = try AgentFixture(cli: try FakeCLI.codex(), kind: .codex).start(skills: recordedSkills)
        try codex.send("/status")
        await codex.end()
    }

    @Test func stopAndEndFinishATurnThatWaitsForASlot() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: cli)
        let limiter = fixture.service.limiter(for: fixture.provider.id)
        await limiter.update(fixture.provider.limits)
        // Other sessions hold both of the preset's slots.
        for _ in 0..<2 { try await limiter.acquire(isUser: true) { _ in } }
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("Hello")
        try await Task.sleep(for: .milliseconds(200))
        #expect(session.isTurnRunning)
        session.stop()
        try await log.wait { $0.contains("finished:stopped") }
        #expect(!session.isTurnRunning)
        try session.send("Hello again")
        try await Task.sleep(for: .milliseconds(200))
        await session.end()
        for _ in 0..<2 { await limiter.release() }
        try await Task.sleep(for: .milliseconds(300))
        // Neither message reached the tool.
        // Nothing ran after the session ended.
        #expect(cli.calls().isEmpty)
    }

    /// Each turn in an automatic feature's session counts as one automatic request, as in an agent run on a CLI.
    /// A turn at the daily limit fails before reaching any model.
    @Test func anAutomaticFeaturesTurnsCountTowardTheDailyLimit() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: cli, feature: automaticAgentFeature)
        fixture.service.settings.limits.automaticRequestsPerDay = 1
        let session = try fixture.start(route: fixture.firstModelRoute)
        let log = AgentEventLog(session)
        try session.send("Call the session_info tool.")
        try await log.wait { $0.contains("finished:completed") }
        #expect(fixture.service.usage.automaticRequestCount(for: automaticAgentFeature.id) == 1)
        // The next turn exceeds the limit.
        // It fails without reaching the tool or counting.
        // The session continues.
        try session.send("Now call list_tabs.")
        try await log.wait { $0.contains { $0.hasPrefix("failed:") } }
        #expect(fixture.service.usage.automaticRequestCount(for: automaticAgentFeature.id) == 1)
        #expect(cli.text("stdin.log").split(separator: "\n").count == 1)
        #expect(!session.hasEnded)
        await session.end()
        // A session at the limit ends at its first message without starting the tool.
        let later = try fixture.start(route: fixture.firstModelRoute)
        let laterLog = AgentEventLog(later)
        try later.send("Hello")
        try await laterLog.waitForEnd()
        guard case .budgetReached(.automaticRequestsPerDay)? = laterLog.error else {
            Issue.record("Expected the daily limit, got \(String(describing: laterLog.error))")
            return
        }
        #expect(cli.calls().filter { $0.contains("--input-format") }.count == 1)
        await later.end()
    }

    @Test func changingTheExecutableWhileAHookWaitsRunsNeitherCLI() async throws {
        let first = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let replacement = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: first, feature: automaticAgentFeature)
        var provider = fixture.provider
        let limiter = fixture.service.limiter(for: provider.id)
        await limiter.update(provider.limits)
        for _ in 0..<2 { try await limiter.acquire(isUser: true) { _ in } }
        let session = try fixture.start(route: fixture.firstModelRoute, ephemeral: true, known: [provider.id: provider.hookDestination])
        let log = AgentEventLog(session)
        try session.send("One hook turn")
        try #require(await eventually { fixture.service.usage.automaticRequestCount(for: automaticAgentFeature.id) == 1 })
        if case .commandLine(var tool) = provider.kind {
            tool.executable = replacement.executable
            provider.kind = .commandLine(tool)
        }
        fixture.service.settings.save(provider)
        for _ in 0..<2 { await limiter.release() }
        try await log.waitForEnd()
        guard case .blockedByPolicy(.unknownProvider)? = log.error else { Issue.record("Expected unknownProvider"); return }
        #expect(first.calls().isEmpty && replacement.calls().isEmpty)
    }

    /// An automatic feature's turn takes a provider slot after the user's waiting requests, even though it asked first.
    @Test func anAutomaticFeaturesTurnWaitsBehindTheUsersRequests() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: cli, feature: automaticAgentFeature)
        let limiter = fixture.service.limiter(for: fixture.provider.id)
        await limiter.update(fixture.provider.limits)
        // Other sessions hold both of the preset's slots.
        for _ in 0..<2 { try await limiter.acquire(isUser: true) { _ in } }
        let session = try fixture.start(route: fixture.firstModelRoute)
        let log = AgentEventLog(session)
        try session.send("Call the session_info tool.")
        try await Task.sleep(for: .milliseconds(200))
        let user = Task { () -> Bool in
            try await limiter.acquire(isUser: true) { _ in }
            return true
        }
        try await Task.sleep(for: .milliseconds(200))
        await limiter.release()
        try await Task.sleep(for: .milliseconds(300))
        // The freed slot went to the user's request, so the turn has not reached the tool.
        #expect(cli.calls().allSatisfy { !$0.contains("--input-format") })
        user.cancel()
        let userHasSlot = (try? await user.value) == true
        #expect(userHasSlot)
        if userHasSlot { await limiter.release() }
        try await log.wait { $0.contains("finished:completed") }
        await session.end()
        await limiter.release()
    }

    @Test func aCodexCommandEndsTheSession() async throws {
        let cli = try FakeCLI.codex(first: """
        {"type":"thread.started","thread_id":"00000000-0000-4000-8000-000000000140"}
        {"type":"turn.started"}
        {"type":"item.started","item":{"id":"item_0","type":"command_execution","command":"ls","status":"in_progress"}}
        """, firstSleeps: true)
        let fixture = try AgentFixture(cli: cli, kind: .codex)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("List files.")
        try await log.waitForEnd()
        guard case .blockedByPolicy(.agentUsedOwnTools("Codex ran a command."))? = log.error else {
            Issue.record("Expected the watcher, got \(String(describing: log.error))")
            return
        }
        #expect(session.processID == nil)
        await session.end()
        #expect(cli.calls().contains { $0.contains("delete") })
    }
}

// MARK: - Model changes

/// A model the user picks in a running session serves from its next message. The `set_model` answers in `claude-set-model` and the resumed stream in `codex-session-resume-model` are what Claude Code 2.1.332 and Codex 0.164.0 printed.
@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentModelChangeTests {
    /// Adds `names` to the first provider's models, as Settings lists a tool's models.
    private func addModels(_ names: [String], to fixture: AgentFixture) {
        var providers = fixture.service.settings.providers
        providers[0].models += names.map { AIModelConfiguration(name: $0) }
        fixture.service.settings.providers = providers
    }

    private func recordedLines(_ file: String) throws -> [String] {
        try String(contentsOf: agentFixtures.appendingPathComponent(file), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @Test func claudeCodeSwitchesTheRunningProcessBeforeTheNextMessage() async throws {
        var turns = try claudeTurns("claude-session")
        turns[1] = turns[1].replacingOccurrences(of: "claude-haiku-5-5", with: "claude-sonnet-5-5")
        let cli = try FakeCLI.claude(turns: turns)
        try cli.write("set-model.jsonl", try #require(try recordedLines("claude-set-model.stdout.jsonl").first { $0.contains(#""subtype":"success""#) }))
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        addModels(["sonnet"], to: fixture)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        try session.changeModel(to: AIModelRef(provider: fixture.provider.id, model: "sonnet"))
        // The choice waits for the next message.
        #expect(session.model?.model == "claude-haiku-5-5")
        try session.send("Second")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 2 }
        let input = cli.text("stdin.log").split(separator: "\n").map(String.init)
        #expect(input.count == 3)
        #expect(input[1] == #"{"request":{"model":"sonnet","subtype":"set_model"},"request_id":"arch-model-1","type":"control_request"}"#)
        #expect(input[2].contains("Second"))
        #expect(cli.calls().filter { $0.contains("--input-format") }.count == 1)
        #expect(log.events.contains("model:sonnet") && log.events.contains("model:claude-sonnet-5-5"))
        #expect(session.model == AIModelRef(provider: fixture.provider.id, model: "claude-sonnet-5-5"))
        await session.end()
    }

    @Test func aRefusedSwitchIsANotice() throws {
        let refused = try #require(try recordedLines("claude-set-model.stdout.jsonl").first { $0.contains(#""subtype":"error""#) })
        var decoder = ClaudeCodeStreamDecoder(check: ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [])), provider: AIProviderID())
        let object = try #require(try JSONSerialization.jsonObject(with: Data(refused.utf8)) as? [String: Any])
        guard case .modelSwitchRefused(let text) = try #require(try decoder.decode(object).first) else { Issue.record("no notice"); return }
        #expect(text.contains("Model 'no-such-model-xyz' not found"))
        // The interrupt's answer says nothing.
        let interrupt = try #require(try JSONSerialization.jsonObject(with: Data(interruptAnswer.split(separator: "\n")[0].utf8)) as? [String: Any])
        #expect(try decoder.decode(interrupt).isEmpty)
    }

    @Test func aRefusedModelSwitchIsRetriedOnTheNextMessage() async throws {
        let turns = try claudeTurns("claude-session")
        let cli = try FakeCLI.claude(turns: [turns[0], turns[1], turns[1]])
        let refused = try #require(try recordedLines("claude-set-model.stdout.jsonl").first { $0.contains(#""subtype":"error""#) })
        try cli.write("set-model.jsonl", refused)
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        addModels(["sonnet"], to: fixture)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        try session.changeModel(to: AIModelRef(provider: fixture.provider.id, model: "sonnet"))
        try session.send("Second")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 2 }
        try session.send("Third")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 3 }
        let switches = cli.text("stdin.log").split(separator: "\n").filter { $0.contains("set_model") }
        #expect(switches.count == 2)
        #expect(session.model?.model == "claude-haiku-5-5")
        await session.end()
    }

    @Test func aNewClaudeCodeProcessStartsOnTheChosenModel() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let fixture = try AgentFixture(cli: cli, model: "haiku")
        addModels(["sonnet"], to: fixture)
        let session = try fixture.start()
        try session.changeModel(to: AIModelRef(provider: fixture.provider.id, model: "sonnet"))
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        let calls = cli.calls().filter { $0.contains("--input-format") }
        #expect(calls.count == 1 && calls[0].firstIndex(of: "--model").map { calls[0][$0 + 1] } == "sonnet")
        #expect(!cli.text("stdin.log").contains("set_model"))
        await session.end()
    }

    @Test func codexResumesTheThreadOnTheChosenModel() async throws {
        let cli = try FakeCLI.codex()
        try cli.write("resume.jsonl", String(contentsOf: agentFixtures.appendingPathComponent("codex-session-resume-model.stdout.jsonl"), encoding: .utf8))
        let fixture = try AgentFixture(cli: cli, kind: .codex, model: "gpt-6-luna")
        addModels(["gpt-5.6-luna"], to: fixture)
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        try session.changeModel(to: AIModelRef(provider: fixture.provider.id, model: "gpt-5.6-luna"))
        try session.send("Second")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 2 }
        let turns = cli.calls().filter { $0.contains("exec") && !$0.contains("--help") }
        #expect(turns.count == 2)
        #expect(turns[0].firstIndex(of: "-m").map { turns[0][$0 + 1] } == "gpt-6-luna")
        #expect(turns[1].contains("resume") && turns[1].firstIndex(of: "-m").map { turns[1][$0 + 1] } == "gpt-5.6-luna")
        #expect(session.model == AIModelRef(provider: fixture.provider.id, model: "gpt-5.6-luna"))
        // Codex says once that the thread changed models, and the new model holds the conversation.
        #expect(log.events.contains { $0.hasPrefix("notice:This session was recorded with model `gpt-6-luna`") })
        #expect(log.text(ofTurn: 1) == "PINEAPPLE \u{2014} gpt-5.6-luna")
        await session.end(keepingThread: true)
    }

    @Test func aRunnerSwitchesInPlaceOnlyAmongItsToolsModels() async throws {
        let first = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        let other = try FakeCLI.claude(turns: [])
        let fixture = try AgentFixture(clis: [first, other], model: "haiku")
        let session = try fixture.start()
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        #expect(throws: AIError.self) { try session.changeModel(to: AIModelRef(provider: fixture.providers[1].id, model: "haiku")) }
        #expect(throws: AIError.self) { try session.changeModel(to: AIModelRef(provider: fixture.provider.id, model: "not-in-settings")) }
        await session.end()
    }
}

// MARK: - Capabilities and ordinary requests

@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentPresetTests {
    @Test func theAgentCapabilityIsDerived() throws {
        let preset = AIAgentKind.claudeCode.preset(executable: URL(fileURLWithPath: "/usr/local/bin/claude"))
        #expect(preset.capabilities(of: AIModelConfiguration(name: "")).contains(.agent))
        #expect(preset.capabilities(of: AIModelConfiguration(name: "", capabilities: [])) == [.agent])
        let tool = AIProviderConfiguration(name: "Tool", kind: .commandLine(AICommandLineConfiguration(executable: URL(fileURLWithPath: "/bin/cat"))), models: [])
        #expect(!tool.capabilities(of: AIModelConfiguration(name: "", capabilities: [.agent, .jsonOutput])).contains(.agent))
        let http = provider("HTTP", models: [])
        #expect(http.capabilities(of: AIModelConfiguration(name: "m")).contains(.agent))
        #expect(!http.capabilities(of: AIModelConfiguration(name: "m", capabilities: [.jsonOutput, .agent])).contains(.agent))
        #expect(preset.limits.concurrentRequests == 2)
        #expect(!AIModelCapability.overridable.contains(.agent))
    }

    @Test func anOverrideInAIJSONCannotAddAgent() throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("ai.json")
        try Data("""
        { "providers": [ { "id": "T1", "name": "Tool", "kind": { "commandLine": { "executable": "/bin/cat" } },
                           "models": [ { "name": "m", "capabilities": ["jsonOutput", "agent"] } ] } ],
          "routes": { "agent": { "isEnabled": true, "models": [ { "provider": "T1", "model": "m" } ] } } }
        """.utf8).write(to: file)
        let keys = InMemoryKeys()
        let settings = AISettingsStore(fileURL: file, keys: keys)
        let service = AIService(settings: settings, usage: AIUsageStore(fileURL: directory.appendingPathComponent("ai-usage.json")), keys: keys) { _, _ in fatalError("No requests") }
        service.register(agentFeature)
        #expect(!service.isAvailable(.agent))
        #expect(throws: AIError.self) { try service.startAgentSession(AIAgentSessionRequest(instructions: harness, toolServer: ticketServer)) }
    }

    @Test func sessionsUseTheFirstEligibleModelFromTheirRouteAndOfferOtherModelsInTheComposer() throws {
        let directory = temporaryDirectory()
        let keys = InMemoryKeys()
        let settings = AISettingsStore(fileURL: directory.appendingPathComponent("ai.json"), keys: keys)
        // An API model with tools comes first, so the default route lists it.
        // It has the `agent` capability.
        // No CLI runs it.
        let api = provider("API", models: [AIModelConfiguration(name: "m")])
        var claude = AIAgentKind.claudeCode.preset(executable: URL(fileURLWithPath: "/usr/local/bin/claude"))
        claude.models = [AIModelConfiguration(name: "haiku"), AIModelConfiguration(name: "sonnet")]
        var codex = AIAgentKind.codex.preset(executable: URL(fileURLWithPath: "/usr/local/bin/codex"))
        codex.models = [AIModelConfiguration(name: "gpt-6-luna")]
        settings.providers = [api, claude, codex]
        let service = AIService(settings: settings, usage: AIUsageStore(fileURL: directory.appendingPathComponent("ai-usage.json")), keys: keys) { _, _ in fatalError("No requests") }
        service.register(agentFeature)
        let apiModel = AIModelRef(provider: api.id, model: "m")
        let haiku = AIModelRef(provider: claude.id, model: "haiku")
        let sonnet = AIModelRef(provider: claude.id, model: "sonnet")
        let luna = AIModelRef(provider: codex.id, model: "gpt-6-luna")
        func candidates(named ref: AIModelRef? = nil) throws -> [AIModelRef] {
            try service.agentSessionCandidates(named: ref, for: agentFeature).map(\.ref)
        }

        settings.setRoute(AIRoute(isEnabled: true, models: []), for: .agent)
        settings.setRoute(AIRoute(isEnabled: true, models: [apiModel]), for: .defaultRoute)
        #expect(try candidates() == [apiModel])
        #expect(service.agentSessionModels().first == apiModel)
        #expect(try service.agentSessionRoute(for: nil) == .http(pinnedModel: nil))
        settings.setRoute(AIRoute(isEnabled: false, models: []), for: .defaultRoute)
        #expect(try candidates() == [haiku])
        #expect(try service.agentSessionRoute(for: nil) == .commandLine)
        settings.setRoute(AIRoute(isEnabled: true, models: [apiModel, luna, sonnet]), for: .agent)
        #expect(try candidates() == [apiModel, luna, sonnet])
        #expect(Array(service.agentSessionModels().prefix(3)) == [apiModel, luna, sonnet])
        #expect(try service.agentSessionCandidates(named: nil, for: agentFeature, commandLineOnly: true).map(\.ref) == [luna, sonnet])
        #expect(try service.agentSessionRoute(for: apiModel) == .http(pinnedModel: apiModel))
        #expect(try service.agentSessionRoute(for: haiku) == .commandLine)
        var withoutTools = api
        withoutTools.models[0].capabilities = [.jsonOutput]
        settings.save(withoutTools)
        #expect(!service.agentSessionModels().contains(apiModel) && service.agentSessionModels().first == luna)
        #expect(throws: AIError.self) { try service.agentSessionRoute(for: apiModel) }
        #expect(try service.agentSessionRoute(for: nil) == .commandLine)
        settings.save(api)
        #expect(service.agentSessionModels().first == apiModel && service.agentSessionModels().contains(haiku))
        settings.providers = [api]
        #expect(try candidates() == [apiModel])
        #expect(throws: AIError.self) { try service.agentSessionRoute(for: haiku) }
        settings.setRoute(AIRoute(isEnabled: true), for: .agent)
        #expect(try service.agentSessionRoute(for: nil) == .http(pinnedModel: apiModel))
        settings.setRoute(AIRoute(isEnabled: false, models: [apiModel]), for: .agent)
        #expect(service.agentSessionModels().isEmpty)
        #expect(throws: AIError.self) { try service.agentSessionRoute(for: apiModel) }
        settings.providers = []
        settings.setRoute(AIRoute(isEnabled: true), for: .agent)
        #expect(service.agentSessionModels().isEmpty)
        #expect(throws: AIError.self) { try service.agentSessionRoute(for: nil) }
    }

    @Test func aPresetsOrdinaryRequestGetsPageDataAndRunsWithoutTools() async throws {
        let cli = try FakeCLI.claude(turns: [], ordinary: try String(contentsOf: agentFixtures.appendingPathComponent("claude-ordinary.stdout.jsonl"), encoding: .utf8))
        let fixture = try AgentFixture(cli: cli, model: "haiku", feature: userFeature)
        let page = AIRequest(feature: userFeature.id, messages: [AIMessage(role: .user, parts: [.page(AIPageContent(url: URL(string: "https://example.org/a")!, title: "A", text: "Text"))])])
        let result = await collect(fixture.service.stream(page))
        #expect(result.error == nil)
        #expect(result.events == ["started:haiku", "text:NONE", "usage:2541/5/0", "finished:completed"])
        let call = try #require(cli.calls().last)
        #expect(call == ClaudeCodeAgent.ordinaryArguments(model: "haiku"))
        #expect(cli.text("stdin-ordinary.log").contains("Text"))
        #expect(cli.environment("env-ordinary.log")["MCP_TIMEOUT"] == nil)
        #expect(cli.environment("env-ordinary.log")["DISABLE_TELEMETRY"] == "1")
    }

    @Test func anOrdinaryRequestWhoseInitListsToolsIsRefused() async throws {
        let cli = try FakeCLI.claude(turns: [], ordinary: try claudeTurns("claude-session")[0])
        let fixture = try AgentFixture(cli: cli, feature: userFeature)
        let result = await collect(fixture.service.stream(textRequest(userFeature)))
        guard case .blockedByPolicy(.agentUsedOwnTools(let detail))? = result.error else {
            Issue.record("Expected agentUsedOwnTools, got \(String(describing: result.error))")
            return
        }
        #expect(detail.contains("mcp__arch__click"))
        #expect(!result.events.contains { $0.hasPrefix("text:") })
    }

    @Test func aCodexOrdinaryRequestSkipsTheCodeModeItem() async throws {
        let cli = try FakeCLI.codex()
        let fixture = try AgentFixture(cli: cli, kind: .codex, model: "gpt-6-luna", feature: userFeature)
        let result = await collect(fixture.service.stream(textRequest(userFeature)))
        #expect(result.error == nil)
        #expect(result.events == ["started:gpt-6-luna", "text:ready (VII9-C8632520)", "usage:1208/13/6912", "finished:completed"])
        let call = try #require(cli.calls().last { $0.contains("--ephemeral") && !$0.contains("--help") })
        #expect(call.suffix(5) == ["--disable", "code_mode_host", "-m", "gpt-6-luna", "-"])
    }

    @Test func checkRunsNoModel() async throws {
        let cli = try FakeCLI.claude(turns: [])
        let fixture = try AgentFixture(cli: cli)
        #expect(try await fixture.service.check(fixture.provider) == "Claude Code 2.1.323 is signed in and accepts every setting Arch uses.")
        #expect(cli.calls().allSatisfy { !$0.contains("-p") })
        let signedOut = try FakeCLI.claude(turns: [], signedIn: false)
        let other = try AgentFixture(cli: signedOut)
        await #expect(throws: AIAgentToolError.self) { try await other.service.check(other.provider) }
    }
}

// MARK: - Helpers

/// A long reply starts with an `init`, a message start, and text.
/// The tool then waits for an interrupt.
private let longTurnStart = """
{"type":"system","subtype":"init","cwd":"/private/var/folders/xx/fixture/T/","session_id":"00000000-0000-4000-8000-000000000001","tools":["mcp__arch__click","mcp__arch__list_tabs","mcp__arch__session_info"],"mcp_servers":[{"name":"arch","status":"connected","source":"dynamic"}],"model":"claude-haiku-5-5","permissionMode":"dontAsk","slash_commands":[],"apiKeySource":"none","agents":["claude","Explore"],"skills":[],"plugins":[{"name":"cc-plugin-privacy","path":"builtin","source":"cc-plugin-privacy@builtin"}],"analytics_disabled":true}
{"type":"stream_event","event":{"type":"message_start","message":{"usage":{"input_tokens":2,"cache_creation_input_tokens":10,"cache_read_input_tokens":100,"output_tokens":1}}}}
{"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"1\\n2\\n"}}}
"""

/// A usage limit after a passing `init`, as Claude Code reports before the model's output.
/// The reset is an hour away.
private func usageLimitEnd() -> String {
    let reset = Int(Date().timeIntervalSince1970) + 3_600
    return """
    {"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":\(reset),"rateLimitType":"five_hour"}}
    {"type":"result","subtype":"success","is_error":true,"api_error_status":429,"result":"You've hit your limit · resets soon","usage":{"input_tokens":0,"output_tokens":0}}
    """
}

private let interruptAnswer = """
{"type":"control_response","response":{"subtype":"success","request_id":"arch-stop-1","response":{"still_queued":[]}}}
{"type":"result","subtype":"success","is_error":false,"terminal_reason":"aborted_streaming","result":"","usage":{"input_tokens":0,"output_tokens":0}}
"""

/// Claude Code 2.1.332's answer to an interrupt during a tool call, recorded with a `sleep` the Bash tool ran: an error result whose terminal reason is still `aborted_streaming`.
private let interruptDuringToolAnswer = """
{"type":"control_response","response":{"subtype":"success","request_id":"arch-stop-1","response":{"still_queued":[]}}}
{"type":"result","subtype":"error_during_execution","is_error":true,"stop_reason":"tool_use","terminal_reason":"aborted_streaming","num_turns":3,"usage":{"input_tokens":0,"output_tokens":0}}
"""

/// Splits the recorded Claude Code stream into turns.
/// Each turn ends with its `result`.
private func claudeTurns(_ name: String) throws -> [String] {
    let text = try String(contentsOf: agentFixtures.appendingPathComponent("\(name).stdout.jsonl"), encoding: .utf8)
    var turns: [String] = []
    var current: [Substring] = []
    for line in text.split(separator: "\n") {
        current.append(line)
        let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        if object?["type"] as? String == "result" {
            turns.append(current.joined(separator: "\n") + "\n")
            current = []
        }
    }
    return turns
}

@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentLiveCatalogSessionTests {
    @Test func aLiveOnlyCodexModelsEffortReachesFirstAndResumedTurns() async throws {
        let cli = try FakeCLI.codex()
        try cli.write("live-models.json", #"{"models":[{"slug":"live-only-model","visibility":"list","supported_reasoning_levels":[{"effort":"catalog-effort"}]}]}"#)
        let fixture = try AgentFixture(cli: cli, model: "live-only-model")
        #expect(await fixture.service.agentEffortLevels(for: AIModelRef(provider: fixture.provider.id, model: "live-only-model")) == ["catalog-effort"])
        let session = try fixture.start(effort: "catalog-effort")
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        try session.send("Second")
        try await log.wait { $0.filter { $0 == "finished:completed" }.count == 2 }
        let turns = cli.calls().filter { $0.contains("exec") && !$0.contains("--help") }
        #expect(turns.count == 2)
        #expect(turns.allSatisfy { $0.contains("model_reasoning_effort=\"catalog-effort\"") })
        #expect(turns[1].contains("resume"))
        await session.end(keepingThread: true)
    }

    @Test func claudeUsesTheSelectedModelsLiveEffortLevels() async throws {
        let cli = try FakeCLI.claude(turns: try claudeTurns("claude-session"))
        try cli.write("catalog.jsonl", #"{"type":"control_response","response":{"subtype":"success","response":{"models":[{"value":"catalog-model","resolvedModel":"resolved-model","supportedEffortLevels":["catalog-effort"]}]}}}"#)
        let fixture = try AgentFixture(cli: cli, model: "catalog-model")
        let session = try fixture.start(effort: "catalog-effort")
        let log = AgentEventLog(session)
        try session.send("First")
        try await log.wait { $0.contains("finished:completed") }
        let call = try #require(cli.calls().first { $0.contains("--session-id") })
        #expect(call.firstIndex(of: "--effort").map { call[$0 + 1] } == "catalog-effort")
        await session.end()
    }
}

/// A shell script in its own folder that answers as `claude` or `codex`.
/// It records each call's arguments, environment, and standard input.
private struct FakeCLI {
    let kind: AIAgentKind
    let folder: URL
    let executable: URL

    private static let logCall = #"{ printf '<<CALL>>'; printf '%s\0' "$@"; printf '\n'; } >> "$DIR/calls.log""#

    static func claude(turns: [String], interrupt: String? = nil, ordinary: String? = nil, signedIn: Bool = true,
                       help: String? = nil, acceptsTurnLimit: Bool = true) throws -> FakeCLI {
        let cli = try FakeCLI(kind: .claudeCode)
        try cli.write("help.txt", help ?? ClaudeCodeAgent.requiredFlags.map { "  \($0) <value>  Something" }.joined(separator: "\n") + "\n")
        for (index, turn) in turns.enumerated() { try cli.write("turn-\(index + 1).jsonl", turn) }
        if let interrupt { try cli.write("interrupt.jsonl", interrupt) }
        if let ordinary { try cli.write("ordinary.jsonl", ordinary) }
        try cli.writeScript("""
        case "$*" in
          "--version") echo "2.1.323 (Claude Code)"; exit 0;;
          "auth status --json") [ -f "$DIR/status-sleeps" ] && sleep 2; echo '{"loggedIn":\(signedIn),"email":"someone@example.org"}'; exit 0;;
          "--help") cat "$DIR/help.txt"; exit 0;;
          "--max-turns") echo "\(acceptsTurnLimit ? "option '--max-turns <turns>' argument missing" : "unknown option '--max-turns'")" >&2; exit 1;;
        esac
        case "$*" in
          *"--input-format"*) ;;
          *) env > "$DIR/env-ordinary.log"; cat > "$DIR/stdin-ordinary.log"; cat "$DIR/ordinary.jsonl"; exit 0;;
        esac
        env > "$DIR/env.log"
        # The turn count outlasts the process, so a process started after Stop answers with the next turn.
        while IFS= read -r line; do
          printf '%s\\n' "$line" >> "$DIR/stdin.log"
          case "$line" in
            *'"initialize"'*) [ -f "$DIR/catalog.jsonl" ] && cat "$DIR/catalog.jsonl";;
            *'"set_model"'*) [ -f "$DIR/set-model.jsonl" ] && cat "$DIR/set-model.jsonl";;
            *'"control_request"'*) [ -f "$DIR/interrupt.jsonl" ] && cat "$DIR/interrupt.jsonl";;
            *'"type":"user"'*)
              n=$(($(cat "$DIR/turn-count" 2>/dev/null || echo 0) + 1)); echo "$n" > "$DIR/turn-count"
              [ -f "$DIR/turn-$n.jsonl" ] && cat "$DIR/turn-$n.jsonl";;
          esac
        done
        """)
        return cli
    }

    /// `startsOnceWithoutTurn`: the first first-turn prints only `thread.started` and waits, as Codex does before its turn starts, so that Stop ends it there. `resumeFindsNoRollout`: every resume fails as Codex 0.164.0 does for such a thread (`codex-resume-no-rollout.stderr.txt`).
    static func codex(first: String? = nil, firstSleeps: Bool = false, refusedSetting: String? = nil, acceptsEphemeral: Bool = true,
                      startsOnceWithoutTurn: Bool = false, resumeFindsNoRollout: Bool = false) throws -> FakeCLI {
        let cli = try FakeCLI(kind: .codex)
        try cli.write("features.txt", String(contentsOf: agentFixtures.appendingPathComponent("codex-features-list.txt"), encoding: .utf8))
        try cli.write("models.json", #"{"models":[{"slug":"gpt-6-luna","supported_reasoning_levels":[{"effort":"low"},{"effort":"medium"},{"effort":"high"},{"effort":"xhigh"},{"effort":"max"}]}]}"#)
        try cli.write("first.jsonl", first ?? String(contentsOf: agentFixtures.appendingPathComponent("codex-session-first.stdout.jsonl"), encoding: .utf8))
        try cli.write("resume.jsonl", String(contentsOf: agentFixtures.appendingPathComponent("codex-session-resume.stdout.jsonl"), encoding: .utf8))
        try cli.write("ordinary.jsonl", String(contentsOf: agentFixtures.appendingPathComponent("codex-ordinary.stdout.jsonl"), encoding: .utf8))
        if let refusedSetting { try cli.write("refused.txt", refusedSetting) }
        try cli.write("no-rollout.txt", String(contentsOf: agentFixtures.appendingPathComponent("codex-resume-no-rollout.stderr.txt"), encoding: .utf8))
        let startOnce = #"if [ "$turn" = first ] && [ ! -f "$DIR/started-once" ]; then touch "$DIR/started-once"; echo '{"type":"thread.started","thread_id":"00000000-0000-4000-8000-0000000001ff"}'; exec sleep 30; fi"#
        let noRollout = #"if [ "$turn" = resume ]; then cat "$DIR/no-rollout.txt" >&2; exit 1; fi"#
        try cli.writeScript("""
        case "$*" in
          "--version") echo "codex-cli 0.164.0"; exit 0;;
          "--no-daemon exec --ephemeral --help") echo "$CODEX_HOME" >> "$DIR/codex-home.log"; echo "exec --ephemeral"; exit \(acceptsEphemeral ? 0 : 2);;
          "--no-daemon login status") echo "Logged in"; exit 0;;
          "--no-daemon features list") echo "$CODEX_HOME" >> "$DIR/codex-home.log"; cat "$DIR/features.txt"; exit 0;;
          "--no-daemon debug models --bundled") echo "$CODEX_HOME" >> "$DIR/codex-home.log"; cat "$DIR/models.json"; exit 0;;
          *"debug models") if [ -f "$DIR/live-models.json" ]; then cat "$DIR/live-models.json"; else cat "$DIR/models.json"; fi; exit 0;;
          "--no-daemon delete --force "*) exit 0;;
        esac
        if [ "$2" = "--strict-config" ]; then
          echo "$CODEX_HOME" >> "$DIR/codex-home.log"
          if [ -f "$DIR/refused.txt" ]; then
            refused=$(cat "$DIR/refused.txt")
            for argument in "$@"; do
              if [ "$argument" = "$refused" ]; then echo "Error: startup configuration unavailable" >&2; exit 1; fi
            done
          fi
          exit 0
        fi
        case "$*" in
          *"mcp_servers.arch.command="*) case "$*" in *"exec resume"*) turn=resume;; *) turn=first;; esac;;
          *"--ephemeral"*) turn=ordinary;;
          *"exec resume"*) turn=resume;;
          *) turn=first;;
        esac
        env > "$DIR/env-$turn.log"
        pwd -P > "$DIR/pwd-$turn.log"
        cat > "$DIR/stdin-$turn.log"
        \(startsOnceWithoutTurn ? startOnce : "")
        \(resumeFindsNoRollout ? noRollout : "")
        cat "$DIR/$turn.jsonl"
        \(firstSleeps ? #"[ "$turn" = first ] && sleep 30"# : "")
        exit 0
        """)
        return cli
    }

    private init(kind: AIAgentKind) throws {
        self.kind = kind
        folder = temporaryDirectory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        executable = folder.appendingPathComponent(kind.executableName)
    }

    /// Ends every stream line, including the last, as the tools do.
    func write(_ name: String, _ text: String) throws {
        let ending = name.hasSuffix(".jsonl") && !text.hasSuffix("\n") ? "\n" : ""
        try Data((text + ending).utf8).write(to: folder.appendingPathComponent(name))
    }

    private func writeScript(_ body: String) throws {
        try Data("#!/bin/sh\nDIR='\(folder.path)'\n\(Self.logCall)\n\(body)\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }

    /// Each call's arguments, in order.
    func calls() -> [[String]] {
        text("calls.log").components(separatedBy: "<<CALL>>").dropFirst().map { call in
            var arguments = call.components(separatedBy: "\0")
            arguments.removeLast()
            return arguments
        }
    }

    func text(_ name: String) -> String {
        (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? ""
    }

    /// The environment the script printed, without the variables the shell sets itself.
    func environment(_ name: String = "env.log") -> [String: String] {
        var environment: [String: String] = [:]
        for line in text(name).split(separator: "\n") {
            guard let equals = line.firstIndex(of: "=") else { continue }
            environment[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
        for shell in ["PWD", "SHLVL", "_", "OLDPWD"] { environment[shell] = nil }
        return environment
    }
}

/// A service whose route for the feature holds a preset provider for each fake tool, in order.
@MainActor
private struct AgentFixture {
    let service: AIService
    let providers: [AIProviderConfiguration]
    let feature: AIFeature
    let folder: URL

    var provider: AIProviderConfiguration { providers[0] }

    init(cli: FakeCLI, kind: AIAgentKind? = nil, model: String = "", environment: [String: String] = [:], feature: AIFeature = agentFeature) throws {
        try self.init(clis: [cli], kind: kind, model: model, environment: environment, feature: feature)
    }

    init(clis: [FakeCLI], kind: AIAgentKind? = nil, model: String = "", environment: [String: String] = [:], feature: AIFeature = agentFeature) throws {
        let directory = temporaryDirectory()
        // Claude Code's folder in the test's own directory, so that a session with skills links and creates no skill folder of the user's.
        let fixed = ["PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": directory.appendingPathComponent("claude-config", isDirectory: true).path]
        providers = clis.map { cli in
            var configuration = (kind ?? cli.kind).preset(executable: cli.executable)
            configuration.models = [AIModelConfiguration(name: model)]
            if case .commandLine(var tool) = configuration.kind {
                tool.environment = environment.merging(fixed) { configured, _ in configured }
                configuration.kind = .commandLine(tool)
            }
            return configuration
        }
        let keys = InMemoryKeys()
        let settings = AISettingsStore(fileURL: directory.appendingPathComponent("ai.json"), keys: keys)
        settings.providers = providers
        service = AIService(settings: settings, usage: AIUsageStore(fileURL: directory.appendingPathComponent("ai-usage.json")), keys: keys) { configuration, _ in
            guard case .commandLine(let tool) = configuration.kind else { fatalError("Only presets in these tests") }
            return CommandLineProvider(configuration: configuration, tool: tool)
        }
        service.register(feature)
        settings.setRoute(AIRoute(isEnabled: true, models: providers.map { AIModelRef(provider: $0.id, model: model) }), for: feature.id)
        self.feature = feature
        folder = temporaryDirectory().appendingPathComponent("Arch-Agent-\(UUID().uuidString)", isDirectory: true)
    }

    /// The first provider's model as a route, which a `perRequest` feature's session needs.
    var firstModelRoute: AIRouteChoice { .models([AIModelRef(provider: provider.id, model: provider.models[0].name)]) }

    func start(effort: String? = nil, skills: AIAgentSkills? = nil, route: AIRouteChoice? = nil, maxTurns: Int? = nil, ephemeral: Bool = false, known: [AIProviderID: String]? = nil,
               usesToolServers: Bool = false) throws -> AIAgentSession {
        try FileManager.default.createDirectory(at: folder.deletingLastPathComponent(), withIntermediateDirectories: true)
        var request = AIAgentSessionRequest(feature: feature.id, route: route, instructions: harness, toolServer: ticketServer, folder: folder,
                                            effort: effort, skills: skills, maxTurns: maxTurns, ephemeral: ephemeral)
        request.knownProviders = known
        request.usesToolServers = usesToolServers
        return try service.startAgentSession(request)
    }
}

/// Collects a session's events as short strings as they arrive.
@MainActor
private final class AgentEventLog {
    private(set) var events: [String] = []
    private(set) var error: AIError?
    private(set) var hasEnded = false

    init(_ session: AIAgentSession) {
        Task { [weak self] in
            do {
                for try await event in session.events { self?.events.append(Self.describe(event)) }
            } catch {
                self?.error = error as? AIError
            }
            self?.hasEnded = true
        }
    }

    /// The text of one turn, by its index among finished turns.
    func text(ofTurn index: Int) -> String {
        var turn = 0
        var text = ""
        for event in events {
            if event.hasPrefix("finished:") || event.hasPrefix("failed:") {
                if turn == index { return text }
                turn += 1
                text = ""
            } else if event.hasPrefix("text:") {
                text += event.dropFirst("text:".count)
            }
        }
        return text
    }

    func wait(_ condition: ([String]) -> Bool) async throws {
        for _ in 0..<1_000 {
            if condition(events) { return }
            if hasEnded { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out with events \(events), error \(String(describing: error))")
        throw CancellationError()
    }

    func waitForEnd() async throws {
        for _ in 0..<1_000 {
            if hasEnded { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("The session did not end; events \(events)")
        throw CancellationError()
    }

    static func describe(_ event: AIAgentEvent) -> String {
        switch event {
        case .ready(let ref): return "ready:\(ref.model)"
        case .modelChanged(let ref): return "model:\(ref.model)"
        case .processReady: return "processReady"
        case .text(let text): return "text:\(text)"
        case .thinking: return "thinking"
        case .usage(let usage): return "usage:\(usage.inputTokens)/\(usage.outputTokens)/\(usage.cachedInputTokens)"
        case .notice(let text): return "notice:\(text)"
        case .turnFinished(let end): return "finished:\(end)"
        case .turnFailed(let error): return "failed:\(error.localizedDescription)"
        }
    }
}

/// Checks whether every process in the group has ended within `timeout`.
private func processGroupEnds(_ group: pid_t, within timeout: Duration) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if kill(-group, 0) == -1, errno == ESRCH { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

@Suite struct AgentFolderLockTests {
    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("lock-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    @Test func theSweepLeavesAFolderWhoseSessionLivesAndRemovesOneItsRunLeft() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        func folder(_ name: String) throws -> URL {
            let url = directory.appendingPathComponent("\(AIAgentSession.folderPrefix)\(name)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            return url
        }
        let live = try folder("live"), dead = try folder("dead"), unlocked = try folder("unlocked")
        var lock: AIAgentFolderLock? = try AIAgentFolderLock(folder: live)
        // A lock file nobody holds, as after a crash.
        var deadLock: AIAgentFolderLock? = try AIAgentFolderLock(folder: dead)
        deadLock = nil
        #expect(deadLock == nil && lock != nil)
        AIAgentSession.removeLeftoverFolders(in: directory, now: Date())
        #expect(FileManager.default.fileExists(atPath: live.path))
        #expect(!FileManager.default.fileExists(atPath: dead.path))
        // Until the grace interval passes, a folder without a lock file may hold a session that is starting.
        #expect(FileManager.default.fileExists(atPath: unlocked.path))
        AIAgentSession.removeLeftoverFolders(in: directory, now: Date().addingTimeInterval(120))
        #expect(!FileManager.default.fileExists(atPath: unlocked.path))
        #expect(FileManager.default.fileExists(atPath: live.path))
        lock = nil
        // A process another test forks now may briefly hold the lock.
        // The sweep may therefore need a second try.
        for _ in 0..<50 where FileManager.default.fileExists(atPath: live.path) {
            AIAgentSession.removeLeftoverFolders(in: directory, now: Date())
            Thread.sleep(forTimeInterval: 0.02)
        }
        #expect(!FileManager.default.fileExists(atPath: live.path))
    }
}
