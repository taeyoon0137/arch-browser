// These tools wait for the user (docs/agents.md, Tools; Approval interface).
// `request_tab`, `ask_user`, `request_approval` (P15), and `hand_to_user` show cards: an in-app session's in the agent panel, an outside call's on the tab or window it concerns (`AgentOutsideCard`).
// An outside client's first `rename_tab` of a shared tab asks on a P19 card. Agent-page downloads (P6), file choosers (P7), and external links (P11) also ask on cards.
// Cards mark the agent's words as its own and warn first when those words name a secret. The user's answers reach the agent unchanged.
import AgentControl
import AppKit
import ARCHEngine
import Foundation

extension AgentToolHost {
    func requestTab(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let acting = arguments["access"]?.stringValue == "act"
        if acting, let level = client.pluginLevel, level != .actInAllTabs {
            return Self.error("notGranted", "This plugin's grant does not allow acting in user tabs.")
        }
        // In Always Allow the client already reads and acts in every user tab its grant reaches, so no card asks the user to share one.
        if client.pluginLevel == nil, client.level == .alwaysAllow {
            return Outcome(result: Self.alwaysAllowTabRequest)
        }
        let reason = arguments["reason"]?.stringValue ?? ""
        // An in-app session picks from the tabs its tab range reaches, of its Persona or of every Persona.
        let candidates = client.session != nil ? sessionUserTabs(client) : userTabs(for: client)
        let choices = candidates.filter { $0.canShareWithAgent }
        var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .requestTab(choices, acting: acting),
                                 isSensitive: false, offers: [.deny], action: acting ? "Share one of your tabs for the agent to read and act in" : "Share one of your tabs for the agent to read",
                                 agentSays: reason, connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        // As above: Always Allow asks no tab request, so one that waits when the mode is raised there answers as Always Allow does.
        if client.pluginLevel == nil { card.modeDecides = { $0 == .alwaysAllow ? .skips : .asks } }
        box.approvalID = card.id
        let answer = await request(card, for: client)
        if answer == .notAsked { return Outcome(result: Self.alwaysAllowTabRequest) }
        guard case .tab(let tabID) = answer else {
            return userEnded(answer, ask: "share a tab", decision: answer == .timedOut ? .timedOut : .denied)
        }
        guard let choice = choices.first(where: { $0.id == tabID }),
              let tab = (client.session != nil ? sessionUserTabs(client) : userTabs(for: client)).first(where: { $0.showsSameDocument(as: choice) && $0.canShareWithAgent }) else {
            return Outcome(result: AgentToolResult(status: .stale, code: "stale", text: "The reviewed tab changed. No tab was shared."), decision: .refused)
        }
        let handle = state.handles.tabs.handle(for: tab.id)
        if !state.handles.sharedTabIDs.contains(tab.id) { state.handles.sharedTabIDs.append(tab.id) }
        if acting { state.handles.actingSharedTabIDs.insert(tab.id) } else { state.handles.actingSharedTabIDs.remove(tab.id) }
        let title = Self.pageName(tab.title, url: tab.url)
        let text = "The user shared \(handle): \(title) on \(tab.url?.host ?? "a page"), for \(acting ? "reading and acting; the session's mode decides whether each action asks the user (P12)" : "reading only; to act in it, call request_tab again with access act")."
        let structured: [String: AgentJSON] = ["tab": .string(handle), "access": .string(acting ? "act" : "read"),
                                                "title": .string(title), "host": tab.url?.host.map(AgentJSON.string) ?? .null]
        // An outside client's Share counted only after Touch ID or the login password, unless its grant is in Always Allow (`AgentApprovals.asksForAuthentication(_:for:)`).
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)), site: tab.url.flatMap(AgentActivityEntry.site(of:)),
                       step: "You shared \(handle) for \(acting ? "reading and acting" : "reading")",
                       // The panel names the tab by its title; handles are for tools only.
                       shownStep: acting ? localized("You shared \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D} for reading and acting") : localized("You shared \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D} for reading"),
                       decision: approvals.asksForAuthentication(card, for: answer) ? .approvedWithTouchID : .approved)
    }

    /// `request_tab`'s answer in Always Allow, without a card.
    static let alwaysAllowTabRequest = AgentToolResult(status: .ok, text: "In Always Allow you read and act in every user tab you reach without the user sharing it. Call list_tabs with scope all for their handles.",
                                                       structured: ["access": "all"])

    func askUser(_ arguments: [String: AgentJSON], _ client: AgentToolClient, box: AgentCallBox? = nil) async -> Outcome {
        let question = arguments["question"]?.stringValue ?? ""
        let choices = Self.strings(arguments["choices"]) ?? []
        let card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .question(choices), isSensitive: false,
                                 offers: [.cancel("")], action: "The agent asks you a question", agentSays: question, connectionID: connectionID, createdAt: now(),
                                 deadline: now().addingTimeInterval(approvalWindow))
        box?.approvalID = card.id
        let answer = await request(card, for: client)
        guard case .answer(let text) = answer else { return userEnded(answer, ask: "answer", decision: answer == .timedOut ? .timedOut : .denied) }
        return Outcome(result: AgentToolResult(status: .ok, text: "The user answered: \(text)", structured: ["answer": .string(text)]), step: "You answered the agent's question", shownStep: localized("You answered the agent\u{2019}s question"), decision: .approved)
    }

    func requestApproval(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let summary = arguments["summary"]?.stringValue ?? ""
        let kind = arguments["kind"]?.stringValue ?? "other"
        switch AgentPolicy.decide(.approvalRequest, client: client.kind, mode: client.level) {
        case .allow:
            if let handle = arguments["tab"]?.stringValue, case .outcome(let failure) = readableTab(handle, client, state: state) { return failure }
            return Outcome(result: AgentToolResult(status: .ok, text: "The selected mode approved: \(summary)", structured: ["decision": "approved"]),
                           step: "The selected mode approved: \(summary)", shownStep: localized("The selected mode approved: \(summary)"), decision: .auto)
        case .refuse(_, let sentence):
            return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: sentence, structured: ["rule": .string(AgentPolicy.readOnlyCode)]))
        case .ask(let ask):
            var tab: AgentTabInfo?
            var handle: String?
            if let given = arguments["tab"]?.stringValue {
                switch readableTab(given, client, state: state) {
                case .value(let resolved): (tab, handle) = (resolved.0, resolved.1)
                case .outcome(let failure): return failure
                }
            }
            let what = Self.approvalKinds[kind] ?? "take a step"
            let sentence = "Approve the agent's request to \(what)" + (tab.flatMap { $0.url?.host }.map { " on \($0)" } ?? "")
            var card: AgentApproval
            if let tab, let handle {
                card = await stepCard(sentence, ask: ask, tab: tab, handle: handle, client: client, state: state, element: nil, exactText: nil, typing: false, agentSays: summary, kind: .requested(kind),
                                      shown: AgentCardText.requested(kind, host: AgentCardText.place(of: tab)))
            } else {
                card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .requested(kind), rules: ask.rules,
                                     isSensitive: true, offers: AgentApproval.offers(for: ask), action: sentence, tabID: tab?.id, tabHandle: handle, agentSays: summary,
                                     connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
                card.displayAction = AgentCardText.requested(kind, host: tab.flatMap(AgentCardText.place(of:)))
            }
            let kind = client.kind
            card.modeDecides = { AgentModeVerdict(AgentPolicy.decide(.approvalRequest, client: kind, mode: $0)) }
            box.approvalID = card.id
            let answer = await request(card, for: client)
            let decision = approvalDecision(card)
            switch answer {
            case .allowOnce:
                let automatic = approvals.wasAutomaticallyApproved(card.id)
                // A session's or grant's own mode answered the card, as after the user raised it while the card waited, or in Always Allow.
                if automatic, client.pluginLevel == nil {
                    return Outcome(result: AgentToolResult(status: .ok, text: "The selected mode approved: \(summary)", structured: ["decision": "approved"]),
                                   step: "The selected mode approved: \(summary)", shownStep: localized("The selected mode approved: \(summary)"), decision: decision)
                }
                let text = automatic ? "The plugin grant approved: \(summary)" : "The user approved: \(summary)"
                return Outcome(result: AgentToolResult(status: .ok, text: text, structured: ["decision": "approved"]),
                               step: automatic ? NSLocalizedString("Approved by the plugin grant", bundle: host.grantLocalizationBundle, comment: "") : "You approved: \(summary)",
                               shownStep: automatic ? nil : localized("You approved: \(summary)"), decision: decision)
            case .reply(let text):
                return Outcome(result: AgentToolResult(status: .ok, text: "The user did not approve the step as asked and wrote instead: \(text)", structured: ["decision": "instruction", "reply": .string(text)]),
                               step: "You replied to the agent's request", shownStep: localized("You replied to the agent\u{2019}s request"), decision: .denied)
            default:
                var outcome = answerOutcome(answer, card: card, handle: handle ?? "", client: client)
                    ?? Outcome(result: AgentToolResult(status: .denied, text: "The user denied the step."))
                if var structured = outcome.result.structured?.objectValue {
                    structured["decision"] = answer == .timedOut ? "timedOut" : "denied"
                    outcome.result.structured = .object(structured)
                }
                outcome.step = "Not approved: \(summary)"
                outcome.shownStep = localized("The agent asked you to approve: \(summary)")
                return outcome
            }
        default:
            return Self.error("notAvailable", "Arch cannot ask for this approval.")
        }
    }

    func handToUser(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let given = arguments["tab"]?.stringValue ?? ""
        let tab: AgentTabInfo, handle: String
        switch readableTab(given, client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        let conditions: [AgentWatchCondition]
        switch Self.handOffConditions(arguments) {
        case .value(let given): conditions = given
        case .outcome(let failure): return failure
        }
        let reason = arguments["reason"]?.stringValue ?? "other"
        let message = arguments["message"]?.stringValue ?? ""
        let needs = ["sign_in": "sign in", "verification": "enter a verification code", "payment": "enter payment details"][reason] ?? "take a step"
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
        // The user acts in the page, which may load other documents meanwhile, so the card ends only when the tab closes or leaves the client.
        var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .handToUser(reason), isSensitive: false,
                                 offers: [.done(""), .cancel("")], action: "The agent hands you \(handle)\(site.map { " on \($0)" } ?? "") to \(needs)", tabID: tab.id, tabHandle: handle, site: site,
                                 agentSays: message, connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.displayAction = AgentCardText.handedTab(handle, site: AgentCardText.site(of: tab.url), reason: reason)
        box.approvalID = card.id
        guard !client.deniesApprovals else { return userEnded(.ended(Self.deniedApprovalsReason), ask: "finish the step", decision: .denied) }
        // The user acts in the tab once the agent's trusted action there ends, and the target check of one that ended `stale` cancels none of the user's input.
        while state.inputTabs.contains(tab.id) {
            try? await Task.sleep(for: .milliseconds(50))
            if Task.isCancelled { return Self.ended }
        }
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        releaseInputCheck(in: tab.id)
        // An agent tab shows where Settings says, a small window of its own or the agent panel, and goes back to its folder however the step ends, a stopped turn among them. A tab of the user's, or an agent tab when Settings says Main Window, shows in the main window, which goes back to the tab and space it showed once the step ends with Done, Cancel, or a done_when condition, unless the user moved elsewhere meanwhile.
        // An outside call, which no conversation in the panel holds, never uses the agent panel: Agent Panel counts as Small Window, the default. The window that shows the tab comes forward as the key window with the keyboard focus in the page, and the card shows on that page (`AgentOutsideCard`).
        let place = Self.handOffPlace(handOffPlace, isOutsideCall: client.inAppSession == nil)
        let putBack = host.handAgentTab(tab.id, to: place)
        let restore = putBack == nil ? host.showTabRestorably(tab.id) : nil
        if client.inAppSession == nil { host.focusHandedTab(tab.id) }
        defer { putBack?() }
        // The card also ends as Done once the page meets one of the agent's done_when conditions, read as watch_tab reads it.
        let reached = AgentHandOffReach()
        let check = checkHandOff(card.id, tab: tab.id, handle: handle, conditions: conditions, reached: reached, client: client, state: state)
        // A sign-in or verification step that names no condition ends as Done once the user has signed in (`AgentHandOffSignIn.swift`).
        let signIn = Self.checksSignIn(reason: reason, conditions: conditions) ? checkSignIn(card.id, tab: tab.id, handle: handle, reached: reached, client: client, state: state) : nil
        let answer = await request(card, for: client)
        check?.cancel()
        signIn?.cancel()
        switch answer {
        case .done, .cancel: restore?()
        default: break
        }
        switch answer {
        case .done(let text) where reached.what != nil:
            let what = reached.what ?? ""
            let why = conditions.isEmpty ? "so Arch took the sign-in as finished and ended the step without waiting for the user's Done" : "as done_when named, so Arch ended it without waiting for the user's Done"
            return Outcome(result: AgentToolResult(status: .ok, text: "The step in \(handle) is done: \(what), \(why).",
                                                   structured: ["tab": .string(handle), "done": true, "message": .string(text), "reached": .string(what)]),
                           site: site, step: "The step in \(handle) finished: \(what)", shownStep: localized("The step in \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D} finished when the page reached the expected state"), decision: .approved)
        case .done(let text):
            return Outcome(result: AgentToolResult(status: .ok, text: "The user finished in \(handle)" + (text.isEmpty ? "." : " and wrote: \(text)"), structured: ["tab": .string(handle), "done": true, "message": .string(text)]),
                           site: site, step: "You finished the step in \(handle)", shownStep: localized("You finished the step in \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D}"), decision: .approved)
        case .cancel(let text):
            return Outcome(result: AgentToolResult(status: .denied, text: "The user cancelled the step in \(handle)" + (text.isEmpty ? "." : " and wrote: \(text)"), structured: ["tab": .string(handle), "done": false, "message": .string(text)]),
                           site: site, step: "You cancelled the step in \(handle)", shownStep: localized("You cancelled the step in \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D}"), decision: .denied)
        default:
            var outcome = userEnded(answer, ask: "finish the step", decision: answer == .timedOut ? .timedOut : .denied)
            outcome.site = site
            return outcome
        }
    }

    /// Where `hand_to_user` shows an agent tab: where Settings says, except that an outside call never uses the agent panel and takes a small window instead.
    static func handOffPlace(_ setting: AgentHandOffPlace, isOutsideCall: Bool) -> AgentHandOffPlace {
        isOutsideCall && setting == .agentPanel ? .smallWindow : setting
    }

    /// An outside client's or in-app session's `rename_tab` (`docs/hooks.md`, Tools; P19) renames its own agent tab freely. A shared tab needs one P19 card, which is not sensitive, so Allow for This Tab needs no Touch ID. That allowance lasts while the tab stays shared.
    /// Another tab is refused with P17. A user-named or declined name answers `userNamed` without a card.
    /// A name belongs to the committed document, ignoring its fragment. Loading another address answers `stale`; a shared tab's document ending or tab closing withdraws its card and also answers `stale`.
    /// After Allow, cancellation renames nothing. The tab is checked again: one moved into the client's agent folder follows the agent-tab rule; one that left the client is refused with P17.
    /// The first line is trimmed and cut to 60 characters. An empty name clears the suggestion through `BrowserAgentHost` and `AgentTabNaming`, with the grant as its cause.
    func renameTab(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let handle = arguments["tab"]?.stringValue ?? ""
        guard let id = state.handles.tabs.id(for: handle), let tab = host.tabs(withIDs: [id]).first else { return Self.error("tabNotFound", "This client has no tab \(handle).") }
        func refused(_ code: String, _ text: String) -> Outcome {
            Outcome(result: AgentToolResult(status: .refused, code: code, text: text, structured: ["rule": .string(code), "tab": .string(handle)]))
        }
        func stale(_ text: String) -> Outcome {
            Outcome(result: AgentToolResult(status: .stale, code: "stale", text: text, structured: ["tab": .string(handle)]))
        }
        var userNamed: Outcome { refused("userNamed", "The user's own name for this tab, or a name the user turned down, keeps the tab's name.") }
        if let level = client.pluginLevel {
            guard level != .readOnly, tab.agentOwnerID == client.id || level == .actInAllTabs else {
                return refused("notGranted", "This plugin's grant does not allow renaming this tab.")
            }
            if let refusal = await approvePluginMutation("rename_tab", arguments: arguments, tab: tab, client: client, box: box) { return refusal }
        }
        let tabAccess = access(to: tab, client, state: state)
        let decision = AgentPolicy.renameDecision(tab: tabAccess,
                                                  allowedOnce: client.pluginLevel != nil || state.handles.renamingSharedTabIDs.contains(id), mode: client.level)
        if case .refuse(let rule, let sentence) = decision { return refused(rule?.rawValue ?? AgentPolicy.readOnlyCode, sentence) }
        guard let naming = host as? AgentTabNaming else { return Self.notAvailable("This build of Arch cannot name tabs.") }
        // A name belongs to the document the tab has committed, which a tab that loads another address is leaving.
        guard let url = naming.committedAddress(ofTab: id), AgentRunner.sameDocument(tab.url, url) else {
            return stale("\(handle) is loading another page. Rename it once the page has loaded.")
        }
        let given = arguments["name"]?.stringValue ?? ""
        let name = String(given.prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces).prefix(60)).trimmingCharacters(in: .whitespaces)
        let site = AgentActivityEntry.site(of: url)
        var decided: AgentActivityEntry.Decision?
        if case .ask(let ask) = decision {
            // A card asks only for a name the tab would take, which the user's own name or a refused name rules out.
            guard naming.suggestName(name.isEmpty ? nil : name, forTab: id, showing: url, byGrant: client.id, applying: false) else { return userNamed }
            // The tab's title is the page's, so it stands on one line in quotes whose closing quote inside is doubled, cut as other names a page gives are.
            let title = Self.oneLine(tab.title).trimmingCharacters(in: .whitespaces)
            let cut = title.count > AgentLimits.pageNameCharacters ? String(title.prefix(AgentLimits.pageNameCharacters)) + "\u{2026}" : title
            let named = title.isEmpty ? handle : "\u{201C}\(Self.quoted(cut))\u{201D}"
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .renameSharedTab, rules: ask.rules, isSensitive: ask.isSensitive,
                                     offers: [.allowOnTab, .deny, .reply("")],
                                     action: (name.isEmpty ? "Clear the suggested name of your tab \(named)" : "Rename your tab \(named)") + (site.map { " on \($0)" } ?? ""),
                                     tabID: id, tabHandle: handle, site: site, exactText: name.isEmpty ? nil : name, connectionID: connectionID,
                                     document: state.activity(of: id).pages, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = AgentCardText.rename(named, clears: name.isEmpty, site: AgentCardText.site(of: url))
            // The page count groups the card with the tab's other cards of its page, as theirs do (`stepCard`). The user's tab reports no pages, so the card is about its document, whose end withdraws it.
            card.documentID = tab.documentID
            card.modeDecides = { AgentModeVerdict(AgentPolicy.renameDecision(tab: tabAccess, allowedOnce: false, mode: $0)) }
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if answer == .withdrawn {
                // The tab's close withdraws the card too.
                guard let current = host.tabs(withIDs: [id]).first, access(to: current, client, state: state) != .notTheClients else {
                    return stale("\(handle) closed or left the client before the user answered.")
                }
                return stale("\(handle) showed another page before the user answered, so it kept its name.")
            }
            if var ended = answerOutcome(answer, card: card, handle: handle, client: client) {
                ended.site = site
                return ended
            }
            decided = approvalDecision(card)
            state.handles.renamingSharedTabIDs.insert(id)
            // Stop All Agents, a revocation, or the client's leaving while the answer came ends the call before it renames.
            if Task.isCancelled { return Self.ended }
            // While the card waited, the tab may have left the client, which ends the allowance, moved into the client's own agent folder, whose tabs rename freely, or committed another document; another fragment of the same document keeps the name's page.
            guard let current = host.tabs(withIDs: [id]).first, access(to: current, client, state: state) != .notTheClients else {
                return refused(AgentRule.p17.rawValue, AgentPolicy.entry(.p17).sentence)
            }
            guard current.documentID == tab.documentID, AgentRunner.sameDocument(naming.committedAddress(ofTab: id), url), AgentRunner.sameDocument(current.url, url) else {
                return stale("\(handle) showed another page before the user answered, so it kept its name.")
            }
        }
        guard client.isCurrent, !Task.isCancelled else { return Self.ended }
        guard naming.suggestName(name.isEmpty ? nil : name, forTab: id, showing: url, byGrant: client.id, applying: true) else { return userNamed }
        let activity = beginActing(on: id, usesPage: false)
        acting?.finish(activity)
        let text = name.isEmpty ? "Cleared the suggested name of \(handle)." : "Suggested the name \u{201C}\(name)\u{201D} for \(handle)."
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: ["tab": .string(handle), "name": .string(name), "applied": true]),
                       site: site, step: name.isEmpty ? "Cleared the name of \(handle)" : "Named \(handle) \u{201C}\(name)\u{201D}",
                       shownStep: name.isEmpty ? localized("Cleared the name of \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D}")
                           : localized("Renamed \u{201C}\(Self.shownPageName(tab.title, url: tab.url))\u{201D} to \u{201C}\(name)\u{201D}"), decision: decided)
    }

    /// What `request_approval`'s kinds ask for, in the card's sentence.
    static let approvalKinds = ["submit": "submit a form", "purchase": "make a purchase", "send": "send a message", "delete": "delete something", "download": "download a file", "other": "take a step"]

    /// The result of a question or a handed tab that the user did not answer.
    private func userEnded(_ answer: AgentApprovalAnswer, ask: String, decision: AgentActivityEntry.Decision) -> Outcome {
        switch answer {
        case .timedOut: return Outcome(result: AgentToolResult(status: .timeout, code: "notAnswered", text: "The user did not \(ask) in Arch in time."), decision: decision)
        case .withdrawn: return Outcome(result: AgentToolResult(status: .stale, code: "stale", text: "The tab closed or left the client before the user answered."), decision: decision)
        case .ended(let reason): return Outcome(result: AgentToolResult(status: .denied, code: "ended", text: "\(reason) The user did not \(ask)."), decision: decision)
        case .refused(let sentence): return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: sentence), decision: .refused)
        default: return Outcome(result: AgentToolResult(status: .denied, text: "The user chose not to \(ask)."), decision: decision)
        }
    }

    // MARK: Cards a page starts

    /// P6: a card about a download a page in an agent tab started, while no other download card of the tab waits (`tab(_:of:didReport:state:client:)`). Allow Once lets that address download once, and Allow Downloads from This Site for the session; the tab then asks for the address again, which a link's plain download repeats.
    func askAboutDownload(_ url: URL, in tabID: UUID, of ownerID: UUID, state: AgentGrantState, client: AgentToolClient?) {
        guard let tab = host.tabs(withIDs: [tabID]).first else { return }
        let handle = state.handles.tabs.handle(for: tabID)
        // Read Only refuses a page's download without a card (P6).
        if let client, case .refuse(_, let sentence) = AgentPolicy.decide(.download, client: client.kind, mode: client.level) {
            return state.record(.decided("Arch did not start the download in \(handle): \(sentence)"), tab: tabID)
        }
        guard client?.deniesApprovals != true else {
            return state.record(.decided("Arch did not start the download in \(handle): this task was started with approvals denied."), tab: tabID)
        }
        let site = url.host?.lowercased()
        guard !approvals.pending.contains(where: { $0.ownerID == ownerID && $0.tabID == tabID && $0.kind == .download }) else {
            return state.record(.decided("Another download is already waiting in \(handle)."), tab: tabID)
        }
        let name = url.lastPathComponent.isEmpty ? (url.host ?? "a file") : url.lastPathComponent
        var card = AgentApproval(ownerID: ownerID, clientName: client?.name ?? "", isOutsideClient: client?.isOutsideClient ?? true, kind: .download, rules: [.p6], isSensitive: false,
                                 offers: [.allowOnce, .allowDownloadsFromSite, .deny], action: "Download \u{201C}\(Self.quoted(name))\u{201D}\(site.map { " from \($0)" } ?? "") in \(handle)",
                                 tabID: tabID, tabHandle: handle, site: site, exactText: url.absoluteString, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.displayAction = AgentCardText.download(name, site: AgentCardText.site(of: url), handle: handle)
        let kind = client?.kind ?? .outside
        card.modeDecides = { AgentModeVerdict(AgentPolicy.decide(.download, client: kind, mode: $0)) }
        let host = host
        approvals.open(card) { answer in
            switch answer {
            case .allowOnce: state.allowedDownloads.insert(url)
            case .allowDownloadsFromSite: if let site { state.downloadSites.insert(site) }
            default: break
            }
            // An agent tab loads the address again; a user's tab the session acts in keeps its page, so the agent starts the download again itself.
            let restarts = host.tabs(withIDs: [tab.id]).first?.agentOwnerID == ownerID
            state.record(.decided("The user \(answer.allows ? "allowed" : "did not allow") the download in \(handle).\(answer.allows ? (restarts ? " It starts again." : " Start it again in the page.") : "")"), tab: tabID)
            if answer.allows, restarts { host.navigate(tab.id, .load(url)) }
        }
    }

    /// Whether a page's link has an installed app that can open it; each request follows the selected mode.
    func asksAboutExternalApp(_ url: URL, in tabID: UUID, state: AgentGrantState) -> Bool {
        let handle = state.handles.tabs.handle(for: tabID)
        guard host.appName(forOpening: url) != nil else {
            state.record(.decided("No app on this Mac opens the link that \(handle) tried to open."), tab: tabID)
            return false
        }
        return true
    }

    /// P11: a sensitive card about a link to another app that a page in an agent tab opened, naming the app; the link opens there only after Allow. No call carries a reply, so the card offers none.
    func askAboutExternalApp(_ url: URL, in tabID: UUID, of ownerID: UUID, state: AgentGrantState, client: AgentToolClient?) {
        let handle = state.handles.tabs.handle(for: tabID)
        guard let app = host.appName(forOpening: url) else { return }
        if let client, AgentPolicy.decide(.externalApp, client: client.kind, mode: client.level) == .allow {
            host.openExternally(url)
            return state.record(.decided("Arch opened the link from \(handle) in \(app), as the session's mode allows."), tab: tabID)
        }
        // Read Only refuses a page's link to another app without a card (P11).
        if let client, case .refuse(_, let sentence) = AgentPolicy.decide(.externalApp, client: client.kind, mode: client.level) {
            return state.record(.decided("Arch did not open the link from \(handle) in \(app): \(sentence)"), tab: tabID)
        }
        guard client?.deniesApprovals != true else {
            return state.record(.decided("Arch did not open the link from \(handle) in \(app): this task was started with approvals denied."), tab: tabID)
        }
        guard !approvals.pending.contains(where: { card in
            if case .externalApp = card.kind { return card.ownerID == ownerID && card.tabID == tabID }
            return false
        }) else {
            return state.record(.decided("Another link to an app is already waiting in \(handle)."), tab: tabID)
        }
        let site = host.tabs(withIDs: [tabID]).first?.url?.host?.lowercased()
        var card = AgentApproval(ownerID: ownerID, clientName: client?.name ?? "", isOutsideClient: client?.isOutsideClient ?? true, kind: .externalApp(app), rules: [.p11], isSensitive: true,
                                 offers: [.allowOnce, .deny], action: "Open a link in \(app) from \(handle)\(site.map { " on \($0)" } ?? "")",
                                 tabID: tabID, tabHandle: handle, site: site, exactText: url.absoluteString, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.displayAction = AgentCardText.externalApp(app, handle: handle, site: AgentCardText.site(of: host.tabs(withIDs: [tabID]).first?.url))
        let kind = client?.kind ?? .outside
        card.modeDecides = { AgentModeVerdict(AgentPolicy.decide(.externalApp, client: kind, mode: $0)) }
        let host = host
        approvals.open(card) { answer in
            switch answer {
            case .allowOnce: host.openExternally(url)
            default: break
            }
            state.record(.decided("The user \(answer.allows ? "opened" : "did not open") the link from \(handle) in \(app)."), tab: tabID)
        }
    }

    /// choose_files: answers the page's waiting file chooser in the tab with files on this Mac, as the session's mode or the grant decides: Read Only refuses it, Ask Before Acting asks once on a card that names the files and the site, whose Allow Once gives the page those files and whose Deny gives it none, and Act in Agent Tabs and Always Allow give them at once. `~` stands for the home folder; a folder stands for itself where the page asks for one; a save chooser takes a new file in a folder that exists.
    func chooseFiles(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let handle = arguments["tab"]?.stringValue ?? ""
        guard let tabID = state.handles.tabs.id(for: handle) else { return Self.error("tabNotFound", "This client has no tab \(handle).") }
        guard let chooser = state.fileChoosers[tabID], !chooser.hasEnded else {
            return Self.error("noFileChooser", "No file chooser waits in \(handle). Click the page's upload button or its file input, hidden or not, with click, then call choose_files again; Arch clicks with the user's gesture, so the page opens its chooser.")
        }
        let decision = AgentPolicy.decide(.fileChooser, client: client.kind, mode: client.level)
        if case .refuse(_, let sentence) = decision {
            return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: sentence, structured: ["tab": .string(handle), "rule": .string(AgentPolicy.readOnlyCode)]))
        }
        let paths = Self.strings(arguments["paths"]) ?? []
        guard !paths.isEmpty else { return Self.error("invalidArguments", "choose_files needs paths.") }
        let mode = chooser.request.mode
        var urls: [URL] = []
        for path in paths {
            let expanded = (path as NSString).expandingTildeInPath
            guard expanded.hasPrefix("/") else { return Self.error("invalidArguments", "\(path) is not an absolute path.") }
            let url = URL(fileURLWithPath: expanded)
            // A save chooser names where the page's file goes, which may not exist yet; its folder must.
            var isFolder: ObjCBool = false
            let exists = FileManager.default.fileExists(atPath: expanded)
                || (mode == .save && FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path, isDirectory: &isFolder) && isFolder.boolValue)
            guard exists else { return Self.error("fileNotFound", mode == .save ? "No folder is at \(url.deletingLastPathComponent().path)." : "No file is at \(path).") }
            urls.append(url)
        }
        let tab = host.tabs(withIDs: [tabID]).first
        var entry: AgentActivityEntry.Decision?
        if case .ask(let ask) = decision {
            let card = fileChooserCard(chooser, files: urls, ask: ask, tabID: tabID, handle: handle, client: client)
            box.approvalID = card.id
            // The chooser that ends meanwhile, as at a new document, takes its card with it.
            let ended = chooser.didEnd
            let approvals = approvals
            chooser.didEnd = { [weak approvals] in
                ended?()
                approvals?.withdraw(card.id)
            }
            let answer = await request(card, for: client)
            chooser.didEnd = ended
            if var refused = answerOutcome(answer, card: card, handle: handle, client: client) {
                // Deny and the card's timeout give the page no file and open no panel.
                if !chooser.hasEnded, answer != .withdrawn {
                    chooser.deny()
                    state.fileChoosers[tabID] = nil
                    let sentence = answer == .deny ? "The user did not allow the files for the file chooser in \(handle), so the page received no file (P7)."
                        : "The files for the file chooser in \(handle) went without the user's answer, so the page received no file (P7)."
                    state.record(.decided(sentence), tab: tabID)
                }
                if case .object(var structured)? = refused.result.structured {
                    structured["received"] = 0
                    refused.result.structured = .object(structured)
                }
                refused.step = "Not allowed: Choose files in \(handle)"
                refused.shownStep = localized("Choose files")
                return refused
            }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            guard state.fileChoosers[tabID] === chooser, !chooser.hasEnded else {
                return Self.error("noFileChooser", "The file chooser in \(handle) ended while the user decided, so the page received no file.")
            }
            entry = approvalDecision(card)
        }
        let count = chooser.supply(urls)
        state.fileChoosers[tabID] = nil
        state.record(.fileChooserEnded(mode, chosen: count, byAgent: true), tab: tabID)
        return Outcome(result: AgentToolResult(status: .ok, text: "The page in \(handle) received \(count == 1 ? "1 item" : "\(count) items").", structured: ["tab": .string(handle), "received": .number(Double(count))]),
                       step: "Choose files in \(handle)", shownStep: localized("Chose files for \u{201C}\(Self.shownPageName(tab?.title ?? "", url: tab?.url))\u{201D}"), decision: entry)
    }

    /// P7's card in Ask Before Acting: the agent's files for the page's chooser, the paths as the card's exact text, with who asks as Arch's panel names it, from the request's origins and never from the tab's address, and what the page asks for. Allow Once gives the page those files; Deny gives it none.
    private func fileChooserCard(_ chooser: AgentFileChooser, files: [URL], ask: AgentAsk, tabID: UUID, handle: String, client: AgentToolClient) -> AgentApproval {
        let request = chooser.request
        var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .fileChooser, rules: ask.rules, isSensitive: ask.isSensitive,
                                 offers: [.allowOnce, .deny], action: "\(Self.chooserAction(request.mode, asker: chooser.asker)) (\(handle))", tabID: tabID, tabHandle: handle,
                                 site: (request.origin ?? request.pageOrigin)?.host?.lowercased(), exactText: files.map(\.path).joined(separator: "\n"),
                                 createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.displayAction = AgentCardText.chooser(request.mode, asker: chooser.asker, handle: handle)
        card.exactTextNote = Self.chooserNote(request)
        card.displayExactTextNote = AgentCardText.chooserNote(request, listing: Self.listedChooserTypes, suggestedName: Self.chooserSuggestedName(request))
        let kind = client.kind
        card.modeDecides = { AgentModeVerdict(AgentPolicy.decide(.fileChooser, client: kind, mode: $0)) }
        return card
    }

    /// Whether the page's dialogs and HTTP sign-ins in the tab follow the client's mode as in its own agent tabs: its own agent tab, or a user's tab an in-app session may act in, one the user shared with it for acting or in Always Allow one its tab range reaches.
    func actsAsInItsOwnTab(_ tab: AgentTabInfo, _ client: AgentToolClient, state: AgentGrantState) -> Bool {
        if tab.agentOwnerID == client.id { return true }
        return client.session != nil && answersFileChoosers(in: tab, client, state: state)
    }

    /// Whether the page's file choosers in the tab follow the client's mode or grant as in its own agent tabs (P7): its own agent tab, or a user's tab it may act in, one the user shared with it for acting or in Always Allow one its tab range or grant reaches, for an in-app session and an outside client alike.
    func answersFileChoosers(in tab: AgentTabInfo, _ client: AgentToolClient, state: AgentGrantState) -> Bool {
        if tab.agentOwnerID == client.id { return true }
        return tab.agentOwnerID == nil && access(to: tab, client, state: state) == .shared(acting: true)
    }

    /// P7: a file chooser that a page opened in an agent tab, whatever started it: a trusted click, a click with the user's gesture, or the page's own script after an earlier activation; or in a user's tab the client may act in, after its click there or while it acts there. Read Only gives the page no file. In the other modes it waits for the agent's choose_files, which in Ask Before Acting asks once on a card that names the files, with one chooser at a time per tab: a newer one replaces the one that waits, which gets no file. `Browsing` ends the chooser with no file at a new document, a change of engine, the tab's close, and quit (`AgentFileChooser.end()`), so a load or an address change within the document leaves it waiting. The page receives only the files the agent names, and the agent learns how many items it received.
    func askAboutFileChooser(_ chooser: AgentFileChooser, in tabID: UUID, of ownerID: UUID, state: AgentGrantState?, client: AgentToolClient?) {
        guard let state, let client, let tab = host.tabs(withIDs: [tabID]).first,
              tab.agentOwnerID == ownerID || (client.id == ownerID && answersFileChoosers(in: tab, client, state: state)) else { return chooser.deny() }
        switch AgentPolicy.decide(.fileChooser, client: client.kind, mode: client.level) {
        case .allow, .ask:
            if let waiting = state.fileChoosers[tabID], !waiting.hasEnded { waiting.deny() }
            state.fileChoosers[tabID] = chooser
            chooser.didEnd = { if state.fileChoosers[tabID] === chooser { state.fileChoosers[tabID] = nil } }
            state.record(.fileChooserForAgent(chooser.request.mode, accepts: chooser.request.acceptedTypes), tab: tabID)
        default:
            chooser.deny()
        }
    }

    /// A P7 card's step, as Arch's panel words it.
    static func chooserAction(_ mode: EngineFileChooserRequest.Mode, asker: String) -> String {
        switch mode {
        case .openFile: return "Choose a file for \(asker)"
        case .openFiles: return "Choose files for \(asker)"
        case .openFolder: return "Choose a folder for \(asker)"
        case .save: return "Choose where \(asker) saves a file"
        }
    }

    /// How many accepted types a P7 card lists.
    static let listedChooserTypes = 8

    /// A P7 card's note: the types the page accepts, what a folder gives it, the name it suggests for saving, and what the answers do. It lists the types only when each has a declared file type (`allowedContentTypes`), so that no page text reaches the card as a type. The request has no types when the page accepts any file, and also when the engine cannot tell, as WebKit cannot with its private API flag off.
    /// The name a save chooser suggests, on one line and cut as other names a page gives are.
    static func chooserSuggestedName(_ request: EngineFileChooserRequest) -> String? {
        guard let name = request.suggestedName.map({ oneLine($0).trimmingCharacters(in: .whitespaces) }), !name.isEmpty else { return nil }
        let cut = name.count > AgentLimits.pageNameCharacters ? String(name.prefix(AgentLimits.pageNameCharacters)) + "\u{2026}" : name
        return quoted(cut)
    }

    static func chooserNote(_ request: EngineFileChooserRequest) -> String {
        var sentences: [String] = []
        switch request.mode {
        case .openFile, .openFiles:
            let types = request.acceptedTypes
            if !types.isEmpty, request.allowedContentTypes != nil {
                let more = types.count - listedChooserTypes
                sentences.append("The page accepts \(types.prefix(listedChooserTypes).joined(separator: ", "))\(more > 0 ? " and \(more) more" : "").")
            }
        case .openFolder: sentences.append("The page receives every file in the folder.")
        case .save:
            // The page chooses the name, which shows on one line and is cut as other names a page gives are.
            if let name = request.suggestedName.map({ oneLine($0).trimmingCharacters(in: .whitespaces) }), !name.isEmpty {
                let cut = name.count > AgentLimits.pageNameCharacters ? String(name.prefix(AgentLimits.pageNameCharacters)) + "\u{2026}" : name
                sentences.append("The page suggests the name \u{201C}\(quoted(cut))\u{201D}.")
            }
        }
        sentences.append("Allow Once gives the page the files above, and Deny gives it none.")
        return sentences.joined(separator: " ")
    }

    /// Text a page chose, as one line in the card's own words: control characters and line and paragraph separators become spaces, and format characters, such as bidirectional overrides, are dropped, so that the text cannot break the card's sentence or reorder it.
    static func oneLine(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: scalars.append(" ")
            case .format: continue
            default: scalars.append(scalar)
            }
        }
        return String(scalars)
    }
}
