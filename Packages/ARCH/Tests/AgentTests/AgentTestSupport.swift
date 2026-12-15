// What the agent tests share: a browser host with Personas and spaces in memory, a grant prompt and an authenticator that answer as told, a seal key in memory, a clock, a temporary folder for `agent.json`, the activity log, and the socket, and a client that runs its blocking calls off the main actor, where the service runs. The tests reach no Keychain, window, or Arch; the client is this test process, whose own code the service's peer check expects.
import AgentControl
import AI
import AppKit
import ARCHEngine
import Combine
import CryptoKit
import Darwin
import Foundation
import Security
import Testing
@testable import Agent

@MainActor final class FakeHost: AgentBrowserHost {
    var personas: [AgentPersonaInfo]
    var spacesByPersona: [UUID: [AgentSpaceInfo]]
    var tabs: [AgentTabInfo] = [] { didSet { reportPageChanges() } }
    private(set) var agentOnlyPersonaID: UUID?
    private(set) var madeAgentsPersonas = 0
    var personasDidChange: (() -> Void)?
    var userDocumentDidEnd: ((_ tabID: UUID, _ documentID: UUID) -> Void)?
    var userTabAddressDidChange: ((_ tabID: UUID) -> Void)?
    var agentTabDidReport: ((_ ownerID: UUID, _ tabID: UUID, _ report: AgentTabReport) -> Void)?
    var agentTabMayLoad: ((_ ownerID: UUID, _ tabID: UUID, _ url: URL, _ kind: AgentLoadKind) -> Bool)?
    var agentTabMayDownload: ((_ ownerID: UUID, _ tabID: UUID, _ url: URL) -> Bool)?
    var agentTabChoosesFiles: ((_ ownerID: UUID, _ tabID: UUID, _ chooser: AgentFileChooser) -> Void)?
    var agentTabDecides: ((_ ownerID: UUID, _ tabID: UUID, _ step: AgentPolicyStep) -> AgentDecision)?
    var agentPanel: AgentPanelModel?
    /// Real web contents behind some tabs, which the page script and captures reach, as in the page script tests.
    var webContents: [UUID: any EngineWebContents] = [:]
    /// The trusted input of some agent tabs, as `BrowserAgentHost` gives it.
    var inputs: [UUID: AgentTabInput] = [:]
    /// What the fake engine captures for a tab in place of its web contents' capture; a tab with neither captures nothing, as Chromium may for a tab no window shows.
    var captures: [UUID: NSImage] = [:]
    var onCapture: (() -> Void)?
    /// Tabs whose capture never answers, as a busy page's or one no window shows may not.
    var hangingCaptureTabIDs: Set<UUID> = []
    /// The apps that open links, by scheme.
    var appNames: [String: String] = ["mailto": "Mail"]
    var userTabIDs: Set<UUID> = []
    var downloads: [UUID: [AgentDownloadInfo]] = [:]
    private(set) var shownTabIDs: [UUID] = []
    /// The outside calls' cards the host showed on a tab or window, and the tabs `hand_to_user` brought forward with the focus, in order.
    private(set) var shownOutsideCards: [UUID] = []
    private(set) var focusedTabIDs: [UUID] = []
    private(set) var openedExternally: [URL] = []

    /// The pages the fake engine serves, by address, with their titles and text; any other address loads with an empty title and no text.
    var pages: [URL: (title: String, text: String)] = [:] { didSet { reportPageChanges() } }

    /// The callbacks of `observePage(of:_:)`, by token, which each change of the tabs or of what the pages show calls on the next turn, as the browser reports a tab's changes and a page's own change reports.
    private var pageObservers: [UUID: @MainActor () -> Void] = [:]

    func observePage(of tabID: UUID, _ changed: @escaping @MainActor () -> Void) -> AnyCancellable {
        let token = UUID()
        pageObservers[token] = changed
        return AnyCancellable { [weak self] in MainActor.assumeIsolated { self?.pageObservers[token] = nil } }
    }

    private func reportPageChanges() {
        guard !pageObservers.isEmpty else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.pageObservers.values.forEach { $0() } }
        }
    }

    /// Server redirects, by the address that answers with the next.
    var redirects: [URL: URL] = [:]
    /// Addresses whose load never finishes, as a page that keeps loading.
    var hangingAddresses: Set<URL> = []
    /// Addresses whose document commits, so that the tab's address changes, but never finishes loading, as a page that keeps one image request open.
    var committingAddresses: Set<URL> = []
    /// Addresses that fail to load, which leaves the tab on its page.
    var failingAddresses: Set<URL> = []
    /// Tabs whose page never answers a read, as while it shows a dialog.
    var silentTabIDs: Set<UUID> = []
    var pendingReads: [UUID: (Result<EngineReadableContent, any Error>) -> Void] = [:]
    /// Lets a test change the tab or turn after extraction, before the engine answers.
    var beforeReturningContent: (() -> Void)?
    var onPageScript: (() -> Void)?
    var pageScriptReplies: [String] = []
    /// How many page scripts ran with the user's gesture.
    var gestureScripts = 0
    var history: [AgentHistoryPage] = []
    private(set) var openedOwners: [AgentTabOwner] = []
    private(set) var closedTabIDs: [UUID] = []
    private(set) var navigations: [AgentNavigation] = []
    private var backList: [UUID: [URL]] = [:]

    nonisolated static let defaultPersona = AgentPersonaInfo(id: UUID(uuidString: "D59DAF4B-E372-4AF9-890E-455B8B3860F3")!, name: "Default")
    nonisolated static let workPersona = AgentPersonaInfo(id: UUID(), name: "Work")

    init() {
        personas = [Self.defaultPersona, Self.workPersona]
        spacesByPersona = [
            Self.defaultPersona.id: [AgentSpaceInfo(id: UUID(), name: "Home"), AgentSpaceInfo(id: UUID(), name: "Reading")],
            Self.workPersona.id: [AgentSpaceInfo(id: UUID(), name: "Office")],
        ]
    }

    func spaces(in personaID: UUID) -> [AgentSpaceInfo] { spacesByPersona[personaID] ?? [] }

    func tabs(withIDs ids: Set<UUID>) -> [AgentTabInfo] { tabs.filter { ids.contains($0.id) } }

    func agentTabs(of ownerID: UUID) -> [AgentTabInfo] { tabs.filter { $0.agentOwnerID == ownerID } }

    /// The private windows' sessions that are open, whose IDs stand in for a Persona in `userTabs(in:)`.
    var privateSessions: Set<UUID> = []

    func hasPrivateSession(_ id: UUID) -> Bool { privateSessions.contains(id) }
    /// The Persona and space each private window was opened from.
    var privateOrigins: [UUID: (personaID: UUID, spaceID: UUID?)] = [:]
    func privateSessionOrigin(_ id: UUID) -> (personaID: UUID, spaceID: UUID?)? { privateSessions.contains(id) ? privateOrigins[id] : nil }

    func openAgentTab(at url: URL, engine: EngineKind?, for owner: AgentTabOwner) -> AgentTabInfo? {
        let inPrivateSession = !owner.isPrivate && owner.privateSessionID != nil
        if inPrivateSession {
            guard owner.privateSessionID.map(privateSessions.contains) == true else { return nil }
        } else {
            guard spacesByPersona.values.contains(where: { $0.contains { $0.id == owner.spaceID } }) else { return nil }
        }
        openedOwners.append(owner)
        let isPrivate = owner.isPrivate || inPrivateSession
        let tab = AgentTabInfo(id: UUID(), spaceID: isPrivate ? nil : owner.spaceID, title: "", url: nil, isLoading: true, engine: engine ?? .webKit, agentOwnerID: owner.id, isPrivate: isPrivate)
        tabs.append(tab)
        load(url, in: tab.id)
        return tab
    }

    func navigate(_ tabID: UUID, _ navigation: AgentNavigation) {
        navigations.append(navigation)
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        switch navigation {
        case .load(let url): load(url, in: tabID)
        case .reload: if let url = tab.url { load(url, in: tabID, keepsHistory: true) }
        case .back:
            if let previous = backList[tabID]?.popLast() { load(previous, in: tabID, keepsHistory: true) }
        case .forward: break
        }
    }

    func closeAgentTab(_ tabID: UUID) {
        closedTabIDs.append(tabID)
        tabs.removeAll { $0.id == tabID }
    }

    func navigatePluginTab(_ tabID: UUID, _ navigation: AgentNavigation) -> Bool {
        guard tabs.contains(where: { $0.id == tabID }) else { return false }
        navigate(tabID, navigation)
        return true
    }

    func closePluginTab(_ tabID: UUID) -> Bool {
        guard tabs.contains(where: { $0.id == tabID }) else { return false }
        closeAgentTab(tabID)
        return true
    }

    /// The tabs whose page `loadPage(of:)` loaded, in order.
    var loadedPageTabIDs: [UUID] = []

    func loadPage(of tabID: UUID) async {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }), !tabs[index].isLoaded else { return }
        loadedPageTabIDs.append(tabID)
        tabs[index].isLoaded = true
    }

    /// The text of each same-origin frame of a page at an address, and its visible frames of other sites, which a watch's frame read finds.
    var pageFrames: [URL: (texts: [String], unread: Int)] = [:] { didSet { reportPageChanges() } }
    /// The visible password and code fields of a page at an address, which `hand_to_user`'s sign-in check reads.
    var signInFields: [URL: Int] = [:] { didSet { reportPageChanges() } }

    func readableContent(of tabID: UUID, limit: Int, completion: @escaping (Result<EngineReadableContent, any Error>) -> Void) {
        if silentTabIDs.contains(tabID) { pendingReads[tabID] = completion; return }
        guard let tab = tabs.first(where: { $0.id == tabID }), let url = tab.url else { return completion(.failure(EngineReadableContentError.unreadable)) }
        let text = pages[url]?.text ?? ""
        beforeReturningContent?()
        completion(.success(EngineReadableContent(url: url, title: tab.title, text: String(text.prefix(limit)), isTruncated: text.count > limit)))
    }

    func runPageScript(_ source: String, world: String, in tabID: UUID, completion: @escaping (Result<String?, any Error>) -> Void) {
        onPageScript?()
        guard !silentTabIDs.contains(tabID) else { return }
        if !pageScriptReplies.isEmpty { return completion(.success(pageScriptReplies.removeFirst())) }
        // A page without a web view has no frames, unless `pageFrames` names some, as a watch's frame read finds them.
        if webContents[tabID] == nil, source.contains(#""op":"frameText""#), let url = tabs.first(where: { $0.id == tabID })?.url {
            let frames = pageFrames[url] ?? (texts: [], unread: 0)
            let reply: [String: Any] = ["url": url.absoluteString, "frames": frames.texts, "unread": frames.unread]
            return completion(.success(String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self)))
        }
        // A page without a web view shows the sign-in fields `signInFields` names for its address, none otherwise.
        if webContents[tabID] == nil, source.contains(#""op":"signInFields""#), let url = tabs.first(where: { $0.id == tabID })?.url {
            let reply: [String: Any] = ["url": url.absoluteString, "fields": signInFields[url] ?? 0]
            return completion(.success(String(decoding: try! JSONSerialization.data(withJSONObject: reply), as: UTF8.self)))
        }
        guard let contents = webContents[tabID] else { return completion(.failure(EngineReadableContentError.unreadable)) }
        contents.executeJavaScript(source, inWorld: world, completion: completion)
    }

    /// The frames of a tab's real web contents, which its page script reaches as the browser's do.
    func pageFrames(of tabID: UUID, completion: @escaping ([EngineFrame]) -> Void) {
        guard let contents = webContents[tabID], !silentTabIDs.contains(tabID) else { return completion([]) }
        contents.subframes(completion: completion)
    }

    func runPageScript(_ source: String, world: String, in tabID: UUID, frame: String, userGesture: Bool, completion: @escaping (Result<String?, any Error>) -> Void) {
        onPageScript?()
        guard !silentTabIDs.contains(tabID) else { return }
        guard let contents = webContents[tabID] else { return completion(.failure(EngineFrameError())) }
        if userGesture { gestureScripts += 1 }
        contents.executeJavaScript(source, inWorld: world, inFrame: frame, withUserGesture: userGesture, completion: completion)
    }

    /// Runs as `runPageScript` does, through the web view's evaluation with the user's gesture where the tab has one.
    func runPageScriptWithUserGesture(_ source: String, world: String, in tabID: UUID, completion: @escaping (Result<String?, any Error>) -> Void) {
        guard let contents = webContents[tabID], pageScriptReplies.isEmpty, !silentTabIDs.contains(tabID) else { return runPageScript(source, world: world, in: tabID, completion: completion) }
        onPageScript?()
        gestureScripts += 1
        contents.executeJavaScriptWithUserGesture(source, inWorld: world, completion: completion)
    }

    func capture(_ tabID: UUID, fullPage: Bool, completion: @escaping (NSImage?) -> Void) {
        onCapture?()
        guard !hangingCaptureTabIDs.contains(tabID) else { return }
        if let image = captures[tabID] { return completion(image) }
        guard let contents = webContents[tabID] else { return completion(nil) }
        if fullPage { contents.captureFullPage(completion: completion) } else { contents.captureViewport(completion: completion) }
    }

    func trustedInput(of tabID: UUID) -> AgentTabInput? { inputs[tabID] }

    /// The Persona of a user tab of another Persona than the default one; a tab not named here belongs to every Persona, as tests before tab ranges expect.
    var userTabPersonas: [UUID: UUID] = [:]

    func userTabs(in personaID: UUID) -> [AgentTabInfo] {
        tabs.filter { userTabIDs.contains($0.id) && $0.agentOwnerID == nil && (userTabPersonas[$0.id].map { $0 == personaID } ?? true) }
    }

    func showTab(_ tabID: UUID) { shownTabIDs.append(tabID) }

    /// The addresses of the Arch internal pages that the fake browser's address bar opens, and the pages it showed.
    var internalPageAddresses: Set<String> = ["flags://"]
    private(set) var shownInternalPages: [String] = []
    func internalPageAddress(_ text: String) -> String? { internalPageAddresses.contains(text) ? text : nil }
    func showInternalPage(_ text: String) -> String? {
        guard internalPageAddresses.contains(text) else { return nil }
        shownInternalPages.append(text)
        return text
    }

    /// Whether `handAgentTab` takes the tab, as the browser does for an agent tab in a small window or the agent panel; off by default, where hand_to_user shows the tab with `showTab`.
    var handsAgentTabs = false
    private(set) var handedTabs: [(tabID: UUID, place: AgentHandOffPlace)] = []
    private(set) var returnedTabIDs: [UUID] = []
    func handAgentTab(_ tabID: UUID, to place: AgentHandOffPlace) -> (@MainActor () -> Void)? {
        guard handsAgentTabs, place != .mainWindow else { return nil }
        handedTabs.append((tabID, place))
        return { [weak self] in self?.returnedTabIDs.append(tabID) }
    }

    func agentDownloads(of ownerID: UUID) -> [AgentDownloadInfo] { downloads[ownerID] ?? [] }

    func appName(forOpening url: URL) -> String? { url.scheme.flatMap { appNames[$0] } }

    func openExternally(_ url: URL) { openedExternally.append(url) }

    func showOutsideCard(_ approval: AgentApproval) { shownOutsideCards.append(approval.id) }

    func focusHandedTab(_ tabID: UUID) { focusedTabIDs.append(tabID) }

    /// The Personas whose history `searchHistory(_:limit:in:)` was asked for, in order.
    var historySearchPersonas: [UUID] = []

    func searchHistory(_ query: String, limit: Int, in persona: UUID) async -> [AgentHistoryPage] {
        historySearchPersonas.append(persona)
        return Array(history.filter { $0.url.absoluteString.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query) }.prefix(limit))
    }

    /// Loads `url` on the next turn, as an engine answers: it asks before the address and each redirect hop, then commits the last one, which changes the tab's address and document, and reports the document once it finishes, or reports only the stop when a hop was refused or the load failed.
    func load(_ url: URL, in tabID: UUID, keepsHistory: Bool = false) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[index].isLoading = true
        let owner = tabs[index].agentOwnerID
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                var address = url
                var kind = AgentLoadKind.navigation
                while true {
                    if let owner, agentTabMayLoad?(owner, tabID, address, kind) == false { return stop(tabID) }
                    guard let next = redirects[address] else { break }
                    address = next
                    kind = .redirect
                }
                guard !hangingAddresses.contains(address) else { return }
                guard !failingAddresses.contains(address) else { return stop(tabID) }
                guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
                if !keepsHistory, let current = tabs[index].url { backList[tabID, default: []].append(current) }
                tabs[index].url = address
                tabs[index].documentID = UUID()
                if let owner { agentTabDidReport?(owner, tabID, .addressChanged(address)) }
                guard !committingAddresses.contains(address) else { return }
                tabs[index].title = pages[address]?.title ?? ""
                tabs[index].isLoading = false
                tabs[index].canGoBack = !(backList[tabID] ?? []).isEmpty
                if let owner {
                    agentTabDidReport?(owner, tabID, .loaded(url: address, title: tabs[index].title))
                    agentTabDidReport?(owner, tabID, .stoppedLoading)
                }
            }
        }
    }

    /// A server redirect of the navigation that still loads in `tabID`, asked about as an engine asks before the hop's request, which stops the navigation when the monitor refuses it; says whether it may go on.
    @discardableResult
    func redirect(_ tabID: UUID, to url: URL) -> Bool {
        guard let owner = tabs.first(where: { $0.id == tabID })?.agentOwnerID else { return false }
        guard agentTabMayLoad?(owner, tabID, url, .redirect) != false else {
            stop(tabID)
            return false
        }
        return true
    }

    private func stop(_ tabID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        tabs[index].isLoading = false
        if let owner = tabs[index].agentOwnerID { agentTabDidReport?(owner, tabID, .stoppedLoading) }
    }

    /// A page in `openerID` opens a tab at `url`, which joins the opener's folder, as `Browsing` reports it.
    @discardableResult
    func openPopup(from openerID: UUID, at url: URL) -> UUID? {
        guard let opener = tabs.first(where: { $0.id == openerID }), let owner = opener.agentOwnerID else { return nil }
        let popup = AgentTabInfo(id: UUID(), spaceID: opener.spaceID, title: "", url: nil, isLoading: true, engine: opener.engine, agentOwnerID: owner)
        tabs.append(popup)
        guard agentTabMayLoad?(owner, openerID, url, .popup) != false else {
            tabs.removeAll { $0.id == popup.id }
            return nil
        }
        agentTabDidReport?(owner, openerID, .opened(tab: popup.id))
        load(url, in: popup.id)
        return popup.id
    }

    /// The user drags the tab out of its agent folder.
    func takeOver(_ tabID: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }), let owner = tabs[index].agentOwnerID else { return }
        tabs[index].agentOwnerID = nil
        agentTabDidReport?(owner, tabID, .takenOver)
    }

    /// A file chooser that a page in an agent tab opens, as `Browsing` hands it over, whose panel the test answers (`FakeChooserPanel`).
    @discardableResult
    func chooseFiles(_ request: EngineFileChooserRequest, asker: String, in tabID: UUID, panel: FakeChooserPanel) -> AgentFileChooser? {
        guard let owner = tabs.first(where: { $0.id == tabID })?.agentOwnerID else { return nil }
        let chooser = AgentFileChooser(request: request, asker: asker, answer: { panel.received.append($0) })
        agentTabChoosesFiles?(owner, tabID, chooser)
        return chooser
    }

    /// What `Browsing` reports from an agent tab.
    func report(_ report: AgentTabReport, in tabID: UUID) {
        guard let owner = tabs.first(where: { $0.id == tabID })?.agentOwnerID else { return }
        agentTabDidReport?(owner, tabID, report)
    }

    func makeAgentsPersona() -> UUID {
        madeAgentsPersonas += 1
        let persona = AgentPersonaInfo(id: UUID(), name: "Agents")
        personas.append(persona)
        spacesByPersona[persona.id] = [AgentSpaceInfo(id: UUID(), name: "Personal")]
        return persona.id
    }

    func makeAgentSpace(in personaID: UUID, named name: String) -> AgentSpaceInfo? {
        guard personas.contains(where: { $0.id == personaID }) else { return nil }
        let space = AgentSpaceInfo(id: UUID(), name: name)
        spacesByPersona[personaID, default: []].append(space)
        return space
    }

    func setAgentOnlyPersona(_ id: UUID?) { agentOnlyPersonaID = id }

    /// The front main window, which the fake host has only when a test gives it one.
    var sheetWindow: NSWindow?

    func windowForSheet() -> NSWindow? { sheetWindow }

    func deletePersona(_ id: UUID) {
        personas.removeAll { $0.id == id }
        spacesByPersona[id] = nil
        personasDidChange?()
    }
}

/// What a file chooser's page received in the tests, with the windows and closes a panel would have had, which no chooser shows now.
@MainActor final class FakeChooserPanel {
    private(set) var windows: [NSWindow] = []
    private(set) var closed = 0
    /// What the page received from each chooser: file addresses, or nil for no file.
    var received: [[URL]?] = []
    private var answer: (([URL]?) -> Void)?

    /// The user's pick in the panel, or Cancel for nil.
    func pick(_ urls: [URL]?) {
        answer?(urls)
        answer = nil
    }
}

/// A runner on a CLI that records what the session sends and emits the events a test gives it.
@MainActor final class FakeRunner: AgentCommandLineRunning {
    let request: AIAgentSessionRequest
    let events: AsyncThrowingStream<AIAgentEvent, any Error>
    private let continuation: AsyncThrowingStream<AIAgentEvent, any Error>.Continuation
    var processID: pid_t?
    var processDidStart: ((pid_t) -> Void)?
    var toolPermission: ((AIAgentToolPermission) async -> AIAgentToolPermission.Answer)?
    private(set) var sent: [String] = []
    private(set) var stops = 0
    private(set) var endedKeepingThread: Bool?
    private(set) var activeToolCalls = 0
    private(set) var toolCalls = 0
    private(set) var reportedTools: [[String]] = []
    /// Whether the agent has an archive of its own, as Codex does, and how often the session asked it to archive.
    var archivesThread = false
    private(set) var archiveRequests = 0

    func archiveThread() async -> Bool {
        archiveRequests += 1
        return archivesThread
    }

    init(request: AIAgentSessionRequest) {
        self.request = request
        (events, continuation) = AsyncThrowingStream.makeStream()
    }

    /// The CLI process starts, as `posix_spawn` returns.
    func startProcess(_ processID: pid_t) {
        self.processID = processID
        processDidStart?(processID)
    }

    func emit(_ event: AIAgentEvent) {
        continuation.yield(event)
    }

    func fail(_ error: AIError) {
        continuation.finish(throwing: error)
    }

    func checkMessage(_ message: String) throws {}

    func send(_ message: String) throws {
        try checkMessage(message)
        sent.append(message)
    }

    func stop() { stops += 1 }

    /// The models the session chose for later messages, in order.
    private(set) var modelChanges: [AIModelRef] = []

    func changeModel(to ref: AIModelRef) throws { modelChanges.append(ref) }

    /// How long `end` takes, as Codex's thread deletion can.
    var endDelay: Duration?
    var willEnd: (() -> Void)?

    func end(keepingThread: Bool) async {
        willEnd?()
        endedKeepingThread = keepingThread
        if let endDelay { try? await Task.sleep(for: endDelay) }
        processID = nil
        continuation.finish()
    }

    func toolCallDidStart() {
        activeToolCalls += 1
        toolCalls += 1
    }

    func toolCallDidEnd() { activeToolCalls -= 1 }

    func toolListDidChange(_ tools: [String]) { reportedTools.append(tools) }

    func endProcesses() { processID = nil }
}

/// Answers each sheet with the next of `answers`, or Don't Allow once they run out; while `holdsAnswers` is set, a sheet waits for `release()`, as one the user has not answered yet.
@MainActor final class FakePrompt: AgentGrantPrompting {
    var answers: [AgentGrantChoice?] = []
    var holdsAnswers = false
    private(set) var requests: [AgentGrantRequest] = []
    /// Each waiting sheet, resumed with whether it is answered.
    private var held: [UUID: CheckedContinuation<Bool, Never>] = [:]
    /// Sheets closed because their asking task was cancelled.
    private(set) var cancelledCount = 0

    func ask(_ request: AgentGrantRequest) async -> AgentGrantChoice? {
        requests.append(request)
        if holdsAnswers {
            let id = UUID()
            let answered = await withTaskCancellationHandler {
                await withCheckedContinuation { held[id] = $0 }
            } onCancel: {
                Task { @MainActor in
                    if let waiting = self.held.removeValue(forKey: id) {
                        self.cancelledCount += 1
                        waiting.resume(returning: false)
                    }
                }
            }
            if !answered { return nil }
        }
        return answers.isEmpty ? nil : answers.removeFirst()
    }

    /// Answers the sheets that wait.
    func release() {
        holdsAnswers = false
        let waiting = held.values
        held = [:]
        waiting.forEach { $0.resume(returning: true) }
    }

    /// Closes the sheets that wait, as AppKit's sheets end without a choice.
    func cancelAll() {
        let waiting = held.values
        held = [:]
        waiting.forEach { $0.resume(returning: false) }
    }
}

final class FakeAuthenticator: AgentAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var _answer = true
    private var _count = 0
    private var _reasons: [String] = []

    var answer: Bool {
        get { lock.withLock { _answer } }
        set { lock.withLock { _answer = newValue } }
    }

    var count: Int { lock.withLock { _count } }
    /// The reasons the prompts gave, in order.
    var reasons: [String] { lock.withLock { _reasons } }

    func authenticate(reason: String) async -> Bool {
        lock.withLock {
            _count += 1
            _reasons.append(reason)
            return _answer
        }
    }
}

/// A seal key and its generation in memory; `failure` makes it act as a Keychain that does not give the key.
final class MemoryKeys: AgentSealKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: AgentSealKey?
    private var _failure: String?

    init(key: SymmetricKey? = nil) {
        stored = key.map { AgentSealKey(key: $0) }
    }

    var failure: String? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }

    var key: SymmetricKey? { lock.withLock { stored?.key } }
    /// The generation of the last write recorded.
    var generation: Int? { lock.withLock { stored?.generation } }

    func key() async throws -> AgentSealKey? {
        try lock.withLock {
            if let failure = _failure { throw TestKeyError(message: failure) }
            return stored
        }
    }

    func keyCreatingIfNeeded() async throws -> AgentSealKey {
        try lock.withLock {
            if let failure = _failure { throw TestKeyError(message: failure) }
            if let stored { return stored }
            let key = AgentSealKey(key: SymmetricKey(size: .bits256))
            stored = key
            return key
        }
    }

    func record(_ key: AgentSealKey) async throws {
        try lock.withLock {
            if let failure = _failure { throw TestKeyError(message: failure) }
            stored = key
        }
    }
}

struct TestKeyError: LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

/// The code directory hash of this test process's running code, which the service's check expects when the client is this process.
func ownCodeHash() throws -> Data {
    var code: SecCode?
    try #require(SecCodeCopySelf([], &code) == errSecSuccess)
    var information: CFDictionary?
    try #require(SecCodeCopySigningInformation(unsafeBitCast(code!, to: SecStaticCode.self), [], &information) == errSecSuccess)
    return try #require((information as? [String: Any])?[kSecCodeInfoUnique as String] as? Data)
}

/// A mutable value that `@Sendable` closures can read, such as the identity a test hands the service.
final class Shared<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value

    init(_ value: Value) {
        _value = value
    }

    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }
}

@MainActor final class Harness {
    let folder: URL
    let location: AgentSocketLocation
    let host = FakeHost()
    let prompt = FakePrompt()
    let authenticator = FakeAuthenticator()
    let keys: MemoryKeys
    var now = Date(timeIntervalSince1970: 2_000_000_000)
    let identity = Shared(AgentClientIdentity(key: .signed(identifier: "com.example.agent", team: "ABCDE12345"), name: "agent", executablePath: "/Applications/Agent.app/Contents/MacOS/agent", host: "Agent", isInterpreter: false))
    let processStarts = Shared<[pid_t: AgentProcessStart]>([:])
    /// The process table the tickets' ancestry check reads.
    let processRecords = Shared<[pid_t: AgentProcessRecord]>([:])
    /// The runners the service started, in order, and the requests it started them with.
    private(set) var runners: [FakeRunner] = []
    private(set) var requests: [AIAgentSessionRequest] = []
    var sessionRoute: (AIModelRef?) throws -> AIAgentSessionRoute = { _ in .commandLine }
    var apiClient: any AIClient = ScriptedClient { _ in [] }
    var agentModels = [AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet"), AIModelRef(provider: AIProviderID(rawValue: "codex"), model: "gpt-6")]
    /// How long the services' calls wait for the user before they answer `approvalPending`, when not the default.
    var answerWait: TimeInterval?
    /// The client that writes titles and task suggestions, and the sites suggestions may send.
    var titleClient: (any AIClient)?
    var suggestsTasks: @MainActor (URL) -> Bool = { _ in true }
    private(set) var attentionOwners: [UUID] = []
    /// The sound effects the service asked for, in order, instead of playing them.
    private(set) var sounds: [AgentSoundMoment] = []
    private(set) var soundOwners: [UUID] = []
    var services: [AgentService] = []

    init(keys: MemoryKeys = MemoryKeys()) throws {
        // Short, so that the socket's path fits `sun_path`.
        folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agt-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        location = AgentSocketLocation(path: folder.appendingPathComponent("Agent/control.sock").path, isInTemporaryFolder: true)
        self.keys = keys
    }

    func cleanUp() {
        services.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: folder)
    }

    var settingsURL: URL { folder.appendingPathComponent("agent.json") }

    /// Checks that pass for this test process's own code, with `readPeer` in place of the kernel's report when given.
    func checks(expectedHash: Data?, readPeer: (@Sendable (Int32) throws -> AgentPeer)? = nil) -> AgentEndpoint.PeerChecks {
        let check = AgentPeerCheck(expectedHash: expectedHash)
        return AgentEndpoint.PeerChecks(read: readPeer ?? { try AgentPeer.read(socket: $0) }, verify: { try check.verify($0) })
    }

    func makeService(checks: AgentEndpoint.PeerChecks? = nil, providerMessage: @escaping @MainActor (AIError) -> String = { $0.localizedDescription }) throws -> AgentService {
        let identity = identity
        let starts = processStarts
        let records = processRecords
        let sessionsFolder = folder.appendingPathComponent("sessions", isDirectory: true)
        var dependencies = AgentService.Dependencies(
            location: location,
            keys: keys,
            peerChecks: try checks ?? self.checks(expectedHash: ownCodeHash()),
            identify: { _ in identity.value },
            processStart: { starts.value[$0] },
            prompt: prompt,
            authenticator: authenticator,
            // A report that arrives after the test, such as a refused peer's, reads the clock of a harness that is gone.
            now: { [weak self] in self?.now ?? Date() },
            processRecord: { records.value[$0] },
            startRunner: { [unowned self] request in
                let runner = FakeRunner(request: request)
                self.runners.append(runner)
                self.requests.append(request)
                return runner
            },
            sessionRoute: { [unowned self] in try self.sessionRoute($0) },
            apiClient: apiClient,
            mcpExecutable: URL(fileURLWithPath: "/Applications/Arch.app/Contents/Helpers/arch-mcp"),
            sessionFolder: { sessionsFolder.appendingPathComponent($0.uuidString, isDirectory: true) },
            // A closing panel can finish a model refresh after its test fixture has gone.
            agentModels: { [weak self] in self?.agentModels ?? [] },
            subscriptionToolName: { ["codex": "Codex", "claude": "Claude Code"][$0.rawValue] },
            sound: { [weak self] moment, ownerID in
                self?.sounds.append(moment)
                self?.soundOwners.append(ownerID)
            })
        dependencies.providerMessage = providerMessage
        dependencies.attention = { [weak self] ownerID in self?.attentionOwners.append(ownerID) }
        if let answerWait { dependencies.answerWait = answerWait }
        dependencies.titleClient = titleClient
        dependencies.suggestsTasks = suggestsTasks
        let service = AgentService(directory: folder, host: host, version: "9.9.9", dependencies: dependencies)
        services.append(service)
        return service
    }

    /// Makes `processID` a child of `parent`, which started at `start`, in the process table the ticket check reads.
    func addProcess(_ processID: pid_t, parent: pid_t, start: AgentProcessStart = AgentProcessStart(seconds: 1_000, microseconds: 0)) {
        processRecords.value[processID] = AgentProcessRecord(processID: processID, parentID: parent, start: start)
    }

    /// A service whose settings are read and whose outside access is on, with Ask for Touch ID When Allowing Programs on, so that the grant tests see the Touch ID a choice needs.
    func makeOpenService(checks: AgentEndpoint.PeerChecks? = nil) async throws -> AgentService {
        let service = try makeService(checks: checks)
        try await settled(service)
        try await service.setAllowsOutsideClients(true)
        service.setGrantsAskForTouchID(true)
        return service
    }

    /// Waits until the service has checked `agent.json`.
    func settled(_ service: AgentService) async throws {
        try await waitUntil { service.state != .reading }
    }

    var socketExists: Bool {
        var status = stat()
        return lstat(location.path, &status) == 0
    }
}

extension AgentSession {
    /// The pages the latest finished turn read, as the panel lists them: under that turn's last reply, or under its footer when it had none.
    var latestTurnPagesRead: [AgentReadPage]? {
        func isUser(_ item: AgentTranscriptItem) -> Bool { if case .user = item.kind { return true }; return false }
        func isReply(_ item: AgentTranscriptItem) -> Bool { if case .reply = item.kind { return true }; return false }
        guard let footer = items.lastIndex(where: { if case .turnFooter = $0.kind { return true }; return false }) else { return nil }
        let start = items[..<footer].lastIndex(where: isUser) ?? 0
        return (items[start...footer].last(where: isReply) ?? items[footer]).pagesRead
    }
}

/// Polls on the main actor, which lets the endpoint's reports in, and returns as soon as the condition holds; the 60 seconds only end a wait that never comes true, so that a loaded machine does not fail it.
@MainActor func waitUntil(_ condition: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(60)
    while clock.now < deadline {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    if condition() { return }
    Issue.record("A condition did not come true within 60 seconds.")
}

/// A client that runs each blocking call on a thread of its own, so that the main actor stays free for the service.
final class TestClient: @unchecked Sendable {
    let connection: AgentControlConnection

    init(_ location: AgentSocketLocation, check: @escaping (Int32) throws -> AgentPeer = { try AgentPeer.read(socket: $0) }) throws {
        connection = try AgentControlConnection(location: location, check: check)
    }

    /// Says `hello` as `arch-cli`, or as `arch-mcp --session` when it presents a ticket, as only that client does.
    func hello(protocol version: Int = AgentControlProtocol.version, ticket: String? = nil, client: AgentControl.AgentClientKind? = nil) async throws -> AgentHelloAnswer {
        let kind = client ?? (ticket == nil ? .cli : .mcp)
        return try await Task.detached { try self.connection.hello(AgentHello(protocol: version, client: kind, version: "9.9.9", ticket: ticket), timeout: 5) }.value
    }

    func callTool(_ name: String, _ arguments: [String: AgentJSON] = [:], timeout: TimeInterval = 5) async throws -> AgentToolResult {
        try await Task.detached { try self.connection.callTool(AgentToolCall(name: name, arguments: arguments), timeout: timeout) }.value
    }

    func call(_ method: String, params: AgentJSON? = nil) async throws -> AgentJSON {
        try await Task.detached { try self.connection.call(method, params: params, timeout: 5) }.value
    }

    func receive() async throws -> AgentRPCMessage {
        try await Task.detached { try self.connection.receive(timeout: 5) }.value
    }
}

/// The tools of the catalog's areas after the core tools (plugins, storage, Arch's state, history and downloads, settings, hooks, network), in catalog order, which the lists of served tools carry after the sidebar's; Read Only keeps those that read.
enum AreaTools {
    static let all = AgentToolCatalog.pluginTools + AgentToolCatalog.storageTools + AgentToolCatalog.appTools + AgentToolCatalog.historyTools + AgentToolCatalog.settingsTools + AgentToolCatalog.grantTools + AgentToolCatalog.hookTools + AgentToolCatalog.networkTools
    static let acting = all.map(\.name)
    static let readOnly = all.filter { $0.toolClass == .reads || $0.traits.contains(.allowedInReadOnly) }.map(\.name)
}
