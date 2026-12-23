// LaTeX and HTML in agent replies (docs/agents.md, Agent panel). A paragraph with inline LaTeX is drawn by TextKit 2 in the panel's font and line spacing, with each formula a SwiftMath view set on the line's baseline; copying it gives the formula's LaTeX. A formula on its own line is a SwiftMath view. HTML runs in a web view of its own only where its output goes, with its scripts and styles and without Arch's data.
import AppKit
import ARCHPrivateAPI
import Controls
import SwiftMath
import SwiftUI
import WebKit

/// Finds inline LaTeX: `\( … \)`, and `$ … $` where the opening dollar sign is not followed by a space and the closing one is not preceded by one or followed by a digit, as in TeX and KaTeX, so that prices stay text. Code spans and escaped dollar signs stay text.
enum AgentInlineMath {
    enum Segment: Equatable {
        case text(String)
        case math(String)
    }

    static func contains(_ text: String) -> Bool {
        guard text.contains("$") || text.contains("\\(") else { return false }
        return segments(of: text).contains { if case .math = $0 { return true } else { return false } }
    }

    static func segments(of text: String) -> [Segment] {
        let characters = Array(text)
        var segments: [Segment] = []
        var plain = ""
        var index = 0
        var inCode = false
        func flushPlain() {
            if !plain.isEmpty { segments.append(.text(plain)) }
            plain = ""
        }
        while index < characters.count {
            let character = characters[index]
            if character == "`" {
                inCode.toggle()
                plain.append(character)
                index += 1
                continue
            }
            if !inCode, character == "\\", index + 1 < characters.count {
                let next = characters[index + 1]
                if next == "(", let end = find(["\\", ")"], in: characters, from: index + 2) {
                    flushPlain()
                    segments.append(.math(String(characters[(index + 2) ..< end])))
                    index = end + 2
                    continue
                }
                // An escaped character, such as \$, stays as Markdown wrote it.
                plain.append(character)
                plain.append(next)
                index += 2
                continue
            }
            if !inCode, character == "$", index + 1 < characters.count, characters[index + 1] != "$", !characters[index + 1].isWhitespace {
                var end = index + 1
                var found: Int?
                while end < characters.count, characters[end] != "\n" || (end + 1 < characters.count && characters[end + 1] != "\n") {
                    if characters[end] == "\\" { end += 2; continue }
                    if characters[end] == "`" { break }
                    if characters[end] == "$" {
                        let before = characters[end - 1]
                        let after = end + 1 < characters.count ? characters[end + 1] : " "
                        if !before.isWhitespace, !after.isNumber, after != "$" { found = end }
                        break
                    }
                    end += 1
                }
                if let found, found > index + 1 {
                    flushPlain()
                    segments.append(.math(String(characters[(index + 1) ..< found])))
                    index = found + 1
                    continue
                }
            }
            plain.append(character)
            index += 1
        }
        flushPlain()
        return segments
    }

    private static func find(_ pattern: [Character], in characters: [Character], from start: Int) -> Int? {
        guard start <= characters.count - pattern.count else { return nil }
        for position in start ... (characters.count - pattern.count) where Array(characters[position ..< position + pattern.count]) == pattern {
            return position
        }
        return nil
    }
}

/// A SwiftMath label for one formula, in the panel's label color, which it resolves each time it draws, so that it follows the appearance.
@MainActor func agentMathLabel(_ latex: String, fontSize: CGFloat, mode: MTMathUILabelMode, isSecondary: Bool) -> MTMathUILabel? {
    var error: NSError?
    guard MTMathListBuilder.build(fromString: latex, error: &error) != nil, error == nil else { return nil }
    let label = MTMathUILabel()
    label.displayErrorInline = false
    label.labelMode = mode
    label.textAlignment = .left
    if let font = MTFontManager().latinModernFont(withSize: fontSize) { label.font = font }
    label.textColor = isSecondary ? ArchColor.nsSecondaryLabel : ArchColor.nsLabel
    label.latex = latex
    label.setAccessibilityElement(true)
    label.setAccessibilityRole(.staticText)
    label.setAccessibilityLabel(latex)
    return label
}

// MARK: Inline LaTeX

/// A formula in a line of text: its LaTeX, for copying, and its drawing, which SwiftMath makes each time TextKit draws the line, in the label color of the appearance the text shows in.
final class AgentMathAttachment: NSTextAttachment {
    let latex: String

    @MainActor init(latex: String, fontSize: CGFloat, isSecondary: Bool) {
        self.latex = latex
        super.init(data: nil, ofType: nil)
        guard let label = agentMathLabel(latex, fontSize: fontSize, mode: .text, isSecondary: isSecondary) else { return }
        let size = label.fittingSize
        label.frame = CGRect(origin: .zero, size: CGSize(width: ceil(size.width), height: ceil(size.height)))
        label.layout()
        // The formula sits on the baseline: its descent goes below the line, as a letter's does.
        let descent = label.displayList?.descent ?? 0
        bounds = CGRect(x: 0, y: -descent, width: label.frame.width, height: label.frame.height)
        let drawing = NSImage(size: label.frame.size, flipped: false) { rect in
            MainActor.assumeIsolated {
                // The label's color is the system's dynamic label color, which resolves to the appearance drawing now.
                label.layout()
                label.draw(rect)
            }
            return true
        }
        drawing.cacheMode = .never
        drawing.accessibilityDescription = latex
        image = drawing
    }

    required init?(coder: NSCoder) { nil }
}

/// A text view that copies plain text: a formula as its LaTeX between dollar signs, and a character that sets what it copies as (`agentCopyText`), such as a task's box, as that.
final class AgentMathTextView: NSTextView {
    var openLink: ((URL) -> Void)?

    /// A view for reading: selectable, not editable, with no background, inset, or padding, and as tall as its text.
    static func makeReadOnly() -> AgentMathTextView {
        let view = AgentMathTextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.drawsBackground = false
        view.isRichText = true
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.linkTextAttributes = [.foregroundColor: ArchColor.nsLink, .cursor: NSCursor.pointingHand]
        view.setContentHuggingPriority(.required, for: .vertical)
        return view
    }

    /// The size of the laid-out text at the proposed width, or at its own width when none is proposed, up to `widest`.
    func fittingSize(for proposal: ProposedViewSize, widest: CGFloat = 10_000) -> CGSize? {
        let proposed = proposal.width.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let width = proposed ?? widest
        frame.size.width = width
        textContainer?.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        guard let layout = textLayoutManager, let storage = textStorage else { return nil }
        // A centered or trailing text is measured at its own width as leading text, whose used width is its lines' and not the container's.
        let realigned = proposed == nil && textAlignment != .natural && textAlignment != .left && storage.length > 0
        if realigned { Self.align(storage, .natural) }
        layout.ensureLayout(for: layout.documentRange)
        let used = layout.usageBoundsForTextContainer
        if realigned {
            Self.align(storage, textAlignment)
            contentDidChange(refreshing: false)
        }
        let size = CGSize(width: proposed == nil ? ceil(used.width) : width, height: ceil(used.height))
        frame.size = size
        return size
    }

    /// Sets the alignment of every paragraph of a text.
    static func align(_ storage: NSTextStorage, _ alignment: NSTextAlignment) {
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
            let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            style.alignment = alignment
            storage.addAttribute(.paragraphStyle, value: style, range: range)
        }
        storage.endEditing()
    }

    /// The plain text of a range: line separators as line breaks, formulas as their LaTeX, and characters with `agentCopyText` as that text.
    static func plainText(of storage: NSAttributedString, in range: NSRange) -> String {
        var text = ""
        storage.enumerateAttributes(in: range) { attributes, piece, _ in
            if let copy = attributes[.agentCopyText] as? String {
                text += String(repeating: copy, count: piece.length)
            } else if let math = attributes[.attachment] as? AgentMathAttachment {
                text += "$\(math.latex)$"
            } else {
                text += storage.attributedSubstring(from: piece).string.replacingOccurrences(of: "\u{2028}", with: "\n")
            }
        }
        return text
    }

    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let storage = textStorage else { return super.writeSelection(to: pboard, types: types) }
        var text = ""
        for value in selectedRanges {
            let range = value.rangeValue
            guard range.length > 0 else { continue }
            text += Self.plainText(of: storage, in: range)
        }
        pboard.clearContents()
        return pboard.setString(text, forType: .string)
    }

    override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string] }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) { openLink?(url) }
    }

    // MARK: The reply's selection

    /// The selection across the reply this text belongs to, which a drag in it starts; nil outside a reply, where the text selects on its own.
    weak var replySelection: AgentReplySelection?
    var selectionKey: [Int] = []
    var selectionSeparator = "\n\n"
    /// The alignment the text's paragraphs have, which measuring its own width sets aside.
    var textAlignment: NSTextAlignment = .natural
    /// The range the reply's selection shows in this text, and whether in the focused color.
    private var shownSelection: (range: NSRange, active: Bool)?

    /// Draws the reply's selection again after the text changed, which drops what was drawn over the old text.
    func contentDidChange(refreshing: Bool = true) {
        guard let shown = shownSelection else { return }
        shownSelection = nil
        showSelection(shown.range, active: shown.active)
        if refreshing { replySelection?.refresh() }
    }

    /// Joins the selection of the reply the environment names, at the place in reading order it gives.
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

    /// A drag selects across the reply; a double or triple click selects a word or paragraph in this text alone, and a click on a link opens it.
    override func mouseDown(with event: NSEvent) {
        guard let replySelection, event.clickCount == 1, !isOnLink(event) else {
            replySelection?.clear()
            return super.mouseDown(with: event)
        }
        replySelection.track(event, from: self)
    }

    private func isOnLink(_ event: NSEvent) -> Bool {
        guard let window, let storage = textStorage else { return false }
        let index = characterIndex(for: window.convertPoint(toScreen: event.locationInWindow))
        guard index != NSNotFound, index < storage.length else { return false }
        return storage.attribute(.link, at: index, effectiveRange: nil) != nil
    }

    /// The reply's selection, filled behind the text: TextKit 2 draws the text in its layout fragments above this view's own drawing.
    override func draw(_ dirtyRect: NSRect) {
        if let shown = shownSelection, shown.range.length > 0, let layout = textLayoutManager, let content = layout.textContentManager,
           let start = content.location(content.documentRange.location, offsetBy: shown.range.location),
           let end = content.location(start, offsetBy: shown.range.length), let range = NSTextRange(location: start, end: end) {
            ArchColor.nsTextSelection(isActive: shown.active).setFill()
            let origin = textContainerOrigin
            // A text laid out lazily has no segment frames until its layout is ensured.
            layout.ensureLayout(for: range)
            layout.enumerateTextSegments(in: range, type: .selection, options: []) { _, frame, _, _ in
                frame.offsetBy(dx: origin.x, dy: origin.y).fill()
                return true
            }
        }
        super.draw(dirtyRect)
    }

    override func copy(_ sender: Any?) {
        if let replySelection, replySelection.hasSelection { _ = replySelection.writeSelection(to: .general) } else { super.copy(sender) }
    }

    override func selectAll(_ sender: Any?) {
        if let replySelection { replySelection.selectAll() } else { super.selectAll(sender) }
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)), replySelection?.hasSelection == true { return true }
        return super.validateUserInterfaceItem(item)
    }

    override func becomeFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.replySelection?.refresh() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        DispatchQueue.main.async { [weak self] in self?.replySelection?.refresh() }
        return super.resignFirstResponder()
    }
}

extension AgentMathTextView: AgentReplySegment {
    var segmentView: NSView { self }
    var selectableLength: Int { textStorage?.length ?? 0 }

    func selectionOffset(at windowPoint: NSPoint) -> Int {
        // A point beside the text, or above or below it, counts as the nearest point inside it.
        var point = convert(windowPoint, from: nil)
        point.x = min(max(point.x, bounds.minX), bounds.maxX)
        point.y = min(max(point.y, bounds.minY), bounds.maxY)
        let index = characterIndexForInsertion(at: point)
        return index == NSNotFound ? 0 : min(max(index, 0), selectableLength)
    }

    /// The reply's selection draws behind the text in the system's selection colors, the same in every text of the reply whichever has the focus (`draw(_:)`).
    func showSelection(_ range: NSRange?, active: Bool) {
        let shown = range.map { (range: $0, active: active) }
        guard shownSelection?.range != shown?.range || shownSelection?.active != shown?.active else { return }
        shownSelection = shown
        needsDisplay = true
    }

    func selectionText(in range: NSRange) -> String {
        guard let storage = textStorage else { return "" }
        let whole = NSRange(location: 0, length: storage.length)
        return Self.plainText(of: storage, in: NSIntersectionRange(range, whole))
    }
}

/// A paragraph with inline LaTeX, drawn by TextKit 2 in the font and line spacing the panel's text uses and in its colors, so that it reads as the paragraphs around it.
struct AgentMathText: NSViewRepresentable {
    /// A heading's weight, or a table header cell's semibold.
    enum Emphasis { case none, title, headline, strong }

    let text: String
    /// The inline Markdown of a piece of text, before the panel's styling.
    let inline: (String) -> AttributedString
    let textStyle: NSFont.TextStyle
    var emphasis: Emphasis = .none
    var isSecondary = false
    /// The alignment of its lines, as a table column's.
    var alignment: NSTextAlignment = .natural
    @Environment(\.openURL) private var openURL

    final class Coordinator {
        var drawn: (text: String, textStyle: NSFont.TextStyle, emphasis: Emphasis, isSecondary: Bool, alignment: NSTextAlignment)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AgentMathTextView {
        AgentMathTextView.makeReadOnly()
    }

    func updateNSView(_ view: AgentMathTextView, context: Context) {
        view.openLink = { openURL($0) }
        view.join(context.environment)
        view.textAlignment = alignment
        // A streaming reply updates often; the text is built again only when it changes.
        if let drawn = context.coordinator.drawn, drawn.text == text, drawn.textStyle == textStyle, drawn.emphasis == emphasis, drawn.isSecondary == isSecondary, drawn.alignment == alignment { return }
        context.coordinator.drawn = (text, textStyle, emphasis, isSecondary, alignment)
        let content = attributedText()
        if view.textStorage?.isEqual(to: content) != true {
            view.textStorage?.setAttributedString(content)
            view.contentDidChange()
        }
        view.setAccessibilityLabel(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: AgentMathTextView, context: Context) -> CGSize? {
        view.fittingSize(for: proposal)
    }

    /// The font the panel's text uses for this block: Body or Callout, or a heading's.
    var baseFont: NSFont {
        switch emphasis {
        case .none: return NSFont.preferredFont(forTextStyle: textStyle)
        case .title:
            let title = NSFont.preferredFont(forTextStyle: .title3)
            return NSFont.systemFont(ofSize: title.pointSize, weight: .semibold)
        case .headline: return NSFont.preferredFont(forTextStyle: .headline)
        case .strong: return NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: textStyle).pointSize, weight: .semibold)
        }
    }

    func attributedText() -> NSAttributedString {
        let font = baseFont
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = emphasis == .title ? 2 : 4
        paragraph.alignment = alignment
        let color: NSColor = isSecondary ? ArchColor.nsSecondaryLabel : ArchColor.nsLabel
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
        let result = NSMutableAttributedString()
        for segment in AgentInlineMath.segments(of: text) {
            switch segment {
            case .text(let piece):
                // The spaces around a formula stay, whatever the inline parser does with a piece's ends.
                let rendered = NSMutableAttributedString(attributedString: Self.appKitText(inline(piece), font: font, base: base))
                let leading = String(piece.prefix { $0 == " " }), trailing = String(piece.reversed().prefix { $0 == " " })
                if !leading.isEmpty, !rendered.string.hasPrefix(" ") { rendered.insert(NSAttributedString(string: leading, attributes: base), at: 0) }
                if !trailing.isEmpty, !rendered.string.hasSuffix(" ") { rendered.append(NSAttributedString(string: trailing, attributes: base)) }
                result.append(rendered)
            case .math(let latex):
                let attachment = AgentMathAttachment(latex: latex, fontSize: font.pointSize, isSecondary: isSecondary)
                if attachment.bounds.width > 0 {
                    let formula = NSMutableAttributedString(attachment: attachment)
                    formula.addAttributes(base, range: NSRange(location: 0, length: formula.length))
                    result.append(formula)
                } else {
                    // LaTeX that SwiftMath cannot read shows as written.
                    result.append(NSAttributedString(string: "$\(latex)$", attributes: base))
                }
            }
        }
        Self.linkBareAddresses(in: result)
        return result
    }

    /// The inline Markdown in AppKit's attributes, styled as the panel styles it: code spans on a light fill in the body font, strong emphasis in semibold, emphasis in italic, strikethrough struck, and links.
    static func appKitText(_ text: AttributedString, font: NSFont, base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for run in text.runs {
            var attributes = base
            let intent = run.inlinePresentationIntent ?? []
            var runFont = font
            if intent.contains(.stronglyEmphasized) { runFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold) }
            if intent.contains(.emphasized) { runFont = NSFontManager.shared.convert(runFont, toHaveTrait: .italicFontMask) }
            attributes[.font] = runFont
            if intent.contains(.code) { attributes[.backgroundColor] = ArchColor.nsCodeSpanFill }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            result.append(NSAttributedString(string: String(text[run.range].characters), attributes: attributes))
        }
        return result
    }

    static func linkBareAddresses(in text: NSMutableAttributedString) {
        let plain = text.string
        guard plain.contains("http") || plain.contains("www."), let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return }
        for match in detector.matches(in: plain, range: NSRange(location: 0, length: (plain as NSString).length)) {
            // The address ends where `AgentBareAddress` ends it, not where the detector does.
            guard let detected = match.url, ["http", "https"].contains(detected.scheme ?? ""),
                  let bare = AgentBareAddress.link(in: (plain as NSString).substring(with: match.range)) else { continue }
            let range = NSRange(location: match.range.location, length: (bare.address as NSString).length)
            var plainRun = true
            text.enumerateAttributes(in: range) { attributes, _, _ in
                if attributes[.link] != nil || attributes[.backgroundColor] != nil || attributes[.attachment] != nil { plainRun = false }
            }
            if plainRun { text.addAttribute(.link, value: bare.url, range: range) }
        }
    }
}

// MARK: Display LaTeX

/// A formula on its own line, 15 percent larger than the text, scrolling sideways when it is wider than the panel. LaTeX that SwiftMath cannot read shows as written, in the code font. A selection across the reply covers it whole and copies it as its LaTeX between double dollar signs.
struct AgentMathBlock: View {
    let latex: String
    let textStyle: NSFont.TextStyle
    var isSecondary = false

    var body: some View {
        formula
    }

    /// The selection behind the drawn formula, as a text line's selection lies behind its letters and spans them rather than the panel's width.
    private var mark: some View {
        AgentSelectionMark(text: { [latex] in "$$\(latex)$$" }).allowsHitTesting(false)
    }

    @ViewBuilder private var formula: some View {
        let size = (NSFont.preferredFont(forTextStyle: textStyle).pointSize * 1.15).rounded()
        if agentMathLabel(latex, fontSize: size, mode: .display, isSecondary: isSecondary) != nil {
            ScrollView(.horizontal) {
                AgentMathLabelView(latex: latex, fontSize: size, isSecondary: isSecondary)
                    .fixedSize()
                    .padding(.vertical, 2)
                    .background(mark)
            }
            .scrollIndicators(.never)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: latex))
        } else {
            Text(verbatim: latex)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .background(mark)
        }
    }
}

struct AgentMathLabelView: NSViewRepresentable {
    let latex: String
    let fontSize: CGFloat
    let isSecondary: Bool

    func makeNSView(context: Context) -> MTMathUILabel {
        agentMathLabel(latex, fontSize: fontSize, mode: .display, isSecondary: isSecondary) ?? MTMathUILabel()
    }

    func updateNSView(_ label: MTMathUILabel, context: Context) {
        if label.latex != latex { label.latex = latex }
        label.textColor = isSecondary ? ArchColor.nsSecondaryLabel : ArchColor.nsLabel
        label.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView label: MTMathUILabel, context: Context) -> CGSize? {
        let size = label.fittingSize
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }
}

// MARK: HTML output

/// What an `html-preview` fence produces, in a web view of its own the height of its page: its scripts and styles run there, with no storage that lasts, no link to Arch's pages or data, and links opening in Arch. Vertical scrolling goes on to the panel.
struct AgentHTMLOutput: View {
    let html: String
    @Environment(\.openURL) private var openURL
    @State private var height: CGFloat = 40
    /// The page's text as it last read, which a selection across the reply copies.
    @State private var text = AgentHTMLText()

    var body: some View {
        AgentHTMLWebView(html: html, openLink: { openURL($0) }, height: $height, text: text)
            .frame(height: height)
            .modifier(AgentOutputBlock())
            .overlay(AgentSelectionMark(text: { [text] in text.value }, overContent: true).allowsHitTesting(false))
            .accessibilityLabel(localized("HTML output"))
    }
}

/// A page block in the conversation, as an HTML output and the page `hand_to_user` hands to the user draw it: the content's full width, on the code block's fill, which shows through a page that sets no background of its own, with rounded corners.
public struct AgentOutputBlock: ViewModifier {
    /// The block's corner radius, which a hosted engine view takes on its own layer, since a clip shape does not reach into it.
    public static let cornerRadius: CGFloat = 10

    public init() {}

    public func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity)
            .archBox(cornerRadius: Self.cornerRadius)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
    }
}

/// The text an HTML output's page shows, read again each time the page reports a new height.
final class AgentHTMLText {
    var value = ""
}

final class AgentHTMLWKWebView: WKWebView, ArchHorizontalScrolling {
    /// Whether the page, or an element in it, is wider than its box, as the page last reported; while it is, sideways scrolls belong to the page and not to the panel's swipe.
    var scrollsHorizontally = false

    func canScrollHorizontally(delta: CGFloat) -> Bool { scrollsHorizontally }

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { super.scrollWheel(with: event) } else { nextResponder?.scrollWheel(with: event) }
    }
}

struct AgentHTMLWebView: NSViewRepresentable {
    let html: String
    let openLink: (URL) -> Void
    @Binding var height: CGFloat
    var text = AgentHTMLText()

    /// The page reports its height whenever it changes, and whether anything in it scrolls sideways: the page itself or an element whose content is wider than its box and may scroll.
    static let heightScript = """
    (() => {
      const scrollsSideways = () => {
        const root = document.scrollingElement || document.documentElement;
        if (root.scrollWidth > root.clientWidth + 1) return true;
        for (const element of document.querySelectorAll("*")) {
          if (element.scrollWidth <= element.clientWidth + 1) continue;
          const overflow = getComputedStyle(element).overflowX;
          if (overflow === "auto" || overflow === "scroll") return true;
        }
        return false;
      };
      const report = () => {
        const sideways = window.webkit.messageHandlers.horizontal;
        if (sideways) sideways.postMessage(scrollsSideways() ? 1 : 0);
        window.webkit.messageHandlers.height.postMessage(Math.ceil(Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)));
      };
      new ResizeObserver(report).observe(document.documentElement);
      addEventListener("load", report);
      report();
    })();
    """

    /// The panel's light or dark appearance and its font, and no background, at the lowest precedence, so that a page that sets its own keeps them.
    /// The page and its body take their content's height, over a page's own, since the box takes the page's height: a page as tall as the box, through `height: 100%` or `min-height: 100vh`, would otherwise outgrow each new height by its margins and padding, up to the box's limit, and leave an empty box that scrolls inside.
    static let baseStyleScript = """
    (() => {
      const style = document.createElement("style");
      style.textContent = ":where(html) { color-scheme: light dark; font: 13px -apple-system, sans-serif; background: transparent; } html, body { height: auto !important; min-height: 0 !important; }";
      (document.head || document.documentElement).prepend(style);
    })();
    """

    /// Tells when the user presses a mouse button or a key, or clicks, in the page or a frame of it. It runs in a world of its own, which the page's scripts do not reach, and an event that a script makes is not trusted.
    static let userActionScript = """
    (() => {
      const handler = window.webkit.messageHandlers.userAction;
      for (const type of ["pointerdown", "click", "auxclick", "keydown"]) addEventListener(type, (event) => { if (event.isTrusted) handler.postMessage(1); }, true);
    })();
    """
    static let userActionWorld = WKContentWorld.world(name: "ArchHTMLOutput")

    /// A fragment becomes a page in the panel's font and colors; a whole document stays as written.
    static func document(_ html: String) -> String {
        if html.range(of: "<html", options: .caseInsensitive) != nil { return html }
        return #"<!doctype html><html><head><meta charset="utf-8"><meta name="color-scheme" content="light dark"><style>html,body{margin:0;padding:8px 12px;font:13px -apple-system,sans-serif}</style></head><body>"# + html + "</body></html>"
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Self.baseStyleScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: Self.heightScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: Self.userActionScript, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.userActionWorld))
        controller.add(context.coordinator.handler, name: "height")
        controller.add(context.coordinator.horizontalHandler, name: "horizontal")
        controller.add(context.coordinator.userActionHandler, contentWorld: Self.userActionWorld, name: "userAction")
        configuration.userContentController = controller
        let view = AgentHTMLWKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = false
        AgentHTMLTransparency.apply(to: view)
        context.coordinator.webView = view
        context.coordinator.loaded = html
        view.loadHTMLString(Self.document(html), baseURL: nil)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.parent = self
        guard context.coordinator.loaded != html else { return }
        context.coordinator.loaded = html
        view.loadHTMLString(Self.document(html), baseURL: nil)
    }

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "height")
        view.configuration.userContentController.removeScriptMessageHandler(forName: "horizontal")
        view.configuration.userContentController.removeScriptMessageHandler(forName: "userAction", contentWorld: userActionWorld)
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var parent: AgentHTMLWebView
        var loaded = ""
        weak var webView: WKWebView?
        lazy var handler = AgentHTMLNumberHandler { [weak self] value in
            guard let self else { return }
            let height = min(max(value, 20), 4000)
            if abs(height - self.parent.height) > 0.5 { self.parent.height = height }
            self.readText()
        }

        lazy var horizontalHandler = AgentHTMLNumberHandler { [weak self] value in
            (self?.webView as? AgentHTMLWKWebView)?.scrollsHorizontally = value > 0
        }

        /// When the user last clicked or pressed a key in the page.
        private var lastUserAction: TimeInterval = -.infinity

        lazy var userActionHandler = AgentHTMLNumberHandler { [weak self] _ in
            self?.lastUserAction = ProcessInfo.processInfo.systemUptime
        }

        init(_ parent: AgentHTMLWebView) { self.parent = parent }

        /// Reads the text the page shows, for a selection across the reply to copy. WebKit takes a script the app runs for the user's action, so this one runs outside the page's world, where no getter of the page can open a window with it.
        func readText() {
            let text = parent.text
            webView?.evaluateJavaScript("document.body ? document.body.innerText : \"\"", in: nil, in: .defaultClient) { result in
                if case .success(let value as String) = result { text.value = value.trimmingCharacters(in: .whitespacesAndNewlines) }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            readText()
        }

        /// The page itself, its anchors, and its frames load in place. An address the user goes to opens in Arch: a link the user follows, for which WebKit names the mouse button, or where a script goes within a second of the user's click or key. A script on its own opens nothing.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            let inFrame = action.targetFrame?.isMainFrame == false
            guard action.navigationType == .linkActivated || !inFrame, let url = action.request.url, ["http", "https", "mailto"].contains(url.scheme ?? "") else {
                let inPage = action.request.url?.absoluteString.prefix { $0 != "#" } == "about:blank"
                return decisionHandler(inFrame || inPage ? .allow : .cancel)
            }
            guard action.buttonNumber != 0 || ProcessInfo.processInfo.systemUptime - lastUserAction < 1 else { return decisionHandler(.cancel) }
            // A new tab would lose what a form posts, so its answer loads here.
            guard action.request.httpMethod == "GET" else { return decisionHandler(.allow) }
            parent.openLink(url)
            decisionHandler(.cancel)
        }

        /// WebKit asks for a window only when the user's action opens it (`javaScriptCanOpenWindowsAutomatically`).
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url, ["http", "https", "mailto"].contains(url.scheme ?? "") { parent.openLink(url) }
            return nil
        }
    }
}

/// The private API that lets HTML output's web view draw no background of its own, so that the output stands on the code block's fill as the reply's other blocks do. Without it the web view draws its own background, light or dark.
enum AgentHTMLTransparency {
    static let apiID = "WKWebView.drawsBackground"
    static let featureID = "agentHTMLOutputTransparency"

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: apiID, name: "WKWebView _setDrawsBackground:", framework: "WebKit") {
            WKWebView.instancesRespond(to: NSSelectorFromString("_setDrawsBackground:"))
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "Transparent HTML output in agent replies", apiIDs: [apiID], area: .agents))
    }

    @MainActor static func apply(to webView: WKWebView) {
        register()
        guard PrivateAPIFlags.shared.allows(featureID) else { return }
        webView.setValue(false, forKey: "drawsBackground")
    }
}

/// Receives a number the page posts, as its height or whether it scrolls sideways; the content controller keeps its handler, so this one holds nothing else.
final class AgentHTMLNumberHandler: NSObject, WKScriptMessageHandler {
    let receive: @MainActor (CGFloat) -> Void
    init(_ receive: @escaping @MainActor (CGFloat) -> Void) { self.receive = receive }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let value = message.body as? NSNumber else { return }
        MainActor.assumeIsolated { receive(CGFloat(truncating: value)) }
    }
}
