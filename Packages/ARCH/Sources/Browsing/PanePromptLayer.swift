// Shows a tab's oldest prompt as a card over the tab's pane, in either kind of window and in each pane of a split view. The card hangs from 3 points above the page frame, in the window's margin, which a page cannot draw in, and comes down from behind that line, or, while an agent uses the tab, hangs below the tab-in-use banner, so that neither covers the other, and below the agents indicator where it would reach under it; the dimming takes the page's events while the rest of the window works on. The tab's next prompt follows once the card has left, under the same dimming. A card that shows again, as after the user comes back to its tab, shows at once with its page. A page's file chooser shows its open or save panel as a sheet on the window instead, without the dimming. A prompt that the page does not wait for (`PromptContent.blocksPage`) shows at the pane's top trailing corner without the dimming, and leaves the page its events and keys.
import AppKit
import Combine
import SwiftUI

/// The layer over one pane that shows its tab's oldest prompt as a `PromptCard` with the dimming behind it. `SplitView` puts one on each pane, and the preview panel one over a popup of a tab's page, for the popup's own prompts (`PagePreview.promptID`).
struct PanePromptLayer: View {
    /// How far the card reaches above the page frame into the window's margin.
    static let edgeOverlap: CGFloat = 3

    @ObservedObject var prompts: TabPromptQueue
    /// The key of the prompts in the queue: the tab's ID, or a popup's `promptID`.
    let promptID: UUID
    /// The page the card holds: the tab's, or the popup's.
    let pageView: NSView
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Whether the window shows the tab's page now (`BrowserWindowModel.tabsOnScreen`).
    let isOnScreen: Bool
    /// Whether the pane is the window's focused pane, whose card alone takes the keys.
    let isFocusedPane: Bool
    /// Whether something covers the pane's page, the preview panel, when the card waits.
    let isCovered: Bool
    /// The page frame's radius, or 0 while the page fills the window.
    let cornerRadius: CGFloat
    /// The room the card leaves at the pane's leading edge for the pane's close control, or 0 without one.
    let leadingClearance: CGFloat
    /// How far a control over the pane's top trailing corner reaches from the pane's top and trailing edges, the agents indicator's, or 0 without one; a card that would come under it hangs below it.
    var trailingCornerReach: CGFloat = 0
    /// The height of the device preview's bar at the pane's top, or 0 without one; the card hangs below it.
    var barHeight: CGFloat = 0
    /// Selects the pane's tab, as a click on its page does.
    let selectPane: () -> Void

    /// The prompt the card shows, which lags the queue while a card leaves.
    @State private var displayed: PromptState?
    @State private var isArriving = false
    @State private var takesFocusOnShow = false
    @State private var paneSelected = false
    @State private var focusRequests = 0
    @State private var hasFocus = false
    /// Set while the card was asked to take the focus and does not have it yet.
    @State private var awaitsFocus = false
    /// The next card, which arrives once the one before it has left.
    @State private var pendingShow: DispatchWorkItem?
    /// The file chooser whose panel shows as a sheet on the window.
    @State private var shownPanel: PromptState?
    /// The bottom edge of the tab-in-use banner over the pane, or 0 without one (`PaneTopClearances`).
    @State private var topClearance: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The prompt the pane should show now.
    private var target: PromptState? {
        PromptPresentation.shownPrompt(in: prompts, tabID: promptID, isOnScreen: isOnScreen, isCovered: isCovered)
    }

    /// The prompt the pane should show as a card now: any but a file chooser, whose panel shows instead.
    private var cardTarget: PromptState? {
        target?.panel == nil ? target : nil
    }

    /// Whether the find bar's or the question popover's field over the pane's page has the focus while the card does not. Only the focused pane has those fields.
    private var isPageFieldFocused: Bool {
        paneSelected && !hasFocus && !windowModel.focusedPageFields.isEmpty
    }

    /// Whether the card that shows holds its page, with the dimming and the keys.
    private var holdsPage: Bool {
        displayed?.content.blocksPage == true
    }

    var body: some View {
        let isDimmed = cardTarget?.content.blocksPage == true
        GeometryReader { proxy in
            ZStack(alignment: .top) {
                ZStack {
                    if isDimmed {
                        PromptScrim(cornerRadius: cornerRadius, onMouseDown: activate)
                            .transition(.opacity)
                    }
                }
                .padding(.top, Self.edgeOverlap)
                .animation(PromptMotion.scrim(reduceMotion: reduceMotion), value: isDimmed)
                if let displayed {
                    let cardWidth = PromptLayout.cardWidth(inPaneWidth: proxy.size.width - leadingClearance)
                    let offset = PromptLayout.cardOffset(inPaneWidth: proxy.size.width, cardWidth: cardWidth, leadingClearance: leadingClearance,
                                                         atTrailingEdge: !displayed.content.blocksPage && displayed.content.kind != .deviceFrames)
                    // Below the tab-in-use banner while an agent uses the tab, so that neither covers the other, and below the agents indicator when the card would reach under it.
                    let top = PromptLayout.cardTop(belowClearance: max(topClearance, barHeight), cornerReach: trailingCornerReach,
                                                   trailingGap: (proxy.size.width - cardWidth) / 2 - offset)
                    PromptCard(state: displayed, width: cardWidth,
                               maxHeight: PromptLayout.maximumHeight(inPaneHeight: proxy.size.height, top: top), isFocusedPane: isFocusedPane,
                               isArriving: isArriving, takesFocusOnAppear: takesFocusOnShow, canFocusOnAppear: { takesFocusNow(displayed) }, focusRequests: focusRequests,
                               onFocusChange: focusDidChange, onAnswer: { prompts.answer(displayed.id, with: $0) })
                        // Centered in the pane, as the page frame and the dimming are, or at its trailing edge for a card that leaves the page working, except the device frames' question, which is centered over the device, and moved toward the trailing edge as far as the leading room needs.
                        .offset(x: offset)
                        // The layer starts `edgeOverlap` above the pane, so a card below a banner moves down by that too.
                        .padding(.top, top > 0 ? top + Self.edgeOverlap : 0)
                        .simultaneousGesture(TapGesture().onEnded { if !isFocusedPane { activate() } })
                        .id(displayed.id)
                        .transition(PromptMotion.transition(reduceMotion: reduceMotion))
                        .zIndex(1)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height + Self.edgeOverlap, alignment: .top)
            // The card comes from behind the line 3 points above the page frame.
            .clipped()
            .offset(y: -Self.edgeOverlap)
        }
        .background(PromptFocusGuard(isEngaged: holdsPage, pageView: pageView, isPageFieldFocused: isPageFieldFocused,
                                     requestCardFocus: requestFocus).allowsHitTesting(false))
        .onAppear {
            paneSelected = isFocusedPane
            sync()
            syncPanel()
        }
        .onChange(of: target?.id) {
            sync()
            syncPanel()
        }
        // The tab-in-use banner's bottom edge in this pane, which the card hangs below.
        .onReceive(windowModel.paneTopClearances.$bottoms.map { [promptID] in $0[promptID] ?? 0 }.removeDuplicates()) { topClearance = $0 }
        // A file chooser's panel waits while the window shows another sheet, as another pane's panel or the print panel, or one of Arch's window cards.
        .onReceive(windowModel.windowCards.$entries.map(\.isEmpty).removeDuplicates().receive(on: DispatchQueue.main)) { _ in syncPanel() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { notification in
            guard notification.object as? NSWindow === windowModel.nsWindow else { return }
            syncPanel()
        }
        .onChange(of: isFocusedPane) { _, isFocused in
            paneSelected = isFocused
            if isFocused, holdsPage { requestFocus() }
        }
        .onChange(of: windowModel.promptFocusRequests) {
            if isFocusedPane, holdsPage { requestFocus() }
        }
        // The buttons that grant something arm again after the window comes forward.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard let displayed, notification.object as? NSWindow === windowModel.nsWindow else { return }
            displayed.arming.restart(at: Date())
        }
        // A card whose content follows Arch's notification permission takes it again when the permission changes while it shows, as after the user turns notifications on in System Settings. `@Published` reports a change before the value changes, so the card takes it on the next turn of the main queue.
        .onReceive(windowModel.session.notificationAuthorization.$status.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)) { _ in
            displayed?.remake()
        }
        .onDisappear {
            paneSelected = false
            pendingShow?.cancel()
            focusDidChange(false)
            endPanel()
        }
    }

    // MARK: Showing and leaving

    /// Follows the queue: the card that should show arrives, and one that was answered leaves first. A card that only hides, as under the preview panel, goes at once, and quitting takes every card at once. A card that waits for the one before it to leave waits no more once the pane should show another prompt or none, as when its page is covered meanwhile. The fields of a prompt that ended keep their text until its card has gone, and then let it go, so a password does not stay in memory.
    private func sync() {
        let next = cardTarget
        pendingShow?.cancel()
        pendingShow = nil
        guard next?.id != displayed?.id else { return }
        guard let current = displayed else { return show(next) }
        // A card that ends while it awaits the focus still gets it on its way out, so it counts as one that has it.
        let hadFocus = hasFocus || awaitsFocus
        awaitsFocus = false
        // A card on its way out no longer reports that it lost the focus. A record left behind would let a later card take the keys from a field the user types in.
        if hasFocus { focusDidChange(false) }
        let hasEnded = !prompts.contains(current.id)
        guard prompts.isAccepting, hasEnded else {
            withoutAnimation { displayed = nil }
            if hasEnded { current.fieldValues = [:] }
            return show(next)
        }
        withAnimation(PromptMotion.departure(reduceMotion: reduceMotion)) { displayed = nil }
        let departure = PromptMotion.departureDuration(reduceMotion: reduceMotion)
        DispatchQueue.main.asyncAfter(deadline: .now() + departure) { current.fieldValues = [:] }
        // With no more prompts, or a next card that leaves the page working, the keys return to the page. Before another card the leaving one lets go of them, so that the next takes them unless the user gives them to a field or another pane first. A card that kept them would hold them past the next one's arrival, or SwiftUI would pass them to another field of the window as it goes. Both wait for this update to end, since SwiftUI may still give the leaving card the focus in it.
        if PromptPresentation.returnsKeysToPage(hadFocus: hadFocus, next: next) {
            windowModel.focusPage()
        } else if hadFocus {
            DispatchQueue.main.async { windowModel.nsWindow?.makeFirstResponder(nil) }
        }
        guard let next else { return }
        let work = DispatchWorkItem { [prompts, promptID] in
            guard prompts.current(for: promptID)?.id == next.id else { return }
            show(next)
        }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + departure, execute: work)
    }

    /// Shows a card: the first time with its motion, after its page leaves fullscreen and the pane's region capture ends, and later at once. A prompt with a maker takes its content again each time, from what is true then, and again while it shows when Arch's notification permission changes, and the buttons that grant something arm again each time. The card takes the focus as the focus rules allow, and VoiceOver announces one that shows without it.
    private func show(_ state: PromptState?) {
        guard let state, prompts.isAccepting else { return }
        let isFirst = PromptPresentation.markAppeared(state)
        if isFirst {
            if windowModel.fullscreenTabID == promptID { windowModel.exitPageFullscreen() }
            if windowModel.regionCaptureTabID == promptID { windowModel.cancelRegionCapture() }
        }
        state.remake()
        state.arming.restart(at: Date())
        // A card that leaves its page working leaves it the keys too.
        let takesFocus = state.content.blocksPage && canTakeFocus()
        isArriving = isFirst
        takesFocusOnShow = takesFocus
        awaitsFocus = takesFocus
        if isFirst {
            withAnimation(PromptMotion.arrival(reduceMotion: reduceMotion)) { displayed = state }
        } else {
            withoutAnimation { displayed = state }
        }
        if isFirst, !takesFocus { announce(state) }
    }

    /// The focus rules for a card that shows (`PromptPresentation.takesFocus`). While the palette is open, its field keeps the keys, and closing it gives them to the card (`BrowserWindowModel.focusPage()`). Before the window is known, as when the window first shows with its tab's card, the focused pane's card takes it, as selecting a tab gives it.
    private func canTakeFocus() -> Bool {
        guard paneSelected, windowModel.commandPaletteMode == nil else { return false }
        guard let window = windowModel.nsWindow else { return true }
        return PromptPresentation.takesFocus(firstResponder: window.firstResponder, pageView: pageView, window: window,
                                             isFocusedPane: paneSelected, isPageFieldFocused: isPageFieldFocused)
    }

    /// Whether the card still takes the focus once it is in the window: since it showed, its prompt may have ended, or the user may have picked a field.
    private func takesFocusNow(_ state: PromptState) -> Bool {
        guard prompts.contains(state.id) else { return false }
        awaitsFocus = canTakeFocus()
        return awaitsFocus
    }

    /// Page words that the announcement reads are said to come from their author when that is not the asker, as for an embedded page, as the card's box of page words says.
    private func announce(_ state: PromptState) {
        let content = state.content
        let words = content.title == nil ? content.pageText : nil
        let label = "\(content.kind.accessibilityName), \(words?.author ?? content.identity.name)"
        let subject = content.title ?? words.map { String($0.text.prefix(200)) }
        AccessibilityNotification.Announcement(subject.map { "\(label): \($0)" } ?? label).post()
    }

    // MARK: File choosers

    /// Shows the panel of the pane's file chooser as a sheet on the window once the window shows no other sheet or window card, and ends it with Cancel once the pane should no longer show it, as when its tab leaves the screen or the prompt ended without the user. A panel cannot wait to show again, so the page gets no file and can ask again.
    private func syncPanel() {
        let next = target?.panel == nil ? nil : target
        if shownPanel != nil, shownPanel?.id != next?.id { endPanel() }
        guard let next, shownPanel == nil, prompts.isAccepting, let panel = next.panel, let window = windowModel.nsWindow, window.attachedSheet == nil,
              !WindowCards.isShowing(on: window) else { return }
        shownPanel = next
        panel.beginSheetModal(for: window) { [prompts] response in
            if shownPanel?.id == next.id { shownPanel = nil }
            prompts.answer(next.id, with: PromptAnswer(buttonID: response == .OK ? "choose" : "cancel"))
        }
    }

    /// Ends the shown panel with Cancel. AppKit runs its completion before this returns.
    private func endPanel() {
        guard let panel = shownPanel?.panel else { return }
        shownPanel = nil
        panel.sheetParent?.endSheet(panel, returnCode: .cancel)
    }

    // MARK: Focus

    /// Asks the card to take the focus, unless its prompt has ended and it is about to leave.
    private func requestFocus() {
        guard let displayed, prompts.contains(displayed.id) else { return }
        awaitsFocus = !hasFocus
        focusRequests += 1
    }

    /// A click on the dimming or on another pane's card selects the pane's tab and gives the card the focus.
    private func activate() {
        selectPane()
        requestFocus()
    }

    /// The window knows which tab's card has the focus, so the floating sidebar does not count a card's field as sidebar text being edited.
    private func focusDidChange(_ isFocused: Bool) {
        hasFocus = isFocused
        if isFocused { awaitsFocus = false }
        if isFocused {
            if windowModel.focusedPromptTabID != promptID { windowModel.focusedPromptTabID = promptID }
        } else if windowModel.focusedPromptTabID == promptID {
            windowModel.focusedPromptTabID = nil
        }
    }

    private func withoutAnimation(_ change: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, change)
    }
}
