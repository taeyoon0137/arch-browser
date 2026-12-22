// Coordinates the signed-in user's private sync database. The account check must succeed
// and the user's toggle must be on before the controller starts a sync engine.
import Browsing
import CloudKit
import Combine
import Foundation

/// Coordinates account availability, local sidebar saves, and CloudKit sync engine events.
@MainActor public final class SyncController: ObservableObject {
    public static let enabledKey = "ARCHSyncEnabled"
    public static let sidebarEnabledKey = "ARCHSyncSidebarEnabled"
    public static let settingsEnabledKey = "ARCHSyncSettingsEnabled"
    public static let siteRulesEnabledKey = "ARCHSyncSiteRulesEnabled"
    @Published public private(set) var isSidebarEnabled: Bool
    @Published public private(set) var isSettingsEnabled: Bool
    @Published public private(set) var isSiteRulesEnabled: Bool
    public static let pluginsEnabledKey = "ARCHSyncPluginsEnabled"
    @Published public private(set) var isPluginsEnabled: Bool
    public static let showRemoteTabsKey = "ARCHShowRemoteTabs"
    static let remoteDeviceIDKey = "ARCHRemoteTabsDeviceID"
    static let remoteCleanupKey = "ARCHRemoteTabsCleanupPending"
    static let remoteCleanupDatabaseKey = "ARCHRemoteTabsCleanupDatabase"
    @Published public private(set) var showRemoteTabs: Bool
    @Published public private(set) var availability: SyncAvailability.Status = .unavailable(.temporarilyUnavailable)
    @Published public private(set) var isEnabled: Bool
    @Published public private(set) var isDeletingCloudData = false
    @Published public private(set) var offReason: SyncOffReason?
    @Published public private(set) var lastError: String?
    @Published public private(set) var lastSync: Date?
    @Published public private(set) var hasCheckedAvailability = false
    @Published public private(set) var isCheckingAvailability = false
    /// Platform notification registration follows the engine lifetime. Persona deletion
    /// messaging follows the saved preference, including edits queued while temporarily offline.
    public var onRunningChange: ((Bool) -> Void)?
    public var onEnabledChange: ((Bool) -> Void)?
    public let settings: SyncedSettings

    private let sidebar: any SyncedSidebar
    private let plugins: (any SyncedPlugins)?
    private let defaults: UserDefaults
    private let url: URL
    private let check: () async -> SyncAvailability.Status
    private let factory: SyncEngineFactory
    private let now: () -> Date
    private let remoteDeviceID: String
    private let remoteDeviceName: () -> String
    private let remoteDebounce: Duration
    /// Waits out the remote tabs debounce. A test passes a sleep it ends itself, so the debounce ends when the test says instead of after a time.
    private let sleep: (Duration) async throws -> Void
    private(set) var remoteDebounceTask: Task<Void, Never>?
    /// The tasks the controller starts on its own, kept until each ends, so that a test can wait for them to end (`waitUntilIdle()`) instead of for a time to pass.
    private var running: [Int: Task<Void, Never>] = [:]
    private var runningCount = 0
    private var remoteHeartbeatTask: Task<Void, Never>?
    private var pendingOpenTabs: [OpenTabsSpace]?
    private var publishedOpenTabs: [OpenTabsSpace] = []
    private var outgoingRemoteTabs: [SyncRecord]?
    private var remoteDeletionCandidates = Set<String>()
    private var remoteCleanup: RemoteTabsCleanup?
    private let notifications: NotificationCenter
    private var observers: [NSObjectProtocol] = []
    private var accountContainer: (() -> AnyObject?)?
    private var requestedAccountCheck = false
    private var checkNumber = 0
    private var database: SyncDatabase?
    private var engine: (any SyncEngineClient)? {
        didSet {
            if (oldValue == nil) != (engine == nil) { onRunningChange?(engine != nil) }
        }
    }
    private var delegate: Delegate?
    private var mirror = SyncMirror() {
        didSet { mirrorRevision &+= 1 }
    }
    /// Counts the mirror's changes, so that a session save can tell whether the mirror changed since the last comparison.
    private var mirrorRevision = 0
    /// What the last comparison after a session save started from. A save that changes none of it compares to the same result, so it skips the comparison and the mirror's write. Most saves are such: the session saves a change of space or selected tab, which sync leaves out, and the comparison on the main thread would otherwise stall the space's slide.
    private var lastSavedComparison: SavedComparison?
    private var durableSidebar: SidebarSyncState?
    private var refusedDeletes = Set<String>()
    private var refusedSaves: [String: SyncRecord] = [:]
    private static let offReasonKey = "ARCHSyncOffReason"
    private static let discardStateKey = "ARCHSyncDiscardPreviousState"
    /// Set while a confirmed Delete iCloud Data waits for the server, so that a launch after a quit in that time can say the data is still there.
    private static let deletionRequestedKey = "ARCHSyncDeletionRequested"
    /// Set while the controller applies incoming changes or builds a batch of outgoing records (`docs/sync.md`, Crash-loop guard).
    static let applyingKey = "ARCHSyncApplyingChanges"
    /// The key marks the time of an apply or a batch build, not a crash, so the message names only the quit.
    static let interruptedApplyMessage = localized("Sync turned off because Arch quit before it finished syncing with iCloud. Turn it on to try again.")
    private var guardHolds = 0
    private var quitBeforeDeletion: (any SyncEngineClient)?
    private var first = false
    private var fetching = false
    private var applying = false
    private var fetched: [String: CKRecord] = [:]
    private var deleted: [String: SyncRecordType] = [:]
    private var deletedNames = Set<String>()
    private var unknown = Set<String>()
    private var missingZone = false
    private var awaitingZoneSave = false
    private var pendingState: Data?
    private var fetchTask: Task<Void, Never>?
    private var needsRecoveryFetch = false
    private var deletionSendInFlight = false
    /// The unapplied mirror records that this launch's first fetch applies as if fetched (`SyncMirror.unapplied`).
    private var reapplying = Set<String>()

    public convenience init(sidebar: any SyncedSidebar, plugins: (any SyncedPlugins)? = nil, directory: URL) {
        let availability = SyncAvailability()
        self.init(sidebar: sidebar, plugins: plugins, directory: directory, defaults: UserDefaults.standard, check: availability.check,
                  factory: { CloudKitSyncEngine(database: $0, stateSerialization: $1, delegate: $2) })
        if let entitlement = availability.entitledDatabase() {
            accountContainer = { CKContainer(identifier: entitlement.containerIdentifier) }
        } else {
            self.availability = .unavailable(.notSignedForICloud)
            hasCheckedAvailability = true
        }
    }

    init(sidebar: any SyncedSidebar, plugins: (any SyncedPlugins)? = nil, directory: URL, defaults: UserDefaults,
         notifications: NotificationCenter = .default, check: @escaping () async -> SyncAvailability.Status,
         factory: @escaping SyncEngineFactory, now: @escaping () -> Date = Date.init,
         remoteDebounce: Duration = .seconds(10), sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         remoteDeviceName: @escaping () -> String = { Host.current().localizedName ?? "Mac" }) {
        self.sidebar = sidebar
        self.plugins = plugins
        self.defaults = defaults
        self.notifications = notifications
        self.check = check
        self.factory = factory
        self.now = now
        self.remoteDebounce = remoteDebounce
        self.sleep = sleep
        self.remoteDeviceName = remoteDeviceName
        remoteDeviceID = defaults.string(forKey: Self.remoteDeviceIDKey).flatMap(UUID.init(uuidString:))?.uuidString ?? UUID().uuidString
        defaults.set(remoteDeviceID, forKey: Self.remoteDeviceIDKey)
        showRemoteTabs = defaults.object(forKey: Self.showRemoteTabsKey) as? Bool ?? true
        url = directory.appendingPathComponent(SyncMirror.fileName)
        settings = SyncedSettings(defaults: defaults)
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        isSidebarEnabled = defaults.object(forKey: Self.sidebarEnabledKey) as? Bool ?? true
        isSettingsEnabled = defaults.object(forKey: Self.settingsEnabledKey) as? Bool ?? true
        isSiteRulesEnabled = defaults.object(forKey: Self.siteRulesEnabledKey) as? Bool ?? true
        isPluginsEnabled = defaults.object(forKey: Self.pluginsEnabledKey) as? Bool ?? true
        offReason = defaults.string(forKey: Self.offReasonKey).flatMap(SyncOffReason.init(rawValue:))
        if defaults.bool(forKey: Self.applyingKey) {
            // Settings ▸ Sync shows the reason at every launch until sync is turned on again.
            isEnabled = false
            defaults.set(false, forKey: Self.enabledKey)
            lastError = Self.interruptedApplyMessage
        }
        sidebar.showRemoteTabs = showRemoteTabs
        sidebar.isSidebarSyncEnabled = isEnabled && isSidebarEnabled
        sidebar.onShowRemoteTabsChange = { [weak self] in self?.setShowRemoteTabs($0) }
        observers.append(notifications.addObserver(forName: UserDefaults.didChangeNotification, object: defaults, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        })
    }

    /// Only while an engine runs, so that a session save with sync off builds no projection.
    private func observeSidebarSaves() {
        sidebar.onSidebarSyncSave = { [weak self] state in self?.sidebarSaved(state) }
        plugins?.onPluginSyncChange = { [weak self] in self?.pluginsChanged() }
        sidebar.onOpenTabsSyncSave = { [weak self] state in
            guard let self, !applying else { return }
            scheduleRemoteTabs(state)
        }
    }

    // The account notification's object is the entitled container. Retain it as long as the observer.
    func observeAccountChanges(of container: AnyObject) {
        observers.append(notifications.addObserver(forName: .CKAccountChanged, object: container, queue: .main) { [weak self, container] _ in
            _ = container
            MainActor.assumeIsolated { self?.spawn { [weak self] in await self?.refresh() } }
        })
    }
    deinit {
        remoteDebounceTask?.cancel()
        remoteHeartbeatTask?.cancel()
        for observer in observers { notifications.removeObserver(observer) }
    }

    /// Saves the user's sync choice, checking availability when turning it on and stopping the engine when turning it off.
    public func setEnabled(_ enabled: Bool) async {
        guard !isDeletingCloudData else { return }
        checkNumber += 1
        let requestNumber = checkNumber
        if guardHolds == 0, defaults.bool(forKey: Self.applyingKey) {
            // The user's choice ends the hold: turning sync on applies the changes again.
            defaults.removeObject(forKey: Self.applyingKey)
            lastError = nil
        }
        if enabled {
            recordOffReason(nil)
            await remoteCleanup?.stop()
            guard requestNumber == checkNumber else { return }
            remoteCleanup = nil
        }
        updateEnabled(enabled)
        if !enabled { plugins?.setPluginSyncActive(false) }
        if enabled { await refresh() } else {
            checkNumber += 1
            isCheckingAvailability = false
            let target = database
            await stop()
            if let target { await cleanUpRemoteTabs(in: target) }
        }
    }

    /// This Mac's preference controls both publishing and displaying other Macs' tabs.
    public func setShowRemoteTabs(_ value: Bool) {
        guard showRemoteTabs != value else { return }
        showRemoteTabs = value
        defaults.set(value, forKey: Self.showRemoteTabsKey)
        sidebar.showRemoteTabs = value
        remoteDebounceTask?.cancel()
        remoteDebounceTask = nil
        pendingOpenTabs = nil
        if isDeletingCloudData {
            outgoingRemoteTabs = value ? nil : []
            updateRemoteFolders()
            return
        }
        if value, let engine {
            // Hold publication immediately; the successful fetch schedules the new snapshot.
            fetching = true
            if fetchTask != nil { needsRecoveryFetch = true; return }
            spawn { [weak self] in
                guard let self, self.engine === engine else { return }
                await requestFetch()
            }
            return
        } else if !value {
            outgoingRemoteTabs = []
            publishedOpenTabs = []
            compareRemoteTabs()
            persist()
            if let engine { flushHeldChanges(on: engine) }
        }
        updateRemoteFolders()
    }

    /// Called after the user confirms the deletion. Keep the previous file until the server
    /// confirms the zone is gone. Interrupted or refused requests can be retried explicitly.
    public func deleteCloudData() async {
        guard let engine, isEnabled, !isDeletingCloudData else { return }
        isDeletingCloudData = true
        plugins?.setPluginSyncActive(false)
        lastError = nil
        defaults.set(true, forKey: Self.deletionRequestedKey)
        engine.add([.deleteZone])
        await sendZoneDeletion(on: engine)
    }

    /// Sends a confirmed zone deletion and resumes sync if the request fails.
    private func sendZoneDeletion(on engine: any SyncEngineClient) async {
        guard !deletionSendInFlight else { return }
        lastError = nil
        deletionSendInFlight = true
        defer { if self.engine === engine { deletionSendInFlight = false } }
        do { try await guarded { try await engine.sendChanges() } }
        catch {
            if self.engine === engine, !engine.pendingChanges.contains(.deleteZone) {
                lastError = localized("Arch could not delete its iCloud data.")
            }
        }
        guard self.engine === engine, isDeletingCloudData else { return }
        if engine.pendingChanges.contains(.deleteZone), lastError == nil {
            // CloudKit owns retries for offline and temporarily unavailable accounts. Keep the
            // live request scoped to this engine. A relaunch starts from the pre-deletion file.
            lastError = localized("Arch is waiting to delete its iCloud data.")
            return
        }
        await resumeAfterDeleteFailure(on: engine,
            message: lastError ?? localized("Arch could not delete its iCloud data. Try again when connected."))
    }

    /// The engine dropped what it fetched while the deletion waited but kept its change token past it, so a new engine starts from `sync.json`, which kept the state from before the deletion, and fetches those changes again.
    private func resumeAfterDeleteFailure(on engine: any SyncEngineClient, message: String) async {
        guard self.engine === engine else { return }
        defaults.removeObject(forKey: Self.deletionRequestedKey)
        await stop()
        await refresh()
        if self.engine != nil { lastError = message }
    }

    /// Launch and activation can read the local toggle and entitlements. The first account
    /// request comes from an explicit opt-in or an existing enabled preference.
    public func refreshIfRequested() async {
        guard isEnabled || requestedAccountCheck || defaults.bool(forKey: Self.remoteCleanupKey) else { return }
        await refresh()
    }

    /// Refresh after an explicit account request or the observed container's account change.
    public func refresh() async {
        requestedAccountCheck = true
        if let makeContainer = accountContainer {
            accountContainer = nil
            if let container = makeContainer() { observeAccountChanges(of: container) }
        }
        isCheckingAvailability = true
        checkNumber += 1
        let number = checkNumber
        let result = await check()
        guard number == checkNumber else { return }
        isCheckingAvailability = false
        hasCheckedAvailability = true
        availability = result
        if case .unavailable(.noAccount) = result, isEnabled, engine != nil || FileManager.default.fileExists(atPath: url.path) {
            // The availability notification can arrive before the engine's sign-out event.
            // Invalidate its token now so a subsequent account cannot resume it. Before any
            // sync there is no token, and the opt-in waits for an account as for the other reasons.
            disableAfterLoss(.accountChanged)
            return
        }
        guard case .available(let target) = result else {
            if case .unavailable(.noAccount) = result {
                defaults.removeObject(forKey: Self.remoteCleanupKey)
                defaults.removeObject(forKey: Self.remoteCleanupDatabaseKey)
                await remoteCleanup?.stop()
                guard number == checkNumber else { return }
                remoteCleanup = nil
            }
            await stop()
            return
        }
        guard isEnabled else {
            await stop()
            await cleanUpRemoteTabs(in: target)
            return
        }
        if database != target || engine == nil {
            await stop()
            guard number == checkNumber, isEnabled else { return }
            database = target
            do {
                try discardPreviousStateIfNeeded()
            } catch {
                lastError = localized("The previous sync state could not be removed.")
                return
            }
            // A recovered or replacement local session says nothing about deletions. Its old
            // mirror could turn every missing row into an outgoing delete. A nil token and
            // first-sync merge restore the complete zone while preserving local-only additions.
            mirror = sidebar.needsFullSidebarSync ? SyncMirror() : SyncMirror.read(from: url, database: target)
            reapplying = mirror.unapplied.filter {
                mirror.records[$0].flatMap { SyncRecordType(rawValue: $0.recordType) }.map(syncs) == true
            }
            for name in reapplying { fetched[name] = mirror.records[name] }
            first = mirror.isEmpty
            fetching = true
            lastError = nil
            let delegate = Delegate(self)
            self.delegate = delegate
            engine = factory(target, mirror.engineState, delegate)
            discardPendingChanges(for: Set(SyncRecordType.allCases.filter { !syncs($0) && $0 != .remoteTabs }))
            let oldRemoteSaves = mirror.pendingSaves.filter { RemoteTabsRecords.owns($0, deviceID: remoteDeviceID) }
            remoteDeletionCandidates.formUnion((bases.filter { RemoteTabsRecords.owns($0, deviceID: remoteDeviceID) } + oldRemoteSaves).map(\.recordName))
            engine?.remove(oldRemoteSaves.map { .saveRecord($0.recordName) })
            mirror.pendingSaves.removeAll { RemoteTabsRecords.owns($0, deviceID: remoteDeviceID) }
            observeSidebarSaves()
            startRemoteHeartbeat()
            if defaults.bool(forKey: Self.deletionRequestedKey) {
                // The deletion never reached the server: `sync.json` kept its state from before it.
                defaults.removeObject(forKey: Self.deletionRequestedKey)
                quitBeforeDeletion = engine
            }
        }
        if isDeletingCloudData {
            if let engine { await sendZoneDeletion(on: engine) }
            return
        }
        refusedSaves.removeAll()
        refusedDeletes.removeAll()
        if awaitingZoneSave { engine?.add([.saveZone]) }
        await requestFetch()
        refreshRemoteTabsLiveness()
        if let quit = quitBeforeDeletion, quit === engine {
            quitBeforeDeletion = nil
            lastError = localized("Arch quit before it deleted its iCloud data. Delete it again to remove it.")
        }
    }

    /// Detaches and stops the active engine.
    private func stop() async {
        await detach()?.stop()
    }

    /// Clears the active engine, fetch, mirror, and pending state before a stop or restart.
    private func detach() -> (any SyncEngineClient)? {
        let previous = engine
        sidebar.onSidebarSyncSave = nil
        plugins?.onPluginSyncChange = nil
        plugins?.setPluginSyncActive(false)
        sidebar.onOpenTabsSyncSave = nil
        sidebar.remoteTabGroups = []
        remoteDebounceTask?.cancel()
        remoteDebounceTask = nil
        remoteHeartbeatTask?.cancel()
        remoteHeartbeatTask = nil
        pendingOpenTabs = nil
        publishedOpenTabs = []
        outgoingRemoteTabs = nil
        remoteDeletionCandidates.removeAll()
        quitBeforeDeletion = nil
        engine = nil
        delegate = nil
        isDeletingCloudData = false
        deletionSendInFlight = false
        database = nil
        needsRecoveryFetch = false
        reapplying.removeAll()
        fetchTask?.cancel()
        fetchTask = nil
        first = false
        fetching = false
        applying = false
        fetched.removeAll()
        deleted.removeAll()
        deletedNames.removeAll()
        unknown.removeAll()
        missingZone = false
        awaitingZoneSave = false
        pendingState = nil
        refusedSaves.removeAll()
        refusedDeletes.removeAll()
        durableSidebar = nil
        mirror = SyncMirror()
        return previous
    }

    /// Starts `work` and keeps it in `running` until it ends.
    private func spawn(_ work: @escaping @MainActor () async -> Void) {
        runningCount += 1
        let id = runningCount
        // The controller runs on the main actor, so the task cannot end before it is kept.
        running[id] = Task { @MainActor [weak self] in
            await work()
            self?.running[id] = nil
        }
    }

    /// Waits until every task the controller started on its own has ended, the tasks they started included. A pending remote tabs debounce is not one of them.
    func waitUntilIdle() async {
        while let task = running.values.first { await task.value }
    }

    /// Fetches changes once per active request and repeats when recovery needs another fetch.
    private func requestFetch() async {
        if let fetchTask { await fetchTask.value; return }
        guard let engine else { return }
        fetching = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                needsRecoveryFetch = false
                do { try await guarded { try await engine.fetchChanges() } }
                catch {
                    if self.engine === engine, fetching { lastError = localized("The sync fetch did not finish.") }
                }
            } while self.engine === engine && needsRecoveryFetch
            if self.engine === engine { fetchTask = nil }
        }
        fetchTask = task
        await task.value
    }

    var canSendRecords: Bool { engine != nil && !first && !fetching && !applying && !isDeletingCloudData }
    /// Builds a pending record only after the first fetch and outside an apply or deletion.
    func record(toSave name: String) -> CKRecord? {
        guard canSendRecords, let save = mirror.pendingSaves.first(where: { $0.recordName == name }) else { return nil }
        guard syncs(save.recordType) else { return nil }
        let base = mirror.records[name]
        guard base.map({ $0.recordType == save.recordType.rawValue }) ?? true else { return nil }
        return SyncCloudKitRecords.ckRecord(from: save, base: base)
    }

    /// Holds the crash-loop guard: the first hold sets `applyingKey` and the last release removes it, so an apply and a batch build that overlap write it once and leave it set until both end.
    private func holdGuard() {
        if guardHolds == 0 { defaults.set(true, forKey: Self.applyingKey) }
        guardHolds += 1
    }

    private func releaseGuard() {
        guard guardHolds > 0 else { return }
        guardHolds -= 1
        if guardHolds == 0 { defaults.removeObject(forKey: Self.applyingKey) }
    }

    /// Runs one fetch or send that Arch asks the engine for under the crash-loop guard, so that a crash inside the engine's call, as CloudKit's own check stops the app, keeps sync off at the next launch instead of stopping the app at every launch.
    private func guarded(_ call: () async throws -> Void) async rethrows {
        holdGuard()
        defer { releaseGuard() }
        try await call()
    }

    /// A quit that ends normally is no crash, so it clears the crash-loop guard that a fetch, a send, an apply, or a batch build still holds, and the next launch keeps sync on.
    public func applicationWillTerminate() {
        guardHolds = 0
        defaults.removeObject(forKey: Self.applyingKey)
    }

    private var bases: [SyncRecord] { mirror.records.values.compactMap(SyncCloudKitRecords.syncRecord(from:)) }
    /// Compares a newly saved sidebar and checkpoints changes when the engine can send them.
    private struct SavedComparison: Equatable {
        let state: SidebarSyncState
        let mirrorRevision: Int
        let choices: [Bool]
        let refusedSaves: [String: SyncRecord]
        let refusedDeletes: Set<String>
        let engineState: Data?
    }

    private func savedComparison(of state: SidebarSyncState) -> SavedComparison {
        SavedComparison(state: state, mirrorRevision: mirrorRevision,
                        choices: [isSidebarEnabled, isSettingsEnabled, isSiteRulesEnabled, isPluginsEnabled, canSendRecords],
                        refusedSaves: refusedSaves, refusedDeletes: refusedDeletes, engineState: pendingState)
    }

    private func sidebarSaved(_ state: SidebarSyncState) {
        guard engine != nil, !applying, savedComparison(of: state) != lastSavedComparison else { return }
        durableSidebar = state
        do {
            try compareSidebar(state)
            try comparePlugins()
            if canSendRecords { persist() }
            lastSavedComparison = savedComparison(of: state)
        } catch { lastError = localized("The saved sidebar could not be compared.") }
    }

    public func setSidebarEnabled(_ enabled: Bool) async {
        guard isSidebarEnabled != enabled, !isDeletingCloudData else { return }
        isSidebarEnabled = enabled
        sidebar.isSidebarSyncEnabled = isEnabled && enabled
        defaults.set(enabled, forKey: Self.sidebarEnabledKey)
        await syncChoiceChanged([.persona, .space, .folder, .favorite, .tab], enabled: enabled)
    }

    public func setSettingsEnabled(_ enabled: Bool) async {
        guard isSettingsEnabled != enabled, !isDeletingCloudData else { return }
        isSettingsEnabled = enabled
        defaults.set(enabled, forKey: Self.settingsEnabledKey)
        await syncChoiceChanged([.setting], enabled: enabled)
    }

    public func setSiteRulesEnabled(_ enabled: Bool) async {
        guard isSiteRulesEnabled != enabled, !isDeletingCloudData else { return }
        isSiteRulesEnabled = enabled
        defaults.set(enabled, forKey: Self.siteRulesEnabledKey)
        await syncChoiceChanged([.siteRule], enabled: enabled)
    }

    public func setPluginsEnabled(_ enabled: Bool) async {
        guard isPluginsEnabled != enabled, !isDeletingCloudData else { return }
        isPluginsEnabled = enabled
        defaults.set(enabled, forKey: Self.pluginsEnabledKey)
        plugins?.setPluginSyncActive(false)
        await syncChoiceChanged([.plugin], enabled: enabled)
    }

    /// Choices belong to this Mac. Disabled records remain in the mirror for a server-first
    /// replay, and their queued saves and deletions never reach the engine's next batch.
    private func syncChoiceChanged(_ types: Set<SyncRecordType>, enabled: Bool) async {
        guard engine != nil else { return }
        discardPendingChanges(for: types)
        if canSendRecords { persist() }
        if enabled {
            for row in bases where types.contains(row.recordType) && !deletedNames.contains(row.recordName) {
                reapplying.insert(row.recordName)
                if fetched[row.recordName] == nil { fetched[row.recordName] = mirror.records[row.recordName] }
            }
            await requestFetch()
        }
    }

    private func syncs(_ type: SyncRecordType) -> Bool {
        switch type {
        case .persona, .space, .folder, .favorite, .tab: isSidebarEnabled
        case .setting: isSettingsEnabled
        case .siteRule: isSiteRulesEnabled && sidebar.sidebarSyncState.canSyncSiteRules
        case .remoteTabs: showRemoteTabs
        case .plugin: isPluginsEnabled && plugins != nil
        }
    }

    private func discardPendingChanges(for types: Set<SyncRecordType>) {
        guard let engine, !types.isEmpty else { return }
        let rows = (bases + mirror.pendingSaves).filter { types.contains($0.recordType) }
        let names = Set(rows.map(\.recordName))
        mirror.unapplied.formUnion(bases.filter { types.contains($0.recordType) }.map(\.recordName))
        mirror.pendingSaves.removeAll { types.contains($0.recordType) }
        engine.remove(engine.pendingChanges.filter {
            switch $0 {
            case .saveRecord(let name), .deleteRecord(let name):
                return names.contains(name) || types.contains(.plugin) && name.hasPrefix("plugin.")
                    || types.contains(.setting) && SyncedSettings.setting(forKey: name) != nil
            case .saveZone, .deleteZone: return false
            }
        })
    }

    /// A disabled graph uses this Mac's destinations as context, never unseen cloud parents.
    private func graphContext(server: [SyncRecord], local: [SyncRecord]) -> [SyncRecord] {
        server.filter { syncs($0.recordType) } + local.filter { !syncs($0.recordType) }
    }

    private var applicableDeletions: [String: SyncRecordType] {
        mirror.deferredDeletions.merging(deleted) { _, latest in latest }.filter { syncs($0.value) }
    }

    private func selectedSidebar(_ incoming: SidebarSyncState) -> SidebarSyncState {
        let local = sidebar.sidebarSyncState
        let graph = isSidebarEnabled ? incoming : local
        return SidebarSyncState(personas: graph.personas, spaces: graph.spaces, folders: graph.folders,
            favorites: graph.favorites, pinnedTabs: graph.pinnedTabs,
            siteRules: syncs(.siteRule) ? incoming.siteRules : local.siteRules,
            canSyncSiteRules: local.canSyncSiteRules)
    }

    private func selectedDeletions(_ incoming: SidebarSyncDeletions) -> SidebarSyncDeletions {
        var result = isSidebarEnabled ? incoming : SidebarSyncDeletions()
        result.siteRules = syncs(.siteRule) ? incoming.siteRules : []
        return result
    }

    private func pluginRecords(at date: Date) throws -> [SyncRecord] {
        guard let plugins else { return [] }
        return try PluginRecords.records(from: plugins.pluginSyncItems, foundAt: date)
    }

    /// Called only after saving the plugin list or settings. Installation progress leaves outgoing
    /// records unchanged: pending installs already have records for their desired state.
    private func pluginsChanged() {
        guard engine != nil, isPluginsEnabled, !applying else { return }
        do {
            try comparePlugins()
            if canSendRecords { persist() }
        } catch { lastError = localized("The saved sidebar could not be compared.") }
    }

    private func heldPluginOwners(base: [SyncRecord]) -> Set<String> {
        let current = fetched.isEmpty ? base : base.filter { fetched[$0.recordName] == nil }
            + fetched.values.compactMap(SyncCloudKitRecords.syncRecord(from:))
        return IncomingSidebarRecords.heldOut(server: current, local: [])
    }

    private func shouldHoldPlugin(_ record: SyncRecord, heldOwners: Set<String>) -> Bool {
        guard isPluginsEnabled, plugins != nil, let item = PluginRecords.item(from: record),
              isSidebarEnabled || sidebar.sidebarSyncState.personas.contains(where: { $0.id == item.personaID }) else { return true }
        if case .reference(let owner) = record[.persona] {
            return heldOwners.contains(owner)
        }
        return true
    }

    private func comparePlugins(publish: Bool? = nil) throws {
        guard isPluginsEnabled, plugins != nil else { return }
        let records = try pluginRecords(at: now())
        let base = bases
        let heldOwners = heldPluginOwners(base: base)
        let held = Set(base.filter { $0.recordType == .plugin && shouldHoldPlugin($0, heldOwners: heldOwners) }.map(\.recordName))
        let scope = { (record: SyncRecord) in record.recordType == .plugin && !held.contains(record.recordName) && !self.shouldHoldPlugin(record, heldOwners: heldOwners) }
        let changes = SyncDiff.changes(local: records.filter(scope), scope: scope, mirror: base,
                                       pending: mirror.pendingSaves, foundAt: now())
        reconcile(changes, base: base, publish: publish ?? canSendRecords, includes: { $0.recordType == .plugin })
    }

    /// Applies only the completed fetch, preserving local-only installs and using explicit
    /// tombstones for removals. Unknown records remain untouched in the mirror.
    private func applyPlugins(local: [SyncRecord], server: [SyncRecord], base: [SyncRecord], date: Date) throws {
        let localByName = Dictionary(local.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        let baseByName = Dictionary(base.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        var removals = Dictionary(mirror.pluginDeletions.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        for row in server where row.recordType == .plugin { removals[row.recordName] = nil }
        for (name, type) in deleted where type == .plugin {
            removals[name] = baseByName[name] ?? localByName[name] ?? mirror.pendingSaves.first { $0.recordName == name }
        }
        let removedOwners = Set(applicableDeletions.filter { $0.value == .persona }.keys)
        for row in base + local + server where row.recordType == .plugin {
            if case .reference(let owner) = row[.persona], removedOwners.contains(owner) { removals[row.recordName] = row }
        }
        mirror.pluginDeletions = Array(removals.values)
        guard isPluginsEnabled, let plugins else { return }
        let heldOwners = heldPluginOwners(base: base)
        let held = Set((base + server).filter { $0.recordType == .plugin && shouldHoldPlugin($0, heldOwners: heldOwners) }.map(\.recordName))
        let scope = { (record: SyncRecord) in record.recordType == .plugin && !held.contains(record.recordName) && !self.shouldHoldPlugin(record, heldOwners: heldOwners) }
        let differences = SyncDiff.changes(local: local.filter(scope), scope: scope, mirror: base,
                                           pending: mirror.pendingSaves, foundAt: date)
        let changed = Dictionary(differences.saves.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        let localDeletions = Set(differences.deletions).subtracting(reapplying)
        let owners = Set(sidebar.sidebarSyncState.personas.map(\.id))
        var items: [PersonaPluginSyncItem] = []
        var merged: [SyncRecord] = []
        for row in server where row.recordType == .plugin && removals[row.recordName] == nil {
            guard !shouldHoldPlugin(row, heldOwners: heldOwners), let incoming = PluginRecords.item(from: row), owners.contains(incoming.personaID),
                  first || !localDeletions.contains(row.recordName) else { continue }
            let value: SyncRecord
            if let local = localByName[row.recordName] {
                let current = changed[row.recordName] ?? baseByName[row.recordName] ?? local
                let mergeBase: SyncMerge.Base = first || reapplying.contains(row.recordName) || baseByName[row.recordName].map({ shouldHoldPlugin($0, heldOwners: heldOwners) }) == true
                    ? .firstSync : baseByName[row.recordName].map(SyncMerge.Base.mirror) ?? .firstWrite
                value = SyncMerge.merge(local: current, server: row, base: mergeBase).record
            } else { value = row }
            if let item = PluginRecords.item(from: value) { items.append(item); merged.append(value) }
        }
        let removedItems = removals.values.compactMap(PluginRecords.item(from:))
        try plugins.applyPluginSync(items, deleted: removedItems)
        mirror.pluginDeletions.removeAll { PluginRecords.item(from: $0) != nil }
        let mergedNames = Set(merged.map(\.recordName))
        mirror.pendingSaves.removeAll { mergedNames.contains($0.recordName) }
        mirror.pendingSaves.append(contentsOf: merged)
    }

    private func scheduleRemoteTabs(_ state: [OpenTabsSpace]) {
        guard engine != nil, !first, isEnabled, showRemoteTabs, pendingOpenTabs != state else { return }
        pendingOpenTabs = state
        remoteDebounceTask?.cancel()
        let delay = remoteDebounce
        remoteDebounceTask = Task { @MainActor [weak self] in
            do { try await self?.sleep(delay) } catch { return }
            guard let self, !Task.isCancelled, isEnabled, showRemoteTabs, engine != nil else { return }
            remoteDebounceTask = nil
            publishedOpenTabs = state
            outgoingRemoteTabs = RemoteTabsRecords.records(from: state, deviceID: remoteDeviceID, deviceName: remoteDeviceName(), at: now())
            compareRemoteTabs()
            persist()
            if let engine { flushHeldChanges(on: engine) }
        }
    }

    /// This Mac never edits or deletes other devices' records.
    private func compareRemoteTabs() {
        guard let outgoingRemoteTabs, engine != nil else { return }
        let own = { (record: SyncRecord) in RemoteTabsRecords.owns(record, deviceID: self.remoteDeviceID) }
        let base = bases
        var changes = SyncDiff.changes(local: outgoingRemoteTabs, scope: own, mirror: base, pending: mirror.pendingSaves, foundAt: now())
        let changedNames = Set(changes.saves.map(\.recordName))
        let byName = Dictionary(base.map { ($0.recordName, $0) }) { first, _ in first }
        // A heartbeat changes only the publication time. SyncDiff otherwise ignores an unchanged payload.
        for record in outgoingRemoteTabs where !changedNames.contains(record.recordName) {
            if var previous = byName[record.recordName], record.modifiedAt > previous.modifiedAt {
                previous.modifiedAt = record.modifiedAt
                changes.saves.append(previous)
            }
        }
        remoteDeletionCandidates.formUnion(base.filter(own).map(\.recordName))
        remoteDeletionCandidates.formUnion(changes.saves.map(\.recordName))
        changes.deletions = Set(changes.deletions).union(remoteDeletionCandidates.subtracting(outgoingRemoteTabs.map(\.recordName))).sorted()
        if !changes.saves.isEmpty {
            defaults.set(true, forKey: Self.remoteCleanupKey)
            defaults.set(database?.digest, forKey: Self.remoteCleanupDatabaseKey)
        }
        reconcile(changes, base: base, publish: canSendRecords, includes: own)
        if canSendRecords && outgoingRemoteTabs.isEmpty && remoteDeletionCandidates.isEmpty && !base.contains(where: own) && !mirror.pendingSaves.contains(where: own) {
            defaults.removeObject(forKey: Self.remoteCleanupKey)
            defaults.removeObject(forKey: Self.remoteCleanupDatabaseKey)
        }
    }

    private func updateRemoteFolders() {
        sidebar.remoteTabGroups = isEnabled && showRemoteTabs
            ? RemoteTabsRecords.groups(from: bases, excluding: remoteDeviceID, at: now()) : []
    }

    private func startRemoteHeartbeat() {
        remoteHeartbeatTask?.cancel()
        remoteHeartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self, engine != nil else { return }
                refreshRemoteTabsLiveness()
            }
        }
    }

    func refreshRemoteTabsLiveness() {
        updateRemoteFolders()
        guard showRemoteTabs, isEnabled, let outgoingRemoteTabs,
              let oldest = outgoingRemoteTabs.map(\.modifiedAt).min(),
              now().timeIntervalSince(oldest) >= RemoteTabsRecords.heartbeatInterval else { return }
        self.outgoingRemoteTabs = RemoteTabsRecords.records(from: publishedOpenTabs, deviceID: remoteDeviceID,
                                                           deviceName: remoteDeviceName(), at: now())
        compareRemoteTabs()
        persist()
        if let engine { flushHeldChanges(on: engine) }
    }

    private func cleanUpRemoteTabs(in target: SyncDatabase) async {
        guard !isEnabled, defaults.bool(forKey: Self.remoteCleanupKey) else { return }
        guard defaults.string(forKey: Self.remoteCleanupDatabaseKey) == target.digest else {
            defaults.removeObject(forKey: Self.remoteCleanupKey)
            defaults.removeObject(forKey: Self.remoteCleanupDatabaseKey)
            return
        }
        // A full fetch on each retry drops deletions the server already processed.
        let generation = checkNumber
        await remoteCleanup?.stop()
        guard !isEnabled, generation == checkNumber,
              defaults.bool(forKey: Self.remoteCleanupKey),
              defaults.string(forKey: Self.remoteCleanupDatabaseKey) == target.digest else { return }
        let cleanup = RemoteTabsCleanup(database: target, deviceID: remoteDeviceID, factory: factory) { [weak self] in
            self?.defaults.removeObject(forKey: Self.remoteCleanupKey)
            self?.defaults.removeObject(forKey: Self.remoteCleanupDatabaseKey)
        }
        remoteCleanup = cleanup
        await cleanup.run()
    }

    func settingsChanged() {
        let keys = settings.changedKeys()
        guard engine != nil, !keys.isEmpty, !applying else { return }
        compareSettings()
        if canSendRecords { persist() }
    }

    /// Builds sidebar changes against the mirror while excluding records this build holds out.
    private func compareSidebar(_ state: SidebarSyncState, publish: Bool? = nil) throws {
        let date = now()
        let records = try SidebarRecords.records(from: state, foundAt: date)
        let base = bases
        // What this build cannot apply stays on the server as another build wrote it.
        let held = IncomingSidebarRecords.heldOut(server: graphContext(server: base, local: records), local: records)
        let scope = { (record: SyncRecord) in record.recordType.isSidebar && self.syncs(record.recordType) && !held.contains(record.recordName) && (state.canSyncSiteRules || record.recordType != .siteRule) }
        let changes = SyncDiff.changes(local: records.filter(scope), scope: scope, mirror: base, pending: mirror.pendingSaves, foundAt: date)
        reconcile(changes, base: base, publish: publish ?? canSendRecords, includes: { $0.recordType.isSidebar })
    }

    /// Builds changed setting records against the mirror and pending saves.
    private func compareSettings(publish: Bool? = nil) {
        guard isSettingsEnabled else { return }
        let base = bases
        let comparison = settings.comparison(mirror: base, pending: mirror.pendingSaves)
        let changes = SyncDiff.changes(local: comparison.records, scope: comparison.contains, mirror: base, pending: mirror.pendingSaves, foundAt: now())
        reconcile(changes, base: base, publish: publish ?? canSendRecords, includes: { $0.recordType == .setting })
    }

    /// Replaces pending changes for one record scope and updates the engine's change queue.
    private func reconcile(_ changes: SyncChanges, base: [SyncRecord], publish: Bool, includes: (SyncRecord) -> Bool) {
        guard let engine else { return }
        let old = mirror.pendingSaves.filter(includes)
        let owned = Set((old + base.filter(includes) + changes.saves).map(\.recordName)).union(changes.deletions)
        mirror.pendingSaves.removeAll(where: includes)
        mirror.pendingSaves.append(contentsOf: changes.saves)
        guard publish else { return }
        refusedDeletes.subtract(owned.subtracting(changes.deletions))
        let wanted = changes.saves.filter { refusedSaves[$0.recordName] != $0 }.map { SyncPendingChange.saveRecord($0.recordName) }
            + changes.deletions.filter { !refusedDeletes.contains($0) }.map(SyncPendingChange.deleteRecord)
        let current = engine.pendingChanges.filter {
            switch $0 {
            case .saveRecord(let key), .deleteRecord(let key): return owned.contains(key)
            case .saveZone, .deleteZone: return false
            }
        }
        let wantedSet = Set(wanted), existing = Set(current)
        let remove = current.filter { !wantedSet.contains($0) }, add = wanted.filter { !existing.contains($0) }
        if !remove.isEmpty { engine.remove(remove) }
        if !add.isEmpty { engine.add(add) }
    }

    /// Handles fetch, save, zone, and account events from the active sync engine.
    private func handle(_ event: SyncEvent) {
        guard engine != nil else { return }
        if isDeletingCloudData {
            switch event {
            case .accountChange, .zoneDeleted, .sentZoneChanges: break
            default: return
            }
        }
        switch event {
        case .fetchStarted: fetching = true
        case .stateUpdate(let state):
            pendingState = state
            if canSendRecords { persist() }
        case .fetchedChanges(let page):
            fetching = true
            buffer(page)
        case .fetchEnded(let error):
            // The zone fetch itself can report a missing zone, before any record save has run.
            if error == .zoneNotFound {
                if mirror.records.isEmpty {
                    finishFetch()
                } else { disableAfterLoss(.zoneDeleted) }
                return
            }
            if let error {
                lastError = localized("The sync fetch did not finish (\(error.rawValue)).")
                return
            }
            if missingZone { disableAfterLoss(.zoneDeleted); return }
            finishFetch()
        case .sentChanges(let sent): didSend(sent)
        case .sentZoneChanges(let sent):
            if isDeletingCloudData {
                if sent.deletedZone || sent.failedDelete == .zoneNotFound {
                    disableAfterLoss(.zoneDeleted)
                } else if let refusal = sent.failedDelete {
                    let message = localized("Arch could not delete its iCloud data (\(refusal.rawValue)).")
                    lastError = message
                    if let engine {
                        // A retry can finish after the original send operation already returned.
                        spawn { [weak self] in
                            guard let self, self.engine === engine, isDeletingCloudData else { return }
                            await resumeAfterDeleteFailure(on: engine, message: message)
                        }
                    }
                }
                return
            }
            if sent.savedZone {
                awaitingZoneSave = false
                if let engine { flushHeldChanges(on: engine) }
            }
            if sent.failedSave != nil { awaitingZoneSave = true }
            if let code = sent.failedSave ?? sent.failedDelete { lastError = localized("The sync zone change failed (\(code.rawValue)).") }
        case .accountChange(let account):
            if account == .signIn {
                if isEnabled && !isDeletingCloudData && fetchTask == nil {
                    let active = engine
                    spawn { [weak self] in
                        guard let self, self.engine === active else { return }
                        await refresh()
                    }
                }
            } else {
                disableAfterLoss(.accountChanged)
                let generation = checkNumber
                spawn { [weak self] in
                    guard let self, checkNumber == generation else { return }
                    await refresh()
                }
            }
        case .zoneDeleted(let id, let reason):
            guard id == SyncCloudKitRecords.zoneID else { return }
            if reason == .encryptedDataReset {
                fetched.removeAll(); deleted.removeAll(); deletedNames.removeAll()
                mirror.records.removeAll()
                refusedDeletes.removeAll()
                mirror.deferredDeletions.removeAll()
                unknown.removeAll(); missingZone = false; first = true
            } else { disableAfterLoss(.zoneDeleted) }
        }
    }

    /// Accumulates fetched records and tombstones until the fetch ends.
    private func buffer(_ page: SyncFetchedChanges) {
        for row in page.records where SyncCloudKitRecords.isInZone(row.recordID) {
            let key = row.recordID.recordName
            fetched[key] = row
            deleted[key] = nil
            deletedNames.remove(key)
        }
        for removal in page.deletions where SyncCloudKitRecords.isInZone(removal.recordID) {
            let key = removal.recordID.recordName
            fetched[key] = nil
            deletedNames.insert(key)
            deleted[key] = SyncRecordType(rawValue: removal.recordType)
        }
    }

    private func updateEnabled(_ value: Bool) {
        guard isEnabled != value else { return }
        isEnabled = value
        sidebar.isSidebarSyncEnabled = value && isSidebarEnabled
        defaults.set(value, forKey: Self.enabledKey)
        onEnabledChange?(value)
    }

    private func recordOffReason(_ reason: SyncOffReason?) {
        offReason = reason
        defaults.set(reason?.rawValue, forKey: Self.offReasonKey)
    }

    /// Turns sync off and discards prior state after account or zone loss.
    private func disableAfterLoss(_ reason: SyncOffReason) {
        recordOffReason(reason)
        defaults.removeObject(forKey: Self.deletionRequestedKey)
        defaults.removeObject(forKey: Self.remoteCleanupKey)
        defaults.removeObject(forKey: Self.remoteCleanupDatabaseKey)
        let cleanup = remoteCleanup
        remoteCleanup = nil
        spawn { await cleanup?.stop() }
        lastError = nil
        lastSync = nil
        isCheckingAvailability = false
        updateEnabled(false)
        checkNumber += 1
        let old = detach()
        defaults.set(true, forKey: Self.discardStateKey)
        do { try discardPreviousStateIfNeeded() }
        catch { lastError = localized("The previous sync state could not be removed.") }
        spawn { await old?.stop() }
    }

    private func discardPreviousStateIfNeeded() throws {
        guard defaults.bool(forKey: Self.discardStateKey) else { return }
        SyncMirror.writeQueue.sync {}
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        defaults.removeObject(forKey: Self.discardStateKey)
    }

    /// Applies a complete fetch, saves the sidebar and mirror, then releases pending changes.
    private func finishFetch() {
        guard let engine else { return }
        // Set before the settings check below, so that a change notification this write delivers at once counts as one that came before the fetch ended.
        holdGuard()
        defer { releaseGuard() }
        applying = true
        plugins?.setPluginSyncActive(false)
        do {
            let date = now()
            let base = bases
            // A defaults notification can still be waiting on the main queue.
            if !settings.changedKeys().isEmpty { compareSettings(publish: false) }
            let local = try SidebarRecords.records(from: sidebar.sidebarSyncState, foundAt: date)
            // Replay paused records and arrivals that were waiting for their destinations.
            // The current fetch still takes precedence over the saved copy.
            for name in mirror.unapplied where fetched[name] == nil && !deletedNames.contains(name) {
                guard let record = mirror.records[name], let type = SyncRecordType(rawValue: record.recordType), syncs(type) else { continue }
                fetched[name] = record
                reapplying.insert(name)
            }
            for name in fetched.keys { mirror.deferredDeletions[name] = nil }
            for (name, type) in deleted where type != .plugin && type != .remoteTabs && !syncs(type) {
                mirror.deferredDeletions[name] = type
            }
            let server = fetched.values.compactMap(SyncCloudKitRecords.syncRecord(from:)).filter { syncs($0.recordType) }
            let localPlugins = try pluginRecords(at: date)
            if first {
                let comparison = settings.comparison(mirror: base, pending: mirror.pendingSaves)
                try applyFirst(local: local + (isSettingsEnabled ? comparison.records : []), server: server, date: date)
            } else {
                try applyFetched(local: local, server: server, base: base, date: date)
            }
            try applyPlugins(local: localPlugins, server: server, base: base, date: date)
            try sidebar.saveNow().get()
            durableSidebar = sidebar.sidebarSyncState
            // The synchronous write supersedes every queued callback from earlier session writes.
            observeSidebarSaves()
            for key in unknown where fetched[key] == nil && !deletedNames.contains(key) { mirror.records[key] = nil }
            unknown.removeAll()
            refusedDeletes.subtract(deletedNames)
            for key in deletedNames {
                remoteDeletionCandidates.remove(key)
                mirror.records[key] = nil
                mirror.pendingSaves.removeAll { $0.recordName == key }
                engine.remove([.saveRecord(key), .deleteRecord(key)])
            }
            for (key, row) in fetched { mirror.records[key] = row }
            let savedLocal = try SidebarRecords.records(from: sidebar.sidebarSyncState, foundAt: date)
            let updatedBase = bases
            let heldOwners = IncomingSidebarRecords.heldOut(server: updatedBase, local: [])
            mirror.unapplied = IncomingSidebarRecords.heldOut(server: graphContext(server: updatedBase, local: savedLocal), local: savedLocal)
                .union(mirror.records.compactMap { entry in
                    let unsupported = SyncCloudKitRecords.syncRecord(from: entry.value) == nil
                    let paused = SyncRecordType(rawValue: entry.value.recordType).map { !syncs($0) } ?? false
                    return unsupported || paused ? entry.key : nil
                })
                .union(updatedBase.filter { $0.recordType == .plugin && shouldHoldPlugin($0, heldOwners: heldOwners) }.map(\.recordName))
            mirror.deferredDeletions = mirror.deferredDeletions.filter { !syncs($0.value) }
            reapplying.removeAll()
            if mirror.records.isEmpty {
                awaitingZoneSave = true
                engine.add([.saveZone])
            } else if !fetched.isEmpty, awaitingZoneSave {
                // A fetched record proves another device already created the zone.
                awaitingZoneSave = false
                engine.remove([.saveZone])
            }
            try compareSidebar(sidebar.sidebarSyncState, publish: true)
            compareSettings(publish: true)
            try comparePlugins(publish: true)
            try writeMirror()
            sidebar.finishSidebarSyncRecovery()
            fetched.removeAll()
            deleted.removeAll()
            deletedNames.removeAll()
            first = false
            fetching = false
            applying = false
            lastError = nil
            lastSync = date
            plugins?.setPluginSyncActive(isPluginsEnabled)
            updateRemoteFolders()
            if showRemoteTabs {
                let state = sidebar.openTabsSyncState
                scheduleRemoteTabs(state)
                if publishedOpenTabs == state {
                    compareRemoteTabs()
                    persist()
                }
            } else {
                outgoingRemoteTabs = []
                compareRemoteTabs()
                persist()
            }
            flushHeldChanges(on: engine)
        } catch {
            applying = false
            fetching = true
            lastError = localized("The incoming sidebar could not be applied and saved.")
        }
    }

    /// Merges first-sync identities and applies the resulting sidebar and settings.
    private func applyFirst(local: [SyncRecord], server: [SyncRecord], date: Date) throws {
        let deletions = applicableDeletions
        let held = IncomingSidebarRecords.heldOut(server: server, local: local, deleted: deletions)
        let plan = try FirstSyncMerge.plan(local: local.filter { $0.recordType != .plugin && !held.contains($0.recordName) }, server: server.filter { $0.recordType != .plugin && !held.contains($0.recordName) },
                                           samePage: { $0.isSamePage(as: $1) })
        var replacements = SidebarSyncReplacements()
        for match in plan.replacements {
            guard let old = UUID(uuidString: match.localName), let new = UUID(uuidString: match.serverName) else { continue }
            switch match.type {
            case .space: replacements.spaces[old] = new
            case .folder: replacements.folders[old] = new
            case .tab: replacements.tabs[old] = new
            case .favorite: replacements.favorites[old] = new
            case .siteRule: replacements.siteRules[old] = new
            case .persona, .setting, .plugin, .remoteTabs: break
            }
        }
        var rows = plan.recordsToApply
        for upload in plan.recordsToUpload { rows[upload.recordName] = upload }
        let incoming = try IncomingSidebarRecords.plan(records: Array(rows.values), deleted: deletions, foundAt: date, defaultEngine: sidebar.defaultEngine)
        sidebar.applyFirstSidebarSync(selectedSidebar(incoming.sidebar), replacements: replacements)
        for item in plan.recordsToApply.values where item.recordType == .setting && isSettingsEnabled { settings.apply(item) }
        if !deletions.isEmpty || !incoming.recordsToDelete.isEmpty {
            sidebar.applySidebarSync(selectedSidebar(incoming.sidebar), deletions: selectedDeletions(incoming.deletions))
        }
    }

    /// Three-way merges fetched sidebar records and settings with local edits.
    private func applyFetched(local: [SyncRecord], server: [SyncRecord], base: [SyncRecord], date: Date) throws {
        // Only a changed local field takes an edit time from this Mac. Preserve the server's
        // times and order keys for unedited values before a three-way merge.
        let held = IncomingSidebarRecords.heldOut(server: graphContext(server: base, local: local), local: local)
        let scope = { (record: SyncRecord) in record.recordType.isSidebar && self.syncs(record.recordType) && !held.contains(record.recordName) }
        let differences = SyncDiff.changes(local: local.filter(scope), scope: scope, mirror: base, pending: mirror.pendingSaves, foundAt: date)
        // A name listed twice counts by its first copy, as in the comparison itself.
        let changed = Dictionary(differences.saves.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        let baseByName = Dictionary(base.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        let serverByName = Dictionary(server.map { ($0.recordName, $0) }, uniquingKeysWith: { first, _ in first })
        let current = local.map { row in
            guard syncs(row.recordType), !held.contains(row.recordName) else { return row }
            if reapplying.contains(row.recordName), let remote = serverByName[row.recordName] { return remote }
            return changed[row.recordName] ?? baseByName[row.recordName] ?? row
        }
        // A record already deleted on this Mac must stay absent while its pending delete
        // is being sent. An edit of that same surviving server ID cannot restore it.
        let localDeletions = Set(differences.deletions).subtracting(reapplying)
        let incoming = try IncomingSidebarRecords.plan(local: current, fetched: server.filter { !localDeletions.contains($0.recordName) },
                                                     mirror: base.filter { syncs($0.recordType) }, deleted: applicableDeletions, foundAt: date, defaultEngine: sidebar.defaultEngine)
        sidebar.applySidebarSync(selectedSidebar(incoming.sidebar), deletions: selectedDeletions(incoming.deletions))
        for item in server where item.recordType == .setting && isSettingsEnabled {
            let pending = reapplying.contains(item.recordName) ? nil : mirror.pendingSaves.first { $0.recordName == item.recordName }
            let value = pending.map { SyncMerge.merge(local: $0, server: item, base: baseByName[item.recordName].map(SyncMerge.Base.mirror) ?? .firstWrite).record } ?? item
            settings.apply(value)
        }
        // Persist these times in the next comparisons; the mirror still takes the server's copy.
        let repairs = incoming.repairs.filter { syncs($0.recordType) }
        let merged = Set(repairs.map(\.recordName))
        mirror.pendingSaves.removeAll { merged.contains($0.recordName) }
        mirror.pendingSaves.append(contentsOf: repairs)
    }

    /// Updates the mirror for sent changes and schedules conflict or missing-zone recovery.
    private func didSend(_ sent: SyncSentChanges) {
        guard let engine else { return }
        for row in sent.savedRecords where SyncCloudKitRecords.isInZone(row.recordID) {
            mirror.records[row.recordID.recordName] = row
            if let type = SyncRecordType(rawValue: row.recordType), !syncs(type) { mirror.unapplied.insert(row.recordID.recordName) }
        }
        refusedDeletes.subtract(sent.deletedRecordNames)
        for key in sent.deletedRecordNames {
            mirror.records[key] = nil
            remoteDeletionCandidates.remove(key)
        }
        var conflicts: [CKRecord] = []
        for refused in sent.failedSaves {
            switch refused.failure {
            case .serverRecordChanged(let server):
                if SyncCloudKitRecords.isInZone(server.recordID), server.recordID.recordName == refused.recordName { conflicts.append(server) }
            case .unknownItem: unknown.insert(refused.recordName)
            case .zoneNotFound:
                if mirror.records.isEmpty {
                    awaitingZoneSave = true
                    engine.add([.saveZone, .saveRecord(refused.recordName)])
                } else { missingZone = true }
            case .other(let code):
                refusedSaves[refused.recordName] = mirror.pendingSaves.first { $0.recordName == refused.recordName }
                lastError = localized("A sync save failed (\(code.rawValue)).")
            }
        }
        for (name, code) in sent.failedDeletes {
            if code == .zoneNotFound {
                if mirror.records.isEmpty {
                    awaitingZoneSave = true
                    engine.add([.saveZone, .deleteRecord(name)])
                } else { missingZone = true }
            } else {
                refusedDeletes.insert(name)
                lastError = localized("A sync deletion failed (\(code.rawValue)).")
            }
        }
        if !unknown.isEmpty || missingZone {
            fetching = true
            needsRecoveryFetch = true
            spawn { [weak self] in
                guard let self, self.engine === engine, needsRecoveryFetch else { return }
                await requestFetch()
            }
        }
        if !conflicts.isEmpty {
            buffer(SyncFetchedChanges(records: conflicts))
            if !fetching { finishFetch() }
        } else if canSendRecords {
            do {
                if let durableSidebar { try compareSidebar(durableSidebar) }
                compareSettings()
                try comparePlugins()
                compareRemoteTabs()
                updateRemoteFolders()
                persist()
            }
            catch { lastError = localized("The pending sidebar changes could not be compared.") }
        }
    }

    /// `CKSyncEngine` asks for a batch when changes are added, and gets none while records are held; the comparisons add no change it already holds. So once a hold ends, the held changes go now.
    private func flushHeldChanges(on engine: any SyncEngineClient) {
        guard engine.pendingChanges.contains(where: { if case .saveRecord = $0 { true } else if case .deleteRecord = $0 { true } else { false } }) else { return }
        spawn { [weak self] in
            guard let self, self.engine === engine, canSendRecords, !awaitingZoneSave else { return }
            try? await guarded { try await engine.sendChanges() }
        }
    }

    /// Saves the mirror at a state update. The records are archived here, and the file is encoded and written on `SyncMirror.writeQueue`, in order with the other writes, so the main thread does not wait on the disk; a write that fails says so in `lastError`.
    private func persist() {
        guard canSendRecords else { return }
        do { try writeMirror(waits: false) }
        catch { lastError = localized("The sync state could not be saved.") }
    }

    /// Writes the mirror with the latest pending engine state. With `waits`, as before the session's recovery marker ends, the file is on disk when it returns, after every write queued before it.
    private func writeMirror(waits: Bool = true) throws {
        guard let database else { return }
        var checkpoint = mirror
        if let pendingState { checkpoint.engineState = pendingState }
        let prepared = try checkpoint.prepared(database: database)
        let url = url
        if waits {
            try SyncMirror.writeQueue.sync { try prepared.write(to: url) }
        } else {
            SyncMirror.writeQueue.async { [weak self] in
                guard (try? prepared.write(to: url)) == nil else { return }
                DispatchQueue.main.async { self?.lastError = localized("The sync state could not be saved.") }
            }
        }
        mirror = checkpoint
        pendingState = nil
    }

    /// Each engine's weak delegate expires when the controller leaves its database, even while
    /// CloudKit is completing a stop or delivering a previously queued callback.
    @MainActor private final class Delegate: SyncEngineDelegate {
        weak var owner: SyncController?
        init(_ owner: SyncController) { self.owner = owner }
        var canSendRecords: Bool {
            owner?.delegate === self && owner?.canSendRecords == true && owner?.awaitingZoneSave == false
        }
        func record(toSave name: String) -> CKRecord? {
            guard canSendRecords else { return nil }
            return owner?.record(toSave: name)
        }
        // Not gated on `canSendRecords`: each call before a batch has its call after, even once the engine stops.
        func willBuildBatch() { owner?.holdGuard() }
        func didBuildBatch() { owner?.releaseGuard() }
        func handle(_ event: SyncEvent) {
            guard owner?.delegate === self else { return }
            owner?.handle(event)
        }
    }
}
