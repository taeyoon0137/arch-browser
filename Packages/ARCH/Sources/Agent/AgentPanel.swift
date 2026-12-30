// The agent panel shows an in-app session's conversation in the browser's trailing column (docs/agents.md, The agent panel).
// Its header shows the title and separate mode and tab-range menus. Session details hold the model, place, and sites; Session actions also opens shared tabs. The mode the user picks acts at once, lower or higher.
// The transcript shows the user's messages in bubbles at the trailing edge, replies as the page reader does, collapsed thinking, steps with a mark and plain words for a step that did not go through, errors, and each turn's model and tokens.
// The oldest waiting card is pinned above the message field and takes only the room it needs, up to a share of the panel; its buttons stay in view while its facts scroll. A question of the agent shows inside the message box instead (`AgentQuestionPrompt`), unless a message is already being written there.
// Cards cover approvals, questions, tab sharing, downloads, and external links. Queued messages have Send Now and Remove.
// Take Over and Hand Back control the session: while the user has control, a strip above the transcript says so with Hand Back, and an ended session's strip offers New Agent Task. The session's watches on tabs show in a strip there too, each with Stop. The next-message field's Send becomes Stop while a turn runs.
import AgentControl
import AI
import AppKit
import Combine
import Controls
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Shows an in-app agent session, its decisions, transcript, and message field.
public struct AgentSessionPanel: View {
    @ObservedObject var service: AgentService
    @ObservedObject var session: AgentSession
    @ObservedObject private var approvals: AgentApprovals
    @ObservedObject private var settings = AIService.shared.settings
    let actions: AgentPanelActions
    private let keepTabs: (() -> Void)?
    private let close: (() -> Void)?
    private let accessNamespace: Namespace.ID?
    @State private var problem: String?
    @State private var showsSharedTabs = false
    @State private var sharingProblem: String?
    @State private var deleting: AgentSession?
    @Namespace private var panel
    @State private var underlap = EdgeInsets()
    @State private var edgeUpdates = PassthroughSubject<NSScrollView, Never>()
    @State private var isUserScrolling = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var conversationHeight: CGFloat = 0
    @State private var panelHeight: CGFloat = 0
    /// Whether the first waiting question took the message box, decided once as it came, so that a typed answer never changes fields.
    @State private var questionPlace: (id: UUID, isInBox: Bool)?
    /// The offered answer that Return sends, which ↑ and ↓ move while the field is empty.
    @State private var pickedAnswer: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var showsDetails = false
    /// The title while the user renames the task in the title bar.
    @State private var editedTitle: String?
    @FocusState private var isTitleFocused: Bool
    @State private var isMessageFocused = false
    @Environment(\.agentFieldFocusRequest) private var focusRequest

    public init(service: AgentService, session: AgentSession, actions: AgentPanelActions, keepTabs: (() -> Void)? = nil, accessNamespace: Namespace.ID? = nil,
                close: (() -> Void)? = nil) {
        self.close = close
        self.service = service
        self.session = session
        approvals = service.approvals
        self.actions = actions
        self.keepTabs = keepTabs
        self.accessNamespace = accessNamespace
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                if let strip = statusStrip { strip }
                // Watches the agent left on tabs keep running between turns, so they stay in view with Stop until they end.
                let watches = service.watchRows(of: session)
                if !watches.isEmpty {
                    AgentWatchStrip(watches: watches, stop: { service.stopWatch($0, of: session) }, stopAll: { service.stopAllWatches(of: session) })
                }
            }
            .zIndex(1)
            VStack(spacing: 0) {
                transcript
                    .frame(minHeight: pendingCards.isEmpty ? nil : Self.minimumTranscriptHeight)
                // The messages that wait stand above the question, which is answered first and so lies next to the message field.
                if !session.queuedMessages.isEmpty {
                    // The conversation above makes room and uncovers the box.
                    queued.transition(reduceMotion ? .opacity.animation(Self.arrival(true)) : AgentCardMotion.covering)
                }
                if let card = pendingCards.first, boxQuestion == nil {
                    // A card takes its share of the room below the header and above the input, leaving a readable line of transcript.
                    AgentHeightCap(maxHeight: pendingCardHeight(for: card)) {
                        pendingDecision(card)
                    }
                    .layoutPriority(1)
                    // A card rises above the message field as it comes, and what stands above covers an answered one, as after Done or Cancel on a hand-off, as it goes; Reduce Motion only fades.
                    .transition(reduceMotion ? .opacity.animation(Self.arrival(true)) : AgentCardMotion.transition(false, isUnderBox: !session.queuedMessages.isEmpty))
                }
            }
            .animation(reduceMotion ? nil : Self.arrival(false), value: pendingCards.first?.id)
            .animation(reduceMotion ? nil : Self.arrival(false), value: session.queuedMessages)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { conversationHeight = $0 }
            composer
        }
        .coordinateSpace(.named(panel))
        // The box changes size with a question and the conversation follows it; Reduce Motion changes both at once.
        .animation(reduceMotion ? nil : Self.arrival(false), value: boxQuestion?.id)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        .onChange(of: pendingCards.first?.id, initial: true) { placeQuestion() }
        // A file dropped anywhere on the session, as on its transcript, joins the message being written, as on its field.
        .modifier(AgentPanelDropTarget(receive: receiveDrop, isEnabled: !session.hasEnded))
        .task(id: settings.agentModelSources) { await AIService.shared.refreshAgentModels() }
        // Escape, or ⌘. where the system sends it as the same command, stops the running turn while the panel has focus.
        .onExitCommand { if session.isTurnRunning { session.stop() } }
        .background { shortcuts }
        .environment(\.openURL, OpenURLAction { url in
            actions.openLink(url)
            return .handled
        })
        .confirmAgentSessionDeletion($deleting) { reviewed in
            Task { await service.deleteSession(reviewed.id) }
        }
    }

    private func receiveDrop(_ providers: [NSItemProvider]) {
        AgentDropText.append(providers, to: $session.messageDraft, attachments: $session.messageAttachments,
                             service: service, privateSessionID: session.privateSessionID) { [session] in !session.hasEnded }
    }

    // MARK: Keyboard

    /// The panel's shortcuts while it shows: ⌘. stops a running turn, and ⌥⌘T takes the session over or hands it back. No menu of the app uses either.
    private var shortcuts: some View {
        ZStack {
            Button(localized("Stop")) { session.stop() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(!session.isTurnRunning)
            Button(session.isTakenOver ? localized("Hand Back") : localized("Take Over"), action: toggleControl)
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(session.hasEnded)
        }
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Take Over, or Hand Back while the user has control.
    private func toggleControl() {
        guard !session.hasEnded else { return }
        if session.isTakenOver { session.handBack() } else { service.takeOver(session, showTab: actions.showTab) }
    }

    // MARK: Header

    /// Keeps the name the user typed; an empty one keeps the title.
    private func commitTitle() {
        guard let edited = editedTitle else { return }
        editedTitle = nil
        service.renameConversation(session.id, to: edited)
    }

    /// The session state shown below its title, with pending decisions taking priority.
    private var statusSentence: String {
        if !approvals.pending.filter({ $0.ownerID == session.id }).isEmpty { return localized("Waiting for your decision") }
        if session.isTakenOver && !session.hasEnded { return localized("You are in control") }
        if session.hasEnded { return localized("This task has ended") }
        if session.items.last.map({ if case .error = $0.kind { return true }; return false }) == true { return localized("This task needs attention") }
        return session.isTurnRunning ? localized("Working on your task") : localized("Ready for your next message")
    }

    /// The panel's one title bar, as tall as the new-task screen's: the sidebar of earlier conversations, the title, which a click renames, then New Agent Task, the session menu, and Close. Mode and reach sit right below it, lined up with the title.
    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                if let toggle = actions.toggleConversations {
                    ArchIconButton(symbol: "sidebar.left", label: localized("Show Earlier Tasks"), action: toggle)
                }
                // The session's title can be renamed without changing the conversation.
                if let edited = editedTitle {
                    TextField(localized("Task Name"), text: Binding(get: { edited }, set: { editedTitle = $0 }))
                        .focused($isTitleFocused)
                        // Arch's field, reaching past the title so the title stays in place, as a tab's name does in its row.
                        .archField(isFocused: isTitleFocused, isInline: true, weight: AgentPanelTitleBar.titleWeight)
                        .onSubmit(commitTitle)
                        .onExitCommand { editedTitle = nil }
                        .onChange(of: isTitleFocused) { _, focused in if !focused { commitTitle() } }
                        .onAppear { DispatchQueue.main.async { isTitleFocused = true } }
                } else {
                    Button { editedTitle = session.title } label: {
                        Text(session.title)
                            .font(AgentPanelTitleBar.titleFont)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.archPlain)
                    .help(localized("Rename Task"))
                    .accessibilityLabel(session.title)
                    .accessibilityHint(localized("Rename Task"))
                    .accessibilityValue(statusSentence)
                }
                Spacer(minLength: 4)
                // The symbols touch, as the sidebar's top row's do.
                HStack(spacing: ArchButtonSize.iconSpacing) {
                if let newTask = actions.newTask {
                    ArchIconButton(symbol: "square.and.pencil", label: localized("New Agent Task"), action: newTask)
                }
                Menu {
                    Button(localized("Session details")) { showsSharedTabs = false; showsDetails = true }
                    if service.canEditAttachments(of: session) {
                        Button(localized("Shared Tabs (\(session.handles.sharedTabIDs.count))")) {
                            sharingProblem = nil
                            showsDetails = false
                            showsSharedTabs = true
                        }
                    }
                    if session.isTakenOver {
                        Button(localized("Hand Back"), action: session.handBack).disabled(session.hasEnded)
                    } else {
                        Button(localized("Take Over")) { service.takeOver(session, showTab: actions.showTab) }.disabled(session.hasEnded)
                    }
                    if let keepTabs { Button(localized("Keep Tabs"), action: keepTabs) }
                    Divider()
                    Button(localized("Delete Session…"), role: .destructive) { deleting = session }
                } label: {
                    ArchMenuIcon(symbol: "gearshape")
                }
                // The same toolbar icon button as the header's other symbols.
                .archMenu()
                .help(localized("Session \u{00B7} Take Over or Hand Back with ⌥⌘T"))
                .accessibilityLabel(localized("Session actions"))
                .popover(isPresented: Binding(get: { showsDetails || showsSharedTabs }, set: {
                    if !$0 { showsDetails = false; showsSharedTabs = false }
                }), arrowEdge: .bottom) {
                    if showsSharedTabs { sharedTabs } else { detailsPopover }
                }
                if let close {
                    ArchIconButton(symbol: "xmark", label: localized("Close Agent Panel"), action: close)
                }
                }
            }
            .frame(minHeight: AgentPanelTitleBar.height)
            HStack(spacing: 12) {
                if actions.toggleConversations != nil {
                    // As wide as the sidebar button above, so the menus line up with the title.
                    Color.clear.frame(width: ArchButtonSize.regular.iconWidth, height: 1).accessibilityHidden(true)
                }
                accessMenus
            }
            // The title row centers the 13-point title in 48 points, which leaves its baseline about 19 points above the row's bottom; pulling the menus up 16 points puts their text about 7 points under the title's descenders, near the 8-point gap the draft's greeting has.
            .padding(.top, -16)
            .padding(.bottom, 10)
        }
        .font(.body)
        .padding(.leading, AgentPanelTitleBar.leading)
        .padding(.trailing, AgentPanelTitleBar.trailing)
    }

    private var accessMenus: some View {
        let menus = AgentAccessMenus(service: service,
            mode: Binding(get: { session.mode }, set: { session.setMode($0) }),
            range: Binding(get: { session.tabRange }, set: { session.setTabRange($0) }),
            personaID: session.personaID, spaceID: session.spaceID, isPrivate: session.isPrivate, isEnabled: !session.hasEnded)
        return Group {
            if let accessNamespace, !reduceMotion {
                menus.matchedGeometryEffect(id: "agent-access-menus", in: accessNamespace)
            } else { menus }
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
    }

    /// The model and place, the mode, and the sites the agent works on.
    private var detailsPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(localized("Session details")).font(.headline)
            Text(details)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(scopeText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textSelection(.enabled)
        .padding(12)
        .frame(width: 300, alignment: .leading)
    }

    /// The state that lasts until the user acts, above the transcript: their control of the session, with Hand Back, or its end, with New Agent Task where the window offers one.
    private var statusStrip: AgentStatusStrip? {
        if session.hasEnded {
            return AgentStatusStrip(symbol: "flag.checkered", text: localized("This task has ended. Its conversation stays until you delete it."),
                                    actionTitle: actions.newTask == nil ? nil : localized("New Agent Task"), action: actions.newTask)
        }
        if session.isTakenOver {
            return AgentStatusStrip(symbol: "hand.raised", text: localized("You took over. The agent waits until you hand the session back."),
                                    actionTitle: localized("Hand Back"), action: session.handBack, actionHelp: localized("Hand Back (⌥⌘T)"))
        }
        return nil
    }

    /// Lists tabs shared with the session and lets the user change that list.
    private var sharedTabs: some View {
        let shared = session.handles.sharedTabIDs
        let visible = service.userTabsInRange(of: session)
        let available = service.shareableTabs(for: session)
        let labels = AgentTabInfo.attachmentLabels(for: available)
        return VStack(alignment: .leading, spacing: 9) {
            Text("Shared with this session", bundle: .module).font(.headline)
            if shared.isEmpty { Text("No shared tabs.", bundle: .module).foregroundStyle(.secondary) }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(shared, id: \.self) { id in
                        let tab = visible.first { $0.id == id }
                        HStack {
                            // The button's text lines up with the heading and the row of an unavailable tab.
                            if let tab { AgentAttachmentLabel(tab: tab).padding(.leading, -ArchButtonSize.small.horizontalPadding) }
                            else { Text("Unavailable tab", bundle: .module) }
                            Spacer()
                            Button(localized("Stop Sharing")) { service.stopSharing(id, with: session) }
                        }
                        .frame(height: ArchButtonSize.small.height)
                    }
                }
            }
            // A definite height, so the popover grows as tabs are shared while it is open.
            .frame(height: min(160, max(0, CGFloat(shared.count) * (ArchButtonSize.small.height + 8) - 8)))
            Menu(localized("Share Tab")) {
                ForEach(available) { tab in
                    Button(labels[tab.id] ?? tab.attachmentLabel) {
                        sharingProblem = service.share(tab, with: session) ? nil : localized("This tab changed or is no longer available.")
                    }
                }
            }
            .disabled(available.isEmpty)
            if let sharingProblem { Text(sharingProblem).foregroundStyle(.secondary) }
        }
        .controlSize(.small)
        .padding(12)
        .frame(width: 320)
    }

    /// The tool and model, and the place as "Persona / Space". The header's sentence already says how the task stands.
    private var details: String {
        let model = session.model ?? session.requestedModel
        return [model.map(settings.title(of:)), service.place(of: session)].compactMap { $0 }.joined(separator: " \u{00B7} ")
    }

    private var scopeText: String {
        // The site scope matters only in Ask Before Acting; in the other modes the agent works on any site.
        guard session.mode == .askBeforeActing else { return localized("The agent works on any site.") }
        return session.siteScope.isEmpty ? localized("The agent has no sites to work on yet.") : localized("Sites the agent works on: \(session.siteScope.joined(separator: ", "))")
    }

    // MARK: Transcript

    private var pendingCards: [AgentApproval] { approvals.pending.filter { $0.ownerID == session.id } }

    /// The card that the message field answers: the one on screen, when it takes an instruction in place of yes or no. A message begun before the card came stays a message.
    private var replyCard: AgentApproval? {
        pendingCards.first.flatMap { $0.takesReply && (!session.hasDraft || session.draftReplyCardID == $0.id) ? $0 : nil }
    }

    /// The question the message box asks: the oldest waiting card, when it is the agent's question and the box was free as it came.
    private var boxQuestion: AgentApproval? {
        guard let card = pendingCards.first, case .question = card.kind else { return nil }
        if let questionPlace, questionPlace.id == card.id { return questionPlace.isInBox ? card : nil }
        return fitsInBox(card) ? card : nil
    }

    /// A question opens above the message box, on a card with a field of its own, when the box holds a message begun before it or its answer was already begun on a card, as in another window.
    private func fitsInBox(_ card: AgentApproval) -> Bool {
        guard approvals.draftAnswer(to: card.id).isEmpty, !session.hasDraft || session.draftReplyCardID == card.id else { return false }
        // A syllable an input method still composes is not in the draft yet, though the user has begun to write.
        return !NSApp.windows.contains { ($0.firstResponder as? AgentMentionTextView)?.hasMarkedText() == true }
    }

    /// The card that a message begun now belongs to. A question above the box has its own field, so the message is none of its answer.
    private var draftCard: AgentApproval? {
        guard let card = pendingCards.first else { return nil }
        if case .question = card.kind { return boxQuestion }
        return card
    }

    private static func choices(of card: AgentApproval) -> [String] {
        if case .question(let choices) = card.kind { return choices } else { return [] }
    }

    /// Settles where the first card's question shows, and gives the field the keyboard only where a question card would take it.
    private func placeQuestion() {
        pickedAnswer = nil
        guard let card = pendingCards.first, case .question = card.kind else {
            return questionPlace = nil
        }
        let isInBox = fitsInBox(card)
        questionPlace = (card.id, isInBox)
        guard isInBox else { return }
        DispatchQueue.main.async {
            let held = approvals.takeFocusHandoff(for: session.id, cardID: card.id)
            if AgentQuestionKeys.focusTarget(from: NSApp.keyWindow?.firstResponder, windowIsKey: controlActiveState == .key, panelHeldFocus: held) != .none { isMessageFocused = true }
        }
    }

    private func answer(_ card: AgentApproval, with answer: AgentApprovalAnswer) {
        guard approvals.isPending(card.id) else { return }
        // The next question, or the field once none waits, keeps the keyboard.
        if isMessageFocused { approvals.noteFocusHandoff(from: card.id, ownerID: card.ownerID) }
        problem = nil
        Task { await approvals.answer(card.id, with: answer) }
    }

    private var moreCardsNote: Text {
        Text(pendingCards.count == 2 ? localized("1 more request waits after this one.") : localized("\(pendingCards.count - 1) more requests wait after this one."))
    }

    /// The decision to make now, the oldest waiting card, pinned above the message field. The card keeps its buttons in view and scrolls its own facts; the next card follows once it is answered.
    private func pendingDecision(_ card: AgentApproval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AgentApprovalCard(approval: card, approvals: approvals, tab: { service.host.tabs(withIDs: [$0]).first }, mode: session.mode,
                              handedPage: handedPage(for: card), tabIcon: actions.tabIcon, engineIcon: actions.engineIcon, mayTakeFocus: true, hasMessageField: true) {
                if let tabID = card.tabID { actions.showTab(tabID) }
            }
            // A card for each request, so each answer resets its own fields.
            .id(card.id)
            if pendingCards.count > 1 {
                moreCardsNote
                    .font(.system(size: AgentPanelMetrics.detailSize))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
        }
        // The message field below stands on the same lines, and boxes stand equally far apart.
        .padding(.horizontal, AgentPanelMetrics.boxInset)
        .padding(.top, session.queuedMessages.isEmpty ? 10 : AgentPanelMetrics.boxInset)
    }

    /// Shows transcript items and keeps the newest in view. A plain stack measures every row, so the scroller never jumps as estimated heights resolve. While the transcript follows its bottom, new rows and a growing reply arrive as one motion: the whole transcript rises and the new row comes up from the bottom edge (`AgentBottomAnchor`). Rows inside a turn have no transition of their own, so nothing fades in place or slides the other way. The scroller shows only while the user scrolls (`AgentUserScrollIndicators`).
    private var transcript: some View {
        let turns = AgentTurn.turns(of: session.items)
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    ForEach(turns) { turn in
                        // A sent message rises from the message field, growing a little from its trailing corner on a spring; with Reduce Motion it only fades in.
                        let isLast = turn.id == turns.last?.id
                        turnView(turn, isLast: isLast)
                            // A turn that a new one follows folds at once: after Send Now its stopped turn folds in the same update as the new message arrives, and fading its rows out in place left them under the rising message.
                            .transaction { if !isLast { $0.animation = nil } }
                            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .offset(y: 48)).combined(with: .scale(scale: 0.96, anchor: .bottomTrailing)),
                                                                              removal: .opacity))
                    }
                }
                .padding(.horizontal, AgentPanelMetrics.inset)
                .padding(.vertical, Self.edgeFade)
                .background {
                    AgentUserScrollIndicators(changed: { isUserScrolling = $0 }, updates: edgeUpdates)
                }
                // The end to scroll to lies under the padding, so that the last row rests above the faded edge, with no gap of its own.
                .overlay(alignment: .bottom) { Color.clear.frame(height: 1).id(Self.bottomID) }
                // A wide table in a reply scrolls sideways across the transcript's padding, to its edges.
                .environment(\.agentTableBleed, AgentTableBleed(leading: AgentPanelMetrics.inset, trailing: AgentPanelMetrics.inset))
                // A new turn rises on its spring, and the end of a turn eases its fold; the modifiers nearer the stack win when their values change too.
                .animation(Self.arrival(reduceMotion), value: turns.count)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: session.isTurnRunning)
                // A row that joins the running turn, as a thought or a step, fades in with its rise (`AgentItemMotion`), and the rows under it move down with it; Reduce Motion places it at once, so that a moving row never crosses it. Only while a turn runs: the rows a session opens with appear at once, and text streaming into a row changes no count, so it does not animate.
                .transaction(value: session.items.count) { transaction in
                    if transaction.animation == nil, session.isTurnRunning, !reduceMotion { transaction.animation = AgentItemMotion.animation(false) }
                }
            }
            // Keep the scroll viewport and hit targets between the controls. Only the drawing
            // extends behind them, up to the panel edges, even as the composer grows.
            .contentMargins(.vertical, Self.edgeFade, for: .scrollIndicators)
            .contentShape(Rectangle())
            .onGeometryChange(for: EdgeInsets.self) { geometry in
                guard !reduceTransparency, let bounds = geometry.bounds(of: .named(panel)) else { return EdgeInsets() }
                return EdgeInsets(top: max(0, -bounds.minY), leading: 0,
                                  bottom: max(0, bounds.maxY - geometry.size.height), trailing: 0)
            } action: { underlap = $0 }
            .scrollIndicators(isUserScrolling ? .automatic : .hidden, axes: .vertical)
            .modifier(AgentTranscriptEdges(underlap: underlap, fade: Self.edgeFade, updates: edgeUpdates))
            .modifier(AgentBottomAnchor(proxy: proxy, bottomID: Self.bottomID, count: session.items.count, last: session.items.last))
        }
    }

    private static let bottomID = "bottom"

    /// How far the transcript fades out at its top and bottom edges.
    private static let edgeFade = NSLayoutManager().defaultLineHeight(for: NSFont.systemFont(ofSize: AgentPanelMetrics.bodySize)) + 4

    /// Both faded edges plus one line in the transcript's font, so a waiting card cannot hide the conversation.
    private static let minimumTranscriptHeight = edgeFade * 2 + NSLayoutManager().defaultLineHeight(for: NSFont.systemFont(ofSize: AgentPanelMetrics.bodySize))

    /// The page `hand_to_user` hands to the user, which its card shows: the window supplies it only while its agent panel holds the card's tab.
    private func handedPage(for card: AgentApproval) -> AnyView? {
        guard case .handToUser = card.kind, let tabID = card.tabID else { return nil }
        return actions.handedPage?(tabID)
    }

    /// The room a waiting card may take: its share of the panel, a larger one for a hand-off card that shows its page, whose page gives room back by shrinking toward its least height. The transcript always keeps the rest, so it is never a sliver whose scroller sits on the card's.
    private func pendingCardHeight(for card: AgentApproval) -> CGFloat {
        let full = max(0, conversationHeight - Self.minimumTranscriptHeight)
        let share = handedPage(for: card) != nil ? AgentPanelMetrics.handedPageCardShare : AgentPanelMetrics.pendingShare
        guard conversationHeight > 0 else { return handedPage(for: card) != nil ? .infinity : AgentPanelMetrics.pendingMinHeight }
        return min(max(AgentPanelMetrics.pendingMinHeight, conversationHeight * share), full)
    }

    /// How new items arrive: a short spring that settles without a visible bounce, or a plain fade with Reduce Motion.
    private static func arrival(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 0.82)
    }

    private func row(_ item: AgentTranscriptItem, isAnswer: Bool = false, resend: (() -> Void)? = nil) -> some View {
        AgentTranscriptRow(item: item, actions: actions, settings: settings, readTab: { service.currentReadPage($0, in: session) },
                           retry: item.id == session.transcript.retryableErrorID && !session.hasEnded ? { retry(item.id) } : nil,
                           isAnswer: isAnswer, resend: resend,
                           editAndResend: session.hasEnded ? nil : { putInField($0) },
                           isNewest: session.isTurnRunning && item.id == session.transcript.items.last?.id)
            .id(item.id)
    }

    /// The steps among transcript items, without the stages that only name them.
    private static func steps(in items: [AgentTranscriptItem]) -> [AgentStep] {
        items.compactMap { item -> AgentStep? in if case .step(let step) = item.kind, !step.isStage { return step } else { return nil } }
    }

    /// A turn in the order it happened: the user's message, then each step, note, and reply as it comes, with a live line under the work while it runs. When the turn ends, its steps, thinking, and notices fold into one line above what it changed and its replies, each of which stays in view in order. The last turn, once it ended, offers Retry, which sends the user's message again, unless an error under it already offers one: beside its answer's Copy Reply, or on its own line when the turn has no answer.
    @ViewBuilder private func turnView(_ turn: AgentTurn, isLast: Bool) -> some View {
        let resend: (() -> Void)? = {
            guard isLast, turn.isFinished, !session.isTurnRunning, !session.hasEnded, session.transcript.retryableErrorID == nil,
                  case .user(let text)? = turn.user?.kind else { return nil }
            return { resend(text) }
        }()
        let steps = turn.body.compactMap { item -> AgentStep? in if case .step(let step) = item.kind, !step.isStage { return step } else { return nil } }
        // The newest turn keeps the rows it folds in its layout, collapsed, so that its fold shrinks them in place as one layout change: what follows moves up into their room, or, at the bottom of a conversation that follows its end, what comes before moves down. An earlier turn shows only what it keeps.
        let keepsFoldedRows = isLast
        let shown = turn.isFinished && !keepsFoldedRows ? turn.kept : turn.body
        let folded = turn.isFinished
        let summaryShown = folded && !turn.work.isEmpty
        let changes = AgentChangesCard.changesSidebar(steps)
        // The room for the message's buttons is the gap under it, so no further gap adds to it.
        VStack(alignment: .leading, spacing: 0) {
            if let user = turn.user { row(user) }
            VStack(alignment: .leading, spacing: 0) {
                if summaryShown || (keepsFoldedRows && !folded) {
                    AgentWorkSummary(items: turn.work, duration: turn.footer.map { $0.date.timeIntervalSince(turn.user?.date ?? turn.body.first?.date ?? $0.date) },
                                     formatReply: actions.formatReply, showTab: actions.showTab)
                        .modifier(AgentStepsMenu(steps: Self.steps(in: turn.work)))
                        .modifier(AgentFoldRow(isShown: summaryShown))
                }
                if changes && (folded || keepsFoldedRows) {
                    AgentChangesCard(steps: steps)
                        .padding(.top, 14)
                        .modifier(AgentFoldRow(isShown: folded))
                }
                let segments = AgentTurnSegment.segments(of: shown)
                let running = !turn.isFinished && session.isTurnRunning
                let lastStageID = segments.last { if case .stage(.some, _, _) = $0 { return true } else { return false } }?.id
                let firstID = segments.first?.id
                ForEach(segments) { segment in
                    // The first row sits right under the user's message while the Worked in line is hidden, and 14 points under the line once it shows.
                    let gap: CGFloat = segment.id != firstID || summaryShown ? 14 : 0
                    switch segment {
                    case .stage(let title, let id, let items):
                        // The stage the agent works in stays open with a spinner; an earlier one folds to its name.
                        AgentStageGroup(title: title, items: items, isCurrent: running && id == lastStageID, formatReply: actions.formatReply, showTab: actions.showTab)
                            .font(.callout)
                            .modifier(AgentStepsMenu(steps: Self.steps(in: items)))
                            .padding(.top, gap)
                            .modifier(AgentFoldRow(isShown: !folded))
                            .transition(AgentItemMotion.insertion(reduceMotion))
                    case .item(let item):
                        if Self.isKept(item) {
                            let isAnswer = !running && item.id == turn.answer?.id
                            row(item, isAnswer: isAnswer, resend: isAnswer ? resend : nil)
                                .padding(.top, gap)
                                .transition(AgentItemMotion.unfolding(reduceMotion))
                        } else {
                            row(item)
                                .padding(.top, gap)
                                .modifier(AgentFoldRow(isShown: !folded))
                                .transition(AgentItemMotion.insertion(reduceMotion))
                        }
                    }
                }
                if !turn.isFinished && session.isTurnRunning {
                    // The live line is last, with nothing under it to move: it goes at once when the turn ends.
                    AgentWorkingLine(start: turn.user?.date ?? turn.body.first?.date ?? Date(), stepCount: steps.count)
                        // Its parts move as one when a row comes in above them.
                        .geometryGroup()
                        .padding(.top, 8)
                        .transition(.identity)
                }
            }
            if let resend, turn.answer == nil {
                Button(action: resend) {
                    Label(localized("Retry"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.arch(.quiet, size: .small))
                .help(localized("Send your last message again"))
                .padding(.top, 14)
                .transition(.identity)
            }
        }
    }

    /// What a finished turn keeps in view: its replies, questions, and errors (`AgentTurn.kept`).
    private static func isKept(_ item: AgentTranscriptItem) -> Bool { item.isKept }

    /// Retry after a turn that was stopped or finished: the user's message goes again as a new message, since the turn it began has ended.
    private func resend(_ text: String) {
        do {
            try session.send(text)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Puts a message the user wrote in the message field to edit and send again: in place of an empty draft, or after the draft on a new line.
    private func putInField(_ text: String) {
        // A message's attached files go back to the field's attachments, not its text (`AgentAttachedFiles.split`).
        let message = AgentAttachedFiles.split(text)
        let draft = session.messageDraft
        if !message.text.isEmpty {
            session.messageDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? message.text : draft + "\n" + message.text
        }
        session.messageAttachments = AgentAttachment.adding(message.files, to: session.messageAttachments)
        isMessageFocused = true
    }

    /// Moves a queued message back to the message field to edit; it leaves the queue.
    private func editQueued(at index: Int) {
        guard session.queuedMessages.indices.contains(index) else { return }
        let text = session.queuedMessages[index]
        session.removeQueuedMessage(at: index)
        putInField(text)
    }

    /// Send Now on a queued message; in a failed session it says why, and the message stays queued.
    private func sendQueuedNow(at index: Int) {
        do {
            try session.sendQueuedMessageNow(at: index)
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    private func retry(_ errorID: UUID) {
        Task { await service.retry(session, errorID: errorID) }
    }

    /// A queued message as its line shows it: its text, then the names of the files it attaches rather than their paths (`AgentAttachedFiles.split`).
    private static func queuedLabel(_ message: String) -> String {
        let parts = AgentAttachedFiles.split(message)
        let names = parts.files.map(\.lastPathComponent).joined(separator: ", ")
        return [parts.text, names].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// A queued message with an identity that lasts while others leave the queue, so that a row that stays moves to its new place.
    private struct QueuedRow: Identifiable {
        let id: String
        let index: Int
        let message: String
    }

    private var queuedRows: [QueuedRow] {
        var seen: [String: Int] = [:]
        return session.queuedMessages.enumerated().map { index, message in
            seen[message, default: 0] += 1
            return QueuedRow(id: "\(seen[message, default: 0]) \(message)", index: index, message: message)
        }
    }

    private var queued: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(queuedRows) { row in
                let index = row.index, message = row.message
                VStack(spacing: 10) {
                    if index > 0 { ArchDivider() }
                    // The buttons stand at the middle of the text beside them, the first message's with its Queued label.
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 4) {
                            if index == 0 {
                                Text("Queued", bundle: .module).font(.system(size: AgentPanelMetrics.detailSize, weight: .medium)).foregroundStyle(.secondary)
                                    // It joins the next message once that message has moved down for it.
                                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.2)), removal: .opacity.animation(.easeOut(duration: 0.1))))
                            }
                            // A click on the message moves it back to the field to edit.
                            Button { editQueued(at: index) } label: {
                                Text(Self.queuedLabel(message))
                                    .font(.system(size: AgentPanelMetrics.supportingSize))
                                    .lineLimit(3)
                                    .multilineTextAlignment(.leading)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                            }
                            // The label brings its own text and inset; the quiet fills show it can be clicked. The fill reaches past the text, which stays in line with Queued and counts alone toward the middle.
                            .buttonStyle(.arch(.label, size: .small))
                            .padding(.leading, -6)
                            .padding(.vertical, -3)
                            .help(localized("Edit in the message field"))
                            .contextMenu {
                                Button(localized("Copy")) { AgentPasteboard.copy(message) }
                                Button(localized("Edit")) { editQueued(at: index) }
                            }
                        }
                        Spacer()
                        // The messages go by themselves in turn, so neither button stands out beside its message. The last one's text ends on the row's edge.
                        HStack(spacing: 0) {
                            // It sends after the release is drawn: sent within the click, the button went missing for some frames before its row left.
                            Button(localized("Send Now")) { DispatchQueue.main.async { sendQueuedNow(at: index) } }
                                .buttonStyle(.arch(.faint, size: .small))
                                .help(localized("Stop the running turn and send this message now"))
                            Button(localized("Remove")) { session.removeQueuedMessage(at: index) }
                                .buttonStyle(.arch(.faint, size: .small))
                        }
                        .padding(.trailing, -ArchButtonSize.small.horizontalPadding)
                    }
                }
                // A row shows once the others have made room for it, and is gone before they close up.
                .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.1)), removal: .opacity.animation(.easeOut(duration: 0.1))))
            }
        }
        .padding(12)
        // A row that comes or goes stays inside the box while its height follows.
        .clipShape(RoundedRectangle(cornerRadius: AgentPanelMetrics.boxRadius, style: .continuous))
        .archBox(cornerRadius: AgentPanelMetrics.boxRadius)
        .padding(.horizontal, AgentPanelMetrics.boxInset)
        .padding(.top, 10)
    }

    // MARK: Composer

    /// The native message field shares tabs explicitly; model and reasoning remain on the attachment row.
    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(ArchColor.error)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
            if boxQuestion != nil, pendingCards.count > 1 {
                moreCardsNote
                    .font(.system(size: AgentPanelMetrics.detailSize))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
            VStack(alignment: .leading, spacing: 0) {
                if let card = boxQuestion {
                    AgentQuestionPrompt(approval: card, choices: Self.choices(of: card), mode: session.mode, maxHeight: questionHeight, picked: pickedAnswer) { answer(card, with: .answer($0)) }
                        .id(card.id)
                        .transition(.opacity)
                }
                VStack(alignment: .leading, spacing: 10) {
                    AgentDraftAttachments(attachments: $session.messageAttachments, isEnabled: !session.hasEnded)
                    AgentMentionInput(text: $session.messageDraft, selectedTabs: $session.messageMentionedTabs,
                        draft: session.messageMentionDraft, tabs: service.mentionCandidates(for: session), currentTabID: actions.currentTabID?(), isFocused: $isMessageFocused,
                        placeholder: boxQuestion.map { Self.choices(of: $0).isEmpty ? localized("Your answer") : localized("Or type your own answer") } ?? (replyCard != nil ? localized("Tell the agent what to do instead")
                            : session.isTurnRunning ? localized("Queue a message (\u{2318}\u{21A9} sends now)") : localized("Message the agent (\u{21E7}\u{21A9} new line)")),
                        onSubmit: send, onSubmitNow: sendNow, onEmptyArrow: { direction in
                            if let card = boxQuestion { return pickAnswer(of: card, by: direction) }
                            guard direction < 0, session.messageDraft.isEmpty, session.messageAttachments.isEmpty,
                                  let last = session.transcript.lastUserMessage else { return false }
                            putInField(last)
                            return true
                        }, supportsGoal: boxQuestion == nil && replyCard == nil && !session.isFromOutsideClient
                            && settings.supportsGoal(session.requestedModel ?? session.model ?? service.agentModels().first),
                        skills: { AgentSkillChoices.choices(for: session) }, tabIcon: actions.tabIcon, onPasteFiles: { files in
                            session.messageAttachments = AgentAttachment.adding(files, to: session.messageAttachments)
                        })
                        .disabled(session.hasEnded)
                        .onAppear { isMessageFocused = !session.hasEnded }
                        .onChange(of: session.messageDraft) { pickedAnswer = nil }
                        .onChange(of: session.hasDraft) { _, hasDraft in session.draftReplyCardID = hasDraft ? draftCard?.id : nil }
                        // Set again on the next pass, so that a field whose state still said focused takes the keyboard back as well.
                        .onChange(of: focusRequest) { _, _ in
                            guard !session.hasEnded else { return }
                            isMessageFocused = false
                            DispatchQueue.main.async { isMessageFocused = true }
                        }
                        // A question card answered while it held the focus gives it back here once no card waits.
                        .onChange(of: pendingCards.isEmpty) {
                            if pendingCards.isEmpty, approvals.takeFocusHandoff(for: session.id), !session.hasEnded { isMessageFocused = true }
                        }
                    HStack(spacing: 4) {
                        AgentAttachButton(attachments: $session.messageAttachments, isEnabled: !session.hasEnded)
                        AgentModelControls(service: service, models: service.models(for: session), model: session.requestedModel ?? session.model,
                            labelModel: answeringModel, effort: session.effort, chooseModel: { ref in
                                do { try service.changeModel(of: session, to: ref); problem = nil }
                                catch { problem = error.localizedDescription }
                            }, chooseEffort: { effort in
                                do { try service.changeEffort(of: session, to: effort); problem = nil }
                                catch { problem = error.localizedDescription }
                            }, isEnabled: !session.hasEnded)
                        Spacer(minLength: 0)
                        if let card = boxQuestion {
                            Button(localized("Skip")) { answer(card, with: .cancel("")) }
                                .buttonStyle(.arch(.besideRound, size: .small))
                                .help(localized("Continue without answering"))
                        }
                        if session.isTurnRunning, session.messageDraft.isEmpty, session.messageAttachments.isEmpty, pickedAnswer == nil {
                            AgentRoundButton(symbol: "stop.fill", isEnabled: true, action: session.stop)
                                .help(localized("Stop (Esc or ⌘.)"))
                                .accessibilityLabel(localized("Stop"))
                        } else {
                            let hasDraft = (session.hasDraft || pickedAnswer != nil) && !session.hasEnded
                            let replies = replyCard != nil || boxQuestion != nil
                            if session.isTurnRunning, !replies {
                                // While a turn runs, Return and the round button queue the message; Send Now, in words, stops the turn and sends it.
                                Button(localized("Send Now"), action: sendNow)
                                    .buttonStyle(.arch(.besideRound, size: .small))
                                    .disabled(!hasDraft)
                                    .help(localized("Stop the running turn and send now (\u{2318}\u{21A9})"))
                            }
                            AgentRoundButton(symbol: "arrow.up", isEnabled: hasDraft, action: send)
                                .help(replies ? localized("Send Reply (\u{21A9})") : session.isTurnRunning ? localized("Add to Queue (\u{21A9})") : localized("Send (\u{21A9}) \u{00B7} New Line (\u{21E7}\u{21A9})"))
                                .accessibilityLabel(replies ? localized("Send Reply") : session.isTurnRunning ? localized("Add to Queue") : localized("Send"))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            // The question never shows past the box's edge as the box grows.
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            // Arch's field fill and edge at the message box's own corners; the box holds the focus while the panel is open, so it draws no ring.
            .archFieldChrome(cornerRadius: 16, isFocused: false)
            .modifier(AgentDropTarget(receive: receiveDrop, isEnabled: !session.hasEnded))
        }
        .padding(.horizontal, AgentPanelMetrics.boxInset)
        .padding(.vertical, AgentPanelMetrics.boxInset)
    }

    /// The room the question may take in the box. It comes from the whole panel, since the box takes its own room from the transcript.
    private var questionHeight: CGFloat { max(96, min(panelHeight * 0.5, panelHeight - 270)) }

    /// ↑ and ↓ in the empty field.
    private func pickAnswer(of card: AgentApproval, by direction: Int) -> Bool {
        let count = Self.choices(of: card).count
        guard case .highlight(let index) = AgentQuestionKeys.choice(direction > 0 ? .down : .up, highlighted: pickedAnswer, count: count) else { return false }
        pickedAnswer = index
        return true
    }

    /// The model that answered, when the session asked its tool for the tool's default model.
    private var answeringModel: AIModelRef? {
        guard let requested = session.requestedModel, requested.model.isEmpty,
              let model = session.model, model.provider == requested.provider, !model.model.isEmpty else { return nil }
        return model
    }

    /// Command-Return: the message goes now, as Send Now on a queued message does, stopping a running turn and keeping the rest of the queue.
    private func sendNow() {
        let queued = session.queuedMessages.count
        send()
        if session.queuedMessages.count == queued + 1 { sendQueuedNow(at: queued) }
    }

    /// While a card that takes an instruction waits, the message answers it in place of yes or no. A refused message or a changed mention stays in the field with its draft references.
    private func send() {
        if let card = boxQuestion, !session.hasDraft, let pickedAnswer {
            let choices = Self.choices(of: card)
            if choices.indices.contains(pickedAnswer) { answer(card, with: .answer(choices[pickedAnswer])) }
            return
        }
        guard !session.hasEnded, session.hasDraft else { return }
        if boxQuestion == nil, replyCard == nil, !session.isFromOutsideClient, !session.messageMentionedTabs.isEmpty {
            do { try AgentSkillChoices.checkGoal(session.messageDraft, model: session.requestedModel ?? session.model) }
            catch { problem = error.localizedDescription; return }
        }
        if !session.messageMentionedTabs.isEmpty, !service.shareMentions(session.messageMentionedTabs, with: session) {
            problem = localized("A mentioned tab changed or is no longer available. Choose it again with @.")
            return
        }
        session.viewedTabID = actions.currentTabID
        if let card = boxQuestion, approvals.isPending(card.id) {
            answer(card, with: .answer(session.takeDraftAsReply()))
            return
        }
        if let card = replyCard, approvals.isPending(card.id) {
            approvals.reply(session.takeDraftAsReply(), to: card.id)
            problem = nil
            return
        }
        do {
            try session.sendDraft()
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

}

/// One item of the transcript.
private struct AgentTranscriptRow: View {
    let item: AgentTranscriptItem
    let actions: AgentPanelActions
    let settings: AISettingsStore
    let readTab: (AgentReadPage) -> AgentTabInfo?
    let retry: (() -> Void)?
    /// Whether the reply is the last one of a turn that is over. Only that one has buttons, so what the agent writes between its steps reads on without a break.
    var isAnswer = false
    /// Retry beside Copy Reply, for the last turn's answer: it sends the user's message again.
    var resend: (() -> Void)?
    /// Edit and Resend for the user's own message: it puts the text in the message field.
    var editAndResend: ((String) -> Void)?
    /// Whether the item is the newest while the turn runs, so thinking without text yet may still arrive.
    var isNewest = false
    @State private var isHovering = false
    @FocusState private var isActionFocused: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        switch item.kind {
        case .user(let text):
            // The user's own words sit in a bubble at the trailing edge; the agent's replies are plain text at the leading edge. Copy and Edit and Resend show under it while the pointer is over it, and in its context menu.
            // Files the message attached show as tiles above the bubble (`AgentAttachedFiles.split`); Copy and Edit take the whole message, paths included.
            let message = AgentAttachedFiles.split(text)
            VStack(alignment: .trailing, spacing: 0) {
                if !message.files.isEmpty {
                    HStack(spacing: 0) {
                        Spacer(minLength: AgentPanelMetrics.bubbleLeadingRoom)
                        AgentAttachmentTiles(files: message.files)
                            .contextMenu { messageActions(text) }
                    }
                    .padding(.bottom, message.text.isEmpty ? 0 : 4)
                }
                if !message.text.isEmpty {
                    HStack(spacing: 0) {
                        Spacer(minLength: AgentPanelMetrics.bubbleLeadingRoom)
                        Text(message.text)
                            .font(.system(size: AgentPanelMetrics.bodySize))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineSpacing(4)
                            .padding(EdgeInsets(top: 9, leading: 13, bottom: 9, trailing: 13))
                            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(colors.bubbleFill(in: colorScheme)))
                            .contextMenu { messageActions(text) }
                    }
                    // The row names the message, not the selectable text inside it: a label on that AppKit-backed text made an assistive app's reading of it recurse without end (crash reports of 1 December).
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(localized("You: \(message.text)"))
                    .accessibilityAction(named: localized("Copy")) { AgentPasteboard.copy(text) }
                    .accessibilityAction(named: localized("Edit and Resend")) { editAndResend?(text) }
                }
                messageButtons {
                    if let editAndResend {
                        Button { editAndResend(text) } label: { Image(systemName: "pencil") }
                            .buttonStyle(.arch(.icon(), size: .small))
                            .help(localized("Edit and Resend"))
                    }
                    AgentCopyButton(label: localized("Copy")) { AgentPasteboard.copy(text) }
                }
                // The bubble's row carries these actions; a message of files alone has no bubble, so its buttons stay reachable.
                .accessibilityHidden(while: !message.text.isEmpty)
            }
            .onHover { isHovering = $0 }
        case .reply(let text):
            VStack(alignment: .leading, spacing: 8) {
                AgentMarkdownText(text: text, inline: actions.formatReply)
                    .font(.body)
                sources
                if isAnswer {
                    // Copy Reply copies the reply's Markdown as the agent wrote it. With Retry beside it, on the last turn, the row stays in view.
                    messageButtons(stay: resend != nil) {
                        AgentCopyButton(label: localized("Copy Reply")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                        }
                        if let resend {
                            Button(action: resend) { Image(systemName: "arrow.clockwise") }
                                .buttonStyle(.arch(.icon(), size: .small))
                                .help(localized("Send your last message again"))
                                .accessibilityLabel(localized("Retry"))
                        }
                    }
                    // The first symbol lines up with the text's edge, close under its last line.
                    .padding(EdgeInsets(top: -4, leading: -5, bottom: 0, trailing: 0))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onHover { isHovering = $0 }
        case .thinking(let text):
            // The same line as in a stage's list, so thinking reads alike while the turn runs and after it folds.
            AgentThinkingLine(text: text, isOngoing: isNewest)
                .font(.callout)
        case .step(let step):
            if let question = step.question {
                AgentQuestionLine(step: step, question: question)
                    .font(.callout)
            } else {
                stepRow(step)
            }
        case .notice(let text):
            // A notice that fits on one line sits centered between two rules. A longer one takes the transcript's width under a single rule, instead of wrapping into a narrow column between the rules.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    VStack { Divider() }.frame(minWidth: 16)
                    noticeText(text)
                        .lineLimit(1)
                        .fixedSize()
                    VStack { Divider() }.frame(minWidth: 16)
                }
                VStack(spacing: 6) {
                    Divider()
                    noticeText(text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .agentCopyMenu(text)
        case .error(let text, let action):
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .font(.system(size: AgentPanelMetrics.supportingSize))
                    .foregroundStyle(ArchColor.error)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .agentCopyMenu(text)
                if let action {
                    button(for: action)
                        .buttonStyle(.arch(.secondary, size: .small))
                }
            }
        case .turnFooter(let model, let usage):
            VStack(alignment: .leading, spacing: 4) {
                Text(footer(model: model, usage: usage))
                    .font(.system(size: AgentPanelMetrics.detailSize))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .agentCopyMenu(footer(model: model, usage: usage))
                sources
            }
        }
    }

    /// The user's message's context menu.
    @ViewBuilder private func messageActions(_ text: String) -> some View {
        Button(localized("Copy")) { AgentPasteboard.copy(text) }
        if let editAndResend {
            Button(localized("Edit and Resend")) { editAndResend(text) }
        }
    }

    /// The buttons under a message show while the pointer is over it or the keyboard focus is on one, and always with VoiceOver, unless they `stay`. Their room is there either way, so nothing moves.
    private func messageButtons(stay: Bool = false, @ViewBuilder _ buttons: () -> some View) -> some View {
        HStack(spacing: ArchButtonSize.iconSpacing, content: buttons)
            .focused($isActionFocused)
            .opacity(stay || isHovering || isActionFocused || isVoiceOverOn ? 1 : 0)
    }

    /// A step as the same line a stage lists, which opens to its details, with Show Tab for the tab it acted in.
    private func stepRow(_ step: AgentStep) -> some View {
        AgentActivityLine(step: step, showTab: actions.showTab)
            .font(.callout)
    }

    /// Links to tabs read for this transcript item while they remain available.
    private var sources: some View {
        let available = item.pagesRead.compactMap { page -> (page: AgentReadPage, label: String)? in
            guard let tab = readTab(page) else { return nil }
            let title = tab.title.isEmpty ? (page.url.host ?? "") : tab.title
            return (page, title)
        }
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(available, id: \.page) { row in
                Button(row.label) {
                    if let current = readTab(row.page) { actions.showReadTab(current.id) }
                }
                .buttonStyle(.arch(.link, size: .small))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(row.label)
            }
        }
    }

    /// Builds the available recovery action for a transcript error.
    @ViewBuilder private func button(for action: AgentErrorAction) -> some View {
        switch action {
        case .retry:
            if let retry { Button(localized("Retry"), action: retry) }
        case .signIn(let provider): Button(localized("Sign In")) { actions.signIn(provider) }
        case .openAISettings: Button(localized("Open AI Settings"), action: actions.openAISettings)
        }
    }

    private func noticeText(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .textSelection(.enabled)
    }

    private func footer(model: AIModelRef?, usage: AIUsage?) -> String { Self.footer(model: model, usage: usage, settings: settings) }

    /// The model and tokens; a subscription shows no cost (docs/agents.md, Usage and cost).
    private static func footer(model: AIModelRef?, usage: AIUsage?, settings: AISettingsStore) -> String {
        var parts = [model.map(settings.title(of:)) ?? localized("Done")]
        if let usage {
            parts.append(localized("\((usage.inputTokens + usage.cachedInputTokens).formatted()) input and \(usage.outputTokens.formatted()) output tokens"))
        }
        if let model, let provider = settings.providers.first(where: { $0.id == model.provider }) {
            if provider.commandLineAgent != nil {
                parts.append(localized("Included in your subscription"))
            } else if let usage, let cost = settings.estimatedCost(of: usage, on: model) {
                parts.append(localized("about \(cost.amount.formatted(.currency(code: cost.currency).precision(.fractionLength(2...4)).locale(AppLocale.current)))"))
            }
        }
        return parts.joined(separator: " \u{00B7} ")
    }
}

extension View {
    /// Both entry points name the conversation and explain which browser tabs will close.
    @MainActor public func confirmAgentSessionDeletion(_ selection: Binding<AgentSession?>, delete: @escaping (AgentSession) -> Void) -> some View {
        alert(localized("Delete Session?"), isPresented: Binding(get: { selection.wrappedValue != nil }, set: { if !$0 { selection.wrappedValue = nil } }),
              presenting: selection.wrappedValue) { session in
            Button(localized("Delete Session"), role: .destructive) { delete(session) }
            Button(localized("Cancel"), role: .cancel) {}
        } message: { session in
            Text("This deletes “\(session.title)” and closes its remaining agent tabs. Tabs you kept stay open.", bundle: .module)
        }
    }
}

/// Keeps the transcript's bottom in view while the user is there. From macOS 15 a growing reply, a new item, or the user's own message scrolls to the bottom only while the user was at it when their last scroll ended; scrolling away stops that and shows a button that goes back.
/// From macOS 15 the scroll view keeps its top in place as content grows, and the transcript then follows with a spring, so the whole transcript rises and a new row comes up from the bottom edge in one motion; with Reduce Motion it jumps there. Before, the scroll view kept its bottom in place, so the content jumped up by the new row's height while the row faded in where it landed. Earlier than macOS 15, a new or changed last item scrolls there without animation, so scrolls never stack up while a reply streams.
private struct AgentBottomAnchor: ViewModifier {
    let proxy: ScrollViewProxy
    let bottomID: String
    let count: Int
    let last: AgentTranscriptItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether the transcript follows its bottom: until the user scrolls away, and again once they scroll back or send a message.
    @State private var follows = true
    @State private var isScrolling = false
    /// Set while Scroll to Bottom animates, so that its passing positions do not stop following.
    @State private var seeksBottom = false

    /// How far above the bottom a scroll may end and still count as at the bottom.
    private static let slack: CGFloat = 24

    private struct Extent: Equatable {
        var height: CGFloat
        var visibleHeight: CGFloat
        var distance: CGFloat
    }

    /// How the transcript follows new content: the spring new turns arrive with, so a streamed line and a new row rise alike.
    private static let follow = Animation.spring(response: 0.35, dampingFraction: 0.82)

    /// Scrolls to the bottom as content grows, with the spring unless Reduce Motion is on. The scroll's passing positions do not stop following.
    private func followBottom() {
        seeksBottom = true
        withAnimation(reduceMotion ? nil : Self.follow) { proxy.scrollTo(bottomID, anchor: .bottom) }
    }

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .alignment)
                // Content growth keeps the top in place; `followBottom` then moves to the new bottom.
                .defaultScrollAnchor(.top, for: .sizeChanges)
                .onScrollGeometryChange(for: Extent.self) { geometry in
                    Extent(height: geometry.contentSize.height, visibleHeight: geometry.visibleRect.height, distance: geometry.contentSize.height - geometry.visibleRect.maxY)
                } action: { old, new in
                    if new.distance <= Self.slack { seeksBottom = false }
                    if isScrolling {
                        follows = new.distance <= Self.slack
                    } else if new.height == old.height, new.visibleHeight == old.visibleHeight {
                        // The content and the panel stayed and the position moved: the scroller, the keyboard, or assistive technology moved it, which counts as the user's scroll unless the button is on its way down.
                        if !seeksBottom { follows = new.distance <= Self.slack }
                    } else if follows {
                        // Grown content rises into view; a resized panel keeps its bottom at once.
                        if new.visibleHeight == old.visibleHeight, new.height > old.height { followBottom() } else { proxy.scrollTo(bottomID, anchor: .bottom) }
                    }
                }
                .onScrollPhaseChange { _, phase, context in
                    isScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
                    if phase == .idle { follows = context.geometry.contentSize.height - context.geometry.visibleRect.maxY <= Self.slack }
                }
                .onChange(of: count) {
                    if case .user? = last?.kind { follows = true }
                    if follows { followBottom() }
                }
                .overlay(alignment: .bottom) {
                    ZStack {
                        if !follows {
                            Button {
                                follows = true
                                seeksBottom = true
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(bottomID, anchor: .bottom) }
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, height: 28)
                                    .archFloatingSurface(Circle())
                                    .contentShape(Circle())
                            }
                            .buttonStyle(ArchPlainButtonStyle(.control))
                            .padding(.bottom, 10)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.9)))
                            .help(localized("Scroll to Bottom"))
                            .accessibilityLabel(localized("Scroll to Bottom"))
                        }
                    }
                    .animation(.easeOut(duration: 0.15), value: follows)
                }
        } else {
            content
                .defaultScrollAnchor(.bottom)
                .onChange(of: last) { proxy.scrollTo(bottomID, anchor: .bottom) }
        }
    }
}

/// The transcript contains selectable AppKit views. Sample the two passing strips from the
/// document layer, before the panel controls are drawn. Blur increases away from the readable area.
private struct AgentTranscriptEdges: ViewModifier {
    let underlap: EdgeInsets
    let fade: CGFloat
    @Environment(\.colorScheme) private var colorScheme
    let updates: PassthroughSubject<NSScrollView, Never>
    private static let renderer = CIContext(options: [.cacheIntermediates: false])
    @State private var top: CGImage?
    @State private var bottom: CGImage?

    func body(content: Content) -> some View {
        content
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: fade)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: fade)
                }
            }
            .padding(underlap)
            .overlay {
                VStack(spacing: 0) {
                    if let top, underlap.top > 0 {
                        Image(decorative: top, scale: 1).renderingMode(.template).resizable().interpolation(.high)
                            .frame(height: underlap.top + fade)
                            .mask {
                                VStack(spacing: 0) {
                                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                        .frame(height: underlap.top)
                                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                        .frame(height: fade)
                                }
                            }
                    }
                    Spacer(minLength: 0)
                    if let bottom, underlap.bottom > 0 {
                        Image(decorative: bottom, scale: 1).renderingMode(.template).resizable().interpolation(.high)
                            .frame(height: underlap.bottom + fade)
                            .mask {
                                VStack(spacing: 0) {
                                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                                        .frame(height: fade)
                                    // It ends above the first box, whose fill lets what is behind it through.
                                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                        .frame(height: AgentPanelMetrics.boxInset)
                                    Spacer(minLength: 0)
                                }
                            }
                    }
                }
                // Use the current text color even when the appearance changes without scrolling.
                .foregroundStyle(.primary)
                .opacity(colorScheme == .dark ? 0.72 : 0.58)
                .allowsHitTesting(false)
            }
            .padding(.top, -underlap.top)
            .padding(.bottom, -underlap.bottom)
            .onReceive(updates) { scroll in
                guard let layer = scroll.documentView?.layer, underlap != EdgeInsets() else {
                    top = nil
                    bottom = nil
                    return
                }
                let visible = scroll.documentVisibleRect
                func strip(y: CGFloat, height: CGFloat, edge: VerticalEdge) -> CGImage? {
                    let rect = CGRect(x: visible.minX, y: y, width: visible.width, height: height)
                    guard height > fade, rect.intersects(layer.bounds),
                          let context = CGContext(data: nil, width: Int(ceil(rect.width)), height: Int(ceil(height)),
                                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
                    context.scaleBy(x: CGFloat(context.width) / rect.width, y: -CGFloat(context.height) / height)
                    context.translateBy(x: -rect.minX, y: -rect.maxY)
                    layer.render(in: context)
                    guard let image = context.makeImage() else { return nil }
                    // Core Image starts at the bottom. Black leaves the inner edge sharp.
                    // Ease in over the first line. Keep the title lighter than the input even on a short bar.
                    let source = CIImage(cgImage: image)
                    let ramp = CIFilter.smoothLinearGradient()
                    let distance = min(source.extent.height, 4 * fade)
                    let innerY = edge == .top ? source.extent.minY : source.extent.maxY
                    ramp.point0 = CGPoint(x: 0, y: innerY)
                    ramp.point1 = CGPoint(x: 0, y: innerY + (edge == .top ? distance : -distance))
                    ramp.color0 = .black
                    ramp.color1 = .white
                    let blur = CIFilter.maskedVariableBlur()
                    blur.inputImage = source
                    blur.mask = ramp.outputImage?.cropped(to: source.extent)
                    blur.radius = edge == .top ? 5 : 12
                    guard let output = blur.outputImage else { return nil }
                    return Self.renderer.createCGImage(output, from: source.extent)
                }
                top = visible.minY > layer.bounds.minY
                    ? strip(y: visible.minY - underlap.top, height: underlap.top + fade, edge: .top) : nil
                bottom = visible.maxY < layer.bounds.maxY
                    ? strip(y: visible.maxY - fade, height: underlap.bottom + fade, edge: .bottom) : nil
            }
    }
}

/// Reports scroll-wheel and trackpad scrolling over the enclosing scroll view, which only the user makes: true at the first event, false a moment after the last. It takes no clicks.
private struct AgentUserScrollIndicators: NSViewRepresentable {
    let changed: (Bool) -> Void
    let updates: PassthroughSubject<NSScrollView, Never>

    func makeNSView(context: Context) -> WatcherView { WatcherView() }

    func updateNSView(_ view: WatcherView, context: Context) {
        view.changed = changed
        view.updates = updates
        view.refresh()
    }

    static func dismantleNSView(_ view: WatcherView, coordinator: ()) { view.stop() }

    final class WatcherView: NSView {
        var changed: ((Bool) -> Void)?
        private var monitor: Any?
        var updates: PassthroughSubject<NSScrollView, Never>?
        private var pending = false

        // Coalesce layout and scroll changes and sample only after the document has updated.
        @objc func refresh() {
            guard !pending else { return }
            pending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                pending = false
                if window != nil, let scroll = enclosingScrollView { updates?.send(scroll) }
            }
        }

        private var endTimer: Timer?
        private var isScrolling = false
        /// How long the scroller stays after the last scroll event, about as long as the system takes to fade it.
        private static let linger: TimeInterval = 1.2

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return stop() }
            guard monitor == nil else { return }
            if let clip = enclosingScrollView?.contentView {
                NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.boundsDidChangeNotification, object: clip)
                NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSView.frameDidChangeNotification, object: clip)
                refresh()
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                self?.saw(event)
                return event
            }
        }

        private func saw(_ event: NSEvent) {
            guard let window, event.window === window, let scroll = enclosingScrollView,
                  scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) else { return }
            if !isScrolling {
                isScrolling = true
                changed?(true)
            }
            endTimer?.invalidate()
            endTimer = Timer.scheduledTimer(withTimeInterval: Self.linger, repeats: false) { [weak self] _ in
                guard let self, self.isScrolling else { return }
                self.isScrolling = false
                self.changed?(false)
            }
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            endTimer?.invalidate()
            endTimer = nil
            if isScrolling {
                isScrolling = false
                changed?(false)
            }
        }
    }
}

/// A row of the newest turn that its fold hides or shows: its height scales to nothing or back with the transaction's animation, clipping it from the bottom, so the fold is a layout change and never a fade in place. Reduce Motion animates nothing, so it changes at once. A hidden row takes no clicks and is hidden from assistive apps.
struct AgentFoldRow: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        AgentCollapse(scale: isShown ? 1 : 0) {
            content
        }
        // A clip that reaches past the sides, so a wide table that bleeds into the transcript's padding keeps its edges.
        .mask { Rectangle().padding(.horizontal, -200) }
        .allowsHitTesting(isShown)
        .accessibilityHidden(while: !isShown)
    }
}

/// Lays out its one view at the top with its height scaled by `scale`, which animates.
struct AgentCollapse: Layout {
    var scale: CGFloat

    var animatableData: CGFloat {
        get { scale }
        set { scale = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let view = subviews.first else { return .zero }
        let size = view.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: size.width, height: size.height * max(0, scale))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
    }
}
