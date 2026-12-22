// Device Preview in Chromium's developer tools in Arch: a toggle beside Select an Element, where the front-end puts its
// own device toolbar button when it can dock, which Arch's tools in a view cannot. The engine runs this script in the
// front-end's main frame after DevToolsExpand.js. It builds on the front-end's own modules, so it runs only while the
// app's flags allow (`window.__archDevicePreviewButton`).
//
// The toggle reaches the app through the inspected page: Arch's engine adapter opens a world named
// `ARCHDevicePreviewBridge` in the page's main frame with its own DevTools client, binds `__archDevicePreview` there,
// which reports to that client alone, and keeps `__archDevicePreviewOn` there in step with the preview. The page's own
// scripts cannot reach that world. The toggle calls the binding in that world and reads the state from it.
(() => {
  if (window.__archDevToolsDevicePreview || window.__archDevicePreviewButton !== true) {
    return;
  }
  window.__archDevToolsDevicePreview = true;

  const load = path => import(new URL(path, document.baseURI).href);
  const text = {devicePreview: 'Device Preview', ...(window.__archDevToolsStrings ?? {})};
  const world = 'ARCHDevicePreviewBridge';

  const install = async () => {
    const [UI, SDK] = await Promise.all([load('./ui/legacy/legacy.js'), load('./core/sdk/sdk.js')]);
    let view = null;
    for (let tries = 0; tries < 600 && !(view = UI.InspectorView.InspectorView.maybeGetInspectorViewInstance()); tries++) {
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    const toolbar = view?.tabbedPane?.leftToolbar?.();
    if (!toolbar) {
      return;
    }
    // Select an Element arrives with the toolbar's own items, which load after the tabs.
    for (let tries = 0; tries < 100 && !toolbar.items?.length; tries++) {
      await new Promise(resolve => setTimeout(resolve, 100));
    }

    // The bridge world's context in the page's main frame, the newest one when the page opened it more than once.
    const bridge = () => {
      const target = SDK.TargetManager.TargetManager.instance().primaryPageTarget();
      const contexts = target?.model(SDK.RuntimeModel.RuntimeModel)?.executionContexts() ?? [];
      const context = contexts.filter(context => context.name === world).pop();
      return context && target ? {target, context} : null;
    };
    const evaluate = async expression => {
      const found = bridge();
      if (!found) {
        return null;
      }
      const response = await found.target.runtimeAgent().invoke_evaluate({expression, contextId: found.context.id, returnByValue: true});
      return response?.result?.value ?? null;
    };

    const toggle = new UI.Toolbar.ToolbarToggle(text.devicePreview, 'devices', undefined, undefined, false);
    toggle.addEventListener(UI.Toolbar.ToolbarButton.Events.CLICK, () => {
      toggle.setToggled(!toggle.isToggled());
      void evaluate(`globalThis.__archDevicePreview?.('toggle'), true`).catch(() => {});
    });
    toolbar.appendToolbarItem(toggle);
    // Right after Select an Element, before the separator that follows it, where the front-end's own device button goes.
    const first = toolbar.items?.[0];
    if (first && first !== toggle && first.element?.parentNode === toggle.element.parentNode) {
      first.element.after(toggle.element);
      toolbar.items.splice(toolbar.items.indexOf(toggle), 1);
      toolbar.items.splice(1, 0, toggle);
    }
    // The front-end keeps room for its own two buttons only while it can dock.
    toolbar.style.minWidth = '69px';

    // The preview also turns on and off from the app, so the toggle follows the state the app keeps in the bridge world.
    // DevTools' own device mode hides its size overlay (e.g. 402px × 754px) on resize; Arch's preview does too, on its target only.
    let overlayTarget = null;
    const setOverlay = (target, shown) => {
      try {
        target?.model(SDK.OverlayModel.OverlayModel)?.setShowViewportSizeOnResize(shown);
      } catch {}
    };
    const syncOverlay = on => {
      if (on === null) {
        return;
      }
      const target = on ? SDK.TargetManager.TargetManager.instance().primaryPageTarget() : null;
      if (overlayTarget && overlayTarget !== target) {
        setOverlay(overlayTarget, true);
        overlayTarget = null;
      }
      if (target && target !== overlayTarget) {
        setOverlay(target, false);
        overlayTarget = target;
      }
    };

    const refresh = async () => {
      const on = await evaluate('globalThis.__archDevicePreviewOn === true').catch(() => null);
      syncOverlay(on);
      if (on !== null && on !== toggle.isToggled()) {
        toggle.setToggled(on);
      }
    };
    setInterval(() => void refresh(), 700);
    void refresh();
  };

  void install().catch(error => console.warn('Arch developer tools:', error));
})();
