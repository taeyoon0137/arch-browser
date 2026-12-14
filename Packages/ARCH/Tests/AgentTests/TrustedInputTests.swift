// Trusted input in the action tools (docs/agents.md, Actions; Tests ▸ Trusted input), through the tool host on `Fixtures/input.html` in a WebKit web view in a window that is never ordered in, with the agents' target check and a `RecordingInput` over WebKit's input: actions go as trusted input when the call succeeds, at the element's box mapped to the view with the page's zoom, a wheel turn among them, and as DOM events after each `EngineInputError`, for select boxes and color and date inputs, for text with a line break or a control character, for a character key, for a frame's element, for a click on an element with another control at its center; shared user tabs also use trusted input once authorized; WebKit's Space types a space into a field and goes as DOM events elsewhere; the target check returns `stale` with nothing clicked or typed where the page moved another element under the point, put another control there inside the element or its label, or moved focus; a failure after typed text says so and counts the form as typed into; an action whose events reach no check returns `stale` and leaves the tab on DOM events, except a pointer move or a wheel turn, which goes again as DOM events; a trusted action waits for the one that still runs in its tab; and the check of a stale action stops cancelling once the user takes the tab. No window is key, so keys need the web view as its window's first responder, and pointer moves, which WebKit sends only in the key window, go as DOM events; pointer moves on screen are checked from the bundle (check 84).
import AgentControl
import AppKit
import ARCHEngine
import ARCHEngineWebKit
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct TrustedInputTests {
    private struct Logged: Decodable, Equatable {
        var type: String
        var trusted: Bool
        var target: String
    }

    /// The events the page logged, in order.
    private func log(_ fixture: PageFixture) async throws -> [Logged] {
        let json = try await fixture.page.evaluate("JSON.stringify(window.inputLog)") as? String
        return try JSONDecoder().decode([Logged].self, from: Data(try #require(json).utf8))
    }

    private func clearLog(_ fixture: PageFixture) async throws {
        _ = try await fixture.page.evaluate("window.inputLog.length = 0; 0")
    }

    private func value(of id: String, in fixture: PageFixture) async throws -> String? {
        try await fixture.page.evaluate("document.getElementById('\(id)').value") as? String
    }

    /// The center of an element of the page, in CSS pixels.
    private func center(of id: String, in fixture: PageFixture) async throws -> CGPoint {
        let json = try await fixture.page.evaluate("(() => { const box = document.getElementById('\(id)').getBoundingClientRect(); return JSON.stringify([box.x + box.width / 2, box.y + box.height / 2]); })()") as? String
        let values = try JSONDecoder().decode([Double].self, from: Data(try #require(json).utf8))
        return CGPoint(x: values[0], y: values[1])
    }

    /// The ref of the outline line that names `name` in quotes.
    private func ref(_ name: String, _ fixture: PageFixture, in lines: [String]) throws -> AgentJSON {
        .string(try #require(fixture.ref("\u{201C}\(name)\u{201D}", in: lines), "\(name)"))
    }

    /// Runs JavaScript in the page's own world without waiting, as a step of the page's own that comes between Arch's checks and the input.
    private func pageStep(_ script: String, in fixture: PageFixture) -> () -> Void {
        { [webView = fixture.page.contents.webView] in MainActor.assumeIsolated { webView.evaluateJavaScript(script, completionHandler: nil) } }
    }

    @Test func anElementsBoxMapsToAPointInTheViewWithZoomAndAScaledVisualViewport() {
        let viewport = AgentVisualViewport(left: 0, top: 0, scale: 1, w: 800, h: 600)
        #expect(AgentToolHost.viewPoint(AgentPoint(x: 70, y: 80), in: viewport, zoomFactor: 1) == CGPoint(x: 70, y: 80))
        #expect(AgentToolHost.viewPoint(AgentPoint(x: 70, y: 80), in: viewport, zoomFactor: 2) == CGPoint(x: 140, y: 160))
        // A pinch zoom scales the visual viewport, which its offset places within the layout viewport.
        let pinched = AgentVisualViewport(left: 100, top: 50, scale: 1.5, w: 400, h: 300)
        #expect(AgentToolHost.viewPoint(AgentPoint(x: 160, y: 90), in: pinched, zoomFactor: 1.25) == CGPoint(x: 112.5, y: 75))
    }

    /// A glide ends exactly at the target, moves between 8 and 40 times by distance, and takes 180 to 650 milliseconds; a tiny move is the end alone.
    @Test func aGlideEndsAtTheTargetInEasedSteps() {
        var generator = SystemRandomNumberGenerator()
        let short = AgentToolHost.glidePath(from: CGPoint(x: 10, y: 10), to: CGPoint(x: 40, y: 30), using: &generator)
        #expect(short.count == 8 && short.last?.point == CGPoint(x: 40, y: 30))
        let long = AgentToolHost.glidePath(from: .zero, to: CGPoint(x: 1_200, y: 900), using: &generator)
        #expect(long.count == 40 && long.last?.point == CGPoint(x: 1_200, y: 900))
        let total = long.reduce(Duration.zero) { $0 + $1.wait }
        #expect(total >= .milliseconds(600) && total <= .milliseconds(650))
        // Eased: the first and last steps are shorter than the middle ones.
        func length(_ index: Int) -> Double {
            let a = index == 0 ? CGPoint.zero : long[index - 1].point, b = long[index].point
            return ((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)).squareRoot()
        }
        #expect(length(0) < length(20) && length(39) < length(20))
        #expect(AgentToolHost.glidePath(from: CGPoint(x: 5, y: 5), to: CGPoint(x: 6, y: 5), using: &generator).map(\.point) == [CGPoint(x: 6, y: 5)])
    }

    /// click with x and y reaches the control at that point as the user's own click at the point mapped to the view, after the pointer's glide; a point outside the viewport or with a ref is refused.
    @Test func aClickAtAPointGoesAsTrustedInputThere() async throws {
        let fixture = try await PageFixture("input", trustedInput: true, zoomFactor: 2)
        let input = try #require(fixture.input)
        _ = await fixture.outline()
        let point = try await center(of: "go", in: fixture)
        let click = await fixture.call("click", ["tab": "t1", "x": .number(point.x.rounded(.down)), "y": .number(point.y.rounded(.down))])
        #expect(click.status == .ok && click.structured?["inputKind"] == "trusted", "\(click.text)")
        #expect(input.calls.last == .click(CGPoint(x: point.x.rounded(.down) * 2, y: point.y.rounded(.down) * 2), count: 1, modifiers: []))
        #expect(try await log(fixture).filter { $0.type == "click" } == [Logged(type: "click", trusted: true, target: "go")])
        let outside = await fixture.call("click", ["tab": "t1", "x": 100_000, "y": 5])
        #expect(outside.status == .error && outside.text.contains("outside"), "\(outside.text)")
        let both = await fixture.call("click", ["tab": "t1", "x": 5, "y": 5, "ref": "e1"])
        #expect(both.status == .error && both.code == "invalidArguments", "\(both.text)")
        let half = await fixture.call("hover", ["tab": "t1", "x": 5])
        #expect(half.status == .error, "\(half.text)")
    }

    @Test func keysModifiersAndTextMapToTheEnginesInput() {
        #expect(AgentToolHost.key("Enter")?.0 == .enter && AgentToolHost.key("Enter")?.1 == [])
        #expect(AgentToolHost.key("Space")?.0 == .space && AgentToolHost.key(" ")?.0 == .space)
        #expect(AgentToolHost.key("Meta+A")?.0 == .character("a") && AgentToolHost.key("Meta+A")?.1 == [.command])
        #expect(AgentToolHost.key("Shift+Alt+Tab")?.1 == [.shift, .option])
        for keys in ["F5", "Hyper+A", "é", "", "Control+"] { #expect(AgentToolHost.key(keys) == nil, "\(keys)") }
        // A character key without Command or Control would type its character past P2, P5, and P14, so it keeps DOM events, which type nothing; a shortcut goes.
        for keys in ["a", "Shift+2", "Alt+e", "/"] { #expect(AgentToolHost.inputCalls("press", ["keys": .string(keys)], facts: nil) == nil, "\(keys)") }
        #expect(AgentToolHost.inputCalls("press", ["keys": "Meta+A"], facts: nil) == [.key(.character("a"), [.command])])
        #expect(AgentToolHost.inputCalls("press", ["keys": "Shift+Enter"], facts: nil) == [.key(.enter, [.shift])])
        // Text with a line break goes line by line in a text area or an editable area, with Shift-Return between the lines; in a single-line field, or without the element's facts, it keeps DOM events, as do a control character and empty text.
        for text in ["a\nb", "a\r\nb", "a\u{7}b", ""] { #expect(AgentToolHost.inputCalls("type", ["text": .string(text)], facts: nil) == nil, "\(text)") }
        let area = AgentElementFacts(tag: "textarea", role: "textbox", name: "Notes", isEditable: true)
        #expect(AgentToolHost.inputCalls("type", ["text": "a\r\n\nb 👍"], facts: area) == [.text("a"), .key(.enter, [.shift]), .key(.enter, [.shift]), .text("b 👍")])
        #expect(AgentToolHost.inputCalls("type", ["text": "a\nb"], facts: AgentElementFacts(tag: "input", role: "textbox", name: "Name", isEditable: true)) == nil)
        #expect(AgentToolHost.inputCalls("type", ["text": "a\tb"], facts: area) == nil)
        // A click names its button; a drag is one press, after which its moves go unchecked.
        #expect(AgentToolHost.inputCalls("click", ["button": "right"], facts: nil) == [.click(count: 1, modifiers: [], button: .secondary)])
        #expect(AgentToolHost.inputCalls("click", ["button": "middle"], facts: nil) == [.click(count: 1, modifiers: [], button: .middle)])
        #expect(AgentToolHost.inputCalls("click", ["button": "fourth"], facts: nil) == nil)
        #expect(AgentToolHost.inputCalls("drag", [:], facts: nil) == [.drag])
        #expect(AgentToolHost.inputCalls("type", ["text": "Héllo 가", "submit": true], facts: nil) == [.text("Héllo 가"), .key(.enter, [])])
        // Select boxes and color, date, and time inputs keep DOM events for every action, as does a scroll to an element.
        for facts in [AgentElementFacts(tag: "select", role: "combobox", name: "Size", isSelect: true)]
            + ["color", "date", "datetime-local", "month", "time", "week"].map({ AgentElementFacts(tag: "input", role: "textbox", name: "Day", inputType: $0) }) {
            for tool in ["click", "press", "hover"] { #expect(AgentToolHost.inputCalls(tool, ["keys": "Enter"], facts: facts) == nil, "\(tool) \(facts.inputType ?? facts.tag)") }
        }
        // A file input's click goes as the user's own, so that the page opens its chooser.
        #expect(AgentToolHost.inputCalls("click", [:], facts: AgentElementFacts(tag: "input", role: "button", name: "Receipt", inputType: "file", isFileInput: true)) == [.click(count: 1, modifiers: [])])
        #expect(AgentToolHost.inputCalls("scroll", ["ref": "e1"], facts: nil) == nil)
        #expect(AgentToolHost.inputCalls("select_option", ["values": ["s"]], facts: nil) == nil)
        #expect(AgentToolHost.inputCalls("click", ["count": 2, "modifiers": ["Shift", "Meta"]], facts: nil) == [.click(count: 2, modifiers: [.shift, .command])])
    }

    @Test func actionsGoAsTrustedInputWhenTheCallSucceeds() async throws {
        let fixture = try await PageFixture("input", trustedInput: true, zoomFactor: 2)
        let input = try #require(fixture.input)
        let lines = await fixture.outline()
        // A click lands at the button's center in the view, at twice its place in the page at twice the page's size, and the page sees it as trusted.
        let click = await fixture.call("click", ["tab": "t1", "ref": try ref("Go", fixture, in: lines)])
        #expect(click.status == .ok && click.structured?["inputKind"] == "trusted", "\(click.text)")
        #expect(click.text.hasSuffix("Arch sent it as the user's own input (inputKind trusted)."))
        let point = try await center(of: "go", in: fixture)
        #expect(input.calls == [.click(CGPoint(x: point.x * 2, y: point.y * 2), count: 1, modifiers: [])])
        #expect(try await log(fixture).filter { $0.type == "click" } == [Logged(type: "click", trusted: true, target: "go")])
        // Typing focuses the field and places the selection: after the text, or over it with replace.
        let name = try ref("Name", fixture, in: lines)
        try await clearLog(fixture)
        let typed = await fixture.call("type", ["tab": "t1", "ref": name, "text": "Robin"])
        #expect(typed.status == .ok && typed.structured?["inputKind"] == "trusted", "\(typed.text)")
        #expect(input.calls.last == .text("Robin"))
        #expect(try await value(of: "name", in: fixture) == "Robin")
        #expect(try await log(fixture).filter { $0.type == "beforeinput" } == [Logged(type: "beforeinput", trusted: true, target: "name")])
        #expect(await fixture.call("type", ["tab": "t1", "ref": name, "text": "Sam", "replace": true]).structured?["inputKind"] == "trusted")
        #expect(await fixture.call("type", ["tab": "t1", "ref": name, "text": " Lee"]).structured?["inputKind"] == "trusted")
        #expect(try await value(of: "name", in: fixture) == "Sam Lee")
        // Enter in the field submits its form; with no window key, WebKit takes keys while the web view is its window's first responder.
        _ = fixture.page.window?.makeFirstResponder(fixture.page.contents.webView)
        try await clearLog(fixture)
        let enter = await fixture.call("press", ["tab": "t1", "ref": name, "keys": "Enter"])
        #expect(enter.status == .ok && enter.structured?["inputKind"] == "trusted", "\(enter.text)")
        #expect(input.calls.last == .press(.enter, []))
        #expect(try await fixture.page.evaluate("document.body.dataset.saved") as? String == "Sam Lee")
        #expect(try await log(fixture).filter { $0.type == "keydown" || $0.type == "submit" } == [Logged(type: "keydown", trusted: true, target: "name"), Logged(type: "submit", trusted: true, target: "form")])
        // WebKit presses no Space: in the focused field a space is typed instead, and on a button the press goes as DOM events.
        let space = await fixture.call("press", ["tab": "t1", "keys": "Space"])
        #expect(space.status == .ok && space.structured?["inputKind"] == "trusted", "\(space.text)")
        #expect(Array(input.calls.suffix(2)) == [.press(.space, []), .text(" ")])
        #expect(try await value(of: "name", in: fixture) == "Sam Lee ")
        // type with submit presses Enter after its text; once the web view is not its window's first responder, WebKit refuses the key, and Enter goes as DOM events.
        let submitted = await fixture.call("type", ["tab": "t1", "ref": name, "text": "!", "submit": true])
        #expect(submitted.status == .ok && submitted.structured?["inputKind"] == "trusted", "\(submitted.text)")
        #expect(Array(input.calls.suffix(2)) == [.text("!"), .press(.enter, [])])
        #expect(try await fixture.page.evaluate("document.body.dataset.saved") as? String == "Sam Lee !")
        // A key goes to the web view itself, also once it is not its window's first responder.
        _ = fixture.page.window?.makeFirstResponder(nil)
        let unfocused = await fixture.call("type", ["tab": "t1", "ref": name, "text": "?", "submit": true])
        #expect(unfocused.status == .ok && unfocused.structured?["inputKind"] == "trusted", "\(unfocused.text)")
        #expect(try await fixture.page.evaluate("document.body.dataset.saved") as? String == "Sam Lee !?")
        let spaceOnButton = await fixture.call("press", ["tab": "t1", "ref": try ref("Go", fixture, in: lines), "keys": "Space"])
        #expect(spaceOnButton.status == .ok && spaceOnButton.structured?["inputKind"] == "dom", "\(spaceOnButton.text)")
        // A character key goes as DOM events, which type nothing into the field.
        let calls = input.calls.count
        let letter = await fixture.call("press", ["tab": "t1", "ref": name, "keys": "a"])
        #expect(letter.status == .ok && letter.structured?["inputKind"] == "dom" && input.calls.count == calls, "\(letter.text)")
        #expect(try await value(of: "name", in: fixture) == "Sam Lee !?")
        // A scroll in a direction turns the wheel at the viewport's center by the amount in the view's points, and the page sees a trusted wheel event.
        try await clearLog(fixture)
        let scrolled = await fixture.call("scroll", ["tab": "t1", "direction": "down", "amount": 100])
        #expect(scrolled.status == .ok && scrolled.structured?["inputKind"] == "trusted", "\(scrolled.text)")
        guard case .scroll(let at, let deltaX, let deltaY)? = input.calls.last else { Issue.record("No wheel turn: \(input.calls)"); return }
        #expect(deltaX == 0 && deltaY == 200 && at.x > 0 && at.y > 0)
        #expect(try await log(fixture).filter { $0.type == "wheel" } == [Logged(type: "wheel", trusted: true, target: "body")])
        #expect(try await fixture.page.evaluate("scrollY") as? Double == 100 && scrolled.text.hasPrefix("Scrolled t1 to 0, 100."), "\(scrolled.text)")
        // WebKit moves the pointer only in the key window, so a hover goes as DOM events.
        let hover = await fixture.call("hover", ["tab": "t1", "ref": try ref("Go", fixture, in: lines)])
        #expect(hover.status == .ok && hover.structured?["inputKind"] == "dom", "\(hover.text)")
        guard case .move? = input.calls.last else { Issue.record("No pointer move: \(input.calls)"); return }
    }

    @Test func eachEngineInputErrorLeavesTheActionToDOMEvents() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let input = try #require(fixture.input)
        let go = try ref("Go", fixture, in: await fixture.outline())
        for error in [EngineInputError.notInWindow, .outsideView, .noPage, .notFocused, .unsupported] {
            input.failure = error
            try await clearLog(fixture)
            let click = await fixture.call("click", ["tab": "t1", "ref": go])
            #expect(click.status == .ok && click.structured?["inputKind"] == "dom", "\(error): \(click.text)")
            #expect(try await log(fixture).filter { $0.type == "click" } == [Logged(type: "click", trusted: false, target: "go")], "\(error)")
        }
        #expect(input.calls.count == 5)
        // The next call that succeeds goes as trusted input again.
        input.failure = nil
        #expect(await fixture.call("click", ["tab": "t1", "ref": go]).structured?["inputKind"] == "trusted")
    }

    @Test func nativeControlsTextWithALineBreakFramesAndSharedTabsKeepDOMEvents() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let input = try #require(fixture.input)
        let lines = await fixture.outline()
        for name in ["Size", "Color", "Day"] {
            let click = await fixture.call("click", ["tab": "t1", "ref": try ref(name, fixture, in: lines)])
            #expect(click.status == .ok && click.structured?["inputKind"] == "dom", "\(name): \(click.text)")
        }
        let select = await fixture.call("select_option", ["tab": "t1", "ref": try ref("Size", fixture, in: lines), "values": ["Large"]])
        #expect(select.status == .ok && select.structured?["inputKind"] == "dom")
        #expect(try await value(of: "size", in: fixture) == "l")
        // Lines go as text with Shift-Return between them in a text area, and emoji as typed; a single-line field takes no line break, and a control character keeps DOM events.
        let lineBreak = await fixture.call("type", ["tab": "t1", "ref": try ref("Notes", fixture, in: lines), "text": "one 👍\ntwo"])
        #expect(lineBreak.status == .ok && lineBreak.structured?["inputKind"] == "trusted", "\(lineBreak.text)")
        #expect(input.calls == [.text("one 👍"), .press(.enter, [.shift]), .text("two")], "\(input.calls)")
        #expect(try await value(of: "notes", in: fixture) == "one 👍\ntwo")
        let calls = input.calls.count
        let singleLine = await fixture.call("type", ["tab": "t1", "ref": try ref("Name", fixture, in: lines), "text": "a\nb"])
        #expect(singleLine.status == .ok && singleLine.structured?["inputKind"] == "dom")
        let control = await fixture.call("type", ["tab": "t1", "ref": try ref("Name", fixture, in: lines), "text": "a\u{7}b"])
        #expect(control.status == .ok && control.structured?["inputKind"] == "dom")
        #expect(input.calls.count == calls, "\(input.calls)")
        // A file input's click goes as the user's own, so that the page opens its chooser for Arch (P7).
        let receipt = await fixture.call("click", ["tab": "t1", "ref": try ref("Receipt", fixture, in: lines)])
        #expect(receipt.status == .ok && receipt.structured?["inputKind"] == "trusted", "\(receipt.text)")
        // A field in a same-origin frame gets trusted input at the main view's point, in the frame's own document's check.
        let framed = try await PageFixture("form", trustedInput: true)
        _ = await framed.outline()
        let coupon = await framed.call("type", ["tab": "t1", "ref": "f1e1", "text": "X", "replace": true])
        #expect(coupon.status == .ok && coupon.structured?["inputKind"] == "trusted" && framed.input?.calls == [.text("X")], "\(coupon.text)")
        #expect(try await framed.page.evaluate("document.querySelector('iframe').contentDocument.querySelector('[name=coupon]').value") as? String == "X")
        // A shared user tab uses the same target check and trusted input once the mode allows the step.
        let shared = try await PageFixture("input", level: .askBeforeActing, shared: true, trustedInput: true)
        shared.toolHost.approvals.authenticator = FakeAuthenticator()
        let sharedLines = await shared.outline()
        let sharedGo = try ref("Go", shared, in: sharedLines)
        async let click = shared.call("click", ["tab": "t1", "ref": sharedGo])
        _ = try await shared.answerNextCard(.allowOnce)
        let sharedClick = await click
        #expect(sharedClick.status == .ok && sharedClick.structured?["inputKind"] == "trusted" && shared.input?.calls.isEmpty == false, "\(sharedClick.text)")
    }

    /// The target check cancels the input's events whose target the page changed after Arch's checks: a button the page moves under the point on mouseover, which the press sends first, or by its own step before the press, as a timer would, for a click and a double click, and focus that the page moves to another field before the text. No click reaches "Order" and no text the other field. Focus that the page moves after the policy read the focused element makes `press` stale before any key goes. WebKit fires no `focus` event in a page whose window is not key, so the coupon field's focus handler is checked from the bundle (check 84).
    @Test func theTargetCheckCancelsInputThatThePageMovedElsewhere() async throws {
        for (decoy, count, moves) in [("Continue (over)", 1, false), ("Continue (over)", 2, false), ("Continue (timer)", 1, true), ("Continue (timer)", 2, true)] {
            let fixture = try await PageFixture("input", trustedInput: true)
            let lines = await fixture.outline()
            if moves { fixture.input?.before = pageStep("moveOrderOver(document.getElementById('timer'))", in: fixture) }
            let result = await fixture.call("click", ["tab": "t1", "ref": try ref(decoy, fixture, in: lines), "count": .number(Double(count))])
            #expect(result.status == .stale && result.text.contains("put another element under the input"), "\(decoy) \(count): \(result.text)")
            #expect(try await log(fixture).filter { $0.target == "order" && ["mousedown", "mouseup", "click", "dblclick"].contains($0.type) }.isEmpty, "\(decoy) \(count)")
            #expect(try await fixture.page.evaluate("document.body.dataset.ordered ?? ''") as? String == "", "\(decoy) \(count)")
        }
        // A press sends no pointer move, so a page that moves "Order" on mousemove gets the click on the button the agent named.
        let moving = try await PageFixture("input", trustedInput: true)
        let moved = await moving.call("click", ["tab": "t1", "ref": try ref("Continue (move)", moving, in: await moving.outline())])
        #expect(moved.status == .ok && moved.structured?["inputKind"] == "trusted", "\(moved.text)")
        #expect(try await moving.page.evaluate("document.body.dataset.ordered ?? ''") as? String == "")
        #expect(try await log(moving).filter { $0.type == "click" } == [Logged(type: "click", trusted: true, target: "move")])
        // Focus that the page moves after the checks gets no text.
        let focusing = try await PageFixture("input", trustedInput: true)
        let focusLines = await focusing.outline()
        focusing.input?.before = pageStep("document.getElementById('gift').focus()", in: focusing)
        let name = await focusing.call("type", ["tab": "t1", "ref": try ref("Name", focusing, in: focusLines), "text": "Robin"])
        #expect(name.status == .stale && name.text.contains("put another element under the input"), "\(name.text)")
        for id in ["gift", "name"] { #expect(try await value(of: id, in: focusing) == "", "\(id)") }
        // A press goes to the focused element that the policy read: focus the page moves meanwhile makes it stale before any key goes.
        _ = try await focusing.page.evaluate("document.getElementById('name').focus(); 0")
        focusing.input?.before = nil
        var scripts = 0
        let moveFocus = pageStep("document.getElementById('gift').focus()", in: focusing)
        focusing.host.onPageScript = {
            scripts += 1
            if scripts == 2 { moveFocus() }
        }
        let calls = focusing.input?.calls.count
        let press = await focusing.call("press", ["tab": "t1", "keys": "Escape"])
        #expect(press.status == .stale && focusing.input?.calls.count == calls, "\(press.text)")
    }

    @Test func inputThatReachesNoCheckIsStaleAndTheNextActionTriesTrustedInputAgain() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let input = try #require(fixture.input)
        let go = try ref("Go", fixture, in: await fixture.outline())
        input.sendsNothing = true
        let unseen = await fixture.call("click", ["tab": "t1", "ref": go])
        #expect(unseen.status == .stale && unseen.text.contains("tries the user's input again"), "\(unseen.text)")
        #expect(input.calls.count == 1)
        input.sendsNothing = false
        let next = await fixture.call("click", ["tab": "t1", "ref": go])
        #expect(next.status == .ok && next.structured?["inputKind"] == "trusted" && input.calls.count == 2, "\(next.text)")
    }

    /// A right click fires the page's own trusted `contextmenu`, whose default the target check prevents, so no menu of WebKit's opens and tracks; Control-click does the same, and a middle click fires `auxclick`.
    @Test func otherButtonsFireThePagesEventsWithoutAnEngineMenu() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let input = try #require(fixture.input)
        let go = try ref("Go", fixture, in: await fixture.outline())
        try await clearLog(fixture)
        let right = await fixture.call("click", ["tab": "t1", "ref": go, "button": "right"])
        #expect(right.status == .ok && right.structured?["inputKind"] == "trusted", "\(right.text)")
        #expect(try await log(fixture).contains(Logged(type: "contextmenu", trusted: true, target: "go")))
        #expect(input.calls.contains { if case .buttonClick(_, .secondary) = $0 { true } else { false } })
        let control = await fixture.call("click", ["tab": "t1", "ref": go, "modifiers": ["Control"]])
        #expect(control.status == .ok && control.structured?["inputKind"] == "trusted", "\(control.text)")
        let middle = await fixture.call("click", ["tab": "t1", "ref": go, "button": "middle"])
        #expect(middle.status == .ok && middle.structured?["inputKind"] == "trusted", "\(middle.text)")
        #expect(try await log(fixture).filter { $0.type == "auxclick" }.count >= 2)
        // Through DOM events, a right click sends the button's events and no click.
        input.failure = .unsupported
        try await clearLog(fixture)
        let dom = await fixture.call("click", ["tab": "t1", "ref": go, "button": "right"])
        #expect(dom.status == .ok && dom.structured?["inputKind"] == "dom", "\(dom.text)")
        let events = try await log(fixture)
        #expect(events.contains(Logged(type: "contextmenu", trusted: false, target: "go")) && !events.contains { $0.type == "click" })
    }

    /// WebKit refuses a drag, so `drag` goes as DOM events: the page's drag and drop with one DataTransfer from dragstart to drop, and a press moved with the button held, which the knob follows.
    @Test func aDragGoesAsTheEnginesInputOrAsDOMEvents() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        _ = try await fixture.page.evaluate("document.getElementById('card').scrollIntoView({block: 'center'}); 0")
        let card = try await center(of: "card", in: fixture), bin = try await center(of: "bin", in: fixture)
        let dropped = await fixture.call("drag", ["tab": "t1", "x": .number(card.x.rounded()), "y": .number(card.y.rounded()), "to_x": .number(bin.x.rounded()), "to_y": .number(bin.y.rounded())])
        #expect(dropped.status == .ok && dropped.structured?["inputKind"] == "dom" && dropped.structured?["dropped"] == true, "\(dropped.text)")
        #expect(try await fixture.page.evaluate("document.body.dataset.dropped") as? String == "card")
        let knob = try await center(of: "knob", in: fixture)
        let moved = await fixture.call("drag", ["tab": "t1", "ref": try ref("Volume", fixture, in: await fixture.outline()), "to_x": .number((knob.x + 100).rounded()), "to_y": .number(knob.y.rounded())])
        #expect(moved.status == .ok && moved.structured?["inputKind"] == "dom", "\(moved.text)")
        #expect((try await fixture.page.evaluate("Number(document.getElementById('knob').getAttribute('aria-valuenow'))") as? Double ?? 0) > 80)
    }

    /// A field and a button in a frame of another origin, which the main frame's script cannot read, take refs from the frame's own script and trusted input at the main view's point: `type` clicks the field first, since no script may move focus into such a frame, and a click at a point inside the frame reaches its button.
    @Test func aFrameOfAnotherSiteTakesRefsAndTrustedInput() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let input = try #require(fixture.input)
        let lines = await fixture.outline()
        #expect(lines.contains { $0.contains("frame \u{201C}Pay\u{201D} (another site)") }, "\(lines)")
        let field = try ref("Card number", fixture, in: lines)
        #expect(field.stringValue?.hasPrefix("f") == true)
        let typed = await fixture.call("type", ["tab": "t1", "ref": field, "text": "4242"])
        #expect(typed.status == .ok && typed.structured?["inputKind"] == "trusted", "\(typed.text)")
        #expect(input.calls.suffix(2).first.map { if case .click = $0 { true } else { false } } == true && input.calls.last == .text("4242"))
        let frames = await withCheckedContinuation { continuation in fixture.page.contents.subframes { continuation.resume(returning: $0) } }
        var value: String?
        for frame in frames {
            let read: String? = try? await withCheckedThrowingContinuation { continuation in
                fixture.page.contents.executeJavaScript("() => { const f = document.getElementById('cardno'); return f ? f.value : null }", inWorld: "arch.test", inFrame: frame.id, withUserGesture: false) { continuation.resume(with: $0) }
            }
            if let read { value = read }
        }
        #expect(value == "4242")
        // A point inside the frame: the frame's own script reads what lies there.
        let box = try #require(try await fixture.page.evaluate("(() => { const b = document.querySelector('iframe[title=Pay]').getBoundingClientRect(); return b.left + ' ' + b.top })()") as? String)
        let corner = box.split(separator: " ").compactMap { Double($0) }
        let origin = CGPoint(x: corner[0], y: corner[1])
        let payButton: String? = try? await withCheckedThrowingContinuation { continuation in
            fixture.page.contents.executeJavaScript("() => { const b = document.getElementById('payGo').getBoundingClientRect(); return (b.left + b.width / 2) + ' ' + (b.top + b.height / 2) }", inWorld: "arch.test",
                                                    inFrame: frames.first { _ in true }?.id ?? "", withUserGesture: false) { continuation.resume(with: $0) }
        }
        let parts = (payButton ?? "").split(separator: " ").compactMap { Double($0) }
        try #require(parts.count == 2)
        let clicked = await fixture.call("click", ["tab": "t1", "x": .number((origin.x + parts[0]).rounded()), "y": .number((origin.y + parts[1]).rounded())])
        #expect(clicked.status == .ok && clicked.structured?["inputKind"] == "trusted" && clicked.text.contains("Pay"), "\(clicked.text)")
    }

    /// Command-A goes as the user's key on WebKit, and its editing command selects the field's text once the page leaves the key unhandled.
    @Test func aKeyWithCommandGoesAsTrustedInput() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in WebKitEngine.endTrustedInputKey(event) ? nil : event }
        defer { monitor.map(NSEvent.removeMonitor) }
        let name = try ref("Name", fixture, in: await fixture.outline())
        _ = await fixture.call("type", ["tab": "t1", "ref": name, "text": "Sam"])
        let selectAll = await fixture.call("press", ["tab": "t1", "ref": name, "keys": "Meta+A"])
        #expect(selectAll.status == .ok && selectAll.structured?["inputKind"] == "trusted", "\(selectAll.text)")
        #expect(try await fixture.page.evaluate("(() => { const f = document.getElementById('name'); return f.selectionStart === 0 && f.selectionEnd === 3 })()") as? Bool == true)
    }

    /// A click or a key reaches the element and no other control inside it or its label (docs/agents.md, Actions): a click on a grid cell whose center holds a Delete button goes as DOM events to the cell; Enter on the cell while its button has focus goes to the cell, which takes focus itself; and a button that the page puts under the point inside a cell, or inside the label of a checkbox, gets no click, and the action is stale.
    @Test func noOtherControlInsideTheElementOrItsLabelGetsTheInput() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let input = try #require(fixture.input)
        var lines = await fixture.outline()
        let cell = await fixture.call("click", ["tab": "t1", "ref": try ref("Row 1", fixture, in: lines)])
        #expect(cell.status == .ok && cell.structured?["inputKind"] == "dom" && input.calls.isEmpty, "\(cell.text)")
        #expect(try await log(fixture).filter { $0.type == "click" } == [Logged(type: "click", trusted: false, target: "cell")])
        _ = try await fixture.page.evaluate("document.getElementById('trash').focus(); 0")
        _ = fixture.page.window?.makeFirstResponder(fixture.page.contents.webView)
        try await clearLog(fixture)
        let enter = await fixture.call("press", ["tab": "t1", "ref": try ref("Row 1", fixture, in: lines), "keys": "Enter"])
        #expect(enter.status == .ok && enter.structured?["inputKind"] == "trusted", "\(enter.text)")
        #expect(try await log(fixture).filter { $0.type == "keydown" } == [Logged(type: "keydown", trusted: true, target: "cell")])
        for (name, step, id) in [("Remember me Why?", "moveOver(document.getElementById('why'), document.getElementById('remember'))", "why"),
                                 ("Row 2", "revealButton(document.getElementById('cell2'))", "inside")] {
            lines = await fixture.outline()
            input.before = pageStep(step, in: fixture)
            try await clearLog(fixture)
            let result = await fixture.call("click", ["tab": "t1", "ref": try ref(name, fixture, in: lines)])
            input.before = nil
            #expect(result.status == .stale && result.text.contains("put another element under the input"), "\(name): \(result.text)")
            #expect(try await log(fixture).filter { $0.target == id && ["mousedown", "mouseup", "click"].contains($0.type) }.isEmpty, "\(name)")
        }
        #expect(try await fixture.page.evaluate("(document.body.dataset.deleted ?? '') + (document.body.dataset.why ?? '')") as? String == "")
    }

    /// Once `type`'s text went, a later failure says so and the form counts as typed into for P5: the page puts a suggestion before the field on input, so the Enter after the text finds its ref stale.
    @Test func aFailureAfterTypedTextSaysSoAndCountsTheFormAsTypedInto() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let search = try ref("Search", fixture, in: await fixture.outline())
        let result = await fixture.call("type", ["tab": "t1", "ref": search, "text": "lamp", "submit": true])
        #expect(result.status == .stale && result.text.contains("Arch had typed the text, or some of it, before that"), "\(result.text)")
        #expect(try await value(of: "search", in: fixture) == "lamp")
        #expect(fixture.state.typedForms[fixture.tabID]?.keys.isEmpty == false)
    }

    /// A pointer move or a wheel turn that reaches no check goes as DOM events and leaves the tab on trusted input, and a trusted action waits for the one that still runs in the tab.
    @Test func aMoveOrAWheelTurnThatReachesNoCheckGoesAsDOMEventsAndActionsWaitTheirTurn() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let input = try #require(fixture.input)
        let go = try ref("Go", fixture, in: await fixture.outline())
        input.sendsNothing = true
        let hover = await fixture.call("hover", ["tab": "t1", "ref": go])
        #expect(hover.status == .ok && hover.structured?["inputKind"] == "dom", "\(hover.text)")
        let scrolled = await fixture.call("scroll", ["tab": "t1", "direction": "down", "amount": 100])
        #expect(scrolled.status == .ok && scrolled.structured?["inputKind"] == "dom", "\(scrolled.text)")
        #expect(try await fixture.page.evaluate("scrollY") as? Double == 100)
        #expect(input.calls.count == 2)
        input.sendsNothing = false
        fixture.state.inputTabs.insert(fixture.tabID)
        async let waiting = fixture.call("click", ["tab": "t1", "ref": go])
        // Checks that no input goes during this period while the tab's other input still runs.
        try await Task.sleep(for: .milliseconds(300))
        #expect(input.calls.count == 2)
        fixture.state.inputTabs.remove(fixture.tabID)
        let click = await waiting
        #expect(click.status == .ok && click.structured?["inputKind"] == "trusted" && input.calls.count == 3, "\(click.text)")
    }

    /// The check of an action that reached no check cancels the input still to come, which the user's own click looks like to it, until the user takes the tab.
    @Test func theCheckOfAStaleActionCancelsNoneOfTheUsersInputOnceTheUserTakesTheTab() async throws {
        let fixture = try await PageFixture("input", trustedInput: true)
        let input = try #require(fixture.input)
        let go = try ref("Go", fixture, in: await fixture.outline())
        input.sendsNothing = true
        #expect(await fixture.call("click", ["tab": "t1", "ref": go]).status == .stale)
        input.sendsNothing = false
        let point = try await center(of: "go", in: fixture)
        try await clearLog(fixture)
        try input.click(at: point, count: 1, modifiers: [])
        // Checks that no click reaches the page during this period.
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await log(fixture).filter { $0.type == "click" }.isEmpty)
        fixture.toolHost.tab(fixture.tabID, of: fixture.grant.id, didReport: .takenOver, state: fixture.state)
        try input.click(at: point, count: 1, modifiers: [])
        var clicks: [Logged] = []
        for _ in 0..<600 where clicks.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            clicks = try await log(fixture).filter { $0.type == "click" }
        }
        #expect(clicks == [Logged(type: "click", trusted: true, target: "go")])
    }
}
