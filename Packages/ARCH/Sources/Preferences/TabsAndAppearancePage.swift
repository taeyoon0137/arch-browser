// Settings ▸ Tabs & Appearance: the app's appearance and Space tint, how links open (with the sites that take a regular window and the way into Where Sites Open), how long tabs stay open and loaded, the pinned tab grid's rows, automatic picture in picture, and the engine for new tabs. Rows that need the session are left out without one.
import AppKit
import ARCHEngine
import Browsing
import Controls
import SwiftUI

struct TabsAndAppearancePage: View {
    let session: BrowserSession?
    @AppStorage(AppearanceSetting.defaultsKey) private var appearance = AppearanceSetting.system
    @AppStorage(TintStrength.defaultsKey) private var tintStrength = TintStrength.subtle
    @AppStorage(BrowserSession.opensLinksInSmallWindowKey) private var opensLinksInSmallWindow = BrowserSession.opensLinksInSmallWindowByDefault
    @AppStorage(BrowserSession.archiveAfterHoursKey) private var archiveAfterHours = BrowserSession.archiveAfterHoursByDefault
    @AppStorage(TabUnloading.unloadAfterHoursKey) private var unloadAfterHours = TabUnloading.unloadAfterHoursByDefault
    @AppStorage(FavoriteTileLayout.columnsKey) private var favoriteColumns = FavoriteTileLayout.defaultColumns
    @AppStorage(AutomaticPictureInPictureSetting.defaultsKey) private var automaticPictureInPicture = AutomaticPictureInPictureSetting.enabledByDefault
    /// The registry keeps the default engine here. The site settings popover can change it while the window is open, and the picker then shows the change (`defaultEngine`).
    @AppStorage(EngineRegistry.defaultEngineKey) private var storedDefaultEngine: String?
    /// The number of sites that take a regular window, read again when defaults change.
    @State private var regularWindowSiteCount = RegularWindowSitesEditor.count
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        SettingsPage(title: localized("Tabs & Appearance")) {
            SettingsGroup(localized("Appearance")) {
                Picker(localized("Appearance"), selection: $appearance) {
                    ForEach(AppearanceSetting.allCases, id: \.self) { choice in
                        Text(choice.title)
                    }
                }
                .onChange(of: appearance) { NSApp.appearance = $1.appearance }
                .settingsAnchor("tabs.appearance")
                Picker(localized("Space Tint"), selection: $tintStrength) {
                    ForEach(TintStrength.allCases, id: \.self) { strength in
                        Text(strength.title)
                    }
                }
                .settingsAnchor("tabs.spaceTint")
            }
            SettingsGroup(localized("Opening Links")) {
                Toggle(isOn: $opensLinksInSmallWindow) {
                    Text(localized("Open Links from Other Apps in a Small Window"))
                    Text(localized("When Arch is in the background."))
                }
                .settingsAnchor("tabs.smallWindow")
                AutomaticPeekToggle()
                    .settingsAnchor("tabs.peek")
                // The list stays editable while the small-window switch is off, and adding a site does not turn it on.
                DisclosureGroup(isExpanded: Binding(get: { model.isExpanded(Self.regularWindowSitesID) }, set: { model.setExpanded(Self.regularWindowSitesID, $0) })) {
                    RegularWindowSitesEditor { host, row in AnyView(row.settingsAnchor(Self.regularWindowSiteID(host))) }
                } label: {
                    LabeledContent(localized("Sites That Open in a Regular Window")) {
                        Text(verbatim: String(regularWindowSiteCount))
                    }
                }
                .settingsAnchor(Self.regularWindowSitesID)
                .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                    regularWindowSiteCount = RegularWindowSitesEditor.count
                }
                if session != nil {
                    SettingsNavigationRow(title: localized("Where Sites Open"), detail: localized("Choose a Space and window for matching sites. Applies across Personas."), route: .whereSitesOpen)
                        .settingsAnchor("tabs.whereSitesOpen")
                }
            }
            SettingsGroup(localized("Keeping Tabs")) {
                delayPicker(localized("Automatically Close Inactive Open Tabs"),
                            detail: localized("Move inactive open tabs to the closed list. Pinned tabs, favorite tabs, and agent tabs keep their places."),
                            hours: $archiveAfterHours)
                    .settingsAnchor("tabs.archive")
                SettingsDisclosure(id: "tabs.whenTabsStayOpen", title: localized("When Tabs Stay Open")) {
                    explanation(localized("Visible pages, including split-view panes, count as active. Typing, detected media playback, picture in picture, and camera or microphone use also keep an open tab active. Arch checks inactivity periodically."))
                }
                // Never also keeps every page when the Mac runs low on memory (`TabUnloading.tabsToUnload`).
                delayPicker(localized("Free Memory from Pinned and Favorite Tabs"),
                            detail: unloadAfterHours <= 0
                                ? localized("Tabs keep their pages until you close them, including when the Mac runs low on memory.")
                                : localized("Tabs keep their place and reload when shown again. When memory is low, Arch may also unload other hidden tabs."),
                            hours: $unloadAfterHours)
                    .settingsAnchor("tabs.unload")
                SettingsDisclosure(id: "tabs.tabsKeptLoaded", title: localized("Tabs Arch Keeps Loaded")) {
                    explanation(localized("Arch keeps visible pages, pages with detected playback or picture in picture, camera or microphone use, typed input, allowed notifications, unanswered prompts, page-dependent downloads, agent-owned tabs, small-window tabs, open developer tools, and pages with a visible child window or pending or open Peek popup loaded. A page that refuses to leave also stays loaded."))
                    // With Never, nothing unloads, low memory included (`TabUnloading.tabsToUnload`).
                    if unloadAfterHours > 0 {
                        explanation(localized("When macOS warns that memory is low, Arch unloads hidden tabs that have not been shown for at least 30 minutes. When memory is critically low, it may unload them without that wait."))
                    }
                }
            }
            if let session {
                PinnedTabLayoutGroup(session: session, favoriteColumns: $favoriteColumns)
            } else {
                SettingsGroup(localized("Pinned Tab Layout")) { defaultColumnsPicker }
            }
            SettingsGroup(localized("Video")) {
                Toggle(isOn: $automaticPictureInPicture) {
                    Text(AutomaticPictureInPictureSetting.title)
                    Text(localized("Keep an eligible playing video visible when you leave its page or window. It returns to the page when you return."))
                }
                .settingsAnchor("tabs.pictureInPicture")
            }
            SettingsGroup(localized("Page Engine")) {
                Picker(selection: defaultEngine) {
                    ForEach(EngineRegistry.shared.registeredKinds, id: \.self) { kind in
                        Text(kind.displayName)
                    }
                } label: {
                    Text(localized("Engine for New Tabs"))
                    Text(localized("Applies to the next new tab."))
                }
                .settingsAnchor("tabs.engine")
            }
        }
    }

    static let regularWindowSitesID = "tabs.regularWindowSites"

    /// The anchor of one site's row under Sites That Open in a Regular Window.
    static func regularWindowSiteID(_ host: String) -> String { "\(regularWindowSitesID).\(host)" }

    private var defaultColumnsPicker: some View {
        PinnedTabLayoutGroup.defaultColumnsPicker($favoriteColumns)
    }

    /// The engine new tabs use, as the registry reads it from the stored value, falling back to another engine when the stored one did not register. Reading the stored value here makes the page redraw when it changes.
    private var defaultEngine: Binding<EngineKind> {
        _ = storedDefaultEngine
        return Binding { EngineRegistry.shared.defaultKind } set: { EngineRegistry.shared.defaultKind = $0 }
    }

    /// A delay in hours. A saved delay outside the choices, such as 5, stays listed and selected; 0 or less shows Never and closes or unloads nothing.
    private func delayPicker(_ title: String, detail: String, hours: Binding<Int>) -> some View {
        Picker(selection: Binding(get: { max(hours.wrappedValue, 0) }, set: { hours.wrappedValue = $0 })) {
            ForEach(Set([0, 1, 12, 24, 168, max(hours.wrappedValue, 0)]).sorted(), id: \.self) { value in
                Text(Self.title(for: value)).tag(value)
            }
        } label: {
            Text(title)
            Text(detail)
        }
    }

    private func explanation(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Never", "After 1 Hour", "After 12 Hours", "After 1 Day", "After 1 Week", or "After 5 Hours".
    static func title(for hours: Int) -> String {
        switch hours {
        case 0: return localized("Never")
        case 1: return localized("After 1 Hour")
        case 24: return localized("After 1 Day")
        case 168: return localized("After 1 Week")
        default: return localized("After \(hours) Hours")
        }
    }
}

/// Pinned Tab Layout: the tabs per row Arch uses for a row it adds, then, folded, one Persona's rows with a preview, each row's count and Remove, and Add Row. Changing the default rewrites no Persona's rows.
private struct PinnedTabLayoutGroup: View {
    /// Whether the group has picked its Persona, which happens once per showing of the page.
    @State private var hasChosenPersona = false
    @ObservedObject var session: BrowserSession
    @Binding var favoriteColumns: Int
    @State private var personaID = Persona.defaultID
    @EnvironmentObject private var model: SettingsModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.archControlColors) private var controlColors

    private static let rowsID = "tabs.rowsInPersona"

    private var shownPersonaID: Persona.ID {
        session.personas.contains { $0.id == personaID } ? personaID : Persona.defaultID
    }
    private var favoriteRows: [Int] { session.favoriteRows(in: shownPersonaID) }

    var body: some View {
        SettingsGroup(localized("Pinned Tab Layout")) {
            Self.defaultColumnsPicker($favoriteColumns)
            DisclosureGroup(isExpanded: Binding(get: { model.isExpanded(Self.rowsID) }, set: { model.setExpanded(Self.rowsID, $0) })) {
                rows
            } label: {
                LabeledContent(localized("Rows in a Persona")) {
                    Text(localized("\(session.personas.first { $0.id == shownPersonaID }?.name ?? "") \u{00B7} \(favoriteRows.count == 1 ? localized("1 row") : localized("\(favoriteRows.count) rows"))"))
                }
            }
            .settingsAnchor(Self.rowsID)
        }
        // A row of a grouped form appears again after it scrolls back into view, so only the first appearance picks the active window's Persona.
        .onAppear {
            guard !hasChosenPersona else { return }
            hasChosenPersona = true
            personaID = session.activeWindow?.personaID ?? Persona.defaultID
        }
        .onChange(of: session.personas.map(\.id)) {
            if !session.personas.contains(where: { $0.id == personaID }) { personaID = Persona.defaultID }
        }
    }

    static func defaultColumnsPicker(_ columns: Binding<Int>) -> some View {
        Picker(selection: Binding(get: { FavoriteTileLayout.columnCount(columns.wrappedValue) }, set: { columns.wrappedValue = $0 })) {
            ForEach(FavoriteTileLayout.choices, id: \.self) { count in
                Text(String(count)).tag(count)
            }
        } label: {
            Text(localized("Default Tabs per Row"))
            Text(localized("Used when Arch adds a row."))
        }
        .pickerStyle(.segmented)
        .settingsAnchor("tabs.tabsPerRow")
    }

    /// The shown Persona's rows, each with its own count and Remove, and Add Row.
    @ViewBuilder private var rows: some View {
        if session.personas.count > 1 {
            Picker(localized("Persona"), selection: $personaID) {
                ForEach(session.personas) { Text($0.name).tag($0.id) }
            }
            .settingsAnchor("tabs.rowsPersona")
        }
        Text(localized("This layout is shared by every Space in this Persona."))
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if !favoriteRows.isEmpty {
            preview
        }
        ForEach(favoriteRows.indices, id: \.self) { index in
            HStack {
                countPicker(localized("Row \(index + 1)"), selection: Binding(
                    get: { favoriteRows.indices.contains(index) ? favoriteRows[index] : favoriteColumns },
                    set: { count in
                        var rows = favoriteRows
                        guard rows.indices.contains(index) else { return }
                        rows[index] = count
                        session.setFavoriteRows(FavoriteTileLayout.counts(for: session.favorites(in: shownPersonaID).count,
                                                                         rowSizes: rows, defaultColumns: favoriteColumns), in: shownPersonaID)
                    }))
                Button {
                    session.setFavoriteRows(rows(removing: index), in: shownPersonaID)
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.arch(.icon(), size: .small))
                .disabled(rows(removing: index) == favoriteRows)
                .help(localized("Remove Row \(index + 1)"))
                .accessibilityLabel(localized("Remove Row \(index + 1)"))
            }
        }
        LabeledContent {
            Button(localized("Add Row")) {
                var rows = favoriteRows
                guard let last = rows.lastIndex(where: { $0 > 1 }) else { return }
                rows[last] -= 1
                session.setFavoriteRows(rows + [1], in: shownPersonaID)
            }
            .disabled(!favoriteRows.contains { $0 > 1 })
        } label: {
            Text(localized("Removing a row moves its tabs into the remaining rows."))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .settingsAnchor("tabs.addRow")
    }

    /// Each row's tabs as plain rounded tiles in a pinned tab's own fill (`FavoriteTileView`), in the sidebar's equal widths; nothing here moves.
    private var preview: some View {
        VStack(spacing: 4) {
            ForEach(Array(favoriteRows.enumerated()), id: \.offset) { row in
                HStack(spacing: 4) {
                    ForEach(0..<max(row.element, 1), id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 5)
                            .fill(controlColors.fieldFill(in: colorScheme))
                            .frame(height: 18)
                    }
                }
            }
        }
        .frame(maxWidth: 200)
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }

    private func rows(removing index: Int) -> [Int] {
        var rows = favoriteRows
        guard rows.indices.contains(index) else { return rows }
        rows.remove(at: index)
        return FavoriteTileLayout.normalizedRows(for: session.favorites(in: shownPersonaID).count,
                                                 rowSizes: rows, defaultColumns: favoriteColumns)
    }

    private func countPicker(_ title: String, selection: Binding<Int>) -> some View {
        Picker(title, selection: selection) {
            ForEach(FavoriteTileLayout.choices, id: \.self) { count in
                Text(String(count)).tag(count)
            }
        }
        .pickerStyle(.segmented)
    }
}

