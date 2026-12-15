import AppKit
@testable import Browsing
import Foundation
import Testing

@MainActor @Suite struct ScreenTimePageTests {
    @Test func reportsOnlyWebAddressesWithoutCredentials() {
        #expect(ScreenTimePage(url: URL(string: "https://user:secret@example.com/a?b=1"), recordsUsage: true).reportedURL == URL(string: "https://example.com/a?b=1"))
        #expect(ScreenTimePage(url: URL(string: "HTTP://example.com"), recordsUsage: true).reportedURL == URL(string: "HTTP://example.com"))
        for address in ["about:blank", "file:///tmp/a.html", "arch://settings", "data:text/html,hi", "https:///path"] {
            #expect(ScreenTimePage(url: URL(string: address), recordsUsage: true).reportedURL == nil, "\(address)")
        }
        #expect(ScreenTimePage(url: nil, recordsUsage: true).reportedURL == nil)
    }

    @Test func privatePagesRecordNoUsage() {
        let controller = ScreenTimePageController()
        controller.update(ScreenTimePage(url: URL(string: "https://example.com"), recordsUsage: false))
        #expect(controller.controller.suppressUsageRecording)
        #expect(controller.controller.url == URL(string: "https://example.com"))
        controller.update(ScreenTimePage(url: URL(string: "https://example.org"), recordsUsage: true))
        #expect(!controller.controller.suppressUsageRecording)
        #expect(controller.controller.url == URL(string: "https://example.org"))
    }

    @Test func screenTimeViewStaysOverThePageAndLetsClicksThrough() throws {
        let container = WebContentsHostView.ContainerView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let first = NSView(), second = NSView()
        container.setContentView(first)
        container.setScreenTimePage(ScreenTimePage(url: URL(string: "https://example.com"), recordsUsage: true), onBlock: nil)
        let cover = try #require(container.screenTime?.view)
        #expect(container.subviews.last === cover)
        #expect(cover.frame == container.bounds)

        // Another page, as when the pane shows another tab or the tab switches engines, goes under the view, which stays.
        container.setContentView(second)
        #expect(container.subviews.count == 2)
        #expect(container.subviews.first === second)
        #expect(container.subviews.last === cover)
        #expect(container.hitTest(NSPoint(x: 100, y: 100)) === second)

        // The page that waits under the shown one goes below both.
        let standby = NSView()
        container.setStandbyView(standby)
        #expect(container.subviews == [standby, second, cover])

        container.setScreenTimePage(nil, onBlock: nil)
        #expect(container.screenTime == nil)
        #expect(cover.superview == nil)
        #expect(container.subviews == [standby, second])
    }
}
