// The languages Chromium's pages see and Chromium's own text uses, from the app's preferred languages (`docs/localization.md`, Pages' languages).
import Foundation

/// Builds the language settings that `ChromiumEngine` hands CEF at start.
enum ChromiumLanguages {
    /// The regions whose tags sites read as each Chinese script; the first stands for every other region.
    private static let chineseRegions: [String: [Substring]] = ["zh-Hant": ["TW", "HK", "MO"], "zh-Hans": ["CN", "SG"]]

    /// The list for `Accept-Language` and `navigator.languages` in every profile: each preferred language as macOS names it, with its region, then the language alone, in order and without repeats, as in `ko-KR,ko,en-US,en`. A Chinese tag with a script gives a region that writes in it, then the script, as WebKit does, since sites may take `zh` alone for Simplified Chinese: `zh-TW,zh-Hant`. CEF takes commas without spaces and adds the weights itself. No languages give CEF's own `en-US,en`.
    static func acceptLanguageList(from preferred: [String]) -> String {
        var tags: [String] = []
        for identifier in preferred {
            let tag = identifier.replacingOccurrences(of: "_", with: "-")
            let language = Locale.Language(identifier: tag).languageCode?.identifier ?? tag
            let parts = tag.split(separator: "-"), script = parts.prefix(2).joined(separator: "-")
            var candidates = [tag, language]
            if let regions = chineseRegions[script] {
                candidates = ["zh-\(regions.first { $0 == parts.last } ?? regions[0])", script]
            }
            for candidate in candidates where !candidate.isEmpty && !tags.contains(candidate) {
                tags.append(candidate)
            }
        }
        return tags.isEmpty ? "en-US,en" : tags.joined(separator: ",")
    }

    /// The locale of Chromium's own text, such as its built-in pages and dialogs: the first preferred language, which Chromium resolves to a locale it ships (`ko-KR` to `ko`). Empty for none, which CEF reads as `en-US`.
    static func locale(from preferred: [String]) -> String {
        preferred.first?.replacingOccurrences(of: "_", with: "-") ?? ""
    }
}
