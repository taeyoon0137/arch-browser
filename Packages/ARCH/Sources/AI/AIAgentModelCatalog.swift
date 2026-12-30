import Foundation

/// The models and effort levels a CLI reports without running a prompt.
struct AIAgentModelCatalog: Sendable, Equatable {
    var names: [String]
    var effortLevels: [String: [String]]
    /// Claude Code's commands and skills by name, with their descriptions, from the `initialize` answer's `commands`; they describe the skills of the panel's "/" list (`AIAgentSkillList`).
    var commands: [String: String] = [:]
    var hasGoal = false

    static func claude(_ output: String) throws -> Self {
        for line in output.split(separator: "\n") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  object["type"] as? String == "control_response",
                  let response = object["response"] as? [String: Any], response["subtype"] as? String == "success",
                  let body = response["response"] as? [String: Any], let models = body["models"] as? [[String: Any]] else { continue }
            var catalog = Self(names: [""], effortLevels: [:])
            for model in models {
                guard let value = model["value"] as? String, !value.isEmpty else { continue }
                // Keep the CLI's selection value, including aliases and context-window suffixes.
                let name = value == "default" ? "" : value
                if !catalog.names.contains(name) { catalog.names.append(name) }
                catalog.effortLevels[name] = model["supportedEffortLevels"] as? [String] ?? []
                if let resolved = model["resolvedModel"] as? String { catalog.effortLevels[resolved] = catalog.effortLevels[name] }
            }
            for command in body["commands"] as? [[String: Any]] ?? [] {
                guard let name = command["name"] as? String, !name.isEmpty else { continue }
                if name == "goal", command["builtin"] as? Bool == true { catalog.hasGoal = true }
                catalog.commands[name] = command["description"] as? String ?? ""
            }
            return catalog
        }
        throw AIAgentToolError(detail: localized("Claude Code did not return its model catalog."))
    }

    static func codex(_ output: String) throws -> Self {
        guard let object = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let models = object["models"] as? [[String: Any]] else {
            throw AIAgentToolError(detail: localized("Codex did not return its model catalog."))
        }
        var catalog = Self(names: [""], effortLevels: CodexAgent.effortLevels(fromCatalog: Data(output.utf8)))
        for model in models.sorted(by: { ($0["priority"] as? Int ?? .max) < ($1["priority"] as? Int ?? .max) }) {
            guard model["visibility"] as? String == "list", let name = model["slug"] as? String,
                  !name.isEmpty, !catalog.names.contains(name) else { continue }
            catalog.names.append(name)
        }
        return catalog
    }

    static func read(kind: AIAgentKind, executable: URL, environment: [String: String]) async throws -> Self {
        let result: AIAgentCommandResult
        switch kind {
        case .claudeCode:
            // Without `--disable-slash-commands`, `initialize` also lists the commands and skills with their descriptions. The process runs no prompt.
            let arguments = ClaudeCodeAgent.ordinaryArguments(model: "").filter { $0 != "--disable-slash-commands" }
                + ["--input-format", "stream-json", "--mcp-config", #"{"mcpServers":{}}"#]
            let input = Data(#"{"type":"control_request","request_id":"arch-models","request":{"subtype":"initialize"}}"#.utf8) + Data([10])
            result = try await AIAgentCommand.run(executable, arguments, environment: ClaudeCodeAgent.ordinaryEnvironment(environment), input: input)
        case .codex:
            result = try await AIAgentCommand.run(executable, ["--no-daemon", "-c", "analytics.enabled=false", "-c", "check_for_update_on_startup=false", "debug", "models"], environment: environment)
        }
        guard result.succeeded else {
            throw AIAgentToolError(detail: localized("\(kind.title) could not list its models: \(result.errorLine ?? localized("the command failed"))."))
        }
        switch kind {
        case .claudeCode: return try claude(result.output)
        case .codex: return try codex(result.output)
        }
    }
}

/// Reuses discovery across the composer and runner. A newly shown panel refreshes the catalog; Check clears that tool's entry.
@MainActor
final class AIAgentModelCatalogStore {
    static let shared = AIAgentModelCatalogStore()

    private struct Key: Hashable {
        var executable: AIAgentToolIdentity
        var kind: AIAgentKind
        var environment: [String: String]
    }
    private struct Pending {
        var id = UUID()
        var task: Task<AIAgentModelCatalog, any Error>
    }
    private var results: [Key: AIAgentModelCatalog] = [:]
    private var running: [Key: Pending] = [:]
    private var generation = 0
    private var keyGenerations: [Key: Int] = [:]

    private func key(for tool: AICommandLineConfiguration) async throws -> Key {
        guard let kind = tool.agent, let identity = AIAgentToolIdentity(executable: tool.executable) else {
            throw AIAgentToolError(detail: localized("The command-line tool could not be found."))
        }
        let environment = await tool.runEnvironment()
        try Task.checkCancellation()
        return Key(executable: identity, kind: kind, environment: environment)
    }

    func result(for tool: AICommandLineConfiguration, refresh: Bool = false) async throws -> AIAgentModelCatalog {
        let key = try await key(for: tool)
        if refresh { results[key] = nil }
        if let result = results[key] { return result }
        let generation = generation
        let keyGeneration = keyGenerations[key, default: 0]
        let pending = running[key] ?? Pending(task: Task { try await AIAgentModelCatalog.read(kind: key.kind, executable: tool.executable, environment: key.environment) })
        running[key] = pending
        defer { if running[key]?.id == pending.id { running[key] = nil } }
        // One disappearing view must not cancel discovery another view or runner is using.
        let result = try await pending.task.value
        try Task.checkCancellation()
        guard generation == self.generation, keyGeneration == keyGenerations[key, default: 0] else { throw CancellationError() }
        results[key] = result
        return result
    }

    /// Checking one provider must not interrupt discovery for another executable or CLI environment.
    func invalidate(for tool: AICommandLineConfiguration) async {
        guard let key = try? await key(for: tool) else { return }
        keyGenerations[key, default: 0] += 1
        results[key] = nil
        running.removeValue(forKey: key)?.task.cancel()
    }

    func removeAll() {
        generation += 1
        keyGenerations.removeAll()
        results.removeAll()
        for pending in running.values { pending.task.cancel() }
        running.removeAll()
    }
}
