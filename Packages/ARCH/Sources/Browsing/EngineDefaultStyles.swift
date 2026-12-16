// Arch's engine defaults: an app-wide style sheet between the engine's own defaults and the page's styles (`docs/engine-protocol.md`, Engine defaults).
import ARCHEngine
import ARCHPrivateAPI
import Combine
import Foundation

/// An app-wide sheet that replaces what the engines draw when a page says nothing. Every rule of the page wins over it.
/// Where the engine applies user style sheets, it goes in at the user origin, which ranks below every author rule (`userStyleSheet(enabled:css:)`). Otherwise a page script puts it in a layer that it declares first in the document (`pageScript(enabled:css:)`).
public enum EngineDefaultStyles {
    /// The defaults key that turns the sheet off when false. On by default.
    public static let defaultsKey = "ARCHEngineDefaultStyles"

    /// The sheet: the Apple system font for the text a page leaves to the engine's default font, whose own default is a serif face, headings included. Monospaced elements and form controls keep their own fonts, as the engines give them. How controls look is left to each engine; matching them belongs in the engines (`docs/plan.md`, Engine defaults).
    public static let css = """
    :root { font-family: system-ui; }
    """

    /// The layer of the page script's sheet, which the script names before any sheet of the page does, so that the page's layered rules win over it as its unlayered ones do.
    static let layerName = "arch-engine-defaults"
    /// The world of the page script, apart from the page's and other scripts' worlds.
    static let world = "arch.engineDefaults"

    /// Whether the sheet is on in `defaults`: unless the key turns it off.
    public static func isOn(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) == nil || defaults.bool(forKey: defaultsKey)
    }

    /// The rules to apply, or nil when the sheet is off or has none.
    static func rules(enabled: Bool, css: String) -> String? {
        let rules = css.trimmingCharacters(in: .whitespacesAndNewlines)
        return enabled && !rules.isEmpty ? rules : nil
    }

    /// The sheet as a user style sheet for every document, for an engine that applies them, or nil when it is off or empty.
    public static func userStyleSheet(enabled: Bool = isOn(), css: String = css) -> EngineUserStyleSheet? {
        rules(enabled: enabled, css: css).map { EngineUserStyleSheet(source: $0) }
    }

    /// The page script for an engine without user style sheets, for every frame from document start, or nil when the sheet is off or empty.
    /// It attaches the sheet in its layer as a constructed sheet (`document.adoptedStyleSheets`), which the page's `style-src` policy does not govern, and names the layer in a style element first in the head, or in the root before the head exists, so the layer ranks below every layer of the page. The sheet does not reach shadow trees. A policy that blocks inline styles blocks the element: the page's unlayered rules still win there, and its layered ones then rank below the sheet.
    public static func pageScript(enabled: Bool = isOn(), css: String = css) -> EnginePageScript? {
        guard let rules = rules(enabled: enabled, css: css) else { return nil }
        let json = { (text: String) in (try? String(decoding: JSONEncoder().encode(text), as: UTF8.self)) ?? "\"\"" }
        return EnginePageScript(world: world, source: """
        () => {
          const sheet = new CSSStyleSheet();
          sheet.replaceSync(\(json("@layer \(layerName) {\n\(rules)\n}")));
          let order = null, blocked = false, awaitsRoot = null;
          const attach = () => {
            const list = document.adoptedStyleSheets;
            if (list[0] !== sheet) document.adoptedStyleSheets = [sheet, ...list.filter((s) => s !== sheet)];
            if (blocked) return;
            const parent = document.head || document.documentElement;
            if (!parent) {
              // Chromium starts the script before the parser makes the root element; the element goes in as soon as it does.
              if (!awaitsRoot) {
                awaitsRoot = new MutationObserver(() => { if (document.documentElement) { awaitsRoot.disconnect(); awaitsRoot = null; attach(); } });
                awaitsRoot.observe(document, { childList: true });
              }
              return;
            }
            if (!order) { order = document.createElement("style"); order.textContent = \(json("@layer \(layerName);")); }
            if (parent.firstChild !== order) parent.insertBefore(order, parent.firstChild);
            if (!order.sheet) { blocked = true; order.remove(); }
          };
          attach();
          // A page may replace the document's sheets or its head; the sheet and the layer's name go back at these moments.
          document.addEventListener("DOMContentLoaded", attach, true);
          addEventListener("load", attach, true);
        }
        """, injectionTime: .documentStart, mainFrameOnly: false)
    }

    /// The page script for an existing web contents: none where its user style sheets are in effect, since they carry the defaults there.
    static func pageScript(for webContents: any EngineWebContents) -> EnginePageScript? {
        webContents.appliesUserStyleSheets ? nil : pageScript(css: css)
    }

    /// What a new web contents of `browser` takes: the user style sheet where the browser's web contents apply them, otherwise the page script. Every page the user sees takes them, tabs and previews alike; the hidden page that reads a Persona's Google accounts takes neither.
    static func parts(for browser: any EngineBrowser, enabled: Bool = isOn()) -> (pageScript: EnginePageScript?, userStyleSheets: [EngineUserStyleSheet]) {
        browser.appliesUserStyleSheets ? (nil, userStyleSheet(enabled: enabled, css: css).map { [$0] } ?? []) : (pageScript(enabled: enabled, css: css), [])
    }
}

extension BrowserSession {
    /// A WebKit web contents removes its private user style sheets when the flags turn them off and puts them back when they turn on (`EngineWebContents.appliesUserStyleSheets`), so every tab's page scripts follow: the defaults' page script where the sheet is no longer in effect, none where it is again. The page scripts apply from each tab's next document on.
    func followEngineDefaultsFlags() -> AnyCancellable {
        PrivateAPIFlags.shared.objectWillChange.sink { [weak self] in
            // The flags announce a change before they make it.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, EngineDefaultStyles.isOn() else { return }
                    self.refreshPageScripts(ofTabs: Set(self.allTabs.map(\.id)))
                }
            }
        }
    }
}
