// Arch's additions to Chromium's developer tools: the scripts that Arch's engine runs in the tools' front-end each time it loads.
import AppKit
import ARCHEngine
import ARCHPrivateAPI
import CEFBridge

/// Builds the script that Arch's engine runs in a tools' front-end, which `ChromiumDevTools` hands to its browser before the tools open. The front-end's internals are not a public interface, so every part runs behind private API flags: the look (`DevToolsFrontend.js`: SF Mono and the system font, Arch's color tokens, control shapes, and SF Symbols for icons), which relies on the front-end's class names, CSS custom properties, and shadow roots; and the additions (its coloring of code the front-end leaves plain, the 3D View of `DevToolsDOM3D.js`, and Expand All of `DevToolsExpand.js`), which also import the front-end's modules. With a flag off, that part stays out and the tools keep their stock look or lack the addition.
@MainActor
enum ChromiumDevToolsFrontend {
    static let modulesAPIID = "chromium.devToolsFrontendModules"
    static let stylesAPIID = "chromium.devToolsFrontendStyles"
    static let lookFeatureID = "chromium.devToolsLook"
    static let additionsFeatureID = "chromium.devToolsAdditions"
    static let seeThroughFeatureID = "chromium.devToolsSeeThrough"
    static let devicePreviewFeatureID = "chromium.devToolsDevicePreview"

    /// The names of the scripts in the module's resources, in the order they run.
    static let scriptNames = ["DevToolsFrontend", "DevToolsDOM3D", "DevToolsExpand", "DevToolsCommands", "DevToolsDevicePreview"]

    /// The scripts, read once. One that the bundle lacks is left out, and the tools go without its part.
    static let scripts: [String] = scriptNames.compactMap { name in
        Bundle.module.url(forResource: name, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Registers the APIs and features. Each API is available when the engine has Arch's script API and the framework carries its resource pack, which holds the front-end, checked in the background. The pack is compressed, so the scripts themselves check each module and export they use in the front-end and leave out a part whose module or export is missing.
    static func register(frameworkPath: String) {
        let flags = PrivateAPIFlags.shared
        let resources = URL(fileURLWithPath: frameworkPath).appendingPathComponent("Resources/resources.pak").path
        let check: @Sendable () -> Bool = { ARCHCEFRuntime.runsDevToolsFrontendScript && FileManager.default.fileExists(atPath: resources) }
        flags.register(PrivateAPI(id: stylesAPIID, name: "Developer tools front-end styles (class names, --sys-color-*, --app-color-*, and --image-file-* properties, ShadowRoot.prototype.adoptedStyleSheets, Element.prototype.attachShadow, DevToolsAPI.colorThemeChanged)",
                                  framework: "Chromium developer tools", check: check))
        flags.register(PrivateAPI(id: modulesAPIID, name: "Developer tools front-end modules (ui/legacy, core/sdk, core/common, core/host, core/i18n, ui/legacy/components/data_grid, ui/legacy/components/quick_open, ui/components/code_highlighter, third_party/codemirror.next, panels/elements, panels/console, panels/sources)",
                                  framework: "Chromium developer tools", check: check))
        flags.register(PrivateAPIFeature(id: lookFeatureID, name: "Arch's fonts, colors, controls, and icons in Chromium's developer tools", apiIDs: [stylesAPIID], area: .developerTools))
        flags.register(PrivateAPIFeature(id: additionsFeatureID, name: "Code coloring, 3D View, Expand All, Wrap Lines, native context menus, and the command menu in Chromium's developer tools", apiIDs: [stylesAPIID, modulesAPIID], area: .developerTools))
        flags.register(PrivateAPIFeature(id: seeThroughFeatureID, name: "The window's own background behind Chromium's developer tools", apiIDs: [stylesAPIID], area: .developerTools))
        flags.register(PrivateAPIFeature(id: devicePreviewFeatureID, name: "Device Preview beside Select an Element in Chromium's developer tools", apiIDs: [modulesAPIID], area: .developerTools))
    }

    /// Whether tools opened now let the window show through: the engine gives the tools a transparent base (`ARCHCEFRuntime.showsViewBehindDevTools`), the app passes its color tokens, and the look and its see-through part are allowed. Otherwise the tools paint the window's surface token, the same color without the material's grain.
    static func seesThrough(hasColorTokens: Bool) -> Bool {
        let flags = PrivateAPIFlags.shared
        return hasColorTokens && ARCHCEFRuntime.showsViewBehindDevTools && flags.allows(lookFeatureID) && flags.allows(seeThroughFeatureID)
    }

    /// The script for a front-end, by what the flags allow, with whether it lets the window show through and whether it puts Device Preview beside Select an Element (`DevToolsDevicePreview.js`). Nil when the flags allow no part. The parts stay as they are until the tools open next; the color tokens follow through `ChromiumDevTools.setColorTokens`.
    static func script(colorTokens: EngineColorTokens?) -> (script: String, seesThrough: Bool, showsDevicePreview: Bool)? {
        let flags = PrivateAPIFlags.shared
        let usesStyles = flags.allows(lookFeatureID)
        let usesModules = flags.allows(additionsFeatureID)
        let showsDevicePreview = flags.allows(devicePreviewFeatureID) && ARCHCEFRuntime.runsDevToolsFrontendScript
        guard !scripts.isEmpty, usesStyles || usesModules || showsDevicePreview else { return nil }
        let seesThrough = usesStyles && seesThrough(hasColorTokens: colorTokens != nil)
        return (script(usesStyles: usesStyles, usesModules: usesModules, showsDevicePreview: showsDevicePreview, seesThrough: seesThrough, colorTokens: colorTokens),
                seesThrough, showsDevicePreview)
    }

    /// The settings and the scripts as one script: which parts run, Arch's color tokens when the app passes them, whether the window shows through, the SF Symbols for the icons, and the words, then each script in a `try` of its own, so that one that throws while it runs leaves the others running. The scripts parse as one, so a syntax error in any stops them all; the tests parse each. `showsDevicePreview` is whether Device Preview goes beside Select an Element; a front-end that loads again keeps what it opened with.
    static func script(usesStyles: Bool, usesModules: Bool, showsDevicePreview: Bool = false, seesThrough: Bool, colorTokens: EngineColorTokens?) -> String {
        var settings = "window.__archDevToolsUsesFrontendStyles = \(usesStyles);\n"
        settings += "window.__archDevToolsUsesFrontendModules = \(usesModules);\n"
        settings += "window.__archDevicePreviewButton = \(showsDevicePreview);\n"
        settings += "window.__archDevToolsSeeThrough = \(seesThrough);\n"
        if usesStyles, let colorTokens {
            settings += "window.__archColorTokensCSS = \(javaScriptString(css(for: colorTokens)));\n"
        }
        if usesStyles {
            settings += "window.__archDevToolsIconCSS = \(javaScriptString(iconCSS));\n"
        } else if usesModules, !additionIconCSS.isEmpty {
            // Without the look, the icons of the controls that the additions bring still need their images, which the front-end does not have. The look's script leaves icons alone then, so the style goes in here.
            settings += "{ const style = document.createElement('style'); style.textContent = \(javaScriptString(additionIconCSS)); (document.head ?? document.documentElement).append(style); }\n"
        }
        if let json = json(strings()) {
            settings += "window.__archDevToolsStrings = \(json);\n"
        }
        if let json = json(stringsByLanguage()) {
            settings += "window.__archDevToolsStringsByLanguage = \(json);\n"
        }
        return settings + scripts.map { "try {\n\($0)\n} catch (error) {\n  console.warn('Arch developer tools:', error);\n}" }.joined(separator: "\n")
    }

    /// Arch's color tokens as the front-end reads them. It marks its dark theme with a class on the root element.
    static func css(for colorTokens: EngineColorTokens) -> String {
        colorTokens.css(lightSelector: ":root", darkSelector: ":root.theme-with-dark-background")
    }

    /// The words the scripts show, by the name each script knows them by, in English: the keys of the module's string catalog.
    static let englishStrings: [String: String] = [
        "title": "3D View", "refresh": "Refresh", "reset": "Reset View", "front": "Face Front",
        "connections": "Connections", "connectionsTip": "Drop dashed lines from each element’s corners to the element it nests in",
        "boxModel": "Box Model", "boxModelTip": "Show each element’s margin, border, and padding",
        "labels": "Names", "labelsTip": "Show each element’s tag name, ID, and classes",
        "subtree": "Selection Only", "subtreeTip": "Show only the selected element and the elements inside it",
        "spacing": "Spacing", "depth": "Depth", "colors": "Colors", "byDepth": "By Depth", "byPage": "Page Colors",
        "hint": "Drag to turn · Shift-drag or scroll to move · Pinch or ⌘-scroll to zoom · Click to select",
        "empty": "The page has no elements to show.", "level": "depth", "padding": "padding", "margin": "margin", "children": "children",
        "capped": "Showing the first 5,000 elements",
        "expandAll": "Expand All", "collapseAll": "Collapse All", "wrapLines": "Wrap Lines",
        "devicePreview": "Device Preview",
    ]

    /// The words in the app's language (`window.__archDevToolsStrings`).
    static func strings() -> [String: String] {
        englishStrings.mapValues { String(localized: String.LocalizationValue($0), bundle: .module) }
    }

    /// The words in every language the catalog has, by language code (`window.__archDevToolsStringsByLanguage`), from which the scripts take the tools' own language, set in the tools' settings, and English where Arch has no translation. English is the catalog's keys; each other language is the table that the build makes of the catalog.
    static func stringsByLanguage(bundle: Bundle = .module) -> [String: [String: String]] {
        var tables = ["en": englishStrings]
        for language in bundle.localizations where language != "en" && language != "Base" {
            guard let path = bundle.path(forResource: language, ofType: "lproj"), let table = Bundle(path: path) else { continue }
            tables[language] = englishStrings.mapValues { table.localizedString(forKey: $0, value: $0, table: nil) }
        }
        return tables
    }

    /// `object` as JSON, which is also a JavaScript expression.
    static func json(_ object: Any) -> String? {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// `text` as a JavaScript string literal.
    static func javaScriptString(_ text: String) -> String {
        json([text]).map { String($0.dropFirst().dropLast()) } ?? "''"
    }

    // MARK: Icons

    /// What stands in for one of the front-end's icons: an SF Symbol, or a few characters in the system font for the icons that are letters, such as `.cls`.
    enum Glyph: Equatable {
        case symbol(String)
        case text(String)
    }

    /// One of the front-end's icons and its stand-in: the front-end's name for the icon, the glyph, its point size and weight in the icon's box, whether it turns a quarter turn (a vertical ellipsis), how far its ink sits from the middle of the box in points (y up), and its color. The front-end draws most icons as masks in the icon's own color, so the shape is all that counts and the color stays black; the few it draws as images carry theirs.
    struct Icon {
        var name: String
        var glyph: Glyph
        var size: CGFloat
        var weight: NSFont.Weight
        var turns: Bool
        var offset: CGPoint
        var color: NSColor

        init(_ name: String, _ symbol: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .medium, turns: Bool = false,
             offset: CGPoint = .zero, color: NSColor = .black) {
            self.init(name, glyph: .symbol(symbol), size, weight, turns: turns, offset: offset, color: color)
        }

        init(_ name: String, text: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .medium) {
            self.init(name, glyph: .text(text), size, weight, turns: false, offset: .zero, color: .black)
        }

        private init(_ name: String, glyph: Glyph, _ size: CGFloat, _ weight: NSFont.Weight, turns: Bool, offset: CGPoint, color: NSColor) {
            self.name = name
            self.glyph = glyph
            self.size = size
            self.weight = weight
            self.turns = turns
            self.offset = offset
            self.color = color
        }

        /// Whether the icon is one that Arch's additions bring, which the front-end has no image for.
        var isAddition: Bool { name.hasPrefix("arch-") }
    }

    /// The front-end's icons that it shows by name, each with the SF Symbol that stands in for it, as Arch's own controls draw them. The two states of a control share a symbol's outline and fill or a pair of the same family. The buttons that show and hide one side of a split keep one symbol in both states, as Arch's own sidebar button does, and their titles tell the states apart. The symbols come with macOS 14, the oldest system Arch runs on, except three of the flexbox and grid editors', which came with macOS 15; one that a system lacks leaves the front-end's own image in place.
    ///
    /// Left as the front-end draws them: its pictures and logos (the checkerboard, the error underline, the device and sensor drawings, the cursors, the product and badge images), and the diagrams of how lines of content are spread in the flexbox and grid editors (`align-content-*`, `justify-content-*`), whose spacing is their meaning and which no symbols tell apart; and `cookie`, which no symbol draws. The Console's result mark, `chevron-left-dot`, is the plain chevron: no symbol carries its dot, and the prompt's chevron points the other way.
    static let icons: [Icon] = [
        Icon("select-element", "cursorarrow.and.square.on.square.dashed"),
        Icon("devices", "ipad.and.iphone"),
        Icon("gear", "gearshape"),
        Icon("gear-filled", "gearshape.fill"),
        Icon("gears", "gearshape.2", 12),
        Icon("dots-vertical", "ellipsis", 13, .bold, turns: true),
        Icon("dots-horizontal", "ellipsis", 13, .bold),
        Icon("cross", "xmark", 11, .semibold),
        Icon("cross-circle", "xmark.circle"),
        Icon("cross-circle-filled", "xmark.circle.fill"),
        Icon("check-circle", "checkmark.circle"),
        Icon("check-double", "checklist.checked"),
        Icon("checkmark", "checkmark", 12, .semibold),
        Icon("warning", "exclamationmark.triangle"),
        Icon("warning-filled", "exclamationmark.triangle.fill"),
        Icon("info", "info.circle"),
        Icon("help", "questionmark.circle"),
        Icon("exclamation", "exclamationmark", 12, .semibold),
        Icon("report", "exclamationmark.octagon"),
        Icon("issue-cross-filled", "xmark.octagon.fill"),
        Icon("issue-exclamation-filled", "exclamationmark.bubble.fill"),
        Icon("issue-questionmark-filled", "questionmark.bubble.fill"),
        Icon("issue-text-filled", "text.bubble.fill"),
        Icon("comment-mode", "text.bubble"),
        Icon("review", "exclamationmark.bubble"),
        Icon("smart-assistant", "bubble.left.and.text.bubble.right", 11),
        Icon("triangle-right", "chevron.right", 8, .bold),
        Icon("triangle-left", "chevron.left", 8, .bold),
        Icon("triangle-down", "chevron.down", 8, .bold),
        Icon("triangle-up", "chevron.up", 8, .bold),
        Icon("triangle-bottom-right", "arrowtriangle.down.fill", 5, offset: CGPoint(x: 6.5, y: -6.5)),
        Icon("arrow-collapse", "chevron.right", 9, .bold),
        Icon("arrow-drop-down", "chevron.down", 9, .bold),
        Icon("chevron-right", "chevron.right", 11, .semibold),
        Icon("chevron-left", "chevron.left", 11, .semibold),
        Icon("chevron-left-dot", "chevron.left", 11, .semibold),
        Icon("chevron-down", "chevron.down", 11, .semibold),
        Icon("chevron-up", "chevron.up", 11, .semibold),
        Icon("chevron-double-right", "chevron.right.2", 11, .semibold),
        Icon("keyboard-arrow-right", "chevron.right", 11, .semibold),
        Icon("fold-more", "chevron.up.chevron.down", 11, .semibold),
        Icon("arrow-up", "arrow.up", 12),
        Icon("arrow-down", "arrow.down", 12),
        Icon("arrow-back", "arrow.left", 12),
        Icon("arrow-forward", "arrow.right", 12),
        Icon("arrow-up-down", "arrow.up.arrow.down", 12),
        Icon("arrow-up-down-circle", "arrow.up.arrow.down.circle"),
        Icon("arrow-right-circle", "arrow.right.circle"),
        Icon("goto-filled", "arrow.right.circle.fill"),
        Icon("large-arrow-right-filled", "arrowshape.right.fill", 12),
        Icon("width", "arrow.left.and.right", 12),
        Icon("open-externally", "arrow.up.right.square"),
        Icon("tab-move", "arrow.right.square"),
        Icon("clear", "nosign"),
        Icon("clear-list", "text.badge.xmark"),
        Icon("refresh", "arrow.clockwise"),
        Icon("replay", "arrow.counterclockwise"),
        Icon("sync", "arrow.triangle.2.circlepath", 12),
        Icon("mop", "arrow.3.trianglepath", 12),
        Icon("undo", "arrow.uturn.backward"),
        Icon("redo", "arrow.uturn.forward"),
        Icon("history", "clock.arrow.circlepath"),
        Icon("watch", "clock"),
        Icon("filter", "line.3.horizontal.decrease"),
        Icon("filter-filled", "line.3.horizontal.decrease.circle.fill"),
        Icon("filter-clear", "eraser"),
        Icon("search", "magnifyingglass"),
        Icon("zoom-in", "plus.magnifyingglass"),
        Icon("match-case", "textformat"),
        Icon("match-whole-word", "textformat.abc.dottedunderline", 10),
        Icon("regular-expression", text: ".*", 14, .bold),
        Icon("replace", "arrow.2.squarepath", 12),
        Icon("class", text: ".cls", 10, .bold),
        Icon("hover", text: ":hov", 8.5, .bold),
        Icon("colon", text: ":", 13, .bold),
        Icon("symbol", "at"),
        Icon("record-start", "record.circle"),
        Icon("record-stop", "stop.circle"),
        Icon("pause", "pause"),
        Icon("pause-circle", "pause.circle"),
        Icon("play", "play.fill", 12),
        Icon("resume", "play.fill", 12),
        Icon("stop", "stop.fill", 12),
        Icon("step-over", "arrow.turn.down.right"),
        Icon("step-into", "arrow.down.to.line"),
        Icon("step-out", "arrow.up.to.line"),
        Icon("step", "arrow.right.to.line"),
        Icon("speculative-loads", "forward", 12),
        Icon("breakpoint-crossed", "tag.slash"),
        Icon("breakpoint-crossed-filled", "tag.slash.fill"),
        Icon("console-logpoint", "ellipsis.bubble.fill", 10),
        Icon("console-conditional-breakpoint", "questionmark.diamond.fill", 10),
        Icon("label", "tag"),
        Icon("label-auto", "tag.circle"),
        Icon("download", "square.and.arrow.down"),
        Icon("import", "arrow.up.doc"),
        Icon("send", "paperplane"),
        Icon("eye", "eye", 12),
        Icon("plus", "plus", 12, .semibold),
        Icon("minus", "minus", 12, .semibold),
        Icon("copy", "doc.on.doc"),
        Icon("bin", "trash"),
        Icon("edit", "pencil"),
        Icon("pen-spark", "wand.and.stars"),
        Icon("scissors", "scissors"),
        Icon("dock-left", "rectangle.lefthalf.inset.filled"),
        Icon("dock-right", "rectangle.righthalf.inset.filled"),
        Icon("dock-bottom", "rectangle.bottomhalf.inset.filled"),
        Icon("dock-window", "macwindow.on.rectangle"),
        Icon("left-panel-open", "sidebar.left"),
        Icon("left-panel-close", "sidebar.left"),
        Icon("right-panel-open", "sidebar.right"),
        Icon("right-panel-close", "sidebar.right"),
        Icon("bottom-panel-open", "rectangle.bottomhalf.inset.filled"),
        Icon("bottom-panel-close", "rectangle.bottomhalf.inset.filled"),
        Icon("top-panel-open", "rectangle.tophalf.inset.filled"),
        Icon("top-panel-close", "rectangle.tophalf.inset.filled"),
        Icon("frame", "macwindow"),
        Icon("frame-crossed", "rectangle.slash"),
        Icon("iframe", "rectangle.center.inset.filled"),
        Icon("iframe-crossed", "rectangle.on.rectangle.slash"),
        Icon("popup", "rectangle.on.rectangle"),
        Icon("container", "square.inset.filled"),
        Icon("shadow", "square.on.square"),
        Icon("layers", "square.2.layers.3d"),
        Icon("layers-filled", "square.2.layers.3d.fill"),
        Icon("document", "doc"),
        Icon("file-document", "doc.text"),
        Icon("file-generic", "doc.questionmark"),
        Icon("file-script", "curlybraces.square"),
        Icon("file-stylesheet", "paintbrush"),
        Icon("file-image", "photo"),
        Icon("file-font", "t.square"),
        Icon("file-json", "ellipsis.curlybraces", 12),
        Icon("file-wasm", "cpu"),
        Icon("file-manifest", "list.bullet.rectangle.portrait"),
        Icon("file-media", "play.rectangle"),
        Icon("file-websocket", "arrow.left.arrow.right", 12),
        Icon("file-fetch-xhr", "arrow.down.doc"),
        Icon("snippet", "scroll"),
        Icon("override", "doc.badge.ellipsis"),
        Icon("heap-snapshot", "doc.viewfinder"),
        Icon("heap-snapshots", "square.stack"),
        Icon("folder", "folder"),
        Icon("folder-asterisk", "folder.badge.gearshape", 12),
        Icon("cloud", "cloud", 12),
        Icon("code", "chevron.left.forwardslash.chevron.right", 11),
        Icon("code-circle", "chevron.left.forwardslash.chevron.right", 11),
        Icon("brackets", "curlybraces"),
        Icon("deployed", "shippingbox"),
        Icon("terminal", "apple.terminal"),
        Icon("table", "tablecells"),
        Icon("grid-on", "square.grid.3x3"),
        Icon("database", "cylinder.split.1x2"),
        Icon("database-off", "externaldrive.badge.xmark", 12),
        Icon("bucket", "archivebox"),
        Icon("ads", "megaphone"),
        Icon("experiment", "flask"),
        Icon("bell", "bell"),
        Icon("credit-card", "creditcard"),
        Icon("lock", "lock"),
        Icon("lock-person", "person.badge.key"),
        Icon("policy", "checkmark.shield"),
        Icon("extension", "puzzlepiece.extension"),
        Icon("color-picker", "eyedropper"),
        Icon("color-picker-filled", "eyedropper.full"),
        Icon("palette", "paintpalette"),
        Icon("brush", "paintbrush.pointed"),
        Icon("brush-filled", "paintbrush.pointed.fill"),
        Icon("brush-2", "paintbrush.fill"),
        Icon("tonality", "circle.lefthalf.filled"),
        Icon("bezier-curve-filled", "point.topleft.down.to.point.bottomright.curvepath.fill", 12),
        Icon("animation", "circle.dotted.and.circle", 11),
        Icon("flow", "point.bottomleft.forward.to.point.topright.scurvepath", 12),
        Icon("flowsheet", "rectangle.3.group", 12),
        Icon("account-tree", "list.bullet.indent"),
        Icon("list", "list.bullet"),
        Icon("tune", "slider.horizontal.3"),
        Icon("keyboard", "keyboard", 12),
        Icon("keyboard-full", "keyboard.fill", 12),
        Icon("keyboard-pen", "keyboard.badge.ellipsis", 12),
        Icon("mouse", "computermouse"),
        Icon("touch-app", "hand.tap"),
        Icon("bug", "ladybug"),
        Icon("performance", "gauge.with.needle"),
        Icon("network-settings", "wifi", 12),
        Icon("global", "globe"),
        Icon("memory", "memorychip"),
        Icon("home", "house"),
        Icon("location-on", "mappin"),
        Icon("profile", "person.crop.circle"),
        Icon("corporate-fare", "building.2"),
        Icon("mark-email-unread", "envelope.badge", 12),
        Icon("trophy", "trophy"),
        Icon("psychiatry", "leaf"),
        Icon("photo-camera", "camera"),
        Icon("add-photo", "photo.badge.plus", 12),
        Icon("screen-rotation", "rectangle.portrait.rotate", 11),
        Icon("device-fold", "rectangle.split.2x1"),
        Icon("center-focus-weak", "dot.viewfinder"),
        Icon("indeterminate-question-box", "questionmark.square.dashed"),
        Icon("3d-rotate", "rotate.3d"),
        Icon("3d-center", "viewfinder"),
        Icon("3d-pan", "arrow.up.and.down.and.arrow.left.and.right", 12),
        Icon("small-status-dot", "circle.fill", 9),
        Icon("button-magic", "sparkles"),
        Icon("spark", "sparkle"),
        Icon("text-analysis", "text.badge.star"),
        Icon("lightbulb", "lightbulb"),
        Icon("lightbulb-spark", "lightbulb.max", 11),
        Icon("thumb-up", "hand.thumbsup"),
        Icon("thumb-up-filled", "hand.thumbsup.fill"),
        Icon("thumb-down", "hand.thumbsdown"),
        Icon("thumb-down-filled", "hand.thumbsdown.fill"),
        Icon("expand", "rectangle.expand.vertical"),
        Icon("compress", "rectangle.compress.vertical"),
        // The flexbox and grid editors' icons, which the front-end turns and mirrors by the layout's direction: each symbol points the way the front-end's own does at rest.
        Icon("flex-direction", "arrow.down"),
        Icon("grid-direction", "arrow.right"),
        Icon("flex-wrap", "arrow.turn.down.left"),
        Icon("flex-no-wrap", "arrow.right"),
        Icon("align-items-start", "align.vertical.top.fill"),
        Icon("align-items-center", "align.vertical.center.fill"),
        Icon("align-items-end", "align.vertical.bottom.fill"),
        Icon("align-items-stretch", "distribute.vertical.fill"),
        Icon("align-items-baseline", "textformat.characters.dottedunderline", 10),
        Icon("align-self-start", "align.vertical.top.fill"),
        Icon("align-self-center", "align.vertical.center.fill"),
        Icon("align-self-end", "align.vertical.bottom.fill"),
        Icon("align-self-stretch", "distribute.vertical.fill"),
        Icon("justify-items-start", "align.horizontal.left.fill"),
        Icon("justify-items-center", "align.horizontal.center.fill"),
        Icon("justify-items-end", "align.horizontal.right.fill"),
        Icon("justify-items-stretch", "distribute.horizontal.fill"),
        Icon("arch-expand-all", "arrow.up.and.line.horizontal.and.arrow.down", 12),
        Icon("arch-collapse-all", "arrow.down.and.line.horizontal.and.arrow.up", 12),
        Icon("arch-wrap-lines", "arrow.turn.down.left"),
        Icon("arrow-drop-down-light", "chevron.up.chevron.down", 9, .bold, color: NSColor(white: 0.45, alpha: 1)),
        Icon("arrow-drop-down-dark", "chevron.up.chevron.down", 9, .bold, color: NSColor(white: 0.68, alpha: 1)),
    ]

    /// The size of the front-end's own image for an icon, in points: 14 for its small triangles, 13 for the Console's breakpoint tags, 20 for the rest.
    static func iconBox(_ icon: String) -> CGFloat {
        switch icon {
        case "triangle-right", "triangle-left", "triangle-down", "triangle-up": 14
        case "console-logpoint", "console-conditional-breakpoint": 13
        default: 20
        }
    }

    /// The icons as root variables that the front-end's icons read (`--image-file-<name>`). Made once.
    static let iconCSS: String = css(for: icons)

    /// The variables for the icons that Arch's additions bring, which a front-end without the look still needs.
    static let additionIconCSS: String = css(for: icons.filter(\.isAddition))

    /// Each icon is an SVG of the front-end's image size holding the glyph drawn as a PNG at twice that size, so that a mask without a size, as the Elements tree's disclosure arrows use, shows the glyph where the front-end's was.
    static func css(for icons: [Icon]) -> String {
        let rules = icons.compactMap { icon -> String? in
            let box = iconBox(icon.name)
            guard let data = png(icon, box: box) else { return nil }
            let side = Int(box)
            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='\(side)' height='\(side)'><image width='\(side)' height='\(side)' href='data:image/png;base64,\(data.base64EncodedString())'/></svg>"
            return "  --image-file-\(icon.name): url(\"data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString())\") !important;"
        }
        return rules.isEmpty ? "" : ":root {\n" + rules.joined(separator: "\n") + "\n}"
    }

    /// The image of a glyph: an SF Symbol at its size and weight, or text in the system font.
    static func image(_ glyph: Glyph, size: CGFloat, weight: NSFont.Weight) -> NSImage? {
        switch glyph {
        case .symbol(let name):
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight))
        case .text(let text):
            let string = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor.black])
            let bounds = string.size()
            guard bounds.width > 0, bounds.height > 0 else { return nil }
            return NSImage(size: NSSize(width: ceil(bounds.width), height: ceil(bounds.height)), flipped: false) { _ in
                string.draw(at: .zero)
                return true
            }
        }
    }

    /// Draws `icon` in its color on clear in a square of `box` points at twice its scale: the glyph with its ink in the middle of the box, moved by the icon's offset. A symbol's image is wider than its ink and not always evenly, so centering the image would leave a pair such as the left and right chevrons off by a point from each other. Nil when the system lacks the symbol.
    static func png(_ icon: Icon, box: CGFloat = 20) -> Data? {
        guard let glyph = image(icon.glyph, size: icon.size, weight: icon.weight) else { return nil }
        let middle = CGPoint(x: box / 2, y: box / 2)
        // The first pass finds where the ink lands with the image centered.
        guard let trial = bitmap(box: box, draw: { draw(glyph, at: middle, turns: icon.turns) }) else { return nil }
        let ink = inkBounds(of: trial) ?? NSRect(x: 0, y: 0, width: box, height: box)
        // The move is in whole pixels, which keeps the symbol's edges as sharp as it drew them.
        let move = CGPoint(x: ((middle.x - ink.midX) * 2).rounded() / 2, y: ((middle.y - ink.midY) * 2).rounded() / 2)
        let center = CGPoint(x: middle.x + move.x + icon.offset.x, y: middle.y + move.y + icon.offset.y)
        let result = bitmap(box: box) {
            draw(glyph, at: center, turns: icon.turns)
            icon.color.set()
            NSRect(x: 0, y: 0, width: box, height: box).fill(using: .sourceAtop)
        }
        return result?.representation(using: .png, properties: [:])
    }

    /// A clear bitmap of `box` points at twice its scale, drawn into by `draw` with y up.
    private static func bitmap(box: CGFloat, draw: () -> Void) -> NSBitmapImageRep? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box * 2), pixelsHigh: Int(box * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // The size in points comes first: the context takes its scale from it.
        bitmap.size = NSSize(width: box, height: box)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private static func draw(_ image: NSImage, at center: CGPoint, turns: Bool) {
        let transform = NSAffineTransform()
        transform.translateX(by: center.x, yBy: center.y)
        if turns { transform.rotate(byDegrees: 90) }
        NSGraphicsContext.saveGraphicsState()
        transform.concat()
        image.draw(in: NSRect(x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width, height: image.size.height))
        NSGraphicsContext.restoreGraphicsState()
    }

    /// The rectangle of the bitmap's pixels that are not clear, in points with y up, to the bitmap's half-point pixels. Nil for a bitmap with no ink.
    static func inkBounds(of bitmap: NSBitmapImageRep) -> NSRect? {
        guard let data = bitmap.bitmapData, bitmap.samplesPerPixel == 4 else { return nil }
        let width = bitmap.pixelsWide, height = bitmap.pixelsHigh
        var minX = width, maxX = -1, minY = height, maxY = -1
        for row in 0..<height {
            for column in 0..<width where data[row * bitmap.bytesPerRow + column * 4 + 3] > 24 {
                minX = min(minX, column)
                maxX = max(maxX, column)
                minY = min(minY, row)
                maxY = max(maxY, row)
            }
        }
        guard maxX >= minX else { return nil }
        let scale = CGFloat(width) / bitmap.size.width
        // The bitmap's rows run from the top.
        return NSRect(x: CGFloat(minX) / scale, y: CGFloat(height - 1 - maxY) / scale, width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
    }
}
