// This sheet reviews a plugin package the user chose, a web extension, or a plugin written by AI.
// It shows the package's name, version, origin, supported engines, refused engines, permissions, sites, and files.
// For an AI-written plugin, it also shows each file's source after the requests. A package blocked by the native app gate shows its reason on Chromium's line.
// The user may exclude sites before installing. Access to every website or native apps asks for Touch ID or the login password only while Ask for Touch ID When Granting Broad Access is on in Settings ▸ Plugins, which is off by default.
// The subtitle identifies a file, the Web Store, or AI as the source. With multiple Personas, it names the installation Persona (`docs/windows-personas.md`, Persona rule 7).
// A Web Store package starts in the store sheet; this review replaces that first step.
// Updates from a different source warn that the package takes over plugin data, since only a `.crx` signature proves an identifier.
// An unsigned update of a signed package adds another warning. A web extension may join an installed plugin as its other engine version.
// That join warns when the new version comes from another source under the same identifier and takes over extension data on that engine.
// After a new web extension installs, the final step may offer to install its other engine version.
// A review of a new plugin offers Also Install In: after Install, the checked Personas get the same files with the same grant, and the sheet shows the result.
import ARCHEngine
import Browsing
import Extensions
import LocalAuthentication
import Plugins
import SwiftUI

/// Settings ▸ Plugins' Ask for Touch ID When Granting Broad Access, off by default: while it is on, a review that grants every website as listed or native apps asks for Touch ID or the login password before it installs.
enum PluginInstallTouchID {
    static let key = "plugins.asksForTouchIDWhenGrantingBroadAccess"

    static var isOn: Bool { UserDefaults.standard.bool(forKey: key) }

    /// The reason Touch ID states for the grant while the setting is on, or nil when the install asks nothing.
    static func reason(for grant: PluginGrant, pluginName: String) -> String? {
        isOn ? grant.confirmationReason(for: pluginName) : nil
    }
}

/// What the sheet reviews: a staged package, and, for Install Package for <Engine>…, the plugin it joins and the engine it is the version for.
struct PluginReview: Identifiable {
    var id: URL { package.rootURL }
    let package: PluginPackage
    var versionOf: PluginID?
    var engine: EngineKind?
}

/// The store sheet for a package from the Web Store, then the review, then, for a new plugin that asks for another engine's version, the last step, whose Install Package for <Engine>… puts that version's review or the store sheet for it in the sheet's place.
struct PluginInstallSheet: View {
    @ObservedObject var plugins: PluginManager
    /// The sentence that names the Persona the package installs in, with two or more Personas.
    private let personaSentence: String?
    /// Stages packages from the Web Store, for the store sheet and From the Web Store….
    private let webStore: WebStoreInstaller?
    /// Takes the user back to the composer of a plugin that AI wrote, to ask for a change.
    private let askForChanges: (() -> Void)?
    /// The other Personas a new plugin can also install in, for Also Install In, or nil for a sheet without that section.
    private let others: OtherPersonaInstall?
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step
    /// The Personas checked under Also Install In.
    @State private var alsoIn: Set<Persona.ID>

    /// The sheet's first step.
    enum Start {
        case review(PluginReview)
        /// The store sheet, which stages a package from the Web Store for the review.
        case webStore(WebStoreStart)
    }

    /// The step the sheet shows now: the store sheet, a review, a pair's review, or the offer of the other engine's version after an install.
    private enum Step {
        case webStore(WebStoreStart)
        case review(PluginReview)
        /// The plugin installed and asks for the engine's version.
        case installed(PluginID, EngineKind)
        /// The plugin installed here and goes to the Personas checked under Also Install In.
        case copying
        /// What the copies did, then the offer of the engine's version, if the plugin asks for one.
        case copied(PluginCopyResult, versionOffer: (PluginID, EngineKind)?)
    }

    /// `webStore` stages the store sheet's packages; a sheet without one starts with a review and offers no package from the Web Store.
    init(plugins: PluginManager, start: Start, personaSentence: String? = nil, webStore: WebStoreInstaller? = nil, askForChanges: (() -> Void)? = nil,
         others: OtherPersonaInstall? = nil, alsoIn: [Persona.ID] = []) {
        self.plugins = plugins
        self.personaSentence = personaSentence
        self.webStore = webStore
        self.askForChanges = askForChanges
        self.others = others
        _alsoIn = State(initialValue: Set(alsoIn))
        switch start {
        case let .review(review): _step = State(initialValue: .review(review))
        case let .webStore(storeStart): _step = State(initialValue: .webStore(storeStart))
        }
    }

    /// How the review names the Persona from where the install started (Persona rule 7): "Installs in the Persona of “Work / Research” for all its spaces." from a tab or a window, with its space, "Installs in “Work” for all its spaces." from Settings ▸ Plugins, without one, and nil while the default Persona is the only one.
    static func personaSentence(persona: Persona.ID, space: Space?, among personas: [Persona]) -> String? {
        guard let place = BrowserSession.displayedPlace(ofPersona: persona, space: space, among: personas) else { return nil }
        return space == nil ? localized("Installs in \u{201C}\(place)\u{201D} for all its spaces.") : localized("Installs in the Persona of \u{201C}\(place)\u{201D} for all its spaces.")
    }

    /// The review's height, which keeps the sheet within Settings ▸ Plugins: its form scrolls between the header and the buttons.
    static let reviewHeight: CGFloat = 520

    /// Each step gives the sheet a height of its own, never an open one: the store sheet and the last step the height of what they show, and every review, also one that the store sheet staged, the same fixed height, so that its buttons stay at the bottom within the window.
    var body: some View {
        Group {
            switch step {
            case let .webStore(start):
                if let webStore {
                    WebStoreInstallSheet(plugins: plugins, installer: webStore, start: start, close: { dismiss() }) { step = .review($0) }
                        .padding(20)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case let .review(review):
                PluginReviewView(plugins: plugins, review: review, personaSentence: personaSentence, askForChanges: askForChanges, others: others, alsoIn: $alsoIn,
                                 close: { dismiss() }) { id, outcome in
                    finish(id, outcome)
                }
                // A review that takes the last step's place starts with its own sites and choice.
                .id(review.id)
                .frame(height: Self.reviewHeight)
            case let .installed(id, engine):
                VersionLastStep(plugins: plugins, plugin: id, engine: engine, offersWebStore: webStore != nil, close: { dismiss() },
                                review: { step = .review($0) }, storeSheet: { step = .webStore($0) })
                    .padding(20)
                    .fixedSize(horizontal: false, vertical: true)
            case .copying:
                OtherPersonasProgress()
            case let .copied(result, versionOffer):
                OtherPersonasResult(result: result, name: others?.name ?? { _ in "" }) {
                    if case let (id, engine)? = versionOffer { step = .installed(id, engine) } else { dismiss() }
                }
            }
        }
        // A plugin that AI wrote shows its sources wider, as wide as the Settings window, so the sheet stays within it.
        .frame(width: isWrittenByAI ? sectionWidth : 480)
        .interactiveDismissDisabled()
    }

    /// After an install: for a new plugin or a package for one engine, the copies to the Personas checked under Also Install In and their result, then, for a new plugin, the offer of the package for another engine when the plugin asks for one; otherwise the sheet closes. A package for another engine installed from that offer has Also Install In of its own, for the Personas whose copy it can join.
    private func finish(_ id: PluginID, _ outcome: PluginReviewOutcome) {
        let versionOffer = outcome == .newPlugin ? plugins.missingEngine(of: id).map { (id, $0) } : nil
        let reach: OtherPersonaInstall? = switch outcome {
        case .newPlugin: others
        case let .enginePackage(joining, engine): others?.forEnginePackage?(joining, engine)
        case .update: nil
        }
        let targets = reach?.ordered(alsoIn) ?? []
        // The offer's review starts with nothing checked.
        alsoIn = []
        if let reach, !targets.isEmpty {
            step = .copying
            Task { step = .copied(await reach.copy(id, targets), versionOffer: versionOffer) }
        } else if case let (id, engine)? = versionOffer {
            step = .installed(id, engine)
        } else {
            dismiss()
        }
    }

    /// Whether the sheet reviews a plugin that AI wrote.
    private var isWrittenByAI: Bool {
        guard case let .review(review) = step, case .generated = review.package.origin else { return false }
        return true
    }
}

/// What a review installed: a new plugin, an update, or a package for `engine` that joined the plugin with the manifest identifier `joining`.
enum PluginReviewOutcome: Equatable {
    case newPlugin
    case update
    case enginePackage(joining: String, engine: EngineKind)
}

/// The review of one package. For a web extension that matches an installed plugin, the user chooses whether it installs as that plugin's version for an engine or as an update or a separate plugin; for an update of a pair whose versions share the package's identifier, which version it updates.
private struct PluginReviewView: View {
    @ObservedObject var plugins: PluginManager
    let review: PluginReview
    let personaSentence: String?
    let askForChanges: (() -> Void)?
    let others: OtherPersonaInstall?
    @Binding var alsoIn: Set<Persona.ID>
    let close: () -> Void
    /// The installed plugin's identifier, and what the install was.
    let installed: (PluginID, PluginReviewOutcome) -> Void
    @State private var choice: Choice
    @State private var updateTarget: PluginID?
    /// The sites the user grants: at first all that the manifest asks for, except, in an update or a version, those that the installed version asked for and the user left out.
    @State private var sites: Set<MatchPattern>
    /// How a script plugin reaches the sites: at first only in a tab where the user runs one of its commands when its manifest asks for that or asks for every website and has commands, and in an update or a version as the installed grant does.
    @State private var siteAccess: SiteAccess
    /// Why the last install failed.
    @State private var failure: String?
    /// Whether Details shows the full list of what the package asks for and its files, open at first only for a plugin that AI wrote.
    @State private var showsDetails: Bool

    /// How the package installs: as the plugin's version for an engine, or as an update or a plugin of its own.
    private enum Choice: Hashable {
        case version(EngineKind)
        case plugin
    }

    init(plugins: PluginManager, review: PluginReview, personaSentence: String?, askForChanges: (() -> Void)?, others: OtherPersonaInstall?, alsoIn: Binding<Set<Persona.ID>>,
         close: @escaping () -> Void, installed: @escaping (PluginID, PluginReviewOutcome) -> Void) {
        self.plugins = plugins
        self.review = review
        self.personaSentence = personaSentence
        self.askForChanges = askForChanges
        self.others = others
        _alsoIn = alsoIn
        self.close = close
        self.installed = installed
        let choice = (review.engine ?? review.package.suggestedEngine).map(Choice.version) ?? .plugin
        _choice = State(initialValue: choice)
        _updateTarget = State(initialValue: review.package.updates)
        _sites = State(initialValue: Self.offeredSites(review: review, choice: choice, target: review.package.updates, in: plugins))
        _siteAccess = State(initialValue: Self.offeredGrant(review: review, choice: choice, target: review.package.updates, in: plugins).siteAccess)
        if case .generated = review.package.origin { _showsDetails = State(initialValue: true) } else { _showsDetails = State(initialValue: false) }
    }

    private var package: PluginPackage { review.package }

    /// The plugin the package joins as a version for the chosen engine.
    private var joined: InstalledPlugin? {
        guard case .version = choice else { return nil }
        return plugins.plugins.first { $0.id == review.versionOf ?? package.counterpart }
    }

    /// The other Personas the install can reach: every other one for a new plugin, those whose copy of the joined plugin has no package for another engine for a package for one engine, and none for an update or a refused install.
    private var reach: OtherPersonaInstall? {
        guard let others, refusal == nil else { return nil }
        if let joined { return choiceEngine.flatMap { others.forEnginePackage?(joined.manifest.id.rawValue, $0) } }
        return target == nil ? others : nil
    }

    /// The installed plugin the package updates.
    private var target: InstalledPlugin? {
        guard choice == .plugin, review.versionOf == nil else { return nil }
        return updateTarget.flatMap { id in plugins.plugins.first { $0.id == id } }
    }

    /// The installed plugin the package matches, while the review offers to join it.
    private var match: InstalledPlugin? {
        guard review.versionOf == nil, !package.joinableEngines.isEmpty else { return nil }
        return package.counterpart.flatMap { id in plugins.plugins.first { $0.id == id } }
    }

    /// Why the package cannot install as chosen, after which the review offers Cancel only.
    private var refusal: String? {
        if case let .version(engine) = choice, let id = review.versionOf ?? package.counterpart {
            return plugins.versionRefusal(for: package, joining: id, for: engine)
        }
        return target.flatMap { plugins.updateRefusal(for: package, updating: $0.id) }
    }

    var body: some View {
        let manifest = package.manifest
        // The form runs edge to edge, so its sections line up with the header and the buttons, as in the AI and Site Search editors.
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                // As the onboarding window does: the plugin's icon, its name in large bold type, what it does in one plain sentence, and where it comes from in small type.
                HStack(alignment: .center, spacing: 14) {
                    PackageIcon(package: package)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 20, weight: .bold))
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityAddTraits(.isHeader)
                        Text(metaLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if !manifest.summary.isEmpty {
                    Text(manifest.summary)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Where it runs is worth a line only when it does not run on every engine's tabs.
                ForEach(engineNotes, id: \.self) { note in
                    WarningLabel(text: note)
                }
                if let match, let engine = choiceEngine ?? package.joinableEngines.first {
                    Text("This may be the package for \(engine.displayName) of \u{201C}\(name(of: match))\u{201D}, which runs on \(EngineKind.tabsList(match.engines)) tabs. Arch can show the two as one plugin.", bundle: .module)
                        .foregroundStyle(.secondary)
                }
                if let target, let warning = otherSourceWarning(for: target) {
                    WarningLabel(text: warning)
                }
                if let target, let warning = package.proofWarning(updating: target) {
                    WarningLabel(text: warning)
                }
                if let target, refusal == nil {
                    let lost = EngineKind.allCases.filter { engine in
                        guard target.engines.contains(engine), case .refused? = package.engineChecks[engine] else { return false }
                        return true
                    }
                    ForEach(lost, id: \.self) { engine in
                        WarningLabel(text: localized("\(engine.displayName) tabs lose \u{201C}\(name(of: target))\u{201D}."))
                    }
                }
                if let joined, let engine = choiceEngine, refusal == nil, let takeover = plugins.versionTakeover(for: package, joining: joined.id, for: engine) {
                    WarningLabel(text: takeover)
                }
                if let joined, review.versionOf != nil, refusal == nil, differsInNameOrDeveloper(from: joined) {
                    WarningLabel(text: localized("Its name or developer differs from \u{201C}\(name(of: joined))\u{201D}. Join only if both come from the same developer."))
                }
                if let refusal {
                    Text(refusal)
                        .foregroundStyle(.red)
                }
            }
            .padding([.horizontal, .top], 20)
            // The form scrolls between the header and the buttons, so its edges show where scrolled content ends, as in the AI editors.
            Divider()
            Form {
                if let composition {
                    Section(localized("Requests")) {
                        ForEach(composition.requests.indices, id: \.self) { Text(composition.requests[$0]) }
                    }
                }
                if let match {
                    Section {
                        Picker(localized("Install"), selection: $choice) {
                            ForEach(package.joinableEngines, id: \.self) { engine in
                                Text("Install as the package for \(engine.displayName)", bundle: .module).tag(Choice.version(engine))
                            }
                            Text(package.updates == match.id ? localized("Update \u{201C}\(name(of: match))\u{201D}") : localized("Install as a separate plugin")).tag(Choice.plugin)
                        }
                        .pickerStyle(.radioGroup)
                        .labelsHidden()
                        .accessibilityLabel(localized("Install"))
                    }
                }
                if choice == .plugin, package.updateChoices.count > 1 {
                    Section {
                        Picker(localized("Update"), selection: $updateTarget) {
                            ForEach(package.updateChoices, id: \.self) { id in
                                Text(versionTitle(of: id)).tag(Optional(id))
                            }
                        }
                    }
                }
                Section(localized("It Can")) {
                    ForEach(abilities, id: \.text) { ability in
                        Label {
                            RequestRow(text: ability.text, isNew: ability.isNew)
                        } icon: {
                            Image(systemName: ability.symbol)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                // A new plugin goes to other Personas, and a package for one engine to those whose copy of the plugin it can join; an update stays in this one.
                if let reach, !reach.candidates.isEmpty {
                    AlsoInstallSection(others: reach, manifestIDs: joined == nil ? [manifest.id.rawValue] : [], joinsPlugin: joined != nil, selection: $alsoIn)
                }
                // Everything else stays folded: each site with its switch, the extension's API names, and the package's files. A plugin that AI wrote shows them open, since its code is what the user reviews.
                Section {
                    DisclosureGroup(localized("Details"), isExpanded: $showsDetails) {
                Section(localized("Access")) {
                    let permissions = PluginPermission.allCases.filter(manifest.permissions.contains)
                    if permissions.isEmpty && manifest.sites.isEmpty && manifest.extensionPermissions.isEmpty {
                        Text("None", bundle: .module)
                    }
                    ForEach(permissions, id: \.self) { permission in
                        RequestRow(text: permission == .network ? localized("Send requests to \(manifest.network.map(\.description).joined(separator: ", "))") : permission.browserSummary,
                                   isNew: target.map { !$0.manifest.permissions.contains(permission) || (permission == .network && $0.manifest.network != manifest.network) } ?? false)
                    }
                    if let summary = manifest.aiDataSummary {
                        RequestRow(text: summary, isNew: target.map { !manifest.aiDataKinds.isSubset(of: $0.manifest.aiDataKinds) } ?? false)
                    }
                    if let summary = manifest.extensionPermissionsSummary {
                        RequestRow(text: summary, isNew: target.map { !Set(manifest.extensionPermissions).isSubset(of: $0.manifest.extensionPermissions) } ?? false)
                    }
                    ForEach(manifest.sites, id: \.self) { site in
                        Toggle(isOn: Binding(get: { sites.contains(site) }, set: { if $0 { sites.insert(site) } else { sites.remove(site) } })) {
                            RequestRow(text: site.accessSummary, isNew: target.map { !$0.manifest.sites.contains(site) } ?? false)
                            Text(site.description)
                        }
                    }
                    // Only a script plugin's sites follow Arch's site access; a web extension's engines keep its own.
                    if package.kind == .script, !manifest.sites.isEmpty, let summary = SiteAccess.whenInvoked.summary {
                        if manifest.siteAccess == .whenInvoked {
                            Text(summary)
                        } else if Self.offeredGrant(review: review, choice: choice, target: updateTarget, in: plugins).offersSiteAccessSwitch(for: manifest, kind: package.kind) {
                            Toggle(summary, isOn: Binding(get: { siteAccess == .whenInvoked }, set: { siteAccess = $0 ? .whenInvoked : .listedSites }))
                        }
                    }
                }
                Section(localized("Files")) {
                    ForEach(package.files, id: \.self) { path in
                        if composition == nil {
                            Text(path).font(.system(.body, design: .monospaced))
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(path).font(.system(.body, design: .monospaced).weight(.semibold))
                                Text(package.text(of: path) ?? "")
                                    .font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            if let failure {
                Text(failure)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
            }
            // Ask for Changes… goes back to the composer rather than ending the sheet, so it leads, as Don’t Ask Again does in the last step.
            HStack {
                if let askForChanges {
                    Button(localized("Ask for Changes\u{2026}"), action: askForChanges)
                }
                Spacer()
                Button(localized("Cancel"), role: .cancel) {
                    plugins.discard(package)
                    close()
                }
                .keyboardShortcut(.cancelAction)
                if refusal == nil {
                    if let joined {
                        // A version installs on or off as the plugin it joins is.
                        Button(localized("Install")) { install(isEnabled: joined.isEnabled) }
                            .keyboardShortcut(.defaultAction)
                    } else if let target {
                        Button(localized("Update")) { install(isEnabled: target.isEnabled) }
                            .keyboardShortcut(.defaultAction)
                    } else {
                        // A new plugin installs turned on: the user installs it to use it, and Settings ▸ Plugins turns it off.
                        Button(localized("Install")) { install(isEnabled: true) }
                            .keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding([.horizontal, .bottom], 20)
        }
        .onChange(of: choice) { offerGrant() }
        .onChange(of: updateTarget) { offerGrant() }
    }

    /// The engine of the chosen version, if the choice is one.
    private var choiceEngine: EngineKind? {
        guard case let .version(engine) = choice else { return nil }
        return engine
    }

    private var title: String {
        let name = package.manifest.name
        if let joined, let engine = choiceEngine { return localized("Install the Package for \(engine.displayName) of \u{201C}\(self.name(of: joined))\u{201D}?") }
        if let target {
            guard let engine = target.pairEngine else { return localized("Update \u{201C}\(name)\u{201D}?") }
            return localized("Update the Package for \(engine.displayName) of \u{201C}\(self.name(of: target))\u{201D}?")
        }
        return name
    }

    /// The version and where the package comes from, as one short line under the name, with the Persona it installs in while there are several.
    private var metaLine: String {
        let line = localized("Version \(package.manifest.version) \u{00B7} \(origin.prefix(1).uppercased() + origin.dropFirst())")
        guard let personaSentence else { return line }
        return line + "\n" + personaSentence
    }

    /// Where the package runs, only when some engine cannot run it: which engines run it and why the others cannot.
    private var engineNotes: [String] {
        let checks = package.engineChecks
        guard package.kind == .webExtension, !EngineKind.allCases.allSatisfy({ checks[$0] == .runs }) else { return [] }
        return plugins.engineNotes(of: package)
    }

    /// What the plugin can do, in a few plain lines: its sites in one sentence, then each permission it asks for, then AI. Extension API names and each site's switch stay in Details.
    private var abilities: [Ability] {
        let manifest = package.manifest
        var lines: [Ability] = []
        let granted = manifest.sites.filter(sites.contains)
        if let brief = MatchPattern.briefAccessSummary(of: granted) {
            lines.append(Ability(symbol: "globe", text: brief, isNew: target.map { installed in granted.contains { !installed.manifest.sites.contains($0) } } ?? false))
        }
        for permission in PluginPermission.allCases where manifest.permissions.contains(permission) {
            let text = permission == .network ? localized("Send requests to \(manifest.network.map(\.description).joined(separator: ", "))") : permission.browserSummary
            let isNew = target.map { !$0.manifest.permissions.contains(permission) || (permission == .network && $0.manifest.network != manifest.network) } ?? false
            lines.append(Ability(symbol: permission.reviewSymbol, text: text, isNew: isNew))
        }
        if let summary = manifest.aiDataSummary {
            lines.append(Ability(symbol: "sparkles", text: summary, isNew: target.map { !manifest.aiDataKinds.isSubset(of: $0.manifest.aiDataKinds) } ?? false))
        }
        if lines.isEmpty {
            lines.append(Ability(symbol: "checkmark.circle", text: localized("Nothing beyond its own pages"), isNew: false))
        }
        return lines
    }

    /// One line of what the plugin can do.
    private struct Ability {
        let symbol: String
        let text: String
        let isNew: Bool
    }

    /// The name of the plugin, or of the pair it is a version of.
    private func name(of plugin: InstalledPlugin) -> String {
        plugins.leadVersion(of: plugin.id)?.manifest.name ?? plugin.manifest.name
    }

    /// "The Chromium Version", for a version of a pair, or the plugin's name.
    private func versionTitle(of id: PluginID) -> String {
        guard let plugin = plugins.plugins.first(where: { $0.id == id }) else { return id.rawValue }
        return plugin.pairEngine.map { localized("The Package for \($0.displayName)") } ?? plugin.manifest.name
    }

    /// How AI wrote the package, if it did.
    private var composition: PluginComposition? {
        guard case let .generated(composition) = package.origin else { return nil }
        return composition
    }

    /// Where the package came from, as the subtitle says it.
    private var origin: String {
        switch package.origin {
        case .bundled: return localized("built into Arch")
        case let .file(url): return localized("from \(url.lastPathComponent)")
        case .webStore: return localized("from the Web Store")
        case let .generated(composition): return localized("written by AI with \(composition.model)")
        }
    }

    /// The warning for a package that updates the installed plugin from another place: another file than the one it was installed from, or a file for a plugin that AI wrote.
    private func otherSourceWarning(for installed: InstalledPlugin) -> String? {
        let installedName = name(of: installed)
        switch (installed.origin, package.origin) {
        case let (.file(source), .file(packageSource)) where packageSource.standardizedFileURL.path == source.standardizedFileURL.path:
            return nil
        case let (.file(source), _):
            return localized("This package replaces \u{201C}\(installedName)\u{201D}, which you installed from \(source.lastPathComponent), and takes over its data. Update only if both come from the same developer.")
        case (.generated, .file):
            return localized("This package replaces \u{201C}\(installedName)\u{201D}, which AI wrote, and takes over its data. Update only if you made this package from it.")
        default:
            return nil
        }
    }

    /// Whether the package's name, compared without case and spaces at either end, or a developer field that both manifests give differs from the plugin's.
    private func differsInNameOrDeveloper(from plugin: InstalledPlugin) -> Bool {
        let trimmed = { (name: String) in name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let manifest = package.manifest
        return trimmed(manifest.name) != trimmed(plugin.manifest.name) || [(manifest.author, plugin.manifest.author), (manifest.homepage, plugin.manifest.homepage)].contains { pair in
            guard let mine = pair.0, let theirs = pair.1 else { return false }
            return mine != theirs
        }
    }

    /// The sites the review offers at first (`offeredGrant(review:choice:target:in:)`).
    private static func offeredSites(review: PluginReview, choice: Choice, target: PluginID?, in plugins: PluginManager) -> Set<MatchPattern> {
        Set(offeredGrant(review: review, choice: choice, target: target, in: plugins).sites)
    }

    /// The grant the review offers at first: for an update, or a version, as an update of the installed plugin would offer it; otherwise as a new plugin's (`PluginGrant(offeredBy:kind:)`).
    private static func offeredGrant(review: PluginReview, choice: Choice, target: PluginID?, in plugins: PluginManager) -> PluginGrant {
        let manifest = review.package.manifest
        var installedID = review.versionOf == nil ? target : nil
        if case .version = choice { installedID = review.versionOf ?? review.package.counterpart }
        let installed = installedID.flatMap { id in plugins.plugins.first { $0.id == id } }
        return installed.map { PluginGrant(updating: $0, to: manifest) } ?? PluginGrant(offeredBy: manifest, kind: review.package.kind)
    }

    /// Offers the sites and the site access again for the chosen way to install.
    private func offerGrant() {
        let grant = Self.offeredGrant(review: review, choice: choice, target: updateTarget, in: plugins)
        sites = Set(grant.sites)
        siteAccess = grant.siteAccess
    }

    /// Installs with every permission the manifest asks for, the chosen sites, and for a script plugin the chosen site access, after Touch ID for a grant of every website as listed or of native apps while the setting asks for it.
    private func install(isEnabled: Bool) {
        var package = package
        package.updates = target?.id
        let grant = PluginGrant(permissions: package.manifest.permissions, sites: package.manifest.sites.filter(sites.contains),
                                siteAccess: package.kind == .script ? siteAccess : .listedSites, network: package.manifest.network)
        let version = joined?.id
        let engine = choiceEngine
        let outcome: PluginReviewOutcome = if let joined, let engine { .enginePackage(joining: joined.manifest.id.rawValue, engine: engine) } else if target == nil { .newPlugin } else { .update }
        Task {
            if let reason = PluginInstallTouchID.reason(for: grant, pluginName: package.manifest.name) {
                guard await Self.authorize(reason) else { return }
            }
            do {
                installed(try plugins.install(package, grant: grant, isEnabled: isEnabled, asVersionOf: version, for: engine), outcome)
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    /// Touch ID or the login password through LocalAuthentication.
    private static func authorize(_ reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

/// The install sheet's last step for a new plugin that asks for another engine's version: the note, Install Package for <Engine>…, which reviews the chosen package in the sheet's place or, with From the Web Store…, puts the store sheet there, Don't Ask Again, which dismisses the note for the engine, and Done, which leaves the note in Settings and on the engine's tabs.
private struct VersionLastStep: View {
    @ObservedObject var plugins: PluginManager
    let plugin: PluginID
    let engine: EngineKind
    /// Whether Install Package for <Engine>… offers From the Web Store….
    let offersWebStore: Bool
    let close: () -> Void
    let review: (PluginReview) -> Void
    let storeSheet: (WebStoreStart) -> Void
    /// Why the chosen package could not be staged.
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let installed = plugins.plugins.first(where: { $0.id == plugin }) {
                Text("\u{201C}\(installed.manifest.name)\u{201D} is installed.", bundle: .module)
                    .font(.system(size: 17, weight: .bold))
                Text(versionNote(for: installed, engine: engine))
                    .foregroundStyle(.secondary)
            }
            if let failure {
                Text(failure)
                    .foregroundStyle(.red)
            }
            HStack {
                Button(localized("Don\u{2019}t Ask Again")) {
                    plugins.dismissVersionNote(of: plugin, for: engine)
                    close()
                }
                Spacer()
                InstallVersionMenu(engine: engine, offersWebStore: offersWebStore) { source in
                    guard let installed = plugins.plugins.first(where: { $0.id == plugin }) else { return }
                    guard source == .file else { return storeSheet(WebStoreStart(versionOf: plugin, engine: engine)) }
                    chooseVersionPackage(of: installed, for: engine, in: plugins, over: NSApp.keyWindow) { result in
                        switch result {
                        case let .success(package)?: review(PluginReview(package: package, versionOf: plugin, engine: engine))
                        case let .failure(error)?: failure = error.localizedDescription
                        case nil: break
                        }
                    }
                }
                Button(localized("Done"), action: close)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// The note of a plugin that asks for the engine's version, such as "It runs on WebKit tabs. Its developer may offer a separate version for Chromium; install it to use “Reader” on Chromium tabs too."
func versionNote(for plugin: InstalledPlugin, engine: EngineKind) -> String {
    localized("It runs on \(EngineKind.tabsList(plugin.engines)) tabs. Its developer may offer a separate package for \(engine.displayName); install it to use \u{201C}\(plugin.manifest.name)\u{201D} on \(engine.displayName) tabs too.")
}

/// Where Install Package for <Engine>… takes the version's package from.
enum PackageSource {
    /// A folder or file that the open panel chooses.
    case file
    /// The store sheet.
    case webStore
}

/// Install Package for <Engine>…: a menu with From a File… and From the Web Store…, or a button for the file alone without the store.
struct InstallVersionMenu: View {
    let engine: EngineKind
    var offersWebStore = true
    let choose: (PackageSource) -> Void

    var body: some View {
        let title = localized("Install Package for \(engine.displayName)\u{2026}")
        if offersWebStore {
            Menu(title) {
                Button(localized("From a File\u{2026}")) { choose(.file) }
                Button(localized("From the Web Store\u{2026}")) { choose(.webStore) }
            }
            .fixedSize()
        } else {
            Button(title) { choose(.file) }
        }
    }
}

/// Asks with an open panel over `window` for the package of the plugin's version for the engine, of the engine's package types, and stages it. `staged` gets nil when the user cancels the panel.
@MainActor
func chooseVersionPackage(of plugin: InstalledPlugin, for engine: EngineKind, in plugins: PluginManager, over window: NSWindow?,
                          staged: @escaping (Result<PluginPackage, any Error>?) -> Void) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowedContentTypes = plugins.packageTypes(forVersionOf: plugin.id, for: engine)
    let name = plugins.leadVersion(of: plugin.id)?.manifest.name ?? plugin.manifest.name
    panel.message = localized("Choose the package for \(engine.displayName) of \u{201C}\(name)\u{201D}.")
    panel.prompt = localized("Review")
    let finish = { (response: NSApplication.ModalResponse) in
        guard response == .OK, let url = panel.url else { return staged(nil) }
        Task {
            do {
                staged(.success(try await plugins.stage(url)))
            } catch {
                staged(.failure(error))
            }
        }
    }
    if let window {
        panel.beginSheetModal(for: window, completionHandler: finish)
    } else {
        panel.begin(completionHandler: finish)
    }
}

extension EngineKind {
    /// The engines' names as a sentence lists them, in the order of `EngineKind`, such as "WebKit and Chromium".
    static func tabsList(_ engines: Set<EngineKind>) -> String {
        let names = allCases.filter(engines.contains).map(\.displayName)
        guard let last = names.last else { return localized("no") }
        guard names.count > 1 else { return last }
        return localized("\(names.dropLast().joined(separator: localized(", "))) and \(last)")
    }
}

/// A warning in the review's header: an orange outlined triangle beside text in the primary color, since orange text falls below the contrast that body text needs.
private struct WarningLabel: View {
    let text: String

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
    }
}

/// One thing the plugin asks for, marked when an update asks for it and the installed version did not.
private struct RequestRow: View {
    let text: String
    let isNew: Bool

    var body: some View {
        // The badge's smaller text shares the first line's baseline, also when the text wraps.
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text)
            if isNew {
                Text("New", bundle: .module)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.2)))
            }
        }
    }
}

extension PluginPermission {
    /// The symbol beside the permission in the review's It Can section.
    fileprivate var reviewSymbol: String {
        switch self {
        case .tabs, .renameTabs, .manageTabs: "square.on.square"
        case .clipboard: "doc.on.clipboard"
        case .nativeMessaging: "app.connected.to.app.below.fill"
        case .ai: "sparkles"
        case .downloads, .renameDownloads: "arrow.down.circle"
        case .notifications: "bell"
        case .network: "network"
        case .history: "clock"
        case .agentBrowse: "cursorarrow.rays"
        }
    }
}

/// The package's own icon beside its name, the largest that a web extension's `manifest.json` lists under `icons`, or a puzzle piece on a box tile.
private struct PackageIcon: View {
    let package: PluginPackage

    var body: some View {
        if let image = Self.image(in: package.rootURL) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: 48, height: 48)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 22, weight: .medium))
                .frame(width: 48, height: 48)
                .archBox(cornerRadius: 12)
                .accessibilityHidden(true)
        }
    }

    private static func image(in root: URL) -> NSImage? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let icons = object["icons"] as? [String: String],
              let path = icons.max(by: { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) })?.value else { return nil }
        let url = root.appendingPathComponent(path).standardizedFileURL
        // Only a file inside the package.
        guard url.path.hasPrefix(root.standardizedFileURL.path + "/") else { return nil }
        return NSImage(contentsOf: url)
    }
}
