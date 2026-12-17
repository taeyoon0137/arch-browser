// The views of a WebKit tab: the web view every web contents makes, which knows its web contents, and the page view that holds it.
import AppKit
import ARCHEngine
import WebKit

/// The web view of every WebKit web contents. It hands its context menu to the adapter before the menu opens.
final class WebKitWebView: WKWebView {
    /// The web contents that made the web view, set as soon as they exist. Every script message handler of the adapter finds its web contents through it.
    weak var contents: WebKitWebContents?
    /// What the script reported for the click that opens the next menu.
    var pendingElement: EngineContextMenuElement?
    var pendingMediaFrame: WKFrameInfo?
    /// The clicked image's box that the script reported for the next menu.
    var pendingImageRect: CGRect?
    /// The frame of the file input or text field that the script reported for the next menu, which then offers Continuity Camera's import. WebKit takes the image itself in editable content.
    var deviceImageFrame: WKFrameInfo?
    let deviceImageRequestor = EngineDeviceImageRequestor()

    /// Sends a key event that `WebKitInput` made to WebKit. When WebKit hands the key down back to the application, the application drops it after running its editing command (`WebKitEngine.endTrustedInputKey(_:)`), so it reaches neither the app's monitors and menus nor any view.
    func sendKeyEvent(_ event: NSEvent) {
        guard event.type == .keyDown else { return super.keyUp(with: event) }
        WebKitSentKeys.add(event, to: self)
        super.keyDown(with: event)
    }

    /// A sent key down that comes back to the web view through its window, not through the application, goes no further either, once its editing command ran.
    override func keyDown(with event: NSEvent) {
        guard !WebKitSentKeys.end(event) else { return }
        super.keyDown(with: event)
    }

    // A new click clears the last report, so a menu never shows what an earlier click was on.
    override func rightMouseDown(with event: NSEvent) {
        pendingElement = nil
        pendingMediaFrame = nil
        pendingImageRect = nil
        deviceImageFrame = nil
        super.rightMouseDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { pendingElement = nil; pendingMediaFrame = nil; pendingImageRect = nil; deviceImageFrame = nil }
        super.mouseDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // A modifier click may bypass our DOM event. Keep WebKit's own menu when it did,
        // rather than replacing native media controls with a background menu.
        guard let element = pendingElement else { return }
        let mediaFrame = pendingMediaFrame, imageRect = pendingImageRect
        pendingElement = nil
        pendingMediaFrame = nil
        pendingImageRect = nil
        guard let contents else { return }
        contents.prepareContextMenu(menu, for: element, at: contents.view.convert(event.locationInWindow, from: nil), mediaFrame: mediaFrame, imageRect: imageRect)
    }

    override func didCloseMenu(_ menu: NSMenu, with event: NSEvent?) {
        super.didCloseMenu(menu, with: event)
        deviceImageFrame = nil
        deviceImageRequestor.isOffered = false
    }

    /// On a file input or a text field, the requestor takes Continuity Camera's image and hands it to the element the frame's script remembered; the image can come after the menu closed.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?, returnType: NSPasteboard.PasteboardType?) -> Any? {
        if sendType == nil, let frame = deviceImageFrame, EngineDeviceImage.isImageType(returnType) {
            deviceImageRequestor.isOffered = true
            deviceImageRequestor.insert = { [weak self] image in self?.contents?.insertDeviceImage(image, in: frame) }
            return deviceImageRequestor.validRequestor(forReturnType: returnType)
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    /// Select All gets its own action, because WebKit's editable menu has none on macOS.
    @objc func selectAllFromContextMenu(_ sender: Any?) {
        selectAll(sender)
    }
}

/// A tab's view: its web view, and the Web Inspector once WebKit attaches it beside the web view, so the inspector moves with the tab.
final class WebKitPageView: NSView {
    let webView: WKWebView
    /// Records the inspector width before the next window resizes the page.
    var willLeaveWindow: (() -> Void)?
    /// Runs each time the view comes into a window, as when its tab moves to another window (`WebKitDevTools`).
    var didMoveToWindow: (() -> Void)?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        return nil
    }

    /// The web view follows the page view by its changes in size, which can leave it a fraction of a point short when the page view changes size under an ancestor's scale, as when a page moves from Peek to a tab; WebKit then lays the page out a point narrower or shorter. After each change the web view fills the page view exactly, unless the Web Inspector shares the view.
    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        fillWithWebView()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        guard subview !== webView, subview is WKWebView else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(fitSideInspector), name: NSView.frameDidChangeNotification, object: subview)
        fitSideInspector()
    }

    override func willRemoveSubview(_ subview: NSView) {
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: subview)
        super.willRemoveSubview(subview)
    }

    /// WebKit clips a side inspector to the window's content layout rect. The page fills its own bounds under the title bar.
    @objc private func fitSideInspector() {
        guard let inspector = subviews.first(where: { $0 !== webView && $0 is WKWebView && !$0.isHidden }),
              inspector.frame.width < bounds.width, inspector.frame.minY == bounds.minY,
              inspector.frame.maxY < bounds.maxY, abs(bounds.maxY - inspector.frame.maxY - safeAreaInsets.top) < 1 else { return }
        inspector.setFrameSize(NSSize(width: inspector.frame.width, height: bounds.height))
        if #available(macOS 26, *), let inspector = inspector as? WKWebView {
            inspector.obscuredContentInsets = NSEdgeInsets()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window != nil, window !== newWindow { willLeaveWindow?() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { didMoveToWindow?() }
    }

    /// Sets the web view to the page view's bounds while it is the only subview.
    func fillWithWebView() {
        guard subviews == [webView], webView.frame != bounds else { return }
        webView.frame = bounds
    }

    // Focusing the page focuses its web view, which takes the keys.
    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.firstResponder === self else { return }
            self.window?.makeFirstResponder(self.webView)
        }
        return true
    }
}
