// Settings ▸ About Arch ▸ Licenses and Agreements: the open-source licenses of what the app contains and the notices for the trademarks and symbols it shows, from `Licenses.json`, which `scripts/collect_licenses.py` writes into the bundle at each build. Nothing here is kept by hand or fetched while Arch runs.
import Foundation
import SwiftUI

/// One entry of `Licenses.json`: a project, or a trademark or symbol, with the texts of its notices.
struct LicenseNotice: Decodable, Identifiable, Hashable {
    struct Text: Decodable, Hashable {
        /// The file the text came from, such as `LICENSE`, or the project's name.
        let title: String
        let text: String
    }

    let id: String
    let name: String
    /// `arch`, `package`, `engine`, `chromium`, or `trademark`, as the collector writes it.
    let group: String
    let version: String?
    let homepage: String?
    let texts: [Text]

    /// The name the page shows: a trademark or symbol in the interface's language, with the owner's name kept as written, and a project by its own name. A trademark the switch does not list shows its name from `trademarks.json`.
    var displayName: String {
        switch id {
        case "trademark.chromium": localized("Chromium symbol")
        case "trademark.google": localized("Google symbol")
        case "trademark.claude": localized("Claude symbol")
        case "trademark.openai": localized("OpenAI symbol")
        case "trademark.app-icons": localized("App icons")
        default: name
        }
    }

    /// The page's groups in order, each with its title and the collector's groups it lists: Arch with its engine and Swift packages, the projects that Chromium credits, and the trademarks and symbols.
    static let groups: [(id: String, title: () -> String, members: [String])] = [
        ("software", { localized("Software in Arch") }, ["arch", "engine", "package"]),
        ("chromium", { localized("Projects in Chromium") }, ["chromium"]),
        ("trademark", { localized("Trademarks and Symbols") }, ["trademark"]),
    ]
}

/// The app's notices, read once from the bundle off the main thread.
@MainActor final class LicenseNotices: ObservableObject {
    static let shared = LicenseNotices()

    enum State: Equatable {
        case loading
        case loaded([LicenseNotice])
        /// The bundle has no `Licenses.json`, as a build run without `scripts/bundle_app.sh`, or it does not read.
        case missing
    }

    @Published private(set) var state = State.loading
    private var started = false

    private struct File: Decodable {
        let entries: [LicenseNotice]
    }

    func load(from bundle: Bundle = .main) {
        guard !started else { return }
        started = true
        let url = bundle.url(forResource: "Licenses", withExtension: "json")
        Task.detached(priority: .userInitiated) {
            let entries = url.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(File.self, from: $0).entries }
            await MainActor.run { self.state = entries.map(State.loaded) ?? .missing }
        }
    }

    func notice(_ id: String) -> LicenseNotice? {
        guard case let .loaded(entries) = state else { return nil }
        return entries.first { $0.id == id }
    }
}

/// The list: each group of notices under its title, one row per project that opens its texts.
struct LicensesPage: View {
    @ObservedObject private var notices = LicenseNotices.shared

    var body: some View {
        SettingsPage(title: localized("Licenses and Agreements"),
                     message: localized("Arch is open source under the MIT License and includes software from the projects below, each under its own license. These notices come from the copies built into this version of Arch.")) {
            switch notices.state {
            case .loading:
                SettingsGroup {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading…", bundle: .module).foregroundStyle(.secondary)
                    }
                }
            case .missing:
                SettingsGroup {
                    Text("This build of Arch has no list of licenses. App bundles that scripts/bundle_app.sh makes include it.", bundle: .module)
                        .foregroundStyle(.secondary)
                }
            case let .loaded(entries):
                ForEach(LicenseNotice.groups, id: \.id) { group in
                    let members = group.members.flatMap { member in entries.filter { $0.group == member } }
                    if !members.isEmpty {
                        SettingsGroup(group.title()) {
                            ForEach(members) { notice in
                                SettingsNavigationRow(title: notice.displayName, value: notice.version, route: .license(notice.id))
                            }
                        }
                    }
                }
            }
        }
        .onAppear { notices.load() }
    }
}

/// One project's notices: its version and home page, then each license text as the project ships it, selectable for copying.
struct LicenseDetailPage: View {
    let id: String
    @ObservedObject private var notices = LicenseNotices.shared

    /// A text's title in the interface's language: License Text for the project's own license file or a text named for the project, and License Text with the file's path for a file elsewhere in the project, such as a bundled font's.
    static func title(of text: LicenseNotice.Text, in notice: LicenseNotice) -> String {
        let isOwnFile = !text.title.contains("/") && text.title.range(of: #"^(licen[cs]e|copying|notice)(\.\w+)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
        if text.title == notice.name || isOwnFile { return localized("License Text") }
        return localized("License Text (\(text.title))")
    }

    var body: some View {
        let notice = notices.notice(id)
        SettingsPage(title: notice?.displayName ?? localized("License")) {
            if let notice {
                if notice.version != nil || notice.homepage.flatMap(URL.init(string:)) != nil {
                    SettingsGroup {
                        if let version = notice.version {
                            LabeledContent(localized("Version")) {
                                Text(verbatim: version).textSelection(.enabled).monospacedDigit()
                            }
                        }
                        if let homepage = notice.homepage, let url = URL(string: homepage) {
                            LabeledContent(localized("Website")) {
                                Button(url.host().map { $0 + url.path() } ?? homepage) { NSWorkspace.shared.open(url) }
                                    .buttonStyle(.arch(.link, size: .small))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
                ForEach(notice.texts, id: \.self) { text in
                    // A title only where a project ships more than one text, such as a library and the fonts it bundles.
                    SettingsGroup(notice.texts.count > 1 ? Self.title(of: text, in: notice) : nil) {
                        Text(verbatim: text.text)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .onAppear { notices.load() }
    }
}
