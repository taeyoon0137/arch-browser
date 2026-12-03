// The reading list of a Chromium-format profile over synthetic LevelDB folders that a minimal writer below builds: log files with fragmented and torn records, tables with raw and Snappy-compressed blocks, deletions, overwritten keys, and damaged files.
import Foundation
import Testing
@testable import Import

@Suite struct ChromiumReadingListTests {
    @Test func aProfileWithoutTheStoreHasNoReadingList() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        #expect(try ChromiumReadingList.entries(inProfile: folder.url) == nil)
    }

    @Test func aStoreWithoutReadingListRecordsGivesAnEmptyList() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        try writeStore(folder, ["000003.log": LevelDBWriter.log([LevelDBWriter.batch(1, [(Array("reading_list-GlobalMetadata".utf8), [8, 1])])])])
        let entries = try #require(try ChromiumReadingList.entries(inProfile: folder.url))
        #expect(entries.isEmpty)
    }

    @Test func logEntriesComeOldestFirstWithDeletionsAndOverwrites() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let first = LevelDBWriter.batch(1, [
            (entryKey("https://a.example/"), entry(url: "https://a.example/", title: "A old", created: 300)),
            (entryKey("https://b.example/"), entry(url: "https://b.example/", title: "B", created: 100)),
            (entryKey("https://c.example/"), entry(url: "https://c.example/", title: "C", created: 200)),
            (Array("preferences-dt-x".utf8), [1, 2, 3]),
        ])
        let second = LevelDBWriter.batch(5, [
            (entryKey("https://c.example/"), nil),
            (entryKey("https://a.example/"), entry(url: "https://a.example/", title: "A new", created: 300)),
            (entryKey("https://d.example/", account: true), entry(url: "https://d.example/", title: "D", created: 150)),
            (entryKey("https://b.example/", account: true), entry(url: "https://b.example/", title: "B again", created: 400)),
        ])
        try writeStore(folder, ["000003.log": LevelDBWriter.log([first, second]), "LOCK": [], "CURRENT": Array("MANIFEST-000001\n".utf8)])
        let entries = try #require(try ChromiumReadingList.entries(inProfile: folder.url))
        #expect(entries.map(\.url) == ["https://b.example/", "https://d.example/", "https://a.example/"])
        #expect(entries.map(\.title) == ["B", "D", "A new"])
    }

    @Test func tablesAndLogsMergeByNewestSequence() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        // The older table: a Snappy-compressed block with copy elements, and a raw block.
        let older = LevelDBWriter.table(blocks: [
            (.snappyWithCopies, [
                (entryKey("https://example.com/one"), 1, entry(url: "https://example.com/one", title: "One", created: 10)),
                (entryKey("https://example.com/three"), 3, entry(url: "https://example.com/three", title: "Three", created: 30)),
                (entryKey("https://example.com/two"), 2, entry(url: "https://example.com/two", title: "Two old", created: 20)),
            ]),
            (.none, [
                (entryKey("https://example.org/four"), 4, entry(url: "https://example.org/four", title: "Four", created: 40)),
            ]),
        ])
        // The newer table: a literal-only Snappy block that overwrites one key and deletes another.
        let newer = LevelDBWriter.table(blocks: [
            (.snappyLiterals, [
                (entryKey("https://example.com/two"), 6, entry(url: "https://example.com/two", title: "Two new", created: 20)),
                (entryKey("https://example.org/four"), 7, nil),
            ]),
        ])
        let log = LevelDBWriter.log([
            LevelDBWriter.batch(10, [(entryKey("https://example.com/one"), nil), (entryKey("https://example.net/five"), entry(url: "https://example.net/five", title: "Five", created: 50))]),
            // An older sequence than the table's record of the same key loses, though the log is newer.
            LevelDBWriter.batch(2, [(entryKey("https://example.com/three"), entry(url: "https://example.com/three", title: "Three stale", created: 30))]),
        ])
        try writeStore(folder, ["000005.ldb": older, "000007.ldb": newer, "000009.log": log])
        let entries = try #require(try ChromiumReadingList.entries(inProfile: folder.url))
        #expect(entries.map(\.url) == ["https://example.com/two", "https://example.com/three", "https://example.net/five"])
        #expect(entries.map(\.title) == ["Two new", "Three", "Five"])
    }

    @Test func aLogRecordSpansBlocksAndATornTailIsDropped() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let longTitle = String(repeating: "t", count: 70000)
        var log = LevelDBWriter.log([
            LevelDBWriter.batch(1, [(entryKey("https://long.example/"), entry(url: "https://long.example/", title: longTitle, created: 1))]),
            LevelDBWriter.batch(2, [(entryKey("https://short.example/"), entry(url: "https://short.example/", title: "Short", created: 2))]),
        ])
        // A header that claims more bytes than the file holds, as after a crash during a write.
        log += [0, 0, 0, 0, 100, 0, 1] + [UInt8](repeating: 7, count: 10)
        try writeStore(folder, ["000003.log": log])
        let entries = try #require(try ChromiumReadingList.entries(inProfile: folder.url))
        #expect(entries.map(\.url) == ["https://long.example/", "https://short.example/"])
        #expect(entries.first?.title == longTitle)
    }

    @Test func anEntryWithoutAnAddressFieldTakesItFromItsKey() {
        var value = LevelDBWriter.protoString(2, "Title")
        value += [0x20] + LevelDBWriter.varint(5)
        let entries = ChromiumReadingList.entries(from: [entryKey("https://key.example/"): value, entryKey("https://bad.example/"): [0x0b, 1]])
        #expect(entries.map(\.url) == ["https://key.example/"])
        #expect(entries.map(\.title) == ["Title"])
    }

    @Test func snappyDecodesLiteralsAndEachCopyKind() {
        let decode = { (bytes: [UInt8]) in ChromiumLevelDB.snappyDecompress(bytes[...]) }
        #expect(decode([5, 4 << 2] + Array("hello".utf8)) == Array("hello".utf8))
        // A literal, then a one-byte-offset copy longer than its offset.
        #expect(decode([7, 2 << 2] + Array("xab".utf8) + [0x01, 2]) == Array("xababab".utf8))
        #expect(decode([8, 3 << 2] + Array("abcd".utf8) + [(3 << 2) | 2, 4, 0]) == Array("abcdabcd".utf8))
        #expect(decode([8, 3 << 2] + Array("abcd".utf8) + [(3 << 2) | 3, 4, 0, 0, 0]) == Array("abcdabcd".utf8))
        let long = [UInt8](repeating: 9, count: 100)
        #expect(decode([100, 60 << 2, 99] + long) == long)
    }

    @Test func damagedSnappyStreamsGiveNil() {
        let decode = { (bytes: [UInt8]) in ChromiumLevelDB.snappyDecompress(bytes[...]) }
        #expect(decode([4, 3 << 2, 1, 2]) == nil)
        #expect(decode([8, 0, 1, (3 << 2) | 2, 0, 0]) == nil)
        #expect(decode([8, 0, 1, (3 << 2) | 2, 5, 0]) == nil)
        #expect(decode([3, 0, 1]) == nil)
        #expect(decode([0xff, 0xff, 0xff, 0xff, 0x7f]) == nil)
        #expect(decode([]) == nil)
    }

    @Test func damagedTablesThrowWithoutCrashing() throws {
        let store = { (folder: TemporaryFolder) in ChromiumReadingList.storeFolder(inProfile: folder.url) }
        let good = LevelDBWriter.table(blocks: [(.snappyWithCopies, [(entryKey("https://example.com/"), 1, entry(url: "https://example.com/", title: "T", created: 1))])])
        var unknownCompression = LevelDBWriter.table(blocks: [(.none, [(entryKey("https://example.com/"), 1, entry(url: "https://example.com/", title: "T", created: 1))])])
        // The first data block starts the file; its compression type byte follows the block.
        unknownCompression[LevelDBWriter.firstBlockSize(unknownCompression)] = 2
        var badMagic = good
        badMagic[badMagic.count - 1] ^= 0xff
        // The first: the footer's index handle points past the end of a cut file.
        let damaged: [[UInt8]] = [Array(good.prefix(10)) + Array(good.suffix(48)), unknownCompression, badMagic, [1, 2, 3], [UInt8](repeating: 0xff, count: 200)]
        for table in damaged {
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            try writeStore(folder, ["000005.ldb": table])
            #expect(throws: ImportError.unreadableFile(store(folder))) { try ChromiumReadingList.entries(inProfile: folder.url) }
        }
        var damagedLog = LevelDBWriter.log([LevelDBWriter.batch(1, [(entryKey("https://example.com/"), entry(url: "https://example.com/", title: "T", created: 1))])])
        damagedLog[20] ^= 0xff
        for log in [damagedLog, [UInt8](repeating: 0xff, count: 40000), [UInt8](repeating: 0, count: 40000)] {
            let folder = try TemporaryFolder()
            defer { folder.remove() }
            try writeStore(folder, ["000003.log": log])
            _ = try ChromiumReadingList.entries(inProfile: folder.url)
        }
    }

    // MARK: Fixtures

    private func writeStore(_ folder: TemporaryFolder, _ files: [String: [UInt8]]) throws {
        for (name, bytes) in files {
            try folder.write(Data(bytes), to: "Sync Data/LevelDB/\(name)")
        }
    }

    private func entryKey(_ url: String, account: Bool = false) -> [UInt8] {
        Array(((account ? "A-" : "") + "reading_list-dt-" + url).utf8)
    }

    /// A `ReadingListLocal` value with an entry ID, a status, and a fixed-width field that the reader skips.
    private func entry(url: String, title: String, created: UInt64) -> [UInt8] {
        LevelDBWriter.protoString(1, url) + LevelDBWriter.protoString(2, title) + LevelDBWriter.protoString(3, url)
            + [0x20] + LevelDBWriter.varint(created) + [0x30, 1] + [0x79] + [UInt8](repeating: 0, count: 8)
    }
}

/// Writes minimal LevelDB files for the tests: write batches, log files with fragmented records, and tables with one or more data blocks.
enum LevelDBWriter {
    enum Compression {
        case none
        /// A Snappy stream of literals only.
        case snappyLiterals
        /// A Snappy stream that uses copy elements wherever an earlier run repeats.
        case snappyWithCopies
    }

    static func varint(_ value: UInt64) -> [UInt8] {
        var value = value
        var bytes: [UInt8] = []
        while value >= 0x80 {
            bytes.append(UInt8(value & 0x7f) | 0x80)
            value >>= 7
        }
        return bytes + [UInt8(value)]
    }

    static func fixed(_ value: UInt64, _ size: Int) -> [UInt8] {
        (0..<size).map { UInt8((value >> (8 * UInt64($0))) & 0xff) }
    }

    static func protoString(_ field: UInt64, _ text: String) -> [UInt8] {
        varint(field << 3 | 2) + varint(UInt64(text.utf8.count)) + Array(text.utf8)
    }

    /// A write batch: puts, or deletions where the value is nil.
    static func batch(_ sequence: UInt64, _ operations: [([UInt8], [UInt8]?)]) -> [UInt8] {
        var bytes = fixed(sequence, 8) + fixed(UInt64(operations.count), 4)
        for (key, value) in operations {
            bytes += [value == nil ? 0 : 1] + varint(UInt64(key.count)) + key
            if let value { bytes += varint(UInt64(value.count)) + value }
        }
        return bytes
    }

    /// A log file of `records`, each split into fragments at block boundaries, with zero checksums, which the reader does not check.
    static func log(_ records: [[UInt8]]) -> [UInt8] {
        let blockSize = 32768
        var file: [UInt8] = []
        for record in records {
            var rest = record[...]
            var isFirst = true
            repeat {
                let left = blockSize - file.count % blockSize
                if left < 7 {
                    file += [UInt8](repeating: 0, count: left)
                    continue
                }
                let length = min(rest.count, left - 7)
                let isLast = length == rest.count
                let type: UInt8 = isFirst ? (isLast ? 1 : 2) : (isLast ? 4 : 3)
                file += [0, 0, 0, 0] + fixed(UInt64(length), 2) + [type] + rest.prefix(length)
                rest = rest.dropFirst(length)
                isFirst = false
                if isLast { break }
            } while true
        }
        return file
    }

    /// A block of `entries` with a restart point every two entries, so that keys share prefixes.
    static func block(_ entries: [([UInt8], [UInt8])]) -> [UInt8] {
        var bytes: [UInt8] = []
        var restarts: [UInt64] = []
        var previous: [UInt8] = []
        for (index, (key, value)) in entries.enumerated() {
            var shared = 0
            if index % 2 == 0 {
                restarts.append(UInt64(bytes.count))
            } else {
                while shared < min(key.count, previous.count), key[shared] == previous[shared] { shared += 1 }
            }
            bytes += varint(UInt64(shared)) + varint(UInt64(key.count - shared)) + varint(UInt64(value.count)) + key[shared...] + value
            previous = key
        }
        if restarts.isEmpty { restarts = [0] }
        return bytes + restarts.flatMap { fixed($0, 4) } + fixed(UInt64(restarts.count), 4)
    }

    /// A table of data blocks, each a list of (user key, sequence, value or nil for a deletion), with an empty metaindex block, an index block, and the footer.
    static func table(blocks: [(Compression, [([UInt8], UInt64, [UInt8]?)])]) -> [UInt8] {
        var file: [UInt8] = []
        var index: [([UInt8], [UInt8])] = []
        func append(_ contents: [UInt8], _ compression: Compression) -> [UInt8] {
            let stored: [UInt8]
            switch compression {
            case .none: stored = contents
            case .snappyLiterals: stored = snappy(contents, copies: false)
            case .snappyWithCopies: stored = snappy(contents, copies: true)
            }
            let handle = varint(UInt64(file.count)) + varint(UInt64(stored.count))
            file += stored + [compression == .none ? 0 : 1, 0, 0, 0, 0]
            return handle
        }
        for (compression, records) in blocks {
            let entries = records.map { key, sequence, value in
                (key + fixed(sequence << 8 | (value == nil ? 0 : 1), 8), value ?? [])
            }
            index.append((entries.last?.0 ?? [], append(block(entries), compression)))
        }
        let metaindex = append(block([]), .none)
        let indexHandle = append(block(index), .none)
        var footer = metaindex + indexHandle
        footer += [UInt8](repeating: 0, count: 40 - footer.count)
        return file + footer + fixed(0xdb47_7524_8b80_fb57, 8)
    }

    /// The size of the first block in a table that `table` wrote, read from the index block's first handle.
    static func firstBlockSize(_ table: [UInt8]) -> Int {
        var footer = ByteReader(table[(table.count - 48)...])
        _ = footer.blockHandle()
        let index = footer.blockHandle()!
        let entries = ChromiumLevelDB.blockEntries(Array(table[index.offset..<(index.offset + index.size)]))!
        var handle = ByteReader(entries[0].value[...])
        return handle.blockHandle()!.size
    }

    /// A Snappy stream of `data`: literals, and with `copies` a copy element for each run of four or more bytes that repeats an earlier one, using one-byte offsets where they fit and two-byte offsets otherwise.
    static func snappy(_ data: [UInt8], copies: Bool) -> [UInt8] {
        var output = varint(UInt64(data.count))
        var literal: [UInt8] = []
        func flush() {
            var rest = literal[...]
            while !rest.isEmpty {
                let chunk = rest.prefix(60)
                output += [UInt8(chunk.count - 1) << 2] + chunk
                rest = rest.dropFirst(chunk.count)
            }
            literal = []
        }
        var position = 0
        while position < data.count {
            var best = (length: 0, offset: 0)
            if copies {
                for start in 0..<position {
                    var length = 0
                    while length < 64, position + length < data.count, data[start + length] == data[position + length] { length += 1 }
                    if length > best.length { best = (length, position - start) }
                }
            }
            guard best.length >= 4 else {
                literal.append(data[position])
                position += 1
                continue
            }
            flush()
            if best.length <= 11, best.offset < 2048 {
                output += [UInt8(best.offset >> 8) << 5 | UInt8(best.length - 4) << 2 | 1, UInt8(best.offset & 0xff)]
            } else {
                output += [UInt8(best.length - 1) << 2 | 2] + fixed(UInt64(best.offset), 2)
            }
            position += best.length
        }
        flush()
        return output
    }
}
