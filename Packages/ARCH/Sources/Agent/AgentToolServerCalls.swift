// Calls of tools on the user's own MCP servers in an in-app Claude Code session (docs/agents.md, The user's own MCP servers), as the session's mode decides: Act in Agent Tabs, Always Allow, and a tool the user allowed for the session answer at once; Ask Before Acting shows a card with the server, the tool, and the call's exact input; Read Only refuses. The transcript shows each call as a step.
import AI
import AgentControl
import Foundation

extension AgentService {
    /// How long a card about one of the user's servers' tools waits before it counts as denied.
    static let toolServerCallWindow: TimeInterval = 300

    func answerToolServerCall(_ permission: AIAgentToolPermission, in session: AgentSession) async -> AIAgentToolPermission.Answer {
        guard !session.hasEnded, session.isTurnRunning, !session.isTakenOver else {
            return .deny("The session is not running a turn, so Arch did not run this tool.")
        }
        let name = permission.displayName ?? permission.name
        if session.mode == .readOnly {
            recordToolServerCall(permission, name: name, allowed: false, in: session)
            return .deny("The session is Read Only, so Arch did not run this tool.")
        }
        if session.mode != .askBeforeActing || session.allowedToolServerTools.contains(permission.tool) {
            recordToolServerCall(permission, name: name, allowed: true, in: session)
            return .allow
        }
        let now = dependencies.now()
        var card = AgentApproval(ownerID: session.id, clientName: session.title, isOutsideClient: false, kind: .toolServerCall, isSensitive: false,
                                 offers: [.allowOnce, .allowForSession, .deny, .denyAndStop],
                                 action: "Use \(name) on \(permission.server)", exactText: permission.input,
                                 createdAt: now, deadline: now.addingTimeInterval(Self.toolServerCallWindow))
        card.displayAction = AgentCardText.toolServerCall(name: name, server: permission.server)
        let answer = await approvals.request(card)
        guard !session.hasEnded, !session.isTakenOver else { return .deny("The session ended before the user answered.") }
        switch answer {
        case .allowForSession:
            session.allowedToolServerTools.insert(permission.tool)
            fallthrough
        case .allowOnce, .alwaysAllow:
            recordToolServerCall(permission, name: name, allowed: true, in: session)
            return .allow
        case .denyAndStop:
            recordToolServerCall(permission, name: name, allowed: false, in: session)
            session.stop()
            return .deny("The user denied this tool call and stopped the turn in Arch.")
        case .timedOut:
            recordToolServerCall(permission, name: name, allowed: false, in: session)
            return .deny("The user did not answer in time, so Arch did not run this tool.")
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
