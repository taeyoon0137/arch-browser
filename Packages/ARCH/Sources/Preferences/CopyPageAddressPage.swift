// Settings ▸ General ▸ Copy Page Address: the built-in Page Address plugin of one Persona, its switch, its Markdown choice, private windows, and, folded, what it may reach, its version, and where it comes from. Its failures stay in view outside the fold. Settings ▸ Extensions does not list it.
import ARCHEngine
import Browsing
import Controls
import Plugins
import SwiftUI

/// The Persona whose Copy Page Address the screen shows, as Settings ▸ Extensions picks it: the default Persona first, and every Persona of the session to choose from. The choice changes nothing on General's other groups.
struct CopyPageAddressPage: View {
    let session: BrowserSession
    /// The session's Personas. The screen follows only them, not every change of the session.
    @State private var personas: [Persona] = []
    @State private var personaID = Persona.defaultID

    var body: some View {
        SettingsPage(title: localized("Copy Page Address")) {
            if personas.count > 1 {
                SettingsGroup {
                    Picker(selection: $personaID) {
                        ForEach(personas) { Text($0.name).tag($0.id) }
                    } label: {
                        Text(localized("Persona"))
                        Text(localized("These choices apply to every Space in this Persona."))
                    }
                    .settingsAnchor("copyPageAddress.persona")
                }
            }
            // Each Persona's manager is a view of its own, so a failure shown for one Persona does not carry to the next.
            CopyPageAddressSettings(plugins: session.plugins(in: shownPersonaID))
                .id(shownPersonaID)
        }
        .onReceive(session.$personas) { personas = $0 }
    }

    /// The chosen Persona while it exists, else the default one.
    private var shownPersonaID: Persona.ID {
        personas.contains { $0.id == personaID } ? personaID : Persona.defaultID
    }
}

/// The plugin's rows in one Persona's manager.
private struct CopyPageAddressSettings: View {
    @ObservedObject var plugins: PluginManager
    /// Why the last change to the Markdown choice could not be saved.
    @State private var failure: String?

    private static let id = PageAddressPlugin.manifest.id
    /// The manifest's Markdown setting (`PageAddressPlugin`).
    private static let markdownKey = "markdown"

    var body: some View {
        if let plugin = plugins.plugins.first(where: { $0.id == Self.id }) {
            SettingsGroup {
                Toggle(localized("Enable Copy Page Address"), isOn: Binding(get: { plugin.isEnabled }, set: { plugins.setEnabled($0, for: Self.id) }))
                    .settingsAnchor("copyPageAddress.enabled")
                ForEach(plugin.manifest.contributions.settings) { setting in
                    settingRow(setting)
                }
                .disabled(!plugin.isEnabled)
                Toggle(isOn: Binding(get: { plugins.privateWindowPlugins.contains(Self.id) }, set: { plugins.setAllowsPrivateWindows($0, for: Self.id) })) {
                    Text(localized("Allow in Private Windows"))
                    Text(localized("Runs only in the private session opened from this Persona. Its private storage is deleted when that session closes."))
                }
                .settingsAnchor("copyPageAddress.privateWindows")
                failures(of: plugin)
            }
            SettingsGroup {
                SettingsDisclosure(id: "copyPageAddress.information", title: localized("Feature Access and Information")) {
                    LabeledContent(localized("Access")) {
                        let summaries = plugin.browserAccessSummaries
                        Text(summaries.isEmpty ? localized("None") : summaries.joined(separator: "\n"))
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                    .settingsAnchor("copyPageAddress.access")
                    LabeledContent(localized("Version")) {
                        Text(verbatim: plugin.manifest.version).textSelection(.enabled)
                    }
                    .settingsAnchor("copyPageAddress.version")
                    LabeledContent(localized("Source")) {
                        Text(localized("Built into Arch"))
                    }
                    .settingsAnchor("copyPageAddress.source")
                }
            }
        }
    }

    /// The Markdown toggle with its own wording, and any other setting the manifest adds as its title and help say.
    @ViewBuilder private func settingRow(_ setting: PluginSetting) -> some View {
        if case .toggle = setting.kind {
            Toggle(isOn: Binding(get: { plugins.value(of: setting, for: Self.id) == .bool(true) }, set: { write(.bool($0), of: setting) })) {
                if setting.key == Self.markdownKey {
                    Text(localized("Copy as a Markdown Link"))
                    Text(localized("Copies the page title with its address, such as [Arch](https://example.com/)."))
                } else {
                    Text(setting.title)
                    if let help = setting.help { Text(help) }
                }
            }
            .settingsAnchor(setting.key == Self.markdownKey ? "copyPageAddress.markdown" : "copyPageAddress.\(setting.key)")
        }
    }

    /// Why the manager switched the plugin off or cannot run it, why it could not start on an engine, its last script failure, why the plugin list could not be saved with Try Again, and why the last setting change failed.
    @ViewBuilder private func failures(of plugin: InstalledPlugin) -> some View {
        let lines = [plugin.unavailability, plugin.failure, plugin.isEnabled ? plugins.scriptFailures[Self.id] : nil]
            + (plugin.isEnabled ? EngineKind.allCases.map { plugin.engineFailures[$0] } : []) + [failure]
        ForEach(Array(lines.compactMap { $0 }.enumerated()), id: \.offset) { line in
            Text(line.element)
                .font(.callout)
                .foregroundStyle(ArchColor.error)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let listFailure = plugins.listWriteFailure {
            VStack(alignment: .leading, spacing: 4) {
                Text(listFailure)
                    .font(.callout)
                    .foregroundStyle(ArchColor.error)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Button(localized("Try Again")) { plugins.writeListAgain() }
            }
        }
    }

    private func write(_ value: PluginValue, of setting: PluginSetting) {
        do {
            try plugins.setValue(value, of: setting, for: Self.id)
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}
