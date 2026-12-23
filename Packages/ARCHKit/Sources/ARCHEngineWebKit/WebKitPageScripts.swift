// Each WebKit page script world has separate globals that the page and other worlds cannot see.
// A reply-capable message handler in that world carries its channel to the app.
// `executeJavaScript` uses private evaluation without a user gesture when the private API flags allow it; otherwise public evaluation carries WebKit's gesture. `executeJavaScriptWithUserGesture` always uses public evaluation.
// `executeJavaScriptWithoutUserGesture` and `postPageScriptMessage` require their own flags and that private member. Otherwise they run nothing.
import ARCHEngine
import Combine
import ARCHPrivateAPI
import WebKit

/// The content controller of a WebKit web contents, which also holds its page scripts. A web contents a page opens uses its opener's controller, and so its page scripts.
final class WebKitUserContentController: WKUserContentController {
    /// The worlds whose channel has its message handler. WebKit refuses a second handler of the same name in a world, and a world keeps its handler, so a channel already open in a document stays open, as on the Chromium engine.
    private var openWorlds: Set<String> = []
    /// The page scripts the controller runs.
    private(set) var pageScripts: [EnginePageScript] = []
    /// The user style sheets the app gave the controller (`setUserStyleSheets`), in order, without the device's. A web contents a page opens shares the controller, so it starts from these, and a child made from a web contents' sheets inherits only these.
    private(set) var userStyleSheets: [EngineUserStyleSheet] = []
    /// Whether the app's latest call gave no sheets on purpose, which also keeps the device's off.
    private var optsOutOfDeviceStyleSheets = false
    /// The web contents that share the controller, which the device's sheet needs all to simulate an iPhone: the sheet is the controller's and reaches every page that uses it, so a popup that does not simulate one keeps it off.
    private let members = NSHashTable<WebKitWebContents>.weakObjects()
    /// The sheets the controller holds, in order, which it applies while the private API flags allow them (`WebKitUserStyleSheetAPI`): the app's, then the device's.
    private var heldStyleSheets: [EngineUserStyleSheet] = []
    /// The sheets WebKit has from the controller, in order, with its object for each.
    private(set) var installedStyleSheets: [(sheet: EngineUserStyleSheet, object: AnyObject)] = []
    /// Follows the private API flags while the controller holds sheets, so that it removes them when the flags turn off and puts them back when they turn on.
    private var flagsSubscription: AnyCancellable?

    /// Replaces the app's sheets. `explicit` is the app's own call: an empty list from it opts out of the device's sheet as well, while the empty list a new web contents starts from does not.
    @MainActor func setUserStyleSheets(_ sheets: [EngineUserStyleSheet], explicit: Bool = false) {
        userStyleSheets = sheets
        optsOutOfDeviceStyleSheets = explicit && sheets.isEmpty
        applyStyleSheets()
    }

    /// Counts a web contents among those that share the controller.
    @MainActor func add(member: WebKitWebContents) {
        members.add(member)
        applyStyleSheets()
    }

    /// Removes a discarded web contents from those that share the controller and reapplies the sheets for the rest, which changes nothing unless the device's sheet now applies or no longer does.
    @MainActor func remove(member: WebKitWebContents) {
        members.remove(member)
        applyStyleSheets()
    }

    /// Holds the app's sheets, then the iPhone's form controls while every web contents that shares the controller simulates an iPhone and the app has not opted out, and puts them in or out of WebKit.
    @MainActor func applyStyleSheets() {
        var sheets = userStyleSheets
        let all = members.allObjects
        if !optsOutOfDeviceStyleSheets, !all.isEmpty, all.allSatisfy(\.simulatesIPhone), let device = WebKitWebContents.iPhoneFormControls {
            sheets.append(device)
        }
        guard sheets != heldStyleSheets else { return }
        heldStyleSheets = sheets
        if sheets.isEmpty {
            flagsSubscription = nil
        } else if flagsSubscription == nil {
            // The flags announce a change before they make it, so the controller looks once the change is in.
            flagsSubscription = PrivateAPIFlags.shared.objectWillChange.sink { [weak self] in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.syncUserStyleSheets() } }
            }
        }
        syncUserStyleSheets()
    }

    /// Installs the held sheets while the flags allow them, and removes every sheet it installed once they do not.
    @MainActor func syncUserStyleSheets() {
        let wanted = WebKitUserStyleSheetAPI.isAllowed ? heldStyleSheets : []
        guard installedStyleSheets.map(\.sheet) != wanted else { return }
        WebKitUserStyleSheetAPI.apply(wanted, to: self, installed: &installedStyleSheets)
    }

    /// Whether WebKit has the held sheets now, after the flags' latest change.
    @MainActor var appliesUserStyleSheets: Bool {
        syncUserStyleSheets()
        return !installedStyleSheets.isEmpty
    }
    /// The rule list `setBlockingRules` put on the controller, and the count of its calls, so that rules that finish compiling after a later call stay off.
    var blockingRules: WKContentRuleList?
    var blockingRulesGeneration = 0

    /// Replaces the page scripts and keeps the controller's other scripts. WebKit removes user scripts only all at once, so the page scripts are told apart by the marker their sources start with.
    func setPageScripts(_ scripts: [EnginePageScript]) {
        pageScripts = scripts
        let otherScripts = userScripts.filter { !$0.source.hasPrefix(WebKitPageScripts.marker) }
        removeAllUserScripts()
        otherScripts.forEach(addUserScript)
        var worlds: [String] = []
        for script in scripts where !worlds.contains(script.world) {
            worlds.append(script.world)
        }
        for world in worlds {
            let worldScripts = scripts.filter { $0.world == world }
            let contentWorld = openChannel(inWorld: world)
            addUserScript(WKUserScript(source: WebKitPageScripts.channelSource, injectionTime: .atDocumentStart,
                                       forMainFrameOnly: worldScripts.allSatisfy(\.mainFrameOnly), in: contentWorld))
            for script in worldScripts {
                addUserScript(WKUserScript(source: WebKitPageScripts.marker + WebKitPageScripts.call(script.source),
                                           injectionTime: script.injectionTime == .documentStart ? .atDocumentStart : .atDocumentEnd,
                                           forMainFrameOnly: script.mainFrameOnly, in: contentWorld))
            }
        }
    }

    override init() {
        super.init()
        let world = WKContentWorld.world(name: WebKitFrameReporter.worldName)
        add(WebKitFrameReporter(), contentWorld: world, name: WebKitFrameReporter.handlerName)
        addUserScript(WKUserScript(source: WebKitFrameReporter.source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    /// The world's content world, with the message handler of its channel.
    func openChannel(inWorld world: String) -> WKContentWorld {
        let contentWorld = WebKitPageScripts.contentWorld(world)
        if openWorlds.insert(world).inserted {
            addScriptMessageHandler(WebKitPageScriptHandler(world: world), contentWorld: contentWorld, name: WebKitPageScripts.handlerName)
        }
        return contentWorld
    }
}

/// The scripts and names the adapter's page scripts use.
enum WebKitPageScripts {
    /// Starts the source of every page script the controller adds.
    static let marker = "// ARCHPageScript\n"
    static let handlerName = "archPageScript"

    /// Page script worlds are apart from the adapter's own worlds, whatever their names.
    static func contentWorld(_ world: String) -> WKContentWorld {
        .world(name: "ARCHPageScript." + world)
    }

    /// Defines the world's channel in the document, once, as `__archPageScriptChannel`, and the function the app delivers posted values to. Keep it in step with the Chromium engine's channel script in CEFBridgeHelper.mm.
    static let channelSource = marker + """
    (() => {
      if (globalThis.__archPageScriptChannel) return;
      const handler = window.webkit?.messageHandlers?.\(handlerName), listeners = [];
      const send = (value) => new Promise((resolve) => {
        if (!handler) throw new Error("No page script channel.");
        const json = JSON.stringify(value);
        if (typeof json !== "string") throw new TypeError("A page script can send only values JSON can hold.");
        resolve(handler.postMessage(json).then((reply) => typeof reply === "string" ? JSON.parse(reply) : undefined));
      });
      const onMessage = (listener) => {
        if (typeof listener !== "function") throw new TypeError("A page script's message listener must be a function.");
        listeners.push(listener);
      };
      Object.defineProperty(globalThis, "__archPageScriptChannel", { value: Object.freeze({ send, onMessage }) });
      Object.defineProperty(globalThis, "__archPageScriptDeliver", { value: (json) => {
        const value = JSON.parse(json);
        for (const listener of listeners) {
          try { listener(value); } catch (error) { reportError(error); }
        }
      } });
    })();
    """

    /// Calls a function expression with the world's channel. The function's text stands on lines of its own, so a final line comment in it cannot hide the call.
    static func call(_ function: String) -> String {
        "(\n\(function)\n)(globalThis.__archPageScriptChannel)"
    }
}

/// Carries one world's channel to the page script delegate of the web contents whose page sent the value.
final class WebKitPageScriptHandler: NSObject, WKScriptMessageHandlerWithReply {
    let world: String

    init(world: String) {
        self.world = world
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        let reply = EnginePageScriptReply { replyHandler($0, nil) }
        guard let json = message.body as? String, let contents = (message.webView as? WebKitWebView)?.contents,
              let delegate = contents.pageScriptDelegate else { return reply.send(nil) }
        let frame = message.frameInfo
        delegate.webContents(contents, didReceive: EnginePageScriptMessage(world: world, frameURL: frame.request.url, isMainFrame: frame.isMainFrame, json: json),
                             reply: reply.send)
    }
}

/// Records each frame of a page other than its main frame from its document's start until the document goes, with the `WKFrameInfo` its message carries, which `evaluateJavaScript(_:in:in:completionHandler:)` takes: WebKit has no public list of a page's frames. The script runs in a world of the adapter's own, apart from the page's and the page scripts' worlds, and sends nothing but the report.
final class WebKitFrameReporter: NSObject, WKScriptMessageHandler {
    static let worldName = "ARCHFrames"
    static let handlerName = "archFrame"
    /// The most frames a page keeps; older reports go first.
    static let limit = 64
    static let source = """
    (() => {
      if (window === top) return;
      const handler = window.webkit.messageHandlers.\(handlerName);
      const id = globalThis.archFrameID ??= crypto.getRandomValues(new Uint32Array(4)).join("-");
      handler.postMessage(id);
      addEventListener("pagehide", () => handler.postMessage("-" + id));
      addEventListener("pageshow", event => { if (event.persisted) handler.postMessage(id); });
    })();
    """

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        let frame = message.frameInfo
        guard !frame.isMainFrame, let contents = (message.webView as? WebKitWebView)?.contents,
              let id = message.body as? String else { return }
        if id.hasPrefix("-") {
            contents.reportedSubframes.removeAll { $0.id == String(id.dropFirst()) }
            return
        }
        contents.reportedSubframes.removeAll { $0.id == id }
        contents.reportedSubframes.append((id, frame))
        if contents.reportedSubframes.count > Self.limit { contents.reportedSubframes.removeFirst(contents.reportedSubframes.count - Self.limit) }
    }
}

extension WebKitWebContents {
    public func subframes(completion: @escaping ([EngineFrame]) -> Void) {
        completion(reportedSubframes.map { EngineFrame(id: $0.id, url: $0.frame.request.url) })
    }

    /// Evaluates in the frame's current document: a frame whose document changed since its report runs the function in its new document, and a frame that went away fails, and leaves the list. Without the gesture, the evaluation is the private one while the private API flags allow it, as for the main frame.
    public func executeJavaScript(_ script: String, inWorld world: String, inFrame frame: String, withUserGesture: Bool, completion: @escaping (Result<String?, Error>) -> Void) {
        guard let info = reportedSubframes.first(where: { $0.id == frame })?.frame else { return completion(.failure(EngineFrameError())) }
        let source = Self.runSource(calling: script)
        let contentWorld = userContent.openChannel(inWorld: world)
        let finish: (Result<Any?, Error>) -> Void = { [weak self] result in
            if case .failure = result { self?.reportedSubframes.removeAll { $0.id == frame } }
            completion(result.map { $0 as? String })
        }
        if !withUserGesture, WebKitUserGestureAPI.isAllowed {
            return WebKitUserGestureAPI.evaluateWithoutUserGesture(source, in: webView, frame: info, world: contentWorld, completion: finish)
        }
        webView.evaluateJavaScript(source, in: info, in: contentWorld) { result in finish(result.map { $0 }) }
    }

    public func setPageScripts(_ scripts: [EnginePageScript]) {
        userContent.setPageScripts(scripts)
    }

    /// WebKit has user style sheets only as private API (`WebKitUserStyleSheetAPI`): true while the controller has its sheets installed, which it removes when the flags turn off.
    public var appliesUserStyleSheets: Bool { MainActor.assumeIsolated { userContent.appliesUserStyleSheets } }
    public func setUserStyleSheets(_ sheets: [EngineUserStyleSheet]) {
        MainActor.assumeIsolated { userContent.setUserStyleSheets(sheets, explicit: true) }
    }

    /// The form controls of an iPhone, as its browser draws them (`iPhoneFormControls.css`), read once.
    static let iPhoneFormControls: EngineUserStyleSheet? = Bundle.module.url(forResource: "iPhoneFormControls", withExtension: "css")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(EngineUserStyleSheet.init(source:))

    /// Whether the page simulates an iPhone (`deviceEmulation`).
    var simulatesIPhone: Bool { deviceEmulation?.userAgent.contains("iPhone") == true }

    /// The app's sheets, then, while every page that shares the controller simulates an iPhone, the iPhone's form controls, which come off again as soon as one stops, without a reload: WebKit restyles the page as a sheet comes and goes. The app's sheets stay the controller's own, whichever page asks.
    func syncDeviceStyleSheets() {
        MainActor.assumeIsolated { userContent.applyStyleSheets() }
    }

    /// The content controller, which a popup shares with its opener.
    public var pageScriptListID: ObjectIdentifier { ObjectIdentifier(userContent) }

    /// The channel script runs first and defines the channel only where the document has none. The function runs without a user gesture while the private API flags allow it (`WebKitUserGestureAPI`), so that the page's handlers for the events it dispatches get no user activation.
    public func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        let source = Self.runSource(calling: script)
        let contentWorld = userContent.openChannel(inWorld: world)
        if WebKitUserGestureAPI.isAllowed {
            return WebKitUserGestureAPI.evaluateWithoutUserGesture(source, in: webView, world: contentWorld) { completion($0.map { $0 as? String }) }
        }
        webView.evaluateJavaScript(source, in: nil, in: contentWorld) { result in
            completion(result.map { $0 as? String })
        }
    }

    /// Public evaluation runs as though the user clicked, which gives the page's handlers for the events the function dispatches the user's gesture while it runs, whatever the private API flags say.
    public func executeJavaScriptWithUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        webView.evaluateJavaScript(Self.runSource(calling: script), in: nil, in: userContent.openChannel(inWorld: world)) { result in
            completion(result.map { $0 as? String })
        }
    }

    /// Runs as `executeJavaScript(_:inWorld:completion:)` does without a user gesture, only while the private API flags allow plugins' page runs (`WebKitUserGestureAPI.pluginRunsFeatureID`), and otherwise runs nothing, not even the channel script.
    public func executeJavaScriptWithoutUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        guard WebKitUserGestureAPI.allowsPluginRuns else { return completion(.failure(EngineUserGestureError())) }
        WebKitUserGestureAPI.evaluateWithoutUserGesture(Self.runSource(calling: script), in: webView, world: userContent.openChannel(inWorld: world)) {
            completion($0.map { $0 as? String })
        }
    }

    /// The channel script, then a call of the function with the channel that evaluates to the string it returns, or to null for any other value.
    private static func runSource(calling function: String) -> String {
        WebKitPageScripts.channelSource + "\n(() => { const result = \(WebKitPageScripts.call(function)); return typeof result === \"string\" ? result : null; })()"
    }

    /// Delivers through the evaluation without a user gesture, only while the private API flags allow plugins' page runs, and otherwise delivers nothing: the public `callAsyncJavaScript` runs the listeners with the user's gesture, so a listener's `click()` on a file input opens the chooser. The JSON text reaches the delivery function as a string literal, which `JSON.parse` reads, so its keys stay data.
    public func postPageScriptMessage(_ json: String, toWorld world: String) throws {
        guard WebKitUserGestureAPI.allowsPluginRuns else { throw EngineUserGestureError() }
        let literal = String(decoding: try JSONEncoder().encode(json), as: UTF8.self)
        WebKitUserGestureAPI.evaluateWithoutUserGesture("globalThis.__archPageScriptDeliver?.(\(literal)); null", in: webView, world: WebKitPageScripts.contentWorld(world)) { _ in }
    }
}

/// WebKit's private evaluation without a user gesture is registered on the flags page for two features.
/// The agents' page script falls back to public evaluation. One-time plugin page scripts and messages to page scripts do not run without it.
/// Public `evaluateJavaScript(_:in:in:completionHandler:)` and `callAsyncJavaScript(_:arguments:in:in:completionHandler:)` run as though the user clicked.
/// Page handlers for events those scripts dispatch, and timers they start within a second, receive transient user activation. That can allow clipboard writes, a share sheet, a passkey prompt, or fullscreen.
enum WebKitUserGestureAPI {
    static let apiID = "webkit.evaluateWithoutUserGesture"
    static let featureID = "webkit.pageScriptsWithoutUserGesture"
    static let pluginRunsFeatureID = "webkit.pluginPageRunsWithoutUserGesture"
    static let selector = NSSelectorFromString("_evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:completionHandler:")

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: apiID, name: "WKWebView._evaluateJavaScript:withSourceURL:inFrame:inContentWorld:withUserGesture:completionHandler:", framework: "WebKit") {
            WKWebView.instancesRespond(to: selector)
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Page scripts without the user's gesture", apiIDs: [apiID], area: .pages))
        flags.register(PrivateAPIFeature(id: pluginRunsFeatureID, name: "Plugins' page runs and messages", apiIDs: [apiID], area: .pages))
    }

    /// Whether the feature may run now. The flags live on the main thread, where web views run scripts.
    static var isAllowed: Bool { MainActor.assumeIsolated { PrivateAPIFlags.shared.allows(featureID) } }

    /// Whether plugins' page runs and messages may run now.
    static var allowsPluginRuns: Bool { MainActor.assumeIsolated { PrivateAPIFlags.shared.allows(pluginRunsFeatureID) } }

    /// Evaluates `source` in the main frame, or in `frame`, in `world` with no user gesture, through the member the availability check looked up.
    static func evaluateWithoutUserGesture(_ source: String, in webView: WKWebView, frame: WKFrameInfo? = nil, world: WKContentWorld, completion: @escaping (Result<Any?, Error>) -> Void) {
        typealias Method = @convention(c) (WKWebView, Selector, NSString, NSURL?, WKFrameInfo?, WKContentWorld, Bool, @escaping @convention(block) (Any?, (any Error)?) -> Void) -> Void
        let method = unsafeBitCast(webView.method(for: selector), to: Method.self)
        method(webView, selector, source as NSString, nil, frame, world, false) { value, error in
            completion(error.map { .failure($0) } ?? .success(value))
        }
    }
}
