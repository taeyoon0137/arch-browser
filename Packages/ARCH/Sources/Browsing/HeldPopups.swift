// A site's Pop-ups answer, Block, Ask, or Allow (`docs/features.md`, row 26), and the windows that Ask holds for a tab: a window a page opens without the user's click or key waits out of sight, with its opener, until the user opens it from the pane's notice (`HeldPopupsLayer`) or discards it.
import ARCHEngine
import Foundation

/// What happens to a window a tab's page opens, by the site's Pop-ups answer. A link the user opens in a new tab is no pop-up, and an agent's tab follows its session's mode alone, so both always open.
public enum PopupPolicy {
    /// The three answers a site can have. A site without a saved answer asks.
    public enum Choice: String, CaseIterable, Hashable, Sendable {
        /// Every window a page opens is refused, also one the user's click opens.
        case block
        /// A window the user's click or key opens opens; any other waits until the user opens it.
        case ask
        /// Every window opens.
        case allow

        /// The choice a saved answer means: Allow, Block, or Ask without one.
        public init(_ decision: SitePermissionStore.Decision?) {
            switch decision {
            case .allow?: self = .allow
            case .deny?: self = .block
            case nil: self = .ask
            }
        }

        /// The answer the store keeps for the choice: none for Ask, which is the default.
        public var decision: SitePermissionStore.Decision? {
            switch self {
            case .block: .deny
            case .ask: nil
            case .allow: .allow
            }
        }

        public var title: String {
            switch self {
            case .block: localized("Block")
            // Its own key: the page question's Ask is another word in Korean.
            case .ask: String(localized: "popups.ask", defaultValue: "Ask", bundle: .module)
            case .allow: localized("Allow")
            }
        }
    }

    /// What becomes of a window a page opened.
    enum Action: Equatable {
        /// It opens as a tab's popups do (Peek for a popup window, a tab otherwise).
        case open
        /// It waits, unseen, in the tab's held pop-ups.
        case hold
        /// It closes at once.
        case refuse
    }

    /// The action for a window the page opened: `isUserInitiatedLink` for a link the user opened in a new tab, `isUserInitiated` for one opened during the user's click or key.
    static func action(for choice: Choice, isAgentTab: Bool, isUserInitiatedLink: Bool, isUserInitiated: Bool) -> Action {
        guard !isAgentTab, !isUserInitiatedLink else { return .open }
        switch choice {
        case .allow: return .open
        case .block: return .refuse
        case .ask: return isUserInitiated ? .open : .hold
        }
    }

    /// Whether the navigation check refuses a new window before the engine makes it: on a blocked site, a window that is no link the user opened, in a tab that is not an agent's.
    static func refuses(_ action: EngineNavigationAction, choice: Choice, isAgentTab: Bool) -> Bool {
        choice == .block && !isAgentTab && action.disposition != .currentTab && !action.isLinkActivation && !action.opensLinkInNewTab
    }
}

/// The windows a tab's page opened that Ask holds, oldest first, at most `maximumCount`, and how its pane's notice shows them: grown into a bar when one arrives, then after `announcementDuration` back to a small handle, which the pointer grows again. Each held page keeps its opener; it plays no sound while held, downloads nothing, its own windows close, and one that closes itself leaves the list. The session gives the model `close`, which closes a page it no longer holds. The timing goes through `schedule`, so tests can run it by hand.
@MainActor final class HeldPopups: ObservableObject {
    /// One held window.
    final class Entry: Identifiable {
        let id = UUID()
        let page: any EngineWebContents
        /// The address the page asked to open, if it named one.
        let targetURL: URL?
        let disposition: EngineNavigationDisposition
        fileprivate var watcher: Watcher?
        /// Whether holding the page muted it, so that letting it go unmutes it again.
        fileprivate var mutedByHold = false

        init(page: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition) {
            self.page = page
            self.targetURL = targetURL
            self.disposition = disposition
        }

        /// The address the held window shows or is about to load.
        var address: URL? { page.url ?? targetURL }
    }

    /// The most windows a tab holds; a page that opens more loses its oldest held ones, which close.
    static let maximumCount = 5
    /// How long the notice stays grown after a window arrives.
    static let announcementDuration: TimeInterval = 4
    /// How long it stays grown after the pointer leaves it.
    static let hoverExitDelay: TimeInterval = 0.4

    @Published private(set) var entries: [Entry] = []
    /// Whether the notice shows as the bar rather than the handle.
    @Published private(set) var isExpanded = false

    /// Closes a page the model gives up. The session sets it; without it, a page is left to its engine.
    var close: ((any EngineWebContents) -> Void)?

    private var isAnnouncing = false
    private var isHovering = false
    private var cancelAnnouncement: (@MainActor () -> Void)?
    private var cancelHoverExit: (@MainActor () -> Void)?
    private let schedule: GoogleAccountTabModel.Schedule

    init(schedule: @escaping GoogleAccountTabModel.Schedule = GoogleAccountTabModel.mainQueue) {
        self.schedule = schedule
    }

    /// Holds `page`, which a page of the tab opened without the user's gesture, muted while it waits out of sight, and grows the notice. Beyond `maximumCount`, the oldest held windows close.
    func hold(_ page: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition) {
        let entry = Entry(page: page, targetURL: targetURL, disposition: disposition)
        let watcher = Watcher(entry: entry, owner: self)
        entry.watcher = watcher
        page.uiDelegate = watcher
        page.navigationDelegate = nil
        entry.mutedByHold = !page.isAudioMuted && page.setAudioMuted(true)
        entries.append(entry)
        while entries.count > Self.maximumCount {
            let oldest = entries.removeFirst()
            release(oldest)
            close?(oldest.page)
        }
        announce()
    }

    /// Takes the held window `id` out of the list for the caller to show; its page no longer reports to the model.
    func take(_ id: Entry.ID) -> Entry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = entries.remove(at: index)
        release(entry)
        settle()
        return entry
    }

    /// Takes every held window, oldest first.
    func takeAll() -> [Entry] {
        let taken = entries
        entries = []
        taken.forEach(release)
        settle()
        return taken
    }

    /// Closes the held window `id`.
    func discard(_ id: Entry.ID) {
        if let entry = take(id) { close?(entry.page) }
    }

    /// Closes every held window, as when the opener's page goes to another document or its tab closes.
    func discardAll() {
        guard !entries.isEmpty else { return }
        takeAll().forEach { close?($0.page) }
    }

    /// A held page closed itself.
    fileprivate func pageDidClose(_ entry: Entry) {
        guard let index = entries.firstIndex(where: { $0 === entry }) else { return }
        entries.remove(at: index)
        release(entry)
        close?(entry.page)
        settle()
    }

    private func release(_ entry: Entry) {
        if entry.page.uiDelegate === entry.watcher { entry.page.uiDelegate = nil }
        entry.watcher = nil
        if entry.mutedByHold { entry.page.setAudioMuted(false) }
        entry.mutedByHold = false
    }

    // MARK: The notice

    /// Grows the notice for `announcementDuration`, then lets it go back to the handle unless the pointer holds it.
    private func announce() {
        cancelAnnouncement?()
        isAnnouncing = true
        cancelAnnouncement = schedule(Self.announcementDuration) { [weak self] in
            guard let self else { return }
            cancelAnnouncement = nil
            isAnnouncing = false
            update()
        }
        update()
    }

    func pointerDidEnter() {
        guard !entries.isEmpty else { return }
        cancelHoverExit?()
        cancelHoverExit = nil
        isHovering = true
        update()
    }

    func pointerDidExit() {
        guard isHovering, cancelHoverExit == nil else { return }
        cancelHoverExit = schedule(Self.hoverExitDelay) { [weak self] in
            guard let self else { return }
            cancelHoverExit = nil
            isHovering = false
            update()
        }
    }

    /// With nothing held, the notice goes and no timer is left to change it.
    private func settle() {
        guard entries.isEmpty else { return }
        cancelAnnouncement?()
        cancelAnnouncement = nil
        cancelHoverExit?()
        cancelHoverExit = nil
        isAnnouncing = false
        isHovering = false
        update()
    }

    private func update() {
        let next = !entries.isEmpty && (isAnnouncing || isHovering)
        if isExpanded != next { isExpanded = next }
    }

    /// The held page's UI delegate: its page stays out of sight, so it downloads nothing and its own windows close; its dialogs take their default answers.
    fileprivate final class Watcher: EngineWebContentsUIDelegate {
        weak var entry: Entry?
        weak var owner: HeldPopups?

        init(entry: Entry, owner: HeldPopups) {
            self.entry = entry
            self.owner = owner
        }

        func webContentsDidClose(_ webContents: any EngineWebContents) {
            guard let entry, entry.page === webContents else { return }
            MainActor.assumeIsolated { owner?.pageDidClose(entry) }
        }

        func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool) {
            // The engine is still in its callback, so the window closes on the next turn.
            let close = MainActor.assumeIsolated { owner?.close }
            DispatchQueue.main.async { close?(newWebContents) }
        }

        func webContents(_ webContents: any EngineWebContents, shouldDownload url: URL, hasPage: Bool) -> Bool { false }
    }
}
