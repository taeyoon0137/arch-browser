// Hosts a tab's engine view in SwiftUI. Replaces the view when the pane shows another tab.
import AppKit
import SwiftUI

/// Hosts a tab's engine view, or a docked developer tools view, in SwiftUI with the page frame's rounded corners.
struct WebContentsHostView: NSViewRepresentable {
    let contentView: NSView?
    /// The page frame's radius, or 0 while the page fills the window in fullscreen.
    var cornerRadius = PageFrameShape.cornerRadius
    /// The corners that `cornerRadius` rounds, fewer where the page and docked developer tools share one frame.
    var corners: PageFrameCorners = .all
    /// Runs when a click lands on the page, such as one in a split view pane that is not focused. `nil` when nothing needs to know.
    var onClick: (() -> Void)?
    /// Set while a prompt card covers the page, so that VoiceOver reads the card and not the page that waits under it.
    var hidesPageFromAccessibility = false
    /// A page that waits under this one, at its size and in the window, which the engine draws ahead of a switch to it.
    var standbyView: NSView? = nil
    /// The shown page as Screen Time hears of it, or nil where the host shows no page of the user's own, such as developer tools.
    var screenTime: ScreenTimePage? = nil
    /// Runs when Screen Time blocks the shown page's site and covers it, so that its media stops.
    var onScreenTimeBlock: (() -> Void)? = nil
    /// False while an internal page covers the pane (`InternalPageOverlay`). The page then draws nothing, so the frame has one clipped edge, the internal page's, over the page background of the same color, and a light page's antialiased corners cannot show through its edge. Only its drawing goes: the page stays in the window, visible to its engine, so its media, timers, and picture in picture go on as under any cover.
    var isContentDrawn = true

    func makeNSView(context: Context) -> ContainerView {
        let container = ContainerView()
        container.wantsLayer = true
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true
        return container
    }

    func updateNSView(_ container: ContainerView, context: Context) {
        container.layer?.cornerRadius = cornerRadius
        container.layer?.maskedCorners = corners.layerCorners
        container.alphaValue = isContentDrawn ? 1 : 0
        container.onClick = onClick
        container.hidesPageFromAccessibility = hidesPageFromAccessibility
        container.setContentView(contentView)
        container.setStandbyView(standbyView === contentView ? nil : standbyView)
        container.setScreenTimePage(contentView == nil ? nil : screenTime, onBlock: onScreenTimeBlock)
    }

    // The page leaves the window with its pane, as it does when another tab takes its place.
    static func dismantleNSView(_ container: ContainerView, coordinator: ()) {
        container.subviews.forEach { $0.removeFromSuperview() }
        container.setScreenTimePage(nil, onBlock: nil)
    }

    /// The container that keeps the engine view at its size, reports clicks on it to `onClick`, and hides it from VoiceOver while a card covers it.
    final class ContainerView: NSView {
        var onClick: (() -> Void)? {
            didSet { updateClickMonitor() }
        }
        var hidesPageFromAccessibility = false {
            didSet {
                guard hidesPageFromAccessibility != oldValue else { return }
                NSAccessibility.post(element: self, notification: .layoutChanged)
            }
        }
        private var clickMonitor: Any?
        private weak var requestedContentView: NSView?

        /// A retiring host must not reclaim a live page that another host has already adopted.
        /// SwiftUI can update the old preview during its removal after the tab's host has mounted.
        func setContentView(_ view: NSView?) {
            guard requestedContentView !== view else { return }
            requestedContentView = view
            // A page that waited under the shown one stays in the window and only comes to the front.
            subviews.filter { $0 !== view && $0 !== screenTime?.view }.forEach { $0.removeFromSuperview() }
            if view === standbyView { standbyView = nil }
            guard let view else { return }
            // Keep the previous viewport until a newly created container receives its size.
            if !bounds.isEmpty { view.frame = bounds }
            // The page comes to the front, under Screen Time's view, which stays over it.
            if let cover = screenTime?.view { addSubview(view, positioned: .below, relativeTo: cover) } else if view.superview === self { addSubview(view, positioned: .above, relativeTo: nil) } else { addSubview(view) }
        }

        /// The system's Screen Time controller for the shown page, whose view lies over the page.
        private(set) var screenTime: ScreenTimePageController?

        /// Tells Screen Time which page the container shows, or, for nil, takes the controller and its view away.
        func setScreenTimePage(_ page: ScreenTimePage?, onBlock: (() -> Void)?) {
            guard let page else {
                screenTime?.view.removeFromSuperview()
                screenTime = nil
                return
            }
            let screenTime = screenTime ?? ScreenTimePageController()
            screenTime.update(page)
            screenTime.onBlock = onBlock
            if self.screenTime == nil {
                self.screenTime = screenTime
                screenTime.view.frame = bounds
                addSubview(screenTime.view, positioned: .above, relativeTo: nil)
            }
        }

        private weak var standbyView: NSView?

        /// Puts a page under the shown one, at its size, or takes the one there away. A page in another window, or the shown one, never waits here.
        func setStandbyView(_ view: NSView?) {
            guard standbyView !== view else { return }
            if let old = standbyView, old !== requestedContentView, old.superview === self { old.removeFromSuperview() }
            standbyView = nil
            guard let view, view !== requestedContentView, view.superview == nil, let shown = requestedContentView, shown.superview === self else { return }
            view.frame = bounds
            addSubview(view, positioned: .below, relativeTo: shown)
            standbyView = view
        }

        // The page under a card has no accessibility children, so VoiceOver cannot move into it.
        override func accessibilityChildren() -> [Any]? {
            hidesPageFromAccessibility ? [] : super.accessibilityChildren()
        }

        deinit {
            if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        }

        // The page fills the container. Autoresizing would instead grow a page that comes from a pane of another size by this container's own change in size.
        override func resizeSubviews(withOldSize oldSize: NSSize) {
            subviews.forEach { $0.frame = bounds }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateClickMonitor()
        }

        /// The engine's view handles its clicks itself, so a local monitor watches for them while the container is in a window and `onClick` is set.
        private func updateClickMonitor() {
            let isNeeded = window != nil && onClick != nil
            if isNeeded, clickMonitor == nil {
                clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                    self?.handleClick(event)
                    return event
                }
            } else if !isNeeded, let monitor = clickMonitor {
                NSEvent.removeMonitor(monitor)
                clickMonitor = nil
            }
        }

        /// Counts a click only where it reaches the page (`takesClick(at:)`).
        private func handleClick(_ event: NSEvent) {
            guard let window, event.window === window, takesClick(at: event.locationInWindow) else { return }
            onClick?()
        }
    }
}

extension NSView {
    /// Whether a click at `locationInWindow` reaches the view or one inside it, as the window hands the click on: not where a view above takes it, such as a prompt card, its dimming, the find bar, or a pane's close control. A local monitor sees a click before the window does, so this also says no while a sheet or a modal window keeps the window from taking clicks.
    func takesClick(at locationInWindow: NSPoint) -> Bool {
        guard let window, window.attachedSheet == nil, NSApp.modalWindow == nil, let content = window.contentView,
              let hit = content.hitTest(content.superview?.convert(locationInWindow, from: nil) ?? locationInWindow) else { return false }
        return hit.isDescendant(of: self)
    }

    /// Whether `event` is a key press that activates the focused link or button of the view's page, as a click does: Return, Enter, or Space, not held down, without Command, Control, or Option, while the view or one inside it has its window's keys.
    func takesActivation(by event: NSEvent) -> Bool {
        guard event.type == .keyDown, !event.isARepeat, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              Self.activationKeyCodes.contains(event.keyCode), let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: self)
    }

    /// Return, the keypad's Enter, and Space.
    private static let activationKeyCodes: Set<UInt16> = [36, 76, 49]
}
