// A plugin's storage in one Persona, kept in `storage.json` in the plugin's folder: a JSON object of the plugin's keys and values, and of its setting values under keys with a reserved prefix. The file is read when the storage is created and written atomically once changes settle, or while they keep coming, and at quit. Each instance of the plugin reaches it through a view of its own that stops writing when the instance stops.
import AppKit

/// A plugin's `storage.json` in one Persona, which holds its keys and settings without a size cap, so that a plugin's automated work never stops for room.
@MainActor
final class PluginStorageFile: PluginStorage {
    /// The start of the keys under which the plugin's setting values live, which the plugin's own keys cannot use.
    static let settingKeyPrefix = "arch.setting:"

    private static let encoder = JSONEncoder()

    private let fileURL: URL
    private var entries: [String: PluginValue] = [:]
    /// How long a change waits for more before the file is written, and the longest a change waits while more keep coming, so that a stream of changes still reaches the file before a crash could lose it. The tests give their own.
    private let saveDelay: TimeInterval
    private let longestSaveDelay: TimeInterval
    private var pendingSave: DispatchWorkItem?
    /// When the first change that has not reached the file was made.
    private var firstUnsavedChange: DispatchTime?
    /// Whether changes stay in memory and never reach the file, as for a private window's copy of the plugin, which starts from what the file holds.
    private let keepsChangesInMemory: Bool

    init(fileURL: URL, saveDelay: TimeInterval = 0.5, longestSaveDelay: TimeInterval = 5, keepsChangesInMemory: Bool = false) {
        self.fileURL = fileURL
        self.saveDelay = saveDelay
        self.longestSaveDelay = longestSaveDelay
        self.keepsChangesInMemory = keepsChangesInMemory
        entries = PluginFile.read([String: PluginValue].self, at: fileURL) ?? [:]
        // A change made just before quitting still reaches the file. NotificationCenter drops the observer when the storage goes.
        guard !keepsChangesInMemory else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(applicationWillTerminate), name: NSApplication.willTerminateNotification, object: nil)
    }

    @objc private func applicationWillTerminate() {
        saveChanges()
    }

    func value(forKey key: String) -> PluginValue? {
        Self.isReserved(key) ? nil : entries[key]
    }

    func setValue(_ value: PluginValue?, forKey key: String) throws {
        guard !Self.isReserved(key) else { throw PluginError.reservedKey(key) }
        try store(value, forKey: key)
    }

    func allKeys() -> [String] {
        entries.keys.filter { !Self.isReserved($0) }.sorted()
    }

    /// The value of the setting `key`, which Settings stored.
    func settingValue(forKey key: String) -> PluginValue? {
        entries[Self.settingKeyPrefix + key]
    }

    /// nil removes the value, so the setting reads as its default. Throws like `setValue(_:forKey:)`.
    func setSettingValue(_ value: PluginValue?, forKey key: String) throws {
        try store(value, forKey: Self.settingKeyPrefix + key)
    }

    /// If a settings write fails, the stored value is restored so a later sync cannot publish an unsaved edit.
    func setSettingValueAndSave(_ value: PluginValue?, forKey key: String) throws {
        let storedKey = Self.settingKeyPrefix + key
        let previous = entries[storedKey]
        do {
            try setSettingValue(value, forKey: key)
            try saveChangesForSync()
        } catch {
            entries[storedKey] = previous
            throw error
        }
    }

    /// Writes the changes that have not reached the file yet, if any.
    func saveChanges() {
        try? saveChangesForSync()
    }

    /// Reports write failures so sync does not acknowledge unsaved settings.
    func saveChangesForSync() throws {
        guard let pendingSave else { return }
        let data = try Self.encoder.encode(entries)
        try PluginFile.write(data, to: fileURL)
        pendingSave.cancel()
        self.pendingSave = nil
        firstUnsavedChange = nil
    }

    /// Drops the changes that have not reached the file, when the user removes the plugin or deletes its Persona, so that none writes the file again.
    func discardChanges() {
        pendingSave?.cancel()
        pendingSave = nil
        firstUnsavedChange = nil
    }

    /// A value that JSON cannot hold throws before the storage changes.
    private func store(_ value: PluginValue?, forKey key: String) throws {
        if let value { try Self.checkEncodable(value) }
        entries[key] = value
        scheduleSave()
    }

    /// Combines rapid changes into one file write, like the app's other stores: `saveDelay` after the last change, but no later than `longestSaveDelay` after the first one that has not reached the file.
    private func scheduleSave() {
        guard !keepsChangesInMemory else { return }
        pendingSave?.cancel()
        let now = DispatchTime.now()
        let first = firstUnsavedChange ?? now
        firstUnsavedChange = first
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveChanges() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: min(now + saveDelay, first + longestSaveDelay), execute: work)
    }

    private static func isReserved(_ key: String) -> Bool {
        key.hasPrefix(settingKeyPrefix)
    }

    /// Encodes the value inside an array, one level down as in the file's object, so that it throws for a value nested too deep for the file.
    private static func checkEncodable(_ value: PluginValue) throws {
        _ = try encoder.encode([value])
    }
}

/// One plugin instance's view of its plugin's storage, which the plugin's instances share. Once the instance stops, it only reads, and writes throw `PluginError.stopped`.
@MainActor
final class ScopedPluginStorage: PluginStorage {
    let file: PluginStorageFile
    private var hasEnded = false

    init(file: PluginStorageFile) {
        self.file = file
    }

    /// Called when the instance stops.
    func end() {
        hasEnded = true
    }

    func value(forKey key: String) -> PluginValue? {
        file.value(forKey: key)
    }

    func setValue(_ value: PluginValue?, forKey key: String) throws {
        guard !hasEnded else { throw PluginError.stopped }
        try file.setValue(value, forKey: key)
    }

    func allKeys() -> [String] {
        file.allKeys()
    }
}
