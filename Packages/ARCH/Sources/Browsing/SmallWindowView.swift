// A small window opens for a link from another app while Arch is in the background, a page opened by its page or preview, or an extension's `windows.create`.
// Its top bar holds Persona / Space / page title and the page controls. Below, the page sits over material tinted by the tab's space.
// The window shows one tab. Find, prompt cards, page fullscreen, docked developer tools, reader, agent panel, and address palette work there. Sidebar commands go to the main window.
import ARCHEngine
import Controls
import SwiftUI

/// The contents of a small window; `BrowserWindowController` hosts it.
struct SmallWindowView: View {
    @ObservedObject var session: BrowserSession
    /// The window this view shows. Its subviews read it from the environment.
    @ObservedObject var windowModel: BrowserWindowModel
    @State private var windowButtons = WindowButtonMetrics()

    init(session: BrowserSession, window: BrowserWindowModel) {
        self.session = session
        windowModel = window
    }

    /// The page keeps the main window's margin on its sides and bottom. At the top it leaves below the row's controls the same room the window's top edge leaves above them: the row centers its controls on the window buttons, so the room above them follows where the buttons sit, and the page's top margin follows it too (`SidebarTopRow.topPadding(below:)`). `SmallWindowButtonsPlacement` keeps that room at least half the page margin on both sides, which keeps the small window's bar thin and even.
    private var pageMargins: EdgeInsets {
        EdgeInsets(top: SidebarTopRow.topPadding(below: windowButtons), leading: BrowserWindowView.pageMargin, bottom: BrowserWindowView.pageMargin, trailing: BrowserWindowView.pageMargin)
    }

    /// The window's width, for the trailing column's room.
    @State private var windowWidth: CGFloat = 0

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                if !windowModel.isPageFullscreen, let tab = windowModel.selectedTab {
                    SmallWindowTopRow(session: session, tab: tab, windowButtons: windowButtons)
                        .modifier(SidebarAppearance())
                }
                HStack(spacing: 0) {
                    PageAreaView(session: session, sidebarDrag: nil, margins: pageMargins)
                    if !windowModel.isPageFullscreen {
                        if !windowModel.isPageReaderVisible {
                            AgentPanelColumn(session: session)
                        } else {
                            PageReaderColumn(session: session)
                        }
                    }
                }
            }
            CommandPaletteLayer(session: session)
        }
        .overlay(alignment: .bottom) { SiteRuleToastView(window: windowModel) }
        .overlay { ArchFlightLayer(center: windowModel.downloadFlights) }
        .coordinateSpace(name: BrowserWindowView.coordinateSpace)
        .environmentObject(windowModel)
        .environmentObject(windowModel.selectedTabChanges)
        .background(SpaceBackgroundView())
        .modifier(SpaceThemeModifier(tint: windowModel.isPrivate ? .gray : windowModel.currentSpace.tint, isPrivate: windowModel.isPrivate))
        .background(WindowButtonsReader { windowButtons = $0 })
        // The trailing column takes no more than the window leaves beside the page's least width (`TrailingColumnRoomKey`).
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .environment(\.trailingColumnRoom, windowWidth > 0 ? windowWidth - 3 * BrowserWindowView.pageMargin - PageReaderColumn.pageLeastWidth : .infinity)
        .background(SmallWindowButtonsPlacement())
        .ignoresSafeArea()
        .frame(minWidth: BrowserWindowKind.small.minimumContentSize.width, minHeight: BrowserWindowKind.small.minimumContentSize.height)
    }
}

/// Lowers the small window's traffic light buttons where its compact title bar puts them higher than `minimumCenterY`, so the room above the top row's controls is never less than half the page margin and the page's matching top margin keeps that larger room too. AppKit lays the buttons out again as the window resizes or updates; each time, the buttons go back to `minimumCenterY` and `WindowButtonsReaderView` measures them again. Buttons that sit lower stay where AppKit put them.
private struct SmallWindowButtonsPlacement: NSViewRepresentable {
    /// The buttons' center from the window's top edge at which the room above the row's controls equals the room below them at half the page margin.
    static let minimumCenterY = SidebarTopRow.height / 2 + BrowserWindowView.pageMargin / 2

    func makeNSView(context: Context) -> PlacementView { PlacementView() }

    func updateNSView(_ view: PlacementView, context: Context) {}

    final class PlacementView: NSView {
        private var observers: [NSObjectProtocol] = []

        deinit {
            observers.forEach(NotificationCenter.default.removeObserver)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didUpdateNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in self?.place() })
            }
            DispatchQueue.main.async { [weak self] in self?.place() }
        }

        private func place() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
            guard let close = buttons.first, close.window === window, let titlebar = close.superview else { return }
            let centerY = window.frame.height - close.convert(close.bounds, to: nil).midY
            let shift = (SmallWindowButtonsPlacement.minimumCenterY - centerY).rounded()
            guard shift >= 1 else { return }
            // A title bar too short to hold the lowered buttons keeps them where AppKit put them.
            let lowered = buttons.map { button in
                (button, NSPoint(x: button.frame.minX, y: button.frame.minY + (titlebar.isFlipped ? shift : -shift)))
            }
            guard lowered.allSatisfy({ titlebar.bounds.contains(NSRect(origin: $0.1, size: $0.0.frame.size)) }) else { return }
            lowered.forEach { $0.0.setFrameOrigin($0.1) }
            NotificationCenter.default.post(name: WindowButtonsReaderView.buttonsDidSettleNotification, object: window)
        }
    }
}

/// The small window's controls on the line of the traffic light buttons: Persona / Space / page icon, security indicator and page title, then the page actions. The title opens the palette to edit the address. A tab that shows an internal page is named by the page's title, address, and symbol. In full screen, where the traffic lights hide, the row starts at the page's margin.
private struct SmallWindowTopRow: View {
    @EnvironmentObject private var selectedTabChanges: SelectedTabRelay
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed so that the controls follow navigation within the page.
    @ObservedObject var tab: Tab
    let windowButtons: WindowButtonMetrics
    @State private var pageMenuAnchor = SmallWindowMenuAnchor()

    /// The name of the web extension whose page the tab shows (`AddressPillView.extensionName(ofPageAt:in:session:)`), unless it shows an internal page.
    private var extensionName: String? {
        guard windowModel.internalPage == nil, let url = tab.url else { return nil }
        return AddressPillView.extensionName(ofPageAt: url, in: tab, session: session)
    }

    var body: some View {
        GeometryReader { proxy in
            row(compact: proxy.size.width < 640)
        }
        .frame(height: SidebarTopRow.height + SidebarTopRow.topPadding(below: windowButtons))
    }

    private func row(compact: Bool) -> some View {
        let extensionName = self.extensionName
        let pageTitle = windowModel.internalPage?.tabTitle ?? tab.shownPageTitle
        return HStack(spacing: 4) {
            SmallWindowPlaceMenu(session: session, tab: tab)
                .layoutPriority(1)
            Text("/")
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
                .fixedSize()
                .accessibilityHidden(true)
            Button { windowModel.focusCommandBar() } label: {
                HStack(spacing: 6) {
                    // An internal page shows its own symbol, after this, in place of its file's icon.
                    if windowModel.internalPage == nil {
                        TabIconView(tab: tab)
                            .frame(width: 16, height: 16)
                    }
                    // Keep the security indicator's width stable between pages, as in the address pill.
                    Image(systemName: AddressPillView.symbol(for: tab.url, internalPage: windowModel.internalPage, isExtensionPage: extensionName != nil))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AddressPillView.symbolStyle(internalPage: windowModel.internalPage, isPrivate: windowModel.isPrivate, fallback: .tertiary))
                        .frame(width: 14)
                        .accessibilityHidden(true)
                    Text(pageTitle)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 32, maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 6)
                .frame(height: ArchButtonSize.regular.height)
            }
            // The row's buttons show the same fill under the pointer.
            .buttonStyle(.arch(.label))
            .help(windowModel.internalPage?.address ?? tab.url?.absoluteString ?? "")
            .accessibilityLabel(pageTitle)
            if !compact, !windowModel.isSelectedPageCovered {
                TemporaryEngineLabel(tab: tab)
            }
            Spacer(minLength: 8)
            if !compact {
                HStack(spacing: 4) {
                    SidebarIconButton(symbol: "chevron.left", label: localized("Back"), shortcut: session.menuShortcut("goBack"), action: windowModel.goBack).disabled(!windowModel.canGoBack)
                    SidebarIconButton(symbol: "chevron.right", label: localized("Forward"), shortcut: session.menuShortcut("goForward"), action: windowModel.goForward).disabled(!windowModel.canGoForward)
                    if windowModel.isLoadingPage {
                        SidebarIconButton(symbol: "xmark", label: localized("Stop Loading"), shortcut: session.menuShortcut("stopLoading"), action: windowModel.stopLoading)
                    } else {
                        ReloadButton(windowModel: windowModel, shortcut: session.menuShortcut("reload")).disabled(!windowModel.canReload)
                    }
                }
                .background(SiteControlAnchor(windowModel: windowModel, button: \.navigationButtonsView))
            }
            LibraryButton(session: session, activityOnly: true, isFlightTarget: true)
            LowPowerModeIndicator()
            if compact {
                pageMenu
            } else {
                SidebarIconButton(symbol: "square.and.arrow.up", label: localized("Share"), action: windowModel.shareSelectedPage)
                    .disabled(!windowModel.canShareSelectedPage)
                    .background(SiteControlAnchor(windowModel: windowModel, button: \.shareButtonView))
            }
            SidebarIconButton(symbol: "arrow.up.left.and.arrow.down.right", label: localized("Open in Main Window"), shortcut: session.menuShortcut("moveToMainWindow")) {
                session.moveToMainWindow(windowModel)
            }
        }
        .frame(height: SidebarTopRow.height)
        .padding(.leading, (windowButtons.trailingEdge ?? 0) + BrowserWindowView.pageMargin)
        .padding(.trailing, BrowserWindowView.pageMargin)
        .padding(.top, SidebarTopRow.topPadding(below: windowButtons))
    }

    private var pageMenu: some View {
        Button {
            let menu = NSMenu()
            menu.autoenablesItems = false
            menu.addItem(EngineActionMenuItem(localized("Back"), isEnabled: windowModel.canGoBack, handler: windowModel.goBack))
            menu.addItem(EngineActionMenuItem(localized("Forward"), isEnabled: windowModel.canGoForward, handler: windowModel.goForward))
            if windowModel.isLoadingPage {
                menu.addItem(EngineActionMenuItem(localized("Stop Loading"), handler: windowModel.stopLoading))
            } else {
                menu.addItem(EngineActionMenuItem(localized("Reload"), isEnabled: windowModel.canReload, handler: windowModel.reload))
            }
            menu.addItem(.separator())
            menu.addItem(EngineActionMenuItem(localized("Share"), isEnabled: windowModel.canShareSelectedPage, handler: windowModel.shareSelectedPage))
            if !windowModel.isSelectedPageCovered, let explanation = TemporaryEngineLabel.explanation(for: tab) {
                menu.addItem(.separator())
                menu.addItem(EngineActionMenuItem(explanation, isEnabled: false, handler: {}))
            }
            pageMenuAnchor.show(menu)
        } label: {
            Image(systemName: "ellipsis")
        }
        // The top row's toolbar icon button, as its back and forward buttons are.
        .buttonStyle(.arch(.icon()))
        .background(SmallWindowMenuAnchorView(anchor: pageMenuAnchor))
        .help(localized("Page Actions"))
        .accessibilityLabel(localized("Page Actions"))
        .background(SiteControlAnchor(windowModel: windowModel, button: \.shareButtonView))
        .background(SiteControlAnchor(windowModel: windowModel, button: \.navigationButtonsView))
    }

}

/// The small window always names its own space, even when the default Persona is the only one.
struct SmallWindowIdentity {
    let space: Space
    let personaName: String
    let label: String

    init(space: Space, personas: [Persona]) {
        self.space = space
        personaName = personas.first { $0.id == space.resolvedPersonaID }?.name ?? ""
        label = BrowserSession.displayedPlace(ofPersona: space.resolvedPersonaID, space: space, among: personas)
            ?? (personaName.isEmpty ? space.name : "\(personaName) / \(space.name)")
    }
}

extension BrowserWindowModel {
    var smallWindowIdentity: SmallWindowIdentity {
        SmallWindowIdentity(space: currentSpace, personas: session.personas)
    }
}

/// The identity uses the sidebar space header's typography and tint. Its menu selects any Persona / Space or keeps this site in regular windows.
private struct SmallWindowPlaceMenu: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @ObservedObject var tab: Tab
    @Environment(\.spaceTheme) private var theme
    @State private var menuAnchor = SmallWindowMenuAnchor()

    var body: some View {
        let identity = windowModel.smallWindowIdentity
        Button {
            menuAnchor.show(SmallWindowMenus.places(session: session, window: windowModel, tab: tab))
        } label: {
            HStack(spacing: 8) {
                Image(systemName: identity.space.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.symbolColor(for: identity.space.tint))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(identity.personaName)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(minWidth: min(36, ceil((identity.personaName as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width)), alignment: .leading)
                    Text("/")
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                    Text(identity.space.name)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                .font(.system(size: 13))
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
        }
        .buttonStyle(.arch(.label))
        .background(SmallWindowMenuAnchorView(anchor: menuAnchor))
        .help(identity.label)
        .accessibilityLabel(identity.label)
    }
}

/// Native menu items keep the destination action and checkmark together.
@MainActor enum SmallWindowMenus {
    static func places(session: BrowserSession, window: BrowserWindowModel, tab: Tab) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(EngineActionMenuItem(localized("Always Open This Site in a Regular Window"),
                                         isEnabled: !window.isSelectedPageCovered && RegularWindowSites.host(from: tab.url) != nil) {
            session.alwaysOpenSmallWindowSiteInRegularWindow(window)
        })
        menu.addItem(.separator())
        for space in session.spaces {
            let destination = SmallWindowIdentity(space: space, personas: session.personas)
            let item = EngineActionMenuItem(destination.label) { session.moveSmallWindow(window, toSpace: space.id) }
            item.state = space.id == window.currentSpaceID ? .on : .off
            menu.addItem(item)
        }
        return menu
    }
}

/// The title-bar controls use ordinary buttons to open native menus below their anchors.
@MainActor private final class SmallWindowMenuAnchor {
    weak var view: NSView?

    func show(_ menu: NSMenu) {
        guard let view, view.window != nil else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: view.bounds.minX, y: view.bounds.minY), in: view)
    }
}

private struct SmallWindowMenuAnchorView: NSViewRepresentable {
    let anchor: SmallWindowMenuAnchor

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) { anchor.view = view }

    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
