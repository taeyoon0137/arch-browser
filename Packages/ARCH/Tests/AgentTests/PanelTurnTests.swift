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

    @Test func runningTurnGroupsConsecutiveStepsInOrder() {
        let step = AgentStep(tool: "list_tabs", sentence: "탭 목록을 확인함", tabHandle: nil, tabID: nil, status: .ok)
        let items = [AgentTranscriptItem(.step(step)), AgentTranscriptItem(.step(step)), AgentTranscriptItem(.reply("중간 메모")), AgentTranscriptItem(.step(step))]
        let segments = AgentTurnSegment.segments(of: items)
        #expect(segments.count == 3)
        if case .steps(let run) = segments[0] { #expect(run.count == 2) } else { Issue.record("first segment is not steps") }
        if case .item(let item) = segments[1] { #expect(item.id == items[2].id) } else { Issue.record("second segment is not the reply") }
        #expect(segments[2].id == items[3].id)
    }
}
