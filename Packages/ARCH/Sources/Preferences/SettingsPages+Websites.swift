// The pages this file's sections show (`SettingsPages`).
import SwiftUI

extension SettingsPages {
    /// The page of Settings ▸ Websites, or the detail screen `route` opened in it: Website Permissions, a website's saved answers, or Google Accounts.
    static func websites(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        guard let session = services.session else { return AnyView(EmptyView()) }
        switch route {
        case .websitePermissions?:
            return AnyView(WebsitePermissionsPage(store: session.sitePermissions, notifications: session.notificationAuthorization, session: session))
        case .websitePermissionSite(let origin, let personaID)?:
            return AnyView(WebsitePermissionSitePage(store: session.sitePermissions, notifications: session.notificationAuthorization, session: session, origin: origin, personaID: personaID)
                .id(route))
        case .googleAccounts?:
            return AnyView(GoogleAccountsPage(session: session))
        default:
            return AnyView(WebsitesSection())
        }
    }
}
