// How a page's look comes and goes over the frame it stands in for, without fading in place: an arriving look is uncovered from the frame's top edge down, as a prompt comes down from it, and a leaving look draws back toward the bottom edge, uncovering what lies under it from the top. With Reduce Motion it dissolves.
import SwiftUI

enum PageLookMotion {
    static func transition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(
            insertion: .modifier(active: PageLookReveal(shown: 0, edge: .top), identity: PageLookReveal(shown: 1, edge: .top)),
            removal: .modifier(active: PageLookReveal(shown: 0, edge: .bottom), identity: PageLookReveal(shown: 1, edge: .bottom)))
    }

    /// The look's motion: a prompt's arrival, as the look comes down from the same edge.
    static func animation(reduceMotion: Bool) -> Animation {
        PromptMotion.arrival(reduceMotion: reduceMotion)
    }
}

/// Shows the part of a look from `edge` that `shown` covers: 0 nothing, 1 all of it.
struct PageLookReveal: ViewModifier, Animatable {
    var shown: CGFloat
    let edge: VerticalEdge
    var animatableData: CGFloat {
        get { shown }
        set { shown = newValue }
    }

    func body(content: Content) -> some View {
        content.mask {
            Rectangle().scaleEffect(x: 1, y: max(0, shown), anchor: edge == .top ? .top : .bottom)
        }
    }
}
