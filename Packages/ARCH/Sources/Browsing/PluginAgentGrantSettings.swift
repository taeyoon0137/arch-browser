// Settings lists each plugin's agent grant and edits its scope, actions, approvals, and duration.
// Broad access is confirmed by the agent service through device-owner authentication.
import Agent
import AgentControl
import Plugins
import SwiftUI

/// Embedded in Settings ▸ Plugins so the grant's text uses the browser's string catalog.
public struct PluginAgentGrantSettings: View {
    @ObservedObject private var agents: AgentService
    @ObservedObject private var session: BrowserSession
    private let plugin: InstalledPlugin
    private let personaID: UUID
    @State private var isEditing = false

    public init(agents: AgentService, session: BrowserSession, plugin: InstalledPlugin, personaID: UUID) {
        self.agents = agents
        self.session = session
        self.plugin = plugin
        self.personaID = personaID
    }

    public var body: some View {
        let grant = agents.pluginGrant(pluginID: plugin.id.rawValue, personaID: personaID)
        LabeledContent {
            HStack {
                Button(localized("Edit Agent Access…")) { isEditing = true }
                    .disabled(!plugin.isEnabled)
                if grant != nil {
                    Button(localized("Revoke")) {
                        agents.revokePluginGrant(pluginID: plugin.id.rawValue, personaID: personaID)
                    }
                }
            }
        } label: {
            Text("Agent Access", bundle: .module)
            if let grant {
                Text(PluginAgentGrantText.summary(grant.choice))
                Text(PluginAgentGrantText.extras(grant.choice))
            } else {
                Text("No active agent grant", bundle: .module)
            }
        }
        .sheet(isPresented: $isEditing) {
            PluginAgentGrantEditor(agents: agents, session: session, plugin: plugin, personaID: personaID,
                                   grant: agents.pluginGrant(pluginID: plugin.id.rawValue, personaID: personaID))
        }
    }
}

/// Each broad choice has its own picker; Save authenticates before the service changes access.
private struct PluginAgentGrantEditor: View {
    @ObservedObject var agents: AgentService
    @ObservedObject var session: BrowserSession
    let plugin: InstalledPlugin
    let personaID: UUID
    @State private var choice: AgentPluginGrantChoice
    @State private var ownSpaceID: UUID
    @State private var isSaving = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(agents: AgentService, session: BrowserSession, plugin: InstalledPlugin, personaID: UUID, grant: AgentPluginGrant?) {
        self.agents = agents
        self.session = session
        self.plugin = plugin
        self.personaID = personaID
        _choice = State(initialValue: grant?.choice ?? AgentPluginGrantChoice())
        _ownSpaceID = State(initialValue: grant?.spaceID ?? session.preferredSpace(in: personaID).id)
    }

    private var allowedPersonas: [Persona] {
        switch choice.persona {
        case .own: return session.personas.filter { $0.id == personaID }
        case .selected(let ids): return session.personas.filter { ids.contains($0.id) }
        case .all: return session.personas
        }
    }

    private var allowedSpaces: [Space] {
        let ids = Set(allowedPersonas.map(\.id))
        return session.spaces.filter { ids.contains($0.resolvedPersonaID) }
    }

    private var selectionProblem: String? {
        guard !allowedPersonas.isEmpty else { return localized("Choose at least one Persona.") }
        switch choice.spaces {
        case .own:
            guard allowedSpaces.contains(where: { $0.id == ownSpaceID }) else {
                return localized("The plugin’s own space must belong to an allowed Persona.")
            }
        case .selected(let ids):
            guard !ids.isEmpty, ids.isSubset(of: Set(allowedSpaces.map(\.id))) else {
                return localized("Choose at least one space in the allowed Personas.")
            }
        case .all:
            guard !allowedSpaces.isEmpty else { return localized("The allowed Personas have no available spaces.") }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Agent Access", bundle: .module).font(.title2.weight(.semibold))
                Text(plugin.manifest.name).foregroundStyle(.secondary)
            }
            Form {
                Section {
                    Picker(localized("Persona scope"), selection: personaSelection) {
                        Text("Plugin’s Persona", bundle: .module).tag(0)
                        Text("Selected Personas", bundle: .module).tag(1)
                        Text("All Personas", bundle: .module).tag(2)
                    }
                    if case .selected = choice.persona {
                        ForEach(session.personas) { persona in
                            Toggle(persona.name, isOn: selectedPersona(persona.id))
                        }
                    }
                    Picker(localized("Space scope"), selection: spaceSelection) {
                        Text("Own Space", bundle: .module).tag(0)
                        Text("Selected Spaces", bundle: .module).tag(1)
                        Text("All Spaces", bundle: .module).tag(2)
                    }
                    if case .own = choice.spaces {
                        Picker(localized("Own Space"), selection: $ownSpaceID) {
                            ForEach(session.spaces.filter { $0.resolvedPersonaID == personaID }) { space in
                                Text(place(space)).tag(space.id)
                            }
                        }
                    } else if case .selected = choice.spaces {
                        ForEach(allowedSpaces) { space in
                            Toggle(place(space), isOn: selectedSpace(space.id))
                        }
                    }
                }
                Section {
                    Picker(localized("Access Level"), selection: $choice.level) {
                        Text("Read Only", bundle: .module).tag(AgentPluginGrantChoice.Level.readOnly)
                        Text("Act in Agent Tabs", bundle: .module).tag(AgentPluginGrantChoice.Level.actInAgentTabs)
                        Text("Act in All Tabs", bundle: .module).tag(AgentPluginGrantChoice.Level.actInAllTabs)
                    }
                    Toggle(localized("Search History"), isOn: $choice.scopes.searchHistory)
                    Toggle(localized("Watch Browser Events"), isOn: $choice.scopes.watchEvents)
                    Toggle(localized("Start AI Tasks"), isOn: $choice.scopes.startTasks)
                }
                Section {
                    Picker(localized("Approvals"), selection: $choice.approvals) {
                        Text("Ask Each Time", bundle: .module).tag(AgentPluginGrantChoice.Approvals.ask)
                        Text("Approve Automatically", bundle: .module).tag(AgentPluginGrantChoice.Approvals.automatic)
                    }
                    Picker(localized("Duration"), selection: $choice.duration) {
                        Text("Once", bundle: .module).tag(AgentPluginGrantChoice.Duration.once)
                        Text("Until Arch Quits", bundle: .module).tag(AgentPluginGrantChoice.Duration.untilQuit)
                        Text("For 1 day", bundle: .module).tag(AgentPluginGrantChoice.Duration.day)
                        Text("Always", bundle: .module).tag(AgentPluginGrantChoice.Duration.always)
                    }
                    if choice.needsAuthentication {
                        Text("All Personas, automatic approvals, and Always require Touch ID or your login password.", bundle: .module)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(isSaving)
            if let problem = failure ?? selectionProblem {
                Text(problem).font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(localized("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(localized("Save"), action: save)
                    .disabled(isSaving || selectionProblem != nil || !plugin.isEnabled)
            }
            .disabled(isSaving)
        }
        .padding(20)
        .frame(width: 540, height: 600)
    }

    private var personaSelection: Binding<Int> {
        Binding(get: {
            switch choice.persona { case .own: return 0; case .selected: return 1; case .all: return 2 }
        }, set: {
            switch $0 { case 1: choice.persona = .selected([personaID]); case 2: choice.persona = .all; default: choice.persona = .own }
            // Remove unavailable selections instead of silently changing them to All Spaces.
            if case .selected(let ids) = choice.spaces { choice.spaces = .selected(ids.intersection(Set(allowedSpaces.map(\.id)))) }
            failure = nil
        })
    }

    private var spaceSelection: Binding<Int> {
        Binding(get: {
            switch choice.spaces { case .own: return 0; case .selected: return 1; case .all: return 2 }
        }, set: {
            switch $0 {
            case 1: choice.spaces = .selected(allowedSpaces.contains(where: { $0.id == ownSpaceID }) ? [ownSpaceID] : [])
            case 2: choice.spaces = .all
            default: choice.spaces = .own
            }
            failure = nil
        })
    }

    private func selectedPersona(_ id: UUID) -> Binding<Bool> {
        Binding(get: { if case .selected(let ids) = choice.persona { return ids.contains(id) }; return false }, set: { selected in
            guard case .selected(var ids) = choice.persona else { return }
            if selected { ids.insert(id) } else { ids.remove(id) }
            choice.persona = .selected(ids)
            if case .selected(let spaces) = choice.spaces { choice.spaces = .selected(spaces.intersection(Set(allowedSpaces.map(\.id)))) }
            failure = nil
        })
    }

    private func selectedSpace(_ id: UUID) -> Binding<Bool> {
        Binding(get: { if case .selected(let ids) = choice.spaces { return ids.contains(id) }; return false }, set: { selected in
            guard case .selected(var ids) = choice.spaces else { return }
            if selected { ids.insert(id) } else { ids.remove(id) }
            choice.spaces = .selected(ids)
            failure = nil
        })
    }

    private func place(_ space: Space) -> String {
        session.displayedPlace(ofPersona: space.resolvedPersonaID, space: space) ?? space.name
    }

    private func save() {
        isSaving = true
        failure = nil
        Task {
            let saved = await agents.setPluginGrant(choice, pluginID: plugin.id.rawValue, name: plugin.manifest.name,
                                                     personaID: personaID, spaceID: ownSpaceID)
            isSaving = false
            if saved { dismiss() } else { failure = agents.pluginGrantProblem ?? localized("Agent access could not be saved.") }
        }
    }
}

private enum PluginAgentGrantText {
    static func summary(_ choice: AgentPluginGrantChoice) -> String {
        let persona: String
        switch choice.persona {
        case .own: persona = localized("Plugin’s Persona")
        case .selected: persona = localized("Selected Personas")
        case .all: persona = localized("All Personas")
        }
        let spaces: String
        switch choice.spaces {
        case .own: spaces = localized("Own Space")
        case .selected: spaces = localized("Selected Spaces")
        case .all: spaces = localized("All Spaces")
        }
        let level: String
        switch choice.level {
        case .readOnly: level = localized("Read Only")
        case .actInAgentTabs: level = localized("Act in Agent Tabs")
        case .actInAllTabs: level = localized("Act in All Tabs")
        }
        return [persona, spaces, level].joined(separator: " · ")
    }

    static func extras(_ choice: AgentPluginGrantChoice) -> String {
        var words = [choice.approvals == .automatic ? localized("Approve Automatically") : localized("Ask Each Time")]
        switch choice.duration {
        case .once: words.append(localized("Once"))
        case .untilQuit: words.append(localized("Until Arch Quits"))
        case .day: words.append(localized("For 1 day"))
        case .always: words.append(localized("Always"))
        }
        if choice.scopes.searchHistory { words.append(localized("Search History")) }
        if choice.scopes.watchEvents { words.append(localized("Watch Browser Events")) }
        if choice.scopes.startTasks { words.append(localized("Start AI Tasks")) }
        return words.joined(separator: " · ")
    }
}

/// Broad grants stay visible even when the plugin has no running call or approval card.
struct PluginFullControlIndicator: View {
    @ObservedObject var agents: AgentService
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    var body: some View {
        let grants = agents.fullControlPluginGrants
        if !grants.isEmpty {
            Menu {
                ForEach(grants) { grant in
                    Section {
                        Text(PluginAgentGrantText.summary(grant.choice))
                        Button(localized("Revoke"), role: .destructive) {
                            agents.revokePluginGrant(pluginID: grant.pluginID, personaID: grant.personaID)
                        }
                    } header: {
                        let persona = agents.host.personas.first { $0.id == grant.personaID }?.name ?? ""
                        let space = agents.host.spaces(in: grant.personaID).first { $0.id == grant.spaceID }?.name ?? ""
                        Text("\(grant.name) — \(persona) / \(space)")
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 18)
                    Text("Full control on", bundle: .module).font(.system(size: 14))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                }
                .padding(.leading, 10)
                .padding(.trailing, 6)
                .frame(height: 36)
                .contentShape(Rectangle())
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(isHovering ? SidebarFill.hover.color(in: colorScheme) : .clear))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .onHover { isHovering = $0 }
            .help(localized("Revoke plugins with automatic approval or access to all Personas."))
            .accessibilityLabel(localized("Full control on"))
        }
    }
}
