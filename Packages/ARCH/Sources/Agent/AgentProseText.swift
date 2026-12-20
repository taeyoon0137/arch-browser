// A run of a reply's prose blocks (paragraphs, headings, list items, and tasks) drawn as one TextKit 2 text, and the selection that spans a whole reply: a drag from any of its texts selects across every block, and copying gives the plain text in reading order (docs/agents.md, Agent panel).
import AppKit
import Controls
import SwiftUI

extension NSAttributedString.Key {
    /// What a character copies as in place of itself: a list marker's tabs, a task's box, or the line breaks between blocks.
    static let agentCopyText = NSAttributedString.Key("ArchAgentCopyText")
}

extension AgentMarkdownText {
    /// A piece of a reply's layout: consecutive prose blocks drawn as one text, or a block that has a view of its own.
    enum Piece: Equatable {
        case prose([Block])
        case block(Block)

        var first: Block {
            switch self {
            case .prose(let blocks): return blocks[0]
            case .block(let block): return block
            }
        }

        var last: Block {
            switch self {
            case .prose(let blocks): return blocks[blocks.count - 1]
            case .block(let block): return block
            }
        }
    }

    /// Paragraphs, headings, list items, and tasks are prose; quotes, code, tables, rules, images, formulas, HTML, and footnotes keep views of their own.
    static func isProse(_ block: Block) -> Bool {
        switch block {
        case .paragraph, .heading, .item, .task: return true
        default: return false
        }
    }

    /// The blocks with each run of consecutive prose blocks gathered into one piece.
    static func pieces(of blocks: [Block]) -> [Piece] {
        var pieces: [Piece] = []
        var run: [Block] = []
        for block in blocks {
            if isProse(block) {
                run.append(block)
            } else {
                if !run.isEmpty {
                    pieces.append(.prose(run))
                    run = []
                }
                pieces.append(.block(block))
            }
        }
        if !run.isEmpty { pieces.append(.prose(run)) }
        return pieces
    }
}

/// Consecutive prose blocks in one TextKit 2 text view, in the fonts, line spacing, colors, and spacing between blocks that the panel's SwiftUI text uses: headings in Title 3 semibold or Headline, list markers in the secondary color with monospaced digits in a column before a hanging indent, and task boxes in a 16-point column. Inline LaTeX, links, and code spans draw as in `AgentMathText`.
struct AgentProseText: NSViewRepresentable {
    let blocks: [AgentMarkdownText.Block]
    /// The inline Markdown of a piece of text, before the panel's styling.
    let inline: (String) -> AttributedString
    let textStyle: NSFont.TextStyle
    var isSecondary = false
    @Environment(\.openURL) private var openURL

    final class Coordinator {
        var blocks: [AgentMarkdownText.Block] = []
        var textStyle: NSFont.TextStyle?
        var isSecondary = false
        // TextKit uses UTF-16. The accessibility label expands markers and formulas independently.
        var ends: [(storage: Int, label: Int)] = []
        var label = ""
        var measured: CGSize?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AgentMathTextView {
        AgentMathTextView.makeReadOnly()
    }

    func updateNSView(_ view: AgentMathTextView, context: Context) {
        view.openLink = { openURL($0) }
        view.join(context.environment)
        update(view, coordinator: context.coordinator)
    }

    func update(_ view: AgentMathTextView, coordinator: Coordinator) {
        guard let storage = view.textStorage else { return }
        // A later delimiter or footnote can change earlier blocks. Keep only the identical prefix.
        var first = 0
        if coordinator.textStyle == textStyle, coordinator.isSecondary == isSecondary {
            while first < min(blocks.count, coordinator.blocks.count), blocks[first] == coordinator.blocks[first] {
                first += 1
            }
            if first == blocks.count, first == coordinator.blocks.count { return }
        }
        coordinator.blocks = blocks
        coordinator.textStyle = textStyle
        coordinator.isSecondary = isSecondary
        coordinator.ends.removeSubrange(first...)
        let offset = coordinator.ends.last?.storage ?? 0
        let labelLength = coordinator.ends.last?.label ?? 0
        let labelEnd = coordinator.label.utf8.index(coordinator.label.startIndex, offsetBy: labelLength)
        coordinator.label.removeSubrange(labelEnd...)
        let tail = attributedText(from: first, after: storage, offset: offset, coordinator: coordinator)
        let replaced = NSRange(location: offset, length: storage.length - offset)
        // After a partial deletion TextKit can retain the height of the removed lines.
        if tail.length < replaced.length {
            let content = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: NSRange(location: 0, length: offset)))
            content.append(tail)
            storage.setAttributedString(content)
        } else {
            storage.replaceCharacters(in: replaced, with: tail)
        }
        view.setAccessibilityLabel(coordinator.label)
        coordinator.measured = nil
        view.invalidateIntrinsicContentSize()
        view.contentDidChange()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: AgentMathTextView, context: Context) -> CGSize? {
        if let measured = context.coordinator.measured, proposal.width == measured.width, view.frame.size == measured {
            return measured
        }
        let size = view.fittingSize(for: proposal)
        context.coordinator.measured = size
        return size
    }

    /// The space a list's nesting adds per level, as the SwiftUI layout pads it.
    static let depthIndent: CGFloat = 16

    /// The blocks as one attributed string: each block a paragraph whose spacing before it is the panel's spacing between the two blocks, with a line break inside a block kept as a line separator so that it does not start a paragraph.
    private func attributedText(from first: Int, after storage: NSTextStorage, offset: Int, coordinator: Coordinator) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for index in first..<blocks.count {
            let block = blocks[index]
            let start = result.length
            defer {
                let range = NSRange(location: start, length: result.length - start)
                coordinator.label += AgentMathTextView.plainText(of: result, in: range)
                coordinator.ends.append((offset + result.length, coordinator.label.utf8.count))
            }
            let piece = NSMutableAttributedString(attributedString: Self.text(of: block, inline: inline, textStyle: textStyle, isSecondary: isSecondary))
            piece.mutableString.replaceOccurrences(of: "\n", with: "\u{2028}", options: [], range: NSRange(location: 0, length: piece.length))
            guard piece.length > 0 else { continue }
            // TextKit 2 adds a paragraph's line spacing above its first line too, so the spacing before it is what remains of the panel's spacing.
            let style = (piece.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            if index > 0, offset + result.length > 0 {
                let previous = blocks[index - 1]
                let spacing = AgentMarkdownText.spacing(before: block, after: previous)
                style.paragraphSpacingBefore = max(0, spacing - style.lineSpacing)
                // Copied text keeps a list's items on consecutive lines and puts a blank line between other blocks.
                var separator = result.length > 0
                    ? result.attributes(at: result.length - 1, effectiveRange: nil)
                    : storage.attributes(at: offset - 1, effectiveRange: nil)
                separator[.attachment] = nil
                separator[.link] = nil
                separator[.backgroundColor] = nil
                separator[.agentCopyText] = AgentMarkdownText.isListItem(block) && AgentMarkdownText.isListItem(previous) ? "\n" : "\n\n"
                result.append(NSAttributedString(string: "\n", attributes: separator))
            }
            piece.addAttribute(.paragraphStyle, value: style.copy(), range: NSRange(location: 0, length: piece.length))
            result.append(piece)
        }
        return result
    }

    /// One block's text with its paragraph style: a heading's font, or a list marker or task box before a hanging indent.
    static func text(of block: AgentMarkdownText.Block, inline: @escaping (String) -> AttributedString, textStyle: NSFont.TextStyle, isSecondary: Bool) -> NSAttributedString {
        func body(_ text: String, _ emphasis: AgentMathText.Emphasis = .none) -> NSMutableAttributedString {
            NSMutableAttributedString(attributedString: AgentMathText(text: text, inline: inline, textStyle: textStyle, emphasis: emphasis, isSecondary: isSecondary).attributedText())
        }
        let font = NSFont.preferredFont(forTextStyle: textStyle)
        let color: NSColor = isSecondary ? ArchColor.nsSecondaryLabel : ArchColor.nsLabel
        switch block {
        case .paragraph(let text):
            return body(text)
        case .heading(let level, let text):
            return body(text, level <= 2 ? .title : .headline)
        case .item(let marker, let depth, let text):
            // The marker ends at the right of a 10-point column, or 20 for a number, 6 points before the text, as in the SwiftUI layout.
            let leading = CGFloat(depth) * depthIndent
            let column: CGFloat = marker.count > 1 ? 20 : 10
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 4
            style.firstLineHeadIndent = leading
            style.headIndent = leading + column + 6
            style.tabStops = [NSTextTab(textAlignment: .right, location: leading + column), NSTextTab(textAlignment: .left, location: leading + column + 6)]
            let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
            let result = NSMutableAttributedString()
            var indent = base
            indent[.agentCopyText] = String(repeating: "  ", count: depth)
            result.append(NSAttributedString(string: "\t", attributes: indent))
            var markerAttributes = base
            markerAttributes[.font] = NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
            markerAttributes[.foregroundColor] = ArchColor.nsSecondaryLabel
            result.append(NSAttributedString(string: marker, attributes: markerAttributes))
            var gap = base
            gap[.agentCopyText] = " "
            result.append(NSAttributedString(string: "\t", attributes: gap))
            result.append(body(text))
            result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
            return result
        case .task(let checked, let depth, let text):
            // The box takes the 16 points a bullet and its space take, so a task's text starts where a bullet item's does.
            let leading = CGFloat(depth) * depthIndent
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 4
            style.firstLineHeadIndent = leading
            style.headIndent = leading + 16
            style.tabStops = [NSTextTab(textAlignment: .left, location: leading + 16)]
            let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
            let result = NSMutableAttributedString()
            let box = NSMutableAttributedString(attachment: taskBox(checked: checked, font: font))
            box.addAttributes(base, range: NSRange(location: 0, length: box.length))
            box.addAttribute(.agentCopyText, value: String(repeating: "  ", count: depth) + (checked ? "[x] " : "[ ] "), range: NSRange(location: 0, length: box.length))
            result.append(box)
            var gap = base
            gap[.agentCopyText] = ""
            result.append(NSAttributedString(string: "\t", attributes: gap))
            result.append(body(text))
            result.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: result.length))
            return result
        default:
            return NSAttributedString()
        }
    }

    /// A task's box: a filled, ticked square in the accent color, or an empty one in the secondary color, at the text's size in the small symbol scale, centered on the capital letters' height.
    static func taskBox(checked: Bool, font: NSFont) -> NSTextAttachment {
        let attachment = NSTextAttachment()
        let configuration = NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular, scale: .small)
            .applying(NSImage.SymbolConfiguration(paletteColors: [checked ? ArchColor.nsAccent : ArchColor.nsSecondaryLabel]))
        let name = checked ? "checkmark.square.fill" : "square"
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: checked ? localized("Done") : localized("Not done"))?.withSymbolConfiguration(configuration) else { return attachment }
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: ((font.capHeight - image.size.height) / 2).rounded(), width: image.size.width, height: image.size.height)
        return attachment
    }
}

// MARK: Selecting across a reply

/// A part of a reply that a selection across the reply covers: a text, whose characters it selects, or a block drawn otherwise, such as an image or a formula, which it covers whole.
@MainActor protocol AgentReplySegment: AnyObject {
    var segmentView: NSView { get }
    /// The segment's place in reading order: its piece's index in the reply, then its row and column in a table.
    var selectionKey: [Int] { get }
    /// What copied text puts between the segment and the one before it: a blank line between blocks, a tab between a table's cells, a line break between its rows.
    var selectionSeparator: String { get }
    var selectableLength: Int { get }
    /// The offset nearest a point in window coordinates within the segment's height.
    func selectionOffset(at windowPoint: NSPoint) -> Int
    /// Shows a range as selected, or no selection; `active` draws it in the selection color of a focused text, otherwise in the unfocused one.
    func showSelection(_ range: NSRange?, active: Bool)
    func selectionText(in range: NSRange) -> String
}

extension EnvironmentValues {
    /// The selection of the reply a view belongs to; nil outside a reply.
    @Entry var agentReplySelection: AgentReplySelection?
    @Entry var agentSelectionKey: [Int] = []
    @Entry var agentSelectionSeparator = "\n\n"
}

/// One selection across all of a reply's blocks. A drag that starts in any of the reply's texts, or between its blocks, follows the pointer through the blocks in reading order: the texts between its ends are selected whole, the ones at its ends in part, and an image, formula, or HTML output in its way is covered whole. Copy gives the plain text of every selected part in reading order, and Select All selects the whole reply.
@MainActor final class AgentReplySelection {
    private struct Position {
        weak var segment: AgentReplySegment?
        var offset: Int
    }

    private let members = NSHashTable<AnyObject>.weakObjects()
    /// The view behind the reply, which takes a drag that starts between blocks and scrolls the transcript while a drag goes past its edge.
    weak var host: NSView?
    private var anchor: Position?
    private var focus: Position?

    func register(_ segment: AgentReplySegment) { members.add(segment) }

    func unregister(_ segment: AgentReplySegment) {
        members.remove(segment)
        segment.showSelection(nil, active: false)
    }

    /// The segments in reading order.
    var segments: [AgentReplySegment] {
        members.allObjects.compactMap { $0 as? AgentReplySegment }.sorted { $0.selectionKey.lexicographicallyPrecedes($1.selectionKey) }
    }

    /// Whether any text or block is selected.
    var hasSelection: Bool { selectedRanges().contains { $0.range.length > 0 } }

    /// Each selected segment's range, in reading order, the ones at the ends possibly empty.
    func selectedRanges() -> [(segment: AgentReplySegment, range: NSRange)] {
        let ordered = segments
        guard let anchor, let focus, let anchorSegment = anchor.segment, let focusSegment = focus.segment,
              let anchorIndex = ordered.firstIndex(where: { $0 === anchorSegment }), let focusIndex = ordered.firstIndex(where: { $0 === focusSegment }) else { return [] }
        var start = (index: anchorIndex, offset: anchor.offset), end = (index: focusIndex, offset: focus.offset)
        if (end.index, end.offset) < (start.index, start.offset) { swap(&start, &end) }
        return (start.index ... end.index).map { index in
            let segment = ordered[index], length = segment.selectableLength
            let lower = index == start.index ? min(max(start.offset, 0), length) : 0
            let upper = index == end.index ? min(max(end.offset, 0), length) : length
            return (segment, NSRange(location: lower, length: max(0, upper - lower)))
        }
    }

    /// The selection as plain text in reading order, each segment after the first preceded by its separator.
    func selectedText() -> String {
        var text = ""
        for (index, part) in selectedRanges().enumerated() {
            if index > 0 { text += part.segment.selectionSeparator }
            text += part.segment.selectionText(in: part.range)
        }
        return text
    }

    func selectAll() {
        let ordered = segments
        guard let first = ordered.first, let last = ordered.last else { return }
        anchor = Position(segment: first, offset: 0)
        focus = Position(segment: last, offset: last.selectableLength)
        refresh()
    }

    /// Selects from one point to another in window coordinates, as a drag between them does.
    func select(from start: NSPoint, to end: NSPoint) {
        guard let from = position(at: start), let to = position(at: end) else { return clear() }
        anchor = Position(segment: from.segment, offset: from.offset)
        focus = Position(segment: to.segment, offset: to.offset)
        refresh()
    }

    func clear() {
        anchor = nil
        focus = nil
        refresh()
    }

    /// Draws the selection again in every segment, as after a segment's text changes or the focus moves.
    func refresh() {
        let selected = selectedRanges()
        let active = isActive
        for segment in segments {
            let range = selected.first { $0.segment === segment }?.range
            segment.showSelection(range.flatMap { $0.length > 0 ? $0 : nil }, active: active)
        }
    }

    /// Whether the reply has the focus in the key window, so that its selection draws in the focused color.
    private var isActive: Bool {
        guard let window = host?.window ?? segments.first?.segmentView.window, window.isKeyWindow, let responder = window.firstResponder as? NSView else { return false }
        return responder === host || segments.contains { $0.segmentView === responder }
    }

    func writeSelection(to board: NSPasteboard) -> Bool {
        board.clearContents()
        return board.setString(selectedText(), forType: .string)
    }

    /// The selection position at a point in window coordinates: the offset in the segment whose height holds the point, the last one left of it when several sit side by side, as a table's cells do; between segments, the end of the last segment above the point.
    func position(at point: NSPoint) -> (segment: AgentReplySegment, offset: Int)? {
        let ordered = segments
        guard !ordered.isEmpty else { return nil }
        let frames = ordered.map { $0.segmentView.convert($0.segmentView.bounds, to: nil) }
        let level = ordered.indices.filter { frames[$0].minY <= point.y && point.y <= frames[$0].maxY }
        if let first = level.first {
            let left = level.filter { frames[$0].minX <= point.x }
            // Of the segments left of the point, the one that starts furthest right; with none, the leftmost.
            let index = left.max { frames[$0].minX < frames[$1].minX || (frames[$0].minX == frames[$1].minX && $0 < $1) }
                ?? level.min { frames[$0].minX < frames[$1].minX } ?? first
            return (ordered[index], ordered[index].selectionOffset(at: point))
        }
        // Window coordinates grow upward: a segment above the point has its bottom over it.
        if let above = ordered.indices.last(where: { frames[$0].minY > point.y }) {
            return (ordered[above], ordered[above].selectableLength)
        }
        return (ordered[0], 0)
    }

    /// Follows a drag from a mouse-down in one of the reply's views until the button comes up, as a text view does: the selection runs from where it started to the pointer, the transcript scrolls while the pointer is past its edge, and a click that does not drag clears the selection. With Shift, the click extends the selection there is.
    func track(_ event: NSEvent, from view: NSView) {
        guard let window = view.window, let start = position(at: event.locationInWindow) else { return }
        for segment in segments { (segment as? NSTextView)?.setSelectedRange(NSRange(location: 0, length: 0)) }
        let extending = event.modifierFlags.contains(.shift) && anchor?.segment != nil
        if !extending { anchor = Position(segment: start.segment, offset: start.offset) }
        focus = Position(segment: start.segment, offset: start.offset)
        // The text the drag starts in takes the focus, so that Copy and Select All reach the selection.
        if let responder = (view as? AgentReplySegment)?.segmentView ?? (start.segment.segmentView as? NSTextView) ?? host {
            window.makeFirstResponder(responder)
        }
        refresh()
        var dragged = extending
        var last = event
        NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
        defer { NSEvent.stopPeriodicEvents() }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            if next.type == .leftMouseUp { break }
            if next.type == .leftMouseDragged {
                last = next
                dragged = true
            } else if !dragged {
                continue
            }
            host?.autoscroll(with: last)
            // A code block or table that scrolls sideways follows a drag that started in it.
            if view.enclosingScrollView !== host?.enclosingScrollView { view.autoscroll(with: last) }
            // The last drag event's point, which a periodic event during autoscroll keeps; the hardware pointer's location would miss input that arrives as events alone.
            guard let point = position(at: last.locationInWindow) else { continue }
            focus = Position(segment: point.segment, offset: point.offset)
            refresh()
        }
        if !dragged { clear() }
    }
}

/// A block the reply's selection covers whole, such as an image, a formula, or HTML output: a view behind or over it that lets the pointer through, fills its frame with the selection color while selected, square as a text line's selection is, and copies as its text. Behind a formula it takes the text selection's color; over an image or HTML output, which would hide it, it takes the half-strength color (`overContent`).
struct AgentSelectionMark: NSViewRepresentable {
    let text: () -> String
    var overContent = false

    func makeNSView(context: Context) -> AgentSelectionMarkView { AgentSelectionMarkView() }

    func updateNSView(_ view: AgentSelectionMarkView, context: Context) {
        view.text = text
        view.overContent = overContent
        view.join(context.environment)
    }
}

final class AgentSelectionMarkView: NSView, AgentReplySegment {
    var text: () -> String = { "" }
    var overContent = false
    weak var replySelection: AgentReplySelection?
    var selectionKey: [Int] = []
    var selectionSeparator = "\n\n"
    /// Whether it shows as selected, and in the focused color; nil when it is not selected.
    private var shown: Bool?

    func join(_ environment: EnvironmentValues) {
        if replySelection !== environment.agentReplySelection { replySelection?.unregister(self) }
        replySelection = environment.agentReplySelection
        selectionKey = environment.agentSelectionKey
        selectionSeparator = environment.agentSelectionSeparator
        if window != nil { replySelection?.register(self) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { replySelection?.unregister(self) } else { replySelection?.register(self) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var segmentView: NSView { self }
    var selectableLength: Int { 1 }

    func selectionOffset(at windowPoint: NSPoint) -> Int {
        // Below the block's middle is after it.
        windowPoint.y < convert(bounds, to: nil).midY ? 1 : 0
    }

    func showSelection(_ range: NSRange?, active: Bool) {
        let state: Bool? = range == nil ? nil : active
        guard state != shown else { return }
        shown = state
        needsDisplay = true
    }

    func selectionText(in range: NSRange) -> String { range.length > 0 ? text() : "" }

    override func draw(_ dirtyRect: NSRect) {
        guard let active = shown else { return }
        (overContent ? ArchColor.nsTextSelectionOverContent(isActive: active) : ArchColor.nsTextSelection(isActive: active)).setFill()
        bounds.fill()
    }
}

/// The view behind a reply: it holds the reply's selection, starts a drag that begins between blocks, and copies or selects all while it has the focus.
struct AgentReplySelectionHost: NSViewRepresentable {
    let selection: AgentReplySelection

    func makeNSView(context: Context) -> AgentReplySelectionHostView {
        let view = AgentReplySelectionHostView()
        view.selection = selection
        selection.host = view
        return view
    }

    func updateNSView(_ view: AgentReplySelectionHostView, context: Context) {
        view.selection = selection
        selection.host = view
    }
}

final class AgentReplySelectionHostView: NSView {
    weak var selection: AgentReplySelection?

    override var acceptsFirstResponder: Bool { selection?.hasSelection ?? false }

    override func mouseDown(with event: NSEvent) {
        guard let selection else { return super.mouseDown(with: event) }
        selection.track(event, from: self)
    }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.selection?.refresh() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.selection?.refresh() }
        return super.resignFirstResponder()
    }

    @objc func copy(_ sender: Any?) {
        _ = selection?.writeSelection(to: .general)
    }

    override func selectAll(_ sender: Any?) {
        selection?.selectAll()
    }
}
