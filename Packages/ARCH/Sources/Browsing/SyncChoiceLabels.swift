// Settings' sync choices share Browsing's English and Korean string catalog.
import Foundation

public enum SyncChoiceLabels {
    public static var sidebar: String { localized("Sidebar") }
    public static var sidebarDetail: String { localized("Personas, Spaces, favorite tabs and folders, and pinned tabs.") }
    public static var settings: String { localized("Settings") }
    /// The settings that sync (`SyncedSettings`).
    public static var settingsDetail: String {
        localized("Appearance, tint strength, default engine, search engine, tab-closing and memory-saving delays, links from other apps, and whether to ask where downloads are saved.")
    }
    public static var siteRules: String { localized("Where Sites Open") }
    public static var siteRulesDetail: String { localized("Site rules and their Persona, Space, and window choices.") }
    public static var openTabs: String { localized("Open Tabs") }
    public static var openTabsDetail: String { localized("Share this Mac\u{2019}s open tabs and show tabs from your other Macs.") }
    public static var plugins: String { localized("Extensions and Plugins") }
    public static var pluginsDetail: String { localized("Installed plugins, their access, and non-secret settings.") }
    /// What never syncs (`docs/sync.md`, What never syncs): browsing history, website data, Keychain items, and plugin secrets and storage.
    public static var explanation: String {
        localized("These choices apply to this Mac. Turning an item off keeps its data in iCloud, except this Mac\u{2019}s open tabs. History, website data, saved keys, and plugin storage stay on this Mac.")
    }
}
