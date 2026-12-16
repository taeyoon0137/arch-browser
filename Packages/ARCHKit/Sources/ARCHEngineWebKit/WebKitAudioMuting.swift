// Page output muting keeps the site's own media settings and capture state unchanged.
import ARCHPrivateAPI
import Foundation
import WebKit

enum WebKitAudioMutingAPI {
    static let stateAPI = "webkit.mediaMutedState"
    static let setterAPI = "webkit.setPageMuted"
    static let featureID = "webkit.audioMuting"
    private static let getter = NSSelectorFromString("_mediaMutedState")
    private static let setter = NSSelectorFromString("_setPageMuted:")
    /// `_WKMediaMutedState` is an NSUInteger bitmask; audio is bit zero.
    private static let audioBit: UInt = 1

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: stateAPI, name: "WKWebView._mediaMutedState", framework: "WebKit") {
            WKWebView.instancesRespond(to: getter)
        })
        flags.register(PrivateAPI(id: setterAPI, name: "WKWebView._setPageMuted:", framework: "WebKit") {
            WKWebView.instancesRespond(to: setter)
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Tab audio muting on WebKit", apiIDs: [stateAPI, setterAPI], area: .media))
    }

    static func isAllowed(in webView: WKWebView) -> Bool {
        MainActor.assumeIsolated { PrivateAPIFlags.shared.allows(featureID) }
            && webView.responds(to: getter) && webView.responds(to: setter)
    }

    static func isMuted(in webView: WKWebView) -> Bool? {
        guard isAllowed(in: webView) else { return nil }
        return state(in: webView) & audioBit != 0
    }

    static func setMuted(_ muted: Bool, in webView: WKWebView) -> Bool {
        guard isAllowed(in: webView) else { return false }
        let current = state(in: webView)
        let updated = muted ? current | audioBit : current & ~audioBit
        if current != updated {
            typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
            let set = unsafeBitCast(webView.method(for: setter), to: Setter.self)
            set(webView, setter, updated)
        }
        return (state(in: webView) & audioBit != 0) == muted
    }

    /// Called only after both flags and selectors have been checked.
    private static func state(in webView: WKWebView) -> UInt {
        typealias Getter = @convention(c) (AnyObject, Selector) -> UInt
        let get = unsafeBitCast(webView.method(for: getter), to: Getter.self)
        return get(webView, getter)
    }
}

/// WebKit's own audio state of a page, which counts every sound the page plays: Web Audio and media elements outside the document too, which the media script does not see. It stays true while the page is muted, so a muted page keeps its mute control.
enum WebKitAudibleStateAPI {
    static let apiID = "webkit.isPlayingAudio"
    static let featureID = "webkit.audibleState"
    /// Key-value observable; checked on macOS 27.2 with Web Audio, a detached `Audio`, a silent running `AudioContext` (false), and a muted page (still true).
    static let key = "_isPlayingAudio"
    private static let getter = NSSelectorFromString(key)

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: apiID, name: "WKWebView._isPlayingAudio", framework: "WebKit") {
            WKWebView.instancesRespond(to: getter)
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Tab sound state on WebKit", apiIDs: [apiID], area: .media))
    }

    static func isAllowed(in webView: WKWebView) -> Bool {
        MainActor.assumeIsolated { PrivateAPIFlags.shared.allows(featureID) } && webView.responds(to: getter)
    }

    /// Nil where the feature is off or the selector is missing.
    static func isPlayingAudio(in webView: WKWebView) -> Bool? {
        guard isAllowed(in: webView) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Bool
        return unsafeBitCast(webView.method(for: getter), to: Getter.self)(webView, getter)
    }
}

/// Observes `_isPlayingAudio` by key, since the private property has no key path.
final class WebKitAudibleStateObserver: NSObject {
    private weak var webView: WKWebView?
    private let changed: () -> Void

    init(webView: WKWebView, changed: @escaping () -> Void) {
        self.webView = webView
        self.changed = changed
        super.init()
        webView.addObserver(self, forKeyPath: WebKitAudibleStateAPI.key, options: [], context: nil)
    }

    func invalidate() {
        webView?.removeObserver(self, forKeyPath: WebKitAudibleStateAPI.key)
        webView = nil
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        if Thread.isMainThread { changed() } else { DispatchQueue.main.async { [changed] in changed() } }
    }
}
