// Which page each Settings section and detail screen shows (`SettingsShell.swift`). Each section's page comes from its own `SettingsPages+<Group>.swift`; this file only picks it.
import SwiftUI

@MainActor enum SettingsPages {
    /// The page of `section`, or the detail screen `route` opened in it.
    static func page(_ section: SettingsSection, route: SettingsRoute?, services: SettingsServices) -> AnyView {
        switch section {
        case .general: general(route: route, services: services)
        case .search: search(route: route, services: services)
        case .tabsAndAppearance: tabsAndAppearance(route: route, services: services)
        case .websites: websites(route: route, services: services)
        case .extensions: extensions(route: route, services: services)
        case .ai: ai(route: route, services: services)
        case .automation: automation(route: route, services: services)
        case .sync: sync(route: route, services: services)
        case .shortcuts: shortcuts(route: route, services: services)
        case .about: about(route: route, services: services)
        }
    }
}
