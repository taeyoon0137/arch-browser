// Settings ▸ Plugins shows each Persona's plugins, including web extensions, with switches, grants, and settings forms.
// Install Plugin… stages a folder, `.zip`, or `.crx` for review. Install from the Web Store… stages an extension through its store sheet.
// Check for Updates appears for Personas with store extensions. The section checks once per Persona per run when shown and displays the time or failure.
// A newer version offers Review Update… in its plugin section. New Feature with AI… appears when a provider can write a plugin for review.
// Installed plugins can be removed. A failed `plugins.json` write shows its reason and Try Again. An installed plugin's permissions and sites each have Revoke.
// Two web extension versions of one extension share a section, with a row for each. An unpaired version offers Join With… and Install Package for <Engine>….
// The latter menu offers From a File… and From the Web Store…. Extensions that may reach native apps list those apps and their Arch requirements (`NativeAppGuide`).
import AI
import AppKit
import ARCHEngine
import Browsing
import Combine
import Extensions
import Plugins
import SwiftUI
import UniformTypeIdentifiers

/// A request to Settings ▸ Plugins from a tab or a window, which the Settings window sets: the open panel for a plugin's version for an engine, from the site settings popover, or the store sheet started for an extension, from a store page or the palette. The review names the Persona with `space`, the tab's or the window's (Persona rule 7 in `docs/windows-personas.md`).
struct PluginsRequest: Equatable {
    /// What the request asks Settings ▸ Plugins to show.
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

/// The request Settings ▸ Plugins has yet to answer, which the Settings window sets, the requests waiting behind it, and the one whose sheet shows.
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

/// What keeps a plugin list busy, so that a request waits and the section shows no other Persona: a review or store sheet, New Feature with AI…, an open panel or its staging, a store sheet that a request started until its close is reported, and Install in Other Personas….
struct PluginListActivity {
    var showsSheet = false
    var isComposing = false
    var isChoosing = false
    var awaitsStoreClose = false
    var installsElsewhere = false

    var isBusy: Bool { showsSheet || isComposing || isChoosing || awaitsStoreClose || installsElsewhere }
}

/// With two or more Personas, a picker chooses whose plugins the section shows. The list scrolls in a section of fixed height.
struct PluginsSection: View {
    let session: BrowserSession
    /// The session's Personas. The section follows only them, not every change of the session.
    @State private var personas: [Persona] = []
    @State private var personaID = Persona.defaultID
    /// Whether the shown list is busy (`PluginList.isBusy`), which a request for another Persona waits for.
    @State private var listIsBusy = false
    /// Ask for Touch ID When Granting Broad Access, off by default (`PluginInstallTouchID`).
    @AppStorage(PluginInstallTouchID.key) private var asksForTouchID = false
    /// Redirects to Follow for plugins' network requests, 20 by default and 0 for no limit (`PluginRedirectSetting`).
    @AppStorage(PluginRedirectSetting.key) private var redirects = PluginRedirectSetting.defaultValue

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                // The pane opens as the onboarding window does: what it is for in one sentence, then the Persona whose plugins it lists, then the list. Options most people never change stay folded at its foot.
                Section {
                    if personas.count > 1 {
                        Picker(localized("Persona"), selection: $personaID) {
                            ForEach(personas) { Text($0.name).tag($0.id) }
                        }
                    }
                } header: {
                    SettingsIntro(symbol: "puzzlepiece.extension", title: localized("Plugins"), message: localized("Add features to Arch, or extensions from the Web Store."))
                }
                // Each Persona's list is a view of its own, so that a review sheet open while the user deletes its Persona closes instead of installing into the Persona shown next.
                PluginList(session: session, plugins: session.plugins(in: shownPersonaID), personaID: shownPersonaID, proxy: proxy, listIsBusy: $listIsBusy)
                    .id(shownPersonaID)
                AdvancedSection {
                    Toggle(isOn: $asksForTouchID) {
                        Text("Ask for Touch ID before giving a plugin every website", bundle: .module)
                        Text("Also before it can talk to apps on this Mac.", bundle: .module)
                    }
                    Stepper(value: $redirects, in: 0...1_000) {
                        Text("Redirects to Follow: \(redirects == 0 ? localized("No limit") : String(redirects))", bundle: .module)
                        Text("For plugins' own network requests. 0 means no limit.", bundle: .module)
                    }
                }
            }
            .formStyle(.grouped)
        }
        // The AI section's height, so that the review sheet, 520 points tall, stays within the window.
        .frame(width: sectionWidth, height: 540)
        .onReceive(session.$personas) { personas = $0 }
        // The publishers send a value before the model holds it.
        .onReceive(PluginsRequests.shared.$pending) { showPersona(of: $0, answering: PluginsRequests.shared.answering) }
        .onReceive(PluginsRequests.shared.$answering) { showPersona(of: PluginsRequests.shared.pending, answering: $0) }
        .onChange(of: listIsBusy) { showPersona(of: PluginsRequests.shared.pending, answering: PluginsRequests.shared.answering) }
    }

    /// Shows the Persona of a request for another one, whose list then answers it, once no list answers a request and the shown list is not busy, so that switching lists closes none of its sheets.
    private func showPersona(of request: PluginsRequest?, answering: PluginsRequest?) {
        guard let request, answering == nil, request.persona != personaID, !listIsBusy, session.personas.contains(where: { $0.id == request.persona }) else { return }
        personaID = request.persona
    }

    /// The chosen Persona while it exists, else the default one.
    private var shownPersonaID: Persona.ID {
        personas.contains { $0.id == personaID } ? personaID : Persona.defaultID
    }
}

/// Install Plugin…, Install from the Web Store…, Check for Updates while the Persona has store installs, and New Feature with AI…, with why the plugin list could not be saved and Try Again while `plugins.json` lacks changes of the run, then one section per plugin, in the order the manager registered them, a pair once at the place of its version installed first.
private struct PluginList: View {
    let session: BrowserSession
    @ObservedObject var plugins: PluginManager
    let personaID: Persona.ID
    let proxy: ScrollViewProxy
    /// The section's copy of `isBusy`.
    @Binding var listIsBusy: Bool
    /// The providers and routes, which decide whether AI can write plugins.
    @ObservedObject private var aiSettings = AIService.shared.settings
    /// The install sheet: a staged package's review, or the store sheet.
    @State private var sheet: InstallSheet?
    /// The extension identifier of the store sheet a request started, which its close reports.
    @State private var requestedStoreID: String?
    /// Whether the sheet of New Feature with AI shows.
    @State private var isComposing = false
    /// Whether an open panel shows or the package it chose is staging, whose review would replace a sheet shown meanwhile.
    @State private var isChoosing = false
    /// Why the last chosen folder or archive could not be staged.
    @State private var failure: String?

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
        Section {
            // One way in, with the Web Store first: most plugins come from there.
            LabeledContent {
                Menu(localized("Add Plugin")) {
                    Button(localized("From the Web Store\u{2026}")) { showSheet(.webStore(WebStoreStart()), space: nil) }
                    Button(localized("From a File\u{2026}"), action: choosePackage)
                    if AIService.shared.isAvailable(.pluginComposer) {
                        Divider()
                        Button(localized("Write One with AI\u{2026}")) { isComposing = true }
                    }
                }
                .fixedSize()
            } label: {
                Text("Add a plugin", bundle: .module)
                Text("From the Web Store, a file, or written by AI from your description.", bundle: .module)
            }
            .sheet(isPresented: $isComposing) {
                PluginComposerSheet(plugins: plugins, personaSentence: PluginInstallSheet.personaSentence(persona: personaID, space: nil, among: session.personas))
            }
            if WebStoreInstaller.hasStoreInstalls(among: plugins.plugins) {
                UpdateCheckRow(webStore: session.webStore, plugins: plugins)
            }
        } footer: {
            if failure != nil || plugins.listWriteFailure != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let failure {
                        Text(failure)
                            .foregroundStyle(.red)
                    }
                    if let listFailure = plugins.listWriteFailure {
                        Text(listFailure)
                            .foregroundStyle(.red)
                        Button(localized("Try Again")) { plugins.writeListAgain() }
                    }
                }
                .font(.callout)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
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
        .onChange(of: isBusy) {
            if !isBusy, PluginsRequests.shared.answering?.persona == personaID { PluginsRequests.shared.endAnswering() }
            answer(PluginsRequests.shared.pending)
        }
        // A list that goes away with its Persona answers nothing more. Its store sheet may close without `onDismiss`, so the close is reported here.
        .onDisappear {
            if PluginsRequests.shared.answering?.persona == personaID { PluginsRequests.shared.endAnswering() }
            if requestedStoreID != nil { endStoreRequest() }
        }
        ForEach(plugins.pendingSyncItems) { item in
            SyncedPluginRow(session: session, sync: session.pluginSync, plugins: plugins, item: item,
                            isBusy: isBusy, choosePackage: { choosePackage(for: item) })
        }
        ForEach(plugins.plugins.filter { plugins.leadVersion(of: $0.id)?.id == $0.id }) { plugin in
            PluginSection(session: session, plugins: plugins, personaID: personaID, plugin: plugin, reviewUpdate: reviewUpdate(of:),
                          installVersion: { installVersion(of: $0, for: $1, from: $2, space: nil) }, installInOtherPersonas: { installingElsewhere = $0 })
                .id(plugin.id)
        }
    }

    /// Answers a pending request for this Persona once the list is not busy: the version's open panel at its plugin, or the store sheet started for its extension.
    private func answer(_ request: PluginsRequest?) {
        guard let request, request.persona == personaID, !isBusy else { return }
        // After the window shows the section, and outside the request's own publishing.
        DispatchQueue.main.async {
            guard PluginsRequests.shared.pending == request, !isBusy else { return }
            // The sheet or open panel is set up first, so that the list counts as busy before the next request becomes pending.
            switch request.action {
            case let .installVersion(id, engine):
                guard let plugin = plugins.leadVersion(of: id) else { return PluginsRequests.shared.abandon(request) }
                proxy.scrollTo(plugin.id, anchor: .top)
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
        guard source == .file else { return showSheet(.webStore(WebStoreStart(versionOf: plugin.id, engine: engine)), space: space) }
        isChoosing = true
        chooseVersionPackage(of: plugin, for: engine, in: plugins, over: PreferencesWindowController.shared.window) { result in
            switch result {
            case let .success(package)?:
                showSheet(.review(PluginReview(package: package, versionOf: plugin.id, engine: engine)), space: space)
            case let .failure(error)?:
                failure = error.localizedDescription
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
        Section {
            LabeledContent {
                if sync.installing[plugins.persona]?.contains(item.id) == true {
                    ProgressView().controlSize(.small)
                    Text(PluginSyncLabels.installing).foregroundStyle(.secondary)
                } else {
                    Button(PluginSyncLabels.install, action: choosePackage).disabled(isBusy)
                    if item.source != nil {
                        Button(PluginSyncLabels.retry) { session.retryPluginSync(item, in: plugins.persona) }
                            .disabled(!sync.isActive)
                    }
                }
            } label: {
                Text(item.name)
                if let engine = item.engine.flatMap(EngineKind.init(rawValue:)) {
                    Text(engine.displayName).foregroundStyle(.secondary)
                }
            }
            Button(PluginSyncLabels.remove, role: .destructive) {
                do { try plugins.applySyncItems([], deleting: [item.id]) }
                catch { failure = error.localizedDescription }
            }
        } footer: {
            if let message = failure ?? sync.failures[plugins.persona]?[item.id] {
                Text(message).font(.callout).foregroundStyle(.red)
            }
        }
    }
}

/// The plugin's switch with its summary, its grant, a newer version from the Web Store with Review Update…, its settings, which work while it is on, Reload Matching Tabs for a plugin with page scripts, which start with each page's next load, and Remove… for an installed plugin. An unpaired web extension plugin adds Install Package for <Engine>…, a menu with From a File… and From the Web Store…, for each engine that runs extensions but not the plugin while the plugin runs on another, and Join With… while another unpaired one is installed and every engine that a pair divides runs web extensions on this Mac. A pair has one switch for both versions, a row for each version with its access, where it runs, why it is off or could not start, and Remove Package…, Separate Packages unless its versions share an identifier, and Remove…, which removes both. The footer says where the plugin came from, on which engines' tabs a web extension runs, why the plugin cannot run on this Mac, if it cannot, why the manager switched it off, if it did, while it is on, why it could not start on an engine, for a web extension whose grant has `nativeMessaging`, its native app lines, and, while it asks for another engine's version, the note with Install Package for <Engine>… and Dismiss.
private struct PluginSection: View {
    let session: BrowserSession
    @ObservedObject var plugins: PluginManager
    let personaID: Persona.ID
    let plugin: InstalledPlugin
    /// Review Update… of the plugin or of a version of the pair.
    let reviewUpdate: (PluginID) -> Void
    let installVersion: (InstalledPlugin, EngineKind, PackageSource) -> Void
    /// Install in Other Personas…, whose sheet the list shows.
    let installInOtherPersonas: (InstalledPlugin) -> Void
    /// Why the last change to a setting, the removal, or a separation failed.
    @State private var failure: String?
    @State private var isConfirmingRemoval = false
    @State private var isJoining = false
    @State private var settingsPage: SettingsPageSheet?
    /// Whether Open Settings… waits for the plugin to start, during which a second click would open a second page.
    @State private var isOpeningSettings = false
    /// The version whose removal the user confirms.
    @State private var removingVersion: InstalledPlugin?
    /// The registered AI features, whose triggers the note on a plugin's models follows, and the providers, without which the note does not show.
    @ObservedObject private var ai = AIService.shared
    @ObservedObject private var aiSettings = AIService.shared.settings

    /// The pair's versions in the order of `EngineKind`, or the plugin alone.
    private var versions: [InstalledPlugin] {
        guard let counterpart = plugin.counterpart.flatMap({ id in plugins.plugins.first { $0.id == id } }) else { return [plugin] }
        let order = { (plugin: InstalledPlugin) in plugin.pairEngine.flatMap { EngineKind.allCases.firstIndex(of: $0) } ?? -1 }
        return [plugin, counterpart].sorted { order($0) < order($1) }
    }

    var body: some View {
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
        Section {
            Toggle(isOn: Binding(get: { versions.contains(where: \.isEnabled) }, set: { plugins.setEnabled($0, for: plugin.id) })) {
                Text(plugin.manifest.name)
                Text(plugin.manifest.summary)
            }
            // What needs the user shows at once: an update. What the plugin may reach and where it runs stays folded under Details.
            ForEach(versions) { version in
                UpdateRow(webStore: session.webStore, plugins: plugins, plugin: version) { reviewUpdate(version.id) }
            }
            ForEach(plugin.manifest.contributions.settings) { setting in
                PluginSettingRow(plugins: plugins, plugin: plugin.id, setting: setting) { failure = $0.localizedDescription }
            }
            .disabled(!plugin.isEnabled)
            DisclosureGroup(localized("Details")) {
                if isPair {
                    ForEach(versions) { version in
                        VersionRow(plugins: plugins, version: version) { removingVersion = version }
                    }
                } else {
                    AccessRow(plugins: plugins, plugin: plugin)
                }
                // Off by default. A private window runs the plugin in its own session, with storage that lasts only until the window closes; a web extension runs there on WebKit tabs with its own storage and on Chromium tabs with the Persona's extension storage, unless its manifest keeps it out of private windows, which Chromium follows.
                Toggle(localized("Allow in Private Windows"), isOn: Binding(get: { plugins.privateWindowPlugins.contains(plugin.id) }, set: { plugins.setAllowsPrivateWindows($0, for: plugin.id) }))
                    .help(PluginPrivateWindowsHelp.text(kind: plugin.kind, refusedOnChromium: (versions.first { $0.pairEngine == .chromium } ?? plugin).manifest.refusesPrivateWindows))
                if plugin.grant.permissions.contains(.agentBrowse), let agents = session.agents {
                    PluginAgentGrantSettings(agents: agents, session: session, plugin: plugin, personaID: personaID)
                }
                // A plugin's own settings page keeps its button; every other command waits in one menu at the end of Details, so the section shows only the switch and Details.
                if reloadable || !versionEngines.isEmpty || canJoin || separable || removable || copyable || plugin.manifest.settingsPage != nil {
                    HStack {
                        if plugin.kind == .script, plugin.manifest.settingsPage != nil {
                            Button(localized("Open Settings…")) {
                                isOpeningSettings = true
                                Task {
                                    defer { isOpeningSettings = false }
                                    if let controller = await plugins.settingsPage(for: plugin.id) { settingsPage = SettingsPageSheet(controller: controller) }
                                }
                            }
                            .disabled(!plugin.isEnabled || isOpeningSettings)
                        }
                        Spacer()
                        if reloadable || !versionEngines.isEmpty || canJoin || separable || removable || copyable {
                            Menu {
                                if copyable {
                                    Button(localized("Install in Other Personas\u{2026}")) { installInOtherPersonas(plugin) }
                                }
                                if reloadable {
                                    Button(localized("Reload Matching Tabs")) { session.reloadTabs(coveredByPageScriptsOf: plugin.id, in: personaID) }
                                }
                                ForEach(versionEngines, id: \.self) { engine in
                                    InstallVersionMenu(engine: engine) { installVersion(plugin, engine, $0) }
                                }
                                if canJoin {
                                    Button(localized("Join With\u{2026}")) { isJoining = true }
                                }
                                if separable {
                                    Button(localized("Separate Packages")) {
                                        do {
                                            try plugins.separate(plugin.id)
                                        } catch {
                                            failure = error.localizedDescription
                                        }
                                    }
                                }
                                if removable {
                                    Divider()
                                    Button(localized("Remove\u{2026}"), role: .destructive) { isConfirmingRemoval = true }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel(localized("More"))
                        }
                    }
                    .sheet(isPresented: $isJoining) { JoinSheet(plugins: plugins, plugin: plugin, candidates: joinCandidates) }
                    .windowCard(isPresented: $isConfirmingRemoval, card: {
                        .confirm(title: localized("Remove \u{201C}\(plugin.manifest.name)\u{201D}?"),
                                 message: isPair ? localized("Both packages\u{2019} files, storage, and saved secrets in this Persona are deleted.") : localized("Its files, storage, and saved secrets in this Persona are deleted."),
                                 action: localized("Remove"), isDestructive: true, symbol: "trash")
                    }, onAnswer: { answer in
                        if answer?.isAction == true { remove() }
                    })
                }
            }
        } footer: {
            // A grouped form's footer is trailing-aligned, primary, and sometimes cut to one line by default.
            VStack(alignment: .leading, spacing: 4) {
                if !isPair {
                    Text("Version \(plugin.manifest.version) \u{00B7} \(origin(of: plugin))", bundle: .module)
                        .foregroundStyle(.secondary)
                }
                if !aiSettings.providers.isEmpty,
                   let note = plugin.aiNote(isAutomatic: ai.features.first { $0.id == .plugin(plugin.id.rawValue) }?.trigger == .automatic) {
                    Text(note)
                        .foregroundStyle(.secondary)
                }
                // Where it runs is worth a line only when it does not run on every engine's tabs.
                if !isPair, plugin.engines.count < EngineKind.allCases.count, let note = plugin.enginesNote {
                    Text(note)
                        .foregroundStyle(.secondary)
                }
                if let reason = plugin.unavailability {
                    Text(reason)
                        .foregroundStyle(.red)
                }
                if !isPair {
                    FailureNotes(plugin: plugin, scriptFailure: plugins.scriptFailures[plugin.id])
                }
                if NativeAppGuide.applies(to: versions), let outcomes = session.webExtensions(in: personaID)?.nativeAppOutcomes {
                    NativeAppNotes(links: session.nativeMessagingHosts, outcomes: outcomes, versions: versions)
                }
                if let missingEngine {
                    Text(versionNote(for: plugin, engine: missingEngine))
                        .foregroundStyle(.secondary)
                    HStack {
                        InstallVersionMenu(engine: missingEngine) { installVersion(plugin, missingEngine, $0) }
                        Button(localized("Dismiss")) { plugins.dismissVersionNote(of: plugin.id, for: missingEngine) }
                    }
                }
                if let failure {
                    Text(failure)
                        .foregroundStyle(.red)
                }
            }
            .font(.callout)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(item: $settingsPage) { page in
            VStack(spacing: 0) {
                SettingsPageController(controller: page.controller)
                    .frame(width: 480, height: 480)
                HStack {
                    Spacer()
                    Button(localized("Done")) { settingsPage = nil }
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
        .windowCard(item: $removingVersion, card: { version in
            .confirm(title: localized("Remove the Package for \(version.pairEngine?.displayName ?? "") of \u{201C}\(plugin.manifest.name)\u{201D}?"),
                     message: localized("Its files, storage, and saved secrets in this Persona are deleted. The other package stays installed."),
                     action: localized("Remove Package"), isDestructive: true, symbol: "trash")
        }, onAnswer: { version, answer in
            if answer?.isAction == true { remove([version.id]) }
        })
    }

    /// Removes every version, the one installed first last, so that a failure leaves the plugin in its place.
    private func remove() {
        remove(versions.filter { $0.id != plugin.id }.map(\.id) + [plugin.id])
    }

    private func remove(_ ids: [PluginID]) {
        do {
            for id in ids { try plugins.remove(id) }
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// A plugin's settings page that its row's Settings button shows in a sheet.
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

/// The commands of a plugin's row at the row's trailing end, each at its ideal width, so that no title is cut, with the system's spacing between neighbors as an `HStack` gives it; a command that does not fit after the others on a line starts the next line, also at the trailing end.
private struct CommandRowLayout: Layout {
    /// The commands that one line of the layout holds, with the line's width and height.
    private struct Line {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(of: subviews, within: proposal.width)
        let height = lines.reduce(0) { $0 + $1.height } + lineSpacings(between: lines, of: subviews).reduce(0, +)
        return CGSize(width: proposal.width ?? lines.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lines = lines(of: subviews, within: bounds.width)
        let spacings = lineSpacings(between: lines, of: subviews) + [0]
        var y = bounds.minY
        for (line, spacing) in zip(lines, spacings) {
            var x = bounds.maxX - line.width
            for (position, index) in line.indices.enumerated() {
                if position > 0 { x += subviews[line.indices[position - 1]].spacing.distance(to: subviews[index].spacing, along: .horizontal) }
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width
            }
            y += line.height + spacing
        }
    }

    /// The commands in lines of at most `width`, in their order.
    private func lines(of subviews: Subviews, within width: CGFloat?) -> [Line] {
        var lines: [Line] = []
        var line = Line()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let spacing = line.indices.last.map { subviews[$0].spacing.distance(to: subviews[index].spacing, along: .horizontal) } ?? 0
            if let width, !line.indices.isEmpty, line.width + spacing + size.width > width {
                lines.append(line)
                line = Line()
            }
            line.width += (line.indices.isEmpty ? 0 : spacing) + size.width
            line.height = max(line.height, size.height)
            line.indices.append(index)
        }
        if !line.indices.isEmpty { lines.append(line) }
        return lines
    }

    /// The system's spacing between each line and the next, from the first command of each.
    private func lineSpacings(between lines: [Line], of subviews: Subviews) -> [CGFloat] {
        zip(lines, lines.dropFirst()).map { above, below in
            subviews[above.indices[0]].spacing.distance(to: subviews[below.indices[0]].spacing, along: .vertical)
        }
    }
}

/// Check for Updates, with when the Persona's store installs were last checked in this run or why the check failed.
private struct UpdateCheckRow: View {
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
            Text("Web Store updates", bundle: .module)
            switch check {
            case .checking:
                Text("Checking for updates\u{2026}", bundle: .module)
            case let .checked(date):
                Text(Self.lastChecked(date))
            case let .failed(message):
                Text(message)
                    .foregroundStyle(.red)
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

/// "Version 8.12.0 is available from the Web Store" with Review Update…, while the last update check found a newer version of the plugin installed from the store.
private struct UpdateRow: View {
    @ObservedObject var webStore: WebStoreInstaller
    let plugins: PluginManager
    let plugin: InstalledPlugin
    let review: () -> Void

    var body: some View {
        if let release = webStore.update(of: plugin, in: plugins) {
            LabeledContent(localized("Version \(release.version) is available from the Web Store")) {
                Button(localized("Review Update\u{2026}"), action: review)
            }
        }
    }
}

/// What the plugin's grant lets it do: a sentence for each permission and each site, or, with more than `InstalledPlugin.listedSiteLimit` sites, one sentence for the sites that names the broadest (`InstalledPlugin.accessBrief`), with every site's sentence behind a disclosure, as secondary text as the footers have it, so that a long list of sites does not push the section's other rows down while each permission stays in view. A built-in plugin's access is one row of sentences; an installed plugin's has a row for each sentence, with Revoke on its permissions and sites.
private struct AccessRow: View {
    let plugins: PluginManager
    let plugin: InstalledPlugin

    var body: some View {
        if plugin.origin != .bundled && !plugin.browserAccessSummaries.isEmpty {
            revocableRows
        } else if let brief = plugin.browserAccessBrief {
            DisclosureGroup {
                Text(plugin.grant.sites.map(\.accessSummary).joined(separator: "\n"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                LabeledContent(localized("Access")) {
                    Text(brief.joined(separator: "\n"))
                        .multilineTextAlignment(.trailing)
                }
            }
        } else {
            LabeledContent(localized("Access")) {
                let summaries = plugin.browserAccessSummaries
                Text(summaries.isEmpty ? localized("None") : summaries.joined(separator: "\n"))
                    .multilineTextAlignment(.trailing)
            }
        }
    }

    /// An installed plugin's access as one row per sentence, in the order of `accessSummaries`, each permission and site with Revoke beside it, and with more than `InstalledPlugin.listedSiteLimit` sites the sites behind a disclosure under their brief sentence, as secondary text. `tabs.rename` has no Revoke while `tabs.manage` covers it (`InstalledPlugin.revocablePermissions`).
    @ViewBuilder
    private var revocableRows: some View {
        let revocable = plugin.revocablePermissions
        Text("Access", bundle: .module)
        ForEach(PluginPermission.allCases.filter(plugin.grant.permissions.contains), id: \.self) { permission in
            LabeledContent {
                if revocable.contains(permission) {
                    Button(localized("Revoke")) { plugins.revoke(permission, from: plugin.id) }
                }
            } label: {
                Text(plugin.browserSummary(of: permission))
            }
        }
        ForEach(plugin.includedSummaries, id: \.self) { summary in
            Text(summary)
        }
        if let brief = plugin.sitesBrief {
            DisclosureGroup {
                ForEach(plugin.grant.sites, id: \.self) { site in
                    siteRow(site, isSecondary: true)
                }
            } label: {
                Text(brief)
            }
        } else {
            ForEach(plugin.grant.sites, id: \.self) { site in
                siteRow(site, isSecondary: false)
            }
        }
        ForEach(plugin.grant.siteAccessSummaries, id: \.self) { summary in
            Text(summary)
        }
    }

    /// A site's sentence with Revoke; inside the disclosure, as callout text in the secondary color.
    private func siteRow(_ site: MatchPattern, isSecondary: Bool) -> some View {
        LabeledContent {
            Button(localized("Revoke")) { plugins.revoke(site, from: plugin.id) }
        } label: {
            Text(site.accessSummary)
                .font(isSecondary ? .callout : nil)
                .foregroundStyle(isSecondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
        }
    }
}

/// Why the manager switched the plugin off, if it did, and, while it is on, why it could not start on an engine and its background script's last failure, after which it stays on.
private struct FailureNotes: View {
    let plugin: InstalledPlugin
    let scriptFailure: String?

    var body: some View {
        if let reason = plugin.failure {
            Text(reason)
                .foregroundStyle(.red)
        }
        if plugin.isEnabled, let scriptFailure {
            Text(scriptFailure)
                .foregroundStyle(.red)
        }
        // A plugin that failed on every engine is off, and its failure says why.
        if plugin.isEnabled {
            ForEach(EngineKind.allCases.compactMap { plugin.engineFailures[$0] }, id: \.self) { reason in
                Text(reason)
                    .foregroundStyle(.red)
            }
        }
    }
}

/// The native apps that accept the plugin's versions, what Arch does not meet of their conditions, the vendors' steps, and what the app last did on WebKit tabs, as `NativeAppGuide` words them. The first showing in a run has Arch look for native apps, for the plugin on or off.
private struct NativeAppNotes: View {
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

/// One version of a pair: its engine, its version and origin, where it runs or why it does not, its access, and Remove Package….
private struct VersionRow: View {
    @ObservedObject var plugins: PluginManager
    let version: InstalledPlugin
    let remove: () -> Void

    var body: some View {
        LabeledContent {
            Button(localized("Remove Package\u{2026}"), action: remove)
        } label: {
            Text("Package for \(version.pairEngine?.displayName ?? "")", bundle: .module)
            Text([localized("Version \(version.manifest.version), \(origin(of: version))."), plugins.enginesNote(of: version.id)].compactMap { $0 }.joined(separator: " "))
        }
        AccessRow(plugins: plugins, plugin: version)
        // Each failure is a red row of its own. A container would take a row in the form even without a failure.
        FailureNotes(plugin: version, scriptFailure: plugins.scriptFailures[version.id])
            .font(.callout)
    }
}

/// Join With…: the other unpaired web extension plugin, and which of the two runs on each engine, which starts as `PluginManager.proposedJoin(of:with:)` gives it.
private struct JoinSheet: View {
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
                Text("Join \u{201C}\(plugin.manifest.name)\u{201D} With Another Plugin", bundle: .module)
                    .font(.headline)
                Text("Arch shows the two as one plugin with a package for each engine, and each engine runs only its package. Each package keeps its own access and storage.", bundle: .module)
                    .foregroundStyle(.secondary)
            }
            .padding([.horizontal, .top], 20)
            Form {
                Picker(localized("Other plugin"), selection: $other) {
                    ForEach(candidates) { Text(title(of: $0)).tag($0.id) }
                }
                ForEach(PluginEngineVersions.engines, id: \.self) { engine in
                    Picker(localized("Package for \(engine.displayName)"), selection: Binding(get: { versions[engine] ?? plugin.id }, set: { versions[engine] = $0 })) {
                        ForEach([plugin] + candidates.filter { $0.id == other }) { Text(title(of: $0)).tag($0.id) }
                    }
                }
            }
            .formStyle(.grouped)
            if let failure {
                Text(failure)
                    .foregroundStyle(.red)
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
                .keyboardShortcut(.defaultAction)
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 480)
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
private func origin(of plugin: InstalledPlugin) -> String {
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

/// A field of the plugin's form. A number stays within the setting's range, and a secret goes to the Keychain.
private struct PluginSettingRow: View {
    @ObservedObject var plugins: PluginManager
    let plugin: PluginID
    let setting: PluginSetting
    let onFailure: (Error) -> Void

    var body: some View {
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
            PluginSecretRow(plugins: plugins, plugin: plugin, setting: setting, onFailure: onFailure) { title }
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
    let onFailure: (Error) -> Void
    @ViewBuilder let title: Title
    @State private var draft = ""

    var body: some View {
        let isSaved = (try? plugins.hasSecret(setting, for: plugin)) == true
        LabeledContent {
            HStack(spacing: 6) {
                SecureField(localized("Secret"), text: $draft, prompt: Text(isSaved ? localized("Saved") : localized("Not set")))
                    .labelsHidden()
                    .accessibilityLabel(localized("Secret"))
                    .frame(width: 160)
                    .onSubmit(save)
                Button(localized("Save"), action: save)
                    .disabled(draft.isEmpty)
                if isSaved {
                    Button(localized("Remove")) { write(nil) }
                }
            }
        } label: {
            title
        }
    }

    private func save() {
        guard !draft.isEmpty else { return }
        write(draft)
        draft = ""
    }

    private func write(_ secret: String?) {
        Task {
            do {
                try await plugins.setSecret(secret, of: setting, for: plugin)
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
    /// Which models a plugin with `ai` uses, for its section: those Settings ▸ AI ▸ Features gives its feature, which it needs of its own when its events run as hooks or when its feature is automatic, as the feature shared with the same plugin in another Persona that runs hooks is.
    func aiNote(isAutomatic: Bool) -> String? {
        guard grant.permissions.contains(.ai) else { return nil }
        if runsHooks { return localized("Its browser events reach it, and its AI requests go out, once Settings \u{25B8} AI \u{25B8} Features gives it a model of its own.") }
        return isAutomatic ? localized("Its AI requests go out once Settings \u{25B8} AI \u{25B8} Features gives it a model of its own.")
                           : localized("Its AI requests use the model that Settings \u{25B8} AI \u{25B8} Features gives it, or the default model.")
    }
}

private extension Double {
    func clamped(_ range: ClosedRange<Double>) -> Double {
        Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
    }
}

/// Skip Remaining in a sheet that a waiting request opened, while more wait behind it, such as the next store sheets of a browser import: the waiting requests go, and the sheet stays.
private struct SkipQueuedRow: View {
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

/// The help of Allow in Private Windows in a plugin's section.
enum PluginPrivateWindowsHelp {
    /// Where the plugin runs in private sessions and where its storage lives. A web extension whose manifest sets `incognito` to `not_allowed` (`refusedOnChromium`) does not run on Chromium's private tabs, as Chromium follows that field.
    static func text(kind: PluginKind, refusedOnChromium: Bool) -> String {
        guard kind == .webExtension else {
            return localized("The plugin also runs in private sessions opened from this Persona. It sees only that session's tabs, and its storage lasts until the session closes.")
        }
        guard !refusedOnChromium else {
            return localized("The extension also runs on WebKit tabs in private sessions opened from this Persona, where its storage lasts until that session closes. Its manifest keeps it out of Chromium's private tabs.")
        }
        return localized("The extension also runs in private sessions opened from this Persona. On WebKit tabs, its storage lasts until that session closes. On Chromium tabs, it shares this Persona's extension storage.")
    }
}
