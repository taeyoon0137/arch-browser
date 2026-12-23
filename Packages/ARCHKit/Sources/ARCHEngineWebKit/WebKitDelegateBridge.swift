// Bridges WKNavigationDelegate, WKUIDelegate, and KVO into ARCHEngine delegate calls.
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import Foundation
import WebKit

extension WebKitWebContents {
    /// Called right after creation to wire delegates and KVO.
    func installBridge() {
        bridge = WebKitDelegateBridge(owner: self)
        webView.navigationDelegate = bridge
        webView.uiDelegate = bridge
        WebKitLinkOpeningScript.install(in: webView.configuration.userContentController)
        WebKitFaviconScript.install(in: webView.configuration.userContentController)
    }
}

/// The navigation and UI delegate of a `WebKitWebContents`'s web view. It turns WebKit's callbacks into calls to the engine delegates.
final class WebKitDelegateBridge: NSObject, WKNavigationDelegate, WKUIDelegate {
    unowned let owner: WebKitWebContents
    private var observations: [NSKeyValueObservation] = []
    private var audibleStateObserver: WebKitAudibleStateObserver?
    /// The main frame's last committed address names a file chooser's page (`runOpenPanelWith`).
    /// WebKit gives `url` that address at commit. Before commit, `url` may already give the pending navigation's address.
    /// At the start of back or forward navigation, including `history.back()`, the back-forward list's current item is the target.
    private var committedURL: URL?
    /// Whether a main frame navigation has started and not yet committed or failed. WebKit has no public flag for a server redirect, so a main frame navigation the delegate hears of meanwhile counts as one: a redirect hop, or a navigation that replaces the one still loading.
    private var isProvisional = false
    /// The navigation that made `isProvisional` true, so that the failure of one it replaced, which can come after, leaves it.
    private var provisionalNavigation: WKNavigation?
    var openerLink: WebKitOpenerLink?

    init(owner: WebKitWebContents) {
        self.owner = owner
        super.init()
        let webView = owner.webView
        observations = [
            webView.observe(\.title) { [weak owner] _, _ in
                owner?.extensionTabDidChange(.title)
                owner.map { $0.uiDelegate?.webContentsDidChangeTitle($0) }
            },
            webView.observe(\.url) { [weak owner] _, _ in
                if let owner, owner.webView.url == nil {
                    owner.uiDelegate?.webContentsDidChangeTitle(owner)
                }
                owner?.extensionTabDidChange(.url)
                owner.map { $0.uiDelegate?.webContentsDidChangeURL($0) }
            },
            webView.observe(\.isLoading) { [weak owner] _, _ in
                owner?.extensionTabDidChange(.loading)
                owner?.loadingStateDidChange()
            },
            // Progress also ends after a first page fails to load. That page was not visited, so its address stays out of history.
            webView.observe(\.estimatedProgress) { [weak owner] _, _ in
                if let owner, owner.unreachedURL == nil { owner.uiDelegate?.webContentsDidChangeLoadingState(owner) }
            },
            // The camera and the microphone change `isCapturingMedia`, which a call's tab shows with its speaker.
            webView.observe(\.cameraCaptureState) { [weak owner] _, _ in owner.map { $0.uiDelegate?.webContentsDidChangeAudibleState($0) } },
            webView.observe(\.microphoneCaptureState) { [weak owner] _, _ in owner.map { $0.uiDelegate?.webContentsDidChangeAudibleState($0) } },
        ]
        // Observed where the flag allows it when the page is made; `isAudible` reads through the flag again, so switching it off falls back to the media script at the next change.
        if WKWebView.instancesRespond(to: NSSelectorFromString(WebKitAudibleStateAPI.key)),
           MainActor.assumeIsolated({ PrivateAPIFlags.shared.allows(WebKitAudibleStateAPI.featureID) }) {
            audibleStateObserver = WebKitAudibleStateObserver(webView: webView) { [weak owner] in
                owner.map { $0.uiDelegate?.webContentsDidChangeAudibleState($0) }
            }
        }
    }

    deinit { audibleStateObserver?.invalidate() }

    /// The scheme of web extensions' pages, which WebKit loads besides the web schemes: an options page or another extension page in a tab, and a frame an extension adds to a page. `WebKitExtensions` gives each extension its base URL in it.
    static let extensionScheme = "webkit-extension"

    /// Whether the address belongs to another app: its scheme is neither one both engines load nor WebKit's extension scheme.
    private static func opensExternally(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return !EngineURLSchemes.web.contains(scheme) && scheme != extensionScheme
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let url = navigationAction.request.url, Self.opensExternally(url) {
            decisionHandler(.cancel)
            owner.uiDelegate?.webContents(owner, openExternally: url, isUserInitiated: WebKitPopupGestureAPI.initiatedExternalLink(navigationAction))
            return
        }
        // Downloads a link marked for download instead of navigating, if the page policy allows it.
        let allowed: WKNavigationActionPolicy = navigationAction.shouldPerformDownload ? (mayDownload(navigationAction.request.url, in: webView) ? .download : .cancel) : .allow
        var policy = allowed
        // The delegate hears of main frame navigations, each server redirect of one included, of navigations to a new web view, and of modified links, as on Chromium; ordinary navigation inside a subframe proceeds without asking.
        let linkTab = Self.linkTabDisposition(of: navigationAction)
        let disposition = linkTab ?? Self.disposition(of: navigationAction)
        let isUserInitiatedLink = Self.isUserInitiatedLink(navigationType: navigationAction.navigationType, buttonNumber: navigationAction.buttonNumber, shouldPerformDownload: navigationAction.shouldPerformDownload, requiresOpener: requiresNativeOpener(navigationAction))
        let isAppLoad = navigationAction.targetFrame?.isMainFrame == true && navigationAction.request.url.map { owner.appLoadURL?.appLoadAddress == $0.appLoadAddress } == true
        if isAppLoad { owner.appLoadURL = nil }
        if let url = navigationAction.request.url, let delegate = owner.navigationDelegate,
           navigationAction.targetFrame?.isMainFrame != false || disposition == .newWindow || linkTab != nil {
            let isRedirect = !isAppLoad && isProvisional && disposition == .currentTab && navigationAction.targetFrame?.isMainFrame == true
            var action = EngineNavigationAction(url: url, disposition: disposition, isUserInitiated: isUserInitiatedLink,
                                                isLinkActivation: navigationAction.navigationType == .linkActivated && !navigationAction.shouldPerformDownload && !requiresNativeOpener(navigationAction), opensLinkInNewTab: linkTab != nil && navigationAction.targetFrame != nil, isRedirect: isRedirect,
                                                isAppLoad: isAppLoad,
                                                isHistoryNavigation: navigationAction.navigationType == .backForward || navigationAction.navigationType == .reload)
            let request = navigationAction.request
            action.isPlainGET = request.httpMethod == "GET" && request.httpBody == nil && request.httpBodyStream == nil
            let decision = delegate.webContents(owner, decidePolicyFor: action)
            if decision == .openLinkInNewTab, let ui = owner.uiDelegate {
                decisionHandler(.cancel)
                // Use WebKit's own request, including its effective referrer. A new browsing context with a nil target frame is created by WebKit's popup delegate instead.
                let child = WebKitWebContents(context: owner.context, configuration: EngineWebContentsConfiguration(pageScripts: owner.userContent.pageScripts, userStyleSheets: owner.userContent.userStyleSheets))
                ui.webContents(owner, didCreateNewWebContents: child, targetURL: url, disposition: linkTab ?? .newForegroundTab, isUserInitiatedLink: isUserInitiatedLink, isUserInitiated: true)
                child.webView.load(navigationAction.request)
                return
            }
            if decision != .allow { policy = .cancel }
        }
        guard policy == .allow, navigationAction.targetFrame?.isMainFrame == true, let url = navigationAction.request.url else { return decisionHandler(policy) }
        // WebKit loads extension pages only in a web view made for that extension. A main frame navigation across that boundary needs a replacement.
        // This applies when an extension page opens a web page by link, script, or address field, and when the app opens an extension page by address field or `tabs.update`.
        // A frame may also start a permitted replacement (`mayStartReplacement`). Other navigations into extension pages load nothing, as on Chromium.
        // Those include a web page's link, script, redirect, or new window. Any other navigation allowed here ends a wait for an extension.
        if owner.needsReplacement(toLoad: url) {
            decisionHandler(.cancel)
            if isAppLoad || owner.mayStartReplacement(toLoad: url, from: Self.sourceOrigin(of: navigationAction)) { owner.scheduleReplacement(loading: url) }
            return
        }
        owner.stopWaitingForExtension()
        decisionHandler(policy)
    }

    /// WebKit reports a mouse button only for a trusted mouse event. A script can activate a link without one.
    static func isUserInitiatedLink(navigationType: WKNavigationType, buttonNumber: Int, shouldPerformDownload: Bool = false, requiresOpener: Bool = false) -> Bool {
        !requiresOpener && !shouldPerformDownload && navigationType == .linkActivated && (buttonNumber == 1 || buttonNumber == 4)
    }

    private func requiresNativeOpener(_ action: WKNavigationAction) -> Bool {
        guard action.targetFrame == nil, action.modifierFlags.intersection([.shift, .command, .control, .option]).isEmpty else { return false }
        return openerLink?.matches(url: action.request.url, frameURL: action.sourceFrame.request.url,
                                   time: ProcessInfo.processInfo.systemUptime) == true
    }

    private static func linkTabDisposition(of action: WKNavigationAction) -> EngineNavigationDisposition? {
        // WKNavigationAction reports the button mask on macOS: primary is 1, middle is 4.
        let middleButtonMask = 1 << CGMouseButton.center.rawValue
        guard action.navigationType == .linkActivated, !action.shouldPerformDownload,
              action.modifierFlags.contains(.command) || action.buttonNumber == middleButtonMask else { return nil }
        return action.modifierFlags.contains(.shift) ? .newForegroundTab : .newBackgroundTab
    }

    /// Whether a script asks for a popup window, as Chromium decides for `window.open` (`create_window.cc`): naming any feature but `noopener`, `noreferrer`, `opener`, or `attributionsrc` turns off the bars it does not name, scroll bars among them, and a window without all of its toolbar, menu bar, scroll bars, and status bar, or that may not resize, is a popup. WebKit reports only the features a page names, as a size, a position, a bar, or resizing, and none of `popup`, `scrollbars`, or an unknown one, so a page that names only those opens as a tab here. Since WebKit cannot tell whether scroll bars were turned on, every reported feature makes a popup, the toolbar, menu bar, and status bar turned on included, as Chromium decides without `scrollbars`; a page that also turns scroll bars on gets a tab in Chromium and a popup here. A link's new window, or a script's window without features, opens as a tab.
    static func requestsPopup(navigationType: WKNavigationType, x: NSNumber? = nil, y: NSNumber? = nil, width: NSNumber?, height: NSNumber?, toolbars: NSNumber?, menuBar: NSNumber?,
                              statusBar: NSNumber?, resizing: NSNumber?) -> Bool {
        guard navigationType == .other else { return false }
        return [x, y, width, height, toolbars, menuBar, statusBar, resizing].contains { $0 != nil }
    }

    /// A script's new window opened from a click with Command, or with the middle button, opens as a tab, behind or with Shift in front, as Chromium takes the click's modifiers for `window.open` (`NavigationPolicyForCreateWindow`).
    static func scriptTabDisposition(navigationType: WKNavigationType, modifiers: NSEvent.ModifierFlags, buttonNumber: Int) -> EngineNavigationDisposition? {
        let middleButtonMask = 1 << CGMouseButton.center.rawValue
        guard navigationType == .other, modifiers.contains(.command) || buttonNumber == middleButtonMask else { return nil }
        return modifiers.contains(.shift) ? .newForegroundTab : .newBackgroundTab
    }

    /// A link clicked with Shift and without Command asks for a new window, as Chromium reads the click, so both engines report it alike. A link marked for download is not one. Other navigations open in place or, without a target frame, in a new tab.
    private static func disposition(of navigationAction: WKNavigationAction) -> EngineNavigationDisposition {
        let modifiers = navigationAction.modifierFlags
        if navigationAction.navigationType == .linkActivated, !navigationAction.shouldPerformDownload, modifiers.contains(.shift), !modifiers.contains(.command) {
            return .newWindow
        }
        return navigationAction.targetFrame == nil ? .newForegroundTab : .currentTab
    }

    /// The origin of the frame that started a navigation, as an address with an empty path, or nil when the origin is opaque or unknown, which leaves its protocol empty.
    private static func sourceOrigin(of navigationAction: WKNavigationAction) -> URL? {
        address(of: navigationAction.sourceFrame.securityOrigin)
    }

    /// A security origin as an address with an empty path, or nil when the origin is opaque or unknown, which leaves its protocol empty.
    private static func address(of origin: WKSecurityOrigin) -> URL? {
        guard !origin.protocol.isEmpty else { return nil }
        let port = origin.port == 0 ? "" : ":\(origin.port)"
        return URL(string: "\(origin.protocol)://\(addressHost(origin.host))\(port)/")
    }

    /// A host as an address writes it: an IPv6 address in brackets, without which no address forms. A host that has them keeps them.
    static func addressHost(_ host: String) -> String {
        host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    }

    /// Downloads responses WebKit cannot render or that are served as attachments.
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let disposition = (navigationResponse.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        guard navigationResponse.canShowMIMEType, !disposition.lowercased().hasPrefix("attachment") else {
            return decisionHandler(mayDownload(navigationResponse.response.url, in: webView) ? .download : .cancel)
        }
        if navigationResponse.isForMainFrame { owner.applyPopupSetting(for: navigationResponse.response.url) }
        decisionHandler(.allow)
    }

    /// A web view that has not committed a navigation has never shown a page.
    private func mayDownload(_ url: URL?, in webView: WKWebView) -> Bool {
        guard let url, let delegate = owner.uiDelegate else { return true }
        return delegate.webContents(owner, shouldDownload: url, hasPage: webView.backForwardList.currentItem != nil)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        owner.context.webKitDownloads.add(download, from: owner)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        owner.context.webKitDownloads.add(download, from: owner)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isProvisional = true
        provisionalNavigation = navigation
        owner.unreachedURL = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        guard navigation == nil || navigation === provisionalNavigation else { return }
        isProvisional = false
        provisionalNavigation = nil
        // A load that a policy decision interrupted (102), as one that became a download, went elsewhere.
        let error = error as NSError
        guard !owner.isPopup, owner.url == nil, error.domain != "WebKitErrorDomain" || error.code != 102, let url = error.userInfo[NSURLErrorFailingURLErrorKey] as? URL else { return }
        owner.unreachedURL = url
        owner.uiDelegate?.webContentsDidChangeURL(owner)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        isProvisional = false
        provisionalNavigation = nil
        owner.findDocumentDidCommit(navigation)
        committedURL = webView.url
        if let request = owner.passkeyRequest { owner.passkeyAborted(id: request.id) }
        owner.reportedSubframes.removeAll()
        owner.applyPopupSetting()
        owner.uiDelegate?.webContents(owner, didCommitDocumentAt: webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        owner.findDocumentDidFinish(navigation)
        owner.uiDelegate?.webContentsDidFinishLoadingDocument(owner)
        owner.refreshFavicon()
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // The same methods the Chromium engine asks about with a user name and password.
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest, NSURLAuthenticationMethodNTLM]
                .contains(challenge.protectionSpace.authenticationMethod),
              let delegate = owner.uiDelegate else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        delegate.webContents(owner, didReceiveAuthenticationChallenge: challenge) { credential in
            completionHandler(credential == nil ? .cancelAuthenticationChallenge : .useCredential, credential)
        }
    }

    /// The tab stays blank until a reload restarts the process. The application counts the crash.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if let request = owner.passkeyRequest { owner.passkeyAborted(id: request.id) }
        owner.reportedSubframes.removeAll()
        owner.findDocumentDidCommit(nil)
        owner.clearAudibleDocuments()
        owner.uiDelegate?.webContentsProcessDidTerminate(owner)
        owner.context.application?.rendererDidCrash()
    }

    // MARK: WKUIDelegate

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let delegate = owner.uiDelegate else { return nil }
        let disposition = Self.linkTabDisposition(of: navigationAction)
            ?? Self.scriptTabDisposition(navigationType: navigationAction.navigationType, modifiers: navigationAction.modifierFlags, buttonNumber: navigationAction.buttonNumber)
            ?? (Self.requestsPopup(navigationType: navigationAction.navigationType, x: windowFeatures.x, y: windowFeatures.y, width: windowFeatures.width, height: windowFeatures.height,
                                   toolbars: windowFeatures.toolbarsVisibility, menuBar: windowFeatures.menuBarVisibility,
                                   statusBar: windowFeatures.statusBarVisibility, resizing: windowFeatures.allowsResizing) ? .newPopup : .newForegroundTab)
        let isUserInitiatedLink = Self.isUserInitiatedLink(navigationType: navigationAction.navigationType, buttonNumber: navigationAction.buttonNumber, shouldPerformDownload: navigationAction.shouldPerformDownload, requiresOpener: requiresNativeOpener(navigationAction))
        let isUserInitiated = WebKitPopupGestureAPI.isUserInitiated(navigationAction, from: webView, siteAllows: owner.context.allowsAllPopups(at: webView.url))
        // A new window for a link that belongs to another app opens no tab, as on the Chromium engine.
        if let url = navigationAction.request.url, Self.opensExternally(url) {
            delegate.webContents(owner, openExternally: url, isUserInitiated: WebKitPopupGestureAPI.initiatedExternalLink(navigationAction))
            return nil
        }
        // WebKit loads no web page in a web view made for an extension, so a web page that an extension's page opens loads in a web contents of its own, without an opener. A window that a web page opens for an extension's page gets its opener's configuration, and its navigation policy loads the page in a replacement only when the opener may start that navigation (`mayStartReplacement`), as for a page the extension makes web-accessible to the opener's site; otherwise the window stays blank.
        if let url = navigationAction.request.url, owner.extensionBaseURL != nil, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            let child = WebKitWebContents(context: owner.context,
                                          configuration: EngineWebContentsConfiguration(initialURL: url, pageScripts: owner.userContent.pageScripts, userStyleSheets: owner.userContent.userStyleSheets))
            delegate.webContents(owner, didCreateNewWebContents: child, targetURL: url, disposition: disposition,
                                 isUserInitiatedLink: isUserInitiatedLink, isUserInitiated: isUserInitiated)
            return nil
        }
        guard let child = WebKitWebContents.makePopup(parentConfiguration: configuration, extensionBaseURL: owner.extensionBaseURL, context: owner.context) else { return nil }
        delegate.webContents(owner, didCreateNewWebContents: child, targetURL: navigationAction.request.url, disposition: disposition,
                             isUserInitiatedLink: isUserInitiatedLink, isUserInitiated: isUserInitiated)
        return child.webView
    }


    func webViewDidClose(_ webView: WKWebView) {
        owner.uiDelegate?.webContentsDidClose(owner)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        guard let delegate = owner.uiDelegate, !owner.suppressesDialogs else { return completionHandler() }
        let answer = owner.trackDialog(safeAnswer: ()) { completionHandler() }
        delegate.webContents(owner, runJavaScriptAlert: message, frameOrigin: Self.origin(of: frame)) { answer(()) }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        guard let delegate = owner.uiDelegate, !owner.suppressesDialogs else { return completionHandler(false) }
        delegate.webContents(owner, runJavaScriptConfirm: message, frameOrigin: Self.origin(of: frame), completion: owner.trackDialog(safeAnswer: false, completion: completionHandler))
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        guard let delegate = owner.uiDelegate, !owner.suppressesDialogs else { return completionHandler(nil) }
        delegate.webContents(owner, runJavaScriptPrompt: prompt, defaultText: defaultText, frameOrigin: Self.origin(of: frame), completion: owner.trackDialog(safeAnswer: nil, completion: completionHandler))
    }

    /// The frame's security origin as an address without a path, or nil for an opaque origin, which has no host.
    static func origin(of frame: WKFrameInfo) -> URL? {
        let origin = frame.securityOrigin
        guard !origin.protocol.isEmpty, !origin.host.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = origin.protocol
        components.host = addressHost(origin.host)
        if origin.port != 0 { components.port = origin.port }
        return components.url
    }

    /// WebKit on macOS shows no panel of its own, so the UI delegate shows the app's; without one the page gets no file. The page receives the answer once, after the request's rules (`answer(from:)`). The request names the frame that asks and the page: the web view's address and its current back-forward item can be those of a navigation the page started and has not committed, so the page's origin is the main frame's own, or for a frame inside the page that of the address the main frame last committed.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        guard let delegate = owner.uiDelegate else { return completionHandler(nil) }
        let origin = Self.address(of: frame.securityOrigin)
        let request = WebKitFileChooserAPI.request(for: parameters, origin: origin, pageOrigin: frame.isMainFrame ? origin : committedURL)
        let answer = WebKitFileChooserAnswer(completionHandler)
        delegate.webContents(owner, runFileChooser: request) { answer.send(request.answer(from: $0)) }
    }

    /// The UI delegate decides for the site; granting access also requires the system's camera or microphone permission for this app, which is requested before the page gets access. Without a UI delegate the request gets the safe answer, a denial, rather than a prompt of WebKit's own. WebKit handles geolocation through the app's location authorization.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        guard let delegate = owner.uiDelegate else { return decisionHandler(.deny) }
        let types: [EnginePermissionType] = type == .camera ? [.camera] : type == .microphone ? [.microphone] : [.camera, .microphone]
        let mediaTypes = EngineCaptureAccess.mediaTypes(for: types)
        // Skip the site's permission request if the system already denies this app access to the device.
        guard !EngineCaptureAccess.isRefusedBySystem(mediaTypes) else { return decisionHandler(.deny) }
        // Port 0 stands for the scheme's default port; any other port belongs to the origin, as in Chromium's requests.
        let port = origin.port == 0 ? "" : ":\(origin.port)"
        let request = EnginePermissionRequest(origin: URL(string: "\(origin.protocol)://\(Self.addressHost(origin.host))\(port)") ?? URL(string: "about:blank")!, types: types)
        delegate.webContents(owner, requestPermission: request) { granted in
            guard granted else { return decisionHandler(.deny) }
            EngineCaptureAccess.requestAccess(for: mediaTypes) { decisionHandler($0 ? .grant : .deny) }
        }
    }
}
