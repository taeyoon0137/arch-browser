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

    /// A plugin grant with automatic approvals, or a session or grant the user set to Always Allow, answers its own cards. With automatic approvals, a card the grant's level covers is allowed as narrowly as it offers, one it does not cover, as a step in Read Only or in a tab the level does not reach, is denied, and a question, a handoff, a tab request, or a file choice ends at once as not answered, so that a plugin's automated work never waits for the user. A grant that asks each time shows the card, which ends at its deadline.
    func configurePluginApprovals() {
        approvals.pluginApprovalIsCurrent = { [weak self] card in
            guard let self, let access = self.pluginAccesses[card.ownerID] else { return true }
            guard access.isCurrent() else { return false }
            guard let tabID = card.tabID else { return true }
            guard let tab = self.host.tabs(withIDs: [tabID]).first else { return false }
            return self.toolHost().access(to: tab, AgentToolClient(plugin: access), state: access.state) != .notTheClients
        }
        approvals.pluginAnswer = { [weak self] card in
            guard let self else { return nil }
            guard let access = self.pluginAccesses[card.ownerID] else { return self.alwaysAllowAnswer(card) }
            guard access.isCurrent(), access.record.choice.approvals == .automatic else { return nil }
            let answer: AgentApprovalAnswer
            let outcome: String
            if !card.onlyAsksPermission {
                (answer, outcome) = (.timedOut, "notAnsweredByPluginGrant")
            } else if access.record.choice.level == .readOnly || !self.pluginLevelReaches(card, access: access) {
                (answer, outcome) = (.deny, "deniedByPluginGrant")
            } else if let allowance = card.narrowestAllowance {
                (answer, outcome) = (allowance, "approvedByPluginGrant")
            } else {
                (answer, outcome) = (.deny, "deniedByPluginGrant")
            }
            self.activity.record(AgentActivityEntry(date: self.dependencies.now(), event: .toolCall, grantID: access.grant.id,
                                                    clientName: access.grant.client.displayName, personaID: access.privateSessionID == nil ? access.record.personaID : nil,
                                                    tool: "plugin_approval", toolClass: "S", site: access.privateSessionID == nil ? card.site : nil,
                                                    decision: answer.allows ? .auto : answer == .timedOut ? .timedOut : .denied,
                                                    rule: card.rules.map(\.rawValue).joined(separator: ","), outcome: outcome), persisted: access.privateSessionID == nil)
            return answer
        }
    }

    /// Whether the plugin's level reaches the card's tab: its own agent tab, or with Act in All Tabs a tab of the user's that its grant reaches. A card about no tab is the grant's own.
    private func pluginLevelReaches(_ card: AgentApproval, access: AgentPluginAccess) -> Bool {
        guard let tabID = card.tabID else { return true }
        guard let tab = host.tabs(withIDs: [tabID]).first,
              toolHost().access(to: tab, AgentToolClient(plugin: access), state: access.state) != .notTheClients else { return false }
        return tab.agentOwnerID == access.grant.id || access.record.choice.level == .actInAllTabs
    }

    /// A session or an outside client's grant in Always Allow answers its own cards that only ask for permission, sensitive ones included, and records each in the activity log. A question, a handoff, a tab to share, and files to pick still wait for the user.
    func alwaysAllowAnswer(_ card: AgentApproval) -> AgentApprovalAnswer? {
        let session = session(withID: card.ownerID)
        let grant = session == nil ? grants.first(where: { $0.id == card.ownerID }) : nil
        guard (session?.mode ?? grant?.level) == .alwaysAllow else { return nil }
        guard card.onlyAsksPermission, let answer = card.narrowestAllowance else { return nil }
        recordAutomaticAnswer(card, session: session, grant: grant, tool: "always_allow", outcome: "approvedByAlwaysAllow")
        return answer
    }

    /// Records a card that answered itself without the user, as Always Allow's are recorded. A private window's session keeps its entry in memory only, without its window's place or the page's site, as its steps' entries.
    private func recordAutomaticAnswer(_ card: AgentApproval, session: AgentSession?, grant: AgentGrant?, tool: String, outcome: String) {
        let isPrivate = session?.isPrivate == true || card.tabID.map { host.tabs(withIDs: [$0]).first?.isPrivate == true } == true
        activity.record(AgentActivityEntry(date: dependencies.now(), event: .toolCall, grantID: grant?.id, sessionID: session?.id, clientName: card.clientName,
                                           personaID: isPrivate ? nil : session?.personaID ?? grant?.personaID, tool: tool, toolClass: "S", site: isPrivate ? nil : card.site,
                                           decision: .auto, rule: card.rules.map(\.rawValue).joined(separator: ","), outcome: outcome),
                        persisted: !isPrivate)
    }

    /// The mode alone decides (docs/agents.md, Modes): once a session's mode or an outside client's grant level changes, each of its waiting cards is decided again under the new one. In Always Allow, the cards that only ask for permission answer themselves as when they open there (`alwaysAllowAnswer(_:)`); in Act in Agent Tabs, a card whose step that mode runs without asking answers itself as allowed, as narrowly as it offers, and is recorded the same way; a card the new mode refuses, as in Read Only, answers as refused; a card the new mode does not show, as a tab request in Always Allow or a page's file chooser in Act in Agent Tabs, answers `notAsked` and its call goes on as without one; and the others, as questions, handoffs, and steps the new mode still asks about, keep waiting. The page questions the old mode left to the user in its tabs are decided again too (`AgentBrowserHost.agentModeDidChange(ownerID:)`).
    func cardsFollowMode(of ownerID: UUID) {
        guard pluginAccesses[ownerID] == nil else { return }
        let session = session(withID: ownerID)
        let grant = session == nil ? grants.first(where: { $0.id == ownerID }) : nil
        guard let level = session?.mode ?? grant?.level else { return }
        approvals.redecide(owner: ownerID, under: level) { card in
            if level == .alwaysAllow { return alwaysAllowAnswer(card) }
            guard card.modeDecides?(level) == .runs, card.onlyAsksPermission, let answer = card.narrowestAllowance else { return nil }
            recordAutomaticAnswer(card, session: session, grant: grant, tool: "mode_allow", outcome: "approvedBy\(level.rawValue.prefix(1).uppercased() + level.rawValue.dropFirst())")
            return answer
        }
        // The page questions the old mode left to the user in its tabs follow too (P8, P9).
        host.agentModeDidChange(ownerID: ownerID)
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
            if let watched = await runPluginWatchTool(call, access: access) { return watched }
            return await toolHost().run(call, for: AgentToolClient(plugin: access), state: access.state)
        }
        guard call.name == "watch_events" ? access.grant.scopes.watchEvents : access.grant.scopes.startTasks else {
            return AgentToolHost.Outcome(result: AgentToolResult(status: .refused, code: "notGranted", text: "This plugin's grant does not include this extra scope."))
        }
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
                let runID = UUID()
                let result = await outsideRun(call.arguments, for: access.grant, identity: access.grant.client, run: runID, plugin: access)
                let fields = Self.json(of: result) { access.state.handles.tabs.handle(for: $0) }
                let status: AgentResultStatus = switch result.status {
                case .completed: .ok
                case .failed: .error
                case .timedOut: .timeout
                case .cancelled: .denied
                case .refused: .refused
                }
                outcome = AgentToolHost.Outcome(result: AgentToolResult(status: status,
                                                                       code: result.code, text: result.message ?? result.status.rawValue, structured: fields))
                if access.isCurrent() { activity.record(AgentActivityEntry(date: dependencies.now(), event: .agentRun, grantID: access.grant.id,
                                                  clientName: access.grant.client.displayName, personaID: access.privateSessionID == nil ? access.record.personaID : nil,
                                                  decision: result.status == .refused ? .refused : .auto, rule: result.status == .refused ? result.code : nil, outcome: result.status.rawValue,
                                                  model: result.model.map { "\($0.provider.rawValue)/\($0.model)" }, runID: runID), persisted: access.privateSessionID == nil) }
            }
            box.finish(access.isCurrent() && !Task.isCancelled ? outcome : AgentToolHost.ended)
        }
        await withTaskCancellationHandler { await box.task?.value } onCancel: { Task { @MainActor in box.task?.cancel() } }
        return box.outcome ?? AgentToolHost.ended
    }

    /// Plugin event access does not depend on the switch for outside programs.
    func deliverPluginEvent(_ event: BrowserEvent, isPrivate: Bool = false) {
        for access in pluginAccesses.values where access.isCurrent() && access.grant.scopes.watchEvents {
            guard isPrivate ? access.privateSessionID == event.personaID : access.privateSessionID == nil else { continue }
            let grant = access.grant
            let buffer = outsidePrograms.buffer(for: grant.id)
            let reader = AgentEventReader(grant: grant, state: access.state, buffer: buffer, ownTabs: Set((access.privateSessionID.map { host.privateTabs(in: $0) } ?? host.agentTabs(of: grant.id)).map(\.id)), personaID: event.personaID,
                                          allowsPlace: { [host] persona, space in access.privateSessionID.map { $0 == persona } ?? grant.allows(persona: persona, space: space, in: host) })
            if let view = reader.view(of: event) { buffer.append(AgentBufferedEvent(event: event, view: view)) }
            else { buffer.passed(event.sequence) }
        }
    }
}
