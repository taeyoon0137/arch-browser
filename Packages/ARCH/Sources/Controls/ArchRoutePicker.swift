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

    public init(color: Color) {
        self.color = color
    }

    public var body: some View {
        RoutePickerRepresentable(color: NSColor(color), isPresenting: $isPresenting)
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

        init(isPresenting: Binding<Bool>) { self.isPresenting = isPresenting }

        func routePickerViewWillBeginPresentingRoutes(_ routePickerView: AVRoutePickerView) { isPresenting.wrappedValue = true }
        func routePickerViewDidEndPresentingRoutes(_ routePickerView: AVRoutePickerView) { isPresenting.wrappedValue = false }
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

/// How Arch draws the picker's button: no border, the caller's color at rest and pressed, and the accent color while AirPlay is active.
public enum ArchRoutePickerStyle {
    public static func apply(color: NSColor, to picker: AVRoutePickerView) {
        picker.isRoutePickerButtonBordered = false
        picker.setRoutePickerButtonColor(color, for: .normal)
        picker.setRoutePickerButtonColor(color, for: .normalHighlighted)
        picker.setRoutePickerButtonColor(.controlAccentColor, for: .active)
        picker.setRoutePickerButtonColor(.controlAccentColor, for: .activeHighlighted)
    }
}
