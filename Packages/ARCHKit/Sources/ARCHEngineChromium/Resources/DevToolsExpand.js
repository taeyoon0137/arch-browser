// Expand All and Collapse All for the Elements tree and the Console in Chromium's developer tools in Arch, on a toolbar
// over the Elements tree, in the Console's toolbar in place of its own toggle, and in the menus of the Elements tree's
// rows and of the Console's messages, and a Wrap Lines toggle over the
// Elements tree (the front-end's `dom-word-wrap` setting) and in Sources' bottom toolbar (`sources.word-wrap`, which
// the editors of Sources and of other panels' source views share). The engine runs this script in
// the front-end's main frame after DevToolsDOM3D.js. It builds on the front-end's own code (the DOM tree widget's
// recursive expansion and collapse of children, the Console's Expand all and Collapse all, and tree elements'
// recursive expansion), so it runs only while the app's flags allow (`window.__archDevToolsUsesFrontendModules`).
(() => {
  if (window.__archDevToolsExpand || window.__archDevToolsUsesFrontendModules === false) {
    return;
  }
  window.__archDevToolsExpand = true;

  // The engine runs this script without a base URL of its own, so the front-end's modules load by their full address.
  const load = path => import(new URL(path, document.baseURI).href);

  // The words, in English, their source. The app passes its translations for every language it has
  // (`window.__archDevToolsStringsByLanguage`), and the controls show the one for the tools' own language setting.
  const english = {expandAll: 'Expand All', collapseAll: 'Collapse All', wrapLines: 'Wrap Lines'};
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

  // How deep Expand All opens a logged object; objects can refer to themselves, so it stops here.
  const objectDepth = 2;

  const install = async () => {
    const [UI, SDK] = await Promise.all([load('./ui/legacy/legacy.js'), load('./core/sdk/sdk.js')]);
    // Wrap Lines needs the front-end's settings module; without it the toggles stay out and the rest still runs.
    const Common = await load('./core/common/common.js').catch(() => null);
    for (let tries = 0; tries < 600 && !UI.InspectorView.InspectorView.maybeGetInspectorViewInstance(); tries++) {
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    text = wordsFor(await toolsLocale());

    // Elements: the panel's DOM tree widget's own recursive expansion, which loads the whole subtree first, and its
    // collapse of a node's children, from each page's document.
    const elementsTree = async () => {
      const Elements = await load('./panels/elements/elements.js');
      const widget = Elements.ElementsPanel.ElementsPanel.instance().getDOMTreeWidgetForTesting?.();
      const documents = SDK.TargetManager.TargetManager.instance().models(SDK.DOMModel.DOMModel)
          .map(model => model.existingDocument()).filter(Boolean);
      return {widget, documents};
    };
    const expandElements = async () => {
      const {widget, documents} = await elementsTree();
      for (const node of documents) {
        await widget?.expandRecursively(node);
      }
    };
    const collapseElements = async () => {
      const {widget, documents} = await elementsTree();
      for (const node of documents) {
        widget?.collapseChildren(node);
      }
    };

    // Console: groups and stack traces through the Console's own Expand all and Collapse all, and each logged object's
    // tree to `objectDepth` levels, found through the front-end's map from list items to tree elements.
    const consoleView = async () => {
      const Console = await load('./panels/console/console.js');
      return Console.ConsoleView.ConsoleView.instance();
    };
    const objectRoots = root => {
      const found = [];
      const walk = node => {
        for (const element of node.querySelectorAll('li')) {
          const treeElement = UI.TreeOutline.treeElementBylistItemNode.get(element);
          if (treeElement && treeElement.parent && treeElement.parent === treeElement.treeOutline?.rootElement()) {
            found.push(treeElement);
          }
        }
        for (const element of node.querySelectorAll('*')) {
          if (element.shadowRoot) {
            walk(element.shadowRoot);
          }
        }
      };
      walk(root);
      return found;
    };
    const expandConsole = async () => {
      const view = await consoleView();
      view.expandAll();
      for (const treeElement of objectRoots(view.element)) {
        await treeElement.expandRecursively(objectDepth);
      }
    };
    const collapseConsole = async () => {
      const view = await consoleView();
      view.collapseAll();
      for (const treeElement of objectRoots(view.element)) {
        treeElement.collapseRecursively();
      }
    };

    const button = (title, glyph, action) => {
      const item = new UI.Toolbar.ToolbarButton(title, glyph);
      item.addEventListener(UI.Toolbar.ToolbarButton.Events.CLICK, () => void action().catch(() => {}));
      return item;
    };

    // A toggle bound to one of the front-end's wrapping settings, which it shows as on while lines wrap, or nil when the
    // setting or the toggle is missing.
    const wrapToggle = name => {
      try {
        return Common ? new UI.Toolbar.ToolbarSettingToggle(
            Common.Settings.Settings.instance().moduleSetting(name), 'arch-wrap-lines', text.wrapLines) : null;
      } catch {
        return null;
      }
    };

    // Each of these adds its controls once, and answers whether its panel was ready for them.

    // A toolbar over the Elements tree, once the panel exists.
    const addElementsToolbar = async () => {
      const Elements = await load('./panels/elements/elements.js');
      const panel = Elements.ElementsPanel.ElementsPanel.instance();
      const container = panel.mainContainer;
      if (!container) {
        return false;
      }
      if (container.querySelector(':scope > .arch-expand-toolbar')) {
        return true;
      }
      const toolbar = document.createElement('devtools-toolbar');
      toolbar.classList.add('arch-expand-toolbar');
      toolbar.style.borderBottom = '1px solid var(--sys-color-divider)';
      toolbar.style.flex = 'none';
      toolbar.appendToolbarItem(button(text.expandAll, 'arch-expand-all', expandElements));
      toolbar.appendToolbarItem(button(text.collapseAll, 'arch-collapse-all', collapseElements));
      container.prepend(toolbar);
      // The tree's own box is as tall as the container (`height: 100%`), so under the toolbar it would run past the
      // container's bottom by the toolbar's height, behind the breadcrumbs. The container stacks them, and the tree takes
      // the height the toolbar leaves.
      container.style.display = 'flex';
      container.style.flexDirection = 'column';
      const tree = container.querySelector(':scope > #elements-content');
      if (tree) {
        tree.style.flex = '1 1 0';
        tree.style.minHeight = '0';
        tree.style.height = 'auto';
      }
      const wrap = wrapToggle('dom-word-wrap');
      if (wrap) {
        toolbar.appendSeparator();
        toolbar.appendToolbarItem(wrap);
      }
      return true;
    };
    // Two buttons in the Console's main toolbar, in the place of its own toggle between Collapse all and Expand all,
    // which does a part of what the two do, groups and stack traces alone, and hides.
    const addConsoleButtons = async () => {
      const view = await consoleView();
      const toolbar = view.contentElement.querySelector('.console-main-toolbar');
      if (!toolbar) {
        return false;
      }
      if (toolbar.querySelector('.arch-expand-button')) {
        return true;
      }
      const expand = button(text.expandAll, 'arch-expand-all', expandConsole);
      const collapse = button(text.collapseAll, 'arch-collapse-all', collapseConsole);
      expand.element.classList.add('arch-expand-button');
      toolbar.appendToolbarItem(expand);
      toolbar.appendToolbarItem(collapse);
      // The toolbar adds items at its ends alone, so the two move to the toggle's place among its children. An inline
      // style hides the toggle, which the front-end's own change of its visibility leaves in place.
      const toggle = [...toolbar.children].find(element => element.jslogContext === 'console.collapse-all');
      if (toggle) {
        toggle.after(expand.element, collapse.element);
        toggle.style.display = 'none';
      }
      return true;
    };
    // The toggle in Sources' bottom toolbar, before the toolbar that the front-end fills. The view draws its toolbars in
    // an update after it is made, so the toggle waits for that update.
    const addSourcesToggle = async () => {
      const Sources = await load('./panels/sources/sources.js');
      const view = Sources.SourcesPanel.SourcesPanel.instance().sourcesView();
      await view.updateComplete;
      const bar = view.contentElement.querySelector('.sources-toolbar');
      if (!bar) {
        return false;
      }
      if (bar.querySelector(':scope > .arch-wrap-toolbar')) {
        return true;
      }
      const wrap = wrapToggle('sources.word-wrap');
      if (wrap) {
        const toolbar = document.createElement('devtools-toolbar');
        toolbar.classList.add('arch-wrap-toolbar');
        toolbar.appendToolbarItem(wrap);
        bar.insertBefore(toolbar, bar.querySelector(':scope > .bottom-toolbar'));
      }
      return true;
    };

    // The controls join a panel when it first shows, wherever it shows: among the main tabs or in the drawer, where the
    // Console goes by another name and Sources shows as Quick source. A panel that is not ready yet gets a few more
    // tries, since some draw their toolbars a moment after they show.
    const adders = {
      'elements': addElementsToolbar, 'console': addConsoleButtons, 'console-view': addConsoleButtons,
      'sources': addSourcesToggle, 'sources.quick': addSourcesToggle,
    };
    const pending = new Set();
    const addFor = async viewId => {
      const add = adders[viewId];
      if (!add || pending.has(add)) {
        return;
      }
      pending.add(add);
      try {
        for (let tries = 0; tries < 20 && !await add().catch(() => false); tries++) {
          await new Promise(resolve => setTimeout(resolve, 100));
        }
      } finally {
        pending.delete(add);
      }
    };
    const inspectorView = UI.InspectorView.InspectorView.maybeGetInspectorViewInstance();
    UI.ViewManager.ViewManager.instance().addEventListener(
        UI.ViewManager.Events?.VIEW_VISIBILITY_CHANGED ?? 'ViewVisibilityChanged', event => void addFor(event.data?.revealedViewId));
    // The panels that showed before this script was ready.
    void addFor(inspectorView?.tabbedPane?.selectedTabId);
    if (inspectorView?.drawerVisible?.()) {
      void addFor(inspectorView.drawerTabbedPane?.selectedTabId);
    }

    // Context menus: the items join the menu of a row of the Elements panel's tree and the menu of the Console's
    // messages, however the front-end shows the menu, as the system's or as its own. They stay out of every other menu
    // that opens there: one that the front-end always draws itself, as a badge's in the tree, and an editor's, as that
    // of Edit as HTML and of the Console's prompt. A node that the Console logged draws as the Elements tree does, so
    // what tells the two apart is the panel's own container around the menu's target.
    const menuPanel = menu => {
      if (menu.useSoftMenu) {
        return null;
      }
      const target = UI.UIUtils.deepElementFromEvent(menu.event);
      for (let node = target; node; node = node.parentNode ?? node.host) {
        if (!(node instanceof Element)) {
          continue;
        }
        if (node.matches('.cm-editor, devtools-text-editor')) {
          return null;
        }
        if (node.id === 'elements-content') {
          return 'elements';
        }
        if (node.id === 'console-messages') {
          return 'console';
        }
      }
      return null;
    };
    const show = UI.ContextMenu.ContextMenu.prototype.show;
    UI.ContextMenu.ContextMenu.prototype.show = function() {
      try {
        const panel = menuPanel(this);
        if (panel) {
          const inElements = panel === 'elements';
          const section = this.viewSection();
          section.appendItem(text.expandAll, () => void (inElements ? expandElements() : expandConsole()).catch(() => {}));
          section.appendItem(text.collapseAll, () => void (inElements ? collapseElements() : collapseConsole()).catch(() => {}));
        }
      } catch {
      }
      return show.call(this);
    };
  };
  void install().catch(() => {});
})();
