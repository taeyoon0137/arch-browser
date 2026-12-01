// The session panel's turns (docs/agent-panel-design.md): a model's title reply becomes a short title, and a running turn groups consecutive steps while replies stand alone in order.
import AgentControl
import Testing
@testable import Agent

@MainActor @Suite struct PanelTurnTests {
    @Test func titleReplyLosesQuotesAndPeriodAndStaysShort() {
        #expect(AgentSession.title(fromReply: "\"도쿄 출장 탭 정리\".\nextra") == "도쿄 출장 탭 정리")
        #expect(AgentSession.title(fromReply: "  \n") == nil)
        let long = String(repeating: "가", count: 60)
        #expect(AgentSession.title(fromReply: long)?.count == 40)
    }

    @Test func stepsBeforeAnyStageGroupAndANoteEndsThem() {
        let step = AgentStep(tool: "list_tabs", sentence: "탭 목록을 확인함", tabHandle: nil, tabID: nil, status: .ok)
        let items = [AgentTranscriptItem(.step(step)), AgentTranscriptItem(.step(step)), AgentTranscriptItem(.reply("중간 메모")), AgentTranscriptItem(.step(step))]
        let segments = AgentTurnSegment.segments(of: items)
        #expect(segments.count == 3)
        if case .stage(nil, _, let run) = segments[0] { #expect(run.count == 2) } else { Issue.record("first segment is not untitled steps") }
        if case .item(let item) = segments[1] { #expect(item.id == items[2].id) } else { Issue.record("second segment is not the reply") }
        #expect(segments[2].id == items[3].id)
    }

    /// 탭 정리 → 닫아도 되는 탭인지 확인 → 내부 탭 열기: the stage holds its steps and notes up to the next stage; the turn's last reply stands alone.
    @Test func aStageHoldsTheStepsAndNotesThatFollowIt() {
        func stage(_ title: String) -> AgentTranscriptItem {
            AgentTranscriptItem(.step(AgentStep(tool: AgentStage.tool, sentence: AgentStage.title(from: title), tabHandle: nil, tabID: nil, status: .ok)))
        }
        let open = AgentTranscriptItem(.step(AgentStep(tool: "open_tab", sentence: "내부 탭을 엶", tabHandle: "t1", tabID: nil, status: .ok)))
        let read = AgentTranscriptItem(.step(AgentStep(tool: "read_text", sentence: "페이지 글을 읽음", tabHandle: "t1", tabID: nil, status: .ok)))
        let note = AgentTranscriptItem(.reply("이 탭은 로그인 페이지임"))
        let move = AgentTranscriptItem(.step(AgentStep(tool: "move_tab", sentence: "탭을 옮김", tabHandle: nil, tabID: nil, status: .ok)))
        let answer = AgentTranscriptItem(.reply("정리했음"))
        let items = [stage("닫아도 되는 탭인지 확인."), open, note, read, stage("탭 옮기기"), move, answer]
        let segments = AgentTurnSegment.segments(of: items)
        #expect(segments.count == 3)
        guard case .stage(let first?, _, let firstItems) = segments[0], case .stage(let second?, _, let secondItems) = segments[1] else { Issue.record("stages missing"); return }
        #expect(first == "닫아도 되는 탭인지 확인" && firstItems.map(\.id) == [open.id, note.id, read.id])
        #expect(second == "탭 옮기기" && secondItems.map(\.id) == [move.id])
        if case .item(let last) = segments[2] { #expect(last.id == answer.id) } else { Issue.record("the answer is not alone") }
        #expect(AgentStage.title(from: String(repeating: "가", count: 80)).count == 60)
        #expect(AgentStepText.sentence(for: AgentToolCall(name: AgentStage.tool, arguments: ["title": "탭 옮기기\n둘째 줄"]), result: AgentToolResult(status: .ok, text: "")) == "탭 옮기기")
    }
}
