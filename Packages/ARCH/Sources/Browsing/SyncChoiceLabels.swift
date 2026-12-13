// Settings' sync choices share Browsing's English and Korean string catalog.
import Foundation

public enum SyncChoiceLabels {
    public static var sidebar: String { localized("Sidebar") }
    public static var sidebarDetail: String { localized("Personas, spaces, favorite tabs and folders, and pinned tabs.") }
    public static var settings: String { localized("Settings") }
    public static var siteRules: String { localized("Where sites open") }
    public static var openTabs: String { localized("Open Tabs from Other Macs") }
    public static var plugins: String { localized("Plugins") }
    /// What never syncs (`docs/sync.md`, What never syncs): browsing history, website data, Keychain items, and plugin secrets and storage.
    public static var explanation: String {
        localized("Turning an item off keeps its data in iCloud, except this Mac\u{2019}s open tabs. History, website data, saved keys, and plugin storage stay on this Mac.")
    }
}
