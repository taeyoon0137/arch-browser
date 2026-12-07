// An area over a page that keeps the arrow pointer, for Arch's controls that hang over a page: the page under them keeps its own tracking areas and sets its pointer as the mouse moves, which would otherwise show a text field's I-beam or a link's hand over the control.
import AppKit
import SwiftUI

/// Keeps the arrow pointer over the view it lies behind, also in a window in the background, as the page sets its pointer there too: it sets the arrow again on each move and once more on the next turn of the run loop, after the page under it has set its own. It takes no clicks, so the controls over it still get them.
struct ArrowCursorArea: NSViewRepresentable {
    func makeNSView(context: Context) -> CursorView { CursorView() }

    func updateNSView(_ view: CursorView, context: Context) {}

    final class CursorView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func isAccessibilityElement() -> Bool { false }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .cursorUpdate, .mouseEnteredAndExited, .mouseMoved], owner: self))
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
        override func cursorUpdate(with event: NSEvent) { setArrow() }
        override func mouseEntered(with event: NSEvent) { setArrow() }
        override func mouseMoved(with event: NSEvent) { setArrow() }

        private func setArrow() {
            NSCursor.arrow.set()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window else { return }
                let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
                if visibleRect.contains(point) { NSCursor.arrow.set() }
            }
        }
    }
}
