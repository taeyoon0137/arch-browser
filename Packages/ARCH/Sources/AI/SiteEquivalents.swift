// The one list of hosts that Arch treats as one site where the user sees "the same site" (`docs/plan.md`, Current State, Site equivalence). Every other host is its own site: subdomains of one domain are different sites.
import Foundation

/// Hosts that count as one site, and the comparison that uses them. A host is its own site after `normalizedHost(_:)`; only the hosts of one group below share a site. Security scopes that standards or the user define, such as cookie domains, match patterns, AI site exclusions, and the in-app agents' site scope, do not use this list.
public enum SiteEquivalents {
    /// Each group's hosts are one site, named by its first host. A host belongs to one group at most. Add a group only for hosts that serve one product to one signed-in user, and write each host as `normalizedHost(_:)` returns it.
    public static let groups: [[String]] = [
        ["api.slack.com", "app.slack.com"],
    ]

    private static let siteOfHost: [String: String] = {
        var sites: [String: String] = [:]
        for group in groups {
            guard let site = group.first else { continue }
            for host in group { sites[host] = site }
        }
        return sites
    }()

    /// A host as sites compare it: lowercase, without IPv6 brackets, the root's trailing dots, or leading `www.` labels, so that normalizing twice changes nothing.
    public static func normalizedHost(_ host: String) -> String {
        var host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        while host.hasPrefix("www."), host.count > 4 {
            host.removeFirst(4)
            while host.hasSuffix(".") { host.removeLast() }
        }
        return host
    }

    /// The site of a host: its group's first host, or the normalized host itself.
    public static func canonicalSite(for host: String) -> String {
        let host = normalizedHost(host)
        return siteOfHost[host] ?? host
    }

    /// The site of an address with a host, or nil for one without, such as a file's.
    public static func canonicalSite(of url: URL) -> String? {
        guard let host = url.host, !host.isEmpty else { return nil }
        return canonicalSite(for: host)
    }

    /// Whether two hosts are one site.
    public static func areSameSite(_ host: String, _ other: String) -> Bool {
        canonicalSite(for: host) == canonicalSite(for: other)
    }
}
