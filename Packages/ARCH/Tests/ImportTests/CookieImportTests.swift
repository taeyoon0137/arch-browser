// Cookies from synthetic files: a Chromium-format `Cookies` database whose values the test encrypts with a made-up password, and `Cookies.binarycookies` data from a small writer in the test.
import ARCHEngine
import CommonCrypto
import Foundation
import Testing
@testable import Import

@Suite struct CookieImportTests {
    private static let password = Data("made-up-password".utf8)
    private static let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    /// 2001-01-01 in microseconds since 1601, the epoch of `expires_utc`.
    private static let referenceDateUTC: Int64 = 12_622_780_800_000_000

    private static let cookiesTable = """
        CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, top_frame_site_key TEXT NOT NULL, name TEXT NOT NULL, value TEXT NOT NULL,
            encrypted_value BLOB NOT NULL, path TEXT NOT NULL, expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL, is_httponly INTEGER NOT NULL,
            last_access_utc INTEGER NOT NULL, has_expires INTEGER NOT NULL, is_persistent INTEGER NOT NULL, priority INTEGER NOT NULL, samesite INTEGER NOT NULL,
            source_scheme INTEGER NOT NULL, source_port INTEGER NOT NULL, last_update_utc INTEGER NOT NULL, source_type INTEGER NOT NULL, has_cross_site_ancestor INTEGER NOT NULL)
        """

    /// `seconds` after 2001-01-01 as `expires_utc`.
    private static func utc(_ seconds: Double) -> Int64 {
        referenceDateUTC + Int64(seconds * 1_000_000)
    }

    /// Encrypts `value` as Chromium does: the digest of `host` first from version 24 on, then AES under the `v10` prefix.
    private static func encrypt(_ value: String, host: String, version: Int, prefix: String = "v10") -> Data {
        var plain = Data(value.utf8)
        if version >= ChromiumCookies.hostDigestVersion {
            var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
            let hostBytes = Array(host.utf8)
            _ = CC_SHA256(hostBytes, CC_LONG(hostBytes.count), &digest)
            plain = Data(digest) + plain
        }
        let key = ChromiumCookies.key(password: password)!
        return Data(prefix.utf8) + ChromiumCookies.crypt(kCCEncrypt, plain, key: key)!
    }

    private static func row(_ host: String, _ name: String, value: String = "", encrypted: Data, path: String = "/", expires: Int64, hasExpires: Int = 1,
                            secure: Int = 0, httpOnly: Int = 0, sameSite: Int = -1) -> String {
        "INSERT INTO cookies VALUES (0, '\(host)', '', '\(name)', '\(value)', X'\(encrypted.map { String(format: "%02X", $0) }.joined())', '\(path)', \(expires), "
            + "\(secure), \(httpOnly), 0, \(hasExpires), \(hasExpires), 1, \(sameSite), 2, 443, 0, 0, 0)"
    }

    private static func database(_ folder: TemporaryFolder, version: Int, rows: [String]) throws -> URL {
        try folder.database("Cookies", [
            "CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR)",
            "INSERT INTO meta VALUES ('version', '\(version)'), ('last_compatible_version', '\(version)')",
            cookiesTable,
        ] + rows)
    }

    /// Known answers made outside the code under test, so that the key derivation and the cipher do not check themselves. With OpenSSL 4.1.0:
    /// - key: `openssl kdf -keylen 16 -kdfopt digest:SHA1 -kdfopt pass:made-up-password -kdfopt salt:saltysalt -kdfopt iter:1003 -binary PBKDF2 | xxd -p`,
    ///   which Python's `hashlib.pbkdf2_hmac('sha1', b'made-up-password', b'saltysalt', 1003, 16)` matches.
    /// - version 23: `printf 'value-a' | openssl enc -aes-128-cbc -K <key> -iv 20202020202020202020202020202020 | xxd -p`.
    /// - version 24: the same over the SHA-256 digest of `.a.example` (`printf '.a.example' | openssl dgst -sha256 -binary`) followed by `value-a`.
    @Test func chromiumDecryptMatchesKnownAnswers() throws {
        let key = try #require(ChromiumCookies.key(password: Self.password))
        #expect(key == Data(hex: "f8759e7f145388ca4cd8d869a219741d"))
        let version23 = Data("v10".utf8) + Data(hex: "bc825782111f4568d4f22cb2971592f7")
        #expect(ChromiumCookies.decrypt(version23, domain: ".a.example", key: key, version: 23) == "value-a")
        let version24 = Data("v10".utf8)
            + Data(hex: "b25de28cee55664adaaec4e2d62881979bec3008590299ec0a8a08dbe33fd4280f4a1bb0617e7ca5cd1426fb3a51b7da")
        #expect(ChromiumCookies.decrypt(version24, domain: ".a.example", key: key, version: 24) == "value-a")
        #expect(ChromiumCookies.decrypt(version24, domain: ".b.example", key: key, version: 24) == nil)
    }

    @Test(arguments: [23, 24])
    func chromiumValuesDecryptForEachVersion(version: Int) throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = try Self.database(folder, version: version, rows: [
            Self.row(".a.example", "kept", encrypted: Self.encrypt("value-a", host: ".a.example", version: version), path: "/p", expires: Self.utc(900_000_000),
                     secure: 1, httpOnly: 1, sameSite: 2),
            Self.row("b.example", "session", encrypted: Self.encrypt("value-b", host: "b.example", version: version), expires: 0, hasExpires: 0, sameSite: 0),
            Self.row("c.example", "expired", encrypted: Self.encrypt("value-c", host: "c.example", version: version), expires: Self.utc(700_000_000), sameSite: 1),
        ])
        let cookies = try ChromiumCookies.cookies(at: file, password: Self.password, now: Self.now).sorted { $0.name < $1.name }
        #expect(cookies == [
            EngineCookie(name: "kept", value: "value-a", domain: ".a.example", path: "/p", expires: Date(timeIntervalSinceReferenceDate: 900_000_000),
                         isSecure: true, isHTTPOnly: true, sameSite: .strict),
            EngineCookie(name: "session", value: "value-b", domain: "b.example", expires: nil, sameSite: .noRestriction),
        ])
    }

    @Test func chromiumSkipsValuesThatDoNotDecrypt() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let expires = Self.utc(900_000_000)
        let file = try Self.database(folder, version: 24, rows: [
            Self.row("a.example", "good", encrypted: Self.encrypt("ok", host: "a.example", version: 24), expires: expires, sameSite: 1),
            Self.row("a.example", "garbage", encrypted: Data("v10".utf8) + Data(repeating: 7, count: 32), expires: expires),
            Self.row("a.example", "short", encrypted: Data("v10".utf8) + Data(repeating: 7, count: 5), expires: expires),
            Self.row("a.example", "other-prefix", encrypted: Self.encrypt("ok", host: "a.example", version: 24, prefix: "v11"), expires: expires),
            Self.row("a.example", "no-prefix", encrypted: Data(repeating: 1, count: 16), expires: expires),
            Self.row("a.example", "plain", value: "plain-value", encrypted: Data(), expires: expires),
            Self.row("a.example", "other-host", encrypted: Self.encrypt("ok", host: "b.example", version: 24), expires: expires),
        ])
        let cookies = try ChromiumCookies.cookies(at: file, password: Self.password, now: Self.now).sorted { $0.name < $1.name }
        #expect(cookies.map(\.name) == ["good", "plain"])
        #expect(cookies.map(\.value) == ["ok", "plain-value"])
        #expect(cookies.map(\.sameSite) == [.lax, .unspecified])
    }

    @Test func chromiumWrongPasswordGivesNothing() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = try Self.database(folder, version: 24, rows: [
            Self.row("a.example", "good", encrypted: Self.encrypt("ok", host: "a.example", version: 24), expires: Self.utc(900_000_000)),
        ])
        #expect(try ChromiumCookies.cookies(at: file, password: Data("other".utf8), now: Self.now).isEmpty)
    }

    @Test func chromiumWithoutCookiesTableThrows() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = try folder.database("Cookies", ["CREATE TABLE meta(key LONGVARCHAR, value LONGVARCHAR)"])
        #expect(throws: ImportError.unreadableFile(file)) { try ChromiumCookies.cookies(at: file, password: Self.password) }
    }

    // MARK: - Binary cookies

    /// One cookie record as the binary format lays it out.
    private struct Record {
        var domain: String
        var name: String
        var path = "/"
        var value = "v"
        var flags: UInt32 = 0x10
        var expires: Double = 900_000_000

        var bytes: [UInt8] {
            var strings: [UInt8] = []
            var offsets: [UInt32] = []
            for text in [domain, name, path, value] {
                offsets.append(UInt32(56 + strings.count))
                strings += Array(text.utf8) + [0]
            }
            var header = little(UInt32(56 + strings.count)) + little(0) + little(flags) + little(0)
            header += offsets.flatMap(little) + [UInt8](repeating: 0, count: 8)
            header += little64(expires.bitPattern) + little64(Double(800_000_000).bitPattern)
            return header + strings
        }
    }

    private static func page(_ records: [Record]) -> [UInt8] {
        let bodies = records.map(\.bytes)
        var offset = 4 + 4 + 4 * records.count + 4
        var offsets: [UInt8] = []
        for body in bodies {
            offsets += little(UInt32(offset))
            offset += body.count
        }
        return [0x00, 0x00, 0x01, 0x00] + little(UInt32(records.count)) + offsets + [0, 0, 0, 0] + bodies.flatMap { $0 }
    }

    private static func file(_ pages: [[UInt8]]) -> Data {
        var bytes = Array("cook".utf8) + big(UInt32(pages.count))
        bytes += pages.flatMap { big(UInt32($0.count)) }
        bytes += pages.flatMap { $0 }
        // A checksum and a trailer follow the pages; the reader ignores them.
        bytes += [UInt8](repeating: 0xAB, count: 12)
        return Data(bytes)
    }

    @Test func binaryCookiesReadFlagsDatesAndPages() throws {
        let data = Self.file([
            Self.page([
                Record(domain: ".a.example", name: "plain"),
                Record(domain: "a.example", name: "secure", path: "/p", flags: 0x11),
                Record(domain: "a.example", name: "httponly", flags: 0x14),
            ]),
            Self.page([
                Record(domain: "b.example", name: "both-strict", value: "x", flags: 0x1D),
                Record(domain: "b.example", name: "lax", flags: 0x08),
                Record(domain: "b.example", name: "none", flags: 0x00),
                Record(domain: "b.example", name: "expired", expires: 700_000_000),
                Record(domain: "b.example", name: "session", expires: 0),
            ]),
        ])
        let cookies = try #require(BinaryCookies.cookies(from: data, now: Self.now))
        let expiry = Date(timeIntervalSinceReferenceDate: 900_000_000)
        #expect(cookies == [
            EngineCookie(name: "plain", value: "v", domain: ".a.example", expires: expiry),
            EngineCookie(name: "secure", value: "v", domain: "a.example", path: "/p", expires: expiry, isSecure: true),
            EngineCookie(name: "httponly", value: "v", domain: "a.example", expires: expiry, isHTTPOnly: true),
            EngineCookie(name: "both-strict", value: "x", domain: "b.example", expires: expiry, isSecure: true, isHTTPOnly: true, sameSite: .strict),
            EngineCookie(name: "lax", value: "v", domain: "b.example", expires: expiry, sameSite: .lax),
            EngineCookie(name: "none", value: "v", domain: "b.example", expires: expiry, sameSite: .noRestriction),
            EngineCookie(name: "session", value: "v", domain: "b.example", expires: nil),
        ])
    }

    @Test func binaryCookiesSurviveDamage() throws {
        let good = Self.page([Record(domain: "a.example", name: "good")])
        #expect(BinaryCookies.cookies(from: Data("nope".utf8)) == nil)
        #expect(BinaryCookies.cookies(from: Data("cook".utf8)) == nil)
        #expect(BinaryCookies.cookies(from: Data(Array("cook".utf8) + [0xFF, 0xFF, 0xFF, 0xFF])) == nil)

        // A page whose size runs past the file ends the read; the pages before it still come in.
        var truncated = [UInt8](Self.file([good, good]))
        truncated.removeLast(12 + 20)
        #expect(BinaryCookies.cookies(from: Data(truncated), now: Self.now)?.map(\.name) == ["good"])

        // A record whose offsets or size point outside the page is left out.
        var broken = Self.page([Record(domain: "a.example", name: "broken"), Record(domain: "a.example", name: "good")])
        // The first record starts after the page header, the count, two offsets, and the end marker; its domain offset is 16 bytes in.
        broken[20 + 16] = 0xFF
        broken[20 + 17] = 0xFF
        #expect(BinaryCookies.cookies(from: Self.file([broken]), now: Self.now)?.map(\.name) == ["good"])

        // Random bytes after a valid header never crash.
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var bytes = [UInt8](Self.file([good, good]))
            for _ in 0..<8 {
                bytes[Int.random(in: 8..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
            }
            _ = BinaryCookies.cookies(from: Data(bytes), now: Self.now)
        }
    }

    @Test func binaryCookiesFileThatIsNotTheFormatThrows() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = try folder.write(Data("not cookies".utf8), to: "Cookies.binarycookies")
        #expect(throws: ImportError.unreadableFile(file)) { try BinaryCookies.cookies(at: file) }
    }
}

private func little(_ value: UInt32) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian, Array.init)
}

private func little64(_ value: UInt64) -> [UInt8] {
    withUnsafeBytes(of: value.littleEndian, Array.init)
}

private func big(_ value: UInt32) -> [UInt8] {
    withUnsafeBytes(of: value.bigEndian, Array.init)
}

private extension Data {
    /// The bytes that `hex` spells, two digits each.
    init(hex: String) {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }
}
