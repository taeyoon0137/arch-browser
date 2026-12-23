// Reports what a page shows on a simulated device, for the device's browser that the app draws around it (`EngineWebContents.devicePageDidChange`). The adapter runs it only while it simulates a device, again in each document.
import Foundation

enum ChromiumDevicePageScript {
    static let world = "ARCHDevicePage"

    /// One report: the document it comes from (the adapter's count when it ran the script), the colors at the page's top and bottom edges, the colors of bars fixed there, the page's own background, its scroll in CSS pixels, whether the scroll followed the user's input, and whether the viewport meta tag now asks for `viewport-fit=cover`.
    struct Report: Decodable {
        var document: Int
        var top: String?
        var bottom: String?
        var topBar: String?
        var bottomBar: String?
        var leftBar: String?
        var rightBar: String?
        var background: String?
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

    /// Reports once now and again after each scroll, resize, and load, and every second and a half for colors that change without one. A scroll counts as the user's when it follows a wheel, touch, pointer, or key event within 600 milliseconds; a script's `scrollTo` does not. The color at an edge is the background of the element there or of the first element it nests in that paints one, then the root's and the body's, then the canvas as Chromium paints it: `rgb(18, 18, 18)` for a page whose `color-scheme`, the root's or its meta tag's, is dark alone, or dark and light while the system is dark, white otherwise. Every color is reported opaque, over the page's own background.
    ///
    /// A bar is found as WebKit finds one (`LocalFrameView::fixedContainerEdges`): from the element 4 pixels inside the middle of the edge outward, the first fixed or sticky one that spans at least 90% of the edge and reaches no farther into the page than the viewport does. The left and right edges find a page's own sidebar this way. Its color is the backgrounds in it that span as much, over one another. An alpha of at least 0.75 counts as opaque, and a bar that blurs what lies behind it, or paints nothing, takes the page's background. An edge keeps its last bar's color after the bar has scrolled away from it, until the bar is hidden or removed, and also under a layer that covers the whole viewport, such as a dialog's dimming. WebKit samples the pixels of a bar painted some other way. A page's script cannot, so a gradient gives its stop nearest the edge, and a bar painted by an image or by narrower parts keeps the color it had or reports none.
    ///
    /// Bars that let the pointer through (`pointer-events: none`) are missed by a hit test, so they are looked up in a list made after the load and, while the page is idle, every few seconds.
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
        if (observer && document.documentElement && observed !== document.head) {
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
      // One pixel painted with `color` over `under`, as `rgb()` text whatever the color's own notation; `solid` drops an alpha from 0.75 up.
      const pixel = new OffscreenCanvas(1, 1).getContext('2d', { willReadFrequently: true });
      const known = new Map();
      const opaque = (color, under, solid = false) => {
        const key = color + under + solid;
        if (!known.has(key)) {
          if (known.size > 64) known.clear();
          const read = colors => {
            pixel.clearRect(0, 0, 1, 1);
            for (const color of colors) { pixel.fillStyle = color; pixel.fillRect(0, 0, 1, 1); }
            return pixel.getImageData(0, 0, 1, 1).data;
          };
          const own = read([color]);
          const [red, green, blue] = solid && own[3] >= 191 ? own : read([under, color]);
          known.set(key, `rgb(${red}, ${green}, ${blue})`);
        }
        return known.get(key);
      };
      const background = () => {
        // The body's color over the root's, which the device's browser shows beyond the page when both paint one.
        let color = canvas();
        for (const element of [document.documentElement, document.body]) {
          const own = element && paint(element);
          if (own) color = opaque(own, color);
        }
        return color;
      };
      const elementAt = (y, x = innerWidth / 2) => {
        let element = document.elementFromPoint(x, y);
        for (let inner; (inner = element?.shadowRoot?.elementFromPoint(x, y)) && inner !== element;) element = inner;
        return element;
      };
      const outer = element => element.assignedSlot || element.parentElement || element.getRootNode().host;
      const colorAt = (y, page) => {
        for (let element = elementAt(y); element; element = outer(element)) {
          const color = paint(element);
          if (color) return opaque(color, page);
        }
        return page;
      };
      const solid = color => opaque(color, 'rgb(0, 0, 0)') === opaque(color, 'rgb(255, 255, 255)');
      // What an element paints at `edge`, the topmost first and down to the first that hides the rest: colors, or `undefined` for a paint whose color no style tells.
      const surface = (element, style, edge) => {
        const paints = [];
        const add = style => {
          const image = style.backgroundImage;
          if (image && image !== 'none') {
            const stops = /gradient\(/.test(image) ? image.match(/(?:rgba?|color|oklch|oklab|lab|lch)\([^()]*\)/g) : null;
            if (!stops) return paints.push(undefined);
            const up = /gradient\((?:to top|0deg)/.test(image), across = /gradient\((?:to left|to right|90deg|270deg)/.test(image);
            paints.push(stops[across ? Math.floor(stops.length / 2) : (edge === 'bottom') !== up ? stops.length - 1 : 0]);
          }
          if (!clear(style.backgroundColor)) paints.push(style.backgroundColor);
        };
        for (const pseudo of ['::after', '::before']) {
          const inner = getComputedStyle(element, pseudo);
          if (inner.content === 'none' || inner.content === 'normal' || inner.display === 'none' || inner.opacity < 0.1 || parseFloat(inner.width) < element.clientWidth * 0.9 || parseFloat(inner.height) < element.clientHeight * 0.9) continue;
          add(inner);
        }
        add(style);
        const end = paints.findIndex(color => color === undefined || solid(color));
        return end < 0 ? paints : paints.slice(0, end + 1);
      };
      const barFrom = (start, page, edge) => {
        const side = edge === 'left' || edge === 'right', layers = [];
        let blurs = false, covered = false, unknown = false;
        for (let element = start; element; element = outer(element)) {
          const style = getComputedStyle(element), box = element.getBoundingClientRect();
          if (style.visibility !== 'visible' || style.opacity < 0.1) continue;
          const tall = box.height >= innerHeight * 0.9, wide = box.width >= innerWidth * 0.9, spans = side ? tall : wide;
          const fits = side ? box.width <= innerWidth * 1.05 : box.height <= innerHeight * 1.05;
          if (style.backdropFilter && style.backdropFilter !== 'none') blurs = true;
          else if (!covered && box.width > 10 && box.height > 10) {
            for (const color of surface(element, style, edge)) {
              if (color === undefined || !spans) unknown = true;
              else { layers.push(color); covered = solid(color); }
            }
          }
          if ((style.position === 'fixed' || style.position === 'sticky') && spans && fits) {
            const large = tall && wide, dims = large && !element.childElementCount && !covered;
            let color = page;
            if (!blurs) {
              if (layers.length) layers.reverse().forEach((layer, index) => { color = opaque(layer, color, !index && !dims); });
              else if (unknown) color = null;
            }
            return { element, color, large };
          }
        }
        return null;
      };
      // The fixed and sticky elements that let the pointer through.
      let passive = [];
      const findPassive = () => {
        passive = Array.from(document.body?.getElementsByTagName('*') ?? []).slice(0, 8000).filter(element => {
          const style = getComputedStyle(element);
          return style.pointerEvents === 'none' && (style.position === 'fixed' || style.position === 'sticky');
        });
      };
      // Whether the page's content paints over what lies behind it at a point.
      const hides = (y, x) => {
        for (let element = elementAt(y, x); element && element !== document.body && element !== document.documentElement; element = outer(element)) {
          const color = getComputedStyle(element).backgroundColor;
          if (!clear(color) && solid(color)) return true;
        }
        return false;
      };
      const barAt = (edge, y, page, x = innerWidth / 2) => {
        const found = barFrom(elementAt(y, x), page, edge);
        if (found) return found;
        for (const element of passive) {
          const box = element.getBoundingClientRect();
          if (x < box.left || x > box.right || y < box.top || y > box.bottom || !surface(element, getComputedStyle(element), edge).length || (getComputedStyle(element).zIndex < 0 && hides(y, x))) continue;
          const bar = barFrom(element, page, edge);
          if (bar?.element === element && !bar.large) return bar;
        }
        return null;
      };
      // An edge keeps its last bar's color once the bar has left it, until the bar is hidden or gone.
      const bars = {};
      const bar = (edge, found) => {
        let last = bars[edge];
        if (last && !(last.element.isConnected && last.element.getClientRects().length && (getComputedStyle(last.element).visibility === 'visible' || (edge === 'top' && last.element.localName === 'header') || (edge === 'bottom' && last.element.localName === 'footer')))) last = null;
        if (found) {
          const keeps = last?.color && (found.large ? found.element !== last.element || last.kept : found.color === null && found.element === last.element);
          last = keeps ? { element: found.element, color: last.color, kept: found.large } : found;
        }
        bars[edge] = last;
        return bars[edge]?.color ?? null;
      };
      const report = () => {
        scheduled = false;
        // While the document is still being read, the app keeps the colors it has.
        if (stopped || !document.body || document.readyState === 'loading') return;
        const page = background(), end = Math.max(0, innerHeight - 1);
        const value = { document: generation, cover, background: page, top: colorAt(0, page), bottom: colorAt(end, page), topBar: bar('top', barAt('top', 4, page)), bottomBar: bar('bottom', barAt('bottom', Math.max(0, end - 4), page)), leftBar: bar('left', barAt('left', innerHeight / 2, page, 4)), rightBar: bar('right', barAt('right', innerHeight / 2, page, Math.max(0, document.documentElement.clientWidth - 5))), y: Math.max(0, scrollY), user: performance.now() - lastInput < 600 };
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
      addEventListener('load', () => { findPassive(); soon(); });
      document.addEventListener('readystatechange', () => watchHead());
      globalThis.__archDevicePageReport = (nextChannel, nextGeneration) => {
        if (nextChannel) channel = nextChannel;
        if (nextGeneration !== undefined) generation = nextGeneration;
        stopped = false; last = ''; observed = undefined;
        clearInterval(timer);
        let ticks = 0;
        timer = setInterval(() => { if (++ticks % 3 === 0) requestIdleCallback(findPassive); soon(); }, 1500);
        findPassive();
        watchHead();
      };
      globalThis.__archDevicePageStop = () => { stopped = true; clearInterval(timer); observer?.disconnect(); observed = undefined; };
      globalThis.__archDevicePageReport(channel, generation);
    }
    """#
}
