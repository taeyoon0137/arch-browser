// Saving a tab restored from `session.json` that no window has shown yet writes back, unchanged, the saved record that its stand-in keeps.
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct UnloadedTabTests {
    private let spaceID = UUID()
    private let personaID = UUID()

    /// A saved record: a pinned WebKit tab with page state and a saved page in a folder for even numbers, an open Chromium tab without state for odd ones, both with the user's or a hook's name.
    private func record(_ number: Int) -> SessionSnapshot.TabRecord {
        let url = URL(string: "https://site\(number).example/docs/page#part")!
        let isWebKit = number.isMultiple(of: 2)
        return SessionSnapshot.TabRecord(id: UUID(), spaceID: spaceID, url: url, title: "Page \(number)", customTitle: isWebKit ? "Mine \(number)" : nil, isPinned: isWebKit,
                                         folderID: isWebKit ? UUID() : nil, lastActivatedAt: Date(timeIntervalSinceReferenceDate: Double(number) * 60), engine: isWebKit ? .webKit : .chromium,
                                         state: isWebKit ? Data([1, 2, UInt8(number)]) : nil, personaID: personaID, suggestedTitle: isWebKit ? nil : SuggestedTitle(title: "Hook \(number)", url: url),
                                         savedPage: isWebKit ? SavedPage(url: url, title: "Page \(number)") : nil)
    }

    /// The tab as `BrowserSession.restoreTabs` makes it from `record`, with the same stand-in and record fields, in a folder that still exists, and without the session's callbacks and the site icon.
    private func restoredTab(_ record: SessionSnapshot.TabRecord) -> Tab {
        let tab = Tab(id: record.id!, webContents: UnloadedWebContents(record: record, defaultEngine: .chromium), spaceID: record.spaceID, isPinned: record.isPinned, personaID: record.personaID!)
        tab.restore(record, folderID: record.folderID)
        return tab
    }

    /// The tab's record as the session's snapshot writes it.
    private func savedRecord(of tab: Tab) -> SessionSnapshot.TabRecord {
        SessionSnapshot.TabRecord(tab, spaceID: tab.spaceID!, lastActivatedAt: tab.lastActivatedAt)
    }

    @Test func savingRestoredTabsThatNoWindowHasShownWritesTheirRecordsBackUnchanged() {
        let records = (0..<2).map { record($0) }
        let tabs = records.map { restoredTab($0) }
        let saved = tabs.map { savedRecord(of: $0) }
        #expect(saved == records)
    }
}
