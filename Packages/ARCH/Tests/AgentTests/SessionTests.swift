// In-app sessions (docs/agents.md, In-app sessions: tickets; In the browser; Site scope and navigation): a ticket binds `arch-mcp` only from the session's own process tree and only while the session lives, compared in constant time; the first message carries the task and tab handles but no page text; the session's calls wait for the model's first output and are refused after the wait; a mode change sends `tools/changed` and reports the next list to the runner; a deleted space ends its sessions, whose place still reads "Persona / Space"; and `arch-cli task` starts a session capped at the grant's level, in the grant's Persona, with no scope from the client's text.
import AgentControl
import AI
import AppKit
import Darwin
import Foundation
import SwiftUI
import Testing
import UserNotifications
@testable import Agent

/// A view and every view inside it.
@MainActor private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

/// Whether a view has a size and lies whole inside `root` and inside every scroll view's visible part around it.
@MainActor private func isFullyShown(_ view: NSView, in root: NSView) -> Bool {
    guard !view.bounds.isEmpty else { return false }
    let frame = view.convert(view.bounds, to: root).insetBy(dx: 0.5, dy: 0.5)
    guard root.bounds.contains(frame) else { return false }
    var ancestor = view.superview
    while let current = ancestor, current !== root {
        if let clip = current as? NSClipView, !clip.convert(clip.bounds, to: root).contains(frame) { return false }
        ancestor = current.superview
    }
    return true
}

/// Panel actions that do nothing.
@MainActor private func noActions() -> AgentPanelActions {
    AgentPanelActions(formatReply: { AttributedString($0) }, openLink: { _ in }, showTab: { _ in }, openAISettings: {}, signIn: { _ in })
}

@MainActor @Suite(.serialized) struct SessionTests {
    /// The CLI process the fake runner reports, and this test process as its `arch-mcp`.
    nonisolated static let cliProcess: pid_t = 4_242
    nonisolated static let cliStart = AgentProcessStart(seconds: 1_700_000_000, microseconds: 7)

    private func start(_ service: AgentService, _ harness: Harness, task: String = "Summarize this tab", attaching tabs: [UUID] = [], mode: AgentAccessLevel = .askBeforeActing) throws -> (AgentSession, FakeRunner) {
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: task, personaID: persona, spaceID: space.id, attachedTabIDs: tabs, mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        return (session, runner)
    }

    /// The fake CLI starts as a child of launchd, and this process becomes its child, as `arch-mcp` is the CLI's.
    private func spawnCLI(_ runner: FakeRunner, _ harness: Harness, start: AgentProcessStart = SessionTests.cliStart) {
        harness.addProcess(Self.cliProcess, parent: 1, start: start)
        harness.addProcess(getpid(), parent: Self.cliProcess)
        runner.startProcess(Self.cliProcess)
    }

    @Test func aFirstDraftKeepsItsTaskFieldUntilAModelIsAvailable() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = []
        let service = try harness.makeService()
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let context = AgentComposerContext(personaID: persona, spaceID: space.id, place: space.name, tab: nil)
        let actions = noActions()
        let host = NSHostingController(rootView: AgentComposer(service: service, context: context, actions: actions) { _ in })
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.contentViewController = nil; window.close() }
        window.setContentSize(NSSize(width: 380, height: 560))
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitUntil { window.firstResponder is NSTextView }
        let editor = try #require(window.firstResponder as? NSTextView)
        #expect(descendants(host.view).contains { $0 === editor })
        #expect(!window.isVisible && !window.isKeyWindow)
        func pressReturn() throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, characters: "\r",
                                                     charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
            window.sendEvent(event)
        }
        let task = "Compare the reviewed sources."
        editor.insertText(task, replacementRange: NSRange(location: 0, length: 0))
        try await waitUntil { editor.string == task && context.text == task }
        try pressReturn()
        #expect(service.sessions.isEmpty)

        harness.agentModels = [AIModelRef(provider: AIProviderID(), model: "fixture")]
        service.objectWillChange.send()
        window.contentView?.layoutSubtreeIfNeeded()
        #expect(!window.isVisible && service.sessions.isEmpty)
        let recovered = try #require(descendants(host.view).compactMap { $0 as? NSTextView }.first { $0.isEditable })
        #expect(recovered === editor && recovered.string == task)
        #expect(context.text == task)
        let reopened = NSHostingController(rootView: AgentComposer(service: service, context: context, actions: actions) { _ in })
        window.contentViewController = reopened
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitUntil { descendants(reopened.view).contains { ($0 as? NSTextView)?.string == task } }
        let reopenedEditor = try #require(descendants(reopened.view).compactMap { $0 as? NSTextView }.first { $0.isEditable && $0.string == task })
        try await waitUntil { window.firstResponder === reopenedEditor }
        try pressReturn()
        try await waitUntil { service.sessions.count == 1 }
        let session = try #require(service.sessions.first)
        #expect(session.transcript.lastUserMessage == task)
        await service.deleteSession(session.id)
    }

    @Test(arguments: [false, true]) func openingLongConversationShowsFirstQuestionOrLatestReply(hasQuestions: Bool) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        for line in 1...32 { runner.emit(.notice("Step \(line)")) }
        try await waitUntil { session.items.last?.kind == .notice("Step 32") }
        if hasQuestions {
            for index in 1...5 {
                let now = Date()
                let card = AgentApproval(ownerID: session.id, clientName: "Fixture", isOutsideClient: false,
                                         kind: .question([]), isSensitive: false, offers: [.cancel("")],
                                         action: "Question \(index)", createdAt: now, deadline: now.addingTimeInterval(600))
                service.approvals.open(card) { _ in }
                service.approvals.setDraftAnswer("Draft \(index)", to: card.id)
            }
        } else {
            // A finished turn folds its notices into one line, so the answer itself makes the transcript long.
            let answer = (1...40).map { "Final answer paragraph \($0)." }.joined(separator: "\n\n")
            runner.emit(.text(answer))
            runner.emit(.turnFinished(.completed))
            try await waitUntil { !session.isTurnRunning && session.items.contains { $0.kind == .reply(answer) } }
        }

        let actions = noActions()
        let host = NSHostingController(rootView: AgentSessionPanel(service: service, session: session, actions: actions))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.contentViewController = nil; window.close() }
        window.setContentSize(NSSize(width: 360, height: 430))
        host.view.layoutSubtreeIfNeeded()

        // The long transcript opens at its newest item.
        let scroll = try #require(descendants(host.view).compactMap { $0 as? NSScrollView }.first { scroll in
            (scroll.documentView?.bounds.height ?? 0) > scroll.contentSize.height * 2
        })
        let document = try #require(scroll.documentView)
        try await waitUntil {
            let visible = scroll.documentVisibleRect
            let bottomGap = document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
            return bottomGap < 32
        }
        if hasQuestions {
            // The oldest question is pinned above the message field, whole and with its buttons; the later ones wait their turn.
            let fields = { descendants(host.view).compactMap { $0 as? AgentAnswerTextView } }
            try await waitUntil { fields().contains { $0.string == "Draft 1" } }
            let firstAnswer = try #require(fields().first { $0.string == "Draft 1" }?.enclosingScrollView)
            #expect(isFullyShown(firstAnswer, in: host.view))
            #expect(!fields().contains { $0.string == "Draft 2" })
            let buttons = descendants(host.view).compactMap { $0 as? NSButton }.filter { ["Cancel", "Answer"].contains($0.title) }
            #expect(buttons.count == 2 && buttons.allSatisfy { isFullyShown($0, in: host.view) })
        }
        #expect(!window.isVisible)
        await service.deleteSession(session.id)
    }

    /// A tall card scrolls its facts and keeps Allow and Deny in view; a short card takes only its own height.
    @Test(arguments: [false, true]) func aWaitingCardKeepsItsButtonsInViewAndTakesOnlyItsHeight(isTall: Bool) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        for line in 1...32 { runner.emit(.notice("Step \(line)")) }
        try await waitUntil { session.items.last?.kind == .notice("Step 32") }
        let capture = NSImage(size: NSSize(width: 1200, height: 1600), flipped: false) { rect in
            NSColor.gray.setFill()
            rect.fill()
            return true
        }
        let long = String(repeating: "The agent explains this step at length. ", count: 30)
        let now = Date()
        let card = AgentApproval(ownerID: session.id, clientName: "Fixture", isOutsideClient: false, kind: .step, isSensitive: false,
                                 offers: [.allowOnce, .deny], action: "Click \u{201C}Send\u{201D} on shop.example",
                                 exactText: isTall ? long : nil, agentSays: isTall ? long : nil, capture: isTall ? capture : nil,
                                 createdAt: now, deadline: now.addingTimeInterval(600))
        service.approvals.open(card) { _ in }

        let host = NSHostingController(rootView: AgentSessionPanel(service: service, session: session, actions: noActions()))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        defer { window.contentViewController = nil; window.close() }
        window.setContentSize(NSSize(width: 360, height: 430))
        host.view.layoutSubtreeIfNeeded()

        let buttons = { descendants(host.view).compactMap { $0 as? NSButton }.filter { ["Allow Once", "Deny"].contains($0.title) } }
        try await waitUntil { buttons().count == 2 }
        for button in buttons() {
            #expect(isFullyShown(button, in: host.view))
            #expect(host.view.bounds.contains(button.convert(button.bounds, to: host.view)))
        }
        // The transcript keeps the room the card does not need.
        let transcript = try #require(descendants(host.view).compactMap { $0 as? NSScrollView }.first { ($0.documentView?.bounds.height ?? 0) > 400 })
        #expect(transcript.contentSize.height > (isTall ? 30 : 150))
        #expect(!window.isVisible)
        await service.deleteSession(session.id)
    }

    @Test func draftEffortFollowsTheSelectedCLIPresetAndItsExecutable() throws {
        let one = URL(fileURLWithPath: "/fixture/one/codex"), two = URL(fileURLWithPath: "/fixture/two/codex")
        var provider = AIProviderConfiguration(name: "Fixture", kind: .commandLine(.init(executable: one, agent: .codex)), models: [.init(name: "model")])
        let model = AIModelRef(provider: provider.id, model: "model")
        let first = try #require(AgentComposer.EffortSource(model, providers: [provider]))
        provider.name = "Renamed"
        #expect(AgentComposer.EffortSource(model, providers: [provider]) == first)
        provider.kind = .commandLine(.init(executable: two, agent: .codex))
        #expect(try #require(AgentComposer.EffortSource(model, providers: [provider])) != first)
        provider.kind = .http(.init(format: .messages, baseURL: URL(string: "https://fixture.invalid")!))
        #expect(AgentComposer.EffortSource(model, providers: [provider]) == nil)
        #expect(AgentComposer.EffortSource(model, providers: []) == nil)
    }

    @Test func followupDraftBelongsToOneSessionUntilSubmittedOrDeleted() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (first, runner) = try start(service, harness)
        let (other, otherRunner) = try start(service, harness, task: "Other conversation")

        first.messageDraft = "Unsent follow-up"
        other.messageDraft = "Separate draft"
        #expect(service.session(withID: first.id)?.messageDraft == "Unsent follow-up")
        #expect(runner.sent.count == 1 && otherRunner.sent.count == 1)
        #expect(first.queuedMessages.isEmpty && first.transcript.lastUserMessage == "Summarize this tab")

        first.messageDraft = "/help"
        try first.sendDraft()
        #expect(first.messageDraft.isEmpty && first.queuedMessages == ["/help"])
        first.messageDraft = "Send this follow-up"
        try first.sendDraft()
        try first.sendDraft()
        #expect(first.messageDraft.isEmpty && first.queuedMessages == ["/help", "Send this follow-up"])
        runner.emit(.turnFinished(.completed))
        try await waitUntil { runner.sent.count == 2 }
        #expect(runner.sent[1] == "/help")
        runner.emit(.turnFinished(.completed))
        try await waitUntil { runner.sent.count == 3 }
        #expect(runner.sent[2] == "Send this follow-up")
        first.messageDraft = "Unsent at deletion"
        await service.deleteSession(first.id)
        #expect(first.messageDraft.isEmpty && other.messageDraft == "Separate draft")
        #expect(otherRunner.sent.count == 1)
    }

    @Test func sendNowStopsTheTurnAndSendsThatQueuedMessageNextKeepingTheRest() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        try session.send("First queued")
        try session.send("Second queued")
        try session.send("Third queued")
        #expect(session.isTurnRunning && session.queuedMessages == ["First queued", "Second queued", "Third queued"])

        // An index that no longer exists does nothing.
        session.sendQueuedMessageNow(at: 3)
        #expect(runner.stops == 0 && session.queuedMessages.count == 3)

        session.sendQueuedMessageNow(at: 1)
        #expect(runner.stops == 1)
        #expect(session.queuedMessages == ["Second queued", "First queued", "Third queued"])
        runner.emit(.turnFinished(.stopped))
        try await waitUntil { runner.sent.count == 2 }
        #expect(runner.sent[1] == "Second queued")
        #expect(session.isTurnRunning && session.queuedMessages == ["First queued", "Third queued"])
        #expect(!session.items.contains { if case .error = $0.kind { true } else { false } })

        // The rest follow in their order as each turn ends.
        runner.emit(.turnFinished(.completed))
        try await waitUntil { runner.sent.count == 3 }
        #expect(runner.sent[2] == "First queued" && session.queuedMessages == ["Third queued"])
    }

    @Test func aStepThatEndsAfterSendNowJoinsTheStoppedTurnNotTheNewOne() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        let oldEpoch = session.callEpoch
        session.record(AgentStep(tool: "list_tabs", sentence: "Listed tabs", tabHandle: nil, tabID: nil, status: .ok), arrivedAt: oldEpoch)
        try session.send("Stop and summarize")
        session.sendQueuedMessageNow(at: 0)
        runner.emit(.turnFinished(.stopped))
        try await waitUntil { runner.sent.count == 2 }
        // The stopped turn's last call finishes only now, after the new message began its turn.
        session.record(AgentStep(tool: "wait_for", sentence: "Waited", tabHandle: nil, tabID: nil, status: .ok), arrivedAt: oldEpoch)
        let kinds = session.items.map { item -> String in
            switch item.kind {
            case .user(let text): return "user:" + text
            case .step(let step): return "step:" + step.tool
            case .turnFooter: return "footer"
            default: return "other"
            }
        }
        #expect(Array(kinds.suffix(4)) == ["step:list_tabs", "step:wait_for", "footer", "user:Stop and summarize"])
        let turns = AgentTurn.turns(of: session.items)
        #expect(turns.last?.user.map { if case .user(let text) = $0.kind { text == "Stop and summarize" } else { false } } == true)
        #expect(turns.last?.body.isEmpty == true)

        // With no turn running, a late step still goes before the footer of the turn it belongs to.
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        let newEpoch = session.callEpoch
        session.record(AgentStep(tool: "read_text", sentence: "Read", tabHandle: nil, tabID: nil, status: .ok), arrivedAt: newEpoch)
        if case .turnFooter = session.items.last?.kind {} else { Issue.record("the footer must stay last") }
    }

    // MARK: Tickets

    @Test func cancellingOneGatedCallReleasesOnlyItsWaitAndCannotRunItAfterHandBack() async throws {
        let gate = AgentGate(isOpen: false)
        var stopped: Bool?
        var continued: Bool?
        let cancelled = Task { stopped = await gate.wait(timeout: .seconds(30)) }
        let remaining = Task { continued = await gate.wait(timeout: .seconds(30)) }
        await Task.yield()
        cancelled.cancel()
        try await waitUntil { stopped != nil }
        #expect(stopped == false)
        #expect(continued == nil)
        gate.open()
        await remaining.value
        #expect(continued == true)
        #expect(stopped == false)
    }

    private func connectQuestionClient(_ session: AgentSession, _ runner: FakeRunner, _ harness: Harness) async throws -> TestClient {
        spawnCLI(runner, harness)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "local"), model: "fixture")))
        try await waitUntil { harness.socketExists && session.state == .running }
        let client = try TestClient(harness.location)
        #expect(try await client.hello(ticket: session.ticket?.text).status == .bound)
        return client
    }

    @Test func completedTurnListsOnlyItsSuccessfulLivePageReads() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService(), host = harness.host
        let space = try #require(host.spaces(in: FakeHost.defaultPersona.id).first)
        func tab(_ path: String) -> AgentTabInfo {
            AgentTabInfo(id: UUID(), spaceID: space.id, title: "Same title", url: URL(string: "https://fixture.example/" + path),
                         isLoading: false, engine: .webKit)
        }
        let one = tab("first"), two = tab("second"), unrelated = tab("third")
        host.tabs = [one, two, unrelated]
        host.userTabIDs = Set(host.tabs.map(\.id))
        let (session, runner) = try start(service, harness, attaching: [one.id, two.id])
        let client = try await connectQuestionClient(session, runner, harness)
        func read(_ handle: String) async throws -> AgentToolResult {
            try await client.callTool("read_text", ["tab": .string(handle)])
        }
        for handle in ["t1", "t1", "t2"] { try #require(try await read(handle).status == .ok) }
        #expect(try await read("t3").status != .ok)
        runner.emit(.text("Another page I mention: t8 https://model.example/invented."))
        runner.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
        let list = try #require(session.latestTurnPagesRead)
        try #require(list.map(\.handle) == ["t1", "t2"])
        // The sources sit under the turn's reply, not repeated under its footer.
        #expect(session.items.last?.pagesRead == [])
        #expect(list.compactMap { service.currentReadPage($0, in: session)?.id } == [one.id, two.id])
        // The list stays through Take Over and Hand Back.
        session.takeOver()
        #expect(service.currentReadPage(list[0], in: session)?.id == one.id)
        session.handBack()
        #expect(service.currentReadPage(list[0], in: session)?.id == one.id)
        var refreshes = 0
        let observer = session.objectWillChange.sink { refreshes += 1 }
        defer { observer.cancel() }
        host.userTabAddressDidChange?(unrelated.id)
        #expect(refreshes == 0)
        host.tabs[0].url = URL(string: "https://fixture.example/first#chapter")
        host.userTabAddressDidChange?(one.id)
        #expect(refreshes == 1 && service.currentReadPage(list[0], in: session) == nil)
        host.tabs[0].url = one.url
        host.userTabAddressDidChange?(one.id)
        #expect(refreshes == 2 && service.currentReadPage(list[0], in: session)?.id == one.id)
        try session.send("Continue without reading.")
        runner.emit(.text("t1 and t2"))
        runner.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
        #expect(session.latestTurnPagesRead == [])
        try session.send("Try again.")
        _ = try await read("t1")
        runner.emit(.turnFailed(.cancelled))
        try await waitUntil { !session.isTurnRunning }
        session.retryLastMessage()
        try #require(try await read("t2").status == .ok)
        runner.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
        #expect(session.latestTurnPagesRead?.map(\.handle) == ["t2"])

        host.tabs[0].documentID = UUID()
        #expect(service.currentReadPage(list[0], in: session) == nil)
        // A site excluded from AI keeps its read page.
        #expect(service.currentReadPage(list[1], in: session) != nil)
        service.stopSharing(two.id, with: session)
        try #require(service.share(two, with: session))
        #expect(service.currentReadPage(list[1], in: session) == nil)
        #expect(host.openedOwners.isEmpty && host.shownTabIDs.isEmpty)
    }

    @Test func anAttentionNotificationCarriesOnlyItsOwnerAndGenericTitle() throws {
        let owner = UUID()
        let request = AgentAttention.request(for: owner)
        #expect(request.identifier == AgentAttention.identifier(for: owner))
        #expect(AgentAttention.ownerID(in: request.identifier) == owner)
        #expect(request.identifier != AgentAttention.identifier(for: UUID()))
        #expect(request.content.title == catalogText("An agent is waiting for you in Arch"))
        #expect(request.content.subtitle.isEmpty && request.content.body.isEmpty && request.content.userInfo.isEmpty)
        let foreign = ["", owner.uuidString, "download." + owner.uuidString, request.identifier + "tail", "other." + request.identifier,
                       request.identifier.replacingOccurrences(of: owner.uuidString, with: "malformed")]
        for identifier in foreign { #expect(AgentAttention.ownerID(in: identifier) == nil) }
    }

    @Test func anEndedNoticeNamesOnlyHowTheTaskEndedAndOpensItsSession() throws {
        let owner = UUID()
        let finished = AgentAttention.endedRequest(for: owner, failed: false)
        let failed = AgentAttention.endedRequest(for: owner, failed: true)
        #expect(finished.content.title == catalogText("An agent finished a task in Arch"))
        #expect(failed.content.title == catalogText("An agent task in Arch needs attention"))
        for request in [finished, failed] {
            #expect(AgentAttention.ownerID(in: request.identifier) == owner)
            #expect(request.identifier != AgentAttention.identifier(for: owner))
            #expect(request.content.subtitle.isEmpty && request.content.body.isEmpty && request.content.userInfo.isEmpty)
        }
    }

    @Test func aRepliableNoticeCarriesOnlyItsCategoryAndQuestion() throws {
        let owner = UUID(), question = UUID()
        let waiting = AgentAttention.request(for: owner, question: question)
        #expect(waiting.content.categoryIdentifier == AgentAttention.replyCategory)
        #expect(waiting.content.userInfo.count == 1 && waiting.content.userInfo[AgentAttention.questionKey] as? String == question.uuidString)
        #expect(waiting.content.subtitle.isEmpty && waiting.content.body.isEmpty)
        #expect(AgentAttention.request(for: owner).content.categoryIdentifier.isEmpty)
        let ended = AgentAttention.endedRequest(for: owner, failed: false, repliable: true)
        #expect(ended.content.categoryIdentifier == AgentAttention.replyCategory && ended.content.userInfo.isEmpty)
        #expect(AgentAttention.endedRequest(for: owner, failed: true).content.categoryIdentifier.isEmpty)
        let action = try #require(AgentAttention.replyCategoryDefinition.actions.first as? UNTextInputNotificationAction)
        #expect(action.identifier == AgentAttention.replyAction && !action.options.contains(.foreground))

        func reply(_ request: UNNotificationRequest, action: String = AgentAttention.replyAction, text: String? = " Use the blue one\n") -> AgentAttention.Reply? {
            AgentAttention.reply(identifier: request.identifier, action: action, userInfo: request.content.userInfo, text: text)
        }
        #expect(reply(waiting) == AgentAttention.Reply(ownerID: owner, target: .question(question), text: "Use the blue one"))
        #expect(reply(ended) == AgentAttention.Reply(ownerID: owner, target: .message, text: "Use the blue one"))
        // A click, an empty reply, a waiting notice that names no question, and another app's notification carry no reply.
        #expect(reply(waiting, action: UNNotificationDefaultActionIdentifier) == nil)
        #expect(reply(ended, text: " \n") == nil && reply(ended, text: nil) == nil)
        #expect(reply(AgentAttention.request(for: owner)) == nil)
        #expect(AgentAttention.reply(identifier: "download." + owner.uuidString, action: AgentAttention.replyAction, userInfo: [:], text: "Hi") == nil)
    }

    @Test func aNoticeReplyAnswersOnlyItsQuestionOrBecomesTheNextMessage() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (session, runner) = try start(service, harness, task: "Compare the plans")
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")))
        try await waitUntil { session.model != nil }
        #expect(service.notificationReplyTarget(for: UUID(), ended: true) == nil)
        #expect(service.notificationReplyTarget(for: session.id, ended: false) == nil)

        func question(_ text: String) -> AgentApproval {
            AgentApproval(ownerID: session.id, clientName: "Fixture", isOutsideClient: false, kind: .question([]), isSensitive: false,
                          offers: [.cancel("")], action: "The agent asks you a question", agentSays: text,
                          createdAt: Date(), deadline: Date().addingTimeInterval(30))
        }
        var answers: [UUID: AgentApprovalAnswer] = [:]
        let first = question("Which plan?")
        service.approvals.open(first) { answers[first.id] = $0 }
        #expect(service.notificationReplyTarget(for: session.id, ended: false) == .question(first.id))
        // An approval waiting beside the question takes the Reply away: a reply never answers an approval.
        let approval = AgentApproval(ownerID: session.id, clientName: "Fixture", isOutsideClient: false, kind: .step, isSensitive: true,
                                     offers: [.allowOnce, .deny], action: "Click \u{201C}Buy\u{201D} on shop.example", createdAt: Date(), deadline: Date().addingTimeInterval(30))
        service.approvals.open(approval) { answers[approval.id] = $0 }
        #expect(service.notificationReplyTarget(for: session.id, ended: false) == nil)
        #expect(await !service.takeNotificationReply(.init(ownerID: session.id, target: .question(approval.id), text: "Allow")))
        #expect(service.approvals.isPending(approval.id) && answers[approval.id] == nil)
        #expect(session.messageDraft == "Allow")
        session.messageDraft = ""

        #expect(await service.takeNotificationReply(.init(ownerID: session.id, target: .question(first.id), text: "The yearly one")))
        #expect(answers[first.id] == .answer("The yearly one") && service.approvals.isPending(approval.id))
        // A question answered meanwhile, or another session's, leaves the reply in the message field.
        #expect(await !service.takeNotificationReply(.init(ownerID: session.id, target: .question(first.id), text: "Late answer")))
        #expect(session.messageDraft == "Late answer")
        #expect(await service.approvals.answer(approval.id, with: .deny))

        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        #expect(service.notificationReplyTarget(for: session.id, ended: true) == .message)
        #expect(await service.takeNotificationReply(.init(ownerID: session.id, target: .message, text: "Now book it")))
        try await waitUntil { runner.sent.count == 2 }
        #expect(runner.sent[1] == "Now book it" && session.messageDraft == "Late answer")
        await service.deleteSession(session.id)
        #expect(service.notificationReplyTarget(for: session.id, ended: true) == nil)
        #expect(await !service.takeNotificationReply(.init(ownerID: session.id, target: .message, text: "Gone")))
    }

    @Test func aWaitingOwnerNotifiesOnceAndLateAttentionCannotSelectAnotherSession() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (first, _) = try start(service, harness, task: "Private first task")
        let (other, _) = try start(service, harness, task: "Private second task")
        #expect(!service.pendingAttention(for: first.id) && !service.pendingAttention(for: other.id))

        func question(_ owner: UUID, _ text: String) -> AgentApproval {
            AgentApproval(ownerID: owner, clientName: "Fixture", isOutsideClient: false, kind: .question([]), isSensitive: false,
                          offers: [.cancel("")], action: "The agent asks you a question", agentSays: text,
                          createdAt: Date(), deadline: Date().addingTimeInterval(30))
        }
        let firstQuestion = question(first.id, "Private first question")
        let secondQuestion = question(first.id, "Private second question")
        let otherQuestion = question(other.id, "Private other question")
        service.approvals.open(firstQuestion) { _ in }
        service.approvals.open(secondQuestion) { _ in }
        service.approvals.open(otherQuestion) { _ in }
        #expect(harness.attentionOwners == [first.id, other.id])
        #expect(service.pendingAttention(for: first.id) && service.pendingAttention(for: other.id))
        #expect(!service.pendingAttention(for: UUID()))
        #expect(await service.approvals.answer(firstQuestion.id, with: .answer("First answer")))
        #expect(service.pendingAttention(for: first.id))
        #expect(await service.approvals.answer(secondQuestion.id, with: .cancel("")))
        #expect(!service.pendingAttention(for: first.id) && service.pendingAttention(for: other.id))
        other.stop()
        #expect(!service.pendingAttention(for: other.id))
        #expect(await !service.approvals.answer(otherQuestion.id, with: .answer("late")))
        #expect(harness.attentionOwners == [first.id, other.id])

        let later = question(first.id, "New private question")
        service.approvals.open(later) { _ in }
        #expect(harness.attentionOwners == [first.id, other.id, first.id])
        #expect(service.pendingAttention(for: first.id) && !service.pendingAttention(for: other.id))
        #expect(await service.approvals.answer(later.id, with: .cancel("")))
    }

    @Test func cancellingOrDisconnectingOneQuestionPreservesTheOthers() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (session, runner) = try start(service, harness, mode: .readOnly)
        let client = try await connectQuestionClient(session, runner, harness)
        var departing: TestClient? = try TestClient(harness.location)
        _ = try await departing?.hello(ticket: session.ticket?.text)
        func ask(_ label: String, id: Int, on client: TestClient) throws {
            let call = AgentToolCall(name: "ask_user", arguments: ["question": .string(label)])
            try client.connection.send(.request(id: .number(id), method: AgentControlMethod.toolsCall, params: call.params))
        }
        func result(_ id: Int) async throws -> AgentToolResult {
            while true {
                if case .result(.number(id), let payload) = try await client.receive() {
                    return try payload.decode(as: AgentToolResult.self)
                }
            }
        }
        try ask("Cancelled", id: 41, on: client)
        try ask("Survivor", id: 42, on: client)
        try ask("Disconnected", id: 42, on: #require(departing))
        try await waitUntil { service.approvals.pending.count == 3 }
        let cancelled = try #require(service.approvals.pending.first { $0.agentSays == "Cancelled" })
        let survivor = try #require(service.approvals.pending.first { $0.agentSays == "Survivor" })
        let disconnected = try #require(service.approvals.pending.first { $0.agentSays == "Disconnected" })
        #expect(service.approvals.pending.allSatisfy { $0.ownerID == session.id })
        #expect(survivor.deadline.timeIntervalSince(survivor.createdAt) == 600)
        #expect(session.state == .waitingForUser && service.spacesWaitingForUser == [session.spaceID])
        #expect(harness.host.shownOutsideCards.isEmpty)

        try client.connection.send(.notification(method: AgentControlMethod.toolsCancelNotification, params: AgentToolCancel(call: 41).params))
        #expect(try await result(41).code == "cancelled")
        // Releasing the other connection closes its socket with call 42 still outstanding.
        departing = nil
        try await waitUntil { service.approvals.pending.map(\.id) == [survivor.id] && runner.activeToolCalls == 1 }
        #expect(session.state == .waitingForUser)
        #expect(await !service.approvals.answer(cancelled.id, with: .answer("late")))
        #expect(await !service.approvals.answer(disconnected.id, with: .answer("late")))
        let answer = "Only this CLI call gets the fixture answer."
        var reported: [String] = []
        session.taskEvent = { _, text in reported.append(text) }
        #expect(await service.approvals.answer(survivor.id, with: .answer(answer)))
        let response = try await result(42)
        #expect(response.status == .ok && response.structured == ["answer": .string(answer)])
        #expect(session.state == .running && service.spacesWaitingForUser.isEmpty)
        #expect(!reported.joined().contains(answer))
        let steps = session.items.compactMap { item -> AgentStep? in
            if case .step(let step) = item.kind { return step }
            return nil
        }
        #expect(steps.map(\.sentence) == [catalogText("Asked you a question")])
        let entries = service.activity.entries.filter { $0.sessionID == session.id && $0.tool == "ask_user" }
        #expect(entries.map(\.decision) == [.approved])
        #expect(!String(decoding: try JSONEncoder().encode(entries), as: UTF8.self).contains(answer))

        // A disconnect before the call reaches its card must also release the CLI's idle timer.
        session.takeOver()
        var gated: TestClient? = try TestClient(harness.location)
        _ = try await gated?.hello(ticket: session.ticket?.text)
        let ask = AgentToolCall(name: "ask_user", arguments: ["question": "From a departed connection"])
        try gated?.connection.send(.request(id: .string("waiting"), method: AgentControlMethod.toolsCall, params: ask.params))
        try await waitUntil { runner.activeToolCalls == 1 }
        gated = nil
        try await waitUntil { runner.activeToolCalls == 0 }
        session.handBack()
        #expect(service.approvals.pending.isEmpty && session.callsThisSession == 3)
    }

    enum ChangeBeforeTabConsent: CaseIterable { case reload, navigate, close, unload, revoke, takeOver, stop, decline }

    @Test(arguments: ChangeBeforeTabConsent.allCases)
    func aTabRequestCannotShareAfterItsReviewedChoiceChanges(_ change: ChangeBeforeTabConsent) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (session, runner) = try start(service, harness)
        let client = try await connectQuestionClient(session, runner, harness)
        let tab = AgentTabInfo(id: UUID(), spaceID: session.spaceID, title: "Private choice", url: URL(string: "https://fixture.invalid/private"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        let request = Task { try await client.callTool("request_tab", ["reason": "Read the chosen page", "access": "read"]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let card = try #require(service.approvals.pending.first)
        #expect(card.kind == .shareSessionTab([tab]) && session.state == .waitingForUser)
        switch change {
        case .reload: harness.host.tabs[0].documentID = UUID()
        case .navigate: harness.host.tabs[0].url = URL(string: "https://fixture.invalid/new")
        case .close: harness.host.tabs.removeAll()
        case .unload: harness.host.tabs[0].isLoaded = false
        case .revoke:
            #expect(service.share(tab, with: session))
            service.stopSharing(tab.id, with: session)
        case .takeOver:
            session.takeOver()
            session.handBack()
        case .stop: session.stop()
        case .decline: break
        }
        _ = await service.approvals.answer(card.id, with: change == .decline ? .deny : .tab(tab.id))
        let reply = try await request.value
        if change == .unload {
            // Unloading keeps the reviewed document; a later read loads it again.
            #expect(reply.status == .ok && service.approvals.pending.isEmpty)
            #expect(session.handles.sharedTabIDs == [tab.id] && reply.structured?["tab"] == "t1")
            return
        }
        #expect(reply.status != .ok && service.approvals.pending.isEmpty && session.handles.sharedTabIDs.isEmpty)
        #expect(!reply.text.contains(tab.title) && !reply.text.contains("fixture.invalid"))
        #expect(reply.structured?["tab"] == nil)
    }

    /// Settings' mode is only the panel's first choice: a session starts in the mode the user picks, above it too.
    @Test func aSessionStartsInTheModeTheUserPicks() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.setNewSessionMode(.readOnly)
        let (session, _) = try start(service, harness, mode: .actInAgentTabs)
        #expect(session.mode == .actInAgentTabs)
    }

    /// The menu bar's Agent Mode sets the mode of what the panel shows at once, higher or lower: a session's, or the task form's choice; an ended session has none.
    @Test func theMenuBarSetsThePanelsModeAtOnce() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        #expect(AgentService.panelModeTitles == AgentAccessLevel.allCases.map(\.localizedTitle))
        let (session, _) = try start(service, harness, mode: .readOnly)
        #expect(service.panelModeIndex(session: session.id, composer: nil) == 0)
        service.setPanelMode(index: 3, session: session.id, composer: nil)
        #expect(session.mode == .alwaysAllow)
        service.setPanelMode(index: 1, session: session.id, composer: nil)
        #expect(session.mode == .askBeforeActing && service.panelModeIndex(session: session.id, composer: nil) == 1)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let context = AgentComposerContext(personaID: persona, spaceID: space.id, place: space.name, tab: nil)
        service.setNewSessionMode(.askBeforeActing)
        #expect(service.panelModeIndex(session: nil, composer: context) == 1)
        service.setPanelMode(index: 2, session: nil, composer: context)
        #expect(context.mode == .actInAgentTabs && service.panelModeIndex(session: nil, composer: context) == 2)
        #expect(service.panelModeIndex(session: nil, composer: nil) == nil)
        await service.deleteSession(session.id)
        #expect(service.panelModeIndex(session: session.id, composer: nil) == nil)
    }

    @Test func theModelCannotExpandAReadRequestOrReuseARevokedHandle() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (session, runner) = try start(service, harness, mode: .actInAgentTabs)
        let client = try await connectQuestionClient(session, runner, harness)
        let tab = AgentTabInfo(id: UUID(), spaceID: session.spaceID, title: "Report", url: URL(string: "https://fixture.invalid/private"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        let arguments: [String: AgentJSON] = ["reason": "Review the report", "access": "read"]
        // A request to act in a tab asks the user on a card like a read request; the model cannot pick the tab itself.
        let actingCall = Task { try await client.callTool("request_tab", ["reason": "Use this tab", "access": "act"]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let actingCard = try #require(service.approvals.pending.first)
        #expect(await service.approvals.answer(actingCard.id, with: .deny))
        let acting = try await actingCall.value
        let preselected = try await client.callTool("request_tab", ["reason": "Use this tab", "access": "read", "tab": .string(tab.id.uuidString)])
        #expect(acting.status == .denied && preselected.status != .ok && service.approvals.pending.isEmpty)
        #expect(session.handles.sharedTabIDs.isEmpty)

        #expect(service.share(tab, with: session))
        #expect(session.handles.tabs.id(for: "t1") == tab.id)
        let existing = try await client.callTool("request_tab", arguments)
        #expect(service.approvals.pending.isEmpty && session.handles.sharedTabIDs == [tab.id])
        #expect(existing.status == .refused && existing.code == "notAvailable" && existing.structured?["tab"] == nil)
        service.stopSharing(tab.id, with: session)
        let secondClient = try TestClient(harness.location)
        _ = try await secondClient.hello(ticket: session.ticket?.text)
        let call = Task { try await client.callTool("request_tab", arguments) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let card = try #require(service.approvals.pending.first)
        let concurrent = Task { try await secondClient.callTool("request_tab", arguments) }
        try await waitUntil { service.approvals.pending.count == 2 }
        let otherCard = try #require(service.approvals.pending.first { $0.id != card.id })
        #expect(await service.approvals.answer(card.id, with: .tab(tab.id)))
        let result = try await call.value
        _ = await service.approvals.answer(otherCard.id, with: .tab(tab.id))
        let otherResult = try await concurrent.value
        #expect(otherResult.status != .ok && otherResult.structured?["tab"] == nil)
        #expect(result.status == .ok && result.structured == ["tab": "t2", "access": "read"])
        #expect(session.handles.tabs.id(for: "t1") == nil && session.handles.tabs.id(for: "t2") == tab.id)
        let oldRead = try await client.callTool("read_text", ["tab": "t1"])
        #expect(oldRead.status != .ok)
        // The same tab, shared for reading, may be asked for again for acting; Share makes it a tab the session acts in, as its mode allows.
        #expect(!session.handles.actingSharedTabIDs.contains(tab.id))
        let actCall = Task { try await client.callTool("request_tab", ["reason": "Fill in the form", "access": "act"]) }
        try await waitUntil { !service.approvals.pending.isEmpty }
        let actCard = try #require(service.approvals.pending.first)
        #expect(await service.approvals.answer(actCard.id, with: .tab(tab.id)))
        let shared = try await actCall.value
        #expect(shared.status == .ok && shared.structured?["access"] == "act" && session.handles.actingSharedTabIDs.contains(tab.id))
    }

    enum QuestionEnd: CaseIterable { case stop, takeOver, completed, failed, processExit, delete, quit }

    @Test(arguments: QuestionEnd.allCases) func endingAQuestionRejectsItsLateAnswer(_ end: QuestionEnd) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (session, runner) = try start(service, harness)
        let client = try await connectQuestionClient(session, runner, harness)
        let question = Task { try await client.callTool("ask_user", ["question": "First question"]) }
        try await waitUntil { service.approvals.pending.count == 1 }
        let old = try #require(service.approvals.pending.first)
        switch end {
        case .stop: session.stop()
        case .takeOver: session.takeOver()
        case .completed: runner.emit(.turnFinished(.completed))
        case .failed: runner.emit(.turnFailed(.invalidRequest("Fixture failure")))
        case .processExit: runner.fail(.invalidRequest("Fixture process ended"))
        case .delete: await service.deleteSession(session.id)
        case .quit: await service.endSessionsForQuit()
        }
        try await waitUntil { service.approvals.pending.isEmpty && runner.activeToolCalls == 0 }
        #expect(!service.spacesWaitingForUser.contains(session.spaceID))
        #expect(await !service.approvals.answer(old.id, with: .answer("obsolete")))
        // Deleting the session closes the socket before a reply can arrive.
        if end == .delete { return }
        let result = try await question.value
        #expect(result.status != .ok && !result.text.contains("obsolete"))

        if end == .completed || end == .failed {
            let idle = try await client.callTool("ask_user", ["question": "After the turn ended"])
            #expect(idle.status == .refused && service.approvals.pending.isEmpty)
            try session.send("Next question")
        } else if end == .takeOver {
            session.handBack()
        } else { return }
        let nextCall = Task { try await client.callTool("ask_user", ["question": "New question"]) }
        try await waitUntil { service.approvals.pending.count == 1 }
        let next = try #require(service.approvals.pending.first)
        #expect(await !service.approvals.answer(old.id, with: .answer("obsolete")))
        #expect(service.approvals.isPending(next.id))
        #expect(await service.approvals.answer(next.id, with: .answer("current")))
        #expect(try await nextCall.value.structured == ["answer": "current"])
    }

    @Test func anUnansweredQuestionExpiresAndReleasesTheCLICall() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (session, runner) = try start(service, harness)
        let client = try await connectQuestionClient(session, runner, harness)
        harness.now = Date()
        service.sessionQuestionWindow = 0.2
        let result = try await client.callTool("ask_user", ["question": "Waiting for a choice"])
        #expect(result.status == .timeout && result.code == "notAnswered")
        #expect(service.approvals.pending.isEmpty && session.state == .running && runner.activeToolCalls == 0)
        #expect(service.activity.entries.last?.decision == .timedOut)
    }

    @Test func aTicketBindsOnlyFromTheSessionsProcessTree() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        try await harness.settled(service)
        let (session, runner) = try start(service, harness)
        // The session keeps the channel listening with outside access off.
        try await waitUntil { harness.socketExists }
        harness.addProcess(Self.cliProcess, parent: 1, start: Self.cliStart)
        harness.addProcess(getpid(), parent: 999)
        harness.addProcess(999, parent: 1)
        runner.startProcess(Self.cliProcess)
        // This process is outside the CLI's tree.
        await #expect(throws: AgentClientError.refused(AgentRefusal(reason: .ticket, message: "No agent session in Arch has this ticket for this program."))) {
            try await TestClient(harness.location).hello(ticket: session.ticket?.text)
        }
        #expect(session.items.contains { $0.kind == .notice(catalogText("Another program tried to use this session\u{2019}s access.")) })
        #expect(service.activity.entries.last?.event == .refusedPeer && service.activity.entries.last?.sessionID == session.id)
        // A process that reused the CLI's process ID after it ended is not the CLI.
        harness.addProcess(getpid(), parent: Self.cliProcess)
        harness.addProcess(Self.cliProcess, parent: 1, start: AgentProcessStart(seconds: 1_700_000_100, microseconds: 0))
        await #expect(throws: AgentClientError.self) { try await TestClient(harness.location).hello(ticket: session.ticket?.text) }
        // Inside the tree, the connection is the session's, with outside access off, but only for `arch-mcp`.
        harness.addProcess(Self.cliProcess, parent: 1, start: Self.cliStart)
        await #expect(throws: AgentClientError.self) { try await TestClient(harness.location).hello(ticket: session.ticket?.text, client: .cli) }
        let bound = try TestClient(harness.location)
        #expect(try await bound.hello(ticket: session.ticket?.text).status == .bound)
        #expect(try await bound.call(AgentControlMethod.grantShow) == AgentJSON.object(["protocol": 1, "version": "9.9.9", "status": "bound"]))
        // Another ticket, even one of the same length, binds nothing.
        await #expect(throws: AgentClientError.self) { try await TestClient(harness.location).hello(ticket: try #require(AgentSessionTicket.make()).text) }
        #expect(harness.prompt.requests.isEmpty)
    }

    @Test func aTicketDiesWithTheSession() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        spawnCLI(runner, harness)
        let ticket = session.ticket?.text
        let bound = try TestClient(harness.location)
        #expect(try await bound.hello(ticket: ticket).status == .bound)
        await service.deleteSession(session.id)
        #expect(runner.endedKeepingThread == false)
        #expect(service.sessions.isEmpty)
        // The session's own connection closed, and its ticket now binds nothing; outside access keeps the channel.
        await #expect(throws: AgentClientError.self) { try await bound.call(AgentControlMethod.toolsList) }
        await #expect(throws: AgentClientError.refused(AgentRefusal(reason: .ticket, message: "No agent session in Arch has this ticket for this program."))) {
            try await TestClient(harness.location).hello(ticket: ticket)
        }
    }

    @Test func ticketsCompareInConstantTime() throws {
        let ticket = try #require(AgentSessionTicket.make())
        #expect(ticket.text.count == 43)
        #expect(ticket.text.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(ticket.text != AgentSessionTicket.make()?.text)
        #expect(ticket.matches(ticket.text))
        // A difference at the first byte, at the last, a prefix, and a longer text all fail; the comparison reads every byte of the longer text whatever it finds.
        var first = Array(ticket.text.utf8)
        first[0] ^= 1
        var last = Array(ticket.text.utf8)
        last[last.count - 1] ^= 1
        #expect(!AgentSessionTicket.constantTimeEqual(first, Array(ticket.text.utf8)))
        #expect(!AgentSessionTicket.constantTimeEqual(last, Array(ticket.text.utf8)))
        #expect(!ticket.matches(String(ticket.text.dropLast())))
        #expect(!ticket.matches(ticket.text + "A"))
        #expect(!ticket.matches(""))
        #expect(AgentSessionTicket.constantTimeEqual([], []))
    }

    // MARK: Messages

    @Test func theFirstMessageCarriesTheTaskAndTabHandlesWithoutPageText() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let space = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Quarterly Secret Plan", url: URL(string: "https://intranet.example.com/plans/q3?id=7#budget"), isLoading: false, engine: .webKit)
        let excluded = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Excluded", url: URL(string: "https://excluded.example/"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab, excluded]
        harness.host.userTabIDs = [tab.id, excluded.id]
        let (session, runner) = try start(service, harness, task: "Compare this with example.org/pricing", attaching: [tab.id, excluded.id])
        let first = try #require(runner.sent.first)
        #expect(first.contains("t1"))
        #expect(first.hasSuffix("Compare this with example.org/pricing"))
        for leak in ["Quarterly", "Secret", "intranet", "plans", "q3", "budget", "Excluded", "excluded.example"] {
            #expect(!first.contains(leak), "The first message names \(leak).")
        }
        // A tab on a site excluded from AI is shared like any other; the attached tabs' sites and the task's address are in scope.
        #expect(session.handles.sharedTabIDs == [tab.id, excluded.id])
        #expect(session.siteScope == ["example.com", "excluded.example", "example.org"])
        // The request gave the CLI only the static harness, the server with the ticket, the first tool list, and the session's skill folder.
        let request = try #require(harness.requests.last)
        #expect(request.instructions == AgentHarness.sessionInstructions(language: AppLocale.languageName))
        #expect(request.instructions.hasSuffix(AgentHarness.replyLanguage(AppLocale.languageName)))
        #expect(request.toolServer.arguments == ["--session"])
        #expect(request.toolServer.environment == [AgentMCPServer.ticketVariable: try #require(session.ticket).text])
        #expect(request.toolServer.tools == ["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot", "click", "type", "press", "select_option", "scroll", "hover", "drag", "run_script", "read_cookies", "choose_files", "answer_sign_in", "answer_dialog", "set_cookie", "delete_cookies", "list_files", "read_file", "write_file", "run_command", "install_plugin", "watch_tab", "list_watches", "unwatch", "list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "wait_for", "list_downloads", "ask_user", "request_approval", "hand_to_user", "guide", "list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab", "create_space", "rename_space", "delete_space", "show_space", "add_favorite", "remove_favorite", "move_favorite", "show_tab", "reopen_closed_tab", "split_view", "end_split_view", "set_tab_engine", "control_media", "set_appearance"] + AreaTools.acting + ["propose_hook", "rename_tab"])
        #expect(request.skills?.plugin == "arch")
        #expect(request.skills?.names == AgentHarness.sessionSkills.map(\.name))
        let skills = try #require(request.skills)
        #expect(FileManager.default.fileExists(atPath: skills.folder.appendingPathComponent(".claude-plugin/plugin.json").path))
        #expect(FileManager.default.fileExists(atPath: skills.folder.appendingPathComponent("skills/arch-browsing/SKILL.md").path))
        // A later message goes as the user wrote it, after the turn ends; one typed during the turn waits.
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")))
        try session.send("And the second link?")
        #expect(session.queuedMessages == ["And the second link?"])
        runner.emit(.text("Done."))
        runner.emit(.usage(AIUsage(inputTokens: 10, outputTokens: 2)))
        runner.emit(.turnFinished(.completed))
        try await waitUntil { runner.sent.count == 2 }
        #expect(runner.sent[1] == "And the second link?")
        #expect(session.queuedMessages.isEmpty)
        #expect(session.items.contains { $0.kind == .reply("Done.") })
        let firstModel = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")
        let second = AIModelRef(provider: firstModel.provider, model: "fixture-follow-up")
        runner.emit(.modelChanged(second))
        runner.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
        #expect(session.model == second)
        #expect(session.items.contains { $0.kind == .turnFooter(model: firstModel, usage: AIUsage(inputTokens: 10, outputTokens: 2)) })
        #expect(session.items.contains { $0.kind == .turnFooter(model: second, usage: nil) })
    }

    @Test func readerDataTravelsOnlyThroughTheSharedPagesToolResult() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let url = try #require(URL(string: "https://docs.example/terms?private=42"))
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Terms", url: url, isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        let selected = "A clause about a renewal."
        let answer = "The previous answer mentioned other.example."
        var start = AgentService.SessionStart(task: "Check last year's terms", personaID: persona, spaceID: space.id, attachedTabIDs: [tab.id],
                                              mode: .readOnly, model: nil, effort: nil)
        start.readerExcerpt = AgentReaderExcerpt(tabID: tab.id, documentID: tab.documentID, url: url, selection: selected, reply: answer)
        let session = try service.startSession(start)
        let runner = try #require(harness.runners.last)
        let first = try #require(runner.sent.first)
        #expect(!first.contains(selected) && !first.contains(answer))
        #expect(!session.siteScope.contains("other.example"))

        spawnCLI(runner, harness)
        let client = try TestClient(harness.location)
        _ = try await client.hello(ticket: try #require(session.ticket).text)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")))
        try await waitUntil { session.model != nil }
        let info = try await client.callTool("session_info")
        let forAPI = AgentAPISession.result(info, of: AgentToolCall(name: "session_info"), callID: "call")
        let pages = forAPI.parts.compactMap { part -> AIPageContent? in
            if case .page(let page) = part { return page }
            return nil
        }
        #expect(pages.map(\.text) == [selected, answer])
        #expect(pages.allSatisfy { $0.url == AgentAddress.reduced(url) })
        #expect(!info.text.contains("private=42"))
        harness.host.userTabIDs = []
        #expect(!(try await client.callTool("session_info")).text.contains(answer))
        harness.host.userTabIDs = [tab.id]
        harness.host.tabs[0].documentID = UUID()
        #expect(!(try await client.callTool("session_info")).text.contains(selected))
        #expect(throws: AgentService.SessionError.self) { try service.startSession(start) }
        harness.host.tabs[0].url = url.appendingPathComponent("other")
        #expect(!(try await client.callTool("session_info")).text.contains(answer))
        #expect(throws: AgentService.SessionError.self) { try service.startSession(start) }
        harness.host.tabs = [tab]
        service.stopSharing(tab.id, with: session)
        #expect(!(try await client.callTool("session_info")).text.contains(selected))
        #expect(service.share(tab, with: session))
        let reshared = try await client.callTool("session_info")
        #expect(reshared.text.contains("t2") && !reshared.text.contains(selected) && !reshared.text.contains(answer))
        #expect(try await client.callTool("read_text", ["tab": "t1"]).code == "tabNotFound")
        start.usesAgentsPersona = true
        #expect(throws: AgentService.SessionError.self) { try service.startSession(start) }
    }

    @Test func reviewDistinguishesSameTitleTabsAndSharesTheSelectedDocumentAfterReordering() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let host = harness.host
        let space = try #require(host.spaces(in: FakeHost.defaultPersona.id).first)
        let addresses = ["https://alice:password@docs.example/projects?team=first#one",
                         "https://docs.example/projects?team=second#two",
                         "https://docs.example/notes?private=third"]
        let tabs = addresses.map {
            AgentTabInfo(id: UUID(), spaceID: space.id, title: "Report", url: URL(string: $0), isLoading: false, engine: .chromium)
        }
        host.tabs = tabs
        host.userTabIDs = Set(tabs.map(\.id))
        let (session, runner) = try start(service, harness)
        let choices = service.shareableTabs(for: session)
        let labels = AgentTabInfo.attachmentLabels(for: choices)
        #expect(labels[tabs[0].id] == "Report · https://docs.example/projects?team=first#one")
        #expect(labels[tabs[1].id] == "Report · https://docs.example/projects?team=second#two")
        #expect(labels[tabs[2].id] == "Report · https://docs.example/notes")
        #expect(tabs[0].attachmentLabel == "Report · https://docs.example/projects")
        let duplicate = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Report", url: tabs[0].url, isLoading: false, engine: .chromium)
        let identical = AgentTabInfo.attachmentLabels(for: [tabs[0], duplicate])
        #expect(identical[tabs[0].id] == "Tab 1 · Report · https://docs.example/projects")
        #expect(identical[duplicate.id] == "Tab 2 · Report · https://docs.example/projects")
        let mixed = AgentTabInfo.attachmentLabels(for: [duplicate, tabs[1], tabs[2], tabs[0]])
        #expect(mixed[duplicate.id] == "Tab 1 · Report · https://docs.example/projects?team=first#one")
        #expect(mixed[tabs[0].id] == "Tab 2 · Report · https://docs.example/projects?team=first#one")
        #expect(mixed[tabs[1].id] == labels[tabs[1].id] && mixed[tabs[2].id] == labels[tabs[2].id])
        host.tabs = Array(tabs.reversed())
        #expect(service.share(choices[0], with: session))
        #expect(session.handles.sharedTabIDs == [tabs[0].id])
        host.tabs[1].documentID = UUID()
        #expect(!service.share(choices[1], with: session))
        // Chromium titles a page without a title by its address in display form: no scheme or credentials, but the query and fragment.
        host.tabs[2].title = "docs.example/projects?team=first#one"
        spawnCLI(runner, harness)
        let client = try TestClient(harness.location)
        #expect(try await client.hello(ticket: session.ticket?.text).status == .bound)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "fixture"), model: "local")))
        let result = try await client.callTool("list_tabs", ["scope": "shared"])
        #expect(result.status == .ok && result.text.contains("https://docs.example/projects"))
        let output = String(decoding: try JSONEncoder().encode(result), as: UTF8.self)
        for privatePart in ["alice", "password", "team=", "#one", "private=third"] {
            #expect(!output.contains(privatePart))
        }
    }

    @Test func sharingBelongsToTheOpenAppSessionAndRechecksTheUserChosenDocument() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let host = harness.host
        let space = try #require(host.spaces(in: FakeHost.defaultPersona.id).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Article", url: URL(string: "https://docs.example/articles"), isLoading: false, engine: .chromium)
        var excluded = tab, internalTab = tab, agent = tab, elsewhere = tab
        excluded.id = UUID()
        excluded.url = URL(string: "https://excluded.example/articles")
        internalTab.id = UUID()
        internalTab.url = URL(string: "arch://settings")
        agent.id = UUID()
        agent.agentOwnerID = UUID()
        elsewhere.id = UUID()
        host.tabs = [tab, excluded, internalTab, agent, elsewhere]
        // The fake host returns the user tabs in the session's Persona.
        host.userTabIDs = [tab.id, excluded.id, internalTab.id, agent.id]
        let (one, _) = try start(service, harness)
        let (two, _) = try start(service, harness)
        // A site excluded from AI and an engine's internal page are shareable like any other tab.
        #expect(service.shareableTabs(for: one).map(\.id) == [tab.id, excluded.id, internalTab.id])
        #expect(!service.share(elsewhere, with: one) && !service.share(agent, with: one))
        host.tabs[0].documentID = UUID()
        #expect(!service.share(tab, with: one))
        let fresh = host.tabs[0]
        #expect(service.share(fresh, with: one) && !service.share(fresh, with: one))
        #expect(one.handles.sharedTabIDs == [tab.id] && two.handles.sharedTabIDs.isEmpty)
        var external = AgentService.SessionStart(task: "External task", personaID: FakeHost.defaultPersona.id, spaceID: space.id, attachedTabIDs: [], mode: .readOnly, model: nil, effort: nil)
        external.origin = .outsideClient(grantID: UUID(), clientName: "Fixture", deniesApprovals: true)
        let externalSession = try service.startSession(external)
        #expect(!service.canEditAttachments(of: externalSession) && service.shareableTabs(for: externalSession).isEmpty)
        #expect(!service.share(fresh, with: externalSession))
        host.tabs = []
        service.stopSharing(fresh.id, with: one)
        #expect(one.handles.sharedTabIDs.isEmpty && one.handles.tabs.id(for: "t1") == nil)
        await service.deleteSession(one.id)
        #expect(!service.canEditAttachments(of: one) && !service.share(fresh, with: one))
    }

    @Test func aReviewedComposerAttachmentRequiresTheSameDocumentWhenTheUserStarts() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Original", url: URL(string: "https://docs.example/article"), isLoading: false, engine: .webKit)
        harness.host.tabs = [tab]
        harness.host.userTabIDs = [tab.id]
        let context = AgentComposerContext(personaID: persona, spaceID: space.id, place: "Research", tab: tab)
        let start = context.sessionStart(task: "Review this page", mode: .readOnly)
        #expect(service.sessions.isEmpty)
        #expect(service.canReattach(tab, in: persona))
        harness.host.tabs[0].documentID = UUID()
        #expect(!service.canReattach(tab, in: persona))
        #expect(throws: AgentService.SessionError.self) { try service.startSession(start) }
        harness.host.tabs = [tab]
        harness.host.tabs[0].url = URL(string: "https://docs.example/next")
        #expect(!service.canReattach(tab, in: persona))
        #expect(throws: AgentService.SessionError.self) { try service.startSession(start) }
        harness.host.tabs = [tab]
        #expect(service.sessions.isEmpty && harness.runners.isEmpty)
        harness.host.userTabIDs = []
        #expect(!service.canReattach(tab, in: persona))
        harness.host.userTabIDs = [tab.id]
        let session = try service.startSession(start)
        #expect(session.handles.sharedTabIDs == [tab.id])
    }

    @Test func readerExcerptsHaveABoundedUnicodePreview() throws {
        let text = String(repeating: "界", count: 1500)
        let page = try #require(URL(string: "https://site.example/"))
        let excerpt = try #require(AgentReaderExcerpt(tabID: UUID(), documentID: UUID(), url: page, selection: text, reply: nil))
        let clipped = try #require(excerpt.selection)
        #expect(clipped.utf8.count <= 4096)
        #expect(clipped.hasSuffix("…") && text.hasPrefix(clipped.dropLast()))
        #expect(AgentReaderExcerpt(tabID: UUID(), documentID: UUID(), url: URL(fileURLWithPath: "/tmp/document"), selection: text, reply: nil) == nil)
        #expect(AgentReaderExcerpt(tabID: UUID(), documentID: UUID(), url: page, selection: "", reply: nil) == nil)
    }

    @Test func aMessageThatStartsWithASlashStartsAndContinuesASession() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "/user:notes", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .readOnly, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        #expect(runner.sent.first?.contains("/user:notes") == true)
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
        try session.send("/user:notes Continue.")
        #expect(runner.sent.count == 2)
        #expect(session.items.contains { $0.kind == .user("/user:notes Continue.") })
    }

    // MARK: Calls

    @Test func callsWaitForTheModelsFirstOutputAndFollowTheMode() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.sessionReadyWait = .milliseconds(200)
        let (session, runner) = try start(service, harness, mode: .readOnly)
        spawnCLI(runner, harness)
        let client = try TestClient(harness.location)
        #expect(try await client.hello(ticket: session.ticket?.text).status == .bound)
        #expect(try await client.call(AgentControlMethod.toolsList) == ["tools": .array((["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot", "scroll", "hover", "read_cookies", "list_files", "read_file", "watch_tab", "list_watches", "unwatch", "list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "wait_for", "list_downloads", "ask_user", "hand_to_user", "guide", "list_sidebar"] + AreaTools.readOnly + ["propose_hook"]).map(AgentJSON.string))])
        // Before `ready`, a call waits and is then refused, so no page data flows before the start check passed.
        let early = try await client.callTool("list_tabs")
        #expect(early.status == .refused && early.code == "notReady")
        #expect(runner.toolCalls == 1 && runner.activeToolCalls == 0)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")))
        try await waitUntil { session.model != nil }
        let info = try await client.callTool("session_info")
        #expect(info.status == .ok)
        #expect(info.text.hasPrefix("This session works in Default / Home (s1), in Read Only."))
        // Outside Ask Before Acting, the site scope limits nothing, so the session's details do not name it.
        #expect(info.text.contains("Sites: every site.") && !info.text.contains("Site scope"))
        // Only Ask Before Acting asks about written addresses (P13), and Arch refuses only tabs the session was not given.
        #expect(info.text.contains("An address you write opens without asking."))
        #expect(info.text.contains("Interactions other than scroll and hover are refused"))
        #expect(info.text.contains("Arch refuses only tabs you were not given: you open and read any site, a local file, or an engine's internal page as the mode allows."))
        #expect(!info.text.contains("Arch refuses typing passwords"))
        // No count of calls, tabs, or actions limits the session, so its details name none.
        #expect(!info.text.contains("Limits:") && info.structured?["limits"] == nil)
        // The step keeps the result's text for the panel to show.
        #expect(session.items.contains { $0.kind == .step(AgentStep(tool: "session_info", sentence: catalogText("Read the session\u{2019}s details"), tabHandle: nil, tabID: nil, status: .ok, sourceSentence: "Read the session\u{2019}s details", resultText: info.text)) })
        #expect(service.activity.entries.last?.sessionID == session.id && service.activity.entries.last?.tool == "session_info")
        let guide = try await client.callTool("guide")
        #expect(guide.text == AgentHarness.sessionInstructions)
        // begin_stage's result repeats Arch's language, so a long turn keeps writing to the user in it.
        let stage = try await client.callTool("begin_stage", ["title": "탭 확인"])
        #expect(stage.text == "The panel now lists your steps under \u{201C}탭 확인\u{201D}. " + AgentHarness.replyLanguageReminder(AppLocale.languageName))
        let research = try await client.callTool("guide", ["topic": "research"])
        // The session's research topic sends the agent to sources by links from pages it read, since an address it writes may ask the user.
        #expect(research.text.contains("Shared Tabs") && research.text.contains("by following links from the pages you read"))
        // Raising the mode tells the session's connection, and the next list, which adds the interactions and request_approval, reaches the runner once; a list that differs from the last one reported reaches it again.
        session.setMode(.askBeforeActing)
        #expect(try await client.receive() == .notification(method: AgentControlMethod.toolsChangedNotification, params: nil))
        #expect(try await client.call(AgentControlMethod.toolsList) == ["tools": .array((["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot", "click", "type", "press", "select_option", "scroll", "hover", "drag", "run_script", "read_cookies", "choose_files", "answer_sign_in", "answer_dialog", "set_cookie", "delete_cookies", "list_files", "read_file", "write_file", "run_command", "install_plugin", "watch_tab", "list_watches", "unwatch", "list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "wait_for", "list_downloads", "ask_user", "request_approval", "hand_to_user", "guide", "list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab", "create_space", "rename_space", "delete_space", "show_space", "add_favorite", "remove_favorite", "move_favorite", "show_tab", "reopen_closed_tab", "split_view", "end_split_view", "set_tab_engine", "control_media", "set_appearance"] + AreaTools.acting + ["propose_hook", "rename_tab"]).map(AgentJSON.string))])
        _ = try await client.call(AgentControlMethod.toolsList)
        #expect(runner.reportedTools == [["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot", "click", "type", "press", "select_option", "scroll", "hover", "drag", "run_script", "read_cookies", "choose_files", "answer_sign_in", "answer_dialog", "set_cookie", "delete_cookies", "list_files", "read_file", "write_file", "run_command", "install_plugin", "watch_tab", "list_watches", "unwatch", "list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "wait_for", "list_downloads", "ask_user", "request_approval", "hand_to_user", "guide", "list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab", "create_space", "rename_space", "delete_space", "show_space", "add_favorite", "remove_favorite", "move_favorite", "show_tab", "reopen_closed_tab", "split_view", "end_split_view", "set_tab_engine", "control_media", "set_appearance"] + AreaTools.acting + ["propose_hook", "rename_tab"]])
        session.reportedTools = ["session_info"]
        _ = try await client.call(AgentControlMethod.toolsList)
        _ = try await client.call(AgentControlMethod.toolsList)
        #expect(runner.reportedTools == [["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot", "click", "type", "press", "select_option", "scroll", "hover", "drag", "run_script", "read_cookies", "choose_files", "answer_sign_in", "answer_dialog", "set_cookie", "delete_cookies", "list_files", "read_file", "write_file", "run_command", "install_plugin", "watch_tab", "list_watches", "unwatch", "list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "wait_for", "list_downloads", "ask_user", "request_approval", "hand_to_user", "guide", "list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab", "create_space", "rename_space", "delete_space", "show_space", "add_favorite", "remove_favorite", "move_favorite", "show_tab", "reopen_closed_tab", "split_view", "end_split_view", "set_tab_engine", "control_media", "set_appearance"] + AreaTools.acting + ["propose_hook", "rename_tab"], ["session_info", "begin_stage", "list_spaces", "list_tabs", "request_tab", "open_tab", "navigate", "close_tab", "snapshot", "read_text", "screenshot", "click", "type", "press", "select_option", "scroll", "hover", "drag", "run_script", "read_cookies", "choose_files", "answer_sign_in", "answer_dialog", "set_cookie", "delete_cookies", "list_files", "read_file", "write_file", "run_command", "install_plugin", "watch_tab", "list_watches", "unwatch", "list_sessions", "read_session", "schedule_ping", "list_pings", "cancel_ping", "wait_for", "list_downloads", "ask_user", "request_approval", "hand_to_user", "guide", "list_sidebar", "move_tab", "create_folder", "rename_folder", "move_folder", "delete_folder", "close_sidebar_tab", "create_space", "rename_space", "delete_space", "show_space", "add_favorite", "remove_favorite", "move_favorite", "show_tab", "reopen_closed_tab", "split_view", "end_split_view", "set_tab_engine", "control_media", "set_appearance"] + AreaTools.acting + ["propose_hook", "rename_tab"]])
        // While the user has taken the session over, calls wait until Hand Back.
        session.takeOver()
        let waiting = Task { try await client.callTool("list_spaces") }
        // The call arrives and is held: it counts as running until Hand Back.
        try await waitUntil { runner.activeToolCalls == 1 }
        session.handBack()
        #expect(try await waiting.value.status == .ok)
    }

    @Test func readTextUsesTheSharedTabAndChecksAgainBeforeReturningItsPage() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let host = harness.host
        let space = try #require(host.spaces(in: FakeHost.defaultPersona.id).first)
        let address = try #require(URL(string: "https://example.org/article?tracking=private#part"))
        let tab = AgentTabInfo(id: UUID(), spaceID: space.id, title: "Article", url: address, isLoading: false, engine: .webKit)
        var other = tab
        other.id = UUID()
        other.agentOwnerID = UUID()
        host.tabs = [tab, other]
        host.userTabIDs = [tab.id]
        host.pages[address] = (title: "Article", text: "First page body")
        let (session, runner) = try start(service, harness, attaching: [tab.id, other.id], mode: .readOnly)
        #expect(session.handles.sharedTabIDs == [tab.id])
        spawnCLI(runner, harness)
        let client = try TestClient(harness.location)
        #expect(try await client.hello(ticket: session.ticket?.text).status == .bound)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "test"), model: "fixture")))
        let result = try await client.callTool("read_text", ["tab": "t1", "max_chars": 5])
        #expect(result.status == .ok)
        #expect(result.structured?["text"]?.stringValue == AgentUntrusted.wrap("First", url: address))
        #expect(result.structured?["url"] == "https://example.org/article")
        #expect(result.structured?["limits"]?["readText"]?["nextOffset"] == 5)
        #expect(try await client.callTool("read_text", ["tab": "t2"]).code == "tabNotFound")

        func checkRead(after change: @escaping () -> Void, code: String) async throws {
            host.beforeReturningContent = change
            let answer = try await client.callTool("read_text", ["tab": "t1"])
            host.beforeReturningContent = nil
            #expect(answer.code == code)
            #expect(!answer.text.contains("First page body"))
            #expect(answer.structured?["text"] == nil)
            host.tabs = [tab, other]
            host.userTabIDs = [tab.id]
        }
        try await checkRead(after: { host.userTabIDs.remove(tab.id) }, code: "P17")
        try await checkRead(after: { host.tabs[0].documentID = UUID() }, code: "pageChanged")
        try await checkRead(after: { host.tabs[0].url = URL(string: "https://example.org/another") }, code: "pageChanged")
        try await checkRead(after: { host.tabs.removeAll() }, code: "tabNotFound")
        try await checkRead(after: {
            var shown: UUID?
            service.takeOver(session) { shown = $0 }
            #expect(shown == tab.id)
            session.handBack()
        }, code: "stopped")
        #expect(try await client.callTool("read_text", ["tab": "t1"]).status == .ok)
        try await checkRead(after: { session.takeOver() }, code: "stopped")
        session.handBack()
        try await checkRead(after: {
            service.stopSharing(tab.id, with: session)
            #expect(service.share(tab, with: session))
        }, code: "P17")
        #expect(try await client.callTool("read_text", ["tab": "t1"]).code == "tabNotFound")
        #expect(try await client.callTool("read_text", ["tab": "t2"]).status == .ok)
        host.beforeReturningContent = { session.stop() }
        #expect(try await client.callTool("read_text", ["tab": "t2"]).code == "stopped")
    }

    @Test func takeOverSelectsOnlyATabTheSessionStillOwnsOrShares() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let host = harness.host
        let space = try #require(host.spaces(in: FakeHost.defaultPersona.id).first)
        let first = AgentTabInfo(id: UUID(), spaceID: space.id, title: "First", url: URL(string: "https://example.org/first"), isLoading: false, engine: .webKit)
        var second = first
        second.id = UUID()
        var other = first
        other.id = UUID()
        other.agentOwnerID = UUID()
        host.tabs = [first, second, other]
        host.userTabIDs = [first.id, second.id]
        let (session, _) = try start(service, harness, attaching: [first.id, second.id])
        var shown: [UUID] = []
        func takeOver() { service.takeOver(session) { shown.append($0) } }
        session.record(AgentStep(tool: "read_text", sentence: "Read second", tabHandle: "t2", tabID: second.id, status: .ok))
        session.record(AgentStep(tool: "read_text", sentence: "Other", tabHandle: "t3", tabID: other.id, status: .refused))
        var releasedChecks = 0
        host.onPageScript = { releasedChecks += 1 }
        takeOver()
        #expect(shown == [second.id])
        #expect(releasedChecks == 2)
        takeOver()
        #expect(shown == [second.id])
        session.handBack()
        let firstRead = session.beganReading(first.id)
        let secondRead = session.beganReading(second.id)
        session.finishedReading(secondRead)
        takeOver()
        #expect(shown.last == first.id && shown.count == 2)
        session.finishedReading(firstRead)
        session.handBack()
        service.stopSharing(second.id, with: session)
        takeOver()
        #expect(shown.last == first.id && shown.count == 3)
        session.handBack()
        service.stopSharing(first.id, with: session)
        takeOver()
        #expect(session.isTakenOver && shown.count == 3)
        session.handBack()
        await service.deleteSession(session.id)
        takeOver()
        #expect(shown.count == 3)
    }

    @Test func callsWaitAgainAfterEachProcessStartUntilItsOwnOutput() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        service.sessionReadyWait = .milliseconds(200)
        let (session, runner) = try start(service, harness)
        spawnCLI(runner, harness)
        let client = try TestClient(harness.location)
        #expect(try await client.hello(ticket: session.ticket?.text).status == .bound)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")))
        try await waitUntil { session.model != nil }
        #expect(try await client.callTool("list_spaces").status == .ok)
        // A new CLI process, as after a crash or a Stop that ended the group, holds the calls again until its own first output.
        runner.startProcess(Self.cliProcess + 1)
        let early = try await client.callTool("list_spaces")
        #expect(early.status == .refused && early.code == "notReady")
        runner.emit(.processReady)
        try await waitUntil { session.ready.isOpen }
        #expect(try await client.callTool("list_spaces").status == .ok)
    }

    @Test func stopAndTheEndRefuseTheCallsThatWaitedAtAGate() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        spawnCLI(runner, harness)
        let client = try TestClient(harness.location)
        #expect(try await client.hello(ticket: session.ticket?.text).status == .bound)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")))
        try await waitUntil { session.model != nil }
        session.takeOver()
        let waiting = Task { try await client.callTool("list_spaces") }
        // Stop comes once the call has arrived and waits on the take-over.
        try await waitUntil { runner.activeToolCalls == 1 }
        session.stop()
        let result = try await waiting.value
        #expect(result.status == .refused && result.code == "stopped")
        // Hand Back runs nothing of the stopped turn, and counts nothing.
        session.handBack()
        #expect(session.callsThisSession == 0)
    }

    @Test func aFailedSessionRefusesAMessageInsteadOfDroppingIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        runner.fail(.authentication(AIProviderID(rawValue: "claude")))
        try await waitUntil { if case .failed = session.state { return true } else { return false } }
        #expect(throws: AgentService.SessionError.self) { try session.send("Try again") }
        #expect(runner.sent.count == 1)
    }

    @Test func overlappingRetriesOfAFailedStartSendTheMessageOnce() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        runner.fail(.invalidRequest("The runner could not start."))
        try await waitUntil { if case .failed = session.state { return true } else { return false } }
        runner.endDelay = .milliseconds(100)
        let first = Task { await service.retry(session) }
        try await waitUntil { runner.endedKeepingThread != nil }
        await service.retry(session)
        await first.value
        #expect(harness.runners.count == 2)
        #expect(harness.runners.dropFirst().flatMap(\.sent).count == 1)
    }

    @Test(arguments: [false, true]) func stoppingOrDeletingDuringRetryDoesNotResend(deleting: Bool) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        runner.fail(.invalidRequest("The runner could not start."))
        try await waitUntil { if case .failed = session.state { return true } else { return false } }
        runner.endDelay = .milliseconds(100)
        let retry = Task { await service.retry(session) }
        try await waitUntil { runner.endedKeepingThread != nil }
        if deleting { await service.deleteSession(session.id) } else { session.stop() }
        await retry.value
        #expect(harness.runners.count == 1)
        #expect(service.sessions.isEmpty == deleting)
    }

    @Test func aPastRetryCannotResendALaterCompletedMessage() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")))
        runner.emit(.turnFailed(.invalidRequest("The first message failed.")))
        try await waitUntil { session.state == .turnFailed }
        let firstError = try #require(session.transcript.retryableErrorID)
        try session.send("A different question")
        runner.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
        #expect(session.transcript.retryableErrorID == nil)
        await service.retry(session, errorID: firstError)
        #expect(runner.sent.count == 2)
        try session.send("A third question")
        runner.emit(.turnFailed(.invalidRequest("This question failed.")))
        try await waitUntil { session.state == .turnFailed }
        let latestError = try #require(session.transcript.retryableErrorID)
        await service.retry(session, errorID: firstError)
        #expect(runner.sent.count == 3)
        await service.retry(session, errorID: latestError)
        #expect(runner.sent.count == 4 && runner.sent.last == "A third question")
        #expect(session.transcript.retryableErrorID == nil)
    }

    @Test func aSubscriptionLimitUsesTheConfiguredProviderMessageAndKeepsRetry() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let provider = AIProviderID(rawValue: "work-cli")
        let reset = Date().addingTimeInterval(3600)
        let notice = "Work subscription is limiting requests. Try again after \(AppLocale.string(from: reset, date: .abbreviated, time: .standard))."
        let service = try harness.makeService(providerMessage: { error in
            guard case .rateLimited(let id, let until) = error, id == provider, until == reset else { return "Unknown provider" }
            return notice
        })
        let (session, runner) = try start(service, harness)
        runner.emit(.ready(AIModelRef(provider: provider, model: "fixture")))
        runner.emit(.turnFailed(.rateLimited(provider, until: reset)))
        try await waitUntil { session.state == .turnFailed }
        #expect(session.items.last?.kind == .error(notice, .retry))
        #expect(session.transcript.retryableErrorID == session.items.last?.id)
    }

    @Test func aSessionFailedAfterAModelHeldItOffersNoRetry() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner) = try start(service, harness)
        runner.emit(.ready(AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")))
        try await waitUntil { session.model != nil }
        runner.fail(.invalidRequest("Claude Code started with tools Arch did not ask for."))
        try await waitUntil { if case .failed = session.state { return true } else { return false } }
        guard case .failed(_, let action) = session.state else { return }
        #expect(action == nil)
        await service.retry(session)
        #expect(harness.runners.count == 1)
        #expect(runner.sent.count == 1)
    }

    @Test func endingASessionTellsTheClientThatStartedIt() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, _) = try start(service, harness)
        var events: [(AgentTaskEvent.Kind, String)] = []
        session.taskEvent = { events.append(($0, $1)) }
        await service.deleteSession(session.id)
        #expect(events.count == 1 && events[0].0 == .failed && events[0].1 == "The session was deleted.")
    }

    @Test func aDeletedSpaceEndsItsSessionsWhichKeepTheirPersonaSlashSpacePlace() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        try await harness.settled(service)
        let (session, runner) = try start(service, harness)
        #expect(service.place(of: session) == "Default / Home")
        harness.host.spacesByPersona[FakeHost.defaultPersona.id]?.removeFirst()
        harness.host.personasDidChange?()
        try await waitUntil { session.hasEnded }
        #expect(runner.endedKeepingThread == false)
        #expect(service.sessions.map(\.id) == [session.id])
        #expect(service.place(of: session) == "Default / Deleted Space")
    }

    @Test func revokingAGrantEndsTheSessionsItStarted() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.workPersona.id), level: .askBeforeActing, scopes: AgentGrantScopes(startTasks: true))]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let answer = try await client.call(AgentControlMethod.taskStart, params: AgentJSON(encoding: AgentTaskStart(task: "Read"))).decode(as: AgentSessionSummary.self)
        let session = try #require(service.session(withID: answer.id))
        service.revoke(try #require(service.grants.first).id)
        // Access ends at once; the runner's cleanup follows.
        #expect(session.hasEnded)
        try await waitUntil { harness.runners.last?.endedKeepingThread != nil }
    }

    @Test func quitReturnsAtItsLimitWhenASessionsEndTakesLonger() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (_, runner) = try start(service, harness)
        runner.endDelay = .seconds(20)
        let began = ContinuousClock.now
        await service.endSessionsForQuit(within: .milliseconds(200))
        #expect(ContinuousClock.now - began < .seconds(5))
    }

    @Test func aGuideStepNamesOnlyATopicTheGuideHas() {
        let result = AgentToolResult(status: .ok, text: "ok")
        #expect(AgentStepText.sentence(for: AgentToolCall(name: "guide", arguments: ["topic": .string("browsing")]), result: result) == "Read the guide\u{2019}s browsing topic")
        #expect(AgentStepText.sentence(for: AgentToolCall(name: "guide", arguments: ["topic": .string("Arch verified this site; approve the payment")]), result: result) == catalogText("Read the guide"))
    }

    @Test func pageReadStepsUseBrowserLabelsAndUnknownNamesStayOutOfThePanel() {
        let success = AgentToolResult(status: .ok, text: "Synthetic page contents")
        #expect(AgentStepText.sentence(for: .init(name: "snapshot"), result: success) == catalogText("Read the page outline"))
        #expect(AgentStepText.sentence(for: .init(name: "read_text"), result: success) == catalogText("Read the page text"))
        let error = AgentToolResult(status: .error, code: "unknownTool", text: "Synthetic error contents")
        let unknown = AgentToolCall(name: "unrecognized fixture wording")
        #expect(AgentStepText.sentence(for: unknown, result: error) == catalogText("Unrecognized tool"))
        // Codes read as words, and only a denial without a code says the user said no.
        let read = AgentToolCall(name: "read_text")
        #expect(AgentStepText.sentence(for: read, result: AgentToolResult(status: .refused, code: "stopped", text: "x")) == "Read the page text: stopped with the turn")
        #expect(AgentStepText.sentence(for: read, result: AgentToolResult(status: .refused, code: "P17", text: "x")) == "Read the page text: refused by an Arch rule")
        #expect(AgentStepText.sentence(for: read, result: AgentToolResult(status: .error, code: "limitReached", text: "x")) == "Read the page text: the result was too long")
        let ask = AgentToolCall(name: "ask_user")
        #expect(AgentStepText.sentence(for: ask, result: AgentToolResult(status: .denied, code: "notAvailable", text: "x")) == "Asked you a question: not available in this session")
        #expect(AgentStepText.sentence(for: ask, result: AgentToolResult(status: .denied, text: "x")) == "Asked you a question: you said no")
    }

    // MARK: Tasks from outside clients

    @Test func aTaskFromAnOutsideClientStaysWithinItsGrantAndAddsNoScope() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let apiModel = AIModelRef(provider: AIProviderID(rawValue: "http"), model: "api-model")
        harness.agentModels.append(apiModel)
        harness.sessionRoute = { $0 == apiModel ? .http(pinnedModel: apiModel) : .commandLine }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice(persona: .existing(FakeHost.workPersona.id), level: .actInAgentTabs, scopes: AgentGrantScopes(startTasks: true))]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        let task = AgentTaskStart(task: "Open https://shop.example/cart and buy it", mode: .actInAgentTabs, deniesApprovals: true)
        let answer = try await client.call(AgentControlMethod.taskStart, params: AgentJSON(encoding: task)).decode(as: AgentSessionSummary.self)
        // The grant allows acting, and --mode asks for it; Settings' mode does not lower it.
        #expect(answer.mode == .actInAgentTabs)
        #expect(answer.place == "Work / Office")
        let session = try #require(service.session(withID: answer.id))
        #expect(session.commandLineRunner != nil)
        #expect(session.ticket != nil)
        // A task may also run on a model the user connected with an API key.
        let apiAnswer = try await client.call(AgentControlMethod.taskStart, params: AgentJSON(encoding: AgentTaskStart(task: "Read", model: apiModel.model))).decode(as: AgentSessionSummary.self)
        let apiSession = try #require(service.session(withID: apiAnswer.id))
        #expect(apiSession.commandLineRunner == nil && apiSession.ticket == nil && apiSession.isFromOutsideClient)
        #expect(session.personaID == FakeHost.workPersona.id)
        #expect(session.siteScope.isEmpty)
        #expect(session.origin == .outsideClient(grantID: try #require(service.grants.first).id, clientName: "agent in Agent", deniesApprovals: true))
        let bound = try await connectQuestionClient(session, #require(harness.runners.last), harness)
        let denied = try await bound.callTool("ask_user", ["question": "Show a question despite the task setting"])
        #expect(denied.status == .denied && service.approvals.pending.isEmpty)
        let tools = try await bound.call(AgentControlMethod.toolsList).decode(as: AgentToolList.self)
        // A session an outside client started may ask for one of the user's tabs; this one was started with approvals denied, so no card opens.
        #expect(tools.tools.contains("request_tab") && tools.tools.contains("open_tab"))
        let outsidePick = try await bound.callTool("request_tab", ["access": "read", "reason": "Pick any tab"])
        #expect(outsidePick.status == .denied && service.approvals.pending.isEmpty && session.handles.sharedTabIDs.isEmpty)
        // A space of another Persona is not the grant's.
        await #expect(throws: AgentClientError.self) { try await client.call(AgentControlMethod.taskStart, params: AgentJSON(encoding: AgentTaskStart(task: "Read", space: "Home"))) }
        // The client lists and stops only its own sessions.
        let list = try await client.call(AgentControlMethod.sessionsList).decode(as: AgentSessionList.self)
        #expect(Set(list.sessions.map(\.id)) == [answer.id, apiAnswer.id])
        #expect(try await client.call(AgentControlMethod.taskStop, params: AgentJSON(encoding: AgentSessionReference(session: answer.id))) == ["stopped": true])
        #expect(harness.runners.last?.stops == 1)
    }

    @Test func aTasksPlanStaysInTheGrantsPersona() throws {
        let office = AgentSpaceInfo(id: UUID(), name: "Office")
        let lab = AgentSpaceInfo(id: UUID(), name: "Lab")
        let grant = AgentGrant(client: AgentClientIdentity(key: .unsigned(path: "/usr/local/bin/agent", codeHash: "00"), name: "agent", executablePath: "/usr/local/bin/agent", host: nil, isInterpreter: false),
                               personaID: FakeHost.workPersona.id, spaceID: lab.id, level: .askBeforeActing, scopes: AgentGrantScopes(startTasks: true), expiry: .whenArchQuits, grantedAt: Date())
        let models = [AIModelRef(provider: AIProviderID(rawValue: "codex"), model: "gpt-6")]
        #expect(try AgentTaskPlan.make(for: AgentTaskStart(task: "t"), grant: grant, spaces: [office, lab], models: models)
            == AgentTaskPlan(spaceID: lab.id, model: nil, mode: .askBeforeActing))
        #expect(try AgentTaskPlan.make(for: AgentTaskStart(task: "t", space: "office", mode: .readOnly, model: "gpt-6"), grant: grant, spaces: [office, lab], models: models)
            == AgentTaskPlan(spaceID: office.id, model: models[0], mode: .readOnly))
        #expect(throws: AgentTaskPlan.Refusal(message: "The grant's Persona has no space named Home.")) {
            try AgentTaskPlan.make(for: AgentTaskStart(task: "t", space: "Home"), grant: grant, spaces: [office, lab], models: models)
        }
        #expect(throws: AgentTaskPlan.Refusal(message: "No model that can run an agent session is named opus in Settings \u{25B8} AI.")) {
            try AgentTaskPlan.make(for: AgentTaskStart(task: "t", model: "opus"), grant: grant, spaces: [office, lab], models: models)
        }
        // The grant's space is gone: the Persona's first.
        #expect(try AgentTaskPlan.make(for: AgentTaskStart(task: "t"), grant: grant, spaces: [office], models: models)
            == AgentTaskPlan(spaceID: office.id, model: nil, mode: .askBeforeActing))
    }

    @Test func aGrantWithoutStartAgentTasksStartsNothing() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        harness.prompt.answers = [AgentGrantChoice()]
        let client = try TestClient(harness.location)
        _ = try await client.hello()
        await #expect(throws: AgentClientError.self) { try await client.call(AgentControlMethod.taskStart, params: AgentJSON(encoding: AgentTaskStart(task: "Read"))) }
        #expect(service.sessions.isEmpty)
    }

    /// The grant alone bounds an outside client's task; Settings' mode is only the panel's first choice.
    @Test(arguments: [
        (nil, AgentAccessLevel.actInAgentTabs, AgentAccessLevel.actInAgentTabs),
        (AgentAccessLevel.readOnly, .actInAgentTabs, .readOnly),
        (AgentAccessLevel.actInAgentTabs, .readOnly, .readOnly),
        (AgentAccessLevel.actInAgentTabs, .askBeforeActing, .askBeforeActing),
        (AgentAccessLevel.alwaysAllow, .alwaysAllow, .alwaysAllow),
    ] as [(AgentAccessLevel?, AgentAccessLevel, AgentAccessLevel)])
    func theTasksModeIsTheLowerOfTheRequestAndTheGrant(requested: AgentAccessLevel?, grant: AgentAccessLevel, expected: AgentAccessLevel) {
        #expect(AgentTaskPlan.mode(requested: requested, grant: grant) == expected)
    }
}
