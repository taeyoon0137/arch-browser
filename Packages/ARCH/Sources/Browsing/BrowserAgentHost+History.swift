// The history and download tools' browser side (docs/agents.md, Tools ▸ History and downloads): each runs what the library's history list, History ▸ Clear History…, and the downloads list run for the user.
import Agent
import AppKit
import ARCHEngine
import Foundation
import History

extension BrowserAgentHost: AgentHistoryHost {
    public func historyEntries(inPersona personaID: UUID, matching query: String, limit: Int, offset: Int) async -> [AgentHistoryEntry] {
        let entries = await session.history.entries(in: personaID, matching: query, limit: offset + limit)
        return entries.dropFirst(offset).map { AgentHistoryEntry(url: $0.url, title: $0.title, visitCount: $0.visitCount, lastVisit: $0.lastVisit) }
    }

    public func removeHistory(_ url: URL, inPersona personaID: UUID) {
        session.history.remove([url], in: personaID)
    }

    public func clearHistory(_ range: String, inPersona personaID: UUID) {
        guard let index = ["last_hour", "today", "today_and_yesterday", "all"].firstIndex(of: range) else { return }
        let question = HistoryClearQuestion(persona: personaID, personas: session.personas.map { HistoryPersona(id: $0.id, name: $0.name) })
        // With more than one Persona the first scope is the asked Persona; with one, Clear History clears that Persona's history as the global command does.
        question.clear(store: session.history, rangeIndex: index, scopeIndex: 0)
    }

    public func downloads(inPersonas personaIDs: Set<UUID>) -> [AgentDownloadEntry] {
        (session.downloads + session.privateDownloads).filter { personaIDs.contains($0.personaID) }.map { entry in
            AgentDownloadEntry(id: entry.id, name: entry.filename, path: entry.fileURL, source: entry.item.sourceURL, state: entry.state.rawValue,
                               completedBytes: entry.completedBytes, totalBytes: entry.totalBytes, personaID: entry.personaID, actions: Self.actions(of: entry))
        }
    }

    /// The actions the entry's row and menu offer, as `DownloadsView` shows them.
    private static func actions(of entry: DownloadEntry) -> [String] {
        var actions: [AgentDownloadAction] = []
        switch entry.state {
        case .inProgress: actions = [.pause, .cancel]
        case .paused: actions = [.resume, .cancel]
        case .failed: actions = entry.canRetry ? [.retry, .cancel] : []
        case .completed:
            actions = [.open]
            if entry.fileURL != nil { actions.append(.reveal) }
            if entry.renamedPath != nil { actions.append(.restoreOriginalName) }
        case .cancelled: break
        }
        return (actions + [.remove]).map(\.rawValue)
    }

    public func controlDownload(_ id: UUID, _ action: AgentDownloadAction) -> String? {
        guard let entry = (session.downloads + session.privateDownloads).first(where: { $0.id == id }) else { return "the download is no longer in the list." }
        guard Self.actions(of: entry).contains(action.rawValue) else { return "the download no longer offers \(action.rawValue)." }
        let issue: DownloadEntry.FileIssue?
        switch action {
        case .pause: entry.item.pause(); issue = nil
        case .resume, .retry: entry.item.resume(); issue = nil
        case .cancel: entry.item.cancel(); issue = nil
        case .remove: session.removeDownload(entry); issue = nil
        case .open: issue = entry.accessFile(onFailure: .open) { NSWorkspace.shared.open($0) }
        case .reveal: issue = entry.accessFile(onFailure: .reveal) { NSWorkspace.shared.selectFile($0.path, inFileViewerRootedAtPath: "") }
        case .restoreOriginalName: issue = entry.accessFile(onFailure: .restore) { _ in entry.restoreOriginalName() }
        }
        return issue.map { $0.rawValue.lowercased() + "." }
    }

    public func clearFinishedDownloads(inPersonas personaIDs: Set<UUID>) -> Int {
        let finished = (session.downloads + session.privateDownloads).filter { $0.isFinished && personaIDs.contains($0.personaID) }
        finished.forEach(session.removeDownload)
        return finished.count
    }
}
