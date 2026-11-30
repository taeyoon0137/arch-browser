import Agent
import SwiftUI

/// An inset glow for a tab's row and viewport, independent of the engine and selection fill.
struct AgentActingGlow: View {
    @ObservedObject var acting: AgentActingState
    let tabID: UUID
    let cornerRadius: CGFloat
    var depth: CGFloat = 6
    @Environment(\.spaceTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if acting.tabIDs.contains(tabID) {
                if reduceMotion {
                    glow(strength: 0.85)
                } else {
                    TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                        let phase = context.date.timeIntervalSinceReferenceDate * 2 * .pi / 3
                        glow(strength: 0.8 + 0.15 * sin(phase))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func glow(strength: Double) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let color = Self.color(contrasting: theme.tint, in: theme.colorScheme)
        return shape.stroke(color.opacity(strength), lineWidth: depth * 2)
            .blur(radius: depth)
            .overlay(shape.strokeBorder(color.opacity(strength * 0.65), lineWidth: 1))
            .clipShape(shape)
    }

    /// Chooses the more distant of two system accents so a space's focus ring stays distinct.
    static func color(contrasting tint: Color, in scheme: ColorScheme) -> Color {
        let selection = SRGBColor(NSColor(tint), in: scheme)
        let teal = SRGBColor(.systemTeal, in: scheme)
        let purple = SRGBColor(.systemPurple, in: scheme)
        func distance(_ color: SRGBColor) -> Double {
            pow(color.red - selection.red, 2) + pow(color.green - selection.green, 2) + pow(color.blue - selection.blue, 2)
        }
        return distance(teal) >= distance(purple) ? teal.color : purple.color
    }
}
