// Agent tabs in the browser (docs/agents.md, In the browser ▸ Agent folders; Rules): a tab belongs to an agent while an agent folder holds it. `session.json` omits agent folders and their tabs, so an unkept agent tab is gone after a relaunch. It never writes a folder's `agentSessionID`. An agent tab records no visits. Closing one adds it to neither the closed list nor the tab close log. It does not count for ⌘Z. An agent folder goes once its last tab leaves. Keep Tabs makes the folder and its tabs the user's. An agent tab denies permission requests without asking (P8). It dismisses alerts (P10). It refuses downloads (P6) and other apps (P11). It hands every file chooser to the agents' service before any panel. It ends the chooser with no file when its page moves on, its engine changes, its tab closes, or Arch quits (P7). It asks the agent monitor about each navigation, which the mode and P13 decide.
import AppKit
import Combine
import Agent
import ARCHEngine
import Extensions
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct AgentTabTests {
    private let space = Space(name: "Personal", personaID: Persona.defaultID)
    private let owner = UUID()

    /// The session's folders. Tabs read their owner from these folders, as the session's tabs do.
    private final class Folders {
        var folders: [TabFolder] = []
    }

    private func tab(in folder: TabFolder?, folders: Folders, url: URL? = URL(string: "https://example.org/start")) -> (Tab, PageDouble) {
        let page = PageDouble(url: url)
        let tab = Tab(id: UUID(), webContents: page, spaceID: space.id, isPinned: false, personaID: Persona.defaultID)
        tab.folderID = folder?.id
        tab.agentOwnerOfFolder = { [folders] id in folders.folders.first { $0.id == id }?.agentSessionID }
        return (tab, page)
    }

    @Test func oneClientGetsASeparateFolderInEachAllowedSpace() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchAgentSpaces-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let first = try #require(session.spaces.first)
        let second = session.makeSpace(in: first.resolvedPersonaID, named: "Research")
        let otherPersona = session.addPersona(named: "Work")
        let third = try #require(session.spaces(in: otherPersona.id).first)
        let address = try #require(URL(string: "https://fixture.invalid/task"))
        let tabs = try [first, second, third].map { space in
            try #require(session.openAgentTab(url: address, engine: .webKit, owner: owner, folderName: "Client", in: space.id))
        }
        #expect(tabs.map(\.spaceID) == [first.id, second.id, third.id])
        #expect(tabs.map(\.personaID) == [first.resolvedPersonaID, first.resolvedPersonaID, otherPersona.id])
        #expect(Set(tabs.compactMap(\.folderID)).count == 3)
        let repeated = try #require(session.openAgentTab(url: address, engine: .webKit, owner: owner, folderName: "Client", in: second.id))
        #expect(repeated.folderID == tabs[1].folderID)
    }

    @Test func agentFoldersAndTheirTabsStayOutOfSessionJSONAndAreGoneAfterARelaunch() throws {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "claude \u{00B7} Terminal", isPinned: false, agentSessionID: owner)
        let userFolder = TabFolder(spaceID: space.id, name: "Reading", isPinned: false)
        folders.folders = [userFolder, agentFolder]
        let (agentTab, _) = tab(in: agentFolder, folders: folders)
        let (userTab, _) = tab(in: userFolder, folders: folders)
        let (looseTab, _) = tab(in: nil, folders: folders)
        #expect(agentTab.agentOwnerID == owner && userTab.agentOwnerID == nil && looseTab.agentOwnerID == nil)

        let kept = SessionSnapshot.keptSidebar(tabs: [agentTab, userTab, looseTab], folders: folders.folders)
        #expect(kept.tabs.map(\.id) == [userTab.id, looseTab.id])
        #expect(kept.folders.map(\.id) == [userFolder.id])

        // The saved file has neither. A relaunch reopens only the user's tabs.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchAgentTabTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(directory: directory, seal: .fixture)
        store.saveNow(SessionSnapshot(version: SessionSnapshot.currentVersion, personas: [Persona(id: Persona.defaultID, name: "Default")], spaces: [space], currentSpaceID: space.id, favorites: [],
                                      tabs: kept.tabs.map { SessionSnapshot.TabRecord($0, spaceID: space.id, lastActivatedAt: Date()) }, folders: kept.folders))
        let file = try String(contentsOf: store.fileURL, encoding: .utf8)
        #expect(!file.contains(agentTab.id.uuidString) && !file.contains(agentFolder.id.uuidString) && !file.contains("claude"))
        let reopened = try #require(store.load())
        #expect(reopened.tabs.map(\.id) == [userTab.id, looseTab.id])
        #expect(reopened.folders?.map(\.id) == [userFolder.id])

        // Encoding omits a folder's agent. A folder loaded from a file therefore belongs to the user.
        let decoded = try JSONDecoder().decode(TabFolder.self, from: JSONEncoder().encode(agentFolder))
        #expect(decoded.id == agentFolder.id && decoded.agentSessionID == nil)
        #expect(!String(decoding: try JSONEncoder().encode(agentFolder), as: UTF8.self).contains("agentSessionID"))
    }

    @Test func keepTabsMakesTheFolderAndItsTabsTheUsers() {
        let folders = Folders()
        var agentFolder = TabFolder(spaceID: space.id, name: "claude \u{00B7} Terminal", isPinned: false, agentSessionID: owner)
        folders.folders = [agentFolder]
        let (agentTab, page) = tab(in: agentFolder, folders: folders)
        var visits: [URL] = []
        agentTab.recordVisit = { url, _ in visits.append(url) }
        page.load(URL(string: "https://example.org/agent-page")!, in: agentTab)
        #expect(visits.isEmpty)

        agentFolder.agentSessionID = nil
        folders.folders = [agentFolder]
        #expect(agentTab.agentOwnerID == nil)
        #expect(SessionSnapshot.keptSidebar(tabs: [agentTab], folders: folders.folders).tabs.map(\.id) == [agentTab.id])
        page.load(URL(string: "https://example.org/kept-page")!, in: agentTab)
        #expect(visits == [URL(string: "https://example.org/kept-page")!])
        #expect(TabCloseAction.of(agentTab, reason: .user).closedRecord(of: agentTab)?.id == agentTab.id)
    }

    @Test func anAgentTabRecordsNoVisitsAndClosesWithoutARecord() {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "agent", isPinned: false, agentSessionID: owner)
        folders.folders = [agentFolder]
        let (agentTab, agentPage) = tab(in: agentFolder, folders: folders)
        let (userTab, userPage) = tab(in: nil, folders: folders)
        var visits: [URL] = []
        agentTab.recordVisit = { url, _ in visits.append(url) }
        userTab.recordVisit = { url, _ in visits.append(url) }
        agentPage.load(URL(string: "https://example.org/agent")!, in: agentTab)
        userPage.load(URL(string: "https://example.org/user")!, in: userTab)
        #expect(visits == [URL(string: "https://example.org/user")!])

        let reasons: [TabCloseReason] = [.user, .page, .crash, .archive, .download, .webExtension, .persona]
        for reason in reasons {
            let action = TabCloseAction.of(agentTab, reason: reason)
            #expect(action == .forget)
            #expect(action.closedRecord(of: agentTab) == nil)
        }
        #expect(TabCloseAction.of(userTab, reason: .user).closedRecord(of: userTab)?.id == userTab.id)
    }

    @Test func anAgentFolderGoesOnceItsLastTabLeavesIt() {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "claude \u{00B7} Terminal", isPinned: false, agentSessionID: owner)
        let userFolder = TabFolder(spaceID: space.id, name: "Reading", isPinned: false)
        folders.folders = [agentFolder, userFolder]
        let (first, _) = tab(in: agentFolder, folders: folders)
        let (second, _) = tab(in: agentFolder, folders: folders)
        #expect(BrowserSession.emptyAgentFolderIDs(in: folders.folders, tabs: [first, second]).isEmpty)
        // The user drags one tab out, then moves the other into their own folder. The agent folder is then empty. An empty folder of the user's stays.
        var tree = FolderTree(folders: folders.folders, tabs: [first, second])
        tree.moveTabOut(first)
        #expect(BrowserSession.emptyAgentFolderIDs(in: folders.folders, tabs: [first, second]).isEmpty)
        second.folderID = userFolder.id
        #expect(first.agentOwnerID == nil && second.agentOwnerID == nil)
        #expect(BrowserSession.emptyAgentFolderIDs(in: folders.folders, tabs: [first, second]) == [agentFolder.id])
        #expect(BrowserSession.emptyAgentFolderIDs(in: folders.folders, tabs: []) == [agentFolder.id])
        var child = userFolder
        child.parentID = agentFolder.id
        #expect(BrowserSession.emptyAgentFolderIDs(in: [agentFolder, child], tabs: []).isEmpty)
    }

    @Test func userTabChoicesBelongToTheirPersonaAndReportWhetherTheDocumentIsLoaded() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchTabRequest-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let host = BrowserAgentHost(session: session)
        let home = try #require(session.spaces.first)
        let work = session.addPersona(named: "Work")
        let otherSpace = try #require(session.spaces(in: work.id).first)
        let url = try #require(URL(string: "https://fixture.invalid/report"))
        let ordinary = session.openTab(url: url, in: home.id, select: false)
        let pinned = session.openTab(url: url, in: home.id, pinned: true, select: false)
        let elsewhere = session.openTab(url: url, in: otherSpace.id, select: false)
        _ = try #require(host.openAgentTab(at: url, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: home.id, folderName: "Task")))
        #expect(session.closeTab(pinned))

        let homeChoices = host.userTabs(in: home.resolvedPersonaID)
        #expect(Set(homeChoices.map(\.id)) == [ordinary.id, pinned.id])
        #expect(homeChoices.filter(\.isLoaded).map(\.id) == [ordinary.id])
        #expect(host.userTabs(in: work.id).map(\.id) == [elsewhere.id])
    }

    @Test func userTabEventsNameTheDocumentThatCommittedOrClosed() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchSourceTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let host = BrowserAgentHost(session: session)
        let space = try #require(session.spaces.first)
        let address = URL(string: "https://example.org/source")!
        let source = session.openTab(url: address, in: space.id, pinned: true, select: false, engine: .webKit)
        let other = session.openTab(url: address, in: space.id, select: false, engine: .webKit)
        var ended: [UUID: [UUID]] = [:]
        host.userDocumentDidEnd = { tab, document in ended[tab, default: []].append(document) }

        var addresses: [UUID] = []
        host.userTabAddressDidChange = { addresses.append($0) }
        let page = try #require(source.webContents as? PageDouble)
        let initial = source.documentID
        let changed = address.appendingPathComponent("next")
        page.load(changed, in: source)
        source.webContentsDidChangeURL(page)
        page.load(address, in: source)
        #expect(addresses == [source.id, source.id] && source.documentID == initial && ended.isEmpty)
        source.webContents(source.webContents, didCommitDocumentAt: address)
        let reloaded = source.documentID
        #expect(reloaded != initial && ended[source.id] == [initial])
        let closed = other.documentID
        #expect(session.closeTab(other))
        #expect(ended[other.id] == [closed] && ended[source.id] == [initial])
        #expect(session.closeTab(source))
        #expect(!source.isLoaded && ended[source.id] == [initial, reloaded])
    }

    /// Every tab runs a dormant target check, including user tabs and tabs the user keeps from an agent. Access is checked by the tool host before any input.
    @Test func userAndAgentTabsRunTheTargetCheckAndGiveTheirTrustedInput() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchAgentInputTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let host = BrowserAgentHost(session: session)
        let space = try #require(session.spaces.first)
        let info = try #require(host.openAgentTab(at: URL(string: "https://example.org/form")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let agentPage = try #require(session.tabs.first { $0.id == info.id }?.webContents as? PageDouble)
        // A page without user style sheets takes Arch's engine defaults as a page script after the app's own.
        let appScripts = { (page: PageDouble) in [TabUnloading.inputScript, AgentPageScripts.targetCheck, WebStore.pageScript, InternalPageBridge.pageScript] + [EngineDefaultStyles.pageScript(for: page)].compactMap { $0 } }
        #expect(agentPage.pageScripts == appScripts(agentPage))
        #expect(host.trustedInput(of: info.id) == nil)
        agentPage.input = InputDouble()
        agentPage.zoomFactor = 1.5
        let input = try #require(host.trustedInput(of: info.id))
        #expect(input.input === agentPage.input && input.zoomFactor == 1.5)
        let userTab = session.openTab(url: URL(string: "https://example.org/mine"), in: space.id, select: false)
        let userPage = try #require(userTab.webContents as? PageDouble)
        userPage.input = InputDouble()
        #expect(userPage.pageScripts == appScripts(userPage) && host.trustedInput(of: userTab.id)?.input === userPage.input)
        session.keepTabs(ofFolder: try #require(session.tabs.first { $0.id == info.id }?.folderID))
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        #expect(agentPage.pageScripts == appScripts(agentPage) && host.trustedInput(of: info.id)?.input === agentPage.input)
    }

    /// P7 through the session: an agent tab's chooser queues no panel among the tab's prompts. It reaches the agents' service first through `BrowserAgentHost`, naming who asks as Arch's panel does. The page gets no file on the service's denial, a new document, quitting, an engine change, or the tab's close. It also gets no file in a session without the service's callback. The user's own tab still queues Arch's panel.
    @Test func anAgentTabsFileChooserReachesTheServiceBeforeAnyPanelAndEndsWithItsPage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchAgentChooserTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let host = BrowserAgentHost(session: session)
        let space = try #require(session.spaces.first)
        let info = try #require(host.openAgentTab(at: URL(string: "https://example.org/upload")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let tab = try #require(session.tabs.first { $0.id == info.id })
        let request = EngineFileChooserRequest(mode: .openFiles, acceptedTypes: [".pdf"], origin: URL(string: "https://upload.example/frame"), pageOrigin: URL(string: "https://example.org/upload"))
        var replies: [[URL]?] = []

        // Without the service's callback, the page gets no file.
        tab.webContents(tab.webContents, runFileChooser: request) { replies.append($0) }
        #expect(replies == [nil] && !session.prompts.hasPrompt(for: tab.id))
        // The service gets the chooser before any panel. The chooser names who asks as Arch's panel does. Nothing waits among the tab's prompts.
        var handed: [(owner: UUID, tab: UUID, chooser: AgentFileChooser)] = []
        host.agentTabChoosesFiles = { handed.append(($0, $1, $2)) }
        tab.webContents(tab.webContents, runFileChooser: request) { replies.append($0) }
        let first = try #require(handed.last)
        #expect(first.owner == owner && first.tab == tab.id && first.chooser.request == request)
        #expect(first.chooser.asker == "\u{201C}upload.example\u{201D} in \u{201C}example.org\u{201D}")
        #expect(replies == [nil] && !session.prompts.hasPrompt(for: tab.id) && !first.chooser.hasEnded)
        first.chooser.deny()
        #expect(replies == [nil, nil])
        // A new document or quitting ends a waiting chooser with no file.
        tab.webContents(tab.webContents, runFileChooser: request) { replies.append($0) }
        let waiting = try #require(handed.last?.chooser)
        tab.webContents(tab.webContents, didCommitDocumentAt: URL(string: "https://example.org/next"))
        #expect(waiting.hasEnded && replies == [nil, nil, nil])
        tab.webContents(tab.webContents, runFileChooser: request) { replies.append($0) }
        let quitting = try #require(handed.last?.chooser)
        session.isQuitting = true
        #expect(quitting.hasEnded && replies == [nil, nil, nil, nil])
        session.isQuitting = false
        // Changing the tab's engine ends a waiting chooser.
        registry.register(SessionTestEngine(kind: .chromium))
        _ = session.runtime(for: .chromium, in: space.resolvedPersonaID)
        tab.webContents(tab.webContents, runFileChooser: request) { replies.append($0) }
        let switching = try #require(handed.last?.chooser)
        session.switchEngine(of: tab, to: .chromium)
        #expect(tab.engineKind == .chromium && switching.hasEnded && replies == [nil, nil, nil, nil, nil])
        // Closing the tab ends a waiting chooser. Its late answer reaches no page.
        tab.webContents(tab.webContents, runFileChooser: request) { replies.append($0) }
        let closing = try #require(handed.last?.chooser)
        host.closeAgentTab(tab.id)
        #expect(closing.hasEnded && replies == [nil, nil, nil, nil, nil, nil])
        closing.deny()
        #expect(replies.count == 6 && handed.count == 5)
        // The user's own tab queues Arch's panel among its prompts. It asks no service.
        let userTab = session.openTab(url: URL(string: "https://example.org/mine")!, in: space.id, select: false)
        userTab.webContents(userTab.webContents, runFileChooser: request) { _ in }
        #expect(session.prompts.hasPrompt(for: userTab.id) && handed.count == 5)
        session.prompts.dismiss(tabID: userTab.id)
    }

    @Test func sessionProtectsAgentTabsUntilTakeoverOrClose() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchAgentSessionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let host = BrowserAgentHost(session: session)
        let persona = session.addPersona(named: "Temporary")
        let space = try #require(session.spaces(in: persona.id).first)
        let ownership = AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")
        let address = URL(string: "https://example.org/task")!
        var events: [UUID: [AgentTabReport]] = [:]
        host.agentTabDidReport = { _, tab, report in events[tab, default: []].append(report) }
        func open() throws -> Tab {
            let info = try #require(host.openAgentTab(at: address, engine: .webKit, for: ownership))
            return try #require(session.tabs.first { $0.id == info.id })
        }

        var ownersAtPublication: [UUID?] = []
        let observer = session.$tabs.dropFirst().sink { tabs in
            ownersAtPublication.append(contentsOf: tabs.map(\.agentOwnerID))
        }
        let agent = try open()
        observer.cancel()
        #expect(ownersAtPublication == [owner])
        let folderID = try #require(agent.folderID)
        #expect(session.unloadCandidate(agent)?.exclusions.contains(.agent) == true)
        #expect(!session.canMoveFolder(folderID, toSpace: session.spaces[0].id))
        let copy = try #require(session.duplicateTab(agent))
        #expect(copy.folderID == nil && copy.agentOwnerID == nil)
        session.moveTab(copy.id, toFolder: folderID)
        session.moveTab(copy.id, to: agent)
        #expect(copy.folderID == nil)
        // The copy only pointed at a download. Its log entry belongs to it. The session keeps no closed record.
        session.closeTab(copy, reason: .download)
        #expect(session.closeLog.entries.map(\.reason) == [.download])
        #expect(session.closeTab(agent))
        #expect(!session.hasClosedTabs && session.undoableCloseCount == 0)
        #expect(session.closeLog.entries.map(\.reason) == [.download])
        #expect(events[agent.id] == [.closed])
        #expect(!session.folders.contains { $0.id == folderID })

        let moved = try open()
        let oldFolder = moved.folderID
        session.moveOutOfFolder(moved)
        #expect(moved.agentOwnerID == nil && !session.folders.contains { $0.id == oldFolder })
        #expect(session.unloadCandidate(moved)?.exclusions.contains(.agent) == false)
        // A takeover followed immediately by a user close delivers one takeover event.
        session.requestCloseTab(moved)
        #expect(session.hasClosedTabs && session.undoableCloseCount == 1)

        let pinned = try open()
        session.togglePinned(pinned)
        #expect(pinned.agentOwnerID == nil && pinned.folderID == nil && pinned.isPinned)
        let kept = try open()
        let keptFolder = try #require(kept.folderID)
        session.keepTabs(ofFolder: keptFolder)
        #expect(kept.agentOwnerID == nil && kept.folderID == keptFolder)
        let released = try open()
        let deletedFolder = try #require(released.folderID)
        session.deleteFolder(deletedFolder)
        #expect(released.agentOwnerID == nil && released.folderID == nil)
        let deleted = try open()
        session.requestCloseTab(deleted)
        #expect(session.undoableCloseCount == 0)
        #expect(events[deleted.id] == [.closed])

        let temporary = try open()
        let silent = try open()
        host.closeAgentTab(silent.id)
        #expect(events[silent.id] == nil)
        session.deletePersona(persona.id)
        #expect(events[temporary.id] == [.closed])
        #expect(session.tabs.isEmpty && session.folders.isEmpty)
        #expect(session.closeLog.entries.filter { $0.reason == .persona }.count == 3)
        session.saveNow()
        let restored = try #require(SessionStore(directory: directory, seal: .fixture).load())
        #expect(Set(restored.closedTabs?.compactMap(\.id) ?? []) == [moved.id, pinned.id, kept.id, released.id])

        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        for tab in [moved, pinned, kept, released] {
            #expect(events[tab.id] == [.takenOver])
        }
    }

    @Test func anAgentTabAppliesItsRulesAndReportsThem() {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "agent", isPinned: false, agentSessionID: owner)
        folders.folders = [agentFolder]
        let (agentTab, page) = tab(in: agentFolder, folders: folders)
        let monitor = MonitorDouble()
        agentTab.agentMonitor = monitor
        var asked = 0
        agentTab.requestPermission = { _, completion in
            asked += 1
            completion(true)
        }
        var cards = 0
        agentTab.presentPrompt = { _, completion in
            cards += 1
            completion(.answered(PromptAnswer(buttonID: "ok")))
        }

        // P8: the session denies without asking. Its denial leaves the profile's kept answers unchanged.
        var denied = 0
        agentTab.denyPermission = { _, completion in
            denied += 1
            completion(false)
        }
        var granted: Bool?
        agentTab.webContents(page, requestPermission: EnginePermissionRequest(origin: URL(string: "https://example.org")!, types: [.camera]), completion: { granted = $0 })
        #expect(granted == false && asked == 0 && denied == 1)
        // An agent tab never asks to be shown, as an opener's focus() on its popup would.
        var activations = 0
        agentTab.requestActivation = { activations += 1 }
        agentTab.webContentsDidRequestActivation(page)
        #expect(activations == 0)
        // P10: the tab dismisses an alert without a card. P9: a confirm waits for the user on a card.
        var dismissed = false
        // Each report names the frame's origin. The tool host uses it to keep another site's text from the agent.
        let frame = URL(string: "https://widgets.example.net")!
        agentTab.webContents(page, runJavaScriptAlert: "Hello", frameOrigin: frame, completion: { dismissed = true })
        #expect(dismissed && cards == 0)
        var confirmed: Bool?
        agentTab.webContents(page, runJavaScriptConfirm: "Sure?", frameOrigin: nil, completion: { confirmed = $0 })
        #expect(confirmed == true && cards == 1)
        // P6 and P11: a download the user has not allowed stops and waits for a card. A link to another app does the same. A download the user allowed goes ahead.
        #expect(!agentTab.webContents(page, shouldDownload: URL(string: "https://example.org/file.zip")!, hasPage: true))
        agentTab.webContents(page, openExternally: URL(string: "mailto:someone@example.org")!, isUserInitiated: true)
        monitor.allowedDownloads = [URL(string: "https://example.org/allowed.zip")!]
        #expect(agentTab.webContents(page, shouldDownload: URL(string: "https://example.org/allowed.zip")!, hasPage: true))
        // The monitor decides each navigation.
        monitor.allows = false
        #expect(agentTab.webContents(page, decidePolicyFor: EngineNavigationAction(url: URL(string: "https://excluded.example/")!, disposition: .currentTab, isUserInitiated: false)) == .cancel)
        monitor.allows = true
        #expect(agentTab.webContents(page, decidePolicyFor: EngineNavigationAction(url: URL(string: "https://example.org/next")!, disposition: .currentTab, isUserInitiated: true)) == .allow)
        // The tab asks about a server redirect as a navigation hop (P13). It asks about a window the page opens elsewhere as a popup, never as a hop.
        #expect(agentTab.webContents(page, decidePolicyFor: EngineNavigationAction(url: URL(string: "https://example.org/hop")!, disposition: .currentTab, isUserInitiated: false, isRedirect: true)) == .allow)
        _ = agentTab.webContents(page, decidePolicyFor: EngineNavigationAction(url: URL(string: "https://example.org/window")!, disposition: .newWindow, isUserInitiated: false, isRedirect: true))
        #expect(monitor.asked == ["https://excluded.example/", "https://example.org/next", "https://example.org/hop", "https://example.org/window"].map { URL(string: $0)! })
        #expect(monitor.kinds == [.navigation, .navigation, .redirect, .popup])
        #expect(monitor.reports == [.permissionDenied([.camera]), .alertDismissed(message: "Hello", frame: frame), .dialogWaiting(.confirm, message: "Sure?"),
                                    .downloadAsked(URL(string: "https://example.org/file.zip")!), .externalAppAsked(URL(string: "mailto:someone@example.org")!),
                                    .downloadStarted(URL(string: "https://example.org/allowed.zip")!)])
        #expect(monitor.owners == Set([owner]))
        // P7: the tab hands every chooser to the session. For an agent tab, the session asks the agents' service first (`BrowserSession.chooseFiles(inAgentTab:owner:request:completion:)`). Without the session's callback, the page gets no file.
        var queued = 0
        let chooser = EngineFileChooserRequest(mode: .openFile, acceptedTypes: ["image/*"])
        var chosen: [URL]?? = .none
        agentTab.webContents(page, runFileChooser: chooser) { chosen = .some($0) }
        #expect(chosen == .some(nil) && monitor.choosers.isEmpty)

        // The user's own tab asks, shows its alerts, and downloads. The monitor hears nothing of it.
        let (userTab, userPage) = tab(in: nil, folders: folders)
        userTab.agentMonitor = monitor
        userTab.requestPermission = { _, completion in
            asked += 1
            completion(true)
        }
        userTab.webContents(userPage, requestPermission: EnginePermissionRequest(origin: URL(string: "https://example.org")!, types: [.camera]), completion: { granted = $0 })
        #expect(granted == true && asked == 1)
        #expect(userTab.webContents(userPage, shouldDownload: URL(string: "https://example.org/file.zip")!, hasPage: true))
        userTab.chooseFiles = { _, completion in
            queued += 1
            completion([URL(fileURLWithPath: "/tmp/picked.png")])
        }
        userTab.webContents(userPage, runFileChooser: chooser) { chosen = .some($0) }
        #expect(chosen == .some([URL(fileURLWithPath: "/tmp/picked.png")]) && queued == 1)
        #expect(monitor.reports.count == 6)
    }

    /// Where the session's mode acts, an agent tab grants permission requests, hands its page's dialogs to the agent without a card, and lets the agent answer an HTTP sign-in before the user does; the first answer counts and the card goes. A dialog the agent leaves unanswered gets the default answer once its wait ends.
    @Test func anAgentTabFollowsAModeThatActs() async throws {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "agent", isPinned: false, agentSessionID: owner)
        folders.folders = [agentFolder]
        let (agentTab, page) = tab(in: agentFolder, folders: folders)
        let monitor = MonitorDouble()
        monitor.permissionDecision = .allow
        monitor.dialogDecision = .allow
        agentTab.agentMonitor = monitor
        var cards = 0
        var cardAnswer: ((PromptResponse) -> Void)?
        agentTab.presentPrompt = { _, completion in
            cards += 1
            cardAnswer = completion
        }
        var granted: Bool?
        agentTab.webContents(page, requestPermission: EnginePermissionRequest(origin: URL(string: "https://example.org")!, types: [.camera]), completion: { granted = $0 })
        #expect(granted == true)
        // The agent decides the confirm: Cancel here.
        var confirmed: Bool?
        agentTab.webContents(page, runJavaScriptConfirm: "Sure?", frameOrigin: nil, completion: { confirmed = $0 })
        let confirm = AgentWaitingDialog(kind: .confirm, message: "Sure?", defaultAfter: agentTab.agentDialogWait)
        #expect(confirmed == nil && cards == 0 && agentTab.waitingAgentDialog == confirm)
        #expect(agentTab.answerAgentDialog(.cancel))
        #expect(confirmed == false && agentTab.waitingAgentDialog == nil && !agentTab.answerAgentDialog(.cancel))
        // The agent's text answers the prompt; a choice does not fit it.
        var typed: String??
        agentTab.webContents(page, runJavaScriptPrompt: "Name?", defaultText: "Ada", frameOrigin: nil, completion: { typed = .some($0) })
        let prompt = AgentWaitingDialog(kind: .prompt, message: "Name?", defaultText: "Ada", defaultAfter: agentTab.agentDialogWait)
        #expect(!agentTab.answerAgentDialog(AgentDialogAnswer(accepts: true, choice: 0)))
        #expect(agentTab.answerAgentDialog(AgentDialogAnswer(accepts: true, text: "Grace")))
        #expect(typed == .some("Grace") && cards == 0)

        let space = URLProtectionSpace(host: "intranet.example", port: 443, protocol: "https", realm: "Staff", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: AgentChallengeSender())
        var credentials: [URLCredential?] = []
        agentTab.webContents(page, didReceiveAuthenticationChallenge: challenge) { credentials.append($0) }
        #expect(cards == 1 && agentTab.waitingAgentDialog?.kind == .signInForAgent)
        #expect(agentTab.answerAgentSignIn(user: "ada", password: "secret"))
        // The card's later answer, as its dismissal, changes nothing.
        cardAnswer?(.dismissed)
        #expect(credentials.count == 1 && credentials.first??.user == "ada" && credentials.first??.password == "secret")
        #expect(!agentTab.answerAgentSignIn(user: "ada", password: "again") && agentTab.waitingAgentDialog == nil)
        #expect(monitor.reports == [.permissionGranted([.camera]), .dialogForAgent(confirm), .dialogAnswered(confirm, .cancel, byAgent: true),
                                    .dialogForAgent(prompt), .dialogAnswered(prompt, AgentDialogAnswer(accepts: true, text: "Grace"), byAgent: true),
                                    .dialogWaiting(.signInForAgent, message: "intranet.example")])

        // A leave-page question the agent does not answer leaves the page once the wait ends, and the agent hears that Arch answered.
        agentTab.agentDialogWait = 0.01
        var left: Bool?
        agentTab.webContents(page, runBeforeUnloadPanel: "", completion: { left = $0 })
        #expect(left == nil)
        for _ in 0 ..< 200 where left == nil { try await Task.sleep(for: .milliseconds(10)) }
        let leave = AgentWaitingDialog(kind: .leavePage, message: "", defaultAfter: 0.01)
        #expect(left == true && cards == 1)
        #expect(monitor.reports.suffix(2) == [.dialogForAgent(leave), .dialogAnswered(leave, AgentDialogAnswer(accepts: true), byAgent: false)])
    }

    /// Ask Before Acting shows a page question's card to the user and lets the agent answer it too, after its card in the panel; the first answer counts and the card goes. A later mode decides the questions again as on their arrival (docs/agents.md, Modes): raised to a mode that acts, the waiting permission request is granted, while the dialogs and the sign-in stay for the agent's answer or the user's; lowered to Read Only, a waiting confirm is dismissed. Another owner's change leaves them alone.
    @Test func anAgentTabsWaitingQuestionsFollowAModeChange() {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "agent", isPinned: false, agentSessionID: owner)
        folders.folders = [agentFolder]
        let (agentTab, page) = tab(in: agentFolder, folders: folders)
        let monitor = MonitorDouble()
        monitor.permissionDecision = .ask(AgentAsk(rules: [.p8], isSensitive: false))
        monitor.dialogDecision = .ask(AgentAsk(rules: [.p9], isSensitive: false))
        agentTab.agentMonitor = monitor
        var permissionCards: [(Bool) -> Void] = []
        agentTab.requestPermission = { _, completion in permissionCards.append(completion) }
        var cards: [(kind: PromptKind, completion: (PromptResponse) -> Void)] = []
        agentTab.presentPrompt = { content, completion in cards.append((content.kind, completion)) }
        var dismissed: [PromptKind] = []
        // The queue ends the matching cards as dismissed, which runs their completions.
        agentTab.dismissPromptKinds = { matching in
            if matching(.sitePermission) {
                dismissed.append(.sitePermission)
                permissionCards.forEach { $0(false) }
                permissionCards = []
            }
            let ending = cards.filter { matching($0.kind) }
            cards.removeAll { matching($0.kind) }
            dismissed += ending.map(\.kind)
            ending.forEach { $0.completion(.dismissed) }
        }
        var granted: Bool?
        agentTab.webContents(page, requestPermission: EnginePermissionRequest(origin: URL(string: "https://example.org")!, types: [.camera]), completion: { granted = $0 })
        var confirmed: Bool?
        agentTab.webContents(page, runJavaScriptConfirm: "Sure?", frameOrigin: nil, completion: { confirmed = $0 })
        // The user's card shows, and the agent hears that it may answer, with no default answer.
        #expect(cards.map(\.kind) == [.pageConfirm] && monitor.reports.last == .dialogForAgent(AgentWaitingDialog(kind: .confirm, message: "Sure?")))
        #expect(agentTab.answerAgentDialog(AgentDialogAnswer(accepts: true)))
        #expect(confirmed == true && dismissed == [.pageConfirm] && cards.isEmpty)
        dismissed = []
        var typed: String??
        agentTab.webContents(page, runJavaScriptPrompt: "Name?", defaultText: "Ada", frameOrigin: nil, completion: { typed = .some($0) })
        let protectionSpace = URLProtectionSpace(host: "intranet.example", port: 443, protocol: "https", realm: "Staff", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let challenge = URLAuthenticationChallenge(protectionSpace: protectionSpace, proposedCredential: nil, previousFailureCount: 0, failureResponse: nil, error: nil, sender: AgentChallengeSender())
        var credentials: [URLCredential?] = []
        agentTab.webContents(page, didReceiveAuthenticationChallenge: challenge) { credentials.append($0) }
        #expect(granted == nil && typed == nil && permissionCards.count == 1 && cards.count == 2)

        // Another owner's mode leaves them waiting.
        monitor.permissionDecision = .allow
        monitor.dialogDecision = .allow
        agentTab.agentModeDidChange(owner: UUID())
        #expect(granted == nil && dismissed.isEmpty)

        agentTab.agentModeDidChange(owner: owner)
        #expect(granted == true && typed == nil && Set(dismissed) == [.sitePermission])
        #expect(credentials.isEmpty)
        // The user's card answers the prompt; the agent answers the sign-in.
        cards.first { $0.kind == .pageTextInput }?.completion(.answered(PromptAnswer(buttonID: "ok", fieldValues: ["text": "Grace"])))
        #expect(typed == .some("Grace"))
        #expect(agentTab.answerAgentSignIn(user: "ada", password: "secret"))
        #expect(credentials.count == 1)

        // Lowered to Read Only, a confirm that waits is dismissed as on its arrival.
        monitor.dialogDecision = .ask(AgentAsk(rules: [.p9], isSensitive: false))
        cards = []
        dismissed = []
        var second: Bool?
        agentTab.webContents(page, runJavaScriptConfirm: "Again?", frameOrigin: nil, completion: { second = $0 })
        #expect(second == nil && cards.count == 1)
        monitor.dialogDecision = .refuse(nil, AgentPolicy.readOnlySentence)
        agentTab.agentModeDidChange(owner: owner)
        #expect(second == false && dismissed == [.pageConfirm] && agentTab.waitingAgentDialog == nil)
        #expect(monitor.reports.last == .dialogDismissed(.confirm, message: "Again?"))
    }

    /// hand_to_user's tab comes forward in the front main window, and the step's end puts that window back on the tab it showed, unless the user went elsewhere meanwhile.
    @Test func aHandedTabGivesTheWindowBackOnlyWhileItStillShowsIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchHandOffFocus-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let mine = session.openTab(url: URL(string: "https://example.org/mine"), in: space.id, select: false)
        let other = session.openTab(url: URL(string: "https://example.org/other"), in: space.id, select: false)
        window.selectTab(mine.id)
        let host = BrowserAgentHost(session: session)
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/confirm")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let restore = try #require(host.showTabRestorably(handed.id))
        #expect(window.selectedTabID == handed.id)
        restore()
        #expect(window.selectedTabID == mine.id && window.currentSpaceID == space.id)
        // A window that left the handed tab stays where the user went.
        let later = try #require(host.showTabRestorably(handed.id))
        window.selectTab(other.id)
        later()
        #expect(window.selectedTabID == other.id)
        // A tab the window already shows needs no restore.
        window.selectTab(handed.id)
        #expect(host.showTabRestorably(handed.id) == nil)
    }

    /// hand_to_user's agent tab shows in a small window of its own while the main window keeps its tab, and the step's end puts it back in its folder at its place, with the same page; the folder stays while the tab is away.
    @Test func aHandedAgentTabShowsInASmallWindowAndReturnsToItsPlace() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchHandOffSmall-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let mine = session.openTab(url: URL(string: "https://example.org/mine"), in: space.id, select: false)
        window.selectTab(mine.id)
        let host = BrowserAgentHost(session: session)
        let taskOwner = AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: taskOwner))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        let folderID = try #require(tab.folderID)
        let page = tab.webContents
        // A tab of the user's keeps today's path.
        #expect(host.handAgentTab(mine.id, to: .smallWindow) == nil && host.handAgentTab(mine.id, to: .agentPanel) == nil)

        let putBack = try #require(host.handAgentTab(handed.id, to: .smallWindow))
        let small = try #require(session.windows.first { $0.kind == .small })
        #expect(small.selectedTabID == handed.id && tab.isInSmallWindow)
        #expect(window.selectedTabID == mine.id && window.currentSpaceID == space.id)
        // The folder stays while its only tab is away, and the agent still reaches the tab.
        #expect(session.folders.contains { $0.id == folderID } && !BrowserSession.emptyAgentFolderIDs(in: session.folders, tabs: session.tabs).contains(folderID))
        #expect(host.tabs(withIDs: [handed.id]).count == 1)
        // A tab the agent opens meanwhile joins the folder after the handed tab.
        let later = try #require(host.openAgentTab(at: URL(string: "https://example.org/next")!, engine: .webKit, for: taskOwner))
        putBack()
        #expect(!tab.isInSmallWindow && tab.folderID == folderID && tab.spaceID == space.id && tab.webContents === page)
        #expect(session.tabs.filter { $0.folderID == folderID }.map(\.id) == [handed.id, later.id])
        #expect(!session.windows.contains { $0 === small })
        #expect(window.selectedTabID == mine.id)
    }

    /// A handed agent tab that the user moved to the main window meanwhile stays where the user put it.
    @Test func aHandedAgentTabTheUserMovedStaysWhereTheUserPutIt() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchHandOffMoved-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let mine = session.openTab(url: URL(string: "https://example.org/mine"), in: space.id, select: false)
        window.selectTab(mine.id)
        let host = BrowserAgentHost(session: session)
        let taskOwner = AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: taskOwner))
        _ = try #require(host.openAgentTab(at: URL(string: "https://example.org/next")!, engine: .webKit, for: taskOwner))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        let putBack = try #require(host.handAgentTab(handed.id, to: .smallWindow))
        let small = try #require(session.windows.first { $0.kind == .small })
        session.moveToMainWindow(small, destination: window)
        let order = session.tabs.map(\.id)
        #expect(window.selectedTabID == handed.id && !tab.isInSmallWindow)
        putBack()
        #expect(session.tabs.map(\.id) == order && window.selectedTabID == handed.id && !tab.isInSmallWindow)
    }
}

extension AgentTabTests {
    private func handOffSession(_ name: String) throws -> (BrowserSession, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        return (try BrowserSession(testRegistry: registry, directory: directory), directory)
    }

    /// A popup from an agent tab joins its folder, and one the user's click or key opened shows where the user sees the opener: a new tab as the pane's selected tab, a popup window, or anything from the panel's block, in a small window; out of sight it stays behind. One the page opened on its own stays behind in the folder too, without taking the selection, the keys, or a window, while the agent still reaches it.
    @Test func anAgentTabsPopupShowsWhereTheUserSeesTheOpener() throws {
        let (session, directory) = try handOffSession("ArchAgentPopupShown")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let host = BrowserAgentHost(session: session)
        // The session's mode lets the agent's pages load.
        host.agentTabMayLoad = { _, _, _, _ in true }
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let opener = try #require(session.tabs.first { $0.id == handed.id })
        let address = URL(string: "https://accounts.example.com/oauth")!
        func popup(_ disposition: EngineNavigationDisposition, gesture: Bool = true) throws -> Tab {
            let contents = session.makeWebContents(url: address, engine: .webKit, state: nil, in: opener.personaID)
            opener.openNewTab?(contents, address, disposition, false, gesture)
            return try #require(session.tabs.first { $0.webContents === contents })
        }

        // Out of the user's sight, a popup stays behind in the folder.
        let hidden = try popup(.newForegroundTab)
        #expect(hidden.folderID == opener.folderID && hidden.agentOwnerID == owner && session.window(showing: hidden) == nil)

        // In the pane, a new tab becomes the selected tab, and a popup window opens in a small window.
        window.selectTab(opener.id)
        let tab = try popup(.newForegroundTab)
        #expect(window.selectedTabID == tab.id && tab.folderID == opener.folderID)
        window.selectTab(opener.id)
        let sheet = try popup(.newPopup)
        #expect(sheet.isInSmallWindow && session.windows.contains { $0.kind == .small && $0.shows(sheet) } && window.selectedTabID == opener.id)
        // One that asks for the background stays there.
        let background = try popup(.newBackgroundTab)
        #expect(session.window(showing: background) == nil)

        // Without the user's gesture, neither a new tab nor a popup window shows, while the opener stays selected.
        let windows = session.windows.count
        let quietTab = try popup(.newForegroundTab, gesture: false)
        let quietSheet = try popup(.newPopup, gesture: false)
        for quiet in [quietTab, quietSheet] {
            #expect(quiet.folderID == opener.folderID && quiet.agentOwnerID == owner && session.window(showing: quiet) == nil && !quiet.isInSmallWindow)
        }
        #expect(window.selectedTabID == opener.id && session.windows.count == windows)
    }

    /// hand_to_user's agent tab in the agent panel: the panel holds the live page while the main window keeps its tab, the sidebar counts the tab as shown elsewhere, and the folder stays. An explicit selection in the window takes the page (window rule 2) and the panel shows the placeholder; the step's end leaves the tab where the user put it.
    @Test func aHandedAgentTabShowsInTheAgentPanelUnderTheWindowRules() throws {
        let (session, directory) = try handOffSession("ArchHandOffPanel")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let mine = session.openTab(url: URL(string: "https://example.org/mine"), in: space.id, select: false)
        window.selectTab(mine.id)
        let host = BrowserAgentHost(session: session)
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        let folderID = try #require(tab.folderID)
        let page = tab.webContents

        let release = try #require(host.handAgentTab(handed.id, to: .agentPanel))
        #expect(window.agentPanelTabID == handed.id && window.showsInAgentPanel(tab) && !window.showsPlaceholder(for: tab))
        #expect(window.selectedTabID == mine.id && window.shows(mine) && window.isShownInAnotherWindow(tab))
        #expect(session.window(showing: tab) === window && session.folders.contains { $0.id == folderID })
        #expect(session.windows.allSatisfy { $0.kind == .main })

        // A click on the tab's row selects it here, and the panel gives it up for the placeholder.
        window.selectTab(handed.id)
        #expect(window.shows(tab) && !window.showsInAgentPanel(tab) && window.showsPlaceholder(for: tab))
        // Bring Back in the panel takes it back, and the pane shows the placeholder.
        window.bringBack(tab, toAgentPanel: true)
        #expect(window.showsInAgentPanel(tab) && !window.shows(tab) && window.showsPlaceholder(for: tab))
        release()
        #expect(window.agentPanelTabID == nil && window.shows(tab) && !window.showsPlaceholder(for: tab))
        #expect(tab.folderID == folderID && tab.webContents === page)
    }

    /// A hand-off to the agent panel while no window shows the session's panel on screen opens the page expanded with Peek's interaction, in front of the user; a window that shows the panel takes it into the block without expanding it.
    @Test func aHandOffOpensExpandedUnlessTheUserFollowsThePanel() throws {
        let (session, directory) = try handOffSession("ArchHandOffExpanded")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let host = BrowserAgentHost(session: session)
        host.isOnScreen = { _ in true }
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        // The panel was not open: the page opens expanded over the page area.
        let release = try #require(host.handAgentTab(handed.id, to: .agentPanel))
        #expect(window.showsInAgentPanel(tab) && window.agentPageExpansion == AgentPageExpansion(tabID: tab.id, sourceRectInWindow: nil, phase: .expanded))
        release()
        #expect(window.agentPageExpansion == nil)
        // The panel open on a window that is not on screen counts as not followed either.
        window.showAgentSession(owner)
        host.isOnScreen = { _ in false }
        let again = try #require(host.handAgentTab(handed.id, to: .agentPanel))
        #expect(window.agentPageExpansion?.isExpanded == true)
        again()
    }

    /// The panel's page takes the panel's zoom only while the panel shows it in its block: Expand Page gives it the site's zoom over the page area, the page area and panel recede under it, collapsing starts it back, and the panel letting go of the tab, by a selection elsewhere or the step's end, ends the expansion at once and gives the site's zoom back. Another window that shows the same page never takes the panel's zoom.
    @Test func thePanelsPageZoomHoldsOnlyInThePanelsBlock() throws {
        let (session, directory) = try handOffSession("ArchHandOffPanelZoom")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let host = BrowserAgentHost(session: session)
        // The user follows the session's panel on screen, so the page joins it there.
        host.isOnScreen = { _ in true }
        window.showAgentSession(owner)
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        let release = try #require(host.handAgentTab(handed.id, to: .agentPanel))
        let page = try #require(tab.webContents as? PageDouble)
        #expect(page.placementZoom == AgentPanelMetrics.handedPageZoom && page.zoomFactor == 1 && window.agentPageExpansion == nil)

        let source = CGRect(x: 900, y: 200, width: 292, height: 400)
        window.expandAgentPage(tab, from: source)
        #expect(window.agentPageExpansion == AgentPageExpansion(tabID: tab.id, sourceRectInWindow: source, phase: .expanded))
        #expect(window.isAgentPageExpanded && page.placementZoom == nil && window.showsInAgentPanel(tab))
        window.collapseAgentPage()
        #expect(window.agentPageExpansion?.phase == .collapsing && !window.isAgentPageExpanded && page.placementZoom == nil)
        // Expanding again on the way back turns it around from the same block.
        window.expandAgentPage(tab, from: nil)
        #expect(window.agentPageExpansion == AgentPageExpansion(tabID: tab.id, sourceRectInWindow: source, phase: .expanded))
        // With the page's last look in time, the look covers it on the way back, and it takes the panel's zoom at once, unseen.
        page.viewportImage = NSImage(size: NSSize(width: 4, height: 4))
        window.collapseAgentPage()
        #expect(window.agentPageExpansion?.hidesPage == true && window.agentPageReturnImage != nil && page.placementZoom == AgentPanelMetrics.handedPageZoom)
        window.expandAgentPage(tab, from: nil)
        #expect(window.agentPageReturnImage == nil && page.placementZoom == nil)
        // Expanded from the block with its look, the page keeps the panel's zoom until the card holds it, and the expansion goes once the panel lets go of the tab.
        window.endAgentPageExpansion(of: tab.id)
        let look = NSImage(size: NSSize(width: 2, height: 2))
        window.expandAgentPage(tab, from: source, blockImage: look)
        #expect(window.agentPageBlockImage === look && window.agentPageExpansion?.waitsForCard == true && page.placementZoom == AgentPanelMetrics.handedPageZoom)
        window.agentPageReachedCard(tab)
        #expect(window.agentPageExpansion?.waitsForCard == false && page.placementZoom == nil)
        // The look stays while the page turns around on its way back, and goes once the panel lets go of the tab.
        window.collapseAgentPage()
        window.expandAgentPage(tab, from: nil, blockImage: nil)
        #expect(window.agentPageBlockImage === look)
        window.endAgentPageExpansion(of: tab.id)
        #expect(window.agentPageBlockImage == nil)
        #expect(window.agentPageReturnImage == nil && window.agentPageExpansion == nil)

        // A selection here takes the page to the pane: the expansion ends at once, and the page has its site's zoom, while Bring Back can still return it, so the engine keeps what it needs for the panel's zoom.
        window.selectTab(handed.id)
        #expect(window.agentPageExpansion == nil && page.placementZoom == nil && window.shows(tab) && page.placementZoomEnds == 0)
        window.bringBack(tab, toAgentPanel: true)
        #expect(page.placementZoom == AgentPanelMetrics.handedPageZoom)
        window.expandAgentPage(tab, from: source)
        #expect(page.placementZoomEnds == 0)
        // The hand-off's end lets the page go for good: the engine ends the panel's zoom once.
        release()
        #expect(window.agentPageExpansion == nil && page.placementZoom == nil && page.placementZoomEnds == 1)
        // A tab the panel does not show does not expand.
        window.expandAgentPage(tab, from: source)
        #expect(window.agentPageExpansion == nil)
    }

    /// The expanded page's state on its own: only a page the panel shows expands, one tab at a time; collapsing ends once settled unless turned around; letting go ends it at once; and the panel's zoom applies only in the block.
    @Test func theExpandedPagesStateMachine() {
        let tab = UUID(), other = UUID()
        let source = CGRect(x: 10, y: 20, width: 292, height: 400)
        #expect(AgentPageExpansion.expanding(nil, tabID: tab, from: source, panelShowsTab: false) == nil)
        let expanded = AgentPageExpansion.expanding(nil, tabID: tab, from: source, panelShowsTab: true)
        #expect(expanded == AgentPageExpansion(tabID: tab, sourceRectInWindow: source, phase: .expanded))
        #expect(AgentPageExpansion.expanding(expanded, tabID: other, from: nil, panelShowsTab: true) == expanded)
        let collapsing = AgentPageExpansion.collapsing(expanded)
        #expect(collapsing?.phase == .collapsing && collapsing?.isExpanded == false)
        #expect(AgentPageExpansion.collapsing(nil) == nil)
        #expect(AgentPageExpansion.finishing(collapsing, tabID: tab) == nil)
        #expect(AgentPageExpansion.finishing(collapsing, tabID: other) == collapsing)
        #expect(AgentPageExpansion.finishing(expanded, tabID: tab) == expanded)
        #expect(AgentPageExpansion.expanding(collapsing, tabID: tab, from: nil, panelShowsTab: true) == expanded)
        #expect(AgentPageExpansion.ending(collapsing, tabID: tab) == nil)
        #expect(AgentPageExpansion.ending(expanded, tabID: other) == expanded)
        #expect(AgentPageExpansion.placementZoom(of: tab, panelShowsTab: true, expansion: nil) == AgentPanelMetrics.handedPageZoom)
        #expect(AgentPageExpansion.placementZoom(of: tab, panelShowsTab: true, expansion: expanded) == nil)
        #expect(AgentPageExpansion.placementZoom(of: tab, panelShowsTab: true, expansion: collapsing) == nil)
        #expect(AgentPageExpansion.placementZoom(of: tab, panelShowsTab: true, expansion: AgentPageExpansion.collapsing(expanded, hidesPage: true)) == AgentPanelMetrics.handedPageZoom)
        #expect(AgentPageExpansion.placementZoom(of: other, panelShowsTab: true, expansion: expanded) == AgentPanelMetrics.handedPageZoom)
        #expect(AgentPageExpansion.placementZoom(of: tab, panelShowsTab: false, expansion: nil) == nil)
    }

    /// Peek's card geometry, which the expanded agent page shares: settled at the card's own size, or scaled into its source with the source's aspect.
    @Test func peeksPresentationGeometry() {
        let card = PeekMotion.cardSize(in: CGSize(width: 1000, height: 700))
        #expect(card == CGSize(width: 800, height: 676))
        let settled = PeekMotion.presentation(card: card, source: CGRect(x: 0, y: 0, width: 200, height: 100), isSettled: true)
        #expect(settled == PeekMotion.Presentation(scale: 1, height: 676, cornerRadius: PeekMotion.cornerRadius, offset: .zero))
        let source = CGRect(x: 600, y: 100, width: 200, height: 100)
        let growing = PeekMotion.presentation(card: card, source: source, isSettled: false)
        #expect(growing.scale == 0.25 && growing.height == 400 && growing.cornerRadius == PeekMotion.cornerRadius)
        #expect(growing.offset == CGSize(width: 300, height: -50))
        // Grown from a block with corners of its own, the card meets them at the block's scale.
        #expect(PeekMotion.presentation(card: card, source: source, isSettled: false, sourceCornerRadius: 10).cornerRadius == 40)
    }

    /// The agent panel's hold ends when the panel hides, and the window that keeps the tab selected shows it again.
    @Test func hidingTheAgentPanelGivesItsPageBack() throws {
        let (session, directory) = try handOffSession("ArchHandOffPanelHide")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let host = BrowserAgentHost(session: session)
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        window.selectTab(handed.id)
        let release = try #require(host.handAgentTab(handed.id, to: .agentPanel))
        #expect(!window.shows(tab) && window.showsPlaceholder(for: tab))
        window.hideAgentPanel()
        #expect(window.agentPanelTabID == nil && window.shows(tab))
        release()
        #expect(window.shows(tab))
    }

    /// The agent panel's Open in Small Window: the panel lets go of the handed page before a small window of its own shows it, the tab keeps its folder, and the step's end closes the small window and puts the tab back in its folder, as the Small Window host does.
    @Test func openInSmallWindowMovesTheHandedPageAndTheStepsEndPutsItBack() throws {
        let (session, directory) = try handOffSession("ArchHandOffPanelMove")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let mine = session.openTab(url: URL(string: "https://example.org/mine"), in: space.id, select: false)
        window.selectTab(mine.id)
        let host = BrowserAgentHost(session: session)
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        let folderID = try #require(tab.folderID)
        let page = tab.webContents
        let putBack = try #require(host.handAgentTab(handed.id, to: .agentPanel))
        #expect(window.showsInAgentPanel(tab))

        let small = try #require(session.moveAgentPanelTabToSmallWindow(tab, from: window))
        #expect(window.agentPanelTabID == nil && !window.showsInAgentPanel(tab) && !window.showsPlaceholder(for: tab))
        #expect(small.kind == .small && small.shows(tab) && session.window(showing: tab) === small)
        #expect(session.windows.filter { $0.shows(tab) || $0.showsInAgentPanel(tab) }.count == 1)
        #expect(tab.isInSmallWindow && tab.folderID == folderID && window.selectedTabID == mine.id && tab.webContents === page)
        // A panel that holds no tab moves nothing.
        #expect(session.moveAgentPanelTabToSmallWindow(tab, from: window) == nil)

        putBack()
        #expect(!tab.isInSmallWindow && tab.folderID == folderID && tab.spaceID == space.id && tab.webContents === page)
        #expect(!session.windows.contains { $0 === small } && window.selectedTabID == mine.id)
        #expect(session.agentTabsMovedFromPanel.isEmpty)
    }

    /// A second hand-off of a tab that one already holds shares it: the tab stays in the agent panel, and only the last hand-off to end lets it go.
    @Test func aSecondHandOffOfTheSameTabKeepsItUntilTheLastEnds() throws {
        let (session, directory) = try handOffSession("ArchHandOffTwice")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let host = BrowserAgentHost(session: session)
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        let first = try #require(host.handAgentTab(handed.id, to: .agentPanel))
        let second = try #require(host.handAgentTab(handed.id, to: .smallWindow))
        #expect(window.showsInAgentPanel(tab) && !tab.isInSmallWindow && session.windows.allSatisfy { $0.kind == .main })
        first()
        first()
        #expect(window.agentPanelTabID == handed.id && window.showsInAgentPanel(tab))
        second()
        #expect(window.agentPanelTabID == nil && !window.showsInAgentPanel(tab))
        // A new hand-off afterwards takes the tab again.
        let third = try #require(host.handAgentTab(handed.id, to: .agentPanel))
        #expect(window.showsInAgentPanel(tab))
        third()
        #expect(window.agentPanelTabID == nil)
    }

    /// Window rule 2's placeholder keeps the page's last look only while the window waits for the tab: Bring Back takes the page back with it, and the look goes; a closed tab's look goes too.
    @Test func thePlaceholderKeepsTheLastLookOnlyWhileTheTabIsElsewhere() throws {
        let (session, directory) = try handOffSession("ArchShownElsewhere")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let first = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let second = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let shared = session.openTab(url: URL(string: "https://example.org/shared"), in: space.id, select: false)
        let other = session.openTab(url: URL(string: "https://example.org/other"), in: space.id, select: false)
        let page = try #require(shared.webContents as? PageDouble)
        page.viewportImage = NSImage(size: NSSize(width: 4, height: 4))
        first.selectTab(shared.id)
        second.selectTab(other.id)
        // The second window takes the tab; the first keeps it selected behind the placeholder with its last look.
        second.selectTab(shared.id)
        #expect(second.shows(shared) && !first.shows(shared) && first.selectedTabID == shared.id)
        #expect(first.showsPlaceholder(for: shared) && first.shownElsewhereImages[shared.id] != nil)
        #expect(first.shownElsewhereNotice(for: shared) == localized("In use in another window"))
        // Bring Back takes it at once, and the look goes; the second window now waits with its own.
        first.bringBack(shared)
        #expect(first.shows(shared) && first.shownElsewhereImages.isEmpty)
        #expect(second.showsPlaceholder(for: shared) && second.shownElsewhereImages[shared.id] != nil)
        // A tab that closes takes its look with it.
        _ = session.closeTab(shared)
        #expect(second.shownElsewhereImages.isEmpty)
    }

    /// A small window that another window takes its tab from closes, and the tab joins its list where it stood, so a handed agent tab the user brings back stays in its folder.
    @Test func bringingBackASmallWindowsTabKeepsItInItsList() throws {
        let (session, directory) = try handOffSession("ArchHandOffBringBack")
        defer { try? FileManager.default.removeItem(at: directory) }
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        let host = BrowserAgentHost(session: session)
        let taskOwner = AgentTabOwner(id: owner, spaceID: space.id, folderName: "Task")
        let handed = try #require(host.openAgentTab(at: URL(string: "https://example.org/sign-in")!, engine: .webKit, for: taskOwner))
        let next = try #require(host.openAgentTab(at: URL(string: "https://example.org/next")!, engine: .webKit, for: taskOwner))
        let tab = try #require(session.tabs.first { $0.id == handed.id })
        window.selectTab(handed.id)
        let putBack = try #require(host.handAgentTab(handed.id, to: .smallWindow))
        let small = try #require(session.windows.first { $0.kind == .small })
        #expect(window.showsPlaceholder(for: tab) && window.shownElsewhereNotice(for: tab) == localized("In use in another window"))
        window.bringBack(tab)
        #expect(!session.windows.contains { $0 === small } && window.shows(tab) && !tab.isInSmallWindow)
        #expect(session.tabs.filter { $0.folderID == tab.folderID }.map(\.id) == [handed.id, next.id])
        putBack()
        #expect(window.shows(tab) && session.tabs.contains { $0 === tab })
    }

    /// An agent hears of each passkey request once. A request ends for the tab with its card ending without the user, or with its page's replacement, whose end the old page no longer reports, so the next request is new to the agent.
    @Test func anAgentHearsOfEachPasskeyRequestOnce() {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "agent", isPinned: false, agentSessionID: owner)
        folders.folders = [agentFolder]
        let (agentTab, page) = tab(in: agentFolder, folders: folders)
        let monitor = MonitorDouble()
        monitor.dialogDecision = .allow
        agentTab.agentMonitor = monitor
        var cardAnswer: ((PromptResponse) -> Void)?
        agentTab.presentPrompt = { _, completion in cardAnswer = completion }
        var answers: [EnginePasskeyAnswer] = []
        let step = EnginePasskeyStep(kind: .securityKey, relyingPartyID: "example.org")
        #expect(agentTab.webContents(page, showPasskeyStep: step) { answers.append($0) })
        #expect(agentTab.webContents(page, showPasskeyStep: step) { answers.append($0) })
        cardAnswer?(.dismissed)
        #expect(answers == [.cancel])
        #expect(agentTab.webContents(page, showPasskeyStep: step) { answers.append($0) })
        agentTab.replaceWebContents(with: PageDouble(url: URL(string: "https://example.org/next")))
        #expect(agentTab.webContents(agentTab.webContents, showPasskeyStep: step) { answers.append($0) })
        // A security key's step offers the agent only cancelling.
        let waiting = AgentTabReport.dialogForAgent(AgentWaitingDialog(kind: .passkey, message: "example.org", canAccept: false))
        #expect(monitor.reports.filter { $0 == waiting } == [waiting, waiting, waiting] && monitor.reports.count == 4)
    }

    /// A federated sign-in request from the page's button waits for the user on a card that holds the page, and one that the page started by itself shows on a card that leaves the page working; an agent hears of each request once. Signing in to another account shows the accounts again under the same request, a card that ends without the user dismisses the request, and Read Only declines the step without a card.
    @Test func federatedSignInShowsBothModesAndFollowsTheSessionMode() {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "agent", isPinned: false, agentSessionID: owner)
        folders.folders = [agentFolder]
        let (agentTab, page) = tab(in: agentFolder, folders: folders)
        let monitor = MonitorDouble()
        monitor.dialogDecision = .allow
        agentTab.agentMonitor = monitor
        var cards: [PromptContent] = []
        var cardAnswer: ((PromptResponse) -> Void)?
        agentTab.presentPrompt = { content, completion in
            cards.append(content)
            cardAnswer = completion
        }
        var answers: [EngineSignInAnswer] = []
        let accounts = EngineSignInStep(kind: .accounts, relyingParty: "example.org", accounts: [.init(name: "Ada", identifier: "ada@example.net")],
                                        providers: [.init(name: "Provider", canSignIn: true)])
        #expect(agentTab.webContents(page, showSignInStep: accounts) { answers.append($0) })
        cardAnswer?(.answered(PromptAnswer(buttonID: "provider-0")))
        #expect(answers == [.signIn(provider: 0)] && cards.count == 2 && cards.allSatisfy(\.blocksPage))
        cardAnswer?(.answered(PromptAnswer(buttonID: "account-0")))
        #expect(answers == [.signIn(provider: 0), .selectAccount(0)] && cards.count == 2)
        let waiting = AgentTabReport.dialogForAgent(AgentWaitingDialog(kind: .federatedSignIn, message: "example.org", choices: ["Ada (ada@example.net) with Provider"]))
        #expect(monitor.reports == [waiting])
        agentTab.webContentsDidEndSignInRequest(page)

        var passive = accounts
        passive.isActiveMode = false
        #expect(agentTab.webContents(page, showSignInStep: passive) { answers.append($0) })
        #expect(cards.count == 3 && !cards[2].blocksPage)
        cardAnswer?(.dismissed)
        #expect(answers.last == .dismiss)
        #expect(monitor.reports == [waiting, waiting])

        monitor.dialogDecision = .refuse(nil, "Read Only")
        let count = answers.count
        #expect(!agentTab.webContents(page, showSignInStep: passive) { answers.append($0) })
        #expect(answers.count == count && cards.count == 3)
        #expect(monitor.reports.last == .dialogDismissed(.federatedSignIn, message: "example.org"))

        // Read Only declines the step that signs in by itself too, which ends the request in the engine.
        let verifying = EngineSignInStep(kind: .verifying, isActiveMode: false, relyingParty: "example.org",
                                         accounts: [.init(name: "Ada", identifier: "ada@example.net")], providers: [.init(name: "Provider")])
        #expect(!agentTab.webContents(page, showSignInStep: verifying) { answers.append($0) })
        #expect(answers.count == count && cards.count == 3)
        #expect(monitor.reports.last == .dialogDismissed(.federatedSignIn, message: "example.org"))
    }

    /// The agent answers a federated sign-in and a passkey step itself where its mode lets it (rule P9): it picks an account or a passkey choice, or cancels the request, and the user's card ends without answering again. A step that waits for a security key offers only cancelling.
    @Test func theAgentAnswersAccountChoosersAndPasskeySteps() {
        let folders = Folders()
        let agentFolder = TabFolder(spaceID: space.id, name: "agent", isPinned: false, agentSessionID: owner)
        folders.folders = [agentFolder]
        let (agentTab, page) = tab(in: agentFolder, folders: folders)
        let monitor = MonitorDouble()
        monitor.dialogDecision = .allow
        agentTab.agentMonitor = monitor
        var cardAnswer: ((PromptResponse) -> Void)?
        agentTab.presentPrompt = { _, completion in cardAnswer = completion }
        // Ending a card runs its completion as dismissed, as the queue does.
        agentTab.endSignInPrompts = { cardAnswer?(.dismissed) }
        agentTab.endPasskeyPrompts = { cardAnswer?(.dismissed) }

        var signIns: [EngineSignInAnswer] = []
        let accounts = EngineSignInStep(kind: .accounts, relyingParty: "example.org", accounts: [.init(name: "Ada", identifier: "ada@example.net"), .init(name: "Grace", identifier: "grace@example.net")],
                                        providers: [.init(name: "Provider")])
        #expect(agentTab.webContents(page, showSignInStep: accounts) { signIns.append($0) })
        let chooser = AgentWaitingDialog(kind: .federatedSignIn, message: "example.org", choices: ["Ada (ada@example.net) with Provider", "Grace (grace@example.net) with Provider"])
        #expect(agentTab.waitingAgentDialog == chooser && monitor.reports.last == .dialogForAgent(chooser))
        #expect(!agentTab.answerAgentDialog(AgentDialogAnswer(accepts: true, choice: 2)))
        #expect(agentTab.answerAgentDialog(AgentDialogAnswer(accepts: true, choice: 1)))
        #expect(signIns == [.selectAccount(1)] && agentTab.waitingAgentDialog == nil)
        #expect(monitor.reports.last == .dialogAnswered(chooser, AgentDialogAnswer(accepts: true, choice: 1), byAgent: true))
        agentTab.webContentsDidEndSignInRequest(page)
        #expect(agentTab.webContents(page, showSignInStep: accounts) { signIns.append($0) })
        #expect(agentTab.answerAgentDialog(.cancel))
        #expect(signIns == [.selectAccount(1), .cancel])

        var passkeys: [EnginePasskeyAnswer] = []
        let select = EnginePasskeyStep(kind: .selectAccount, relyingPartyID: "example.org", choices: [.init(name: "ada", kind: .passkey, store: .iCloudKeychain), .init(name: "Another way", kind: .other)])
        #expect(agentTab.webContents(page, showPasskeyStep: select) { passkeys.append($0) })
        let passkey = AgentWaitingDialog(kind: .passkey, message: "example.org", choices: ["A passkey for ada in iCloud Keychain", "Another way"])
        #expect(agentTab.waitingAgentDialog == passkey && monitor.reports.last == .dialogForAgent(passkey))
        #expect(agentTab.answerAgentDialog(AgentDialogAnswer(accepts: true, choice: 0)))
        #expect(passkeys == [.select(0)])
        // The authenticator's next step waits for a security key, which the agent can only cancel.
        #expect(agentTab.webContents(page, showPasskeyStep: EnginePasskeyStep(kind: .securityKey, relyingPartyID: "example.org")) { passkeys.append($0) })
        #expect(!agentTab.answerAgentDialog(AgentDialogAnswer(accepts: true)))
        #expect(agentTab.answerAgentDialog(.cancel))
        #expect(passkeys == [.select(0), .cancel] && agentTab.waitingAgentDialog == nil)
    }

    /// A user's tab follows the mode of the in-app session acting in it for permission requests and downloads (rules P8 and P6), as an agent tab does, and the session hears what happened; without one, the user's own answers apply.
    @Test func aUserTabFollowsTheActingSessionsModeForPermissionsAndDownloads() {
        let (userTab, page) = tab(in: nil, folders: Folders())
        let monitor = MonitorDouble()
        monitor.permissionDecision = .allow
        userTab.agentMonitor = monitor
        var asked = 0
        userTab.requestPermission = { _, completion in
            asked += 1
            completion(false)
        }
        var acting: UUID? = owner
        userTab.actingSessionOwner = { acting }
        var granted: Bool?
        userTab.webContents(page, requestPermission: EnginePermissionRequest(origin: URL(string: "https://example.org")!, types: [.camera]), completion: { granted = $0 })
        #expect(granted == true && asked == 0)
        // A download the session's mode did not allow stops and asks the session; one it allowed goes ahead.
        #expect(!userTab.webContents(page, shouldDownload: URL(string: "https://example.org/file.zip")!, hasPage: true))
        monitor.allowedDownloads = [URL(string: "https://example.org/file.zip")!]
        #expect(userTab.webContents(page, shouldDownload: URL(string: "https://example.org/file.zip")!, hasPage: true))
        #expect(monitor.reports == [.permissionGranted([.camera]), .downloadAsked(URL(string: "https://example.org/file.zip")!), .downloadStarted(URL(string: "https://example.org/file.zip")!)])
        #expect(monitor.owners == [owner])

        // Without an acting session, the user answers.
        acting = nil
        userTab.webContents(page, requestPermission: EnginePermissionRequest(origin: URL(string: "https://example.org")!, types: [.camera]), completion: { granted = $0 })
        #expect(granted == false && asked == 1)
        #expect(userTab.webContents(page, shouldDownload: URL(string: "https://example.org/other.zip")!, hasPage: true))
        #expect(monitor.reports.count == 3)
    }
}

/// Answers nothing; the tests give a challenge a sender only because one is required.
private final class AgentChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) {}
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) {}
    func cancel(_ challenge: URLAuthenticationChallenge) {}
}

/// Records what agent tabs ask and report.
private final class MonitorDouble: AgentTabMonitor {
    var allows = true
    private(set) var asked: [URL] = []
    private(set) var kinds: [AgentLoadKind] = []
    private(set) var reports: [AgentTabReport] = []
    private(set) var owners: Set<UUID> = []

    func agentTab(_ tab: Tab, owner: UUID, mayLoad url: URL, kind: AgentLoadKind) -> Bool {
        asked.append(url)
        kinds.append(kind)
        owners.insert(owner)
        return allows
    }

    var allowedDownloads: Set<URL> = []

    func agentTab(_ tab: Tab, owner: UUID, mayDownload url: URL) -> Bool {
        allowedDownloads.contains(url)
    }

    /// What the session's mode decides about permission requests and dialogs; the Read Only answers unless a test sets one.
    var permissionDecision: AgentDecision = .deny(.p8)
    var dialogDecision: AgentDecision = .leaveToUser(.p9)

    func agentTab(_ tab: Tab, owner: UUID, decides step: AgentPolicyStep) -> AgentDecision {
        step == .permissionRequest ? permissionDecision : dialogDecision
    }

    private(set) var choosers: [AgentFileChooser] = []

    func agentTab(_ tab: Tab, owner: UUID, choosesFiles chooser: AgentFileChooser) {
        choosers.append(chooser)
        owners.insert(owner)
    }

    /// The tab's notices that a waiting question ended, which the tool host uses to withdraw a panel card; kept apart so the other reports read as the agent hears them.
    private(set) var endedDialogs: [AgentDialogKind] = []

    func agentTab(_ tab: Tab, owner: UUID, didReport report: AgentTabReport) {
        owners.insert(owner)
        if case .dialogEnded(let kind) = report { return endedDialogs.append(kind) }
        reports.append(report)
    }

    func userDocumentDidEnd(in tabID: UUID, document: UUID) {}
    func userTabAddressDidChange(_ tabID: UUID) {}

    func agentTabDidClose(_ tab: Tab, owner: UUID) {}
}

/// An engine's page whose address and loading state the test sets. It reports to the tab as an engine does.
final class PageDouble: EngineWebContents {
    let engineKind: EngineKind
    private(set) var url: URL?
    private(set) var isLoading = false
    let title = "Page"
    let favicon: NSImage? = nil
    let canGoBack = false
    let canGoForward = false
    let restorableState: Data? = nil
    let isAudible = false
    var zoomFactor = 1.0
    var placementZoom: Double?
    /// How many times the app ended the placement's zoom for good.
    private(set) var placementZoomEnds = 0
    func endPlacementZoom() {
        placementZoom = nil
        placementZoomEnds += 1
    }
    lazy var view = NSView()
    let navigationController: any EngineNavigationController = NavigationDouble()
    let mediaSession: any EngineMediaSession = MediaDouble()
    weak var uiDelegate: (any EngineWebContentsUIDelegate)?
    weak var navigationDelegate: (any EngineWebContentsNavigationDelegate)?
    weak var pageScriptDelegate: (any EnginePageScriptDelegate)?
    let isCapturingMedia = false
    let isInPictureInPicture = false
    let closingStopsDownloads = false
    /// The page's developer tools, which tests give it; none by default.
    var devTools: (any EngineDevTools)?
    var input: (any EngineInput)?
    /// The page scripts from the page's configuration and later calls to `setPageScripts(_:)`, or those of `listOwner`.
    var pageScripts: [EnginePageScript] { listOwner?.pageScripts ?? ownPageScripts }
    private var ownPageScripts: [EnginePageScript]
    /// The page whose script list this one uses, as a WebKit popup uses its opener's, or nil for a list of its own.
    weak var listOwner: PageDouble?
    var pageScriptListID: ObjectIdentifier { ObjectIdentifier(listOwner ?? self) }

    init(url: URL?, engine: EngineKind = .webKit, pageScripts: [EnginePageScript] = []) {
        self.engineKind = engine
        self.url = url
        self.ownPageScripts = pageScripts
    }

    /// Starts a load that has not reached a new address yet, as a load that waits for an HTTP sign-in.
    @MainActor func startLoading(in tab: Tab) {
        isLoading = true
        tab.webContentsDidChangeLoadingState(self)
    }

    /// Ends the load without a new document, as a stopped load.
    @MainActor func stopLoading(in tab: Tab) {
        isLoading = false
        tab.webContentsDidChangeLoadingState(self)
    }

    /// Starts and finishes a load of `address`, as the engine reports one.
    @MainActor func load(_ address: URL, in tab: Tab) {
        isLoading = true
        tab.webContentsDidChangeLoadingState(self)
        url = address
        tab.webContentsDidChangeURL(self)
        isLoading = false
        tab.webContentsDidChangeLoadingState(self)
    }

    func find(_ text: String, forward: Bool, matchCase: Bool, completion: @escaping (EngineFindResult) -> Void) {}
    func stopFind() {}
    func setPageScripts(_ scripts: [EnginePageScript]) {
        if let listOwner { listOwner.setPageScripts(scripts) } else { ownPageScripts = scripts }
    }
    func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {}
    /// A Chromium page applies request rules itself, as the Chromium engine does.
    var appliesRequestRules: Bool { engineKind == .chromium }
    private(set) var requestRules: [EngineRequestRule] = []
    var recordedRequests: [EngineRequestRecord] = []
    func setRequestRules(_ rules: [EngineRequestRule]) { requestRules = rules }
    func requestRecords(clearing: Bool) -> [EngineRequestRecord] {
        defer { if clearing { recordedRequests = [] } }
        return recordedRequests
    }
    func executeJavaScriptWithoutUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {}
    func postPageScriptMessage(_ json: String, toWorld world: String) {}
    func readableContent(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {}
    /// What a viewport capture returns, which the placeholder of a page shown elsewhere keeps; nil for none.
    var viewportImage: NSImage?
    func captureViewport(completion: @escaping (NSImage?) -> Void) { completion(viewportImage) }
    func captureFullPage(completion: @escaping (NSImage?) -> Void) {}
    func createPDF(completion: @escaping (Result<Data, Error>) -> Void) {}
    func exitFullscreen() {}
    func tryToClose(completion: @escaping (Bool) -> Void) { completion(true) }
}

/// Trusted input that sends nothing.
private final class InputDouble: EngineInput {
    func movePointer(to point: CGPoint, modifiers: EngineInputModifiers) throws {}
    func click(at point: CGPoint, count: Int, modifiers: EngineInputModifiers) throws {}
    func scroll(at point: CGPoint, deltaX: Double, deltaY: Double, modifiers: EngineInputModifiers) throws {}
    func press(_ key: EngineKey, modifiers: EngineInputModifiers) throws {}
    func insertText(_ text: String) throws {}
}

private final class MediaDouble: EngineMediaSession {
    weak var delegate: (any EngineMediaSessionDelegate)?
    let playbackState = EngineMediaPlaybackState.none
    let position: EngineMediaPosition? = nil
    let metadata: EngineMediaMetadata? = nil
    let canGoToNextTrack = false
    let canGoToPreviousTrack = false
    func play() {}
    func pause() {}
    func nextTrack() {}
    func previousTrack() {}
}

final class NavigationDouble: EngineNavigationController, EngineBackForwardList {
    /// The reloads asked for, in order: `reload` or `reloadWithoutCache`.
    private(set) var reloads: [String] = []
    /// The addresses `load` was asked for, in order.
    private(set) var loads: [URL?] = []
    var backForwardList: any EngineBackForwardList { self }
    let backList: [any EngineBackForwardListItem] = []
    func load(_ request: URLRequest) { loads.append(request.url) }
    func reload() { reloads.append("reload") }
    func reloadWithoutCache() { reloads.append("reloadWithoutCache") }
    func stop() {}
    func goBack() {}
    func goForward() {}
    func go(to item: any EngineBackForwardListItem) {}
}

/// The session's in-memory engine. Each call for a profile gets its own context. Pages report only the initial address.
final class SessionTestEngine: Engine, EngineApplication {
    let kind: EngineKind
    var unavailableStorageID: UUID?
    var persistentStorageIDs: [UUID?] = []
    var ephemeralStorageUnavailable = false
    init(kind: EngineKind = .webKit) { self.kind = kind }
    var engineKind: EngineKind { kind }
    var capabilities: Set<EngineCapability> = []
    var extensionRuntimeVersion: String?
    weak var delegate: (any EngineApplicationDelegate)?
    func makeApplication(configuration: EngineApplicationConfiguration) throws -> any EngineApplication { self }
    func removeStoredData(forStorage identifier: UUID, configuration: EngineApplicationConfiguration, completion: @escaping (Bool) -> Void) { completion(true) }
    func createBrowserContext(storageIdentifier: UUID?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        persistentStorageIDs.append(storageIdentifier)
        if let unavailableStorageID, unavailableStorageID == storageIdentifier {
            completion(.failure(CocoaError(.fileReadUnknown)))
        } else {
            let context = Context()
            personaContexts.append(context)
            completion(.success(context))
        }
    }
    var ephemeralContextCount = 0
    func createEphemeralBrowserContext(completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        ephemeralContextCount += 1
        if ephemeralStorageUnavailable {
            completion(.failure(EngineBrowserContextError.ephemeralStorageUnavailable))
        } else {
            completion(.success(Context()))
        }
    }
    /// For each private profile asked for with `runsExtensions`, the identity of the originating Persona's profile it was asked to be made of, or nil for none.
    private(set) var privateProfileOrigins: [ObjectIdentifier?] = []
    /// The profiles that `createBrowserContext` made, in order.
    private(set) var personaContexts: [any EngineBrowserContext] = []
    func createEphemeralBrowserContext(runsExtensions: Bool, of origin: (any EngineBrowserContext)?, completion: @escaping (Result<any EngineBrowserContext, Error>) -> Void) {
        privateProfileOrigins.append(origin.map { ObjectIdentifier($0) })
        createEphemeralBrowserContext(completion: completion)
    }
    var readCookies: (@escaping ([EngineCookie]) -> Void) -> Void = { $0([]) }
    /// Counts the times a browser of this engine emptied its HTTP cache.
    private(set) var httpCacheRemovals = 0
    /// Counts the times a browser of this engine forgot its HTTP sign-ins.
    private(set) var httpSignInRemovals = 0
    func createBrowser(context: any EngineBrowserContext) -> any EngineBrowser {
        let browser = Browser(kind: kind, readCookies: readCookies) { [weak self] in self?.httpCacheRemovals += 1 }
        browser.didRemoveHTTPSignIns = { [weak self] in self?.httpSignInRemovals += 1 }
        return browser
    }

    private final class Context: EngineBrowserContext {
        let downloads: any EngineDownloads = Downloads()
        let extensions: (any EngineExtensions)? = nil
        var preferences = EnginePreferences()
    }

    private final class Downloads: EngineDownloads {
        weak var delegate: (any EngineDownloadsDelegate)?
        let items: [any EngineDownloadItem] = []
    }

    private final class Browser: EngineBrowser {
        let kind: EngineKind
        let readCookies: (@escaping ([EngineCookie]) -> Void) -> Void
        let didRemoveHTTPCache: () -> Void
        init(kind: EngineKind, readCookies: @escaping (@escaping ([EngineCookie]) -> Void) -> Void, didRemoveHTTPCache: @escaping () -> Void) {
            self.kind = kind
            self.readCookies = readCookies
            self.didRemoveHTTPCache = didRemoveHTTPCache
        }
        var cookiesDidChange: (() -> Void)?
        func createWebContents(_ configuration: EngineWebContentsConfiguration) -> any EngineWebContents {
            PageDouble(url: configuration.initialURL, engine: kind, pageScripts: configuration.pageScripts)
        }
        func takeOwnership(of webContents: any EngineWebContents) {}
        func closeWebContents(_ webContents: any EngineWebContents) {}
        func closeAllWebContents() {}
        func allCookies(completion: @escaping ([EngineCookie]) -> Void) { readCookies(completion) }
        func setCookies(_ cookies: [EngineCookie], completion: @escaping () -> Void) { completion() }
        func removeCookies(where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping () -> Void) { completion() }
        func removeSiteData(for origins: [URL], completion: @escaping () -> Void) { completion() }
        func removeHTTPCache(completion: @escaping () -> Void) {
            didRemoveHTTPCache()
            completion()
        }
        var didRemoveHTTPSignIns: () -> Void = {}
        func removeHTTPSignIns(completion: @escaping () -> Void) {
            didRemoveHTTPSignIns()
            completion()
        }
    }
}
