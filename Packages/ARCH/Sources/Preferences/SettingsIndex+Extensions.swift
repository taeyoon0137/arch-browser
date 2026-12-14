// The search entries of Settings ▸ Extensions (`SettingsIndex`), in the page's row order. An extension's own detail screen depends on what is installed, so its rows are found by their labels and open the Installed Extensions group, from which the user picks the extension.
extension SettingsIndex {
    /// The anchors that the Add Extensions row, the update row, and the first installed extension's row carry besides their own.
    static let addAnchors = ["extensions.add", "extensions.addGroup", "extensions.add.webStore", "extensions.add.file", "extensions.add.composer"]
    static let updateAnchors = ["extensions.updates", "extensions.updates.check"]
    static var installedAnchors: [String] { ["extensions.installed"] + extensions.map(\.id).filter { $0.hasPrefix("extensions.installed.") } }
    static let accessAnchors = ["extensions.touchID", "extensions.accessGroup"]

    static var extensions: [SettingsSearchItem] {
        let page = localized("Extensions")
        let add = [page, localized("Add Extensions")]
        let installed = [page, localized("Installed Extensions")]
        let onEach = localized("On each extension\u{2019}s screen under Installed Extensions.")
        let access = [page, localized("Installation and Redirect Access")]
        func item(_ id: String, _ title: String, _ path: [String], disclosures: [String] = [], keywords: [String] = [], detail: String? = nil) -> SettingsSearchItem {
            SettingsSearchItem(id: id, title: title, path: path, section: .extensions, disclosures: disclosures, keywords: keywords, detail: detail)
        }
        // Detail-screen rows open the list of installed extensions, each under an anchor of its own on the list's first row.
        func detailRow(_ title: String, keywords: [String] = []) -> SettingsSearchItem {
            item("extensions.installed.\(title)", title, installed, keywords: keywords, detail: onEach)
        }
        return [
            item("extensions", page, [page], keywords: ["Plugins", "plugin", "extension", "Web Store", "add-on", "확장 프로그램", "플러그인", "웹 스토어"],
                 detail: localized("Add extensions and custom features to Arch.")),
            item("extensions.persona", localized("Persona"), [page], keywords: ["Persona", "profile"], detail: localized("These extensions and settings apply to every Space in this Persona.")),
            item("extensions.addGroup", localized("Add Extensions"), add, keywords: ["Add Plugin", "Add a plugin", "install", "설치"]),
            item("extensions.add", localized("Add Extension"), add, keywords: ["Add Plugin", "install", "설치"]),
            item("extensions.add.webStore", localized("Install from Web Store Link\u{2026}"), add,
                 keywords: ["From the Web Store", "Install from the Web Store", "Add from the Web Store", "Web Store link", "extension ID", "웹 스토어"],
                 detail: localized("Paste an extension\u{2019}s Web Store link or extension ID. Arch downloads the package for you to review.")),
            item("extensions.add.file", localized("Install from File\u{2026}"), add, keywords: ["From a File", "Install Plugin", "zip", "crx", "folder", "파일"]),
            item("extensions.add.composer", localized("Create a Feature with AI\u{2026}"), add, keywords: ["Write One with AI", "New Feature with AI", "Plugin Writer", "AI", "plugin composer", "AI로 기능 만들기"],
                 detail: localized("Describe the feature. AI writes a plugin, then you review its permissions and code before it runs.")),
            item("extensions.updates", localized("Web Store Updates"), add, keywords: ["Check for Updates", "update", "업데이트"]),
            item("extensions.updates.check", localized("Check for Updates"), add, keywords: ["Web Store updates", "update", "업데이트"]),
            item("extensions.waiting", localized("Waiting to Install on This Mac"), [page],
                 keywords: ["synced plugins", "Install on this Mac", "Retry Installation", "Remove from Synced Plugins", "sync", "동기화"]),
            item("extensions.installed", localized("Installed Extensions"), [page], keywords: ["Plugins", "Enabled", "turn off", "disable", "켜기", "끄기"]),
            detailRow(localized("Enabled"), keywords: ["switch", "turn on", "turn off"]),
            detailRow(localized("Version"), keywords: ["Installed From", "origin"]),
            detailRow(localized("Installed From"), keywords: ["origin", "source", "written by AI"]),
            detailRow(localized("Review Update\u{2026}"), keywords: ["update", "is available from the Web Store"]),
            detailRow(localized("Settings"), keywords: ["plugin settings", "secret", "Keychain"]),
            detailRow(localized("Open Settings\u{2026}"), keywords: ["plugin settings page"]),
            detailRow(localized("Website and Browser Access"), keywords: ["Access", "Details", "permissions", "sites", "It Can", "권한"]),
            detailRow(localized("Revoke"), keywords: ["permission", "site", "access"]),
            detailRow(localized("Allow in Private Windows"), keywords: ["private", "incognito", "개인정보 보호"]),
            detailRow(localized("Agent Access"), keywords: ["Edit Agent Access", "agent grant", "agent.browse", "에이전트"]),
            detailRow(localized("Apps on This Mac"), keywords: ["native app", "native messaging", "password manager"]),
            detailRow(localized("Engine Packages"), keywords: ["Package for WebKit", "Package for Chromium", "engine", "엔진"]),
            detailRow(localized("Join Packages\u{2026}"), keywords: ["Join With", "pair"]),
            detailRow(localized("Separate Packages"), keywords: ["pair", "split"]),
            detailRow(localized("Remove Package\u{2026}"), keywords: ["engine package", "delete"]),
            detailRow(localized("Install in Other Personas\u{2026}"), keywords: ["copy", "All Personas", "Persona"]),
            detailRow(localized("Reload Matching Tabs"), keywords: ["reload", "page scripts"]),
            detailRow(localized("Remove Extension\u{2026}"), keywords: ["Remove", "delete", "uninstall", "삭제"]),
            item("extensions.accessGroup", localized("Installation and Redirect Access"), access, keywords: ["Advanced", "Touch ID", "redirects"]),
            item("extensions.touchID", localized("Ask for Touch ID Before Broad Plugin Access"), access,
                 keywords: ["Ask for Touch ID When Granting Broad Access", "Ask for Touch ID before giving a plugin every website", "login password", "every website", "Advanced", "터치 ID"],
                 detail: localized("Applies when manually installing a plugin that requests every website or messaging with apps on this Mac.")),
            item("extensions.redirects", localized("Redirects to Follow"), access + [localized("Redirects for Plugin Network Requests")], disclosures: ["extensions.redirects.fold"],
                 keywords: ["redirect", "network requests", "No limit", "Advanced", "리디렉션"], detail: localized("For plugins' own network requests. 0 means no limit.")),
        ]
    }
}
