// Arch's window cards, which replace the system's alerts and sheets for questions about a whole window: Return presses the default button and never a destructive one, Escape the cancel button, a button that needs a field's text waits for it, the fields' values reach the answer, a card shows over its window's layer or, without a window, in a panel of its own, and a card ends without an answer when its window closes or Arch quits. A quit that asks on a card answers AppKit later, asks again when the work it stops grew, and a card that follows another gives the keys back to what had them before the first (`QuitConfirmation`). No window is shown except the panel.
import AppKit
import SwiftUI
import Testing
@testable import Browsing

@MainActor @Suite(.serialized) struct WindowCardTests {
    /// A window that is never shown, whose layer's queue is registered as a browser window's is.
    private func registeredWindow() -> (NSWindow, WindowCardQueue) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let queue = WindowCardQueue()
        WindowCards.register(queue, for: window)
        return (window, queue)
    }

    @Test func returnPressesTheDefaultButtonAndEscapeTheCancelButton() {
        let (window, queue) = registeredWindow()
        var answers: [WindowCardAnswer?] = []
        WindowCards.show(.confirm(title: "Set as default?", message: nil, action: "Set"), on: window) { answers.append($0) }
        WindowCards.show(.confirm(title: "Again?", message: nil, action: "Again"), on: window) { answers.append($0) }
        #expect(WindowCards.isShowing(on: window))
        #expect(queue.entries.count == 2)
        queue.pressReturn()
        #expect(answers == [WindowCardAnswer(buttonID: WindowCard.actionID, fieldValues: [:])])
        queue.pressEscape()
        #expect(answers.last??.buttonID == WindowCard.cancelID)
        #expect(!WindowCards.isShowing(on: window))
    }

    @Test func returnNeverPressesADestructiveButton() throws {
        let (window, queue) = registeredWindow()
        var answer: WindowCardAnswer??
        WindowCards.show(.confirm(title: "Delete?", message: nil, action: "Delete", isDestructive: true), on: window) { answer = .some($0) }
        let content = try #require(queue.current?.content)
        #expect(content.buttons.first { $0.id == WindowCard.actionID }?.isDestructive == true)
        // Return presses Cancel, as on the tab's Clear Site Data card.
        queue.pressReturn()
        #expect(answer??.buttonID == WindowCard.cancelID)

        // A card that names its destructive button as the default one gets nothing from Return.
        var other: WindowCardAnswer??
        let card = WindowCard(title: "Quit Without Saving?", buttons: [WindowCard.Button(id: "keep", title: "Keep Working"), WindowCard.Button(id: "quit", title: "Quit", isDestructive: true)],
                              defaultButtonID: "quit", cancelButtonID: "keep")
        WindowCards.show(card, on: window) { other = .some($0) }
        queue.pressReturn()
        #expect(other == nil)
        #expect(queue.current != nil)
        queue.pressEscape()
        #expect(other??.buttonID == "keep")
    }

    @Test func aTextFieldPassesItsTextAndItsButtonWaitsForIt() throws {
        let (window, queue) = registeredWindow()
        var answer: WindowCardAnswer??
        WindowCards.show(.textInput(title: "New Persona", message: nil, label: "Persona Name", value: "", action: "Create"), on: window) { answer = .some($0) }
        let state = try #require(queue.current)
        #expect(state.content.focusedFieldID == WindowCard.textFieldID)
        // Create stays dimmed while the field holds only spaces, so Return does nothing.
        state.fieldValues[WindowCard.textFieldID] = "   "
        queue.pressReturn()
        #expect(answer == nil)
        state.fieldValues[WindowCard.textFieldID] = "  Work "
        queue.pressReturn()
        let given = try #require(answer ?? nil)
        #expect(given.isAction)
        #expect(given.text() == "Work")
    }

    @Test func aChoiceFieldPassesTheChosenIndex() throws {
        let (window, queue) = registeredWindow()
        var answer: WindowCardAnswer??
        let fields = [WindowCard.Field(id: "range", label: "Time Range", kind: .choice(["Hour", "Today", "All"], selected: 1)),
                      WindowCard.Field(id: "scope", label: "Persona", kind: .choice(["Work", "Every Persona"], selected: 9))]
        WindowCards.show(.confirm(title: "Clear History", message: nil, action: "Clear", fields: fields), on: window) { answer = .some($0) }
        let state = try #require(queue.current)
        #expect(state.fieldValues == ["range": "1", "scope": "0"])
        #expect(state.content.focusedFieldID == nil)
        state.fieldValues["range"] = "2"
        queue.pressReturn()
        let given = try #require(answer ?? nil)
        #expect(given.choice("range") == 2)
        #expect(given.choice("scope") == 0)
    }

    @Test func withoutAWindowTheCardShowsInItsOwnPanel() throws {
        _ = NSApplication.shared
        var answer: WindowCardAnswer??
        WindowCards.show(.confirm(title: "Quit Arch?", message: "A download has not finished.", action: "Quit"), on: nil) { answer = .some($0) }
        #expect(WindowCards.isShowingPanel)
        let panel = try #require(WindowCards.panel)
        #expect(panel.isVisible)
        #expect(panel.canBecomeKey)
        try #require(WindowCards.panelQueue).pressReturn()
        #expect(answer??.isAction == true)
        #expect(!WindowCards.isShowingPanel)
        #expect(WindowCards.panel == nil)
        #expect(!panel.isVisible)
    }

    @Test func aCardEndsWithoutAnAnswerWhenItsWindowClosesOrArchQuits() {
        // The layer's queue lives as long as its window's model, which the registry does not keep.
        let (window, queue) = registeredWindow()
        var answers: [WindowCardAnswer?] = []
        WindowCards.show(.notice(title: "Couldn’t Save Site Rule", message: nil), on: window) { answers.append($0) }
        // AppKit posts this as the window closes; a window that never showed does not close through AppKit here.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        #expect(answers == [nil])
        let (other, otherQueue) = registeredWindow()
        WindowCards.show(.notice(title: "Notice", message: nil), on: other) { answers.append($0) }
        let handle = WindowCards.show(.notice(title: "Second", message: nil), on: other) { answers.append($0) }
        handle.dismiss()
        #expect(answers.count == 2)
        #expect(WindowCards.isShowing(on: other))
        WindowCards.dismissAll()
        #expect(answers == [nil, nil, nil])
        #expect(!WindowCards.isShowing(on: other))
        withExtendedLifetime((queue, otherQueue)) {}
    }

    @Test func aCardThatEndsStopsShowingAtOnceAndItsLeavingLayerTakesNoClicks() throws {
        let queue = WindowCardQueue()
        let content = NSViewController()
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let container = WindowCardContainerController(content: content, queue: queue)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = container
        WindowCards.register(queue, for: window)
        // The cards' layer lies over the window's whole content, above the window's own view.
        let host = try #require(container.view.subviews.last as? WindowCardHostView)
        #expect(container.view.subviews.first === content.view)
        #expect(host.frame == container.view.bounds)
        #expect(host.hitTest(NSPoint(x: 10, y: 10)) == nil)
        var answered = false
        WindowCards.show(.confirm(title: "Clear History", message: nil, action: "Clear", isDestructive: true), on: window) { _ in answered = true }
        #expect(WindowCards.isShowing(on: window))
        queue.pressEscape()
        #expect(answered)
        // A command right after the card ends finds the window free, and a click during the card's departure reaches the window.
        #expect(!WindowCards.isShowing(on: window))
        #expect(host.hitTest(NSPoint(x: 10, y: 10)) == nil)
    }

    @Test func aContainerForAnotherWindowLocksItsCloseButtonWhileACardShows() throws {
        let content = NSViewController()
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        // The container registers its layer as it joins the window, as Settings' and onboarding's do.
        window.contentViewController = WindowCardContainerController(content: content)
        #expect(content.view.window === window)
        let close = try #require(window.standardWindowButton(.closeButton))
        #expect(close.isEnabled)
        var answered = false
        WindowCards.show(.notice(title: "Nothing was imported.", message: nil), on: window) { _ in answered = true }
        #expect(WindowCards.isShowing(on: window))
        #expect(!close.isEnabled)
        try #require(window.contentViewController?.view.subviews.last as? WindowCardHostView).queue.pressReturn()
        #expect(answered)
        #expect(close.isEnabled)
    }

    @Test func aCardForARegisteredWindowThatClosedShowsInThePanel() throws {
        _ = NSApplication.shared
        let (window, queue) = registeredWindow()
        // Settings' window stays registered after Close.
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        var answer: WindowCardAnswer??
        WindowCards.show(.notice(title: "The hook could not be saved.", message: nil), on: window) { answer = .some($0) }
        #expect(queue.entries.isEmpty)
        #expect(!WindowCards.isShowing(on: window))
        #expect(WindowCards.isShowingPanel)
        try #require(WindowCards.panelQueue).pressReturn()
        #expect(answer != nil)
        #expect(!WindowCards.isShowingPanel)
    }

    @Test func backToBackCardsGiveTheKeysBackToWhatHadThemBeforeTheFirst() async throws {
        let queue = WindowCardQueue()
        let field = NSTextField(frame: NSRect(x: 10, y: 10, width: 200, height: 24))
        let content = NSViewController()
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        content.view.addSubview(field)
        let container = WindowCardContainerController(content: content, queue: queue)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentViewController = container
        WindowCards.register(queue, for: window, host: container.view.subviews.last as? WindowCardHostView)
        window.makeFirstResponder(field)
        /// Whether the field edits, through the window's field editor.
        func fieldHasFocus() -> Bool { (window.firstResponder as? NSTextView)?.delegate === field }
        #expect(fieldHasFocus())
        WindowCards.show(.notice(title: "First", message: nil), on: window) { _ in }
        // The card's layer takes the keys at once.
        #expect(queue.holdsFocus(window.firstResponder))
        queue.pressReturn()
        // The next card comes before the keys went back; it keeps the original responder for later.
        WindowCards.show(.notice(title: "Second", message: nil), on: window) { _ in }
        #expect(queue.previousResponder === field)
        #expect(queue.holdsFocus(window.firstResponder))
        queue.pressReturn()
        // The keys go back on the main queue's next turn.
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        #expect(fieldHasFocus())
    }

    // MARK: Quit

    /// A confirmation whose questions wait until the test answers them, counting what it asked.
    private final class QuitScript {
        var work = QuitConfirmation.Work(downloads: 0, runsProgram: false)
        var asked: [QuitConfirmation.Work] = []
        var pending: ((Bool) -> Void)?
        var saves = 0
    }

    private func confirmation(_ script: QuitScript) -> QuitConfirmation {
        QuitConfirmation(work: { script.work }, ask: { work, answer in
            script.asked.append(work)
            script.pending = answer
        }, save: { answer in
            script.saves += 1
            answer(true)
        })
    }

    @Test func aQuitWithNothingToAskGoesAheadAtOnceAfterSaving() {
        let script = QuitScript()
        let quit = confirmation(script)
        #expect(quit.start { _ in Issue.record("answered later") } == .now(true))
        #expect(script.saves == 1)
        #expect(script.asked.isEmpty)
        #expect(!quit.isAsking)
    }

    @Test func aQuitThatAsksAnswersLaterAndAnotherQuitWaitsForIt() {
        let script = QuitScript()
        script.work = QuitConfirmation.Work(downloads: 1, runsProgram: false)
        let quit = confirmation(script)
        var answers: [Bool] = []
        #expect(quit.start { answers.append($0) } == .later)
        #expect(quit.isAsking)
        // A second quit, as a logout, takes the same answer after the first.
        #expect(quit.start { answers.append(!$0) } == .later)
        #expect(script.asked.count == 1)
        script.pending?(false)
        #expect(answers == [false, true])
        answers = [false]
        #expect(script.saves == 0)
        #expect(!quit.isAsking)
        #expect(quit.start { answers.append($0) } == .later)
        script.pending?(true)
        #expect(answers == [false, true])
        #expect(script.saves == 1)
    }

    @Test func workThatGrewWhileTheCardShowedIsAskedAboutAgain() {
        let script = QuitScript()
        script.work = QuitConfirmation.Work(downloads: 1, runsProgram: false)
        let quit = confirmation(script)
        var answers: [Bool] = []
        _ = quit.start { answers.append($0) }
        // A download starts while the user reads the card.
        script.work.downloads = 2
        script.pending?(true)
        #expect(script.asked == [QuitConfirmation.Work(downloads: 1, runsProgram: false), QuitConfirmation.Work(downloads: 2, runsProgram: false)])
        #expect(answers.isEmpty)
        // One that finishes meanwhile asks nothing more.
        script.work.downloads = 1
        script.pending?(true)
        #expect(answers == [true])
        #expect(script.asked.count == 2)
    }

    @Test func theQuitQuestionShowsInItsOwnPanelAlsoWhileAWindowShowsACard() throws {
        _ = NSApplication.shared
        let (window, queue) = registeredWindow()
        WindowCards.show(.notice(title: "Notice", message: nil), on: window) { _ in }
        let quit = QuitConfirmation(work: { QuitConfirmation.Work(downloads: 1, runsProgram: false) }, ask: { _, answer in
            WindowCards.show(.confirm(title: "Quit Arch?", message: nil, action: "Quit"), on: nil) { answer($0?.isAction == true) }
        }, save: { $0(true) })
        var answers: [Bool] = []
        #expect(quit.start { answers.append($0) } == .later)
        #expect(WindowCards.isShowingPanel)
        try #require(WindowCards.panelQueue).pressReturn()
        #expect(answers == [true])
        #expect(WindowCards.isShowing(on: window))
        WindowCards.dismissAll()
        withExtendedLifetime(queue) {}
    }

    // MARK: Quit order

    /// A quit flow whose effects the test records.
    private final class FlowScript {
        var events: [String] = []
        var agentsLive = false
        var agentsEnded: (() -> Void)?
    }

    private func flow(_ script: QuitScript, _ record: FlowScript) -> QuitFlow {
        QuitFlow(confirmation: confirmation(script), effects: QuitFlow.Effects(
            endsSheetsAtTerminate: { record.events.append("endsSheets \($0)") },
            endSheets: { record.events.append("endSheets") },
            setQuitting: { record.events.append("quitting \($0)") },
            endAgents: { ended in
                guard record.agentsLive else { return false }
                record.agentsEnded = ended
                return true
            },
            reply: { record.events.append("reply \($0)") }))
    }

    @Test func commandQEndsNothingBeforeTheYesAndProceedsOnce() async {
        let script = QuitScript()
        script.work = QuitConfirmation.Work(downloads: 1, runsProgram: false)
        let record = FlowScript()
        let quit = flow(script, record)
        var proceeds = 0
        quit.requestQuit { proceeds += 1 }
        // While the question shows, every sheet and prompt stays.
        #expect(record.events.isEmpty)
        // Another ⌘Q waits for the same question.
        quit.requestQuit { proceeds += 1 }
        #expect(script.asked.count == 1)
        script.pending?(true)
        // AppKit's quit runs after the card's answer has returned.
        #expect(proceeds == 0)
        await nextTurn()
        // Only the yes ends the prompts and lets AppKit's quit end the sheets.
        #expect(proceeds == 1)
        #expect(record.events == ["quitting true", "endsSheets true"])
        // AppKit asks next and goes ahead.
        #expect(quit.shouldTerminate() == .now)
        #expect(record.events == ["quitting true", "endsSheets true", "quitting true"])
        // A ⌘Q while the quit finishes does nothing.
        quit.requestQuit { proceeds += 1 }
        #expect(proceeds == 1)
        #expect(script.asked.count == 1)
    }

    @Test func cancelLeavesEverythingAndTheNextQuitAsksAgain() {
        let script = QuitScript()
        script.work = QuitConfirmation.Work(downloads: 1, runsProgram: false)
        let record = FlowScript()
        let quit = flow(script, record)
        var proceeds = 0
        quit.requestQuit { proceeds += 1 }
        script.pending?(false)
        #expect(proceeds == 0)
        #expect(record.events.isEmpty)
        quit.requestQuit { proceeds += 1 }
        #expect(script.asked.count == 2)
    }

    @Test func aQuitThatAppKitReturnsFromAsksAgainButNotWhileAgentsEnd() {
        let script = QuitScript()
        let record = FlowScript()
        record.agentsLive = true
        let quit = flow(script, record)
        var proceeds = 0
        quit.requestQuit { proceeds += 1 }
        #expect(proceeds == 1)
        #expect(quit.shouldTerminate() == .later)
        // AppKit returns from its quit while it waits; the quit stays agreed and another ⌘Q does nothing.
        quit.quitDidReturn()
        quit.requestQuit { proceeds += 1 }
        #expect(proceeds == 1)
        // AppKit asking again while it waits does not end the agents again.
        let ended = record.agentsEnded
        record.agentsEnded = nil
        #expect(quit.shouldTerminate() == .later)
        #expect(record.agentsEnded == nil)
        #expect(record.events.filter { $0 == "quitting true" }.count == 2)
        ended?()
        #expect(record.events.suffix(2) == ["quitting true", "reply true"])
        #expect(record.events.filter { $0 == "reply true" }.count == 1)
    }

    @Test func aLogoutAsksLaterAndSharesTheQuestionThatCommandQShows() {
        let script = QuitScript()
        script.work = QuitConfirmation.Work(downloads: 1, runsProgram: false)
        let record = FlowScript()
        let quit = flow(script, record)
        var proceeds = 0
        quit.requestQuit { proceeds += 1 }
        #expect(quit.shouldTerminate() == .later)
        #expect(script.asked.count == 1)
        script.pending?(true)
        // The logout's reply answers AppKit once; ⌘Q's quit does not run again over it.
        #expect(proceeds == 0)
        #expect(record.events == ["quitting true", "endsSheets true", "endSheets", "quitting true", "reply true"])

        // A logout alone asks and answers AppKit later with No.
        let other = FlowScript()
        let logout = flow(script, other)
        #expect(logout.shouldTerminate() == .later)
        script.pending?(false)
        #expect(other.events == ["reply false"])
    }

    @Test func aQuitAppleEventAgreesFirstAndAppKitsTerminateThenQuitsOnce() {
        let script = QuitScript()
        let record = FlowScript()
        let quit = flow(script, record)
        var proceeds = 0
        // The Dock, a script, or the updater's relaunch: AppKit asks first, with nothing to ask the user.
        #expect(quit.shouldTerminate() == .now)
        // AppKit then calls `terminate`, which runs AppKit's quit instead of doing nothing.
        quit.requestQuit { proceeds += 1 }
        #expect(proceeds == 1)
        #expect(script.asked.isEmpty)
        // Another quit while that one finishes does nothing.
        quit.requestQuit { proceeds += 1 }
        #expect(proceeds == 1)
        // A quit AppKit returns from asks again next time.
        quit.quitDidReturn()
        #expect(quit.shouldTerminate() == .now)
        quit.requestQuit { proceeds += 1 }
        #expect(proceeds == 2)
    }

    // MARK: Menus and chrome

    @Test func menuCommandsForACoveredWindowWaitAndAppCommandsGoOn() {
        let (window, queue) = registeredWindow()
        let independent: Set<Selector> = [#selector(NSApplication.orderFrontStandardAboutPanel(_:))]
        let closing = #selector(NSWindow.performClose(_:))
        #expect(WindowCards.allowsCommand(closing, on: window, windowIndependent: independent))
        WindowCards.show(.notice(title: "Notice", message: nil), on: window) { _ in }
        #expect(!WindowCards.allowsCommand(closing, on: window, windowIndependent: independent))
        #expect(WindowCards.allowsCommand(#selector(NSApplication.orderFrontStandardAboutPanel(_:)), on: window, windowIndependent: independent))
        let (other, otherQueue) = registeredWindow()
        #expect(WindowCards.allowsCommand(closing, on: other, windowIndependent: independent))
        WindowCards.dismissAll()
        #expect(WindowCards.allowsCommand(closing, on: window, windowIndependent: independent))
        withExtendedLifetime((queue, otherQueue)) {}
    }

    @Test func aWindowWithoutALayerGetsOneAndItsCloseButtonAndToolbarWait() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let toolbar = NSToolbar(identifier: "test")
        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("item"))
        let delegate = ToolbarDelegate(item: item)
        toolbar.delegate = delegate
        window.toolbar = toolbar
        toolbar.insertItem(withItemIdentifier: item.itemIdentifier, at: 0)
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let close = try #require(window.standardWindowButton(.closeButton))
        let toolbarItem = try #require(toolbar.items.first)
        #expect(close.isEnabled)
        var answer: WindowCardAnswer??
        WindowCards.show(.notice(title: "Notice", message: nil), on: window) { answer = .some($0) }
        // The layer lies over the content view, and the keys go to it.
        let host = try #require(window.contentView?.subviews.last as? WindowCardHostView)
        #expect(host.frame == window.contentView?.bounds)
        #expect(window.firstResponder === host)
        #expect(!close.isEnabled)
        #expect(!toolbarItem.isEnabled)
        host.queue.pressReturn()
        #expect(answer??.isAction == true)
        #expect(close.isEnabled)
        #expect(toolbarItem.isEnabled)
        withExtendedLifetime(delegate) {}
    }

    @Test func anAnswerFindsTheWindowFreeAlready() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        var closeWasEnabled: Bool?
        WindowCards.show(.confirm(title: "Close?", message: nil, action: "Close"), on: window) { _ in
            closeWasEnabled = window.standardWindowButton(.closeButton)?.isEnabled
        }
        try #require(window.contentView?.subviews.last as? WindowCardHostView).queue.pressReturn()
        #expect(closeWasEnabled == true)
    }

    @Test func aQuitQuestionShowsBeforeThePanelsEarlierCards() throws {
        _ = NSApplication.shared
        WindowCards.show(.notice(title: "Earlier", message: nil), on: nil) { _ in }
        var quits: Bool?
        WindowCards.show(.confirm(title: "Quit Arch?", message: nil, action: "Quit"), on: nil, inFront: true) { quits = $0?.isAction }
        let queue = try #require(WindowCards.panelQueue)
        #expect(queue.current?.content.title == "Quit Arch?")
        queue.pressReturn()
        #expect(quits == true)
        #expect(queue.current?.content.title == "Earlier")
        WindowCards.dismissAll()
    }

    // MARK: Keys

    @Test func returnThroughTheWindowsKeyEquivalentsPressesTheCard() async throws {
        let queue = WindowCardQueue()
        let content = NSViewController()
        content.view = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let container = WindowCardContainerController(content: content, queue: queue)
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = container
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        var answer: WindowCardAnswer??
        WindowCards.show(.confirm(title: "Delete?", message: nil, action: "Delete"), on: window) { answer = .some($0) }
        // The card draws its buttons, whose shortcuts SwiftUI then registers.
        await settle(container.view)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                  context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        _ = container.view.performKeyEquivalent(with: event)
        #expect(answer??.isAction == true)
    }

    @Test func aButtonThatWaitsToArmIgnoresItsKeyUntilArmed() {
        var content = WindowCard.confirm(title: "Allow?", message: nil, action: "Allow").promptContent(appIcon: nil)
        content.buttons = content.buttons.map { button in
            var button = button
            if button.id == WindowCard.actionID { button.needsArming = true }
            return button
        }
        #expect(!PromptKeys.canPress(WindowCard.actionID, in: content, fieldValues: [:], isArmed: false))
        #expect(PromptKeys.canPress(WindowCard.actionID, in: content, fieldValues: [:], isArmed: true))
        #expect(PromptKeys.escapeWaits(for: content.buttons, isArmed: false))
        #expect(!PromptKeys.escapeWaits(for: content.buttons, isArmed: true))
    }

    // MARK: Presenter

    @Test func aPresenterWaitsForItsWindowAndShowsThereNotInThePanel() {
        let (window, queue) = registeredWindow()
        let presentation = WindowCardPresentation()
        presentation.show { WindowCards.show(.notice(title: "Notice", message: nil), on: $0) { _ in } }
        #expect(!WindowCards.isShowing(on: window))
        presentation.window = window
        #expect(WindowCards.isShowing(on: window))
        #expect(!WindowCards.isShowingPanel)
        presentation.end()
        #expect(!WindowCards.isShowing(on: window))
        withExtendedLifetime(queue) {}
    }

    @Test func aRowThatLeavesTheWindowKeepsTheCardOverItNotInThePanel() {
        // A card modifier on a form's section puts a reader behind each row; a row that scrolls out leaves the window.
        let (window, queue) = registeredWindow()
        let presentation = WindowCardPresentation()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        window.contentView = content
        let rows = (0..<2).map { _ in
            let reader = WindowCardWindowReader.ReaderView()
            reader.box = presentation
            content.addSubview(reader)
            return reader
        }
        #expect(presentation.window === window)
        rows[1].removeFromSuperview()
        #expect(presentation.window === window)
        presentation.show { WindowCards.show(.notice(title: "Notice", message: nil), on: $0) { _ in } }
        #expect(WindowCards.isShowing(on: window))
        #expect(!WindowCards.isShowingPanel)
        presentation.end()
        withExtendedLifetime(queue) {}
    }

    @Test func aPresentedItemThatAnotherReplacesShowsTheNewCard() async throws {
        let (window, queue) = registeredWindow()
        let model = PresenterModel()
        let host = NSHostingView(rootView: PresenterView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        window.contentView = host
        model.item = "First"
        await settle(host)
        #expect(queue.current?.content.title == "First")
        model.item = "Second"
        await settle(host)
        #expect(queue.entries.count == 1)
        #expect(queue.current?.content.title == "Second")
        #expect(model.answers == ["First: nil"])
        #expect(model.item == "Second")
        queue.pressReturn()
        await settle(host)
        #expect(model.item == nil)
        #expect(model.answers == ["First: nil", "Second: action"])
    }

    private func nextTurn() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }

    @Test func identifiableItemsWithTheSameWordsAreToldApart() async throws {
        let (window, queue) = registeredWindow()
        let model = IdentifiedPresenterModel()
        let host = NSHostingView(rootView: IdentifiedPresenterView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        window.contentView = host
        model.item = IdentifiedItem(id: 1)
        await settle(host)
        let first = try #require(queue.current?.id)
        model.item = IdentifiedItem(id: 2)
        await settle(host)
        #expect(queue.entries.count == 1)
        #expect(queue.current?.id != first)
        #expect(model.answers == ["1: nil"])
        WindowCards.dismissAll()
    }

    private func settle(_ host: NSView) async {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
    }
}

private final class ToolbarDelegate: NSObject, NSToolbarDelegate {
    let item: NSToolbarItem

    init(item: NSToolbarItem) {
        self.item = item
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? { item }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [] }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { [item.itemIdentifier] }
}

@MainActor private final class PresenterModel: ObservableObject {
    @Published var item: String?
    var answers: [String] = []
}

private struct PresenterView: View {
    @ObservedObject var model: PresenterModel

    var body: some View {
        Color.clear
            .windowCard(item: $model.item, card: { WindowCard.notice(title: $0, message: nil) }, onAnswer: { item, answer in
                model.answers.append("\(item): \(answer.map { $0.isAction ? "action" : "other" } ?? "nil")")
            })
    }
}

private struct IdentifiedItem: Identifiable {
    let id: Int
}

@MainActor private final class IdentifiedPresenterModel: ObservableObject {
    @Published var item: IdentifiedItem?
    var answers: [String] = []
}

private struct IdentifiedPresenterView: View {
    @ObservedObject var model: IdentifiedPresenterModel

    var body: some View {
        Color.clear
            .windowCard(item: $model.item, card: { _ in WindowCard.notice(title: "Same Words", message: nil) }, onAnswer: { item, answer in
                model.answers.append("\(item.id): \(answer == nil ? "nil" : "answer")")
            })
    }
}
