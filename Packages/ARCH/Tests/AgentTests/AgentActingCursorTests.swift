// The agent's cursor (docs/agents.md, Agent activity): `AgentActingState` keeps each tab's last pointer action only while an agent uses the tab, and the action tools set it right when their input goes, at the point that trusted input sends at a zoom of 1, or at the element's center for DOM events, and clear it with the tab's last activity.
import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct AgentActingCursorTests {
    private final class Clock {
        var date = Date(timeIntervalSinceReferenceDate: 0)
    }

    @Test func aTabsPointerLastsOnlyWhileAnAgentUsesTheTab() {
        let clock = Clock()
        let acting = AgentActingState(now: { clock.date }, schedulesExpiry: false)
        let tab = UUID(), other = UUID(), owner = UUID()
        // A tab no agent uses takes no pointer, so a late action cannot bring the cursor back.
        acting.point(on: tab, at: CGPoint(x: 10, y: 20), kind: .click)
        #expect(acting.pointer(on: tab) == nil)
        let activity = acting.begin(tabID: tab, ownerID: owner, connectionID: nil, callID: UUID())
        acting.point(on: tab, at: CGPoint(x: 10, y: 20), kind: .move, travel: 0.4)
        let first = acting.pointer(on: tab)
        #expect(first?.point == CGPoint(x: 10, y: 20) && first?.kind == .move && first?.travel == 0.4)
        // A second click at the same point is a change of its own.
        acting.point(on: tab, at: CGPoint(x: 10, y: 20), kind: .click)
        #expect(acting.pointer(on: tab)?.kind == .click && acting.pointer(on: tab)?.travel == AgentActingState.pointerTravel)
        #expect(acting.pointer(on: tab)?.serial != first?.serial)
        #expect(acting.pointer(on: other) == nil)
        // The pointer stays between consecutive operations, and goes with the tab's last activity.
        acting.finish(activity)
        #expect(acting.pointer(on: tab) != nil)
        clock.date += AgentActingState.idleInterval + 1
        acting.expire()
        #expect(acting.tabIDs.isEmpty && acting.pointer(on: tab) == nil)
        // Stopping the agent in the tab takes the pointer away too.
        _ = acting.begin(tabID: tab, ownerID: owner, connectionID: nil, callID: UUID())
        acting.point(on: tab, at: CGPoint(x: 1, y: 2), kind: .type)
        acting.clear(ownerID: owner, tabID: tab)
        #expect(acting.pointer(on: tab) == nil)
    }

    @Test func actionsSetThePointerWhereTheirInputGoes() async throws {
        let fixture = try await PageFixture("input", trustedInput: true, zoomFactor: 2)
        let clock = Clock()
        let acting = AgentActingState(now: { clock.date }, schedulesExpiry: false)
        fixture.toolHost.acting = acting
        let lines = await fixture.outline()
        func center(_ id: String) async throws -> CGPoint {
            let json = try await fixture.page.evaluate("(() => { const box = document.getElementById('\(id)').getBoundingClientRect(); return JSON.stringify([box.x + box.width / 2, box.y + box.height / 2]); })()") as? String
            let values = try JSONDecoder().decode([Double].self, from: Data(try #require(json).utf8))
            return CGPoint(x: values[0], y: values[1])
        }
        func ref(_ name: String) throws -> AgentJSON { .string(try #require(fixture.ref("\u{201C}\(name)\u{201D}", in: lines), "\(name)")) }
        // A trusted click: at the point the input went, divided by the page's zoom.
        let click = await fixture.call("click", ["tab": "t1", "ref": try ref("Go")])
        #expect(click.structured?["inputKind"] == "trusted", "\(click.text)")
        guard case .click(let sent, _, _)? = fixture.input?.calls.last else { Issue.record("No click went"); return }
        #expect(acting.pointer(on: fixture.tabID)?.kind == .click)
        #expect(acting.pointer(on: fixture.tabID)?.point == CGPoint(x: sent.x / 2, y: sent.y / 2))
        #expect(acting.pointer(on: fixture.tabID)?.point == (try await center("go")))
        // Typing: at the field's center.
        let typed = await fixture.call("type", ["tab": "t1", "ref": try ref("Name"), "text": "Robin"])
        #expect(typed.structured?["inputKind"] == "trusted", "\(typed.text)")
        #expect(acting.pointer(on: fixture.tabID)?.kind == .type)
        #expect(acting.pointer(on: fixture.tabID)?.point == (try await center("name")))
        // A select box goes as DOM events, at the element's center too.
        let select = await fixture.call("select_option", ["tab": "t1", "ref": try ref("Size"), "values": ["Large"]])
        #expect(select.status == .ok && select.structured?["inputKind"] == "dom", "\(select.text)")
        let selectCenter = try await center("size")
        let shown = try #require(acting.pointer(on: fixture.tabID))
        #expect(shown.kind == .type && abs(shown.point.x - selectCenter.x) < 0.5 && abs(shown.point.y - selectCenter.y) < 0.5)
        // The cursor leaves once the agent no longer uses the tab.
        clock.date += AgentActingState.idleInterval + 1
        acting.expire()
        #expect(acting.pointer(on: fixture.tabID) == nil)
    }
}
