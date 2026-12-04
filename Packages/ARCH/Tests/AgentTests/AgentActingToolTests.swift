import AgentControl
import AI
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct AgentActingToolTests {
    private func grant(in host: FakeHost) -> AgentGrant {
        AgentGrant(client: AgentClientIdentity(key: .unsigned(path: "/opt/agent", codeHash: "00"), name: "agent", executablePath: "/opt/agent", host: nil, isInterpreter: false),
                   personaID: FakeHost.defaultPersona.id, spaceID: host.spaces(in: FakeHost.defaultPersona.id)[0].id, level: .readOnly,
                   scopes: AgentGrantScopes(), expiry: .whenArchQuits, grantedAt: Date())
    }

    @Test(arguments: [EngineKind.webKit, .chromium]) func authorizedReadsTrackEitherEngineAndRejectedTabsStayIdle(engine: EngineKind) async {
        let host = FakeHost()
        let grant = grant(in: host)
        let state = AgentGrantState()
        let acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        var tools = AgentToolHost(host: host)
        tools.acting = acting
        let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Page", url: URL(string: "https://example.org/"), isLoading: false, engine: engine, agentOwnerID: grant.id)
        host.tabs = [tab]
        let handle = state.handles.tabs.handle(for: tab.id)
        #expect(await tools.run(AgentToolCall(name: "list_tabs"), for: grant, state: state).result.status == .ok)
        #expect(acting.tabIDs.isEmpty)
        host.beforeReturningContent = { #expect(acting.tabIDs == [tab.id]) }
        #expect(await tools.run(AgentToolCall(name: "read_text", arguments: ["tab": .string(handle)]), for: grant, state: state).result.status == .ok)
        #expect(acting.tabIDs == [tab.id])
        state.cancelCalls()
        #expect(acting.tabIDs.isEmpty)
        // A site excluded from AI reads like any other.
        host.tabs[0].url = URL(string: "https://excluded.example/")
        #expect(await tools.run(AgentToolCall(name: "read_text", arguments: ["tab": .string(handle)]), for: grant, state: state).result.status == .ok)
        state.cancelCalls()
        #expect(acting.tabIDs.isEmpty)
        host.beforeReturningContent = nil
        host.tabs[0].url = tab.url
        host.tabs[0].agentOwnerID = UUID()
        #expect(await tools.run(AgentToolCall(name: "read_text", arguments: ["tab": .string(handle)]), for: grant, state: state).result.status == .refused)
        #expect(acting.tabIDs.isEmpty)
    }

    @Test func cancellingAReadClearsItsGlowBeforeTheEngineReplies() async throws {
        let host = FakeHost()
        let grant = grant(in: host)
        let state = AgentGrantState()
        let acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        var tools = AgentToolHost(host: host)
        tools.acting = acting
        tools.connectionID = UUID()
        let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Page", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit, agentOwnerID: grant.id)
        host.tabs = [tab]
        host.silentTabIDs = [tab.id]
        let handle = state.handles.tabs.handle(for: tab.id)
        let read = Task { await tools.run(AgentToolCall(name: "read_text", arguments: ["tab": .string(handle)]), for: grant, state: state) }
        try await waitUntil { host.pendingReads[tab.id] != nil }
        #expect(acting.tabIDs == [tab.id])
        state.cancelCalls(onConnection: tools.connectionID)
        #expect(acting.tabIDs.isEmpty)
        #expect(await read.value.result.code == "ended")
        host.pendingReads[tab.id]?(.success(EngineReadableContent(url: tab.url!, title: "Page", text: "Late reply", isTruncated: false)))
        #expect(acting.tabIDs.isEmpty)
    }

    @Test func closingOrTakingOverAnAgentTabClearsItsGlow() async {
        let host = FakeHost()
        let grant = grant(in: host)
        let state = AgentGrantState()
        let acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        var tools = AgentToolHost(host: host)
        tools.acting = acting
        let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Page", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit, agentOwnerID: grant.id)
        host.tabs = [tab]
        let handle = state.handles.tabs.handle(for: tab.id)
        _ = await tools.run(AgentToolCall(name: "read_text", arguments: ["tab": .string(handle)]), for: grant, state: state)
        tools.tab(tab.id, of: grant.id, didReport: .takenOver, state: state)
        #expect(acting.tabIDs.isEmpty)
        _ = await tools.run(AgentToolCall(name: "read_text", arguments: ["tab": .string(handle)]), for: grant, state: state)
        #expect(acting.tabIDs == [tab.id])
        #expect(await tools.run(AgentToolCall(name: "close_tab", arguments: ["tab": .string(handle)]), for: grant, state: state).result.status == .ok)
        #expect(acting.tabIDs.isEmpty)
    }

    @Test func anInAppSessionsTakeOverStopAndTurnEndClearItsGlow() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Page", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        let session = try service.startSession(.init(task: "Read this page", personaID: persona, spaceID: space.id, attachedTabIDs: [tab.id], mode: .readOnly, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "fixture"), model: "model")))
        try await waitUntil { session.model != nil }
        let tools = service.sessionTools(for: session)
        let call = AgentToolCall(name: "read_text", arguments: ["tab": .string(session.handles.tabs.handle(for: tab.id))])
        #expect(await tools.run(call).status == .ok)
        #expect(service.acting.tabIDs == [tab.id])
        session.takeOver()
        #expect(service.acting.tabIDs.isEmpty)
        session.handBack()
        #expect(await tools.run(call).status == .ok)
        #expect(service.acting.tabIDs == [tab.id])
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        #expect(service.acting.tabIDs.isEmpty)
        try session.send("Read it again")
        #expect(await tools.run(call).status == .ok)
        #expect(service.acting.tabIDs == [tab.id])
        session.stop()
        #expect(service.acting.tabIDs.isEmpty)
        await service.deleteSession(session.id)
    }

    @Test(arguments: [AgentControl.AgentClientKind.cli, .mcp])
    func capsuleStopKeepsTheOutsideGrantAndOtherTabCalls(kind: AgentControl.AgentClientKind) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice()]
        let first = try TestClient(harness.location)
        _ = try await first.hello(client: kind)
        let opened = try await first.callTool("open_tab", ["url": "https://example.org/"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tab = try #require(harness.host.tabs.first)
        let otherOpened = try await first.callTool("open_tab", ["url": "https://example.net/"])
        let otherHandle = try #require(otherOpened.structured?["tab"]?.stringValue)
        let otherTab = try #require(harness.host.tabs.last)
        let grant = try #require(service.grants.first)
        let second = try TestClient(harness.location)
        _ = try await second.hello(client: kind)
        harness.host.silentTabIDs = [tab.id, otherTab.id]
        let read = Task { try await first.callTool("read_text", ["tab": .string(handle)]) }
        let otherRead = Task { try await second.callTool("read_text", ["tab": .string(otherHandle)]) }
        try await waitUntil { harness.host.pendingReads.count == 2 }
        #expect(service.acting.actors(on: tab.id).map(\.name) == [grant.client.displayName])
        service.stopActing(ownerID: grant.id, tabID: tab.id)
        #expect(service.acting.actors(on: tab.id).isEmpty)
        #expect(service.acting.actors(on: otherTab.id).map(\.id) == [grant.id])
        #expect(service.grants.map(\.id) == [grant.id])
        #expect(try await read.value.code == "ended")
        harness.host.pendingReads[otherTab.id]?(.success(EngineReadableContent(url: otherTab.url!, title: "Other", text: "Other page", isTruncated: false)))
        #expect(try await otherRead.value.status == .ok)
        service.revokeActingAccess(ownerID: grant.id, tabID: otherTab.id)
        #expect(service.grants.isEmpty && service.acting.tabIDs.isEmpty)
        #expect(try await TestClient(harness.location).hello(client: kind).status == .noGrant)
    }

    @Test func capsuleStopsThenRevokesAnInAppSessionImmediately() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Page", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        let session = try service.startSession(.init(task: "Read this page", personaID: persona, spaceID: space.id, attachedTabIDs: [tab.id], mode: .readOnly, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "fixture"), model: "model")))
        try await waitUntil { session.model != nil }
        let tools = service.sessionTools(for: session)
        let call = AgentToolCall(name: "read_text", arguments: ["tab": .string(session.handles.tabs.handle(for: tab.id))])
        harness.host.silentTabIDs = [tab.id]
        let read = Task { await tools.run(call) }
        try await waitUntil { harness.host.pendingReads[tab.id] != nil }
        #expect(service.acting.actors(on: tab.id).map(\.name) == [session.cardName])
        service.stopActing(ownerID: session.id, tabID: tab.id)
        #expect(service.acting.tabIDs.isEmpty && runner.stops == 1 && !session.hasEnded)
        #expect(await read.value.status != .ok)
        runner.endDelay = .seconds(1)
        service.revokeActingAccess(ownerID: session.id, tabID: tab.id)
        #expect(session.hasEnded)
        #expect(await tools.run(call).status != .ok)
        try await waitUntil { session.isCleanedUp }
    }

    @Test func stoppingAStalledCaptureReturnsWithoutWaitingForItsTimeout() async throws {
        let host = FakeHost()
        let grant = grant(in: host)
        let state = AgentGrantState()
        let acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        var tools = AgentToolHost(host: host)
        tools.acting = acting
        tools.scriptWait = 10
        let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Page", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit, agentOwnerID: grant.id)
        host.tabs = [tab]
        host.hangingCaptureTabIDs = [tab.id]
        host.pageScriptReplies = [#"{"url":"https://example.org/","viewport":{"w":800,"h":600},"page":{"w":800,"h":600},"scrollX":0,"scrollY":0,"boxes":[]}"#]
        var captured = false
        host.onCapture = { captured = true }
        let handle = state.handles.tabs.handle(for: tab.id)
        let shot = Task { await tools.run(AgentToolCall(name: "screenshot", arguments: ["tab": .string(handle), "area": "viewport"]), for: grant, state: state) }
        try await waitUntil { captured }
        let stopped = ContinuousClock.now
        _ = state.cancelCalls(onTab: tab.id)
        #expect(acting.tabIDs.isEmpty)
        #expect(await shot.value.result.code == "ended")
        #expect(ContinuousClock.now - stopped < .seconds(2))
    }
}
