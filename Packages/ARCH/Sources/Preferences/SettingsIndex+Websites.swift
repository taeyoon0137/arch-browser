// The search entries of Settings ▸ Websites (`SettingsIndex`), in the page's row order, then every website with saved answers in each Persona. The entries name a website by its origin only; no answer or page content goes into the index.
import Browsing
import Foundation

extension SettingsIndex {
    static var websites: [SettingsSearchItem] {
        let websites = localized("Websites")
        let permissions = localized("Website Permissions")
        let inPersona = [websites, permissions, localized("Permissions in This Persona")]
        let saved = [websites, permissions, localized("Saved Website Permissions")]
        let google = [websites, localized("Google Accounts")]
        let permissionWords = WebsitePermissionsPage.order.map(WebsitePermissionsPage.permissionTitle(for:))
        return [
            SettingsSearchItem(id: "websites", title: websites, path: [websites], section: .websites,
                               keywords: ["sites", "site settings", "웹사이트", "사이트"]),
            SettingsSearchItem(id: "websites.permissions", title: permissions, path: [websites], section: .websites,
                               keywords: ["permissions", "site permissions", "remembered permissions", "camera", "microphone", "mic", "location", "notifications", "pop-ups", "popups", "권한", "사이트 권한", "카메라", "마이크", "위치", "알림", "팝업"],
                               detail: localized("Manage the permission choices saved in each Persona.")),
            SettingsSearchItem(id: "websites.googleAccounts", title: localized("Google Accounts"), path: [websites], section: .websites,
                               keywords: ["Google", "account", "구글", "계정"],
                               detail: localized("Keep the account each Persona last used for Google links.")),
            SettingsSearchItem(id: "websites.permissions.notifications", title: localized("Notifications for Arch Are Off"), path: [websites, permissions], section: .websites, route: .websitePermissions,
                               keywords: [localized("Notifications for Arch Aren\u{2019}t Turned On"), localized("Turn On Notifications\u{2026}"), localized("Open System Settings"), "notifications", "macOS", "알림"],
                               detail: localized("The websites you allow can\u{2019}t show notifications.")),
            SettingsSearchItem(id: "websites.permissions.persona", title: localized("Persona"), path: inPersona, section: .websites, route: .websitePermissions,
                               keywords: ["Persona", "profile", "프로필"]),
            SettingsSearchItem(id: WebsitePermissionsPage.searchAnchor, title: localized("Search Websites"), path: inPersona, section: .websites, route: .websitePermissions,
                               keywords: ["find", "site", "origin", "host", "port", "검색", "사이트"]),
            SettingsSearchItem(id: "websites.permissions.filter", title: localized("Permission"), path: inPersona, section: .websites, route: .websitePermissions,
                               keywords: [localized("All Permissions"), "filter", "camera", "microphone", "mic", "screen recording", "location", "notifications", "clipboard", "MIDI", "pop-ups", "WebKit", "필터", "카메라", "마이크", "화면 녹화", "위치", "알림", "클립보드", "팝업"] + permissionWords,
                               detail: WebsitePermissionsPage.webKitNotificationsNote),
            SettingsSearchItem(id: "websites.permissions.list", title: localized("Saved Website Permissions"), path: [websites, permissions], section: .websites, route: .websitePermissions,
                               keywords: [localized("No Saved Permissions"), localized("No Matching Websites"), localized("Clear Search and Filter"), localized("Allow"), localized("Block"), localized("Ask Next Time"), localized("Ask"), localized("No Saved Answer"),
                                          "No remembered permissions", "Don\u{2019}t Allow", "Don't Allow", "Remove", "forget", "허용", "차단", "물어보기", "다시 묻기", "삭제"],
                               detail: localized("Remove the saved answer so Arch asks when this website requests permission again.")),
            SettingsSearchItem(id: "websites.google.keep", title: localized("Keep the Google Account Each Persona Last Used"), path: google, section: .websites, route: .googleAccounts,
                               keywords: ["Keep the Google account you were using", "Google", "account", "구글", "계정"],
                               detail: localized("Google links open in the account each Persona last used.")),
            SettingsSearchItem(id: "websites.google.accounts", title: localized("Refresh"), path: google, section: .websites, route: .googleAccounts,
                               keywords: [localized("Accounts"), localized("Not Read Yet"), localized("Reading Accounts\u{2026}"), localized("No Google Accounts Signed In"), localized("Current"), localized("Signed Out"), localized("Sign In Again"),
                                          "Google", "account list", "구글", "계정", "새로 고침"],
                               detail: localized("Arch couldn\u{2019}t read the account list, so only the numbers your pages used show.")),
        ] + savedWebsites
    }

    /// Every website with saved answers, in each Persona but the Agents Persona, which opens that Persona's list with nothing filtering the website out. The session is the app's, so it is read on the main thread only; elsewhere the index holds no websites.
    private static var savedWebsites: [SettingsSearchItem] {
        guard Thread.isMainThread else { return [] }
        return MainActor.assumeIsolated {
            guard let session = PreferencesWindowController.session else { return [] }
            let personas = session.personasWithRememberedAnswers
            let path = [localized("Websites"), localized("Website Permissions"), localized("Saved Website Permissions")]
            return personas.flatMap { persona in
                let decisions = session.sitePermissions.decisions(in: persona.id)
                return decisions.keys.sorted().map { origin in
                    SettingsSearchItem(id: WebsitePermissionsPage.siteAnchor(origin: origin, personaID: persona.id),
                                       title: WebsitePermissionsPage.siteTitle(for: origin), path: path, section: .websites, route: .websitePermissions,
                                       keywords: [origin] + WebsitePermissionsPage.order.filter { decisions[origin]?[$0] != nil }.map(WebsitePermissionsPage.permissionTitle(for:)),
                                       detail: personas.count > 1 ? localized("Persona: \(persona.name)") : nil)
                }
            }
        }
    }
}
