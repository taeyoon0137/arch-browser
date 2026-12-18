// The press feedback that every pressable element shares: it shrinks a little while pressed and springs back when released (`archPressScale`), and `ArchPlainButtonStyle` gives a plain button the same feedback.
import SwiftUI

/// How far a pressed element shrinks: a small control more than a wide row, so both move by a similar few points.
public enum ArchPressScale: Equatable, Sendable {
    /// A text, icon, round or chip button, or a tile narrower than about 60 points: 94%.
    case control
    /// A row, card or tile that spans its container: 98%.
    case row

    /// The scale while pressed.
    public var pressed: CGFloat {
        switch self {
        case .control: 0.94
        case .row: 0.98
        }
    }

    /// The motion both ways: a short spring that settles without a visible bounce.
    public static var animation: Animation { .spring(response: 0.22, dampingFraction: 0.7) }
}

public extension View {
    /// Shrinks the view around its center while `isPressed`, with its fill and edge, and springs it back on release. It never changes the layout, and with Reduce Motion the view keeps its size.
    func archPressScale(_ isPressed: Bool, _ amount: ArchPressScale = .control) -> some View {
        modifier(ArchPressScaleModifier(isPressed: isPressed, amount: amount))
    }
}

private struct ArchPressScaleModifier: ViewModifier {
    let isPressed: Bool
    let amount: ArchPressScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scaleEffect(isPressed && !reduceMotion ? amount.pressed : 1, anchor: .center)
            .animation(reduceMotion ? nil : ArchPressScale.animation, value: isPressed)
    }
}

/// A plain button that shrinks while pressed (`archPressScale`, `.row` unless given `.control`): for a row, tile, card or hand-drawn link that draws its own look. A button that is only a hit area over other content keeps `.plain`.
public struct ArchPlainButtonStyle: ButtonStyle {
    let amount: ArchPressScale

    /// `amount` is `.control` for a small mark, such as a sidebar symbol or a floating circle.
    public init(_ amount: ArchPressScale = .row) {
        self.amount = amount
    }

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .archPressScale(configuration.isPressed, amount)
    }
}

public extension ButtonStyle where Self == ArchPlainButtonStyle {
    /// A plain button with Arch's press feedback.
    static var archPlain: ArchPlainButtonStyle { ArchPlainButtonStyle() }
}
