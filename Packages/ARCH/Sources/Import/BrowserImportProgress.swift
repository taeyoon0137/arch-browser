// What File ▸ Import from Browser… is doing after Import, which onboarding's import step shows, and the part of the import that runs after the sidebar items: each profile's cookies, read off the main thread with each browser's Keychain item read once, and its history. Every step ends, so the import always reaches its summary: a cookie store that does not answer counts as a failure after a time limit, and Cancel stops before the next step.
import ARCHEngine
import Foundation
import History

/// The browser import's state, from the sheet's opening to its end.
public enum BrowserImportState: Equatable, Sendable {
    /// No browser import runs.
    case idle
    /// The sheet is open, finding the browsers or waiting for the user.
    case choosing
    /// Import was pressed; the import runs `phase`.
    case importing(BrowserImportPhase)
    /// The import ended, as its summary says.
    case finished(BrowserImportOutcome)
}

/// A step of the import after Import.
public enum BrowserImportPhase: Equatable, Sendable {
    /// The sidebar items, permission answers, shortcuts, and zoom levels, which go in at once.
    case addingItems
    /// The cookies of the checked profiles, read from the browsers' files, which may ask the Keychain for a browser's key.
    case readingCookies
    /// The cookies going into the Personas' cookie stores.
    case addingCookies
    /// The history pages going into the history store.
    case addingHistory
}

/// How an import ended: the summary's lines and failures.
public struct BrowserImportOutcome: Equatable, Sendable {
    public let lines: [String]
    public let failures: [String]
    public let hasAdditions: Bool
    /// Whether Cancel stopped the import before its last step.
    public let wasStopped: Bool

    /// How the import ended, in one line, which the summary card's title and the status line beside Import from Browser… both say.
    public var title: String {
        wasStopped ? localized("The import stopped before the rest came in.")
            : isFailure ? localized("The import could not bring anything.")
            : hasAdditions ? localized("The import finished.") : localized("Nothing was imported.")
    }

    /// Whether the import brought nothing and has failures to say why, or was stopped before it brought anything.
    public var isFailure: Bool { !hasAdditions && (!failures.isEmpty || wasStopped) }
}

/// Runs the cookie and history steps of a browser import, given the stores' calls, which the app passes from its session and the tests replace.
@MainActor struct BrowserImportFinish {
    /// Reads the jars' cookies, in order, on the thread it runs on, which is never the main thread (`CookieJar.readAll(_:passwords:)`).
    var readCookies: @Sendable ([CookieJar]) -> [Result<[EngineCookie], Error>] = { CookieJar.readAll($0) }
    /// Adds cookies to a Persona's store and calls back with how many it added.
    var addCookies: ([EngineCookie], UUID, @escaping (Int) -> Void) -> Void
    /// Imports pages into a Persona's history and calls back with how many it added or changed.
    var importHistory: ([HistoryEntry], UUID, @escaping (Int) -> Void) -> Void
    /// How long a Persona's cookie store may take to answer before its cookies count as not added.
    var cookieStoreTimeout: TimeInterval = 30

    /// Adds each Persona's cookies, then its history pages, to `summary`, reporting each step to `phase`. A jar that cannot be read and a store that does not answer add their reason to the failures once. `isCancelled` is asked before each step; once it says yes, the rest is left out and the summary says the import stopped.
    func run(_ summary: ImportSummary, cookies: [(persona: UUID, jar: CookieJar)], history: [(persona: UUID, pages: [HistoryEntry])],
             isCancelled: () -> Bool, phase: (BrowserImportPhase) -> Void) async -> ImportSummary {
        var summary = summary
        if !cookies.isEmpty, !isCancelled() {
            phase(.readingCookies)
            let read = readCookies
            let jars = cookies.map(\.jar)
            let results = await Task.detached(priority: .userInitiated) { read(jars) }.value
            phase(.addingCookies)
            for (entry, result) in zip(cookies, results) {
                guard !isCancelled() else { break }
                switch result {
                case .success(let found):
                    let add = addCookies
                    if let added = await Self.waiting(timeout: cookieStoreTimeout, { done in add(found, entry.persona, done) }) {
                        summary.cookies += added
                    } else {
                        summary.addFailure(localized("A Persona’s cookie store did not answer, so its cookies were left out."))
                    }
                case .failure(let error):
                    summary.addFailure(error.localizedDescription)
                }
            }
        }
        if !history.isEmpty, !isCancelled() {
            phase(.addingHistory)
            for entry in history {
                guard !isCancelled() else { break }
                let importHistory = importHistory
                summary.historyPages += await Self.waiting(timeout: nil, { done in importHistory(entry.pages, entry.persona, done) }) ?? 0
            }
        }
        if isCancelled() { summary.wasStopped = true }
        return summary
    }

    /// The value `start` calls back with, or nil once `timeout` passes first. A late or second callback is ignored.
    static func waiting<Value>(timeout: TimeInterval?, _ start: (@escaping (Value) -> Void) -> Void) async -> Value? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Value?, Never>) in
            let once = Once()
            start { value in once.run { continuation.resume(returning: value) } }
            if let timeout {
                DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once.run { continuation.resume(returning: nil) } }
            }
        }
    }

    /// Runs the first closure it is given, from any thread.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func run(_ body: () -> Void) {
            lock.lock()
            let first = !done
            done = true
            lock.unlock()
            if first { body() }
        }
    }
}
