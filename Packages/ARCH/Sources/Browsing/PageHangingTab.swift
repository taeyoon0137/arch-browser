// Parts for controls that sit at the top of a pane's page, as the Google account pill does: a layer laid out like a prompt card's (`PanePromptLayer`), reaching 3 points above the frame and clipped there, whose content alone takes clicks, and a watcher that closes something open in it on Escape or a click outside it. Everything outside the content leaves the page its clicks and scrolls.
import AppKit
import SwiftUI

/// Lays out what hangs from a pane's page frame, at the top of a frame as large as the pane, which starts `edgeOverlap` above the pane and clips there, as `PanePromptLayer` does. Only its content takes clicks; the page under the rest keeps its clicks and scrolls.
struct PageHangingLayer<Content: View>: View {
    /// How far the layer reaches above the page frame into the window's margin: the prompt card's.
    static var edgeOverlap: CGFloat { PanePromptLayer.edgeOverlap }

    /// The content for the pane's size, laid out from the layer's top center.
    @ViewBuilder let content: (CGSize) -> Content

    var body: some View {
        GeometryReader { proxy in
            content(proxy.size)
                .frame(width: proxy.size.width, height: proxy.size.height + Self.edgeOverlap, alignment: .top)
                .clipped()
                .offset(y: -Self.edgeOverlap)
        }
    }
}

/// While `isActive`, runs `dismiss` on Escape in the window, which it then keeps from the page, and on a click anywhere in the window outside the view it lies behind, which goes on to where it was aimed. It takes no clicks itself.
struct OutsideClickDismissal: NSViewRepresentable {
    let isActive: Bool
    let dismiss: () -> Void

    func makeNSView(context: Context) -> MonitorView { MonitorView() }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.dismiss = dismiss
        view.isActive = isActive
    }

    final class MonitorView: NSView {
        var dismiss: (() -> Void)?
        var isActive = false {
            didSet { if isActive != oldValue { updateMonitors() } }
        }
        private var monitors: [Any] = []

        // A window that closes releases its views without moving them out of it first.
        deinit {
            monitors.forEach(NSEvent.removeMonitor)
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            updateMonitors()
        }

        private func updateMonitors() {
            monitors.forEach(NSEvent.removeMonitor)
            monitors = []
            guard isActive, window != nil else { return }
            let escape = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window, event.window === window, event.keyCode == 53,
                      event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty else { return event }
                dismiss?()
                return nil
            }
            let click = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
                guard let self, let window, event.window === window else { return event }
                if !bounds.contains(convert(event.locationInWindow, from: nil)) { dismiss?() }
                return event
            }
            monitors = [escape, click].compactMap { $0 }
        }
    }
}
