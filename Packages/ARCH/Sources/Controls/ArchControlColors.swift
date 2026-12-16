// Arch's shared controls: text fields (`archField`, `archFieldChrome`, `ArchSearchField`), buttons (`ArchButtonStyle`, `ArchIconButton`, `archMenu`), rows (`ArchRowButtonStyle`, `archRowFill`), boxes (`archBox`), and the color roles they share. New UI uses these instead of painting a background, corner, or padding in place (`docs/plan.md`, Controls module). The roles are the sidebar's: the field fill, the button hover and on fills, the row hover and selection fills, the box fill, the separator edge, and the accent color.
import AppKit
import SwiftUI

/// The fills that Arch's controls draw with. A private window sets its own palette (`archControlColors`); everywhere else the standard roles follow the appearance.
public struct ArchControlColors: Equatable {
    /// Unset: the standard roles for the appearance.
    public var field: Color?
    public var hover: Color?
    public var on: Color?
    public var rowHover: Color?
    public var rowSelected: Color?
    public var box: Color?
    public var bubble: Color?
    public var quote: Color?

    public init(field: Color? = nil, hover: Color? = nil, on: Color? = nil, rowHover: Color? = nil, rowSelected: Color? = nil, box: Color? = nil,
                bubble: Color? = nil, quote: Color? = nil) {
        self.field = field
        self.hover = hover
        self.on = on
        self.rowHover = rowHover
        self.rowSelected = rowSelected
        self.box = box
        self.bubble = bubble
        self.quote = quote
    }

    /// The fill of a text field and of a chip at rest: black at 5% in the light appearance and white at 7% in the dark one.
    public func fieldFill(in scheme: ColorScheme) -> Color {
        field ?? (scheme == .dark ? .white.opacity(0.07) : .black.opacity(0.05))
    }

    /// A button's fill under the pointer: the primary color at 8%.
    public func hoverFill(in scheme: ColorScheme) -> Color {
        hover ?? .primary.opacity(0.08)
    }

    /// A button's fill while it is on, pressed, or its menu is open: the primary color at 10%.
    public func onFill(in scheme: ColorScheme) -> Color {
        on ?? .primary.opacity(0.1)
    }

    /// A row's fill under the pointer: black at 4% in the light appearance and white at 5% in the dark one.
    public func rowHoverFill(in scheme: ColorScheme) -> Color {
        rowHover ?? (scheme == .dark ? .white.opacity(0.05) : .black.opacity(0.04))
    }

    /// A selected row's fill: white at 80% in the light appearance and at 13% in the dark one.
    public func rowSelectedFill(in scheme: ColorScheme) -> Color {
        rowSelected ?? (scheme == .dark ? .white.opacity(0.13) : .white.opacity(0.8))
    }

    /// The standard box fill: the system's quaternary fill.
    public static let standardBoxFill = Color(nsColor: .quaternarySystemFill)

    /// A box's fill, as a card, a code block, a chip, or a suggestion under the keys: `standardBoxFill` unless the palette sets its own.
    public func boxFill(in scheme: ColorScheme) -> Color {
        box ?? Self.standardBoxFill
    }

    /// A button's fill while pressed: the primary color at 16%.
    public func pressedFill(in scheme: ColorScheme) -> Color {
        .primary.opacity(0.16)
    }

    /// The user's own messages and the attachment chip in the agent panel: the primary color at 7%.
    public func bubbleFill(in scheme: ColorScheme) -> Color {
        bubble ?? .primary.opacity(0.07)
    }

    /// Exact text the user reviews before a decision: the primary color at 6%.
    public func quoteFill(in scheme: ColorScheme) -> Color {
        quote ?? .primary.opacity(0.06)
    }

    /// The edge of a field or box with Increase Contrast, or nil without it.
    public static func edge(contrast: ColorSchemeContrast) -> Color? {
        contrast == .increased ? .primary.opacity(0.5) : nil
    }

    /// The ring around a focused or invalid control.
    public static func ring(isInvalid: Bool) -> Color {
        isInvalid ? ArchColor.error : Color(nsColor: .keyboardFocusIndicatorColor)
    }

    /// The same roles for AppKit views that draw a control themselves, such as a text view or a button: the field fill for `appearance`.
    public static func nsFieldFill(for appearance: NSAppearance) -> NSColor {
        isDark(appearance) ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.05)
    }

    /// A button's or choice row's fill under the pointer for AppKit views: the primary color at 8%, as `hoverFill(in:)`.
    public static func nsHoverFill(for appearance: NSAppearance) -> NSColor {
        primary(0.08, for: appearance)
    }

    /// A button's or choice row's fill while it is on or pressed for AppKit views: the primary color at 10%, as `onFill(in:)`.
    public static func nsOnFill(for appearance: NSAppearance) -> NSColor {
        primary(0.1, for: appearance)
    }

    /// A button's fill while pressed for AppKit views: the primary color at 16%, as `pressedFill(in:)`.
    public static func nsPressedFill(for appearance: NSAppearance) -> NSColor {
        primary(0.16, for: appearance)
    }

    /// The edge of a control with Increase Contrast for AppKit views: the primary color at 50%, as `edge(contrast:)`.
    public static func nsEdge(for appearance: NSAppearance) -> NSColor {
        primary(0.5, for: appearance)
    }

    /// The label color in `appearance` at `opacity` of its own opacity, as SwiftUI's `.primary.opacity(_:)` draws it.
    private static func primary(_ opacity: CGFloat, for appearance: NSAppearance) -> NSColor {
        var color = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            let label = NSColor.labelColor.usingColorSpace(.sRGB) ?? NSColor.labelColor
            color = label.withAlphaComponent(label.alphaComponent * opacity)
        }
        return color
    }

    /// The focus ring color for AppKit views.
    public static var nsFocusRing: NSColor { .keyboardFocusIndicatorColor }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

private struct ArchControlColorsKey: EnvironmentKey {
    static let defaultValue = ArchControlColors()
}

private struct ArchFieldIsInvalidKey: EnvironmentKey {
    static let defaultValue = false
}

public extension EnvironmentValues {
    /// The fills that Arch's controls draw with here, which a private window sets to its palette.
    var archControlColors: ArchControlColors {
        get { self[ArchControlColorsKey.self] }
        set { self[ArchControlColorsKey.self] = newValue }
    }

    /// Whether the fields here hold text that cannot be used, which draws their ring red.
    var archFieldIsInvalid: Bool {
        get { self[ArchFieldIsInvalidKey.self] }
        set { self[ArchFieldIsInvalidKey.self] = newValue }
    }
}

public extension View {
    /// Marks the fields inside as holding text that cannot be used.
    func archFieldInvalid(_ isInvalid: Bool) -> some View {
        environment(\.archFieldIsInvalid, isInvalid)
    }
}
