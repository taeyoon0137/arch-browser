// Tests the panel's reply renderer (docs/agents.md, Agent panel): the blocks GitHub's Markdown draws, inline and display LaTeX through SwiftMath, copying a formula as its LaTeX, and HTML output that runs its scripts.
import AppKit
import Controls
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Agent

@MainActor @Suite struct MarkdownRendererTests {
    typealias M = AgentMarkdownText

    @Test func theBlocksGitHubDraws() {
        let text = """
        Title
        =====

        Subtitle
        --------

        | Cookie | Flags | Size |
        |:---|:---:|---:|
        | AID | `a\\|b` | 1 |
        | V2 | HttpOnly |

        - [x] done
        - [ ] open
          more of open
        1. first

        > one
        > two

        ***

        ![chart](https://example.com/chart.png)

            indented code

        ~~~swift
        let a = 1
        ~~~

        <div>raw</div>
        """
        let blocks = M.parse(text)
        #expect(blocks[0] == .heading(1, "Title"))
        #expect(blocks[1] == .heading(2, "Subtitle"))
        #expect(blocks[2] == .table(header: ["Cookie", "Flags", "Size"], alignments: [.leading, .center, .trailing], rows: [["AID", "`a|b`", "1"], ["V2", "HttpOnly", ""]]))
        #expect(blocks[3] == .task(checked: true, depth: 0, text: "done"))
        #expect(blocks[4] == .task(checked: false, depth: 0, text: "open\nmore of open"))
        #expect(blocks[5] == .item(marker: "1.", depth: 0, text: "first"))
        #expect(blocks[6] == .quote("one\ntwo"))
        #expect(blocks[7] == .rule)
        #expect(blocks[8] == .image(alt: "chart", url: URL(string: "https://example.com/chart.png")!))
        #expect(blocks[9] == .code(language: "", code: "indented code"))
        #expect(blocks[10] == .code(language: "swift", code: "let a = 1"))
        // HTML outside a fence is code: only an `html-preview` fence runs.
        #expect(blocks[11] == .code(language: "html", code: "<div>raw</div>"))
        #expect(blocks.count == 12)
    }

    @Test func displayMathHTMLFencesAndFootnotes() {
        let text = """
        Energy[^e] and time[^t], again energy[^e].

        $$E = mc^2$$

        $$
        \\int_0^1 x\\,dx
        $$

        \\[\\sum_{i=1}^n i\\]

        ```math
        \\frac{1}{2}
        ```

        ```html
        <b>bold</b>
        ```

        ```html-preview
        <i>shown</i>
        ```

        [^t]: Time note.
        [^e]: Energy note.
        """
        let blocks = M.parse(text)
        #expect(blocks[0] == .paragraph("Energy\u{00B9} and time\u{00B2}, again energy\u{00B9}."))
        #expect(blocks[1] == .math("E = mc^2"))
        #expect(blocks[2] == .math("\n\\int_0^1 x\\,dx\n"))
        #expect(blocks[3] == .math("\\sum_{i=1}^n i"))
        #expect(blocks[4] == .math("\\frac{1}{2}"))
        // An `html` fence is code; an `html-preview` fence is its output alone.
        #expect(blocks[5] == .code(language: "html", code: "<b>bold</b>"))
        #expect(blocks[6] == .html("<i>shown</i>"))
        #expect(blocks[7] == .footnotes(["Energy note.", "Time note."]))
        #expect(blocks.count == 8)
    }

    /// A reply still streaming keeps its open fence as code, and the blocks the panel drew before stay as they were.
    @Test func theEarlierBlocksStayAsTheyWere() {
        #expect(M.parse("```py\nprint(1)") == [.code(language: "py", code: "print(1)")])
        #expect(M.parse("## Plan\n- a\n  - b\n\nText\nmore") == [.heading(2, "Plan"), .item(marker: "\u{2022}", depth: 0, text: "a"), .item(marker: "\u{2022}", depth: 1, text: "b"), .paragraph("Text\nmore")])
        #expect(M.spacing(before: .item(marker: "\u{2022}", depth: 0, text: ""), after: .task(checked: false, depth: 0, text: "")) == 4)
        #expect(M.spacing(before: .heading(1, ""), after: .paragraph("")) == 18)
        #expect(M.spacing(before: .table(header: [], alignments: [], rows: []), after: .paragraph("")) == 12)
    }

    @Test func inlineLaTeXIsFoundAndPricesStayText() {
        typealias S = AgentInlineMath.Segment
        #expect(AgentInlineMath.segments(of: "Mass $E=mc^2$ and \\(a^2\\).") == [S.text("Mass "), .math("E=mc^2"), .text(" and "), .math("a^2"), .text(".")])
        #expect(!AgentInlineMath.contains("It costs $5 and $10 now."))
        #expect(!AgentInlineMath.contains("Price: $ 5 $"))
        #expect(!AgentInlineMath.contains("Escaped \\$x\\$ and `$code$`."))
        #expect(AgentInlineMath.contains("Inline $x_1$ here"))
    }

    @Test func formulasSitOnTheBaselineAndCopyAsLaTeX() throws {
        let attachment = AgentMathAttachment(latex: "\\frac{a}{b}", fontSize: 13, isSecondary: false)
        #expect(attachment.bounds.width > 0 && attachment.bounds.height > 13)
        #expect(attachment.bounds.minY < 0)
        #expect(agentMathLabel("\\frac{", fontSize: 13, mode: .text, isSecondary: false) == nil)
        // The formula draws in each appearance's label color: dark on light, light on dark.
        for (name, isLight) in [(NSAppearance.Name.aqua, true), (.darkAqua, false)] {
            let image = try #require(attachment.image)
            let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width * 2), pixelsHigh: Int(image.size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = image.size
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                image.draw(in: NSRect(origin: .zero, size: image.size))
                NSGraphicsContext.restoreGraphicsState()
            }
            var inked: [Double] = []
            for x in 0 ..< bitmap.pixelsWide { for y in 0 ..< bitmap.pixelsHigh { if let color = bitmap.colorAt(x: x, y: y), color.alphaComponent > 0.5 { inked.append(Double(color.usingColorSpace(.deviceRGB)?.brightnessComponent ?? 0)) } } }
            #expect(!inked.isEmpty, "\(name.rawValue)")
            let brightness = inked.reduce(0, +) / Double(max(inked.count, 1))
            #expect(isLight ? brightness < 0.5 : brightness > 0.5, "\(name.rawValue)")
        }

        let text = AgentMathText(text: "Sum $\\sum x$ is **big**", inline: { (try? AttributedString(markdown: $0)) ?? AttributedString($0) }, textStyle: .body)
        let content = text.attributedText()
        #expect(content.string.contains("\u{FFFC}"))
        let font = try #require(content.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        #expect(font.pointSize == NSFont.preferredFont(forTextStyle: .body).pointSize)
        let paragraph = try #require(content.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.lineSpacing == 4)
        let bold = try #require(content.attribute(.font, at: content.length - 1, effectiveRange: nil) as? NSFont)
        #expect(bold.fontDescriptor.symbolicTraits.contains(.bold))

        let view = AgentMathTextView(usingTextLayoutManager: true)
        view.textStorage?.setAttributedString(content)
        view.setSelectedRange(NSRange(location: 0, length: content.length))
        let board = NSPasteboard(name: NSPasteboard.Name("ArchMathTest-\(UUID().uuidString)"))
        #expect(view.writeSelection(to: board, types: [.string]))
        #expect(board.string(forType: .string) == "Sum $\\sum x$ is big")
        board.releaseGlobally()
    }

    @Test func unreadableLaTeXShowsAsWritten() {
        let text = AgentMathText(text: "Bad $\\frac{$ end", inline: { AttributedString($0) }, textStyle: .body)
        #expect(text.attributedText().string == "Bad $\\frac{$ end")
    }

    @Test func consecutiveProseBlocksAreOneText() {
        let blocks = M.parse("""
        # Title

        One
        two

        - a
        - [x] b

        ```
        code
        ```

        > quote

        Last
        """)
        let pieces = M.pieces(of: blocks)
        #expect(pieces == [
            .prose([.heading(1, "Title"), .paragraph("One\ntwo"), .item(marker: "\u{2022}", depth: 0, text: "a"), .task(checked: true, depth: 0, text: "b")]),
            .block(.code(language: "", code: "code")),
            .block(.quote("quote")),
            .prose([.paragraph("Last")]),
        ])
        #expect(M.pieces(of: []).isEmpty)
    }

    @Test func proseTextKeepsLineBreaksAndCopiesAsPlainText() throws {
        let blocks: [M.Block] = [
            .heading(2, "Plan"),
            .paragraph("Sum $x$ is **big**\nnext line"),
            .item(marker: "\u{2022}", depth: 0, text: "first"),
            .item(marker: "10.", depth: 1, text: "tenth"),
            .task(checked: true, depth: 0, text: "done"),
            .task(checked: false, depth: 0, text: "open"),
            .paragraph("End"),
        ]
        // Inline Markdown that keeps line breaks, as the page reader's parsing does.
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let content = AgentProseText.attributedText(blocks: blocks, inline: { (try? AttributedString(markdown: $0, options: options)) ?? AttributedString($0) }, textStyle: .body, isSecondary: false)
        let string = content.string as NSString
        // A line break inside a paragraph stays in its paragraph.
        #expect(string.contains("big\u{2028}next line"))

        let plain = AgentMathTextView.plainText(of: content, in: NSRange(location: 0, length: content.length))
        #expect(plain == "Plan\n\nSum $x$ is big\nnext line\n\n\u{2022} first\n  10. tenth\n[x] done\n[ ] open\n\nEnd")

        let view = AgentMathTextView.makeReadOnly()
        view.textStorage?.setAttributedString(content)
        view.setSelectedRange(string.range(of: "big\u{2028}next line\n\t\u{2022}\tfirst"))
        let board = NSPasteboard(name: NSPasteboard.Name("ArchProseTest-\(UUID().uuidString)"))
        #expect(view.writeSelection(to: board, types: [.string]))
        #expect(board.string(forType: .string) == "big\nnext line\n\n\u{2022} first")
        board.releaseGlobally()
    }

    /// HTML output runs its scripts and reports the height its page grows to.
    @Test func htmlOutputRunsItsScripts() async throws {
        final class Heights: NSObject, WKScriptMessageHandler {
            var values: [Double] = []
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                if let value = message.body as? NSNumber { values.append(value.doubleValue) }
            }
        }
        let heights = Heights()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: AgentHTMLWebView.heightScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        configuration.userContentController.add(heights, name: "height")
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 100), configuration: configuration)
        view.loadHTMLString(AgentHTMLWebView.document("<div id=\"box\" style=\"height: 10px\"></div><script>document.getElementById('box').style.height = '150px'</script>"), baseURL: nil)
        try await waitUntil { (heights.values.last ?? 0) >= 150 }
        #expect(AgentHTMLWebView.document("<html><body>x</body></html>") == "<html><body>x</body></html>")
    }

    /// A page as tall as its box, as a model often writes one, keeps its content's height once the box takes it, rather than outgrowing each new height, and so leaves nothing to scroll up and down.
    @Test func htmlOutputKeepsItsContentHeight() async throws {
        final class Heights: NSObject, WKScriptMessageHandler {
            var values: [Double] = []
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                if let value = message.body as? NSNumber { values.append(value.doubleValue) }
            }
        }
        let heights = Heights()
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addUserScript(WKUserScript(source: AgentHTMLWebView.baseStyleScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        configuration.userContentController.addUserScript(WKUserScript(source: AgentHTMLWebView.heightScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        configuration.userContentController.add(heights, name: "height")
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 300, height: 40), configuration: configuration)
        view.loadHTMLString("<!doctype html><html><head><style>html, body { height: 100% } body { margin: 8px; padding: 12px; min-height: 100vh }</style></head><body><div style=\"height: 60px\"></div></body></html>", baseURL: nil)
        try await waitUntil { !heights.values.isEmpty }
        // The box takes each reported height, as the panel does, until the page reports the height it already has.
        for _ in 0..<5 {
            let reported = heights.values.last ?? 0
            view.frame.size.height = reported
            try await Task.sleep(for: .milliseconds(200))
        }
        // The content: 60 points, the body's 12-point padding and 8-point margin at top and bottom.
        #expect(heights.values.last == 100)
        let overflow = try await view.evaluateJavaScript("document.scrollingElement.scrollHeight - document.scrollingElement.clientHeight") as? Double
        #expect(overflow == 0)
    }

    /// A table's columns follow their text: a narrow column keeps its width, wide ones share the rest in proportion, and extra width goes to every column in proportion.
    @Test func tableColumnsFollowTheirText() {
        // A step number, a short label, and two sentences, in 300 points: the number and the label keep their widths.
        #expect(AgentTableLayout.share(300, among: [40, 80, 400, 200]) == [40, 80, 120, 60])
        // Columns that fit share the extra width in proportion.
        #expect(AgentTableLayout.share(200, among: [20, 80]) == [40, 160])
        // Without an offered width, each column is as wide as its text.
        #expect(AgentTableLayout.share(nil, among: [20, 80]) == [20, 80])
        // When every column is wide, they share the width in proportion.
        #expect(AgentTableLayout.share(100, among: [300, 100]) == [75, 25])
    }

    /// The composer's suggestions: four at once, for the attached page or general ones, and the model's reply read as four tasks without list marks, or nothing when it gives fewer.
    @Test func suggestionsComeAtOnceAndFromTheModelsLines() {
        let tab = AgentTabInfo(id: UUID(), spaceID: nil, title: "Release notes", url: URL(string: "https://www.example.com/notes"), isLoading: false, engine: .webKit)
        #expect(AgentTaskSuggestions.immediate(for: tab).count == AgentTaskSuggestions.count)
        #expect(AgentTaskSuggestions.immediate(for: tab).last?.contains("example.com") == true)
        #expect(AgentTaskSuggestions.immediate(for: nil).count == AgentTaskSuggestions.count)
        #expect(AgentTaskSuggestions.parse("1. Summarize the notes\n- \"Compare with last release\"\n* List breaking changes\n4) Draft an upgrade plan\nExtra") ==
                ["Summarize the notes", "Compare with last release", "List breaking changes", "Draft an upgrade plan"])
        #expect(AgentTaskSuggestions.parse("Only one line") == nil)
    }

    /// A turn Arch starts, as when a watch fires, is headed by its notice, which stays in view when the turn's work folds; a turn the user starts keeps the user's message there.
    @Test func aTurnArchStartsIsHeadedByItsNotice() {
        let items = [AgentTranscriptItem(.user("Watch the build")), AgentTranscriptItem(.reply("Watching.")), AgentTranscriptItem(.turnFooter(model: nil, usage: nil)),
                     AgentTranscriptItem(.notice("Watch w1 fired on t1")), AgentTranscriptItem(.reply("The build passed.")), AgentTranscriptItem(.turnFooter(model: nil, usage: nil))]
        let turns = AgentTurn.turns(of: items)
        #expect(turns.count == 2)
        #expect(turns[0].user?.kind == .user("Watch the build"))
        #expect(turns[1].user?.kind == .notice("Watch w1 fired on t1") && turns[1].body.map(\.kind) == [.reply("The build passed.")])
    }

    /// A table whose columns would get too narrow to read scrolls: each column gets what its text needs, up to the widest a column gets, and the table is wider than the reply.
    @Test func aTableTooWideToReadScrolls() {
        // Sharing 300 points leaves the sentences 120 and 60 points: the second is too narrow, so the table scrolls at 40 + 80 + 320 + 200.
        #expect(AgentTableLayout.widths(300, among: [40, 80, 400, 200]) == [40, 80, 320, 200])
        // A table whose columns stay readable keeps sharing the reply's width.
        #expect(AgentTableLayout.widths(500, among: [40, 80, 400, 200]) == AgentTableLayout.share(500, among: [40, 80, 400, 200]))
        // A table that fits does not scroll.
        #expect(AgentTableLayout.widths(200, among: [20, 80]) == [40, 160])
        // Before the reply's width is known, the columns take what they need up to the widest.
        #expect(AgentTableLayout.widths(nil, among: [20, 500]) == [20, 320])
    }

    /// A reply with every kind of block, laid out in a window that is never shown: one selection reaches all of its blocks in reading order, a drag between two points selects what lies between them in either direction, and copying gives plain text.
    @Test func aSelectionCrossesEveryBlockOfAReply() async throws {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let reply = """
        ## Plan

        Read **this**

        > Quoted $x$

        ```swift
        let a = 1
        ```

        | Name | Size |
        |---|---:|
        | a | 1 |

        $$y^2$$

        ![Alt](https://example.invalid/a.png)

        ```html-preview
        <p>Hello</p>
        ```

        Note[^n]

        [^n]: the note
        """
        let host = NSHostingView(rootView: AgentMarkdownText(text: reply, inline: { (try? AttributedString(markdown: $0, options: options)) ?? AttributedString($0) }).font(.body).frame(width: 480))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 900), styleMask: .borderless, backing: .buffered, defer: true)
        window.contentView = host
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 900)
        host.layoutSubtreeIfNeeded()
        func descendants(of view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
        let selection = try #require(descendants(of: host).compactMap { $0 as? AgentReplySelectionHostView }.first?.selection)
        // Prose, quote, code, the table's four cells, formula, image, HTML output, prose, and footnotes, in reading order.
        #expect(selection.segments.map(\.selectionKey) == [[0], [1], [2], [3, 0, 0], [3, 0, 1], [3, 1, 0], [3, 1, 1], [4], [5], [6], [7], [8]])

        // The HTML output's text arrives once its page has loaded.
        var waited = 0
        selection.selectAll()
        while !selection.selectedText().contains("Hello"), waited < 600 {
            try await Task.sleep(for: .milliseconds(50))
            waited += 1
        }
        #expect(selection.selectedText() == "Plan\n\nRead this\n\nQuoted $x$\n\nlet a = 1\n\nName\tSize\na\t1\n\n$$y^2$$\n\nAlt\n\nHello\n\nNote\u{00B9}\n\n1. the note")
        let board = NSPasteboard(name: NSPasteboard.Name("ArchReplySelectionTest-\(UUID().uuidString)"))
        #expect(selection.writeSelection(to: board))
        #expect(board.string(forType: .string) == selection.selectedText())
        board.releaseGlobally()

        // From the quote's first character to the end of the table's header row, and back: the quote, the code, and the header cells.
        let segments = selection.segments
        let quote = try #require(segments.first { $0.selectionKey == [1] }).segmentView
        let size = try #require(segments.first { $0.selectionKey == [3, 0, 1] }).segmentView
        let quoteFrame = quote.convert(quote.bounds, to: nil), sizeFrame = size.convert(size.bounds, to: nil)
        let start = NSPoint(x: quoteFrame.minX + 1, y: quoteFrame.maxY - 1), end = NSPoint(x: sizeFrame.maxX - 1, y: sizeFrame.minY + 1)
        selection.select(from: start, to: end)
        #expect(selection.selectedText() == "Quoted $x$\n\nlet a = 1\n\nName\tSize")
        selection.select(from: end, to: start)
        #expect(selection.selectedText() == "Quoted $x$\n\nlet a = 1\n\nName\tSize")
        // A point between two blocks is the end of the block above it.
        let code = try #require(segments.first { $0.selectionKey == [2] }).segmentView
        let codeFrame = code.convert(code.bounds, to: nil)
        selection.select(from: start, to: NSPoint(x: codeFrame.minX, y: codeFrame.maxY + 2))
        #expect(selection.selectedText() == "Quoted $x$")
        // A click that clears the selection leaves nothing to copy.
        selection.clear()
        #expect(!selection.hasSelection && selection.selectedText() == "")
        window.contentView = nil
    }

    /// A code block's keywords take a color of their own, and the block copies as the code.
    @Test func codeIsHighlightedAndCopiesAsTheCode() throws {
        let content = AgentCodeBlock.highlighted("let a = \"b\"\n// note", language: "swift")
        let keyword = try #require(content.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        let plain = try #require(content.attribute(.foregroundColor, at: 4, effectiveRange: nil) as? NSColor)
        #expect(plain == ArchColor.nsLabel)
        #expect(keyword != plain)
        #expect(AgentMathTextView.plainText(of: content, in: NSRange(location: 0, length: content.length)) == "let a = \"b\"\n// note")
    }

    /// A table cell aligned to the trailing edge or centered needs only its text's width, and keeps its alignment for its column's width.
    @Test func anAlignedCellMeasuresItsOwnText() throws {
        let cell = AgentMathText(text: "12", inline: { AttributedString($0) }, textStyle: .body, emphasis: .strong, alignment: .right)
        let view = AgentMathTextView.makeReadOnly()
        view.textAlignment = .right
        view.textStorage?.setAttributedString(cell.attributedText())
        let own = try #require(view.fittingSize(for: .unspecified))
        #expect(own.width > 0 && own.width < 40)
        let style = try #require(view.textStorage?.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(style.alignment == .right)
    }

    /// A bare address ends before an unbalanced parenthesis, closing punctuation, and a Korean particle; a balanced pair and a non-ASCII path stay in it.
    @Test func bareAddressesEndWhereTheTextGoesOn() {
        func address(_ text: String) -> String? { AgentBareAddress.link(in: text)?.address }
        #expect(address("https://claude.ai/login/popup-google-auth)입니다.") == "https://claude.ai/login/popup-google-auth")
        #expect(address("https://a.com/b입니다") == "https://a.com/b")
        #expect(address("https://en.wikipedia.org/wiki/Foo_(bar).") == "https://en.wikipedia.org/wiki/Foo_(bar)")
        #expect(address("https://en.wikipedia.org/wiki/Foo_(bar))") == "https://en.wikipedia.org/wiki/Foo_(bar)")
        #expect(address("https://ko.wikipedia.org/wiki/서울") == "https://ko.wikipedia.org/wiki/서울")
        #expect(address("https://a.com/x?y=1,\"") == "https://a.com/x?y=1")
        #expect(address("www.example.com/path];") == "www.example.com/path")
        #expect(AgentBareAddress.link(in: "www.example.com/path")?.url.absoluteString == "http://www.example.com/path")
        #expect(AgentBareAddress.link(in: "https://)") == nil)
    }

    /// The detector's links in a reply's text end where the address does, so the parenthesis and particle after it stay plain text.
    @Test func detectedAddressesLeaveTheFollowingTextPlain() {
        let sentence = "페이지, https://claude.ai/login/popup-google-auth)입니다."
        var swiftUI = AttributedString(sentence)
        M.linkBareAddresses(in: &swiftUI)
        let linked = swiftUI.runs.compactMap { run in run.link.map { (String(swiftUI[run.range].characters), $0.absoluteString) } }
        #expect(linked.map(\.0) == ["https://claude.ai/login/popup-google-auth"])
        #expect(linked.map(\.1) == ["https://claude.ai/login/popup-google-auth"])
        let appKit = NSMutableAttributedString(string: sentence)
        AgentMathText.linkBareAddresses(in: appKit)
        var ranges: [String] = []
        appKit.enumerateAttribute(.link, in: NSRange(location: 0, length: appKit.length)) { value, range, _ in
            if value != nil { ranges.append(appKit.attributedSubstring(from: range).string) }
        }
        #expect(ranges == ["https://claude.ai/login/popup-google-auth"])
    }
}
