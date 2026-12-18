// Shared parts for the site settings popover: icon tiles for the page's actions and for extensions' actions, rows that name a setting with its current choice and open a menu of the choices, a row with a switch, and rows that run an action, such as the Web Store's.
import AppKit
import ARCHEngine
import Controls
import SwiftUI

/// The measures that the popover's parts share. The popover's glass corners measure about 20 points, so the tiles' corners, the control token's 8, are concentric with them 12 points in, and the rows' hover fill, the row token's 12, 8 points in.
enum SiteSettingsMetrics {
    /// The popover's inset around its content, and the tiles' distance from its edge.
    static let inset: CGFloat = 12
    /// How far the rows' hover fill reaches past the content edge: 8 points from the popover's edge.
    static let rowBleed: CGFloat = 4
    /// The popover's width.
    static let width: CGFloat = 300
    /// The space between tiles, across and down.
    static let tileSpacing: CGFloat = 8
    /// The tiles' corners: the control token.
    static let tileCornerRadius: CGFloat = 8
    /// The page's action tiles: as tall as a regular list row plus the space a symbol of 18 points needs to read as the popover's main actions.
    static let actionHeight: CGFloat = 44
    static let actionSymbolSize: CGFloat = 18
    /// The gear's size: its round, toothed outline fills its square, so at 18 points it measures 19 × 19 points against the others' about 18 × 17 and looks larger and heavier; at 16 it is 18 points wide, as the capture symbols are, with as much ink as the others. The extensions' tiles correct their placeholder symbol the same way, by its size.
    static let gearSymbolSize: CGFloat = 16
    /// The extensions' tiles with the add tile, which share a row as the sidebar's pinned tabs do (`FavoriteTileLayout`): one tile takes the whole width, and two to four take equal shares; from five on, every tile keeps a quarter and the rest wrap to more rows. They are as tall as a pinned tab.
    static let extensionColumns = 4
    static let extensionHeight: CGFloat = FavoriteTileLayout.height
    static let extensionIconSide: CGFloat = 26
    /// The extensions' grid grows to this height, then scrolls.
    static let extensionsMaxHeight: CGFloat = 260
    /// The rows: a two-line list row's insets and corners, with 6 points above and below the two lines, so that the rows stand 45 points apart and the 28-point circles of neighboring rows 17, as the popover measures.
    static let row = ArchRowSize.twoLine
    static let rowCircle: CGFloat = 28
    /// An action row's symbol column, as wide as a setting row's circle, so that the symbol centers under the circles and the title starts where the settings' names do.
    static let rowIconColumn: CGFloat = rowCircle
    static let rowSymbolSize: CGFloat = 13
    static let rowVerticalPadding: CGFloat = 6
    /// The space between the popover's sections.
    static let sectionSpacing: CGFloat = 10
    /// Where the popover's labels start: the setting rows' circles' leading edge.
    static let labelInset: CGFloat = row.leadingPadding - rowBleed
    /// A label's distance to its content, and the room above it beyond the section spacing, which make the release's 4 and 12 points.
    static let labelSpacing: CGFloat = 4
    static let labelTopRoom: CGFloat = 2
}

/// The tiles' fills, from Arch's color roles (`ArchControlColors`). The extension tiles rest on the field fill, as the boxes of the popover's earlier design did, take the on fill under the pointer and the pressed fill while pressed, with the controls' edge under Increase Contrast. The page's action tiles are raised (`SiteTileStyle.isRaised`), with the shadow of a selected pinned tab in the light appearance.
struct SiteTileFill: ViewModifier {
    let isHovering: Bool
    let isPressed: Bool
    var isRaised = false
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: SiteSettingsMetrics.tileCornerRadius, style: .continuous)
        if isRaised {
            content
                .background {
                    ZStack {
                        shape.fill(colors.rowSelectedFill(in: colorScheme))
                        shape.fill(isPressed ? colors.pressedFill(in: colorScheme) : isHovering ? colors.hoverFill(in: colorScheme) : .clear)
                    }
                }
                .overlay {
                    shape.strokeBorder(ArchControlColors.edge(contrast: contrast) ?? ArchColor.edge, lineWidth: contrast == .increased ? 1 : 0.5)
                        .allowsHitTesting(false)
                }
                // As a selected pinned tab, only the light appearance lifts the tile.
                .archShadow(ArchShadow.selectedRow.shown(colorScheme == .light))
        } else {
            content
                .background(shape.fill(isPressed ? colors.pressedFill(in: colorScheme) : isHovering ? colors.onFill(in: colorScheme) : colors.fieldFill(in: colorScheme)))
                .overlay {
                    if let edge = ArchControlColors.edge(contrast: contrast) { shape.stroke(edge, lineWidth: 1).allowsHitTesting(false) }
                }
        }
    }
}

/// One of the page's actions as a tile of the popover's top row: its symbol alone at 18 points, centered in a 44-point tile that takes its share of the row's width. Its tooltip is `help`, and VoiceOver names it `title`.
struct SiteActionTile: View {
    let symbol: String
    let title: String
    let help: String
    /// The symbol's size, the tiles' 18 points unless a symbol needs an optical correction to look as large as the others.
    var symbolSize: CGFloat = SiteSettingsMetrics.actionSymbolSize
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: .medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: SiteSettingsMetrics.actionHeight, maxHeight: SiteSettingsMetrics.actionHeight)
        }
        .buttonStyle(SiteTileStyle(isHovering: isHovering && isEnabled, isRaised: true))
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovering = $0 }
        .help(help)
        .accessibilityLabel(title)
        .accessibilityHint(help == title ? "" : help)
    }
}

/// A tile's button look: the tile fills under the label, with the whole tile taking clicks. `isRaised` gives the page's action tiles the raised look of a selected row: white at 80% in the light appearance and at 13% in the dark one, with the system separator as its edge, and the hover and pressed fills laid over it.
struct SiteTileStyle: ButtonStyle {
    let isHovering: Bool
    var isRaised = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(SiteTileFill(isHovering: isHovering, isPressed: configuration.isPressed, isRaised: isRaised))
            .contentShape(RoundedRectangle(cornerRadius: SiteSettingsMetrics.tileCornerRadius, style: .continuous))
            // The tiles are narrow, so they shrink as a control does.
            .archPressScale(configuration.isPressed)
    }
}

/// An extension's action as a tile as tall as a pinned tab, sharing its row as `ExtensionTileGrid` lays it out: its icon at 26 points, centered, or the extension symbol without one, with its badge's trailing cap centered on the icon's top trailing corner, so that the badge covers that corner of the icon, with a ring of the tile's fill cut around it, and a longer badge grows over the icon rather than past the tile's edge. Its tooltip and VoiceOver name are the action's label, with the extension's name where they differ.
struct ExtensionActionIcon: View {
    let title: String
    let name: String
    let icon: NSImage?
    let badge: String?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            tileContent
                .frame(maxWidth: .infinity, minHeight: SiteSettingsMetrics.extensionHeight, maxHeight: SiteSettingsMetrics.extensionHeight)
        }
        .buttonStyle(SiteTileStyle(isHovering: isHovering && isEnabled))
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovering = $0 }
        .help(title == name ? title : "\(title) \u{2014} \(name)")
        .accessibilityLabel(title)
        .accessibilityValue(badge ?? "")
    }

    private var iconView: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: SiteSettingsMetrics.extensionIconSide, height: SiteSettingsMetrics.extensionIconSide)
            } else {
                Image(systemName: "puzzlepiece.extension")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: SiteSettingsMetrics.extensionIconSide, height: SiteSettingsMetrics.extensionIconSide)
            }
        }
    }

    /// The icon, with the badge where it shows. The badge's outline, grown by its ring, is cut out of what lies under it in the label, so the tile's fill shows around the badge as a ring wherever it meets the icon.
    @ViewBuilder private var tileContent: some View {
        if let badge {
            iconView
                .overlay(alignment: .topTrailing) { ExtensionBadge.cutout(badge).modifier(ExtensionBadge.OnIconCorner()) }
                .compositingGroup()
                .overlay(alignment: .topTrailing) { ExtensionBadge(text: badge).modifier(ExtensionBadge.OnIconCorner()) }
        } else {
            iconView
        }
    }
}

/// The hover fill of a row: Arch's row fill (`archRowFill`), the row role's fill at 12-point corners under the whole row, with the edge under Increase Contrast, as Arch's other rows have.
private struct SiteSettingsRowHover: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content.archRowFill(isHovering: isOn)
    }
}

/// The engines' marks in the setting rows' circles: WebKit as the `safari` SF Symbol, drawn as the rows' other symbols are, and Chromium as a one-color template of its logo that takes the text color as SF Symbols do (`Resources/EngineLogoChromium.svg`, made from the Chromium project's logo; its notice is in `resources/notices/trademarks.json`). The logo is a filled shape beside outlined symbols, so it is drawn at 14 points, a little smaller than a 13-point symbol's box, to look as large.
enum EngineLogo {
    /// The SF Symbol of an engine that has one, drawn as the rows' symbols are.
    static func symbol(_ engine: EngineKind) -> String? {
        engine == .webKit ? "safari" : nil
    }

    @MainActor private static var chromium: NSImage?

    /// The template logo of an engine without an SF Symbol.
    @MainActor static func image(_ engine: EngineKind) -> NSImage? {
        guard engine == .chromium else { return nil }
        if let chromium { return chromium }
        guard let image = Bundle.module.url(forResource: "EngineLogoChromium", withExtension: "svg").flatMap(NSImage.init(contentsOf:)) else { return nil }
        image.isTemplate = true
        chromium = image
        return image
    }

    static let logoHeight: CGFloat = 14
}

/// A setting's row: a filled circle with its symbol on the leading side, in neutral roles only: a light circle with a dark symbol while the setting is on, as a selected tab, and the hover fill with the secondary color while it is off, then the setting's name in the task title's type over its current choice in secondary body text. The whole row is the control: it opens a menu of `menu`, usually an inline picker that checks the choice, with any note on the choices, and takes the row hover fill under the pointer. `help` shows as its tooltip and is VoiceOver's hint; VoiceOver reads the name and the choice as one element. Engine and Engine for New Tabs show the engine's mark in the circle in place of a symbol (`EngineLogo`).
struct SiteSettingsMenuRow<MenuContent: View>: View {
    var symbol: String?
    /// An engine's logo in place of a symbol, as Engine and Engine for New Tabs show.
    var engine: EngineKind?
    let title: String
    let value: String
    var isOn = true
    var help: String?
    @ViewBuilder let menu: () -> MenuContent
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    init(symbol: String? = nil, engine: EngineKind? = nil, title: String, value: String, isOn: Bool = true, help: String? = nil, @ViewBuilder menu: @escaping () -> MenuContent) {
        self.symbol = symbol
        self.engine = engine
        self.title = title
        self.value = value
        self.isOn = isOn
        self.help = help
        self.menu = menu
    }

    var body: some View {
        Menu(content: menu) {
            SiteSettingsRowLabel(symbol: symbol, engine: engine, title: title, value: value, isOn: isOn)
                .modifier(SiteSettingsRowHover(isOn: isHovering && isEnabled))
                .contentShape(Rectangle())
                // One element for the row, which the menu's button names below, rather than one for each of the label's parts.
                .accessibilityElement(children: .ignore)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .padding(.horizontal, -SiteSettingsMetrics.rowBleed)
        .opacity(isEnabled ? 1 : 0.4)
        .onHover { isHovering = $0 }
        // A menu takes the pointer while it tracks, so the fill clears when it closes.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in isHovering = false }
        .help(help ?? "")
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .accessibilityHint(help ?? "")
    }
}

/// A setting row's content: the circle, then the name over the choice, at a two-line list row's insets and the measures of `SiteSettingsMetrics`.
struct SiteSettingsRowLabel: View {
    let symbol: String?
    var engine: EngineKind?
    let title: String
    let value: String
    let isOn: Bool
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

    /// The circle of a setting that is on: the selected row's white in the light appearance, as a selected tab, and the label color, white, in the dark one, where the selected row's fill is too faint to stand apart from the hover fill of a setting that is off.
    private var onFill: Color {
        colorScheme == .dark ? ArchColor.label : colors.rowSelectedFill(in: colorScheme)
    }

    /// The symbol on that circle: the primary color in the light appearance and the window background in the dark one, so it stays dark on light either way.
    private var onSymbol: AnyShapeStyle {
        colorScheme == .dark ? AnyShapeStyle(ArchColor.surface) : AnyShapeStyle(.primary)
    }

    var body: some View {
        HStack(spacing: 10) {
            if let engine, let logo = EngineLogo.image(engine) {
                Image(nsImage: logo)
                    .renderingMode(.template)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(height: EngineLogo.logoHeight)
                    .foregroundStyle(isOn ? onSymbol : AnyShapeStyle(.secondary))
                    .frame(width: SiteSettingsMetrics.rowCircle, height: SiteSettingsMetrics.rowCircle)
                    .background(Circle().fill(isOn ? onFill : colors.hoverFill(in: colorScheme)))
                    .accessibilityHidden(true)
            } else if let symbol = engine.flatMap(EngineLogo.symbol) ?? symbol {
                Image(systemName: symbol)
                    .font(.system(size: SiteSettingsMetrics.rowSymbolSize, weight: .semibold))
                    .foregroundStyle(isOn ? onSymbol : AnyShapeStyle(.secondary))
                    .frame(width: SiteSettingsMetrics.rowCircle, height: SiteSettingsMetrics.rowCircle)
                    .background(Circle().fill(isOn ? onFill : colors.hoverFill(in: colorScheme)))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(value)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, SiteSettingsMetrics.row.leadingPadding)
        .padding(.trailing, SiteSettingsMetrics.row.trailingPadding + SiteSettingsMetrics.rowBleed)
        .padding(.vertical, SiteSettingsMetrics.rowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: SiteSettingsMetrics.row.height, alignment: .leading)
    }
}

/// A row that runs an action, with or without a symbol, such as the Web Store's Install This Extension… or Clear Site Data…, or with no action only says something, such as an installed extension's name with Installed at its end.
struct SiteSettingsActionRow: View {
    var symbol: String?
    let title: String
    var value: String?
    var action: (() -> Void)?
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    private var label: some View {
        // The setting rows' space after the circle, so that the title starts where theirs do.
        HStack(spacing: 10) {
            if let symbol { SiteSettingsRowIcon(symbol: symbol) }
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if let value {
                Text(value).foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .padding(.leading, SiteSettingsMetrics.row.leadingPadding)
        .padding(.trailing, SiteSettingsMetrics.row.trailingPadding + SiteSettingsMetrics.rowBleed)
        .frame(maxWidth: .infinity, minHeight: SiteSettingsMetrics.row.height, alignment: .leading)
    }

    var body: some View {
        if let action {
            Button(action: action) {
                label
                    .modifier(SiteSettingsRowHover(isOn: isHovering && isEnabled))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.archPlain)
            .padding(.horizontal, -SiteSettingsMetrics.rowBleed)
            .opacity(isEnabled ? 1 : 0.4)
            .onHover { isHovering = $0 }
            .accessibilityLabel(title)
        } else {
            label
                .padding(.horizontal, -SiteSettingsMetrics.rowBleed)
                .help(title)
                .accessibilityElement(children: .combine)
        }
    }
}

/// A row's icon: a 13-point medium symbol in secondary color, centered in a column as wide as a setting row's 28-point circle (`SiteSettingsMetrics.rowIconColumn`).
struct SiteSettingsRowIcon: View {
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: SiteSettingsMetrics.rowIconColumn)
            .accessibilityHidden(true)
    }
}

/// A setting row that switches something on and off, as Developer Tools: the row's circle and two lines, On or Off below the name, and a click anywhere on the row switches it.
struct SiteSettingsSwitchRow: View {
    let symbol: String
    let title: String
    var help: String?
    let isOn: Bool
    let toggle: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: toggle) {
            SiteSettingsRowLabel(symbol: symbol, title: title, value: isOn ? localized("On") : localized("Off"), isOn: isOn)
                .modifier(SiteSettingsRowHover(isOn: isHovering))
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
        }
        .buttonStyle(.archPlain)
        .padding(.horizontal, -SiteSettingsMetrics.rowBleed)
        .onHover { isHovering = $0 }
        .help(help ?? "")
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? localized("On") : localized("Off"))
        .accessibilityHint(help ?? "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The tile after the extensions' tiles: a plus that opens the Web Store's front page in a new tab, where a store page's row installs an extension in the tab's Persona.
struct ExtensionAddTile: View {
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: SiteSettingsMetrics.extensionHeight, maxHeight: SiteSettingsMetrics.extensionHeight)
        }
        .buttonStyle(SiteTileStyle(isHovering: isHovering))
        .onHover { isHovering = $0 }
        .help(localized("Opens the Web Store in a new tab to add an extension."))
        .accessibilityLabel(localized("Get Extensions"))
    }
}

/// The extensions' grid, with the add tile last, which scrolls once it passes 260 points. The add tile counts as one of the tiles: as in the sidebar's pinned tabs (`FavoriteGridSlots`), up to four share the row's width equally, so that one alone takes it all, and from five on each keeps a quarter of it and the rest wrap to more rows. `count` is the number of extension tiles `tiles` makes.
struct ExtensionTileGrid<Tiles: View>: View {
    let count: Int
    let add: () -> Void
    @ViewBuilder let tiles: () -> Tiles

    var body: some View {
        // As tall as the tiles up to 260 points; more scroll inside, so that the popover stays on the screen.
        ScrollView { grid }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: SiteSettingsMetrics.extensionsMaxHeight)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var grid: some View {
        let columns = min(count + 1, SiteSettingsMetrics.extensionColumns)
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: SiteSettingsMetrics.tileSpacing), count: columns),
                         alignment: .leading, spacing: SiteSettingsMetrics.tileSpacing) {
            tiles()
            ExtensionAddTile(action: add)
        }
    }
}

/// A part of the popover under its label, as the release's groups had their titles: the label in 11-point semibold secondary text, 4 points above the content and, with the popover's 10-point section spacing, 12 points below what comes before. Extensions and Site Settings use it; the label starts where the settings' circles do.
struct SiteSettingsSection<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: SiteSettingsMetrics.labelSpacing) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, SiteSettingsMetrics.labelInset)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .padding(.top, SiteSettingsMetrics.labelTopRoom)
    }
}

/// An extension's badge: its text in 11-point semibold white with monospaced digits on the system's red, a 16-point circle for one character that grows into a capsule for more. A number past 99 shows as 99+. VoiceOver reads the badge as the tile's value instead.
struct ExtensionBadge: View {
    let text: String

    /// The badge's height, which a 16-point circle with the tile's 8-point corner radius makes concentric with the tile's corner when it sits in it.
    static let height: CGFloat = 16
    /// The ring of the tile's fill around the badge where it meets the icon.
    static let ring: CGFloat = 1.5

    /// What the badge shows: the text, or 99+ for a number past 99.
    static func shown(_ text: String) -> String {
        if let number = Int(text), number > 99 { return "99+" }
        return text
    }

    var body: some View {
        Self.label(Self.shown(text))
            .foregroundStyle(ArchColor.onAccent)
            .background(Capsule().fill(ArchColor.extensionTileBadgeFill))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The badge's outline grown by its ring, which the tile's label cuts out of the icon under the badge.
    static func cutout(_ text: String) -> some View {
        label(shown(text))
            .hidden()
            .background(Capsule().padding(-ring).blendMode(.destinationOut))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private static func label(_ shown: String) -> some View {
        Text(shown)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, shown.count > 1 ? 4 : 0)
            .frame(minWidth: height, minHeight: height, maxHeight: height)
    }

    /// Places the badge with the center of its trailing cap on the icon's top trailing corner, so a longer badge grows over the icon rather than past the tile's edge.
    struct OnIconCorner: ViewModifier {
        func body(content: Content) -> some View {
            content
                .alignmentGuide(.trailing) { $0.width - $0.height / 2 }
                .alignmentGuide(.top) { $0.height / 2 }
        }
    }
}
