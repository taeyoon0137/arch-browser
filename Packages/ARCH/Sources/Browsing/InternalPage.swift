// Arch's internal pages open by address: `flags://` shows the private API flags, and `whats-new://` Arch Changes, the release notes on the Arch website.
// Flags and previously saved local notes use an HTML file in this module's resources (`Resources/InternalPage-<name>.html`) that the tab's engine loads, with the style sheet and the page script beside it (`InternalPage.css`, `InternalPage.js`), and the app gives the script what the page shows (`InternalPageBridge`).
// The address pill, the window's title, the small window, the palette, and the tab's row name the page by its address, title, and symbol, never by its file.
import Controls
import Foundation
import SwiftUI

/// An internal browser page that opens from an address.
public enum InternalPage: CaseIterable {
    case flags
    case whatsNew

    public var address: String {
        switch self {
        case .flags: return "flags://"
        case .whatsNew: return "whats-new://"
        }
    }

    /// The page's name, which its heading shows.
    var title: String {
        switch self {
        case .flags: return localized("Flags")
        case .whatsNew: return "Arch Changes"
        }
    }

    /// The name of the page's document (`document.title`), which its tab's row and the window's title show: the page's name, with the newest release date for Arch Changes (`WhatsNewNotes.tabTitle`).
    var tabTitle: String {
        switch self {
        case .flags: return title
        case .whatsNew: return WhatsNewNotes.bundled.tabTitle
        }
    }

    /// The symbol before the page's address in the address pill, the small window, and the palette, and beside its title on the page.
    var symbol: String {
        switch self {
        case .flags: return "flag"
        case .whatsNew: return "sparkles"
        }
    }

    /// The color of the page's symbol, which marks the page as its own.
    var symbolColor: Color {
        switch self {
        case .flags: return ArchColor.flagsSymbol
        case .whatsNew: return ArchColor.releaseNotesSymbol
        }
    }

    /// The name of the page's file among the module's resources, without its extension.
    var resourceName: String {
        switch self {
        case .flags: return "InternalPage-flags"
        case .whatsNew: return "InternalPage-whats-new"
        }
    }

    /// The page's file in this copy of the app, which a tab loads to show the page. SwiftPM puts the module's resources side by side at the top of its resource bundle, so the page reaches its style sheet by its name alone.
    public var url: URL { Self.files[resourceName]! }

    /// Keep website navigation separate from the local files trusted by InternalPageBridge.
    var destination: URL {
        switch self {
        case .flags: return url
        case .whatsNew:
            let korean = Bundle.module.preferredLocalizations.first == "ko"
            return URL(string: korean ? "https://arch.taeyoon.xyz/ko/changes/" : "https://arch.taeyoon.xyz/changes/")!
        }
    }

    /// Each page's file by its resource name, found once, as the files do not move while Arch runs: tab rows and the address pill ask for them often.
    private static let files: [String: URL] = Dictionary(uniqueKeysWithValues: allCases.map(\.resourceName).map { name in
        (name, (Bundle.module.url(forResource: name, withExtension: "html")
            ?? (Bundle.module.resourceURL ?? Bundle.module.bundleURL).appendingPathComponent("\(name).html")).standardizedFileURL)
    })

    /// Accepts the address with or without its slashes.
    init?(address: String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["flags://", "flags:", "flags:/"].contains(text) {
            self = .flags
        } else if ["whats-new://", "whats-new:", "whats-new:/"].contains(text) {
            self = .whatsNew
        } else {
            return nil
        }
    }

    /// The page whose file `url` is: this copy's file (`url`), or the same file in the module's resource bundle of another copy of the app, at another place or on another Mac, which a saved or synced tab may name, so that the tab shows and restores as the page. A file of the same name anywhere else is no internal page.
    public init?(url: URL?) {
        guard let url, url.isFileURL else { return nil }
        let file = url.standardizedFileURL
        if let page = Self.allCases.first(where: { $0.url.standardizedFileURL.path == file.path }) {
            self = page
            return
        }
        let components = file.pathComponents
        guard let page = Self.allCases.first(where: { "\($0.resourceName).html" == file.lastPathComponent }),
              let bundle = components.lastIndex(of: Bundle.module.bundleURL.lastPathComponent) else { return nil }
        let inside = Array(components[(bundle + 1)...])
        guard inside == [file.lastPathComponent] || inside == ["Contents", "Resources", file.lastPathComponent] else { return nil }
        self = page
    }

    /// The names that the palette offers the page for: its address, its name, and a name in Arch's language for Arch Changes, whose name stays in English.
    private var searchNames: [String] {
        switch self {
        case .flags: return [address, title, "Flags"]
        case .whatsNew: return [address, title, "What's New", localized("Changes")]
        }
    }

    /// The pages that the palette suggests for `text`: those whose address, name, or a word of their name begins with it, ignoring case and diacritics, as `fl` and `flags` offer Flags and `whats` and `arch ch` Arch Changes. Text that is a page's address already offers nothing here, as the palette's first row opens it.
    static func suggestions(for text: String) -> [InternalPage] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard !query.isEmpty, InternalPage(address: text) == nil else { return [] }
        return allCases.filter { page in
            page.searchNames.contains { name in
                let folded = name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                return folded.hasPrefix(query) || folded.split(whereSeparator: \.isWhitespace).contains { $0.hasPrefix(query) }
            }
        }
    }
}
