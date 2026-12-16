// Arch's color roles for native views: every color a SwiftUI or AppKit view draws, named by what it is for (`docs/plan.md`, Controls module). The control fills stay in `ArchControlColors`, which a private window replaces with its palette, and the Space's wash, divider, and private palette in `SpaceTheme`; the roles here hold everything else: surfaces and their edges, status, slots, badges, media, scrims, and the shadow's color. Screens drawn with web content take the same roles as CSS (`ArchColorTokens`), and `ArchColorTests` checks that the AppKit and SwiftUI forms of a role agree. A view names a role here instead of writing a color, an opacity over black or white, or a system color in place.
import AppKit
import SwiftUI

/// Arch's color roles for native views.
public enum ArchColor {
    // MARK: Surfaces and edges

    /// The opaque surface of the page's card and of what floats over the page or the window, such as the find bar, the zoom indicator, a prompt, and a popover: the system's window background (web `surface-card`).
    public static let surface = Color(nsColor: .windowBackgroundColor)
    /// An area of plain or editable text, such as a script in a sheet: the system's text background.
    public static let textSurface = Color(nsColor: .textBackgroundColor)
    /// The edge of a `textSurface` area: the system's separator.
    public static let textSurfaceEdge = Color(nsColor: .separatorColor)
    /// The edge of a surface that floats, such as the find bar, a prompt, a page bar, or a page corner button: the system's separator.
    public static let edge = Color(nsColor: .separatorColor)
    /// The line around the page's card and the panels that share its frame: the primary color at 8%.
    public static let frameEdge = Color.primary.opacity(0.08)
    /// The line between the sidebar's two columns: the primary color at 10%. `SpaceTheme.divider` is another line, opaque, between the page and docked developer tools.
    public static let columnDivider = Color.primary.opacity(0.1)
    /// The edge of a popover list over the composer, such as its mention list: the primary color at 10%.
    public static let popoverEdge = Color.primary.opacity(0.1)
    /// The light line inside a prompt's edge in the dark appearance: white at 6%.
    public static let innerHighlight = Color.white.opacity(0.06)
    /// An empty page area, before a page loads into it: black at 5% in the light appearance and 12% in the dark one.
    public static func emptyPageFill(in scheme: ColorScheme) -> Color {
        Color.black.opacity(scheme == .dark ? 0.12 : 0.05)
    }

    /// A translucent shade over the window's own background, slightly darker than it, such as the agent panel's column: black at 8%.
    public static let shade = Color.black.opacity(0.08)

    // MARK: Text

    /// Text and symbols on the accent color or on a Space's tint, such as a count badge or the armed back swipe's arrow: white.
    public static let onAccent = Color.white
    /// Text over a scrim, such as the notice over a pane shown in another window: white.
    public static let onScrim = Color.white
    /// The outline around the agent's pointer, which fills with the Space's tint: white.
    public static let pointerEdge = Color.white
    /// Text or a fill that recedes further than the secondary color, such as a disabled button's fill or a quote's bar: the system's tertiary label.
    public static let tertiaryLabel = Color(nsColor: .tertiaryLabelColor)

    // MARK: Status

    /// A failure, a destructive action, and an invalid value: the system's red (web `status-error`).
    public static let error = Color(nsColor: .systemRed)
    /// Something that needs a look but did not fail, such as a step that did not go through or a sensitive request: the system's orange.
    public static let warning = Color(nsColor: .systemOrange)
    /// Something that works, such as a connected program: the system's green.
    public static let success = Color(nsColor: .systemGreen)
    /// A yellow caution mark, as macOS draws it: the warning triangle's tile and Low Power Mode's battery symbol; the system's yellow.
    public static let caution = Color(nsColor: .systemYellow)
    /// A prompt about the camera, in the color macOS marks the camera in use with: the system's green.
    public static let cameraInUse = Color(nsColor: .systemGreen)
    /// A prompt about the microphone, in the color macOS marks the microphone in use with: the system's orange.
    public static let microphoneInUse = Color(nsColor: .systemOrange)
    /// A prompt about recording the screen, in the color macOS marks screen recording with: the system's purple.
    public static let screenCaptureInUse = Color(nsColor: .systemPurple)
    /// A prompt to use a nearby phone or tablet: the system's green.
    public static let nearbyDevice = Color(nsColor: .systemGreen)

    // MARK: Accent

    /// The accent color while a prominent button is pressed: the accent at 80%.
    public static let accentPressed = Color.accentColor.opacity(0.8)
    /// The edge of a drop target that takes what is dragged over it: the accent at 70%.
    public static let dropTargetEdge = Color.accentColor.opacity(0.7)
    /// A line that a change touched, in a script's preview: the accent at 18%.
    public static let changedLineFill = Color.accentColor.opacity(0.18)
    /// The row the keys select in the command palette and the tab switcher, whose fill shows on their material where the row selection fill would not: the accent at 16%, and 24% under the pointer.
    public static func keyboardRowFill(isHovering: Bool) -> Color {
        Color.accentColor.opacity(isHovering ? 0.24 : 0.16)
    }

    /// A badge that marks something new: the accent at 20%.
    public static let newBadgeFill = Color.accentColor.opacity(0.2)

    // MARK: Badges, slots, and tracks

    /// A small badge's fill, such as a tab's shortcut number or a Persona's name in a prompt: the primary color at 8%.
    public static let badgeFill = Color.primary.opacity(0.08)
    /// A count badge's fill on a web extension's button: the primary color at 10%.
    public static let countBadgeFill = Color.primary.opacity(0.1)
    /// The place a dragged tab or favorite would land, and an empty cell in the favorites' grid: the primary color at 6%.
    public static let slotFill = Color.primary.opacity(0.06)
    /// The dashed edge of an empty drop area: the secondary color at 45% while it takes a drop and 20% at rest.
    public static func slotEdge(isTarget: Bool) -> Color {
        Color.secondary.opacity(isTarget ? 0.45 : 0.2)
    }

    /// The track of a progress bar: the primary color at 18%.
    public static let trackFill = Color.primary.opacity(0.18)
    /// The dash's tint over its material, which keeps it in view on a white page: the primary color at 16%.
    public static let dashTint = Color.primary.opacity(0.16)
    /// A Space's symbol in the bottom bar while it is not current: the primary color at 35%.
    public static let idleSymbol = Color.primary.opacity(0.35)
    /// The bar beside a quote of the page's text: the secondary color at 40%.
    public static let quoteBar = Color.secondary.opacity(0.4)
    /// A placeholder shape in a preview drawing, such as Settings' tab layout picture: the secondary color at 20%.
    public static let placeholderFill = Color.secondary.opacity(0.2)
    /// The dot of a step in a row of step dots: the primary color at 70% for the current step and 20% for the others.
    public static func stepDot(isCurrent: Bool) -> Color {
        Color.primary.opacity(isCurrent ? 0.7 : 0.2)
    }


    // MARK: Media

    /// Ink drawn solid over the sidebar's material, such as the title of what plays and a peek's loading track: white at 80% in the dark appearance and a near-black at 90% in the light one.
    public static func ink(in scheme: ColorScheme) -> Color {
        Color(nsColor: nsInk(isDark: scheme == .dark))
    }

    /// `ink(in:)` for AppKit views.
    public static func nsInk(isDark: Bool) -> NSColor {
        isDark ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.8) : NSColor(displayP3Red: 14.0 / 255, green: 15.0 / 255, blue: 16.0 / 255, alpha: 0.9)
    }

    /// The media card's controls: white at 66% in the dark appearance and black at 50% in the light one.
    public static func mediaControl(in scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.66) : Color.black.opacity(0.5)
    }

    /// The media card's base under the Space's tint: black in the dark appearance and white in the light one.
    public static func mediaCard(in scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black : Color.white
    }

    /// The media card's edge: white at 10% in the dark appearance and none in the light one.
    public static func mediaCardEdge(in scheme: ColorScheme) -> Color {
        Color.white.opacity(scheme == .dark ? 0.1 : 0)
    }

    // MARK: Scrims and shadows

    /// The black that dims what lies under a scrim, at the scrim's opacity.
    public static func scrim(_ opacity: Double) -> Color {
        Color.black.opacity(opacity)
    }

    /// `scrim(_:)` for AppKit views.
    public static func nsScrim(_ opacity: CGFloat) -> NSColor {
        NSColor.black.withAlphaComponent(opacity)
    }

    /// The color of every shadow, at the shadow's opacity (`ArchShadow`).
    public static func shadow(_ opacity: Double) -> Color {
        Color.black.opacity(opacity)
    }

    /// `shadow(_:)` for AppKit views and layers, which set the opacity themselves.
    public static let nsShadow = NSColor.black

    /// `onScrim` for AppKit views, such as the capture region's border and hint.
    public static let nsOnScrim = NSColor.white

    // MARK: AppKit

    /// `onAccent` for AppKit views.
    public static let nsOnAccent = NSColor.white

    /// `accentPressed` for AppKit views.
    public static var nsAccentPressed: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.8) }

    /// The selection of text that shows its own highlight, such as a message's selected text, at half the system's selection color, inactive while its window is not key.
    public static func nsTextSelection(isActive: Bool) -> NSColor {
        (isActive ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor).withAlphaComponent(0.5)
    }

    /// An inline code span's fill in rendered text, which keeps the standard box fill in every window (`ArchControlColors.standardBoxFill`).
    public static let codeSpanFill = ArchControlColors.standardBoxFill
}

public extension ArchShadow {
    /// What floats over the page, such as the find bar, the zoom indicator, the page questions, the back swipe's arrow, and a raised page preview: black at 20%, 12 points wide, 4 points down.
    static let floating = ArchShadow(opacity: 0.2, radius: 12, y: 4)
    /// A list that floats over the composer, such as the agent panel's mention list: black at 15%, 12 points wide, 4 points down, a little lighter than `floating`.
    static let popoverList = ArchShadow(opacity: 0.15, radius: 12, y: 4)
    /// A dragged tab, folder, or favorite lifted off the sidebar: black at 18%, 5 points wide, 2 points down.
    static let lifted = ArchShadow(opacity: 0.18, radius: 5, y: 2)
    /// The selected tab row or favorite in the light appearance: black at 8%, 1.5 points wide, half a point down.
    static let selectedRow = ArchShadow(opacity: 0.08, radius: 1.5, y: 0.5)
    /// The thin shadow along a surface's lower edge under its larger shadow, as a prompt's and a page bar's: black at 6%, half a point wide, half a point down.
    static let contact = ArchShadow(opacity: 0.06, radius: 0.5, y: 0.5)

    /// This shadow while `isShown`, else the same shadow at no opacity, so that it fades rather than shrinks as it comes and goes.
    func shown(_ isShown: Bool) -> ArchShadow {
        ArchShadow(opacity: isShown ? opacity : 0, radius: radius, y: y)
    }
}
