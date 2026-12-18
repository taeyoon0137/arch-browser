// Installing one plugin in several Personas: a review's Also Install In section, Install in Other Personas… in an extension's Manage Extension group, and the result each shows in its sheet (`docs/web-store.md`, Several Personas).
// Each Persona gets the same files with the grant approved once. Settings, storage, and secrets stay in each Persona, and the texts say so.
import AI
import ARCHEngine
import Browsing
import Controls
import Plugins
import SwiftUI

/// The other Personas a plugin of `source` can also install in, and how: `BrowserSession.copyPlugin(_:from:to:)`.
@MainActor
struct OtherPersonaInstall {
    let source: Persona.ID
    /// Every other Persona, the Agents Persona among them (`BrowserSession.pluginInstallTargets(besides:)`).
    let candidates: [Persona]
    let hasPlugin: (Persona.ID, String) -> Bool
    let copy: (PluginID, [Persona.ID]) async -> PluginCopyResult
    /// How the texts name a Persona: alone, since a plugin belongs to the whole Persona.
    let name: (Persona.ID) -> String
    /// The Personas that All Personas leaves out, the Agents Persona, which the user checks alone, as sync leaves it out.
    var excludedFromAll: Set<Persona.ID> = []
    /// For the review of a package for one engine: the Personas whose copy of the plugin, by the other package's manifest identifier, that package for the engine can join, and the join (`BrowserSession.copyPluginPackage(_:from:to:)`).
    var forEnginePackage: ((String, EngineKind) -> OtherPersonaInstall)?

    init(source: Persona.ID, candidates: [Persona], hasPlugin: @escaping (Persona.ID, String) -> Bool,
         copy: @escaping (PluginID, [Persona.ID]) async -> PluginCopyResult, name: @escaping (Persona.ID) -> String) {
        self.source = source
        self.candidates = candidates
        self.hasPlugin = hasPlugin
        self.copy = copy
        self.name = name
    }

    init(session: BrowserSession, source: Persona.ID) {
        let name = { [session] (id: Persona.ID) in
            BrowserSession.displayedPlace(ofPersona: id, space: nil, among: session.personas) ?? session.personas.first { $0.id == id }?.name ?? ""
        }
        let excluded = Set(session.personas.map(\.id).filter(session.isAgentsPersona))
        self.init(source: source, candidates: session.pluginInstallTargets(besides: source), hasPlugin: { [session] in session.hasPlugin(withManifestID: $1, in: $0) },
                  copy: { [session] in await session.copyPlugin($0, from: source, to: $1) }, name: name)
        excludedFromAll = excluded
        forEnginePackage = { [session] manifestID, engine in
            var others = OtherPersonaInstall(source: source, candidates: session.pluginPackageTargets(manifestID: manifestID, engine: engine, besides: source), hasPlugin: { _, _ in false },
                                             copy: { [session] in await session.copyPluginPackage($0, from: source, to: $1) }, name: name)
            others.excludedFromAll = excluded
            return others
        }
    }

    /// The candidates that have none of the plugins with `manifestIDs`, which the install can reach.
    func available(for manifestIDs: [String]) -> [Persona] {
        candidates.filter { persona in !manifestIDs.contains { hasPlugin(persona.id, $0) } }
    }

    /// The Personas that All Personas checks: the available ones but those it leaves out.
    func allPersonas(for manifestIDs: [String]) -> [Persona.ID] {
        available(for: manifestIDs).map(\.id).filter { !excludedFromAll.contains($0) }
    }

    /// The chosen Personas in the candidates' order.
    func ordered(_ selection: Set<Persona.ID>) -> [Persona.ID] {
        candidates.map(\.id).filter(selection.contains)
    }
}

/// The Personas to install in: All Personas, with more than one, then a checkbox per Persona. A Persona that has the plugin already shows it, unchecked and disabled.
struct PersonaChecklist: View {
    let others: OtherPersonaInstall
    let manifestIDs: [String]
    @Binding var selection: Set<Persona.ID>

    var body: some View {
        let available = others.available(for: manifestIDs).map(\.id)
        let all = others.allPersonas(for: manifestIDs)
        if all.count > 1 {
            Toggle(isOn: Binding(get: { Set(all).isSubset(of: selection) }, set: { isOn in
                if isOn { selection.formUnion(all) } else { selection.subtract(all) }
            })) {
                Text("All Personas", bundle: .module)
                // All Personas leaves out the Agents Persona, which the user checks alone.
                if available.contains(where: others.excludedFromAll.contains) {
                    Text("The Agents Persona must be selected separately.", bundle: .module)
                }
            }
        }
        ForEach(others.candidates) { persona in
            let has = !available.contains(persona.id)
            Toggle(isOn: Binding(get: { !has && selection.contains(persona.id) }, set: { isOn in
                if isOn { selection.insert(persona.id) } else { selection.remove(persona.id) }
            })) {
                Text(others.name(persona.id))
                if has {
                    Text("Installed Already", bundle: .module)
                }
            }
            .disabled(has)
        }
    }
}

/// A review's Also Install In section, for a new plugin while there are other Personas: unchecked at first, so the review installs in its own Persona only, unless the install started with Personas checked, as for an extension a browser import brings to several.
struct AlsoInstallSection: View {
    let others: OtherPersonaInstall
    let manifestIDs: [String]
    /// Whether the review installs a package for one engine, which joins each checked Persona's copy of the plugin rather than installing a new one.
    var joinsPlugin = false
    @Binding var selection: Set<Persona.ID>

    var body: some View {
        Section {
            PersonaChecklist(others: others, manifestIDs: manifestIDs, selection: $selection)
        } header: {
            Text("Also Install In", bundle: .module)
        } footer: {
            formFootnote(joinsPlugin
                ? localized("Adds this package and its granted access to the matching extension in each selected Persona. Settings and website data stay separate.")
                : localized("Each selected Persona receives the same files and granted access. Settings and website data stay separate."))
        }
    }
}

/// While the copies install.
struct OtherPersonasProgress: View {
    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Installing in the other Personas\u{2026}", bundle: .module)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the copies did, in the sheet that started them: the Personas installed in, those skipped since they had the plugin, and each failure with its reason. Done goes on.
struct OtherPersonasResult: View {
    let result: PluginCopyResult
    let name: (Persona.ID) -> String
    let done: () -> Void

    private func list(_ ids: [Persona.ID]) -> String {
        AppLocale.list(ids.map(name))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Other Personas", bundle: .module)
                .font(.headline)
            if !result.installed.isEmpty {
                Text("Installed in \(list(result.installed)).", bundle: .module)
            }
            if !result.skipped.isEmpty {
                Text("Skipped \(list(result.skipped)), which had it already.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            ForEach(result.failed, id: \.persona) { failure in
                Text("Could not install in \(name(failure.persona)): \(failure.reason)", bundle: .module)
                    .foregroundStyle(ArchColor.error)
            }
            HStack {
                Spacer()
                Button(localized("Done"), action: done)
                    .buttonStyle(.arch(.prominent))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Install in Other Personas… for an installed plugin: the Personas to install in, then the result. Each gets the files installed here with this Persona's grant and on or off choice, not its settings or website data.
struct InstallInPersonasSheet: View {
    let others: OtherPersonaInstall
    let plugin: InstalledPlugin
    /// The manifest identifiers of the plugin and its other version, if any.
    let manifestIDs: [String]
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Set<Persona.ID> = []
    @State private var isInstalling = false
    @State private var result: PluginCopyResult?

    var body: some View {
        Group {
            if let result {
                OtherPersonasResult(result: result, name: others.name) { dismiss() }
            } else if isInstalling {
                OtherPersonasProgress()
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: localized("Install \u{201C}\(plugin.manifest.name)\u{201D} in Other Personas"))
                            .font(.system(size: 17, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                        Text("Each selected Persona receives the same files and granted access. Settings and website data stay separate.", bundle: .module)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding([.horizontal, .top], 20)
                    Form {
                        Section {
                            PersonaChecklist(others: others, manifestIDs: manifestIDs, selection: $selection)
                        }
                    }
                    .settingsForm()
                    .frame(minHeight: 120, idealHeight: 320, maxHeight: ExtensionSheet.maxHeight - 160)
                    HStack {
                        Spacer()
                        Button(localized("Cancel"), role: .cancel) { dismiss() }
                            .keyboardShortcut(.cancelAction)
                        Button(localized("Install")) { install() }
                            .buttonStyle(.arch(.prominent))
                            .keyboardShortcut(.defaultAction)
                            .disabled(others.ordered(selection).isEmpty)
                    }
                    .settingsSheetButtons()
                    .padding([.horizontal, .bottom], 20)
                }
            }
        }
        .frame(width: ExtensionSheet.width)
        .interactiveDismissDisabled(isInstalling)
    }

    private func install() {
        let targets = others.ordered(selection)
        isInstalling = true
        Task {
            result = await others.copy(plugin.id, targets)
            isInstalling = false
        }
    }
}
