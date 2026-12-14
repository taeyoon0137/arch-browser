// The search entries of Settings ▸ Tabs & Appearance and its Where Sites Open screen (`SettingsIndex`), in the page's row order, with each site that takes a regular window and each site rule.
import Browsing
import Foundation

extension SettingsIndex {
    static var tabsAndAppearance: [SettingsSearchItem] {
        let page = localized("Tabs & Appearance")
        let appearance = [page, localized("Appearance")]
        let links = [page, localized("Opening Links")]
        let keeping = [page, localized("Keeping Tabs")]
        let layout = [page, localized("Pinned Tab Layout")]
        let rules = [page, localized("Where Sites Open")]
        let regular = TabsAndAppearancePage.regularWindowSitesID
        let rows = "tabs.rowsInPersona"
        let fixed = [
            SettingsSearchItem(id: "tabs.appearance", title: localized("Appearance"), path: appearance, section: .tabsAndAppearance,
                               keywords: ["System", "Light", "Dark", "dark mode", "theme", "다크 모드", "모양", "테마"]),
            SettingsSearchItem(id: "tabs.spaceTint", title: localized("Space Tint"), path: appearance, section: .tabsAndAppearance,
                               keywords: ["Space tint", "Subtle", "Medium", "Strong", "tint strength", "color", "색조", "색상"]),
            SettingsSearchItem(id: "tabs.smallWindow", title: localized("Open Links from Other Apps in a Small Window"), path: links, section: .tabsAndAppearance,
                               keywords: ["Open links from other apps in a small window", "small window", "작은 창", "little window"],
                               detail: localized("When Arch is in the background.")),
            SettingsSearchItem(id: "tabs.peek", title: localized("Preview Links from Pinned and Favorite Tabs"), path: links, section: .tabsAndAppearance,
                               keywords: ["Peek", "Automatically open links from favorite tabs and pinned tabs in Peek", "Open links from pinned and favorite tabs in Peek", "preview", "미리 보기"],
                               detail: localized("Links to another site open in Peek, a temporary page preview.")),
            SettingsSearchItem(id: regular, title: localized("Sites That Open in a Regular Window"), path: links, section: .tabsAndAppearance,
                               keywords: ["Open in a Regular Window", "exceptions", "Site or URL", "regular window", "일반 창"],
                               detail: localized("Links from other apps to these sites open in a regular window. Add *. to include subdomains.")),
            SettingsSearchItem(id: "tabs.whereSitesOpen", title: localized("Where Sites Open"), path: links, section: .tabsAndAppearance,
                               keywords: ["Site Rules", "Websites", "Always Open This Site In", "사이트 규칙", "사이트가 열리는 곳"],
                               detail: localized("Choose a Space and window for matching sites. Applies across Personas.")),
            SettingsSearchItem(id: "whereSitesOpen.rules", title: localized("Where Sites Open"), path: rules, section: .tabsAndAppearance, route: .whereSitesOpen,
                               keywords: ["Add Rule", "Edit Rule", "Remove Rule", "Opens In", "Window", "In Its Space", "In a New Window", "Choose Space", "site rule", "사이트 규칙"],
                               detail: localized("New links and typed addresses for these sites open in the Space you choose.")),
            SettingsSearchItem(id: "tabs.archive", title: localized("Automatically Close Inactive Open Tabs"), path: keeping, section: .tabsAndAppearance,
                               keywords: ["Archive", "Archive open tabs", "tabs disappear", "close inactive tabs", "탭 사라짐", "보관", "Never", "After 12 Hours"],
                               detail: localized("Move inactive open tabs to the closed list. Pinned tabs, favorite tabs, and agent tabs keep their places.")),
            SettingsSearchItem(id: "tabs.whenTabsStayOpen", title: localized("When Tabs Stay Open"), path: keeping, section: .tabsAndAppearance,
                               keywords: ["active", "split view", "picture in picture", "microphone", "mic", "camera", "마이크", "카메라"]),
            SettingsSearchItem(id: "tabs.unload", title: localized("Free Memory from Pinned and Favorite Tabs"), path: keeping, section: .tabsAndAppearance,
                               keywords: ["Unload favorite tabs and pinned tabs", "Free memory from pinned and favorite tabs", "memory", "reload tabs", "메모리", "unload"],
                               detail: localized("Tabs keep their place and reload when shown again. When memory is low, Arch may also unload other hidden tabs.")),
            SettingsSearchItem(id: "tabs.tabsKeptLoaded", title: localized("Tabs Arch Keeps Loaded"), path: keeping, section: .tabsAndAppearance,
                               keywords: ["memory", "low memory", "playback", "notifications", "downloads", "developer tools", "microphone", "camera", "메모리"]),
            SettingsSearchItem(id: "tabs.tabsPerRow", title: localized("Default Tabs per Row"), path: layout, section: .tabsAndAppearance,
                               keywords: ["Pinned tabs per row", "All rows", "Other rows", "columns", "pinned tabs", "고정 탭", "열"],
                               detail: localized("Used when Arch adds a row.")),
            SettingsSearchItem(id: rows, title: localized("Rows in a Persona"), path: layout, section: .tabsAndAppearance,
                               keywords: ["Customize Rows", "Persona", "rows", "행"], detail: localized("This layout is shared by every Space in this Persona.")),
            SettingsSearchItem(id: "tabs.addRow", title: localized("Add Row"), path: layout, section: .tabsAndAppearance, disclosures: [rows],
                               keywords: ["Remove Row", "row", "행 추가", "행 삭제"], detail: localized("Removing a row moves its tabs into the remaining rows.")),
            SettingsSearchItem(id: "tabs.pictureInPicture", title: AutomaticPictureInPictureSetting.title, path: [page, localized("Video")], section: .tabsAndAppearance,
                               keywords: ["PiP", "video", "picture in picture", "Advanced", "동영상", "PIP 모드"],
                               detail: localized("Keep an eligible playing video visible when you leave its page or window. It returns to the page when you return.")),
            SettingsSearchItem(id: "tabs.engine", title: localized("Engine for New Tabs"), path: [page, localized("Page Engine")], section: .tabsAndAppearance,
                               keywords: ["Engine for new tabs", "default engine", "Chromium", "WebKit", "Advanced", "엔진"],
                               detail: localized("Applies to the next new tab.")),
        ]
        let sites = RegularWindowSites().hosts.map { host in
            SettingsSearchItem(id: TabsAndAppearancePage.regularWindowSiteID(host), title: host, path: links + [localized("Sites That Open in a Regular Window")], section: .tabsAndAppearance,
                               disclosures: [regular], keywords: ["regular window", "일반 창"])
        }
        let saved = itemsReadOnMain {
            (PreferencesWindowController.session?.siteRules.rules ?? []).map { rule in
                SettingsSearchItem(id: "whereSitesOpen.rule.\(rule.id)", title: rule.displayedSite, path: rules, section: .tabsAndAppearance, route: .whereSitesOpen,
                                   keywords: ["site rule", "사이트 규칙"])
            }
        }
        return fixed + sites + saved
    }
}
