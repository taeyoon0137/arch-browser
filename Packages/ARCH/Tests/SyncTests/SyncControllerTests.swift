// Checks that `SyncController` keeps fetched pages and writes `sync.json` only after the session saved them, that records this build cannot apply wait on the server instead of being deleted, and that a replacement sidebar restores the server's items instead of deleting what the old `sync.json` knew.
import ARCHEngine
import ARCHTestSupport
import Browsing
import CloudKit
import Foundation
import Testing
@testable import Sync

@MainActor @Suite struct SyncControllerTests {
    private final class Sidebar: SyncedSidebar {
        var needsFullSidebarSync = false
        let defaultEngine = EngineKind.webKit
        /// Called when sync ends the recovery, as the session then clears its marker in `session.json`.
        var onFinishRecovery: (() -> Void)?
        func finishSidebarSyncRecovery() {
            guard needsFullSidebarSync else { return }
            needsFullSidebarSync = false
            onFinishRecovery?()
        }
        var sidebarSyncState: SidebarSyncState
        var onSidebarSyncSave: ((SidebarSyncState) -> Void)?
        var firstReplacements: [SidebarSyncReplacements] = []
        var failSave = false
        var rulesAreReadOnly = false
        var beforeSave: (() throws -> Void)?
        var saved: SidebarSyncState?

        init() {
            sidebarSyncState = SidebarSyncState(personas: [Persona(id: Persona.defaultID, name: "Default")],
                                                spaces: [Space(name: "Personal")], folders: [], favorites: [], pinnedTabs: [])
        }

        private func projected(_ state: SidebarSyncState) -> SidebarSyncState {
            SidebarSyncState(personas: state.personas, spaces: state.spaces, folders: state.folders, favorites: state.favorites,
                pinnedTabs: state.pinnedTabs, siteRules: rulesAreReadOnly ? [] : state.siteRules, canSyncSiteRules: !rulesAreReadOnly)
        }
        func applySidebarSync(_ state: SidebarSyncState, deletions: SidebarSyncDeletions) { sidebarSyncState = projected(state) }
        func applyFirstSidebarSync(_ state: SidebarSyncState, replacements: SidebarSyncReplacements) {
            firstReplacements.append(replacements)
            sidebarSyncState = projected(state)
        }
        @discardableResult func saveNow() -> Result<Void, Error> {
            Result {
                try beforeSave?()
                if failSave { throw CocoaError(.fileWriteOutOfSpace) }
                saved = sidebarSyncState
                onSidebarSyncSave?(sidebarSyncState)
            }
        }
        func renameSpace(_ name: String) {
            let state = sidebarSyncState
            var spaces = state.spaces
            spaces[0].name = name
            sidebarSyncState = .init(personas: state.personas, spaces: spaces, folders: state.folders, favorites: state.favorites, pinnedTabs: state.pinnedTabs)
        }
    }

    @MainActor private final class Fixture {
        let database = SyncDatabase(containerIdentifier: "test.container", environment: "Development")
        let name = UUID().uuidString
        let directory: URL
        let suite: TestDefaults
        let defaults: UserDefaults
        let center = NotificationCenter()
        let sidebar = Sidebar()
        var clock = Date(timeIntervalSinceReferenceDate: 100)
        var engines: [FakeSyncEngine] = []
        var onCreate: ((FakeSyncEngine) -> Void)?
        var checks = 0
        var answer: (() async -> SyncAvailability.Status)?
        var controller: SyncController!
        /// The remote tabs debounce, which ends only when a test opens it, so that a slow run cannot publish this Mac's tabs partway through a test.
        let debounce = ManualDebounce()

        init() {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            suite = TestDefaults(named: name)
            defaults = suite.defaults
            newController()
        }
        func newController() {
            controller = SyncController(sidebar: sidebar, directory: directory, defaults: defaults, notifications: center,
                // Weak, not unowned: under load a check or an engine can still call in after the test that made the fixture has ended.
                check: { [weak self] in
                    guard let self else { return .unavailable(.temporarilyUnavailable) }
                    checks += 1
                    if let answer { return await answer() }
                    return .available(database)
                }, factory: FakeSyncEngine.factory { [weak self] engine in self?.engines.append(engine); self?.onCreate?(engine) },
                now: { [weak self] in self?.clock ?? Date(timeIntervalSinceReferenceDate: 100) }, sleep: { [debounce] _ in try await debounce.sleep() })
        }
        var file: URL { directory.appendingPathComponent(SyncMirror.fileName) }
        var copy: SyncMirror { SyncMirror.read(from: file, database: database) }
        var space: Space { sidebar.sidebarSyncState.spaces[0] }

        func clean() {
            controller = nil
            suite.remove()
            try? FileManager.default.removeItem(at: directory)
        }
        func startAndSend() async throws -> FakeSyncEngine {
            await controller.setEnabled(true)
            let engine = try #require(engines.last)
            try await engine.sendChanges()
            return engine
        }
    }

    @Test func holdsFetchedPagesAndWritesTheSyncFileOnlyAfterTheSessionSavedThem() async throws {
        let f = Fixture()
        defer { f.clean() }
        let local = f.space
        let fresh = Space(name: "Personal")
        let remote = SidebarSyncState(personas: f.sidebar.sidebarSyncState.personas, spaces: [fresh], folders: [], favorites: [], pinnedTabs: [])
        let rows = try SidebarRecords.records(from: remote, foundAt: f.clock).map { SyncCloudKitRecords.ckRecord(from: $0) }
        f.onCreate = {
            $0.fetchScript = [.fetchedChanges(.init(records: rows))]
            $0.fetchFailure = .networkUnavailable
        }
        await f.controller.setEnabled(true)
        #expect(f.space.id == local.id && !FileManager.default.fileExists(atPath: f.file.path))
        f.sidebar.renameSpace("Personal")
        try f.sidebar.saveNow().get()
        f.sidebar.failSave = true
        await f.controller.refresh()
        #expect(f.space.id == fresh.id && f.sidebar.saved?.spaces.first?.id == local.id)
        #expect(!FileManager.default.fileExists(atPath: f.file.path))
        f.sidebar.failSave = false
        f.sidebar.beforeSave = { #expect(!FileManager.default.fileExists(atPath: f.file.path)) }
        await f.controller.refresh()
        #expect(f.sidebar.saved?.spaces.first?.id == fresh.id && f.copy.records[fresh.id.uuidString] != nil)
        f.sidebar.beforeSave = nil
    }

    /// A record this build cannot apply, such as a space with a newer build's tint, waits on the server with the tab in it: the rest of the fetch applies, and a later save neither deletes nor overwrites them. A later launch that can apply them, as a newer build can, shows them instead of deleting them.
    @Test func aRecordThisBuildCannotApplyWaitsWhileTheRestSyncs() async throws {
        let f = Fixture()
        defer { f.clean() }
        let engine = try await f.startAndSend()
        let lab = UUID().uuidString, labTab = UUID().uuidString, work = UUID().uuidString
        func row(_ type: SyncRecordType, _ name: String, _ fields: [String: SyncValue]) -> CKRecord {
            SyncCloudKitRecords.ckRecord(from: SyncRecord(recordType: type, recordName: name, fields: fields, modifiedAt: f.clock))
        }
        func space(_ name: String, tint: String) -> CKRecord {
            row(.space, name, ["persona": .reference("default"), "name": .text("Room"), "symbol": .text("star"), "tint": .text(tint), "order": .number(5)])
        }
        engine.fetchScript = [.fetchedChanges(.init(records: [space(work, tint: "green"), space(lab, tint: "ultraviolet"),
            row(.tab, labTab, ["persona": .reference("default"), "space": .reference(lab), "engine": .text("webKit"), "order": .number(1)])]))]
        await f.controller.refresh()
        #expect(f.sidebar.sidebarSyncState.spaces.map(\.id.uuidString).contains(work))
        #expect(!f.sidebar.sidebarSyncState.spaces.map(\.id.uuidString).contains(lab) && f.sidebar.sidebarSyncState.pinnedTabs.isEmpty)
        #expect(f.copy.records[lab] != nil && f.copy.records[labTab] != nil)
        f.sidebar.renameSpace("Edited")
        try f.sidebar.saveNow().get()
        let pending = Set(engine.pendingChanges)
        #expect(pending.contains(SyncPendingChange.saveRecord(f.space.id.uuidString)))
        #expect(pending.isDisjoint(with: [SyncPendingChange.saveRecord(lab), .deleteRecord(lab), .saveRecord(labTab), .deleteRecord(labTab)]))
        // A launch of a build that reads the tint, as this file then holds it.
        try await engine.sendChanges()
        var file = f.copy
        file.records[lab] = space(lab, tint: "green")
        try file.write(to: f.file, database: f.database)
        f.newController()
        await f.controller.refresh()
        let later = try #require(f.engines.last)
        #expect(f.sidebar.sidebarSyncState.spaces.map(\.id.uuidString).contains(lab))
        #expect(f.sidebar.sidebarSyncState.pinnedTabs.map(\.id.uuidString).contains(labTab))
        #expect(!later.pendingChanges.contains(.deleteRecord(lab)) && !later.pendingChanges.contains(.deleteRecord(labTab)))
        #expect(f.copy.unapplied.isEmpty)
    }

    /// A Mac whose session did not load starts with an empty replacement sidebar. Compared with the old `sync.json`, every item the file knows would become a delete for every Mac, so sync starts from the server, and the session's marker ends only once `sync.json` holds what was fetched.
    @Test func aReplacementSidebarRestoresTheServersItemsInsteadOfDeletingThem() async throws {
        let f = Fixture()
        defer { f.clean() }
        let personas = f.sidebar.sidebarSyncState.personas
        let space = f.space
        let favorite = Favorite(url: URL(string: "https://example.test/kept")!, title: "Old", personaID: Persona.defaultID)
        let name = favorite.id.uuidString
        f.sidebar.sidebarSyncState = SidebarSyncState(personas: personas, spaces: [space], folders: [], favorites: [favorite], pinnedTabs: [])
        _ = try await f.startAndSend()
        await f.controller.waitUntilIdle()
        try #require(f.copy.records[name] != nil)
        // The session file was lost: a new sidebar, and the server still holds the items, the favorite renamed on another Mac.
        f.sidebar.sidebarSyncState = SidebarSyncState(personas: personas, spaces: [Space(name: "Personal")], folders: [], favorites: [], pinnedTabs: [])
        f.sidebar.needsFullSidebarSync = true
        var renamed = favorite
        renamed.title = "Server"
        let server = SidebarSyncState(personas: personas, spaces: [space], folders: [], favorites: [renamed], pinnedTabs: [])
        let rows = try SidebarRecords.records(from: server, foundAt: f.clock).map { SyncCloudKitRecords.ckRecord(from: $0) }
        f.onCreate = { $0.fetchScript = [.fetchedChanges(.init(records: rows))] }
        var fileAtRecovery: Data?
        // The bytes on disk, read without waiting for queued writes.
        f.sidebar.onFinishRecovery = { fileAtRecovery = try? Data(contentsOf: f.file) }
        f.newController()
        await f.controller.refresh()
        let later = try #require(f.engines.last)
        // Pending or already sent: the send that follows the fetch can run before this line.
        #expect(!later.pendingChanges.contains(.deleteRecord(name)) && !later.batches.flatMap(\.deletedRecordNames).contains(name))
        #expect(f.sidebar.sidebarSyncState.favorites.map(\.id).contains(favorite.id))
        let copy = f.directory.appendingPathComponent("recovery.json")
        try #require(fileAtRecovery).write(to: copy)
        let atRecovery = SyncMirror.read(from: copy, database: f.database)
        #expect(atRecovery.records[name].flatMap(SyncCloudKitRecords.syncRecord(from:))?[.title] == .text("Server"))
    }
}
