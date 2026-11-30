// The browser presents agent browsing permission text from its English and Korean catalog.
import Plugins

extension PluginPermission {
    public var browserSummary: String {
        self == .agentBrowse ? localized("Use browser agent tools with the access you choose in Settings") : summary
    }
}

extension InstalledPlugin {
    public func browserSummary(of permission: PluginPermission) -> String {
        permission == .agentBrowse ? permission.browserSummary : summary(of: permission)
    }

    public var browserAccessSummaries: [String] {
        browserPermissionSummaries + includedSummaries + grant.sites.map(\.accessSummary) + grant.siteAccessSummaries
    }

    public var browserAccessBrief: [String]? {
        guard let sitesBrief else { return nil }
        return browserPermissionSummaries + includedSummaries + [sitesBrief] + grant.siteAccessSummaries
    }

    private var browserPermissionSummaries: [String] {
        PluginPermission.allCases.filter(grant.permissions.contains).map(browserSummary(of:))
    }
}
