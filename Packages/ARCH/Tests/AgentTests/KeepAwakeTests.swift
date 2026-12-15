// Keep Mac Awake While Agents Work (docs/agents.md, Keeping the Mac awake): the assertion is held only while an agent works and the setting is on, or while an agent's own hold lasts; set_keep_awake follows the session's mode alone; Stop, Stop All Agents, and the session's end release it. A stub stands in for the power assertion, so no test holds a real one.
import AgentControl
import Foundation
import Testing
@testable import Agent

/// Counts the assertions begun and ended instead of holding any.
@MainActor final class RecordedAssertions {
    private(set) var begun = 0
    private(set) var ended = 0
    var held: Int { begun - ended }

    var assertions: AgentPowerAssertions {
        AgentPowerAssertions(begin: { [unowned self] _ in begun += 1; return NSObject() }, end: { [unowned self] _ in ended += 1 })
    }
}

@MainActor @Suite(.serialized) struct KeepAwakeTests {
    @Test func theAssertionIsHeldOnlyWhileWorkRunsWithTheSettingOnOrWhileAHoldLasts() {
        let recorded = RecordedAssertions()
        var date = Date(timeIntervalSince1970: 1_000_000)
        let keepAwake = AgentKeepAwake(assertions: recorded.assertions, now: { date })
        let session = UUID(), other = UUID()

        // Work alone holds nothing while the setting is off.
        keepAwake.setWorking(session, true)
        #expect(!keepAwake.isHolding && recorded.held == 0)
        // The setting on holds one assertion for any number of working agents.
        keepAwake.isEnabled = true
        keepAwake.setWorking(other, true)
        #expect(keepAwake.isHolding && recorded.begun == 1 && recorded.held == 1)
        keepAwake.setWorking(session, false)
        #expect(keepAwake.isHolding && recorded.held == 1)
        keepAwake.setWorking(other, false)
        #expect(!keepAwake.isHolding && recorded.held == 0)

        // An agent's own hold keeps it awake with the setting off, until its minutes pass.
        keepAwake.isEnabled = false
        keepAwake.hold(ownerID: session, name: "Build watch", reason: "the build", minutes: 30)
        #expect(keepAwake.isHolding && recorded.held == 1 && keepAwake.holds[session]?.until == date.addingTimeInterval(1_800))
        date = date.addingTimeInterval(1_801)
        keepAwake.expire()
        #expect(!keepAwake.isHolding && recorded.held == 0 && keepAwake.holds.isEmpty)

        // Off takes the agent's work out of the setting until it turns it on again.
        keepAwake.isEnabled = true
        keepAwake.setWorking(session, true)
        #expect(keepAwake.isHolding)
        keepAwake.allowSleep(ownerID: session)
        #expect(!keepAwake.isHolding && recorded.held == 0)
        keepAwake.hold(ownerID: session, name: "Build watch", reason: nil, minutes: nil)
        #expect(keepAwake.isHolding && keepAwake.holds[session]?.until == nil)
        // The session's end takes its hold and its work away.
        keepAwake.end(ownerID: session)
        #expect(!keepAwake.isHolding && recorded.held == 0 && keepAwake.holds.isEmpty)

        // Stop All Agents' end of holds leaves running work under the setting; the service's stop ends everything.
        keepAwake.setWorking(other, true)
        keepAwake.hold(ownerID: session, name: "Watch", reason: nil, minutes: nil)
        keepAwake.endHolds()
        #expect(keepAwake.isHolding && keepAwake.holds.isEmpty)
        keepAwake.endAll()
        #expect(!keepAwake.isHolding && recorded.held == 0)
        #expect(recorded.begun == recorded.ended)
    }

    @Test func aServiceOutsideTheAppHoldsNoRealAssertion() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        // The harness's dependencies leave the power assertion at its stub, as every service but the app's does.
        #expect(service.dependencies.powerAssertions.begin("test") is NSObject)
        #expect(!service.keepAwake.isHolding)
    }

    @Test func theSettingIsOnByDefaultAndKeepsTheUsersChoiceInAgentJSON() async throws {
        // A file without the key, as every earlier agent.json, reads as on.
        let decoded = try JSONDecoder().decode(AgentSettings.self, from: Data("{}".utf8))
        #expect(decoded.keepsMacAwake && AgentSettings().keepsMacAwake)
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        #expect(service.settings.keepsMacAwake && service.keepAwake.isEnabled)
        // Turned off through the call Settings' switch and onboarding's make, it stays off at the next launch.
        service.setKeepsMacAwake(false)
        #expect(!service.keepAwake.isEnabled)
        service.stop()
        let relaunched = try harness.makeService()
        try await harness.settled(relaunched)
        #expect(!relaunched.settings.keepsMacAwake && !relaunched.keepAwake.isEnabled)
        relaunched.stop()
    }

    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, any AgentSessionTools, FakeRunner) {
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Watch the build", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session), runner)
    }

    @Test func theSettingKeepsTheMacAwakeWhileATurnRunsAndLetsItSleepAfter() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        #expect(service.keepAwake.isEnabled && !service.keepAwake.isHolding)
        let (session, _, runner) = try await start(service, harness, mode: .readOnly)
        try await waitUntil { session.isTurnRunning }
        try await waitUntil { service.keepAwake.isHolding }
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        try await waitUntil { !service.keepAwake.isHolding }
        // Turned off in Settings, a new turn holds nothing.
        service.setKeepsMacAwake(false)
        try session.send("Again")
        try await waitUntil { session.isTurnRunning }
        #expect(!service.keepAwake.isHolding)
        // set_setting reaches the same switch, so an agent may turn it on and off as its mode allows (`SettingsAgentHost`).
        service.setKeepsMacAwake(true)
        try await waitUntil { service.keepAwake.isHolding }
        session.stop()
        try await waitUntil { !service.keepAwake.isHolding }
    }

    @Test func setKeepAwakeFollowsTheSessionsModeAlone() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        // With the setting off, only the agent's own hold keeps the Mac awake.
        service.setKeepsMacAwake(false)
        let (session, tools, _) = try await start(service, harness, mode: .readOnly)

        // Read Only does not offer the tool and refuses a call.
        #expect(!AgentToolHost.sessionTools(for: .readOnly, scopes: AgentGrantScopes()).map(\.name).contains("set_keep_awake"))
        #expect(AgentToolHost.sessionTools(for: .askBeforeActing, scopes: AgentGrantScopes()).map(\.name).contains("set_keep_awake"))
        let refused = await tools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": true]))
        #expect(refused.status == .refused && refused.code == AgentPolicy.readOnlyCode && !service.keepAwake.isHolding)

        // Ask Before Acting asks once on the session's card; Allow Once holds.
        session.setMode(.askBeforeActing)
        let asking = Task { await tools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": true, "minutes": 90, "reason": "the build finishes"])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Keep the Mac awake for 90 minutes: the build finishes" && !service.keepAwake.isHolding)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        let held = await asking.value
        #expect(held.status == .ok && held.structured?["until"] != nil && service.keepAwake.isHolding)
        #expect(service.keepAwake.holds[session.id]?.reason == "the build finishes")

        // Deny holds nothing more.
        let denying = Task { await tools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": false])) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let second = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(await service.approvals.answer(second.id, with: .deny))
        #expect(await denying.value.status != .ok && service.keepAwake.isHolding)

        // Act in Agent Tabs and Always Allow run it without a card.
        session.setMode(.actInAgentTabs)
        let off = await tools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": false]))
        #expect(off.status == .ok && !service.keepAwake.isHolding && service.approvals.pending.isEmpty)
        session.setMode(.alwaysAllow)
        #expect(await tools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": true])).status == .ok)
        #expect(service.keepAwake.isHolding && service.approvals.pending.isEmpty && service.isAnyAgentActing)
        // minutes and reason go only with on.
        #expect(await tools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": false, "minutes": 5])).code == "invalidArguments")
    }

    @Test func stopStopAllAndTheSessionsEndReleaseTheHold() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.setKeepsMacAwake(false)
        let (session, tools, _) = try await start(service, harness, mode: .alwaysAllow)
        #expect(await tools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": true])).status == .ok)
        #expect(service.keepAwake.isHolding)
        // The user's Stop ends it.
        session.stop()
        #expect(!service.keepAwake.isHolding)

        // Stop All Agents ends it.
        try session.send("Watch again")
        try await waitUntil { session.isTurnRunning }
        #expect(await tools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": true])).status == .ok)
        #expect(service.keepAwake.isHolding)
        service.stopAllAgents()
        try await waitUntil { !service.keepAwake.isHolding }

        // Deleting the session ends it.
        let (other, otherTools, _) = try await start(service, harness, mode: .alwaysAllow)
        #expect(await otherTools.run(AgentToolCall(name: "set_keep_awake", arguments: ["on": true, "minutes": 60])).status == .ok)
        #expect(service.keepAwake.isHolding)
        await service.deleteSession(other.id)
        #expect(!service.keepAwake.isHolding && service.keepAwake.holds.isEmpty)
    }
}
