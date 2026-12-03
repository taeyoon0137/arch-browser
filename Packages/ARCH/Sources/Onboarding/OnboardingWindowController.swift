// The onboarding window, which the app shell shows at a new profile's first launch and from Help ▸ Welcome to Arch.
import AppKit
import Browsing
import SwiftUI

/// Owns onboarding's window while it shows. Closing the window ends onboarding as Skip Setup does. A model whose window closed while a copy to the other Personas waited for its Web Store review or ran is kept until the copy finishes.
@MainActor public final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let session: BrowserSession
    private let actions: OnboardingActions
    private var window: NSWindow?
    private var model: OnboardingModel?
    /// Models of closed windows whose copies have not finished.
    private var finishingModels: [OnboardingModel] = []

    public init(session: BrowserSession, actions: OnboardingActions) {
        self.session = session
        self.actions = actions
    }

    /// Shows onboarding from its first step, or brings its window forward while it shows.
    public func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model = OnboardingModel(session: session, actions: actions)
        let size = OnboardingMetrics.size
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        // As the browser windows do: the content reaches under a clear title bar, the traffic lights float over the rail, and the title shows only in the Window menu.
        window.title = localized("Welcome to Arch")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        let host = NSHostingController(rootView: OnboardingView(model: model, window: { [weak window] in window }, finish: { [weak self] in self?.end() }))
        // The view fills whatever the window gives it, so the hosting controller does not size the window's content rect to it, which would leave the title bar's height below the view.
        host.sizingOptions = []
        window.contentViewController = host
        // The full-size content view takes the whole frame, title bar included.
        window.setFrame(NSRect(origin: window.frame.origin, size: size), display: false)
        window.delegate = self
        self.window = window
        self.model = model
        if let main = session.lastMainWindow?.nsWindow {
            let frame = main.frame
            window.setFrameOrigin(NSPoint(x: frame.midX - window.frame.width / 2, y: frame.midY - window.frame.height / 2))
        } else {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Ends onboarding: closes the window and lets the app shell open the agent panel.
    private func end() {
        guard let window else { return }
        self.window = nil
        window.delegate = nil
        window.close()
        releaseModel()
        actions.didFinish()
    }

    public func windowWillClose(_ notification: Notification) {
        guard window != nil else { return }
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
