// A foreground color for text or a glyph drawn on a colored fill, such as a number on a circle of the space's tint: the fill's own hue and saturation, with only its brightness moved as far as it takes to stand out, so the mark keeps the fill's color rather than turning plain black or white.
import Foundation

/// Picks a foreground color that reaches `minimumContrast` against a fill.
///
/// It keeps the fill's hue and saturation and moves its HSB brightness, darker on a bright fill and lighter on a dark one, by bisection to the first brightness that reaches the contrast, then checks the color as its channels round to 8 bits, moving on in small steps where rounding fell short. When even the end of that direction falls short, it takes black or white, whichever has the higher WCAG contrast with the fill. HSB to RGB is linear in brightness, so contrast grows steadily away from the fill and the bisection is exact.
enum ContrastForeground {
    /// The contrast the foreground reaches against the fill: WCAG AA's 4.5 for text with 0.5 to spare, which covers a fill drawn partly see-through over something lighter or darker than its own color.
    static let minimumContrast = 5.0
    /// How far a step moves the brightness when the rounded color falls just short.
    static let roundingStep = 0.05

    /// The foreground for `fill`, whose alpha it ignores.
    static func color(on fill: SRGBColor) -> SRGBColor {
        let basis = rounded(fill)
        let (hue, saturation, brightness) = hsb(of: basis)
        func color(at value: Double) -> SRGBColor { rounded(rgb(hue: hue, saturation: saturation, brightness: value)) }
        func contrast(at value: Double) -> Double { color(at: value).contrast(with: basis) }
        let fallback = SRGBColor.black.contrast(with: basis) >= SRGBColor.white.contrast(with: basis) ? SRGBColor.black : SRGBColor.white

        // A dark fill (brightness under half) takes a lighter mark, a bright one a darker mark.
        let isIncreasing = brightness < 50
        let boundary = isIncreasing ? 100.0 : 0
        guard contrast(at: boundary) >= minimumContrast else { return fallback }

        // The fill itself has contrast 1 and the boundary reaches the target: narrow the boundary toward the fill to the least move.
        var unmet = brightness
        var met = boundary
        for _ in 0..<60 {
            let middle = (unmet + met) / 2
            if contrast(at: middle) >= minimumContrast { met = middle } else { unmet = middle }
        }

        // Rounding the channels can leave the color just short of the target the unrounded one met.
        var corrected = met
        var candidate = color(at: corrected)
        var steps = 0
        while candidate.contrast(with: basis) < minimumContrast, corrected != boundary, steps < Int((100 / roundingStep).rounded(.up)) {
            corrected = isIncreasing ? min(boundary, corrected + roundingStep) : max(boundary, corrected - roundingStep)
            candidate = color(at: corrected)
            steps += 1
        }
        return candidate.contrast(with: basis) >= minimumContrast ? candidate : fallback
    }

    /// Hue from 0 to 360, saturation from 0 to 1, and brightness from 0 to 100.
    static func hsb(of color: SRGBColor) -> (hue: Double, saturation: Double, brightness: Double) {
        let maximum = max(color.red, color.green, color.blue)
        let minimum = min(color.red, color.green, color.blue)
        let delta = maximum - minimum
        var hue = 0.0
        if delta != 0 {
            if maximum == color.red {
                hue = 60 * ((color.green - color.blue) / delta).truncatingRemainder(dividingBy: 6)
            } else if maximum == color.green {
                hue = 60 * ((color.blue - color.red) / delta + 2)
            } else {
                hue = 60 * ((color.red - color.green) / delta + 4)
            }
        }
        if hue < 0 { hue += 360 }
        return (hue, maximum == 0 ? 0 : delta / maximum, maximum * 100)
    }

    static func rgb(hue: Double, saturation: Double, brightness: Double) -> SRGBColor {
        let value = brightness / 100
        let chroma = value * saturation
        let secondary = chroma * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
        let match = value - chroma
        let (red, green, blue): (Double, Double, Double) = switch hue {
        case ..<60: (chroma, secondary, 0)
        case ..<120: (secondary, chroma, 0)
        case ..<180: (0, chroma, secondary)
        case ..<240: (0, secondary, chroma)
        case ..<300: (secondary, 0, chroma)
        default: (chroma, 0, secondary)
        }
        return SRGBColor(red: red + match, green: green + match, blue: blue + match)
    }

    /// The color with each channel at the nearest of the 256 levels the screen draws, so its contrast is measured as it shows.
    static func rounded(_ color: SRGBColor) -> SRGBColor {
        func level(_ channel: Double) -> Double { (min(1, max(0, channel)) * 255).rounded() / 255 }
        return SRGBColor(red: level(color.red), green: level(color.green), blue: level(color.blue))
    }
}
