// The device preview in a page pane while device simulation is on (`DeviceSimulationSettings`): the page laid out at the device's viewport inside the device's screen, the device's browser drawn natively around it as measured (`DeviceBrowserStyle`), the device frame from the user's folder over it, and the preview's own settings above it.
import AI
import AppKit
import ARCHEngine
import Combine
import Controls
import SwiftUI

/// Where a simulated device shows in a page pane, in the pane's points from its top-left corner, and the scale it shows at.
struct DeviceLayout: Equatable {
    /// The device's screen.
    var screen: CGRect
    /// The page's view: the screen's viewport.
    var page: CGRect
    /// The frame image, when one shows.
    var frame: CGRect?
    /// Points per CSS pixel.
    var scale: Double
    /// The radii of the screen's corners in the pane's points, scaled with the preview: none inside a frame, whose image, drawn over the screen, gives it its shape, and the device's own display radii otherwise (`DeviceSimulationSettings.screenCorners`).
    var corners: RectangleCornerRadii = DeviceLayout.uniform(PageFrameShape.cornerRadius)

    static func uniform(_ radius: CGFloat) -> RectangleCornerRadii {
        RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
    }

    /// `corners` multiplied by `scale`.
    static func scaled(_ corners: RectangleCornerRadii, by scale: CGFloat) -> RectangleCornerRadii {
        RectangleCornerRadii(topLeading: corners.topLeading * scale, bottomLeading: corners.bottomLeading * scale,
                             bottomTrailing: corners.bottomTrailing * scale, topTrailing: corners.topTrailing * scale)
    }
    /// Where the live page's host lies when it reaches beyond the measured viewport, under the device's native bars; nil when the host lies exactly on `page`. `page` stays the measured viewport.
    var display: CGRect?

    /// Where the live page's host lies.
    var host: CGRect { display ?? page }

    /// The room kept between the device and the edges of its area.
    static let inset: CGFloat = 14

    /// The screen of `screenSize` CSS pixels with the page's `viewport` on it, in its frame when `frame` is given, centered in `area` less `inset` on each side, at `zoom` points per CSS pixel, or as large as fits for 0, but never larger than fits nor above 1. `display`, in the screen's CSS pixels, is where the live host lies when it reaches beyond the viewport. Nil when nothing fits.
    static func fit(screen screenSize: CGSize, viewport: CGRect, display: CGRect? = nil, frame: DeviceFrames.Frame?, in area: CGRect, zoom: Double = 0, frameIsTurned: Bool = false, corners: RectangleCornerRadii = DeviceLayout.uniform(PageFrameShape.cornerRadius)) -> DeviceLayout? {
        let frameScreen = frame?.screen(turned: frameIsTurned)
        // CSS pixels per pixel of the frame image.
        let framePixel = frame.map { screenSize.width / Double($0.screen.width) }
        let box = frame.map { CGSize(width: $0.pixelSize.width * framePixel!, height: $0.pixelSize.height * framePixel!) } ?? screenSize
        guard box.width > 0, box.height > 0 else { return nil }
        let fits = min(1, (area.width - 2 * inset) / box.width, (area.height - 2 * inset) / box.height)
        guard fits > 0 else { return nil }
        let scale = zoom > 0 ? min(zoom, fits) : fits
        let origin = CGPoint(x: area.minX + (area.width - box.width * scale) / 2, y: area.minY + (area.height - box.height * scale) / 2)
        let screen: CGRect
        if let frameScreen, let framePixel {
            screen = CGRect(x: origin.x + frameScreen.minX * framePixel * scale, y: origin.y + frameScreen.minY * framePixel * scale,
                            width: screenSize.width * scale, height: screenSize.height * scale)
        } else {
            screen = CGRect(origin: origin, size: CGSize(width: screenSize.width * scale, height: screenSize.height * scale))
        }
        let page = CGRect(x: screen.minX + viewport.minX * scale, y: screen.minY + viewport.minY * scale, width: viewport.width * scale, height: viewport.height * scale)
        let shownDisplay = display.map { CGRect(x: screen.minX + $0.minX * scale, y: screen.minY + $0.minY * scale, width: $0.width * scale, height: $0.height * scale) }
        return DeviceLayout(screen: screen, page: page, frame: frame == nil ? nil : CGRect(origin: origin, size: CGSize(width: box.width * scale, height: box.height * scale)),
                            scale: scale, corners: frame == nil ? scaled(corners, by: scale) : uniform(0), display: shownDisplay)
    }

    /// What the engine simulates for `template` held as `orientation`, with the viewport and safe area of `screen`, at this layout's scale.
    func emulation(of template: DeviceTemplate, _ orientation: DeviceTemplate.Orientation, screen: DeviceScreen, isLandscape: Bool, isReversed: Bool = false) -> EngineDeviceEmulation {
        func insets(_ insets: DeviceTemplate.Insets) -> EngineDeviceEmulation.Insets {
            EngineDeviceEmulation.Insets(top: insets.top, right: insets.right, bottom: insets.bottom, left: insets.left)
        }
        return EngineDeviceEmulation(viewportWidth: Int(screen.viewport.width.rounded()), viewportHeight: Int(screen.viewport.height.rounded()),
                                     screenWidth: Int(orientation.reportedScreen.width.rounded()), screenHeight: Int(orientation.reportedScreen.height.rounded()),
                                     pixelRatio: template.pixelRatio, isLandscape: isLandscape, userAgent: template.userAgent, platform: template.platform,
                                     maxTouchPoints: template.maxTouchPoints, safeArea: insets(screen.safeArea), coverSafeArea: insets(screen.coverSafeArea),
                                     scale: scale, smallViewportHeight: screen.smallHeight.map { Int($0.rounded()) }, largeViewportHeight: screen.largeHeight.map { Int($0.rounded()) },
                                     isLandscapeReversed: isReversed, paintInsetTop: paintInsets.top, paintInsetBottom: paintInsets.bottom)
    }

    /// How far the live host reaches above and below the measured viewport, in CSS pixels; zero without `display`.
    var paintInsets: (top: Int, bottom: Int) {
        guard display != nil, scale > 0 else { return (0, 0) }
        return (max(0, Int(((page.minY - host.minY) / scale).rounded())), max(0, Int(((host.maxY - page.maxY) / scale).rounded())))
    }
}

/// What one pane's preview follows of its page: the page's report (`EngineWebContents.devicePageDidChange`), whether the device's browser has shrunk its bars, as the browser does while the user scrolls down and undoes as the user scrolls up or reaches the top, and, for an engine whose tools open inside the page, whether they are open, read every second.
final class DevicePreviewModel: ObservableObject {
    /// How the bars' progress changes: following the user's scroll, settling at the end of a gesture or a tap, or jumping with no animation (a new document, device or layout, or reduced motion).
    enum Motion: Equatable {
        case follow, settle, jump

        var animation: Animation? {
            switch self {
            case .follow: return .easeOut(duration: 0.09)
            case .settle: return .easeInOut(duration: 0.32)
            case .jump: return nil
            }
        }
    }

    /// The page's report as the preview draws it: the colors, how far it has scrolled in three steps (`show()`) and the viewport meta tag.
    @Published private(set) var page = EngineDevicePage()
    /// How far the bars have shrunk, 0 expanded to 1 shrunk: follows the user's scroll (`curve`) and settles to one end. The page's viewport and the emulation follow it too.
    @Published private(set) var progress = 0.0 {
        didSet { show() }
    }
    /// The scroll, in CSS pixels, that brings the page's content behind the middle of the status row, with the bars expanded and shrunk; nil without a row.
    var statusReach: StatusReach? {
        didSet { if statusReach != oldValue { show() } }
    }

    struct StatusReach: Equatable {
        var expanded: Double
        var collapsed: Double
    }
    @Published private(set) var motion = Motion.settle
    @Published private(set) var inspectorIsOpen = false
    /// Whether the system asks for less motion: the bars then change state without animating.
    var reducesMotion = false
    private weak var webContents: (any EngineWebContents)?
    private var poll: AnyCancellable?
    /// The last report as received, for the scroll that each report adds.
    private var report = EngineDevicePage()
    /// The colors the page had at its viewport's top at the scrolls it passed, by `topStep` CSS pixels: what now lies further up, behind the status row, where the page's script cannot look.
    private var tops: [Int: String] = [:]
    private static let topStep = 4.0
    private var lastWasDown = false
    /// The user's scroll since the bars last changed, for reduced motion.
    private var pending = 0.0
    private var settleItem: DispatchWorkItem?
    /// The user's scroll, in CSS pixels, from the expanded end; `progress` is `curve` of it, so the same distance gives the same progress either way.
    private var distance = 0.0

    /// The scroll, in CSS pixels, that takes the bars from one end to the other.
    static let travel = 210.0
    /// The bars' progress at some scroll distances, between which it is linear: quick at first, then slower as the bars near their end.
    private static let curvePoints: [(distance: Double, progress: Double)] = [(0, 0), (12, 0.15), (23, 0.30), (87, 0.68), (152, 0.95), (DevicePreviewModel.travel, 1)]

    static func curve(_ distance: Double) -> Double {
        guard distance > 0 else { return 0 }
        for (low, high) in zip(curvePoints, curvePoints.dropFirst()) where distance <= high.distance {
            return low.progress + (high.progress - low.progress) * (distance - low.distance) / (high.distance - low.distance)
        }
        return 1
    }
    /// The scroll, in CSS pixels, past which a scroll changes the bars with reduced motion.
    static let scrollStep = 4.0
    /// The quiet, in seconds, after which the user's scroll counts as over.
    static let quiet = 0.12

    func attach(_ webContents: any EngineWebContents) {
        guard webContents !== self.webContents else { return }
        self.webContents?.devicePageDidChange = nil
        self.webContents = webContents
        restart()
        webContents.devicePageDidChange = { [weak self] page in self?.receive(page) }
    }

    func detach() {
        webContents?.devicePageDidChange = nil
        webContents = nil
        restart()
    }

    private func restart() {
        report = EngineDevicePage()
        tops = [:]
        if page != EngineDevicePage() { page = EngineDevicePage() }
        reset()
    }

    /// Expands the bars at once, with no animation: for a new document, device or layout.
    func reset() {
        settleItem?.cancel()
        pending = 0
        tops = [:]
        if motion != .jump { motion = .jump }
        distance = 0
        if progress != 0 { progress = 0 }
    }

    func receive(_ next: EngineDevicePage) {
        let previous = report
        report = next
        if next.document != previous.document || next.backgroundColor != previous.backgroundColor { tops = [:] }
        // What the scroll passed over since the last report may have changed: only the newest colors count.
        let from = Int(previous.scrollY / Self.topStep), to = Int(next.scrollY / Self.topStep)
        if abs(to - from) > 1 { tops = tops.filter { $0.key <= min(from, to) || $0.key >= max(from, to) } }
        tops[to] = next.topColor
        show()
        // A new document starts over at the top, with the bars expanded.
        if next.document != previous.document {
            reset()
            return
        }
        // The top expands the bars whoever scrolled; a script's scroll elsewhere leaves them.
        if next.scrollY <= 0 {
            settle(to: false)
            return
        }
        guard next.scrolledByUser else { return }
        let delta = next.scrollY - previous.scrollY
        if delta != 0 { follow(delta) }
    }

    /// Publishes the report as the preview draws it. The scroll is 0 at the top, 1 a little below it and 2 once the page's content lies behind the middle of the status row, so that a scroll does not redraw the bars at each step.
    private func show() {
        let reach = statusReach.map { $0.expanded + ($0.collapsed - $0.expanded) * min(1, max(0, progress)) } ?? 30
        var shown = report
        shown.scrollY = report.scrollY <= 0 ? 0 : report.scrollY < reach ? 1 : 2
        if shown.scrollY == 2, reach > 0 { shown.topColor = topColor(at: report.scrollY - reach) ?? report.topColor }
        shown.scrolledByUser = false
        shown.document = 0
        if shown != page { page = shown }
    }

    /// The page's color at `offset` CSS pixels from its top, from the nearest scroll passed within 60 before it; nil where the scroll jumped over it.
    private func topColor(at offset: Double) -> String? {
        let step = Int(offset / Self.topStep)
        return (0...Int(60 / Self.topStep)).lazy.compactMap { self.tops[step - $0] }.first
    }

    /// Moves the bars with the user's scroll, `delta` CSS pixels more: every small step counts, and the bars follow the whole scroll. Where they stop is up to `quiet` after the last step.
    private func follow(_ delta: Double) {
        let down = delta > 0
        if reducesMotion {
            if pending != 0, (pending > 0) != down { pending = 0 }
            pending += delta
            if abs(pending) >= Self.scrollStep { settle(to: down) }
            return
        }
        lastWasDown = down
        // Already at the end it scrolls toward: nothing to move or to settle.
        if distance == (down ? Self.travel : 0) { return }
        distance = min(Self.travel, max(0, distance + delta))
        let next = Self.curve(distance)
        if motion != .follow { motion = .follow }
        if next != progress { progress = next }
        settleItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // A tap or a step of a pixel or two does not shrink the bars from expanded.
            self.settle(to: self.lastWasDown && self.distance >= Self.scrollStep)
        }
        settleItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.quiet, execute: item)
    }

    /// Takes the bars to one end, animating from where they are.
    func settle(to collapsed: Bool) {
        settleItem?.cancel()
        pending = 0
        let end = collapsed ? 1.0 : 0.0
        distance = collapsed ? Self.travel : 0
        guard progress != end else { return }
        let next: Motion = reducesMotion ? .jump : .settle
        if motion != next { motion = next }
        progress = end
    }

    /// Reads whether `devTools` are open every second while `polls` is true, for tools the app is not told about.
    func watch(_ devTools: (any EngineDevTools)?, polls: Bool) {
        guard polls, let devTools else {
            poll = nil
            inspectorIsOpen = false
            return
        }
        inspectorIsOpen = devTools.isOpen
        guard poll == nil else { return }
        poll = Timer.publish(every: 1, on: .main, in: .common).autoconnect().sink { [weak self, weak devTools] _ in
            let open = devTools?.isOpen ?? false
            if self?.inspectorIsOpen != open { self?.inspectorIsOpen = open }
        }
    }
}

/// Lays a tab's page out as the chosen device while the preview is on and the tab's developer tools are open: for tools the app places (Chromium), while the tab's own tools are open, selected or not, the pane shows the preview's settings at its top and, below them, the device's screen at the scale that fits, with the device's browser drawn around the page's viewport, in the device's frame when one shows, and the engine simulates the device (`EngineWebContents.deviceEmulation`). For tools inside the page (WebKit), which share the page's view, the page keeps the pane and takes only the device's user agent and width. Otherwise the page fills the pane and simulates nothing.
struct DeviceSimulationSpace: ViewModifier {
    @ObservedObject var tab: Tab
    let windowModel: BrowserWindowModel
    let isPageFullscreen: Bool
    /// The room the preview's bar leaves at its leading edge: a split view pane's close control floats over that corner (`PaneCloseButton.clearance`). Zero outside a split view.
    let barLeadingClearance: CGFloat
    /// The room at its trailing edge, for the agents indicator over that corner.
    let barTrailingClearance: CGFloat
    /// The preview's settings and what it follows of the page belong to the tab's tools (`DeviceSimulationSettings.forTools(_:)`), so another tab's pane shows its own, and a tab shown again finds its page and bars as it left them.
    @ObservedObject var settings: DeviceSimulationSettings
    @ObservedObject private var model: DevicePreviewModel
    @Environment(\.spaceTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(tab: Tab, windowModel: BrowserWindowModel, isPageFullscreen: Bool, barLeadingClearance: CGFloat = 0, barTrailingClearance: CGFloat = 0) {
        _tab = ObservedObject(wrappedValue: tab)
        self.windowModel = windowModel
        self.isPageFullscreen = isPageFullscreen
        self.barLeadingClearance = barLeadingClearance
        self.barTrailingClearance = barTrailingClearance
        let settings = DeviceSimulationSettings.forTools(tab.webContents.devTools)
        _settings = ObservedObject(wrappedValue: settings)
        _model = ObservedObject(wrappedValue: settings.model)
    }

    /// Whether the tab's tools sit inside its page, as WebKit's do, so that only the user agent and the width can follow the device.
    private var toolsShareThePage: Bool { tab.webContents.devTools?.isPlacedByApp == false }

    /// Whether the device stays on the page though this pane need not show it: the preview is on and the tools are open. A tab that only left the pane, or whose pane has not yet caught up with its tools, keeps its device; the preview going off or the tools closing clears it (`DeviceSimulationSettings.clearEmulation()`).
    private var keepsEmulation: Bool { settings.isOn && !isPageFullscreen && tab.webContents.devTools?.isOpen == true }

    /// Lets the settings reach the tab's page while the pane is not there to clear it.
    private func bindSettings() {
        if tab.webContents.devTools != nil { settings.webContents = tab.webContents }
    }

    private var isActive: Bool {
        guard settings.isOn, !isPageFullscreen, let devTools = tab.webContents.devTools else { return false }
        return devTools.isPlacedByApp ? devTools.isOpen && devTools.view != nil : model.inspectorIsOpen
    }

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let active = isActive
            let template = active ? settings.template : nil
            let orientation = template != nil ? settings.orientation : nil
            let barHeight = template != nil ? DevicePreviewBar.height : 0
            Color.clear.preference(key: DevicePreviewBarHeightKey.self, value: barHeight)
            if toolsShareThePage {
                content
                    .padding(.top, barHeight)
                    .overlay(alignment: .top) {
                        if template != nil { DevicePreviewBar(settings: settings, windowModel: windowModel, tab: tab, frame: nil, scale: nil, sharesPage: true, cornerClearance: max(barLeadingClearance, barTrailingClearance)) }
                    }
                    .onChange(of: template.flatMap { template in orientation.map { emulation(template, $0) } }, initial: true) { _, emulation in
                        guard emulation != nil || !keepsEmulation else { return }
                        if tab.webContents.deviceEmulation != emulation { tab.webContents.deviceEmulation = emulation }
                    }
                    .onAppear {
                        bindSettings()
                        model.watch(tab.webContents.devTools, polls: settings.isOn)
                    }
                    .onChange(of: settings.isOn) { _, isOn in model.watch(tab.webContents.devTools, polls: isOn) }
                    // The tab keeps its device while another shows; only the poll for the tools stops.
                    .onDisappear { model.watch(nil, polls: false) }
            } else {
                let shownScreen: DeviceScreen? = template.flatMap { template in orientation.map { self.screen(template, $0) } }
                let frame = settings.showsFrame && template != nil ? DeviceFrames.shared.frame(for: settings.frameID, landscape: settings.showsLandscape) : nil
                let area = CGRect(x: 0, y: barHeight, width: proxy.size.width, height: max(0, proxy.size.height - barHeight))
                let layout: DeviceLayout? = fitLayout(orientation: orientation, screen: shownScreen, frame: frame, area: area)
                let emulation = template.flatMap { template in orientation.flatMap { orientation in shownScreen.flatMap { layout?.emulation(of: template, orientation, screen: $0, isLandscape: settings.showsLandscape, isReversed: settings.showsReversed) } } }
                content
                    // The page's view has square corners: the screen's shape comes from the frame drawn over it, or from the opaque surround's matching cutout, so the page is never clipped twice.
                    .environment(\.devicePageCornerRadius, layout.map { _ in CGFloat(0) })
                    // The live page's host lies under the device's native bars where the device draws them, so that their glass shows the live page. Whole points only: Chromium's flipped surface grows relative to its host across resizes when the host's height is a half point (14 px on an iPhone 17), which shows as a white strip at the page's bottom.
                    .frame(width: layout.map { $0.host.width.rounded() }, height: layout.map { $0.host.height.rounded() })
                    .padding(EdgeInsets(top: layout?.host.minY ?? 0, leading: layout?.host.minX ?? 0, bottom: 0, trailing: 0))
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                    .overlay {
                        if let layout {
                            // Around the device the pane shows the frame's surface, as around docked tools.
                            DeviceSurround(hole: layout.frame ?? layout.screen, corners: layout.frame == nil ? layout.corners : DeviceLayout.uniform(0))
                                .fill(theme.windowBackground.color, style: FillStyle(eoFill: true))
                                .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let layout, let template, let orientation {
                            DeviceBrowserView(screen: self.screen(template, orientation, collapsed: false), collapsedScreen: self.screen(template, orientation, collapsed: true), progress: model.progress,
                                              style: settings.style, page: model.page, host: tab.url?.host() ?? "", canGoBack: tab.canGoBack, canGoForward: tab.canGoForward,
                                              corners: frame == nil ? settings.screenCorners : DeviceLayout.uniform(0), marks: template.statusMarks, isScreenshot: settings.showsScreenshotStatus, expand: { model.settle(to: false) })
                                .frame(width: orientation.screen.width, height: orientation.screen.height)
                                .scaleEffect(layout.scale, anchor: .topLeading)
                                .frame(width: layout.screen.width, height: layout.screen.height, alignment: .topLeading)
                                .offset(x: layout.screen.minX, y: layout.screen.minY)
                                .animation(model.motion.animation, value: model.progress)
                            if frame == nil, let camera = settings.camera {
                                DeviceCamera(camera: camera, screen: template.portrait.screen, isLandscape: settings.showsLandscape, isReversed: settings.showsReversed)
                                    .fill(.black)
                                    .frame(width: orientation.screen.width, height: orientation.screen.height)
                                    .scaleEffect(layout.scale, anchor: .topLeading)
                                    .frame(width: layout.screen.width, height: layout.screen.height, alignment: .topLeading)
                                    .offset(x: layout.screen.minX, y: layout.screen.minY)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let frame, let rect = layout?.frame {
                            // The image's clear part around the device takes the same surface, so the screen's square corners, which reach past a thin bezel's rounded ones, stay inside the device.
                            if let outside = frame.outside {
                                Image(decorative: outside, scale: 1)
                                    .resizable()
                                    .renderingMode(.template)
                                    .foregroundStyle(theme.windowBackground.color)
                                    .frame(width: rect.width, height: rect.height)
                                    .rotationEffect(settings.showsReversed ? .degrees(180) : .zero)
                                    .offset(x: rect.minX, y: rect.minY)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                            Image(nsImage: frame.image)
                                .resizable()
                                .frame(width: rect.width, height: rect.height)
                                // Turned counterclockwise, the device's bezel, camera cutout and mask turn half a turn about their center; the page and the browser's items never do.
                                .rotationEffect(settings.showsReversed ? .degrees(180) : .zero)
                                .offset(x: rect.minX, y: rect.minY)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay {
                        // A faint shade over the pane around the device sets the preview apart from it.
                        if let layout { DeviceShade(layout: layout, outside: frame?.outside, outsideIsTurned: settings.showsReversed).allowsHitTesting(false) }
                    }
                    .overlay(alignment: .top) {
                        if template != nil {
                            DevicePreviewBar(settings: settings, windowModel: windowModel, tab: tab, frame: frame, scale: layout?.scale, sharesPage: false, cornerClearance: max(barLeadingClearance, barTrailingClearance))
                        }
                    }
                    .onChange(of: emulation, initial: true) { _, emulation in
                        guard emulation != nil || !keepsEmulation else { return }
                        if tab.webContents.deviceEmulation != emulation { tab.webContents.deviceEmulation = emulation }
                    }
                    // Keyed by the tab too, so a pane that another tab's page takes over attaches that tab's model.
                    .onChange(of: template != nil ? ObjectIdentifier(tab) : nil, initial: true) { _, shows in
                        if shows != nil {
                            bindSettings()
                            model.attach(tab.webContents)
                        } else if !keepsEmulation {
                            model.detach()
                        }
                    }
                    // A device without its frame asks as the preview comes on, until the user answers.
                    .onChange(of: template != nil && settings.showsFrame && frame == nil && !settings.hasAcceptedFrameLicense, initial: true) { _, asks in
                        if asks { DeviceFrameQuestion.ask(for: tab, settings: settings, windowModel: windowModel) } else { DeviceFrameQuestion.withdraw(from: tab, in: windowModel) }
                    }
                    .onChange(of: settings.shownLayoutID) { _, _ in model.reset() }
                    .onChange(of: settings.templateID) { _, _ in model.reset() }
                    .onChange(of: settings.barsKey) { _, _ in model.reset() }
                    .onChange(of: statusReach(template, orientation), initial: true) { _, reach in model.statusReach = reach }
                    .onChange(of: reduceMotion, initial: true) { _, reduces in model.reducesMotion = reduces }
            }
        }
    }

    private func fitLayout(orientation: DeviceTemplate.Orientation?, screen: DeviceScreen?, frame: DeviceFrames.Frame?, area: CGRect) -> DeviceLayout? {
        guard let orientation, let screen else { return nil }
        let size = CGSize(width: orientation.screen.width, height: orientation.screen.height)
        return DeviceLayout.fit(screen: size, viewport: screen.viewport, display: liveDisplay(of: screen, size: size),
                                frame: frame, in: area, zoom: settings.zoom, frameIsTurned: settings.showsReversed, corners: settings.screenCorners)
    }

    /// The device's screen in the chosen display mode, layout, and style: at either end of the bars' progress the screen of that state, between them the expanded screen (its host, safe area and measured heights) with the viewport blended by the progress, to whole pixels.
    private func screen(_ template: DeviceTemplate, _ orientation: DeviceTemplate.Orientation) -> DeviceScreen {
        let progress = min(1, max(0, model.progress))
        let expanded = screen(template, orientation, collapsed: false)
        guard progress > 0, expanded.canCollapse else { return expanded }
        let collapsed = screen(template, orientation, collapsed: true)
        guard progress < 1 else { return collapsed }
        var blended = expanded
        let from = expanded.viewport, to = collapsed.viewport
        func edge(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * progress).rounded() }
        let (minX, minY, maxX, maxY) = (edge(from.minX, to.minX), edge(from.minY, to.minY), edge(from.maxX, to.maxX), edge(from.maxY, to.maxY))
        blended.viewport = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return blended
    }

    /// The device's screen with the bars expanded or shrunk, whichever the model says.
    private func screen(_ template: DeviceTemplate, _ orientation: DeviceTemplate.Orientation, collapsed: Bool) -> DeviceScreen {
        DeviceScreen.resolve(template: template, orientation: orientation, isLandscape: settings.showsLandscape, style: settings.style, layout: settings.shownLayoutID,
                             collapsed: collapsed, mode: settings.displayMode, covers: model.page.coversViewport,
                             key: settings.barsKey, app: settings.appRect, isReversed: settings.showsReversed)
    }

    /// How far a scroll brings the page behind the status row's marks, in each state of the bars.
    private func statusReach(_ template: DeviceTemplate?, _ orientation: DeviceTemplate.Orientation?) -> DevicePreviewModel.StatusReach? {
        guard let template, let orientation else { return nil }
        func reach(_ collapsed: Bool) -> Double? {
            let screen = screen(template, orientation, collapsed: collapsed)
            return screen.statusBar.map { screen.viewport.minY - $0.minY - (template.statusMarks?.time.y ?? DeviceStatusRow.middle($0.height)) }
        }
        guard let expanded = reach(false) else {
            // A web view's status in items over the page counts from the default; a screen without any shows the color at the page's edge.
            let screen = screen(template, orientation, collapsed: false)
            return screen.isWebView && screen.viewport.minY > 0 ? nil : DevicePreviewModel.StatusReach(expanded: 0, collapsed: 0)
        }
        return DevicePreviewModel.StatusReach(expanded: expanded, collapsed: reach(true) ?? expanded)
    }

    /// Where the live page's host lies when it reaches beyond the viewport; nil when it lies on the viewport (a style without bars).
    private func liveDisplay(of screen: DeviceScreen, size: CGSize) -> CGRect? {
        screen.extendsPage ? screen.liveDisplay(in: size) : nil
    }

    /// The user agent and width for tools that share the page's view; the engine ignores the rest.
    private func emulation(_ template: DeviceTemplate, _ orientation: DeviceTemplate.Orientation) -> EngineDeviceEmulation {
        let screen = DeviceScreen.resolve(template: template, orientation: orientation, isLandscape: settings.showsLandscape, style: nil, layout: "", collapsed: false,
                                          mode: .browser, covers: false, key: nil, app: nil, isReversed: settings.showsReversed)
        return DeviceLayout(screen: .zero, page: .zero, scale: 1).emulation(of: template, orientation, screen: screen, isLandscape: settings.showsLandscape, isReversed: settings.showsReversed)
    }
}

/// `ArchColor.shade` over the pane except the device: the frame's rectangle less the image's clear part around the device, or without a frame the screen.
private struct DeviceShade: View {
    let layout: DeviceLayout
    let outside: CGImage?
    /// Whether the frame image is drawn turned half a turn, so its mask turns with it.
    var outsideIsTurned = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle().fill(ArchColor.shade(in: colorScheme)).mask {
            ZStack(alignment: .topLeading) {
                // The full-size rectangle gives the stack the pane's bounds, so the offsets below place the device in them.
                Rectangle()
                if let rect = layout.frame {
                    Rectangle()
                        .frame(width: rect.width, height: rect.height)
                        .offset(x: rect.minX, y: rect.minY)
                        .blendMode(.destinationOut)
                    if let outside {
                        Image(decorative: outside, scale: 1)
                            .resizable()
                            .frame(width: rect.width, height: rect.height)
                            .rotationEffect(outsideIsTurned ? .degrees(180) : .zero)
                            .offset(x: rect.minX, y: rect.minY)
                    }
                } else {
                    UnevenRoundedRectangle(cornerRadii: layout.corners, style: .continuous)
                        .frame(width: layout.screen.width, height: layout.screen.height)
                        .offset(x: layout.screen.minX, y: layout.screen.minY)
                        .blendMode(.destinationOut)
                }
            }
            .compositingGroup()
        }
    }
}

/// The pane's bounds with `hole` cut out: filled even-odd, it covers what lies around a device's screen.
private struct DeviceSurround: Shape {
    let hole: CGRect
    let corners: RectangleCornerRadii

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(UnevenRoundedRectangle(cornerRadii: corners, style: .continuous).path(in: hole))
        return path
    }
}

/// The height the preview's bar takes at a pane's top, which what floats over that corner stays below.
struct DevicePreviewBarHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

extension EnvironmentValues {
    /// The radius that a simulated device's page rounds all four corners at, or nil while no device shows (`DeviceSimulationSpace`).
    @Entry var devicePageCornerRadius: CGFloat? = nil
}

/// A color the page reported, as CSS `rgb()` or `rgba()` text, over white when it is not opaque.
struct DevicePageColor: Equatable {
    var red: Double
    var green: Double
    var blue: Double

    static let white = DevicePageColor(red: 255, green: 255, blue: 255)

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init?(css: String?) {
        guard let css, let open = css.firstIndex(of: "("), let close = css.lastIndex(of: ")") else { return nil }
        let parts = css[css.index(after: open)..<close].split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).compactMap { Double($0) }
        guard parts.count >= 3 else { return nil }
        let alpha = parts.count >= 4 ? min(max(parts[3], 0), 1) : 1
        red = parts[0] * alpha + 255 * (1 - alpha)
        green = parts[1] * alpha + 255 * (1 - alpha)
        blue = parts[2] * alpha + 255 * (1 - alpha)
    }

    var color: Color { Color(.sRGB, red: red / 255, green: green / 255, blue: blue / 255) }

    /// Whether the device draws dark marks over this color. Measured over 20 colors in the side area of iPhone Duo on iOS 27.1: white up to 0.39 of the encoded red, green, and blue weighed for brightness, black from 0.41.
    var isLight: Bool { (0.2126 * red + 0.7152 * green + 0.0722 * blue) / 255 > 0.4 }

    /// Dark marks on a light color, white ones on a dark color.
    var foreground: Color { isLight ? .black : .white }
}

extension DeviceScreen {
    /// Whether the screen has a browser's items besides the system's status.
    var drawsBarItems: Bool { !isWebView && items.contains { $0.item.kind != "status" } }

    /// Whether the page goes on above and below its viewport, under a browser's items or a web view's status bar.
    var extendsPage: Bool { drawsBarItems || isWebView }

    /// The area the live page's host covers in a screen of `size` points: the viewport's width and x, filling its app's half, or the screen, vertically, so that the device's native glass lies over the live page. The measured `viewport` stays the page's logical viewport. Just the viewport where the page ends there.
    func liveDisplay(in size: CGSize) -> CGRect {
        guard extendsPage else { return viewport }
        let area = appRect ?? CGRect(origin: .zero, size: size)
        return CGRect(x: viewport.minX, y: area.minY, width: viewport.width, height: area.height).union(viewport)
    }
}

/// How one item of the device's browser goes from the bars expanded to the bars shrunk, matched by what it is, never by its place in the list.
private struct BarTrack: Identifiable {
    enum Role {
        /// The same item in both states.
        case still
        /// A band that changes its height.
        case band
        /// The one glass capsule (the address, or the panel that holds the field) that shrinks into the host and grows back, with the field's content carried along in it.
        case capsule
        /// An item only the expanded bars have, which fades out as it moves toward the capsule.
        case exit
        /// An item only the shrunk bars have, which fades in as it moves out of the capsule.
        case enter
    }

    let id: Int
    let role: Role
    var expanded: DeviceScreen.Item?
    var collapsed: DeviceScreen.Item?
    /// For the capsule: the expanded item whose text and symbols it carries, the field in a panel; nil when the capsule carries its own.
    var content: DeviceScreen.Item?

    /// The tracks of `expanded` items going to `collapsed` items: identical items stay, the bands match, the first panel or address becomes the first host, and the rest leave or arrive.
    static func make(expanded: [DeviceScreen.Item], collapsed: [DeviceScreen.Item]) -> [BarTrack] {
        var used = Set<Int>()
        let host = collapsed.firstIndex { $0.item.kind == "host" && !expanded.contains($0) }
        let capsule = host == nil ? nil : (expanded.firstIndex { $0.item.kind == "panel" } ?? expanded.firstIndex { $0.item.kind == "address" })
        let field = capsule.flatMap { expanded[$0].item.kind == "panel" ? expanded.firstIndex { $0.item.kind == "field" } : nil }
        var tracks: [BarTrack] = []
        for (index, item) in expanded.enumerated() where index != field {
            if index == capsule, let host {
                used.insert(host)
                tracks.append(BarTrack(id: tracks.count, role: .capsule, expanded: item, collapsed: collapsed[host], content: field.map { expanded[$0] }))
            } else if let same = collapsed.indices.first(where: { !used.contains($0) && collapsed[$0] == item }) {
                used.insert(same)
                tracks.append(BarTrack(id: tracks.count, role: .still, expanded: item, collapsed: collapsed[same]))
            } else if item.item.kind == "bar", let band = collapsed.indices.first(where: { !used.contains($0) && collapsed[$0].item.kind == "bar" }) {
                used.insert(band)
                tracks.append(BarTrack(id: tracks.count, role: .band, expanded: item, collapsed: collapsed[band]))
            } else {
                tracks.append(BarTrack(id: tracks.count, role: .exit, expanded: item))
            }
        }
        for (index, item) in collapsed.enumerated() where !used.contains(index) {
            tracks.append(BarTrack(id: tracks.count, role: .enter, collapsed: item))
        }
        return tracks
    }
}

/// The device's browser around the page, drawn in the screen's points: the page's own colors above and below its viewport, where the device's browser shows them, the status bar, and the bars' items, glass over those colors. The bars' state is one `progress` from expanded (0) to shrunk (1), animatable, so the address shrinks into the host in place as one capsule and every other item moves and fades with the same value. Only the shrunk address takes clicks, which expand the bars as in the device's browser.
struct DeviceBrowserView: View, Animatable {
    /// The screen with the bars expanded.
    let screen: DeviceScreen
    /// The same screen with the bars shrunk; the same as `screen` when its bars do not shrink.
    let collapsedScreen: DeviceScreen
    /// How far the bars have shrunk, 0 to 1.
    var progress: Double
    let style: DeviceBrowserStyle?
    let page: EngineDevicePage
    let host: String
    let canGoBack: Bool
    let canGoForward: Bool
    /// The screen's corner radii in the screen's own unscaled points; zero inside a frame.
    let corners: RectangleCornerRadii
    /// Where the status row's marks lie on a phone that was measured.
    let marks: DeviceTemplate.StatusMarks?
    /// Whether the status bar shows a screenshot's fixed values in place of this Mac's.
    let isScreenshot: Bool
    let expand: () -> Void
    @ObservedObject var mac = MacStatus.shared
    private var status: DeviceStatus { isScreenshot ? .screenshot : mac.status }
    @Environment(\.colorScheme) private var colorScheme

    private var background: DevicePageColor { DevicePageColor(css: page.backgroundColor) ?? .white }
    private var topBar: DevicePageColor? { DevicePageColor(css: page.topBarColor) }
    private var bottomBar: DevicePageColor? { DevicePageColor(css: page.bottomBarColor) }
    /// The color beside the page, under the time and the buttons there: a bar fixed at the page's edge on that side, such as its own sidebar, which reaches on to the screen's edge in a browser, or the page's background.
    private func side(left: Bool) -> DevicePageColor { (screen.drawsBarItems ? DevicePageColor(css: left ? page.leftBarColor : page.rightBarColor) : nil) ?? background }
    /// The color behind the status bar and the items above the viewport: a bar fixed at the page's top, or what the page shows there. Where the live page reaches above its viewport, its own background shows there until its content scrolls under.
    private var top: DevicePageColor {
        // A web view's fixed bar stops at the viewport, and the page's script sees nothing above it: the background is the nearest to what scrolls there.
        if screen.isWebView, screen.viewport.minY > 0, topBar != nil { return background }
        return (screen.drawsBarItems ? topBar : nil) ?? (screen.extendsPage && page.scrollY < 2 && screen.viewport.minY > 0 ? background : DevicePageColor(css: page.topColor) ?? background)
    }
    private var bottom: DevicePageColor { (screen.drawsBarItems ? bottomBar : nil) ?? DevicePageColor(css: page.bottomColor) ?? background }

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    /// The progress kept in 0...1.
    private var shrunk: Double { min(1, max(0, progress)) }

    /// The page's viewport at this progress.
    private var viewport: CGRect { Self.blend(screen.viewport, collapsedScreen.viewport, shrunk) }

    private static func blend(_ a: Double, _ b: Double, _ amount: Double) -> Double { a + (b - a) * amount }

    private static func blend(_ a: CGRect, _ b: CGRect, _ amount: Double) -> CGRect {
        CGRect(x: blend(a.minX, b.minX, amount), y: blend(a.minY, b.minY, amount), width: blend(a.width, b.width, amount), height: blend(a.height, b.height, amount))
    }

    /// 0 until `start`, 1 from `end`, and between them the share of the way.
    private static func ramp(_ value: Double, from start: Double = 0, to end: Double) -> Double {
        min(1, max(0, (value - start) / (end - start)))
    }

    var body: some View {
        GeometryReader { proxy in
            let amount = shrunk
            let tracks = BarTrack.make(expanded: screen.items, collapsed: collapsedScreen.items)
            ZStack(alignment: .topLeading) {
                // Around the live page, the page's background; around a page that ends at its viewport, its top color above and beside it and its bottom color below. The live page's own area is left unpainted, so that the page itself shows there, under the items' glass.
                if let app = screen.appRect {
                    // In a split view the screen's rest is the other app's; the gap between the halves is drawn last, over everything.
                    otherApp(beside: app, in: proxy.size)
                }
                let live = Self.blend(screen.liveDisplay(in: proxy.size), collapsedScreen.liveDisplay(in: proxy.size), amount)
                ScreenAroundPage(viewport: viewport, live: live, bounds: screen.appRect, below: false).fill((screen.extendsPage ? background : top).color, style: FillStyle(eoFill: false, antialiased: false))
                ScreenAroundPage(viewport: viewport, live: live, bounds: screen.appRect, below: true).fill((screen.extendsPage ? background : bottom).color, style: FillStyle(eoFill: false, antialiased: false))
                // The page's own sidebar, or its background, goes on beside the page for the screen's full height.
                let area = screen.appRect ?? CGRect(origin: .zero, size: proxy.size)
                side(left: true).color.frame(width: max(0, viewport.minX - area.minX), height: area.height).offset(x: area.minX, y: area.minY)
                side(left: false).color.frame(width: max(0, area.maxX - viewport.maxX), height: area.height).offset(x: viewport.maxX, y: area.minY)
                // A bar fixed at the page's edge reaches the screen's edge, over the live page's content.
                if screen.drawsBarItems {
                    Group {
                    if let topBar { topBar.color.frame(width: live.width, height: max(0, viewport.minY - live.minY)).offset(x: live.minX, y: live.minY) }
                    if let bottomBar { bottomBar.color.frame(width: live.width, height: max(0, live.maxY - viewport.maxY)).offset(x: live.minX, y: viewport.maxY) }
                    }
                    .allowsHitTesting(false)
                }
                // A phone's status row over the scrolled live page: material and top color, faded at its bottom edge. Only where the page covers the row. A bar fixed at the top reaches over the row in a browser and on a page that covers the screen, not in another web view.
                if let statusBar = screen.statusBar, screen.extendsPage, !screen.tintsBar, topBar == nil || (screen.isWebView && screen.viewport.minY > 0), page.scrollY > 0, live.minY <= statusBar.minY + 0.5 {
                    statusBackdrop
                        .frame(width: statusBar.width, height: statusBar.height)
                        .offset(x: statusBar.minX, y: statusBar.minY)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
                ForEach(tracks) { track in
                    trackView(track, tracks: tracks, size: proxy.size)
                }
                // Over the items, since a tablet's band reaches under the status bar.
                if let statusBar = screen.statusBar {
                    DeviceStatusRow(height: statusBar.height, isPad: screen.isPad, app: screen.drawsBarItems ? "Safari" : nil, marks: marks, status: status, foreground: screen.tintsBar ? inkColor : top.foreground)
                        .frame(width: statusBar.width, height: statusBar.height)
                        .offset(x: statusBar.minX, y: statusBar.minY)
                }
                // In a split view, the opaque gap between the halves, which also rounds each half's inner corners, covers the page, bars, and unused half beneath.
                if let app = screen.appRect {
                    SplitGapShape(half: app, radius: 27).fill(Color.black, style: FillStyle(eoFill: true))
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipShape(UnevenRoundedRectangle(cornerRadii: corners, style: .continuous))
        }
        .accessibilityHidden(true)
        .task(id: isScreenshot) { if !isScreenshot { await mac.follow() } }
    }

    /// One oversized glass panel, padded past the veil's bounds so its bevel is masked away, fading to clear at the bottom. The device's veil only blurs, while the glass lightens what is dark, so the page's own color goes over it there.
    @ViewBuilder private var statusBackdrop: some View {
        let glass = ZStack {
            if #available(macOS 26, *) {
                Color.clear.glassEffect(.regular, in: Rectangle())
            } else {
                Rectangle().fill(.regularMaterial)
            }
            if !top.isLight { top.color.opacity(0.8) }
        }
        glass
            .environment(\.colorScheme, top.isLight ? .light : .dark)
            .padding(-20)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0),
                        .init(color: .black.opacity(0.96), location: 0.38),
                        .init(color: .black.opacity(0.78), location: 0.58),
                        .init(color: .black.opacity(0.25), location: 0.80),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
    }

    /// The unused half of a split stays blank and ignores input.
    private func otherApp(beside app: CGRect, in size: CGSize) -> some View {
        let gap = size.width - 2 * app.width
        return Rectangle().fill(Color(nsColor: .windowBackgroundColor))
            .environment(\.colorScheme, .dark)
            .frame(width: app.width, height: app.height)
            .offset(x: app.minX == 0 ? app.maxX + gap : 0, y: app.minY)
            .allowsHitTesting(false)
    }

    /// An item's glass in `shape`: the system's glass on macOS 26 and later, over whatever lies behind it in the screen (the live page, and the page's colors beside it), else the system material. The glass is a layer of its own behind the item's marks, which are drawn over it and never inside it, and it never lies over other glass.
    @ViewBuilder private func glassShape<S: Shape>(_ shape: S) -> some View {
        if #available(macOS 26, *) {
            Color.clear.glassEffect(.regular, in: shape)
        } else {
            shape.fill(.regularMaterial)
        }
    }

    /// The host's capsule: the text at its natural size, the capsule growing around it from the item's width, centered on the item, and kept inside the viewport less a margin, where a longer host is cut.
    private func hostItem(_ entry: DeviceScreen.Item, ink: Color) -> some View {
        let small = entry.rect.height < 28
        let inset: CGFloat = small ? 10 : 20
        let limit = max(entry.rect.width, viewport.width - 32)
        let label = Text(host)
            .font(.system(size: small ? 10 : 12, weight: .medium))
            .foregroundStyle(ink)
            .lineLimit(1)
        return ViewThatFits(in: .horizontal) {
            label.fixedSize(horizontal: true, vertical: false)
            label.truncationMode(.middle)
        }
        .padding(.horizontal, inset)
        .frame(minWidth: entry.rect.width, minHeight: entry.rect.height, maxHeight: entry.rect.height)
        .background { glassShape(Capsule()) }
        .contentShape(Capsule())
        .onTapGesture(perform: expand)
        .frame(width: limit)
    }

    /// The color behind an item: the page's background beside the page, else the page's top color above the screen's middle and its bottom color below.
    private func backdrop(_ item: DeviceScreen.Item) -> DevicePageColor {
        if item.rect.midX < viewport.minX { return side(left: true) }
        if item.rect.midX > viewport.maxX { return side(left: false) }
        return item.rect.midY < screen.viewport.midY ? top : bottom
    }

    /// The color of the marks over glass, which iOS keeps for the appearance over every page color, from white to pure blue.
    private var inkColor: Color { colorScheme == .dark ? .white : .black }

    /// The item at `entry`'s place.
    private func placed<Content: View>(_ rect: CGRect, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }

    @ViewBuilder private func trackView(_ track: BarTrack, tracks: [BarTrack], size: CGSize) -> some View {
        let amount = shrunk
        let capsule = tracks.first { $0.role == .capsule }
        let collapsedCapsule = capsule?.collapsed.map { hostRect($0) }
        switch track.role {
        case .still:
            if let entry = track.expanded { placed(entry.rect) { itemView(entry) } }
        case .band:
            if let from = track.expanded, let to = track.collapsed {
                let rect = Self.blend(from.rect, to.rect, amount)
                placed(rect) { itemView(from) }
            }
        case .capsule:
            capsuleView(track, amount: amount)
        case .exit:
            // The capsule is the only address label that moves; another one fades with the bars' bands instead of travelling beside it.
            if let entry = track.expanded, capsule == nil || !Self.isAddressLabel(entry) {
                departing(entry, amount: amount, around: capsule?.expanded?.rect, toward: collapsedCapsule.map { CGPoint(x: $0.midX, y: $0.midY) }, size: size)
            }
        case .enter:
            if let entry = track.collapsed, capsule == nil || !Self.isAddressLabel(entry) {
                departing(entry, amount: 1 - amount, around: collapsedCapsule, toward: capsule?.expanded.map { CGPoint(x: $0.rect.midX, y: $0.rect.midY) }, size: size)
            }
        }
    }

    private static func isAddressLabel(_ entry: DeviceScreen.Item) -> Bool {
        ["address", "field", "host", "panel"].contains(entry.item.kind)
    }

    /// An item that leaves (`amount` rising from 0) or arrives (`amount` falling to 0): it fades, a button also shrinks, and it moves toward `target`, the capsule's other place, if it lies beside `capsule`, else down or up to the screen's nearer edge.
    @ViewBuilder private func departing(_ entry: DeviceScreen.Item, amount: Double, around capsule: CGRect?, toward target: CGPoint?, size: CGSize) -> some View {
        let kind = entry.item.kind
        let rounded = kind == "button" || kind == "stack"
        let opacity = 1 - Self.ramp(amount, to: rounded ? 0.75 : 0.5)
        if opacity > 0.001 {
            let rect = entry.rect
            let overlap = capsule.map { min(rect.maxY, $0.maxY) - max(rect.minY, $0.minY) } ?? 0
            let beside = capsule.map { overlap > rect.height / 2 && (rect.maxX <= $0.minX + 1 || rect.minX >= $0.maxX - 1) } ?? false
            let moved = CGFloat(amount)
            let edge: CGFloat = rect.midY > size.height / 2 ? 1 : -1
            let dx: CGFloat = beside ? ((target?.x ?? rect.midX) - rect.midX) * 0.5 * moved : 0
            let dy: CGFloat = beside ? ((target?.y ?? rect.midY) - rect.midY) * 0.5 * moved : edge * min(28, rect.height * 0.7) * moved
            itemView(entry)
                .frame(width: rect.width, height: rect.height)
                .scaleEffect(rounded ? 1 - 0.45 * moved : 1, anchor: .center)
                .opacity(opacity)
                .offset(x: rect.minX + dx, y: rect.minY + dy)
                .allowsHitTesting(false)
        }
    }

    /// Where the shrunk host's capsule lies: its item's place, the capsule growing around the host's text from the item's width, centered on the item, and kept inside the viewport less a margin, where a longer host is cut.
    private func hostRect(_ entry: DeviceScreen.Item) -> CGRect {
        let small = entry.rect.height < 28
        let inset: CGFloat = small ? 10 : 20
        let text = ceil((host as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: small ? 10 : 12, weight: .medium)]).width)
        let limit = max(entry.rect.width, collapsedScreen.viewport.width - 32)
        let width = min(limit, max(entry.rect.width, text + 2 * inset))
        return CGRect(x: entry.rect.midX - width / 2, y: entry.rect.minY, width: width, height: entry.rect.height)
    }

    /// The one glass capsule: it shrinks from the address (or the panel) into the host and grows back in place, its shape, text and symbols all following `amount`. The text is one label whose size and room follow the capsule; the page menu and reload, and the field's recess, fade out early.
    @ViewBuilder private func capsuleView(_ track: BarTrack, amount: Double) -> some View {
        if let from = track.expanded, let to = track.collapsed {
            let end = hostRect(to)
            let rect = Self.blend(from.rect, end, amount)
            let carried = track.content ?? from
            let contentRect = Self.blend(carried.rect, end, amount)
            let small = to.rect.height < 28
            let marks = inkColor
            let startRadius = from.item.cornerRadius.map { CGFloat($0) } ?? from.rect.height / 2
            let radius = min(rect.height / 2, CGFloat(Self.blend(Double(startRadius), Double(end.height / 2), amount)))
            let corners: RoundedCornerStyle = radius >= rect.height / 2 - 0.5 ? .circular : .continuous
            let fontSize = CGFloat(Self.blend(Double((carried.rect.height * 0.345).rounded()), small ? 10 : 12, amount))
            let textInset = CGFloat(Self.blend(48, small ? 10 : 20, amount))
            let early = 1 - Self.ramp(amount, to: 0.35)
            placed(rect) { glassShape(RoundedRectangle(cornerRadius: radius, style: corners)) }
            ZStack {
                if track.content != nil {
                    // The field only tints the panel, as a recess, and is never glass over glass.
                    Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05)).opacity(early)
                }
                // The domain takes its full width once the capsule has grown around it; only a host longer than the capsule's limit is cut.
                let label = Text(host).font(.system(size: fontSize, weight: .medium)).foregroundStyle(marks).lineLimit(1)
                ViewThatFits(in: .horizontal) {
                    label.fixedSize(horizontal: true, vertical: false)
                    label.truncationMode(.middle)
                }
                .padding(.horizontal, textInset)
                addressMarks(ink: marks).opacity(early)
            }
            .frame(width: contentRect.width, height: contentRect.height)
            .offset(x: contentRect.minX, y: contentRect.minY)
            .allowsHitTesting(false)
            // Only the shrunk capsule takes the click that expands the bars.
            placed(rect) { Color.clear.contentShape(RoundedRectangle(cornerRadius: radius, style: corners)).onTapGesture(perform: expand) }
                .allowsHitTesting(amount > 0.5)
        }
    }

    @ViewBuilder private func itemView(_ entry: DeviceScreen.Item) -> some View {
        let item = entry.item
        let ink = screen.isWebView ? backdrop(entry).foreground : inkColor
        switch item.kind {
        case "status":
            DeviceStatusColumn(status: status, foreground: backdrop(entry).foreground)
        case "clock":
            TimelineView(.everyMinute) { context in
                Text(status.time(context.date)).font(.system(size: 16, weight: .semibold)).monospacedDigit().fixedSize()
            }
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case "wifi":
            DeviceStatusRing(status: status, foreground: ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case "button":
            glassShape(Circle())
                .overlay(symbol(item.symbol, size: 21.5, ink: ink, enabled: isEnabled(item.action)))
        case "stack":
            glassShape(Capsule())
                .overlay(VStack(spacing: 0) {
                    ForEach(item.symbols ?? [], id: \.self) { symbol($0, size: 21.5, ink: ink, enabled: true).frame(height: 54) }
                }.fixedSize())
        case "address":
            glassShape(Capsule())
                .overlay(addressContent(ink: ink, height: entry.rect.height))
        case "field":
            // The panel behind it is the glass; the field only tints it, as a recess, and is never glass over glass.
            Capsule().fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05))
                .overlay(addressContent(ink: ink, height: entry.rect.height))
        case "host":
            hostItem(entry, ink: ink)
        case "panel":
            glassShape(RoundedRectangle(cornerRadius: item.cornerRadius ?? 24, style: .continuous))
        case "toolbar":
            toolbar(item, ink: ink, entry: entry)
        case "bar":
            // A tablet's or an unfolded device's band is the system's material, a backdrop of its own over the live page, so that its controls' glass does not lie over glass.
            // The live page runs under it, so the band is half translucent and the page shows through as it scrolls, as under iOS's own band.
            Rectangle().fill(.bar).opacity(0.5)
        default:
            EmptyView()
        }
    }

    private func isEnabled(_ action: String?) -> Bool {
        switch action {
        case "back": return canGoBack
        case "forward": return canGoForward
        default: return true
        }
    }

    private func symbol(_ name: String?, size: CGFloat, weight: Font.Weight = .medium, ink: Color, enabled: Bool) -> some View {
        Image(systemName: name ?? "circle")
            .font(.system(size: size, weight: weight))
            .foregroundStyle(enabled ? ink : ink.opacity(0.3))
    }

    /// The address capsule's page menu at the leading end and reload at the trailing end.
    private func addressMarks(ink: Color) -> some View {
        HStack {
            PageMenuMark().fill(ink).frame(width: 16.4, height: 12.5)
            Spacer()
            symbol("arrow.clockwise", size: 16.5, ink: ink, enabled: true)
        }
        .padding(.leading, 17.2)
        .padding(.trailing, 14)
    }

    /// The page menu at the leading end, the page's host in the middle, and reload at the trailing end.
    private func addressContent(ink: Color, height: CGFloat) -> some View {
        ZStack {
            Text(host)
                .font(.system(size: (height * 0.345).rounded(), weight: .medium))
                .foregroundStyle(ink)
                .lineLimit(1)
                .padding(.horizontal, 48)
            addressMarks(ink: ink)
        }
        .frame(height: height)
    }

    /// The toolbar's symbols, the first and last at their insets and the rest spread evenly between them.
    private func toolbar(_ item: DeviceBrowserStyle.Item, ink: Color, entry: DeviceScreen.Item) -> some View {
        let width = entry.rect.width
        let symbols = item.symbols ?? []
        let insets = item.symbolInsets ?? [22, 22]
        let first = insets.first ?? 22, last = width - (insets.last ?? 22)
        let step = symbols.count > 1 ? (last - first) / Double(symbols.count - 1) : 0
        let actions = item.actions ?? []
        return ZStack {
            if item.glass != false { glassShape(Capsule()) }
            GeometryReader { proxy in
                ForEach(Array(symbols.enumerated()), id: \.offset) { index, name in
                    symbol(name, size: 19, weight: .regular, ink: ink, enabled: isEnabled(index < actions.count ? actions[index] : nil))
                        .position(x: first + step * Double(index), y: proxy.size.height / 2)
                }
            }
        }
    }
}

/// The band of a split screen that the two halves share, filled even-odd: the band less the two halves, each rounded at its inner corners only, so the gap curves out at the top and bottom. `half` is one half's rectangle in the screen's points.
private struct SplitGapShape: Shape {
    let half: CGRect
    let radius: CGFloat

    func path(in full: CGRect) -> Path {
        var path = Path(CGRect(x: 0, y: half.minY, width: full.width, height: half.height))
        let left = CGRect(x: 0, y: half.minY, width: half.width, height: half.height)
        let right = CGRect(x: full.width - half.width, y: half.minY, width: half.width, height: half.height)
        path.addPath(UnevenRoundedRectangle(bottomTrailingRadius: radius, topTrailingRadius: radius, style: .continuous).path(in: left))
        path.addPath(UnevenRoundedRectangle(topLeadingRadius: radius, bottomLeadingRadius: radius, style: .continuous).path(in: right))
        return path
    }
}

/// The screen's part above the viewport's bottom edge (`below` false) or below it (`below` true), less `live`, the area the live page's host covers, which stays unpainted. Made of rectangles that never overlap or reach into `live`, and filled without antialiasing, so that no edge shared with the live page leaves a faint seam over the glass.
private struct ScreenAroundPage: Shape {
    let viewport: CGRect
    /// The area the live page covers: the viewport, or more where the device's bars lie over the page.
    let live: CGRect
    /// The part of the screen the page's app has in a split view, or nil for the whole screen.
    var bounds: CGRect?
    let below: Bool

    func path(in full: CGRect) -> Path {
        let rect = bounds ?? full
        let band = below ? CGRect(x: rect.minX, y: viewport.maxY, width: rect.width, height: max(0, rect.maxY - viewport.maxY))
                         : CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(0, viewport.maxY - rect.minY))
        guard band.width > 0, band.height > 0 else { return Path() }
        let hole = band.intersection(live)
        guard !hole.isNull, !hole.isEmpty else { return Path(band) }
        var path = Path()
        // Above, below, left of and right of the hole: four rectangles that share edges only.
        let parts = [
            CGRect(x: band.minX, y: band.minY, width: band.width, height: hole.minY - band.minY),
            CGRect(x: band.minX, y: hole.maxY, width: band.width, height: band.maxY - hole.maxY),
            CGRect(x: band.minX, y: hole.minY, width: hole.minX - band.minX, height: hole.height),
            CGRect(x: hole.maxX, y: hole.minY, width: band.maxX - hole.maxX, height: hole.height)
        ]
        for part in parts where part.width > 0 && part.height > 0 { path.addRect(part) }
        return path
    }
}

/// The page menu's mark in the device's address bar: three lines, the last one shorter.
private struct PageMenuMark: Shape {
    func path(in rect: CGRect) -> Path {
        let line: CGFloat = 2, step = (rect.height - line) / 2
        return Path { path in
            for (index, share) in [1, 1, 0.69].enumerated() {
                path.addRoundedRect(in: CGRect(x: rect.minX, y: rect.minY + step * CGFloat(index), width: rect.width * share, height: line), cornerSize: CGSize(width: 1, height: 1))
            }
        }
    }
}

/// The camera's place on a simulated device without a frame image, in the device's upright screen: the cutout that the Simulator draws over the page. One that touches the screen's top edge is a notch, with small outward curves at that edge; any other is a capsule.
struct DeviceCamera: Shape {
    let camera: DeviceTemplate.Rect
    /// The upright screen's size.
    let screen: DeviceTemplate.Size
    let isLandscape: Bool
    let isReversed: Bool

    func path(in rect: CGRect) -> Path {
        let box = CGRect(x: camera.x, y: camera.y, width: camera.width, height: camera.height)
        let upright: Path
        if camera.y > 0 {
            upright = Path(roundedRect: box, cornerRadius: min(box.width, box.height) / 2, style: .circular)
        } else {
            let ear: CGFloat = 4.75, radius: CGFloat = 21
            upright = Path { path in
                path.move(to: CGPoint(x: box.minX, y: 0))
                path.addArc(tangent1End: CGPoint(x: box.minX + ear, y: 0), tangent2End: CGPoint(x: box.minX + ear, y: box.maxY), radius: ear)
                path.addArc(tangent1End: CGPoint(x: box.minX + ear, y: box.maxY), tangent2End: CGPoint(x: box.midX, y: box.maxY), radius: radius)
                path.addArc(tangent1End: CGPoint(x: box.maxX - ear, y: box.maxY), tangent2End: CGPoint(x: box.maxX - ear, y: 0), radius: radius)
                path.addArc(tangent1End: CGPoint(x: box.maxX - ear, y: 0), tangent2End: CGPoint(x: box.maxX, y: 0), radius: ear)
                path.closeSubpath()
            }
        }
        guard isLandscape else { return upright }
        // Clockwise, the top edge goes to the right; counterclockwise, to the left.
        return upright.applying(isReversed ? CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: screen.width) : CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: screen.height, ty: 0))
    }
}

/// The device's status bar: the time at the leading end and the cellular, Wi-Fi, and battery marks at the trailing end, in the color that reads over the page's top color.
struct DeviceStatusRow: View {
    let height: CGFloat
    /// Whether the device is an iPad, whose row also has the date and the name of `app`.
    let isPad: Bool
    let app: String?
    let marks: DeviceTemplate.StatusMarks?
    let status: DeviceStatus
    let foreground: Color

    /// The middle of a phone's marks in a row `height` high.
    static func middle(_ height: CGFloat) -> CGFloat { min(height, 64) * 0.52 + 0.35 }

    var body: some View {
        TimelineView(.everyMinute) { context in
            if isPad { pad(context.date) } else if height <= 20 { classic(context.date) } else { phone(status.time(context.date)) }
        }
        .foregroundStyle(foreground)
    }

    /// An iPad's row, as the Simulator shows it on iOS 27.0: the time with AM or PM, the date and the app's name.
    private func pad(_ date: Date) -> some View {
        HStack(spacing: 0) {
            Group {
                Text(status.padTime(date)).padding(.trailing, 11)
                Text(DeviceStatus.day(date)).padding(.trailing, 11)
                if let app { Text(app).fontWeight(.bold) }
            }
            .offset(y: -0.5)
            Spacer(minLength: 0)
            DeviceWiFiMark(bars: status.wifiBars, foreground: foreground, size: 13.6).padding(.trailing, 4).offset(y: 0.5)
            DeviceBatteryMark(status: status, foreground: foreground, width: 27, height: 12)
        }
        .font(.system(size: 14))
        .lineLimit(1)
        .padding(.leading, 25)
        .padding(.trailing, 26)
        .frame(height: height)
        .offset(y: -0.25)
    }

    /// The 20-point row of an iPhone with a Home button, as the Simulator shows it on iOS 27.0: the signal, the carrier and Wi-Fi, the time in the middle, and the battery. Without cellular service the carrier leads the row.
    private func classic(_ date: Date) -> some View {
        ZStack {
            HStack(spacing: 0) {
                if status.cellularBars != nil {
                    DeviceSignalMark(bars: status.cellularBars, foreground: foreground, size: 2.85).offset(y: 3.5).padding(.trailing, 4)
                }
                Text(verbatim: "Carrier").font(.system(size: 12)).fixedSize().padding(.trailing, 2.3)
                DeviceWiFiMark(bars: status.wifiBars, foreground: foreground, size: 13.3).offset(y: -0.25)
                Spacer(minLength: 0)
                DeviceBatteryMark(status: status, foreground: foreground, width: 25)
            }
            .padding(.leading, 6.5)
            .padding(.trailing, 5.5)
            Text(status.padTime(date)).font(.system(size: 12, weight: .semibold)).fixedSize()
        }
        .frame(height: height)
    }

    /// The marks of iPhone 17 in iOS 27.0, from the nearer side of a screen `width` wide, for a phone without its own.
    private static func marks(_ width: CGFloat, _ height: CGFloat) -> DeviceTemplate.StatusMarks {
        let y = middle(height)
        return DeviceTemplate.StatusMarks(time: .init(x: 74, y: y + 0.3, size: 17), signal: .init(x: width - 107.1, y: y + 5.5, size: 3.6),
                                          wifi: .init(x: width - 79.2, y: y + 0.3, size: 17.2), battery: .init(x: width - 47, y: y, size: 29))
    }

    private func phone(_ time: String) -> some View {
        GeometryReader { proxy in
            let marks = marks ?? Self.marks(proxy.size.width, height)
            Text(time).font(.system(size: marks.time.size, weight: .semibold)).monospacedDigit().fixedSize().position(x: marks.time.x, y: marks.time.y)
            if let signal = marks.signal {
                DeviceSignalMark(bars: status.cellularBars, foreground: foreground, size: signal.size)
                    .position(x: signal.x, y: signal.y)
            }
            DeviceWiFiMark(bars: status.wifiBars, foreground: foreground, size: marks.wifi.size).position(x: marks.wifi.x, y: marks.wifi.y)
            DeviceBatteryMark(status: status, foreground: foreground, width: marks.battery.size).position(x: marks.battery.x, y: marks.battery.y)
        }
    }
}

/// The preview's settings over the device, centered as the device is: which device and how it is folded, its size and scale, Rotate, and one menu for everything set less often. The controls keep their order and place at every width; a narrow pane drops only the size's words and then moves Rotate into the menu. The control that turned the preview on turns it off, as does the menu, so no second Close stands beside the tools' own.
struct DevicePreviewBar: View {
    @ObservedObject var settings: DeviceSimulationSettings
    let windowModel: BrowserWindowModel
    let tab: Tab
    let frame: DeviceFrames.Frame?
    /// The scale the pane shows the device at, or nil for tools that share the page's view, where only the user agent and the width follow the device.
    let scale: Double?
    let sharesPage: Bool
    /// The room a split view pane's close control and the agents indicator take at the pane's top corners. The larger one stays free on both sides, so that the bar stays centered.
    var cornerClearance: CGFloat = 0

    /// The tools' strip's, so that the two line up side by side.
    static let height = DevToolsControlStrip.height

    var body: some View {
        if let template = settings.template, let orientation = settings.orientation {
            ViewThatFits(in: .horizontal) {
                row(template, orientation, showsSize: true, showsRotate: true)
                row(template, orientation, showsSize: false, showsRotate: true)
                row(template, orientation, showsSize: false, showsRotate: false)
            }
            .padding(.horizontal, cornerClearance + 3)
            .frame(maxWidth: .infinity)
            .frame(height: Self.height)
            .onAppear { if !sharesPage { DeviceFrames.shared.watchFolder() } }
            .onReceive(DeviceFrames.shared.objectWillChange) {
                guard !sharesPage, settings.showsFrame else { return }
                if frame != DeviceFrames.shared.frame(for: settings.frameID, landscape: settings.showsLandscape) {
                    settings.objectWillChange.send()
                }
            }
        }
    }

    private func row(_ template: DeviceTemplate, _ orientation: DeviceTemplate.Orientation, showsSize: Bool, showsRotate: Bool) -> some View {
        HStack(spacing: 6) {
            Menu { deviceItems(template) } label: {
                menuLabel(symbol: template.kind == "tablet" ? "ipad" : "iphone") {
                    Text(settings.shownMode.map { "\(template.name) \u{00B7} \(DeviceSimulationSettings.title(ofMode: $0.id))" } ?? template.name)
                }
                .help(localized("Device"))
            }
            .archMenu(size: .small)
            .fixedSize()
            if sharesPage {
                if showsSize { sizeText(orientation).help(localized("Screen Size")) }
            } else {
                Menu { zoomItems } label: {
                    menuLabel {
                        HStack(spacing: 6) {
                            if showsSize { sizeText(orientation) }
                            Text(scaleTitle).monospacedDigit()
                        }
                    }
                    .help(localized("Scale"))
                }
                .archMenu(size: .small)
                .fixedSize()
            }
            if showsRotate, hasRotate(template) {
                // Rotate Left turns the device counterclockwise and Rotate Right clockwise; the turn it shows is pressed, and pressing it again turns the device upright.
                HStack(spacing: ArchButtonSize.iconSpacing) {
                    ArchIconButton(symbol: "rotate.left", label: localized("Rotate Left"), size: .small, isOn: settings.isTurned(.counterclockwise)) {
                        settings.rotate(.counterclockwise)
                    }
                    ArchIconButton(symbol: "rotate.right", label: localized("Rotate Right"), size: .small, isOn: settings.isTurned(.clockwise)) {
                        settings.rotate(.clockwise)
                    }
                }
                .disabled(!settings.canRotate)
            }
            Menu { moreItems(template, listsRotate: !showsRotate) } label: {
                ArchMenuIcon(symbol: "ellipsis", size: .small)
            }
            .archMenu(size: .small)
            .fixedSize()
            .help(localized("Preview Settings"))
            .accessibilityLabel(localized("Preview Settings"))
        }
    }

    private func sizeText(_ orientation: DeviceTemplate.Orientation) -> some View {
        Text(verbatim: "\(Int(orientation.screen.width)) \u{00D7} \(Int(orientation.screen.height))")
            .font(.system(size: 12))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize()
    }

    /// A menu's title with an arrow that tells it from plain text, and for the device's own menu the device's symbol.
    private func menuLabel(symbol: String? = nil, @ViewBuilder title: () -> some View) -> some View {
        ArchMenuLabel {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .medium)).accessibilityHidden(true) }
                title()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).accessibilityHidden(true)
            }
        }
    }

    private func hasRotate(_ template: DeviceTemplate) -> Bool { !sharesPage || template.modes != nil }

    private func showsBrowserMenus(_ template: DeviceTemplate) -> Bool {
        settings.displayMode == .browser && (!settings.showsLandscape || template.modes != nil)
    }

    /// How the device is folded, for one that folds, then the devices.
    @ViewBuilder private func deviceItems(_ template: DeviceTemplate) -> some View {
        if let modes = template.modes {
            Section(template.name) {
                ForEach(modes) { mode in
                    Toggle(DeviceSimulationSettings.title(ofMode: mode.id), isOn: Binding(get: { settings.shownMode?.id == mode.id }, set: { if $0 { settings.mode = mode.id } }))
                }
            }
        }
        ForEach(DeviceSimulationControls.groups(of: settings.templates), id: \.title) { group in
            Section(group.title) {
                ForEach(group.templates) { candidate in
                    Toggle(candidate.name, isOn: Binding(get: { candidate.id == template.id }, set: { if $0 { settings.templateID = candidate.id } }))
                }
            }
        }
    }

    private var scaleTitle: String { scale.map(Self.percent) ?? localized("Fit") }

    @ViewBuilder private var zoomItems: some View {
        Toggle(localized("Fit"), isOn: Binding(get: { settings.zoom == 0 }, set: { if $0 { settings.zoom = 0 } }))
        ForEach([0.5, 0.75, 1.0], id: \.self) { zoom in
            Toggle(Self.percent(zoom), isOn: Binding(get: { settings.zoom == zoom }, set: { if $0 { settings.zoom = zoom } }))
        }
    }

    static func percent(_ scale: Double) -> String {
        "\(Int((scale * 100).rounded()))%"
    }

    /// What is set once and kept: how the page shows on the device, the device's browser, its frame, and turning the preview off.
    @ViewBuilder private func moreItems(_ template: DeviceTemplate, listsRotate: Bool) -> some View {
        if sharesPage {
            Text(localized("WebKit follows the device\u{2019}s user agent and width."))
        } else {
            ForEach(DeviceDisplayMode.allCases, id: \.self) { mode in
                Toggle(mode.title, isOn: Binding(get: { settings.displayMode == mode }, set: { if $0 { settings.displayMode = mode } }))
            }
            if showsBrowserMenus(template) {
                Divider()
                if settings.layouts.count > 1 {
                    Menu(localized("Address Bar: \(DeviceSimulationSettings.title(ofLayout: settings.shownLayoutID))")) {
                        ForEach(settings.layouts, id: \.self) { id in
                            Toggle(DeviceSimulationSettings.title(ofLayout: id), isOn: Binding(get: { settings.shownLayoutID == id }, set: { if $0 { settings.layoutID = id } }))
                        }
                    }
                }
                if let shown = settings.style {
                    Menu(localized("Browser Version: \(shown.name)")) {
                        ForEach(settings.styles) { style in
                            Toggle(style.name, isOn: Binding(get: { shown.id == style.id }, set: { if $0 { settings.styleID = style.id } }))
                        }
                    }
                }
            }
        }
        if listsRotate, hasRotate(template) {
            Divider()
            Toggle(localized("Rotate Left"), isOn: Binding(get: { settings.isTurned(.counterclockwise) }, set: { _ in settings.rotate(.counterclockwise) }))
                .disabled(!settings.canRotate)
            Toggle(localized("Rotate Right"), isOn: Binding(get: { settings.isTurned(.clockwise) }, set: { _ in settings.rotate(.clockwise) }))
                .disabled(!settings.canRotate)
        }
        if !sharesPage {
            Divider()
            Toggle(localized("Screenshot Mode"), isOn: $settings.showsScreenshotStatus)
            Menu(localized("Device Frame")) {
                // Turned on without an image, it asks about the download again.
                Toggle(localized("Show Device Frame"), isOn: $settings.showsFrame)
                Divider()
                if DeviceFrames.shared.hasMissingFrames(for: settings.templates) {
                    Button(localized("Download Missing Frames\u{2026}")) { DeviceFrameQuestion.ask(for: tab, settings: settings, windowModel: windowModel) }
                    Button(localized("Download It Yourself")) { windowModel.openTab(url: DeviceFrameQuestion.bezelsPage) }
                }
                Button(localized("Show Frames Folder")) { DeviceFrames.shared.revealFolder() }
            }
        }
        Divider()
        Button(localized("Close Device Preview")) { settings.isOn = false }
    }
}

/// Arch's question about the device frames it has no images of, on the card every question about a page uses (`PanePromptLayer`), which leaves the preview working. It covers every template, so it is answered once.
@MainActor enum DeviceFrameQuestion {
    static let bezelsPage = URL(string: "https://developer.apple.com/design/resources/#product-bezels")!
    static let agreement = URL(string: "https://developer.apple.com/app-store/marketing/guidelines/#download-agreement")!

    static func ask(for tab: Tab, settings: DeviceSimulationSettings, windowModel: BrowserWindowModel) {
        let session = windowModel.session
        guard session.prompts.waiting[tab.id]?.contains(where: { $0.content.kind == .deviceFrames }) != true else { return }
        let needsModel = !windowModel.canStartAgentTask
        let content = PromptContent(kind: .deviceFrames, identity: PromptIdentity(icon: NSApp?.applicationIconImage.map(PromptIcon.image) ?? .symbol("macwindow"), name: "Arch", isSecure: false),
                                    glyph: .symbol("iphone", tint: .accent, label: localized("Device Frame")),
                                    title: localized("Add device frames?"),
                                    message: needsModel
                                        ? localized("See the page inside the real device. If you agree to Apple\u{2019}s license and connect a model, an agent downloads them all.")
                                        : localized("See the page inside the real device. If you agree to Apple\u{2019}s license, an agent downloads them all."),
                                    buttons: [PromptButton(id: "license", title: localized("View License"), isAlternative: true),
                                              PromptButton(id: "without", title: localized("Go Without")),
                                              PromptButton(id: "download", title: localized("Agree and Download"))],
                                    defaultButtonID: "download", cancelButtonID: "without", blocksPage: false, wrapsTitle: true)
        session.enqueuePrompt(content, for: tab) { [weak tab, weak windowModel] response in
            guard let tab, let windowModel else { return }
            switch response.buttonID {
            case "download": download(for: tab, settings: settings, windowModel: windowModel)
            case "without": settings.showsFrame = false
            case "license":
                // The question waits on its tab for the user's return from the license.
                ask(for: tab, settings: settings, windowModel: windowModel)
                windowModel.openTab(url: agreement)
            default: break
            }
        }
    }

    static func withdraw(from tab: Tab, in windowModel: BrowserWindowModel) {
        windowModel.session.prompts.dismiss(tabID: tab.id) { $0 == .deviceFrames }
    }

    private static func download(for tab: Tab, settings: DeviceSimulationSettings, windowModel: BrowserWindowModel) {
        let frames = DeviceFrames.shared
        do {
            try frames.prepareFolder()
        } catch {
            let notice = TabPromptContent.notice(title: localized("Arch couldn\u{2019}t create the frames folder."), detail: error.localizedDescription, identity: PromptSiteIdentity.make(for: tab.url, in: tab))
            windowModel.session.enqueuePrompt(notice, for: tab) { _ in }
            return
        }
        guard frames.hasMissingFrames(for: settings.templates) else { return }
        settings.hasAcceptedFrameLicense = true
        settings.showsFrame = true
        windowModel.startAgentTask(agentTask(folder: frames.folder))
    }

    /// The task as the user's own message, so it stays short: a rule for the file names instead of a line for each of the catalog's devices, whose IDs follow it.
    static func agentTask(folder: URL) -> String {
        [
            localized("Download the device frames I don’t have yet from Product Bezels on \(bezelsPage.absoluteString). I agreed to Apple’s license for these bezels, so don’t ask about it again. Skip and report any different agreement."),
            localized("Get each iPhone and iPad once, as “Photoshop, PNG”. Copy the original upright PNG to \(folder.path) and name it after the device in lowercase with hyphens, such as ipad-pro-11-inch-3rd-generation-portrait.png. Keep the files that are already there."),
            localized("iPhone Duo needs four: iphone-duo-portrait.png and iphone-duo-landscape.png from Outer Closed, and iphone-duo-unfolded-portrait.png and iphone-duo-unfolded-landscape.png from the inner screen."),
            localized("Then eject the images you mounted, remove your temporary downloads and tell me what is still missing.")
        ].joined(separator: "\n\n")
    }
}

/// The strip's Device Preview toggle, for tools whose own toolbar does not show one beside Select an Element (`EngineDevTools.showsDevicePreviewToggle`), as when the private API flags keep Arch's scripts out of the tools. The preview's own settings show in the page pane.
struct DeviceSimulationControls: View {
    /// The settings of the tools the strip belongs to (`DeviceSimulationSettings.forTools(_:)`).
    @ObservedObject var settings: DeviceSimulationSettings

    var body: some View {
        ArchIconButton(symbol: "iphone", label: localized("Device Preview"), size: .small, isOn: settings.isOn) { settings.isOn.toggle() }
    }

    /// The device menu's sections: phones, then tablets, each in the templates' order.
    static func groups(of templates: [DeviceTemplate]) -> [(title: String, templates: [DeviceTemplate])] {
        [("iPhone", templates.filter { $0.kind == "phone" }), ("iPad", templates.filter { $0.kind == "tablet" })].filter { !$0.templates.isEmpty }
    }
}
