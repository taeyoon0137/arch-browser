// The question the grant sheet asks and the user's answer (docs/agents.md, Outside clients: identity, grants, revocation), apart from the sheet, so that the service's rules run against a fake prompt in tests: which Persona, space, access, scopes, and duration, and which grants ask for Touch ID or the login password when the user turned that on.
import AgentControl
import Foundation
import LocalAuthentication

/// What the sheet shows: the client and the Personas and spaces it may get.
public struct AgentGrantRequest: Sendable {
    public var client: AgentClientIdentity
    /// The user's own Personas, without the Agents Persona.
    public var personas: [AgentPersonaInfo]
    /// The Agents Persona's spaces while it exists; empty before Arch creates it with its first space.
    public var agentsSpaces: [AgentSpaceInfo]
    public var agentsPersona: AgentPersonaInfo?
    public var personaOrder: [UUID]
    public var spacesByPersona: [UUID: [AgentSpaceInfo]]
    /// Whether Allow asks for Touch ID or the login password for a choice that needs it: Settings' Ask for Touch ID When Allowing Programs.
    public var asksForTouchID = false
    /// How long the sheet stays open before it closes as Don't Allow: Settings' outside approval window.
    public var window = TimeInterval(AgentLimits.outsideApprovalDefaultMinutes * 60)

    public init(client: AgentClientIdentity, personas: [AgentPersonaInfo], agentsSpaces: [AgentSpaceInfo], spacesByPersona: [UUID: [AgentSpaceInfo]], agentsPersona: AgentPersonaInfo? = nil, personaOrder: [UUID] = []) {
        self.client = client
        self.personas = personas
        self.agentsSpaces = agentsSpaces
        self.agentsPersona = agentsPersona
        self.personaOrder = personaOrder
        self.spacesByPersona = spacesByPersona
    }

    public var selectablePersonas: [AgentPersonaInfo] {
        let choices = personas + (agentsPersona.map { [$0] } ?? [])
        return personaOrder.isEmpty ? choices : choices.sorted { (personaOrder.firstIndex(of: $0.id) ?? Int.max) < (personaOrder.firstIndex(of: $1.id) ?? Int.max) }
    }

    public func spacesForPersona(_ id: UUID) -> [AgentSpaceInfo] { id == agentsPersona?.id ? agentsSpaces : spacesByPersona[id] ?? [] }

    /// Returns the spaces available for the chosen Persona.
    public func spaces(of persona: AgentGrantChoice.PersonaChoice) -> [AgentSpaceInfo] {
        switch persona {
        case .agents: return agentsSpaces
        case .existing(let id): return spacesByPersona[id] ?? []
        case .selected(let ids): return selectablePersonas.filter { ids.contains($0.id) }.flatMap { spacesForPersona($0.id) }
        case .all: return personas.flatMap { spacesByPersona[$0.id] ?? [] } + agentsSpaces
        }
    }
}

/// The user's Allow, with the sheet's choices. Every field starts at the design's default.
public struct AgentGrantChoice: Equatable, Sendable {
    /// The Agents Persona or one of the user's existing Personas.
    public enum PersonaChoice: Hashable, Sendable {
        /// The Agents Persona, which Arch creates on first use.
        case agents
        /// One of the user's own Personas, whose sign-ins the client then reads with.
        case existing(UUID)
        case selected(Set<UUID>)
        case all
    }

    public enum SpaceChoice: Hashable, Sendable {
        case own
        case selected(Set<UUID>)
        case all
    }

    /// How long an outside client's grant remains valid.
    public enum Duration: String, CaseIterable, Sendable {
        case once
        case untilQuit
        case day
        case untilRevoked

        public var title: String {
            switch self {
            case .once: return "Once"
            case .untilQuit: return localized("Until Arch Quits")
            case .day: return localized("For 24 Hours")
            case .untilRevoked: return localized("Until I Revoke It")
            }
        }

        /// Converts the selected duration into the grant's expiry rule.
        func expiry(from date: Date) -> AgentGrantExpiry {
            switch self {
            case .once: return .once
            case .untilQuit: return .whenArchQuits
            case .day: return .at(date.addingTimeInterval(24 * 60 * 60))
            case .untilRevoked: return .whenRevoked
            }
        }
    }

    public var persona: PersonaChoice = .agents
    /// nil: the Persona's first space.
    public var spaceID: UUID?
    /// nil preserves destination-based scope for callers that predate explicit space choices.
    public var spaces: SpaceChoice?
    public var level: AgentAccessLevel = .readOnly
    public var scopes = AgentGrantScopes()
    public var duration: Duration = .untilQuit

    public init(persona: PersonaChoice = .agents, spaceID: UUID? = nil, level: AgentAccessLevel = .readOnly, scopes: AgentGrantScopes = AgentGrantScopes(), duration: Duration = .untilQuit, spaces: SpaceChoice? = nil) {
        self.persona = persona
        self.spaceID = spaceID
        self.spaces = spaces
        self.level = level
        self.scopes = scopes
        self.duration = duration
    }

    /// With Ask for Touch ID When Allowing Programs on, every grant asks for Touch ID or the login password except Read Only in the Agents Persona with no extra scope until Arch quits; a grant in one of the user's own Personas reads with their sign-ins, so it always asks then.
    public var needsAuthentication: Bool {
        !(persona == .agents && level == .readOnly && scopes.isEmpty && (duration == .untilQuit || duration == .once))
    }
}

/// Shows the grant sheet. `ask` returns nil for Don't Allow, a sheet that timed out, and one that `cancelAll()` closed.
@MainActor public protocol AgentGrantPrompting: AnyObject {
    func ask(_ request: AgentGrantRequest) async -> AgentGrantChoice?
    /// Closes every sheet as Don't Allow, as at quit.
    func cancelAll()
}

/// Touch ID or the login password, through LocalAuthentication.
public protocol AgentAuthenticating: Sendable {
    func authenticate(reason: String) async -> Bool
}

/// Uses LocalAuthentication to verify the device owner before a grant.
public struct AgentDeviceOwnerAuthentication: AgentAuthenticating {
    public init() {}

    public func authenticate(reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
