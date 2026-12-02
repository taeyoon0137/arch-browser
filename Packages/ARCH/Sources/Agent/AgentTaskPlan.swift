// What an outside client's `task/start` becomes (docs/agents.md, arch-cli ▸ `arch-cli task`; Modes): the session's space among the grant's Persona's spaces, by name or the grant's own, its model among the models that can run a session, on the user's CLI or an API key, by name or the route's, and its mode, at the grant's level, which the client's mode can only lower. The client's text adds nothing to the site scope, and no tab is attached at the start; the session may ask the user for one with request_tab.
import AgentControl
import AI
import Foundation

/// The space, model, and mode that an outside client's `task/start` runs with.
struct AgentTaskPlan: Equatable {
    var spaceID: UUID
    var model: AIModelRef?
    var mode: AgentAccessLevel

    /// A sentence for the client when the task names what the grant's Persona or Settings lack.
    struct Refusal: Error, Equatable {
        var message: String
    }

    static func make(for start: AgentTaskStart, grant: AgentGrant, spaces: [AgentSpaceInfo], models: [AIModelRef]) throws -> AgentTaskPlan {
        let space: AgentSpaceInfo
        if let name = start.space {
            guard let named = spaces.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) else {
                throw Refusal(message: "The grant's Persona has no space named \(name).")
            }
            space = named
        } else {
            guard let own = spaces.first(where: { $0.id == grant.spaceID }) ?? spaces.first else { throw Refusal(message: "The grant's Persona has no space.") }
            space = own
        }
        var model: AIModelRef?
        if let name = start.model {
            guard let named = models.first(where: { $0.model == name }) else { throw Refusal(message: "No model that can run an agent session is named \(name) in Settings \u{25B8} AI.") }
            model = named
        }
        return AgentTaskPlan(spaceID: space.id, model: model, mode: mode(requested: start.mode, grant: grant.level))
    }

    /// The client's mode can only lower the level the user granted it.
    static func mode(requested: AgentAccessLevel?, grant: AgentAccessLevel) -> AgentAccessLevel {
        requested?.capped(at: grant) ?? grant
    }
}
