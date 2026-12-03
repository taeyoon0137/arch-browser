// The page's zoom after each change: a small bar over the selected page's top trailing corner, where the find bar floats, shows the new factor as a percentage with a button that returns the page to 100%. It leaves after a short idle delay, stays while the pointer rests on it, and leaves at once when the window selects another tab.
import AppKit
import Combine
import SwiftUI

/// What the window's zoom indicator shows: the tab whose zoom last changed and its new factor, until the idle delay passes or the window selects another tab.
@MainActor
final class PageZoomIndicator: ObservableObject {
    struct Shown: Equatable {
        let tabID: UUID
        let factor: Double

        /// Whether the page is at 100%, where the reset button has nothing to do.
        var isActualSize: Bool { abs(factor - 1) < 0.001 }
    }

    @Published private(set) var shown: Shown?

    /// How long the indicator stays after the last change, or after the pointer leaves it.
    let idleDelay: Duration
    private var hideTask: Task<Void, Never>?
    private var isHovering = false
    private var selection: AnyCancellable?

    /// `selectedTabID` follows the window's selected tab; selecting another tab hides the indicator.
    init(selectedTabID: some Publisher<UUID?, Never>, idleDelay: Duration = .seconds(1.8)) {
        self.idleDelay = idleDelay
        selection = selectedTabID.sink { [weak self] id in
            MainActor.assumeIsolated {
                if let self, let shown = self.shown, shown.tabID != id { self.dismiss() }
            }
        }
    }

    /// Shows a tab's zoom after a change, including a change that the limits or 100% left where it was, and starts the idle delay again.
    func show(_ factor: Double, for tabID: UUID) {
        let next = Shown(tabID: tabID, factor: factor)
        if shown?.tabID == tabID { shown = next } else { withAnimation(Self.motion) { shown = next } }
        scheduleHide()
    }

    /// The pointer resting on the indicator keeps it; leaving starts the idle delay again.
    func setHovering(_ hovering: Bool) {
        isHovering = hovering
        if hovering { hideTask?.cancel() } else if shown != nil { scheduleHide() }
    }

    func dismiss() {
        hideTask?.cancel()
        hideTask = nil
        // A bar that leaves under the pointer reports no exit.
        isHovering = false
        guard shown != nil else { return }
        withAnimation(Self.motion) { shown = nil }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        guard !isHovering else { return }
        let delay = idleDelay
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    /// How the indicator comes and goes, shorter with Reduce Motion, where it only fades.
    private static var motion: Animation {
        .easeOut(duration: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.15 : 0.2)
    }

    /// A zoom factor as a whole percentage in the locale's format, such as 110% or 67%.
    static func label(for factor: Double, locale: Locale = .current) -> String {
        factor.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }
}

/// The zoom indicator over the selected tab's page, in the find bar's stack and with its surface: the percentage and, away from 100%, a button that returns the page to 100%.
struct PageZoomIndicatorView: View {
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @ObservedObject var indicator: PageZoomIndicator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // No view at all while hidden, so that the stack leaves no gap for it.
        if let shown = indicator.shown, shown.tabID == windowModel.selectedTabID {
            bar(shown)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.96, anchor: .topTrailing)))
        }
    }

    private func bar(_ shown: PageZoomIndicator.Shown) -> some View {
        let percentage = PageZoomIndicator.label(for: shown.factor)
        return HStack(spacing: 4) {
            Text(percentage)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 6)
                .accessibilityLabel(localized("Page Zoom"))
                .accessibilityValue(percentage)
            if !shown.isActualSize {
                SidebarIconButton(symbol: "arrow.counterclockwise", label: localized("Reset Zoom to \(PageZoomIndicator.label(for: 1))"),
                                  shortcut: windowModel.session.menuShortcut("resetZoom"), action: windowModel.resetZoom)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 40)
        // The find bar's surface: a material over the engine's view cannot sample it.
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
        .shadow(color: .black.opacity(0.2), radius: 12, y: 4)
        .onHover { indicator.setHovering($0) }
        .accessibilityElement(children: .contain)
    }
}
