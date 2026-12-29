// Device simulation for Chromium's developer tools: device templates measured in the device's own browser (`DeviceTemplates.json`, `docs/device-templates.md`), the device chosen for every window, and the page laid out at that device's viewport in the page area, inside a device frame from the user's folder when one is there.
import AppKit
import ARCHEngine
import Combine
import Controls
import SwiftUI

/// One device's values as a page reads them in the device's browser: its viewport, pixel ratio, user agent, touch, and safe area, for each orientation measured. A template file holds a list of them (`DeviceTemplates`).
public struct DeviceTemplate: Codable, Equatable, Identifiable {
    public struct Size: Codable, Equatable, Sendable {
        public var width: Double
        public var height: Double
    }

    public struct Rect: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
    }

    /// A mark's center on the screen and its size in points: the type size of the time and of the Wi-Fi symbol, the diameter of one of the signal's dots, the battery's width with its cap.
    public struct Mark: Codable, Equatable, Sendable {
        public var x: Double
        public var y: Double
        public var size: Double
    }

    public struct StatusMarks: Codable, Equatable, Sendable {
        public var time: Mark
        /// Nil for a phone whose row shows no signal here.
        public var signal: Mark?
        public var wifi: Mark
        public var battery: Mark
    }

    public struct Insets: Codable, Equatable {
        public var top: Double
        public var right: Double
        public var bottom: Double
        public var left: Double
    }

    /// The device held one way up.
    public struct Orientation: Codable, Equatable {
        /// The screen as it shows, in CSS pixels.
        public var screen: Size
        /// `screen.width` and `screen.height` as the page reads them.
        public var reportedScreen: Size
        /// Where the page's viewport, `innerWidth` by `innerHeight`, lies on the screen; the browser's own bars take the rest.
        public var viewport: Rect
        /// `env(safe-area-inset-*)` in a page without `viewport-fit=cover`.
        public var safeArea: Insets
        /// `env(safe-area-inset-*)` in a page whose viewport meta tag has `viewport-fit=cover`.
        public var coverSafeArea: Insets
    }

    /// Where and when the values were read.
    public struct Measurement: Codable, Equatable {
        public var source: String
        public var runtime: String
        public var date: String
    }

    /// One way a foldable is used: `folded`, `unfolded`, or one half of the unfolded display that another app shares. A mode with neither orientation takes the template's own (the folded device); `frame` names its frame files where they are not the template's, and `app` is the rectangle of the app's half on the screen, in the screen's points.
    public struct Mode: Codable, Equatable, Identifiable {
        public var id: String
        public var frame: String?
        public var app: Rect?
        public var portrait: Orientation?
        public var landscape: Orientation?
    }

    /// Names the template in settings and in a frame's file name.
    public var id: String
    public var name: String
    /// `phone` or `tablet`, which groups the device menu.
    public var kind: String
    public var pixelRatio: Double
    public var userAgent: String
    /// `navigator.platform`, or nil to keep the engine's.
    public var platform: String?
    public var maxTouchPoints: Int
    /// The screen's corner radius in points, the same at all four corners, or on a foldable the folded screen's right side; nil where it was not supplied.
    public var cornerRadius: Double?
    /// A foldable's folded screen's left corners, where they differ from `cornerRadius`.
    public var leftCornerRadius: Double?
    /// A foldable's unfolded screen's corners, in the unfolded mode and in both halves.
    public var innerCornerRadius: Double?
    /// The camera's cutout on the upright screen (a foldable's folded one), in points; nil for a device without one. The preview draws it while no frame image does.
    public var camera: Rect?
    /// Where a phone's status row shows its marks on the upright screen; nil for one not measured, which takes iPhone 17's from the nearer side.
    public var statusMarks: StatusMarks?
    public var portrait: Orientation
    /// Nil until the device was measured on its side.
    public var landscape: Orientation?
    /// Only a foldable has these, in the order its menu lists them.
    public var modes: [Mode]?
    /// Where the other modes' values came from, when they were not measured with `measured`.
    public var modesMeasured: Measurement?
    public var measured: Measurement
}

/// Reads device templates. A template file is a JSON object with `format` 1 and `templates`, a list of `DeviceTemplate`; the app ships one, and this is the one place that reads them, so a file of the user's can later add or replace templates by `id`.
enum DeviceTemplates {
    private struct File: Codable {
        var format: Int
        var templates: [DeviceTemplate]
    }

    /// The templates the app ships, in their file's order.
    static let builtIn: [DeviceTemplate] = (try? Bundle.module.url(forResource: "DeviceTemplates", withExtension: "json").map { try decode(Data(contentsOf: $0)) }) ?? []

    /// The templates in a template file. A file of another format holds none that this build reads.
    static func decode(_ data: Data) throws -> [DeviceTemplate] {
        let file = try JSONDecoder().decode(File.self, from: data)
        return file.format == 1 ? file.templates : []
    }
}

/// Whether one tab's page shows on a device while its developer tools are open, which device, which way up, whether its frame shows, how the page shows on it (in the device's browser, in which layout and style version, or full screen in a web view), and the preview's scale. Each tab's tools own one (`forTools(_:)`); whether it is on is that tab's alone and starts off, and the rest start as the user last chose them, saved in `UserDefaults`.
public final class DeviceSimulationSettings: ObservableObject {
    /// Whether the tab's preview is on. Turning it off takes the device off the page, whether or not the tab shows.
    @Published public var isOn = false {
        didSet {
            followedTools?.isDevicePreviewOn = isOn
            if !isOn { clearEmulation() }
        }
    }
    @Published var templateID: String {
        didSet { defaults.set(templateID, forKey: Self.templateKey) }
    }
    @Published var isLandscape: Bool {
        didSet {
            defaults.set(isLandscape, forKey: Self.landscapeKey)
            // Upright again, the next turn on its side starts clockwise, as a plain `isLandscape` toggle always did.
            if !isLandscape, isLandscapeReversed { isLandscapeReversed = false }
        }
    }
    /// Whether the device on its side was turned counterclockwise. Only read while `isLandscape` is true; false, the default, is the clockwise turn.
    @Published var isLandscapeReversed: Bool {
        didSet { defaults.set(isLandscapeReversed, forKey: Self.reversedKey) }
    }
    @Published var showsFrame: Bool {
        didSet { defaults.set(showsFrame, forKey: Self.frameKey) }
    }
    /// Only the explicit download button accepts the displayed Apple artwork agreement.
    var hasAcceptedFrameLicense: Bool {
        get { defaults.bool(forKey: Self.frameLicenseKey) }
        set { defaults.set(newValue, forKey: Self.frameLicenseKey) }
    }
    /// How a foldable is used: `folded`, `unfolded`, `left`, or `right` (`DeviceTemplate.Mode`).
    @Published var mode: String {
        didSet { defaults.set(mode, forKey: Self.modeKey) }
    }
    @Published var displayMode: DeviceDisplayMode {
        didSet { defaults.set(displayMode.rawValue, forKey: Self.displayKey) }
    }
    /// The browser's layout: where its address bar goes, such as `compact`, `bottom`, or `top`.
    @Published var layoutID: String {
        didSet { defaults.set(layoutID, forKey: Self.layoutKey) }
    }
    @Published var styleID: String {
        didSet { defaults.set(styleID, forKey: Self.styleKey) }
    }
    /// Points per CSS pixel the preview asks for, or 0 to fit the pane; the pane never shows more than fits.
    @Published var zoom: Double {
        didSet { defaults.set(zoom, forKey: Self.zoomKey) }
    }
    /// Screenshot Mode: whether the device's status bar shows 9:41, a full battery and full signals in place of this Mac's (`DeviceStatus.screenshot`).
    @Published var showsScreenshotStatus: Bool {
        didSet { defaults.set(showsScreenshotStatus, forKey: Self.screenshotKey) }
    }
    let templates: [DeviceTemplate]
    let styles: [DeviceBrowserStyle]

    private let defaults: UserDefaults
    /// What the tab's preview follows of its page, kept here so that it outlives the pane while another tab shows: the page's scroll and whether the device's browser has shrunk its bars.
    let model = DevicePreviewModel()
    /// The tab's page, which the preview simulates a device on; set by the pane that shows it.
    weak var webContents: (any EngineWebContents)?
    /// The developer tools whose own toggle shows the preview's state (`EngineDevTools.isDevicePreviewOn`).
    private weak var followedTools: (any EngineDevTools)?
    private static let templateKey = "ARCHDeviceSimulationTemplate"
    private static let landscapeKey = "ARCHDeviceSimulationLandscape"
    private static let reversedKey = "ARCHDeviceSimulationLandscapeReversed"
    private static let frameKey = "ARCHDeviceSimulationFrame"
    private static let frameLicenseKey = "ARCHDeviceSimulationFrameLicense.EA0861"
    private static let modeKey = "ARCHDeviceSimulationMode"
    private static let displayKey = "ARCHDeviceSimulationDisplay"
    private static let layoutKey = "ARCHDeviceSimulationLayout"
    private static let styleKey = "ARCHDeviceSimulationStyle"
    private static let zoomKey = "ARCHDeviceSimulationZoom"
    private static let screenshotKey = "ARCHDeviceSimulationScreenshotMode"

    init(defaults: UserDefaults, templates: [DeviceTemplate], styles: [DeviceBrowserStyle] = []) {
        self.defaults = defaults
        self.templates = templates
        self.styles = styles
        templateID = defaults.string(forKey: Self.templateKey) ?? templates.first?.id ?? ""
        isLandscape = defaults.bool(forKey: Self.landscapeKey)
        isLandscapeReversed = defaults.bool(forKey: Self.reversedKey)
        showsFrame = defaults.object(forKey: Self.frameKey) as? Bool ?? true
        mode = defaults.string(forKey: Self.modeKey) ?? "folded"
        displayMode = defaults.string(forKey: Self.displayKey).flatMap(DeviceDisplayMode.init(rawValue:)) ?? .browser
        layoutID = defaults.string(forKey: Self.layoutKey) ?? "compact"
        styleID = defaults.string(forKey: Self.styleKey) ?? styles.last?.id ?? ""
        zoom = defaults.object(forKey: Self.zoomKey) as? Double ?? 0
        showsScreenshotStatus = defaults.bool(forKey: Self.screenshotKey)
    }

    /// The chosen device, or the first one when the chosen one is gone.
    public var template: DeviceTemplate? { templates.first { $0.id == templateID } ?? templates.first }

    /// The chosen style version, or the newest when the chosen one is gone.
    var style: DeviceBrowserStyle? { styles.first { $0.id == styleID } ?? styles.last }

    /// The chosen mode of a foldable, or its first when the chosen one is gone; nil for a device that does not fold.
    var shownMode: DeviceTemplate.Mode? { template?.modes.flatMap { modes in modes.first { $0.id == mode } ?? modes.first } }

    /// The orientations the chosen device has in the chosen mode, nil for one it lacks: a half of the unfolded display has only its side, which Rotate cannot change.
    private var orientations: (portrait: DeviceTemplate.Orientation?, landscape: DeviceTemplate.Orientation?)? {
        guard let template else { return nil }
        guard let mode = shownMode, mode.portrait != nil || mode.landscape != nil else { return (template.portrait, template.landscape) }
        return (mode.portrait, mode.landscape)
    }

    /// Whether Rotate turns the device: it has both orientations.
    var canRotate: Bool { orientations.map { $0.portrait != nil && $0.landscape != nil } ?? false }

    /// Whether the device shows on its side: only one measured that way can.
    var showsLandscape: Bool {
        guard let orientations, orientations.landscape != nil else { return false }
        return orientations.portrait == nil || isLandscape
    }

    /// Whether the device shows on its side turned counterclockwise: a device with a split screen shows only its half's own side, which never turns.
    var showsReversed: Bool { isLandscapeReversed && showsLandscape && appRect == nil }

    /// The turn a Rotate button makes.
    enum Turn {
        case clockwise, counterclockwise
    }

    /// Whether the device now shows turned `turn`.
    func isTurned(_ turn: Turn) -> Bool {
        showsLandscape && (turn == .counterclockwise) == showsReversed
    }

    /// Turns the device `turn`: upright or the other way up it goes to that side, and on that side already it goes back upright.
    func rotate(_ turn: Turn) {
        guard canRotate else { return }
        if isTurned(turn) {
            isLandscape = false
        } else {
            isLandscapeReversed = turn == .counterclockwise && appRect == nil
            isLandscape = true
        }
    }

    /// The chosen device the way it is held.
    var orientation: DeviceTemplate.Orientation? {
        showsLandscape ? orientations?.landscape : orientations?.portrait
    }

    /// The camera's cutout to draw on the screen, in the upright screen's points: nil on a foldable's unfolded screen, whose own was not measured.
    var camera: DeviceTemplate.Rect? {
        if let id = shownMode?.id, id != "folded" { return nil }
        return template?.camera
    }

    /// The corner radii of the screen as it shows, in the screen's own points, turned with the device: a device on its side turned clockwise has its portrait left corners on top, one turned counterclockwise has them at the bottom. A template without radii takes the page frame's.
    var screenCorners: RectangleCornerRadii {
        func uniform(_ radius: CGFloat) -> RectangleCornerRadii {
            RectangleCornerRadii(topLeading: radius, bottomLeading: radius, bottomTrailing: radius, topTrailing: radius)
        }
        guard let template, let right = template.cornerRadius else { return uniform(PageFrameShape.cornerRadius) }
        if let inner = template.innerCornerRadius, let id = shownMode?.id, id != "folded" { return uniform(inner) }
        let left = template.leftCornerRadius ?? right
        guard showsLandscape else {
            return RectangleCornerRadii(topLeading: left, bottomLeading: left, bottomTrailing: right, topTrailing: right)
        }
        // Clockwise, the portrait left side is on top; counterclockwise, at the bottom.
        let top = showsReversed ? right : left
        let bottom = showsReversed ? left : right
        return RectangleCornerRadii(topLeading: top, bottomLeading: bottom, bottomTrailing: bottom, topTrailing: top)
    }

    /// The part of the screen the app has in a split view, or nil for a whole screen.
    var appRect: CGRect? {
        shownMode?.app.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
    }

    /// The name that the frame's files carry, `<id>-portrait.png` and `<id>-landscape.png`: the mode's own for an unfolded foldable, so that the outer screen's frame never stands in for the inner one.
    var frameID: String { shownMode?.frame ?? template?.id ?? "" }

    /// Whether the frame has a file for the device on its side too: a foldable's modes all do.
    var frameHasLandscape: Bool { template?.modes != nil || template?.landscape != nil }

    /// The key that picks the browser's bars for this mode and orientation, or nil for a device that does not fold.
    var barsKey: String? {
        guard let id = shownMode?.id else { return nil }
        guard appRect == nil, showsLandscape else { return id }
        return id + (showsReversed ? "-landscape-left" : "-landscape")
    }

    /// The layouts the chosen device's browser offers in the chosen style, in the style file's order.
    var layouts: [String] {
        guard let template, let family = style?.family(for: template, key: barsKey) else { return [] }
        return family.layouts.map(\.id)
    }

    /// The name a mode shows in the preview's settings.
    static func title(ofMode id: String) -> String {
        switch id {
        case "folded": return localized("Folded")
        case "unfolded": return localized("Unfolded")
        case "left": return localized("Left Half")
        case "right": return localized("Right Half")
        default: return id
        }
    }

    /// The chosen layout, or the family's first when the device's browser has no such layout.
    var shownLayoutID: String { layouts.contains(layoutID) ? layoutID : layouts.first ?? layoutID }

    /// Shows the preview's state in `devTools`' own toggle and turns the preview on and off from it.
    func follow(_ devTools: any EngineDevTools) {
        followedTools = devTools
        devTools.isDevicePreviewOn = isOn
        devTools.didToggleDevicePreview = { [weak self] in self?.isOn.toggle() }
    }

    /// Takes the device off the page and lets the preview's model forget it, as when the preview goes off or the tools close, whichever tab shows. A tab that merely leaves the pane keeps both.
    func clearEmulation() {
        webContents?.deviceEmulation = nil
        model.detach()
    }

    /// The tools closed: the device leaves the page, though the preview stays on for when they open again.
    func toolsDidClose() { clearEmulation() }

    /// The name a layout shows in the preview's settings.
    static func title(ofLayout id: String) -> String {
        switch id {
        case "compact": return localized("Compact")
        case "bottom": return localized("Bottom")
        case "top": return localized("Top")
        default: return id
        }
    }
}

/// Device frames that the user puts in the `Device Frames` folder of Arch's data folder, as PNG images named `<template id>-portrait.png` and `<template id>-landscape.png`, whose screen is clear. Arch ships none (`docs/device-templates.md`); the device preview asks whether an agent may fill the folder (`DeviceFrameQuestion`), and its settings menu shows it.
public final class DeviceFrames: ObservableObject {
    public static let shared = DeviceFrames(folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Arch", isDirectory: true).appendingPathComponent("Device Frames", isDirectory: true))

    /// A frame image, where its clear screen lies in it, in pixels from the top-left corner, and the image's clear part around the device, opaque white in an image of the same size, which the pane's dimming covers.
    struct Frame: Equatable {
        let image: NSImage
        let pixelSize: CGSize
        let screen: CGRect
        var outside: CGImage? = nil

        /// Where the clear screen lies in the image from its top-left corner, when the image is drawn turned half a turn about its center, as for a device turned counterclockwise: its bezel, camera cutout and mask turn, and the content never does.
        func screen(turned: Bool) -> CGRect {
            guard turned else { return screen }
            return CGRect(x: pixelSize.width - screen.maxX, y: pixelSize.height - screen.maxY, width: screen.width, height: screen.height)
        }
    }

    public let folder: URL
    private var cache: [String: (modified: Date, frame: Frame?)] = [:]
    private var changes: DispatchSourceFileSystemObject?
    private var settling: Task<Void, Never>?

    init(folder: URL) {
        self.folder = folder
    }

    /// Refresh the open preview as the agent or Finder adds images, without polling the directory.
    func watchFolder() {
        guard changes == nil else { return }
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            if let events = self.changes?.data, !events.isDisjoint(with: [.rename, .delete]) {
                self.changes?.cancel()
                self.changes = nil
                self.cache.removeAll()
            }
            self.sendWhenWritten(sizes: self.fileSizes)
        }
        source.setCancelHandler { close(descriptor) }
        changes = source
        source.resume()
    }

    /// The folder reports a file as its copy begins, not as it ends, so the preview reads the images once their sizes hold still.
    private func sendWhenWritten(sizes: [String: Int]) {
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled else { return }
            let now = self.fileSizes
            if now == sizes { self.objectWillChange.send() } else { self.sendWhenWritten(sizes: now) }
        }
    }

    private var fileSizes: [String: Int] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, (try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int) ?? 0) })
    }

    deinit { changes?.cancel() }

    /// Lists the folder rather than decoding every PNG.
    func hasMissingFrames(for templates: [DeviceTemplate]) -> Bool {
        let known = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        return templates.contains { template in
            ([template.id] + (template.modes?.compactMap(\.frame) ?? [])).contains { id in
                [false, true].contains { landscape in
                    (!landscape || template.landscape != nil || template.modes != nil) && !known.contains(url(for: id, landscape: landscape).lastPathComponent)
                }
            }
        }
    }

    /// The file a template's frame is read from.
    public func url(for templateID: String, landscape: Bool) -> URL {
        folder.appendingPathComponent("\(templateID)-\(landscape ? "landscape" : "portrait").png")
    }

    /// The frame for the template held that way, or nil while the folder has no such image or its screen is not clear at its center. A changed file is read again.
    func frame(for templateID: String, landscape: Bool) -> Frame? {
        let url = url(for: templateID, landscape: landscape)
        guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return nil }
        if let cached = cache[url.path], cached.modified == modified { return cached.frame }
        let frame = NSImage(contentsOf: url).flatMap(Self.frame(of:))
        cache[url.path] = (modified, frame)
        return frame
    }

    static func frame(of image: NSImage) -> Frame? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let screen = screenRect(in: cgImage) else { return nil }
        return Frame(image: image, pixelSize: CGSize(width: cgImage.width, height: cgImage.height), screen: screen, outside: outsideMask(of: cgImage))
    }

    /// The clear pixels that reach the image's border through other clear pixels: what lies around the device in the image, not its screen. White, as opaque as each pixel is clear.
    static func outsideMask(of image: CGImage) -> CGImage? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        var mask = [UInt8](repeating: 0, count: width * height * 4)
        var seen = [Bool](repeating: false, count: width * height)
        var stack: [Int] = []
        func visit(_ index: Int) {
            guard !seen[index], pixels[index * 4 + 3] < 128 else { return }
            seen[index] = true
            stack.append(index)
        }
        for x in 0..<width { visit(x); visit((height - 1) * width + x) }
        for y in 0..<height { visit(y * width); visit(y * width + width - 1) }
        while let index = stack.popLast() {
            let clear = 255 - pixels[index * 4 + 3]
            for channel in 0..<4 { mask[index * 4 + channel] = clear }
            let x = index % width
            if x > 0 { visit(index - 1) }
            if x < width - 1 { visit(index + 1) }
            if index >= width { visit(index - width) }
            if index < (height - 1) * width { visit(index + width) }
        }
        guard let provider = CGDataProvider(data: Data(mask) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    func prepareFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        watchFolder()
    }

    /// Shows the folder in the Finder, making it first.
    public func revealFolder() {
        try? prepareFolder()
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    /// The screen of a frame image, the pixels not fully opaque around its center: from its center, the farthest such run toward each edge along lines at 30, 50, and 70 percent across, so a camera housing over the screen's top center does not cut it short. Nil when the center is not clear.
    static func screenRect(in image: CGImage) -> CGRect? {
        let width = image.width, height = image.height
        guard width > 2, height > 2, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // The context's first row is the image's top row. The screen reaches the first opaque pixel, so the page also fills the screen's soft edge, which the bezel drawn over it covers, rather than leaving it to show what lies behind.
        func isClear(_ x: Int, _ y: Int) -> Bool { pixels[(y * width + x) * 4 + 3] < 255 }
        let centerX = width / 2, centerY = height / 2
        guard isClear(centerX, centerY) else { return nil }
        func run(from start: Int, step: Int, limit: Int, at point: (Int) -> (Int, Int)) -> Int {
            var last = start
            var index = start
            while index != limit {
                let (x, y) = point(index)
                guard isClear(x, y) else { break }
                last = index
                index += step
            }
            return last
        }
        let columns = [0.3, 0.5, 0.7].map { Int(Double(width) * $0) }
        let rows = [0.3, 0.5, 0.7].map { Int(Double(height) * $0) }
        let top = columns.map { x in run(from: centerY, step: -1, limit: -1) { (x, $0) } }.min()!
        let bottom = columns.map { x in run(from: centerY, step: 1, limit: height) { (x, $0) } }.max()!
        let left = rows.map { y in run(from: centerX, step: -1, limit: -1) { ($0, y) } }.min()!
        let right = rows.map { y in run(from: centerX, step: 1, limit: width) { ($0, y) } }.max()!
        return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }
}
