// The colors of code, defined once by role: web screens read them as CSS custom properties (`ArchColorTokens`), and native views, such as a code block in an agent reply, as AppKit colors.
import AppKit
import SwiftUI

/// The colors of code: the syntax palette of WebKit's Web Inspector on macOS (its `Main.css`: root variables and syntax rules, light and dark), with properties, calls, operators, and punctuation set apart as editors do.
public enum SyntaxPalette {
    /// A CSS `hsl()` color: hue in degrees, saturation and lightness in percent.
    struct HSL: Equatable {
        let hue: Int, saturation: Int, lightness: Int
        init(_ hue: Int, _ saturation: Int, _ lightness: Int) {
            self.hue = hue
            self.saturation = saturation
            self.lightness = lightness
        }

        var css: String { "hsl(\(hue) \(saturation)% \(lightness)%)" }

        /// The color in sRGB, converted as CSS converts `hsl()`.
        var color: NSColor {
            let s = Double(saturation) / 100, l = Double(lightness) / 100
            func channel(_ n: Double) -> Double {
                let k = (n + Double(hue) / 30).truncatingRemainder(dividingBy: 12)
                return l - s * min(l, 1 - l) * max(-1, min(k - 3, 9 - k, 1))
            }
            return NSColor(srgbRed: channel(0), green: channel(8), blue: channel(4), alpha: 1)
        }
    }

    /// Every role, in the order the CSS lists them.
    public static let roles = ["syntax-variable", "syntax-keyword", "syntax-number", "syntax-bigint", "syntax-string", "syntax-regexp",
                               "syntax-comment", "syntax-attribute", "syntax-meta", "syntax-type", "syntax-link", "syntax-inserted",
                               "syntax-deleted", "syntax-property", "syntax-function", "syntax-operator", "syntax-punctuation"]

    static let table: [String: (light: HSL, dark: HSL)] = [
        "syntax-variable": (light: HSL(0, 0, 15), dark: HSL(0, 0, 85)),
        "syntax-keyword": (light: HSL(309, 85, 35), dark: HSL(299, 71, 80)),
        "syntax-number": (light: HSL(248, 100, 40), dark: HSL(276, 100, 85)),
        "syntax-bigint": (light: HSL(192, 100, 38), dark: HSL(195, 100, 85)),
        "syntax-string": (light: HSL(1, 79, 42), dark: HSL(28, 84, 63)),
        "syntax-regexp": (light: HSL(20, 100, 44), dark: HSL(20, 100, 64)),
        "syntax-comment": (light: HSL(119, 100, 22), dark: HSL(119, 40, 72)),
        "syntax-attribute": (light: HSL(44, 53, 33), dark: HSL(27, 100, 80)),
        "syntax-meta": (light: HSL(0, 0, 75), dark: HSL(0, 0, 60)),
        "syntax-type": (light: HSL(0, 0, 15), dark: HSL(160, 69, 64)),
        "syntax-link": (light: HSL(240, 100, 52), dark: HSL(223, 100, 77)),
        "syntax-inserted": (light: HSL(90, 61, 25), dark: HSL(70, 64, 70)),
        "syntax-deleted": (light: HSL(0, 100, 35), dark: HSL(0, 84, 75)),
        "syntax-property": (light: HSL(195, 100, 28), dark: HSL(195, 70, 72)),
        "syntax-function": (light: HSL(214, 80, 40), dark: HSL(218, 64, 76)),
        "syntax-operator": (light: HSL(0, 0, 38), dark: HSL(0, 0, 72)),
        "syntax-punctuation": (light: HSL(0, 0, 45), dark: HSL(0, 0, 62)),
    ]

    /// Each role's CSS color in `scheme`.
    public static func values(_ scheme: ColorScheme) -> [String: String] {
        table.mapValues { scheme == .dark ? $0.dark.css : $0.light.css }
    }

    /// The AppKit color of `role`, which follows the appearance it draws in.
    public static func color(_ role: String) -> NSColor {
        guard let entry = table[role] else { return .labelColor }
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? entry.dark.color : entry.light.color
        }
    }
}
