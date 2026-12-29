// Arch's look for the Chromium developer tools' front-end. The engine runs this script in the front-end's main frame
// each time its document has loaded (CefLifeSpanHandler::GetDevToolsInViewScript), before DevToolsDOM3D.js.
// 1. Code shows in SF Mono and other text in the system font.
// 2. Colors come from Arch's color tokens, which the app passes; controls take Arch's shapes and fills; SF Symbols stand
//    in for the front-end's common icons.
// 3. JavaScript and HTML that the front-end shows as plain text are colored like the code it highlights itself. This
//    part imports the front-end's own modules, so it runs only while the app's flags allow the additions
//    (`window.__archDevToolsUsesFrontendModules`).
// 4. Every menu is one the front-end draws itself, since the engine shows no native menu for tools inside a view.
// Parts 1 and 2 are the look, which runs only while the app's flags allow it (`window.__archDevToolsUsesFrontendStyles`).
// Each part runs by its own flag: with the look off, the coloring still runs, and with the additions off, the look does.
// Both rely on the front-end's class names, custom properties, and shadow roots, and leave out what this front-end lacks.
// Part 4 is no look and no addition, so it runs whatever the flags say, whenever this script does.
(() => {
  // Menus. The front-end asks its host for a native menu unless the host tells it to draw its own ("soft") menus, which
  // the engine does on one platform only. Tools inside a view have no window of the engine's to show a native menu
  // from, so the request ends in nothing: no overflow (>>) menu of a tab bar, no context menu, no menu of a toolbar's
  // menu button. The host's message is an event on the front-end's host object (`setUseSoftMenu`), which the front-end
  // starts to listen for only while it builds its interface, after this script has run, and an event without a
  // listener is lost. So the event goes out when the listener arrives, or at once when it is there already.
  // Two paths still reach the native menu, and both are closed here:
  // - A context menu opened with Option held, which the front-end sends to the host on purpose. The context menu event
  //   reads as one without Option.
  // - Any other request for a native menu, as a menu button clicked with Option held. No menu shows and the engine
  //   sends no word that it closed, which would leave the button marked as open and, for a toolbar's menu button,
  //   dead to the pointer. The front-end hears that the menu closed.
  // A text field's Cut, Copy, and Paste is the browser's own menu, which only the engine can show. Where nothing in the
  // front-end has a menu of its own for the field, its last listener, on the body, would open one without items, which
  // shows nothing as a soft menu and takes the event from the browser. The event stops short of that listener.
  const useSoftMenus = (attempt = 0) => {
    const host = window.InspectorFrontendHost;
    const events = host?.events;
    if (typeof events?.addEventListener !== 'function' || typeof events.dispatchEventToListeners !== 'function') {
      // The front-end's host module has not run yet.
      if (attempt < 400) {
        setTimeout(() => useSoftMenus(attempt + 1), 50);
      }
      return;
    }
    const send = () => events.dispatchEventToListeners('setUseSoftMenu', true);
    const addEventListener = events.addEventListener;
    events.addEventListener = function(type, ...rest) {
      const descriptor = addEventListener.call(this, type, ...rest);
      if (type === 'setUseSoftMenu') {
        send();
      }
      return descriptor;
    };
    if (events.hasEventListeners?.('setUseSoftMenu')) {
      send();
    }
    const showContextMenuAtPoint = host.showContextMenuAtPoint;
    if (typeof showContextMenuAtPoint === 'function') {
      host.showContextMenuAtPoint = function(...args) {
        showContextMenuAtPoint.apply(this, args);
        // The front-end starts to listen for the end of this menu in a microtask, so the word comes a task later.
        setTimeout(() => events.dispatchEventToListeners('contextMenuCleared'));
      };
    }
  };
  const leaveToBrowser = event => {
    const target = event.composedPath()[0];
    if (!event.defaultPrevented && target instanceof Element && (target.matches('input, textarea') || target.isContentEditable)) {
      event.stopPropagation();
    }
  };
  if (!window.__archDevToolsSoftMenus) {
    window.__archDevToolsSoftMenus = true;
    window.addEventListener('contextmenu', event => {
      if (event.altKey) {
        Object.defineProperty(event, 'altKey', {value: false});
      }
      const path = event.composedPath();
      path[path.indexOf(document.body) - 1]?.addEventListener('contextmenu', leaveToBrowser);
    }, true);
    useSoftMenus();
  }

  const adopted = Object.getOwnPropertyDescriptor(ShadowRoot.prototype, 'adoptedStyleSheets');
  const usesLook = window.__archDevToolsUsesFrontendStyles !== false;
  const usesAdditions = window.__archDevToolsUsesFrontendModules !== false;
  if (window.__archDevToolsFrontend || !(usesLook || usesAdditions) || !adopted?.get || !adopted.set) {
    return;
  }
  window.__archDevToolsFrontend = true;

  // The engine runs this script without a base URL of its own, so the front-end's modules load by their full address.
  const load = path => import(new URL(path, document.baseURI).href);

  const monospace = "'SF Mono', SFMono-Regular, Menlo, monospace";
  const tokenStyles = {
    variable: 'color: var(--sys-color-token-variable)',
    property: 'color: var(--sys-color-token-property)',
    type: 'color: var(--sys-color-token-type)',
    'variable-special': 'color: var(--sys-color-token-variable-special)',
    definition: 'color: var(--sys-color-token-definition)',
    builtin: 'color: var(--sys-color-token-builtin)',
    number: 'color: var(--sys-color-token-number)',
    string: 'color: var(--sys-color-token-string)',
    'string-special': 'color: var(--sys-color-token-string-special)',
    atom: 'color: var(--sys-color-token-atom)',
    keyword: 'color: var(--sys-color-token-keyword)',
    comment: 'color: var(--sys-color-token-comment)',
    meta: 'color: var(--sys-color-token-meta)',
    invalid: 'color: var(--sys-color-error)',
    tag: 'color: var(--sys-color-token-tag)',
    attribute: 'color: var(--sys-color-token-attribute)',
    'attribute-value': 'color: var(--sys-color-token-attribute-value)',
    function: 'color: var(--arch-syntax-function, var(--sys-color-token-definition))',
    operator: 'color: var(--arch-syntax-operator, inherit)',
    punctuation: 'color: var(--arch-syntax-punctuation, inherit)',
    regexp: 'color: var(--sys-color-token-string-special)',
  };
  // Classes for the code the front-end's editors and highlighter color, beyond the classes it defines itself.
  const tokenClassRules = ['function', 'operator', 'punctuation', 'regexp']
      .map(name => `.token-${name} { ${tokenStyles[name]}; }`).join('\n');
  const highlightRules = Object.entries(tokenStyles).map(([name, style]) => `::highlight(arch-token-${name}) { ${style}; }`).join('\n');

  // Colors come from Arch's color tokens (ArchColorTokens in the app), which the app passes as CSS for both appearances
  // (`window.__archColorTokensCSS`): `--arch-<role>` custom properties such as `--arch-surface-window`. The front-end's
  // own tokens point at them, so no color is written here. Without tokens the front-end keeps its own colors.
  const colorTokensCSS = usesLook ? window.__archColorTokensCSS : undefined;
  const arch = role => `var(--arch-${role})`;
  const frontEndTokens = {
    'sys-color-on-surface': 'text', 'sys-color-on-base': 'text', 'sys-color-on-surface-primary': 'text',
    'sys-color-on-surface-subtle': 'text-secondary', 'sys-color-on-surface-secondary': 'text-secondary',
    'sys-color-on-surface-light': 'text-tertiary', 'sys-color-on-surface-light-graphics': 'text-tertiary',
    'sys-color-token-subtle': 'text-secondary', 'icon-default': 'text-secondary',
    'sys-color-cdt-base-container': 'surface-window', 'sys-color-cdt-base': 'surface-window',
    'sys-color-base': 'surface-window', 'sys-color-base-container': 'surface-window',
    'sys-color-base-container-elevated': 'surface-raised', 'sys-color-surface': 'surface-window',
    'sys-color-header-container': 'surface-window', 'app-color-toolbar-background': 'surface-window',
    'sys-color-omnibox-container': 'surface-sunken', 'sys-color-surface1': 'surface-window',
    'sys-color-surface2': 'surface-raised', 'sys-color-surface3': 'surface-raised', 'sys-color-surface4': 'surface-raised',
    'sys-color-surface5': 'surface-raised',
    'sys-color-neutral-container': 'fill-row-selected', 'sys-color-tonal-container': 'fill-row-selected',
    'sys-color-state-focus-select': 'fill-row-selected', 'sys-color-on-tonal-container': 'text',
    'sys-color-state-hover-on-subtle': 'fill-row-hover', 'sys-color-state-header-hover': 'fill-hover',
    'sys-color-state-on-header-hover': 'text',
    'sys-color-divider': 'divider', 'sys-color-on-base-divider': 'divider', 'sys-color-divider-prominent': 'divider',
    'sys-color-neutral-outline': 'divider', 'sys-color-outline': 'divider',
    'sys-color-primary': 'accent', 'sys-color-primary-bright': 'accent', 'sys-color-state-focus-ring': 'accent',
    'sys-color-on-primary': 'on-accent', 'sys-color-state-text-highlight': 'selection-text',
    'sys-color-state-on-text-highlight': 'text',
    'sys-color-error': 'status-error', 'sys-color-error-bright': 'status-error', 'sys-color-on-surface-error': 'status-error',
    'sys-color-surface-error': 'status-error-surface', 'sys-color-surface-yellow': 'status-warning-surface',
    'sys-color-token-variable': 'syntax-variable', 'sys-color-token-property': 'syntax-property',
    'sys-color-token-definition': 'syntax-variable', 'sys-color-token-variable-special': 'syntax-variable',
    'sys-color-token-type': 'syntax-type', 'sys-color-token-builtin': 'syntax-keyword',
    'sys-color-token-keyword': 'syntax-keyword', 'sys-color-token-atom': 'syntax-keyword',
    'sys-color-token-tag': 'syntax-keyword', 'sys-color-token-pseudo-element': 'syntax-keyword',
    'sys-color-token-number': 'syntax-number', 'sys-color-token-property-special': 'syntax-bigint',
    'sys-color-token-string': 'syntax-string', 'sys-color-token-attribute-value': 'syntax-string',
    'sys-color-token-string-special': 'syntax-regexp', 'sys-color-token-comment': 'syntax-comment',
    'sys-color-token-attribute': 'syntax-attribute', 'sys-color-token-meta': 'syntax-meta',
    'sys-color-token-inserted': 'syntax-inserted', 'sys-color-token-deleted': 'syntax-deleted',
    'sys-color-blue': 'syntax-link',
    'app-color-navigation-drawer-background-selected': 'fill-row-selected',
    'app-color-navigation-drawer-label-selected': 'text', 'color-grid-selected': 'fill-row-selected',
    'color-grid-focus-selected': 'fill-row-selected', 'icon-gap-focus-selected': 'fill-row-selected',
    'sys-color-state-focus-highlight': 'fill-row-hover', 'sys-color-surface-variant': 'surface-raised',
    'app-color-card-background': 'surface-raised',
    // States: what is pressed takes the pressed fill, a layer over what it presses, and what is off takes the faintest
    // label and the field fill. Outlines the front-end draws in its own blue take the divider, and its warnings Arch's.
    'sys-color-state-ripple-neutral-on-subtle': 'fill-pressed', 'sys-color-state-ripple-neutral-on-prominent': 'fill-pressed',
    'sys-color-state-ripple-primary': 'fill-pressed', 'sys-color-state-hover-on-prominent': 'fill-hover',
    'sys-color-state-disabled': 'text-tertiary', 'sys-color-state-disabled-container': 'fill-field',
    'sys-color-tonal-outline': 'divider', 'sys-color-divider-on-tonal-container': 'divider',
    'icon-warning': 'status-warning', 'sys-color-yellow': 'status-warning',
    // The front-end's warning and error steps beyond the two surfaces above: the label over each is Arch's text, the
    // edge is the status color itself, and the stronger surface of a table's marked row is the warning surface.
    'sys-color-on-surface-yellow': 'text', 'sys-color-on-yellow-container': 'text', 'sys-color-on-error-container': 'text',
    'sys-color-yellow-outline': 'status-warning', 'sys-color-error-outline': 'status-error',
    'sys-color-error-container': 'status-error-surface', 'sys-color-surface-yellow-high': 'status-warning-surface',
    // The front-end's older tokens, fixed colors of its own: the accent of the shadow editor's chosen button, the
    // edges of older parts, a section's quiet title, and the lines of a time grid drawn on a canvas.
    'color-primary-old': 'accent', 'color-primary-variant': 'accent', 'divider-line': 'divider',
    'color-text-secondary': 'text-secondary', 'app-color-strokestyle': 'divider',
    // More of the older tokens, which the Performance panel's labels, links, and overlays, the Issues drawer's kinds,
    // and a few fields and errors use: the label colors, the accent, the inverse of the surface (a label's color in
    // each appearance), a surface raised over the window's, and the status colors.
    'color-text-primary': 'text', 'color-text-disabled': 'text-tertiary', 'color-primary': 'accent',
    'color-background-inverted': 'text', 'color-background-elevation-1': 'surface-raised',
    'color-error-text': 'status-error', 'legacy-input-validation-error': 'status-error',
    'issue-color-red': 'status-error', 'issue-color-yellow': 'status-warning', 'issue-color-blue': 'accent',
    'input-outline': 'divider',
  };
  // Tokens whose value is no role alone, the same whether the window shows through or not:
  // - The highlight behind text (a search result, the line the debugger stopped at, the notice that it paused) is the
  //   warning color at about the strength of the front-end's own, over whatever it marks. Arch has no fill for this
  //   step, so the strength is this file's.
  // - The veil the front-end draws over a canvas's header and over a pane that takes a dropped file is the window's
  //   surface at the front-end's 80%.
  // - The front-end's inverse of the surface at 2%, 30%, and 50%, which the Performance monitor draws its grid and
  //   labels with, is the label's color at those strengths.
  // - The bar of a selected row's share in the Performance panel's tables is the accent at about the strength of the
  //   front-end's own blue, with a stronger line under it. Arch has no fill for this step, so the strengths are this
  //   file's.
  const veil = (role, percent) => `color-mix(in srgb, ${arch(role)} ${percent}%, transparent)`;
  const frontEndTokenValues = {
    'sys-color-yellow-container': veil('status-warning', 30),
    'color-background-opacity-80': veil('surface-window', 80),
    'color-background-inverted-opacity-2': veil('text', 2), 'color-background-inverted-opacity-30': veil('text', 30),
    'color-background-inverted-opacity-50': veil('text', 50),
    'app-color-selected-progress-bar': veil('accent', 30), 'app-border-selected-progress-bar': veil('accent', 60),
  };
  // When the engine gives the tools a transparent base and the app draws nothing behind them
  // (`window.__archDevToolsSeeThrough`), the window's own background shows through: the window's surface becomes
  // transparent, surfaces raised or sunk over it become the fills that raise or sink them, and the divider and status
  // surfaces become translucent. The clear tokens are the body's, which every element inherits them from, and the root
  // keeps the opaque ones: what the front-end draws on a canvas (a flame chart's track titles and the gaps it erases,
  // the Performance monitor's fills) reads its colors from the root and needs a color it can paint and mix, where a
  // transparent one paints nothing and mixes as black. What covers content keeps the see-through theme too. The parts
  // that stay while content
  // scrolls (the Styles pane's sticky filter bar, data grids' sticky header rows, the AI chat's sticky input, and the
  // editors' gutters) stay clear, and the content is clipped at their edge as it scrolls or changes size, so none passes
  // under them. Inside a floating surface the see-through tokens apply again, over the surface's own fill, but for the
  // window's surface, which stays the opaque color of that fill: a part there that covers another by painting the
  // surface, as the color picker's palettes do, still covers it. A floating pane that is no floating surface (below)
  // keeps the opaque tokens, in the document and in every shadow root.
  const seesThrough = Boolean(usesLook && colorTokensCSS && window.__archDevToolsSeeThrough);
  const clearRoles = {
    'surface-window': 'transparent', 'surface-raised': arch('fill-row-hover'), 'surface-sunken': arch('fill-field'),
    'divider': arch('divider-translucent'),
    'status-error-surface': `color-mix(in srgb, ${arch('status-error')} 14%, transparent)`,
    'status-warning-surface': `color-mix(in srgb, ${arch('status-warning')} 14%, transparent)`,
  };
  // Tokens the front-end derives on the root element from the tokens above. A custom property is computed where it is
  // declared and inherited as that value, so one derived on the root keeps the root's colors under an element that
  // changes the tokens it came from. Each is derived again, as the front-end derives it, wherever the tokens are set:
  // the gap around an icon's badge, the fills of the Network panel's rows, and, in the dark theme alone, the fill
  // behind a variable's value in an editor.
  const derivedTokens = {
    'icon-gap-default': 'sys-color-cdt-base-container', 'icon-gap-toolbar': 'sys-color-surface1',
    'color-grid-default': 'sys-color-surface', 'color-grid-stripe': 'sys-color-surface1',
    'network-grid-focus-selected-color-has-error': 'sys-color-surface-error',
    'network-grid-focus-selected-color-has-warning': 'sys-color-surface-yellow',
  };
  const darkDerivedTokens = {'color-variable-values': 'sys-color-surface-error'};
  const derivedRules = tokens => Object.entries(tokens).map(([token, from]) => `  --${token}: var(--${from}) !important;`);
  const tokenRules = (see, floats = false) => [
    ...Object.entries(frontEndTokens).map(([token, role]) => {
      const clear = see && !(floats && role === 'surface-window') ? clearRoles[role] : undefined;
      return `  --${token}: ${clear ?? arch(role)} !important;`;
    }),
    ...Object.entries(frontEndTokenValues).map(([token, value]) => `  --${token}: ${value} !important;`),
    ...derivedRules(derivedTokens),
  ].join('\n');
  const frontEndTokenRules = colorTokensCSS ? tokenRules(false) : '';
  // The fills of the Network panel's rows are clear on the root too in see-through tools: the waterfall paints each
  // row on its canvas with the fill it reads from the root, over nothing it needs to hide, and a row of the table
  // beside it is the same fill.
  const rowFillRoles = {
    'color-grid-default': 'surface-window', 'color-grid-stripe': 'surface-window',
    'network-grid-focus-selected-color-has-error': 'status-error-surface',
    'network-grid-focus-selected-color-has-warning': 'status-warning-surface',
  };
  const clearRowFillRules = seesThrough ?
      Object.entries(rowFillRoles).map(([token, role]) => `  --${token}: ${clearRoles[role]} !important;`).join('\n') : '';
  // The front-end's surface behind an added line or a successful step has no role of Arch's; in see-through tools it
  // is the front-end's green at the strength of the error surface beside it, which is translucent there.
  const clearTokenRules = seesThrough ? `body {
${tokenRules(true)}
  --sys-color-surface-green: color-mix(in srgb, var(--sys-color-green) 14%, transparent) !important;
}
.theme-with-dark-background body {
${derivedRules(darkDerivedTokens).join('\n')}
}` : '';
  // The floating surfaces, whether the window shows through or not: the box of every glass pane that paints one, such
  // as Settings or a popover, which is marked as it shows (`arch-glass`), tooltips, the menus the front-end draws,
  // CodeMirror's tooltips and autocomplete, the legacy suggest box, and the list of a drop-down. Each takes the
  // window's surface, opaque, with a faint edge in place of the front-end's outline. A translucent surface there lets
  // the panel under it show at about a fifth of its strength whatever its alpha (97% and 99% leave the same ghost in
  // the front-end's own output, and only an opaque fill hides it), so the surface stays opaque until that is
  // understood. A box that floats over content elsewhere joins by adding its selector here: the Performance panel's
  // status box, the details of a flame chart's entry under the pointer, and a metric's explanation, and the list of
  // suggestions under a field of the newer kind.
  const floatingBoxes = [
    '.arch-glass', ':host(devtools-tooltip) .container', '.soft-context-menu', '.cm-tooltip', '.suggest-box', '.item-list',
    '.timeline-status-dialog', '.timeline-entry-tooltip-element:not(:empty)', '.flame-chart-entry-info:not(:empty)',
    ':host(devtools-metric-card) .tooltip', 'ul.suggestions',
  ];
  // Of those, the ones whose content takes the see-through tokens again; a drop-down's list keeps its pane's.
  const clearInside = floatingBoxes.filter(box => box !== '.item-list');
  const floatingRule = !usesLook ? '' : `${floatingBoxes.join(', ')} {
  background-color: var(--arch-surface-window, var(--sys-color-cdt-base-container)) !important;
  border: none !important;
  box-shadow: inset 0 0 0 0.5px var(--arch-divider-translucent, var(--sys-color-divider)), var(--sys-elevation-level3) !important;
}
/* The box of the newer dialogs, which their menus and select menus open in, casts its shadow from the dialog around it. */
:host(devtools-dialog) #content {
  background: var(--arch-surface-window, var(--sys-color-cdt-base-container)) !important;
  box-shadow: inset 0 0 0 0.5px var(--arch-divider-translucent, var(--sys-color-divider)) !important;
  border-radius: 10px !important;
}
/* A plain tooltip is a small label on the window's surface, not the front-end's inverted chip. */
:host(devtools-tooltip:not([variant='rich'])) .container {
  color: var(--sys-color-on-surface) !important; border-radius: 6px !important;
}
${seesThrough ? `[data-devtools-glass-pane], [popover], devtools-tooltip, dialog, .cm-tooltip {\n${tokenRules(false)}\n}
.data-grid tr:has(th) { background-color: transparent !important; }
${clearInside.join(', ')} {
${tokenRules(true, true)}
}
/* Small parts that sit over a canvas or over other content and hide it by painting the window's surface keep doing
   so, with their own shadows: the button that makes a breadcrumb in the Performance panel's overview, the button over
   an insight, a time range's label and length, and the titles over the overview's strips. */
.create-breadcrumb-button, .insight-hover-icon, :host(devtools-time-range-overlay) .label-text,
:host(devtools-time-range-overlay) .duration, .timeline-minimap .overview-strip .timeline-overview-strip-title,
.timeline-minimap .memory-graph-label {
  background-color: var(--arch-surface-window) !important;
}
/* A whole pane that hides another by painting the window's surface stays clear, and what it covers is hidden while it
   shows instead: the Performance panel's landing page and its status pane while a recording starts or loads, over the
   overview and the flame chart. The landing page stays in its container, hidden, once a recording shows. The same
   goes for the Network panel's notice over its empty table, which the front-end takes away with the first request. */
:has(~ .network-status-pane), .network-status-pane ~ *,
.timeline.panel :has(> .status-pane-container.opaque) > :not(.status-pane-container),
.timeline.panel :has(> .status-pane-container > .timeline-landing-page:not(.hidden)) > :not(.status-pane-container) {
  visibility: hidden !important;
}

/* The Performance panel's summary of a range lets its values run past its narrow column, under the table beside it,
   which hid them by painting its surface; the column cuts them off itself. */
.timeline-summary { overflow-x: clip !important; }

/* Where content is clipped, the edge is a line, as the Styles filter bar's own (the divider at the front-end's 1-point size): the
   gutters' trailing edge, which stays put as the code scrolls, and the top of the AI chat's sticky input. A data grid's header
   draws that line of its own already. */
.cm-gutters { border-right: var(--sys-size-1) solid var(--sys-color-divider) !important; }
:host(devtools-ai-chat-view) .sticky { border-top: var(--sys-size-1) solid var(--sys-color-divider) !important; }
.cm-scroller > .cm-content {
  clip-path: inset(0 0 0 var(--arch-scroll-left, 0px)) !important;
}
/* A layer is an empty box at the scroller's origin that its selection or cursor overflows, so its clip reaches far past it
   on every side but the gutters'. */
.cm-scroller > .cm-layer {
  clip-path: inset(-100000px -100000px -100000px calc(var(--arch-scroll-left, 0px) + var(--arch-gutter-width, 0px))) !important;
}` : ''}`;
  // The front-end's page gives its body a fixed dark background in the dark appearance; the base surface replaces it.
  const bodyRule = colorTokensCSS ? `body { background-color: var(--sys-color-cdt-base-container) !important; }` : '';

  // Arch's controls where the front-end's own styles allow (Controls module): tabs and toolbar buttons take the
  // hover and on fills with no accent underline, tabs at 6-point corners and buttons with round ends; text fields take
  // the field fill at 6-point corners and no ring; element badges and filter kinds become chips; check boxes, radio buttons, and
  // selects take the system's shapes; the menus and lists the front-end draws take Arch's rows. Each control's states
  // (under the pointer, pressed, focused by the keys, off, partly on) are set here too, since the front-end's own
  // would draw over these shapes. Bars, toolbars, element rows, and console messages get more room: tab bars 34 points
  // with a centered 22-point pill, toolbars 30. Tabs keep their width and type, which the front-end measures to fit
  // them in its tab bar.
  const archControls = `
/* A tab is 34 points high with 6-point transparent borders above and below, so its fill is as high as Arch's small button, 22
   points, with 6-point corners, centered in the bar. The vertical radius counts the border. */
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab {
  border-block: 6px solid transparent !important; background-clip: padding-box !important;
  height: 34px !important; box-sizing: border-box !important;
}
/* A tab's fill sits 2 points in from its sides, so neighboring fills stand 4 points apart and a label is 8 points from
   the fill's edge rather than the front-end's 10. The 2 points come out of the tab's padding, so the tab keeps the width
   the front-end measures to fit its tabs, and labels keep their distance. A closeable tab, as an editor's file, gives up
   the 2 points on its trailing side from the front-end's 4 beside its close button. The horizontal radius counts the
   border. */
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab {
  border-inline: 2px solid transparent !important; border-radius: 8px / 12px !important;
}
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab:not(.closeable) { padding-inline: 8px !important; }
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab.closeable { padding-left: 8px !important; padding-right: 2px !important; }
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab:hover { background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab.selected {
  color: var(--sys-color-on-surface) !important; background-color: var(--arch-fill-on, var(--sys-color-state-hover-on-subtle)) !important;
}
.tabbed-pane-tab-slider { display: none !important; }
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header:not(.collapsed-vertical-drawer-header) { flex-basis: 35px !important; }
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-contents, .tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tabs { height: 34px !important; }
/* The drawer, minimized, is as high as the front-end's own tab bar, 27 points, which it sets in script, so there its bar
   goes back to that height around the same 22-point fill (\`arch-drawer-minimized\`, marked below by the drawer's
   height). A drawer minimized at the side stands its bar on end, which the bar's height above leaves alone. */
:host(.arch-drawer-minimized) { --arch-toolbar-height: 26px; }
:host(.arch-drawer-minimized) .tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header:not(.collapsed-vertical-drawer-header) { flex-basis: 27px !important; }
:host(.arch-drawer-minimized) .tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-contents,
:host(.arch-drawer-minimized) .tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tabs { height: 26px !important; }
:host(.arch-drawer-minimized) .tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab {
  height: 26px !important; border-block-width: 2px !important; border-radius: 8px !important;
}
/* A tab the keys moved to shows the ring inside its fill, which an inset shadow follows; one being dragged casts Arch's soft
   shadow from its fill rather than the front-end's from the whole 34-point box. */
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab.arch-keyboard-focus {
  box-shadow: inset 0 0 0 2px var(--arch-focus-ring) !important;
}
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab.selected.dragging {
  box-shadow: none !important; filter: drop-shadow(0 1px 3px rgb(0 0 0 / 15%));
}
/* The menu of tabs that do not fit stays in the bar, after the tabs, rather than wrapping below it. Its button is a small
   icon button, as the toolbar's: full strength, the hover fill under the pointer and the on fill while pressed. */
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-contents { display: flex !important; align-items: center !important; }
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tabs { min-width: 0 !important; overflow: hidden !important; }
.tabbed-pane-header-tabs-drop-down-container { flex: none !important; height: 22px !important; border-radius: 6px !important; opacity: 1 !important; }
.tabbed-pane-header-tabs-drop-down-container:hover, .tabbed-pane-header-tabs-drop-down-container:focus-visible {
  background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important;
}
.tabbed-pane-header-tabs-drop-down-container:active { background-color: var(--arch-fill-on, var(--sys-color-state-hover-on-subtle)) !important; }
/* A toolbar is 30 points high but where its place is smaller (\`--arch-toolbar-height\`): the Styles pane's toolbar that
   adds a rule under a section, which the front-end makes 16 points, the minimized drawer's above, and one in a row of
   a menu. */
:host(devtools-toolbar) { --toolbar-height: var(--arch-toolbar-height, 30px) !important; }
.sidebar-pane-section-toolbar.new-rule-toolbar { --arch-toolbar-height: 16px; }
.elements-disclosure li { line-height: 1.6 !important; }
/* A console row has 3 points above and below its text, a command's row as a message's, and the mark before the row
   (a level's icon, a command's or a result's arrow) moves down with the text by the same 2 points. */
.console-message-wrapper .console-message, .console-message-wrapper .console-user-command { padding-block: 3px !important; }
.console-message-wrapper .message-level-icon, .console-message-wrapper .command-result-icon { top: 4px !important; }
/* A message inside a group: the front-end rounds a warning's left end with a yellow cap behind the group's marker, which
   the marker's own surface hides on other rows. Arch's rows are rounded already and the marker is clear over a window
   that shows through, so the cap goes. */
.console-message-wrapper .nesting-level-marker + .console-message::after { content: none !important; }
/* Buttons, as Arch's (\`ArchButtonLook\`). The front-end draws a button's hover and pressed states as layers over it
   (\`--hover-layer-color\` in ::after, \`--active-layer-color\` in ::before, both there while a hovered button is pressed).
   - Icon and text buttons (toolbar, icon, text) are quiet: the hover fill under the pointer and the on fill while pressed,
     one layer at a time. The front-end's inverse buttons, on its dark chips, keep their own layers.
   - Tonal and outlined buttons are Arch's secondary button: the hover fill at rest, the on fill under the pointer, the
     pressed fill while pressed, as fills of their own with no layer over them, and 40% while unavailable.
   - A primary button keeps the accent under the pointer and takes the pressed layer while pressed. */
button.toolbar, button.icon, button.primary-toolbar { border-radius: 999px !important; }
button.toolbar:not(.inverse), button.icon:not(.inverse), button.text:not(.inverse) {
  --hover-layer-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important;
  --active-layer-color: var(--arch-fill-on, var(--sys-color-state-ripple-neutral-on-subtle)) !important;
}
button.toolbar:not(.inverse):active, button.icon:not(.inverse):active, button.text:not(.inverse):active { --hover-layer-color: transparent !important; }
/* One that is on takes the on fill under the primary label color, whatever the pointer does (\`ArchButtonLook\`, icon). One
   that is on in red, as a recording's, keeps the red, which says what it does. */
button:is(.toolbar, .icon).toggled:not(.inverse) {
  background-color: var(--arch-fill-on, var(--sys-color-state-ripple-neutral-on-subtle)) !important;
  --hover-layer-color: transparent !important; --active-layer-color: transparent !important;
}
button:is(.toolbar, .icon).toggled:not(.inverse, .red-toggle) devtools-icon { color: var(--sys-color-on-surface) !important; }
button.primary, button.text { border-radius: 999px !important; }
button.primary { --hover-layer-color: transparent !important; }
button.primary .spinner:not(.outlined, .disabled) {
  border-color: var(--sys-color-on-primary) !important; border-right-color: transparent !important;
}
button.tonal, button.outlined {
  border-radius: 999px !important; border-color: transparent !important; background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important;
  color: var(--sys-color-on-surface) !important;
  --hover-layer-color: transparent !important; --active-layer-color: transparent !important;
}
button.tonal:hover, button.outlined:hover { background-color: var(--arch-fill-on, var(--sys-color-state-hover-on-subtle)) !important; }
button.tonal:active, button.outlined:active { background-color: var(--arch-fill-pressed, var(--sys-color-state-ripple-neutral-on-subtle)) !important; }
button.tonal:disabled, button.outlined:disabled { opacity: 0.4 !important; }
/* Keyboard focus is the ring of Arch's controls on every button, in the place the front-end gives its own: outside a
   button with a label, inside a toolbar's, and around the icon of a button that is only an icon. */
button:is(.primary, .tonal, .outlined, .text, .toolbar, .icon, .primary-toolbar):focus-visible:not(.only-icon) {
  outline: 2.5px solid var(--arch-focus-ring) !important; outline-offset: 0.75px !important;
}
button:is(.toolbar, .icon, .reduced-focus-ring):focus-visible:not(.only-icon) { outline-offset: -2.5px !important; }
button.only-icon:focus-visible devtools-icon { outline: 2.5px solid var(--arch-focus-ring) !important; }
/* An icon in either takes the label's color, where the front-end gives an outlined button's the accent. */
button.tonal:disabled devtools-icon, button.outlined devtools-icon { color: inherit !important; }
/* A toolbar's menu buttons and drop-downs (a text and an arrow) are Arch's small button: 22 points high with round
   ends, quiet, with the same two layers. */
.toolbar-has-dropdown, .dropdown-filterbar, button.soft-dropdown, .history-dropdown-button {
  height: 22px !important; border-radius: 999px !important;
}
.toolbar-has-dropdown:hover::after { background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
.toolbar-has-dropdown:active::after { background-color: transparent !important; }
.toolbar-has-dropdown:active::before { background-color: var(--arch-fill-on, var(--sys-color-state-ripple-neutral-on-subtle)) !important; }
.dropdown-filterbar:hover { background: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
.dropdown-filterbar:active { background: var(--arch-fill-on, var(--sys-color-state-ripple-neutral-on-subtle)) !important; }
.toolbar-has-dropdown:focus-visible, .dropdown-filterbar:focus-visible {
  outline: 2.5px solid var(--arch-focus-ring) !important; outline-offset: 0.75px !important;
}
/* Text fields, as Arch's small field (\`archFieldChrome\`): the field fill with 6-point corners and no edge. The caret
   shows a focused field, so focus and the pointer change nothing; an invalid value keeps its ring in the error color, and
   a field that is off dims to half. This covers a toolbar's filter, the search bars, and the bordered inputs of settings
   and editors (\`harmony-input\`, \`devtools-text-input\`). */
.toolbar-input { border-radius: 6px !important; }
.toolbar-input::before { background: var(--arch-fill-field, var(--sys-color-cdt-base)) !important; border-radius: 6px !important; }
.toolbar-input.focused { box-shadow: none !important; }
.toolbar-input:not(:has(devtools-button:hover), .disabled):hover { background-color: transparent !important; }
.search-bar .input-line, .toolbar-item-search { border-radius: 6px !important; }
.search-bar .input-line::before { background: var(--arch-fill-field, var(--sys-color-cdt-base)) !important; border-radius: 6px !important; }
.search-bar .input-line:hover, .search-bar .icon-and-input:hover ~ .search-input-background { background-color: transparent !important; }
.search-bar .replace-element:has(input:focus), .search-bar .search-inputs:has(input[type="search"]:focus) .search-input-background,
.toolbar-item-search:has(input:focus) { box-shadow: none !important; }
.toolbar-item-search { background-color: var(--arch-fill-field, var(--sys-color-cdt-base)) !important; }
.toolbar-item-search:has(input:hover)::before { background-color: transparent !important; }
.harmony-input:not([type]), .harmony-input[type=number], .harmony-input[type=text], .devtools-text-input {
  border-color: transparent !important; border-radius: 6px !important;
  background-color: var(--arch-fill-field, transparent) !important;
}
.harmony-input.error-input, .harmony-input:invalid { border-color: var(--sys-color-error) !important; }
.devtools-text-input:focus-visible { outline: none !important; }
.harmony-input:disabled, .devtools-text-input:disabled { opacity: 0.5; }
/* Scroll bars are thin, with Arch's thumb and no track. Where the front-end hides one, it stays hidden: its own
   \`scrollbar-width: none\` wins over the width here, which carries no weight, and the two it hides through the older
   ::-webkit-scrollbar, which the engine ignores once a standard scroll bar property is set, are hidden by name. */
* { scrollbar-color: var(--arch-scroll-thumb, auto) transparent !important; }
:where(*) { scrollbar-width: thin; }
.text-prompt, .breadcrumbs { scrollbar-width: none !important; }
/* A select is Arch's pop-up button, a small field: the field fill with 6-point corners, the hover fill under the pointer
   and the on fill while pressed, with the arrow alone over them (the front-end stacks two gradients there), and the
   ring only when the keys moved to it. One that is off keeps the field fill under the faintest label. */
select { border-radius: 6px !important; border-color: transparent !important; background-color: var(--arch-fill-field, var(--sys-color-cdt-base)) !important; }
select:enabled:hover { background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
select:enabled:active { background-color: var(--arch-fill-on, var(--sys-color-state-ripple-neutral-on-subtle)) !important; }
select:enabled:hover:active { background-image: var(--combobox-dropdown-arrow) !important; }
select:enabled:focus:not(:focus-visible) { outline: none !important; }
/* The ring is drawn inside the field: a toolbar clips what stands outside its items. */
select:enabled:focus-visible { outline: 2.5px solid var(--arch-focus-ring) !important; outline-offset: -2.5px !important; }
/* Check boxes and radio buttons as the system's: 14 points, the field fill with a faint edge, the accent when on or partly
   on, with an SF Symbols mark. The pointer changes nothing, pressing lays the pressed fill over the box, the ring shows
   only when the keys moved to it, and one that is off dims to 40%.
   The front-end draws its own states in the box's ::before and ::after (a 24-point halo under the pointer, a ripple while
   pressed, a ring for focus), and the mark here is the ::after, so every layer of the front-end's is turned off and the
   mark's declarations hold against them. How the box lays out its mark is the front-end's (a centering flex box) wherever
   its styles reach, and the same without weight elsewhere, so a box the front-end hides (\`display: none\`) stays hidden.
   A radio's dot is a gradient of the box itself. */
:where(input[type=checkbox], input[type=radio]) { display: inline-flex; align-items: center; justify-content: center; }
input[type=checkbox], input[type=radio] {
  appearance: none !important; box-sizing: border-box !important; flex: none;
  width: 14px !important; height: 14px !important; min-width: 14px !important; min-height: 14px !important;
  border: 1px solid color-mix(in srgb, var(--arch-text, var(--sys-color-on-surface)) 22%, transparent) !important;
  background: var(--arch-fill-field, transparent) !important; border-radius: 4px !important;
}
/* The front-end sets a 17-point radio under the line with 5 points below it; the 14-point circle centers on its label. */
input[type=radio] { border-radius: 50% !important; vertical-align: middle !important; margin-bottom: 0 !important; }
input[type=checkbox]:checked, input[type=checkbox]:indeterminate, input[type=radio]:checked {
  background: var(--sys-color-primary) !important; border-color: transparent !important;
}
input[type=radio]:checked {
  background: radial-gradient(circle, var(--arch-on-accent, white) 0 3px, transparent 3.5px), var(--sys-color-primary) !important;
}
input[type=checkbox]::before, input[type=checkbox]::after, input[type=radio]::before, input[type=radio]::after { content: none !important; }
input[type=checkbox]:checked::after, input[type=checkbox]:indeterminate::after {
  content: "" !important; position: static !important; width: 12px !important; height: 12px !important;
  border: none !important; border-radius: 0 !important; background-color: var(--arch-on-accent, white) !important;
  mask: var(--image-file-checkmark) center / contain no-repeat !important;
}
input[type=checkbox]:indeterminate::after { mask-image: var(--image-file-minus) !important; }
input[type=checkbox]:enabled:active, input[type=radio]:enabled:active:not(:checked) {
  background-image: linear-gradient(var(--arch-fill-pressed, transparent), var(--arch-fill-pressed, transparent)) !important;
}
input[type=checkbox]:focus:not(:focus-visible), input[type=radio]:focus:not(:focus-visible) { outline: none !important; }
input[type=checkbox]:focus-visible, input[type=radio]:focus-visible {
  outline: 2.5px solid var(--arch-focus-ring) !important; outline-offset: 0.75px !important;
}
input[type=checkbox]:disabled, input[type=radio]:disabled { opacity: 0.4; }
/* The boxes with a place of their own: a data grid's, which the front-end draws two points under its usual size, the
   Styles pane's property toggle, whose 18-point slot before each property the box stays the middle of, and the inputs
   that are no box at all, which stay hidden: a switch's, and the radios behind the position editor's chips. */
:host(.inside-datagrid) input[type=checkbox] {
  width: 12px !important; height: 12px !important; min-width: 12px !important; min-height: 12px !important;
}
:host(.inside-datagrid) input[type=checkbox]::after { width: 10px !important; height: 10px !important; }
input[type=checkbox].enabled-button { margin-inline: 2px !important; top: 0 !important; }
:host(devtools-switch) input[type=checkbox], .chip-radio-group > input[type=radio] {
  width: 0 !important; height: 0 !important; min-width: 0 !important; min-height: 0 !important;
  border: none !important; background: none !important; opacity: 0 !important; outline: none !important;
}
:host(devtools-switch) input[type=checkbox]::after { content: none !important; }
/* A switch that is off draws its knob and edge in the front-end's outline color, which is Arch's divider and too faint to
   read as a control; they take the faintest label. One that is unavailable is the same switch dimmed to 40%, as a check
   box is, on or off: the front-end's own colors for it are the faintest label again when off, and when on a knob of the
   window's surface, which is clear where the window shows through. */
:host(devtools-switch) input:not(:checked) + .slider { border-color: var(--arch-text-tertiary, var(--sys-color-outline)) !important; }
:host(devtools-switch) input:not(:checked) + .slider::before { background-color: var(--arch-text-tertiary, var(--sys-color-outline)) !important; }
:host(devtools-switch) input:disabled + .slider { opacity: 0.4 !important; }
:host(devtools-switch) input:disabled:checked + .slider {
  background-color: var(--sys-color-primary) !important; border-color: var(--sys-color-primary) !important;
}
:host(devtools-switch) input:disabled:checked + .slider::before { background-color: var(--sys-color-on-primary) !important; }
:host(devtools-switch) input:focus-visible + .slider { outline: 2.5px solid var(--arch-focus-ring) !important; outline-offset: 0.75px !important; }
/* A slider's thumb shows the keys' focus with the ring rather than the front-end's inverted blue. */
input[type=range]:focus::-webkit-slider-thumb { box-shadow: 0 0 0 2px var(--arch-focus-ring) !important; }
/* Chips, as Arch's: capsules without an outline, the field fill at rest, the hover fill under the pointer, the on fill
   while pressed, and the accent while chosen. The filter bar's kinds are chips, and so are the Elements tree's badges,
   which stay the 4-point rectangles they are in a line of code. */
.filter-bitset-filter span {
  outline: none !important; border-radius: 9999px !important; padding-inline: 8px !important;
  background: var(--arch-fill-field, transparent) !important;
}
.filter-bitset-filter span:hover { background: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
.filter-bitset-filter span:active { background: var(--arch-fill-on, var(--sys-color-state-ripple-neutral-on-subtle)) !important; color: var(--sys-color-on-surface) !important; }
.filter-bitset-filter span.selected { background: var(--sys-color-primary) !important; color: var(--sys-color-on-primary) !important; }
.filter-bitset-filter span:focus-visible { outline: 2.5px solid var(--arch-focus-ring) !important; outline-offset: 0.75px !important; }
:host(devtools-adorner) slot {
  border-color: transparent !important; border-radius: 4px !important; background-color: var(--arch-fill-field, var(--sys-color-cdt-base)) !important;
  color: var(--sys-color-on-surface-subtle) !important;
}
:host(devtools-adorner[aria-pressed="true"]) slot {
  background-color: var(--sys-color-primary) !important; color: var(--sys-color-on-primary) !important;
}
/* The menus the front-end draws, which are all of them (see the top of this file): rows of Arch's small menu, 22 points
   high at 12 points, their text 8 points inside a highlight that stands 4 points in from the menu's sides with 6-point
   corners, the menu's own corners 10 around them. The highlight is the row's fill inside transparent side borders, so a
   row keeps its box, which the front-end places submenus by; for the same reason the menu keeps the 9 points above and
   below its rows that the front-end's padding and outline made. A separator is inset as the highlight is. */
.soft-context-menu { padding: 9px 0 !important; border-radius: 10px !important; }
.soft-context-menu-item {
  box-sizing: border-box !important; height: 22px !important; padding-inline: 8px !important; font-size: 12px !important;
  border-inline: 4px solid transparent !important; background-clip: padding-box !important; border-radius: 10px / 6px !important;
}
.soft-context-menu-item.soft-context-menu-item-mouse-over { background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
.soft-context-menu-separator { padding: 4px 12px !important; }
/* A row that holds a toolbar, as the main menu's row of docking sides, keeps the toolbar inside the row's height. */
.soft-context-menu-custom-item { --arch-toolbar-height: 22px; }
/* The other lists that float take the same highlight where the front-end does not size them by their rows' boxes: a
   drop-down's list (the highlighted item loses the front-end's accent outline), the rows of the newer menus, and quick
   open and the command menu, whose chosen row is a selected row. Autocomplete lists, placed under the text they
   complete, keep their full-width rows inside rounded corners. */
.item-list { border-radius: 8px !important; }
.item-list .item {
  box-sizing: border-box !important; border-inline: 4px solid transparent !important; background-clip: padding-box !important;
  border-radius: 10px / 6px !important;
}
.item-list .item.highlighted { outline: none !important; background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
:host(devtools-menu-item:hover:not(.prevents-close)) .menu-item::after, :host(devtools-menu-item:focus-visible:not(.prevents-close)) .menu-item::after {
  width: calc(100% + 24px) !important; left: -12px !important; border-radius: 6px !important;
  background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important;
}
.filtered-list-widget-item {
  box-sizing: border-box !important; padding-inline: 8px !important; border-inline: 6px solid transparent !important;
  background-clip: padding-box !important; border-radius: 14px / 8px !important;
}
.filtered-list-widget-item.selected { background-color: var(--arch-fill-row-selected, var(--sys-color-state-hover-on-subtle)) !important; }
.not-found-text { background: none !important; }
.suggest-box, .cm-tooltip, .cm-tooltip.cm-tooltip-autocomplete > ul { border-radius: 6px !important; }
.cm-tooltip.cm-tooltip-autocomplete > ul > li:first-child { border-top-left-radius: 6px; border-top-right-radius: 6px; }
.cm-tooltip.cm-tooltip-autocomplete > ul > li:last-child { border-bottom-left-radius: 6px; border-bottom-right-radius: 6px; }
/* Marks the front-end draws without an icon of its own (\`--image-file-<name>\`), which the SF Symbols replace:
   - The disclosure marker of a section's title (Layout, a request's header sections, the element states), which is the
     engine's triangle: the icons of the trees' disclosure arrows, closed and open, in the 15 points beside the title
     that the front-end leaves the marker, floated so that the title stays on its line.
   - Marks written as characters: the direction of a message in a request's stream, the warning before an audit's
     notice, the note beside a logged object, the check of a level chosen in the Media panel, and the check in a data
     grid's cell, which the script marks (\`arch-check\`). A character that stays in the document is drawn clear.
   - The color picker's button that fixes a contrast, an icon drawn as a background image and so black in both
     appearances: in the dark one the plate and its icon are inverted together, the plate from the inverse of the
     window's surface. */
details > summary.header, details > summary.force-specific-element-header { list-style: none !important; }
details > summary.header::-webkit-details-marker, details > summary.force-specific-element-header::-webkit-details-marker { display: none !important; }
details > summary.header::before, details > summary.force-specific-element-header::before {
  content: ""; float: left; width: 12px; height: 1lh; margin-right: 3px;
  background-color: var(--sys-color-on-surface-subtle); mask: var(--image-file-triangle-right) center / 14px no-repeat;
}
details[open] > summary.header::before, details[open] > summary.force-specific-element-header::before { mask-image: var(--image-file-triangle-down); }
.data-grid tr.resource-chunk-view-row-send td:first-child::before, .data-grid tr.resource-chunk-view-row-receive td:first-child::before,
.lighthouse-warning-text::before {
  content: "" !important; display: inline-block; box-sizing: content-box; width: 12px; height: 12px; vertical-align: -2px;
  background-color: currentcolor; mask: var(--image-file-arrow-up) center / 16px no-repeat;
}
.data-grid tr.resource-chunk-view-row-receive td:first-child::before { mask-image: var(--image-file-arrow-down); }
.lighthouse-warning-text::before { width: 14px; height: 14px; mask-image: var(--image-file-warning); mask-size: 20px; }
.info-note { background-color: transparent !important; }
.info-note::before {
  content: "" !important; display: block; width: 100%; height: 100%;
  background-color: var(--sys-color-on-surface-subtle); mask: var(--image-file-info) center / 15px no-repeat;
}
.media-messages-level-dropdown-checkbox > div, .arch-check { color: transparent !important; }
.media-messages-level-dropdown-checkbox > div::before, .arch-check::before {
  content: ""; display: inline-block; width: 12px; height: 12px; margin-right: -12px; vertical-align: -2px;
  background-color: var(--sys-color-on-surface); mask: var(--image-file-checkmark) center / 15px no-repeat;
}
.contrast-fix-button::after { background-color: var(--arch-surface-window, var(--sys-color-cdt-base-container)) !important; }
:host-context(.theme-with-dark-background) .contrast-fix-button::after, .theme-with-dark-background .contrast-fix-button::after {
  filter: invert(1);
  background-color: rgb(from var(--arch-surface-window, black) calc(255 - r) calc(255 - g) calc(255 - b)) !important;
}
/* Side lists, such as the Settings screen's, and trees select as Arch's rows do: the row fills at the row's 12-point
   corners, inset from the list's edges, and no ring around the list, which the list's edge would clip. Keyboard focus
   shows as a ring inside the focused row in the accent color; a click shows none. */
.tabbed-pane-shadow.vertical-tab-layout .tabbed-pane-header-tab {
  margin-inline: 6px !important; border-radius: 12px !important; outline: none !important;
}
/* The Settings screen's list is the only vertical tab list, and its rows take the measures of the rows in Arch's own Settings
   sidebar (\`ArchRowButtonStyle\`, regular): 36 points high and 2 apart, 6 points from the trailing edge, a 13-point symbol
   centered 19 points from the leading edge (in an 18-point frame 10 points in, here the front-end's 20-point icon box 9
   points in), the title 8 points past that frame, 36 from the row's edge, at 14 points, medium while selected. The front-end's
   title keeps 2 points of its own before the text. */
.tabbed-pane-shadow.vertical-tab-layout .tabbed-pane-header-tab {
  height: 36px !important; margin-block: 0 2px !important; padding: 0 6px 0 9px !important;
  font-size: 14px !important; font-weight: 400 !important;
}
.tabbed-pane-shadow.vertical-tab-layout .tabbed-pane-header-tab.selected { font-weight: 500 !important; }
.tabbed-pane-shadow.vertical-tab-layout .tabbed-pane-header-tab > .tabbed-pane-header-tab-icon devtools-icon {
  margin-right: 5px !important;
}
.tabbed-pane-shadow.vertical-tab-layout .tabbed-pane-header-tab.arch-keyboard-focus {
  outline: 2px solid var(--arch-accent, var(--sys-color-state-focus-ring)) !important; outline-offset: -2px !important;
}
.tree-outline li.arch-keyboard-focus > .selection {
  display: block !important;
  box-shadow: inset 0 0 0 2px var(--arch-accent, var(--sys-color-state-focus-ring)) !important;
}
.tree-outline:not(.tree-variant-navigation) li.arch-keyboard-focus > .selection { margin-left: calc(-1 * var(--arch-tree-inset, 10000px)) !important; }
.tabbed-pane-shadow.vertical-tab-layout .tabbed-pane-header-tab:hover:not(.selected) {
  background-color: var(--arch-fill-row-hover, var(--sys-color-state-hover-on-subtle)) !important;
}
.tabbed-pane-shadow.vertical-tab-layout .tabbed-pane-header-tab.selected {
  background-color: var(--arch-fill-row-selected, var(--app-color-navigation-drawer-background-selected)) !important;
  color: var(--sys-color-on-surface) !important;
}
.tree-outline:focus-visible { box-shadow: none !important; }
/* Every navigation tree (\`tree-variant-navigation\`: the Application panel's sidebar, the Sources panel's Page, Workspace,
   and Snippets trees, and the other panels' sidebars) takes one form: rows 24 points high and 2 apart, as Arch's lists are, filled under the pointer and
   while selected with Arch's row fills at the 6-point corners of Arch's 22-point small menu and field (\`small-control\`),
   the fill 6 points from the tree's edges on both sides and indented with its row, 12 points a level, as the sidebar's
   folders are. Inside a row the disclosure arrow, the icon, and the text keep the front-end's columns: the arrow's
   16-point box 1 point in from the fill, the 20-point icon box after it, and the text 6 points past the icon, at 12 points;
   the text stops 8 points from the fill's trailing edge. A group's title (the front-end's \`*-group-list-item\` rows, as
   Application's and Security's) is a 24-point row of its own, its text on the arrows' column, and keeps the front-end's
   12 points above it after the first group. The Elements tree is code, not a list, and keeps the front-end's measures. */
.tree-outline.tree-variant-navigation { padding: 4px 6px !important; }
.tree-outline.tree-variant-navigation li {
  height: 24px !important; min-height: 24px !important; margin-inline: 0 !important; margin-bottom: 2px !important;
  padding: 0 8px 0 4px !important;
}
.tree-outline.tree-variant-navigation li .selection,
.tree-outline.tree-variant-navigation li.hovered:not(.selected) .selection {
  margin-left: 0 !important; left: 0 !important; right: 0 !important; border-radius: 6px !important;
}
.tree-outline.tree-variant-navigation li[class*="-group-list-item"] { padding: 0 8px !important; }
/* The Settings screen: no logo before its title, and no shadows, since it covers the docked tools and its cards stand apart by
   their fill alone: none under the screen's own box, and none under its cards (the front-end's \`devtools-card\`, which casts
   it from the slot in its shadow root). */
.settings-window-title::before { display: none !important; }
.widget[jslog*="context: settings"] { box-shadow: none !important; }
:host-context(.widget[jslog*="context: settings"]) slot { box-shadow: none !important; }
/* The Elements panel.
   - The tree is code, so a row the keys moved to shows the ring around its selection box, which spans the tree's width.
     Without it the row looks the same with and without focus, as the front-end's two selection fills are one in Arch's.
   - The boxes beside a badge are chips as the badges are: the button that expands a collapsed element, the buttons of
     an event listener, and the buttons that scroll the breadcrumbs.
   - What the front-end tells apart by two fills that are one in Arch's takes the accent: the hand of an angle's swatch
     and clock, and the chosen chip of the position area's editor. The color picker's slider knobs are opaque.
   - A box that covers what is under it paints the window's surface whether the window shows through or not: the box
     that edits a tag or an attribute in the tree, and the angle's clock.
   - Fields outside a toolbar are Arch's field: the new class's, and the shadow editor's numbers, whose buttons take the
     accent while chosen and the hover fill under the pointer or the keys. */
.elements-disclosure .elements-tree-outline:not(.hide-selection-when-blurred) li.arch-keyboard-focus .selection,
.tree-outline-disclosure .elements-tree-outline:not(.hide-selection-when-blurred) li.arch-keyboard-focus .selection {
  box-shadow: inset 0 0 0 2px var(--arch-accent, var(--sys-color-state-focus-ring)) !important;
}
.elements-disclosure .editing, .tree-outline-disclosure .editing, .editor > .clock {
  background-color: var(--arch-surface-window, var(--sys-color-cdt-base-container)) !important;
}
:host(devtools-elements-tree-expand-button) .expand-button {
  border-color: transparent !important; background: var(--arch-fill-field, var(--sys-color-cdt-base-container)) !important;
}
:host(devtools-elements-tree-expand-button) .expand-button:hover::after { background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
:host(devtools-elements-tree-expand-button) .expand-button devtools-icon { color: var(--sys-color-on-surface-subtle) !important; }
.event-listener-button {
  border-color: transparent !important; background-color: var(--arch-fill-field, var(--sys-color-cdt-base-container)) !important;
  color: var(--sys-color-on-surface) !important;
}
.event-listener-button:hover { background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
.event-listener-button:active { background-color: var(--arch-fill-on, var(--sys-color-state-ripple-neutral-on-subtle)) !important; }
.crumbs > .overflow {
  outline: none !important; border-radius: 4px !important; background-color: var(--arch-fill-field, var(--sys-color-cdt-base-container)) !important;
}
.crumbs > .overflow:not(:disabled):hover { background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
.crumbs > .overflow:focus-visible { outline: 2px solid var(--arch-focus-ring) !important; outline-offset: -2px !important; }
.swatch > .mini-hand, .clock > .hand, .clock > .hand::before, .clock > .center { background-color: var(--sys-color-primary) !important; }
.chip-radio-group > input[type=radio]:checked + label {
  background-color: var(--sys-color-primary) !important; color: var(--sys-color-on-primary) !important;
}
.spectrum-slider { background-color: var(--arch-surface-window, var(--sys-color-neutral-container)) !important; }
.styles-element-classes-pane .new-class-input {
  border-color: transparent !important; border-radius: 6px !important;
  background-color: var(--arch-fill-field, var(--sys-color-cdt-base-container)) !important;
}
.styles-element-classes-pane .new-class-input:hover, .shadow-editor-text-input { box-shadow: none !important; }
.shadow-editor-button-left:hover, .shadow-editor-button-right:hover { box-shadow: none !important; }
.shadow-editor-button-left:not(.enabled):hover, .shadow-editor-button-right:not(.enabled):hover,
.shadow-editor-button-left:not(.enabled):focus, .shadow-editor-button-right:not(.enabled):focus {
  background-color: var(--arch-fill-hover, var(--color-background-elevation-1)) !important;
}
.shadow-editor-button-left.enabled, .shadow-editor-button-right.enabled { color: var(--sys-color-on-primary) !important; }
/* The Console panel.
   - A value takes the color of what it is in code, where the front-end's own choice of token gives a string the color
     of a bigint and a number the color of a string: strings and symbols, regular expressions, numbers, bigints,
     booleans and a function's mark as keywords, and a property's name. A name the front-end dims keeps its dimming.
   - The count of a repeated message is a chip of the label's color with the window's surface for its text, which reads
     in both appearances, and the arrow of a group's count takes the same color as the text. A warning's count and an
     error's keep their colors. */
.object-value-string, .object-value-symbol { color: var(--arch-syntax-string, var(--sys-color-token-property-special)) !important; }
.object-value-regexp { color: var(--arch-syntax-regexp, var(--sys-color-token-property-special)) !important; }
.object-value-number { color: var(--arch-syntax-number, var(--override-primitive-dark-mode-color, var(--sys-color-token-attribute-value))) !important; }
.object-value-boolean { color: var(--arch-syntax-keyword, var(--override-primitive-dark-mode-color, var(--sys-color-token-attribute-value))) !important; }
.object-value-function-prefix { color: var(--arch-syntax-keyword, var(--sys-color-token-attribute-value)) !important; }
.object-value-bigint { color: var(--arch-syntax-bigint, var(--sys-color-token-comment)) !important; }
.name-and-value > .name:not(.synthetic-property), .watch-expression .name:not(.synthetic-property) {
  color: var(--arch-syntax-property, var(--sys-color-token-tag)) !important;
}
:host(dt-small-bubble) div { color: var(--arch-surface-window, var(--sys-color-inverse-on-surface)) !important; }
:host(dt-small-bubble) div.info, :host(dt-small-bubble) div.verbose {
  background-color: var(--arch-text-secondary, var(--sys-color-token-meta)) !important;
}
.console-message-repeat-count .expand-group-icon { color: var(--arch-surface-window, var(--sys-color-cdt-base-container)) !important; }
/* The editors (the Sources panel's, the Console's prompt, and every pane that shows a source).
   - Selected text takes the system's selection color while the editor has focus and the pressed fill while it has
     not; the front-end's two fills are a row's selection in Arch's, white over a light window.
   - Line numbers are the faintest label rather than the divider's color, but those a breakpoint draws its arrow
     behind. The arrow that shows under the pointer where a breakpoint would go is a fill over the gutter, as a hover
     is, not the front-end's opaque gray.
   - The caret is the text's color, and a bracket's match shows by the on fill and a line of the faintest label. */
.cm-editor .cm-selectionBackground { background: var(--arch-fill-pressed, var(--sys-color-neutral-container)) !important; }
.cm-editor.cm-focused > .cm-scroller > .cm-selectionLayer .cm-selectionBackground {
  background: var(--arch-selection-text, var(--sys-color-tonal-container)) !important;
}
.cm-editor .cm-lineNumbers .cm-gutterElement:not([class*="cm-breakpoint"]) { color: var(--arch-text-tertiary, var(--sys-color-outline)) !important; }
.cm-editor .cm-gutters .cm-gutter.cm-lineNumbers .cm-gutterElement:hover:not([class*="cm-breakpoint"]) {
  -webkit-border-image: url('data:image/svg+xml,<svg height="11" width="26" xmlns="http://www.w3.org/2000/svg"><path d="M22.8.5l2.7 5-2.7 5H.5V.5z" fill="black" fill-opacity="0.08"/></svg>') 1 3 1 1 !important;
}
:host-context(.theme-with-dark-background) .cm-editor .cm-gutters .cm-gutter.cm-lineNumbers .cm-gutterElement:hover:not([class*="cm-breakpoint"]),
.theme-with-dark-background .cm-editor .cm-gutters .cm-gutter.cm-lineNumbers .cm-gutterElement:hover:not([class*="cm-breakpoint"]) {
  -webkit-border-image: url('data:image/svg+xml,<svg height="11" width="26" xmlns="http://www.w3.org/2000/svg"><path d="M22.8.5l2.7 5-2.7 5H.5V.5z" fill="white" fill-opacity="0.08"/></svg>') 1 3 1 1 !important;
}
.cm-editor .cm-cursor { border-left-color: var(--arch-text, var(--sys-color-inverse-surface)) !important; }
.cm-editor:focus-within .cm-matchingBracket {
  background-color: var(--arch-fill-on, var(--sys-color-surface-variant)) !important;
  border-bottom-color: var(--arch-text-tertiary, var(--sys-color-outline)) !important;
}
/* The Sources panel.
   - The debugger's toolbar lies over the top of the drawer under it, which the front-end makes as high as its own
     26-point toolbar; the drawer makes room for 30 points, closed and open.
   - A sidebar section's title holds its toolbar 3 points above center for 26 points; 5 for 30.
   - A section's title the keys moved to shows the ring inside it, and a navigation tree's selected row keeps the
     text's color when the tree loses focus, as Arch's selected rows do. */
.scripts-debug-toolbar-drawer { flex-basis: 56px !important; padding-top: 29px !important; }
.expandable-view-title devtools-toolbar { margin-top: -5px !important; }
.expandable-view-title:focus-visible { box-shadow: inset 0 0 0 2px var(--arch-focus-ring) !important; }
.tree-outline.tree-variant-navigation:not(.hide-selection-when-blurred) li.selected { color: var(--sys-color-on-surface) !important; }
/* The Performance and Memory panels.
   - The edge of a flame chart's selected track is the accent rather than the front-end's fixed blue.
   - The Memory panel's list of profiles selects as Arch's rows do: the row's own fill at 6-point corners, 6 points from
     the list's edges, under the pointer and while selected, in place of the front-end's two fills (the row's and its
     selection box's) that end in a half pill. The text keeps its place, and a row keeps the front-end's height, which
     holds a title and a line under it.
   - The Lighthouse panel's notices take the status colors, and its report shows code in the code font.
   - The mark of a step's breakpoint in the Recorder is edged in the accent it is filled with. */
.flame-chart-main-pane { --selected-group-border: var(--sys-color-primary) !important; }
.tree-outline li.profile-launcher-view-tree-item, .tree-outline li.profiles-tree-section + .children > li {
  margin-inline: 6px !important; padding-left: 8px !important; border-radius: 6px !important;
}
.tree-outline li.profile-launcher-view-tree-item > .selection, .tree-outline li.profiles-tree-section + .children > li > .selection {
  display: none !important;
}
.tree-outline li.profile-launcher-view-tree-item:hover:not(.selected), .tree-outline li.profiles-tree-section + .children > li:hover:not(.selected) {
  background-color: var(--arch-fill-row-hover, var(--sys-color-state-hover-on-subtle)) !important;
}
.tree-outline li.profile-launcher-view-tree-item.selected, .tree-outline li.profiles-tree-section + .children > li.selected {
  background-color: var(--arch-fill-row-selected, var(--app-color-navigation-drawer-background-selected)) !important;
}
.lighthouse-help-text { color: var(--sys-color-error) !important; }
.lighthouse-warning-text { color: var(--icon-warning) !important; }
.lh-vars { --report-font-family-monospace: var(--monospace-font-family) !important; }
.breakpoint-icon { stroke: var(--sys-color-primary) !important; }
/* The Application panel and the drawer's tools.
   - Fields outside a toolbar are Arch's field here too: the Sensors tool's plain inputs, which would show the engine's
     own, and the storage quota's.
   - A plain button of the older kind (the WebAuthn tool's Remove) is Arch's secondary button, as a tonal one is.
   - The Animations tool: a selected row is one row fill from edge to edge, where the front-end lays one fill over the
     row and another over its name; and an animation's bars stay inside their own column, clipped at the name's edge,
     so the name need not paint a surface to hide them, which it cannot where the window shows through.
   - The memory inspector's button that removes a highlight fades in over the chip from the chip's own fill, in place
     of the front-end's fixed gray.
   - The arrow before each way to resolve an issue, which the front-end writes as a character, is the icon of an arrow. */
.resolutions-list li::before {
  content: "" !important; display: inline-block; box-sizing: content-box; width: 12px; height: 12px;
  padding: 0 !important; margin-right: 5px; top: 0 !important; vertical-align: -2px;
  background-color: currentcolor !important; mask: var(--image-file-arrow-forward) center / 16px no-repeat !important;
}
.sensors-view input:is([type=number], [type=text]):not([readonly]), .quota-override-notification-editor {
  border: 1px solid transparent !important; border-radius: 6px !important;
  background-color: var(--arch-fill-field, transparent) !important; color: var(--sys-color-on-surface);
}
.sensors-view input.error-input, .sensors-view input:is([type=number], [type=text]):invalid { border-color: var(--sys-color-error) !important; }
.text-button:not(.link-style, .primary-button, .devtools-link) {
  border-color: transparent !important; border-radius: 8px !important; color: var(--sys-color-on-surface) !important;
  background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important;
}
.text-button:not(.link-style, .primary-button, .devtools-link):not(:disabled):hover {
  background-color: var(--arch-fill-on, var(--sys-color-state-hover-on-subtle)) !important;
}
.text-button:not(.link-style, .primary-button, .devtools-link):not(:disabled):active {
  background-color: var(--arch-fill-pressed, var(--sys-color-state-ripple-neutral-on-subtle)) !important;
}
.text-button:not(.link-style, .primary-button, .devtools-link):focus-visible {
  outline: 2.5px solid var(--arch-focus-ring) !important; outline-offset: 0.75px !important;
}
.animation-node-timeline { overflow-x: clip !important; }
.animation-node-row.animation-node-selected {
  background-color: var(--arch-fill-row-selected, var(--sys-color-state-ripple-primary)) !important;
}
.animation-node-selected > .animation-node-description { background-color: transparent !important; }
.highlight-chip:hover > .delete-highlight-container {
  background:
      linear-gradient(var(--sys-color-state-hover-on-subtle), var(--sys-color-state-hover-on-subtle)),
      var(--arch-surface-window, var(--sys-color-cdt-base-container)) !important;
  mask-image: linear-gradient(90deg, transparent 0%, black 25%);
}
/* The frame: Settings, lists that edit their rows, and the newer menus.
   - The Settings screen's cards may narrow below the front-end's 320 points, and its selects and the experiments'
     filter with them, so a card fits beside the list of tabs in tools as narrow as Arch opens them, where the
     front-end's widths would push the card's trailing side out of view.
   - The mark before the experiments' warning is the warning color.
   - A row of a list that edits its rows shows its buttons over the row's text, on a patch that hides the text. The
     patch is what is behind the row (\`--arch-list-backdrop\`: the window's surface, or a card's fill over it in
     Settings), under the row's own fill while the row has focus, and fades in from the row's side. The front-end's
     patch is the window's surface or a fixed gray, which shows as a block on a card.
   - The newer menus: the mark of the chosen item and the arrow of a select are SF Symbols, which the front-end draws
     from an address of its own that the icons' variables do not reach; a select is Arch's pop-up button as the
     engine's select is above. */
:host-context(.widget[jslog*="context: settings"]) #card { min-width: 0 !important; }
.settings-card-container-wrapper select { max-width: calc(100% - 10px) !important; }
.experiments-filter > devtools-toolbar { min-width: 0 !important; }
.experiments-warning-subsection > devtools-icon { color: var(--icon-warning) !important; }
.list, :host(devtools-list) { --arch-list-backdrop: var(--arch-surface-window, var(--sys-color-cdt-base-container)); }
:host-context(.widget[jslog*="context: settings"]) .list, :host-context(.widget[jslog*="context: settings"]) ul {
  --arch-list-backdrop:
      linear-gradient(var(--app-color-card-background), var(--app-color-card-background)),
      var(--arch-surface-window, var(--sys-color-cdt-base-container));
}
:is(.list-item, li):hover .controls-gradient, :is(.list-item, li):focus-within:not(:active) .controls-gradient {
  background: var(--arch-list-backdrop) !important; mask-image: linear-gradient(90deg, transparent, black);
}
:is(.list-item, li) .controls-buttons { background: var(--arch-list-backdrop) !important; }
:is(.list-item, li):focus-within:not(:active) .controls-gradient, :is(.list-item, li):focus-within:not(:active) .controls-buttons {
  background:
      linear-gradient(var(--sys-color-state-hover-on-subtle), var(--sys-color-state-hover-on-subtle)),
      var(--arch-list-backdrop) !important;
}
.is-selected-item::before { mask-image: var(--image-file-checkmark, var(--selected-item-check)) !important; mask-size: 20px !important; }
:host(devtools-select-menu-button) #arrow { mask-image: var(--image-file-triangle-down, var(--deploy-menu-arrow)) !important; }
:host(devtools-select-menu) {
  border-color: transparent !important; border-radius: 6px !important;
  background-color: var(--arch-fill-field, var(--sys-color-cdt-base-container)) !important;
}
:host(devtools-select-menu-button) .show { border-radius: 6px !important; }
:host(devtools-select-menu-button) .show:hover { background: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important; }
:host(devtools-select-menu-button) .show:active { background: var(--arch-fill-on, var(--sys-color-state-ripple-neutral-on-subtle)) !important; }
:host(devtools-select-menu-button) .show:focus-visible { outline: 2.5px solid var(--arch-focus-ring) !important; outline-offset: -0.5px !important; }
${seesThrough ? `/* The title of an asynchronous part of the call stack hides the line through its row by painting the window's surface
   under its text, which is clear here, so the line is drawn on both sides of the title instead. */
.call-frame-item.async-header::before { content: none !important; }
.async-header .call-frame-item-title { flex: auto !important; position: relative !important; }
.async-header .call-frame-item-title::before, .async-header .call-frame-item-title::after {
  content: ""; border-top: var(--sys-size-1) solid var(--sys-color-divider);
}
.async-header .call-frame-item-title::before { position: absolute; right: 100%; top: 50%; width: 100vw; }
.async-header .call-frame-item-title::after { flex: auto; align-self: center; margin: 0 -13px 0 5px; }
` : ''}`;

  // The front-end's tokens choose its fonts and colors on the root element, by platform and theme. These win over
  // them: important declarations, and the dark theme's class for the dark palette.
  // The coloring's rules belong to the additions, the rest to the look.
  const coloringRules = usesAdditions ? `${highlightRules}\n${tokenClassRules}` : '';
  const documentStyle = document.createElement('style');
  documentStyle.textContent = usesLook ? `
:root, :root.platform-mac {
  --default-font-family: system-ui, sans-serif !important;
  --monospace-font-family: ${monospace} !important;
  --source-code-font-family: ${monospace} !important;
  /* The ring of a control the keys moved to: Arch's, 2.5 points of the focus color at 75%. */
  --arch-focus-ring: color-mix(in srgb, var(--arch-accent, var(--sys-color-state-focus-ring)) 75%, transparent);
${frontEndTokenRules}
${clearRowFillRules}
}
${clearTokenRules}
${colorTokensCSS ?? ''}
${floatingRule}
${bodyRule}
${window.__archDevToolsIconCSS ?? ''}
${coloringRules}
${archControls}` : coloringRules;
  document.head.append(documentStyle);

  // Shadow trees take no styles from the document, so each gets a sheet of its own: the highlights' colors, the extra
  // syntax classes, Arch's control shapes, the element chips, and the system font for the few parts whose own styles
  // name other fonts.
  const shadowSheet = new CSSStyleSheet();
  shadowSheet.replaceSync(usesLook ? `
devtools-text-prompt, .filtered-list-widget-item, .request-headers-show-more-button {
  font-family: var(--default-font-family) !important;
}
${floatingRule}
${coloringRules}
${archControls}` : coloringRules);
  const withShadowSheet = sheets => [...Array.from(sheets).filter(sheet => sheet !== shadowSheet), shadowSheet];
  Object.defineProperty(ShadowRoot.prototype, 'adoptedStyleSheets', {
    configurable: true,
    enumerable: adopted.enumerable,
    get() {
      return adopted.get.call(this);
    },
    set(sheets) {
      adopted.set.call(this, withShadowSheet(sheets));
    },
  });

  // Every shadow root takes the sheet as it is made (`attachShadow`) or, for those made before this script ran, once at
  // the start. Only while code coloring runs does a mutation observer watch the roots for text to color, and only the
  // roots that changed are scanned again; detached roots go with their trees.
  const highlightsCode = usesAdditions && typeof Highlight === 'function' && Boolean(CSS.highlights);
  const roots = new WeakSet();
  const dirtyRoots = new Set();
  const observer = highlightsCode ? new MutationObserver(mutations => {
    for (const mutation of mutations) {
      dirtyRoots.add(mutation.target.getRootNode());
    }
    scheduleScan();
  }) : null;
  // In see-through tools, content is clipped at the edge of what stays while it scrolls. An editor's scroller tells its
  // content and layers how far it has scrolled sideways and how wide its gutters are (`--arch-scroll-left`,
  // `--arch-gutter-width`). A sticky bar's siblings on its far side are clipped where the bar's edge crosses them: those
  // after a bar that sticks to the top, at their top, and those before a bar that sticks to the bottom, at their bottom.
  // Bars are found as roots are watched and as nodes are added to them, then clipped again when their scroller scrolls
  // and when the bar, its parent, or a sibling changes size. Each pass reads every box before it writes a clip.
  const stickyBars = '.styles-sidebar-pane-toolbar-container, .data-grid thead, .sticky';
  const isStickyBar = bar => !bar.classList.contains('sticky') || bar.getRootNode().host?.localName === 'devtools-ai-chat-view';
  const knownBars = new Set();
  const barsOfTarget = new WeakMap();
  let barsVersion = 0;
  const resizeObserver = seesThrough ? new ResizeObserver(entries => {
    const bars = new Set();
    for (const entry of entries) {
      for (const bar of barsOfTarget.get(entry.target) ?? []) {
        bars.add(bar);
      }
    }
    clipBars(bars);
  }) : null;
  const observeFor = (element, bar) => {
    const bars = barsOfTarget.get(element) ?? new Set();
    bars.add(bar);
    barsOfTarget.set(element, bars);
    resizeObserver.observe(element);
  };
  const addBar = bar => {
    if (knownBars.has(bar) || !isStickyBar(bar)) {
      return;
    }
    knownBars.add(bar);
    barsVersion++;
    observeFor(bar, bar);
    if (bar.parentElement) {
      observeFor(bar.parentElement, bar);
      for (const sibling of bar.parentElement.children) {
        observeFor(sibling, bar);
      }
    }
  };
  const findBarsIn = node => {
    if (node instanceof Element && node.matches(stickyBars)) {
      addBar(node);
    }
    for (const bar of node.querySelectorAll?.(stickyBars) ?? []) {
      addBar(bar);
    }
  };
  const barObserver = seesThrough ? new MutationObserver(records => {
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (node instanceof Element) {
          findBarsIn(node);
        }
      }
    }
  }) : null;
  const clipBars = bars => {
    // Reads.
    const clips = [];
    for (const bar of bars) {
      if (!bar.isConnected) {
        knownBars.delete(bar);
        continue;
      }
      const siblings = bar.parentElement ? Array.from(bar.parentElement.children).filter(sibling => sibling !== bar) : [];
      const edge = bar.getBoundingClientRect();
      const atTop = getComputedStyle(bar).top !== 'auto';
      const barIndex = bar.parentElement ? Array.prototype.indexOf.call(bar.parentElement.children, bar) : -1;
      for (const sibling of siblings) {
        const index = Array.prototype.indexOf.call(sibling.parentElement.children, sibling);
        const farSide = atTop ? index > barIndex : index < barIndex;
        const box = sibling.getBoundingClientRect();
        const cut = !farSide || edge.height === 0 || box.height === 0 ? 0 : (atTop ? edge.bottom - box.top : box.bottom - edge.top);
        clips.push([sibling, cut > 0 ? (atTop ? `inset(${cut}px 0 0 0)` : `inset(0 0 ${cut}px 0)`) : null]);
      }
    }
    // Writes.
    for (const [sibling, clip] of clips) {
      if (clip) {
        sibling.style.setProperty('clip-path', clip);
      } else {
        sibling.style.removeProperty('clip-path');
      }
    }
  };
  // The bars inside a scroller, across shadow trees, kept until bars come or go.
  const barsOfScroller = new WeakMap();
  const isInside = (node, scroller) => {
    for (let current = node; current; current = current.parentElement ?? current.getRootNode().host) {
      if (current === scroller) {
        return true;
      }
    }
    return false;
  };
  const trackScroll = event => {
    const scroller = event.target;
    if (!(scroller instanceof Element)) {
      return;
    }
    if (scroller.classList.contains('cm-scroller')) {
      const left = scroller.scrollLeft;
      const gutters = scroller.querySelector(':scope > .cm-gutters')?.getBoundingClientRect().width ?? 0;
      scroller.style.setProperty('--arch-scroll-left', `${left}px`);
      scroller.style.setProperty('--arch-gutter-width', `${gutters}px`);
      return;
    }
    let known = barsOfScroller.get(scroller);
    if (!known || known.version !== barsVersion) {
      known = {version: barsVersion, bars: Array.from(knownBars).filter(bar => isInside(bar, scroller))};
      barsOfScroller.set(scroller, known);
    }
    if (known.bars.length) {
      clipBars(known.bars);
    }
  };
  // A glass pane's box, the first element in its shadow root, takes the glass when it paints a surface of its own; a
  // pane that only positions what it holds (a menu's) stays clear. The glass is part of the look, whether or not the
  // window shows through.
  const markGlassPane = host => requestAnimationFrame(() => {
    const box = Array.from(host.shadowRoot?.children ?? []).find(child => child.classList.contains('widget'));
    const color = box && getComputedStyle(box).backgroundColor;
    if (color && color !== 'transparent' && !/rgba\(.*,\s*0\)$/.test(color)) {
      box.classList.add('arch-glass');
    }
    // The film strip's dialog writes the arrows of its two buttons as characters; their tooltips name them.
    for (const button of host.shadowRoot?.querySelectorAll('.film-strip-image-dialog .button-box > devtools-button') ?? []) {
      const icon = {'\u25C0': 'chevron-left', '\u25B6': 'chevron-right'}[button.textContent];
      if (icon) {
        button.textContent = '';
        button.iconName = icon;
      }
    }
  });
  const glassPaneObserver = usesLook ? new MutationObserver(records => {
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (node instanceof Element && node.hasAttribute('data-devtools-glass-pane')) {
          markGlassPane(node);
        }
      }
    }
  }) : null;
  if (seesThrough) {
    document.addEventListener('scroll', trackScroll, {capture: true, passive: true});
  }
  if (glassPaneObserver && document.body) {
    glassPaneObserver.observe(document.body, {childList: true});
  }
  // The drawer's tab bar goes back to the front-end's height while the drawer is too low for Arch's, which is while it
  // is minimized: the front-end sets that height, 27 points, in script and marks nothing, so the drawer's own height
  // marks it (`arch-drawer-minimized`). The drawer is in the document only once it shows, which is when the user first
  // opens it unless it was left open, so it is found as it is added, and watched from then on: it is the same element
  // each time it shows again.
  const fitDrawer = drawer => new ResizeObserver(entries => {
    const height = entries[entries.length - 1].contentRect.height;
    drawer.classList.toggle('arch-drawer-minimized', height > 0 && height < 35);
  }).observe(drawer);
  const drawerIn = node => node.matches?.('.drawer-tabbed-pane') ? node : node.querySelector?.('.drawer-tabbed-pane');
  if (usesLook) {
    const shown = drawerIn(document);
    if (shown) {
      fitDrawer(shown);
    } else {
      const drawerObserver = new MutationObserver(records => {
        for (const record of records) {
          for (const node of record.addedNodes) {
            const drawer = drawerIn(node);
            if (drawer) {
              drawerObserver.disconnect();
              fitDrawer(drawer);
              return;
            }
          }
        }
      });
      drawerObserver.observe(document, {childList: true, subtree: true});
    }
  }
  // What the front-end draws on a canvas (a time grid's labels, the Network panel's waterfall) takes its font from the
  // front-end's host module, where a style sheet does not reach: the system font there too. The module is the
  // front-end's own, so this part of the look runs only while the additions are allowed as well, and is left out
  // where the module lacks the setter.
  if (usesLook && usesAdditions) {
    void load('./core/host/host.js').then(Host => Host.Platform?.setFontFamilyForTests?.('system-ui, sans-serif')).catch(() => {});
  }
  // Marks that the front-end writes into its text, which no style sheet can tell from the text around them. These read
  // the front-end's modules too, so they run under the same two flags.
  // - The check in a data grid's cell, as of a cookie's Secure: the cell is marked, and the style draws the icon.
  // - The check before a chosen item in the Styles pane's menu of emulated color schemes: the item is a check box, whose
  //   mark the menu draws.
  // - The warning after a color that loses range in another format: the item shows the icon after its name.
  if (usesLook && usesAdditions) {
    void load('./ui/legacy/components/data_grid/data_grid.js').then(module => {
      const grid = module.DataGrid?.DataGridImpl;
      const setElementBoolean = grid?.setElementBoolean;
      if (typeof setElementBoolean !== 'function') {
        return;
      }
      grid.setElementBoolean = function(element, value, ...rest) {
        setElementBoolean.call(this, element, value, ...rest);
        element.classList.toggle('arch-check', Boolean(value));
      };
    }).catch(() => {});
    const emulationItems = new Set(['prefer-light-color-scheme', 'prefer-dark-color-scheme', 'emulate-auto-dark-mode']);
    void load('./ui/legacy/legacy.js').then(UI => {
      const section = UI.ContextMenu?.Section?.prototype;
      const appendItem = section?.appendItem;
      if (typeof appendItem !== 'function' || typeof section.appendCheckboxItem !== 'function') {
        return;
      }
      section.appendItem = function(label, handler, options) {
        if (typeof label === 'string' && emulationItems.has(options?.jslogContext)) {
          const checked = label.startsWith('\u2713 ');
          return this.appendCheckboxItem(checked ? label.slice(2) : label, handler, {...options, checked});
        }
        if (typeof label === 'string' && label.endsWith(' \u26A0\uFE0F')) {
          const icon = document.createElement('devtools-icon');
          icon.name = 'warning';
          icon.style.cssText = 'color: var(--icon-warning); width: 16px; height: 16px; margin-left: 4px;';
          return appendItem.call(this, label.slice(0, -3), handler, {...options, additionalElement: icon});
        }
        return appendItem.call(this, label, handler, options);
      };
    }).catch(() => {});
  }
  const watchRoot = root => {
    if (roots.has(root)) {
      return;
    }
    roots.add(root);
    if (seesThrough) {
      if (root instanceof ShadowRoot) {
        root.addEventListener('scroll', trackScroll, {capture: true, passive: true});
      }
      barObserver.observe(root, {childList: true, subtree: true});
      findBarsIn(root);
    }
    if (root instanceof ShadowRoot) {
      adopted.set.call(root, withShadowSheet(adopted.get.call(root)));
    }
    if (observer) {
      observer.observe(root, {childList: true, subtree: true, characterData: true});
      dirtyRoots.add(root);
      scheduleScan();
    }
  };
  // Keyboard focus shows only once the user moves with the keys that move through lists and trees: after one of them, the
  // element that then has focus is marked (`arch-keyboard-focus`), until focus moves on or a pointer goes down. Opening a
  // screen, by a click or by a shortcut, focuses its first row without a mark, which the browser's own focus-visible
  // would show. The mark follows the focused element itself rather than focus events, which a page without system focus
  // holds back.
  const navigationKeys = new Set(['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Tab', 'Home', 'End', 'PageUp', 'PageDown']);
  let keyboardFocused = null;
  const marksKeyboardFocus = usesLook;
  // A tree row's ring is drawn on its selection box, which the front-end stretches far past the tree's leading edge so
  // that it fills the row whatever its indent. The focused row's box starts at the edge of what scrolls the tree
  // instead (`--arch-tree-inset`, the row's distance from it), so the ring's leading side is in view.
  const treeInset = row => {
    const tree = row.closest('.tree-outline-disclosure') ?? row.closest('.tree-outline');
    return tree ? Math.max(0, row.getBoundingClientRect().left - tree.getBoundingClientRect().left) : null;
  };
  const markKeyboardFocus = element => {
    if (keyboardFocused !== element) {
      keyboardFocused?.classList.remove('arch-keyboard-focus');
      keyboardFocused?.style?.removeProperty('--arch-tree-inset');
      keyboardFocused = element;
      element?.classList.add('arch-keyboard-focus');
      const inset = element?.localName === 'li' ? treeInset(element) : null;
      if (inset !== null) {
        element.style.setProperty('--arch-tree-inset', `${inset}px`);
      }
    }
  };
  const deepActiveElement = () => {
    let element = document.activeElement;
    while (element?.shadowRoot?.activeElement) {
      element = element.shadowRoot.activeElement;
    }
    return element === document.body ? null : element;
  };
  if (marksKeyboardFocus) {
    document.addEventListener('keydown', event => {
      if (navigationKeys.has(event.key) && !event.metaKey && !event.ctrlKey && !event.altKey) {
        setTimeout(() => markKeyboardFocus(deepActiveElement()));
      }
    }, true);
    document.addEventListener('pointerdown', () => markKeyboardFocus(null), true);
    document.addEventListener('focusout', () => setTimeout(() => {
      if (keyboardFocused && deepActiveElement() !== keyboardFocused) {
        markKeyboardFocus(null);
      }
    }), true);
  }

  const attachShadow = Element.prototype.attachShadow;
  Element.prototype.attachShadow = function(init) {
    const root = attachShadow.call(this, init);
    watchRoot(root);
    return root;
  };

  // Highlighting colors ranges of text through the CSS Custom Highlight API, so the front-end's own rendering keeps
  // its nodes. Each highlighted text node keeps its ranges until its text changes or it leaves the document.
  const highlights = new Map(highlightsCode ? Object.keys(tokenStyles).map(name => {
    const highlight = new Highlight();
    CSS.highlights.set(`arch-token-${name}`, highlight);
    return [name, highlight];
  }) : []);
  const highlighted = new Map();
  let codeHighlighter = null;
  // A module that fails to load is tried again on the next scan rather than kept as a rejected promise.
  const codeHighlighterModule = () => codeHighlighter ??=
      load('./ui/components/code_highlighter/code_highlighter.js').catch(error => {
        codeHighlighter = null;
        throw error;
      });

  const clearNode = node => {
    const entry = highlighted.get(node);
    if (!entry) {
      return;
    }
    for (const [name, range] of entry.ranges) {
      highlights.get(name)?.delete(range);
    }
    highlighted.delete(node);
  };

  // Colors `node`'s text from `start` as `mimeType`. `prefix` is code that the parser reads before the text without
  // it being shown, as `function ` before a function's name and parameters.
  const highlightText = async (node, start, mimeType, prefix = '') => {
    const text = node.data;
    const known = highlighted.get(node);
    if (known && known.text === text && known.start === start) {
      return;
    }
    clearNode(node);
    // The entry marks the text as on its way, so that scans meanwhile leave it; a text whose coloring fails loses it, so
    // that the next scan tries again, as when the highlighter's module failed to load.
    const entry = {text, start, ranges: []};
    highlighted.set(node, entry);
    let highlighter;
    try {
      const {CodeHighlighter} = await codeHighlighterModule();
      highlighter = await CodeHighlighter.create(prefix + text.slice(start), mimeType);
    } catch (error) {
      if (highlighted.get(node) === entry) {
        highlighted.delete(node);
      }
      throw error;
    }
    if (highlighted.get(node) !== entry || node.data !== text) {
      return;
    }
    let offset = -prefix.length;
    highlighter.highlight((token, style) => {
      const from = offset;
      offset += token.length;
      if (!style || offset <= 0) {
        return;
      }
      for (const name of style.split(' ')) {
        const key = name.replace(/^token-/, '');
        if (!highlights.has(key)) {
          continue;
        }
        const range = new Range();
        range.setStart(node, start + Math.max(0, from));
        range.setEnd(node, start + offset);
        highlights.get(key).add(range);
        entry.ranges.push([key, range]);
      }
    });
  };

  // A text that cannot be colored, as when the highlighter's module is missing, stays plain.
  const colorText = (...args) => void highlightText(...args).catch(() => {});

  const textNodes = element => Array.from(element.childNodes).filter(child => child.nodeType === Node.TEXT_NODE);

  // Where the markup in a console message's text starts, or -1: the first `<` that opens a tag, comment, or end tag
  // before the text's last `>`, after which only white space follows, and a tag name somewhere from there. It reads the
  // text a fixed number of times, where a regular expression would backtrack from every `<`, and once for each text,
  // since every scan meets the messages again; a text past the limit stays plain, as the highlighter would take long
  // over it anyway.
  const markupLimit = 100000;
  const markupStarts = new WeakMap();
  const markupStart = node => {
    const text = node.data;
    const known = markupStarts.get(node);
    if (known?.text === text) {
      return known.start;
    }
    let start = -1;
    if (text.length <= markupLimit) {
      const end = text.trimEnd().length - 1;
      if (end >= 0 && text[end] === '>') {
        const opening = text.slice(0, end).search(/<[A-Za-z!/]/);
        if (opening >= 0 && /<\/?[A-Za-z][\w-]*[\s/>]/.test(text.slice(opening, end + 1))) {
          start = opening;
        }
      }
    }
    markupStarts.set(node, {text, start});
    return start;
  };
  const firstTag = item => item?.querySelector('.webkit-html-tag-name')?.textContent?.toLowerCase();

  // The places where the front-end shows code without coloring it.
  const scanRoot = root => {
    // Function values in the console, object properties, scopes, and event listeners: "ƒ name(params) {…}".
    for (const prefix of root.querySelectorAll('.object-value-function-prefix')) {
      const element = prefix.parentElement;
      for (const node of textNodes(element)) {
        const named = /^\s*[\p{L}\p{Nl}$_][\p{L}\p{Nl}\p{Mn}\p{Mc}\p{Nd}\p{Pc}$]*\s*\(/u.test(node.data) &&
            !/^\s*(async|function)\b/.test(node.data);
        colorText(node, 0, 'text/javascript', named ? 'function ' : '');
      }
    }
    // Event handler attributes and javascript: URLs in the Elements tree.
    for (const value of root.querySelectorAll('.webkit-html-attribute-value')) {
      const name = value.closest('.webkit-html-attribute')?.querySelector('.webkit-html-attribute-name')?.textContent ?? '';
      const walker = document.createTreeWalker(value, NodeFilter.SHOW_TEXT);
      for (let node = walker.nextNode(); node; node = walker.nextNode()) {
        if (/^on/i.test(name)) {
          colorText(node, 0, 'text/javascript');
        } else if (/^\s*javascript:/i.test(node.data)) {
          colorText(node, node.data.indexOf(':') + 1, 'text/javascript');
        }
      }
    }
    // Markup inside <noscript>, which the page keeps as text while scripts run.
    for (const textElement of root.querySelectorAll('.webkit-html-text-node')) {
      const item = textElement.closest('li');
      const parentItem = item?.parentElement?.previousElementSibling;
      const inline = firstTag(item) === 'noscript';
      if (inline || (parentItem?.localName === 'li' && firstTag(parentItem) === 'noscript' && !firstTag(item))) {
        for (const node of textNodes(textElement)) {
          colorText(node, 0, 'text/html');
        }
      }
    }
    // Markup that a console message prints as a string: from the first tag to a final `>`.
    for (const message of root.querySelectorAll('.console-message-text')) {
      for (const node of textNodes(message)) {
        const start = markupStart(node);
        if (start >= 0) {
          colorText(node, start, 'text/html');
        }
      }
    }
  };

  let scanScheduled = false;
  const scheduleScan = () => {
    if (scanScheduled || !highlightsCode) {
      return;
    }
    scanScheduled = true;
    setTimeout(() => {
      scanScheduled = false;
      for (const node of highlighted.keys()) {
        if (!node.isConnected) {
          clearNode(node);
        }
      }
      const pending = Array.from(dirtyRoots);
      dirtyRoots.clear();
      for (const root of pending) {
        if (root === document || root.host?.isConnected) {
          scanRoot(root);
        }
      }
    }, 80);
  };

  // IDE-like coloring in the front-end's editors (the Console's prompt, Sources) and its highlighter (the Console's echo
  // of a command): function calls and declarations, operators, punctuation, and regular expressions get classes of
  // their own, which the front-end's highlight style leaves without one, and `this` and `null` read as keywords.
  if (highlightsCode) {
    void (async () => {
      const [{CodeHighlighter}, CM] = await Promise.all(
          [codeHighlighterModule(), load('./third_party/codemirror.next/codemirror.next.js')]);
      const t = CM.tags;
      const extra = CM.HighlightStyle.define([
        {tag: [t.function(t.variableName), t.function(t.propertyName), t.function(t.definition(t.variableName))],
         class: 'token-function'},
        {tag: t.operator, class: 'token-operator'},
        {tag: t.punctuation, class: 'token-punctuation'},
        {tag: t.regexp, class: 'token-regexp'},
        {tag: [t.self, t.null], class: 'token-keyword'},
      ]);
      const style = CodeHighlighter.highlightStyle;
      const original = style?.style;
      if (typeof original === 'function') {
        style.style = tags => extra.style(tags) ?? original.call(style, tags);
      }
    })().catch(() => {});
  }

  // The roots made before this script ran, once.
  const watchExisting = root => {
    watchRoot(root);
    for (const element of root.querySelectorAll('*')) {
      if (element.shadowRoot) {
        watchExisting(element.shadowRoot);
      }
    }
  };
  watchExisting(document);
})();
