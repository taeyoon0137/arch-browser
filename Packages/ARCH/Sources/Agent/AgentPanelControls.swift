import AgentControl
import AI
import SwiftUI

/// Separate native permission and reach menus, shared by drafts and the fixed session header.
struct AgentAccessMenus: View {
    @ObservedObject var service: AgentService
    @Binding var mode: AgentAccessLevel
    @Binding var range: AgentTabRange
    let personaID: UUID
    let spaceID: UUID
    var isPrivate = false
    var isEnabled = true
    var usesAgentsPersona: Binding<Bool>? = nil

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Picker(localized("Mode"), selection: $mode) {
                    ForEach(AgentAccessLevel.allCases, id: \.self) { level in
                        Label(level.localizedTitle, systemImage: Self.symbol(for: level)).tag(level)
                    }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Toggle(localized("Always Run in This Mode"), isOn: Binding(
                    get: { service.settings.hasNewSessionModeDefault && service.newSessionMode == mode },
                    set: { if $0 { service.setNewSessionMode(mode) } else { service.clearNewSessionMode() } }))
                    .disabled(!service.canChangeSettings)
            } label: { AgentMenuLabel(title: mode.localizedTitle) }
            .fixedSize()
            .modifier(AgentButtonHover(fitsLabel: true))
            .agentMenuHitArea()
            .help(localized("Mode"))
            if !isPrivate {
                Text("·").font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
                Menu {
                    Picker(localized("Tabs"), selection: $range) {
                        ForEach(AgentTabRange.allCases, id: \.self) { value in Text(title(for: value)).tag(value) }
                    }.pickerStyle(.inline).labelsHidden()
                    Divider()
                    Toggle(localized("Always Use This Range"), isOn: Binding(
                        get: { service.settings.hasNewSessionTabRangeDefault && service.settings.newSessionTabRange == range },
                        set: { if $0 { service.setNewSessionTabRange(range) } else { service.clearNewSessionTabRange() } }))
                        .disabled(!service.canChangeSettings)
                    if let usesAgentsPersona {
                        Divider()
                        Toggle(localized("Use the Agents Persona"), isOn: usesAgentsPersona)
                    }
                } label: { AgentMenuLabel(title: title(for: range)) }
                .modifier(AgentButtonHover(fitsLabel: true))
                .agentMenuHitArea()
                .help(localized("Tabs"))
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(!isEnabled)
    }

    private func title(for range: AgentTabRange) -> String {
        if usesAgentsPersona?.wrappedValue == true {
            switch range {
            case .space: return service.agentsPersonaPlace
            case .persona: return service.host.personas.first { $0.id == service.settings.agentsPersonaID }?.name ?? localized("Agents")
            case .allPersonas: return localized("All Personas")
            }
        }
        let persona = service.host.personas.first { $0.id == personaID }?.name ?? localized("Persona")
        let space = service.host.spaces(in: personaID).first { $0.id == spaceID }?.name ?? localized("Space")
        switch range {
        case .space: return "\(persona) / \(space)"
        case .persona: return persona
        case .allPersonas: return localized("All Personas")
        }
    }

    static func symbol(for level: AgentAccessLevel) -> String {
        switch level {
        case .readOnly: return "magnifyingglass"
        case .askBeforeActing: return "bubble.left"
        case .actInAgentTabs: return "lock"
        case .alwaysAllow: return "exclamationmark.shield"
        }
    }
}

/// Quiet secondary text, as the panel's earlier mode and model menus were.
struct AgentMenuLabel: View {
    let title: String
    var body: some View {
        Text(title).lineLimit(1).truncationMode(.tail)
            .font(.callout)
        .foregroundStyle(.secondary)
        .padding(AgentMenuHitArea.slop)
        .contentShape(Rectangle())
        .help(title)
    }
}

/// A menu's label carries the slop as padding, so the menu takes clicks around its text; the negative padding outside gives the room back, so the layout keeps the text's size.
struct AgentMenuHitArea: ViewModifier {
    static let slop: CGFloat = 6
    func body(content: Content) -> some View { content.padding(-Self.slop) }
}

extension View {
    func agentMenuHitArea() -> some View { modifier(AgentMenuHitArea()) }
}

/// Model and reasoning are independent hit targets on the existing attachment toolbar.
struct AgentModelControls: View {
    @ObservedObject var service: AgentService
    @ObservedObject private var settings = AIService.shared.settings
    let models: [AIModelRef]
    let model: AIModelRef?
    /// The model the label names when it differs from the menu's choice, as the model that answered a session started on the tool's default.
    var labelModel: AIModelRef? = nil
    let effort: String?
    let chooseModel: (AIModelRef) -> Void
    let chooseEffort: (String?) -> Void
    /// Clears a level the model does not offer without counting as the user's choice; nil leaves the stored level alone, as a session does, whose runner already ignores it.
    var dropEffort: (() -> Void)? = nil
    var isEnabled = true
    @State private var loadedEffort: (source: AgentComposer.EffortSource, levels: [String])?

    private var provider: AIProviderConfiguration? { settings.providers.first { $0.id == model?.provider } }
    private var source: AgentComposer.EffortSource? { .init(model, providers: settings.providers) }
    private var levels: [String] { loadedEffort?.source == source ? loadedEffort?.levels ?? [] : [] }

    /// The level the label shows: the stored one until the model's levels arrive, then only one the model offers.
    private var shownEffort: String? {
        guard let effort else { return nil }
        guard source != nil else { return nil }
        guard let loaded = loadedEffort, loaded.source == source else { return effort }
        return loaded.levels.contains(effort) ? effort : nil
    }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Picker(localized("Model"), selection: Binding(get: { model }, set: { if let value = $0 { chooseModel(value) } })) {
                    ForEach(providerGroups, id: \.provider) { group in
                        Section(group.name) {
                            ForEach(group.models, id: \.self) { ref in
                                Text(AgentModelPresentation.modelName(ref.model)).tag(Optional(ref))
                            }
                        }
                    }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Toggle(localized("Always Use This Model"), isOn: Binding(
                    get: { model != nil && service.settings.newSessionModel == model },
                    set: { service.setNewSessionModel($0 ? model : nil) }))
                    .disabled(!service.canChangeSettings || model == nil)
            } label: {
                HStack(spacing: 4) {
                    // The artwork has clear space around its mark; trimming it from the layout lines the mark up with the paperclip and the text.
                    AgentProviderLogo(provider: provider).padding(.horizontal, -3)
                    Text((labelModel ?? model).map(displayName) ?? localized("Model")).lineLimit(1).truncationMode(.tail)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(AgentMenuHitArea.slop)
                .contentShape(Rectangle())
            }
            .modifier(AgentButtonHover(fitsLabel: true))
            .agentMenuHitArea()
            .accessibilityLabel(localized("Model"))
            .layoutPriority(1)
            Text("·").font(.callout).foregroundStyle(.secondary).accessibilityHidden(true)
            Menu {
                Picker(localized("Effort"), selection: Binding(get: { shownEffort }, set: chooseEffort)) {
                    Text(AgentModelPresentation.effortName(nil)).tag(String?.none)
                    ForEach(levels, id: \.self) { value in
                        Text(AgentModelPresentation.effortName(value)).tag(Optional(value))
                    }
                }.pickerStyle(.inline).labelsHidden()
                Divider()
                Toggle(localized("Always Use This Reasoning Level"), isOn: Binding(
                    get: { service.settings.hasNewSessionEffortDefault && service.settings.newSessionEffort == shownEffort },
                    set: { if $0 { service.setNewSessionEffort(shownEffort) } else { service.clearNewSessionEffort() } }))
                    .disabled(!service.canChangeSettings)
            } label: { AgentMenuLabel(title: AgentModelPresentation.effortName(shownEffort)) }
            .fixedSize()
            .modifier(AgentButtonHover(fitsLabel: true))
            .agentMenuHitArea()
            .accessibilityLabel(localized("Effort"))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .disabled(!isEnabled || models.isEmpty)
        .task(id: source) {
            guard let source else {
                loadedEffort = nil
                if provider != nil, effort != nil { dropEffort?() }
                return
            }
            if source.tool.agent == .codex, source.model.model.isEmpty {
                loadedEffort = (source, [])
                if effort != nil { dropEffort?() }
                return
            }
            let levels = await AIService.shared.agentEffortLevels(for: source.model)
            guard !Task.isCancelled, source == self.source else { return }
            loadedEffort = (source, levels)
            // An empty list can mean the catalog has not come yet, so only a list without the level drops it.
            if let effort, !levels.isEmpty, !levels.contains(effort) { dropEffort?() }
        }
    }

    /// The model's name, or the provider's name for the tool's own default, as the label showed before.
    private func displayName(_ ref: AIModelRef) -> String {
        let providerName = settings.providers.first { $0.id == ref.provider }?.name
        if ref.model.isEmpty, let providerName { return providerName }
        return AgentModelPresentation.modelName(ref.model)
    }

    /// The menu lists each connection's models under its name, in the order the models come.
    private var providerGroups: [(provider: AIProviderID, name: String, models: [AIModelRef])] {
        var groups: [(provider: AIProviderID, name: String, models: [AIModelRef])] = []
        for ref in models {
            if let index = groups.firstIndex(where: { $0.provider == ref.provider }) {
                groups[index].models.append(ref)
            } else {
                groups.append((ref.provider, settings.providers.first { $0.id == ref.provider }?.name ?? localized("Model"), [ref]))
            }
        }
        return groups
    }
}
