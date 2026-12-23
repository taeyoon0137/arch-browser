// Settings ▸ Automation ▸ Other Programs (`docs/agents.md`): whether programs such as Claude Code or Codex in a terminal may use Arch through arch-cli and arch-mcp, the programs with access, each with Revoke and its own Access for <program> screen, the waiting times, and the Command-Line Tools, Agent Skills, and Agent Activity screens.
// A program's access is its grant; this page changes only what the grant's own controls change, at once, and adds no confirmation of its own.
import Agent
import AgentControl
import AI
import AppKit
import Browsing
import Controls
import SwiftUI

/// The Other Programs detail screen.
struct OtherProgramsPage: View {
    @ObservedObject var service: AgentService
    @State private var isChangingAccess = false
    @State private var accessError: String?

    var body: some View {
        SettingsPage(title: localized("Other Programs")) {
            AgentSettingsNotices(service: service)
            accessGroup
            grantsGroup
            SettingsGroup {
                SettingsDisclosure(id: "otherPrograms.times", title: localized("Program Approval and Response Times")) {
                    Group {
                        Picker(localized("Program Approval Wait"), selection: Binding(get: { service.settings.outsideApprovalMinutes }, set: service.setOutsideApprovalMinutes)) {
                            ForEach(AgentSettingChoices.choices(AgentLimits.outsideApprovalMinuteChoices, including: service.settings.outsideApprovalMinutes), id: \.self) { Text(AgentSettingChoices.minutes($0)).tag($0) }
                        }
                        .settingsAnchor("otherPrograms.approvalWait")
                        Picker(localized("Waiting Call Response Timeout"), selection: Binding(get: { service.settings.callAnswerSeconds }, set: service.setCallAnswerSeconds)) {
                            ForEach(AgentSettingChoices.choices(AgentLimits.callAnswerSecondChoices, including: service.settings.callAnswerSeconds), id: \.self) { Text(AgentSettingChoices.seconds($0)).tag($0) }
                        }
                        .settingsAnchor("otherPrograms.callTimeout")
                    }
                    .disabled(!service.canChangeSettings)
                }
            }
            SettingsGroup {
                SettingsNavigationRow(title: localized("Command-Line Tools"), detail: localized("Link arch-cli and arch-mcp on your PATH, and connect Claude Code or Codex."), route: .commandLineTools)
                    .settingsAnchor("otherPrograms.commandLineTools")
                SettingsNavigationRow(title: localized("Agent Skills"), detail: localized("The arch-browser skill tells agents how to use Arch."), route: .agentSkills)
                    .settingsAnchor("otherPrograms.agentSkills")
                SettingsNavigationRow(title: localized("Agent Activity"), detail: localized("What agents and programs did in Arch, and what you decided."), route: .agentActivity)
                    .settingsAnchor("otherPrograms.agentActivity")
            }
        }
    }

    private var accessGroup: some View {
        SettingsGroup(localized("Access from Other Programs"), footer: localized("Pages a program reads can try to steer it. Arch cannot stop another program from running commands on your Mac.")) {
            Toggle(isOn: Binding(get: { service.settings.allowsOutsideClients }, set: setAllowsOutsideClients)) {
                Text(localized("Allow Other Programs to Use Arch"))
                Text(localized("Programs can ask to use Arch through arch-cli or arch-mcp. You choose each program\u{2019}s access."))
            }
            .disabled(!service.canChangeSettings || isChangingAccess)
            .settingsAnchor("otherPrograms.allow")
            if let accessError {
                Text(accessError).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = service.channelProblem {
                HStack(alignment: .firstTextBaseline) {
                    Text(problem).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(localized("Try Again")) { service.retryChannel() }
                }
            }
            Toggle(isOn: Binding(get: { service.settings.grantsAskForTouchID }, set: service.setGrantsAskForTouchID)) {
                Text(localized("Ask for Touch ID When Allowing Programs"))
                Text(localized("Arch asks for Touch ID or your login password before it gives a program wide access and before it runs a program\u{2019}s sensitive steps."))
            }
            .disabled(!service.canChangeSettings)
            .settingsAnchor("otherPrograms.touchID")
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

    private var grantsGroup: some View {
        SettingsGroup(localized("Programs with Access"), footer: localized("Revoking ends access immediately. The program asks again next time.")) {
            if service.grants.isEmpty {
                Text("No program has access to Arch.", bundle: .module).foregroundStyle(.secondary)
                    .settingsAnchor("otherPrograms.grants")
            }
            ForEach(service.grants) { grant in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(grant.client.displayName).fontWeight(.medium)
                        if service.connectedGrantIDs.contains(grant.id) {
                            Text("Connected", bundle: .module).font(.callout).foregroundStyle(ArchColor.success)
                        } else {
                            Text(grant.level.localizedTitle).font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(localized("Revoke")) { service.revoke(grant.id) }
                            .accessibilityLabel(localized("Revoke \(grant.client.displayName)"))
                    }
                    AgentPathText(grant.client.executablePath)
                }
                // The list's own search result points at its first program.
                .settingsAnchors(grant.id == service.grants.first?.id ? ["otherPrograms.grants"] : [])
                SettingsNavigationRow(title: localized("Access for \(grant.client.displayName)"), value: grant.level.localizedTitle, route: .programAccess(grant.id))
            }
            if service.grants.count > 1 {
                HStack {
                    Spacer()
                    Button(localized("Revoke All")) { service.revokeAll() }
                }
            }
        }
    }
}

/// Access for <program>: the grant's mode, Personas, Spaces, extra scopes, daily agent runs, how long it lasts, when it was last used, and Revoke.
struct ProgramAccessPage: View {
    @ObservedObject var service: AgentService
    let grantID: UUID
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        if let grant = service.grants.first(where: { $0.id == grantID }) {
            SettingsPage(title: localized("Access for \(grant.client.displayName)")) {
                SettingsGroup {
                    LabeledContent(localized("Program")) { AgentPathText(grant.client.executablePath) }
                    if grant.client.reachedThroughShell {
                        Text(AgentClientIdentity.shellNote).font(.callout).foregroundStyle(.secondary)
                    }
                }
                SettingsGroup(localized("Access")) {
                    rows(of: grant)
                }
                SettingsGroup {
                    LabeledContent(localized("Duration"), value: duration(of: grant))
                    LabeledContent(localized("Last Used"), value: grant.lastUsedAt.map { AppLocale.string(from: $0, date: .abbreviated, time: .shortened) } ?? localized("Not Used Yet"))
                    HStack {
                        Spacer()
                        Button(localized("Revoke")) {
                            service.revoke(grant.id)
                            model.back()
                        }
                        .accessibilityLabel(localized("Revoke \(grant.client.displayName)"))
                    }
                }
            }
        } else {
            SettingsPage(title: localized("Program Access")) {
                SettingsGroup {
                    Text(localized("The program's access ended.")).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func rows(of grant: AgentGrant) -> some View {
        Picker(localized("Permission Mode"), selection: Binding(get: { grant.level }, set: { service.setAccess($0, scopes: grant.scopes, for: grant.id) })) {
            ForEach(AgentAccessLevel.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
        }
        LabeledContent(localized("Personas")) {
            Menu(personaSummary(of: grant)) {
                Toggle(String(localized: "All Personas", bundle: service.host.grantLocalizationBundle), isOn: allPersonas(of: grant))
                Divider()
                ForEach(service.host.personas) { persona in
                    Toggle(persona.name, isOn: personaBinding(persona.id, of: grant))
                }
            }
            .fixedSize()
        }
        LabeledContent(localized("Spaces")) {
            Menu(spaceSummary(of: grant)) {
                Toggle(String(localized: "All Spaces", bundle: service.host.grantLocalizationBundle), isOn: allSpaces(of: grant))
                Divider()
                ForEach(scopeSpaces(of: grant), id: \.space.id) { entry in
                    // A Persona's place reads as "Persona / Space".
                    Toggle("\(entry.persona) / \(entry.space.name)", isOn: spaceBinding(entry.space.id, of: grant))
                }
            }
            .fixedSize()
        }
        Toggle(localized("Search History"), isOn: scope(\.searchHistory, of: grant))
        Toggle(localized("Start Agent Tasks"), isOn: scope(\.startTasks, of: grant))
        Toggle(localized("Watch Browser Events"), isOn: scope(\.watchEvents, of: grant))
        if grant.scopes.startTasks {
            runsPerDayRow(of: grant)
        }
    }

    private func duration(of grant: AgentGrant) -> String {
        switch grant.expiry {
        case .once: return String(localized: "Once", bundle: service.host.grantLocalizationBundle)
        case .whenArchQuits: return localized("Until Arch Quits")
        case .whenRevoked: return String(localized: "Always", bundle: service.host.grantLocalizationBundle)
        case .at(let date): return localized("Until \(AppLocale.string(from: date, date: .abbreviated, time: .shortened))")
        }
    }

    private func scope(_ path: WritableKeyPath<AgentGrantScopes, Bool>, of grant: AgentGrant) -> Binding<Bool> {
        Binding(get: { grant.scopes[keyPath: path] }, set: { isOn in
            var scopes = grant.scopes
            scopes[keyPath: path] = isOn
            service.setAccess(grant.level, scopes: scopes, for: grant.id)
        })
    }

    /// The agent runs `arch-cli agent run` may start a day under the grant, which the user can type or step.
    private func runsPerDayRow(of grant: AgentGrant) -> some View {
        let runs = Binding(get: { grant.runsPerDay }, set: { service.setRunsPerDay($0, for: grant.id) })
        return LabeledContent(localized("Agent Runs per Day")) {
            HStack(spacing: 6) {
                TextField(localized("Agent Runs per Day"), value: runs, format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                Stepper(localized("Agent Runs per Day"), value: runs, in: AgentGrant.runsPerDayRange)
                    .labelsHidden()
            }
        }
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
}

/// Automation ▸ Other Programs ▸ Agent Activity: what agents and programs did in Arch and what the user decided, newest first by day, filtered by program and site, with Clear Activity.
struct AgentActivityPage: View {
    @ObservedObject var activity: AgentActivityLog
    var hookName: (UUID) -> String? = { _ in nil }
    @State private var clientFilter: String?
    @State private var siteFilter: String?

    /// The most entries the page lists at once, newest first, so that a busy log does not slow the window.
    private static let listedEntries = 300

    var body: some View {
        let clients = Set(activity.entries.map(\.clientName))
        let sites = Set(activity.entries.compactMap(\.site))
        let entries = activity.entries.reversed().filter { entry in
            (clientFilter == nil || entry.clientName == clientFilter) && (siteFilter == nil || entry.site == siteFilter)
        }
        let listed = Array(entries.prefix(Self.listedEntries))
        SettingsPage(title: localized("Agent Activity")) {
            SettingsGroup {
                Picker(localized("Program"), selection: $clientFilter) {
                    Text("All", bundle: .module).tag(String?.none)
                    ForEach(clients.sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                }
                .settingsAnchor("agentActivity.program")
                Picker(localized("Site"), selection: $siteFilter) {
                    Text("All", bundle: .module).tag(String?.none)
                    ForEach(sites.sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                }
                .settingsAnchor("agentActivity.site")
            }
            if listed.isEmpty {
                SettingsGroup {
                    Text(localized("No Activity")).foregroundStyle(.secondary)
                }
            }
            ForEach(Self.days(of: listed), id: \.day) { day in
                SettingsGroup(AppLocale.string(from: day.day, date: .complete, time: .omitted)) {
                    ForEach(day.entries) { entry in
                        HStack(alignment: .firstTextBaseline) {
                            Text(AppLocale.string(from: entry.date, date: .omitted, time: .shortened)).monospacedDigit()
                            Text(entry.hookID.flatMap(hookName) ?? entry.clientName)
                            Spacer()
                            Text(Self.summary(of: entry)).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        }
                        .font(.callout)
                        .textSelection(.enabled)
                    }
                }
            }
            SettingsGroup(footer: localized("Arch keeps \(AgentActivityLog.keptDays) days of agent actions and your decisions, without page text, typed text, address paths, or screenshots.")) {
                HStack {
                    if entries.count > listed.count {
                        Text("Showing the latest \(listed.count) of \(entries.count).", bundle: .module).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(localized("Clear Activity")) {
                        clientFilter = nil
                        siteFilter = nil
                        activity.clear()
                    }
                        .disabled(activity.entries.isEmpty)
                }
                .settingsAnchor("agentActivity.clear")
            }
        }
        .onChange(of: clients) {
            if let clientFilter, !clients.contains(clientFilter) { self.clientFilter = nil }
        }
        .onChange(of: sites) {
            if let siteFilter, !sites.contains(siteFilter) { self.siteFilter = nil }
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
            // Only the numbered rules, such as P13, have names a person can look up.
            if let rule = entry.rule {
                parts.append(rule.wholeMatch(of: #/P\d+/#) == nil ? AgentResultStatus.refused.word : localized("refused by \(rule)"))
            } else if let outcome = entry.outcome {
                parts.append(AgentResultStatus(rawValue: outcome)?.word ?? outcome)
            }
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
            // The connection's ID comes first, which says nothing to a person.
            if let model = entry.model { parts.append(model.split(separator: "/", maxSplits: 1).last.map(String.init) ?? model) }
            if let rule = entry.rule {
                parts.append(localized("refused: \(rule)"))
            } else if let outcome = entry.outcome {
                switch AgentRunResult.Status(rawValue: outcome) {
                case .completed: parts.append(localized("Completed"))
                case .failed: parts.append(localized("Failed"))
                case .timedOut: parts.append(localized("Ran out of time"))
                case .cancelled: parts.append(localized("Stopped"))
                case .refused: parts.append(AgentResultStatus.refused.word)
                case nil: parts.append(outcome)
                }
            }
            return parts.joined(separator: " \u{00B7} ")
        }
    }
}

/// Automation ▸ Other Programs ▸ Command-Line Tools.
struct CommandLineToolsPage: View {
    var body: some View {
        SettingsPage(title: localized("Command-Line Tools")) {
            AgentCommandLineToolsSection()
        }
    }
}

/// Automation ▸ Other Programs ▸ Agent Skills.
struct AgentSkillsPage: View {
    var body: some View {
        SettingsPage(title: localized("Agent Skills"), message: localized("The arch-browser skill tells agents how to use Arch.")) {
            AgentSkillsSection()
        }
    }
}
