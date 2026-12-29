// Arch's buttons, by role and size: prominent for the default action, secondary, destructive, quiet text, link, icon for the sidebar and toolbars, round for Send and Stop, and chip. Each draws its own hover, pressed, focused, and disabled look from the shared color roles (`ArchControlColors`), so a view names a role instead of painting a button.
import AppKit
import SwiftUI

/// What a button does, which picks its look.
public enum ArchButtonRole: Equatable {
    /// The default action: the accent fill and white text. Return presses it where the view binds `.defaultAction`.
    case prominent
    /// Any other action: the hover fill at rest.
    case secondary
    /// An action that deletes or stops something: the secondary look with red text. A key never presses it by default.
    case destructive
    /// A text button with no fill at rest, as in a row or a footer.
    case quiet
    /// A quiet button that stays behind the text beside it, as Send Now and Remove on a waiting message: secondary text, which turns primary under the pointer.
    case faint
    /// A button whose label brings its own content, fonts, and inset, as a small window's site button or its Persona / Space menu: the quiet fills, and the label as it is.
    case label
    /// A text button in the accent color with no fill, as a link in a sentence; it keeps the font of the text around it.
    case link
    /// A symbol alone, as in the sidebar's top row and the panels' toolbars; `isOn` keeps the on fill.
    case icon(isOn: Bool = false)
    /// A symbol in an accent circle, as Send and Stop beside a message field; gray while disabled.
    case round
    /// Words beside a round button, as Send Now beside Send and Skip beside Stop: the secondary look at the round button's height.
    case besideRound
    /// A small capsule, as a choice among several or a token; `isOn` fills it with the accent color.
    case chip(isOn: Bool = false)
}

/// The sizes of a button. Every button has round ends, whatever its role. Every button of one role and size looks the same wherever it is: the sidebar, the agent panel, a card, or Settings.
///
/// | Size | Text button | Icon button (hit area, symbol) | Round button |
/// | --- | --- | --- | --- |
/// | `regular` | 28 high, 13 pt medium, 12 inset | 30 by 28, 15 pt medium | 28 |
/// | `small` | 22 high, 12 pt medium, 8 inset | 22 by 22, 11 pt semibold | 24 |
///
/// `regular` icons are toolbar buttons: the sidebar's top row and address row, the agent panel's title row, and the panels' headers. `small` icons sit in a row or beside a field: a tab's or folder's hover buttons, a Space's options, and the composer's Attach.
public enum ArchButtonSize: Equatable {
    case regular
    case small

    public var height: CGFloat { self == .small ? 22 : 28 }
    public var fontSize: CGFloat { self == .small ? 12 : 13 }
    /// The corners of a field or a box at a button's size. A button itself has round ends.
    public var cornerRadius: CGFloat { self == .small ? 6 : 8 }
    public var horizontalPadding: CGFloat { self == .small ? 8 : 12 }
    public var iconWidth: CGFloat { self == .small ? 22 : 30 }
    public var symbolSize: CGFloat { self == .small ? 11 : 15 }
    public var symbolWeight: Font.Weight { self == .small ? .semibold : .medium }
    public var roundDiameter: CGFloat { self == .small ? 24 : 28 }

    /// The gap between icon buttons side by side, in the sidebar's top row and the agent panel's title row: none, since each button's hit area already holds its room.
    public static let iconSpacing: CGFloat = 0
}

/// Arch's button look for a role and size.
public struct ArchButtonStyle: ButtonStyle {
    let role: ArchButtonRole
    let size: ArchButtonSize
    /// Whether the label fills the width it is offered, as stacked buttons do.
    let fillsWidth: Bool

    public init(_ role: ArchButtonRole = .secondary, size: ArchButtonSize = .regular, fillsWidth: Bool = false) {
        self.role = role
        self.size = size
        self.fillsWidth = fillsWidth
    }

    public func makeBody(configuration: Configuration) -> some View {
        ArchButtonBody(role: role, size: size, fillsWidth: fillsWidth, isPressed: configuration.isPressed) { configuration.label }
            .archPressScale(configuration.isPressed, fillsWidth ? .row : .control)
    }
}

public extension ButtonStyle where Self == ArchButtonStyle {
    /// Arch's button for `role` at `size`.
    static func arch(_ role: ArchButtonRole = .secondary, size: ArchButtonSize = .regular, fillsWidth: Bool = false) -> ArchButtonStyle {
        ArchButtonStyle(role, size: size, fillsWidth: fillsWidth)
    }
}

/// The fill, text color, and shape for a button in a state, apart from drawing.
struct ArchButtonLook {
    enum Fill: Equatable {
        case none, field, hover, on, pressed, accent, accentPressed, disabled
    }

    enum Text: Equatable {
        case primary, secondary, onAccent, destructive, accent
    }

    var fill: Fill
    var text: Text

    /// The look of `role` while the pointer is over it or not, pressed or not, and enabled or not.
    static func of(_ role: ArchButtonRole, isHovering: Bool, isPressed: Bool, isEnabled: Bool) -> ArchButtonLook {
        switch role {
        case .round:
            return ArchButtonLook(fill: !isEnabled ? .disabled : isPressed ? .accentPressed : .accent, text: .onAccent)
        case .prominent:
            return ArchButtonLook(fill: isPressed ? .accentPressed : .accent, text: .onAccent)
        case .secondary, .besideRound:
            return ArchButtonLook(fill: isPressed ? .pressed : isHovering ? .on : .hover, text: .primary)
        case .destructive:
            return ArchButtonLook(fill: isPressed ? .pressed : isHovering ? .on : .hover, text: .destructive)
        case .faint:
            return ArchButtonLook(fill: isPressed ? .on : isHovering ? .hover : .none, text: isPressed || isHovering ? .primary : .secondary)
        case .quiet, .label:
            return ArchButtonLook(fill: isPressed ? .on : isHovering ? .hover : .none, text: .primary)
        case .link:
            return ArchButtonLook(fill: .none, text: .accent)
        case let .icon(isOn):
            return ArchButtonLook(fill: isPressed || isOn ? .on : isHovering ? .hover : .none, text: isOn ? .primary : .secondary)
        case let .chip(isOn):
            if isOn { return ArchButtonLook(fill: isPressed ? .accentPressed : .accent, text: .onAccent) }
            return ArchButtonLook(fill: isPressed ? .on : isHovering ? .hover : .field, text: .primary)
        }
    }
}

private struct ArchButtonBody<Label: View>: View {
    let role: ArchButtonRole
    let size: ArchButtonSize
    let fillsWidth: Bool
    let isPressed: Bool
    @ViewBuilder let label: () -> Label
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let look = ArchButtonLook.of(role, isHovering: isHovering && isEnabled, isPressed: isPressed && isEnabled, isEnabled: isEnabled)
        let shape = Capsule()
        labelBody
            // The button draws its own ring, so the system's ring does not draw a second one.
            .focusEffectDisabled()
            .foregroundStyle(textColor(look.text))
            .background(shape.fill(fillColor(look.fill)))
            .overlay {
                ZStack {
                    if let edge = ArchControlColors.edge(contrast: contrast), look.fill != .none {
                        shape.stroke(edge, lineWidth: 1)
                    }
                    // Without full keyboard access a button takes no focus, and `isFocused` then reports a focused container, as a card, so every button in it would ring.
                    if isFocused && NSApp.isFullKeyboardAccessEnabled {
                        shape.stroke(ArchControlColors.ring.opacity(0.75), lineWidth: 2.5).padding(-2)
                    }
                }
                .allowsHitTesting(false)
            }
            .contentShape(shape)
            // A round button shows it is disabled by its gray fill.
            .opacity(isEnabled || role == .round ? 1 : 0.4)
            .onHover { isHovering = $0 }
    }

    @ViewBuilder private var labelBody: some View {
        switch role {
        case .icon:
            label()
                .font(.system(size: size.symbolSize, weight: size.symbolWeight))
                .frame(width: size.iconWidth, height: size.height)
        case .round:
            label()
                .font(.system(size: 11, weight: .bold))
                .frame(width: size.roundDiameter, height: size.roundDiameter)
        case .besideRound:
            label()
                .font(.system(size: size.fontSize, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, size.horizontalPadding + 2)
                .frame(height: size.roundDiameter)
        case .chip:
            label()
                .font(.system(size: size.fontSize - 1, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, size.horizontalPadding)
                .frame(height: size.height - 2)
        case .link, .label:
            label()
        default:
            label()
                .font(.system(size: size.fontSize, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, size.horizontalPadding)
                .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: size.height)
        }
    }

    private func fillColor(_ fill: ArchButtonLook.Fill) -> Color {
        switch fill {
        case .none: .clear
        case .field: colors.fieldFill(in: colorScheme)
        case .hover: colors.hoverFill(in: colorScheme)
        case .on: colors.onFill(in: colorScheme)
        case .pressed: colors.pressedFill(in: colorScheme)
        case .accent: ArchColor.accent
        case .accentPressed: ArchColor.accentPressed
        case .disabled: ArchColor.tertiaryLabel
        }
    }

    private func textColor(_ text: ArchButtonLook.Text) -> AnyShapeStyle {
        switch text {
        case .primary: AnyShapeStyle(.primary)
        case .secondary: AnyShapeStyle(.secondary)
        case .onAccent: AnyShapeStyle(ArchColor.onAccent)
        case .destructive: AnyShapeStyle(ArchColor.error)
        case .accent: AnyShapeStyle(ArchColor.accent)
        }
    }
}

/// A symbol button with its label for VoiceOver and its tooltip: the sidebar's, the toolbars', the panels', and a row's buttons all use it, at one of the icon sizes.
public struct ArchIconButton: View {
    let symbol: String
    let label: String
    let help: String
    let size: ArchButtonSize
    let isOn: Bool
    let isRound: Bool
    let action: () -> Void

    /// `help` defaults to the label; `shortcut` adds the command's key to it, as "Reload (⌘R)". `isRound` draws Send's and Stop's accent circle.
    public init(symbol: String, label: String, help: String? = nil, shortcut: String? = nil, size: ArchButtonSize = .regular, isOn: Bool = false,
                isRound: Bool = false, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        let tooltip = help ?? label
        self.help = shortcut.map { "\(tooltip) (\($0))" } ?? tooltip
        self.size = size
        self.isOn = isOn
        self.isRound = isRound
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(.arch(isRound ? .round : .icon(isOn: isOn), size: size))
        .help(help)
        .accessibilityLabel(label)
    }
}

/// A menu's symbol label at an icon button's size; `archMenu` gives the menu the icon button's look around it.
public struct ArchMenuIcon: View {
    let symbol: String
    let size: ArchButtonSize

    public init(symbol: String, size: ArchButtonSize = .regular) {
        self.symbol = symbol
        self.size = size
    }

    public var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size.symbolSize, weight: size.symbolWeight))
            .frame(width: size.iconWidth, height: size.height)
            .contentShape(Rectangle())
    }
}

/// A menu's text label at a quiet button's size: the size's text and inset inside the label, so the whole fill takes clicks. `content` may lead with a mark, as the model menu's provider logo.
public struct ArchMenuLabel<Content: View>: View {
    let size: ArchButtonSize
    let content: Content

    public init(size: ArchButtonSize = .small, @ViewBuilder content: () -> Content) {
        self.size = size
        self.content = content()
    }

    public var body: some View {
        content
            .font(.system(size: size.fontSize))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, size.horizontalPadding)
            .frame(height: size.height)
            .contentShape(Rectangle())
    }
}

public extension ArchMenuLabel where Content == Text {
    init(_ title: String, size: ArchButtonSize = .small) {
        self.init(size: size) { Text(title) }
    }
}

/// A pull-down menu drawn as Arch's icon or quiet text button: no indicator, the secondary color, the hover fill under the pointer, and the on fill while its menu is open, at the size's height and corners, with the edge under Increase Contrast while a fill shows, as Arch's buttons have.
private struct ArchMenuChrome: ViewModifier {
    let size: ArchButtonSize
    let fitsLabel: Bool
    let isInline: Bool
    @State private var isHovering = false
    @State private var isOpen = false
    @FocusState private var isFocused: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    #if DEBUG
    /// The isolated review app's stand-in for the pointer over every Arch menu, so that its checks show the hover fill and edge without moving the user's pointer.
    private static let showsReviewHover = ProcessInfo.processInfo.environment["ARCH_REVIEW_MENU_HOVER"] == "1"
    #else
    private static let showsReviewHover = false
    #endif

    func body(content: Content) -> some View {
        let isFilled = isOpen || (isHovering || Self.showsReviewHover) && isEnabled
        let fill = isOpen ? colors.onFill(in: colorScheme) : isFilled ? colors.hoverFill(in: colorScheme) : Color.clear
        let shape = Capsule()
        content
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            // The menu draws its own ring, as Arch's buttons do, so the system's ring does not draw a second one.
            .focusEffectDisabled()
            .focused($isFocused)
            .fixedSize(horizontal: fitsLabel, vertical: true)
            .foregroundStyle(.secondary)
            .background(shape.fill(fill).frame(height: size.height))
            .overlay {
                ZStack {
                    if let edge = ArchControlColors.edge(contrast: contrast), isFilled {
                        shape.stroke(edge, lineWidth: 1).frame(height: size.height)
                    }
                    if isFocused {
                        shape.stroke(ArchControlColors.ring.opacity(0.75), lineWidth: 2.5).frame(height: size.height).padding(-2)
                    }
                }
                .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovering = $0 }
            // A menu that begins tracking from a click under the pointer, or from the keys while this one has the focus, is this one; it takes the pointer while it tracks, so both states clear when it closes.
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { note in
                if Self.opensHere(note.object as? NSMenu, event: NSApp.currentEvent?.type, isHovering: isHovering, isFocused: isFocused) { isOpen = true }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
                isOpen = false
                isHovering = false
            }
            // An inline menu's text lines up with the text beside it; its fill reaches past it by the inset.
            .padding(.leading, isInline ? -size.horizontalPadding : 0)
    }

    /// Whether a menu that began tracking is this one's. The notification does not say which view opened it, so the event decides: a click opens the menu under the pointer, and a key the focused one, which keeps a focused menu from looking open while another opens by a click. The menu bar's menus and a secondary click's context menu belong to no `archMenu`.
    static func opensHere(_ menu: NSMenu?, event: NSEvent.EventType?, isHovering: Bool, isFocused: Bool) -> Bool {
        guard let menu, !isInMenuBar(menu) else { return false }
        switch event {
        case .rightMouseDown?, .rightMouseUp?, .otherMouseDown?, .otherMouseUp?: return false
        case .keyDown?: return isFocused
        default: return isHovering
        }
    }

    /// Whether the menu is the main menu or one of its submenus.
    private static func isInMenuBar(_ menu: NSMenu) -> Bool {
        var current: NSMenu? = menu
        while let next = current {
            if next === NSApp?.mainMenu { return true }
            current = next.supermenu
        }
        return false
    }
}

public extension View {
    /// Draws a `Menu` as Arch's icon button (with an `ArchMenuIcon` label) or quiet text button (with an `ArchMenuLabel`) at `size`. `fitsLabel` keeps the label's whole width; a label that may truncate, as a model's name, passes false. `isInline` lines a text menu's text up with the text before it, as the first of the agent panel's menus under its title.
    func archMenu(size: ArchButtonSize = .regular, fitsLabel: Bool = true, isInline: Bool = false) -> some View {
        modifier(ArchMenuChrome(size: size, fitsLabel: fitsLabel, isInline: isInline))
    }
}

/// Arch's shadows, in one place for the views that cast one.
public struct ArchShadow: Equatable, Sendable {
    /// The shadow's black, as an opacity.
    public var opacity: Double
    public var radius: CGFloat
    /// How far down the shadow falls, in points.
    public var y: CGFloat

    public init(opacity: Double, radius: CGFloat, y: CGFloat) {
        self.opacity = opacity
        self.radius = radius
        self.y = y
    }

    /// A soft shadow that lifts a small thing off what lies under it, as a page corner button, the bar that names the agents acting in a pane, or a flying download icon: black at 15%, 3 points wide, 1 point down.
    public static let soft = ArchShadow(opacity: 0.15, radius: 3, y: 1)
    /// The fainter shadow of a small button floating over content (`archFloatingSurface(_:)`): black at 8%, 4 points wide, 1 point down.
    public static let floatingButton = ArchShadow(opacity: 0.08, radius: 4, y: 1)
}

extension View {
    /// Casts one of Arch's shadows.
    public func archShadow(_ shadow: ArchShadow) -> some View {
        self.shadow(color: ArchColor.shadow(shadow.opacity), radius: shadow.radius, y: shadow.y)
    }

    /// The surface of a small button floating over content that a material can sample, such as the agent panel's Scroll to Bottom over its transcript: the regular material in `shape`, a half-point separator edge (`ArchColor.edge`), and its shadow (`ArchShadow.floatingButton`).
    public func archFloatingSurface<S: InsettableShape>(_ shape: S) -> some View {
        background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(ArchColor.edge, lineWidth: 0.5))
            .archShadow(.floatingButton)
    }
}

/// A small round button over a page's corner, as a split view pane's Remove from Split View and the agent panel's handed page's Expand Page: a 20-point circle on the window's solid background with a separator edge and a soft shadow, since a material over the engine's view cannot sample it. The symbol turns primary under the pointer, and a press lays Arch's pressed fill over the circle (`ArchControlColors.pressedFill(in:)`), as on Arch's other buttons.
public struct ArchPageCornerButton: View {
    /// The button's distance from the page's corner.
    public static let inset: CGFloat = 6
    public static let diameter: CGFloat = 20

    let symbol: String
    let label: String
    let action: () -> Void
    @State private var isHovering = false
    @FocusState private var isFocused: Bool

    public init(symbol: String, label: String, action: @escaping () -> Void) {
        self.symbol = symbol
        self.label = label
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .frame(width: Self.diameter, height: Self.diameter)
                .background(Circle().fill(ArchColor.surface))
                .overlay(Circle().strokeBorder(ArchColor.edge))
                .archShadow(.soft)
                .contentShape(Circle())
        }
        .buttonStyle(PageCornerPressStyle())
        // The button draws its own ring, as Arch's buttons do.
        .focusEffectDisabled()
        .focused($isFocused)
        .overlay {
            if isFocused {
                Circle().stroke(ArchControlColors.ring.opacity(0.75), lineWidth: 2.5).padding(-2).allowsHitTesting(false)
            }
        }
        .foregroundStyle(isHovering ? .primary : .secondary)
        .onHover { isHovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// `ArchPageCornerButton`'s press: Arch's pressed fill over the circle, the fill other Arch buttons take while pressed, and the shared press scale.
private struct PageCornerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PageCornerPressBody(isPressed: configuration.isPressed) { configuration.label }
            .archPressScale(configuration.isPressed)
    }
}

private struct PageCornerPressBody<Label: View>: View {
    let isPressed: Bool
    @ViewBuilder let label: Label
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        label.overlay {
            Circle().fill(colors.pressedFill(in: colorScheme)).opacity(isPressed ? 1 : 0).allowsHitTesting(false)
        }
    }
}
