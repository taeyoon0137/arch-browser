// The settings host's AI provider side (docs/agents.md, Tools ▸ Settings): the sheets' checks, and no key left in the Keychain by a provider that stops being an HTTP provider; and Delete iCloud Data's result saying what happened.
import ARCHEngine
import Browsing
import Foundation
import Sync
import Testing
@testable import AI
@testable import Preferences

/// Keys in memory, so the tests never touch the Keychain.
private final class MemoryKeys: AIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [AIProviderID: String] = [:]
    var keys: [AIProviderID: String] { lock.withLock { stored } }
    func key(for provider: AIProviderID) async throws -> String? { lock.withLock { stored[provider] } }
    func setKey(_ key: String, for provider: AIProviderID, label: String) async throws { lock.withLock { stored[provider] = key } }
    func removeKey(for provider: AIProviderID) async throws { _ = lock.withLock { stored.removeValue(forKey: provider) } }
}

@MainActor
@Suite struct SettingsAgentHostAITests {
    private func http(_ name: String = "Local", models: [AIModelConfiguration] = [AIModelConfiguration(name: "small")], limits: AIProviderLimits = .http, headers: [String: String] = [:]) -> AIProviderConfiguration {
        AIProviderConfiguration(name: name, kind: .http(AIHTTPConfiguration(format: .chatCompletions, baseURL: URL(string: "https://example.com/v1")!, headers: headers)), models: models, limits: limits)
    }

    @Test func checksAsTheSheetsDo() throws {
        #expect(throws: (any Error).self) { try SettingsAgentHost.checked(http(limits: AIProviderLimits(concurrentRequests: 17))).get() }
        #expect(throws: (any Error).self) { try SettingsAgentHost.checked(http(limits: AIProviderLimits(concurrentRequests: 0))).get() }
        #expect(throws: (any Error).self) { try SettingsAgentHost.checked(http(models: [AIModelConfiguration(name: "  ")])).get() }
        #expect(throws: (any Error).self) { try SettingsAgentHost.checked(http(models: [AIModelConfiguration(name: "a"), AIModelConfiguration(name: " a ")])).get() }
        let priced = AIModelConfiguration(name: " big ", price: AIPrice(currency: "usd", inputPerMillion: 1, outputPerMillion: 2))
        let checked = try SettingsAgentHost.checked(http(" Local ", models: [priced], limits: AIProviderLimits(concurrentRequests: 16), headers: [" X-Team ": "a", "  ": "b"])).get()
        #expect(checked.name == "Local" && checked.models.map(\.name) == ["big"] && checked.models[0].price?.currency == "USD")
        guard case .http(let config) = checked.kind else { Issue.record("not http"); return }
        #expect(config.headers == ["X-Team": "a"])
    }

    @Test func aProviderThatStopsBeingHTTPLeavesNoKey() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let keys = MemoryKeys()
        let service = AIService(settings: AISettingsStore(fileURL: folder.appendingPathComponent("ai.json"), keys: keys),
                                usage: AIUsageStore(fileURL: folder.appendingPathComponent("ai-usage.json")), keys: keys,
                                makeProvider: { _, _ in fatalError("No requests in this test.") })
        let host = SettingsAgentHost(ai: service)
        let provider = http()
        #expect(try await host.saveAIProvider(provider, key: "sk-test").get().contains("saved its key"))
        #expect(keys.keys[provider.id] == "sk-test")
        let saved = try #require(service.settings.providers.first { $0.id == provider.id })
        var tool = saved
        tool.kind = .commandLine(AICommandLineConfiguration(executable: URL(fileURLWithPath: "/bin/sh")))
        tool.models = [AIModelConfiguration(name: "")]
        _ = try await host.saveAIProvider(tool, key: nil).get()
        #expect(keys.keys[provider.id] == nil)
    }

    private final class Sidebar: SyncedSidebar {
        let needsFullSidebarSync = false
        let defaultEngine = EngineKind.webKit
        func finishSidebarSyncRecovery() {}
        var onSidebarSyncSave: ((SidebarSyncState) -> Void)?
        var sidebarSyncState: SidebarSyncState { .init(personas: [], spaces: [], folders: [], favorites: [], pinnedTabs: []) }
        func applyFirstSidebarSync(_ state: SidebarSyncState, replacements: SidebarSyncReplacements) {}
        func applySidebarSync(_ state: SidebarSyncState, deletions: SidebarSyncDeletions) {}
        func saveNow() -> Result<Void, Error> { .success(()) }
    }

    /// With sync off, Delete iCloud Data does nothing, and its result says so rather than that it deleted.
    @Test func deletingICloudDataWithSyncOffSaysNothingWasDeleted() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let controller = SyncController(sidebar: Sidebar(), directory: FileManager.default.temporaryDirectory.appendingPathComponent(name), defaults: defaults)
        try #require(!controller.isEnabled)
        let earlier = PreferencesWindowController.syncController
        PreferencesWindowController.syncController = controller
        defer { PreferencesWindowController.syncController = earlier }
        let text = try await SettingsAgentHost().runSettingsAction("deleteICloudData", argument: nil).get()
        #expect(text.contains("Sync is off") && !text.contains("Deleted"))
    }

    /// Delete iCloud Data says what happened in each state: iCloud unavailable while sync is on (no engine), already deleting, still waiting, failed with sync going on, or done.
    @Test func iCloudDeletionResultsFollowTheControllersState() throws {
        let database = SyncDatabase(containerIdentifier: "fixture.test", environment: "Development")
        let unavailable = SyncSectionState(availability: .unavailable(.noAccount), checked: true, checking: false, enabled: true, deleting: false, offReason: nil)
        let text = try #require(try SettingsAgentHost.iCloudDeletionBefore(unavailable, deleting: false, checking: false, enabled: true)?.get())
        #expect(text.contains("deleted nothing") && !text.contains("Deleted"))
        let deleting = SyncSectionState(availability: .available(database), checked: true, checking: false, enabled: true, deleting: true, offReason: nil)
        #expect(try SettingsAgentHost.iCloudDeletionBefore(deleting, deleting: true, checking: false, enabled: true)?.get().contains("already under way") == true)
        let ready = SyncSectionState(availability: .available(database), checked: true, checking: false, enabled: true, deleting: false, offReason: nil)
        #expect(SettingsAgentHost.iCloudDeletionBefore(ready, deleting: false, checking: false, enabled: true) == nil)
        // The account is available but being checked: the answer says so, not that iCloud is unavailable.
        let checking = SyncSectionState(availability: .available(database), checked: true, checking: true, enabled: true, deleting: false, offReason: nil)
        let checked = try #require(try SettingsAgentHost.iCloudDeletionBefore(checking, deleting: false, checking: true, enabled: true)?.get())
        #expect(checked.contains("checking") && checked.contains("deleted nothing") && !checked.contains("not available"))
        #expect(try SettingsAgentHost.iCloudDeletionAfter(deleting: true, enabled: true, lastError: "waiting", offReason: nil).get().contains("waiting"))
        // Sync resumed after the deletion failed: a failure, never "Deleted".
        #expect(throws: (any Error).self) { try SettingsAgentHost.iCloudDeletionAfter(deleting: false, enabled: true, lastError: "Arch could not delete its iCloud data.", offReason: nil).get() }
        #expect(try SettingsAgentHost.iCloudDeletionAfter(deleting: false, enabled: false, lastError: nil, offReason: .zoneDeleted).get().hasPrefix("Deleted"))
        // The deletion failed and the account changed meanwhile, so sync turned off with no error left: a failure that gives the reason, never "Deleted".
        let changed = SettingsAgentHost.iCloudDeletionAfter(deleting: false, enabled: false, lastError: nil, offReason: .accountChanged)
        guard case .failure(let refusal) = changed else { Issue.record("An account change reported \(changed)"); return }
        #expect(refusal.reason.contains("could not delete") && refusal.reason.contains(SyncOffReason.accountChanged.message))
        #expect(throws: (any Error).self) { try SettingsAgentHost.iCloudDeletionAfter(deleting: false, enabled: false, lastError: nil, offReason: nil).get() }
    }
}
