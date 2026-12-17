// Arch's look for the Chromium developer tools' front-end. The engine runs this script in the front-end's main frame
// each time its document has loaded (CefLifeSpanHandler::GetDevToolsInViewScript), before DevToolsDOM3D.js.
// 1. Code shows in SF Mono and other text in the system font.
// 2. Colors come from Arch's color tokens, which the app passes; controls take Arch's shapes and fills; SF Symbols stand
//    in for the front-end's common icons.
// 3. JavaScript and HTML that the front-end shows as plain text are colored like the code it highlights itself. This
//    part imports the front-end's own modules, so it runs only while the app's flags allow the additions
//    (`window.__archDevToolsUsesFrontendModules`).
// Parts 1 and 2 are the look, which runs only while the app's flags allow it (`window.__archDevToolsUsesFrontendStyles`).
// Each part runs by its own flag: with the look off, the coloring still runs, and with the additions off, the look does.
// Both rely on the front-end's class names, custom properties, and shadow roots, and leave out what this front-end lacks.
(() => {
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
  };
  // When the engine gives the tools a transparent base and the app draws nothing behind them
  // (`window.__archDevToolsSeeThrough`), the window's own background shows through: the window's surface becomes
  // transparent, surfaces raised or sunk over it become the fills that raise or sink them, and the divider and status
  // surfaces become translucent. What covers content keeps the see-through theme too. The parts that stay while content
  // scrolls (the Styles pane's sticky filter bar, data grids' sticky header rows, the AI chat's sticky input, and the
  // editors' gutters) stay clear, and the content is clipped at their edge as it scrolls or changes size, so none passes
  // under them. The floating surfaces (tooltips, menus, CodeMirror's tooltips and autocomplete, the legacy suggest box,
  // and the box of every glass pane that paints one, such as Settings or a popover, which is marked as it shows,
  // `arch-glass`) take the window's surface, opaque, with a faint edge and the see-through tokens inside. A translucent
  // surface there lets the panel under it show at about a fifth of its strength whatever its alpha (97% and 99% leave the
  // same ghost in the front-end's own output, and only an opaque fill hides it), so the surface stays opaque until that
  // is understood. A floating pane none of these covers keeps the opaque tokens, in the document and in every shadow
  // root.
  const seesThrough = Boolean(usesLook && colorTokensCSS && window.__archDevToolsSeeThrough);
  const clearRoles = {
    'surface-window': 'transparent', 'surface-raised': arch('fill-row-hover'), 'surface-sunken': arch('fill-field'),
    'divider': arch('divider-translucent'),
    'status-error-surface': `color-mix(in srgb, ${arch('status-error')} 14%, transparent)`,
    'status-warning-surface': `color-mix(in srgb, ${arch('status-warning')} 14%, transparent)`,
  };
  const tokenRules = see => Object.entries(frontEndTokens)
      .map(([token, role]) => `  --${token}: ${see && clearRoles[role] ? clearRoles[role] : arch(role)} !important;`).join('\n');
  const frontEndTokenRules = colorTokensCSS ? tokenRules(seesThrough) : '';
  const floatingRule = seesThrough ? `[data-devtools-glass-pane], [popover], devtools-tooltip, dialog, .cm-tooltip {\n${tokenRules(false)}\n}
.data-grid tr:has(th) { background-color: transparent !important; }
.arch-glass, :host(devtools-tooltip) .container, .soft-context-menu, .cm-tooltip, .suggest-box {
${tokenRules(true)}
  background-color: ${arch('surface-window')} !important;
  border: none !important;
  box-shadow: inset 0 0 0 0.5px ${arch('divider-translucent')}, var(--sys-elevation-level3) !important;
}
:host(devtools-tooltip:not([variant='rich'])) .container { color: var(--sys-color-on-surface) !important; }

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
}` : '';
  // The front-end's page gives its body a fixed dark background in the dark appearance; the base surface replaces it.
  const bodyRule = colorTokensCSS ? `body { background-color: var(--sys-color-cdt-base-container) !important; }` : '';

  // Arch's controls where the front-end's own styles allow (Controls module): tabs and toolbar buttons are small
  // buttons, 6-point corners with the hover and on fills and no accent underline; text fields take the field fill
  // with the same corners and no ring; element badges become chips. Bars, toolbars, element rows, and console messages
  // get more room: tab bars 34 points with a centered 22-point pill, toolbars 30. Tabs keep their width and type, which the front-end measures
  // to fit them in its tab bar.
  const archControls = `
/* A tab is 34 points high with 6-point transparent borders above and below, so its fill is Arch's small button, 22 points
   high with 6-point corners (ArchButtonSize.small), centered in the bar. The vertical radius counts the border. */
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tab {
  border-block: 6px solid transparent !important; background-clip: padding-box !important;
  border-radius: 6px / 12px !important; height: 34px !important; box-sizing: border-box !important;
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
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header { flex-basis: 35px !important; }
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-contents, .tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tabs { height: 34px !important; }
/* The menu of tabs that do not fit stays in the bar, after the tabs, rather than wrapping below it. */
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-contents { display: flex !important; align-items: center !important; }
.tabbed-pane-shadow:not(.vertical-tab-layout) .tabbed-pane-header-tabs { min-width: 0 !important; overflow: hidden !important; }
.tabbed-pane-header-tabs-drop-down-container { flex: none !important; height: 22px !important; border-radius: 6px !important; }
:host(devtools-toolbar) { --toolbar-height: 30px !important; }
.elements-disclosure li { line-height: 1.6 !important; }
.console-message-wrapper .console-message { padding-block: 3px !important; }
button.toolbar, button.icon, button.primary-toolbar, button.icon-toggle { border-radius: 6px !important; }
.toolbar-input { border-radius: 6px !important; }
.toolbar-input::before { background: var(--arch-fill-field, var(--sys-color-cdt-base)) !important; border-radius: 6px !important; }
.toolbar-input.focused { box-shadow: none !important; }
.toolbar-input:not(:has(devtools-button:hover), .disabled):hover { background-color: transparent !important; }
* { scrollbar-width: thin !important; scrollbar-color: var(--arch-scroll-thumb, auto) transparent !important; }
button.primary { border-radius: 8px !important; }
button.tonal, button.outlined {
  border-radius: 8px !important; border-color: transparent !important; background-color: var(--arch-fill-hover, var(--sys-color-state-hover-on-subtle)) !important;
  color: var(--sys-color-on-surface) !important;
}
select { border-radius: 6px !important; border-color: transparent !important; background-color: var(--arch-fill-field, var(--sys-color-cdt-base)) !important; }
/* Check boxes and radio buttons as Arch's: the field fill with a faint edge, the accent when on, with an SF Symbols mark. */
input[type=checkbox], input[type=radio] {
  appearance: none !important; box-sizing: border-box !important; width: 14px !important; height: 14px !important;
  display: inline-grid !important; place-content: center !important; flex: none;
  border: 1px solid color-mix(in srgb, var(--arch-text, currentcolor) 22%, transparent) !important;
  background: var(--arch-fill-field, transparent) !important; border-radius: 4px !important;
}
input[type=radio] { border-radius: 50% !important; }
input[type=checkbox]:checked, input[type=radio]:checked {
  background: var(--sys-color-primary) !important; border-color: transparent !important;
}
input[type=checkbox]:checked::after {
  content: ""; width: 12px; height: 12px; background-color: var(--arch-on-accent, white);
  mask: var(--image-file-checkmark) center / contain no-repeat;
}
input[type=radio]:checked::after {
  content: ""; width: 6px; height: 6px; border-radius: 50%; background-color: var(--arch-on-accent, white);
}
input[type=checkbox]:disabled, input[type=radio]:disabled { opacity: 0.4; }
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
`;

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
${frontEndTokenRules}
}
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
:host(devtools-adorner) slot {
  border-color: transparent !important; border-radius: 4px !important; background-color: var(--arch-fill-field, var(--sys-color-cdt-base)) !important;
  color: var(--sys-color-on-surface-subtle) !important;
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
  // pane that only positions what it holds (a menu's) stays clear.
  const markGlassPane = host => requestAnimationFrame(() => {
    const box = Array.from(host.shadowRoot?.children ?? []).find(child => child.classList.contains('widget'));
    const color = box && getComputedStyle(box).backgroundColor;
    if (color && color !== 'transparent' && !/rgba\(.*,\s*0\)$/.test(color)) {
      box.classList.add('arch-glass');
    }
  });
  const glassPaneObserver = seesThrough ? new MutationObserver(records => {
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
    if (document.body) {
      glassPaneObserver.observe(document.body, {childList: true});
    }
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
  const markKeyboardFocus = element => {
    if (keyboardFocused !== element) {
      keyboardFocused?.classList.remove('arch-keyboard-focus');
      keyboardFocused = element;
      element?.classList.add('arch-keyboard-focus');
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
