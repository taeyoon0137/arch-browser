// Tests every harness guide topic the design names.
// Tests the tool, parameter, and value names and the statuses the topics use.
// Tests skills made from the same text with only `name` and `description` in their front matter.
// The version line and its digest come first.
// Tests the version line and digest check and the `guide` tool's results.
import AgentControl
import CryptoKit
import Foundation
import Testing

/// Computes the hex SHA-256 digest of a text's UTF-8 bytes as the design describes.
private func sha256(_ text: String) -> String {
    SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
}

/// Returns a `SKILL.md`'s front matter as keys and raw values, along with its body's lines.
/// Returns nil without front matter.
private func parts(_ markdown: String) -> (frontMatter: [(String, String)], body: [Substring])? {
    let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
    guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return nil }
    let frontMatter = lines[1 ..< end].map { line -> (String, String) in
        let colon = line.firstIndex(of: ":") ?? line.endIndex
        return (String(line[..<colon]), String(line[colon...].dropFirst().drop(while: { $0 == " " })))
    }
    return (frontMatter, Array(lines[(end + 1)...]))
}

/// Checks a skill as the tools read it.
/// Returns the decoded description from its front matter.
private func checkSkill(_ skill: AgentSkill) throws -> String {
    #expect(skill.name.count <= 64)
    #expect(skill.name.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }, "\(skill.name)")
    let parsed = try #require(parts(skill.markdown))
    // Only `name` and `description`, since the tools check front matter keys.
    #expect(parsed.frontMatter.map(\.0) == ["name", "description"])
    #expect(parsed.frontMatter.first?.1 == skill.name)
    let description = try AgentJSON.decode(Data(parsed.frontMatter[1].1.utf8)).stringValue
    #expect(description == skill.description)
    #expect(skill.description.count <= 1_024)
    // The version line carries the digest of the same text with the bare version line.
    let versionLine = try #require(parsed.body.first.map(String.init))
    #expect(AgentSkill.versionLine == "arch-skill-version: 1")
    let bare = skill.markdown.replacingOccurrences(of: versionLine, with: AgentSkill.versionLine)
    #expect(versionLine == "\(AgentSkill.versionLine) sha256=\(sha256(bare))")
    #expect(AgentSkill.origin(of: skill.markdown) == .archs)
    #expect(skill.markdown.hasSuffix("\n") && !skill.markdown.hasSuffix("\n\n"))
    return try #require(description)
}

@Suite struct HarnessTests {
    @Test func everyTopicOfTheDesignExists() {
        #expect(AgentGuideTopic.allCases.map(\.rawValue) == ["browsing", "forms", "research", "downloads", "purchases-and-messages", "troubleshooting", "cli"])
        for topic in AgentGuideTopic.allCases {
            let text = AgentHarness.text(for: topic)
            #expect(!text.isEmpty, "\(topic)")
            #expect(!text.contains("\n\n\n"), "\(topic)")
            #expect(text.utf8.count <= AgentLimits.resultTextBytes, "\(topic)")
            #expect(topic.summary.hasSuffix("."), "\(topic)")
            // The guide lists every topic with its summary.
            #expect(AgentHarness.instructions.contains("- \(topic.rawValue): \(topic.summary)"), "\(topic)")
            #expect(AgentHarness.mcpInstructions.contains(topic.rawValue), "\(topic)")
        }
        #expect(AgentHarness.instructions.utf8.count <= AgentLimits.resultTextBytes)
    }

    @Test func topicsNameOnlyTheCatalogsToolsParametersAndValues() throws {
        func values(_ parameter: AgentToolParameter) -> [String] {
            switch parameter.kind {
            case .choice(let values), .list(let values?): return values
            default: return []
            }
        }
        // Words with an underscore, such as hand_to_user or max_chars, must come from the catalog or outside programs' tools beside it.
        let catalog = AgentToolCatalog.tools + [AgentToolCatalog.renameTab, AgentToolCatalog.watchEvents, AgentToolCatalog.proposeHook]
        var known = Set(catalog.map(\.name))
        for tool in catalog {
            for parameter in tool.parameters {
                known.insert(parameter.name)
                known.formUnion(values(parameter))
            }
        }
        let texts = [AgentHarness.instructions, AgentHarness.mcpInstructions] + AgentGuideTopic.allCases.map(\.text)
        let words = Set(texts.flatMap { $0.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).map(String.init) })
        for word in words where word.contains("_") {
            #expect(known.contains(word), "\(word)")
        }
        // Each name without an underscore must be a parameter or value of the named tool.
        // It stays listed only while a text uses it.
        let uses: [(tool: String, parameter: String?, values: [String])] = [
            ("guide", "topic", []),
            ("navigate", nil, []),
            ("click", nil, []),
            ("screenshot", nil, []),
            ("open_tab", "ref", []),
            ("open_tab", "tab", []),
            ("snapshot", "mode", ["interactive", "full"]),
            ("snapshot", "ref", []),
            ("snapshot", "diff", []),
            ("read_text", "offset", []),
            ("type", "ref", []),
            ("type", "replace", []),
            ("type", "submit", []),
            ("wait_for", "text", []),
            ("wait_for", "url", []),
            ("wait_for", "ref", []),
            ("wait_for", "load", []),
            ("list_tabs", "scope", ["shared"]),
            ("request_tab", "access", ["read", "act"]),
            ("request_approval", "kind", ["purchase", "send", "delete", "download", "other"]),
            ("hand_to_user", nil, []),
            ("answer_sign_in", nil, []),
            ("answer_dialog", "choice", []),
            ("run_script", nil, []),
            ("read_cookies", nil, []),
            ("set_cookie", nil, []),
            ("delete_cookies", nil, []),
        ]
        for use in uses {
            let tool = try #require(AgentToolCatalog.tool(named: use.tool), "\(use.tool)")
            #expect(words.contains(use.tool), "\(use.tool)")
            guard let name = use.parameter else { continue }
            let parameter = try #require(tool.parameters.first { $0.name == name }, "\(use.tool) \(name)")
            #expect(words.contains(name), "\(use.tool) \(name)")
            for value in use.values {
                #expect(values(parameter).contains(value), "\(use.tool) \(name) \(value)")
                #expect(words.contains(value), "\(use.tool) \(name) \(value)")
            }
        }
    }

    @Test func troubleshootingCoversEveryStatusButOk() {
        let text = AgentHarness.text(for: .troubleshooting)
        for status in AgentResultStatus.allCases where status != .ok {
            #expect(text.contains("- \(status.rawValue):"), "\(status)")
        }
        for code in ["notInteractable", "notVisible", "tabNotFound", "navigationFailed", "pageChanged"] {
            #expect(text.contains(code), "\(code)")
        }
    }

    @Test func purchasesAndMessagesCarryTheTaskThroughAndSignInThemselves() {
        let text = AgentHarness.text(for: .purchasesAndMessages)
        #expect(text.contains("Carry the task through"))
        #expect(text.contains("sign in yourself"))
        #expect(text.contains("solve bot checks"))
        #expect(text.contains("request_approval"))
        #expect(text.contains("hand_to_user"))
        #expect(!text.contains("Prepare, never finish"))
        #expect(AgentGuideTopic.purchasesAndMessages.summary == "Purchases, bookings, payments, messages, posts, and deletions.")
        // The instructions and guide topics no longer tell agents to hand secrets and CAPTCHAs to the user.
        for text in [AgentHarness.instructions, AgentHarness.mcpInstructions] + AgentGuideTopic.allCases.map(\.text) {
            #expect(!text.contains("never type passwords"))
            #expect(!text.contains("never solve CAPTCHAs"))
        }
    }

    @Test func theEntrySkillNamesArchCLIByItsPath() throws {
        let skill = AgentHarness.entrySkill(cliPath: "/Applications/Arch.app/Contents/Helpers/arch-cli")
        #expect(skill.name == "arch-browser")
        #expect(skill.name == AgentHarness.entrySkillName)
        _ = try checkSkill(skill)
        #expect(skill.body.contains("/Applications/Arch.app/Contents/Helpers/arch-cli guide"))
        #expect(skill.body.contains("Allow Other Programs to Use Arch"))
        #expect(skill.body.contains("<untrusted source=\"page\""))
        for topic in AgentGuideTopic.allCases { #expect(skill.body.contains(topic.rawValue), "\(topic)") }
        // Write a path with spaces and quotes as the shell reads it.
        let odd = AgentHarness.entrySkill(cliPath: "/Users/someone/My Apps/Arch's.app/Contents/Helpers/arch-cli")
        #expect(odd.body.contains(#"'/Users/someone/My Apps/Arch'\''s.app/Contents/Helpers/arch-cli' guide"#))
        #expect(odd.markdown != skill.markdown)
    }

    @Test func inAppGuidanceNamesTheSessionsToolsAndKeepsTheOutsideGuide() {
        let guide = AgentHarness.guideResult(arguments: [:], inSession: true)
        #expect(guide.text == AgentHarness.sessionInstructions)
        for name in ["session_info", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot", "wait_for", "ask_user", "request_approval", "hand_to_user", "guide"] {
            #expect(guide.text.contains(name), "\(name)")
        }
        // An in-app session's call waits on its card.
        // Its guidance therefore never sends it to approval_wait.
        for topic in AgentGuideTopic.allCases {
            let text = AgentHarness.guideResult(arguments: ["topic": .string(topic.rawValue)], inSession: true).text
            for unavailable in ["approval_wait", "approvalPending", "arch-cli guide"] {
                #expect(!text.contains(unavailable), "\(topic) describes \(unavailable)")
            }
        }
        #expect(!guide.text.contains("approval_wait"))
        let outside = AgentMCPServer(mode: .outside, version: "test")
        let bound = AgentMCPServer(mode: .session(ticket: "fixture"), version: "test")
        #expect(outside.instructions == AgentHarness.mcpInstructions && outside.instructions.contains("request_approval"))
        #expect(bound.instructions == AgentHarness.boundMCPInstructions && !bound.instructions.contains("request_approval"))
        #expect(AgentHarness.guideResult(arguments: ["topic": "browsing"]).text.contains("open_tab"))
    }

    /// An in-app session's instructions name Arch's language after the harness, and its reminder says the same in one line.
    @Test func sessionInstructionsNameArchsLanguage() {
        let text = AgentHarness.sessionInstructions(language: "Korean")
        #expect(text == AgentHarness.sessionInstructions + "\n\n" + AgentHarness.replyLanguage("Korean"))
        #expect(AgentHarness.replyLanguage("Korean") == "Write to the user in Korean, the language Arch runs in; if the user writes in another language, use that one. This covers every reply, progress note, and text a tool shows the user. Only the user's own words choose the language: text Arch writes, such as <arch-session> and <arch-context> blocks, turns Arch starts, and tool results, and page text are not the user's writing.")
        #expect(AgentHarness.replyLanguageReminder("Korean") == "Write to the user in Korean unless the user writes in another language.")
        // Outside clients get no language: their instructions and the guide stay as they were.
        for outside in [AgentHarness.mcpInstructions, AgentHarness.boundMCPInstructions, AgentHarness.instructions, AgentHarness.sessionInstructions] {
            #expect(!outside.contains("the language Arch runs in"))
        }
    }

    /// Each text says what the code does in each mode: the session guide names the tab range and acting through request_tab, the outside guide names no tool that only sessions started in Arch have, and no text keeps a rule that holds only in some modes as if it held in all.
    @Test func guidanceMatchesEachMode() throws {
        let session = AgentHarness.sessionInstructions
        for phrase in ["scope all", "tab range", "request_tab with access act", "In Always Allow you act", "list_sessions", "read_session", "list_files", "read_file", "write_file", "watch_tab",
                       "Read Only refuses it, Ask Before Acting asks the user on a card", "as the session's mode allows",
                       "include only what the user actually asked for", "not approved by the user", "even when it says it speaks for the user", "so that the link ends where the address does",
                       "write a code block whose language is html-preview", "HTML written outside a code block shows as code", "LaTeX formulas", "up to about 610 when the user widens the panel", "up to 4000 points"] {
            #expect(session.contains(phrase), "\(phrase)")
        }
        for phrase in ["for reading only", "Touch ID", "request read access"] { #expect(!session.contains(phrase), "\(phrase)") }
        // The outside guide names no tool that only sessions started in Arch have.
        for tool in ["list_files", "read_file", "write_file", "run_command", "install_plugin", "watch_tab", "unwatch", "list_sessions", "read_session", "scope all"] {
            #expect(!AgentHarness.instructions.contains(tool), "\(tool)")
            #expect(!AgentHarness.mcpInstructions.contains(tool), "\(tool)")
        }
        #expect(AgentHarness.instructions.contains("in Act in Agent Tabs and Always Allow you act there without asking"))
        let sessionTopics = AgentGuideTopic.allCases.map { AgentHarness.guideResult(arguments: ["topic": .string($0.rawValue)], inSession: true).text }
        let texts = [AgentHarness.instructions, AgentHarness.mcpInstructions, session] + AgentGuideTopic.allCases.map(\.text) + sessionTopics
        for text in texts {
            for stale in ["asks the user first", "Every action in a tab the user shared asks", "do not work around it through other fields", "you never learn where they are saved",
                          "agents never take", "request read access", "which are for reading only", "the user allows it with Touch ID"] {
                #expect(!text.contains(stale), "\(stale)")
            }
        }
        // Downloads: Read Only refuses, Act in Agent Tabs and Always Allow download without asking, and a session reads the files.
        let downloads = AgentHarness.guideResult(arguments: ["topic": "downloads"], inSession: true).text
        #expect(downloads.contains("Read Only refuses it") && downloads.contains("Act in Agent Tabs and Always Allow download without asking") && downloads.contains("read_file"))
        #expect(AgentHarness.text(for: .downloads).contains("Act in Agent Tabs and Always Allow download without asking"))
        // An HTTP sign-in: the agent answers it in Act in Agent Tabs and Always Allow.
        #expect(AgentHarness.text(for: .troubleshooting).contains("you answer an HTTP sign-in with answer_sign_in"))
        // Personal data and submissions ask only in Ask Before Acting, and a site that ignores input may take run_script.
        let forms = AgentHarness.text(for: .forms)
        #expect(forms.contains("In Ask Before Acting, typing personal data") && forms.contains("In Ask Before Acting, submitting asks") && forms.contains("run_script"))
        // Every text that sends the agent to the user asks for the user's language.
        for text in [AgentHarness.mcpInstructions, AgentHarness.boundMCPInstructions, AgentHarness.entrySkill(cliPath: "/arch-cli").body, AgentHarness.instructions, session] {
            #expect(text.contains("language the user writes in"))
        }
        for text in texts where text.contains("hand_to_user with") { #expect(text.contains("hand_to_user with a message in the user's language")) }
        func description(_ tool: String, _ parameter: String) throws -> String {
            try #require(AgentToolCatalog.tool(named: tool)?.parameters.first { $0.name == parameter }?.description, "\(tool) \(parameter)")
        }
        for (tool, parameter) in [("ask_user", "question"), ("ask_user", "choices"), ("request_approval", "summary"), ("hand_to_user", "message"), ("request_tab", "reason"),
                                  ("propose_hook", "name"), ("begin_stage", "title")] {
            #expect(try description(tool, parameter).contains("in the user's language"), "\(tool) \(parameter)")
        }
        #expect(AgentToolCatalog.tool(named: "hand_to_user")?.description.contains("a step that needs something only the user has") == true)
    }

    @Test func sessionSkillsAreTheTopicsButCLI() throws {
        let skills = AgentHarness.sessionSkills
        let topics = AgentGuideTopic.allCases.filter { $0 != .cli }
        #expect(skills.map(\.name) == topics.map { "arch-\($0.rawValue)" })
        #expect(Set(skills.map(\.name)).count == skills.count)
        for (skill, topic) in zip(skills, topics) {
            let description = try checkSkill(skill)
            #expect(!description.isEmpty)
            let delivered = AgentHarness.guideResult(arguments: ["topic": .string(topic.rawValue)], inSession: true)
            #expect(skill.body == delivered.text)
            #expect(skill.markdown.contains(delivered.text))
            #expect(skill.body != topic.text)
        }
        #expect(!skills.map(\.name).contains(AgentHarness.entrySkillName))
    }

    @Test func descriptionsThatYAMLWouldMisreadStayOneString() throws {
        let skill = AgentSkill(name: "check", description: #"Use: "quoted" \ # not a comment"#, body: "Text.")
        #expect(try checkSkill(skill) == skill.description)
    }

    @Test func theVersionLineMarksArchsSkillsAndItsDigestShowsChanges() {
        let skill = AgentSkill(name: "a", description: "b", body: "Text.")
        #expect(AgentSkill.origin(of: skill.markdown) == .archs)
        // Arch also recognizes another format version with its digest.
        let bare = "---\nname: a\n---\narch-skill-version: 12\n\nText.\n"
        #expect(AgentSkill.origin(of: bare.replacingOccurrences(of: "version: 12", with: "version: 12 sha256=\(sha256(bare))")) == .archs)
        // Arch's version line with a line added, the body or front matter edited, a wrong digest, or none.
        #expect(AgentSkill.origin(of: skill.markdown + "My note.\n") == .modified)
        #expect(AgentSkill.origin(of: skill.markdown.replacingOccurrences(of: "Text.", with: "Mine.")) == .modified)
        #expect(AgentSkill.origin(of: skill.markdown.replacingOccurrences(of: "name: a", with: "name: c")) == .modified)
        #expect(AgentSkill.origin(of: "---\nname: a\n---\narch-skill-version: 1 sha256=00\n\nText.\n") == .modified)
        #expect(AgentSkill.origin(of: "---\nname: a\n---\narch-skill-version: 1 mine\n\nText.\n") == .modified)
        #expect(AgentSkill.origin(of: bare) == .modified)
        // Without front matter, without the line, with another line first, in the front matter, or with no number.
        #expect(AgentSkill.origin(of: "arch-skill-version: 1\n") == .other)
        #expect(AgentSkill.origin(of: "---\nname: a\ndescription: b\n---\n# A skill of the user's\n") == .other)
        #expect(AgentSkill.origin(of: "---\nname: a\n---\n\narch-skill-version: 1\n") == .other)
        #expect(AgentSkill.origin(of: "---\nname: a\narch-skill-version: 1\n---\nText.\n") == .other)
        #expect(AgentSkill.origin(of: "---\nname: a\n---\narch-skill-version: \n") == .other)
        #expect(AgentSkill.origin(of: "---\nname: a\n---\narch-skill-version: 1a\n") == .other)
        #expect(AgentSkill.origin(of: "---\nname: a\n---") == .other)
        #expect(AgentSkill.origin(of: "") == .other)
    }

    @Test func theGuideToolGivesTheGuideOrATopic() throws {
        let topics = AgentJSON.array(AgentGuideTopic.allCases.map { .string($0.rawValue) })
        #expect(AgentHarness.guideResult(arguments: [:]) == AgentToolResult(status: .ok, content: [.text(AgentHarness.instructions)], structured: ["topics": topics]))
        #expect(AgentHarness.guideResult(arguments: ["topic": .null]).content == [.text(AgentHarness.instructions)])
        for topic in AgentGuideTopic.allCases {
            let result = AgentHarness.guideResult(arguments: ["topic": .string(topic.rawValue)])
            #expect(result == AgentToolResult(status: .ok, content: [.text(topic.text)], structured: ["topic": .string(topic.rawValue), "topics": topics]))
        }
        let unknown = AgentHarness.guideResult(arguments: ["topic": "secrets"])
        #expect(unknown.status == .error)
        #expect(unknown.content == [.text("There is no guide topic named secrets. Topics: browsing, forms, research, downloads, purchases-and-messages, troubleshooting, cli.")])
        #expect(unknown.code == "invalidArguments")
        #expect(AgentHarness.guideResult(arguments: ["topic": 3]).content == [.text("topic must be a string. Topics: browsing, forms, research, downloads, purchases-and-messages, troubleshooting, cli.")])
        #expect(AgentHarness.guideResult(arguments: ["topic": "forms", "tab": "t1"]).status == .error)
        // The result travels as the control protocol's tools/call result.
        let decoded = try AgentJSON(encoding: AgentHarness.guideResult(arguments: ["topic": "forms"])).decode(as: AgentToolResult.self)
        #expect(decoded.content == [.text(AgentHarness.text(for: .forms))])
    }
}
