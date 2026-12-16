// Offers a browser window's selected page to the user's other devices through Handoff. AppKit makes a responder's activity current while its window is main, and the system's own Handoff switch decides whether the activity reaches other devices.
import AppKit

/// The Handoff activity of one browser window: a web browsing activity (`NSUserActivityTypeBrowsingWeb`) for the selected tab's page, set as the window's `userActivity`, or none.
@MainActor final class HandoffActivity {
    private weak var window: NSWindow?
    private(set) var activity: NSUserActivity?

    init(window: NSWindow) {
        self.window = window
    }

    /// The address Handoff offers for a window's page: an http or https page with a host in a regular window that no internal page covers, without the user name and password it may carry, as Screen Time gets it (`PageRequestState.reportedURL`). A private window, an internal page, a file, another address, or no page offers nothing.
    nonisolated static func webpageURL(for url: URL?, isPrivate: Bool, showsInternalPage: Bool) -> URL? {
        guard !isPrivate, !showsInternalPage, let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url.withoutCredentials
    }

    /// Offers `url` with `title`, or withdraws the activity for nil. A new address replaces the activity, so that no device continues the page from before; a new title updates it in place.
    func update(url: URL?, title: String?) {
        guard let window else { return }
        guard let url else { return invalidate() }
        if let activity, activity.webpageURL == url {
            if activity.title != title { activity.title = title }
            return
        }
        invalidate()
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = url
        activity.title = title
        self.activity = activity
        window.userActivity = activity
        if window.isMainWindow { activity.becomeCurrent() }
    }

    /// Withdraws the activity, as when the window closes or its page stops qualifying.
    func invalidate() {
        guard let activity else { return }
        if window?.userActivity === activity { window?.userActivity = nil }
        activity.invalidate()
        self.activity = nil
    }
}
