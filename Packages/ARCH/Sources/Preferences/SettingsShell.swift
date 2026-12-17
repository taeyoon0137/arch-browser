// The Settings window's frame, laid out as a browser window is: a sidebar of sections on the space's glass with Search Settings at its top and About Arch at its foot, and the chosen section's page on a rounded card beside it, which opens detail screens with Back to <section> above their title.
// A search result selects its section, opens its detail screen, unfolds the named groups around its row, scrolls to the row, and outlines it for a moment. Nothing here reads or writes a setting.
import Agent
import AI
import AppKit
import Browsing
import Controls
import Hooks
import Import
import SwiftUI
import Sync

/// The sidebar's sections, in order, with About Arch below them.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, search, tabsAndAppearance, websites, extensions, ai, automation, sync, shortcuts, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: localized("General")
        case .search: localized("Search")
        case .tabsAndAppearance: localized("Tabs & Appearance")
        case .websites: localized("Websites")
        case .extensions: localized("Extensions")
        case .ai: localized("AI")
        case .automation: localized("Automation")
        case .sync: localized("Sync")
        case .shortcuts: localized("Keyboard Shortcuts")
        case .about: localized("About Arch")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .search: "magnifyingglass"
        case .tabsAndAppearance: "sidebar.left"
        case .websites: "globe"
        case .extensions: "puzzlepiece.extension"
        case .ai: "sparkles"
        case .automation: "bolt"
        case .sync: "icloud"
        case .shortcuts: "keyboard"
        case .about: "info.circle"
        }
    }
}

/// A detail screen that replaces its section's page until Back.
enum SettingsRoute: Hashable {
    case whereSitesOpen
    case copyPageAddress
    case websitePermissions
    /// A website's saved permission answers in a Persona, opened from Website Permissions.
    case websitePermissionSite(origin: String, personaID: UUID)
    case googleAccounts
    /// An installed extension or plugin, by its identifier, in the shown Persona.
    case extensionDetail(String)
    case aiConnections
    /// An AI feature's switch and models, by its feature identifier.
    case aiFeature(String)
    case aiExcludedSites
    case modelTiers
    case connectionDiagnostics
    case agentTasks
    case otherPrograms
    /// One program's access, by its grant identifier, opened from Other Programs.
    case programAccess(UUID)
    case commandLineTools
    case agentSkills
    case agentActivity
    /// Licenses and Agreements, opened from About Arch.
    case licenses
    /// One project's or trademark's notices, by its identifier in `Licenses.json`, opened from Licenses and Agreements.
    case license(String)

    var title: String {
        switch self {
        case .whereSitesOpen: localized("Where Sites Open")
        case .copyPageAddress: localized("Copy Page Address")
        case .websitePermissions: localized("Website Permissions")
        case .websitePermissionSite(let origin, _): WebsitePermissionsPage.siteTitle(for: origin)
        case .googleAccounts: localized("Google Accounts")
        case .extensionDetail: localized("Extension")
        case .aiConnections: localized("Connections")
        case .aiFeature: localized("AI Feature")
        case .aiExcludedSites: localized("Sites Excluded from AI Features")
        case .modelTiers: localized("Model Tiers")
        case .connectionDiagnostics: localized("Connection Diagnostics")
        case .agentTasks: localized("Agent Tasks")
        case .otherPrograms: localized("Other Programs")
        case .programAccess: localized("Program Access")
        case .commandLineTools: localized("Command-Line Tools")
        case .agentSkills: localized("Agent Skills")
        case .agentActivity: localized("Agent Activity")
        case .licenses: localized("Licenses and Agreements")
        case .license: localized("License")
        }
    }
}

/// What the window shows: the section, the detail screens opened in it, the search, and the row a result points at. It lives as long as the window, and nothing in it is saved.
@MainActor final class SettingsModel: ObservableObject {
    @Published var section: SettingsSection = .general
    /// The detail screens opened in the section, the last one shown.
    @Published var path: [SettingsRoute] = []
    @Published var query = ""
    /// The row a search result opened, which scrolls into view and shows an outline for 1.5 seconds.
    @Published private(set) var revealed: String?
    /// The named disclosures that are open, by identifier, which a result adds to.
    @Published var expanded: Set<String> = []
    /// Clears the outline after its moment.
    private var revealTask: Task<Void, Never>?

    /// Whether the search shows its results in place of the page: the field holds more than spaces.
    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    func select(_ section: SettingsSection) {
        query = ""
        self.section = section
        path = []
    }

    func push(_ route: SettingsRoute) { path.append(route) }

    func back() { if !path.isEmpty { path.removeLast() } }

    /// Opens a result without running anything: its section, its detail screen, every disclosure around it, then the row itself.
    func open(_ item: SettingsSearchItem) {
        query = ""
        section = item.section
        path = item.route.map { [$0] + item.deeperRoutes } ?? []
        // A result that is itself a disclosure opens too, since what the search matched is inside it.
        expanded.formUnion(item.disclosures + [item.id])
        reveal(item.id)
    }

    /// Points at a row: the page scrolls to it and outlines it for a moment.
    func reveal(_ anchor: String) {
        revealTask?.cancel()
        revealed = anchor
        revealTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.revealed = nil
        }
    }

    func isExpanded(_ id: String) -> Bool { expanded.contains(id) }

    func setExpanded(_ id: String, _ isOpen: Bool) {
        if isOpen { expanded.insert(id) } else { expanded.remove(id) }
    }
}

/// The services the pages show, which the app shell sets before Settings first opens; a page whose service is missing is left out.
struct SettingsServices {
    let session: BrowserSession?
    let sync: SyncController?
    let agents: AgentService?
    let hooks: HookRegistry?
    let updates: AppUpdateControls?
    let showOnboarding: (() -> Void)?
    let imports: ImportController?

    /// Whether the sidebar lists the section, as its service exists.
    func offers(_ section: SettingsSection) -> Bool {
        switch section {
        case .websites, .extensions: session != nil
        case .automation: agents != nil || hooks != nil
        case .sync: sync != nil
        default: true
        }
    }
}

/// The window's content, laid out as a browser window is: the sidebar on the space's glass under the traffic lights, and beside it the chosen page, or the search's results while the field holds text, on a rounded card 8 points from the window's edges.
struct SettingsRootView: View {
    @ObservedObject var model: SettingsModel
    let services: SettingsServices
    let page: (SettingsSection, SettingsRoute?) -> AnyView

    /// The browser's page frame: its corner radius, its margin from the window's edges, and the sidebar's own margin, which is part of the gap beside it.
    static let cardCornerRadius: CGFloat = 9
    static let cardMargin: CGFloat = 8
    static let sidebarInset: CGFloat = 6
    static let sidebarWidth: CGFloat = 240

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model, services: services)
                .frame(width: Self.sidebarWidth)
            card
                .padding(.leading, Self.cardMargin - Self.sidebarInset)
                .padding([.top, .bottom, .trailing], Self.cardMargin)
                .ignoresSafeArea(.container, edges: .top)
        }
        // The card carries the same wash as the sidebar, so both draw in the appearance the theme picks to keep their text readable over it.
        .modifier(SidebarAppearance())
        .background(SpaceBackgroundView().ignoresSafeArea())
        .modifier(SettingsSpaceTheme(session: services.session))
        .environmentObject(model)
    }

    private var card: some View {
        Group {
            if model.isSearching {
                SettingsSearchResults(model: model, services: services)
            } else {
                page(model.section, model.path.last)
                    .id(model.section)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The card takes the space's wash, as the glass beside it does, so that the two read as one window.
        .background(SpaceCardBackground())
        .clipShape(RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous))
        .background(RoundedRectangle(cornerRadius: Self.cardCornerRadius, style: .continuous)
            .fill(ArchColor.surface)
            .shadow(color: ArchColor.shadow(0.12), radius: 2, y: 1))
    }
}

/// The space theme of the frontmost browser window, followed as it changes, or Automatic before the app shell sets the session.
private struct SettingsSpaceTheme: ViewModifier {
    let session: BrowserSession?

    func body(content: Content) -> some View {
        if let session {
            content.modifier(LastWindowSpaceTheme(session: session))
        } else {
            content.modifier(SpaceThemeModifier(tint: .automatic))
        }
    }
}

/// The sidebar: Search Settings below the traffic lights where a browser window's address pill starts, the sections as the browser sidebar's rows, and About Arch at the foot. The arrow keys move between sections while the list has the keyboard.
private struct SettingsSidebar: View {
    @ObservedObject var model: SettingsModel
    let services: SettingsServices
    @FocusState private var isSearchFocused: Bool
    /// Whether the list of sections has the keyboard, where the arrow keys move the selection: the selected row then shows the focus ring.
    @FocusState private var isListFocused: Bool
    /// The top of Search Settings from the window's top edge, measured from the traffic lights as the browser sidebar's address pill is.
    @State private var searchTop = SidebarAddressRow.defaultTop

    private var sections: [SettingsSection] {
        SettingsSection.allCases.filter { $0 != .about && services.offers($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArchSearchField(localized("Search Settings"), text: $model.query, isFocused: $isSearchFocused)
                .accessibilityLabel(localized("Search Settings"))
                .onExitCommand {
                    if model.query.isEmpty { isSearchFocused = false } else { model.query = "" }
                }
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(sections) { row($0) }
                }
            }
            .scrollIndicators(.never)
            .focusable()
            .focusEffectDisabled()
            .focused($isListFocused)
            .onMoveCommand(perform: move)
            row(.about)
        }
        .padding(.top, searchTop)
        .padding(.horizontal, SettingsRootView.sidebarInset)
        .padding(.bottom, 10)
        // The sidebar starts at the window's top edge, under the clear title bar, as the browser sidebar does, rather than below the title bar's full height.
        .ignoresSafeArea(.container, edges: .top)
        .onSidebarAddressRowTopChange { searchTop = $0 }
    }

    private func row(_ section: SettingsSection) -> some View {
        let isSelected = !model.isSearching && model.section == section
        return Button { model.select(section) } label: {
            HStack(spacing: 8) {
                Image(systemName: section.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(section.title)
                    .font(.system(size: 14, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        // Inside the list every row reads the list's focus as its own, so the list names the row that has it: the selected one, which the arrow keys move. About Arch, outside the list, rings for its own focus too.
        .buttonStyle(.archRow(isSelected: isSelected, isFocused: section == .about ? (isListFocused && isSelected ? true : nil) : isListFocused && isSelected))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Selects the section above or below the shown one.
    private func move(_ direction: MoveCommandDirection) {
        let all = sections + [.about]
        guard let index = all.firstIndex(of: model.section) else { return }
        switch direction {
        case .up where index > 0: model.select(all[index - 1])
        case .down where index < all.count - 1: model.select(all[index + 1])
        default: break
        }
    }
}

/// The search's results as the sidebar's rows, each with its label, where it lives, and a line of its explanation, opening its row on a click; or No Settings Found. The title and the rows' text line up with a page's.
private struct SettingsSearchResults: View {
    @ObservedObject var model: SettingsModel
    let services: SettingsServices

    var body: some View {
        let results = SettingsIndex.results(for: model.query).filter { services.offers($0.section) }
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                Text("Search Results", bundle: .module)
                    .font(.system(size: 20, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 14)
                if results.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No Settings Found", bundle: .module)
                            .font(.system(size: 13, weight: .semibold))
                        Text("Try another word or a shorter phrase.", bundle: .module)
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 10)
                } else {
                    ForEach(results) { item in
                        Button { model.open(item) } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.primary)
                                    Text(item.breadcrumb)
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                    if let detail = item.detail {
                                        Text(detail)
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.archRow(.twoLine))
                    }
                }
            }
            // The results start at the card's leading edge even when a short empty state would otherwise sit in the middle.
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 28)
            .padding(.bottom, 20)
        }
    }
}
