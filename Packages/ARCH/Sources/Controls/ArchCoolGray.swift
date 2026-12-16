// Arch's grays lean cool: each neutral gray that Arch draws itself, opaque or translucent, takes a slight blue at the same relative luminance, and a translucent one the opacity that keeps at least the neutral gray's contrast over the window background and the sidebar's grays. The hue and chroma are OKLCH's; one pair holds for every gray, in both appearances. `ArchPrimitiveColor` builds its grays from here (`docs/plan.md`, Controls module).
import AppKit

/// The cool tint of Arch's grays.
public enum ArchCoolGray {
    /// The hue, in degrees of OKLCH: a blue.
    public static let hue = 255.0
    /// The chroma, in OKLCH, that every gray takes, less where sRGB cannot hold it at that luminance.
    public static let chroma = 0.012

    /// The ink that a translucent black or white gray is drawn with: a cool near-black and a cool near-white, as sRGB grays of this value.
    static let darkInk = 0.02
    static let lightInk = 0.96

    /// The cool gray that `neutral`, a gray from a system color or a value, takes in each appearance, at `opacity` of its own opacity.
    public static func color(_ neutral: NSColor, opacity: CGFloat = 1) -> NSColor {
        NSColor(name: nil) { appearance in
            resolved(neutral, opacity: opacity, isDark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        }
    }

    /// `color(_:opacity:)` resolved in one appearance, as an sRGB color.
    public static func resolved(_ neutral: NSColor, opacity: CGFloat = 1, isDark: Bool) -> NSColor {
        let source = srgb(neutral, isDark: isDark)
        let alpha = source.alpha * Double(opacity)
        let key = Key(isDark: isDark, red: source.red, green: source.green, blue: source.blue, alpha: alpha)
        cacheLock.lock()
        if let cached = cache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let gray = gamma(luminance(source.red, source.green, source.blue))
        let result: NSColor
        if alpha >= 0.999 {
            let cool = opaque(gray)
            result = NSColor(srgbRed: cool.red, green: cool.green, blue: cool.blue, alpha: alpha)
        } else {
            // Matched over the window background and over the darker or lighter grays a sidebar's material and wash give, taking the most opacity any of them needs, so that the gray keeps at least the neutral gray's contrast over each.
            let ink = opaque(gray < 0.5 ? darkInk : lightInk)
            let inkAlpha = matchingBases(isDark: isDark).map { base in
                let cool = opaque(base)
                let target = luminance(of: (gray, gray, gray), at: alpha, over: (base, base, base))
                return matchingAlpha(ink: ink, over: cool, luminance: target)
            }.max() ?? alpha
            result = NSColor(srgbRed: ink.red, green: ink.green, blue: ink.blue, alpha: inkAlpha)
        }
        cacheLock.lock()
        cache[key] = result
        cacheLock.unlock()
        return result
    }

    /// The cool gray of an opaque sRGB gray `white`: the same relative luminance with the hue and as much of the chroma as sRGB holds there. Black and white stay as they are.
    static func opaque(_ white: Double) -> (red: Double, green: Double, blue: Double) {
        guard white > 0, white < 1 else { return (white, white, white) }
        let target = linear(white)
        var chroma = Self.chroma
        let angle = hue * .pi / 180
        while chroma > 0.0005 {
            let a = chroma * cos(angle), b = chroma * sin(angle)
            var low = 0.0, high = 1.0
            for _ in 0..<48 {
                let lightness = (low + high) / 2
                let rgb = linearRGB(lightness: lightness, a: a, b: b)
                if 0.2126 * rgb.0 + 0.7152 * rgb.1 + 0.0722 * rgb.2 < target { low = lightness } else { high = lightness }
            }
            let rgb = linearRGB(lightness: (low + high) / 2, a: a, b: b)
            if [rgb.0, rgb.1, rgb.2].allSatisfy({ $0 >= -1e-9 && $0 <= 1 + 1e-9 }) {
                return (gamma(clamp(rgb.0)), gamma(clamp(rgb.1)), gamma(clamp(rgb.2)))
            }
            chroma *= 0.9
        }
        return (white, white, white)
    }

    /// The gray surfaces a translucent gray is matched over: the window background, and the grays a sidebar shows, toward the middle.
    private static func matchingBases(isDark: Bool) -> [Double] {
        let background = srgb(.windowBackgroundColor, isDark: isDark)
        let window = gamma(luminance(background.red, background.green, background.blue))
        return isDark ? [window, 0.2, 0.3] : [window, 0.9, 0.8]
    }

    /// The opacity at which `ink` over `base` reaches `luminance`, as the window blends sRGB values; at most 1.
    private static func matchingAlpha(ink: (red: Double, green: Double, blue: Double), over base: (red: Double, green: Double, blue: Double), luminance target: Double) -> Double {
        let atZero = luminance(of: ink, at: 0, over: base), atOne = luminance(of: ink, at: 1, over: base)
        guard (target - atZero) * (atOne - atZero) > 0 else { return 0 }
        guard abs(target - atZero) < abs(atOne - atZero) else { return 1 }
        var low = 0.0, high = 1.0
        for _ in 0..<40 {
            let alpha = (low + high) / 2
            let value = luminance(of: ink, at: alpha, over: base)
            if (value - atZero) * (atOne - atZero) < (target - atZero) * (atOne - atZero) { low = alpha } else { high = alpha }
        }
        return (low + high) / 2
    }

    private static func luminance(of color: (red: Double, green: Double, blue: Double), at alpha: Double, over base: (red: Double, green: Double, blue: Double)) -> Double {
        luminance(color.red * alpha + base.red * (1 - alpha), color.green * alpha + base.green * (1 - alpha), color.blue * alpha + base.blue * (1 - alpha))
    }

    private static func luminance(_ red: Double, _ green: Double, _ blue: Double) -> Double {
        0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    private static func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
    private static func gamma(_ value: Double) -> Double { value <= 0.0031308 ? 12.92 * value : 1.055 * pow(value, 1 / 2.4) - 0.055 }
    private static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }

    /// OKLab to linear sRGB.
    private static func linearRGB(lightness: Double, a: Double, b: Double) -> (Double, Double, Double) {
        let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
        let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
        let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
        return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
    }

    private static func srgb(_ color: NSColor, isDark: Bool) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        var components = (red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        let resolve = {
            if let color = color.usingColorSpace(.sRGB) {
                components = (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent), Double(color.alphaComponent))
            }
        }
        if let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua) { appearance.performAsCurrentDrawingAppearance(resolve) } else { resolve() }
        return components
    }

    private struct Key: Hashable {
        let isDark: Bool
        let red: Double, green: Double, blue: Double, alpha: Double
    }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [Key: NSColor] = [:]
}
