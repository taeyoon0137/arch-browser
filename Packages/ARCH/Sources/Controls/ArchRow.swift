// Arch's rows and boxes. A row is a line in a list that acts as a whole, as a tab, a history entry, a download, a conversation, or a tool row: its fill under the pointer and while selected comes from the shared color roles, so a private window's palette reaches every list. A box is a card, code block, chip, or suggestion drawn on the box fill.
import AppKit
import SwiftUI

/// The measures of a row.
///
/// | Row | Height | Corners | Leading inset | Trailing inset |
/// | --- | --- | --- | --- | --- |
/// | `regular` | 36 | 12 | 10 | 6 |
/// | `compact` | 32 | 12 | 10 | 10 |
/// | `twoLine` | 40 | 12 | 10 | 10 |
///
/// `regular` is the sidebar's: tabs, folders, the library's tool rows, downloads, plugin items, and New Tab. `compact` is the lists inside a panel, as the agent panel's earlier tasks.
public enum ArchRowSize: Equatable {
    case regular
    case compact
    /// A row with a second line, as a connected client's access or a history entry: 40 points high.
    case twoLine

    public var height: CGFloat {
        switch self {
        case .compact: 32
        case .regular: 36
        case .twoLine: 40
        }
    }
    public static let cornerRadius: CGFloat = 12
    public var leadingPadding: CGFloat { 10 }
    public var trailingPadding: CGFloat { self == .regular ? 6 : 10 }
}

/// Draws a row's fill: the selection fill while selected, the hover fill under the pointer, or none, with the edge under Increase Contrast while a fill shows, as Arch's buttons and boxes have.
public struct ArchRowFill: ViewModifier {
    let isHovering: Bool
    let isSelected: Bool
    let cornerRadius: CGFloat
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    public init(isHovering: Bool, isSelected: Bool = false, cornerRadius: CGFloat = ArchRowSize.cornerRadius) {
        self.isHovering = isHovering
        self.isSelected = isSelected
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(isSelected ? colors.rowSelectedFill(in: colorScheme) : isHovering ? colors.rowHoverFill(in: colorScheme) : .clear))
            .overlay {
                // Drawn inside the row's edge, so that a list that clips at the row's bounds keeps all four sides at the same width.
                if let edge = ArchControlColors.edge(contrast: contrast), isSelected || isHovering {
                    shape.strokeBorder(edge, lineWidth: 1).allowsHitTesting(false)
                }
            }
    }
}

public extension View {
    /// Draws a row's fill under the pointer or while selected, for a row that tracks the pointer itself.
    func archRowFill(isHovering: Bool, isSelected: Bool = false, cornerRadius: CGFloat = ArchRowSize.cornerRadius) -> some View {
        modifier(ArchRowFill(isHovering: isHovering, isSelected: isSelected, cornerRadius: cornerRadius))
    }

    /// Draws a box: the box fill at `cornerRadius`, with an edge under Increase Contrast.
    func archBox(cornerRadius: CGFloat) -> some View {
        modifier(ArchBox(shape: AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))))
    }

    /// Draws a chip at rest: the field fill in a capsule, with an edge under Increase Contrast.
    func archChip() -> some View {
        modifier(ArchBox(shape: AnyShape(Capsule()), isChip: true))
    }
}

private struct ArchBox: ViewModifier {
    let shape: AnyShape
    var isChip = false
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(shape.fill(isChip ? colors.fieldFill(in: colorScheme) : colors.boxFill(in: colorScheme)))
            .overlay {
                if let edge = ArchControlColors.edge(contrast: contrast) {
                    shape.stroke(edge, lineWidth: 1).allowsHitTesting(false)
                }
            }
    }
}

/// A row that acts as a whole: its label, with its own content, takes the row's insets and height, the hover fill under the pointer, and the selection fill while `isSelected`; the whole row takes clicks.
public struct ArchRowButtonStyle: ButtonStyle {
    let size: ArchRowSize
    let isSelected: Bool
    /// Whether the label is drawn in the secondary color, as the sidebar's tool rows are.
    let isSecondary: Bool
    /// Whether the row has the keyboard, for a row in a list that takes the focus itself and moves its selection with the arrow keys, as Settings' sidebar does: inside such a list every row reads the list's focus as its own, so the list says which one has it. Nil leaves it to the row's own focus.
    let isFocused: Bool?

    public init(size: ArchRowSize = .regular, isSelected: Bool = false, isSecondary: Bool = false, isFocused: Bool? = nil) {
        self.size = size
        self.isSelected = isSelected
        self.isSecondary = isSecondary
        self.isFocused = isFocused
    }

    public func makeBody(configuration: Configuration) -> some View {
        ArchRowBody(size: size, isSelected: isSelected, isSecondary: isSecondary, isPressed: configuration.isPressed, focus: isFocused) { configuration.label }
            .archPressScale(configuration.isPressed, .row)
    }
}

public extension ButtonStyle where Self == ArchRowButtonStyle {
    /// Arch's row at `size`.
    static func archRow(_ size: ArchRowSize = .regular, isSelected: Bool = false, isSecondary: Bool = false, isFocused: Bool? = nil) -> ArchRowButtonStyle {
        ArchRowButtonStyle(size: size, isSelected: isSelected, isSecondary: isSecondary, isFocused: isFocused)
    }
}

private struct ArchRowBody<Label: View>: View {
    let size: ArchRowSize
    let isSelected: Bool
    let isSecondary: Bool
    let isPressed: Bool
    let focus: Bool?
    @ViewBuilder let label: () -> Label
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    var body: some View {
        label()
            .padding(.leading, size.leadingPadding)
            .padding(.trailing, size.trailingPadding)
            .frame(minHeight: size.height)
            .contentShape(Rectangle())
            // The row draws Arch's ring, as Arch's buttons do, so the system's ring does not draw a second one.
            .focusEffectDisabled()
            .foregroundStyle(isSecondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            // A custom style is not dimmed by the system when disabled, so the row fades as Arch's buttons do.
            .opacity(isEnabled ? 1 : 0.4)
            .archRowFill(isHovering: (isHovering || isPressed) && isEnabled, isSelected: isSelected)
            .overlay {
                // Without full keyboard access a row takes no focus, and `isFocused` then reports a focused container, so every row in it would ring. The ring lies inside the row's edge, since rows stand 2 points apart in lists that clip at their edges: one drawn outside would be cut off at the list's edges and cross the next row.
                if (focus ?? isFocused) && NSApp.isFullKeyboardAccessEnabled {
                    RoundedRectangle(cornerRadius: ArchRowSize.cornerRadius, style: .continuous)
                        .strokeBorder(ArchControlColors.ring.opacity(0.75), lineWidth: 2.5).allowsHitTesting(false)
                }
            }
            .onHover { isHovering = $0 }
    }
}
