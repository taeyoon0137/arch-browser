// Drag and drop in the sidebar. Favorites and space symbols lift into the window's drag layer as tab and folder rows do. Dragging a space symbol over another moves it there; the favorites grid opens a gap where a dragged favorite or tab lands (`FavoritesGridView.swift`). A tab or folder released over the symbol of another space of its Persona moves to that space, and one released over a folder's row goes into that folder. Links, addresses, and files that other apps drop onto the tab list open in new tabs. The drag state that these drags share with tab and folder rows is in `SidebarDragState.swift`.
import AppKit
import Controls
import SwiftUI
import UniformTypeIdentifiers

/// Each draggable favorite's or space symbol's frame in the window.
struct SidebarItemFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Drags a favorite or space symbol as a tab row drags: the item lifts into the window's drag layer and follows the pointer, leaves a dimmed slot, and returns to the slot on release. `reorder` receives the pointer's position in the window while the item moves. When provided, `release` commits the drop and returns the frame where the item settles, in window coordinates, instead of its own. The item reports its frame through `SidebarItemFramesKey`.
struct SidebarItemDrag: ViewModifier {
    let item: SidebarDragItem
    /// The corner radius of the slot's dimming.
    let cornerRadius: CGFloat
    /// Whether the item's place shows a dimmed slot during the drag; false when its layout leaves no room for it.
    var showsSlot = true
    var release: (() -> CGRect?)? = nil
    let reorder: (CGPoint) -> Void
    @EnvironmentObject private var sidebarDrag: SidebarDragState
    /// Set during the drag gesture. Resets automatically if the gesture is cancelled, such as when the item disappears.
    @GestureState private var isGestureActive = false
    /// The item's frame in the window.
    @State private var frame: CGRect?
    /// Identifies this item as the owner of a drag it started.
    @State private var owner = UUID()
    @Environment(\.spaceTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let isDragged = sidebarDrag.item == item || sidebarDrag.settlingFavoriteID.map { item == .favorite($0) } == true
        content
            .opacity(isDragged ? 0 : 1)
            .background {
                if isDragged && showsSlot {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(ArchColor.placeholderFill(in: colorScheme, isPrivate: theme.isPrivate).opacity(sidebarDrag.isLifted ? 1 : 0))
                }
            }
            .background(GeometryReader { proxy in
                let frame = proxy.frame(in: .named(BrowserWindowView.coordinateSpace))
                Color.clear
                    .preference(key: SidebarItemFramesKey.self, value: [item.id: frame])
                    .onAppear { self.frame = frame }
                    .onChange(of: frame) { self.frame = $1 }
            })
            .simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(BrowserWindowView.coordinateSpace))
                .updating($isGestureActive) { _, isActive, _ in isActive = true }
                .onChanged(dragChanged)
                .onEnded { value in
                    dragChanged(value)
                    dragEnded()
                })
            // A cancelled gesture never reports its end. Drop the drag once the gesture is gone and nothing is settling.
            .onChange(of: isGestureActive) { _, isActive in
                guard !isActive else { return }
                DispatchQueue.main.async {
                    if !isGestureActive, !sidebarDrag.isSettling { sidebarDrag.end(ownedBy: owner) }
                }
            }
            .onDisappear { if !sidebarDrag.isSettling { sidebarDrag.end(ownedBy: owner) } }
    }

    private func dragChanged(_ value: DragGesture.Value) {
        guard !sidebarDrag.isSettling, sidebarDrag.item == nil || (sidebarDrag.item == item && sidebarDrag.owner == owner), let frame else { return }
        if sidebarDrag.item == nil {
            sidebarDrag.begin(item, frame: frame, grabbedAt: value.startLocation, owner: owner)
            // The item appears without a shadow, which then fades in.
            DispatchQueue.main.async { withAnimation(.easeInOut(duration: SidebarDragState.liftDuration)) { sidebarDrag.isLifted = true } }
        }
        sidebarDrag.move(to: value.location)
        reorder(value.location)
    }

    private func dragEnded() {
        guard sidebarDrag.owner == owner, let frame else { return sidebarDrag.end(ownedBy: owner) }
        sidebarDrag.settle(into: release?() ?? frame, ownedBy: owner)
    }
}

/// Draws a lifted favorite or space symbol at the pointer, above the sidebar and the page. `TabDragLayer` draws lifted tab and folder rows.
struct SidebarItemDragLayer: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @ObservedObject var sidebarDrag: SidebarDragState
    @Environment(\.spaceTheme) private var theme

    var body: some View {
        if let item = sidebarDrag.item, !item.isRow {
            if case .favorite(let id) = item, let favorite = sidebarDrag.liftedFavorite ?? session.favorites.first(where: { $0.id == id }) {
                SidebarTabDragPreview(session: session, tab: sidebarDrag.liftedTab, favorite: favorite,
                                      size: sidebarDrag.frame.size, tileFraction: sidebarDrag.tileFraction,
                                      isLifted: sidebarDrag.isLifted, anchor: sidebarDrag.previewAnchor)
                    .archShadow(ArchShadow.lifted.shown(sidebarDrag.isLifted))
                    .offset(x: sidebarDrag.previewPosition.x, y: sidebarDrag.previewPosition.y)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                liftedItem
                    .archShadow(ArchShadow.lifted.shown(sidebarDrag.isLifted))
                    .frame(width: sidebarDrag.frame.width, height: sidebarDrag.frame.height)
                    .offset(x: sidebarDrag.frame.minX, y: sidebarDrag.frame.minY)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    // Over the page the item needs a backing of its own.
    @ViewBuilder private var liftedItem: some View {
        switch sidebarDrag.item {
        case .space(let id):
            // The symbol keeps the size and color it has in the strip, as a lifted favorite keeps its tile, so it does not jump on lift or when it settles back.
            if let space = session.spaces.first(where: { $0.id == id }) {
                let isCurrent = space.id == windowModel.currentSpaceID
                Image(systemName: space.symbol)
                    .font(.system(size: isCurrent ? 12 : 9))
                    .foregroundStyle(isCurrent ? theme.currentSymbolColor(for: space.tint) : ArchColor.idleSymbol)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(.regularMaterial).opacity(sidebarDrag.isLifted ? 1 : 0))
            }
        case .favorite, .tab, .folder, nil:
            EmptyView()
        }
    }
}

/// Opens links, addresses, and files that other apps drop here in new tabs of the window's current space, in the default engine. A ring aligned with the tab rows shows while a drop can land, in the drop target's fill and edge (`ArchColor.dropTargetFill`, `dropTargetEdge`).
struct SidebarDropTarget: ViewModifier {
    /// Links and files, and text that may be an address.
    static let types: [UTType] = [.url, .plainText]
    /// The schemes a dropped address may have; others, such as `mailto:`, belong to other apps.
    private static let schemes: Set<String> = ["http", "https", "file"]

    @EnvironmentObject private var windowModel: BrowserWindowModel
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ArchColor.dropTargetFill)
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(ArchColor.dropTargetEdge, lineWidth: 2))
                        .padding(.horizontal, SidebarView.inset)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: Self.types, isTargeted: $isTargeted) { providers in
                let window = windowModel
                let spaceID = window.currentSpaceID
                Self.loadURLs(from: providers) { [weak window, weak session = window.session] urls in
                    guard let session, session.spaces.contains(where: { $0.id == spaceID }) else { return }
                    // The addresses can arrive after the user has gone on to another space, where the tabs then open behind.
                    if let window, window.currentSpaceID == spaceID, session.windows.contains(where: { $0 === window }) {
                        urls.forEach { window.openTab(url: $0) }
                    } else {
                        urls.forEach { session.openTab(url: $0, in: spaceID, select: false) }
                    }
                }
                return true
            }
    }

    /// Reads each item as a link or file, or as text that is an address, and keeps the items' order. Text that is not an address is left out.
    static func loadURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let group = DispatchGroup()
        let results = DroppedURLs(count: providers.count)
        for (index, provider) in providers.enumerated() {
            let store = { (url: URL?) in
                DispatchQueue.main.async {
                    results.urls[index] = url
                    group.leave()
                }
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in store(url) }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                group.enter()
                _ = provider.loadObject(ofClass: String.self) { text, _ in store(text.flatMap(BrowserSession.url(forInput:))) }
            }
        }
        group.notify(queue: .main) {
            completion(results.urls.compactMap { $0 }.filter { url in url.scheme.map { schemes.contains($0.lowercased()) } == true })
        }
    }
}

/// The dropped items' addresses, one slot per item, filled on the main thread.
private final class DroppedURLs {
    var urls: [URL?]

    init(count: Int) {
        urls = Array(repeating: nil, count: count)
    }
}
