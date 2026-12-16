// What the browser import brings besides the sidebar and history: the reading list, cookies, answers to websites' permission requests, and zoom levels. Each reader returns nil for a missing file and throws for one that is blocked or does not parse (see `FileAccess`).
import ARCHEngine
import Browsing
import Foundation

/// A profile's cookies, counted when the sheet shows the profile and read when Import applies it, since reading a Chromium-format browser's cookies asks the Keychain for the browser's key, which can show the Keychain's own prompt. Finding the browsers and showing the sheet never reads the Keychain.
struct CookieJar: Sendable {
    /// The cookies the file lists, before expired ones and those that do not decrypt are left out.
    let count: Int
    /// The Keychain item whose password decrypts the cookies, or nil when they need none. One import reads each item once, for all the profiles of its browser (`password(for:)`).
    var keychainItem: BrowserSource.KeychainItem? = nil
    /// Reads the cookies that have not expired, with their values, given the password of `keychainItem`.
    let read: @Sendable (Data?) throws -> [EngineCookie]

    /// Lets one of the import's Keychain reads run at a time, so that two of them never show two Keychain prompts side by side. Arch's other Keychain reads do not take it.
    private static let keychainLock = NSLock()

    /// The password of `item`, which reading it from the Keychain may ask the user for. Throws `ImportError.cookieKeyUnavailable` when the Keychain does not give it.
    static func password(for item: BrowserSource.KeychainItem) throws -> Data {
        keychainLock.lock()
        defer { keychainLock.unlock() }
        do {
            return try ChromiumCookies.safeStoragePassword(service: item.service, account: item.account)
        } catch {
            throw ImportError.cookieKeyUnavailable
        }
    }

    /// Reads each jar's cookies on the calling thread, one jar after another, with one `Passwords` for all of them, so that each Keychain item is read once for the whole import and its password is kept only until this returns.
    static func readAll(_ jars: [CookieJar], passwords: Passwords = Passwords()) -> [Result<[EngineCookie], Error>] {
        var passwords = passwords
        return jars.map { jar in Result { try passwords.cookies(of: jar) } }
    }

    /// The passwords one import has read, so that each Keychain item is read once, and a refusal is not asked again.
    struct Passwords {
        /// Reads an item's password: `CookieJar.password(for:)`, or a stand-in in tests.
        let read: @Sendable (BrowserSource.KeychainItem) throws -> Data
        private var results: [BrowserSource.KeychainItem: Result<Data, Error>] = [:]

        init(read: @escaping @Sendable (BrowserSource.KeychainItem) throws -> Data = CookieJar.password(for:)) {
            self.read = read
        }

        /// Reads `jar`'s cookies with the password of its item, read at the first jar that needs it.
        mutating func cookies(of jar: CookieJar) throws -> [EngineCookie] {
            guard let item = jar.keychainItem else { return try jar.read(nil) }
            let password = results[item] ?? Result { try read(item) }
            results[item] = password
            return try jar.read(password.get())
        }
    }
}

/// An answer the profile gave to a website's permission request.
struct ImportedPermission: Equatable {
    /// The origin as `SitePermissionStore` keys it.
    let origin: String
    let type: EnginePermissionType
    let decision: SitePermissionStore.Decision
}

extension ChromiumProfile {
    /// The `Preferences` keys under `profile.content_settings.exceptions` that answer the permission types Arch remembers.
    static let permissionKeys: [(key: String, type: EnginePermissionType)] = [
        ("media_stream_camera", .camera), ("media_stream_mic", .microphone), ("geolocation", .geolocation),
        ("notifications", .notifications), ("clipboard", .clipboard), ("midi_sysex", .midi),
    ]

    /// The profile's answers to permission requests, from `Preferences`: each exception whose pattern names one origin, such as `https://example.com:443,*`, with the setting 1 (allow) or 2 (block). Patterns with wildcards, which name many origins, and other settings, such as 3 (ask), are left out.
    func sitePermissions() throws -> [ImportedPermission]? {
        try preferences().map(Self.sitePermissions(in:))
    }

    static func sitePermissions(in preferences: [String: Any]) -> [ImportedPermission] {
        let exceptions = ((preferences["profile"] as? [String: Any])?["content_settings"] as? [String: Any])?["exceptions"] as? [String: Any] ?? [:]
        return permissionKeys.flatMap { key, type -> [ImportedPermission] in
            let entries = exceptions[key] as? [String: Any] ?? [:]
            return entries.keys.sorted().compactMap { pattern in
                let decision: SitePermissionStore.Decision
                switch (entries[pattern] as? [String: Any])?["setting"] as? Int {
                case 1: decision = .allow
                case 2: decision = .deny
                default: return nil
                }
                let primary = String(pattern.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                guard !primary.contains("*"), let url = URL(string: primary), let origin = SitePermissionStore.origin(of: url) else { return nil }
                return ImportedPermission(origin: origin, type: type, decision: decision)
            }
        }
    }

    /// The profile's zoom factors by host, from `partition.per_host_zoom_levels` in `Preferences`, where each partition maps hosts to a `zoom_level`. Chromium's factor is 1.2 raised to the level. A host in several partitions takes the first by partition name; a factor of 1 is left out.
    func zoomFactors() throws -> [String: Double]? {
        try preferences().map(Self.zoomFactors(in:))
    }

    static func zoomFactors(in preferences: [String: Any]) -> [String: Double] {
        let partitions = (preferences["partition"] as? [String: Any])?["per_host_zoom_levels"] as? [String: Any] ?? [:]
        var factors: [String: Double] = [:]
        for name in partitions.keys.sorted() {
            for (host, value) in partitions[name] as? [String: Any] ?? [:] where factors[host.lowercased()] == nil {
                guard let level = (value as? [String: Any])?["zoom_level"] as? Double ?? (value as? Double), level.isFinite else { continue }
                let factor = pow(1.2, level)
                if abs(factor - 1) >= 0.001 { factors[host.lowercased()] = factor }
            }
        }
        return factors
    }

    /// The reading list's pages with web addresses, in the order the browser added them.
    func readingList() throws -> [SidebarImport.Item]? {
        try ChromiumReadingList.entries(inProfile: folder).map { entries in entries.compactMap { SidebarImport.Item(address: $0.url, title: $0.title) } }
    }

    /// The open windows of the profile's current session file.
    func openWindows() throws -> [ImportedWindow]? {
        guard let file = ChromiumSession.currentFile(in: folder) else { return nil }
        return try FileAccess.parse(file, with: ChromiumSession.init(data:))?.importedWindows
    }

    /// The profile's cookies, counted now and decrypted with the password of `keychainItem` when read.
    func cookies(keychainItem: BrowserSource.KeychainItem) throws -> CookieJar? {
        let file = folder.appendingPathComponent("Cookies")
        return try FileAccess.read(file) { url in
            let count = try DatabaseCopy.read(url, unreadable: .unreadableFile(url)) { database in
                var count = 0
                try DatabaseCopy.forEachRow(in: database, "SELECT COUNT(*) FROM cookies", unreadable: .unreadableFile(url)) { row in
                    count = Int(DatabaseCopy.text(row, 0) ?? "") ?? 0
                }
                return count
            }
            return CookieJar(count: count, keychainItem: keychainItem) { password in
                guard let password else { throw ImportError.cookieKeyUnavailable }
                return try ChromiumCookies.cookies(at: url, password: password)
            }
        }
    }

    /// The profile's `Preferences`, nil when it is missing.
    private func preferences() throws -> [String: Any]? {
        try FileAccess.parse(folder.appendingPathComponent("Preferences")) { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

extension BookmarkFile {
    /// The reading list of WebKit-format Bookmarks.plist, the top-level list titled `com.apple.ReadingList`, in the file's order. Returns nil for a property list without `Children`.
    static func webKitReadingList(from data: Data) -> [SidebarImport.Item]? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let children = root["Children"] as? [[String: Any]] else { return nil }
        let list = children.first { $0["Title"] as? String == "com.apple.ReadingList" }?["Children"] as? [[String: Any]] ?? []
        return list.compactMap { entry in
            guard entry["WebBookmarkType"] as? String == "WebBookmarkTypeLeaf", let address = entry["URLString"] as? String else { return nil }
            return SidebarImport.Item(sourceID: entry["WebBookmarkUUID"] as? String, address: address, title: (entry["URIDictionary"] as? [String: Any])?["title"] as? String)
        }
    }
}

extension BinaryCookies {
    /// The cookies of a WebKit-format cookies file, read now, since reading it asks for nothing.
    static func jar(at url: URL) throws -> CookieJar? {
        try FileAccess.read(url) { url in
            let cookies = try cookies(at: url)
            return CookieJar(count: cookies.count) { _ in cookies }
        }
    }
}
