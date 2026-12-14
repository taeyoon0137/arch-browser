// A plugin's browser access is separate from its manifest permission and from outside clients' grants.
import AgentControl
import Foundation

/// The choices the user makes in Settings ▸ Extensions, or that install_plugin makes from the installing session's mode. Broad access is never a default, and no choice waits for Touch ID: the grant alone decides what the plugin's agent work may do.
public struct AgentPluginGrantChoice: Codable, Equatable, Sendable {
    public enum PersonaScope: Codable, Hashable, Sendable {
        case own
        case selected(Set<UUID>)
        case all
    }

    public enum SpaceScope: Codable, Hashable, Sendable {
        case own
        case selected(Set<UUID>)
        case all
    }

    public enum Level: String, Codable, CaseIterable, Sendable {
        case readOnly, actInAgentTabs, actInAllTabs
    }

    public enum Approvals: String, Codable, CaseIterable, Sendable {
        case ask, automatic
    }

    public enum Duration: String, Codable, CaseIterable, Sendable {
        case once, untilQuit, day, always

        func expiry(from date: Date) -> AgentGrantExpiry {
            switch self {
            case .once: return .once
            case .untilQuit: return .whenArchQuits
            case .day: return .at(date.addingTimeInterval(24 * 60 * 60))
            case .always: return .whenRevoked
            }
        }
    }

    public var persona: PersonaScope = .own
    public var spaces: SpaceScope = .own
    public var level: Level = .readOnly
    public var scopes = AgentGrantScopes()
    public var approvals: Approvals = .ask
    public var duration: Duration = .untilQuit

    public init() {}
}

/// The installation identity survives a plugin instance ending and distinguishes copies in different Personas.
public struct AgentPluginGrantKey: Codable, Hashable, Sendable {
    public var pluginID: String
    public var personaID: UUID

    public init(pluginID: String, personaID: UUID) {
        self.pluginID = pluginID
        self.personaID = personaID
    }
}

/// A reviewed plugin grant. Only day and always grants are saved; configured identities prevent silent renewal.
public struct AgentPluginGrant: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var pluginID: String
    public var name: String
    /// The Persona where the plugin is installed, irrespective of its selected access scope.
    public var personaID: UUID
    /// The plugin's space when the grant was made; own scope never follows a later window selection.
    public var spaceID: UUID
    public var choice: AgentPluginGrantChoice
    public var grantedAt: Date
    public var expiry: AgentGrantExpiry

    public init(id: UUID = UUID(), pluginID: String, name: String, personaID: UUID, spaceID: UUID,
                choice: AgentPluginGrantChoice = AgentPluginGrantChoice(), grantedAt: Date) {
        self.id = id
        self.pluginID = pluginID
        self.name = name
        self.personaID = personaID
        self.spaceID = spaceID
        self.choice = choice
        self.grantedAt = grantedAt
        expiry = choice.duration.expiry(from: grantedAt)
    }

    public var key: AgentPluginGrantKey { AgentPluginGrantKey(pluginID: pluginID, personaID: personaID) }
    public var showsFullControl: Bool { choice.persona == .all || choice.approvals == .automatic }
    public var isPersistent: Bool { choice.duration == .day || choice.duration == .always }

    public func hasExpired(at date: Date) -> Bool {
        if case .at(let end) = expiry { return date >= end }
        return false
    }

    /// Resolves explicit selections against current places. Missing or empty selections never widen access.
    @MainActor public func resolvedScope(in host: any AgentBrowserHost) -> AgentGrantScope? {
        guard host.personas.contains(where: { $0.id == personaID }) else { return nil }
        let personaIDs: Set<UUID>?
        switch choice.persona {
        case .own: personaIDs = [personaID]
        case .selected(let selected): personaIDs = selected.intersection(host.personas.map(\.id))
        case .all: personaIDs = nil
        }
        let available = host.personas.filter { personaIDs?.contains($0.id) ?? true }.flatMap { host.spaces(in: $0.id) }
        let spaceIDs: Set<UUID>?
        switch choice.spaces {
        case .own: spaceIDs = available.contains(where: { $0.id == spaceID }) ? [spaceID] : []
        case .selected(let selected): spaceIDs = selected.intersection(available.map(\.id))
        case .all: spaceIDs = nil
        }
        guard !available.isEmpty, personaIDs?.isEmpty != true, spaceIDs?.isEmpty != true else { return nil }
        return AgentGrantScope(personaIDs: personaIDs, spaceIDs: spaceIDs)
    }

    @MainActor func runtimeGrant(accessID: UUID, in host: any AgentBrowserHost) -> AgentGrant? {
        guard let scope = resolvedScope(in: host) else { return nil }
        let identity = AgentClientIdentity(key: .unsigned(path: "plugin:\(personaID)/\(pluginID)", codeHash: pluginID), name: name,
                                           executablePath: "", host: nil, isInterpreter: false)
        let allowedPersonas = host.personas.filter { scope.personaIDs?.contains($0.id) ?? true }
        let destinations = allowedPersonas.flatMap { persona in
            host.spaces(in: persona.id).filter { scope.spaceIDs?.contains($0.id) ?? true }.map { (persona.id, $0.id) }
        }
        guard let destination = destinations.first(where: { $0.1 == spaceID }) ?? destinations.first else { return nil }
        return AgentGrant(id: accessID, client: identity, personaID: destination.0, spaceID: destination.1,
                          level: choice.level == .readOnly ? .readOnly : .askBeforeActing, scopes: choice.scopes,
                          expiry: expiry, grantedAt: grantedAt, scope: scope)
    }
}
