// Google accounts (`docs/google-accounts.md`): each Persona keeps the Google account it was using, by its index in the Persona's Google sign-in cookies, so that a Google link from outside Google's pages opens under that account rather than the first one. A tab hanging from the top of the page frame shows the account on a Google service page and switches it (`GoogleAccountTabLayer`), and Settings ▸ Websites lists each Persona's accounts.
import ARCHEngine
import Foundation
import OSLog

private let googleAccountsLog = Logger(subsystem: "xyz.taeyoon.arch", category: "GoogleAccounts")

/// Reads and writes the account index in Google service addresses.
///
/// The forms of the services listed in `services` come from Chromium's own source, which names these addresses for its shortcuts:
/// - `https://mail.google.com/mail/u/0/…` (`chrome/common/url_constants.h`),
/// - `https://drive.google.com/drive/u/0/…` (`chrome/browser/ash/file_manager/file_manager_string_util.cc`),
/// - `https://docs.google.com/{document,spreadsheets,presentation,forms}/u/0/`, `https://calendar.google.com/calendar/u/0/…`, and `https://keep.google.com/u/0/` (`chrome/browser/ui/omnibox/omnibox_pedal_implementations.cc`),
/// - and the `authuser` parameter, whose 0 is "the default (first) signed-in user in the cookie jar" (`chrome/browser/ui/lens/lens_overlay_query_controller.cc`);
///
/// or from the services' own redirects, which keep a `/u/N/` segment in these places: `play.google.com/console/u/N/`, and right after the host on `search.google.com`, `console.firebase.google.com`, `contacts.google.com`, `chat.google.com`, `sites.google.com`, `groups.google.com`, and `classroom.google.com`, and `merchants.google.com/mc/u/N/`.
///
/// Every other Google host is a service page too, read as Chromium reads any Google page's account (`components/enterprise/connectors/core/content_area_user_provider.cc` and `components/contextual_tasks/public/account_utils.h`): `authuser` first, then a `/u/N/` segment anywhere in the path. Such a page keeps a segment it has and otherwise takes `authuser`. The sign-in pages at `accounts.google.com`, the account menu's frame at `ogs.google.com`, and Google Search's own hosts (`www.google.com`, `google.com`, and their country domains, with Maps and the bot check under them) are left alone.
public enum GoogleAccountAddress {
    /// A service and the paths under which its addresses take the `/u/N/` segment.
    struct Service {
        let host: String
        /// The paths after which `u/N/` goes, each ending in `/`; `/` for a service whose segment comes first.
        let prefixes: [String]
        /// Whether the segment goes only into a prefix's own page, so that a deeper page takes `authuser` instead: Chromium names only these services' start pages.
        let segmentOnlyAtPrefix: Bool
    }

    static let services: [Service] = [
        Service(host: "mail.google.com", prefixes: ["/mail/"], segmentOnlyAtPrefix: false),
        Service(host: "drive.google.com", prefixes: ["/drive/"], segmentOnlyAtPrefix: false),
        Service(host: "calendar.google.com", prefixes: ["/calendar/"], segmentOnlyAtPrefix: false),
        Service(host: "docs.google.com", prefixes: ["/document/", "/spreadsheets/", "/presentation/", "/forms/"], segmentOnlyAtPrefix: true),
        Service(host: "keep.google.com", prefixes: ["/"], segmentOnlyAtPrefix: true),
        Service(host: "play.google.com", prefixes: ["/console/"], segmentOnlyAtPrefix: false),
        Service(host: "search.google.com", prefixes: ["/"], segmentOnlyAtPrefix: false),
        Service(host: "console.firebase.google.com", prefixes: ["/"], segmentOnlyAtPrefix: false),
        Service(host: "contacts.google.com", prefixes: ["/"], segmentOnlyAtPrefix: false),
        Service(host: "chat.google.com", prefixes: ["/"], segmentOnlyAtPrefix: false),
        Service(host: "sites.google.com", prefixes: ["/"], segmentOnlyAtPrefix: false),
        Service(host: "groups.google.com", prefixes: ["/"], segmentOnlyAtPrefix: false),
        Service(host: "classroom.google.com", prefixes: ["/"], segmentOnlyAtPrefix: false),
        Service(host: "merchants.google.com", prefixes: ["/mc/"], segmentOnlyAtPrefix: false),
    ]

    /// Google hosts that are not service pages: the sign-in pages, which pick the account themselves, and the account menu's frame.
    static let excludedHosts: Set<String> = ["accounts.google.com", "ogs.google.com"]

    /// The highest index Arch reads or writes; Google signs in far fewer accounts at once.
    static let maximumIndex = 99

    /// Who started a navigation, as far as the account rule cares.
    public enum Source: Equatable {
        /// Another site, another app, the address field, a bookmark, a pinned tab, or Arch's own controls.
        case outside
        /// A Google page other than the sign-in pages.
        case google
        /// Google's sign-in, account chooser, or consent pages at `accounts.google.com`, which pick the account themselves.
        case accounts
    }

    /// The service of `url`, an `https` address of a Google host other than the excluded ones and Google Search's: one of `services`, or for any other host a service with no prefix, whose account goes in `authuser` or a segment its address already has.
    static func service(of url: URL) -> Service? {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return nil }
        if let service = services.first(where: { $0.host == host }) { return service }
        guard isGoogleHost(host), !excludedHosts.contains(host), !isSearchHost(host) else { return nil }
        return Service(host: host, prefixes: [], segmentOnlyAtPrefix: true)
    }

    /// Whether `host` is Google Search's: `google.com` or `www.google.com`, or a country domain of either.
    static func isSearchHost(_ host: String) -> Bool {
        let labels = host.lowercased().split(separator: ".")
        let first = labels.first == "www" ? 1 : 0
        return labels.count > first && labels[first] == "google"
    }

    /// The index in a `/u/N/` segment anywhere in `path`, with the path's parts before and after it, as Chromium's `/u/(\d+)/` finds it.
    private static func anySegment(in path: String) -> (before: String, index: Int, after: String)? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return nil }
        for position in 0..<(parts.count - 2) where parts[position] == "u" {
            let value = parts[position + 1]
            guard let index = Int(value), String(index) == String(value), (0...maximumIndex).contains(index) else { continue }
            return (parts[..<position].joined(separator: "/"), index, parts[(position + 2)...].joined(separator: "/"))
        }
        return nil
    }

    /// Whether `url` is a Google service page whose account Arch keeps.
    public static func isServicePage(_ url: URL?) -> Bool {
        url.map { service(of: $0) != nil } ?? false
    }

    // https://www.google.com/supported_domains, and google.dev
    private static let domains: Set<String> = [
        "google.com", "google.ad", "google.ae", "google.com.af", "google.com.ag",
        "google.al", "google.am", "google.co.ao", "google.com.ar", "google.as",
        "google.at", "google.com.au", "google.az", "google.ba", "google.com.bd",
        "google.be", "google.bf", "google.bg", "google.com.bh", "google.bi",
        "google.bj", "google.com.bn", "google.com.bo", "google.com.br", "google.bs",
        "google.bt", "google.co.bw", "google.by", "google.com.bz", "google.ca",
        "google.cd", "google.cf", "google.cg", "google.ch", "google.ci",
        "google.co.ck", "google.cl", "google.cm", "google.cn", "google.com.co",
        "google.co.cr", "google.com.cu", "google.cv", "google.com.cy", "google.cz",
        "google.de", "google.dj", "google.dk", "google.dm", "google.com.do",
        "google.dz", "google.com.ec", "google.ee", "google.com.eg", "google.es",
        "google.com.et", "google.fi", "google.com.fj", "google.fm", "google.fr",
        "google.ga", "google.ge", "google.gg", "google.com.gh", "google.com.gi",
        "google.gl", "google.gm", "google.gr", "google.com.gt", "google.gy",
        "google.com.hk", "google.hn", "google.hr", "google.ht", "google.hu",
        "google.co.id", "google.ie", "google.co.il", "google.im", "google.co.in",
        "google.iq", "google.is", "google.it", "google.je", "google.com.jm",
        "google.jo", "google.co.jp", "google.co.ke", "google.com.kh", "google.ki",
        "google.kg", "google.co.kr", "google.com.kw", "google.kz", "google.la",
        "google.com.lb", "google.li", "google.lk", "google.co.ls", "google.lt",
        "google.lu", "google.lv", "google.com.ly", "google.co.ma", "google.md",
        "google.me", "google.mg", "google.mk", "google.ml", "google.com.mm",
        "google.mn", "google.com.mt", "google.mu", "google.mv", "google.mw",
        "google.com.mx", "google.com.my", "google.co.mz", "google.com.na", "google.com.ng",
        "google.com.ni", "google.ne", "google.nl", "google.no", "google.com.np",
        "google.nr", "google.nu", "google.co.nz", "google.com.om", "google.com.pa",
        "google.com.pe", "google.com.pg", "google.com.ph", "google.com.pk", "google.pl",
        "google.pn", "google.com.pr", "google.ps", "google.pt", "google.com.py",
        "google.com.qa", "google.ro", "google.ru", "google.rw", "google.com.sa",
        "google.com.sb", "google.sc", "google.se", "google.com.sg", "google.sh",
        "google.si", "google.sk", "google.com.sl", "google.sn", "google.so",
        "google.sm", "google.sr", "google.st", "google.com.sv", "google.td",
        "google.tg", "google.co.th", "google.com.tj", "google.tl", "google.tm",
        "google.tn", "google.to", "google.com.tr", "google.tt", "google.com.tw",
        "google.co.tz", "google.com.ua", "google.co.ug", "google.co.uk", "google.com.uy",
        "google.co.uz", "google.com.vc", "google.co.ve", "google.co.vi", "google.com.vn",
        "google.vu", "google.ws", "google.rs", "google.co.za", "google.co.zm",
        "google.co.zw", "google.cat", "google.dev",
    ]

    static func isGoogleHost(_ host: String) -> Bool {
        let labels = host.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard let google = labels.lastIndex(of: "google"), !labels.contains("") else { return false }
        return domains.contains(labels[google...].joined(separator: "."))
    }

    /// Who started a navigation from the page at `page`: the app's own load counts as outside, whatever the tab showed.
    public static func source(page: URL?, isAppLoad: Bool) -> Source {
        guard !isAppLoad, let page, ["http", "https"].contains(page.scheme?.lowercased() ?? ""), let host = page.host?.lowercased(), isGoogleHost(host) else { return .outside }
        return host == "accounts.google.com" ? .accounts : .google
    }

    /// The prefix of `service` that the path falls under, with the rest of the path after it and the index of a `u/N/` segment right after it.
    private static func split(_ path: String, of service: Service) -> (prefix: String, index: Int?, rest: String)? {
        // `/mail` is the same page as `/mail/`.
        let path = path.isEmpty ? "/" : path
        for prefix in service.prefixes {
            let bare = String(prefix.dropLast())
            guard path.hasPrefix(prefix) || path == bare || prefix == "/" else { continue }
            let rest = path == bare ? "" : String(path.dropFirst(prefix.count))
            let parts = rest.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            if parts.count >= 2, parts[0] == "u", let index = Int(parts[1]), (0...maximumIndex).contains(index), String(parts[1]) == String(index) {
                return (prefix, index, parts.count > 2 ? String(parts[2]) : "")
            }
            return (prefix, nil, rest)
        }
        return nil
    }

    /// The account index `url` names, in its `/u/N/` segment or its `authuser` parameter, or nil for a service page that names none or another address. An `authuser` that is an email address names no index.
    public static func explicitIndex(in url: URL) -> Int? {
        guard let service = service(of: url), let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let isListed = !service.prefixes.isEmpty
        if isListed, let index = split(components.percentEncodedPath, of: service)?.index { return index }
        if let value = components.queryItems?.last(where: { $0.name == "authuser" })?.value, let index = Int(value),
           (0...maximumIndex).contains(index) { return index }
        return isListed ? nil : anySegment(in: components.percentEncodedPath)?.index
    }

    /// `url` under the account `index`: in the `/u/N/` segment where the service's address has one or Chromium names one for it, else in `authuser`. With `servicePage`, the service's start page under that account in place of a deeper `/u/N/` page, since a message or folder of one account is not another's. Nil for an address that is not a service page.
    public static func address(_ url: URL, index: Int, servicePage: Bool = false) -> URL? {
        guard let service = service(of: url), (0...maximumIndex).contains(index),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if let parts = split(components.percentEncodedPath, of: service), parts.index != nil || !service.segmentOnlyAtPrefix || parts.rest.isEmpty {
            components.percentEncodedPath = parts.prefix + "u/\(index)/" + (servicePage ? "" : parts.rest)
        } else if service.prefixes.isEmpty, let segment = anySegment(in: components.percentEncodedPath) {
            components.percentEncodedPath = segment.before + "/u/\(index)/" + (servicePage ? "" : segment.after)
        } else {
            // The encoded items keep a value such as `c%2B%2B` as it is; `queryItems` would write it as `c++`, which means spaces.
            var items = (components.percentEncodedQueryItems ?? []).filter { $0.name != "authuser" }
            items.append(URLQueryItem(name: "authuser", value: String(index)))
            components.percentEncodedQueryItems = items
            return components.url
        }
        if servicePage {
            components.queryItems = nil
            components.fragment = nil
        } else {
            let items = (components.percentEncodedQueryItems ?? []).filter { $0.name != "authuser" }
            components.percentEncodedQueryItems = items.isEmpty ? nil : items
        }
        return components.url
    }

    /// Where a navigation to `url` goes so that it keeps the Persona's account `currentIndex`, or nil when it goes where it asked: an address that names no account goes to `currentIndex`, unless Google's sign-in pages started it, and one that names account 0 does too when it came from outside Google's pages. One that names another account is followed, and the commit then makes it the current one. With account 0 current nothing changes, since an address without an account opens the first one.
    public static func destination(for url: URL, currentIndex: Int, source: Source) -> URL? {
        guard currentIndex > 0, source != .accounts, service(of: url) != nil else { return nil }
        switch explicitIndex(in: url) {
        case nil: break
        case .some(0) where source == .outside: break
        default: return nil
        }
        return address(url, index: currentIndex)
    }
}

/// One account in a Persona's Google sign-in cookies, as `ListAccounts` lists it.
public struct GoogleAccount: Equatable, Sendable {
    /// Its place in the list, which is the index in `/u/N/` and `authuser`.
    public var index: Int
    public var email: String
    /// Whether its session still works: false once it expired or Google wants the password again.
    public var isValid: Bool
    /// Whether the account is only remembered in the cookies and is signed out.
    public var isSignedOut: Bool
}

/// The response of `https://accounts.google.com/ListAccounts`, read as Chromium reads it.
///
/// Chromium asks for `ListAccounts?json=standard&laf=b64bin` (`kListAccountsSuffix` and `GaiaUrls::ListAccountsURLWithSource` in `google_apis/gaia/gaia_urls.cc`), as a POST with the profile's cookies (`GaiaAuthFetcher::StartListAccounts` in `google_apis/gaia/gaia_auth_fetcher.cc`), and reads the body in `gaia::ParseBinaryListAccountsData` (`google_apis/gaia/gaia_auth_util.cc`): Base64 text, decoded forgivingly, of a `ListAccountsResponse` message (`google_apis/gaia/list_accounts_response.proto`) whose field 1 repeats `Account`, with `display_email` = 3, `valid_session` = 9, `obfuscated_id` = 10, `signed_out` = 14, and `is_verified` = 15. Chromium skips an account without an email or an identifier, takes a missing `valid_session` as valid, and keeps the list's order, the first being the primary account. The message carries no display name. The endpoint is not a documented API.
public enum GoogleAccountList {
    public static let url = URL(string: "https://accounts.google.com/ListAccounts?json=standard&laf=b64bin")!

    /// The accounts in a response body, or nil when it is not one. Each takes its place in the response's list as its index.
    public static func parse(_ body: String) -> [GoogleAccount]? {
        let text = body.filter { !$0.isWhitespace }
        // An empty body decodes to an empty message, which Chromium's parser reads as no accounts, as Google answers a profile that no account signed in to.
        if text.isEmpty { return [] }
        guard let data = decodeBase64(text) else { return nil }
        var reader = ProtoReader(data)
        var accounts: [GoogleAccount] = []
        var position = 0
        while !reader.isAtEnd {
            guard let (field, wire) = reader.key() else { return nil }
            if field == 1, wire == 2 {
                guard let bytes = reader.lengthDelimited(), let account = parseAccount(bytes, index: position) else { return nil }
                position += 1
                if let account { accounts.append(account) }
            } else if !reader.skip(wire) {
                return nil
            }
        }
        return accounts
    }

    /// One `Account`, or `.some(nil)` for one Chromium skips, or nil when the bytes are not one.
    private static func parseAccount(_ data: Data, index: Int) -> GoogleAccount?? {
        var reader = ProtoReader(data)
        var email = "", identifier = ""
        var valid: Bool?, signedOut: Bool?
        while !reader.isAtEnd {
            guard let (field, wire) = reader.key() else { return nil }
            switch (field, wire) {
            case (3, 2):
                guard let bytes = reader.lengthDelimited() else { return nil }
                email = String(decoding: bytes, as: UTF8.self)
            case (10, 2):
                guard let bytes = reader.lengthDelimited() else { return nil }
                identifier = String(decoding: bytes, as: UTF8.self)
            case (9, 0):
                guard let value = reader.varint() else { return nil }
                valid = value != 0
            case (14, 0):
                guard let value = reader.varint() else { return nil }
                signedOut = value != 0
            default:
                if !reader.skip(wire) { return nil }
            }
        }
        guard !email.isEmpty, !identifier.isEmpty else { return .some(nil) }
        return GoogleAccount(index: index, email: email, isValid: valid ?? true, isSignedOut: signedOut ?? false)
    }

    /// Base64 as Chromium's forgiving policy reads it: standard or URL-safe letters, with or without padding.
    static func decodeBase64(_ text: String) -> Data? {
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard = standard.trimmingCharacters(in: CharacterSet(charactersIn: "="))
        let remainder = standard.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 { standard += String(repeating: "=", count: 4 - remainder) }
        return Data(base64Encoded: standard)
    }

    /// Reads protocol buffer wire format: keys, varints, and length-delimited fields, skipping the rest.
    struct ProtoReader {
        private let bytes: [UInt8]
        private var offset = 0

        init(_ data: Data) { bytes = [UInt8](data) }

        var isAtEnd: Bool { offset >= bytes.count }

        mutating func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while offset < bytes.count, shift < 64 {
                let byte = bytes[offset]
                offset += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }

        mutating func key() -> (field: UInt64, wire: UInt64)? {
            guard let key = varint(), key >> 3 > 0 else { return nil }
            return (key >> 3, key & 7)
        }

        mutating func lengthDelimited() -> Data? {
            guard let length = varint(), length <= UInt64(bytes.count - offset) else { return nil }
            let end = offset + Int(length)
            defer { offset = end }
            return Data(bytes[offset..<end])
        }

        mutating func skip(_ wire: UInt64) -> Bool {
            switch wire {
            case 0: return varint() != nil
            case 1: return advance(8)
            case 2: return lengthDelimited() != nil
            case 5: return advance(4)
            default: return false
            }
        }

        private mutating func advance(_ count: Int) -> Bool {
            guard bytes.count - offset >= count else { return false }
            offset += count
            return true
        }
    }
}

/// Each Persona's current Google account and, in memory, its signed-in accounts. The session owns one. The current index of each Persona is kept in `google-accounts.json` in the app's data folder, which no sync carries; the account lists are read again after each launch.
@MainActor public final class GoogleAccounts: ObservableObject {
    // The engine creates the page before its tab exists. Hand its rewritten address to that tab exactly once.
    private let initialRequests = NSMapTable<AnyObject, NSURL>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)

    func rememberRequest(_ url: URL, for page: any EngineWebContents) {
        initialRequests.setObject(url as NSURL, forKey: page)
    }

    func takeRequest(for page: any EngineWebContents) -> URL? {
        defer { initialRequests.removeObject(forKey: page) }
        return initialRequests.object(forKey: page) as URL?
    }

    /// The defaults key of the switch in Settings ▸ Websites. On by default.
    public static let enabledKey = "GoogleAccounts.keepsAccount"

    /// What Arch knows of a Persona's accounts.
    public enum ListState: Equatable {
        case loading
        case loaded([GoogleAccount])
        /// The response could not be read: only the indices the Persona's pages showed are known.
        case unreadable
    }

    @Published public private(set) var currentIndexes: [UUID: Int] = [:]
    @Published public private(set) var lists: [UUID: ListState] = [:]
    /// When each Persona's list was last read.
    private var loadedAt: [UUID: Date] = [:]
    /// The indices that the Persona's committed service pages named in this run, which the list shows when the response could not be read.
    @Published public private(set) var seenIndexes: [UUID: Set<Int>] = [:]
    /// Personas whose cookies changed since their list was read.
    private var staleLists: Set<UUID> = []
    private var readers: [UUID: GoogleAccountListReader] = [:]
    private let fileURL: URL
    private let defaults: UserDefaults
    /// The session's runtime of a Persona for reading its list, set by the session.
    var runtime: ((UUID, EngineKind?) -> EngineRuntime?)?

    private struct File: Codable {
        var version = 1
        var personas: [String: Int]
    }

    init(directory: URL, defaults: UserDefaults = .standard) {
        fileURL = directory.appendingPathComponent("google-accounts.json")
        self.defaults = defaults
        guard let data = try? Data(contentsOf: fileURL), let file = try? JSONDecoder().decode(File.self, from: data) else { return }
        for (key, index) in file.personas {
            if let id = UUID(uuidString: key), (0...GoogleAccountAddress.maximumIndex).contains(index) { currentIndexes[id] = index }
        }
    }

    public var isEnabled: Bool {
        defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    public func currentIndex(in personaID: UUID) -> Int {
        currentIndexes[personaID] ?? 0
    }

    /// Makes `index` the Persona's current account, as a committed page that names it or the user's choice in the switcher does.
    public func setCurrentIndex(_ index: Int, in personaID: UUID) {
        guard (0...GoogleAccountAddress.maximumIndex).contains(index) else { return }
        seenIndexes[personaID, default: []].insert(index)
        guard currentIndexes[personaID] != index else { return }
        currentIndexes[personaID] = index
        save()
    }

    /// Where a tab's navigation goes to keep the Persona's account (`GoogleAccountAddress.destination(for:currentIndex:source:)`), or nil to let it go where it asked. Only a navigation of the tab's own page asks: a redirect, a move in the history, and a reload go where they lead.
    func destination(for action: EngineNavigationAction, from page: URL?, in personaID: UUID) -> URL? {
        guard isEnabled, action.isPlainGET, action.disposition == .currentTab, !action.isRedirect, !action.isHistoryNavigation else { return nil }
        return GoogleAccountAddress.destination(for: action.url, currentIndex: currentIndex(in: personaID),
                                                source: GoogleAccountAddress.source(page: page, isAppLoad: action.isAppLoad))
    }

    /// The address a page that Arch opens at `url` starts at, as a new tab or a preview: from the page whose link it is, or from outside Google's pages without one.
    func initialAddress(_ url: URL, in personaID: UUID, from sourcePage: URL? = nil) -> URL {
        guard isEnabled else { return url }
        return GoogleAccountAddress.destination(for: url, currentIndex: currentIndex(in: personaID),
                                                source: GoogleAccountAddress.source(page: sourcePage, isAppLoad: false)) ?? url
    }

    /// A service page that names its account makes it the Persona's current one, unless Arch moved the navigation to the account `requested` and the page landed on another: a service that drops the account Arch asked for and redirects to its first account does not make the first one current. Any service page reads a list not read yet or stale again.
    func didCommit(_ url: URL, in personaID: UUID, engine: EngineKind, requested: Int? = nil) {
        guard isEnabled, GoogleAccountAddress.isServicePage(url) else { return }
        if let index = GoogleAccountAddress.explicitIndex(in: url) {
            if let requested, requested != index {
                seenIndexes[personaID, default: []].insert(index)
            } else {
                setCurrentIndex(index, in: personaID)
            }
        }
        // The account tab shows only once a signed-in account is known, so a service page whose address names no account, as a document or a tab restored at launch, reads the list too.
        if staleLists.contains(personaID) || lists[personaID] == nil { refresh(personaID, engine: engine) }
    }

    /// Makes the account a service page's address names the Persona's current one, for an address that never commits a document: a service's own account switch that changes the address in the page (`history.pushState`), and an address the user typed, whose account the user chose. Returns whether the current account changed.
    @discardableResult func adoptAccount(named url: URL, in personaID: UUID) -> Bool {
        guard isEnabled, GoogleAccountAddress.isServicePage(url), let index = GoogleAccountAddress.explicitIndex(in: url),
              currentIndex(in: personaID) != index else { return false }
        setCurrentIndex(index, in: personaID)
        return true
    }

    /// The Persona's cookies changed, which can sign an account in or out: its list is read again when next needed.
    func cookiesDidChange(in personaID: UUID) {
        guard lists[personaID] != nil else { return }
        staleLists.insert(personaID)
    }

    /// Reads the Persona's accounts again through its own profile, in `engine` or the default one.
    public func refresh(_ personaID: UUID, engine: EngineKind? = nil) {
        guard readers[personaID] == nil, let runtime = runtime?(personaID, engine) else { return }
        staleLists.remove(personaID)
        if lists[personaID] == nil { lists[personaID] = .loading }
        let reader = GoogleAccountListReader(runtime: runtime) { [weak self] accounts in
            guard let self else { return }
            readers[personaID] = nil
            loadedAt[personaID] = Date()
            if let accounts {
                lists[personaID] = .loaded(accounts)
            } else {
                googleAccountsLog.notice("ListAccounts could not be read for a Persona")
                lists[personaID] = .unreadable
            }
        }
        readers[personaID] = reader
        reader.start()
    }

    /// How long a list read without a cookie change since stays current when the account list opens.
    static let listFreshness: TimeInterval = 30

    /// Reads the Persona's accounts again unless the list was read in the last `listFreshness` seconds with no cookie change since, as when the account list opens right after the page that read it.
    public func refreshIfOld(_ personaID: UUID, engine: EngineKind? = nil) {
        let now = Date()
        if !staleLists.contains(personaID), let read = loadedAt[personaID], now.timeIntervalSince(read) < Self.listFreshness, lists[personaID] != .unreadable { return }
        refresh(personaID, engine: engine)
    }

    /// Forgets a deleted Persona's current account. Returns whether the file no longer holds it.
    func removeData(ofPersona id: UUID) -> Bool {
        lists[id] = nil
        loadedAt[id] = nil
        seenIndexes[id] = nil
        guard currentIndexes.removeValue(forKey: id) != nil else { return true }
        return save()
    }

    @discardableResult private func save() -> Bool {
        let file = File(personas: Dictionary(uniqueKeysWithValues: currentIndexes.map { ($0.key.uuidString, $0.value) }))
        do {
            try JSONEncoder().encode(file).write(to: fileURL, options: .atomic)
            return true
        } catch {
            googleAccountsLog.error("Could not save google-accounts.json: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}

/// Reads one Persona's `ListAccounts` in a page of the Persona's own profile that no tab shows, so that the request carries the profile's cookies without Arch reading them. The page opens the address, then sends from its own document the POST that Chromium sends; the POST's body, or else the page's own text, is the response. The page downloads nothing, follows no address off `accounts.google.com`, and closes once it answers or after 15 seconds.
@MainActor final class GoogleAccountListReader: @preconcurrency EngineWebContentsUIDelegate, @preconcurrency EngineWebContentsNavigationDelegate, @preconcurrency EnginePageScriptDelegate {
    static let world = "ARCH.googleAccounts"
    private static let script = """
    (channel) => {
      const body = document.body ? document.body.innerText : "";
      fetch(location.href, { method: "POST", body: " ", credentials: "include", headers: { "Content-Type": "application/x-www-form-urlencoded" } })
        .then((response) => response.ok ? response.text() : null)
        .catch(() => null)
        .then((posted) => channel.send({ posted, body }));
      return null;
    }
    """

    private let runtime: EngineRuntime
    private var webContents: (any EngineWebContents)?
    private var completion: (([GoogleAccount]?) -> Void)?
    private var hasAsked = false

    init(runtime: EngineRuntime, completion: @escaping ([GoogleAccount]?) -> Void) {
        self.runtime = runtime
        self.completion = completion
    }

    func start() {
        let page = runtime.browser.createWebContents(EngineWebContentsConfiguration(initialURL: GoogleAccountList.url))
        page.uiDelegate = self
        page.navigationDelegate = self
        page.pageScriptDelegate = self
        webContents = page
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.finish(nil) }
    }

    private func finish(_ accounts: [GoogleAccount]?) {
        guard let completion else { return }
        self.completion = nil
        if let page = webContents {
            page.uiDelegate = nil
            page.navigationDelegate = nil
            page.pageScriptDelegate = nil
            runtime.browser.closeWebContents(page)
        }
        webContents = nil
        completion(accounts)
    }

    func webContents(_ webContents: any EngineWebContents, decidePolicyFor action: EngineNavigationAction) -> EngineNavigationPolicy {
        action.disposition == .currentTab && action.url.host?.lowercased() == "accounts.google.com" && action.url.scheme == "https" ? .allow : .cancel
    }

    func webContentsDidFinishLoadingDocument(_ webContents: any EngineWebContents) {
        guard webContents === self.webContents, !hasAsked else { return }
        hasAsked = true
        webContents.executeJavaScript(Self.script, inWorld: Self.world) { [weak self] result in
            if case .failure = result { self?.finish(nil) }
        }
    }

    func webContents(_ webContents: any EngineWebContents, shouldDownload url: URL, hasPage: Bool) -> Bool { false }

    func webContents(_ webContents: any EngineWebContents, didReceive message: EnginePageScriptMessage, reply: @escaping (String?) -> Void) {
        reply(nil)
        guard webContents === self.webContents, message.world == Self.world, message.isMainFrame,
              let data = message.json.data(using: .utf8),
              let answer = try? JSONDecoder().decode([String: String?].self, from: data) else { return }
        let bodies = [answer["posted"] ?? nil, answer["body"] ?? nil].compactMap { $0 }
        finish(bodies.lazy.compactMap(GoogleAccountList.parse).first)
    }

    func webContentsProcessDidTerminate(_ webContents: any EngineWebContents) {
        finish(nil)
    }
}

extension BrowserSession {
    /// `url` under the Persona's current Google account, for a page Arch opens from outside Google's pages; any other address, or one in a private session or the Agents Persona, stays as it is.
    func googleAccountAddress(_ url: URL, in personaID: Persona.ID, from sourcePage: URL? = nil) -> URL {
        guard personaID != agentOnlyPersonaID, personas.contains(where: { $0.id == personaID }) else { return url }
        return googleAccounts.initialAddress(url, in: personaID, from: sourcePage)
    }

    /// Reopens the tab's Google service page under the account `index` and makes it the Persona's current one: a `/u/N/` page goes to the service's start page for that account, a page with `authuser` keeps its address.
    public func switchGoogleAccount(of tab: Tab, to index: Int) {
        guard !tab.isPrivate, let url = tab.url, let address = GoogleAccountAddress.address(url, index: index, servicePage: true) else { return }
        googleAccounts.setCurrentIndex(index, in: tab.personaID)
        tab.webContents.navigationController.load(URLRequest(url: address))
    }
}
