import AppKit

/// Gives a window's text field the keyboard back when the window comes forward again.
///
/// SwiftUI edits the text fields of every window with one shared editor. A field that starts editing takes the editor from the field another window was editing, and that window is left with nothing that takes typing. This notes the field a window edits as the window stops being key, and edits it again with the same selection once the window is key and lost it.
@MainActor public final class WindowFieldFocus: NSObject {
    private final class Edit {
        weak var field: NSTextField?
        let selection: NSRange

        init(field: NSTextField, selection: NSRange) {
            self.field = field
            self.selection = selection
        }
    }

    private let edits = NSMapTable<NSWindow, Edit>.weakToStrongObjects()

    public override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidResignKey), name: NSWindow.didResignKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: nil)
    }

    @objc private func windowDidResignKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
              let field = editor.delegate as? NSTextField else { return }
        edits.setObject(Edit(field: field, selection: editor.selectedRange()), forKey: window)
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let edit = edits.object(forKey: window) else { return }
        edits.removeObject(forKey: window)
        // The window itself is the first responder only where nothing else took the keyboard meanwhile, as a card or the page does.
        guard window.firstResponder === window, let field = edit.field, field.window === window, window.makeFirstResponder(field) else { return }
        field.currentEditor()?.selectedRange = edit.selection
    }
}
