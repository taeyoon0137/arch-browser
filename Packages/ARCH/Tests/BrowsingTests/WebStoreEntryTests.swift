// The Web Store's entry points in tabs and the palette (`docs/web-store.md`, Entry points): the palette's rows for a store address, a bare identifier, and other text, with and without a store page in the selected tab, and the site settings popover's row for a store page with the extension installed or not, with the section's note for the row alone. Store pages are built from hosts that stand in for the store's, so this file names no store host.
import ARCHEngine
@testable import Browsing
@testable import Extensions
import Foundation
import Testing

@Suite struct WebStoreEntryTests {
    private let id = String(repeating: "abcdefghijklmnop", count: 2)
    private let otherID = String(repeating: "ponmlkjihgfedcba", count: 2)
    /// Reads store pages on a host that stands in for the store's.
    private let reader = WebStoreReader(page: { WebStore.extensionID(in: $0, pageHosts: ["store.example"]) },
                                        text: { WebStore.extensionID(from: $0, pageHosts: ["store.example"]) })

    private func page(_ id: String) -> URL { URL(string: "https://store.example/detail/sample-name/\(id)")! }

    @Test func thePaletteOffersTheExtensionThatTheTextNames() {
        let other = URL(string: "https://example.org/")!
        // A store address, with or without `https://`, and a bare identifier in any case add Install from the Web Store.
        for text in [page(id).absoluteString, "store.example/detail/\(id)", id, " \(id.uppercased()) "] {
            #expect(PaletteWebStoreRows(text: text, pageURL: other, reader: reader) == PaletteWebStoreRows(typedExtension: id), "\(text)")
        }
        // Other text, an address of another host, and an identifier with a letter past `p` add nothing.
        for text in ["example.org", "install", "https://example.org/detail/\(id)", String(id.dropLast()) + "q", ""] {
            #expect(PaletteWebStoreRows(text: text, pageURL: other, reader: reader) == PaletteWebStoreRows(), "\(text)")
        }
        #expect(PaletteWebStoreRows.typedTitle == "Install from the Web Store\u{2026}")
    }

    @Test func aStorePageInTheSelectedTabOffersItsExtension() {
        // The page's own address, which the palette starts with when it edits the current address, and words that begin the row's name.
        for text in [page(id).absoluteString, id, "install", "Install Extension from", "install  extension from this page"] {
            #expect(PaletteWebStoreRows(text: text, pageURL: page(id), reader: reader) == PaletteWebStoreRows(pageExtension: id), "\(text)")
        }
        // Another extension's identifier gets its own row beside the page's, once the words do not begin the page row's name.
        #expect(PaletteWebStoreRows(text: otherID, pageURL: page(id), reader: reader) == PaletteWebStoreRows(typedExtension: otherID))
        // Other text, or a tab off a store page or without one, offers no page row.
        for (text, pageURL) in [("example.org", page(id)), ("install", URL(string: "https://example.org/")!), ("install", nil)] {
            #expect(PaletteWebStoreRows(text: text, pageURL: pageURL, reader: reader) == PaletteWebStoreRows(), "\(text)")
        }
        #expect(PaletteWebStoreRows.pageTitle == "Install Extension from This Page\u{2026}")
    }

    @Test func thePopoverRowInstallsOrNamesThePagesExtension() {
        let installed = { (asked: String) in asked == self.id ? "1Password" : nil }
        let row = WebStorePageRow(pageURL: page(id), installedName: installed, reader: reader)
        // The installed extension's row names it alone, as a label; the view adds Installed at the row's end.
        #expect(row == .installed("1Password") && row?.title == "1Password")
        let install = WebStorePageRow(pageURL: page(otherID), installedName: installed, reader: reader)
        #expect(install == .install(otherID) && install?.title == "Install This Extension\u{2026}")
        // The section's note for the row alone says what the row does, and for an installed extension where to manage it.
        #expect(install?.note == "Opens the extension\u{2019}s review in Settings before it installs.")
        #expect(row?.note == "Manage it for this Persona in Settings \u{25B8} Extensions.")
        // Pages that are not a store page's get no row.
        for url in [URL(string: "https://example.org/detail/sample-name/\(id)"), URL(string: "https://store.example/category/extensions"), nil] {
            #expect(WebStorePageRow(pageURL: url, installedName: installed, reader: reader) == nil, "\(String(describing: url))")
        }
    }
}

/// The store page script's install button in a real session (`docs/web-store.md`, Store page button): a click in a WebKit tab on a store page opens Arch's store install for the tab's own extension, and nothing else does.
@MainActor
@Suite struct WebStorePageButtonTests {
    private let id = String(repeating: "abcdefghijklmnop", count: 2)

    @Test func theButtonOfAWebKitStorePageOpensArchsInstall() async throws {
        for kind in [EngineKind.webKit, .chromium] {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let registry = EngineRegistry()
            registry.register(SessionTestEngine(kind: kind))
            let session = try BrowserSession(testRegistry: registry, directory: directory)
            let space = try #require(session.spaces.first)
            var installs: [(persona: UUID, space: UUID?, id: String)] = []
            session.installFromWebStore = { installs.append(($0, $1, $2)) }
            let host = try #require(WebStore.pageHosts.first)
            let store = try #require(URL(string: "https://\(host)/detail/sample-name/\(id)"))
            let tab = session.openTab(url: store, in: space.id, select: false)
            let page = try #require(tab.webContents as? PageDouble)
            page.load(store, in: tab)
            func click(world: String = WebStore.pageWorld, isMainFrame: Bool = true, json: String = "\"install\"") {
                tab.webContents(page, didReceive: EnginePageScriptMessage(world: world, frameURL: nil, isMainFrame: isMainFrame, json: json), reply: { _ in })
            }
            for _ in 0..<5 { try await Task.sleep(for: .milliseconds(10)) }

            // A frame's message, another value, or another world's message starts nothing.
            click(isMainFrame: false)
            click(json: "\"other\"")
            click(world: "ARCHPlugin.sample")
            #expect(installs.isEmpty)
            // The main frame's click installs the extension of the tab's own page in its Persona and space, on WebKit only: Chromium's button goes through its install prompt.
            click()
            if kind == .webKit {
                #expect(installs.count == 1 && installs.first?.id == id && installs.first?.persona == tab.personaID && installs.first?.space == space.id)
            } else {
                #expect(installs.isEmpty)
            }
            // Off a store page, the message starts nothing.
            installs.removeAll()
            page.load(URL(string: "https://example.org/detail/sample-name/\(id)")!, in: tab)
            click()
            #expect(installs.isEmpty)
        }
    }

    @Test func theScriptRunsInTheMainFrameOnStorePagesInAWorldOfItsOwn() {
        let script = WebStore.pageScript
        #expect(script.world == "arch.webStore" && script.mainFrameOnly && script.injectionTime == .documentEnd)
        // It reads the store's hosts and renames only to Arch's name.
        for host in WebStore.pageHosts { #expect(script.source.contains("\"\(host)\"")) }
        #expect(script.source.contains("main h1") && script.source.contains("\"Arch\"") && script.source.contains("userAgentData"))
    }
}
