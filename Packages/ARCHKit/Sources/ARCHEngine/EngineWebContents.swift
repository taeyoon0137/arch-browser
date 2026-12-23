import AppKit
import Foundation

/// How a new web contents starts. Its engine is that of the browser that creates it.
public struct EngineWebContentsConfiguration: Sendable {
    public var initialURL: URL?
    /// Page state that an earlier web contents of the same engine reported as `restorableState`. The engine restores it in place of loading `initialURL` when it can.
    public var restorableState: Data?
    /// The scripts that run in each new document, from the first one on. A web contents a page opens starts with its opener's scripts.
    public var pageScripts: [EnginePageScript]
    /// The user style sheets of its documents, from the first one on, on an engine that applies them (`EngineWebContents.appliesUserStyleSheets`). A web contents a page opens starts with its opener's sheets.
    public var userStyleSheets: [EngineUserStyleSheet]
    public init(initialURL: URL? = nil, restorableState: Data? = nil, pageScripts: [EnginePageScript] = [], userStyleSheets: [EngineUserStyleSheet] = []) {
        self.initialURL = initialURL
        self.restorableState = restorableState
        self.pageScripts = pageScripts
        self.userStyleSheets = userStyleSheets
    }
}

/// The result of a find in a page: which match is selected and how many there are.
public struct EngineFindResult: Hashable, Sendable {
    public var activeMatchOrdinal: Int
    public var numberOfMatches: Int
    public init(activeMatchOrdinal: Int, numberOfMatches: Int) {
        self.activeMatchOrdinal = activeMatchOrdinal
        self.numberOfMatches = numberOfMatches
    }
}

/// One page in a tab's back-forward list.
public protocol EngineBackForwardListItem: AnyObject {
    var url: URL { get }
    var title: String { get }
}

/// A tab's back-forward list, which the back button's menu shows.
public protocol EngineBackForwardList: AnyObject {
    /// The earlier pages, oldest first.
    var backList: [any EngineBackForwardListItem] { get }
}

/// Loads, reloads, stops, and moves back and forward in one tab.
public protocol EngineNavigationController: AnyObject {
    var backForwardList: any EngineBackForwardList { get }
    func load(_ request: URLRequest)
    func reload()
    func reloadWithoutCache()
    func stop()
    func goBack()
    func goForward()
    /// Loads an earlier or later page from this controller's list. Ignores the current page and items from other lists.
    func go(to item: any EngineBackForwardListItem)
}

/// One tab: state, navigation, find, page scripts, capture, and media.
public protocol EngineWebContents: AnyObject {
    var engineKind: EngineKind { get }
    var view: NSView { get }

    var url: URL? { get }
    var title: String { get }
    var favicon: NSImage? { get }
    var isLoading: Bool { get }
    var canGoBack: Bool { get }
    var canGoForward: Bool { get }
    /// The page's state, such as its back-forward list, as opaque data the same engine restores through `EngineWebContentsConfiguration.restorableState`. `nil` when the engine cannot restore it.
    var restorableState: Data? { get }
    /// Whether a media element in the page plays sound that is not muted. Sound from Web Audio, or from media elements outside the document or inside shadow roots, does not count.
    var isAudible: Bool { get }
    /// Whether this page supports muting its output without changing media elements or pausing playback.
    var canSetAudioMuted: Bool { get }
    /// Whether the app has muted this page's audio output, independently of the page's own media settings.
    var isAudioMuted: Bool { get }
    /// Mutes only audio output and preserves each media element's own mute and volume settings. False when unavailable.
    @discardableResult func setAudioMuted(_ muted: Bool) -> Bool
    /// Measured frequency levels for this page, or nil when the engine cannot supply them.
    var audioSpectrum: (any EngineAudioSpectrum)? { get }
    /// Whether the page uses the camera or the microphone, also while the page has muted it. Read when needed; no delegate call reports changes.
    var isCapturingMedia: Bool { get }
    /// Whether a video of the page plays in the system's picture-in-picture window, whose window closes with the page, also while the video is paused or muted. Read when needed; no delegate call reports changes.
    var isInPictureInPicture: Bool { get }
    var zoomFactor: Double { get set }
    /// A zoom for this page alone while the app shows it in a place smaller than a pane, such as the agent panel, or nil for none. While set, the page lays out and draws at this factor whatever its site's zoom (`zoomFactor`), which keeps its value and applies to no other page through this one; nil gives the page its site's zoom again. An engine without one keeps the site's zoom (the default implementation).
    var placementZoom: Double? { get set }
    /// The app no longer shows the page where a placement's zoom may apply again, as when a hand-off that showed it in the agent panel ends: the engine lets go of what it kept to apply `placementZoom`, which it leaves nil. An engine that keeps nothing does nothing (the default implementation).
    func endPlacementZoom()
    /// A device whose screen the page simulates while developer tools show it, or nil for none: the page lays out in the device's viewport at its pixel ratio and orientation, sends its user agent, takes touch, and reads its safe area in `env()`. The logical viewport stays exactly the device's; where the device draws native glass over the page, the app sizes the view to the viewport at `EngineDeviceEmulation.scale` extended vertically by `paintInsetTop` and `paintInsetBottom`, so the live page lies beneath the glass, and the engine maps input back through that extension. An engine without it shows the page as it is (the default implementation).
    var deviceEmulation: EngineDeviceEmulation? { get set }
    /// Called on the main thread, while `deviceEmulation` is set, with what the page shows that the app draws a device's browser around: its edge colors, its scroll, and whether its viewport meta tag covers the screen. An engine without it never calls it (the default implementation).
    var devicePageDidChange: ((EngineDevicePage) -> Void)? { get set }

    var navigationController: any EngineNavigationController { get }
    var mediaSession: any EngineMediaSession { get }
    var uiDelegate: (any EngineWebContentsUIDelegate)? { get set }
    var navigationDelegate: (any EngineWebContentsNavigationDelegate)? { get set }

    func find(_ text: String, forward: Bool, matchCase: Bool, completion: @escaping (EngineFindResult) -> Void)
    func stopFind()
    /// Receives what the page scripts send.
    var pageScriptDelegate: (any EnginePageScriptDelegate)? { get set }
    /// Replaces the scripts that run in each new document, from the next document on. On WebKit, a web contents and those its pages open share one set, so replacing it in one replaces it in all.
    func setPageScripts(_ scripts: [EnginePageScript])
    /// Names the set of page scripts that `setPageScripts(_:)` replaces: web contents with the same identifier share one, as on WebKit a web contents and those its pages open do.
    var pageScriptListID: ObjectIdentifier { get }
    /// Calls a JavaScript function expression, such as `(channel) => …`, with the channel of `world` in the main frame's current document, opening one there if the world has none, and passes the string the function returns, or nil for any other value. Fails when the function throws or the main frame has no document to run it in.
    func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void)
    /// Runs as `executeJavaScript(_:inWorld:completion:)` but without the user's gesture. A gesture would give user activation to page handlers for events the script dispatches, as with a one-time plugin script.
    /// An engine that cannot prevent that activation runs nothing and fails with `EngineUserGestureError`. WebKit uses a private evaluation member only while the private API flags allow plugin page runs.
    func executeJavaScriptWithoutUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void)
    /// Delivers JSON text to a world's channel listeners in the main frame's current document, without the user's gesture.
    /// An engine that can deliver only with a gesture sends nothing and throws `EngineUserGestureError`, since listeners and page handlers for their events would receive user activation.
    /// With no listeners, nothing happens. WebKit uses private evaluation only while the private API flags allow plugin page runs.
    func postPageScriptMessage(_ json: String, toWorld world: String) throws
    /// Blocks the requests that `encodedRules`, a content blocker rule list in WebKit's JSON format, blocks, for every load of this web contents, its subresources and navigations included, and replaces the rules set before; nil removes them. Completes on the main thread with whether the engine applied them: WebKit compiles them into a `WKContentRuleList`, and an engine without content rules, as Chromium, completes with false (the default implementation).
    func setBlockingRules(_ encodedRules: String?, completion: @escaping (Bool) -> Void)
    /// Whether the engine applies `EngineRequestRule`s itself (`setRequestRules(_:)`), to every request from the start of each document, so that feature code needs no page script for them: Chromium does, in its browser process; WebKit does not (the default).
    var appliesRequestRules: Bool { get }
    /// Replaces the request rules, from the next request on; an empty list removes them. Nothing happens on an engine that does not apply them.
    func setRequestRules(_ rules: [EngineRequestRule])
    /// Whether the web contents has user style sheets in effect now: it holds sheets (`setUserStyleSheets(_:)`, `EngineWebContentsConfiguration.userStyleSheets`) and its engine applies them. WebKit does while the private API flags allow its private user style sheets, and removes them when the flags turn off; Chromium does when Arch's engine has them. False without sheets and by default, so a feature falls back to its public path where this is false.
    var appliesUserStyleSheets: Bool { get }
    /// Replaces the user style sheets of the web contents' documents: those already open take the change at once, and every later document starts with them. On WebKit, a web contents and those its pages open share one set. Nothing happens on an engine that does not apply them.
    func setUserStyleSheets(_ sheets: [EngineUserStyleSheet])
    /// Draws the pages' form controls, focus rings, classic scroll bars, and dark background as the system's web engine does (true, which every web contents starts with) or as the engine itself does. The open pages change in place. Nothing happens on an engine without a look of its own, as WebKit, or one that cannot switch (the default implementation).
    func setUsesSystemFormControls(_ usesSystemFormControls: Bool)
    /// The requests that the request rules matched since the main frame's current document committed, oldest first, each once it finished; `clearing` empties the list after reading. None on an engine that does not apply them.
    func requestRecords(clearing: Bool) -> [EngineRequestRecord]
    /// Reads the main frame's visible text, up to `limit` characters, with its address, title, language, and selection. Fields and editable areas are never read. Fails with `EngineReadableContentError.unreadable` when the page has no document a script can read.
    func readableContent(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void)
    /// Reads as `readableContent(limit:completion:)` and also reads the engine's own pages, such as `chrome://version`, which that read refuses where an engine refuses them, for an agent's step, which the session's mode alone decides on. An engine's error page stays unreadable. An engine that refuses no page of its own reads as `readableContent(limit:completion:)` (the default implementation).
    func readableContentIncludingEnginePages(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void)
    func captureViewport(completion: @escaping (NSImage?) -> Void)
    /// The app removed a scale that it applied to an ancestor of `view`, as when a page that receded under Peek or a page in Peek's opening animation returns to its own size. An engine that sizes its page from the view's scaled rectangle in the window sizes it again; the others do nothing (the default implementation).
    func viewDidEndScale()
    func captureFullPage(completion: @escaping (NSImage?) -> Void)
    /// Renders the page as a paginated PDF on the system's default paper with the page's print styles, for printing and export.
    func createPDF(completion: @escaping (Result<Data, Error>) -> Void)
    /// Ends the page's fullscreen. WebKit ends the page's other media presentations with it, picture in picture included.
    func exitFullscreen()
    /// Starts a download of the address as if the page had started one, so it reaches the download delegate as any download does.
    func download(_ url: URL)
    /// Asks the page's video to enter picture in picture as from the user's own act, or to leave it when one of the page's videos shows there; false when the page has no video, refuses, or does not answer within five seconds. The script runs in a world of the engine's own, apart from the page's scripts, though the page's own event handlers still run while the activation lasts.
    func togglePictureInPicture(completion: @escaping (Bool) -> Void)
    /// Starts only an eligible playing video, or ends only the presentation this automatic request owns. A page or user presentation is never taken over. `sourceWindow` is the existing browser window that showed the video before a tab switch detached its view.
    func setAutomaticPictureInPicture(_ enabled: Bool, sourceWindow: NSWindow?, completion: @escaping (Bool) -> Void)
    /// Whether closing this web contents now would stop downloads it started. Only Chromium ties downloads to the page that started them.
    var closingStopsDownloads: Bool { get }
    /// Runs the page's `beforeunload` handlers and reports whether the page agreed to close. An engine that cannot run them reports true at once.
    func tryToClose(completion: @escaping (Bool) -> Void)
    /// Tier 2 capability. nil when the engine does not support it.
    var devTools: (any EngineDevTools)? { get }
    /// Tier 2 capability: input that reaches the page as the user's own. nil when the engine offers none.
    var input: (any EngineInput)? { get }
    /// Runs as `executeJavaScript(_:inWorld:completion:)` does, with the user's gesture, so that the page's handlers for the events the function dispatches get the user's activation, as from the user's own click: a page's upload button, or its file input, hidden or not and in the main frame or a same-origin frame, then opens the page's chooser where trusted input cannot reach the page, as in a tab no window shows.
    func executeJavaScriptWithUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void)
    /// The frames of the page other than its main frame, across every site, as far as the engine knows them, for `executeJavaScript(_:inWorld:inFrame:withUserGesture:completion:)`. An identifier names one frame until it goes or, on Chromium, until another site's document replaces its own. An engine that runs scripts only in the main frame lists none (the default implementation).
    func subframes(completion: @escaping ([EngineFrame]) -> Void)
    /// Runs as `executeJavaScript(_:inWorld:completion:)` does in the current document of the frame that `frame` names, whatever its site, and with `withUserGesture` as `executeJavaScriptWithUserGesture(_:inWorld:completion:)` does where the engine can give that frame the user's gesture. Fails when the frame is gone or has no document to run in, and on an engine that runs scripts only in the main frame (the default implementation).
    func executeJavaScript(_ script: String, inWorld world: String, inFrame frame: String, withUserGesture: Bool, completion: @escaping (Result<String?, Error>) -> Void)
}

/// A frame of a page other than its main frame (`EngineWebContents.subframes(completion:)`).
public struct EngineFrame: Hashable, Sendable {
    public var id: String
    /// The address of the frame's document, as far as the engine knows it.
    public var url: URL?

    public init(id: String, url: URL?) {
        self.id = id
        self.url = url
    }
}

/// Why a script did not run in a frame: the frame is gone, or the engine runs scripts only in the main frame.
public struct EngineFrameError: Error, Equatable, Sendable {
    public init() {}
}

/// What a page shows on a simulated device (`EngineWebContents.devicePageDidChange`).
public struct EngineDevicePage: Equatable, Sendable {
    /// The colors the page shows along its top and bottom edges, as CSS `rgb()` or `rgba()` text: the background of the element there or of one it nests in, else the page's own background.
    public var topColor: String?
    public var bottomColor: String?
    /// The colors of bars the page keeps fixed along its top and bottom edges, which the device's browser extends to the screen's edge, or nil without one.
    public var topBarColor: String?
    public var bottomBarColor: String?
    /// The same for bars fixed along its left and right edges, such as a page's own sidebar.
    public var leftBarColor: String?
    public var rightBarColor: String?
    /// The page's own background, which shows beyond its content.
    public var backgroundColor: String?
    /// How far the page has scrolled down, in CSS pixels, and whether the scroll followed the user's own input rather than a script.
    public var scrollY: Double
    public var scrolledByUser: Bool
    /// Whether the document's viewport meta tag has `viewport-fit=cover`.
    public var coversViewport: Bool
    /// Counts the documents the main frame committed since the emulation began: a report from another document than the last one starts over.
    public var document: Int

    public init(topColor: String? = nil, bottomColor: String? = nil, topBarColor: String? = nil, bottomBarColor: String? = nil, leftBarColor: String? = nil, rightBarColor: String? = nil, backgroundColor: String? = nil, scrollY: Double = 0, scrolledByUser: Bool = false, coversViewport: Bool = false, document: Int = 0) {
        self.topColor = topColor
        self.bottomColor = bottomColor
        self.topBarColor = topBarColor
        self.bottomBarColor = bottomBarColor
        self.leftBarColor = leftBarColor
        self.rightBarColor = rightBarColor
        self.backgroundColor = backgroundColor
        self.scrollY = scrollY
        self.scrolledByUser = scrolledByUser
        self.coversViewport = coversViewport
        self.document = document
    }
}

/// The values a page reads on a simulated device (`EngineWebContents.deviceEmulation`), in CSS pixels.
public struct EngineDeviceEmulation: Equatable, Sendable {
    /// Edge lengths in CSS pixels, as `env(safe-area-inset-*)` reads them.
    public struct Insets: Equatable, Sendable {
        public var top, right, bottom, left: Double
        public init(top: Double = 0, right: Double = 0, bottom: Double = 0, left: Double = 0) {
            self.top = top
            self.right = right
            self.bottom = bottom
            self.left = left
        }
    }

    /// The viewport the page lays out in: `innerWidth` and `innerHeight`.
    public var viewportWidth: Int
    public var viewportHeight: Int
    /// `screen.width` and `screen.height`.
    public var screenWidth: Int
    public var screenHeight: Int
    public var pixelRatio: Double
    public var isLandscape: Bool
    /// Whether the device on its side was turned counterclockwise (its top toward the left), which a page reads as `landscape-primary` at 90°; clockwise, the default (its top toward the right), is `landscape-secondary` at 270°, as measured on an iOS 27.1 simulator. Meaningless while `isLandscape` is false.
    public var isLandscapeReversed: Bool
    public var userAgent: String
    /// `navigator.platform`, or nil to keep the engine's.
    public var platform: String?
    /// `navigator.maxTouchPoints`; 0 leaves touch off.
    public var maxTouchPoints: Int
    /// The safe area of a page without `viewport-fit=cover`.
    public var safeArea: Insets
    /// The safe area of a page whose viewport meta tag has `viewport-fit=cover`.
    public var coverSafeArea: Insets
    /// View points per CSS pixel: the view is `viewportWidth × scale` by `viewportHeight × scale` points.
    public var scale: Double
    /// The heights `svh` and `lvh` read, in CSS pixels, where the device's browser measured them apart from the viewport (`dvh`, which is the actual viewport). Nil leaves both at the viewport's own height.
    public var smallViewportHeight: Int?
    public var largeViewportHeight: Int?
    /// How far the physical host extends above and below the logical viewport, in CSS pixels, measured from the actual display, where the device's native glass lies over the live page. The page's viewport (`vh`, `vw`, `visualViewport`) stays exactly `viewportWidth × viewportHeight`; only the live chrome has insets, and both are 0 otherwise.
    public var paintInsetTop: Int
    public var paintInsetBottom: Int

    public init(viewportWidth: Int, viewportHeight: Int, screenWidth: Int, screenHeight: Int, pixelRatio: Double, isLandscape: Bool, userAgent: String,
                platform: String?, maxTouchPoints: Int, safeArea: Insets, coverSafeArea: Insets, scale: Double,
                smallViewportHeight: Int? = nil, largeViewportHeight: Int? = nil, isLandscapeReversed: Bool = false,
                paintInsetTop: Int = 0, paintInsetBottom: Int = 0) {
        self.paintInsetTop = max(0, paintInsetTop)
        self.paintInsetBottom = max(0, paintInsetBottom)
        self.isLandscapeReversed = isLandscape && isLandscapeReversed
        self.smallViewportHeight = smallViewportHeight
        self.largeViewportHeight = largeViewportHeight
        self.viewportWidth = viewportWidth
        self.viewportHeight = viewportHeight
        self.screenWidth = screenWidth
        self.screenHeight = screenHeight
        self.pixelRatio = pixelRatio
        self.isLandscape = isLandscape
        self.userAgent = userAgent
        self.platform = platform
        self.maxTouchPoints = maxTouchPoints
        self.safeArea = safeArea
        self.coverSafeArea = coverSafeArea
        self.scale = scale
    }

    /// The `screen.orientation` a page reads: `portrait-primary` at 0°, `landscape-primary` at 90° (counterclockwise), or `landscape-secondary` at 270° (clockwise).
    public var screenOrientation: (type: String, angle: Int) {
        guard isLandscape else { return ("portraitPrimary", 0) }
        return isLandscapeReversed ? ("landscapePrimary", 90) : ("landscapeSecondary", 270)
    }
}

public extension EngineWebContents {
    /// A web contents that cannot give the user's gesture runs the function without it.
    func executeJavaScriptWithUserGesture(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) {
        executeJavaScript(script, inWorld: world, completion: completion)
    }
    func readableContentIncludingEnginePages(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {
        readableContent(limit: limit, completion: completion)
    }
    func viewDidEndScale() {}
    var placementZoom: Double? {
        get { nil }
        set {}
    }
    func endPlacementZoom() {}
    var deviceEmulation: EngineDeviceEmulation? {
        get { nil }
        set {}
    }
    var devicePageDidChange: ((EngineDevicePage) -> Void)? {
        get { nil }
        set {}
    }
    var canSetAudioMuted: Bool { false }
    var isAudioMuted: Bool { false }
    @discardableResult func setAudioMuted(_ muted: Bool) -> Bool { false }
    var audioSpectrum: (any EngineAudioSpectrum)? { nil }
    func download(_ url: URL) {}
    func togglePictureInPicture(completion: @escaping (Bool) -> Void) { completion(false) }
    func setAutomaticPictureInPicture(_ enabled: Bool, sourceWindow: NSWindow?, completion: @escaping (Bool) -> Void) { completion(false) }
    /// A web contents without trusted input, such as a stand-in that has no page yet, offers none.
    var input: (any EngineInput)? { nil }
    func subframes(completion: @escaping ([EngineFrame]) -> Void) { completion([]) }
    func executeJavaScript(_ script: String, inWorld world: String, inFrame frame: String, withUserGesture: Bool, completion: @escaping (Result<String?, Error>) -> Void) {
        completion(.failure(EngineFrameError()))
    }
    /// A web contents keeps its own page scripts unless its engine shares them.
    var pageScriptListID: ObjectIdentifier { ObjectIdentifier(self) }
}

/// The script that `togglePictureInPicture` runs, in an isolated world so that the page cannot replace the functions it calls. It looks in the page and its same-origin frames: a video already in picture in picture leaves it; otherwise the playing video, or else the largest one with data, enters it.
public enum EnginePictureInPictureScript {
    /// Toggles the specified video, including WebKit's documented presentation-mode API. Automatic entry keeps the native completion pending behind its own deadline so that it can close a late presentation.
    public static let toggleVideo = """
    (async (video, allowTimeout = true) => {
      if (!video) return false;
      const settle = request => new Promise(resolve => {
        const timer = allowTimeout ? setTimeout(() => resolve(false), 5000) : undefined;
        Promise.resolve(request).then(() => { clearTimeout(timer); resolve(true); },
                                      () => { clearTimeout(timer); resolve(false); });
      });
      const present = mode => new Promise(resolve => {
        let timer;
        const finish = result => {
          clearTimeout(timer);
          video.removeEventListener('webkitpresentationmodechanged', changed);
          resolve(result);
        };
        const changed = () => { if (video.webkitPresentationMode === mode) finish(true); };
        video.addEventListener('webkitpresentationmodechanged', changed);
        if (allowTimeout) timer = setTimeout(() => finish(false), 5000);
        try { video.webkitSetPresentationMode(mode); changed(); } catch { finish(false); }
      });
      try {
        const doc = video.ownerDocument;
        if (doc.pictureInPictureElement === video && typeof doc.exitPictureInPicture === 'function')
          return await settle(doc.exitPictureInPicture());
        if (video.webkitPresentationMode === 'picture-in-picture' && typeof video.webkitSetPresentationMode === 'function')
          return await present('inline');
        if (video.readyState === 0 || video.disablePictureInPicture) return false;
        if (typeof video.requestPictureInPicture === 'function')
          return await settle(video.requestPictureInPicture());
        if (typeof video.webkitSupportsPresentationMode === 'function' &&
            video.webkitSupportsPresentationMode('picture-in-picture') && typeof video.webkitSetPresentationMode === 'function')
          return await present('picture-in-picture');
      } catch {}
      return false;
    })
    """

    /// Automatic entry requires a playing, audible video at least 160 by 90 CSS pixels and a valid decoded size. Ownership lives in the isolated world, so leaving and reentering PiP manually clears it even for the same video.
    public static func automatic(starting: Bool) -> String {
        """
        (async () => {
          const key = '__archAutomaticPictureInPicture';
          const shown = video => video.ownerDocument.pictureInPictureElement === video || video.webkitPresentationMode === 'picture-in-picture';
          const toggle = \(toggleVideo);
          const old = globalThis[key];
          if (!\(starting ? "true" : "false")) {
            if (!old) return false;
            old.wanted = false;
            if (old.video && shown(old.video)) {
              const stopped = await toggle(old.video);
              if (stopped || !shown(old.video)) old.clear();
              return stopped;
            }
            return false;
          }
          if (old) return false;
          const documents = [];
          const collect = doc => {
            documents.push(doc);
            for (const frame of doc.querySelectorAll('iframe, frame')) {
              try { if (frame.contentDocument) collect(frame.contentDocument); } catch {}
            }
          };
          collect(document);
          const videos = documents.flatMap(doc => [...doc.querySelectorAll('video')]);
          if (documents.some(doc => doc.pictureInPictureElement) || videos.some(shown)) return false;
          const eligible = videos.filter(video => {
            const box = video.getBoundingClientRect();
            return !video.paused && !video.ended && !video.muted && video.volume > 0 && video.readyState >= 2 &&
              !video.disablePictureInPicture && Number.isFinite(video.videoWidth) && video.videoWidth > 0 &&
              Number.isFinite(video.videoHeight) && video.videoHeight > 0 &&
              Number.isFinite(box.width) && Number.isFinite(box.height) && box.width >= 160 && box.height >= 90 &&
              (typeof video.requestPictureInPicture === 'function' ||
               (typeof video.webkitSupportsPresentationMode === 'function' && video.webkitSupportsPresentationMode('picture-in-picture')));
          });
          eligible.sort((a, b) => { const x = a.getBoundingClientRect(), y = b.getBoundingClientRect(); return y.width * y.height - x.width * x.height; });
          const video = eligible[0];
          if (!video) return false;
          const state = { video, wanted: true, entered: false };
          const changed = () => {
            if (shown(video)) state.entered = true;
            else if (state.entered) state.clear();
          };
          state.clear = () => {
            if (globalThis[key] === state) delete globalThis[key];
            for (const name of ['enterpictureinpicture', 'leavepictureinpicture', 'webkitpresentationmodechanged']) video.removeEventListener(name, changed);
          };
          globalThis[key] = state;
          for (const name of ['enterpictureinpicture', 'leavepictureinpicture', 'webkitpresentationmodechanged']) video.addEventListener(name, changed);
          let timer;
          const request = (async () => {
            const started = await toggle(video, false);
            if (!started) { state.clear(); return false; }
            changed();
            if (!state.wanted && globalThis[key] === state) {
              const stopped = !shown(video) || await toggle(video);
              if (stopped || !shown(video)) state.clear();
              return false;
            }
            if (!shown(video)) { state.clear(); return false; }
            return globalThis[key] === state;
          })();
          return await Promise.race([
            request.finally(() => clearTimeout(timer)),
            new Promise(resolve => { timer = setTimeout(() => { state.wanted = false; resolve(false); }, 5000); })
          ]);
        })()
        """
    }

    public static let toggle = """
    (async () => {
      const documents = [];
      const collect = doc => {
        documents.push(doc);
        for (const frame of doc.querySelectorAll('iframe, frame')) {
          try { if (frame.contentDocument) collect(frame.contentDocument); } catch {}
        }
      };
      collect(document);
      const toggleVideo = \(toggleVideo);
      const shown = documents.find(doc => doc.pictureInPictureElement);
      if (shown) return toggleVideo(shown.pictureInPictureElement);
      const allVideos = documents.flatMap(doc => [...doc.querySelectorAll('video')]);
      const presented = allVideos.find(video => video.webkitPresentationMode === 'picture-in-picture');
      if (presented) return toggleVideo(presented);
      const videos = allVideos.filter(video => video.readyState > 0 && !video.disablePictureInPicture &&
        (typeof video.requestPictureInPicture === 'function' ||
         (typeof video.webkitSupportsPresentationMode === 'function' && video.webkitSupportsPresentationMode('picture-in-picture'))));
      const area = video => { const box = video.getBoundingClientRect(); return box.width * box.height; };
      const video = videos.find(video => !video.paused && !video.ended) || videos.sort((a, b) => area(b) - area(a))[0];
      return toggleVideo(video);
    })()
    """
}

/// A tab's developer tools, which the app opens, closes, and places through `DevToolsDock`.
public protocol EngineDevTools: AnyObject {
    var isOpen: Bool { get }
    /// The view the tools fill while they are open, for the app to place beside the page or in a window of its own.
    var view: NSView? { get }
    /// Whether the app chooses where the tools go. An engine that attaches its tools inside the page's view returns false; its tools have their own docking controls.
    var isPlacedByApp: Bool { get }
    /// Called when the tools open in a view or close.
    var didChangeView: (() -> Void)? { get set }
    /// Answers what the tools themselves ask the user, apart from the page's own questions. Tools whose engine shows its own panels never call it.
    var uiDelegate: (any EngineDevToolsUIDelegate)? { get set }
    func open()
    /// Opens the tools in Arch's color tokens, for tools whose look the engine can change; others open as `open()` does.
    func open(colorTokens: EngineColorTokens)
    /// Gives the open tools new color tokens, as when their tab's Space changes its tint or the tab moves to another Space: tools whose look the engine can change take them at once and keep them when their front-end loads again; others keep the look they opened with. Does nothing while the tools are closed.
    func setColorTokens(_ colorTokens: EngineColorTokens)
    /// Whether the tools, as last opened, paint no surface of their own, so the app's view behind them shows: the app then draws nothing behind them but the window. Tools that paint their own surfaces return false.
    var showsViewBehind: Bool { get }
    func close()
    /// Captures the open tools as they show in `view`, sized in points, for a still that stands in for them where their view is not; nil while they are closed or the engine cannot capture them. Tools that attach inside the page's view (`isPlacedByApp` false) give the page's view as it shows with them, which stands in for the page and the tools together. Calls `completion` once on the main thread.
    func captureView(completion: @escaping (NSImage?) -> Void)
    /// Whether the tools can list and run the commands of their own command menu: false for tools that have none, as WebKit's, and for tools whose engine cannot reach their front-end's modules. True while closed when the engine can prepare tools out of sight (`prepareCommandSearch(colorTokens:)`).
    var listsCommands: Bool { get }
    /// Gets the tools ready to list commands while they are closed, which the app calls before the first search of a command palette and again for each palette it opens. Tools whose engine can list commands while closed prepare themselves out of sight: they show no view, report no change through `didChangeView`, and keep `isOpen` false until `open()` or `open(colorTokens:)` promotes them. Tools that are open already stay as they are. Pass the tokens the tools should look with. Does nothing for tools that cannot list commands.
    func prepareCommandSearch(colorTokens: EngineColorTokens)
    /// Ends what `prepareCommandSearch(colorTokens:)` began, as the palette's dismiss, cancel, or switch to another tab does: tools prepared out of sight are discarded, and tools the app opened or that were open before are left alone. Safe to call without a prepare, and more than once.
    func endCommandSearch()
    /// The commands of the tools' own command menu whose names match `query`, best match first, at most `limit`: what the tools list when their user types `>` in Quick Open. They come from the tools themselves, so they follow the tools' version and what the open panels offer. Tools prepared out of sight may need a moment to start, which the call waits for a bounded time. Calls `completion` once on the main thread, with nil when the tools are neither open nor prepared, cannot list commands, do not answer, or the search ended or a newer call began first.
    func commands(matching query: String, limit: Int, completion: @escaping ([EngineDevToolsCommand]?) -> Void)
    /// Runs the command that `commands(matching:limit:completion:)` listed under `id`, in these tools alone. For a command whose `requiresVisibleTools` is true, the app calls `open(colorTokens:)` first, so the tools show what the command reveals. `completion` takes whether the tools found and ran it; false when they closed, reloaded without it, or do not know it.
    func runCommand(_ id: String, completion: @escaping (Bool) -> Void)
    /// Whether the tools, as last opened, show the app's device preview toggle in their own toolbar, beside Select an Element. Tools that show none return false, and the app offers the toggle itself.
    var showsDevicePreviewToggle: Bool { get }
    /// Whether the device preview is on, which the tools' toggle shows. Tools without the toggle ignore it.
    var isDevicePreviewOn: Bool { get set }
    /// Called on the main thread when the user clicks the tools' device preview toggle.
    var didToggleDevicePreview: (() -> Void)? { get set }
}

/// A command of the developer tools' command menu.
public struct EngineDevToolsCommand: Equatable, Identifiable, Sendable {
    /// The tools' own key for the command, which `EngineDevTools.runCommand(_:completion:)` takes back.
    public var id: String
    public var title: String
    /// The group the tools list the command under, such as Panel or Appearance.
    public var section: String
    /// The shortcut the tools show for it, empty when it has none.
    public var shortcut: String
    /// The tools' own name for the command's action, such as `emulation.capture-screenshot`, which does not change with the language. Empty when the engine names none.
    public var actionID: String
    /// Whether the command shows something in the tools, such as a panel or the drawer, so the app opens the tools in view before it runs it. False for a command that does its work without the tools showing, as a setting or a reload.
    public var requiresVisibleTools: Bool

    public init(id: String, title: String, section: String, shortcut: String = "", actionID: String = "", requiresVisibleTools: Bool = false) {
        self.id = id
        self.title = title
        self.section = section
        self.shortcut = shortcut
        self.actionID = actionID
        self.requiresVisibleTools = requiresVisibleTools
    }
}

/// A dialog of the developer tools themselves, as when they ask before they clear the browser's cookies.
public enum EngineDevToolsDialog: Equatable {
    case alert(String), confirm(String), prompt(String, defaultText: String)
}

/// What the developer tools ask the user, for the window that shows them. Each completion is called once, and after the tools close it does nothing.
public protocol EngineDevToolsUIDelegate: AnyObject {
    /// Shows the dialog. `completion` takes whether the user accepted and, for a prompt, the text. The tools wait for it.
    func devTools(_ devTools: any EngineDevTools, runDialog dialog: EngineDevToolsDialog, completion: @escaping (Bool, String?) -> Void)
    /// The dialog that waits ended without an answer.
    func devToolsDidCancelDialog(_ devTools: any EngineDevTools)
    /// Shows a panel for files, a folder, or a place to save a file. The request names no asker, since no page asks. `completion` takes nil for a cancel.
    func devTools(_ devTools: any EngineDevTools, runFileChooser request: EngineFileChooserRequest, completion: @escaping ([URL]?) -> Void)
    /// Asks whether the tools may read and write the files in `folder`, which the user chose or the page named. The engine remembers a yes for the profile until the tools remove the folder.
    func devTools(_ devTools: any EngineDevTools, requestAccessToFolder folder: URL, completion: @escaping (Bool) -> Void)
    /// Shows a certificate, in DER encoding, followed by its issuers'.
    func devTools(_ devTools: any EngineDevTools, showCertificates certificates: [Data])
}

extension EngineDevTools {
    public var uiDelegate: (any EngineDevToolsUIDelegate)? {
        get { nil }
        set {}
    }
    public func open(colorTokens: EngineColorTokens) { open() }
    public func setColorTokens(_ colorTokens: EngineColorTokens) {}
    public var showsViewBehind: Bool { false }
    public func captureView(completion: @escaping (NSImage?) -> Void) { completion(nil) }
    public var listsCommands: Bool { false }
    public func prepareCommandSearch(colorTokens: EngineColorTokens) {}
    public func endCommandSearch() {}
    public func commands(matching query: String, limit: Int, completion: @escaping ([EngineDevToolsCommand]?) -> Void) { completion(nil) }
    public func runCommand(_ id: String, completion: @escaping (Bool) -> Void) { completion(false) }
    public var showsDevicePreviewToggle: Bool { false }
    public var isDevicePreviewOn: Bool {
        get { false }
        set {}
    }
    public var didToggleDevicePreview: (() -> Void)? {
        get { nil }
        set {}
    }
}

/// Colors by role name, such as `surface-window` or `syntax-keyword`, each a CSS color, in the light and dark appearances: the app's color tokens as an engine's web screens take them.
public struct EngineColorTokens: Equatable {
    public var light: [String: String]
    public var dark: [String: String]

    public init(light: [String: String], dark: [String: String]) {
        self.light = light
        self.dark = dark
    }

    /// The tokens as CSS custom properties named `--arch-<role>`, sorted by role: the light values under `lightSelector` and the dark ones under `darkSelector`, such as `:root` and `:root.dark`. A selector that opens blocks of its own, such as `@media (prefers-color-scheme: dark) { :root`, gets its closing braces.
    public func css(lightSelector: String, darkSelector: String) -> String {
        func block(_ selector: String, _ values: [String: String]) -> String {
            let lines = values.keys.sorted().map { "  --arch-\($0): \(values[$0]!);" }
            let closing = String(repeating: " }", count: selector.filter { $0 == "{" }.count)
            return "\(selector) {\n" + lines.joined(separator: "\n") + "\n}" + closing
        }
        return block(lightSelector, light) + "\n" + block(darkSelector, dark)
    }
}

/// Input that the engine delivers to the page as the user's own: the page's handlers see its events with `isTrusted` true, and the page's default actions follow as for the user's mouse and keyboard. The agents' action tools use it when a tab offers it (`docs/agents.md`, Engine members).
///
/// Points are in the page's viewport, in points from the top-left corner of the area that shows the page. An element's box from `getBoundingClientRect()`, in CSS pixels, maps to it as `(x - visualViewport.offsetLeft) * visualViewport.scale * zoomFactor`, and likewise for `y`.
///
/// Each method sends all its events or throws `EngineInputError` and sends none. The page handles events in order after the method returns.
/// The engine finds the element under each pointer event, or the focused element for each key and text, when the page handles it.
/// A page may move an element under the point or move focus after the caller checks it. A caller that must act on one element checks the target in the event itself (`docs/agents.md`, Actions).
public protocol EngineInput: AnyObject {
    /// Moves the pointer to `point` with no button pressed.
    func movePointer(to point: CGPoint, modifiers: EngineInputModifiers) throws
    /// Presses and releases the primary button at `point` `count` times, from 1 to 3, as a single, double, or triple click does. No pointer move goes first, so the page gets no event between a caller's check of what lies at the point and the press; the press itself makes the element under it the hovered one. A click with Control fires the page's `contextmenu` event, as on a Mac.
    func click(at point: CGPoint, count: Int, modifiers: EngineInputModifiers) throws
    /// Presses and releases `button` at `point` `count` times, as `click(at:count:modifiers:)` does for the primary button. The secondary button, and the primary one with Control, fire the page's `contextmenu` event, after which the engine opens its context menu unless the page, or a listener of the caller's that runs before the page's, prevents the event's default action; the middle button fires `auxclick`. Each event goes to the frame under the point, whatever its site.
    func click(at point: CGPoint, count: Int, button: EngineMouseButton, modifiers: EngineInputModifiers) throws
    /// Presses `button` at `point` and holds it, for a drag that `dragPointer(to:button:modifiers:)` moves and `releaseButton(_:at:modifiers:)` ends.
    func pressButton(_ button: EngineMouseButton, at point: CGPoint, modifiers: EngineInputModifiers) throws
    /// Moves the pointer to `point` with `button` held, as after `pressButton(_:at:modifiers:)`.
    func dragPointer(to point: CGPoint, button: EngineMouseButton, modifiers: EngineInputModifiers) throws
    /// Releases `button` at `point`.
    func releaseButton(_ button: EngineMouseButton, at point: CGPoint, modifiers: EngineInputModifiers) throws
    /// Turns the wheel with the pointer at `point` by `deltaX` and `deltaY` points, signed as DOM's `WheelEvent`: positive values scroll right and down. Each delta is rounded to whole points and clamped to `EngineWheelTurn.maximumDelta` either way; engines refuse a delta that is not finite.
    func scroll(at point: CGPoint, deltaX: Double, deltaY: Double, modifiers: EngineInputModifiers) throws
    /// Presses and releases a key in the page's focused element, or in its document when no element has focus. With Command, a key that the page leaves unhandled runs the editing command the key names on a Mac, such as Select All, Copy, Cut, Paste, Undo, Redo, Bold, Italic, or Underline, in the page's focused frame, and reaches no menu of the app.
    func press(_ key: EngineKey, modifiers: EngineInputModifiers) throws
    /// Inserts text at the selection of the page's focused element, as an input method commits it: the page receives input events, and on Chromium a keypress for each character, but no keydown or keyup. Text outside the Basic Multilingual Plane, such as most emoji, goes whole. Engines refuse text with a line break or a control character, which can submit a form as Enter does; `press(.enter, modifiers:)` types one. Nothing is inserted while no editable element has focus.
    func insertText(_ text: String) throws
}

/// A mouse button that `EngineInput` presses.
public enum EngineMouseButton: String, Hashable, Sendable {
    case primary, secondary, middle
}

public extension EngineInput {
    /// An input that has only the primary button refuses the others.
    func click(at point: CGPoint, count: Int, button: EngineMouseButton, modifiers: EngineInputModifiers) throws {
        guard button == .primary else { throw EngineInputError.unsupported }
        try click(at: point, count: count, modifiers: modifiers)
    }
    func pressButton(_ button: EngineMouseButton, at point: CGPoint, modifiers: EngineInputModifiers) throws { throw EngineInputError.unsupported }
    func dragPointer(to point: CGPoint, button: EngineMouseButton, modifiers: EngineInputModifiers) throws { throw EngineInputError.unsupported }
    func releaseButton(_ button: EngineMouseButton, at point: CGPoint, modifiers: EngineInputModifiers) throws { throw EngineInputError.unsupported }
}

/// Why an `EngineInput` method sent nothing.
public enum EngineInputError: Error, Equatable, Sendable {
    /// The page's view is in no window, as for a tab that no window shows.
    case notInWindow
    /// The point lies outside the area that shows the page.
    case outsideView
    /// The engine has not created the page yet, or it has closed.
    case noPage
    /// The input needs the page's window to be the key window, or a key needs the page to have its window's keyboard focus, and it does not.
    case notFocused
    /// The engine does not deliver this input as the user's own, such as a character without a key, text with a line break or a control character, a click count outside 1 to 3, a button the engine has no event for, or a wheel delta that is not finite.
    case unsupported
}

/// The whole-point deltas that both adapters send for `EngineInput.scroll`, within the range that every engine's wheel event holds.
public struct EngineWheelTurn: Hashable, Sendable {
    /// The largest delta either way, in points: many times any page's height, so a turn by it reaches the end of a scrolling area, and far inside the 32-bit range of the engines' wheel events.
    public static let maximumDelta = 100_000
    public var deltaX: Int
    public var deltaY: Int

    /// Rounds and clamps each delta; throws `EngineInputError.unsupported` for one that is not finite.
    public init(deltaX: Double, deltaY: Double) throws {
        guard deltaX.isFinite, deltaY.isFinite else { throw EngineInputError.unsupported }
        let limit = Double(Self.maximumDelta)
        self.deltaX = Int(min(max(deltaX, -limit), limit).rounded())
        self.deltaY = Int(min(max(deltaY, -limit), limit).rounded())
    }
}

/// The modifier keys held during an `EngineInput` click, move, or key press.
public struct EngineInputModifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) {
        self.rawValue = rawValue
    }
    public static let shift = EngineInputModifiers(rawValue: 1 << 0)
    public static let control = EngineInputModifiers(rawValue: 1 << 1)
    public static let option = EngineInputModifiers(rawValue: 1 << 2)
    public static let command = EngineInputModifiers(rawValue: 1 << 3)
}

/// A key of the US keyboard layout that `EngineInput.press(_:modifiers:)` presses.
public enum EngineKey: Hashable, Sendable {
    case enter, tab, escape, backspace, delete, space
    case arrowUp, arrowDown, arrowLeft, arrowRight, home, end, pageUp, pageDown
    /// The key that types this character without modifiers: a lowercase letter, a digit, or one of `` ` - = [ ] \ ; ' , . / ``. Any other character has no key, and `stroke(with:)` returns nil for it.
    case character(Character)

    /// The key that DOM's `KeyboardEvent.key` names, such as `Enter`, `ArrowUp`, `" "`, or a letter in either case; nil for a name without a key here.
    public init?(domKey: String) {
        if let key = Self.namedKeys[domKey] {
            self = key
        } else if domKey.count == 1, let character = domKey.lowercased().first, Self.characterKeys[character] != nil {
            self = .character(character)
        } else {
            return nil
        }
    }

    /// The virtual key code of the US layout's key that types `character`, with or without Shift; nil for a character that no such key types, such as a space, a line break, or an accented letter.
    public static func keyCode(typing character: Character) -> UInt16? {
        characterKeys[character]?.keyCode ?? characterKeys.first { $0.value.shifted == character }?.value.keyCode
    }

    /// How macOS describes pressing the key with `modifiers`, from which both adapters build their events; nil for a character without a key on the US layout.
    public func stroke(with modifiers: EngineInputModifiers) -> EngineKeyStroke? {
        let keyCode: UInt16, character: Character
        switch self {
        case .enter: (keyCode, character) = (0x24, "\r")
        case .tab: (keyCode, character) = (0x30, "\t")
        case .escape: (keyCode, character) = (0x35, "\u{1B}")
        case .backspace: (keyCode, character) = (0x33, "\u{7F}")
        case .delete: (keyCode, character) = (0x75, "\u{F728}")
        case .space: (keyCode, character) = (0x31, " ")
        case .arrowUp: (keyCode, character) = (0x7E, "\u{F700}")
        case .arrowDown: (keyCode, character) = (0x7D, "\u{F701}")
        case .arrowLeft: (keyCode, character) = (0x7B, "\u{F702}")
        case .arrowRight: (keyCode, character) = (0x7C, "\u{F703}")
        case .home: (keyCode, character) = (0x73, "\u{F729}")
        case .end: (keyCode, character) = (0x77, "\u{F72B}")
        case .pageUp: (keyCode, character) = (0x74, "\u{F72C}")
        case .pageDown: (keyCode, character) = (0x79, "\u{F72D}")
        case .character(let typed):
            guard let key = Self.characterKeys[typed] else { return nil }
            (keyCode, character) = (key.keyCode, typed)
        }
        var unmodified = character
        if modifiers.contains(.shift), case .character = self {
            unmodified = Self.characterKeys[character]?.shifted ?? character
        }
        var modified = unmodified
        if modifiers.contains(.control), case .character = self, character.isLetter, let ascii = character.asciiValue {
            modified = Character(Unicode.Scalar(ascii & 0x1F))
        }
        let typesCharacter = switch self {
        case .enter, .space, .character: modifiers.isDisjoint(with: [.command, .control])
        default: false
        }
        return EngineKeyStroke(keyCode: keyCode, characters: String(modified), charactersIgnoringModifiers: String(unmodified), typesCharacter: typesCharacter)
    }

    private static let namedKeys: [String: EngineKey] = [
        "Enter": .enter, "Tab": .tab, "Escape": .escape, "Backspace": .backspace, "Delete": .delete, " ": .space,
        "ArrowUp": .arrowUp, "ArrowDown": .arrowDown, "ArrowLeft": .arrowLeft, "ArrowRight": .arrowRight,
        "Home": .home, "End": .end, "PageUp": .pageUp, "PageDown": .pageDown,
    ]

    /// The character keys of the US layout by the character each types: the key's code and the character it types with Shift.
    private static let characterKeys: [Character: (keyCode: UInt16, shifted: Character)] = [
        "a": (0x00, "A"), "s": (0x01, "S"), "d": (0x02, "D"), "f": (0x03, "F"), "h": (0x04, "H"), "g": (0x05, "G"), "z": (0x06, "Z"),
        "x": (0x07, "X"), "c": (0x08, "C"), "v": (0x09, "V"), "b": (0x0B, "B"), "q": (0x0C, "Q"), "w": (0x0D, "W"), "e": (0x0E, "E"),
        "r": (0x0F, "R"), "y": (0x10, "Y"), "t": (0x11, "T"), "1": (0x12, "!"), "2": (0x13, "@"), "3": (0x14, "#"), "4": (0x15, "$"),
        "6": (0x16, "^"), "5": (0x17, "%"), "=": (0x18, "+"), "9": (0x19, "("), "7": (0x1A, "&"), "-": (0x1B, "_"), "8": (0x1C, "*"),
        "0": (0x1D, ")"), "]": (0x1E, "}"), "o": (0x1F, "O"), "u": (0x20, "U"), "[": (0x21, "{"), "i": (0x22, "I"), "p": (0x23, "P"),
        "l": (0x25, "L"), "j": (0x26, "J"), "'": (0x27, "\""), "k": (0x28, "K"), ";": (0x29, ":"), "\\": (0x2A, "|"), ",": (0x2B, "<"),
        "/": (0x2C, "?"), "n": (0x2D, "N"), "m": (0x2E, "M"), ".": (0x2F, ">"), "`": (0x32, "~"),
    ]
}

/// One key press as macOS describes it.
public struct EngineKeyStroke: Hashable, Sendable {
    /// The virtual key code, as Carbon's `kVK_` constants number the keys of the US layout.
    public var keyCode: UInt16
    /// The characters AppKit reports for the press: Shift's character on the US layout, and a letter's control character with Control. Option leaves the key's own character.
    public var characters: String
    /// The characters with Shift alone applied, as AppKit's `charactersIgnoringModifiers`.
    public var charactersIgnoringModifiers: String
    /// Whether the press types a character, which DOM reports as a keypress: Enter, Space, and character keys without Command or Control.
    public var typesCharacter: Bool

    public init(keyCode: UInt16, characters: String, charactersIgnoringModifiers: String, typesCharacter: Bool) {
        self.keyCode = keyCode
        self.characters = characters
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.typesCharacter = typesCharacter
    }
}

extension EngineWebContents {
    /// An engine without content rules blocks nothing this way.
    public func setBlockingRules(_ encodedRules: String?, completion: @escaping (Bool) -> Void) {
        completion(false)
    }

    public var appliesRequestRules: Bool { false }
    public func setRequestRules(_ rules: [EngineRequestRule]) {}
    public var appliesUserStyleSheets: Bool { false }
    public func setUserStyleSheets(_ sheets: [EngineUserStyleSheet]) {}
    public func setUsesSystemFormControls(_ usesSystemFormControls: Bool) {}
    public func requestRecords(clearing: Bool) -> [EngineRequestRecord] { [] }
}

/// A rule for the requests of a web contents that the engine applies itself (`EngineWebContents.setRequestRules(_:)`). Every rule that matches a request applies to it: any block blocks it, the first mock answers it, the first redirect sends it on, modifications add up, and an observe rule records it, as every matching rule does.
public struct EngineRequestRule: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case observe(bodies: Bool)
        case block
        case redirect(to: String)
        case mock(status: Int, headers: [String: String], body: String)
        /// Sets and removes request headers, and replaces the request body when `body` is given.
        case modify(setHeaders: [String: String], removeHeaders: [String], body: String?)
    }

    /// The name the records carry.
    public var id: String
    /// A regular expression for the request's address, matched case-insensitively.
    public var urlFilter: String
    /// The host of the documents whose requests it matches, with its subdomains; nil for every document.
    public var site: String?
    /// The methods it matches, uppercased; every method when empty.
    public var methods: [String]
    public var action: Action

    public init(id: String, urlFilter: String, site: String?, methods: [String], action: Action) {
        self.id = id
        self.urlFilter = urlFilter
        self.site = site
        self.methods = methods
        self.action = action
    }
}

/// A request that request rules matched, as the engine saw it.
public struct EngineRequestRecord: Equatable, Sendable {
    public var url: String
    public var method: String
    /// The kind of resource, as `document`, `subdocument`, `stylesheet`, `script`, `image`, `font`, `media`, `xhr` (also for `fetch`), `ping`, `worker`, or `other`.
    public var resourceType: String
    public var rules: [String]
    public var date: Date
    public var blocked: Bool
    public var mocked: Bool
    /// Whether a worker without a tab, such as a service worker, sent it.
    public var fromWorker: Bool
    public var redirectedTo: String?
    /// The response's status, or nil without a response.
    public var status: Int?
    public var requestHeaders: [String: String]
    public var responseHeaders: [String: String]
    public var requestBody: String?
    public var responseBody: String?
    public var error: String?

    public init(url: String, method: String, resourceType: String, rules: [String], date: Date, blocked: Bool = false, mocked: Bool = false, fromWorker: Bool = false,
                redirectedTo: String? = nil, status: Int? = nil, requestHeaders: [String: String] = [:], responseHeaders: [String: String] = [:],
                requestBody: String? = nil, responseBody: String? = nil, error: String? = nil) {
        self.url = url
        self.method = method
        self.resourceType = resourceType
        self.rules = rules
        self.date = date
        self.blocked = blocked
        self.mocked = mocked
        self.fromWorker = fromWorker
        self.redirectedTo = redirectedTo
        self.status = status
        self.requestHeaders = requestHeaders
        self.responseHeaders = responseHeaders
        self.requestBody = requestBody
        self.responseBody = responseBody
        self.error = error
    }
}
