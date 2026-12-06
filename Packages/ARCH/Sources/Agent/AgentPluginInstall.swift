// install_plugin (docs/agents.md, Plugins from agents): an in-app session installs a plugin folder it wrote with write_file, as the session's mode allows: without asking in Act in Agent Tabs and Always Allow, after a card in Ask Before Acting, and never in Read Only, which does not offer it. The app sets `AgentService.installPlugin`, which stages, checks, grants, installs, and enables the package in the session's Persona.
// A plugin that uses agent tools also gets the browser access the session's mode implies, so that it works without another step in Settings.
import AgentControl
import Foundation

extension AgentToolHost {
    /// install_plugin: a folder with `plugin.json` or `manifest.json`, wherever it is; the mode alone decides.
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
        // The plugin goes in the Persona the agent names among those its range reaches, or in the session's own.
        var personaID = client.personaID
        if let named = arguments["persona"]?.stringValue, !named.isEmpty {
            guard let match = allowedPersonas(for: client).first(where: { $0.name.localizedCaseInsensitiveCompare(named) == .orderedSame }) else {
                return Self.error("personaNotFound", "No Persona named \u{201C}\(named)\u{201D} is in this session's reach. Call list_spaces for the Personas.")
            }
            personaID = match.id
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
            card.modeDecides = AgentModeVerdict.standard
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: "", client: client) { return ended }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            decision = approvalDecision(card)
        case .actInAgentTabs, .alwaysAllow:
            break
        }
        switch await install(folder, personaID) {
        case .success(let plugin):
            var text = "Installed and enabled the plugin \(plugin.id) in the Persona \u{201C}\(host.personas.first { $0.id == personaID }?.name ?? "")\u{201D}."
            var structured: [String: AgentJSON] = ["plugin": .string(plugin.id)]
            if plugin.usesAgentTools, let choice = AgentPluginGrantChoice.implied(by: client.level, searchesHistory: client.scopes.searchHistory),
               let spaceID = personaID == client.personaID ? client.spaceID : host.spaces(in: personaID).first?.id,
               let grantor = pluginGrantor {
                let granted = await grantor(choice, plugin, personaID, spaceID)
                structured["agentAccess"] = .bool(granted)
                text += granted ? " It has browser access as this session's mode allows." : " Arch could not give it browser access; the user can give it in Settings > Plugins."
            }
            return Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)),
                           step: sentence, shownStep: localized("Install the plugin in \(folder.path)"), decision: decision)
        case .failure(let refusal):
            return Outcome(result: AgentToolResult(status: .refused, code: "pluginRefused", text: "Arch refused the plugin: \(refusal.reason)"), decision: decision)
        }
    }
}

/// A plugin that install_plugin installed: its identifier, its name, and whether its manifest asks for `agent.browse`, so that it calls agent tools under a plugin grant.
public struct AgentInstalledPlugin: Equatable, Sendable {
    public var id: String
    public var name: String
    public var usesAgentTools: Bool

    public init(id: String, name: String, usesAgentTools: Bool) {
        self.id = id
        self.name = name
        self.usesAgentTools = usesAgentTools
    }
}

extension AgentPluginGrantChoice {
    /// The browser access the mode of the session that installs a plugin implies: in its own Persona and space, always, with History Search as the session has it. Ask Before Acting acts in agent tabs and asks each time; Act in Agent Tabs approves automatically there; Always Allow acts in all tabs and approves automatically. Read Only installs nothing.
    static func implied(by mode: AgentAccessLevel, searchesHistory: Bool) -> AgentPluginGrantChoice? {
        var choice = AgentPluginGrantChoice()
        switch mode {
        case .readOnly: return nil
        case .askBeforeActing: choice.level = .actInAgentTabs
        case .actInAgentTabs: (choice.level, choice.approvals) = (.actInAgentTabs, .automatic)
        case .alwaysAllow: (choice.level, choice.approvals) = (.actInAllTabs, .automatic)
        }
        choice.scopes.searchHistory = searchesHistory
        choice.duration = .always
        return choice
    }
}

extension AgentService {
    /// Gives a plugin that a session installed the access its mode implies, unless the plugin already has a grant in the Persona, which stays as the user set it. Says whether the plugin has a grant afterwards.
    func grantInstalledPlugin(_ choice: AgentPluginGrantChoice, plugin: AgentInstalledPlugin, personaID: UUID, spaceID: UUID) async -> Bool {
        if pluginGrant(pluginID: plugin.id, personaID: personaID) != nil { return true }
        return await setPluginGrant(choice, pluginID: plugin.id, name: plugin.name, personaID: personaID, spaceID: spaceID)
    }
}

/// Why Arch refused a plugin package, as its check words it.
public struct AgentPluginRefusal: Error, Equatable, Sendable {
    public var reason: String
    public init(_ reason: String) { self.reason = reason }
}
