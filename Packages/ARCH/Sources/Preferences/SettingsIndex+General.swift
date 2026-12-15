// The search entries of Settings ▸ General and its Copy Page Address screen (`SettingsIndex`), in the page's row order.
import Foundation

extension SettingsIndex {
    static var general: [SettingsSearchItem] {
        let page = localized("General")
        let browser = [page, localized("Browser and Language")]
        let downloads = [page, localized("Downloads")]
        let imports = [page, localized("Import")]
        let updates = [page, localized("Updates")]
        let sharing = [page, localized("Sharing")]
        let copy = [page, localized("Copy Page Address")]
        return [
            SettingsSearchItem(id: "general", title: page, path: [page], section: .general,
                               keywords: ["settings", "preferences", "일반", "설정"]),
            SettingsSearchItem(id: "general.defaultBrowser", title: localized("Default Browser"), path: browser, section: .general,
                               keywords: ["Set as Default", "default browser", "기본 브라우저", "기본으로 설정"], detail: localized("Arch opens web links from other apps.")),
            SettingsSearchItem(id: "general.language", title: localized("Language"), path: browser, section: .general,
                               keywords: ["System (Default)", "English", "한국어", "Korean", "언어"], detail: localized("Arch uses this language the next time it opens.")),
            SettingsSearchItem(id: "general.relaunch", title: localized("Relaunch"), path: browser, section: .general,
                               keywords: ["restart", "다시 열기", "재시작"]),
            SettingsSearchItem(id: "general.downloadsFolder", title: localized("Save Downloads To"), path: downloads, section: .general,
                               keywords: ["Save downloads to", "download folder", "Choose", "다운로드 폴더", "다운로드"]),
            SettingsSearchItem(id: "general.askWhereToSave", title: localized("Ask Where to Save Each Download"), path: downloads, section: .general,
                               keywords: ["Ask where to save each download", "download location", "저장 위치"]),
            SettingsSearchItem(id: "general.importFromBrowser", title: localized("Import from Browser\u{2026}"), path: imports, section: .general,
                               keywords: ["Other Browsers", "import", "bookmarks", "history", "cookies", "open tabs", "browser",
                                          "가져오기", "브라우저에서 가져오기", "북마크", "방문 기록", "쿠키"],
                               detail: localized("Bookmarks, Spaces, history, open tabs, cookies, and more from another browser on this Mac. Each profile goes to a Persona you choose.")),
            SettingsSearchItem(id: "general.importFiles", title: localized("Exported Files"), path: imports, section: .general,
                               keywords: ["Choose Files", "Import Bookmarks and History", "bookmarks file", "HTML", "History database", "파일 가져오기", "내보낸 파일"],
                               detail: localized("Bookmarks exported as HTML, JSON, or a property list, or a History database.")),
            SettingsSearchItem(id: "general.soundEffects", title: localized("Play Sound Effects"), path: [page, localized("Sound")], section: .general,
                               keywords: ["Play sound effects", "sound", "audio", "소리", "효과음"],
                               detail: localized("Also follows macOS\u{2019}s \u{201C}Play user interface sound effects\u{201D} setting.")),
            SettingsSearchItem(id: "general.automaticUpdates", title: localized("Check for Updates Automatically"), path: updates, section: .general,
                               keywords: ["Check for updates automatically", "update", "업데이트", "자동 업데이트"]),
            SettingsSearchItem(id: "general.lastChecked", title: localized("Last Checked"), path: updates, section: .general,
                               keywords: ["last check", "update", "마지막 확인"]),
            SettingsSearchItem(id: "general.copyPageAddress", title: localized("Copy Page Address"), path: sharing, section: .general,
                               keywords: ["Page Address", "copy link", "URL", "share", "Plugins", "주소 복사", "공유"],
                               detail: localized("Choose how Arch copies a page\u{2019}s address.")),
            SettingsSearchItem(id: "copyPageAddress.persona", title: localized("Persona"), path: copy, section: .general, route: .copyPageAddress,
                               keywords: ["Persona / Space"], detail: localized("These choices apply to every Space in this Persona.")),
            SettingsSearchItem(id: "copyPageAddress.enabled", title: localized("Enable Copy Page Address"), path: copy, section: .general, route: .copyPageAddress,
                               keywords: ["Page Address", "turn on", "turn off", "켜기", "끄기"]),
            SettingsSearchItem(id: "copyPageAddress.markdown", title: localized("Copy as a Markdown Link"), path: copy, section: .general, route: .copyPageAddress,
                               keywords: ["Markdown", "link", "title", "마크다운", "링크"],
                               detail: localized("Copies the page title with its address, such as [Arch](https://example.com/).")),
            SettingsSearchItem(id: "copyPageAddress.privateWindows", title: localized("Allow in Private Windows"), path: copy, section: .general, route: .copyPageAddress,
                               keywords: ["private", "incognito", "개인 정보 보호 윈도우", "개인 창"],
                               detail: localized("Runs only in the private session opened from this Persona. Its private storage is deleted when that session closes.")),
            SettingsSearchItem(id: "copyPageAddress.information", title: localized("Feature Access and Information"), path: copy, section: .general, route: .copyPageAddress,
                               keywords: ["Details", "access", "permissions", "clipboard", "tabs", "권한", "클립보드"]),
            SettingsSearchItem(id: "copyPageAddress.access", title: localized("Access"), path: copy, section: .general, route: .copyPageAddress,
                               disclosures: ["copyPageAddress.information"], keywords: ["clipboard", "tab title", "address", "클립보드"]),
            SettingsSearchItem(id: "copyPageAddress.version", title: localized("Version"), path: copy, section: .general, route: .copyPageAddress,
                               disclosures: ["copyPageAddress.information"], keywords: ["버전"]),
            SettingsSearchItem(id: "copyPageAddress.source", title: localized("Built into Arch"), path: copy, section: .general, route: .copyPageAddress,
                               disclosures: ["copyPageAddress.information"], keywords: ["built-in", "origin", "기본 제공"]),
        ]
    }

    /// Entries read from the session's live data, built on the main actor, where the search always runs; elsewhere they are left out.
    static func itemsReadOnMain(_ read: @MainActor () -> [SettingsSearchItem]) -> [SettingsSearchItem] {
        Thread.isMainThread ? MainActor.assumeIsolated(read) : []
    }
}
