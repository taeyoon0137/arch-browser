// Settings ▸ Extensions shows each Persona's plugins and web extensions: Add Extension (Install from Web Store Link…, which stages an extension through its store sheet; Install from File…, which stages a folder, `.zip`, or `.crx` for review; and Create a Feature with AI… while a provider can write a plugin), Web Store Updates for Personas with store extensions, which the page checks once per Persona per run and whose time or failure it shows, and a failed `plugins.json` write with its reason and Try Again.
// The synced installs this Mac lacks wait in a group of their own. Each installed extension has a row with its Enabled switch that opens its detail screen (`ExtensionDetailPage`), where its settings, access with Revoke, private windows, agent access, native apps, engine packages, and removal live. Two web extension packages of one extension share one row and one detail screen.
// Requests from tabs and windows (`PluginsRequests`) wait while a sheet, an open panel, a staging, or a copy is under way, and never replace an install in progress or its Persona.
import AI
import AppKit
import ARCHEngine
import Browsing
import Combine
import Controls
import Extensions
import Plugins
import SwiftUI
import UniformTypeIdentifiers

/// A request to Settings ▸ Extensions from a tab or a window, which the Settings window sets: the open panel for a plugin's version for an engine, from the site settings popover, or the store sheet started for an extension, from a store page or the palette. The review names the Persona with `space`, the tab's or the window's (Persona rule 7 in `docs/windows-personas.md`).
struct PluginsRequest: Equatable {
    /// What the request asks Settings ▸ Extensions to show.
    enum Action: Equatable {
        case installVersion(PluginID, EngineKind)
        case installFromWebStore(String)
    }

    let persona: Persona.ID
    let space: Space.ID?
    let action: Action
    /// The other Personas that the review checks under Also Install In, as for an extension a browser import brings to several.
    var alsoIn: [Persona.ID] = []
}

/// The request Settings ▸ Extensions has yet to answer, which the Settings window sets, the requests waiting behind it, and the one whose sheet shows.
@MainActor
final class PluginsRequests: ObservableObject {
    static let shared = PluginsRequests()
    @Published private(set) var pending: PluginsRequest?
    /// Requests that wait for `pending` to be answered, oldest first, such as the store sheets for the extensions a browser import brings: each becomes `pending` as the one before it is answered, and its list answers it once the sheet before it has closed.
    @Published private(set) var queued: [PluginsRequest] = []
    /// The request whose sheet or open panel a list shows, from when the list starts answering it until the list is no longer busy. While it is set the section shows no other Persona, so that the next request does not replace the list before its sheet counts as busy.
    @Published private(set) var answering: PluginsRequest?
    /// Whether `answering` came from the waiting requests rather than from the user, which lets its sheet skip the rest.
    private(set) var answeringIsQueued = false
    /// The requests the user started that have not been answered yet, pending or put back behind another, which Skip Remaining and closing the Settings window keep.
    private var started: [PluginsRequest] = []
    private var personasSubscription: AnyCancellable?

    /// Drops the requests for Personas that `personas` no longer lists, whether or not Settings shows.
    func follow(_ personas: some Publisher<[Persona], Never>) {
        personasSubscription = personas.sink { [weak self] in self?.dropRequests(keeping: Set($0.map(\.id))) }
    }

    /// Adds `requests` after the ones waiting, leaving out any already pending, shown, or waiting, and makes the first `pending` when none is.
    func enqueue(_ requests: [PluginsRequest]) {
        for request in requests where !isKnown(request) { queued.append(request) }
        if pending == nil { takeNext() }
    }

    /// Ends the pending request as its list answers it, and makes the next waiting one pending.
    func takeNext() {
        pending = queued.isEmpty ? nil : queued.removeFirst()
    }

    /// Starts answering `request`, the pending one, after its list has set up its sheet or open panel: marks it shown, then makes the next waiting one pending.
    func beginAnswering(_ request: PluginsRequest) {
        answeringIsQueued = !started.contains(request)
        started.removeAll { $0 == request }
        answering = request
        takeNext()
    }

    /// Drops `request`, the pending one, which its list cannot answer, as a version request whose plugin is gone, and makes the next waiting one pending. A request the user started is no longer kept.
    func abandon(_ request: PluginsRequest) {
        started.removeAll { $0 == request }
        if pending == request { takeNext() }
    }

    /// Ends the answer that `beginAnswering` started, once its list is no longer busy.
    func endAnswering() {
        answeringIsQueued = false
        answering = nil
    }

    /// Makes `request`, which the user just started, pending at once. A request it displaces goes back to the front of the waiting ones, so that it still comes after, and one the user started stays the user's. The same request already shown or pending is not asked again, and one waiting moves up instead of showing twice.
    func request(_ request: PluginsRequest) {
        guard request != answering, request != pending else { return }
        queued.removeAll { $0 == request }
        if let displaced = pending { queued.insert(displaced, at: 0) }
        if !started.contains(request) { started.append(request) }
        pending = request
    }

    /// The waiting requests that Skip Remaining drops: those not started by the user, the pending one among them.
    var skippableCount: Int {
        ([pending].compactMap { $0 } + queued).filter { !started.contains($0) }.count
    }

    /// Drops the waiting requests that the user did not start, pending or queued, for Skip Remaining in a sheet that a waiting request opened and when the Settings window closes. Each store request dropped reports its end, as its sheet's close would.
    func skipQueued() {
        drop { !started.contains($0) }
    }

    /// Drops the requests for Personas that are gone, waiting or pending, and makes the next waiting one pending in place of a dropped one. Each store request dropped reports its end.
    func dropRequests(keeping personas: Set<Persona.ID>) {
        drop { !personas.contains($0.persona) }
    }

    private func drop(where shouldDrop: (PluginsRequest) -> Bool) {
        // Decided once for every request, before any list changes, since the predicate may read those lists.
        let dropped = ([pending].compactMap { $0 } + queued).filter(shouldDrop)
        let goneStarted = started.filter(shouldDrop)
        guard !dropped.isEmpty || !goneStarted.isEmpty else { return }
        queued.removeAll { dropped.contains($0) }
        started.removeAll { goneStarted.contains($0) }
        if let pending, dropped.contains(pending) { takeNext() }
        for request in dropped { Self.reportEnd(of: request) }
    }

    /// Posts `BrowserSession.webStoreInstallDidEndNotification` for a store request that ends without its sheet, so that those waiting for it, as onboarding's copies to other Personas, stop waiting.
    static func reportEnd(of request: PluginsRequest) {
        guard case let .installFromWebStore(id) = request.action else { return }
        NotificationCenter.default.post(name: BrowserSession.webStoreInstallDidEndNotification, object: nil, userInfo: ["storeID": id, "persona": request.persona])
    }

    private func isKnown(_ request: PluginsRequest) -> Bool {
        request == answering || request == pending || queued.contains(request)
    }
}

/// What keeps a plugin list busy, so that a request waits and the section shows no other Persona: a review or store sheet, Create a Feature with AI…, an open panel or its staging, a store sheet that a request started until its close is reported, and Install in Other Personas….
struct PluginListActivity {
    var showsSheet = false
    var isComposing = false
    var isChoosing = false
    var awaitsStoreClose = false
    var installsElsewhere = false

    var isBusy: Bool { showsSheet || isComposing || isChoosing || awaitsStoreClose || installsElsewhere }
}

/// Settings ▸ Extensions: with two or more Personas, a picker chooses whose extensions the page shows, then Add Extensions, the synced installs waiting for this Mac, one row per installed extension that opens its detail screen, and Installation and Redirect Access. A detail screen (`SettingsRoute.extensionDetail`) shows in the same list, so that its sheets and the requests it answers stay while the user goes back and forth.
struct PluginsSection: View {
    let session: BrowserSession
    /// The detail screen opened in the section, if any.
    let route: SettingsRoute?
    /// The session's Personas. The section follows only them, not every change of the session.
    @State private var personas: [Persona] = []
    @State private var personaID = Persona.defaultID
    /// Whether the shown list is busy (`PluginList.isBusy`), which a request for another Persona waits for.
    @State private var listIsBusy = false
    /// Ask for Touch ID Before Broad Plugin Access, off by default (`PluginInstallTouchID`).
    @AppStorage(PluginInstallTouchID.key) private var asksForTouchID = false
    /// Redirects to Follow for plugins' network requests, 20 by default and 0 for no limit (`PluginRedirectSetting`).
    @AppStorage(PluginRedirectSetting.key) private var redirects = PluginRedirectSetting.defaultValue
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        // Each Persona's list is a view of its own, so that a review sheet open while the user deletes its Persona closes instead of installing into the Persona shown next.
        PluginList(session: session, plugins: session.plugins(in: shownPersonaID), personaID: shownPersonaID, route: route, listIsBusy: $listIsBusy,
                   personaGroup: AnyView(personaGroup), accessGroup: AnyView(accessGroup))
            .id(shownPersonaID)
            // An extension's screen belongs to the Persona it opened in; another Persona's copy shares its identifier.
            .onChange(of: shownPersonaID) { if case .extensionDetail? = route { model.back() } }
            .onReceive(session.$personas) { personas = $0 }
            // The publishers send a value before the model holds it.
            .onReceive(PluginsRequests.shared.$pending) { showPersona(of: $0, answering: PluginsRequests.shared.answering) }
            .onReceive(PluginsRequests.shared.$answering) { showPersona(of: PluginsRequests.shared.pending, answering: $0) }
            .onChange(of: listIsBusy) { showPersona(of: PluginsRequests.shared.pending, answering: PluginsRequests.shared.answering) }
    }

    /// The Persona whose extensions the page shows, with two or more.
    @ViewBuilder private var personaGroup: some View {
        if personas.count > 1 {
            SettingsGroup(localized("Persona"), footer: localized("These extensions and settings apply to every Space in this Persona.")) {
                Picker(localized("Persona"), selection: $personaID) {
                    ForEach(personas) { Text($0.name).tag($0.id) }
                }
                .settingsAnchor("extensions.persona")
            }
        }
    }

    /// Installation and Redirect Access, at the page's foot.
    private var accessGroup: some View {
        SettingsGroup(localized("Installation and Redirect Access")) {
            Toggle(isOn: $asksForTouchID) {
                Text("Ask for Touch ID Before Broad Plugin Access", bundle: .module)
                Text("Applies when manually installing a plugin that requests every website or messaging with apps on this Mac.", bundle: .module)
            }
            .settingsAnchors(SettingsIndex.accessAnchors)
            SettingsDisclosure(id: "extensions.redirects.fold", title: localized("Redirects for Plugin Network Requests")) {
                Stepper(value: $redirects, in: 0...1_000) {
                    Text("Redirects to Follow: \(redirects == 0 ? localized("No limit") : String(redirects))", bundle: .module)
                    Text("For plugins' own network requests. 0 means no limit.", bundle: .module)
                }
                .settingsAnchor("extensions.redirects")
            }
        }
    }

    /// Shows the Persona of a request for another one, whose list then answers it, once no list answers a request and the shown list is not busy, so that switching lists closes none of its sheets. A detail screen of the Persona shown before goes back to the page.
    private func showPersona(of request: PluginsRequest?, answering: PluginsRequest?) {
        guard let request, answering == nil, request.persona != personaID, !listIsBusy, session.personas.contains(where: { $0.id == request.persona }) else { return }
        personaID = request.persona
        if route != nil { model.path.removeAll() }
    }

    /// The chosen Persona while it exists, else the default one.
    private var shownPersonaID: Persona.ID {
        personas.contains { $0.id == personaID } ? personaID : Persona.defaultID
    }
}

/// One Persona's page, or the detail screen of one of its extensions: Add Extensions with Check for Updates while the Persona has store installs, why the list could not be saved and Try Again while `plugins.json` lacks changes of the run, the synced installs waiting for this Mac, and one row per extension, in the order the manager registered them, a pair once at the place of its version installed first. The list owns the install sheets and answers the requests for its Persona.
private struct PluginList: View {
    let session: BrowserSession
    @ObservedObject var plugins: PluginManager
    let personaID: Persona.ID
    let route: SettingsRoute?
    /// The section's copy of `isBusy`.
    @Binding var listIsBusy: Bool
    let personaGroup: AnyView
    let accessGroup: AnyView
    /// The providers and routes, which decide whether AI can write plugins.
    @ObservedObject private var aiSettings = AIService.shared.settings
    @EnvironmentObject private var model: SettingsModel
    /// The install sheet: a staged package's review, or the store sheet.
    @State private var sheet: InstallSheet?
    /// The extension identifier of the store sheet a request started, which its close reports.
    @State private var requestedStoreID: String?
    /// Whether the sheet of Create a Feature with AI shows.
    @State private var isComposing = false
    /// Whether an open panel shows or the package it chose is staging, whose review would replace a sheet shown meanwhile.
    @State private var isChoosing = false
    /// Why the last chosen folder or archive could not be staged.
    @State private var failure: String?
    /// Why the last install, removal, or separation on the detail screen failed. The list keeps it, since a request from a tab opens the screen and starts its install.
    @State private var detailFailure: String?

    /// Whether a sheet of the list shows, or an open panel or its staging is under way, which a request waits for.
    /// A store sheet that a request started counts until its close is reported, so that the next request's sheet does not take the identifier that the close reports.
    private var isBusy: Bool {
        PluginListActivity(showsSheet: sheet != nil, isComposing: isComposing, isChoosing: isChoosing, awaitsStoreClose: requestedStoreID != nil,
                           installsElsewhere: installingElsewhere != nil).isBusy
    }
    /// The plugin whose Install in Other Personas… sheet shows, which keeps the list busy like its other sheets.
    @State private var installingElsewhere: InstalledPlugin?

    /// How the install sheet starts, with the sentence of its review that names the Persona and the other Personas checked under Also Install In.
    private struct InstallSheet: Identifiable {
        let id = UUID()
        let start: PluginInstallSheet.Start
        let personaSentence: String?
        var alsoIn: [Persona.ID] = []
    }

    var body: some View {
        // One container, so that the sheets and the request handling stay while the page and a detail screen take turns.
        VStack(spacing: 0) {
            if case let .extensionDetail(id)? = route {
                if let plugin = PluginID(rawValue: id).flatMap(plugins.leadVersion(of:)) {
                    ExtensionDetailPage(session: session, plugins: plugins, personaID: personaID, plugin: plugin, reviewUpdate: reviewUpdate(of:),
                                        installVersion: { installVersion(of: $0, for: $1, from: $2, space: nil) }, installInOtherPersonas: { installingElsewhere = $0 },
                                        failure: $detailFailure)
                        .id(plugin.id)
                } else {
                    // The extension went, as when it was removed: back to the page.
                    Color.clear.onAppear { model.back() }
                }
            } else {
                page
            }
        }
        .sheet(isPresented: $isComposing) {
            PluginComposerSheet(plugins: plugins, personaSentence: PluginInstallSheet.personaSentence(persona: personaID, space: nil, among: session.personas))
        }
        .sheet(item: $installingElsewhere) { plugin in
            InstallInPersonasSheet(others: OtherPersonaInstall(session: session, source: personaID), plugin: plugin,
                                   manifestIDs: ([plugin] + plugins.plugins.filter { $0.id == plugin.counterpart }).map(\.manifest.id.rawValue))
        }
        .sheet(item: $sheet, onDismiss: endStoreRequest) { sheet in
            PluginInstallSheet(plugins: plugins, start: sheet.start, personaSentence: sheet.personaSentence, webStore: session.webStore,
                               others: OtherPersonaInstall(session: session, source: personaID), alsoIn: sheet.alsoIn)
                .safeAreaInset(edge: .bottom, spacing: 0) { SkipQueuedRow(requests: PluginsRequests.shared) }
        }
        // Each Persona's list is a view of its own, so this runs as the section first shows the Persona, which the installer checks once in the run. The installer records the outcome, which `UpdateCheckRow` shows.
        .onAppear {
            Task { try? await session.webStore.checkForUpdates(in: plugins, onlyOncePerRun: true) }
        }
        // A request waits while the list is busy. The publisher sends a request before `pending` holds it.
        .onReceive(PluginsRequests.shared.$pending) { answer($0) }
        .onChange(of: isBusy, initial: true) { listIsBusy = $1 }
        .onChange(of: route) { detailFailure = nil }
        .onChange(of: isBusy) {
            if !isBusy, PluginsRequests.shared.answering?.persona == personaID { PluginsRequests.shared.endAnswering() }
            answer(PluginsRequests.shared.pending)
        }
        // A list that goes away with its Persona answers nothing more. Its store sheet may close without `onDisappear`'s `onDismiss`, so the close is reported here.
        .onDisappear {
            if PluginsRequests.shared.answering?.persona == personaID { PluginsRequests.shared.endAnswering() }
            if requestedStoreID != nil { endStoreRequest() }
        }
    }

    /// The section's page.
    private var page: some View {
        // The built-in Page Address lives in Settings ▸ General ▸ Sharing.
        let installed = plugins.plugins.filter { plugins.leadVersion(of: $0.id)?.id == $0.id && $0.id != PageAddressPlugin.manifest.id }
        return SettingsPage(title: localized("Extensions"), message: localized("Add extensions and custom features to Arch.")) {
            personaGroup
            SettingsGroup(localized("Add Extensions")) {
                LabeledContent {
                    Menu(localized("Add Extension")) {
                        Button(localized("Install from Web Store Link\u{2026}")) { showSheet(.webStore(WebStoreStart()), space: nil) }
                        Button(localized("Install from File\u{2026}"), action: choosePackage)
                        if AIService.shared.isAvailable(.pluginComposer) {
                            Divider()
                            Button(localized("Create a Feature with AI\u{2026}")) { isComposing = true }
                        }
                    }
                    .fixedSize()
                } label: {
                    // The menu names the action, so the label says where an extension can come from.
                    Text(localized("From the Web Store, a file, or AI"))
                }
                .settingsAnchors(SettingsIndex.addAnchors)
                if WebStoreInstaller.hasStoreInstalls(among: plugins.plugins) {
                    UpdateCheckRow(webStore: session.webStore, plugins: plugins)
                        .settingsAnchors(SettingsIndex.updateAnchors)
                }
                if let failure {
                    ErrorText(failure)
                }
                if let listFailure = plugins.listWriteFailure {
                    LabeledContent {
                        Button(localized("Try Again")) { plugins.writeListAgain() }
                    } label: {
                        ErrorText(listFailure)
                    }
                }
            }
            if !plugins.pendingSyncItems.isEmpty {
                SettingsGroup(localized("Waiting to Install on This Mac")) {
                    ForEach(plugins.pendingSyncItems) { item in
                        SyncedPluginRow(session: session, sync: session.pluginSync, plugins: plugins, item: item,
                                        isBusy: isBusy, choosePackage: { choosePackage(for: item) })
                            .settingsAnchors(item.id == plugins.pendingSyncItems.first?.id ? ["extensions.waiting"] : [])
                    }
                }
            }
            if !installed.isEmpty {
                SettingsGroup(localized("Installed Extensions")) {
                    ForEach(installed) { plugin in
                        InstalledExtensionRow(plugins: plugins, webStore: session.webStore, plugin: plugin)
                            .settingsAnchors(plugin.id == installed.first?.id ? SettingsIndex.installedAnchors : [])
                    }
                }
            }
            accessGroup
        }
    }

    /// Answers a pending request for this Persona once the list is not busy: the version's open panel on its extension's detail screen, or the store sheet started for its extension.
    private func answer(_ request: PluginsRequest?) {
        guard let request, request.persona == personaID, !isBusy else { return }
        // After the window shows the section, and outside the request's own publishing.
        DispatchQueue.main.async {
            guard PluginsRequests.shared.pending == request, !isBusy else { return }
            // The sheet or open panel is set up first, so that the list counts as busy before the next request becomes pending.
            switch request.action {
            case let .installVersion(id, engine):
                guard let plugin = plugins.leadVersion(of: id) else { return PluginsRequests.shared.abandon(request) }
                model.path = [.extensionDetail(plugin.id.rawValue)]
                installVersion(of: plugin, for: engine, from: .file, space: request.space)
            case let .installFromWebStore(id):
                showSheet(.webStore(WebStoreStart(text: id, startsAtOnce: true)), space: request.space, alsoIn: request.alsoIn)
                requestedStoreID = id
            }
            PluginsRequests.shared.beginAnswering(request)
        }
    }

    /// Reports that the store sheet a request started closed, whether it installed the extension or not.
    private func endStoreRequest() {
        guard let id = requestedStoreID else { return }
        requestedStoreID = nil
        NotificationCenter.default.post(name: BrowserSession.webStoreInstallDidEndNotification, object: nil, userInfo: ["storeID": id, "persona": personaID])
    }

    /// Shows the install sheet, whose review names the Persona with `space`, the tab's or the window's for a request, or alone for a start in this section.
    private func showSheet(_ start: PluginInstallSheet.Start, space: Space.ID?, alsoIn: [Persona.ID] = []) {
        let space = space.flatMap { id in session.spaces.first { $0.id == id } }
        sheet = InstallSheet(start: start, personaSentence: PluginInstallSheet.personaSentence(persona: personaID, space: space, among: session.personas), alsoIn: alsoIn)
        failure = nil
    }

    /// Review Update…: the store sheet downloads the update that the last check found and puts its review in its place.
    private func reviewUpdate(of plugin: PluginID) {
        showSheet(.webStore(WebStoreStart(update: plugin, startsAtOnce: true)), space: nil)
    }

    /// Install Package for <Engine>…: asks for the package with an open panel on the Settings window, or in the store sheet, then reviews it as the plugin's version for the engine.
    private func installVersion(of plugin: InstalledPlugin, for engine: EngineKind, from source: PackageSource, space: Space.ID?) {
        detailFailure = nil
        guard source == .file else { return showSheet(.webStore(WebStoreStart(versionOf: plugin.id, engine: engine)), space: space) }
        let screen = model.path
        isChoosing = true
        chooseVersionPackage(of: plugin, for: engine, in: plugins, over: PreferencesWindowController.shared.window) { result in
            switch result {
            case let .success(package)?:
                showSheet(.review(PluginReview(package: package, versionOf: plugin.id, engine: engine)), space: space)
            case let .failure(error)?:
                // The user may have left the extension's screen while its package was checked. The list then says why.
                if model.path == screen { detailFailure = error.localizedDescription } else { failure = error.localizedDescription }
            case nil:
                break
            }
            isChoosing = false
        }
    }

    /// Asks for a package with an open panel on the Settings window, then stages it for the review sheet.
    private func choosePackage() {
        choosePackage(for: nil)
    }

    private func choosePackage(for syncedItem: PluginSyncItem?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.folder, .zip, PluginPackage.crxType]
        panel.prompt = localized("Review")
        isChoosing = true
        let finish = { (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else {
                isChoosing = false
                return
            }
            Task {
                do {
                    let package: PluginPackage
                    switch syncedItem?.source {
                    case .webStore(let identifier): package = try await plugins.stage(url, origin: .webStore(identifier))
                    case .url(let source): package = try await plugins.stage(url, origin: .file(source))
                    case nil: package = try await plugins.stage(url)
                    }
                    if let syncedItem {
                        defer { plugins.discard(package) }
                        try plugins.installSynced(package, for: syncedItem)
                    } else {
                        showSheet(.review(PluginReview(package: package)), space: nil)
                    }
                } catch {
                    failure = error.localizedDescription
                }
                isChoosing = false
            }
        }
        if let window = PreferencesWindowController.shared.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}

extension View {
    /// Marks the row with several anchors, for search entries that all lead to it, such as the items of a menu: each anchor is a clear layer behind the row, which the page scrolls to and outlines.
    func settingsAnchors(_ ids: [String]) -> some View {
        background {
            ZStack {
                ForEach(ids, id: \.self) { Color.clear.settingsAnchor($0) }
            }
        }
    }
}

/// An error's own words, in red, selectable, never cut.
struct ErrorText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .foregroundStyle(ArchColor.error)
            .textSelection(.enabled)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// An installed extension's row: its icon, name, summary in up to two lines, what keeps it from running or that an update waits, and its Enabled switch, which for a pair turns both packages on or off. The rest of the row opens its detail screen.
private struct InstalledExtensionRow: View {
    @ObservedObject var plugins: PluginManager
    @ObservedObject var webStore: WebStoreInstaller
    let plugin: InstalledPlugin
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        let versions = plugins.versions(of: plugin)
        let status = Self.status(of: versions, plugins: plugins, webStore: webStore)
        HStack(spacing: 10) {
            Button { model.push(.extensionDetail(plugin.id.rawValue)) } label: {
                HStack(spacing: 10) {
                    PackageIcon(root: plugin.packageURL, installedAt: plugin.installedAt, size: 32)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plugin.manifest.name).foregroundStyle(.primary)
                        if !plugin.manifest.summary.isEmpty {
                            Text(plugin.manifest.summary)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if !status.isEmpty {
                            Text(status.joined(separator: " \u{00B7} "))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.archPlain)
            .accessibilityLabel(plugin.manifest.name)
            .accessibilityHint(localized("Opens the extension\u{2019}s settings"))
            Toggle(localized("Enabled"), isOn: Binding(get: { versions.contains(where: \.isEnabled) }, set: { plugins.setEnabled($0, for: plugin.id) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel(localized("Enable \u{201C}\(plugin.manifest.name)\u{201D}"))
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    /// What the row says beside the name: Off, why it cannot run here, that it could not start, and that an update is available.
    static func status(of versions: [InstalledPlugin], plugins: PluginManager, webStore: WebStoreInstaller) -> [String] {
        var status: [String] = []
        if !versions.contains(where: \.isEnabled) { status.append(localized("Off")) }
        if versions.contains(where: { $0.unavailability != nil }) { status.append(localized("Unavailable on This Mac")) }
        // As the failure notes, which show only while the extension is on.
        if versions.contains(where: { $0.isEnabled && ($0.failure != nil || plugins.scriptFailures[$0.id] != nil || !$0.engineFailures.isEmpty) }) { status.append(localized("Could Not Start")) }
        if versions.contains(where: { webStore.update(of: $0, in: plugins) != nil }) { status.append(localized("Update Available")) }
        return status
    }
}

extension PluginManager {
    /// A pair's packages in the order of `EngineKind`, or the plugin alone.
    func versions(of plugin: InstalledPlugin) -> [InstalledPlugin] {
        guard let counterpart = plugin.counterpart.flatMap({ id in plugins.first { $0.id == id } }) else { return [plugin] }
        let order = { (plugin: InstalledPlugin) in plugin.pairEngine.flatMap { EngineKind.allCases.firstIndex(of: $0) } ?? -1 }
        return [plugin, counterpart].sorted { order($0) < order($1) }
    }
}

/// A synced install whose package is absent on this Mac.
private struct SyncedPluginRow: View {
    let session: BrowserSession
    @ObservedObject var sync: PluginSyncCoordinator
    @ObservedObject var plugins: PluginManager
    let item: PluginSyncItem
    let isBusy: Bool
    let choosePackage: () -> Void
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent {
                if sync.installing[plugins.persona]?.contains(item.id) == true {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Installing synced extension\u{2026}", bundle: .module).foregroundStyle(.secondary)
                    }
                } else {
                    HStack {
                        Button(localized("Install on This Mac"), action: choosePackage).disabled(isBusy)
                        if item.source != nil {
                            Button(localized("Retry Installation")) { session.retryPluginSync(item, in: plugins.persona) }
                                .disabled(!sync.isActive)
                        }
                    }
                }
            } label: {
                Text(item.name)
                if let engine = item.engine.flatMap(EngineKind.init(rawValue:)) {
                    Text(engine.displayName).foregroundStyle(.secondary)
                }
            }
            Button(localized("Remove from Synced Extensions"), role: .destructive) {
                do { try plugins.applySyncItems([], deleting: [item.id]) }
                catch { failure = error.localizedDescription }
            }
            if let message = failure ?? sync.failures[plugins.persona]?[item.id] {
                ErrorText(message)
            }
        }
    }
}

/// Check for Updates, with when the Persona's store installs were last checked in this run or why the check failed.
struct UpdateCheckRow: View {
    @ObservedObject var webStore: WebStoreInstaller
    let plugins: PluginManager

    var body: some View {
        let check = webStore.updateChecks[plugins.persona]
        LabeledContent {
            Button(localized("Check for Updates")) {
                // The installer records a failure, which the row shows.
                Task { try? await webStore.checkForUpdates(in: plugins, onlyOncePerRun: false) }
            }
            .disabled(check == .checking)
        } label: {
            Text("Web Store Updates", bundle: .module)
            switch check {
            case .checking:
                Text("Checking for updates\u{2026}", bundle: .module)
            case let .checked(date):
                Text(Self.lastChecked(date))
            case let .failed(message):
                ErrorText(message)
            case nil:
                EmptyView()
            }
        }
    }

    /// "Last checked at 10:42.", with the date for a check on another day, as a run can span days.
    private static func lastChecked(_ date: Date) -> String {
        guard Calendar.current.isDateInToday(date) else { return localized("Last checked on \(AppLocale.string(from: date, date: .abbreviated, time: .shortened)).") }
        return localized("Last checked at \(AppLocale.string(from: date, date: .omitted, time: .shortened)).")
    }
}

/// "Version 8.12.0 Is Available" with Review Update…, while the last update check found a newer version of the plugin installed from the store.
struct UpdateRow: View {
    @ObservedObject var webStore: WebStoreInstaller
    let plugins: PluginManager
    let plugin: InstalledPlugin
    let review: () -> Void

    var body: some View {
        if let release = webStore.update(of: plugin, in: plugins) {
            LabeledContent(localized("Version \(release.version) Is Available")) {
                Button(localized("Review Update\u{2026}"), action: review)
            }
        }
    }
}

/// Why the manager switched the plugin off, if it did, and, while it is on, why it could not start on an engine and its background script's last failure, after which it stays on.
struct FailureNotes: View {
    let plugin: InstalledPlugin
    let scriptFailure: String?

    var body: some View {
        if let reason = plugin.failure {
            Text(reason)
                .foregroundStyle(ArchColor.error)
        }
        if plugin.isEnabled, let scriptFailure {
            Text(scriptFailure)
                .foregroundStyle(ArchColor.error)
        }
        // A plugin that failed on every engine is off, and its failure says why.
        if plugin.isEnabled {
            ForEach(EngineKind.allCases.compactMap { plugin.engineFailures[$0] }, id: \.self) { reason in
                Text(reason)
                    .foregroundStyle(ArchColor.error)
            }
        }
    }
}

/// The native apps that accept the plugin's versions, what Arch does not meet of their conditions, the vendors' steps, and what the app last did on WebKit tabs, as `NativeAppGuide` words them. The first showing in a run has Arch look for native apps, for the plugin on or off.
struct NativeAppNotes: View {
    @ObservedObject var links: NativeMessagingHostLinks
    @ObservedObject var outcomes: NativeAppOutcomes
    let versions: [InstalledPlugin]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(NativeAppGuide.lines(for: versions, links: links, installation: .current, outcomes: outcomes).enumerated()), id: \.offset) { line in
                Text(line.element)
            }
        }
        .foregroundStyle(.secondary)
        .task { await NativeAppGuide.look(for: versions, in: links) }
    }
}

/// Join Packages…: the other unpaired web extension plugin, and which of the two runs on each engine, which starts as `PluginManager.proposedJoin(of:with:)` gives it.
struct JoinSheet: View {
    @ObservedObject var plugins: PluginManager
    let plugin: InstalledPlugin
    let candidates: [InstalledPlugin]
    @Environment(\.dismiss) private var dismiss
    @State private var other: PluginID
    @State private var versions: [EngineKind: PluginID]
    /// Why the join failed.
    @State private var failure: String?

    init(plugins: PluginManager, plugin: InstalledPlugin, candidates: [InstalledPlugin]) {
        self.plugins = plugins
        self.plugin = plugin
        self.candidates = candidates
        let other = candidates.first?.id ?? plugin.id
        _other = State(initialValue: other)
        _versions = State(initialValue: plugins.proposedJoin(of: plugin.id, with: other)?.versions ?? [:])
    }

    var body: some View {
        // The form runs edge to edge, so its sections line up with the header and the buttons, as in the AI and Site Search editors.
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: localized("Join \u{201C}\(plugin.manifest.name)\u{201D} with Another Package"))
                    .font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Show two packages as one extension. Each engine runs its assigned package. Each package keeps its own access and storage.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            Form {
                Picker(localized("Other Package"), selection: $other) {
                    ForEach(candidates) { Text(title(of: $0)).tag($0.id) }
                }
                ForEach(PluginEngineVersions.engines, id: \.self) { engine in
                    Picker(localized("Package for \(engine.displayName)"), selection: Binding(get: { versions[engine] ?? plugin.id }, set: { versions[engine] = $0 })) {
                        ForEach([plugin] + candidates.filter { $0.id == other }) { Text(title(of: $0)).tag($0.id) }
                    }
                }
            }
            .settingsForm()
            if let failure {
                ErrorText(failure)
                    .padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button(localized("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(localized("Join")) {
                    do {
                        try plugins.join(PluginEngineVersions(versions))
                        dismiss()
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                .buttonStyle(.arch(.prominent))
                .keyboardShortcut(.defaultAction)
            }
            .settingsSheetButtons()
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: ExtensionSheet.width)
        .onChange(of: other) { versions = plugins.proposedJoin(of: plugin.id, with: $1)?.versions ?? [:] }
    }

    /// The plugin's name with its version and where it came from, so that two plugins of one name differ.
    private func title(of plugin: InstalledPlugin) -> String {
        switch plugin.origin {
        case let .file(url): return "\(plugin.manifest.name) \(plugin.manifest.version) (\(url.lastPathComponent))"
        case .webStore: return localized("\(plugin.manifest.name) \(plugin.manifest.version) (Web Store)")
        case .bundled, .generated: return plugin.manifest.name
        }
    }
}

/// Where the plugin came from, as its footer or row says it.
func origin(of plugin: InstalledPlugin) -> String {
    let date = plugin.installedAt.map { AppLocale.string(from: $0, date: .abbreviated, time: .omitted) }
    switch plugin.origin {
    case .bundled:
        return localized("built into Arch")
    case let .file(url):
        let file = url.lastPathComponent
        return date.map { localized("installed from \(file) on \($0)") } ?? localized("installed from \(file)")
    case .webStore:
        return date.map { localized("installed from the Web Store on \($0)") } ?? localized("installed from the Web Store")
    case let .generated(composition):
        let model = composition.model
        let requests = composition.requests.map { localized("\u{201C}\($0)\u{201D}") }.joined(separator: localized(", then "))
        return date.map { localized("written by AI with \(model) on \($0) from \(requests)") } ?? localized("written by AI with \(model) from \(requests)")
    }
}

/// A field of the plugin's form, with why its last change failed under it. A number stays within the setting's range, and a secret goes to the Keychain.
struct PluginSettingRow: View {
    @ObservedObject var plugins: PluginManager
    let plugin: PluginID
    let setting: PluginSetting
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            field
            if let failure { ErrorText(failure) }
        }
    }

    private func onFailure(_ error: Error) {
        failure = error.localizedDescription
    }

    @ViewBuilder private var field: some View {
        switch setting.kind {
        case .toggle:
            Toggle(isOn: Binding(get: { value == .bool(true) }, set: { write(.bool($0)) })) { title }
        case .text:
            TextField(text: Binding(get: { text }, set: { write(.string($0)) })) { title }
        case let .number(_, range):
            TextField(value: Binding(get: { number }, set: { write(.number(range.map($0.clamped) ?? $0)) }), format: .number) { title }
        case let .choice(_, options):
            Picker(selection: Binding(get: { text }, set: { write(.string($0)) })) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            } label: {
                title
            }
        case .secret:
            let lookup = Result { try plugins.hasSecret(setting, for: plugin) }
            PluginSecretRow(plugins: plugins, plugin: plugin, setting: setting, isSaved: try? lookup.get(), onFailure: onFailure, onSuccess: { failure = nil }) { title }
            if case .failure(let error) = lookup, failure == nil { ErrorText(error.localizedDescription) }
        }
    }

    @ViewBuilder private var title: some View {
        Text(setting.title)
        if let help = setting.help { Text(help) }
    }

    private var value: PluginValue? { plugins.value(of: setting, for: plugin) }

    private var text: String {
        if case let .string(text)? = value { return text }
        return ""
    }

    private var number: Double {
        if case let .number(number)? = value { return number }
        return 0
    }

    private func write(_ value: PluginValue) {
        do {
            try plugins.setValue(value, of: setting, for: plugin)
            failure = nil
        } catch {
            onFailure(error)
        }
    }
}

/// A secure field whose value goes to the Keychain on Save. The field never shows the saved value; it says whether one is saved, and Remove deletes it.
private struct PluginSecretRow<Title: View>: View {
    @ObservedObject var plugins: PluginManager
    let plugin: PluginID
    let setting: PluginSetting
    let isSaved: Bool?
    let onFailure: (Error) -> Void
    /// Clears the row's last failure once a secret saves, as the other kinds of setting do.
    var onSuccess: () -> Void = {}
    @ViewBuilder let title: Title
    @State private var draft = ""

    var body: some View {
        let prompt = isSaved.map { $0 ? localized("Saved") : localized("Not Set") } ?? localized("Unknown")
        LabeledContent {
            HStack(spacing: 6) {
                SecureField(localized("Secret"), text: $draft, prompt: Text(prompt))
                    .labelsHidden()
                    .accessibilityLabel(localized("Secret"))
                    .frame(width: 160)
                    .onSubmit(save)
                Button(localized("Save"), action: save)
                    .disabled(draft.isEmpty)
                if isSaved == true {
                    Button(localized("Remove")) { write(nil) }
                }
            }
        } label: {
            title
        }
    }

    /// Writes the draft and clears it only once the Keychain has it, so a failed write keeps what the user typed.
    private func save() {
        guard !draft.isEmpty else { return }
        let secret = draft
        write(secret) {
            if draft == secret { draft = "" }
        }
    }

    private func write(_ secret: String?, then saved: @escaping @MainActor () -> Void = {}) {
        Task {
            do {
                try await plugins.setSecret(secret, of: setting, for: plugin)
                saved()
                onSuccess()
            } catch {
                onFailure(error)
            }
        }
    }
}

extension PluginKind {
    /// What Settings and the install sheet say about plugins of the kind, if anything, before where the plugin runs.
    var note: String? {
        self == .webExtension ? localized("A web extension.") : nil
    }
}

extension InstalledPlugin {
    /// Which models a plugin with `ai` uses, for its detail screen: those Settings ▸ AI gives its feature, which it needs of its own when its events run as hooks or when its feature is automatic, as the feature shared with the same plugin in another Persona that runs hooks is.
    func aiNote(isAutomatic: Bool) -> String? {
        guard grant.permissions.contains(.ai) else { return nil }
        if runsHooks { return localized("Its browser events reach it, and its AI requests go out, once Settings \u{25B8} AI gives it a model of its own.") }
        return isAutomatic ? localized("Its AI requests go out once Settings \u{25B8} AI gives it a model of its own.")
                           : localized("Its AI requests use the model that Settings \u{25B8} AI gives it, or the default model.")
    }
}

private extension Double {
    func clamped(_ range: ClosedRange<Double>) -> Double {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

/// Skip Remaining in a sheet that a waiting request opened, while more wait behind it, such as the next store sheets of a browser import: the waiting requests go, and the sheet stays.
struct SkipQueuedRow: View {
    @ObservedObject var requests: PluginsRequests

    var body: some View {
        if requests.answeringIsQueued, requests.skippableCount > 0 {
            HStack {
                Spacer()
                Button(localized("Skip \(requests.skippableCount) Remaining")) { requests.skipQueued() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }
}

/// The explanation under Allow in Private Windows on an extension's detail screen.
enum PluginPrivateWindowsHelp {
    /// Where the plugin runs in private sessions and where its storage lives. A web extension whose manifest sets `incognito` to `not_allowed` (`refusedOnChromium`) does not run on Chromium's private tabs, as Chromium follows that field.
    static func text(kind: PluginKind, refusedOnChromium: Bool) -> String {
        guard kind == .webExtension else {
            return localized("Runs in private sessions opened from this Persona. It sees only that session\u{2019}s tabs, and its storage is deleted when the session closes.")
        }
        guard !refusedOnChromium else {
            return localized("Runs on WebKit tabs in private sessions. This package does not allow use on Chromium private tabs.")
        }
        return localized("On WebKit tabs, extension storage lasts until the private session closes. On Chromium tabs, it shares this Persona\u{2019}s extension storage.")
    }
}
