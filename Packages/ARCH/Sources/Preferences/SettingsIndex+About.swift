// The search entries of Settings ▸ About Arch (`SettingsIndex`), in the page's row order.
import Foundation

extension SettingsIndex {
    static var about: [SettingsSearchItem] {
        let page = localized("About Arch")
        let details = [page, localized("Build, Engines, and Installation")]
        let folded = ["about.details"]
        return [
            SettingsSearchItem(id: "about.version", title: localized("Arch"), path: [page, localized("Arch")], section: .about,
                               keywords: ["About", "Version", "버전", "정보"]),
            SettingsSearchItem(id: "about.checkForUpdates", title: localized("Check for Updates"), path: [page, localized("Arch")], section: .about,
                               keywords: ["Check Now", "update", "업데이트 확인"]),
            SettingsSearchItem(id: "about.welcome", title: localized("Welcome to Arch"), path: [page, localized("Resources")], section: .about,
                               keywords: ["Show Again", "onboarding", "환영", "다시 보기"]),
            SettingsSearchItem(id: "about.sourceCode", title: localized("Source Code"), path: [page, localized("Resources")], section: .about,
                               keywords: ["Source code", "repository", "GitHub", "소스 코드"]),
            SettingsSearchItem(id: "about.details", title: localized("Build, Engines, and Installation"), path: details, section: .about,
                               keywords: ["Details", "자세히"]),
            SettingsSearchItem(id: "about.build", title: localized("Build"), path: details, section: .about, disclosures: folded, keywords: ["빌드"]),
            SettingsSearchItem(id: "about.commit", title: localized("Commit"), path: details, section: .about, disclosures: folded, keywords: ["커밋"]),
            SettingsSearchItem(id: "about.chromium", title: localized("Chromium Engine"), path: details, section: .about, disclosures: folded,
                               keywords: ["Chromium engine", "CEF", "engine version", "엔진"]),
            SettingsSearchItem(id: "about.webKit", title: localized("WebKit Engine"), path: details, section: .about, disclosures: folded,
                               keywords: ["WebKit engine", "engine version", "엔진"]),
            SettingsSearchItem(id: "about.firstOpened", title: localized("First Opened on This Mac"), path: details, section: .about, disclosures: folded,
                               keywords: ["First opened on this Mac", "date", "처음 연 날짜"]),
            SettingsSearchItem(id: "about.installed", title: localized("This Copy Installed"), path: details, section: .about, disclosures: folded,
                               keywords: ["This copy installed", "install date", "설치"]),
        ]
    }
}
