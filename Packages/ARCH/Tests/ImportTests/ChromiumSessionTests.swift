// Chromium-format session files built by a small writer: windows with ordered tabs, pinned and grouped tabs, the selected navigation entry, closed tabs and windows, a window of another type, damaged data, and the newest file in a profile's `Sessions` folder.
import Foundation
import Testing
@testable import Import

/// Writes SNSS bytes: the header, then each command as a 16-bit size, its ID, and its contents.
private struct SessionWriter {
    private(set) var data = Data("SNSS".utf8)

    init(version: Int32 = 3) {
        append(version)
    }

    private mutating func append<T: FixedWidthInteger>(_ value: T) {
        withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }

    mutating func command(_ id: UInt8, _ contents: [UInt8]) {
        append(UInt16(contents.count + 1))
        data.append(id)
        data.append(contentsOf: contents)
    }

    static func fixed(_ values: [Int32]) -> [UInt8] {
        values.flatMap { value in withUnsafeBytes(of: value.littleEndian) { Array($0) } }
    }

    mutating func tabWindow(tab: Int32, window: Int32) { command(0, Self.fixed([window, tab])) }
    mutating func tabIndex(tab: Int32, _ index: Int32) { command(2, Self.fixed([tab, index])) }
    mutating func selectedNavigation(tab: Int32, _ index: Int32) { command(7, Self.fixed([tab, index])) }
    mutating func windowType(window: Int32, _ type: Int32) { command(9, Self.fixed([window, type])) }
    mutating func pinned(tab: Int32, _ isPinned: Bool) { command(12, Self.fixed([tab]) + [isPinned ? 1 : 0, 0, 0, 0]) }
    mutating func tabClosed(_ tab: Int32) { command(16, Self.fixed([tab, 0, 0, 0])) }
    mutating func windowClosed(_ window: Int32) { command(17, Self.fixed([window, 0, 0, 0])) }

    mutating func tabGroup(tab: Int32, high: UInt64, low: UInt64) {
        var contents = Self.fixed([tab, 0])
        withUnsafeBytes(of: high.littleEndian) { contents.append(contentsOf: $0) }
        withUnsafeBytes(of: low.littleEndian) { contents.append(contentsOf: $0) }
        command(25, contents + [1, 0, 0, 0, 0, 0, 0, 0])
    }

    mutating func groupMetadata(high: UInt64, low: UInt64, title: String) {
        var pickle = Pickle()
        pickle.uint64(high)
        pickle.uint64(low)
        pickle.string16(title)
        pickle.int32(3)
        command(27, pickle.bytes)
    }

    mutating func navigation(tab: Int32, index: Int32, url: String, title: String) {
        var pickle = Pickle()
        pickle.int32(tab)
        pickle.int32(index)
        pickle.string(url)
        pickle.string16(title)
        pickle.string("")
        pickle.int32(0)
        command(6, pickle.bytes)
    }

    /// A pickle: the payload size, then fields each padded to 32 bits.
    struct Pickle {
        private var payload: [UInt8] = []
        var bytes: [UInt8] { SessionWriter.fixed([Int32(payload.count)]) + payload }

        private mutating func append(_ field: [UInt8]) {
            payload += field + Array(repeating: 0, count: (4 - field.count % 4) % 4)
        }

        mutating func int32(_ value: Int32) { append(SessionWriter.fixed([value])) }
        mutating func uint64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { append(Array($0)) } }

        mutating func string(_ value: String) {
            int32(Int32(value.utf8.count))
            append(Array(value.utf8))
        }

        mutating func string16(_ value: String) {
            int32(Int32(value.utf16.count))
            append(value.utf16.flatMap { unit in withUnsafeBytes(of: unit.littleEndian) { Array($0) } })
        }
    }
}

@Suite struct ChromiumSessionTests {
    /// Two windows: window 1 with tabs 11 and 12 listed out of order, and window 2 with tab 21.
    private func twoWindows() -> SessionWriter {
        var writer = SessionWriter()
        writer.windowType(window: 1, 0)
        writer.tabWindow(tab: 12, window: 1)
        writer.tabIndex(tab: 12, 1)
        writer.navigation(tab: 12, index: 0, url: "https://example.com/b", title: "B")
        writer.tabWindow(tab: 11, window: 1)
        writer.tabIndex(tab: 11, 0)
        writer.navigation(tab: 11, index: 0, url: "https://example.com/a", title: "A")
        writer.windowType(window: 2, 0)
        writer.tabWindow(tab: 21, window: 2)
        writer.tabIndex(tab: 21, 0)
        writer.navigation(tab: 21, index: 0, url: "https://example.com/c", title: "C")
        return writer
    }

    @Test func windowsKeepTheFileOrderAndTabsTheVisualOrder() throws {
        let session = try #require(ChromiumSession(data: twoWindows().data))
        #expect(session.windows.map(\.id) == [1, 2])
        #expect(session.windows[0].tabs.map(\.id) == [11, 12])
        #expect(session.windows[0].tabs.map(\.url) == ["https://example.com/a", "https://example.com/b"])
        #expect(session.windows[0].tabs.map(\.title) == ["A", "B"])
        #expect(session.windows[1].tabs.map(\.url) == ["https://example.com/c"])
        #expect(session.windows.map(\.isNormal) == [true, true])
    }

    @Test func aLaterIndexMovesATab() throws {
        var writer = twoWindows()
        writer.tabIndex(tab: 11, 2)
        let session = try #require(ChromiumSession(data: writer.data))
        #expect(session.windows[0].tabs.map(\.id) == [12, 11])
    }

    @Test func aPinnedTabIsMarkedUntilUnpinned() throws {
        var writer = twoWindows()
        writer.pinned(tab: 11, true)
        writer.pinned(tab: 21, true)
        writer.pinned(tab: 21, false)
        let session = try #require(ChromiumSession(data: writer.data))
        #expect(session.windows[0].tabs.map(\.isPinned) == [true, false])
        #expect(session.windows[1].tabs.map(\.isPinned) == [false])
    }

    @Test func groupedTabsNameTheirGroupAndItsTitle() throws {
        var writer = twoWindows()
        writer.tabGroup(tab: 11, high: 0x0123_4567_89AB_CDEF, low: 0x0F)
        writer.tabGroup(tab: 12, high: 0x0123_4567_89AB_CDEF, low: 0x0F)
        writer.groupMetadata(high: 0x0123_4567_89AB_CDEF, low: 0x0F, title: "Reading")
        writer.tabGroup(tab: 21, high: 1, low: 2)
        let session = try #require(ChromiumSession(data: writer.data))
        let id = "0123456789ABCDEF000000000000000F"
        #expect(session.windows[0].tabs.map(\.groupID) == [id, id])
        #expect(session.windows[0].groups == [ChromiumSession.Group(id: id, title: "Reading")])
        #expect(session.windows[1].groups == [ChromiumSession.Group(id: "00000000000000010000000000000002", title: "")])
    }

    @Test func theSelectedNavigationEntryGivesTheTabItsPage() throws {
        var writer = twoWindows()
        writer.navigation(tab: 11, index: 1, url: "https://example.com/a2", title: "A2")
        writer.navigation(tab: 11, index: 2, url: "https://example.com/a3", title: "A3")
        writer.selectedNavigation(tab: 11, 1)
        writer.navigation(tab: 12, index: 0, url: "https://example.com/b0", title: "B0")
        let session = try #require(ChromiumSession(data: writer.data))
        #expect(session.windows[0].tabs.map(\.url) == ["https://example.com/a2", "https://example.com/b0"])
        #expect(session.windows[0].tabs.map(\.title) == ["A2", "B0"])
    }

    @Test func aTabWithoutEntriesIsLeftOut() throws {
        var writer = twoWindows()
        writer.tabWindow(tab: 13, window: 1)
        writer.tabIndex(tab: 13, 2)
        let session = try #require(ChromiumSession(data: writer.data))
        #expect(session.windows[0].tabs.map(\.id) == [11, 12])
    }

    @Test func closedTabsAndWindowsAreLeftOut() throws {
        var writer = twoWindows()
        writer.tabClosed(12)
        writer.windowClosed(2)
        let session = try #require(ChromiumSession(data: writer.data))
        #expect(session.windows.map(\.id) == [1])
        #expect(session.windows[0].tabs.map(\.id) == [11])
    }

    @Test func aWindowOfAnotherTypeIsFlagged() throws {
        var writer = twoWindows()
        writer.windowType(window: 2, 1)
        let session = try #require(ChromiumSession(data: writer.data))
        #expect(session.windows.map(\.isNormal) == [true, false])
    }

    @Test func aWindowWithoutATypeIsLeftOut() throws {
        var writer = twoWindows()
        writer.tabWindow(tab: 31, window: 3)
        writer.navigation(tab: 31, index: 0, url: "https://example.com/d", title: "D")
        let session = try #require(ChromiumSession(data: writer.data))
        #expect(session.windows.map(\.id) == [1, 2])
    }

    @Test func unknownCommandsAndTheMarkerAreSkipped() throws {
        var writer = SessionWriter()
        writer.command(255, [])
        writer.command(132, [1, 2, 3, 4, 5, 6, 7, 8])
        var data = writer.data
        data.append(twoWindows().data.dropFirst(8))
        let session = try #require(ChromiumSession(data: data))
        #expect(session.windows.map(\.id) == [1, 2])
    }

    @Test func truncatedDataKeepsWhatWasRead() throws {
        let data = twoWindows().data
        // The last navigation's record is cut short, so window 2 has no entry.
        let session = try #require(ChromiumSession(data: data.prefix(data.count - 5)))
        #expect(session.windows.map(\.id) == [1])
        #expect(session.windows[0].tabs.map(\.id) == [11, 12])
        for length in 0 ..< data.count {
            _ = ChromiumSession(data: data.prefix(length))
        }
    }

    @Test func aDamagedRecordEndsTheReplay() throws {
        var writer = twoWindows()
        writer.command(0, [1, 2, 3])
        writer.tabClosed(11)
        let session = try #require(ChromiumSession(data: writer.data))
        #expect(session.windows[0].tabs.map(\.id) == [11, 12])
    }

    @Test func aBadHeaderOrAnotherVersionIsNotASession() {
        #expect(ChromiumSession(data: Data()) == nil)
        #expect(ChromiumSession(data: Data("SNSX".utf8) + twoWindows().data.dropFirst(4)) == nil)
        #expect(ChromiumSession(data: SessionWriter(version: 5).data) == nil)
        #expect(ChromiumSession(data: SessionWriter(version: 1).data) == nil)
        #expect(ChromiumSession(data: SessionWriter().data)?.windows == [])
    }

    @Test func theCurrentFileHasTheLargestNumber() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        #expect(ChromiumSession.currentFile(in: folder.url) == nil)
        for name in ["Session_99", "Session_1000", "Session_200", "Tabs_5000", "Session_x"] {
            try folder.write(Data(), to: "Sessions/\(name)")
        }
        #expect(ChromiumSession.currentFile(in: folder.url)?.lastPathComponent == "Session_1000")
    }
}
