// The skills of a Claude Code session for the panel's "/" list (docs/agents.md, Harness and skills ▸ The panel's skill list): a passing `init` of a session with a skill folder reports its `skills`, plugin skills take their front matter's description and others the `initialize` catalog's, and Arch's own folders list the skills a session would offer before one reports them.
import Foundation
import Testing
@testable import AI

private let agentFixtures = Bundle.module.resourceURL!.appendingPathComponent("Fixtures/Agent", isDirectory: true)

@Suite struct SkillListTests {
    private func recordedInit() throws -> [String: Any] {
        let text = try String(contentsOf: agentFixtures.appendingPathComponent("claude-skills.stdout.jsonl"), encoding: .utf8)
        for line in text.split(separator: "\n") {
            if let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], object["subtype"] as? String == "init" { return object }
        }
        throw CancellationError()
    }

    @Test func aPassingInitWithASkillFolderReportsItsSkills() throws {
        let skills = AIAgentSkills(folder: URL(fileURLWithPath: "/private/var/folders/xx/fixture/T/arch-skills"), plugin: "arch", names: ["arch-browser"])
        let check = ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [["click", "list_tabs", "session_info"]], skills: skills))
        var decoder = ClaudeCodeStreamDecoder(check: check, provider: AIProviderID())
        let events = try decoder.decode(try recordedInit())
        guard events.count == 2, case .started = events[0], case .skills(let names) = events[1] else { Issue.record("no skills event"); return }
        #expect(names == ["arch:arch-browser"])
        // A later init reports its list again, without a second start.
        let later = try decoder.decode(try recordedInit())
        guard later.count == 1, case .skills = later[0] else { Issue.record("no later skills event"); return }
    }

    @Test func aSessionWithoutASkillFolderReportsNone() throws {
        var event = try recordedInit()
        event["skills"] = []
        event["slash_commands"] = []
        event["tools"] = ["mcp__arch__click", "mcp__arch__list_tabs", "mcp__arch__session_info"]
        event["plugins"] = []
        let check = ClaudeCodeStartCheck(session: ClaudeCodeStartCheck.Session(offeredTools: [["click", "list_tabs", "session_info"]]))
        var decoder = ClaudeCodeStreamDecoder(check: check, provider: AIProviderID())
        let events = try decoder.decode(event)
        #expect(events.count == 1)
    }

    @Test func theCatalogKeepsCommandDescriptions() throws {
        let catalog = try AIAgentModelCatalog.claude(#"{"type":"control_response","response":{"subtype":"success","response":{"models":[{"value":"default"}],"commands":[{"name":"bundled-skill","description":"Does a bundled thing.","builtin":true},{"name":"clear","description":"Clears."}]}}}"#)
        #expect(catalog.commands == ["bundled-skill": "Does a bundled thing.", "clear": "Clears."])
    }

    @Test func pluginSkillsUseTheirFrontMatterAndOthersTheCatalog() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let plugin = folder.appendingPathComponent("user", isDirectory: true)
        try FileManager.default.createDirectory(at: plugin.appendingPathComponent("skills/notes"), withIntermediateDirectories: true)
        try "---\nname: notes\ndescription: \"Keeps notes.\"\n---\nBody\n".write(to: plugin.appendingPathComponent("skills/notes/SKILL.md"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: plugin.appendingPathComponent("commands"), withIntermediateDirectories: true)
        try "---\ndescription: >\n  Reviews the\n  change.\n---\nBody\n".write(to: plugin.appendingPathComponent("commands/review.md"), atomically: true, encoding: .utf8)
        let skills = AIAgentSkillList.skills(named: ["user:notes", "user:review", "bundled-skill", "user:notes", "other:missing"], pluginFolders: ["user": plugin],
                                             commands: ["bundled-skill": "Does a bundled thing."])
        #expect(skills == [AIAgentSkill(name: "user:notes", description: "Keeps notes."), AIAgentSkill(name: "user:review", description: "Reviews the change."),
                           AIAgentSkill(name: "bundled-skill", description: "Does a bundled thing."), AIAgentSkill(name: "other:missing", description: "")])
    }

    @Test func frontMatterDescriptions() {
        #expect(AIAgentSkillList.frontMatterDescription("---\nname: a\ndescription: Plain words\n---\n") == "Plain words")
        #expect(AIAgentSkillList.frontMatterDescription("---\ndescription: 'Single quoted'\n---\n") == "Single quoted")
        #expect(AIAgentSkillList.frontMatterDescription("---\ndescription: |\n  One\n  two\nname: a\n---\n") == "One two")
        #expect(AIAgentSkillList.frontMatterDescription("No front matter") == nil)
        #expect(AIAgentSkillList.frontMatterDescription("---\nname: a\n---\n") == nil)
    }

    @Test func knownSkillsReadTheUsersFolders() throws {
        let configuration = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: configuration) }
        try FileManager.default.createDirectory(at: configuration.appendingPathComponent("skills/write-up"), withIntermediateDirectories: true)
        try "---\nname: write-up\ndescription: Writes it up.\n---\n".write(to: configuration.appendingPathComponent("skills/write-up/SKILL.md"), atomically: true, encoding: .utf8)
        // A folder without SKILL.md is no skill.
        try FileManager.default.createDirectory(at: configuration.appendingPathComponent("skills/nested/inner"), withIntermediateDirectories: true)
        let arch = [AIAgentSkill(name: "arch:guide", description: "Arch's guide.")]
        let skills = AIAgentSkillList.knownSkills(arch: arch, environment: ["CLAUDE_CONFIG_DIR": configuration.path])
        #expect(skills == arch + [AIAgentSkill(name: "user:write-up", description: "Writes it up.")])
        #expect(AIAgentSkillList.knownSkills(arch: arch, environment: ["CLAUDE_CONFIG_DIR": "relative"]) == arch)
    }
}
