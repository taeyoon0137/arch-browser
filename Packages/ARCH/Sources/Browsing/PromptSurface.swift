// The surface of a prompt card: the window background, the separator edge of the find bar and the question popover, which Increase Contrast strengthens, an inner highlight in the dark appearance, and a soft shadow with a tight contact shadow. It is opaque, like the find bar's, because a material over the engine's view cannot sample it; a screen check that finds a material that does would change only this file.
import AppKit
import SwiftUI

/// Draws a prompt card's surface in `shape`.
struct PromptSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    /// How high the surface sits over the page: 1 for a card, less for a small control such as a hanging tab, whose card shadow would spread far past its edges.
    var lift: CGFloat = 1
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let isDark = colorScheme == .dark
        let isHighContrast = contrast == .increased
        content
            .clipShape(shape)
            .background {
                shape.fill(Color(nsColor: .windowBackgroundColor))
                    .shadow(color: .black.opacity(0.06), radius: 0.5, y: 0.5)
                    .shadow(color: .black.opacity((isDark ? 0.5 : 0.18) * (0.4 + 0.6 * lift)), radius: 16 * lift, y: 6 * lift)
            }
            .overlay {
                ZStack {
                    if isDark, !isHighContrast {
                        shape.inset(by: 1).strokeBorder(Color.white.opacity(0.06), lineWidth: 1)
                    }
                    shape.strokeBorder(isHighContrast ? Color.primary.opacity(0.5) : Color(nsColor: .separatorColor), lineWidth: 1)
                }
                .allowsHitTesting(false)
            }
    }
}
