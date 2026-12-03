// The open tabs of another browser's windows as the browser import brings them: a Chromium-format session file's windows, and the windows and tab groups of a WebKit-format tabs database. Each window becomes a space: the first goes into the space named after the browser, and each later one into a space of its own.
import Browsing
import Foundation
import SQLite3

/// One window of another browser: its pinned tabs, its open tabs outside groups, and its tab groups, in the browser's order.
struct ImportedWindow: Equatable {
    var pinnedItems: [SidebarImport.Item] = []
    var openItems: [SidebarImport.Item] = []
    var groups: [SidebarImport.Folder] = []

    var isEmpty: Bool {
        pinnedItems.isEmpty && openItems.isEmpty && groups.isEmpty
    }

    /// The windows as spaces: the first as the space named `browserName`, which also takes the profile's bookmark folders and reading list, and each later one as a space named like "Browser Window 2". A window's pinned tabs become the space's pinned tabs, its other tabs the space's tabs, and its tab groups folders of open tabs. Windows without web pages are left out before the numbering.
    static func spaces(_ windows: [ImportedWindow], browserName: String) -> [SidebarImport.SourceSpace] {
        windows.filter { !$0.isEmpty }.enumerated().map { index, window in
            let number = index + 1
            return SidebarImport.SourceSpace(origin: number == 1 ? .bookmarks : .window(number), name: number == 1 ? browserName : localized("\(browserName) Window \(number.formatted())"),
                                             tint: nil, pinnedItems: window.pinnedItems, folders: [], openItems: window.openItems, openFolders: window.groups)
        }
    }

    /// The name of a tab group without a title.
    static var unnamedGroup: String {
        localized("Unnamed Group")
    }
}

extension ChromiumSession {
    /// The normal windows with their web pages: pinned tabs, tabs outside groups, and each group with its tabs, named by its title. The session's tab IDs change from one launch to the next, so the tabs carry none, and addresses decide on a later import; a group keeps its token.
    var importedWindows: [ImportedWindow] {
        windows.filter(\.isNormal).map { window in
            var imported = ImportedWindow()
            var groupItems: [String: [SidebarImport.Item]] = [:]
            for tab in window.tabs {
                guard let item = SidebarImport.Item(address: tab.url, title: tab.title) else { continue }
                if tab.isPinned {
                    imported.pinnedItems.append(item)
                } else if let group = tab.groupID {
                    groupItems[group, default: []].append(item)
                } else {
                    imported.openItems.append(item)
                }
            }
            imported.groups = window.groups.compactMap { group in
                guard let items = groupItems[group.id], !items.isEmpty else { return nil }
                let title = group.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return SidebarImport.Folder(sourceID: group.id, name: title.isEmpty ? ImportedWindow.unnamedGroup : title, items: items)
            }
            return imported
        }
    }
}

/// Reads a WebKit-format tabs database, from a copy (see `DatabaseCopy`).
///
/// Its `bookmarks` table holds lists (`type` 1) and tabs (`type` 0), each with a `parent`, an `order_index`, and an `external_uuid`. Each row of `windows` that has not closed names its unnamed tab group, the tabs it shows outside named groups, in `local_tab_group_id`; its private tab group stays out. The named tab groups are the visible lists of `subtype` 0 at the top level, beside the profile (`subtype` 2) and the hidden lists, among them `pinned`, the pinned tabs. Deleted rows are left out.
enum WebKitTabs {
    /// The open windows, each with its unnamed group's tabs, and the pinned tabs and named tab groups with the first window, which shows them. Named groups come as tab groups whatever window shows them, since the browser keeps them whether or not a window does.
    static func windows(at url: URL) throws -> [ImportedWindow] {
        let unreadable = ImportError.unreadableFile(url)
        return try DatabaseCopy.read(url, unreadable: unreadable) { database in
            func tabs(in parent: Int64) throws -> [SidebarImport.Item] {
                var items: [SidebarImport.Item] = []
                try DatabaseCopy.forEachRow(in: database, "SELECT external_uuid, url, title FROM bookmarks WHERE parent = \(parent) AND type = 0 AND deleted = 0 ORDER BY order_index", unreadable: unreadable) { row in
                    if let item = DatabaseCopy.text(row, 1).flatMap({ SidebarImport.Item(sourceID: DatabaseCopy.text(row, 0), address: $0, title: DatabaseCopy.text(row, 2)) }) { items.append(item) }
                }
                return items
            }
            var groupIDs: [Int64] = []
            try DatabaseCopy.forEachRow(in: database, "SELECT local_tab_group_id FROM windows WHERE date_closed IS NULL AND local_tab_group_id IS NOT NULL ORDER BY id", unreadable: unreadable) { row in
                groupIDs.append(sqlite3_column_int64(row, 0))
            }
            var windows = try groupIDs.map { ImportedWindow(openItems: try tabs(in: $0)) }
            var pinnedLists: [Int64] = []
            var namedGroups: [(id: Int64, uuid: String?, title: String)] = []
            try DatabaseCopy.forEachRow(in: database, "SELECT id, external_uuid, title, hidden, subtype FROM bookmarks WHERE parent = 0 AND type = 1 AND deleted = 0 ORDER BY order_index", unreadable: unreadable) { row in
                let uuid = DatabaseCopy.text(row, 1)
                if sqlite3_column_int64(row, 3) != 0 {
                    if uuid == "pinned" { pinnedLists.append(sqlite3_column_int64(row, 0)) }
                } else if sqlite3_column_int64(row, 4) == 0 {
                    namedGroups.append((sqlite3_column_int64(row, 0), uuid, DatabaseCopy.text(row, 2) ?? ""))
                }
            }
            var first = windows.first ?? ImportedWindow()
            first.pinnedItems = try pinnedLists.flatMap(tabs(in:))
            first.groups = try namedGroups.compactMap { group in
                let items = try tabs(in: group.id)
                guard !items.isEmpty else { return nil }
                let title = group.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return SidebarImport.Folder(sourceID: group.uuid, name: title.isEmpty ? ImportedWindow.unnamedGroup : title, items: items)
            }
            if windows.isEmpty { windows = [first] } else { windows[0] = first }
            return windows.filter { !$0.isEmpty }
        }
    }
}
