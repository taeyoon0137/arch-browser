// The settings tools for Settings ▸ AI ▸ Connections (docs/agents.md, Tools ▸ Settings): providers with their models, limits, prices, capabilities, and command lines. The app's settings host makes each change through the calls the provider sheets make; the session's mode alone decides whether it asks. Routes and the sites where AI is off are settings of the registry.
import AgentControl
import AI
import Foundation

/// The app's side of the AI provider tools: the store and calls Settings ▸ AI ▸ Connections uses.
@MainActor public protocol AgentAISettingsHost: AnyObject {
    /// The providers as `ai.json` holds them, which holds no keys.
    func aiProviders() -> [AIProviderConfiguration]
    /// Adds the provider or replaces the one with its id, after the checks the provider sheets make. A key goes to the Keychain only; an empty key removes the saved one, and nil leaves it.
    func saveAIProvider(_ provider: AIProviderConfiguration, key: String?) async -> Result<String, AgentSettingRefusal>
    func removeAIProvider(_ id: AIProviderID) async -> Result<String, AgentSettingRefusal>
    /// A Claude Code or Codex provider as the Providers pane's preset makes it, with the tool found in the login shell's PATH.
    func presetAIProvider(_ kind: AIAgentKind) async -> AIProviderConfiguration
}

extension AgentToolHost {
    static let aiSettingsToolNames: Set<String> = ["list_ai_providers", "save_ai_provider", "remove_ai_provider"]

    /// Runs a provider tool. Providers belong to no Persona, so the mode alone decides.
    func aiSettingsTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, box: AgentCallBox) async -> Outcome {
        guard let ai = (settings as? AgentAISettingsHost) ?? (host as? AgentAISettingsHost) else { return Self.notAvailable("This build of Arch cannot reach its AI settings.") }

        switch name {
        case "list_ai_providers":
            return Outcome(result: Self.providerList(ai.aiProviders()))
        default:
            break
        }

        var sentence = ""
        var shown = ""
        /// Where a saved provider's requests go, for the card's box.
        var destination: String?
        var change: () async -> Result<(String, [String: AgentJSON]), AgentSettingRefusal>
        switch name {
        case "save_ai_provider":
            let given = arguments["id"]?.stringValue
            let saved = given.flatMap { id in ai.aiProviders().first { $0.id.rawValue == id } }
            if given != nil, saved == nil { return Self.error("providerNotFound", "No provider \(given ?? ""). Call list_ai_providers for the providers.") }
            var preset: AIProviderConfiguration?
            if let name = arguments["preset"]?.stringValue {
                guard let kind = AIAgentKind(rawValue: name) else { return Self.error("invalidArguments", "preset is claudeCode or codex.") }
                preset = await ai.presetAIProvider(kind)
            }
            let fields = arguments["provider"]?.stringValue
            if saved == nil, preset == nil, fields == nil { return Self.error("invalidArguments", "Give provider, or preset, to add a provider.") }
            let newID = AIProviderID()
            /// The provider to save, built on the provider as it stands, which the user may have changed while a card asked.
            func build(on current: AIProviderConfiguration?) -> Result<AIProviderConfiguration, AgentSettingRefusal> {
                var base = preset ?? current
                if let preset, let current { base?.id = current.id } else if preset != nil { base?.id = newID }
                if let fields {
                    switch Self.merge(fields, into: base, saved: current, newID: newID) {
                    case .success(let merged): base = merged
                    case .failure(let refusal): return .failure(refusal)
                    }
                }
                guard var provider = base else { return .failure(AgentSettingRefusal("Give provider, or preset, to add a provider.")) }
                if let current { provider.id = current.id }
                // An HTTP provider's key state is the store's, read now.
                if case .http(var http) = provider.kind {
                    if let current, case .http(let stored) = current.kind { http.hasKey = stored.hasKey } else { http.hasKey = false }
                    provider.kind = .http(http)
                }
                return .success(provider)
            }
            let first: AIProviderConfiguration
            switch build(on: saved) {
            case .success(let provider): first = provider
            case .failure(let refusal): return Self.error("invalidArguments", refusal.reason)
            }
            let key = arguments["key"]?.stringValue
            let isNew = saved == nil
            let title = first.name.isEmpty ? first.id.rawValue : first.name
            sentence = isNew ? "Add the AI provider \u{201C}\(title)\u{201D}" : "Change the AI provider \u{201C}\(title)\u{201D}"
            shown = isNew ? localized("Add the AI provider \u{201C}\(title)\u{201D}") : localized("Change the AI provider \u{201C}\(title)\u{201D}")
            destination = switch first.kind {
            case .http(let http): http.baseURL.absoluteString
            case .commandLine(let tool): ([tool.executable.path] + tool.arguments).joined(separator: " ")
            }
            change = {
                // After the card: the provider as it stands now, so that what the user changed meanwhile stays.
                var current: AIProviderConfiguration?
                if let saved {
                    guard let now = ai.aiProviders().first(where: { $0.id == saved.id }) else { return .failure(AgentSettingRefusal("The provider was removed while the card asked.")) }
                    current = now
                }
                switch build(on: current) {
                case .success(let provider): return await ai.saveAIProvider(provider, key: key).map { ($0, ["id": .string(provider.id.rawValue)]) }
                case .failure(let refusal): return .failure(refusal)
                }
            }
        case "remove_ai_provider":
            let given = arguments["id"]?.stringValue ?? ""
            let providers = ai.aiProviders()
            let byName = providers.filter { $0.name.localizedCaseInsensitiveCompare(given) == .orderedSame }
            guard let provider = providers.first(where: { $0.id.rawValue == given }) ?? (byName.count == 1 ? byName.first : nil) else {
                if byName.count > 1 {
                    return Self.error("invalidArguments", "\(byName.count) providers are named \(given): \(byName.map(\.id.rawValue).joined(separator: ", ")). Give one's id.")
                }
                return Self.error("providerNotFound", "No provider \(given). Call list_ai_providers for the providers.")
            }
            sentence = "Remove the AI provider \u{201C}\(provider.name)\u{201D}"
            shown = localized("Remove the AI provider \u{201C}\(provider.name)\u{201D}")
            change = { await ai.removeAIProvider(provider.id).map { ($0, ["id": .string(provider.id.rawValue)]) } }
        default:
            return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
        let decision: AgentActivityEntry.Decision?
        switch await approveAppChange(client, sentence: sentence, shown: shown, exactText: destination, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        // The change ran, so its result goes back even when the turn ended meanwhile.
        switch await change() {
        case .success(let (text, structured)):
            return Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)), step: sentence, shownStep: shown, decision: decision)
        case .failure(let refusal):
            return Outcome(result: AgentToolResult(status: .refused, code: "settingRefused", text: "Arch could not do it: \(refusal.reason)"), step: sentence, shownStep: shown, decision: decision)
        }
    }

    /// The given JSON object's keys laid over `provider` as `ai.json` writes it, or, for a new provider, the object itself, which then needs `name` and `kind`; `id` and `hasKey` stay Arch's.
    static func merge(_ text: String, into provider: AIProviderConfiguration?, saved: AIProviderConfiguration? = nil, newID: AIProviderID = AIProviderID()) -> Result<AIProviderConfiguration, AgentSettingRefusal> {
        guard let data = text.data(using: .utf8), let given = try? AgentJSON.decode(data), case .object(let fields) = given else {
            return .failure(AgentSettingRefusal("provider is a JSON object with name, kind, models, and limits, as list_ai_providers shows."))
        }
        var current: [String: AgentJSON]
        if let provider {
            guard case .object(let encoded) = (try? AgentJSON(encoding: provider)) ?? .null else { return .failure(AgentSettingRefusal("Arch could not read the provider.")) }
            current = encoded
        } else {
            guard fields["name"] != nil, fields["kind"] != nil else {
                return .failure(AgentSettingRefusal("A new provider needs name and kind: {\"http\": {\"format\", \"baseURL\"}} or {\"commandLine\": {\"executable\"}}."))
            }
            current = ["id": .string(newID.rawValue)]
        }
        for (key, value) in fields where key != "id" { current[key] = value }
        if case .object(var kind) = current["kind"] ?? .null, case .object(var http) = kind["http"] ?? .null {
            if let saved, case .http(let stored) = saved.kind { http["hasKey"] = .bool(stored.hasKey) } else { http["hasKey"] = .bool(false) }
            kind["http"] = .object(http)
            current["kind"] = .object(kind)
        }
        do {
            return .success(try AgentJSON.object(current).decode(as: AIProviderConfiguration.self))
        } catch {
            return .failure(AgentSettingRefusal("provider does not have the shape list_ai_providers shows: \(error.localizedDescription)"))
        }
    }

    static func providerList(_ providers: [AIProviderConfiguration]) -> AgentToolResult {
        let rows: [AgentJSON] = providers.compactMap { try? AgentJSON(encoding: $0) }
        guard !providers.isEmpty else { return AgentToolResult(status: .ok, text: "No AI providers are connected.", structured: ["providers": []]) }
        var lines = ["AI providers (as ai.json holds them; keys are in the Keychain):"]
        for (provider, row) in zip(providers, rows) {
            let json = (try? row.encoded()).map { String(decoding: $0, as: UTF8.self) } ?? ""
            lines.append("- \(provider.id.rawValue): \(provider.name) \(json)")
        }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["providers": .array(rows)])
    }
}
