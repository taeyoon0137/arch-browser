// The pages of Settings ▸ Automation (`SettingsPages`): the section's page, Other Programs, and its Command-Line Tools, Agent Skills, Agent Activity, and Access for <program> screens.
import SwiftUI

extension SettingsPages {
    /// The page of Settings ▸ Automation, or the detail screen `route` opened in it.
    static func automation(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        switch route {
        case .otherPrograms?:
            return services.agents.map { AnyView(OtherProgramsPage(service: $0)) } ?? AnyView(EmptyView())
        case .commandLineTools?:
            return AnyView(CommandLineToolsPage())
        case .agentSkills?:
            return AnyView(AgentSkillsPage())
        case .agentActivity?:
            return services.agents.map { agents in
                AnyView(AgentActivityPage(activity: agents.activity, hookName: { id in services.hooks?.hooks.first { $0.id == id }?.name }))
            } ?? AnyView(EmptyView())
        case .programAccess(let grant)?:
            return services.agents.map { AnyView(ProgramAccessPage(service: $0, grantID: grant)) } ?? AnyView(EmptyView())
        default:
            return AnyView(AutomationPage(agents: services.agents, hooks: services.hooks))
        }
    }
}
