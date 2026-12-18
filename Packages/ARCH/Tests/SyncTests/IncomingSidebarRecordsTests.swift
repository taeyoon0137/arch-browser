// Checks that `IncomingSidebarRecords.plan` keeps folders caught in a parent cycle and never moves orphaned folders or tabs into another Persona's space.
import Browsing
import Foundation
import Sync
import Testing

@Suite struct IncomingSidebarRecordsTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800)
    private func name(_ index: Int) -> String { String(format: "00000000-0000-4000-8000-%012d", index) }
    private func row(_ type: SyncRecordType, _ id: String, _ fields: [String: SyncValue]) -> SyncRecord {
        SyncRecord(recordType: type, recordName: id, fields: fields, modifiedAt: .distantPast)
    }
    private func persona(_ id: String = "default") -> SyncRecord { row(.persona, id, ["name": .text("Work")]) }
    private func space(_ n: Int, _ owner: String = "default") -> SyncRecord {
        row(.space, name(n), ["persona": .reference(owner), "name": .text("Room"), "symbol": .text("star"),
                              "tint": .text("green"), "order": .number(1)])
    }
    private func folder(_ n: Int, _ space: Int, _ parent: Int? = nil, owner: String = "default") -> SyncRecord {
        var item = row(.folder, name(n), ["persona": .reference(owner), "space": .reference(name(space)),
                                          "name": .text("Folder"), "order": .number(Double(n))])
        item[.parent] = parent.map { .reference(name($0)) }
        return item
    }
    private func tab(_ n: Int, _ space: Int, _ folder: Int?, owner: String = "default") -> SyncRecord {
        var item = row(.tab, name(n), ["persona": .reference(owner), "space": .reference(name(space)), "engine": .text("webKit")])
        item[.folder] = folder.map { .reference(name($0)) }
        return item
    }

    @Test func aParentCycleIsCutOnceAndEachFolderFollowsItsParentIntoItsSpace() throws {
        let rows = [persona(), space(1), space(2), folder(10, 1, 12), folder(11, 2, 10), folder(12, 2, 11),
                    folder(13, 2, 12), folder(14, 2, 13), folder(15, 2, 14), tab(20, 2, 15)]
        let plan = try IncomingSidebarRecords.plan(records: rows.reversed(), deleted: [:], foundAt: now, defaultEngine: .webKit)
        let folders = plan.sidebar.folders
        #expect(Set(folders.map(\.id.uuidString)) == Set([10, 11, 12, 13, 14, 15].map(name)))
        #expect(folders.filter { $0.parentID == nil }.count == 1)
        // `BrowserSession.applySidebarSync` applies a folder only after its parent, and a tab only after its folder.
        for (index, folder) in folders.enumerated() where folder.parentID != nil {
            #expect(folders[..<index].contains { $0.id == folder.parentID && $0.spaceID == folder.spaceID })
        }
        let pinned = try #require(plan.sidebar.pinnedTabs.first)
        #expect(folders.contains { $0.id == pinned.folderID && $0.spaceID == pinned.spaceID })
    }

    @Test func missingOwnersAndCrossPersonaParentsNeverMoveItemsToAnotherPersona() throws {
        let other = name(50)
        let rows = [persona(), persona(other), space(1), space(2), space(51, other),
                    folder(10, 51, owner: other), folder(11, 51, 10), tab(20, 99, 10), tab(21, 1, nil, owner: name(80))]
        let plan = try IncomingSidebarRecords.plan(records: rows, deleted: [:], foundAt: now, defaultEngine: .webKit)
        let orphan = try #require(plan.sidebar.folders.first { $0.id.uuidString == name(11) })
        #expect([name(1), name(2)].contains(orphan.spaceID.uuidString) && orphan.parentID == nil)
        let pinned = try #require(plan.sidebar.pinnedTabs.first)
        #expect([name(1), name(2)].contains(pinned.spaceID.uuidString) && pinned.folderID == nil)
        #expect(!plan.sidebar.pinnedTabs.contains { $0.id.uuidString == name(21) })
    }
}
