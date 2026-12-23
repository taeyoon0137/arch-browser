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

    /// The sheet: the Apple system font for the text a page leaves to the engine's default font, whose own default is a serif face, headings included. Monospaced elements and form controls keep their own fonts, as the engines give them. How controls look is the engines' part: Arch's Chromium engine draws them as WebKit does (`EngineWebContents.setUsesSystemFormControls(_:)`).
    public static let css = """
    :root { font-family: system-ui; }
    """

    /// The layer of the page script's sheet, which the script names before any sheet of the page does, so that the page's layered rules win over it as its unlayered ones do.
    static let layerName = "arch-engine-defaults"
    /// The world of the page script, apart from the page's and other scripts' worlds.
    static let world = "arch.engineDefaults"

    /// Whether the sheet is on in `defaults`: unless the key turns it off.
    public static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: defaultsKey) == nil || defaults.bool(forKey: defaultsKey)
    }

    /// The rules to apply, or nil when the sheet is off or has none.
    static func rules(enabled: Bool, css: String) -> String? {
        let rules = css.trimmingCharacters(in: .whitespacesAndNewlines)
        return enabled && !rules.isEmpty ? rules : nil
    }

    /// The sheet as a user style sheet for every document, for an engine that applies them, or nil when it is off or empty.
    public static func userStyleSheet(enabled: Bool = isOn(in: .standard), css: String = css) -> EngineUserStyleSheet? {
        rules(enabled: enabled, css: css).map { EngineUserStyleSheet(source: $0) }
    }

    /// The page script for an engine without user style sheets, for every frame from document start, or nil when the sheet is off or empty.
    /// It attaches the sheet in its layer as a constructed sheet (`document.adoptedStyleSheets`), which the page's `style-src` policy does not govern, and names the layer in a style element first in the head, or in the root before the head exists, so the layer ranks below every layer of the page. The sheet does not reach shadow trees. A policy that blocks inline styles blocks the element: the page's unlayered rules still win there, and its layered ones then rank below the sheet.
    public static func pageScript(enabled: Bool = isOn(in: .standard), css: String = css, offHosts: Set<String> = EngineDefaultsCompatibility.hosts(in: .standard)) -> EnginePageScript? {
        guard let rules = rules(enabled: enabled, css: css) else { return nil }
        let json = { (text: String) in (try? String(decoding: JSONEncoder().encode(text), as: UTF8.self)) ?? "\"\"" }
        return EnginePageScript(world: world, source: """
        () => {
          // A site in compatibility mode keeps the engine's own look.
          if (location.hostname && \(json(offHosts.sorted().joined(separator: "\n"))).split("\\n").includes(location.hostname.toLowerCase())) return;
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

    /// The page script for a tab's web contents: none where its user style sheets carry the defaults, also while compatibility mode withholds them from its site (`Tab.followCompatibilityMode(in:)`).
    @MainActor static func pageScript(for tab: Tab, in defaults: UserDefaults) -> EnginePageScript? {
        if tab.webContents.appliesUserStyleSheets { return nil }
        if tab.withholdsEngineDefaultSheets, tab.webContents.engineKind != .webKit || PrivateAPIFlags.shared.allows("webkit.userStyleSheets") { return nil }
        return pageScript(enabled: isOn(in: defaults), offHosts: EngineDefaultsCompatibility.hosts(in: defaults))
    }

    /// The page script for an existing web contents: none where its user style sheets are in effect, since they carry the defaults there.
    static func pageScript(for webContents: any EngineWebContents) -> EnginePageScript? {
        webContents.appliesUserStyleSheets ? nil : pageScript(css: css)
    }

    /// What a new web contents of `browser` takes: the user style sheet where the browser's web contents apply them, otherwise the page script. Every page the user sees takes them, tabs and previews alike; the hidden page that reads a Persona's Google accounts takes neither.
    static func parts(for browser: any EngineBrowser, in defaults: UserDefaults) -> (pageScript: EnginePageScript?, userStyleSheets: [EngineUserStyleSheet]) {
        let enabled = isOn(in: defaults)
        return browser.appliesUserStyleSheets ? (nil, userStyleSheet(enabled: enabled, css: css).map { [$0] } ?? [])
            : (pageScript(enabled: enabled, css: css, offHosts: EngineDefaultsCompatibility.hosts(in: defaults)), [])
    }
}

extension BrowserSession {
    /// A WebKit web contents removes its private user style sheets when the flags turn them off and puts them back when they turn on (`EngineWebContents.appliesUserStyleSheets`), so every tab's page scripts follow: the defaults' page script where the sheet is no longer in effect, none where it is again. The page scripts apply from each tab's next document on.
    func followEngineDefaultsFlags() -> AnyCancellable {
        PrivateAPIFlags.shared.objectWillChange.sink { [weak self] in
            // The flags announce a change before they make it.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, EngineDefaultStyles.isOn(in: self.userDefaults) else { return }
                    self.refreshPageScripts(ofTabs: Set(self.allTabs.map(\.id)))
                }
            }
        }
    }
}

/// The sites shown without Arch's engine defaults, Compatibility Mode in the site settings popover: the engine's own look, without the system font for the page's default text and, on Chromium, with Chromium's own form controls. Kept by host in the app's defaults, for every Persona.
public enum EngineDefaultsCompatibility {
    public static let defaultsKey = "ARCHEngineDefaultsOffSites"

    /// The host whose setting applies to `url`, in lowercase, for a web page only.
    static func host(of url: URL?) -> String? {
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        return host.lowercased()
    }

    /// The hosts in compatibility mode.
    public static func hosts(in defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: defaultsKey) ?? [])
    }

    /// Whether the site of `url` is in compatibility mode in `defaults`.
    public static func isOn(for url: URL?, in defaults: UserDefaults) -> Bool {
        host(of: url).map(hosts(in: defaults).contains) ?? false
    }

    /// Turns compatibility mode on or off for the site of `url` in `defaults`.
    static func set(_ isOn: Bool, for url: URL, in defaults: UserDefaults) {
        guard let host = host(of: url) else { return }
        var hosts = hosts(in: defaults)
        if isOn { hosts.insert(host) } else { hosts.remove(host) }
        defaults.set(hosts.sorted(), forKey: defaultsKey)
    }
}

extension Tab {
    /// Takes the engine defaults' user style sheet out of the tab's documents while its committed site is in compatibility mode, and puts it back once it is not. The documents already open take the change at once. Where the sheet was never in effect, as on an engine without user style sheets, the defaults' page script skips the site from the next document on instead (`EngineDefaultStyles.pageScript(enabled:css:offHosts:)`).
    /// Form controls follow the same setting, whatever the sheet does, on an engine that can switch them.
    /// The settings come from `defaults`, the session's own, which the tab holds as `userDefaults`.
    func followCompatibilityMode(in defaults: UserDefaults) {
        let isOff = EngineDefaultStyles.isOn(in: defaults) && EngineDefaultsCompatibility.isOn(for: committedURL ?? url, in: defaults)
        webContents.setUsesSystemFormControls(!isOff)
        if isOff, !withholdsEngineDefaultSheets, webContents.appliesUserStyleSheets {
            webContents.setUserStyleSheets([])
            withheldEngineDefaultsFrom = ObjectIdentifier(webContents)
        } else if !isOff, withholdsEngineDefaultSheets {
            webContents.setUserStyleSheets(EngineDefaultStyles.userStyleSheet(enabled: EngineDefaultStyles.isOn(in: defaults), css: EngineDefaultStyles.css).map { [$0] } ?? [])
            withheldEngineDefaultsFrom = nil
        }
    }

    /// Whether compatibility mode took the engine defaults' sheet out of the tab's current web contents.
    var withholdsEngineDefaultSheets: Bool { withheldEngineDefaultsFrom == ObjectIdentifier(webContents) }
}

extension BrowserSession {
    /// Turns compatibility mode on or off for the site of `url`, and applies it to every open tab of the site at once where the engine's user style sheets carry the defaults, or from each tab's next document on where a page script does.
    func setCompatibilityMode(_ isOn: Bool, for url: URL) {
        EngineDefaultsCompatibility.set(isOn, for: url, in: userDefaults)
        let host = EngineDefaultsCompatibility.host(of: url)
        let tabs = allTabs.filter { EngineDefaultsCompatibility.host(of: $0.committedURL ?? $0.url) == host }
        tabs.forEach { $0.followCompatibilityMode(in: userDefaults) }
        refreshPageScripts(ofTabs: Set(allTabs.map(\.id)))
    }
}
