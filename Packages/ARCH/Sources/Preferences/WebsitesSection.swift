// Settings ▸ Websites: two rows, Website Permissions, which lists each Persona's saved permission answers (`WebsitePermissionsPage`), and Google Accounts, which keeps the account each Persona last used for Google links.
// It also decides when Website Permissions says that macOS does not let Arch show the notifications of the websites allowed to send them.
import Browsing
import SwiftUI

/// The Websites page: a row for Website Permissions and a row for Google Accounts. It names no Persona, since each detail screen picks its own.
struct WebsitesSection: View {
    var body: some View {
        SettingsPage(title: localized("Websites")) {
            SettingsGroup {
                SettingsNavigationRow(title: localized("Website Permissions"), detail: localized("Manage the permission choices saved in each Persona."), route: .websitePermissions)
                    .settingsAnchor("websites.permissions")
                SettingsNavigationRow(title: localized("Google Accounts"), detail: localized("Keep the account each Persona last used for Google links."), route: .googleAccounts)
                    .settingsAnchor("websites.googleAccounts")
            }
        }
    }

    /// What Website Permissions offers for Arch's notification permission.
    enum NotificationNotice: Equatable {
        /// Notifications for Arch are off, which only System Settings changes.
        case openSystemSettings
        /// macOS has not asked yet, so Arch can ask.
        case turnOn
    }

    /// The notice shows only while a website may send notifications that macOS would not show. A build without its app bundle shows none, since nothing in it can turn notifications on.
    static func notificationNotice(for status: NotificationAuthorization.Status, hasAllowedSite: Bool) -> NotificationNotice? {
        guard hasAllowedSite else { return nil }
        switch status {
        case .denied: return .openSystemSettings
        case .notDetermined: return .turnOn
        case .allowed, .unavailable: return nil
        }
    }
}

/// Settings ▸ Websites ▸ Google Accounts: every Persona but the Agents Persona, whatever Persona Website Permissions shows.
struct GoogleAccountsPage: View {
    let session: BrowserSession

    var body: some View {
        SettingsPage(title: localized("Google Accounts")) {
            GoogleAccountsSettingsSection(session: session) { view, id in AnyView(view.settingsAnchor(id)) }
        }
    }
}
