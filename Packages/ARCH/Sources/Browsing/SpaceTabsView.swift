// Each sidebar page holds its space header and pinned tabs in place below the Persona's shared favorites, and below them the open tabs, nested folders, and the new tab row, which scroll. A tab or folder row's drag starts and ends here (`SidebarDragState.swift`), and scrolls the pinned or open area while it is held near the area's top or bottom (`DragAutoScroll.swift`).
import AppKit
import Controls
import SwiftUI

/// Collects the shared favorites grid's frame or the current space's empty-grid drop target in the window, by space ID.
struct FavoriteBarFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// A plugin's page in place of the tab list, with the sidebar's return button. Escape closes it only while focus is in the panel's page, so Escape anywhere else in the window still reaches the page, the address field, the palette, or the find bar. The panel's page ends when the panel leaves the window, so the panel closes then too.
struct SidebarPluginPanelContent: View {
    let panel: BrowserWindowModel.SidebarPluginPanel
    let windowModel: BrowserWindowModel
    @State private var escapeMonitor: Any?

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                SidebarIconButton(symbol: "chevron.left", label: localized("Back to Tabs")) { windowModel.closeSidebarPanel() }
                Text(panel.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(panel.title)
                Spacer(minLength: 0)
            }
            .frame(height: 36)
            SidebarPluginPanelController(controller: panel.controller)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { [windowModel, controller = panel.controller] in
            guard escapeMonitor == nil else { return }
            escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak windowModel, weak controller] event in
                guard event.keyCode == 53, let windowModel, let controller,
                      Self.panelHasFocus(controller.view, in: event.window) else { return event }
                windowModel.closeSidebarPanel()
                return nil
            }
        }
        .onDisappear { [windowModel, controller = panel.controller] in
            if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
            escapeMonitor = nil
            if windowModel.sidebarPanel?.controller === controller { windowModel.closeSidebarPanel() }
        }
    }

    /// Whether the window's focus is in the panel's view.
    static func panelHasFocus(_ panelView: NSView, in window: NSWindow?) -> Bool {
        guard let window, panelView.window === window, let focused = window.firstResponder as? NSView else { return false }
        return focused.isDescendant(of: panelView)
    }
}

/// Hosts a plugin panel's view controller in `SidebarPluginPanelContent`.
private struct SidebarPluginPanelController: NSViewControllerRepresentable {
    let controller: NSViewController

    func makeNSViewController(context: Context) -> NSViewController { controller }
    func updateNSViewController(_ controller: NSViewController, context: Context) {}
}

/// Measures the space header while it offers the first favorite. An existing grid opens a gap instead (`FavoritesGridView`).
private struct FavoriteDropArea: ViewModifier {
    let spaceID: UUID
    let viewport: CGRect
    @EnvironmentObject private var sidebarDrag: SidebarDragState

    func body(content: Content) -> some View {
        content
            .overlay {
                if sidebarDrag.targetFavoriteSpaceID == spaceID {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(ArchColor.dropTargetEdge, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .background(GeometryReader { proxy in
                let visible = viewport.intersection(proxy.frame(in: .named(BrowserWindowView.coordinateSpace)))
                Color.clear.preference(key: FavoriteBarFramesKey.self, value: visible.isEmpty ? [:] : [spaceID: visible])
            })
    }
}

/// Shows a space's header and pinned tabs below the Persona's favorites, and below the divider the remaining tabs and the new tab row, which scroll on their own. A long pinned list scrolls in its own area, at most `pinnedAreaMaxShare` of the tab lists' height after the favorites, fixed rows, and divider. Each of the two lists starts with its folders, each followed, unless collapsed, by its own folders and then its tabs, indented by level (`FolderTree.rows(in:pinned:showingInCollapsedFolders:)`).
struct SpaceTabsView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let space: Space
    let pageHeight: CGFloat
    @EnvironmentObject private var sidebarDrag: SidebarDragState
    /// Set during a row's drag gesture. Resets automatically if the gesture is cancelled, such as when its row disappears.
    @GestureState private var isDragGestureActive = false
    /// Each tab and folder row's frame in the window, in the pinned area and in the open area with the New Tab row, used to find the row under the pointer and the dropped tab's destination.
    @State private var pinnedFrames: [UUID: CGRect] = [:]
    @State private var openFrames: [UUID: CGRect] = [:]
    @State private var audioButtonFrames: [UUID: CGRect] = [:]
    /// Each row's own height, without the spacing below it, which a folder's disclosure moves its rows by.
    @State private var rowHeights: [UUID: CGFloat] = [:]
    /// The folders' collapsed states as last drawn, which say which folder opened or collapsed last.
    @State private var disclosure = DisclosureRecord()
    /// Counts the updates that start or end a disclosure's motion.
    @State private var disclosureUpdates = 0
    /// Empty folders' child rows take tab drops without enlarging the draggable folder headers.
    @State private var pinnedEmptyFolderFrames: [UUID: CGRect] = [:]
    @State private var openEmptyFolderFrames: [UUID: CGRect] = [:]
    /// The divider's frame in the window, which ends the pinned list.
    @State private var dividerFrame = CGRect.zero
    /// The page's frame in the window, and the visible parts of the pinned and open areas in it. Rows scrolled out of sight lie outside their area.
    @State private var pageFrame = CGRect.zero
    @State private var pinnedAreaFrame = CGRect.zero
    @State private var openAreaFrame = CGRect.zero
    /// Each area's content in its scroll view's visible area, which tells how much is hidden above and below.
    @State private var pinnedContentFrame = CGRect.zero
    @State private var openContentFrame = CGRect.zero
    /// While the pages move, the frames above change in every frame without any use, since a drag starts only on a page at rest. They wait here, where a change draws nothing, and take their places in the state once the pages rest.
    @Environment(\.isSpacePageMoving) private var isPageMoving
    @State private var movingFrames = MovingFrames()
    private final class MovingFrames {
        var pinned: [UUID: CGRect]?, open: [UUID: CGRect]?, audioButtons: [UUID: CGRect]?
        var pinnedEmptyFolders: [UUID: CGRect]?, openEmptyFolders: [UUID: CGRect]?
        var divider: CGRect?, page: CGRect?, pinnedArea: CGRect?, openArea: CGRect?
    }
    private enum RowDestination: Equatable {
        case tab(SidebarTabSlot)
        case sourceFolder
        case folder(FolderTree.DropTarget)
        case originalFolder
    }
    @State private var rowDelay = SidebarHoverDelay<RowDestination>()
    @State private var favoriteTargetDelay = SidebarHoverDelay<UUID>()
    @State private var spaceTargetDelay = SidebarHoverDelay<UUID>()
    @State private var folderTargetDelay = SidebarHoverDelay<UUID>()
    @State private var splitTargetDelay = SidebarHoverDelay<SplitDrop>()
    @State private var tabReorder = SidebarReorderHover()
    @State private var tabSlot: SidebarTabSlot?
    /// The dragged folder's slot in its space's other list. The folder and its contents move there only on release, pinning or unpinning its contents. Nil while the slot is in the folder's own list, where it moves at once.
    @State private var folderSlot: FolderTree.DropTarget?
    /// Lifting a row keeps the original layout until the pointer reaches another slot.
    @State private var hasMovedSlot = false
    /// Whether the dragged row started in the pinned area, where its own view stays for the gesture's life.
    @State private var dragStartedPinned = false
    /// The dragged row's height as the drag started, which its slot keeps.
    @State private var draggedRowHeight: CGFloat = 0
    private static let pinnedScrollSpace = "SpaceTabsPinnedScroll"
    private static let openScrollSpace = "SpaceTabsOpenScroll"
    /// Identifies this list as the owner of a drag it started, since each space and the floating card has its own list.
    @State private var dragOwner = UUID()
    /// The height of the rows a folder dragged from this list hides, measured as the drag starts.
    @State private var hiddenRowsHeight: CGFloat = 0
    /// The pointer of the last move of a row's drag that this list started, in the window.
    @State private var dragPoint: CGPoint?
    /// Set once that drag may scroll the pinned or the open area from a band (`DragAutoScroll.arms(from:at:in:)`).
    @State private var pinnedAutoScrollArmed = false
    @State private var openAutoScrollArmed = false
    /// Set when an area scrolls under the pointer during a drag, until the rows report their new frames.
    @State private var scrolledUnderPointer = false

    /// How far a folder's folders and tabs sit in from its row.
    private static let folderIndent: CGFloat = 12
    /// The space below each tab, folder, and New Tab row, and below the divider.
    static let rowSpacing: CGFloat = 2
    /// Shared by folder disclosure, child transitions, and the layout around them.
    static let folderMotion = Animation.spring(response: 0.28, dampingFraction: 0.9)
    /// The room between the space's header and its first row matches the sidebar's section spacing.
    static let headerBottomSpacing: CGFloat = SidebarView.rowSpacing
    /// The divider's height between the pinned and open tabs.
    static let dividerHeight: CGFloat = 14
    /// The space above the divider while the pinned list has no rows, a row's height, which says that a tab dragged there is pinned; it stays through the drag of a space's first pin.
    static let emptyPinnedEndHeight: CGFloat = 36
    /// The largest share of the tab lists' remaining height that the pinned area takes; a longer pinned list scrolls within it.
    static let pinnedAreaMaxShare: CGFloat = 0.5
    /// The frame key for the New Tab row that ends the open list.
    private static let openListEndID = UUID()

    /// A row of the pinned or open area: a tab's or folder's, or the slot of the dragged row, where it lands on release.
    private enum Item: Identifiable {
        case row(FolderTree.Row)
        case slot

        var id: String {
            switch self {
            case .row(let row): return row.id.uuidString
            case .slot: return "slot"
            }
        }

        var depth: Int {
            if case .row(let row) = self { return row.depth }
            return 0
        }
    }

    /// Drag operations retain their timing; folder changes use the shared disclosure spring.
    private var rowMotion: Animation? {
        if sidebarDrag.item?.isRow == true {
            return sidebarDrag.folderID == nil ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.15)
        }
        return sidebarDrag.item == nil ? Self.folderMotion : nil
    }

    /// The dragged row whose slot has moved, until release.
    private var draggedRowID: UUID? {
        guard hasMovedSlot, sidebarDrag.owner == dragOwner, !sidebarDrag.isSettling, sidebarDrag.item?.isRow == true else { return nil }
        return sidebarDrag.item?.id
    }

    /// An empty pinned area and the divider both accept the first row.
    private var pinnedListEndFrame: CGRect {
        areaItems.pinnedIsEmpty ? pinnedAreaFrame.union(dividerFrame) : dividerFrame
    }

    /// The pinned and open areas' items, and whether the pinned list shows no rows. A dragged tab shows its slot where it would land (`SidebarTabSlot.project`), and a dragged folder where it is, or where it lands in the other list (`folderSlot`); the dragged row's own view stays, collapsed, in the area where its drag started, since a row moved into another area's list would be a new view and end the drag.
    private var areaItems: (pinned: [Item], open: [Item], pinnedIsEmpty: Bool, emptyFolders: Set<UUID>, usesEmptyPinTarget: Bool) {
        var tree = session.folderTree
        if sidebarDrag.owner == dragOwner, !sidebarDrag.isSettling, let folderSlot, let id = sidebarDrag.folderID {
            tree = tree.previewingMove(of: id, to: folderSlot)
        }
        var pinned = listRows(pinned: true, in: tree)
        var open = listRows(pinned: false, in: tree)
        if let drop = favoriteTabDrop {
            var pinnedItems = pinned.map(Item.row), openItems = open.map(Item.row)
            if let index = drop.slot.insertionIndex(in: drop.slot.pinned ? pinned : open) {
                if drop.slot.pinned { pinnedItems.insert(.slot, at: index) } else { openItems.insert(.slot, at: index) }
            }
            let emptyFolders = FolderTree.emptyFolderIDs(in: pinned).union(FolderTree.emptyFolderIDs(in: open))
            return (pinnedItems, openItems, pinnedItems.isEmpty, emptyFolders, drop.slot.pinned && pinned.isEmpty)
        }
        if sidebarDrag.owner == dragOwner, !sidebarDrag.isSettling, let tabSlot, let id = sidebarDrag.tabID,
           let tab = session.tabs.first(where: { $0.id == id && $0.spaceID == space.id && $0.isListedInSidebar }) {
            tabSlot.project(tab, pinnedRows: &pinned, openRows: &open)
        }
        let hiddenFolder = draggedRowID == sidebarDrag.folderID ? draggedRowID : nil
        let emptyFolders = FolderTree.emptyFolderIDs(in: pinned, hidingContentsOf: hiddenFolder)
            .union(FolderTree.emptyFolderIDs(in: open, hidingContentsOf: hiddenFolder))
        guard let draggedID = draggedRowID, let dragged = (pinned + open).first(where: { $0.id == draggedID }) else {
            return (pinned.map(Item.row), open.map(Item.row), pinned.isEmpty, emptyFolders, false)
        }
        let usesEmptyPinTarget = pinned.count == 1 && pinned.first?.id == draggedID
            && session.folderTree.rows(in: space.id, pinned: true).isEmpty
        var pinnedItems = pinned.map { $0.id == draggedID ? Item.slot : .row($0) }
        var openItems = open.map { $0.id == draggedID ? Item.slot : .row($0) }
        if dragStartedPinned { pinnedItems.append(.row(dragged)) } else { openItems.append(.row(dragged)) }
        return (pinnedItems, openItems, pinned.isEmpty, emptyFolders, usesEmptyPinTarget)
    }

    /// The pinned or open list's rows. A collapsed folder still shows its selected tab, and its dragged tab until release, so that the drag keeps its row. A dragged folder shows its row alone until release.
    private func listRows(pinned: Bool, in tree: FolderTree) -> [FolderTree.Row] {
        let isDragging = sidebarDrag.owner == dragOwner && !sidebarDrag.isSettling
        return tree.rows(in: space.id, pinned: pinned, hidingContentsOf: hasMovedSlot && isDragging ? sidebarDrag.folderID : nil) { $0.id == windowModel.selectedTabID || ($0.id == sidebarDrag.tabID && isDragging) }
    }

    private var hasFavorites: Bool { !session.favorites(in: space.resolvedPersonaID).isEmpty }

    private var offersFirstFavorite: Bool {
        guard windowModel.currentSpaceID == space.id, !hasFavorites,
              let id = sidebarDrag.tabID, let tab = session.tabs.first(where: { $0.id == id }) else { return false }
        return tab.spaceID == space.id && tab.agentOwnerID == nil && session.canAddFavorite(tab)
    }

    /// Every row's frame in the window, in either area.
    private var rowFrames: [UUID: CGRect] {
        pinnedFrames.merging(openFrames) { $1 }
    }

    /// The frames of the rows the pointer can reach at `point` (`SidebarTabSlot.reachableFrames`).
    private func reachableFrames(at point: CGPoint) -> [UUID: CGRect] {
        SidebarTabSlot.reachableFrames(at: point, pinnedArea: pinnedAreaFrame, pinnedFrames: pinnedFrames, openArea: openAreaFrame, openFrames: openFrames, slotOf: sidebarDrag.item?.id)
    }

    private func reachableEmptyFolderFrames(at point: CGPoint) -> [UUID: CGRect] {
        SidebarTabSlot.reachableFrames(at: point, pinnedArea: pinnedAreaFrame, pinnedFrames: pinnedEmptyFolderFrames,
                                       openArea: openAreaFrame, openFrames: openEmptyFolderFrames, slotOf: nil)
    }

    /// The pinned area, the divider, and the open area: where a dragged row's pointer moves it among the rows.
    private var tabsFrame: CGRect {
        pinnedAreaFrame.union(dividerFrame).union(openAreaFrame)
    }

    private var favoriteTabDrop: SidebarDragState.FavoriteTabDrop? {
        guard !sidebarDrag.isSettling, windowModel.currentSpaceID == space.id,
              let drop = sidebarDrag.favoriteTabDrop, drop.spaceID == space.id else { return nil }
        return drop
    }

    private var favoriteTabTarget: SidebarDragState.FavoriteTabTarget? {
        guard windowModel.currentSpaceID == space.id, windowModel.sidebarPanel?.spaceID != space.id else { return nil }
        return .init(pinnedArea: pinnedAreaFrame, pinnedFrames: pinnedFrames, openArea: openAreaFrame,
                     openFrames: openFrames, divider: pinnedListEndFrame, newTabID: Self.openListEndID)
    }

    /// The pinned area's height: its content's, up to its share of the room below the fixed rows and divider.
    private var pinnedAreaHeight: CGFloat {
        let fixedHeight = max(0, pinnedAreaFrame.minY - pageFrame.minY)
        let available = max(0, pageHeight - fixedHeight - Self.dividerHeight - Self.rowSpacing)
        return min(max(Self.emptyPinnedEndHeight + Self.rowSpacing, pinnedContentFrame.height), available * Self.pinnedAreaMaxShare)
    }

    /// The plugins' items, the connected agents, and the header, which stay in place above the tabs.
    private var fixedRows: some View {
        VStack(alignment: .leading, spacing: SidebarView.rowSpacing) {
            if windowModel.sidebarPanel?.spaceID != space.id {
                if let plugins = windowModel.currentSpaceID == space.id ? windowModel.plugins : session.loadedPlugins(in: space.resolvedPersonaID) {
                    PluginSidebarItemsView(plugins: plugins, spaceID: space.id)
                }
                if let agents = session.agents { ConnectedAgentRows(agents: agents) }
                header
            }
        }
        .padding(.horizontal, SidebarView.inset)
    }

    /// The space's header, at its own height. While a tab of a space without favorites is dragged, it shows where to drop the tab to make the first favorite.
    private var header: some View {
        SpaceHeaderView(session: session, space: space)
            .padding(.leading, 10)
            .padding(.trailing, 4)
            .opacity(offersFirstFavorite ? 0 : 1)
            .overlay {
                if offersFirstFavorite {
                    Label(localized("Add to Pinned Tabs"), systemImage: "star")
                        .font(.callout)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(RoundedRectangle(cornerRadius: 9).strokeBorder(ArchColor.slotEdge(isTarget: true), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        .modifier(FavoriteDropArea(spaceID: space.id, viewport: pageFrame))
                        .allowsHitTesting(false)
                }
            }
            .padding(.bottom, Self.headerBottomSpacing)
    }

    /// An area's row as drawn, and how it moves if the folder that just opened or collapsed brings it in or takes it out.
    private struct DrawnItem: Identifiable {
        let item: Item
        /// A row of the folder that just collapsed, which leaves with the folder's motion once it starts.
        var isLeaving = false
        var reveal: DisclosureReveal.Placement?
        var id: String { item.id }
    }

    /// The space's collapsed folders.
    private var collapsedFolderIDs: Set<UUID> {
        Set(session.folders.filter { $0.spaceID == space.id && $0.isCollapsed }.map(\.id))
    }

    /// An area's rows as drawn. The rows a folder's disclosure brings in or takes out move as one block at their own heights, out from under the folder's row and back under it, as the rows below make room or close the gap (`DisclosureReveal`), instead of fading at full height in place while the rows below pass over them. A folder that just collapsed keeps its rows for one update, so that they leave with the block's placement once its motion starts (`startClosing`).
    private func drawnItems(_ items: [Item], pinned: Bool) -> [DrawnItem] {
        _ = disclosureUpdates
        let tree = session.folderTree, collapsed = collapsedFolderIDs
        disclosure.record(collapsed, parents: { tree.folder($0)?.parentID })
        guard sidebarDrag.item == nil, favoriteTabDrop == nil else { return items.map { DrawnItem(item: $0) } }
        func ancestors(of row: FolderTree.Row) -> [UUID] {
            var ids: [UUID] = [], id: UUID?
            switch row {
            case .folder(let folder, _): id = folder.parentID
            case .tab(let tab, _): id = tab.folderID
            }
            while let current = id { ids.append(current); id = tree.folder(current)?.parentID }
            return ids
        }
        /// Whether a row inside `folderID` shows while that folder is expanded: no folder between them is collapsed.
        func opens(_ row: FolderTree.Row, in folderID: UUID) -> Bool {
            let chain = ancestors(of: row)
            guard let index = chain.firstIndex(of: folderID) else { return false }
            return !chain[..<index].contains(where: collapsed.contains)
        }
        let closing = disclosure.closing.flatMap { collapsed.contains($0) ? $0 : nil }
        let opened = disclosure.opened.flatMap { collapsed.contains($0) ? nil : $0 }
        var drawn = items.map { DrawnItem(item: $0) }
        if let closing {
            let shown = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            drawn = []
            for row in tree.rows(in: space.id, pinned: pinned, includingCollapsed: true) {
                if let item = shown[row.id.uuidString] {
                    drawn.append(DrawnItem(item: item))
                } else if opens(row, in: closing) {
                    drawn.append(DrawnItem(item: .row(row), isLeaving: true))
                }
            }
            let drawnIDs = Set(drawn.map(\.id))
            // Every item is drawn even if the full outline lacks it.
            drawn += items.filter { !drawnIDs.contains($0.id) }.map { DrawnItem(item: $0) }
        }
        for folderID in [closing, opened].compactMap({ $0 }) {
            guard let index = drawn.firstIndex(where: { $0.id == folderID.uuidString }) else { continue }
            let depth = drawn[index].item.depth
            // Within the folder, the rows it brings in or takes out form blocks, each below the folder's row or below a row that stays while it is collapsed, such as the selected tab.
            var block: [Int] = [], end = index + 1
            func placeBlock() {
                let heights = block.map { rowHeight(of: drawn[$0]) }
                let total = heights.reduce(0, +)
                var top: CGFloat = 0
                for (position, rowIndex) in block.enumerated() {
                    drawn[rowIndex].reveal = .init(top: top, blockHeight: total)
                    top += heights[position]
                }
                block = []
            }
            while end < drawn.count, drawn[end].item.depth > depth {
                if folderID == closing ? !drawn[end].isLeaving : stays(drawn[end]) { placeBlock() } else { block.append(end) }
                end += 1
            }
            placeBlock()
        }
        return drawn
    }

    /// Takes out the rows the folder that just collapsed kept, with the folder's motion, now that they carry the block's placement; the rows the folder that just opened brought in stop carrying theirs once the motion has settled.
    private func startClosing() {
        let generation = disclosure.generation
        DispatchQueue.main.async {
            guard disclosure.closing != nil else { return }
            withAnimation(sidebarDrag.item == nil ? Self.folderMotion : nil) {
                disclosure.endClosing()
                disclosureUpdates &+= 1
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { if disclosure.settle(generation) { disclosureUpdates &+= 1 } }
    }

    /// Whether a row stays when its folder collapses: the selected tab.
    private func stays(_ drawn: DrawnItem) -> Bool {
        if case .row(.tab(let tab, _)) = drawn.item { return tab.id == windowModel.selectedTabID }
        return false
    }

    /// A row's height and the spacing below it.
    private func rowHeight(of drawn: DrawnItem) -> CGFloat {
        guard case .row(let row) = drawn.item else { return 0 }
        return (rowHeights[row.id] ?? 36) + Self.rowSpacing
    }

    /// The rows of the pinned or open area.
    @ViewBuilder private func rows(_ items: [Item], pinned: Bool, emptyFolders: Set<UUID>) -> some View {
        ForEach(drawnItems(items, pinned: pinned)) { drawn in
            Group {
                switch drawn.item {
                case .row(.folder(let folder, let depth)):
                    row(for: folder, collapsed: folder.id == draggedRowID, isEmpty: emptyFolders.contains(folder.id), measured: true)
                        .padding(.leading, CGFloat(depth) * Self.folderIndent)
                case .row(.tab(let tab, let depth)):
                    row(for: tab, collapsed: tab.id == draggedRowID, measured: true)
                        .padding(.leading, CGFloat(depth) * Self.folderIndent)
                case .slot:
                    DraggedSlot(height: favoriteTabDrop == nil ? draggedRowHeight : 36, isLifted: sidebarDrag.isLifted)
                        .background(frameReader(for: sidebarDrag.item?.id ?? UUID()))
                        .padding(.bottom, Self.rowSpacing)
                }
            }
            .allowsHitTesting(!drawn.isLeaving)
            // UUIDs stay with folder children as they move; a drag changes their layout, not their visibility.
            .transition(drawn.reveal.map(Self.disclosureTransition) ?? transition(for: drawn.item))
        }
    }

    /// A list area's content: its rows, and the New Tab row after the open ones. While a dragged folder hides its rows, the area it started in keeps their height below its end, so that an area scrolled to its end does not scroll back and move other rows under the pointer.
    private func areaContent(_ items: [Item], pinned: Bool, emptyFolders: Set<UUID>, showsPinTarget: Bool, pinTargetIsSlot: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            rows(items, pinned: pinned, emptyFolders: emptyFolders)
            if pinned {
                if showsPinTarget && !pinTargetIsSlot {
                    Color.clear.frame(height: Self.emptyPinnedEndHeight + Self.rowSpacing)
                }
                RemoteTabsFolders(session: session, space: space)
            } else {
                NewTabButton(action: { windowModel.showCommandPalette(.newTab, from: .sidebar) })
                    .background(frameReader(for: Self.openListEndID))
                    .padding(.bottom, Self.rowSpacing)
            }
        }
        .frame(maxWidth: .infinity, minHeight: pinned ? Self.emptyPinnedEndHeight + Self.rowSpacing : 0, alignment: .top)
        .background(alignment: .top) {
            if pinned {
                emptyPinTarget(isSlot: pinTargetIsSlot)
                    .opacity(showsPinTarget ? 1 : 0)
                    .transaction { $0.animation = nil }
            }
        }
        // The selected child keeps its identity while a collapsing ancestor changes its position and indentation.
        .animation(rowMotion, value: items.map(\.id))
        .animation(rowMotion, value: items.map(\.depth))
        // Selection can remove the only visible child of a collapsed folder, including through menus or shortcuts.
        .animation(rowMotion, value: windowModel.selectedTabID)
        .padding(.bottom, keptHeight(pinned: pinned))
        // The scroll view clips at its edges. Keeping the margin inside it leaves room for the selected row's shadow.
        .padding(.horizontal, SidebarView.inset)
        .background(GeometryReader { proxy in
            let frame = proxy.frame(in: .named(pinned ? Self.pinnedScrollSpace : Self.openScrollSpace))
            Color.clear
                .onAppear { setContentFrame(frame, pinned: pinned) }
                .onChange(of: frame) { setContentFrame($1, pinned: pinned) }
        })
        // A lifted row held near an area's top or bottom scrolls it, down to the end of its rows, and the drop targets follow the rows that this scroll or a mouse's wheel moves under the pointer.
        .background(DragAutoScroller(point: rowDragPoint, scrolls: pinned ? pinnedAutoScrollArmed : openAutoScrollArmed, visible: pinned ? pinnedAreaFrame : openAreaFrame,
                                     limit: scrollLimit(pinned: pinned), onScroll: listScrolled(by:))
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true))
    }

    /// Puts the frames that changed while the pages moved into the state, once they rest.
    private func placeMovingFrames() {
        let moved = movingFrames
        movingFrames = MovingFrames()
        if let frames = moved.pinned { pinnedFrames = frames }
        if let frames = moved.open { openFrames = frames }
        if let frames = moved.audioButtons { audioButtonFrames = frames }
        if let frames = moved.pinnedEmptyFolders { pinnedEmptyFolderFrames = frames }
        if let frames = moved.openEmptyFolders { openEmptyFolderFrames = frames }
        if let frame = moved.divider { dividerFrame = frame }
        if let frame = moved.page { pageFrame = frame }
        if let frame = moved.pinnedArea { pinnedAreaFrame = frame }
        if let frame = moved.openArea { openAreaFrame = frame }
    }

    private func setContentFrame(_ frame: CGRect, pinned: Bool) {
        if pinned { pinnedContentFrame = frame } else { openContentFrame = frame }
    }

    /// The offset that shows an area's end, without the height a dragged folder's hidden rows keep.
    private func scrollLimit(pinned: Bool) -> CGFloat {
        let content = pinned ? pinnedContentFrame : openContentFrame, area = pinned ? pinnedAreaFrame : openAreaFrame
        return max(0, content.height - keptHeight(pinned: pinned) - area.height)
    }

    /// A list area in its own scroll view, whose rows fade out at each end only while rows are hidden past it.
    private func area(_ items: [Item], pinned: Bool, emptyFolders: Set<UUID>, showsPinTarget: Bool = false, pinTargetIsSlot: Bool = false) -> some View {
        let content = pinned ? pinnedContentFrame : openContentFrame, visible = pinned ? pinnedAreaFrame : openAreaFrame
        return ScrollView {
            areaContent(items, pinned: pinned, emptyFolders: emptyFolders, showsPinTarget: showsPinTarget, pinTargetIsSlot: pinTargetIsSlot)
                .onPreferenceChange(RowHeightsKey.self) { heights in
                    let changed = heights.filter { rowHeights[$0.key] != $0.value }
                    if !changed.isEmpty { rowHeights.merge(changed) { $1 } }
                }
                .onPreferenceChange(EmptyFolderFramesKey.self) { frames in
                    if isPageMoving {
                        if pinned { movingFrames.pinnedEmptyFolders = frames } else { movingFrames.openEmptyFolders = frames }
                    } else if pinned { pinnedEmptyFolderFrames = frames } else { openEmptyFolderFrames = frames }
                }
                .onPreferenceChange(TabRowFramesKey.self) { frames in
                    if isPageMoving {
                        if pinned { movingFrames.pinned = frames } else { movingFrames.open = frames }
                        return
                    }
                    if pinned { pinnedFrames = frames } else { openFrames = frames }
                    if sidebarDrag.isSettling { DispatchQueue.main.async { settleFolderDropIfReady() } }
                    guard scrolledUnderPointer else { return }
                    scrolledUnderPointer = false
                    // After the update that reported the frames, since a new slot moves the rows again.
                    DispatchQueue.main.async { updateDropTargetsAfterScroll() }
                }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .coordinateSpace(name: pinned ? Self.pinnedScrollSpace : Self.openScrollSpace)
        .mask(ScrollEdgeFade(hiddenAbove: -content.minY, hiddenBelow: content.maxY - visible.height))
        .background(GeometryReader { proxy in
            let frame = proxy.frame(in: .named(BrowserWindowView.coordinateSpace))
            Color.clear
                .onAppear { if pinned { pinnedAreaFrame = frame } else { openAreaFrame = frame } }
                .onChange(of: frame) { _, frame in
                    if isPageMoving {
                        if pinned { movingFrames.pinnedArea = frame } else { movingFrames.openArea = frame }
                        return
                    }
                    if pinned { pinnedAreaFrame = frame } else { openAreaFrame = frame }
                    if sidebarDrag.isSettling { DispatchQueue.main.async { settleFolderDropIfReady() } }
                }
        })
    }

    /// A folder move can resize the pinned area and shift the open area in a second layout pass.
    private func settleFolderDropIfReady() {
        guard sidebarDrag.owner == dragOwner, sidebarDrag.isSettling,
              abs(pinnedAreaFrame.height - pinnedAreaHeight) < 1 else { return }
        sidebarDrag.settleFolderDrop(in: pinnedFrames, pinned: true, within: pinnedAreaFrame, ownedBy: dragOwner)
        sidebarDrag.settleFolderDrop(in: openFrames, pinned: false, within: openAreaFrame, ownedBy: dragOwner)
    }

    /// A permanent backing under the pinned rows. Revealing it never changes the area's height.
    private func emptyPinTarget(isSlot: Bool) -> some View {
        Label(localized(isSlot ? "Add to Favorite Tabs" : "Drag Tabs Here to Favorite"), systemImage: "pin")
            .font(.caption)
            .foregroundStyle(isSlot ? .secondary : .tertiary)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: Self.emptyPinnedEndHeight)
            .background(RoundedRectangle(cornerRadius: 9).strokeBorder(ArchColor.slotEdge(isTarget: isSlot), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    /// The divider keeps its own height whether the pinned area holds rows or its empty target.
    private var divider: some View {
        Divider().padding(.horizontal, 10)
            .frame(height: Self.dividerHeight)
            .padding(.horizontal, SidebarView.inset)
            .background(GeometryReader { proxy in
                let frame = proxy.frame(in: .named(BrowserWindowView.coordinateSpace))
                Color.clear
                    .onAppear { dividerFrame = frame }
                    .onChange(of: frame) { if isPageMoving { movingFrames.divider = $1 } else { dividerFrame = $1 } }
            })
            .padding(.bottom, Self.rowSpacing)
            .accessibilityHidden(true)
    }

    /// While a dragged folder hides its rows, the area its drag started in keeps their height.
    private func keptHeight(pinned: Bool) -> CGFloat {
        hasMovedSlot && sidebarDrag.folderID != nil && !sidebarDrag.isSettling && sidebarDrag.owner == dragOwner && dragStartedPinned == pinned ? hiddenRowsHeight : 0
    }

    /// The pointer of a lifted tab or folder row that this list's current page drags, under which the areas' scrolls move the rows, and which scrolls an area near its top or bottom once armed. A favorite's or space symbol's drag does neither.
    private var rowDragPoint: CGPoint? {
        guard windowModel.currentSpaceID == space.id, sidebarDrag.owner == dragOwner, sidebarDrag.item?.isRow == true,
              sidebarDrag.isLifted, !sidebarDrag.isSettling else { return nil }
        return dragPoint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            fixedRows
            if let panel = windowModel.sidebarPanel, panel.spaceID == space.id {
                // The panel takes at least 320 points, and the page scrolls when the sidebar is shorter.
                GeometryReader { proxy in
                    ScrollView {
                        SidebarPluginPanelContent(panel: panel, windowModel: windowModel)
                            .frame(height: max(320, proxy.size.height))
                            .padding(.horizontal, SidebarView.inset)
                    }
                    .scrollIndicators(.never)
                }
            } else {
                let items = areaItems
                VStack(alignment: .leading, spacing: 0) {
                    area(items.pinned, pinned: true, emptyFolders: items.emptyFolders, showsPinTarget: items.pinnedIsEmpty || items.usesEmptyPinTarget, pinTargetIsSlot: items.usesEmptyPinTarget)
                        .frame(height: pinnedAreaHeight)
                    divider
                    area(items.open, pinned: false, emptyFolders: items.emptyFolders)
                        .frame(maxHeight: .infinity)
                }
                // Geometry reports the new content height after disclosure. The animation covers the divider and the open list too, since they are the pinned area's siblings, so they move with it instead of jumping to their new place.
                .animation(sidebarDrag.item == nil ? Self.folderMotion : nil, value: pinnedAreaHeight)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .environment(\.isDraggingTab, sidebarDrag.item?.isRow == true)
        .onChange(of: collapsedFolderIDs) { startClosing() }
        .onPreferenceChange(TabAudioButtonFramesKey.self) { if isPageMoving { movingFrames.audioButtons = $0 } else { audioButtonFrames = $0 } }
        .onChange(of: isPageMoving) { _, moving in if !moving { placeMovingFrames() } }
        // A cancelled gesture never reports its end. Drop the drag once the gesture is gone and nothing is settling.
        .onChange(of: isDragGestureActive) { _, isActive in
            guard !isActive else { return }
            DispatchQueue.main.async {
                if !isDragGestureActive, !sidebarDrag.isSettling { sidebarDrag.end(ownedBy: dragOwner) }
            }
        }
        .background(GeometryReader { proxy in
            let frame = proxy.frame(in: .named(BrowserWindowView.coordinateSpace))
            Color.clear
                .onAppear { pageFrame = frame }
                .onChange(of: frame) { if isPageMoving { movingFrames.page = $1 } else { pageFrame = $1 } }
        })
        .onChange(of: favoriteTabTarget, initial: true) { _, target in sidebarDrag.favoriteTabTargets[space.id] = target }
        // Hiding the sidebar or the card mid-drag removes the list without ending its gesture.
        .onDisappear {
            cancelPendingDestinations()
            sidebarDrag.favoriteTabTargets[space.id] = nil
            sidebarDrag.end(ownedBy: dragOwner)
        }
    }

    /// A closing row fades and shrinks a little in place; a new row fades in.
    private static let rowTransition = AnyTransition.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .scale(scale: 0.96)))

    private static let folderTransition = AnyTransition.offset(y: -8).combined(with: .opacity)

    /// A folder's row coming in as its folder opens or leaving as it collapses: it slides with its block out from under the row above the block, as the rows below make room, or back under it, as they close the gap.
    private static func disclosureTransition(_ placement: DisclosureReveal.Placement) -> AnyTransition {
        .modifier(active: DisclosureReveal(progress: 0, placement: placement), identity: DisclosureReveal(progress: 1, placement: placement))
    }

    private func transition(for item: Item) -> AnyTransition {
        guard sidebarDrag.item?.isRow != true else { return .identity }
        if case .row(let row) = item, row.depth > 0 { return Self.folderTransition }
        return Self.rowTransition
    }

    /// A tab's row. While dragged, it stays collapsed and hidden in the area where its drag started, and its slot shows where it lands.
    private func row(for tab: Tab, collapsed: Bool, measured: Bool = false) -> some View {
        TabRowView(session: session, tab: tab)
            .background { if !collapsed { frameReader(for: tab.id) } }
            .background { if measured { heightReader(for: tab.id) } }
            .modifier(CollapsedWhileDragged(isCollapsed: collapsed, isHidden: sidebarDrag.item?.id == tab.id || sidebarDrag.settlingTabID == tab.id, isLifted: sidebarDrag.isLifted, isSettling: sidebarDrag.isSettling))
            // Dragging in the name field selects text instead.
            .simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(BrowserWindowView.coordinateSpace))
                .updating($isDragGestureActive) { _, isActive, _ in isActive = true }
                .onChanged { dragChanged(tab, $0) }
                .onEnded { value in
                    guard sidebarDrag.owner == dragOwner, dragChanged(tab, value) else {
                        return sidebarDrag.end(ownedBy: dragOwner)
                    }
                    dragEnded()
                }, including: windowModel.renamingTabID == tab.id ? .subviews : .all)
    }

    /// A folder's row. While dragged, it stays collapsed and hidden in the area where its drag started, the rows inside it hide until release, and its slot shows where it is. An agent folder's waiting step shows under its row, outside the row's frame and drag.
    private func row(for folder: TabFolder, collapsed: Bool, isEmpty: Bool, measured: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            TabFolderRowView(session: session, folder: folder)
                .background { if !collapsed { frameReader(for: folder.id) } }
                // Dragging in the name field selects text instead.
                .simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(BrowserWindowView.coordinateSpace))
                    .updating($isDragGestureActive) { _, isActive, _ in isActive = true }
                    .onChanged { dragChanged(folder.id, $0) }
                    .onEnded { value in
                        guard sidebarDrag.owner == dragOwner, dragChanged(folder.id, value) else {
                            return sidebarDrag.end(ownedBy: dragOwner)
                        }
                        dragEnded()
                    }, including: windowModel.renamingFolderID == folder.id ? .subviews : .all)
            if folder.agentSessionID != nil {
                SessionFolderStepLine(session: session, folder: folder)
            }
            Group {
                if isEmpty {
                    EmptyFolderRow(folderID: folder.id)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: EmptyFolderFramesKey.self,
                                                   value: [folder.id: proxy.frame(in: .named(BrowserWindowView.coordinateSpace))])
                        })
                        .padding(.leading, Self.folderIndent)
                        .padding(.top, Self.rowSpacing)
                        .transition(sidebarDrag.item == nil ? Self.folderTransition : .identity)
                }
            }
            .transaction { transaction in
                if sidebarDrag.item != nil {
                    transaction.animation = nil
                    transaction.disablesAnimations = true
                }
            }
        }
        .background { if measured { heightReader(for: folder.id) } }
        .modifier(CollapsedWhileDragged(isCollapsed: collapsed, isHidden: sidebarDrag.item?.id == folder.id, isLifted: sidebarDrag.isLifted, isSettling: sidebarDrag.isSettling))
        // Drag previews change emptiness immediately; disclosure shares the children's motion.
        .animation(sidebarDrag.item == nil ? Self.folderMotion : nil, value: isEmpty)
    }

    /// Reports a row's own height to its area, which places the rows that a folder's disclosure moves.
    private func heightReader(for id: UUID) -> some View {
        GeometryReader { proxy in Color.clear.preference(key: RowHeightsKey.self, value: [id: proxy.size.height]) }
    }

    /// Reports a row's frame in the window to its area, whose own content collects its rows' frames apart from the other area's.
    private func frameReader(for id: UUID) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: TabRowFramesKey.self, value: [id: proxy.frame(in: .named(BrowserWindowView.coordinateSpace))])
        }
    }

    /// Starts the drag of a row, lifting it at its frame, or continues the drag of it that this list started, and moves the lifted row to the pointer. False while another drag or a release is under way.
    private func continueDrag(of item: SidebarDragItem, _ value: DragGesture.Value) -> Bool {
        guard windowModel.currentSpaceID == space.id, !sidebarDrag.isSettling, sidebarDrag.item == nil || (sidebarDrag.item == item && sidebarDrag.owner == dragOwner), let frame = rowFrames[item.id] ?? (sidebarDrag.item == item ? sidebarDrag.frame : nil) else { return false }
        if sidebarDrag.item == nil {
            // An audio control owns the whole pointer sequence, even if the pointer leaves it.
            if case .tab(let id) = item, audioButtonFrames[id]?.contains(value.startLocation) == true { return false }
            cancelPendingDestinations()
            tabReorder = SidebarReorderHover()
            tabSlot = nil
            folderSlot = nil
            hasMovedSlot = false
            dragStartedPinned = pinnedFrames[item.id] != nil
            draggedRowHeight = frame.height
            if case .folder(let id) = item { hiddenRowsHeight = contentsHeight(ofFolder: id, below: frame) }
            scrolledUnderPointer = false
            pinnedAutoScrollArmed = false
            openAutoScrollArmed = false
            sidebarDrag.begin(item, frame: frame, grabbedAt: value.startLocation, owner: dragOwner)
            if case .tab(let id) = item { sidebarDrag.liftedTab = session.tabs.first { $0.id == id } }
            // The row appears without a shadow, which then fades in.
            DispatchQueue.main.async { withAnimation(.easeInOut(duration: SidebarDragState.liftDuration)) { sidebarDrag.isLifted = true } }
        }
        sidebarDrag.move(to: value.location)
        dragPoint = value.location
        if !pinnedAutoScrollArmed, DragAutoScroll.arms(from: value.startLocation, at: value.location, in: pinnedAreaFrame) { pinnedAutoScrollArmed = true }
        if !openAutoScrollArmed, DragAutoScroll.arms(from: value.startLocation, at: value.location, in: openAreaFrame) { openAutoScrollArmed = true }
        return true
    }

    /// An area scrolled `distance` points under the pointer, from a band or by a mouse's wheel (`DragAutoScroller`), toward its bottom for a positive distance. The row whose place the tab's slot took moves with the content, and once the rows report their new frames, the drop targets are found again at the pointer.
    private func listScrolled(by distance: CGFloat) {
        tabReorder.scrolled(by: distance)
        scrolledUnderPointer = true
    }

    /// Finds the drop targets of the row this list drags at the pointer's last position, as a move of the pointer there would, after a scroll moved the rows under it. A release then lands where the slot shows.
    private func updateDropTargetsAfterScroll() {
        guard windowModel.currentSpaceID == space.id, sidebarDrag.owner == dragOwner, !sidebarDrag.isSettling, let point = dragPoint else { return }
        switch sidebarDrag.item {
        case .tab(let id):
            if let tab = session.tabs.first(where: { $0.id == id && $0.spaceID == space.id }) { updateDropTargets(for: tab, at: point) }
        case .folder(let id):
            updateDropTargets(forFolder: id, at: point)
        case .favorite, .space, nil:
            break
        }
    }

    /// The height of the rows that follow a folder's row, from its bottom to the bottom of the last of them: the folder's rows, which its drag hides.
    private func contentsHeight(ofFolder id: UUID, below folderFrame: CGRect) -> CGFloat {
        let tree = session.folderTree
        guard let folder = tree.folder(id) else { return 0 }
        let rows = tree.rows(in: space.id, pinned: folder.isPinned) { $0.id == windowModel.selectedTabID }
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return 0 }
        let frames = rowFrames
        let children = rows[(index + 1)...].prefix { $0.depth > rows[index].depth }
        let bottom = children.compactMap { frames[$0.id]?.maxY }.max() ?? folderFrame.maxY
        let emptyFrames = pinnedEmptyFolderFrames.merging(openEmptyFolderFrames) { $1 }
        let emptyBottom = ([id] + children.map(\.id)).compactMap { emptyFrames[$0]?.maxY }.max() ?? folderFrame.maxY
        return max(0, max(bottom, emptyBottom) - folderFrame.maxY)
    }

    /// The lifted row follows the pointer anywhere in the window. Only a pointer over the visible list moves the tab.
    @discardableResult
    private func dragChanged(_ tab: Tab, _ value: DragGesture.Value) -> Bool {
        guard tab.spaceID == space.id, continueDrag(of: .tab(tab.id), value) else { return false }
        updateDropTargets(for: tab, at: value.location)
        return true
    }

    private func updateDropTargets(for tab: Tab, at point: CGPoint) {
        let favoriteSpace = sidebarDrag.favoriteDestination(for: tab, in: space, at: point, session: session)
        setDropTarget(\.targetFavoriteSpaceID, to: favoriteSpace, delay: favoriteTargetDelay)
        sidebarDrag.updateFavoriteGap(in: favoriteSpace, at: point, adding: true)
        let list = tabsFrame
        let frames = reachableFrames(at: point)
        let tree = session.folderTree
        // Another space's symbol, of any Persona, or another folder's row at any level, under the pointer lights up and takes the tab on release. The rows do not make room for it.
        setDropTarget(\.targetSpaceID, to: sidebarDrag.spaceDestination(forTab: tab, at: point, session: session), delay: spaceTargetDelay)
        let folderDestination = list.contains(point) ? sidebarDrag.folderDestination(for: tab, at: point, in: tree,
                                                                                     rowFrames: frames, emptyFolderFrames: reachableEmptyFolderFrames(at: point)) : nil
        setDropTarget(\.targetFolderID, to: folderDestination, delay: folderTargetDelay)
        // Over the page area beside the list, the pane under the pointer shows where the tab opens in split view.
        setDropTarget(\.splitDrop, to: sidebarDrag.targetSpaceID == nil && point.x > pageFrame.maxX ? sidebarDrag.splitDrop(of: tab, at: point, in: windowModel) : nil, delay: splitTargetDelay)
        // The row under the pointer makes room for the dragged tab, with a light haptic at each new position. A collapsed folder's selected tab does not, since the tab would join the folder and hide on release; the folder's row takes it instead. A row of the tab's own list makes room once the pointer crosses its middle, and a row of the other list, past the divider, as soon as the pointer reaches it, so the tab pins or unpins wherever it enters the other list's rows (`SidebarTabSlot.placement`). The divider ends the pinned list; the New Tab row and the empty space below it end the open list. Between them, where no row takes a pinned tab, it goes before the next open tab outside folders (`SidebarTabSlot.unpinning`).
        guard tabReorder.acceptsRow(at: point, in: list, excluding: sidebarDrag.targetFavoriteSpaceID == space.id ? sidebarDrag.favoriteBarFrames[space.id] : nil) else {
            rowDelay.cancel()
            if tabSlot != nil { tabSlot = nil }
            return
        }
        if let frame = tabSlot?.sourceFolderReturnFrame(for: tab, at: point, emptyFolderFrames: reachableEmptyFolderFrames(at: point)),
           tabReorder.canMove(at: point) {
            confirmRowDestination(.sourceFolder) {
                withAnimation(.easeOut(duration: 0.15)) { tabSlot = nil }
                tabReorder.moved(into: frame)
            }
            return
        }
        // A folder waiting for confirmation already owns this hover, so it cannot also open a row slot.
        guard sidebarDrag.targetSpaceID == nil, folderDestination == nil, tabReorder.canMove(at: point),
              let move = SidebarTabSlot.next(for: tab, at: point, current: tabSlot, in: space.id, tree: tree, rowFrames: frames,
                                             divider: pinnedListEndFrame, newTabRow: frames[Self.openListEndID], list: list),
              move.slot != tabSlot else { rowDelay.cancel(); return }
        confirmRowDestination(.tab(move.slot)) {
            withAnimation(.easeOut(duration: 0.15)) {
                hasMovedSlot = true
                tabSlot = move.slot
            }
            if let frame = move.holding { tabReorder.moved(into: frame) }
        }
    }

    /// The lifted folder row follows the pointer anywhere in the window.
    @discardableResult
    private func dragChanged(_ folderID: UUID, _ value: DragGesture.Value) -> Bool {
        guard continueDrag(of: .folder(folderID), value) else { return false }
        updateDropTargets(forFolder: folderID, at: value.location)
        return true
    }

    /// `FolderTree.dropTarget(for:at:)` decides each place in the pinned and open lists: the rows make room for the folder between them, with a light haptic at each new position, or a folder's row lights up to take it on release. In its own list the folder moves at once; in the other list a slot previews the move (`folderSlot`), and release moves the folder and its contents, pinning or unpinning its tabs. Returning to its own list without a valid destination restores the slot to the folder's place. Another space's symbol, of any Persona that takes the folder, lights up to take it with what it holds. Where the tree refuses a place, nothing moves, and the row returns to its slot on release.
    private func updateDropTargets(forFolder folderID: UUID, at point: CGPoint) {
        setDropTarget(\.targetSpaceID, to: sidebarDrag.spaceDestination(forFolder: folderID, at: point, session: session), delay: spaceTargetDelay)
        let tree = session.folderTree
        let acceptsRow = tabReorder.acceptsRow(at: point, in: tabsFrame, excluding: nil)
        let target = acceptsRow ? dropPosition(at: point, in: tree).flatMap { tree.dropTarget(for: folderID, at: $0) } : nil
        if case .into(let parentID)? = target {
            setDropTarget(\.targetFolderID, to: parentID, delay: folderTargetDelay)
        } else {
            setDropTarget(\.targetFolderID, to: nil, delay: folderTargetDelay)
        }
        guard let target, case .between = target else {
            guard target == nil, folderSlot != nil, let folder = tree.folder(folderID), list(at: point) == folder.isPinned else {
                rowDelay.cancel()
                return
            }
            confirmRowDestination(.originalFolder) {
                withAnimation(.easeInOut(duration: 0.15)) { folderSlot = nil }
            }
            return
        }
        guard target != folderSlot, tabReorder.canMove(at: point) else { rowDelay.cancel(); return }
        let holding = reachableFrames(at: point).first { $0.value.contains(point) }?.value
        confirmRowDestination(.folder(target)) {
            withAnimation(.easeInOut(duration: 0.15)) {
                hasMovedSlot = true
                if session.folderTree.crossesList(folderID, to: target) {
                    folderSlot = target
                } else {
                    folderSlot = nil
                    session.moveFolder(folderID, to: target)
                }
            }
            if let holding { tabReorder.moved(into: holding) }
        }
    }

    private func confirmRowDestination(_ destination: RowDestination, commit: @escaping () -> Void) {
        let item = sidebarDrag.item
        rowDelay.offer(destination) {
            guard sidebarDrag.owner == dragOwner, sidebarDrag.item == item, !sidebarDrag.isSettling else { return }
            commit()
            SidebarHaptics.alignment()
        }
    }

    private func cancelPendingDestinations() {
        rowDelay.cancel()
        favoriteTargetDelay.cancel()
        spaceTargetDelay.cancel()
        folderTargetDelay.cancel()
        splitTargetDelay.cancel()
    }

    /// The list under the pointer: `true` over the pinned area or its ending divider, `false` over the open area.
    private func list(at point: CGPoint) -> Bool? {
        if pinnedAreaFrame.contains(point) || dividerFrame.contains(point) { return true }
        return openAreaFrame.contains(point) ? false : nil
    }

    /// Where a dragged folder's pointer is among the rows: the upper third of a folder's row is above the folder, the rest of it on the folder.
    private func dropPosition(at point: CGPoint, in tree: FolderTree) -> FolderTree.DropPosition? {
        if let pinned = listEnd(at: point) { return .listEnd(spaceID: space.id, pinned: pinned) }
        guard let row = reachableFrames(at: point).first(where: { $0.key != Self.openListEndID && $0.value.contains(point) }) else { return nil }
        guard tree.folder(row.key) != nil else { return .onTab(row.key) }
        return point.y < row.value.minY + row.value.height / 3 ? .aboveFolder(row.key) : .onFolder(row.key)
    }

    /// The list whose end is under the pointer: the divider, or the New Tab row and the open area below it.
    private func listEnd(at point: CGPoint) -> Bool? {
        SidebarTabSlot.listEnd(at: point, divider: pinnedListEndFrame, newTabRow: openFrames[Self.openListEndID], list: tabsFrame)
    }

    /// Highlights a confirmed target; leaving clears it immediately without feedback.
    private func setDropTarget<Target: Equatable>(_ keyPath: ReferenceWritableKeyPath<SidebarDragState, Target?>, to target: Target?, delay: SidebarHoverDelay<Target>) {
        guard sidebarDrag[keyPath: keyPath] != target else { delay.cancel(); return }
        guard let target else {
            delay.cancel()
            withAnimation(.easeInOut(duration: 0.15)) { sidebarDrag[keyPath: keyPath] = target }
            return
        }
        let item = sidebarDrag.item
        delay.offer(target) {
            guard sidebarDrag.owner == dragOwner, sidebarDrag.item == item, !sidebarDrag.isSettling else { return }
            withAnimation(.easeInOut(duration: 0.15)) { sidebarDrag[keyPath: keyPath] = target }
            SidebarHaptics.alignment()
        }
    }

    /// On release, the lifted row returns to its slot, wherever the pointer is, and its shadow fades out before the row reappears in the list, unless a drop target under it takes it. A slot that its area scrolled out of sight takes the row only to the area's edge, where it fades out.
    private func dragEnded() {
        cancelPendingDestinations()
        guard sidebarDrag.owner == dragOwner, windowModel.currentSpaceID == space.id, let item = sidebarDrag.item else { return sidebarDrag.end(ownedBy: dragOwner) }
        // Between the reports of the two areas as the slot moves from one to the other, the lifted row's frame stands in for it.
        let slot = rowFrames[item.id] ?? sidebarDrag.frame
        let slotArea = pinnedFrames[item.id] != nil ? pinnedAreaFrame : openAreaFrame
        if case .tab(let id) = item, !session.tabs.contains(where: { $0.id == id && $0.spaceID == space.id && $0.isListedInSidebar }) {
            return sidebarDrag.end(ownedBy: dragOwner)
        }
        if case .tab(let id) = item, let tab = session.tabs.first(where: { $0.id == id }),
           let target = sidebarDrag.dropFavorite(tab, in: space, session: session) {
            return sidebarDrag.settle(into: target, ownedBy: dragOwner)
        }
        // Over another space's symbol, the tab goes after that space's own tabs, or the folder with what it holds after its folders, and the lifted row shrinks into the symbol. This window shows that space with the dropped tab selected.
        if let spaceID = sidebarDrag.targetSpaceID {
            withAnimation(.easeInOut(duration: 0.15)) {
                if case .folder(let id) = item { session.moveFolder(id, toSpace: spaceID) } else { session.moveTab(item.id, toSpace: spaceID, activating: windowModel) }
            }
            return sidebarDrag.settle(intoSpace: spaceID, ownedBy: dragOwner)
        }
        // Headers and empty child rows share the move. Settle after the committed child reports its frame.
        if let folderID = sidebarDrag.targetFolderID,
           sidebarDrag.drop(intoFolder: folderID, session: session, ownedBy: dragOwner) {
            return
        }
        // Over the page area, a tab opens in split view, and its row returns to its slot.
        if let drop = sidebarDrag.splitDrop, case .tab(let id) = item, let tab = session.tabs.first(where: { $0.id == id }) {
            withAnimation(.easeInOut(duration: 0.15)) { sidebarDrag.splitDrop = nil }
            windowModel.openInSplitView(tab, at: drop.index)
        } else if case .tab(let id) = item, let tab = session.tabs.first(where: { $0.id == id }) {
            tabSlot?.commit(tab, in: space, session: session)
        } else if case .folder(let id) = item, let folderSlot {
            // A folder with a slot in the other list moves there with its contents.
            withAnimation(.easeInOut(duration: 0.15)) { session.moveFolder(id, to: folderSlot) }
        }
        sidebarDrag.settle(into: slot, within: slotArea, ownedBy: dragOwner)
    }
}

/// The empty slot a dragged row leaves in the list, at the row's height, which dims while the lifted row shows its shadow.
private struct DraggedSlot: View {
    let height: CGFloat
    let isLifted: Bool
    @Environment(\.spaceTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(ArchColor.placeholderFill(in: colorScheme, isPrivate: theme.isPrivate).opacity(isLifted ? 1 : 0))
            .frame(height: height)
            .accessibilityHidden(true)
    }
}

/// A dragged row's own view, which carries its drag gesture: without height while its slot shows where it lands, then, while the lifted row returns to it, hidden in its place, which dims while the lifted row shows its shadow. Otherwise a row with the rows' spacing below it.
private struct CollapsedWhileDragged: ViewModifier {
    let isCollapsed: Bool
    let isHidden: Bool
    let isLifted: Bool
    let isSettling: Bool
    @Environment(\.spaceTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .frame(height: isCollapsed ? 0 : nil, alignment: .top)
            .clipped()
            .opacity(isHidden ? 0 : 1)
            .transaction { transaction in
                // Measure the hidden destination at full size while neighboring rows make room for it.
                if isHidden && isSettling { transaction.animation = nil }
            }
            .background {
                if isHidden && !isCollapsed {
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ArchColor.placeholderFill(in: colorScheme, isPrivate: theme.isPrivate).opacity(isLifted ? 1 : 0))
                }
            }
            .accessibilityHidden(isCollapsed)
            .padding(.bottom, isCollapsed ? 0 : SpaceTabsView.rowSpacing)
    }
}

/// A row's place in a folder's disclosure, which brings the folder's rows in and takes them out as one block at their own heights: the block slides out from under the row above it as the rows below make room, and back under it as they close the gap, cut only at that row's lower edge.
private struct DisclosureReveal: ViewModifier, Animatable {
    /// The row's distance from the top of its block and the block's height.
    struct Placement {
        var top: CGFloat = 0
        var blockHeight: CGFloat = 0
    }

    /// 1 in place, 0 under the row above the block.
    var progress: CGFloat
    let placement: Placement

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .offset(y: -(1 - progress) * placement.blockHeight)
            .mask(alignment: .top) {
                // Nothing of the block shows above its top, the lower edge of the row above it. In place, the mask leaves room for the selected row's shadow.
                Rectangle()
                    .padding(.horizontal, -24)
                    .padding(.top, progress >= 1 ? -24 : 0)
                    .padding(.bottom, -2000)
                    .offset(y: -placement.top)
            }
    }
}

/// The folders' collapsed states as last drawn, and the outermost folders that opened and collapsed since, until their motion ends (`settle`).
private final class DisclosureRecord {
    private var collapsed: Set<UUID>?
    private(set) var opened: UUID?
    private(set) var closing: UUID?
    private(set) var generation = 0

    func record(_ current: Set<UUID>, parents: (UUID) -> UUID?) {
        defer { collapsed = current }
        guard let previous = collapsed, previous != current else { return }
        func outermost(_ ids: Set<UUID>) -> UUID? {
            ids.first { id in
                var parent = parents(id)
                while let current = parent { if ids.contains(current) { return false }; parent = parents(current) }
                return true
            }
        }
        generation += 1
        if let id = outermost(previous.subtracting(current)) { opened = id; if closing == id { closing = nil } }
        if let id = outermost(current.subtracting(previous)) { closing = id; if opened == id { opened = nil } }
    }

    /// Lets the folder that just collapsed take out its rows.
    func endClosing() { closing = nil }

    /// Ends the disclosures recorded up to `generation`, if none came after; true if it ended any.
    func settle(_ generation: Int) -> Bool {
        guard generation == self.generation, opened != nil || closing != nil else { return false }
        opened = nil
        closing = nil
        return true
    }
}

/// Collects each row's own height by row ID.
private struct RowHeightsKey: PreferenceKey {
    static let defaultValue: [UUID: CGFloat] = [:]

    static func reduce(value: inout [UUID: CGFloat], nextValue: () -> [UUID: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Collects the frames of an area's tab and folder rows in the window, by row ID, which a drag uses to find its drop target.
struct TabRowFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Empty child rows are tab drop targets, separate from the folder headers used to drag and reorder folders.
private struct EmptyFolderFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]

    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The space's symbol and name above its tabs, with a button for the space menu. The symbol sits in the tab rows' 18-point icon column, so the name starts where their titles do. With several Personas, the name follows the space's Persona on one line, as "Work / Research" (Persona rule 7), at one size: the Persona's name in regular secondary text, the slash in tertiary, and the space's name in semibold primary, with the Persona's name truncating first in a narrow sidebar, down to its first 36 points so that it stays recognizable. With one Persona, the space's name stays semibold secondary. Double-clicking the name renames the space in place; the Persona's name is not part of the field.
struct SpaceHeaderView: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let space: Space
    @State private var draftName = ""
    @FocusState private var isNameFocused: Bool
    @Environment(\.spaceTheme) private var theme

    var body: some View {
        nameRow
            // Another space's page takes over the keyboard, so the name in this one is kept.
            .onChange(of: windowModel.currentSpaceID) { _, id in
                if id != space.id, windowModel.renamingSpaceID == space.id { windowModel.renameSpace(space.id, to: draftName) }
            }
    }

    private var nameRow: some View {
        HStack(spacing: 8) {
            Image(systemName: space.symbol)
                .font(.system(size: 12))
                .foregroundStyle(theme.symbolColor(for: space.tint))
                .frame(width: 18)
                .accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if let personaName = session.displayedName(ofPersona: space.resolvedPersonaID) {
                    Text(personaName)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        // Truncating keeps at least the name's first 36 points, or all of a shorter name.
                        .frame(minWidth: min(36, ceil((personaName as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)]).width)), alignment: .leading)
                    // VoiceOver reads the Persona's name and the space's without the slash.
                    Text("/")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                        .accessibilityHidden(true)
                }
                spaceName
            }
            Spacer(minLength: 0)
            Menu {
                SpaceMenuItems(session: session, space: space)
            } label: {
                ArchMenuIcon(symbol: "ellipsis", size: .small)
            }
            .archMenu(size: .small)
            .help(localized("Space Options"))
            .accessibilityLabel(localized("Space Options"))
        }
        .frame(height: 22)
    }

    /// The space's name, or the field that renames it.
    @ViewBuilder private var spaceName: some View {
        if windowModel.renamingSpaceID == space.id {
            // A hidden copy of the name sizes the field, which would otherwise take a share of the row from the Persona's name. So the header keeps its layout when renaming starts, and the Persona's name still truncates first.
            Text(draftName.isEmpty ? localized("Space Name") : draftName)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .hidden()
                .overlay(alignment: .leading) {
                    TextField(localized("Space Name"), text: $draftName)
                        .focused($isNameFocused)
                        .archField(.small, isFocused: isNameFocused, isInline: true, weight: .semibold)
                        .onSubmit { windowModel.renameSpace(space.id, to: draftName) }
                        .onExitCommand { windowModel.renamingSpaceID = nil }
                        .onChange(of: isNameFocused) { _, focused in
                            if !focused, windowModel.renamingSpaceID == space.id { windowModel.renameSpace(space.id, to: draftName) }
                        }
                        .onAppear {
                            draftName = space.name
                            DispatchQueue.main.async { isNameFocused = true }
                        }
                        // Opening the library or hiding the sidebar removes the field without moving focus, so the name is kept here.
                        .onDisappear {
                            if windowModel.renamingSpaceID == space.id { windowModel.renameSpace(space.id, to: draftName) }
                        }
                }
                .layoutPriority(1)
        } else {
            Text(space.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(session.displayedName(ofPersona: space.resolvedPersonaID) == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .lineLimit(1)
                // The space's name keeps its width, so the Persona's name truncates before it.
                .layoutPriority(1)
                .onTapGesture(count: 2) { windowModel.renamingSpaceID = space.id }
        }
    }
}

/// The space menu, shared by the button beside a space's name and the context menu of its symbol at the bottom of the sidebar. Its Persona items act on the space's Persona.
struct SpaceMenuItems: View {
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    /// Observed for the selected tab's state, which this view reads through the window model.
    @EnvironmentObject private var selectedTabChanges: SelectedTabRelay
    let space: Space

    /// The spaces of the space's Persona, among which it moves.
    private var personaSpaces: [Space] { session.spaces(in: space.resolvedPersonaID) }
    private var homeURL: URL? { session.spaces.first { $0.id == space.id }?.homeURL }

    var body: some View {
        Button(localized("Rename Space")) {
            windowModel.switchToSpace(space.id)
            windowModel.renamingSpaceID = space.id
        }
        // Automatic follows the system accent color; the others are the space's own color.
        Picker(localized("Tint"), selection: Binding(get: { space.tint }, set: { session.setTint($0, ofSpace: space.id) })) {
            ForEach([SpaceTint.automatic] + SpaceTint.colors, id: \.self) { tint in
                Text(tint.title).tag(tint)
            }
        }
        Picker(localized("Icon"), selection: Binding(get: { space.symbol }, set: { session.setSymbol($0, ofSpace: space.id) })) {
            ForEach(Space.symbolChoices, id: \.symbol) { choice in
                Label(choice.name, systemImage: choice.symbol).tag(choice.symbol)
            }
        }
        Divider()
        Button(localized("Set Current Page as Home")) { windowModel.setCurrentPageAsHome(ofSpace: space.id) }
            .disabled(!windowModel.canSetCurrentPageAsHome)
        Button(localized("Clear Home")) { session.clearHome(ofSpace: space.id) }
            .disabled(homeURL == nil)
        Divider()
        Button(localized("Move Left")) { session.moveSpace(space.id, by: -1) }
            .disabled(personaSpaces.first?.id == space.id)
        Button(localized("Move Right")) { session.moveSpace(space.id, by: 1) }
            .disabled(personaSpaces.last?.id == space.id)
        Divider()
        Button(localized("New Folder")) { withAnimation(.easeInOut(duration: 0.15)) { windowModel.addFolder(toSpace: space.id) } }
        Button(localized("New Space"), action: windowModel.addSpace)
        Button(localized("Delete Space")) { session.deleteSpace(space.id) }
            .disabled(!session.canDeleteSpace(space.id))
        Button(localized("Merge Space Into\u{2026}")) { windowModel.confirmMergeSpace(space) }
            .disabled(session.spaceMergeTargets(for: space.id).isEmpty)
        Divider()
        Button(localized("New Persona\u{2026}"), action: windowModel.promptForNewPersona)
        Button(localized("Rename Persona\u{2026}")) { windowModel.promptToRenamePersona(space.resolvedPersonaID) }
        Button(localized("Delete Persona\u{2026}")) { windowModel.confirmDeletePersona(ofSpace: space) }
            .disabled(!session.canDeletePersona(space.resolvedPersonaID))
        Button(localized("Merge Persona Into\u{2026}")) { windowModel.confirmMergePersona(ofSpace: space) }
            .disabled(session.personaMergeTargets(for: space.resolvedPersonaID).isEmpty)
        Divider()
        RemoteTabsToggle(session: session)
        PluginMenuSections(plugins: session.plugins(in: space.resolvedPersonaID), location: .spaceMenu) { windowModel.runPluginCommand($0, inSpace: space) }
    }
}

/// The mask of a scrolling list: each end fades out over `length` points, in proportion to how much content is hidden past it, so the list's ends stay crisp at rest and rows slide under softly once scrolled.
struct ScrollEdgeFade: View {
    static let length: CGFloat = 20

    let hiddenAbove: CGFloat
    let hiddenBelow: CGFloat

    /// How strongly an end fades: 0 with nothing hidden past it, 1 once at least `length` points are.
    static func strength(hidden: CGFloat) -> Double {
        Double(min(1, max(0, hidden / length)))
    }

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(1 - Self.strength(hidden: hiddenAbove)), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.length)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(1 - Self.strength(hidden: hiddenBelow))], startPoint: .top, endPoint: .bottom)
                .frame(height: Self.length)
        }
    }
}
