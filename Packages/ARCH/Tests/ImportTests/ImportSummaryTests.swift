// The summary lines both imports share: one per kind that came in, with singular and plural nouns, and whether anything came in, as after a second identical import. History pages hold made-up addresses only.
import Foundation
import History
import Testing
@testable import Browsing
@testable import Import

@Suite struct ImportSummaryTests {
    @Test func eachKindThatCameInHasALine() {
        var summary = ImportSummary()
        summary.add(SidebarImport.Counts(personas: 1, spaces: 2, pinnedTabs: 24, favorites: 1, presentFavorites: 0))
        summary.add(SidebarImport.Counts(personas: 0, spaces: 0, pinnedTabs: 1, favorites: 2, presentFavorites: 3))
        summary.historyPages = 5_210
        summary.shortcuts = 1
        summary.skippedShortcuts = 2
        summary.searchEngine = .bing
        summary.failures = ["A file could not be read."]
        // In English: "Created 1 Persona.", "Added 2 spaces and 25 favorite tabs.", "Added 3 pinned tabs. 3 were already in pinned tabs.", "Imported 5,210 pages into history.", "Added 1 search shortcut. Skipped 2 with a keyword in use or an address Arch cannot use.", and "The search engine is now Bing."
        #expect(summary.lines == [
            catalogText("Created %@.", catalogText("%@ Persona", "1")),
            catalogText("Added %@ and %@.", catalogText("%@ spaces", "2"), catalogText("%@ favorite tabs", "25")),
            catalogText("Added %@.", catalogText("%@ pinned tabs", "3")) + " " + catalogText("%@ were already in pinned tabs.", "3"),
            catalogText("Imported %@ into history.", catalogText("%@ pages", 5_210.formatted())),
            catalogText("Added %@.", catalogText("%@ search shortcut", "1")) + " " + catalogText("Skipped %@ with a keyword in use or an address Arch cannot use.", "2"),
            catalogText("The search engine is now %@.", SearchEngine.bing.title),
        ])
    }

    @Test func kindsWithNothingHaveNoLine() {
        var summary = ImportSummary()
        #expect(summary.lines.isEmpty)
        summary.presentFavorites = 1
        summary.pinnedTabs = 1
        #expect(summary.lines == [catalogText("Added %@.", catalogText("%@ favorite tab", "1")),
                                  catalogText("Added %@.", catalogText("%@ pinned tabs", "0")) + " " + catalogText("%@ was already in pinned tabs.", "1")])
    }

    @Test func aSecondIdenticalImportBringsNothing() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let persona = UUID()
        let history = HistoryStore(directory: folder.url, legacyPersona: persona)
        func importPages(_ entries: [HistoryEntry], into personas: [UUID] = [persona], summary: ImportSummary = ImportSummary()) async -> ImportSummary {
            await withCheckedContinuation { continuation in
                summary.importHistory(personas.map { ($0, entries) }, into: history) { continuation.resume(returning: $0) }
            }
        }
        let page = HistoryEntry(url: URL(string: "https://a.example/")!, title: "A", visitCount: 2, lastVisit: Date(timeIntervalSince1970: 100))
        let other = HistoryEntry(url: URL(string: "https://b.example/")!, title: "", visitCount: 1, lastVisit: Date(timeIntervalSince1970: 100))
        // Two profiles both list the first page, which counts once.
        let entries = [page, other, HistoryEntry(url: page.url, title: "A", visitCount: 3, lastVisit: page.lastVisit)]
        #expect(await importPages(entries).historyPages == 2)

        // Again, the history store changes nothing, and only favorites already present and skipped shortcuts remain.
        var summary = ImportSummary()
        summary.presentFavorites = 12
        summary.skippedShortcuts = 3
        summary = await importPages(entries, summary: summary)
        #expect(summary.historyPages == 0)
        #expect(!summary.hasAdditions)
        #expect(summary.presentFavorites == 12 && summary.skippedShortcuts == 3)
        // A page without a title takes the import's, which counts as a change.
        #expect(await importPages([HistoryEntry(url: other.url, title: "B", visitCount: 1, lastVisit: other.lastVisit)]).historyPages == 1)
        summary.searchEngine = .bing
        #expect(summary.hasAdditions)
        // Each Persona keeps its own pages, so the same pages count again in another Persona, and not again in the first.
        #expect(await importPages(entries, into: [persona, UUID()]).historyPages == 2)
        #expect(await importPages([], into: []).historyPages == 0)
    }

    @Test func extensionsLeftOutOfTheAgentsPersonaHaveALine() {
        var summary = ImportSummary()
        summary.leftOutOfAgentsPersona = true
        #expect(summary.lines == [catalogText("Extensions are not imported into the Agents Persona. Install them from its list in Settings \u{25B8} Extensions.")])
    }
}
