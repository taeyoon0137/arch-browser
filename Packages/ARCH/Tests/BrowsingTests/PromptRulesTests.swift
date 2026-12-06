// The rules a prompt card follows apart from its views: which buttons Return and Escape press, when Escape waits, when the buttons that grant something arm, how wide a card is in its pane and when it is compact, and where a page's long text ends.
import Foundation
import Testing
@testable import Browsing

@Suite struct PromptKeysTests {
    private static func content(_ buttons: [PromptButton], defaultID: String?, cancelID: String?) -> PromptContent {
        PromptContent(kind: .notice, identity: PromptIdentity(icon: .symbol("globe"), name: "example.com", isSecure: false),
                      buttons: buttons, defaultButtonID: defaultID, cancelButtonID: cancelID)
    }

    @Test func returnPressesTheDefaultButtonAndEscapeTheCancelButton() {
        let content = Self.content([PromptButton(id: "deny", title: "Don\u{2019}t Allow"), PromptButton(id: "allow", title: "Allow", needsArming: true)], defaultID: "allow", cancelID: "deny")
        #expect(PromptKeys.returnButton(in: content) == "allow")
        #expect(PromptKeys.escapeButton(in: content) == "deny")
    }

    @Test func aLoneButtonTakesBothKeys() {
        let content = Self.content([PromptButton(id: "ok", title: "OK")], defaultID: nil, cancelID: nil)
        #expect(PromptKeys.returnButton(in: content) == "ok")
        #expect(PromptKeys.escapeButton(in: content) == "ok")
    }

    @Test func returnNeverPressesADestructiveButton() {
        let content = Self.content([PromptButton(id: "cancel", title: "Cancel"), PromptButton(id: "delete", title: "Delete", isDestructive: true)], defaultID: "delete", cancelID: "cancel")
        #expect(PromptKeys.returnButton(in: content) == nil)
        #expect(PromptKeys.escapeButton(in: content) == "cancel")
    }

    @Test func escapeWaitsWithTheButtonsThatGrantSomething() {
        let permission = [PromptButton(id: "deny", title: "Don\u{2019}t Allow"), PromptButton(id: "allow", title: "Allow", needsArming: true)]
        #expect(PromptKeys.escapeWaits(for: permission, isArmed: false))
        #expect(!PromptKeys.escapeWaits(for: permission, isArmed: true))
        // A card that grants nothing, as a page's confirm, takes Escape at once.
        let confirm = [PromptButton(id: "cancel", title: "Cancel"), PromptButton(id: "ok", title: "OK")]
        #expect(!PromptKeys.escapeWaits(for: confirm, isArmed: false))
    }

    @Test func clearSiteDataGivesBothKeysToCancel() {
        let content = TabPromptContent.clearSiteData(persona: nil, identity: PromptIdentity(icon: .symbol("globe"), name: "example.com", isSecure: true))
        #expect(PromptKeys.returnButton(in: content) == "cancel")
        #expect(PromptKeys.escapeButton(in: content) == "cancel")
        #expect(content.buttons.first { $0.id == "clear" }?.isDestructive == true)
    }
}

@Suite struct PromptArmingTests {
    @Test func buttonsArmHalfASecondAfterTheCardShowsAndAgainAfterARestart() {
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        var arming = PromptArming(shownAt: start)
        #expect(!arming.isArmed(at: start))
        #expect(!arming.isArmed(at: start.addingTimeInterval(0.49)))
        #expect(arming.isArmed(at: start.addingTimeInterval(0.5)))
        #expect(arming.armedAt == start.addingTimeInterval(0.5))

        let back = start.addingTimeInterval(10)
        arming.restart(at: back)
        #expect(!arming.isArmed(at: back.addingTimeInterval(0.2)))
        #expect(arming.isArmed(at: back.addingTimeInterval(0.6)))
    }
}

@Suite struct PromptLayoutTests {
    @Test func aCardIsAtMost420PointsAndLeavesTheEdgesOfItsPane() {
        #expect(PromptLayout.cardWidth(inPaneWidth: 1_200) == 420)
        #expect(PromptLayout.cardWidth(inPaneWidth: 444) == 420)
        #expect(PromptLayout.cardWidth(inPaneWidth: 400) == 376)
        #expect(PromptLayout.cardWidth(inPaneWidth: 224) == 200)
        // Less than 200 left: the pane less 4 points a side.
        #expect(PromptLayout.cardWidth(inPaneWidth: 210) == 202)
        #expect(PromptLayout.cardWidth(inPaneWidth: 127) == 119)
        #expect(PromptLayout.cardWidth(inPaneWidth: 4) == 0)
        #expect(PromptLayout.maximumHeight(inPaneHeight: 500) == 484)
    }

    /// A card, and the surface around it, take the card's own height and stop at the pane's limit, past which the card scrolls; it never fills the pane below its last row.
    @Test func aCardTakesItsOwnHeightUpToTheLimit() {
        let limit = PromptLayout.maximumHeight(inPaneHeight: 800)
        #expect(PromptLayout.cardHeight(ideal: 180, maximum: limit) == 180)
        #expect(PromptLayout.cardHeight(ideal: 1_200, maximum: limit) == limit)
        #expect(PromptLayout.cardHeight(ideal: 180, maximum: -4) == 0)
    }

    /// A card that holds its page sits in the pane's center and moves only for the leading room; one that leaves the page working sits 12 points from the trailing edge where the pane has room.
    @Test func aCardThatLeavesThePageWorkingSitsAtTheTrailingEdge() {
        #expect(PromptLayout.cardOffset(inPaneWidth: 1_220, cardWidth: 420, leadingClearance: 0, atTrailingEdge: false) == 0)
        #expect(PromptLayout.cardOffset(inPaneWidth: 500, cardWidth: 420, leadingClearance: 60, atTrailingEdge: false) == 20)
        #expect(PromptLayout.cardOffset(inPaneWidth: 1_220, cardWidth: 420, leadingClearance: 0, atTrailingEdge: true) == 388)
        // A narrow pane leaves no room to move, and the leading room still applies.
        #expect(PromptLayout.cardOffset(inPaneWidth: 444, cardWidth: 420, leadingClearance: 0, atTrailingEdge: true) == 0)
        #expect(PromptLayout.cardOffset(inPaneWidth: 500, cardWidth: 420, leadingClearance: 60, atTrailingEdge: true) == 28)
    }

    @Test func aCardNarrowerThan320PointsIsCompact() {
        #expect(PromptLayout.layout(forCardWidth: 420) == .regular)
        #expect(PromptLayout.layout(forCardWidth: 320) == .regular)
        #expect(PromptLayout.layout(forCardWidth: 319) == .compact)
        #expect(PromptLayout.compact.spacing(12) == 9)
        #expect(PromptLayout.regular.spacing(12) == 12)
    }

    /// While an agent uses the tab, the card hangs 8 points below the tab-in-use banner's bottom edge and is shorter by as much, so that the banner and the card never overlap; without a banner it hangs from the pane's top.
    @Test func aCardHangsBelowTheTabInUseBanner() {
        #expect(PromptLayout.cardTop(belowClearance: 0) == 0)
        #expect(PromptLayout.cardTop(belowClearance: 54) == 62)
        #expect(PromptLayout.maximumHeight(inPaneHeight: 500, top: 0) == 484)
        #expect(PromptLayout.maximumHeight(inPaneHeight: 500, top: 62) == 422)
        #expect(PromptLayout.maximumHeight(inPaneHeight: 40, top: 62) == 0)
    }

    @MainActor @Test func theBannersBottomIsKeptPerTabUntilItGoes() {
        let clearances = PaneTopClearances()
        let tab = UUID(), other = UUID()
        clearances.setBottom(53.4, for: tab)
        #expect(clearances.bottom(for: tab) == 54)
        #expect(clearances.bottom(for: other) == 0)
        clearances.setBottom(0, for: tab)
        #expect(clearances.bottom(for: tab) == 0 && clearances.bottoms.isEmpty)
    }
}

@Suite struct PageAuthoredTextTests {
    @Test func aPagesTextEndsAtTenThousandCharacters() {
        let long = PageAuthoredText(text: String(repeating: "a", count: 10_001))
        #expect(long.text.count == 10_001)
        #expect(long.text.hasSuffix("a\u{2026}"))
        let exact = PageAuthoredText(caption: "The site says", text: String(repeating: "b", count: 10_000))
        #expect(exact.text.count == 10_000 && !exact.text.hasSuffix("\u{2026}"))
        #expect(exact.caption == "The site says")
    }
}
