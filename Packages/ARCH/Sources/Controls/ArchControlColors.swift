// Arch's shared controls: text fields (`archField`, `archFieldChrome`, `ArchSearchField`), buttons (`ArchButtonStyle`, `ArchIconButton`, `archMenu`), rows (`ArchRowButtonStyle`, `archRowFill`), boxes (`archBox`), and the color roles they share. New UI uses these instead of painting a background, corner, or padding in place (`docs/plan.md`, Controls module). The roles are the sidebar's: the field fill, the button hover and on fills, the row hover and selection fills, the box fill, the separator edge, and the accent color. Their values come from the primitive colors in `ArchPrimitiveColor`.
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

    /// The fill of a text field and of a chip or small badge at rest, such as a tab's shortcut number or a Persona's name in a prompt: black at 5% in the light appearance and white at 7% in the dark one.
    public func fieldFill(in scheme: ColorScheme) -> Color {
        field ?? (scheme == .dark ? ArchPrimitiveColor.white7 : ArchPrimitiveColor.black5)
    }

    /// A button's fill under the pointer: the primary color at 8%.
    public func hoverFill(in scheme: ColorScheme) -> Color {
        hover ?? ArchPrimitiveColor.primary8
    }

    /// A button's fill while it is on, pressed, or its menu is open: the primary color at 10%.
    public func onFill(in scheme: ColorScheme) -> Color {
        on ?? ArchPrimitiveColor.primary10
    }

    /// A row's fill under the pointer: black at 4% in the light appearance and white at 5% in the dark one.
    public func rowHoverFill(in scheme: ColorScheme) -> Color {
        rowHover ?? (scheme == .dark ? ArchPrimitiveColor.white5 : ArchPrimitiveColor.black4)
    }

    /// A selected row's fill: white at 80% in the light appearance and at 13% in the dark one.
    public func rowSelectedFill(in scheme: ColorScheme) -> Color {
        rowSelected ?? (scheme == .dark ? ArchPrimitiveColor.white13 : ArchPrimitiveColor.white80)
    }

    /// The standard box fill: the system's quaternary fill.
    public static let standardBoxFill = ArchPrimitiveColor.quaternarySystemFill

    /// A box's fill, as a card, a code block, a group of rows, or a suggestion under the keys: `standardBoxFill` unless the palette sets its own.
    public func boxFill(in scheme: ColorScheme) -> Color {
        box ?? Self.standardBoxFill
    }

    /// A button's fill while pressed: the primary color at 16%.
    public func pressedFill(in scheme: ColorScheme) -> Color {
        ArchPrimitiveColor.primary16
    }

    /// The user's own messages in the agent panel: the primary color at 7%.
    public func bubbleFill(in scheme: ColorScheme) -> Color {
        bubble ?? ArchPrimitiveColor.primary7
    }

    /// Exact text the user reviews before a decision: the primary color at 6%.
    public func quoteFill(in scheme: ColorScheme) -> Color {
        quote ?? ArchPrimitiveColor.primary6
    }

    /// The edge of a field or box with Increase Contrast, or nil without it.
    public static func edge(contrast: ColorSchemeContrast) -> Color? {
        contrast == .increased ? ArchPrimitiveColor.primary50 : nil
    }

    /// The ring around a focused or invalid control.
    public static func ring(isInvalid: Bool) -> Color {
        isInvalid ? ArchColor.error : ArchPrimitiveColor.keyboardFocusIndicator
    }

    /// The same roles for AppKit views that draw a control themselves, such as a text view or a button: the field fill for `appearance`.
    public static func nsFieldFill(for appearance: NSAppearance) -> NSColor {
        isDark(appearance) ? ArchPrimitiveColor.nsWhite7 : ArchPrimitiveColor.nsBlack5
    }

    /// A button's or choice row's fill under the pointer for AppKit views: the primary color at 8%, as `hoverFill(in:)`.
    public static func nsHoverFill(for appearance: NSAppearance) -> NSColor {
        ArchPrimitiveColor.nsPrimary(0.08, for: appearance)
    }

    /// A button's or choice row's fill while it is on or pressed for AppKit views: the primary color at 10%, as `onFill(in:)`.
    public static func nsOnFill(for appearance: NSAppearance) -> NSColor {
        ArchPrimitiveColor.nsPrimary(0.1, for: appearance)
    }

    /// A button's fill while pressed for AppKit views: the primary color at 16%, as `pressedFill(in:)`.
    public static func nsPressedFill(for appearance: NSAppearance) -> NSColor {
        ArchPrimitiveColor.nsPrimary(0.16, for: appearance)
    }

    /// The edge of a control with Increase Contrast for AppKit views: the primary color at 50%, as `edge(contrast:)`.
    public static func nsEdge(for appearance: NSAppearance) -> NSColor {
        ArchPrimitiveColor.nsPrimary(0.5, for: appearance)
    }

    /// The focus ring color for AppKit views.
    public static var nsFocusRing: NSColor { ArchPrimitiveColor.nsKeyboardFocusIndicator }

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
