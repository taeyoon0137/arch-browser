// The history, download, and session tools of an in-app session (docs/agents.md, Tools ▸ History and downloads), through a fake host: the lists read in every mode, each change follows the mode alone (Read Only refuses, Ask Before Acting asks once on the card, the other modes act), the tab range limits the Personas, and a session's own stop, archive, or delete follows its mode and runs once its turn ends.
import AgentControl
import Foundation
import Testing
@testable import Agent

/// What the fake host's history side holds and was asked to do.
@MainActor final class FakeHistoryStore {
    var pages: [UUID: [AgentHistoryEntry]] = [:]
    var downloads: [AgentDownloadEntry] = []
    var calls: [String] = []
}

extension FakeHost: AgentHistoryHost {
    static var historyStore = FakeHistoryStore()

    func historyEntries(inPersona personaID: UUID, matching query: String, limit: Int, offset: Int) async -> [AgentHistoryEntry] {
        let pages = (Self.historyStore.pages[personaID] ?? []).filter { query.isEmpty || $0.title.contains(query) || $0.url.absoluteString.contains(query) }
        return Array(pages.dropFirst(offset).prefix(limit))
    }
    func removeHistory(_ url: URL, inPersona personaID: UUID) { Self.historyStore.calls.append("remove \(url.absoluteString)") }
    func clearHistory(_ range: String, inPersona personaID: UUID) { Self.historyStore.calls.append("clear \(range)") }
    func downloads(inPersonas personaIDs: Set<UUID>) -> [AgentDownloadEntry] { Self.historyStore.downloads.filter { personaIDs.contains($0.personaID) } }
    func controlDownload(_ id: UUID, _ action: AgentDownloadAction) -> String? {
        Self.historyStore.calls.append("\(action.rawValue) \(id)")
        return nil
    }
    func clearFinishedDownloads(inPersonas personaIDs: Set<UUID>) -> Int {
        Self.historyStore.calls.append("clearFinished \(personaIDs.count)")
        return 1
    }
}

@MainActor @Suite(.serialized) struct HistoryToolTests {
    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel, task: String = "Tidy my history") async throws -> (AgentSession, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: task, personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    @Test func historyAndDownloadToolsFollowTheSessionsModeAndRange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let store = FakeHistoryStore()
        FakeHost.historyStore = store
        let visit = Date(timeIntervalSince1970: 1_800_000_000)
        store.pages[FakeHost.defaultPersona.id] = [AgentHistoryEntry(url: URL(string: "https://news.example/")!, title: "News", visitCount: 3, lastVisit: visit)]
        store.pages[FakeHost.workPersona.id] = [AgentHistoryEntry(url: URL(string: "https://work.example/")!, title: "Work Board", visitCount: 1, lastVisit: visit)]
        store.downloads = [AgentDownloadEntry(id: UUID(), name: "report.pdf", path: URL(fileURLWithPath: "/tmp/report.pdf"), source: URL(string: "https://news.example/report.pdf")!,
                                              state: "completed", completedBytes: 10, totalBytes: 10, personaID: FakeHost.defaultPersona.id, actions: ["open", "reveal", "remove"]),
                           AgentDownloadEntry(id: UUID(), name: "plan.zip", path: nil, source: URL(string: "https://work.example/plan.zip")!,
                                              state: "inProgress", completedBytes: 1, totalBytes: 10, personaID: FakeHost.workPersona.id, actions: ["pause", "cancel", "remove"])]
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        // Read Only reads history with times and lists downloads, and changes nothing.
        let read = await call(tools, "read_history")
        #expect(read.status == .ok && read.text.contains("https://news.example/") && read.text.contains("3 visits") && read.text.contains("2027-01-15"))
        let downloads = await call(tools, "list_all_downloads")
        #expect(downloads.status == .ok && downloads.text.contains("report.pdf") && !downloads.text.contains("plan.zip"))
        #expect(await call(tools, "clear_history", ["range": "today"]).status != .ok && store.calls.isEmpty)

        // Act in Agent Tabs changes at once.
        session.setMode(.actInAgentTabs)
        #expect(await call(tools, "delete_history_entry", ["url": "https://news.example/"]).status == .ok)
        #expect(await call(tools, "control_download", ["download": "d1", "action": "reveal"]).status == .ok)
        #expect(await call(tools, "control_download", ["download": "d1", "action": "pause"]).code == "notAvailable")
        #expect(store.calls == ["remove https://news.example/", "reveal \(store.downloads[0].id)"] && service.approvals.pending.isEmpty)

        // Ask Before Acting asks once on the card.
        session.setMode(.askBeforeActing)
        let asking = Task { await call(tools, "clear_history", ["range": "last_hour"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Clear the last hour of the history of \u{201C}Default\u{201D}" && !store.calls.contains("clear last_hour"))
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && store.calls.last == "clear last_hour")

        // Another Persona needs a tab range that reaches it.
        session.setMode(.alwaysAllow)
        #expect(await call(tools, "read_history", ["persona": "Work"]).code == "personaNotFound")
        session.setTabRange(.allPersonas)
        #expect(await call(tools, "read_history", ["persona": "Work"]).text.contains("Work Board"))
        #expect(await call(tools, "list_all_downloads").text.contains("plan.zip"))
        #expect(await call(tools, "clear_finished_downloads").status == .ok && store.calls.last == "clearFinished 2")
    }

    @Test func sessionToolsManageOtherSessionsAndTheirOwnAfterTheTurn() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        FakeHost.historyStore = FakeHistoryStore()
        let (other, _) = try await start(service, harness, mode: .readOnly, task: "Plan a trip")
        let (session, tools) = try await start(service, harness, mode: .readOnly)
        let runner = try #require(harness.runners.last)

        // Read Only lists and does not rename, nor stop or delete the session itself.
        let listed = await call(tools, "list_conversations")
        #expect(listed.status == .ok && listed.text.contains(other.id.uuidString) && !listed.text.contains(session.id.uuidString))
        #expect(await call(tools, "rename_session", ["session": .string(other.id.uuidString), "name": "Trip"]).status != .ok && other.title != "Trip")
        #expect(await call(tools, "delete_session", ["session": .string(session.id.uuidString)]).status != .ok)

        session.setMode(.alwaysAllow)
        #expect(await call(tools, "rename_session", ["session": .string(other.id.uuidString), "name": "Trip"]).status == .ok && other.title == "Trip")
        #expect(await call(tools, "delete_session", ["session": .string(other.id.uuidString)]).status == .ok && service.session(withID: other.id) == nil)
        // The session's own delete returns its result first and runs once the turn ends.
        #expect(session.isTurnRunning)
        let own = await call(tools, "delete_session", ["session": .string(session.id.uuidString)])
        #expect(own.status == .ok && own.text.contains("once your turn ends") && service.session(withID: session.id) != nil)
        runner.emit(.turnFinished(.completed))
        try await waitUntil { service.session(withID: session.id) == nil }
        // No tool changes the session's own mode or tab range.
        #expect(AgentToolCatalog.tools.allSatisfy { !$0.name.contains("mode") && !$0.name.contains("tab_range") })
    }

    @Test func aSessionsOwnStopAndArchiveRunOnceItsTurnEnds() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        FakeHost.historyStore = FakeHistoryStore()

        // Its own stop returns first; at the turn's end the queued message goes and no turn starts.
        let (stopping, stopTools) = try await start(service, harness, mode: .alwaysAllow, task: "Plan a trip")
        let stopRunner = try #require(harness.runners.last)
        try stopping.send("And book it")
        #expect(stopping.isTurnRunning && stopping.queuedMessages == ["And book it"])
        let stopped = await call(stopTools, "stop_session", ["session": .string(stopping.id.uuidString)])
        #expect(stopped.status == .ok && stopped.text.contains("once your turn ends") && stopping.isTurnRunning && stopping.queuedMessages == ["And book it"])
        stopRunner.emit(.turnFinished(.completed))
        try await waitUntil { !stopping.isTurnRunning }
        #expect(stopping.queuedMessages.isEmpty && !stopping.isTurnRunning && service.session(withID: stopping.id) != nil)

        // Its own archive returns first; at the turn's end the session closes and its conversation is archived.
        let (archiving, archiveTools) = try await start(service, harness, mode: .alwaysAllow)
        let archiveRunner = try #require(harness.runners.last)
        let archived = await call(archiveTools, "archive_session", ["session": .string(archiving.id.uuidString), "archived": true])
        #expect(archived.status == .ok && service.session(withID: archiving.id) != nil)
        archiveRunner.emit(.turnFinished(.completed))
        try await waitUntil { service.session(withID: archiving.id) == nil && service.savedSessions.first { $0.id == archiving.id }?.archivedAt != nil }
    }

    @Test func theCatalogClassesTheHistoryTools() {
        let reads: Set<String> = ["read_history", "list_all_downloads", "list_conversations"]
        let destructive: Set<String> = ["delete_history_entry", "clear_history", "control_download", "clear_finished_downloads", "delete_session"]
        for tool in AgentToolCatalog.historyTools {
            if reads.contains(tool.name) {
                #expect(tool.toolClass == .reads && tool.traits.isEmpty, "\(tool.name)")
            } else {
                #expect(tool.toolClass == .interacts && tool.traits.contains(.waitsForUser), "\(tool.name)")
                #expect(tool.traits.contains(.destructive) == destructive.contains(tool.name), "\(tool.name)")
            }
            // In-app sessions follow their mode and range alone; an outside client's grant checks its history scope when it calls.
            #expect(!tool.traits.contains(.needsHistoryScope), "\(tool.name)")
            #expect(AgentToolHost.servedTools.contains(tool.name))
        }
    }
}
