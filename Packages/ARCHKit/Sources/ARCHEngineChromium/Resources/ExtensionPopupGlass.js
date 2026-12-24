// Lets the popover's glass show behind an extension popup's page, as it does behind a WebKit popup whose page paints no background. Only the plain backgrounds that fill the whole popup go: the page's own, and those of the panes that hold all of its content. Each goes only while it is a gray about as dark or as light as the glass, so that the text on it stays readable. Everything else keeps its own colors. The engine keeps the popup's base transparent and runs this in a world of its own, in each document and again when the glass changes.
(isDark) => {
    if (globalThis.setPopupGlass) return setPopupGlass(isDark);
    let isGlassDark = isDark;
    const mark = "data-arch-popup-glass";
    const sheet = new CSSStyleSheet();
    const rules = `[${mark}~="canvas"] { background-color: Canvas !important; } [${mark}~="clear"] { background-color: transparent !important; }`;
    // A transition would show a color between the two while it is read, and would run each time the background goes.
    const still = `[${mark}] { transition: none !important; }`;
    // A page that paints nothing shows the canvas of its color scheme.
    const canvas = ":root { background-color: Canvas !important; }";
    const pixel = document.createElement("canvas").getContext("2d", { willReadFrequently: true });
    // The element's background color as red, green, blue, and alpha, whatever notation the style uses.
    const color = (element) => {
        pixel.clearRect(0, 0, 1, 1);
        pixel.fillStyle = getComputedStyle(element).backgroundColor;
        pixel.fillRect(0, 0, 1, 1);
        return pixel.getImageData(0, 0, 1, 1).data;
    };
    const hasImage = (element) => getComputedStyle(element).backgroundImage !== "none";
    const paints = (element) => color(element)[3] > 0 || hasImage(element);
    // Close to black over dark glass or to white over light glass, and without a hue. A color of the extension's own stays with the text that was chosen for it.
    const matchesGlass = (element) => {
        const [red, green, blue] = color(element);
        const light = red * 0.2126 + green * 0.7152 + blue * 0.0722;
        return !hasImage(element) && Math.max(red, green, blue) - Math.min(red, green, blue) <= 48 && (isGlassDark ? light < 96 : light > 192);
    };
    const fills = (box) => box.left <= 1 && box.top <= 1 && box.right >= innerWidth - 1 && box.bottom >= innerHeight - 1;
    // The page's root and body, then each pane inside that fills the popup. A pane laid over other content, such as a dialog's, ends the search.
    const panes = () => {
        const found = [document.documentElement, document.body];
        for (let parent = document.body; parent;) {
            const boxes = [...parent.children].map((element) => [element, element.getBoundingClientRect()]).filter(([, box]) => box.width > 0 && box.height > 0);
            const [pane] = boxes.find(([, box]) => fills(box)) ?? [];
            const isOver = pane && boxes.length > 1 && ["absolute", "fixed"].includes(getComputedStyle(pane).position);
            parent = isOver ? null : pane;
            if (parent) found.push(parent);
        }
        return found;
    };
    // The page's scripts can see the marks, so only a change writes them.
    const setMark = (element, value) => {
        if (element.getAttribute(mark) !== value) element.setAttribute(mark, value);
    };
    let marked = [];
    // Reads the panes' own backgrounds again and clears those that match the glass. A page's transition on a pane ends first, since reading would cut it short.
    const update = (hasNewStyle) => {
        if (!document.body) return;
        const found = panes();
        const hasSheet = document.adoptedStyleSheets.includes(sheet);
        if (hasSheet && !hasNewStyle && found.length === marked.length && found.every((element, index) => element === marked[index])) return;
        if (found.some((element) => element.getAnimations().some((animation) => animation.transitionProperty && animation.transitionProperty !== "background-color"))) {
            setTimeout(() => schedule(true), 100);
            return;
        }
        if (!hasSheet) document.adoptedStyleSheets.push(sheet);
        for (const element of marked) if (!found.includes(element)) element.removeAttribute(mark);
        marked = found;
        for (const element of marked) if (!element.hasAttribute(mark)) element.setAttribute(mark, "");
        const [root, body] = marked;
        sheet.replaceSync(still);
        const needsCanvas = !paints(root) && !paints(body);
        if (needsCanvas) sheet.replaceSync(still + canvas);
        const isCard = paints(root) && !fills(body.getBoundingClientRect());
        const cleared = new Set();
        // From the outside in, up to the first background that has to stay. Without the root's background, one that stays on the body would spread over the whole popup.
        for (const element of marked.filter(paints)) {
            if (!matchesGlass(element) || (element === body && isCard)) {
                if (element === body) cleared.clear();
                break;
            }
            cleared.add(element);
        }
        for (const element of marked) setMark(element, [element === root && needsCanvas && "canvas", cleared.has(element) && "clear"].filter(Boolean).join(" "));
        sheet.replaceSync(rules + still);
        // The background changes here, before the page's transitions are back.
        marked.forEach(color);
        sheet.replaceSync(rules);
        observeStyles();
    };
    let isWaiting = false, hasNewStyle = false;
    const schedule = (isNewStyle) => {
        hasNewStyle ||= isNewStyle;
        if (isWaiting) return;
        isWaiting = true;
        requestAnimationFrame(() => {
            const isNew = hasNewStyle;
            isWaiting = hasNewStyle = false;
            update(isNew);
        });
    };
    // Pages switch themes through attributes of these elements or through the styles in the head.
    const styles = new MutationObserver((records) => { if (records.some((record) => record.attributeName !== mark)) schedule(true); });
    const observeStyles = () => {
        styles.disconnect();
        for (const element of marked) styles.observe(element, { attributes: true });
        if (document.head) styles.observe(document.head, { subtree: true, childList: true, characterData: true, attributes: true });
    };
    globalThis.setPopupGlass = (isDark) => {
        isGlassDark = isDark;
        schedule(true);
    };
    update(true);
    // Pages draw their panes from scripts.
    new MutationObserver(() => schedule(false)).observe(document.documentElement, { subtree: true, childList: true });
    matchMedia("(prefers-color-scheme: dark)").addEventListener("change", () => schedule(true));
    // Style sheets and images load late, and a style rule that a script adds shows only in what follows a click or a transition.
    for (const type of ["load", "click", "transitionend"]) document.addEventListener(type, () => schedule(true), true);
    addEventListener("load", () => schedule(true));
    addEventListener("resize", () => schedule(false));
}
