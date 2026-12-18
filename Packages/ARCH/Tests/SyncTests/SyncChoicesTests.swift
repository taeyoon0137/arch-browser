// Checks that a favorite deleted while Sidebar sync is turned off stays in iCloud and comes back when the switch is turned on again, using a stand-in session and `FakeSyncEngine`.
import ARCHEngine
import ARCHTestSupport
import Browsing
import CloudKit
import Foundation
import Plugins
import Testing
@testable import Sync

@MainActor @Suite struct SyncChoicesTests {
    enum Item: CaseIterable, Equatable, Sendable { case sidebar, siteRules }

    private final class State: SyncedSidebar, SyncedPlugins {
        let defaultEngine = EngineKind.webKit
        let needsFullSidebarSync = false
        var onSidebarSyncSave: ((SidebarSyncState) -> Void)?
        var onOpenTabsSyncSave: (([OpenTabsSpace]) -> Void)?
        var onShowRemoteTabsChange: ((Bool) -> Void)?
        var onPluginSyncChange: (() -> Void)?
        var remoteTabGroups: [RemoteTabGroup] = []
        var showRemoteTabs = true
        var isSidebarSyncEnabled = false
        var active = false
        var hasOpenTabs = false
        var sidebarSyncState = SidebarSyncState(personas: [Persona(id: Persona.defaultID, name: "Default")],
            spaces: [Space(name: "Personal")], folders: [], favorites: [], pinnedTabs: [])
        var pluginSyncItems: [PersonaPluginSyncItem] = []
        var openTabsSyncState: [OpenTabsSpace] {
            sidebarSyncState.spaces.map { space in
                .init(personaID: space.resolvedPersonaID, spaceID: space.id, tabs: hasOpenTabs ? [
                    RemoteTab(url: URL(string: "https://example.test/open")!, title: "Open", engine: .webKit, order: 0)
                ] : [])
            }
        }
        func finishSidebarSyncRecovery() {}
        func saveNow() -> Result<Void, Error> {
            onSidebarSyncSave?(sidebarSyncState)
            onOpenTabsSyncSave?(openTabsSyncState)
            return .success(())
        }
        func applyFirstSidebarSync(_ incoming: SidebarSyncState, replacements: SidebarSyncReplacements) {
            applySidebarSync(incoming, deletions: SidebarSyncDeletions())
        }
        func applySidebarSync(_ incoming: SidebarSyncState, deletions: SidebarSyncDeletions) {
            func merged<T: Identifiable>(_ current: [T], _ incoming: [T], removing deleted: Set<UUID>) -> [T] where T.ID == UUID {
                let names = Set(incoming.map(\.id))
                return (incoming + current.filter { !names.contains($0.id) }).filter { !deleted.contains($0.id) }
            }
            let old = sidebarSyncState
            sidebarSyncState = .init(personas: merged(old.personas, incoming.personas, removing: deletions.personas),
                spaces: merged(old.spaces, incoming.spaces, removing: deletions.spaces),
                folders: merged(old.folders, incoming.folders, removing: deletions.folders),
                favorites: merged(old.favorites, incoming.favorites, removing: deletions.favorites),
                pinnedTabs: merged(old.pinnedTabs, incoming.pinnedTabs, removing: deletions.tabs),
                siteRules: merged(old.siteRules, incoming.siteRules, removing: deletions.siteRules))
        }
        func setPluginSyncActive(_ active: Bool) { self.active = active }
        func applyPluginSync(_ items: [PersonaPluginSyncItem], deleted: [PersonaPluginSyncItem]) throws {
            for item in items {
                pluginSyncItems.removeAll { $0.personaID == item.personaID && $0.item.id == item.item.id }
                pluginSyncItems.append(item)
            }
            for item in deleted { pluginSyncItems.removeAll { $0.personaID == item.personaID && $0.item.id == item.item.id } }
            onPluginSyncChange?()
        }
    }

    @MainActor private final class Fixture {
        let suite = TestDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let database = SyncDatabase(containerIdentifier: "test.sync.choices", environment: "Development")
        let state = State()
        let defaults: UserDefaults
        var controller: SyncController!
        var engines: [FakeSyncEngine] = []
        var nextFetch: [SyncEvent] = []
        var server: [String: CKRecord] = [:]
        var now = Date(timeIntervalSinceReferenceDate: 100_000)
        let debounce = ManualDebounce()
        init() { defaults = suite.defaults; makeController() }
        func makeController() {
            controller = SyncController(sidebar: state, plugins: state, directory: directory, defaults: defaults,
                notifications: NotificationCenter(), check: { [weak self] in
                    self.map { .available($0.database) } ?? .unavailable(.temporarilyUnavailable)
                }, factory: FakeSyncEngine.factory { [weak self] engine in
                    guard let self else { return }
                    engines.append(engine); engine.fetchScript = nextFetch; nextFetch = []
                    engine.onSavedBatch = { [weak self] batch in
                        for row in batch.records { self?.server[row.recordID.recordName] = row }
                        for name in batch.deletedRecordNames { self?.server[name] = nil }
                    }
                }, now: { [weak self] in self?.now ?? .distantPast }, remoteDebounce: .milliseconds(5),
                   sleep: { [debounce] _ in try await debounce.sleep() }, remoteDeviceName: { "Desk" })
        }
        func start() async throws -> FakeSyncEngine {
            await controller.setEnabled(true)
            let engine = try #require(engines.last)
            try await engine.sendChanges()
            return engine
        }
        func set(_ item: Item, _ enabled: Bool) async {
            switch item {
            case .sidebar: await controller.setSidebarEnabled(enabled)
            case .siteRules: await controller.setSiteRulesEnabled(enabled)
            }
        }
        func edit(_ item: Item, value: String, id: UUID) {
            let old = state.sidebarSyncState
            switch item {
            case .sidebar:
                var favorites = old.favorites.filter { $0.id != id }
                favorites.append(Favorite(id: id, url: URL(string: "https://example.test/favorite")!, title: value, personaID: Persona.defaultID))
                state.sidebarSyncState = .init(personas: old.personas, spaces: old.spaces, folders: old.folders,
                    favorites: favorites, pinnedTabs: old.pinnedTabs, siteRules: old.siteRules)
            case .siteRules:
                var rules = old.siteRules.filter { $0.id != id }
                rules.append(SiteRule(id: id, host: "example.test", pathPrefix: "/\(value)", spaceID: old.spaces[0].id,
                    personaID: Persona.defaultID, modifiedAt: now))
                state.sidebarSyncState = .init(personas: old.personas, spaces: old.spaces, folders: old.folders,
                    favorites: old.favorites, pinnedTabs: old.pinnedTabs, siteRules: rules)
            }
        }
        func notify(_ item: Item) throws {
            switch item {
            case .sidebar, .siteRules: try state.saveNow().get()
            }
        }
        func value(_ item: Item, id: UUID) -> String? {
            switch item {
            case .sidebar: state.sidebarSyncState.favorites.first { $0.id == id }?.title
            case .siteRules: state.sidebarSyncState.siteRules.first { $0.id == id }?.pathPrefix.dropFirst().description
            }
        }
        func record(_ item: Item, id: UUID) throws -> SyncRecord {
            switch item {
            case .sidebar: return try #require(SidebarRecords.records(from: state.sidebarSyncState, foundAt: now).first { $0.recordType == .favorite && $0.recordName == id.uuidString })
            case .siteRules: return try #require(SidebarRecords.records(from: state.sidebarSyncState, foundAt: now).first { $0.recordType == .siteRule && $0.recordName == id.uuidString })
            }
        }
        func clean() {
            controller?.applicationWillTerminate()
            controller = nil
            suite.remove()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test(arguments: [Item.sidebar])
    func localDeletionWhilePausedDoesNotDeleteTheCloudCopyOnResume(item: Item) async throws {
        let f = Fixture(); defer { f.clean() }
        let id = UUID()
        f.edit(item, value: "light", id: id)
        let engine = try await f.start()
        let row = try f.record(item, id: id)
        await f.set(item, false)
        let old = f.state.sidebarSyncState
        f.state.sidebarSyncState = .init(personas: old.personas, spaces: old.spaces, folders: old.folders,
            favorites: item == .sidebar ? [] : old.favorites, pinnedTabs: old.pinnedTabs,
            siteRules: item == .siteRules ? [] : old.siteRules)
        try f.notify(item)
        try await engine.sendChanges()
        #expect(f.server[row.recordName] != nil)
        await f.set(item, true)
        #expect(f.value(item, id: id) == "light")
        #expect(!engine.pendingChanges.contains(.deleteRecord(row.recordName)))
    }
}
