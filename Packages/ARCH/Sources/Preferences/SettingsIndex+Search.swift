// The search entries of Settings ▸ Search (`SettingsIndex`), in the page's row order, with each saved shortcut by name and keyword.
import Foundation

extension SettingsIndex {
    static var search: [SettingsSearchItem] {
        let page = localized("Search")
        let shortcuts = [page, localized("Site Search Shortcuts")]
        let fixed = [
            SettingsSearchItem(id: "search.engine", title: localized("Search Engine"), path: [page, localized("Default Search")], section: .search,
                               keywords: ["Search engine", "Google", "Bing", "DuckDuckGo", "검색 엔진"],
                               detail: localized("Used when text in the command palette is not an address.")),
            SettingsSearchItem(id: "search.siteSearch", title: localized("Site Search Shortcuts"), path: shortcuts, section: .search,
                               keywords: ["Site Search", "keyword", "command palette", "사이트 검색", "키워드"],
                               detail: localized("Type a keyword and a space in the command palette to search a site.")),
            SettingsSearchItem(id: "search.addShortcut", title: localized("Add Shortcut\u{2026}"), path: shortcuts, section: .search,
                               keywords: ["Search URL", "Address", "%s", "new shortcut", "바로 가기 추가"]),
        ]
        let saved = itemsReadOnMain {
            (PreferencesWindowController.session?.siteSearch.shortcuts ?? []).map { shortcut in
                SettingsSearchItem(id: "search.shortcut.\(shortcut.id)", title: shortcut.name, path: shortcuts, section: .search,
                                   keywords: [shortcut.keyword, SiteSearchSection.site(of: shortcut.template)])
            }
        }
        return fixed + saved
    }
}
