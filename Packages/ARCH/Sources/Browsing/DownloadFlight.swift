// When a download starts in a tab on screen, its file type's icon flies from the user's click, or the middle of the page, to the library button at the leading end of the sidebar's bottom bar, which shows downloads (`ArchFlight.swift`). Under Reduce Motion the button only lights up briefly. A tab in the background, or one in no visible window, shows nothing.
import AppKit
import ARCHEngine
import Controls
import UniformTypeIdentifiers

/// The last left or right click that reached a tab's page, in its window's coordinates, at the time the event gives (seconds since the system started).
struct PageClick: Equatable {
    let location: CGPoint
    let time: TimeInterval
    let windowNumber: Int
    /// Whether the click opens the page's context menu, whose download items then fly from it (`Tab.renewPageClickForMenuDownload(now:)`).
    var opensMenu = false
}

/// What a download that starts shows in a window.
enum DownloadFlight: Equatable {
    /// Nothing: the tab is in the background, its page is not in the window that shows it, or that window is not visible, is private, or shows the page in full screen.
    case none
    /// The library button lights up briefly, under Reduce Motion.
    case highlight
    /// The file's icon flies from `start`, in the window's coordinates.
    case flight(start: CGPoint)

    /// How recent a click must be to start the flight, in seconds.
    static let clickWindow: TimeInterval = 2

    /// The flight's start: the last click in the page when it came at most `clickWindow` seconds before `now` in the same window and inside the page, else the middle of the page.
    static func startPoint(lastClick: PageClick?, now: TimeInterval, pageFrame: CGRect, windowNumber: Int) -> CGPoint {
        if let click = lastClick, click.windowNumber == windowNumber, (0...clickWindow).contains(now - click.time), pageFrame.contains(click.location) {
            return click.location
        }
        return CGPoint(x: pageFrame.midX, y: pageFrame.midY)
    }

    /// The click that started a download that the engine creates at `now`: the last click in its page when it came at most `clickWindow` seconds before. The download keeps it, so that its start flies from the click also when a card or a save panel holds the download for longer (`DownloadEntry.flightClick`).
    static func recentClick(_ click: PageClick?, now: TimeInterval) -> PageClick? {
        guard let click, (0...clickWindow).contains(now - click.time) else { return nil }
        return click
    }

    /// The kept click as the start's window shows it at `now`: at its place in the page view it was recorded over (`inView`, in that view's coordinates) while that view still shows the start in a window, as after the window has resized, and otherwise at its place in the window.
    @MainActor static func keptClick(_ click: PageClick?, inView point: CGPoint?, of clickView: NSView?, showingIn view: NSView, now: TimeInterval) -> PageClick? {
        guard let click else { return nil }
        var location = click.location
        if let point, let clickView, clickView === view, view.window != nil { location = view.convert(point, to: nil) }
        return PageClick(location: location, time: now, windowNumber: click.windowNumber, opensMenu: click.opensMenu)
    }

    /// What the download shows: nothing for a page that is not on screen in its window, a window that is not visible, a private window, which has no library button, or a page in full screen, which covers the sidebar; a highlight under Reduce Motion; and otherwise a flight from `startPoint`.
    static func plan(isTabOnScreen: Bool, isWindowVisible: Bool, isPrivate: Bool = false, isPageFullscreen: Bool = false, reducesMotion: Bool,
                     lastClick: PageClick?, now: TimeInterval, pageFrame: CGRect, windowNumber: Int) -> DownloadFlight {
        guard isTabOnScreen, isWindowVisible, !isPrivate, !isPageFullscreen else { return .none }
        if reducesMotion { return .highlight }
        return .flight(start: startPoint(lastClick: lastClick, now: now, pageFrame: pageFrame, windowNumber: windowNumber))
    }

    /// Whether a download in `state` that has just got its destination still starts: not one that ended, as by Cancel, while it waited for a card or a save panel.
    static func starts(in state: EngineDownloadState) -> Bool {
        state == .inProgress || state == .paused
    }

    /// Whether a download that waited one turn of the run loop after it got its destination still shows its start: not one that was cancelled or failed by then, but one that already finished, as a small file does.
    static func stillShows(in state: EngineDownloadState) -> Bool {
        state != .cancelled && state != .failed
    }

    /// Where a download from `page` flies from, chosen as the engine creates the download, before a tab or a popup that only pointed at the file closes: the tab with that page, or, for a tab that only pointed at the file, the tab whose page opened it, or the tab under the popup in Peek that opened it; for a popup in Peek, the tab under it, from the popup's page while the popup shows one, and from the tab's page for a popup that only pointed at the file, which closes. Nil for a page of no tab.
    @MainActor static func source(of page: (any EngineWebContents)?, in tabs: [Tab], isDownloadOnly: (Tab) -> Bool) -> (tab: Tab, pageView: NSView?)? {
        guard let page else { return nil }
        if let popup = page.uiDelegate as? PagePreview, popup.webContents === page {
            return popup.hostTab.map { ($0, popup.isDownloadOnly ? nil : popup.webContents.view) }
        }
        guard let tab = tabs.first(where: { $0.webContents === page }) else { return nil }
        guard isDownloadOnly(tab), let opener = tab.opener else { return (tab, nil) }
        if let openerTab = tabs.first(where: { $0.webContents === opener }) { return (openerTab, nil) }
        if let popup = opener.uiDelegate as? PagePreview, let host = popup.hostTab { return (host, popup.webContents.view) }
        return (tab, nil)
    }

    /// Where a flight ends with no library button on screen, as while the sidebar is hidden: the window's leading edge, at the height of the button's place in the sidebar, where it fades.
    static func fallbackEnd(in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX + BrowserWindowView.pageMargin, y: bounds.maxY - SidebarView.bottomMargin - SidebarBottomBar.height / 2)
    }

    /// The system's icon for the file's type, from its name's extension, or a plain document's.
    static func icon(forFileNamed name: String) -> NSImage {
        let ext = (name as NSString).pathExtension
        let type = ext.isEmpty ? nil : UTType(filenameExtension: ext)
        return NSWorkspace.shared.icon(for: type ?? .data)
    }
}

extension BrowserSession {
    /// Shows a download's start in the window that shows the tab it came from (`DownloadEntry.flightTab`), over that tab's page or the popup in Peek it came from. Each download shows it once, at the first destination it gets, and one that ended while it waited for a card or a save panel shows nothing. It waits one turn of the run loop, so that a tab that only pointed at the file has closed and its window shows the tab that opened it again.
    func showDownloadStart(_ entry: DownloadEntry, savingTo url: URL) {
        guard !entry.didShowStart, DownloadFlight.starts(in: entry.item.state) else { return }
        entry.didShowStart = true
        DispatchQueue.main.async { [weak self, weak entry] in
            guard let self, let entry, DownloadFlight.stillShows(in: entry.item.state), let tab = entry.flightTab,
                  let windowModel = self.windows.first(where: { $0.tabsOnScreen.contains { $0 === tab } }) else { return }
            // A popup in Peek whose page left the window shows the start over the tab's page.
            let view = entry.flightPageView.flatMap { $0.window == nil ? nil : $0 } ?? tab.webContents.view
            let window = view.window
            let now = ProcessInfo.processInfo.systemUptime
            let plan = DownloadFlight.plan(isTabOnScreen: window != nil && window === windowModel.nsWindow,
                                           isWindowVisible: window.map { $0.isVisible && !$0.isMiniaturized } ?? false,
                                           isPrivate: windowModel.isPrivate, isPageFullscreen: windowModel.isPageFullscreen,
                                           reducesMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                                           lastClick: DownloadFlight.keptClick(entry.flightClick, inView: entry.flightClickInView, of: entry.flightClickView, showingIn: view, now: now),
                                           now: now, pageFrame: view.convert(view.bounds, to: nil), windowNumber: window?.windowNumber ?? 0)
            switch plan {
            case .none: break
            case .highlight: windowModel.downloadFlights.highlightTarget()
            case .flight(let start): windowModel.downloadFlights.launch(DownloadFlight.icon(forFileNamed: url.lastPathComponent), fromWindowPoint: start)
            }
        }
    }
}
