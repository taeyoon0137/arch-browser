// Agent tabs that no window shows get a window of their own that is never ordered in, so that trusted input, whose events carry a window, reaches their pages on both engines (docs/agents.md, Actions). The window never shows, takes no focus, and appears in no window list, Mission Control, or window cycling; it holds the page at the size `BrowserAgentHost.giveViewport(to:)` gave it, and lets the page go once a window of Arch shows the tab or the page retires.
import AppKit

/// The windows that hold pages of agent tabs that no window shows, one per page.
@MainActor enum AgentInputWindows {
    private static var windows: [ObjectIdentifier: NSWindow] = [:]

    /// Puts a page's view in a window of its own that is never ordered in, when no window and no other view holds it; a view another view holds, as a pane that is not in a window, stays there.
    static func host(_ view: NSView) {
        guard view.window == nil, view.superview == nil, windows[ObjectIdentifier(view)] == nil else { return }
        let size = NSSize(width: max(view.frame.width, 1), height: max(view.frame.height, 1))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .fullScreenNone]
        window.animationBehavior = .none
        let content = Content(frame: NSRect(origin: .zero, size: size))
        let id = ObjectIdentifier(view)
        content.didLoseView = { close(id) }
        window.contentView = content
        view.frame = content.bounds
        content.addSubview(view)
        windows[ObjectIdentifier(view)] = window
    }

    /// Whether a page's view is in a window of these.
    static func hosts(_ view: NSView) -> Bool {
        windows[ObjectIdentifier(view)] != nil
    }

    /// Takes a page's view out of its window, as when the page retires.
    static func release(_ view: NSView) {
        guard let window = windows[ObjectIdentifier(view)] else { return }
        (window.contentView as? Content)?.didLoseView = nil
        if view.window === window { view.removeFromSuperview() }
        close(ObjectIdentifier(view))
    }

    private static func close(_ id: ObjectIdentifier) {
        guard let window = windows.removeValue(forKey: id) else { return }
        (window.contentView as? Content)?.didLoseView = nil
        window.close()
    }

    /// The window's content, which lets the window go once its page leaves, as when a window of Arch takes the page into a pane.
    private final class Content: NSView {
        var didLoseView: (() -> Void)?

        override func willRemoveSubview(_ subview: NSView) {
            super.willRemoveSubview(subview)
            guard let didLoseView else { return }
            self.didLoseView = nil
            // The view is still leaving; the window goes once it has.
            DispatchQueue.main.async { didLoseView() }
        }

        // The page fills the window, at the size it was given.
        override func resizeSubviews(withOldSize oldSize: NSSize) {
            subviews.forEach { $0.frame = bounds }
        }
    }
}
