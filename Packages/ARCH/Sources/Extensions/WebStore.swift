// The Web Store's addresses, which no other file names (`docs/web-store.md`): Google's public update endpoint, which Arch asks for an extension's current package, and the hosts of the store's extension pages, whose addresses name the extension to install, as does a pasted identifier.
// The store's install button names another browser product, which `pageScript` renames here as well.
import ARCHEngine
import Foundation

/// Recognizes extension identifiers in supported Web Store pages.
public enum WebStore {
    /// The update endpoint, which Chromium's extension updater asks about extensions by identifier (`docs/web-store.md`, Facts).
    static let updateEndpoint = URL(string: "https://clients2.google.com/service/update2/crx")!
    /// The hosts of store pages, the current one first, from which the tests also build their addresses. Both host names name another browser product, which `AGENTS.md` allows only here, in the tests, and in `docs/web-store.md`.
    static let pageHosts = ["chromewebstore.google.com", "chrome.google.com"]
    /// The path to an extension's page on each of `pageHosts`, in the same order, before the optional slug and the identifier: `/detail/` on the current host, and `/webstore/detail/` on the older one, which redirects there.
    static let pagePaths: [[String]] = [["detail"], ["webstore", "detail"]]
    /// The store's front page on the current host, which the site settings popover's add tile opens in a new tab, where a store page's row then installs an extension.
    public static var homeURL: URL { URL(string: "https://\(pageHosts[0])/")! }

    /// Whether `text` is the update address that a Chromium-format profile records in the manifest of an extension from the Web Store (`update_url`): the update endpoint, over `https` or `http`, in any case, with or without a closing slash. Another store's update address is not.
    public static func isUpdateURL(_ text: String) -> Bool {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return false }
        let path = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
        return url.host?.lowercased() == updateEndpoint.host && path == updateEndpoint.path
    }

    /// The identifier of the extension whose store page `url` is, or nil for any other address.
    public static func extensionID(in url: URL) -> String? {
        extensionID(in: url, pageHosts: pageHosts)
    }

    /// The identifier that typed or pasted text names: a store page's address, with or without `https://`, or a bare identifier, without case and spaces at either end.
    public static func extensionID(from text: String) -> String? {
        extensionID(from: text, pageHosts: pageHosts)
    }

    /// `extensionID(in:)` with the store's page hosts in `pageHosts`, which the tests choose until the store's own are written. A page is `https://<host>/<page path>/<slug>/<identifier>`, where the slug is optional and a query or fragment may follow; the store's other pages, such as categories and search, hold no identifier.
    static func extensionID(in url: URL, pageHosts: [String]) -> String? {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(),
              let index = pageHosts.firstIndex(where: { $0.lowercased() == host }), index < pagePaths.count else { return nil }
        let path = pagePaths[index]
        let components = url.pathComponents.filter { $0 != "/" }
        guard (path.count + 1...path.count + 2).contains(components.count),
              zip(components, path).allSatisfy({ $0.lowercased() == $1 }), let last = components.last else { return nil }
        return identifier(last)
    }

    /// `extensionID(from:)` with the store's page hosts in `pageHosts`.
    static func extensionID(from text: String, pageHosts: [String]) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = identifier(text) { return id }
        guard let url = URL(string: text.contains("://") ? text : "https://" + text) else { return nil }
        return extensionID(in: url, pageHosts: pageHosts)
    }

    // MARK: Store pages

    /// The world of `pageScript`, apart from every plugin's (`ARCHPlugin.<id>`).
    public static let pageWorld = "arch.webStore"
    /// What `pageScript` sends when the user clicks the install button in a WebKit tab.
    public static let installMessage = "install"

    /// Runs in the main frame of every page and acts only on the store's pages (`pageHosts`). The store names its own browser product on its install button, in the page's language, as "Add to …" or "Remove from …"; the script puts Arch's name in its place.
    /// It renames only buttons in the section that holds the page's title (`main h1`), so the store's other buttons that name that product, such as its download offer, keep their text. It renames again whenever the store's page rewrites the button.
    /// It also hides the store's offers to switch to that product, on both engines: the notice above the item's section (a sibling before it whose text names the product), and the Google bar's callout (`#gb`, the frame named `callout`).
    /// WebKit lacks the store's install interface, so the store shows the button disabled there. Where the browser has no `navigator.userAgentData`, as WebKit, the script enables it, and a click the user makes sends `installMessage` instead of reaching the store, which the tab answers with Arch's store install. Chromium keeps the store's own button, whose install prompt reaches Arch's runtime (`docs/web-store.md`, Chromium's store button).
    public static let pageScript = EnginePageScript(world: pageWorld, source: """
    (channel) => {
      const hosts = \(jsonArray(pageHosts));
      if (!hosts.includes(location.hostname.toLowerCase())) return;
      const product = /\\b\(storeProduct)\\b/;
      const products = /\\b\(storeProduct)\\b/g;
      const enables = !("userAgentData" in navigator);
      const renamed = new WeakSet();
      const installButtons = () => {
        const header = document.querySelector("main h1")?.closest("section");
        if (!header) return [];
        return [...header.querySelectorAll("button")].filter((button) => renamed.has(button) || product.test(button.textContent));
      };
      const rename = (button) => {
        renamed.add(button);
        const walker = document.createTreeWalker(button, NodeFilter.SHOW_TEXT);
        for (let node = walker.nextNode(); node; node = walker.nextNode()) {
          if (product.test(node.data)) node.data = node.data.replace(products, "Arch");
        }
        for (const name of ["aria-label", "title"]) {
          const value = button.getAttribute(name);
          if (value && product.test(value)) button.setAttribute(name, value.replace(products, "Arch"));
        }
        if (enables && (button.disabled || button.getAttribute("aria-disabled") === "true")) {
          button.disabled = false;
          button.removeAttribute("aria-disabled");
        }
      };
      const hide = (element) => element.style.setProperty("display", "none", "important");
      const offers = () => {
        const header = document.querySelector("main h1")?.closest("section");
        const before = [];
        for (let sibling = header?.previousElementSibling; sibling; sibling = sibling.previousElementSibling) before.push(sibling);
        return before.filter((element) => product.test(element.textContent));
      };
      const style = document.createElement("style");
      style.textContent = "#gb div:has(> iframe[name=callout]) { display: none !important; }";
      (document.head ?? document.documentElement).append(style);
      let pending = false;
      const update = () => {
        pending = false;
        installButtons().forEach(rename);
        offers().forEach(hide);
      };
      new MutationObserver(() => {
        if (pending) return;
        pending = true;
        queueMicrotask(update);
      }).observe(document.documentElement, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ["disabled", "aria-disabled"] });
      update();
      if (!enables) return;
      addEventListener("click", (event) => {
        const button = event.target instanceof Element ? event.target.closest("button") : null;
        if (!event.isTrusted || !button || !installButtons().includes(button)) return;
        event.preventDefault();
        event.stopImmediatePropagation();
        channel.send("\(installMessage)");
      }, true);
    }
    """, injectionTime: .documentEnd, mainFrameOnly: true)

    /// The browser product that the store's install button names.
    static let storeProduct = "Chrome"

    private static func jsonArray(_ strings: [String]) -> String {
        "[" + strings.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
    }

    /// `text` in lowercase when it is an extension identifier: 32 letters from `a` to `p` in any case (`docs/plugins.md`, Identifier); otherwise nil.
    static func identifier(_ text: some StringProtocol) -> String? {
        let id = text.lowercased()
        guard id.utf8.count == 32, id.utf8.allSatisfy({ (UInt8(ascii: "a")...UInt8(ascii: "p")).contains($0) }) else { return nil }
        return id
    }
}
