// The pages this file's sections show (`SettingsPages`).
import SwiftUI

extension SettingsPages {
    /// The page of Settings ▸ Extensions, or the detail screen `route` opened in it: one view for both, so that its install sheets and the requests it answers stay across the two (`PluginsSection`).
    static func extensions(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        services.session.map { AnyView(PluginsSection(session: $0, route: route)) } ?? AnyView(EmptyView())
    }
}
