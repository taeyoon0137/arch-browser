// Arch's color tokens: one definition of the colors that screens drawn with web content take, by role, resolved for the
// current Space's tint and each appearance. Surfaces and the divider come from `SpaceTheme`, control fills from
// `ArchControlColors`, text from Arch's label colors and the accent from the system's, and the syntax palette from
// `SyntaxPalette`, which native code blocks read too. Web screens read them as CSS custom properties named `--arch-<role>` (`EngineColorTokens.css`); Chromium's
// developer tools take them through `EngineDevTools.open(colorTokens:)` and, while open, `setColorTokens(_:)`.
import AppKit
import ARCHEngine
import Controls
import SwiftUI

/// The tokens of one Space in both appearances.
struct ArchColorTokens: Equatable {
    /// The role names, each with the CSS color of its value, in the light and dark appearances.
    let light: [String: String]
    let dark: [String: String]
    /// The window's surface (`surface-window`) in each appearance.
    private let lightSurface: SRGBColor
    private let darkSurface: SRGBColor

    /// Every role, in the order the CSS lists them.
    static let roles = [
        "surface-window", "surface-card", "surface-raised", "surface-sunken", "divider", "divider-translucent",
        "text", "text-secondary", "text-tertiary", "accent", "on-accent", "selection-text",
        "fill-field", "fill-hover", "fill-on", "fill-pressed", "fill-row-hover", "fill-row-selected", "fill-box", "scroll-thumb",
        "status-error", "status-warning", "status-error-surface", "status-warning-surface",
    ] + SyntaxPalette.roles

    init(tint: SpaceTint, strength: TintStrength, isPrivate: Bool) {
        let lightTheme = SpaceTheme(tint: tint, strength: strength, colorScheme: .light, isPrivate: isPrivate)
        let darkTheme = SpaceTheme(tint: tint, strength: strength, colorScheme: .dark, isPrivate: isPrivate)
        light = Self.values(lightTheme)
        dark = Self.values(darkTheme)
        lightSurface = lightTheme.windowBackground
        darkSurface = darkTheme.windowBackground
    }

    /// The window's surface as a color that follows the appearance it draws in, for a window of its own that shows a web screen, such as the developer tools' window.
    var windowSurface: NSColor {
        let light = NSColor(srgbRed: lightSurface.red, green: lightSurface.green, blue: lightSurface.blue, alpha: 1)
        let dark = NSColor(srgbRed: darkSurface.red, green: darkSurface.green, blue: darkSurface.blue, alpha: 1)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }

    /// The tokens as the engine passes them on.
    var engineTokens: EngineColorTokens {
        EngineColorTokens(light: light, dark: dark)
    }

    private static func values(_ theme: SpaceTheme) -> [String: String] {
        let scheme = theme.colorScheme
        let controls = theme.isPrivate ? SpaceTheme.privateControlColors : ArchControlColors()
        let surface = theme.windowBackground
        func srgb(_ color: Color) -> SRGBColor { SRGBColor(NSColor(color), in: scheme) }
        func css(_ color: Color) -> String { cssColor(srgb(color)) }
        func system(_ color: NSColor) -> String { cssColor(SRGBColor(color, in: scheme)) }
        var values: [String: String] = [
            // Surfaces: the window as the sidebar and its panels show it, the page card, and the window raised by the row hover fill and sunk by the
            // field fill, the steps Arch's controls take over it.
            "surface-window": cssColor(surface),
            "surface-card": css(ArchColor.surface),
            "surface-raised": cssColor(srgb(controls.rowHoverFill(in: scheme)).over(surface, opacity: 1)),
            "surface-sunken": cssColor(srgb(controls.fieldFill(in: scheme)).over(surface, opacity: 1)),
            "divider": cssColor(theme.divider),
            "divider-translucent": cssColor(theme.translucentDivider),
            "text": css(ArchColor.label),
            "text-secondary": css(ArchColor.secondaryLabel),
            "text-tertiary": css(ArchColor.tertiaryLabel),
            "accent": system(.controlAccentColor),
            "on-accent": system(.alternateSelectedControlTextColor),
            "selection-text": system(.selectedTextBackgroundColor),
            "fill-field": css(controls.fieldFill(in: scheme)),
            "fill-hover": css(controls.hoverFill(in: scheme)),
            "fill-on": css(controls.onFill(in: scheme)),
            "fill-pressed": css(controls.pressedFill(in: scheme)),
            "fill-row-hover": css(controls.rowHoverFill(in: scheme)),
            "fill-row-selected": css(controls.rowSelectedFill(in: scheme)),
            "fill-box": css(controls.boxFill(in: scheme)),
            "scroll-thumb": css(ArchColor.tertiaryLabel),
            "status-error": css(ArchColor.error),
            "status-warning": css(ArchColor.warning),
            // Arch has no fill for status yet; the system color at 14% over the window reads as a tint behind a message.
            "status-error-surface": cssColor(srgb(ArchColor.error).over(surface, opacity: 0.14)),
            "status-warning-surface": cssColor(srgb(ArchColor.warning).over(surface, opacity: 0.14)),
        ]
        for (role, value) in SyntaxPalette.values(scheme) {
            values[role] = value
        }
        return values
    }

    /// `color` as CSS: `#rrggbb`, or `#rrggbbaa` while translucent.
    static func cssColor(_ color: SRGBColor) -> String {
        let parts = [color.red, color.green, color.blue, color.alpha].map { Int((max(0, min(1, $0)) * 255).rounded()) }
        return "#" + parts.prefix(parts[3] == 255 ? 3 : 4).map { String(format: "%02x", $0) }.joined()
    }
}
