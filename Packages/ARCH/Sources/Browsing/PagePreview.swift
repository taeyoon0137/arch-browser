// Peek reuses the preview panel for links and favorites. Its page belongs to no tab until promoted.
// Open as Tab and Open in New Window transfer the live page, including its navigation and form state.
import AppKit
import Agent
import AI
import ARCHEngine
import Controls
import QuartzCore
import SwiftUI

/// Automatic Peek applies to confirmed links from a pinned tab or favorite to another site, whether the link opens in the tab or in a new one. Sites are hosts as `SiteEquivalents` compares them, so `a.example.com` and `b.example.com` are two sites and peek, while `www.example.com` and `example.com`, or the hosts of one listed group such as `api.slack.com` and `app.slack.com`, are one site and never peek. Explicit Peek does not depend on the setting.
public enum PeekPolicy {
    public static let automaticPeekKey = "ARCHAutomaticPeek"
    public static let automaticPeekByDefault = true
    public static var automaticallyPeeks: Bool {
        UserDefaults.standard.object(forKey: automaticPeekKey) as? Bool ?? automaticPeekByDefault
    }

    static func shouldPeek(from source: URL?, to destination: URL?, isPinnedOrFavorite: Bool,
                           disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool, enabled: Bool) -> Bool {
        guard enabled, isPinnedOrFavorite, isUserInitiatedLink,
              disposition == .currentTab || disposition == .newForegroundTab || disposition == .newBackgroundTab,
              let source, let destination, let sourceSite = webSite(of: source), let destinationSite = webSite(of: destination) else { return false }
        return sourceSite != destinationSite
    }

    /// The site of an http or https address, or nil for another scheme or no host.
    private static func webSite(of url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return SiteEquivalents.canonicalSite(of: url)
    }
}

/// A page in the preview panel. It reports the page's title, address, and loading state to the panel and passes the page's requests to open a tab, to use a permission, or to close on to its window. A link's or favorite's preview asks the user nothing: dialogs and sign-in requests get the engine protocol's safe answers, and downloads are refused. A popup that a tab's page opened (`hostTab`) asks as its tab's page would, under its own site, on a card over the panel.
final class PagePreview: ObservableObject {
    let webContents: any EngineWebContents
    /// The Persona whose profile the page uses, as the tab or favorite it came from does.
    let personaID: Persona.ID
    /// The engine to request when the preview opens as a tab, even if its Persona is using a fallback.
    let requestedEngine: EngineKind
    /// The address the preview opened with, which it keeps across navigation.
    let openedURL: URL
    /// A native link opening keeps its opener when the user promotes it to a tab.
    weak var opener: (any EngineWebContents)?
    /// The session's Google accounts, which keep the Persona's account in the preview's Google service pages (`docs/google-accounts.md`). The window sets it, except in the Agents Persona.
    weak var googleAccounts: GoogleAccounts?
    private var pendingAccountLoad: UUID?
    /// The page whose link the preview shows, when Arch opened the preview at an address rather than the engine from a page (`BrowserWindowModel.showPreview(of:engine:in:from:)`).
    var sourcePage: URL?
    /// Captured at the opening request, in the window's coordinates; presentation converts it into its own view.
    var presentationSourceRectInWindow: CGRect?
    private(set) var presentationSourceImage: NSImage?
    @Published private(set) var isPresentationReady = true
    var presentationDidBecomeReady: (() -> Void)?
    private var presentationPreparationID: UUID?
    private var presentationPreparationDeadline: DispatchWorkItem?
    @Published private(set) var title = ""
    /// The page's address, which follows the page as the user moves around in it.
    @Published private(set) var url: URL
    @Published private(set) var isLoading: Bool
    /// The window that shows the preview sets this callback to open a page that the previewed page opens, with where the page asked to open it and its address: a script's popup shows in Peek over this page, and another page, such as a link to a new window, opens as a tab, with the previewed page as a tab as well, which then reports to the tab instead.
    var openNewTab: ((any EngineWebContents, EngineNavigationDisposition, URL?) -> Void)?
    /// The window sets these to apply the page's site's Pop-ups answer: a page in Peek has no notice to hold windows in, so a window it opens without the user's click or key closes, as both engines refused such windows before, unless the site allows pop-ups, and on a site that blocks them every window but a link the user opened closes (`PopupPolicy`). Without them, every window opens.
    var popupChoice: (() -> PopupPolicy.Choice)?
    var refusePopup: ((any EngineWebContents) -> Void)?
    /// The window that shows the preview sets this callback to answer the page's permission requests. Without it every request is denied.
    var requestPermission: ((EnginePermissionRequest, @escaping (Bool) -> Void) -> Void)?
    /// The window that shows the preview sets this callback to close the panel when the page closes itself.
    var didClose: (() -> Void)?
    /// The tab whose page opened the popup, directly or through the popups between, for a popup of a tab's page; nil for a link's or favorite's preview and the popups it opens. The panel shows only while its tab is selected (`BrowserWindowModel`), and the tab's rules answer the popup's dialogs, sign-ins, file choosers, links for other apps, and passkeys, on the popup's own card.
    weak var hostTab: Tab?
    /// The tab `hostTab` names, kept after the tab has gone, so the window can tell which tab the panel waits for.
    var hostTabID: UUID?
    /// The key of the popup's own prompts in the session's queue, which a card over the panel shows.
    let promptID = UUID()
    /// The address of the document the main frame last committed, which the popup's prompts name as their page.
    private(set) var committedURL: URL?
    /// The window sets these for a popup of a tab's page: to show a prompt on the popup's card, to end the popup's prompts of some kinds, and to show a file chooser's panel.
    var presentPrompt: ((PromptContent, @escaping (PromptResponse) -> Void) -> Void)?
    var dismissPrompts: ((@escaping (PromptKind) -> Bool) -> Void)?
    var chooseFiles: ((EngineFileChooserRequest, @escaping ([URL]?) -> Void) -> Void)?
    /// The state of the page's own requests, which its tab reads for a popup (`Tab`), apart from the tab's page's.
    let requests = PageRequestState()
    /// Set when a popup of a tab's page turned out to point only at a file: its panel closes once the download starts.
    private(set) var isDownloadOnly = false

    init(webContents: any EngineWebContents, personaID: Persona.ID, requestedEngine: EngineKind, openedURL: URL) {
        self.webContents = webContents
        self.personaID = personaID
        self.requestedEngine = requestedEngine
        self.openedURL = openedURL
        title = webContents.title
        url = webContents.url ?? openedURL
        isLoading = webContents.isLoading
        webContents.uiDelegate = self
        webContents.navigationDelegate = self
    }

    /// The page a navigation of the preview starts from, for Google accounts: the document it committed, or before its first commit the page whose link it shows.
    var googleAccountSourcePage: URL? { committedURL ?? sourcePage ?? opener?.url }

    /// The site as the address pill names it.
    var host: String { AddressPillView.siteName(of: url) }

    /// Whether the preview is a popup of a tab's page rather than a link's or favorite's preview.
    var isTabPopup: Bool { hostTabID != nil }
}

extension PagePreview {
    /// Immutable geometry from the opening request. The source page is borrowed only for a read-only image.
    @MainActor struct PresentationSource {
        weak var tab: Tab?
        weak var page: (any EngineWebContents)?
        weak var window: NSWindow?
        let documentID: UUID
        let sourceURL: URL
        let bounds: CGRect
        let frameInWindow: CGRect
        let pointFromTopLeft: CGPoint
        let zoom: Double

        init?(tab: Tab, window: NSWindow, point: CGPoint) {
            let page = tab.webContents
            let view = page.view
            let local = view.convert(point, from: nil)
            guard !tab.isPrivate, view.window === window, !view.bounds.isEmpty,
                  view.bounds.contains(local), let url = page.url,
                  page.zoomFactor.isFinite, page.zoomFactor > 0 else { return nil }
            self.tab = tab
            self.page = page
            self.window = window
            documentID = tab.documentID
            sourceURL = url
            bounds = view.bounds
            frameInWindow = view.convert(view.bounds, to: nil)
            pointFromTopLeft = CGPoint(x: local.x - view.bounds.minX,
                                      y: view.isFlipped ? local.y - view.bounds.minY : view.bounds.maxY - local.y)
            zoom = page.zoomFactor
        }

        var isCurrent: Bool {
            guard let tab, let page, let window else { return false }
            return tab.documentID == documentID && tab.webContents === page && page.url == sourceURL
                && page.view.window === window && page.view.bounds == bounds && page.zoomFactor == zoom
                && page.view.convert(bounds, to: nil) == frameInWindow
        }
    }

    /// The page loads immediately; only its opening presentation waits for an eligible link image.
    @MainActor func preparePresentation(from source: PresentationSource, whileValid: @escaping () -> Bool) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let page = source.page, source.isCurrent,
              let encoded = try? JSONSerialization.data(withJSONObject: [openedURL.absoluteString, source.sourceURL.absoluteString]),
              let addresses = String(data: encoded, encoding: .utf8) else { return }
        let id = UUID()
        presentationPreparationID = id
        isPresentationReady = false
        // An unresponsive renderer must not hold the UI indefinitely. This is an app preparation budget.
        let deadline = DispatchWorkItem { [weak self] in
            guard let self, self.presentationPreparationID == id else { return }
            self.finishPresentationPreparation(id: id)
        }
        presentationPreparationDeadline = deadline
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: deadline)
        let script = """
        () => {
          const addresses = \(addresses);
          if (new URL(location.href).href !== new URL(addresses[1]).href) return null;
          const viewport = window.visualViewport;
          const scale = \(source.zoom) * (viewport ? viewport.scale : 1);
          const left = viewport ? viewport.offsetLeft : 0, top = viewport ? viewport.offsetTop : 0;
          const x = \(source.pointFromTopLeft.x) / scale + left;
          const y = \(source.pointFromTopLeft.y) / scale + top;
          const hit = document.elementFromPoint(x, y);
          const link = hit && hit.closest('a[href]');
          if (!link || new URL(link.href, document.baseURI).href !== new URL(addresses[0]).href) return null;
          const rect = Array.from(link.getClientRects()).find(r => x >= r.left && x <= r.right && y >= r.top && y <= r.bottom);
          if (!rect || rect.width <= 0 || rect.height <= 0) return null;
          return JSON.stringify({ x: (rect.left - left) * scale, y: (rect.top - top) * scale,
                                  width: rect.width * scale, height: rect.height * scale });
        }
        """
        page.executeJavaScriptWithoutUserGesture(script, inWorld: "ARCHPeekPresentation") { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.presentationPreparationID == id else { return }
                guard whileValid(), source.isCurrent, case .success(let json?) = result,
                      let data = json.data(using: .utf8), let rect = try? JSONDecoder().decode(SourceRect.self, from: data),
                      let clipped = rect.visible(in: source.bounds.size), let page = source.page else {
                    self.finishPresentationPreparation(id: id)
                    return
                }
                WindowSnapshot.capture(page.view) { [weak self] image in
                    DispatchQueue.main.async {
                        guard let self, self.presentationPreparationID == id else { return }
                        guard whileValid(), source.isCurrent, let image,
                              let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                            self.finishPresentationPreparation(id: id)
                            return
                        }
                        let pixelRect = CGRect(x: clipped.minX * CGFloat(pixels.width) / source.bounds.width,
                                               y: clipped.minY * CGFloat(pixels.height) / source.bounds.height,
                                               width: clipped.width * CGFloat(pixels.width) / source.bounds.width,
                                               height: clipped.height * CGFloat(pixels.height) / source.bounds.height)
                        guard let crop = pixels.cropping(to: pixelRect) else {
                            self.finishPresentationPreparation(id: id)
                            return
                        }
                        let frame = source.frameInWindow
                        self.presentationSourceRectInWindow = CGRect(x: frame.minX + clipped.minX * frame.width / source.bounds.width,
                                                                     y: frame.maxY - clipped.maxY * frame.height / source.bounds.height,
                                                                     width: clipped.width * frame.width / source.bounds.width,
                                                                     height: clipped.height * frame.height / source.bounds.height)
                        self.presentationSourceImage = NSImage(cgImage: crop, size: clipped.size)
                        self.finishPresentationPreparation(id: id)
                    }
                }
            }
        }
    }

    @MainActor private func finishPresentationPreparation(id: UUID) {
        guard presentationPreparationID == id else { return }
        cancelPresentationPreparation()
        isPresentationReady = true
        presentationDidBecomeReady?()
    }

    @MainActor func cancelPresentationPreparation() {
        presentationPreparationDeadline?.cancel()
        presentationPreparationDeadline = nil
        presentationPreparationID = nil
    }

    /// A preview that leaves the panel to show again later, as under a popup it opened or while its tab is not selected, shows again at once in its place, without the motion from its link and without waiting for a preparation that the panel's leaving ended.
    @MainActor func settlePresentation() {
        cancelPresentationPreparation()
        presentationSourceRectInWindow = nil
        presentationSourceImage = nil
        isPresentationReady = true
    }

    private struct SourceRect: Decodable {
        let x: CGFloat
        let y: CGFloat
        let width: CGFloat
        let height: CGFloat

        func visible(in size: CGSize) -> CGRect? {
            guard [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 else { return nil }
            let result = CGRect(x: x, y: y, width: width, height: height).intersection(CGRect(origin: .zero, size: size))
            return result.isNull || result.isEmpty ? nil : result
        }
    }
}

/// A preview's page asks only about Google accounts: a navigation to a Google service address that would lose the Persona's account loads again under it, as the app's own load, which then goes ahead (`GoogleAccounts.destination(for:from:in:)`). Every other navigation goes ahead as it did before the preview had a navigation delegate. A tab that takes the page puts its own delegate in place.
extension PagePreview: @preconcurrency EngineWebContentsNavigationDelegate {
    @MainActor func webContents(_ webContents: any EngineWebContents, decidePolicyFor action: EngineNavigationAction) -> EngineNavigationPolicy {
        guard webContents === self.webContents, action.disposition == .currentTab else { return .allow }
        pendingAccountLoad = nil
        guard let destination = googleAccounts?.destination(for: action, from: googleAccountSourcePage, in: personaID) else { return .allow }
        let request = UUID()
        pendingAccountLoad = request
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingAccountLoad == request, webContents.navigationDelegate === self else { return }
            self.pendingAccountLoad = nil
            webContents.navigationController.load(URLRequest(url: destination))
        }
        return .cancel
    }
}

extension PagePreview: EngineWebContentsUIDelegate {
    func webContentsDidChangeTitle(_ webContents: any EngineWebContents) { title = webContents.title }
    /// A popup's page that moves to another site may offer another app again, as a tab's does.
    func webContentsDidChangeURL(_ webContents: any EngineWebContents) {
        if let url = webContents.url { self.url = url }
        if Tab.declineSite(of: webContents.url) != requests.declinedExternalAppSite { requests.declinedExternalAppSite = nil }
    }
    func webContentsDidChangeLoadingState(_ webContents: any EngineWebContents) { isLoading = webContents.isLoading }
    func webContents(_ webContents: any EngineWebContents, didCommitDocumentAt url: URL?) {
        pendingAccountLoad = nil
        committedURL = url
    }
    func webContentsDidClose(_ webContents: any EngineWebContents) { didClose?() }
    func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool = false) {
        openNewTab?(newWebContents, disposition, targetURL)
    }
    func webContents(_ webContents: any EngineWebContents, didCreateNewWebContents newWebContents: any EngineWebContents, targetURL: URL?, disposition: EngineNavigationDisposition, isUserInitiatedLink: Bool, isUserInitiated: Bool) {
        let action = PopupPolicy.action(for: popupChoice?() ?? .ask, isAgentTab: false, isUserInitiatedLink: isUserInitiatedLink, isUserInitiated: isUserInitiated)
        if action != .open, let refusePopup { return refusePopup(newWebContents) }
        openNewTab?(newWebContents, disposition, targetURL)
    }
    /// The window answers: a popup of a tab's page asks on its card as the tab would, and a link's preview is denied without asking.
    func webContents(_ webContents: any EngineWebContents, requestPermission request: EnginePermissionRequest, completion: @escaping (Bool) -> Void) {
        guard let requestPermission else { return completion(false) }
        requestPermission(request, completion)
    }
    /// A link's preview does not download: dismissal closes it after the panel fades, and once a tab takes the page, the tab decides. A popup of a tab's page downloads as its tab's page would, through the tab's gate (`BrowserSession`); one that only pointed at a file closes once its download starts.
    func webContents(_ webContents: any EngineWebContents, shouldDownload url: URL, hasPage: Bool) -> Bool {
        guard isTabPopup, hostTab != nil else { return false }
        if !hasPage, committedURL == nil { isDownloadOnly = true }
        return true
    }

    // A popup of a tab's page passes its dialogs, sign-ins, file choosers, links for other apps, and passkeys to its tab, which answers them by its own rules under the popup's site, on the popup's card. A link's preview gives the engine protocol's safe answers. The engines call these on the main thread.
    func webContents(_ webContents: any EngineWebContents, runJavaScriptAlert message: String, frameOrigin: URL?, completion: @escaping () -> Void) {
        guard let hostTab else { return completion() }
        MainActor.assumeIsolated { hostTab.webContents(webContents, runJavaScriptAlert: message, frameOrigin: frameOrigin, completion: completion) }
    }
    func webContents(_ webContents: any EngineWebContents, runJavaScriptConfirm message: String, frameOrigin: URL?, completion: @escaping (Bool) -> Void) {
        guard let hostTab else { return completion(false) }
        MainActor.assumeIsolated { hostTab.webContents(webContents, runJavaScriptConfirm: message, frameOrigin: frameOrigin, completion: completion) }
    }
    func webContents(_ webContents: any EngineWebContents, runJavaScriptPrompt message: String, defaultText: String?, frameOrigin: URL?, completion: @escaping (String?) -> Void) {
        guard let hostTab else { return completion(nil) }
        MainActor.assumeIsolated { hostTab.webContents(webContents, runJavaScriptPrompt: message, defaultText: defaultText, frameOrigin: frameOrigin, completion: completion) }
    }
    func webContents(_ webContents: any EngineWebContents, runBeforeUnloadPanel message: String, completion: @escaping (Bool) -> Void) {
        guard let hostTab else { return completion(true) }
        MainActor.assumeIsolated { hostTab.webContents(webContents, runBeforeUnloadPanel: message, completion: completion) }
    }
    func webContentsDidCancelDialogs(_ webContents: any EngineWebContents) {
        MainActor.assumeIsolated { hostTab?.webContentsDidCancelDialogs(webContents) }
    }
    func webContents(_ webContents: any EngineWebContents, runFileChooser request: EngineFileChooserRequest, completion: @escaping ([URL]?) -> Void) {
        guard let hostTab else { return completion(nil) }
        MainActor.assumeIsolated { hostTab.webContents(webContents, runFileChooser: request, completion: completion) }
    }
    func webContents(_ webContents: any EngineWebContents, openExternally url: URL, isUserInitiated: Bool) {
        MainActor.assumeIsolated { hostTab?.webContents(webContents, openExternally: url, isUserInitiated: isUserInitiated) }
    }
    func webContents(_ webContents: any EngineWebContents, didReceiveAuthenticationChallenge challenge: URLAuthenticationChallenge, completion: @escaping (URLCredential?) -> Void) {
        guard let hostTab else { return completion(nil) }
        MainActor.assumeIsolated { hostTab.webContents(webContents, didReceiveAuthenticationChallenge: challenge, completion: completion) }
    }
    func webContents(_ webContents: any EngineWebContents, showPasskeyStep step: EnginePasskeyStep, answer: @escaping (EnginePasskeyAnswer) -> Void) -> Bool {
        guard let hostTab else { return false }
        return MainActor.assumeIsolated { hostTab.webContents(webContents, showPasskeyStep: step, answer: answer) }
    }
    func webContentsDidEndPasskeyRequest(_ webContents: any EngineWebContents) {
        MainActor.assumeIsolated { hostTab?.webContentsDidEndPasskeyRequest(webContents) }
    }
    /// Places the items the engine hands as a tab's menu places them, in the order of WebKit's own menu. The tab's own items, which open tabs, ask about the selection, or move in the tab's history, and the plugins' items, stay out, as a preview belongs to no tab.
    func webContents(_ webContents: any EngineWebContents, willShowContextMenuFor element: EngineContextMenuElement, menu: NSMenu) {
        let handed = PageContextMenuSections(takingItemsOf: menu, for: element)
        PageContextMenuSections.show([handed.suggestions, handed.spelling, [handed.copyImage, handed.copySubject, handed.copyTextInImage].compactMap { $0 }, handed.media, handed.lookUp, handed.editing, handed.fieldSubmenus, handed.share, handed.speech], in: menu)
    }
}

// MARK: Panel

/// Presentation stays separate from the page's lifetime so a closing page remains visible through its fade. A click on the page around the panel closes a link's preview; a popup of a tab's page stays, as a sign-in or a payment in it must not end by a stray click.
struct PagePreviewOverlay: View {
    static let fadeDuration = 0.3
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let preview: PagePreview
    let prompts: TabPromptQueue

    var body: some View {
        ZStack {
            if preview.isTabPopup {
                // A tab's popup stays, and a click of any button on its backdrop ends there.
                BackdropClickSink()
                    .clipShape(PageFrameShape())
            } else {
                PageFrameShape().fill(Color.clear)
                    .contentShape(PageFrameShape())
                    .onTapGesture { windowModel.dismissPreview() }
            }
            PagePreviewPanel(preview: preview, prompts: prompts)
        }
    }
}

/// The backdrop of a tab's popup in Peek: it takes every click on it, of any button, so that none reaches the page under it, its menu, or the window's, and the popup stays.
struct BackdropClickSink: NSViewRepresentable {
    final class SinkView: NSView {
        override func mouseDown(with event: NSEvent) {}
        override func rightMouseDown(with event: NSEvent) {}
        override func otherMouseDown(with event: NSEvent) {}
        override func menu(for event: NSEvent) -> NSMenu? { nil }
        /// Only the page frame's shape takes clicks, the same continuous rounded rectangle that clips the page area; its corners pass them on. The shape is symmetric, so it needs no flip from SwiftUI's coordinates.
        override func hitTest(_ point: NSPoint) -> NSView? {
            PageFrameShape().path(in: bounds).contains(convert(point, from: superview)) ? super.hitTest(point) : nil
        }
    }

    func makeNSView(context: Context) -> SinkView { SinkView() }
    func updateNSView(_ view: SinkView, context: Context) {}
}

/// Peek's interaction, which other presentations of a live page over the page area share, such as the agent panel's expanded page (`AgentPageExpansionOverlay`): the card's measures beside its control rail, the spring that grows the card from a source rectangle and takes it back, the recede and dimming of what the card covers (`PeekRecede`), and the rail's controls (`PeekRailButton`). `PreviewDismissal` gives the keys and clicks that dismiss.
enum PeekMotion {
    static let widthFraction: CGFloat = 0.8
    static let verticalInset: CGFloat = 12
    static let cornerRadius: CGFloat = 8
    static let controlSize: CGFloat = 33
    static let controlGap: CGFloat = 13
    static let openingResponse = 0.245
    static let openingDamping = 0.865
    static let closingResponse = 0.225
    static let closingDamping = 0.895
    /// How long a closing card takes to settle into its source, after which its live page may move elsewhere.
    static let dismissalDuration: TimeInterval = {
        let spring = CASpringAnimation(keyPath: "transform")
        let frequency = 2 * Double.pi / closingResponse
        spring.mass = 1
        spring.stiffness = frequency * frequency
        spring.damping = 2 * closingDamping * frequency
        return max(PagePreviewOverlay.fadeDuration, spring.settlingDuration)
    }()

    /// The spring that grows a card from its source, or takes it back while `closing`.
    static func spring(closing: Bool) -> Animation {
        .spring(response: closing ? closingResponse : openingResponse, dampingFraction: closing ? closingDamping : openingDamping, blendDuration: 0)
    }

    /// The width of the rail beside the card.
    static var railWidth: CGFloat { controlSize + controlGap }

    /// The card's size in a page area of `size`, centered, with the rail's controls in reach even in a narrow small window.
    static func cardSize(in size: CGSize) -> CGSize {
        CGSize(width: max(0, min(size.width * widthFraction, size.width - railWidth * 2)), height: max(0, size.height - verticalInset * 2))
    }

    /// Where a card stands on its way: at its own size once settled, or scaled into `source`, a rectangle in the card's frame, before and after. The live page keeps its viewport; only the presentation scales.
    struct Presentation: Equatable {
        var scale: CGFloat
        var height: CGFloat
        var cornerRadius: CGFloat
        var offset: CGSize
    }

    /// The card keeps its corners on its way, so that its page, edge, and shadow keep one shape; with `sourceCornerRadius`, the corners of the source it grows from and lands in, such as the agent panel's block, they meet the source's at its scale.
    static func presentation(card: CGSize, source: CGRect?, isSettled: Bool, sourceCornerRadius: CGFloat? = nil) -> Presentation {
        let width = card.width, height = card.height
        guard !isSettled else { return Presentation(scale: 1, height: height, cornerRadius: cornerRadius, offset: .zero) }
        let presentationHeight = width * (source.map { $0.height / max(1, $0.width) } ?? height / max(1, width))
        let scale = (source?.width ?? width) / max(1, width)
        return Presentation(scale: scale, height: presentationHeight, cornerRadius: sourceCornerRadius.map { $0 / max(0.01, scale) } ?? cornerRadius,
                            offset: CGSize(width: (source?.midX ?? width / 2) - width / 2, height: (source?.midY ?? presentationHeight / 2) - presentationHeight / 2))
    }

    /// The fade of a source's image over the card: out early as the card grows, and back late as it closes, so that the card lands as its source looks.
    static func sourceSnapshotMotion(closing: Bool, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return .spring(response: closing ? closingResponse * 0.65 : openingResponse * 0.5, dampingFraction: 0.95, blendDuration: 0)
            .delay(closing ? closingResponse * 0.35 : 0)
    }

    /// The point the card and its rail scale about, on the card's center line, so that the card alone lands on its source.
    static func scaleAnchor(cardWidth: CGFloat) -> UnitPoint {
        UnitPoint(x: cardWidth / max(1, (cardWidth + railWidth) * 2), y: 0.5)
    }

    /// The press of a rail control.
    static func press(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.63, blendDuration: 0)
    }
}

/// The surface of a card over the page area, as Peek's: the window's background behind the page, clipped to the card's corners, with the hairline edge and the shadow of Arch's other surfaces floating over a page, as the find bar's. The shadow and edge show while `isRaised` and follow the card's corners on its way. A hosted page takes the corners on its own layer (`WebContentsHostView`), since a clip shape does not reach into it.
struct PeekCardSurface: ViewModifier {
    let cornerRadius: CGFloat
    let isRaised: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(ArchColor.surface))
            .clipShape(shape)
            // The shadow stands behind the clipped card, which would otherwise cut it off.
            .background(shape.fill(ArchColor.surface).archShadow(ArchShadow.floating.shown(isRaised)))
            .overlay {
                shape.strokeBorder(ArchColor.edge, lineWidth: 1)
                    .opacity(isRaised ? 1 : 0)
                    .allowsHitTesting(false)
            }
    }
}

/// What a card over the page area covers recedes by 9 points at each edge and dims, without changing a live page's viewport, as the page under Peek does; with Reduce Motion it only dims. `pagesToRescale` names the live pages under it, which an engine sizes again once the recede ends (`EngineWebContents.viewDidEndScale()`).
struct PeekRecede: ViewModifier {
    let isCovered: Bool
    var pagesToRescale: () -> [any EngineWebContents] = { [] }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let isCovered = isCovered, shouldReduceMotion = reduceMotion
        content
            .visualEffect { content, geometry in
                content
                    .scaleEffect(x: isCovered && !shouldReduceMotion ? max(0, geometry.size.width - 18) / max(1, geometry.size.width) : 1,
                                 y: isCovered && !shouldReduceMotion ? max(0, geometry.size.height - 18) / max(1, geometry.size.height) : 1)
                    .opacity(isCovered ? 0.3 : 1)
            }
            .animation(reduceMotion ? nil : PeekMotion.spring(closing: isCovered), value: isCovered)
            .transaction(value: isCovered) { transaction in
                guard !isCovered else { return }
                let pages = pagesToRescale
                transaction.addAnimationCompletion(criteria: .removed) { pages().forEach { $0.viewDidEndScale() } }
            }
    }
}

/// A page card with its controls outside the page, leaving the page's viewport uninterrupted.
struct PagePreviewPanel: View {
    static let widthFraction = PeekMotion.widthFraction
    static let verticalInset = PeekMotion.verticalInset
    static let cornerRadius = PeekMotion.cornerRadius
    private static let controlSize = PeekMotion.controlSize
    private static let controlGap = PeekMotion.controlGap
    /// Retain the live page until its presentation has settled.
    static let dismissalDuration = PeekMotion.dismissalDuration

    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var preview: PagePreview
    /// Observed so that Escape leaves a popup's card to the card.
    @ObservedObject var prompts: TabPromptQueue
    @State private var sourceRectInPanel: CGRect?
    @State private var appeared = false
    @State private var menuAnchor = PreviewMenuAnchor()

    private var isExpanded: Bool { appeared && !windowModel.isPreviewDismissing }

    private var motion: Animation? {
        guard !reduceMotion else { return nil }
        guard preview.presentationSourceRectInWindow != nil else { return .easeOut(duration: PagePreviewOverlay.fadeDuration) }
        return PeekMotion.spring(closing: windowModel.isPreviewDismissing)
    }

    private var snapshotMotion: Animation? {
        PeekMotion.sourceSnapshotMotion(closing: windowModel.isPreviewDismissing, reduceMotion: reduceMotion)
    }

    var body: some View {
        GeometryReader { geometry in
            // Keep the card centered and the close control reachable even in a narrow small window.
            let railWidth = PeekMotion.railWidth
            let card = PeekMotion.cardSize(in: geometry.size)
            let cardWidth = card.width
            let cardHeight = card.height
            // A fallback opens from the pointer, then closes into the center of the page area.
            // A captured link keeps its original rectangle for the reverse image transition.
            let centersFallback = windowModel.isPreviewDismissing && preview.presentationSourceImage == nil && sourceRectInPanel != nil
            let source = centersFallback
                ? CGRect(x: cardWidth / 2 - 40, y: cardHeight / 2 - 20, width: 80, height: 40)
                : sourceRectInPanel
            let presentation = PeekMotion.presentation(card: card, source: source, isSettled: isExpanded || reduceMotion)
            let scale = presentation.scale
            let presentationHeight = presentation.height
            let radius = presentation.cornerRadius
            let offset = presentation.offset
            HStack(alignment: .top, spacing: Self.controlGap) {
                WebContentsHostView(contentView: preview.webContents.view, cornerRadius: radius,
                                    hidesPageFromAccessibility: !preview.isPresentationReady || windowModel.isPreviewDismissing,
                                    screenTime: ScreenTimePage(url: preview.url, recordsUsage: true), onScreenTimeBlock: { preview.webContents.mediaSession.pause() })
                    .frame(width: cardWidth, height: cardHeight)
                    .overlay(alignment: .topLeading) {
                        if let image = preview.presentationSourceImage {
                            PreviewSourceSnapshot(image: image)
                                .opacity(isExpanded || reduceMotion ? 0 : 1)
                                .animation(snapshotMotion, value: isExpanded)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(height: presentationHeight, alignment: .top)
                    .modifier(PeekCardSurface(cornerRadius: radius, isRaised: isExpanded))
                    // A popup of a tab's page asks on a card over its own page, as a tab's page does over its pane.
                    .overlay {
                        if preview.isTabPopup {
                            PanePromptLayer(prompts: prompts, promptID: preview.promptID, pageView: preview.webContents.view, isOnScreen: true, isFocusedPane: true,
                                            isCovered: !preview.isPresentationReady || windowModel.isPreviewDismissing,
                                            cornerRadius: Self.cornerRadius, leadingClearance: 0, selectPane: {})
                        }
                    }
                    .allowsHitTesting(preview.isPresentationReady && !windowModel.isPreviewDismissing)
                controls
                    .frame(width: Self.controlSize)
            }
            .frame(width: cardWidth + railWidth, height: presentationHeight, alignment: .top)
            // Transform the presentation without resizing the live page's viewport.
            .scaleEffect(scale, anchor: PeekMotion.scaleAnchor(cardWidth: cardWidth))
            .offset(offset)
            .frame(width: cardWidth + railWidth, height: cardHeight, alignment: .top)
            .overlay(alignment: .topLeading) {
                PeekLoadingIndicator(isLoading: preview.isLoading)
                    .frame(width: 128, height: 4)
                    .offset(x: cardWidth / 2 - 64, y: -(Self.verticalInset + 4) / 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .opacity(preview.isPresentationReady && (sourceRectInPanel != nil || preview.presentationSourceRectInWindow == nil)
                     && (isExpanded || preview.presentationSourceImage != nil) ? 1 : 0)
            .animation(motion, value: isExpanded)
            // A page that changed its view during the opening animation can keep that size, which the engine corrects once the page is at its own size.
            .transaction(value: isExpanded) { transaction in
                guard isExpanded else { return }
                let webContents = preview.webContents
                transaction.addAnimationCompletion(criteria: .removed) { webContents.viewDidEndScale() }
            }
            // The dismissal boundary includes the rail, so its buttons do not count as outside clicks.
            .background(PreviewDismissal(close: windowModel.dismissPreview,
                                         ignoresEscape: { windowModel.isTabSwitcherVisible || prompts.current(for: preview.promptID) != nil },
                                         closesOnOutsideClick: !preview.isTabPopup,
                                         cardTrailingInset: railWidth,
                                         controlsSize: CGSize(width: Self.controlSize, height: controlsHeight),
                                         navigationButtons: { windowModel.navigationButtonsView },
                                         blocksContent: { !preview.isPresentationReady || windowModel.isPreviewDismissing },
                                         sourceRectInWindow: preview.presentationSourceRectInWindow,
                                         sourceGeometryReady: preview.isPresentationReady,
                                         sourceGeometryChanged: receiveSourceRect))
            .position(x: (geometry.size.width + railWidth) / 2, y: geometry.size.height / 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localized("Peek"))
        .accessibilityHidden(while: !preview.isPresentationReady || windowModel.isPreviewDismissing)
        .onAppear {
            if preview.isPresentationReady && preview.presentationSourceRectInWindow == nil { appeared = true }
            windowModel.focusPage()
        }
    }

    private func receiveSourceRect(_ rect: CGRect) {
        guard preview.isPresentationReady else { return }
        sourceRectInPanel = rect
        if !appeared {
            DispatchQueue.main.async {
                guard preview.isPresentationReady else { return }
                appeared = true
            }
        }
    }

    private static let controlSpacing: CGFloat = 10
    private var controlsHeight: CGFloat {
        let count: CGFloat = windowModel.canOpenPreviewHere ? 4 : 3
        return count * Self.controlSize + (count - 1) * Self.controlSpacing
    }

    private var controls: some View {
        VStack(spacing: Self.controlSpacing) {
            control(symbol: "xmark", label: localized("Close Preview"), action: windowModel.dismissPreview)
            control(symbol: "arrow.up.left.and.arrow.down.right", label: localized("Open as Tab"), action: windowModel.openPreviewInTab)
            if windowModel.canOpenPreviewHere {
                control(symbol: "arrow.down.right.and.arrow.up.left.square", label: localized("Open Here"), action: windowModel.openPreviewHere)
            }
            Button {
                guard windowModel.preview === preview, preview.isPresentationReady, !windowModel.isPreviewDismissing else { return }
                let menu = NSMenu()
                menu.autoenablesItems = false
                menu.addItem(EngineActionMenuItem(localized("Open in New Window")) {
                    guard windowModel.preview === preview, !windowModel.isPreviewDismissing else { return }
                    windowModel.openPreviewInNewWindow()
                })
                menu.addItem(EngineActionMenuItem(localized("Copy Link")) {
                    guard windowModel.preview === preview, !windowModel.isPreviewDismissing else { return }
                    Tab.copyToPasteboard(preview.url)
                })
                menuAnchor.show(menu)
            } label: {
                PeekRailSymbol(symbol: "ellipsis")
            }
            .buttonStyle(PreviewControlStyle())
            .background(PreviewMenuAnchorView(anchor: menuAnchor))
            .help(localized("Peek Actions"))
            .accessibilityLabel(localized("Peek Actions"))
        }
        .disabled(!preview.isPresentationReady || windowModel.isPreviewDismissing)
    }

    private func control(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        PeekRailButton(symbol: symbol, label: label, action: action)
    }
}

/// A control on the rail beside a Peek card, with the rail's hover and press feedback.
struct PeekRailButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { PeekRailSymbol(symbol: symbol) }
            .buttonStyle(PreviewControlStyle())
            .help(label)
            .accessibilityLabel(label)
    }
}

/// A rail control's symbol on its surface: Close on glass, the others on an opaque fill in the space's hue.
struct PeekRailSymbol: View {
    let symbol: String
    @Environment(\.spaceTheme) private var theme

    @ViewBuilder var body: some View {
        let image = Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .frame(width: 17, height: 17)
            .padding(8)
        if symbol == "xmark" {
            if #available(macOS 26.0, *) {
                image.glassEffect(.regular.interactive(), in: Circle())
                    .contentShape(Circle())
            } else {
                image.background(.regularMaterial, in: Circle())
                    .contentShape(Circle())
            }
        } else {
            image
                .background(Capsule(style: .continuous).fill(controlFill))
                .contentShape(Capsule(style: .continuous))
        }
    }

    /// Keep the hue of the space while deriving an opaque, contrasting control surface.
    private var controlFill: Color {
        var color = SRGBColor(NSColor(theme.tint), in: theme.colorScheme)
        let maximum = max(color.red, color.green, color.blue), minimum = min(color.red, color.green, color.blue)
        let delta = maximum - minimum
        var lightness = (maximum + minimum) / 2
        let saturation = delta == 0 ? 0 : delta / (1 - abs(2 * lightness - 1))
        var hue: Double = 0
        if delta > 0 {
            if maximum == color.red { hue = ((color.green - color.blue) / delta).truncatingRemainder(dividingBy: 6) }
            else if maximum == color.green { hue = (color.blue - color.red) / delta + 2 }
            else { hue = (color.red - color.green) / delta + 4 }
            if hue < 0 { hue += 6 }
        }
        func luminance(_ value: SRGBColor) -> Double {
            func linear(_ component: Double) -> Double {
                component <= 0.03928 ? component / 12.92 : pow((component + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(value.red) + 0.7152 * linear(value.green) + 0.0722 * linear(value.blue)
        }
        for _ in 0..<100 where luminance(color) > 0.1 {
            lightness = max(0, lightness - 0.01)
            let chroma = (1 - abs(2 * lightness - 1)) * saturation
            let component = chroma * (1 - abs(hue.truncatingRemainder(dividingBy: 2) - 1))
            let base = lightness - chroma / 2
            let channels: (Double, Double, Double)
            switch Int(hue) {
            case 0: channels = (chroma, component, 0)
            case 1: channels = (component, chroma, 0)
            case 2: channels = (0, chroma, component)
            case 3: channels = (0, component, chroma)
            case 4: channels = (component, 0, chroma)
            default: channels = (chroma, 0, component)
            }
            color = SRGBColor(red: channels.0 + base, green: channels.1 + base, blue: channels.2 + base, alpha: color.alpha)
        }
        return color.over(theme.colorScheme == .dark ? .black : .white,
                          opacity: theme.colorScheme == .dark ? 0.15 : 0.01).color
    }
}

/// Hover and press feedback belongs to the control; it never changes the page's layout.
struct PreviewControlStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(PreviewControlFeedback(isHovered: isHovered, isPressed: configuration.isPressed))
            .onHover { isHovered = $0 }
    }
}

private struct PreviewControlFeedback: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isHovered: Bool
    let isPressed: Bool

    func body(content: Content) -> some View {
        content
            .shadow(color: ArchColor.shadow(isHovered ? 0.3 : 0.2),
                    radius: isHovered && !isPressed ? 6 : 4, y: 1)
            .offset(y: isHovered && !reduceMotion ? -1 : 0)
            .animation(reduceMotion ? nil : .spring(response: 0.15, dampingFraction: 0.95, blendDuration: 0), value: isHovered)
            .scaleEffect(isPressed && !reduceMotion ? 0.95 : 1)
            .animation(PeekMotion.press(reduceMotion: reduceMotion), value: isPressed)
    }
}

/// The whole control opens the native menu, independent of a popup button's intrinsic height.
@MainActor private final class PreviewMenuAnchor {
    weak var view: NSView?

    func show(_ menu: NSMenu) {
        guard let view, view.window != nil else { return }
        menu.popUp(positioning: nil, at: CGPoint(x: view.bounds.minX, y: view.bounds.minY), in: view)
    }
}

private struct PreviewMenuAnchorView: NSViewRepresentable {
    let anchor: PreviewMenuAnchor

    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ view: AnchorView, context: Context) { anchor.view = view }

    final class AnchorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Preserve the source image's aspect while its lower edge fills the expanding card.
private struct PreviewSourceSnapshot: View {
    let image: NSImage
    private let bottomMargin: CGFloat
    private let repeatedStrip: NSImage?
    private let bottomEdge: NSImage?

    init(image: NSImage) {
        self.image = image
        let height = image.size.height
        let margin: CGFloat = height < 40 ? 0 : height < 100 ? 2 : height < 200 ? 6 : height < 300 ? 10 : 12
        bottomMargin = margin
        guard margin > 0, let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            repeatedStrip = nil
            bottomEdge = nil
            return
        }
        let pixelScale = CGFloat(pixels.height) / max(1, height)
        let strip = pixels.cropping(to: CGRect(x: 0, y: (height - margin - 1) * pixelScale,
                                               width: CGFloat(pixels.width), height: pixelScale))
        let edge = pixels.cropping(to: CGRect(x: 0, y: (height - margin - 1) * pixelScale,
                                              width: CGFloat(pixels.width), height: (margin + 1) * pixelScale))
        repeatedStrip = strip.map { NSImage(cgImage: $0, size: CGSize(width: image.size.width, height: 1)) }
        bottomEdge = edge.map { NSImage(cgImage: $0, size: CGSize(width: image.size.width, height: margin + 1)) }
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = geometry.size.width / max(1, image.size.width)
            let naturalHeight = image.size.height * scale
            ZStack(alignment: .topLeading) {
                if bottomMargin == 0 {
                    Color.white
                }
                if let bottomEdge {
                    Image(nsImage: bottomEdge).resizable()
                        .frame(width: geometry.size.width, height: bottomEdge.size.height * scale)
                        .offset(y: geometry.size.height - bottomEdge.size.height * scale)
                }
                if let repeatedStrip {
                    Image(nsImage: repeatedStrip).resizable()
                        .frame(width: geometry.size.width, height: max(0, geometry.size.height - naturalHeight))
                        .offset(y: naturalHeight - bottomMargin * scale)
                }
                Image(nsImage: image).resizable()
                    .frame(width: geometry.size.width, height: naturalHeight)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
    }
}

/// Closes the preview on Escape or a click outside the panel. The dismissal click is consumed so the covered page cannot act on it. App fields retain Escape, and clicks on the window's Back, Forward, and Reload and in other windows leave the panel open. A popup of a tab's page closes only on Escape.
struct PreviewDismissal: NSViewRepresentable {
    let close: () -> Void
    /// Whether something above the panel that has no field, such as the tab switcher or a popup's card, takes Escape first.
    let ignoresEscape: () -> Bool
    /// Whether a click outside the panel closes it, as for a link's preview; a popup of a tab's page stays.
    var closesOnOutsideClick = true
    /// A detached control rail leaves backdrop between and below its controls.
    var cardTrailingInset: CGFloat = 0
    var controlsSize: CGSize = .zero
    /// The window's Back, Forward, and Reload, which act on the panel's page.
    var navigationButtons: () -> NSView? = { nil }
    var blocksContent: () -> Bool = { false }
    var sourceRectInWindow: CGRect?
    var sourceGeometryReady = true
    var sourceGeometryChanged: ((CGRect) -> Void)?

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.close = close
        view.ignoresEscape = ignoresEscape
        view.closesOnOutsideClick = closesOnOutsideClick
        view.cardTrailingInset = cardTrailingInset
        view.controlsSize = controlsSize
        view.navigationButtons = navigationButtons
        view.blocksContent = blocksContent
        view.sourceRectInWindow = sourceRectInWindow
        view.sourceGeometryReady = sourceGeometryReady
        view.sourceGeometryChanged = sourceGeometryChanged
        view.reportSourceGeometry()
    }

    /// Watches the app's keys and clicks while the panel is in a window. It lies behind the panel with the panel's frame and takes no clicks itself.
    final class MonitorView: NSView {
        var close: (() -> Void)?
        var ignoresEscape: (() -> Bool)?
        var closesOnOutsideClick = true
        var cardTrailingInset: CGFloat = 0
        var controlsSize: CGSize = .zero
        var navigationButtons: () -> NSView? = { nil }
        var blocksContent: () -> Bool = { false }
        var sourceRectInWindow: CGRect?
        var sourceGeometryReady = true
        var sourceGeometryChanged: ((CGRect) -> Void)?
        private var reportedSourceRect: CGRect?
        private var reportedSourceReady: Bool?
        override var isFlipped: Bool { true }
        private var monitors: [Any] = []

        // A window that closes releases its views without moving them out of it first.
        deinit {
            monitors.forEach(NSEvent.removeMonitor)
        }

        // The monitors run before the focused view, so Escape closes the panel even while the previewed page has focus.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportSourceGeometry()
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            guard window != nil else { return }
            let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.closesOnEscape(event) else { return event }
                self.close?()
                return nil
            }
            let click = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                if let self, self.closesOnClick(event) {
                    // A popup's panel stays, and a click outside it goes on to the sidebar or the window, as to select another tab, or to the backdrop, which takes it (`BackdropClickSink`); only its opening presentation holds clicks.
                    guard self.closesOnOutsideClick else { return self.blocksContent() ? nil : event }
                    self.close?()
                    return nil
                }
                return event
            }
            monitors = [escape, click].compactMap { $0 }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            reportSourceGeometry()
        }

        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            reportSourceGeometry()
        }

        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            reportSourceGeometry()
        }

        func reportSourceGeometry() {
            guard window != nil, !bounds.isEmpty, let sourceRectInWindow else { return }
            let rect = convert(sourceRectInWindow, from: nil)
            let ready = sourceGeometryReady
            guard rect != reportedSourceRect || ready != reportedSourceReady else { return }
            reportedSourceRect = rect
            reportedSourceReady = ready
            // Layout can occur inside SwiftUI's update; deliver the converted coordinates afterward.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.reportedSourceRect == rect, self.reportedSourceReady == ready else { return }
                self.sourceGeometryChanged?(rect)
            }
        }

        func closesOnEscape(_ event: NSEvent) -> Bool {
            guard event.keyCode == 53, event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty,
                  let window, event.window === window else { return false }
            let responder = window.firstResponder
            return !(responder is NSText) && (responder as? NSTextInputClient)?.hasMarkedText() != true && ignoresEscape?() != true
        }

        func closesOnClick(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            if blocksContent() { return true }
            let point = convert(event.locationInWindow, from: nil)
            let card = CGRect(x: 0, y: 0, width: max(0, bounds.width - cardTrailingInset), height: bounds.height)
            let controls = CGRect(x: bounds.width - controlsSize.width, y: 0, width: controlsSize.width, height: controlsSize.height)
            if let buttons = navigationButtons(), buttons.window === window, buttons.bounds.contains(buttons.convert(event.locationInWindow, from: nil)) { return false }
            return !card.contains(point) && !controls.contains(point)
        }
    }
}

// MARK: Shift and hover

/// Runs `preview` once the pointer has rested on the view for a moment with Shift alone held, whichever began first.
struct ShiftHoverPreview: ViewModifier {
    let preview: () -> Void
    @StateObject private var shiftKey = ShiftHoverMonitor()

    func body(content: Content) -> some View {
        content
            .onHover { isHovering in
                if isHovering { shiftKey.start(preview) } else { shiftKey.stop() }
            }
            // Hiding the sidebar or the card removes the view without ending its hover.
            .onDisappear { shiftKey.stop() }
    }
}

/// Watches the keys while the pointer is over one view and runs its preview once Shift alone has stayed down for `restDuration` with no other key pressed. The app sees key changes only while it is active.
final class ShiftHoverMonitor: ObservableObject {
    /// Passing over a view with Shift held, or pressing a shortcut that starts with Shift, opens no preview.
    static let restDuration = 0.25
    private var monitor: Any?
    private var preview: (() -> Void)?
    private var pendingPreview: DispatchWorkItem?

    func start(_ preview: @escaping () -> Void) {
        stop()
        self.preview = preview
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            // A key typed with Shift down, as for a capital letter, ends the wait until Shift is pressed again.
            if event.type == .keyDown { self?.cancelPendingPreview() } else { self?.modifiersDidChange(event.modifierFlags) }
            return event
        }
        modifiersDidChange(NSEvent.modifierFlags)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        preview = nil
        cancelPendingPreview()
    }

    deinit {
        stop()
    }

    private func cancelPendingPreview() {
        pendingPreview?.cancel()
        pendingPreview = nil
    }

    /// Each change starts the wait again; any other modifier ends it.
    private func modifiersDidChange(_ flags: NSEvent.ModifierFlags) {
        cancelPendingPreview()
        guard Self.isShiftAlone(flags), let preview else { return }
        let work = DispatchWorkItem {
            guard NSApp.isActive, Self.isShiftAlone(NSEvent.modifierFlags) else { return }
            preview()
        }
        pendingPreview = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.restDuration, execute: work)
    }

    /// Caps Lock and the like do not count.
    private static func isShiftAlone(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .shift, .option, .control, .function]) == .shift
    }
}
