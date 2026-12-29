// Space themes. Each space takes a tint color of its own or Automatic, which follows the accent color chosen in System Settings. The window washes its material with the current space's tint at the strength chosen in Settings ▸ Appearance, resolved in the window's appearance. Where the wash leaves the sidebar's text short of contrast, the sidebar draws its text and icons in the other appearance.
import AppKit
import Controls
import SwiftUI

extension SpaceTint {
    /// The tints with a color of their own, in the order new spaces take them.
    static let colors = allCases.filter { $0 != .automatic }

    /// The name the space menu shows.
    var title: String {
        switch self {
        case .automatic: return localized("Automatic")
        case .blue: return localized("Blue")
        case .purple: return localized("Purple")
        case .pink: return localized("Pink")
        case .orange: return localized("Orange")
        case .green: return localized("Green")
        case .teal: return localized("Teal")
        case .gray: return localized("Gray")
        }
    }

    /// A system color that adapts to the appearance it is drawn in.
    var nsColor: NSColor {
        switch self {
        case .automatic: return .controlAccentColor
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        case .orange: return .systemOrange
        case .green: return .systemGreen
        case .teal: return .systemTeal
        case .gray: return .systemGray
        }
    }

    /// The tint for a theme color read from another browser: gray for a color below 20% saturation, else the tint whose system color in the light appearance has the nearest hue. The components are read as sRGB whatever color space the source names, which moves hue and saturation only a little.
    public static func nearest(red: Double, green: Double, blue: Double) -> SpaceTint {
        let color = hueAndSaturation(red: red, green: green, blue: blue)
        guard color.saturation >= 0.2 else { return .gray }
        // Hues lie on a circle from 0 to 1.
        func distance(to tint: SpaceTint) -> Double {
            let tintColor = SRGBColor(tint.nsColor, in: .light)
            let difference = abs(hueAndSaturation(red: tintColor.red, green: tintColor.green, blue: tintColor.blue).hue - color.hue)
            return min(difference, 1 - difference)
        }
        return colors.filter { $0 != .gray }.min { distance(to: $0) < distance(to: $1) } ?? .gray
    }

    private static func hueAndSaturation(red: Double, green: Double, blue: Double) -> (hue: Double, saturation: Double) {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return (Double(hue), Double(saturation))
    }
}

/// How strongly the current space's tint washes the window, saved by its raw value under `ARCHTintStrength`.
public enum TintStrength: String, CaseIterable {
    case subtle
    case medium
    case strong

    public static let defaultsKey = "ARCHTintStrength"

    /// The name Settings shows.
    public var title: String {
        switch self {
        case .subtle: return localized("Subtle")
        case .medium: return localized("Medium")
        case .strong: return localized("Strong")
        }
    }

    /// The wash's opacity at the window's top leading and bottom trailing corners.
    var opacities: (start: Double, end: Double) {
        switch self {
        case .subtle: return (0.08, 0.03)
        case .medium: return (0.3, 0.15)
        case .strong: return (0.8, 0.6)
        }
    }
}

/// The current space's tint resolved in the window's appearance. The window passes it to its views in the environment.
struct SpaceTheme: Equatable {
    /// Private-window tint and controls, resolved over the system's dark sidebar material.
    enum PrivatePalette {
        static let backgroundStart = SRGBColor(ArchPrimitiveColor.nsBlueBlack, in: .dark)
        static let backgroundEnd = backgroundStart
        static let field = SRGBColor(ArchPrimitiveColor.nsWhite7, in: .dark)
        static let hover = SRGBColor(ArchPrimitiveColor.nsBlueWhite15, in: .dark)
        static let selected = SRGBColor(ArchPrimitiveColor.nsBlueWhite20, in: .dark)
        static let primary = SRGBColor(ArchPrimitiveColor.nsWhite80, in: .dark)
        static let secondary = SRGBColor(ArchPrimitiveColor.nsWhite50, in: .dark)
        static let tertiary = SRGBColor(ArchPrimitiveColor.nsWhite30, in: .dark)
        static let separator = SRGBColor(ArchPrimitiveColor.nsWhite15, in: .dark)
        static let buttonHover = ArchPrimitiveColor.white7_7
        static let buttonOn = buttonHover
        /// The Private Browsing badge's fill at the sidebar's top: a near-black at 30%.
        static let badgeFill = ArchPrimitiveColor.gray11Opacity30
    }

    /// A private window's palette for the shared controls: its field, row, button, and box fills.
    static let privateControlColors = ArchControlColors(field: PrivatePalette.field.color, hover: PrivatePalette.buttonHover, on: PrivatePalette.buttonOn,
                                                        rowHover: PrivatePalette.hover.color, rowSelected: PrivatePalette.selected.color, box: PrivatePalette.field.color)

    /// The sidebar keeps the window's appearance while its text reaches WCAG's 4.5:1 contrast for body text on the wash.
    static let minimumTextContrast = 4.5
    /// Below this contrast against the wash, a space's symbol draws in the sidebar's text color instead of its tint. Several tints miss WCAG's 3:1 for graphics even on the bare light material, so the bar is lower, and only a wash close to the symbol's own color reaches it.
    static let minimumSymbolContrast = 1.5

    /// The current space's tint, resolved so that a change of the system accent color draws the wash anew.
    let tint: Color
    let isPrivate: Bool
    let strength: TintStrength
    /// The appearance the sidebar draws its text and icons in.
    let sidebarColorScheme: ColorScheme
    /// The window's own appearance. What the sidebar opens with a background of its own, such as the site settings popover, draws in it rather than in `sidebarColorScheme`.
    let colorScheme: ColorScheme
    /// Whether a swipe between spaces moves the tint, which then follows the fingers without an animation of its own.
    let followsSwipe: Bool
    /// The wash as the sidebar shows it, at the gradient's average opacity.
    private let wash: SRGBColor

    /// With `next`, the tint is mixed with that one's by `share`, from 0 to 1, as a swipe moves from one space to the other.
    init(tint: SpaceTint, next: SpaceTint? = nil, share: Double = 0, strength: TintStrength, colorScheme: ColorScheme, isPrivate: Bool = false) {
        self.isPrivate = isPrivate
        followsSwipe = next != nil
        if isPrivate {
            self.tint = PrivatePalette.backgroundStart.color
            self.strength = .strong
            self.colorScheme = .dark
            self.wash = PrivatePalette.backgroundStart.over(PrivatePalette.backgroundEnd, opacity: 0.5)
            sidebarColorScheme = .dark
            return
        }
        let ownColor = SRGBColor(tint.nsColor, in: colorScheme)
        let tintColor = next.map { SRGBColor($0.nsColor, in: colorScheme).over(ownColor, opacity: share) } ?? ownColor
        // The window background stands in for the sidebar material, whose color depends on what lies behind the window.
        let material = SRGBColor(ArchPrimitiveColor.nsWindowBackground, in: colorScheme)
        let wash = tintColor.over(material, opacity: (strength.opacities.start + strength.opacities.end) / 2)
        let windowText = colorScheme == .dark ? SRGBColor.white : .black
        let otherText = colorScheme == .dark ? SRGBColor.black : .white
        let usesOther = wash.contrast(with: windowText) < Self.minimumTextContrast && wash.contrast(with: otherText) > wash.contrast(with: windowText)
        self.tint = tintColor.color
        self.strength = strength
        self.colorScheme = colorScheme
        self.wash = wash
        sidebarColorScheme = usesOther ? (colorScheme == .dark ? .light : .dark) : colorScheme
    }

    /// The window's background as it shows: the wash over the system material, opaque, for something drawn in the window's own color, such as the Google account pill.
    var windowBackground: SRGBColor { wash }

    /// The quiet line between parts of a surface in the window's background, such as the page and docked developer tools: the window's text color at 8%, cool as Arch's grays are, over the window's background, the edge the page frame draws, made opaque so that it reads the same over the page and the tools instead of the system separator's light line in the dark appearance.
    var divider: SRGBColor {
        Self.translucentDivider(in: colorScheme).over(wash, opacity: 1)
    }

    /// The divider for something that lets the window show through it, such as docked developer tools over the window's material: the window's text color at 8%, translucent.
    var translucentDivider: SRGBColor { Self.translucentDivider(in: colorScheme) }

    /// The translucent divider in `scheme`, which needs no Space: for a window of the tools' own, for one.
    static func translucentDivider(in scheme: ColorScheme) -> SRGBColor {
        SRGBColor(ArchCoolGray.color(scheme == .dark ? .white : .black, opacity: 0.08), in: scheme)
    }

    /// Both window kinds wash the system material with their tint at the theme's strength.
    var backgroundColors: [Color] {
        [tint.opacity(strength.opacities.start), tint.opacity(strength.opacities.end)]
    }

    /// A space's symbol color: its tint, or the sidebar's text color where the wash comes too close to that tint.
    func symbolColor(for tint: SpaceTint) -> Color {
        let color = SRGBColor(tint.nsColor, in: colorScheme)
        return color.contrast(with: wash) < Self.minimumSymbolContrast ? ArchColor.label : color.color
    }

    /// The current space's symbol in the bottom bar and while it is dragged: its symbol color, or the primary color for gray, which would otherwise match the other symbols.
    func currentSymbolColor(for tint: SpaceTint) -> Color {
        tint == .gray ? ArchColor.label : symbolColor(for: tint)
    }
}

/// A color's sRGB components in one appearance, for blending and contrast.
struct SRGBColor: Equatable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double = 1

    static let white = SRGBColor(red: 1, green: 1, blue: 1)
    static let black = SRGBColor(red: 0, green: 0, blue: 0)

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha) }

    /// This color drawn at `opacity` over `base`, blended on the sRGB values as the window draws it.
    func over(_ base: SRGBColor, opacity: Double) -> SRGBColor {
        let foregroundAlpha = alpha * opacity
        let backgroundAlpha = base.alpha * (1 - foregroundAlpha)
        let resultAlpha = foregroundAlpha + backgroundAlpha
        guard resultAlpha > 0 else { return SRGBColor(red: 0, green: 0, blue: 0, alpha: 0) }
        return SRGBColor(red: (red * foregroundAlpha + base.red * backgroundAlpha) / resultAlpha, green: (green * foregroundAlpha + base.green * backgroundAlpha) / resultAlpha, blue: (blue * foregroundAlpha + base.blue * backgroundAlpha) / resultAlpha, alpha: resultAlpha)
    }

    /// Relative luminance of the RGB components. Composite translucent colors over their background before comparing contrast.
    var luminance: Double {
        func linear(_ value: Double) -> Double { value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// The WCAG 2 contrast ratio, from 1 to 21.
    func contrast(with other: SRGBColor) -> Double {
        (max(luminance, other.luminance) + 0.05) / (min(luminance, other.luminance) + 0.05)
    }
}

extension SRGBColor {
    /// Resolves a dynamic system color as the light or dark appearance draws it.
    init(_ color: NSColor, in scheme: ColorScheme) {
        var components = (red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
            if let color = color.usingColorSpace(.sRGB) {
                components = (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent), Double(color.alphaComponent))
            }
        }
        self.init(red: components.red, green: components.green, blue: components.blue, alpha: components.alpha)
    }
}

/// Resolves the theme of the space with `tint` in the window's appearance and passes it to the views inside, again whenever the system colors change: the views hold resolved colors, which do not follow a new accent color by themselves.
public struct SpaceThemeModifier: ViewModifier {
    let tint: SpaceTint
    var isPrivate = false
    /// The space a swipe moves toward, and how far it has come, from 0 to 1.
    var next: SpaceTint?
    var share: Double = 0
    @AppStorage(TintStrength.defaultsKey) private var strength = TintStrength.subtle
    @Environment(\.colorScheme) private var colorScheme
    @State private var systemColorChanges = 0

    public init(tint: SpaceTint, isPrivate: Bool = false) {
        self.tint = tint
        self.isPrivate = isPrivate
    }

    public func body(content: Content) -> some View {
        // Reading the count makes each change run `body` again, which resolves the accent color anew.
        _ = systemColorChanges
        return content
            .environment(\.spaceTheme, SpaceTheme(tint: tint, next: next, share: share, strength: strength, colorScheme: colorScheme, isPrivate: isPrivate))
            // A private window's shared controls draw with its palette.
            .environment(\.archControlColors, isPrivate ? SpaceTheme.privateControlColors : ArchControlColors())
            // Text and symbols take Arch's cool label colors at every level of the foreground style.
            .foregroundStyle(ArchColor.label, ArchColor.secondaryLabel, ArchColor.tertiaryLabel)
            .onReceive(NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)) { _ in systemColorChanges += 1 }
    }
}

/// Themes a window of its own, such as Settings or the welcome window, with the space of the frontmost browser window, and again whenever that window moves to another space or the space's tint changes.
public struct LastWindowSpaceTheme: ViewModifier {
    @ObservedObject var session: BrowserSession

    public init(session: BrowserSession) {
        self.session = session
    }

    public func body(content: Content) -> some View {
        if let window = session.lastMainWindow {
            content.modifier(WindowSpaceTheme(window: window, swipe: window.spaceSwipe))
        } else {
            content.modifier(SpaceThemeModifier(tint: .automatic))
        }
    }
}

/// A swipe between spaces as it moves, which the window's theme follows. It is apart from the window's model, so that a movement redraws only what shows the theme.
@MainActor final class SpaceSwipe: ObservableObject {
    struct Blend: Equatable {
        let from: UUID
        let to: UUID
        /// How far the fingers have come from one space to the other, from 0 to 1.
        let share: Double
    }

    @Published var blend: Blend?
}

/// Themes a view with a browser window's space, mixed with the next one's while a swipe moves between them. It watches the window itself, whose space change the session does not publish.
struct WindowSpaceTheme: ViewModifier {
    @ObservedObject var window: BrowserWindowModel
    @ObservedObject var swipe: SpaceSwipe

    func body(content: Content) -> some View {
        let from = swipe.blend.flatMap { tint(of: $0.from) }, next = swipe.blend.flatMap { tint(of: $0.to) }
        var theme = SpaceThemeModifier(tint: window.isPrivate ? .gray : from ?? window.currentSpace.tint, isPrivate: window.isPrivate)
        if from != nil, let next {
            theme.next = next
            theme.share = swipe.blend?.share ?? 0
        }
        return content.modifier(theme)
    }

    private func tint(of id: UUID) -> SpaceTint? { window.session.spaces.first { $0.id == id }?.tint }
}

/// Draws text and icons in the appearance the current space's theme picks for the sidebar.
public struct SidebarAppearance: ViewModifier {
    @Environment(\.spaceTheme) private var theme

    public init() {}

    public func body(content: Content) -> some View {
        if theme.isPrivate {
            content
                .foregroundStyle(SpaceTheme.PrivatePalette.primary.color, SpaceTheme.PrivatePalette.secondary.color, SpaceTheme.PrivatePalette.tertiary.color)
                .environment(\.colorScheme, theme.sidebarColorScheme)
        } else {
            content.environment(\.colorScheme, theme.sidebarColorScheme)
        }
    }
}

/// The environment key behind `spaceTheme`.
private struct SpaceThemeKey: EnvironmentKey {
    static let defaultValue = SpaceTheme(tint: .blue, strength: .subtle, colorScheme: .light)
}

extension EnvironmentValues {
    /// The current space's theme, set at the window's root.
    var spaceTheme: SpaceTheme {
        get { self[SpaceThemeKey.self] }
        set { self[SpaceThemeKey.self] = newValue }
    }
}
