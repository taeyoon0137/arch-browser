import AppKit
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

/// Folder navigation and modifier matching run without showing a window or sending a system event.
@MainActor @Suite(.serialized) struct NumberShortcutTests {
    private func withSession(_ check: (BrowserSession, BrowserWindowModel, Space) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchNumberShortcuts-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine())
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        let space = session.makeSpace(in: try #require(session.spaces.first).resolvedPersonaID)
        let window = BrowserWindowModel(session: session, record: .init(id: UUID(), frame: nil, currentSpaceID: space.id,
                                                                        selectedTabID: nil, isSidebarVisible: true), kind: .main)
        CommandKeyState.shared.update(.command)
        defer { CommandKeyState.shared.update([]) }
        try check(session, window, space)
    }

    private func tab(_ session: BrowserSession, in space: Space, folder: TabFolder? = nil) -> Tab {
        let tab = session.openTab(in: space.id, select: false)
        if let folder { session.moveTab(tab.id, toFolder: folder.id) }
        return tab
    }

    @Test func openingAFolderRenumbersOnlyItsContentsAndReleaseKeepsItOpen() throws {
        try withSession { session, window, space in
            let closed = session.makeFolder(in: space.id, pinned: true)
            let first = tab(session, in: space, folder: closed)
            let second = tab(session, in: space, folder: closed)
            session.toggleCollapsed(ofFolder: closed.id)
            let expanded = session.makeFolder(in: space.id, pinned: false)
            let other = tab(session, in: space, folder: expanded)
            let loose = tab(session, in: space)
            let favorite = Favorite(url: URL(string: "https://example.org/favorite")!, title: "Favorite", personaID: space.resolvedPersonaID)
            session.addFavorites([favorite], in: space.resolvedPersonaID)
            let favoriteTab = session.openTab(for: favorite)

            #expect(window.shortcutNumber(for: closed) == 1)
            #expect(window.shortcutNumber(for: expanded) == nil)
            #expect(window.shortcutNumber(for: other) == 2)
            #expect(window.shortcutNumber(for: favoriteTab) == nil)
            window.selectTab(at: 0)
            #expect(window.numberShortcutFolderID == closed.id)
            #expect(window.shortcutNumber(for: first) == 1 && window.shortcutNumber(for: second) == 2)
            #expect(window.shortcutNumber(for: other) == nil && window.shortcutNumber(for: loose) == nil)
            window.selectTab(at: 1)
            #expect(window.selectedTabID == second.id)

            CommandKeyState.shared.update([])
            #expect(window.numberShortcutFolderID == nil)
            #expect(session.folderTree.folder(closed.id)?.isCollapsed == false)
            #expect(window.shortcutNumber(for: first) == 1 && window.shortcutNumber(for: second) == 2)
            #expect(window.shortcutNumber(for: other) == 3 && window.shortcutNumber(for: loose) == 4)
        }
    }

    @Test func nestedCollapsedFoldersNarrowTheCurrentRange() throws {
        try withSession { session, window, space in
            let outer = session.makeFolder(in: space.id, pinned: false)
            let inner = session.makeFolder(in: space.id, pinned: false, inside: outer.id)
            let inside = tab(session, in: space, folder: inner)
            let sibling = tab(session, in: space, folder: outer)
            let outside = tab(session, in: space)
            session.toggleCollapsed(ofFolder: inner.id)
            session.toggleCollapsed(ofFolder: outer.id)

            window.selectTab(at: 0)
            #expect(window.shortcutNumber(for: inner) == 1 && window.shortcutNumber(for: sibling) == 2)
            #expect(window.shortcutNumber(for: outside) == nil)
            window.selectTab(at: 0)
            #expect(window.numberShortcutFolderID == inner.id)
            #expect(window.shortcutNumber(for: inside) == 1 && window.shortcutNumber(for: sibling) == nil)
            window.selectTab(at: 0)
            #expect(window.selectedTabID == inside.id)

            CommandKeyState.shared.update([])
            #expect(session.folderTree.folder(outer.id)?.isCollapsed == false)
            #expect(session.folderTree.folder(inner.id)?.isCollapsed == false)
            #expect(window.shortcutNumber(for: outside) == 3)
        }
    }

    @Test func nineSelectsTheLastItemWithinTheFolder() throws {
        try withSession { session, window, space in
            let folder = session.makeFolder(in: space.id, pinned: false)
            let inside = (0..<12).map { _ in tab(session, in: space, folder: folder) }
            _ = tab(session, in: space)
            session.toggleCollapsed(ofFolder: folder.id)
            window.selectTab(at: 0)
            #expect(window.shortcutNumber(for: inside[7]) == 8)
            #expect(window.shortcutNumber(for: inside[8]) == nil)
            #expect(window.shortcutNumber(for: inside[11]) == 9)
            window.selectLastTab()
            #expect(window.selectedTabID == inside[11].id)
        }
    }

    @Test func selectedChildStaysNumberedBelowItsCollapsedFolder() throws {
        try withSession { session, window, space in
            let folder = session.makeFolder(in: space.id, pinned: false)
            let selected = tab(session, in: space, folder: folder)
            let hidden = tab(session, in: space, folder: folder)
            let outside = tab(session, in: space)
            window.selectTab(selected.id)
            session.toggleCollapsed(ofFolder: folder.id)
            #expect(window.shortcutNumber(for: folder) == 1)
            #expect(window.shortcutNumber(for: selected) == 2)
            #expect(window.shortcutNumber(for: hidden) == nil && window.shortcutNumber(for: outside) == 3)
            window.selectTab(at: 0)
            #expect(window.selectedTabID == selected.id)
            #expect(window.shortcutNumber(for: selected) == 1 && window.shortcutNumber(for: hidden) == 2)
        }
    }

    @Test func emptyFolderHasNoNumberedChildrenAndChangingSpaceClearsItsRange() throws {
        try withSession { session, window, space in
            let folder = session.makeFolder(in: space.id, pinned: false)
            let outside = tab(session, in: space)
            session.toggleCollapsed(ofFolder: folder.id)
            window.selectTab(at: 0)
            #expect(window.numberShortcutFolderID == folder.id && window.shortcutNumber(for: outside) == nil)
            window.selectLastTab()
            #expect(window.selectedTabID == nil)
            window.currentSpaceID = session.makeSpace(in: space.resolvedPersonaID).id
            #expect(window.numberShortcutFolderID == nil)
            #expect(session.folderTree.folder(folder.id)?.isCollapsed == false)
        }
    }

    @Test func optionCommandNumberDoesNotMatchTheTabMenuShortcut() throws {
        _ = NSApplication.shared
        let menu = NSMenu()
        menu.autoenablesItems = false
        let target = NumberShortcutTarget()
        let item = NSMenuItem(title: "Select Tab 1", action: #selector(NumberShortcutTarget.select(_:)), keyEquivalent: "1")
        item.target = target
        item.keyEquivalentModifierMask = .command
        menu.addItem(item)
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.option, .command],
                                                timestamp: 0, windowNumber: 0, context: nil, characters: "1",
                                                charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18))
        #expect(!menu.performKeyEquivalent(with: event))
        #expect(target.selections == 0)
        let command = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                  timestamp: 1, windowNumber: 0, context: nil, characters: "1",
                                                  charactersIgnoringModifiers: "1", isARepeat: false, keyCode: 18))
        #expect(menu.performKeyEquivalent(with: command))
        #expect(target.selections == 1)
    }
}

@MainActor private final class NumberShortcutTarget: NSObject {
    var selections = 0
    @objc func select(_ sender: NSMenuItem) { selections += 1 }
}
