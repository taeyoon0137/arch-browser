// Tests that a plugin's page call (`runPageScript(_:in:)`, `docs/plugins.md`) does not run in a document outside the granted sites that the page shows after the call checked its tab, and returns nothing from a tab that moved to another document while the script ran.
// The page and the Persona's tabs are fakes that run the engine's scripts in a JavaScriptCore context of their own.
import AI
import ARCHEngine
import Events
import Foundation
import JavaScriptCore
import Testing
import WebKit
@testable import Plugins

/// Runs the engine's main-frame scripts in its own JavaScriptCore context, with `location` for its address.
/// The channel's `send` records what scripts send. The page records values posted to its worlds.
final class ScriptedPage: EngineWebContents {
    /// The address of the document that scripts run in.
    var address: String
    /// Runs before each script, as a navigation that comes while the engine runs it.
    var onRun: (() -> Void)?
    /// Whether the engine fails each run, as for a page with no document to run in.
    var fails = false
    /// Whether the engine answers runs at all.
    /// WebKit does not answer while a script loops.
    var answers = true
    /// Whether the engine needs the user's gesture to run a script or deliver a message.
    /// WebKit does while the flags switch plugins' page runs off.
    var needsGesture = false
    private(set) var worlds: [String] = []
    private(set) var posts: [(json: String, world: String)] = []
    let context = JSContext()!

    init(_ address: String) {
        self.address = address
        context.evaluateScript("var sent = []; const channel = { send: (value) => { sent.push(value); return Promise.resolve(); }, onMessage: () => {} };")
    }

    /// Plugins' page calls never run a script with the user's gesture, so a run here fails.
    func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        completion(.failure(CocoaError(.featureUnsupported)))
    }

    func executeJavaScriptWithoutUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        guard !needsGesture else { return completion(.failure(EngineUserGestureError())) }
        worlds.append(world)
        onRun?()
        guard answers else { return }
        let reply: Result<String?, Error>
        if fails {
            reply = .failure(CocoaError(.featureUnsupported))
        } else {
            context.setObject(pageLocation(address), forKeyedSubscript: "location" as NSString)
            let result = context.evaluateScript("(\(script))(channel)")
            reply = .success(result?.isString == true ? result?.toString() : nil)
        }
        completion(reply)
    }

    func postPageScriptMessage(_ json: String, toWorld world: String) throws {
        guard !needsGesture else { throw EngineUserGestureError() }
        posts.append((json, world))
    }

    let engineKind = EngineKind.webKit
    var url: URL? { URL(string: address) }
    let title = ""
    let favicon: NSImage? = nil
    let isLoading = false
    let canGoBack = false
    let canGoForward = false
    let restorableState: Data? = nil
    let isAudible = false
    let isCapturingMedia = false
    let isInPictureInPicture = false
    var zoomFactor = 1.0
    lazy var view = NSView()
    let navigationController: any EngineNavigationController = NavigationStub()
    let mediaSession: any EngineMediaSession = MediaStub()
    weak var uiDelegate: (any EngineWebContentsUIDelegate)?
    weak var navigationDelegate: (any EngineWebContentsNavigationDelegate)?
    weak var pageScriptDelegate: (any EnginePageScriptDelegate)?
    let closingStopsDownloads = false
    let devTools: (any EngineDevTools)? = nil

    func find(_ text: String, forward: Bool, matchCase: Bool, completion: @escaping (EngineFindResult) -> Void) {}
    func stopFind() {}
    func setPageScripts(_ scripts: [EnginePageScript]) {}
    func readableContent(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {}
    func captureViewport(completion: @escaping (NSImage?) -> Void) {}
    func captureFullPage(completion: @escaping (NSImage?) -> Void) {}
    func createPDF(completion: @escaping (Result<Data, Error>) -> Void) {}
    func exitFullscreen() {}
    func tryToClose(completion: @escaping (Bool) -> Void) {}

    private final class MediaStub: EngineMediaSession {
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

    private final class NavigationStub: EngineNavigationController, EngineBackForwardList {
        var backForwardList: any EngineBackForwardList { self }
        let backList: [any EngineBackForwardListItem] = []
        func load(_ request: URLRequest) {}
        func reload() {}
        func reloadWithoutCache() {}
        func stop() {}
        func goBack() {}
        func goForward() {}
        func go(to item: any EngineBackForwardListItem) {}
    }
}

/// The parts of `location` that the page's check reads, as a browser writes them for `address`.
func pageLocation(_ address: String) -> [String: String] {
    let url = URL(string: address)!
    let path = url.path()
    return ["protocol": url.scheme!.lowercased() + ":", "hostname": url.host()?.lowercased() ?? "", "pathname": path.isEmpty ? "/" : path, "href": address]
}

/// The Persona's tabs and their pages, which the tests set.
@MainActor
final class PageHost: PluginBrowserHost {
    var tabs: [PluginTab] = []
    var pages: [UUID: ScriptedPage] = [:]

    func tabs(in persona: PersonaID) -> [PluginTab] { tabs }
    func renameTab(_ id: UUID, to name: String?, showing document: URL?, cause: BrowserEventCause, applying: Bool) -> Bool { false }
    func webContents(forTab id: UUID) -> (any EngineWebContents)? { pages[id] }
    func selectedTab(in persona: PersonaID) -> UUID? { nil }
    func openTab(_ url: URL, _ options: PluginOpenTabOptions, in persona: PersonaID, cause: BrowserEventCause) throws -> UUID { throw PluginError.closed }
    func closeTab(_ id: UUID, cause: BrowserEventCause) {}
    func selectTab(_ id: UUID, cause: BrowserEventCause) {}
    func moveTab(_ id: UUID, to place: PluginTabPlace, cause: BrowserEventCause) throws -> Bool { false }

    /// A tab whose engine committed a document at `address` and whose page runs scripts there.
    @discardableResult
    func show(_ address: String) -> PluginTab {
        let tab = PluginTab(id: UUID(), spaceID: UUID(), title: "Page", url: URL(string: address)!, engine: .webKit, isPinned: false, isSelected: true,
                            documentID: UUID(), documentURL: URL(string: address)!)
        tabs.append(tab)
        pages[tab.id] = ScriptedPage(address)
        return tab
    }
}

/// Reaches example.org and the local network.
/// `AIPageCallsPlugin` also asks for `ai`.
@MainActor
private class PageCallsPlugin: BuiltInPlugin {
    class var id: PluginID { PluginID(rawValue: "org.example.page-calls")! }
    class var permissions: Set<PluginPermission> { [] }
    static var manifest: PluginManifest {
        PluginManifest(id: id, name: "Page Calls", version: "1", summary: "", permissions: permissions,
                       sites: [try! MatchPattern("https://example.org/*"), try! MatchPattern("http://localhost/*")], contributions: PluginContributions())
    }

    static var isOnByDefault: Bool { true }

    required init() {}

    func activate(in context: any PluginContext) async throws {}
    func run(_ command: String, _ invocation: PluginInvocation) async throws {}
}

@MainActor
private final class AIPageCallsPlugin: PageCallsPlugin {
    override class var id: PluginID { PluginID(rawValue: "org.example.page-calls-ai")! }
    override class var permissions: Set<PluginPermission> { [.ai] }
}

@MainActor
@Suite struct PluginPageCallTests {
    private let folder = TemporaryFolder()
    private let host = PageHost()

    private func manager(ai: AIService? = nil) -> PluginManager {
        PluginManager(persona: UUID(), directory: folder.url, builtIns: [PageCallsPlugin.self, AIPageCallsPlugin.self], secretStore: MemorySecretStore(),
                      browserHost: host, ai: ai)
    }

    private func context(_ type: PageCallsPlugin.Type, in manager: PluginManager) throws -> ScopedPluginContext {
        manager.makeContext(for: try #require(manager.plugins.first { $0.id == type.id }))
    }

    /// The page's own check catches a document that changed after the call checked the tab.
    /// The call catches a tab that moved to another document while the script ran.
    @Test func runsAndReturnsOnlyInTheDocumentItChecked() async throws {
        let manager = manager()
        let context = try context(PageCallsPlugin.self, in: manager)
        let tab = host.show("https://example.org/a")
        let page = try #require(host.pages[tab.id])
        page.address = "https://other.example/"
        await #expect(throws: PluginError.siteNotGranted) { _ = try await context.runPageScript(.source("ran = true; return 1;"), in: tab.id) }
        #expect(page.context.evaluateScript("typeof ran")?.toString() == "undefined")

        page.address = "https://example.org/a"
        page.onRun = { [host] in host.tabs[0].documentID = UUID() }
        await #expect(throws: PluginError.noPage) { _ = try await context.runPageScript(.source("return 1;"), in: tab.id) }
    }
}
