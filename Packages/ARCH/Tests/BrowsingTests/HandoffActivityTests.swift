// Which page a browser window offers through Handoff, and the window's activity as its page changes.
import AppKit
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct HandoffActivityTests {
    private func offered(_ address: String?, isPrivate: Bool = false, showsInternalPage: Bool = false) -> URL? {
        HandoffActivity.webpageURL(for: address.flatMap(URL.init(string:)), isPrivate: isPrivate, showsInternalPage: showsInternalPage)
    }

    @Test func aWebPageIsOffered() {
        #expect(offered("https://example.org/a?b=c")?.absoluteString == "https://example.org/a?b=c")
        #expect(offered("http://example.org")?.absoluteString == "http://example.org")
        #expect(offered("HTTPS://example.org")?.absoluteString == "HTTPS://example.org")
    }

    @Test func aPageIsOfferedWithoutItsUserNameAndPassword() {
        #expect(offered("https://someone:secret@example.org/a?b=c")?.absoluteString == "https://example.org/a?b=c")
        #expect(offered("https://someone@example.org/")?.absoluteString == "https://example.org/")
    }

    @Test func aPrivateWindowOffersNothing() {
        #expect(offered("https://example.org", isPrivate: true) == nil)
    }

    @Test func anInternalPageOffersNothing() {
        #expect(offered("https://example.org", showsInternalPage: true) == nil)
        #expect(offered("flags://") == nil)
    }

    @Test func otherAddressesOfferNothing() {
        #expect(offered(nil) == nil)
        #expect(offered("file:///Users/someone/page.html") == nil)
        #expect(offered("about:blank") == nil)
        #expect(offered("data:text/html,hello") == nil)
        #expect(offered("webkit-extension://abcdef/options.html") == nil)
        #expect(offered("https:///path") == nil)
    }

    @Test func theWindowsActivityFollowsItsPage() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let handoff = HandoffActivity(window: window)
        let first = try #require(URL(string: "https://example.org/one"))
        handoff.update(url: first, title: "One")
        let activity = try #require(window.userActivity)
        #expect(activity.activityType == NSUserActivityTypeBrowsingWeb)
        #expect(activity.webpageURL == first)
        #expect(activity.title == "One")

        handoff.update(url: first, title: "One, renamed")
        #expect(window.userActivity === activity)
        #expect(activity.title == "One, renamed")

        let second = try #require(URL(string: "https://example.org/two"))
        handoff.update(url: second, title: "Two")
        #expect(window.userActivity !== activity)
        #expect(window.userActivity?.webpageURL == second)

        handoff.update(url: nil, title: nil)
        #expect(window.userActivity == nil)
        #expect(handoff.activity == nil)
    }
}
