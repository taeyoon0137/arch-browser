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

    init(webView: WKWebView) {
        self.webView = webView
    }

    private var inspector: NSObject? { webView.value(forKey: "_inspector") as? NSObject }

    var isOpen: Bool { inspector?.value(forKey: "visible") as? Bool ?? false }

    /// A web view made while the private API flags were off has no developer extras, so they go on first. The web view shares its configuration's preferences, and the page follows their changes.
    func open() {
        WebKitInspectorAPI.enableDeveloperExtras(in: webView.configuration.preferences)
        perform("show")
        perform("attach")
    }

    func close() { perform("close") }

    /// The page's view as it shows with the attached inspector in it: WebKit puts the inspector's own web view beside the page's inside the page's view, so each web view's snapshot goes in its place, at the page view's size in points. Nil while the inspector is closed or shows in a window of its own.
    func captureView(completion: @escaping (NSImage?) -> Void) {
        guard isOpen, let pageView = webView.superview else { return completion(nil) }
        let webViews = pageView.subviews.compactMap { $0 as? WKWebView }.filter { !$0.isHidden && $0.frame.width > 0 && $0.frame.height > 0 }
        guard webViews.count > 1 else { return completion(nil) }
        var shots: [(frame: NSRect, image: NSImage)] = []
        var remaining = webViews.count
        for view in webViews {
            let frame = view.frame
            view.takeSnapshot(with: nil) { image, _ in
                if let image { shots.append((frame, image)) }
                remaining -= 1
                guard remaining == 0 else { return }
                guard shots.count == webViews.count else { return completion(nil) }
                let size = pageView.bounds.size
                completion(NSImage(size: size, flipped: pageView.isFlipped) { _ in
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
