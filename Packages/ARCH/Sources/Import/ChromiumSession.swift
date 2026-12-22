// Reads a Chromium-format session file (`Sessions/Session_<n>`, the SNSS format) into the windows and tabs it last held open: each tab's selected page, pinned state, and tab group, and each group's title. The file is a log of commands that the reader replays in order, as the browser does when it restores a session.
import Foundation

/// The windows and tabs that a Chromium-format session file holds open.
///
/// The file starts with the signature `SNSS` and a 32-bit version, both little-endian. Version 3 follows with records of a 16-bit size, a one-byte command ID, and the command's contents. Version 5 encrypts each record with the browser's key and is not read. A record's contents are either a fixed structure in memory layout or a pickle: a 32-bit payload size, then 32-bit-aligned fields, with strings as a 32-bit length and bytes (UTF-16 code units for wide strings).
struct ChromiumSession: Equatable {
    /// One open tab.
    struct Tab: Equatable {
        /// The session's ID for the tab.
        var id: Int32
        /// The address of the tab's selected navigation entry, in any scheme.
        var url: String
        /// The title of the tab's selected navigation entry.
        var title: String
        var isPinned: Bool
        /// The tab group's token as 32 uppercase hexadecimal digits, high word first, or nil outside a group.
        var groupID: String?
    }

    /// One tab group that a window's tabs belong to.
    struct Group: Equatable {
        /// The group's token, as `Tab.groupID` names it.
        var id: String
        /// The title the group shows, empty when the file holds none.
        var title: String
    }

    /// One open window.
    struct Window: Equatable {
        /// The session's ID for the window.
        var id: Int32
        /// In visual order.
        var tabs: [Tab]
        /// In the order the window's tabs first name them.
        var groups: [Group]
        /// Whether the window is a normal browser window rather than an app, popup, or developer tools window.
        var isNormal: Bool
    }

    /// The open windows with at least one tab, in the order the file first names each. Closed windows and tabs are left out.
    var windows: [Window]

    /// Replays the session file in `data`. Returns nil for data that lacks the signature or has another version than 3, including the encrypted version 5. A damaged or truncated record ends the replay, and the windows and tabs read before it remain.
    init?(data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes[0 ..< 4].elementsEqual(Array("SNSS".utf8)),
              Reader.int32(bytes, at: 4) == Self.supportedVersion else { return nil }
        var replay = Replay()
        var offset = 8
        while offset + 2 <= bytes.count {
            let size = Int(UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8)
            let start = offset + 2
            guard size >= 1, start + size <= bytes.count else { break }
            let id = bytes[start]
            let contents = Array(bytes[(start + 1) ..< (start + size)])
            guard replay.apply(id, contents) else { break }
            offset = start + size
        }
        windows = replay.windows()
    }

    /// The newest `Sessions/Session_<n>` in a profile folder, the one with the largest n, or nil without one.
    static func currentFile(in profileFolder: URL) throws -> URL? {
        let folder = profileFolder.appendingPathComponent("Sessions", isDirectory: true)
        guard let names = try FileAccess.read(folder, with: { try FileManager.default.contentsOfDirectory(atPath: $0.path) }) else { return nil }
        let newest = names.compactMap { name -> (UInt64, String)? in
            guard name.hasPrefix(filePrefix), let number = UInt64(name.dropFirst(filePrefix.count)) else { return nil }
            return (number, name)
        }.max { $0.0 < $1.0 }
        return newest.map { folder.appendingPathComponent($0.1) }
    }

    static let supportedVersion: Int32 = 3
    static let filePrefix = "Session_"

    /// The command IDs the reader replays. Other IDs are skipped.
    enum Command {
        static let setTabWindow: UInt8 = 0
        static let setTabIndexInWindow: UInt8 = 2
        static let navigationPathPrunedFromBack: UInt8 = 5
        static let updateTabNavigation: UInt8 = 6
        static let setSelectedNavigationIndex: UInt8 = 7
        static let setWindowType: UInt8 = 9
        static let navigationPathPrunedFromFront: UInt8 = 11
        static let setPinnedState: UInt8 = 12
        static let tabClosed: UInt8 = 16
        static let windowClosed: UInt8 = 17
        static let navigationPathPruned: UInt8 = 24
        static let setTabGroup: UInt8 = 25
        static let setTabGroupMetadata: UInt8 = 27
    }
}

private extension ChromiumSession {
    struct Navigation {
        var index: Int32
        var url: String
        var title: String
    }

    struct TabState {
        var windowID: Int32 = 0
        var visualIndex: Int32 = 0
        /// Sorted by index.
        var navigations: [Navigation] = []
        var selectedIndex: Int32 = 0
        var isPinned = false
        var groupID: String?
    }

    struct WindowState {
        /// A window gets a type only from its type command. Without one it is a constrained window, which the browser drops.
        var type: Int32?
    }

    /// The state the commands build, keyed by session ID.
    struct Replay {
        var tabs: [Int32: TabState] = [:]
        var windowStates: [Int32: WindowState] = [:]
        var groupTitles: [String: String] = [:]
        /// Window IDs in the order the file first names them.
        var windowOrder: [Int32] = []
        var seenWindows = Set<Int32>()

        mutating func noteWindow(_ id: Int32) {
            if seenWindows.insert(id).inserted { windowOrder.append(id) }
        }

        /// Applies one command. Returns false for a command whose contents do not have its layout, which ends the replay.
        mutating func apply(_ id: UInt8, _ contents: [UInt8]) -> Bool {
            switch id {
            case Command.setTabWindow:
                guard contents.count == 8 else { return false }
                let windowID = Reader.int32(contents, at: 0), tabID = Reader.int32(contents, at: 4)
                tabs[tabID, default: TabState()].windowID = windowID
                noteWindow(windowID)
            case Command.setTabIndexInWindow:
                guard contents.count == 8 else { return false }
                tabs[Reader.int32(contents, at: 0), default: TabState()].visualIndex = Reader.int32(contents, at: 4)
            case Command.setSelectedNavigationIndex:
                guard contents.count == 8 else { return false }
                tabs[Reader.int32(contents, at: 0), default: TabState()].selectedIndex = Reader.int32(contents, at: 4)
            case Command.setWindowType:
                guard contents.count == 8 else { return false }
                let windowID = Reader.int32(contents, at: 0)
                windowStates[windowID, default: WindowState()].type = Reader.int32(contents, at: 4)
                noteWindow(windowID)
            case Command.setPinnedState:
                guard contents.count == 8 else { return false }
                tabs[Reader.int32(contents, at: 0), default: TabState()].isPinned = contents[4] != 0
            case Command.tabClosed:
                guard contents.count == 16 else { return false }
                tabs[Reader.int32(contents, at: 0)] = nil
            case Command.windowClosed:
                guard contents.count == 16 else { return false }
                windowStates[Reader.int32(contents, at: 0)] = nil
            case Command.setTabGroup:
                // The tab ID, padding, the token's high and low words, and whether the tab has a group.
                guard contents.count == 32 else { return false }
                let group = contents[24] != 0
                    ? String(format: "%016llX%016llX", Reader.uint64(contents, at: 8), Reader.uint64(contents, at: 16))
                    : nil
                tabs[Reader.int32(contents, at: 0), default: TabState()].groupID = group
            case Command.setTabGroupMetadata:
                var pickle = Reader(pickle: contents)
                guard let high = pickle?.uint64(), let low = pickle?.uint64(), let title = pickle?.string16() else { return false }
                groupTitles[String(format: "%016llX%016llX", high, low)] = title
            case Command.updateTabNavigation:
                var pickle = Reader(pickle: contents)
                guard let tabID = pickle?.int32(), let index = pickle?.int32(),
                      let url = pickle?.string(), let title = pickle?.string16() else { return false }
                tabs[tabID, default: TabState()].update(Navigation(index: index, url: url, title: title))
            case Command.navigationPathPrunedFromBack:
                guard contents.count == 8 else { return false }
                let index = Reader.int32(contents, at: 4)
                tabs[Reader.int32(contents, at: 0), default: TabState()].navigations.removeAll { $0.index >= index }
            case Command.navigationPathPrunedFromFront:
                guard contents.count == 8, Reader.int32(contents, at: 4) > 0 else { return false }
                tabs[Reader.int32(contents, at: 0), default: TabState()].prune(from: 0, count: Reader.int32(contents, at: 4))
            case Command.navigationPathPruned:
                guard contents.count == 12 else { return false }
                let index = Reader.int32(contents, at: 4), count = Reader.int32(contents, at: 8)
                guard index >= 0, count > 0 else { return false }
                tabs[Reader.int32(contents, at: 0), default: TabState()].prune(from: index, count: count)
            default:
                // The marker, commands this reader has no use for, and commands of the browser's own.
                break
            }
            return true
        }

        /// The windows that have a type and at least one tab with a navigation entry, with their tabs in visual order.
        func windows() -> [Window] {
            let byWindow = Dictionary(grouping: tabs, by: { $0.value.windowID })
            return windowOrder.compactMap { windowID -> Window? in
                guard windowID != 0, let type = windowStates[windowID]?.type else { return nil }
                let states = (byWindow[windowID] ?? [])
                    .sorted { ($0.value.visualIndex, $0.key) < ($1.value.visualIndex, $1.key) }
                let windowTabs = states.compactMap { id, state -> Tab? in
                    guard let navigation = state.selectedNavigation else { return nil }
                    return Tab(id: id, url: navigation.url, title: navigation.title, isPinned: state.isPinned, groupID: state.groupID)
                }
                guard !windowTabs.isEmpty else { return nil }
                var seenGroups = Set<String>()
                var groupIDs: [String] = []
                for case let group? in windowTabs.map(\.groupID) where seenGroups.insert(group).inserted {
                    groupIDs.append(group)
                }
                return Window(id: windowID, tabs: windowTabs,
                              groups: groupIDs.map { Group(id: $0, title: groupTitles[$0] ?? "") },
                              isNormal: type == 0)
            }
        }
    }
}

private extension ChromiumSession.TabState {
    mutating func update(_ navigation: ChromiumSession.Navigation) {
        guard let last = navigations.last, last.index >= navigation.index else {
            navigations.append(navigation)
            return
        }
        var low = 0, high = navigations.count
        while low < high {
            let mid = low + (high - low) / 2
            if navigations[mid].index < navigation.index { low = mid + 1 } else { high = mid }
        }
        if navigations[low].index == navigation.index { navigations[low] = navigation }
        else { navigations.insert(navigation, at: low) }
    }

    /// The entry at the selected index; when the file lacks it, the browser's choice: the first entry past that index, or else the last entry. Nil without entries.
    var selectedNavigation: ChromiumSession.Navigation? {
        navigations.first { $0.index >= selectedIndex } ?? navigations.last
    }

    /// Removes `count` entries from `index` on, and shifts the selection and the later entries back, as the browser does.
    mutating func prune(from index: Int32, count: Int32) {
        let end = index &+ count
        if selectedIndex >= index, selectedIndex < end {
            selectedIndex = index &- 1
        } else if selectedIndex >= end {
            selectedIndex &-= count
        }
        navigations.removeAll { $0.index >= index && $0.index < end }
        for position in navigations.indices where navigations[position].index >= index {
            navigations[position].index &-= count
        }
    }
}

/// Reads little-endian numbers from a record, and the fields of a pickle in order.
private struct Reader {
    private let bytes: [UInt8]
    private var offset: Int

    /// A reader over the payload of the pickle in `data`, or nil when its header does not match the data's size.
    init?(pickle data: [UInt8]) {
        guard data.count >= 4 else { return nil }
        let payloadSize = Int(UInt32(bitPattern: Reader.int32(data, at: 0)))
        guard payloadSize <= data.count - 4 else { return nil }
        let headerSize = data.count - payloadSize
        guard headerSize % 4 == 0 else { return nil }
        bytes = data
        offset = headerSize
    }

    static func int32(_ bytes: [UInt8], at offset: Int) -> Int32 {
        var value: UInt32 = 0
        for index in 0 ..< 4 { value |= UInt32(bytes[offset + index]) << (8 * index) }
        return Int32(bitPattern: value)
    }

    static func uint64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        var value: UInt64 = 0
        for index in 0 ..< 8 { value |= UInt64(bytes[offset + index]) << (8 * index) }
        return value
    }

    /// Takes `count` bytes and skips to the next 32-bit boundary, or returns nil when fewer remain.
    private mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
        guard count >= 0, count <= bytes.count - offset else { return nil }
        let slice = bytes[offset ..< offset + count]
        offset = min(bytes.count, offset + (count + 3) / 4 * 4)
        return slice
    }

    mutating func int32() -> Int32? {
        take(4).map { Reader.int32(Array($0), at: 0) }
    }

    mutating func uint64() -> UInt64? {
        take(8).map { Reader.uint64(Array($0), at: 0) }
    }

    mutating func string() -> String? {
        guard let length = int32(), length >= 0, let slice = take(Int(length)) else { return nil }
        return String(decoding: slice, as: UTF8.self)
    }

    mutating func string16() -> String? {
        guard let length = int32(), length >= 0, length <= Int32.max / 2, let slice = take(Int(length) * 2) else { return nil }
        let units = stride(from: slice.startIndex, to: slice.endIndex, by: 2).map { UInt16(slice[$0]) | UInt16(slice[$0 + 1]) << 8 }
        return String(decoding: units, as: UTF16.self)
    }
}
