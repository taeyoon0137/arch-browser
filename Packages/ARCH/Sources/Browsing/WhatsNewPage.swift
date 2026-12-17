// Arch Changes (`whats-new://`, Help ▸ Arch Changes) shows the release notes bundled in this module's resources: `Resources/WhatsNew.md` in English and `Resources/ko.lproj/WhatsNew.md` in Korean, with their screenshots, which `scripts/changeset.py release` writes from `.changeset/` (docs/updates.md, Changesets). The page's script draws them as a timeline from what `InternalPageBridge` reads here, and reads nothing from the network.
import AppKit
import Foundation

/// The bundled release notes: Markdown in which each `## ` heading is a release date, each `### ` heading under it a version released that day, the newest first, with `* ` lines that sum it up, at most three, each `#### ` heading a new feature with an optional `![…](name)` screenshot and a `^ ` line under it that credits what the screenshot shows, paragraphs, and `> ` lines that say how to use it, and `- ` lines the version's fixes.
public struct WhatsNewNotes: Equatable {
    /// The file's text as written, comments included.
    public let source: String

    public init(source: String) {
        self.source = source
    }

    /// The notes in this build's resources, in Arch's language, or empty notes when the file is missing. The file does not change while Arch runs.
    public static let bundled: WhatsNewNotes = {
        let source = WhatsNewText.resource("WhatsNew", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return WhatsNewNotes(source: source ?? "")
    }()

    /// One feature: its title, the name of its screenshot pair and the credit under it, its paragraphs, and the lines that say how to use it.
    public struct Item: Equatable {
        public var title: String
        public var image: String?
        public var credit: String?
        public var paragraphs: [String] = []
        public var guide: [String] = []
    }

    /// One version: its number, its summary, its features, and its fixes.
    public struct Version: Equatable {
        public var number: String
        /// The short items that sum up the version, or none for a version without a summary.
        public var summary: [String] = []
        public var items: [Item] = []
        public var fixes: [String] = []
    }

    /// One release date and the versions released that day, the newest first.
    public struct Day: Equatable {
        public var date: String
        public var versions: [Version] = []
    }

    /// The notes' days, the newest first, without the file's HTML comments, which hold the instructions for writing it.
    public var days: [Day] {
        let text = source.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression)
        var days: [Day] = []
        var paragraph: [String] = []
        func endParagraph() {
            guard !paragraph.isEmpty else { return }
            let joined = paragraph.joined(separator: " ")
            paragraph = []
            guard !days.isEmpty, !days[days.count - 1].versions.isEmpty else { return }
            let version = days[days.count - 1].versions.count - 1
            guard !days[days.count - 1].versions[version].items.isEmpty else { return }
            days[days.count - 1].versions[version].items[days[days.count - 1].versions[version].items.count - 1].paragraphs.append(joined)
        }
        func edit(_ change: (inout Version) -> Void) {
            guard !days.isEmpty, !days[days.count - 1].versions.isEmpty else { return }
            change(&days[days.count - 1].versions[days[days.count - 1].versions.count - 1])
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { endParagraph(); continue }
            if line.hasPrefix("#### ") {
                endParagraph()
                edit { $0.items.append(Item(title: String(line.dropFirst(5)))) }
            } else if line.hasPrefix("### ") {
                endParagraph()
                if !days.isEmpty { days[days.count - 1].versions.append(Version(number: String(line.dropFirst(4)))) }
            } else if line.hasPrefix("## ") {
                endParagraph()
                days.append(Day(date: String(line.dropFirst(3))))
            } else if line.hasPrefix("> ") {
                endParagraph()
                edit { version in if !version.items.isEmpty { version.items[version.items.count - 1].guide.append(String(line.dropFirst(2))) } }
            } else if line.hasPrefix("^ ") {
                endParagraph()
                edit { version in if !version.items.isEmpty { version.items[version.items.count - 1].credit = String(line.dropFirst(2)) } }
            } else if line.hasPrefix("* ") {
                endParagraph()
                edit { $0.summary.append(String(line.dropFirst(2))) }
            } else if line.hasPrefix("- ") {
                endParagraph()
                edit { $0.fixes.append(String(line.dropFirst(2))) }
            } else if line.hasPrefix("!["), let open = line.lastIndex(of: "("), line.hasSuffix(")") {
                endParagraph()
                let name = String(line[line.index(after: open)..<line.index(before: line.endIndex)])
                edit { version in if !version.items.isEmpty { version.items[version.items.count - 1].image = name } }
            } else {
                paragraph.append(line)
            }
        }
        endParagraph()
        return days
    }

    /// The newest version, which tells notes that the user has seen from new ones.
    public var latestVersion: String? { days.first?.versions.first?.number }

    /// The newest release date, as the notes write it (`yyyy. m. d.`).
    public var latestDate: String? { days.first?.date }

    /// The tab's name while the page is open: Arch Changes and the newest release date, in every language.
    public var tabTitle: String { latestDate.map { "Arch Changes: \($0)" } ?? "Arch Changes" }
}

/// Whether Arch Changes opens by itself at launch, kept in Arch's defaults: once for each newest version that the user has not seen, so an update with new notes shows them once, and one whose notes did not change shows nothing. A new profile, whose onboarding shows at this launch, takes the version as seen without the page.
public struct WhatsNewRecord {
    static let seenKey = "ARCHWhatsNewSeen"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether to open the page at this launch. Either answer marks the notes as seen.
    public func opensAtLaunch(_ notes: WhatsNewNotes, isFirstRun: Bool) -> Bool {
        guard let version = notes.latestVersion, defaults.string(forKey: Self.seenKey) != version else { return false }
        defaults.set(version, forKey: Self.seenKey)
        return !isFirstRun
    }

    /// Marks the notes as seen, as the page does each time it shows.
    public func markSeen(_ notes: WhatsNewNotes) {
        guard let version = notes.latestVersion else { return }
        defaults.set(version, forKey: Self.seenKey)
    }
}

/// The notes' screenshots and the summary's symbol.
enum WhatsNewText {
    /// The symbol before the summary's label.
    static let summarySymbol = "text.alignleft"

    /// The screenshot `name` in the light or dark appearance (`WhatsNew-<name>-light.png` or `-dark.png`), in Arch's language when the notes have one in it.
    static func image(named name: String, dark: Bool) -> NSImage? {
        resource("WhatsNew-\(name)-\(dark ? "dark" : "light")", withExtension: "png").flatMap(NSImage.init(contentsOf:))
    }

    /// A notes resource in Arch's language: the language's own copy in its `.lproj` folder, or else the English one beside the module's other resources. `Bundle`'s lookups, with a localization or without, find the English copy first, because they look at resources outside the `.lproj` folders before those in them.
    static func resource(_ name: String, withExtension ext: String) -> URL? {
        if let folder = Bundle.module.resourceURL {
            for language in Bundle.module.preferredLocalizations {
                let url = folder.appendingPathComponent("\(language).lproj/\(name).\(ext)")
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return Bundle.module.url(forResource: name, withExtension: ext)
    }
}
