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

    /// The scripts from the module's resources, read once, in the order they run.
    static let scripts: [String] = ["DevToolsFrontend", "DevToolsDOM3D", "DevToolsExpand"].compactMap { name in
        Bundle.module.url(forResource: name, withExtension: "js").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    /// Registers the APIs and features. Each API is available when the engine has Arch's script API and the framework carries its resource pack, which holds the front-end, checked in the background. The pack is compressed, so the scripts themselves check each module and export they use in the front-end and leave out a part whose module or export is missing.
    static func register(frameworkPath: String) {
        let flags = PrivateAPIFlags.shared
        let resources = URL(fileURLWithPath: frameworkPath).appendingPathComponent("Resources/resources.pak").path
        let check: @Sendable () -> Bool = { ARCHCEFRuntime.runsDevToolsFrontendScript && FileManager.default.fileExists(atPath: resources) }
        flags.register(PrivateAPI(id: stylesAPIID, name: "Developer tools front-end styles (class names, --sys-color-*, --app-color-*, and --image-file-* properties, ShadowRoot.prototype.adoptedStyleSheets, Element.prototype.attachShadow)",
                                  framework: "Chromium developer tools", check: check))
        flags.register(PrivateAPI(id: modulesAPIID, name: "Developer tools front-end modules (ui/legacy, core/sdk, core/common, ui/components/code_highlighter, third_party/codemirror.next, panels/elements, panels/console, panels/sources)",
                                  framework: "Chromium developer tools", check: check))
        flags.register(PrivateAPIFeature(id: lookFeatureID, name: "Arch's fonts, colors, controls, and icons in Chromium's developer tools", apiIDs: [stylesAPIID], area: .developerTools))
        flags.register(PrivateAPIFeature(id: additionsFeatureID, name: "Code coloring, 3D View, Expand All, and Wrap Lines in Chromium's developer tools", apiIDs: [stylesAPIID, modulesAPIID], area: .developerTools))
        flags.register(PrivateAPIFeature(id: seeThroughFeatureID, name: "The window's own background behind Chromium's developer tools", apiIDs: [stylesAPIID], area: .developerTools))
    }

    /// Whether tools opened now let the window show through: the engine gives the tools a transparent base (`ARCHCEFRuntime.showsViewBehindDevTools`), the app passes its color tokens, and the look and its see-through part are allowed. Otherwise the tools paint the window's surface token, the same color without the material's grain.
    static func seesThrough(hasColorTokens: Bool) -> Bool {
        let flags = PrivateAPIFlags.shared
        return hasColorTokens && ARCHCEFRuntime.showsViewBehindDevTools && flags.allows(lookFeatureID) && flags.allows(seeThroughFeatureID)
    }

    /// The script for a front-end: what the flags allow, Arch's color tokens when the app passes them, whether the window shows through, the SF Symbols for its icons, the localized strings, and the scripts, each kept from stopping the others when it throws, with whether it lets the window show through. Nil when the flags allow neither part. What changes later applies when the tools open next.
    static func script(colorTokens: EngineColorTokens?) -> (script: String, seesThrough: Bool)? {
        let flags = PrivateAPIFlags.shared
        let usesStyles = flags.allows(lookFeatureID)
        let usesModules = flags.allows(additionsFeatureID)
        guard !scripts.isEmpty, usesStyles || usesModules else { return nil }
        let seesThrough = usesStyles && seesThrough(hasColorTokens: colorTokens != nil)
        var settings = "window.__archDevToolsUsesFrontendStyles = \(usesStyles);\n"
        settings += "window.__archDevToolsUsesFrontendModules = \(usesModules);\n"
        settings += "window.__archDevToolsSeeThrough = \(seesThrough);\n"
        if usesStyles, let colorTokens {
            // The front-end marks its dark theme with this class on the root element.
            let css = colorTokens.css(lightSelector: ":root", darkSelector: ":root.theme-with-dark-background")
            settings += "window.__archColorTokensCSS = \(javaScriptString(css));\n"
        }
        if usesStyles {
            settings += "window.__archDevToolsIconCSS = \(javaScriptString(iconCSS));\n"
        }
        if let json = stringsJSON() {
            settings += "window.__archDevToolsStrings = \(json);\n"
        }
        let script = settings + scripts.map { "try {\n\($0)\n} catch (error) {\n  console.warn('Arch developer tools:', error);\n}" }.joined(separator: "\n")
        return (script, seesThrough)
    }

    /// The words the scripts show, in the app's language.
    static func strings() -> [String: String] {
        [
            "title": localized("3D View"), "refresh": localized("Refresh"), "reset": localized("Reset View"), "front": localized("Face Front"),
            "connections": localized("Connections"), "connectionsTip": localized("Drop dashed lines from each element’s corners to the element it nests in"),
            "boxModel": localized("Box Model"), "boxModelTip": localized("Show each element’s margin, border, and padding"),
            "labels": localized("Names"), "labelsTip": localized("Show each element’s tag name, ID, and classes"),
            "subtree": localized("Selection Only"), "subtreeTip": localized("Show only the selected element and the elements inside it"),
            "spacing": localized("Spacing"), "depth": localized("Depth"), "colors": localized("Colors"), "byDepth": localized("By Depth"),
            "byPage": localized("Page Colors"),
            "hint": localized("Drag to turn · Shift-drag or scroll to move · Pinch or ⌘-scroll to zoom · Click to select"),
            "empty": localized("The page has no elements to show."), "level": localized("depth"), "padding": localized("padding"),
            "margin": localized("margin"), "children": localized("children"),
            "capped": localized("Showing the first 5,000 elements"),
            "expandAll": localized("Expand All"), "collapseAll": localized("Collapse All"), "wrapLines": localized("Wrap Lines"),
        ]
    }

    static func stringsJSON() -> String? {
        let data = try? JSONSerialization.data(withJSONObject: strings(), options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) }
    }

    /// The front-end's icons that SF Symbols stand in for, as Arch's own controls draw them: the front-end's icon name, the symbol, its point size and weight in the front-end's 20-point icon box, and whether it turns a quarter turn (a vertical ellipsis). The front-end draws each icon as a mask in the icon's color, so the symbol's shape is all that counts.
    static let iconSymbols: [(icon: String, symbol: String, size: CGFloat, weight: NSFont.Weight, turns: Bool)] = [
        ("select-element", "cursorarrow.and.square.on.square.dashed", 13, .medium, false),
        ("devices", "ipad.and.iphone", 13, .medium, false),
        ("gear", "gearshape", 13, .medium, false),
        ("gear-filled", "gearshape.fill", 13, .medium, false),
        ("dots-vertical", "ellipsis", 13, .bold, true),
        ("dots-horizontal", "ellipsis", 13, .bold, false),
        ("cross", "xmark", 11, .semibold, false),
        ("cross-circle", "xmark.circle", 13, .medium, false),
        ("cross-circle-filled", "xmark.circle.fill", 13, .medium, false),
        ("issue-cross-filled", "xmark.circle.fill", 13, .medium, false),
        ("warning", "exclamationmark.triangle", 13, .medium, false),
        ("warning-filled", "exclamationmark.triangle.fill", 13, .medium, false),
        ("issue-exclamation-filled", "exclamationmark.triangle.fill", 13, .medium, false),
        ("info", "info.circle", 13, .medium, false),
        ("help", "questionmark.circle", 13, .medium, false),
        ("triangle-right", "chevron.right", 8, .bold, false),
        ("arrow-collapse", "chevron.right", 9, .bold, false),
        ("arrow-drop-down", "chevron.down", 9, .bold, false),
        ("triangle-down", "chevron.down", 8, .bold, false),
        ("triangle-up", "chevron.up", 8, .bold, false),
        ("chevron-right", "chevron.right", 11, .semibold, false),
        ("chevron-left", "chevron.left", 11, .semibold, false),
        ("chevron-down", "chevron.down", 11, .semibold, false),
        ("chevron-up", "chevron.up", 11, .semibold, false),
        ("chevron-double-right", "chevron.right.2", 11, .semibold, false),
        ("clear", "nosign", 13, .medium, false),
        ("refresh", "arrow.clockwise", 13, .medium, false),
        ("replay", "arrow.counterclockwise", 13, .medium, false),
        ("filter", "line.3.horizontal.decrease", 13, .medium, false),
        ("search", "magnifyingglass", 13, .medium, false),
        ("record-start", "record.circle", 13, .medium, false),
        ("download", "square.and.arrow.down", 13, .medium, false),
        ("import", "square.and.arrow.down", 13, .medium, false),
        ("eye", "eye", 13, .medium, false),
        ("plus", "plus", 12, .semibold, false),
        ("minus", "minus", 12, .semibold, false),
        ("copy", "doc.on.doc", 13, .medium, false),
        ("bin", "trash", 13, .medium, false),
        ("pause", "pause", 13, .medium, false),
        ("play", "play.fill", 12, .medium, false),
        ("resume", "play.fill", 12, .medium, false),
        ("step-over", "arrow.turn.down.right", 13, .medium, false),
        ("step-into", "arrow.down.to.line", 13, .medium, false),
        ("step-out", "arrow.up.to.line", 13, .medium, false),
        ("step", "arrow.right.to.line", 13, .medium, false),
        ("dock-left", "rectangle.lefthalf.inset.filled", 13, .medium, false),
        ("dock-right", "rectangle.righthalf.inset.filled", 13, .medium, false),
        ("dock-bottom", "rectangle.bottomhalf.inset.filled", 13, .medium, false),
        ("dock-window", "macwindow.on.rectangle", 13, .medium, false),
        ("left-panel-open", "sidebar.left", 13, .medium, false),
        ("left-panel-close", "sidebar.left", 13, .medium, false),
        ("right-panel-open", "sidebar.right", 13, .medium, false),
        ("right-panel-close", "sidebar.right", 13, .medium, false),
        ("bottom-panel-open", "rectangle.bottomhalf.inset.filled", 13, .medium, false),
        ("bottom-panel-close", "rectangle.bottomhalf.inset.filled", 13, .medium, false),
        ("document", "doc.text", 13, .medium, false),
        ("file-script", "doc.text", 13, .medium, false),
        ("folder", "folder", 13, .medium, false),
        ("color-picker", "eyedropper", 13, .medium, false),
        ("keyboard", "keyboard", 13, .medium, false),
        ("undo", "arrow.uturn.backward", 13, .medium, false),
        ("bug", "ladybug", 13, .medium, false),
        ("checkmark", "checkmark", 12, .semibold, false),
        ("sync", "arrow.triangle.2.circlepath", 13, .medium, false),
        ("center-focus-weak", "viewfinder", 13, .medium, false),
        ("3d-rotate", "rotate.3d", 13, .medium, false),
        ("3d-center", "viewfinder", 13, .medium, false),
        ("clear-list", "list.bullet.rectangle", 13, .medium, false),
        ("expand", "rectangle.expand.vertical", 13, .medium, false),
        ("compress", "rectangle.compress.vertical", 13, .medium, false),
        ("arch-expand-all", "rectangle.expand.vertical", 13, .medium, false),
        ("arch-collapse-all", "rectangle.compress.vertical", 13, .medium, false),
        ("arch-wrap-lines", "arrow.turn.down.left", 13, .medium, false),
    ]

    /// Icons that the front-end draws as images rather than masks, so they carry their own color: the arrows of its select menus, a secondary text gray for the light and the dark appearance, as the chevrons of Arch's pop-up menus.
    static let imageSymbols: [(icon: String, symbol: String, size: CGFloat, weight: NSFont.Weight, color: NSColor)] = [
        ("arrow-drop-down-light", "chevron.up.chevron.down", 9, .bold, NSColor(white: 0.45, alpha: 1)),
        ("arrow-drop-down-dark", "chevron.up.chevron.down", 9, .bold, NSColor(white: 0.68, alpha: 1)),
    ]

    /// The size of the front-end's own icon images, in points: 14 for its small triangles, 20 for the rest.
    static func iconBox(_ icon: String) -> CGFloat {
        icon.hasPrefix("triangle-") ? 14 : 20
    }

    /// The icons as root variables that the front-end's icons read (`--image-file-<name>`). Each is an SVG of the front-end's image size holding the SF Symbol drawn as a PNG at twice that size, so that a mask without a size, as the Elements tree's disclosure arrows use, shows the symbol where the front-end's glyph was. Made once.
    static let iconCSS: String = {
        let entries = iconSymbols.map { ($0.icon, $0.symbol, $0.size, $0.weight, $0.turns, NSColor.black) }
            + imageSymbols.map { ($0.icon, $0.symbol, $0.size, $0.weight, false, $0.color) }
        let rules = entries.compactMap { icon, symbol, size, weight, turns, color -> String? in
            let box = iconBox(icon)
            guard let data = symbolPNG(symbol, size: size, weight: weight, turns: turns, box: box, color: color) else { return nil }
            let side = Int(box)
            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='\(side)' height='\(side)'><image width='\(side)' height='\(side)' href='data:image/png;base64,\(data.base64EncodedString())'/></svg>"
            return "  --image-file-\(icon): url(\"data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString())\") !important;"
        }
        return rules.isEmpty ? "" : ":root {\n" + rules.joined(separator: "\n") + "\n}"
    }()

    /// Draws `symbol` in `color` on clear, centered in a square of `box` points at twice its scale.
    static func symbolPNG(_ symbol: String, size: CGFloat, weight: NSFont.Weight, turns: Bool, box: CGFloat = 20, color: NSColor = .black) -> Data? {
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight)) else { return nil }
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box * 2), pixelsHigh: Int(box * 2), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        // The size in points comes first: the context takes its scale from it.
        bitmap.size = NSSize(width: box, height: box)
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let transform = NSAffineTransform()
        transform.translateX(by: box / 2, yBy: box / 2)
        if turns { transform.rotate(byDegrees: 90) }
        transform.concat()
        let rect = NSRect(x: -image.size.width / 2, y: -image.size.height / 2, width: image.size.width, height: image.size.height)
        image.draw(in: rect)
        color.set()
        rect.fill(using: .sourceAtop)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:])
    }

    /// `text` as a JavaScript string literal.
    static func javaScriptString(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "''"
    }

}
