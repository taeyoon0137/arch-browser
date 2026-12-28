import Agent
import Controls
import SwiftUI

/// The agent's cursor over a pane's page: the shape of Arch's logo as an arrow in the agent's color over a shadow of the same color, whose tip sits where the agent's last pointer action in the tab went (`AgentActingState.Pointer`), at the page's zoom. It grows in at its first point and glides from point to point as long as the real pointer's glide or drag takes, leaving a short faint trail. When it reaches a click or a drag's start it presses: the arrow shrinks a little into its tip, and lets go with a spring, a click a moment later and a drag at its end, while the page's glow ripples from the point at each (`AgentActingGlow`). A drag draws a ribbon of that color behind the arrow along its path, strongest at the arrow and fading behind it. The cursor shrinks back into its tip when no agent uses the tab any more. Reduce Motion moves it at once and shows none of these effects. It never takes input.
struct AgentActingCursor: View {
    @ObservedObject var acting: AgentActingState
    let tabID: UUID
    /// The page's zoom factor now, which maps the pointer's points at a zoom of 1 to the view; read as the cursor draws, so that a zoom since the last action counts at the next one.
    let zoomFactor: () -> Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Where the cursor's tip is or is gliding to, at a zoom of 1; nil while it is gone.
    @State private var position: CGPoint?
    /// The color of the agent that acted last, which the cursor keeps as it shrinks away.
    @State private var color = Color.clear
    /// How far the cursor has grown out of its tip, 0 to 1.
    @State private var size: CGFloat = 0
    /// The arrow's scale while it presses, 1 when it does not.
    @State private var press: CGFloat = 1
    @State private var presses = AgentPointerPresses()
    @State private var trails: [AgentCursorTrail] = []
    /// The glide the arrow is on, which it follows by the clock, as the trails and the glow's ripples do, so that all of them keep time together.
    @State private var glide: AgentCursorTrail?

    /// The arrow's scale while it holds a press.
    static let pressedScale: CGFloat = 0.85

    var body: some View {
        let factor = zoomFactor()
        let zoom = CGFloat(factor > 0 ? factor : 1)
        // The clock runs only while the arrow glides or a trail shows.
        TimelineView(.animation(paused: glide == nil && trails.isEmpty)) { context in
            ZStack(alignment: .topLeading) {
                if !trails.isEmpty {
                    Canvas { canvas, _ in
                        for trail in trails { trail.draw(in: &canvas, at: context.date, zoom: zoom) }
                    }
                }
                if let position {
                    let tip = glide.map { $0.point(at: context.date) } ?? position
                    AgentCursorArrow()
                        .fill(color)
                        // Half of the line lies behind the fill, so the edge adds 1.5 points around the shape and takes nothing from it.
                        .background(AgentCursorArrow().stroke(ArchColor.pointerEdge, style: StrokeStyle(lineWidth: 3, lineJoin: .round)))
                        .frame(width: AgentCursorArrow.size.width, height: AgentCursorArrow.size.height)
                        // One shadow for the whole mark, so that the fill casts none on its edge.
                        .compositingGroup()
                        .shadow(color: color.opacity(0.5), radius: 3, y: 1)
                        .scaleEffect(size * press, anchor: .topLeading)
                        .offset(x: tip.x * zoom, y: tip.y * zoom)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear { show(acting.pointer(on: tabID), animated: false) }
        .onChange(of: acting.pointer(on: tabID)) { _, pointer in show(pointer, animated: true) }
    }

    private func show(_ pointer: AgentActingState.Pointer?, animated: Bool) {
        let animates = animated && !reduceMotion
        guard let pointer else {
            presses = AgentPointerPresses()
            press = 1
            if let glide { position = glide.point(at: .now) }
            glide = nil
            guard position != nil else { return }
            guard animates else {
                position = nil
                size = 0
                return
            }
            withAnimation(.smooth(duration: 0.25)) { size = 0 } completion: {
                if acting.pointer(on: tabID) == nil { position = nil }
            }
            return
        }
        color = pointer.color.color
        // A glide cut short starts the next one where the arrow is now.
        let previous = size > 0 ? (glide.map { $0.point(at: .now) } ?? position) : nil
        let wasDragging = presses.isDragging
        let steps = animates ? presses.next(from: previous, to: pointer) : []
        if !animates {
            presses = AgentPointerPresses()
            press = 1
        }
        if let previous {
            position = pointer.point
            // Eased in and out over exactly the travel, as the real drag's moves go, so that a press or a release lands as the arrow arrives.
            if animates, hypot(previous.x - pointer.point.x, previous.y - pointer.point.y) > 1 {
                let trail = AgentCursorTrail(id: pointer.serial, start: .now, from: previous, to: pointer.point, travel: max(pointer.travel, 0.12), color: pointer.color.color, isDrag: wasDragging && pointer.kind == .drag)
                glide = trail
                if hypot(previous.x - pointer.point.x, previous.y - pointer.point.y) > 6 { add(trail) }
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(trail.travel))
                    if glide?.id == trail.id { glide = nil }
                }
            } else {
                glide = nil
            }
        } else {
            glide = nil
            position = pointer.point
            withAnimation(animates ? .spring(duration: AgentPointerPresses.appearance, bounce: 0.2) : nil) { size = 1 }
        }
        for step in steps {
            Task { @MainActor in
                if step.delay > 0 { try? await Task.sleep(for: .seconds(step.delay)) }
                guard acting.pointer(on: tabID) != nil else { return }
                if step.isRelease {
                    withAnimation(.spring(duration: 0.35, bounce: 0.45)) { press = 1 }
                } else {
                    withAnimation(.easeOut(duration: 0.08)) { press = Self.pressedScale }
                }
            }
        }
    }

    private func add(_ trail: AgentCursorTrail) {
        trails.append(trail)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(trail.duration + 0.05))
            trails.removeAll { $0.id == trail.id }
        }
    }
}

/// When the agent's cursor presses and lets go for its pointer actions, which the cursor and the page's glow both follow so that the arrow's press and the glow's ripple start together: a click presses as the cursor reaches it, or has grown in at its first point, and lets go a moment later, as the real click's press and release come at once; a drag presses as the cursor reaches its start and lets go as it reaches its end. Any other action lets go of a drag left pressed, where the cursor is.
struct AgentPointerPresses: Equatable {
    /// The time between a click's press and its release on screen.
    static let clickHold: TimeInterval = 0.1
    /// How long the cursor takes to grow in at its first point, before which it does not press.
    static let appearance: TimeInterval = 0.3
    private(set) var isDragging = false

    struct Step: Equatable {
        /// How long after the action the cursor presses or lets go.
        let delay: TimeInterval
        let point: CGPoint
        let isRelease: Bool
    }

    /// The presses and releases for the cursor's move from `previous` to `pointer`, in order.
    mutating func next(from previous: CGPoint?, to pointer: AgentActingState.Pointer) -> [Step] {
        let moves = previous.map { hypot($0.x - pointer.point.x, $0.y - pointer.point.y) > 1 } ?? false
        let arrival = previous == nil ? Self.appearance : moves ? pointer.travel : 0
        var steps: [Step] = []
        if isDragging {
            isDragging = false
            if pointer.kind == .drag { return [Step(delay: arrival, point: pointer.point, isRelease: true)] }
            if let previous { steps.append(Step(delay: 0, point: previous, isRelease: true)) }
        }
        switch pointer.kind {
        case .click:
            steps.append(Step(delay: arrival, point: pointer.point, isRelease: false))
            steps.append(Step(delay: arrival + Self.clickHold, point: pointer.point, isRelease: true))
        case .drag:
            isDragging = true
            steps.append(Step(delay: arrival, point: pointer.point, isRelease: false))
        case .move, .scroll, .type:
            break
        }
        return steps
    }
}

/// A glide of the cursor from where it was toward a new point, eased in and out over its travel by the clock, and the faint trail of the agent's color behind it: a drag's is a wide soft ribbon, a glide's a short thin streak. The trail's head is the arrow's tip, and its tail follows a moment later, so that it ends at the point.
private struct AgentCursorTrail: Identifiable {
    let id: Int
    let start: Date
    let from: CGPoint
    let to: CGPoint
    let travel: TimeInterval
    let color: Color
    let isDrag: Bool

    /// How far the tail lags behind the head, in seconds.
    var lag: TimeInterval { isDrag ? 0.22 : 0.07 }
    var duration: TimeInterval { travel + lag }

    /// How far along the glide the cursor is `elapsed` seconds in, on the ease-in-out curve with control points 0.42, 0 and 0.58, 1.
    private func along(_ elapsed: TimeInterval) -> CGFloat {
        let x = min(max(elapsed / travel, 0), 1)
        func bezier(_ u: Double, _ p1: Double, _ p2: Double) -> Double { 3 * (1 - u) * (1 - u) * u * p1 + 3 * (1 - u) * u * u * p2 + u * u * u }
        // The curve's x grows with u, so halving finds the u for the elapsed time.
        var low = 0.0, high = 1.0
        for _ in 0..<20 {
            let mid = (low + high) / 2
            if bezier(mid, 0.42, 0.58) < x { low = mid } else { high = mid }
        }
        return CGFloat(bezier((low + high) / 2, 0, 1))
    }

    private func point(along fraction: CGFloat) -> CGPoint {
        CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction)
    }

    /// Where the arrow's tip is at `date`, at a zoom of 1.
    func point(at date: Date) -> CGPoint { point(along: along(date.timeIntervalSince(start))) }

    func draw(in context: inout GraphicsContext, at date: Date, zoom: CGFloat) {
        let elapsed = date.timeIntervalSince(start)
        guard elapsed >= 0, elapsed < duration else { return }
        let head = along(elapsed), tail = along(elapsed - lag)
        guard head - tail > 0.002 else { return }
        let a = point(along: tail), b = point(along: head)
        let start = CGPoint(x: a.x * zoom, y: a.y * zoom), end = CGPoint(x: b.x * zoom, y: b.y * zoom)
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        let strength = AgentTouchMark.strength * (isDrag ? 1 : 0.5)
        let shading = GraphicsContext.Shading.linearGradient(Gradient(colors: [color.opacity(0), color.opacity(strength)]), startPoint: start, endPoint: end)
        context.drawLayer { layer in
            layer.addFilter(.blur(radius: isDrag ? 2.5 : 1.2))
            layer.stroke(path, with: shading, style: StrokeStyle(lineWidth: isDrag ? 7 : 3, lineCap: .round))
        }
    }
}

/// The cursor's arrow: the shape of Arch's logo, turned so that its left side stands upright and its tip sits in the top-leading corner of its frame, as a pointer's does. Its size leaves room for the edge drawn around it.
private struct AgentCursorArrow: Shape {
    static let size = CGSize(width: 14.5, height: 18)

    /// The logo in its own measures, centered on x = 0: three corners of one radius joined by two straight sides and a base that curves inward.
    private static let corner: CGFloat = 40
    private static let tip = CGPoint(x: 0, y: 40)
    private static let foot = CGPoint(x: 128.19, y: 320.78)
    private static let baseCenter = CGPoint(x: 0, y: 545.44)
    /// The base meets each foot without a corner, which takes exactly what the foot leaves of the distance between their centers.
    private static let baseRadius = hypot(foot.x - baseCenter.x, foot.y - baseCenter.y) - corner

    func path(in rect: CGRect) -> Path {
        let foot = Self.foot, leftFoot = CGPoint(x: -foot.x, y: foot.y)
        // The angle between a side and the upright, and the one at which a foot meets the base.
        let side = Angle(radians: atan2(foot.x, foot.y - Self.tip.y))
        let base = Angle(radians: atan2(Self.baseCenter.y - foot.y, foot.x))
        let half = Angle(degrees: 180)
        var logo = Path()
        logo.addArc(center: Self.tip, radius: Self.corner, startAngle: half + side, endAngle: half + half - side, clockwise: false)
        logo.addArc(center: foot, radius: Self.corner, startAngle: .zero - side, endAngle: half - base, clockwise: false)
        logo.addArc(center: Self.baseCenter, radius: Self.baseRadius, startAngle: .zero - base, endAngle: base - half, clockwise: true)
        logo.addArc(center: leftFoot, radius: Self.corner, startAngle: base, endAngle: half + side, clockwise: false)
        logo.closeSubpath()
        let turned = logo.applying(CGAffineTransform(rotationAngle: -side.radians))
        let bounds = turned.boundingRect
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        return turned.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale).translatedBy(x: -bounds.minX, y: -bounds.minY))
    }
}
