// What Arch asks of Chromium's developer tools' front-end that only the front-end can answer: the commands of its own
// command menu (the list Quick Open shows after `>`), which Arch's command palette lists and runs for the tab being
// inspected, and the items of a context menu that a right click opened, which Arch shows as a native menu. The engine
// runs this script in the front-end's main frame after DevToolsExpand.js. Arch reads from the front-end by evaluating
// an expression in it, so this script only keeps the answers ready: it names no command of its own. It builds on the
// front-end's modules, so it runs only while the app's flags allow (`window.__archDevToolsUsesFrontendModules`).
(() => {
  if (window.__archDevToolsCommandsInstalled || window.__archDevToolsUsesFrontendModules === false) {
    return;
  }
  window.__archDevToolsCommandsInstalled = true;

  const load = path => import(new URL(path, document.baseURI).href);

  // Commands. Quick Open lists them through the front-end's own `CommandMenuProvider`: `attach()` collects the actions
  // that have a category, then the commands of `CommandMenu.instance()` that are available and not already listed
  // under the same title and category, and sorts them; `detach()` empties the list. Each call here makes a provider of
  // its own, attaches it for the call, and filters, ranks, and runs through its methods, so the list, its order, and
  // what running a command records are the front-end's. A command's key (`itemKeyAt`) names it across calls, and it
  // is looked up again for each call, so a command that is gone by the time it is run is not run.
  let modules = null;
  const withProvider = async use => {
    modules ??= Promise.all([load('./ui/legacy/components/quick_open/quick_open.js'), load('./core/platform/platform.js'), load('./ui/legacy/legacy.js')]);
    const [quickOpen, Platform, UI] = await modules;
    const provider = new quickOpen.CommandMenu.CommandMenuProvider();
    provider.attach();
    try {
      return await use(provider, Platform, UI);
    } finally {
      provider.detach();
    }
  };
  // Whether running a command shows something in the tools, from the command's own metadata and not its words. A
  // command that reveals a panel or the drawer says so (`isPanelOrDrawer`). Its `jslogContext` is the id of the view it
  // reveals or of the action it runs; a setting command's is neither and only changes the setting. Of the actions, those
  // that do their work without the tools showing are named here by id, and every other action counts as showing
  // something, so that one that opens a view is never run where no one sees it. A front-end that cannot say counts
  // as showing.
  const headlessActions = new Set([
    'inspector-main.reload', 'inspector-main.hard-reload', 'rendering.toggle-prefers-color-scheme', 'console.clear',
    'console.clear.history', 'network.clear', 'network.remove-all-network-request-blocking-patterns',
    'network-conditions.network-offline', 'network-conditions.network-low-end-mobile',
    'network-conditions.network-mid-tier-mobile', 'network-conditions.network-online', 'resources.clear',
    'resources.clear-incl-third-party-cookies', 'components.collect-garbage', 'emulation.capture-screenshot',
    'emulation.capture-full-height-screenshot',
  ]);
  const needsVisibleTools = (command, UI, viewIDs) => {
    try {
      if (command.isPanelOrDrawer) {
        return true;
      }
      const id = command.jslogContext;
      if (!viewIDs || viewIDs.has(id)) {
        return true;
      }
      return UI.ActionRegistry.ActionRegistry.instance().hasAction(id) ? !headlessActions.has(id) : false;
    } catch {
      return true;
    }
  };
  window.__archDevToolsCommandMenu = {
    // A promise of JSON: the commands that match the query as `{id, title, section, shortcut, action, needsTools}`, best first. They are
    // filtered (`filterRegex` on the key) and ranked (`itemScoreAt`, higher first, ties in list order) as the
    // front-end's list widget does.
    search: (query, limit) => withProvider((provider, Platform, UI) => {
      const text = provider.rewriteQuery(String(query ?? ''));
      const filter = text ? Platform.StringUtilities.filterRegex(text) : null;
      const found = [];
      for (let index = 0; index < provider.itemCount(); ++index) {
        if (!filter || filter.test(provider.itemKeyAt(index))) {
          found.push({index, score: provider.itemScoreAt(index, text)});
        }
      }
      found.sort((a, b) => b.score - a.score || a.index - b.index);
      let viewIDs = null;
      try {
        viewIDs = new Set(UI.ViewManager.ViewManager.instance().getRegisteredViewExtensions().map(view => view.viewId()));
      } catch {
      }
      return JSON.stringify(found.slice(0, Math.max(1, Number(limit) || 10)).map(({index}) => {
        // The provider keeps its commands in `commands`, which its TypeScript declares private.
        const command = provider.commands[index];
        return {
          id: provider.itemKeyAt(index),
          title: String(command.title),
          section: String(command.category),
          shortcut: String(command.shortcut ?? ''),
          action: String(provider.jslogContextAt(index) ?? ''),
          needsTools: needsVisibleTools(command, UI, viewIDs),
        };
      }));
    }),
    // Whether the command with that key was there to run. `selectItem` runs it as choosing it in Quick Open does.
    run: id => withProvider(provider => {
      for (let index = 0; index < provider.itemCount(); ++index) {
        if (provider.itemKeyAt(index) === id) {
          provider.selectItem(index, '');
          return true;
        }
      }
      return false;
    }),
  };

  // Context menus. A right click opens its menu through `ContextMenu.show()`, which draws a soft menu (DevToolsFrontend.js)
  // from the same items. When the click was a right click's, `SoftContextMenu.show()` keeps the menu back and publishes
  // its items, for Arch to take within half a second (`take`, which waits for the menu instead of being asked again
  // and again) and to answer with the item the user chose or none (`choose`). One that Arch does not take is drawn as
  // it was, as is every menu that a button opens, a menu with items of its own elements, and one that stays open.
  const armWindow = 600;
  const takeWindow = 500;
  const waitWindow = 450;
  let armedAt = -Infinity;
  let counter = 0;
  let held = null;
  let waiter = null;
  const takenMenus = new Map();
  const deliver = () => {
    const resolve = waiter;
    if (!resolve) {
      return;
    }
    waiter = null;
    const entry = held;
    if (!entry) {
      return resolve('');
    }
    held = null;
    clearTimeout(entry.timer);
    takenMenus.set(entry.token, entry);
    resolve(JSON.stringify({token: entry.token, items: entry.items}));
  };
  window.addEventListener('contextmenu', event => {
    const target = event.composedPath()[0];
    const field = target instanceof Element && (target.matches('input, textarea') || target.isContentEditable);
    const byMouse = event.button === 2 || (event.button === 0 && event.ctrlKey);
    armedAt = event.isTrusted && byMouse && !field ? performance.now() : -Infinity;
    if (armedAt === -Infinity && waiter) {
      // The click opens no menu for the app to show.
      const resolve = waiter;
      waiter = null;
      resolve('');
    }
  }, true);
  // The items as the app shows them, or null when one has an element of its own, which only the soft menu can draw.
  const describe = items => {
    const described = [];
    for (const item of Array.isArray(items) ? items : []) {
      if (item?.element) {
        return null;
      }
      const type = ['item', 'separator', 'subMenu', 'checkbox'].includes(item?.type) ? item.type : 'item';
      const children = type === 'subMenu' ? describe(item.subItems) : [];
      if (children === null) {
        return null;
      }
      described.push({
        type,
        id: Number.isInteger(item?.id) ? item.id : -1,
        label: String(item?.label ?? ''),
        enabled: item?.enabled !== false,
        checked: Boolean(item?.checked),
        items: children,
      });
    }
    return described;
  };
  const install = async () => {
    const UI = await load('./ui/legacy/legacy.js');
    const proto = UI.SoftContextMenu?.SoftContextMenu?.prototype;
    const show = proto?.show;
    if (typeof show !== 'function') {
      return;
    }
    proto.show = function(document, anchorBox) {
      const arrived = performance.now() - armedAt <= armWindow;
      if (!arrived || this.parentMenu || this.keepOpen || typeof this.itemSelectedCallback !== 'function') {
        return show.call(this, document, anchorBox);
      }
      armedAt = -Infinity;
      let items = null;
      try {
        items = describe(this.items);
      } catch {
      }
      // A menu whose items this front-end does not hand over this way has nothing for the app to show.
      if (!items || !items.some(item => item.type !== 'separator')) {
        return show.call(this, document, anchorBox);
      }
      const menu = this;
      const entry = {token: ++counter, items, menu, closed: false};
      // The front-end closes a menu through `discard()`, which calls `onMenuClosed` and which a menu that was never
      // drawn goes through as well; a menu closed that way is no longer for the app to show or answer.
      const onMenuClosed = menu.onMenuClosed;
      menu.onMenuClosed = function() {
        if (entry.closed) {
          return;
        }
        entry.closed = true;
        if (held === entry) {
          held = null;
          clearTimeout(entry.timer);
        }
        return onMenuClosed?.apply(this, arguments);
      };
      entry.timer = setTimeout(() => {
        if (held === entry) {
          held = null;
          show.call(menu, document, anchorBox);
        }
      }, takeWindow);
      held = entry;
      deliver();
    };
    window.__archDevToolsContextMenu = {
      // A promise of the held menu as JSON, taken once, or of an empty string when none comes within a moment.
      take() {
        return new Promise(resolve => {
          const earlier = waiter;
          waiter = resolve;
          earlier?.('');
          if (held) {
            return deliver();
          }
          setTimeout(() => {
            if (waiter === resolve) {
              waiter = null;
              resolve('');
            }
          }, waitWindow);
        });
      },
      // The user's choice: an item's id, or null when the menu closed without one. False for a menu that this
      // front-end no longer knows or has closed. As the soft menu does, it closes first and then runs the item.
      choose(token, id) {
        const entry = takenMenus.get(token);
        takenMenus.delete(token);
        if (!entry || entry.closed) {
          return false;
        }
        const menu = entry.menu;
        try {
          menu.onMenuClosed();
        } finally {
          if (Number.isInteger(id)) {
            menu.itemSelectedCallback(id);
          }
        }
        return true;
      },
    };
  };
  void install().catch(() => {});
})();
