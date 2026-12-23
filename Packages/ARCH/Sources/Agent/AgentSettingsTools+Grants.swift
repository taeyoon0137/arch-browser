// The grant tools (docs/agents.md, Tools ▸ Settings): an agent lists, changes, and revokes outside programs' grants through the calls the grant rows of Settings ▸ Automation ▸ Other Programs make on the agents' service: `setAccess(_:scopes:for:)`, `setRunsPerDay(_:for:)`, `setScope(personaIDs:spaceIDs:for:)`, and `revoke(_:)`.
// The mode alone decides each change: Read Only lists only, Ask Before Acting asks once on the change's card, and Act in Agent Tabs and Always Allow change at once; the scope change asks for no Touch ID, as the hook tools do. The tab range decides which grants are in reach: a grant whose Personas or spaces it does not all reach is not listed or changed, and a new scope stays within it (P17).
import AgentControl
import Foundation

extension AgentToolHost {
    /// Runs a grant tool on the service's grants.
    func grantTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, box: AgentCallBox) async -> Outcome {
        guard let service = grantService else { return Self.notAvailable("This build of Arch cannot reach its agent settings.") }
        let reached = service.grants.filter { grantIsInReach($0, client) }
        if name == "list_grants" { return Outcome(result: grantList(reached, connected: service.connectedGrantIDs)) }

        let given = arguments["grant"]?.stringValue ?? ""
        guard let grant = reached.first(where: { $0.id.uuidString.caseInsensitiveCompare(given) == .orderedSame }) else {
            return Self.error("grantNotFound", "No grant \(given) is in this session's reach. Call list_grants for the grants.")
        }
        let program = grant.client.displayName
        var sentence: String
        var shown: String
        /// What the change sets. No icon says which access a value is for, so the card names each.
        var details: [AgentCardDetail?] = []
        var change: () async -> Result<(String, [String: AgentJSON]), AgentSettingRefusal>
        var afterRecord: (@MainActor () -> Void)?
        switch name {
        case "set_grant_access":
            var level = grant.level
            if let raw = arguments["access"]?.stringValue {
                guard let given = AgentAccessLevel(rawValue: raw) else { return Self.error("invalidArguments", "access must be one of \(AgentAccessLevel.allCases.map(\.rawValue).joined(separator: ", ")).") }
                level = given
            }
            var scopes = grant.scopes
            if case .bool(let isOn)? = arguments["search_history"] { scopes.searchHistory = isOn }
            if case .bool(let isOn)? = arguments["start_tasks"] { scopes.startTasks = isOn }
            if case .bool(let isOn)? = arguments["watch_events"] { scopes.watchEvents = isOn }
            var runs: Int?
            if let value = arguments["runs_per_day"] {
                guard let number = Self.integer(value) else { return Self.error("invalidArguments", "runs_per_day takes a whole number.") }
                runs = number
            }
            if let beyond = beyondOwnGrant(client, level: level, scopes: scopes, runs: runs, of: grant, service: service) {
                return Outcome(result: Self.refusal(.p17, beyond))
            }
            guard level != grant.level || scopes != grant.scopes || (runs != nil && runs != grant.runsPerDay) else {
                return Outcome(result: AgentToolResult(status: .ok, text: "\(program)'s grant already has that access.", structured: .object(grantRow(grant, connected: service.connectedGrantIDs))))
            }
            sentence = "Change the access of \u{201C}\(program)\u{201D}"
            shown = localized("Change the access of \u{201C}\(program)\u{201D}")
            if level != grant.level { details.append(AgentCardDetail(localized("Permission Mode"), level.localizedTitle)) }
            for (title, was, isOn) in [(localized("Search history"), grant.scopes.searchHistory, scopes.searchHistory), (localized("Start agent tasks"), grant.scopes.startTasks, scopes.startTasks),
                                       (localized("Watch browser events"), grant.scopes.watchEvents, scopes.watchEvents)] where was != isOn {
                details.append(AgentCardDetail(title, isOn ? localized("On") : localized("Off")))
            }
            if let runs, runs != grant.runsPerDay { details.append(AgentCardDetail(localized("Agent Runs per Day"), runs.formatted())) }
            change = {
                guard let current = service.grants.first(where: { $0.id == grant.id }) else { return .failure(AgentSettingRefusal("The grant ended.")) }
                let requestedLevel = arguments["access"] == nil ? current.level : level
                var scopes = current.scopes
                if case .bool(let value)? = arguments["search_history"] { scopes.searchHistory = value }
                if case .bool(let value)? = arguments["start_tasks"] { scopes.startTasks = value }
                if case .bool(let value)? = arguments["watch_events"] { scopes.watchEvents = value }
                if let refusal = self.beyondOwnGrant(client, level: requestedLevel, scopes: scopes, runs: runs, of: current, service: service) {
                    return .failure(AgentSettingRefusal(refusal))
                }
                if requestedLevel != current.level || scopes != current.scopes { service.setAccess(requestedLevel, scopes: scopes, for: grant.id) }
                if let runs { service.setRunsPerDay(runs, for: grant.id) }
                guard let now = service.grants.first(where: { $0.id == grant.id }) else { return .failure(AgentSettingRefusal("The grant ended.")) }
                guard now.level == requestedLevel, now.scopes == scopes, runs.map({ min(max($0, AgentGrant.runsPerDayRange.lowerBound), AgentGrant.runsPerDayRange.upperBound) == now.runsPerDay }) ?? true else {
                    return .failure(AgentSettingRefusal("Arch cannot change its agent settings now."))
                }
                return .success(("\(program) now has \(Self.grantSummary(now)).", grantRow(now, connected: service.connectedGrantIDs)))
            }
        case "set_grant_scope":
            let personaIDs: Set<UUID>?
            switch grantPersonas(arguments["personas"], of: grant, client) {
            case .success(let ids): personaIDs = ids
            case .failure(let refusal): return Outcome(result: Self.refusal(.p17, refusal.reason))
            }
            let spaceIDs: Set<UUID>?
            switch grantSpaces(arguments["spaces"], of: grant, personaIDs: personaIDs, client) {
            case .success(let ids): spaceIDs = ids
            case .failure(let refusal): return Outcome(result: Self.refusal(.p17, refusal.reason))
            }
            let scope = AgentGrantScope(personaIDs: personaIDs, spaceIDs: spaceIDs)
            guard scope != grant.scope else {
                return Outcome(result: AgentToolResult(status: .ok, text: "\(program)'s grant already reaches those Personas and spaces.", structured: .object(grantRow(grant, connected: service.connectedGrantIDs))))
            }
            sentence = "Change where \u{201C}\(program)\u{201D} can browse"
            shown = localized("Change where \u{201C}\(program)\u{201D} can browse")
            if personaIDs == nil, spaceIDs == nil {
                details = [.space(localized("All Personas"))]
            } else {
                let places = host.personas.filter { personaIDs?.contains($0.id) ?? true }.flatMap { persona in
                    (spaceIDs.map { ids in host.spaces(in: persona.id).filter { ids.contains($0.id) }.map(\.name) } ?? [localized("All Spaces")]).map { "\(persona.name) / \($0)" }
                }
                details = places.map { .space($0) }
            }
            change = {
                guard service.grants.contains(where: { $0.id == grant.id && $0.scope == grant.scope }),
                      await service.setScope(personaIDs: personaIDs, spaceIDs: spaceIDs, for: grant.id, authenticating: false),
                      let now = service.grants.first(where: { $0.id == grant.id }) else {
                    return .failure(AgentSettingRefusal("The selection leaves the program no space, or Arch cannot change its agent settings now."))
                }
                return .success(("\(program) now reaches \(placeText(of: now)).", grantRow(now, connected: service.connectedGrantIDs)))
            }
        case "revoke_grant":
            sentence = "Revoke the access of \u{201C}\(program)\u{201D}"
            shown = localized("Revoke the access of \u{201C}\(program)\u{201D}")
            // An outside program that revokes its own grant gets its answer first: revoking closes its connections and stops its calls, so the grant ends in `afterRecord`, which runs after the call's reply, or after the reply of the approval_wait that waits on it.
            let revokesOwnGrant = client.session == nil && grant.id == client.id
            if revokesOwnGrant { afterRecord = { service.revoke(grant.id) } }
            change = {
                if revokesOwnGrant {
                    return .success(("Revoking \(program)'s access: its connections close, and its next command asks again.", ["grant": .string(grant.id.uuidString)]))
                }
                service.revoke(grant.id)
                guard !service.grants.contains(where: { $0.id == grant.id }) else { return .failure(AgentSettingRefusal("The grant is still there.")) }
                return .success(("Revoked \(program)'s access: its connections closed, and its next command asks again.", ["grant": .string(grant.id.uuidString)]))
            }
        default:
            return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
        let decision: AgentActivityEntry.Decision?
        switch await approveAppChange(client, sentence: sentence, shown: shown, details: details, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        // The grant may have ended or left the reach while the card asked.
        guard service.grants.contains(where: { $0.id == grant.id && grantIsInReach($0, client) }) else {
            return Outcome(result: AgentToolResult(status: .refused, code: "settingRefused", text: "Arch could not do it: the grant ended or left this session's reach."), step: sentence, shownStep: shown, decision: decision)
        }
        // A change that ran answers with its result, even when the turn ended or the call was cancelled meanwhile.
        let result = await change()
        switch result {
        case .success(let (text, structured)):
            var outcome = Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)), step: sentence, shownStep: shown, decision: decision)
            outcome.afterRecord = afterRecord
            return outcome
        case .failure(let refusal):
            return Outcome(result: AgentToolResult(status: .refused, code: "settingRefused", text: "Arch could not do it: \(refusal.reason)"), step: sentence, shownStep: shown, decision: decision)
        }
    }

    /// Why a change would give a grant more than the calling program's own grant has, or nil. An outside program or a plugin stays within its own grant: it may not raise a grant's access, turn on an extra scope it lacks, or raise the runs a day above its own. Lowering follows the mode, and an in-app session follows its mode and tab range alone. The Personas and spaces stay within the client's reach through `grantIsInReach` and P17.
    private func beyondOwnGrant(_ client: AgentToolClient, level: AgentAccessLevel, scopes: AgentGrantScopes, runs: Int?, of grant: AgentGrant, service: AgentService) -> String? {
        guard client.session == nil else { return nil }
        let order = AgentAccessLevel.allCases
        if let new = order.firstIndex(of: level), let old = order.firstIndex(of: grant.level), let own = order.firstIndex(of: client.level), new > old, new > own {
            return "A program cannot give a grant more access than its own grant has (\(client.level.title))."
        }
        for (path, title) in [(\AgentGrantScopes.searchHistory, "Search history"), (\AgentGrantScopes.startTasks, "Start agent tasks"), (\AgentGrantScopes.watchEvents, "Watch browser events")]
        where scopes[keyPath: path] && !grant.scopes[keyPath: path] && !client.scopes[keyPath: path] {
            return "A program cannot turn on \(title), which its own grant does not have."
        }
        if let runs, runs > grant.runsPerDay {
            let own = client.scopes.startTasks ? service.grants.first(where: { $0.id == client.id })?.runsPerDay ?? 0 : 0
            if runs > own { return "A program cannot give a grant more agent runs a day than its own grant has (\(own))." }
        }
        return nil
    }

    /// Whether the client's tab range reaches every Persona and space of the grant, and every Persona when the grant has All Personas.
    func grantIsInReach(_ grant: AgentGrant, _ client: AgentToolClient) -> Bool {
        let personas = Set(allowedPersonas(for: client).map(\.id))
        let spaces = Set(allowedSpaces(for: client).map(\.id))
        guard grant.allowedPersonas(in: host).allSatisfy({ personas.contains($0.id) }), grant.allowedSpaces(in: host).allSatisfy({ spaces.contains($0.id) }) else { return false }
        if grant.scope != nil, grant.scope?.personaIDs == nil { return host.personas.allSatisfy { personas.contains($0.id) } }
        return true
    }

    /// The grant's Personas from `personas`: nil for All Personas, the current ones when left out; each within the tab range.
    private func grantPersonas(_ given: AgentJSON?, of grant: AgentGrant, _ client: AgentToolClient) -> Result<Set<UUID>?, AgentSettingRefusal> {
        let reach = allowedPersonas(for: client)
        guard case .array(let items)? = given else { return .success(grant.scope.map(\.personaIDs) ?? [grant.personaID]) }
        let names = items.compactMap(\.stringValue)
        if names.count == 1, names[0].caseInsensitiveCompare("all") == .orderedSame {
            guard host.personas.allSatisfy({ persona in reach.contains { $0.id == persona.id } }) else {
                return .failure(AgentSettingRefusal("All Personas reaches Personas outside this session's tab range."))
            }
            return .success(nil)
        }
        var ids: Set<UUID> = []
        for name in names {
            guard let persona = Self.uniquePersona(name, in: reach) else {
                return .failure(AgentSettingRefusal("No unique Persona \u{201C}\(name)\u{201D} is in this session's tab range. Use an ID from list_personas."))
            }
            ids.insert(persona.id)
        }
        return .success(ids)
    }

    /// The grant's spaces from `spaces`: nil for All Spaces, the current ones when left out; each within the tab range, and All Spaces only when the range reaches every space of the Personas.
    private func grantSpaces(_ given: AgentJSON?, of grant: AgentGrant, personaIDs: Set<UUID>?, _ client: AgentToolClient) -> Result<Set<UUID>?, AgentSettingRefusal> {
        let reach = Set(allowedSpaces(for: client).map(\.id))
        let personas = host.personas.filter { personaIDs?.contains($0.id) ?? true }
        guard case .array(let items)? = given else { return .success(grant.scope?.spaceIDs) }
        let names = items.compactMap(\.stringValue)
        if names.count == 1, names[0].caseInsensitiveCompare("all") == .orderedSame {
            guard personas.flatMap({ host.spaces(in: $0.id) }).allSatisfy({ reach.contains($0.id) }) else {
                return .failure(AgentSettingRefusal("All Spaces reaches spaces outside this session's tab range."))
            }
            return .success(nil)
        }
        let candidates = personas.flatMap { persona in host.spaces(in: persona.id).filter { reach.contains($0.id) }.map { AgentEventSpace(persona: persona, space: $0) } }
        var ids: Set<UUID> = []
        for name in names {
            let matches = candidates.filter { $0.space.id == UUID(uuidString: name) || $0.matches(name) }
            guard matches.count == 1, let match = matches.first else {
                return .failure(AgentSettingRefusal("No unique space \u{201C}\(name)\u{201D} of the grant's Personas is in this session's tab range. Call list_spaces for the spaces."))
            }
            ids.insert(match.space.id)
        }
        return .success(ids)
    }

    /// The grant's Personas and spaces as Settings' row shows them, each place as "Persona / Space".
    private func placeText(of grant: AgentGrant) -> String {
        let personas = grant.scope != nil && grant.scope?.personaIDs == nil ? "All Personas" : grant.allowedPersonas(in: host).map(\.name).joined(separator: ", ")
        guard grant.scope?.spaceIDs != nil else { return "\(personas), All Spaces" }
        let places = grant.allowedPersonas(in: host).flatMap { persona in
            host.spaces(in: persona.id).filter { grant.scope?.spaceIDs?.contains($0.id) ?? true }.map { "\(persona.name) / \($0.name)" }
        }
        return places.joined(separator: ", ")
    }

    private static func grantSummary(_ grant: AgentGrant) -> String {
        var parts = [grant.level.title]
        if grant.scopes.searchHistory { parts.append("searches history") }
        if grant.scopes.startTasks { parts.append("starts agent tasks, \(grant.runsPerDay) runs a day") }
        if grant.scopes.watchEvents { parts.append("watches browser events") }
        return parts.joined(separator: ", ")
    }

    private static func expiryText(_ expiry: AgentGrantExpiry) -> String {
        switch expiry {
        case .once: "once"
        case .whenArchQuits: "until Arch quits"
        case .whenRevoked: "always"
        case .at(let date): "until \(date.ISO8601Format())"
        }
    }

    private func grantRow(_ grant: AgentGrant, connected: Set<UUID>) -> [String: AgentJSON] {
        let allPersonas = grant.scope != nil && grant.scope?.personaIDs == nil
        let allSpaces = grant.scope?.spaceIDs == nil
        let places: [AgentJSON] = grant.allowedPersonas(in: host).flatMap { persona in
            host.spaces(in: persona.id).filter { grant.scope?.spaceIDs?.contains($0.id) ?? true }.map { AgentJSON.string("\(persona.name) / \($0.name)") }
        }
        return ["grant": .string(grant.id.uuidString), "program": .string(grant.client.displayName), "path": .string(grant.client.executablePath),
                "connected": .bool(connected.contains(grant.id)), "access": .string(grant.level.rawValue),
                "personas": allPersonas ? .string("all") : .array(grant.allowedPersonas(in: host).map { .string($0.name) }),
                "spaces": allSpaces ? .string("all") : .array(places),
                "searchHistory": .bool(grant.scopes.searchHistory), "startTasks": .bool(grant.scopes.startTasks), "watchEvents": .bool(grant.scopes.watchEvents),
                "runsPerDay": .number(Double(grant.runsPerDay)), "expiry": .string(Self.expiryText(grant.expiry)),
                "lastUsed": grant.lastUsedAt.map { .string($0.ISO8601Format()) } ?? .null]
    }

    func grantList(_ grants: [AgentGrant], connected: Set<UUID>) -> AgentToolResult {
        guard !grants.isEmpty else { return AgentToolResult(status: .ok, text: "No program's grant is in this session's reach.", structured: ["grants": []]) }
        let lines = ["Outside programs' grants:"] + grants.map { grant in
            "- \(grant.client.displayName) (grant \(grant.id.uuidString))\(connected.contains(grant.id) ? ", connected" : ""): \(Self.grantSummary(grant)); \(placeText(of: grant)); \(Self.expiryText(grant.expiry)); \(grant.client.executablePath)"
        }
        return AgentToolResult(status: .ok, text: lines.joined(separator: "\n"), structured: ["grants": .array(grants.map { .object(grantRow($0, connected: connected)) })])
    }
}
