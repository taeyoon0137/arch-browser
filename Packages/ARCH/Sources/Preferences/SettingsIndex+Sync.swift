// The search entries of Settings ▸ Sync (`SettingsIndex`), in the page's row order.
import Browsing
import Foundation

extension SettingsIndex {
    static var sync: [SettingsSearchItem] {
        let page = localized("Sync")
        let what = [page, localized("What Syncs")]
        let mac = [page, localized("Sync This Mac")]
        return [
            SettingsSearchItem(id: "sync.sidebar", title: SyncChoiceLabels.sidebar, path: what, section: .sync,
                               keywords: ["Choose What Syncs", "iCloud", "사이드바", "동기화"], detail: SyncChoiceLabels.sidebarDetail),
            SettingsSearchItem(id: "sync.settings", title: SyncChoiceLabels.settings, path: what, section: .sync,
                               keywords: ["iCloud", "설정 동기화"], detail: SyncChoiceLabels.settingsDetail),
            SettingsSearchItem(id: "sync.siteRules", title: SyncChoiceLabels.siteRules, path: what, section: .sync,
                               keywords: ["Site Rules", "Where sites open", "사이트 규칙"], detail: SyncChoiceLabels.siteRulesDetail),
            SettingsSearchItem(id: "sync.openTabs", title: SyncChoiceLabels.openTabs, path: what, section: .sync,
                               keywords: ["Open Tabs from Other Macs", "other Macs", "remote tabs", "다른 Mac", "열린 탭"], detail: SyncChoiceLabels.openTabsDetail),
            SettingsSearchItem(id: "sync.plugins", title: SyncChoiceLabels.plugins, path: what, section: .sync,
                               keywords: ["Plugins", "Extensions", "플러그인", "확장 프로그램"], detail: SyncChoiceLabels.pluginsDetail),
            SettingsSearchItem(id: "sync.enabled", title: localized("Sync This Mac"), path: mac, section: .sync,
                               keywords: ["Sync with iCloud", "Sync this Mac", "iCloud", "turn on sync", "iCloud 동기화"]),
            SettingsSearchItem(id: "sync.account", title: localized("iCloud Account"), path: mac, section: .sync,
                               keywords: ["account", "Available", "Unavailable", "Checking", "계정"]),
            SettingsSearchItem(id: "sync.lastSync", title: localized("Last Sync"), path: mac, section: .sync,
                               keywords: ["Last synced", "Not Synced Yet", "마지막 동기화"]),
            SettingsSearchItem(id: "sync.turnOff", title: localized("Turn Off Sync on This Mac"), path: mac, section: .sync,
                               keywords: ["pause", "stop sync", "동기화 끄기"]),
            SettingsSearchItem(id: "sync.deleteCloudData", title: localized("Delete iCloud Data\u{2026}"), path: [page, localized("iCloud Data")], section: .sync,
                               keywords: ["Advanced", "delete", "remove", "iCloud 데이터", "삭제"],
                               detail: localized("Remove Arch\u{2019}s synced data from iCloud. Each Mac keeps its local sidebar and settings.")),
        ]
    }
}
