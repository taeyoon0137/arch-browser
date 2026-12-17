// Arch's primitive colors: the raw values that the color roles in `ArchColor` and `ArchControlColors` draw with, named by the value itself, such as black at 4% (`black4`), rather than by what it is for. A role takes its value from here; a view names a role, not a primitive (`docs/plan.md`, Controls module). Percentages are opacity, so the resulting color depends on what lies underneath, and `primary`, `secondary`, the accent, and the system colors resolve in the appearance they draw in. The grays, translucent black and white, the label colors, and the system's gray surfaces, fills, and lines, are cool (`ArchCoolGray`): black and white themselves, the scrims, the shadows, and the accent and status colors are not.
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

    public static let black4 = cool(.black, 0.04)
    public static let black5 = cool(.black, 0.05)
    public static let black8 = cool(.black, 0.08)
    public static let black12 = cool(.black, 0.12)
    public static let black45 = cool(.black, 0.45)
    public static let black50 = cool(.black, 0.5)

    /// White at no opacity, which draws nothing.
    public static let white0 = Color.white.opacity(0)
    public static let white5 = cool(.white, 0.05)
    public static let white6 = cool(.white, 0.06)
    public static let white7 = cool(.white, 0.07)
    public static let white10 = cool(.white, 0.1)
    public static let white13 = cool(.white, 0.13)
    public static let white66 = cool(.white, 0.66)
    public static let white80 = Color.white.opacity(0.8)
    /// White at 7.7%.
    public static let white7_7 = cool(.white, 0.077)
    /// A near-black, white at 11%, at 30%.
    public static let gray11Opacity30 = cool(NSColor(white: 0.11, alpha: 1), 0.3)

    // MARK: Label colors

    /// The system's label color.
    public static let primary = cool(.labelColor)
    /// The system's secondary label color.
    public static let secondary = cool(.secondaryLabelColor)
    public static let primary6 = cool(.labelColor, 0.06)
    public static let primary7 = cool(.labelColor, 0.07)
    public static let primary8 = cool(.labelColor, 0.08)
    public static let primary10 = cool(.labelColor, 0.1)
    public static let primary16 = cool(.labelColor, 0.16)
    public static let primary18 = cool(.labelColor, 0.18)
    public static let primary20 = cool(.labelColor, 0.2)
    public static let primary35 = cool(.labelColor, 0.35)
    public static let primary50 = cool(.labelColor, 0.5)
    public static let primary70 = cool(.labelColor, 0.7)

    public static let secondary20 = cool(.secondaryLabelColor, 0.2)
    public static let secondary40 = cool(.secondaryLabelColor, 0.4)
    public static let secondary45 = cool(.secondaryLabelColor, 0.45)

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

    public static let windowBackground = cool(.windowBackgroundColor)
    public static let textBackground = cool(.textBackgroundColor)
    public static let separator = cool(.separatorColor)
    public static let tertiaryLabel = cool(.tertiaryLabelColor)
    public static let quaternarySystemFill = cool(.quaternarySystemFill)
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
    public static let nsLabel = ArchCoolGray.color(.labelColor)
    /// `secondary` for AppKit views.
    public static let nsSecondaryLabel = ArchCoolGray.color(.secondaryLabelColor)
    /// `textBackground` for AppKit views.
    public static let nsTextBackground = ArchCoolGray.color(.textBackgroundColor)
    /// `windowBackground` for AppKit views.
    public static let nsWindowBackground = ArchCoolGray.color(.windowBackgroundColor)
    /// `quaternarySystemFill` for AppKit views.
    public static let nsQuaternarySystemFill = ArchCoolGray.color(.quaternarySystemFill)
    public static let nsBlack5 = ArchCoolGray.color(.black, opacity: 0.05)
    public static let nsWhite7 = ArchCoolGray.color(.white, opacity: 0.07)
    public static let nsWhite15 = ArchCoolGray.color(.white, opacity: 0.15)
    public static let nsWhite30 = ArchCoolGray.color(.white, opacity: 0.3)
    public static let nsWhite50 = ArchCoolGray.color(.white, opacity: 0.5)
    /// White at 80%.
    public static let nsWhite80 = ArchCoolGray.color(.white, opacity: 0.8)
    /// A near-black, Display P3 (14, 15, 16) out of 255, at 90%.
    public static let nsNearBlack90 = ArchCoolGray.color(NSColor(displayP3Red: 14.0 / 255, green: 15.0 / 255, blue: 16.0 / 255, alpha: 1), opacity: 0.9)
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
    /// The system's text selection color, or its inactive form.
    public static func nsSelectedTextBackground(isActive: Bool) -> NSColor {
        isActive ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor
    }
    /// `nsSelectedTextBackground` at 50%.
    public static func nsSelectedTextBackground50(isActive: Bool) -> NSColor {
        nsSelectedTextBackground(isActive: isActive).withAlphaComponent(0.5)
    }

    /// The label color in `appearance` at `opacity` of its own opacity, as `primary` at that opacity draws it.
    public static func nsPrimary(_ opacity: CGFloat, for appearance: NSAppearance) -> NSColor {
        ArchCoolGray.resolved(.labelColor, opacity: opacity, isDark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }

    /// The cool form of `neutral` at `opacity`, as SwiftUI draws it in each appearance.
    private static func cool(_ neutral: NSColor, _ opacity: CGFloat = 1) -> Color {
        Color(nsColor: ArchCoolGray.color(neutral, opacity: opacity))
    }
}
