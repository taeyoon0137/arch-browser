// The address pill below the sidebar's top row: the page's site, which opens the command palette, the Google account of a Google service page, the Low Power Mode symbol while the mode is on, and the buttons that share the page and open the site settings popover.
import AppKit
import ARCHEngine
import Controls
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

    /// The name of the web extension whose page the tab shows (`extensionName(ofPageAt:in:session:)`), unless an internal page covers it.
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

    /// The style of an internal page's symbol wherever it shows (the page's title, the address pill, the small window, the palette, and the covered tab's sidebar row), and of the symbol before any other page's site: an internal page's own color (`InternalPage.symbolColor`) in a main or small window, and `fallback`, the place's own gray, for any other page and everywhere in a private window.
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
            .buttonStyle(.plain)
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

/// The site settings popover: a header that names the tab's site, then in boxes of rows the current tab's engine with whether AI features may send its pages, where the site opens, whether it may open pop-ups, the actions of its Persona's web extensions, clearing its site's data, and the engine for new tabs (`SiteSettingsParts.swift`). While an internal page or the preview panel covers the tab, it shows only the engine for new tabs, without a header, as in a window without a tab. A click closes the preview before it reaches the button, but a press through VoiceOver leaves the preview open.
struct SiteSettingsView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed for the selected tab's state, which this view reads through the window model.
    @EnvironmentObject private var selectedTabChanges: SelectedTabRelay
    let tab: Tab?
    /// Closes the popover, so that it does not stay over the card it opens.
    var close: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let tab, !windowModel.isSelectedPageCovered {
                SiteSettingsHeader(tab: tab)
                TabEngineSection(session: session, tab: tab)
                if !tab.isPrivate {
                    SiteRulePopoverSection(session: session, tab: tab, close: close)
                    SitePopupsSection(session: session, store: session.sitePermissions, tab: tab)
                }
                if let webExtensions = session.webExtensions(in: tab.personaID) {
                    WebExtensionActionsSection(session: session, webExtensions: webExtensions, tab: tab, close: close)
                }
                // The card that the row opens says what goes, so this sentence is only the row's help.
                SiteSettingsGroup(localized("Site Data")) {
                    SiteSettingsRow(symbol: "trash", title: localized("Clear Site Data\u{2026}"), help: localized("Removes the site\u{2019}s cookies and stored data from both engines and signs you out of it."), role: .destructive, action: {
                        close()
                        windowModel.confirmClearSiteData()
                    })
                    .disabled(!windowModel.canClearSiteData)
                }
            }
            SiteSettingsGroup(localized("New Tabs"), footnote: localized("Tabs that a page opens use that page\u{2019}s engine.")) {
                // The group's title says which tabs. “Engine for New Tabs” would leave the picker no room, so only VoiceOver reads it.
                SiteSettingsRow(symbol: "plus.square.on.square", title: localized("Engine")) {
                    Picker(localized("Engine for New Tabs"), selection: Binding(get: { session.defaultEngine }, set: { session.defaultEngine = $0 })) {
                        ForEach(session.availableEngines, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
        // The address pill's 14-point font reaches the popover. The rows set their own sizes, and the controls take their control size's.
        .font(nil)
        .padding(12)
        .frame(width: 300)
    }
}

/// The This Site group: what becomes of the windows the site's pages open, Block, Ask, or Allow (`PopupPolicy`), as the tab's Persona remembers it in `SitePermissionStore` beside its answers to permission requests, so that Settings ▸ Websites lists and changes it. Ask, the choice without an answer, keeps no answer. It shows only for a web address in a Persona that remembers answers: a private tab's profile and the agent-only Persona's take none, so their sites ask.
struct SitePopupsSection: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var store: SitePermissionStore
    @ObservedObject var tab: Tab

    var body: some View {
        if !tab.isPrivate, tab.personaID != session.agentOnlyPersonaID, let origin = tab.url.flatMap(SitePermissionStore.origin(of:)) {
            SiteSettingsGroup(localized("This Site")) {
                SiteSettingsRow(symbol: "macwindow.on.rectangle", title: localized("Pop-ups"), help: localized("Ask holds windows the site opens without your click or key until you open them. Block opens none.")) {
                    Picker(localized("Pop-ups"), selection: Binding(get: { Self.shownChoice(store.decision(for: .popups, origin: origin, in: tab.personaID)) },
                                                                   set: { store.set($0.decision, for: [.popups], origin: origin, in: tab.personaID) })) {
                        ForEach(PopupPolicy.Choice.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
        }
    }

    /// The choice the picker shows: Ask without an answer.
    static func shownChoice(_ decision: SitePermissionStore.Decision?) -> PopupPolicy.Choice {
        PopupPolicy.Choice(decision)
    }
}

/// The This Tab group. It observes the tab so the picker follows the switch.
struct TabEngineSection: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab

    /// What switching does, or why the tab uses a temporary engine. WebKit gives the app no public way to let a page show notifications: a page's request is refused without asking the app, so Arch cannot tell whether a page asked, and a WebKit tab's note always says so.
    private var note: String {
        let switching = TemporaryEngineLabel.explanation(for: tab) ?? localized("Switching loads the page again in the other engine.")
        return tab.engineKind == .webKit ? switching + " " + localized("Websites can\u{2019}t show notifications in WebKit tabs.") : switching
    }

    var body: some View {
        SiteSettingsGroup(localized("This Tab"), footnote: note) {
            SiteSettingsRow(symbol: "gearshape.2", title: localized("Engine")) {
                Picker(localized("Engine for This Tab"), selection: Binding(get: { tab.engineKind }, set: { session.switchEngine(of: tab, to: $0) })) {
                    ForEach(session.availableEngines, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            if tab.preferredEngine != tab.engineKind {
                SiteSettingsDivider()
                SiteSettingsRow(symbol: "checkmark.circle", title: localized("Keep Using \(tab.engineKind.displayName)"), action: {
                    session.switchEngine(of: tab, to: tab.engineKind)
                })
            }
            if !tab.isPrivate { PageAISiteRow(tab: tab) }
        }
    }
}
