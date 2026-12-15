// Which tabs the sidebar's media cards show in a window (`BrowserWindowModel.backgroundMediaTab`). Engines are stand-ins and no page plays sound.
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct SidebarMediaTests {
    private func withSession(_ check: (BrowserSession, BrowserWindowModel, Space) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchSidebarMedia-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine(kind: .chromium))
        registry.register(SessionTestEngine(kind: .webKit))
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        defer { for window in session.windows { session.windowWillClose(window) } }
        let space = try #require(session.spaces.first)
        let window = session.makeWindow(from: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true), kind: .main)
        try check(session, window, space)
    }

    private func makeTab(in session: BrowserSession, space: Space, playing: Bool) -> Tab {
        let url = URL(string: "https://example.org/\(UUID())")!
        let tab = session.openTab(url: url, in: space.id, select: false, engine: .chromium)
        let page = PageStub(engine: .chromium, url: url)
        page.mediaPlaybackState = playing ? .playing : .none
        tab.replaceWebContents(with: page)
        tab.webContents(page, didCommitDocumentAt: url)
        return tab
    }

    @Test func aPlayingTabTheWindowDoesNotShowHasACard() throws {
        try withSession { session, window, space in
            let music = makeTab(in: session, space: space, playing: true)
            let other = makeTab(in: session, space: space, playing: false)
            window.selectTab(music.id)
            #expect(window.backgroundMediaTab(music.id) == nil)
            window.selectTab(other.id)
            #expect(window.backgroundMediaTab(music.id) === music)
            #expect(window.backgroundMediaTab(other.id) == nil)
        }
    }

    @Test func theCardStaysAfterSwitchingSpaceOrPersona() throws {
        try withSession { session, window, space in
            let music = makeTab(in: session, space: space, playing: true)
            let other = makeTab(in: session, space: space, playing: false)
            window.selectTab(other.id)
            let sameSpace = session.makeSpace(in: space.resolvedPersonaID)
            window.switchToSpace(sameSpace.id)
            #expect(window.backgroundMediaTab(music.id) === music)
            let work = session.addPersona(named: "Work")
            let workSpace = try #require(session.spaces.first { $0.resolvedPersonaID == work.id })
            window.switchToSpace(workSpace.id)
            #expect(window.personaID == work.id)
            #expect(window.backgroundMediaTab(music.id) === music)
            // Returning to the tab takes the window to its Persona and space, and the card leaves.
            window.selectTab(music.id)
            #expect(window.currentSpaceID == space.id && window.personaID == space.resolvedPersonaID)
            #expect(window.backgroundMediaTab(music.id) == nil)
        }
    }

    @Test func aTabWithoutMediaOrInAPrivateWindowHasNoCard() throws {
        try withSession { session, window, space in
            let music = makeTab(in: session, space: space, playing: true)
            let other = makeTab(in: session, space: space, playing: false)
            window.selectTab(other.id)
            let privateWindow = session.makePrivateWindow()
            #expect(privateWindow.backgroundMediaTab(music.id) == nil)
            (music.webContents as? PageStub)?.mediaPlaybackState = .none
            #expect(window.backgroundMediaTab(music.id) == nil)
        }
    }
}
