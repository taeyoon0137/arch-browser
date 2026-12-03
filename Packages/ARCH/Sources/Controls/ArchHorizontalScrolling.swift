// A view whose content scrolls sideways in a way that AppKit's scroll views do not show, as a web page drawn inside a list. A swipe that would move what surrounds it, such as the agent panel's swipe to its earlier conversations, leaves the gesture to it.
import AppKit

public protocol ArchHorizontalScrolling: NSView {
    /// Whether a horizontal scroll of `delta` would move this view's content.
    func canScrollHorizontally(delta: CGFloat) -> Bool
}
