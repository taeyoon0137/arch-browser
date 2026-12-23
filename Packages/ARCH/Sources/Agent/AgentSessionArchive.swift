// The conversations of the sessions the user started in Arch, kept on disk after each turn so that the panel lists them and reopens them after Arch quits (docs/agents.md, Earlier conversations).
// A file holds the title, Persona / Space, mode, model, and the transcript's messages, replies, steps, notices, and errors; deleting the session deletes it. Sessions an outside client started are not kept.
import AgentControl
import AI
import Foundation

/// A session's conversation as Arch keeps it.
public struct AgentSavedSession: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var personaID: UUID
    public var spaceID: UUID
    public var mode: AgentAccessLevel
    /// The tabs the session reached; nil in a conversation an earlier build kept, which reopens with Settings' range.
    public var tabRange: AgentTabRange? = nil
    public var model: AIModelRef?
    /// Nil in older conversations and when the model's default effort was selected.
    public var effort: String? = nil
    /// True only for a conversation the composer's feature request started; nil otherwise, so ordinary conversations record nothing extra.
    public var isFeatureRequest: Bool? = nil
    public var createdAt: Date
    public var updatedAt: Date
    /// When the user archived the conversation; nil while it is in the list of conversations.
    public var archivedAt: Date?
    var items: [Item]

    /// One transcript item, without what only the running session holds: an error's action and the pages a turn read.
    struct Item: Codable, Equatable, Sendable {
        var id: UUID
        var date: Date
        var kind: String
        var text: String?
        var tool: String?
        var tabHandle: String?
        var status: AgentResultStatus?
        var model: AIModelRef?
        var usage: AIUsage?
        /// An `ask_user` step's question and the user's answer (`AgentStepQuestion`); nil for other items and in conversations an earlier build kept.
        var question: String?
        var answer: String?

        init(_ item: AgentTranscriptItem) {
            id = item.id
            date = item.date
            switch item.kind {
            case .user(let text): kind = "user"; self.text = text
            case .reply(let text): kind = "reply"; self.text = text
            case .thinking(let text): kind = "thinking"; self.text = text
            case .notice(let text): kind = "notice"; self.text = text
            case .error(let text, _): kind = "error"; self.text = text
            case .step(let step): kind = "step"; text = step.sentence; tool = step.tool; tabHandle = step.tabHandle; status = step.status
                question = step.question?.text; answer = step.question?.answer
            case .turnFooter(let model, let usage): kind = "turnFooter"; self.model = model; self.usage = usage
            }
        }

        /// The item as the transcript shows it, or nil for a kind this version does not know.
        var transcriptItem: AgentTranscriptItem? {
            let kind: AgentTranscriptItem.Kind
            switch self.kind {
            case "user": kind = .user(text ?? "")
            case "reply": kind = .reply(text ?? "")
            case "thinking": kind = .thinking(text ?? "")
            case "notice": kind = .notice(text ?? "")
            case "error": kind = .error(text ?? "", nil)
            case "step": kind = .step(AgentStep(tool: tool ?? "", sentence: text ?? "", tabHandle: tabHandle, tabID: nil, status: status ?? .ok,
                                                question: question.map { AgentStepQuestion(text: $0, answer: answer) }))
            case "turnFooter": kind = .turnFooter(model: model, usage: usage)
            default: return nil
            }
            return AgentTranscriptItem(id: id, date: date, kind: kind)
        }
    }

    /// Whether the title, a message, a reply, or the user's answer to a card contains every word of `query`, ignoring case and accents.
    func matches(_ query: String) -> Bool {
        AgentSavedSession.text(title, items.compactMap { $0.kind == "user" || $0.kind == "reply" ? $0.text : $0.answer }, contains: query)
    }

    static func text(_ title: String, _ texts: [String], contains query: String) -> Bool {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return true }
        let haystack = ([title] + texts).joined(separator: "\n")
        return words.allSatisfy { haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// The transcript as the panel shows it.
    var transcriptItems: [AgentTranscriptItem] { items.compactMap(\.transcriptItem) }

    /// The messages and replies so far, for the first message after the session reopens, since the model's own conversation did not outlive Arch.
    var earlierConversation: String? {
        Self.earlierConversation(transcriptItems, context: "which Arch reopened after it quit, without tool results. Your agent tabs and tab handles from then are gone; continue from it.")
    }

    /// The messages, replies, answers to cards, and Arch's notices in `items` for a runner that did not hold them, with `context` after "The conversation so far in this session,".
    static func earlierConversation(_ items: [AgentTranscriptItem], context: String) -> String? {
        let lines = items.compactMap { item -> String? in
            switch item.kind {
            case .user(let text): return "User: \(text)"
            case .reply(let text): return "Agent: \(text)"
            case .notice(let text): return "Arch: \(text)"
            case .step(let step):
                guard let question = step.question, let answer = question.answer else { return nil }
                return "Agent asked: \(question.text)\nUser: \(answer)"
            default: return nil
            }
        }
        guard !lines.isEmpty else { return nil }
        return "<earlier-conversation>\nThe conversation so far in this session, \(context)\n\n"
            + lines.joined(separator: "\n\n") + "\n</earlier-conversation>\n\n"
    }
}

/// The folder of kept conversations, one JSON file per session, readable only by the user.
final class AgentSessionArchive {
    let folder: URL
    private let queue = DispatchQueue(label: "xyz.taeyoon.arch.agent-sessions", qos: .utility)

    init(folder: URL) {
        self.folder = folder
    }

    /// Every kept conversation, newest first; a file that does not read is skipped.
    func load() -> [AgentSavedSession] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(AgentSavedSession.self, from: Data(contentsOf: $0)) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func save(_ session: AgentSavedSession) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(session) else { return }
        let folder = folder, file = file(session.id)
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? data.write(to: file, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    func remove(_ id: UUID) {
        let file = file(id)
        queue.async { try? FileManager.default.removeItem(at: file) }
    }

    /// Waits for queued writes, as quitting needs.
    func finishWrites() {
        queue.sync {}
    }

    func mayExist(_ id: UUID) -> Bool {
        do { return try file(id).checkResourceIsReachable() }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return false }
        catch { return true }
    }

    private func file(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString + ".json")
    }
}
