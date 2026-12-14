// The settings host's side of the AI provider tools (docs/agents.md, Tools ▸ Settings): Settings ▸ AI ▸ Connections' providers through `AISettingsStore`, with the checks its sheets make. The session's mode has already decided, so the sheets' Touch ID for a key does not ask again.
import Agent
import AI
import Foundation

extension SettingsAgentHost: AgentAISettingsHost {
    public func aiProviders() -> [AIProviderConfiguration] { ai.settings.providers }

    public func saveAIProvider(_ given: AIProviderConfiguration, key: String?) async -> Result<String, AgentSettingRefusal> {
        let settings = ai.settings
        let saved = settings.providers.first { $0.id == given.id }
        let provider: AIProviderConfiguration
        switch Self.checked(given) {
        case .success(let checked): provider = checked
        case .failure(let refusal): return .failure(refusal)
        }
        let key = key?.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .commandLine = provider.kind, !(key?.isEmpty ?? true) {
            return .failure(AgentSettingRefusal("A command-line tool takes no API key; it signs in on its own."))
        }
        settings.save(provider)
        do {
            // A provider that stops being an HTTP provider leaves no key behind in the Keychain.
            if let saved, case .http(let http) = saved.kind, http.hasKey, !Self.isHTTP(provider) {
                try await settings.removeKey(for: provider.id)
            }
            if let key, !key.isEmpty {
                try await settings.setKey(key, for: provider.id)
            } else if key != nil {
                try await settings.removeKey(for: provider.id)
            }
        } catch {
            return .failure(AgentSettingRefusal("Arch saved the provider but not the change to its key: \(settings.message(for: error))", didChange: true))
        }
        let keyText = key.map { $0.isEmpty ? " and removed its key" : " and saved its key in the Keychain" } ?? ""
        return .success("Saved the AI provider \u{201C}\(provider.name)\u{201D} (\(provider.id.rawValue))\(keyText).")
    }

    private static func isHTTP(_ provider: AIProviderConfiguration) -> Bool {
        if case .http = provider.kind { return true }
        return false
    }

    /// The provider as the sheets would save it: a trimmed name, 1 to 16 concurrent requests, requests per minute of 1 or more, models with trimmed, unique, non-empty names (a command-line tool's own default model is the empty name) and limits of 1 or more, upper-case currencies, and headers and environment variables with trimmed names, empty ones left out; an https base URL or http to this Mac, or an executable this user may run.
    static func checked(_ provider: AIProviderConfiguration) -> Result<AIProviderConfiguration, AgentSettingRefusal> {
        var provider = provider
        provider.name = provider.name.trimmingCharacters(in: .whitespaces)
        guard !provider.name.isEmpty else { return .failure(AgentSettingRefusal("A provider needs a name.")) }
        guard (1...16).contains(provider.limits.concurrentRequests) else { return .failure(AgentSettingRefusal("concurrentRequests is 1 to 16.")) }
        guard (provider.limits.requestsPerMinute ?? 1) >= 1 else { return .failure(AgentSettingRefusal("requestsPerMinute is 1 or more; leave it out for no limit.")) }
        var isCommandLine = false
        if case .commandLine = provider.kind { isCommandLine = true }
        var names: Set<String> = []
        for index in provider.models.indices {
            let name = provider.models[index].name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty || isCommandLine else { return .failure(AgentSettingRefusal("A model needs a name.")) }
            guard names.insert(name).inserted else { return .failure(AgentSettingRefusal("The provider lists the model \u{201C}\(name)\u{201D} twice.")) }
            guard provider.models[index].inputCharacterLimit >= 1 else { return .failure(AgentSettingRefusal("A model's inputCharacterLimit is 1 or more.")) }
            var model = provider.models[index]
            model.name = name
            if var price = model.price {
                price.currency = price.currency.uppercased()
                model.price = price
            }
            provider.models[index] = model
        }
        func trimmed(_ values: [String: String]) -> [String: String] {
            Dictionary(values.compactMap { name, value in
                let name = name.trimmingCharacters(in: .whitespaces)
                return name.isEmpty ? nil : (name, value)
            }, uniquingKeysWith: { _, last in last })
        }
        switch provider.kind {
        case .http(var http):
            guard AIHTTPConfiguration.isAllowedBaseURL(http.baseURL) else {
                return .failure(AgentSettingRefusal("baseURL takes https, or http to this Mac only."))
            }
            http.headers = trimmed(http.headers)
            provider.kind = .http(http)
        case .commandLine(var tool):
            guard tool.executable.path.hasPrefix("/"), AICommandLineConfiguration.isExecutable(at: tool.executable) else {
                return .failure(AgentSettingRefusal("\(tool.executable.path) is not a program this user may run; give its absolute path."))
            }
            guard !provider.models.isEmpty else { return .failure(AgentSettingRefusal("A command-line tool needs a model; a model named \"\" is the tool's own default.")) }
            tool.environment = trimmed(tool.environment)
            provider.kind = .commandLine(tool)
        }
        return .success(provider)
    }

    public func removeAIProvider(_ id: AIProviderID) async -> Result<String, AgentSettingRefusal> {
        let settings = ai.settings
        let name = settings.providers.first { $0.id == id }?.name ?? id.rawValue
        do {
            try await settings.removeProvider(id)
            return .success("Removed the AI provider \u{201C}\(name)\u{201D} and its key.")
        } catch {
            return .failure(AgentSettingRefusal(settings.message(for: error)))
        }
    }

    public func presetAIProvider(_ kind: AIAgentKind) async -> AIProviderConfiguration {
        kind.preset(executable: await kind.locateExecutable() ?? URL(fileURLWithPath: kind.executableName))
    }
}
