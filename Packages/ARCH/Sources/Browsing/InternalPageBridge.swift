// The app's half of the internal pages (`InternalPage`): the page script that draws them, which every tab runs and which acts only on an internal page's own file, and the session's answers to it.
// The script asks for the page's state, `{type: "load"}`, and sends the user's actions: `setFlag`, `open`, `suggestWithAgent`, and `close`. The app answers only the main frame of a tab whose page and sending document are this copy's file of the same internal page, and sends a fresh state to every tab that shows a page when the flags, the availability checks, or the appearance change.
// The state carries everything the page shows, in Arch's language and colors: the strings, both appearances' colors from the roles the native controls draw with, the symbols as template images, the flags' groups, and the release notes with their screenshots' file addresses. The page itself holds no text or color of its own.
import AI
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import Combine
import Controls
import SwiftUI

/// Answers the internal pages' script for the session's tabs and keeps the pages up to date.
@MainActor final class InternalPageBridge {
    /// The world of the internal pages' script, apart from the plugins' (`ARCHPlugin.<id>`) and the app's other scripts.
    nonisolated static let world = "arch.internalPage"

    /// The script that draws an internal page from the state the app sends: `Resources/InternalPage.js`, a function expression that the engine calls with the world's channel in the main frame of every document once it is parsed, and that returns at once on any page but an internal page's file.
    nonisolated static let pageScript = EnginePageScript(world: world, source: scriptSource, injectionTime: .documentEnd, mainFrameOnly: true)

    /// The text of `InternalPage.js`, or a function that does nothing when the file is missing.
    nonisolated private static let scriptSource: String = Bundle.module.url(forResource: "InternalPage", withExtension: "js")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "(channel) => {}"

    private weak var session: BrowserSession?
    private var subscriptions: Set<AnyCancellable> = []
    private var appearanceObservation: NSKeyValueObservation?
    /// Whether a push of fresh states waits for the next turn of the main queue, so that a burst of changes sends one.
    private var isPushScheduled = false

    init(session: BrowserSession) {
        self.session = session
        // The flags announce a change before they make it, so the pages read them once it is in.
        PrivateAPIFlags.shared.objectWillChange
            .sink { [weak self] in MainActor.assumeIsolated { self?.schedulePush() } }
            .store(in: &subscriptions)
        // The accent and highlight colors, and Increase Contrast and Reduce Motion, which the state carries.
        NotificationCenter.default.publisher(for: NSColor.systemColorsDidChangeNotification)
            .merge(with: NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.schedulePush() } }
            .store(in: &subscriptions)
        // The app's appearance, which the windows and so the pages follow.
        appearanceObservation = NSApp?.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.schedulePush() } }
        }
    }

    // MARK: Messages

    /// Answers a message of the internal pages' world from `tab`'s page. Only the main frame of the tab's own web contents is answered, and only while the sending document and the tab's address are this copy's file of the same internal page; any other sender gets nothing. An agent's tab can read its page but changes no flag and opens or closes nothing through it.
    func receive(_ message: EnginePageScriptMessage, from tab: Tab, reply: @escaping (String?) -> Void) {
        guard let page = Self.page(answering: message, in: tab),
              let object = try? JSONSerialization.jsonObject(with: Data(message.json.utf8)) as? [String: Any],
              let type = object["type"] as? String else { return reply(nil) }
        if type == "load" {
            if page == .whatsNew { WhatsNewRecord().markSeen(.bundled) }
            return reply(json(state(of: page, in: tab)))
        }
        defer { reply(nil) }
        guard tab.agentOwnerID == nil else { return }
        switch type {
        case "setFlag":
            guard page == .flags, let on = object["on"] as? Bool else { return }
            let flags = PrivateAPIFlags.shared
            switch object["target"] as? String {
            case "all": flags.allowsPrivateAPIs = on
            case "feature": if let id = object["id"] as? String, flags.features.contains(where: { $0.id == id }) { flags.setOn(on, feature: id) }
            case "api": if let id = object["id"] as? String, flags.apis.contains(where: { $0.id == id }) { flags.setOn(on, api: id) }
            default: break
            }
        case "suggestWithAgent":
            // Only the Arch Changes page, in its window's selected, uncovered tab, opens the composer, which sends nothing; the message carries no text. The window dismisses any panel history or surface itself.
            guard page == .whatsNew, let model = session?.window(showing: tab), model.selectedTab === tab,
                  !model.isSelectedPageCovered else { return }
            model.suggestFeatureWithAgent()
        case "open":
            guard let session, let text = object["url"] as? String, let url = Self.openableURL(text), let window = session.window(showing: tab) else { return }
            // A small window shows only its own tab, so its link opens in the main window, as Move to Main Window would take it.
            (window.kind == .small ? session.sidebarTarget() : window).openTab(url: url)
        case "close":
            // The corner's Close leaves the page as Back would, and closes a tab that has no earlier page.
            if tab.webContents.canGoBack {
                tab.userDidNavigate()
                tab.pendingCause = nil
                tab.webContents.navigationController.goBack()
            } else {
                session?.requestCloseTab(tab)
            }
        default: break
        }
    }

    /// The internal page that `message` may act on: the one both the sending main frame's document and the tab show, from this copy's file, in the tab's current web contents. Nil for a frame inside the page, another web contents, another page, or another copy's file of the page.
    static func page(answering message: EnginePageScriptMessage, in tab: Tab) -> InternalPage? {
        guard message.world == world, message.isMainFrame, let frame = message.frameURL, let page = InternalPage(url: frame),
              InternalPage(url: tab.url) == page, frame.standardizedFileURL.path == page.url.standardizedFileURL.path else { return nil }
        return page
    }

    /// The address a page's link opens: a web page, or an internal page by its address.
    static func openableURL(_ text: String) -> URL? {
        if let page = InternalPage(address: text) { return page.destination }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    // MARK: Pushing changes

    private func schedulePush() {
        guard !isPushScheduled else { return }
        isPushScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isPushScheduled = false
            self.pushStates()
        }
    }

    /// Sends each loaded tab that shows an internal page its page's state. On WebKit a message reaches the page only through private evaluation; without it the state goes in through the public evaluation, whose gesture the page's own listener does nothing with, and the page asks again itself after its switches change.
    private func pushStates() {
        guard let session else { return }
        for tab in session.allTabs where tab.isLoaded {
            guard let page = InternalPage(url: tab.url), let text = json(state(of: page, in: tab)) else { continue }
            let contents = tab.webContents
            do {
                try contents.postPageScriptMessage(text, toWorld: Self.world)
            } catch {
                guard let literal = try? String(decoding: JSONEncoder().encode(text), as: UTF8.self) else { continue }
                contents.executeJavaScript("() => { globalThis.__archPageScriptDeliver?.(\(literal)); }", inWorld: Self.world) { _ in }
            }
        }
    }

    // MARK: The state

    private func json(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Everything the page shows for `tab`, in the shape the page script reads.
    func state(of page: InternalPage, in tab: Tab) -> [String: Any] {
        let window = session?.window(showing: tab)?.nsWindow
        let appearance = window?.effectiveAppearance ?? NSApp.effectiveAppearance
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return [
            "page": page == .flags ? "flags" : "whatsNew",
            "title": page.title,
            "tabTitle": page.tabTitle,
            "lang": AppLocale.language,
            "appearance": isDark ? "dark" : "light",
            "isPrivate": tab.isPrivate,
            "reduceMotion": NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            "colors": ["light": Self.colors(for: page, scheme: .light, isPrivate: tab.isPrivate),
                       "dark": Self.colors(for: page, scheme: .dark, isPrivate: tab.isPrivate)],
            "symbols": Self.symbols(for: page),
            "strings": Self.strings(for: page),
            "flags": page == .flags ? Self.flagsState(PrivateAPIFlags.shared) : NSNull(),
            "whatsNew": page == .whatsNew ? Self.whatsNewState(.bundled) : NSNull(),
        ]
    }

    /// The page's text in Arch's language, from the keys the native pages used. A text with a part the page fills in holds `%@` there, its Korean particles left in both forms, as the page does not know the word before them.
    private static func strings(for page: InternalPage) -> [String: String] {
        func template(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: .module) }
        let placeholder = "%@"
        return [
            "close": localized("Close"),
            "searchFlags": localized("Search Flags"),
            "usePrivateAPIs": localized("Use private APIs"),
            "features": localized("Features"),
            "privateAPIs": localized("Private APIs"),
            "noFlagsYet": localized("No feature uses a private API yet."),
            "noMatch": template("No flag matches “\(placeholder)”."),
            "lead": page == .flags ? localized("Private APIs are parts of macOS and the engines that are not documented for apps. Arch uses one only while its flags are on and the running system has it; otherwise the feature falls back or stays hidden.") : "",
            "noNotes": localized("This build has no release notes."),
            "version": template("Version \(placeholder)"),
            "summary": localized("Summary"),
            "howToUse": localized("How to Use"),
            "fixes": localized("Fixes"),
            "featureRequestTitle": localized("Have a feature in mind?"),
            "featureRequestDetail": localized("Even a small idea is welcome. Tell us anytime."),
            "featureRequestAction": localized("Suggest on GitHub Issues"),
            "featureRequestAgent": localized("Suggest with an Agent"),
            "showFix": localized("Show 1 Fix"),
            "hideFix": localized("Hide 1 Fix"),
            "showFixes": template("Show \(placeholder) Fixes"),
            "hideFixes": template("Hide \(placeholder) Fixes"),
        ]
    }

    /// The roles the native pages drew with, resolved in one appearance as CSS colors: the page's surface, the label colors, the separator, a box's and a field's fill and edge, the focus ring, a button's hover and pressed fills, the accent, a switch's off track and knob, a link, the page's symbol, which takes the secondary label color in a private window, and the text selection. The edges of boxes and fields show only with Increase Contrast, as on the controls.
    private static func colors(for page: InternalPage, scheme: ColorScheme, isPrivate: Bool) -> [String: String] {
        let controls = isPrivate ? SpaceTheme.privateControlColors : ArchControlColors()
        let contrast: ColorSchemeContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? .increased : .standard
        func css(_ color: Color) -> String { cssColor(SRGBColor(NSColor(color), in: scheme)) }
        func system(_ color: NSColor) -> String { cssColor(SRGBColor(color, in: scheme)) }
        let controlEdge = ArchControlColors.edge(contrast: contrast).map(css) ?? "rgba(0, 0, 0, 0)"
        return [
            "surface": css(ArchColor.surface),
            "label": css(ArchColor.label),
            "secondaryLabel": css(ArchColor.secondaryLabel),
            "tertiaryLabel": css(ArchColor.tertiaryLabel),
            "edge": css(ArchColor.edge),
            "boxFill": css(controls.boxFill(in: scheme)),
            "boxEdge": controlEdge,
            "fieldFill": css(controls.fieldFill(in: scheme)),
            "fieldEdge": controlEdge,
            // The page applies the controls' 75% itself, as ArchButton and ArchField stroke the ring.
            "focusRing": system(ArchControlColors.nsFocusRing),
            "hoverFill": css(controls.hoverFill(in: scheme)),
            "pressedFill": css(controls.pressedFill(in: scheme)),
            "accent": system(.controlAccentColor),
            "switchTrackOff": css(ArchColor.trackFill),
            "switchKnob": css(ArchColor.onAccent),
            "link": system(ArchColor.nsLink),
            "pageSymbol": isPrivate ? css(ArchColor.secondaryLabel) : css(page.symbolColor),
            "selection": system(.selectedTextBackgroundColor),
        ]
    }

    /// `color` as CSS: `rgba(r, g, b, a)`.
    private static func cssColor(_ color: SRGBColor) -> String {
        let channels = [color.red, color.green, color.blue].map { Int((max(0, min(1, $0)) * 255).rounded()) }
        let alpha = (max(0, min(1, color.alpha)) * 1000).rounded() / 1000
        return "rgba(\(channels[0]), \(channels[1]), \(channels[2]), \(alpha))"
    }

    /// The symbols' images, by symbol name, which do not change while Arch runs.
    private static var symbolImages: [String: String] = [:]

    /// The symbols the page draws, by name, at the sizes and weights the native pages drew them, as template images the page tints.
    private static func symbols(for page: InternalPage) -> [String: String] {
        let shapes: [(name: String, symbol: String, size: CGFloat, weight: NSFont.Weight)] = [
            ("page", page.symbol, 24, .semibold),
            ("close", "xmark", 13, .medium),
            ("search", "magnifyingglass", 13, .regular),
            ("summary", WhatsNewText.summarySymbol, 11, .semibold),
            ("disclosure", "chevron.right", 11, .semibold),
            ("request", "bubble.left", 15, .medium),
            ("sparkles", "sparkles", 11, .semibold),
            ("external", "arrow.up.right", 10, .semibold),
        ]
        var symbols: [String: String] = [:]
        for shape in shapes {
            if symbolImages[shape.symbol] == nil { symbolImages[shape.symbol] = symbolImage(shape.symbol, pointSize: shape.size, weight: shape.weight) }
            symbols[shape.name] = symbolImages[shape.symbol]
        }
        return symbols
    }

    /// The SF Symbol `name` drawn in black on a clear ground at twice its size, as a PNG data address.
    private static func symbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight) -> String? {
        let configuration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight).applying(NSImage.SymbolConfiguration(paletteColors: [.black]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return nil }
        let size = image.size
        guard size.width > 0, size.height > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((size.width * 2).rounded(.up)), pixelsHigh: Int((size.height * 2).rounded(.up)),
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:]).map { "data:image/png;base64," + $0.base64EncodedString() }
    }

    // MARK: Flags

    /// The switch for all private APIs and every group, unfiltered: the features by area, in the areas' order, then the private APIs by framework, in the order the frameworks first register. The page narrows them by its search.
    private static func flagsState(_ flags: PrivateAPIFlags) -> [String: Any] {
        func name(_ key: String) -> String { Bundle.module.localizedString(forKey: key, value: key, table: nil) }
        var groups: [[String: Any]] = PrivateAPIArea.allCases.compactMap { area -> [String: Any]? in
            let members = flags.features.filter { $0.area == area }
            guard !members.isEmpty else { return nil }
            return ["id": "feature.\(area.rawValue)", "kind": "feature", "title": areaTitle(area), "rows": members.map { feature -> [String: Any] in
                ["target": "feature", "id": feature.id, "title": name(feature.name), "detail": featureDetail(feature, flags: flags), "monospaced": false, "on": flags.isOn(feature: feature.id)]
            }]
        }
        var frameworks: [String] = []
        for api in flags.apis where !frameworks.contains(api.framework) { frameworks.append(api.framework) }
        groups += frameworks.map { framework -> [String: Any] in
            ["id": "api.\(framework)", "kind": "api", "title": name(framework), "rows": flags.apis.filter { $0.framework == framework }.map { api -> [String: Any] in
                ["target": "api", "id": api.id, "title": api.name, "detail": apiDetail(api, flags: flags), "monospaced": true, "on": flags.isOn(api: api.id)]
            }]
        }
        return ["allowsPrivateAPIs": flags.allowsPrivateAPIs, "groups": groups]
    }

    private static func areaTitle(_ area: PrivateAPIArea) -> String {
        switch area {
        case .pages: return localized("Pages and Plugins")
        case .media: return localized("Media and Sound")
        case .developerTools: return localized("Developer Tools")
        case .appearance: return localized("Appearance")
        case .accessibility: return localized("Accessibility")
        case .agents: return localized("Agents")
        case .other: return localized("Other")
        }
    }

    /// Names a private API's current availability check result.
    private static func availabilityText(_ id: String, flags: PrivateAPIFlags) -> String {
        switch flags.availability[id] {
        case true?: return localized("Available")
        case false?: return localized("Missing on this system")
        case nil: return localized("Checking…")
        }
    }

    /// A private API's availability and the features that use it, by the names their rows show, so that each API's row pairs the name its framework gives it with what it is for, as each feature's row pairs its name with the APIs it uses.
    private static func apiDetail(_ api: PrivateAPI, flags: PrivateAPIFlags) -> String {
        let availability = availabilityText(api.id, flags: flags)
        let users = flags.features.filter { $0.apiIDs.contains(api.id) }.map { Bundle.module.localizedString(forKey: $0.name, value: $0.name, table: nil) }
        return users.isEmpty ? availability : localized("\(availability) · Used by \(AppLocale.list(users))")
    }

    /// Summarizes a feature's active state and the private APIs it uses.
    private static func featureDetail(_ feature: PrivateAPIFeature, flags: PrivateAPIFlags) -> String {
        let names = feature.apiIDs.map { id in flags.apis.first { $0.id == id }?.name ?? id }.joined(separator: ", ")
        return flags.allows(feature.id) ? localized("Active · Uses \(names)") : localized("Inactive · Uses \(names)")
    }

    // MARK: Arch Changes

    /// The notes' days, the newest first, each feature's screenshot as the file addresses of its light and dark copies in Arch's language (`WhatsNewText.resource(_:withExtension:)`), one standing in for the other that is missing.
    private static func whatsNewState(_ notes: WhatsNewNotes) -> [String: Any] {
        func image(_ name: String?) -> Any {
            guard let name else { return NSNull() }
            let lightFile = WhatsNewText.resource("WhatsNew-\(name)-light", withExtension: "png")
            let darkFile = WhatsNewText.resource("WhatsNew-\(name)-dark", withExtension: "png")
            guard let light = lightFile ?? darkFile, let dark = darkFile ?? lightFile else { return NSNull() }
            return ["light": light.absoluteString, "dark": dark.absoluteString]
        }
        let days: [[String: Any]] = notes.days.map { day -> [String: Any] in
            ["date": day.date, "versions": day.versions.map { version -> [String: Any] in
                ["number": version.number, "summary": version.summary, "fixes": version.fixes, "items": version.items.map { item -> [String: Any] in
                    ["title": item.title, "image": image(item.image), "credit": item.credit.map { $0 as Any } ?? NSNull(), "paragraphs": item.paragraphs, "guide": item.guide]
                }]
            }]
        }
        return ["days": days]
    }
}
