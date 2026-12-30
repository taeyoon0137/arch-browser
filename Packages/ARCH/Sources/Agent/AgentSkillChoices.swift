// The skills the message field's "/" list offers and how a choice changes the text (docs/agents.md, Harness and skills ▸ The panel's skill list).
import AgentControl
import AI
import Foundation

@MainActor enum AgentSkillChoices {
    /// The list the last Claude Code process of this app run reported, which a new task offers before its own session reports one.
    static var lastReported: [AIAgentSkill]?

    /// A running session's reported skills; otherwise the last reported list, or the skills Arch would provide (`known`).
    static func choices(for session: AgentSession?) -> [AIAgentSkill] {
        session?.skills ?? lastReported ?? known(environment: ProcessInfo.processInfo.environment)
    }

    static func goalCondition(in text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("/goal") else { return nil }
        let words = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard words.first == "/goal" else { return nil }
        return words.count == 1 ? "" : String(words[1]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func checkGoal(_ text: String, model: AIModelRef?) throws {
        guard goalCondition(in: text) != nil else { return }
        let service = AIService.shared
        if !service.settings.supportsGoal(model ?? service.agentSessionModels().first) {
            throw AgentService.SessionError(message: localized("Choose a Claude Code model that supports /goal."))
        }
    }

    /// Arch's session skills as `arch:<name>`, then the user's own skills and their enabled plugins' skills, read from their folders.
    static func known(environment: [String: String]) -> [AIAgentSkill] {
        let arch = AgentHarness.sessionSkills.map { AIAgentSkill(name: AgentSessionSkills.pluginName + ":" + $0.name, description: $0.description) }
        return AIAgentSkillList.knownSkills(arch: arch, environment: environment)
    }

    /// The text typed after a "/" that starts the message, up to the caret (a UTF-16 offset), while it holds no space or line break; nil otherwise.
    static func query(in text: String, caret: Int) -> String? {
        let string = text as NSString
        guard caret >= 1, caret <= string.length, string.hasPrefix("/") else { return nil }
        let typed = string.substring(with: NSRange(location: 1, length: caret - 1))
        guard typed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        return typed
    }

    /// The skills whose name contains `query`, ignoring case: names that start with it, or whose part after the plugin's colon does, first; otherwise in the given order.
    static func matches(_ query: String, in reported: [AIAgentSkill], supportsGoal: Bool) -> [AIAgentSkill] {
        // The previous session's list cannot grant command support to the selected connection.
        var skills = reported.filter { $0.name != "goal" }
        if supportsGoal {
            skills.insert(AIAgentSkill(name: "goal", description: localized("Keep working until a condition is met.")), at: 0)
        }
        guard !query.isEmpty else { return skills }
        let needle = query.lowercased()
        let found = skills.filter { $0.name.lowercased().contains(needle) }
        func leads(_ skill: AIAgentSkill) -> Bool {
            let name = skill.name.lowercased()
            return name.hasPrefix(needle) || name.split(separator: ":", maxSplits: 1).last.map { $0.hasPrefix(needle) } == true
        }
        return found.filter(leads) + found.filter { !leads($0) }
    }

    /// The range the choice replaces, the "/" and the word after it, and what replaces it: "/<name>" and a space, unless one already follows.
    static func insertion(of skill: AIAgentSkill, in text: String) -> (range: NSRange, replacement: String, caret: Int) {
        let string = text as NSString
        let rest = string.rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: NSRange(location: 0, length: string.length))
        let end = rest.location == NSNotFound ? string.length : rest.location
        let spaced = rest.location != NSNotFound && string.substring(with: rest) == " "
        let replacement = "/" + skill.name + (spaced ? "" : " ")
        return (NSRange(location: 0, length: end), replacement, (replacement as NSString).length + (spaced ? 1 : 0))
    }

    /// The description on one line, as the list shows it, from at most its first 300 characters.
    static func summary(_ description: String) -> String {
        description.prefix(300).split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
