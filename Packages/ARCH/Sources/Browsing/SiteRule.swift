// Site rules choose the Persona and space before a covered opening makes its first request.
import AI
import Darwin
import Foundation

public struct SiteRule: Codable, Equatable, Identifiable, Sendable {
    public enum Window: String, Codable, CaseIterable, Sendable {
        case space
        case newWindow
    }

    public var id: UUID
    public var host: String
    /// Whether the rule also covers the host's subdomains, as `*.example.com` writes it. A rule covers only its host otherwise, with `www.` and the host's `SiteEquivalents` group. A rule saved before this choice existed covered its subdomains, so one without the key decodes as covering them.
    public var includesSubdomains: Bool
    public var pathPrefix: String
    public var spaceID: UUID
    public var personaID: UUID
    public var window: Window
    public var modifiedAt: Date

    public init(id: UUID = UUID(), host: String, includesSubdomains: Bool = false, pathPrefix: String = "", spaceID: UUID, personaID: UUID,
                window: Window = .space, modifiedAt: Date = Date()) {
        self.id = id
        self.host = host
        self.includesSubdomains = includesSubdomains
        self.pathPrefix = pathPrefix
        self.spaceID = spaceID
        self.personaID = personaID
        self.window = window
        self.modifiedAt = modifiedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, host, includesSubdomains, pathPrefix, spaceID, personaID, window, modifiedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        host = try container.decode(String.self, forKey: .host)
        includesSubdomains = try container.decodeIfPresent(Bool.self, forKey: .includesSubdomains) ?? true
        pathPrefix = try container.decode(String.self, forKey: .pathPrefix)
        spaceID = try container.decode(UUID.self, forKey: .spaceID)
        personaID = try container.decode(UUID.self, forKey: .personaID)
        window = try container.decode(Window.self, forKey: .window)
        modifiedAt = try container.decode(Date.self, forKey: .modifiedAt)
    }

    /// Whether the rule matches the host's subdomains: it says so, and its host is no IP address or `localhost`, which have none and keep whatever the rule says, so that a record from an earlier build stays as it was.
    public var coversSubdomains: Bool { includesSubdomains && !isAddressOrLocalhost }

    /// Whether the host is an IP address or `localhost`, which matches only itself.
    public var isAddressOrLocalhost: Bool { SiteRuleSite.isExactHost(host) }

    /// The site as the user writes and reads it: `*.` before a host that covers its subdomains, then the host, in brackets for an IPv6 address, and the path prefix.
    public var displayedSite: String {
        (coversSubdomains ? "*." : "") + (host.contains(":") ? "[\(host)]" : host) + pathPrefix
    }
}

/// A host and an optional path prefix, without a query, fragment, port, or credentials. `*.` before the host also covers its subdomains; without it the host matches itself, with `www.` and its `SiteEquivalents` group.
public struct SiteRuleSite: Equatable, Hashable, Sendable {
    public let host: String
    public let includesSubdomains: Bool
    public let pathPrefix: String

    public init(parsing text: String) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = text.contains("://") ? text : "https://\(text)"
        guard let components = URLComponents(string: address), let url = components.url,
              ["http", "https"].contains(components.scheme?.lowercased() ?? ""),
              components.user == nil, components.password == nil,
              let site = AISitePattern(parsing: address), !site.value.isEmpty,
              !site.value.contains("*"), !site.value.contains(where: \.isWhitespace), url.host != nil else {
            throw SiteRuleStore.Error.invalidSite
        }
        host = site.value
        includesSubdomains = components.host?.hasPrefix("*.") == true && !Self.isExactHost(site.value)
        var prefix = components.percentEncodedPath
        while prefix.hasSuffix("/") { prefix.removeLast() }
        pathPrefix = prefix
    }

    /// Validates the separate fields kept on disk and in sync records.
    public init(host: String, includesSubdomains: Bool = false, pathPrefix: String) throws {
        guard !host.contains(where: { "/?#@*".contains($0) }),
              pathPrefix.isEmpty || pathPrefix.hasPrefix("/"),
              !pathPrefix.contains("?"), !pathPrefix.contains("#") else { throw SiteRuleStore.Error.invalidSite }
        let authority = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        // An IP address or `localhost` has no subdomains, so a rule from before the choice existed, which covered them, keeps matching only itself.
        let wildcard = includesSubdomains && !Self.isExactHost(Self.normalizedHost(host))
        try self.init(parsing: "https://\(wildcard ? "*." : "")\(authority)\(pathPrefix)")
    }

    func matches(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let candidate = url.host.map(Self.normalizedHost) else { return false }
        let isOwnSite = sharesHost(with: candidate)
        let matchesHost = isOwnSite || (includesSubdomains && candidate.hasSuffix(".\(host)"))
        guard matchesHost else { return false }
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        return pathPrefix.isEmpty || path == pathPrefix || path.hasPrefix(pathPrefix + "/")
    }

    func sharesHost(with candidate: String) -> Bool {
        candidate == host || (!Self.isExactHost(host) && !Self.isExactHost(candidate) && SiteEquivalents.areSameSite(candidate, host))
    }

    static func normalizedHost(_ value: String) -> String {
        var host = value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    /// An IP address or `localhost`, which matches only itself.
    static func isExactHost(_ host: String) -> Bool {
        if host == "localhost" || host.contains(":") { return true }
        var address = in_addr()
        return inet_pton(AF_INET, host, &address) == 1
    }
}

public enum SiteRuleSet {
    /// The most specific matching host, counted without `www.`, then the longest path, then a rule for the address's own host over one for its `www.` form or another host of its `SiteEquivalents` group, then an exact rule over a `*.` rule. The UUID breaks ties from concurrent sync edits.
    public static func match(url: URL, rules: [SiteRule]) -> SiteRule? {
        let candidate = url.host.map(SiteRuleSite.normalizedHost)
        return rules.filter { rule in
            (try? SiteRuleSite(host: rule.host, includesSubdomains: rule.includesSubdomains, pathPrefix: rule.pathPrefix))?.matches(url) == true
        }.sorted { left, right in
            let leftLabels = SiteEquivalents.normalizedHost(left.host).split(separator: ".").count
            let rightLabels = SiteEquivalents.normalizedHost(right.host).split(separator: ".").count
            if leftLabels != rightLabels { return leftLabels > rightLabels }
            if left.pathPrefix.count != right.pathPrefix.count { return left.pathPrefix.count > right.pathPrefix.count }
            let leftIsOwn = left.host == candidate, rightIsOwn = right.host == candidate
            if leftIsOwn != rightIsOwn { return leftIsOwn }
            if left.coversSubdomains != right.coversSubdomains { return !left.coversSubdomains }
            return left.id.uuidString < right.id.uuidString
        }.first
    }
}
