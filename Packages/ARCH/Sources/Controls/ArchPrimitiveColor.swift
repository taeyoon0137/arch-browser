// Arch's primitive colors: the raw values that the color roles in `ArchColor` and `ArchControlColors` draw with, named by the value itself, such as black at 4% (`black4`), rather than by what it is for. A role takes its value from here; a view names a role, not a primitive (`docs/plan.md`, Controls module). Percentages are opacity, so the resulting color depends on what lies underneath, and `primary`, `secondary`, the accent, and the system colors resolve in the appearance they draw in.
import AppKit
import SwiftUI

/// Arch's primitive colors, named by their value.
public enum ArchPrimitiveColor {
    // MARK: Black and white

    public static let black = Color.black
    public static let white = Color.white

    /// Black at `opacity`, for a role whose opacity its caller sets, such as a scrim or a shadow.
    public static func black(_ opacity: Double) -> Color {
        Color.black.opacity(opacity)
    }

    public static let black4 = Color.black.opacity(0.04)
    public static let black5 = Color.black.opacity(0.05)
    public static let black8 = Color.black.opacity(0.08)
    public static let black12 = Color.black.opacity(0.12)
    public static let black45 = Color.black.opacity(0.45)
    public static let black50 = Color.black.opacity(0.5)

    /// White at no opacity, which draws nothing.
    public static let white0 = Color.white.opacity(0)
    public static let white5 = Color.white.opacity(0.05)
    public static let white6 = Color.white.opacity(0.06)
    public static let white7 = Color.white.opacity(0.07)
    public static let white10 = Color.white.opacity(0.1)
    public static let white13 = Color.white.opacity(0.13)
    public static let white66 = Color.white.opacity(0.66)
    public static let white80 = Color.white.opacity(0.8)
    /// White at 7.7%.
    public static let white7_7 = Color.white.opacity(0.077)
    /// A near-black, white at 11%, at 30%.
    public static let gray11Opacity30 = Color(white: 0.11).opacity(0.3)

    // MARK: Label colors

    /// The system's label color.
    public static let primary = Color.primary
    /// The system's secondary label color.
    public static let secondary = Color.secondary
    public static let primary6 = Color.primary.opacity(0.06)
    public static let primary7 = Color.primary.opacity(0.07)
    public static let primary8 = Color.primary.opacity(0.08)
    public static let primary10 = Color.primary.opacity(0.1)
    public static let primary16 = Color.primary.opacity(0.16)
    public static let primary18 = Color.primary.opacity(0.18)
    public static let primary20 = Color.primary.opacity(0.2)
    public static let primary35 = Color.primary.opacity(0.35)
    public static let primary50 = Color.primary.opacity(0.5)
    public static let primary70 = Color.primary.opacity(0.7)

    public static let secondary20 = Color.secondary.opacity(0.2)
    public static let secondary40 = Color.secondary.opacity(0.4)
    public static let secondary45 = Color.secondary.opacity(0.45)

    // MARK: Accent

    public static let accent = Color.accentColor
    public static let accent15 = Color.accentColor.opacity(0.15)
    public static let accent16 = Color.accentColor.opacity(0.16)
    public static let accent18 = Color.accentColor.opacity(0.18)
    public static let accent20 = Color.accentColor.opacity(0.2)
    public static let accent24 = Color.accentColor.opacity(0.24)
    public static let accent70 = Color.accentColor.opacity(0.7)
    public static let accent80 = Color.accentColor.opacity(0.8)

    // MARK: System colors

    public static let windowBackground = Color(nsColor: .windowBackgroundColor)
    public static let textBackground = Color(nsColor: .textBackgroundColor)
    public static let separator = Color(nsColor: .separatorColor)
    public static let tertiaryLabel = Color(nsColor: .tertiaryLabelColor)
    public static let quaternarySystemFill = Color(nsColor: .quaternarySystemFill)
    public static let keyboardFocusIndicator = Color(nsColor: .keyboardFocusIndicatorColor)
    public static let systemRed = Color(nsColor: .systemRed)
    public static let systemOrange = Color(nsColor: .systemOrange)
    public static let systemOrange30 = Color(nsColor: .systemOrange).opacity(0.3)
    public static let systemOrange60 = Color(nsColor: .systemOrange).opacity(0.6)
    public static let systemGreen = Color(nsColor: .systemGreen)
    public static let systemYellow = Color(nsColor: .systemYellow)
    public static let systemPurple = Color(nsColor: .systemPurple)

    // MARK: AppKit

    public static let nsBlack = NSColor.black
    public static let nsWhite = NSColor.white

    /// Black at `opacity` for AppKit views, as `black(_:)`.
    public static func nsBlack(_ opacity: CGFloat) -> NSColor {
        NSColor.black.withAlphaComponent(opacity)
    }

    /// `primary` for AppKit views.
    public static let nsLabel = NSColor.labelColor
    /// `secondary` for AppKit views.
    public static let nsSecondaryLabel = NSColor.secondaryLabelColor
    /// `textBackground` for AppKit views.
    public static let nsTextBackground = NSColor.textBackgroundColor
    /// `quaternarySystemFill` for AppKit views.
    public static let nsQuaternarySystemFill = NSColor.quaternarySystemFill
    public static let nsBlack5 = NSColor.black.withAlphaComponent(0.05)
    public static let nsWhite7 = NSColor.white.withAlphaComponent(0.07)
    public static let nsWhite15 = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.15)
    public static let nsWhite30 = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.3)
    public static let nsWhite50 = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.5)
    /// White at 80% in sRGB.
    public static let nsWhite80 = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.8)
    /// A near-black at 90%: Display P3 (14, 15, 16) out of 255.
    public static let nsNearBlack90 = NSColor(displayP3Red: 14.0 / 255, green: 15.0 / 255, blue: 16.0 / 255, alpha: 0.9)
    /// A blue-tinged near-black: Display P3 (0.054, 0.060, 0.075).
    public static let nsBlueBlack = NSColor(displayP3Red: 0.054, green: 0.060, blue: 0.075, alpha: 1)
    /// A blue-tinged white, Display P3 (0.98, 0.984, 1), at 15%.
    public static let nsBlueWhite15 = NSColor(displayP3Red: 0.98, green: 0.984, blue: 1, alpha: 0.15)
    /// The same blue-tinged white at 20%.
    public static let nsBlueWhite20 = NSColor(displayP3Red: 0.98, green: 0.984, blue: 1, alpha: 0.2)
    /// The system accent.
    public static var nsAccent: NSColor { .controlAccentColor }
    /// The system accent at 80%.
    public static var nsAccent80: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.8) }
    public static var nsKeyboardFocusIndicator: NSColor { .keyboardFocusIndicatorColor }
    /// The system's text selection color at 50%, or its inactive form.
    public static func nsSelectedTextBackground50(isActive: Bool) -> NSColor {
        (isActive ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor).withAlphaComponent(0.5)
    }

    /// The label color in `appearance` at `opacity` of its own opacity, as SwiftUI's `.primary.opacity(_:)` draws it.
    public static func nsPrimary(_ opacity: CGFloat, for appearance: NSAppearance) -> NSColor {
        var color = NSColor.labelColor
        appearance.performAsCurrentDrawingAppearance {
            let label = NSColor.labelColor.usingColorSpace(.sRGB) ?? NSColor.labelColor
            color = label.withAlphaComponent(label.alphaComponent * opacity)
        }
        return color
    }
}
