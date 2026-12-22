// The agent panel's page, expanded over the page area with Peek's interaction (docs/agents.md, The agent panel).
// It is its own presentation of the tab the panel holds for `hand_to_user`, not a Peek: Peek's preview, state, and model stay apart. It shares Peek's card measures, growth spring, recede and dimming, rail controls, and dismissal keys and clicks (`PeekMotion`, `PeekRecede`, `PeekRailButton`, `PreviewDismissal`).
// The page grows from its block in the panel at the site's own zoom, and goes back into the block, where it takes the panel's zoom again (`AgentPanelMetrics.handedPageZoom`). The card takes the block's place at its size from its first frame, with the block's Expand Page on its corner, and the block holds the place empty with a notice; Expand Page fades as the card grows, and the rail follows the card's trailing edge in. The card draws over the panel all the way, and its return runs this backward.
import Agent
import Controls
import AppKit
import SwiftUI

/// The state of the agent panel's expanded page: which tab, the block's frame it grows from and returns to, and whether it is expanded or on its way back.
struct AgentPageExpansion: Equatable {
    enum Phase: Equatable {
        case expanded
        /// Going back into the panel's block; the expansion ends once the card has settled there (`PeekMotion.dismissalDuration`).
        case collapsing
    }

    let tabID: UUID
    /// The panel block's frame in the window's coordinates, from its bottom left corner, or nil to grow from the page area's center.
    let sourceRectInWindow: CGRect?
    var phase: Phase
    /// Whether the page's last look covers it on its way back, so that it can take the panel's zoom unseen (`BrowserWindowModel.agentPageReturnImage`).
    var hidesPage = false
    /// Whether the page keeps the panel's zoom until the expanded card holds it, so that the block, which may still show the page for a moment, never shows it at its site's zoom (`BrowserWindowModel.agentPageReachedCard(_:)`).
    var waitsForCard = false

    var isExpanded: Bool { phase == .expanded }

    /// Expand: only a tab the panel shows now expands, keeping the panel's zoom until the card holds it while `waitsForCard`. Expanding the tab on its way back turns it around in place; while another tab expands, nothing changes.
    static func expanding(_ current: AgentPageExpansion?, tabID: UUID, from source: CGRect?, panelShowsTab: Bool, waitsForCard: Bool = false) -> AgentPageExpansion? {
        guard panelShowsTab else { return current }
        guard let current else { return AgentPageExpansion(tabID: tabID, sourceRectInWindow: source, phase: .expanded, waitsForCard: waitsForCard) }
        guard current.tabID == tabID else { return current }
        return AgentPageExpansion(tabID: tabID, sourceRectInWindow: current.sourceRectInWindow, phase: .expanded)
    }

    /// Collapse: an expanded page starts back into the panel, under its last look when `hidesPage`.
    static func collapsing(_ current: AgentPageExpansion?, hidesPage: Bool = false) -> AgentPageExpansion? {
        guard var current else { return nil }
        current.phase = .collapsing
        current.hidesPage = hidesPage
        return current
    }

    /// The card has settled in the panel's block: the expansion of `tabID` ends, unless it was turned around meanwhile.
    static func finishing(_ current: AgentPageExpansion?, tabID: UUID) -> AgentPageExpansion? {
        current?.tabID == tabID && current?.phase == .collapsing ? nil : current
    }

    /// The panel let go of `tabID`, as when the step ends, the tab closes, or a selection takes it elsewhere: its expansion ends at once.
    static func ending(_ current: AgentPageExpansion?, tabID: UUID) -> AgentPageExpansion? {
        current?.tabID == tabID ? nil : current
    }

    /// The zoom of the page of `tabID` for this window (`EngineWebContents.placementZoom`): the panel's own while the panel shows it in its block, until the expanded card holds it, and already on its way back while its last look hides it, so that the change never shows; the site's, nil, while it is expanded, on its way back in view, or anywhere else.
    static func placementZoom(of tabID: UUID, panelShowsTab: Bool, expansion: AgentPageExpansion?) -> Double? {
        guard panelShowsTab else { return nil }
        if let expansion, expansion.tabID == tabID, expansion.isExpanded ? !expansion.waitsForCard : !expansion.hidesPage { return nil }
        return AgentPanelMetrics.handedPageZoom
    }
}

/// The expanded agent page over the page area: the tab's live page on a card with a rail, grown from the panel's block with Peek's spring, the page area and the panel receding under it. Close, Escape, or a click outside the card take it back into the block with the reverse motion; Open in Small Window moves the tab into a small window of its own. The tab's cards, such as a passkey or sign-in step, show over the card, as over a pane.
struct AgentPageExpansionOverlay: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var tab: Tab
    /// Observed so that Escape leaves the tab's card to the card.
    @ObservedObject var prompts: TabPromptQueue
    let session: BrowserSession
    @State private var sourceRectInPanel: CGRect?
    @State private var appeared = false
    @State private var cardFrameInWindow: CGRect = .zero
    @State private var isMoving = false

    private var expansion: AgentPageExpansion? {
        windowModel.agentPageExpansion.flatMap { $0.tabID == tab.id ? $0 : nil }
    }

    private var isExpanded: Bool { appeared && expansion?.isExpanded == true }

    private var motion: Animation? {
        guard !reduceMotion else { return nil }
        guard expansion?.sourceRectInWindow != nil else { return .easeOut(duration: PagePreviewOverlay.fadeDuration) }
        return PeekMotion.spring(closing: expansion?.isExpanded != true)
    }

    var body: some View {
        GeometryReader { geometry in
            let railWidth = PeekMotion.railWidth
            let card = PeekMotion.cardSize(in: geometry.size)
            // The block's frame in the card's stack: worked out from the window's coordinates at once, so the card stands over the block from its first frame, and then as the stack reports it.
            let source = sourceRectInPanel ?? initialSource(in: geometry, card: card)
            let presentation = PeekMotion.presentation(card: card, source: source, isSettled: isExpanded || reduceMotion,
                                                       sourceCornerRadius: source == nil ? nil : AgentOutputBlock.cornerRadius)
            let showsCard = prompts.current(for: tab.id) != nil
            HStack(alignment: .top, spacing: PeekMotion.controlGap) {
                WebContentsHostView(contentView: tab.webContents.view, cornerRadius: presentation.cornerRadius, hidesPageFromAccessibility: !isExpanded || showsCard,
                                    screenTime: ScreenTimePage(tab: tab), onScreenTimeBlock: { tab.webContents.mediaSession.pause() })
                    .frame(width: card.width, height: card.height)
                    // The card's frame in the window's content view, where Open in Small Window grows the small window from.
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrameInWindow = $0 }
                    // On the way back the page's last look covers it, while it takes the panel's zoom unseen.
                    .overlay(alignment: .top) {
                        if expansion?.hidesPage == true, let image = windowModel.agentPageReturnImage {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                                .frame(width: card.width, height: card.height, alignment: .top)
                                .clipped()
                                // It covers the page at once, as the page takes the panel's zoom; a fade with the card's spring would show the page change.
                                .transition(.identity)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(height: presentation.height, alignment: .top)
                    // The card leaves the block showing the block's look at the panel's zoom and crosses over to the page at its site's zoom as it grows, and back as it lands, with Peek's source image crossfade (`PeekMotion.sourceSnapshotMotion`), so the page's size never changes in one frame on the way. Reduce Motion shows the page at once.
                    .overlay(alignment: .top) {
                        if let image = windowModel.agentPageBlockImage {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                                .clipped()
                                .opacity(isExpanded || reduceMotion ? 0 : 1)
                                .animation(PeekMotion.sourceSnapshotMotion(closing: !isExpanded, reduceMotion: reduceMotion), value: isExpanded)
                                .transition(.identity)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .modifier(PeekCardSurface(cornerRadius: presentation.cornerRadius, isRaised: isExpanded))
                    // The block's Expand Page rides on the card's corner at its own size from the block, and fades as the card grows; it comes back as the card lands.
                    .overlay(alignment: .topTrailing) {
                        ArchPageCornerButton(symbol: "arrow.up.left.and.arrow.down.right", label: localized("Expand Page"), action: {})
                            .padding(ArchPageCornerButton.inset)
                            .modifier(PeekCounterScale(scale: presentation.scale, anchor: .topTrailing))
                            .opacity(isExpanded || reduceMotion ? 0 : 1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    // The tab's own cards, as a passkey or sign-in step, show over the expanded page as over a pane.
                    .overlay {
                        PanePromptLayer(prompts: prompts, promptID: tab.id, pageView: tab.webContents.view, isOnScreen: true, isFocusedPane: true,
                                        isCovered: !isExpanded, cornerRadius: PeekMotion.cornerRadius, leadingClearance: 0, selectPane: {})
                    }
                    .allowsHitTesting(isExpanded)
                VStack(spacing: 10) {
                    PeekRailButton(symbol: "xmark", label: localized("Return to Agent Panel"), action: windowModel.collapseAgentPage)
                    // As a preview's card does, the card opens the page as a tab of this window; a small window is the second choice.
                    PeekRailButton(symbol: "arrow.up.left.and.arrow.down.right", label: localized("Open as Tab"), action: openAsTab)
                    PeekRailButton(symbol: "macwindow", label: localized("Open in Small Window"), action: openInSmallWindow)
                }
                .disabled(!isExpanded)
                .frame(width: PeekMotion.controlSize)
                // The rail keeps its size and follows the card's trailing edge, coming in as the card grows and going as it lands.
                .modifier(PeekCounterScale(scale: presentation.scale, anchor: .topLeading))
                .opacity(isExpanded ? 1 : 0)
            }
            .frame(width: card.width + railWidth, height: presentation.height, alignment: .top)
            // The presentation scales; the live page keeps its viewport.
            .scaleEffect(presentation.scale, anchor: PeekMotion.scaleAnchor(cardWidth: card.width))
            .offset(presentation.offset)
            .frame(width: card.width + railWidth, height: card.height, alignment: .top)
            .overlay(alignment: .topLeading) {
                PeekLoadingIndicator(isLoading: tab.isLoading)
                    .frame(width: 128, height: 4)
                    .offset(x: card.width / 2 - 64, y: -(PeekMotion.verticalInset + 4) / 2)
                    .opacity(isExpanded ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .opacity(source != nil || expansion?.sourceRectInWindow == nil ? 1 : 0)
            .onAppear { if source != nil { windowModel.agentPageCardDidPlace(tab) } }
            .animation(motion, value: isExpanded)
            // A page that changed its view while the card grew can keep that size, which the engine corrects once the page is at its own size.
            .transaction(value: isExpanded) { transaction in
                guard isExpanded else { return }
                let webContents = tab.webContents
                transaction.addAnimationCompletion(criteria: .removed) { webContents.viewDidEndScale() }
            }
            // The rail counts as the card, so its buttons are not outside clicks.
            .background(PreviewDismissal(close: windowModel.collapseAgentPage,
                                         ignoresEscape: { windowModel.isTabSwitcherVisible || prompts.current(for: tab.id) != nil },
                                         closesOnOutsideClick: true,
                                         cardTrailingInset: railWidth,
                                         controlsSize: CGSize(width: PeekMotion.controlSize, height: PeekMotion.controlSize * 3 + 20),
                                         blocksContent: { !isExpanded },
                                         sourceRectInWindow: expansion?.sourceRectInWindow,
                                         sourceGeometryChanged: receiveSourceRect))
            .position(x: (geometry.size.width + railWidth) / 2, y: geometry.size.height / 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(tab.shownTitle)
        .accessibilityHidden(while: !isExpanded)
        .onAppear {
            if expansion?.sourceRectInWindow == nil || reduceMotion {
                appeared = true
                windowModel.agentPageCardDidPlace(tab)
            }
            windowModel.agentPageReachedCard(tab)
            windowModel.focusAgentPage(tab)
        }
    }

    /// The block's frame in the card's stack, from its frame in the window: the stack is centered in the page area, as wide as the card and its rail and as tall as the card.
    private func initialSource(in geometry: GeometryProxy, card: CGSize) -> CGRect? {
        guard let rect = expansion?.sourceRectInWindow, let content = windowModel.nsWindow?.contentView else { return nil }
        let area = geometry.frame(in: .global)
        let top = content.isFlipped ? rect.minY : content.bounds.height - rect.maxY
        return CGRect(x: rect.minX - area.minX - (area.width - card.width) / 2, y: top - area.minY - (area.height - card.height) / 2,
                      width: rect.width, height: rect.height)
    }

    private func receiveSourceRect(_ rect: CGRect) {
        sourceRectInPanel = rect
        guard !appeared else { return }
        // The card first draws at the block's frame, over the block, then grows from there.
        windowModel.agentPageCardDidPlace(tab)
        DispatchQueue.main.async { appeared = true }
    }

    /// Opens the page as this window's selected tab, which closes the card and leaves the panel the page's last look with Bring Back, as choosing the tab in the sidebar does.
    private func openAsTab() {
        guard isExpanded, !isMoving else { return }
        windowModel.selectTab(tab.id)
        windowModel.focusPage()
    }

    /// Takes the page's last look, then lets the page leave the expanded card and shows it in a small window that grows from the card's frame on the screen with that look over its page, as the panel block's move did, or, with Reduce Motion, appears without growing. A capture that does not arrive within a short time does not hold the move back, and a page the card no longer shows by then stays where it is.
    private func openInSmallWindow() {
        guard isExpanded, !isMoving else { return }
        isMoving = true
        var hasMoved = false
        let move = { (image: NSImage?) in
            guard !hasMoved else { return }
            hasMoved = true
            guard windowModel.agentPageExpansion?.tabID == tab.id, windowModel.agentPageExpansion?.isExpanded == true else { isMoving = false; return }
            let source = reduceMotion ? nil : cardScreenFrame
            withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .easeOut(duration: 0.25)) {
                if session.moveAgentPanelTabToSmallWindow(tab, from: windowModel, growingFrom: source, snapshot: image) == nil { isMoving = false }
            }
        }
        tab.webContents.captureViewport { image in
            if Thread.isMainThread { move(image) } else { DispatchQueue.main.async { move(image) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { move(nil) }
    }

    /// The expanded card's frame in screen coordinates, or nil while it has none.
    private var cardScreenFrame: CGRect? {
        guard let window = windowModel.nsWindow, let content = window.contentView, !cardFrameInWindow.isEmpty else { return nil }
        let local = content.isFlipped ? cardFrameInWindow
            : CGRect(x: cardFrameInWindow.minX, y: content.bounds.height - cardFrameInWindow.maxY, width: cardFrameInWindow.width, height: cardFrameInWindow.height)
        return window.convertToScreen(content.convert(local, to: nil))
    }
}

/// Undoes the presentation's scale for a control on a card, about `anchor`, so the control keeps its size while it follows the scaled card's edge. The scale animates as the card's does, so the two stay in step on the way.
struct PeekCounterScale: GeometryEffect {
    var scale: CGFloat
    let anchor: UnitPoint
    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        let factor = 1 / max(0.01, scale)
        let x = anchor.x * size.width, y = anchor.y * size.height
        return ProjectionTransform(CGAffineTransform(translationX: x, y: y).scaledBy(x: factor, y: factor).translatedBy(x: -x, y: -y))
    }
}
