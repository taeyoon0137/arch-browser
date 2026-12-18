// Calls of tools on the user's own MCP servers in an in-app Claude Code session (docs/agents.md, The user's own MCP servers), as the session's mode decides: Act in Agent Tabs, Always Allow, and a tool the user allowed for the session answer at once; Ask Before Acting shows a card with the server, the tool, and the call's exact input; Read Only refuses. The transcript shows each call as a step.
import AI
import AgentControl
import Foundation

extension AgentService {
    func answerToolServerCall(_ permission: AIAgentToolPermission, in session: AgentSession) async -> AIAgentToolPermission.Answer {
        guard !session.hasEnded, session.isTurnRunning, !session.isTakenOver else {
            return .deny("The session is not running a turn, so Arch did not run this tool.")
        }
        let name = permission.displayName ?? permission.name
        let verdict = AgentModeVerdict.standard(session.mode)
        if verdict == .refuses {
            recordToolServerCall(permission, name: name, allowed: false, in: session)
            return .deny("The session is Read Only, so Arch did not run this tool.")
        }
        if verdict == .runs || session.allowedToolServerTools.contains(permission.tool) {
            recordToolServerCall(permission, name: name, allowed: true, in: session)
            return .allow
        }
        let now = dependencies.now()
        var card = AgentApproval(ownerID: session.id, clientName: session.title, isOutsideClient: false, kind: .toolServerCall, isSensitive: false,
                                 offers: [.allowOnce, .allowForSession, .deny, .denyAndStop],
                                 action: "Use \(name) on \(permission.server)", exactText: permission.input,
                                 createdAt: now, deadline: now.addingTimeInterval(sessionQuestionWindow))
        card.displayAction = AgentCardText.toolServerCall(name: name, server: permission.server)
        // Read Only refuses the call, Ask Before Acting asks, and the other modes run it.
        card.modeDecides = AgentModeVerdict.standard
        let answer = await approvals.request(card)
        guard !session.hasEnded, !session.isTakenOver else { return .deny("The session ended before the user answered.") }
        switch answer {
        case .allowForSession:
            session.allowedToolServerTools.insert(permission.tool)
            fallthrough
        case .allowOnce, .alwaysAllow, .notAsked:
            recordToolServerCall(permission, name: name, allowed: true, in: session)
            return .allow
        case .denyAndStop:
            recordToolServerCall(permission, name: name, allowed: false, in: session)
            session.stop()
            return .deny("The user denied this tool call and stopped the turn in Arch.")
        case .timedOut:
            recordToolServerCall(permission, name: name, allowed: false, in: session)
            return .deny("The user did not answer in time, so Arch did not run this tool.")
        case .refused(let sentence):
            recordToolServerCall(permission, name: name, allowed: false, in: session)
            return .deny(sentence)
        default:
            recordToolServerCall(permission, name: name, allowed: false, in: session)
            return .deny("The user denied this tool call in Arch.")
        }
    }

    private func recordToolServerCall(_ permission: AIAgentToolPermission, name: String, allowed: Bool, in session: AgentSession) {
        let english = allowed ? "Used \(name) on \(permission.server)" : "\(name) on \(permission.server) was denied"
        let shown = allowed ? localized("Used \(name) on \(permission.server)") : localized("\(name) on \(permission.server) was denied")
        session.record(AgentStep(tool: permission.tool, sentence: shown, tabHandle: nil, tabID: nil, status: allowed ? .ok : .denied,
                                 sourceSentence: shown == english ? nil : english))
    }
}
