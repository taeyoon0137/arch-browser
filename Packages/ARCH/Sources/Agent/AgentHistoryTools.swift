// History, download, and agent session tools (docs/agents.md, Tools ▸ History and downloads): an agent reads and deletes a Persona's history, acts on the downloads of the Personas its tab range reaches, and renames, stops, archives, and deletes Arch's other agent sessions, through the calls the library, History ▸ Clear History, the downloads list, and the agent panel make for the user.
// The mode alone decides each change: Read Only does not offer the changes and refuses a call, Ask Before Acting asks once on the change's card, and Act in Agent Tabs and Always Allow change at once. In-app sessions read history in every mode; an outside client's or a plugin's grant reads and deletes it only with its history scope. No tool changes a session's mode or tab range, which are the user's two settings for it.
import AgentControl
import Foundation

/// A page of a Persona's history.
public struct AgentHistoryEntry: Equatable, Sendable {
    public var url: URL
    public var title: String
    public var visitCount: Int
    public var lastVisit: Date

    public init(url: URL, title: String, visitCount: Int, lastVisit: Date) {
        self.url = url
        self.title = title
        self.visitCount = visitCount
        self.lastVisit = lastVisit
    }
}

/// A download of the downloads list.
public struct AgentDownloadEntry: Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var path: URL?
    public var source: URL
    /// `inProgress`, `paused`, `completed`, `cancelled`, or `failed`.
    public var state: String
    public var completedBytes: Int64
    public var totalBytes: Int64
    public var personaID: UUID
    /// What its row offers now, by `control_download`'s action names.
    public var actions: [String]

    public init(id: UUID, name: String, path: URL?, source: URL, state: String, completedBytes: Int64, totalBytes: Int64, personaID: UUID, actions: [String]) {
        self.id = id
        self.name = name
        self.path = path
        self.source = source
        self.state = state
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.personaID = personaID
        self.actions = actions
    }
}

/// What `control_download` does.
public enum AgentDownloadAction: String, Sendable {
    case pause, resume, retry, cancel, remove, open, reveal
    case restoreOriginalName = "restore_original_name"
}

/// The browser's side of the history and download tools.
@MainActor public protocol AgentHistoryHost: AnyObject {
    /// The Persona's history, newest first, whose title or address contains `query`.
    func historyEntries(inPersona personaID: UUID, matching query: String, limit: Int, offset: Int) async -> [AgentHistoryEntry]
    func removeHistory(_ url: URL, inPersona personaID: UUID)
    /// Clears `last_hour`, `today`, `today_and_yesterday`, or `all` of the Persona's history, as History ▸ Clear History… does.
    func clearHistory(_ range: String, inPersona personaID: UUID)
    /// The downloads of these Personas in the downloads list's order.
    func downloads(inPersonas personaIDs: Set<UUID>) -> [AgentDownloadEntry]
    /// Nil when the action ran, otherwise why it did not.
    func controlDownload(_ id: UUID, _ action: AgentDownloadAction) -> String?
    /// Removes the finished downloads of these Personas from the list and returns how many.
    func clearFinishedDownloads(inPersonas personaIDs: Set<UUID>) -> Int
}

extension AgentToolHost {
    /// The session tools, which the service runs (`AgentService.manageSession`), since only it holds the sessions.
    static let sessionManageToolNames: Set<String> = ["list_conversations", "rename_session", "stop_session", "archive_session", "delete_session"]

    func historyTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        if Self.sessionManageToolNames.contains(name) { return Self.notAvailable("Only sessions in Arch manage agent sessions.") }
        guard let history = host as? AgentHistoryHost else { return Self.notAvailable("This build of Arch cannot reach its history and downloads.") }
        switch name {
        case "read_history", "delete_history_entry", "clear_history":
            // An outside client's or a plugin's grant reaches history through its history scope; an in-app session follows its mode and tab range alone.
            if client.session == nil, !client.scopes.searchHistory {
                return Outcome(result: AgentToolResult(status: .refused, code: "historyScope", text: "\(name) needs the history scope, which the user gives on Arch's grant sheet."))
            }
            guard case .value(let persona) = appPersona(arguments["persona"], client, required: false) else { return Self.personaNotReached(arguments["persona"]) }
            if name == "read_history" { return await readHistory(arguments, persona: persona, history, client) }
            let sentence: String, shown: String, done: String
            if name == "delete_history_entry" {
                let address = arguments["url"]?.stringValue ?? ""
                guard URL(string: address) != nil else { return Self.error("invalidArguments", "delete_history_entry needs a page's address from read_history.") }
                sentence = "Delete \(address) from the history of \u{201C}\(persona.name)\u{201D}"
                shown = localized("Delete \(address) from the history of \u{201C}\(persona.name)\u{201D}")
                done = "Deleted the page from the history of \u{201C}\(persona.name)\u{201D}."
            } else {
                let range = arguments["range"]?.stringValue ?? ""
                let words = ["last_hour": "the last hour", "today": "today", "today_and_yesterday": "today and yesterday", "all": "all"][range] ?? range
                sentence = "Clear \(words) of the history of \u{201C}\(persona.name)\u{201D}"
                shown = switch range {
                case "last_hour": localized("Clear the last hour of the history of \u{201C}\(persona.name)\u{201D}")
                case "today": localized("Clear today's history of \u{201C}\(persona.name)\u{201D}")
                case "today_and_yesterday": localized("Clear today's and yesterday's history of \u{201C}\(persona.name)\u{201D}")
                default: localized("Clear all history of \u{201C}\(persona.name)\u{201D}")
                }
                done = "Cleared \(words) of the history of \u{201C}\(persona.name)\u{201D}."
            }
            let decision: AgentActivityEntry.Decision?
            switch await approveAppChange(client, sentence: sentence, shown: shown, box: box) {
            case .refused(let outcome): return outcome
            case .allowed(let answer): decision = answer
            }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            if name == "delete_history_entry", let url = arguments["url"]?.stringValue.flatMap(URL.init(string:)) {
                var offset = 0
                while true {
                    let entries = await history.historyEntries(inPersona: persona.id, matching: url.absoluteString, limit: 200, offset: offset)
                    guard !Task.isCancelled, client.isCurrent, allowedPersonas(for: client).contains(where: { $0.id == persona.id }) else { return Self.ended }
                    if entries.contains(where: { $0.url.absoluteString == url.absoluteString }) { break }
                    guard entries.count == 200 else {
                        return Outcome(result: AgentToolResult(status: .error, code: "notFound", text: "No history entry has that exact address."), step: sentence, shownStep: shown, decision: decision)
                    }
                    offset += entries.count
                }
                history.removeHistory(url, inPersona: persona.id)
            } else {
                history.clearHistory(arguments["range"]?.stringValue ?? "", inPersona: persona.id)
            }
            return Outcome(result: AgentToolResult(status: .ok, text: done), step: sentence, shownStep: shown, decision: decision)
        case "list_all_downloads":
            return Outcome(result: listAllDownloads(history, client, state: state))
        case "control_download", "clear_finished_downloads":
            let personaIDs = downloadPersonaIDs(client)
            var entry: AgentDownloadEntry?
            var action: AgentDownloadAction?
            let sentence: String, shown: String
            if name == "control_download" {
                guard let id = arguments["download"]?.stringValue.flatMap({ state.handles.downloads.id(for: $0) }),
                      let found = history.downloads(inPersonas: personaIDs).first(where: { $0.id == id }) else {
                    return Self.error("downloadNotFound", "No download of the tab range has the handle \(arguments["download"]?.stringValue ?? ""). Call list_all_downloads for the handles.")
                }
                guard let chosen = AgentDownloadAction(rawValue: arguments["action"]?.stringValue ?? ""), found.actions.contains(chosen.rawValue) else {
                    return Self.error("notAvailable", "The download offers \(found.actions.isEmpty ? "no action" : found.actions.joined(separator: ", ")) now.")
                }
                entry = found
                action = chosen
                let file = Self.oneLine(found.name)
                sentence = "\(chosen.rawValue.replacingOccurrences(of: "_", with: " ").capitalizedFirst) the download \u{201C}\(file)\u{201D}"
                shown = switch chosen {
                case .pause: localized("Pause the download \u{201C}\(file)\u{201D}")
                case .resume: localized("Resume the download \u{201C}\(file)\u{201D}")
                case .retry: localized("Retry the download \u{201C}\(file)\u{201D}")
                case .cancel: localized("Cancel the download \u{201C}\(file)\u{201D}")
                case .remove: localized("Remove the download \u{201C}\(file)\u{201D} from the list")
                case .restoreOriginalName: localized("Restore the original name of \u{201C}\(file)\u{201D}")
                case .open: localized("Open the downloaded file \u{201C}\(file)\u{201D}")
                case .reveal: localized("Show the downloaded file \u{201C}\(file)\u{201D} in the Finder")
                }
            } else {
                sentence = "Clear the finished downloads from the list"
                shown = localized("Clear the finished downloads from the list")
            }
            let decision: AgentActivityEntry.Decision?
            switch await approveAppChange(client, sentence: sentence, shown: shown, box: box) {
            case .refused(let outcome): return outcome
            case .allowed(let answer): decision = answer
            }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            if let entry, let action {
                if let problem = history.controlDownload(entry.id, action) {
                    return Outcome(result: AgentToolResult(status: .refused, code: "notChanged", text: "Arch could not do it: \(problem)"), step: sentence, shownStep: shown, decision: decision)
                }
                return Outcome(result: AgentToolResult(status: .ok, text: "Done: \(action.rawValue) on \u{201C}\(Self.oneLine(entry.name))\u{201D}."), step: sentence, shownStep: shown, decision: decision)
            }
            let count = history.clearFinishedDownloads(inPersonas: personaIDs)
            return Outcome(result: AgentToolResult(status: .ok, text: count == 1 ? "Removed 1 finished download from the list." : "Removed \(count) finished downloads from the list."),
                           step: sentence, shownStep: shown, decision: decision)
        default:
            return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
    }

    private func readHistory(_ arguments: [String: AgentJSON], persona: AgentPersonaInfo, _ history: AgentHistoryHost, _ client: AgentToolClient) async -> Outcome {
        let query = (arguments["query"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let limit = arguments["limit"].flatMap(Self.integer) ?? 50
        let offset = arguments["offset"].flatMap(Self.integer) ?? 0
        let entries = await history.historyEntries(inPersona: persona.id, matching: query, limit: limit, offset: offset)
        guard !Task.isCancelled, client.isCurrent, allowedPersonas(for: client).contains(where: { $0.id == persona.id }) else { return Self.ended }
        let formatter = ISO8601DateFormatter()
        var lines: [String] = []
        var rows: [AgentJSON] = []
        for entry in entries {
            let time = formatter.string(from: entry.lastVisit)
            lines.append("\(time)  \(Self.oneLine(entry.title))  \(entry.url.absoluteString)  \(entry.visitCount == 1 ? "1 visit" : "\(entry.visitCount) visits")")
            rows.append(["url": .string(entry.url.absoluteString), "title": .string(entry.title), "visits": .number(Double(entry.visitCount)), "lastVisit": .string(time)])
        }
        let matching = query.isEmpty ? "" : " matching \u{201C}\(query)\u{201D}"
        let wrapped = lines.map { AgentUntrusted.wrap($0, url: nil) }
        let title = "History of \u{201C}\(persona.name)\u{201D}\(matching)"
        func summary(_ count: Int, more: Bool) -> String {
            guard !entries.isEmpty else { return "No history pages\(matching) in \u{201C}\(persona.name)\u{201D} from offset \(offset)." }
            let text = "\(title), pages \(offset) to \(offset + count - 1), newest first."
            return more ? text + " More may follow: call read_history with offset \(offset + count)." : text
        }
        // Reserve the continuation line before fitting rows so the final offset always fits.
        let header = summary(entries.count, more: true)
        var list = Self.fitted(header, wrapped, rows, noun: "history page")
        let count = list.rows.count
        guard count > 0 || entries.isEmpty else { return Self.error("resultTooLarge", "The history entry exceeds the result size.") }
        list.text = summary(count, more: count < entries.count || entries.count == limit) + String(list.text.dropFirst(header.count))
        var structured: [String: AgentJSON] = ["persona": .string(persona.name), "offset": .number(Double(offset)), "pages": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return Outcome(result: AgentToolResult(status: .ok, text: list.text, structured: .object(structured)))
    }

    /// The Personas whose downloads the client reaches: those of its tab range, and a private window's session's own private session.
    private func downloadPersonaIDs(_ client: AgentToolClient) -> Set<UUID> {
        Set(allowedPersonas(for: client).map(\.id) + [client.privateSessionID].compactMap { $0 })
    }

    private func listAllDownloads(_ history: AgentHistoryHost, _ client: AgentToolClient, state: AgentGrantState) -> AgentToolResult {
        let personas = allowedPersonas(for: client)
        let names = Dictionary(personas.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let downloads = history.downloads(inPersonas: downloadPersonaIDs(client))
        guard !downloads.isEmpty else { return AgentToolResult(status: .ok, text: "The downloads list of the tab range is empty.", structured: ["downloads": []]) }
        var lines: [String] = []
        var rows: [AgentJSON] = []
        for download in downloads {
            let handle = state.handles.downloads.handle(for: download.id)
            let size = download.totalBytes > 0 ? download.totalBytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US"))) : "size unknown"
            let persona = names[download.personaID] ?? ""
            lines.append("\(handle) \(Self.oneLine(download.name))  \(download.state)  \(size)  \(download.path?.path ?? "no file yet")  from \(download.source.absoluteString)  in \(persona); can \(download.actions.joined(separator: ", "))")
            rows.append(["download": .string(handle), "name": .string(download.name), "path": download.path.map { .string($0.path) } ?? .null, "url": .string(download.source.absoluteString),
                         "state": .string(download.state), "completedBytes": .number(Double(download.completedBytes)), "totalBytes": .number(Double(download.totalBytes)),
                         "persona": .string(persona), "actions": .array(download.actions.map(AgentJSON.string))])
        }
        let summary = downloads.count == 1 ? "1 download." : "\(downloads.count) downloads."
        let list = Self.fitted(summary, lines.map { AgentUntrusted.wrap($0, url: nil) }, rows, noun: "download")
        var structured: [String: AgentJSON] = ["downloads": .array(list.rows)]
        if let limits = list.limits { structured["limits"] = limits }
        return AgentToolResult(status: .ok, text: list.text, structured: .object(structured))
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

// MARK: Agent sessions

extension AgentService {
    /// Runs a session tool for an in-app session: its conversations list in every mode, and the session's mode decides each change to another session of a Persona its tab range reaches, or of its own private window. The session itself follows its mode the same way: its own stop, archive, or delete runs once its turn ends, after the call's result went to the model.
    func manageSession(_ call: AgentToolCall, in current: AgentSession, toolHost: AgentToolHost, searchesHistory: Bool) async -> AgentToolHost.Outcome {
        guard let tool = AgentToolCatalog.tool(named: call.name) else { return AgentToolHost.error("unknownTool", "Arch has no tool named \(call.name).") }
        if let problem = AgentToolHost.problem(with: call.arguments, for: tool) { return AgentToolHost.error("invalidArguments", problem) }
        let client = AgentToolClient(session: current, searchesHistory: searchesHistory)
        let personaIDs = Set(toolHost.allowedPersonas(for: client).map(\.id))
        if call.name == "list_conversations" {
            return AgentToolHost.Outcome(result: listConversations(archived: call.arguments["archived"] == .bool(true), personaIDs: personaIDs, besides: current))
        }
        // The target: an open session, or a kept conversation, of a Persona of the range, or of the same private window.
        guard let text = call.arguments["session"]?.stringValue, let id = UUID(uuidString: text) else {
            return AgentToolHost.error("sessionNotFound", "No session has that id. Call list_sessions or list_conversations.")
        }
        let open = session(withID: id)
        let kept = savedSessions.first { $0.id == id }
        let reached: Bool
        if let open {
            reached = open.isPrivate ? Self.mayRead(open, from: current) : personaIDs.contains(open.personaID)
        } else if let kept {
            reached = personaIDs.contains(kept.personaID)
        } else {
            return AgentToolHost.error("sessionNotFound", "No session has that id. Call list_sessions or list_conversations.")
        }
        guard reached else { return AgentToolHost.Outcome(result: AgentToolHost.refusal(.p17, "This session belongs to a Persona outside the session's tab range.")) }
        let title = open?.title ?? kept?.title ?? ""
        let isOwn = id == current.id && call.name != "rename_session"
        let sentence: String, shown: String, done: String
        switch call.name {
        case "rename_session":
            let name = AgentToolHost.appName(call.arguments["name"])
            guard !name.isEmpty else { return AgentToolHost.error("invalidArguments", "rename_session needs a name that is not empty.") }
            sentence = "Rename the session \u{201C}\(title)\u{201D} to \u{201C}\(name)\u{201D}"
            shown = localized("Rename the session \u{201C}\(title)\u{201D} to \u{201C}\(name)\u{201D}")
            done = "Renamed the session to \u{201C}\(name)\u{201D}."
        case "stop_session":
            guard let open, !open.hasEnded else { return AgentToolHost.error("notAvailable", "The session is not open, so it has no turn to stop.") }
            sentence = "Stop the session \u{201C}\(title)\u{201D}"
            shown = localized("Stop the session \u{201C}\(title)\u{201D}")
            done = open.isTurnRunning ? "Stopped the session's turn." : "The session had no running turn; its queued messages went."
        case "archive_session":
            let archiving = call.arguments["archived"] == .bool(true)
            if archiving, open?.isPrivate == true { return AgentToolHost.error("notAvailable", "A private window's session is never kept, so it has nothing to archive.") }
            if !archiving, kept?.archivedAt == nil { return AgentToolHost.error("notAvailable", "The conversation is not archived.") }
            sentence = archiving ? "Archive the session \u{201C}\(title)\u{201D}" : "Move the session \u{201C}\(title)\u{201D} back from the archive"
            shown = archiving ? localized("Archive the session \u{201C}\(title)\u{201D}") : localized("Move the session \u{201C}\(title)\u{201D} back from the archive")
            done = archiving ? "Archived the session; its conversation is in the archived list." : "Moved the conversation back to the list."
        default:
            sentence = "Delete the session \u{201C}\(title)\u{201D}"
            shown = localized("Delete the session \u{201C}\(title)\u{201D}")
            done = "Deleted the session and its conversation."
        }
        let box = AgentCallBox(connectionID: nil, callID: nil)
        let decision: AgentActivityEntry.Decision?
        switch await toolHost.approveAppChange(client, sentence: sentence, shown: shown, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        guard !Task.isCancelled, client.isCurrent else { return AgentToolHost.ended }
        if isOwn {
            // The session's own stop, archive, or delete waits for its turn to end, so that the result reaches the model and no call of the turn is cut off.
            let name = call.name, archiving = call.arguments["archived"] == .bool(true)
            current.whenTurnEnds { [weak self] in
                guard let self else { return }
                switch name {
                case "stop_session": self.session(withID: id)?.stop()
                case "archive_session": Task { if archiving { await self.archiveConversation(id) } else { self.unarchiveConversation(id) } }
                default: Task { await self.deleteSession(id) }
                }
            }
            let later = call.name == "stop_session" ? "This session stops once your turn ends: its queued messages go, and the user's next message continues it. End your turn now."
                : call.name == "delete_session" ? "This session and its conversation are deleted once your turn ends. End your turn now."
                : "This session is archived once your turn ends. End your turn now."
            return AgentToolHost.Outcome(result: AgentToolResult(status: .ok, text: later), step: sentence, shownStep: shown, decision: decision)
        }
        switch call.name {
        case "rename_session": renameConversation(id, to: AgentToolHost.appName(call.arguments["name"]))
        case "stop_session": session(withID: id)?.stop()
        case "archive_session":
            if call.arguments["archived"] == .bool(true) { await archiveConversation(id) } else { unarchiveConversation(id) }
        default: await deleteSession(id)
        }
        return AgentToolHost.Outcome(result: AgentToolResult(status: .ok, text: done), step: sentence, shownStep: shown, decision: decision)
    }

    /// The conversations of the reached Personas, as the agent panel's list shows them, without the calling session.
    private func listConversations(archived: Bool, personaIDs: Set<UUID>, besides current: AgentSession) -> AgentToolResult {
        let formatter = ISO8601DateFormatter()
        let names = Dictionary(host.personas.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var lines: [String] = []
        var rows: [AgentJSON] = []
        for persona in host.personas where personaIDs.contains(persona.id) {
            for row in conversations(in: persona.id, archived: archived) where row.id != current.id {
                let date = formatter.string(from: row.date)
                let state = row.isRunning ? "running" : row.isOpen ? "open" : archived ? "archived" : "kept"
                lines.append("\(row.id.uuidString)  \(AgentToolHost.oneLine(row.title))  \(date)  \(state)  \(names[persona.id] ?? "")")
                rows.append(["id": .string(row.id.uuidString), "title": .string(row.title), "date": .string(date), "state": .string(state), "persona": .string(names[persona.id] ?? "")])
            }
        }
        let summary = rows.isEmpty ? (archived ? "No archived conversations." : "No other conversations.") : "\(rows.count) \(archived ? "archived conversations" : "conversations"), newest first per Persona."
        return AgentToolResult(status: .ok, text: ([summary] + lines).joined(separator: "\n"), structured: ["conversations": .array(rows)])
    }
}
