// The device's own browser as device simulation draws it around the page (`DeviceBrowserStyles.json`, `docs/device-templates.md`): for each style version, the bars of each device family and layout, where they leave the page's viewport, and the safe area the page reads, measured in the iOS Simulator. `DeviceBrowserStyles` is the only code that reads style files.
import CoreGraphics
import Foundation

/// One version of the device's browser, such as iOS 27, as a style file describes it.
public struct DeviceBrowserStyle: Codable, Equatable, Identifiable {
    /// Edge lengths in points of the device's screen. `topBelowStatusBar` counts `top` from the status bar's bottom edge instead of the screen's, and `topIsStatusBar` makes `top` the status bar's height.
    public struct Edges: Codable, Equatable {
        public var top: Double?
        public var right: Double?
        public var bottom: Double?
        public var left: Double?
        public var topBelowStatusBar: Bool?
        public var topIsStatusBar: Bool?
    }

    /// Where an item lies on the screen, in points: any two of `left`, `right`, and `width` across, or `centerX`, an offset from the screen's center, with `width`; any two of `top`, `bottom`, and `height` down. `topBelowStatusBar` counts `top` from the status bar's bottom edge.
    public struct Frame: Codable, Equatable {
        public var left: Double?
        public var right: Double?
        public var top: Double?
        public var bottom: Double?
        public var width: Double?
        public var height: Double?
        public var centerX: Double?
        public var topBelowStatusBar: Bool?
    }

    /// One part of the browser's bars.
    public struct Item: Codable, Equatable {
        /// `status` (the clock and the status icons in a column, for a device whose status bar is not a row), `clock` (the time alone, centered in its frame), `wifi` (the Wi-Fi mark in the ring of the battery and the signal, centered in its frame), `button` (a round glass button with `symbol`), `stack` (a glass capsule of `symbols` stacked), `address` (the address capsule: the page menu, the page's host, and reload), `host` (the host alone, small, as when the bars have shrunk), `panel` (a glass card behind other items, with `cornerRadius`), `field` (the address field inside a panel), `toolbar` (`symbols` spread across a glass capsule, or across nothing when `glass` is false, from `symbolInsets`), or `bar` (a band in the page's own color).
        public var kind: String
        public var symbol: String?
        public var symbols: [String]?
        /// `back` or `forward`: the item, or the symbols in `toolbar` order, dim when the tab cannot go there.
        public var action: String?
        public var actions: [String]?
        public var frame: Frame
        public var cornerRadius: Double?
        /// The centers of a toolbar's first and last symbols, in points from its leading and trailing edges.
        public var symbolInsets: [Double]?
        public var glass: Bool?
    }

    /// The bars in one state of a layout, the viewport they leave the page, and the safe area the page reads without and with `viewport-fit=cover`.
    public struct State: Codable, Equatable {
        public var viewport: Edges
        public var safeArea: Edges?
        public var coverSafeArea: Edges?
        public var items: [Item]
    }

    /// One arrangement of the bars, such as the address bar at the bottom or the top, with its states: `expanded`, and `collapsed` when the bars shrink as the user scrolls down. `sameAs` names a layout of the family whose states this one takes.
    public struct Layout: Codable, Equatable, Identifiable {
        public var id: String
        public var sameAs: String?
        public var states: [String: State]?
        /// Whether `lvh` is the screen below the status bar (the full screen with `viewport-fit=cover`) rather than the collapsed state's viewport, as measured with the address bar at the top.
        public var largeBelowStatusBar: Bool?
    }

    /// A page shown full screen in a web view of an app, without the browser: the viewport and the safe area without and with `viewport-fit=cover`.
    public struct WebView: Codable, Equatable {
        public var viewport: Edges
        public var coverViewport: Edges
        public var safeArea: Edges?
        public var coverSafeArea: Edges?
        /// The system's status beside or above the page, where it isn't the `statusBar` row; without them, the `status` of the family's `fixedItemsByKey`.
        public var items: [Item]?
    }

    /// The devices one arrangement of bars serves: templates by `id`, or else by `kind`.
    public struct Family: Codable, Equatable, Identifiable {
        public var id: String
        public var templates: [String]?
        public var kinds: [String]?
        /// For a foldable: the modes this arrangement serves, `<mode>` upright and `<mode>-landscape` on its side, as `DeviceSimulationSettings.barsKey` names them.
        public var keys: [String]?
        /// `row` across the top of the screen, `tablet` a tablet's row, or `column`, where the device's status shows in an item of its own.
        public var statusBar: String
        /// Whether the browser draws no status row of its own, its items showing the status instead (`clock`, `wifi`); a web view without `items` keeps the `statusBar` row.
        public var hidesBrowserStatusBar: Bool?
        /// Whether the bars sit on a band in the page's own color rather than over it.
        public var tintsBar: Bool?
        /// Whether the page's `svh` and `lvh` were measured against the bars: `svh` is the expanded state's viewport and `lvh` the collapsed state's, even while the bars have shrunk.
        public var viewportUnits: Bool?
        public var layouts: [Layout]
        public var webView: WebView
        /// Web views that differ from `webView` in a mode, by key.
        public var webViewOverrides: [String: WebView]?
        /// Items that stay visible in every layout and state of a browser, expanded or collapsed, by key; each key's frames are local to the app's width before a split view reflects them.
        public var fixedItemsByKey: [String: [Item]]?

        /// The layout `id` names, else the first.
        func layout(of id: String) -> Layout? {
            layouts.first { $0.id == id } ?? layouts.first
        }

        /// The states of layout `id`, through `sameAs`.
        func states(of id: String) -> [String: State]? {
            guard let layout = layouts.first(where: { $0.id == id }) ?? layouts.first else { return nil }
            if let other = layout.sameAs { return layouts.first { $0.id == other }?.states }
            return layout.states
        }
    }

    /// The glass of the bars over a backdrop color: each channel becomes `base + slope × channel`, in 0–255, in the light and the dark appearance.
    public struct Glass: Codable, Equatable {
        public struct Tone: Codable, Equatable {
            public var base: Double
            public var slope: Double
        }
        public var light: Tone
        public var dark: Tone
    }

    public var id: String
    public var name: String
    public var measured: DeviceTemplate.Measurement
    /// The system versions whose browser this style draws, as the start of a template's `measured.runtime`, such as `iOS 27`: a device measured on another version, which runs another browser, shows no bars of this style.
    public var runtimes: [String]
    public var glass: Glass
    public var families: [Family]

    /// The family that serves `template`: the first that names its `id`, else the first for its kind, for a template measured on one of the style's runtimes.
    func family(for template: DeviceTemplate, key: String? = nil) -> Family? {
        guard runtimes.contains(where: { template.measured.runtime.hasPrefix($0) }) else { return nil }
        return families.first { $0.templates?.contains(template.id) == true && ($0.keys?.contains(key ?? "") ?? true) } ?? families.first { $0.templates == nil && $0.kinds?.contains(template.kind) == true }
    }
}

/// Reads style files. A style file is a JSON object with `format` 1 and `styles`, a list of `DeviceBrowserStyle`; the app ships one, and this is the one place that reads them, so a file of the user's can later add a style by `id`.
enum DeviceBrowserStyles {
    private struct File: Codable {
        var format: Int
        var styles: [DeviceBrowserStyle]
    }

    static let builtIn: [DeviceBrowserStyle] = (try? Bundle.module.url(forResource: "DeviceBrowserStyles", withExtension: "json").map { try decode(Data(contentsOf: $0)) }) ?? []

    /// The styles in a style file. A file of another format holds none that this build reads.
    static func decode(_ data: Data) throws -> [DeviceBrowserStyle] {
        let file = try JSONDecoder().decode(File.self, from: data)
        return file.format == 1 ? file.styles : []
    }
}

/// How the page shows on the device: inside the device's browser, or full screen in an app's web view.
public enum DeviceDisplayMode: String, CaseIterable {
    case browser
    case webView

    var title: String {
        switch self {
        case .browser: return localized("Browser")
        case .webView: return localized("Web View")
        }
    }
}

/// The screen of a device in one state of its browser, in points from the screen's top-left corner: the page's viewport, the safe area the page reads, and the bars' items.
struct DeviceScreen: Equatable {
    struct Item: Equatable {
        var item: DeviceBrowserStyle.Item
        var rect: CGRect
    }

    var viewport: CGRect
    var safeArea: DeviceTemplate.Insets
    var coverSafeArea: DeviceTemplate.Insets
    var items: [Item]
    /// The status bar's row, or nil when an item shows the status (`status`) or the screen has none.
    var statusBar: CGRect?
    /// Whether an app's web view fills the screen, whose page scrolls on under the status bar.
    var isWebView = false
    var tintsBar = false
    /// Whether the status bar is an iPad's row.
    var isPad = false
    /// The rectangle of the app's half in a split view, around which the other half shows another app.
    var appRect: CGRect?
    /// Whether the state has bars that shrink as the user scrolls down.
    var canCollapse = false
    /// The heights `svh` and `lvh` read, where measured; nil leaves them at the viewport's height. `dvh` is the viewport itself.
    var smallHeight: Double?
    var largeHeight: Double?

    /// The screen of `template` held upright, as `style` draws its browser in `layout`, expanded or collapsed, or in a web view; `covers` is whether the page's viewport meta tag has `viewport-fit=cover`. Without a family for the template, or held on its side, which no style measures, the page takes the template's viewport and the screen shows no bars.
    static func resolve(template: DeviceTemplate, orientation: DeviceTemplate.Orientation, isLandscape: Bool, style: DeviceBrowserStyle?, layout: String,
                        collapsed: Bool, mode: DeviceDisplayMode, covers: Bool, key: String? = nil, app: CGRect? = nil, isReversed: Bool = false) -> DeviceScreen {
        let size = app?.size ?? CGSize(width: orientation.screen.width, height: orientation.screen.height)
        // Measured turned clockwise, which puts the camera side's inset on the right: turned counterclockwise it is on the left, and the page, never mirrored, keeps its place.
        let turned = isLandscape && isReversed && app == nil
        func swapped(_ insets: DeviceTemplate.Insets) -> DeviceTemplate.Insets {
            turned ? DeviceTemplate.Insets(top: insets.top, right: insets.left, bottom: insets.bottom, left: insets.right) : insets
        }
        let measured = DeviceScreen(viewport: CGRect(x: turned ? orientation.screen.width - orientation.viewport.x - orientation.viewport.width : orientation.viewport.x, y: orientation.viewport.y,
                                                     width: orientation.viewport.width, height: orientation.viewport.height),
                                    safeArea: swapped(orientation.safeArea), coverSafeArea: swapped(orientation.coverSafeArea), items: [], statusBar: nil)
        guard !isLandscape || template.modes != nil, let style, let family = style.family(for: template, key: key) else { return measured }
        // In a split view the bars are laid out for the app's half and then moved to where it lies.
        // The browser's controls sit at the outer edge, away from the hinge, so the left half's layout is the right half's with every position reflected across the half's width. Only positions move; the page, glyphs and text are never mirrored.
        func place(_ screen: DeviceScreen) -> DeviceScreen {
            guard let app else { return screen }
            var screen = screen
            if mode == .browser, app.minX == 0 {
                func reflected(_ rect: CGRect) -> CGRect {
                    CGRect(x: app.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
                }
                screen.viewport = reflected(screen.viewport)
                screen.items = screen.items.map { Item(item: $0.item, rect: reflected($0.rect)) }
                screen.statusBar = screen.statusBar.map(reflected)
            }
            screen.viewport = screen.viewport.offsetBy(dx: app.minX, dy: app.minY)
            screen.items = screen.items.map { Item(item: $0.item, rect: $0.rect.offsetBy(dx: app.minX, dy: app.minY)) }
            screen.statusBar = screen.statusBar?.offsetBy(dx: app.minX, dy: app.minY)
            screen.appRect = app
            return screen
        }
        // A phone's status bar ends where its browser's viewport starts with the address bar at the bottom, as the template measured it; a tablet's is 32 points.
        let statusHeight: Double
        switch family.statusBar {
        case "row": statusHeight = orientation.viewport.y
        case "tablet": statusHeight = 32
        default: statusHeight = 0
        }
        let statusBar = family.statusBar == "column" ? nil : CGRect(x: 0, y: 0, width: size.width, height: statusHeight)
        func insets(_ edges: DeviceBrowserStyle.Edges?) -> DeviceTemplate.Insets {
            DeviceTemplate.Insets(top: edges?.topIsStatusBar == true ? statusHeight : edges?.top ?? 0, right: edges?.right ?? 0, bottom: edges?.bottom ?? 0, left: edges?.left ?? 0)
        }
        func rect(_ edges: DeviceBrowserStyle.Edges) -> CGRect {
            let top = (edges.top ?? 0) + (edges.topBelowStatusBar == true ? statusHeight : 0)
            let left = edges.left ?? 0, right = edges.right ?? 0, bottom = edges.bottom ?? 0
            return CGRect(x: left, y: top, width: max(0, size.width - left - right), height: max(0, size.height - top - bottom))
        }
        if mode == .webView {
            let webView = key.flatMap { family.webViewOverrides?[$0] } ?? family.webView
            // The system's own status, which a folded Duo shows beside a web view as beside a browser.
            let status = (webView.items ?? (key.flatMap { family.fixedItemsByKey?[$0] } ?? []).filter { $0.kind == "status" }).map { Item(item: $0, rect: Self.rect(of: $0.frame, in: size, statusHeight: statusHeight)) }
            var screen = DeviceScreen(viewport: rect(covers ? webView.coverViewport : webView.viewport), safeArea: insets(webView.safeArea), coverSafeArea: insets(webView.coverSafeArea),
                                      items: status, statusBar: webView.items == nil ? statusBar : nil, isWebView: true, tintsBar: false, isPad: template.kind == "tablet")
            // A web view has no browser bars to measure: `svh` and `lvh` both read the full screen height, apart from the viewport (`dvh`).
            if family.viewportUnits == true {
                screen.smallHeight = size.height
                screen.largeHeight = size.height
            }
            return place(screen)
        }
        guard let states = family.states(of: layout), let expanded = states["expanded"] else { return measured }
        let state = collapsed ? states["collapsed"] ?? expanded : expanded
        let items = (state.items + (key.flatMap { family.fixedItemsByKey?[$0] } ?? [])).map { Item(item: $0, rect: Self.rect(of: $0.frame, in: size, statusHeight: statusHeight)) }
        var screen = DeviceScreen(viewport: rect(state.viewport), safeArea: insets(state.safeArea), coverSafeArea: insets(state.coverSafeArea ?? state.safeArea), items: items,
                                  statusBar: family.hidesBrowserStatusBar == true ? nil : statusBar, tintsBar: family.tintsBar == true, isPad: template.kind == "tablet", canCollapse: states["collapsed"] != nil)
        // `svh` is the expanded state's viewport and `lvh` the collapsed one's, whichever state shows; with the bars at the top `lvh` is the screen below the status bar, or all of it with `viewport-fit=cover`.
        if family.viewportUnits == true, let collapsedState = states["collapsed"] {
            let layoutRule = family.layout(of: layout).flatMap { $0.sameAs.flatMap { other in family.layouts.first { $0.id == other } } ?? $0 }
            let large = layoutRule?.largeBelowStatusBar == true ? (covers ? size.height : size.height - statusHeight) : rect(collapsedState.viewport).height
            screen.smallHeight = rect(expanded.viewport).height
            screen.largeHeight = large
        }
        return place(screen)
    }

    /// An item's rectangle on a screen of `size`.
    static func rect(of frame: DeviceBrowserStyle.Frame, in size: CGSize, statusHeight: Double) -> CGRect {
        let width: Double
        let x: Double
        if let centerX = frame.centerX, let w = frame.width {
            width = w
            x = (size.width - w) / 2 + centerX
        } else if let left = frame.left, let right = frame.right {
            x = left
            width = size.width - left - right
        } else if let left = frame.left {
            x = left
            width = frame.width ?? 0
        } else {
            width = frame.width ?? 0
            x = size.width - (frame.right ?? 0) - width
        }
        let top = frame.top.map { $0 + (frame.topBelowStatusBar == true ? statusHeight : 0) }
        let height: Double
        let y: Double
        if let top, let bottom = frame.bottom {
            y = top
            height = size.height - top - bottom
        } else if let top {
            y = top
            height = frame.height ?? 0
        } else {
            height = frame.height ?? 0
            y = size.height - (frame.bottom ?? 0) - height
        }
        return CGRect(x: x, y: y, width: max(0, width), height: max(0, height))
    }
}
