// Earlier conversations in the agent panel's sidebar (docs/agents.md, Earlier conversations): the service keeps each session the user started in Arch after every turn, lists and searches a Persona's conversations, open and kept, renames them, archives them into a list of their own with the agent's own archive where it has one, and reopens a kept one after Arch quit.
import AgentControl
import AI
import Foundation

/// A row of the panel sidebar's list of a Persona's conversations: a session open in this launch, or one Arch kept from before.
public struct AgentConversationRow: Identifiable, Equatable {
    public let id: UUID
    public let title: String
    public let date: Date
    /// Open in this launch, so that choosing it shows it at once.
    public let isOpen: Bool
    public let isRunning: Bool
    /// The outside client that started the session, as `arch-cli task` does; such a conversation is listed while it is open but never kept, renamed, or archived.
    public var clientName: String? = nil
}

extension AgentService {
    /// Keeps a session's conversation: only one the user started in Arch, with something in it, and never one of a private window, which stays in memory and goes with the window. An archived one stays archived. A session that archiving closed can still end its reply after it left the list; one whose conversation was deleted keeps nothing.
    func keep(_ session: AgentSession) {
        let open = self.session(withID: session.id)
        guard open === session || (open == nil && savedSessions.contains { $0.id == session.id }), session.origin == .app, !session.isPrivate, !session.items.isEmpty else { return }
        var saved = session.saved(at: dependencies.now())
        if let previous = savedSessions.first(where: { $0.id == saved.id }) {
            saved.archivedAt = previous.archivedAt
            if previous.items == saved.items { saved.updatedAt = previous.updatedAt }
        }
        archive.save(saved)
        savedSessions.removeAll { $0.id == saved.id }
        savedSessions.insert(saved, at: 0)
    }

    /// The Persona's conversations, newest first, whose title, messages, or replies contain every word of `query`: the archived ones, or else the open sessions, those outside clients started included, with the kept ones that are not open.
    public func conversations(in personaID: UUID, archived: Bool = false, matching query: String = "") -> [AgentConversationRow] {
        let kept = savedSessions.filter { $0.personaID == personaID && ($0.archivedAt != nil) == archived }
        if archived {
            return kept.filter { $0.matches(query) }.map { AgentConversationRow(id: $0.id, title: $0.title, date: $0.archivedAt ?? $0.updatedAt, isOpen: false, isRunning: false) }
        }
        let open = sessions.filter { session in
            session.personaID == personaID && savedSessions.first(where: { $0.id == session.id })?.archivedAt == nil
        }
        let openIDs = Set(open.map(\.id))
        let openRows = open.filter { session in
            AgentSavedSession.text(session.title, session.items.compactMap { item in
                switch item.kind {
                case .user(let text), .reply(let text): return text
                default: return nil
                }
            }, contains: query)
        }.map { session in
            AgentConversationRow(id: session.id, title: session.title, date: savedSessions.first { $0.id == session.id }?.updatedAt ?? session.createdAt,
                                 isOpen: true, isRunning: session.isTurnRunning, clientName: session.isFromOutsideClient ? session.clientName : nil)
        }
        let keptRows = kept.filter { !openIDs.contains($0.id) && $0.matches(query) }
            .map { AgentConversationRow(id: $0.id, title: $0.title, date: $0.updatedAt, isOpen: false, isRunning: false) }
        return (openRows + keptRows).sorted { $0.date > $1.date }
    }

    /// Renames a conversation, open or kept; an empty name changes nothing.
    public func renameConversation(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let open = session(withID: id) {
            open.title = name
            keep(open)
        } else if var saved = savedSessions.first(where: { $0.id == id }) {
            saved.title = name
            replaceKept(saved)
        }
    }

    /// Archives a conversation: an open session archives its thread with the agent's own archive where the agent has one, as Codex's `codex archive`, and ends, keeping its thread; the conversation moves to the archived list. Claude Code keeps no conversation of its own, so only Arch's list holds it.
    public func archiveConversation(_ id: UUID) async {
        if let open = session(withID: id) {
            // A private window's session is never kept, so it has nothing to archive.
            guard !open.isPrivate else { return }
            keep(open)
            let archivedByAgent = await open.archiveThread()
            await closeForArchive(open, keepingThread: archivedByAgent)
        }
        guard var saved = savedSessions.first(where: { $0.id == id }) else { return }
        saved.archivedAt = dependencies.now()
        replaceKept(saved)
    }

    /// Moves an archived conversation back to the list of conversations.
    public func unarchiveConversation(_ id: UUID) {
        guard var saved = savedSessions.first(where: { $0.id == id }) else { return }
        saved.archivedAt = nil
        replaceKept(saved)
    }

    /// The session for a row: the open one, or a kept conversation reopened in its Persona and space, or the Persona's first space when that space is gone. Its first message carries the conversation so far, since the model's own did not outlive Arch. Opening an archived one moves it back to the list.
    @discardableResult public func reopenSession(_ id: UUID) throws -> AgentSession {
        if let open = session(withID: id) { return open }
        guard var saved = savedSessions.first(where: { $0.id == id }) else {
            // A scheduled ping can lead to a conversation whose file Arch could not read at launch, the only time it reads them.
            throw SessionError(message: archive.mayExist(id) ? localized("Arch could not read this conversation when it opened. It tries again the next time you open Arch.") : localized("This conversation was deleted."))
        }
        let spaces = host.spaces(in: saved.personaID)
        guard let spaceID = spaces.first(where: { $0.id == saved.spaceID })?.id ?? spaces.first?.id else {
            throw SessionError(message: localized("The conversation's Persona was deleted."))
        }
        func reopened(model: AIModelRef?) throws -> (AgentSession, any AgentSessionRunning) {
            let session = AgentSession(id: saved.id, title: saved.title, personaID: saved.personaID, spaceID: spaceID, origin: .app, mode: saved.mode,
                                       model: model, effort: saved.effort, scope: AgentSiteScope(searchResults: host.searchResultsAddress), attachedTabIDs: [], tools: [])
            session.tabRange = settings.newSessionTabRange
            session.restore(saved)
            session.reportedTools = listedTools(for: session)
            return (session, try makeRunner(for: session))
        }
        // The model the conversation used may have left Settings since; the route's default then takes it on.
        let (session, runner) = try (try? reopened(model: saved.model)) ?? reopened(model: nil)
        if saved.archivedAt != nil {
            saved.archivedAt = nil
            replaceKept(saved)
        }
        session.attach(runner, processRecord: dependencies.processRecord)
        configure(session)
        sessions.append(session)
        updateSessionsChannel()
        return session
    }

    private func replaceKept(_ saved: AgentSavedSession) {
        archive.save(saved)
        guard let index = savedSessions.firstIndex(where: { $0.id == saved.id }) else { return }
        savedSessions[index] = saved
    }
}
