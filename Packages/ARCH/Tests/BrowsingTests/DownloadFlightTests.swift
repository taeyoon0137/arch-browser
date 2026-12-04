// A download's start flies its file icon from the user's recent click, or the middle of the page, to the library button, or to the sidebar's edge while no button is on screen; a tab in the background or a hidden window shows nothing, and Reduce Motion only highlights the button. Flights started close together each run and land on their own.
import AppKit
import ARCHEngine
import Controls
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct DownloadFlightTests {
    private let page = CGRect(x: 300, y: 40, width: 800, height: 600)
    private let window = 7

    @Test func aRecentClickInThePageStartsTheFlight() {
        let click = PageClick(location: CGPoint(x: 420, y: 500), time: 100, windowNumber: window)
        #expect(DownloadFlight.startPoint(lastClick: click, now: 101.5, pageFrame: page, windowNumber: window) == click.location)
        #expect(DownloadFlight.startPoint(lastClick: click, now: 100 + DownloadFlight.clickWindow, pageFrame: page, windowNumber: window) == click.location)
    }

    @Test func anOldMissingOrForeignClickStartsAtThePageMiddle() {
        let middle = CGPoint(x: 700, y: 340)
        let click = PageClick(location: CGPoint(x: 420, y: 500), time: 100, windowNumber: window)
        #expect(DownloadFlight.startPoint(lastClick: click, now: 102.5, pageFrame: page, windowNumber: window) == middle)
        #expect(DownloadFlight.startPoint(lastClick: nil, now: 100, pageFrame: page, windowNumber: window) == middle)
        #expect(DownloadFlight.startPoint(lastClick: click, now: 101, pageFrame: page, windowNumber: window + 1) == middle)
        let outside = PageClick(location: CGPoint(x: 100, y: 500), time: 100, windowNumber: window)
        #expect(DownloadFlight.startPoint(lastClick: outside, now: 101, pageFrame: page, windowNumber: window) == middle)
        // A click recorded after the download's time is no click that started it.
        #expect(DownloadFlight.startPoint(lastClick: click, now: 99, pageFrame: page, windowNumber: window) == middle)
    }

    @Test func aBackgroundTabOrHiddenWindowShowsNothing() {
        let click = PageClick(location: CGPoint(x: 420, y: 500), time: 100, windowNumber: window)
        #expect(DownloadFlight.plan(isTabOnScreen: false, isWindowVisible: true, reducesMotion: false, lastClick: click, now: 101, pageFrame: page, windowNumber: window) == .none)
        #expect(DownloadFlight.plan(isTabOnScreen: true, isWindowVisible: false, reducesMotion: false, lastClick: click, now: 101, pageFrame: page, windowNumber: window) == .none)
        #expect(DownloadFlight.plan(isTabOnScreen: false, isWindowVisible: true, reducesMotion: true, lastClick: click, now: 101, pageFrame: page, windowNumber: window) == .none)
        #expect(DownloadFlight.plan(isTabOnScreen: true, isWindowVisible: true, reducesMotion: false, lastClick: click, now: 101, pageFrame: page, windowNumber: window) == .flight(start: click.location))
    }

    @Test func reduceMotionHighlightsTheButtonWithoutAFlight() {
        #expect(DownloadFlight.plan(isTabOnScreen: true, isWindowVisible: true, reducesMotion: true, lastClick: nil, now: 1, pageFrame: page, windowNumber: window) == .highlight)
        let center = ArchFlightCenter(fallbackEnd: DownloadFlight.fallbackEnd(in:))
        center.highlightTarget()
        #expect(center.highlights == 1 && center.flights.isEmpty && center.arrivals == 0)
    }

    @Test func theFlightEndsOnTheButtonOrAtTheSidebarEdge() {
        let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let button = CGRect(x: 6, y: 762, width: 30, height: 28)
        let onButton = ArchFlightCenter.destination(targetFrame: button, bounds: bounds, fallback: DownloadFlight.fallbackEnd(in:))
        #expect(onButton.point == CGPoint(x: 21, y: 776) && onButton.reachesTarget)
        // With the sidebar hidden no button is on screen, so the icon ends at the leading edge, at the height of the button's place, and fades there.
        let atEdge = ArchFlightCenter.destination(targetFrame: nil, bounds: bounds, fallback: DownloadFlight.fallbackEnd(in:))
        #expect(atEdge.point == CGPoint(x: BrowserWindowView.pageMargin, y: 800 - SidebarView.bottomMargin - SidebarBottomBar.height / 2) && !atEdge.reachesTarget)
        #expect(!ArchFlightCenter.destination(targetFrame: .zero, bounds: bounds, fallback: DownloadFlight.fallbackEnd(in:)).reachesTarget)
        // A button laid out outside the window, as the closed library panel's, is no target.
        let outside = ArchFlightCenter.destination(targetFrame: CGRect(x: -300, y: 762, width: 30, height: 28), bounds: bounds, fallback: DownloadFlight.fallbackEnd(in:))
        #expect(outside.point == atEdge.point && !outside.reachesTarget)
    }

    @Test func aDownloadThatACardHoldsKeepsTheClickFromItsCreation() {
        let click = PageClick(location: CGPoint(x: 420, y: 500), time: 100, windowNumber: window)
        // The 2-second limit applies as the engine creates the download.
        #expect(DownloadFlight.recentClick(click, now: 101.5) == click)
        #expect(DownloadFlight.recentClick(click, now: 102.5) == nil && DownloadFlight.recentClick(nil, now: 100) == nil)
        // An Allow on the card 30 seconds later still flies from the kept click.
        let view = NSView(frame: page)
        let kept = DownloadFlight.keptClick(DownloadFlight.recentClick(click, now: 101), inView: nil, of: nil, showingIn: view, now: 131)
        #expect(DownloadFlight.plan(isTabOnScreen: true, isWindowVisible: true, reducesMotion: false, lastClick: kept, now: 131, pageFrame: page, windowNumber: window) == .flight(start: click.location))
        // One that came too long before the download starts at the middle of the page.
        let none = DownloadFlight.keptClick(DownloadFlight.recentClick(click, now: 103), inView: nil, of: nil, showingIn: view, now: 131)
        #expect(none == nil && DownloadFlight.plan(isTabOnScreen: true, isWindowVisible: true, reducesMotion: false, lastClick: none, now: 131, pageFrame: page, windowNumber: window) == .flight(start: CGPoint(x: 700, y: 340)))
        // Its place in a view that is in no window falls back to its place in the window.
        #expect(DownloadFlight.keptClick(click, inView: CGPoint(x: 1, y: 1), of: view, showingIn: view, now: 131)?.location == click.location)
    }

    @Test func aPrivateWindowOrAPageInFullScreenShowsNothing() {
        let click = PageClick(location: CGPoint(x: 420, y: 500), time: 100, windowNumber: window)
        #expect(DownloadFlight.plan(isTabOnScreen: true, isWindowVisible: true, isPrivate: true, reducesMotion: false, lastClick: click, now: 101, pageFrame: page, windowNumber: window) == .none)
        #expect(DownloadFlight.plan(isTabOnScreen: true, isWindowVisible: true, isPrivate: true, reducesMotion: true, lastClick: click, now: 101, pageFrame: page, windowNumber: window) == .none)
        #expect(DownloadFlight.plan(isTabOnScreen: true, isWindowVisible: true, isPageFullscreen: true, reducesMotion: false, lastClick: click, now: 101, pageFrame: page, windowNumber: window) == .none)
    }

    @Test func aDownloadThatEndedWhileItWaitedDoesNotStart() {
        #expect(DownloadFlight.starts(in: .inProgress) && DownloadFlight.starts(in: .paused))
        #expect(!DownloadFlight.starts(in: .cancelled) && !DownloadFlight.starts(in: .completed) && !DownloadFlight.starts(in: .failed))
        // One turn later, a small file that already finished still flies; one cancelled or failed by then does not.
        #expect(DownloadFlight.stillShows(in: .completed) && DownloadFlight.stillShows(in: .inProgress) && DownloadFlight.stillShows(in: .paused))
        #expect(!DownloadFlight.stillShows(in: .cancelled) && !DownloadFlight.stillShows(in: .failed))
    }

    @Test func theFlightComesFromTheTabThatShowsThePage() {
        func tab() -> Tab { Tab(id: UUID(), webContents: UnloadedWebContents(url: nil, title: "", engine: .webKit, state: nil), spaceID: nil, isPinned: false, personaID: Persona.defaultID) }
        let source = tab(), downloadOnly = tab(), other = tab()
        downloadOnly.opener = source.webContents
        let tabs = [source, downloadOnly, other]
        #expect(DownloadFlight.source(of: source.webContents, in: tabs, isDownloadOnly: { _ in false })?.tab === source)
        // A tab that only pointed at the file flies from the tab whose page opened it, which its window shows again once it closes.
        let fromDownloadOnly = DownloadFlight.source(of: downloadOnly.webContents, in: tabs, isDownloadOnly: { $0 === downloadOnly })
        #expect(fromDownloadOnly?.tab === source && fromDownloadOnly?.pageView == nil)
        // A tab that shows its own page flies from itself even with an opener.
        #expect(DownloadFlight.source(of: downloadOnly.webContents, in: tabs, isDownloadOnly: { _ in false })?.tab === downloadOnly)
        // A popup in Peek flies from its own page, over the tab under it.
        let popupPage = UnloadedWebContents(url: nil, title: "", engine: .webKit, state: nil)
        let popup = PagePreview(webContents: popupPage, personaID: Persona.defaultID, requestedEngine: .webKit, openedURL: URL(string: "https://example.com")!)
        popup.hostTab = other
        let fromPopup = DownloadFlight.source(of: popupPage, in: tabs, isDownloadOnly: { _ in false })
        #expect(fromPopup?.tab === other && fromPopup?.pageView === popupPage.view)
        // A tab that only pointed at the file, opened by the popup, flies from the popup over its tab.
        downloadOnly.opener = popupPage
        let fromPopupOpener = DownloadFlight.source(of: downloadOnly.webContents, in: tabs, isDownloadOnly: { $0 === downloadOnly })
        #expect(fromPopupOpener?.tab === other && fromPopupOpener?.pageView === popupPage.view)
        // A popup that only pointed at the file closes, so its download flies over the tab's page.
        let fileOnly = UnloadedWebContents(url: nil, title: "", engine: .webKit, state: nil)
        let fileOnlyPopup = PagePreview(webContents: fileOnly, personaID: Persona.defaultID, requestedEngine: .webKit, openedURL: URL(string: "https://example.com/a.pdf")!)
        fileOnlyPopup.hostTab = other
        fileOnlyPopup.hostTabID = other.id
        #expect(fileOnlyPopup.webContents(fileOnly, shouldDownload: URL(string: "https://example.com/a.pdf")!, hasPage: false) && fileOnlyPopup.isDownloadOnly)
        let fromFileOnly = DownloadFlight.source(of: fileOnly, in: tabs, isDownloadOnly: { _ in false })
        #expect(fromFileOnly?.tab === other && fromFileOnly?.pageView == nil)
        withExtendedLifetime(fileOnlyPopup) {}
        #expect(DownloadFlight.source(of: nil, in: tabs, isDownloadOnly: { _ in false }) == nil)
        #expect(DownloadFlight.source(of: UnloadedWebContents(url: nil, title: "", engine: .webKit, state: nil), in: tabs, isDownloadOnly: { _ in false }) == nil)
        withExtendedLifetime(popup) {}
    }

    @Test func aHighlightKeepsTheTargetShownUntilItEnds() {
        let center = ArchFlightCenter(fallbackEnd: DownloadFlight.fallbackEnd(in:))
        #expect(!center.wantsTargetShown)
        center.highlightTarget()
        center.highlightTarget()
        #expect(center.isHighlighting && center.wantsTargetShown)
        // The first highlight's end leaves the later one going.
        center.endHighlight(1)
        #expect(center.isHighlighting)
        center.endHighlight(2)
        #expect(!center.isHighlighting && !center.wantsTargetShown)
    }

    @Test func theFlightAndThePageCornerButtonShareOneShadow() {
        #expect(ArchShadow.soft == ArchShadow(opacity: 0.15, radius: 3, y: 1))
    }

    @Test func twoFlightsStartedTogetherEachLandOnTheirOwn() {
        let center = ArchFlightCenter(fallbackEnd: DownloadFlight.fallbackEnd(in:))
        let image = NSImage(size: NSSize(width: 16, height: 16))
        let first = ArchFlight(image: image, start: CGPoint(x: 500, y: 300), end: CGPoint(x: 21, y: 776), reachesTarget: true)
        let second = ArchFlight(image: image, start: CGPoint(x: 600, y: 200), end: CGPoint(x: 21, y: 776), reachesTarget: true)
        center.launch(first)
        center.launch(second)
        #expect(center.flights.map(\.id) == [first.id, second.id])
        // Each reaches the target and bounces it, then leaves once it has settled.
        center.arrive(first.id)
        #expect(center.flights.count == 2 && center.arrivals == 1)
        center.arrive(first.id)
        #expect(center.arrivals == 1)
        center.land(first.id)
        #expect(center.flights.map(\.id) == [second.id] && center.arrivals == 1)
        center.land(second.id)
        #expect(center.flights.isEmpty && center.arrivals == 2)
        // A flight lands once.
        center.land(second.id)
        #expect(center.arrivals == 2)
    }

    @Test func aFlightToTheEdgeDoesNotBounceTheButton() {
        let center = ArchFlightCenter(fallbackEnd: DownloadFlight.fallbackEnd(in:))
        let flight = ArchFlight(image: NSImage(size: NSSize(width: 16, height: 16)), start: .zero, end: CGPoint(x: 8, y: 776), reachesTarget: false)
        center.launch(flight)
        center.land(flight.id)
        #expect(center.flights.isEmpty && center.arrivals == 0)
    }

    @Test func theMotionArcsShrinksAndFades() {
        let motion = ArchFlightMotion.standard
        #expect((0.6...0.8).contains(motion.duration + motion.settleDuration))
        let start = CGPoint(x: 600, y: 400), end = CGPoint(x: 20, y: 780)
        #expect(motion.point(from: start, to: end, progress: 0) == start && motion.point(from: start, to: end, progress: 1) == end)
        // The middle rises above the straight line between the ends, and at most half the arc's height above the higher end.
        let middle = motion.point(from: start, to: end, progress: 0.5)
        #expect(middle.y < (start.y + end.y) / 2 && middle.y >= min(start.y, end.y) - motion.arcHeight / 2)
        // Whole and opaque until it overlaps the target, smaller at the target's middle, and gone once it has settled.
        #expect(motion.scale(remaining: 400, settle: 0) == 1 && motion.scale(remaining: motion.contactDistance, settle: 0) == 1)
        #expect(abs(motion.scale(remaining: 0, settle: 0) - motion.contactScale) < 0.0001 && abs(motion.scale(remaining: 0, settle: 1) - motion.endScale) < 0.0001)
        #expect(motion.opacity(remaining: 400, settle: 1) == 1 && motion.opacity(remaining: 0, settle: 0) == 1 && motion.opacity(remaining: 0, settle: motion.fadeStart) == 1)
        #expect(motion.opacity(remaining: 0, settle: 1) == 0)
        #expect(motion.imageSize >= 40 && motion.bounceScale == 1.25)
    }

    @Test func aContextMenuDownloadFliesFromTheClickThatOpenedTheMenu() {
        let tab = Tab(id: UUID(), webContents: UnloadedWebContents(url: nil, title: "", engine: .webKit, state: nil), spaceID: nil, isPinned: false, personaID: Persona.defaultID)
        tab.userDidClickInPage(at: CGPoint(x: 420, y: 500), time: 100, windowNumber: window, opensMenu: true)
        tab.renewPageClickForMenuDownload(now: 130)
        #expect(DownloadFlight.startPoint(lastClick: tab.lastPageClick, now: 131, pageFrame: page, windowNumber: window) == CGPoint(x: 420, y: 500))
        // A left click opens no menu, so a menu download long after it starts at the middle of the page.
        tab.userDidClickInPage(at: CGPoint(x: 420, y: 500), time: 140, windowNumber: window, opensMenu: false)
        tab.renewPageClickForMenuDownload(now: 170)
        #expect(DownloadFlight.startPoint(lastClick: tab.lastPageClick, now: 171, pageFrame: page, windowNumber: window) == CGPoint(x: 700, y: 340))
    }

    @Test func theIconFollowsTheFileType() {
        #expect(DownloadFlight.icon(forFileNamed: "report.pdf").size.width > 0)
        #expect(DownloadFlight.icon(forFileNamed: "no-extension").size.width > 0)
    }
}
