// Expand All and Collapse All for the Elements tree and the Console in Chromium's developer tools in Arch, on a toolbar
// over the Elements tree, in the Console's toolbar, and in both panels' context menus, and a Wrap Lines toggle over the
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

  // The words come from the app, in its language (`window.__archDevToolsStrings`); these are its English source.
  const text = {expandAll: 'Expand All', collapseAll: 'Collapse All', wrapLines: 'Wrap Lines', ...(window.__archDevToolsStrings ?? {})};

  // How deep Expand All opens a logged object; objects can refer to themselves, so it stops here.
  const objectDepth = 2;

  const install = async () => {
    const [UI, SDK] = await Promise.all([load('./ui/legacy/legacy.js'), load('./core/sdk/sdk.js')]);
    // Wrap Lines needs the front-end's settings module; without it the toggles stay out and the rest still runs.
    const Common = await load('./core/common/common.js').catch(() => null);
    for (let tries = 0; tries < 600 && !UI.InspectorView.InspectorView.maybeGetInspectorViewInstance(); tries++) {
      await new Promise(resolve => setTimeout(resolve, 100));
    }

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

    // A toolbar over the Elements tree, once the panel exists.
    const addElementsToolbar = async () => {
      const Elements = await load('./panels/elements/elements.js');
      const panel = Elements.ElementsPanel.ElementsPanel.instance();
      const container = panel.mainContainer;
      if (!container || container.querySelector(':scope > .arch-expand-toolbar')) {
        return;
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
    };
    // Two buttons beside the Console's own toggle in its main toolbar.
    const addConsoleButtons = async () => {
      const view = await consoleView();
      const toolbar = view.element.querySelector('.console-main-toolbar');
      if (!toolbar || toolbar.querySelector('.arch-expand-button')) {
        return;
      }
      const expand = button(text.expandAll, 'arch-expand-all', expandConsole);
      const collapse = button(text.collapseAll, 'arch-collapse-all', collapseConsole);
      expand.element.classList.add('arch-expand-button');
      toolbar.appendToolbarItem(expand);
      toolbar.appendToolbarItem(collapse);
    };
    // The toggle in Sources' bottom toolbar, before the toolbar that the front-end fills.
    const addSourcesToggle = async () => {
      const Sources = await load('./panels/sources/sources.js');
      const bar = Sources.SourcesPanel.SourcesPanel.instance().sourcesView().element.querySelector('.sources-toolbar');
      const wrap = bar && !bar.querySelector(':scope > .arch-wrap-toolbar') ? wrapToggle('sources.word-wrap') : null;
      if (!wrap) {
        return;
      }
      const toolbar = document.createElement('devtools-toolbar');
      toolbar.classList.add('arch-wrap-toolbar');
      toolbar.appendToolbarItem(wrap);
      bar.insertBefore(toolbar, bar.querySelector(':scope > .bottom-toolbar'));
    };
    const inspectorView = UI.InspectorView.InspectorView.maybeGetInspectorViewInstance();
    const addWhenShown = async () => {
      const selected = inspectorView?.tabbedPane.selectedTabId;
      try {
        if (selected === 'elements') {
          await addElementsToolbar();
        } else if (selected === 'console') {
          await addConsoleButtons();
        } else if (selected === 'sources') {
          await addSourcesToggle();
        }
      } catch {
      }
    };
    inspectorView?.tabbedPane.addEventListener(UI.TabbedPane.Events.TabSelected, () => void addWhenShown().catch(() => {}));
    void addWhenShown().catch(() => {});

    // Context menus: the items join any menu opened over the Elements tree or the Console's messages.
    const show = UI.ContextMenu.ContextMenu.prototype.show;
    UI.ContextMenu.ContextMenu.prototype.show = function() {
      try {
        const target = UI.UIUtils.deepElementFromEvent(this.event);
        const inElements = target?.closest?.('.elements-tree-outline, .elements-disclosure') ||
            target?.getRootNode?.().host?.closest?.('#elements-content');
        const inConsole = !inElements && (target?.closest?.('.console-view, .console-message-wrapper') ||
                                          target?.getRootNode?.().host?.closest?.('.console-view'));
        if (inElements || inConsole) {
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
