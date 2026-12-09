// A task started in a private window (docs/agents.md, Private windows): it runs in that window's private session, opens its agent tabs there, reaches that session's tabs always and, besides, what its tab range names from the Persona and space the window was opened from, and nothing of it reaches the disk. A Persona's session never reaches the private window's tabs or conversations.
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

    @Test func aPrivateWindowsSessionTakesNoNotificationReplyAndDonatesNoSender() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        let (session, _) = try await start(service, harness, privateID: setup.privateID, range: .space)
        #expect(service.notificationReplyTarget(for: session.id, ended: true) == nil)
        #expect(service.notificationSender(for: session.id) == nil)
        let card = AgentApproval(ownerID: session.id, clientName: "Fixture", isOutsideClient: false, kind: .question([]), isSensitive: false,
                                 offers: [.cancel("")], action: "The agent asks you a question", agentSays: "Which?",
                                 createdAt: Date(), deadline: Date().addingTimeInterval(30))
        service.approvals.open(card) { _ in }
        #expect(service.notificationReplyTarget(for: session.id, ended: false) == nil)
        #expect(await !service.takeNotificationReply(.init(ownerID: session.id, target: .question(card.id), text: "This one")))
        #expect(service.approvals.isPending(card.id) && session.messageDraft.isEmpty)
        #expect(await service.approvals.answer(card.id, with: .cancel("")))
    }

    @Test func aPrivateWindowsTaskRunsInItsPrivateSessionAndReachesOnlyItsTabs() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        // With no Persona recorded as the window's origin, a space range reaches only the private window's tabs.
        let (session, tools) = try await start(service, harness, privateID: setup.privateID, range: .space)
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

        // A space range holds no place a hook runs in, so create_hook without places fails before any card or change.
        let manager = FakeHookManager()
        service.hookRegistrar = manager
        let hook = await tools.run(AgentToolCall(name: "create_hook", arguments: ["name": "Log", "event": "tabOpened", "script": "x"]))
        #expect(hook.code == AgentRule.p17.rawValue && manager.calls.isEmpty && service.approvals.pending.isEmpty)
    }

    @Test(arguments: [AgentTabRange.space, .persona])
    func aPrivateWindowsTaskReachesThePersonaItWasOpenedFrom(_ range: AgentTabRange) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        let persona = FakeHost.defaultPersona.id
        let spaces = harness.host.spaces(in: persona)
        try #require(spaces.count > 1)
        let home = spaces[0], reading = spaces[1]
        let elsewhere = AgentTabInfo(id: UUID(), spaceID: reading.id, title: "Reading", url: URL(string: "https://reading.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(elsewhere)
        harness.host.userTabIDs.insert(elsewhere.id)
        harness.host.userTabPersonas[elsewhere.id] = persona
        harness.host.privateOrigins[setup.privateID] = (persona, home.id)
        let (session, tools) = try await start(service, harness, privateID: setup.privateID, range: range)
        #expect(session.personaID == setup.privateID)
        // The space range reaches the space the window was opened from; the Persona range, that Persona.
        let expected: Set<UUID> = range == .space ? [setup.privateTab.id, setup.personaTab.id] : [setup.privateTab.id, setup.personaTab.id, elsewhere.id]
        #expect(Set(service.userTabsInRange(of: session).map(\.id)) == expected)
        let all = await tools.run(AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]))
        #expect(all.status == .ok && all.text.contains("private.example") && all.text.contains("mail.example"))
        #expect(all.text.contains("reading.example") == (range == .persona))
        let listed = await tools.run(AgentToolCall(name: "list_spaces", arguments: [:]))
        #expect(listed.status == .ok && listed.text.contains(home.name))
        // create_hook without places runs in the range: the origin space, or the origin Persona.
        let manager = FakeHookManager()
        service.hookRegistrar = manager
        #expect(await tools.run(AgentToolCall(name: "create_hook", arguments: ["name": "Log", "event": "tabOpened", "script": "x"])).status == .ok)
        #expect(manager.changes.last?.scope == (range == .space ? .places([.space(home.id)]) : .places([.persona(persona)])))
    }

    /// A space range whose window was opened from no space reaches no Persona tab, not every tab without a space.
    @Test func aSpaceRangeWithoutAnOriginSpaceReachesOnlyThePrivateWindow() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        let loose = AgentTabInfo(id: UUID(), spaceID: nil, title: "Small", url: URL(string: "https://small.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs.append(loose)
        harness.host.userTabIDs.insert(loose.id)
        harness.host.userTabPersonas[loose.id] = FakeHost.defaultPersona.id
        harness.host.privateOrigins[setup.privateID] = (FakeHost.defaultPersona.id, nil)
        let (session, tools) = try await start(service, harness, privateID: setup.privateID, range: .space)
        #expect(service.userTabsInRange(of: session).map(\.id) == [setup.privateTab.id])
        let all = await tools.run(AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]))
        #expect(all.text.contains("private.example") && !all.text.contains("small.example") && !all.text.contains("mail.example"))
    }

    @Test func aPrivateWindowsTaskWithAllPersonasAlsoReachesThePersonas() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let setup = Setup(harness.host)
        // All Personas needs no recorded origin.
        let (session, tools) = try await start(service, harness, privateID: setup.privateID, range: .allPersonas)
        let all = await tools.run(AgentToolCall(name: "list_tabs", arguments: ["scope": "all"]))
        #expect(all.status == .ok && all.text.contains("private.example") && all.text.contains("mail.example"))
        #expect(Set(service.userTabsInRange(of: session).map(\.id)) == [setup.privateTab.id, setup.personaTab.id])
        let spaces = await tools.run(AgentToolCall(name: "list_spaces", arguments: [:]))
        let home = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        #expect(spaces.status == .ok && spaces.text.contains(home.name))
        // Without a space, open_tab still opens in the private window.
        #expect(await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": "https://docs.example/"])).status == .ok)
        #expect(harness.host.openedOwners.last?.privateSessionID == setup.privateID)
        // create_hook without places runs in the whole range: every Persona.
        let manager = FakeHookManager()
        service.hookRegistrar = manager
        #expect(await tools.run(AgentToolCall(name: "create_hook", arguments: ["name": "Log", "event": "tabOpened", "script": "x"])).status == .ok)
        #expect(manager.changes.last?.scope != nil && manager.changes.last?.scope != .places([]))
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
