// The Google account tab's state: it rests as the handle, grows for two seconds when a Google service page opens in another account, after the account rule moved a navigation, or after the account changed, and not on another page of the same account; the pointer grows it and its leaving shrinks it after a moment; a click opens the list, which Escape, a click outside, or a choice closes back to the handle; and a prompt card hides it. A hand-run clock stands in for the main queue's timers.
import AppKit
import ARCHEngine
import ARCHTestSupport
@testable import Browsing
import Foundation
import SwiftUI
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

@Suite @MainActor struct GoogleAccountTabModelTests {
    private let clock = ManualClock()

    private func model() -> GoogleAccountTabModel {
        let clock = clock
        return GoogleAccountTabModel { clock.schedule($0, $1) }
    }

    @Test func aServicePageThatOpensGrowsTheTabForTwoSeconds() {
        let tab = model()
        #expect(tab.shape == .handle)
        tab.pageDidCommit(isServicePage: false, account: 1)
        #expect(tab.shape == .handle)
        tab.pageDidCommit(isServicePage: true, account: 1)
        #expect(tab.shape == .expanded)
        clock.advance(1.9)
        #expect(tab.shape == .expanded)
        clock.advance(0.2)
        #expect(tab.shape == .handle)
    }

    @Test func anotherPageOfTheSameAccountLeavesTheHandle() {
        let tab = model()
        tab.pageDidCommit(isServicePage: true, account: 1)
        clock.advance(2)
        tab.pageDidCommit(isServicePage: true, account: 1)
        #expect(tab.shape == .handle)
        // Back from a page outside Google, it counts as opening again.
        tab.pageDidCommit(isServicePage: false, account: 1)
        tab.pageDidCommit(isServicePage: true, account: 1)
        #expect(tab.shape == .expanded)
    }

    @Test func aChangedAccountGrowsTheTab() {
        let tab = model()
        tab.pageDidCommit(isServicePage: true, account: 0)
        clock.advance(2)
        tab.pageDidCommit(isServicePage: true, account: 2)
        #expect(tab.shape == .expanded)
        clock.advance(2)
        #expect(tab.shape == .handle)
    }

    @Test func aNavigationTheRuleMovedGrowsTheTabEvenInTheSameAccount() {
        let tab = model()
        tab.pageDidCommit(isServicePage: true, account: 1)
        clock.advance(2)
        tab.navigationMovedToAccount()
        #expect(tab.shape == .handle)
        tab.pageDidCommit(isServicePage: true, account: 1)
        #expect(tab.shape == .expanded)
        clock.advance(2)
        // The mark goes with that commit.
        tab.pageDidCommit(isServicePage: true, account: 1)
        #expect(tab.shape == .handle)
    }

    @Test func onlyASwitchedAccountSaysSoInTheBar() {
        let tab = model()
        tab.pageDidCommit(isServicePage: false, account: 0)
        tab.pageDidCommit(isServicePage: true, account: 0)
        #expect(tab.shape == .expanded && !tab.announcesSwitch)
        clock.advance(2)
        tab.pageDidCommit(isServicePage: true, account: 2)
        #expect(tab.shape == .expanded && tab.announcesSwitch)
        clock.advance(2)
        #expect(tab.shape == .handle && !tab.announcesSwitch)
        tab.navigationMovedToAccount()
        tab.pageDidCommit(isServicePage: true, account: 2)
        #expect(tab.announcesSwitch)
        clock.advance(2)
        tab.pointerDidEnter()
        #expect(tab.shape == .expanded && !tab.announcesSwitch)
    }

    @Test func aNewAnnouncementRestartsTheTwoSeconds() {
        let tab = model()
        tab.pageDidCommit(isServicePage: true, account: 1)
        clock.advance(1.5)
        tab.pageDidCommit(isServicePage: true, account: 2)
        clock.advance(1.5)
        #expect(tab.shape == .expanded)
        clock.advance(0.5)
        #expect(tab.shape == .handle)
    }

    @Test func aPaneThatShowsAServicePageItHasNotSeenCountsAsOpening() {
        let tab = model()
        tab.paneDidAppear(isServicePage: true, account: 1)
        #expect(tab.shape == .expanded)
        clock.advance(2)
        // A tab that already knows its page does not grow again when its pane shows it.
        tab.paneDidAppear(isServicePage: true, account: 1)
        #expect(tab.shape == .handle)
    }

    @Test func thePointerGrowsTheTabUntilShortlyAfterItLeaves() {
        let tab = model()
        tab.pointerDidEnter()
        #expect(tab.shape == .expanded)
        tab.pointerDidExit()
        #expect(tab.shape == .expanded)
        clock.advance(GoogleAccountTabModel.hoverExitDelay)
        #expect(tab.shape == .handle)
        // Coming back before the delay keeps it grown.
        tab.pointerDidEnter()
        tab.pointerDidExit()
        clock.advance(0.1)
        tab.pointerDidEnter()
        clock.advance(1)
        #expect(tab.shape == .expanded)
    }

    @Test func thePointerHoldsTheTabPastTheAnnouncement() {
        let tab = model()
        tab.pageDidCommit(isServicePage: true, account: 1)
        tab.pointerDidEnter()
        clock.advance(3)
        #expect(tab.shape == .expanded)
        tab.pointerDidExit()
        clock.advance(GoogleAccountTabModel.hoverExitDelay)
        #expect(tab.shape == .handle)
    }

    @Test func aClickOpensTheListAndClosingItGoesBackToTheHandle() {
        let tab = model()
        tab.pointerDidEnter()
        tab.toggleList()
        #expect(tab.shape == .list)
        // The pointer leaving does not close the list, nor does the announcement's end.
        tab.pointerDidExit()
        clock.advance(3)
        #expect(tab.shape == .list)
        tab.closeList()
        #expect(tab.shape == .handle)
        // A second click on the tab closes it too.
        tab.toggleList()
        tab.toggleList()
        #expect(tab.shape == .handle)
    }

    @Test func aPageOutsideGoogleClosesTheList() {
        let tab = model()
        tab.pageDidCommit(isServicePage: true, account: 1)
        tab.toggleList()
        tab.pageDidCommit(isServicePage: false, account: 1)
        #expect(tab.shape == .handle)
    }

    @Test func aPromptCardHidesTheTabAndItComesBackAsTheHandle() {
        let tab = model()
        tab.pageDidCommit(isServicePage: true, account: 1)
        tab.toggleList()
        tab.setHidden(true)
        #expect(tab.isHidden)
        #expect(tab.shape == .handle)
        // Nothing grows it while hidden.
        tab.pageDidCommit(isServicePage: true, account: 2)
        tab.pointerDidEnter()
        tab.toggleList()
        #expect(tab.shape == .handle)
        tab.setHidden(false)
        #expect(!tab.isHidden)
        #expect(tab.shape == .handle)
    }

    /// The tab's own policy and commit drive its account tab: Arch's rewrite of a link from outside grows it once the page commits.
    @Test func aTabsRewrittenNavigationGrowsItsAccountTab() async throws {
        let suite = TestDefaults()
        defer { suite.remove() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite.name, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let accounts = GoogleAccounts(directory: directory, defaults: suite.defaults)
        let persona = UUID()
        accounts.setCurrentIndex(1, in: persona)
        let contents = UnloadedWebContents(url: URL(string: "https://mail.google.com/mail/u/1/"), title: "", engine: .chromium, state: nil)
        let tab = Tab(id: UUID(), webContents: contents, spaceID: nil, isPinned: false, personaID: persona)
        tab.googleAccounts = accounts
        let inbox = try #require(URL(string: "https://mail.google.com/mail/u/1/"))
        tab.webContents(contents, didCommitDocumentAt: inbox)
        #expect(tab.googleAccountTab.shape == .expanded)
        tab.googleAccountTab.setHidden(true)
        tab.googleAccountTab.setHidden(false)
        // Another page of the same account leaves the handle.
        tab.webContents(contents, didCommitDocumentAt: try #require(URL(string: "https://mail.google.com/mail/u/1/#sent")))
        #expect(tab.googleAccountTab.shape == .handle)
        // A Drive link from the address field, which names no account, loads again under account 1, and its commit grows the tab.
        let action = EngineNavigationAction(url: try #require(URL(string: "https://drive.google.com/drive/")), disposition: .currentTab, isUserInitiated: true, isAppLoad: true)
        #expect(tab.webContents(contents, decidePolicyFor: action) == .cancel)
        tab.webContents(contents, didCommitDocumentAt: try #require(URL(string: "https://drive.google.com/drive/u/1/")))
        #expect(tab.googleAccountTab.shape == .expanded)
    }
}

/// A hanging layer over a page in one hosting view, as a pane's overlays sit over its engine view: AppKit sends a click, a right-click, or a scroll to the view its hit test returns, so a point outside the pill must reach the page's view and a point on the tab must not.
@Suite @MainActor struct PageHangingLayerHitTests {
    @Test func onlyTheHangingTabTakesPointsAndThePageKeepsTheRest() throws {
        let page = NSView()
        let root = WebContentsHostView(contentView: page, cornerRadius: 0)
            .overlay {
                PageHangingLayer { _ in
                    Color.clear
                        .frame(width: 80, height: 28)
                        .modifier(PromptSurface(shape: Capsule()))
                        .contentShape(Rectangle())
                        .onTapGesture {}
                }
            }
            .frame(width: 400, height: 300)
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let content = try #require(window.contentView)
        func hitsPage(_ point: NSPoint) -> Bool {
            guard let hit = content.hitTest(point) else { return false }
            return hit === page || hit.isDescendant(of: page) || hit is WebContentsHostView.ContainerView
        }
        // AppKit's coordinates start at the bottom: the tab hangs at the top center.
        #expect(hitsPage(NSPoint(x: 200, y: 150)))
        #expect(hitsPage(NSPoint(x: 20, y: 295)))
        #expect(hitsPage(NSPoint(x: 200, y: 240)))
        #expect(!hitsPage(NSPoint(x: 200, y: 290)))
        #expect(!window.isVisible)
    }
}

@Suite struct ContrastForegroundTests {
    private let fills: [SRGBColor] = [
        SRGBColor(red: 0, green: 0.478, blue: 1), SRGBColor(red: 1, green: 0.584, blue: 0), SRGBColor(red: 1, green: 0.8, blue: 0),
        SRGBColor(red: 0.204, green: 0.78, blue: 0.349), SRGBColor(red: 0.686, green: 0.322, blue: 0.871), SRGBColor(red: 0.1, green: 0.1, blue: 0.12),
        SRGBColor(red: 0.95, green: 0.95, blue: 0.95), SRGBColor(red: 0.5, green: 0.5, blue: 0.5),
    ]

    @Test func theForegroundReachesFiveToOneOrFallsBackToBlackOrWhite() {
        for fill in fills {
            let mark = ContrastForeground.color(on: fill)
            let basis = ContrastForeground.rounded(fill)
            #expect(mark.contrast(with: basis) >= ContrastForeground.minimumContrast || mark == .black || mark == .white)
        }
    }

    @Test func theForegroundKeepsTheFillsHueWhereABrightnessReachesTheContrast() {
        let orange = SRGBColor(red: 1, green: 0.584, blue: 0)
        let mark = ContrastForeground.color(on: orange)
        #expect(mark != .black && mark != .white)
        #expect(abs(ContrastForeground.hsb(of: mark).hue - ContrastForeground.hsb(of: ContrastForeground.rounded(orange)).hue) < 2)
        #expect(ContrastForeground.hsb(of: mark).brightness < ContrastForeground.hsb(of: orange).brightness)
    }

    @Test func thePlainMarkFollowsOKLabLightness() {
        // Blue, red, and purple read better with white though WCAG favors black on them; yellow and light gray take black.
        #expect(ContrastForeground.tone(on: SRGBColor(red: 0, green: 0.478, blue: 1)) == .white)
        #expect(ContrastForeground.tone(on: SRGBColor(red: 1, green: 0.231, blue: 0.188)) == .white)
        #expect(ContrastForeground.tone(on: SRGBColor(red: 0.686, green: 0.322, blue: 0.871)) == .white)
        #expect(ContrastForeground.tone(on: SRGBColor(red: 1, green: 0.8, blue: 0)) == .black)
        #expect(ContrastForeground.tone(on: SRGBColor(red: 0.95, green: 0.95, blue: 0.95)) == .black)
        #expect(abs(ContrastForeground.oklabLightness(of: .white) - 1) < 0.001)
        #expect(abs(ContrastForeground.oklabLightness(of: .black)) < 0.001)
    }

    @Test func aDarkFillTakesALighterMark() {
        let navy = SRGBColor(red: 0.05, green: 0.1, blue: 0.3)
        #expect(ContrastForeground.hsb(of: ContrastForeground.color(on: navy)).brightness > ContrastForeground.hsb(of: navy).brightness)
    }
}
