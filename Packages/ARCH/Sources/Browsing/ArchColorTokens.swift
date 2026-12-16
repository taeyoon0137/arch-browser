// Arch's color tokens: one definition of the colors that screens drawn with web content take, by role, resolved for the
// current Space's tint and each appearance. Surfaces and the divider come from `SpaceTheme`, control fills from
// `ArchControlColors`, text and the accent from the system's label and accent colors, and the syntax palette is defined
// here once. Web screens read them as CSS custom properties named `--arch-<role>` (`EngineColorTokens.css`); Chromium's
// developer tools take them through `EngineDevTools.open(colorTokens:)`.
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
            "surface-card": system(.windowBackgroundColor),
            "surface-raised": cssColor(srgb(controls.rowHoverFill(in: scheme)).over(surface, opacity: 1)),
            "surface-sunken": cssColor(srgb(controls.fieldFill(in: scheme)).over(surface, opacity: 1)),
            "divider": cssColor(theme.divider),
            "divider-translucent": cssColor(theme.translucentDivider),
            "text": system(.labelColor),
            "text-secondary": system(.secondaryLabelColor),
            "text-tertiary": system(.tertiaryLabelColor),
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
            "scroll-thumb": system(.tertiaryLabelColor),
            "status-error": system(.systemRed),
            "status-warning": system(.systemYellow),
            // Arch has no fill for status yet; the system color at 14% over the window reads as a tint behind a message.
            "status-error-surface": cssColor(SRGBColor(.systemRed, in: scheme).over(surface, opacity: 0.14)),
            "status-warning-surface": cssColor(SRGBColor(.systemYellow, in: scheme).over(surface, opacity: 0.14)),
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

/// The colors of code: the syntax palette of WebKit's Web Inspector on macOS (its `Main.css`: root variables and syntax rules, light and dark), with properties, calls, operators, and punctuation set apart as editors do.
enum SyntaxPalette {
    static let roles = ["syntax-variable", "syntax-keyword", "syntax-number", "syntax-bigint", "syntax-string", "syntax-regexp",
                        "syntax-comment", "syntax-attribute", "syntax-meta", "syntax-type", "syntax-link", "syntax-inserted",
                        "syntax-deleted", "syntax-property", "syntax-function", "syntax-operator", "syntax-punctuation"]

    static func values(_ scheme: ColorScheme) -> [String: String] {
        let light = ["hsl(0 0% 15%)", "hsl(309 85% 35%)", "hsl(248 100% 40%)", "hsl(192 100% 38%)", "hsl(1 79% 42%)", "hsl(20 100% 44%)",
                     "hsl(119 100% 22%)", "hsl(44 53% 33%)", "hsl(0 0% 75%)", "hsl(0 0% 15%)", "hsl(240 100% 52%)", "hsl(90 61% 25%)",
                     "hsl(0 100% 35%)", "hsl(195 100% 28%)", "hsl(214 80% 40%)", "hsl(0 0% 38%)", "hsl(0 0% 45%)"]
        let dark = ["hsl(0 0% 85%)", "hsl(299 71% 80%)", "hsl(276 100% 85%)", "hsl(195 100% 85%)", "hsl(28 84% 63%)", "hsl(20 100% 64%)",
                    "hsl(119 40% 72%)", "hsl(27 100% 80%)", "hsl(0 0% 60%)", "hsl(160 69% 64%)", "hsl(223 100% 77%)", "hsl(70 64% 70%)",
                    "hsl(0 84% 75%)", "hsl(195 70% 72%)", "hsl(218 64% 76%)", "hsl(0 0% 72%)", "hsl(0 0% 62%)"]
        return Dictionary(uniqueKeysWithValues: zip(roles, scheme == .dark ? dark : light))
    }
}
