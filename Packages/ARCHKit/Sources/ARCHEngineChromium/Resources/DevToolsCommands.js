// What Arch asks of Chromium's developer tools' front-end that only the front-end can answer: the items of a context
// menu that a right click opened, which Arch shows as a native menu. The engine runs this script in the front-end's
// main frame after DevToolsExpand.js. Arch reads from the front-end by evaluating an expression in it, so this script
// only keeps the answer ready. It builds on the front-end's modules, so it runs only while the app's flags allow
// (`window.__archDevToolsUsesFrontendModules`).
(() => {
  if (window.__archDevToolsCommandsInstalled || window.__archDevToolsUsesFrontendModules === false) {
    return;
  }
  window.__archDevToolsCommandsInstalled = true;

  const load = path => import(new URL(path, document.baseURI).href);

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
