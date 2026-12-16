// The What's New page (`whats-new://`, Help ▸ What's New) shows the release notes bundled in this module's resources, `Resources/WhatsNew.md`, which the maintainer fills in before each release (docs/updates.md, What's New). It draws them as Markdown with the agent panel's native text and reads nothing from the network.
import Agent
import Foundation
import SwiftUI

/// The bundled release notes: Markdown in which each `## ` heading begins one release's section, the newest first.
public struct WhatsNewNotes: Equatable {
    /// The file's text as written, comments included.
    public let source: String

    public init(source: String) {
        self.source = source
    }

    /// The notes in this build's resources, or empty notes when the file is missing.
    public static var bundled: WhatsNewNotes {
        let source = Bundle.module.url(forResource: "WhatsNew", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return WhatsNewNotes(source: source ?? "")
    }

    /// The text the page shows: the file without its HTML comments, which hold the instructions for writing it.
    public var text: String {
        source.replacingOccurrences(of: #"<!--[\s\S]*?-->"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The newest release's heading, the first `## ` line, which tells notes that the user has seen from new ones.
    public var latestHeading: String? {
        text.split(separator: "\n").lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { $0.hasPrefix("## ") }
            .map { String($0.dropFirst(3)).trimmingCharacters(in: .whitespaces) }
    }
}

/// Whether the What's New page opens by itself at launch, kept in Arch's defaults: once for each newest heading that the user has not seen, so an update with new notes shows them once, and one whose notes did not change shows nothing. A new profile, whose onboarding shows at this launch, takes the heading as seen without the page.
public struct WhatsNewRecord {
    static let seenKey = "ARCHWhatsNewSeen"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Whether to open the page at this launch. Either answer marks the notes as seen.
    public func opensAtLaunch(_ notes: WhatsNewNotes, isFirstRun: Bool) -> Bool {
        guard let heading = notes.latestHeading, defaults.string(forKey: Self.seenKey) != heading else { return false }
        defaults.set(heading, forKey: Self.seenKey)
        return !isFirstRun
    }

    /// Marks the notes as seen, as the page does each time it shows.
    public func markSeen(_ notes: WhatsNewNotes) {
        guard let heading = notes.latestHeading else { return }
        defaults.set(heading, forKey: Self.seenKey)
    }
}

/// The release notes, newest first, as Markdown in the body text that agent replies use. A link opens in a new tab of the window.
struct WhatsNewPageView: View {
    let notes: WhatsNewNotes
    @EnvironmentObject private var windowModel: BrowserWindowModel

    var body: some View {
        InternalPageLayout(page: .whatsNew) {
            let text = notes.text
            if text.isEmpty {
                Text(localized("This build has no release notes."))
                    .foregroundStyle(.secondary)
            } else {
                AgentMarkdownText(text: text, inline: PageReply.text)
                    .font(.body)
                    .environment(\.openURL, OpenURLAction { url in
                        windowModel.openTab(url: url)
                        return .handled
                    })
            }
        }
        .onAppear { WhatsNewRecord().markSeen(notes) }
    }
}
