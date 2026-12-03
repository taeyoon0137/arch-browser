// The palette's open tab rows (`BrowserWindowModel.paletteTabs(matching:)`): a tab whose address or title the text begins leads the rows, above the primary row, in any space of the window's Persona; other matches follow it; choosing a row selects the tab in its space; and the Pinned Tabs of the sidebar's top grid, open or not, match by the same rules and open as a click on their tile does.
import ARCHEngine
@testable import Browsing
import Foundation
import Testing

@MainActor @Suite(.serialized) struct PaletteTabMatchTests {
    private func withSession(_ check: (BrowserSession, BrowserWindowModel, Space) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchPaletteTabs-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = try #require(session.spaces.first)
        let window = BrowserWindowModel(session: session, record: .init(id: UUID(), frame: nil, currentSpaceID: space.id,
                                                                        selectedTabID: nil, isSidebarVisible: true), kind: .main)
        try check(session, window, space)
    }

    private func tab(_ session: BrowserSession, _ address: String, title: String, in space: Space) -> Tab {
        let tab = session.openTab(url: URL(string: address)!, in: space.id, select: false)
        tab.customTitle = title
        return tab
    }

    @Test func theTextBeginsAnAddressWithoutItsSchemeAndWwwOrATitle() {
        let url = URL(string: "https://www.github.com/arch/issues")!
        for query in ["git", "github.com/arch", "www.github", "https://github.com", "http://www.github.com/arch/issues", "pull"] {
            #expect(BrowserWindowModel.textBegins(tabTitle: "pull requests", url: url, query: query), "\(query)")
        }
        for query in ["hub", "issues", "www.", "https://", "requests", "gitlab"] {
            #expect(!BrowserWindowModel.textBegins(tabTitle: "pull requests", url: url, query: query), "\(query)")
        }
    }

    @Test func tabsTheTextBeginsLeadInEverySpaceOfThePersona() throws {
        try withSession { session, window, space in
            let other = session.makeSpace(in: space.resolvedPersonaID)
            let mail = tab(session, "https://mail.example.org/inbox", title: "Inbox", in: space)
            let docs = tab(session, "https://docs.example.org/", title: "Mail merge guide", in: other)
            let blog = tab(session, "https://blog.example.org/mail", title: "Notes", in: space)
            let work = session.addPersona(named: "Work")
            let foreign = tab(session, "https://mail.example.org/", title: "Inbox", in: try #require(session.spaces.first { $0.resolvedPersonaID == work.id }))
            docs.lastActivatedAt = Date(timeIntervalSinceNow: 10)

            let matches = window.paletteTabs(matching: " Mail ")
            // The other space's tab, selected last, comes first; the tab that only contains the text follows the primary row; another Persona's tab never shows.
            #expect(matches.leading.map(\.id) == [docs.id, mail.id])
            #expect(matches.others.map(\.id) == [blog.id])
            #expect(![matches.leading, matches.others].joined().contains { $0.id == foreign.id })

            // The selected tab is not offered, and empty text offers none.
            window.selectTab(mail.id)
            #expect(window.paletteTabs(matching: "mail").leading.map(\.id) == [docs.id])
            #expect(window.paletteTabs(matching: "").leading.isEmpty)
        }
    }

    @Test func theSelectedTabsOwnAddressLeadsWithNoTab() throws {
        try withSession { session, window, space in
            let current = tab(session, "https://example.org/a", title: "A", in: space)
            let duplicate = tab(session, "https://example.org/a", title: "Copy", in: space)
            window.selectTab(current.id)
            // ⌘L starts with the selected tab's address, which Return loads again in that tab.
            let unchanged = window.paletteTabs(matching: "https://example.org/a")
            #expect(unchanged.leading.isEmpty && unchanged.others.map(\.id) == [duplicate.id])
            #expect(window.paletteTabs(matching: "example.org/a").leading.map(\.id) == [duplicate.id])
        }
    }

    @Test func choosingATabInAnotherSpaceSelectsItThere() throws {
        try withSession { session, window, space in
            let other = session.makeSpace(in: space.resolvedPersonaID)
            let here = tab(session, "https://example.org/", title: "Here", in: space)
            let there = tab(session, "https://news.example.com/", title: "News", in: other)
            window.selectTab(here.id)
            window.showCommandPalette(.newTab)
            let row = try #require(window.paletteTabs(matching: "news").leading.first)
            #expect(row.id == there.id)
            window.selectTab(row.id)
            #expect(window.selectedTabID == there.id && window.currentSpaceID == other.id)
            #expect(window.commandPaletteMode == nil)
            #expect(session.allTabs.filter { $0.url?.host == "news.example.com" }.count == 1)
        }
    }

    @Test func pinnedTabsMatchOpenOrNotAndOpenAsTheirTileDoes() throws {
        try withSession { session, window, space in
            let here = tab(session, "https://example.org/", title: "Here", in: space)
            window.selectTab(here.id)
            let work = session.addPersona(named: "Work")
            #expect(session.addFavorites([Favorite(url: URL(string: "https://www.github.com/arch")!, title: "GitHub"),
                                          Favorite(url: URL(string: "https://notes.example.net/")!, title: "Git notes")], in: space.resolvedPersonaID) == 2)
            #expect(session.addFavorites([Favorite(url: URL(string: "https://github.com/")!, title: "GitHub")], in: work.id) == 1)
            let github = try #require(session.favorites.first { $0.title == "GitHub" && $0.resolvedPersonaID == space.resolvedPersonaID })
            let mail = tab(session, "https://mail.example.org/", title: "Mail", in: space)
            session.addFavorite(mail)
            let mailFavorite = try #require(session.favorites.first { $0.title == "Mail" })
            let blog = tab(session, "https://blog.example.org/git", title: "Blog", in: space)

            // A Pinned Tab not open yet leads by its address or title; another Persona's never shows; one that only contains the text follows.
            let matches = window.paletteTabs(matching: "git")
            #expect(Set(matches.leading.map(\.id)) == [github.id, try #require(session.favorites.first { $0.title == "Git notes" }).id])
            #expect(matches.others.map(\.id) == [blog.id])
            // A Pinned Tab's open tab shows once, as its Pinned Tab.
            #expect(window.paletteTabs(matching: "mail").leading.map(\.id) == [mailFavorite.id])

            // Choosing it opens its tab and selects it, as a click on its tile does.
            #expect(!session.hasTab(github))
            window.openFavorite(github)
            let opened = try #require(session.favoriteTabs[github.id])
            #expect(window.selectedTabID == opened.id)
            // The selected Pinned Tab is not offered.
            #expect(!window.paletteTabs(matching: "github").leading.contains { $0.id == github.id })
        }
    }

    @Test func aPrivateWindowOffersNoPinnedTab() throws {
        try withSession { session, _, space in
            _ = session.addFavorites([Favorite(url: URL(string: "https://github.com/")!, title: "GitHub")], in: space.resolvedPersonaID)
            let window = BrowserWindowModel(session: session, record: .init(id: UUID(), frame: nil, currentSpaceID: space.id, selectedTabID: nil, isSidebarVisible: true),
                                            kind: .main, privateSessionID: UUID())
            #expect(window.isPrivate && window.paletteTabs(matching: "git").leading.isEmpty)
        }
    }
}
