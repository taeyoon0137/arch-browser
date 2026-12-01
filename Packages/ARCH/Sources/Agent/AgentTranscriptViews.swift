// The session transcript as turns (docs/agent-panel-design.md, As built): the user's message, the work of the turn, and its answer.
// A finished turn folds its steps, thinking, and progress notes into one line that opens; its last reply stays in view.
// A running turn lists its steps, notes, and replies in order, with a live line under them.
// Replies render block Markdown: paragraphs, headings, lists, quotes, and code blocks, with inline Markdown inside them.
import AgentControl
import AI
import AppKit
import CoreText
import Foundation
import SwiftUI

/// A turn of the transcript: the user's message, what the agent did, and the turn's footer once it finished.
struct AgentTurn: Identifiable {
    var user: AgentTranscriptItem?
    var body: [AgentTranscriptItem] = []
    var footer: AgentTranscriptItem?

    var id: UUID { user?.id ?? body.first?.id ?? footer?.id ?? UUID() }
    var isFinished: Bool { footer != nil }

    /// The last reply, which a finished turn keeps in view.
    var answer: AgentTranscriptItem? {
        body.last { if case .reply = $0.kind { return true } else { return false } }
    }

    /// Errors stay in view so their action does.
    var errors: [AgentTranscriptItem] {
        body.filter { if case .error = $0.kind { return true } else { return false } }
    }

    /// Everything a finished turn folds away.
    var work: [AgentTranscriptItem] {
        body.filter { item in
            if item.id == answer?.id { return false }
            if case .error = item.kind { return false }
            return true
        }
    }

    static func turns(of items: [AgentTranscriptItem]) -> [AgentTurn] {
        var turns: [AgentTurn] = []
        var current = AgentTurn()
        for item in items {
            switch item.kind {
            case .user:
                if current.user != nil || !current.body.isEmpty || current.footer != nil { turns.append(current) }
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

extension AgentStep {
    /// An icon for the kind of action.
    var symbol: String {
        switch tool {
        case "open_tab", "show_tab", "reopen_closed_tab": return "plus.square.on.square"
        case "navigate": return "arrow.right.circle"
        case "close_tab", "close_sidebar_tab": return "xmark.square"
        case "read_text", "snapshot", "screenshot": return "doc.text.magnifyingglass"
        case "click", "type", "press", "select_option", "scroll", "hover": return "cursorarrow.click"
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

/// One step as a line: the action's icon and sentence, orange with plain words when it did not go through, and Show Tab when it named a tab.
struct AgentActivityLine: View {
    let step: AgentStep
    var showTab: ((UUID) -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: step.status == .ok ? step.symbol : step.status.symbol)
                .frame(width: 16)
                .accessibilityHidden(true)
            // The sentence already says why a step did not go through ("Open a tab: you said no").
            Text(step.sentence)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let showTab, step.tabHandle != nil, let tabID = step.tabID {
                Button(localized("Show Tab")) { showTab(tabID) }
                    .buttonStyle(.link)
                    .font(.caption)
            }
        }
        .foregroundStyle(step.status == .ok ? Color.secondary : Color.orange)
    }
}

/// How long a turn has worked, as "1 min 12 s" or "42 s".
enum AgentDuration {
    static func text(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded()))
        return seconds >= 60 ? localized("\(seconds / 60) min \(seconds % 60) s") : localized("\(seconds) s")
    }
}

/// A run of a turn's items. A stage the agent named with `begin_stage` holds the steps that follow it and the notes between them, up to the next stage; steps before any stage sit close together as one untitled list, which a note ends. The turn's last item, which may become its answer, and errors stand alone.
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
            case .step:
                if case .stage = result.last { appendToLast(item) } else { result.append(.stage(title: nil, id: item.id, items: [item])) }
            case .reply, .thinking, .notice:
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
                                .foregroundStyle(failed > 0 ? Color.orange : Color.secondary)
                        }
                    }
                    .frame(width: 16)
                    .accessibilityHidden(true)
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { opened = !isOpen }
                    } label: {
                        HStack(spacing: 6) {
                            Text(title)
                                .foregroundStyle(isCurrent ? Color.primary : Color.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if !isOpen, !steps.isEmpty {
                                Text(verbatim: "\u{00B7} " + (steps.count == 1 ? localized("1 step") : localized("\(steps.count) steps")))
                                    .foregroundStyle(.tertiary)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                                .rotationEffect(.degrees(isOpen ? 90 : 0))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(verbatim: title))
                    .accessibilityValue(Text(isCurrent ? localized("Working") : (steps.count == 1 ? localized("1 step") : localized("\(steps.count) steps"))))
                    .help(title)
                }
                if isOpen, !items.isEmpty {
                    lines.padding(.leading, 22).transition(.opacity)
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
                case .step(let step):
                    AgentActivityLine(step: step, showTab: showTab)
                        .transition(.opacity.combined(with: .offset(y: 4)))
                case .reply(let text):
                    AgentMarkdownText(text: text, inline: formatReply)
                        .foregroundStyle(.secondary)
                case .thinking(let text), .notice(let text):
                    Text(text)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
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
                Text(verbatim: "\u{00B7}").foregroundStyle(.tertiary)
                Text(stepCount == 1 ? localized("1 step") : localized("\(stepCount) steps"))
            }
            Text(verbatim: "\u{00B7}").foregroundStyle(.tertiary)
            Text(timerInterval: start...Date.distantFuture, countsDown: false)
                .monospacedDigit()
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

/// Every line of code, also a wrapped one or one drawn partly in a fallback font, as tall as a line of the monospaced font, where the system can set an exact line height.
struct AgentCodeLineHeight: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.lineHeight(.exact(points: AgentCodeBlock.lineHeight))
        } else {
            content
        }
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
                    Text(count == 1 ? localized("Worked in 1 step") : localized("Worked in \(count) steps"))
                    if let duration {
                        Text(verbatim: "\u{00B7} " + AgentDuration.text(duration)).foregroundStyle(.tertiary)
                    }
                    if failed > 0 {
                        Text(verbatim: "\u{00B7}").foregroundStyle(.tertiary)
                        Text(failed == 1 ? localized("1 did not go through") : localized("\(failed) did not go through")).foregroundStyle(.orange)
                    }
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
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
        if favorites > 0 { lines.append(("star", favorites == 1 ? localized("Added 1 favorite") : localized("Added \(favorites) favorites"))) }
        if closed > 0 { lines.append(("xmark.square", closed == 1 ? localized("Closed 1 tab") : localized("Closed \(closed) tabs"))) }
        if renamed > 0 { lines.append(("pencil", renamed == 1 ? localized("Renamed 1 item") : localized("Renamed \(renamed) items"))) }
        if deletedFolders > 0 { lines.append(("folder.badge.minus", deletedFolders == 1 ? localized("Deleted 1 folder") : localized("Deleted \(deletedFolders) folders"))) }
        if deletedSpaces > 0 { lines.append(("minus.square", deletedSpaces == 1 ? localized("Deleted 1 space") : localized("Deleted \(deletedSpaces) spaces"))) }
        if removedFavorites > 0 { lines.append(("star.slash", removedFavorites == 1 ? localized("Removed 1 favorite") : localized("Removed \(removedFavorites) favorites"))) }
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
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .quaternarySystemFill)))
    }
}

/// Block Markdown: paragraphs, headings, bullet and numbered lists, quotes, and fenced code blocks, each block's text with inline Markdown.
struct AgentMarkdownText: View {
    let text: String
    let inline: (String) -> AttributedString

    enum Block: Hashable {
        case paragraph(String)
        case heading(Int, String)
        case item(marker: String, depth: Int, text: String)
        case quote(String)
        case code(language: String, code: String)
    }

    var body: some View {
        let blocks = Self.blocks(of: text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(for: block)
                    .padding(.top, index == 0 ? 0 : Self.spacing(before: block, after: blocks[index - 1]))
            }
        }
        .textSelection(.enabled)
    }

    /// The space above a block: paragraphs and code apart by 12 points, list items by 4, headings with more room above them.
    static func spacing(before block: Block, after previous: Block) -> CGFloat {
        switch (previous, block) {
        case (.item, .item): return 4
        case (_, .heading(let level, _)): return level <= 1 ? 18 : 14
        case (.heading, _): return 8
        default: return 12
        }
    }

    /// The inline text with code spans in a monospaced font on a light fill and strong emphasis in semibold.
    private func styled(_ text: String) -> AttributedString {
        var styled = inline(text)
        for run in styled.runs {
            guard let intent = run.inlinePresentationIntent else { continue }
            if intent.contains(.code) {
                // A code span keeps the body font, so Korean in it spaces as the text around it does, and stands out by its fill.
                styled[run.range].backgroundColor = Color(nsColor: .quaternarySystemFill)
                styled[run.range].inlinePresentationIntent = nil
            } else if intent.contains(.stronglyEmphasized) {
                styled[run.range].font = .body.weight(.semibold)
            }
        }
        return styled
    }

    @ViewBuilder private func view(for block: Block) -> some View {
        switch block {
        case .paragraph(let text):
            Text(styled(text))
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let text):
            Text(styled(text))
                .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        case .item(let marker, let depth, let text):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: marker)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: marker.count > 1 ? 20 : 10, alignment: .trailing)
                Text(styled(text))
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(depth) * 16)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5).fill(Color(nsColor: .tertiaryLabelColor)).frame(width: 3)
                Text(styled(text))
                    .lineSpacing(4)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .code(let language, let code):
            AgentCodeBlock(language: language, code: code)
        }
    }

    static let headingPattern = try! NSRegularExpression(pattern: "^(#{1,6})\\s+(.*)$")
    static let bulletPattern = try! NSRegularExpression(pattern: "^[-*+]\\s+(.*)$")
    static let numberPattern = try! NSRegularExpression(pattern: "^(\\d+)[.)]\\s+(.*)$")
    static let quotePattern = try! NSRegularExpression(pattern: "^>\\s?(.*)$")

    /// The capture groups of a whole-line match, or nil.
    static func match(_ pattern: NSRegularExpression, _ line: String) -> [String]? {
        let range = NSRange(line.startIndex..., in: line)
        guard let result = pattern.firstMatch(in: line, range: range) else { return nil }
        return (1..<result.numberOfRanges).map { index in
            Range(result.range(at: index), in: line).map { String(line[$0]) } ?? ""
        }
    }

    static func blocks(of text: String) -> [Block] {
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        var language = ""
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let lines = code {
                    blocks.append(.code(language: language, code: lines.joined(separator: "\n")))
                    code = nil
                } else {
                    flush()
                    code = []
                    language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
                continue
            }
            if code != nil {
                code?.append(line)
                continue
            }
            if trimmed.isEmpty {
                flush()
                continue
            }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count / 2
            if let match = Self.match(Self.headingPattern, trimmed) {
                flush()
                blocks.append(.heading(match[0].count, match[1]))
            } else if let match = Self.match(Self.bulletPattern, trimmed) {
                flush()
                blocks.append(.item(marker: "\u{2022}", depth: indent, text: match[0]))
            } else if let match = Self.match(Self.numberPattern, trimmed) {
                flush()
                blocks.append(.item(marker: "\(match[0]).", depth: indent, text: match[1]))
            } else if let match = Self.match(Self.quotePattern, trimmed) {
                flush()
                blocks.append(.quote(match[0]))
            } else {
                paragraph.append(trimmed)
            }
        }
        if let lines = code { blocks.append(.code(language: language, code: lines.joined(separator: "\n"))) }
        flush()
        return blocks
    }
}

/// A fenced code block: a header with its language, Wrap Lines, and Copy; its lines in a monospaced font, one line each unless wrapping is on; and keywords, strings, numbers, and comments in system colors when the block names a language.
struct AgentCodeBlock: View {
    let language: String
    let code: String
    @State private var wraps = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(language.isEmpty ? localized("Code") : Self.displayName(of: language))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { wraps.toggle() } label: {
                    Image(systemName: wraps ? "arrow.left.and.right.text.vertical" : "text.alignleft")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(wraps ? Color.accentColor : Color.secondary)
                .help(wraps ? localized("Don\u{2019}t Wrap Lines") : localized("Wrap Lines"))
                .accessibilityLabel(wraps ? localized("Don\u{2019}t Wrap Lines") : localized("Wrap Lines"))
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: {
                    Group {
                        if copied { Text(localized("Copied")) } else { Image(systemName: "doc.on.doc") }
                    }
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(localized("Copy"))
                .accessibilityLabel(localized("Copy"))
            }
            .font(.caption)
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 2)
            Divider().opacity(0.5)
            if wraps {
                Text(Self.highlighted(code, language: language))
                    .font(Self.font)
                    .modifier(AgentCodeLineHeight())
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            } else {
                // Long lines scroll sideways inside the block instead of losing their ends.
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(code.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                            // Every line is as tall as the monospaced font's own line, so a line with Korean or an emoji, drawn in a fallback font, does not break a tree's vertical rules.
                            Text(Self.highlighted(line.isEmpty ? " " : line, language: language))
                                .font(Self.font)
                                .modifier(AgentCodeLineHeight())
                                .fixedSize()
                                .frame(height: Self.lineHeight, alignment: .leading)
                        }
                    }
                    .padding(12)
                    .textSelection(.enabled)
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
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .quaternarySystemFill)))
    }

    static let font = Font.system(size: 12, design: .monospaced)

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

    /// A system color as is in Dark Mode and mixed with black in Light Mode, where the bright system hues are too light to read on the block's gray.
    static func readable(_ color: NSColor, darkenedBy fraction: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return isDark ? color : (color.blended(withFraction: fraction, of: .black) ?? color)
        })
    }

    /// The text with keywords, strings, numbers, and comments colored; plain when the block names no language.
    static func highlighted(_ text: String, language: String) -> AttributedString {
        var result = AttributedString(text)
        guard !language.isEmpty, !["text", "txt", "plain", "plaintext"].contains(language.lowercased()) else { return result }
        let hashComments = ["python", "py", "bash", "sh", "zsh", "shell", "ruby", "rb", "yaml", "yml", "toml"].contains(language.lowercased())
        let ns = text as NSString
        for match in tokenPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let color: Color
            if match.range(at: 1).location != NSNotFound {
                let comment = ns.substring(with: match.range(at: 1))
                if comment.hasPrefix("#") && !hashComments { continue }
                color = Color(nsColor: .secondaryLabelColor)
            } else if match.range(at: 2).location != NSNotFound {
                color = Self.readable(.systemOrange, darkenedBy: 0.4)
            } else if match.range(at: 3).location != NSNotFound {
                color = Self.readable(.systemBlue, darkenedBy: 0.15)
            } else if match.range(at: 4).location != NSNotFound, keywords.contains(ns.substring(with: match.range(at: 4))) {
                color = Self.readable(.systemPink, darkenedBy: 0.25)
            } else {
                continue
            }
            guard let range = Range(match.range, in: text), let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].foregroundColor = color
        }
        return result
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
            .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            .rotationEffect(angle)
    }
}
