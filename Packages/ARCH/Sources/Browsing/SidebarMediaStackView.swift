// Background media stays above the space strip and fans upward while its controls are in use.
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import Controls
import SwiftUI

struct SidebarMediaStackView: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var nowPlaying: NowPlaying
    let maximumHeight: CGFloat
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.sidebarIsFloating) private var isFloating
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    /// Whether a card's AirPlay list is open. The list is a popover outside the stack, so the pointer leaves the stack to reach it; the stack stays spread out until the list closes.
    @State private var isRoutePickerPresenting = false
    @FocusState private var focusedControl: SidebarMediaControl?
    @State private var shownCards: [Card] = []
    /// Cards that come into or leave the spread-out stack, drawn behind the others while they move.
    @State private var movingBehind: Set<UUID> = []

    /// A card's media and the tab it plays in.
    private struct Card: Identifiable {
        let item: NowPlaying.Item
        let tab: Tab
        var id: UUID { item.id }
    }

    private var isActiveHost: Bool {
        !windowModel.isPrivate && !windowModel.isLibraryVisible && !windowModel.isPageFullscreen
            && (isFloating ? !windowModel.isSidebarVisible : windowModel.isSidebarVisible)
    }

    /// Resolve the current tab each time: a snapshot never owns a page or permits an action after it changes scope.
    private func tab(for id: UUID) -> Tab? {
        windowModel.backgroundMediaTab(id)
    }

    private var items: [NowPlaying.Item] {
        nowPlaying.items.filter { tab(for: $0.id) != nil }
    }

    private var isExpanded: Bool { isHovered || focusedControl != nil || isRoutePickerPresenting }
    private var animation: Animation? { reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.9) }

    var body: some View {
        // The cards drawn: the visible ones, kept with their tabs until the change that removes one has animated, so that it slides away instead of vanishing.
        let shown = shownCards
        let expanded = isExpanded
        let height = shown.isEmpty ? 0 : expanded ? CGFloat(shown.count * 66 + (shown.count - 1) * 5) : CGFloat(33 + (shown.count - 1) * 7)
        Group {
            if !shown.isEmpty {
                GeometryReader { geometry in
                    ScrollView(.vertical) {
                        // The stack is laid out upside down and drawn flipped, so that each card's place counts from the stack's bottom edge: a card that comes or goes, which keeps the place it had in the stack's frame, then stays at its height above the bottom controls while the stack grows or shrinks, instead of following the stack's top edge past them.
                        ZStack(alignment: .top) {
                            ForEach(Array(shown.enumerated()), id: \.element.id) { index, card in
                                cardView(card, rank: shown.count - index - 1, index: index, expanded: expanded, width: geometry.size.width)
                            }
                        }
                        .frame(width: geometry.size.width, height: height, alignment: .top)
                        .scaleEffect(x: 1, y: -1)
                    }
                    .defaultScrollAnchor(.bottom)
                    .scrollIndicators(.hidden)
                    .scrollDisabled(!expanded || height <= maximumHeight)
                    .scrollClipDisabled(height <= maximumHeight)
                    .contentShape(Rectangle())
                    .onHover { isHovered = isActiveHost && $0 }
                }
                .frame(height: min(height, maximumHeight))
                // The first card rises into the room the stack opens above the bottom controls, and the last one sinks back as the room closes.
                .transition(reduceMotion ? .identity : .sidebarMediaRise)
            }
        }
        .animation(animation, value: expanded)
        // A stack that appears with the sidebar, such as in the floating sidebar, shows its cards in place.
        .onAppear { shownCards = cards(for: items) }
        .onChange(of: items) { _, visible in
            let ids = visible.map(\.id)
            let next = cards(for: visible)
            if ids == shownCards.map(\.id) {
                shownCards = next
            } else if isExpanded, let animation {
                // A card's drawing order does not animate: a coming card would be drawn in front of the card that moves out of its place for the whole rise, and a leaving one in front of the card that moves into its place. In the spread-out stack, where cards at rest never overlap, both go behind the others while they move, so the moving cards cover them. A leaving card keeps the order it was last drawn with, so it goes behind before it starts to leave.
                let shownIDs = Set(shownCards.map(\.id))
                let arriving = Set(ids).subtracting(shownIDs)
                let leaving = shownIDs.subtracting(ids)
                movingBehind.formUnion(arriving.union(leaving))
                let move = {
                    // One transaction moves the cards and the sidebar's rows above them together. A deferred move shows the cards visible by then.
                    withAnimation(animation, completionCriteria: .logicallyComplete) {
                        shownCards = cards(for: items)
                    } completion: {
                        movingBehind.subtract(arriving.union(leaving))
                    }
                }
                if leaving.isEmpty { move() } else { DispatchQueue.main.async(execute: move) }
            } else {
                // The stacked cards keep their order, so that the front card never jumps behind the cards it covers. One transaction moves the cards and the sidebar's rows above them together.
                withAnimation(animation) { shownCards = next }
            }
            if let focusedControl, !ids.contains(focusedControl.tabID) { self.focusedControl = nil }
            if ids.isEmpty { isHovered = false; isRoutePickerPresenting = false }
        }
        .onChange(of: isActiveHost) { _, active in
            if !active { isHovered = false; focusedControl = nil }
        }
        .onDisappear { isHovered = false; focusedControl = nil }
    }

    private func cardView(_ card: Card, rank: Int, index: Int, expanded: Bool, width: CGFloat) -> some View {
        // A card whose tab no longer qualifies is on its way out and takes no input.
        let isLive = isActiveHost && tab(for: card.id) != nil
        let isReachable = expanded || rank == 0
        return SidebarMediaCard(item: card.item, tab: card.tab, expanded: expanded, focusedControl: $focusedControl, routePickerPresenting: $isRoutePickerPresenting) { control in
            perform(control)
        }
        .frame(width: max(0, width - (expanded ? 0 : CGFloat(min(rank * 10, 90)))), height: expanded ? 66 : 33)
        // Upright again inside the flipped stack.
        .scaleEffect(x: 1, y: -1)
        // The card takes its place in the stack's layout rather than by an offset, so that its frame, and any effect that follows it, stays around the card instead of at the stack's bottom, where it cut off every card above the first. In the flipped stack, a place further down is higher up.
        .alignmentGuide(VerticalAlignment.top) { $0[VerticalAlignment.top] - CGFloat(rank * (expanded ? 71 : 7)) }
        .opacity(expanded ? 1 : max(1 - Double(rank) * 0.2, 0.4))
        .disabled(!isLive || !isReachable)
        .allowsHitTesting(isLive && isReachable)
        .accessibilityHidden(while: !isLive || !isReachable)
        .transition(reduceMotion ? .identity : .sidebarMediaCardRise)
        .zIndex(movingBehind.contains(card.id) ? -1 : Double(index))
    }

    private func cards(for items: [NowPlaying.Item]) -> [Card] {
        items.compactMap { item in tab(for: item.id).map { Card(item: item, tab: $0) } }
    }

    private func perform(_ control: SidebarMediaControl) {
        guard isActiveHost, nowPlaying.items.contains(where: { $0.id == control.tabID }),
              let tab = tab(for: control.tabID) else { return }
        let media = tab.webContents.mediaSession
        switch control {
        case .show:
            windowModel.selectTab(tab.id)
            // The card leaves with its tab shown, so the keys go to the page it returned to rather than to the next control in the sidebar.
            windowModel.focusPage()
        case .previous:
            if media.canGoToPreviousTrack { media.previousTrack() }
        case .playPause:
            if media.playbackState == .playing { media.pause() } else { media.play() }
        case .next:
            if media.canGoToNextTrack { media.nextTrack() }
        case .mute:
            if tab.canSetAudioMuted { tab.setAudioMuted(!tab.isAudioMuted) }
        case .close:
            nowPlaying.dismiss(tab)
        }
    }
}

extension BrowserWindowModel {
    /// The tab of a sidebar media card in this window: a loaded tab outside private sessions and small windows whose page has media, and which the window neither selects nor shows. A tab of any Persona qualifies, so that switching to another Persona or space keeps the card; returning to it switches to the tab's Persona.
    func backgroundMediaTab(_ id: UUID) -> Tab? {
        guard !isPrivate,
              let tab = session.allTabs.first(where: { $0.id == id }),
              !tab.isPrivate, !tab.isInSmallWindow,
              selectedTabID != tab.id, !shows(tab), tab.isLoaded,
              tab.webContents.mediaSession.playbackState != .none else { return nil }
        return tab
    }
}

private extension AnyTransition {
    /// A card that comes or goes rises into its place from just below it while it fades in, and sinks back while it fades out, moving with the cards above it as they make or close its room. Like the sidebar's folder rows, which hang from the top and so move down instead, it travels the sidebar's row spacing and is never clipped: the bottom card reaches no further than the controls below the stack, and any other one passes only behind the card in front of it.
    static var sidebarMediaRise: AnyTransition {
        .offset(y: SidebarView.rowSpacing).combined(with: .opacity)
    }

    /// The same rise for a card inside the flipped stack, where down is up.
    static var sidebarMediaCardRise: AnyTransition {
        .offset(y: -SidebarView.rowSpacing).combined(with: .opacity)
    }
}

private enum SidebarMediaControl: Hashable {
    case show(UUID), previous(UUID), playPause(UUID), next(UUID), mute(UUID), close(UUID)

    var tabID: UUID {
        switch self {
        case .show(let id), .previous(let id), .playPause(let id), .next(let id), .mute(let id), .close(let id): id
        }
    }
}

private struct SidebarMediaCard: View {
    let item: NowPlaying.Item
    @ObservedObject var tab: Tab
    @ObservedObject private var audio: TabAudio
    @ObservedObject private var privateAPIFlags = PrivateAPIFlags.shared
    let expanded: Bool
    var focusedControl: FocusState<SidebarMediaControl?>.Binding
    /// Whether the card's AirPlay list is open, which keeps the stack spread out while the pointer is over the list instead of the card.
    let routePickerPresenting: Binding<Bool>
    let action: (SidebarMediaControl) -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.spaceTheme) private var theme
    @State private var artwork: NSImage?

    init(item: NowPlaying.Item, tab: Tab, expanded: Bool, focusedControl: FocusState<SidebarMediaControl?>.Binding, routePickerPresenting: Binding<Bool>,
         action: @escaping (SidebarMediaControl) -> Void) {
        self.item = item
        self.tab = tab
        _audio = ObservedObject(wrappedValue: tab.audio)
        self.expanded = expanded
        self.focusedControl = focusedControl
        self.routePickerPresenting = routePickerPresenting
        self.action = action
    }

    var body: some View {
        ZStack {
            // Independent controls sit above this button, so clicking the row does not wrap or duplicate their actions.
            Button { action(.show(item.id)) } label: {
                Color.clear.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(interactions: .activate)
            .focused(focusedControl, equals: .show(item.id))
            .help(localized("Back to Tab"))
            .accessibilityLabel(localized("Back to Tab") + ": " + item.title)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Spacer().frame(width: 4)
                    Text(item.title)
                        .font(.system(size: 13))
                        .foregroundStyle(ArchColor.ink(in: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help([item.title, item.artist].compactMap { $0 }.joined(separator: " — "))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    Spacer(minLength: expanded ? 8 : 0)
                    // The picker belongs to no tab, so every card's picker opens the same list of devices. It sits before Close in the title row, so it shows and hides with Close as the card spreads out and stacks up.
                    // Stacked up, it takes no width, so the title runs as far as before; it stays mounted so an open list is not torn down.
                    ArchRoutePicker(color: controlColor, isPresenting: routePickerPresenting)
                        .frame(width: expanded ? 24 : 0)
                        .clipped()
                        .opacity(expanded ? 1 : 0)
                        .disabled(!expanded)
                        .allowsHitTesting(expanded)
                        .accessibilityHidden(while: !expanded)
                    Spacer().frame(width: expanded ? 4 : 0)
                    control("xmark", label: localized("Close Player"), command: .close(item.id))
                        .opacity(expanded ? 1 : 0)
                        .disabled(!expanded)
                        .allowsHitTesting(expanded)
                        .accessibilityHidden(while: !expanded)
                }
                .padding(.horizontal, 10)
                .frame(height: 33)
                HStack(spacing: 0) {
                    Button { action(.show(item.id)) } label: {
                        Group {
                            if let image = artwork {
                                Image(nsImage: image).resizable().scaledToFill()
                            } else {
                                TabIconView(tab: tab)
                            }
                        }
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(SidebarMediaButtonStyle())
                    .focusable(false)
                    .help(localized("Back to Tab"))
                    .accessibilityHidden(true)
                    Spacer(minLength: 8)
                    control("backward.end.fill", label: localized("Previous Track"), command: .previous(item.id), enabled: item.canGoToPreviousTrack)
                    Spacer(minLength: 8)
                    control(item.isPlaying ? "pause.fill" : "play.fill", label: item.isPlaying ? localized("Pause") : localized("Play"), command: .playPause(item.id))
                    Spacer(minLength: 8)
                    control("forward.end.fill", label: localized("Next Track"), command: .next(item.id), enabled: item.canGoToNextTrack)
                    Spacer(minLength: 8)
                    control(audio.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            label: audio.isMuted ? localized("Unmute Tab") : localized("Mute Tab"),
                            command: .mute(item.id), enabled: tab.canSetAudioMuted)
                }
                .padding(.horizontal, 10)
                .frame(height: 33)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(height: expanded ? 66 : 33, alignment: .bottom)
        }
        .frame(height: expanded ? 66 : 33)
        .background {
            ArchColor.mediaCard(in: colorScheme)
                .overlay(theme.tint.opacity(colorScheme == .dark ? 0.15 : 0.02))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(ArchColor.mediaCardEdge(in: colorScheme), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: ArchColor.shadow(colorScheme == .dark ? 0.2 : 0.08), radius: 4)
        .task(id: item.artworkURL) {
            artwork = nil
            guard let url = item.artworkURL, let scheme = url.scheme?.lowercased(),
                  ["http", "https", "data"].contains(scheme) else { return }
            let data = await FaviconLoader.download(url, limit: NowPlaying.maximumArtworkSize)
            guard !Task.isCancelled else { return }
            artwork = data.flatMap(NSImage.init(data:))
        }
    }

    private var controlColor: Color { ArchColor.mediaControl(in: colorScheme) }

    private func control(_ symbol: String, label: String, command: SidebarMediaControl, enabled: Bool = true) -> some View {
        Button { action(command) } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(controlColor)
                .frame(width: 16, height: 16)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarMediaButtonStyle())
        .focusable(interactions: .activate)
        .focused(focusedControl, equals: command)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.33)
        .overlay {
            // An unavailable control must not pass its click to the card's return-to-tab button.
            if !enabled {
                Color.clear.contentShape(Rectangle()).onTapGesture { }.accessibilityHidden(true)
            }
        }
        .help(label)
        .accessibilityLabel(label)
    }
}

/// The media card's buttons take the small icon button's fills and corners (`ArchButtonSize.small`), keeping their own symbols and colors.
private struct SidebarMediaButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration)
    }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.archControlColors) private var colors
        @State private var isHovered = false

        private var fill: Color {
            guard isEnabled else { return .clear }
            return configuration.isPressed ? colors.onFill(in: colorScheme) : isHovered ? colors.hoverFill(in: colorScheme) : .clear
        }

        var body: some View {
            configuration.label
                .background(fill, in: RoundedRectangle(cornerRadius: ArchButtonSize.small.cornerRadius, style: .continuous))
                .archPressScale(configuration.isPressed && isEnabled)
                .onHover { isHovered = $0 }
        }
    }
}
