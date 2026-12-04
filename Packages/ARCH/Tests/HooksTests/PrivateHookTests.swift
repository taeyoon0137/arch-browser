import Agent
import Events
import Foundation
import Testing
@testable import Hooks

@MainActor @Suite struct PrivateHookTests {
    @Test func privateHooksFollowTheToggleAndOriginFilterWithoutSavingActivity() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let registry = try await harness.start()
        let bus = BrowserEventBus()
        registry.attachPrivateWindows(bus)
        let privateID = UUID()
        harness.host.privateOrigins[privateID] = [.persona(HookIDs.persona), .space(HookIDs.work)]
        let hook = try harness.add(instantHook("Private", .tabOpened, filter: BrowserEventFilter(scope: .places([.persona(HookIDs.persona)]))))
        let tab = harness.tab("/private", persona: privateID, space: nil)
        harness.host.show(tab)
        let otherPrivate = UUID()
        harness.host.privateOrigins[otherPrivate] = [.persona(HookIDs.persona)]
        harness.host.show(harness.tab("/other-private", persona: otherPrivate, space: nil))
        harness.host.show(harness.tab("/normal"))
        bus.post(.tabOpened(tab: tab, openerTabID: nil))
        #expect(harness.javaScript.invocations.isEmpty)
        registry.setAllowsPrivateWindows(true)
        bus.post(.tabOpened(tab: tab, openerTabID: nil))
        await registry.waitUntilIdle()
        #expect(registry.lastRuns[hook.id]?.isEmpty == false)
        let invocation = try #require(harness.javaScript.invocations.first)
        #expect(invocation.isPrivate && invocation.personaID == privateID && invocation.tabs == [tab.id])
        #expect(harness.entries(of: hook.id).isEmpty)
        registry.closePrivateSession(privateID)
        #expect(registry.lastRuns[hook.id]?.isEmpty == true)
    }

    @Test func privateEditorTestsRespectTheToggleAndStayOutOfTheLog() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let registry = try await harness.start()
        let privateID = UUID()
        harness.host.privateOrigins[privateID] = [.persona(HookIDs.persona)]
        let hook = try harness.add(instantHook("Private test", .tabOpened))
        let tab = harness.tab("/private", persona: privateID, space: nil)
        harness.host.show(tab)
        if case .notRun = await registry.test(hook.id, onTab: tab.id, applying: false) {} else { Issue.record("The private toggle must apply.") }
        registry.setAllowsPrivateWindows(true)
        if case .finished = await registry.test(hook.id, onTab: tab.id, applying: false) {} else { Issue.record("The private test should run.") }
        #expect(harness.javaScript.invocations.last?.isPrivate == true)
        #expect(harness.entries(of: hook.id).isEmpty)
    }
}
