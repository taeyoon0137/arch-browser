// Watches run on the tab's events (docs/agents.md, Watches): a watch checks its tab when the host reports a change, not after its interval, and a repeating watch fires at most once an interval.
import AgentControl
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct WatchEventTests {
    private func start(_ service: AgentService, _ harness: Harness) async throws -> (AgentSession, FakeRunner, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Watch the build", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .readOnly, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, runner, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    /// With an interval of 15 minutes, only the host's report of the change can wake the check within seconds.
    @Test func aWatchFiresAsSoonAsThePageChanges() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .seconds(60)
        let page = URL(string: "https://status.example/build")!
        harness.host.pages[page] = ("Build", "Build running")
        let (session, _, tools) = try await start(service, harness)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(page.absoluteString)]).structured?["tab"]?.stringValue)
        let watched = await call(tools, "watch_tab", ["tab": .string(handle), "text": "passed"])
        #expect(watched.status == .ok && watched.text.contains("Arch checks when the page changes"))
        let clock = ContinuousClock()
        let changed = clock.now
        harness.host.pages[page] = ("Build", "Build passed")
        try await waitUntil { service.tabWatches[session.id]?.isEmpty == true }
        #expect(clock.now - changed < .seconds(5))
        #expect(service.watchTasks.isEmpty)
        #expect(await call(tools, "list_tabs").text.contains("Watch w1 on \(handle) fired: the text \u{201C}passed\u{201D} appeared."))
    }

    /// A repeating watch fires at the first change, and the changes within its interval after that wake no second firing.
    @Test func aRepeatingWatchFiresAtMostOnceAnInterval() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .seconds(60)
        let page = URL(string: "https://status.example/log")!
        harness.host.pages[page] = ("Log", "line 1")
        let (session, _, tools) = try await start(service, harness)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(page.absoluteString)]).structured?["tab"]?.stringValue)
        #expect(await call(tools, "watch_tab", ["tab": .string(handle), "changes": true, "repeat": true, "interval_seconds": 1]).status == .ok)
        harness.host.pages[page] = ("Log", "line 1\nline 2")
        try await waitUntil { session.toolState.events.contains { if case .watchFired = $0.kind { return true } else { return false } } }
        harness.host.pages[page] = ("Log", "line 1\nline 2\nline 3")
        // A fixed wait on purpose: it checks that the second change fires nothing within the watch's interval of a minute.
        try await Task.sleep(for: .milliseconds(500))
        let fired = session.toolState.events.filter { if case .watchFired = $0.kind { return true } else { return false } }
        #expect(fired.count == 1)
        #expect(service.tabWatches[session.id]?.map(\.id) == ["w1"])
        // Stop ends the watch's checks at once.
        service.stopWatch("w1", of: session)
        #expect(service.watchTasks.isEmpty)
    }
    /// The sidebar marks a watched tab with the session that watches it and what the watch waits for, and the mark goes when the watch ends.
    @Test func aWatchMarksItsTabUntilItEnds() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.watchSecond = .seconds(60)
        let page = URL(string: "https://status.example/deploy")!
        harness.host.pages[page] = ("Deploy", "Deploy running")
        let (session, _, tools) = try await start(service, harness)
        let handle = try #require(await call(tools, "open_tab", ["url": .string(page.absoluteString)]).structured?["tab"]?.stringValue)
        #expect(await call(tools, "watch_tab", ["tab": .string(handle), "text": "done"]).status == .ok)
        let tabID = try #require(service.tabWatches[session.id]?.first?.tabID)
        #expect(service.watchMarks(onTab: tabID) == [AgentTabWatchMark(sessionID: session.id, sessionTitle: session.title, watchID: "w1", condition: "Until \u{201C}done\u{201D} appears")])
        #expect(service.watchMarks(onTab: UUID()).isEmpty)
        service.stopWatch("w1", of: session)
        #expect(service.watchMarks(onTab: tabID).isEmpty)
    }
}
