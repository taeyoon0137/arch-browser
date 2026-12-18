// The find bar floats over the page's top-right corner. Typing searches the selected tab, Return and the arrows move through matches, Ask Agent beside Not found starts a task that looks for the search on the page, and Escape or its close button closes the bar.
import Controls
import SwiftUI

/// The find bar over the selected tab's page; `SplitView` shows it while the window model's find bar is open, and collapsed to its magnifier while Find's first press waits for a second, growing from that corner into the bar.
struct FindBarView: View {
    /// Whether the bar shows only its magnifier, in a square as high as the bar.
    var isCollapsed = false
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @FocusState private var isFocused: Bool
    @State private var minimumFieldWidth: CGFloat = 0

    private var resultLabel: String {
        guard !windowModel.findText.isEmpty, let result = windowModel.findResult else { return "" }
        return result.numberOfMatches == 0 ? localized("Not found") : localized("\(result.activeMatchOrdinal) of \(result.numberOfMatches)")
    }

    var body: some View {
        // One surface for both shapes. The whole bar is always there, laid out from the surface's leading edge: collapsed, the surface is a square that shows only the magnifier, and as it grows leftward the bar slides out with that edge and the surface uncovers it, with nothing fading in place.
        HStack(spacing: isCollapsed ? Self.squareInset : 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            controls
        }
        // The square's magnifier sits in its middle, and the controls start at the square's trailing edge, so none of them shows in the square; the bar's keeps the bar's inset.
        .padding(.leading, isCollapsed ? Self.squareInset : 12)
        .padding(.trailing, 12)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: FindBarRequiredWidthKey.self, value: FindBarWidthMeasurement(content: isCollapsed ? 0 : geometry.size.width))
        })
        // Accept the pane's proposed width even when the unchanged controls need more room.
        .frame(minWidth: 0, maxWidth: 380, alignment: .leading)
        .background(GeometryReader { geometry in
            Color.clear.preference(key: FindBarRequiredWidthKey.self, value: FindBarWidthMeasurement(offered: isCollapsed ? 0 : geometry.size.width))
        })
        .frame(height: Self.side)
        // Collapsed, the bar keeps its own width behind the square rather than squeezing into it.
        .fixedSize(horizontal: isCollapsed, vertical: false)
        .frame(width: isCollapsed ? Self.side : nil, alignment: .leading)
        .clipShape(Self.shape)
        // A solid background: a material over the engine's view cannot sample it, which leaves the label and buttons nearly invisible.
        .background(ArchColor.surface, in: Self.shape)
        .overlay(Self.shape.strokeBorder(ArchColor.edge))
        .archShadow(.floating)
        // The square only shows that Find is coming; its hidden controls take no clicks and no keyboard.
        .allowsHitTesting(!isCollapsed)
        .accessibilityElement(children: isCollapsed ? .ignore : .contain)
        .accessibilityLabel(isCollapsed ? localized("Find in page") : "")
        // The field takes the keyboard once it shows: when the bar opens, and when it grows out of the square.
        .onAppear { if !isCollapsed { DispatchQueue.main.async { isFocused = true } } }
        .onChange(of: isCollapsed) { _, collapsed in if !collapsed { DispatchQueue.main.async { isFocused = true } } }
        .onChange(of: windowModel.findBarFocusRequests) {
            guard !isCollapsed else { return }
            DispatchQueue.main.async {
                isFocused = true
                // The field's text is selected, so typing replaces the search.
                DispatchQueue.main.async { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil) }
            }
        }
    }

    /// The narrowest the field gets while it holds a search, so the controls after it keep their room.
    private static let typedFieldMinimum: CGFloat = 44

    /// The magnifier symbol's width at the bar's size.
    private static let magnifierWidth: CGFloat = 13
    /// The space on each side of the square's magnifier.
    private static let squareInset = (side - magnifierWidth) / 2

    /// The bar's height, and the side of the square its magnifier shows in while Find waits, which the library button over a page shares (`LibraryButton`).
    static let side: CGFloat = 40
    /// The bar's shape and the square's, with its edge in the separator role (`ArchColor.edge`) and the floating shadow (`ArchShadow.floating`).
    static let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    static let cornerRadius: CGFloat = 14

    /// What the bar holds after its magnifier.
    @ViewBuilder private var controls: some View {
        TextField(localized("Find in page"), text: $windowModel.findText)
            .font(.system(size: ArchFieldSize.regular.fontSize))
            // An empty field keeps the placeholder's width. Once the user types, the count, Ask Agent, and the buttons appear beside it, and the field gives up width to them instead of pushing the close button past the bar's 380-point limit, where the clipped bar would hide it.
            .frame(minWidth: windowModel.findText.isEmpty ? minimumFieldWidth : min(minimumFieldWidth, Self.typedFieldMinimum))
            .background {
                // Reserve the placeholder's natural width without duplicating the input field.
                Text(localized("Find in page"))
                    .font(.system(size: 13))
                    .fixedSize()
                    .hidden()
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.width) } action: { minimumFieldWidth = $0 }
            }
            .focused($isFocused)
            .reportsFocus(of: .find, isFocused: isFocused)
            .onSubmit {
                if NSEvent.modifierFlags.contains(.shift) { windowModel.findPrevious() } else { windowModel.findNext() }
            }
            .onExitCommand { windowModel.hideFindBar() }
            // Arch's field, drawn after the width the placeholder reserves.
            .archField(isFocused: isFocused)
        Text(resultLabel)
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            // A narrow pane shortens the field, not the count.
            .fixedSize()
        // With nothing found, Ask Agent starts a task that looks for the search on this page; it shows at once, never fading in place.
        if let offer = windowModel.findAskAgentOffer() {
            Button(localized("Ask Agent to Find")) { windowModel.askAgentFromFindBar(offer) }
                .buttonStyle(.arch(.link, size: .small))
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .fixedSize()
                .help(localized("Ask an agent to find \u{201C}\(windowModel.findText.trimmingCharacters(in: .whitespacesAndNewlines))\u{201D} on this page"))
                .transition(.identity)
        }
        SidebarIconButton(symbol: "chevron.up", label: localized("Previous Match"), shortcut: windowModel.session.menuShortcut("findPrevious"), action: windowModel.findPrevious)
        SidebarIconButton(symbol: "chevron.down", label: localized("Next Match"), shortcut: windowModel.session.menuShortcut("findNext"), action: windowModel.findNext)
        SidebarIconButton(symbol: "xmark", label: localized("Close Find Bar"), action: windowModel.hideFindBar)
    }
}

/// Reports actual overflow of the live bar, without creating a second search field.
struct FindBarWidthMeasurement: Equatable {
    var content: CGFloat = 0
    var offered: CGFloat = 0

    var requiredWidth: CGFloat { content > offered + 0.5 ? ceil(content) : 0 }
}

struct FindBarRequiredWidthKey: PreferenceKey {
    static let defaultValue = FindBarWidthMeasurement()

    static func reduce(value: inout FindBarWidthMeasurement, nextValue: () -> FindBarWidthMeasurement) {
        let next = nextValue()
        value.content = max(value.content, next.content)
        value.offered = max(value.offered, next.offered)
    }
}
