// A two-finger swipe toward Back over the selected page closes a tab that a page opened when it has no earlier page, as Back does (`BrowserWindowModel.closesSelectedTabOnBack`). Engines swipe back through a page's own history and do nothing without an earlier page, so the app takes the swipe in that state alone, while the system's Swipe between pages uses two-finger scrolls. A back arrow follows the fingers in from the page's leading edge; past its mark it takes the space's tint, and lifting the fingers there closes the tab.
import AppKit
import SwiftUI

/// When the swipe starts and when it closes the tab.
enum PageBackSwipe {
    /// The finger travel, in points, at which the arrow is fully in and lifting the fingers closes the tab.
    static let distance: CGFloat = 120

    /// Whether a horizontal swipe can start: the fingers move right, toward Back, the system turns two-finger scrolls into swipes between pages, and Back closes the selected tab.
    static func begins(fingerTravel: CGFloat, swipesBetweenPages: Bool, closesOnBack: Bool) -> Bool {
        fingerTravel > 0 && swipesBetweenPages && closesOnBack
    }

    /// Fingers that rest longer than this before they lift make no flick: the swipe reports the speed of their last move.
    static let flickWindow: TimeInterval = 0.1

    /// Whether the fingers lifted past the mark, with a quick flick counting toward it. `rest` is how long the fingers stayed still before they lifted. A cancelled swipe reports no travel and closes nothing.
    static func completes(travel: CGFloat, velocity: CGFloat, rest: TimeInterval = 0) -> Bool {
        let flick = rest < flickWindow ? max(0, velocity) : 0
        return travel > 0 && travel + flick * 0.15 >= distance
    }
}

/// Over the selected tab's page: watches for the back swipe and shows its arrow.
struct PageBackSwipeLayer: View {
    /// Off while a prompt card or the region capture covers the page.
    let isEnabled: Bool
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.spaceTheme) private var theme
    @State private var travel: CGFloat = 0
    /// When the fingers last moved.
    @State private var lastMove: TimeInterval = 0

    private static let size: CGFloat = 36
    private static let inset: CGFloat = 16

    var body: some View {
        let progress = min(1, travel / PageBackSwipe.distance)
        let isArmed = progress >= 1
        Image(systemName: "chevron.left")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(isArmed ? Color.white : Color.primary)
            .frame(width: Self.size, height: Self.size)
            .background(isArmed ? theme.tint : Color(nsColor: .windowBackgroundColor), in: Circle())
            .overlay(Circle().strokeBorder(Color(nsColor: .separatorColor)))
            .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
            // It waits beyond the leading edge and moves in with the fingers.
            .offset(x: -(Self.size + 8) + progress * (Self.size + 8 + Self.inset))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .background(SpaceSwipeView(isEnabled: isEnabled,
                                       canBegin: {
                                           PageBackSwipe.begins(fingerTravel: $0, swipesBetweenPages: NSEvent.isSwipeTrackingFromScrollEventsEnabled,
                                                                closesOnBack: windowModel.closesSelectedTabOnBack)
                                       },
                                       onChange: { distance in
                                           let next = max(0, distance)
                                           if (next >= PageBackSwipe.distance) != (travel >= PageBackSwipe.distance) {
                                               NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                                           }
                                           if next != travel { lastMove = ProcessInfo.processInfo.systemUptime }
                                           travel = next
                                       },
                                       onEnd: { distance, velocity in
                                           if PageBackSwipe.completes(travel: distance, velocity: velocity, rest: ProcessInfo.processInfo.systemUptime - lastMove), windowModel.closesSelectedTabOnBack { windowModel.goBack() }
                                           withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { travel = 0 }
                                       }))
    }
}
