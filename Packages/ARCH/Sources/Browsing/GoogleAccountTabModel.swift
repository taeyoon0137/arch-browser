// The state of a pane's Google account tab (`docs/google-accounts.md`, Interface): a handle that rests at the top of the page frame, the tab that shows the account, which it grows into for two seconds when a Google service page opens in another account or after Arch's account rule moved a navigation and while the pointer is over it, and the account list below it after a click. A prompt card over the pane hides it.
import Foundation

/// What a pane's Google account tab shows and when it changes. Each tab owns one; the tab's page commits and the account rule's rewrites drive it, and the pane's view reports the pointer, clicks, and prompt cards. The timing goes through `schedule`, so tests can run it by hand.
@MainActor final class GoogleAccountTabModel: ObservableObject {
    /// The tab's three looks.
    enum Shape: Equatable {
        /// The resting handle that peeks below the page frame's top edge.
        case handle
        /// The tab with the account's number and email.
        case expanded
        /// The tab with the account list open below it.
        case list
    }

    /// How long the tab stays grown after a page opens in another account or the rule moved a navigation.
    static let announcementDuration: TimeInterval = 2
    /// How long the tab stays grown after the pointer leaves it, so that a pointer passing back over it does not make it flicker.
    static let hoverExitDelay: TimeInterval = 0.4

    /// Runs `work` after `delay` seconds unless the returned cancel runs first.
    typealias Schedule = @MainActor (_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> (@MainActor () -> Void)

    @Published private(set) var shape: Shape = .handle
    /// Whether a prompt card over the pane hides the tab.
    @Published private(set) var isHidden = false
    /// Whether the tab grew because the page's account changed: the account rule moved the navigation, or a service page followed one in another account. The bar then says the account switched.
    @Published private(set) var announcesSwitch = false

    private var isAnnouncing = false
    private var isHovering = false
    private var isListOpen = false
    /// Whether the account rule moved the navigation that commits next.
    private var movedByRule = false
    /// The last committed page: whether it was a service page, and the account it was in.
    private var lastPage: (isServicePage: Bool, account: Int)?
    private var cancelAnnouncement: (@MainActor () -> Void)?
    private var cancelHoverExit: (@MainActor () -> Void)?
    private let schedule: Schedule

    init(schedule: @escaping Schedule = GoogleAccountTabModel.mainQueue) {
        self.schedule = schedule
    }

    static func mainQueue(_ delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> (@MainActor () -> Void) {
        let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }

    // MARK: Page events

    /// The tab's page committed a document. A Google service page grows the tab when the page before it was not a service page in the same account, or when the account rule moved the navigation, so the user sees which account it opened in; another page of the same account leaves it alone.
    func pageDidCommit(isServicePage: Bool, account: Int) {
        let previous = lastPage
        let wasMoved = movedByRule
        movedByRule = false
        lastPage = (isServicePage, account)
        guard isServicePage else { return closeList() }
        let switched = wasMoved || (previous?.isServicePage == true && previous?.account != account)
        if switched || previous?.isServicePage != true { announce(switched: switched) }
    }

    /// The account rule cancelled a navigation and loads it again under the Persona's account; its commit grows the tab.
    func navigationMovedToAccount() {
        movedByRule = true
    }

    /// The pane shows the tab's page: a service page the tab has seen no commit for, as a page a tab took from Peek, counts as opening.
    func paneDidAppear(isServicePage: Bool, account: Int) {
        guard lastPage == nil, isServicePage else { return }
        pageDidCommit(isServicePage: true, account: account)
    }

    /// Grows the tab for `announcementDuration`, then lets it go back to the handle unless the pointer or the list holds it.
    func announce(switched: Bool = false) {
        guard !isHidden else { return }
        cancelAnnouncement?()
        isAnnouncing = true
        if announcesSwitch != switched { announcesSwitch = switched }
        cancelAnnouncement = schedule(Self.announcementDuration) { [weak self] in
            guard let self else { return }
            cancelAnnouncement = nil
            isAnnouncing = false
            update()
        }
        update()
    }

    // MARK: Pointer and clicks

    func pointerDidEnter() {
        guard !isHidden else { return }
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

    /// A click on the handle or the tab opens the list, and a click on the tab with the list open closes it.
    func toggleList() {
        guard !isHidden else { return }
        if isListOpen { closeList() } else {
            isListOpen = true
            update()
        }
    }

    /// Escape, a click outside, or choosing an account closes the list back to the handle.
    func closeList() {
        guard isListOpen else { return }
        isListOpen = false
        rest()
    }

    // MARK: Prompt cards

    /// A prompt card over the pane hides the tab, and the tab comes back as the handle once the card has gone.
    func setHidden(_ hidden: Bool) {
        guard hidden != isHidden else { return }
        isHidden = hidden
        isListOpen = false
        rest()
    }

    // MARK: State

    /// Back to the handle, with no timer left to change it.
    private func rest() {
        cancelAnnouncement?()
        cancelAnnouncement = nil
        cancelHoverExit?()
        cancelHoverExit = nil
        isAnnouncing = false
        isHovering = false
        update()
    }

    private func update() {
        let next: Shape = isListOpen ? .list : (isAnnouncing || isHovering) ? .expanded : .handle
        if shape != next { shape = next }
        // Back at the handle, the next time the bar grows it says nothing of a switch unless a switch grows it.
        if next == .handle, announcesSwitch { announcesSwitch = false }
    }
}
