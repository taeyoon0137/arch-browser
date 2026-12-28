// The onboarding window, which the app shell shows at a new profile's first launch and from Help ▸ Welcome to Arch.
import AppKit
import Browsing
import SwiftUI

/// Owns onboarding's window while it shows. The window rides on the last main window as its child: it stays in front of that window, moves with it, and leaves with it; when that window closes first, onboarding stays on its own. Closing the window ends onboarding as Skip Setup does. A model whose window closed while a copy to the other Personas waited for its Web Store review or ran is kept until the copy finishes.
@MainActor public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let session: BrowserSession
    private let actions: OnboardingActions
    private let introduction = OnboardingIntroduction()
    private var window: NSWindow?
    private var model: OnboardingModel?
    /// Models of closed windows whose copies have not finished.
    private var finishingModels: [OnboardingModel] = []
    /// Watches the browser window that onboarding's window rides on, whose closing lets onboarding go on alone.
    private var parentCloseObserver: NSObjectProtocol?

    public init(session: BrowserSession, actions: OnboardingActions) {
        self.session = session
        self.actions = actions
    }

    /// Shows onboarding from its first step, or brings its window forward while it shows.
    public func show(introducing: Bool = false) {
        if let window {
            introduction.finish()
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = OnboardingModel(session: session, actions: actions)
        let main = session.lastMainWindow?.nsWindow.flatMap { $0.isVisible ? $0 : nil }
        let size = main?.frame.size ?? OnboardingMetrics.standaloneSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        // As the browser windows do: the content reaches under a clear title bar, the traffic lights float over the page, and the title shows only in the Window menu.
        window.title = localized("Welcome to Arch")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: OnboardingView(model: model, introduction: introduction, window: { [weak window] in window }, finish: { [weak self] in self?.end() }))
        // The view fills the card container that holds it, as a browser window's view does, so the hosting controller sets no size of its own on the window.
        host.sizingOptions = []
        // Cards over the window, as the import's summary, need a layer of their own above the SwiftUI content.
        window.contentViewController = WindowCardContainerController(content: host)
        // The full-size content view takes the whole frame, title bar included.
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        window.delegate = self
        self.window = window
        self.model = model
        if let main {
            window.setFrame(main.frame, display: false)
            // A child window stays in front of the browser window and moves with it, so a click on the browser window never hides onboarding behind it.
            main.addChildWindow(window, ordered: .above)
            parentCloseObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: main, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.detachFromParent() }
            }
        } else {
            window.center()
        }
        if introducing { introduction.begin(in: window) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Lets onboarding's window stand alone, as when its browser window closes or onboarding ends.
    private func detachFromParent() {
        introduction.finish()
        if let parentCloseObserver { NotificationCenter.default.removeObserver(parentCloseObserver) }
        parentCloseObserver = nil
        guard let window, let parent = window.parent else { return }
        parent.removeChildWindow(window)
    }

    /// Ends onboarding: closes the window and lets the app shell open the agent panel.
    private func end() {
        guard let window else { return }
        detachFromParent()
        self.window = nil
        window.delegate = nil
        window.close()
        releaseModel()
        actions.didFinish()
    }

    public func windowWillClose(_ notification: Notification) {
        guard window != nil else { return }
        detachFromParent()
        window = nil
        releaseModel()
        actions.didFinish()
    }

    /// Lets the model go with its window, or keeps it until its copies finish.
    private func releaseModel() {
        guard let model else { return }
        self.model = nil
        guard model.hasCopyWork else { return }
        finishingModels.append(model)
        model.onCopiesDone = { [weak self, weak model] in
            self?.finishingModels.removeAll { $0 === model }
        }
    }
}
