// The agents indicator's rules and state: it shows while an agent acts but not while the window's agent panel is open or something covers the page area; a window lists only its own private session's turns, or those of no private window; it rests as a circle, bursts for two seconds when a listed session's turn starts while it shows, but not for turns that ran when it first saw them; the pointer and a click grow it into the card, telling the view when that should tap the trackpad, and Escape closes the card however it opened; a prompt card that would reach under it hangs below it. A hand-run clock stands in for the main queue's timers.
@testable import Browsing
import Foundation
import Testing

/// Timers that run only when the test moves the clock.
@MainActor private final class ManualClock {
    private var now: TimeInterval = 0
    private var timers: [(id: Int, due: TimeInterval, work: @MainActor () -> Void)] = []
    private var nextID = 0

    func schedule(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> (@MainActor () -> Void) {
        let id = nextID
        nextID += 1
        timers.append((id, now + delay, work))
        return { [weak self] in self?.timers.removeAll { $0.id == id } }
    }

    func advance(_ seconds: TimeInterval) {
        now += seconds
        while let index = timers.indices.filter({ timers[$0].due <= now }).min(by: { timers[$0].due < timers[$1].due }) {
            let timer = timers.remove(at: index)
            timer.work()
        }
    }
}

@Suite @MainActor struct AgentActivityIndicatorModelTests {
    private let clock = ManualClock()

    private func model() -> AgentActivityIndicatorModel {
        let clock = clock
        return AgentActivityIndicatorModel { clock.schedule($0, $1) }
    }

    // MARK: Rules

    /// A session row's second line: place, then the stage or else the state, then the turn's running time, which gains hours after an hour.
    @Test func aSessionRowNamesItsStageAndRunningTime() {
        #expect(AgentActivityIndicatorModel.sessionDetail(place: "Work / Research", status: "Working", stage: "탭 정리 확인", elapsed: 84) == "Work / Research \u{00B7} 탭 정리 확인 \u{00B7} 1:24")
        #expect(AgentActivityIndicatorModel.sessionDetail(place: "Work / Research", status: "Working", stage: nil, elapsed: 5) == "Work / Research \u{00B7} Working \u{00B7} 0:05")
        #expect(AgentActivityIndicatorModel.sessionDetail(place: "Work / Research", status: "Starting", stage: "", elapsed: nil) == "Work / Research \u{00B7} Starting")
        #expect(AgentActivityIndicatorModel.elapsedText(3725) == "1:02:05")
        #expect(AgentActivityIndicatorModel.elapsedText(-3) == "0:00")
    }

    @Test func showsWhileAnAgentActsUnlessThePanelIsOpenOrThePageAreaIsCovered() {
        #expect(AgentActivityIndicatorModel.isShown(isAgentPanelOpen: false, isSuppressed: false))
        #expect(!AgentActivityIndicatorModel.isShown(isAgentPanelOpen: true, isSuppressed: false))
        #expect(!AgentActivityIndicatorModel.isShown(isAgentPanelOpen: false, isSuppressed: true))
        // With no agent acting the indicator stays, invisible, so that the pointer over its corner offers Open Agent.
        #expect(AgentActivityIndicatorModel.isVisible(isShown: true, isAnyAgentActing: true))
        #expect(!AgentActivityIndicatorModel.isVisible(isShown: true, isAnyAgentActing: false))
        #expect(!AgentActivityIndicatorModel.isVisible(isShown: false, isAnyAgentActing: true))
    }

    @Test func aWindowListsOnlyItsOwnPrivateSessionsRunningTurns() {
        let privateID = UUID()
        // An ordinary window lists sessions of no private window, and only while their turn runs.
        #expect(AgentActivityIndicatorModel.lists(sessionPrivateID: nil, isTurnRunning: true, windowPrivateID: nil))
        #expect(!AgentActivityIndicatorModel.lists(sessionPrivateID: nil, isTurnRunning: false, windowPrivateID: nil))
        #expect(!AgentActivityIndicatorModel.lists(sessionPrivateID: privateID, isTurnRunning: true, windowPrivateID: nil))
        // A private window lists its own private session's and no other's.
        #expect(AgentActivityIndicatorModel.lists(sessionPrivateID: privateID, isTurnRunning: true, windowPrivateID: privateID))
        #expect(!AgentActivityIndicatorModel.lists(sessionPrivateID: nil, isTurnRunning: true, windowPrivateID: privateID))
        #expect(!AgentActivityIndicatorModel.lists(sessionPrivateID: UUID(), isTurnRunning: true, windowPrivateID: privateID))
    }

    // MARK: Bursts

    @Test func aTurnThatStartsBurstsForTwoSecondsThenSettles() {
        let indicator = model()
        let session = UUID()
        indicator.turnsDidChange(running: [], isShown: false)
        // The indicator shows as the turn starts, which bursts it.
        indicator.turnsDidChange(running: [session], isShown: true)
        #expect(indicator.shape == .burst(session))
        clock.advance(1.9)
        #expect(indicator.shape == .burst(session))
        clock.advance(0.2)
        #expect(indicator.shape == .circle)
    }

    @Test func turnsRunningAtTheFirstReportDoNotBurst() {
        let indicator = model()
        indicator.turnsDidChange(running: [UUID()], isShown: true)
        #expect(indicator.shape == .circle)
    }

    @Test func aTurnThatStartsWhileHiddenDoesNotBurstLater() {
        let indicator = model()
        let first = UUID(), second = UUID()
        indicator.turnsDidChange(running: [first], isShown: true)
        // The agent panel is open: the turn is recorded but shows nothing.
        indicator.turnsDidChange(running: [first, second], isShown: false)
        #expect(indicator.shape == .circle)
        indicator.turnsDidChange(running: [first, second], isShown: true)
        #expect(indicator.shape == .circle)
    }

    @Test func theLatestStartedTurnBurstsAndRestartsTheTimer() {
        let indicator = model()
        let first = UUID(), second = UUID()
        indicator.turnsDidChange(running: [], isShown: true)
        indicator.turnsDidChange(running: [first], isShown: true)
        clock.advance(1.5)
        indicator.turnsDidChange(running: [first, second], isShown: true)
        #expect(indicator.shape == .burst(second))
        clock.advance(1.5)
        #expect(indicator.shape == .burst(second))
        clock.advance(0.6)
        #expect(indicator.shape == .circle)
    }

    @Test func aSessionWhoseTurnEndsAndStartsAgainBurstsAgain() {
        let indicator = model()
        let session = UUID()
        indicator.turnsDidChange(running: [session], isShown: true)
        indicator.turnsDidChange(running: [], isShown: true)
        indicator.turnsDidChange(running: [session], isShown: true)
        #expect(indicator.shape == .burst(session))
    }

    @Test func restingEndsABurstAtOnce() {
        let indicator = model()
        let session = UUID()
        indicator.turnsDidChange(running: [], isShown: true)
        indicator.turnsDidChange(running: [session], isShown: true)
        indicator.rest()
        #expect(indicator.shape == .circle)
        clock.advance(3)
        #expect(indicator.shape == .circle)
    }

    // MARK: Pointer and clicks

    @Test func thePointerOpensTheCardAndItsLeavingClosesItAfterAMoment() {
        let indicator = model()
        #expect(indicator.pointerDidEnter())
        #expect(indicator.shape == .list)
        // The pointer moving inside the card reports no new opening.
        #expect(!indicator.pointerDidEnter())
        indicator.pointerDidExit()
        clock.advance(0.3)
        #expect(indicator.shape == .list)
        // Coming back before the delay keeps it open without another tap.
        #expect(!indicator.pointerDidEnter())
        indicator.pointerDidExit()
        clock.advance(0.5)
        #expect(indicator.shape == .circle)
    }

    @Test func thePointerOverABurstOpensTheCardAndTheBurstEndsUnderIt() {
        let indicator = model()
        let session = UUID()
        indicator.turnsDidChange(running: [], isShown: true)
        indicator.turnsDidChange(running: [session], isShown: true)
        #expect(indicator.pointerDidEnter())
        #expect(indicator.shape == .list)
        clock.advance(2.5)
        indicator.pointerDidExit()
        clock.advance(0.5)
        #expect(indicator.shape == .circle)
    }

    @Test func aClickKeepsTheCardOpenUntilClosed() {
        let indicator = model()
        #expect(indicator.toggleList())
        #expect(indicator.shape == .list)
        indicator.pointerDidEnter()
        indicator.pointerDidExit()
        clock.advance(1)
        #expect(indicator.shape == .list)
        // A second click on the circle closes it, with no tap.
        #expect(!indicator.toggleList())
        #expect(indicator.shape == .circle)
    }

    @Test func aClickOnACardThePointerOpenedPinsItWithoutAnotherTap() {
        let indicator = model()
        #expect(indicator.pointerDidEnter())
        #expect(!indicator.toggleList())
        #expect(indicator.isListOpen)
        indicator.closeList()
        #expect(indicator.shape == .circle)
    }

    @Test func escapeClosesACardThePointerOpened() {
        let indicator = model()
        #expect(indicator.pointerDidEnter())
        // Escape or a click outside closes the card, though no click opened it.
        indicator.closeList()
        #expect(indicator.shape == .circle)
        // The pointer leaving afterward changes nothing.
        indicator.pointerDidExit()
        clock.advance(1)
        #expect(indicator.shape == .circle)
    }

    // MARK: Room for the indicator

    @Test func aPromptCardThatWouldReachUnderTheIndicatorHangsBelowIt() {
        let reach = AgentActivityIndicator.reach
        // A card at the pane's trailing edge, 12 points in, hangs the banner gap below the indicator.
        #expect(PromptLayout.cardTop(belowClearance: 0, cornerReach: reach, trailingGap: 12) == reach + PromptLayout.clearanceGap)
        // A centered card far enough from the trailing edge keeps its place, and so does any card without the indicator.
        #expect(PromptLayout.cardTop(belowClearance: 0, cornerReach: reach, trailingGap: reach) == 0)
        #expect(PromptLayout.cardTop(belowClearance: 0, cornerReach: 0, trailingGap: 12) == 0)
        // Under a tab-in-use banner that reaches lower than the indicator, the card hangs below the banner.
        #expect(PromptLayout.cardTop(belowClearance: 80, cornerReach: reach, trailingGap: 12) == 80 + PromptLayout.clearanceGap)
        #expect(PromptLayout.cardTop(belowClearance: 20, cornerReach: reach, trailingGap: 12) == reach + PromptLayout.clearanceGap)
    }
}
