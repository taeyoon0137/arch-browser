// The state of a window's agents indicator over the page area's top trailing corner (`AgentActivityIndicator`, `docs/agents.md`): a circle at rest, a short burst with the provider's mark when a session's turn starts, and the card of acting agents under the pointer or after a click.
import Foundation

/// What a window's agents indicator shows and when it changes. The window's indicator owns one; the sessions' turns drive it, and the view reports the pointer and clicks. The timing goes through `schedule`, so tests can run it by hand.
@MainActor final class AgentActivityIndicatorModel: ObservableObject {
    enum Shape: Equatable {
        /// The resting circle with the agents mark.
        case circle
        /// The circle grown for a moment because the session's turn started, with the session's provider mark, held still, where the agents mark was.
        case burst(UUID)
        /// The card that lists the acting sessions and clients, under the pointer or opened by a click.
        case list
    }

    /// How long a burst lasts before the indicator settles back into the circle.
    static let burstDuration: TimeInterval = 2
    /// How long the card stays after the pointer leaves it, so that a pointer passing back over it does not make it flicker: the Google account bar's.
    static let hoverExitDelay = GoogleAccountTabModel.hoverExitDelay

    typealias Schedule = GoogleAccountTabModel.Schedule

    @Published private(set) var shape: Shape = .circle
    /// Whether a click opened the card, which then stays until a click outside, Escape, or another click on the circle.
    @Published private(set) var isListOpen = false

    private var isHovering = false
    private var burstSessionID: UUID?
    /// The sessions whose turn ran at the last report, or nil before the first.
    private var running: Set<UUID>?
    private var cancelBurst: (@MainActor () -> Void)?
    private var cancelHoverExit: (@MainActor () -> Void)?
    private let schedule: Schedule

    init(schedule: @escaping Schedule = GoogleAccountTabModel.mainQueue) {
        self.schedule = schedule
    }

    // MARK: Rules

    /// Whether a window has the indicator: always, invisible while no agent acts, except while the window's agent panel is open, which shows the agents itself, and while a page fills the window, a preview covers the page area, or an outside call's card stands in the indicator's corner.
    nonisolated static func isShown(isAgentPanelOpen: Bool, isSuppressed: Bool) -> Bool {
        !isAgentPanelOpen && !isSuppressed
    }

    /// Whether the indicator's dot can be seen, and the trailing pane's bars keep clear of it: while it is in the window and any agent acts (`AgentService.isAnyAgentActing`). With no agent acting the dot is invisible, and the pointer over it grows it into Open Agent.
    nonisolated static func isVisible(isShown: Bool, isAnyAgentActing: Bool) -> Bool {
        isShown && isAnyAgentActing
    }

    /// Whether a window lists a session: one whose turn runs, of the window's own private session in a private window and of no private session elsewhere, so that a private window's sessions show only in that window.
    nonisolated static func lists(sessionPrivateID: UUID?, isTurnRunning: Bool, windowPrivateID: UUID?) -> Bool {
        isTurnRunning && sessionPrivateID == windowPrivateID
    }

    /// A session row's second line in the card: its place, then its current stage (`begin_stage`) or else its state, then how long its turn has run, as "Persona / Space · Check which tabs can close · 1:24". A session that waits for the user says so instead of its stage.
    nonisolated static func sessionDetail(place: String, status: String, stage: String?, elapsed: TimeInterval?) -> String {
        var parts = [place, stage.flatMap { $0.isEmpty ? nil : $0 } ?? status]
        if let elapsed { parts.append(elapsedText(elapsed)) }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// A turn's running time as minutes and seconds, "1:24", with hours in front once it passes an hour, "1:02:05".
    nonisolated static func elapsedText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = total % 3600 / 60, rest = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
    }

    // MARK: Turns

    /// The sessions this window lists whose turn runs now, in the sessions' order. A session that joins them started a turn and bursts the indicator while it shows; the first report only records them, so a window that opens or an indicator that comes back while turns run stays a circle.
    func turnsDidChange(running ids: [UUID], isShown: Bool) {
        let previous = running
        running = Set(ids)
        guard let previous, isShown, let started = ids.last(where: { !previous.contains($0) }) else { return }
        burst(started)
    }

    private func burst(_ id: UUID) {
        cancelBurst?()
        burstSessionID = id
        cancelBurst = schedule(Self.burstDuration) { [weak self] in
            guard let self else { return }
            cancelBurst = nil
            burstSessionID = nil
            update()
        }
        update()
    }

    // MARK: Pointer and clicks

    /// The pointer over the indicator opens the card. Returns whether this opened it, for the trackpad's tap.
    @discardableResult func pointerDidEnter() -> Bool {
        cancelHoverExit?()
        cancelHoverExit = nil
        let wasList = shape == .list
        isHovering = true
        update()
        return !wasList && shape == .list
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

    /// A click on the circle keeps the card open, or closes a card a click opened. Returns whether the card opened from another shape, for the trackpad's tap.
    @discardableResult func toggleList() -> Bool {
        if isListOpen { closeList(); return false }
        let wasList = shape == .list
        isListOpen = true
        update()
        return !wasList
    }

    /// Escape, a click outside, or choosing a row closes the card back to the circle.
    func closeList() {
        guard isListOpen || isHovering else { return }
        isListOpen = false
        cancelHoverExit?()
        cancelHoverExit = nil
        isHovering = false
        update()
    }

    /// The indicator left the page area, as when the window's agent panel opened or no agent acts any more: back to the circle with no timer left, keeping the turns it knows.
    func rest() {
        cancelBurst?()
        cancelBurst = nil
        burstSessionID = nil
        isListOpen = false
        cancelHoverExit?()
        cancelHoverExit = nil
        isHovering = false
        update()
    }

    private func update() {
        let next: Shape = isListOpen || isHovering ? .list : burstSessionID.map { .burst($0) } ?? .circle
        if shape != next { shape = next }
    }
}
