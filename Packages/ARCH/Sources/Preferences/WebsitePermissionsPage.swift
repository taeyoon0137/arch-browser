// Settings ▸ Websites ▸ Website Permissions lists the websites with saved permission answers in one Persona, the active window's at first, with a picker for another while several Personas keep answers, a search for a website, and a filter by permission. Each website opens a screen of its saved answers, which the user can change or remove.
// While a website in any Persona may send notifications and macOS does not let Arch show them, a notice at the top says so and offers the way to turn them on.
import ARCHEngine
import Browsing
import Controls
import SwiftUI

/// The saved-permission list. The Persona picker names the Persona alone, since Settings has no space (Persona rule 7), and lists every Persona but the Agents Persona, which saves no answers. The search and the filter only change what the list shows.
struct WebsitePermissionsPage: View {
    @ObservedObject var store: SitePermissionStore
    /// Arch's notification permission from macOS, which websites allowed to send notifications need too. It is read again whenever Arch becomes active, as after a visit to System Settings.
    @ObservedObject var notifications: NotificationAuthorization
    let session: BrowserSession
    @EnvironmentObject private var model: SettingsModel

    /// The Personas that keep answers. The page follows only the session's Personas, not every change of the session.
    @State private var personas: [Persona] = []
    @State private var personaID = Persona.defaultID
    @State private var query = ""
    @State private var filter: EnginePermissionType?
    @FocusState private var isSearchFocused: Bool

    /// The anchor of the search's "Search Websites" row; a result that names a website points at `siteAnchor(origin:personaID:)` instead.
    static let searchAnchor = "websites.permissions.search"
    /// The anchor of the search's "Notifications" result: the notice while it shows, else the Permission filter, which lists the websites with a saved answer about notifications.
    static let notificationsAnchor = "websites.permissions.notifications"
    private static let siteAnchorPrefix = "websites.permissions.site|"

    /// The anchor of a website's row in a Persona's list, which the search's entry for the website points at.
    static func siteAnchor(origin: String, personaID: UUID) -> String {
        "\(siteAnchorPrefix)\(personaID.uuidString)|\(origin)"
    }

    var body: some View {
        let personaID = shownPersonaID
        let decisions = store.decisions(in: personaID)
        let origins = decisions.keys.sorted { Self.siteTitle(for: $0).localizedStandardCompare(Self.siteTitle(for: $1)) == .orderedAscending }
        let shown = origins.filter { matches($0, types: decisions[$0] ?? [:]) }
        // macOS's permission is the app's, so any Persona's allowed site needs it.
        let hasAllowedSite = store.answers.values.contains { $0.decisions.values.contains { $0[.notifications] == .allow } }
        let notice = WebsitesSection.notificationNotice(for: notifications.status, hasAllowedSite: hasAllowedSite)
        SettingsPage(title: localized("Website Permissions")) {
            if let notice {
                SettingsGroup {
                    noticeRow(notice)
                        .settingsAnchor(Self.notificationsAnchor)
                }
            }
            SettingsGroup(localized("Permissions in This Persona"), footer: filter == .notifications ? Self.webKitNotificationsNote : nil) {
                if personas.count > 1 {
                    LabeledContent(localized("Persona")) {
                        ArchPopUp(localized("Persona"), selection: $personaID, options: personas.map { ($0.id, $0.name) })
                            .frame(width: 220)
                    }
                    .settingsAnchor("websites.permissions.persona")
                }
                LabeledContent(localized("Search Websites")) {
                    ArchSearchField(localized("Search Websites"), text: $query, isFocused: $isSearchFocused)
                        .accessibilityLabel(localized("Search Websites"))
                        .frame(width: 220)
                }
                .settingsAnchor(Self.searchAnchor)
                LabeledContent(localized("Permission")) {
                    ArchPopUp(localized("Permission"), selection: $filter, options: Self.filterOptions)
                        .frame(width: 220)
                }
                .settingsAnchor("websites.permissions.filter")
                .settingsAnchors(notice == nil ? [Self.notificationsAnchor] : [])
            }
            SettingsGroup(localized("Saved Website Permissions"), anchor: "websites.permissions.list", footer: localized("Each Persona keeps its own answers. Screen recording always asks.")) {
                if origins.isEmpty {
                    emptyState(title: localized("No Saved Permissions"), message: localized("Websites appear here after Arch remembers a permission choice."))
                } else if shown.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        emptyState(title: localized("No Matching Websites"), message: nil)
                        Button(localized("Clear Search and Filter")) {
                            query = ""
                            filter = nil
                        }
                        .buttonStyle(.arch(.secondary, size: .small))
                    }
                } else {
                    ForEach(shown, id: \.self) { origin in
                        SettingsNavigationRow(title: Self.siteTitle(for: origin), route: .websitePermissionSite(origin: origin, personaID: personaID))
                            .settingsAnchor(Self.siteAnchor(origin: origin, personaID: personaID))
                    }
                }
            }
        }
        // The Agents Persona is named agent-only after it joins the Personas, so the list is read on the next turn.
        .onReceive(session.$personas) { _ in DispatchQueue.main.async { personas = session.personasWithRememberedAnswers } }
        .onAppear {
            personas = session.personasWithRememberedAnswers
            // Back from a website's screen keeps the Persona, the search, and the filter; coming from Websites starts at the active window's Persona.
            if let kept = Self.kept {
                self.personaID = kept.personaID
                query = kept.query
                filter = kept.filter
                Self.kept = nil
            } else {
                self.personaID = session.personaForWebsiteSettings
            }
            follow(model.revealed)
        }
        .onChange(of: model.revealed) { _, anchor in follow(anchor) }
        .onDisappear {
            if case .websitePermissionSite? = model.path.last { Self.kept = (self.personaID, query, filter) }
        }
    }

    /// What the list showed when a website's screen opened over it, which Back restores. Settings has one window, so one is enough; nothing of it is saved.
    @MainActor private static var kept: (personaID: Persona.ID, query: String, filter: EnginePermissionType?)?

    /// Drops what the list showed, when a website's screen closes some way other than Back: a sidebar section, a search result, or the window's close.
    @MainActor static func forgetKept() { kept = nil }

    /// A search result that names a website in a Persona shows that Persona's list with nothing hiding the website.
    private func follow(_ anchor: String?) {
        guard let anchor, anchor.hasPrefix(Self.siteAnchorPrefix) else { return }
        let parts = anchor.dropFirst(Self.siteAnchorPrefix.count).split(separator: "|", maxSplits: 1)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[0])) else { return }
        personaID = id
        query = ""
        filter = nil
    }

    /// The chosen Persona while it keeps answers, else the default one.
    private var shownPersonaID: Persona.ID {
        personas.contains { $0.id == personaID } ? personaID : Persona.defaultID
    }

    /// Whether the website passes the search, which reads its shown name and its whole origin with the scheme and port, and the permission filter.
    private func matches(_ origin: String, types: [EnginePermissionType: SitePermissionStore.Decision]) -> Bool {
        if let filter, types[filter] == nil { return false }
        let words = SettingsIndex.normalized(query).split(separator: " ")
        guard !words.isEmpty else { return true }
        let text = SettingsIndex.normalized("\(Self.siteTitle(for: origin)) \(origin)")
        return words.allSatisfy { text.contains($0) }
    }

    private func emptyState(title: String, message: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func noticeRow(_ notice: WebsitesSection.NotificationNotice) -> some View {
        switch notice {
        case .openSystemSettings:
            LabeledContent {
                Button(localized("Open System Settings")) { notifications.openSystemSettings() }
                    .buttonStyle(.arch(.secondary, size: .small))
            } label: {
                Text("Notifications for Arch Are Off", bundle: .module)
                Text("The websites you allow can\u{2019}t show notifications.", bundle: .module)
            }
        case .turnOn:
            LabeledContent {
                Button(localized("Turn On Notifications\u{2026}")) { notifications.request { _ in } }
                    .buttonStyle(.arch(.secondary, size: .small))
            } label: {
                Text("Notifications for Arch Aren\u{2019}t Turned On", bundle: .module)
                Text("The websites you allow can\u{2019}t show notifications.", bundle: .module)
            }
        }
    }

    /// The filter's choices: every permission, then each one.
    private static var filterOptions: [(value: EnginePermissionType?, label: String)] {
        [(nil, localized("All Permissions"))] + order.map { (Optional($0), permissionTitle(for: $0)) }
    }

    static var webKitNotificationsNote: String { localized("Websites can\u{2019}t show notifications in WebKit tabs.") }

    /// The permission types in the order the filter and a website's screen list them.
    static let order: [EnginePermissionType] = [.camera, .microphone, .screenCapture, .geolocation, .notifications, .clipboard, .midi, .popups]

    /// An `https` site shows only its host and port; another scheme stays in view, so http and https, or two ports, stay apart.
    static func siteTitle(for origin: String) -> String {
        origin.hasPrefix("https://") ? String(origin.dropFirst("https://".count)) : origin
    }

    static func permissionTitle(for type: EnginePermissionType) -> String {
        switch type {
        case .camera: return localized("Camera")
        case .microphone: return localized("Microphone")
        case .screenCapture: return localized("Screen Recording")
        case .geolocation: return localized("Location")
        case .notifications: return localized("Notifications")
        case .clipboard: return localized("Clipboard")
        case .midi: return localized("MIDI Devices")
        case .popups: return localized("Pop-ups")
        }
    }
}

/// One website's saved answers in one Persona: Allow or Block for each, and Ask Next Time, which removes the answer; pop-ups choose Block, Ask, or Allow, where Ask removes the answer, since a site without one asks (`PopupPolicy`). It lists only the types the website has answers for; an answer removed here shows No Saved Answer, or Ask for pop-ups, until the screen closes, and nothing is saved in its place.
struct WebsitePermissionSitePage: View {
    @ObservedObject var store: SitePermissionStore
    @ObservedObject var notifications: NotificationAuthorization
    let session: BrowserSession
    let origin: String
    let personaID: Persona.ID
    /// The types the screen opened with, so a removed answer keeps its row while the screen shows.
    @State private var types: [EnginePermissionType] = []
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        let personas = session.personasWithRememberedAnswers
        let persona = personas.count > 1 ? personas.first { $0.id == personaID } : nil
        let message = [origin, persona.map { localized("Persona: \($0.name)") }].compactMap { $0 }.joined(separator: "\n")
        SettingsPage(title: WebsitePermissionsPage.siteTitle(for: origin), message: message) {
            SettingsGroup(localized("Saved Permissions")) {
                ForEach(types, id: \.self) { type in
                    row(for: type)
                        .settingsAnchor("websites.permissions.site.\(type.rawValue)")
                }
            }
        }
        .onAppear {
            let saved = store.decisions(in: personaID)[origin] ?? [:]
            types = WebsitePermissionsPage.order.filter { saved[$0] != nil }
        }
        // Only Back returns to the list as it was.
        .onDisappear {
            if model.path.last != .websitePermissions { WebsitePermissionsPage.forgetKept() }
        }
    }

    @ViewBuilder
    private func row(for type: EnginePermissionType) -> some View {
        if type == .popups { popupsRow } else { answerRow(for: type) }
    }

    /// Pop-ups: Block, Ask, or Allow, as the site settings popover sets them.
    private var popupsRow: some View {
        let title = WebsitePermissionsPage.permissionTitle(for: .popups)
        return LabeledContent {
            ArchPopUp(title, selection: Binding(
                get: { PopupPolicy.Choice(store.decision(for: .popups, origin: origin, in: personaID)) },
                set: { store.set($0.decision, for: [.popups], origin: origin, in: personaID) }
            ), options: PopupPolicy.Choice.allCases.map { ($0, $0.title) })
            .frame(width: 120)
            .accessibilityLabel(title)
        } label: {
            Text(title)
            Text("Ask holds windows the site opens without your click or key until you open them. Block opens none.", bundle: .module)
        }
    }

    private func answerRow(for type: EnginePermissionType) -> some View {
        let title = WebsitePermissionsPage.permissionTitle(for: type)
        let decision = store.decision(for: type, origin: origin, in: personaID)
        return LabeledContent {
            if let decision {
                HStack(spacing: 8) {
                    Button(localized("Ask Next Time")) {
                        store.set(nil, for: [type], origin: origin, in: personaID)
                    }
                    .buttonStyle(.arch(.quiet, size: .small))
                    .accessibilityLabel(localized("Ask Next Time for \(title)"))
                    ArchPopUp(title, selection: Binding(
                        get: { decision },
                        set: { decision in
                            store.set(decision, for: [type], origin: origin, in: personaID)
                            // Allowing a website's notifications here asks macOS too, as Allow on the permission card does.
                            if type == .notifications, decision == .allow { notifications.request { _ in } }
                        }
                    ), options: [(.allow, localized("Allow")), (.deny, localized("Block"))])
                    .frame(width: 120)
                    .accessibilityLabel(title)
                }
            } else {
                Text("No Saved Answer", bundle: .module).foregroundStyle(.secondary)
            }
        } label: {
            Text(title)
            Text("Remove the saved answer so Arch asks when this website requests permission again.", bundle: .module)
            if type == .notifications {
                Text(WebsitePermissionsPage.webKitNotificationsNote)
            }
        }
    }
}
