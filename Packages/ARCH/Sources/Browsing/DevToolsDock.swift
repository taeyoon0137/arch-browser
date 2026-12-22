// Developer tools for a window's selected tab dock beside the page or open in their own window.
// Docked tools use a side and size shared by the app's windows. The engine hosts them inside a view, and the page area makes room on that side.
// Undock moves the same view to an app window, preserving the tools' state.
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import Combine
import Controls
import SwiftUI

/// A dock edge for developer tools, or a separate floating window.
public enum DevToolsSide: String, CaseIterable {
    case right, bottom, left
    /// The tools keep a window of their own.
    case floating

    public var title: String {
        switch self {
        case .right: return localized("Dock to Right")
        case .bottom: return localized("Dock to Bottom")
        case .left: return localized("Dock to Left")
        case .floating: return localized("Undock")
        }
    }
}

/// The side and sizes of docked developer tools, which every window's dock shares, saved in `UserDefaults`. The Developer menu sets the side.
public final class DevToolsDockSettings: ObservableObject {
    public static let shared = DevToolsDockSettings(defaults: .standard)

    @Published public var side: DevToolsSide {
        didSet { defaults.set(side.rawValue, forKey: Self.sideKey) }
    }
    /// The tools' width beside the page.
    @Published var width: CGFloat {
        didSet { defaults.set(Double(width), forKey: Self.widthKey) }
    }
    /// The tools' height below the page.
    @Published var height: CGFloat {
        didSet { defaults.set(Double(height), forKey: Self.heightKey) }
    }

    private let defaults: UserDefaults
    private static let sideKey = "ARCHDevToolsSide"
    private static let widthKey = "ARCHDevToolsWidth"
    private static let heightKey = "ARCHDevToolsHeight"

    /// Restores the shared dock side and dimensions from the supplied defaults.
    init(defaults: UserDefaults) {
        self.defaults = defaults
        side = defaults.string(forKey: Self.sideKey).flatMap(DevToolsSide.init(rawValue:)) ?? .right
        width = CGFloat(defaults.object(forKey: Self.widthKey) as? Double ?? 480)
        height = CGFloat(defaults.object(forKey: Self.heightKey) as? Double ?? 320)
    }
}

/// The view of one browser window's selected tab's tools, placed on the shared side (`DevToolsDockSettings`): in the window's page area, or in the tools' own window while they float.
public final class DevToolsDock: ObservableObject {
    /// The selected tab's tools' view while they are open.
    @Published private(set) var view: NSView?

    private let settings: DevToolsDockSettings
    private let undockedWindows: DevToolsUndockedWindows
    private var observers: Set<AnyCancellable> = []
    private weak var devTools: (any EngineDevTools)?
    /// The titles of the tools' tab, which name the tools' window while they float.
    private var titles: AnyPublisher<String, Never> = Empty().eraseToAnyPublisher()

    /// The least width or height of docked tools, and the least content size of their window.
    static let minimumSize: CGFloat = 200
    /// The least width or height that docked tools leave the page beside them.
    static let minimumPageSize: CGFloat = 200

    /// The size docked tools show at in `room`, the page area's length along their side less the page's margins and the margin between the page and the tools: the saved size, or less so that the page keeps `minimumPageSize`, but not below `minimumSize` unless `room` itself is smaller. A size saved in a larger window then fits a smaller one, and a drag cannot push the page or the handle out of the window.
    static func shownSize(_ saved: CGFloat, in room: CGFloat) -> CGFloat {
        max(0, min(room, max(minimumSize, min(saved, room - minimumPageSize))))
    }

    /// Follows shared placement changes and floating tool windows.
    init(settings: DevToolsDockSettings = .shared) {
        self.settings = settings
        self.undockedWindows = .shared
        // A side chosen in any window applies to this one at once. The settings publish a new side before they store it, so the placement takes the side it receives.
        settings.$side.dropFirst().sink { [weak self] side in self?.place(on: side) }.store(in: &observers)
        // Every dock that follows the tools learns that they opened or closed, whichever dock followed them first.
        undockedWindows.viewDidChange.sink { [weak self] devTools in
            guard let self, devTools === self.devTools else { return }
            self.view = devTools.view
            self.place(on: self.settings.side)
        }.store(in: &observers)
    }

    /// Whether the tools paint no surface of their own (`EngineDevTools.showsViewBehind`), so that the window's background shows through them; otherwise they paint the window's surface token.
    var showsWindowBehind: Bool { devTools?.showsViewBehind ?? false }

    /// Whether the strip offers the device preview's toggle: the tools' own toolbar shows none.
    var stripShowsDevicePreviewToggle: Bool { devTools?.showsDevicePreviewToggle != true }

    /// The device preview settings of the tools this dock follows: each tab's tools own theirs, so the strip's toggle acts on the selected tab alone. While the dock follows no tools they are the disabled fallback.
    var devicePreviewSettings: DeviceSimulationSettings { .forTools(devTools) }

    /// The side the page makes room on, or nil while the selected tab's tools are closed or float.
    var dockedSide: DevToolsSide? { view != nil && settings.side != .floating ? settings.side : nil }

    /// Capture placement before asking the engine for its image. The live tools can move or close in another window.
    var stillPlacement: DevToolsStill.Placement? {
        guard let side = dockedSide else { return nil }
        return .init(side: side, size: side == .bottom ? settings.height : settings.width, showsWindowBehind: showsWindowBehind)
    }

    /// Follows the tools of `tab`, the window's selected tab, or none.
    @MainActor func track(_ tab: Tab?) {
        track(tab?.webContents.devTools, titles: tab.map(Self.titles(of:)) ?? Empty().eraseToAnyPublisher())
    }

    /// Follows `devTools`, whose window takes the names that `titles` sends while they float. The docked tools of the tab left behind leave the page area until their tab returns; floating tools keep their window.
    func track(_ devTools: (any EngineDevTools)?, titles: AnyPublisher<String, Never>) {
        guard devTools !== self.devTools else { return }
        self.devTools = devTools
        self.titles = titles
        if let devTools { undockedWindows.follow(devTools) }
        view = devTools?.view
        place(on: settings.side)
    }

    /// Shows the open tools' view in their own window on `.floating`. On another side their window gives the view back, and the page area's dock space takes it.
    private func place(on side: DevToolsSide) {
        guard let devTools, devTools.view != nil else { return }
        if side == .floating {
            undockedWindows.show(devTools, titles: titles)
        } else {
            undockedWindows.dock(devTools)
        }
    }

    /// Docks the tools on `side`, or undocks them for `.floating`, as the Developer menu does: the side applies to every window's tools.
    func choose(_ side: DevToolsSide) {
        let floating = devTools.flatMap { undockedWindows.window(of: $0) != nil ? $0 : nil }
        settings.side = side
        if side != .floating, let floating { undockedWindows.dock(floating) }
    }

    /// Closes the tools this dock follows.
    func closeTools() { devTools?.close() }

    /// The floating tools whose window is `window`, or nil for any other window, such as a browser window. While their window is key, the Developer menu acts on them, whichever tab the active window shows.
    public static func floatingDevTools(in window: NSWindow?) -> (any EngineDevTools)? {
        DevToolsUndockedWindows.shared.devTools(in: window)
    }

    /// Gives floating tools' view back to the page area and closes their window. They show beside their tab's page while a window selects the tab.
    public static func dock(_ devTools: any EngineDevTools) {
        DevToolsUndockedWindows.shared.dock(devTools)
    }

    /// The tab's title as it changes. The tab announces a change before it makes it, so the title is read on the next turn of the run loop.
    @MainActor private static func titles(of tab: Tab) -> AnyPublisher<String, Never> {
        tab.objectWillChange
            .receive(on: DispatchQueue.main)
            .compactMap { [weak tab] _ in tab?.shownTitle }
            .prepend(tab.shownTitle)
            .removeDuplicates()
            .eraseToAnyPublisher()
    }
}

/// The windows of floating developer tools, one for each tools view, and the one listener of each tools object's view changes, which tells every dock. The tools' tab may be selected in no window while they float.
final class DevToolsUndockedWindows: NSObject, NSWindowDelegate {
    static let shared = DevToolsUndockedWindows(frameName: "ARCHDevToolsWindow")

    /// Sends the tools whose view opened or closed.
    let viewDidChange = PassthroughSubject<any EngineDevTools, Never>()
    /// The tools' windows, oldest first.
    private(set) var windows: [DevToolsWindow] = []
    /// Each tools' look for their own window: the window surface of the Space their tab is in, as last given, which shows through tools that paint none, and whether their tab's window is private.
    private let looks = NSMapTable<AnyObject, Look>.weakToStrongObjects()

    /// What a tools' window takes from the browser window of their tab.
    final class Look {
        let surface: NSColor
        /// A private window is dark whatever the system's appearance and has its own control fills, which the tools' window repeats.
        let isPrivate: Bool

        init(surface: NSColor, isPrivate: Bool) {
            self.surface = surface
            self.isPrivate = isPrivate
        }
    }
    /// The name the windows' frame is saved under, or nil to save none.
    private let frameName: String?

    init(frameName: String?) {
        self.frameName = frameName
    }

    /// Listens to the tools from the first time a dock follows them. The dock that shows their tab, other docks that followed them, and their window then all learn of a close.
    func follow(_ devTools: any EngineDevTools) {
        guard devTools.didChangeView == nil else { return }
        devTools.uiDelegate = DevToolsRequests.shared
        DeviceSimulationSettings.forTools(devTools).follow(devTools)
        devTools.didChangeView = { [weak self, weak devTools] in
            guard let self, let devTools else { return }
            // Every pane of the tools' tab reads their view and whether they are open, selected or not, so each learns of an open or a close.
            DeviceSimulationSettings.forTools(devTools).objectWillChange.send()
            // Closed tools take their questions and any device off the page with them, before their window closes.
            if devTools.view == nil {
                DevToolsRequests.shared.end(for: devTools)
                DeviceSimulationSettings.forTools(devTools).toolsDidClose()
            }
            // A window shows only the view it was given, so a closed view closes it.
            if let window = self.window(of: devTools), window.toolsView !== devTools.view { window.close() }
            self.viewDidChange.send(devTools)
        }
    }

    /// The window of the tools while they float.
    func window(of devTools: any EngineDevTools) -> DevToolsWindow? {
        windows.first { $0.devTools === devTools }
    }

    /// The tools that `window` shows while they float, or nil for any other window.
    func devTools(in window: NSWindow?) -> (any EngineDevTools)? {
        windows.first { $0 === window }?.devTools
    }

    /// Keeps `surface` as the background of the tools' window and whether it draws as a private window does, for tools opening now or whose tab's colors changed, and gives both to their window if they float.
    func setSurface(_ surface: NSColor, isPrivate: Bool = false, for devTools: any EngineDevTools) {
        let look = Look(surface: surface, isPrivate: isPrivate)
        looks.setObject(look, forKey: devTools)
        window(of: devTools)?.take(look)
    }

    /// Moves the tools' view into their window, named after their tab, over the surface kept for them. A new window comes forward at the saved frame, cascaded from the last tools window.
    func show(_ devTools: any EngineDevTools, titles: AnyPublisher<String, Never>) {
        guard let view = devTools.view else { return }
        let window = window(of: devTools) ?? makeWindow(for: devTools)
        window.follow(titles)
        if let look = looks.object(forKey: devTools) { window.take(look) }
        let content = window.toolsContainer
        guard view.superview !== content else { return }
        view.frame = content.bounds
        view.autoresizingMask = [.width, .height]
        content.addSubview(view)
        window.toolsView = view
        if !window.isVisible { window.makeKeyAndOrderFront(nil) }
    }

    /// Gives the tools' view back to the page area and closes their window.
    func dock(_ devTools: any EngineDevTools) {
        guard let window = window(of: devTools) else { return }
        if let view = window.toolsView, view.superview === window.toolsContainer { view.removeFromSuperview() }
        window.close()
    }

    /// Creates and positions a floating window for a tools view.
    private func makeWindow(for devTools: any EngineDevTools) -> DevToolsWindow {
        let window = DevToolsWindow(devTools: devTools)
        if !(frameName.map { window.setFrameUsingName($0) } ?? false) { window.center() }
        if let last = windows.last {
            // The first call puts the window on the last one and returns the next cascade point.
            window.cascadeTopLeft(from: window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
        }
        // The saved frame follows the user's moves, not this placement.
        window.delegate = self
        windows.append(window)
        return window
    }

    /// The close button closes the tools. Their window closes once they have.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let devTools = (sender as? DevToolsWindow)?.devTools, devTools.view != nil else { return true }
        devTools.close()
        return false
    }

    /// Saves a tools window's frame and removes it from the floating list.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? DevToolsWindow else { return }
        saveFrame(of: window)
        windows.removeAll { $0 === window }
    }

    func windowDidMove(_ notification: Notification) { saveFrame(of: notification.object as? NSWindow) }
    func windowDidResize(_ notification: Notification) { saveFrame(of: notification.object as? NSWindow) }

    private func saveFrame(of window: NSWindow?) {
        if let frameName { window?.saveFrame(usingName: frameName) }
    }
}

/// The window of one tools view while the tools float. The Window menu lists it under its title. Its title bar is clear, and Arch's strip runs along it as over docked tools: the window's title beside the traffic light buttons, the dock sides at the trailing end, and the quiet line under it, above the tools.
final class DevToolsWindow: NSWindow {
    private(set) weak var devTools: (any EngineDevTools)?
    /// The view the window was given, until the page area takes it back.
    weak var toolsView: NSView?
    /// Where the tools' view goes, under the strip.
    let toolsContainer = NSView()
    private let stripTitle = DevToolsWindowTitle()
    private var titleObserver: AnyCancellable?


    convenience init(devTools: any EngineDevTools) {
        self.init(contentRect: NSRect(x: 0, y: 0, width: 960, height: 640), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        self.devTools = devTools
        title = Self.title(for: nil)
        stripTitle.text = title
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        titlebarSeparatorStyle = .none
        // Only the strip moves the window (`DevToolsWindowDragArea`): the tools' engine view would take a drag inside the tools for a move.
        isMovableByWindowBackground = false
        contentMinSize = NSSize(width: DevToolsDock.minimumSize, height: DevToolsDock.minimumSize)
        layOut()
        placeStripAfterButtons()
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(placeStripAfterButtons), name: name, object: self)
        }
    }

    /// Starts the strip's title past the traffic light buttons, as measured from the zoom button, or at the window's edge in full screen, where they are gone.
    @objc private func placeStripAfterButtons() {
        let buttons = styleMask.contains(.fullScreen) ? nil : standardWindowButton(.zoomButton)
        stripTitle.leading = buttons.map { $0.convert($0.bounds, to: nil).maxX + 12 } ?? 12
    }

    /// The strip along the clear title bar and the tools' container under it.
    private func layOut() {
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
        let stripHeight = DevToolsControlStrip.height + 1
        let strip = DevToolsWindowStrip(title: stripTitle, showsDevicePreviewToggle: devTools?.showsDevicePreviewToggle != true, settings: DeviceSimulationSettings.forTools(devTools), dock: { [weak self] side in
            DevToolsDockSettings.shared.side = side
            if let devTools = self?.devTools { DevToolsDock.dock(devTools) }
        })
        let host = NSHostingView(rootView: strip)
        host.frame = NSRect(x: 0, y: content.bounds.height - stripHeight, width: content.bounds.width, height: stripHeight)
        host.autoresizingMask = [.width, .minYMargin]
        toolsContainer.frame = NSRect(x: 0, y: 0, width: content.bounds.width, height: content.bounds.height - stripHeight)
        toolsContainer.autoresizingMask = [.width, .height]
        content.addSubview(toolsContainer)
        content.addSubview(host)
        contentView = content
    }

    /// Draws the window over the look's surface and, for a private window's tools, in the dark appearance with a private window's control fills, as the strip over the same tools draws while they are docked.
    func take(_ look: DevToolsUndockedWindows.Look) {
        backgroundColor = look.surface
        appearance = look.isPrivate ? NSAppearance(named: .darkAqua) : nil
        if stripTitle.isPrivate != look.isPrivate { stripTitle.isPrivate = look.isPrivate }
    }

    /// Names the window after the tools' tab as its title changes.
    func follow(_ titles: AnyPublisher<String, Never>) {
        titleObserver = titles.sink { [weak self] in
            guard let self else { return }
            self.title = Self.title(for: $0)
            self.stripTitle.text = self.title
        }
    }

    /// Names the tools window, including the page title when available.
    static func title(for pageTitle: String?) -> String {
        pageTitle.map { localized("Developer Tools \u{2014} \($0)") } ?? localized("Developer Tools")
    }
}

/// The tools as they were when the tab left, drawn together with the page under one blur.
struct DevToolsStill: Equatable {
    struct Placement: Equatable {
        let side: DevToolsSide
        let size: CGFloat
        let showsWindowBehind: Bool
    }

    let image: NSImage
    let placement: Placement
    /// Whether this window holds the tools' view again, which shows under the look until the look goes.
    var isOverView = false
}

/// Makes room for docked developer tools beside the page. A split view leaves a margin beside the tools. A single pane shares their frame and leaves a narrow inset for the resize handle.
struct DevToolsDockSpace: ViewModifier {
    @ObservedObject var dock: DevToolsDock
    let isHidden: Bool
    /// Whether the page area shows a split view, whose tools sit beside all its panes rather than one page.
    let isSplit: Bool
    /// The page's margins, which the tools repeat on their outer edges.
    let margins: EdgeInsets
    /// The tools' last look in place of their view, or nil while this window holds the view.
    var still: DevToolsStill? = nil
    /// The side and sizes, which every window's tools share.
    @ObservedObject var settings = DevToolsDockSettings.shared
    @Environment(\.displayScale) private var displayScale

    private var side: DevToolsSide? { isHidden ? nil : (still?.placement.side ?? dock.dockedSide) }
    /// Whether the page and the tools share one frame.
    private var isJoined: Bool { side != nil && !isSplit }

    /// How far the page's card sits from the tools in the shared frame.
    static let innerInset: CGFloat = 6

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let room = side.map { self.room(for: $0, in: proxy.size) } ?? 0
            let preferred = still?.placement.size ?? (side == .bottom ? settings.height : settings.width)
            let size = DevToolsDock.shownSize(preferred, in: room)
            content
                // The page keeps a card of its own, rounded at every corner, with its own fill, shadow, and edge.
                .environment(\.pageFrameCorners, .all)
                .padding(side == .right ? .trailing : side == .left ? .leading : .bottom, side == nil ? 0 : size + gap(for: side!))
                // The frame's fill, shadow, and edge show only on the tools' side, from under the page card's rounded corners on, since the
                // page card draws its own along the frame's other three sides.
                .background { if isJoined, still == nil, let side { DevToolsSharedFrame(seesThrough: dock.showsWindowBehind).padding(margins).mask(alignment: alignment) { toolsSide(side, size: size) } } }
                .overlay(alignment: alignment) { if let side { space(for: side, size: size, room: room) } }
                .overlay {
                    if isJoined, still == nil, let side {
                        PageFrameShape().strokeBorder(ArchColor.frameEdge).padding(margins).mask(alignment: alignment) { toolsSide(side, size: size) }.allowsHitTesting(false)
                    }
                }
        }
    }

    /// The part of the page area on the tools' side, from under the page card's rounded corners to the window's edge.
    private func toolsSide(_ side: DevToolsSide, size: CGFloat) -> some View {
        let length = size + gap(for: side) + PageFrameShape.cornerRadius
        return Rectangle().frame(width: side == .bottom ? nil : length + (side == .left ? margins.leading : margins.trailing),
                                 height: side == .bottom ? length + margins.bottom : nil)
    }

    private var alignment: Alignment { side == .left ? .leading : side == .bottom ? .bottom : .trailing }

    /// The length that the page and the tools share along the tools' side of the page area, `size`: the page area's length less the page's margins on that axis and the gap between the page and the tools.
    private func room(for side: DevToolsSide, in size: CGSize) -> CGFloat {
        side == .bottom ? size.height - margins.top - margins.bottom - gap(for: side) : size.width - margins.leading - margins.trailing - gap(for: side)
    }

    /// Between the page and the tools: the page card's inset in a shared frame, or a page margin between separate frames. The page's own margin on the far side already keeps the tools from the window's edge.
    private func gap(for side: DevToolsSide) -> CGFloat {
        if isJoined { return Self.innerInset }
        switch side {
        case .left: return margins.leading
        case .bottom: return margins.bottom
        default: return margins.trailing
        }
    }

    /// The tools at `size`, the size they show at in `room`, with the handle that resizes them within it.
    @ViewBuilder private func space(for side: DevToolsSide, size: CGFloat, room: CGFloat) -> some View {
        let tools = DevToolsPanel(dock: dock, side: side, corners: isJoined ? PageFrameCorners.tools(on: side) : .all, still: still)
        Group {
        switch side {
        case .bottom:
            VStack(spacing: 0) {
                DevToolsResizeHandle(axis: .vertical, size: $settings.height, shownSize: size, room: room, sign: -1)
                    .frame(height: gap(for: side))
                tools.frame(height: size)
            }
            .padding(EdgeInsets(top: 0, leading: margins.leading, bottom: margins.bottom, trailing: margins.trailing))
        case .left:
            HStack(spacing: 0) {
                tools.frame(width: size)
                DevToolsResizeHandle(axis: .horizontal, size: $settings.width, shownSize: size, room: room, sign: 1)
                    .frame(width: gap(for: side))
            }
            .padding(EdgeInsets(top: margins.top, leading: margins.leading, bottom: margins.bottom, trailing: 0))
        default:
            HStack(spacing: 0) {
                DevToolsResizeHandle(axis: .horizontal, size: $settings.width, shownSize: size, room: room, sign: -1)
                    .frame(width: gap(for: side))
                tools.frame(width: size)
            }
            .padding(EdgeInsets(top: margins.top, leading: 0, bottom: margins.bottom, trailing: margins.trailing))
        }
        }
        // Retain layout and the host, but leave the surface and edge to the shared picture.
        .opacity(still == nil ? 1 : 0)
        .allowsHitTesting(still == nil)
    }
}

/// The frame that the page's card and docked tools share: the page frame's shadow and, while the tools paint their own surface, the window's surface in it, which shows around the page's card as the tools' background. Tools that show the window through them leave the frame clear, and its shadow falls only outside it.
struct DevToolsSharedFrame: View {
    let seesThrough: Bool
    @Environment(\.spaceTheme) private var theme

    var body: some View {
        ZStack {
            PageBackgroundView(isEmpty: false)
            PageFrameShape().fill(theme.windowBackground.color)
        }
        .mask { if seesThrough { PageFrameOutside().fill(style: FillStyle(eoFill: true)) } else { Rectangle().padding(-8) } }
    }
}

/// Everything a little past a page frame but the frame itself, to keep a frame's shadow and clear its inside.
private struct PageFrameOutside: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -8, dy: -8))
        path.addPath(PageFrameShape().path(in: rect))
        return path
    }
}

/// The corners of a page frame that are rounded. Where the page and docked developer tools share one frame, the corners where they meet are square.
struct PageFrameCorners: OptionSet, Hashable {
    let rawValue: Int
    static let topLeading = PageFrameCorners(rawValue: 1 << 0)
    static let topTrailing = PageFrameCorners(rawValue: 1 << 1)
    static let bottomLeading = PageFrameCorners(rawValue: 1 << 2)
    static let bottomTrailing = PageFrameCorners(rawValue: 1 << 3)
    static let all: PageFrameCorners = [.topLeading, .topTrailing, .bottomLeading, .bottomTrailing]
    static let top: PageFrameCorners = [.topLeading, .topTrailing]
    static let bottom: PageFrameCorners = [.bottomLeading, .bottomTrailing]
    static let leading: PageFrameCorners = [.topLeading, .bottomLeading]
    static let trailing: PageFrameCorners = [.topTrailing, .bottomTrailing]

    /// The tools' corners away from the page when they dock on `side`.
    static func tools(on side: DevToolsSide) -> PageFrameCorners {
        switch side {
        case .right: return .trailing
        case .left: return .leading
        case .bottom: return .bottom
        case .floating: return .all
        }
    }

    /// The same corners in a layer's terms. The host views are not flipped, so a layer's minimum Y is the bottom.
    var layerCorners: CACornerMask {
        var mask: CACornerMask = []
        if contains(.topLeading) { mask.insert(.layerMinXMaxYCorner) }
        if contains(.topTrailing) { mask.insert(.layerMaxXMaxYCorner) }
        if contains(.bottomLeading) { mask.insert(.layerMinXMinYCorner) }
        if contains(.bottomTrailing) { mask.insert(.layerMaxXMinYCorner) }
        return mask
    }
}

private struct PageFrameCornersKey: EnvironmentKey {
    static let defaultValue = PageFrameCorners.all
}

extension EnvironmentValues {
    /// The corners a page pane rounds: all of them, or those away from docked developer tools that share its frame.
    var pageFrameCorners: PageFrameCorners {
        get { self[PageFrameCornersKey.self] }
        set { self[PageFrameCornersKey.self] = newValue }
    }
}

/// Docked tools in their part of the frame: Arch's strip of the tools' controls over the engine's view of the tools, on the page's background, rounded at `corners`.
private struct DevToolsPanel: View {
    @ObservedObject var dock: DevToolsDock
    let side: DevToolsSide
    let corners: PageFrameCorners
    var still: DevToolsStill? = nil
    @Environment(\.displayScale) private var displayScale
    @Environment(\.spaceTheme) private var theme

    var body: some View {
        ZStack {
            // The place keeps its size under the placeholder, where it shows none of its own views, so that the bounds it hands up are the tools'.
            Color.clear
            if still == nil || (still?.isOverView == true && dock.dockedSide != nil) {
                panel(still: nil)
            }
        }
        // The strip and the look go to the placeholder, which draws them in this place with the page's still as one picture, so that the blur runs across the edge between them.
        .anchorPreference(key: ShownElsewhereStills.self, value: .bounds) { bounds in
            guard let still else { return [] }
            return [ShownElsewhereStill(bounds: bounds, look: AnyView(panel(still: still).clipShape(PageFrameShape(corners: corners))))]
        }
        // Tools that paint no surface of their own show the window's background through the strip and the tools alike. Otherwise the strip and the
        // frame around the engine's view take the window's surface (`surface-window` of `ArchColorTokens`), which the tools' front-end takes too, so
        // neither the title row nor an edge of the frame stands apart from the tools. The fill keeps the frame's corners.
        .background {
            if !(still?.placement.showsWindowBehind ?? dock.showsWindowBehind) {
                ZStack {
                    PageBackgroundView(isEmpty: false, corners: corners, castsShadow: corners == .all)
                    PageFrameShape(corners: corners).fill(theme.windowBackground.color)
                }
            }
        }
        .overlay { if corners == .all { PageFrameShape().strokeBorder(ArchColor.frameEdge).allowsHitTesting(false) } }
    }

    /// The strip over the tools' view, or over their last look.
    private func panel(still: DevToolsStill?) -> some View {
        VStack(spacing: 0) {
            DevToolsControlStrip(side: side, title: localized("Developer Tools"), showsWindowControls: true, showsDevicePreviewToggle: dock.stripShowsDevicePreviewToggle,
                                 settings: dock.devicePreviewSettings, dock: { dock.choose($0) }, close: { dock.closeTools() })
            Rectangle().fill(((still?.placement.showsWindowBehind ?? dock.showsWindowBehind) ? theme.translucentDivider : theme.divider).color).frame(height: 1 / max(1, displayScale))
            if let still {
                // The tools' last look keeps its size from their place's top leading corner, as their view showed it.
                Color.clear
                    .overlay(alignment: .topLeading) {
                        Image(nsImage: still.image).resizable().frame(width: still.image.size.width, height: still.image.size.height)
                    }
                    .clipped()
                    .accessibilityHidden(true)
            } else {
                // The strip lies above, so only the frame's bottom corners can be the tools' view's.
                WebContentsHostView(contentView: dock.view, corners: corners.intersection(.bottom))
            }
        }
    }
}

/// Arch's controls for developer tools: the dock sides, Undock, and Close over docked tools, and the dock sides in the title bar of the tools' own window, whose close button closes them.
struct DevToolsControlStrip: View {
    /// The tools' side now, whose button shows as on.
    let side: DevToolsSide
    /// The name at the strip's leading edge, or nil for none.
    let title: String?
    /// Whether Undock and Close show; the tools' window has its own title bar and close button.
    let showsWindowControls: Bool
    /// Whether the device preview's toggle shows, for tools whose own toolbar has none.
    var showsDevicePreviewToggle = true
    /// The device preview settings of the tools this strip belongs to, which its toggle acts on.
    let settings: DeviceSimulationSettings
    let dock: (DevToolsSide) -> Void
    let close: () -> Void

    /// The strip's height: a small icon button's, with a little room.
    static let height: CGFloat = 28

    /// The symbol of each side, which shows where the tools go.
    static func symbol(for side: DevToolsSide) -> String {
        switch side {
        case .right: return "rectangle.righthalf.inset.filled"
        case .bottom: return "rectangle.bottomhalf.inset.filled"
        case .left: return "rectangle.lefthalf.inset.filled"
        case .floating: return "macwindow.on.rectangle"
        }
    }

    var body: some View {
        HStack(spacing: ArchButtonSize.iconSpacing) {
            if let title {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .padding(.leading, 8)
            }
            Spacer(minLength: 4)
            if showsDevicePreviewToggle { DeviceSimulationControls(settings: settings) }
            ForEach([DevToolsSide.left, .bottom, .right], id: \.self) { candidate in
                ArchIconButton(symbol: Self.symbol(for: candidate), label: candidate.title, size: .small, isOn: candidate == side) { dock(candidate) }
            }
            if showsWindowControls {
                ArchIconButton(symbol: Self.symbol(for: .floating), label: localized("Open in Separate Window"), size: .small) { dock(.floating) }
                ArchIconButton(symbol: "xmark", label: localized("Close Developer Tools"), shortcut: "\u{2325}\u{2318}I", size: .small, action: close)
            }
        }
        .padding(.horizontal, 3)
        .frame(height: Self.height)
    }
}

/// The title the strip of a tools window shows, which follows the tools' tab, and what else the strip takes from its window.
final class DevToolsWindowTitle: ObservableObject {
    @Published var text = ""
    /// Where the title starts, past the traffic light buttons.
    @Published var leading: CGFloat = 12
    /// Whether the tools' tab is in a private window, whose control fills the strip's buttons draw with.
    @Published var isPrivate = false
}

/// The strip along a tools window's clear title bar: room for the traffic light buttons, the window's title, and the dock sides, over the theme's quiet line.
private struct DevToolsWindowStrip: View {
    @ObservedObject var title: DevToolsWindowTitle
    let showsDevicePreviewToggle: Bool
    let settings: DeviceSimulationSettings
    let dock: (DevToolsSide) -> Void
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 0) {
            // The strip pads its title by 11 points of its own.
            DevToolsControlStrip(side: .floating, title: title.text, showsWindowControls: false, showsDevicePreviewToggle: showsDevicePreviewToggle, settings: settings, dock: dock, close: {})
                .padding(.leading, max(0, title.leading - 11))
                .background(DevToolsWindowDragArea())
            // The tools paint no surface of their own over the window's, so the line is the translucent divider, as over docked tools that do the same.
            Rectangle().fill(SpaceTheme.translucentDivider(in: colorScheme).color).frame(height: 1 / max(1, displayScale))
        }
        // The strip is the title bar's row, beside the traffic light buttons, not under the title bar's safe area.
        .ignoresSafeArea()
        // The window is outside a browser window's theme (`SpaceThemeModifier`), so the strip sets what the strip over docked tools gets from it: the control fills and Arch's label colors.
        .environment(\.archControlColors, title.isPrivate ? SpaceTheme.privateControlColors : ArchControlColors())
        .foregroundStyle(ArchColor.label, ArchColor.secondaryLabel, ArchColor.tertiaryLabel)
    }
}

/// The strip's background in a tools window, which moves the window as a title bar does; the strip's buttons take their own clicks.
private struct DevToolsWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            guard event.clickCount == 2 else { return window?.performDrag(with: event) ?? () }
            // A double click does what the system's setting for title bars says where the flags allow reading it, and zooms otherwise.
            switch TitleBarDoubleClickAction.current() {
            case .minimize: window?.performMiniaturize(nil)
            case .nothing: break
            case .zoom: window?.performZoom(nil)
            }
        }
    }
}

/// What a double click on a title bar does, as the system's Desktop & Dock setting says. AppKit has no public API for the setting, so Arch reads its undocumented key of the global domain, `AppleActionOnDoubleClick`, behind `flags://` (Private APIs); with a flag off, a double click zooms the window, the system's default.
@MainActor enum TitleBarDoubleClickAction: Equatable {
    case zoom, minimize, nothing

    static let apiID = "appKit.actionOnDoubleClick"
    static let featureID = "devToolsWindowDoubleClick"
    static let key = "AppleActionOnDoubleClick"

    static func register() {
        let flags = PrivateAPIFlags.shared
        // The key is a value in the defaults, which reading never fails on; a Mac without it zooms.
        flags.register(PrivateAPI(id: apiID, name: "AppleActionOnDoubleClick in the global defaults domain", framework: "macOS preferences", check: { true }))
        flags.register(PrivateAPIFeature(id: featureID, name: "Title bar double click in the developer tools' window", apiIDs: [apiID], area: .developerTools))
    }

    /// The action the setting names, or zoom while the flags do not allow reading it.
    static func current() -> TitleBarDoubleClickAction {
        register()
        guard PrivateAPIFlags.shared.allows(featureID) else { return .zoom }
        switch UserDefaults.standard.string(forKey: key) {
        case "Minimize": return .minimize
        case "None": return .nothing
        default: return .zoom
        }
    }
}

/// The band or the margin between the page and the tools. Dragging it resizes the tools from the size they show at, within `room` as `DevToolsDock.shownSize(_:in:)` limits it, and saves the result; `sign` is -1 where dragging toward the page enlarges them.
private struct DevToolsResizeHandle: View {
    let axis: Axis
    /// The saved size, which every window's tools share.
    @Binding var size: CGFloat
    /// The size the tools show at, which a smaller window makes less than the saved one.
    let shownSize: CGFloat
    let room: CGFloat
    let sign: CGFloat
    @State private var startSize: CGFloat?

    var body: some View {
        DevToolsResizeArea(axis: axis, onDrag: drag, onEnd: { startSize = nil })
    }

    /// Resizes the tools by `translation`, the pointer's distance from where the drag began along the handle's axis, positive rightward and downward.
    private func drag(_ translation: CGFloat) {
        let start = startSize ?? shownSize
        startSize = start
        size = DevToolsDock.shownSize(start + sign * translation, in: room)
    }
}

/// The area of a resize handle that takes the pointer: an AppKit view over the page's and the tools' engine views, so that the window gives it the pointer's clicks and its resize pointer rather than theirs. An engine view sets its own pointer as the pointer moves over it, which a SwiftUI hover above it cannot hold.
private struct DevToolsResizeArea: NSViewRepresentable {
    let axis: Axis
    let onDrag: (CGFloat) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> AreaView {
        let view = AreaView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.splitter)
        view.setAccessibilityLabel(localized("Resize Developer Tools"))
        return view
    }

    func updateNSView(_ view: AreaView, context: Context) {
        view.cursor = axis == .horizontal ? .resizeLeftRight : .resizeUpDown
        view.isHorizontal = axis == .horizontal
        view.onDrag = onDrag
        view.onEnd = onEnd
        view.window?.invalidateCursorRects(for: view)
    }

    final class AreaView: NSView {
        var cursor = NSCursor.resizeLeftRight
        var isHorizontal = true
        var onDrag: ((CGFloat) -> Void)?
        var onEnd: (() -> Void)?
        private var dragStart: NSPoint?
        private var trackingArea: NSTrackingArea?

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: cursor)
        }

        // The cursor update comes to the area even where an engine view lies under it, and sets the resize pointer over the one the engine set.
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            trackingArea = area
        }

        override func cursorUpdate(with event: NSEvent) { setCursorAfterEngines() }
        override func mouseMoved(with event: NSEvent) { setCursorAfterEngines() }

        override func mouseEntered(with event: NSEvent) {
            setCursorAfterEngines()
            // An engine view under the area sets its page's pointer again when its page answers a move, which can come after the move itself, so the area holds its pointer while the pointer stays.
            holdTimer?.invalidate()
            // The hold ends once the pointer leaves or the window stops being key, which ends the tracking area's reports without an exit, unless a drag goes on.
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    guard self.isPointerInside, self.window?.isKeyWindow == true else {
                        if self.dragStart == nil { self.stopHolding() }
                        return
                    }
                    if NSCursor.currentSystem != self.cursor { self.cursor.set() }
                }
            }
        }

        override func mouseExited(with event: NSEvent) {
            if dragStart == nil { stopHolding() }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { stopHolding() }
            super.viewWillMove(toWindow: newWindow)
        }

        // AppKit asks for tracking areas when the view's geometry changes, not when it first joins a window, so the area sets its own then.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            updateTrackingAreas()
            window.invalidateCursorRects(for: self)
        }

        private var holdTimer: Timer?

        private func stopHolding() {
            holdTimer?.invalidate()
            holdTimer = nil
        }

        /// Whether the pointer is over the area, or drags it.
        private var isPointerInside: Bool {
            guard let window else { return false }
            return dragStart != nil || bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }

        /// Sets the resize pointer, and again once the window has handed the move to every view that tracks it: a Chromium view under the area gets the same move, sets its page's pointer first, and only then finds that the move is not its own.
        private func setCursorAfterEngines() {
            cursor.set()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isPointerInside else { return }
                self.cursor.set()
            }
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            dragStart = event.locationInWindow
            cursor.set()
        }

        override func mouseDragged(with event: NSEvent) {
            guard let dragStart else { return }
            let location = event.locationInWindow
            // The window's y axis points up; the handle's translation points down, as SwiftUI's does.
            onDrag?(isHorizontal ? location.x - dragStart.x : dragStart.y - location.y)
            setCursorAfterEngines()
        }

        override func mouseUp(with event: NSEvent) {
            dragStart = nil
            if !isPointerInside { stopHolding() }
            onEnd?()
        }
    }
}
