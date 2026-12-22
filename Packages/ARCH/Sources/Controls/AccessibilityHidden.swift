// Hiding part of a window from assistive tools while it is closed or covered.
import SwiftUI

public extension View {
    /// Hides the view from assistive tools while `hidden` holds, and otherwise leaves what its parts hide as it is. A plain `accessibilityHidden(false)` shows every part again, so a page area that was not covered brought back the closed list inside it. macOS 14 has only that one.
    @ViewBuilder func accessibilityHidden(while hidden: Bool) -> some View {
        if #available(macOS 15, *) {
            accessibilityHidden(true, isEnabled: hidden)
        } else {
            accessibilityHidden(hidden)
        }
    }
}
