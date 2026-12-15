// The session panel's turns (docs/agent-panel-design.md): a model's title reply becomes a short title, a running turn groups consecutive steps while replies stand alone in order, and a finished turn keeps every reply in view.
import AgentControl
import Foundation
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

    /// 탭 정리 → 닫아도 되는 탭인지 확인 → 내부 탭 열기: the stage holds its steps and thinking up to the next stage or a reply; a reply, written to the user, stands alone in its place, and the steps after it form an untitled list.
    @Test func aStageHoldsTheStepsAndThinkingThatFollowIt() {
        func stage(_ title: String) -> AgentTranscriptItem {
            AgentTranscriptItem(.step(AgentStep(tool: AgentStage.tool, sentence: AgentStage.title(from: title), tabHandle: nil, tabID: nil, status: .ok)))
        }
        let open = AgentTranscriptItem(.step(AgentStep(tool: "open_tab", sentence: "내부 탭을 엶", tabHandle: "t1", tabID: nil, status: .ok)))
        let read = AgentTranscriptItem(.step(AgentStep(tool: "read_text", sentence: "페이지 글을 읽음", tabHandle: "t1", tabID: nil, status: .ok)))
        let thought = AgentTranscriptItem(.thinking("로그인 페이지인지 봐야 함"))
        let note = AgentTranscriptItem(.reply("이 탭은 로그인 페이지예요"))
        let close = AgentTranscriptItem(.step(AgentStep(tool: "close_tab", sentence: "탭을 닫음", tabHandle: "t1", tabID: nil, status: .ok)))
        let move = AgentTranscriptItem(.step(AgentStep(tool: "move_tab", sentence: "탭을 옮김", tabHandle: nil, tabID: nil, status: .ok)))
        let answer = AgentTranscriptItem(.reply("정리했음"))
        let items = [stage("닫아도 되는 탭인지 확인."), open, thought, read, note, close, stage("탭 옮기기"), move, answer]
        let segments = AgentTurnSegment.segments(of: items)
        #expect(segments.count == 5)
        guard case .stage(let first?, _, let firstItems) = segments[0], case .stage(let second?, _, let secondItems) = segments[3] else { Issue.record("stages missing"); return }
        #expect(first == "닫아도 되는 탭인지 확인" && firstItems.map(\.id) == [open.id, thought.id, read.id])
        if case .item(let reply) = segments[1] { #expect(reply.id == note.id) } else { Issue.record("the reply between steps is not alone") }
        if case .stage(nil, _, let rest) = segments[2] { #expect(rest.map(\.id) == [close.id]) } else { Issue.record("the steps after the reply are not an untitled list") }
        #expect(second == "탭 옮기기" && secondItems.map(\.id) == [move.id])
        if case .item(let last) = segments[4] { #expect(last.id == answer.id) } else { Issue.record("the answer is not alone") }
        #expect(AgentStage.title(from: String(repeating: "가", count: 80)).count == 60)
        #expect(AgentStepText.sentence(for: AgentToolCall(name: AgentStage.tool, arguments: ["title": "탭 옮기기\n둘째 줄"]), result: AgentToolResult(status: .ok, text: "")) == "탭 옮기기")
    }

    /// The agent answers the user's tab question, asks with `ask_user`, replies to the answer, works on, and asks once more: the finished turn keeps all three replies in view in order, so the reply to the answer is never folded away and the last question is not the turn's only text.
    @Test func aFinishedTurnKeepsEveryReplyInOrder() {
        func step(_ tool: String, _ sentence: String, _ status: AgentResultStatus = .ok) -> AgentTranscriptItem {
            AgentTranscriptItem(.step(AgentStep(tool: tool, sentence: sentence, tabHandle: nil, tabID: nil, status: status)))
        }
        let user = AgentTranscriptItem(.user("보고 있는 탭이 뭐야? 그리고 좋아하는 색을 물어봐."))
        let stage = AgentTranscriptItem(.step(AgentStep(tool: AgentStage.tool, sentence: "탭 확인", tabHandle: nil, tabID: nil, status: .ok)))
        let list = step("list_tabs", "탭 목록을 확인함")
        let tabReply = AgentTranscriptItem(.reply("지금 보고 계신 탭은 Example이에요."))
        let asked = step("ask_user", "질문함")
        let thought = AgentTranscriptItem(.thinking("파랑을 골랐으니 파란 테마를 찾아야 함"))
        let answerReply = AgentTranscriptItem(.reply("파랑을 고르셨네요. 파란 테마를 찾아볼게요."))
        let notice = AgentTranscriptItem(.notice("사용량 한도에 가까워짐"))
        let search = step("search_history", "기록을 검색함")
        let failed = AgentTranscriptItem(.error("연결이 끊겼어요", .retry))
        let askedAgain = step("ask_user", "질문함")
        let lastReply = AgentTranscriptItem(.reply("테마 두 개 중 어느 것이 좋아요?"))
        let footer = AgentTranscriptItem(.turnFooter(model: nil, usage: nil))
        let items = [user, stage, list, tabReply, asked, thought, answerReply, notice, search, failed, askedAgain, lastReply, footer]
        let turns = AgentTurn.turns(of: items)
        #expect(turns.count == 1)
        let turn = turns[0]
        #expect(turn.isFinished)
        #expect(turn.kept.map(\.id) == [tabReply.id, answerReply.id, failed.id, lastReply.id])
        #expect(turn.work.map(\.id) == [stage.id, list.id, asked.id, thought.id, notice.id, search.id, askedAgain.id])
        #expect(turn.answer?.id == lastReply.id)
        // Kept and folded items split the body with none lost.
        #expect(Set(turn.kept.map(\.id)).union(turn.work.map(\.id)) == Set(turn.body.map(\.id)) && turn.kept.count + turn.work.count == turn.body.count)
        // What the finished turn shows stands as one item each, in order; its folded work never holds a reply.
        let shown = AgentTurnSegment.segments(of: turn.kept)
        #expect(shown.map(\.id) == turn.kept.map(\.id))
        for segment in AgentTurnSegment.segments(of: turn.work) {
            if case .stage(_, _, let run) = segment { #expect(!run.contains { if case .reply = $0.kind { return true } else { return false } }) }
        }
    }

    /// An `ask_user` step keeps the question and the user's answer: the answer from the result, none after Cancel or when time ran out, and no question on any other tool's step.
    @Test func aQuestionStepKeepsTheQuestionAndTheAnswer() {
        let ask = AgentToolCall(name: "ask_user", arguments: ["question": "어느 테마가 좋아요?", "choices": ["파랑", "초록"]])
        let answered = AgentStepText.step(for: ask, result: AgentToolResult(status: .ok, text: "The user answered: 파랑", structured: ["answer": "파랑"]), tabHandle: nil, tabID: nil)
        #expect(answered.question == AgentStepQuestion(text: "어느 테마가 좋아요?", answer: "파랑"))
        let written = AgentStepText.step(for: ask, result: AgentToolResult(status: .ok, text: "The user answered: 둘 다 별로", structured: ["answer": "둘 다 별로"]), tabHandle: nil, tabID: nil)
        #expect(written.question?.answer == "둘 다 별로")
        let canceled = AgentStepText.step(for: ask, result: AgentToolResult(status: .denied, text: "The user chose not to answer."), tabHandle: nil, tabID: nil)
        #expect(canceled.question == AgentStepQuestion(text: "어느 테마가 좋아요?", answer: nil) && canceled.status == .denied)
        let late = AgentStepText.step(for: ask, result: AgentToolResult(status: .timeout, code: "notAnswered", text: "The user did not answer in Arch in time."), tabHandle: nil, tabID: nil)
        #expect(late.question?.answer == nil)
        #expect(AgentStepText.step(for: AgentToolCall(name: "ask_user"), result: AgentToolResult(status: .ok, text: "", structured: ["answer": "네"]), tabHandle: nil, tabID: nil).question
                == AgentStepQuestion(text: "", answer: "네"))
        #expect(AgentStepText.step(for: AgentToolCall(name: "list_tabs"), result: AgentToolResult(status: .ok, text: "", structured: ["answer": "x"]), tabHandle: nil, tabID: nil).question == nil)
    }

    /// A question with its answer stands alone inside a stage's run, so the stage's fold never hides it, and the finished turn keeps it in view between its replies; a step without a question still folds.
    @Test func aQuestionStaysInViewWhileTheTurnRunsAndAfterItFolds() {
        let stage = AgentTranscriptItem(.step(AgentStep(tool: AgentStage.tool, sentence: "테마 고르기", tabHandle: nil, tabID: nil, status: .ok)))
        let list = AgentTranscriptItem(.step(AgentStep(tool: "list_tabs", sentence: "탭 목록을 확인함", tabHandle: nil, tabID: nil, status: .ok)))
        let asked = AgentTranscriptItem(.step(AgentStep(tool: "ask_user", sentence: "질문함", tabHandle: nil, tabID: nil, status: .ok,
                                                        question: AgentStepQuestion(text: "어느 테마가 좋아요?", answer: "파랑"))))
        let canceled = AgentTranscriptItem(.step(AgentStep(tool: "ask_user", sentence: "질문함: 거절함", tabHandle: nil, tabID: nil, status: .denied,
                                                           question: AgentStepQuestion(text: "다른 것도 볼까요?", answer: nil))))
        let search = AgentTranscriptItem(.step(AgentStep(tool: "search_history", sentence: "기록을 검색함", tabHandle: nil, tabID: nil, status: .ok)))
        let reply = AgentTranscriptItem(.reply("파란 테마로 바꿨어요."))
        let items = [stage, list, asked, search, canceled, reply]
        let segments = AgentTurnSegment.segments(of: items)
        #expect(segments.map(\.id) == [stage.id, asked.id, search.id, canceled.id, reply.id])
        if case .stage(_, _, let run) = segments[0] { #expect(run.map(\.id) == [list.id]) } else { Issue.record("the stage is missing") }
        if case .item(let item) = segments[1] { #expect(item.id == asked.id) } else { Issue.record("the question is not alone") }
        let turn = AgentTurn.turns(of: [AgentTranscriptItem(.user("테마 바꿔줘"))] + items + [AgentTranscriptItem(.turnFooter(model: nil, usage: nil))])[0]
        #expect(turn.kept.map(\.id) == [asked.id, canceled.id, reply.id])
        #expect(turn.work.map(\.id) == [stage.id, list.id, search.id])
        #expect(AgentTurnSegment.segments(of: turn.kept).map(\.id) == turn.kept.map(\.id))
    }

    /// A kept conversation keeps a question's text and answer, and one an earlier build kept, with neither, reopens with plain steps.
    @Test func aKeptConversationKeepsTheQuestionAndTheAnswer() throws {
        let asked = AgentTranscriptItem(.step(AgentStep(tool: "ask_user", sentence: "질문함", tabHandle: nil, tabID: nil, status: .ok,
                                                        question: AgentStepQuestion(text: "어느 테마가 좋아요?", answer: "파랑"))))
        let canceled = AgentTranscriptItem(.step(AgentStep(tool: "ask_user", sentence: "질문함", tabHandle: nil, tabID: nil, status: .denied,
                                                           question: AgentStepQuestion(text: "다른 것도 볼까요?", answer: nil))))
        let data = try JSONEncoder().encode([AgentSavedSession.Item(asked), AgentSavedSession.Item(canceled)])
        let reopened = try JSONDecoder().decode([AgentSavedSession.Item].self, from: data).compactMap(\.transcriptItem)
        #expect(reopened.map(\.kind) == [asked.kind, canceled.kind])
        let earlier = Data(#"{"id":"\#(UUID().uuidString)","date":0,"kind":"step","text":"질문함","tool":"ask_user","status":"ok"}"#.utf8)
        let old = try JSONDecoder().decode(AgentSavedSession.Item.self, from: earlier).transcriptItem
        guard case .step(let step)? = old?.kind else { Issue.record("the earlier step did not reopen"); return }
        #expect(step.question == nil && step.sentence == "질문함")
    }

    /// The in-app agent's instructions say that its text outside tool calls is the user's to read and that it replies to an answer before going on.
    @Test func sessionInstructionsKeepTextForTheUser() {
        let text = AgentHarness.sessionInstructions
        for phrase in ["Every text you write outside tool calls is shown to the user", "name what you are doing with begin_stage", "reply to that answer in text before you go on",
                       "do not ask again what the user already answered"] {
            #expect(text.contains(phrase), "\(phrase)")
        }
        #expect(!text.contains("progress notes"))
    }

    /// The agents indicator's card names the running turn's latest stage, and none before the turn's first stage, even when an earlier turn had one.
    @Test func theCurrentStageIsTheRunningTurnsLatest() {
        func stage(_ title: String) -> AgentTranscriptItem.Kind {
            .step(AgentStep(tool: AgentStage.tool, sentence: title, tabHandle: nil, tabID: nil, status: .ok))
        }
        var transcript = AgentTranscript()
        transcript.beginTurn("탭 정리해 줘", isRetry: false)
        #expect(transcript.currentStageTitle == nil)
        transcript.append(stage("닫아도 되는 탭인지 확인"))
        transcript.append(.step(AgentStep(tool: "list_tabs", sentence: "탭 목록을 확인함", tabHandle: nil, tabID: nil, status: .ok)))
        #expect(transcript.currentStageTitle == "닫아도 되는 탭인지 확인")
        transcript.append(stage("탭 옮기기"))
        #expect(transcript.currentStageTitle == "탭 옮기기")
        transcript.endTurn(model: nil)
        transcript.beginTurn("고마워", isRetry: false)
        #expect(transcript.currentStageTitle == nil)
    }
}
