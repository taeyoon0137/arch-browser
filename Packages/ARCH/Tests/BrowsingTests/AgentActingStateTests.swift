import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct AgentActingStateTests {
    @Test func anIdleTabClearsAfterThreeSeconds() {
        var now = Date(timeIntervalSince1970: 1_000)
        let acting = AgentActingState(now: { now }, schedulesExpiry: false)
        let tab = UUID()
        let activity = acting.begin(tabID: tab, ownerID: UUID(), connectionID: nil, callID: UUID())
        #expect(acting.tabIDs == [tab])
        acting.finish(activity)
        now += 2.9
        acting.expire()
        #expect(acting.tabIDs == [tab])
        now += 0.1
        acting.expire()
        #expect(acting.tabIDs.isEmpty)
    }

    @Test func overlappingOperationsKeepTheTabActiveUntilBothFinish() {
        var now = Date(timeIntervalSince1970: 1_000)
        let acting = AgentActingState(now: { now }, schedulesExpiry: false)
        let tab = UUID(), owner = UUID()
        let first = acting.begin(tabID: tab, ownerID: owner, connectionID: nil, callID: UUID())
        let second = acting.begin(tabID: tab, ownerID: owner, connectionID: nil, callID: UUID())
        acting.finish(first)
        now += 20
        acting.expire()
        #expect(acting.tabIDs == [tab])
        acting.finish(second)
        now += 3
        acting.expire()
        #expect(acting.tabIDs.isEmpty)
    }

    @Test func disconnectingOneConnectionKeepsOtherAgentsOnTheSameTab() {
        let acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        let tab = UUID(), owner = UUID(), plugin = UUID(), first = UUID(), second = UUID()
        _ = acting.begin(tabID: tab, ownerID: owner, connectionID: first, callID: UUID())
        _ = acting.begin(tabID: tab, ownerID: owner, connectionID: second, callID: UUID())
        _ = acting.begin(tabID: tab, ownerID: plugin, connectionID: nil, callID: UUID())
        acting.clear(ownerID: owner, connectionID: first)
        #expect(acting.tabIDs == [tab])
        acting.clear(ownerID: owner)
        #expect(acting.tabIDs == [tab])
        acting.clear(ownerID: plugin)
        #expect(acting.tabIDs.isEmpty)
    }

    @Test func aCancelledCallCannotRestoreItsGlowWhenItFinishes() {
        let acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        let tab = UUID(), owner = UUID(), call = UUID(), otherCall = UUID()
        let cancelled = acting.begin(tabID: tab, ownerID: owner, connectionID: nil, callID: call)
        let other = acting.begin(tabID: tab, ownerID: owner, connectionID: nil, callID: otherCall)
        acting.clear(callID: call)
        acting.finish(cancelled)
        #expect(acting.tabIDs == [tab])
        acting.clear(callID: otherCall)
        acting.finish(other)
        #expect(acting.tabIDs.isEmpty)
    }

    @Test func closingATabAndStoppingAllClearOnlyTheirActivity() {
        let acting = AgentActingState(now: Date.init, schedulesExpiry: false)
        let tab = UUID(), other = UUID(), owner = UUID()
        let closed = acting.begin(tabID: tab, ownerID: owner, connectionID: nil, callID: UUID())
        _ = acting.begin(tabID: other, ownerID: owner, connectionID: nil, callID: UUID())
        acting.clear(tabID: tab)
        acting.finish(closed)
        #expect(acting.tabIDs == [other])
        acting.clear()
        #expect(acting.tabIDs.isEmpty)
    }
}
