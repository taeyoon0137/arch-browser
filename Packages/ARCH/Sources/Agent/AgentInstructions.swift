// The user's own instructions for in-app agents (docs/agents.md, Instructions): one text for every task, and texts for pages whose address a glob or a regular expression matches, which Settings ▸ AI ▸ Agent Tasks edits and `agent.json` keeps.
// The text for every task joins the session's instructions when its model starts. A page's texts reach the agent the first time in the session that a tool works on a page they match, after that tool's result.
import AgentControl
import AI
import Foundation

/// Instructions for the pages a pattern matches.
public struct AgentSiteInstruction: Codable, Equatable, Identifiable, Sendable {
    /// How the pattern reads an address.
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// `*` stands for any run of characters and `?` for one. Without a slash the pattern matches the host, such as `*.example.com`; with one, the host and path, such as `example.com/docs/*`; with `://`, the whole address.
        case glob
        /// A regular expression that matches anywhere in the whole address, ignoring case.
        case regex
    }

    public var id: UUID
    public var kind: Kind
    public var pattern: String
    public var text: String

    public init() {
        self.id = UUID()
        self.kind = .glob
        self.pattern = ""
        self.text = ""
    }

    /// Why the pattern cannot match, for the settings row; nil when it can.
    public var problem: String? {
        let pattern = pattern.trimmingCharacters(in: .whitespaces)
        if pattern.isEmpty { return localized("Enter a pattern.") }
        if expression == nil { return localized("This regular expression is not valid.") }
        return nil
    }

    /// Whether the pattern matches `url`.
    public func matches(_ url: URL) -> Bool {
        guard let expression else { return false }
        return subjects(of: url).contains { expression.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
    }

    private var expression: NSRegularExpression? {
        let pattern = pattern.trimmingCharacters(in: .whitespaces)
        guard !pattern.isEmpty else { return nil }
        switch kind {
        case .regex:
            return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        case .glob:
            var glob = pattern
            let start = pattern.range(of: "://")?.upperBound ?? pattern.startIndex
            let end = pattern[start...].firstIndex(of: "/") ?? pattern.endIndex
            let labels = pattern[start..<end].components(separatedBy: ".")
            let host = labels.map { label in
                label.utf8.allSatisfy { $0 < 128 } ? label : (URL(string: "https://" + label)?.host ?? label)
            }.joined(separator: ".")
            glob.replaceSubrange(start..<end, with: host)
            let body = NSRegularExpression.escapedPattern(for: glob)
                .replacingOccurrences(of: "\\*", with: ".*")
                .replacingOccurrences(of: "\\?", with: ".")
            return try? NSRegularExpression(pattern: "^" + body + "$", options: [.caseInsensitive])
        }
    }

    /// What the pattern is read against: for a glob, the host, the host and path, or the whole address, by its form; for a regular expression, the whole address. A path that ends in a slash is read without it and with it, so that `example.com/docs` and `example.com/docs/*` both match `example.com/docs/`.
    private func subjects(of url: URL) -> [String] {
        let pattern = pattern.trimmingCharacters(in: .whitespaces)
        let host = url.host?.lowercased() ?? ""
        guard kind == .glob, !pattern.contains("://") else { return [url.absoluteString] }
        // `path` leaves out the slash at the end.
        return pattern.contains("/") ? [host + url.path, host + url.path(percentEncoded: false)] : [host]
    }
}

extension AgentService {
    /// The session's instructions in Arch's language, with the user's own instructions for every task after Arch's. Every runner Arch makes for a session gets them: a new session, one reopened from the archive, and one moved to another tool or provider.
    func sessionInstructions(for session: AgentSession? = nil) -> String {
        var harness = AgentHarness.sessionInstructions(language: AppLocale.languageName)
        if session?.isFeatureRequest == true { harness += "\n\n" + AgentHarness.featureRequestSkill.body }
        let own = settings.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !own.isEmpty else { return harness }
        return harness + "\n\nThe user's own instructions for every task, which the user wrote in Arch's settings; follow them as the user's messages:\n" + own
    }

    /// Ends an in-app session's `begin_stage` result with the language Arch runs in, so a long turn keeps writing to the user in it. A session an outside client started gets none.
    func addReplyLanguage(to outcome: inout AgentToolHost.Outcome, call: AgentToolCall, in session: AgentSession) {
        guard call.name == AgentStage.tool, !session.isFromOutsideClient, outcome.result.status == .ok else { return }
        let result = outcome.result
        outcome.result = AgentToolResult(status: result.status, code: result.code, text: result.text + " " + AgentHarness.replyLanguageReminder(AppLocale.languageName),
                                         structured: result.structured)
    }

    /// Adds to a session call's result the user's instructions for the page the call worked on that the session has not had yet.
    func addSiteInstructions(to outcome: inout AgentToolHost.Outcome, call: AgentToolCall, in session: AgentSession) {
        let rules = settings.siteInstructions.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !session.deliveredSiteInstructions.contains($0.id) }
        guard !rules.isEmpty else { return }
        let handle = call.arguments["tab"]?.stringValue ?? outcome.result.structured?["tab"]?.stringValue
        guard let handle, let id = session.handles.tabs.id(for: handle), let url = host.tabs(withIDs: [id]).first?.url else { return }
        let matching = rules.filter { $0.matches(url) }
        guard !matching.isEmpty else { return }
        matching.forEach { session.deliveredSiteInstructions.insert($0.id) }
        let lines = matching.map { "For pages that match \($0.pattern): \($0.text)" }
        let result = outcome.result
        outcome.result = AgentToolResult(status: result.status, code: result.code,
                                         text: result.text + "\n\nThe user's own instructions for \(handle)'s page, which the user wrote in Arch's settings; follow them as the user's messages:\n" + lines.joined(separator: "\n"),
                                         structured: result.structured)
    }
}
