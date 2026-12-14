// The search entries of Settings ▸ AI (`SettingsIndex`), in the page's row order. Saved connection names, their model names, and registered feature names come from the AI settings as they are; no key, header value, or variable value is indexed.
import AI
import Foundation

extension SettingsIndex {
    static var ai: [SettingsSearchItem] {
        let ai = localized("AI")
        let connections = localized("Connections")
        let excluded = localized("Sites Excluded from AI Features")
        let tiers = localized("Model Tiers")
        let diagnostics = localized("Connection Diagnostics")
        let modelWords = ["Model Limits and Pricing", "Input Limit", "Token Prices", "Request Limits", "Concurrent Requests", "Requests per Minute",
                          "Add Model", "model", "모델", "price", "가격"]
        var items = [
            SettingsSearchItem(id: "ai", title: ai, path: [ai], section: .ai,
                               keywords: ["Providers", "Features", "models", "subscription", "API key", "인공지능", "구독"]),
            SettingsSearchItem(id: AISettingsView.Anchor.usage, title: localized("Usage and Limits\u{2026}"), path: [ai], section: .ai,
                               keywords: ["Usage", "Recent Requests", "Activity", "Usage Summary", "This Month", "Last Month", "Spending Limit", "Monthly Spending Limit",
                                          "Amount", "Currency", "By Feature", "By Model", "Automatic Request Limit", "Automatic Requests per Day", "Show Content",
                                          "cost", "tokens", "budget", "사용량", "비용", "요청", "한도"],
                               detail: localized("This month\u{2019}s requests and costs, limits, and the requests made since Arch started.")),
            SettingsSearchItem(id: AISettingsView.Anchor.connections, title: connections, path: [ai], section: .ai,
                               keywords: ["Providers", "Add Provider", "Connect a model", "subscription", "API key", "model", "제공자", "구독", "연결", "API 키"],
                               detail: localized("Use a subscription you already have, an API key, or a command-line tool.")),
        ]
        items += connectionItems(ai: ai, connections: connections, modelWords: modelWords)
        items += [
            SettingsSearchItem(id: AISettingsView.Anchor.defaultModel, title: localized("Default Model"), path: [ai], section: .ai,
                               keywords: ["model", "default", "모델", "기본 모델"],
                               detail: localized("Features you start use this model unless you choose another model for them.")),
            SettingsSearchItem(id: AISettingsView.Anchor.fallbackModels, title: localized("Fallback Models"), path: [ai, localized("Default Model")], section: .ai,
                               keywords: ["Fallback 1", "Fallback 2", "fallbacks", "대체 모델"]),
            SettingsSearchItem(id: AISettingsView.Anchor.featuresYouStart, title: localized("Features You Start"), path: [ai], section: .ai,
                               keywords: ["Features", "기능"]),
            SettingsSearchItem(id: AISettingsView.Anchor.automaticFeatures, title: localized("Automatic Features"), path: [ai], section: .ai,
                               keywords: ["automatic", "runs on its own", "자동 기능"]),
        ]
        items += featureItems(ai: ai)
        items += [
            SettingsSearchItem(id: AISettingsView.Anchor.agentTasks, title: localized("Agent Tasks"), path: [ai], section: .ai,
                               keywords: ["Agents", "agent", "에이전트"]),
            SettingsSearchItem(id: AISettingsView.Anchor.agentTaskSettings, title: localized("Agent Task Settings"), path: [ai, localized("Agent Tasks")], section: .ai,
                               keywords: ["Agents", "agent", "에이전트", "permission mode"],
                               detail: localized("Permission mode, instructions, connected apps, and waiting times for new tasks.")),
            SettingsSearchItem(id: AISettingsView.Anchor.excludedSites, title: excluded, path: [ai], section: .ai,
                               keywords: ["Sites Where AI Is Off", "AI Is Off", "Sites", "exclusions", "excluded", "block", "Allow AI on this site", "제외", "사이트"],
                               detail: localized("These exclusions do not block Agent Tasks or agent runs.")),
            SettingsSearchItem(id: "ai.excludedSites.add", title: localized("Add Exclusion"), path: [ai, excluded], section: .ai, route: .aiExcludedSites,
                               keywords: ["Site", "Remove Exclusion", "Local Files", "file:", "Local Network and This Mac", "localhost", "사이트 추가"],
                               detail: localized("A site includes its subdomains. Internal pages are always excluded from the features that use this list.")),
            SettingsSearchItem(id: AISettingsView.Anchor.tiersAndDiagnostics, title: localized("Model Tiers and Diagnostics"), path: [ai], section: .ai),
            SettingsSearchItem(id: AISettingsView.Anchor.modelTiers, title: tiers, path: [ai, localized("Model Tiers and Diagnostics")], section: .ai,
                               keywords: ["tier", "Fast", "Standard", "Deep", "티어"],
                               detail: localized("Models for requests that name a fast, standard, or deep tier.")),
        ]
        items += AIModelTier.allCases.map { tier in
            SettingsSearchItem(id: "ai.modelTiers.\(tier.rawValue)", title: AIModelTiersPage.title(of: tier), path: [ai, tiers], section: .ai, route: .modelTiers,
                               keywords: ["tier", "Fallback 1", "Fallback 2", "티어"], detail: AIModelTiersPage.purpose(of: tier))
        }
        items += [
            SettingsSearchItem(id: AISettingsView.Anchor.connectionDiagnostics, title: diagnostics, path: [ai, localized("Model Tiers and Diagnostics")], section: .ai,
                               keywords: ["Test Prompt", "test", "check", "진단", "테스트"],
                               detail: localized("Send a test prompt through a model and its fallbacks.")),
            SettingsSearchItem(id: "ai.connectionDiagnostics.use", title: localized("Use Test Prompt"), path: [ai, diagnostics], section: .ai, route: .connectionDiagnostics,
                               keywords: ["Test Prompt", "Model", "Fallback 1", "Fallback 2"]),
            SettingsSearchItem(id: "ai.connectionDiagnostics.prompt", title: localized("Prompt"), path: [ai, diagnostics], section: .ai, route: .connectionDiagnostics,
                               keywords: ["Send", "Stop", "Test Prompt", "reply", "프롬프트"]),
        ]
        return items
    }

    /// The Connections screen's rows, with the labels of the sheets each opens, and each saved connection by its name and its models' names.
    private static func connectionItems(ai: String, connections: String, modelWords: [String]) -> [SettingsSearchItem] {
        let path = [ai, connections]
        var items: [SettingsSearchItem] = []
        items += onMain { AIService.shared.settings.providers.map { provider in
            SettingsSearchItem(id: "ai.connections.saved.\(provider.id.rawValue)", title: provider.name, path: path + [localized("Saved Connections")], section: .ai,
                               route: .aiConnections, keywords: provider.models.map { $0.name.isEmpty ? "Default Model" : $0.name } + ["Edit"],
                               detail: AIConnectionsPage.detail(of: provider))
        } } ?? []
        items += [
            SettingsSearchItem(id: "ai.connections.claudeCode", title: localized("Connect Claude Code\u{2026}"), path: path + [localized("Add a Connection")], section: .ai,
                               route: .aiConnections,
                               keywords: ["Claude Code", "Claude subscription", "subscription", "Find the Tool", "Sign In", "Refresh Status", "Check Compatibility",
                                          "Environment Variables", "구독"] + modelWords,
                               detail: localized("Use your Claude subscription.")),
            SettingsSearchItem(id: "ai.connections.codex", title: localized("Connect Codex\u{2026}"), path: path + [localized("Add a Connection")], section: .ai,
                               route: .aiConnections,
                               keywords: ["Codex", "ChatGPT subscription", "subscription", "Find the Tool", "Sign In", "Refresh Status", "Check Compatibility",
                                          "Environment Variables", "구독"] + modelWords,
                               detail: localized("Use your ChatGPT subscription.")),
            SettingsSearchItem(id: "ai.connections.apiKey", title: localized("Connect with an API Key\u{2026}"), path: path + [localized("Add a Connection")], section: .ai,
                               route: .aiConnections,
                               keywords: ["API key", "HTTP API", "Other Provider", "Address", "Base URL", "API Format", "Compatible with", "Chat Completions", "Messages",
                                          "Request Headers", "Headers", "Key", "Replace", "Remove Key", "Keychain", "Refresh Models", "API 키", "키체인"] + modelWords,
                               detail: localized("Connect a compatible service or a server on this Mac.")),
            SettingsSearchItem(id: "ai.connections.custom", title: localized("Add a Custom Command-Line Tool\u{2026}"), path: path + [localized("Add a Connection")], section: .ai,
                               route: .aiConnections,
                               keywords: ["Command-Line Tool", "Other Provider", "Executable", "Arguments", "Connection Test", "Check Connection", "Page Data",
                                          "Runs Without Its Own Tools", "Environment Variables", "Environment Used by Arch", "Response Format", "Output Format",
                                          "Plain Text", "JSON Lines", "CLI", "명령줄 도구"] + modelWords,
                               detail: localized("Configure another installed tool.")),
        ]
        if PreferencesWindowController.openTerminal != nil {
            items.append(SettingsSearchItem(id: "ai.connections.terminal", title: localized("Open Terminal"), path: path + [localized("Add a Connection")], section: .ai,
                                            route: .aiConnections, keywords: ["terminal", "install", "sign in", "터미널"],
                                            detail: localized("Install a command-line tool and sign in to it.")))
        }
        return items
    }

    /// Each registered feature with models of its own, by its name, on the root page.
    private static func featureItems(ai: String) -> [SettingsSearchItem] {
        onMain {
            AIService.shared.features.filter { $0.routing == .stored && $0.id != AIFeature.testPrompt.id }.map { feature in
                let group = feature.id == .agent ? localized("Agent Tasks") : feature.trigger == .user ? localized("Features You Start") : localized("Automatic Features")
                return SettingsSearchItem(id: AISettingsView.Anchor.feature(feature.id), title: feature.name, path: [ai, group], section: .ai,
                                          keywords: ["Use \(feature.name)", "Model", "Fallback 1", "Fallback 2", "Information Sent", "Paused", "Resume"],
                                          detail: AIFeatureText.summary(of: feature))
            }
        } ?? []
    }

    /// The AI settings live on the main actor; the search runs there, and a reader elsewhere gets no saved names.
    private static func onMain<T>(_ body: @MainActor () -> T) -> T? {
        Thread.isMainThread ? MainActor.assumeIsolated(body) : nil
    }
}
