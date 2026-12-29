// Either window kind shows its selected tab or the split view containing it. A split view has two to four panes, each with one tab.
// The selected tab is the focused pane for the address pill, find bar, and menus. Clicking another pane selects its tab.
// A pane whose page another window or an agent panel shows becomes a placeholder with the page's last look and Bring Back. Each pane can remove its tab, and a sidebar drag onto a pane opens beside it.
// `BrowserSession` keeps each space's split view.
import Agent
import Controls
import SwiftUI

/// The page area of either kind of window: the window's panes, or the empty page frame with no tab open, at `margins` from the window's edges and controls, with the preview panel over it and room beside it for docked developer tools. While the selected page fills the window in fullscreen, only its pane shows, without margins, and the window enters full screen with it. A pane whose page another window shows holds a placeholder, because a page's view has one superview (window rule 1).
struct PageAreaView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Receives the panes' frames, so that a tab dragged from the sidebar can open beside one; nil in a window without a sidebar. The page area itself does not change during a drag.
    let sidebarDrag: SidebarDragState?
    let margins: EdgeInsets
    /// How far the window has gone into full screen for a page, so that it leaves full screen again with the page.
    @State private var pageFullScreen = PageFullScreen.none
    /// Relative room beyond each pane's controls, kept while this window changes focus or size.
    @State private var paneWeights: [UUID: CGFloat] = [:]
    /// Keep a measured overflow requirement until the bar closes, avoiding resize feedback.
    @State private var findBarRequiredWidth: CGFloat = 0
    /// Whether the agents indicator shows at the page area's top trailing corner, which the trailing pane's bars keep clear of.
    @State private var showsAgentIndicator = false
    /// Whether an outside call's card shows over the page area's top trailing corner, which hides the agents indicator.
    @State private var showsOutsideCard = false
    /// Each pane's measured width, which the agent overlays over the panes take, so that a pane's glow and the agent's cursor lie over its own page after a resize.
    @State private var paneWidths: [UUID: CGFloat] = [:]
    /// The cover holds on to its own tab's still until the page is visible again.
    private var toolsStill: DevToolsStill? {
        guard let id = toolsCover?.tabID, var still = windowModel.shownElsewhereToolsImages[id] else { return nil }
        still.isOverView = windowModel.showsDevToolsDock
        return still
    }

    /// The placeholder over the page and the docked tools' place as one, for the selected tab (`BrowserWindowModel.toolsCover`). In the frame the page leaves in, before the pane has handed its state over, the cover is there already with the stills sharp, as the pane's placeholder is (`PaneSlot`), so the tools' place never drops out for a frame.
    private var toolsCover: BrowserWindowModel.ToolsCover? {
        if let cover = windowModel.toolsCover, cover.tabID == windowModel.selectedTabID { return cover }
        guard windowModel.placeholderCoversTools, let id = windowModel.selectedTabID else { return nil }
        return .init(tabID: id, phase: .hidden(noticeDrop: reduceMotion ? 0 : ShownElsewhereMotion.noticeRise))
    }

    /// The window's full screen that a page asked for.
    private enum PageFullScreen {
        case none
        /// On the way in. A page that leaves fullscreen meanwhile takes the window out once it is in, not during the transition. Failing to enter ends it.
        case entering
        case entered
    }

    var body: some View {
        let isPageFullscreen = windowModel.isPageFullscreen
        // The old pane stays mounted at its original size while the newly attached engine draws behind it.
        let previous = windowModel.previousPane
        ZStack {
            ForEach([windowModel.pageLayer, previous?.layer].compactMap { $0 }, id: \.self) { layer in
                let retained = previous?.layer == layer
                // A frozen cover is translucent. Keep its replacement out of sight until it has drawn.
                let hidden = retained ? previous?.frames != nil : previous?.cover != nil && previous?.frames == nil
                pageLayer(isPageFullscreen: isPageFullscreen, previous: retained ? previous?.tab : nil)
                    .opacity(hidden ? 0 : 1)
                    .allowsHitTesting(!retained && (previous == nil || previous?.frames != nil))
                    .accessibilityHidden(while: retained)
            }
        }
    }

    private func pageLayer(isPageFullscreen: Bool, previous: Tab?) -> some View {
        // Peek and the agent panel's expanded page cover the page area alike.
        let isCoveredByPreview = (windowModel.preview?.isPresentationReady == true && !windowModel.isPreviewDismissing) || windowModel.isAgentPageExpanded
        let model = windowModel
        let frozen = previous == nil ? nil : windowModel.previousPane?.cover
        let still = previous == nil && !isPageFullscreen ? toolsStill : frozen?.tools
        return panes(isPageFullscreen: isPageFullscreen, previous: previous)
            // Keep the host mounted for handoff. Only the still supplies the page
            // background and edge under the blur. Peek and agent overlays stay live.
            .opacity(still == nil ? 1 : 0)
            // Recede the existing page without changing its native viewport or ownership. A page that changed its view while it receded can keep the receded size, which the engine corrects once the page is back at its own size. The pages are those the page area shows when the animation ends, including a tab selected or opened meanwhile and the page waiting behind it for a swipe.
            .modifier(PeekRecede(isCovered: isCoveredByPreview, pagesToRescale: { [weak model] in
                model.map { Self.pagesShown(in: $0).map(\.webContents) } ?? []
            }))
            .accessibilityHidden(while: windowModel.preview != nil || windowModel.agentPageExpansion != nil)
            // A preview floats over the whole page area, whatever its panes.
            .overlay {
                if let preview = windowModel.preview {
                    PagePreviewOverlay(preview: preview, prompts: session.prompts)
                        .onReceive(preview.objectWillChange) { _ in
                            if windowModel.preview === preview { windowModel.selectedTabChanges.objectWillChange.send() }
                        }
                        .id(ObjectIdentifier(preview))
                }
            }
            // The agent panel's page, expanded with Peek's interaction, over the same area.
            .overlay {
                if let expansion = windowModel.agentPageExpansion, let tab = session.allTabs.first(where: { $0.id == expansion.tabID }) {
                    AgentPageExpansionOverlay(tab: tab, prompts: session.prompts, session: session)
                        .id(expansion.tabID)
                }
            }
            // Agent controls remain above page content, previews, and prompt cards, including in fullscreen.
            .overlay {
                if let agents = session.agents {
                    let tabs = paneTabs(isPageFullscreen: isPageFullscreen)
                    HStack(spacing: BrowserWindowView.pageMargin) {
                        ForEach(tabs) { tab in
                            // The trailing pane's banner keeps clear of the agents indicator.
                            AgentActingOverlay(agents: agents, tabID: tab.id,
                                               cornerRadius: isPageFullscreen ? 0 : PageFrameShape.cornerRadius,
                                               isSplit: !isPageFullscreen && windowModel.paneTabs.count > 1,
                                               hasAgentIndicator: showsAgentIndicator && tab.id == tabs.last?.id,
                                               showsPage: windowModel.shows(tab), zoomFactor: { tab.webContents.zoomFactor })
                                .frame(width: tabs.count > 1 ? paneWidths[tab.id] : nil)
                        }
                    }
                }
            }
            // While an agent acts, the agents indicator sits in the page area's top trailing corner, in the Google account bar's row, above previews. Page fullscreen, a preview, and an outside call's card, which stands in that corner, hide it.
            .overlay(alignment: .topTrailing) {
                if let agents = session.agents {
                    GeometryReader { proxy in
                        AgentActivityIndicator(agents: agents, isSuppressed: isPageFullscreen || windowModel.preview != nil || showsOutsideCard,
                                               maxRowsHeight: max(64, proxy.size.height - PageBar.height - 140)) { shown in
                            if showsAgentIndicator != shown { showsAgentIndicator = shown }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
                    }
                }
            }
            // An outside call's card shows on the page or window it concerns, over the page area's top trailing corner.
            .overlay {
                if let agents = session.agents {
                    AgentOutsideCardLayer(agents: agents, session: session, paneTabIDs: paneTabs(isPageFullscreen: isPageFullscreen).map(\.id)) { shown in
                        if showsOutsideCard != shown { showsOutsideCard = shown }
                    }
                }
            }
            .padding(isPageFullscreen ? EdgeInsets() : margins)
            // While another window shows the selected tab, only that window holds the tools' view. Here the tools keep their place with their last look, which the placeholder covers with the page as one (`placeholderCoversTools`).
            // As the page comes back, the cover leaves over it as it came, and the tools' look stays in their place, over their view that is back, until it has gone.
            .modifier(DevToolsDockSpace(dock: windowModel.devToolsDock, isHidden: still == nil && (previous != nil || isPageFullscreen || !windowModel.showsDevToolsDock), isSplit: windowModel.paneTabs.count > 1, margins: margins,
                                        still: still))
            .overlayPreferenceValue(ShownElsewhereStills.self) { stills in
                if let still, let phase = frozen?.phase ?? toolsCover?.phase, let tab = previous ?? windowModel.selectedTab {
                    ShownElsewhereView(tab: tab, phase: phase, tools: still.placement, stills: stills)
                        .background(DevToolsSharedFrame(seesThrough: true))
                        .padding(margins)
                        .allowsHitTesting(!windowModel.shows(tab))
                        .accessibilityHidden(while: windowModel.shows(tab))
                }
            }
            // A page that enters fullscreen takes the window into full screen and leaves it with the page; leaving the window's full screen ends the page's.
            .onChange(of: isPageFullscreen) { _, isFullscreen in
                guard let window = windowModel.nsWindow else { return }
                if isFullscreen, pageFullScreen == .none, !window.styleMask.contains(.fullScreen) {
                    pageFullScreen = .entering
                    window.toggleFullScreen(nil)
                } else if !isFullscreen, pageFullScreen == .entered {
                    pageFullScreen = .none
                    if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { notification in
                guard let window = notification.object as? NSWindow, window === windowModel.nsWindow, pageFullScreen == .entering else { return }
                if windowModel.isPageFullscreen {
                    pageFullScreen = .entered
                } else {
                    pageFullScreen = .none
                    window.toggleFullScreen(nil)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: BrowserWindowController.didFailToEnterFullScreenNotification)) { notification in
                if notification.object as? NSWindow === windowModel.nsWindow { pageFullScreen = .none }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { notification in
                guard notification.object as? NSWindow === windowModel.nsWindow else { return }
                pageFullScreen = .none
                if windowModel.isPageFullscreen { windowModel.exitPageFullscreen() }
            }
    }

    private func paneTabs(isPageFullscreen: Bool) -> [Tab] {
        Self.paneTabs(in: windowModel, isPageFullscreen: isPageFullscreen)
    }

    private static func paneTabs(in windowModel: BrowserWindowModel, isPageFullscreen: Bool) -> [Tab] {
        isPageFullscreen ? windowModel.selectedTab.map { [$0] } ?? [] : windowModel.panesUntilArrival ?? windowModel.paneTabs
    }

    /// The tabs whose pages the page area holds now: its panes' tabs, and the tab waiting behind the selected page for a swipe.
    static func pagesShown(in windowModel: BrowserWindowModel) -> [Tab] {
        let panes = paneTabs(in: windowModel, isPageFullscreen: windowModel.isPageFullscreen)
        guard let standby = windowModel.standby.tab, !panes.contains(where: { $0 === standby }) else { return panes }
        return panes + [standby]
    }

    private func panes(isPageFullscreen: Bool, previous: Tab?) -> some View {
        let panes = previous.map { [$0] } ?? paneTabs(isPageFullscreen: isPageFullscreen)
        return Group {
            if let previous, let frozen = windowModel.previousPane?.cover {
                // A retained placeholder must never reattach a live page owned by the other window.
                ShownElsewhereView(tab: previous, image: frozen.page, phase: frozen.phase, isCovered: true)
            } else if panes.isEmpty {
                PageBackgroundView(isEmpty: true)
                    .overlay(PageFrameShape().strokeBorder(ArchColor.frameEdge).allowsHitTesting(false))
                    .modifier(DisplacedDim())
            } else {
                GeometryReader { geometry in
                    let paneIDs = panes.map(\.id)
                    let room = max(0, geometry.size.width - BrowserWindowView.pageMargin * CGFloat(panes.count - 1))
                    let minimum = min(PaneCloseButton.clearance * 2, room / CGFloat(panes.count))
                    // Physical space may limit the reservation; keep the other panes' controls clear first.
                    let selectedMinimum = windowModel.isFindBarVisible && findBarRequiredWidth > 0 && panes.count > 1
                        ? min(max(minimum, findBarRequiredWidth + PaneCloseButton.clearance + 16), room - minimum * CGFloat(panes.count - 1))
                        : minimum
                    let minimums = paneIDs.map { $0 == windowModel.selectedTabID ? selectedMinimum : minimum }
                    let flexible = max(0, room - minimums.reduce(0, +))
                    let knownWeights = paneIDs.compactMap { paneWeights[$0] }.map { max(0, $0) }
                    let knownTotal = knownWeights.reduce(0, +)
                    let average = knownTotal / CGFloat(max(1, knownWeights.count))
                    let weights = knownTotal > 0 ? paneIDs.map { max(0, paneWeights[$0] ?? average) } : Array(repeating: CGFloat(1), count: panes.count)
                    let total = weights.reduce(0, +)
                    let proportions = total > 0 ? weights.map { $0 / total } : Array(repeating: 1 / CGFloat(panes.count), count: panes.count)
                    let widths = zip(minimums, proportions).map { minimum, proportion in minimum + flexible * proportion }
                    let resize: (Int, CGFloat) -> Void = { index, proposedWidth in
                        // A drag belongs to the exact pane order in which it began.
                        guard !windowModel.isPageFullscreen, windowModel.paneTabs.map(\.id) == paneIDs, flexible > 0 else { return }
                        let pairWidth = widths[index] + widths[index + 1]
                        let leadingWidth = min(max(proposedWidth, minimums[index]), pairWidth - minimums[index + 1])
                        var updated = paneWeights
                        for (id, proportion) in zip(paneIDs, proportions) { updated[id] = proportion }
                        updated[paneIDs[index]] = (leadingWidth - minimums[index]) / flexible
                        updated[paneIDs[index + 1]] = (pairWidth - leadingWidth - minimums[index + 1]) / flexible
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { paneWeights = updated }
                    }

                    HStack(spacing: 0) {
                        ForEach(Array(panes.enumerated()), id: \.element.id) { index, tab in
                            PaneSlot(tab: tab, closePane: panes.count > 1 ? { windowModel.closePane(tab) } : nil) {
                                PagePaneView(session: session, prompts: session.prompts, tab: tab, standby: windowModel.standby, isSplit: panes.count > 1, isPageFullscreen: isPageFullscreen,
                                             hasAgentIndicator: showsAgentIndicator && index == panes.count - 1)
                            }
                            .modifier(DisplacedDim())
                            .frame(width: widths[index])
                            // A pane appears and leaves at once, as a page does when another tab is selected.
                            .transition(.identity)
                            .background(GeometryReader { proxy in
                                Color.clear.preference(key: PaneFramesKey.self, value: [PaneFrame(tabID: tab.id, frame: proxy.frame(in: .named(BrowserWindowView.coordinateSpace)))])
                            })

                            if index < panes.count - 1 {
                                SidebarResizeHandle(width: widths[index]) { resize(index, $0) }
                                    .frame(width: BrowserWindowView.pageMargin)
                                    .frame(maxHeight: .infinity)
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(localized("Resize Split View"))
                                    .accessibilityValue(Text(Double(widths[index] / max(1, room)), format: .percent.precision(.fractionLength(0))))
                                    .accessibilityAdjustableAction { direction in
                                        switch direction {
                                        case .increment: resize(index, widths[index] + BrowserWindowView.pageMargin * 2)
                                        case .decrement: resize(index, widths[index] - BrowserWindowView.pageMargin * 2)
                                        @unknown default: break
                                        }
                                    }
                                    // Replacing the group cancels the old handle's drag origin.
                                    .id(paneIDs)
                            }
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
            }
        }
        .onPreferenceChange(PaneFramesKey.self) { frames in
            sidebarDrag?.paneFrames = frames
            let widths = Dictionary(frames.map { ($0.tabID, $0.frame.width) }) { $1 }
            if widths != paneWidths { paneWidths = widths }
        }
        .onPreferenceChange(FindBarRequiredWidthKey.self) { measurement in
            let width = measurement.requiredWidth
            if windowModel.isFindBarVisible, width > findBarRequiredWidth { findBarRequiredWidth = width }
        }
        .onChange(of: windowModel.isFindBarVisible) { _, isVisible in
            if !isVisible { findBarRequiredWidth = 0 }
        }
    }
}

/// One tab's page in its rounded frame, with the crash notice and, for the selected tab, the region capture overlay, the find bar, and the question popover, and above them the tab's prompt card, which waits while the preview panel covers the page. In a split view, a click on the page selects its tab, the selected tab's pane has a ring in the space's tint, and each pane has a close control, which stays above the card, and the card leaves it room.
private struct PagePaneView: View {
    @ObservedObject var session: BrowserSession
    /// Observed so that VoiceOver leaves the page under a card.
    @ObservedObject var prompts: TabPromptQueue
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed so that the pane shows the new view when the tab switches engines.
    @ObservedObject var tab: Tab
    /// Observed so that the page waiting behind this one follows a swipe.
    @ObservedObject var standby: StandbyPage
    let isSplit: Bool
    let isPageFullscreen: Bool
    /// Whether the agents indicator sits over this pane's top trailing corner, which the find bar's stack and the Google account bar keep clear of.
    let hasAgentIndicator: Bool
    @Environment(\.spaceTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The corners the page frame rounds, fewer while docked developer tools share the frame (`DevToolsDockSpace`).
    @Environment(\.pageFrameCorners) private var corners
    /// The bottom edge of the tab-in-use banner over the pane, or 0 without one (`PaneTopClearances`).
    @State private var topClearance: CGFloat = 0
    /// Whether the tab holds windows its page opened, whose notice then takes the page frame's top center from the Google account tab.
    @State private var hasHeldPopups = false
    /// The device preview's bar at the pane's top, or 0 without one. The find bar's stack and the page's hanging tabs stay below it.
    @State private var previewBarHeight: CGFloat = 0

    private var isSelected: Bool { tab.id == windowModel.selectedTabID }
    private var cornerRadius: CGFloat { isPageFullscreen ? 0 : PageFrameShape.cornerRadius }
    /// Whether the region capture overlay covers the pane. The find bar, the question popover, and the close control then hide, so that they neither cover the overlay's hint nor take its drags.
    private var isCapturingRegion: Bool { isSelected && windowModel.regionCaptureTabID == tab.id }

    var body: some View {
        let isOnScreen = windowModel.tabsOnScreen.contains { $0.id == tab.id }
        // The preview panel floats over every pane.
        let isCovered = windowModel.preview != nil
        let showsCard = PromptPresentation.shownPrompt(in: prompts, tabID: tab.id, isOnScreen: isOnScreen, isCovered: isCovered) != nil
        let hasTopBanner = topClearance > 0
        WebContentsHostView(contentView: tab.webContents.view, cornerRadius: cornerRadius, corners: corners, onClick: isSplit ? selectTab : nil, hidesPageFromAccessibility: showsCard || windowModel.preview != nil,
                            standbyView: !isSplit && isSelected ? standby.tab?.webContents.view : nil,
                            screenTime: ScreenTimePage(tab: tab), onScreenTimeBlock: { tab.webContents.mediaSession.pause() })
            .modifier(DeviceSimulationSpace(tab: tab, windowModel: windowModel, isPageFullscreen: isPageFullscreen, barLeadingClearance: isSplit ? PaneCloseButton.clearance : 0,
                                            barTrailingClearance: hasAgentIndicator ? AgentActivityIndicator.reach : 0))
            .onPreferenceChange(DevicePreviewBarHeightKey.self) { previewBarHeight = $0 }
            .background(PageBackgroundView(isEmpty: false, corners: corners, castsShadow: corners == .all))
            .overlay { PageCrashNoticeView(tab: tab) }
            .overlay {
                if isCapturingRegion {
                    CaptureRegionOverlay(windowModel: windowModel, pageView: tab.webContents.view, cornerRadius: cornerRadius)
                }
            }
            .overlay(frameBorder.allowsHitTesting(false))
            // A back swipe over the selected page that closes its tab, with its arrow (`PageBackSwipe`).
            .overlay { if isSelected { PageBackSwipeLayer(isEnabled: !showsCard && !isCapturingRegion) } }
            // On a Google service page, the account tab hangs from the page frame's top center, under the find bar and the prompt card, and hides while a card or the tab-in-use banner is over the pane. Fullscreen drops it. In the pane under the agents indicator, it keeps clear of the indicator at both sides, so it stays centered.
            .overlay {
                if !isPageFullscreen {
                    GoogleAccountTabLayer(accounts: session.googleAccounts, tab: tab, isSuppressed: showsCard || hasTopBanner || hasHeldPopups,
                                          sideClearance: max(isSplit ? PaneCloseButton.clearance : 0, hasAgentIndicator ? AgentActivityIndicator.reach : 0)) {
                        session.switchGoogleAccount(of: tab, to: $0)
                    }
                    .padding(.top, hangingTop)
                }
            }
            // The windows the tab's page opened without the user's click or key that the site's Ask holds: a notice hangs from the same place, under the find bar and the prompt card, and slides away while a card or the tab-in-use banner is over the pane.
            .overlay {
                if !isPageFullscreen {
                    HeldPopupsLayer(session: session, tab: tab, isSuppressed: showsCard || hasTopBanner,
                                    sideClearance: max(isSplit ? PaneCloseButton.clearance : 0, hasAgentIndicator ? AgentActivityIndicator.reach : 0))
                }
            }
            // The find bar, the zoom indicator, and the question popover act on the selected tab, so they float over that pane's top trailing corner in that order. In a narrow pane they keep clear of its leading edge and of a split view pane's close control. A region capture hides them without closing them, so that their fields do not take the focus again when it ends, and so does a prompt card, under which they wait, going and coming back with its dimming.
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    let hidesPanels = isCapturingRegion || showsCard
                    // Below the agents indicator when it sits over this corner.
                    let panelsTop = hasAgentIndicator ? AgentActivityIndicator.reach + 8 : previewBarHeight + 12
                    VStack(alignment: .trailing, spacing: 8) {
                        // Collapsed to its magnifier while Find's first press waits for a second, then grown into the bar out of the page's trailing edge. Closed, the whole bar moves back out past that edge, the side it came from, as it fades, on a prompt card's departure curve, until its leading edge has passed the edge, and it comes back from where it is if Find opens it again on the way.
                        let isLeaving = windowModel.isFindBarLeaving
                        let trailing = Self.panelsTrailing
                        if windowModel.isFindBarVisible || windowModel.isFindPending || isLeaving {
                            FindBarView(isCollapsed: !windowModel.isFindBarVisible && !isLeaving)
                                .visualEffect { content, geometry in
                                    content.offset(x: isLeaving ? geometry.size.width + trailing : 0)
                                }
                                // The page frame, corners included, cuts off what passes its edge, so the leaving bar never shows over the sidebar, a panel beside the page, or the window behind it. At rest the bar and its shadow are inside the frame.
                                .mask(alignment: .topTrailing) {
                                    PageFrameShape(corners: corners)
                                        .padding(.top, -panelsTop)
                                        .padding(.trailing, -Self.panelsTrailing)
                                        .padding([.leading, .bottom], -Self.maskReach)
                                }
                                .opacity(isLeaving ? 0 : 1)
                                .allowsHitTesting(!isLeaving)
                                .animation(isLeaving ? PromptMotion.departure(reduceMotion: reduceMotion) : PromptMotion.arrival(reduceMotion: reduceMotion), value: isLeaving)
                                // It grows out of the corner rather than fading in. Its removal is at once: a closed bar has already left, and a magnifier that New Agent Task takes over leaves no trace over the panel.
                                .transition(.asymmetric(insertion: .scale(scale: 0.1, anchor: .topTrailing), removal: .identity))
                        }
                        PageZoomIndicatorView(indicator: windowModel.zoomIndicator)
                        PageQuestionLayer(session: session)
                    }
                    .padding(.top, panelsTop)
                    .padding(.trailing, Self.panelsTrailing)
                    .padding(.leading, isSplit ? PaneCloseButton.clearance : 16)
                    .opacity(hidesPanels ? 0 : 1)
                    .allowsHitTesting(!hidesPanels)
                    .disabled(isCapturingRegion)
                    .accessibilityHidden(while: hidesPanels)
                    .animation(PromptMotion.scrim(reduceMotion: reduceMotion), value: showsCard)
                    .animation(PromptMotion.arrival(reduceMotion: reduceMotion), value: windowModel.isFindBarVisible)
                    .animation(PromptMotion.arrival(reduceMotion: reduceMotion), value: windowModel.isFindPending)
                }
            }
            .overlay {
                PanePromptLayer(prompts: prompts, promptID: tab.id, pageView: tab.webContents.view, isOnScreen: isOnScreen, isFocusedPane: isSelected, isCovered: isCovered,
                                cornerRadius: cornerRadius, leadingClearance: isSplit ? PaneCloseButton.clearance : 0,
                                trailingCornerReach: hasAgentIndicator ? AgentActivityIndicator.reach : 0, barHeight: previewBarHeight, selectPane: selectTab)
            }
            .overlay(alignment: .topLeading) {
                if isSplit, !isCapturingRegion {
                    PaneCloseButton { windowModel.closePane(tab) }
                        .padding(PaneCloseButton.inset)
                }
            }
            .onReceive(windowModel.paneTopClearances.$bottoms.map { [id = tab.id] in $0[id] ?? 0 }.removeDuplicates()) { topClearance = $0 }
            .onReceive(tab.heldPopups.$entries.map { !$0.isEmpty }.removeDuplicates()) { hasHeldPopups = $0 }
    }

    /// Where the page's hanging tabs start: at the frame's top edge, or at the preview bar's bottom edge, past the part they hide above their edge.
    private var hangingTop: CGFloat { previewBarHeight > 0 ? previewBarHeight + PanePromptLayer.edgeOverlap : 0 }

    /// The space between the page frame's trailing edge and the find bar's stack.
    private static let panelsTrailing: CGFloat = 16
    /// How far the find bar's mask reaches past the page's leading and bottom edges, which the bar never crosses, so that only the frame's top and trailing edges cut it.
    private static let maskReach: CGFloat = 10_000

    /// The ring that marks the focused pane of a split view, or the faint edge of any other page frame, which fullscreen drops. A frame shared with docked developer tools gets its edge from the dock, around both.
    @ViewBuilder private var frameBorder: some View {
        if isSplit, isSelected {
            PageFrameShape().strokeBorder(theme.tint, lineWidth: 2)
        } else if corners != .all {
            EmptyView()
        } else {
            PageFrameShape().strokeBorder(ArchColor.frameEdge.opacity(isPageFullscreen ? 0 : 1))
        }
    }

    /// Selects the pane's tab unless it is selected already.
    private func selectTab() {
        if windowModel.selectedTabID != tab.id { windowModel.selectTab(tab.id) }
    }
}

/// A pane's page, or its placeholder while another place shows its tab (`ShownElsewhereView`). As the page leaves, its last look takes its place at once as a still, taken before it left (`BrowserSession.release(_:except:then:)`); then the dim and blur come over the still as their opacity and radius grow, and the notice rises into place as it comes in. As the page comes back, it is under the placeholder at once, and the placeholder goes the other way: the notice sinks as it goes, the dim and blur leave the still, and the page takes the still's place. While the window waits for a page another window keeps until its last look is taken, it keeps showing the panes it showed (`BrowserWindowModel.panesUntilArrival`).
private struct PaneSlot<Page: View>: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var tab: Tab
    var closePane: (() -> Void)?
    @ViewBuilder var page: () -> Page
    /// The placeholder's state, or nil while the pane has none.
    @State private var placeholder: ShownElsewhereView.Phase?
    /// The still the placeholder keeps while it leaves, after the window let go of the image.
    @State private var heldImage: NSImage?

    var body: some View {
        // SwiftUI can update this slot before the retained cover replaces it.
        // Its live page must stay in the window that just took it.
        let previous = windowModel.previousPane
        let shows = windowModel.shows(tab) || (previous?.cover == nil && previous?.tab === tab)
        let image = windowModel.shownElsewhereImages[tab.id]
        // Before the page leaves, and in the frame it leaves in, the placeholder is there already with its still sharp over the page, before `arrive()` takes it in, so the pane never shows empty between the page and its still (`BrowserWindowModel.leavingTabID`).
        let leaves = windowModel.leavingTabID == tab.id || !shows
        let phase = placeholder ?? (!leaves || windowModel.arrivingTabID == tab.id ? nil : .hidden(noticeDrop: reduceMotion ? 0 : ShownElsewhereMotion.noticeRise))
        ZStack {
            if shows {
                page()
            } else if phase == nil {
                PageBackgroundView(isEmpty: false)
                    .clipShape(PageFrameShape())
            }
            if let phase {
                // Leaving, the placeholder lies over the page that is back, which takes the clicks and keys.
                ShownElsewhereView(tab: tab, closePane: shows ? nil : closePane, image: image ?? heldImage, phase: phase, isCovered: drivesCover)
                    .allowsHitTesting(!shows && !drivesCover)
                    .accessibilityHidden(while: shows)
                    .transition(.identity)
            }
        }
        .onAppear {
            if shows { windowModel.arrivalDidMount(tab) }
            if let image { heldImage = image }
            if !shows, windowModel.arrivingTabID != tab.id { setPlaceholder(.shown) }
        }
        .onChange(of: drivesCover) { _, drives in
            windowModel.toolsCover = drives ? placeholder.map { .init(tabID: tab.id, phase: $0) } : nil
        }
        // A pane that goes, as when the window selects another tab, takes its cover with it.
        .onDisappear {
            if windowModel.toolsCover?.tabID == tab.id { windowModel.toolsCover = nil }
        }
        .onChange(of: image) { _, image in
            if let image { heldImage = image }
        }
        .onChange(of: shows) { _, shows in
            if shows { leave() } else { arrive() }
        }
        // A wait for the page that another selection ended leaves the placeholder.
        .onChange(of: windowModel.arrivingTabID == tab.id) { _, arriving in
            if !arriving, !windowModel.shows(tab), placeholder == nil { setPlaceholder(.shown) }
        }
    }

    /// Whether the pane hands its still to the window's shared cover.
    private var coversTools: Bool {
        windowModel.placeholderCoversTools && windowModel.selectedTabID == tab.id
    }

    /// Whether the pane drives the window's cover (`BrowserWindowModel.toolsCover`): while its placeholder covers the tools' place too, and while it leaves from there, as the page that is back lies under it.
    private var drivesCover: Bool {
        coversTools || (windowModel.shows(tab) && placeholder != nil && windowModel.toolsCover?.tabID == tab.id)
    }

    /// Changes the placeholder's state, and the window's cover with it while the pane drives that, in the same transaction.
    private func setPlaceholder(_ phase: ShownElsewhereView.Phase?) {
        let drives = drivesCover
        placeholder = phase
        if drives { windowModel.toolsCover = phase.map { .init(tabID: tab.id, phase: $0) } }
    }

    private func updatePlaceholder(_ change: (inout ShownElsewhereView.Phase) -> Void) {
        guard var phase = placeholder else { return }
        change(&phase)
        setPlaceholder(phase)
    }

    private func arrive() {
        setPlaceholder(.hidden(noticeDrop: reduceMotion ? 0 : ShownElsewhereMotion.noticeRise))
        // The still draws first, as the page did, and the dim and the notice come in from there.
        DispatchQueue.main.async {
            guard placeholder != nil, !windowModel.shows(tab) else { return }
            withAnimation(ShownElsewhereMotion.dimArrival(reduceMotion: reduceMotion)) { updatePlaceholder { $0.isDimmed = true } }
            withAnimation(ShownElsewhereMotion.noticeArrival(reduceMotion: reduceMotion)) { updatePlaceholder { $0.showsNotice = true } }
        }
    }

    private func leave() {
        guard placeholder != nil else { return }
        withAnimation(ShownElsewhereMotion.departure(reduceMotion: reduceMotion)) {
            updatePlaceholder {
                $0.noticeDrop = reduceMotion ? 0 : ShownElsewhereMotion.noticeSink
                $0.showsNotice = false
                $0.isDimmed = false
            }
        } completion: {
            guard windowModel.shows(tab) else { return }
            setPlaceholder(nil)
            heldImage = nil
        }
    }
}

/// The placeholder's motion, from the app's own arrivals: the notice rises and sinks as an agent's waiting card does (`AgentCardMotion`, 12 points in, 8 out) on the agent panel's arrival spring (response 0.35, damping 0.82); the dim and blur come in as a prompt's scrim does (`PromptMotion.scrim`), and everything leaves as a prompt does (`PromptMotion.departure`). The still fades with the blur, on the dim's timing. Reduce Motion keeps the blur's radius and only dissolves, on the prompt's reduced timings.
enum ShownElsewhereMotion {
    static let noticeRise: CGFloat = 12
    static let noticeSink: CGFloat = 8
    static let blurRadius: CGFloat = 6
    /// How opaque the page's still, and the docked tools' beside it, are once blurred, over the page background.
    static let stillOpacity: Double = 0.4

    static func dimArrival(reduceMotion: Bool) -> Animation {
        PromptMotion.scrim(reduceMotion: reduceMotion)
    }

    static func noticeArrival(reduceMotion: Bool) -> Animation {
        reduceMotion ? PromptMotion.arrival(reduceMotion: true) : .spring(response: 0.35, dampingFraction: 0.82)
    }

    static func departure(reduceMotion: Bool) -> Animation {
        PromptMotion.departure(reduceMotion: reduceMotion)
    }
}

/// Stands in for a page that another place shows: a pane whose tab another window or an agent panel shows, the selected tab's among them once another window took it (open decision 5), and the agent panel's page once an explicit selection took it elsewhere. Only the place in use shows the live page (window rule 1); here the page's last look, dimmed under a light blur, or the page background before any look was kept, carries a short notice and Bring Back in its middle. Bring Back, a click anywhere on the placeholder, and the tab's sidebar row take the page back here at once with keyboard focus (window rule 2). Reduce Transparency dims without the blur. In a split view, the pane keeps its close control. In a pane, `PaneSlot` moves it through `phase`; in the agent panel it shows at once, and its look comes from the frame's top edge (`PageLookMotion`).
struct ShownElsewhereView: View {
    /// How far the placeholder has come in: the still always shows; the dim with the blur over it, and the notice, which sits `noticeDrop` points below its place while hidden.
    struct Phase: Equatable {
        var isDimmed: Bool
        var showsNotice: Bool
        var noticeDrop: CGFloat

        static let shown = Phase(isDimmed: true, showsNotice: true, noticeDrop: 0)
        static func hidden(noticeDrop: CGFloat) -> Phase { Phase(isDimmed: false, showsNotice: false, noticeDrop: noticeDrop) }
    }

    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var tab: Tab
    /// The pane's close control in a split view, or nil.
    var closePane: (() -> Void)?
    /// Whether the agent panel shows the placeholder, whose Bring Back takes the page back into the panel.
    var inAgentPanel = false
    /// The page's last look in a pane; the agent panel's comes from the window model.
    var image: NSImage? = nil
    var phase = Phase.shown
    /// A covered pane supplies its bounds and picture to the shared cover.
    var isCovered = false
    /// Only the shared cover has the tools' captured surface.
    var tools: DevToolsStill.Placement?
    /// The cover's stills, which the pane and the tools' place hand up in their places (`ShownElsewhereStills`).
    var stills: [ShownElsewhereStill] = []

    var body: some View {
        ZStack {
            if tools == nil && !isCovered { PageBackgroundView(isEmpty: false) }
            if let tools {
                // Include the inset, surfaces and page edge in the same blur.
                // Only the outer frame and notice are drawn over that picture.
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        if !tools.showsWindowBehind { DevToolsSharedFrame(seesThrough: false) }
                        ForEach(stills.indices, id: \.self) { index in
                            let frame = proxy[stills[index].bounds]
                            stills[index].look
                                .frame(width: frame.width, height: frame.height)
                                .offset(x: frame.minX, y: frame.minY)
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
                .compositingGroup()
                .modifier(ShownElsewhereStillBlur(isDimmed: phase.isDimmed, opaque: false))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                // The page that leaves goes once the stills are in (`BrowserWindowModel.stillDidAppear(_:)`).
                .onAppear { if !stills.isEmpty { windowModel.stillDidAppear(tab.id) } }
                .onChange(of: stills.isEmpty) { _, isEmpty in if !isEmpty { windowModel.stillDidAppear(tab.id) } }
            } else if isCovered {
                Color.clear
                    .anchorPreference(key: ShownElsewhereStills.self, value: .bounds) { bounds in
                        let page = PageBackgroundView(isEmpty: false)
                            .overlay { if let image { look(image).clipShape(PageFrameShape()) } }
                            .overlay(PageFrameShape().strokeBorder(ArchColor.frameEdge))
                        return [ShownElsewhereStill(bounds: bounds, look: AnyView(page))]
                    }
            } else if inAgentPanel {
                if let image = windowModel.shownElsewhereImages[tab.id] {
                    look(image)
                        .blur(radius: reduceTransparency ? 0 : ShownElsewhereMotion.blurRadius, opaque: true)
                        // The look comes down over the page background from the frame's top edge once its capture arrives.
                        .transition(PageLookMotion.transition(reduceMotion: reduceMotion))
                        .accessibilityHidden(true)
                }
            } else if let image {
                look(image)
                    .modifier(ShownElsewhereStillBlur(isDimmed: phase.isDimmed, opaque: true))
                    .accessibilityHidden(true)
                    // The page that leaves goes once its still is in (`BrowserWindowModel.stillDidAppear(_:)`).
                    .onAppear { windowModel.stillDidAppear(tab.id) }
            }
            if !isCovered {
                ArchColor.scrim(reduceTransparency ? 0.55 : 0.35)
                    .opacity(phase.isDimmed ? 1 : 0)
                    .accessibilityHidden(true)
                notice
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(PageFrameShape())
        .contentShape(PageFrameShape())
        .onTapGesture { windowModel.bringBack(tab, toAgentPanel: inAgentPanel) }
        .overlay(PageFrameShape().strokeBorder(ArchColor.frameEdge).allowsHitTesting(false))
        .overlay(alignment: .topLeading) {
            if let closePane {
                PaneCloseButton(action: closePane)
                    .padding(PaneCloseButton.inset)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.shownTitle)
        .accessibilityHidden(while: isCovered)
    }

    /// Where the page is in use, and Bring Back.
    private var notice: some View {
        VStack(spacing: 10) {
            Text(windowModel.shownElsewhereNotice(for: tab))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ArchColor.onScrim)
                .multilineTextAlignment(.center)
                // A wide glow sets the white letters off a light page's dim, and is lost in a dark one's.
                .archShadow(.scrimTextWide)
            Button(localized("Bring Back")) { windowModel.bringBack(tab, toAgentPanel: inAgentPanel) }
                .controlSize(.large)
        }
        .padding(20)
        // The notice sits on the dark dim in either appearance, so its button takes the dark appearance's colors to stay legible.
        .environment(\.colorScheme, .dark)
        .opacity(phase.showsNotice ? 1 : 0)
        .offset(y: phase.showsNotice ? 0 : phase.noticeDrop)
    }

    /// The look fills the frame from its top without growing it, as the page filled it: an image that fills by its own size would widen the stack past the page frame. In a pane, the look keeps its size from its top leading corner, where the page was, so a pane that grows or shrinks later, as when docked tools close or open, shows it neither stretched nor squeezed; the agent panel's look fills the panel.
    private func look(_ image: NSImage) -> some View {
        Color.clear
            .overlay(alignment: inAgentPanel ? .top : .topLeading) {
                if inAgentPanel {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: image.size.width, height: image.size.height)
                }
            }
            .clipped()
    }
}

/// The page card or tools panel at its original bounds in the shared cover.
struct ShownElsewhereStill {
    let bounds: Anchor<CGRect>
    let look: AnyView
}

/// The stills that the page's pane and the docked tools' place hand up to the cover over them, which draws them as one picture.
struct ShownElsewhereStills: PreferenceKey {
    static let defaultValue: [ShownElsewhereStill] = []
    static func reduce(value: inout [ShownElsewhereStill], nextValue: () -> [ShownElsewhereStill]) { value += nextValue() }
}

/// Blurs and fades a placeholder's still as one picture: its blur's radius grows as it fades to `ShownElsewhereMotion.stillOpacity` over the surface under it, and no sharp copy of it lies under it to show through. `opaque` keeps a single page's edges solid; the cover's picture, which has the gap between the page and the tools in it, blurs across that gap. Reduce Motion keeps the blur's radius and dissolves the sharp still into the blurred one, as one picture; Reduce Transparency keeps the still sharp and whole under the dim.
private struct ShownElsewhereStillBlur: ViewModifier {
    let isDimmed: Bool
    let opaque: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
        } else if !reduceMotion {
            content
                .blur(radius: isDimmed ? ShownElsewhereMotion.blurRadius : 0, opaque: opaque)
                .opacity(isDimmed ? ShownElsewhereMotion.stillOpacity : 1)
        } else {
            ZStack {
                content
                    .opacity(isDimmed ? 0 : 1)
                content
                    .blur(radius: ShownElsewhereMotion.blurRadius, opaque: opaque)
                    .opacity(isDimmed ? 1 : 0)
            }
            .compositingGroup()
            .opacity(isDimmed ? ShownElsewhereMotion.stillOpacity : 1)
        }
    }
}

/// Takes a pane's tab out of the split view. The tab stays open in the sidebar. The page corner's button (`ArchPageCornerButton`), with the room it takes.
private struct PaneCloseButton: View {
    static let inset = ArchPageCornerButton.inset
    /// How far the control reaches from the pane's leading edge.
    static var reach: CGFloat { inset + ArchPageCornerButton.diameter }
    /// The room that a prompt card and the find bar leave at the pane's leading edge: the control's reach and, past it, the gap the control keeps from the edge, so that neither touches the control or its shadow.
    static var clearance: CGFloat { reach + inset }

    let action: () -> Void

    var body: some View {
        ArchPageCornerButton(symbol: "xmark", label: localized("Remove from Split View"), action: action)
    }
}

// MARK: Dropping a tab on the page area

/// A pane's frame in the window, reported by the page area for a tab dragged over it.
struct PaneFrame: Equatable {
    let tabID: UUID
    let frame: CGRect
}

/// Where a dragged tab opens in split view: its index among the panes on screen, and the half of the pane under the pointer that shows the place.
struct SplitDrop: Equatable {
    let index: Int
    let frame: CGRect
}

/// The panes' frames, left to right.
private struct PaneFramesKey: PreferenceKey {
    static let defaultValue: [PaneFrame] = []

    static func reduce(value: inout [PaneFrame], nextValue: () -> [PaneFrame]) {
        value += nextValue()
    }
}

extension SidebarDragState {
    /// Where `tab` released at `point` opens in split view: before the pane under the pointer over its leading half, after it over its trailing half. `nil` when the tab cannot join the panes on screen, or when a pane would stay where it is.
    @MainActor func splitDrop(of tab: Tab, at point: CGPoint, in windowModel: BrowserWindowModel) -> SplitDrop? {
        guard let paneIndex = paneFrames.firstIndex(where: { $0.frame.contains(point) }) else { return nil }
        let frame = paneFrames[paneIndex].frame
        let isLeading = point.x < frame.midX
        let index = isLeading ? paneIndex : paneIndex + 1
        if let current = paneFrames.firstIndex(where: { $0.tabID == tab.id }) {
            guard index != current, index != current + 1 else { return nil }
        } else if !windowModel.canOpenInSplitView(tab) {
            return nil
        }
        let halves = frame.divided(atDistance: frame.width / 2, from: .minXEdge)
        return SplitDrop(index: index, frame: (isLeading ? halves.slice : halves.remainder).insetBy(dx: SplitDropIndicator.inset, dy: SplitDropIndicator.inset))
    }
}

/// Shows where a tab dragged over the page area opens in split view, over the half of the pane on the side it takes, in the drop target's fill and edge.
struct SplitDropIndicator: View {
    @ObservedObject var sidebarDrag: SidebarDragState

    /// How far the indicator sits inside the half of the pane. Its corners are the pane's, less this, so they stay concentric with the pane's.
    static let inset: CGFloat = 4

    var body: some View {
        if let frame = sidebarDrag.splitDrop?.frame {
            let shape = RoundedRectangle(cornerRadius: PageFrameShape.cornerRadius - Self.inset, style: .continuous)
            shape
                .fill(ArchColor.dropTargetFill)
                .overlay(shape.strokeBorder(ArchColor.dropTargetEdge, lineWidth: 2))
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
