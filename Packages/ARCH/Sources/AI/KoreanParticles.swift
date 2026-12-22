// Korean particles that depend on the word before them, chosen for that word once the text is formatted, so that a translation can follow a value with 을(를) and the interface shows 을 or 를 (`docs/localization.md`).
import Foundation

/// Picks each paired particle in Korean text, such as 을(를), 이(가), 은(는), 과(와), and (으)로, by the sound that the word before it ends with: a final consonant takes the first form (을, 이, 은, 과, 으로), and a vowel the second (를, 가, 는, 와, 로); ㄹ takes 로. Hangul, Latin letters, and digits are read as Korean reads them aloud. A pair after anything else, such as a symbol or an emoji, stays as written, which reads correctly either way.
public enum KoreanParticles {
    /// The paired forms, each with the particle after a final consonant and the one after a vowel.
    private static let pairs: [(pattern: String, consonant: String, vowel: String)] = [
        ("을(를)", "을", "를"), ("를(을)", "을", "를"),
        ("이(가)", "이", "가"), ("가(이)", "이", "가"),
        ("은(는)", "은", "는"), ("는(은)", "은", "는"),
        ("과(와)", "과", "와"), ("와(과)", "과", "와"),
        ("(으)로", "으로", "로"),
    ]

    /// Closing marks that stand between a word and its particle, such as the quotation mark in “Arch”을(를).
    private static let closingMarks: Set<Character> = ["”", "’", "\"", "'", ")", "]", "}", "»", "」", "』", "〉", "》"]

    /// The sound a word ends with, as the particle after it hears it.
    enum Ending: Equatable {
        case consonant
        /// ㄹ, which takes 로 as a vowel does but the consonant forms of the other particles.
        case rieul
        case vowel
    }

    /// `text` with each paired particle resolved for the word before it.
    public static func resolve(_ text: String) -> String {
        guard text.contains("(") else { return text }
        var result = ""
        var rest = Substring(text)
        while let match = pairs.compactMap({ pair in rest.range(of: pair.pattern).map { (pair, $0) } }).min(by: { $0.1.lowerBound < $1.1.lowerBound }) {
            let (pair, range) = match
            result += rest[..<range.lowerBound]
            if let ending = ending(of: result) {
                let isRo = pair.pattern == "(으)로"
                result += ending == .vowel || (isRo && ending == .rieul) ? pair.vowel : pair.consonant
            } else {
                result += rest[range]
            }
            rest = rest[range.upperBound...]
        }
        return result + rest
    }

    /// The sound `text` ends with, past closing quotation marks and brackets; nil when it ends with a character Korean does not read as a sound, or with nothing.
    static func ending(of text: String) -> Ending? {
        guard let last = text.reversed().first(where: { !closingMarks.contains($0) }) else { return nil }
        let word = text.reversed().drop(while: { closingMarks.contains($0) })
        if let scalar = last.unicodeScalars.first, last.unicodeScalars.count == 1, (0xAC00...0xD7A3).contains(scalar.value) {
            let final = (scalar.value - 0xAC00) % 28
            return final == 0 ? .vowel : final == 8 ? .rieul : .consonant
        }
        if last.isASCII, last.isNumber { return digitEnding(last) }
        if last.isASCII, last.isLetter { return latinEnding(String(word.prefix(while: { $0.isASCII && $0.isLetter }).reversed())) }
        if last == "%" { return .vowel }
        return nil
    }

    /// The last digit as Korean reads it: 영, 일, 이, 삼, 사, 오, 육, 칠, 팔, 구; a number ending in 0 above it ends with 십, 백, 천, or 만, each with a final consonant.
    private static func digitEnding(_ digit: Character) -> Ending {
        switch digit {
        case "1", "7", "8": return .rieul
        case "0", "3", "6": return .consonant
        default: return .vowel
        }
    }

    /// The end of a Latin word as Korean reads it aloud: by its letters' names when the word ends in capitals, as in URL (엘) or PDF (에프), and otherwise by the sound of its last letters, as in WebKit (킷), Chromium (엄), Google (글), GitHub (브), or Persona (나).
    private static func latinEnding(_ word: String) -> Ending {
        guard let last = word.last else { return .vowel }
        if last.isUppercase {
            switch last {
            case "L", "R": return .rieul
            case "M", "N": return .consonant
            default: return .vowel
            }
        }
        let lower = word.lowercased()
        if lower.hasSuffix("le") || lower.hasSuffix("l") { return .rieul }
        if lower.hasSuffix("ng") || lower.hasSuffix("ck") { return .consonant }
        let previous = lower.dropLast().last
        if lower.hasSuffix("me") || lower.hasSuffix("ne") {
            // The e is silent after a vowel, an r, or a doubled letter, as in Home (홈), Melbourne (멜버른), or Anne (앤). It is read after another consonant or none, as in Acme (아크메) or about.me (미), and in a few words.
            guard let before = lower.dropLast(2).last, !["anime", "resume", "sesame"].contains(where: lower.hasSuffix) else { return .vowel }
            return "aeiouwyr".contains(before) || before == previous ? .consonant : .vowel
        }
        // After another consonant a k, t, or p takes a vowel, as in Work (워크) or Microsoft (소프트), unless it is doubled, as in App (앱).
        if "ktp".contains(last), let previous, previous != last, !"aeiouy".contains(previous) { return .vowel }
        switch lower.last {
        case "c", "k", "m", "n", "p", "t": return .consonant
        default: return .vowel
        }
    }
}
