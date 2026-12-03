// The zoom indicator's state: each change shows the tab's new factor as a percentage, 100% has no reset button, the idle delay hides it unless the pointer rests on it, and selecting another tab hides it.
import Combine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct PageZoomIndicatorTests {
    private let selection = CurrentValueSubject<UUID?, Never>(nil)
    private let tab = UUID()

    private func makeIndicator(idleDelay: Duration = .seconds(60)) -> PageZoomIndicator {
        selection.send(tab)
        return PageZoomIndicator(selectedTabID: selection, idleDelay: idleDelay)
    }

    @Test func aChangeShowsTheTabsFactor() {
        let indicator = makeIndicator()
        #expect(indicator.shown == nil)
        indicator.show(1.1, for: tab)
        #expect(indicator.shown == .init(tabID: tab, factor: 1.1))
        #expect(indicator.shown?.isActualSize == false)
    }

    @Test func factorsReadAsWholePercentages() {
        let locale = Locale(identifier: "en_US")
        #expect(PageZoomIndicator.label(for: 1.1, locale: locale) == "110%")
        #expect(PageZoomIndicator.label(for: 0.67, locale: locale) == "67%")
        #expect(PageZoomIndicator.label(for: 1, locale: locale) == "100%")
        #expect(PageZoomIndicator.label(for: 2.5, locale: locale) == "250%")
    }

    @Test func resettingShowsActualSizeWithoutTheButton() {
        let indicator = makeIndicator()
        indicator.show(1.25, for: tab)
        indicator.show(1, for: tab)
        #expect(indicator.shown?.factor == 1)
        #expect(indicator.shown?.isActualSize == true)
    }

    @Test func selectingAnotherTabHidesIt() {
        let indicator = makeIndicator()
        indicator.show(1.5, for: tab)
        selection.send(tab)
        #expect(indicator.shown != nil)
        selection.send(UUID())
        #expect(indicator.shown == nil)
        // Coming back does not bring it back.
        selection.send(tab)
        #expect(indicator.shown == nil)
    }

    @Test func idleDelayHidesItUnlessThePointerRests() async throws {
        let indicator = makeIndicator(idleDelay: .milliseconds(50))
        indicator.show(0.9, for: tab)
        indicator.setHovering(true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(indicator.shown != nil)
        indicator.setHovering(false)
        // The delay runs on the main actor, which parallel tests keep busy, so the check waits up to two seconds rather than a fixed time.
        for _ in 0..<100 where indicator.shown != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(indicator.shown == nil)
    }
}
