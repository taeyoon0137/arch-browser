// A change in the selected tab, such as its title or loading progress, reaches the views that read it through `SelectedTabRelay` and leaves the window model, which nearly every view of the window observes, unchanged. Selecting another tab moves the relay to it. A session on a test engine supplies the tabs.
import ARCHEngine
import Combine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct SelectedTabRelayTests {
    @Test func aChangeInTheSelectedTabReachesOnlyTheRelay() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let window = BrowserWindowModel(session: session, record: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        func page(_ title: String) -> Tab {
            session.adopt(UnloadedWebContents(url: URL(string: "https://example.com/\(title)")!, title: title, engine: .webKit, state: nil),
                          spaceID: space.id, personaID: space.resolvedPersonaID, pinned: false, select: false)
        }
        let first = page("first"), second = page("second")
        window.selectTab(first.id)

        var windowChanges = 0, relayChanges = 0
        let observers = [window.objectWillChange.sink { windowChanges += 1 }, window.selectedTabChanges.objectWillChange.sink { relayChanges += 1 }]
        first.customTitle = "Renamed"
        #expect(relayChanges == 1 && windowChanges == 0)

        window.selectTab(second.id)
        relayChanges = 0
        first.customTitle = "Again"
        #expect(relayChanges == 0)
        second.customTitle = "Second"
        #expect(relayChanges == 1)
        _ = observers
    }
}
