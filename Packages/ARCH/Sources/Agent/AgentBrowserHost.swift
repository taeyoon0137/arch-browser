// What the agents' service needs from the browser (docs/agents.md, Parts and modules): Personas, spaces, tabs in sidebar order, the Agents Persona, a window for the grant sheet, the agent tabs with what happens in them, the page script, captures, and trusted input that snapshots, actions, and screenshots use, the user's tabs that `request_tab` offers, the downloads and file choosers of agent tabs, and the agent panel's place in the windows. `Browsing` implements it as `BrowserAgentHost`, so that `Agent` depends on neither `Browsing` nor `Plugins`.
import AppKit
import ARCHEngine
import Combine
import Foundation

/// The ID and display name of a Persona available to an agent.
public struct AgentPersonaInfo: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// The ID and display name of a space available to an agent.
public struct AgentSpaceInfo: Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String

    public init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

/// A tab's document, location, loading state, engine, and agent owner as the host reports them.
public struct AgentTabInfo: Identifiable, Equatable, Sendable {
    public var id: UUID
    /// Changes when a different document commits, including a reload of the same address.
    public var documentID: UUID
    public var spaceID: UUID?
    /// The title the sidebar shows.
    public var title: String
    public var url: URL?
    public var isLoading: Bool
    /// A restored or unloaded tab has no current engine document to review.
    public var isLoaded: Bool
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var engine: EngineKind
    /// The agent session or outside client's grant whose agent folder holds the tab, or nil for a tab of the user's.
    public var agentOwnerID: UUID?
    /// A tab of a private window's in-memory session: an agent reaches one only as its own agent tab or, in a session started in that private window, as one of that window's tabs.
    public var isPrivate: Bool

    public init(id: UUID, spaceID: UUID?, title: String, url: URL?, isLoading: Bool, canGoBack: Bool = false, canGoForward: Bool = false, engine: EngineKind, agentOwnerID: UUID? = nil, documentID: UUID = UUID(), isLoaded: Bool = true, isPrivate: Bool = false) {
        self.id = id
        self.documentID = documentID
        self.spaceID = spaceID
        self.title = title
        self.url = url
        self.isLoading = isLoading
        self.isLoaded = isLoaded
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.engine = engine
        self.agentOwnerID = agentOwnerID
        self.isPrivate = isPrivate
    }

    /// Whether the user can share the tab with an agent: any tab of theirs with an address, on any site and with any scheme; a private or unloaded tab as well, since reading one loads it.
    var canShareWithAgent: Bool { agentOwnerID == nil && url != nil }

    /// Checks the tab ID, document ID, and URL before reusing reviewed content.
    func showsSameDocument(as other: Self) -> Bool {
        id == other.id && documentID == other.documentID && url == other.url
    }
}

/// Whose agent tabs these are: an outside client's grant, or an in-app session, whose folder takes the session's title (docs/agents.md, In the browser ▸ Agent folders). Its tabs sit in one agent folder named `folderName` among the open tabs of the space `spaceID`.
public struct AgentTabOwner: Equatable, Sendable {
    /// The grant's or session's ID, which the agent folder keeps as its `agentSessionID`.
    public var id: UUID
    public var spaceID: UUID
    public var folderName: String
    /// Opens independent, in-memory storage without a Persona, space, or agent folder.
    public var isPrivate: Bool
    /// Opens an internal tab without a row in the sidebar, for checking pages; it stays in the agent folder and closes with it.
    public var isHidden: Bool
    /// The private window's session the tab opens in, sharing that window's in-memory storage, for a session started in a private window; nil otherwise. Unless `isPrivate` asks for storage of its own, the tab opens in this session.
    public var privateSessionID: UUID?

    public init(id: UUID, spaceID: UUID, folderName: String, isPrivate: Bool = false, isHidden: Bool = false, privateSessionID: UUID? = nil) {
        self.id = id
        self.spaceID = spaceID
        self.folderName = folderName
        self.isPrivate = isPrivate
        self.isHidden = isHidden
        self.privateSessionID = privateSessionID
    }
}

/// A navigation the agent asks an owned tab to perform.
public enum AgentNavigation: Equatable, Sendable {
    case load(URL)
    case back
    case forward
    case reload
}

/// What the host asks `agentTabMayLoad` about: a main frame navigation of an agent tab as it starts, a server redirect of one before the hop's request, or the first address of a tab a page in it opened. The mode decides each; rule P13 checks only redirects, since a popup or a page's own navigation is no hop of the agent's.
public enum AgentLoadKind: Equatable, Sendable {
    case navigation
    case redirect
    case popup
}

/// What `Browsing` reports from an agent tab for its agent's next result (docs/agents.md, Tools ▸ Results), including what rules P6 and P8 to P11 did there.
public enum AgentTabReport: Equatable, Sendable {
    /// The main frame's address changed: a navigation started or committed a document there, before it finishes loading, or the page changed its address within the document. It is no event of its own; the tool host counts a new page from it.
    case addressChanged(URL?)
    /// The main frame finished loading a document, at this address and title.
    case loaded(url: URL?, title: String)
    /// The tab stopped loading, as when a load finished, failed, or was stopped. It is no event of its own; waits read it.
    case stoppedLoading
    /// A page in the tab opened the tab `tab`, which joined the agent folder in the opener's engine.
    case opened(tab: UUID)
    /// The tab closed other than through `closeAgentTab(_:)`: the user or its page closed it.
    case closed
    /// The user took the tab over, by moving it out of its agent folder or keeping the folder's tabs, so that it is the user's.
    case takenOver
    /// Rule P8 denied a permission request without asking.
    case permissionDenied([EnginePermissionType])
    /// The session's mode granted a permission request (P8).
    case permissionGranted([EnginePermissionType])
    /// The session's mode accepted a dialog, with the page's text and, for a prompt, the text Arch answered with (P9).
    case dialogAccepted(AgentDialogKind, message: String, frame: URL? = nil)
    /// Rule P9: a dialog waits for the user on Arch's own card over the tab, with the page's text and the origin of the frame that shows it, or the site for a sign-in.
    case dialogWaiting(AgentDialogKind, message: String, frame: URL? = nil)
    /// Read Only closed a page's dialog without showing it: a confirm as Cancel, a prompt with no answer, and a leave-page question by leaving (P9).
    case dialogDismissed(AgentDialogKind, message: String, frame: URL? = nil)
    /// Rule P10 dismissed an alert, with its text and the origin of the frame that showed it.
    case alertDismissed(message: String, frame: URL? = nil)
    /// Rule P6: a page started a download from this address, which waits for the user, since `agentTabMayDownload` did not allow it.
    case downloadAsked(URL)
    /// A download from this address that the user allowed started.
    case downloadStarted(URL)
    /// Rule P11: a page opened this link to another app, which waits for the user.
    case externalAppAsked(URL)
}

/// The kind of page dialog that waits for the user on an agent tab.
public enum AgentDialogKind: String, Equatable, Sendable {
    case confirm
    case prompt
    /// HTTP authentication that the agent may answer with answer_sign_in, as the session's mode allows.
    case signInForAgent
    case leavePage
    case signIn
    /// A page's passkey request, which only the user can answer.
    case passkey
    /// A page's federated sign-in request, which only the user can answer.
    case federatedSignIn
}

/// A download an agent tab started, as `list_downloads` shows it: no path.
public struct AgentDownloadInfo: Equatable, Sendable {
    /// The tab that started the download, retained after that tab closes.
    public var sourceTabID: UUID?
    public var name: String
    public var completedBytes: Int64
    public var totalBytes: Int64
    public var state: EngineDownloadState

    public init(name: String, completedBytes: Int64, totalBytes: Int64, state: EngineDownloadState, sourceTabID: UUID? = nil) {
        self.sourceTabID = sourceTabID
        self.name = name
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.state = state
    }
}

/// A file chooser that a page in an agent tab opened, whatever started it, which waits for the user's answer on a P7 card before any panel opens (docs/agents.md, Rules). `Browsing` makes it with the request, who asks as Arch's panel names it, and Arch's panel. It ends once, and the page receives only what the user picks in that panel.
@MainActor public final class AgentFileChooser {
    public let request: EngineFileChooserRequest
    /// Who asks, as Arch's panel names it (`FileChooserPanel.asker(of:)`): from the request's `origin` and `pageOrigin`, never from the tab's address.
    public let asker: String
    /// Whether the page has its answer.
    public private(set) var hasEnded = false
    /// Set by the tool host: the chooser ended without its card, as when the tab loaded another document or closed, so the card goes.
    var didEnd: (() -> Void)?
    /// Shows Arch's panel for the request as a sheet on the window and answers with what the user chose, or nil for Cancel; returns what closes the panel with Cancel.
    private let present: (NSWindow, @escaping ([URL]?) -> Void) -> () -> Void
    private let answer: ([URL]?) -> Void
    private var closePanel: (() -> Void)?
    private var isEnding = false

    public init(request: EngineFileChooserRequest, asker: String, present: @escaping (NSWindow, @escaping ([URL]?) -> Void) -> () -> Void, answer: @escaping ([URL]?) -> Void) {
        self.request = request
        self.asker = asker
        self.present = present
        self.answer = answer
    }

    /// Whether Arch's panel for the chooser is showing.
    public var showsPanel: Bool { closePanel != nil }

    /// Allow on the card: shows Arch's panel as a sheet on `window` and gives the page only what the user picks there: file addresses, and only the first for one item (`EngineFileChooserRequest.answer(from:)`). `chosen` receives how many items the page received, 0 when the user cancelled, or nil when the chooser ended before the user chose.
    public func choose(on window: NSWindow, chosen: @escaping (Int?) -> Void) {
        guard !hasEnded else { return chosen(nil) }
        guard closePanel == nil else { return }
        var isAnswered = false
        let close = present(window) { [self] urls in
            guard !isAnswered else { return }
            isAnswered = true
            let ended = isEnding
            let files = ended ? nil : request.answer(from: urls)
            finish(files)
            chosen(ended ? nil : files?.count ?? 0)
        }
        if !isAnswered { closePanel = close }
    }

    /// Gives the page the files the agent named, as the panel would: file addresses only, and only the first for one item. Returns how many items the page received.
    @discardableResult public func supply(_ urls: [URL]) -> Int {
        guard !hasEnded else { return 0 }
        let files = request.answer(from: urls)
        finish(files)
        return files?.count ?? 0
    }

    /// Gives the page no file: the user did not allow the chooser, or the card ended without the user.
    public func deny() {
        finish(nil)
    }

    /// Ends the chooser with no file because its page moved on, its tab closed or changed engines, or Arch quits. A panel that is showing closes with Cancel, and the card goes.
    public func end() {
        guard !hasEnded else { return }
        let didEnd = didEnd
        isEnding = true
        // AppKit runs the panel's completion before `endSheet` returns.
        closePanel?()
        finish(nil)
        didEnd?()
    }

    /// Answers the page once and releases the chooser's panel and end callback.
    private func finish(_ files: [URL]?) {
        guard !hasEnded else { return }
        hasEnded = true
        closePanel = nil
        didEnd = nil
        answer(files)
    }
}

/// An agent tab's trusted input (`EngineWebContents.input`) with the page's zoom factor, which maps an element's box from the page script to a point in the view (`EngineInput`).
@MainActor public struct AgentTabInput {
    public let input: any EngineInput
    public let zoomFactor: Double

    public init(input: any EngineInput, zoomFactor: Double) {
        self.input = input
        self.zoomFactor = zoomFactor
    }
}

/// A page of the browsing history.
public struct AgentHistoryPage: Equatable, Sendable {
    public var url: URL
    public var title: String

    public init(url: URL, title: String) {
        self.url = url
        self.title = title
    }
}

/// Supplies browser state and page actions to `Agent` without depending on `Browsing`.
@MainActor public protocol AgentBrowserHost: AnyObject {
    /// Every Persona, in the session's order.
    var personas: [AgentPersonaInfo] { get }
    /// A Persona's spaces in switcher order.
    func spaces(in personaID: UUID) -> [AgentSpaceInfo]
    /// The tabs with these IDs that are open, in sidebar order (`BrowserSession.tabsInSidebarOrder`).
    func tabs(withIDs ids: Set<UUID>) -> [AgentTabInfo]
    /// The open tabs of the agent folders whose `agentSessionID` is `ownerID`, in sidebar order.
    func agentTabs(of ownerID: UUID) -> [AgentTabInfo]
    /// Opens a tab at `url` in the background, in `engine` or the default engine, in the owner's agent folder, which it makes among the open tabs of the owner's space when there is none. It selects nothing and switches no window's space. Nil when the space is gone.
    func openAgentTab(at url: URL, engine: EngineKind?, for owner: AgentTabOwner) -> AgentTabInfo?
    func navigate(_ tabID: UUID, _ navigation: AgentNavigation)
    /// Closes an agent tab without asking its page; it joins neither the closed list nor the tab close log, and reports nothing.
    func closeAgentTab(_ tabID: UUID)
    /// Mutations of a user tab after the tool host checks a plugin's All Tabs grant and approval.
    func navigatePluginTab(_ tabID: UUID, _ navigation: AgentNavigation) -> Bool
    func closePluginTab(_ tabID: UUID) -> Bool
    /// The tab's main frame text through `readableContentIncludingEnginePages(limit:completion:)`, so an engine's internal page reads as any page, which may never answer while the page shows a dialog.
    func readableContent(of tabID: UUID, limit: Int, completion: @escaping (Result<EngineReadableContent, any Error>) -> Void)
    /// Runs a function expression of the agents' page script in the tab's main frame, in the script world `world`, through `executeJavaScript(_:inWorld:completion:)`. A tab that no window shows gets a viewport of a window's size first, so that its page lays out. It may never answer while the page shows a dialog.
    func runPageScript(_ source: String, world: String, in tabID: UUID, completion: @escaping (Result<String?, any Error>) -> Void)
    /// The tab's viewport, or its whole page, as an image; nil when the engine gives none, as Chromium may for a tab that no window shows.
    func capture(_ tabID: UUID, fullPage: Bool, completion: @escaping (NSImage?) -> Void)
    /// The cookies the tab's Persona keeps in the tab's engine, for every site.
    func cookies(of tabID: UUID, completion: @escaping ([EngineCookie]) -> Void)
    /// Answers the HTTP sign-in waiting in the agent tab with a user name and password, and ends its card; false when none waits for the agent.
    func answerSignIn(in tabID: UUID, user: String, password: String) -> Bool
    /// The owner's session ended: the HTTP sign-ins its agent answered go, and no engine keeps them for later requests.
    func endSignIns(of ownerID: UUID)
    /// The owner's mode or grant level changed: the page questions it left to the user in its tabs, a dialog, a leave-page check, a permission request, an HTTP sign-in, or a passkey step (P8, P9), are decided again through `agentTabDecides`, as when they open.
    func agentModeDidChange(ownerID: UUID)
    /// Clicks the element at a point of the agent tab's viewport, in CSS pixels, with the user's gesture, so that its file input opens the page's chooser where trusted input cannot reach the tab; false when the click did not run.
    func clickWithUserGesture(in tabID: UUID, at point: CGPoint) async -> Bool
    /// Gives a tab without its page, as after relaunch or unloading, its page in the background, and returns once the page stops loading or after `pageLoadWait` seconds; returns at once for a tab that has its page.
    func loadPage(of tabID: UUID) async
    /// Stores cookies in the tab's Persona and engine.
    func setCookies(_ cookies: [EngineCookie], for tabID: UUID, completion: @escaping () -> Void)
    /// Deletes the cookies `shouldRemove` accepts from the tab's Persona and engine.
    func removeCookies(for tabID: UUID, where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping () -> Void)
    /// An agent tab's trusted input, which the action tools use where it exists (docs/agents.md, Actions); nil for a tab of the user's and for an engine that offers none.
    func trustedInput(of tabID: UUID) -> AgentTabInput?
    /// The user's own open tabs of a Persona, without agent tabs, in sidebar order, which `request_tab` offers. For the ID of a private window's session, which stands in for a Persona there, the user's tabs of that private session; no Persona's tabs include a private tab.
    func userTabs(in personaID: UUID) -> [AgentTabInfo]
    /// Whether the private window's session with this ID is still open.
    func hasPrivateSession(_ id: UUID) -> Bool
    /// The Persona, and its space when the window in front showed one, that the user opened the private window of this session from; a session in that window reaches them by its tab range. Nil for a session that is not a private window's the user opened.
    func privateSessionOrigin(_ id: UUID) -> (personaID: UUID, spaceID: UUID?)?
    /// The tabs inside one isolated private session, for plugins allowed in that session.
    func privateTabs(in sessionID: UUID) -> [AgentTabInfo]
    func hasPrivatePluginSession(_ id: UUID) -> Bool
    /// Shows the tab in a main window, without moving it out of its folder: for Take Over, `hand_to_user`, and the panel's steps.
    func showTab(_ tabID: UUID)
    /// Shows the tab as `showTab` does, for `hand_to_user`, and returns what puts the window back on the tab and space it showed before, or nil when nothing moved. The restore does nothing once the window no longer shows the handed tab, as when the user went elsewhere meanwhile.
    func showTabRestorably(_ tabID: UUID) -> (@MainActor () -> Void)?
    /// The address of the Arch internal page that `text` names, such as `flags://`, as the address bar reads it; nil when `text` names none.
    func internalPageAddress(_ text: String) -> String?
    /// Shows the Arch internal page that `text` names, such as `flags://`, as the address bar opens it: over the page area of the front main window, which comes forward. Returns the page's address, or nil when `text` names no internal page.
    func showInternalPage(_ text: String) -> String?
    /// For `hand_to_user` on an agent tab: shows the tab in a small window of its own or in the agent panel, leaving the main windows' selections as they are, and returns what gives it back to its folder, at its place there; nil for `.mainWindow` and any other tab, which `showTabRestorably` shows. The return does nothing once the user moved or closed the tab.
    func handAgentTab(_ tabID: UUID, to place: AgentHandOffPlace) -> (@MainActor () -> Void)?
    /// Keeps a finished hook run's remaining agent tabs as user tabs.
    func releaseAgentTabs(of ownerID: UUID)
    /// The downloads the owner's agent tabs started, which the user allowed.
    func agentDownloads(of ownerID: UUID) -> [AgentDownloadInfo]
    /// The name of the app that opens `url`, or nil when none does.
    func appName(forOpening url: URL) -> String?
    /// Opens `url` in the app that handles it, once the user allowed it (P11).
    func openExternally(_ url: URL)
    /// Set by the service: the model of the agent panel, which the host places in the windows' trailing column.
    var agentPanel: AgentPanelModel? { get set }
    /// An outside call's card opened: the browser shows it on the page of the tab it names while a window shows that tab, else over the front main window, which it picks now; never in the agent panel.
    func showOutsideCard(_ approval: AgentApproval)
    /// `hand_to_user` from an outside call: Arch comes forward with the window that shows the handed tab, a small window or a main window, as the key window, with the tab selected and the keyboard focus in its page.
    func focusHandedTab(_ tabID: UUID)
    /// The pages of the Persona's browsing history whose address or title contains `query`, most visited first.
    func searchHistory(_ query: String, limit: Int, in persona: UUID) async -> [AgentHistoryPage]
    /// Adds the Agents Persona, empty and with no sign-ins, and returns its ID.
    func makeAgentsPersona() -> UUID
    /// Creates the client's dedicated space after the user approves the grant.
    func makeAgentSpace(in personaID: UUID, named name: String) -> AgentSpaceInfo?
    /// The app's catalog for the grant interface.
    var grantLocalizationBundle: Bundle { get }
    /// The Persona whose profiles get no remembered permission answers and whose permission requests are denied without a card (agent decision 9), or nil for none.
    func setAgentOnlyPersona(_ id: UUID?)
    /// The front main window, opened if none is, for the grant sheet.
    func windowForSheet() -> NSWindow?
    /// Set by the service; the host calls it after Personas or spaces change, as when the user deletes one.
    var personasDidChange: (() -> Void)? { get set }
    /// A user's tab closed, replaced its web contents or committed a new main document. Names the document that ended.
    var userDocumentDidEnd: ((_ tabID: UUID, _ documentID: UUID) -> Void)? { get set }
    /// The displayed address of an ordinary tab changed. Only local presentations that depend on that tab need to refresh.
    var userTabAddressDidChange: ((_ tabID: UUID) -> Void)? { get set }
    /// The search engine's results address, which every in-app session's site scope holds (docs/agents.md, Site scope and navigation).
    var searchResultsAddress: AgentSearchResultsAddress? { get }
    /// Set by the service; the host calls it with what happened in an agent tab and the tab's owner, the owner before a take-over for `takenOver`.
    var agentTabDidReport: ((_ ownerID: UUID, _ tabID: UUID, _ report: AgentTabReport) -> Void)? { get set }
    /// Set by the service; the host asks it before each main frame navigation of an agent tab, again before each redirect hop's request, and for the first address of a popup that joins an agent folder, which it names by the opener, saying which of them it asks about. False stops the navigation, or closes the popup.
    var agentTabMayLoad: ((_ ownerID: UUID, _ tabID: UUID, _ url: URL, _ kind: AgentLoadKind) -> Bool)? { get set }
    /// Set by the service; the host asks it when a page in an agent tab starts a download. False refuses the download, and the tab then reports `downloadAsked` (P6).
    var agentTabMayDownload: ((_ ownerID: UUID, _ tabID: UUID, _ url: URL) -> Bool)? { get set }
    /// Set by the service; the host hands it every file chooser of a page in an agent tab before any panel opens, and the service ends the chooser through its card (P7). Without it, the page gets no file.
    var agentTabChoosesFiles: ((_ ownerID: UUID, _ tabID: UUID, _ chooser: AgentFileChooser) -> Void)? { get set }
    /// Set by the service; the host asks it what the session's mode decides about a permission request or a dialog of a page in an agent tab (P8, P9). Without it, the request is denied and the dialog waits for the user.
    var agentTabDecides: ((_ ownerID: UUID, _ tabID: UUID, _ step: AgentPolicyStep) -> AgentDecision)? { get set }
    /// Calls `changed` each time the tab's page may have changed, for as long as the returned value lasts: its address, load, document, title, or web contents changed, it moved, it closed, or its page reported a change of its text (`AgentPageScripts.armChangesSource`). Watches check the page then instead of at intervals (docs/agents.md, Watches). The calls come in bursts while a page loads or redraws, so the caller lets them settle.
    func observePage(of tabID: UUID, _ changed: @escaping @MainActor () -> Void) -> AnyCancellable
}

public extension AgentBrowserHost {
    /// A host that reports no changes: a watch on it checks only when it starts and when a failed check is tried again.
    func observePage(of tabID: UUID, _ changed: @escaping @MainActor () -> Void) -> AnyCancellable { AnyCancellable {} }
    func navigatePluginTab(_ tabID: UUID, _ navigation: AgentNavigation) -> Bool { false }
    func closePluginTab(_ tabID: UUID) -> Bool { false }
    func makeAgentSpace(in personaID: UUID, named name: String) -> AgentSpaceInfo? { nil }
    var grantLocalizationBundle: Bundle { .module }
    var searchResultsAddress: AgentSearchResultsAddress? { nil }
    func trustedInput(of tabID: UUID) -> AgentTabInput? { nil }
    func cookies(of tabID: UUID, completion: @escaping ([EngineCookie]) -> Void) { completion([]) }
    func answerSignIn(in tabID: UUID, user: String, password: String) -> Bool { false }
    func endSignIns(of ownerID: UUID) {}
    func agentModeDidChange(ownerID: UUID) {}
    func clickWithUserGesture(in tabID: UUID, at point: CGPoint) async -> Bool { false }
    func loadPage(of tabID: UUID) async {}
    func hasPrivateSession(_ id: UUID) -> Bool { false }
    func privateSessionOrigin(_ id: UUID) -> (personaID: UUID, spaceID: UUID?)? { nil }
    func privateTabs(in sessionID: UUID) -> [AgentTabInfo] { userTabs(in: sessionID) }
    func hasPrivatePluginSession(_ id: UUID) -> Bool { hasPrivateSession(id) }
    func releaseAgentTabs(of ownerID: UUID) {}
    func showTabRestorably(_ tabID: UUID) -> (@MainActor () -> Void)? {
        showTab(tabID)
        return nil
    }
    func handAgentTab(_ tabID: UUID, to place: AgentHandOffPlace) -> (@MainActor () -> Void)? { nil }
    func showOutsideCard(_ approval: AgentApproval) {}
    func focusHandedTab(_ tabID: UUID) {}
    func internalPageAddress(_ text: String) -> String? { nil }
    func showInternalPage(_ text: String) -> String? { nil }
    func setCookies(_ cookies: [EngineCookie], for tabID: UUID, completion: @escaping () -> Void) { completion() }
    func removeCookies(for tabID: UUID, where shouldRemove: @escaping (EngineCookie) -> Bool, completion: @escaping () -> Void) { completion() }
}

public extension EnginePermissionType {
    /// The permission as an event names it.
    var agentName: String {
        switch self {
        case .camera: return "camera"
        case .microphone: return "microphone"
        case .geolocation: return "location"
        case .notifications: return "notifications"
        case .clipboard: return "clipboard"
        case .midi: return "MIDI devices"
        case .screenCapture: return "screen recording"
        case .popups: return "pop-ups"
        }
    }
}
