// Hears a loaded page change its icon links, as a page that shows a count of unread items in its icon does, in an isolated world of the main frame.
import Foundation
import WebKit

/// WebKit has no public report of a page's icon, so a loaded document's icon links are watched here, and a change looks the icon up again (`WebKitWebContents.refreshFavicon()`). A document's first links need no report: its load already looks the icon up.
final class WebKitFaviconScript: NSObject, WKScriptMessageHandler {
    private static let name = "archFaviconLinks"
    private static let world = WKContentWorld.world(name: "ARCHFavicon")
    /// Compares the `rel` and resolved address of every icon or manifest link in the head after each change to the head, and reports a difference once per task.
    private static let source = """
    (() => {
      const handler = window.webkit.messageHandlers.archFaviconLinks;
      const send = handler.postMessage.bind(handler);
      const links = () => [...document.querySelectorAll("head link[rel]")]
        .filter(link => /(^|\\s)(icon|apple-touch-icon|apple-touch-icon-precomposed|manifest)(\\s|$)/i.test(link.rel))
        .map(link => link.rel + " " + link.href).join("\\n");
      let last = links();
      let queued = false;
      const check = () => {
        queued = false;
        const current = links();
        if (current === last) return;
        last = current;
        send(current);
      };
      const head = document.head;
      if (!head) return;
      new MutationObserver(() => {
        if (queued) return;
        queued = true;
        setTimeout(check, 0);
      }).observe(head, { childList: true, subtree: true, attributes: true, attributeFilter: ["rel", "href", "sizes", "type"] });
    })();
    """

    /// Adds the script and the handler once per content controller; popups share their opener's.
    static func install(in controller: WKUserContentController) {
        guard !controller.userScripts.contains(where: { $0.source == source }) else { return }
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: world))
        controller.add(WebKitFaviconScript(), contentWorld: world, name: name)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let contents = (message.webView as? WebKitWebView)?.contents else { return }
        contents.refreshFavicon()
    }
}
