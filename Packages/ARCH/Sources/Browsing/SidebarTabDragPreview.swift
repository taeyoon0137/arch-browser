// A dragged tab or favorite keeps one icon and backing as it changes between a row and a tile.
import AppKit
import ARCHEngine
import Controls
import SwiftUI

struct SidebarTabDragPreview: View, Animatable {
    @ObservedObject var session: BrowserSession
    let tab: Tab?
    /// The source favorite remains through its transfer to a tab; a drag started as a tab has none.
    let favorite: Favorite?
    var size: CGSize
    var tileFraction: CGFloat
    let isLifted: Bool
    var anchor: UnitPoint = .topLeading
    var scale: CGFloat = 1
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.archControlColors) private var controlColors
    @State private var favoriteIcon: NSImage?
    @State private var iconRequest: UUID?

    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat> {
        get { AnimatablePair(AnimatablePair(size.width, size.height), tileFraction) }
        set {
            size = CGSize(width: newValue.first.first, height: newValue.first.second)
            tileFraction = newValue.second
        }
    }

    private var fraction: CGFloat { min(1, max(0, tileFraction)) }
    private var isSelected: Bool {
        if let tab, tab.id == windowModel.selectedTabID { return true }
        return favorite.map { $0.id == windowModel.selectedFavoriteID } ?? false
    }
    private var rowFill: Color {
        if isSelected { return controlColors.rowSelectedFill(in: colorScheme) }
        if let tab, windowModel.isInSplitViewOnScreen(tab) {
            return controlColors.rowSelectedFill(in: colorScheme).opacity(colorScheme == .dark ? 0.7 : 0.5)
        }
        return .clear
    }
    private var isDimmed: Bool {
        if let favorite {
            return !(tab?.isLoaded == true || session.hasOpenPage(favorite))
        }
        guard let tab else { return true }
        return !tab.isLoaded && !isSelected
    }

    var body: some View {
        let fraction = fraction
        let shape = RoundedRectangle(cornerRadius: 12 - 2 * fraction, style: .continuous)
        shape.fill(.regularMaterial)
            .opacity(isLifted ? 1 : 0)
            .overlay(shape.fill(controlColors.rowSelectedFill(in: colorScheme)).opacity(isLifted ? 1 - fraction : 0))
            .overlay(shape.fill(rowFill).opacity(1 - fraction))
            .overlay(shape.fill(controlColors.fieldFill(in: colorScheme)).opacity(fraction))
            .overlay(shape.fill(controlColors.rowSelectedFill(in: colorScheme)).opacity(isSelected ? fraction : 0))
            .archShadow(ArchShadow.selectedRow.shown(isSelected && colorScheme == .light))
            // A dragged Pinned Tab keeps its tile's measured bars; a dragged row shows none, as rows do not. Neither shows rising notes, whose emitter would restart with each preview.
            .overlay {
                if let tab {
                    TabPlaybackWaveform(tab: tab, isEnabled: favorite != nil)
                        .clipShape(shape)
                }
            }
            .overlay(alignment: .leading) {
                rowDetails
                    .frame(width: max(0, size.width - 42), height: size.height, alignment: .leading)
                    .clipped()
                    .opacity(1 - fraction)
                    .offset(x: 36)
            }
            .overlay {
                icon
                    .frame(width: 18 - 2 * fraction, height: 18 - 2 * fraction)
                    .opacity(isDimmed ? SidebarDimming.unopened : 1)
                    .position(x: 19 + (size.width / 2 - 19) * fraction, y: size.height / 2)
            }
            .overlay(alignment: .topTrailing) {
                TabPromptIndicator(prompts: session.prompts, tabID: tab?.id ?? favorite.flatMap { session.favoriteTabs[$0.id]?.id })
                    .opacity(fraction)
                    .offset(x: 3, y: -2)
            }
            .frame(width: size.width, height: size.height)
            .scaleEffect(scale)
            // Resizing around the grab point leaves pointer motion independent of the spring.
            .offset(x: -size.width * anchor.x, y: -size.height * anchor.y)
            .onAppear(perform: loadFavoriteIcon)
            .onChange(of: favorite) {
                favoriteIcon = nil
                loadFavoriteIcon()
            }
    }

    @ViewBuilder private var icon: some View {
        if favorite != nil {
            if let favoriteIcon {
                Image(nsImage: favoriteIcon)
                    .resizable()
                    .interpolation(.high)
                    .clipShape(RoundedRectangle(cornerRadius: 3 + fraction, style: .continuous))
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        } else if let tab {
            TabIconView(tab: tab)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var rowDetails: some View {
        if let tab {
            SidebarTabDragDetails(session: session, tab: tab)
        } else {
            Text(favorite?.title ?? "")
                .font(.system(size: 14))
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(isDimmed ? SidebarDimming.unopened : 1)
        }
    }

    private func loadFavoriteIcon() {
        iconRequest = nil
        guard let favorite else { return }
        if let shown = session.siteIcons.icon(for: favorite) {
            favoriteIcon = shown
            return
        }
        let request = UUID()
        iconRequest = request
        FaviconLoader.loadPageIcon(for: favorite.url) { image in
            if iconRequest == request { favoriteIcon = image }
        }
    }
}

/// The row's title and status keep observing the tab while its icon and backing morph independently.
private struct SidebarTabDragDetails: View {
    @ObservedObject var session: BrowserSession
    @ObservedObject var tab: Tab
    @ObservedObject private var audio: TabAudio

    init(session: BrowserSession, tab: Tab) {
        self.session = session
        self.tab = tab
        _audio = ObservedObject(wrappedValue: tab.audio)
    }
    @Environment(\.sidebarShortcutNumbers) private var shortcutNumbers
    @EnvironmentObject private var windowModel: BrowserWindowModel

    var body: some View {
        let isDimmed = !tab.isLoaded && tab.id != windowModel.selectedTabID
        HStack(spacing: 8) {
            if audio.showsSound { TabAudioBadge(isMuted: audio.isMuted) }
            Text(tab.shownTitle)
                .font(.system(size: 14))
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(isDimmed ? SidebarDimming.unopened : 1)
            TabPromptIndicator(prompts: session.prompts, tabID: tab.id)
            Spacer(minLength: 0)
            if let number = shortcutNumbers[tab.id] {
                TabShortcutBadge(number: number)
            } else if tab.isUnread {
                TabUnreadDot()
            }
        }
    }
}
