// The address pill below the sidebar's top row: the page's site, which opens the command palette, the Google account of a Google service page, the Low Power Mode symbol while the mode is on, and the buttons that share the page and open the site settings popover.
import AppKit
import ARCHEngine
import Controls
import Extensions
import SwiftUI

/// Shows the site's host. Clicking it opens the command palette with the full address, or for a new tab when no tab is open. The buttons at its end share the page and open the site settings. While the palette it opened is visible, the whole pill moves toward it and fades out, uncovering its trace in its place (`AddressPillTrace`).
struct AddressPillView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed for the selected tab's state, which this view reads through the window model.
    @EnvironmentObject private var selectedTabChanges: SelectedTabRelay
    /// `nil` when no tab is open.
    let tab: Tab?
    @Environment(\.spaceTheme) private var theme
    @Environment(\.addressPillPull) private var pull
    @State private var isShowingSiteSettings = false

    private var url: URL? { tab?.url }

    /// The name of the web extension whose page the tab shows (`extensionName(ofPageAt:in:session:)`), unless it shows an internal page.
    private var extensionName: String? {
        guard windowModel.internalPage == nil, let tab, let url else { return nil }
        return Self.extensionName(ofPageAt: url, in: tab, session: session)
    }

    /// The internal page's address, the page's site, the name of the extension whose page it is, or the placeholder with no tab open.
    private func host(extensionName: String?) -> String {
        if let page = windowModel.internalPage { return page.address }
        guard let url else { return localized("Search or enter address") }
        return extensionName ?? Self.siteName(of: url)
    }

    /// The name of the web extension in the tab's Persona whose page is at `url` (`BrowserSession.extensionName(ofPageAt:in:)`), which the address pill, the small window, and the tab switcher show in place of the identifier that the page's address has as its host; nil for another page. The pill and the small window put the extension symbol before it in place of the globe (`symbol(for:internalPage:isExtensionPage:)`), and VoiceOver reads it as an extension's page (`accessibilityLabel(ofExtensionPage:)`), so that an extension cannot pass its page off as a website by the name it gives itself. The pill's help and the palette keep the whole address.
    static func extensionName(ofPageAt url: URL, in tab: Tab, session: BrowserSession) -> String? {
        session.extensionName(ofPageAt: url, in: tab.personaID)
    }

    /// What VoiceOver reads for the site of an extension's page.
    static func accessibilityLabel(ofExtensionPage name: String) -> String {
        localized("\(name), extension page")
    }

    /// The page's site as the address pill and the small window show it: its host without `www.`, a local file's name, or the whole address of a page without a host, such as `about:blank`.
    static func siteName(of url: URL) -> String {
        if url.isFileURL { return url.lastPathComponent }
        guard let host = url.host, !host.isEmpty else { return url.absoluteString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The symbol before a page's site, in the address pill and the small window: the internal page's, a search with no page, a file, a web extension's page, whose site is the extension's name (`extensionName(ofPageAt:in:session:)`), or the connection, secure or not.
    static func symbol(for url: URL?, internalPage: InternalPage?, isExtensionPage: Bool = false) -> String {
        if let internalPage { return internalPage.symbol }
        guard let url else { return "magnifyingglass" }
        if url.isFileURL { return "doc" }
        if isExtensionPage { return "puzzlepiece.extension" }
        return url.scheme == "https" ? "lock.fill" : "globe"
    }

    /// The style of an internal page's symbol wherever it shows (the address pill, the small window, the palette, and the tab's sidebar row), and of the symbol before any other page's site: an internal page's own color (`InternalPage.symbolColor`) in a main or small window, and `fallback`, the place's own gray, for any other page and everywhere in a private window.
    static func symbolStyle(internalPage: InternalPage?, isPrivate: Bool, fallback: HierarchicalShapeStyle) -> AnyShapeStyle {
        if let internalPage, !isPrivate { return AnyShapeStyle(internalPage.symbolColor) }
        return AnyShapeStyle(fallback)
    }

    var body: some View {
        let extensionName = self.extensionName
        let host = self.host(extensionName: extensionName)
        let pageLabel = extensionName.map(Self.accessibilityLabel(ofExtensionPage:)) ?? host
        HStack(spacing: 0) {
            Button(action: { windowModel.focusCommandBar(from: .addressPill) }) {
                // The symbol takes the tab rows' icon column, so the host starts where their titles do, whichever symbol shows.
                HStack(spacing: 8) {
                    Image(systemName: Self.symbol(for: url, internalPage: windowModel.internalPage, isExtensionPage: extensionName != nil))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Self.symbolStyle(internalPage: windowModel.internalPage, isPrivate: windowModel.isPrivate, fallback: .tertiary))
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    Text(host)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .foregroundStyle(url == nil && windowModel.internalPage == nil ? .secondary : .primary)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.archPlain)
            .help(windowModel.internalPage?.address ?? url?.absoluteString ?? "")
            .accessibilityLabel(pageLabel.isEmpty ? localized("Edit Address") : localized("Edit Address, \(pageLabel)"))
            if let tab, !windowModel.isSelectedPageCovered {
                TemporaryEngineLabel(tab: tab)
            }
            LowPowerModeIndicator()
            SidebarIconButton(symbol: "square.and.arrow.up", label: localized("Share"), action: windowModel.shareSelectedPage)
                .disabled(!windowModel.canShareSelectedPage)
                .background(SiteControlAnchor(windowModel: windowModel, button: \.shareButtonView))
            SidebarIconButton(symbol: "slider.horizontal.3", label: localized("Site Settings")) { isShowingSiteSettings.toggle() }
                .background(SiteControlAnchor(windowModel: windowModel, button: \.siteSettingsButtonView))
                .padding(.trailing, 4)
                // The popover has its own background, so it draws in the window's appearance, not the one the sidebar may take for a strong tint, which a popover on the button itself would inherit.
                .background(Color.clear
                    .popover(isPresented: $isShowingSiteSettings, arrowEdge: .bottom) {
                        SiteSettingsView(session: session, tab: tab) { isShowingSiteSettings = false }
                    }
                    .environment(\.colorScheme, theme.colorScheme))
        }
        .font(.system(size: 14))
        // Arch's large field, as the sidebar's search fields are. The pill opens the command bar instead of taking the focus, so it draws no ring.
        .archFieldChrome(size: .large, isFocused: false)
        .offset(pull)
        .opacity(pull == .zero ? 1 : 0)
        // Outside the motion, so the trace and the frame stay where the pill rests.
        .background(AddressPillTrace(pull: pull))
        .background(GeometryReader { proxy in
            Color.clear.preference(key: AddressPillFrameKey.self, value: proxy.frame(in: .named(BrowserWindowView.coordinateSpace)))
        })
    }
}

/// The trace that the address bar leaves in its place while it has moved toward the palette it opened: the bar's shape in the placeholder fill (`ArchColor.placeholderFill`). It is in place from the bar's first frame away: the moving bar uncovers it, and where the bar still covers it, it shows as the bar fades out (`AddressPillTraceReveal`). The returning bar covers it again in the same way until it lands. The bar's fill is translucent, so a whole trace under the landing bar would brighten it and then drop away.
struct AddressPillTrace: View {
    /// How far the pill has moved (`addressPillPull`).
    let pull: CGSize
    @Environment(\.spaceTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fill = ArchColor.placeholderFill(in: colorScheme, isPrivate: theme.isPrivate)
        ZStack {
            AddressPillTraceShape(pull: pull, part: .uncovered).fill(fill)
            AddressPillTraceShape(pull: pull, part: .covered).fill(fill).modifier(AddressPillTraceReveal(pull: pull))
        }
        .transaction { if reduceMotion { $0.animation = nil } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Shows the part of the trace that the address bar still covers as the bar fades. The bar's opacity and its move share one animation, whose curve does not overshoot, so at each frame the bar has faded by the share of its way it has moved; this part shows by that share.
struct AddressPillTraceReveal: ViewModifier, Animatable {
    var pull: CGSize

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(pull.width, pull.height) }
        set { pull = CGSize(width: newValue.first, height: newValue.second) }
    }

    func body(content: Content) -> some View {
        let share = (pull.width * pull.width + pull.height * pull.height).squareRoot() / PaletteMotion.distance
        content.opacity(min(max(share, 0), 1))
    }
}

/// A part of the trace's outline, the pill's rounded rectangle in its place: what the pill, moved by `pull`, has uncovered, or what it still covers. The pull is what animates, so the parts follow the pill in every frame.
struct AddressPillTraceShape: Shape {
    enum Part { case uncovered, covered }

    /// How far the pill has moved.
    var pull: CGSize
    let part: Part

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(pull.width, pull.height) }
        set { pull = CGSize(width: newValue.first, height: newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        guard pull != .zero else { return Path() }
        let pill = RoundedRectangle(cornerRadius: ArchFieldSize.large.cornerRadius, style: .continuous)
        let place = pill.path(in: rect), moved = pill.path(in: rect.offsetBy(dx: pull.width, dy: pull.height))
        return part == .uncovered ? place.subtracting(moved) : place.intersection(moved)
    }
}

/// The address bar names the current renderer while the tab's saved engine is unavailable.
struct TemporaryEngineLabel: View {
    @ObservedObject var tab: Tab

    static func explanation(for tab: Tab) -> String? {
        guard tab.isLoaded, tab.engineKind != tab.preferredEngine else { return nil }
        return localized("This tab is temporarily using \(tab.engineKind.displayName) because its saved engine, \(tab.preferredEngine.displayName), was unavailable.")
    }

    var body: some View {
        if let explanation = Self.explanation(for: tab) {
            Text(tab.engineKind.displayName)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize()
                .help(explanation)
                .accessibilityLabel(explanation)
        }
    }
}

/// Marks one of the address pill's buttons for what points at it: the share button for the share picker, and the site settings button for web extensions' popups. The docked sidebar and the floating card each have one of each; the one that joined the window last is the one on screen.
struct SiteControlAnchor: NSViewRepresentable {
    let windowModel: BrowserWindowModel
    /// Where the window keeps the button.
    let button: ReferenceWritableKeyPath<BrowserWindowModel, NSView?>

    func makeNSView(context: Context) -> AnchorView { AnchorView(button: button) }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.windowModel = windowModel
    }

    /// The empty view that registers itself in the window model, at `button`, as it joins a window, so that the share picker and extensions' popups point at it.
    final class AnchorView: NSView {
        private let button: ReferenceWritableKeyPath<BrowserWindowModel, NSView?>

        init(button: ReferenceWritableKeyPath<BrowserWindowModel, NSView?>) {
            self.button = button
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            return nil
        }

        // Only joining the window registers the view, so an update of the other anchor does not take over.
        weak var windowModel: BrowserWindowModel? {
            didSet { if oldValue == nil, window != nil { windowModel?[keyPath: button] = self } }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { windowModel?[keyPath: button] = self }
        }

        // Clicks go to the button above it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// The system share picker for one page. Its preview shows the page's title and icon, and services that take a subject, such as Mail, get the title.
final class PageSharePicker: NSObject, NSSharingServicePickerDelegate {
    private let picker: NSSharingServicePicker
    private let title: String

    init(url: URL, title: String, icon: NSImage?) {
        self.title = title
        picker = NSSharingServicePicker(items: [NSPreviewRepresentingActivityItem(item: url as NSURL, title: title, image: nil, icon: icon)])
        super.init()
        picker.delegate = self
    }

    func show(relativeTo rect: NSRect, of view: NSView, preferredEdge: NSRectEdge) {
        picker.show(relativeTo: rect, of: view, preferredEdge: preferredEdge)
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        service?.subject = title
    }
}

/// The address pill's frame in the window, from which `BrowserWindowView` sends out the palette the pill opens.
struct AddressPillFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}

/// The site settings popover (`SiteSettingsParts.swift`), from top to bottom: icon tiles for the page's main actions, Save Page As…, Capture, Capture Full Page, and Site Settings, which opens the site's page in Settings; under an Extensions label, the actions of the Persona's web extensions as tiles that share their rows as pinned tabs do, ending with a tile that opens the Web Store, with the Web Store's row on a store page; and, under a Site Settings label, This Site's settings as rows with an icon that show their current choice and open a menu of the choices (the tab's engine, which Persona / Space the site always opens in, its pop-ups, and AI on it), a Keep Using row under the engine while the tab runs a temporary engine, with Compatibility Mode, which shows the site without Arch's engine defaults, and Developer Tools as switches. What a setting does is its tooltip or a note inside its menu. An internal page shows the same parts as any page, whose actions it cannot take dimmed or left out: it has no site whose settings or pop-ups to show. While the preview panel covers the tab, the popover shows only the engine for new tabs, as in a window without a tab. A click closes the preview before it reaches the button, but a press through VoiceOver leaves the preview open.
struct SiteSettingsView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed for the selected tab's state, which this view reads through the window model.
    @EnvironmentObject private var selectedTabChanges: SelectedTabRelay
    let tab: Tab?
    /// Closes the popover, so that it does not stay over the card it opens.
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: SiteSettingsMetrics.sectionSpacing) {
            if let tab, !windowModel.isSelectedPageCovered {
                SiteQuickActions(session: session, tab: tab, close: close)
                SiteSettingsSection(title: localized("Extensions")) {
                    if let webExtensions = session.webExtensions(in: tab.personaID) {
                        WebExtensionActionsSection(session: session, webExtensions: webExtensions, tab: tab, close: close)
                    } else {
                        ExtensionTileGrid(count: 0, add: {
                            close()
                            windowModel.openTab(url: WebStore.homeURL)
                        }) { EmptyView() }
                    }
                }
                SiteSettingsSection(title: localized("Site Settings")) {
                    VStack(alignment: .leading, spacing: 0) {
                        TabEngineRow(session: session, tab: tab)
                        if !tab.isPrivate {
                            SiteRulePopoverRow(session: session, tab: tab)
                            SitePopupsRow(session: session, store: session.sitePermissions, tab: tab)
                            PageAISiteRow(tab: tab)
                        }
                        if EngineDefaultStyles.isOn(in: session.userDefaults), let url = tab.url, EngineDefaultsCompatibility.host(of: url) != nil {
                            CompatibilityModeRow(session: session, url: url)
                        }
                        if windowModel.canShowDeveloperTools {
                            DeveloperToolsRow()
                        }
                    }
                }
            } else {
                SiteSettingsMenuRow(engine: session.defaultEngine, title: localized("Engine for New Tabs"), value: session.defaultEngine.displayName, isOn: false,
                                    help: localized("Tabs that a page opens use that page\u{2019}s engine.")) {
                    NewTabEnginePicker(session: session)
                }
            }
        }
        // The address pill's 14-point font reaches the popover. The parts set their own sizes.
        .font(nil)
        .padding(SiteSettingsMetrics.inset)
        .frame(width: SiteSettingsMetrics.width)
    }
}

/// The popover's first row: the page's main actions as four tiles of equal width, each of which closes the popover, in this order: Save Page As…, Capture, Capture Full Page, and Site Settings. Save Page As… saves the page as File ▸ Save Page As… does; Capture saves the visible part of the page and Capture Full Page the whole page, as View ▸ Capture Viewport and Capture Full Page do on both engines; Site Settings opens Settings ▸ Websites at the site in the tab's Persona, and is dimmed where the Persona keeps no answers for the address.
struct SiteQuickActions: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let close: () -> Void

    var body: some View {
        let origin = SitePopupsRow.origin(of: tab, in: session)
        HStack(spacing: SiteSettingsMetrics.tileSpacing) {
            SiteActionTile(symbol: "arrow.down.document", title: localized("Save Page As\u{2026}"), help: localized("Saves the page to a file.")) {
                close()
                windowModel.savePageAs()
            }
            .disabled(!windowModel.canSavePageAs)
            SiteActionTile(symbol: "camera.viewfinder", title: localized("Capture Viewport"), help: localized("Saves the visible part of the page as a picture.")) {
                close()
                windowModel.captureViewport()
            }
            .disabled(!windowModel.canCapture)
            SiteActionTile(symbol: "doc.viewfinder", title: localized("Capture Full Page"), help: localized("Saves the whole page as a picture, including the parts out of view.")) {
                close()
                windowModel.captureFullPage()
            }
            .disabled(!windowModel.canCapture)
            SiteActionTile(symbol: "gearshape", title: localized("Site Settings"), help: localized("Opens this site\u{2019}s settings in Settings \u{25B8} Websites."), symbolSize: SiteSettingsMetrics.gearSymbolSize) {
                close()
                if let origin { session.showWebsiteSettings?(tab.personaID, origin) }
            }
            .disabled(origin == nil || session.showWebsiteSettings == nil)
        }
    }
}

/// The Compatibility Mode row, above Developer Tools: a click turns off Arch's engine defaults for the site, the system font for the page's default text and the system look of Chromium's form controls, so that the site shows as the engine draws it, and turns them back on (`EngineDefaultsCompatibility`). It shows for a web page while the engine defaults are on.
struct CompatibilityModeRow: View {
    let session: BrowserSession
    let url: URL
    @State private var isOn = false

    var body: some View {
        // The palette in either state; the circle's on fill tells them apart.
        SiteSettingsSwitchRow(symbol: "paintpalette", title: localized("Compatibility Mode"),
                              help: localized("Shows this site as the engine draws it, without Arch\u{2019}s default styles."), isOn: isOn) {
            session.setCompatibilityMode(!isOn, for: url)
            isOn = EngineDefaultsCompatibility.isOn(for: url, in: session.userDefaults)
        }
        .onAppear { isOn = EngineDefaultsCompatibility.isOn(for: url, in: session.userDefaults) }
    }
}

/// The Developer Tools row: a switch that opens or closes the selected tab's developer tools beside the page, as Developer ▸ Show Developer Tools does. The popover shows it only where the tab's engine offers them: Chromium tabs, and WebKit tabs while the inspector's private API is on in `flags://`.
struct DeveloperToolsRow: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @State private var isOn = false

    var body: some View {
        SiteSettingsSwitchRow(symbol: "hammer.fill", title: localized("Developer Tools"),
                              help: localized("Shows this tab\u{2019}s developer tools beside the page."), isOn: isOn) {
            windowModel.toggleDeveloperTools()
            isOn = windowModel.isShowingDeveloperTools
        }
        .onAppear { isOn = windowModel.isShowingDeveloperTools }
    }
}

/// The choice of the engine for new tabs, as checked items of a menu.
struct NewTabEnginePicker: View {
    @ObservedObject var session: BrowserSession

    var body: some View {
        Picker(localized("Engine for New Tabs"), selection: Binding(get: { session.defaultEngine }, set: { session.defaultEngine = $0 })) {
            ForEach(session.availableEngines, id: \.self) { Text($0.displayName).tag($0) }
        }
        .pickerStyle(.inline)
        // The row names the choice, so the menu starts with the choices.
        .labelsHidden()
    }
}

/// The Pop-ups row: what becomes of the windows the site's pages open, Block, Ask, or Allow (`PopupPolicy`), as the tab's Persona remembers it in `SitePermissionStore` beside its answers to permission requests, so that Settings ▸ Websites lists and changes it. Ask, the choice without an answer, keeps no answer. It shows only for a web address in a Persona that remembers answers: a private tab's profile and the agent-only Persona's take none, so their sites ask.
struct SitePopupsRow: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var store: SitePermissionStore
    @ObservedObject var tab: Tab

    /// The origin whose answers the tab's Persona remembers, or nil where none are kept.
    static func origin(of tab: Tab, in session: BrowserSession) -> String? {
        guard !tab.isPrivate, tab.personaID != session.agentOnlyPersonaID else { return nil }
        return tab.url.flatMap(SitePermissionStore.origin(of:))
    }

    var body: some View {
        if let origin = Self.origin(of: tab, in: session) {
            let choice = Self.shownChoice(store.decision(for: .popups, origin: origin, in: tab.personaID))
            SiteSettingsMenuRow(symbol: "macwindow.on.rectangle", title: localized("Pop-ups"), value: choice.title, isOn: choice == .allow,
                                help: localized("Ask holds windows the site opens without your click or key until you open them. Block opens none.")) {
                Picker(localized("Pop-ups"), selection: Binding(get: { choice }, set: { store.set($0.decision, for: [.popups], origin: origin, in: tab.personaID) })) {
                    ForEach(PopupPolicy.Choice.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                // The row names the choice, so the menu starts with the choices.
                .labelsHidden()
            }
        }
    }

    /// The choice the row shows: Ask without an answer.
    static func shownChoice(_ decision: SitePermissionStore.Decision?) -> PopupPolicy.Choice {
        PopupPolicy.Choice(decision)
    }
}

/// The engine row for this tab. It observes the tab so the row follows the switch. While the tab uses a temporary engine, a Keep Using row under it keeps it.
struct TabEngineRow: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab

    /// What switching does, or why the tab uses a temporary engine. WebKit gives the app no public way to let a page show notifications: a page's request is refused without asking the app, so Arch cannot tell whether a page asked, and a WebKit tab's note always says so.
    static func note(for tab: Tab) -> String {
        let switching = TemporaryEngineLabel.explanation(for: tab) ?? localized("Switching loads the page again in the other engine.")
        return tab.engineKind == .webKit ? switching + " " + localized("Websites can\u{2019}t show notifications in WebKit tabs.") : switching
    }

    var body: some View {
        // On while the tab's engine differs from the engine for new tabs, as other settings are on away from their defaults.
        SiteSettingsMenuRow(engine: tab.engineKind, title: localized("Engine"), value: tab.engineKind.displayName, isOn: tab.engineKind != session.defaultEngine, help: Self.note(for: tab)) {
            Picker(localized("Engine for This Tab"), selection: Binding(get: { tab.engineKind }, set: { session.switchEngine(of: tab, to: $0) })) {
                ForEach(session.availableEngines, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.inline)
            // The row names the choice, so the menu starts with the choices.
            .labelsHidden()
        }
        if tab.preferredEngine != tab.engineKind {
            SiteSettingsActionRow(symbol: "checkmark.circle", title: localized("Keep Using \(tab.engineKind.displayName)"), action: {
                session.switchEngine(of: tab, to: tab.engineKind)
            })
        }
    }
}
