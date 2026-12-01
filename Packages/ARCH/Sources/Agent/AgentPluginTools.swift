// Plugin calls use the shared tool host, with their live grant checked at each tool boundary and after waits.
import AgentControl
import Events
import Foundation

extension AgentService {
    func pluginTabIsInScope(_ tabID: UUID, ownerID: UUID) -> Bool {
        guard let access = pluginAccesses[ownerID] else { return true }
        guard access.isCurrent(), let tab = host.tabs(withIDs: [tabID]).first else { return false }
        return toolHost().isInScope(tab, AgentToolClient(plugin: access))
    }

    func pluginToolClient(_ id: UUID) -> AgentToolClient? {
        guard let access = pluginAccesses[id], access.isCurrent() else { return nil }
        return AgentToolClient(plugin: access)
    }

    /// An authenticated plugin grant with automatic approvals, or a session or grant the user set to Always Allow, may replace an approval card. Questions and handoffs still need human input.
    func configurePluginApprovals() {
        approvals.isPluginOwner = { [weak self] in self?.pluginAccesses[$0] != nil }
        approvals.pluginApprovalIsCurrent = { [weak self] card in
            guard let self, let access = self.pluginAccesses[card.ownerID] else { return true }
            guard access.isCurrent() else { return false }
            guard let tabID = card.tabID else { return true }
            guard let tab = self.host.tabs(withIDs: [tabID]).first else { return false }
            return self.toolHost().access(to: tab, AgentToolClient(plugin: access), state: access.state) != .notTheClients
                && AgentPolicy.showsTitle(of: tab.url, allowsAI: self.dependencies.allowsAI)
        }
        approvals.pluginAnswer = { [weak self] card in
            guard let self else { return nil }
            guard let access = self.pluginAccesses[card.ownerID] else { return self.alwaysAllowAnswer(card) }
            guard access.isCurrent(),
                  access.record.choice.approvals == .automatic, access.record.choice.level != .readOnly else { return nil }
            if let tabID = card.tabID {
                guard let tab = self.host.tabs(withIDs: [tabID]).first,
                      self.toolHost().access(to: tab, AgentToolClient(plugin: access), state: access.state) != .notTheClients,
                      tab.agentOwnerID == access.grant.id || access.record.choice.level == .actInAllTabs else { return nil }
            }
            let answer: AgentApprovalAnswer
            switch card.kind {
            case .question, .handToUser, .requestTab, .shareSessionTab: return nil
            default:
                if card.offers.contains(.allowOnce) { answer = .allowOnce }
                else if card.offers.contains(.allowOnTab) { answer = .allowOnTab }
                else { return nil }
            }
            self.activity.record(AgentActivityEntry(date: self.dependencies.now(), event: .toolCall, grantID: access.grant.id,
                                                    clientName: access.grant.client.displayName, personaID: access.record.personaID,
                                                    tool: "plugin_approval", toolClass: "S", site: card.site, decision: .auto,
                                                    rule: card.rules.map(\.rawValue).joined(separator: ","), outcome: "approvedByPluginGrant"))
            return answer
        }
    }

    /// A session or an outside client's grant in Always Allow answers its own cards that only ask for permission, sensitive ones included, and records each in the activity log. A question, a handoff, a tab to share, and files to pick still wait for the user.
    func alwaysAllowAnswer(_ card: AgentApproval) -> AgentApprovalAnswer? {
        let session = session(withID: card.ownerID)
        let grant = session == nil ? grants.first(where: { $0.id == card.ownerID }) : nil
        guard (session?.mode ?? grant?.level) == .alwaysAllow else { return nil }
        guard card.onlyAsksPermission, let answer = card.narrowestAllowance else { return nil }
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .toolCall, grantID: grant?.id, sessionID: session?.id, clientName: card.clientName,
                                           personaID: session?.personaID ?? grant?.personaID, tool: "always_allow", toolClass: "S", site: card.site, decision: .auto,
                                           rule: card.rules.map(\.rawValue).joined(separator: ","), outcome: "approvedByAlwaysAllow"))
        return answer
    }

    /// Always Allow on a card: offered on the permission cards of a session the user started in Arch, below Always Allow; choosing it switches the session's mode.
    func configureAlwaysAllowCards() {
        approvals.offersAlwaysAllow = { [weak self] card in
            guard let session = self?.session(withID: card.ownerID), session.origin == .app, !session.hasEnded, session.mode != .alwaysAllow else { return false }
            return card.onlyAsksPermission && card.narrowestAllowance != nil
        }
        approvals.didChooseAlwaysAllow = { [weak self] ownerID in
            self?.session(withID: ownerID)?.setMode(.alwaysAllow)
        }
    }

    func executePluginCall(_ call: AgentToolCall, access: AgentPluginAccess) async -> AgentToolHost.Outcome {
        guard access.isCurrent(), !Task.isCancelled else { return AgentToolHost.ended }
        if call.name != "watch_events", call.name != "agent_run" {
            guard AgentToolHost.tools(for: access.grant.level, scopes: access.grant.scopes).contains(where: { $0.name == call.name }) || call.name == "rename_tab" else {
                return AgentToolHost.Outcome(result: AgentToolResult(status: .refused, code: "notGranted", text: "This plugin's grant does not include this tool."))
            }
            return await toolHost().run(call, for: AgentToolClient(plugin: access), state: access.state)
        }
        guard call.name == "watch_events" ? access.grant.scopes.watchEvents : access.grant.scopes.startTasks else {
            return AgentToolHost.Outcome(result: AgentToolResult(status: .refused, code: "notGranted", text: "This plugin's grant does not include this extra scope."))
        }
        guard access.state.countCall(at: dependencies.now()) else { return AgentToolHost.error("limitReached", "This plugin reached its daily tool-call limit.") }
        let box = AgentCallBox(connectionID: nil)
        access.state.runningCalls.append(box)
        defer { access.state.runningCalls.removeAll { $0 === box } }
        box.task = Task {
            let outcome: AgentToolHost.Outcome
            if call.name == "watch_events" {
                if let problem = AgentToolHost.problem(with: call.arguments, for: AgentToolCatalog.watchEvents) {
                    outcome = AgentToolHost.error("invalidArguments", problem)
                } else {
                    outcome = await AgentToolHost.watchEvents(call.arguments, buffer: outsidePrograms.buffer(for: access.grant.id))
                }
            } else {
                let result = await outsideRun(call.arguments, for: access.grant, identity: access.grant.client, run: UUID(), plugin: access)
                let fields = Self.json(of: result) { access.state.handles.tabs.handle(for: $0) }
                outcome = AgentToolHost.Outcome(result: AgentToolResult(status: result.status == .refused ? .refused : result.status == .cancelled ? .denied : .ok,
                                                                       code: result.code, text: result.message ?? result.status.rawValue, structured: fields))
                activity.record(AgentActivityEntry(date: dependencies.now(), event: .agentRun, grantID: access.grant.id,
                                                  clientName: access.grant.client.displayName, personaID: access.record.personaID,
                                                  decision: result.status == .refused ? .refused : .auto, outcome: result.status.rawValue))
            }
            box.finish(access.isCurrent() && !Task.isCancelled ? outcome : AgentToolHost.ended)
        }
        await withTaskCancellationHandler { await box.task?.value } onCancel: { Task { @MainActor in box.task?.cancel() } }
        return box.outcome ?? AgentToolHost.ended
    }

    /// Plugin event access does not depend on the switch for outside programs.
    func deliverPluginEvent(_ event: BrowserEvent) {
        for access in pluginAccesses.values where access.isCurrent() && access.grant.scopes.watchEvents {
            let grant = access.grant
            let buffer = outsidePrograms.buffer(for: grant.id)
            let reader = AgentEventReader(grant: grant, state: access.state, buffer: buffer, ownTabs: Set(host.agentTabs(of: grant.id).map(\.id)),
                                          allowsAI: dependencies.allowsAI, personaID: event.personaID,
                                          allowsPlace: { [host] persona, space in grant.allows(persona: persona, space: space, in: host) })
            if let view = reader.view(of: event) { buffer.append(AgentBufferedEvent(event: event, view: view)) }
            else { buffer.passed(event.sequence) }
        }
    }
}
