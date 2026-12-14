// The window that holds an agent tab's page that no window shows, for trusted input: it is never ordered in, takes no focus, appears in no window list, and lets the page go once another view takes it or the page retires.
import AppKit
import Testing
@testable import Browsing

@MainActor @Suite struct AgentInputWindowTests {
    @Test func aPageThatNoWindowShowsGoesIntoAWindowThatIsNeverOrderedIn() async throws {
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        AgentInputWindows.host(page)
        let window = try #require(page.window)
        #expect(AgentInputWindows.hosts(page) && !window.isVisible && !window.canBecomeKey && window.isExcludedFromWindowsMenu)
        #expect(window.collectionBehavior.contains(.ignoresCycle) && window.contentLayoutRect.size == NSSize(width: 800, height: 600))
        // A pane that takes the page lets the window go.
        let pane = NSView(frame: .zero)
        pane.addSubview(page)
        for _ in 0..<20 where AgentInputWindows.hosts(page) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!AgentInputWindows.hosts(page) && page.superview === pane)
        // A page another view holds stays there; a retired page leaves its window.
        AgentInputWindows.host(page)
        #expect(!AgentInputWindows.hosts(page))
        page.removeFromSuperview()
        AgentInputWindows.host(page)
        AgentInputWindows.release(page)
        #expect(page.window == nil && !AgentInputWindows.hosts(page))
    }
}
