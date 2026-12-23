import AI
import Foundation

/// Hosts whose links from other apps skip small windows. This preference stays on this Mac.
///
/// An entry is a host, which matches itself, with `www.` and its `SiteEquivalents` group, or `*.` and a host, which also matches its subdomains. Lists saved before entries could name subdomains covered them, so the first launch with this build rewrites each such host as `*.` and the host once (`exactHostsKey`).
public struct RegularWindowSites {
    static let defaultsKey = "ARCHRegularWindowSites"
    /// Set once the saved list uses `*.` for the entries that cover subdomains.
    static let exactHostsKey = "ARCHRegularWindowSitesExactHosts"
    public private(set) var hosts: [String]
    /// Where the list is read from and saved to.
    private let defaults: UserDefaults

    /// The list saved in the standard defaults, for Settings, which belongs to no session.
    public init() {
        self.init(in: .standard)
    }

    /// The list saved in `defaults`, which a session passes its own defaults as.
    init(in defaults: UserDefaults) {
        self.defaults = defaults
        hosts = []
        let saved = defaults.stringArray(forKey: Self.defaultsKey) ?? []
        let isFromEarlierBuild = !defaults.bool(forKey: Self.exactHostsKey)
        for text in saved {
            guard isFromEarlierBuild, !text.hasPrefix("*."), let host = Self.host(parsing: text) else { _ = add(text); continue }
            _ = add(Self.isExactHost(host) ? host : "*." + host)
        }
        if isFromEarlierBuild {
            if !saved.isEmpty { save() }
            defaults.set(true, forKey: Self.exactHostsKey)
        }
    }

    @discardableResult
    public mutating func add(_ text: String) -> Bool {
        guard let host = Self.host(parsing: text), !hosts.contains(host) else { return false }
        hosts.append(host)
        return true
    }

    public mutating func remove(_ host: String) { hosts.removeAll { $0 == host } }

    public func save() { defaults.set(hosts, forKey: Self.defaultsKey) }

    func contains(_ url: URL) -> Bool {
        guard let host = Self.host(from: url) else { return false }
        return hosts.contains { entry in
            let wildcard = entry.hasPrefix("*.")
            let site = wildcard ? String(entry.dropFirst(2)) : entry
            if host == site { return true }
            guard !Self.isExactHost(site), !Self.isExactHost(host) else { return false }
            return (wildcard && host.hasSuffix("." + site)) || SiteEquivalents.areSameSite(host, site)
        }
    }

    func opensInSmallWindow(_ url: URL, prefersSmallWindow: Bool, hasSiteRuleDestination: Bool) -> Bool {
        prefersSmallWindow && !hasSiteRuleDestination && !contains(url)
    }

    static func host(from url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              var host = url.host?.lowercased() else { return nil }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, !host.contains(where: { $0.isWhitespace || "*%/\\".contains($0) }) else { return nil }
        return host
    }

    /// The entry that `text` names: its host, or `*.` and its host when the text starts with `*.`, which an IP address or `localhost` drops since they have no subdomains.
    public static func host(parsing text: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let includesSubdomains = text.hasPrefix("*.")
        if includesSubdomains { text.removeFirst(2) }
        if !text.contains("://"), !text.hasPrefix("["), text.filter({ $0 == ":" }).count > 1 {
            text = "[\(text)]"
        }
        let address = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: address), url.user == nil, url.password == nil, let host = host(from: url) else { return nil }
        return includesSubdomains && !isExactHost(host) ? "*." + host : host
    }

    /// An IP address or `localhost`, which matches only itself.
    private static func isExactHost(_ host: String) -> Bool {
        host == "localhost" || host.contains(":") || host.split(separator: ".").allSatisfy { UInt8($0) != nil }
    }
}
