// A task started in a private window (docs/agents.md, Private windows): it runs in that window's private session, opens its agent tabs there, reaches that session's tabs and no Persona's, and nothing of it reaches the disk. A Persona's session never reaches the private window's tabs or conversations.
import AgentControl
import AI
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct PrivateWindowSessionTests {
    nonisolated static let model = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")

    /// A private window's session with one user tab of its own, beside a tab of the Default Persona.
    private struct Setup {
        let privateID = UUID()
        let privateTab: AgentTabInfo
        let personaTab: AgentTabInfo

        @MainActor init(_ host: FakeHost) {
            privateTab = AgentTabInfo(id: UUID(), spaceID: nil, title: "Private", url: URL(string: "https://private.example/"), isLoading: false, engine: .webKit, isPrivate: true)
            let home = host.spaces(in: FakeHost.defaultPersona.id).first?.id
            personaTab = AgentTabInfo(id: UUID(), spaceID: home, title: "Mail", url: URL(string: "https://mail.example/"), isLoading: false, engine: .webKit)
            host.privateSessions.insert(privateID)
            host.tabs += [privateTab, personaTab]
            host.userTabIDs.formUnion([privateTab.id, personaTab.id])
            host.userTabPersonas[privateTab.id] = privateID
            host.userTabPersonas[personaTab.id] = FakeHost.defaultPersona.id
        }
    }

    private func start(_ service: AgentService, _ harness: Harness, privateID: UUID?, range: AgentTabRange = .persona) async throws -> (AgentSession, any AgentSessionTools) {
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        var request = AgentService.SessionStart(task: "Read this", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .alwaysAllow, model: nil, effort: nil)
        request.privateSessionID = privateID
        request.tabRange = range
        let session = try service.startSession(request)
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(Self.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    @Test func aPrivateWindowsTaskRunsInItsPrivateSessionAndReachesOnlyItsTabs() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        // Every Persona as the range still reaches only the private window's tabs.
        let (session, tools) = try await start(service, harness, privateID: setup.privateID, range: .allPersonas)
        #expect(session.isPrivate && session.privateSessionID == setup.privateID)
        #expect(session.personaID == setup.privateID && session.spaceID == setup.privateID)
        #expect(service.place(of: session) == AgentService.privateWindowPlace)

        let all = await tools.run(AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]))
        #expect(all.status == .ok)
        #expect(all.text.contains("private.example") && !all.text.contains("mail.example"))
        #expect(service.userTabsInRange(of: session).map(\.id) == [setup.privateTab.id])
        // No Persona's spaces either, which the sidebar tools would reach.
        let spaces = await tools.run(AgentToolCall(name: "list_spaces", arguments: [:]))
        #expect(spaces.status == .ok && spaces.structured?["spaces"] == .array([]))

        let opened = await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/"]))
        #expect(opened.status == .ok)
        let owner = try #require(harness.host.openedOwners.last)
        #expect(owner.id == session.id && owner.privateSessionID == setup.privateID && !owner.isPrivate)
        let ownTabsArePrivate = harness.host.agentTabs(of: session.id).allSatisfy(\.isPrivate)
        #expect(ownTabsArePrivate)

        let info = await tools.run(AgentToolCall(name: "session_info", arguments: [:]))
        #expect(info.text.contains("private window") && info.structured?["private"] == .bool(true))
    }

    @Test func aPersonasSessionNeverReachesThePrivateWindow() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        let (privateSession, _) = try await start(service, harness, privateID: setup.privateID)
        let (session, tools) = try await start(service, harness, privateID: nil, range: .allPersonas)
        let all = await tools.run(AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]))
        #expect(all.text.contains("mail.example") && !all.text.contains("private.example"))
        let sessions = await tools.run(AgentToolCall(name: "list_sessions", arguments: [:]))
        #expect(!sessions.text.contains(privateSession.id.uuidString))
        let read = await tools.run(AgentToolCall(name: "read_session", arguments: ["session": .string(privateSession.id.uuidString)]))
        #expect(read.code == "sessionNotFound")
        #expect(AgentService.mayRead(session, from: privateSession) && !AgentService.mayRead(privateSession, from: session))
        // The Persona's conversations leave the private one out; the private window lists it.
        #expect(!service.conversations(in: FakeHost.defaultPersona.id).contains { $0.id == privateSession.id })
        #expect(service.conversations(in: setup.privateID).map(\.id) == [privateSession.id])
    }

    @Test func nothingOfAPrivateWindowsTaskReachesTheDisk() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        let (session, tools) = try await start(service, harness, privateID: setup.privateID)
        _ = await tools.run(AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]))
        // The conversation is never kept.
        service.keep(session)
        #expect(!service.savedSessions.contains { $0.id == session.id })
        // Its activity stays in memory and out of the file.
        let entry = try #require(service.activity.entries.last { $0.sessionID == session.id })
        #expect(entry.personaID == nil)
        service.activity.saveNow()
        let file = (try? String(contentsOf: service.activity.fileURL, encoding: .utf8)) ?? ""
        #expect(!file.contains(session.id.uuidString))

        // Archive keeps nothing either, and the session's end keeps no copy of Codex's thread.
        await service.archiveConversation(session.id)
        #expect(service.session(withID: session.id) === session && !service.savedSessions.contains { $0.id == session.id })
        #expect(!service.keepsCodexCopy(of: session))

        // Closing the window ends the session and forgets its activity.
        harness.host.privateSessions.remove(setup.privateID)
        await service.closePrivateSessions(setup.privateID)
        #expect(service.session(withID: session.id) == nil && session.hasEnded)
        #expect(!service.activity.entries.contains { $0.sessionID == session.id })
        // A task can no longer start there.
        var again = AgentService.SessionStart(task: "Again", personaID: FakeHost.defaultPersona.id, spaceID: UUID(), attachedTabIDs: [], mode: .readOnly, model: nil, effort: nil)
        again.privateSessionID = setup.privateID
        #expect(throws: AgentService.SessionError.self) { try service.startSession(again) }
    }
    @Test func closingAPrivateWindowEndsEverySessionBeforeCleaningUpAnyRunner() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        let (first, _) = try await start(service, harness, privateID: setup.privateID)
        let firstRunner = try #require(harness.runners.last)
        let (second, _) = try await start(service, harness, privateID: setup.privateID)
        let secondRunner = try #require(harness.runners.last)
        try first.send("Later first")
        try second.send("Later second")
        var cleanups = 0
        let check = {
            cleanups += 1
            #expect(first.hasEnded && second.hasEnded)
            #expect(!first.isTurnRunning && !second.isTurnRunning)
            #expect(first.queuedMessages.isEmpty && second.queuedMessages.isEmpty)
        }
        firstRunner.willEnd = check
        secondRunner.willEnd = check

        await service.closePrivateSessions(setup.privateID)

        #expect(cleanups == 2 && first.isCleanedUp && second.isCleanedUp)
        #expect(firstRunner.endedKeepingThread == false && secondRunner.endedKeepingThread == false)
    }

    @Test func alwaysAllowRecordsNoPrivateSiteAndPrivateTabCloseOffersNoReopening() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        let (session, tools) = try await start(service, harness, privateID: setup.privateID)
        let card = AgentApproval(ownerID: session.id, clientName: "Private task", isOutsideClient: false, kind: .step, isSensitive: true,
                                 offers: [.allowOnce, .deny], action: "Continue", site: "private.example", createdAt: Date(), deadline: .distantFuture)
        #expect(service.alwaysAllowAnswer(card) == .allowOnce)
        let entry = try #require(service.activity.entries.last { $0.tool == "always_allow" })
        #expect(entry.site == nil && entry.personaID == nil)
        service.activity.saveNow()
        let file = (try? String(contentsOf: service.activity.fileURL, encoding: .utf8)) ?? ""
        #expect(!file.contains("private.example") && !file.contains(session.id.uuidString))
        _ = await tools.run(AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]))
        let handle = session.handles.tabs.handle(for: setup.privateTab.id)
        let closed = await tools.run(AgentToolCall(name: "close_tab", arguments: ["tab": .string(handle)]))
        #expect(closed.status == .ok && !closed.text.contains("reopen"))
    }

    @Test func privatePluginAgentToolsUseOnlyThePrivateSessionAndKeepNoActivityOnDisk() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        var choice = AgentPluginGrantChoice()
        choice.level = .actInAllTabs
        choice.approvals = .automatic
        #expect(await service.setPluginGrant(choice, pluginID: "org.example.private", name: "Private plugin", personaID: persona, spaceID: space.id))
        let accessID = UUID()
        let result = await service.callPluginTool(AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]), accessID: accessID,
                                                 pluginID: "org.example.private", name: "Private plugin", personaID: persona, searchesHistory: false,
                                                 privateSessionID: setup.privateID)
        #expect(result.status == .ok && result.text.contains("private.example") && !result.text.contains("mail.example"))
        let entry = try #require(service.activity.entries.last { $0.grantID == accessID })
        #expect(entry.personaID == nil && entry.site == nil)
        service.activity.saveNow()
        let file = (try? String(contentsOf: service.activity.fileURL, encoding: .utf8)) ?? ""
        #expect(!file.contains(accessID.uuidString) && !file.contains(setup.privateID.uuidString))
        service.endPluginAccess(accessID)
        #expect(!service.activity.entries.contains { $0.grantID == accessID })
    }

    @Test func privateAPIRequestsNeverRecordTheirContent() async throws {
        let client = ScriptedClient { _ in [.event(.started(Self.model)), .event(.text("Done.")), .event(.finished(.completed))] }
        let runner = AgentAPISession(client: client, tools: FakeSessionTools(), isPrivate: true)
        let events = SessionEvents(runner)
        runner.send("Private request")
        try await waitUntil { events.entries.contains("turnFinished:completed") }
        #expect(client.requests.count == 1 && client.requests.allSatisfy { !$0.recordsContent })
        await runner.end(keepingThread: false)
    }

}
