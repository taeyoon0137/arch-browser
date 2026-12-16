// App-wide user style sheets on WebKit through its private `_WKUserStyleSheet`, behind the flags page (`docs/features.md`, Private APIs).
// WebKit's public API has no user style sheet. Without the flags, or where the class or the controller's members are missing, the web contents applies none, and features fall back to their public path, as Arch's engine defaults do to their page script (`EngineDefaultStyles`).
import ARCHEngine
import ARCHPrivateAPI
import WebKit

/// `_WKUserStyleSheet` at the user level, added to a content controller with `_addUserStyleSheet:` and removed with `_removeUserStyleSheet:`.
enum WebKitUserStyleSheetAPI {
    static let apiID = "webkit.userStyleSheet"
    static let featureID = "webkit.userStyleSheets"
    static let className = "_WKUserStyleSheet"
    static let initializer = NSSelectorFromString("initWithSource:forWKWebView:forMainFrameOnly:includeMatchPatternStrings:excludeMatchPatternStrings:baseURL:level:contentWorld:")
    static let add = NSSelectorFromString("_addUserStyleSheet:")
    static let remove = NSSelectorFromString("_removeUserStyleSheet:")
    /// `_WKUserStyleUserLevel`, the first case of `_WKUserStyleLevel`; `_WKUserStyleAuthorLevel` is 1.
    static let userLevel = 0
    /// The world the sheets belong to, apart from the page's.
    static let world = WKContentWorld.world(name: "ARCHUserStyleSheets")

    @MainActor static func register() {
        let flags = PrivateAPIFlags.shared
        flags.register(PrivateAPI(id: apiID, name: "_WKUserStyleSheet, WKUserContentController._addUserStyleSheet: and _removeUserStyleSheet:", framework: "WebKit") {
            guard let sheetClass = NSClassFromString(className) as? NSObject.Type else { return false }
            return sheetClass.instancesRespond(to: initializer) && WKUserContentController.instancesRespond(to: add)
                && WKUserContentController.instancesRespond(to: remove)
        })
        flags.register(PrivateAPIFeature(id: featureID, name: "User style sheets (Arch's engine defaults)", apiIDs: [apiID], area: .appearance))
    }

    /// Whether web contents may apply user style sheets now. The flags live on the main actor, where web views are made.
    @MainActor static var isAllowed: Bool { PrivateAPIFlags.shared.allows(featureID) }

    /// Brings the controller's user style sheets to `sheets`, in their order, each for every frame. `installed` holds the sheets the controller has, in order, with WebKit's object for each. Each addition and removal restyles the pages, so the sheets that already lead in the requested order stay in place, and only those after the first difference go out and in, which keeps the order.
    @MainActor static func apply(_ sheets: [EngineUserStyleSheet], to controller: WKUserContentController, installed: inout [(sheet: EngineUserStyleSheet, object: AnyObject)]) {
        let common = zip(installed, sheets).prefix { $0.0.sheet == $0.1 }.count
        for entry in installed[common...] {
            controller.perform(remove, with: entry.object)
        }
        var kept = Array(installed[..<common])
        defer { installed = kept }
        guard let sheetClass = NSClassFromString(className) as? NSObject.Type else { return }
        // `alloc` returns an owned object, which the initializer consumes; it returns the initialized object owned, or nil after releasing the allocation. Raw pointers keep Swift out of both.
        typealias Initializer = @convention(c) (UnsafeMutableRawPointer, Selector, NSString, WKWebView?, Bool, NSArray?, NSArray?, NSURL?, Int, WKContentWorld) -> UnsafeMutableRawPointer?
        let initialize = unsafeBitCast(sheetClass.instanceMethod(for: initializer), to: Initializer.self)
        for sheet in sheets[common...] {
            guard let allocated = sheetClass.perform(NSSelectorFromString("alloc")),
                  let made = initialize(allocated.toOpaque(), initializer, sheet.source as NSString, nil, false, nil, nil, nil, userLevel, world) else { continue }
            let object = Unmanaged<AnyObject>.fromOpaque(made).takeRetainedValue()
            controller.perform(add, with: object)
            kept.append((sheet, object))
        }
    }
}
