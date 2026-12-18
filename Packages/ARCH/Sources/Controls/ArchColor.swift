// Arch's color roles for native views: every color a SwiftUI or AppKit view draws, named by what it is for (`docs/plan.md`, Controls module). The control fills stay in `ArchControlColors`, which a private window replaces with its palette, and the Space's wash, divider, and private palette in `SpaceTheme`; the roles here hold everything else: surfaces and their edges, status, slots, badges, media, scrims, and the shadow's color. Screens drawn with web content take the same roles as CSS (`ArchColorTokens`), and the AppKit and SwiftUI forms of a role must agree. A view names a role here instead of writing a color, an opacity over black or white, or a system color in place. The roles take their values from the primitive colors in `ArchPrimitiveColor`.
import AppKit
import SwiftUI

/// Arch's color roles for native views.
public enum ArchColor {
    // MARK: Surfaces and edges

    /// The opaque surface of the page's card and of what floats over the page or the window, such as the find bar, the zoom indicator, a prompt, and a popover: the system's window background (web `surface-card`).
    public static let surface = ArchPrimitiveColor.windowBackground
    /// An area of plain or editable text, such as a script in a sheet: the system's text background.
    public static let textSurface = ArchPrimitiveColor.textBackground
    /// The edge of a `textSurface` area: the system's separator.
    public static let textSurfaceEdge = ArchPrimitiveColor.separator
    /// The edge of a surface that floats, such as the find bar, a prompt, a page bar, a page corner button, or the composer's mention list: the system's separator.
    public static let edge = ArchPrimitiveColor.separator
    /// The line around the page's card and the panels that share its frame: the primary color at 8%.
    public static let frameEdge = ArchPrimitiveColor.primary8
    /// The line between the sidebar's two columns: the primary color at 10%. `SpaceTheme.divider` is another line, opaque, between the page and docked developer tools.
    public static let columnDivider = ArchPrimitiveColor.primary10
    /// The line between two parts of a view (`ArchDivider`) and between a Settings form's rows: the primary color at 10%, lighter than the system's separator.
    public static let divider = ArchPrimitiveColor.primary10
    /// The light line inside a prompt's edge in the dark appearance: white at 6%.
    public static let innerHighlight = ArchPrimitiveColor.white6
    /// An empty page area, before a page loads into it: black at 5% in the light appearance and 8% in the dark one, as the agent panel's column (`shade(in:)`).
    public static func emptyPageFill(in scheme: ColorScheme) -> Color {
        scheme == .dark ? ArchPrimitiveColor.black8 : ArchPrimitiveColor.black5
    }

    /// A translucent shade over the window's own background, slightly darker than it, such as the agent panel's column: black at 5% in the light appearance and 8% in the dark one, as an empty page area (`emptyPageFill(in:)`).
    public static func shade(in scheme: ColorScheme) -> Color {
        scheme == .dark ? ArchPrimitiveColor.black8 : ArchPrimitiveColor.black5
    }

    /// The place that a moved element left, held empty while it is away, such as the address bar's place while the bar has moved toward the palette it opened and a dragged tab's, folder's, or favorite's place in the sidebar, or the gap the favorites' grid opens where it would land: black at 4% in the light appearance, as a row's hover fill, 8% in the dark one, and 45% in a private window, whose near-black sidebar only that much darkens visibly.
    public static func placeholderFill(in scheme: ColorScheme, isPrivate: Bool) -> Color {
        isPrivate ? ArchPrimitiveColor.black45 : scheme == .dark ? ArchPrimitiveColor.black8 : ArchPrimitiveColor.black4
    }

    // MARK: Internal pages

    /// Arch Changes' symbol, beside its title and where its address shows (the address pill, the small window, and the palette), which marks the release notes as a page of their own, apart from the accent that actions take: the system's orange.
    public static let releaseNotesSymbol = ArchPrimitiveColor.systemOrange
    /// Flags' symbol, beside its title and where its address shows, which marks the page of switches for undocumented parts of macOS and the engines, apart from the accent that actions take: the system's green.
    public static let flagsSymbol = ArchPrimitiveColor.systemGreen

    // MARK: Text

    /// Text and symbols that a view colors itself rather than through the foreground style, such as a symbol that brightens under the pointer: the primary label color.
    public static let label = ArchPrimitiveColor.primary
    /// The secondary form of `label`, such as a step's quiet result or an idle line: the secondary label color.
    public static let secondaryLabel = ArchPrimitiveColor.secondary
    /// `label` for AppKit text.
    public static let nsLabel = ArchPrimitiveColor.nsLabel
    /// `secondaryLabel` for AppKit text.
    public static let nsSecondaryLabel = ArchPrimitiveColor.nsSecondaryLabel
    /// Text and symbols on the accent color or on a Space's tint, such as a count badge or the armed back swipe's arrow: white.
    public static let onAccent = ArchPrimitiveColor.white
    /// Text over a scrim, such as the notice over a pane shown in another window: white.
    public static let onScrim = ArchPrimitiveColor.white
    /// The outline around the agent's pointer, which fills with the Space's tint: white.
    public static let pointerEdge = ArchPrimitiveColor.white
    /// Text or a fill that recedes further than the secondary color, such as a disabled button's fill: the system's tertiary label.
    public static let tertiaryLabel = ArchPrimitiveColor.tertiaryLabel

    // MARK: Status

    /// A failure, a destructive action, and an invalid value: the system's red (web `status-error`).
    public static let error = ArchPrimitiveColor.systemRed
    /// Something that needs a look but did not fail, such as a step that did not go through or a sensitive request: the system's orange.
    public static let warning = ArchPrimitiveColor.systemOrange
    /// Something that works, such as a connected program: the system's green.
    public static let success = ArchPrimitiveColor.systemGreen
    /// A yellow caution mark, as macOS draws it: the warning triangle's tile and Low Power Mode's battery symbol; the system's yellow.
    public static let caution = ArchPrimitiveColor.systemYellow
    /// A prompt about the camera, in the color macOS marks the camera in use with: the system's green.
    public static let cameraInUse = ArchPrimitiveColor.systemGreen
    /// A prompt about the microphone, in the color macOS marks the microphone in use with: the system's orange.
    public static let microphoneInUse = ArchPrimitiveColor.systemOrange
    /// A prompt about recording the screen, in the color macOS marks screen recording with: the system's purple.
    public static let screenCaptureInUse = ArchPrimitiveColor.systemPurple
    /// The outline of a sensitive approval card: the warning color at 60%.
    public static let sensitiveEdge = ArchPrimitiveColor.systemOrange60
    /// The parts of an address that no page or the user showed, marked in a card's exact text: the warning color at 30%.
    public static let unseenTextFill = ArchPrimitiveColor.systemOrange30
    /// A prompt to use a nearby phone or tablet: the system's green.
    public static let nearbyDevice = ArchPrimitiveColor.systemGreen

    // MARK: Accent

    /// What acts or is on: a prominent button's fill and an accent button's text, a checked box, a prompt's accent tile, and AirPlay while it plays: the accent.
    public static let accent = ArchPrimitiveColor.accent
    /// A mark of something that waits for the user or that they have not seen yet: a tab's unread dot, a session's or an agent's waiting dot, a tab's prompt mark, and the count of unseen downloads: the accent.
    public static let attention = ArchPrimitiveColor.accent
    /// The filled part of a progress bar, and its sliding segment while the total is unknown: the accent.
    public static let progressFill = ArchPrimitiveColor.accent
    /// The outline that marks a setting a search result points at, for a moment: the accent.
    public static let searchMatchOutline = ArchPrimitiveColor.accent
    /// The accent color while a prominent button is pressed: the accent at 80%.
    public static let accentPressed = ArchPrimitiveColor.accent80
    /// The edge of a drop target that takes what is dragged over it, such as the agent's composer, the pinned tabs' header, a half of the page for a split, or the sidebar for an address, and a folder's symbol while a tab is dragged into it: the accent at 70%.
    public static let dropTargetEdge = ArchPrimitiveColor.accent70
    /// The fill of a drop target that takes what is dragged over it, such as a half of the page for a split, the sidebar for an address, or a folder for a tab: the accent at 15%.
    public static let dropTargetFill = ArchPrimitiveColor.accent15
    /// A line that a change touched, in a script's preview: the accent at 18%.
    public static let changedLineFill = ArchPrimitiveColor.accent18
    /// The row the keys select in the command palette and the tab switcher, whose fill shows on their material where the row selection fill would not: the accent at 16%, and 24% under the pointer.
    public static func keyboardRowFill(isHovering: Bool) -> Color {
        isHovering ? ArchPrimitiveColor.accent24 : ArchPrimitiveColor.accent16
    }

    /// A line above the agent's transcript that holds a lasting state, such as the user's control of a session or its watches: the primary color at 7%.
    public static let stripFill = ArchPrimitiveColor.primary7
    /// The box around a step's result text in the agent panel: the primary color at 6%.
    public static let resultFill = ArchPrimitiveColor.primary6

    /// A badge that marks something new, such as New or Recommended: the accent at 20%.
    public static let newBadgeFill = ArchPrimitiveColor.accent20

    // MARK: Badges, slots, and tracks

    /// A count badge's fill on a web extension's button: the primary color at 10%.
    public static let countBadgeFill = ArchPrimitiveColor.primary10
    /// The badge over a web extension's icon on its tile in the site settings popover, whose text takes `onAccent`: the system's red.
    public static let extensionTileBadgeFill = ArchPrimitiveColor.systemRed
    /// The dashed edge of an empty drop area: the secondary color at 45% while it takes a drop and 20% at rest.
    public static func slotEdge(isTarget: Bool) -> Color {
        isTarget ? ArchPrimitiveColor.secondary45 : ArchPrimitiveColor.secondary20
    }

    /// The track of a progress bar: the primary color at 18%.
    public static let trackFill = ArchPrimitiveColor.primary18
    /// The dash's tint over its material, which keeps it in view on a white page: the primary color at 16%.
    public static let dashTint = ArchPrimitiveColor.primary16
    /// A Space's symbol in the bottom bar while it is not current: the primary color at 35%.
    public static let idleSymbol = ArchPrimitiveColor.primary35
    /// The bar beside a quote, of the page's text or in an answer: the secondary color at 40%.
    public static let quoteBar = ArchPrimitiveColor.secondary40
    /// The dot of a step in a row of step dots: the primary color at 70% for the current step and 20% for the others.
    public static func stepDot(isCurrent: Bool) -> Color {
        isCurrent ? ArchPrimitiveColor.primary70 : ArchPrimitiveColor.primary20
    }


    // MARK: Media

    /// Ink drawn solid over the sidebar's material, such as the title of what plays and a peek's loading track: white at 80% in the dark appearance and a near-black at 90% in the light one.
    public static func ink(in scheme: ColorScheme) -> Color {
        Color(nsColor: nsInk(isDark: scheme == .dark))
    }

    /// `ink(in:)` for AppKit views.
    public static func nsInk(isDark: Bool) -> NSColor {
        isDark ? ArchPrimitiveColor.nsWhite80 : ArchPrimitiveColor.nsNearBlack90
    }

    /// The media card's controls: white at 66% in the dark appearance and black at 50% in the light one.
    public static func mediaControl(in scheme: ColorScheme) -> Color {
        scheme == .dark ? ArchPrimitiveColor.white66 : ArchPrimitiveColor.black50
    }

    /// The media card's base under the Space's tint: black in the dark appearance and white in the light one.
    public static func mediaCard(in scheme: ColorScheme) -> Color {
        scheme == .dark ? ArchPrimitiveColor.black : ArchPrimitiveColor.white
    }

    /// The media card's edge: white at 10% in the dark appearance and none in the light one.
    public static func mediaCardEdge(in scheme: ColorScheme) -> Color {
        scheme == .dark ? ArchPrimitiveColor.white10 : ArchPrimitiveColor.white0
    }

    // MARK: Scrims and shadows

    /// The black that dims what lies under a scrim, at the scrim's opacity.
    public static func scrim(_ opacity: Double) -> Color {
        ArchPrimitiveColor.black(opacity)
    }

    /// `scrim(_:)` for AppKit views.
    public static func nsScrim(_ opacity: CGFloat) -> NSColor {
        ArchPrimitiveColor.nsBlack(opacity)
    }

    /// The color of every shadow, at the shadow's opacity (`ArchShadow`).
    public static func shadow(_ opacity: Double) -> Color {
        ArchPrimitiveColor.black(opacity)
    }

    /// `shadow(_:)` for AppKit views and layers, which set the opacity themselves.
    public static let nsShadow = ArchPrimitiveColor.nsBlack

    /// `onScrim` for AppKit views, such as the capture region's border and hint.
    public static let nsOnScrim = ArchPrimitiveColor.nsWhite

    // MARK: AppKit

    /// `onAccent` for AppKit views.
    public static let nsOnAccent = ArchPrimitiveColor.nsWhite

    /// `accent` for AppKit views.
    public static var nsAccent: NSColor { ArchPrimitiveColor.nsAccent }

    /// A link in AppKit text, such as an answer's: the accent.
    public static var nsLink: NSColor { ArchPrimitiveColor.nsAccent }

    /// `accentPressed` for AppKit views.
    public static var nsAccentPressed: NSColor { ArchPrimitiveColor.nsAccent80 }

    /// The selection of text that shows its own highlight, such as a reply's selected text and the blocks a reply's selection covers whole: the system's text selection color, its inactive form while the text does not have the focus in the key window.
    public static func nsTextSelection(isActive: Bool) -> NSColor {
        ArchPrimitiveColor.nsSelectedTextBackground(isActive: isActive)
    }

    /// `nsTextSelection` over content it would hide, such as a selected image or HTML output in a reply: the system's selection color at half strength.
    public static func nsTextSelectionOverContent(isActive: Bool) -> NSColor {
        ArchPrimitiveColor.nsSelectedTextBackground50(isActive: isActive)
    }

    /// An inline code span's fill in rendered text, which keeps the standard box fill in every window (`ArchControlColors.standardBoxFill`).
    public static let codeSpanFill = ArchControlColors.standardBoxFill

    /// `codeSpanFill` for AppKit text.
    public static let nsCodeSpanFill = ArchPrimitiveColor.nsQuaternarySystemFill

    /// `textSurface` for AppKit views, such as the terminal's text.
    public static let nsTextSurface = ArchPrimitiveColor.nsTextBackground
}

public extension ArchShadow {
    /// What floats over the page, such as the find bar and its magnifier, the library button while the sidebar is hidden, the zoom indicator, the page questions, the back swipe's arrow, and a raised page preview: black at 15%, 9 points wide, 3 points down.
    static let floating = ArchShadow(opacity: 0.15, radius: 9, y: 3)
    /// A list that floats over the composer, such as the agent panel's mention list: black at 15%, 12 points wide, 4 points down, as dark as `floating` but wider and lower.
    static let popoverList = ArchShadow(opacity: 0.15, radius: 12, y: 4)
    /// A dragged tab, folder, or favorite lifted off the sidebar: black at 18%, 5 points wide, 2 points down.
    static let lifted = ArchShadow(opacity: 0.18, radius: 5, y: 2)
    /// The selected tab row or favorite in the light appearance: black at 8%, 1.5 points wide, half a point down.
    static let selectedRow = ArchShadow(opacity: 0.08, radius: 1.5, y: 0.5)
    /// The thin shadow along a surface's lower edge under its larger shadow, as a prompt's and a page bar's: black at 6%, half a point wide, half a point down.
    static let contact = ArchShadow(opacity: 0.06, radius: 0.5, y: 0.5)
    /// White text on a dim over a page that may be light, as the placeholder's notice: one wide glow around the letters, black at 60%, 24 points wide.
    static let scrimTextWide = ArchShadow(opacity: 0.6, radius: 24, y: 0)

    /// This shadow while `isShown`, else the same shadow at no opacity, so that it fades rather than shrinks as it comes and goes.
    func shown(_ isShown: Bool) -> ArchShadow {
        ArchShadow(opacity: isShown ? opacity : 0, radius: radius, y: y)
    }
}
