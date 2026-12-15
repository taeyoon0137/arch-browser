// App Intents: the actions Shortcuts, Spotlight, and Siri list for Arch, with App Shortcuts that need no setup. `scripts/bundle_app.sh` runs Apple's metadata processor on this module, since SwiftPM does not, and the actions show only in a bundle built that way (`docs/plan.md`, App Intents). Each action runs in the app through the same session calls as links from other apps and the menu bar.
import AppIntents
import AppKit
import Browsing

/// Why an action could not run, as Shortcuts shows it.
enum ArchIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notReady
    case notWebAddress
    case noPage
    case noSpace

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notReady: return "Arch is not ready to open pages yet."
        case .notWebAddress: return "Arch opens only web addresses that start with http or https."
        case .noPage: return "No page is open in Arch's front window."
        case .noSpace: return "The space is no longer in Arch."
        }
    }
}

/// The session the actions use, once it opens links from other apps: an action that launches Arch waits for its windows to restore, for up to ten seconds.
@MainActor private func readySession() async throws -> BrowserSession {
    for _ in 0..<100 {
        if let session = (NSApp.delegate as? AppDelegate)?.sessionForIntents { return session }
        try await Task.sleep(nanoseconds: 100_000_000)
    }
    throw ArchIntentError.notReady
}

/// Opens `url` as a link from another app opens in the main window, in `space` when one is given, or in a new private window, and brings Arch forward.
@MainActor private func open(_ url: URL, in space: SpaceEntity?, privately: Bool) async throws {
    let session = try await readySession()
    if privately {
        let window = session.openPrivateWindow()
        window.dismissCommandPalette()
        window.navigate(to: url.absoluteString)
    } else {
        if let space, !session.spaces.contains(where: { $0.id == space.id }) { throw ArchIntentError.noSpace }
        session.openExternalLink(url, prefersSmallWindow: false, destinationSpaceID: space?.id)
    }
    NSApp.activate(ignoringOtherApps: true)
}

/// A space, named as Arch names it: "Persona / Space" while there are several Personas, the space's name alone otherwise.
struct SpaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Space"
    static let defaultQuery = SpaceQuery()

    let id: UUID
    let place: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(place)") }

    init(_ space: Space, personas: [Persona]) {
        id = space.id
        place = BrowserSession.displayedPlace(ofPersona: space.resolvedPersonaID, space: space, among: personas) ?? space.name
    }
}

/// Lists the session's spaces in switcher order; typed text finds them by space or Persona name.
struct SpaceQuery: EntityStringQuery {
    @MainActor func entities(for identifiers: [UUID]) async throws -> [SpaceEntity] {
        let session = try await readySession()
        return session.spaces.filter { identifiers.contains($0.id) }.map { SpaceEntity($0, personas: session.personas) }
    }

    @MainActor func entities(matching string: String) async throws -> [SpaceEntity] {
        let session = try await readySession()
        return BrowserSession.spaces(matching: string, in: session.spaces, personas: session.personas).map { SpaceEntity($0, personas: session.personas) }
    }

    @MainActor func suggestedEntities() async throws -> [SpaceEntity] {
        try await entities(matching: "")
    }
}

/// Opens a web address in a new tab, as a link from another app does.
struct OpenURLIntent: AppIntent {
    static let title: LocalizedStringResource = "Open URL"
    static let description = IntentDescription("Opens a web address in a new tab of Arch, in the space you choose or in a new private window.")
    static let openAppWhenRun = true

    @Parameter(title: "URL")
    var url: URL

    @Parameter(title: "Space", description: "Without a space, the address opens where links from other apps open.")
    var space: SpaceEntity?

    @Parameter(title: "Private Window", description: "Opens the address in a new private window instead of a space.", default: false)
    var privateWindow: Bool

    static var parameterSummary: some ParameterSummary {
        When(\.$privateWindow, .equalTo, true) {
            Summary("Open \(\.$url) in Arch") {
                \.$privateWindow
            }
        } otherwise: {
            Summary("Open \(\.$url) in Arch") {
                \.$space
                \.$privateWindow
            }
        }
    }

    @MainActor func perform() async throws -> some IntentResult {
        guard let address = BrowserSession.webAddress(forOpened: url) else { throw ArchIntentError.notWebAddress }
        try await open(address, in: space, privately: privateWindow)
        return .result()
    }
}

/// Searches the web with the search engine chosen in Settings ▸ General.
struct SearchWebIntent: AppIntent {
    static let title: LocalizedStringResource = "Search the Web"
    static let description = IntentDescription("Searches the web in a new tab of Arch, with the search engine chosen in Settings.")
    static let openAppWhenRun = true

    @Parameter(title: "Search Text")
    var query: String

    @Parameter(title: "Private Window", description: "Searches in a new private window.", default: false)
    var privateWindow: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Search the web for \(\.$query) in Arch") {
            \.$privateWindow
        }
    }

    @MainActor func perform() async throws -> some IntentResult {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw $query.needsValueError() }
        try await open(BrowserSession.searchResultsURL(for: text), in: nil, privately: privateWindow)
        return .result()
    }
}

/// The selected tab of Arch's front window, as AppleScript's `active tab` reads it; a private window's tab is never read.
@MainActor private func currentTab() async throws -> Tab {
    let session = try await readySession()
    guard let tab = session.focusedTab, !tab.isPrivate else { throw ArchIntentError.noPage }
    return tab
}

/// Gives the address of the page in Arch's front window.
struct GetCurrentPageURLIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Current Page URL"
    static let description = IntentDescription("Gives the address of the selected tab in Arch's front window. Private windows are never read.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<URL> {
        guard let url = try await currentTab().url else { throw ArchIntentError.noPage }
        return .result(value: url)
    }
}

/// Gives the title of the page in Arch's front window, as the sidebar names its tab.
struct GetCurrentPageTitleIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Current Page Title"
    static let description = IntentDescription("Gives the title of the selected tab in Arch's front window, as the sidebar shows it. Private windows are never read.")

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        .result(value: try await currentTab().displayTitle)
    }
}

/// Shows a space in a main window: the front one on the space or its Persona, or a new one.
struct OpenSpaceIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Space"
    static let description = IntentDescription("Shows a space in Arch's main window.")
    static let openAppWhenRun = true

    @Parameter(title: "Space")
    var space: SpaceEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$space) in Arch")
    }

    @MainActor func perform() async throws -> some IntentResult {
        let session = try await readySession()
        guard session.spaces.contains(where: { $0.id == space.id }) else { throw ArchIntentError.noSpace }
        let window = session.regularWindow(in: space.id)
        window.switchToSpace(space.id)
        window.nsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return .result()
    }
}

/// Opens a private window with the new tab palette, as File ▸ New Private Window does.
struct NewPrivateWindowIntent: AppIntent {
    static let title: LocalizedStringResource = "New Private Window"
    static let description = IntentDescription("Opens a new private window in Arch.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        try await readySession().openPrivateWindow()
        NSApp.activate(ignoringOtherApps: true)
        return .result()
    }
}

/// The App Shortcuts that Spotlight and Siri offer without setup. Their Korean phrases are in `Resources/AppShortcuts.xcstrings`.
struct ArchShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenSpaceIntent(), phrases: [
            "Open \(\.$space) in \(.applicationName)",
            "Switch to \(\.$space) in \(.applicationName)",
        ], shortTitle: "Open Space", systemImageName: "square.stack")
        AppShortcut(intent: NewPrivateWindowIntent(), phrases: [
            "Open a private window in \(.applicationName)",
            "New private window in \(.applicationName)",
        ], shortTitle: "New Private Window", systemImageName: "eye.slash")
        AppShortcut(intent: SearchWebIntent(), phrases: [
            "Search the web in \(.applicationName)",
        ], shortTitle: "Search the Web", systemImageName: "magnifyingglass")
        AppShortcut(intent: OpenURLIntent(), phrases: [
            "Open a web address in \(.applicationName)",
        ], shortTitle: "Open URL", systemImageName: "globe")
        AppShortcut(intent: GetCurrentPageURLIntent(), phrases: [
            "Get the current page address from \(.applicationName)",
        ], shortTitle: "Current Page URL", systemImageName: "link")
    }
}
