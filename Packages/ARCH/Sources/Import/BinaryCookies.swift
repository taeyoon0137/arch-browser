// Reads a WebKit-format `Cookies.binarycookies` file: the magic `cook`, a big-endian page count and page sizes, then the pages, each with little-endian cookie records.
import ARCHEngine
import Foundation

/// Parses a `Cookies.binarycookies` file for the browser import.
enum BinaryCookies {
    private static let magic = Data("cook".utf8)
    private static let pageHeader = Data([0x00, 0x00, 0x01, 0x00])
    /// The fixed part of a cookie record, before its strings.
    private static let recordHeaderLength = 56
    private static let secureFlag: UInt32 = 0x1
    private static let httpOnlyFlag: UInt32 = 0x4
    /// The two flag bits that hold the `SameSite` policy.
    private static let sameSiteMask: UInt32 = 0x18

    /// Returns the cookies of the file at `url` that have not expired by `now`. Throws the read's error, or `unreadableFile` when the file lacks the header.
    static func cookies(at url: URL, now: Date = Date()) throws -> [EngineCookie] {
        guard let cookies = cookies(from: try Data(contentsOf: url), now: now) else { throw ImportError.unreadableFile(url) }
        return cookies
    }

    /// Returns the cookies in `data` that have not expired by `now`, or nil when `data` lacks the magic or its page table. A page or record that runs past its bounds is left out, and the rest still come in.
    static func cookies(from data: Data, now: Date = Date()) -> [EngineCookie]? {
        let bytes = [UInt8](data)
        guard bytes.starts(with: magic), let pageCount = bigEndian(bytes, at: 4) else { return nil }
        let tableEnd = 8 + Int(pageCount) * 4
        guard tableEnd <= bytes.count else { return nil }
        var cookies: [EngineCookie] = []
        var pageStart = tableEnd
        for index in 0..<Int(pageCount) {
            guard let size = bigEndian(bytes, at: 8 + index * 4) else { break }
            let pageEnd = pageStart + Int(size)
            guard pageEnd <= bytes.count else { break }
            cookies += page(bytes[pageStart..<pageEnd], now: now)
            pageStart = pageEnd
        }
        return cookies
    }

    /// The cookies of one page: the page header, a little-endian cookie count, and the offset of each record from the page's start.
    private static func page(_ page: ArraySlice<UInt8>, now: Date) -> [EngineCookie] {
        let start = page.startIndex
        guard page.starts(with: pageHeader), let count = littleEndian(page, at: start + 4) else { return [] }
        var cookies: [EngineCookie] = []
        for index in 0..<Int(count) {
            guard let offset = littleEndian(page, at: start + 8 + index * 4) else { break }
            let recordStart = start + Int(offset)
            guard let size = littleEndian(page, at: recordStart), Int(size) >= recordHeaderLength, recordStart + Int(size) <= page.endIndex,
                  let cookie = record(page[recordStart..<(recordStart + Int(size))], now: now) else { continue }
            cookies.append(cookie)
        }
        return cookies
    }

    /// One record: its size, flags at 8, the offsets of the domain, name, path, and value at 16 to 28, and the expiry at 40 as a little-endian double counting seconds since 2001-01-01 UTC. Returns nil for a damaged record or an expired cookie.
    private static func record(_ record: ArraySlice<UInt8>, now: Date) -> EngineCookie? {
        let start = record.startIndex
        guard let flags = littleEndian(record, at: start + 8),
              let domain = string(record, field: 16), let name = string(record, field: 20),
              let path = string(record, field: 24), let value = string(record, field: 28),
              let expiryBits = littleEndian64(record, at: start + 40) else { return nil }
        let seconds = Double(bitPattern: expiryBits)
        var expires: Date?
        if seconds.isFinite, seconds > 0 {
            let date = Date(timeIntervalSinceReferenceDate: seconds)
            guard date > now else { return nil }
            expires = date
        }
        return EngineCookie(name: name, value: value, domain: domain, path: path.isEmpty ? "/" : path, expires: expires,
                            isSecure: flags & secureFlag != 0, isHTTPOnly: flags & httpOnlyFlag != 0, sameSite: sameSite(flags))
    }

    /// The `SameSite` bits: none set for `None`, 0x08 for `Lax`, both for `Strict`, and 0x10 alone when the cookie names no policy.
    private static func sameSite(_ flags: UInt32) -> EngineCookieSameSite {
        switch flags & sameSiteMask {
        case 0x00: .noRestriction
        case 0x08: .lax
        case 0x18: .strict
        default: .unspecified
        }
    }

    /// The NUL-terminated UTF-8 string at the offset stored in `field`, or nil when it runs past the record or is not UTF-8.
    private static func string(_ record: ArraySlice<UInt8>, field: Int) -> String? {
        guard let offset = littleEndian(record, at: record.startIndex + field), Int(offset) < record.count else { return nil }
        let begin = record.startIndex + Int(offset)
        guard let end = record[begin...].firstIndex(of: 0) else { return nil }
        return String(bytes: record[begin..<end], encoding: .utf8)
    }

    private static func bigEndian(_ bytes: [UInt8], at index: Int) -> UInt32? {
        guard index >= 0, index + 4 <= bytes.count else { return nil }
        return bytes[index..<(index + 4)].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func littleEndian(_ bytes: ArraySlice<UInt8>, at index: Int) -> UInt32? {
        guard index >= bytes.startIndex, index + 4 <= bytes.endIndex else { return nil }
        return bytes[index..<(index + 4)].reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func littleEndian64(_ bytes: ArraySlice<UInt8>, at index: Int) -> UInt64? {
        guard index >= bytes.startIndex, index + 8 <= bytes.endIndex else { return nil }
        return bytes[index..<(index + 8)].reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
}
