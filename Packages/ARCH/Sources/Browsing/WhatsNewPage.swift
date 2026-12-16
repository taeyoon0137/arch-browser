// Arch Changes (`whats-new://`, Help ▸ Arch Changes) shows the release notes bundled in this module's resources: `Resources/WhatsNew.md` in English and `Resources/ko.lproj/WhatsNew.md` in Korean, with their screenshots, which `scripts/changeset.py release` writes from `.changeset/` (docs/updates.md, Changesets). It draws them natively as a timeline and reads nothing from the network.
import AppKit
import Controls
import Foundation
import SwiftUI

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

/// The release notes as a timeline: each date with its dot in the leading column, the dots joined by a line, and beside it each version released that day under its number, with its features (title, screenshot and its credit, paragraphs, and how to use it) and its fixes. A link opens in a new tab of the window.
struct WhatsNewPageView: View {
    let notes: WhatsNewNotes
    @EnvironmentObject private var windowModel: BrowserWindowModel

    var body: some View {
        InternalPageLayout(page: .whatsNew) {
            let days = notes.days
            if days.isEmpty {
                Text(localized("This build has no release notes."))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(days.enumerated()), id: \.offset) { index, day in
                        WhatsNewDayView(day: day, isLast: index == days.count - 1)
                    }
                }
                .environment(\.openURL, OpenURLAction { url in
                    windowModel.openTab(url: url)
                    return .handled
                })
            }
        }
        .onAppear { WhatsNewRecord().markSeen(notes) }
    }
}

/// The dot's frame in a day's coordinates, which the day's line starts under.
private struct WhatsNewDotKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}

/// One date of the timeline: the dot and date in the leading column, on the baseline of the day's first version number, with the line from the dot down to the next date's, and the day's versions beside them.
private struct WhatsNewDayView: View {
    let day: WhatsNewNotes.Day
    let isLast: Bool

    static let dotSize: CGFloat = 7
    /// The room between the line and a dot, above and below it.
    static let dotGap: CGFloat = 5

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: InternalPageMetrics.columnGap) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle()
                    .fill(.secondary)
                    .frame(width: Self.dotSize, height: Self.dotSize)
                    // The dot's center on the date's digits.
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                    .anchorPreference(key: WhatsNewDotKey.self, value: .bounds) { $0 }
                    .accessibilityHidden(true)
                Text(day.date)
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .frame(width: InternalPageMetrics.leadingColumn, alignment: .leading)
            VStack(alignment: .leading, spacing: 56) {
                ForEach(Array(day.versions.enumerated()), id: \.offset) { _, version in
                    WhatsNewVersionView(version: version)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.bottom, isLast ? 0 : 72)
        // The line runs from under this date's dot, through the room between the days, to above the next date's dot, which sits where this one does; the last day's line ends with its notes.
        .backgroundPreferenceValue(WhatsNewDotKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    let dot = proxy[anchor]
                    let top = dot.maxY + Self.dotGap
                    let bottom = isLast ? proxy.size.height : proxy.size.height + dot.minY - Self.dotGap
                    Rectangle()
                        .fill(ArchColor.edge)
                        .frame(width: 1, height: max(0, bottom - top))
                        .offset(x: dot.midX - 0.5, y: top)
                }
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
    }
}

/// One version: its number as the heading of what it brought, then its features, then its fixes.
private struct WhatsNewVersionView: View {
    let version: WhatsNewNotes.Version

    var body: some View {
        VStack(alignment: .leading, spacing: 40) {
            Text(localized("Version \(version.number)"))
                .font(.system(size: 24, weight: .bold))
                .tracking(-0.4)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, -12)
            if !version.summary.isEmpty {
                // How to Use's callout, with its label and box, holding the version's items as the fixes list theirs.
                VStack(alignment: .leading, spacing: 8) {
                    // The symbol before the label at the 8-point gap an icon keeps from its text (DESIGN.md, search-icon-gap).
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: WhatsNewText.summarySymbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(localized("Summary"))
                            .internalPageHeading()
                    }
                    ForEach(Array(version.summary.enumerated()), id: \.offset) { _, item in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(verbatim: "\u{2022}").foregroundStyle(.tertiary)
                            Text(WhatsNewText.inline(item))
                                .lineSpacing(4)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.system(size: 14))
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .archBox(cornerRadius: 12)
                // 16 points under the version's number, which it belongs to, and 28 above the first feature, as the number keeps from it without a summary.
                .padding(.top, -12)
                .padding(.bottom, -12)
            }
            ForEach(Array(version.items.enumerated()), id: \.offset) { _, item in
                WhatsNewItemView(item: item)
            }
            if !version.fixes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(localized("Fixes"))
                        .internalPageHeading()
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(version.fixes.enumerated()), id: \.offset) { _, fix in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(verbatim: "\u{2022}").foregroundStyle(.tertiary)
                                Text(WhatsNewText.inline(fix))
                                    .lineSpacing(5)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .font(.system(size: 15))
                            .frame(maxWidth: InternalPageMetrics.measure, alignment: .leading)
                        }
                    }
                    .padding(.top, 12)
                    // The rule spans the column, as the pictures and How to Use do; the fixes keep the paragraphs' measure.
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Divider() }
                }
            }
        }
        .textSelection(.enabled)
    }
}

/// One feature: its title, its screenshot in the window's appearance with the credit under it, its paragraphs, and how to use it on a box.
private struct WhatsNewItemView: View {
    let item: WhatsNewNotes.Item
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(item.title)
                .font(.system(size: 18, weight: .semibold))
                .tracking(-0.2)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let name = item.image, let image = WhatsNewText.image(named: name, dark: colorScheme == .dark) {
                VStack(alignment: .leading, spacing: 8) {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(image.size, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        // The How to Use box's corner, as the picture is a surface of the notes.
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityLabel(item.title)
                    if let credit = item.credit {
                        Text(WhatsNewText.inline(credit))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)
            }
            ForEach(Array(item.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                Text(WhatsNewText.inline(paragraph))
                    .font(.system(size: 15))
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: InternalPageMetrics.measure, alignment: .leading)
            }
            if !item.guide.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(localized("How to Use"))
                        .internalPageHeading()
                    ForEach(Array(item.guide.enumerated()), id: \.offset) { _, line in
                        Text(WhatsNewText.inline(line))
                            .font(.system(size: 14))
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .archBox(cornerRadius: 12)
                .padding(.top, 4)
            }
        }
        // Every feature takes the column's width, so its screenshot does as well, whatever its text.
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The notes' inline Markdown and screenshots.
enum WhatsNewText {
    /// The symbol before the summary's label.
    static let summarySymbol = "text.alignleft"

    /// Inline Markdown (emphasis, code, and links), as replies show it.
    static func inline(_ markdown: String) -> AttributedString { PageReply.text(markdown) }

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
