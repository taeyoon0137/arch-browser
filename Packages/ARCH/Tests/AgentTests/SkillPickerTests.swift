// The message field's "/" list (docs/agents.md, Harness and skills ▸ The panel's skill list): a "/" that starts the text opens it while the caret stays in the word after it, typing filters it with leading matches first, a choice replaces the word with "/<name> ", and the list comes from the session's report, the last report, or the skills Arch would provide.
import AgentControl
import AI
import Foundation
import Testing
@testable import Agent

@Suite(.serialized) @MainActor struct SkillPickerTests {
    private let skills = [AIAgentSkill(name: "arch:arch-browser", description: "Arch's guide."), AIAgentSkill(name: "user:review-notes", description: "Reviews."),
                          AIAgentSkill(name: "simplify", description: "Simplifies."), AIAgentSkill(name: "user:preview", description: "Previews.")]

    @Test func theQueryIsTheWordAfterALeadingSlash() {
        #expect(AgentSkillChoices.query(in: "/", caret: 1) == "")
        #expect(AgentSkillChoices.query(in: "/rev", caret: 4) == "rev")
        #expect(AgentSkillChoices.query(in: "/review now", caret: 3) == "re")
        #expect(AgentSkillChoices.query(in: "/review now", caret: 9) == nil)
        #expect(AgentSkillChoices.query(in: " /review", caret: 3) == nil)
        #expect(AgentSkillChoices.query(in: "a/b", caret: 2) == nil)
        #expect(AgentSkillChoices.query(in: "/x", caret: 0) == nil)
        #expect(AgentSkillChoices.query(in: "/x", caret: 5) == nil)
    }

    @Test func typingFiltersWithLeadingMatchesFirst() {
        #expect(AgentSkillChoices.matches("", in: skills) == skills)
        #expect(AgentSkillChoices.matches("REV", in: skills).map(\.name) == ["user:review-notes", "user:preview"])
        #expect(AgentSkillChoices.matches("sim", in: skills).map(\.name) == ["simplify"])
        #expect(AgentSkillChoices.matches("user:p", in: skills).map(\.name) == ["user:preview"])
        #expect(AgentSkillChoices.matches("zzz", in: skills).isEmpty)
    }

    @Test func aChoiceReplacesTheWordWithTheNameAndASpace() {
        func apply(_ text: String) -> (String, Int) {
            let insertion = AgentSkillChoices.insertion(of: skills[2], in: text)
            return ((text as NSString).replacingCharacters(in: insertion.range, with: insertion.replacement), insertion.caret)
        }
        #expect(apply("/sim") == ("/simplify ", 10))
        #expect(apply("/") == ("/simplify ", 10))
        #expect(apply("/si the code") == ("/simplify the code", 10))
        #expect(apply("/si\nnext") == ("/simplify \nnext", 10))
    }

    @Test func descriptionsShowOnOneLine() {
        #expect(AgentSkillChoices.summary("Line one.\n  Line   two.") == "Line one. Line two.")
    }

    @Test func theListComesFromTheReportOrWhatArchProvides() throws {
        let configuration = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: configuration) }
        try FileManager.default.createDirectory(at: configuration.appendingPathComponent("skills/write-up"), withIntermediateDirectories: true)
        try "---\nname: write-up\ndescription: Writes it up.\n---\n".write(to: configuration.appendingPathComponent("skills/write-up/SKILL.md"), atomically: true, encoding: .utf8)
        let environment = ["CLAUDE_CONFIG_DIR": configuration.path]
        let saved = AgentSkillChoices.lastReported
        defer { AgentSkillChoices.lastReported = saved }
        AgentSkillChoices.lastReported = nil
        let known = AgentSkillChoices.choices(for: nil, environment: environment)
        let arch = AgentHarness.sessionSkills.map { AIAgentSkill(name: "arch:" + $0.name, description: $0.description) }
        #expect(!arch.isEmpty)
        #expect(known == arch + [AIAgentSkill(name: "user:write-up", description: "Writes it up.")])
        AgentSkillChoices.lastReported = skills
        #expect(AgentSkillChoices.choices(for: nil, environment: environment) == skills)
    }
}
