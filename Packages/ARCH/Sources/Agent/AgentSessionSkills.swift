// An in-app session's skill folder (agent decision 16; docs/agents.md, Harness and skills ▸ Delivery): a Claude Code plugin in the session's own folder, `.claude-plugin/plugin.json` and `skills/<name>/SKILL.md` for each of `AgentHarness.sessionSkills`, which only that session's process loads through `--plugin-dir`, beside the user's own skills (`ClaudeCodeAgent.writeUserSkills`). Codex ignores the folder and keeps the `guide` topics, and lists the user's skills. It holds no user data and goes with the session's folder.
import AgentControl
import AI
import Foundation

/// Names and writes an in-app session's skill folder, which Claude Code loads through `--plugin-dir`.
enum AgentSessionSkills {
    /// The plugin's name, which `init` lists skills under, as `arch:arch-browsing`.
    static let pluginName = "arch"
    static let folderName = "arch-skills"

    /// API models use the same user skill folders as the installed CLIs. All discovery and file access go through the session's existing tools.
    static func userInstructions(environment: [String: String], accountHomeFolder: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
        let installer = AgentSkillInstaller(accountHomeFolder: accountHomeFolder, environment: environment)
        let destinations = AgentSkillInstaller.Target.allCases.compactMap { try? installer.destination(for: .target($0), skillName: AgentHarness.entrySkillName) }
        let folders = Array(Set(destinations.map { $0.skillsFolder.path })).sorted()
        let caches = destinations.filter { $0.place != .target(.codex) }.map { $0.skillsFolder.deletingLastPathComponent().appendingPathComponent("plugins/cache", isDirectory: true).path }
        let destination = destinations.first { $0.place == .target(.codex) }?.skillsFolder.path
        let install = destination.map { "Install a new skill with write_file at \($0)/<name>/SKILL.md, using front matter with name and description, followed by its instructions and any supporting files beside it." } ?? "Install a new skill with write_file in the skill folder the user names."
        return """
        User skills: use list_files to find the user's skills in these folders: \(folders.joined(separator: ", ")). The user's installed plugins also keep skills in: \(caches.joined(separator: ", ")). When a task names a skill or a skill fits the work, read its SKILL.md with read_file and follow its instructions. Resolve files it names relative to that skill's folder. \(install) Reading skills works in every mode. Writing a skill or running its commands follows the session's mode: Read Only refuses writes and commands, Ask Before Acting asks on the step's card, and Act in Agent Tabs and Always Allow run without asking. Read a newly installed skill with read_file to use it immediately.
        """
    }

    /// What the session's request names: the folder inside the session's folder, the plugin, and the skills' names.
    static func skills(inSessionFolder sessionFolder: URL) -> AIAgentSkills {
        AIAgentSkills(folder: sessionFolder.appendingPathComponent(folderName, isDirectory: true), plugin: pluginName, names: AgentHarness.sessionSkills.map(\.name))
    }

    /// Writes the plugin's manifest and skills into `skills.folder`, which the runner's session folder holds.
    static func write(_ skills: AIAgentSkills) throws {
        let manifestFolder = skills.folder.appendingPathComponent(".claude-plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: manifestFolder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let manifest: [String: String] = ["name": skills.plugin, "description": "Arch's guide topics for this agent session, written by Arch.", "version": "1"]
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: manifestFolder.appendingPathComponent("plugin.json"), options: .atomic)
        try AgentSkillInstaller.write(AgentHarness.sessionSkills, into: skills.folder.appendingPathComponent("skills", isDirectory: true))
    }
}
