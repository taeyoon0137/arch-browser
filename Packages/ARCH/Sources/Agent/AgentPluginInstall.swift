// install_plugin (docs/agents.md, Plugins from agents): an in-app session installs a plugin folder it wrote with write_file, as the session's mode allows: without asking in Act in Agent Tabs and Always Allow, after a card in Ask Before Acting, and never in Read Only, which does not offer it. The app sets `AgentService.installPlugin`, which stages, checks, grants, installs, and enables the package in the session's Persona.
import AgentControl
import Foundation

extension AgentToolHost {
    /// install_plugin: a folder with `plugin.json` or `manifest.json`, outside Arch's data folder.
    func installPlugin(_ arguments: [String: AgentJSON], _ client: AgentToolClient, box: AgentCallBox) async -> Outcome {
        guard let install = pluginInstaller else { return Self.error("notAvailable", "Arch cannot install plugins now.") }
        let folder: URL
        switch filePath(arguments["path"]?.stringValue, tool: "install_plugin") {
        case .value(let resolved): folder = resolved
        case .outcome(let failure): return failure
        }
        guard ["plugin.json", "manifest.json"].contains(where: { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }) else {
            return Self.error("notAPlugin", "\(folder.path) has no plugin.json or manifest.json. Write the plugin's files there first.")
        }
        let sentence = "Install the plugin in \(folder.path)"
        var decision: AgentActivityEntry.Decision?
        switch client.level {
        case .readOnly:
            return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: "The session is Read Only, so agents do not install plugins."))
        case .askBeforeActing:
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .denyAndStop, .reply("")], action: sentence, exactText: folder.path,
                                     connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = localized("Install the plugin in \(folder.path)")
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: "", client: client) { return ended }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            decision = approvalDecision(card)
        case .actInAgentTabs, .alwaysAllow:
            break
        }
        switch await install(folder, client.personaID) {
        case .success(let id):
            return Outcome(result: AgentToolResult(status: .ok, text: "Installed and enabled the plugin \(id) in this session's Persona.", structured: ["plugin": .string(id)]),
                           step: sentence, shownStep: localized("Install the plugin in \(folder.path)"), decision: decision)
        case .failure(let refusal):
            return Outcome(result: AgentToolResult(status: .refused, code: "pluginRefused", text: "Arch refused the plugin: \(refusal.reason)"), decision: decision)
        }
    }
}

/// Why Arch refused a plugin package, as its check words it.
public struct AgentPluginRefusal: Error, Equatable, Sendable {
    public var reason: String
    public init(_ reason: String) { self.reason = reason }
}
