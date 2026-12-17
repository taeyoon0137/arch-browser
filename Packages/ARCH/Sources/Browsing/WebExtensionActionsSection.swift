// The site settings popover's Extensions section shows the web extensions of the tab's Persona.
// On a Web Store page, its first row installs the extension or names its installed copy. Then the enabled extensions with actions show as square tiles of their tab icons and badges, wrapping to more rows.
// An extension without an action can appear once with its paired version while the engine keeps it from the tab's site.
// A click closes the popover and runs the action, opening a popup or telling the extension. Below the strip, an extension held back from the site offers Allow on This Site.
// If this engine runs extensions but none of a plugin's versions, a note below the strip says where it runs and can offer Install Package for <Engine>… and Dismiss.
// Those two commands sit beside each other or stack when they do not fit.
import ARCHEngine
import Controls
import Extensions
import Plugins
import SwiftUI

/// The site settings popover's web extensions section for `tab`.
struct WebExtensionActionsSection: View {
    let session: BrowserSession
    @ObservedObject var webExtensions: WebExtensionRuntime
    @ObservedObject var tab: Tab
    /// Closes the popover, so that the popup takes its place.
    let close: () -> Void
    /// The window of the popover, whose current space a favorite's tab shows in.
    @EnvironmentObject private var windowModel: BrowserWindowModel

    var body: some View {
        let items = webExtensions.actions(for: tab.webContents)
        let storeRow = WebStorePageRow(pageURL: tab.url, installedName: installedName)
        Group {
            let engines = Set(webExtensions.engines.keys)
            let engineRunsExtensions = engines.contains(tab.engineKind)
            let note = items.isEmpty
                ? storeRow.map { row in
                    guard case .installed = row else { return row.note }
                    let space = session.spaces.first { $0.id == tabSpace }
                    let place = session.displayedPlace(ofPersona: tab.personaID, space: space) ?? space?.name ?? localized("this Persona")
                    return localized("Manage it for \(place) in Settings ▸ Extensions.")
                }
                : engineRunsExtensions
                ? localized("Opens an extension\u{2019}s popup, or lets the extension act on this page.")
                : localized("Extensions run on \(Self.names(engines)) tabs. Switch this tab to \(Self.names(engines, joinedBy: localized("or"))) to use them.")
            VStack(alignment: .leading, spacing: SiteSettingsMetrics.sectionSpacing) {
                VStack(alignment: .leading, spacing: SiteSettingsMetrics.tileSpacing) {
                    if let storeRow { row(for: storeRow) }
                    if !items.isEmpty {
                        // The actions as tiles that share their rows as pinned tabs do, with the add tile last.
                        ExtensionTileGrid(count: items.count, add: openStore) {
                            ForEach(items) { item in
                                ExtensionActionIcon(title: Self.title(of: item), name: item.name, icon: item.action?.icon,
                                                    badge: item.action.flatMap { $0.badgeText.isEmpty ? nil : $0.badgeText }) { run(item) }
                                    .disabled(item.action?.isEnabled != true)
                            }
                        }
                    } else {
                        ExtensionTileGrid(count: 0, add: openStore) { EmptyView() }
                    }
                    ForEach(items.filter { $0.wantsSiteAccess || runsNote(for: $0, engineRunsExtensions: engineRunsExtensions) != nil }) { item in
                        notes(for: item, runsNote: runsNote(for: item, engineRunsExtensions: engineRunsExtensions))
                    }
                    // Where the tab's engine runs no extension, the buttons are dimmed and only switching the engine uses them, so that stays in view.
                    if !items.isEmpty, !engineRunsExtensions, let note {
                        Text(note)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, SiteSettingsMetrics.labelInset)
                    }
                }
                .help(note ?? "")
            }
        }
    }

    /// The action's label, or the extension's name without one.
    private static func title(of item: WebExtensionActionItem) -> String {
        item.action.flatMap { $0.label.isEmpty ? nil : $0.label } ?? item.name
    }

    /// Closes the popover and opens the Web Store's front page in a new tab of the window.
    private func openStore() {
        close()
        windowModel.openTab(url: WebStore.homeURL)
    }

    private func run(_ item: WebExtensionActionItem) {
        close()
        webExtensions.performAction(of: item.id, for: tab.webContents)
    }

    /// Where the plugin runs, when this engine runs extensions but none of its versions.
    private func runsNote(for item: WebExtensionActionItem, engineRunsExtensions: Bool) -> String? {
        engineRunsExtensions && !item.engines.contains(tab.engineKind) ? PluginPackage.runsNote(on: item.engines) : nil
    }

    /// The space a review that starts from the tab names with its Persona: the tab's, or for a favorite's tab the window's current space (Persona rule 7).
    private var tabSpace: Space.ID? {
        BrowserWindowModel.sheetSpace(ofTabIn: tab.spaceID, personaID: tab.personaID, spaces: session.spaces, currentSpace: windowModel.currentSpace)?.id
    }

    /// The name of the tab's Persona's plugin of the extension, a pair's name for a version of one.
    private func installedName(of id: String) -> String? {
        let plugins = session.plugins(in: tab.personaID)
        guard let installed = WebStoreInstaller.installedPlugin(of: id, among: plugins.plugins) else { return nil }
        return plugins.leadVersion(of: installed.id)?.manifest.name ?? installed.manifest.name
    }

    /// Install This Extension… closes the popover and opens the store sheet in Settings ▸ Extensions for the tab's Persona and space; an installed extension's row only names it, with Installed below.
    @ViewBuilder private func row(for storeRow: WebStorePageRow) -> some View {
        switch storeRow {
        case let .install(id):
            SiteSettingsActionRow(symbol: "arrow.down.circle", title: storeRow.title, action: {
                close()
                session.installFromWebStore?(tab.personaID, tabSpace, id)
            })
            .disabled(session.installFromWebStore == nil)
        case .installed:
            SiteSettingsActionRow(symbol: "checkmark.circle", title: storeRow.title, value: localized("Installed"))
        }
    }

    /// Below the strip, for an extension that needs it: its name, then Allow on This Site, and the note on the engines the plugin runs on, starting where the popover's labels do.
    private func notes(for item: WebExtensionActionItem, runsNote: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(item.name)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 6) {
                if item.wantsSiteAccess {
                    Button(localized("Allow on This Site")) {
                        close()
                        webExtensions.grantSiteAccess(of: item.id, for: tab.webContents)
                    }
                    .buttonStyle(.arch(.secondary, size: .small))
                }
                if let runsNote {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(runsNote)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if item.asksForVersion {
                            let engine = tab.engineKind
                            Text("Its developer may offer a separate package for \(engine.displayName).", bundle: .module)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            let install = Button(localized("Install Package for \(engine.displayName)\u{2026}")) {
                                close()
                                session.installEngineVersion?(tab.personaID, tabSpace, item.id, engine)
                            }
                            let dismiss = Button(localized("Dismiss")) { session.plugins(in: tab.personaID).dismissVersionNote(of: item.id, for: engine) }
                            // Side by side the two take about all of the row, so a scroll bar that stays visible would cut them short.
                            ViewThatFits(in: .horizontal) {
                                HStack { install; dismiss }
                                VStack(alignment: .leading, spacing: 6) { install; dismiss }
                            }
                            .buttonStyle(.arch(.secondary, size: .small))
                        }
                    }
                }
            }
            .padding(.bottom, 4)
        }
        .padding(.leading, SiteSettingsMetrics.labelInset)
    }

    /// The engines' names in the order of `EngineKind`, such as "WebKit" or "WebKit and Chromium".
    private static func names(_ engines: Set<EngineKind>, joinedBy conjunction: String = localized("and")) -> String {
        EngineKind.allCases.filter(engines.contains).map(\.displayName).joined(separator: " \(conjunction) ")
    }
}

/// Reads which extension a store page's address or typed text names (`docs/web-store.md`, Install flow): `WebStore`'s readers, or in tests readers with hosts that stand in for the store's.
struct WebStoreReader {
    var page: (URL) -> String? = WebStore.extensionID(in:)
    var text: (String) -> String? = WebStore.extensionID(from:)

    static let store = WebStoreReader()
}

/// The Web Store row at the top of the popover's Extensions group on a store page (`docs/web-store.md`, Entry points), which names no Persona.
enum WebStorePageRow: Equatable {
    /// Install This Extension…, for the extension's identifier.
    case install(String)
    /// The name of the Persona's plugin of the page's extension, which the row shows with Installed.
    case installed(String)

    /// The row for a tab at `pageURL`, or nil when it is not a store page. `installedName` names the tab's Persona's plugin of an extension identifier, or gives nil while it has none.
    init?(pageURL: URL?, installedName: (String) -> String?, reader: WebStoreReader = .store) {
        guard let pageURL, let id = reader.page(pageURL) else { return nil }
        self = installedName(id).map(Self.installed) ?? .install(id)
    }

    var title: String {
        switch self {
        case .install: return localized("Install This Extension\u{2026}")
        case let .installed(name): return name
        }
    }

    /// The group's footnote while the row is its only one.
    var note: String {
        switch self {
        case .install: return localized("Opens the extension\u{2019}s review in Settings before it installs.")
        case .installed: return localized("Manage it for this Persona in Settings \u{25B8} Extensions.")
        }
    }
}
