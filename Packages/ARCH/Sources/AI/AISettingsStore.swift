// The AI settings in `ai.json`: providers, routes (the model tiers' among them), site exclusions, and limits. The file holds no secrets; keys go to the Keychain. Personas share one file.
import Foundation

/// Loads AI settings and saves provider, route, exclusion, and limit changes. A save writes only the fields this build knows, so a file from a newer build first leaves a copy, `ai-v<version>.json`, that keeps that build's fields.
@MainActor
public final class AISettingsStore: ObservableObject {
    @Published public var providers: [AIProviderConfiguration] { didSet { scheduleSave() } }
    /// Keyed by the feature ID's raw value. A feature without an entry uses `AIRoute.standard(for:)`.
    @Published public var routes: [String: AIRoute] { didSet { scheduleSave() } }
    @Published public var excludedSites: [AISitePattern] { didSet { scheduleSave() } }
    /// The exclusions the Allow AI on This Site switch removed, by the site it allowed, so switching that site off again puts them back. Kept for the session only.
    var exclusionsRemovedBySwitch: [String: [AISitePattern]] = [:]
    @Published public var limits: AILimits { didSet { scheduleSave() } }
    /// A live CLI capability, never saved with the provider or reused for a different configuration.
    @Published var goalProviders: [AIProviderID: AIProviderKind] = [:]

    public func supportsGoal(_ model: AIModelRef?) -> Bool {
        guard let id = model?.provider, let kind = goalProviders[id] else { return false }
        return providers.contains { $0.id == id && $0.kind == kind }
    }

    /// Discovery follows provider changes without restarting when discovered models are added.
    public var agentModelSources: [AIProviderConfiguration] {
        providers.filter { $0.commandLineAgent != nil }.map { provider in
            var source = provider
            source.models = []
            return source
        }
    }
    /// Whether `ai.json` failed to decode at launch and was renamed `ai.json.unreadable`, so Settings ▸ AI can say so.
    @Published public private(set) var replacedUnreadableFile = false

    /// The contents of `ai.json`.
    private struct File: Codable {
        /// 2 added the preset's model names to a command-line preset that still listed only the tool's default.
        static let currentVersion = 2

        var version = currentVersion
        var providers: [AIProviderConfiguration] = []
        var routes: [String: AIRoute] = [:]
        var excludedSites = AISitePattern.defaultExclusions
        var limits = AILimits()

        init() {}

        /// A route as a hand-written file may hold it. Without `isEnabled` it takes its feature's standard switch, so a hook stays off and a tier, whose switch is not read, needs none.
        private struct WrittenRoute: Decodable {
            var isEnabled: Bool?
            var models: [AIModelRef]?
        }

        /// A file missing a field takes that field's default, as do the providers, routes, and limits in it for their fields that have one.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
            providers = try container.decodeIfPresent([AIProviderConfiguration].self, forKey: .providers) ?? []
            let written = try container.decodeIfPresent([String: WrittenRoute].self, forKey: .routes) ?? [:]
            routes = written.reduce(into: [:]) { routes, entry in
                let isEnabled = entry.value.isEnabled ?? AIRoute.standard(for: AIFeatureID(rawValue: entry.key)).isEnabled
                routes[entry.key] = AIRoute(isEnabled: isEnabled, models: entry.value.models ?? [])
            }
            excludedSites = try container.decodeIfPresent([AISitePattern].self, forKey: .excludedSites) ?? AISitePattern.defaultExclusions
            limits = try container.decodeIfPresent(AILimits.self, forKey: .limits) ?? AILimits()
        }
    }

    /// The version a file was written with, read on its own so that a newer file is copied even when the rest does not decode.
    private struct SavedVersion: Decodable {
        var version: Int?
    }

    let fileURL: URL
    let keys: any AIKeyStore
    private var pendingSave: DispatchWorkItem?
    /// A newer build's file whose copy could not be written yet: each save tries the copy again first and leaves `ai.json` as it is until the copy exists.
    private var pendingCopy: (url: URL, data: Data)?
    /// The provider whose key a save changes now, before its settings follow.
    private var providerChangingKey: AIProviderID?
    /// The last save that changed a key, which the next one waits for, so that the settings saved last go with the key saved last.
    private var keyChange: Task<Void, any Error>?

    /// Loads settings from disk, setting an unreadable file aside before using defaults. A file from a newer build first leaves a copy, `ai-v<version>.json` beside it, whether or not the rest decodes; the copy replaces an older one of that name, and a copy that cannot be written is tried again before each save, which waits for it, as `session.json`'s does.
    init(fileURL: URL, keys: any AIKeyStore) {
        self.fileURL = fileURL
        self.keys = keys
        var file = File()
        var isUnreadable = false
        var copyToRetry: (url: URL, data: Data)?
        if let data = try? Data(contentsOf: fileURL) {
            if let version = try? JSONDecoder().decode(SavedVersion.self, from: data).version, version > File.currentVersion {
                let copy = fileURL.deletingLastPathComponent().appendingPathComponent("ai-v\(version).json")
                do { try data.write(to: copy, options: .atomic) } catch { copyToRetry = (copy, data) }
            }
            if let decoded = try? JSONDecoder().decode(File.self, from: data) {
                file = decoded
            } else {
                let unreadable = fileURL.appendingPathExtension("unreadable")
                try? FileManager.default.removeItem(at: unreadable)
                try? FileManager.default.moveItem(at: fileURL, to: unreadable)
                isUnreadable = true
                // The newer file stays whole beside it, so no save waits for its copy.
                copyToRetry = nil
            }
        }
        var topsUpPresets = false
        if file.version < 2 {
            for index in file.providers.indices {
                guard case .commandLine(let tool) = file.providers[index].kind, let agent = tool.agent, !agent.presetModelNames.isEmpty,
                      file.providers[index].models.map(\.name) == [""] else { continue }
                file.providers[index].models += agent.presetModelNames.map { AIModelConfiguration(name: $0) }
                topsUpPresets = true
            }
        }
        providers = file.providers
        routes = file.routes
        excludedSites = file.excludedSites
        limits = file.limits
        replacedUnreadableFile = isUnreadable
        pendingCopy = copyToRetry
        if topsUpPresets { scheduleSave() }
        // The AI module does not link AppKit, so it names the notification; a change made just before quitting still reaches the file.
        NotificationCenter.default.addObserver(forName: Notification.Name("NSApplicationWillTerminateNotification"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    /// The stored route, or the feature's standard one. The default route without models of its own uses the first model of the first provider the user connected.
    public func route(for feature: AIFeatureID) -> AIRoute {
        var route = routes[feature.rawValue] ?? AIRoute.standard(for: feature)
        if feature == .defaultRoute, route.models.isEmpty, let provider = providers.first(where: { !$0.models.isEmpty }) {
            route.models = [AIModelRef(provider: provider.id, model: provider.models[0].name)]
        }
        return route
    }

    /// The interface's sentence for the error, which every view that shows an AI request's failure uses. An error about one provider names it as the user named it, in place of "The provider", so that after a route has moved through several models the user can tell whose key or service to look at; a provider no longer listed stays "The provider". Another error, such as the Keychain's, keeps its own description.
    public func message(for error: any Error) -> String {
        // A failed read names the Keychain already (`AIService.storedKey(for:)`); a failed change has only the system's words.
        if error is AIKeychainError { return localized("The key could not be changed in the Keychain. \(error.localizedDescription)") }
        guard let error = error as? AIError else { return error.localizedDescription }
        func name(of id: AIProviderID) -> String {
            providers.first { $0.id == id }.flatMap { $0.name.isEmpty ? nil : $0.name } ?? localized("The provider")
        }
        switch error {
        case .authentication(let id):
            if providers.first(where: { $0.id == id })?.commandLineAgent != nil {
                return localized("\(name(of: id)) is not signed in. Sign in to it in the terminal.")
            }
            return localized("\(name(of: id)) did not accept the API key.")
        case .providerUnavailable(let id, let detail):
            return localized("\(name(of: id)) is unavailable: \(detail)")
        case .rateLimited(let id, let until):
            return AIError.rateLimitMessage(provider: name(of: id), until: until)
        default:
            return error.localizedDescription
        }
    }

    /// A tier's route (`AIFeatureID.tier(_:)`) is written on, since a tier has no switch.
    public func setRoute(_ route: AIRoute, for feature: AIFeatureID) {
        var route = route
        route.models = Array(route.models.prefix(AIRoute.maximumModels))
        if feature.isTierRoute { route.isEnabled = true }
        routes[feature.rawValue] = route
    }

    /// Adds the provider, or replaces the one with the same ID. Models no longer listed leave every route.
    public func save(_ provider: AIProviderConfiguration) {
        if let index = providers.firstIndex(where: { $0.id == provider.id }) {
            providers[index] = provider
        } else {
            providers.append(provider)
        }
        removeRouteModels { ref in ref.provider == provider.id && !provider.models.contains(where: { $0.name == ref.model }) }
    }

    /// Moves the provider `offset` places in the list, -1 for one place toward its start and 1 for one toward its end, and no further than either end. The order is the one Connections and every model menu list, and the default route without models of its own uses the first provider that has a model (`route(for:)`).
    public func moveProvider(_ id: AIProviderID, by offset: Int) {
        guard let index = providers.firstIndex(where: { $0.id == id }) else { return }
        let destination = min(max(index + offset, 0), providers.count - 1)
        guard destination != index else { return }
        // One assignment, so the list is published and saved once.
        var moved = providers
        let provider = moved.remove(at: index)
        moved.insert(provider, at: destination)
        providers = moved
    }

    /// Saves a provider from an edit that started from `original`, its models when the edit opened, keeping each model the saved provider gained meanwhile, as from model discovery while the sheet was open, unless the edit has one by that name. A model the edit removed stays removed, since `original` had it.
    public func save(_ provider: AIProviderConfiguration, editedFrom original: [AIModelConfiguration]) {
        var provider = provider
        if let saved = providers.first(where: { $0.id == provider.id }) {
            provider.models += saved.models.filter { model in
                !original.contains { $0.name == model.name } && !provider.models.contains { $0.name == model.name }
            }
        }
        save(provider)
    }

    /// Saves an edit as `save(_:editedFrom:)` does, together with its change to the provider's key: nil keeps the saved key, an empty one removes it, and any other replaces it. A provider that stops being an HTTP provider loses its key. The Keychain changes first and the settings follow, so a change it refuses leaves the provider, its key, and the routes as they were, rather than a new base URL with the previous server's key.
    public func save(_ provider: AIProviderConfiguration, editedFrom original: [AIModelConfiguration], key: String?) async throws {
        var provider = provider
        var change = key
        switch provider.kind {
        case .http(var http):
            if let key {
                http.hasKey = !key.isEmpty
                provider.kind = .http(http)
            }
        case .commandLine:
            if case .http(let saved)? = providers.first(where: { $0.id == provider.id })?.kind, saved.hasKey { change = "" }
        }
        guard let key = change else { return save(provider, editedFrom: original) }
        let previous = keyChange
        let saving = Task { [provider] in
            _ = await previous?.result
            providerChangingKey = provider.id
            defer { providerChangingKey = nil }
            if key.isEmpty {
                try await keys.removeKey(for: provider.id)
            } else {
                try await keys.setKey(key, for: provider.id, label: "Arch AI: \(provider.name)")
            }
            save(provider, editedFrom: original)
            // The Keychain has the new key already, so `ai.json` names the base URL it goes with at once.
            saveNow()
        }
        keyChange = saving
        try await saving.value
    }

    /// Whether the key saved under the provider's ID is the one for `provider`'s base URL: not once the provider has moved to another server, nor while a save changes the key, before its settings follow.
    func savedKeyBelongs(to provider: AIProviderConfiguration) -> Bool {
        provider.id != providerChangingKey && providers.first(where: { $0.id == provider.id })?.keepsItsKey(in: provider) == true
    }

    /// Removes the provider's key, then the provider and its models from every route; a route left empty falls back as before. A key the Keychain keeps leaves the provider in place, so that removing it can be tried again.
    public func removeProvider(_ id: AIProviderID) async throws {
        try await keys.removeKey(for: id)
        providers.removeAll { $0.id == id }
        removeRouteModels { $0.provider == id }
    }

    /// The provider's key as the Keychain keeps it, nil for none, read as a request to the provider reads it; the agent's keychain tools read it here.
    public func key(for provider: AIProviderID) async throws -> String? {
        try await keys.key(for: provider)
    }

    /// Writes the key to the Keychain and sets the provider's `hasKey`.
    public func setKey(_ key: String, for provider: AIProviderID) async throws {
        guard let configuration = providers.first(where: { $0.id == provider }), case .http = configuration.kind else { return }
        try await keys.setKey(key, for: provider, label: "Arch AI: \(configuration.name)")
        setHasKey(true, for: provider)
    }

    /// Removes a provider's Keychain key and clears its stored key state.
    public func removeKey(for provider: AIProviderID) async throws {
        try await keys.removeKey(for: provider)
        setHasKey(false, for: provider)
    }

    /// Finds the provider again after the Keychain call, during which the list may have changed.
    private func setHasKey(_ hasKey: Bool, for provider: AIProviderID) {
        guard let index = providers.firstIndex(where: { $0.id == provider }), case .http(var http) = providers[index].kind else { return }
        http.hasKey = hasKey
        providers[index].kind = .http(http)
    }

    /// Drops model references that no longer belong in stored routes.
    private func removeRouteModels(where shouldRemove: (AIModelRef) -> Bool) {
        var changed = routes
        for feature in routes.keys {
            changed[feature]?.models.removeAll(where: shouldRemove)
        }
        if changed != routes { routes = changed }
    }

    /// Combines rapid changes, such as typing in a field, into one file write, like the session store.
    private func scheduleSave() {
        pendingSave?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        pendingSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Writes the current settings atomically after canceling a pending save.
    func saveNow() {
        pendingSave?.cancel()
        pendingSave = nil
        if let copy = pendingCopy {
            guard (try? copy.data.write(to: copy.url, options: .atomic)) != nil else { return }
            pendingCopy = nil
        }
        var file = File()
        file.providers = providers
        file.routes = routes
        file.excludedSites = excludedSites
        file.limits = limits
        guard let data = try? JSONEncoder.aiFiles.encode(file) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

extension AISettingsStore {
    /// The currency a new price or spending limit starts in: the one most of the entered model prices use, else the spending limit's, else the locale's. The limit counts only costs in its own currency (`AIUsageStore.estimatedCost(in:)`), so a new entry follows the ones already made instead of the locale.
    public var pricingCurrency: String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for price in providers.flatMap(\.models).compactMap(\.price) {
            let code = AIMoney.normalizedCurrency(price.currency)
            guard !code.isEmpty else { continue }
            if counts[code] == nil { order.append(code) }
            counts[code, default: 0] += 1
        }
        if let most = order.max(by: { counts[$0, default: 0] < counts[$1, default: 0] }) { return most }
        if let limit = limits.monthlySpendingLimit, !AIMoney.normalizedCurrency(limit.currency).isEmpty { return AIMoney.normalizedCurrency(limit.currency) }
        return Locale.current.currency?.identifier ?? "USD"
    }
}
