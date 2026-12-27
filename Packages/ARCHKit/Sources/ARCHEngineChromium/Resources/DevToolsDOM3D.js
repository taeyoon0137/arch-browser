// The 3D View panel of Chromium's developer tools in Arch: the page's elements as layers in space, each raised above
// the element it nests in, so the nesting shows as height. The engine runs this script in the front-end's main frame
// after DevToolsFrontend.js. It builds on the front-end's own modules, so it runs only while the app's flags allow
// (`window.__archDevToolsUsesFrontendModules`).
//
// The view draws on a canvas with its own projection. It offers dashed lines dropped from each element's corners to the
// element it nests in, the box model's margin, border, and padding, element names with their IDs and classes, the
// spacing between levels, the deepest level shown, the selected element's subtree alone, and colors by depth or by
// the page's own backgrounds. It shows the page's own document: a frame in the page shows as its element alone, without
// the elements inside it.
// Hovering a layer highlights its element in the page; clicking selects it in the Elements panel.
(() => {
  if (window.__archDevToolsDOM3D || window.__archDevToolsUsesFrontendModules === false) {
    return;
  }
  window.__archDevToolsDOM3D = true;

  // The engine runs this script without a base URL of its own, so the front-end's modules load by their full address.
  const load = path => import(new URL(path, document.baseURI).href);

  // The words, in English, their source. The app passes its translations for every language it has
  // (`window.__archDevToolsStringsByLanguage`), and the view shows the one for the tools' own language setting.
  const english = {
    title: '3D View', refresh: 'Refresh', reset: 'Reset View', front: 'Face Front', connections: 'Connections',
    connectionsTip: 'Drop dashed lines from each element\u2019s corners to the element it nests in',
    boxModel: 'Box Model', boxModelTip: 'Show each element\u2019s margin, border, and padding', labels: 'Names',
    labelsTip: 'Show each element\u2019s tag name, ID, and classes', subtree: 'Selection Only',
    subtreeTip: 'Show only the selected element and the elements inside it', spacing: 'Spacing', depth: 'Depth',
    colors: 'Colors', byDepth: 'By Depth', byPage: 'Page Colors',
    hint: 'Drag to turn \u00b7 Shift-drag or scroll to move \u00b7 Pinch or \u2318-scroll to zoom \u00b7 Click to select',
    empty: 'The page has no elements to show.', level: 'depth', padding: 'padding', margin: 'margin', children: 'children',
    capped: 'Showing the first 5,000 elements',
  };
  let text = english;
  // The words for the front-end's locale, such as `ko` or `en-US`: the app's table for that language, or English where
  // the app has none. An app that passes one language alone (`window.__archDevToolsStrings`), or a front-end whose
  // locale cannot be read, shows that language.
  const wordsFor = locale => {
    const byLanguage = window.__archDevToolsStringsByLanguage;
    if (!byLanguage || !locale) {
      return {...english, ...(window.__archDevToolsStrings ?? {})};
    }
    const wanted = String(locale).toLowerCase();
    const language = tag => tag.toLowerCase().split('-')[0];
    const names = Object.keys(byLanguage);
    const name = names.find(tag => tag.toLowerCase() === wanted) ?? names.find(tag => tag.toLowerCase() === language(wanted)) ??
        names.find(tag => language(tag) === language(wanted));
    return {...english, ...(byLanguage.en ?? {}), ...(name ? byLanguage[name] : {})};
  };
  // The front-end settles its locale once, before it builds its window, from its Language setting.
  const toolsLocale = async () => {
    try {
      const i18n = await load('./core/i18n/i18n.js');
      return i18n.DevToolsLocale.DevToolsLocale.instance().locale;
    } catch {
      return null;
    }
  };

  // The box model's colors, as the front-end's own element highlight draws them.
  const boxColors = {
    margin: 'rgb(246 178 107 / 55%)',
    border: 'rgb(255 229 153 / 60%)',
    padding: 'rgb(147 196 125 / 55%)',
  };
  const boxStyles = [
    'margin-top', 'margin-right', 'margin-bottom', 'margin-left',
    'border-top-width', 'border-right-width', 'border-bottom-width', 'border-left-width',
    'padding-top', 'padding-right', 'padding-bottom', 'padding-left',
    'background-color', 'visibility',
  ];
  // How far a point in front of the stage may come toward the viewer before the perspective flattens it.
  const perspective = 1800;

  const addView = async () => {
    const [UI, SDK, Common] = await Promise.all([
      load('./ui/legacy/legacy.js'), load('./core/sdk/sdk.js'), load('./core/common/common.js'),
    ]);
    let inspectorView = null;
    for (let tries = 0; tries < 600 && !inspectorView; tries++) {
      inspectorView = UI.InspectorView.InspectorView.maybeGetInspectorViewInstance();
      if (!inspectorView) {
        await new Promise(resolve => setTimeout(resolve, 100));
      }
    }
    if (!inspectorView || inspectorView.hasPanel('arch-3d-view')) {
      return;
    }
    text = wordsFor(await toolsLocale());
    const settings = Common.Settings.Settings.instance();
    const setting = (name, value) => settings.createSetting(`arch-3d-view-${name}`, value);
    const options = {
      connections: setting('connections', true),
      boxModel: setting('box-model', false),
      labels: setting('labels', true),
      subtree: setting('subtree', false),
      spacing: setting('spacing', 50),
      colors: setting('colors', 'depth'),
    };

    class View3D extends UI.View.SimpleView {
      constructor() {
        super({title: text.title, viewId: 'arch-3d-view', useShadowDom: true});
        this.contentElement.classList.add('vbox', 'flex-auto');
        this.items = [];
        this.maxDepth = 0;
        this.shownDepth = Infinity;
        this.hovered = null;
        this.resetCamera(false);

        this.contentElement.append(this.makeToolbar(), this.makeOptionsBar());
        this.host = document.createElement('div');
        Object.assign(this.host.style, {
          flex: 'auto', position: 'relative', overflow: 'hidden', cursor: 'grab', touchAction: 'none',
          userSelect: 'none', background: 'var(--sys-color-cdt-base-container)',
        });
        this.canvas = document.createElement('canvas');
        Object.assign(this.canvas.style, {position: 'absolute', inset: '0', width: '100%', height: '100%'});
        this.host.append(this.canvas);
        this.contentElement.append(this.host);

        this.status = document.createElement('div');
        Object.assign(this.status.style, {
          flex: 'none', padding: '4px 8px', borderTop: '1px solid var(--sys-color-divider)',
          color: 'var(--sys-color-on-surface-subtle)', fontFamily: 'var(--default-font-family)',
          whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis',
        });
        this.status.textContent = this.idleStatus();
        this.contentElement.append(this.status);

        new ResizeObserver(() => this.draw()).observe(this.host);
        // The canvas holds the colors it was painted with, so it paints again when the front-end changes between its
        // light and dark themes, which it marks with a class on the root element, and when the app replaces its color
        // tokens in tools that are open, which the engine tells the window with this event.
        new MutationObserver(() => this.draw()).observe(document.documentElement, {attributes: true, attributeFilter: ['class']});
        window.addEventListener('archcolortokenschange', () => this.draw());
        this.installInput();
        const targetManager = SDK.TargetManager.TargetManager.instance();
        const refreshSoon = () => this.refreshSoon();
        for (const event of ['DocumentUpdated', 'NodeInserted', 'NodeRemoved', 'AttrModified', 'AttrRemoved']) {
          targetManager.addModelListener(SDK.DOMModel.DOMModel, event, refreshSoon);
        }
        // A page that changes size lays its elements out again without changing its document.
        if (SDK.ResourceTreeModel?.ResourceTreeModel) {
          targetManager.addModelListener(SDK.ResourceTreeModel.ResourceTreeModel, 'FrameResized', refreshSoon);
        }
        // The element selected in Elements shows outlined, and is the root of the subtree when only it shows.
        UI.Context.Context.instance().addFlavorChangeListener(SDK.DOMModel.DOMNode, event => {
          this.selectedBackendNodeId = event.data?.backendNodeId();
          if (options.subtree.get()) {
            this.layout();
          }
          this.draw();
        });
      }

      makeToolbar() {
        const toolbar = document.createElement('devtools-toolbar');
        toolbar.wrappable = true;
        toolbar.style.borderBottom = '1px solid var(--sys-color-divider)';
        const button = (title, glyph, action) => {
          const item = new UI.Toolbar.ToolbarButton(title, glyph);
          item.addEventListener(UI.Toolbar.ToolbarButton.Events.CLICK, action);
          toolbar.appendToolbarItem(item);
        };
        button(text.refresh, 'refresh', () => void this.refresh().catch(() => {}));
        button(text.reset, 'replay', () => this.resetCamera());
        button(text.front, '3d-center', () => this.setCamera({rotateX: 0, rotateY: 0}));
        toolbar.appendSeparator();
        const checkbox = (title, tip, value) => {
          const item = new UI.Toolbar.ToolbarCheckbox(title, tip, () => {
            value.set(item.checked());
            if (value === options.subtree) {
              this.layout();
            }
            this.draw();
          });
          item.setChecked(value.get());
          toolbar.appendToolbarItem(item);
        };
        checkbox(text.connections, text.connectionsTip, options.connections);
        checkbox(text.boxModel, text.boxModelTip, options.boxModel);
        checkbox(text.labels, text.labelsTip, options.labels);
        checkbox(text.subtree, text.subtreeTip, options.subtree);
        return toolbar;
      }

      makeOptionsBar() {
        const bar = document.createElement('div');
        Object.assign(bar.style, {
          flex: 'none', display: 'flex', flexWrap: 'wrap', alignItems: 'center', gap: '4px 16px',
          padding: '4px 8px', borderBottom: '1px solid var(--sys-color-divider)',
          fontFamily: 'var(--default-font-family)', color: 'var(--sys-color-on-surface)',
        });
        const slider = (title, min, max, value, onInput) => {
          const label = document.createElement('label');
          Object.assign(label.style, {display: 'flex', alignItems: 'center', gap: '6px'});
          const input = document.createElement('input');
          input.type = 'range';
          input.min = String(min);
          input.max = String(max);
          input.value = String(value);
          input.style.width = '110px';
          const shown = document.createElement('span');
          Object.assign(shown.style, {minWidth: '2.5em', color: 'var(--sys-color-on-surface-subtle)'});
          input.addEventListener('input', () => onInput(Number(input.value), shown));
          label.append(title, input, shown);
          bar.append(label);
          return {input, shown};
        };
        this.spacingControl = slider(text.spacing, 0, 100, options.spacing.get(), (value, shown) => {
          options.spacing.set(value);
          shown.textContent = `${value}`;
          this.draw();
        });
        this.spacingControl.shown.textContent = `${options.spacing.get()}`;
        this.depthControl = slider(text.depth, 0, 1, 1, (value, shown) => {
          this.shownDepth = value >= this.maxDepth ? Infinity : value;
          shown.textContent = `${value}/${this.maxDepth}`;
          this.draw();
        });

        const colors = document.createElement('label');
        Object.assign(colors.style, {display: 'flex', alignItems: 'center', gap: '6px'});
        const select = document.createElement('select');
        for (const [value, title] of [['depth', text.byDepth], ['page', text.byPage]]) {
          const option = document.createElement('option');
          option.value = value;
          option.textContent = title;
          select.append(option);
        }
        // The menu keeps the front-end's own look for a select, its arrow included.
        select.value = options.colors.get();
        select.addEventListener('change', () => {
          options.colors.set(select.value);
          this.draw();
        });
        colors.append(text.colors, select);
        bar.append(colors);
        return bar;
      }

      wasShown() {
        super.wasShown();
        void this.refresh().catch(() => {});
      }

      willHide() {
        this.hover(null);
        super.willHide();
      }

      resetCamera(draw = true) {
        this.camera = {rotateX: 30, rotateY: -35, zoom: 1, panX: 0, panY: 0};
        if (draw) {
          this.draw();
        }
      }

      setCamera(camera) {
        Object.assign(this.camera, camera);
        this.draw();
      }

      installInput() {
        let drag = null;
        this.host.addEventListener('pointerdown', event => {
          if (event.button !== 0) {
            return;
          }
          drag = {x: event.clientX, y: event.clientY, moved: false, pan: event.shiftKey, ...this.camera};
          this.host.setPointerCapture(event.pointerId);
        });
        this.host.addEventListener('pointermove', event => {
          if (!drag) {
            this.hover(this.itemAt(event));
            return;
          }
          const dx = event.clientX - drag.x;
          const dy = event.clientY - drag.y;
          if (Math.abs(dx) + Math.abs(dy) > 3) {
            drag.moved = true;
            this.host.style.cursor = 'grabbing';
          }
          if (drag.pan) {
            this.setCamera({panX: drag.panX + dx, panY: drag.panY + dy});
          } else {
            this.setCamera({
              rotateY: drag.rotateY + dx * 0.4,
              rotateX: Math.max(-89, Math.min(89, drag.rotateX - dy * 0.4)),
            });
          }
        });
        const endDrag = event => {
          if (!drag) {
            return;
          }
          const clicked = !drag.moved;
          drag = null;
          this.host.style.cursor = 'grab';
          if (clicked && event.type === 'pointerup') {
            void this.reveal(this.itemAt(event));
          }
        };
        this.host.addEventListener('pointerup', endDrag);
        this.host.addEventListener('pointercancel', endDrag);
        this.host.addEventListener('pointerleave', () => this.hover(null));
        this.host.addEventListener('wheel', event => {
          event.preventDefault();
          if (event.ctrlKey || event.metaKey) {
            this.setCamera({zoom: Math.max(0.1, Math.min(10, this.camera.zoom * Math.exp(-event.deltaY * 0.01)))});
          } else {
            this.setCamera({panX: this.camera.panX - event.deltaX, panY: this.camera.panY - event.deltaY});
          }
        }, {passive: false});
        // The keys do what the pointer does, for a view that Tab reaches: the arrows turn the stack, with Shift they
        // move it, and plus and minus zoom. The ring shows only while the keys hold the focus.
        this.host.tabIndex = 0;
        this.host.setAttribute('role', 'application');
        this.host.setAttribute('aria-label', text.title);
        // The ring is an outline drawn inside the view's edge, over the canvas that fills it.
        this.host.style.outlineOffset = '-2px';
        const ring = () => {
          this.host.style.outline = this.host.matches(':focus-visible') ?
              '2px solid var(--arch-focus-ring, var(--sys-color-primary))' : 'none';
        };
        ring();
        this.host.addEventListener('focus', ring);
        this.host.addEventListener('blur', ring);
        this.host.addEventListener('keydown', event => {
          if (event.metaKey || event.ctrlKey || event.altKey) {
            return;
          }
          const arrows = {ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1]};
          const arrow = arrows[event.key];
          if (arrow && event.shiftKey) {
            this.setCamera({panX: this.camera.panX + arrow[0] * 20, panY: this.camera.panY + arrow[1] * 20});
          } else if (arrow) {
            this.setCamera({
              rotateY: this.camera.rotateY + arrow[0] * 5,
              rotateX: Math.max(-89, Math.min(89, this.camera.rotateX - arrow[1] * 5)),
            });
          } else if (event.key === '+' || event.key === '=') {
            this.setCamera({zoom: Math.min(10, this.camera.zoom * 1.1)});
          } else if (event.key === '-') {
            this.setCamera({zoom: Math.max(0.1, this.camera.zoom / 1.1)});
          } else {
            return;
          }
          event.preventDefault();
          event.stopPropagation();
        });
      }

      hover(item) {
        if (item === this.hovered) {
          return;
        }
        this.hovered = item;
        if (item) {
          this.describe(item);
        } else {
          this.status.textContent = this.idleStatus();
        }
        this.draw();
        // The page's highlight comes last, so that a front-end that refuses it leaves the view itself right.
        try {
          if (item) {
            new SDK.DOMModel.DeferredDOMNode(item.target, item.backendNodeId).highlight();
          } else {
            SDK.OverlayModel.OverlayModel.hideDOMNodeHighlight(SDK.TargetManager.TargetManager.instance());
          }
        } catch {
        }
      }

      // The hint, and that only the first 5,000 elements show when the page has more.
      idleStatus() {
        return this.isCapped ? `${text.capped} \u00b7 ${text.hint}` : text.hint;
      }

      describe(item) {
        this.status.replaceChildren();
        const name = document.createElement('span');
        Object.assign(name.style, {color: 'var(--sys-color-token-tag)', fontFamily: 'var(--monospace-font-family)'});
        name.textContent = item.label;
        const ratio = this.ratio ?? 1;
        const css = value => Math.round(value / ratio * 10) / 10;
        const sides = values => values.every(value => value === values[0]) ? `${css(values[0])}` : values.map(css).join(' ');
        this.status.append(name,
            ` — ${text.level} ${item.depth} — ${css(item.w)} × ${css(item.h)}` +
            ` — ${text.padding} ${sides(item.padding)} — ${text.margin} ${sides(item.margin)}` +
            ` — ${text.children} ${item.childCount}`);
      }

      async reveal(item) {
        if (!item) {
          return;
        }
        const node = await new SDK.DOMModel.DeferredDOMNode(item.target, item.backendNodeId).resolvePromise();
        if (node) {
          await Common.Revealer.reveal(node);
        }
      }

      refreshSoon() {
        if (!this.isShowing()) {
          return;
        }
        clearTimeout(this.refreshTimer);
        this.refreshTimer = setTimeout(() => void this.refresh().catch(() => {}), 400);
      }

      async refresh() {
        const target = SDK.TargetManager.TargetManager.instance().primaryPageTarget();
        if (!target) {
          return;
        }
        // Snapshot boxes come in the page's device pixels: CSS pixels times the page's zoom and the display's scale, which
        // the page's own devicePixelRatio holds.
        const [response, ratio] = await Promise.all([
          target.domsnapshotAgent().invoke_captureSnapshot(
              {computedStyles: boxStyles, includeDOMRects: false, includePaintOrder: true}),
          target.runtimeAgent().invoke_evaluate({expression: 'devicePixelRatio', returnByValue: true})
              .then(result => Number(result?.result?.value) || window.devicePixelRatio || 1)
              .catch(() => window.devicePixelRatio || 1),
        ]);
        if (response.getError?.() || !response.documents?.length) {
          return;
        }
        this.ratio = ratio;
        this.read(target, response.documents[0], response.strings);
        // The items are new ones: the layer under the pointer is the new item for the same element, or none.
        const hovered = this.hovered && this.allItems.find(item => item.backendNodeId === this.hovered.backendNodeId);
        if (hovered) {
          this.hovered = hovered;
          this.describe(hovered);
        } else {
          this.hover(null);
          this.status.textContent = this.idleStatus();
        }
        this.layout();
        this.draw();
      }

      // Reads the snapshot into one item for each element with a box, with its depth among the elements it nests in.
      // The snapshot's first document is the page's own; the documents of its frames stay out.
      read(target, snapshot, strings) {
        const {nodes, layout} = snapshot;
        const string = index => index >= 0 ? strings[index] : '';
        const count = nodes.parentIndex.length;
        const depths = new Array(count);
        for (let index = 0; index < count; index++) {
          const parent = nodes.parentIndex[index];
          const parentDepth = parent >= 0 ? depths[parent] : -1;
          depths[index] = nodes.nodeType[index] === Node.ELEMENT_NODE ? parentDepth + 1 : Math.max(parentDepth, 0);
        }
        const byIndex = new Map();
        const items = [];
        // Computed styles come in CSS pixels; boxes in device pixels (`refresh`).
        const ratio = this.ratio || 1;
        const pixels = value => (parseFloat(value) || 0) * ratio;
        for (let entry = 0; entry < layout.nodeIndex.length; entry++) {
          const index = layout.nodeIndex[entry];
          if (nodes.nodeType[index] !== Node.ELEMENT_NODE || byIndex.has(index)) {
            continue;
          }
          const [x, y, w, h] = layout.bounds[entry];
          const style = (layout.styles[entry] ?? []).map(string);
          if (w < 1 || h < 1 || style[13] === 'hidden') {
            continue;
          }
          const attributes = nodes.attributes[index] ?? [];
          let id = '';
          let classes = '';
          for (let i = 0; i < attributes.length; i += 2) {
            const name = string(attributes[i]);
            if (name === 'id') {
              id = string(attributes[i + 1]);
            } else if (name === 'class') {
              classes = string(attributes[i + 1]).trim().split(/\s+/).filter(Boolean).slice(0, 2).join('.');
            }
          }
          const item = {
            index, target, x, y, w, h, depth: depths[index], paint: layout.paintOrders?.[entry] ?? entry,
            backendNodeId: nodes.backendNodeId[index],
            label: string(nodes.nodeName[index]).toLowerCase() + (id ? `#${id}` : '') + (classes ? `.${classes}` : ''),
            margin: style.slice(0, 4).map(pixels), border: style.slice(4, 8).map(pixels),
            padding: style.slice(8, 12).map(pixels), background: style[12] ?? '', parent: null, childCount: 0,
          };
          byIndex.set(index, item);
          items.push(item);
        }
        // Each item's parent is the nearest element above it that has a box of its own.
        for (const item of items) {
          for (let parent = nodes.parentIndex[item.index]; parent >= 0; parent = nodes.parentIndex[parent]) {
            const found = byIndex.get(parent);
            if (found) {
              item.parent = found;
              found.childCount++;
              break;
            }
          }
        }
        items.sort((a, b) => a.depth - b.depth || a.paint - b.paint);
        this.isCapped = items.length > 5000;
        this.allItems = items.slice(0, 5000);
        this.pageWidth = snapshot.contentWidth || 1;
        this.pageHeight = snapshot.contentHeight || 1;
      }

      // Chooses the items to show: all of them, or the selected element and the elements inside it.
      layout() {
        let items = this.allItems ?? [];
        const selected = UI.Context.Context.instance().flavor(SDK.DOMModel.DOMNode);
        this.selectedBackendNodeId = selected?.backendNodeId();
        if (options.subtree.get() && selected) {
          const root = items.find(item => item.backendNodeId === this.selectedBackendNodeId);
          if (root) {
            const inside = item => {
              for (let current = item; current; current = current.parent) {
                if (current === root) {
                  return true;
                }
              }
              return false;
            };
            items = items.filter(inside);
          }
        }
        this.items = items;
        const base = items.length ? Math.min(...items.map(item => item.depth)) : 0;
        this.baseDepth = base;
        this.maxDepth = items.reduce((most, item) => Math.max(most, item.depth - base), 0);
        const {input, shown} = this.depthControl;
        const atMost = Number(input.value) >= Number(input.max);
        input.max = String(Math.max(1, this.maxDepth));
        if (atMost || Number(input.value) > this.maxDepth) {
          input.value = input.max;
          this.shownDepth = Infinity;
        }
        shown.textContent = `${Math.min(Number(input.value), this.maxDepth)}/${this.maxDepth}`;
      }

      colorsFromTheme() {
        const style = getComputedStyle(this.host);
        const value = name => style.getPropertyValue(name).trim();
        return {
          text: value('--sys-color-on-surface') || 'CanvasText',
          subtle: value('--sys-color-on-surface-subtle') || 'GrayText',
          // The window's surface itself: while the window shows through the tools, the front-end's surface is clear.
          background: value('--arch-surface-window') || value('--sys-color-cdt-base-container') || 'Canvas',
          accent: value('--sys-color-primary') || 'AccentColor',
          onAccent: value('--arch-on-accent') || value('--sys-color-on-primary') || 'AccentColorText',
          dark: document.documentElement.classList.contains('theme-with-dark-background'),
          mono: value('--monospace-font-family') || 'monospace',
          // The size of the front-end's own code text, as the Elements tree shows names: 11 on macOS.
          monoSize: parseFloat(value('--monospace-font-size')) || 11,
        };
      }

      // Projects a point of the page, at height z above it, to the canvas.
      projector(width, height) {
        const {rotateX, rotateY, zoom, panX, panY} = this.camera;
        const fit = Math.min(width * 0.78 / this.pageWidth, height * 0.7 / this.pageHeight) * zoom;
        const ax = rotateX * Math.PI / 180;
        const ay = rotateY * Math.PI / 180;
        const [cx, sx, cy, sy] = [Math.cos(ax), Math.sin(ax), Math.cos(ay), Math.sin(ay)];
        const centerX = width / 2 + panX;
        const centerY = height / 2 + panY;
        const halfWidth = this.pageWidth / 2;
        const halfHeight = this.pageHeight / 2;
        const halfStack = this.stackHeight / 2;
        return (x, y, z) => {
          const px = (x - halfWidth) * fit;
          const py = (y - halfHeight) * fit;
          const pz = (z - halfStack) * fit;
          // Turn about the vertical axis, then tip about the horizontal one.
          const x1 = px * cy + pz * sy;
          const z1 = -px * sy + pz * cy;
          const y2 = py * cx - z1 * sx;
          const z2 = py * sx + z1 * cx;
          const scale = perspective / Math.max(perspective * 0.1, perspective - z2);
          return [centerX + x1 * scale, centerY + y2 * scale, z2];
        };
      }

      draw() {
        if (this.drawScheduled) {
          return;
        }
        this.drawScheduled = true;
        requestAnimationFrame(() => {
          this.drawScheduled = false;
          this.paint();
        });
      }

      paint() {
        const ratio = window.devicePixelRatio || 1;
        const width = this.host.clientWidth;
        const height = this.host.clientHeight;
        if (!width || !height) {
          return;
        }
        this.canvas.width = Math.round(width * ratio);
        this.canvas.height = Math.round(height * ratio);
        const context = this.canvas.getContext('2d');
        context.setTransform(ratio, 0, 0, ratio, 0, 0);
        context.clearRect(0, 0, width, height);
        const theme = this.colorsFromTheme();
        const items = this.items.filter(item => item.depth - this.baseDepth <= this.shownDepth);
        this.shown = [];
        if (!items.length) {
          context.fillStyle = theme.subtle;
          context.font = '12px system-ui';
          context.textAlign = 'center';
          context.fillText(this.allItems ? text.empty : '', width / 2, height / 2);
          return;
        }
        const levels = Math.max(1, Math.min(this.shownDepth, this.maxDepth));
        const size = Math.max(this.pageWidth, this.pageHeight);
        const gap = size * (options.spacing.get() / 100) * Math.min(0.16, 1 / levels);
        this.stackHeight = levels * gap;
        const project = this.projector(width, height);
        const boxModel = options.boxModel.get();
        const pageColors = options.colors.get() === 'page';

        // Each layer as a quad on the canvas, drawn from the farthest to the nearest.
        const quad = (item, inset) => {
          const z = (item.depth - this.baseDepth) * gap;
          const [top, right, bottom, left] = inset;
          const x0 = item.x + left;
          const y0 = item.y + top;
          const x1 = item.x + item.w - right;
          const y1 = item.y + item.h - bottom;
          return [project(x0, y0, z), project(x1, y0, z), project(x1, y1, z), project(x0, y1, z)];
        };
        const layers = items.map((item, order) => {
          const corners = quad(item, [0, 0, 0, 0]);
          const center = project(item.x + item.w / 2, item.y + item.h / 2, (item.depth - this.baseDepth) * gap);
          return {item, order, corners, center, distance: corners.reduce((sum, point) => sum + point[2], 0) / 4};
        });
        const byItem = new Map(layers.map(layer => [layer.item, layer]));
        layers.sort((a, b) => a.distance - b.distance || a.order - b.order);
        this.shown = layers;

        const path = corners => {
          context.beginPath();
          context.moveTo(corners[0][0], corners[0][1]);
          for (let i = 1; i < 4; i++) {
            context.lineTo(corners[i][0], corners[i][1]);
          }
          context.closePath();
        };
        const ring = (outer, inner, color) => {
          context.beginPath();
          context.moveTo(outer[0][0], outer[0][1]);
          for (let i = 1; i < 4; i++) {
            context.lineTo(outer[i][0], outer[i][1]);
          }
          context.closePath();
          context.moveTo(inner[0][0], inner[0][1]);
          for (let i = 3; i >= 1; i--) {
            context.lineTo(inner[i][0], inner[i][1]);
          }
          context.closePath();
          context.fillStyle = color;
          context.fill();
        };
        const hue = item => (205 + (item.depth - this.baseDepth) * 38) % 360;
        const lightness = theme.dark ? 62 : 48;
        for (const layer of layers) {
          const {item, corners} = layer;
          const isSelected = item.backendNodeId === this.selectedBackendNodeId;
          const isHovered = item === this.hovered;
          const fill = pageColors && item.background && !/rgba\(0, 0, 0, 0\)|transparent/.test(item.background) ?
              item.background : `hsl(${hue(item)} 70% ${lightness}% / ${isHovered ? 35 : 9}%)`;
          path(corners);
          context.globalAlpha = pageColors && fill === item.background ? (isHovered ? 1 : 0.85) : 1;
          context.fillStyle = fill;
          context.fill();
          context.globalAlpha = 1;
          if (boxModel || isHovered) {
            const margin = item.margin.map(value => -value);
            const borderInner = item.border;
            const paddingInner = item.border.map((value, side) => value + item.padding[side]);
            ring(quad(item, margin), corners, boxColors.margin);
            ring(corners, quad(item, borderInner), boxColors.border);
            ring(quad(item, borderInner), quad(item, paddingInner), boxColors.padding);
          }
          path(corners);
          context.lineWidth = isSelected ? 2.5 : 1;
          context.strokeStyle = isSelected ? theme.accent : `hsl(${hue(item)} 75% ${lightness + 6}% / ${isHovered ? 100 : 80}%)`;
          context.stroke();
        }

        // Dashed lines dropped from each layer's corners to the plane of the layer it nests in, ending where its box
        // lies on that layer, with the box's outline there.
        if (options.connections.get()) {
          context.lineWidth = 1;
          context.setLineDash([3, 3]);
          for (const layer of layers) {
            const {item} = layer;
            const parent = item.parent && byItem.get(item.parent);
            if (!parent) {
              continue;
            }
            const below = (parent.item.depth - this.baseDepth) * gap;
            const corners = [[item.x, item.y], [item.x + item.w, item.y], [item.x + item.w, item.y + item.h], [item.x, item.y + item.h]];
            const footprint = corners.map(([x, y]) => project(x, y, below));
            const isMarked = item === this.hovered || item.backendNodeId === this.selectedBackendNodeId;
            context.strokeStyle = `hsl(${hue(item)} 80% ${lightness + 8}% / ${isMarked ? 95 : 45}%)`;
            context.beginPath();
            for (let i = 0; i < 4; i++) {
              context.moveTo(layer.corners[i][0], layer.corners[i][1]);
              context.lineTo(footprint[i][0], footprint[i][1]);
            }
            context.stroke();
            path(footprint);
            context.stroke();
          }
          context.setLineDash([]);
        }

        // Names at each layer's top left corner, nearest first, leaving out names that would overlap.
        if (options.labels.get()) {
          context.font = `${theme.monoSize}px ${theme.mono}`;
          context.textBaseline = 'top';
          const labelHeight = theme.monoSize + 4;
          const taken = [];
          const overlaps = box => taken.some(other => box[0] < other[2] && box[2] > other[0] && box[1] < other[3] &&
                                                         box[3] > other[1]);
          for (const layer of [...layers].reverse()) {
            const [x, y] = layer.corners[0];
            const span = Math.hypot(layer.corners[1][0] - x, layer.corners[1][1] - y);
            const isSelected = layer.item.backendNodeId === this.selectedBackendNodeId;
            if (span < 28 && layer.item !== this.hovered && !isSelected) {
              continue;
            }
            const label = layer.item.label;
            const labelWidth = Math.min(context.measureText(label).width, 220) + 8;
            const box = [x, y - labelHeight - 1, x + labelWidth, y - 1];
            if (overlaps(box) && layer.item !== this.hovered && !isSelected) {
              continue;
            }
            taken.push(box);
            context.fillStyle = isSelected ? theme.accent : theme.background;
            context.globalAlpha = 0.9;
            context.beginPath();
            context.roundRect(box[0], box[1], labelWidth, labelHeight, 3);
            context.fill();
            context.globalAlpha = 1;
            context.fillStyle = isSelected ? theme.onAccent : `hsl(${hue(layer.item)} 70% ${theme.dark ? 72 : 38}%)`;
            context.fillText(label, x + 4, box[1] + 2, 212);
          }
        }
      }

      itemAt(event) {
        const box = this.canvas.getBoundingClientRect();
        const x = event.clientX - box.left;
        const y = event.clientY - box.top;
        const inside = corners => {
          let sign = 0;
          for (let i = 0; i < 4; i++) {
            const [ax, ay] = corners[i];
            const [bx, by] = corners[(i + 1) % 4];
            const cross = (bx - ax) * (y - ay) - (by - ay) * (x - ax);
            if (cross !== 0) {
              if (sign && Math.sign(cross) !== sign) {
                return false;
              }
              sign = Math.sign(cross);
            }
          }
          return true;
        };
        for (let i = (this.shown?.length ?? 0) - 1; i >= 0; i--) {
          if (inside(this.shown[i].corners)) {
            return this.shown[i].item;
          }
        }
        return null;
      }
    }

    inspectorView.addPanel(new View3D());
  };
  void addView().catch(() => {});
})();
