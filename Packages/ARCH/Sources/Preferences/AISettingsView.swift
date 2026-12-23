// Settings ▸ AI is one page of groups: Connections, Default Model, Features You Start, Automatic Features, Agent Tasks, Sites Excluded from AI Features, and Model Tiers and Diagnostics. Rows open detail screens for the connections, each feature's models, the excluded sites, the tiers, and Test Prompt (`AISettingsDetails.swift`).
// Usage and Limits… at the trailing edge of every AI page's title opens the month's usage and the recent requests in a sheet.
// Arch ships no model or provider account. Until the user connects one, this is the only section that mentions AI, apart from New Agent Task and Show Agent Panel, which open Settings ▸ AI ▸ Connections.
import Agent
import AI
import Browsing
import Controls
import Hooks
import SwiftUI

extension AIFeature {
    /// Sends what the user types under Connection Diagnostics, so a connection and its fallbacks can be tried before any browsing feature uses them.
    static let testPrompt = AIFeature(id: AIFeatureID(rawValue: "testPrompt"), name: localized("Test Prompt"),
                                      summary: localized("Sends the prompt above and shows the reply, to try a provider and its fallbacks."),
                                      trigger: .user, data: .textOnly)
}

/// The root page of Settings ▸ AI.
struct AISettingsView: View {

    /// The anchors of the page's groups, which the window and the search point at.
    enum Anchor {
        static let connections = "ai.connections"
        static let defaultModel = "ai.defaultModel"
        static let fallbackModels = "ai.defaultModel.fallbacks"
        static let featuresYouStart = "ai.featuresYouStart"
        static let automaticFeatures = "ai.automaticFeatures"
        static let agentTasks = "ai.agentTasks"
        static let agentTaskSettings = "ai.agentTasks.settings"
        static let excludedSites = "ai.excludedSites"
        static let tiersAndDiagnostics = "ai.tiersAndDiagnostics"
        static let modelTiers = "ai.modelTiers"
        static let connectionDiagnostics = "ai.connectionDiagnostics"
        static let usage = "ai.usage"

        static func feature(_ id: AIFeatureID) -> String { "ai.feature.\(id.rawValue)" }
    }

    /// The agents' service; Agent Task Settings shows only when the app shell set one.
    let agents: AgentService?
    let hooks: HookRegistry?
    @ObservedObject private var service = AIService.shared
    @ObservedObject private var settings = AIService.shared.settings

    var body: some View {
        let features = service.features.filter { $0.routing == .stored && $0.id != AIFeature.testPrompt.id }
        let started = features.filter { $0.trigger == .user && $0.id != .agent }
        let automatic = features.filter { $0.trigger == .automatic }
        let agentFeature = features.first { $0.id == .agent }
        let hasModels = settings.hasModels
        AISettingsPage(title: localized("AI")) {
            AIUnreadableNotice(settings: settings)
            SettingsGroup {
                SettingsNavigationRow(title: localized("Connections"),
                                      detail: localized("Use a subscription you already have, an API key, or a command-line tool."),
                                      value: Self.connectionCount(settings.providers.count), route: .aiConnections)
                    .settingsAnchor(Anchor.connections)
            }
            SettingsGroup(localized("Default Model"), footer: hasModels ? localized("Features you start use this model unless you choose another model for them.") : nil) {
                if hasModels {
                    AIRoutePickers(settings: settings, feature: .defaultRoute, emptyChoice: nil, slots: .primary, title: localized("Default Model"))
                        .settingsAnchor(Anchor.defaultModel)
                    if !settings.route(for: .defaultRoute).models.isEmpty {
                        SettingsDisclosure(id: Anchor.fallbackModels, title: localized("Fallback Models")) {
                            AIRoutePickers(settings: settings, feature: .defaultRoute, emptyChoice: nil, slots: .fallbacks, title: localized("Default Model"))
                        }
                    }
                } else {
                    AINoModelsNotice()
                        .settingsAnchor(Anchor.defaultModel)
                }
            }
            if !started.isEmpty {
                SettingsGroup(localized("Features You Start"), anchor: Anchor.featuresYouStart) {
                    ForEach(started) { AIFeatureRow(feature: $0, service: service, settings: settings, hooks: service.hooks) }
                }
            }
            if !automatic.isEmpty {
                SettingsGroup(localized("Automatic Features"), anchor: Anchor.automaticFeatures) {
                    ForEach(automatic) { AIFeatureRow(feature: $0, service: service, settings: settings, hooks: service.hooks) }
                }
            }
            if agentFeature != nil || agents != nil {
                SettingsGroup(localized("Agent Tasks"), anchor: Anchor.agentTasks) {
                    if let agentFeature {
                        AIFeatureRow(feature: agentFeature, service: service, settings: settings, hooks: service.hooks)
                    }
                    if agents != nil {
                        SettingsNavigationRow(title: localized("Agent Task Settings"),
                                              detail: localized("Permission mode, instructions, connected apps, and waiting times for new tasks."),
                                              route: .agentTasks)
                            .settingsAnchor(Anchor.agentTaskSettings)
                    }
                }
            }
            SettingsGroup {
                SettingsNavigationRow(title: localized("Sites Excluded from AI Features"),
                                      detail: localized("These exclusions do not block Agent Tasks or agent runs."),
                                      value: Self.siteCount(settings.excludedSites.count), route: .aiExcludedSites)
                    .settingsAnchor(Anchor.excludedSites)
            }
            SettingsGroup(localized("Model Tiers and Diagnostics"), anchor: Anchor.tiersAndDiagnostics) {
                SettingsNavigationRow(title: localized("Model Tiers"),
                                      detail: localized("Models for requests that name a fast, standard, or deep tier."),
                                      route: .modelTiers)
                    .settingsAnchor(Anchor.modelTiers)
                SettingsNavigationRow(title: localized("Connection Diagnostics"),
                                      detail: localized("Send a test prompt through a model and its fallbacks."),
                                      route: .connectionDiagnostics)
                    .settingsAnchor(Anchor.connectionDiagnostics)
            }
        }
        // Test Prompt is registered with the page, so that Connection Diagnostics always finds it.
        .onAppear { service.register(.testPrompt) }
    }

    static func connectionCount(_ count: Int) -> String {
        switch count {
        case 0: localized("None")
        case 1: localized("1 Connection")
        default: localized("\(count) Connections")
        }
    }

    static func siteCount(_ count: Int) -> String {
        count == 1 ? localized("1 Site") : localized("\(count) Sites")
    }
}

/// An AI page or detail screen: a `SettingsPage` with Usage and Limits… at its title's trailing edge.
struct AISettingsPage<Content: View>: View {
    let title: String
    var message: String?
    @ViewBuilder let content: () -> Content
    @State private var showsUsage = false

    var body: some View {
        SettingsPage(title: title, message: message) {
            Button(localized("Usage and Limits\u{2026}")) { showsUsage = true }
                .buttonStyle(.arch(.secondary))
                .settingsAnchor(AISettingsView.Anchor.usage)
        } content: {
            content()
        }
        .sheet(isPresented: $showsUsage) { AIUsageSheet(service: AIService.shared, settings: AIService.shared.settings) }
    }
}

/// The store set the unreadable file aside under a new name; the notice says only what the user needs to know.
struct AIUnreadableNotice: View {
    @ObservedObject var settings: AISettingsStore

    var body: some View {
        if settings.replacedUnreadableFile {
            SettingsGroup {
                Text("Arch couldn\u{2019}t read your AI settings and started fresh.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// What a model menu shows before any connection has a model.
struct AINoModelsNotice: View {
    var body: some View {
        Text("Add a connection with at least one model to choose models here.", bundle: .module)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension AISettingsStore {
    /// Whether any connection has a model to choose.
    var hasModels: Bool { providers.contains { !$0.models.isEmpty } }
}

// MARK: - Features

/// What Settings says a feature does and sends. The built-in features have their wording here; a plugin's or another feature's comes from its registration and its declared data kinds.
enum AIFeatureText {
    static func summary(of feature: AIFeature) -> String {
        switch feature.id {
        case .pageReader: localized("Summarizes the page in a side panel and answers follow-up questions.")
        case .pageQuestion: localized("Answers a question about the page or selected text in a popover.")
        case .agent: localized("Runs browser tasks on your connected model using Arch\u{2019}s tools.")
        case .pluginComposer: localized("Writes a plugin from your description and Arch\u{2019}s plugin reference. You review it before installing it.")
        case .tabNameHook: localized("Names tabs from the page title, address, and first \(BuiltInHooks.tabNamePageText.formatted()) characters. Tabs you named are unchanged.")
        case .downloadNameHook: localized("Names completed downloads from the file name, type, size, and file and page addresses. File contents are not sent.")
        default: feature.summary
        }
    }

    /// The line that says what the feature's requests carry, for the row and Information Sent.
    static func informationSent(by feature: AIFeature) -> String {
        switch feature.id {
        case .pageReader, .pageQuestion: return localized("Sends the page\u{2019}s title, address, and text, the selected text, and your question.")
        case .agent: return localized("Can send page text, selected text, and files used by the task.")
        case .pluginComposer: return localized("Sends text only.")
        case .tabNameHook: return localized("Sends the page title, address, and first \(BuiltInHooks.tabNamePageText.formatted()) characters of page text.")
        case .downloadNameHook: return localized("Sends the file name, type, size, and file and page addresses.")
        default:
            let kinds = AIDataKind.allCases.filter(feature.data.kinds.contains).map(\.sentenceName)
            return kinds.isEmpty ? localized("Sends text only.") : localized("Sends text and \(AppLocale.list(kinds)).")
        }
    }

    /// The primary's empty choice: a feature the user starts can use the default model; one that runs on its own never does.
    static func emptyChoice(for feature: AIFeature) -> String {
        feature.trigger == .user ? localized("Use Default Model") : localized("None")
    }

    /// The row's model line.
    @MainActor static func modelSummary(of feature: AIFeature, in settings: AISettingsStore) -> String {
        if let first = settings.route(for: feature.id).models.first { return localized("Model: \(settings.title(of: first))") }
        return feature.trigger == .user ? localized("Model: Default Model") : localized("Model: None. Choose a model in this feature\u{2019}s settings.")
    }

    /// An automatic feature's hooks can also stop before a request, as for a budget or a timeout, so its last error comes from the hook center. A plugin's feature runs no hooks there, so its last error is its last request's, as for a feature the user starts.
    @MainActor static func lastError(of feature: AIFeature, service: AIService, settings: AISettingsStore, hooks: AIHookCenter) -> String? {
        if feature.trigger == .automatic, !feature.id.rawValue.hasPrefix(AIFeatureID.plugin("").rawValue) { return hooks.lastErrors[feature.id].map(settings.message(for:)) }
        guard case .failed(let error) = service.activity.last(where: { $0.feature == feature.id })?.result else { return nil }
        return settings.message(for: error)
    }
}

/// One feature on the root page: its name, summary, what it sends, and its model, which open its detail screen, beside its switch; then its last error and, when its hooks paused, Paused with Resume.
private struct AIFeatureRow: View {
    let feature: AIFeature
    @ObservedObject var service: AIService
    @ObservedObject var settings: AISettingsStore
    @ObservedObject var hooks: AIHookCenter
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Button { model.push(.aiFeature(feature.id.rawValue)) } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(feature.name).foregroundStyle(.primary)
                        Text(AIFeatureText.summary(of: feature)).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(AIFeatureText.informationSent(by: feature)).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(AIFeatureText.modelSummary(of: feature, in: settings)).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.archPlain)
            .accessibilityLabel(localized("\(feature.name) Settings"))
            AIFeatureSwitch(feature: feature, settings: settings)
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .settingsAnchor(AISettingsView.Anchor.feature(feature.id))
        AIFeatureStateRows(feature: feature, service: service, settings: settings, hooks: hooks)
    }
}

/// A feature's last error, and Paused with Resume while its hooks are paused, on the root page and the feature's detail.
struct AIFeatureStateRows: View {
    let feature: AIFeature
    @ObservedObject var service: AIService
    @ObservedObject var settings: AISettingsStore
    @ObservedObject var hooks: AIHookCenter

    var body: some View {
        if let error = AIFeatureText.lastError(of: feature, service: service, settings: settings, hooks: hooks) {
            Text(error).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        if hooks.pausedFeatures.contains(feature.id) {
            HStack {
                Text("Paused", bundle: .module).foregroundStyle(.secondary)
                Spacer()
                Button(localized("Resume")) { hooks.resume(feature.id) }
                    .accessibilityLabel(localized("Resume \(feature.name)"))
            }
        }
    }
}

/// A feature's switch, labeled Use \<Feature>.
struct AIFeatureSwitch: View {
    let feature: AIFeature
    @ObservedObject var settings: AISettingsStore

    var body: some View {
        Toggle(localized("Use \(feature.name)"), isOn: Binding(
            get: { settings.route(for: feature.id).isEnabled },
            set: { isOn in
                var route = settings.route(for: feature.id)
                route.isEnabled = isOn
                settings.setRoute(route, for: feature.id)
            }))
    }
}

/// The primary model and up to two fallbacks of one route, or only its primary, or only its fallbacks. A fallback menu appears once the slot before it has a model. Without a connected model it shows nothing; the page says so once.
struct AIRoutePickers: View {
    enum Slots {
        case all
        case primary
        case fallbacks
    }

    @ObservedObject var settings: AISettingsStore
    let feature: AIFeatureID
    /// The primary's empty choice; nil for the default route, which uses the first connected model while it has none of its own.
    let emptyChoice: String?
    let slots: Slots
    /// The primary menu's label.
    let title: String

    var body: some View {
        let route = settings.route(for: feature)
        let options = settings.providers.flatMap { provider in provider.models.map { AIModelRef(provider: provider.id, model: $0.name) } }
        let shown = min(route.models.count + 1, AIRoute.maximumModels)
        let range: Range<Int> = switch slots {
        case .all: 0..<shown
        case .primary: 0..<1
        case .fallbacks: 1..<max(shown, 1)
        }
        if !options.isEmpty {
            ForEach(range, id: \.self) { slot in
                let current = route.models[safe: slot]
                // A model that has left its provider stays listed until the user picks another.
                let choices = current.map { options.contains($0) ? options : options + [$0] } ?? options
                Picker(slot == 0 ? title : localized("Fallback \(slot)"), selection: binding(slot)) {
                    if slot > 0 || emptyChoice != nil {
                        Text(slot == 0 ? emptyChoice ?? localized("None") : localized("None")).tag(AIModelRef?.none)
                    }
                    ForEach(choices, id: \.self) { ref in
                        Text(settings.title(of: ref)).tag(Optional(ref))
                    }
                }
            }
        }
    }

    private func binding(_ slot: Int) -> Binding<AIModelRef?> {
        Binding(
            get: { settings.route(for: feature).models[safe: slot] },
            set: { choice in
                var route = settings.route(for: feature)
                if let choice {
                    if slot < route.models.count { route.models[slot] = choice } else { route.models.append(choice) }
                } else {
                    // Clearing a slot clears the fallbacks after it.
                    route.models = Array(route.models.prefix(slot))
                }
                settings.setRoute(route, for: feature)
            })
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
