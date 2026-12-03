// A panel swipe starts only after the inner horizontal content reaches its edge, without requiring the fingers to lift.
import AppKit
import SwiftUI
import Testing
@testable import Agent
@testable import Browsing

@MainActor @Suite struct AgentPanelSwipeTests {
    @Test func aRenderedCodeBlockScrollsBeforeTheSameGestureReachesHistory() async throws {
        let fixture = SwipeFixture()
        defer { fixture.window.contentView = nil; fixture.window.close() }
        fixture.scroll.removeFromSuperview()
        fixture.swipe.canBegin = { $0 < 0 }
        let code = (1...80).map(String.init).joined(separator: " ")
        let host = NSHostingView(rootView: ScrollView {
            AgentMarkdownText(text: "```text\n\(code)\n```", inline: { AttributedString($0) })
        })
        host.frame = fixture.swipe.frame
        fixture.window.contentView?.addSubview(host)
        host.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        for _ in 0..<100 where !descendants(host).contains(where: { $0 is AgentMathTextView }) {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        let text = try #require(descendants(host).compactMap { $0 as? AgentMathTextView }.first)
        let scroll = try #require(text.enclosingScrollView)
        let maximum = scroll.contentView.documentRect.maxX - scroll.contentView.bounds.width
        #expect(maximum > 300)
        let point = text.convert(NSPoint(x: 20, y: 7), to: nil)
        let hit = try #require(fixture.window.contentView?.hitTest(point))
        let first = fixture.event(x: -24, phase: .began, location: point)
        let passed = try #require(fixture.swipe.handle(first))
        hit.scrollWheel(with: passed)
        for _ in 0..<100 where scroll.contentView.bounds.minX <= 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(scroll.contentView.bounds.minX > 0)
        #expect(fixture.changes.isEmpty)
        // Layout must retain the actual scroll; no test changes the clip view's origin.
        host.layoutSubtreeIfNeeded()
        #expect(scroll.contentView.bounds.minX > 0)
        for _ in 0..<100 where fixture.changes.isEmpty {
            if let event = fixture.swipe.handle(fixture.event(x: -80, location: point)) { hit.scrollWheel(with: event) }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(abs(scroll.contentView.bounds.minX - maximum) <= 0.5)
        #expect(fixture.changes.first == -80)
        #expect(fixture.swipe.handle(fixture.event(phase: .ended, location: point)) == nil)
        #expect(fixture.ended != nil)
        #expect(!fixture.window.isVisible && !fixture.window.isKeyWindow)
    }

    @Test func innerContentScrollsBeforeTheSameGestureOpensThePanel() {
        let fixture = SwipeFixture()
        defer { fixture.window.close() }
        fixture.swipe.canBegin = { $0 > 0 }
        fixture.scroll(to: 100)
        let first = fixture.event(x: 20, phase: .began)
        #expect(fixture.swipe.handle(first) === first)
        #expect(fixture.changes.isEmpty)

        fixture.scroll(to: 0)
        #expect(fixture.swipe.handle(fixture.event(x: 20)) == nil)
        #expect(fixture.changes == [20])
        #expect(fixture.swipe.handle(fixture.event(phase: .ended)) == nil)
        #expect(fixture.ended?.0 == 20)
        #expect(fixture.swipe.handle(fixture.event(x: 20, momentum: .began)) == nil)
    }

    @Test func theTrailingEdgeHandsOffToClosingAndCancellationReturnsToTheStart() {
        let fixture = SwipeFixture()
        defer { fixture.window.close() }
        fixture.swipe.canBegin = { $0 < 0 }
        fixture.scroll(to: 100)
        let first = fixture.event(x: -20, phase: .began)
        #expect(fixture.swipe.handle(first) === first)
        fixture.scroll(to: fixture.maximum)
        #expect(fixture.swipe.handle(fixture.event(x: -20)) == nil)
        #expect(fixture.changes == [-20])
        #expect(fixture.swipe.handle(fixture.event(phase: .cancelled)) == nil)
        #expect(fixture.ended?.0 == 0)
        #expect(fixture.ended?.1 == 0)
    }

    @Test func momentumAtAnInnerEdgeNeverStartsAPanelSwipe() {
        let fixture = SwipeFixture()
        defer { fixture.window.close() }
        fixture.scroll(to: 100)
        let first = fixture.event(x: 20, phase: .began)
        #expect(fixture.swipe.handle(first) === first)
        let end = fixture.event(phase: .ended)
        #expect(fixture.swipe.handle(end) === end)
        fixture.scroll(to: 0)
        let momentum = fixture.event(x: 40, momentum: .began)
        #expect(fixture.swipe.handle(momentum) === momentum)
        #expect(fixture.changes.isEmpty)
        #expect(fixture.ended == nil)
    }

    @Test func reversingDirectionScrollsTheInnerContentAndVerticalGesturesStayVertical() {
        let fixture = SwipeFixture()
        defer { fixture.window.close() }
        fixture.swipe.canBegin = { $0 > 0 }
        fixture.scroll(to: 100)
        #expect(fixture.swipe.handle(fixture.event(x: 20, phase: .began)) != nil)
        fixture.scroll(to: 0)
        #expect(fixture.swipe.handle(fixture.event(x: -20)) != nil)
        #expect(fixture.changes.isEmpty)
        #expect(fixture.swipe.handle(fixture.event(x: 20)) == nil)
        #expect(fixture.changes == [20])
        _ = fixture.swipe.handle(fixture.event(phase: .ended))

        let vertical = fixture.event(x: 2, y: 30, phase: .began)
        #expect(fixture.swipe.handle(vertical) === vertical)
        #expect(fixture.swipe.handle(fixture.event(x: 40)) != nil)
        #expect(fixture.changes == [20])
    }

    @Test func aNestedScrollableAncestorKeepsTheGestureEvenWhenItsChildIsAtTheEdge() {
        let outer = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 200))
        outer.documentView = document
        let inner = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        inner.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        document.addSubview(inner)
        outer.contentView.scroll(to: NSPoint(x: 100, y: 0))
        #expect(SpaceSwipeNSView.canScrollHorizontally(from: inner.documentView, delta: 20))
        outer.contentView.scroll(to: .zero)
        #expect(!SpaceSwipeNSView.canScrollHorizontally(from: inner.documentView, delta: 20))
        #expect(SpaceSwipeNSView.canScrollHorizontally(from: inner.documentView, delta: -20))
    }

    @Test func nonNaturalScrollingStillFollowsTheFingersAfterEitherInnerEdge() {
        let fixture = SwipeFixture()
        defer { fixture.window.close() }
        fixture.swipe.canBegin = { $0 > 0 }
        fixture.scroll(to: 100)
        #expect(fixture.swipe.handle(fixture.event(x: -20, phase: .began, natural: false)) != nil)
        fixture.scroll(to: fixture.maximum)
        #expect(fixture.swipe.handle(fixture.event(x: -20, natural: false)) == nil)
        #expect(fixture.changes == [20])
        _ = fixture.swipe.handle(fixture.event(phase: .ended, natural: false))

        fixture.swipe.canBegin = { $0 < 0 }
        fixture.scroll(to: 100)
        #expect(fixture.swipe.handle(fixture.event(x: 20, phase: .began, natural: false)) != nil)
        fixture.scroll(to: 0)
        #expect(fixture.swipe.handle(fixture.event(x: 20, natural: false)) == nil)
        #expect(fixture.changes == [20, -20])
    }

    @Test func aGestureStartingOutsideThePanelCannotEnterItMidway() {
        let fixture = SwipeFixture()
        defer { fixture.window.close() }
        fixture.swipe.frame.size.width = 150
        let outside = fixture.event(x: 20, phase: .began, location: NSPoint(x: 200, y: 100))
        #expect(fixture.swipe.handle(outside) === outside)
        let inside = fixture.event(x: 20)
        #expect(fixture.swipe.handle(inside) === inside)
        #expect(fixture.changes.isEmpty)
        #expect(fixture.swipe.handle(fixture.event(phase: .ended)) != nil)
        #expect(fixture.ended == nil)

        #expect(fixture.swipe.handle(fixture.event(x: 20, phase: .began)) == nil)
        #expect(fixture.changes == [20])
    }
}

@MainActor private final class SwipeFixture {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
    let swipe = SpaceSwipeNSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
    var changes: [CGFloat] = []
    var ended: (CGFloat, CGFloat)?
    private var timestamp: TimeInterval = 1

    init() {
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: swipe.frame)
        window.contentView?.addSubview(swipe)
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 200))
        window.contentView?.addSubview(scroll)
        swipe.prefersInnerScrolling = true
        swipe.onChange = { [weak self] in self?.changes.append($0) }
        swipe.onEnd = { [weak self] in self?.ended = ($0, $1) }
    }

    var maximum: CGFloat { scroll.contentView.documentRect.maxX - scroll.contentView.bounds.width }

    func scroll(to x: CGFloat) {
        scroll.contentView.scroll(to: NSPoint(x: x, y: 0))
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func event(x: CGFloat = 0, y: CGFloat = 0, phase: NSEvent.Phase = .changed, momentum: NSEvent.Phase = [],
               natural: Bool = true, location: NSPoint = NSPoint(x: 100, y: 100)) -> NSEvent {
        timestamp += 0.02
        return PanelScrollEvent(window: window, x: x, y: y, phase: phase, momentum: momentum, timestamp: timestamp, natural: natural, location: location)
    }
}

private final class PanelScrollEvent: NSEvent {
    private let target: NSWindow
    private let x: CGFloat, y: CGFloat
    private let fingerPhase: NSEvent.Phase, inertiaPhase: NSEvent.Phase
    private let time: TimeInterval
    private let natural: Bool
    private let point: NSPoint

    init(window: NSWindow, x: CGFloat, y: CGFloat, phase: NSEvent.Phase, momentum: NSEvent.Phase, timestamp: TimeInterval, natural: Bool, location: NSPoint) {
        target = window
        self.x = x
        self.y = y
        fingerPhase = phase
        inertiaPhase = momentum
        time = timestamp
        self.natural = natural
        point = location
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }
    override var type: NSEvent.EventType { .scrollWheel }
    override var window: NSWindow? { target }
    override var locationInWindow: NSPoint { point }
    override var hasPreciseScrollingDeltas: Bool { true }
    override var isDirectionInvertedFromDevice: Bool { natural }
    override var scrollingDeltaX: CGFloat { x }
    override var scrollingDeltaY: CGFloat { y }
    override var phase: NSEvent.Phase { fingerPhase }
    override var momentumPhase: NSEvent.Phase { inertiaPhase }
    override var timestamp: TimeInterval { time }
}
