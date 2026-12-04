// A small image that flies along a short arc from a point in a window to a target control, reaches it whole, settles into it shrinking and fading, and gives the target a bounce, as a download's file icon does on its way to the library button. Any feature can reuse it: a window keeps one `ArchFlightCenter`, shows an `ArchFlightLayer` over its content, and marks its target with `archFlightTarget(_:isTarget:)`. The layer takes no clicks and VoiceOver skips it.
import AppKit
import SwiftUI

/// The numbers of a flight and of the target's answer, in one place so that they can be tuned together. A flight has two parts: the image travels along the arc until it touches the target, whole and opaque until it overlaps the target, and then settles into it, shrinking and fading there.
public struct ArchFlightMotion: Equatable, Sendable {
    /// From launch until the image reaches the target, in seconds.
    public var duration: TimeInterval
    /// How long the image settles into the target after it reaches it, shrinking and fading, in seconds.
    public var settleDuration: TimeInterval
    /// How far the curve's control point rises above the higher end, in points, at most half the distance between the ends.
    public var arcHeight: CGFloat
    /// The flying image's side at launch, in points.
    public var imageSize: CGFloat
    /// How close to the target's middle the image's middle is when the two overlap, in points; the image starts shrinking there and may fade only within it.
    public var contactDistance: CGFloat
    /// The image's scale when it reaches the target's middle.
    public var contactScale: CGFloat
    /// The image's scale when it has settled into the target.
    public var endScale: CGFloat
    /// The share of the settling after which the image fades out.
    public var fadeStart: CGFloat
    /// The target's largest scale in its bounce on arrival.
    public var bounceScale: CGFloat
    /// The bounce's length, in seconds.
    public var bounceDuration: TimeInterval
    /// The length of the highlight that stands in for the flight under Reduce Motion, in seconds.
    public var highlightDuration: TimeInterval

    public init(duration: TimeInterval, settleDuration: TimeInterval, arcHeight: CGFloat, imageSize: CGFloat, contactDistance: CGFloat, contactScale: CGFloat,
                endScale: CGFloat, fadeStart: CGFloat, bounceScale: CGFloat, bounceDuration: TimeInterval, highlightDuration: TimeInterval) {
        self.duration = duration
        self.settleDuration = settleDuration
        self.arcHeight = arcHeight
        self.imageSize = imageSize
        self.contactDistance = contactDistance
        self.contactScale = contactScale
        self.endScale = endScale
        self.fadeStart = fadeStart
        self.bounceScale = bounceScale
        self.bounceDuration = bounceDuration
        self.highlightDuration = highlightDuration
    }

    /// The download flight's motion: 0.75 seconds in all, the last 0.15 settling into the target and the last half of that fading.
    public static let standard = ArchFlightMotion(duration: 0.6, settleDuration: 0.15, arcHeight: 90, imageSize: 44, contactDistance: 30, contactScale: 0.7,
                                                  endScale: 0.35, fadeStart: 0.5, bounceScale: 1.25, bounceDuration: 0.45, highlightDuration: 0.6)

    /// The point at `progress` (0 to 1) along the arc from `start` to `end`: a quadratic curve whose control point sits halfway across and `arcHeight` above the higher end, at most half the distance between the ends, upward on screen (smaller y, as SwiftUI's coordinates go).
    public func point(from start: CGPoint, to end: CGPoint, progress: CGFloat) -> CGPoint {
        let t = min(max(progress, 0), 1)
        let distance = hypot(end.x - start.x, end.y - start.y)
        let rise = min(arcHeight, distance / 2)
        let control = CGPoint(x: (start.x + end.x) / 2, y: min(start.y, end.y) - rise)
        let u = 1 - t
        return CGPoint(x: u * u * start.x + 2 * u * t * control.x + t * t * end.x,
                       y: u * u * start.y + 2 * u * t * control.y + t * t * end.y)
    }

    /// The image's scale with `remaining` points between it and the end, and `settle` (0 to 1) of its settling done: whole until it overlaps the target, `contactScale` at the target's middle, and `endScale` once settled.
    public func scale(remaining: CGFloat, settle: CGFloat) -> CGFloat {
        let s = min(max(settle, 0), 1)
        let approach = contactDistance > 0 ? min(max(remaining, 0) / contactDistance, 1) : 1
        return contactScale + (1 - contactScale) * approach - (contactScale - endScale) * s
    }

    /// The image's opacity with `remaining` points between it and the end, and `settle` (0 to 1) of its settling done: whole until it overlaps the target and the settling passes `fadeStart`, then none once settled.
    public func opacity(remaining: CGFloat, settle: CGFloat) -> Double {
        let s = min(max(settle, 0), 1)
        guard remaining <= contactDistance, s > fadeStart, fadeStart < 1 else { return 1 }
        return Double(1 - (s - fadeStart) / (1 - fadeStart))
    }
}

/// One image in flight, with its ends in the layer's coordinates, top left at the origin.
public struct ArchFlight: Identifiable {
    public let id = UUID()
    public let image: NSImage
    public let start: CGPoint
    public let end: CGPoint
    /// Whether the flight ends on the target, which then bounces, or at the fallback place, where it only fades.
    public let reachesTarget: Bool

    public init(image: NSImage, start: CGPoint, end: CGPoint, reachesTarget: Bool) {
        self.image = image
        self.start = start
        self.end = end
        self.reachesTarget = reachesTarget
    }
}

/// A window's flights, its target, and the space its layer covers. Each flight runs on its own: several started close together fly side by side, and each lands, bounces the target, and leaves at its own time.
@MainActor public final class ArchFlightCenter: ObservableObject {
    @Published public private(set) var flights: [ArchFlight] = []
    /// Counts arrivals on the target; each one bounces it.
    @Published public private(set) var arrivals = 0
    /// Counts highlights of the target, which stand in for flights under Reduce Motion.
    @Published public private(set) var highlights = 0
    /// Set while the target is highlighted, so that a target that shows only while it has something to show, as a small window's download control, appears for the highlight.
    @Published public private(set) var isHighlighting = false
    /// Set from a launch until its flight starts, so that a target that shows only while it has something to show, as a small window's download control, appears to receive it.
    @Published public private(set) var isLaunching = false
    public let motion: ArchFlightMotion
    /// Where a flight ends when no target is on screen, given the layer's bounds.
    private let fallbackEnd: (CGRect) -> CGPoint
    /// The layer's view, which converts window points to the layer's coordinates.
    fileprivate weak var spaceView: NSView?
    /// The target views that are on screen, newest last.
    private var targetViews: [WeakView] = []

    public init(motion: ArchFlightMotion = .standard, fallbackEnd: @escaping (CGRect) -> CGPoint) {
        self.motion = motion
        self.fallbackEnd = fallbackEnd
    }

    /// Where a flight ends: the middle of the target's frame, or the fallback place when no target is on screen, as one whose middle lies outside the layer, as the button of a library panel pushed out of the window.
    public static func destination(targetFrame: CGRect?, bounds: CGRect, fallback: (CGRect) -> CGPoint) -> (point: CGPoint, reachesTarget: Bool) {
        if let frame = targetFrame, !frame.isEmpty, bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) { return (CGPoint(x: frame.midX, y: frame.midY), true) }
        return (fallback(bounds), false)
    }

    /// Flies `image` from `windowPoint`, in the window's coordinates (bottom left at the origin, as AppKit's events give them), to the target, or to the fallback place. The target is found a moment later, after a target that shows only for flights has appeared. Does nothing while the layer is not in a window.
    public func launch(_ image: NSImage, fromWindowPoint windowPoint: CGPoint) {
        guard let space = spaceView, space.window != nil else { return }
        let start = space.convert(windowPoint, from: nil)
        isLaunching = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.targetDelay) { [weak self, weak space] in
            guard let self else { return }
            self.isLaunching = false
            guard let space, space.window != nil else { return }
            let target = self.currentTarget(in: space).map { $0.convert($0.bounds, to: space) }
            let end = Self.destination(targetFrame: target, bounds: space.bounds, fallback: self.fallbackEnd)
            self.launch(ArchFlight(image: image, start: start, end: end.point, reachesTarget: end.reachesTarget))
        }
    }

    /// How long a launch waits for its target to appear, in seconds.
    static let targetDelay: TimeInterval = 0.05

    /// Flights that have reached the target and are settling into it.
    private var arrived: Set<ArchFlight.ID> = []

    /// Adds `flight` beside the others, bounces the target when it reaches it, and removes it once it has settled.
    public func launch(_ flight: ArchFlight) {
        flights.append(flight)
        DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { [weak self] in self?.arrive(flight.id) }
        DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration + motion.settleDuration) { [weak self] in self?.land(flight.id) }
    }

    /// The flight with `id` reached its end: the target bounces when the flight reached it, once. Other flights go on.
    public func arrive(_ id: ArchFlight.ID) {
        guard let flight = flights.first(where: { $0.id == id }), !arrived.contains(id) else { return }
        arrived.insert(id)
        if flight.reachesTarget { arrivals += 1 }
    }

    /// Ends the flight with `id`: it leaves the layer, after its arrival if that has not come yet. Other flights go on.
    public func land(_ id: ArchFlight.ID) {
        arrive(id)
        guard let index = flights.firstIndex(where: { $0.id == id }) else { return }
        flights.remove(at: index)
        arrived.remove(id)
    }

    /// Highlights the target briefly in place of a flight, as under Reduce Motion.
    public func highlightTarget() {
        highlights += 1
        isHighlighting = true
        let count = highlights
        DispatchQueue.main.asyncAfter(deadline: .now() + motion.highlightDuration) { [weak self] in self?.endHighlight(count) }
    }

    /// Ends the highlight that `count` started, unless a later one keeps it going.
    public func endHighlight(_ count: Int) {
        guard highlights == count else { return }
        isHighlighting = false
    }

    /// Whether a target that shows only while it has something to show should show: from a launch until its flight lands, and during a highlight.
    public var wantsTargetShown: Bool {
        isLaunching || !flights.isEmpty || isHighlighting
    }

    /// The newest target view in the layer's window.
    private func currentTarget(in space: NSView) -> NSView? {
        targetViews.removeAll { $0.view == nil }
        return targetViews.last { entry in
            guard let view = entry.view, view.window === space.window, !view.isHiddenOrHasHiddenAncestor else { return false }
            let frame = view.convert(view.bounds, to: space)
            return space.bounds.contains(CGPoint(x: frame.midX, y: frame.midY))
        }?.view
    }

    fileprivate func register(target view: NSView) {
        targetViews.removeAll { $0.view == nil || $0.view === view }
        targetViews.append(WeakView(view: view))
    }

    fileprivate func unregister(target view: NSView) {
        targetViews.removeAll { $0.view == nil || $0.view === view }
    }

    private struct WeakView {
        weak var view: NSView?
    }
}

/// Shows a window's flights over its content. It fills the space it is given, takes no clicks, and is hidden from VoiceOver.
public struct ArchFlightLayer: View {
    @ObservedObject var center: ArchFlightCenter

    public init(center: ArchFlightCenter) {
        self.center = center
    }

    public var body: some View {
        ZStack {
            ForEach(center.flights) { flight in
                FlyingImage(flight: flight, motion: center.motion)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(FlightSpace(center: center))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// One flight's image, which starts moving as it appears and settles into the target once it reaches it. Arch's soft shadow keeps it apart from a light page and the sidebar.
private struct FlyingImage: View {
    let flight: ArchFlight
    let motion: ArchFlightMotion
    @State private var progress: CGFloat = 0
    @State private var settle: CGFloat = 0

    var body: some View {
        Image(nsImage: flight.image)
            .resizable()
            .interpolation(.high)
            .frame(width: motion.imageSize, height: motion.imageSize)
            .archShadow(.soft)
            .modifier(FlightEffect(progress: progress, settle: settle, flight: flight, motion: motion))
            .onAppear {
                withAnimation(.timingCurve(0.3, 0, 0.3, 1, duration: motion.duration)) { progress = 1 }
                withAnimation(.easeIn(duration: motion.settleDuration).delay(motion.duration)) { settle = 1 }
            }
    }
}

/// Places, scales, and fades the image at each step of the flight, by the distance left to the end and the settling done.
private struct FlightEffect: ViewModifier, Animatable {
    var progress: CGFloat
    var settle: CGFloat
    let flight: ArchFlight
    let motion: ArchFlightMotion

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(progress, settle) }
        set {
            progress = newValue.first
            settle = newValue.second
        }
    }

    func body(content: Content) -> some View {
        let point = motion.point(from: flight.start, to: flight.end, progress: progress)
        let remaining = hypot(flight.end.x - point.x, flight.end.y - point.y)
        content
            .scaleEffect(motion.scale(remaining: remaining, settle: settle))
            .opacity(motion.opacity(remaining: remaining, settle: settle))
            .position(point)
    }
}

/// The layer's own view, flipped so that its coordinates match the layer's, which takes no clicks.
private struct FlightSpace: NSViewRepresentable {
    let center: ArchFlightCenter

    func makeNSView(context: Context) -> SpaceView { SpaceView() }

    func updateNSView(_ view: SpaceView, context: Context) {
        center.spaceView = view
    }

    final class SpaceView: NSView {
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

extension View {
    /// Marks the control that `center`'s flights end on while `isTarget` is set, bounces it on each arrival, and highlights it with the pressed fill in place of a flight under Reduce Motion.
    public func archFlightTarget(_ center: ArchFlightCenter, isTarget: Bool = true) -> some View {
        modifier(ArchFlightTargetModifier(center: center, isTarget: isTarget))
    }
}

/// A flight's target: it registers its place while it is the target, bounces on arrivals, and shows the pressed fill while the center highlights it (`ArchFlightCenter.isHighlighting`), which fades in and out over a quarter of the highlight's length.
private struct ArchFlightTargetModifier: ViewModifier {
    @ObservedObject var center: ArchFlightCenter
    let isTarget: Bool
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let motion = center.motion
        content
            .background {
                RoundedRectangle(cornerRadius: ArchButtonSize.regular.cornerRadius, style: .continuous)
                    .fill(colors.pressedFill(in: colorScheme))
                    // The center's highlight alone turns the fill on and off, so a target that appears or changes its look during it shows it once.
                    .opacity(center.isHighlighting ? 1 : 0)
                    .animation(.easeInOut(duration: motion.highlightDuration * 0.25), value: center.isHighlighting)
                    .allowsHitTesting(false)
            }
            .keyframeAnimator(initialValue: 1.0, trigger: center.arrivals) { view, scale in
                view.scaleEffect(scale)
            } keyframes: { _ in
                SpringKeyframe(motion.bounceScale, duration: motion.bounceDuration * 0.3, spring: .snappy)
                SpringKeyframe(1.0, duration: motion.bounceDuration * 0.7, spring: .bouncy)
            }
            .background(FlightTargetAnchor(center: center, isTarget: isTarget))
    }
}

/// The empty view that tells the center where the target is while it is in a window and is the target.
private struct FlightTargetAnchor: NSViewRepresentable {
    let center: ArchFlightCenter
    let isTarget: Bool

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.center = center
        view.isTarget = isTarget
        view.update()
    }

    static func dismantleNSView(_ view: AnchorView, coordinator: ()) {
        view.center?.unregister(target: view)
    }

    final class AnchorView: NSView {
        weak var center: ArchFlightCenter?
        var isTarget = false
        private var isRegistered = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            update()
        }

        func update() {
            let registers = isTarget && window != nil
            guard registers != isRegistered else { return }
            isRegistered = registers
            if registers { center?.register(target: self) } else { center?.unregister(target: self) }
        }
    }
}
