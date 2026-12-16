// The detail screens of Settings ▸ AI: a feature's switch and models, the sites excluded from AI features, the model tiers, and Connection Diagnostics with Test Prompt. Connections is in `AIProvidersView.swift`.
import AI
import Controls
import SwiftUI

// MARK: - Feature

/// One feature's detail: its switch, what it does and sends, its model and fallbacks, and its error or pause. A feature that has left, as a removed plugin's, says so.
struct AIFeatureDetailPage: View {
    let featureID: AIFeatureID
    @ObservedObject private var service = AIService.shared
    @ObservedObject private var settings = AIService.shared.settings

    var body: some View {
        if let feature = service.features.first(where: { $0.id == featureID }) {
            AISettingsPage(title: feature.name) {
                SettingsGroup {
                    AIFeatureSwitch(feature: feature, settings: settings)
                        .toggleStyle(.switch)
                        .settingsAnchor("\(AISettingsView.Anchor.feature(feature.id)).use")
                    Text(AIFeatureText.summary(of: feature))
                        .fixedSize(horizontal: false, vertical: true)
                    LabeledContent(localized("Information Sent")) {
                        Text(AIFeatureText.informationSent(by: feature)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                SettingsGroup(localized("Model")) {
                    if settings.hasModels {
                        AIRoutePickers(settings: settings, feature: feature.id, emptyChoice: AIFeatureText.emptyChoice(for: feature), slots: .all, title: localized("Model"))
                    } else {
                        AINoModelsNotice()
                    }
                }
                .settingsAnchor("\(AISettingsView.Anchor.feature(feature.id)).model")
                AIFeatureStateRows(feature: feature, service: service, settings: settings, hooks: service.hooks)
            }
        } else {
            AISettingsPage(title: localized("AI Feature")) {
                SettingsGroup {
                    Text("This feature is no longer available.", bundle: .module).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Sites

/// The sites whose data the AI features that keep to this list never send, with what the list does not cover.
struct AIExcludedSitesPage: View {
    @ObservedObject private var settings = AIService.shared.settings
    @State private var newSite = ""

    var body: some View {
        AISettingsPage(title: localized("Sites Excluded from AI Features"),
                       message: localized("These exclusions apply to Page Reader, Page Questions, Tab Names, Download Names, automatic task suggestions, and the site data available to plugins that use AI. They do not block Agent Tasks or agent runs started by automations, plugins, or other programs. Those runs follow their session or grant access. Text you type or paste is not matched to this list.")) {
            SettingsGroup(footer: localized("A site includes its subdomains. Internal pages are always excluded from the features that use this list.")) {
                ForEach(settings.excludedSites, id: \.self) { site in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(Self.title(of: site))
                            if site == .fileScheme {
                                Text(verbatim: "file:").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button {
                            // Only this entry goes; another entry can still cover the same site.
                            settings.excludedSites.removeAll { $0 == site }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.arch(.icon(), size: .small))
                        .help(localized("Remove Exclusion"))
                        .accessibilityLabel(localized("Remove Exclusion for \(Self.title(of: site))"))
                    }
                }
                HStack {
                    TextField(localized("Site"), text: $newSite, prompt: Text(verbatim: "example.org"))
                        .onSubmit(add)
                    Button(localized("Add Exclusion"), action: add)
                        .disabled(newPattern == nil)
                }
                .settingsAnchor("ai.excludedSites.add")
            }
        }
    }

    /// The typed site, unless it is not a site or the list has it.
    private var newPattern: AISitePattern? {
        AISitePattern(parsing: newSite).flatMap { settings.excludedSites.contains($0) ? nil : $0 }
    }

    private func add() {
        guard let pattern = newPattern else { return }
        settings.excludedSites.append(pattern)
        newSite = ""
    }

    static func title(of site: AISitePattern) -> String {
        switch site {
        case .fileScheme: return localized("Local Files")
        case .localNetwork: return localized("Local Network and This Mac")
        default: return site.value
        }
    }
}

// MARK: - Model tiers

/// One group per tier with its model and fallbacks. A tier starts empty and lists every connected model; a request that names the tier drops the models that cannot serve it.
struct AIModelTiersPage: View {
    @ObservedObject private var settings = AIService.shared.settings

    var body: some View {
        AISettingsPage(title: localized("Model Tiers"),
                       message: localized("Requests that name a tier use its models. A tier without a model fails; it does not use another tier or Default Model.")) {
            ForEach(AIModelTier.allCases, id: \.self) { tier in
                SettingsGroup(Self.title(of: tier), footer: Self.purpose(of: tier)) {
                    if settings.hasModels {
                        AIRoutePickers(settings: settings, feature: .tier(tier), emptyChoice: localized("None"), slots: .all, title: localized("Model"))
                    } else {
                        AINoModelsNotice()
                    }
                }
                .settingsAnchor("ai.modelTiers.\(tier.rawValue)")
            }
        }
    }

    static func title(of tier: AIModelTier) -> String {
        switch tier {
        case .fast: localized("Fast Tier")
        case .standard: localized("Standard Tier")
        case .deep: localized("Deep Tier")
        }
    }

    static func purpose(of tier: AIModelTier) -> String {
        switch tier {
        case .fast: localized("For quick, frequent tasks where speed and cost matter.")
        case .standard: localized("For everyday tasks that need more care.")
        case .deep: localized("For tasks that need a more capable model and may take longer or cost more.")
        }
    }
}

// MARK: - Diagnostics

/// Test Prompt: its switch, its model and fallbacks, the prompt, Send or Stop, and the reply with its status. The request belongs to this screen, so leaving it stops the request.
struct AIConnectionDiagnosticsPage: View {
    @ObservedObject private var service = AIService.shared
    @ObservedObject private var settings = AIService.shared.settings
    @State private var task: Task<Void, Never>?

    var body: some View {
        AISettingsPage(title: localized("Connection Diagnostics")) {
            if let testPrompt = service.features.first(where: { $0.id == AIFeature.testPrompt.id }) {
                SettingsGroup(localized("Test Prompt"), footer: localized("Try a model and its fallbacks with a prompt of your own.")) {
                    AIFeatureSwitch(feature: testPrompt, settings: settings)
                        .toggleStyle(.switch)
                        .settingsAnchor("ai.connectionDiagnostics.use")
                    if settings.hasModels {
                        AIRoutePickers(settings: settings, feature: testPrompt.id, emptyChoice: AIFeatureText.emptyChoice(for: testPrompt), slots: .all, title: localized("Model"))
                    } else {
                        AINoModelsNotice()
                    }
                }
                SettingsGroup {
                    AITestPromptRows(service: service, settings: settings, task: $task)
                }
                .settingsAnchor("ai.connectionDiagnostics.prompt")
            }
        }
        .onAppear { service.register(.testPrompt) }
        .onDisappear { task?.cancel() }
    }
}

/// Streams a reply to the typed text through the Test Prompt feature, showing the model that answered after any fallback, or the error.
private struct AITestPromptRows: View {
    @ObservedObject var service: AIService
    @ObservedObject var settings: AISettingsStore
    @State private var prompt = localized("Reply with one short sentence.")
    @State private var reply = ""
    @State private var status: String?
    @State private var isError = false
    @Binding var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Prompt", bundle: .module)
            TextField(localized("Prompt"), text: $prompt, axis: .vertical)
                .labelsHidden()
                .lineLimit(1...6)
        }
        HStack {
            Spacer()
            if task != nil {
                Button(localized("Stop")) { task?.cancel() }
            } else {
                Button(localized("Send"), action: send)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !service.isAvailable(AIFeature.testPrompt.id))
            }
        }
        if !reply.isEmpty {
            Text(reply).textSelection(.enabled)
        }
        if let status {
            Text(status).font(.callout).foregroundStyle(isError ? ArchColor.error : ArchColor.secondaryLabel).textSelection(.enabled)
        }
    }

    private func send() {
        reply = ""
        status = nil
        isError = false
        let request = AIRequest(feature: AIFeature.testPrompt.id, messages: [AIMessage(role: .user, parts: [.text(prompt)])], maxOutputTokens: 512)
        task = Task {
            var model: AIModelRef?
            var tokens = ""
            do {
                for try await event in service.stream(request) {
                    switch event {
                    case .waiting(.queued):
                        status = localized("Waiting for a free request slot\u{2026}")
                    case .waiting(.rateLimited(let until)):
                        status = localized("Waiting for the provider\u{2019}s rate limit until \(AppLocale.string(from: until, date: .omitted, time: .standard))\u{2026}")
                    case .started(let ref):
                        model = ref
                        status = localized("Answering: \(settings.title(of: ref))")
                    case .text(let text):
                        reply += text
                    case .usage(let usage):
                        tokens = localized(" \u{00B7} \(usage.inputTokens + usage.cachedInputTokens) input and \(usage.outputTokens) output tokens")
                    case .finished(let reason):
                        let cut = reason == .lengthLimit ? localized(" The reply reached the length limit.") : ""
                        let answerer = model.map(settings.title(of:)) ?? localized("the model")
                        status = localized("Answered by \(answerer)\(tokens).\(cut)")
                    case .toolCall:
                        break
                    }
                }
                if Task.isCancelled { status = localized("Stopped.") }
            } catch AIError.cancelled {
                status = localized("Stopped.")
            } catch {
                status = settings.message(for: error)
                isError = true
            }
            task = nil
        }
    }
}
