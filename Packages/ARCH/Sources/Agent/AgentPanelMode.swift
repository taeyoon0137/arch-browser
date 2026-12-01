// The menu bar's Agent Mode items (docs/agents.md, Agent panel): the mode of what a window's agent panel shows, a session's or the task form's choice, which the user can set from the menu bar and the keyboard as from the panel's own menu, at once.
import AgentControl
import Foundation

extension AgentService {
    /// The modes the menu offers, in order, by their titles.
    public static var panelModeTitles: [String] { AgentAccessLevel.allCases.map(\.localizedTitle) }

    /// The position of the mode of what the panel shows: a session that has not ended, or the task form's choice; nil for neither.
    public func panelModeIndex(session sessionID: UUID?, composer: AgentComposerContext?) -> Int? {
        let mode: AgentAccessLevel?
        if let sessionID {
            mode = session(withID: sessionID).flatMap { $0.hasEnded ? nil : $0.mode }
        } else if let composer {
            mode = composer.mode ?? newSessionMode
        } else {
            mode = nil
        }
        return mode.flatMap { AgentAccessLevel.allCases.firstIndex(of: $0) }
    }

    /// Sets the mode of what the panel shows, lower or higher, at once.
    public func setPanelMode(index: Int, session sessionID: UUID?, composer: AgentComposerContext?) {
        guard AgentAccessLevel.allCases.indices.contains(index) else { return }
        let mode = AgentAccessLevel.allCases[index]
        if let sessionID, let session = session(withID: sessionID), !session.hasEnded {
            session.setMode(mode)
        } else if let composer {
            composer.mode = mode
        }
    }
}
