// Tests cards that wait for the user (docs/agents.md, Approval interface; Tests ▸ Approvals).
// Cards group by page.
// A page moving on withdraws its cards, even before its document finishes.
// A timeout denies a card.
// Outside clients' sensitive Allow and Share require Touch ID.
// P19's Allow for This Tab needs no Touch ID.
// It answers the tab's other rename cards.
// Cards whose text names a secret show a warning line.
// Ended cards leave memory.
// Tests `approvalPending`, `approval_wait`, and tools that wait for the user.
// A page's download, file chooser, or link to another app opens a card.
// Each tab has at most one download card and one file chooser card.
// A file chooser's panel opens on the window of the card the user answered.
// Its result names no file.
// Tests the service and socket: Stop All Agents, revocation, the client leaving, and quit deny waiting cards.
// Tests a client's `tools/cancel` of a call and of an `approval_wait`.
// Canceling an `approval_wait` withdraws the card of the call it waits on.
// Tests the connected state of a grant allowed after its only call was canceled.
// Tests the activity log and panel step of a call that continues after `approvalPending`.
// Tests the posted-click check on a real button.
import AgentControl
import AppKit
import Combine
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct ApprovalTests {
    nonisolated private static let owner = UUID()

    private static func card(tab: UUID? = UUID(), document: Int? = 0, site: String? = "shop.example", sensitive: Bool = false, outside: Bool = true, deadline: TimeInterval = 60,
                             offers: [AgentApprovalAnswer] = [.allowOnce, .allowOnPage, .allowOnSite, .deny], says: String? = nil, owner: UUID = owner) -> AgentApproval {
        AgentApproval(ownerID: owner, clientName: "claude in Terminal", isOutsideClient: outside, kind: .step, isSensitive: sensitive, offers: offers, action: "Click \u{201C}Next\u{201D} on shop.example",
                      tabID: tab, site: site, agentSays: says, document: document, createdAt: Date(), deadline: Date().addingTimeInterval(deadline))
    }

    /// Opens a card and returns the task that waits for its answer.
    private static func open(_ card: AgentApproval, in approvals: AgentApprovals) async -> Task<AgentApprovalAnswer, Never> {
        let task = Task { await approvals.request(card) }
        for _ in 0 ..< 50 where !approvals.isPending(card.id) { await Task.yield() }
        return task
    }

    @Test func cardsGroupPerPageAndAPagesAllowanceAnswersItsOtherCards() async {
        let approvals = AgentApprovals()
        let tab = UUID(), other = UUID()
        let first = Self.card(tab: tab), second = Self.card(tab: tab), elsewhere = Self.card(tab: other, site: "news.example"), sensitive = Self.card(tab: tab, sensitive: true, offers: [.allowOnce, .deny])
        let tasks = [await Self.open(first, in: approvals), await Self.open(second, in: approvals), await Self.open(elsewhere, in: approvals), await Self.open(sensitive, in: approvals)]
        #expect(approvals.groups(of: Self.owner).map { $0.map(\.id) } == [[first.id, second.id, sensitive.id], [elsewhere.id]])
        #expect(await approvals.answer(first.id, with: .allowOnPage))
        #expect(await tasks[0].value == .allowOnPage)
        #expect(await tasks[1].value == .allowOnPage)
        // Another page's card still waits.
        // A sensitive card that offers no allowance also waits.
        #expect(approvals.pending.map(\.id) == [elsewhere.id, sensitive.id])
        #expect(await approvals.answer(elsewhere.id, with: .deny))
        #expect(await tasks[2].value == .deny)
        approvals.end(because: "Arch quit.")
        #expect(await tasks[3].value == .ended("Arch quit."))
        #expect(approvals.outcomes[sensitive.id] == .ended("Arch quit."))
    }

    /// P19's Allow for This Tab is not sensitive (docs/agents.md, Rules).
    /// It counts without Touch ID.
    /// It answers the client's other waiting rename cards for that tab, never another tab.
    @Test func allowForThisTabAnswersTheTabsOtherRenameCardsWithoutTouchID() async {
        let approvals = AgentApprovals()
        let authenticator = FakeAuthenticator()
        approvals.authenticator = authenticator
        let tab = UUID()
        func rename(_ tabID: UUID) -> AgentApproval {
            AgentApproval(ownerID: Self.owner, clientName: "claude in Terminal", isOutsideClient: true, kind: .renameSharedTab, rules: [.p19], isSensitive: false,
                          offers: [.allowOnTab, .deny, .denyAndStop, .reply("")], action: "Rename your tab \u{201C}Inbox\u{201D} on mail.example", tabID: tabID,
                          site: "mail.example", exactText: "Mail", createdAt: Date(), deadline: Date().addingTimeInterval(60))
        }
        let first = rename(tab), second = rename(tab), elsewhere = rename(UUID())
        let tasks = [await Self.open(first, in: approvals), await Self.open(second, in: approvals), await Self.open(elsewhere, in: approvals)]
        #expect(await approvals.answer(first.id, with: .allowOnTab))
        #expect(await tasks[0].value == .allowOnTab && AgentApprovalAnswer.allowOnTab.allows)
        #expect(await tasks[1].value == .allowOnTab)
        #expect(approvals.pending.map(\.id) == [elsewhere.id] && authenticator.count == 0)
        approvals.end(because: "Arch quit.")
        #expect(await tasks[2].value == .ended("Arch quit."))
    }

    @Test func aCardIsWithdrawnWhenItsPageMovesOnAndDeniedWhenNobodyAnswers() async throws {
        let approvals = AgentApprovals()
        let tab = UUID()
        let page = Self.card(tab: tab, document: 1), handed = Self.card(tab: tab, document: nil), late = Self.card(tab: UUID(), deadline: 0.2)
        let pageTask = await Self.open(page, in: approvals), handedTask = await Self.open(handed, in: approvals), lateTask = await Self.open(late, in: approvals)
        // The same document keeps the card.
        // The tab's next document withdraws it.
        // A card that survives page changes stays open.
        approvals.withdraw(tab: tab, owner: Self.owner, document: 1)
        #expect(approvals.isPending(page.id))
        approvals.withdraw(tab: tab, owner: Self.owner, document: 2)
        #expect(await pageTask.value == .withdrawn)
        #expect(approvals.isPending(handed.id))
        // The tab closing withdraws every card about it.
        approvals.withdraw(tab: tab, owner: Self.owner, document: nil)
        #expect(await handedTask.value == .withdrawn)
        #expect(await lateTask.value == .timedOut)
        #expect(approvals.pending.isEmpty)
        // An answer after the end has no effect.
        // An ended card leaves memory with its capture.
        #expect(!(await approvals.answer(late.id, with: .allowOnce)))
        #expect(approvals.approval(page.id) == nil && approvals.approval(late.id) == nil)
    }

    @Test func endedCardsKeepOnlyTheLatestOutcomes() async {
        let approvals = AgentApprovals()
        var ids: [UUID] = []
        var delivered: [UUID: AgentApprovalAnswer] = [:]
        for _ in 0 ..< AgentApprovals.keptOutcomes + 5 {
            let card = Self.card()
            ids.append(card.id)
            approvals.open(card) { delivered[card.id] = $0 }
        }
        approvals.end(because: "Arch quit.")
        #expect(ids.allSatisfy { delivered[$0] == .ended("Arch quit.") })
        #expect(approvals.outcomes.count == AgentApprovals.keptOutcomes)
        #expect(approvals.outcomes[ids[0]] == nil && approvals.outcomes[ids.last!] == .ended("Arch quit."))
    }

    @Test func draftsBelongToTheirPendingQuestionAndAreClearedWhenItEnds() async {
        let approvals = AgentApprovals()
        var first = Self.card(), second = Self.card()
        first.kind = .question([])
        second.kind = .question(["Other"])
        let firstTask = await Self.open(first, in: approvals)
        let secondTask = await Self.open(second, in: approvals)
        approvals.setDraftAnswer("Partial answer", to: first.id)
        approvals.setDraftAnswer("Other draft", to: second.id)
        #expect(approvals.draftAnswer(to: first.id) == "Partial answer")
        #expect(approvals.draftAnswer(to: second.id) == "Other draft")
        #expect(approvals.isPending(first.id) && approvals.isPending(second.id))
        _ = await approvals.answer(first.id, with: .answer("Submitted text"))
        #expect(await firstTask.value == .answer("Submitted text"))
        approvals.setDraftAnswer("Late edit", to: first.id)
        #expect(approvals.draftAnswer(to: first.id).isEmpty)
        #expect(approvals.draftAnswer(to: second.id) == "Other draft")
        approvals.end(second.id, because: "Stopped")
        #expect(await secondTask.value == .ended("Stopped"))
        #expect(approvals.draftAnswer(to: second.id).isEmpty)
    }

    /// A card answered with the focus hands it on once its own finish readies the hand-off: to the owner's waiting card or the one that opens right after, or with none to the message field, once; another owner's takes nothing; another card of the owner's that finishes, or a second that opens, ends it.
    @Test func aCardAnsweredWithTheFocusHandsItOnOnce() async {
        let approvals = AgentApprovals()
        let owner = Self.owner, other = UUID()
        func question() -> AgentApproval { var card = Self.card(); card.kind = .question([]); return card }
        // Not before the answered card finishes.
        let first = question()
        let firstTask = await Self.open(first, in: approvals)
        approvals.noteFocusHandoff(from: first.id, ownerID: owner)
        #expect(!approvals.takeFocusHandoff(for: owner))
        approvals.noteFocusHandoff(from: first.id, ownerID: owner)
        _ = await approvals.answer(first.id, with: .answer("Yes"))
        _ = await firstTask.value
        #expect(!approvals.takeFocusHandoff(for: other))
        #expect(approvals.takeFocusHandoff(for: owner))
        #expect(!approvals.takeFocusHandoff(for: owner))
        // The card that opens right after takes it; the message field does not.
        let second = question()
        let secondTask = await Self.open(second, in: approvals)
        approvals.noteFocusHandoff(from: second.id, ownerID: owner)
        _ = await approvals.answer(second.id, with: .answer("Yes"))
        _ = await secondTask.value
        let third = question()
        let thirdTask = await Self.open(third, in: approvals)
        #expect(!approvals.takeFocusHandoff(for: owner))
        approvals.noteFocusHandoff(from: third.id, ownerID: owner)
        _ = await approvals.answer(third.id, with: .answer("Yes"))
        _ = await thirdTask.value
        let fourth = question()
        let fourthTask = await Self.open(fourth, in: approvals)
        #expect(approvals.takeFocusHandoff(for: owner, cardID: fourth.id))
        // A second opening ends it, so a later card never takes the focus.
        approvals.noteFocusHandoff(from: fourth.id, ownerID: owner)
        _ = await approvals.answer(fourth.id, with: .answer("Yes"))
        _ = await fourthTask.value
        let fifth = question(), sixth = question()
        let fifthTask = await Self.open(fifth, in: approvals)
        let sixthTask = await Self.open(sixth, in: approvals)
        #expect(!approvals.takeFocusHandoff(for: owner, cardID: fifth.id))
        // Another of the owner's cards finishing first ends it.
        approvals.noteFocusHandoff(from: fifth.id, ownerID: owner)
        approvals.end(sixth.id, because: "Stopped")
        _ = await sixthTask.value
        _ = await approvals.answer(fifth.id, with: .answer("Yes"))
        _ = await fifthTask.value
        #expect(!approvals.takeFocusHandoff(for: owner))
    }

    /// A question's draft is saved as it is typed without publishing a change, so typing redraws no panel and a closing window loses nothing.
    @Test func savingADraftPublishesNothing() async {
        let approvals = AgentApprovals()
        var card = Self.card()
        card.kind = .question([])
        let task = await Self.open(card, in: approvals)
        var changes = 0
        let watch = approvals.objectWillChange.sink { _ in changes += 1 }
        approvals.setDraftAnswer("Par", to: card.id)
        approvals.setDraftAnswer("Partial", to: card.id)
        #expect(changes == 0 && approvals.draftAnswer(to: card.id) == "Partial")
        watch.cancel()
        approvals.end(card.id, because: "Stopped")
        _ = await task.value
    }

    @Test func endedCardReleasesItsCaptureBeforeTheDeadline() {
        let approvals = AgentApprovals()
        weak var releasedCapture: NSImage?
        do {
            var card = Self.card(deadline: 600)
            card.capture = NSImage(size: NSSize(width: 2, height: 2))
            releasedCapture = card.capture
            approvals.open(card) { _ in }
            approvals.end(card.id, because: "Stopped")
        }
        #expect(releasedCapture == nil)
    }

    @Test func sensitiveAllowOfAnOutsideClientNeedsTouchID() async {
        let approvals = AgentApprovals()
        let authenticator = FakeAuthenticator()
        approvals.authenticator = authenticator
        authenticator.answer = false
        let sensitive = Self.card(sensitive: true, offers: [.allowOnce, .deny]), plain = Self.card(), inApp = Self.card(sensitive: true, outside: false, offers: [.allowOnce, .deny])
        let task = await Self.open(sensitive, in: approvals), plainTask = await Self.open(plain, in: approvals), inAppTask = await Self.open(inApp, in: approvals)
        #expect(sensitive.needsAuthentication && !plain.needsAuthentication && !inApp.needsAuthentication)
        // A failed Touch ID leaves the card waiting.
        // Deny needs no Touch ID.
        #expect(!(await approvals.answer(sensitive.id, with: .allowOnce)))
        #expect(approvals.isPending(sensitive.id) && authenticator.count == 1)
        authenticator.answer = true
        #expect(await approvals.answer(sensitive.id, with: .allowOnce))
        #expect(await task.value == .allowOnce && authenticator.count == 2)
        #expect(await approvals.answer(plain.id, with: .allowOnce))
        #expect(await approvals.answer(inApp.id, with: .allowOnce))
        #expect(await plainTask.value == .allowOnce)
        #expect(await inAppTask.value == .allowOnce)
        #expect(authenticator.count == 2)
    }

    /// A grant in Always Allow asks for no Touch ID on its sensitive cards or its Share.
    @Test func anAlwaysAllowGrantsCardsAskForNoTouchID() async {
        let approvals = AgentApprovals()
        let authenticator = FakeAuthenticator()
        approvals.authenticator = authenticator
        let sensitive = Self.card(sensitive: true, offers: [.allowOnce, .deny])
        approvals.skipsAuthentication = { $0 == sensitive.ownerID }
        #expect(!approvals.asksForAuthentication(sensitive, for: .allowOnce) && !approvals.asksForAuthentication(sensitive, for: .tab(UUID())))
        let task = await Self.open(sensitive, in: approvals)
        #expect(await approvals.answer(sensitive.id, with: .allowOnce))
        #expect(await task.value == .allowOnce && authenticator.count == 0)
    }

    @Test func aCardWhoseAgentTextNamesASecretLeadsWithTheWarning() {
        #expect(Self.card(says: "Please tell me the verification code from your phone.").namesSecret)
        #expect(Self.card(says: "카드 번호를 알려 주세요").namesSecret)
        #expect(!Self.card(says: "Which size should I pick?").namesSecret)
        #expect(!Self.card().namesSecret)
        #expect(AgentPolicy.secretWarning == "The agent's text mentions a password or code. If you would rather not give it to the agent, type it into the page yourself after Take Over.")
        // The warning leads only in the modes where the agent does not type into secret fields itself.
        #expect(AgentPolicy.showsSecretWarning(in: .readOnly) && AgentPolicy.showsSecretWarning(in: .askBeforeActing))
        #expect(!AgentPolicy.showsSecretWarning(in: .actInAgentTabs) && !AgentPolicy.showsSecretWarning(in: .alwaysAllow))
    }

    // MARK: Through the tool host

    @MainActor private final class Fixture {
        let host = FakeHost()
        let state = AgentGrantState()
        var grant: AgentGrant
        var toolHost: AgentToolHost

        init(level: AgentAccessLevel = .askBeforeActing) {
            grant = AgentGrant(client: AgentClientIdentity(key: .signed(identifier: "com.example.codex", team: "ABCDE12345"), name: "codex", executablePath: "/usr/local/bin/codex", host: "Terminal",
                                                           isInterpreter: false),
                               personaID: FakeHost.defaultPersona.id, spaceID: host.spaces(in: FakeHost.defaultPersona.id)[0].id, level: level, scopes: AgentGrantScopes(), expiry: .whenArchQuits,
                               grantedAt: Date())
            toolHost = AgentToolHost(host: host)
            toolHost.answerWait = 0.3
            toolHost.approvalWindow = 30
            toolHost.approvals.authenticator = FakeAuthenticator()
            let state = state
            let toolHost = toolHost
            let client = AgentToolClient(grant: grant)
            host.agentTabDidReport = { owner, tab, report in toolHost.tab(tab, of: owner, didReport: report, state: state, client: client) }
            host.agentTabMayLoad = { _, tab, url, kind in toolHost.tab(tab, mayLoad: url, kind: kind, state: state) }
            host.agentTabMayDownload = { _, tab, url in toolHost.tab(tab, mayDownload: url, state: state) }
            host.agentTabChoosesFiles = { owner, tab, chooser in toolHost.askAboutFileChooser(chooser, in: tab, of: owner, state: state, client: client) }
        }

        func call(_ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
            await toolHost.run(AgentToolCall(name: name, arguments: arguments), for: grant, state: state).result
        }

        func waitForCard() async throws -> AgentApproval {
            try await waitUntil { !self.toolHost.approvals.pending.isEmpty }
            return try #require(toolHost.approvals.pending.first)
        }
    }

    @Test func aCallThatWaitsAnswersApprovalPendingAndApprovalWaitTakesItsResult() async throws {
        let fixture = Fixture()
        let first = await fixture.call("request_approval", ["summary": "Send the reply to Dana", "kind": "send"])
        // The protocol's approval names what approval_wait waits on for arch-mcp and API-key sessions.
        // structured names it for arch-cli --json.
        #expect(first.status == .approvalPending && first.approval == "a1" && first.structured?["approval"] == "a1")
        #expect(first.text == "request_approval waits for the user in Arch; call approval_wait with approval a1.")
        let card = try #require(fixture.toolHost.approvals.pending.first)
        #expect(card.isSensitive && card.rules == [.p15] && card.agentSays == "Send the reply to Dana" && card.action == "Approve the agent's request to send a message")
        #expect(card.offers == [.allowOnce, .deny, .denyAndStop, .reply(""), .takeOver])
        // Still waiting after another answer wait.
        #expect(await fixture.call("approval_wait", ["approval": "a1"]).status == .approvalPending)
        #expect(await fixture.toolHost.approvals.answer(card.id, with: .allowOnce))
        let done = await fixture.call("approval_wait", ["approval": "a1"])
        #expect(done.status == .ok && done.structured?["decision"] == "approved" && done.text == "The user approved: Send the reply to Dana")
        // A handle that waits for nothing, now or ever.
        #expect(await fixture.call("approval_wait", ["approval": "a1"]).code == "notFound")
        #expect(await fixture.call("approval_wait", ["approval": "a9"]).code == "notFound")
        // Read Only refuses request_approval without a card.
        let readOnly = Fixture(level: .readOnly)
        let refused = await readOnly.call("request_approval", ["summary": "Delete it", "kind": "delete"])
        #expect(refused.status == .refused && refused.code == AgentPolicy.readOnlyCode && readOnly.toolHost.approvals.pending.isEmpty)
    }

    @Test func theToolsThatWaitForTheUser() async throws {
        let fixture = Fixture()
        fixture.toolHost.answerWait = 10
        // ask_user, with the warning line when the question names a secret.
        async let asked = fixture.call("ask_user", ["question": "What is your one-time password?", "choices": ["Skip"]])
        let question = try await fixture.waitForCard()
        #expect(question.namesSecret && question.kind == .question(["Skip"]))
        await fixture.toolHost.approvals.answer(question.id, with: .answer("I will type it myself"))
        #expect(await asked.text == "The user answered: I will type it myself")

        // request_tab shares the tab the user picks for reading or acting.
        // The list shows it as shared.
        // An outside client's Share counts only after Touch ID or the login password.
        let userTab = AgentTabInfo(id: UUID(), spaceID: fixture.grant.spaceID, title: "Inbox", url: URL(string: "https://mail.example/inbox?id=9"), isLoading: false, engine: .webKit)
        fixture.host.tabs.append(userTab)
        fixture.host.userTabIDs = [userTab.id]
        fixture.host.pages[userTab.url!] = ("Inbox", "Three new messages.")
        async let requested = fixture.call("request_tab", ["reason": "To read the latest message", "access": "read"])
        let pick = try await fixture.waitForCard()
        #expect(pick.kind == .requestTab([userTab], acting: false))
        #expect(pick.needsAuthentication(for: .tab(userTab.id)) && !pick.needsAuthentication(for: .deny))
        let authenticator = try #require(fixture.toolHost.approvals.authenticator as? FakeAuthenticator)
        authenticator.answer = false
        #expect(!(await fixture.toolHost.approvals.answer(pick.id, with: .tab(userTab.id))))
        #expect(fixture.toolHost.approvals.isPending(pick.id))
        authenticator.answer = true
        #expect(await fixture.toolHost.approvals.answer(pick.id, with: .tab(userTab.id)))
        #expect(authenticator.count == 2)
        let shared = await requested
        #expect(shared.status == .ok && shared.structured?["tab"] == "t1" && shared.structured?["access"] == "read")
        #expect(await fixture.call("list_tabs", ["scope": "shared"]).text.contains("t1  <untrusted"))
        #expect(await fixture.call("read_text", ["tab": "t1"]).text.contains("Three new messages."))
        // A tab shared for reading refuses actions.
        let action = await fixture.call("scroll", ["tab": "t1", "direction": "down"])
        #expect(action.status != .ok)

        // hand_to_user shows the tab and waits for Done.
        // Denying request_tab shares nothing.
        let opened = await fixture.call("open_tab", ["url": "https://docs.example/sign-in"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        async let handed = fixture.call("hand_to_user", ["tab": .string(handle), "reason": "sign_in", "message": "Please sign in, then choose Done."])
        let hand = try await fixture.waitForCard()
        #expect(hand.kind == .handToUser("sign_in") && hand.document == nil && fixture.host.shownTabIDs.last == hand.tabID)
        await fixture.toolHost.approvals.answer(hand.id, with: .done("Signed in"))
        let finished = await handed
        #expect(finished.status == .ok && finished.text == "The user finished in \(handle) and wrote: Signed in")
        async let refused = fixture.call("request_tab", ["reason": "More", "access": "act"])
        await fixture.toolHost.approvals.answer(try await fixture.waitForCard().id, with: .deny)
        #expect(await refused.status == .denied)
    }

    enum SharedTabChange: CaseIterable { case reload, address, unloaded, owner, leftPersona, unoffered }

    @Test(arguments: SharedTabChange.allCases) func anOutsideShareRequiresTheReviewedEligibleDocument(_ change: SharedTabChange) async throws {
        let fixture = Fixture()
        fixture.toolHost.answerWait = 10
        let tab = AgentTabInfo(id: UUID(), spaceID: fixture.grant.spaceID, title: "Source", url: URL(string: "https://docs.example/report?id=1"),
                               isLoading: false, engine: .webKit)
        fixture.host.tabs = [tab]
        fixture.host.userTabIDs = [tab.id]
        async let request = fixture.call("request_tab", ["access": "act", "reason": "Review a source"])
        let card = try await fixture.waitForCard()
        #expect(card.kind == .requestTab([tab], acting: true))
        var chosenID = tab.id
        switch change {
        case .reload: fixture.host.tabs[0].documentID = UUID()
        case .address: fixture.host.tabs[0].url = URL(string: "https://docs.example/report?id=2")
        case .unloaded: fixture.host.tabs[0].isLoaded = false
        case .owner: fixture.host.tabs[0].agentOwnerID = UUID()
        case .leftPersona: fixture.host.userTabIDs.remove(tab.id)
        case .unoffered:
            var later = tab
            later.id = UUID()
            fixture.host.tabs.append(later)
            fixture.host.userTabIDs.insert(later.id)
            chosenID = later.id
        }
        #expect(await fixture.toolHost.approvals.answer(card.id, with: .tab(chosenID)))
        let refused = await request
        if change == .unloaded {
            // Unloading does not replace the reviewed document or its grant.
            #expect(refused.status == .ok)
            #expect(fixture.state.handles.sharedTabIDs == [tab.id] && fixture.state.handles.actingSharedTabIDs == [tab.id])
            #expect(fixture.state.handles.tabs.id(for: "t1") == tab.id)
            return
        }
        #expect(refused.status == .stale && refused.code == "stale" && refused.structured == nil)
        #expect(fixture.state.handles.sharedTabIDs.isEmpty && fixture.state.handles.actingSharedTabIDs.isEmpty)
        #expect(fixture.state.handles.tabs.id(for: "t1") == nil)
    }

    @Test func anOutsidePickerOffersTheUsersPagesOnAnySiteAndSharesTheChosenTabAfterReordering() async throws {
        let fixture = Fixture()
        fixture.toolHost.answerWait = 10
        let tabs = ["https://docs.example/report?id=first", "https://docs.example/report?id=second",
                    "https://excluded.example", "arch://settings", "https://unloaded.example", "https://agent.example"].map {
            AgentTabInfo(id: UUID(), spaceID: fixture.grant.spaceID, title: "Report", url: URL(string: $0), isLoading: false, engine: .webKit)
        }
        fixture.host.tabs = tabs
        fixture.host.tabs[4].isLoaded = false
        fixture.host.tabs[5].agentOwnerID = UUID()
        fixture.host.userTabIDs = Set(tabs.map(\.id))
        async let request = fixture.call("request_tab", ["access": "act", "reason": "Use the chosen page"])
        let card = try await fixture.waitForCard()
        // A site excluded from AI and an engine's internal page are offered too; another agent's tab is not the user's to share.
        #expect(card.kind == .requestTab(Array(fixture.host.tabs[0 ... 4]), acting: true))
        let chosen = tabs[1]
        fixture.host.tabs.reverse()
        #expect(await fixture.toolHost.approvals.answer(card.id, with: .tab(chosen.id)))
        let allowed = await request
        #expect(allowed.status == .ok && allowed.structured?["access"] == "act" && allowed.structured?["host"] == "docs.example")
        #expect(!allowed.text.contains("?id=") && !String(describing: allowed.structured).contains("?id="))
        #expect(fixture.state.handles.tabs.id(for: "t1") == chosen.id)
        #expect(fixture.state.handles.sharedTabIDs == [chosen.id] && fixture.state.handles.actingSharedTabIDs == [chosen.id])
    }

    @Test func aPagesDownloadAndLinkToAnotherAppAskOnCardsOfTheirOwn() async throws {
        let fixture = Fixture()
        let opened = await fixture.call("open_tab", ["url": "https://docs.example/files"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(fixture.state.handles.tabs.id(for: handle))
        let file = URL(string: "https://docs.example/files/report.pdf?token=1")!
        // P6 refuses the download until the user answers.
        // Allow Once lets that address download once.
        // The tab asks for it again.
        #expect(!fixture.toolHost.tab(tabID, mayDownload: file, state: fixture.state))
        fixture.host.report(.downloadAsked(file), in: tabID)
        let download = try await fixture.waitForCard()
        #expect(download.kind == .download && download.rules == [.p6] && !download.isSensitive && download.offers == [.allowOnce, .allowDownloadsFromSite, .deny])
        #expect(download.exactText == file.absoluteString && download.action == "Download \u{201C}report.pdf\u{201D} from docs.example in \(handle)")
        await fixture.toolHost.approvals.answer(download.id, with: .allowOnce)
        try await waitUntil { fixture.host.navigations.contains(.load(file)) }
        #expect(fixture.toolHost.tab(tabID, mayDownload: file, state: fixture.state))
        #expect(!fixture.toolHost.tab(tabID, mayDownload: file, state: fixture.state))
        // Allow Downloads from This Site covers the next download from it.
        // While a download card waits, the page's further downloads each get a card of their own, and the site's allowance answers them all.
        fixture.host.report(.downloadAsked(file), in: tabID)
        let waiting = try await fixture.waitForCard()
        for number in 1 ... 3 { fixture.host.report(.downloadAsked(URL(string: "https://docs.example/files/file?n=\(number)")!), in: tabID) }
        try await waitUntil { fixture.toolHost.approvals.pending.count == 4 }
        // The agent hears of each card and of each answer.
        let downloads = await fixture.call("list_tabs")
        #expect(downloads.text.contains("which waits for the user in Arch (P6)") && downloads.text.contains("The user allowed the download in \(handle). It starts again."))
        await fixture.toolHost.approvals.answer(waiting.id, with: .allowDownloadsFromSite)
        #expect(fixture.toolHost.approvals.pending.isEmpty)
        try await waitUntil { fixture.state.downloadSites.contains("docs.example") }
        #expect(fixture.toolHost.tab(tabID, mayDownload: URL(string: "https://docs.example/other.zip")!, state: fixture.state))
        #expect(!fixture.toolHost.tab(tabID, mayDownload: URL(string: "https://elsewhere.example/other.zip")!, state: fixture.state))
        // P11 shows a sensitive card naming the app.
        // The link opens only after Allow.
        let mail = URL(string: "mailto:dana@example.org")!
        fixture.host.report(.externalAppAsked(mail), in: tabID)
        // Each request gets its own card; answering one does not answer the other.
        fixture.host.report(.externalAppAsked(mail), in: tabID)
        let external = try await fixture.waitForCard()
        #expect(fixture.toolHost.approvals.pending.count == 2)
        let repeated = try #require(fixture.toolHost.approvals.pending.first { $0.id != external.id })
        #expect(external.kind == .externalApp("Mail") && external.isSensitive && external.needsAuthentication)
        #expect(external.offers == [.allowOnce, .deny, .denyAndStop, .takeOver])
        #expect(fixture.host.openedExternally.isEmpty)
        await fixture.toolHost.approvals.answer(external.id, with: .allowOnce)
        try await waitUntil { fixture.host.openedExternally == [mail] }
        #expect(fixture.toolHost.approvals.isPending(repeated.id))
        #expect(await fixture.toolHost.approvals.answer(repeated.id, with: .deny))
        #expect(fixture.toolHost.approvals.pending.isEmpty)
        // Never the full addresses.
        let events = await fixture.call("list_tabs")
        #expect(events.text.contains("The user opened the link from \(handle) in Mail."))
        #expect(Self.events(of: events).filter { $0["kind"] == "externalAppAsked" }.count == 2)
        #expect(!events.text.contains("token=1") && !events.text.contains("dana@example.org") && !downloads.text.contains("token=1"))
        // Deny and Stop stops the client, as on other sensitive cards.
        // The host is a value, so this copy reports with its own stop.
        var stopped: [UUID] = []
        var toolHost = fixture.toolHost
        toolHost.stopClient = { stopped.append($0) }
        toolHost.tab(tabID, of: fixture.grant.id, didReport: .externalAppAsked(mail), state: fixture.state)
        let again = try await fixture.waitForCard()
        await fixture.toolHost.approvals.answer(again.id, with: .denyAndStop)
        try await waitUntil { !stopped.isEmpty }
        #expect(stopped == [again.ownerID] && fixture.host.openedExternally == [mail])
    }

    /// The events of a result as JSON objects.
    private static func events(of result: AgentToolResult) -> [AgentJSON] {
        guard case .array(let events)? = result.structured?["events"] else { return [] }
        return events
    }

    @Test func aPagesFileChooserAsksOnACardBeforeAnyPanelAndTheAgentLearnsOnlyHowMany() async throws {
        let fixture = Fixture()
        let opened = await fixture.call("open_tab", ["url": "https://docs.example/upload"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(fixture.state.handles.tabs.id(for: handle))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let page = URL(string: "https://docs.example/")
        let request = EngineFileChooserRequest(mode: .openFiles, acceptedTypes: ["image/*", ".pdf"], origin: URL(string: "https://upload.example/frame"), pageOrigin: page)
        let asker = "\u{201C}upload.example\u{201D} in \u{201C}docs.example\u{201D}"
        let picked = [URL(fileURLWithPath: "/Users/someone/Private/scan-2026.pdf"), URL(fileURLWithPath: "/Users/someone/Private/photo.png")]

        // A card comes before any panel.
        // Like Arch's panel, it names who asks from the request's origins, never the tab's address.
        // It names what the page asks for and its types.
        // The card is not sensitive in any mode.
        let panel = FakeChooserPanel()
        fixture.host.chooseFiles(request, asker: asker, in: tabID, panel: panel)
        let card = try await fixture.waitForCard()
        #expect(panel.windows.isEmpty && panel.received.isEmpty)
        #expect(card.kind == .fileChooser && card.rules == [.p7] && !card.isSensitive && !card.needsAuthentication && card.offers == [.allowOnce, .deny, .denyAndStop])
        #expect(card.action == "Choose files for \(asker) (\(handle))" && card.site == "upload.example" && card.tabID == tabID && card.tabHandle == handle)
        #expect(card.exactText == nil && card.exactTextNote == "The page accepts image/*, .pdf. You pick in Arch's panel. The agent learns only how many items you chose.")
        // The card shows its note in the language Arch runs in, English in the tests.
        #expect(card.displayExactTextNote == card.exactTextNote)
        // Another chooser while the card waits gets no file and no card of its own.
        let second = FakeChooserPanel()
        fixture.host.chooseFiles(request, asker: asker, in: tabID, panel: second)
        #expect(second.received == [nil] && second.windows.isEmpty && fixture.toolHost.approvals.pending.count == 1)
        // Allow Once opens Arch's panel on the window of the card the user answered.
        // The page receives only the files the user picked there.
        #expect(await fixture.toolHost.approvals.answer(card.id, with: .allowOnce, in: window))
        #expect(panel.windows == [window] && panel.received.isEmpty)
        // Each tab allows one chooser at a time.
        // Another chooser while Arch's panel shows gets no file or card.
        let during = FakeChooserPanel()
        fixture.host.chooseFiles(request, asker: asker, in: tabID, panel: during)
        #expect(during.received == [nil] && during.windows.isEmpty && fixture.toolHost.approvals.pending.isEmpty)
        panel.pick(picked + [URL(string: "https://elsewhere.example/a.png")!])
        #expect(panel.received == [picked])
        let first = await fixture.call("list_tabs")
        #expect(first.text.contains("A page in \(handle) asks for files, which waits for the user in Arch (P7)."))
        #expect(first.text.contains("A page in \(handle) opened another file chooser while one waits for the user, so Arch gave it no file."))
        #expect(first.text.contains("The user chose 2 files for the page in \(handle) (P7)."))
        let ended = try #require(Self.events(of: first).first { $0["kind"] == "fileChooserEnded" })
        #expect(ended["chosen"] == 2 && ended["asks"] == "files" && ended["rule"] == "P7")

        // Deny gives the page no file and opens no panel.
        let denied = FakeChooserPanel()
        fixture.host.chooseFiles(EngineFileChooserRequest(mode: .openFile, pageOrigin: page), asker: "a page on \u{201C}docs.example\u{201D}", in: tabID, panel: denied)
        let deniedCard = try await fixture.waitForCard()
        #expect(deniedCard.action == "Choose a file for a page on \u{201C}docs.example\u{201D} (\(handle))")
        #expect(deniedCard.exactTextNote == "Arch has no file types from the page, so the panel offers every file. You pick in Arch's panel. The agent learns only how many items you chose.")
        #expect(deniedCard.displayExactTextNote == deniedCard.exactTextNote)
        await fixture.toolHost.approvals.answer(deniedCard.id, with: .deny, in: window)
        #expect(denied.windows.isEmpty && denied.received == [nil])
        // Cancel in the panel gives the page no file.
        // The agent hears that the user canceled.
        let cancelled = FakeChooserPanel()
        fixture.host.chooseFiles(EngineFileChooserRequest(mode: .openFolder, pageOrigin: page), asker: "a page on \u{201C}docs.example\u{201D}", in: tabID, panel: cancelled)
        let folderCard = try await fixture.waitForCard()
        #expect(folderCard.action == "Choose a folder for a page on \u{201C}docs.example\u{201D} (\(handle))")
        #expect(folderCard.exactTextNote == "The page receives every file in the folder. You pick in Arch's panel. The agent learns only how many items you chose.")
        #expect(folderCard.displayExactTextNote == folderCard.exactTextNote)
        await fixture.toolHost.approvals.answer(folderCard.id, with: .allowOnce, in: window)
        cancelled.pick(nil)
        #expect(cancelled.windows == [window] && cancelled.received == [nil])
        // A save chooser shows the name the page suggests on one line.
        // It doubles the closing quote.
        // It replaces control characters and separators with spaces.
        // It drops format characters, such as a bidirectional override.
        let saving = FakeChooserPanel()
        fixture.host.chooseFiles(EngineFileChooserRequest(mode: .save, suggestedName: "report\u{201D}\r2\u{202E}.pdf\u{2028}", pageOrigin: page), asker: "a page on \u{201C}docs.example\u{201D}", in: tabID,
                                 panel: saving)
        let saveCard = try await fixture.waitForCard()
        #expect(saveCard.action == "Choose where a page on \u{201C}docs.example\u{201D} saves a file (\(handle))")
        #expect(saveCard.exactTextNote?.hasPrefix("The page suggests the name \u{201C}report\u{201D}\u{201D} 2.pdf\u{201D}. ") == true, "\(saveCard.exactTextNote ?? "")")
        // If neither the card's window nor a front main window exists, the page gets no file.
        // The agent hears that no window could show the panel.
        await fixture.toolHost.approvals.answer(saveCard.id, with: .allowOnce)
        #expect(saving.windows.isEmpty && saving.received == [nil])
        // Without the card's window, the panel opens on the front main window.
        let front = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        fixture.host.sheetWindow = front
        let fallback = FakeChooserPanel()
        fixture.host.chooseFiles(EngineFileChooserRequest(mode: .openFile, pageOrigin: page), asker: "a page on \u{201C}docs.example\u{201D}", in: tabID, panel: fallback)
        await fixture.toolHost.approvals.answer(try await fixture.waitForCard().id, with: .allowOnce)
        #expect(fallback.windows == [front] && fallback.received.isEmpty)
        fallback.pick([picked[0]])
        #expect(fallback.received == [[picked[0]]])
        fixture.host.sheetWindow = nil
        let second2 = await fixture.call("list_tabs")
        #expect(second2.text.contains("The user did not allow the file chooser in \(handle), so the page received no file (P7)."))
        #expect(second2.text.contains("The user cancelled the file chooser in \(handle), so the page received no file (P7)."))
        #expect(second2.text.contains("The user allowed the file chooser in \(handle), but no window could show Arch's panel, so the page received no file (P7)."))
        #expect(second2.text.contains("The user chose 1 file for the page in \(handle) (P7)."))
        #expect(Self.events(of: second2).contains { $0["kind"] == "fileChooserEnded" && $0["chosen"] == 0 && $0["asks"] == "folder" })

        // The card's timeout gives the page no file and opens no panel.
        var quick = fixture.toolHost
        quick.approvalWindow = 0.2
        let late = FakeChooserPanel()
        let lateChooser = AgentFileChooser(request: request, asker: asker, present: late.present, answer: { late.received.append($0) })
        quick.askAboutFileChooser(lateChooser, in: tabID, of: fixture.grant.id, state: fixture.state, client: AgentToolClient(grant: fixture.grant))
        try await waitUntil { !late.received.isEmpty }
        #expect(late.received == [nil] && late.windows.isEmpty && fixture.toolHost.approvals.pending.isEmpty)
        // Loading the document or changing its address, as by `pushState`, leaves the card waiting.
        // `Browsing` ends the chooser and its card once the tab commits another document.
        let moved = FakeChooserPanel()
        fixture.host.chooseFiles(request, asker: asker, in: tabID, panel: moved)
        let movedCard = try await fixture.waitForCard()
        fixture.host.report(.addressChanged(URL(string: "https://docs.example/upload/step-2")), in: tabID)
        fixture.host.report(.loaded(url: URL(string: "https://docs.example/upload/step-2"), title: "Upload"), in: tabID)
        #expect(fixture.toolHost.approvals.isPending(movedCard.id) && moved.received.isEmpty)
        await fixture.toolHost.approvals.answer(movedCard.id, with: .deny)
        #expect(moved.received == [nil] && moved.windows.isEmpty)
        // Browsing ends a chooser whose page moved on or whose tab closed.
        // It removes a waiting card.
        // It closes an open panel with Cancel.
        // The agent hears that the chooser ended before the user chose.
        let closing = FakeChooserPanel()
        let closingChooser = try #require(fixture.host.chooseFiles(request, asker: asker, in: tabID, panel: closing))
        let closingCard = try await fixture.waitForCard()
        closingChooser.end()
        #expect(closing.received == [nil] && !fixture.toolHost.approvals.isPending(closingCard.id))
        let showing = FakeChooserPanel()
        let showingChooser = try #require(fixture.host.chooseFiles(request, asker: asker, in: tabID, panel: showing))
        await fixture.toolHost.approvals.answer(try await fixture.waitForCard().id, with: .allowOnce, in: window)
        #expect(showingChooser.showsPanel)
        showingChooser.end()
        showing.pick(picked)
        #expect(showing.closed == 1 && showing.received == [nil] && !showingChooser.showsPanel && showingChooser.hasEnded)
        let third = await fixture.call("list_tabs")
        #expect(third.text.contains("The file chooser in \(handle) ended before the user chose, so the page received no file (P7)."))
        #expect(third.text.contains("The file chooser in \(handle) ended without the user's answer, so the page received no file (P7)."))
        #expect(Self.events(of: third).contains { $0["kind"] == "fileChooserEnded" && $0["chosen"] == .null })

        // Deny and Stop stops the client.
        // Stop, as in Stop All Agents, ends the card with no file.
        var stopped: [UUID] = []
        var stopping = fixture.toolHost
        stopping.stopClient = { stopped.append($0) }
        let stoppedPanel = FakeChooserPanel()
        stopping.askAboutFileChooser(AgentFileChooser(request: request, asker: asker, present: stoppedPanel.present, answer: { stoppedPanel.received.append($0) }),
                                     in: tabID, of: fixture.grant.id, state: fixture.state, client: AgentToolClient(grant: fixture.grant))
        await fixture.toolHost.approvals.answer(try await fixture.waitForCard().id, with: .denyAndStop, in: window)
        #expect(stopped == [fixture.grant.id] && stoppedPanel.received == [nil] && stoppedPanel.windows.isEmpty)
        let ending = FakeChooserPanel()
        fixture.host.chooseFiles(request, asker: asker, in: tabID, panel: ending)
        _ = try await fixture.waitForCard()
        fixture.toolHost.approvals.end(owner: fixture.grant.id, because: "Stop All Agents.")
        #expect(ending.received == [nil] && ending.windows.isEmpty)

        // No result names a file or a path.
        // No tool but the file tools of in-app sessions and save_page, which saves a page where the agent says, takes one, and a chooser's result never feeds them; set_cookie's path is a cookie's address path, not a file's.
        for result in [first, second2, third] {
            let json = String(describing: result.structured)
            for name in ["scan-2026", "photo.png", "/Users/someone", "Private", "elsewhere.example", "report"] {
                #expect(!result.text.contains(name) && !json.contains(name), "\(name)")
            }
        }
        // export_cookies and import_cookies write and read a cookie file the agent names, and save_page writes the page to a file, as the file tools do.
        for tool in AgentToolCatalog.tools where !["list_files", "read_file", "write_file", "install_plugin", "export_cookies", "import_cookies", "save_page"].contains(tool.name) {
            let fileNames: Set = ["set_cookie", "set_persona_cookie", "delete_persona_cookies"].contains(tool.name) ? ["file", "files", "filename"] : ["path", "file", "files", "filename"]
            #expect(!tool.parameters.contains { fileNames.contains($0.name) }, "\(tool.name)")
        }
    }

    /// Act in Agent Tabs and Always Allow open a page's link to another app with no P11 card, and the agent hears that Arch opened it.
    @Test func aLinkToAnotherAppOpensWithoutACardWhereTheModeActs() async throws {
        for level in [AgentAccessLevel.actInAgentTabs, .alwaysAllow] {
            let fixture = Fixture(level: level)
            let opened = await fixture.call("open_tab", ["url": "https://docs.example/files"])
            let handle = try #require(opened.structured?["tab"]?.stringValue)
            let tabID = try #require(fixture.state.handles.tabs.id(for: handle))
            let mail = URL(string: "mailto:dana@example.org")!
            fixture.host.report(.externalAppAsked(mail), in: tabID)
            try await waitUntil { fixture.host.openedExternally == [mail] }
            #expect(fixture.toolHost.approvals.pending.isEmpty, "\(level)")
            let events = await fixture.call("list_tabs")
            #expect(events.text.contains("Arch opened the link from \(handle) in Mail, as the session's mode allows."), "\(level)")
            #expect(!events.text.contains("dana@example.org"))
        }
    }

    /// An outside client's grant reaches Arch's file tools as its level allows: Read Only reads files and refuses writes, and Always Allow writes without a card.
    @Test func anOutsideClientsFileToolsFollowItsGrant() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-grant-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: file) }
        let reading = Fixture(level: .readOnly)
        #expect(await reading.call("list_files", ["path": .string(FileManager.default.temporaryDirectory.path)]).status == .ok)
        #expect(await reading.call("write_file", ["path": .string(file.path), "text": "x"]).code == AgentPolicy.readOnlyCode)
        let acting = Fixture(level: .alwaysAllow)
        #expect(await acting.call("write_file", ["path": .string(file.path), "text": "x"]).status == .ok)
        #expect(acting.toolHost.approvals.pending.isEmpty)
        #expect(await acting.call("read_file", ["path": .string(file.path)]).text.contains("x"))
    }

    /// wait_for with file_chooser ends when the user picks in Arch's panel, and times out while the chooser still waits.
    @Test func waitForEndsWhenTheUserPicksFiles() async throws {
        let fixture = Fixture()
        let opened = await fixture.call("open_tab", ["url": "https://docs.example/upload"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(fixture.state.handles.tabs.id(for: handle))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let panel = FakeChooserPanel()
        fixture.host.chooseFiles(EngineFileChooserRequest(mode: .openFile, pageOrigin: URL(string: "https://docs.example/")), asker: "", in: tabID, panel: panel)
        let card = try await fixture.waitForCard()
        #expect(await fixture.call("wait_for", ["tab": .string(handle), "file_chooser": true, "timeout_ms": 200]).status == .timeout)
        #expect(await fixture.toolHost.approvals.answer(card.id, with: .allowOnce, in: window))
        // A limit far past the test's run, so that only the pick ends the wait.
        let waiting = Task { await fixture.call("wait_for", ["tab": .string(handle), "file_chooser": true, "timeout_ms": 600_000]) }
        // The pick comes once the panel is open and the call has started: its task, queued when the call was listed, runs to its wait before this task's next turn on the main actor. No time limit applies.
        while panel.windows.isEmpty || fixture.state.runningCalls.isEmpty { await Task.yield() }
        await Task.yield()
        panel.pick([URL(fileURLWithPath: "/Users/someone/report.pdf")])
        let waited = await waiting.value
        #expect(waited.status == .ok && waited.structured?["met"] == true)
        #expect(Self.events(of: waited).contains { $0["kind"] == "fileChooserEnded" && $0["chosen"] == 1 })
        #expect(await fixture.call("wait_for", ["tab": .string(handle), "file_chooser": false]).code == "invalidArguments")
    }

    /// Act in Agent Tabs and Always Allow leave a page's file chooser to the agent: no card, an event that names choose_files, and the page receives the files the agent names.
    @Test func theAgentAnswersAFileChooserWhereTheModeActs() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("arch-choose-\(UUID().uuidString).txt")
        try Data("receipt".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        for level in [AgentAccessLevel.actInAgentTabs, .alwaysAllow] {
            let fixture = Fixture(level: level)
            let opened = await fixture.call("open_tab", ["url": "https://docs.example/upload"])
            let handle = try #require(opened.structured?["tab"]?.stringValue)
            let tabID = try #require(fixture.state.handles.tabs.id(for: handle))
            #expect(await fixture.call("choose_files", ["tab": .string(handle), "paths": [.string(file.path)]]).code == "noFileChooser")
            let panel = FakeChooserPanel()
            fixture.host.chooseFiles(EngineFileChooserRequest(mode: .openFile, acceptedTypes: [".txt"], pageOrigin: URL(string: "https://docs.example/")), asker: "", in: tabID, panel: panel)
            #expect(fixture.toolHost.approvals.pending.isEmpty, "\(level)")
            let events = await fixture.call("list_tabs")
            #expect(events.text.contains("Answer it with choose_files"), "\(level)")
            #expect(await fixture.call("choose_files", ["tab": .string(handle), "paths": ["/no/such/file"]]).code == "fileNotFound")
            let chosen = await fixture.call("choose_files", ["tab": .string(handle), "paths": [.string(file.path), .string(file.path)]])
            #expect(chosen.status == .ok && chosen.structured?["received"] == 1, "\(level)")
            #expect(panel.received == [[file]] && panel.windows.isEmpty, "\(level)")
        }
        // Ask Before Acting keeps the card, and the agent cannot answer for the user.
        let asking = Fixture(level: .askBeforeActing)
        let opened = await asking.call("open_tab", ["url": "https://docs.example/upload"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(asking.state.handles.tabs.id(for: handle))
        asking.host.chooseFiles(EngineFileChooserRequest(mode: .openFile, pageOrigin: URL(string: "https://docs.example/")), asker: "", in: tabID, panel: FakeChooserPanel())
        _ = try await asking.waitForCard()
        #expect(await asking.call("choose_files", ["tab": .string(handle), "paths": [.string(file.path)]]).code == "userChooses")
    }

    @Test func aFileChooserAsksInAskBeforeActingAndNotInReadOnlyForAnotherClientsTabOrADenyingSession() async throws {
        let request = EngineFileChooserRequest(mode: .openFile, pageOrigin: URL(string: "https://docs.example/"))
        // Read Only refuses the chooser: the page gets no file, and no card asks.
        let readOnly = Fixture(level: .readOnly)
        let readOnlyTab = try #require(await readOnly.call("open_tab", ["url": "https://docs.example/upload"]).structured?["tab"]?.stringValue)
        let readOnlyID = try #require(readOnly.state.handles.tabs.id(for: readOnlyTab))
        let none = FakeChooserPanel()
        readOnly.toolHost.askAboutFileChooser(AgentFileChooser(request: request, asker: "", present: none.present, answer: { none.received.append($0) }),
                                              in: readOnlyID, of: readOnly.grant.id, state: readOnly.state, client: AgentToolClient(grant: readOnly.grant))
        #expect(none.received == [nil] && readOnly.toolHost.approvals.pending.isEmpty)
        let fixture = Fixture(level: .askBeforeActing)
        let opened = await fixture.call("open_tab", ["url": "https://docs.example/upload"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(fixture.state.handles.tabs.id(for: handle))
        // Ask Before Acting asks, whatever started the chooser.
        let panel = FakeChooserPanel()
        fixture.host.chooseFiles(request, asker: "a page on \u{201C}docs.example\u{201D}", in: tabID, panel: panel)
        let card = try await fixture.waitForCard()
        #expect(card.rules == [.p7] && panel.received.isEmpty)
        await fixture.toolHost.approvals.answer(card.id, with: .deny)
        // A tab that is not the owner's, and a session started with approvals denied, give the page no file without a card.
        let other = FakeChooserPanel()
        fixture.toolHost.askAboutFileChooser(AgentFileChooser(request: request, asker: "", present: other.present, answer: { other.received.append($0) }),
                                             in: tabID, of: UUID(), state: fixture.state, client: AgentToolClient(grant: fixture.grant))
        var denying = AgentToolClient(grant: fixture.grant)
        denying.deniesApprovals = true
        let refused = FakeChooserPanel()
        fixture.toolHost.askAboutFileChooser(AgentFileChooser(request: request, asker: "", present: refused.present, answer: { refused.received.append($0) }),
                                             in: tabID, of: fixture.grant.id, state: fixture.state, client: denying)
        #expect(other.received == [nil] && refused.received == [nil] && fixture.toolHost.approvals.pending.isEmpty)
        #expect(await fixture.call("list_tabs").text.contains("Arch gave the page in t1 no file: this task was started with approvals denied."))
    }

    @Test func aRequestedApprovalEndsWhenThePageChangesOnDenyAndStopAndOnAReply() async throws {
        // PageScriptTests tests actions in Ask Before Acting on the page script's fixtures.
        // Here, request_approval about a tab stands in for a card the page withdraws.
        let fixture = Fixture()
        fixture.toolHost.answerWait = 10
        let opened = await fixture.call("open_tab", ["url": "https://docs.example/guide"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        let tabID = try #require(fixture.state.handles.tabs.id(for: handle))
        async let approval = fixture.call("request_approval", ["summary": "Submit the form", "kind": "submit", "tab": .string(handle)])
        let card = try await fixture.waitForCard()
        // The tab's address changed when its document committed, and again when it finished loading.
        #expect(card.tabID == tabID && card.document == 2 && fixture.state.activity(of: tabID).documents == 1)
        // The page moves on to a document that commits and never finishes.
        // This removes the card.
        // The call is stale.
        let next = URL(string: "https://docs.example/other")!
        fixture.host.committingAddresses.insert(next)
        fixture.host.navigate(tabID, .load(next))
        #expect(await approval.status == .stale)
        #expect(fixture.state.activity(of: tabID).documents == 1)
        // Deny and Stop stops the client.
        var stopped: [UUID] = []
        fixture.toolHost.stopClient = { stopped.append($0) }
        async let second = fixture.call("request_approval", ["summary": "Delete the draft", "kind": "delete", "tab": .string(handle)])
        await fixture.toolHost.approvals.answer(try await fixture.waitForCard().id, with: .denyAndStop)
        #expect(await second.status == .denied && stopped == [fixture.grant.id])
        // A reply is the user's instruction.
        async let third = fixture.call("request_approval", ["summary": "Buy the blue one", "kind": "purchase"])
        await fixture.toolHost.approvals.answer(try await fixture.waitForCard().id, with: .reply("Buy the red one"))
        let replied = await third
        #expect(replied.status == .ok && replied.structured?["decision"] == "instruction" && replied.structured?["reply"] == "Buy the red one")
    }

    @Test func aWaitingApprovalRecordsADenialWhenItsCallerEndsFirst() async throws {
        let fixture = Fixture()
        let call = AgentToolCall(name: "request_approval", arguments: ["summary": "Send it", "kind": "send"])
        var waiting: Task<AgentToolHost.Outcome, Never>?
        fixture.toolHost.approvals.didAdd = { _ in waiting?.cancel() }
        waiting = Task { await fixture.toolHost.run(call, for: fixture.grant, state: fixture.state) }

        let task = try #require(waiting)
        let outcome = await task.value
        #expect(outcome.result.status == .denied && outcome.result.code == "ended")
        #expect(outcome.decision == .denied)
        try await waitUntil { fixture.toolHost.approvals.pending.isEmpty && fixture.state.runningCalls.isEmpty }
    }

    // MARK: Through the service

    /// An outside client's hand_to_user never uses the agent panel: the tab shows in a small window, Agent Panel counting as Small Window, or in the main window, as Settings says, comes forward with the focus, and the card shows on it.
    @Test func anOutsideHandOffShowsOnTheFocusedTabAndNeverInThePanel() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.host.handsAgentTabs = true
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .actInAgentTabs, duration: .day)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let opened = try await client.callTool("open_tab", ["url": "https://appleid.example/sign-in"])
        let handle = try #require(opened.structured?["tab"]?.stringValue)
        #expect(service.settings.handOffPlace == .agentPanel)
        var expectedPlaces: [AgentHandOffPlace] = []
        for (setting, place) in [(AgentHandOffPlace.smallWindow, AgentHandOffPlace.smallWindow), (.agentPanel, .smallWindow), (.mainWindow, .mainWindow)] {
            service.setHandOffPlace(setting)
            let shownBefore = harness.host.shownTabIDs.count
            let call = Task { try await client.callTool("hand_to_user", ["tab": .string(handle), "reason": "sign_in", "message": "Sign in with your account."]) }
            try await waitUntil { !service.approvals.pending.isEmpty }
            let card = try #require(service.approvals.pending.first)
            let tabID = try #require(card.tabID)
            if place != .mainWindow { expectedPlaces.append(place) }
            #expect(harness.host.handedTabs.map(\.place) == expectedPlaces, "\(setting)")
            #expect((harness.host.shownTabIDs.count > shownBefore) == (place == .mainWindow), "\(setting)")
            #expect(harness.host.focusedTabIDs.last == tabID && harness.host.shownOutsideCards.last == card.id, "\(setting)")
            #expect(service.isOutsideCall(card) && service.outsideCards.map(\.id) == [card.id], "\(setting)")
            #expect(await service.approvals.answer(card.id, with: .done("")))
            #expect(try await call.value.status == .ok)
        }
        #expect(harness.host.focusedTabIDs.count == 3 && harness.host.returnedTabIDs.count == 2)
        #expect(AgentToolHost.handOffPlace(.agentPanel, isOutsideCall: false) == .agentPanel && AgentToolHost.handOffPlace(.agentPanel, isOutsideCall: true) == .smallWindow)
    }

    @Test func stopAllAgentsRevocationTheClientLeavingAndQuitDenyWaitingCards() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, duration: .day)]

        // Stop All Agents ends the waiting card.
        // Its client's connection closes.
        // The grant stays.
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        _ = try await client.callTool("session_info")
        let grant = try #require(service.grants.first)
        let waiting = Task { try? await client.callTool("request_approval", ["summary": "Post the comment", "kind": "send"]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let first = try #require(service.approvals.pending.first)
        // The card shows on its tab or window, never in the agent panel, whose client panel only records the client.
        #expect(harness.host.shownOutsideCards == [first.id] && service.outsideCards.map(\.id) == [first.id])
        #expect(service.panel.owners[grant.id] == AgentPanelOwner(name: "agent in Agent", access: "Ask Before Acting", place: "Default / Home"))
        service.stopAllAgents()
        #expect(service.approvals.outcomes[first.id] == .ended("The user stopped all agents in Arch."))
        _ = await waiting.value
        #expect(service.grants.map(\.id) == [grant.id])

        // The client leaving ends its connection's cards.
        // It stops waiting for the answer.
        // Its connection closes.
        var leaving: TestClient? = try TestClient(harness.location)
        _ = try await leaving?.hello()
        _ = try? await leaving?.callTool("request_approval", ["summary": "Send it", "kind": "send"], timeout: 0.5)
        let second = try #require(service.approvals.pending.first)
        leaving = nil
        try await waitUntil { service.approvals.outcomes[second.id] != nil }
        #expect(service.approvals.outcomes[second.id] == .ended("The client left before the user answered."))

        // Revocation ends the grant's cards.
        let third = try TestClient(harness.location)
        _ = try await third.hello()
        let revoked = Task { try? await third.callTool("request_approval", ["summary": "Delete it", "kind": "delete"]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let card = try #require(service.approvals.pending.first)
        service.revoke(grant.id)
        #expect(service.approvals.outcomes[card.id] == .ended("The user revoked this client's access in Arch."))
        _ = await revoked.value

        // Quit ends whatever still waits, such as a card a page's download opened.
        let pageCard = AgentApproval(ownerID: grant.id, clientName: "agent", isOutsideClient: true, kind: .download, isSensitive: false, offers: [.allowOnce, .deny], action: "Download",
                                     createdAt: Date(), deadline: Date().addingTimeInterval(60))
        let quitting = Task { await service.approvals.request(pageCard) }
        try await waitUntil { service.approvals.isPending(pageCard.id) }
        service.stop()
        #expect(await quitting.value == .ended("Arch quit."))
        // The service records each ended call before the harness goes.
        try await waitUntil { service.activity.entries.filter { $0.tool == "request_approval" }.count == 3 }
        #expect(service.activity.entries.filter { $0.tool == "request_approval" }.allSatisfy { $0.decision == .denied && $0.outcome == "denied" })
    }

    @Test func aClientsToolsCancelEndsTheCallAsCancelledWithdrawsItsCardOrLeavesTheSheetOpenAndFreesItsSlot() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.holdsAnswers = true
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, duration: .day)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let connection = client.connection
        /// The answer to the call with this ID, past the progress and list notifications.
        func answer(to id: Int) async throws -> AgentJSON? {
            try await Task.detached {
                while true {
                    if case .result(.number(id), let result) = try connection.receive(timeout: 5) { return result }
                }
            }.value
        }
        func cancelled(_ result: AgentJSON?) -> Bool {
            guard let result = try? result?.decode(as: AgentToolResult.self) else { return false }
            return result.status == .error && result.code == "cancelled"
        }

        // A call that waits on the grant sheet stops waiting.
        // The sheet stays open for the client's next call.
        try connection.send(.request(id: .number(41), method: "tools/call", params: AgentToolCall(name: "session_info").params))
        try await waitUntil { harness.prompt.requests.count == 1 }
        try connection.send(.notification(method: "tools/cancel", params: AgentToolCancel(call: 41).params))
        #expect(cancelled(try await answer(to: 41)))
        let next = Task { try await client.callTool("session_info") }
        harness.prompt.release()
        #expect(try await next.value.status == .ok)
        #expect(harness.prompt.requests.count == 1)
        // The canceled call ran nothing once the user allowed the client.
        try await waitUntil { service.activity.entries.contains { $0.tool == "session_info" } }
        #expect(service.activity.entries.filter { $0.tool == "session_info" }.count == 1)

        // Canceling a call that waits on its card withdraws the card.
        // This frees the slot, so the connection's fifth call runs while three others wait.
        for id in 42 ... 45 {
            try connection.send(.request(id: .number(id), method: "tools/call", params: AgentToolCall(name: "request_approval", arguments: ["summary": .string("Send reply \(id)"), "kind": "send"]).params))
        }
        try await waitUntil { service.approvals.pending.count == 4 }
        let card = try #require(service.approvals.pending.first { $0.agentSays == "Send reply 42" })
        try connection.send(.notification(method: "tools/cancel", params: AgentToolCancel(call: 42).params))
        #expect(cancelled(try await answer(to: 42)))
        #expect(service.approvals.outcomes[card.id] == .ended("The client cancelled the call."))
        #expect(service.approvals.pending.count == 3)
        #expect(try await client.callTool("list_tabs").status == .ok)
        // Canceling a call that has ended or never ran has no effect.
        try connection.send(.notification(method: "tools/cancel", params: AgentToolCancel(call: 42).params))
        try connection.send(.notification(method: "tools/cancel", params: AgentToolCancel(call: 99).params))
        #expect(service.approvals.pending.count == 3)
        service.stopAllAgents()
    }

    @Test func aClientsToolsCancelOfApprovalWaitWithdrawsTheCardOfTheCallItWaitsOn() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.answerWait = 1
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, duration: .day)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let connection = client.connection
        let first = try await client.callTool("request_approval", ["summary": "Send the reply", "kind": "send"])
        #expect(first.status == .approvalPending && first.approval == "a1")
        let card = try #require(service.approvals.pending.first)
        // The agent waits on a1, and the user interrupts that wait in the client.
        try connection.send(.request(id: .number(50), method: "tools/call", params: AgentToolCall(name: "approval_wait", arguments: ["approval": "a1"]).params))
        try connection.send(.notification(method: "tools/cancel", params: AgentToolCancel(call: 50).params))
        let answer = try await Task.detached {
            while true {
                if case .result(.number(50), let result) = try connection.receive(timeout: 5) { return result }
            }
        }.value
        let cancelled = try answer.decode(as: AgentToolResult.self)
        #expect(cancelled.status == .error && cancelled.code == "cancelled")
        // Withdrawing the card makes a later Allow run nothing.
        // The call it waited on ends and records that outcome.
        #expect(service.approvals.outcomes[card.id] == .ended("The client cancelled the call."))
        #expect(service.approvals.pending.isEmpty)
        #expect(!(await service.approvals.answer(card.id, with: .allowOnce)))
        try await waitUntil { service.activity.entries.filter { $0.tool == "request_approval" }.count == 2 }
        #expect(service.activity.entries.last { $0.tool == "request_approval" }?.outcome != "ok")
    }

    @Test func aGrantAllowedAfterItsOnlyCallWasCancelledShowsItsClientConnected() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.holdsAnswers = true
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, duration: .day)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let connection = client.connection
        try connection.send(.request(id: .number(41), method: "tools/call", params: AgentToolCall(name: "session_info").params))
        try await waitUntil { harness.prompt.requests.count == 1 }
        try connection.send(.notification(method: "tools/cancel", params: AgentToolCancel(call: 41).params))
        _ = try await Task.detached {
            while true {
                if case .result(.number(41), _) = try connection.receive(timeout: 5) { return }
            }
        }.value
        // The user allows the client with no call left waiting.
        // The indicator and Settings show it as connected at once.
        harness.prompt.release()
        try await waitUntil { !service.grants.isEmpty }
        #expect(service.connectedGrantIDs == Set(service.grants.map(\.id)))
        #expect(service.isAnyAgentActing)
    }

    @Test func aCallThatGoesOnAfterApprovalPendingRecordsItsOwnEntryAndStep() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.answerWait = 0.3
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.defaultPersona.id), level: .askBeforeActing, duration: .day)]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let first = try await client.callTool("request_approval", ["summary": "Send the reply", "kind": "send"])
        #expect(first.status == .approvalPending)
        let grant = try #require(service.grants.first)
        let card = try #require(service.approvals.pending.first)
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        // The call records what it did when it ends, with the user's decision, whether or not the client asks for its result.
        try await waitUntil { service.activity.entries.contains { $0.tool == "request_approval" && $0.outcome == "ok" } }
        let entries = service.activity.entries.filter { $0.tool == "request_approval" }
        #expect(entries.map(\.decision) == [.pending, .approvedWithTouchID] && entries.map(\.outcome) == ["approvalPending", "ok"])
        #expect(service.panel.steps[grant.id]?.last?.sentence == "You approved: Send the reply")
        // approval_wait takes the result.
        // The log records it as a plain read.
        #expect(try await client.callTool("approval_wait", ["approval": "a1"]).status == .ok)
        try await waitUntil { service.activity.entries.contains { $0.tool == "approval_wait" } }
        #expect(service.activity.entries.last { $0.tool == "approval_wait" }?.decision == .auto)
        #expect(service.activity.entries.filter { $0.tool == "request_approval" }.count == 2 && service.panel.steps[grant.id]?.count == 1)
    }
}

/// Tests the click check on sensitive cards' Allow, Share, Done, and the grant sheet's Allow (docs/agents.md, Approval interface).
/// A click that another program of this user posts names that program as its source.
/// Arch reads the source from its running code.
/// Arch refuses it unless it is one of the system's programs that click for a person.
/// A click whose source is no process, Arch, or another user's process counts.
/// Only the click the button tracks counts.
/// An accessibility press or `performClick` never counts, whatever event came last.
@MainActor @Suite struct PointerCheckTests {
    @Test func clicksPostedByOtherProgramsAreRefusedByTheirRunningCode() {
        let me = getuid()
        let sources: [pid_t: AgentPointerCheck.Source] = [
            // Programs of this user: one Apple did not sign, whatever path it was started with, Apple's scripting hosts, and the system's own programs that click for a person.
            501: .init(userID: me, appleIdentifier: nil), 502: .init(userID: me, appleIdentifier: "com.apple.osascript"), 503: .init(userID: me, appleIdentifier: "com.apple.systemevents"),
            504: .init(userID: me, appleIdentifier: "com.apple.ScriptEditor2"), 505: .init(userID: me, appleIdentifier: "com.apple.automatorCLI"),
            510: .init(userID: me, appleIdentifier: "com.apple.universalcontrol"), 511: .init(userID: me, appleIdentifier: "com.apple.VoiceOver"),
            // Another user's processes, such as the window server's and the HID service's.
            520: .init(userID: 88, appleIdentifier: nil), 521: .init(userID: 0, appleIdentifier: nil),
        ]
        let read: (pid_t) -> AgentPointerCheck.Source? = { sources[$0] }
        for source in [501, 502, 503, 504, 505] as [pid_t] { #expect(AgentPointerCheck.isPostedByAnotherProgram(source: source, read: read), "\(source)") }
        for source in [510, 511, 520, 521] as [pid_t] { #expect(!AgentPointerCheck.isPostedByAnotherProgram(source: source, read: read), "\(source)") }
        // No source and Arch itself count.
        // An unreadable source, such as one that exited after it posted, does not count.
        #expect(!AgentPointerCheck.isPostedByAnotherProgram(source: 0, read: read))
        let anyProgram: (pid_t) -> AgentPointerCheck.Source? = { _ in .init(userID: me, appleIdentifier: nil) }
        #expect(!AgentPointerCheck.isPostedByAnotherProgram(source: getpid(), read: anyProgram))
        #expect(AgentPointerCheck.isPostedByAnotherProgram(source: 600, read: read))
    }

    @Test func theSystemsReaderReadsTheRunningCode() throws {
        // This test process belongs to this user.
        // Apple did not sign it.
        // A process of another user, launchd, gives its owner only.
        let own = try #require(AgentPointerCheck.readSource(getpid()))
        #expect(own.userID == getuid() && own.appleIdentifier == nil)
        #expect(AgentPointerCheck.readSource(1)?.userID == 0)
        #expect(AgentPointerCheck.readSource(pid_t(Int32.max)) == nil)
    }

    @Test func rejectedPointerAttemptsReportWithoutApproving() {
        var approved = 0
        var rejected = 0
        let button = AgentPointerButton(title: "Allow", requiresPointer: true, onRejected: { rejected += 1 }) { approved += 1 }
        let coordinator = button.makeCoordinator()
        let view = AgentPointerNSButton(title: "Allow", target: coordinator, action: #selector(AgentPointerButton.Coordinator.press(_:)))
        coordinator.press(view)
        coordinator.press(nil)
        #expect(approved == 0)
        #expect(rejected == 2)

        let cancel = AgentPointerButton(title: "Cancel", requiresPointer: false, onRejected: { rejected += 1 }) { approved += 1 }
        cancel.makeCoordinator().press(nil)
        #expect(approved == 1)
        #expect(rejected == 2)
    }

    @Test func onlyTheClickTheButtonTracksCounts() async throws {
        // The button reads the app's current event.
        // Regression check 76 covers its tracking loop, which takes events from the window server.
        _ = NSApplication.shared
        var pressed = 0
        let button = AgentPointerButton(title: "Allow", requiresPointer: true) { pressed += 1 }
        let coordinator = button.makeCoordinator()
        let view = AgentPointerNSButton(title: "Allow", target: coordinator, action: #selector(AgentPointerButton.Coordinator.press(_:)))
        // A window that never shows, which the events name.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(view)
        view.frame = NSRect(x: 20, y: 20, width: 100, height: 30)
        // An accessibility press and performClick send the action without a mouse-down the button tracks.
        // They therefore press nothing, whatever event the app handled last.
        // This includes a mouse-up from a real click elsewhere in Arch.
        view.performClick(nil)
        _ = view.accessibilityPerformPress()
        #expect(pressed == 0 && !view.isPressedByPointer)
        // A click counts only as the mouse-down the button tracks, in its window and within its bounds, with its mouse-up.
        let up = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: NSPoint(x: 50, y: 30), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        let down = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 50, y: 30), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let outside = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 190, y: 90), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let own: (pid_t) -> AgentPointerCheck.Source? = { _ in .init(userID: getuid(), appleIdentifier: nil) }
        #expect(AgentPointerCheck.isPointerClick(down: down, up: up, in: view, read: own))
        #expect(!AgentPointerCheck.isPointerClick(down: outside, up: up, in: view, read: own))
        #expect(!AgentPointerCheck.isPointerClick(down: nil, up: up, in: view, read: own))
        #expect(!AgentPointerCheck.isPointerClick(down: up, up: up, in: view, read: own))
        withExtendedLifetime(coordinator) {}
    }

    /// Of several hand-off cards on one tab, only the first shows the tab's page, which shows in one place (window rule 1); another tab's first card shows its own.
    @Test func onlyTheFirstHandOffCardOfATabShowsItsPage() {
        let tab = UUID(), other = UUID()
        func handOff(_ tabID: UUID) -> AgentApproval {
            AgentApproval(ownerID: UUID(), clientName: "agent", isOutsideClient: true, kind: .handToUser("sign_in"), isSensitive: false, offers: [.done(""), .cancel("")],
                          action: "The agent hands you t1 to sign in", tabID: tabID, tabHandle: "t1", createdAt: Date(), deadline: Date().addingTimeInterval(60))
        }
        let first = handOff(tab), second = handOff(tab), third = handOff(other)
        #expect(AgentPanel.firstHandOffs(in: [first, second, third]) == [first.id, third.id])
        #expect(AgentPanel.firstHandOffs(in: [second]) == [second.id])
    }

    /// A question card's keys: Return sends, Shift-Return adds a line, and Return with Option, Control, or Command stays the field's, while Caps Lock, the numeric pad, and the function key change nothing; ↑ and ↓ move within the rows, the first of them only highlights, Return chooses only a highlighted row, and 1 to 9 choose a row that exists.
    @Test func questionCardKeys() {
        #expect(AgentQuestionKeys.field(returnWith: []) == .send)
        #expect(AgentQuestionKeys.field(returnWith: [.capsLock]) == .send)
        #expect(AgentQuestionKeys.field(returnWith: [.numericPad, .function]) == .send)
        #expect(AgentQuestionKeys.field(returnWith: [.shift]) == .newline)
        #expect(AgentQuestionKeys.field(returnWith: [.shift, .capsLock]) == .newline)
        #expect(AgentQuestionKeys.field(returnWith: [.option]) == .pass)
        #expect(AgentQuestionKeys.field(returnWith: [.command, .shift]) == .pass)
        // Command-Return answers at once, as in the message field.
        #expect(AgentQuestionKeys.field(returnWith: [.command]) == .sendNow)
        #expect(AgentQuestionKeys.field(returnWith: [.command, .capsLock]) == .sendNow)
        #expect(AgentQuestionKeys.choiceAccepts([]) && AgentQuestionKeys.choiceAccepts([.numericPad, .function]) && AgentQuestionKeys.choiceAccepts([.capsLock]))
        #expect(!AgentQuestionKeys.choiceAccepts([.shift]) && !AgentQuestionKeys.choiceAccepts([.command]))

        #expect(AgentQuestionKeys.choice(.down, highlighted: nil, count: 3) == .highlight(0))
        #expect(AgentQuestionKeys.choice(.up, highlighted: nil, count: 3) == .highlight(0))
        #expect(AgentQuestionKeys.choice(.down, highlighted: 1, count: 3) == .highlight(2))
        #expect(AgentQuestionKeys.choice(.down, highlighted: 2, count: 3) == .highlight(2))
        #expect(AgentQuestionKeys.choice(.up, highlighted: 0, count: 3) == .highlight(0))
        #expect(AgentQuestionKeys.choice(.up, highlighted: 2, count: 3) == .highlight(1))
        #expect(AgentQuestionKeys.choice(.choose, highlighted: 1, count: 3) == .choose(1))
        // Before an arrow highlights a row, Return only highlights the first and chooses nothing.
        #expect(AgentQuestionKeys.choice(.choose, highlighted: nil, count: 3) == .highlight(0))
        #expect(AgentQuestionKeys.choice(.choose, highlighted: nil, count: 0) == .pass)
        #expect(AgentQuestionKeys.choice(.digit(3), highlighted: nil, count: 3) == .choose(2))
        #expect(AgentQuestionKeys.choice(.digit(4), highlighted: nil, count: 3) == .pass)
        #expect(AgentQuestionKeys.choice(.digit(0), highlighted: nil, count: 12) == .pass)
        #expect(AgentQuestionKeys.choice(.digit(9), highlighted: nil, count: 12) == .choose(8))
        #expect(AgentQuestionKeys.choice(.down, highlighted: nil, count: 0) == .pass)
    }

    /// A question card takes the focus only while its window is key: from no focused view, to its rows or field, and from the panel's own message field while it is empty and not composing, to its answer field, where keys typed on stay text; never from a field with text, one composing, any other text field such as the address field, empty or not, a page or another view, or a window in the background.
    @Test func aQuestionCardTakesTheFocusOnlyWhenNothingIsBeingTyped() {
        let empty = NSTextView(), typed = NSTextView(), composing = NSTextView()
        typed.string = "arch.example"
        composing.setMarkedText("\u{314E}", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(composing.hasMarkedText())
        let message = AgentMentionTextView(), messageTyped = AgentMentionTextView(), messageComposing = AgentMentionTextView()
        messageTyped.string = "1"
        messageComposing.setMarkedText("\u{314E}", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(AgentQuestionKeys.focusTarget(from: nil, windowIsKey: true) == .card && AgentQuestionKeys.focusTarget(from: NSWindow(), windowIsKey: true) == .card)
        // The same panel's empty message field, right after a message went: the answer field takes the focus, so that a digit typed on is text.
        #expect(AgentQuestionKeys.focusTarget(from: message, windowIsKey: true) == .answerField)
        #expect(AgentQuestionKeys.focusTarget(from: messageTyped, windowIsKey: true) == .none && AgentQuestionKeys.focusTarget(from: messageComposing, windowIsKey: true) == .none)
        // An empty field elsewhere, as the address field the user just clicked to type 127.0.0.1 in, keeps the focus.
        #expect(AgentQuestionKeys.focusTarget(from: empty, windowIsKey: true) == .none)
        #expect(AgentQuestionKeys.focusTarget(from: typed, windowIsKey: true) == .none && AgentQuestionKeys.focusTarget(from: composing, windowIsKey: true) == .none)
        #expect(AgentQuestionKeys.focusTarget(from: NSView(), windowIsKey: true) == .none)
        // After the panel's card before it was answered with the focus, the window's SwiftUI view, its content view, which held the rows' focus, gives it to the next card; without that, it keeps it. A page or another view in the window, a text field, or a field with text keeps it either way.
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let hosting = NSView(), page = NSView()
        window.contentView = hosting
        hosting.addSubview(page)
        #expect(AgentQuestionKeys.focusTarget(from: hosting, windowIsKey: true, panelHeldFocus: true) == .card)
        #expect(AgentQuestionKeys.focusTarget(from: hosting, windowIsKey: true, panelHeldFocus: false) == .none)
        #expect(AgentQuestionKeys.focusTarget(from: page, windowIsKey: true, panelHeldFocus: true) == .none)
        #expect(AgentQuestionKeys.focusTarget(from: empty, windowIsKey: true, panelHeldFocus: true) == .none)
        #expect(AgentQuestionKeys.focusTarget(from: messageTyped, windowIsKey: true, panelHeldFocus: true) == .none)
        #expect(AgentQuestionKeys.focusTarget(from: hosting, windowIsKey: false, panelHeldFocus: true) == .none)
        // Another window is key: nothing moves, the panel's empty message field included.
        #expect(AgentQuestionKeys.focusTarget(from: nil, windowIsKey: false) == .none && AgentQuestionKeys.focusTarget(from: message, windowIsKey: false) == .none)
        #expect(AgentQuestionKeys.focusTarget(from: empty, windowIsKey: false) == .none)
    }

    /// The answer field takes Return as the `insertNewline:` command, which the text system sends once an input method has handled the key: never while a composition is open, and for a line break an input method sends with its committed text, which sends instead of staying in the field. Other commands, as Option-Return's, stay the field's.
    @Test func theAnswerFieldTakesReturnOnlyAfterTheInputMethod() {
        let view = AgentAnswerTextView()
        var returns = 0
        view.onReturn = { _ in returns += 1; return true }
        view.setMarkedText("\u{314E}", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(returns == 0)
        view.unmarkText()
        view.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(returns == 1)
        view.doCommand(by: #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)))
        #expect(returns == 1)
    }

    /// In the message field, a line break that an input method sends with its commit only commits when the commit opened the "@" or "/" list, closed as the key went down; with the list open already, or none, it acts as Return. The field records whether the list showed as each key went down.
    @Test func aCommitThatOpensTheMentionListOnlyCommits() throws {
        #expect(AgentMentionReturn.onlyCommits(listOpen: true, listOpenAtKeyDown: false))
        #expect(!AgentMentionReturn.onlyCommits(listOpen: true, listOpenAtKeyDown: true))
        #expect(!AgentMentionReturn.onlyCommits(listOpen: false, listOpenAtKeyDown: false))
        #expect(!AgentMentionReturn.onlyCommits(listOpen: false, listOpenAtKeyDown: true))
        // A Return that went down while an input method composed only ends the composition; Command-Return still sends.
        #expect(AgentMentionReturn.onlyCommits(composing: true, modifiers: []))
        #expect(AgentMentionReturn.onlyCommits(composing: true, modifiers: [.shift]))
        #expect(!AgentMentionReturn.onlyCommits(composing: true, modifiers: [.command]))
        #expect(!AgentMentionReturn.onlyCommits(composing: false, modifiers: []))
        let field = AgentMentionTextView()
        var open = false
        field.isListOpen = { open }
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                                characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        field.keyDown(with: key)
        #expect(!field.listOpenAtKeyDown)
        open = true
        field.keyDown(with: key)
        #expect(field.listOpenAtKeyDown)
        #expect(!field.composedAtKeyDown)
        field.setMarkedText("\u{314E}", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        field.keyDown(with: key)
        #expect(field.composedAtKeyDown)
    }
}
