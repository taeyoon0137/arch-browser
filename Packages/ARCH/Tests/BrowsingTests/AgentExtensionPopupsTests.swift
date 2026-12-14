// The popups of the actions agents ran (`AgentExtensionPopups`), with a fake popup page: one that opens after the call stopped waiting still goes to the agent until the expectation's time is up and is reported as late; another extension's popup shows for the user; popups close when their extension is turned off, their tab closes, or their owner ends.
import AppKit
import ARCHEngine
import Combine
import Foundation
import Plugins
import Agent
import Testing
@testable import Browsing

@MainActor
@Suite struct AgentExtensionPopupsTests {
    /// A popup page that only records that it closed.
    final class FakePopupPage: EngineExtensionPopupPage {
        let view = NSView()
        var url: URL? { URL(string: "https://reader.example/popup.html") }
        var title: String { "Reader" }
        var input: (any EngineInput)? { nil }
        private(set) var isClosed = false
        func executeJavaScript(_ script: String, inWorld world: String, completion: @escaping (Result<String?, Error>) -> Void) { completion(.success(nil)) }
        func readableContent(limit: Int, completion: @escaping (Result<EngineReadableContent, Error>) -> Void) {}
        func captureViewport(completion: @escaping (NSImage?) -> Void) { completion(nil) }
        func close() { isClosed = true }
    }

    private let reader = PluginID(rawValue: "org.example.reader")!
    private let other = PluginID(rawValue: "org.example.other")!

    private func makeTab() -> Tab {
        Tab(id: UUID(), webContents: UnloadedWebContents(url: URL(string: "https://example.org"), title: "Article", engine: .webKit, state: nil), spaceID: UUID(), isPinned: false, personaID: UUID())
    }

    private func popup(_ page: FakePopupPage) -> EngineExtensionPopup {
        .popover(NSPopover(), page: page)
    }

    @Test func aPopupThatOpensAfterTheWaitStillGoesToTheAgent() async {
        let popups = AgentExtensionPopups()
        let tab = makeTab()
        let owner = UUID()
        var late: [AgentExtensionPopups.Popup] = []
        popups.popupOpenedLate = { late.append($0) }
        let expectation = popups.expect(ownerID: owner, tab: tab, plugins: [reader])
        #expect(await popups.waitForPopup(expectation, seconds: 0.05)?.id == nil)
        #expect(popups.isExpecting(expectation))

        // Another extension's popup on the tab shows for the user.
        #expect(!popups.claim(popup(FakePopupPage()), of: other, for: tab))
        let page = FakePopupPage()
        #expect(popups.claim(popup(page), of: reader, for: tab))
        #expect(late.map(\.ownerID) == [owner] && popups.popups(of: owner).count == 1 && !popups.isExpecting(expectation))
        // The expectation went with that popup; the next shows for the user.
        #expect(!popups.claim(popup(FakePopupPage()), of: reader, for: tab))
    }

    @Test func aPopupClaimedBeforeTheWaitComesBackAndOneAfterTheTimeShowsForTheUser() async {
        let popups = AgentExtensionPopups()
        let tab = makeTab()
        let owner = UUID()
        let early = popups.expect(ownerID: owner, tab: tab, plugins: [reader])
        #expect(popups.claim(popup(FakePopupPage()), of: reader, for: tab))
        #expect(await popups.waitForPopup(early)?.ownerID == owner)

        var clock = Date()
        popups.now = { clock }
        let expired = popups.expect(ownerID: owner, tab: tab, plugins: [reader])
        clock = clock.addingTimeInterval(TimeInterval(AgentExtensionPopups.expectationSeconds) + 1)
        #expect(!popups.isExpecting(expired))
        #expect(!popups.claim(popup(FakePopupPage()), of: reader, for: tab))
    }

    /// The user's own click on the action, within the agent's time, gets the popup; the agent's expectation of another extension stays.
    @Test func aPopupTheUserOpensShowsForTheUser() async {
        let popups = AgentExtensionPopups()
        let tab = makeTab()
        let owner = UUID()
        let expectation = popups.expect(ownerID: owner, tab: tab, plugins: [reader])
        let others = popups.expect(ownerID: owner, tab: tab, plugins: [other])
        #expect(await popups.waitForPopup(expectation, seconds: 0.05)?.id == nil)
        popups.userWillRunAction(of: [reader], on: tab)
        #expect(!popups.isExpecting(expectation) && popups.isExpecting(others))
        #expect(!popups.claim(popup(FakePopupPage()), of: reader, for: tab) && popups.popups(of: owner).isEmpty)
    }

    @Test func popupsCloseWithTheirExtensionTheirTabAndTheirOwner() {
        let popups = AgentExtensionPopups()
        let tab = makeTab()
        let owner = UUID()
        var closed: [AgentExtensionPopupCloseReason] = []
        popups.popupClosed = { _, reason in closed.append(reason) }
        let enabled = CurrentValueSubject<Bool, Never>(true)
        _ = popups.expect(ownerID: owner, tab: tab, plugins: [reader], isEnabled: enabled.eraseToAnyPublisher())
        let turnedOff = FakePopupPage()
        #expect(popups.claim(popup(turnedOff), of: reader, for: tab))
        enabled.send(false)
        #expect(turnedOff.isClosed && popups.popups(of: owner).isEmpty)

        _ = popups.expect(ownerID: owner, tab: tab, plugins: [reader])
        let closedWithTab = FakePopupPage()
        #expect(popups.claim(popup(closedWithTab), of: reader, for: tab))
        popups.tabDidClose(tab.id)
        #expect(closedWithTab.isClosed && popups.popups(of: owner).isEmpty)

        _ = popups.expect(ownerID: owner, tab: tab, plugins: [reader])
        let ended = FakePopupPage()
        #expect(popups.claim(popup(ended), of: reader, for: tab))
        let waiting = popups.expect(ownerID: owner, tab: tab, plugins: [other])
        popups.end(owner: owner)
        #expect(ended.isClosed && popups.popups(of: owner).isEmpty && !popups.isExpecting(waiting))
        // The owner's end tells it nothing; the extension and the tab do.
        #expect(closed == [.extensionOff, .tabClosed])
        #expect(!popups.claim(popup(FakePopupPage()), of: other, for: tab))
    }
}
