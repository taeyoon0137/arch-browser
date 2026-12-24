(channel) => {
  // The internal pages' script: flags:// (InternalPage-flags.html) and whats-new:// (InternalPage-whats-new.html, Arch Changes).
  // The app runs this file as a page script (EnginePageScript, world "arch.internalPage", at the document's end, in the main frame only) in every tab,
  // so the whole file is one function expression that the engine calls with the world's channel; it returns at once on any other page.
  // The page draws itself from the state the app sends: it asks for it with {type: "load"}, and the app sends the whole state again whenever it
  // changes (a flag, an availability check, the window's appearance). The page sends the user's actions back: {type: "setFlag"}, {type: "open"},
  // and {type: "close"}. A new state redraws the page in place and keeps the search text, the focus and caret, the scroll position, and each
  // list's open or closed state, and blocks that have come into view do not come in again.
  // The file starts with the function itself, so the engine and `new Function("return " + source)` both read it as one expression.
  const root = document.documentElement;
  const kind = root.dataset.archInternalPage;
  if (location.protocol !== "file:" || (kind !== "flags" && kind !== "whats-new")) return;
  const main = document.getElementById("arch-internal-page");
  if (!main) return;
  const isFlags = kind === "flags";

  /// The color roles the state names, which become the custom properties of the same names in InternalPage.css.
  const colorNames = ["surface", "label", "secondaryLabel", "tertiaryLabel", "edge", "boxFill", "boxEdge", "fieldFill", "fieldEdge", "focusRing",
    "hoverFill", "pressedFill", "accent", "switchTrackOff", "switchKnob", "link", "pageSymbol", "selection"];
  const symbolNames = ["page", "close", "search", "summary", "disclosure", "request", "sparkles", "external"];
  const requestAddress = "https://github.com/taeyoon0137/arch-browser/issues";
  /// The schemes a link in the notes may open; any other link shows as its text.
  const linkSchemes = ["http:", "https:", "flags:", "whats-new:"];

  let state = null;
  const strings = () => (state && state.strings) || {};
  const string = (name) => {
    const value = strings()[name];
    return typeof value === "string" ? value : "";
  };
  const reducedMotionQuery = window.matchMedia("(prefers-reduced-motion: reduce)");
  /// Whether blocks and lists move: not under Reduce Motion, from the app's setting or the system's.
  const reducesMotion = () => Boolean(state && state.reduceMotion) || reducedMotionQuery.matches;
  const send = (message) => {
    try {
      return Promise.resolve(channel.send(message)).catch(() => null);
    } catch (error) {
      return Promise.resolve(null);
    }
  };

  /// Makes an element with attributes, properties (`on…` for listeners, `className`, `text`), and children.
  const make = (tag, options, children) => {
    const element = document.createElement(tag);
    for (const [name, value] of Object.entries(options || {})) {
      if (value === undefined || value === null || value === false) continue;
      if (name === "className") element.className = value;
      else if (name === "text") element.textContent = value;
      else if (name.startsWith("on")) element.addEventListener(name.slice(2), value);
      else element.setAttribute(name, value === true ? "" : String(value));
    }
    for (const child of children || []) {
      if (child === null || child === undefined || child === false) continue;
      element.append(child);
    }
    return element;
  };
  const symbol = (name) => make("span", { className: `symbol symbol-${name}`, "aria-hidden": "true" });

  // MARK: Inline Markdown

  /// Inline Markdown as nodes: `code`, **strong**, *emphasis* or _emphasis_, and [text](address) links. Everything else is text, so the notes cannot add markup.
  const inline = (source) => {
    const fragment = document.createDocumentFragment();
    const text = typeof source === "string" ? source : "";
    const patterns = [
      { type: "code", regex: /`([^`]+)`/ },
      { type: "link", regex: /\[([^\]]+)\]\(([^)\s]+)\)/ },
      { type: "strong", regex: /\*\*(.+?)\*\*/ },
      { type: "strong", regex: /__(.+?)__/ },
      { type: "em", regex: /\*([^*\s](?:[^*]*[^*\s])?)\*/ },
      { type: "em", regex: /(^|[^\p{L}\p{N}_])_([^_\s](?:[^_]*[^_\s])?)_(?![\p{L}\p{N}_])/u },
    ];
    let rest = text;
    while (rest.length > 0) {
      let best = null;
      for (const pattern of patterns) {
        const match = pattern.regex.exec(rest);
        if (!match) continue;
        // The underscore pattern takes the character before the mark, which stays text.
        const lead = pattern.type === "em" && match.length > 2 ? match[1].length : 0;
        const index = match.index + lead;
        if (!best || index < best.index) best = { pattern, match, index, lead };
      }
      if (!best) {
        fragment.append(rest);
        break;
      }
      if (best.index > 0) fragment.append(rest.slice(0, best.index));
      const { match, pattern } = best;
      if (pattern.type === "code") {
        fragment.append(make("code", { text: match[1] }));
      } else if (pattern.type === "link") {
        fragment.append(link(match[1], match[2]));
      } else if (pattern.type === "strong") {
        const strong = make("strong");
        strong.append(inline(match[1]));
        fragment.append(strong);
      } else {
        const em = make("em");
        em.append(inline(match.length > 2 ? match[2] : match[1]));
        fragment.append(em);
      }
      rest = rest.slice(match.index + match[0].length);
    }
    return fragment;
  };

  /// A link that opens in a new tab of the tab's window, through the app; an address Arch would not open shows as its text.
  const link = (label, address, content) => {
    let url = null;
    try {
      url = new URL(address);
    } catch (error) {
      url = null;
    }
    if (!url || !linkSchemes.includes(url.protocol)) return inline(label);
    const anchor = make("a", {
      href: url.href,
      onclick: (event) => {
        event.preventDefault();
        send({ type: "open", url: url.href });
      },
    });
    if (content) anchor.append(...content);
    else anchor.append(inline(label));
    return anchor;
  };

  // MARK: The frame

  const closeButton = make("button", {
    type: "button",
    className: "close-button",
    onclick: () => send({ type: "close" }),
  }, [symbol("close")]);
  const titleText = make("span");
  const title = make("h1", { className: "page-title" }, [titleText, symbol("page")]);
  const lead = make("p", { className: "lead" });
  const content = make("div", { className: "content" });
  const page = make("div", { className: "page" }, [make("header", {}, [title, lead]), content]);
  main.replaceChildren(page, closeButton);

  /// The page's language, appearance, colors, symbols, and names, from the state.
  const applyChrome = () => {
    if (typeof state.lang === "string" && state.lang) root.lang = state.lang;
    root.dataset.page = isFlags ? "flags" : "whatsNew";
    const appearance = state.appearance === "dark" ? "dark" : "light";
    root.dataset.appearance = appearance;
    if (state.reduceMotion) root.dataset.reduceMotion = "";
    else delete root.dataset.reduceMotion;
    root.classList.toggle("is-private", Boolean(state.isPrivate));
    const colors = (state.colors && state.colors[appearance]) || {};
    for (const name of colorNames) {
      if (typeof colors[name] === "string") root.style.setProperty(`--${name}`, colors[name]);
    }
    const symbols = state.symbols || {};
    for (const name of symbolNames) {
      const value = symbols[name];
      if (typeof value === "string" && value.startsWith("data:image/")) root.style.setProperty(`--symbol-${name}`, `url(${JSON.stringify(value)})`);
    }
    if (typeof state.tabTitle === "string") document.title = state.tabTitle;
    titleText.textContent = typeof state.title === "string" ? state.title : "";
    const leadText = isFlags ? string("lead") : "";
    lead.textContent = leadText;
    lead.hidden = !leadText;
    closeButton.setAttribute("aria-label", string("close"));
    closeButton.title = string("close");
  };

  // MARK: Flags

  let flags = null;

  /// Folds case and diacritics, as a localized standard search does.
  const fold = (text) => String(text || "").normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();

  /// The groups with the rows that match the search: a row matches when its title, its detail, or its group's name contains every word of the search.
  const visibleGroups = (groups, query) => {
    const words = fold(query).split(/\s+/).filter(Boolean);
    const result = [];
    for (const group of groups) {
      const rows = (group.rows || []).filter((row) => words.every((word) => [row.title, row.detail, group.title].some((text) => fold(text).includes(word))));
      if (rows.length > 0) result.push({ ...group, rows: words.length === 0 ? group.rows : rows });
    }
    return result;
  };

  const buildFlags = () => {
    const sidebar = make("nav", { className: "flags-sidebar" });
    const input = make("input", {
      type: "search",
      autocomplete: "off",
      spellcheck: "false",
      "data-key": "search",
      oninput: () => renderFlags(),
      onkeydown: (event) => {
        // Escape gives up the focus and keeps the text, as the app's search fields do.
        if (event.key === "Escape") {
          event.preventDefault();
          input.blur();
        }
      },
    });
    const search = make("div", { className: "search-field" }, [make("span", { className: "symbol-holder" }, [symbol("search")]), input]);
    const masterLabel = make("span", { className: "master-label", "aria-hidden": "true" });
    const master = make("input", {
      type: "checkbox",
      role: "switch",
      className: "switch",
      "data-key": "master",
      onchange: () => setFlag({ type: "setFlag", target: "all", on: master.checked }),
    });
    const masterRow = make("div", { className: "master-row" }, [masterLabel, master]);
    const list = make("div", { className: "flags-list" });
    const groupsColumn = make("div", { className: "flags-groups" }, [search, masterRow, list]);
    content.replaceChildren(make("div", { className: "flags" }, [sidebar, groupsColumn]));
    flags = { sidebar, input, masterLabel, master, list, rows: new Map(), structure: null, sections: [], buttons: [] };
    const schedule = () => {
      if (flags.pending) return;
      flags.pending = true;
      requestAnimationFrame(() => {
        flags.pending = false;
        updateCurrentGroup();
      });
    };
    window.addEventListener("scroll", schedule, { passive: true });
    window.addEventListener("resize", schedule);
  };

  /// A row: the title and detail on the leading side and a small switch at the trailing edge, which carries the title as its label and the detail as its description.
  const flagRow = (row) => {
    const key = `${row.target}:${row.id}`;
    let entry = flags.rows.get(key);
    if (!entry) {
      const titleElement = make("div", { className: "flag-title" });
      const detail = make("div", { className: "flag-detail" });
      const input = make("input", {
        type: "checkbox",
        role: "switch",
        className: "switch small",
        "data-key": `row:${key}`,
        onchange: () => setFlag({ type: "setFlag", target: entry.target, id: entry.id, on: input.checked }),
      });
      const element = make("div", { className: "flag-row" }, [make("div", { className: "flag-text", "aria-hidden": "true" }, [titleElement, detail]), input]);
      entry = { element, titleElement, detail, input };
      flags.rows.set(key, entry);
    }
    entry.target = row.target === "api" ? "api" : "feature";
    entry.id = String(row.id);
    entry.titleElement.textContent = row.title || "";
    entry.titleElement.classList.toggle("monospaced", Boolean(row.monospaced));
    entry.detail.textContent = row.detail || "";
    entry.input.checked = Boolean(row.on);
    entry.input.setAttribute("aria-label", row.title || "");
    entry.input.setAttribute("aria-description", row.detail || "");
    return entry;
  };

  const kindTitle = (groupKind) => string(groupKind === "api" ? "privateAPIs" : "features");

  const renderFlags = () => {
    if (!flags) buildFlags();
    const data = state.flags || { allowsPrivateAPIs: false, groups: [] };
    const allows = Boolean(data.allowsPrivateAPIs);
    const query = flags.input.value;
    const groups = visibleGroups(Array.isArray(data.groups) ? data.groups : [], query);
    flags.input.placeholder = string("searchFlags");
    flags.input.setAttribute("aria-label", string("searchFlags"));
    flags.masterLabel.textContent = string("usePrivateAPIs");
    flags.master.setAttribute("aria-label", string("usePrivateAPIs"));
    flags.master.checked = allows;
    flags.sidebar.setAttribute("aria-label", state.title || "");

    const kinds = ["feature", "api"].map((groupKind) => ({ kind: groupKind, groups: groups.filter((group) => (group.kind === "api" ? "api" : "feature") === groupKind) }));
    const emptyText = query.trim() ? string("noMatch").replace("%@", () => query) : string("noFlagsYet");
    const structure = JSON.stringify([groups.length === 0 ? emptyText : "", kinds.map((entry) => [entry.kind, kindTitle(entry.kind),
      entry.groups.map((group) => [group.id, group.title, group.rows.map((row) => `${row.target}:${row.id}`)])])]);

    if (structure !== flags.structure) {
      const focusedKey = document.activeElement && document.activeElement.getAttribute("data-key");
      flags.structure = structure;
      const listNodes = [];
      const sidebarNodes = [];
      flags.sections = [];
      flags.buttons = [];
      if (groups.length === 0) listNodes.push(make("p", { className: "empty-text", text: emptyText }));
      for (const { kind: groupKind, groups: members } of kinds) {
        if (members.length === 0) continue;
        listNodes.push(make("h2", { className: "kind-title", text: kindTitle(groupKind) }));
        sidebarNodes.push(make("h2", { className: "small-heading", text: kindTitle(groupKind) }));
        for (const group of members) {
          const rows = make("div", { className: "flags-rows" }, group.rows.map((row) => flagRow(row).element));
          const section = make("section", { className: "flags-group", "data-group": group.id }, [make("h3", { className: "small-heading", text: group.title }), rows]);
          const button = make("button", {
            type: "button",
            className: "sidebar-row",
            "data-key": `group:${group.id}`,
            onclick: () => {
              const top = section.getBoundingClientRect().top + window.scrollY;
              window.scrollTo({ top, behavior: reducesMotion() ? "auto" : "smooth" });
            },
          }, [make("span", { text: group.title })]);
          flags.sections.push(section);
          flags.buttons.push(button);
          listNodes.push(section);
          sidebarNodes.push(button);
        }
      }
      const scroll = window.scrollY;
      flags.list.replaceChildren(...listNodes);
      flags.sidebar.replaceChildren(...sidebarNodes);
      if (window.scrollY !== scroll) window.scrollTo(0, scroll);
      if (focusedKey && document.activeElement?.getAttribute("data-key") !== focusedKey) {
        const target = main.querySelector(`[data-key="${CSS.escape(focusedKey)}"]`);
        if (target) target.focus({ preventScroll: true });
      }
    } else {
      for (const group of groups) for (const row of group.rows) flagRow(row);
    }
    for (const section of flags.sections) {
      section.classList.toggle("is-disabled", !allows);
      for (const input of section.querySelectorAll("input")) input.disabled = !allows;
    }
    updateCurrentGroup();
  };

  /// Marks the group whose heading has reached the top of the view, the first group before any has, or the last once the page can scroll no further, as the last groups may never reach the top.
  const updateCurrentGroup = () => {
    if (!flags || flags.sections.length === 0) return;
    const scrolled = window.scrollY;
    const atEnd = window.innerHeight + scrolled >= document.documentElement.scrollHeight - 1;
    let current = 0;
    if (atEnd && scrolled > 0) {
      current = flags.sections.length - 1;
    } else {
      flags.sections.forEach((section, index) => {
        if (section.getBoundingClientRect().top <= 24 + 40) current = index;
      });
    }
    flags.buttons.forEach((button, index) => {
      if (index === current) button.setAttribute("aria-current", "location");
      else button.removeAttribute("aria-current");
    });
  };

  // MARK: Arch Changes

  let notes = null;

  const buildNotes = () => {
    notes = {
      signature: null,
      /// Each version's list of fixes, open or closed, by version number.
      open: new Map(),
      /// The blocks that have come into view, by key.
      revealed: new Set(),
      images: [],
      observer: "IntersectionObserver" in window ? new IntersectionObserver(reveal, { rootMargin: "0px 0px -24px 0px", threshold: 0 }) : null,
    };
    window.addEventListener("resize", placeLines);
    if (document.fonts && document.fonts.ready) document.fonts.ready.then(placeLines);
    window.addEventListener("beforeprint", openForPrint);
    window.addEventListener("afterprint", closeAfterPrint);
  };

  /// Marks a block to come into view, unless it has, or motion is reduced.
  const revealable = (element, key) => {
    element.dataset.revealKey = key;
    if (reducesMotion() || !notes.observer) {
      notes.revealed.add(key);
      return element;
    }
    element.classList.add("will-reveal");
    if (notes.revealed.has(key)) element.classList.add("revealed");
    else notes.observer.observe(element);
    return element;
  };

  /// Shows the blocks that came into view together, in document order, each 50 ms after the one before.
  function reveal(entries) {
    const entering = entries.filter((entry) => entry.isIntersecting).map((entry) => entry.target)
      .filter((element) => !element.classList.contains("revealed"));
    if (entering.length === 0) return;
    entering.sort((a, b) => (a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING ? -1 : 1));
    entering.forEach((element, index) => {
      notes.observer.unobserve(element);
      notes.revealed.add(element.dataset.revealKey);
      const delay = `${index * 50}ms`;
      const companions = [element];
      // A date's line comes with its date.
      if (element.classList.contains("day-date")) {
        const line = element.parentElement && element.parentElement.querySelector(":scope > .day-line");
        if (line) companions.push(line);
      }
      for (const target of companions) {
        target.style.setProperty("--reveal-delay", delay);
        // The starting look is in place before the change, so the transition runs from it.
        void getComputedStyle(target).opacity;
        target.classList.add("revealed");
      }
    });
  }

  /// Shows every block that waits to come into view at once, as when Reduce Motion turns on.
  const revealAll = () => {
    for (const element of main.querySelectorAll(".will-reveal")) {
      if (element.dataset.revealKey) notes.revealed.add(element.dataset.revealKey);
      if (notes.observer) notes.observer.unobserve(element);
      element.classList.remove("will-reveal", "revealed");
    }
  };

  /// Opens or closes a version's fixes, moving the list's height unless motion is reduced.
  const setFixesOpen = (details, isOpen, animated) => {
    const body = details.querySelector(":scope > .fixes-body");
    if (details._animation) {
      details._animation.cancel();
      details._animation = null;
    }
    notes.open.set(details.dataset.version, isOpen);
    syncFixes(details, isOpen);
    if (!animated || reducesMotion() || !body || typeof body.animate !== "function") {
      details.open = isOpen;
      return;
    }
    const easing = "cubic-bezier(0.22, 1, 0.36, 1)";
    if (isOpen) {
      details.open = true;
      const height = body.scrollHeight;
      details._animation = body.animate([{ height: "0px", opacity: 0 }, { height: `${height}px`, opacity: 1 }], { duration: 280, easing });
      details._animation.onfinish = () => { details._animation = null; };
    } else {
      const height = body.offsetHeight;
      const animation = body.animate([{ height: `${height}px`, opacity: 1 }, { height: "0px", opacity: 0 }], { duration: 220, easing, fill: "forwards" });
      details._animation = animation;
      animation.onfinish = () => {
        if (details._animation !== animation) return;
        details._animation = null;
        details.open = false;
        animation.cancel();
      };
    }
  };

  /// The disclosure's state as its label, symbol, and accessibility show it. The label says what a click does and how many fixes there are.
  const syncFixes = (details, isOpen) => {
    details.classList.toggle("is-open", isOpen);
    const summary = details.querySelector(":scope > summary");
    if (!summary) return;
    summary.setAttribute("aria-expanded", String(isOpen));
    const count = details.dataset.count;
    const label = string((isOpen ? "hideFix" : "showFix") + (count === "1" ? "" : "es")).replace("%@", () => count);
    summary.querySelector(".fixes-label").textContent = label;
  };

  let printOpened = [];
  function openForPrint() {
    if (printOpened.length) return;
    printOpened = [...main.querySelectorAll("details.fixes:not([open])")];
    for (const details of printOpened) details.open = true;
  }
  function closeAfterPrint() {
    for (const details of printOpened) details.open = false;
    printOpened = [];
  }

  /// Places each day's line from under its dot to above the next day's, which sits where this one does in its day.
  function placeLines() {
    for (const day of main.querySelectorAll(".day")) {
      const dot = day.querySelector(".day-dot");
      if (!dot) continue;
      let top = 0;
      let left = 0;
      for (let element = dot; element && element !== day; element = element.offsetParent) {
        top += element.offsetTop;
        left += element.offsetLeft;
      }
      day.style.setProperty("--dot-top", `${top}px`);
      day.style.setProperty("--dot-left", `${left}px`);
    }
  }

  const imageSource = (image) => {
    const source = image && (state.appearance === "dark" ? image.dark : image.light);
    return typeof source === "string" && (source.startsWith("file:") || source.startsWith("data:image/")) ? source : null;
  };

  const bulletLine = (markdown) => make("li", { className: "bullet-line" }, [
    make("span", { className: "bullet", "aria-hidden": "true", text: "\u2022" }),
    make("span", { className: "text" }, [inline(markdown)]),
  ]);

  const renderVersion = (version, isNewest) => {
    const number = String(version.number || "");
    const key = `version:${number}`;
    const blocks = [revealable(make("h2", { className: "version-number", text: string("version").replace("%@", () => number) }), `${key}:number`)];
    const summary = Array.isArray(version.summary) ? version.summary : [];
    if (summary.length > 0) {
      blocks.push(revealable(make("div", { className: "box summary" }, [
        make("div", { className: "summary-label" }, [symbol("summary"), make("h3", { className: "small-heading", text: string("summary") })]),
        make("ul", { className: "summary-list" }, summary.map(bulletLine)),
      ]), `${key}:summary`));
    }
    (Array.isArray(version.items) ? version.items : []).forEach((item, index) => {
      const parts = [make("h3", { className: "item-title", text: item.title || "" })];
      const source = imageSource(item.image);
      if (source) {
        const image = make("img", { src: source, alt: item.title || "", decoding: "async" });
        notes.images.push({ element: image, image: item.image });
        parts.push(make("figure", { className: "item-figure" }, [
          image,
          item.credit ? make("figcaption", { className: "item-credit" }, [inline(item.credit)]) : null,
        ]));
      }
      for (const paragraph of Array.isArray(item.paragraphs) ? item.paragraphs : []) {
        parts.push(make("p", { className: "item-paragraph" }, [inline(paragraph)]));
      }
      const guide = Array.isArray(item.guide) ? item.guide : [];
      if (guide.length > 0) {
        parts.push(make("div", { className: "box guide" }, [
          make("h4", { className: "small-heading", text: string("howToUse") }),
          ...guide.map((line) => make("p", { className: "guide-line" }, [inline(line)])),
        ]));
      }
      blocks.push(revealable(make("article", { className: "item" }, parts), `${key}:item:${index}`));
    });
    const fixes = Array.isArray(version.fixes) ? version.fixes : [];
    if (fixes.length > 0) {
      // Every version's fixes start closed; a list the user opened or closed stays so.
      const isOpen = notes.open.get(number) === true;
      const summaryElement = make("summary", {
        onclick: (event) => {
          event.preventDefault();
          setFixesOpen(details, !details.classList.contains("is-open"), true);
        },
      }, [
        make("span", { className: "small-heading fixes-print-heading", text: string("fixes") }),
        make("span", { className: "fixes-label" }),
        symbol("disclosure"),
      ]);
      const details = make("details", {
        className: "fixes",
        "data-version": number,
        "data-count": fixes.length,
        open: isOpen,
        // Find in page opens a closed list to show what it found.
        ontoggle: () => {
          if (details._animation || printOpened.includes(details) || details.open === details.classList.contains("is-open")) return;
          notes.open.set(number, details.open);
          syncFixes(details, details.open);
        },
      }, [summaryElement, make("div", { className: "fixes-body" }, [make("ul", { className: "fixes-list" }, fixes.map(bulletLine))])]);
      syncFixes(details, isOpen);
      blocks.push(revealable(details, `${key}:fixes`));
    }
    if (isNewest) {
      // The link and the button are siblings, never nested; their text is plain, never Markdown. The button only asks the app to open the agent composer.
      const issue = link("", requestAddress, [
        make("span", { className: "request-action-text", text: string("featureRequestAction") }),
        symbol("external"),
      ]);
      issue.classList.add("request-action", "request-action-issue");
      const agent = make("button", {
        type: "button",
        className: "request-action request-action-agent",
        onclick: () => { send({ type: "suggestWithAgent" }); },
      }, [
        symbol("sparkles"),
        make("span", { className: "request-action-text", text: string("featureRequestAgent") }),
      ]);
      const row = make("section", { className: "box request-row", "aria-labelledby": `${key}-request-title` }, [
        make("h3", { className: "request-title", id: `${key}-request-title` }, [
          symbol("request"),
          make("span", { className: "request-title-text", text: string("featureRequestTitle") }),
        ]),
        make("p", { className: "request-detail", text: string("featureRequestDetail") }),
        make("div", { className: "request-actions" }, [issue, agent]),
      ]);
      blocks.push(revealable(row, `${key}:request`));
    }
    return make("section", { className: "version" }, blocks);
  };

  const renderWhatsNew = () => {
    if (!notes) buildNotes();
    const data = state.whatsNew || { days: [] };
    const days = Array.isArray(data.days) ? data.days : [];
    if (state.reduceMotion) revealAll();
    const signature = JSON.stringify([days, state.strings, state.lang]);
    if (signature === notes.signature) {
      // The same notes: only the screenshots follow the window's appearance.
      for (const { element, image } of notes.images) {
        const source = imageSource(image);
        if (source && element.getAttribute("src") !== source) element.src = source;
      }
      return;
    }
    notes.signature = signature;
    if (notes.observer) notes.observer.disconnect();
    notes.images = [];
    const scroll = window.scrollY;
    if (days.length === 0) {
      content.replaceChildren(make("p", { className: "notes-empty", text: string("noNotes") }));
      return;
    }
    const dayNodes = days.map((day, dayIndex) => {
      const date = String(day.date || "");
      const versions = Array.isArray(day.versions) ? day.versions : [];
      return make("section", { className: "day" }, [
        revealable(make("div", { className: "day-date" }, [make("span", { className: "day-dot", "aria-hidden": "true" }), make("time", { text: date })]), `date:${date}`),
        make("div", { className: "day-versions" }, versions.map((version, index) => renderVersion(version, dayIndex === 0 && index === 0))),
        dayLine(`date:${date}`),
      ]);
    });
    content.replaceChildren(make("div", { className: "timeline" }, dayNodes));
    placeLines();
    if (window.scrollY !== scroll) window.scrollTo(0, scroll);
  };

  /// The line under a date, which comes into view with it.
  const dayLine = (key) => {
    const line = make("div", { className: "day-line", "aria-hidden": "true" });
    if (!reducesMotion() && notes.observer) {
      line.classList.add("will-reveal");
      if (notes.revealed.has(key)) line.classList.add("revealed");
    }
    return line;
  };

  // MARK: State

  const render = () => {
    applyChrome();
    if (isFlags) renderFlags();
    else renderWhatsNew();
  };

  const apply = (value) => {
    let next = value;
    if (typeof next === "string") {
      try {
        next = JSON.parse(next);
      } catch (error) {
        return;
      }
    }
    if (!next || typeof next !== "object") return;
    state = next;
    render();
  };

  /// Asks for the state again and draws it, for a change the app may not be able to send by itself: on WebKit, messages to the page need a private API, so a switch's change and the system's appearance redraw from the reply as well.
  const refresh = () => send({ type: "load" }).then(apply);
  const setFlag = (message) => send(message).then(refresh);
  window.matchMedia("(prefers-color-scheme: dark)").addEventListener("change", refresh);

  reducedMotionQuery.addEventListener("change", () => {
    if (reducedMotionQuery.matches && notes) revealAll();
  });
  if (typeof channel.onMessage === "function") channel.onMessage(apply);
  send({ type: "load" }).then((reply) => {
    // A state the app sent while the page asked stands, as it is as new as the reply.
    if (!state) apply(reply);
  });
}
