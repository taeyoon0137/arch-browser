// The session transcript as turns (docs/agent-panel-design.md, As built): the user's message, the work of the turn, and its answer.
// Every reply is written to the user and stays in view in order, as between tool calls or after the user answers a question, and so does each question with the user's answer; a finished turn folds its other steps, thinking, and notices into one line that opens.
// A running turn lists its steps, notes, and replies in order, with a live line under them.
// Replies render block Markdown: paragraphs, headings, lists, quotes, and code blocks, with inline Markdown inside them.
import AgentControl
import AI
import AppKit
import Controls
import CoreText
import Foundation
import SwiftUI

/// A turn of the transcript: the user's message, what the agent did, and the turn's footer once it finished.
struct AgentTurn: Identifiable {
    /// The user's message, or the notice of a turn Arch started, as when a watch fired, which stays in view when the turn's work folds.
    var user: AgentTranscriptItem?
    var body: [AgentTranscriptItem] = []
    var footer: AgentTranscriptItem?

    var id: UUID { user?.id ?? body.first?.id ?? footer?.id ?? UUID() }
    var isFinished: Bool { footer != nil }

    /// The last reply, which carries the turn's sources and Retry.
    var answer: AgentTranscriptItem? {
        body.last { if case .reply = $0.kind { return true } else { return false } }
    }

    /// What a finished turn keeps in view, in order: its replies, questions, and errors. Text the agent writes outside tool calls is for the user (`AgentHarness.sessionInstructions`), so every reply stays, also one between tool calls, such as the reply to an `ask_user` answer; a question stays with the user's answer, since the answer is the user's own words; errors stay so their action does.
    var kept: [AgentTranscriptItem] { body.filter(\.isKept) }

    /// Everything a finished turn folds away: steps other than questions, stages, thinking, and notices.
    var work: [AgentTranscriptItem] { body.filter { !$0.isKept } }

    static func turns(of items: [AgentTranscriptItem]) -> [AgentTurn] {
        var turns: [AgentTurn] = []
        var current = AgentTurn()
        for item in items {
            switch item.kind {
            case .user:
                if current.user != nil || !current.body.isEmpty || current.footer != nil { turns.append(current) }
                current = AgentTurn(user: item)
            case .notice where current.user == nil && current.body.isEmpty && current.footer == nil:
                // A notice that opens a turn heads it, as a message of the user's does.
                current = AgentTurn(user: item)
            case .turnFooter:
                current.footer = item
                turns.append(current)
                current = AgentTurn()
            default:
                current.body.append(item)
            }
        }
        if current.user != nil || !current.body.isEmpty { turns.append(current) }
        return turns
    }
}

extension AgentTranscriptItem {
    /// Whether a finished turn keeps the item in view rather than folding it (`AgentTurn.kept`): a reply, an error, or a step with the user's own answer to it.
    var isKept: Bool {
        switch kind {
        case .reply, .error: return true
        case .step(let step): return step.question != nil
        default: return false
        }
    }
}

extension AgentStep {
    /// An icon for the kind of action.
    var symbol: String {
        switch tool {
        case "open_tab", "show_tab", "reopen_closed_tab": return "plus.square.on.square"
        case "navigate": return "arrow.right.circle"
        case "close_tab", "close_sidebar_tab": return "xmark.square"
        case "read_text", "snapshot", "screenshot": return "doc.text.magnifyingglass"
        case "click", "type", "fill_input", "press", "select_option", "scroll", "hover", "drag": return "cursorarrow.click"
        case "list_sidebar", "list_tabs", "list_spaces", "session_info": return "sidebar.left"
        case "move_tab", "move_folder": return "arrow.up.arrow.down"
        case "create_folder", "rename_folder", "delete_folder": return "folder"
        case "create_space", "rename_space", "delete_space", "show_space": return "square.on.square"
        case "add_favorite", "remove_favorite", "move_favorite": return "star"
        case "split_view", "end_split_view": return "rectangle.split.2x1"
        case "set_tab_engine": return "gearshape"
        case "control_media": return "play.circle"
        case "set_appearance": return "circle.lefthalf.filled"
        case "search_history": return "clock.arrow.circlepath"
        case "wait_for": return "hourglass"
        case "ask_user", "request_approval", "hand_to_user", "request_tab": return "person.crop.circle.badge.questionmark"
        default: return "wrench.and.screwdriver"
        }
    }
}

/// One step as a line: the action's icon and sentence, orange with plain words when it did not go through, and Show Tab when it named a tab. A step that named a tab or kept its result's text opens when clicked to the tool it called, its tab, how it ended, and that text (`AgentStepDetails`); any other step stays a plain line whose sentence the user can select.
struct AgentActivityLine: View {
    let step: AgentStep
    var showTab: ((UUID) -> Void)?

    private var canOpen: Bool { step.resultText != nil || step.tabHandle != nil }

    var body: some View {
        AgentDisclosureLine(title: step.sentence, canOpen: canOpen) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: step.status == .ok ? step.symbol : step.status.symbol)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                // The sentence already says why a step did not go through ("Open a tab: you said no"). On a plain line it can be selected; a line that opens is a button, whose label holds no selectable text, and Copy stays in its context menu.
                if canOpen {
                    Text(step.sentence)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(step.sentence)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(step.status == .ok ? ArchColor.secondaryLabel : ArchColor.warning)
        } accessories: {
            if let showTab, step.tabHandle != nil, let tabID = step.tabID {
                Button(localized("Show Tab")) { showTab(tabID) }
                    .buttonStyle(.arch(.link, size: .small))
                    .help(localized("Show the tab this step used"))
            }
        } details: {
            AgentStepDetails(step: step)
                .padding(.leading, 24)
        }
        .contextMenu {
            Button(localized("Copy")) { AgentPasteboard.copy(step.sentence) }
            if let text = step.resultText { Button(localized("Copy Result")) { AgentPasteboard.copy(text) } }
        }
    }
}

/// An `ask_user` step, or a step the user answered with an instruction, as two short lines: the question or what the step asked to do, cut after two lines, and under it the user's answer, or why it has none in orange. It stands alone in the transcript and stays after the turn folds (`AgentTurn.kept`).
struct AgentQuestionLine: View {
    let step: AgentStep
    let question: AgentStepQuestion

    /// The question, or the step's sentence when the agent gave none.
    private var asked: String { question.text.isEmpty ? step.sentence : question.text }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: step.symbol)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(asked)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .help(asked)
                    .textSelection(.enabled)
            }
            .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "arrow.turn.down.right")
                    .foregroundStyle(.tertiary)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                if let answer = question.answer {
                    Text(answer)
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    // Skip denies the question; time running out, the turn's end, or a mode that refuses it leaves it unanswered.
                    Text(step.status == .denied ? localized("Skipped") : localized("Not answered"))
                        .foregroundStyle(step.status == .denied ? AnyShapeStyle(.secondary) : AnyShapeStyle(ArchColor.warning))
                }
            }
        }
        .contextMenu {
            Button(localized("Copy Question")) { AgentPasteboard.copy(asked) }
            if let answer = question.answer { Button(localized("Copy Answer")) { AgentPasteboard.copy(answer) } }
        }
    }
}

/// How long a turn has worked, as "1 min 12 s" or "42 s".
enum AgentDuration {
    static func text(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded()))
        return seconds >= 60 ? localized("\(seconds / 60) min \(seconds % 60) s") : localized("\(seconds) s")
    }
}

/// A run of a turn's items. A stage the agent named with `begin_stage` holds the steps that follow it and the thinking and notices between them, up to the next stage or a reply; steps before any stage, or after a reply, sit close together as one untitled list, which a reply, thought, or notice ends. Replies, which are written to the user, the turn's last item, and errors stand alone.
enum AgentTurnSegment: Identifiable {
    case stage(title: String?, id: UUID, items: [AgentTranscriptItem])
    case item(AgentTranscriptItem)

    var id: UUID {
        switch self {
        case .stage(_, let id, _): return id
        case .item(let item): return item.id
        }
    }

    static func segments(of items: [AgentTranscriptItem]) -> [AgentTurnSegment] {
        var result: [AgentTurnSegment] = []
        func appendToLast(_ item: AgentTranscriptItem) {
            guard case .stage(let title, let id, let run) = result.last else { return }
            result[result.count - 1] = .stage(title: title, id: id, items: run + [item])
        }
        for (index, item) in items.enumerated() {
            switch item.kind {
            case .step(let step) where step.isStage:
                result.append(.stage(title: step.sentence, id: item.id, items: []))
            // A question and its answer stand alone, as a reply does, so a stage that folds never hides them.
            case .step(let step) where step.question != nil:
                result.append(.item(item))
            case .step:
                if case .stage = result.last { appendToLast(item) } else { result.append(.stage(title: nil, id: item.id, items: [item])) }
            case .thinking, .notice:
                if case .stage(.some, _, _) = result.last, index < items.count - 1 { appendToLast(item) } else { result.append(.item(item)) }
            default:
                result.append(.item(item))
            }
        }
        return result
    }
}

/// A stage of a turn: its name with a spinner while it runs and the steps under it, folded to one line once the next stage begins or the turn ends, which the user can open again. Steps before any stage show as a plain list.
struct AgentStageGroup: View {
    let title: String?
    let items: [AgentTranscriptItem]
    let isCurrent: Bool
    let formatReply: (String) -> AttributedString
    let showTab: (UUID) -> Void
    /// The user's own choice to open or fold it, which outlasts the stage's end.
    @State private var opened: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isOpen: Bool { opened ?? isCurrent }
    private var steps: [AgentStep] {
        items.compactMap { if case .step(let step) = $0.kind { return step } else { return nil } }
    }

    var body: some View {
        if let title {
            let failed = steps.filter { $0.status != .ok }.count
            VStack(alignment: .leading, spacing: 7) {
                // The spinner or mark stays outside the button, and the button names itself, so an assistive app never resolves the button's label through an AppKit view inside it, which recursed without end (crash reports of 1 December).
                HStack(spacing: 6) {
                    Group {
                        if isCurrent {
                            AgentSpinner()
                        } else {
                            Image(systemName: failed > 0 ? "exclamationmark.circle" : "checkmark.circle")
                                .foregroundStyle(failed > 0 ? ArchColor.warning : ArchColor.secondaryLabel)
                        }
                    }
                    .frame(width: 16)
                    .accessibilityHidden(true)
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { opened = !isOpen }
                    } label: {
                        HStack(spacing: 6) {
                            Text(title)
                                .foregroundStyle(isCurrent ? ArchColor.label : ArchColor.secondaryLabel)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if !isOpen, !steps.isEmpty {
                                Text(verbatim: "\u{00B7} " + (steps.count == 1 ? localized("1 step") : localized("\(steps.count) steps")))
                                    .foregroundStyle(.tertiary)
                            }
                            AgentDisclosureChevron(isOpen: isOpen)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.archPlain)
                    .accessibilityLabel(Text(verbatim: title))
                    .accessibilityValue(Text(isCurrent ? localized("Working") : (steps.count == 1 ? localized("1 step") : localized("\(steps.count) steps"))))
                    .help(title)
                }
                if isOpen, !items.isEmpty {
                    lines.padding(.leading, 22).transformEnvironment(\.agentTableBleed) { $0.leading += 22 }.transition(.opacity)
                }
            }
        } else {
            lines
        }
    }

    private var lines: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(items) { item in
                switch item.kind {
                // Each row joins the running stage as the panel's rows do (`AgentItemMotion`), under the transcript's animation of the new row.
                case .step(let step):
                    AgentActivityLine(step: step, showTab: showTab)
                        .transition(AgentItemMotion.insertion(reduceMotion))
                case .reply(let text):
                    AgentMarkdownText(text: text, inline: formatReply, isSecondary: true)
                        .foregroundStyle(.secondary)
                        .transition(AgentItemMotion.insertion(reduceMotion))
                case .thinking(let text):
                    AgentThinkingLine(text: text, isOngoing: isCurrent && item.id == items.last?.id)
                        .transition(AgentItemMotion.insertion(reduceMotion))
                case .notice(let text):
                    Text(text)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(AgentItemMotion.insertion(reduceMotion))
                default:
                    EmptyView()
                }
            }
        }
    }
}

/// The line under a running turn's work: that it is working, how many steps so far, and for how long.
struct AgentWorkingLine: View {
    let start: Date
    let stepCount: Int

    var body: some View {
        HStack(spacing: 8) {
            AgentSpinner().frame(width: 16)
            Text(localized("Working"))
            if stepCount > 0 {
                Group {
                    Text(verbatim: "\u{00B7}").foregroundStyle(.tertiary)
                    Text(stepCount == 1 ? localized("1 step") : localized("\(stepCount) steps"))
                }
                // The count shows once the time has moved aside for it.
                .transition(.opacity.animation(.easeOut(duration: 0.15).delay(0.15)))
            }
            Text(verbatim: "\u{00B7}").foregroundStyle(.tertiary)
            Text(timerInterval: start...Date.distantFuture, countsDown: false)
                .monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// A finished turn's work as one line, "Worked in 18 steps · 1 min 12 s", that opens to every step, thought, and note in order.
struct AgentWorkSummary: View {
    let items: [AgentTranscriptItem]
    let duration: TimeInterval?
    let formatReply: (String) -> AttributedString
    let showTab: (UUID) -> Void
    @State private var isExpanded = false

    private var steps: [AgentStep] {
        items.compactMap { if case .step(let step) = $0.kind, !step.isStage { return step } else { return nil } }
    }

    var body: some View {
        let count = steps.count
        let failed = steps.filter { $0.status != .ok }.count
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) { isExpanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 16)
                    // A turn that only thought, with no step, says so rather than "Worked in 0 steps".
                    Text(count == 0 ? localized("Thought") : count == 1 ? localized("Worked in 1 step") : localized("Worked in \(count) steps"))
                        // The count keeps its line; the time and the failures after it wrap instead.
                        .lineLimit(1)
                        .fixedSize()
                    if let duration {
                        Text(verbatim: "\u{00B7} " + AgentDuration.text(duration)).foregroundStyle(.tertiary)
                    }
                    if failed > 0 {
                        Text(verbatim: "\u{00B7}").foregroundStyle(.tertiary)
                        Text(failed == 1 ? localized("1 did not go through") : localized("\(failed) did not go through")).foregroundStyle(ArchColor.warning)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.archPlain)
            if isExpanded {
                // Each stage of the finished turn, folded until the user opens it.
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(AgentTurnSegment.segments(of: items)) { segment in
                        switch segment {
                        case .stage(let title, _, let stageItems):
                            AgentStageGroup(title: title, items: stageItems, isCurrent: false, formatReply: formatReply, showTab: showTab)
                        case .item(let item):
                            AgentStageGroup(title: nil, items: [item], isCurrent: false, formatReply: formatReply, showTab: showTab)
                        }
                    }
                }
                .font(.callout)
                .padding(.leading, 22)
                .transformEnvironment(\.agentTableBleed) { $0.leading += 22 }
                .transition(.opacity)
            }
        }
    }
}

/// What a finished turn changed in the browser, as one card: folders, tabs, spaces, favorites, and closed tabs, by count.
struct AgentChangesCard: View {
    let steps: [AgentStep]

    private var lines: [(symbol: String, text: String)] {
        let done = steps.filter { $0.status == .ok }
        func count(_ tools: Set<String>) -> Int { done.filter { tools.contains($0.tool) }.count }
        var lines: [(String, String)] = []
        let spaces = count(["create_space"]), folders = count(["create_folder"]), moved = count(["move_tab", "move_folder"])
        let favorites = count(["add_favorite"]), closed = count(["close_sidebar_tab"]), opened = count(["open_tab"])
        let deletedFolders = count(["delete_folder"]), deletedSpaces = count(["delete_space"]), removedFavorites = count(["remove_favorite"])
        let renamed = count(["rename_folder", "rename_space"])
        if spaces > 0 { lines.append(("square.on.square", spaces == 1 ? localized("Made 1 space") : localized("Made \(spaces) spaces"))) }
        if folders > 0 { lines.append(("folder", folders == 1 ? localized("Made 1 folder") : localized("Made \(folders) folders"))) }
        if moved > 0 { lines.append(("arrow.up.arrow.down", moved == 1 ? localized("Moved 1 item") : localized("Moved \(moved) items"))) }
        if opened > 0 { lines.append(("plus.square.on.square", opened == 1 ? localized("Opened 1 tab") : localized("Opened \(opened) tabs"))) }
        if favorites > 0 { lines.append(("star", favorites == 1 ? localized("Added 1 pinned tab") : localized("Added \(favorites) pinned tabs"))) }
        if closed > 0 { lines.append(("xmark.square", closed == 1 ? localized("Closed 1 tab") : localized("Closed \(closed) tabs"))) }
        if renamed > 0 { lines.append(("pencil", renamed == 1 ? localized("Renamed 1 item") : localized("Renamed \(renamed) items"))) }
        if deletedFolders > 0 { lines.append(("folder.badge.minus", deletedFolders == 1 ? localized("Deleted 1 folder") : localized("Deleted \(deletedFolders) folders"))) }
        if deletedSpaces > 0 { lines.append(("minus.square", deletedSpaces == 1 ? localized("Deleted 1 space") : localized("Deleted \(deletedSpaces) spaces"))) }
        if removedFavorites > 0 { lines.append(("star.slash", removedFavorites == 1 ? localized("Removed 1 pinned tab") : localized("Removed \(removedFavorites) pinned tabs"))) }
        return lines
    }

    static func changesSidebar(_ steps: [AgentStep]) -> Bool {
        steps.contains { $0.status == .ok && ["create_space", "create_folder", "move_tab", "move_folder", "add_favorite", "remove_favorite", "close_sidebar_tab", "rename_folder", "delete_folder", "rename_space", "delete_space"].contains($0.tool) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(localized("Changed your browser"))
                .font(.callout.weight(.semibold))
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack(spacing: 8) {
                    Image(systemName: line.symbol)
                        .frame(width: 18, alignment: .center)
                        .foregroundStyle(.secondary)
                    Text(line.text)
                }
                .font(.callout)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .archBox(cornerRadius: 12)
    }
}

/// Block Markdown as CommonMark and GitHub draw it: paragraphs, headings (`#` and underlined), bullet, numbered, and task lists, quotes, fenced and indented code, tables, rules, images, footnotes, LaTeX, and HTML, each block's text with inline Markdown. Each run of consecutive paragraphs, headings, and list items is one TextKit text (`AgentProseText`); a quote, table cell, or footnote is a TextKit text with any formula in the line (`AgentMathText`), and a code block's lines one more (`AgentCodeText`); a formula on its own line is drawn by SwiftMath (`AgentMathBlock`); and HTML in a web view of its own, only where its output goes (`AgentHTMLOutput`). One selection spans all of them (`AgentReplySelection`).
struct AgentMarkdownText: View {
    private struct ReplyImage: View {
        let url: URL
        let alt: String
        @State private var image: NSImage?

        var body: some View {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text(verbatim: alt.isEmpty ? url.absoluteString : alt).foregroundStyle(.tertiary)
                    .task(id: url) {
                        let session = URLSession(configuration: .ephemeral)
                        defer { session.invalidateAndCancel() }
                        guard let (data, _) = try? await session.data(from: url), !Task.isCancelled else { return }
                        image = NSImage(data: data)
                    }
            }
        }
    }

    let text: String
    let inline: (String) -> AttributedString
    /// Text in the secondary color, as in a stage's notes.
    var isSecondary = false
    @Environment(\.font) private var font

    enum Block: Hashable {
        case paragraph(String)
        case heading(Int, String)
        case item(marker: String, depth: Int, text: String)
        /// A task list item: its box, ticked or not, in place of the bullet.
        case task(checked: Bool, depth: Int, text: String)
        case quote(String)
        case code(language: String, code: String)
        /// A table: its header cells, each column's alignment, and its rows, each with as many cells as the header.
        case table(header: [String], alignments: [ColumnAlignment], rows: [[String]])
        case rule
        case image(alt: String, url: URL)
        /// A formula on its own line: `$$ … $$`, `\[ … \]`, or a `math` fence.
        case math(String)
        /// HTML that runs where it stands: the output of an `html-preview` fence, without its code.
        case html(String)
        /// The footnotes the text defined, in the order it first cited them.
        case footnotes([String])
    }

    enum ColumnAlignment: Hashable { case leading, center, trailing }

    /// One selection across every block of the reply (`AgentReplySelection`).
    @State private var selection = AgentReplySelection()
    @State private var parser = Parser()

    var body: some View {
        let pieces = parser.pieces(for: text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { index, piece in
                Group {
                    switch piece {
                    case .prose(let blocks):
                        // Consecutive paragraphs, headings, and list items are one text.
                        AgentProseText(blocks: blocks, inline: inline, textStyle: textStyle, isSecondary: isSecondary)
                    case .block(let block):
                        view(for: block)
                    }
                }
                // Each piece's texts and blocks take their place in the reply's reading order.
                .environment(\.agentSelectionKey, [index])
                .padding(.top, index == 0 ? 0 : Self.spacing(before: piece.first, after: pieces[index - 1].last))
            }
        }
        .background(AgentReplySelectionHost(selection: selection))
        .environment(\.agentReplySelection, selection)
    }

    /// The space above a block: paragraphs and code apart by 12 points, list items by 4, headings with more room above them.
    static func spacing(before block: Block, after previous: Block) -> CGFloat {
        switch (previous, block) {
        case (.item, .item), (.task, .task), (.item, .task), (.task, .item): return 4
        case (_, .heading(let level, _)): return level <= 1 ? 18 : 14
        case (.heading, _): return 8
        default: return 12
        }
    }

    /// The text style the panel gives this text, which TextKit's paragraphs follow: Callout in a stage's notes, Body otherwise.
    private var textStyle: NSFont.TextStyle { font == .callout ? .callout : .body }

    /// The inline text with code spans on a light fill, strong emphasis in semibold, strikethrough struck, footnote marks raised, and bare addresses as links.
    static func styled(_ source: AttributedString) -> AttributedString {
        var styled = source
        for run in styled.runs {
            guard let intent = run.inlinePresentationIntent else { continue }
            if intent.contains(.code) {
                // A code span keeps the body font, so Korean in it spaces as the text around it does, and stands out by its fill.
                styled[run.range].backgroundColor = ArchColor.codeSpanFill
                styled[run.range].inlinePresentationIntent = nil
            } else if intent.contains(.stronglyEmphasized) {
                styled[run.range].font = .body.weight(.semibold)
            }
            if intent.contains(.strikethrough) {
                styled[run.range].strikethroughStyle = .single
            }
        }
        Self.linkBareAddresses(in: &styled)
        return styled
    }

    /// Addresses written without Markdown: http, https, and www. addresses outside code spans and links, ending where `AgentBareAddress` ends them.
    static func linkBareAddresses(in text: inout AttributedString) {
        let plain = String(text.characters)
        guard plain.contains("http") || plain.contains("www."), let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return }
        for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            // The address ends where `AgentBareAddress` ends it, not where the detector does.
            guard let detected = match.url, ["http", "https"].contains(detected.scheme ?? ""), let matched = Range(match.range, in: plain),
                  let bare = AgentBareAddress.link(in: String(plain[matched])) else { continue }
            let range = matched.lowerBound ..< plain.index(matched.lowerBound, offsetBy: bare.address.count)
            guard let lower = AttributedString.Index(range.lowerBound, within: text), let upper = AttributedString.Index(range.upperBound, within: text) else { continue }
            let found = text[lower ..< upper]
            guard found.runs.allSatisfy({ $0.link == nil && $0.backgroundColor == nil }) else { continue }
            text[lower ..< upper].link = bare.url
        }
    }

    /// A text block in TextKit 2, in the panel's font, line spacing, and colors, with any inline LaTeX in its lines, so that the reply's selection reaches it.
    private func textView(_ text: String, emphasis: AgentMathText.Emphasis = .none, secondary: Bool = false, alignment: NSTextAlignment = .natural) -> some View {
        AgentMathText(text: text, inline: inline, textStyle: textStyle, emphasis: emphasis, isSecondary: isSecondary || secondary, alignment: alignment)
    }

    @ViewBuilder private func view(for block: Block) -> some View {
        switch block {
        case .paragraph(let text):
            textView(text)
        case .heading(let level, let text):
            textView(text, emphasis: level <= 2 ? .title : .headline)
                .font(level <= 2 ? .title3.weight(.semibold) : .headline)
        case .item(let marker, let depth, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: marker.count > 1 ? 20 : 10, alignment: .trailing)
                textView(text)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .task(let checked, let depth, let text):
            // The box takes the 16 points a bullet and its space take, so a task's text starts where a bullet item's does.
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(Image(systemName: checked ? "checkmark.square.fill" : "square"))
                    .imageScale(.small)
                    .foregroundStyle(checked ? ArchColor.accent : ArchColor.secondaryLabel)
                    .frame(width: 14, alignment: .leading)
                    .accessibilityLabel(checked ? localized("Done") : localized("Not done"))
                textView(text)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(ArchColor.quoteBar).frame(width: 3)
                textView(text, secondary: true)
                    .foregroundStyle(.secondary)
            }
        case .code(let language, let code):
            AgentCodeBlock(language: language, code: code, isSecondary: isSecondary)
        case .table(let header, let alignments, let rows):
            table(header: header, alignments: alignments, rows: rows)
        case .rule:
            Divider()
        case .image(let alt, let url):
            ReplyImage(url: url, alt: alt)
                .id(url)
            // A selection across the reply covers the image whole and copies its description, or its address without one.
            .overlay(AgentSelectionMark(text: { alt.isEmpty ? url.absoluteString : alt }, overContent: true).allowsHitTesting(false))
            .accessibilityLabel(Text(verbatim: alt))
        case .math(let latex):
            AgentMathBlock(latex: latex, textStyle: textStyle, isSecondary: isSecondary)
        case .html(let html):
            AgentHTMLOutput(html: html)
        case .footnotes(let notes):
            // The notes as one text of numbered items in Callout, as a list's items are drawn: each number at the right of a 20-point column, 6 points before its note, 4 points between notes.
            VStack(alignment: .leading, spacing: 4) {
                Divider().opacity(0.5)
                AgentProseText(blocks: notes.enumerated().map { .item(marker: "\($0.offset + 1).", depth: 0, text: $0.element) }, inline: inline, textStyle: .callout, isSecondary: true)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    /// A table on the code block's fill: the header in semibold, a hairline under it and between the rows, and each cell's text wrapping within its column. Each column is as wide as its text needs; when the columns do not fit, a narrow one keeps its width and the wide ones share the rest, and a table too wide for that scrolls sideways (`AgentTableLayout`, `AgentScrollingTable`).
    private func table(header: [String], alignments: [ColumnAlignment], rows: [[String]]) -> some View {
        let cells = ([header] + rows).enumerated().flatMap { row, cells in
            cells.enumerated().map { (row: row, column: $0.offset, text: $0.element) }
        }
        return AgentScrollingTable(columns: header.count) {
            ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                tableCell(cell.text, alignment: alignments[cell.column], header: cell.row == 0, separated: cell.row > 0)
                    // Each cell follows the one before it in the reply's reading order, and copies after a tab in its row or a line break in a new one.
                    .transformEnvironment(\.agentSelectionKey) { $0 += [cell.row, cell.column] }
                    .environment(\.agentSelectionSeparator, cell.column > 0 ? "\t" : cell.row > 0 ? "\n" : "\n\n")
            }
        }
    }

    private func tableCell(_ text: String, alignment: ColumnAlignment, header: Bool, separated: Bool) -> some View {
        let frameAlignment: Alignment = alignment == .trailing ? .topTrailing : alignment == .center ? .top : .topLeading
        return textView(text, emphasis: header ? .strong : .none, alignment: alignment == .trailing ? .right : alignment == .center ? .center : .natural)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment)
            // The hairline above a row; the row's cells touch, so their lines join across the table.
            .overlay(alignment: .top) {
                if separated { VStack(spacing: 0) { Divider().opacity(0.5); Spacer(minLength: 0) } }
            }
    }

    static let headingPattern = try! NSRegularExpression(pattern: "^(#{1,6})\\s+(.*?)(\\s+#+\\s*)?$")
    static let bulletPattern = try! NSRegularExpression(pattern: "^[-*+]\\s+(.*)$")
    static let taskPattern = try! NSRegularExpression(pattern: "^[-*+]\\s+\\[([ xX])\\]\\s+(.*)$")
    static let numberPattern = try! NSRegularExpression(pattern: "^(\\d+)[.)]\\s+(.*)$")
    static let quotePattern = try! NSRegularExpression(pattern: "^>\\s?(.*)$")
    static let rulePattern = try! NSRegularExpression(pattern: "^(?:(?:-\\s*){3,}|(?:\\*\\s*){3,}|(?:_\\s*){3,})$")
    static let imagePattern = try! NSRegularExpression(pattern: "^!\\[([^\\]]*)\\]\\(<?([^)\\s>]+)>?(?:\\s+\"[^\"]*\")?\\)$")
    static let footnoteDefinitionPattern = try! NSRegularExpression(pattern: "^\\[\\^([^\\]]+)\\]:\\s?(.*)$")
    static let footnoteReferencePattern = try! NSRegularExpression(pattern: "\\[\\^([^\\]\\s]+)\\]")
    /// The fence language of Arch's HTML block, the one kind of HTML that runs in a reply.
    static let htmlPreviewLanguage = "html-preview"
    static let htmlBlockPattern = try! NSRegularExpression(pattern: "^<(?:!--|/?[A-Za-z][A-Za-z0-9-]*(?:\\s|/?>|$))")

    /// The capture groups of a whole-line match, or nil.
    static func match(_ pattern: NSRegularExpression, _ line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let result = pattern.firstMatch(in: line, range: range) else { return nil }
        return (1..<result.numberOfRanges).map { index in
            Range(result.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

    /// Reuse a completed prefix while a reply grows. A view can also be reused for unrelated text.
    final class Parser {
        private var source = ""
        private var rendered: [Piece] = []
        private var completed = ""
        private var prefix: [Block] = []
        private var mayHaveFootnotes = false

        func pieces(for text: String) -> [Piece] {
            if text == source { return rendered }
            if !completed.isEmpty, String(text.utf8.prefix(completed.utf8.count)) != completed {
                completed = ""
                prefix = []
                mayHaveFootnotes = false
            }
            let tail = String(decoding: text.utf8.dropFirst(completed.utf8.count), as: UTF8.self)
            let blocks = AgentMarkdownText.blocks(of: tail, after: prefix) { length, complete in
                self.completed += String(decoding: tail.utf8.prefix(length), as: UTF8.self)
                self.prefix = complete
            }
            source = text
            // Definitions at the end can renumber references anywhere in the reply.
            mayHaveFootnotes = mayHaveFootnotes || tail.contains("[^")
            rendered = AgentMarkdownText.pieces(of: mayHaveFootnotes ? resolvingFootnotes(blocks) : blocks)
            return rendered
        }
    }

    static func resolvingFootnotes(_ raw: [Block]) -> [Block] {
        var blocks = raw
        // Footnote definitions leave the flow; each mark becomes its note's number, raised.
        var definitions: [String: String] = [:]
        blocks.removeAll { block in
            guard case .paragraph(let paragraph) = block else { return false }
            let lines = paragraph.components(separatedBy: "\n")
            guard match(footnoteDefinitionPattern, lines[0]) != nil else { return false }
            // Each line that starts with [^id]: starts a note; the lines after it, until the next, continue it.
            var current: String?
            for line in lines {
                if let definition = match(footnoteDefinitionPattern, line) {
                    current = definition[0]
                    definitions[definition[0]] = definition[1]
                } else if let id = current {
                    definitions[id, default: ""] += "\n" + line
                }
            }
            return true
        }
        guard !definitions.isEmpty else { return blocks }
        var order: [String] = []
        func numbered(_ text: String) -> String {
            let matches = footnoteReferencePattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            // Numbers go to marks from the left; the replacements then run from the right, so the earlier ranges stay valid.
            for match in matches {
                guard let idRange = Range(match.range(at: 1), in: text) else { continue }
                let id = String(text[idRange])
                if definitions[id] != nil, !order.contains(id) { order.append(id) }
            }
            var result = text
            for match in matches.reversed() {
                guard let range = Range(match.range, in: text), let idRange = Range(match.range(at: 1), in: text),
                      let number = order.firstIndex(of: String(text[idRange])) else { continue }
                result.replaceSubrange(range, with: superscript(number + 1))
            }
            return result
        }
        // Marks are numbered in reading order, so the blocks are read from the first.
        blocks = blocks.map { block in
            switch block {
            case .paragraph(let text): return .paragraph(numbered(text))
            case .heading(let level, let text): return .heading(level, numbered(text))
            case .item(let marker, let depth, let text): return .item(marker: marker, depth: depth, text: numbered(text))
            case .task(let checked, let depth, let text): return .task(checked: checked, depth: depth, text: numbered(text))
            case .quote(let text): return .quote(numbered(text))
            case .table(let header, let alignments, let rows): return .table(header: header.map(numbered), alignments: alignments, rows: rows.map { $0.map(numbered) })
            default: return block
            }
        }
        let notes = order.compactMap { definitions[$0] }
        return notes.isEmpty ? blocks : blocks + [.footnotes(notes)]
    }

    /// A number in superscript digits, as a footnote mark.
    static func superscript(_ number: Int) -> String {
        let digits: [Character] = ["\u{2070}", "\u{00B9}", "\u{00B2}", "\u{00B3}", "\u{2074}", "\u{2075}", "\u{2076}", "\u{2077}", "\u{2078}", "\u{2079}"]
        return String(String(number).compactMap { $0.wholeNumberValue.map { digits[$0] } })
    }

    /// A table line's cells: the text between unescaped pipes, without the outer pipes, trimmed, with `\|` read as a pipe.
    static func cells(of line: String) -> [String] {
        var body = line.trimmingCharacters(in: .whitespaces)
        if body.hasPrefix("|") { body.removeFirst() }
        if body.hasSuffix("|"), !body.hasSuffix("\\|") { body.removeLast() }
        var cells: [String] = []
        var cell = ""
        var escaped = false
        var inCode = false
        var remainingTicks = 0
        for character in body {
            if !escaped, character == "`" { remainingTicks += 1 }
            escaped = !escaped && character == "\\"
        }
        escaped = false
        for character in body {
            if escaped {
                if character != "|" { cell.append("\\") }
                cell.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "`" {
                remainingTicks -= 1
                if inCode || remainingTicks > 0 { inCode.toggle() }
                cell.append(character)
            } else if character == "|", !inCode {
                cells.append(cell.trimmingCharacters(in: .whitespaces))
                cell = ""
            } else {
                cell.append(character)
            }
        }
        if escaped { cell.append("\\") }
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        return cells
    }

    /// The alignments a table's delimiter row gives, or nil when the line is not one: cells of dashes with optional colons.
    static func alignments(ofDelimiter line: String) -> [ColumnAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-"), trimmed.contains("|") else { return nil }
        var result: [ColumnAlignment] = []
        for cell in cells(of: trimmed) {
            guard !cell.isEmpty, cell.allSatisfy({ $0 == "-" || $0 == ":" }), cell.contains("-") else { return nil }
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): result.append(.center)
            case (false, true): result.append(.trailing)
            default: result.append(.leading)
            }
        }
        return result
    }

    private static func blocks(of text: String, after prefix: [Block], checkpoint: (Int, [Block]) -> Void) -> [Block] {
        var blocks = prefix
        var boundary: (line: Int, count: Int, last: Block)?
        var openFormula = false
        var paragraph: [String] = []
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        let lines = text.components(separatedBy: "\n")
        var index = 0
        while index < lines.count {
            let line = lines[index]
            index += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            // A fenced block runs to its closing fence or the end of the text, as while a reply streams.
            if (trimmed.hasPrefix("```") && !trimmed.drop(while: { $0 == "`" }).contains("`")) || trimmed.hasPrefix("~~~") {
                flush()
                let fence = String(trimmed.prefix { $0 == trimmed.first })
                let language = String(trimmed.dropFirst(fence.count)).trimmingCharacters(in: .whitespaces).components(separatedBy: .whitespaces).first?.lowercased() ?? ""
                var code: [String] = []
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    code.append(lines[index])
                    index += 1
                }
                index += 1
                let body = code.joined(separator: "\n")
                if ["math", "latex", "tex", "katex"].contains(language) {
                    blocks.append(.math(body))
                } else if language == Self.htmlPreviewLanguage {
                    // Arch's own block: only an `html-preview` fence runs, and it shows its output alone. Any other fence, `html` among them, is code.
                    if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { blocks.append(.html(body)) }
                } else {
                    blocks.append(.code(language: language, code: body))
                }
                continue
            }
            // A formula on lines of its own, between $$ or \[ and \].
            if paragraph.isEmpty, trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\[") {
                let close = trimmed.hasPrefix("$$") ? "$$" : "\\]"
                var body = String(trimmed.dropFirst(2))
                if let end = body.range(of: close) {
                    let rest = body[end.upperBound...].trimmingCharacters(in: .whitespaces)
                    if rest.isEmpty {
                        blocks.append(.math(String(body[..<end.lowerBound])))
                        continue
                    }
                } else {
                    var found = false
                    var collected = [body]
                    var lookahead = index
                    while lookahead < lines.count {
                        let next = lines[lookahead]
                        lookahead += 1
                        if let end = next.range(of: close) {
                            collected.append(String(next[..<end.lowerBound]))
                            found = next[end.upperBound...].trimmingCharacters(in: .whitespaces).isEmpty
                            break
                        }
                        collected.append(next)
                    }
                    if found {
                        body = collected.joined(separator: "\n")
                        blocks.append(.math(body))
                        index = lookahead
                        continue
                    }
                    // A later closing delimiter can absorb blank lines and everything after them.
                    openFormula = true
                }
            }
            if trimmed.isEmpty {
                flush()
                // Only a terminated blank line outside a block is a safe place to resume.
                if !openFormula, index < lines.count, let last = blocks.last {
                    boundary = (index, blocks.count, last)
                }
                continue
            }
            // An indented code block: four spaces or a tab, not inside a paragraph or a list.
            if paragraph.isEmpty, line.hasPrefix("    ") || line.hasPrefix("\t"), !(blocks.last.map(Self.isListItem) ?? false) {
                var code = [String(line.dropFirst(line.hasPrefix("\t") ? 1 : 4))]
                while index < lines.count, lines[index].hasPrefix("    ") || lines[index].hasPrefix("\t") || lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    let next = lines[index]
                    code.append(next.trimmingCharacters(in: .whitespaces).isEmpty ? "" : String(next.dropFirst(next.hasPrefix("\t") ? 1 : 4)))
                    index += 1
                }
                while code.last?.isEmpty == true { code.removeLast() }
                blocks.append(.code(language: "", code: code.joined(separator: "\n")))
                continue
            }
            // A table: a line with pipes, then a delimiter row with as many cells, then rows until a line without a pipe.
            if trimmed.contains("|"), index < lines.count, let alignments = alignments(ofDelimiter: lines[index]) {
                let header = cells(of: trimmed)
                if header.count == alignments.count {
                    flush()
                    index += 1
                    var rows: [[String]] = []
                    while index < lines.count {
                        let row = lines[index].trimmingCharacters(in: .whitespaces)
                        guard !row.isEmpty, row.contains("|") else { break }
                        let cells = cells(of: row)
                        rows.append(Array(cells.prefix(header.count)) + Array(repeating: "", count: max(0, header.count - cells.count)))
                        index += 1
                    }
                    blocks.append(.table(header: header, alignments: alignments, rows: rows))
                    continue
                }
            }
            // An HTML block runs to a blank line and shows as HTML code: only an `html-preview` fence runs.
            if paragraph.isEmpty, match(htmlBlockPattern, trimmed) != nil {
                var html = [line]
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                    html.append(lines[index])
                    index += 1
                }
                blocks.append(.code(language: "html", code: html.joined(separator: "\n")))
                continue
            }
            // A line of = or - under a paragraph line makes it a heading.
            if !paragraph.isEmpty, !trimmed.isEmpty, trimmed.allSatisfy({ $0 == "=" }) || (trimmed.allSatisfy({ $0 == "-" }) && trimmed.count >= 2) {
                let title = paragraph.joined(separator: " ")
                paragraph = []
                blocks.append(.heading(trimmed.first == "=" ? 1 : 2, title))
                continue
            }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count / 2
            if match(rulePattern, trimmed) != nil {
                flush()
                blocks.append(.rule)
            } else if let match = Self.match(Self.headingPattern, trimmed) {
                flush()
                blocks.append(.heading(match[0].count, match[1]))
            } else if let match = Self.match(Self.taskPattern, trimmed) {
                flush()
                blocks.append(.task(checked: match[0] != " ", depth: indent, text: match[1]))
            } else if let match = Self.match(Self.bulletPattern, trimmed) {
                flush()
                blocks.append(.item(marker: "\u{2022}", depth: indent, text: match[0]))
            } else if let match = Self.match(Self.numberPattern, trimmed) {
                flush()
                blocks.append(.item(marker: "\(match[0]).", depth: indent, text: match[1]))
            } else if let match = Self.match(Self.quotePattern, trimmed) {
                flush()
                // Lines of one quote stay together, as one block.
                if case .quote(let previous)? = blocks.last, index >= 2, lines[index - 2].trimmingCharacters(in: .whitespaces).hasPrefix(">") {
                    blocks[blocks.count - 1] = .quote(previous + "\n" + match[0])
                } else {
                    blocks.append(.quote(match[0]))
                }
            } else if paragraph.isEmpty, let match = Self.match(Self.imagePattern, trimmed), let url = URL(string: match[1]), ["http", "https"].contains(url.scheme ?? "") {
                blocks.append(.image(alt: match[0], url: url))
            } else if !paragraph.isEmpty || !(blocks.last.map(Self.isListItem) ?? false) || indent == 0 {
                paragraph.append(trimmed)
            } else {
                // A list item's continuation line joins its item.
                switch blocks[blocks.count - 1] {
                case .item(let marker, let depth, let text): blocks[blocks.count - 1] = .item(marker: marker, depth: depth, text: text + "\n" + trimmed)
                case .task(let checked, let depth, let text): blocks[blocks.count - 1] = .task(checked: checked, depth: depth, text: text + "\n" + trimmed)
                default: paragraph.append(trimmed)
                }
            }
        }
        flush()
        if let boundary {
            let length = lines.prefix(boundary.line).reduce(0) { $0 + $1.utf8.count + 1 }
            // A continuation below the blank line may have extended the last list item.
            var complete = Array(blocks.prefix(boundary.count - 1))
            complete.append(boundary.last)
            checkpoint(length, complete)
        }
        return blocks
    }

    static func isListItem(_ block: Block) -> Bool {
        switch block {
        case .item, .task: return true
        default: return false
        }
    }
}

/// A fenced code block: a header with its language, Wrap Lines, and Copy; its lines in a monospaced font, one line each unless wrapping is on; and keywords, strings, numbers, and comments in system colors when the block names a language. Its lines are one TextKit 2 text (`AgentCodeText`), which the reply's selection reaches.
struct AgentCodeBlock: View {
    let language: String
    let code: String
    /// Plain code in the secondary color, as in a stage's notes.
    var isSecondary = false
    @State private var wraps = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(language.isEmpty ? localized("Code") : Self.displayName(of: language))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                // Arch's small icon button, on while lines wrap.
                Button { wraps.toggle() } label: {
                    Image(systemName: wraps ? "arrow.left.and.right.text.vertical" : "text.alignleft")
                }
                .buttonStyle(.arch(.icon(isOn: wraps), size: .small))
                .help(wraps ? localized("Don\u{2019}t Wrap Lines") : localized("Wrap Lines"))
                .accessibilityLabel(wraps ? localized("Don\u{2019}t Wrap Lines") : localized("Wrap Lines"))
                AgentCopyButton(label: localized("Copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
            }
            .font(.caption)
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 2)
            Divider().opacity(0.5)
            if wraps {
                AgentCodeText(code: code, language: language, wraps: true, isSecondary: isSecondary)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                // Long lines scroll sideways inside the block instead of losing their ends.
                ScrollView(.horizontal) {
                    AgentCodeText(code: code, language: language, wraps: false, isSecondary: isSecondary)
                        .padding(12)
                }
                // No scroller under the code; the trailing 16 points fade out instead, so a line that goes on shows that it does.
                .scrollIndicators(.never)
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 16)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .archBox(cornerRadius: 10)
    }

    /// The height of one line of 12-point system monospaced text.
    static let lineHeight: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        return ceil(font.ascender - font.descender + font.leading)
    }()

    /// The name a reader knows a language by, from the short tag a fence carries.
    static func displayName(of language: String) -> String {
        let names = ["js": "JavaScript", "javascript": "JavaScript", "jsx": "JSX", "ts": "TypeScript", "typescript": "TypeScript", "tsx": "TSX",
                     "swift": "Swift", "py": "Python", "python": "Python", "rb": "Ruby", "ruby": "Ruby", "go": "Go", "rs": "Rust", "rust": "Rust",
                     "java": "Java", "kt": "Kotlin", "kotlin": "Kotlin", "c": "C", "cpp": "C++", "c++": "C++", "cs": "C#", "csharp": "C#",
                     "objc": "Objective-C", "objective-c": "Objective-C", "sh": "Shell", "bash": "Bash", "zsh": "Zsh", "shell": "Shell", "console": "Shell",
                     "json": "JSON", "yaml": "YAML", "yml": "YAML", "toml": "TOML", "xml": "XML", "html": "HTML", "css": "CSS", "scss": "SCSS",
                     "sql": "SQL", "md": "Markdown", "markdown": "Markdown", "diff": "Diff", "text": localized("Text"), "txt": localized("Text"),
                     "plaintext": localized("Text"), "php": "PHP", "lua": "Lua", "dart": "Dart", "r": "R", "graphql": "GraphQL", "dockerfile": "Dockerfile"]
        return names[language.lowercased()] ?? language
    }

    static let keywords: Set<String> = ["func", "let", "var", "if", "else", "for", "while", "return", "import", "class", "struct", "enum", "case", "switch", "default", "break", "continue", "in", "guard", "defer", "try", "catch", "throw", "throws", "async", "await", "public", "private", "internal", "static", "true", "false", "nil", "null", "None", "True", "False", "def", "lambda", "const", "function", "export", "from", "as", "new", "this", "self", "Self", "interface", "type", "extends", "implements", "package", "fn", "mut", "pub", "use", "impl", "match", "where", "do", "then", "fi", "echo", "elif", "with", "yield", "not", "and", "or", "is", "extension", "protocol", "init", "deinit", "override", "final", "some", "any"]

    static let tokenPattern = try! NSRegularExpression(pattern: "(//.*$|#.*$)|(\"(?:\\\\.|[^\"\\\\])*\"|'(?:\\\\.|[^'\\\\])*')|(\\b\\d+(?:\\.\\d+)?\\b)|(\\b[A-Za-z_][A-Za-z0-9_]*\\b)", options: [.anchorsMatchLines])

    /// The code in the 12-point monospaced font, every line as tall as the font's own line, so that a line with Korean or an emoji, drawn in a fallback font, does not break a tree's vertical rules; keywords, strings, numbers, and comments colored, and plain when the block names no language.
    static func highlighted(_ text: String, language: String, isSecondary: Bool = false) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        let result = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: isSecondary ? ArchColor.nsSecondaryLabel : ArchColor.nsLabel,
            .paragraphStyle: style,
        ])
        guard !language.isEmpty, !["text", "txt", "plain", "plaintext"].contains(language.lowercased()) else { return result }
        let hashComments = ["python", "py", "bash", "sh", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml"].contains(language.lowercased())
        let ns = text as NSString
        for match in tokenPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let color: NSColor
            if match.range(at: 1).location != NSNotFound {
                let comment = ns.substring(with: match.range(at: 1))
                if comment.hasPrefix("#") && !hashComments { continue }
                color = SyntaxPalette.color("syntax-comment")
            } else if match.range(at: 2).location != NSNotFound {
                color = SyntaxPalette.color("syntax-string")
            } else if match.range(at: 3).location != NSNotFound {
                color = SyntaxPalette.color("syntax-number")
            } else if match.range(at: 4).location != NSNotFound, keywords.contains(ns.substring(with: match.range(at: 4))) {
                color = SyntaxPalette.color("syntax-keyword")
            } else {
                continue
            }
            result.addAttribute(.foregroundColor, value: color, range: match.range)
        }
        return result
    }
}

/// A code block's lines as one TextKit 2 text: at their own width, each on one line, unless they wrap at the block's width. The reply's selection reaches it, and it copies as the code.
struct AgentCodeText: NSViewRepresentable {
    let code: String
    let language: String
    let wraps: Bool
    var isSecondary = false

    final class Coordinator {
        var drawn: (code: String, language: String, isSecondary: Bool)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AgentMathTextView {
        AgentMathTextView.makeReadOnly()
    }

    func updateNSView(_ view: AgentMathTextView, context: Context) {
        view.join(context.environment)
        // A streaming reply updates often; the text is built again only when the code changes.
        if let drawn = context.coordinator.drawn, drawn.code == code, drawn.language == language, drawn.isSecondary == isSecondary { return }
        context.coordinator.drawn = (code, language, isSecondary)
        view.textStorage?.setAttributedString(AgentCodeBlock.highlighted(code, language: language, isSecondary: isSecondary))
        view.setAccessibilityLabel(code)
        view.invalidateIntrinsicContentSize()
        view.contentDidChange()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: AgentMathTextView, context: Context) -> CGSize? {
        // Unwrapped lines keep their own width, which the block's scroll area shows.
        view.fittingSize(for: wraps ? proposal : ProposedViewSize(width: nil, height: proposal.height), widest: 1_000_000)
    }
}

/// A small turning arc drawn by SwiftUI for work in progress, steady with Reduce Motion. It stands in for `ProgressView`, whose AppKit indicator made an assistive app's reading of the panel recurse without end (crash reports of 1 December).
struct AgentSpinner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                arc(angle: .zero)
            } else {
                TimelineView(.animation) { context in
                    arc(angle: .degrees(context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) * 360))
                }
            }
        }
        .frame(width: 11, height: 11)
        .accessibilityHidden(true)
    }

    private func arc(angle: Angle) -> some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(ArchColor.secondaryLabel, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .rotationEffect(angle)
    }
}

/// How far a reply's table may reach past its text column on each side to the edges of the panel's transcript, where a table that scrolls sideways starts and ends its scrolling area. Zero outside the panel.
struct AgentTableBleed: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
}

extension EnvironmentValues {
    @Entry var agentTableBleed = AgentTableBleed()
}

/// A reply's table in a sideways scroll area that reaches the transcript's edges, with the table itself where the reply's text starts. A table that fits the reply's width does not scroll and looks as it did; a wider one scrolls instead of being cut off or squeezed into columns too narrow to read.
struct AgentScrollingTable<Content: View>: View {
    let columns: Int
    @ViewBuilder let content: Content
    @Environment(\.agentTableBleed) private var bleed
    /// The reply's width, which the columns share before the table scrolls.
    @State private var available: CGFloat?

    var body: some View {
        ScrollView(.horizontal) {
            AgentTableLayout(columns: columns, available: available) { content }
                .archBox(cornerRadius: 10)
                .padding(.leading, bleed.leading)
                .padding(.trailing, bleed.trailing)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .padding(.leading, -bleed.leading)
        .padding(.trailing, -bleed.trailing)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { available = $0 }
    }
}

/// Lays out a table's cells, given row by row, in columns sized to their text. A column gets the width its widest cell needs on one line. When the columns need more than the width offered, the narrow columns keep their widths and the wide ones share what is left in proportion to what they need, so a column of numbers does not wrap while a column of sentences does. When they need less, the extra width goes to the columns in proportion, so the table spans the reply as its other blocks do. When sharing would leave a column narrower than `readableWidth` while its text needs more, each column instead gets what its text needs up to `widestColumn`, and the table grows wider than the width offered, for its scroll area to show. Each row is as tall as its tallest cell, and every cell fills its row.
struct AgentTableLayout: Layout {
    let columns: Int
    /// The width the columns share, which a scroll area does not offer; nil uses the width proposed.
    var available: CGFloat?
    /// The narrowest a column of text gets by sharing before the table scrolls instead, its cell's padding included.
    static let readableWidth: CGFloat = 120
    /// The widest a column gets in a table that scrolls; its text wraps within it.
    static let widestColumn: CGFloat = 320

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = columnWidths(for: available ?? proposal.width, subviews: subviews)
        return CGSize(width: widths.reduce(0, +), height: rowHeights(widths: widths, subviews: subviews).reduce(0, +))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = columnWidths(for: available ?? proposal.width ?? bounds.width, subviews: subviews)
        let heights = rowHeights(widths: widths, subviews: subviews)
        var y = bounds.minY
        for (row, height) in heights.enumerated() {
            var x = bounds.minX
            for column in 0..<columns {
                let index = row * columns + column
                guard index < subviews.count else { break }
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: widths[column], height: height))
                x += widths[column]
            }
            y += height
        }
    }

    /// Each column's width within the width offered, nil meaning as wide as the text needs.
    func columnWidths(for offered: CGFloat?, subviews: Subviews) -> [CGFloat] {
        guard columns > 0 else { return [] }
        var ideal = [CGFloat](repeating: 0, count: columns)
        for (index, subview) in subviews.enumerated() {
            ideal[index % columns] = max(ideal[index % columns], ceil(subview.sizeThatFits(.unspecified).width))
        }
        return Self.widths(offered, among: ideal)
    }

    /// The columns' widths: shared within `offered` while every column stays readable, or else what each needs up to `widestColumn`, wider than `offered`.
    static func widths(_ offered: CGFloat?, among ideal: [CGFloat]) -> [CGFloat] {
        let capped = ideal.map { min($0, widestColumn) }
        guard let offered, offered.isFinite else { return capped }
        let shared = share(offered, among: ideal)
        let readable = zip(shared, ideal).allSatisfy { $0 + 0.5 >= min($1, readableWidth) }
        return readable || capped.reduce(0, +) <= offered ? shared : capped
    }

    /// Splits a width among columns that need `ideal`, as the type's comment describes.
    static func share(_ offered: CGFloat?, among ideal: [CGFloat]) -> [CGFloat] {
        let needed = ideal.reduce(0, +)
        guard let offered, offered.isFinite, needed > 0 else { return ideal }
        if needed <= offered { return ideal.map { $0 + (offered - needed) * $0 / needed } }
        var widths = ideal
        var open = Set(ideal.indices)
        var left = offered
        // A column that needs no more than an even share of what is left keeps its width; repeat until none does.
        while true {
            let share = left / CGFloat(open.count)
            let narrow = open.filter { ideal[$0] <= share }
            if narrow.isEmpty || narrow.count == open.count { break }
            for column in narrow { left -= ideal[column] }
            open.subtract(narrow)
        }
        let wide = open.reduce(0) { $0 + ideal[$1] }
        for column in open { widths[column] = left * ideal[column] / wide }
        return widths
    }

    private func rowHeights(widths: [CGFloat], subviews: Subviews) -> [CGFloat] {
        guard columns > 0 else { return [] }
        let rows = (subviews.count + columns - 1) / columns
        return (0..<rows).map { row in
            (0..<columns).reduce(CGFloat(0)) { tallest, column in
                let index = row * columns + column
                guard index < subviews.count else { return tallest }
                return max(tallest, ceil(subviews[index].sizeThatFits(ProposedViewSize(width: widths[column], height: nil)).height))
            }
        }
    }
}

/// Where an address written without Markdown ends in a reply. Markdown's own autolinking and the link detector both run the address into what follows it: a closing parenthesis and Korean particles, as in `(…, https://a.com/b)입니다`. Here the address ends before an unbalanced `)` (a balanced pair, as in `/wiki/Foo_(bar)`, stays), before closing punctuation, quotes, and brackets at its end, and before a non-ASCII letter that follows an ASCII character other than a path or query separator (`/wiki/서울` stays).
public enum AgentBareAddress {
    /// The address at the start of `shown`, as written, and the URL it opens; nil when what is left is no web address.
    public static func link(in shown: String) -> (address: String, url: URL)? {
        let characters = Array(shown)
        var end = characters.count
        for index in characters.indices.dropFirst() where !characters[index].isASCII {
            let before = characters[index - 1]
            if before.isASCII, !"/=#?&-_%+".contains(before) { end = index; break }
        }
        var depth = 0
        for index in 0 ..< end {
            if characters[index] == "(" { depth += 1 }
            if characters[index] == ")" {
                if depth == 0 { end = index; break }
                depth -= 1
            }
        }
        while end > 0, ".,;:!?'\"*_~]}>".contains(characters[end - 1]) { end -= 1 }
        let address = String(characters[..<end])
        let full = address.lowercased().hasPrefix("www.") ? "http://" + address : address
        guard let url = URL(string: full), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return (address, url)
    }

    /// Whether a link's text is its own address, as Markdown's autolinking writes it: an http, https, or www. address, or an email address, whose link differs only by the scheme it adds and its percent encoding.
    public static func isBare(_ shown: String, linkingTo link: URL) -> Bool {
        let written = [link.absoluteString, link.absoluteString.removingPercentEncoding].compactMap { $0 }
        if link.scheme?.lowercased() == "mailto" { return written.contains("mailto:" + shown) }
        let lowered = shown.lowercased()
        guard lowered.hasPrefix("http://") || lowered.hasPrefix("https://") || lowered.hasPrefix("www.") else { return false }
        return written.contains(lowered.hasPrefix("www.") ? "http://" + shown : shown)
    }
}
