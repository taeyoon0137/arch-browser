import AppKit
import Foundation

/// Where a navigation asks to open: in the current tab, in a new tab, or in a new window or popup.
public enum EngineNavigationDisposition: String, Codable, Sendable {
    case currentTab
    case newForegroundTab
    case newBackgroundTab
    /// A requested window. A recognized Shift-clicked link uses this disposition with `isLinkActivation` set.
    case newWindow
    case newPopup
}

/// A navigation that an engine asks its navigation delegate about before it loads, with where it opens and whether the user started it.
public struct EngineNavigationAction: Sendable {
    public var url: URL
    public var disposition: EngineNavigationDisposition
    public var isUserInitiated: Bool
    /// The engine recognized a link request: WebKit's link navigation type, Chromium's modified-link callback, or trusted anchor evidence from its renderer. CEF's user gesture alone is activation, not proof of a trusted DOM event. Unknown sources are false.
    public var isLinkActivation: Bool
    /// The user asked to open this link in a tab with Command-click or the middle button.
    public var opensLinkInNewTab: Bool
    /// A server redirect of a main frame navigation, asked about before the hop's request.
    public var isRedirect: Bool
    /// The app started this navigation with `EngineNavigationController.load(_:)`, as the address field, a bookmark, or Arch's own controls do, rather than the page's link, form, or script.
    public var isAppLoad: Bool
    /// A move back or forward in the tab's history, or a reload, which returns to an address the tab already had.
    public var isHistoryNavigation: Bool
    /// True only when the engine confirms a GET without a body.
    package var isPlainGET = false

    public init(url: URL, disposition: EngineNavigationDisposition, isUserInitiated: Bool, isLinkActivation: Bool = false, opensLinkInNewTab: Bool = false, isRedirect: Bool = false,
                isAppLoad: Bool = false, isHistoryNavigation: Bool = false) {
        self.url = url
        self.disposition = disposition
        self.isUserInitiated = isUserInitiated
        self.isLinkActivation = isLinkActivation
        self.opensLinkInNewTab = opensLinkInNewTab
        self.isRedirect = isRedirect
        self.isAppLoad = isAppLoad
        self.isHistoryNavigation = isHistoryNavigation
    }
}

/// The navigation delegate's answer to an `EngineNavigationAction`.
public enum EngineNavigationPolicy: Sendable {
    case allow
    case cancel
    /// Open the original link request in its requested tab disposition, or a foreground tab for a current-tab link.
    case openLinkInNewTab
}

/// A kind of access that a site can ask for, such as the camera or notifications, or that only the user sets for a site, as pop-ups.
public enum EnginePermissionType: String, Codable, Sendable {
    case camera
    case microphone
    case geolocation
    case notifications
    case clipboard
    case midi
    case screenCapture
    /// Windows that a page opens without the user's click or key, as `window.open` from a timer. No site asks for it: both engines block such windows unless the user allows them for the site.
    case popups
}

/// A site's request for one or more kinds of access, which the engine hands its UI delegate to decide.
public struct EnginePermissionRequest: Sendable {
    public var origin: URL
    public var types: [EnginePermissionType]
    public init(origin: URL, types: [EnginePermissionType]) {
        self.origin = origin
        self.types = types
    }
}

/// Identifiers of the items an engine hands its UI delegate in the page context menu: the spelling and editing items and Copy Image, which it runs itself, and macOS's text items, which `EngineTextMenuItems` builds alike for both engines.
public enum EngineContextMenuItem {
    /// A replacement for the misspelled word. Its title is the replacement, so it keeps its title.
    public static let spellingSuggestion = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.spellingSuggestion")
    public static let noSpellingSuggestions = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.noSpellingSuggestions")
    /// Clears the misspelled word's marks where it was clicked.
    public static let ignoreSpelling = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.ignoreSpelling")
    /// Adds the misspelled word to the system's spelling dictionary.
    public static let learnSpelling = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.learnSpelling")
    public static let cut = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.cut")
    public static let copy = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.copy")
    public static let paste = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.paste")
    public static let selectAll = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.selectAll")
    /// Copy Image, which puts the clicked image itself on the pasteboard.
    public static let copyImage = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.copyImage")
    /// Copy Subject (`EngineSubjectMenuItem`), which puts the clicked image's subject on the pasteboard and is on only once VisionKit has found one.
    public static let copySubject = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.copySubject")
    /// Copy Text in Image (`EngineSubjectMenuItem.textItem`), which puts the text Live Text reads in the clicked image on the pasteboard and shows only once VisionKit has found some.
    public static let copyTextInImage = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.copyTextInImage")
    /// Look Up “…”, which shows the selection's definition at the click. Its title quotes the selection, so it keeps its title, as do the other text items.
    public static let lookUp = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.lookUp")
    /// Translate “…”, which shows the system's translation of the selection at the click.
    public static let translate = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.translate")
    /// The Spelling and Grammar submenu of a field.
    public static let spellingAndGrammar = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.spellingAndGrammar")
    /// The Substitutions submenu of a field.
    public static let substitutions = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.substitutions")
    /// The Transformations submenu of a field with a selection.
    public static let transformations = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.transformations")
    /// The Speech submenu, in a field and for a selection outside one.
    public static let speech = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.speech")
    /// Share…, the system's share item for the link, image, media, and selection.
    public static let share = NSUserInterfaceItemIdentifier("ARCHEngine.contextMenu.share")
}

/// What the user right-clicked in a page, which the engine hands its UI delegate with the context menu.
public struct EngineContextMenuElement: Sendable {
    public var linkURL: URL?
    public var imageURL: URL?
    public var mediaURL: URL?
    /// Media type and state stay available for streams with no transferable source URL.
    public var media: EngineContextMenuMedia?
    public var selectedText: String?
    public var isEditable: Bool
    /// Whether the menu opened in the page's main frame, not in a frame inside the page, which can show another site. False when the engine could not tell.
    public var isInMainFrame: Bool
    /// Whether the field holds a password, whose text no item may read, speak, search, or share: a password field, one that has been one, as when a page shows its password as text, or one that masks its text with `-webkit-text-security`. WebKit's script finds such a field under the click; Chromium's page view has no text input context in one.
    public var isPasswordField: Bool
    public init(linkURL: URL? = nil, imageURL: URL? = nil, mediaURL: URL? = nil, selectedText: String? = nil, isEditable: Bool = false, isInMainFrame: Bool = false,
                isPasswordField: Bool = false, media: EngineContextMenuMedia? = nil) {
        self.linkURL = linkURL
        self.imageURL = imageURL
        self.mediaURL = mediaURL
        self.media = media
        self.selectedText = selectedText
        self.isEditable = isEditable
        self.isInMainFrame = isInMainFrame
        self.isPasswordField = isPasswordField
    }
}

/// Decides whether a navigation goes ahead. Both engines ask about every main frame navigation, again at each server redirect with the redirect's address, and about links the user opens with modifiers or the middle button; a frame inside the page asks about nothing else.
public protocol EngineWebContentsNavigationDelegate: AnyObject {
    func webContents(_ webContents: any EngineWebContents, decidePolicyFor action: EngineNavigationAction) -> EngineNavigationPolicy
}

/// A lightweight user interface (UI) delegate. It excludes callbacks for autofill, translation bubbles, and vendor integrations.
public protocol EngineWebContentsUIDelegate: AnyObject {
    func webContentsDidChangeTitle(_ webContents: any EngineWebContents)
    func webContentsDidChangeURL(_ webContents: any EngineWebContents)
    func webContentsDidChangeLoadingState(_ webContents: any EngineWebContents)
    /// The main frame committed a new document at `url`, which then loads. It can come before `webContentsDidChangeURL` reports `url`. Navigations within the document and loads that fail report nothing.
    func webContents(_ webContents: any EngineWebContents, didCommitDocumentAt url: URL?)
    /// The main frame finished loading a document, whose frames may still be loading. Navigations within the document report nothing.
    func webContentsDidFinishLoadingDocument(_ webContents: any EngineWebContents)
    func webContentsDidChangeFavicon(_ webContents: any EngineWebContents)
    /// `isAudible`, `isAudioMuted`, or `isCapturingMedia` changed.
    func webContentsDidChangeAudibleState(_ webContents: any EngineWebContents)
    /// `isUserInitiatedLink` marks an engine-reported user-initiated link request. Chromium requires a gesture on its modified-link path and excludes native popup creation; CEF reports activation, not DOM event trust.
    func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool)
    /// The same report with `isUserInitiated`: whether the page opened the new web contents during the user's click or key (a user gesture), as a sign-in button does, rather than on its own, as a timer does. A link the user opened and a page that Arch's own card opened count as the user's. The adapters report through this member; its default passes the report on to the one without the gesture.
    func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool, isUserInitiated: Bool)
    /// The engine cannot load a main frame navigation in this web contents and made `replacement`, in the same browser context and with the same page scripts, which loads it instead with a back-forward list of its own, as WebKit does for a navigation into or out of a web extension's pages. The delegate puts `replacement` in this web contents' place, hands it to its browser with `takeOwnership(of:)`, and closes this one, which keeps its page until then. Without a delegate, or with one that drops `replacement`, the navigation loads nothing.
    func webContents(_ webContents: any EngineWebContents, didCreateReplacement replacement: any EngineWebContents)
    func webContentsDidClose(_ webContents: any EngineWebContents)
    /// The page asks to be shown, with its tab, its window, and the app in front.
    func webContentsDidRequestActivation(_ webContents: any EngineWebContents)
    /// The user pressed Return in the system picture-in-picture window.
    func webContentsDidRequestPictureInPictureReturn(_ webContents: any EngineWebContents)
    /// The page entered fullscreen, as through the Fullscreen API, and asks the app to fill the window with it. Only an engine that leaves the window's transition to the app sends this, as Chromium does; WebKit moves the element into a full-screen window of its own and sends nothing.
    func webContentsDidRequestEnterFullscreen(_ webContents: any EngineWebContents)
    /// The page left the fullscreen that `webContentsDidRequestEnterFullscreen` reported. Only Chromium sends this.
    func webContentsDidRequestExitFullscreen(_ webContents: any EngineWebContents)
    /// The page's `alert`, `confirm`, and `prompt`, with the origin of the frame that shows it, as an address without a path, or nil when the engine names none or the origin is opaque, so that the app can tell a dialog of another site's frame from the page's own.
    func webContents(_ webContents: any EngineWebContents, runJavaScriptAlert message: String, frameOrigin: URL?, completion: @escaping () -> Void)
    func webContents(_ webContents: any EngineWebContents, runJavaScriptConfirm message: String, frameOrigin: URL?, completion: @escaping (Bool) -> Void)
    func webContents(_ webContents: any EngineWebContents, runJavaScriptPrompt message: String, defaultText: String?, frameOrigin: URL?, completion: @escaping (String?) -> Void)
    func webContents(_ webContents: any EngineWebContents, runBeforeUnloadPanel message: String, completion: @escaping (Bool) -> Void)
    /// The page's open dialogs no longer apply, as after a navigation.
    func webContentsDidCancelDialogs(_ webContents: any EngineWebContents)
    func webContents(_ webContents: any EngineWebContents, requestPermission request: EnginePermissionRequest, completion: @escaping (Bool) -> Void)
    /// The page asks the user to choose files, a folder, or a place to save a file, as a file input's click does. Call `completion` once with file addresses, or with nil to cancel; the engine keeps only what `request.answer(from:)` keeps, so a page asking for one item gets the first. Neither engine shows a panel of its own.
    func webContents(_ webContents: any EngineWebContents, runFileChooser request: EngineFileChooserRequest, completion: @escaping ([URL]?) -> Void)
    /// Asks whether a download that `url` starts may proceed. `hasPage` is false when the web contents never showed a page, as when a tab opens straight onto a file.
    func webContents(_ webContents: any EngineWebContents, shouldDownload url: URL, hasPage: Bool) -> Bool
    /// Builds the page's context menu. On entry `menu` holds only the spelling and editing items and Copy Image, which the engine runs itself, and macOS's text items that `EngineTextMenuItems` builds alike for both engines, marked with `EngineContextMenuItem` identifiers, and they carry their enabled state. The delegate may retitle, reorder, or remove them, except that a spelling suggestion and a text item keep their titles, and sets `isEnabled` on every item it adds. The engine shows the menu after this returns, unless it is empty, as a context menu for the page, so that AppKit adds its own items, such as AutoFill and Services, which never appear in `menu`.
    func webContents(_ webContents: any EngineWebContents, willShowContextMenuFor element: EngineContextMenuElement, menu: NSMenu)
    /// Offers a link that belongs to another app. The engines call this instead of loading a scheme they do not handle. `isUserInitiated` is true when the user clicked the link.
    func webContents(_ webContents: any EngineWebContents, openExternally url: URL, isUserInitiated: Bool)
    func webContents(_ webContents: any EngineWebContents, didReceiveAuthenticationChallenge challenge: URLAuthenticationChallenge, completion: @escaping (URLCredential?) -> Void)
    /// Shows a step of the page's passkey request, which replaces the request's step shown before, and returns true; false leaves this step and the rest of the request to the engine's own dialog. Call `answer` at most once; an answer after the next step or after `webContentsDidEndPasskeyRequest(_:)` does nothing. The Chromium engine reports each step; the WebKit engine reports one `unavailable` step per request, and false lets WebKit make the request.
    func webContents(_ webContents: any EngineWebContents, showPasskeyStep step: EnginePasskeyStep, answer: @escaping (EnginePasskeyAnswer) -> Void) -> Bool
    /// The page's passkey request has no step to show anymore: it finished, was canceled, or went to the engine's own dialog.
    func webContentsDidEndPasskeyRequest(_ webContents: any EngineWebContents)
    /// Shows a step of the page's federated sign-in request (FedCM), which replaces the request's step shown before, and returns true; false ends the request with an error for the page. Call `answer` at most once, except with `signIn(provider:)`, after which the step stays; an answer after the next step or after `webContentsDidEndSignInRequest(_:)` does nothing. The identity provider's pages open as popups through `webContents(_:didCreateNewWebContents:targetURL:disposition:isUserInitiatedLink:)`. Only the Chromium engine calls this.
    func webContents(_ webContents: any EngineWebContents, showSignInStep step: EngineSignInStep, answer: @escaping (EngineSignInAnswer) -> Void) -> Bool
    /// The page's federated sign-in request has no step to show anymore: it finished or was canceled.
    func webContentsDidEndSignInRequest(_ webContents: any EngineWebContents)
    func webContentsProcessDidTerminate(_ webContents: any EngineWebContents)
}

// Default implementations let feature code override only the callbacks it handles. Dialogs, file choosers, and permissions default to the safe answer, and a link for another app stays unopened.
public extension EngineWebContentsUIDelegate {
    func webContentsDidChangeTitle(_ webContents: any EngineWebContents) {}
    func webContentsDidChangeURL(_ webContents: any EngineWebContents) {}
    func webContentsDidChangeLoadingState(_ webContents: any EngineWebContents) {}
    func webContents(_ webContents: any EngineWebContents, didCommitDocumentAt url: URL?) {}
    func webContentsDidFinishLoadingDocument(_ webContents: any EngineWebContents) {}
    func webContentsDidChangeFavicon(_ webContents: any EngineWebContents) {}
    func webContentsDidChangeAudibleState(_ webContents: any EngineWebContents) {}
    func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool) {}
    func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool, isUserInitiated: Bool) {
        self.webContents(webContents, didCreateNewWebContents: newWebContents, targetURL: targetURL, disposition: disposition, isUserInitiatedLink: isUserInitiatedLink)
    }
    func webContents(_ webContents: any EngineWebContents, didCreateReplacement replacement: any EngineWebContents) {}
    func webContentsDidClose(_ webContents: any EngineWebContents) {}
    func webContentsDidRequestActivation(_ webContents: any EngineWebContents) {}
    func webContentsDidRequestPictureInPictureReturn(_ webContents: any EngineWebContents) {
        webContentsDidRequestActivation(webContents)
    }
    func webContentsDidRequestEnterFullscreen(_ webContents: any EngineWebContents) {}
    func webContentsDidRequestExitFullscreen(_ webContents: any EngineWebContents) {}
    func webContents(_ webContents: any EngineWebContents, runJavaScriptAlert message: String, frameOrigin: URL?, completion: @escaping () -> Void) { completion() }
    func webContents(_ webContents: any EngineWebContents, runJavaScriptConfirm message: String, frameOrigin: URL?, completion: @escaping (Bool) -> Void) { completion(false) }
    func webContents(_ webContents: any EngineWebContents, runJavaScriptPrompt message: String, defaultText: String?, frameOrigin: URL?, completion: @escaping (String?) -> Void) { completion(nil) }
    func webContents(_ webContents: any EngineWebContents, runBeforeUnloadPanel message: String, completion: @escaping (Bool) -> Void) { completion(true) }
    func webContentsDidCancelDialogs(_ webContents: any EngineWebContents) {}
    func webContents(_ webContents: any EngineWebContents, requestPermission request: EnginePermissionRequest, completion: @escaping (Bool) -> Void) { completion(false) }
    func webContents(_ webContents: any EngineWebContents, runFileChooser request: EngineFileChooserRequest, completion: @escaping ([URL]?) -> Void) { completion(nil) }
    func webContents(_ webContents: any EngineWebContents, shouldDownload url: URL, hasPage: Bool) -> Bool { true }
    func webContents(_ webContents: any EngineWebContents, willShowContextMenuFor element: EngineContextMenuElement, menu: NSMenu) {}
    func webContents(_ webContents: any EngineWebContents, openExternally url: URL, isUserInitiated: Bool) {}
    func webContents(_ webContents: any EngineWebContents, didReceiveAuthenticationChallenge challenge: URLAuthenticationChallenge, completion: @escaping (URLCredential?) -> Void) { completion(nil) }
    func webContents(_ webContents: any EngineWebContents, showPasskeyStep step: EnginePasskeyStep, answer: @escaping (EnginePasskeyAnswer) -> Void) -> Bool { false }
    func webContentsDidEndPasskeyRequest(_ webContents: any EngineWebContents) {}
    func webContents(_ webContents: any EngineWebContents, showSignInStep step: EngineSignInStep, answer: @escaping (EngineSignInAnswer) -> Void) -> Bool { false }
    func webContentsDidEndSignInRequest(_ webContents: any EngineWebContents) {}
    func webContentsProcessDidTerminate(_ webContents: any EngineWebContents) {}
}

/// Schemes both engines load. A link with any other scheme, such as `mailto:`, belongs to another app.
public enum EngineURLSchemes {
    public static let web: Set<String> = ["http", "https", "file", "about", "data", "blob", "javascript"]
}

public extension URL {
    /// Preserve existing percent escapes when an engine also leaves characters such as "|" unescaped.
    init?(engineString string: String) {
        if let url = URL(string: string, encodingInvalidCharacters: false) {
            self = url
            return
        }
        var string = string
        // A page's own markup can name an international host, which only `URL(string:)` writes in ASCII. It gets the origin alone, since it would escape the percent signs of the rest again.
        if let origin = string.range(of: #"^([a-z][a-z0-9+.-]*:)?//[^/?#]*"#, options: [.regularExpression, .caseInsensitive]),
           !string[origin].allSatisfy(\.isASCII), let url = URL(string: String(string[origin])) {
            string.replaceSubrange(origin, with: url.absoluteString)
        }
        guard let url = URL(dataRepresentation: Data(string.utf8), relativeTo: nil, isAbsolute: true) ?? URL(string: string) else { return nil }
        self = url
    }
}

package extension URL {
    var appLoadAddress: URL {
        guard var parts = URLComponents(url: self, resolvingAgainstBaseURL: true),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return absoluteURL }
        parts.scheme = scheme
        parts.host = parts.host?.lowercased()
        if parts.percentEncodedPath.isEmpty { parts.path = "/" }
        return parts.url ?? absoluteURL
    }
}
