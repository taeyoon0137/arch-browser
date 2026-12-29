// Cards in the agent panel show the host's facts before the agent's own words (docs/agents.md, Approval interface).
// The facts name the step, tab, site, marked viewport element, and exact text, address, or tab name to send.
// A card warns first when the agent's words name a secret. The P19 card explains what Allow for This Tab permits.
// No card has a default button, so Return and Space answer none; the hand-off card's Done only takes the accent color, since Return goes to the page it shows.
// A question card is the exception: Return in its field sends the answer, and on its rows chooses one (`AgentQuestionKeys`); none of its answers needs a pointer click.
// Sensitive Allow, Share, and Done require a pointer click on their button that no other program posted (`AgentPointerCheck`).
// For outside clients, sensitive Allow and Share also require Touch ID or the login password (`AgentApprovals.answer(_:with:)`).
import AgentControl
import AppKit
import ARCHEngine
import Controls
import Darwin
import Security
import SwiftUI

/// One approval card in an agent panel: the host's facts about the step, the agent's words, and the user's answers.
struct AgentApprovalCard: View {
    let approval: AgentApproval
    @ObservedObject var approvals: AgentApprovals
    /// Finds the tab a card names, so that its sentence names the tab by its title or site instead of the handle agents use.
    var tab: ((UUID) -> AgentTabInfo?)? = nil
    /// The in-app session's mode, which decides whether a card warns about a secret its words name; nil for an outside client, whose cards always warn.
    var mode: AgentAccessLevel? = nil
    /// The live page `hand_to_user` hands to the user while this window's agent panel holds its tab, which the hand-off card shows between its words and its answers.
    var handedPage: AnyView? = nil
    /// A tab's icon as the sidebar draws it, in front of its title.
    var tabIcon: ((UUID) -> AnyView?)? = nil
    /// An engine's mark, in front of its name.
    var engineIcon: ((EngineKind) -> AnyView?)? = nil
    /// Whether a question card may take the keyboard focus as it appears: only the one card that a panel shows first.
    var mayTakeFocus = false
    /// Whether the card stands on the handed page itself, as an outside call's hand-off card does (`AgentOutsideCard`): the headline speaks of this page, and the page line with Show Tab stays out.
    var isOnPage = false
    /// Whether a message field stands under the card, as in a session's panel, and takes the user's instruction; the card has a field of its own otherwise.
    var hasMessageField = false
    let showTab: () -> Void
    @State private var reply = ""
    @State private var isReplyFieldFocused = false
    @State private var written = ""
    @State private var chosenTab: UUID?
    /// Whether a button that takes only a real click refused one another program made, which the card then says.
    @State private var pointerWasRejected = false
    /// Kept here, since the facts are drawn twice: as they are, and in a scroll view.
    @State private var showsRules = false
    @State private var showsLargeCapture = false
    /// The offered answer that Return chooses, which ↑ and ↓ move.
    @State private var highlightedChoice: Int?
    @State private var hoveredChoice: Int?
    /// The answer of a permission card under the pointer.
    @State private var hoveredAnswer: Int?
    @FocusState private var questionFocus: QuestionFocus?
    private enum QuestionFocus: Hashable { case choices }
    /// Raised to put the keyboard focus in the answer field, an AppKit text view that SwiftUI's focus does not reach.
    @State private var fieldFocusRequest = 0
    /// Whether the answer field holds the focus, which draws its ring.
    @State private var isAnswerFieldFocused = false
    /// The card's SwiftUI text field that holds the focus, which draws its ring.
    @FocusState private var isNoteFocused: Bool
    @State private var choiceRowsHeight: CGFloat = 0
    /// The answer as typed, kept here so that typing redraws only this card; each change also goes to `approvals` as the draft, which publishes nothing (`AgentApprovals.setDraftAnswer(_:to:)`), so a closing window loses none.
    @State private var answerText = ""
    private var answerBinding: Binding<String> {
        Binding(get: { answerText }, set: { text in
            answerText = text
            approvals.setDraftAnswer(text, to: approval.id)
        })
    }
    @Environment(\.controlActiveState) private var controlActiveState
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if case .handToUser(let reason) = approval.kind {
                handOff(reason)
            } else if case .question(let choices) = approval.kind {
                question(choices)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    // Facts that do not fit scroll inside the card, so the decision below always stays in view.
                    ViewThatFits(in: .vertical) {
                        facts
                        ScrollView { facts }
                    }
                    decision
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .archBox(cornerRadius: AgentPanelMetrics.boxRadius)
            }
        }
        // Only a sensitive card carries an outline, in orange.
        .overlay(RoundedRectangle(cornerRadius: AgentPanelMetrics.boxRadius, style: .continuous).strokeBorder(approval.isSensitive ? ArchColor.sensitiveEdge : Color.clear))
    }

    /// `hand_to_user`'s card: a headline that says what to do, the agent's words as body text, the page's name and site with Show Tab, the page itself while the panel holds it, then the note and the answers, with the hint beside them. Only an outside client's card names who asks, in a footer.
    /// The answers always stay in view: in a short panel the page gives up height first, down to its least, and then the words scroll (`AgentHandOffLayout`).
    private func handOff(_ reason: String) -> some View {
        AgentHandOffLayout(spacing: 10) {
            ViewThatFits(in: .vertical) {
                handOffWords(reason)
                ScrollView { handOffWords(reason) }
            }
            if !isOnPage { handedPageGroup }
            handOffAnswers
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .archBox(cornerRadius: AgentPanelMetrics.boxRadius)
    }

    /// `ask_user`'s card where no message box can hold the question, or the box already holds a message (`AgentQuestionPrompt`), top down: the question in bold, the offered answers as one column of rows, then the answer field, one hint, and Skip and Answer, Answer in the accent color. Only an outside client's card names who asks, in a footer. The field and the buttons always stay in view; in a short panel the rows give up height first and scroll, and then the question scrolls.
    /// Keys: in the field, Return sends and Shift-Return adds a line, and Return that ends an input method's composition only ends it; on the rows, the first ↑ or ↓ highlights one and moves the highlight after, Return chooses the highlighted row, and 1 to 9 choose a row (`AgentQuestionKeys`). With `mayTakeFocus`, the card takes the focus as it appears only while its window is key and no view there, or only the panel's empty message field, has the focus (`AgentQuestionKeys.focusTarget(from:windowIsKey:)`).
    private func question(_ choices: [String]) -> some View {
        AgentHandOffLayout(spacing: 10) {
            ViewThatFits(in: .vertical) {
                questionWords
                ScrollView { questionWords }
            }
            // The rows are made once, so that their focus stays when the question starts or stops scrolling.
            if !choices.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView { choiceRows(choices).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { choiceRowsHeight = $0 } }
                        .scrollBounceBehavior(.basedOnSize)
                        // The highlighted row comes into view when the rows scroll.
                        .onChange(of: highlightedChoice) { if let highlightedChoice { proxy.scrollTo(highlightedChoice) } }
                }
                    .frame(minHeight: min(choiceRowsHeight, 72), idealHeight: choiceRowsHeight, maxHeight: choiceRowsHeight)
            }
            questionAnswers(choices)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .archBox(cornerRadius: AgentPanelMetrics.boxRadius)
        .onAppear {
            answerText = approvals.draftAnswer(to: approval.id)
            takeFocus(choices)
        }
        // A client panel's next card is on screen already when the card above it is answered, and becomes the first.
        .onChange(of: mayTakeFocus) { takeFocus(choices) }
    }

    /// Takes the keyboard focus where `AgentQuestionKeys.focusTarget(from:windowIsKey:panelHeldFocus:)` says, as the card becomes its panel's first.
    private func takeFocus(_ choices: [String]) {
        guard mayTakeFocus else { return }
        DispatchQueue.main.async {
            let held = approvals.takeFocusHandoff(for: approval.ownerID, cardID: approval.id)
            switch AgentQuestionKeys.focusTarget(from: NSApp.keyWindow?.firstResponder, windowIsKey: controlActiveState == .key, panelHeldFocus: held) {
            case .none: return
            case .answerField: fieldFocusRequest += 1
            case .card: if choices.isEmpty { fieldFocusRequest += 1 } else { questionFocus = .choices }
            }
        }
    }

    private var questionWords: some View { AgentQuestionWords(approval: approval, mode: mode) }

    /// The offered answers. Above the message box they are the box's own rows, whose shortcuts work while the message keeps the keyboard.
    @ViewBuilder private func choiceRows(_ choices: [String]) -> some View {
        if hasMessageField {
            choiceKeys(choices, on: AgentAnswerRows(choices: choices, picked: questionFocus == .choices ? highlightedChoice : nil) { answerQuestion(.answer($0)) })
        } else {
            choiceKeys(choices, on: numberedRows(choices))
        }
    }

    /// Rows in the composer's suggestion style: the row's number, its answer, and the fill under the highlight or the pointer.
    private func numberedRows(_ choices: [String]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                Button { answerQuestion(.answer(choice)) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: index < 9 ? "\(index + 1)" : "")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        Text(choice)
                            .font(.callout)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    // The panel's row fill under the keys' highlight or the pointer, as the composer's suggestions take.
                    .archRowFill(isHovering: highlightedChoice == index && questionFocus == .choices || hoveredChoice == index)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.archPlain)
                .onHover { hoveredChoice = $0 ? index : (hoveredChoice == index ? nil : hoveredChoice) }
                .id(index)
                .accessibilityLabel(choice)
                .accessibilityAddTraits(highlightedChoice == index ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localized("Offered answers"))
    }

    private func choiceKeys(_ choices: [String], on rows: some View) -> some View {
        rows
        .focusable()
        .focusEffectDisabled()
        .focused($questionFocus, equals: .choices)
        .onKeyPress(phases: .down) { press in
            // Command-Return answers at once with the highlighted row, or else the typed answer.
            if press.key == .return, press.modifiers.intersection([.shift, .control, .option, .command]) == .command {
                return answerNow(choices) ? .handled : .ignored
            }
            let key: AgentQuestionKeys.ChoiceKey
            switch press.key {
            case .upArrow: key = .up
            case .downArrow: key = .down
            case .return: key = .choose
            default:
                guard let digit = press.characters.first?.wholeNumberValue else { return .ignored }
                key = .digit(digit)
            }
            guard AgentQuestionKeys.choiceAccepts(press.modifiers) else { return .ignored }
            switch AgentQuestionKeys.choice(key, highlighted: highlightedChoice, count: choices.count) {
            case .pass: return .ignored
            case .highlight(let index): highlightedChoice = index
            case .choose(let index): answerQuestion(.answer(choices[index]))
            }
            return .handled
        }
    }

    private func questionAnswers(_ choices: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                AgentAnswerField(text: answerBinding, cardID: approval.id, placeholder: hasMessageField && !choices.isEmpty ? localized("Or type your own answer") : localized("Your answer"), focusRequest: fieldFocusRequest,
                                 onFocusChange: { isAnswerFieldFocused = $0 }, onSubmitNow: { answerNow(choices) }) { submitFromField(choices) }
                    .modifier(AgentCardField(isFocused: isAnswerFieldFocused))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        if showsHint(choices) { questionHint(choices).lineLimit(1) }
                        Spacer(minLength: 8)
                        questionButtons
                    }
                    VStack(alignment: .trailing, spacing: 6) {
                        if showsHint(choices) {
                            questionHint(choices)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        HStack(spacing: 6) { questionButtons }
                    }
                }
                .controlSize(.small)
                pointerNote
            }
            if approval.isOutsideClient {
                AgentDetailRow(title: localized("Requested by")) {
                    Text(approval.clientName).lineLimit(1).truncationMode(.tail).help(approval.clientName)
                }
                .font(.system(size: AgentPanelMetrics.detailSize))
            }
        }
    }

    /// The box's rows already show their shortcuts, and the hint's keys would go to the message being written.
    private func showsHint(_ choices: [String]) -> Bool { !hasMessageField || choices.isEmpty }

    /// The card's one hint: how the keys choose a row, with the digits its rows take, or how they send the answer.
    private func questionHint(_ choices: [String]) -> some View {
        let digits = min(9, choices.count)
        return Text(choices.isEmpty ? localized("Return to send \u{00B7} Shift-Return for a new line")
                    : digits == 1 ? localized("Choose with \u{2191}\u{2193} and Return, or 1") : localized("Choose with \u{2191}\u{2193} and Return, or 1\u{2013}\(digits)"))
            .font(.system(size: AgentPanelMetrics.detailSize))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var questionButtons: some View {
        AgentPointerButton(title: localized("Skip"), requiresPointer: false, look: .quiet) { answerQuestion(.cancel("")) }
        AgentPointerButton(title: localized("Answer"), requiresPointer: false, look: .prominent) { sendQuestionAnswer() }
            .disabled(answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help(localized("Answer (\u{2318}\u{21A9})"))
    }

    /// Sends the typed answer without the spaces and line breaks around it, such as a line break an input method leaves.
    private func sendQuestionAnswer() {
        let text = answerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        answerQuestion(.answer(text))
    }

    /// Return in the answer field: an empty field on a card that offers answers moves the focus to the rows and highlights the first, and sends nothing; otherwise it sends.
    private func submitFromField(_ choices: [String]) {
        if answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !choices.isEmpty {
            highlightedChoice = 0
            questionFocus = .choices
            return
        }
        sendQuestionAnswer()
    }

    /// Command-Return on the field or the rows: the highlighted row's answer, or else the typed one, goes at once; with neither, nothing happens.
    @discardableResult private func answerNow(_ choices: [String]) -> Bool {
        if let index = highlightedChoice, choices.indices.contains(index), questionFocus == .choices || answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            answerQuestion(.answer(choices[index]))
            return true
        }
        guard !answerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        sendQuestionAnswer()
        return true
    }

    /// Answers the question card, noting first whether it held the keyboard focus, so that the panel's next card, or its message field, takes it back.
    private func answerQuestion(_ given: AgentApprovalAnswer) {
        if questionFocus != nil || (NSApp.keyWindow?.firstResponder as? AgentAnswerTextView)?.cardID == approval.id {
            approvals.noteFocusHandoff(from: approval.id, ownerID: approval.ownerID)
        }
        answer(given)
    }

    /// The hand-off card's headline and the agent's words, after a secret warning when one applies. The headline speaks of the page the card shows, or of the tab elsewhere.
    private func handOffWords(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if approval.namesSecret, mode.map(AgentPolicy.showsSecretWarning(in:)) ?? true {
                Text(AgentCardText.policy(AgentPolicy.secretWarning))
                    .font(.system(size: AgentPanelMetrics.bodySize, weight: .semibold))
                    .foregroundStyle(ArchColor.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(AgentCardText.handOffHeadline(reason, showsPage: handedPage != nil || isOnPage))
                .font(.system(size: AgentPanelMetrics.titleSize, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            if let says = approval.agentSays, !says.isEmpty {
                Text(says)
                    .font(.system(size: AgentPanelMetrics.bodySize))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The handed tab's line, and the page below it while the panel holds it.
    private var handedPageGroup: some View {
        VStack(alignment: .leading, spacing: 6) {
            handedPageLine
            if let handedPage {
                // At its full height while the panel has room, and lower, down to its least, in a short panel.
                handedPage
                    .frame(minHeight: AgentPanelMetrics.handedPageMinHeight, idealHeight: AgentPanelMetrics.handedPageHeight, maxHeight: AgentPanelMetrics.handedPageHeight)
                    .modifier(AgentOutputBlock())
                    .transition(.opacity)
            }
        }
    }

    /// The note, the hint and the answers, and an outside client's footer.
    private var handOffAnswers: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                TextField(localized("A note for the agent (optional)"), text: $written, axis: .vertical)
                    .focused($isNoteFocused)
                    .modifier(AgentCardField(isFocused: isNoteFocused))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        handOffHint.lineLimit(1)
                        Spacer(minLength: 8)
                        handOffButtons
                    }
                    VStack(alignment: .trailing, spacing: 6) {
                        handOffHint
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 6) { handOffButtons }
                    }
                }
                .controlSize(.small)
            }
            if approval.isOutsideClient {
                AgentDetailRow(title: localized("Requested by")) {
                    Text(approval.clientName).lineLimit(1).truncationMode(.tail).help(approval.clientName)
                }
                .font(.system(size: AgentPanelMetrics.detailSize))
            }
        }
    }

    /// The handed tab's icon, title, and site on one line, with Show Tab at its end.
    private var handedPageLine: some View {
        let info = approval.tabID.flatMap { tab?($0) }
        let title = info?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let site = AgentCardText.isExtensionPage(info?.url) ? nil : approval.site ?? info?.url?.host?.lowercased()
        return HStack(spacing: 6) {
            if let icon = approval.tabID.flatMap({ tabIcon?($0) }) {
                icon.frame(width: 16, height: 16)
            }
            // Never the handle agents use: the title, the site, the address, or the word Tab.
            Text(verbatim: title.isEmpty ? (site ?? info?.url?.absoluteString ?? localized("Tab")) : title)
                .font(.system(size: AgentPanelMetrics.supportingSize, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .help(title)
            if let site, !title.isEmpty, site != title {
                Text(verbatim: site)
                    .font(.system(size: AgentPanelMetrics.supportingSize))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(-1)
            }
            Spacer(minLength: 6)
            if approval.tabID != nil {
                Button(localized("Show Tab"), action: showTab)
                    .buttonStyle(.arch(.link, size: .small))
            }
        }
    }

    private var handOffHint: some View {
        Text("Do the step in the tab, then choose Done.", bundle: .module)
            .font(.system(size: AgentPanelMetrics.detailSize))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var handOffButtons: some View {
        AgentPointerButton(title: localized("Cancel"), requiresPointer: false) { answer(.cancel(written)) }
        AgentPointerButton(title: localized("Done"), requiresPointer: true, look: .prominent, onRejected: { pointerWasRejected = true }) { answer(.done(written)) }
    }

    /// The host's facts, then the agent's own words.
    private var facts: some View {
        VStack(alignment: .leading, spacing: 8) {
            if approval.namesSecret, mode.map(AgentPolicy.showsSecretWarning(in:)) ?? true {
                Text(AgentCardText.policy(AgentPolicy.secretWarning))
                    .font(.system(size: AgentPanelMetrics.bodySize, weight: .semibold))
                    .foregroundStyle(ArchColor.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(AgentCardText.naming(approval.shownAction, handle: approval.tabHandle, tab: approval.tabID.flatMap { tab?($0) }))
                .font(.system(size: AgentPanelMetrics.titleSize, weight: .semibold))
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            details
            if let capture = approval.capture {
                Button { showsLargeCapture = true } label: {
                    Image(nsImage: capture)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .frame(maxWidth: .infinity, maxHeight: AgentPanelMetrics.captureMaxHeight, alignment: .leading)
                }
                .buttonStyle(.archPlain)
                .help(localized("Show Larger"))
                .accessibilityLabel(localized("The page, with the element marked"))
                .accessibilityHint(localized("Shows the capture larger"))
                .popover(isPresented: $showsLargeCapture) {
                    Image(nsImage: capture)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: min(capture.size.width, AgentPanelMetrics.largeCaptureMaxSide),
                               maxHeight: min(capture.size.height, AgentPanelMetrics.largeCaptureMaxSide))
                        .padding(AgentPanelMetrics.boxPadding)
                }
            }
            if let exactText = approval.exactText {
                let shown = exactText.prefix(AgentLimits.cardTextCharacters)
                // Above the text, since the card scrolls and its end may never come into view.
                if shown.endIndex < exactText.endIndex {
                    textNote(localized("Only the first \(AgentLimits.cardTextCharacters.formatted()) characters are shown."))
                }
                exactTextView(String(shown))
                    .font(.system(size: AgentPanelMetrics.supportingSize).monospaced())
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(colors.quoteFill(in: colorScheme)))
            }
            if let note = approval.displayExactTextNote ?? approval.exactTextNote { textNote(note) }
            if !approval.rules.isEmpty {
                DisclosureGroup(isExpanded: $showsRules) {
                    Text(approval.rules.map { AgentCardText.policy(AgentPolicy.entry($0).sentence) }.joined(separator: " "))
                        .font(.system(size: AgentPanelMetrics.detailSize))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } label: {
                    Text("Why Arch asks", bundle: .module)
                        .font(.system(size: AgentPanelMetrics.detailSize))
                        .foregroundStyle(.secondary)
                }
            }
            if let says = approval.agentSays, !says.isEmpty {
                Text(says)
                    .font(.body)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// What the step acts on and changes, on as few lines as it fits: each with the icon that says what it is, or its name where no icon does. A session the user started in Arch is the panel's own conversation, so only an outside client's card names who asks.
    @ViewBuilder private var details: some View {
        let tabID = approval.tabHandle == nil ? nil : approval.tabID
        if approval.isOutsideClient || tabID != nil || !approval.details.isEmpty {
            AgentCardDetailLayout(spacing: 12, lineSpacing: 6) {
                if approval.isOutsideClient { detail(AgentCardDetail(localized("Requested by"), approval.clientName)) }
                if let tabID {
                    HStack(alignment: .top, spacing: 8) {
                        if let named = AgentCardDetail.tab(tab?(tabID)) { detail(named) }
                        Button(localized("Show Tab"), action: showTab).buttonStyle(.arch(.link, size: .small)).fixedSize()
                    }
                }
                ForEach(Array(approval.details.enumerated()), id: \.offset) { detail($0.element) }
            }
            .font(.system(size: AgentPanelMetrics.supportingSize))
        }
    }

    private func detail(_ detail: AgentCardDetail) -> some View {
        // A page's title may be of any length, so it stays on one line; whatever else the user allows is shown whole.
        let isTitle = if case .tab? = detail.icon { true } else { false }
        return HStack(alignment: .top, spacing: 6) {
            if let icon = detail.icon {
                self.icon(icon).foregroundStyle(.secondary).frame(width: 16, height: 16)
            } else {
                Text(detail.name).foregroundStyle(.secondary).fixedSize()
            }
            Text(verbatim: detail.value)
                .lineLimit(isTitle ? 1 : nil)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help("\(detail.name): \(detail.value)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(detail.name): \(detail.value)")
    }

    @ViewBuilder private func icon(_ icon: AgentCardDetail.Icon) -> some View {
        switch icon {
        case .tab(let id):
            if let icon = id.flatMap({ tabIcon?($0) }) { icon } else { symbol("globe") }
        case .engine(let engine):
            if let mark = engineIcon?(engine) { mark } else { symbol("gearshape") }
        case .symbol(let name):
            symbol(name)
        }
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: AgentPanelMetrics.supportingSize, weight: .medium))
    }

    /// What the user answers with: what the answer permits, its fields, and its rows. The rows stand a little further from what is above them than from each other.
    private var decision: some View {
        let hasReplyField = approval.takesReply && !hasMessageField
        return VStack(alignment: .leading, spacing: 8) {
            inputs
            answers
                .padding(.top, 4)
            if hasReplyField { replyField }
            pointerNote
        }
    }

    /// Takes an instruction in place of yes or no where no message field stands under the card. Return sends it, and so does the button that shows once there is something to send.
    private var replyField: some View {
        let isEmpty = reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return AgentAnswerField(text: $reply, cardID: approval.id, placeholder: localized("Tell the agent what to do instead"), focusRequest: 0,
                                onFocusChange: { isReplyFieldFocused = $0 }, onSubmitNow: sendReply, onSubmit: sendReply)
            .padding(.trailing, isEmpty ? 0 : 22)
            .modifier(AgentCardField(isFocused: isReplyFieldFocused))
            // The card's view goes away while another card or tab is in front.
            .onAppear { reply = approvals.draftAnswer(to: approval.id) }
            .onChange(of: reply) { approvals.setDraftAnswer(reply, to: approval.id) }
            .overlay(alignment: .bottomTrailing) {
                if !isEmpty {
                    AgentRoundButton(symbol: "arrow.up", isEnabled: true, action: sendReply)
                        .help(localized("Send Reply (\u{21A9})"))
                        .accessibilityLabel(localized("Send Reply"))
                        .padding(3)
                }
            }
    }

    private func sendReply() {
        let text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { answer(.reply(text)) }
    }

    /// Says why a button did nothing when it refused a click another program made, such as a utility that clicks for the pointer.
    @ViewBuilder private var pointerNote: some View {
        if pointerWasRejected {
            Text("Click the button yourself. A click another app makes cannot approve this step.", bundle: .module)
                .font(.system(size: AgentPanelMetrics.detailSize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What the card says about the exact text.
    private func textNote(_ note: String) -> some View {
        Text(note)
            .font(.system(size: AgentPanelMetrics.detailSize))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The exact text, and for an address the session has not seen (P13), the parts no page or the user showed, marked.
    private func exactTextView(_ text: String) -> Text {
        guard let question = approval.addressQuestion else { return Text(verbatim: text) }
        let marked = question.markedAddress
        var address = AttributedString(marked.text)
        for part in marked.unseen {
            guard let range = Range(part, in: address) else { continue }
            address[range].backgroundColor = ArchColor.unseenTextFill
        }
        return Text(address)
    }

    @ViewBuilder private var inputs: some View {
        switch approval.kind {
        case .organizeSidebar:
            Text(verbatim: localized("Allow for This Session lets \(approval.clientName) list and organize these tabs and folders until the session ends, as you would by hand."))
                .font(.system(size: AgentPanelMetrics.detailSize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .renameSharedTab:
            Text(verbatim: localized("Allow for This Tab lets \(approval.clientName) rename this tab again without asking. A name you give the tab yourself always stays."))
                .font(.system(size: AgentPanelMetrics.detailSize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .shareSessionTab(let tabs), .requestTab(let tabs, _):
            if tabs.isEmpty {
                Text("No eligible tabs to share in this Persona.", bundle: .module)
                    .font(.system(size: AgentPanelMetrics.detailSize))
                    .foregroundStyle(.secondary)
            } else {
                let labels = AgentTabInfo.attachmentLabels(for: tabs)
                Picker(localized("Tab to share"), selection: $chosenTab) {
                    Text("Choose a tab", bundle: .module).tag(UUID?.none)
                    ForEach(tabs) { tab in
                        Text(verbatim: labels[tab.id] ?? tab.attachmentLabel).tag(Optional(tab.id))
                    }
                }
                // The chosen tab's full address, which the user reviews before Share.
                if let selected = tabs.first(where: { $0.id == chosenTab }) {
                    Text(verbatim: selected.attachmentAddress ?? selected.attachmentLabel)
                        .font(.system(size: AgentPanelMetrics.supportingSize).monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 6).fill(colors.quoteFill(in: colorScheme)))
                }
            }
        default:
            EmptyView()
        }
    }

    /// The answers as a list to choose from: what allows the step first, and what refuses it last. Allow on a sensitive card and Share take only a real click.
    private var answers: some View {
        VStack(spacing: 4) {
            switch approval.kind {
            case .shareSessionTab, .requestTab:
                answerRow(0, localized("Share"), symbol: "checkmark.circle", requiresPointer: true) { _ in if let chosenTab { answer(.tab(chosenTab)) } }
                    .disabled(chosenTab == nil)
                answerRow(1, localized("Don\u{2019}t Share"), symbol: "xmark", requiresPointer: false) { _ in answer(.deny) }
            default:
                ForEach(Array(approval.answers.enumerated()), id: \.offset) { index, offer in
                    answerRow(index, offer.title(site: approval.shownSite), symbol: offer.rowSymbol, requiresPointer: offer.allows && approval.isSensitive) { answer(offer, in: $0) }
                }
            }
        }
    }

    /// One answer, with its symbol before its title.
    private func answerRow(_ index: Int, _ title: String, symbol: String, requiresPointer: Bool, action: @escaping (NSWindow?) -> Void) -> some View {
        AgentPointerButton(title: title, requiresPointer: requiresPointer, look: .row(symbol: symbol), isHovered: hoveredAnswer == index, onRejected: { pointerWasRejected = true }, inWindow: action)
            .help(title) // a long site name shortens in the row
            .frame(maxWidth: .infinity)
            .onHover { hoveredAnswer = $0 ? index : (hoveredAnswer == index ? nil : hoveredAnswer) }
    }

    /// Answers in the card's window, where a file chooser's Allow opens Arch's panel (P7).
    private func answer(_ answer: AgentApprovalAnswer, in window: NSWindow? = nil) {
        Task { await approvals.answer(approval.id, with: answer, in: window) }
    }
}

/// The hand-off card's words, page group, and answers, top down, or a question card's words and answers. The answers keep their height; in a short panel the page group gives up height first, down to its least, and the words then take what is left, which their view fills by scrolling.
private struct AgentHandOffLayout: Layout {
    var spacing: CGFloat

    private func heights(_ subviews: Subviews, width: CGFloat?, height: CGFloat?) -> [CGFloat] {
        // Without a page group, as on a question card: the words and the answers.
        if subviews.count == 2 {
            let words = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            let answers = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            guard let height else { return [words, answers] }
            return [min(words, max(0, height - answers - spacing)), answers]
        }
        guard subviews.count == 3 else { return subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height } }
        let words = subviews[0].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        let pageLeast = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: 0)).height
        let pageMost = subviews[1].sizeThatFits(ProposedViewSize(width: width, height: .infinity)).height
        let answers = subviews[2].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        guard let height else { return [words, pageMost, answers] }
        let room = max(0, height - answers - spacing * 2)
        let page = min(pageMost, max(pageLeast, room - words))
        return [min(words, max(0, room - page)), page, answers]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let heights = heights(subviews, width: proposal.width, height: proposal.height)
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let heights = heights(subviews, width: bounds.width, height: bounds.height)
        var y = bounds.minY
        for (subview, height) in zip(subviews, heights) {
            subview.place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: height))
            y += height + spacing
        }
    }
}

/// Sets a card's details one after another, each at its own width, and starts a new line where the next one does not fit. One wider than the card shortens or wraps on a line of its own.
private struct AgentCardDetailLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    private func frames(_ subviews: Subviews, width: CGFloat) -> [CGRect] {
        var corner = CGPoint.zero
        var lineHeight: CGFloat = 0
        return subviews.map { subview in
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if corner.x > 0, corner.x + size.width > width {
                corner = CGPoint(x: 0, y: corner.y + lineHeight + lineSpacing)
                lineHeight = 0
            }
            defer {
                corner.x += size.width + spacing
                lineHeight = max(lineHeight, size.height)
            }
            return CGRect(origin: corner, size: size)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(subviews, width: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

/// What a question card's keys do, apart from the views that read them.
enum AgentQuestionKeys {
    enum FieldAction: Equatable {
        /// The field handles the key itself, as Return with Option, Control, or Command.
        case pass
        case newline
        case send
        /// Command-Return: the answer goes at once, as Answer sends it, never moving the focus to the rows.
        case sendNow
    }

    /// The modifiers that change what a key does; Caps Lock, the numeric pad, and the function key, which arrows and Return can carry, do not.
    static let deciding: NSEvent.ModifierFlags = [.shift, .control, .option, .command]

    /// Return in the answer field, which the field asks only once an input method has handled the key (`AgentAnswerTextView.doCommand(by:)`): Shift adds a line, no deciding modifier sends, Command sends at once, and others are the field's own.
    static func field(returnWith modifiers: NSEvent.ModifierFlags) -> FieldAction {
        let deciding = modifiers.intersection(Self.deciding)
        if deciding.isEmpty { return .send }
        if deciding == .command { return .sendNow }
        return deciding == .shift ? .newline : .pass
    }

    /// Whether the rows take a key: one without Shift, Control, Option, or Command.
    static func choiceAccepts(_ modifiers: EventModifiers) -> Bool {
        modifiers.intersection([.shift, .control, .option, .command]).isEmpty
    }

    enum ChoiceKey: Equatable {
        case up, down, choose
        case digit(Int)
    }

    enum ChoiceAction: Equatable {
        case pass
        case highlight(Int)
        case choose(Int)
    }

    /// A key on the rows of offered answers: ↑ and ↓ move the highlight within the rows, Return chooses the highlighted row or, with none, highlights the first, and 1 to 9 choose that row.
    static func choice(_ key: ChoiceKey, highlighted: Int?, count: Int) -> ChoiceAction {
        guard count > 0 else { return .pass }
        switch key {
        case .up: return .highlight(max(0, (highlighted ?? 0) - 1))
        case .down: return .highlight(highlighted.map { min(count - 1, $0 + 1) } ?? 0)
        // Before an arrow highlights a row, Return only highlights the first.
        case .choose: return highlighted.map { $0 < count ? .choose($0) : .pass } ?? .highlight(0)
        case .digit(let digit): return (1...min(9, count)).contains(digit) ? .choose(digit - 1) : .pass
        }
    }

    enum FocusTarget: Equatable {
        /// The focus stays where it is.
        case none
        /// The rows when the card offers answers, the answer field otherwise.
        case card
        /// The answer field, whatever the card offers, so that keys typed on go into it as text and a digit never chooses a row.
        case answerField
    }

    /// Where a question card puts the keyboard focus as it appears, which happens only while its window is key. With no view focused there, the card takes it. From the agent panel's own message field, the window's one, while it is empty and no input method composes in it, as right after a message was sent, the answer field takes it, so that Return answers and keys typed on, such as "1번으로 해줘", go in as text. With `panelHeldFocus`, the panel's card before this one was answered while it held the focus, and the window's SwiftUI view, its content view, which held the rows' focus, gives it to this card; a page or any other view does not. A field with text, any other text field or text view, such as the address field the user just clicked, a page, or any other view keeps it.
    static func focusTarget(from responder: NSResponder?, windowIsKey: Bool, panelHeldFocus: Bool = false) -> FocusTarget {
        guard windowIsKey else { return .none }
        if responder == nil || responder is NSWindow { return .card }
        if let field = responder as? AgentMentionTextView, field.string.isEmpty, !field.hasMarkedText() { return .answerField }
        // The window's own SwiftUI view, its content view, holds SwiftUI's focus; a page or another AppKit view in it is no such view.
        if panelHeldFocus, let view = responder as? NSView, view.window?.contentView === view { return .card }
        return .none
    }
}

/// A question card's answer field: plain text in an AppKit text view, so that Return reaches Arch only after an input method has seen it (`AgentAnswerTextView`), up to six lines high and scrolling after.
struct AgentAnswerField: NSViewRepresentable {
    @Binding var text: String
    /// The card whose answer the field holds, which tells its field from another card's.
    let cardID: UUID
    let placeholder: String
    /// A change puts the keyboard focus in the field.
    let focusRequest: Int
    /// Reports whether the field holds the keyboard focus.
    var onFocusChange: (Bool) -> Void = { _ in }
    var onSubmitNow: () -> Void = {}
    let onSubmit: () -> Void

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let view = AgentAnswerTextView()
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.font = .systemFont(ofSize: AgentPanelMetrics.bodySize)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.delegate = context.coordinator
        view.setAccessibilityPlaceholderValue(placeholder)
        view.setAccessibilityLabel(placeholder)
        scroll.documentView = view
        context.coordinator.view = view
        updateNSView(scroll, context: context)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = context.coordinator.view else { return }
        view.placeholder = placeholder
        view.cardID = cardID
        view.onFocusChange = { [weak coordinator = context.coordinator] in coordinator?.parent.onFocusChange($0) }
        view.onReturn = { [weak view, weak coordinator = context.coordinator] modifiers in
            switch AgentQuestionKeys.field(returnWith: modifiers) {
            case .pass: return false
            case .newline: view?.insertNewlineIgnoringFieldEditor(nil)
            case .send: coordinator?.parent.onSubmit()
            case .sendNow: coordinator?.parent.onSubmitNow()
            }
            return true
        }
        if view.string != text, !view.hasMarkedText() {
            view.string = text
            // The placeholder shows again when the text is cleared from outside.
            view.needsDisplay = true
        }
        if context.coordinator.focusRequest != focusRequest {
            context.coordinator.focusRequest = focusRequest
            DispatchQueue.main.async { [weak view] in
                guard let view, let window = view.window else { return }
                window.makeFirstResponder(view)
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView scroll: NSScrollView, context: Context) -> CGSize? {
        guard let view = context.coordinator.view, let container = view.textContainer, let layout = view.layoutManager else { return nil }
        let width = proposal.width ?? 200
        container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let line = layout.defaultLineHeight(for: view.font ?? .systemFont(ofSize: AgentPanelMetrics.bodySize))
        let used = layout.usedRect(for: container).height
        return CGSize(width: width, height: min(max(line, ceil(used)), line * 6))
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AgentAnswerField
        weak var view: AgentAnswerTextView?
        var focusRequest = 0

        init(parent: AgentAnswerField) {
            self.parent = parent
            focusRequest = parent.focusRequest
        }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            view.invalidateIntrinsicContentSize()
        }
    }
}

/// The answer field's text view: Return reaches the field's handler as the `insertNewline:` command, which the text system sends only after an input method has handled the key, so a Return that only ends a composition never sends, and a line break that an input method sends along with its committed text sends rather than staying in the field. The placeholder draws while the field is empty.
final class AgentAnswerTextView: NSTextView {
    var cardID: UUID?
    var onReturn: ((NSEvent.ModifierFlags) -> Bool)?
    var placeholder = "" { didSet { needsDisplay = true } }
    /// Reports when the view takes or gives up the keyboard focus.
    var onFocusChange: ((Bool) -> Void)?
    /// The field's own undo history, which goes away with the card, as the message field's does (`AgentMentionTextView`).
    private let fieldUndoManager = UndoManager()

    override var undoManager: UndoManager? { fieldUndoManager }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { DispatchQueue.main.async { [weak self] in self?.onFocusChange?(true) } }
        return took
    }

    override func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        if gave { DispatchQueue.main.async { [weak self] in self?.onFocusChange?(false) } }
        return gave
    }

    /// Whether an input method composed as the last key went down, so that the Return that commits its text only commits, as in the message field (`AgentMentionReturn`).
    private var composedAtKeyDown = false
    private var lastComposedKey: TimeInterval?

    override func keyDown(with event: NSEvent) {
        composedAtKeyDown = AgentMentionReturn.composed(event, hasMarkedText: hasMarkedText(), lastComposedKey: &lastComposedKey)
        super.keyDown(with: event)
    }

    override func doCommand(by selector: Selector) {
        if selector == #selector(NSResponder.insertNewline(_:)), !hasMarkedText() {
            let modifiers = NSApp.currentEvent?.modifierFlags ?? []
            if AgentMentionReturn.onlyCommits(composing: composedAtKeyDown, modifiers: modifiers) { return }
            if onReturn?(modifiers) == true { return }
        }
        super.doCommand(by: selector)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText() else { return }
        (placeholder as NSString).draw(at: .zero, withAttributes: [.font: font ?? .systemFont(ofSize: AgentPanelMetrics.bodySize), .foregroundColor: NSColor.placeholderTextColor])
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
    }
}

/// A card's text field: plain text without a bezel or the system's focus ring, with Arch's ring while it holds the focus, in Arch's field fill and edge at the regular field's corners (`ArchFieldSize.regular`). It keeps its own padding, since an answer can wrap to several lines.
private struct AgentCardField: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.system(size: AgentPanelMetrics.bodySize))
            .focusEffectDisabled()
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .archFieldChrome(size: .regular, isFocused: isFocused)
    }
}

/// A button that never takes keyboard focus. With `requiresPointer`, it accepts only its tracked pointer click, or tracked Return when explicitly given `.keyboardShortcut(.defaultAction)`, after checking the event's source (`AgentPointerCheck`).
struct AgentPointerButton: NSViewRepresentable {
    let title: String
    var keyEquivalent = ""
    let requiresPointer: Bool
    var look = Look.button
    /// Whether the pointer is over a row, which its list tells it. A button finds out by itself.
    var isHovered = false
    /// Explains a rejected approval attempt without changing which clicks are accepted.
    let onRejected: () -> Void
    /// What the press does, with the window of the pressed button.
    let action: (NSWindow?) -> Void

    enum Look: Equatable {
        case button
        /// Takes the accent color, as a default button does, without Return as its key equivalent.
        case prominent
        /// A lesser choice beside the main one: secondary text, with a fill and primary text once the pointer is over it.
        case quiet
        /// A row of a list, across the width SwiftUI offers: a button's fills, with a symbol and the title at the leading edge.
        case row(symbol: String)

        /// A row's symbol, or nil for a button.
        var symbol: String? {
            if case .row(let symbol) = self { return symbol }
            return nil
        }

        var isRow: Bool { symbol != nil }
    }

    init(title: String, keyEquivalent: String = "", requiresPointer: Bool, look: Look = .button, onRejected: @escaping () -> Void = {}, action: @escaping () -> Void) {
        self.init(title: title, keyEquivalent: keyEquivalent, requiresPointer: requiresPointer, look: look, onRejected: onRejected, inWindow: { _ in action() })
    }

    /// A button whose action receives the window it was pressed in.
    init(title: String, keyEquivalent: String = "", requiresPointer: Bool, look: Look = .button, isHovered: Bool = false, onRejected: @escaping () -> Void = {}, inWindow action: @escaping (NSWindow?) -> Void) {
        self.title = title
        self.keyEquivalent = keyEquivalent
        self.requiresPointer = requiresPointer
        self.look = look
        self.isHovered = isHovered
        self.onRejected = onRejected
        self.action = action
    }

    func makeNSView(context: Context) -> NSButton {
        let button = AgentPointerNSButton(title: title, target: context.coordinator, action: #selector(Coordinator.press(_:)))
        // Drawn as Arch's text button (`ArchButtonStyle`), also as a row, not a system push button: `AgentPointerNSButton` paints the fill.
        button.isBordered = false
        button.refusesFirstResponder = true
        button.setContentHuggingPriority(look.isRow ? .defaultLow : .required, for: .horizontal)
        // A borderless button would take any height SwiftUI offers; it keeps the text button's.
        button.setContentHuggingPriority(.required, for: .vertical)
        button.setContentCompressionResistancePriority(.required, for: .vertical)
        // A long title shortens in the middle rather than widening the card.
        button.lineBreakMode = .byTruncatingMiddle
        button.setContentCompressionResistancePriority(look.isRow ? .defaultLow : .required, for: .horizontal)
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        button.title = title
        button.isEnabled = context.environment.isEnabled
        button.keyEquivalent = context.environment.keyboardShortcut == .defaultAction ? "\r" : keyEquivalent
        button.keyEquivalentModifierMask = []
        // Return's button takes the prominent look, as a default button does. A card's buttons take the small button's 22 points, the height of the system's push button they replaced, so a card leaves the transcript its room; a large control size takes the regular button's 28.
        let drawn = button as? AgentPointerNSButton
        // A private window's palette (`archControlColors`) reaches the AppKit button as its own fills; unset roles keep the standard ones.
        let colors = context.environment.archControlColors
        let scheme = context.environment.colorScheme
        drawn?.setPalette(hover: colors.hover.map { _ in NSColor(colors.hoverFill(in: scheme)) }, on: colors.on.map { _ in
            // A private window's button keeps one fill under the pointer. A list has to show which row the pointer is on, so a row takes the row's fill there.
            NSColor(look.isRow ? colors.rowHoverFill(in: scheme) : colors.onFill(in: scheme))
        })
        if look.isRow { drawn?.isHovering = isHovered }
        drawn?.setLook(button.keyEquivalent == "\r" ? .prominent : look, isSmall: context.environment.controlSize != .large && context.environment.controlSize != .extraLarge)
        context.coordinator.parent = self
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    /// The button's target, which runs the action only for a press that the button accepts.
    @MainActor final class Coordinator: NSObject {
        var parent: AgentPointerButton

        init(parent: AgentPointerButton) {
            self.parent = parent
        }

        @objc func press(_ sender: Any?) {
            let button = sender as? AgentPointerNSButton
            if parent.requiresPointer, button?.isPressedByPointer != true, button?.isPressedByDefaultAction != true {
                parent.onRejected()
                return
            }
            parent.action((sender as? NSView)?.window)
        }
    }
}

/// Tracks input only during AppKit's mouse or key-equivalent dispatch. An accessibility press or `performClick` outside that dispatch cannot reuse the app's last event. It draws as Arch's secondary or prominent text button (`ArchButtonStyle`) at the regular or small size: the hover fill at rest, the on fill under the pointer, and more while pressed, or the accent fill with white text. A row has the same fills at a compact row's height, with a symbol before its title.
final class AgentPointerNSButton: NSButton {
    private var trackedMouseDown: NSEvent?
    private var trackedKeyEquivalent: NSEvent?
    private var look = AgentPointerButton.Look.button
    private var isSmall = false
    var isHovering = false { didSet { if isHovering != oldValue { updateFill() } } }
    /// Whether a mouse-down is being tracked. The cell highlights itself during tracking without calling the control's `isHighlighted` setter, so the button sets this around `super.mouseDown`, whose tracking loop runs until the mouse-up.
    private var isTrackingPress = false { didSet { updateFill() } }
    private var hoverArea: NSTrackingArea?
    /// A row's symbol. It lies inside the button, so that it shrinks and dims with it.
    private var symbolView: NSImageView?
    /// A row's symbol stands in a column this wide, this far inside the fill, and the title starts this far after it.
    private static let symbolInset: CGFloat = 10, symbolWidth: CGFloat = 16, symbolGap: CGFloat = 7
    private var paletteHover: NSColor?
    private var paletteOn: NSColor?
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Whether the layer shows the press scale, so that it animates only when the pressed state changes.
    private var isShownPressed = false

    override var acceptsFirstResponder: Bool { false }

    /// Repaints when the accent or other system colors change, and when Increase Contrast turns on or off: the layer holds resolved colors.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        guard window != nil else { return }
        let repaint: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.updateFill() } }
        observers = [
            (NotificationCenter.default, NotificationCenter.default.addObserver(forName: NSColor.systemColorsDidChangeNotification, object: nil, queue: .main, using: repaint)),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main, using: repaint)),
        ]
        updateFill()
    }

    /// The palette's hover and on fills, or nil for the standard roles.
    func setPalette(hover: NSColor?, on: NSColor?) {
        guard paletteHover != hover || paletteOn != on else { return }
        paletteHover = hover
        paletteOn = on
        updateFill()
    }

    /// Sets the role and size the button draws in.
    func setLook(_ look: AgentPointerButton.Look, isSmall: Bool) {
        guard self.look != look || self.isSmall != isSmall || layer == nil else { return updateFill() }
        self.look = look
        self.isSmall = isSmall
        wantsLayer = true
        layer?.cornerCurve = .continuous
        // Round ends, as Arch's other buttons; a row keeps a row's corners.
        layer?.cornerRadius = look.isRow ? 8 : (isSmall ? 22 : 28) / 2
        showSymbol(look.symbol)
        invalidateIntrinsicContentSize()
        updateFill()
    }

    /// Shows `name` at the leading edge in the secondary color, or no symbol.
    private func showSymbol(_ name: String?) {
        guard let name else {
            symbolView?.removeFromSuperview()
            symbolView = nil
            return
        }
        let view = symbolView ?? NSImageView()
        view.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        guard symbolView == nil else { return }
        view.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: AgentPanelMetrics.supportingSize, weight: .medium)
        view.contentTintColor = ArchColor.nsSecondaryLabel
        view.imageScaling = .scaleNone
        view.setAccessibilityElement(false)
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.symbolInset),
            view.widthAnchor.constraint(equalToConstant: Self.symbolWidth),
            view.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        symbolView = view
    }

    /// The symbol takes no clicks of its own: the whole row is the button.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// The title with the text button's inset and height: 12 points each side and 28 high, or 8 and 22 when small. A row has a compact row's height.
    override var intrinsicContentSize: NSSize {
        if look.isRow { return NSSize(width: ceil(super.intrinsicContentSize.width), height: ArchRowSize.compact.height) }
        // The text's own width: the cell's size adds 2 points on each side, which would set these buttons wider than Arch's others.
        return NSSize(width: ceil(attributedTitle.size().width) + (isSmall ? 16 : 24), height: isSmall ? 22 : 28)
    }

    override var isHighlighted: Bool { didSet { updateFill() } }
    override var isEnabled: Bool { didSet { updateFill() } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { if !look.isRow { isHovering = true } }
    override func mouseExited(with event: NSEvent) { if !look.isRow { isHovering = false } }

    private func updateFill() {
        let appearance = effectiveAppearance
        let isPressed = (isHighlighted || isTrackingPress) && isEnabled
        var fill = NSColor.clear
        appearance.performAsCurrentDrawingAppearance {
            if look == .prominent, isEnabled {
                fill = isPressed ? ArchColor.nsAccentPressed : ArchColor.nsAccent
            } else if look == .quiet {
                fill = isPressed ? ArchControlColors.nsOnFill(for: appearance) : isHovering && isEnabled ? ArchControlColors.nsHoverFill(for: appearance) : .clear
            } else if isPressed {
                // The pressed role (`pressedFill`): the primary color at 16%.
                fill = ArchControlColors.nsPressedFill(for: appearance)
            } else if isHovering && isEnabled {
                fill = paletteOn ?? ArchControlColors.nsOnFill(for: appearance)
            } else {
                fill = paletteHover ?? ArchControlColors.nsHoverFill(for: appearance)
            }
            layer?.backgroundColor = fill.cgColor
            // Increase Contrast draws the edge Arch's buttons draw (`ArchControlColors.edge`): the primary color at 50%.
            let edge = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            layer?.borderWidth = edge ? 1 : 0
            layer?.borderColor = edge ? ArchControlColors.nsEdge(for: appearance).cgColor : nil
        }
        // A default button with nothing to send is gray, as Send is, and AppKit dims its title: the accent at 40% would leave that title pale blue on pale blue.
        alphaValue = isEnabled || look == .prominent ? 1 : 0.4
        if isPressed != isShownPressed {
            isShownPressed = isPressed
            animatePress(isPressed)
        }
        let font = look.isRow ? NSFont.preferredFont(forTextStyle: .callout) : NSFont.systemFont(ofSize: isSmall ? 12 : 13, weight: .medium)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = look.isRow ? .natural : .center
        if look.isRow {
            paragraph.firstLineHeadIndent = Self.symbolInset + Self.symbolWidth + Self.symbolGap
            paragraph.tailIndent = -Self.symbolInset
        }
        paragraph.lineBreakMode = lineBreakMode
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: font, .foregroundColor: look == .prominent && isEnabled ? ArchColor.nsOnAccent : look == .quiet && !isHovering ? ArchColor.nsSecondaryLabel : ArchColor.nsLabel, .paragraphStyle: paragraph,
        ])
    }

    /// Arch's press scale (`archPressScale`), a control's or a row's: the layer shrinks around its center while pressed, quickly, and springs back on release. With Reduce Motion it keeps its size. A view's layer scales from its origin, so the transform moves the center there and back.
    private func animatePress(_ isPressed: Bool) {
        guard let layer else { return }
        let scale = isPressed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? (look.isRow ? ArchPressScale.row : .control).pressed : 1
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        transform = CATransform3DTranslate(transform, -center.x, -center.y, 0)
        let animation: CABasicAnimation
        if isPressed {
            animation = CABasicAnimation(keyPath: "transform")
            animation.duration = 0.12
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        } else {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.stiffness = 600
            spring.damping = 34
            spring.duration = spring.settlingDuration
            animation = spring
        }
        animation.fromValue = NSValue(caTransform3D: layer.presentation()?.transform ?? layer.transform)
        animation.toValue = NSValue(caTransform3D: transform)
        layer.transform = transform
        layer.add(animation, forKey: "archPressScale")
    }

    override func mouseDown(with event: NSEvent) {
        trackedMouseDown = event
        isTrackingPress = true
        defer {
            trackedMouseDown = nil
            isTrackingPress = false
        }
        super.mouseDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        trackedKeyEquivalent = event
        defer { trackedKeyEquivalent = nil }
        return super.performKeyEquivalent(with: event)
    }

    var isPressedByDefaultAction: Bool {
        isEnabled && keyEquivalent == "\r" && AgentPointerCheck.isReturnKey(trackedKeyEquivalent, in: self)
    }

    /// Whether the action comes from a pointer click on this button that no other program posted: the mouse-down being tracked, in the button's window and within its bounds, and the mouse-up that ends it.
    var isPressedByPointer: Bool {
        AgentPointerCheck.isPointerClick(down: trackedMouseDown, up: NSApp.currentEvent, in: self)
    }
}

/// Whether a click is a person's pointer click, and not one another program posted (docs/agents.md, Approval interface). A click a program posts with Quartz events names that program as its source (`CGEventField.eventSourceUnixProcessID`). Arch reads that process by its running code, never by the path it was started with, which the starter chooses: it takes a click whose source is none, Arch, or a process of another user, such as the window server, and from a process of this user only when Security finds its code valid, signed by Apple, and one of the system's own programs that move the pointer for a person (`systemPointerPrograms`). It refuses every other program of this user, `osascript`, System Events, and Script Editor among them, and a source it cannot read, as one that exited after it posted.
enum AgentPointerCheck {
    /// The signing identifiers of the system's programs that post a person's clicks: Universal Control, VoiceOver, Dwell Control, the accessibility interface server, and Screen Sharing's agent.
    static let systemPointerPrograms: Set<String> = ["com.apple.universalcontrol", "com.apple.VoiceOver", "com.apple.DwellControl", "com.apple.AccessibilityUIServer", "com.apple.screensharing.agent"]

    /// What Arch reads of the process an event names as its source.
    struct Source: Equatable, Sendable {
        var userID: uid_t
        /// The signing identifier of its running code when Security finds the code valid and signed by Apple (`anchor apple`), else nil.
        var appleIdentifier: String?
    }

    /// Whether `down` is a left mouse-down in the button's window and within its bounds, and neither it nor the mouse-up that ends it came from another program.
    static func isPointerClick(down: NSEvent?, up: NSEvent?, in button: NSView) -> Bool {
        guard let down, down.type == .leftMouseDown, let window = button.window, down.window === window,
              button.bounds.contains(button.convert(down.locationInWindow, from: nil)) else { return false }
        for event in [down, up].compactMap({ $0 }) where event.type == .leftMouseDown || event.type == .leftMouseUp {
            guard let source = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) else { continue }
            if isPostedByAnotherProgram(source: pid_t(truncatingIfNeeded: source)) { return false }
        }
        return true
    }

    /// Return can approve only in the button's window, with the same source rules as a pointer click.
    static func isReturnKey(_ event: NSEvent?, in button: NSView) -> Bool {
        guard let event, event.type == .keyDown, event.keyCode == 36, event.charactersIgnoringModifiers == "\r",
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
              let window = button.window, event.window === window else { return false }
        guard let source = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) else { return true }
        return !isPostedByAnotherProgram(source: pid_t(truncatingIfNeeded: source))
    }

    /// Whether an input event's source is a program whose posted input Arch refuses.
    static func isPostedByAnotherProgram(source: pid_t) -> Bool {
        guard source > 0, source != getpid() else { return false }
        guard let process = readSource(source) else { return true }
        guard process.userID == getuid() else { return false }
        return !(process.appleIdentifier.map(systemPointerPrograms.contains) ?? false)
    }

    /// The process's owner from `sysctl` (`KERN_PROC_PID`), and for a process of this user, its running code from Security; nil when the process is gone.
    static func readSource(_ processID: pid_t) -> Source? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var name: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, processID]
        guard sysctl(&name, u_int(name.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == processID else { return nil }
        let userID = info.kp_eproc.e_ucred.cr_uid
        guard userID == getuid() else { return Source(userID: userID, appleIdentifier: nil) }
        var code: SecCode?
        var requirement: SecRequirement?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: processID] as CFDictionary, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &information) == errSecSuccess else { return Source(userID: userID, appleIdentifier: nil) }
        return Source(userID: userID, appleIdentifier: (information as? [String: Any])?[kSecCodeInfoIdentifier as String] as? String)
    }
}
