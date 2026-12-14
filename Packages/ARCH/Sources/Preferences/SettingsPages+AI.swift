// The pages this file's sections show (`SettingsPages`).
import AI
import SwiftUI

extension SettingsPages {
    /// The page of Settings ▸ AI, or the detail screen `route` opened in it.
    static func ai(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        switch route {
        case .aiConnections: AnyView(AIConnectionsPage())
        case .aiFeature(let id): AnyView(AIFeatureDetailPage(featureID: AIFeatureID(rawValue: id)))
        case .aiExcludedSites: AnyView(AIExcludedSitesPage())
        case .modelTiers: AnyView(AIModelTiersPage())
        case .connectionDiagnostics: AnyView(AIConnectionDiagnosticsPage())
        case .agentTasks: agentTasksPage(services: services)
        default: AnyView(AISettingsView(agents: services.agents, hooks: services.hooks))
        }
    }

}
