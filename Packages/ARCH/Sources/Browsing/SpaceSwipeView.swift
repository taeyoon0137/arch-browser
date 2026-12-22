// Tracks two-finger horizontal trackpad swipes over the sidebar and reports how far the fingers have moved, so the sidebar's space pages can follow them. A local event monitor sees the scroll events before the sidebar's views do, so the swipe also works over the tab list, and vertical scrolling passes through untouched.
import AppKit
import Controls
import SwiftUI

/// Puts a `SpaceSwipeNSView` behind part of the sidebar, which reports horizontal swipes that switch spaces or open and close the library.
struct SpaceSwipeView: NSViewRepresentable {
    /// When disabled, no new swipe starts and scroll events pass through.
    var isEnabled = true
    /// Let a code block, table, or other inner scroll view reach its horizontal edge before starting this swipe.
    var prefersInnerScrolling = false
    /// Some surfaces open only in one direction from their current position.
    var canBegin: (CGFloat) -> Bool = { _ in true }
    /// Receives the horizontal finger travel in points while a swipe is in progress. Positive values mean the fingers moved right.
    let onChange: (_ translation: CGFloat) -> Void
    /// Receives the final travel and the finger velocity in points per second when the fingers lift.
    let onEnd: (_ translation: CGFloat, _ velocity: CGFloat) -> Void

    func makeNSView(context: Context) -> SpaceSwipeNSView {
        let view = SpaceSwipeNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: SpaceSwipeNSView, context: Context) {
        view.isEnabled = isEnabled
        view.prefersInnerScrolling = prefersInnerScrolling
        view.canBegin = canBegin
        view.onChange = onChange
        view.onEnd = onEnd
    }
}

/// Watches scroll events with a local monitor and reports a horizontal two-finger swipe over itself.
final class SpaceSwipeNSView: NSView {
    var isEnabled = true
    var prefersInnerScrolling = false
    var canBegin: (CGFloat) -> Bool = { _ in true }
    var onChange: ((CGFloat) -> Void)?
    var onEnd: ((CGFloat, CGFloat) -> Void)?
    private var monitor: Any?
    /// Each gesture locks to the axis of its first few points of travel.
    private enum Axis { case undecided, horizontal, vertical }
    private var axis = Axis.undecided
    private var isTracking = false
    private var ownsSwipe = false
    private weak var hitView: NSView?
    private var travel = CGSize.zero
    private var velocity: CGFloat = 0
    private var lastTimestamp: TimeInterval = 0

    // A window that closes releases its views without moving them out of it first.
    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    // Clicks reach the sidebar's controls; this view only watches scroll events.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
    }

    /// Returns the event to pass it on, or nil to consume it as part of a horizontal swipe.
    func handle(_ event: NSEvent) -> NSEvent? {
        guard event.hasPreciseScrollingDeltas, event.window === window else { return event }
        // Disabling stops only new swipes; the view still handles an existing swipe's end and momentum.
        if event.phase == .began {
            isTracking = isEnabled && bounds.contains(convert(event.locationInWindow, from: nil))
            ownsSwipe = false
            hitView = window?.contentView.flatMap { $0.hitTest($0.convert(event.locationInWindow, from: nil)) }
            axis = .undecided
            travel = .zero
            velocity = 0
            lastTimestamp = event.timestamp
        }
        // The momentum that follows a swipe must not scroll anything else.
        if !event.momentumPhase.isEmpty { return ownsSwipe ? nil : event }
        guard isTracking else { return event }
        let isEnding = event.phase == .ended || event.phase == .cancelled
        if isEnding {
            isTracking = false
            guard ownsSwipe else { return event }
        }
        // With natural scrolling the deltas follow the fingers; otherwise they run the other way.
        let deltaX = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        travel.width += deltaX
        travel.height += event.scrollingDeltaY
        if axis == .undecided, max(abs(travel.width), abs(travel.height)) > 6 {
            axis = abs(travel.width) > abs(travel.height) ? .horizontal : .vertical
        }
        guard axis == .horizontal else { return event }
        if !ownsSwipe {
            // Keep checking while the fingers move: an inner scroll can reach its edge during this same gesture.
            if !canBegin(deltaX) || (prefersInnerScrolling && Self.canScrollHorizontally(from: hitView, delta: event.scrollingDeltaX)) {
                travel = .zero
                velocity = 0
                lastTimestamp = event.timestamp
                return event
            }
            guard abs(travel.width) > 6 else { return event }
            ownsSwipe = true
        }
        let interval = event.timestamp - lastTimestamp
        if interval > 0.1 { velocity = 0 }
        if deltaX != 0 {
            if interval > 0 { velocity = velocity * 0.6 + deltaX / CGFloat(interval) * 0.4 }
            lastTimestamp = event.timestamp
        }
        if isEnding {
            // A cancelled gesture returns to the starting position.
            onEnd?(event.phase == .cancelled ? 0 : travel.width, event.phase == .cancelled ? 0 : velocity)
        } else {
            onChange?(travel.width)
        }
        return nil
    }

    /// Scroll deltas already include the user's natural-scrolling setting; positive X moves the document toward its leading edge.
    static func canScrollHorizontally(from view: NSView?, delta: CGFloat) -> Bool {
        var candidate = view
        while let current = candidate {
            // A view that scrolls sideways in its own way, as an HTML output's page, says so itself.
            if let owner = current as? ArchHorizontalScrolling, owner.canScrollHorizontally(delta: delta) { return true }
            if let scroll = current as? NSScrollView, scroll.documentView != nil {
                let clip = scroll.contentView
                let document = clip.documentRect
                let minimum = document.minX, maximum = max(minimum, document.maxX - clip.bounds.width)
                if delta > 0 && clip.bounds.minX > minimum + 0.5 { return true }
                if delta < 0 && clip.bounds.minX < maximum - 0.5 { return true }
            }
            candidate = current.superview
        }
        return false
    }
}
