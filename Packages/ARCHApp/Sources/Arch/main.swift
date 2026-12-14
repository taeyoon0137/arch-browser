import AppKit
import ARCHEngineWebKit
import CEFBridge

/// A quit from ⌘Q, the menu, or the last window closing first asks on Arch's card, in a panel of its own, when it stops downloads or a terminal program, and saves the session, while every sheet and prompt stays as it was, so Cancel changes nothing (`AppDelegate.requestQuit`). Once the user agrees, the windows' sheets end with Cancel (`ARCHCEFApplication.endsSheetsAtTerminate`) and AppKit quits: `AppDelegate.applicationShouldTerminate` answers every tab's prompt, so that each engine callback has its answer before the engines shut down at `NSApplicationWillTerminateNotification`, and ends Arch's other window cards without an answer. Another quit while the question shows or the quit finishes does nothing.
final class ArchApplication: ARCHCEFApplication {
    override func terminate(_ sender: Any?) {
        // Inside CEF's work, as for ⌘Q in a Chromium page, the bridge runs the quit again once that work has returned, and the question waits for that.
        guard !ARCHCEFRuntime.isRunningWork else { return super.terminate(sender) }
        guard let appDelegate = delegate as? AppDelegate else { return super.terminate(sender) }
        appDelegate.requestQuit { [weak self] in
            self?.terminateAfterAgreement(sender)
        }
    }

    @objc private func terminateAfterAgreement(_ sender: Any?) {
        // The bridge would run the quit again through `terminate`, which now does nothing, so the agreed quit waits for CEF's work itself.
        guard !ARCHCEFRuntime.isRunningWork else { return perform(#selector(terminateAfterAgreement(_:)), with: sender, afterDelay: 0) }
        super.terminate(sender)
        // AppKit returns when the app does not quit, and while it waits for the agent sessions to end.
        (delegate as? AppDelegate)?.quitDidReturn()
    }

    /// A key down of a WebKit page's trusted input that WebKit hands back unhandled goes no further, once its editing command ran in the page's web view: AppKit would offer it to the event monitors and the menus and send it to the key window, whichever window and view are key by then.
    override func sendEvent(_ event: NSEvent) {
        guard !WebKitEngine.endTrustedInputKey(event) else { return }
        super.sendEvent(event)
    }
}

// CEF requires its NSApplication subclass, so create it before anything else touches NSApp.
let application = ArchApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.setActivationPolicy(.regular)
application.run()
