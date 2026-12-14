// Trusted input on WebKit: a page in a window receives the input's clicks of each button, keys, also with Command or Control and while another view is the window's first responder, and text with `isTrusted` true, as the user's own, and text also reaches a page that no window shows; a key down that the page leaves unhandled comes back through the application as the same event, which the adapter knows as the input's and whose editing command, such as Select All or Bold, then runs, and one that comes back to the web view goes neither to the page again nor up the responder chain; a script runs in a frame of another origin; input that could pass through the user's input source, a drag, which WebKit reads from the hardware's buttons, and input that needs the key window or a window at all, are refused; and a wheel delta is clamped or, when it is not finite, refused. The windows are never ordered in, so none is key and none is on screen; wheel turns and pointer moves, which WebKit delivers only to a window on screen or the key window, are checked from the bundle (`docs/agents.md`, check 84). Every wait ends with a failure after a few seconds. The tests use a private profile and load no page from the network.
import AppKit
import ARCHEngine
@testable import ARCHEngineWebKit
import Foundation
import Testing

// Each test starts a real renderer. Limit concurrent cold starts so input and chooser deadlines measure their own page.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct WebKitInputTests {
    private let browser: any EngineBrowser
    /// Keeps the tests' windows, which nothing else holds while they are not ordered in.
    private let windows = Windows()

    init() throws {
        let folder = FileManager.default.temporaryDirectory
        let application = try #require(WebKitEngine().makeApplication(configuration: EngineApplicationConfiguration(userDataDirectory: folder, cacheDirectory: folder)) as? WebKitApplication)
        browser = application.createBrowser(context: application.makeBrowserContext(storageIdentifier: nil, dataStore: .nonPersistent()))
    }

    /// Records every event of these types that reaches the document, with whether it is trusted.
    private static let page = """
        <!doctype html><title>Input</title>
        <style>
          body { margin: 0; }
          #field { position: absolute; left: 10px; top: 10px; width: 200px; height: 30px; }
          #button { position: absolute; left: 10px; top: 60px; width: 120px; height: 40px; }
        </style>
        <input id="field"><button id="button">Go</button>
        <div id="editor" contenteditable style="position: absolute; left: 10px; top: 120px; width: 200px; height: 40px;">plain</div>
        <iframe id="frame" sandbox="allow-scripts" style="position: absolute; left: 240px; top: 10px; width: 140px; height: 100px; border: 0;"
          srcdoc="<body style='margin:0'><input id='inner' style='width:100px'></body>"></iframe>
        <script>
          window.events = [];
          for (const type of ["mouseover", "mousemove", "mousedown", "mouseup", "click", "dblclick", "auxclick", "contextmenu", "keydown", "keyup", "beforeinput", "input"]) {
            document.addEventListener(type, (event) => events.push({ type, trusted: event.isTrusted, target: event.target.id, key: event.key ?? null,
              button: event.button ?? null, buttons: event.buttons ?? null }), true);
          }
          // The engine's context menu would track modally; the agents' target check prevents it the same way.
          document.addEventListener("contextmenu", (event) => event.preventDefault());
        </script>
        """

    @Test func aClickReachesThePageAsTrustedInput() async throws {
        let (tab, _) = try await loadedTab()
        try #require(tab.input).click(at: CGPoint(x: 70, y: 80), count: 2, modifiers: [])
        let events = try await events(in: tab, until: "dblclick")
        // No pointer move goes first; the press makes the button the hovered element.
        #expect(events.map(\.type) == ["mouseover", "mousedown", "mouseup", "click", "mousedown", "mouseup", "click", "dblclick"])
        #expect(events.allSatisfy { $0.trusted && $0.target == "button" })
    }

    /// At twice the page's size, a CSS pixel takes two points, so the button's center lies at twice its place in the page.
    @Test func aClickFollowsThePagesZoom() async throws {
        let (tab, _) = try await loadedTab()
        tab.zoomFactor = 2
        let center = try await evaluate("(() => { const box = document.getElementById('button').getBoundingClientRect(); return JSON.stringify([box.x + box.width / 2, box.y + box.height / 2]) })()", in: tab) as? String
        let point = try JSONDecoder().decode([Double].self, from: Data(try #require(center).utf8))
        #expect(point == [70, 80])
        try #require(tab.input).click(at: CGPoint(x: point[0] * tab.zoomFactor, y: point[1] * tab.zoomFactor), count: 1, modifiers: [])
        let clicks = try await events(in: tab, until: "click").filter { $0.type == "click" }
        #expect(clicks.count == 1 && clicks.allSatisfy { $0.trusted && $0.target == "button" })
    }

    @Test func typedTextReachesTheFieldAsTrustedInput() async throws {
        let (tab, _) = try await loadedTab()
        let input = try #require(tab.input)
        try input.click(at: CGPoint(x: 110, y: 25), count: 1, modifiers: [])
        _ = try await events(in: tab, until: "click")
        try input.insertText("Héllo 가")
        let typing = try await events(in: tab, until: "input").filter { $0.type == "beforeinput" || $0.type == "input" }
        #expect(typing.map(\.type) == ["beforeinput", "input"])
        #expect(typing.allSatisfy { $0.trusted && $0.target == "field" })
        #expect(try await evaluate("document.getElementById('field').value", in: tab) as? String == "Héllo 가")
    }

    @Test func textReachesAFocusedFieldThatNoWindowShows() async throws {
        let (tab, _) = try await loadedTab()
        let input = try #require(tab.input)
        try input.click(at: CGPoint(x: 110, y: 25), count: 1, modifiers: [])
        _ = try await events(in: tab, until: "click")
        tab.view.removeFromSuperview()
        try input.insertText("text")
        let typing = try await events(in: tab, until: "input").filter { $0.type == "input" }
        #expect(typing.count == 1 && typing.allSatisfy { $0.trusted && $0.target == "field" })
    }

    /// No window is key, so a key goes to the web view while it is its window's first responder.
    @Test func aKeyReachesTheFocusedPageAsTrustedInputAndComesBackNoFurther() async throws {
        let (tab, window) = try await loadedTab()
        let input = try #require(tab.input)
        let webView = try #require(tab.webView as? WebKitWebView)
        let chain = try #require(window.contentView as? KeyRecordingView)
        try input.click(at: CGPoint(x: 110, y: 25), count: 1, modifiers: [])
        _ = try await events(in: tab, until: "click")
        // Focusing the field made the web view the window's first responder.
        #expect(window.firstResponder === webView)
        let sent = try sentKeyDown { try input.press(.escape, modifiers: [.shift]) }
        let keys = try await events(in: tab, until: "keyup").filter { $0.type.hasPrefix("key") }
        #expect(keys.map(\.type) == ["keydown", "keyup"])
        #expect(keys.allSatisfy { $0.trusted && $0.target == "field" && $0.key == "Escape" })
        // A sent key down that reaches the web view through its window, not through the application, goes no further either: WebKit would otherwise send it to the page again, and `NSView`'s `keyDown(with:)` up the responder chain to the window's content view.
        window.sendEvent(sent)
        try input.press(.enter, modifiers: [])
        let enter = try await events(in: tab, until: "keyup", key: "Enter").filter { $0.type == "keydown" }
        #expect(enter.map(\.key) == ["Escape", "Enter"])
        #expect(chain.keyDowns.isEmpty)
    }

    /// WebKit hands a key down that the page leaves unhandled, such as Enter with no field focused, back to the application with `NSApplication.sendEvent(_:)`, which offers it to the local event monitors before the menus and the key window: the same event that the input sent. The adapter knows each sent key down for as long as WebKit or anyone else holds it, also after more keys than a few, and no other key, so the application's `sendEvent(_:)` drops exactly these (`WebKitEngine.isTrustedInputKey(_:)`). The application's own step, and where a key would go with the address field or another window key, are checked from the bundle (check 84); with no key window the application sends keys nowhere.
    @Test func aKeyThatComesBackThroughTheApplicationIsKnownAsTheInputs() async throws {
        let (tab, window) = try await loadedTab()
        let input = try #require(tab.input)
        window.makeFirstResponder(tab.webView)
        let monitor = KeyMonitor(windowNumber: window.windowNumber)
        defer { monitor.remove() }
        let sent = try (0..<10).map { _ in try sentKeyDown { try input.press(.enter, modifiers: []) } }
        // WebKit sends a web view's key events to the page one at a time and hands a key down back when the page answers it, so every key down has come back once the page has the last key up.
        let keys = try await events(in: tab, until: "keyup", key: "Enter", count: 10).filter { $0.type == "keydown" }
        #expect(keys.count == 10 && keys.allSatisfy { $0.trusted && $0.key == "Enter" })
        #expect(monitor.keyDowns.count == sent.count && zip(monitor.keyDowns, sent).allSatisfy { $0 === $1 })
        #expect(sent.allSatisfy(WebKitEngine.isTrustedInputKey))
        let other = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                  context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        #expect(!WebKitEngine.isTrustedInputKey(other))
    }

    /// A key goes to the web view itself, so it reaches the page's focused element while another view, such as the agent panel's field, is the window's first responder; the window keeps its first responder.
    @Test func aKeyReachesThePageWhileAnotherViewHasTheWindowsKeys() async throws {
        let (tab, window) = try await loadedTab()
        let input = try #require(tab.input)
        try input.click(at: CGPoint(x: 110, y: 25), count: 1, modifiers: [])
        _ = try await events(in: tab, until: "click")
        let other = NSTextField(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        window.contentView?.addSubview(other, positioned: .below, relativeTo: nil)
        window.makeFirstResponder(other)
        let responder = window.firstResponder
        try input.press(.escape, modifiers: [])
        let keys = try await events(in: tab, until: "keyup", key: "Escape").filter { $0.type == "keydown" }
        #expect(keys.count == 1 && keys.allSatisfy { $0.trusted && $0.target == "field" })
        #expect(window.firstResponder === responder)
    }

    /// The page receives a key with Command or Control, and one it leaves unhandled runs its editing command once WebKit hands it back, as the app's `sendEvent(_:)` does with `WebKitEngine.endTrustedInputKey(_:)`: Select All in a field, Bold in an editable area. A local monitor stands in for the app here.
    @Test func aKeyWithCommandReachesThePageAndRunsItsEditingCommand() async throws {
        let (tab, window) = try await loadedTab()
        let input = try #require(tab.input)
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in WebKitEngine.endTrustedInputKey(event) ? nil : event }
        defer { monitor.map(NSEvent.removeMonitor) }
        try input.click(at: CGPoint(x: 110, y: 25), count: 1, modifiers: [])
        _ = try await events(in: tab, until: "click")
        try input.insertText("select me")
        _ = try await events(in: tab, until: "input")
        try input.press(.character("a"), modifiers: [.command])
        let keys = try await events(in: tab, until: "keyup", key: "a").filter { $0.type == "keydown" && $0.key == "a" }
        #expect(keys.count == 1 && keys.allSatisfy { $0.trusted && $0.target == "field" })
        try await eventually { try await self.evaluate("(() => { const f = document.getElementById('field'); return f.selectionStart === 0 && f.selectionEnd === f.value.length })()", in: tab) as? Bool == true }
        try input.press(.character("z"), modifiers: [.control])
        _ = try await events(in: tab, until: "keyup", key: "z")
        try input.click(at: CGPoint(x: 20, y: 140), count: 1, modifiers: [])
        _ = try await events(in: tab, until: "click", count: 2)
        try input.press(.character("a"), modifiers: [.command])
        try input.press(.character("b"), modifiers: [.command])
        try await eventually { try await self.evaluate("document.getElementById('editor').innerHTML.includes('<b>')", in: tab) as? Bool == true }
    }

    @Test func theSecondaryAndMiddleButtonsAndControlClickReachThePage() async throws {
        let (tab, _) = try await loadedTab()
        let input = try #require(tab.input)
        try input.click(at: CGPoint(x: 70, y: 80), count: 1, button: .secondary, modifiers: [])
        let menu = try await events(in: tab, until: "contextmenu")
        #expect(menu.filter { $0.type == "contextmenu" }.allSatisfy { $0.trusted && $0.target == "button" && $0.button == 2 })
        #expect(menu.contains { $0.type == "mousedown" && $0.button == 2 && $0.trusted })
        try input.click(at: CGPoint(x: 70, y: 80), count: 1, modifiers: [.control])
        _ = try await events(in: tab, until: "contextmenu", count: 2)
        try input.click(at: CGPoint(x: 70, y: 80), count: 1, button: .middle, modifiers: [])
        // The secondary button's click fired an `auxclick` too.
        let middle = try await events(in: tab, until: "auxclick", count: 2)
        #expect(middle.last { $0.type == "auxclick" }.map { $0.trusted && $0.button == 1 } == true)
    }

    /// WebKit reads a move's held buttons from the hardware, so it delivers no drag: the input refuses one.
    @Test func aDragIsRefused() async throws {
        let (tab, _) = try await loadedTab()
        let input = try #require(tab.input)
        #expect(throws: EngineInputError.unsupported) { try input.pressButton(.primary, at: CGPoint(x: 30, y: 80), modifiers: []) }
        #expect(throws: EngineInputError.unsupported) { try input.dragPointer(to: CGPoint(x: 40, y: 80), button: .primary, modifiers: []) }
    }

    /// WebKit lists no frames, so each frame reports its document as it starts; a script then runs in a frame of another origin, here a sandboxed one, which the main frame's scripts cannot read.
    @Test func aScriptRunsInAFrameOfAnotherOrigin() async throws {
        let (tab, _) = try await loadedTab()
        var frames: [EngineFrame] = []
        for _ in 0..<50 {
            frames = await withCheckedContinuation { continuation in tab.subframes { continuation.resume(returning: $0) } }
            if !frames.isEmpty { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let frame = try #require(frames.first)
        let value: String? = try await withCheckedThrowingContinuation { continuation in
            tab.executeJavaScript("() => document.getElementById('inner') ? 'inner' : 'none'", inWorld: "arch.test", inFrame: frame.id, withUserGesture: false) { continuation.resume(with: $0) }
        }
        #expect(value == "inner")
        let gone: Result<String?, Error> = await withCheckedContinuation { continuation in
            tab.executeJavaScript("() => 'x'", inWorld: "arch.test", inFrame: "none", withUserGesture: false) { continuation.resume(returning: $0) }
        }
        #expect(throws: EngineFrameError.self) { try gone.get() }
    }

    private func eventually(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<50 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("The condition did not hold within 5 seconds.")
    }

    /// Runs a press and returns the key down it sent. The test then holds the key, so the adapter keeps it among its sent keys (`WebKitSentKeys`).
    private func sentKeyDown(_ press: () throws -> Void) throws -> NSEvent {
        let before = WebKitSentKeys.sent
        try press()
        let sent = WebKitSentKeys.sent.filter { event in !before.contains { $0 === event } }
        #expect(sent.count == 1)
        return try #require(sent.first)
    }

    /// A local monitor that records the key downs of one window that reach it and lets none go on, so none goes on to a window.
    private final class KeyMonitor {
        private(set) var keyDowns: [NSEvent] = []
        private var token: Any?

        init(windowNumber: Int) {
            token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                if event.windowNumber == windowNumber { self?.keyDowns.append(event) }
                return nil
            }
        }

        func remove() {
            token.map(NSEvent.removeMonitor)
            token = nil
        }
    }

    @Test func inputThatCouldPassThroughTheInputSourceIsRefused() async throws {
        let (tab, window) = try await loadedTab()
        let input = try #require(tab.input)
        window.makeFirstResponder(tab.webView)
        #expect(throws: EngineInputError.unsupported) { try input.press(.character("a"), modifiers: []) }
        #expect(throws: EngineInputError.unsupported) { try input.press(.character("a"), modifiers: [.shift]) }
        // The user's input source could type Space as a full-width space; `insertText(" ")` types one.
        #expect(throws: EngineInputError.unsupported) { try input.press(.space, modifiers: []) }
        #expect(throws: EngineInputError.unsupported) { try input.click(at: CGPoint(x: 70, y: 80), count: 4, modifiers: []) }
        // WebKit fires `mousemove` without a button held only in the key window.
        #expect(throws: EngineInputError.notFocused) { try input.movePointer(to: CGPoint(x: 70, y: 80), modifiers: []) }
        // A line break of its own would submit the field's form.
        #expect(throws: EngineInputError.unsupported) { try input.insertText("a\nb") }
        #expect(throws: EngineInputError.unsupported) { try input.insertText("\r") }
        #expect(throws: EngineInputError.unsupported) { try input.insertText("a\u{3}") }
        #expect(throws: EngineInputError.unsupported) { try input.insertText("a\tb") }
    }

    /// Whether WebKit delivers the turn is checked from the bundle; here the adapter only builds and sends it.
    @Test func aWheelDeltaBeyondTheRangeIsClampedAndOneThatIsNotFiniteIsRefused() async throws {
        let (tab, _) = try await loadedTab()
        let input = try #require(tab.input)
        let point = CGPoint(x: 70, y: 80)
        for delta in [Double.nan, .infinity, -.infinity] {
            #expect(throws: EngineInputError.unsupported) { try input.scroll(at: point, deltaX: 0, deltaY: delta, modifiers: []) }
            #expect(throws: EngineInputError.unsupported) { try input.scroll(at: point, deltaX: delta, deltaY: 0, modifiers: []) }
        }
        // Converted unclamped, these deltas overflow the wheel event's 32-bit fields, which stops the app.
        try input.scroll(at: point, deltaX: -1e10, deltaY: 1e10, modifiers: [])
    }

    @Test func pointerEventsAndKeysNeedAWindowAndAPointInThePage() async throws {
        let (tab, window) = try await loadedTab()
        let input = try #require(tab.input)
        #expect(throws: EngineInputError.outsideView) { try input.click(at: CGPoint(x: -1, y: 10), count: 1, modifiers: []) }
        #expect(throws: EngineInputError.outsideView) { try input.scroll(at: CGPoint(x: 10, y: window.contentLayoutRect.height), deltaX: 0, deltaY: 10, modifiers: []) }
        tab.view.removeFromSuperview()
        #expect(throws: EngineInputError.notInWindow) { try input.click(at: CGPoint(x: 70, y: 80), count: 1, modifiers: []) }
        #expect(throws: EngineInputError.notInWindow) { try input.scroll(at: CGPoint(x: 70, y: 80), deltaX: 0, deltaY: 10, modifiers: []) }
        #expect(throws: EngineInputError.notInWindow) { try input.movePointer(to: CGPoint(x: 70, y: 80), modifiers: []) }
        #expect(throws: EngineInputError.notInWindow) { try input.press(.enter, modifiers: []) }
        #expect(throws: EngineInputError.notInWindow) { try input.click(at: CGPoint(x: 70, y: 80), count: 1, button: .secondary, modifiers: []) }
    }

    /// A tab whose view fills a window that is never ordered in, once the page has loaded. The window's content view records the key downs that reach it.
    private func loadedTab() async throws -> (WebKitWebContents, NSWindow) {
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration()) as? WebKitWebContents)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.all.append(window)
        let content = KeyRecordingView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = content
        tab.view.frame = content.bounds
        content.addSubview(tab.view)
        tab.webView.loadHTMLString(Self.page, baseURL: nil)
        // A JavaScript error means the page's script has not run yet; a page that does not answer fails with `evaluate`'s error.
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            do {
                if try await evaluate("document.readyState === 'complete' && Array.isArray(window.events)", in: tab) as? Bool == true { return (tab, window) }
            } catch let error as WaitError {
                throw error
            } catch {}
            try await Task.sleep(for: .milliseconds(100))
        }
        throw WaitError("The page did not load within 5 seconds.")
    }

    /// A view that records each key down that reaches it and passes none on.
    private final class KeyRecordingView: NSView {
        private(set) var keyDowns: [NSEvent] = []
        override func keyDown(with event: NSEvent) {
            keyDowns.append(event)
        }
    }

    private struct RecordedEvent: Decodable {
        var type: String
        var trusted: Bool
        var target: String
        var key: String?
        var button: Int?
        var buttons: Int?
    }

    /// The events the page recorded, once `count` of `type`, for `key` when it names one, are among them; fails after 5 seconds with fewer.
    private func events(in tab: WebKitWebContents, until type: String, key: String? = nil, count: Int = 1) async throws -> [RecordedEvent] {
        var events: [RecordedEvent] = []
        for _ in 0..<50 {
            events = try await recordedEvents(in: tab)
            if events.filter({ $0.type == type && (key == nil || $0.key == key) }).count >= count { return events }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw WaitError("The page recorded fewer than \(count) \(type) events within 5 seconds; it recorded \(events.map(\.type)).")
    }

    private func recordedEvents(in tab: WebKitWebContents) async throws -> [RecordedEvent] {
        let json = try await evaluate("JSON.stringify(events)", in: tab) as? String ?? "[]"
        return try JSONDecoder().decode([RecordedEvent].self, from: Data(json.utf8))
    }

    /// Evaluates an expression in the page, failing when WebKit has not answered within 3 seconds.
    private func evaluate(_ script: String, in tab: WebKitWebContents) async throws -> Any? {
        try await withCheckedThrowingContinuation { continuation in
            var finished = false
            func finish(_ result: Result<Any?, Error>) {
                guard !finished else { return }
                finished = true
                continuation.resume(with: result)
            }
            tab.webView.evaluateJavaScript(script) { value, error in finish(error.map { .failure($0) } ?? .success(value)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(.failure(WaitError("The page did not answer `\(script)` within 3 seconds."))) }
        }
    }

    private final class Windows {
        var all: [NSWindow] = []
    }

    private struct WaitError: Error, CustomStringConvertible {
        var description: String
        init(_ description: String) { self.description = description }
    }
}
