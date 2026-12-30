// The sidebar frame holds its column, top navigation row, space-page swipe, trailing resize handle, control fills, and shared environment values.
// The library pushes the column aside. `BrowserWindowView` places the sidebar in a window, docked or floating as a card.
import AppKit
import Controls
import SwiftUI

/// The opacity of the icon and title of a sidebar item whose page is not open, so open pages stand out: a tab without its page, as one restored from the last session before a window shows it or one unloaded since (bookmark rules 4 and 5), and a favorite without an open page.
enum SidebarDimming {
    static let unopened = 0.5
}

/// The sidebar of a main window: the top row, the space pages, and the bottom bar, with the library beside them. `BrowserWindowView` places it.
struct SidebarView: View {
    static let defaultWidth: CGFloat = 250
    /// The top row needs about 231 points: the window buttons end 79 points in, and its four buttons, gaps, spacer, and trailing inset take 140 more inside the margins.
    static let minWidth: CGFloat = 240
    /// Leaves the page at least as wide as the sidebar in the smallest window.
    static let maxWidth: CGFloat = 400
    static let widthKey = "ARCHSidebarWidth"
    static func clampedWidth(_ width: Double) -> CGFloat { min(max(CGFloat(width), minWidth), maxWidth) }
    /// The margin between the sidebar's edges and its controls.
    static let inset: CGFloat = 6
    /// The space between the sidebar's rows, such as below the top row and above the bottom bar, which the library and the line beside it repeat.
    static let rowSpacing: CGFloat = 8
    /// The margin below the bottom bar.
    static let bottomMargin: CGFloat = 10
    /// Spring of the sidebar's moves: the space pages after a swipe or a change of space, the sidebar sliding in or out, docked or as a card, the library, the page reader, and the window buttons' slide.
    static let pageSpring = Animation.spring(response: 0.35, dampingFraction: 0.88)
    /// How long a move with `pageSpring` takes to come to rest, for a change that waits until the move ends, such as the card giving way to the docked sidebar. Change it with the spring's response.
    static let pageSpringSettleDelay: TimeInterval = 0.4

    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let windowButtons: WindowButtonMetrics
    /// Handles a swipe past the first space to open the library.
    var librarySwipe: SidebarSwipeHandlers?
    @Environment(\.sidebarWidth) private var width
    /// How far the space pages follow the fingers during a swipe, in points.
    @State private var swipeTranslation: CGFloat = 0
    @State private var swipePassesHalfway = false
    @State private var swipeFeedback = SidebarHoverDelay<Bool>()
    /// Set while a swipe moves the library instead of the space pages.
    @State private var isSwipingLibrary = false
    @State private var headerHeight: CGFloat = 0
    /// Set from a swipe's end or another change of space until the pages' spring comes to rest. With a swipe's travel, it tells the space pages that they move (`isSpacePageMoving`).
    @State private var isPageSettling = false
    @State private var pageSettleGeneration = 0

    /// Marks the pages as moving until their spring comes to rest, from the latest change.
    private func pagesStartSettling() {
        isPageSettling = true
        pageSettleGeneration &+= 1
        let generation = pageSettleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.pageSpringSettleDelay) {
            if pageSettleGeneration == generation { isPageSettling = false }
        }
    }

    /// Reserve the measured header, a space-content region, and the bottom controls within the parent's allocation.
    private func mediaHeightLimit(in availableHeight: CGFloat) -> CGFloat {
        max(0, availableHeight - headerHeight - 36 - 6 - SidebarBottomBar.height - Self.bottomMargin - 4 * Self.rowSpacing)
    }

    private var currentIndex: Int {
        session.spaces.firstIndex { $0.id == windowModel.currentSpaceID } ?? 0
    }

    /// Limits a swipe to one page and resists past the first and last spaces.
    private func pageTranslation(for travel: CGFloat) -> CGFloat {
        let hasPage = travel > 0 ? currentIndex > 0 : currentIndex < session.spaces.count - 1
        return hasPage ? max(-width, min(width, travel)) : travel / 4
    }

    private func swipeChanged(_ travel: CGFloat) {
        guard !windowModel.isLibraryVisible else { return }
        if let librarySwipe, isSwipingLibrary || (currentIndex == 0 && travel > 0) {
            isSwipingLibrary = true
            swipeFeedback.cancel()
            swipeTranslation = 0
            windowModel.spaceSwipe.blend = nil
            librarySwipe.changed(travel)
            return
        }
        swipeTranslation = pageTranslation(for: travel)
        // The neighbor the fingers move toward gets its page ready under the shown one, so that the switch at the end uncovers a page its engine has already drawn.
        let neighbor = swipeTranslation < 0 ? currentIndex + 1 : swipeTranslation > 0 ? currentIndex - 1 : currentIndex
        let neighborID = neighbor != currentIndex && session.spaces.indices.contains(neighbor) ? session.spaces[neighbor].id : nil
        windowModel.prepareStandby(forSpace: neighborID)
        // The window's colors move with the pages and the symbols in the bottom bar.
        windowModel.spaceSwipe.blend = neighborID.map { SpaceSwipe.Blend(from: windowModel.currentSpaceID, to: $0, share: width > 0 ? min(1, abs(swipeTranslation) / width) : 0) }
        let threshold = width / 2 + (swipePassesHalfway ? -6 : 6)
        let passesHalfway = abs(swipeTranslation) > threshold
        guard passesHalfway != swipePassesHalfway else { swipeFeedback.cancel(); return }
        swipeFeedback.offer(passesHalfway) {
            swipePassesHalfway = passesHalfway
            SidebarHaptics.alignment()
        }
    }

    /// Moves to the neighboring space when the swipe went far or fast enough, otherwise returns to the current one.
    private func swipeEnded(_ travel: CGFloat, velocity: CGFloat) {
        swipeFeedback.cancel()
        if isSwipingLibrary, let librarySwipe {
            isSwipingLibrary = false
            windowModel.prepareStandby(forSpace: nil)
            librarySwipe.ended(travel, velocity)
            return
        }
        // The library may have opened during the swipe; the pages go back to rest behind it.
        guard !windowModel.isLibraryVisible else {
            swipeTranslation = 0
            windowModel.spaceSwipe.blend = nil
            swipePassesHalfway = false
            windowModel.prepareStandby(forSpace: nil)
            return
        }
        let translation = pageTranslation(for: travel)
        let isFling = abs(velocity) > 300
        var target = currentIndex
        if translation < 0, translation < -width * 0.3 || (isFling && velocity < 0), currentIndex < session.spaces.count - 1 {
            target += 1
        } else if translation > 0, translation > width * 0.3 || (isFling && velocity > 0), currentIndex > 0 {
            target -= 1
        }
        swipePassesHalfway = false
        pagesStartSettling()
        defer { windowModel.prepareStandby(forSpace: nil) }
        // The space changes outside the spring, as it does from the bar: the page area shows the new space's tab in one step instead of laying out its web view through the spring, while the pages, the bar, and the tint keep their own animations of the change.
        if target != currentIndex { windowModel.switchToSpace(session.spaces[target].id) }
        withAnimation(Self.pageSpring) {
            swipeTranslation = 0
            windowModel.spaceSwipe.blend = nil
        }
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                // Swipes over the bottom bar stay with it, so its symbols can scroll when there are many.
                VStack(alignment: .leading, spacing: Self.rowSpacing) {
                    VStack(alignment: .leading, spacing: Self.rowSpacing) {
                        if let tab = windowModel.selectedTab {
                            SelectedTabHeaderView(session: session, tab: tab, windowButtons: windowButtons)
                        } else {
                            // Without a tab the controls stay in place; the address pill opens a new tab.
                            SidebarTopRow(windowButtons: windowButtons)
                            AddressPillView(session: session, tab: nil)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { headerHeight = $0 }
                    if windowModel.isPrivate {
                        privateTabs
                    } else {
                        // Persona groups and their space pages reach the sidebar's edges.
                        SidebarSpaceContent(session: session, translation: swipeTranslation)
                            .environment(\.isSpacePageMoving, swipeTranslation != 0 || isPageSettling)
                            .onChange(of: windowModel.currentSpaceID) { pagesStartSettling() }
                            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                            .padding(.top, 6)
                            .clipped()
                            .padding(.horizontal, -Self.inset)
                            .modifier(SidebarDropTarget())
                    }
                }
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                // The swipe area reaches the sidebar's edges and the gap above the bar. Disable it when the library pushes the sidebar aside, as it then extends over the page.
                .background(SpaceSwipeView(isEnabled: !windowModel.isPrivate && !windowModel.isLibraryVisible, onChange: swipeChanged, onEnd: swipeEnded).padding(.horizontal, -Self.inset).padding(.bottom, -Self.rowSpacing))
                if !windowModel.isPrivate {
                    if let nowPlaying = session.nowPlaying {
                        SidebarMediaStackView(session: session, nowPlaying: nowPlaying, maximumHeight: mediaHeightLimit(in: geometry.size.height))
                    }
                    if let agents = session.agents {
                        PluginFullControlIndicator(agents: agents)
                    }
                    if let update = session.readyUpdate {
                        SidebarUpdateButton(update: update)
                    }
                    SidebarBottomBar(session: session, pageTranslation: width > 0 ? swipeTranslation / width : 0)
                }
            }
            .padding(.horizontal, Self.inset)
            .padding(.bottom, Self.bottomMargin)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .scrollIndicators(.never)
        .contextMenu {
            if !windowModel.isPrivate { RemoteTabsToggle(session: session) }
        }
        // Opening or closing the library by menu or shortcut releases it from any current swipe.
        .onChange(of: windowModel.isLibraryVisible) {
            isSwipingLibrary = false
            swipeFeedback.cancel()
            swipePassesHalfway = false
        }
        .onDisappear {
            swipeFeedback.cancel()
            windowModel.spaceSwipe.blend = nil
        }
    }

    /// Private windows have one flat list of their own tabs, without Persona content or drop targets, below the items of the plugins the user allows in private windows, whose sidebar panel takes the list's place while it shows. The window's session stands in for its space (`BrowserWindowModel.currentSpaceID`).
    private var privateTabs: some View {
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            HStack(spacing: 8) {
                Text(Image(systemName: "eye.slash"))
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(localized("Private Browsing"))
                    .lineLimit(1)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(SpaceTheme.PrivatePalette.tertiary.color)
            .padding(.vertical, 4)
            .padding(.leading, 5)
            .padding(.trailing, 6)
            .background(SpaceTheme.PrivatePalette.badgeFill, in: Capsule())
            .padding(.horizontal, 5)
            if let panel = windowModel.sidebarPanel, panel.spaceID == windowModel.currentSpaceID {
                GeometryReader { proxy in
                    ScrollView {
                        SidebarPluginPanelContent(panel: panel, windowModel: windowModel)
                            .frame(height: max(320, proxy.size.height))
                    }
                    .scrollIndicators(.never)
                }
            } else {
                PluginSidebarItemsView(plugins: windowModel.plugins, spaceID: windowModel.currentSpaceID)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(windowModel.privateTabs) { tab in
                            TabRowView(session: session, tab: tab)
                        }
                        NewTabButton(action: { windowModel.showCommandPalette(.newTab, from: .sidebar) })
                    }
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.top, 6)
    }
}

/// Each Persona shares one grid across its space pages. The grid stays fixed within that group and moves with the pages when another Persona comes into view.
struct SidebarSpaceContent: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @EnvironmentObject private var sidebarDrag: SidebarDragState
    @Environment(\.sidebarWidth) private var width
    let translation: CGFloat

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.frame(in: .named(BrowserWindowView.coordinateSpace))
            let index = session.spaces.firstIndex { $0.id == windowModel.currentSpaceID } ?? 0
            let position = CGFloat(index) * width - translation
            HStack(alignment: .top, spacing: 0) {
                ForEach(session.personas) { persona in
                    let spaces = session.spaces(in: persona.id)
                    let start = session.spaces.firstIndex { $0.resolvedPersonaID == persona.id } ?? 0
                    let isCurrentPersona = persona.id == windowModel.personaID
                    let favorites = session.favorites(in: persona.id)
                    let hidesLastTile = !sidebarDrag.isSettling && favorites.count == 1
                        && sidebarDrag.item == .favorite(favorites[0].id) && sidebarDrag.favoriteGap == nil
                    VStack(alignment: .leading, spacing: 0) {
                        if let first = spaces.first {
                            FavoritesGridView(session: session, personaID: persona.id,
                                              spaceID: isCurrentPersona ? windowModel.currentSpaceID : first.id,
                                              viewport: isCurrentPersona ? viewport : .zero, availableHeight: proxy.size.height)
                                .padding(.horizontal, SidebarView.inset)
                                .padding(.bottom, favorites.isEmpty || hidesLastTile ? 0 : FavoriteTileLayout.gridHeaderSpacing + SidebarView.rowSpacing)
                                .frame(width: width)
                                // Follow the visible space within this Persona, stopping at either end of its group.
                                .modifier(PersonaGridOffset(position: position, start: CGFloat(start) * width, travel: CGFloat(max(0, spaces.count - 1)) * width))
                                .allowsHitTesting(isCurrentPersona)
                                .accessibilityHidden(while: !isCurrentPersona)
                        }
                        GeometryReader { page in
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(spaces) { space in
                                    let isCurrent = space.id == windowModel.currentSpaceID
                                    SpaceTabsView(session: session, space: space, pageHeight: page.size.height)
                                        .frame(width: width, alignment: .topLeading)
                                        // Clipping alone does not keep offscreen pages from receiving clicks or accessibility actions.
                                        .allowsHitTesting(isCurrent)
                                        .accessibilityElement(children: isCurrent ? .contain : .ignore)
                                        .accessibilityHidden(while: !isCurrent)
                                }
                            }
                        }
                    }
                    .animation(SidebarDragState.motion, value: session.favorites(in: persona.id).map(\.id))
                    .frame(width: CGFloat(spaces.count) * width, alignment: .leading)
                }
            }
            .onPreferenceChange(FavoriteBarFramesKey.self) { sidebarDrag.favoriteBarFrames = $0 }
            // Resolve the page translation once, above the header and the two independently scrolling lists.
            .geometryGroup()
            .offset(x: -position)
            .frame(width: width, alignment: .leading)
            .frame(maxHeight: .infinity, alignment: .top)
            // Clip the other spaces' pages at the sides and the bottom, and leave room above for the prompt mark that a top-row tile carries on its corner.
            .mask(Rectangle().padding(.top, -FavoriteTileLayout.cornerMarkOverhang))
            // A change of space moves every part of the pages as one, by the pages' spring. The same change also changes the selected tab, which the rows, the lists' heights, and the grid animate with their own `animation(_:value:)` springs; disabling those for this change keeps the grid, the header, each list's scroll view, and its rows from reaching their places by different curves while the pages move.
            // A change that already arrives with animations disabled stays unanimated, as it did under `animation(_:value:)`.
            .transaction(value: windowModel.currentSpaceID) { transaction in
                guard !transaction.disablesAnimations else { return }
                transaction.animation = SidebarView.pageSpring
                transaction.disablesAnimations = true
            }
        }
    }
}

/// Clamp the animated page position so a multi-space switch keeps the grid fixed until the viewport reaches its Persona's edge.
private struct PersonaGridOffset: GeometryEffect {
    var position: CGFloat
    let start: CGFloat
    let travel: CGFloat

    var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: min(max(0, position - start), travel), y: 0))
    }
}

/// Receives a swipe from the sidebar: travel while the fingers move, then travel and velocity when they lift.
struct SidebarSwipeHandlers {
    let changed: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void
}

/// The sidebar column's clip: its frame, reaching `trailingAllowance` past its trailing edge.
struct SidebarColumnClip: Shape {
    var trailingAllowance: CGFloat
    /// How far the library is open on its way, as the column's width moves with it; while it is open at all, the column also reaches `libraryAllowance` past its edge.
    var libraryProgress: CGFloat = 0
    var libraryAllowance: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(trailingAllowance, libraryProgress) }
        set {
            trailingAllowance = newValue.first
            libraryProgress = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let allowance = max(trailingAllowance, libraryProgress > 0.001 ? libraryAllowance : 0)
        return Path(CGRect(x: rect.minX, y: rect.minY, width: rect.width + allowance, height: rect.height))
    }
}

/// The library opens to the sidebar's left and pushes it aside. When docked, the column draws `libraryWidening` past its own width, the gap around the dividing line and `libraryPeek`, while it keeps the sidebar's width in the window's layout: the page keeps its size and moves aside by that distance (`BrowserWindowView`). The library takes the sidebar's width; the sidebar's first `libraryPeek` points stay visible, dimmed and still, as does the page, until a click on either or a swipe brings them back. When floating, the library fills the card.
struct SidebarColumn: View {
    /// About a quarter of the narrowest sidebar.
    static let libraryPeek: CGFloat = 60
    /// The space on each side of the line between the library and the sidebar, beyond their own margins.
    static let dividerMargin: CGFloat = 8
    /// How far the docked column reaches past its width while the library is open, which is how far the page moves aside.
    static let libraryWidening: CGFloat = 2 * dividerMargin + libraryPeek
    /// How much the open library dims what it pushes aside: the sidebar's visible part and the page.
    static let displacedDimming: Double = 0.5
    /// How far the pushed-aside sidebar draws past the column while the library is open: across the gap beside the page, the page's leading margin, to the page frame's edge.
    static let pageGap: CGFloat = BrowserWindowView.sidebarGap - SidebarView.inset

    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let windowButtons: WindowButtonMetrics
    let width: CGFloat
    /// The window shares this finger travel with the page so both settle in one transaction.
    @Binding var swipeReveal: CGFloat?
    var isFloating = false
    var onResize: (CGFloat) -> Void = { _ in }
    /// How far the address bar has moved toward the palette it opened, past the column's trailing edge (`addressPillPull`).
    @Environment(\.addressPillPull) private var addressPillPull

    private var libraryWidth: CGFloat { width }
    private var peek: CGFloat { isFloating ? 0 : Self.libraryPeek }
    private var gap: CGFloat { 2 * Self.dividerMargin }
    /// How far the library moves in: its width and the gap after it.
    private var travel: CGFloat { libraryWidth + gap }
    private var reveal: CGFloat { swipeReveal.map { min(travel, max(0, $0)) } ?? (windowModel.isLibraryVisible ? travel : 0) }
    private var progress: CGFloat { reveal / travel }
    /// How much the docked column widens while the library is open.
    private var widening: CGFloat { isFloating ? 0 : Self.libraryWidening }

    var body: some View {
        if windowModel.isPrivate {
            SidebarView(session: session, windowButtons: windowButtons)
                .frame(width: width)
                .environment(\.sidebarWidth, width)
                .modifier(SidebarAppearance())
                .overlay(alignment: .trailing) {
                    if !isFloating {
                        SidebarResizeHandle(width: width, onResize: onResize)
                            .frame(width: BrowserWindowView.sidebarGap)
                            .offset(x: BrowserWindowView.sidebarGap - SidebarView.inset)
                    }
                }
        } else {
            regularColumn
        }
    }

    private var regularColumn: some View {
        HStack(spacing: 0) {
            LibraryPanel(session: session, windowButtons: windowButtons)
                .frame(width: libraryWidth)
                .allowsHitTesting(progress > 0)
                .accessibilityHidden(while: progress == 0)
            // The line sits in the middle of the gap, from below the window buttons' row to above the bottom bar, at the sidebar's spacing from each.
            Rectangle().fill(ArchColor.columnDivider).frame(width: 1)
                .padding(.top, SidebarTopRow.topPadding(below: windowButtons) + SidebarTopRow.height + SidebarView.rowSpacing)
                .padding(.bottom, SidebarView.bottomMargin + SidebarBottomBar.height + SidebarView.rowSpacing)
                .frame(width: gap)
            SidebarView(session: session, windowButtons: windowButtons,
                        librarySwipe: SidebarSwipeHandlers(changed: { swipeReveal = min(travel, max(0, $0)) },
                                                           ended: { distance, velocity in finishLibrarySwipe(opens: distance > travel * 0.3 || velocity > 300) }))
                .frame(width: width)
                .environment(\.libraryReveal, progress)
                // Dims the sidebar as one, so that a row's fill does not show what lies under it, such as its shadow.
                .compositingGroup()
                .opacity(1 - Self.displacedDimming * progress)
                .allowsHitTesting(progress == 0)
                .accessibilityHidden(while: progress > 0)
                .overlay {
                    if windowModel.isLibraryVisible, !isFloating {
                        Color.clear
                            .frame(width: peek)
                            .contentShape(Rectangle())
                            .onTapGesture { finishLibrarySwipe(opens: false) }
                            .accessibilityElement()
                            .accessibilityLabel(localized("Show Sidebar"))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { finishLibrarySwipe(opens: false) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
        }
        .offset(x: reveal - travel)
        .frame(width: width + widening * progress, alignment: .leading)
        // The moving address bar draws past the trailing edge, over the page; the allowance animates with it, so the returning bar stays whole until it lands. While the library pushes the sidebar aside, all the way on its way in and out, the sidebar also reaches across the gap beside the page to the page frame's edge, so its rows end where the page begins instead of short of it with a gap.
        .clipShape(SidebarColumnClip(trailingAllowance: max(addressPillPull.width, 0), libraryProgress: progress, libraryAllowance: Self.pageGap))
        // Clicks reach only what the clip shows.
        .contentShape(Rectangle())
        // A swipe over the open library or displaced sidebar closes the library.
        .background(SpaceSwipeView(isEnabled: windowModel.isLibraryVisible,
                                   onChange: { distance in swipeReveal = min(travel, max(0, travel + distance)) },
                                   onEnd: { distance, velocity in finishLibrarySwipe(opens: !(distance < -travel * 0.3 || velocity < -300)) }))
        // The window lays the column out at the sidebar's width; the open library's widening draws past it, where the page has moved aside.
        .frame(width: width, alignment: .leading)
        // The handle covers the gap between the sidebar's controls and the page, including the sidebar's margin and the gap outside it.
        .overlay(alignment: .trailing) {
            if progress == 0, !isFloating {
                SidebarResizeHandle(width: width, onResize: onResize)
                    .frame(width: BrowserWindowView.sidebarGap)
                    .offset(x: BrowserWindowView.sidebarGap - SidebarView.inset)
            }
        }
        .animation(SidebarView.pageSpring, value: windowModel.isLibraryVisible)
        .environment(\.sidebarWidth, width)
        // On a strong tint, the sidebar's text and icons may take the other appearance to stay readable.
        .modifier(SidebarAppearance())
    }

    private func finishLibrarySwipe(opens: Bool) {
        withAnimation(SidebarView.pageSpring) {
            swipeReveal = nil
            windowModel.isLibraryVisible = opens
        }
    }
}

/// The sidebar's top row and address pill for the selected tab. It observes the tab directly, so the controls follow navigation within the page.
struct SelectedTabHeaderView: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab
    let windowButtons: WindowButtonMetrics

    var body: some View {
        SidebarTopRow(windowButtons: windowButtons)
        AddressPillView(session: session, tab: tab)
    }
}

/// The sidebar button and the navigation buttons, on the line of the window's traffic light buttons. In full screen, where those buttons hide, the sidebar button takes their place.
struct SidebarTopRow: View {
    static let height: CGFloat = 30

    /// The space above the row, which centers it on the window buttons. The library and the small window's top row keep the same line.
    static func topPadding(below windowButtons: WindowButtonMetrics) -> CGFloat {
        max(0, windowButtons.centerY - height / 2)
    }

    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed for the selected tab's state, which this view reads through the window model.
    @EnvironmentObject private var selectedTabChanges: SelectedTabRelay
    let windowButtons: WindowButtonMetrics

    var body: some View {
        HStack(spacing: 4) {
            SidebarIconButton(symbol: "sidebar.left", label: windowModel.isSidebarVisible ? localized("Hide Sidebar") : localized("Show Sidebar"), shortcut: shortcut("toggleSidebar"), action: windowModel.toggleSidebar)
            Spacer()
            // The navigation buttons touch and end 4 points in, as the address pill's buttons below do, so the two rows' buttons line up.
            HStack(spacing: 0) {
                SidebarIconButton(symbol: "chevron.left", label: localized("Back"), shortcut: shortcut("goBack"), action: windowModel.goBack).disabled(!windowModel.canGoBack)
                SidebarIconButton(symbol: "chevron.right", label: localized("Forward"), shortcut: shortcut("goForward"), action: windowModel.goForward).disabled(!windowModel.canGoForward)
                if windowModel.isLoadingPage {
                    SidebarIconButton(symbol: "xmark", label: localized("Stop Loading"), shortcut: shortcut("stopLoading"), action: windowModel.stopLoading)
                } else {
                    // Disabled where Reload Page is, without a preview or a selected tab.
                    ReloadButton(windowModel: windowModel, shortcut: shortcut("reload")).disabled(!windowModel.canReload)
                }
            }
            .background(SiteControlAnchor(windowModel: windowModel, button: \.navigationButtonsView))
        }
        .frame(height: Self.height)
        // The sidebar's margin comes on top of this, so the row starts one margin past the last traffic light.
        .padding(.leading, windowButtons.trailingEdge ?? 0)
        .padding(.trailing, 4)
        .padding(.top, Self.topPadding(below: windowButtons))
    }

    private func shortcut(_ action: String) -> String? { windowModel.session.menuShortcut(action) }
}

/// Where the sidebar's address pill starts: below the top row, which centers on the window buttons, at the sidebar's row spacing. A window laid out as a browser window is, such as Settings, starts its sidebar's first control there.
public enum SidebarAddressRow {
    /// The top before the window buttons are measured.
    public static var defaultTop: CGFloat { top(below: WindowButtonMetrics()) }

    static func top(below windowButtons: WindowButtonMetrics) -> CGFloat {
        SidebarTopRow.topPadding(below: windowButtons) + SidebarTopRow.height + SidebarView.rowSpacing
    }
}

public extension View {
    /// Reports the top of the sidebar's address pill in this view's window, from the window's top edge, as the window's buttons are measured and move.
    func onSidebarAddressRowTopChange(_ action: @escaping (CGFloat) -> Void) -> some View {
        background(WindowButtonsReader { action(SidebarAddressRow.top(below: $0)) })
    }
}

/// A toolbar symbol button: Arch's regular icon button (`ArchIconButton`), as in the sidebar's top and address rows and the panels' headers. `label` names it in its tooltip, after which comes its `shortcut` when it has one, and for VoiceOver.
struct SidebarIconButton: View {
    let symbol: String
    let label: String
    var shortcut: String?
    let action: () -> Void

    var body: some View {
        ArchIconButton(symbol: symbol, label: label, shortcut: shortcut, action: action)
    }
}

/// Compute the visible outline once for the window, including its lifted rows. Keep
/// modifier-key changes local to the badges instead of invalidating the window body.
struct SidebarShortcutNumbers: ViewModifier {
    @ObservedObject var session: BrowserSession
    @ObservedObject var windowModel: BrowserWindowModel
    @ObservedObject private var commandKey = CommandKeyState.shared

    func body(content: Content) -> some View {
        content.environment(\.sidebarShortcutNumbers, commandKey.showsShortcuts ? windowModel.shortcutNumbers : [:])
    }
}

private struct SidebarShortcutNumbersKey: EnvironmentKey {
    static let defaultValue: [UUID: Int] = [:]
}

/// The environment key behind `sidebarWidth`.
private struct SidebarWidthKey: EnvironmentKey {
    static let defaultValue = SidebarView.defaultWidth
}

/// The environment key behind `sidebarIsFloating`.
private struct SidebarIsFloatingKey: EnvironmentKey {
    static let defaultValue = false
}

/// The environment key behind `isDraggingTab`.
private struct IsDraggingTabKey: EnvironmentKey {
    static let defaultValue = false
}

/// The environment key behind `addressPillPull`.
private struct AddressPillPullKey: EnvironmentKey {
    static let defaultValue = CGSize.zero
}

/// The environment key behind `isSpacePageMoving`.
private struct IsSpacePageMovingKey: EnvironmentKey {
    static let defaultValue = false
}

/// The environment key behind `libraryReveal`.
private struct LibraryRevealKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var sidebarShortcutNumbers: [UUID: Int] {
        get { self[SidebarShortcutNumbersKey.self] }
        set { self[SidebarShortcutNumbersKey.self] = newValue }
    }

    /// The sidebar width used to lay out the space pages and bottom bar.
    var sidebarWidth: CGFloat {
        get { self[SidebarWidthKey.self] }
        set { self[SidebarWidthKey.self] = newValue }
    }

    /// Set inside the hidden sidebar while it floats over the page.
    var sidebarIsFloating: Bool {
        get { self[SidebarIsFloatingKey.self] }
        set { self[SidebarIsFloatingKey.self] = newValue }
    }

    /// Set in a space's tab list while one of its tab or folder rows is dragged, and on the lifted row.
    var isDraggingTab: Bool {
        get { self[IsDraggingTabKey.self] }
        set { self[IsDraggingTabKey.self] = newValue }
    }

    /// How far the address pill has moved toward the palette it opened. The pill is hidden while it is moved.
    var addressPillPull: CGSize {
        get { self[AddressPillPullKey.self] }
        set { self[AddressPillPullKey.self] = newValue }
    }

    /// Set while the space pages move with a swipe or settle after a change of space. A page then keeps its rows' frames in the window apart from its state, which would otherwise draw every page again in each frame of the move (`SpaceTabsView`).
    var isSpacePageMoving: Bool {
        get { self[IsSpacePageMovingKey.self] }
        set { self[IsSpacePageMovingKey.self] = newValue }
    }

    /// How far the library has pushed the sidebar aside, from 0 when closed to 1 when open, following a swipe.
    var libraryReveal: CGFloat {
        get { self[LibraryRevealKey.self] }
        set { self[LibraryRevealKey.self] = newValue }
    }
}

/// A strip along the sidebar's trailing edge that shows the resize pointer and reports the new width during a drag. The trailing column's leading edge uses it too, where a drag toward the leading edge widens the column.
struct SidebarResizeHandle: NSViewRepresentable {
    let width: CGFloat
    /// The edge of the resized view that the handle sits on.
    var edge: HorizontalEdge = .trailing
    let onResize: (CGFloat) -> Void

    func makeNSView(context: Context) -> HandleView { HandleView() }

    func updateNSView(_ view: HandleView, context: Context) {
        view.width = width
        view.edge = edge
        view.onResize = onResize
    }

    /// The view of `SidebarResizeHandle`: it shows the resize pointer and turns a drag into new widths for `onResize`.
    final class HandleView: NSView {
        var width: CGFloat = 0
        var edge: HorizontalEdge = .trailing
        var onResize: ((CGFloat) -> Void)?
        /// The starting position in the window and sidebar width.
        private var dragStart: (x: CGFloat, width: CGFloat)?

        // A drag here resizes the sidebar instead of moving the window.
        override var mouseDownCanMoveWindow: Bool { false }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        // A page's engine sets the pointer itself as it moves, which can win over a cursor rect, so the handle sets the resize pointer whenever the pointer is over it or drags it.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func cursorUpdate(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseEntered(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseMoved(with event: NSEvent) { NSCursor.resizeLeftRight.set() }
        override func mouseExited(with event: NSEvent) { if dragStart == nil { NSCursor.arrow.set() } }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
            dragStart = (event.locationInWindow.x, width)
        }

        override func mouseDragged(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
            guard let dragStart else { return }
            let travel = event.locationInWindow.x - dragStart.x
            onResize?(dragStart.width + (edge == .trailing ? travel : -travel))
        }

        override func mouseUp(with event: NSEvent) {
            dragStart = nil
            if !visibleRect.contains(convert(event.locationInWindow, from: nil)) { NSCursor.arrow.set() }
        }
    }
}
