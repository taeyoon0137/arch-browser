// The browser import's Keychain reads and its end: finding the browsers reads no Keychain item, one import reads each browser's item once for all its profiles, and the steps after Import always reach the summary, whether the Keychain refuses, a cookie store never answers, or Cancel stops the import.
import ARCHEngine
import Foundation
import History
import Testing
@testable import Import

/// The Keychain item of the tests' made-up browser.
private let exampleItem = BrowserSource.KeychainItem(service: "Example Safe Storage", account: "Example")

@Suite struct BrowserImportProgressTests {
    /// A jar of `item` whose read gives one cookie named after the password it got.
    private static func jar(_ item: BrowserSource.KeychainItem? = exampleItem) -> CookieJar {
        CookieJar(count: 1, keychainItem: item) { password in
            [EngineCookie(name: String(decoding: password ?? Data(), as: UTF8.self), value: "v", domain: "a.example")]
        }
    }

    private static func page(_ host: String) -> HistoryEntry {
        HistoryEntry(url: URL(string: "https://\(host)/")!, title: host, visitCount: 1, lastVisit: Date(timeIntervalSinceReferenceDate: 0))
    }

    @Test func findingTheBrowsersReadsNoKeychainItem() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try folder.writeJSON(["profile": ["info_cache": ["Default": ["name": "Personal"], "Profile 1": ["name": "Work"]]]], to: "User Data/Local State")
        for profile in ["Default", "Profile 1"] {
            try folder.database("User Data/\(profile)/Cookies", [
                "CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR)", "INSERT INTO meta VALUES ('version', '24')",
                "CREATE TABLE cookies(host_key TEXT, name TEXT, value TEXT, encrypted_value BLOB, path TEXT, expires_utc INTEGER, has_expires INTEGER, is_secure INTEGER, is_httponly INTEGER, samesite INTEGER)",
                "INSERT INTO cookies VALUES ('.a.example', 'n', '', X'763130', '/', 0, 0, 0, 0, -1)",
            ])
        }
        let source = BrowserSource(name: "Test Browser", bundleIdentifier: "test.browser", layout: .chromium(userData: folder.url.appendingPathComponent("User Data"), sidebarFile: nil),
                                   privacySetting: .fullDiskAccess, safeStorage: exampleItem)
        // A read of the login keychain would stop this test process (`LoginKeychainGuard`); the jars only count the cookies and keep the item for Import.
        let profiles = try ImportedBrowser.read(source).profiles.get()
        #expect(profiles.count == 2)
        for profile in profiles {
            let jar = try #require(try profile.cookies?.get())
            #expect(jar.count == 1)
            #expect(jar.keychainItem == exampleItem)
        }
    }

    @MainActor @Test func oneImportReadsABrowsersKeychainItemOnceForAllItsProfiles() async {
        let reads = Counter()
        let finish = BrowserImportFinish(readCookies: { jars in
            CookieJar.readAll(jars, passwords: CookieJar.Passwords { _ in
                reads.add()
                return Data("key".utf8)
            })
        }, addCookies: { cookies, _, done in done(cookies.count) }, importHistory: { pages, _, done in done(pages.count) })
        let personas = [UUID(), UUID(), UUID()]
        let summary = await finish.run(ImportSummary(), cookies: personas.map { ($0, Self.jar()) }, history: [], isCancelled: { false }, phase: { _ in })
        #expect(reads.value == 1)
        #expect(summary.cookies == 3)
        #expect(summary.failures.isEmpty)
    }

    @MainActor @Test func aRefusedKeychainEndsWithTheHistoryAndOneFailure() async {
        let reads = Counter()
        var phases: [BrowserImportPhase] = []
        let finish = BrowserImportFinish(readCookies: { jars in
            CookieJar.readAll(jars, passwords: CookieJar.Passwords { _ in
                reads.add()
                throw ImportError.cookieKeyUnavailable
            })
        }, addCookies: { _, _, _ in Issue.record("No cookie reached a store") }, importHistory: { pages, _, done in done(pages.count) })
        let persona = UUID()
        let summary = await finish.run(ImportSummary(), cookies: [(persona, Self.jar()), (persona, Self.jar())], history: [(persona, [Self.page("a.example")])],
                                       isCancelled: { false }, phase: { phases.append($0) })
        #expect(reads.value == 1)
        #expect(summary.failures == [ImportError.cookieKeyUnavailable.localizedDescription])
        #expect(summary.historyPages == 1)
        #expect(phases == [.readingCookies, .addingCookies, .addingHistory])
        #expect(summary.outcome(emptyLine: nil).hasAdditions)
    }

    @MainActor @Test func aCookieStoreThatNeverAnswersStillReachesTheSummary() async {
        var finish = BrowserImportFinish(readCookies: { jars in CookieJar.readAll(jars, passwords: CookieJar.Passwords { _ in Data("key".utf8) }) },
                                         addCookies: { _, _, _ in }, importHistory: { pages, _, done in done(pages.count) })
        finish.cookieStoreTimeout = 0.05
        let persona = UUID()
        let summary = await finish.run(ImportSummary(), cookies: [(persona, Self.jar())], history: [(persona, [Self.page("b.example")])], isCancelled: { false }, phase: { _ in })
        #expect(summary.cookies == 0)
        #expect(summary.failures.count == 1)
        #expect(summary.historyPages == 1)
    }

    @MainActor @Test func cancelStopsBeforeTheNextStepAndTheSummarySaysSo() async {
        var cancelled = false
        let finish = BrowserImportFinish(readCookies: { jars in CookieJar.readAll(jars, passwords: CookieJar.Passwords { _ in Data("key".utf8) }) },
                                         addCookies: { cookies, _, done in
                                             cancelled = true
                                             done(cookies.count)
                                         },
                                         importHistory: { _, _, _ in Issue.record("History started after Cancel") })
        let persona = UUID()
        let summary = await finish.run(ImportSummary(), cookies: [(persona, Self.jar()), (UUID(), Self.jar())], history: [(persona, [Self.page("c.example")])],
                                       isCancelled: { cancelled }, phase: { _ in })
        #expect(summary.cookies == 1)
        #expect(summary.wasStopped)
        let outcome = summary.outcome(emptyLine: nil)
        #expect(outcome.wasStopped)
        #expect(outcome.title == catalogText("The import stopped before the rest came in."))
        #expect(!outcome.failures.contains(outcome.title))
    }

    @MainActor @Test func aLateOrSecondCallbackIsIgnored() async {
        let value: Int? = await BrowserImportFinish.waiting(timeout: 5) { done in
            done(1)
            done(2)
        }
        #expect(value == 1)
        let none: Int? = await BrowserImportFinish.waiting(timeout: 0.01) { _ in }
        #expect(none == nil)
    }
}

/// Counts calls from any thread.
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}
