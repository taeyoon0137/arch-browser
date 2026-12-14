// Trusted input on WebKit: events made with AppKit's and Core Graphics' public constructors and sent to the web view's responder methods, which WebKit hands to the page as it does the user's events. Pointer events and keys need the web view in a window, whose coordinates they carry, which may be one that is never ordered in; text needs none.
import AppKit
import ARCHEngine
import WebKit

/// Sends a WebKit tab trusted mouse and key events as AppKit events, for the agents' action tools.
final class WebKitInput: EngineInput {
    private weak var webView: WKWebView?

    init(webView: WKWebView) {
        self.webView = webView
    }

    /// WebKit fires `mousemove` only in the key window; in another window a move updates only the page's scroll bars, so the input sends none there.
    func movePointer(to point: CGPoint, modifiers: EngineInputModifiers) throws {
        let (webView, window, location) = try place(point)
        guard window.isKeyWindow else { throw EngineInputError.notFocused }
        webView.mouseMoved(with: try Self.mouseEvent(.mouseMoved, at: location, in: window, modifiers: modifiers, clickCount: 0))
    }

    func click(at point: CGPoint, count: Int, modifiers: EngineInputModifiers) throws {
        try click(at: point, count: count, button: .primary, modifiers: modifiers)
    }

    /// The press updates the page's hover state in any window, so no pointer move goes first. The secondary button, and the primary one with Control, fire the page's `contextmenu` event, after which WebKit opens its menu unless the event's default action was prevented.
    func click(at point: CGPoint, count: Int, button: EngineMouseButton, modifiers: EngineInputModifiers) throws {
        guard (1...3).contains(count) else { throw EngineInputError.unsupported }
        let (webView, window, location) = try place(point)
        let events = try (1...count).flatMap { click in
            try [Self.downType(button), Self.upType(button)].map { try Self.mouseEvent($0, button: button, at: location, in: window, modifiers: modifiers, clickCount: click) }
        }
        events.forEach { Self.deliver($0, to: webView) }
    }

    // No drag goes: WebKit reads the buttons a move holds from the hardware's state (`NSEvent.pressedMouseButtons`), not from the event, so a move it delivers holds none, and outside the key window it delivers almost none (`WebKitInputTests`). `pressButton`, `dragPointer`, and `releaseButton` keep `EngineInput`'s refusal.

    private static func downType(_ button: EngineMouseButton) -> NSEvent.EventType {
        switch button {
        case .primary: .leftMouseDown
        case .secondary: .rightMouseDown
        case .middle: .otherMouseDown
        }
    }

    private static func upType(_ button: EngineMouseButton) -> NSEvent.EventType {
        switch button {
        case .primary: .leftMouseUp
        case .secondary: .rightMouseUp
        case .middle: .otherMouseUp
        }
    }

    private static func deliver(_ event: NSEvent, to webView: WKWebView) {
        switch event.type {
        case .leftMouseDown: webView.mouseDown(with: event)
        case .leftMouseUp: webView.mouseUp(with: event)
        case .rightMouseDown: webView.rightMouseDown(with: event)
        case .rightMouseUp: webView.rightMouseUp(with: event)
        case .otherMouseDown: webView.otherMouseDown(with: event)
        case .otherMouseUp: webView.otherMouseUp(with: event)
        default: break
        }
    }

    /// AppKit has no public constructor for wheel events, so the event starts as a Core Graphics event. WebKit reads its location as one in the web view's window. AppKit gives that location for an event at the point's place on screen when it finds the window there, and otherwise the screen location, so such an event is made with the window point as its screen location instead.
    func scroll(at point: CGPoint, deltaX: Double, deltaY: Double, modifiers: EngineInputModifiers) throws {
        let turn = try EngineWheelTurn(deltaX: deltaX, deltaY: deltaY)
        let (webView, window, location) = try place(point)
        var event = Self.wheelEvent(at: window.convertPoint(toScreen: location), turn: turn, modifiers: modifiers)
        if event?.window !== window {
            event = Self.wheelEvent(at: location, turn: turn, modifiers: modifiers)
        }
        guard let event, event.window === window || event.window == nil,
              abs(event.locationInWindow.x - location.x) < 0.5, abs(event.locationInWindow.y - location.y) < 0.5
        else { throw EngineInputError.unsupported }
        webView.scrollWheel(with: event)
    }

    /// WebKit hands a key down that the page leaves unhandled back to the application, which would send it to the key window's first responder and first offer keys with Command, Control, or the function key flag to the menus and the key window's key equivalents; the application's `sendEvent(_:)` drops it first (`WebKitEngine.endTrustedInputKey(_:)`), and runs the editing command of a key with Command, as the menus would, in the web view. So any window may hold the web view, key or not, and the web view need not be its window's first responder: the key goes to the web view itself, and WebKit sends it to the page's focused element. A character key or Space without Command or Control would pass through the user's input source, which may type another character, such as a full-width space, or convert text the input source is composing, so they do not go; `insertText(_:)` types text, a space included.
    func press(_ key: EngineKey, modifiers: EngineInputModifiers) throws {
        guard let webView = webView as? WebKitWebView, let window = webView.window else { throw EngineInputError.notInWindow }
        guard let stroke = key.stroke(with: modifiers) else { throw EngineInputError.unsupported }
        switch key {
        case .character, .space: guard !modifiers.isDisjoint(with: [.command, .control]) else { throw EngineInputError.unsupported }
        default: break
        }
        let events = try [NSEvent.EventType.keyDown, .keyUp].map { type in
            guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: Self.modifierFlags(modifiers), timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: stroke.characters,
                                               charactersIgnoringModifiers: stroke.charactersIgnoringModifiers, isARepeat: false, keyCode: stroke.keyCode)
            else { throw EngineInputError.unsupported }
            return event
        }
        events.forEach(webView.sendKeyEvent)
    }

    /// WebKit inserts the text as it does an input method's text outside a key press, also in a page that no window shows. Text that is a line break alone submits a single-line field's form, as Enter does, so no text with a line break or a control character goes.
    func insertText(_ text: String) throws {
        guard let webView else { throw EngineInputError.noPage }
        guard !text.contains(where: \.isNewline), !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { throw EngineInputError.unsupported }
        webView.insertText(text)
    }

    /// The web view, its window, and the point in the window's coordinates.
    private func place(_ point: CGPoint) throws -> (WKWebView, NSWindow, NSPoint) {
        guard let webView, let window = webView.window else { throw EngineInputError.notInWindow }
        let bounds = webView.bounds
        guard point.x >= 0, point.y >= 0, point.x < bounds.width, point.y < bounds.height else { throw EngineInputError.outsideView }
        let inView = NSPoint(x: bounds.minX + point.x, y: webView.isFlipped ? bounds.minY + point.y : bounds.maxY - point.y)
        return (webView, window, webView.convert(inView, to: nil))
    }

    private static func mouseEvent(_ type: NSEvent.EventType, at location: NSPoint, in window: NSWindow, modifiers: EngineInputModifiers, clickCount: Int) throws -> NSEvent {
        try mouseEvent(type, button: .primary, at: location, in: window, modifiers: modifiers, clickCount: clickCount)
    }

    /// AppKit's constructor makes no event of the middle button, whose button number it cannot set, so that event starts as a Core Graphics event, placed as `scroll(at:deltaX:deltaY:modifiers:)` places a wheel turn.
    private static func mouseEvent(_ type: NSEvent.EventType, button: EngineMouseButton, at location: NSPoint, in window: NSWindow, modifiers: EngineInputModifiers, clickCount: Int) throws -> NSEvent {
        let pressure: Float = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(type) ? 1 : 0
        guard button == .middle else {
            guard let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: modifierFlags(modifiers), timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: pressure)
            else { throw EngineInputError.unsupported }
            return event
        }
        let cgType: CGEventType = type == .otherMouseDown ? .otherMouseDown : .otherMouseUp
        func event(at screenPoint: NSPoint) -> NSEvent? {
            guard let screenHeight = NSScreen.screens.first?.frame.height,
                  let made = CGEvent(mouseEventSource: nil, mouseType: cgType, mouseCursorPosition: CGPoint(x: screenPoint.x, y: screenHeight - screenPoint.y), mouseButton: .center)
            else { return nil }
            made.flags = CGEventFlags(rawValue: UInt64(modifierFlags(modifiers).rawValue))
            made.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
            return NSEvent(cgEvent: made)
        }
        var made = event(at: window.convertPoint(toScreen: location))
        if made?.window !== window { made = event(at: location) }
        guard let made, made.window === window || made.window == nil,
              abs(made.locationInWindow.x - location.x) < 0.5, abs(made.locationInWindow.y - location.y) < 0.5
        else { throw EngineInputError.unsupported }
        return made
    }

    /// A pixel wheel event at a point in screen coordinates, Cocoa's, with the origin at the bottom left of the main screen.
    private static func wheelEvent(at screenPoint: NSPoint, turn: EngineWheelTurn, modifiers: EngineInputModifiers) -> NSEvent? {
        guard let screenHeight = NSScreen.screens.first?.frame.height,
              let wheel = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-turn.deltaY), wheel2: Int32(-turn.deltaX), wheel3: 0)
        else { return nil }
        wheel.location = CGPoint(x: screenPoint.x, y: screenHeight - screenPoint.y)
        wheel.flags = CGEventFlags(rawValue: UInt64(modifierFlags(modifiers).rawValue))
        return NSEvent(cgEvent: wheel)
    }

    private static func modifierFlags(_ modifiers: EngineInputModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.command) { flags.insert(.command) }
        return flags
    }
}

/// The key downs that `WebKitInput` sent (`WebKitEngine.isTrustedInputKey(_:)`), each with the web view it went to. The table holds each key weakly, so it leaves once WebKit lets it go, after its hand back or once the page handled it, however many keys went since, and no other event at its address is taken for it.
@MainActor enum WebKitSentKeys {
    private static let keyDowns = NSMapTable<NSEvent, WKWebView>(keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: [.weakMemory])
    /// The key downs whose hand back has run its editing command, which runs once however often the key comes back.
    private static let ended = NSHashTable<NSEvent>(options: [.weakMemory, .objectPointerPersonality])

    static func add(_ event: NSEvent, to webView: WKWebView) {
        keyDowns.setObject(webView, forKey: event)
    }

    static func contains(_ event: NSEvent) -> Bool {
        keyDowns.object(forKey: event) != nil
    }

    /// The sent key downs that WebKit or a caller still holds.
    static var sent: [NSEvent] { keyDowns.keyEnumerator().allObjects.compactMap { $0 as? NSEvent } }

    /// Runs the editing command of a sent key down that WebKit handed back, the page having left it unhandled, as the Edit and Format menus would for the user's key: Select All, Copy, Cut, Paste, Undo, and Redo through the web view's responder actions, and Bold, Italic, and Underline as the editing commands of the page's focused document. Returns whether the key was one the input sent.
    @discardableResult static func end(_ event: NSEvent) -> Bool {
        guard let webView = keyDowns.object(forKey: event) else { return false }
        guard !ended.contains(event) else { return true }
        ended.add(event)
        guard let command = EditCommand(event) else { return true }
        switch command {
        case .selectAll: NSApp.sendAction(#selector(NSText.selectAll(_:)), to: webView, from: nil)
        case .copy: NSApp.sendAction(#selector(NSText.copy(_:)), to: webView, from: nil)
        case .cut: NSApp.sendAction(#selector(NSText.cut(_:)), to: webView, from: nil)
        case .paste: NSApp.sendAction(#selector(NSText.paste(_:)), to: webView, from: nil)
        case .undo: webView.undoManager?.undo()
        case .redo: webView.undoManager?.redo()
        case .bold, .italic, .underline:
            webView.evaluateJavaScript(EditCommand.formatSource(command.rawValue), in: nil, in: .world(name: "ARCHInput")) { _ in }
        }
        return true
    }

    /// The editing commands that the Edit and Format menus give keys with Command on a Mac.
    enum EditCommand: String {
        case selectAll, copy, cut, paste, undo, redo
        case bold, italic, underline

        init?(_ event: NSEvent) {
            let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let shift = flags == [.command, .shift]
            guard flags == .command || shift else { return nil }
            switch (event.keyCode, shift) {
            case (0x00, false): self = .selectAll
            case (0x08, false): self = .copy
            case (0x07, false): self = .cut
            case (0x09, false): self = .paste
            case (0x06, false): self = .undo
            case (0x06, true): self = .redo
            case (0x0B, false): self = .bold
            case (0x22, false): self = .italic
            case (0x20, false): self = .underline
            default: return nil
            }
        }

        /// Runs the formatting command in the focused document: the main frame's, or that of the frame of its origin that holds the focus.
        static func formatSource(_ command: String) -> String {
            """
            (() => {
              let doc = document, el = doc.activeElement;
              while (el && (el.localName === "iframe" || el.localName === "frame")) {
                let inner = null;
                try { inner = el.contentDocument; } catch (error) { inner = null; }
                if (!inner) break;
                doc = inner;
                el = doc.activeElement;
              }
              doc.execCommand("\(command)");
              return null;
            })()
            """
        }
    }
}
