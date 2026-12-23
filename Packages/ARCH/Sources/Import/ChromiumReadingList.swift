// The reading list of a Chromium-format profile. The browser keeps it in the profile's data type store, the LevelDB database in `Sync Data/LevelDB`, which holds it whether or not sync is on: each entry is a record under `reading_list-dt-` followed by the entry's address, or `A-reading_list-dt-` for an entry saved to the signed-in account, and each value is a `ReadingListLocal` protocol buffer (field 2 the title, 3 the address, 4 the creation time in microseconds). The records are read with a small read-only LevelDB reader over a copy of the folder: the log file's write batches and the tables' data blocks, compressed with Snappy or not, with the newest record of each key winning and deletions honoured.
import Foundation

/// Reads the reading list of a Chromium-format profile.
enum ChromiumReadingList {
    /// The key prefixes of reading list entries: the local store's, then the account store's.
    static let entryPrefixes = ["reading_list-dt-", "A-reading_list-dt-"].map { Array($0.utf8) }

    /// The reading list store of the profile at `folder`.
    static func storeFolder(inProfile folder: URL) -> URL {
        folder.appendingPathComponent("Sync Data", isDirectory: true).appendingPathComponent("LevelDB", isDirectory: true)
    }

    /// The reading list entries of a profile folder, or nil when the profile has no reading list store. The entries come in the order they were added, oldest first, from both the local store and the account store; an address in both comes once, at its earlier time. A store without reading list records gives an empty list. Throws `ImportError.blockedByPrivacy` or `.notPermitted` for a store macOS or its permissions keep closed, and `ImportError.unreadableReadingList` for one whose files are damaged, use a compression Arch does not read, or keep changing while they are copied.
    static func entries(inProfile folder: URL) throws -> [(url: String, title: String)]? {
        let store = storeFolder(inProfile: folder)
        return try FileAccess.read(store) { store in
            try withCopy(of: store) { copy in
                guard let records = ChromiumLevelDB.latestValues(in: copy, keyPrefixes: entryPrefixes) else { throw ImportError.unreadableReadingList }
                return entries(from: records)
            }
        }
    }

    /// The entries that the store's records hold, oldest first. A record whose value does not parse or carries no address is left out; a record without a creation time sorts first. Entries with the same time keep the order of their keys.
    static func entries(from records: [[UInt8]: [UInt8]]) -> [(url: String, title: String)] {
        var found: [(url: String, title: String, created: Int64, key: [UInt8])] = []
        for (key, value) in records {
            guard let prefix = entryPrefixes.first(where: { key.starts(with: $0) }), let entry = ReadingListLocal(value) else { continue }
            let url = entry.url ?? String(decoding: key.dropFirst(prefix.count), as: UTF8.self)
            guard !url.isEmpty else { continue }
            found.append((url, entry.title ?? "", entry.creationTime ?? 0, key))
        }
        found.sort { $0.created != $1.created ? $0.created < $1.created : $0.key.lexicographicallyPrecedes($1.key) }
        var seen = Set<String>()
        return found.filter { seen.insert($0.url).inserted }.map { ($0.url, $0.title) }
    }

    /// How many times `withCopy` copies the store before it gives up on one whose files the browser keeps replacing.
    private static let copyAttempts = 3

    /// Runs `body` on a copy of the LevelDB folder `store` in a new temporary folder, and deletes the copy afterward. The browser may hold the database open and locked, so its files are copied rather than opened in place; `LOCK` is left out. A compaction can delete a file between the listing and its copy: the folder is then copied again, up to `copyAttempts` times. The copy stays inside the locked directory across retries.
    private static func withCopy<Value>(of store: URL, _ body: (URL) throws -> Value) throws -> Value {
        let files = FileManager.default
        let (folder, descriptor) = try DatabaseCopy.temporaryFolder()
        defer {
            try? files.removeItem(at: folder)
            close(descriptor)
        }
        let copy = folder.appendingPathComponent("store", isDirectory: true)
        for _ in 0..<copyAttempts {
            try? files.removeItem(at: copy)
            try files.createDirectory(at: copy, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let names = try files.contentsOfDirectory(atPath: store.path).filter { ChromiumLevelDB.isDatabaseFile($0) }
            var isComplete = true
            for name in names {
                let source = store.appendingPathComponent(name)
                do {
                    try files.copyItem(at: source, to: copy.appendingPathComponent(name))
                } catch where !files.fileExists(atPath: source.path) {
                    isComplete = false
                    break
                }
            }
            if isComplete { return try body(copy) }
        }
        throw ImportError.unreadableReadingList
    }
}

/// The fields of a `ReadingListLocal` protocol buffer that the import reads.
struct ReadingListLocal: Equatable {
    var title: String?
    var url: String?
    /// Microseconds since 1970.
    var creationTime: Int64?

    /// Parses `bytes`, or returns nil when they are not a well-formed protocol buffer.
    init?(_ bytes: [UInt8]) {
        var reader = ByteReader(bytes[...])
        while !reader.isAtEnd {
            guard let tag = reader.varint() else { return nil }
            let field = tag >> 3
            switch tag & 7 {
            case 0:
                guard let value = reader.varint() else { return nil }
                if field == 4 { creationTime = Int64(bitPattern: value) }
            case 1:
                guard reader.take(8) != nil else { return nil }
            case 2:
                guard let length = reader.length(), let value = reader.take(length) else { return nil }
                if field == 2 { title = String(decoding: value, as: UTF8.self) }
                if field == 3 { url = String(decoding: value, as: UTF8.self) }
            case 5:
                guard reader.take(4) != nil else { return nil }
            default:
                return nil
            }
        }
    }
}

/// A minimal read-only reader of a LevelDB folder: the log files and the sorted tables. It reads every log and table file in the folder rather than following the manifest; an older file that a compaction left behind holds older sequence numbers, which the newest record outranks. Damaged data stops the read with nil, except a log's torn last record, which LevelDB itself drops after a crash.
enum ChromiumLevelDB {
    /// The table footer's magic number.
    private static let tableMagic: UInt64 = 0xdb47_7524_8b80_fb57
    /// The size of a log block.
    private static let logBlockSize = 32768
    /// The size of a log record's header: checksum, length, and type.
    private static let logHeaderSize = 7
    /// The largest block Arch decompresses, so that a damaged length cannot claim much memory.
    private static let largestBlock = 64 << 20

    static func isDatabaseFile(_ name: String) -> Bool {
        [".log", ".ldb", ".sst"].contains { name.hasSuffix($0) }
    }

    /// The newest value of each key in `folder` that starts with one of `keyPrefixes`, leaving out keys whose newest record is a deletion. Returns nil when a file cannot be read or is damaged.
    static func latestValues(in folder: URL, keyPrefixes: [[UInt8]]) -> [[UInt8]: [UInt8]]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return nil }
        var latest: [[UInt8]: (sequence: UInt64, value: [UInt8]?)] = [:]
        let keep: (Record) -> Void = { record in
            guard keyPrefixes.contains(where: { record.key.starts(with: $0) }) else { return }
            if let current = latest[record.key], current.sequence > record.sequence { return }
            latest[record.key] = (record.sequence, record.value)
        }
        for name in names.sorted() where isDatabaseFile(name) {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            let bytes = [UInt8](data)
            if name.hasSuffix(".log") {
                guard let records = logRecords(bytes) else { return nil }
                records.forEach(keep)
            } else {
                guard let records = tableRecords(bytes) else { return nil }
                records.forEach(keep)
            }
        }
        return latest.compactMapValues(\.value)
    }

    /// One record of the database: a key's value, or its deletion when `value` is nil.
    struct Record: Equatable {
        let key: [UInt8]
        let sequence: UInt64
        let value: [UInt8]?
    }

    // MARK: Log files

    /// The records of a log file's write batches. A record torn at the end of the file is dropped, as LevelDB drops it when it recovers. Anything else that does not parse may hold a deletion, so it stops the read with nil.
    static func logRecords(_ bytes: [UInt8]) -> [Record]? {
        var records: [Record] = []
        var fragments: [UInt8]?
        var position = 0
        while position < bytes.count {
            let blockLeft = logBlockSize - position % logBlockSize
            if blockLeft < logHeaderSize {
                position += blockLeft
                continue
            }
            guard position + logHeaderSize <= bytes.count else { break }
            let length = Int(bytes[position + 4]) | Int(bytes[position + 5]) << 8
            let type = bytes[position + 6]
            let start = position + logHeaderSize
            let nextBlock = position + blockLeft
            if length > blockLeft - logHeaderSize, nextBlock < bytes.count { return nil }
            guard start + length <= bytes.count else { break }
            position = start + length
            let payload = bytes[start..<start + length]
            switch type {
            case 1:
                fragments = nil
                guard let batch = batchRecords(payload) else { return nil }
                records += batch
            case 2:
                fragments = Array(payload)
            case 3:
                fragments?.append(contentsOf: payload)
            case 4:
                guard let whole = fragments.map({ $0 + payload }), let batch = batchRecords(whole[...]) else { return nil }
                records += batch
                fragments = nil
            default:
                // An empty record of type zero is preallocated space: LevelDB skips the rest of the block.
                guard type == 0, length == 0 else { return nil }
                fragments = nil
                position = nextBlock
            }
        }
        return records
    }

    /// The records of one write batch: an eight-byte sequence number and a four-byte count, then each put (type 1, key, value) or deletion (type 0, key), numbered from the batch's sequence. Returns nil for a batch that does not parse to its count.
    static func batchRecords(_ batch: ArraySlice<UInt8>) -> [Record]? {
        var reader = ByteReader(batch)
        guard let sequence = reader.fixed64(), let count = reader.fixed32() else { return nil }
        var records: [Record] = []
        for index in 0..<UInt64(count) {
            guard let type = reader.byte(), let keyLength = reader.length(), let key = reader.take(keyLength) else { return nil }
            switch type {
            case 1:
                guard let valueLength = reader.length(), let value = reader.take(valueLength) else { return nil }
                records.append(Record(key: Array(key), sequence: sequence &+ index, value: Array(value)))
            case 0:
                records.append(Record(key: Array(key), sequence: sequence &+ index, value: nil))
            default:
                return nil
            }
        }
        return records
    }

    // MARK: Tables

    /// The records of a sorted table: the footer's index block handle, then each data block the index names.
    static func tableRecords(_ bytes: [UInt8]) -> [Record]? {
        let footerSize = 48
        guard bytes.count >= footerSize else { return nil }
        var footer = ByteReader(bytes[(bytes.count - footerSize)...])
        guard footer.blockHandle() != nil, let index = footer.blockHandle() else { return nil }
        var magicReader = ByteReader(bytes[(bytes.count - 8)...])
        guard magicReader.fixed64() == tableMagic, let indexBlock = block(bytes, index), let handles = blockEntries(indexBlock) else { return nil }
        var records: [Record] = []
        for (_, handleBytes) in handles {
            var handleReader = ByteReader(handleBytes[...])
            guard let handle = handleReader.blockHandle(), let dataBlock = block(bytes, handle), let entries = blockEntries(dataBlock) else { return nil }
            for (internalKey, value) in entries {
                guard internalKey.count >= 8 else { return nil }
                var tagReader = ByteReader(internalKey[(internalKey.count - 8)...])
                guard let tag = tagReader.fixed64() else { return nil }
                let key = Array(internalKey[..<(internalKey.count - 8)])
                switch tag & 0xff {
                case 1: records.append(Record(key: key, sequence: tag >> 8, value: value))
                case 0: records.append(Record(key: key, sequence: tag >> 8, value: nil))
                default: return nil
                }
            }
        }
        return records
    }

    /// The contents of the block at `handle`: the block is followed by a one-byte compression type (0 none, 1 Snappy) and a checksum. Returns nil for a block outside the file or with another compression.
    static func block(_ bytes: [UInt8], _ handle: (offset: Int, size: Int)) -> [UInt8]? {
        guard handle.offset >= 0, handle.size >= 0, handle.size <= bytes.count, handle.offset <= bytes.count - handle.size - 5 else { return nil }
        let contents = bytes[handle.offset..<(handle.offset + handle.size)]
        switch bytes[handle.offset + handle.size] {
        case 0: return Array(contents)
        case 1: return snappyDecompress(contents)
        default: return nil
        }
    }

    /// The key-value entries of a block. Each entry stores the length of the key prefix it shares with the previous key, the length of the rest, and the value's length; the block ends with the restart offsets and their four-byte count, which a full scan does not need.
    static func blockEntries(_ block: [UInt8]) -> [(key: [UInt8], value: [UInt8])]? {
        guard block.count >= 4 else { return nil }
        var countReader = ByteReader(block[(block.count - 4)...])
        guard let restarts = countReader.fixed32(), Int(restarts) <= (block.count - 4) / 4 else { return nil }
        var reader = ByteReader(block[..<(block.count - 4 - Int(restarts) * 4)])
        var entries: [(key: [UInt8], value: [UInt8])] = []
        var key: [UInt8] = []
        while !reader.isAtEnd {
            guard let shared = reader.length(), let unshared = reader.length(), let valueLength = reader.length(),
                  shared <= key.count, let rest = reader.take(unshared), let value = reader.take(valueLength) else { return nil }
            key = Array(key[..<shared]) + rest
            entries.append((key, Array(value)))
        }
        return entries
    }

    // MARK: Snappy

    /// Decompresses a Snappy stream: the uncompressed length as a varint, then literal and copy elements. Returns nil for a damaged stream, such as a copy reaching before the start or output that does not match the stated length.
    static func snappyDecompress(_ input: ArraySlice<UInt8>) -> [UInt8]? {
        var reader = ByteReader(input)
        guard let length = reader.length(), length <= largestBlock else { return nil }
        var output: [UInt8] = []
        output.reserveCapacity(length)
        while !reader.isAtEnd {
            guard let tag = reader.byte() else { return nil }
            let count: Int
            let offset: Int
            switch tag & 3 {
            case 0:
                var literal = Int(tag >> 2)
                if literal >= 60 {
                    guard let extra = reader.take(literal - 59) else { return nil }
                    literal = extra.reversed().reduce(0) { $0 << 8 | Int($1) }
                }
                guard let bytes = reader.take(literal + 1), output.count + bytes.count <= length else { return nil }
                output += bytes
                continue
            case 1:
                guard let low = reader.byte() else { return nil }
                count = Int((tag >> 2) & 7) + 4
                offset = Int(tag >> 5) << 8 | Int(low)
            case 2:
                guard let bytes = reader.take(2) else { return nil }
                count = Int(tag >> 2) + 1
                offset = bytes.reversed().reduce(0) { $0 << 8 | Int($1) }
            default:
                guard let bytes = reader.take(4) else { return nil }
                count = Int(tag >> 2) + 1
                offset = bytes.reversed().reduce(0) { $0 << 8 | Int($1) }
            }
            guard offset > 0, offset <= output.count, output.count + count <= length else { return nil }
            for _ in 0..<count { output.append(output[output.count - offset]) }
        }
        return output.count == length ? output : nil
    }
}

/// Reads little-endian numbers, varints, and byte runs from a slice, returning nil instead of reading past its end.
struct ByteReader {
    private let bytes: ArraySlice<UInt8>
    private var position: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        position = bytes.startIndex
    }

    var isAtEnd: Bool { position >= bytes.endIndex }

    mutating func byte() -> UInt8? {
        guard position < bytes.endIndex else { return nil }
        defer { position += 1 }
        return bytes[position]
    }

    mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
        guard count >= 0, count <= bytes.endIndex - position else { return nil }
        defer { position += count }
        return bytes[position..<(position + count)]
    }

    /// A varint of at most ten bytes.
    mutating func varint() -> UInt64? {
        var value: UInt64 = 0
        for shift in stride(from: UInt64(0), to: 70, by: 7) {
            guard let byte = byte() else { return nil }
            value |= UInt64(byte & 0x7f) << shift
            if byte < 0x80 { return value }
        }
        return nil
    }

    /// A varint used as a length, which must fit in an `Int`.
    mutating func length() -> Int? {
        varint().flatMap { $0 <= UInt64(Int32.max) ? Int($0) : nil }
    }

    /// A block handle: the block's offset and size as varints.
    mutating func blockHandle() -> (offset: Int, size: Int)? {
        guard let offset = varint(), offset <= UInt64(Int.max), let size = length() else { return nil }
        return (Int(offset), size)
    }

    mutating func fixed32() -> UInt32? {
        take(4).map { $0.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
    }

    mutating func fixed64() -> UInt64? {
        take(8).map { $0.reversed().reduce(UInt64(0)) { $0 << 8 | UInt64($1) } }
    }
}
