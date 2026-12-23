// The pages of General, Search, Tabs & Appearance, Sync, Keyboard Shortcuts, and About Arch, with their detail screens (`SettingsPages`).
import Browsing
import SwiftUI

extension SettingsPages {
    /// Settings ▸ General, or its Copy Page Address screen.
    static func general(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        if route == .copyPageAddress, let session = services.session {
            return AnyView(CopyPageAddressPage(session: session))
        }
        return AnyView(GeneralPage(updates: services.updates, imports: services.imports, offersSharing: services.session != nil))
    }

    /// Settings ▸ Search; Site Search Shortcuts need the session.
    static func search(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        AnyView(SearchPage(store: services.session?.siteSearch))
    }

    /// Settings ▸ Tabs & Appearance, or its Where Sites Open screen, which needs the session.
    static func tabsAndAppearance(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        if route == .whereSitesOpen, let session = services.session {
            return AnyView(WhereSitesOpenPage(session: session))
        }
        return AnyView(TabsAndAppearancePage(session: services.session))
    }

    /// Settings ▸ Sync, which the sidebar lists only with a sync controller.
    static func sync(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        services.sync.map { AnyView(SyncSection(controller: $0)) } ?? AnyView(EmptyView())
    }

    /// Settings ▸ Keyboard Shortcuts.
    static func shortcuts(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        AnyView(ShortcutsSection())
    }

    /// Settings ▸ About Arch.
    static func about(route: SettingsRoute?, services: SettingsServices) -> AnyView {
        switch route {
        case .licenses?: AnyView(LicensesPage())
        case .license(let id)?: AnyView(LicenseDetailPage(id: id))
        default: AnyView(AboutSection(updates: services.updates, showOnboarding: services.showOnboarding))
        }
    }
}

/// Settings ▸ Tabs & Appearance ▸ Where Sites Open.
private struct WhereSitesOpenPage: View {
    let session: BrowserSession
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        SettingsPage(title: localized("Where Sites Open"), message: localized("New links and typed addresses for these sites open in the Space you choose. Pages already open stay where they are.")) {
            // The table can build a cell outside the page's environment, so each cell takes the model its anchor reads.
            SiteRulesSection(session: session,
                             site: { rule, cell in AnyView(cell.settingsAnchor("whereSitesOpen.rule.\(rule.id)").environmentObject(model)) },
                             actions: { AnyView($0.settingsAnchor("whereSitesOpen.rules")) })
        }
    }
}
