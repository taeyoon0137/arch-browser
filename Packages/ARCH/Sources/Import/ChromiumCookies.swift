// Reads the cookies of a Chromium-format profile's `Cookies` database from a copy (see `DatabaseCopy`) and decrypts their values with the browser's Safe Storage password from the keychain.
import ARCHEngine
import CommonCrypto
import AI
import Foundation
import Security
import SQLite3

/// Reads a Chromium-format `Cookies` database for the browser import.
enum ChromiumCookies {
    /// The keychain could not give the Safe Storage password; `status` is the keychain's result code.
    struct KeychainError: Error, Equatable {
        let status: OSStatus
    }

    /// Chromium counts time in microseconds since 1601-01-01 UTC.
    private static let secondsFrom1601To1970: Double = 11_644_473_600
    /// The prefix of a value encrypted with the key derived from the Safe Storage password. Other prefixes use keys this reader does not have, and their cookies are left out.
    private static let encryptedPrefix = Data("v10".utf8)
    /// From this `meta` version on, the decrypted value starts with the SHA-256 digest of the cookie's `host_key`.
    static let hostDigestVersion = 24
    private static let hostDigestLength = Int(CC_SHA256_DIGEST_LENGTH)

    /// The browser's Safe Storage password, the generic password item with `service` and `account`. The caller passes the names from the browser's source definition. Reading it can show the keychain's own access prompt.
    static func safeStoragePassword(service: String, account: String) throws -> Data {
        LoginKeychainGuard.check("ChromiumCookies")
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecMatchLimit: kSecMatchLimitOne,
            kSecReturnData: true,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let password = result as? Data else { throw KeychainError(status: status) }
        return password
    }

    /// The AES-128 key Chromium derives from the Safe Storage password: PBKDF2-HMAC-SHA1 with the salt `saltysalt` and 1,003 rounds.
    static func key(password: Data) -> Data? {
        let salt = Data("saltysalt".utf8)
        var key = Data(count: kCCKeySizeAES128)
        let status = key.withUnsafeMutableBytes { keyBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), passwordBytes.bindMemory(to: CChar.self).baseAddress, password.count,
                                         saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count, CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), 1_003,
                                         keyBytes.bindMemory(to: UInt8.self).baseAddress, kCCKeySizeAES128)
                }
            }
        }
        return status == kCCSuccess ? key : nil
    }

    /// Runs AES-128-CBC with PKCS #7 padding and an initialization vector of 16 spaces, as Chromium does on macOS. `operation` is `kCCEncrypt` or `kCCDecrypt`. Returns nil when the input does not decrypt, as with a wrong key's padding.
    static func crypt(_ operation: Int, _ input: Data, key: Data) -> Data? {
        let iv = Data(repeating: 0x20, count: kCCBlockSizeAES128)
        var output = Data(count: input.count + kCCBlockSizeAES128)
        let capacity = output.count
        var length = 0
        let status = output.withUnsafeMutableBytes { outputBytes in
            input.withUnsafeBytes { inputBytes in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(CCOperation(operation), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding), keyBytes.baseAddress, key.count,
                                ivBytes.baseAddress, inputBytes.baseAddress, input.count, outputBytes.baseAddress, capacity, &length)
                    }
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return output.prefix(length)
    }

    /// Returns the cookies of the `Cookies` database at `databaseURL` that have not expired by now, with values decrypted with the key from `password`. A cookie whose value has another prefix or does not decrypt to text is left out. Throws `unreadableFile` when the copy cannot be read or lacks the `cookies` or `meta` table.
    static func cookies(at databaseURL: URL, password: Data) throws -> [EngineCookie] {
        let now: Date = Date()
        let unreadable = ImportError.unreadableFile(databaseURL)
        let key = key(password: password)
        return try DatabaseCopy.read(databaseURL, unreadable: unreadable) { database in
            var version = 0
            try DatabaseCopy.forEachRow(in: database, "SELECT value FROM meta WHERE key = 'version'", unreadable: unreadable) { row in
                version = Int(DatabaseCopy.text(row, 0) ?? "") ?? 0
            }
            var cookies: [EngineCookie] = []
            let query = "SELECT host_key, name, value, encrypted_value, path, expires_utc, has_expires, is_secure, is_httponly, samesite FROM cookies"
            try DatabaseCopy.forEachRow(in: database, query, unreadable: unreadable) { row in
                guard let domain = DatabaseCopy.text(row, 0), let name = DatabaseCopy.text(row, 1),
                      let value = value(row, domain: domain, key: key, version: version) else { return }
                let expiresUTC = sqlite3_column_int64(row, 5)
                var expires: Date?
                if sqlite3_column_int64(row, 6) != 0, expiresUTC > 0 {
                    let date = Date(timeIntervalSince1970: Double(expiresUTC) / 1_000_000 - secondsFrom1601To1970)
                    guard date > now else { return }
                    expires = date
                }
                cookies.append(EngineCookie(name: name, value: value, domain: domain, path: DatabaseCopy.text(row, 4) ?? "/", expires: expires,
                                            isSecure: sqlite3_column_int64(row, 7) != 0, isHTTPOnly: sqlite3_column_int64(row, 8) != 0,
                                            sameSite: sameSite(sqlite3_column_int64(row, 9))))
            }
            return cookies
        }
    }

    /// The value of the current row: the plain `value` when `encrypted_value` is empty, otherwise the decrypted one. A value stored as text gives its bytes as they are, as a blob does.
    private static func value(_ row: OpaquePointer?, domain: String, key: Data?, version: Int) -> String? {
        let count = Int(sqlite3_column_bytes(row, 3))
        guard count > 0, let bytes = sqlite3_column_blob(row, 3) else { return DatabaseCopy.text(row, 2) ?? "" }
        return decrypt(Data(bytes: bytes, count: count), domain: domain, key: key, version: version)
    }

    /// Decrypts one `encrypted_value`: drops the version prefix, decrypts the rest, and from `hostDigestVersion` on checks and drops the digest of `domain` at the start. Returns nil when any step fails.
    static func decrypt(_ encrypted: Data, domain: String, key: Data?, version: Int) -> String? {
        guard let key, encrypted.starts(with: encryptedPrefix),
              var plain = crypt(kCCDecrypt, encrypted.dropFirst(encryptedPrefix.count), key: key) else { return nil }
        if version >= hostDigestVersion {
            // The digest also tells a wrong key apart, whose output can still end in valid padding.
            guard plain.prefix(hostDigestLength) == digest(domain) else { return nil }
            plain = plain.dropFirst(hostDigestLength)
        }
        return String(data: plain, encoding: .utf8)
    }

    /// The SHA-256 digest of `domain`'s UTF-8 bytes.
    private static func digest(_ domain: String) -> Data {
        var digest = [UInt8](repeating: 0, count: hostDigestLength)
        let bytes = Array(domain.utf8)
        _ = CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return Data(digest)
    }

    /// The `samesite` column: -1 for none named, 0 for `None`, 1 for `Lax`, 2 for `Strict`.
    private static func sameSite(_ value: Int64) -> EngineCookieSameSite {
        switch value {
        case 0: .noRestriction
        case 1: .lax
        case 2: .strict
        default: .unspecified
        }
    }
}
