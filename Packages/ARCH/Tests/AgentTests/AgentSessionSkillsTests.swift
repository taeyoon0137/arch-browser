import Foundation
import Testing
@testable import Agent

struct AgentSessionSkillsTests {
    @Test func apiSkillsUseTheConfiguredFoldersAndTheSessionMode() {
        let instructions = AgentSessionSkills.userInstructions(environment: ["HOME": "/account", "CLAUDE_CONFIG_DIR": "/claude", "CODEX_HOME": "/codex"])
        for path in ["/account/.agents/skills", "/claude/skills", "/codex/skills", "/claude/plugins/cache", "/codex/plugins/cache"] {
            #expect(instructions.contains(path))
        }
        #expect(instructions.contains("/account/.agents/skills/<name>/SKILL.md"))
        #expect(instructions.contains("read_file") && instructions.contains("write_file"))
        #expect(instructions.contains("Read Only refuses writes and commands"))
        #expect(instructions.contains("Ask Before Acting asks on the step's card"))
        #expect(instructions.contains("Act in Agent Tabs and Always Allow run without asking"))
    }

    @Test func apiSkillsUseTheAccountHomeWhenTheShellHasNoHome() {
        let instructions = AgentSessionSkills.userInstructions(environment: [:], accountHomeFolder: URL(fileURLWithPath: "/account", isDirectory: true))
        #expect(instructions.contains("/account/.agents/skills"))
        #expect(instructions.contains("/account/.claude/skills"))
        #expect(instructions.contains("/account/.codex/skills"))
    }
}
