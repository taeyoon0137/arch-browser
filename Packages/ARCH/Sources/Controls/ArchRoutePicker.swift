// The AirPlay button: AVKit's route picker, which lists the Mac's audio outputs and nearby AirPlay devices in the system's own menu, drawn as one of Arch's small icon buttons.
import AppKit
import AVKit
import SwiftUI

/// AVKit's route picker (`AVRoutePickerView`) at an icon button's size, without its border, in `color`, with the hover fill of Arch's small icon buttons. It has no player: Arch plays no `AVPlayer`, and the pages' sound comes from the engines.
public struct ArchRoutePicker: View {
    let color: Color
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.archControlColors) private var colors
    @State private var isHovered = false
    @State private var isPresenting = false
    /// Told whether the device list is open each time that changes, so that the caller can keep its own state while the list is open.
    private let reportsPresenting: Binding<Bool>?

    /// `isPresenting`, when given, follows whether this picker's device list is open.
    public init(color: Color, isPresenting: Binding<Bool>? = nil) {
        self.color = color
        reportsPresenting = isPresenting
    }

    public var body: some View {
        RoutePickerRepresentable(color: NSColor(color), isPresenting: $isPresenting)
            .onChange(of: isPresenting) { _, presenting in reportsPresenting?.wrappedValue = presenting }
            .onDisappear { if isPresenting { reportsPresenting?.wrappedValue = false } }
            .frame(width: 24, height: 24)
            .background(fill, in: RoundedRectangle(cornerRadius: ArchButtonSize.small.cornerRadius, style: .continuous))
            .onHover { isHovered = $0 }
            .help(localizedAirPlay)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(localizedAirPlay)
    }

    private var fill: Color {
        guard isEnabled else { return .clear }
        return isPresenting ? colors.onFill(in: colorScheme) : isHovered ? colors.hoverFill(in: colorScheme) : .clear
    }

    /// AirPlay is the feature's name in every language.
    private var localizedAirPlay: String { "AirPlay" }
}

private struct RoutePickerRepresentable: NSViewRepresentable {
    let color: NSColor
    @Binding var isPresenting: Bool

    func makeNSView(context: Context) -> RoutePickerContainer {
        let container = RoutePickerContainer()
        container.picker.delegate = context.coordinator
        context.coordinator.animateLists(of: container.picker)
        ArchRoutePickerStyle.apply(color: color, to: container.picker)
        return container
    }

    func updateNSView(_ container: RoutePickerContainer, context: Context) {
        context.coordinator.isPresenting = $isPresenting
        ArchRoutePickerStyle.apply(color: color, to: container.picker)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RoutePickerContainer, context: Context) -> CGSize? {
        CGSize(width: 24, height: 24)
    }

    func makeCoordinator() -> Coordinator { Coordinator(isPresenting: $isPresenting) }

    final class Coordinator: NSObject, AVRoutePickerViewDelegate {
        var isPresenting: Binding<Bool>
        private var popoverObserver: NSObjectProtocol?

        init(isPresenting: Binding<Bool>) { self.isPresenting = isPresenting }

        deinit {
            if let popoverObserver { NotificationCenter.default.removeObserver(popoverObserver) }
        }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) { isPresenting.wrappedValue = true }
        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) { isPresenting.wrappedValue = false }

        /// AVKit shows the device list in a popover that does not animate, below the button, and moves it above the button once more devices make it too tall to fit there, so it jumps over the card. A popover that `picker` opens, whose delegate is the picker, instead grows from the button as Arch's other popovers do (`NSPopover.animates`) and opens above it, where it has room to grow. Any other popover is left alone.
        func animateLists(of picker: AVRoutePickerView) {
            guard popoverObserver == nil else { return }
            popoverObserver = NotificationCenter.default.addObserver(forName: NSPopover.willShowNotification, object: nil, queue: .main) { [weak picker] note in
                MainActor.assumeIsolated {
                    guard let picker, let popover = note.object as? NSPopover, ArchRoutePickerList.prepare(popover, shownBy: picker) else { return }
                    // AVKit asks for the edge below. Once it has shown the popover, the popover moves to the top edge in the same pass of the run loop, before Core Animation commits and draws its first frame; a block on the main queue runs only in the next pass, after a frame below the button.
                    RunLoop.main.perform(inModes: [.common]) { [weak picker, weak popover] in
                        guard let picker, let popover, popover.isShown, picker.window != nil else { return }
                        popover.show(relativeTo: picker.bounds, of: picker, preferredEdge: .maxY)
                    }
                }
            }
        }
    }
}

/// The picker lays its button out at its own width, wider than an icon button, with the glyph at the button's center. The container is the icon button's size and centers the picker on it at the picker's own size, so the glyph sits at the button's center and clicks outside the container do not reach it.
final class RoutePickerContainer: NSView {
    let picker = AVRoutePickerView(frame: .zero)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        addSubview(picker)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        let size = picker.fittingSize
        let width = max(size.width, bounds.width), height = max(size.height, bounds.height)
        picker.frame = NSRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2, width: width, height: height)
    }
}

/// The device list's popover as Arch shows it.
public enum ArchRoutePickerList {
    /// Makes a popover that is about to show animate as Arch's other popovers do, when `picker` shows it, which is when the picker is its delegate. Returns whether it is the picker's.
    @discardableResult
    public static func prepare(_ popover: NSPopover, shownBy picker: AVRoutePickerView) -> Bool {
        guard (popover.delegate as AnyObject?) === picker else { return false }
        popover.animates = true
        return true
    }
}

/// How Arch draws the picker's button: no border, the caller's color at rest and pressed, and the accent color while AirPlay is active.
public enum ArchRoutePickerStyle {
    public static func apply(color: NSColor, to picker: AVRoutePickerView) {
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(color, for: .normal)
        picker.setRoutePickerButtonColor(color, for: .normalHighlighted)
        picker.setRoutePickerButtonColor(ArchColor.nsAccent, for: .active)
        picker.setRoutePickerButtonColor(ArchColor.nsAccent, for: .activeHighlighted)
    }
}
