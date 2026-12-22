// The quit's question and order. ⌘Q, the menu, and the last window closing ask first on Arch's card, before anything ends, and run AppKit's quit only after the yes (`QuitFlow.requestQuit`); a quit that does not come through them, as a logout or restart, asks in `applicationShouldTerminate` and answers later (`terminateLater`), sharing the question that ⌘Q shows. The work the quit stops is checked again after each yes, so a download that started while the card showed is asked about too.
import Foundation

/// Asks whether to quit when the quit stops work, then saves, and answers once whether the quit goes ahead.
@MainActor public final class QuitConfirmation {
    /// The work a quit stops: unfinished downloads and a program running in the built-in terminal.
    public struct Work: Equatable, Sendable {
        public var downloads: Int
        public var runsProgram: Bool

        public init(downloads: Int, runsProgram: Bool) {
            self.downloads = downloads
            self.runsProgram = runsProgram
        }

        public var isEmpty: Bool { downloads == 0 && !runsProgram }

        /// Whether this is more than the user agreed to stop: more downloads, or a program that was not running.
        public func exceeds(_ asked: Work) -> Bool {
            downloads > asked.downloads || (runsProgram && !asked.runsProgram)
        }
    }

    /// How the quit goes on: decided now, or after an answer that `start`'s closure receives.
    public enum Decision: Equatable {
        case now(Bool)
        case later
    }

    /// Whether a question waits for the user; another quit meanwhile waits for the same answer.
    public var isAsking: Bool { waiters != nil }
    /// The quits that wait for the question's answer, first the one that asked.
    private var waiters: [(Bool) -> Void]?
    private let work: () -> Work
    private let ask: (Work, @escaping (Bool) -> Void) -> Void
    private let save: (@escaping (Bool) -> Void) -> Void

    /// `work` reads the work the quit would stop now. `ask` shows the question for it and answers true to quit. `save` saves the session, asks when saving fails, and answers whether to quit.
    public init(work: @escaping () -> Work, ask: @escaping (Work, @escaping (Bool) -> Void) -> Void, save: @escaping (@escaping (Bool) -> Void) -> Void) {
        self.work = work
        self.ask = ask
        self.save = save
    }

    /// Starts the questions. An answer that comes at once returns as `.now`; otherwise `finish` receives it once. A quit while a question waits, as a logout during ⌘Q's question, returns `.later` and receives the same answer, after the quits that came before it.
    public func start(_ finish: @escaping (Bool) -> Void) -> Decision {
        if waiters != nil {
            waiters?.append(finish)
            return .later
        }
        var answerNow: Bool?
        var hasReturned = false
        waiters = []
        confirmWork(asked: nil) { [weak self] quits in
            guard let self else { return }
            let waiting = waiters ?? []
            waiters = nil
            if hasReturned { finish(quits) } else { answerNow = quits }
            for waiter in waiting { waiter(quits) }
        }
        hasReturned = true
        return answerNow.map(Decision.now) ?? .later
    }

    private func confirmWork(asked: Work?, saveResolved: Bool = false, answer: @escaping (Bool) -> Void) {
        let current = work()
        guard !current.isEmpty, asked.map(current.exceeds) ?? true else {
            if saveResolved { return answer(true) }
            return save { [weak self] quits in
                guard quits, let self else { return answer(false) }
                confirmWork(asked: asked, saveResolved: true, answer: answer)
            }
        }
        ask(current) { [weak self] quits in
            guard quits, let self else { return answer(false) }
            confirmWork(asked: current, saveResolved: saveResolved, answer: answer)
        }
    }
}

/// The order of a quit, apart from AppKit: ⌘Q asks first and ends nothing until the user agrees (`requestQuit`), and AppKit's own question (`shouldTerminate`) then goes ahead, or asks for a quit that did not come through ⌘Q, as a logout, and answers later.
@MainActor public final class QuitFlow {
    /// How `applicationShouldTerminate` answers.
    public enum Reply: Equatable {
        case now, cancel, later
    }

    /// What the flow does to the app.
    public struct Effects {
        /// Turns on or off whether AppKit's quit first ends the windows' sheets with Cancel (`ARCHCEFApplication.endsSheetsAtTerminate`).
        public var endsSheetsAtTerminate: (Bool) -> Void
        /// Ends the windows' sheets with Cancel now, for a quit that does not pass through `terminate`.
        public var endSheets: () -> Void
        /// Answers the tabs' prompts and ends Arch's cards and the agents' questions (true), or lets them show again (false).
        public var setQuitting: (Bool) -> Void
        /// Ends the agent sessions and calls its closure when they have; false when none lives, so nothing waits.
        public var endAgents: (@escaping () -> Void) -> Bool
        /// `NSApplication.reply(toApplicationShouldTerminate:)`.
        public var reply: (Bool) -> Void

        public init(endsSheetsAtTerminate: @escaping (Bool) -> Void, endSheets: @escaping () -> Void, setQuitting: @escaping (Bool) -> Void,
                    endAgents: @escaping (@escaping () -> Void) -> Bool, reply: @escaping (Bool) -> Void) {
            self.endsSheetsAtTerminate = endsSheetsAtTerminate
            self.endSheets = endSheets
            self.setQuitting = setQuitting
            self.endAgents = endAgents
            self.reply = reply
        }
    }

    private let confirmation: QuitConfirmation
    private let effects: Effects
    /// Set once the user has agreed, or nothing needed asking, until AppKit returns without quitting.
    public private(set) var hasAgreed = false
    /// Whether AppKit waits for `reply`: for a logout's question or for the agent sessions.
    public private(set) var awaitsReply = false
    /// Whether the agreed quit has run AppKit's quit, or is about to.
    private var hasProceeded = false

    public init(confirmation: QuitConfirmation, effects: Effects) {
        self.confirmation = confirmation
        self.effects = effects
    }

    /// Whether the question shows.
    public var isAsking: Bool { confirmation.isAsking }

    /// ⌘Q, the menu, or the last window closing: asks while every sheet and prompt stays, and calls `proceed`, which runs AppKit's quit, once the user agrees. Another quit while the question shows or after the yes does nothing.
    public func requestQuit(_ proceed: @escaping () -> Void) {
        // A Quit Apple Event, which the Dock, a script, and the updater's relaunch send, has AppKit ask `shouldTerminate` first and then call `terminate`: the quit is agreed already, so AppKit's quit runs now, once.
        if hasAgreed, !awaitsReply, !hasProceeded {
            hasProceeded = true
            return proceed()
        }
        guard !hasAgreed, !confirmation.isAsking else { return }
        let decision = confirmation.start { [weak self] quits in
            // A logout that asked meanwhile answers AppKit itself.
            guard quits, let self, !awaitsReply else { return }
            agree()
            hasProceeded = true
            // AppKit's quit runs after the card's answer has returned, not inside it.
            DispatchQueue.main.async(execute: proceed)
        }
        if decision == .now(true) {
            agree()
            hasProceeded = true
            proceed()
        }
    }

    /// AppKit returned from its quit without quitting, unless it waits for the reply; the next quit asks again.
    public func quitDidReturn() {
        guard !awaitsReply else { return }
        hasAgreed = false
        hasProceeded = false
        effects.endsSheetsAtTerminate(false)
        effects.setQuitting(false)
    }

    /// `applicationShouldTerminate`: goes ahead after the user's yes; otherwise, for a quit that did not come through `requestQuit`, asks and answers later, taking the answer of ⌘Q's question when that shows.
    public func shouldTerminate() -> Reply {
        if hasAgreed {
            // AppKit asks again while it waits for the reply, as for another quit: the reply that waits answers both.
            return awaitsReply ? .later : beginQuitting()
        }
        let decision = confirmation.start { [weak self] quits in
            guard let self else { return }
            guard quits else {
                awaitsReply = false
                return effects.reply(false)
            }
            agree()
            effects.endSheets()
            awaitsReply = false
            if beginQuitting() == .now { effects.reply(true) }
        }
        switch decision {
        case .now(false): return .cancel
        case .now(true):
            agree()
            effects.endSheets()
            return beginQuitting()
        case .later:
            awaitsReply = true
            return .later
        }
    }

    /// Notes the yes: the agents' grant sheets and hook proposals answer Don't Allow and Cancel and the tabs' prompts end (`setQuitting`) before the windows' other sheets end with Cancel.
    private func agree() {
        hasAgreed = true
        effects.setQuitting(true)
        effects.endsSheetsAtTerminate(true)
    }

    /// Answers the tabs' prompts and ends the agent sessions: now while none lives, otherwise later.
    private func beginQuitting() -> Reply {
        effects.setQuitting(true)
        var hasReturned = false
        var endedAtOnce = false
        let waits = effects.endAgents { [weak self] in
            guard hasReturned else {
                endedAtOnce = true
                return
            }
            guard let self else { return }
            // AppKit's quit returned while it waits for the reply, which turned the flag off.
            effects.setQuitting(true)
            awaitsReply = false
            effects.reply(true)
        }
        hasReturned = true
        guard waits, !endedAtOnce else { return .now }
        awaitsReply = true
        return .later
    }
}
