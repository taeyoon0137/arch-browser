// Opens WebKit's Web Inspector inside the app through WebKit's private `_inspector` object, behind the private API flags. With a flag off or a member missing, WebKit tabs offer no developer tools of their own and stay inspectable from the system's browser.
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import WebKit

/// The private members the inspector uses, registered on the flags page. Each is looked up by name and checked before use.
enum WebKitInspectorAPI {
    static let inspectorAPIID = "webkit.inspector"
    static let developerExtrasAPIID = "webkit.developerExtras"
    static let featureID = "webkit.webInspector"
    /// The inspector's actions, each without arguments.
    static let actions = ["show", "close", "attach"]

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: inspectorAPIID, name: "WKWebView._inspector", framework: "WebKit") {
            guard let inspector = NSClassFromString("_WKInspector") else { return false }
            return WKWebView.instancesRespond(to: NSSelectorFromString("_inspector"))
                && (actions + ["isVisible"]).allSatisfy { inspector.instancesRespond(to: NSSelectorFromString($0)) }
        })
        flags.register(PrivateAPI(id: developerExtrasAPIID, name: "WKPreferences._developerExtrasEnabled", framework: "WebKit") {
            WKPreferences.instancesRespond(to: NSSelectorFromString("_setDeveloperExtrasEnabled:"))
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Web Inspector inside WebKit pages", apiIDs: [inspectorAPIID, developerExtrasAPIID], area: .developerTools))
    }

    /// Whether the feature may run now. The flags live on the main thread, where web views are made.
    static var isAllowed: Bool { MainActor.assumeIsolated { PrivateAPIFlags.shared.allows(featureID) } }

    /// Turns on WebKit's developer extras, without which the inspector does not open. The page context menu still leaves WebKit's Inspect Element item out, as it holds only items both engines run.
    static func enableDeveloperExtras(in preferences: WKPreferences) {
        // Key-value coding finds the `_setDeveloperExtrasEnabled:` setter the availability check looked for.
        preferences.setValue(true, forKey: "developerExtrasEnabled")
    }
}

/// WebKit's Web Inspector for one page. WebKit attaches it beside the web view inside the page's view and resizes the web view; its own toolbar docks it to another side or moves it into a window of its own.
final class WebKitDevTools: EngineDevTools {
    private unowned let webView: WKWebView
    /// The inspector stays inside the page's view, so the app has no view to place.
    var view: NSView? { nil }
    var didChangeView: (() -> Void)?
    var isPlacedByApp: Bool { false }

    /// The window the page's view was in when the inspector last fitted it, to tell when the page moves to another window.
    private weak var fittedWindow: NSWindow?
    /// WebKit clamps a side inspector when a window narrows. Remember the width before that clamp, unless the user resized it since.
    private var sideWidth: (requested: CGFloat, shown: CGFloat, room: CGFloat)?

    init(webView: WKWebView, pageView: WebKitPageView?) {
        self.webView = webView
        // WebKit keeps an attached inspector at its current height as the page's view changes size, held to at most three quarters of it, and does not save that height. A page that moves through a lower window would come back with the inspector at that window's height. Once the page shows in another window, attaching again makes WebKit lay the inspector out anew from the height the user last chose, which it saved, held to the new window's page (`WebInspectorUIProxy::platformAttach`).
        pageView?.willLeaveWindow = { [weak self] in self?.rememberSideWidth() }
        pageView?.didMoveToWindow = { [weak self] in self?.fitToWindow() }
    }

    private var sideInspector: WKWebView? {
        guard let page = webView.superview, webView.frame.height == page.bounds.height else { return nil }
        return page.subviews.compactMap { $0 as? WKWebView }.first { $0 !== webView && !$0.isHidden && $0.frame.width < page.bounds.width }
    }

    private func rememberSideWidth() {
        guard let tools = sideInspector else { sideWidth = nil; return }
        let width = tools.frame.width
        if sideWidth?.shown != width { sideWidth = (width, width, webView.frame.width) }
    }

    private func fitToWindow() {
        guard let window = webView.window, window !== fittedWindow else { return }
        let moved = fittedWindow != nil
        fittedWindow = window
        guard moved, isOpen else { return }
        // After WebKit's own layout for the new size, which it runs on the next turn.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.webView.window === window, self.isOpen else { return }
            if self.isAttachedAtBottom {
                self.perform("attach")
            } else if let tools = self.sideInspector, let width = self.sideWidth {
                // Preserve WebKit's own minimum page width. Reattaching would move a side inspector to the bottom.
                let grow = min(width.requested - tools.frame.width, self.webView.frame.width - width.room)
                if grow > 0 {
                    var panel = tools.frame
                    var page = self.webView.frame
                    if panel.minX < page.minX { page.origin.x += grow } else { panel.origin.x -= grow }
                    panel.size.width += grow
                    page.size.width -= grow
                    tools.frame = panel
                    self.webView.frame = page
                }
                self.sideWidth = (width.requested, tools.frame.width, self.webView.frame.width)
            }
        }
    }

    /// Whether the inspector shows inside the page's view along its bottom edge: WebKit's `attach` attaches it there, so attaching again keeps its side. An inspector on a side, or in a window of its own, is left as it is.
    private var isAttachedAtBottom: Bool {
        guard let pageView = webView.superview,
              let inspectorView = pageView.subviews.first(where: { $0 !== webView && $0 is WKWebView && !$0.isHidden }) else { return false }
        return abs(inspectorView.frame.width - pageView.bounds.width) < 1 && inspectorView.frame.height < pageView.bounds.height - 1
    }

    private var inspector: NSObject? {
        // A window move can run after the user has disabled the inspector.
        guard WebKitInspectorAPI.isAllowed else { return nil }
        return webView.value(forKey: "_inspector") as? NSObject
    }

    var isOpen: Bool { inspector?.value(forKey: "visible") as? Bool ?? false }

    /// A web view made while the private API flags were off has no developer extras, so they go on first. The web view shares its configuration's preferences, and the page follows their changes.
    func open() {
        guard WebKitInspectorAPI.isAllowed else { return }
        fittedWindow = webView.window
        WebKitInspectorAPI.enableDeveloperExtras(in: webView.configuration.preferences)
        perform("show")
    }

    func close() { perform("close") }

    /// The page's view as it shows with the attached inspector in it: WebKit puts the inspector's own web view beside the page's inside the page's view, so each web view's snapshot goes in its place, at the page view's size in points. Nil while the inspector is closed or shows in a window of its own.
    func captureView(completion: @escaping (NSImage?) -> Void) {
        guard isOpen, let pageView = webView.superview else { return completion(nil) }
        let webViews = pageView.subviews.compactMap { $0 as? WKWebView }.filter { !$0.isHidden && $0.frame.width > 0 && $0.frame.height > 0 }
        guard webViews.count > 1 else { return completion(nil) }
        let size = pageView.bounds.size
        let flipped = pageView.isFlipped
        let background = sideInspector?.underPageBackgroundColor
        var shots: [(frame: NSRect, image: NSImage)] = []
        var remaining = webViews.count
        for view in webViews {
            let frame = view.frame
            view.takeSnapshot(with: nil) { image, _ in
                if let image { shots.append((frame, image)) }
                remaining -= 1
                guard remaining == 0 else { return }
                guard shots.count == webViews.count else { return completion(nil) }
                completion(NSImage(size: size, flipped: flipped) { rect in
                    // A side inspector can leave an inset above its web view. Keep the surface there in its still.
                    if let background { background.setFill(); rect.fill() }
                    for shot in shots { shot.image.draw(in: shot.frame) }
                    return true
                })
            }
        }
    }

    private func perform(_ action: String) {
        _ = inspector?.perform(NSSelectorFromString(action))
    }
}
