// The tab builds the page context menu in the composition, order, titles, and symbols of WebKit's own menu, the same on both engines: spelling suggestions, Ignore and Learn Spelling, the link's items, the image's items with the engine's Copy Image, Look Up and Translate, Search with and Ask About Selection, editing or Copy and Copy Link with Highlight, the field's text submenus, Share…, and Speech outside a field, separated by lines; Back and Forward when the page can go that way and Reload only when nothing else applies. The engine's own items take the tab's titles, and macOS's text items keep theirs. The preview panel places the same items in the same sections, without the tab's own. The tests hand the tab and the preview the items an adapter would (`ContextMenuParityTests` checks that both adapters hand the same ones) and open no menu.
import AppKit
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct PageContextMenuTests {
    private func tab(_ engine: EngineKind = .webKit) -> (Tab, PageStub) {
        let page = PageStub(engine: engine, url: URL(string: "https://example.com/page#top"))
        return (Tab(id: UUID(), webContents: page, spaceID: nil, isPinned: false, personaID: UUID()), page)
    }

    /// The menu an adapter hands the tab for `element`: the engine's own items, titled by their WebCore tags as WebKit's are, then macOS's text items.
    private func handedMenu(_ engineItems: [NSUserInterfaceItemIdentifier], for element: EngineContextMenuElement) -> NSMenu {
        let menu = NSMenu()
        for (index, identifier) in engineItems.enumerated() {
            let item = NSMenuItem(title: "\(index)", action: #selector(NSText.copy(_:)), keyEquivalent: "")
            item.identifier = identifier
            menu.addItem(item)
        }
        EngineTextMenuItems.items(for: element, pageView: NSTextView(), anchor: NSView(), at: .zero, panels: .init()).forEach(menu.addItem)
        return menu
    }

    private func titles(_ menu: NSMenu) -> [String] {
        menu.items.map { $0.isSeparatorItem ? "—" : $0.title }
    }

    private func shareTitle(_ menu: NSMenu) throws -> String {
        try #require(menu.items.first { $0.identifier == EngineContextMenuItem.share }).title
    }

    private func perform(_ menu: NSMenu, _ title: String) throws {
        let item = try #require(menu.items.first { $0.title == title })
        _ = (item.target as AnyObject).perform(try #require(item.action), with: item)
    }

    /// Translate “…”, where macOS offers it.
    private func translate(_ quoted: String) -> [String] {
        if #available(macOS 14.4, *) { return ["Translate \(quoted)"] }
        return []
    }

    private let search = "Search with \(SearchEngine.current.title)"
    nonisolated private static let engines: [EngineKind] = [.webKit, .chromium]
    private static let fieldItems = [EngineContextMenuItem.cut, EngineContextMenuItem.copy, EngineContextMenuItem.paste, EngineContextMenuItem.selectAll]

    @Test(arguments: engines)
    func aMisspelledWordInAFieldGetsWebKitsOrder(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        tab.searchInNewTab = { _ in }
        let element = EngineContextMenuElement(selectedText: "mispeled", isEditable: true, isInMainFrame: true)
        let menu = handedMenu([EngineContextMenuItem.spellingSuggestion, EngineContextMenuItem.ignoreSpelling, EngineContextMenuItem.learnSpelling] + Self.fieldItems, for: element)
        let share = try shareTitle(menu)
        tab.webContents(page, willShowContextMenuFor: element, menu: menu)
        #expect(titles(menu) == ["0", "—", "Ignore Spelling", "Learn Spelling", "—", "Look Up “mispeled”"] + translate("“mispeled”") + ["—", search, "—",
                                 "Cut", "Copy", "Paste", "Select All", "—", "Spelling and Grammar", "Substitutions", "Transformations", "Speech", "—", share])
        #expect(!menu.autoenablesItems)
    }

    /// In a field, as in a message being written, WebKit puts a link's items before the selection's.
    @Test(arguments: engines)
    func aLinkInAFieldComesBeforeTheSelectionsItems(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        tab.searchInNewTab = { _ in }
        let element = EngineContextMenuElement(linkURL: URL(string: "https://example.com/next"), selectedText: "Next page", isEditable: true)
        let menu = handedMenu(Self.fieldItems, for: element)
        let share = try shareTitle(menu)
        tab.webContents(page, willShowContextMenuFor: element, menu: menu)
        #expect(titles(menu) == ["Open Link", "Open Link in New Tab", "Download Linked File", "Copy Link", "—", "Look Up “Next page”"] + translate("“Next page”")
                                 + ["—", search, "—", "Cut", "Copy", "Paste", "Select All", "—", "Spelling and Grammar", "Substitutions", "Transformations", "Speech", "—", share])
    }

    /// An empty field: WebKit's editing items and the submenus that need no selection, without Share….
    @Test(arguments: engines)
    func anEmptyField(engine: EngineKind) {
        let (tab, page) = tab(engine)
        let element = EngineContextMenuElement(isEditable: true)
        let menu = handedMenu(Self.fieldItems, for: element)
        tab.webContents(page, willShowContextMenuFor: element, menu: menu)
        #expect(titles(menu) == ["Cut", "Copy", "Paste", "Select All", "—", "Spelling and Grammar", "Substitutions", "Speech"])
    }

    @Test func thePreviewPlacesTheHandedItemsAsTheTabDoesWithoutTheTabsOwn() throws {
        let contents = UnloadedWebContents(url: URL(string: "https://example.com/"), title: "", engine: .webKit, state: nil)
        let preview = PagePreview(webContents: contents, personaID: UUID(), requestedEngine: contents.engineKind, openedURL: URL(string: "https://example.com/")!)
        let element = EngineContextMenuElement(selectedText: "mispeled", isEditable: true)
        let menu = handedMenu([EngineContextMenuItem.spellingSuggestion, EngineContextMenuItem.ignoreSpelling, EngineContextMenuItem.learnSpelling] + Self.fieldItems, for: element)
        let share = try shareTitle(menu)
        preview.webContents(contents, willShowContextMenuFor: element, menu: menu)
        #expect(titles(menu) == ["0", "—", "Ignore Spelling", "Learn Spelling", "—", "Look Up “mispeled”"] + translate("“mispeled”") + ["—",
                                 "Cut", "Copy", "Paste", "Select All", "—", "Spelling and Grammar", "Substitutions", "Transformations", "Speech", "—", share])
        #expect(!menu.autoenablesItems)
        // A selection outside a field ends with Share… and Speech in sections of their own, as in the tab.
        let text = EngineContextMenuElement(selectedText: "quick brown fox", isInMainFrame: true)
        let textMenu = handedMenu([EngineContextMenuItem.copy], for: text)
        preview.webContents(contents, willShowContextMenuFor: text, menu: textMenu)
        #expect(titles(textMenu) == ["Look Up “quick brown fox”"] + translate("“quick brown fox”") + ["—", "Copy", "—", share, "—", "Speech"])
        // A link shows only Share…, and the page background nothing, since the link's items, Back, Forward, and Reload belong to a tab.
        let link = EngineContextMenuElement(linkURL: URL(string: "https://example.com/next"), selectedText: "Next page")
        let linkMenu = handedMenu([], for: link)
        preview.webContents(contents, willShowContextMenuFor: link, menu: linkMenu)
        #expect(titles(linkMenu) == [share])
        let background = handedMenu([], for: EngineContextMenuElement())
        preview.webContents(contents, willShowContextMenuFor: EngineContextMenuElement(), menu: background)
        #expect(background.items.isEmpty)
    }

    /// WebKit's selected text menu: Look Up and Translate / Search with / Copy and Copy Link with Highlight / Share… / Speech.
    @Test(arguments: engines)
    func aSelectionOutsideAFieldGetsWebKitsSections(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        tab.searchInNewTab = { _ in }
        let element = EngineContextMenuElement(selectedText: "quick brown fox", isInMainFrame: true)
        let menu = handedMenu([EngineContextMenuItem.copy], for: element)
        let share = try shareTitle(menu)
        tab.webContents(page, willShowContextMenuFor: element, menu: menu)
        #expect(titles(menu) == ["Look Up “quick brown fox”"] + translate("“quick brown fox”")
                                 + ["—", search, "—", "Copy", "Copy Link with Highlight", "—", share, "—", "Speech"])
        // A selection in a frame inside the page gets no link with highlight, since the page's address would not find it.
        let framed = EngineContextMenuElement(selectedText: "quick brown fox")
        let framedMenu = handedMenu([EngineContextMenuItem.copy], for: framed)
        tab.webContents(page, willShowContextMenuFor: framed, menu: framedMenu)
        #expect(!titles(framedMenu).contains("Copy Link with Highlight"))
    }

    @Test func aLinkWithHighlightQuotesTheSelectionAsATextFragment() {
        let page = URL(string: "https://example.com/a/page?x=1#top")
        #expect(Tab.linkWithHighlight(to: page, quoting: " quick  brown\nfox ")?.absoluteString == "https://example.com/a/page?x=1#:~:text=quick%20brown%20fox")
        // The directive's separators are escaped, and a long selection is quoted by its first and last five words.
        #expect(Tab.linkWithHighlight(to: page, quoting: "a-b, c&d")?.absoluteString == "https://example.com/a/page?x=1#:~:text=a%2Db%2C%20c%26d")
        let long = (1...12).map { "w\($0)" }.joined(separator: " ")
        #expect(Tab.linkWithHighlight(to: page, quoting: long)?.absoluteString == "https://example.com/a/page?x=1#:~:text=w1%20w2%20w3%20w4%20w5,w8%20w9%20w10%20w11%20w12")
        #expect(Tab.linkWithHighlight(to: URL(string: "file:///tmp/a.html"), quoting: "fox") == nil)
        #expect(Tab.linkWithHighlight(to: page, quoting: "  \n") == nil)
    }

    @Test(arguments: engines)
    func searchWithSearchesTheTrimmedSelection(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        var searched: [String] = []
        tab.searchInNewTab = { searched.append($0) }
        let element = EngineContextMenuElement(selectedText: "  quick brown fox\n")
        let menu = handedMenu([EngineContextMenuItem.copy], for: element)
        tab.webContents(page, willShowContextMenuFor: element, menu: menu)
        try perform(menu, search)
        #expect(searched == ["quick brown fox"])
        // A link's selected text is not searched, as on WebKit, and without the session's callback there is no Search with.
        let link = EngineContextMenuElement(linkURL: URL(string: "https://example.com/next"), selectedText: "Next page")
        let linkMenu = handedMenu([], for: link)
        tab.webContents(page, willShowContextMenuFor: link, menu: linkMenu)
        #expect(!titles(linkMenu).contains(search))
        let (unwired, unwiredPage) = self.tab(engine)
        let plain = handedMenu([EngineContextMenuItem.copy], for: element)
        unwired.webContents(unwiredPage, willShowContextMenuFor: element, menu: plain)
        #expect(!titles(plain).contains(search))
    }

    /// WebKit's link menu: Open Link, Open Link in New Window (a new tab in Arch, followed by Arch's Open in Peek), Download Linked File, and Copy Link, then Share…; a selected link's text adds nothing.
    @Test(arguments: engines)
    func aLinkGetsWebKitsItemsAndOpensInTheTab(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        tab.previewLink = { _ in }
        let link = URL(string: "https://example.com/next")!
        let element = EngineContextMenuElement(linkURL: link, selectedText: "Next page", isInMainFrame: true)
        let menu = handedMenu([], for: element)
        let share = try shareTitle(menu)
        tab.webContents(page, willShowContextMenuFor: element, menu: menu)
        #expect(titles(menu) == ["Open Link", "Open Link in New Tab", "Open in Peek", "Download Linked File", "Copy Link", "—", share])
        try perform(menu, "Open Link")
        #expect(page.loadedURLs == [link])
        // A link for another app offers only Copy Link.
        let mail = EngineContextMenuElement(linkURL: URL(string: "mailto:someone@example.com"))
        let mailMenu = handedMenu([], for: mail)
        tab.webContents(page, willShowContextMenuFor: mail, menu: mailMenu)
        #expect(titles(mailMenu) == ["Copy Link"])
        // A video without an address has only Share…, so Back, Forward, and Reload stay out.
        let video = EngineContextMenuElement(mediaURL: URL(string: "https://example.com/clip.mp4"))
        let videoMenu = handedMenu([], for: video)
        tab.webContents(page, willShowContextMenuFor: video, menu: videoMenu)
        #expect(titles(videoMenu) == [share])
    }

    /// The engine's Copy Image goes between Download Image and Copy Image Address, after WebKit's own Open Image and Download Image, and the preview keeps it. An image link gets the link's section, then the image's.
    @Test(arguments: engines)
    func anImagePlacesTheEnginesCopyImage(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        let image = EngineContextMenuElement(imageURL: URL(string: "https://example.com/a.png"))
        let menu = handedMenu([EngineContextMenuItem.copyImage], for: image)
        let share = try shareTitle(menu)
        tab.webContents(page, willShowContextMenuFor: image, menu: menu)
        #expect(titles(menu) == ["Open Image in New Tab", "Download Image", "Copy Image", "Copy Image Address", "—", share])
        // An engine that hands no Copy Image, as WebKit does for an image its own hit test missed, gets none.
        let without = handedMenu([], for: image)
        tab.webContents(page, willShowContextMenuFor: image, menu: without)
        #expect(titles(without) == ["Open Image in New Tab", "Download Image", "Copy Image Address", "—", share])
        let imageLink = EngineContextMenuElement(linkURL: URL(string: "https://example.com/next"), imageURL: URL(string: "https://example.com/a.png"))
        let both = handedMenu([EngineContextMenuItem.copyImage], for: imageLink)
        tab.webContents(page, willShowContextMenuFor: imageLink, menu: both)
        #expect(titles(both) == ["Open Link", "Open Link in New Tab", "Download Linked File", "Copy Link", "—",
                                 "Open Image in New Tab", "Download Image", "Copy Image", "Copy Image Address", "—", share])
        let contents = UnloadedWebContents(url: URL(string: "https://example.com/"), title: "", engine: engine, state: nil)
        let preview = PagePreview(webContents: contents, personaID: UUID(), requestedEngine: contents.engineKind, openedURL: URL(string: "https://example.com/")!)
        let previewMenu = handedMenu([EngineContextMenuItem.copyImage], for: image)
        preview.webContents(contents, willShowContextMenuFor: image, menu: previewMenu)
        #expect(titles(previewMenu) == ["Copy Image", "—", share])
    }

    /// The engine's Copy Subject goes right after Copy Image, as in WebKit's menu, keeps its state, and has no symbol, as WebKit's has none; Copy Text in Image follows it, keeps its visibility, and has none either; the preview keeps both.
    @Test(arguments: engines)
    func anImagePlacesTheEnginesCopySubjectAfterCopyImage(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        let image = EngineContextMenuElement(imageURL: URL(string: "https://example.com/a.png"))
        let handed = [EngineContextMenuItem.copyImage, EngineContextMenuItem.copySubject, EngineContextMenuItem.copyTextInImage]
        let menu = handedMenu(handed, for: image)
        let subject = try #require(menu.items.first { $0.identifier == EngineContextMenuItem.copySubject })
        subject.isEnabled = false
        let text = try #require(menu.items.first { $0.identifier == EngineContextMenuItem.copyTextInImage })
        text.isHidden = true
        let share = try shareTitle(menu)
        tab.webContents(page, willShowContextMenuFor: image, menu: menu)
        #expect(titles(menu) == ["Open Image in New Tab", "Download Image", "Copy Image", "Copy Subject", "Copy Text in Image", "Copy Image Address", "—", share])
        #expect(text.isHidden && text.image is PageContextMenuStyle.Placeholder)
        // Its title lines up with the others' through a transparent image as large as the menu's symbols.
        #expect(!subject.isEnabled && subject.image is PageContextMenuStyle.Placeholder)
        let symbolSize = try #require(menu.items.first { $0.title == "Copy Image" }?.image?.size)
        #expect(subject.image?.size.width ?? 0 >= symbolSize.width)
        let contents = UnloadedWebContents(url: URL(string: "https://example.com/"), title: "", engine: engine, state: nil)
        let preview = PagePreview(webContents: contents, personaID: UUID(), requestedEngine: contents.engineKind, openedURL: URL(string: "https://example.com/")!)
        let previewMenu = handedMenu(handed, for: image)
        preview.webContents(contents, willShowContextMenuFor: image, menu: previewMenu)
        #expect(titles(previewMenu) == ["Copy Image", "Copy Subject", "Copy Text in Image", "—", share])
    }

    /// Among items with symbols, an item without one gets a transparent image as large as the largest symbol, so that every title starts at the same place; a menu without symbols, as the Spelling and Grammar submenu, keeps none.
    @Test(arguments: engines)
    func itemsWithoutASymbolLineUpWithTheOthers(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        tab.searchInNewTab = { _ in }
        let element = EngineContextMenuElement(selectedText: "fox", isInMainFrame: true)
        let menu = handedMenu([EngineContextMenuItem.copy], for: element)
        tab.webContents(page, willShowContextMenuFor: element, menu: menu)
        let items = menu.items.filter { !$0.isSeparatorItem }
        let highlight = try #require(items.first { $0.title == "Copy Link with Highlight" })
        #expect(highlight.image is PageContextMenuStyle.Placeholder)
        let widest = items.compactMap { $0.image is PageContextMenuStyle.Placeholder ? nil : $0.image?.size.width }.max()
        #expect(highlight.image?.size.width == widest)
        #expect(items.allSatisfy { $0.image != nil })
        let field = EngineContextMenuElement(selectedText: "fox", isEditable: true)
        let fieldMenu = handedMenu(Self.fieldItems, for: field)
        tab.webContents(page, willShowContextMenuFor: field, menu: fieldMenu)
        let spelling = try #require(fieldMenu.items.first { $0.identifier == EngineContextMenuItem.spellingAndGrammar }?.submenu)
        #expect(spelling.items.allSatisfy { $0.image == nil })
        let transformations = try #require(fieldMenu.items.first { $0.identifier == EngineContextMenuItem.transformations })
        #expect(transformations.image is PageContextMenuStyle.Placeholder)
    }

    /// WebKit shows Back and Forward only when the page can go that way, and Reload always.
    @Test(arguments: engines)
    func thePageBackgroundShowsOnlyTheWaysThePageCanGo(engine: EngineKind) {
        let (tab, page) = tab(engine)
        func background() -> [String] {
            let menu = handedMenu([], for: EngineContextMenuElement())
            tab.webContents(page, willShowContextMenuFor: EngineContextMenuElement(), menu: menu)
            return titles(menu)
        }
        #expect(background() == ["Reload"])
        page.canGoBack = true
        #expect(background() == ["Back", "Reload"])
        page.canGoForward = true
        #expect(background() == ["Back", "Forward", "Reload"])
        page.canGoBack = false
        #expect(background() == ["Forward", "Reload"])
    }

    /// A password field keeps the editing items, without Share…, which WebKit shows there, since Arch never hands a password field's text to another app.
    @Test(arguments: engines)
    func aPasswordFieldGetsOnlyTheEditingItems(engine: EngineKind) {
        let (tab, page) = tab(engine)
        let password = EngineContextMenuElement(selectedText: "secret", isEditable: true, isPasswordField: true)
        let field = handedMenu(Self.fieldItems, for: password)
        tab.webContents(page, willShowContextMenuFor: password, menu: field)
        #expect(titles(field) == ["Cut", "Copy", "Paste", "Select All"])
    }

    /// Every item carries the symbol WebKit shows beside it, and the items WebKit shows without one carry none, on both engines.
    @Test(arguments: engines)
    func itemsCarryWebKitsSymbols(engine: EngineKind) throws {
        let (tab, page) = tab(engine)
        tab.searchInNewTab = { _ in }
        tab.previewLink = { _ in }
        func symbols(_ element: EngineContextMenuElement, _ items: [NSUserInterfaceItemIdentifier]) -> [String: String] {
            let menu = handedMenu(items, for: element)
            tab.webContents(page, willShowContextMenuFor: element, menu: menu)
            var found: [String: String] = [:]
            for item in menu.items where !item.isSeparatorItem {
                found[item.title] = item.image == nil || item.image is PageContextMenuStyle.Placeholder ? "none" : "symbol"
            }
            return found
        }
        let field = symbols(EngineContextMenuElement(selectedText: "mispeled", isEditable: true),
                            [EngineContextMenuItem.noSpellingSuggestions, EngineContextMenuItem.ignoreSpelling, EngineContextMenuItem.learnSpelling] + Self.fieldItems)
        #expect(field["No Guesses Found"] == "none")
        for title in ["Ignore Spelling", "Learn Spelling", "Look Up “mispeled”", search, "Cut", "Copy", "Paste", "Spelling and Grammar", "Substitutions", "Speech"] {
            #expect(field[title] == "symbol", "\(title)")
        }
        #expect(field["Select All"] == "symbol")
        #expect(field["Transformations"] == "none")
        let text = symbols(EngineContextMenuElement(selectedText: "fox", isInMainFrame: true), [EngineContextMenuItem.copy])
        #expect(text["Copy Link with Highlight"] == "none")
        #expect(text["Copy"] == "symbol")
        let link = symbols(EngineContextMenuElement(linkURL: URL(string: "https://example.com/next"), imageURL: URL(string: "https://example.com/a.png")),
                           [EngineContextMenuItem.copyImage])
        for title in ["Open Link", "Open Link in New Tab", "Open in Peek", "Download Linked File", "Copy Link", "Open Image in New Tab", "Download Image",
                      "Copy Image", "Copy Image Address"] {
            #expect(link[title] == "symbol", "\(title)")
        }
        page.canGoBack = true
        page.canGoForward = true
        let background = symbols(EngineContextMenuElement(), [])
        #expect(background == ["Back": "symbol", "Forward": "symbol", "Reload": "symbol"])
        // Speech's items carry WebKit's play and stop symbols.
        let menu = handedMenu([], for: EngineContextMenuElement(selectedText: "fox"))
        tab.webContents(page, willShowContextMenuFor: EngineContextMenuElement(selectedText: "fox"), menu: menu)
        let speech = try #require(menu.items.first { $0.identifier == EngineContextMenuItem.speech }?.submenu)
        #expect(!speech.items.isEmpty && speech.items.allSatisfy { $0.image != nil })
        // The other submenus show none, as WebKit's, although AppKit gives Make Upper Case and the other standard actions images of their own.
        let fieldMenu = handedMenu(Self.fieldItems, for: EngineContextMenuElement(selectedText: "fox", isEditable: true))
        tab.webContents(page, willShowContextMenuFor: EngineContextMenuElement(selectedText: "fox", isEditable: true), menu: fieldMenu)
        let submenus = [EngineContextMenuItem.spellingAndGrammar, EngineContextMenuItem.substitutions, EngineContextMenuItem.transformations].map { identifier in
            fieldMenu.items.first { $0.identifier == identifier }?.submenu
        }
        #expect(submenus.allSatisfy { $0 != nil })
        #expect(submenus.compactMap { $0 }.allSatisfy { $0.items.allSatisfy { $0.image == nil } })
        // Every symbol is one this system has, and no image is made always visible, so AppKit shows them as it shows WebKit's.
        #expect(PageContextMenuStyle.symbolNames.values.allSatisfy { PageContextMenuStyle.symbol($0) != nil })
        if #available(macOS 27, *) {
            #expect(fieldMenu.items.allSatisfy { $0.preferredImageVisibility == .automatic })
        }
    }
}
