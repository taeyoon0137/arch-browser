// When the agent's cursor presses and lets go, which the cursor's press and the page glow's ripples follow.
import CoreGraphics
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@Suite struct AgentPointerPressesTests {
    private func pointer(_ x: CGFloat, _ y: CGFloat, _ kind: AgentActingState.Pointer.Kind, travel: TimeInterval = 0.35, serial: Int = 1) -> AgentActingState.Pointer {
        AgentActingState.Pointer(point: CGPoint(x: x, y: y), kind: kind, travel: travel, serial: serial)
    }

    @Test func aClickPressesAsTheCursorArrivesAndLetsGoAMomentLater() {
        var presses = AgentPointerPresses()
        let steps = presses.next(from: CGPoint(x: 0, y: 0), to: pointer(100, 50, .click))
        #expect(steps.map(\.isRelease) == [false, true])
        #expect(steps.allSatisfy { $0.point == CGPoint(x: 100, y: 50) })
        #expect(steps[0].delay == 0.35)
        #expect(abs(steps[1].delay - (0.35 + AgentPointerPresses.clickHold)) < 1e-9)
        #expect(!presses.isDragging)
    }

    @Test func aClickWhereTheCursorIsPressesAtOnceAndAFirstClickOnceTheCursorHasGrownIn() {
        var presses = AgentPointerPresses()
        #expect(presses.next(from: nil, to: pointer(10, 10, .click)).first?.delay == AgentPointerPresses.appearance)
        #expect(presses.next(from: CGPoint(x: 10, y: 10), to: pointer(10, 10, .click, serial: 2)).first?.delay == 0)
    }

    @Test func aDragPressesAtItsStartAndLetsGoAtItsEnd() {
        var presses = AgentPointerPresses()
        let start = presses.next(from: CGPoint(x: 0, y: 0), to: pointer(20, 20, .drag))
        #expect(start == [AgentPointerPresses.Step(delay: 0.35, point: CGPoint(x: 20, y: 20), isRelease: false)])
        #expect(presses.isDragging)
        let end = presses.next(from: CGPoint(x: 20, y: 20), to: pointer(200, 120, .drag, travel: 0.36, serial: 2))
        #expect(end == [AgentPointerPresses.Step(delay: 0.36, point: CGPoint(x: 200, y: 120), isRelease: true)])
        #expect(!presses.isDragging)
    }

    @Test func anotherActionLetsGoOfADragLeftPressedWhereTheCursorIs() {
        var presses = AgentPointerPresses()
        _ = presses.next(from: nil, to: pointer(20, 20, .drag))
        let steps = presses.next(from: CGPoint(x: 20, y: 20), to: pointer(80, 80, .click, serial: 2))
        #expect(steps.map(\.isRelease) == [true, false, true])
        #expect(steps[0] == AgentPointerPresses.Step(delay: 0, point: CGPoint(x: 20, y: 20), isRelease: true))
    }

    @Test func movesTypingAndScrollsNeitherPressNorLetGo() {
        var presses = AgentPointerPresses()
        #expect(presses.next(from: nil, to: pointer(5, 5, .move)).isEmpty)
        #expect(presses.next(from: CGPoint(x: 5, y: 5), to: pointer(9, 9, .type, serial: 2)).isEmpty)
        #expect(presses.next(from: CGPoint(x: 9, y: 9), to: pointer(50, 50, .scroll, serial: 3)).isEmpty)
    }
}
