// Screen Time for a shown page: the system hears which site the page shows and covers the page when a limit blocks the site (docs/features.md, Platform integration).
import AppKit
import ScreenTime

/// What Screen Time hears about the page a host shows: its address, and whether the time on it counts. A private window's page counts no time, but Screen Time still covers it when a limit blocks its site.
struct ScreenTimePage: Equatable {
    var url: URL?
    var recordsUsage: Bool

    init(url: URL?, recordsUsage: Bool) {
        self.url = url
        self.recordsUsage = recordsUsage
    }

    @MainActor init(tab: Tab) {
        self.init(url: tab.url, recordsUsage: !tab.isPrivate)
    }

    /// The address Screen Time gets: a web page's, without the user name and password it may carry, or nil for an internal page, a file, or a blank page, which no website limit names.
    var reportedURL: URL? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url.withoutCredentials
    }
}

/// The system's controller for one host's page. Its view lies over the page and lets clicks through to it, and shows the system's cover while Screen Time blocks the page's site, when `onBlock` runs so that the page's media stops under the cover.
@MainActor final class ScreenTimePageController {
    let controller = STWebpageController()
    var onBlock: (() -> Void)?
    private var blockObservation: NSKeyValueObservation?

    var view: NSView { controller.view }

    init() {
        blockObservation = controller.observe(\.urlIsBlocked, options: [.new]) { [weak self] controller, _ in
            guard controller.urlIsBlocked else { return }
            Task { @MainActor in self?.onBlock?() }
        }
    }

    func update(_ page: ScreenTimePage) {
        // The recording choice comes first, so that a private page's address is never recorded.
        let suppresses = !page.recordsUsage
        if controller.suppressUsageRecording != suppresses { controller.suppressUsageRecording = suppresses }
        let url = page.reportedURL
        if controller.url != url { controller.url = url }
    }
}
