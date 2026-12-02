// Unloading (`docs/bookmarks.md`, Unloading; bookmark rules 4 and 5): tests cover what each way of closing does to each kind of tab. They check the stand-in a pinned tab takes when it closes and the one any tab takes when it unloads on its own. They cover the tab a window selects after a close or unload. They check which tabs unload when no window shows them. They cover the hours setting, reports that keep a tab loaded, an automatic unload's leave-page answer, and Delete Tab's record. Tabs run on `PageStub` and `UnloadedWebContents`, without a session or engine. Regression check 69 covers the session's side of each close. The session keeps a pinned tab in its place in the list without a closed record or Tab Close Log entry.
import Agent
import AppKit
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct TabUnloadingTests {
    private let spaceID = UUID()
    private let personaID = UUID()
    private let folderID = UUID()
    private let home = URL(string: "https://site.example/home")!
    private let elsewhere = URL(string: "https://other.example/page")!
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Every reason a tab closes for: ⌘W and the row's button, the page's `window.close()`, a crashed page, archiving, a tab that only pointed at a file, an extension's `tabs.remove`, a plugin's `closeTab(_:)`, Delete Persona, and sync.
    private let reasons: [TabCloseReason] = [.user, .page, .crash, .archive, .download, .webExtension, .plugin, .persona, .sync]

    /// A tab of the space, or a favorite's tab without `inSpace`. Its page in `engine` shows `url` with `title`.
    private func tab(at url: URL, title: String, pinned: Bool, inSpace: Bool = true, engine: EngineKind = .webKit) -> (tab: Tab, page: PageStub) {
        let page = PageStub(engine: engine, url: url)
        let tab = Tab(id: UUID(), webContents: page, spaceID: inSpace ? spaceID : nil, isPinned: pinned, personaID: personaID)
        page.report(url: url, title: title)
        return (tab, page)
    }

    /// A pinned tab in a folder has the user's name and a saved page at `home`. Its page in `engine` moved to `elsewhere`.
    private func pinnedTabThatLeftHome(engine: EngineKind = .webKit) -> (tab: Tab, page: PageStub) {
        let (tab, page) = tab(at: home, title: "Home", pinned: false, engine: engine)
        tab.isPinned = true
        tab.folderID = folderID
        tab.customTitle = "Mine"
        page.report(url: elsewhere, title: "Other")
        return (tab, page)
    }

    private func candidate(_ kind: UnloadCandidate.Kind, inactiveFor interval: TimeInterval, _ exclusions: Set<UnloadExclusion> = []) -> UnloadCandidate {
        UnloadCandidate(id: UUID(), kind: kind, lastActivatedAt: now.addingTimeInterval(-interval), exclusions: exclusions)
    }

    private func inputMessage(_ value: String, mainFrame: Bool = true, world: String = TabUnloading.inputWorld) -> EnginePageScriptMessage {
        EnginePageScriptMessage(world: world, frameURL: elsewhere, isMainFrame: mainFrame, json: value)
    }

    // MARK: What closing does

    @Test func closingAPinnedTabUnloadsItExceptForPersonaAndSyncDeletions() {
        let (tab, _) = pinnedTabThatLeftHome()
        for reason in reasons {
            #expect(TabCloseAction.of(tab, reason: reason) == (reason == .persona || reason == .sync ? .close(remember: true) : .unload), "\(reason)")
        }
        #expect(TabCloseAction.unload.closedRecord(of: tab) == nil)
    }

    @Test func closingAFavoritesTabEndsItWithoutARecord() {
        let (tab, _) = tab(at: home, title: "Home", pinned: false, inSpace: false)
        for reason in reasons {
            #expect(TabCloseAction.of(tab, reason: reason) == .end, "\(reason)")
        }
        #expect(TabCloseAction.end.closedRecord(of: tab) == nil)
    }

    @Test func closingAnyOtherTabJoinsTheClosedListUnlessItOnlyPointedAtAFile() {
        let (tab, page) = tab(at: elsewhere, title: "Other", pinned: false)
        page.restorableState = Data([7])
        for reason in reasons {
            #expect(TabCloseAction.of(tab, reason: reason) == .close(remember: reason != .download), "\(reason)")
        }
        #expect(TabCloseAction.close(remember: false).closedRecord(of: tab) == nil)
        let record = TabCloseAction.close(remember: true).closedRecord(of: tab)
        #expect(record == SessionSnapshot.TabRecord(id: tab.id, spaceID: spaceID, url: elsewhere, title: "Other", isPinned: false, engine: .webKit, personaID: personaID))
    }

    // MARK: The pinned tab's side of Close

    /// The session's Close on a pinned tab calls `Tab.unloadToSavedPage()` once the tab's windows select other tabs.
    @Test func unloadingToTheSavedPageLeavesThePinnedTabAStandInWithoutState() {
        let (tab, page) = pinnedTabThatLeftHome()
        page.restorableState = Data([1, 2, 3])
        let id = tab.id
        let closed = tab.unloadToSavedPage()
        #expect(closed === page)
        #expect(page.uiDelegate == nil)
        // The same tab keeps its ID, pin, folder, saved page, and name. It stays at its saved page without page state. Loading it again counts as a visit.
        #expect(tab.id == id && tab.isPinned && tab.folderID == folderID && tab.customTitle == "Mine")
        #expect(tab.savedPage == SavedPage(url: home, title: "Home"))
        #expect(!tab.isLoaded)
        #expect(tab.url == home && tab.title == "Home")
        #expect(tab.engineKind == .webKit)
        #expect(tab.webContents.restorableState == nil)
        #expect(tab.recordedURL == nil)
        let record = SessionSnapshot.TabRecord(tab, spaceID: spaceID, lastActivatedAt: now)
        #expect(record.id == id && record.isPinned && record.folderID == folderID && record.url == home && record.state == nil && record.savedPage == tab.savedPage)
        var made: (url: URL?, engine: EngineKind, state: Data?)?
        tab.loadPage { url, engine, state in
            made = (url, engine, state)
            return PageStub(engine: engine, url: url)
        }
        #expect(made?.url == home && made?.engine == .webKit && made?.state == nil)
    }

    @Test func aPinnedTabWithoutASavedPageUnloadsAtItsAddress() {
        let (tab, _) = tab(at: elsewhere, title: "Other", pinned: true)
        tab.savedPage = nil
        _ = tab.unloadToSavedPage()
        #expect(tab.url == elsewhere && tab.title == "Other" && !tab.isLoaded)
    }

    @Test func aDownloadKeepsTheDocumentThatStartedItDuringANavigation() {
        let (tab, page) = tab(at: home, title: "Source", pinned: false)
        let file = URL(string: "https://downloads.example/report.pdf")!
        tab.webContents(page, didCommitDocumentAt: home)
        var downloadOnly: [Bool] = []
        tab.didOpenOnlyDownload = { downloadOnly.append($0) }
        for restored in [false, true] {
            tab.isRestored = restored
            #expect(tab.webContents(page, shouldDownload: file, hasPage: false))
            #expect(!tab.isDownloadOnly && downloadOnly.isEmpty)
        }
    }

    @Test func aDownloadOnlyPinnedTabUnloadsAndDownloadsItsFileWhenOpenedAgain() {
        let file = URL(string: "https://site.example/report.pdf")!
        let record = SessionSnapshot.TabRecord(id: UUID(), spaceID: spaceID, url: file, title: "", isPinned: true, engine: .chromium, personaID: personaID,
                                               savedPage: SavedPage(url: file, title: ""))
        let tab = Tab(id: record.id!, webContents: UnloadedWebContents(record: record, defaultEngine: .webKit), spaceID: spaceID, isPinned: true, personaID: personaID)
        tab.restore(record, folderID: nil)
        var downloads: [Bool] = []
        tab.didOpenOnlyDownload = { downloads.append($0) }
        tab.loadPage { url, engine, _ in PageStub(engine: engine, url: url) }
        // A restored tab does not fetch the file again. It closes as a tab that only pointed at a file.
        #expect(tab.webContents(tab.webContents, shouldDownload: file, hasPage: false) == false)
        #expect(TabCloseAction.of(tab, reason: .download) == .unload)
        _ = tab.unloadToSavedPage()
        #expect(!tab.isRestored && !tab.isLoaded && tab.url == file && tab.isPinned)
        tab.loadPage { url, engine, _ in PageStub(engine: engine, url: url) }
        #expect(tab.webContents(tab.webContents, shouldDownload: file, hasPage: false) == true)
        #expect(downloads == [false, true])
    }

    // MARK: The selection after a close

    /// The tab a window picks among `tabs` after `tab` closes or unloads. Another window shows `shownElsewhere`.
    private func selection(after tab: Tab, among tabs: [Tab], opener: Tab? = nil, splitNeighbor: Tab? = nil, shownElsewhere: [Tab] = []) -> Tab? {
        BrowserSession.tabToSelect(after: tab, opener: opener, splitNeighbor: splitNeighbor, among: tabs, spaceID: spaceID,
                                   isShownInAnotherWindow: { tab in shownElsewhere.contains { $0 === tab } })
    }

    /// A pinned tab of the space without its page, as Close leaves it, at `url`.
    private func unloadedPinnedTab(at url: URL) -> Tab {
        let (tab, _) = tab(at: url, title: "", pinned: true)
        _ = tab.unloadToSavedPage()
        return tab
    }

    @Test func twoPinnedTabsWhoseSavedPagesAreFilesDoNotSelectEachOther() {
        // Unloading the first after its download selects nothing. Selecting the second would download its file, then unload it and return to the first.
        let first = tab(at: URL(string: "https://site.example/a.dmg")!, title: "", pinned: true).tab
        let second = unloadedPinnedTab(at: URL(string: "https://site.example/b.dmg")!)
        #expect(selection(after: first, among: [first, second]) == nil)
        #expect(selection(after: second, among: [first, second]) === first)
    }

    @Test func closingInASpaceOfPinnedTabsSelectsOnlyOneThatHasItsPage() {
        let selected = tab(at: home, title: "Home", pinned: true).tab
        let unloaded = unloadedPinnedTab(at: elsewhere)
        let loaded = tab(at: elsewhere, title: "Other", pinned: true).tab
        #expect(selection(after: selected, among: [selected, unloaded]) == nil)
        #expect(selection(after: selected, among: [selected, unloaded, loaded]) === loaded)
        #expect(selection(after: selected, among: [selected, unloaded, loaded], shownElsewhere: [loaded]) == nil)
    }

    @Test func anOpenTabWithoutItsPageStaysAChoiceBeforePinnedTabs() {
        let selected = tab(at: home, title: "Home", pinned: true).tab
        let pinned = tab(at: elsewhere, title: "Other", pinned: true).tab
        let restored = Tab(id: UUID(), webContents: UnloadedWebContents(url: elsewhere, title: "Other", engine: .webKit, state: nil), spaceID: spaceID, isPinned: false, personaID: personaID)
        let otherSpace = Tab(id: UUID(), webContents: PageStub(engine: .webKit, url: elsewhere), spaceID: UUID(), isPinned: false, personaID: personaID)
        #expect(selection(after: selected, among: [otherSpace, selected, pinned, restored]) === restored)
        #expect(selection(after: selected, among: [otherSpace, selected, pinned]) === pinned)
    }

    @Test func theOpenerAndThenTheSplitNeighborComeFirst() {
        let popup = tab(at: elsewhere, title: "Sign In", pinned: false).tab
        let opener = tab(at: home, title: "Home", pinned: true).tab
        let neighbor = tab(at: elsewhere, title: "Other", pinned: false).tab
        let open = tab(at: elsewhere, title: "Other", pinned: false).tab
        let tabs = [popup, open, neighbor, opener]
        #expect(selection(after: popup, among: tabs, opener: opener, splitNeighbor: neighbor) === opener)
        #expect(selection(after: popup, among: tabs, opener: opener, splitNeighbor: neighbor, shownElsewhere: [opener]) === neighbor)
        #expect(selection(after: popup, among: tabs, splitNeighbor: neighbor) === neighbor)
        #expect(selection(after: popup, among: tabs) === open)
    }

    // MARK: Automatic unloading

    @Test func anAutomaticUnloadKeepsTheAddressTitleIconAndWebKitsPageState() {
        let (tab, page) = pinnedTabThatLeftHome(engine: .webKit)
        let icon = NSImage(size: NSSize(width: 16, height: 16))
        page.favicon = icon
        tab.webContentsDidChangeFavicon(page)
        page.restorableState = Data([4, 5, 6])
        let id = tab.id
        #expect(tab.unloadKeepingPage() === page)
        #expect(!tab.isLoaded && tab.id == id && tab.folderID == folderID)
        #expect(tab.url == elsewhere && tab.title == "Other" && tab.favicon === icon)
        #expect(tab.savedPage == SavedPage(url: home, title: "Home"))
        #expect(tab.webContents.restorableState == Data([4, 5, 6]))
        var made: (url: URL?, engine: EngineKind, state: Data?)?
        tab.loadPage { url, engine, state in
            made = (url, engine, state)
            return PageStub(engine: engine, url: url)
        }
        #expect(made?.url == elsewhere && made?.engine == .webKit && made?.state == Data([4, 5, 6]))
    }

    /// The Chromium adapter keeps no page state. The tab therefore loads its last address without its back list.
    @Test func anAutomaticUnloadOfAChromiumPageKeepsNoState() {
        for inSpace in [true, false] {
            let (tab, _) = tab(at: elsewhere, title: "Other", pinned: false, inSpace: inSpace, engine: .chromium)
            _ = tab.unloadKeepingPage()
            #expect(!tab.isLoaded && tab.url == elsewhere && tab.title == "Other" && tab.engineKind == .chromium)
            var made: (url: URL?, state: Data?)?
            tab.loadPage { url, engine, state in
                made = (url, state)
                return PageStub(engine: engine, url: url)
            }
            #expect(made?.url == elsewhere && made?.state == nil)
        }
    }

    @Test func theArchiveTimerUnloadsPinnedTabsAndFavoritesAfterTheHours() {
        let pinned = candidate(.pinned, inactiveFor: 13 * 3600)
        let favorite = candidate(.favorite, inactiveFor: 12 * 3600)
        let open = candidate(.open, inactiveFor: 30 * 3600)
        let recent = candidate(.pinned, inactiveFor: 11 * 3600)
        let candidates = [pinned, favorite, open, recent]
        #expect(TabUnloading.tabsToUnload(candidates, now: now, after: 12, pressure: nil) == [pinned.id, favorite.id])
        #expect(TabUnloading.tabsToUnload(candidates, now: now, after: 1, pressure: nil) == [pinned.id, favorite.id, recent.id])
        #expect(TabUnloading.tabsToUnload(candidates, now: now, after: 0, pressure: nil).isEmpty)
    }

    @Test func memoryPressureUnloadsEveryTabThatNoWindowShows() {
        let pinned = candidate(.pinned, inactiveFor: 31 * 60)
        let open = candidate(.open, inactiveFor: 30 * 60)
        let recentOpen = candidate(.open, inactiveFor: 29 * 60)
        let favorite = candidate(.favorite, inactiveFor: 2 * 3600)
        let justLeft = candidate(.pinned, inactiveFor: 0)
        let candidates = [pinned, open, recentOpen, favorite, justLeft]
        #expect(TabUnloading.tabsToUnload(candidates, now: now, after: 12, pressure: .warning) == [pinned.id, open.id, favorite.id])
        #expect(TabUnloading.tabsToUnload(candidates, now: now, after: 12, pressure: .critical) == candidates.map(\.id))
        // With automatic unloading off, memory pressure unloads nothing either.
        #expect(TabUnloading.tabsToUnload(candidates, now: now, after: 0, pressure: .critical).isEmpty)
    }

    @Test(arguments: UnloadExclusion.allCases)
    func anExclusionKeepsATabLoaded(_ exclusion: UnloadExclusion) {
        let kept = candidate(.pinned, inactiveFor: 48 * 3600, [exclusion])
        let other = candidate(.open, inactiveFor: 48 * 3600)
        for pressure in [nil, UnloadPressure.warning, .critical] {
            #expect(!TabUnloading.tabsToUnload([kept, other], now: now, after: 12, pressure: pressure).contains(kept.id))
        }
        #expect(TabUnloading.tabsToUnload([kept, other], now: now, after: 12, pressure: .critical) == [other.id])
    }

    @Test func theUnloadSettingReadsItsHoursAndDefaultsToTwelve() throws {
        #expect(TabUnloading.unloadAfterHoursKey == "ARCHUnloadAfterHours")
        // The test empties its own domain at the start and end. macOS keeps an empty file for a removed domain. The name therefore stays the same on every run in a checkout.
        let name = "test.arch.tab-unloading.\(checkoutID)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(TabUnloading.unloadAfterHours(in: defaults) == 12)
        defaults.set(5, forKey: TabUnloading.unloadAfterHoursKey)
        #expect(TabUnloading.unloadAfterHours(in: defaults) == 5)
        defaults.set(0, forKey: TabUnloading.unloadAfterHoursKey)
        #expect(TabUnloading.unloadAfterHours(in: defaults) == 0)
        defaults.set(-3, forKey: TabUnloading.unloadAfterHoursKey)
        #expect(TabUnloading.unloadAfterHours(in: defaults) == 0)
    }

    // MARK: What keeps a tab loaded

    @Test func backgroundDraftAndMediaSurviveTimedArchivingAndImmediateRelaunch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        func openBackgroundPage() -> (Tab, PageStub) {
            let page = PageStub(engine: .webKit, url: home)
            let tab = session.adopt(page, spaceID: space.id, personaID: space.resolvedPersonaID, pinned: false, select: false)
            tab.lastActivatedAt = .distantPast
            return (tab, page)
        }
        let (draft, page) = openBackgroundPage()
        draft.webContents(page, didReceive: inputMessage("\"typed\"", mainFrame: false)) { _ in }
        let (capture, cameraPage) = openBackgroundPage()
        cameraPage.isCapturingMedia = true
        let (radio, audioPage) = openBackgroundPage()
        audioPage.isAudible = true
        radio.webContentsDidChangeAudibleState(audioPage)
        let (movie, videoPage) = openBackgroundPage()
        videoPage.isInPictureInPicture = true
        let (idle, _) = openBackgroundPage()
        let (unloaded, _) = openBackgroundPage()
        _ = unloaded.unloadKeepingPage()

        // A quit before the timer runs must preserve the active pages in the restored sidebar.
        try session.saveNow().get()
        let restored = try BrowserSession(testRegistry: registry, directory: directory)
        let active = Set([draft.id, capture.id, radio.id, movie.id])
        #expect(Set(restored.tabs.map(\.id)) == active)
        session.archiveInactiveTabs()
        #expect(Set(session.tabs.map(\.id)) == active)
        #expect(!session.tabs.contains { $0 === idle || $0 === unloaded })
        #expect(draft.hasTypedInput && capture.webContents.isCapturingMedia)
        #expect(draft.lastActivatedAt > .distantPast && capture.lastActivatedAt > .distantPast)

        // Once the activity ends, these same tabs become eligible after the next idle period.
        draft.webContents(page, didReceive: inputMessage("\"start\"")) { _ in }
        cameraPage.isCapturingMedia = false
        audioPage.isAudible = false
        radio.webContentsDidChangeAudibleState(audioPage)
        videoPage.isInPictureInPicture = false
        session.tabs.forEach { $0.lastActivatedAt = .distantPast }
        session.archiveInactiveTabs()
        #expect(session.tabs.isEmpty)
    }

    @Test func theInputScriptRunsFirstInEveryFrameInAWorldOfItsOwn() {
        let script = TabUnloading.inputScript
        #expect(script.world == "arch.unloading")
        #expect(script.injectionTime == .documentStart && !script.mainFrameOnly)
        let plugin = EnginePageScript(world: "ARCHPlugin.sample", source: "() => {}", injectionTime: .documentEnd, mainFrameOnly: true)
        #expect(TabUnloading.pageScripts(withPluginScripts: [plugin]) == [script, AgentPageScripts.targetCheck, plugin])
        #expect(TabUnloading.pageScripts(withPluginScripts: []) == [script, AgentPageScripts.targetCheck])
        // Agent tabs use the same dormant check as user tabs.
        #expect(TabUnloading.pageScripts(withPluginScripts: [plugin], inAgentTab: true) == [script, AgentPageScripts.targetCheck, plugin])
    }

    @Test func theInputScriptsMessagesReadAsEvents() {
        #expect(TabUnloading.InputEvent(inputMessage("\"start\"")) == .start)
        #expect(TabUnloading.InputEvent(inputMessage("\"typed\"")) == .typed)
        #expect(TabUnloading.InputEvent(inputMessage("\"typed\"", mainFrame: false)) == .typed)
        // Only the main frame starts a document over. Other values and worlds produce no events.
        #expect(TabUnloading.InputEvent(inputMessage("\"start\"", mainFrame: false)) == nil)
        #expect(TabUnloading.InputEvent(inputMessage("\"other\"")) == nil)
        #expect(TabUnloading.InputEvent(inputMessage("{\"typed\": true}")) == nil)
        #expect(TabUnloading.InputEvent(inputMessage("\"typed\"", world: "ARCHPlugin.sample")) == nil)
    }

    @Test func typedTextTurnsOnWithTypedAndOffWithANewDocument() {
        let (tab, page) = tab(at: elsewhere, title: "Draft", pinned: true)
        var forwarded: [String] = []
        tab.receivePageScriptMessage = { message, reply in
            forwarded.append(message.world)
            reply(nil)
        }
        var replies = 0
        let deliver = { (message: EnginePageScriptMessage, webContents: any EngineWebContents) in
            tab.webContents(webContents, didReceive: message) { _ in replies += 1 }
        }
        deliver(inputMessage("\"start\""), page)
        #expect(!tab.hasTypedInput)
        deliver(inputMessage("\"typed\"", mainFrame: false), page)
        #expect(tab.hasTypedInput)
        // A frame's document starts nothing over. The main frame's next document does.
        deliver(inputMessage("\"start\"", mainFrame: false), page)
        #expect(tab.hasTypedInput)
        // A main document's commit clears it before the frames of a page from the back-forward cache report again.
        tab.webContents(page, didCommitDocumentAt: elsewhere)
        #expect(!tab.hasTypedInput)
        deliver(inputMessage("\"typed\"", mainFrame: false), page)
        #expect(tab.hasTypedInput)
        deliver(inputMessage("\"start\""), page)
        #expect(!tab.hasTypedInput)
        // A page that no longer reports to the tab changes nothing. The plugins never see the app's world.
        deliver(inputMessage("\"typed\""), PageStub(engine: .webKit, url: elsewhere))
        #expect(!tab.hasTypedInput)
        deliver(inputMessage("\"typed\""), page)
        deliver(inputMessage("\"hello\"", world: "ARCHPlugin.sample"), page)
        #expect(forwarded == ["ARCHPlugin.sample"])
        #expect(replies == 8)
        // Another web contents starts without typed text.
        #expect(tab.hasTypedInput)
        _ = tab.unloadKeepingPage()
        #expect(!tab.hasTypedInput)
    }

    @Test func anAutomaticUnloadAnswersTheLeavePageQuestionWithStay() {
        let (tab, page) = tab(at: elsewhere, title: "Draft", pinned: true)
        var selections = 0
        tab.requestSelection = { selections += 1 }
        tab.answersBeforeUnloadWithStay = true
        var answer: Bool?
        tab.webContents(page, runBeforeUnloadPanel: "Leave?") { answer = $0 }
        #expect(answer == false)
        #expect(selections == 0)
        // Another web contents ends the automatic unload's question.
        _ = tab.unloadKeepingPage()
        #expect(!tab.answersBeforeUnloadWithStay)
    }

    // MARK: Delete Tab

    @Test func deleteTabsRecordReopensPinnedInItsFolderWithItsSavedPage() {
        let (tab, page) = pinnedTabThatLeftHome()
        page.restorableState = Data([9])
        let record = TabCloseAction.close(remember: true).closedRecord(of: tab)
        #expect(record?.isPinned == true && record?.folderID == folderID && record?.url == elsewhere && record?.customTitle == "Mine")
        #expect(record?.savedPage == SavedPage(url: home, title: "Home"))
        #expect(record?.state == nil && record?.lastActivatedAt == nil)
        guard let record else { return }
        #expect(record.repairingSavedPage() == record)
        // ⌘Z reopens it under its ID, pinned, at its last address, with its saved page and folder.
        let reopenedPage = PageStub(engine: record.engine ?? .webKit, url: record.url)
        let reopened = Tab(id: record.id!, webContents: reopenedPage, spaceID: record.spaceID, isPinned: record.isPinned, personaID: personaID)
        reopened.reopen(record, folderID: record.folderID)
        reopenedPage.report(url: elsewhere, title: "Other")
        #expect(reopened.id == tab.id && reopened.isPinned && reopened.folderID == folderID && reopened.customTitle == "Mine")
        #expect(reopened.savedPage == SavedPage(url: home, title: "Home"))
        #expect(reopened.isOffSavedPage)
    }
}

/// A hash of this file's path forms part of the defaults name. It stays the same on every run in a checkout. It differs between checkouts, keeping concurrent runs in two checkouts apart. SwiftPM runs one command at a time in a checkout's build folder.
private let checkoutID = String(#filePath.utf8.reduce(UInt64(14_695_981_039_346_656_037)) { ($0 ^ UInt64($1)) &* 1_099_511_628_211 }, radix: 36)
