// answer_dialog and answer_sign_in (docs/agents.md, Tools; rule P9): the agent answers a page question that waits in its agent tab, or in a user's tab an in-app session may act in while it acts there, as the session's mode allows. Read Only refuses the answer; Ask Before Acting asks the user once on a card in the panel, then Arch gives the answer, and Deny cancels the question; Act in Agent Tabs and Always Allow give it without asking.
import AgentControl
import Foundation

extension AgentToolHost {
    /// answer_dialog: answers a confirm, prompt, or leave-page question, a passkey step, or a federated sign-in step, or cancels an HTTP sign-in.
    func answerDialog(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let handle = arguments["tab"]?.stringValue ?? ""
        guard let tabID = state.handles.tabs.id(for: handle), let tab = host.tabs(withIDs: [tabID]).first, actsAsInItsOwnTab(tab, client, state: state) else {
            return Self.error("tabNotFound", "This client has no agent tab \(handle), and no tab it may act in by that handle.")
        }
        let mode = AgentPolicy.decide(.dialog, client: client.kind, mode: client.level)
        if case .refuse(_, let sentence) = mode { return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: sentence)) }
        let accepts: Bool
        switch arguments["accept"] {
        case .bool(let value)?: accepts = value
        default: return Self.error("invalidArguments", "answer_dialog needs accept, true or false.")
        }
        guard let dialog = host.waitingDialog(in: tabID) else { return Self.error("noDialog", "No dialog, passkey request, or sign-in waits for your answer in \(handle).") }
        var choice: Int?
        if let number = arguments["choice"].flatMap(Self.integer) {
            guard dialog.choices.indices.contains(number - 1) else {
                return Self.error("invalidArguments", dialog.choices.isEmpty ? "This step offers no choices." : "choice must be from 1 to \(dialog.choices.count).")
            }
            choice = number - 1
        }
        if accepts {
            if dialog.kind == .signInForAgent { return Self.error("invalidArguments", "Answer an HTTP sign-in with answer_sign_in; answer_dialog with accept false cancels it.") }
            guard dialog.canAccept else { return Self.error("cannotAccept", Self.cannotAcceptSentence(dialog.kind)) }
            if choice == nil, dialog.choices.count > 1 { return Self.error("invalidArguments", "Name the account or choice to use with choice, from 1 to \(dialog.choices.count).") }
        }
        let text = dialog.kind == .prompt && accepts ? arguments["text"]?.stringValue : nil
        let answer = AgentDialogAnswer(accepts: accepts, text: text, choice: accepts ? choice : nil)
        let phrase = Self.answerPhrase(dialog, answer)
        var decision: AgentActivityEntry.Decision?
        switch mode {
        case .allow: break
        case .ask(let ask):
            let card = dialogCard(rules: ask.rules, action: "In \(handle), \(phrase)", shown: AgentCardText.dialogAnswer(dialog, answer, handle: handle), exactText: Self.cardText(dialog, answer),
                                  tabID: tabID, handle: handle, client: client, state: state)
            box.approvalID = card.id
            let reply = await request(card, for: client)
            if reply == .withdrawn, host.waitingDialog(in: tabID) == nil { return Self.questionEnded(handle) }
            if let ended = answerOutcome(reply, card: card, handle: handle, client: client) {
                // Deny answers the question with Cancel, as the card says; a card that ends otherwise leaves it waiting.
                if reply == .deny || reply == .denyAndStop { _ = host.answerDialog(in: tabID, .cancel) }
                return ended
            }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            decision = approvalDecision(card)
        default:
            return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: AgentPolicy.readOnlySentence))
        }
        guard host.answerDialog(in: tabID, answer) else { return Self.error("noDialog", "The question in \(handle) ended before Arch could answer it.") }
        // The phrase names the step as a card does ("answer the prompt dialog with …"); the result reports it done.
        var sentence = "Done: \(phrase) in \(handle)."
        if dialog.kind == .passkey, accepts, choice != nil || dialog.choices.count == 1 {
            sentence += " If the chosen authenticator needs user verification, such as Touch ID, the Mac's password, or a security key's touch, the authenticator asks the person at the Mac for it; call wait_for with load to see the page sign in."
        }
        return Outcome(result: AgentToolResult(status: .ok, text: sentence, structured: ["tab": .string(handle), "dialog": .string(dialog.kind.rawValue), "accepted": .bool(accepts)]),
                       step: "Answer a page question in \(handle)", shownStep: localized("Answered a question on \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D}"), decision: decision)
    }

    /// answer_sign_in: answers the HTTP sign-in that waits in the agent tab, or in a user's tab an in-app session may act in, as the session's mode allows; in Ask Before Acting after a card that names the user name, never the password.
    func answerSignIn(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let handle = arguments["tab"]?.stringValue ?? ""
        guard let tabID = state.handles.tabs.id(for: handle), let tab = host.tabs(withIDs: [tabID]).first, actsAsInItsOwnTab(tab, client, state: state) else {
            return Self.error("tabNotFound", "This client has no agent tab \(handle), and no tab it may act in by that handle.")
        }
        let decision = AgentPolicy.decide(.dialog, client: client.kind, mode: client.level)
        if case .refuse(_, let sentence) = decision { return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: sentence)) }
        guard let user = arguments["user"]?.stringValue, let password = arguments["password"]?.stringValue else { return Self.error("invalidArguments", "answer_sign_in needs user and password.") }
        guard let dialog = host.waitingDialog(in: tabID), dialog.kind == .signInForAgent else { return Self.error("noSignIn", "No sign-in waits in \(handle).") }
        var cardDecision: AgentActivityEntry.Decision?
        if case .ask(let ask) = decision {
            let site = tab.url?.host?.lowercased()
            let card = dialogCard(rules: ask.rules, action: "Sign in as \u{201C}\(Self.quoted(Self.oneLine(user)))\u{201D}\(site.map { " to \($0)" } ?? "") in \(handle)",
                                  shown: AgentCardText.signIn(user: user, site: site, handle: handle), exactText: Self.oneLine(user), tabID: tabID, handle: handle, client: client, state: state)
            box.approvalID = card.id
            let reply = await request(card, for: client)
            if reply == .withdrawn, host.waitingDialog(in: tabID) == nil { return Self.questionEnded(handle) }
            if let ended = answerOutcome(reply, card: card, handle: handle, client: client) {
                if reply == .deny || reply == .denyAndStop { _ = host.answerDialog(in: tabID, .cancel) }
                return ended
            }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            cardDecision = approvalDecision(card)
        }
        guard host.answerSignIn(in: tabID, user: user, password: password) else { return Self.error("noSignIn", "No sign-in waits in \(handle).") }
        return Outcome(result: AgentToolResult(status: .ok, text: "Answered the sign-in in \(handle).", structured: ["tab": .string(handle)]), step: "Sign in in \(handle)",
                       shownStep: localized("Answered the sign-in in \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D}"), decision: cardDecision)
    }

    /// P9's card in Ask Before Acting: the answer the agent gives, once; Deny cancels the question.
    private func dialogCard(rules: [AgentRule], action: String, shown: String, exactText: String?, tabID: UUID, handle: String, client: AgentToolClient, state: AgentGrantState) -> AgentApproval {
        let site = host.tabs(withIDs: [tabID]).first?.url?.host?.lowercased()
        var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: rules, isSensitive: false,
                                 offers: [.allowOnce, .deny, .denyAndStop], action: action, tabID: tabID, tabHandle: handle, site: site, exactText: exactText,
                                 connectionID: connectionID, document: state.activity(of: tabID).pages, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.displayAction = shown
        let kind = client.kind
        card.modeDecides = { AgentModeVerdict(AgentPolicy.decide(.dialog, client: kind, mode: $0)) }
        return card
    }

    /// The page question ended another way while its card waited: the user answered the page's card, the page went away, or the page closed the question. Its card goes at once (`withdrawDialogCards(in:of:)`).
    private static func questionEnded(_ handle: String) -> Outcome {
        Outcome(result: AgentToolResult(status: .stale, code: "noDialog", text: "The question in \(handle) ended before the user answered the card: the user answered it on the page, or the page closed it or went away. Take a new snapshot.",
                                        structured: ["tab": .string(handle)]))
    }

    /// Withdraws the owner's P9 cards about the tab's page question, which ended without the agent's answer (`AgentTabReport.dialogEnded`).
    func withdrawDialogCards(in tabID: UUID, of ownerID: UUID) {
        for card in approvals.pending where card.ownerID == ownerID && card.tabID == tabID && card.rules == [.p9] { approvals.withdraw(card.id) }
    }

    /// What the answer does, as a step's sentence: "answers the confirm dialog with OK".
    static func answerPhrase(_ dialog: AgentWaitingDialog, _ answer: AgentDialogAnswer) -> String {
        let choice = (answer.choice ?? (dialog.choices.count == 1 ? 0 : nil)).flatMap { dialog.choices.indices.contains($0) ? "\u{201C}\(quoted(oneLine(dialog.choices[$0])))\u{201D}" : nil }
        switch dialog.kind {
        case .confirm: return "answer the confirm dialog with \(answer.accepts ? "OK" : "Cancel")"
        case .prompt:
            guard answer.accepts else { return "answer the prompt dialog with Cancel" }
            return answer.text.map { "answer the prompt dialog with \u{201C}\(quoted(oneLine($0)))\u{201D}" } ?? "answer the prompt dialog with its default text"
        case .leavePage: return answer.accepts ? "leave the page" : "stay on the page"
        case .passkey: return answer.accepts ? (choice.map { "use \($0) for the passkey request" } ?? "continue the passkey request in Chromium") : "cancel the passkey request"
        case .federatedSignIn: return answer.accepts ? (choice.map { "sign in with \($0)" } ?? "open the provider's sign-in page") : "cancel the sign-in request"
        case .signIn, .signInForAgent: return "cancel the sign-in"
        }
    }

    /// The card's exact text: what the agent types or chooses, or the dialog's own text for a confirm.
    private static func cardText(_ dialog: AgentWaitingDialog, _ answer: AgentDialogAnswer) -> String? {
        let text: String?
        switch dialog.kind {
        case .confirm: text = dialog.message
        case .prompt: text = answer.accepts ? (answer.text ?? dialog.defaultText) : dialog.message
        default: text = nil
        }
        return text.map { String(oneLine($0).prefix(1_000)) }
    }

    /// Why accepting does not fit the step.
    private static func cannotAcceptSentence(_ kind: AgentDialogKind) -> String {
        switch kind {
        case .passkey: return "This passkey step waits for a security key, a phone or tablet, or a PIN, which only that key or device answers. answer_dialog with accept false cancels the request, after which the site can offer its other ways to sign in."
        case .federatedSignIn: return "This sign-in step offers nothing to choose. answer_dialog with accept false cancels the request."
        default: return "This question can only be cancelled: call answer_dialog with accept false."
        }
    }
}
