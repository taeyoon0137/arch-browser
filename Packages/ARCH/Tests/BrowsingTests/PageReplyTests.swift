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

    /// A range such as 3~5 stays as written, a pair of tildes makes no strikethrough, and a code span keeps its tildes.
    @Test func tildesStayLiteral() {
        let reply = PageReply.text("탭 3~5개를 ~~닫음~~. 경로는 `~/Downloads`임.")
        #expect(String(reply.characters) == "탭 3~5개를 ~~닫음~~. 경로는 ~/Downloads임.")
        #expect(!reply.runs.contains { $0.inlinePresentationIntent?.contains(.strikethrough) == true })
        #expect(PageReply.literalTildes("`a~b` c~d") == "`a~b` c\\~d")
    }
}
