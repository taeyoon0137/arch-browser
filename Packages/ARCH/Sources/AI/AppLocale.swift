// The locale that dates, lists, sizes, and amounts inside Arch's text use, so that they are in the language of the sentence around them (`docs/localization.md`).
import Foundation

/// Arch's language with the system's region. `Locale.current`, which formatters and SwiftUI's `Text(_:style:)` use by default, follows the system's language, which can differ from Arch's own language chosen in Settings ▸ General ▸ Browser and Language; an English sentence would then show "2026년 12월 6일" or "WebKit 및 Chromium".
public enum AppLocale {
    /// The language Arch shows its text in: the first of the string catalogs' languages that the app's language list (`AppleLanguages`) prefers, as each module's `localized(_:)` finds it.
    public static var language: String {
        Bundle.module.preferredLocalizations.first ?? "en"
    }

    /// Arch's language by its English name, such as "Korean", for instructions to a model.
    public static var languageName: String {
        Locale(identifier: "en").localizedString(forIdentifier: language) ?? "English"
    }

    /// `Locale.current` with Arch's language in place of the system's, keeping the region and its settings, such as the clock and the first weekday.
    public static var current: Locale {
        locale(language: language, system: .current)
    }

    /// `system` with `language` in place of its own language.
    public static func locale(language: String, system: Locale) -> Locale {
        var components = Locale.Components(locale: system)
        components.languageComponents = Locale.Language.Components(languageCode: Locale.LanguageCode(language), region: system.region)
        return Locale(components: components)
    }

    /// `date` as `Date.formatted(date:time:)` writes it, in `locale`.
    public static func string(from date: Date, date dateStyle: Date.FormatStyle.DateStyle, time timeStyle: Date.FormatStyle.TimeStyle, locale: Locale = current) -> String {
        date.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle).locale(locale))
    }

    /// `items` joined as a list, such as "A, B, and C", in `locale`.
    public static func list(_ items: [String], type: ListFormatStyle<StringStyle, [String]>.ListType = .and, locale: Locale = current) -> String {
        var style = ListFormatStyle<StringStyle, [String]>.list(type: type, width: .standard)
        style.locale = locale
        return items.formatted(style)
    }
}
