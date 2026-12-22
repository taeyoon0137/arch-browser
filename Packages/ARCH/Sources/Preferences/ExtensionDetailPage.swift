// An installed extension's detail screen in Settings ▸ Extensions (`SettingsRoute.extensionDetail`), in its groups' order: Extension (what keeps it from running, Enabled, its summary, version, where it came from, and an update from the Web Store), Settings, Website and Browser Access with Revoke, Private Windows, Agent Access, Apps on This Mac, the missing-engine notice and the folded Engine Packages, and Manage Extension.
// Every control does what Settings did before: the switch turns both packages of a pair on or off, Revoke takes one grant back, and removal asks in a card first. Nothing here adds a grant.
import AI
import AppKit
import ARCHEngine
import Browsing
import Controls
import Extensions
import Plugins
import SwiftUI

struct ExtensionDetailPage: View {
    let session: BrowserSession
    @ObservedObject var plugins: PluginManager
    let personaID: Persona.ID
    /// The lead version of the extension, or the plugin alone.
    let plugin: InstalledPlugin
    /// Review Update… of the plugin or of a package of the pair.
    let reviewUpdate: (PluginID) -> Void
    let installVersion: (InstalledPlugin, EngineKind, PackageSource) -> Void
    /// Install in Other Personas…, whose sheet the list shows.
    let installInOtherPersonas: (InstalledPlugin) -> Void
    /// Why the last install of an engine's package, removal, or separation failed.
    @Binding var failure: String?
    @State private var isConfirmingRemoval = false
    @State private var isJoining = false
    @State private var settingsPage: SettingsPageSheet?
    /// Whether Open Settings… waits for the plugin to start, during which a second click would open a second page.
    @State private var isOpeningSettings = false
    /// The package whose removal the user confirms.
    @State private var removingVersion: InstalledPlugin?
    /// The registered AI features, whose triggers the note on a plugin's models follows, and the providers, without which the note does not show.
    @ObservedObject private var ai = AIService.shared
    @ObservedObject private var aiSettings = AIService.shared.settings

    var body: some View {
        let versions = plugins.versions(of: plugin)
        let isPair = plugin.counterpart != nil
        let missingEngine = plugins.missingEngine(of: plugin.id)
        let joinCandidates = plugins.joinCandidates(of: plugin.id)
        // A plugin that reaches its sites only where the user runs one of its commands runs no page script in a tab before that.
        let reloadable = plugin.isEnabled && plugin.grant.siteAccess == .listedSites && !plugin.manifest.contributions.pageScripts.isEmpty
        let versionEngines = !isPair && plugin.kind == .webExtension ? plugins.versionEngines(of: plugin.id).filter { $0 != missingEngine } : []
        let canJoin = !isPair && plugin.kind == .webExtension && !joinCandidates.isEmpty
        let separable = versions.first { $0.id != plugin.id }.map { $0.manifest.id != plugin.manifest.id } ?? false
        let removable = plugin.origin != .bundled
        let copyable = (plugins.packageForCopy(of: plugin.id) != nil || plugins.pairForCopy(of: plugin.id) != nil) && !session.pluginInstallTargets(besides: personaID).isEmpty
        SettingsPage(title: plugin.manifest.name) {
            SettingsGroup(localized("Extension")) {
                problems(versions: versions)
                Toggle(isOn: Binding(get: { versions.contains(where: \.isEnabled) }, set: { plugins.setEnabled($0, for: plugin.id) })) {
                    Text("Enabled", bundle: .module)
                    if !plugin.manifest.summary.isEmpty {
                        Text(plugin.manifest.summary)
                    }
                }
                LabeledContent(localized("Type"), value: plugin.kind == .webExtension ? localized("Web Extension") : localized("Arch Plugin"))
                if !isPair {
                    LabeledContent(localized("Version"), value: plugin.manifest.version)
                    LabeledContent(localized("Installed From")) {
                        Text(capitalized(origin(of: plugin)))
                            .multilineTextAlignment(.trailing)
                            .textSelection(.enabled)
                    }
                    // Where it runs is worth a line only when it does not run on every engine's tabs.
                    if plugin.engines.count < EngineKind.allCases.count, let note = plugin.enginesNote {
                        Text(note).foregroundStyle(.secondary)
                    }
                } else {
                    LabeledContent(localized("Version"), value: versions.map { version in
                        version.pairEngine.map { localized("\(version.manifest.version) (\($0.displayName))") } ?? version.manifest.version
                    }.joined(separator: ", "))
                }
                ForEach(versions) { version in
                    UpdateRow(webStore: session.webStore, plugins: plugins, plugin: version) { reviewUpdate(version.id) }
                }
            }
            if !plugin.manifest.contributions.settings.isEmpty || (plugin.kind == .script && plugin.manifest.settingsPage != nil) {
                SettingsGroup(localized("Settings")) {
                    ForEach(plugin.manifest.contributions.settings) { setting in
                        PluginSettingRow(plugins: plugins, plugin: plugin.id, setting: setting)
                    }
                    .disabled(!plugin.isEnabled)
                    if plugin.kind == .script, plugin.manifest.settingsPage != nil {
                        LabeledContent(localized("Plugin Settings")) {
                            Button(localized("Open Settings\u{2026}")) {
                                isOpeningSettings = true
                                Task {
                                    defer { isOpeningSettings = false }
                                    if let controller = await plugins.settingsPage(for: plugin.id) { settingsPage = SettingsPageSheet(controller: controller) }
                                }
                            }
                            .disabled(!plugin.isEnabled || isOpeningSettings)
                        }
                    }
                }
            }
            SettingsGroup(localized("Website and Browser Access"), footer: isPair ? localized("Each package has its own access, listed under Engine Packages.") : nil) {
                if !isPair {
                    ExtensionAccessRows(plugins: plugins, plugin: plugin)
                }
            }
            SettingsGroup(localized("Private Windows")) {
                // Off by default. A private window runs the plugin in its own session, with storage that lasts only until the window closes; a web extension runs there on WebKit tabs with its own storage and on Chromium tabs with the Persona's extension storage, unless its manifest keeps it out of private windows, which Chromium follows.
                Toggle(isOn: Binding(get: { plugins.privateWindowPlugins.contains(plugin.id) }, set: { plugins.setAllowsPrivateWindows($0, for: plugin.id) })) {
                    Text("Allow in Private Windows", bundle: .module)
                    Text(PluginPrivateWindowsHelp.text(kind: plugin.kind == .webExtension ? .webExtension : .script,
                                                       refusedOnChromium: (versions.first { $0.pairEngine == .chromium } ?? plugin).manifest.refusesPrivateWindows))
                }
            }
            if plugin.grant.permissions.contains(.agentBrowse), let agents = session.agents {
                SettingsGroup(localized("Agent Access")) {
                    PluginAgentGrantSettings(agents: agents, session: session, plugin: plugin, personaID: personaID)
                }
            }
            if NativeAppGuide.applies(to: versions), let outcomes = session.webExtensions(in: personaID)?.nativeAppOutcomes {
                SettingsGroup(localized("Apps on This Mac")) {
                    NativeAppNotes(links: session.nativeMessagingHosts, outcomes: outcomes, versions: versions)
                }
            }
            if plugin.kind == .webExtension {
                // The missing package's notice and its install menu stay in view above the fold.
                if let missingEngine {
                    SettingsGroup {
                        Text(versionNote(for: plugin, engine: missingEngine))
                            .fixedSize(horizontal: false, vertical: true)
                        HStack {
                            InstallVersionMenu(engine: missingEngine) { installVersion(plugin, missingEngine, $0) }
                            Spacer()
                            Button(localized("Dismiss")) { plugins.dismissVersionNote(of: plugin.id, for: missingEngine) }
                        }
                    }
                }
                SettingsGroup {
                    SettingsDisclosure(id: "extension.\(plugin.id.rawValue).packages", title: localized("Engine Packages")) {
                        if isPair {
                            ForEach(versions) { version in
                                PackageRows(plugins: plugins, version: version) { removingVersion = version }
                            }
                            if separable {
                                Button(localized("Separate Packages")) {
                                    do { try plugins.separate(plugin.id) } catch { failure = error.localizedDescription }
                                }
                            }
                        } else {
                            if let note = plugins.enginesNote(of: plugin.id) {
                                Text(note).foregroundStyle(.secondary)
                            }
                            ForEach(versionEngines, id: \.self) { engine in
                                InstallVersionMenu(engine: engine) { installVersion(plugin, engine, $0) }
                            }
                            if canJoin {
                                Button(localized("Join Packages\u{2026}")) { isJoining = true }
                            }
                        }
                    }
                }
            }
            SettingsGroup(localized("Manage Extension")) {
                if copyable {
                    Button(localized("Install in Other Personas\u{2026}")) { installInOtherPersonas(plugin) }
                }
                if reloadable {
                    Button(localized("Reload Matching Tabs")) { session.reloadTabs(coveredByPageScriptsOf: plugin.id, in: personaID) }
                }
                if removable {
                    Button(localized("Remove Extension\u{2026}"), role: .destructive) { isConfirmingRemoval = true }
                }
                if !aiSettings.providers.isEmpty,
                   let note = plugin.aiNote(isAutomatic: ai.features.first { $0.id == .plugin(plugin.id.rawValue) }?.trigger == .automatic) {
                    Text(note).foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $isJoining) { JoinSheet(plugins: plugins, plugin: plugin, candidates: joinCandidates) }
        .windowCard(isPresented: $isConfirmingRemoval, card: {
            .confirm(title: localized("Remove \u{201C}\(plugin.manifest.name)\u{201D}?"),
                     message: isPair ? localized("Both packages\u{2019} files, storage, and saved secrets in this Persona are deleted.") : localized("Its files, storage, and saved secrets in this Persona are deleted."),
                     action: localized("Remove"), isDestructive: true, symbol: "trash")
        }, onAnswer: { answer in
            if answer?.isAction == true { remove(versions) }
        })
        .windowCard(item: $removingVersion, card: { version in
            .confirm(title: localized("Remove the Package for \(version.pairEngine?.displayName ?? "") of \u{201C}\(plugin.manifest.name)\u{201D}?"),
                     message: localized("Its files, storage, and saved secrets in this Persona are deleted. The other package stays installed."),
                     action: localized("Remove Package"), isDestructive: true, symbol: "trash")
        }, onAnswer: { version, answer in
            if answer?.isAction == true { remove([version.id]) }
        })
        .sheet(item: $settingsPage) { page in
            VStack(spacing: 0) {
                SettingsPageController(controller: page.controller)
                    .frame(width: 480, height: 480)
                HStack {
                    Spacer()
                    Button(localized("Done")) { settingsPage = nil }
                        .buttonStyle(.arch(.prominent))
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20)
                .frame(height: 40)
            }
            .frame(width: 480, height: 520)
            // Escape closes the sheet as Cancel closes the install sheet; Done has Return.
            .onExitCommand { settingsPage = nil }
            .onAppear { (page.controller as? PluginEndingPanel)?.onEnd = { settingsPage = nil } }
            .onDisappear { (page.controller as? PluginEndingPanel)?.onEnd = nil }
        }
    }

    /// What keeps the extension from running, at the top: why it cannot run on this Mac, each package's failures, and why the last install, removal, or separation failed.
    @ViewBuilder private func problems(versions: [InstalledPlugin]) -> some View {
        if let reason = plugin.unavailability {
            ErrorText(reason)
        }
        // A pair shows each package's failures under Engine Packages instead.
        if versions.count < 2 {
            ForEach(versions) { version in
                FailureNotes(plugin: version, scriptFailure: plugins.scriptFailures[version.id])
            }
        }
        if let failure {
            ErrorText(failure)
        }
    }

    /// Removes the packages, the one installed first last, so that a failure leaves the extension in its place.
    private func remove(_ versions: [InstalledPlugin]) {
        remove(versions.filter { $0.id != plugin.id }.map(\.id) + (versions.contains { $0.id == plugin.id } ? [plugin.id] : []))
    }

    private func remove(_ ids: [PluginID]) {
        do {
            for id in ids { try plugins.remove(id) }
        } catch {
            failure = error.localizedDescription
        }
    }

    private func capitalized(_ text: String) -> String {
        text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// One package of a pair under Engine Packages: its engine, version and origin, where it runs or why it does not, its access with Revoke, its failures, and Remove Package….
private struct PackageRows: View {
    @ObservedObject var plugins: PluginManager
    let version: InstalledPlugin
    let remove: () -> Void

    var body: some View {
        LabeledContent {
            Button(localized("Remove Package\u{2026}"), action: remove)
                .accessibilityLabel(localized("Remove the Package for \(version.pairEngine?.displayName ?? "")"))
        } label: {
            Text("Package for \(version.pairEngine?.displayName ?? "")", bundle: .module)
            Text([localized("Version \(version.manifest.version), \(origin(of: version))."), plugins.enginesNote(of: version.id)].compactMap { $0 }.joined(separator: " "))
        }
        ExtensionAccessRows(plugins: plugins, plugin: version)
        FailureNotes(plugin: version, scriptFailure: plugins.scriptFailures[version.id])
    }
}

/// What a package's grant lets it do, in the words of It Can (`PermissionCatalog`): each granted Arch permission with Revoke where Settings offers it (`InstalledPlugin.revocablePermissions`, which keeps `tabs.rename` while `tabs.manage` covers it), the data kinds its AI requests carry, a web extension's other required API permissions, read-only, each granted site with Revoke, three in view and more under All Allowed Websites, and a script plugin's command-only access. A built-in plugin's access has no Revoke.
struct ExtensionAccessRows: View {
    @ObservedObject var plugins: PluginManager
    let plugin: InstalledPlugin

    var body: some View {
        let canRevoke = plugin.origin != .bundled
        let revocable = plugin.revocablePermissions
        let permissions = PluginPermission.allCases.filter(plugin.grant.permissions.contains)
        let declared = DeclaredManifests.of(packageAt: plugin.packageURL, kind: plugin.kind)
        let apiPermissions = plugin.kind == .webExtension ? Self.apiPermissions(of: plugin, declared: declared) : []
        let sites = plugin.grant.sites
        if permissions.isEmpty, apiPermissions.isEmpty, sites.isEmpty {
            Text("None", bundle: .module).foregroundStyle(.secondary)
        }
        ForEach(permissions, id: \.self) { permission in
            let line = Self.line(of: permission, in: plugin)
            LabeledContent {
                if canRevoke, revocable.contains(permission) {
                    Button(localized("Revoke")) { plugins.revoke(permission, from: plugin.id) }
                        .accessibilityLabel(localized("Revoke: \(line.text)"))
                }
            } label: {
                PermissionLineRow(line: line)
            }
            if permission == .ai, plugin.kind != .webExtension {
                ForEach(AIDataKind.allCases.filter(plugin.manifest.aiDataKinds.contains), id: \.self) { kind in
                    PermissionLineRow(line: PermissionLine(id: "ai-data:\(kind.rawValue)", symbol: "sparkles", text: PermissionCatalog.aiDataText(kind)))
                }
            }
        }
        ForEach(apiPermissions) { PermissionLineRow(line: $0) }
        if sites.count > InstalledPlugin.listedSiteLimit {
            // The breadth stays in view, every website included, while the list folds.
            if let brief = MatchPattern.briefAccessSummary(of: sites) { Text(brief) }
            SettingsDisclosure(id: "extension.\(plugin.id.rawValue).sites", title: localized("All Allowed Websites (\(sites.count))")) {
                ForEach(sites, id: \.self) { siteRow($0, canRevoke: canRevoke) }
            }
        } else {
            ForEach(sites, id: \.self) { siteRow($0, canRevoke: canRevoke) }
        }
        if !sites.isEmpty, plugin.grant.siteAccess == .whenInvoked {
            Text("Only in a tab where you use one of its commands, until the tab leaves the website.", bundle: .module)
        }
    }

    private func siteRow(_ site: MatchPattern, canRevoke: Bool) -> some View {
        let line = PermissionCatalog.siteLine(site, kind: plugin.kind)
        return LabeledContent {
            if canRevoke {
                Button(localized("Revoke")) { plugins.revoke(site, from: plugin.id) }
                    .accessibilityLabel(localized("Revoke: \(line.text)"))
            }
        } label: {
            PermissionLineRow(line: line)
        }
    }

    /// A granted Arch permission in It Can's words: a web extension's in those of the API permission it stands for.
    static func line(of permission: PluginPermission, in plugin: InstalledPlugin) -> PermissionLine {
        if plugin.kind == .webExtension, let name = PermissionCatalog.extensionNames[permission] {
            return PermissionCatalog.extensionLine(.init(name: name), prefix: "permission")
        }
        return PermissionLine(id: "permission:\(permission.rawValue)", symbol: PermissionCatalog.symbol(of: permission), text: PermissionCatalog.archText(permission, network: plugin.grant.network),
                              details: permission == .network ? [localized("These requests do not include this Persona\u{2019}s website cookies.")] : [])
    }

    /// A web extension's required API permissions that no Arch permission stands for, which come with the install and have no Revoke: from its `manifest.json` as written, or as Arch read it when that does not read.
    static func apiPermissions(of plugin: InstalledPlugin, declared: DeclaredExtensionManifest?) -> [PermissionLine] {
        let mapped = Set(PermissionCatalog.extensionNames.values)
        let names = declared?.permissions.filter { !DeclaredExtensionManifest.isHostPattern($0.name) && !mapped.contains($0.name) } ?? plugin.manifest.extensionPermissions.map { .init(name: $0) }
        return names.map { PermissionCatalog.extensionLine($0, prefix: "api") }
    }
}

/// A plugin's settings page that Open Settings… shows in a sheet.
private struct SettingsPageSheet: Identifiable {
    let id = UUID()
    let controller: NSViewController
}

/// Hosts a plugin's settings page controller in the SwiftUI sheet.
private struct SettingsPageController: NSViewControllerRepresentable {
    let controller: NSViewController

    func makeNSViewController(context: Context) -> NSViewController { controller }
    func updateNSViewController(_ controller: NSViewController, context: Context) {}
}
