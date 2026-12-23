// The two imports on the browser window. File ▸ Import Bookmarks and History…: the user picks exported files in an open panel, their bookmarks become favorites and their pages go into the history store. File ▸ Import from Browser…: a sheet lists the browsers on this Mac with their profiles, and the checked items go to the session, the history store, site search, the Personas' cookies and permission answers, the zoom levels, and the Web Store installs. Either way a sheet then sums up what came in. Passwords are left to the system's Passwords app.
import AppKit
import Browsing
import Extensions
import History
import os
import SwiftUI

/// Runs one import at a time on the browser window: an open panel sheet or the browser import sheet, reading the files off the main thread, then a summary sheet. The browser import publishes its state, which onboarding's import step shows.
@MainActor public final class ImportController: ObservableObject {
    private let session: BrowserSession
    private let history: HistoryStore
    private let siteSearch: SiteSearchStore
    /// Set from the open panel or the browser import sheet until the summary sheet closes.
    @Published package private(set) var isImporting = false
    /// The browser import sheet while it is open.
    private weak var browserSheet: NSWindow?
    /// The sheet that Import or Cancel just ended, which the window may still list as attached while it leaves.
    private weak var endedSheet: NSWindow?
    /// The window that shows the browser import sheet while it is open.
    private weak var browserSheetWindow: NSWindow?
    /// Reads the browsers that the user went to grant access to again when Arch becomes active, while the browser import sheet is open.
    private var activationObserver: NSObjectProtocol?
    /// What the browser import is doing, from the sheet's opening until the next import.
    @Published public private(set) var browserImportState: BrowserImportState = .idle
    /// Set by `cancelBrowserImport()` while the import runs after Import; the import stops before its next step.
    private var stopRequested = OSAllocatedUnfairLock(initialState: false)

    /// Imports into the session and its history and site search stores.
    public init(session: BrowserSession) {
        self.session = session
        history = session.history
        siteSearch = session.siteSearch
    }

    /// Whether an import can start on `window`: none is running and the window shows no sheet, other than the import's own sheet that just ended and may still be leaving, as when Choose Exported File… ends the browser import sheet and opens the file panel. AppKit queues a sheet begun meanwhile until that one has left.
    public func canImport(in window: NSWindow) -> Bool {
        !isImporting && (window.attachedSheet == nil || window.attachedSheet === endedSheet)
    }

    /// Asks for files in an open panel on `window`, which comes to the front first, since the menu item also works while another window is key. A History database has no extension, so the panel takes any file and its contents decide the format.
    public func chooseFiles(in window: NSWindow) {
        guard canImport(in: window) else { return }
        isImporting = true
        let personaID = session.sidebarTargetPersonaID
        window.makeKeyAndOrderFront(nil)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = localized("Import")
        panel.message = localized("Choose exported bookmarks (an HTML, JSON, or property list file) or a History database. Passwords are imported in the Passwords app.")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            let urls = panel.urls
            guard response == .OK, !urls.isEmpty else {
                self.isImporting = false
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                DatabaseCopy.removeLeftovers()
                let results = urls.map { url in Result { try ImportedFile.read(url) } }
                DispatchQueue.main.async { self.add(results, to: personaID, in: window) }
            }
        }
    }

    /// Adds the favorites and history pages the files held to the Persona of the sidebar target's current space, then, once the history store has taken the pages, sums them up in a sheet on `window`.
    private func add(_ results: [Result<ImportedFile, Error>], to personaID: Persona.ID, in window: NSWindow) {
        var summary = ImportSummary()
        guard session.personas.contains(where: { $0.id == personaID }) else {
            summary.addFailure(localized("The Persona selected for import no longer exists."))
            show(summary, emptyLine: nil, in: window)
            return
        }
        var pages: [HistoryEntry] = []
        for result in results {
            switch result {
            case .success(let file):
                let addedCount = session.addFavorites(file.favorites, in: personaID)
                summary.favorites += addedCount
                summary.presentFavorites += file.favorites.count - addedCount
                pages += file.history
            case .failure(let error):
                summary.failures.append(error.localizedDescription)
            }
        }
        var emptyLine: String?
        if summary.lines.isEmpty && summary.failures.count < results.count {
            emptyLine = pages.isEmpty ? localized("No bookmarks or history pages with web addresses were found.") : localized("No history pages were added or updated.")
        }
        summary.importHistory([(personaID, pages)], into: history) { [weak self] summary in
            self?.show(summary, emptyLine: emptyLine, in: window)
        }
    }

    // MARK: Import from Browser

    /// Shows the browser import sheet on `window`, which comes to the front first, and reads the browsers on this Mac off the main thread while the sheet says it is looking for them.
    public func importFromBrowser(in window: NSWindow) {
        guard canImport(in: window) else { return }
        isImporting = true
        window.makeKeyAndOrderFront(nil)
        let model = BrowserImportModel(personas: session.$personas, currentPersonaID: session.sidebarTargetPersonaID, record: SidebarImport.Record(directory: session.userDataDirectory))
        let controller = NSHostingController(rootView: BrowserImportSheet(model: model, actions: BrowserImportSheet.Actions(
            importSelection: { [weak self] in
                self?.closeBrowserSheet(on: window)
                self?.add(model.selection, record: model.record, in: window)
            },
            cancel: { [weak self] in self?.cancelBrowserImport(on: window) },
            openPrivacySetting: { browser in
                model.markAsked(browser)
                NSWorkspace.shared.open(browser.source.privacySetting.paneURL)
            },
            chooseExportedFile: { [weak self] in
                self?.cancelBrowserImport(on: window)
                self?.chooseFiles(in: window)
            }
        )))
        // The sheet grows from "Looking for browsers…" to the browsers' sections.
        controller.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: controller)
        browserSheet = sheet
        browserSheetWindow = window
        browserImportState = .choosing
        window.beginSheet(sheet)
        activationObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { model.browsersToReread.forEach { self?.read($0.source, into: model) } }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            DatabaseCopy.removeLeftovers()
            let browsers = BrowserSource.detected().map { ImportedBrowser.read($0.source) }
            DispatchQueue.main.async { model.show(browsers) }
        }
    }

    /// Reads `source` again off the main thread, as after the user granted access to its files.
    private func read(_ source: BrowserSource, into model: BrowserImportModel) {
        DispatchQueue.global(qos: .userInitiated).async {
            let browser = ImportedBrowser.read(source)
            DispatchQueue.main.async { model.replace(browser) }
        }
    }

    /// Closes the browser import sheet, which Import follows with the summary.
    private func closeBrowserSheet(on window: NSWindow) {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        if let browserSheet {
            endedSheet = browserSheet
            window.endSheet(browserSheet)
        }
        browserSheet = nil
        browserSheetWindow = nil
    }

    /// Closes the browser import sheet without importing, which ends the import.
    private func cancelBrowserImport(on window: NSWindow) {
        closeBrowserSheet(on: window)
        isImporting = false
        browserImportState = .idle
    }

    /// Cancel outside the sheet, as onboarding's import step offers: closes the sheet while it is open, or stops a running import before its next step, after which the summary shows what came in.
    public func cancelBrowserImport() {
        switch browserImportState {
        case .choosing:
            if let window = browserSheetWindow { cancelBrowserImport(on: window) }
        case .importing:
            stopRequested.withLock { $0 = true }
        case .idle, .finished:
            break
        }
    }

    /// Applies the selection, as `docs/import-browsers.md` describes. In one turn of the run loop: each profile's sidebar items to its destination, its permission answers to the Persona its row went to, which a profile that brings no sidebar items makes when its destination is a new Persona, then the shortcuts, the zoom levels, the search engine, and the record of what the profiles brought. The session saves through its usual debounce. Then each profile's cookies, read off the main thread since the Keychain may ask for the browser's key, with each browser's Keychain item read once for the whole import, and its history pages go to that Persona (`BrowserImportFinish`), with the state published at each step. The summary follows once the history store has taken the pages, since it counts those that the store added or changed, and the Web Store reviews of the checked extensions start once the summary closes.
    private func add(_ selection: BrowserImportModel.Selection, record: SidebarImport.Record, in window: NSWindow) {
        browserImportState = .importing(.addingItems)
        stopRequested = OSAllocatedUnfairLock(initialState: false)
        var record = record
        var summary = ImportSummary()
        var history: [(persona: UUID, pages: [HistoryEntry])] = []
        var cookies: [(persona: UUID, jar: CookieJar)] = []
        var extensions: [(persona: UUID, ids: [String])] = []
        var permissionsFailed = false
        for (row, destination, pages, extras) in selection.rows {
            summary.add(session.addImport(row, to: destination, record: &record))
            guard let persona = record.personaID(for: row.profile) else { continue }
            if !pages.isEmpty { history.append((persona, pages)) }
            let answers = session.importPermissionAnswers(extras.permissions.map { ($0.origin, $0.type, $0.decision) }, into: persona)
            summary.permissions += answers.added
            if answers.failed { permissionsFailed = true }
            if let jar = extras.cookies { cookies.append((persona, jar)) }
            if !extras.extensionIDs.isEmpty { extensions.append((persona, extras.extensionIDs)) }
        }
        let leftOut: Bool
        (extensions, leftOut) = Self.leavingOutAgentsPersona(extensions, isAgentsPersona: session.isAgentsPersona)
        if leftOut { summary.leftOutOfAgentsPersona = true }
        var installed: [UUID: Set<String>] = [:]
        for (persona, _) in extensions where installed[persona] == nil {
            installed[persona] = WebStoreInstaller.installedIDs(in: session.plugins(in: persona))
        }
        var firstSpace: [UUID: UUID] = [:]
        if !installed.isEmpty {
            for space in session.spaces where firstSpace[space.resolvedPersonaID] == nil {
                firstSpace[space.resolvedPersonaID] = space.id
            }
        }
        let installs = Self.extensionInstalls(extensions) { id, persona in installed[persona]?.contains(id.lowercased()) == true }.map { install in
            WebStoreInstall(storeID: install.storeID, persona: install.personas[0], space: firstSpace[install.personas[0]],
                            alsoIn: Array(install.personas.dropFirst()))
        }
        summary.extensions = installs.count
        summary.zoomLevels = session.importZoomFactors(selection.zoomFactors)
        let addedShortcutCount = siteSearch.add(selection.shortcuts)
        summary.shortcuts = addedShortcutCount
        summary.skippedShortcuts = selection.skippedShortcutCount + (siteSearch.writeError == nil ? selection.shortcuts.count - addedShortcutCount : 0)
        if let engine = selection.searchEngine {
            UserDefaults.standard.set(engine.rawValue, forKey: SearchEngine.defaultsKey)
            summary.searchEngine = engine
        }
        if !selection.rows.isEmpty { record.write() }
        summary.failures = selection.failures
        if permissionsFailed { summary.addFailure(localized("Some site permissions could not be saved.")) }
        if let error = record.writeError {
            summary.addFailure(localized("The list of imported items could not be saved, so importing again may add some of them twice. \(error.localizedDescription)"))
        }
        if let error = siteSearch.writeError {
            summary.addFailure(localized("The search shortcuts could not be saved. \(error.localizedDescription)"))
        }
        let finish = BrowserImportFinish(session: session)
        Task { @MainActor [weak self, stopRequested] in
            let summary = await finish.run(summary, cookies: cookies, history: history, isCancelled: { stopRequested.withLock { $0 } },
                                           phase: { self?.browserImportState = .importing($0) })
            guard let self else { return }
            // With a failure, the import cannot say that Arch had everything.
            let emptyLine = summary.failures.isEmpty ? localized("Everything checked was in Arch already.") : nil
            browserImportState = .finished(summary.outcome(emptyLine: emptyLine))
            show(summary, emptyLine: emptyLine, in: window) { [weak self] in
                if !installs.isEmpty, !summary.wasStopped { self?.session.installAllFromWebStore?(installs) }
            }
        }
    }

    /// The rows of extensions without those for the Agents Persona, which an import, choosing Personas on its own, leaves out as sync does (`docs/sync.md`), and whether it left any out, which the summary says.
    static func leavingOutAgentsPersona(_ rows: [(persona: UUID, ids: [String])], isAgentsPersona: (UUID) -> Bool) -> (rows: [(persona: UUID, ids: [String])], leftOut: Bool) {
        let kept = rows.filter { !isAgentsPersona($0.persona) }
        return (kept, kept.count != rows.count)
    }

    /// The Web Store installs to start, one review per extension in the order the rows first name it, with the Personas it goes to in the order the rows name them: each Persona once, without those `isInstalled` says have it. The first Persona reviews it, and the others are checked under Also Install In.
    static func extensionInstalls(_ rows: [(persona: UUID, ids: [String])], isInstalled: (String, UUID) -> Bool) -> [(storeID: String, personas: [UUID])] {
        var installs: [(storeID: String, personas: [UUID])] = []
        var indices: [String: Int] = [:]
        var seen: [UUID: Set<String>] = [:]
        for (persona, ids) in rows {
            for id in ids where seen[persona, default: []].insert(id).inserted && !isInstalled(id, persona) {
                if let index = indices[id] {
                    installs[index].personas.append(persona)
                } else {
                    indices[id] = installs.count
                    installs.append((id, [persona]))
                }
            }
        }
        return installs
    }

    // MARK: Summary

    /// Sums up an import in a window card over `window` and ends the import once the card closes. When nothing came in, the title says so, and `emptyLine`, if any, takes the place of the lines. The user can close `window` while the files are read or the pages go in; the summary then shows on the last main window, or in a card of its own in the middle of the screen when that has a sheet or no main window is open.
    private func show(_ summary: ImportSummary, emptyLine: String?, in window: NSWindow, completion: @escaping () -> Void = {}) {
        let outcome = summary.outcome(emptyLine: emptyLine)
        // The title is the one the import's status line beside Import from Browser… shows (`BrowserImportOutcome.title`).
        let details = outcome.lines + outcome.failures
        var card = WindowCard.notice(title: outcome.title, message: details.isEmpty ? nil : details.joined(separator: "\n"), symbol: "square.and.arrow.down")
        card.tint = summary.hasAdditions ? .accent : .neutral
        // A card over a window that shows a sheet would wait under the sheet, so it shows without a window then. The import's own sheet, which Import just ended, may still be leaving.
        let host = (window.isVisible ? window : session.lastMainWindow?.nsWindow).flatMap { $0.attachedSheet == nil || $0.attachedSheet === endedSheet ? $0 : nil }
        WindowCards.show(card, on: host) { [weak self] _ in
            self?.isImporting = false
            completion()
        }
    }
}

/// What an import brought, which the summary sheet reports with one line per kind. The file import fills the favorites, history pages, and failures; the browser import fills every kind.
struct ImportSummary {
    var personas = 0
    var spaces = 0
    var pinnedTabs = 0
    var openTabs = 0
    var favorites = 0
    /// The favorites, or bookmarks that would have become favorites, whose addresses the Persona's favorites had already.
    var presentFavorites = 0
    /// The distinct pages the history store added or updated.
    var historyPages = 0
    var shortcuts = 0
    /// The shortcuts left out because another shortcut uses their keyword or Arch cannot use them.
    var skippedShortcuts = 0
    var searchEngine: SearchEngine?
    var cookies = 0
    var permissions = 0
    var zoomLevels = 0
    /// The extensions whose Web Store reviews start after the summary.
    var extensions = 0
    /// Whether a row brought extensions to the Agents Persona, which takes none from an import.
    var leftOutOfAgentsPersona = false
    /// Why files, browsers, or items could not be read.
    var failures: [String] = []
    /// Whether Cancel stopped the browser import before its last step.
    var wasStopped = false

    /// Adds `reason` to the failures unless they hold it already.
    mutating func addFailure(_ reason: String) {
        if !failures.contains(reason) { failures.append(reason) }
    }

    /// The summary as its card shows it: when nothing came in, `emptyLine`, if any, takes the place of the lines, beside the failures, unless left out extensions or skipped shortcuts say why. A stopped import says so in its title alone.
    func outcome(emptyLine: String?) -> BrowserImportOutcome {
        let explainEmpty = !hasAdditions && !wasStopped && !leftOutOfAgentsPersona && skippedShortcuts == 0
        let lines = explainEmpty ? emptyLine.map { [$0] } ?? self.lines : self.lines
        return BrowserImportOutcome(lines: lines, failures: failures, hasAdditions: hasAdditions, wasStopped: wasStopped)
    }

    /// Count committed addresses once per destination and include any partial failure in the same summary.
    func importHistory(_ pages: [(persona: UUID, pages: [HistoryEntry])], into history: HistoryStore,
                       isCancelled: @escaping @Sendable () -> Bool = { false }, completion: @escaping (ImportSummary) -> Void) {
        history.importRows(pages, isCancelled: isCancelled) { changed, failed in
            var summary = self
            summary.historyPages += changed
            if failed { summary.addFailure(localized("Some history pages could not be saved.")) }
            completion(summary)
        }
    }

    /// Adds what one profile brought to the sidebar.
    mutating func add(_ counts: SidebarImport.Counts) {
        personas += counts.personas
        spaces += counts.spaces
        pinnedTabs += counts.pinnedTabs
        openTabs += counts.openTabs
        favorites += counts.favorites
        presentFavorites += counts.presentFavorites
    }

    /// Whether anything came in, which the title says. Favorites already present and skipped shortcuts do not count; extensions do, since their reviews follow.
    var hasAdditions: Bool {
        personas + spaces + pinnedTabs + openTabs + favorites + historyPages + shortcuts + cookies + permissions + zoomLevels + extensions > 0 || searchEngine != nil
    }

    /// One line for each kind that came in or was already present or skipped, without the failures.
    var lines: [String] {
        var lines: [String] = []
        if personas > 0 {
            lines.append(localized("Created \(Self.count(personas, { localized("\($0) Persona") }, { localized("\($0) Personas") }))."))
        }
        let addedSpaces = spaces > 0 ? Self.count(spaces, { localized("\($0) space") }, { localized("\($0) spaces") }) : nil
        let addedTabs = pinnedTabs > 0 ? Self.count(pinnedTabs, { localized("\($0) favorite tab") }, { localized("\($0) favorite tabs") }) : nil
        if let addedSpaces, let addedTabs {
            lines.append(localized("Added \(addedSpaces) and \(addedTabs)."))
        } else if let added = addedSpaces ?? addedTabs {
            lines.append(localized("Added \(added)."))
        }
        if favorites + presentFavorites > 0 {
            let added = localized("Added \(Self.count(favorites, { localized("\($0) pinned tab") }, { localized("\($0) pinned tabs") })).")
            lines.append(presentFavorites > 0 ? added + " " + Self.count(presentFavorites, { localized("\($0) was already in pinned tabs.") }, { localized("\($0) were already in pinned tabs.") }) : added)
        }
        if openTabs > 0 {
            lines.append(localized("Added \(Self.count(openTabs, { localized("\($0) open tab") }, { localized("\($0) open tabs") }))."))
        }
        if historyPages > 0 {
            lines.append(localized("Imported \(Self.count(historyPages, { localized("\($0) page") }, { localized("\($0) pages") })) into history."))
        }
        if shortcuts + skippedShortcuts > 0 {
            let added = localized("Added \(Self.count(shortcuts, { localized("\($0) search shortcut") }, { localized("\($0) search shortcuts") })).")
            lines.append(skippedShortcuts > 0 ? added + " " + localized("Skipped \(skippedShortcuts.formatted()) with a keyword in use or an address Arch cannot use.") : added)
        }
        if let searchEngine {
            lines.append(localized("The search engine is now \(searchEngine.title)."))
        }
        if cookies > 0 {
            lines.append(localized("Added \(Self.count(cookies, { localized("\($0) cookie") }, { localized("\($0) cookies") }))."))
        }
        if permissions > 0 {
            lines.append(localized("Added \(Self.count(permissions, { localized("\($0) site permission") }, { localized("\($0) site permissions") }))."))
        }
        if zoomLevels > 0 {
            lines.append(localized("Added \(Self.count(zoomLevels, { localized("\($0) site zoom level") }, { localized("\($0) site zoom levels") }))."))
        }
        if extensions > 0 {
            lines.append(Self.count(extensions, { localized("\($0) extension opens its Web Store review next.") }, { localized("\($0) extensions open their Web Store reviews next, one after another.") }))
        }
        if leftOutOfAgentsPersona {
            lines.append(localized("Extensions are not imported into the Agents Persona. Install them from its list in Settings \u{25B8} Extensions."))
        }
        return lines
    }

    /// The number with the noun that agrees with it, such as "1 page" or "5,210 pages": `singular` or `plural` makes the text from the formatted number, each from its own catalog key, so that every language words both.
    static func count(_ value: Int, _ singular: (String) -> String, _ plural: (String) -> String) -> String {
        let number = value.formatted()
        return value == 1 ? singular(number) : plural(number)
    }
}
