// The surface that Arch's bars inside a page's top edge share, the Google account bar and the agents indicator: the window's own background in a rounded shape that grows from its resting look into a bar and on into a card, with a close shadow under the bar and a card's under the card, and the list rows such a card holds.
import Controls
import SwiftUI

/// The measures of a bar inside a page's top edge: those of the bars that sit over a page, as the find bar and the page zoom indicator, and the corners of the card the bar opens into.
enum PageBar {
    static let height: CGFloat = 40
    static let cornerRadius: CGFloat = 14
    /// How far a bar sits below the page frame's top edge, inside the page.
    static let topInset: CGFloat = 6
    /// The room between an opened card's edge and its rows, whose corners stay concentric with the card's.
    static let rowInset: CGFloat = 6

    /// The plain mark the design system's rule picks on the window's background under the space's tint, and the appearance its secondary text takes.
    static func mark(on theme: SpaceTheme) -> (color: Color, scheme: ColorScheme) {
        let mark = ContrastForeground.tone(on: theme.windowBackground)
        return (mark.color, mark == .white ? .dark : .light)
    }
}

/// Draws a page bar's surface around content laid out at its full size: the content is framed to `width` by `height` from `alignment`, so whatever it holds shows as the surface reaches it, and clipped to the surface's corners. `isDash` draws the resting blurred dash instead of the window's background, and `isCard` gives the opened card's shadow.
struct PageBarSurface: ViewModifier {
    let width: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat
    let alignment: Alignment
    var isDash = false
    var isCard = false
    /// How far the dash's tint rises from its faint resting level to the secondary label color, 0 to 1, as the agents dot does while an agent waits (`AgentWaitingBreath`).
    var dashEmphasis: Double = 0
    @Environment(\.spaceTheme) private var theme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let scheme = PageBar.mark(on: theme).scheme
        content
            .environment(\.colorScheme, scheme)
            .frame(width: width, height: height, alignment: alignment)
            .clipShape(shape)
            .background {
                ZStack {
                    // The dash has no edge or shadow; a faint tint of the label color keeps it in view on a white page.
                    shape.fill(.ultraThinMaterial)
                        .overlay(shape.fill(ArchColor.dashTint))
                        .overlay(shape.fill(Color(nsColor: .secondaryLabelColor)).opacity(dashEmphasis))
                        .opacity(isDash ? 1 : 0)
                    ZStack {
                        shape.fill(theme.windowBackground.color)
                            .archShadow(.contact)
                            .shadow(color: ArchColor.shadow(scheme == .dark ? 0.4 : 0.14), radius: isCard ? 16 : 8, y: isCard ? 6 : 3)
                        // The window's own background: the same material and tint the sidebar shows.
                        SpaceBackgroundView(cornerRadius: cornerRadius)
                            .clipShape(shape)
                    }
                    .opacity(isDash ? 0 : 1)
                }
            }
            .overlay {
                shape.strokeBorder(ArchColor.edge, lineWidth: 1)
                    .environment(\.colorScheme, scheme)
                    .opacity(isDash ? 0 : 1)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    /// Draws a page bar's surface around this content (`PageBarSurface`).
    func pageBarSurface(width: CGFloat, height: CGFloat, cornerRadius: CGFloat, alignment: Alignment, isDash: Bool = false, isCard: Bool = false, dashEmphasis: Double = 0) -> some View {
        modifier(PageBarSurface(width: width, height: height, cornerRadius: cornerRadius, alignment: alignment, isDash: isDash, isCard: isCard, dashEmphasis: dashEmphasis))
    }
}

/// A list row inside a page bar's card: the shared row fills under the pointer and while selected, with corners concentric with the card's.
struct PageBarRowStyle: ButtonStyle {
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        PageBarRowBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct PageBarRowBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .archRowFill(isHovering: isHovering || configuration.isPressed, isSelected: isSelected,
                         cornerRadius: PageBar.cornerRadius - PageBar.rowInset)
            .archPressScale(configuration.isPressed, .row)
            .onHover { isHovering = $0 }
    }
}
