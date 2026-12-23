// Plugin grants are reviewed independently of agent.browse, persisted under the agent settings seal, and rechecked for every use.
import AgentControl
import Foundation

@MainActor final class AgentPluginAccess {
    let record: AgentPluginGrant
    let grant: AgentGrant
    let privateSessionID: UUID?
    let state = AgentGrantState()
    var isStopped = false
    var isCurrent: () -> Bool = { false }
    var pluginID: String { record.pluginID }

    init(record: AgentPluginGrant, grant: AgentGrant, privateSessionID: UUID? = nil) {
        self.record = record
        self.grant = grant
        self.privateSessionID = privateSessionID
    }
}

extension AgentService {
    /// Active plugin instances, shown beside connected clients so their pending cards are always reachable.
    public var pluginGrants: [AgentGrant] {
        pluginAccesses.values.filter { isPluginAccessCurrent($0) }.map(\.grant).sorted { $0.grantedAt < $1.grantedAt }
    }

    public var connectedClients: [AgentGrant] { connectedGrants + pluginGrants }

    /// Reviewed grants, including those for idle plugins. The indicator must not disappear between calls.
    public var pluginGrantRecords: [AgentPluginGrant] {
        (settings.pluginGrants + launchPluginGrants).filter {
            !$0.hasExpired(at: dependencies.now()) && $0.resolvedScope(in: host) != nil
        }
    }

    public var fullControlPluginGrants: [AgentPluginGrant] { pluginGrantRecords.filter(\.showsFullControl) }

    public func pluginGrant(pluginID: String, personaID: UUID) -> AgentPluginGrant? {
        pluginGrantRecords.first { $0.pluginID == pluginID && $0.personaID == personaID }
    }

    /// Only Arch's settings editor calls this method. The manifest and script bridge offer no grant-writing API.
    @discardableResult public func setPluginGrant(_ choice: AgentPluginGrantChoice, pluginID: String, name: String,
                                                  personaID: UUID, spaceID: UUID) async -> Bool {
        let record = AgentPluginGrant(pluginID: pluginID, name: name, personaID: personaID, spaceID: spaceID,
                                      choice: choice, grantedAt: dependencies.now())
        guard canChangeSettings, record.resolvedScope(in: host) != nil else {
            pluginGrantProblem = pluginGrantText("Choose available Personas and spaces for this plugin.")
            return false
        }
        let revision = UUID()
        pluginGrantChanges[record.key] = revision
        pluginGrantProblem = nil
        guard !Task.isCancelled, pluginGrantChanges[record.key] == revision, record.resolvedScope(in: host) != nil else { return false }
        do {
            guard try await persistPluginGrant(record, revision: revision), !Task.isCancelled,
                  pluginGrantChanges[record.key] == revision, record.resolvedScope(in: host) != nil else {
                if pluginGrantChanges[record.key] == revision { revokePluginGrant(pluginID: pluginID, personaID: personaID) }
                return false
            }
        } catch {
            pluginGrantProblem = pluginGrantText("The plugin’s access could not be saved.")
            return false
        }
        stopPluginInstances(for: record.key)
        launchPluginGrants.removeAll { $0.key == record.key }
        if !record.isPersistent { launchPluginGrants.append(record) }
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .granted, grantID: record.id,
                                           clientName: record.name, personaID: record.personaID))
        return true
    }

    /// Revocation removes the authority and its active calls immediately, then saves the denial marker.
    public func revokePluginGrant(pluginID: String, personaID: UUID) {
        endPluginGrant(AgentPluginGrantKey(pluginID: pluginID, personaID: personaID), event: .revoked)
    }

    private func endPluginGrant(_ key: AgentPluginGrantKey, event: AgentActivityEntry.Event) {
        let record = (settings.pluginGrants + launchPluginGrants).first { $0.key == key }
        pluginGrantChanges[key] = UUID()
        stopPluginInstances(for: key)
        launchPluginGrants.removeAll { $0.key == key }
        persistPluginRevocation(key)
        if let record {
            activity.record(AgentActivityEntry(date: dependencies.now(), event: event, grantID: record.id,
                                               clientName: record.name, personaID: record.personaID))
        }
    }

    private func stopPluginInstances(for key: AgentPluginGrantKey) {
        for access in Array(pluginAccesses.values) where access.record.key == key {
            stopPluginAccess(access.grant.id)
            oncePluginAccesses[access.record.id] = nil
        }
    }

    func expirePluginGrants() {
        for record in settings.pluginGrants + launchPluginGrants where record.hasExpired(at: dependencies.now()) || record.resolvedScope(in: host) == nil {
            endPluginGrant(record.key, event: .expired)
        }
    }

    func isPluginAccessCurrent(_ access: AgentPluginAccess) -> Bool {
        !access.isStopped && pluginAccesses[access.grant.id] === access
            && pluginGrant(pluginID: access.record.pluginID, personaID: access.record.personaID)?.id == access.record.id
            && (access.record.choice.duration != .once || oncePluginAccesses[access.record.id] == access.grant.id)
    }

    private func pluginGrantText(_ key: String) -> String {
        NSLocalizedString(key, bundle: host.grantLocalizationBundle, comment: "")
    }

    /// Called only after the plugin manager checks the installed plugin's agent.browse permission.
    /// Legacy permission holders get the narrow default once; expired or revoked authority always needs an explicit new choice.
    public func callPluginTool(_ call: AgentToolCall, accessID: UUID, pluginID: String, name: String,
                               personaID: UUID, searchesHistory: Bool, spaceID: UUID? = nil, privateSessionID: UUID? = nil) async -> AgentToolResult {
        guard !Task.isCancelled, canChangeSettings, host.personas.contains(where: { $0.id == personaID }),
              let spaceID = spaceID ?? host.spaces(in: personaID).first?.id else { return AgentToolHost.ended.result }
        expirePluginGrants()
        let key = AgentPluginGrantKey(pluginID: pluginID, personaID: personaID)
        if pluginGrant(pluginID: pluginID, personaID: personaID) == nil, !settings.configuredPluginGrants.contains(key) {
            guard await setPluginGrant(AgentPluginGrantChoice(), pluginID: pluginID, name: name, personaID: personaID, spaceID: spaceID) else {
                return AgentToolHost.ended.result
            }
        }
        guard let record = pluginGrant(pluginID: pluginID, personaID: personaID) else {
            return AgentToolResult(status: .refused, code: "notGranted", text: "Give this plugin browser access in Settings \u{25B8} Extensions before calling agent tools.")
        }
        let access: AgentPluginAccess
        if let current = pluginAccesses[accessID], current.record.id == record.id {
            guard current.record.key == key, current.privateSessionID == privateSessionID, isPluginAccessCurrent(current) else { return AgentToolHost.ended.result }
            access = current
        } else {
            if let previous = pluginAccesses[accessID], previous.record.key != key { return AgentToolHost.ended.result }
            if record.choice.duration == .once, let owner = oncePluginAccesses[record.id], owner != accessID { return AgentToolHost.ended.result }
            guard var grant = record.runtimeGrant(accessID: accessID, in: host) else { return AgentToolHost.ended.result }
            if let privateSessionID {
                grant.personaID = privateSessionID
                grant.spaceID = privateSessionID
                grant.scope = AgentGrantScope(personaIDs: [privateSessionID], spaceIDs: nil)
                grant.scopes.searchHistory = false
            }
            access = AgentPluginAccess(record: record, grant: grant, privateSessionID: privateSessionID)
            pluginAccesses[accessID] = access
            if record.choice.duration == .once { oncePluginAccesses[record.id] = accessID }
            access.isCurrent = { [weak self, weak access] in
                guard let self, let access else { return false }
                return self.isPluginAccessCurrent(access)
            }
        }
        panel.describe(AgentPanelOwner(name: name, access: access.grant.level.localizedTitle, place: privateSessionID == nil ? place(of: access.grant) : Self.privateWindowPlace), for: accessID)
        let outcome = await executePluginCall(call, access: access)
        if let waiting = outcome.waitingCall {
            waiting.whenFinished { [weak self, weak access] outcome in
                if let self, let access, access.isCurrent() {
                    self.recordCall(outcome, of: call, for: access.grant, client: name, privateSessionID: access.privateSessionID)
                    self.recordStep(outcome, of: call, for: access.grant)
                }
                // A call that ran goes on to what waits for its record even when the plugin's access ended meanwhile; an approval_wait waiting on it runs that after its answer.
                waiting.runOrHold(outcome.afterRecord)
            }
        } else {
            if access.isCurrent() {
                recordCall(outcome, of: call, for: access.grant, client: name, privateSessionID: access.privateSessionID)
                recordStep(outcome, of: call, for: access.grant)
            }
            outcome.afterRecord?()
            // An approval_wait runs what its call held for it.
            outcome.waitedCall?.takeAfterRecord()?()
        }
        guard isPluginAccessCurrent(access), !Task.isCancelled else { return AgentToolHost.ended.result }
        return outcome.result
    }

    /// A stopped instance cannot restart agent work; a later plugin instance receives a new access ID.
    func stopPluginAccess(_ accessID: UUID) {
        guard let access = pluginAccesses[accessID], !access.isStopped else { return }
        objectWillChange.send()
        access.isStopped = true
        access.state.cancelCalls()
        outsidePrograms.grantDidEnd(accessID)
        approvals.end(owner: accessID, because: "The plugin's agent access ended.")
        for tab in host.agentTabs(of: accessID) { host.closeAgentTab(tab.id) }
        host.endExtensionPopups(of: accessID)
    }

    /// Disablement and removal end an instance; a one-time grant also ends with that instance.
    public func endPluginAccess(_ accessID: UUID) {
        let record = pluginAccesses[accessID]?.record
        stopPluginAccess(accessID)
        pluginAccesses[accessID] = nil
        host.endSignIns(of: accessID)
        activity.forget(grants: [accessID])
        if let record, record.choice.duration == .once {
            oncePluginAccesses[record.id] = nil
            if pluginGrant(pluginID: record.pluginID, personaID: record.personaID)?.id == record.id {
                endPluginGrant(record.key, event: .expired)
            }
        }
    }
}
