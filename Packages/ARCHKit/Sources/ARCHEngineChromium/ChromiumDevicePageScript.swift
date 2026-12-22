// Reports what a page shows on a simulated device, for the device's browser that the app draws around it (`EngineWebContents.devicePageDidChange`). The adapter runs it only while it simulates a device, again in each document.
import Foundation

enum ChromiumDevicePageScript {
    static let world = "ARCHDevicePage"

    /// One report: the document it comes from (the adapter's count when it ran the script), the colors at the page's top and bottom edges, its scroll in CSS pixels, whether the scroll followed the user's input, and whether the viewport meta tag now asks for `viewport-fit=cover`.
    struct Report: Decodable {
        var document: Int
        var top: String?
        var bottom: String?
        var y: Double
        var user: Bool
        var cover: Bool
    }

    /// The script for the document that the adapter counts as `document`, which its reports carry so that one from an earlier document is dropped.
    static func source(document: Int) -> String {
        template.replacingOccurrences(of: "__DOCUMENT__", with: String(document))
    }

    /// Stops the reports until the script runs again.
    static let stop = "() => { globalThis.__archDevicePageStop?.(); }"

    /// Reports once now and again after each scroll, resize, and load, and every second and a half for colors that change without one. A scroll counts as the user's when it follows a wheel, touch, pointer, or key event within 600 milliseconds; a script's `scrollTo` does not. The color at an edge is the background of the element there or of the first element it nests in that paints one, then the root's and the body's, then the canvas as Chromium paints it: `rgb(18, 18, 18)` for a page whose `color-scheme`, the root's or its meta tag's, is dark alone, or dark and light while the system is dark, white otherwise.
    ///
    /// The viewport meta tag is read once and again only when the head changes (a mutation observer on it), so a scroll costs nothing more than before.
    private static let template = #"""
    (channel) => {
      // A reused script (a document resumed from the back/forward cache) takes the new document's id and channel.
      if (globalThis.__archDevicePageReport) { globalThis.__archDevicePageReport(channel, __DOCUMENT__); return; }
      let generation = __DOCUMENT__;
      let lastInput = -1e9, last = '', scheduled = false, stopped = false, timer = 0, cover = false, observer = null, observed = null;
      const readCover = () => {
        cover = /(^|[\s,;])viewport-fit\s*=\s*cover/i.test(Array.from(document.querySelectorAll('meta[name=viewport]')).map(m => m.content).join(','));
      };
      const watchHead = () => {
        if (observer && observed !== document.head) {
          observer.disconnect();
          observed = document.head;
          observer.observe(document.documentElement, { childList: true });
          if (observed) observer.observe(observed, { childList: true, subtree: true, attributes: true, attributeFilter: ['content', 'name'] });
        }
        readCover();
        soon();
      };
      if (typeof MutationObserver === 'function') observer = new MutationObserver(() => watchHead());
      readCover();
      const clear = color => !color || color === 'transparent' || /^rgba\(.*,\s*0\)$/.test(color);
      const paint = element => { const color = getComputedStyle(element).backgroundColor; return clear(color) ? null : color; };
      const canvas = () => {
        // The root's `color-scheme`, else the `color-scheme` meta tag's, which leaves the property `normal`.
        const property = getComputedStyle(document.documentElement).colorScheme || '';
        const scheme = property && property !== 'normal' ? property : (document.querySelector('meta[name="color-scheme"]')?.content || '');
        const dark = /dark/.test(scheme) && (!/light/.test(scheme) || matchMedia('(prefers-color-scheme: dark)').matches);
        return dark ? 'rgb(18, 18, 18)' : 'rgb(255, 255, 255)';
      };
      const colorAt = y => {
        for (let element = document.elementFromPoint(innerWidth / 2, y); element; element = element.parentElement) {
          const color = paint(element);
          if (color) return color;
        }
        return (document.documentElement && paint(document.documentElement)) || (document.body && paint(document.body)) || canvas();
      };
      const report = () => {
        scheduled = false;
        if (stopped) return;
        const value = { document: generation, cover, top: colorAt(0), bottom: colorAt(Math.max(0, innerHeight - 1)), y: Math.max(0, scrollY), user: performance.now() - lastInput < 600 };
        const text = JSON.stringify(value);
        if (text === last) return;
        last = text;
        channel.send(value).catch(() => {});
      };
      const soon = () => { if (!scheduled && !stopped) { scheduled = true; requestAnimationFrame(report); } };
      for (const type of ['wheel', 'touchstart', 'touchmove', 'pointerdown', 'keydown'])
        addEventListener(type, () => { lastInput = performance.now(); }, { capture: true, passive: true });
      addEventListener('scroll', soon, { passive: true });
      addEventListener('resize', soon);
      addEventListener('load', soon);
      globalThis.__archDevicePageReport = (nextChannel, nextGeneration) => {
        if (nextChannel) channel = nextChannel;
        if (nextGeneration !== undefined) generation = nextGeneration;
        stopped = false; last = ''; observed = undefined;
        clearInterval(timer); timer = setInterval(soon, 1500);
        watchHead();
      };
      globalThis.__archDevicePageStop = () => { stopped = true; clearInterval(timer); observer?.disconnect(); observed = undefined; };
      globalThis.__archDevicePageReport(channel, generation);
    }
    """#
}
