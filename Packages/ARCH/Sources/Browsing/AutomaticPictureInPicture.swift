// Follows the selected page's visibility. The engines keep ownership of automatic presentations separately from page and manual requests.
import AppKit
import ARCHEngine
import Combine
import Foundation

public enum AutomaticPictureInPictureSetting {
    public static let defaultsKey = "ARCHAutomaticPictureInPicture"
    public static let enabledByDefault = true
    public static var title: String { localized("Automatic Picture in Picture") }

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) == nil ? enabledByDefault : defaults.bool(forKey: defaultsKey)
    }
}

/// The selected page is out of view when its window is fully covered, on another Space, minimized, or hidden with the app. Focus alone does not count: a window that stays visible on one display while the user works in another app, or in another window, keeps its video inline.
struct PictureInPictureVisibility {
    var windowIsVisible: Bool
    var windowIsMinimized: Bool
    var appIsHidden: Bool

    var showsInline: Bool { windowIsVisible && !windowIsMinimized && !appIsHidden }

    init(windowIsVisible: Bool, windowIsMinimized: Bool, appIsHidden: Bool) {
        self.windowIsVisible = windowIsVisible
        self.windowIsMinimized = windowIsMinimized
        self.appIsHidden = appIsHidden
    }

    @MainActor init(_ window: NSWindow?) {
        self.init(windowIsVisible: window?.isVisible == true && window?.occlusionState.contains(.visible) == true,
                  windowIsMinimized: window?.isMiniaturized == true, appIsHidden: NSApp?.isHidden == true)
    }
}

@MainActor final class AutomaticPictureInPicture {
    private weak var previouslyFocused: (any EngineWebContents)?
    private weak var previouslyFocusedWindow: NSWindow?
    private var request: Request?
    /// Only the latest departure waits behind an outstanding stop. Returning or disabling cancels it.
    private struct Departure {
        let contents: any EngineWebContents
        weak var sourceWindow: NSWindow?
    }
    private var pendingDeparture: Departure?
    /// A page left for another browser window while its own window still shows it. It departs once that window no longer shows it, as when the new window covers it.
    private struct Waiting {
        weak var contents: (any EngineWebContents)?
        weak var sourceWindow: NSWindow?
    }
    private var waitingInOtherWindow: [Waiting] = []
    private var canStart: (any EngineWebContents, (any EngineWebContents)?) -> Bool = { _, _ in true }
    /// Whether a browser window other than the active one still shows the page inline, as after the user moves to another visible window.
    var showsInOtherWindow: (any EngineWebContents) -> Bool = { _ in false }
    private var observers: Set<AnyCancellable> = []

    private final class Request {
        let contents: any EngineWebContents
        var shouldStop = false
        var isStarting = true
        var isStopping = false
        var hasObservedActive = false
        var stopWasSentBeforeStart = false
        init(_ contents: any EngineWebContents) { self.contents = contents }
    }

    func observe(_ session: BrowserSession) {
        canStart = { [weak session] candidate, stopped in
            guard let session, session.allTabs.contains(where: { $0.webContents === candidate }) else { return false }
            return !session.allTabs.contains { $0.webContents !== stopped && $0.webContents.isInPictureInPicture }
        }
        showsInOtherWindow = { [weak session] contents in
            guard let session else { return false }
            return session.windows.contains { model in
                guard model !== session.activeWindow, let tab = model.selectedTab, tab.webContents === contents else { return false }
                return model.shows(tab) && !model.isSelectedPageCovered && PictureInPictureVisibility(model.nsWindow).showsInline
            }
        }
        // The page's visibility decides, not focus: deactivating Arch or giving the keyboard to another window leaves a visible page inline.
        let notifications: [Notification.Name] = [NSWindow.didChangeOcclusionStateNotification, NSWindow.willMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification, NSApplication.didHideNotification, NSApplication.didUnhideNotification]
        // Of the defaults, only the setting's own value matters; other keys change often, as the developer tools' size on each step of a drag.
        let defaults = session.userDefaults
        let setting = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in AutomaticPictureInPictureSetting.isEnabled(in: defaults) }
            .prepend(AutomaticPictureInPictureSetting.isEnabled(in: defaults))
            .removeDuplicates()
            .dropFirst()
            .map { _ in Notification(name: UserDefaults.didChangeNotification) }
        let publishers = notifications.map { NotificationCenter.default.publisher(for: $0).eraseToAnyPublisher() }
            + [NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification).eraseToAnyPublisher(),
               setting.eraseToAnyPublisher()]
        for publisher in publishers {
            publisher
                .receive(on: DispatchQueue.main)
                .sink { [weak self, weak session] note in
                    guard let self, let session else { return }
                    if let window = note.object as? NSWindow, session.window(for: window) == nil { return }
                    // AppKit posts this before the window reports itself minimized.
                    let leavingView = note.name == NSWindow.willMiniaturizeNotification
                    // Ignore a late report from the previous window after another browser window already became main.
                    if let window = note.object as? NSWindow, leavingView, window !== session.activeWindow?.nsWindow { return }
                    self.refresh(session, leavingView: leavingView)
                }
                .store(in: &observers)
        }
    }

    func refresh(_ session: BrowserSession, leavingView: Bool = false) {
        let model = session.activeWindow
        let visibility = PictureInPictureVisibility(model?.nsWindow)
        let tab = model?.selectedTab
        let contents = tab.flatMap { tab in model?.shows(tab) == true && model?.isSelectedPageCovered == false && tab.isLoaded ? tab.webContents : nil }
        let presentations = session.allTabs.map(\.webContents).filter { $0.isInPictureInPicture }
        update(selected: contents, isVisible: visibility.showsInline && !leavingView,
               enabled: AutomaticPictureInPictureSetting.isEnabled(in: session.userDefaults),
               hasPictureInPicture: !presentations.isEmpty, activePresentations: presentations)
    }

    /// Called after a selection changes, before the old page's view leaves its window, and for window visibility notifications. `isVisible` says whether the active window shows its selected page on screen. Repeated notifications make only one request, and a page that another visible window still shows makes none.
    func update(selected: (any EngineWebContents)?, isVisible: Bool, enabled: Bool, hasPictureInPicture: Bool,
                activePresentations: [any EngineWebContents] = []) {
        var previous = previouslyFocused
        var sourceWindow = previouslyFocusedWindow ?? previous?.view.window
        previouslyFocused = isVisible ? selected : nil
        previouslyFocusedWindow = isVisible ? selected?.view.window : nil
        if let pendingDeparture, !enabled || isInline(pendingDeparture.contents) { self.pendingDeparture = nil }
        waitingInOtherWindow.removeAll { !enabled || $0.contents == nil || (isVisible && $0.contents === selected) }
        // Native reports can arrive after the entry result. Only a presentation observed active can be retired from its later inactive report.
        if let request {
            if request.contents.isInPictureInPicture { request.hasObservedActive = true }
            else if request.hasObservedActive && !request.isStarting && !request.isStopping { self.request = nil }
        }
        if let request, !enabled || isInline(request.contents) { stop(request) }
        // A timed-out entry can arrive later and fail its first exit after Swift released the request.
        // The engine's ownership check makes these retries harmless for manual and page presentations.
        for contents in activePresentations where contents !== selected && (!enabled || showsInOtherWindow(contents)) {
            stopUntracked(contents)
        }
        if !enabled || isVisible, let selected { stopUntracked(selected) }
        guard enabled else { return }
        if let page = previous, showsInOtherWindow(page), !page.isInPictureInPicture,
           !waitingInOtherWindow.contains(where: { $0.contents === page }) {
            waitingInOtherWindow.append(Waiting(contents: page, sourceWindow: sourceWindow))
        }
        if previous == nil || previous.map(isInline) == true {
            // Until a start answers, the pages that left view stay in the list, where `finished` finds them if it fails.
            if let request, request.isStarting, !request.shouldStop { return }
            guard let departure = takeDeparture() else { return }
            previous = departure.contents
            sourceWindow = departure.sourceWindow
        }
        guard let previous, !previous.isInPictureInPicture || (request?.shouldStop == true && request?.contents === previous) else { return }
        if let request {
            // A quick return and second departure waits for the first request to finish stopping. An inactive report without an observed start is also reconciled through the owned stop, rather than abandoning an entry whose native report was late.
            guard request.shouldStop || (!request.isStarting && !request.contents.isInPictureInPicture),
                  !hasPictureInPicture || request.contents.isInPictureInPicture else { return }
            pendingDeparture = Departure(contents: previous, sourceWindow: sourceWindow)
            stop(request)
        } else if !hasPictureInPicture {
            start(previous, sourceWindow: sourceWindow)
        }
    }

    /// Whether a window shows the page: the active one, as of the last update, or another.
    private func isInline(_ page: any EngineWebContents) -> Bool {
        previouslyFocused === page || showsInOtherWindow(page)
    }

    /// Takes the page left last among the waiting ones that no window shows any more.
    private func takeDeparture() -> Departure? {
        for (index, waiting) in waitingInOtherWindow.enumerated().reversed() {
            guard let page = waiting.contents, !isInline(page), !page.isInPictureInPicture else { continue }
            waitingInOtherWindow.remove(at: index)
            return Departure(contents: page, sourceWindow: waiting.sourceWindow ?? page.view.window)
        }
        return nil
    }

    private func stopUntracked(_ contents: any EngineWebContents) {
        guard contents !== request?.contents, contents.isInPictureInPicture else { return }
        contents.setAutomaticPictureInPicture(false, sourceWindow: nil) { _ in }
    }

    private func start(_ contents: any EngineWebContents, sourceWindow: NSWindow?, afterStopping stopped: (any EngineWebContents)? = nil) {
        guard !showsInOtherWindow(contents), (!contents.isInPictureInPicture || contents === stopped), canStart(contents, stopped) else { return }
        let pending = Request(contents)
        request = pending
        contents.setAutomaticPictureInPicture(true, sourceWindow: sourceWindow) { [weak self, weak pending] started in
            guard let self, let pending, self.request === pending else { return }
            pending.isStarting = false
            pending.hasObservedActive = pending.contents.isInPictureInPicture
            if pending.shouldStop {
                // The script may have begun after the earlier stop was sent.
                if started { self.stop(pending) }
                else if !pending.isStopping { self.finished(pending, stopped: false) }
            } else if !started {
                self.finished(pending, stopped: false)
            } else {
                // Only one page shows in picture in picture, so ending this one later must not start another that left view before.
                self.waitingInOtherWindow.removeAll { $0.contents.map(self.isInline) != true }
            }
        }
    }

    private func stop(_ pending: Request) {
        pending.shouldStop = true
        guard !pending.isStopping, !pending.isStarting || !pending.stopWasSentBeforeStart else { return }
        if pending.isStarting { pending.stopWasSentBeforeStart = true }
        pending.isStopping = true
        pending.contents.setAutomaticPictureInPicture(false, sourceWindow: nil) { [weak self, weak pending] stopped in
            guard let self, let pending, self.request === pending else { return }
            pending.isStopping = false
            if !pending.isStarting { self.finished(pending, stopped: stopped) }
        }
    }

    private func finished(_ pending: Request, stopped: Bool) {
        // A refused exit still belongs to us. A later return or settings change may retry it.
        if pending.shouldStop && !stopped && pending.contents.isInPictureInPicture { return }
        request = nil
        guard let next = pendingDeparture ?? takeDeparture() else { return }
        pendingDeparture = nil
        start(next.contents, sourceWindow: next.sourceWindow, afterStopping: stopped ? pending.contents : nil)
    }

    /// Replacing a selected tab's engine keeps its focus without creating a departure from the old page.
    func contentsWillBeReplaced(_ contents: any EngineWebContents, with replacement: any EngineWebContents) {
        if previouslyFocused === contents { previouslyFocused = replacement }
        if let index = waitingInOtherWindow.firstIndex(where: { $0.contents === contents }) { waitingInOtherWindow[index].contents = replacement }
    }

    /// The engine has closed or replaced this page and owns ending its native presentations.
    func contentsDidRetire(_ contents: any EngineWebContents) {
        if previouslyFocused === contents {
            previouslyFocused = nil
            previouslyFocusedWindow = nil
        }
        if pendingDeparture?.contents === contents { pendingDeparture = nil }
        waitingInOtherWindow.removeAll { $0.contents === contents }
        if let request, request.contents === contents { finished(request, stopped: true) }
    }

    /// Closing a browser window is not a focus transition that should open a new presentation.
    func windowWillClose(_ window: BrowserWindowModel) {
        if let contents = window.selectedTab?.webContents {
            if previouslyFocused === contents { previouslyFocused = nil }
            if pendingDeparture?.contents === contents { pendingDeparture = nil }
            waitingInOtherWindow.removeAll { $0.contents === contents }
        }
        if let request, window.shownTabIDs.contains(where: { id in window.session.allTabs.first { $0.id == id }?.webContents === request.contents }) {
            stop(request)
        }
    }
}
