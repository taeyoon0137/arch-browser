// A tab's popups in Peek: their download questions follow their page into a tab and end with the tab that holds them, they close with a tab that unloads or a Persona that goes, they show again after any path that leaves an internal page, and their pages open in a window of their own Persona.
import AppKit
import ARCHEngine
@testable import Browsing
import Combine
import Foundation
import Testing

@MainActor @Suite struct TabPopupFollowUpTests {
    private func withSession(_ body: (BrowserSession, BrowserWindowModel) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let registry = EngineRegistry(defaults: defaults)
        registry.register(SessionTestEngine(kind: .chromium))
        registry.register(SessionTestEngine(kind: .webKit))
        registry.defaultKind = .chromium
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        // Keep the window off screen even when a command requests focus.
        window.nsWindow = nil
        defer { session.windowWillClose(window) }
        try body(session, window)
    }

    /// Opens a popup in Peek from a selected tab of the window, whose pages have used their first downloads, and returns the tab, the popup's page, and its preview.
    private func openPopup(in session: BrowserSession, window: BrowserWindowModel) throws -> (Tab, PageStub, PagePreview) {
        let source = session.openTab(url: URL(string: "https://shop.example/cart")!, in: window.currentSpaceID, select: false)
        window.selectTab(source.id)
        let pay = PageStub(engine: .chromium, url: URL(string: "https://pay.example/start"))
        source.webContents(source.webContents, didCreateNewWebContents: pay, targetURL: pay.url, disposition: .newPopup)
        let preview = try #require(window.preview)
        preview.webContents(pay, didCommitDocumentAt: pay.url)
        source.webContents(source.webContents, didCommitDocumentAt: source.url)
        _ = download(from: source.webContents, in: session, personaID: source.personaID)
        return (source, pay, preview)
    }

    /// Starts a download from `page` and returns it.
    private func download(from page: any EngineWebContents, in session: BrowserSession, personaID: Persona.ID) -> FollowUpDownload {
        let item = FollowUpDownload(page)
        guard let downloads = session.runtime(for: .chromium, in: personaID)?.context.downloads else { return item }
        session.downloads(downloads, determineFilenameFor: item, defaultFilename: "file") { _ in item.isDecided = true }
        return item
    }

    /// The download card of a popup that becomes a tab goes with its page, and its waiting download with it: the new tab's answer decides the download after the popup's old tab closed, and its Allow stays on the new tab.
    @Test func aCarriedDownloadCardDecidesOnTheNewTabAfterTheOldTabCloses() throws {
        try withSession { session, window in
            let (host, page, popup) = try openPopup(in: session, window: window)
            let later = download(from: page, in: session, personaID: host.personaID)
            #expect(session.prompts.current(for: popup.promptID) != nil)
            window.openPreviewInTab()
            let tab = try #require(session.allTabs.first { $0.webContents === page })
            let card = try #require(session.prompts.current(for: tab.id))
            #expect(session.closeTab(host, reason: .user))
            #expect(!later.isDecided)
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "allow"))
            #expect(later.isDecided && !later.isRemoved)
            let next = download(from: page, in: session, personaID: host.personaID)
            #expect(next.isDecided && !next.isRemoved && session.prompts.current(for: tab.id) == nil)
        }
    }

    /// A popup's download that waited on its tab's own card asks on the card of the tab that takes the popup's page, and the old tab's card decides only the old tab's download.
    @Test func aPopupDownloadThatWaitedOnItsTabsCardAsksOnTheNewTab() throws {
        try withSession { session, window in
            let (host, page, popup) = try openPopup(in: session, window: window)
            let own = download(from: host.webContents, in: session, personaID: host.personaID)
            let hostCard = try #require(session.prompts.current(for: host.id))
            let later = download(from: page, in: session, personaID: host.personaID)
            #expect(session.prompts.current(for: popup.promptID) == nil)
            window.openPreviewInTab()
            let tab = try #require(session.allTabs.first { $0.webContents === page })
            let card = try #require(session.prompts.current(for: tab.id))
            session.prompts.answer(hostCard.id, with: PromptAnswer(buttonID: "deny"))
            #expect(own.isDecided && own.isRemoved && !later.isDecided)
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "allow"))
            #expect(later.isDecided && !later.isRemoved)
        }
    }

    /// A tab's own download that waited on its popup's card asks again on the tab's card when the popup becomes a tab, and the carried card decides only the popup's.
    @Test func aTabsOwnDownloadStaysWithItWhenItsPopupBecomesATab() throws {
        try withSession { session, window in
            let (host, page, popup) = try openPopup(in: session, window: window)
            let later = download(from: page, in: session, personaID: host.personaID)
            #expect(session.prompts.current(for: popup.promptID) != nil)
            let own = download(from: host.webContents, in: session, personaID: host.personaID)
            window.openPreviewInTab()
            let tab = try #require(session.allTabs.first { $0.webContents === page })
            let hostCard = try #require(session.prompts.current(for: host.id))
            let card = try #require(session.prompts.current(for: tab.id))
            session.prompts.answer(hostCard.id, with: PromptAnswer(buttonID: "allow"))
            #expect(own.isDecided && !own.isRemoved && !later.isDecided)
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "deny"))
            #expect(later.isDecided && later.isRemoved)
        }
    }

    /// A tab whose card asks only about its popup's download ends that card when the popup becomes a tab, which asks on its own card, so no card waits on nothing.
    @Test func aHandOffThatEmptiesATabsGateEndsItsCard() throws {
        try withSession { session, window in
            let (host, page, popup) = try openPopup(in: session, window: window)
            let later = download(from: page, in: session, personaID: host.personaID)
            // The popup's card ends without the user while the popup stays, so the tab's card asks instead.
            session.prompts.dismiss(tabID: popup.promptID)
            #expect(session.prompts.current(for: host.id) != nil)
            window.openPreviewInTab()
            let tab = try #require(session.allTabs.first { $0.webContents === page })
            #expect(session.prompts.current(for: host.id) == nil && !later.isDecided)
            let card = try #require(session.prompts.current(for: tab.id))
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "allow"))
            #expect(later.isDecided && !later.isRemoved)
            var gate = host.pageDownloads
            #expect(gate.admit { _ in } == .ask)
        }
    }

    /// A tab whose page another engine's page replaces ends its popup's and its own waiting downloads as not now, without asking again or recording a refusal, so the next download of the new page asks.
    @Test func replacingATabsPageEndsItsDownloadsWithoutARefusal() throws {
        try withSession { session, window in
            let (host, page, popup) = try openPopup(in: session, window: window)
            let later = download(from: page, in: session, personaID: host.personaID)
            #expect(session.prompts.current(for: popup.promptID) != nil)
            let own = download(from: host.webContents, in: session, personaID: host.personaID)
            var askedTab = false
            let watch = session.prompts.$waiting.sink { if $0[host.id] != nil { askedTab = true } }
            session.replaceWebContents(of: host, with: PageStub(engine: .webKit, url: host.url))
            watch.cancel()
            #expect(!askedTab && later.isDecided && later.isRemoved && own.isDecided && own.isRemoved)
            var gate = host.pageDownloads
            #expect(gate.admit { _ in } != .deny)
        }
    }

    /// A tab that yields its ID to an incoming pin hands its waiting download to the copy that takes its page, which asks on its own card.
    @Test(arguments: [true, false]) func aTabYieldingItsIDCarriesItsWaitingDownloads(favorite: Bool) throws {
        try withSession { session, window in
            let (source, _, _) = try openPopup(in: session, window: window)
            let own = download(from: source.webContents, in: session, personaID: source.personaID)
            #expect(session.prompts.current(for: source.id) != nil)
            if favorite {
                session.addFavorite(source)
                #expect(session.favoriteTabs.values.contains { $0 === source })
            }
            let state = session.sidebarSyncState
            let space = try #require(state.spaces.first)
            let pin = SidebarSyncState.PinnedTab(id: source.id, personaID: source.personaID, spaceID: space.id, folderID: nil,
                                                 savedPage: SavedPage(url: URL(string: "https://shop.example/cart")!, title: ""), customTitle: nil, engine: .chromium)
            let page = source.webContents
            session.applySidebarSync(SidebarSyncState(personas: state.personas, spaces: state.spaces, folders: state.folders, favorites: state.favorites,
                                                      pinnedTabs: state.pinnedTabs + [pin]), deletions: .init())
            let copy = try #require(session.allTabs.first { $0.webContents === page && $0 !== source })
            let card = try #require(session.prompts.current(for: copy.id))
            #expect(!own.isDecided)
            session.prompts.answer(card.id, with: PromptAnswer(buttonID: "allow"))
            #expect(own.isDecided && !own.isRemoved)
        }
    }

    /// A close the user asks for keeps the tab's download question while its page has not agreed to leave, as one that answers Stay, and a tab whose page agrees ends the download without a refusal.
    @Test func closingATabEndsItsDownloadQuestionWithoutARefusal() throws {
        try withSession { session, window in
            // A page that never answers its leave check.
            let staying = session.openTab(url: URL(string: "https://files.example/")!, in: window.currentSpaceID, select: false)
            let stub = PageStub(engine: .chromium, url: staying.url)
            session.replaceWebContents(of: staying, with: stub)
            staying.webContents(stub, didCommitDocumentAt: staying.url)
            _ = download(from: stub, in: session, personaID: staying.personaID)
            let waiting = download(from: stub, in: session, personaID: staying.personaID)
            let card = try #require(session.prompts.current(for: staying.id))
            session.requestCloseTab(staying)
            #expect(session.prompts.current(for: staying.id)?.id == card.id && !waiting.isDecided)

            // A page that agrees at once.
            let (host, _, _) = try openPopup(in: session, window: window)
            let own = download(from: host.webContents, in: session, personaID: host.personaID)
            #expect(session.prompts.current(for: host.id) != nil)
            session.requestCloseTab(host)
            #expect(!session.allTabs.contains { $0 === host } && own.isDecided && own.isRemoved)
            var gate = host.pageDownloads
            #expect(gate.admit { _ in } != .deny)
        }
    }

    /// A tab that unloads automatically closes the popups that its page opened while it was asked to leave.
    @Test func anAutomaticUnloadClosesTheTabsPopups() throws {
        try withSession { session, window in
            let (host, page, _) = try openPopup(in: session, window: window)
            let other = session.openTab(url: URL(string: "https://news.example/")!, in: window.currentSpaceID, select: false)
            window.selectTab(other.id)
            #expect(session.parkedPopups[host.id] != nil)
            session.unloadKeepingPage(host)
            #expect(session.parkedPopups.isEmpty && page.uiDelegate == nil)
        }
    }

    /// Every path that leaves an internal page for the tab under it shows the tab's waiting popups again: Back, Forward, and an address in the palette.
    @Test(arguments: ["back", "forward", "palette"]) func leavingAnInternalPageShowsTheTabsPopups(path: String) throws {
        try withSession { session, window in
            let (host, _, popup) = try openPopup(in: session, window: window)
            window.showPreview(of: URL(string: "https://docs.example/")!, engine: .chromium, in: host.personaID)
            #expect(session.parkedPopups[host.id]?.first === popup)
            window.showInternalPage(.flags)
            window.closePreview()
            #expect(window.preview == nil && window.internalPage != nil)
            switch path {
            case "back": window.goBack()
            case "forward": window.goForward()
            default:
                window.commandPaletteMode = .editCurrent
                window.submitCommandPalette("https://shop.example/next", bypassSiteRules: true)
            }
            #expect(window.internalPage == nil && window.preview === popup && session.parkedPopups.isEmpty)
        }
    }

    /// A popup whose tab no window shows opens pages in a main window of its tab's space, never in another Persona's window, and with no such window, as a tab of its tab's space without switching any window's space.
    @Test func aWaitingPopupOpensPagesInItsOwnPersona() throws {
        try withSession { session, window in
            let (host, _, popup) = try openPopup(in: session, window: window)
            let hostSpace = try #require(host.spaceID)
            let work = session.addPersona(named: "Work")
            let workSpace = try #require(session.spaces.first { $0.resolvedPersonaID == work.id })
            window.switchToSpace(workSpace.id)
            #expect(window.preview == nil && session.parkedPopups[host.id]?.first === popup)
            #expect(session.window(holding: popup) == nil)
            let second = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: hostSpace, selectedTabID: nil, isSidebarVisible: true), kind: .main)
            second.nsWindow = nil
            #expect(session.window(holding: popup) === second)
            session.windowWillClose(second)

            let receipt = PageStub(engine: .chromium, url: URL(string: "https://pay.example/receipt"))
            popup.openNewTab?(receipt, .newForegroundTab, receipt.url)
            let tab = try #require(session.allTabs.first { $0.webContents === receipt })
            #expect(tab.spaceID == hostSpace && tab.personaID == host.personaID && tab.opener === popup.webContents)
            // The waiting popup that opened it becomes a tab of the same space, so the opener stays open.
            #expect(session.allTabs.contains { $0.webContents === popup.webContents && $0.spaceID == hostSpace } && session.parkedPopups.isEmpty)
            #expect(window.currentSpaceID == workSpace.id && window.selectedTabID != tab.id)
        }
    }

    /// Deleting a Persona closes its tabs' popups as their tabs close: a popup's download question ends without asking on the tab's card.
    @Test func deletingAPersonaEndsItsPopupsQuestionsWithoutAskingTheTab() throws {
        try withSession { session, window in
            let work = session.addPersona(named: "Work")
            let workSpace = try #require(session.spaces.first { $0.resolvedPersonaID == work.id })
            window.switchToSpace(workSpace.id)
            let (host, page, popup) = try openPopup(in: session, window: window)
            #expect(host.personaID == work.id)
            let later = download(from: page, in: session, personaID: host.personaID)
            #expect(session.prompts.current(for: popup.promptID) != nil)
            var askedTab = false
            let watch = session.prompts.$waiting.sink { if $0[host.id] != nil { askedTab = true } }
            session.deletePersona(work.id)
            watch.cancel()
            #expect(!askedTab && later.isDecided && later.isRemoved && window.preview == nil)
        }
    }
}

/// A download that a test's page starts, which the session admits or refuses.
private final class FollowUpDownload: EngineDownloadItem {
    let sourceURL = URL(string: "https://pay.example/receipt.pdf")!
    var requestURL: URL { sourceURL }
    let pageURL: URL? = nil
    let webContents: (any EngineWebContents)?
    var targetPath: URL?
    var state: EngineDownloadState = .inProgress
    var completedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var isDecided = false
    private(set) var isRemoved = false

    init(_ webContents: any EngineWebContents) { self.webContents = webContents }

    func pause() { state = .paused }
    func resume() { state = .inProgress }
    func cancel() { state = .cancelled }
    func remove() { isRemoved = true }
}
