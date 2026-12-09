// What wakes a watch on a real session (docs/agents.md, Watches): the host reports a tab's load, its page's own change reports from the main frame, and its close, at once and not at intervals, and reports nothing once the watch lets go.
import AgentControl
import ARCHEngine
import Combine
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@MainActor
@Suite struct AgentPageChangeTests {
    @Test func theHostReportsATabsChangesAsTheyHappen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let host = BrowserAgentHost(session: session)
        let tab = session.openTab(url: URL(string: "https://status.example/build")!, in: space.id, select: false)
        let page = try #require(tab.webContents as? PageDouble)
        var reports = 0
        let observation = host.observePage(of: tab.id) { reports += 1 }
        /// Waits for the reports the host sends on the next turns of the main queue.
        func settle() async throws {
            for _ in 0..<5 { try await Task.sleep(for: .milliseconds(10)) }
        }
        try await settle()
        #expect(reports == 0)

        // The page's change report from its main frame wakes the watch; a frame's report, or another world's, does not.
        func send(world: String, isMainFrame: Bool) {
            tab.webContents(page, didReceive: EnginePageScriptMessage(world: world, frameURL: nil, isMainFrame: isMainFrame, json: "\"changed\""), reply: { _ in })
        }
        send(world: AgentPageScripts.changesWorld, isMainFrame: true)
        try await settle()
        #expect(reports == 1)
        send(world: AgentPageScripts.changesWorld, isMainFrame: false)
        send(world: "ARCHPlugin.sample", isMainFrame: true)
        try await settle()
        #expect(reports == 1)

        // A load reports at once.
        let before = reports
        page.load(URL(string: "https://status.example/build/done")!, in: tab)
        try await settle()
        #expect(reports > before)

        // Closing the tab reports, so that the watch's check finds it closed.
        let open = reports
        #expect(session.closeTab(tab, reason: .user))
        try await settle()
        #expect(reports > open)

        // Once the watch lets go, nothing reports.
        observation.cancel()
        #expect(host.pageObservations[tab.id] == nil)
        let ended = reports
        send(world: AgentPageScripts.changesWorld, isMainFrame: true)
        try await settle()
        #expect(reports == ended)
    }
}
