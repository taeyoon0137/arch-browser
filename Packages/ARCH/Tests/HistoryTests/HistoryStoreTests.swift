// A history store in a folder of its own: a file from before visits recorded their Persona gives its pages to the default Persona and still takes new visits afterwards. The pages hold made-up addresses only.
import Foundation
@testable import History
import SQLite3
import Testing

@Suite struct HistoryStoreTests {
    private static let persona = UUID()
    private static let other = UUID()

    private static func store(in folder: TemporaryFolder) -> HistoryStore {
        HistoryStore(directory: folder.url, legacyPersona: persona)
    }

    private static func entries(of store: HistoryStore, in persona: UUID = persona) async -> [HistoryEntry] {
        await withCheckedContinuation { continuation in store.entries(since: .distantPast, in: persona) { continuation.resume(returning: $0) } }
    }

    /// A file from before visits recorded their Persona, keyed by address alone, gives every page to the default Persona with its title, count, and last visit, and takes visits of the same page in another Persona afterwards.
    @Test func anOlderFileGivesItsPagesToTheDefaultPersona() async throws {
        let folder = try TemporaryFolder()
        var handle: OpaquePointer?
        #expect(sqlite3_open(folder.url.appendingPathComponent("history.sqlite").path, &handle) == SQLITE_OK)
        for sql in ["CREATE TABLE visits (url TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', visit_count INTEGER NOT NULL DEFAULT 0, last_visit REAL NOT NULL)",
                    "CREATE INDEX visits_by_last_visit ON visits (last_visit)",
                    "INSERT INTO visits VALUES ('https://old.example/', 'Old', 7, 100), ('https://older.example/', '', 2, 50)"] {
            #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(handle)

        let store = Self.store(in: folder)
        let old = try #require(URL(string: "https://old.example/"))
        // Compared as sets: a page lost or changed is the failure, not the order the store lists them in.
        #expect(await Set(Self.entries(of: store)) == Set([HistoryEntry(url: old, title: "Old", visitCount: 7, lastVisit: Date(timeIntervalSince1970: 100)),
                                                          HistoryEntry(url: try #require(URL(string: "https://older.example/")), title: "", visitCount: 2, lastVisit: Date(timeIntervalSince1970: 50))]))
        store.record(old, title: "Old", persona: Self.other)
        store.record(old, title: "Old", persona: Self.persona)
        #expect(await Self.entries(of: store, in: Self.other).map(\.visitCount) == [1])
        #expect(await store.suggestions(for: "old.example", limit: 10, in: Self.persona).map(\.visitCount) == [8])
        store.finishWrites()
    }
}

/// A folder of its own for one test's database, removed when the test ends.
private final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArchHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)

    init() throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
