// Replies' inline Markdown (`PageReply.text`): strong emphasis around quoted words closes when a letter follows it, as Korean particles do, leaving no mark behind, and code spans keep their text.
import Foundation
import Testing
@testable import Browsing

@Suite struct PageReplyTests {
    private func bold(_ reply: AttributedString) -> [String] {
        reply.runs.compactMap { run in
            run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true ? String(reply[run.range].characters) : nil
        }
    }

    @Test func strongEmphasisAroundQuotesClosesBeforeALetter() {
        let reply = PageReply.text("페이지 제목은 **\"GitHub Status\"**입니다.")
        #expect(bold(reply) == ["\"GitHub Status\""])
        #expect(String(reply.characters) == "페이지 제목은 \"GitHub Status\"입니다.")
    }

    @Test func ordinaryEmphasisAndCodeSpansStayAsBefore() {
        #expect(bold(PageReply.text("A **bold** word.")) == ["bold"])
        #expect(bold(PageReply.text("- **한 일:** 탭을 열었음")) == ["한 일:"])
        let code = PageReply.text("Run `a **\"b\"**c` now")
        #expect(String(code.characters) == "Run a **\"b\"**c now")
    }

    /// Bold around a code span, with a letter right after it, as in **`name`**로, loses its marks too.
    @Test func boldAroundACodeSpanLosesItsMarks() {
        let reply = PageReply.text("파일 이름은 **`arch-upload-test.txt`**로 나왔고 이름**`b`**도 있음.")
        #expect(String(reply.characters) == "파일 이름은 arch-upload-test.txt로 나왔고 이름b도 있음.")
        let bold = reply.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }.map { String(reply[$0.range].characters) }
        #expect(bold == ["arch-upload-test.txt", "b"])
    }

    /// Bold italic between three asterisks loses its marks, also before punctuation.
    @Test func boldItalicLosesItsMarks() {
        let reply = PageReply.text("이 문장에는 ***굵은 기울임***, **굵게**와 *기울임*이 있음.")
        #expect(String(reply.characters) == "이 문장에는 굵은 기울임, 굵게와 기울임이 있음.")
        let both = reply.runs.filter { $0.inlinePresentationIntent == [.stronglyEmphasized, .emphasized] }.map { String(reply[$0.range].characters) }
        #expect(both == ["굵은 기울임"])
    }

    /// A range such as 3~5 stays as written, a pair of tildes strikes through as GitHub's Markdown does, and a code span keeps its tildes.
    @Test func singleTildesStayLiteralAndPairsStrikeThrough() {
        let reply = PageReply.text("탭 3~5개를 ~~닫음~~. 경로는 `~/Downloads`임.")
        #expect(String(reply.characters) == "탭 3~5개를 닫음. 경로는 ~/Downloads임.")
        let struck = reply.runs.filter { $0.inlinePresentationIntent?.contains(.strikethrough) == true }.map { String(reply[$0.range].characters) }
        #expect(struck == ["닫음"])
        #expect(PageReply.literalTildes("`a~b` c~d ~~e~~") == "`a~b` c\\~d ~~e~~")
    }

    private func links(_ reply: AttributedString) -> [String] {
        reply.runs.compactMap { run in run.link.map { "\(String(reply[run.range].characters)) -> \($0.absoluteString)" } }
    }

    /// A bare address that Markdown links ends before the parenthesis and particle after it, and shows once, not again in parentheses.
    @Test func bareAddressesEndBeforeTheTextAfterThemAndShowOnce() {
        let reply = PageReply.text("지금 보고 계신 탭은 **Claude**(claude.ai의 Google 로그인 팝업 페이지, https://claude.ai/login/popup-google-auth)입니다.")
        #expect(String(reply.characters) == "지금 보고 계신 탭은 Claude(claude.ai의 Google 로그인 팝업 페이지, https://claude.ai/login/popup-google-auth)입니다.")
        #expect(links(reply) == ["https://claude.ai/login/popup-google-auth -> https://claude.ai/login/popup-google-auth"])
        let particle = PageReply.text("링크는 https://a.com/b입니다")
        #expect(String(particle.characters) == "링크는 https://a.com/b입니다")
        #expect(links(particle) == ["https://a.com/b -> https://a.com/b"])
        let balanced = PageReply.text("See https://en.wikipedia.org/wiki/Foo_(bar).")
        #expect(links(balanced) == ["https://en.wikipedia.org/wiki/Foo_(bar) -> https://en.wikipedia.org/wiki/Foo_(bar)"])
        let www = PageReply.text("Go to www.example.com/path), then a@b.com.")
        #expect(String(www.characters) == "Go to www.example.com/path), then a@b.com.")
        #expect(links(www) == ["www.example.com/path -> http://www.example.com/path", "a@b.com -> mailto:a@b.com"])
        // A link written in Markdown still shows its address after its text.
        let written = PageReply.text("[Docs](https://a.com/docs)")
        #expect(String(written.characters) == "Docs (https://a.com/docs)")
    }
}
