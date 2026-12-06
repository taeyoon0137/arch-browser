import Foundation
import Testing
@testable import AI

/// Dates, lists, sizes, and amounts follow Arch's language, not the system's.
struct AppLocaleTests {
    private let korean = Locale(identifier: "ko_KR")
    private let date = Date(timeIntervalSince1970: 1_796_550_000)

    private func hasHangul(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) }
    }

    @Test func englishKeepsTheSystemRegion() {
        let locale = AppLocale.locale(language: "en", system: korean)
        #expect(locale.language.languageCode == .english)
        #expect(locale.region == .southKorea)
    }

    @Test func englishFormatsInEnglishOnAKoreanSystem() {
        let english = AppLocale.locale(language: "en", system: korean)
        let day = AppLocale.string(from: date, date: .abbreviated, time: .omitted, locale: english)
        #expect(day.contains("Dec"))
        #expect(!hasHangul(day))
        #expect(!hasHangul(AppLocale.string(from: date, date: .omitted, time: .shortened, locale: english)))
        #expect(!hasHangul(AppLocale.string(from: date, date: .complete, time: .standard, locale: english)))
        #expect(AppLocale.list(["WebKit", "Chromium"], locale: english) == "WebKit and Chromium")
        #expect(AppLocale.list(["A", "B", "C"], type: .or, locale: english) == "A, B, or C")
        #expect(!hasHangul(date.formatted(.relative(presentation: .named).locale(english))))
        #expect(!hasHangul(Int64(12).formatted(.byteCount(style: .file).locale(english))))
        #expect(!hasHangul(date.formatted(.dateTime.month(.abbreviated).day().hour().minute().second().locale(english))))
    }

    @Test func koreanFormatsInKoreanOnAnEnglishSystem() {
        let korean = AppLocale.locale(language: "ko", system: Locale(identifier: "en_US"))
        #expect(hasHangul(AppLocale.string(from: date, date: .abbreviated, time: .omitted, locale: korean)))
        #expect(AppLocale.list(["WebKit", "Chromium"], locale: korean).contains("및"))
    }

    @Test func currentUsesTheCatalogsLanguage() {
        #expect(["en", "ko"].contains(AppLocale.language))
        #expect(AppLocale.current.language.languageCode?.identifier == AppLocale.language)
    }
}
