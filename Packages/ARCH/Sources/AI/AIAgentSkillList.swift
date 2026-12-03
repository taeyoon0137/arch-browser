// The skills a Claude Code session can call with its skill tool, by name and description, for the agent panel's "/" list (docs/agents.md, Harness and skills ▸ The panel's skill list).
import Foundation

/// One skill a session can call: its name as the skill tool lists it, such as `arch:arch-browser`, `user:<name>`, or a bundled skill's bare name, and when to use it.
public struct AIAgentSkill: Sendable, Equatable, Hashable {
    public var name: String
    public var description: String

    public init(name: String, description: String) {
        self.name = name
        self.description = description
    }
}

public enum AIAgentSkillList {
    /// The skills of a session's `init`. `names` is the event's `skills` list. A plugin skill's description comes from the front matter of the session's plugin folder, by plugin name; other descriptions come from the `commands` of the tool's `initialize` answer (`AIAgentModelCatalog.commands`).
    static func skills(named names: [String], pluginFolders: [String: URL], commands: [String: String]) -> [AIAgentSkill] {
        var seen = Set<String>()
        return names.compactMap { name in
            guard !name.isEmpty, seen.insert(name).inserted else { return nil }
            var description: String?
            if let colon = name.firstIndex(of: ":"), let folder = pluginFolders[String(name[..<colon])] {
                description = Self.description(inPlugin: folder, name: String(name[name.index(after: colon)...]))
            }
            return AIAgentSkill(name: name, description: description ?? commands[name] ?? "")
        }
    }

    /// The skills a Claude Code session would offer before one reports them: `arch`, then the user's own skills as `user:<name>`, then the skills of the user's enabled plugins as `<plugin>:<name>`, read from the folders `ClaudeCodeAgent.writeUserSkills` links. Bundled skills are known only from a session's `init`.
    public static func knownSkills(arch: [AIAgentSkill], environment: [String: String]) -> [AIAgentSkill] {
        guard let configuration = ClaudeCodeAgent.configurationFolder(environment: environment) else { return arch }
        var skills = arch
        skills += folderSkills(in: configuration.appendingPathComponent("skills", isDirectory: true), plugin: ClaudeCodeAgent.userSkillsPlugin)
        let plugins = ClaudeCodeAgent.enabledUserPlugins(configuration: configuration)
        for name in plugins.keys.sorted() {
            skills += folderSkills(in: plugins[name]!.appendingPathComponent("skills", isDirectory: true), plugin: name)
        }
        return skills
    }

    /// Each `<name>/SKILL.md` directly in `folder`, as `<plugin>:<name>`.
    static func folderSkills(in folder: URL, plugin: String) -> [AIAgentSkill] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().compactMap { name in
            guard !name.hasPrefix("."), let text = try? String(contentsOf: folder.appendingPathComponent(name).appendingPathComponent("SKILL.md"), encoding: .utf8) else { return nil }
            return AIAgentSkill(name: plugin + ":" + name, description: frontMatterDescription(text) ?? "")
        }
    }

    /// `skills/<name>/SKILL.md` in a plugin folder, or `commands/<name>.md`.
    static func description(inPlugin folder: URL, name: String) -> String? {
        let files = [folder.appendingPathComponent("skills").appendingPathComponent(name).appendingPathComponent("SKILL.md"),
                     folder.appendingPathComponent("commands").appendingPathComponent(name + ".md")]
        for file in files {
            if let text = try? String(contentsOf: file, encoding: .utf8) { return frontMatterDescription(text) }
        }
        return nil
    }

    /// The `description` of a Markdown file's front matter: a plain or quoted value on its line, or a block (`|`, `>`) of the indented lines after it, joined by spaces.
    static func frontMatterDescription(_ text: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
        let body = lines[1..<end]
        guard let index = body.firstIndex(where: { $0.hasPrefix("description:") }) else { return nil }
        var value = body[index].dropFirst("description:".count).trimmingCharacters(in: .whitespaces)
        if value.isEmpty || value.first == "|" || value.first == ">" {
            value = body[(index + 1)...].prefix { $0.isEmpty || $0.first == " " || $0.first == "\t" }
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        } else if value.count >= 2, let quote = value.first, quote == "\"" || quote == "'", value.last == quote {
            if quote == "\"", let decoded = try? JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed) as? String {
                value = decoded
            } else {
                value = String(value.dropFirst().dropLast())
            }
        }
        return value.isEmpty ? nil : value
    }
}
