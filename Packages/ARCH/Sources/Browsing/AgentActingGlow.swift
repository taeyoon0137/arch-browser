import Agent
import SwiftUI

/// A quiet inset glow for a tab's row and viewport in the colors of the agents using it, independent of the engine and selection fill: a thin edge and a short soft fade inward in which a few faint patches of light drift along the edge at their own speeds while the whole breathes slowly. Each pointer action of an agent in the tab sends a faint wave of light along the edge, from the edge point nearest the action in the page and as a short brightening in a row or tile. Over a page, a barely tinted surface covers the whole pane, and each press and release of the agent's pointer ripples it from the point, as bands of light and shade that spread, fade with distance, and stir the edge light when they reach it. The glow and the surface grow in from the edge as an agent starts using the tab and draw back into the edge as the agent stops; with Reduce Motion they stand still and send no wave or ripple.
struct AgentActingGlow: View {
    @ObservedObject var acting: AgentActingState
    let tabID: UUID
    let cornerRadius: CGFloat
    var depth: CGFloat = 3
    /// The page's zoom factor now, which places waves and ripples at the agent's pointer actions and shows the surface; nil in a row or tile, where an action only brightens the glow a little.
    var zoomFactor: (() -> Double)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How far the glow reaches in from the edge, 0 to 1, which follows whether an agent uses the tab; nil until the view first shows, which shows the glow as it stands.
    @State private var reach: Double?
    /// The colors of the agents that use the tab, or used it last, in which the glow draws back.
    @State private var lastColors: [Color] = []
    @State private var waves: [AgentActingGlowWave] = []
    @State private var ripples: [AgentActingGlowRipple] = []
    /// Follows the presses and releases of the tab's pointer actions, as the cursor does, so that a ripple starts as the cursor presses or lets go.
    @State private var presses = AgentPointerPresses()

    private var isActing: Bool { acting.tabIDs.contains(tabID) }

    private var colors: [Color] { acting.actors(on: tabID).map(\.color.color) }

    var body: some View {
        let colors = colors
        return Color.clear
            .modifier(AgentActingGlowRing(cornerRadius: cornerRadius, depth: depth, colors: colors.isEmpty ? lastColors : colors, moves: !reduceMotion, surface: zoomFactor != nil, waves: waves, ripples: ripples, reach: reach ?? (isActing ? 1 : 0)))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear { reach = isActing ? 1 : 0 }
            .onChange(of: colors, initial: true) { _, colors in if !colors.isEmpty { lastColors = colors } }
            .onChange(of: isActing) { _, isActing in
                // Reduce Motion shows and takes away the glow at once.
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.45)) { reach = isActing ? 1 : 0 }
                if !isActing { presses = AgentPointerPresses() }
            }
            .onChange(of: acting.pointer(on: tabID)) { old, pointer in
                guard let pointer, pointer.serial != old?.serial, !reduceMotion else { return }
                let zoom = zoomFactor.map { CGFloat($0() > 0 ? $0() : 1) }
                let wave = AgentActingGlowWave(id: pointer.serial, start: .now, color: pointer.color.color, origin: zoom.map { CGPoint(x: pointer.point.x * $0, y: pointer.point.y * $0) })
                waves.append(wave)
                var added: [AgentActingGlowRipple] = []
                for press in presses.next(from: old?.point, to: pointer) {
                    guard let zoom else { continue }
                    added.append(AgentActingGlowRipple(id: UUID(), start: .now.addingTimeInterval(press.delay), color: pointer.color.color, point: CGPoint(x: press.point.x * zoom, y: press.point.y * zoom), isRelease: press.isRelease))
                }
                ripples.append(contentsOf: added)
                let lasts = added.map { $0.start.timeIntervalSinceNow + $0.duration }.max() ?? 0
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(max(AgentActingGlowWave.duration, lasts) + 0.05))
                    waves.removeAll { $0.id == wave.id }
                    ripples.removeAll { ripple in added.contains { $0.id == ripple.id } }
                }
            }
    }
}

/// A wave of light that one pointer action sends along the glow: from the edge point nearest `origin` in the view, or, with no origin, a short brightening of the whole glow.
struct AgentActingGlowWave: Identifiable, Equatable {
    static let duration: TimeInterval = 1.1
    let id: Int
    let start: Date
    let color: Color
    let origin: CGPoint?
}

extension AgentColor {
    /// The color as Arch draws it: the Space tint of its name, which adapts to the appearance.
    var color: Color {
        let tint: SpaceTint = switch self {
        case .blue: .blue
        case .orange: .orange
        case .purple: .purple
        case .green: .green
        case .pink: .pink
        case .teal: .teal
        }
        return Color(nsColor: tint.nsColor)
    }
}

/// How strongly the agent's touches mark the page: the peak of a press's or release's ripple and of a drag's ribbon, which are one kind of mark and so match.
enum AgentTouchMark {
    static let strength = 0.15
}

/// A ripple on the page's surface from a press or a release of the agent's pointer at `point` in the view: a release's ripple spreads wider and lasts longer than a press's, and both settle close to the point.
struct AgentActingGlowRipple: Identifiable, Equatable {
    let id: UUID
    let start: Date
    let color: Color
    let point: CGPoint
    let isRelease: Bool

    var duration: TimeInterval { isRelease ? 1.0 : 0.5 }
    /// How fast the ripple's bands spread, in points a second.
    var speed: Double { isRelease ? 160 : 100 }
    /// The width of the ripple's group of bands and the distance between two bright bands.
    var spread: Double { isRelease ? 22 : 13 }
    var wavelength: Double { isRelease ? 42 : 26 }
    var amplitude: Double { isRelease ? 1 : 0.7 }
    /// The distance from the point at which the ripple has died away.
    var reach: Double { isRelease ? 170 : 70 }

    /// The ripple's height at `distance` from its point, `age` seconds after it starts, from -1 to 1: a few bands around the front, weaker with time and gone by `reach`.
    func height(atDistance distance: Double, age: TimeInterval) -> Double {
        guard age >= 0, age < duration, distance < reach else { return 0 }
        let offset = distance - speed * age
        let envelope = exp(-(offset * offset) / (spread * spread))
        let fade = pow(1 - age / duration, 1.4) * min(age / 0.05, 1)
        let falloff = pow(1 - distance / reach, 2)
        return amplitude * fade * envelope * falloff * sin(2 * .pi * offset / wavelength)
    }
}

/// The glow's ring at `reach` of its depth from the edge, and the surface over as much of the pane from the edge, which an animation grows from the edge inward and draws back into it. It draws nothing at no reach, so a tab no agent uses keeps no timeline running.
private struct AgentActingGlowRing: ViewModifier, Animatable {
    let cornerRadius: CGFloat
    let depth: CGFloat
    /// The colors of the agents, which share the glow from one corner to the other when there are several.
    let colors: [Color]
    let moves: Bool
    /// Whether the glow covers the pane with the surface that pointer actions ripple, over a page.
    let surface: Bool
    let waves: [AgentActingGlowWave]
    let ripples: [AgentActingGlowRipple]
    var reach: Double

    var animatableData: Double {
        get { reach }
        set { reach = newValue }
    }

    func body(content: Content) -> some View {
        content.overlay {
            if reach > 0 {
                if moves {
                    TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                        canvas(at: context.date)
                    }
                } else {
                    canvas(at: nil)
                }
            }
        }
    }

    /// Draws the glow at `date`, or still with no date: the surface with its ripples, then a field of light in the agents' colors, drifting patches, waves, and ripples over a breathing base, seen only through the band along the edge.
    private func canvas(at date: Date?) -> some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            guard bounds.width > 1, bounds.height > 1 else { return }
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).path(in: bounds)
            let reach = CGFloat(reach)
            let band = depth * reach
            context.clip(to: shape)
            if surface {
                context.drawLayer { layer in
                    // So faint that it only tints the page, which stays as readable as without it.
                    layer.fill(Path(bounds), with: shading(opacity: 0.03, in: bounds))
                    if let date { drawRipples(in: &layer, bounds: bounds, at: date, light: AgentTouchMark.strength * 1.6, shade: 0.85) }
                    if reach < 1 {
                        // The surface fills in from the edge as the glow grows and draws back into it.
                        let inset = reach * (min(bounds.width, bounds.height) / 2 + 48)
                        layer.blendMode = .destinationIn
                        layer.drawLayer { mask in
                            mask.addFilter(.blur(radius: 24))
                            mask.stroke(shape, with: .color(.white), lineWidth: 2 * inset)
                        }
                    }
                }
            }
            context.drawLayer { layer in
                drawField(in: &layer, bounds: bounds, at: date)
                // The band keeps the field only along the edge: a fade inward over twice the depth from the 1-point edge.
                layer.blendMode = .destinationIn
                layer.drawLayer { mask in
                    let steps = 6
                    for step in 0..<steps {
                        let fraction = 1 - CGFloat(step) / CGFloat(steps)
                        mask.stroke(shape, with: .color(.white.opacity(1 / Double(steps))), lineWidth: 4 * band * fraction * fraction)
                    }
                    mask.stroke(shape, with: .color(.white), lineWidth: 2 * reach)
                }
            }
        }
    }

    private func shading(opacity: Double, in bounds: CGRect) -> GraphicsContext.Shading {
        .linearGradient(Gradient(colors: colors.map { $0.opacity(opacity) }), startPoint: bounds.origin, endPoint: CGPoint(x: bounds.maxX, y: bounds.maxY))
    }

    private func drawField(in context: inout GraphicsContext, bounds: CGRect, at date: Date?) {
        let perimeter = 2 * (bounds.width + bounds.height)
        guard let date else {
            context.fill(Path(bounds), with: shading(opacity: 0.25, in: bounds))
            return
        }
        let t = date.timeIntervalSinceReferenceDate
        // Breathing over about four seconds, with a slower swell so that no two breaths match.
        let breath = 1 + 0.14 * sin(t * 2 * .pi / 4.1) + 0.06 * sin(t * 2 * .pi / 9.7 + 1.3)
        var flash = 0.0
        for wave in waves where wave.origin == nil {
            let progress = date.timeIntervalSince(wave.start) / AgentActingGlowWave.duration
            guard progress >= 0, progress < 1 else { continue }
            flash += 0.45 * sin(.pi * min(progress * 3, 1) / 2) * pow(1 - progress, 2)
        }
        let gain = breath * (1 + flash)
        context.fill(Path(bounds), with: shading(opacity: 0.15 * gain, in: bounds))
        // Three patches of light, each going around the edge at its own speed and direction and swelling on its own beat; the speeds share no ratio, so the pattern does not repeat.
        let patches: [(start: Double, speed: Double, sway: Double, beat: Double, phase: Double)] = [
            (0.08, 0.0230, 0.050, 0.37, 0.0),
            (0.47, -0.0161, 0.070, 0.23, 2.1),
            (0.76, 0.0127, 0.040, 0.29, 4.4),
        ]
        let radius = max(perimeter * 0.11, 24)
        for (index, patch) in patches.enumerated() where !colors.isEmpty {
            let color = colors[index % colors.count]
            let along = patch.start + patch.speed * t + patch.sway * sin(t * patch.beat + patch.phase)
            let strength = 0.09 + 0.07 * sin(t * patch.beat * 1.618 + patch.phase)
            let center = Self.point(along: along, of: bounds)
            context.fill(Path(bounds), with: .radialGradient(Gradient(colors: [color.opacity(strength * gain), color.opacity(0)]), center: center, startRadius: 0, endRadius: radius))
        }
        // Each wave's front runs out from the edge point nearest its action and fades as it spreads, leaving a short afterglow behind it.
        let farthest = min(max(perimeter * 0.12, 140), 520)
        for wave in waves {
            guard let origin = wave.origin else { continue }
            let color = wave.color
            let progress = date.timeIntervalSince(wave.start) / AgentActingGlowWave.duration
            guard progress >= 0, progress < 1 else { continue }
            let center = Self.nearestEdgePoint(to: origin, in: bounds)
            let eased = 1 - pow(1 - progress, 2)
            let front = max(farthest * eased, 1)
            let width = farthest * 0.45
            let end = front + width * 0.35
            let strength = 0.2 * pow(1 - progress, 1.2) * sin(.pi * min(progress * 8, 1) / 2)
            let stops: [Gradient.Stop] = [
                .init(color: color.opacity(strength * 0.3), location: 0),
                .init(color: color.opacity(strength * 0.3), location: max(0, (front - width) / end)),
                .init(color: color.opacity(strength), location: front / end),
                .init(color: color.opacity(0), location: 1),
            ]
            context.fill(Path(bounds), with: .radialGradient(Gradient(stops: stops), center: center, startRadius: 0, endRadius: end))
        }
        // Ripples on the surface stir the edge light where they reach it.
        drawRipples(in: &context, bounds: bounds, at: date, light: 0.14, shade: 0.5)
    }

    /// Draws the ripples at `date`: their light bands add up to `light` of the agent's color, and their shade bands take up to `shade` of what is below away.
    private func drawRipples(in context: inout GraphicsContext, bounds: CGRect, at date: Date, light: Double, shade: Double) {
        for ripple in ripples {
            let age = date.timeIntervalSince(ripple.start)
            guard age >= 0, age < ripple.duration else { continue }
            let front = ripple.speed * age
            let color = ripple.color
            let near = max(0, front - 2.6 * ripple.spread), far = min(front + 2.6 * ripple.spread, ripple.reach)
            guard far > near else { continue }
            var lights: [Gradient.Stop] = [], shades: [Gradient.Stop] = []
            if near > 0 {
                lights.append(.init(color: color.opacity(0), location: 0))
                shades.append(.init(color: .white.opacity(0), location: 0))
            }
            let samples = 32
            for sample in 0...samples {
                let distance = near + (far - near) * Double(sample) / Double(samples)
                let height = ripple.height(atDistance: distance, age: age)
                let location = distance / far
                lights.append(.init(color: color.opacity(light * max(height, 0)), location: location))
                shades.append(.init(color: .white.opacity(min(shade * max(-height, 0), 1)), location: location))
            }
            let center = ripple.point
            context.fill(Path(bounds), with: .radialGradient(Gradient(stops: lights), center: center, startRadius: 0, endRadius: far))
            var under = context
            under.blendMode = .destinationOut
            under.fill(Path(bounds), with: .radialGradient(Gradient(stops: shades), center: center, startRadius: 0, endRadius: far))
        }
    }

    /// The point `along` the way around the edge of `bounds`, clockwise from the top leading corner, which wraps every whole turn.
    static func point(along: Double, of bounds: CGRect) -> CGPoint {
        let perimeter = 2 * (bounds.width + bounds.height)
        var distance = CGFloat(along - along.rounded(.down)) * perimeter
        if distance < bounds.width { return CGPoint(x: bounds.minX + distance, y: bounds.minY) }
        distance -= bounds.width
        if distance < bounds.height { return CGPoint(x: bounds.maxX, y: bounds.minY + distance) }
        distance -= bounds.height
        if distance < bounds.width { return CGPoint(x: bounds.maxX - distance, y: bounds.maxY) }
        distance -= bounds.width
        return CGPoint(x: bounds.minX, y: bounds.maxY - distance)
    }

    /// The point on the edge of `bounds` nearest `point`.
    static func nearestEdgePoint(to point: CGPoint, in bounds: CGRect) -> CGPoint {
        let x = min(max(point.x, bounds.minX), bounds.maxX)
        let y = min(max(point.y, bounds.minY), bounds.maxY)
        let distances = [x - bounds.minX, bounds.maxX - x, y - bounds.minY, bounds.maxY - y]
        switch distances.firstIndex(of: distances.min()!)! {
        case 0: return CGPoint(x: bounds.minX, y: y)
        case 1: return CGPoint(x: bounds.maxX, y: y)
        case 2: return CGPoint(x: x, y: bounds.minY)
        default: return CGPoint(x: x, y: bounds.maxY)
        }
    }
}
