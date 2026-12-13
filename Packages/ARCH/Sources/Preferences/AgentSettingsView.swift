// Settings ▸ AI ▸ Agents controls in-app session mode, the instructions for every task, and outside programs' access (`docs/agents.md`).
// Under its intro it shows what most people change: where new sessions start and what they reach, the instructions, Allow Outside Clients, and the programs with access, each with Revoke and its access folded under the row.
// Advanced folds the rest: where handed-off pages show, history search, Codex's copy of conversations, Claude Code's connected apps, the timeouts, Touch ID, page instructions, the command-line tools with their PATH links and MCP configurations, the entry skill for Claude Code and Codex, and the activity log.
// The activity log groups entries by day and filters by client and site; Clear Activity removes them.
// Notices explain when `agent.json` was set aside, its key could not be read, or the agent socket cannot listen.
import Agent
import AgentControl
import AI
import AppKit
import Browsing
import SwiftUI

/// Settings ▸ AI ▸ Agents: the agent sessions, outside clients' access, the command-line tools and skills, the grants, and the activity log.
struct AgentSettingsPage: View {
    @ObservedObject var service: AgentService
    @ObservedObject var activity: AgentActivityLog
    var hookName: (UUID) -> String? = { _ in nil }
    @State private var isChangingAccess = false
    @State private var accessError: String?
    @State private var clientFilter: String?
    @State private var siteFilter: String?

    /// The most entries the page lists at once, newest first, so that a busy log does not slow the window.
    private static let listedEntries = 300

    var body: some View {
        sessionsSection
        AgentInstructionsSection(service: service)
        outsideClientsSection
        grantsSection
        AdvancedSection {
            advancedSessionRows
            advancedTimingRows
            AgentSiteInstructionsRows(service: service)
            AgentCommandLineToolsSection()
            AgentSkillsSection()
            activityRows
        }
    }

    // MARK: Sessions

    /// The page's first section, under its intro: a notice about `agent.json` when there is one, and where new sessions start and what they reach.
    private var sessionsSection: some View {
        Section {
            if let notice = settingsNotice {
                Text(notice).foregroundStyle(.secondary)
                if case .keyUnavailable = service.state {
                    Button(localized("Try Again")) { service.retryReadingSettings() }
                }
            }
            Group {
                Picker(localized("New sessions start in"), selection: Binding(get: { service.newSessionMode }, set: service.setNewSessionMode)) {
                    ForEach(AgentAccessLevel.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
                }
                Picker(localized("New sessions reach"), selection: Binding(get: { service.settings.newSessionTabRange }, set: service.setNewSessionTabRange)) {
                    ForEach(AgentTabRange.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
                }
            }
            .disabled(!service.canChangeSettings)
        } header: {
            SettingsIntro(symbol: "sparkles", title: localized("Agents"), message: localized("Choose how much agents can do on their own."))
        } footer: {
            formFootnote(localized("You can change a session\u{2019}s mode at any time while it runs."))
        }
    }

    /// Where handed-off pages show, history search, Codex's copy, and Claude Code's connected apps, as rows of the Advanced section.
    @ViewBuilder private var advancedSessionRows: some View {
        AgentAdvancedHeading(localized("Agent Sessions"))
        Group {
            Picker(localized("Show pages handed to you in"), selection: Binding(get: { service.settings.handOffPlace }, set: service.setHandOffPlace)) {
                ForEach(AgentHandOffPlace.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
            }
            Toggle(localized("Let Agents Search Your History"), isOn: Binding(get: { service.settings.inAppAgentsSearchHistory }, set: service.setInAppAgentsSearchHistory))
            Toggle(localized("Keep a Copy of Agent Chats in Codex"), isOn: Binding(get: { service.keepsCodexCopy }, set: service.setKeepsCodexCopy))
                .help(localized("Codex keeps its own copy of each agent chat, with the pages the agent read. Arch deletes it with the session unless this is on."))
            Toggle(localized("Let Agents Use Claude Code\u{2019}s Connected Apps"), isOn: Binding(get: { service.settings.inAppAgentsUseToolServers }, set: service.setInAppAgentsUseToolServers))
                .help(localized("Claude Code\u{2019}s own MCP servers, such as its claude.ai connectors, join sessions that start after you turn this on, and follow the session\u{2019}s mode."))
        }
        .disabled(!service.canChangeSettings)
        formFootnote(localized("Sessions a program starts begin at the access you gave it. Claude Code\u{2019}s connected apps, and an agent installing a skill for Claude Code or Codex, follow the session\u{2019}s mode: Read Only refuses, Ask Before Acting asks first, and the other modes go ahead."))
    }

    /// How long cards, waiting calls, and Arch's tools wait, and Touch ID for programs, as rows of the Advanced section.
    @ViewBuilder private var advancedTimingRows: some View {
        AgentAdvancedHeading(localized("Waiting and Confirming"))
        Group {
            Picker(localized("Cards wait for"), selection: Binding(get: { service.settings.inAppApprovalMinutes }, set: service.setInAppApprovalMinutes)) {
                ForEach(Self.choices(AgentLimits.inAppApprovalMinuteChoices, including: service.settings.inAppApprovalMinutes), id: \.self) { Text(Self.minutes($0)).tag($0) }
            }
            Picker(localized("Arch\u{2019}s tools may take to start"), selection: Binding(get: { service.settings.toolServerStartSeconds }, set: service.setToolServerStartSeconds)) {
                ForEach(Self.choices(AgentLimits.toolServerStartSecondChoices, including: service.settings.toolServerStartSeconds), id: \.self) { Text(Self.seconds($0)).tag($0) }
            }
            Picker(localized("Program requests wait for"), selection: Binding(get: { service.settings.outsideApprovalMinutes }, set: service.setOutsideApprovalMinutes)) {
                ForEach(Self.choices(AgentLimits.outsideApprovalMinuteChoices, including: service.settings.outsideApprovalMinutes), id: \.self) { Text(Self.minutes($0)).tag($0) }
            }
            Picker(localized("A waiting call answers after"), selection: Binding(get: { service.settings.callAnswerSeconds }, set: service.setCallAnswerSeconds)) {
                ForEach(Self.choices(AgentLimits.callAnswerSecondChoices, including: service.settings.callAnswerSeconds), id: \.self) { Text(Self.seconds($0)).tag($0) }
            }
            Toggle(localized("Ask for Touch ID When Allowing Programs"), isOn: Binding(get: { service.settings.grantsAskForTouchID }, set: service.setGrantsAskForTouchID))
        }
        .disabled(!service.canChangeSettings)
    }

    private var settingsNotice: String? {
        switch service.state {
        case .ready: return nil
        case .reading: return localized("Checking agent settings\u{2026}")
        case .replacedUnreadable: return localized("Arch couldn\u{2019}t read its agent settings, so it set them aside and started over with outside access off and no programs allowed.")
        case .keyUnavailable(let reason): return localized("Arch couldn\u{2019}t unlock its agent settings: \(reason) Until it can, outside access is off, no program has access, new sessions start in Read Only, and Codex keeps its copy of agent chats.")
        }
    }

    // MARK: Outside clients

    private var outsideClientsSection: some View {
        Section {
            Toggle(localized("Allow Outside Clients"), isOn: Binding(get: { service.settings.allowsOutsideClients }, set: setAllowsOutsideClients))
                .disabled(!service.canChangeSettings || isChangingAccess)
                .help(localized("Programs reach Arch through arch-cli and arch-mcp, which come with Arch."))
            if let accessError {
                Text(accessError).font(.callout).foregroundStyle(.red)
            }
            if let problem = service.channelProblem {
                HStack {
                    Text(problem).font(.callout).foregroundStyle(.red)
                    Spacer()
                    Button(localized("Try Again")) { service.retryChannel() }
                }
            }
            if let problem = service.saveProblem {
                Text("Arch couldn\u{2019}t save agent settings.", bundle: .module).font(.callout).foregroundStyle(.red)
                    .help(problem)
            }
        } header: {
            Text("Outside Programs", bundle: .module)
        } footer: {
            formFootnote(localized("Programs you run, such as Claude Code or Codex in a terminal, can ask to use Arch, and you choose what each one may do. Pages a program reads can try to steer it, and Arch cannot stop a program that runs commands on your Mac."))
        }
    }

    private func setAllowsOutsideClients(_ isOn: Bool) {
        isChangingAccess = true
        Task {
            do {
                try await service.setAllowsOutsideClients(isOn)
                accessError = nil
            } catch {
                accessError = error.localizedDescription
            }
            isChangingAccess = false
        }
    }

    // MARK: Grants

    private var grantsSection: some View {
        Section {
            if service.grants.isEmpty {
                Text("No program has access to Arch.", bundle: .module).foregroundStyle(.secondary)
            }
            ForEach(service.grants) { grant in
                // The row shows the program and its state; its access opens under it.
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(details(of: grant)).font(.caption).foregroundStyle(.secondary)
                        if grant.client.reachedThroughShell {
                            Text(AgentClientIdentity.shellNote).font(.caption).foregroundStyle(.secondary)
                        }
                        accessRows(of: grant)
                        if grant.scopes.startTasks {
                            runsPerDayRow(of: grant)
                        }
                    }
                } label: {
                    HStack {
                        Text(grant.client.displayName).fontWeight(.medium)
                            .help(grant.client.executablePath)
                        if service.connectedGrantIDs.contains(grant.id) {
                            Text("Connected", bundle: .module).font(.caption).foregroundStyle(.green)
                        } else {
                            Text(grant.level.localizedTitle).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(localized("Revoke")) { service.revoke(grant.id) }
                    }
                }
            }
            if service.grants.count > 1 {
                HStack {
                    Spacer()
                    Button(localized("Revoke All")) { service.revokeAll() }
                }
            }
        } header: {
            Text("Programs with Access", bundle: .module)
        } footer: {
            formFootnote(localized("Revoking ends a program\u{2019}s access at once, and it asks again next time."))
        }
    }

    /// The grant's access and extra scopes, which the user changes here without revoking the program's access.
    @ViewBuilder private func accessRows(of grant: AgentGrant) -> some View {
        Picker(localized("Access"), selection: Binding(get: { grant.level }, set: { service.setAccess($0, scopes: grant.scopes, for: grant.id) })) {
            ForEach(AgentAccessLevel.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
        }
        .font(.caption)
        LabeledContent {
            Menu(personaSummary(of: grant)) {
                Toggle(String(localized: "All Personas", bundle: service.host.grantLocalizationBundle), isOn: allPersonas(of: grant))
                Divider()
                ForEach(service.host.personas) { persona in
                    Toggle(persona.name, isOn: personaBinding(persona.id, of: grant))
                }
            }
            .fixedSize()
        } label: {
            Text("Personas", bundle: .module).font(.caption).foregroundStyle(.secondary)
        }
        LabeledContent {
            Menu(spaceSummary(of: grant)) {
                Toggle(String(localized: "All Spaces", bundle: service.host.grantLocalizationBundle), isOn: allSpaces(of: grant))
                Divider()
                ForEach(scopeSpaces(of: grant), id: \.space.id) { entry in
                    // A Persona's place reads as "Persona / Space".
                    Toggle("\(entry.persona) / \(entry.space.name)", isOn: spaceBinding(entry.space.id, of: grant))
                }
            }
            .fixedSize()
        } label: {
            Text("Spaces", bundle: .module).font(.caption).foregroundStyle(.secondary)
        }
        Toggle(localized("Search history"), isOn: scope(\.searchHistory, of: grant)).font(.caption)
        Toggle(localized("Start agent tasks"), isOn: scope(\.startTasks, of: grant)).font(.caption)
        Toggle(localized("Watch browser events"), isOn: scope(\.watchEvents, of: grant)).font(.caption)
    }

    private func scope(_ path: WritableKeyPath<AgentGrantScopes, Bool>, of grant: AgentGrant) -> Binding<Bool> {
        Binding(get: { grant.scopes[keyPath: path] }, set: { isOn in
            var scopes = grant.scopes
            scopes[keyPath: path] = isOn
            service.setAccess(grant.level, scopes: scopes, for: grant.id)
        })
    }

    // MARK: Grant scope

    /// The grant's Personas as a set, nil for All Personas; a grant from before explicit scopes reaches its one Persona.
    private func scopePersonas(of grant: AgentGrant) -> Set<UUID>? {
        guard let scope = grant.scope else { return [grant.personaID] }
        return scope.personaIDs
    }

    /// The spaces the grant's Personas hold, each with its Persona's name, which the Spaces menu offers.
    private func scopeSpaces(of grant: AgentGrant) -> [(persona: String, space: AgentSpaceInfo)] {
        grant.allowedPersonas(in: service.host).flatMap { persona in service.host.spaces(in: persona.id).map { (persona.name, $0) } }
    }

    private func personaSummary(of grant: AgentGrant) -> String {
        guard scopePersonas(of: grant) != nil else { return String(localized: "All Personas", bundle: service.host.grantLocalizationBundle) }
        return grant.allowedPersonas(in: service.host).map(\.name).joined(separator: ", ")
    }

    private func spaceSummary(of grant: AgentGrant) -> String {
        guard grant.scope?.spaceIDs != nil else { return String(localized: "All Spaces", bundle: service.host.grantLocalizationBundle) }
        return grant.allowedSpaces(in: service.host).map(\.name).joined(separator: ", ")
    }

    /// Applies a new scope at once; the service refuses one that leaves no space, and asks for Touch ID only while the user's setting is on.
    private func applyScope(personaIDs: Set<UUID>?, spaceIDs: Set<UUID>?, for grant: AgentGrant) {
        Task { await service.setScope(personaIDs: personaIDs, spaceIDs: spaceIDs, for: grant.id) }
    }

    private func allPersonas(of grant: AgentGrant) -> Binding<Bool> {
        Binding(get: { scopePersonas(of: grant) == nil }, set: { isOn in
            applyScope(personaIDs: isOn ? nil : Set(grant.allowedPersonas(in: service.host).prefix(1).map(\.id)), spaceIDs: grant.scope?.spaceIDs, for: grant)
        })
    }

    private func personaBinding(_ id: UUID, of grant: AgentGrant) -> Binding<Bool> {
        Binding(get: { scopePersonas(of: grant)?.contains(id) ?? true }, set: { isOn in
            var ids = scopePersonas(of: grant) ?? Set(service.host.personas.map(\.id))
            if isOn { ids.insert(id) } else { ids.remove(id) }
            applyScope(personaIDs: ids, spaceIDs: grant.scope?.spaceIDs, for: grant)
        })
    }

    private func allSpaces(of grant: AgentGrant) -> Binding<Bool> {
        Binding(get: { grant.scope?.spaceIDs == nil }, set: { isOn in
            applyScope(personaIDs: scopePersonas(of: grant), spaceIDs: isOn ? nil : Set(grant.allowedSpaces(in: service.host).prefix(1).map(\.id)), for: grant)
        })
    }

    private func spaceBinding(_ id: UUID, of grant: AgentGrant) -> Binding<Bool> {
        Binding(get: { grant.scope?.spaceIDs?.contains(id) ?? true }, set: { isOn in
            var ids = grant.scope?.spaceIDs ?? Set(scopeSpaces(of: grant).map(\.space.id))
            if isOn { ids.insert(id) } else { ids.remove(id) }
            applyScope(personaIDs: scopePersonas(of: grant), spaceIDs: ids, for: grant)
        })
    }

    /// The choices a picker offers, with a value a hand-written `agent.json` set among them in order.
    static func choices(_ values: [Int], including value: Int) -> [Int] {
        values.contains(value) ? values : (values + [value]).sorted()
    }

    static func minutes(_ value: Int) -> String {
        value == 1 ? localized("1 minute") : localized("\(value) minutes")
    }

    static func seconds(_ value: Int) -> String {
        localized("\(value) seconds")
    }

    /// The agent runs `arch-cli agent run` may start a day under the grant, which the user can type or step, labeled as the row's other details are.
    private func runsPerDayRow(of grant: AgentGrant) -> some View {
        let runs = Binding(get: { grant.runsPerDay }, set: { service.setRunsPerDay($0, for: grant.id) })
        return LabeledContent {
            HStack(spacing: 6) {
                TextField(localized("Agent runs a day"), value: runs, format: .number)
                    .labelsHidden()
                    .accessibilityLabel(localized("Agent runs a day"))
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Stepper(localized("Agent runs a day"), value: runs, in: AgentGrant.runsPerDayRange)
                    .labelsHidden()
                    .accessibilityLabel(localized("Agent runs a day"))
            }
        } label: {
            Text("Agent runs a day", bundle: .module).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func details(of grant: AgentGrant) -> String {
        let persona = grant.scope != nil && grant.scope?.personaIDs == nil ? String(localized: "All Personas", bundle: service.host.grantLocalizationBundle) : grant.allowedPersonas(in: service.host).map(\.name).joined(separator: ", ")
        let spaces = grant.allowedSpaces(in: service.host)
        let space = grant.scope?.spaceIDs == nil ? String(localized: "All Spaces", bundle: service.host.grantLocalizationBundle) : spaces.map(\.name).joined(separator: ", ")
        // A Persona's place reads as "Persona / Space".
        var parts = [grant.level.localizedTitle, "\(persona) / \(space)"]
        if grant.scopes.searchHistory { parts.append(localized("searches history")) }
        if grant.scopes.startTasks { parts.append(localized("starts agent tasks")) }
        if grant.scopes.watchEvents { parts.append(localized("watches browser events")) }
        switch grant.expiry {
        case .once: parts.append(String(localized: "Once", bundle: service.host.grantLocalizationBundle))
        case .whenArchQuits: parts.append(localized("until Arch quits"))
        case .whenRevoked: parts.append(String(localized: "Always", bundle: service.host.grantLocalizationBundle))
        case .at(let date): parts.append(localized("until \(AppLocale.string(from: date, date: .abbreviated, time: .shortened))"))
        }
        parts.append(grant.lastUsedAt.map { localized("last used \(AppLocale.string(from: $0, date: .abbreviated, time: .shortened))") } ?? localized("not used yet"))
        return parts.joined(separator: " \u{00B7} ")
    }

    // MARK: Activity

    /// The activity log, as rows of the Advanced section.
    @ViewBuilder private var activityRows: some View {
        let entries = activity.entries.reversed().filter { entry in
            (clientFilter == nil || entry.clientName == clientFilter) && (siteFilter == nil || entry.site == siteFilter)
        }
        let listed = Array(entries.prefix(Self.listedEntries))
        AgentAdvancedHeading(localized("Activity"))
        Group {
            Picker(localized("Client"), selection: $clientFilter) {
                Text("All", bundle: .module).tag(String?.none)
                ForEach(Array(Set(activity.entries.map(\.clientName))).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
            }
            Picker(localized("Site"), selection: $siteFilter) {
                Text("All", bundle: .module).tag(String?.none)
                ForEach(Array(Set(activity.entries.compactMap(\.site))).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
            }
            if listed.isEmpty {
                Text("No activity.", bundle: .module).foregroundStyle(.secondary)
            }
            ForEach(Self.days(of: listed), id: \.day) { day in
                Text(AppLocale.string(from: day.day, date: .complete, time: .omitted)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(day.entries) { entry in
                    HStack(alignment: .firstTextBaseline) {
                        Text(AppLocale.string(from: entry.date, date: .omitted, time: .shortened)).monospacedDigit()
                        Text(entry.hookID.flatMap(hookName) ?? entry.clientName)
                        Spacer()
                        Text(Self.summary(of: entry)).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
            }
            HStack {
                if entries.count > listed.count {
                    Text("Showing the latest \(listed.count) of \(entries.count).", bundle: .module).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(localized("Clear Activity")) { activity.clear() }
                    .disabled(activity.entries.isEmpty)
            }
            formFootnote(localized("Arch keeps \(AgentActivityLog.keptDays) days of what agents did and what you decided, without page text, typed text, addresses' paths, or screenshots."))
        }
    }

    /// One day's activity entries, a group of the activity list.
    private struct Day {
        var day: Date
        var entries: [AgentActivityEntry]
    }

    /// The entries by day, in the order given.
    private static func days(of entries: [AgentActivityEntry]) -> [Day] {
        var days: [Day] = []
        for entry in entries {
            let day = Calendar.current.startOfDay(for: entry.date)
            if days.last?.day == day {
                days[days.count - 1].entries.append(entry)
            } else {
                days.append(Day(day: day, entries: [entry]))
            }
        }
        return days
    }

    private static func summary(of entry: AgentActivityEntry) -> String {
        switch entry.event {
        case .toolCall:
            var parts = [entry.tool ?? localized("unknown tool")]
            if let site = entry.site { parts.append(site) }
            if let rule = entry.rule { parts.append(localized("refused by \(rule)")) } else if let outcome = entry.outcome { parts.append(outcome) }
            return parts.joined(separator: " \u{00B7} ")
        case .granted: return entry.decision == .approvedWithTouchID ? localized("Allowed with Touch ID or password") : localized("Allowed")
        case .firstUse: return localized("First use since Arch started")
        case .revoked: return localized("Revoked")
        case .released: return localized("Gave up its access")
        case .expired: return localized("Access expired")
        case .declined: return localized("Not allowed")
        case .refusedPeer: return localized("Connection refused: \(entry.outcome ?? "")")
        case .agentRun:
            var parts = [localized("Agent run")]
            if let model = entry.model { parts.append(model) }
            if let rule = entry.rule { parts.append(localized("refused: \(rule)")) } else if let outcome = entry.outcome { parts.append(outcome) }
            return parts.joined(separator: " \u{00B7} ")
        }
    }
}

// MARK: - Command-line tools

/// The command-line tools part of Settings ▸ AI ▸ Agents apart from its view, for one bundle and one PATH: the links that Install Command-Line Tools… writes, the links into an Arch bundle that Remove removes, and the sentences that show them. `AgentLinkInstaller` makes every decision about folders and files.
struct AgentCommandLineTools {
    let bundle: AgentBundleLayout
    let installer: AgentLinkInstaller

    /// `searchPath` is the login shell's PATH, since the app's own PATH lacks the folders a shell profile adds.
    init(bundle: AgentBundleLayout, homeFolder: URL, searchPath: String) {
        self.bundle = bundle
        installer = AgentLinkInstaller(homeFolder: homeFolder, searchPath: searchPath)
    }

    /// Whether the bundle holds `arch-cli`. An app run from the build folder has no bundle, and so no tools to link or name.
    static func hasTools(_ bundle: AgentBundleLayout) -> Bool {
        FileManager.default.isExecutableFile(atPath: bundle.cliExecutableURL.path)
    }

    /// Whether macOS runs the bundle from a temporary folder (App Translocation), as it does for a downloaded app opened before it was moved. The folder changes at each launch, so a link, configuration, or skill that names it stops working; Settings then offers neither Install nor Update, nor the configurations.
    static func isTranslocated(_ bundle: AgentBundleLayout) -> Bool {
        bundle.bundleURL.pathComponents.contains("AppTranslocation")
    }

    static var translocatedSentence: String { localized("macOS runs this copy of Arch from a temporary folder that changes at each launch, so Arch gives its path to no other tool. Move Arch to the Applications folder in Finder, then open it again.") }

    /// Both links in the folder that `AgentLinkInstaller` picks from PATH, `~/.local/bin` first.
    func plannedLinks() throws -> [AgentLinkInstaller.Link] {
        AgentLinkInstaller.links(in: try installer.installFolder(named: nil), for: bundle)
    }

    /// Writes the links; the installer checks both places again first.
    func install(_ links: [AgentLinkInstaller.Link]) throws {
        try installer.install(links)
    }

    /// The links into an Arch bundle's `Contents/Helpers` in PATH's folders inside the home folder, each folder once however PATH spells it, and each link with where it points: what Remove removes.
    func installedLinks() -> [AgentLinkInstaller.Link] {
        // Without a named folder, `removalFolders` does not throw.
        let folders = (try? installer.removalFolders(named: nil)) ?? []
        return folders.flatMap { folder in
            AgentLinkInstaller.names.compactMap { name -> AgentLinkInstaller.Link? in
                let location = folder.appendingPathComponent(name)
                guard let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: location.path),
                      AgentLinkInstaller.isArchLink(destination: destination, in: folder) else { return nil }
                return AgentLinkInstaller.Link(location: location, destination: URL(fileURLWithPath: destination, relativeTo: folder).standardizedFileURL)
            }
        }
    }

    /// Removes the links that `installedLinks` lists and returns their locations.
    func removeLinks() throws -> [URL] {
        try installer.remove(from: installer.removalFolders(named: nil))
    }

    /// What the confirmation shows before anything is written: where the tools are, and each link with the file it will point to.
    static func confirmation(for links: [AgentLinkInstaller.Link], bundle: AgentBundleLayout) -> String {
        let folder = links.first?.location.deletingLastPathComponent().path ?? ""
        return ([localized("arch-cli and arch-mcp are in \(bundle.helpersURL.path). Arch links them into \(folder):")] + links.map(line)).joined(separator: "\n")
    }

    static func line(_ link: AgentLinkInstaller.Link) -> String {
        "\(link.location.path) \u{2192} \(link.destination.path)"
    }

    /// What Install says after writing the links: the folder, and each file that PATH reaches first by a link's name and that a terminal runs instead, with Remove and Install again for one that Remove removes.
    func installedSentence(for links: [AgentLinkInstaller.Link]) -> String {
        let folder = links.first?.location.deletingLastPathComponent().path ?? ""
        let shadows = links.compactMap(installer.shadow(of:)).map { shadow in
            shadow.isRemovable
                ? localized("\(shadow.file.path) comes first on your PATH and runs instead; Remove, then Install again, to replace it.")
                : localized("\(shadow.file.path) comes first on your PATH and runs instead.")
        }
        return ([localized("Linked arch-cli and arch-mcp into \(folder).")] + shadows).joined(separator: " ")
    }

    /// The installer's sentence. With no writable folder, Settings has no `--dir`, so the sentence names the bundle's `arch-cli links install --dir`; and Arch reads the login shell's PATH once per launch, so a folder added to PATH counts only after Arch is opened again.
    static func sentence(for failure: AgentLinkInstaller.Failure, bundle: AgentBundleLayout) -> String {
        guard failure == .noFolder else { return failure.message }
        let command = AgentMCPConfiguration.shellCommand([bundle.cliExecutableURL.path, "links", "install", "--dir"]) + " <folder>"
        return AgentLinkInstaller.Failure.noFolderMessage(orElse: localized("run \(command) in a terminal")) + localized(" Arch reads PATH from your login shell once per launch, so quit and reopen Arch after changing it.")
    }

    /// What the section says when it cannot read the login shell's PATH, and so cannot tell which links are there: the bundle's commands that link and unlink with a terminal's PATH.
    static func unreadPathSentence(bundle: AgentBundleLayout) -> String {
        let command = { (action: String) in AgentMCPConfiguration.shellCommand([bundle.cliExecutableURL.path, "links", action]) }
        let install = command("install"), remove = command("remove")
        return localized("Arch could not read PATH from your login shell. In a terminal, \(install) links the tools with that shell's PATH, and \(remove) removes Arch's links.")
    }
}

/// Settings ▸ AI ▸ Agents ▸ Command-Line Tools: where `arch-cli` and `arch-mcp` are, Install Command-Line Tools…, which shows both paths and then links both tools into a folder on the login shell's PATH, Remove, and the MCP configurations for Claude Code and Codex with Copy. Arch never edits another tool's configuration.
struct AgentCommandLineToolsSection: View {
    var bundle = AgentBundleLayout(bundleURL: Bundle.main.bundleURL)
    /// nil until the login shell's PATH is read, and while it cannot be.
    @State private var tools: AgentCommandLineTools?
    @State private var isReadingPath = true
    @State private var installed: [AgentLinkInstaller.Link] = []
    @State private var pendingLinks: [AgentLinkInstaller.Link] = []
    @State private var isConfirmingInstall = false
    @State private var outcome: String?
    @State private var problem: String?

    /// The configurations shown; `arch-cli mcp-config` also prints the JSON other MCP clients read.
    private static let configurations: [AgentMCPConfigurationFormat] = [.claude, .codex]

    var body: some View {
        // Rows of the page's Advanced section, under their own heading.
        Group {
            AgentAdvancedHeading(localized("Command-Line Tools"))
            if AgentCommandLineTools.hasTools(bundle) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("arch-cli and arch-mcp are in", bundle: .module)
                    AgentPathText(bundle.helpersURL.path)
                }
                .task { await readTools() }
                .windowCard(isPresented: $isConfirmingInstall, card: {
                    .confirm(title: localized("Install Command-Line Tools?"), message: AgentCommandLineTools.confirmation(for: pendingLinks, bundle: bundle),
                             action: localized("Install"), symbol: "terminal")
                }) { answer in
                    if answer?.isAction == true { install(pendingLinks) }
                }
                linksRow
                if AgentCommandLineTools.isTranslocated(bundle) {
                    Text(AgentCommandLineTools.translocatedSentence).foregroundStyle(.secondary)
                } else {
                    ForEach(Self.configurations, id: \.self) { format in
                        configurationRow(format)
                    }
                }
            } else {
                Text("This copy of Arch does not run from an app bundle, so it has no arch-cli or arch-mcp to link or configure.", bundle: .module).foregroundStyle(.secondary)
            }
            formFootnote(localized("Install links both tools into a folder on your PATH inside your home folder, ~/.local/bin first, so that terminals and agents run them by name; Arch replaces and removes only links into Arch. Arch never edits Claude Code's or Codex's settings: run the Claude Code command in a terminal, or add the table to Codex's config.toml. Either reaches Arch only while Allow Outside Clients is on."))
        }
    }

    @ViewBuilder private var linksRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isReadingPath {
                Text("Reading PATH from your login shell\u{2026}", bundle: .module).foregroundStyle(.secondary)
            } else if tools == nil {
                Text("Arch could not check the links on your PATH.", bundle: .module).foregroundStyle(.secondary)
            } else if installed.isEmpty {
                Text("Not linked into a folder on your PATH.", bundle: .module).foregroundStyle(.secondary)
            } else {
                Text("Linked on your PATH:", bundle: .module)
                ForEach(installed, id: \.location.path) { AgentPathText(AgentCommandLineTools.line($0)) }
            }
            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            } else if let outcome {
                Text(outcome).font(.callout).foregroundStyle(.secondary)
            }
        }
        HStack {
            Spacer()
            Button(localized("Remove")) { remove() }
                .disabled(isReadingPath || installed.isEmpty)
            if !AgentCommandLineTools.isTranslocated(bundle) {
                Button(localized("Install Command-Line Tools\u{2026}")) { Task { await prepareInstall() } }
                    .disabled(isReadingPath)
            }
        }
    }

    private func configurationRow(_ format: AgentMCPConfigurationFormat) -> some View {
        let text = AgentMCPConfiguration.text(format, mcpPath: bundle.mcpExecutableURL.path)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(format.title)
                Spacer()
                Button(localized("Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            AgentPathText(text)
        }
    }

    /// Reads the login shell's PATH and the links already on it. A failed read leaves `tools` nil, and Install reads again.
    private func readTools() async {
        isReadingPath = true
        defer { isReadingPath = false }
        guard let home = AgentLinkInstaller.userHomeFolder else {
            problem = localized("Arch could not read your home folder.")
            return
        }
        guard let searchPath = await AILoginShell.path() else {
            problem = AgentCommandLineTools.unreadPathSentence(bundle: bundle)
            return
        }
        let tools = AgentCommandLineTools(bundle: bundle, homeFolder: home, searchPath: searchPath)
        self.tools = tools
        installed = tools.installedLinks()
    }

    /// Picks the folder and shows both paths for confirmation before anything is written.
    private func prepareInstall() async {
        outcome = nil
        problem = nil
        if tools == nil { await readTools() }
        guard let tools else { return }
        do {
            pendingLinks = try tools.plannedLinks()
            isConfirmingInstall = true
        } catch {
            problem = sentence(for: error)
        }
    }

    private func install(_ links: [AgentLinkInstaller.Link]) {
        guard let tools, !links.isEmpty else { return }
        do {
            try tools.install(links)
            outcome = tools.installedSentence(for: links)
            problem = nil
        } catch {
            problem = sentence(for: error)
        }
        installed = tools.installedLinks()
    }

    private func remove() {
        guard let tools else { return }
        outcome = nil
        problem = nil
        do {
            let removed = try tools.removeLinks()
            outcome = removed.isEmpty ? localized("No links to Arch's tools were found.") : localized("Removed \(AppLocale.list(removed.map(\.path))).")
        } catch {
            problem = sentence(for: error)
        }
        installed = tools.installedLinks()
    }

    private func sentence(for error: Error) -> String {
        (error as? AgentLinkInstaller.Failure).map { AgentCommandLineTools.sentence(for: $0, bundle: bundle) } ?? error.localizedDescription
    }
}

// MARK: - Skills

/// The skills part of Settings ▸ AI ▸ Agents apart from its view, for one bundle and the login shell's environment: where the entry skill goes for Claude Code and Codex, its state there, what each row offers, and the sentences the section shows. `AgentSkillInstaller` makes every decision about folders and files.
struct AgentSkillPlaces {
    /// The rows that offer Install: Claude Code's skill folder, and Codex's in `$HOME/.agents/skills` only, since Codex lists the skill twice when the folder under `CODEX_HOME` holds a copy too.
    static let targets: [AgentSkillInstaller.Target] = [.claude, .codex]

    /// The bundle's `arch-cli`, which the skill names.
    let cliPath: String
    let skill: AgentSkill
    let installer: AgentSkillInstaller
    /// Whether macOS runs the bundle from a temporary folder, whose `arch-cli` path a skill must not name.
    let isTranslocated: Bool

    /// `environment` is the login shell's, since the app's own lacks the `CLAUDE_CONFIG_DIR` and `CODEX_HOME` that a profile exports; `accountHomeFolder` stands in for an unset `HOME`.
    init(bundle: AgentBundleLayout, accountHomeFolder: URL, environment: [String: String]) {
        cliPath = bundle.cliExecutableURL.path
        skill = AgentHarness.entrySkill(cliPath: cliPath)
        installer = AgentSkillInstaller(accountHomeFolder: accountHomeFolder, environment: environment)
        isTranslocated = AgentCommandLineTools.isTranslocated(bundle)
    }

    /// A row of the section: a tool's folder and the state there, or why the folder cannot be named, with the buttons the row offers and its sentence.
    struct Row: Equatable {
        var target: AgentSkillInstaller.Target
        var place: Place
        var actions: [Action]
        var sentence: String

        var destination: AgentSkillInstaller.Destination? {
            guard case .found(let destination, _) = place else { return nil }
            return destination
        }
    }

    /// Claude Code's and Codex's rows, and the folder under `CODEX_HOME` while it holds a skill of that name, as `arch-cli skills install --target codex-home` writes it, since Codex reads that one too, unless it is Codex's row's folder itself. That row offers only Remove, and Codex's row offers no Install meanwhile, which would add a copy that Codex lists twice. A translocated bundle offers neither Install nor Update.
    func rows() -> [Row] {
        var rows = Self.targets.map(row(for:))
        let codexHome = row(for: .codexHome)
        guard case .found(let destination, let state) = codexHome.place, state != .absent,
              !rows.contains(where: { $0.destination?.folder.path == destination.folder.path }) else { return rows }
        if let index = rows.firstIndex(where: { $0.target == .codex }), case .found(_, .absent) = rows[index].place {
            rows[index].actions = []
            rows[index].sentence = Self.codexHomeCopySentence
        }
        rows.append(codexHome)
        return rows
    }

    static var codexHomeCopySentence: String { localized("Not installed here. Codex reads the skill under CODEX_HOME, and would list a second copy here twice.") }

    /// A tool's row with the buttons its state offers; Settings writes nothing under `CODEX_HOME`, and nothing that names a translocated bundle.
    private func row(for target: AgentSkillInstaller.Target) -> Row {
        let place = place(for: target)
        switch place {
        case .found(_, let state):
            var actions = Self.actions(for: state)
            if target == .codexHome || isTranslocated { actions.removeAll { $0 != .remove } }
            return Row(target: target, place: place, actions: actions, sentence: Self.sentence(for: state))
        case .unresolved(let problem):
            return Row(target: target, place: place, actions: [], sentence: problem)
        }
    }

    /// A tool's row: the skill's folder and the state there, or why the folder cannot be named, as when a variable is not an absolute path.
    enum Place: Equatable {
        case found(AgentSkillInstaller.Destination, AgentSkillInstaller.State)
        case unresolved(String)
    }

    /// A button that a tool's skill row offers for the skill's folder.
    enum Action: Hashable {
        case install, update, remove

        var buttonTitle: String {
            switch self {
            case .install: return localized("Install\u{2026}")
            case .update: return localized("Update\u{2026}")
            case .remove: return localized("Remove")
            }
        }
    }

    func place(for target: AgentSkillInstaller.Target) -> Place {
        do {
            let destination = try installer.destination(for: .target(target), skillName: skill.name)
            return .found(destination, installer.state(of: destination, skill: skill))
        } catch {
            return .unresolved(Self.sentence(for: error))
        }
    }

    /// What a row offers: Install where no copy is, Remove and Update for an outdated copy, Remove for a current one, and nothing for a folder that Arch leaves alone.
    static func actions(for state: AgentSkillInstaller.State) -> [Action] {
        switch state {
        case .absent: return [.install]
        case .current: return [.remove]
        case .outdated: return [.remove, .update]
        case .modified, .foreign: return []
        }
    }

    static func sentence(for state: AgentSkillInstaller.State) -> String {
        switch state {
        case .absent: return localized("Not installed.")
        case .current: return localized("Installed, with this Arch's text.")
        case .outdated: return localized("Installed, but older than this Arch or written by a copy of Arch elsewhere.")
        case .modified: return localized("Arch's copy with changes made after Arch wrote it, which Arch leaves alone.")
        case .foreign: return localized("A folder that Arch did not write, which Arch leaves alone.")
        }
    }

    /// What the confirmation shows before Install or Update writes: the file, and the `arch-cli` that the skill names.
    func confirmation(for action: Action, at destination: AgentSkillInstaller.Destination) -> String {
        switch action {
        case .update: return localized("Arch replaces its copy at \(destination.file.path) with this Arch's skill, which names \(cliPath).")
        case .install, .remove: return localized("Arch writes its skill to \(destination.file.path), a copy that names \(cliPath).")
        }
    }

    /// Writes the skill, or replaces Arch's earlier copy; the installer checks the folder again first.
    func install(at destination: AgentSkillInstaller.Destination) throws {
        try installer.install(skill, at: [destination])
    }

    /// Removes Arch's unchanged copy and returns whether there was one.
    func remove(at destination: AgentSkillInstaller.Destination) throws -> Bool {
        try installer.remove(at: destination)
    }

    static func installedSentence(at destination: AgentSkillInstaller.Destination, for target: AgentSkillInstaller.Target) -> String {
        localized("Wrote \(destination.file.path). New \(target.title) sessions read it.")
    }

    static func removedSentence(at destination: AgentSkillInstaller.Destination, removed: Bool) -> String {
        removed ? localized("Removed \(destination.folder.path).") : localized("No skill of Arch's is at \(destination.folder.path).")
    }

    /// The installer's sentence as Settings says it: Arch, not arch-cli, leaves the folder alone.
    static func sentence(for error: Error) -> String {
        guard let failure = error as? AgentSkillInstaller.Failure else { return error.localizedDescription }
        switch failure {
        case .insideAppBundle(let path): return localized("\(path) is inside an app bundle, whose signature covers its files, so Arch leaves it alone.")
        case .foreignFolder(let path): return localized("\(path) holds files that Arch did not write, so Arch leaves it alone.")
        case .modifiedSkill(let path): return localized("\(path) holds Arch's skill with changes made after Arch wrote it, so Arch leaves it alone.")
        case .notAbsolute, .notAFolder, .system: return failure.message
        }
    }

    /// What the section says when it cannot read the login shell's environment, and so cannot tell where the tools read skills: the bundle's commands that write and remove the skill with a terminal's environment.
    static func unreadEnvironmentSentence(bundle: AgentBundleLayout) -> String {
        let command = { (action: String) in AgentMCPConfiguration.shellCommand([bundle.cliExecutableURL.path, "skills", action, "--target", "claude", "--target", "codex"]) }
        let install = command("install"), remove = command("remove")
        return localized("Arch could not read your login shell's environment, which tells where Claude Code and Codex read skills. In a terminal, \(install) writes the skill, and \(remove) removes Arch's copies.")
    }
}

/// Settings ▸ AI ▸ Agents ▸ Skills: for Claude Code and Codex, the entry skill's folder from the login shell's environment and the state there, with Install, which shows the file before writing it, Update for an outdated copy, and Remove, and the folder under `CODEX_HOME` with Remove while it holds a skill of that name. A folder Arch did not write, and Arch's copy changed since Arch wrote it, show that Arch leaves them alone, with no buttons; a translocated bundle offers only Remove.
struct AgentSkillsSection: View {
    var bundle = AgentBundleLayout(bundleURL: Bundle.main.bundleURL)
    /// nil until the login shell's environment is read, and while it cannot be.
    @State private var places: AgentSkillPlaces?
    @State private var isReading = true
    @State private var rows: [AgentSkillPlaces.Row] = []
    @State private var pendingWrite: PendingWrite?
    @State private var isConfirmingWrite = false
    @State private var outcome: String?
    @State private var problem: String?

    /// An Install or Update waiting for its confirmation.
    private struct PendingWrite {
        var action: AgentSkillPlaces.Action
        var target: AgentSkillInstaller.Target
        var destination: AgentSkillInstaller.Destination
    }

    var body: some View {
        // Rows of the page's Advanced section, under their own heading.
        Group {
            AgentAdvancedHeading(localized("Skills"))
            if AgentCommandLineTools.hasTools(bundle) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("The arch-browser skill tells agents how to use Arch, with arch-cli at", bundle: .module)
                    AgentPathText(bundle.cliExecutableURL.path)
                }
                .task { await read() }
                .windowCard(item: Binding(get: { isConfirmingWrite ? pendingWrite : nil }, set: { if $0 == nil { isConfirmingWrite = false } }), card: { pending in
                    .confirm(title: pending.action == .update ? localized("Update the Skill for \(pending.target.title)?") : localized("Install the Skill for \(pending.target.title)?"),
                             message: places?.confirmation(for: pending.action, at: pending.destination),
                             action: pending.action == .update ? localized("Update") : localized("Install"))
                }) { pending, answer in
                    if answer?.isAction == true { write(pending) }
                }
                if isReading {
                    Text("Reading your login shell's environment\u{2026}", bundle: .module).foregroundStyle(.secondary)
                }
                ForEach(rows, id: \.target) { row in
                    AgentSkillRow(row: row) { action, destination in perform(action, for: row.target, at: destination) }
                }
                if AgentCommandLineTools.isTranslocated(bundle) {
                    Text(AgentCommandLineTools.translocatedSentence).foregroundStyle(.secondary)
                }
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(.red)
                } else if let outcome {
                    Text(outcome).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text("This copy of Arch does not run from an app bundle, so it has no arch-cli for a skill to name.", bundle: .module).foregroundStyle(.secondary)
            }
            formFootnote(localized("Install copies Arch's skill into the folder that Claude Code or Codex reads, so that their sessions in a terminal know how to use Arch; new sessions read it. Arch replaces and removes only its own copies that nobody changed. Codex also reads skills under CODEX_HOME, but lists a skill found in both folders twice, so Arch writes only to ~/.agents/skills, and not while a skill of that name is under CODEX_HOME."))
        }
    }

    /// Reads the login shell's environment and each tool's folder. A failed read leaves the rows out and says how to install from a terminal; the next showing of the section reads again.
    private func read() async {
        isReading = true
        problem = nil
        defer { isReading = false }
        guard let home = AgentLinkInstaller.userHomeFolder else {
            problem = localized("Arch could not read your home folder.")
            return
        }
        guard let environment = await AILoginShell.environment() else {
            problem = AgentSkillPlaces.unreadEnvironmentSentence(bundle: bundle)
            return
        }
        places = AgentSkillPlaces(bundle: bundle, accountHomeFolder: home, environment: environment)
        refresh()
    }

    private func refresh() {
        guard let places else { return }
        rows = places.rows()
    }

    /// Install and Update show the file first; Remove removes Arch's unchanged copy at the path the row shows.
    private func perform(_ action: AgentSkillPlaces.Action, for target: AgentSkillInstaller.Target, at destination: AgentSkillInstaller.Destination) {
        outcome = nil
        problem = nil
        switch action {
        case .install, .update:
            pendingWrite = PendingWrite(action: action, target: target, destination: destination)
            isConfirmingWrite = true
        case .remove:
            guard let places else { return }
            do {
                outcome = AgentSkillPlaces.removedSentence(at: destination, removed: try places.remove(at: destination))
            } catch {
                problem = AgentSkillPlaces.sentence(for: error)
            }
            refresh()
        }
    }

    private func write(_ pending: PendingWrite) {
        guard let places else { return }
        do {
            try places.install(at: pending.destination)
            outcome = AgentSkillPlaces.installedSentence(at: pending.destination, for: pending.target)
        } catch {
            problem = AgentSkillPlaces.sentence(for: error)
        }
        refresh()
    }
}

/// One tool's row in the Skills section: the skill's folder, the row's sentence, and the buttons it offers.
struct AgentSkillRow: View {
    let row: AgentSkillPlaces.Row
    let perform: (AgentSkillPlaces.Action, AgentSkillInstaller.Destination) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(row.target.title)
                Spacer()
                if let destination = row.destination {
                    ForEach(row.actions, id: \.self) { action in
                        Button(action.buttonTitle) { perform(action, destination) }
                    }
                }
            }
            if let destination = row.destination {
                AgentPathText(destination.folder.path)
            }
            Text(row.sentence).font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// A group's title inside a folded Advanced section of Settings ▸ AI ▸ Agents and Hooks, where rows have no section header of their own.
struct AgentAdvancedHeading: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A path or command in Settings ▸ AI ▸ Agents: small monospaced text that can be selected and copied.
struct AgentPathText: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
    }
}
