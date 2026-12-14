// The Agent Tasks detail screen of Settings ▸ AI (`SettingsPages`), which the AI page shows for `SettingsRoute.agentTasks`.
import SwiftUI

extension SettingsPages {
    /// AI ▸ Agent Tasks, or nothing when the app shell set no agents' service.
    static func agentTasksPage(services: SettingsServices) -> AnyView {
        services.agents.map { AnyView(AgentTasksPage(service: $0)) } ?? AnyView(EmptyView())
    }
}
