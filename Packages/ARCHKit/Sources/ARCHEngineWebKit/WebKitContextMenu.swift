// Shows the app's context menu on the WebKit engine. WebKit builds its own menu for each click; the adapter keeps only the editing and spelling items and Copy Image, which WebKit runs itself, marks them for the UI delegate, adds macOS's text items that `EngineTextMenuItems` builds for both engines, and learns the clicked link, image, selection, and password field from a script in its own content world.
import AppKit
import ARCHEngine
import WebKit

/// Reports the element under a context click. It runs in its own content world, so pages cannot read or replace it. A field counts as a password field, as Chromium counts it, while it is one or masks its text with `-webkit-text-security`, and from then on: the script remembers a field that was one when it got the focus or when the page changed its type, as a page does to show a password.
final class WebKitContextMenuScript: NSObject, WKScriptMessageHandler {
    static let world = WKContentWorld.world(name: "ARCHContextMenu")
    static let handlerName = "archContextMenu"
    static let source = """
    const archPasswordFields = new WeakSet();
    let archContextMedia = null;
    let archImportTarget = null;
    const archMediaAtClick = (event) => {
      const path = event.composedPath();
      for (const node of path) if (node instanceof HTMLMediaElement) return node;
      const target = path[0];
      if (!target) return null;
      return (\(EngineContextMenuMedia.hitTestFunction)).call(target, event.clientX, event.clientY, true, false);
    };
    const archIsPasswordField = (node) => {
      if (archPasswordFields.has(node) || (node instanceof HTMLInputElement && node.type === 'password')) return true;
      const isField = node instanceof HTMLInputElement || node instanceof HTMLTextAreaElement || (node instanceof HTMLElement && node.isContentEditable);
      return isField && !['', 'none'].includes(getComputedStyle(node).getPropertyValue('-webkit-text-security'));
    };
    window.addEventListener('focusin', (event) => {
      const target = event.composedPath()[0];
      if (archIsPasswordField(target)) archPasswordFields.add(target);
    }, true);
    new MutationObserver((records) => {
      for (const record of records) {
        if (record.target instanceof HTMLInputElement && record.oldValue?.toLowerCase() === 'password') archPasswordFields.add(record.target);
      }
    }).observe(document, { subtree: true, attributeFilter: ['type'], attributeOldValue: true });
    const archReportContext = (event) => {
      if (!event.isTrusted) return;
      let link = null, image = null, media = null, imageNode = null;
      const absolute = (value, node) => { try { return new URL(value, node.baseURI).href; } catch { return null; } };
      for (const node of event.composedPath()) {
        if (!(node instanceof Element)) continue;
        if (!link && (node.localName === 'a' || node.localName === 'area')) {
          const href = typeof node.href === 'object' ? node.href.baseVal : node.href;
          if (href) link = absolute(href, node);
        }
        if (!image && node instanceof HTMLImageElement) { image = node.currentSrc || node.src || null; imageNode = node; }
        if (!image && node instanceof SVGImageElement && node.href.baseVal) { image = absolute(node.href.baseVal, node); imageNode = node; }
        if (!image && node instanceof HTMLInputElement && node.type === 'image' && node.src) { image = node.src; imageNode = node; }
        if (!image && node instanceof HTMLObjectElement && node.data && node.type.startsWith('image/')) { image = node.data; imageNode = node; }
        if (!image && node instanceof HTMLAreaElement) {
          // An image map's area is not inside its image, so the image is found through the map's name.
          const map = node.closest('map');
          const name = map && (map.name || map.id);
          const owner = name && node.getRootNode().querySelector(`img[usemap="#${CSS.escape(name)}"]`);
          if (owner) { image = owner.currentSrc || owner.src || null; imageNode = owner; }
        }
        if (!media && node instanceof HTMLMediaElement) media = node.currentSrc || null;
      }
      archContextMedia = archMediaAtClick(event);
      if (archContextMedia) media = archContextMedia.currentSrc || archContextMedia.src || null;
      const mediaState = archContextMedia ?
        (\(EngineContextMenuMedia.hitTestFunction)).call(archContextMedia, 0, 0, false, true) : null;
      const password = archIsPasswordField(event.composedPath()[0]);
      // A file input, or a label of one, takes Continuity Camera's image as a file, and a text field that holds no password in a paste event; WebKit takes it in editable content itself.
      const clicked = event.composedPath()[0], clickedElement = clicked instanceof Element ? clicked : clicked?.parentElement;
      const clickedLabel = clickedElement?.closest('label');
      const isTextField = (clickedElement instanceof HTMLTextAreaElement ||
        (clickedElement instanceof HTMLInputElement && ['text', 'search', 'url', 'email', 'tel'].includes(clickedElement.type))) &&
        !clickedElement.readOnly && !clickedElement.disabled && !password;
      const imports = !!(clickedElement?.closest('input[type=file]') || clickedLabel?.control?.type === 'file' || isTextField);
      if (imports) archImportTarget = clickedElement;
      // The image's box in the top page's visual viewport, through the frames between that the script may read; null when a frame of another site lies between.
      let imageRect = null;
      if (image && imageNode) {
        try {
          const box = imageNode.getBoundingClientRect();
          let x = box.left, y = box.top, frameWindow = window;
          while (frameWindow !== frameWindow.top) {
            const frame = frameWindow.frameElement;
            if (!frame) throw new Error();
            const frameBox = frame.getBoundingClientRect();
            x += frameBox.left + frame.clientLeft; y += frameBox.top + frame.clientTop;
            frameWindow = frameWindow.parent;
          }
          const viewport = frameWindow.visualViewport, scale = viewport ? viewport.scale : 1;
          imageRect = [(x - (viewport ? viewport.offsetLeft : 0)) * scale, (y - (viewport ? viewport.offsetTop : 0)) * scale, box.width * scale, box.height * scale];
        } catch { imageRect = null; }
      }
      window.webkit.messageHandlers.\(handlerName).postMessage({ link, image, imageRect, media, mediaState, password, imports, selection: String(window.getSelection() ?? '') });
    };
    window.addEventListener('contextmenu', archReportContext, true);
    // Modifier clicks can bypass the DOM contextmenu event. Capture their media before WebKit opens its menu.
    window.addEventListener('mousedown', (event) => {
      if (event.button === 2 || (event.button === 0 && event.ctrlKey)) archReportContext(event);
    }, true);
    """

    /// Adds the script and its handler once per content controller; popups share their opener's.
    static func install(in controller: WKUserContentController) {
        guard !controller.userScripts.contains(where: { $0.source == source }) else { return }
        controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        controller.add(WebKitContextMenuScript(), contentWorld: world, name: handlerName)
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let webView = message.webView as? WebKitWebView else { return }
        func url(_ key: String) -> URL? { (body[key] as? String).flatMap(URL.init(engineString:)) }
        let selection = body["selection"] as? String
        let media = EngineContextMenuMedia(report: body["mediaState"])
        webView.pendingMediaFrame = media == nil ? nil : message.frameInfo
        webView.deviceImageFrame = body["imports"] as? Bool == true ? message.frameInfo : nil
        webView.pendingImageRect = (body["imageRect"] as? [Double]).flatMap { $0.count == 4 ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
        webView.pendingElement = EngineContextMenuElement(linkURL: url("link"), imageURL: url("image"), mediaURL: url("media"),
                                                          selectedText: selection?.isEmpty == false ? selection : nil, isInMainFrame: message.frameInfo.isMainFrame,
                                                          isPasswordField: body["password"] as? Bool == true, media: media)
    }
}

extension WebKitWebContents {
    func installContextMenu() {
        WebKitContextMenuScript.install(in: webView.configuration.userContentController)
    }

    /// Keeps WebKit's editing and spelling items and its Copy Image, which WebKit runs itself, adds macOS's text items aimed at `pageView` (the web view unless a test names another), opening at `location` in the tab's view, with `panels` (the system's unless a test names them), and lets the UI delegate build the rest, with the selection only when the click is on it. The text items take the place of WebKit's own Look Up, Translate, submenus, and Share…, and the tab adds Search with in the place of WebKit's, so that both engines show the same items. The menu is changed in place, because WebKit tracks the one it passed in. AppKit adds its own items, such as AutoFill and Services, because WebKit shows the menu as a context menu for the web view; they appear on Chromium's menu the same way.
    func prepareContextMenu(_ menu: NSMenu, for element: EngineContextMenuElement, at location: NSPoint = .zero, pageView: NSView? = nil,
                            panels: EngineTextMenuItems.Panels? = nil, mediaFrame: WKFrameInfo? = nil, imageRect: CGRect? = nil) {
        guard let uiDelegate, let kept = Self.keptContextMenuItems(of: menu, for: element) else { return }
        // AppKit's Continuity Camera items, which it adds where an object in the web view's responder chain takes an image, stay, after the tab's items.
        let imports = Self.deviceImportItems(of: menu)
        menu.removeAllItems()
        for item in kept {
            item.identifier = Self.contextMenuRoles[item.tag]
            item.image = nil
            menu.addItem(item)
        }
        var element = element
        // WebKit offers Paste only in editable content.
        if kept.contains(where: { $0.tag == 14 }) {
            element.isEditable = true
            let item = NSMenuItem(title: localized("Select All"), action: #selector(WebKitWebView.selectAllFromContextMenu(_:)), keyEquivalent: "")
            item.target = webView
            item.identifier = EngineContextMenuItem.selectAll
            item.isEnabled = true
            menu.addItem(item)
        }
        if element.imageURL != nil, let imageRect, let item = subjectItem(imageRect: imageRect) {
            menu.addItem(item)
            menu.addItem(item.textItem)
        }
        if let media = element.media {
            media.items { [weak webView] action in
                guard let webView else { return }
                webView.callAsyncJavaScript("return await (" + action.function + ").call(archContextMedia)", arguments: [:],
                                           in: mediaFrame, in: WebKitContextMenuScript.world, completionHandler: nil)
            }.forEach(menu.addItem)
        }
        element.selectedText = Self.selectionUnderClick(element, keptItems: kept)
        EngineTextMenuItems.items(for: element, pageView: pageView ?? webView, anchor: view, at: location, panels: panels).forEach(menu.addItem)
        uiDelegate.webContents(self, willShowContextMenuFor: element, menu: menu)
        if !imports.isEmpty, menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        imports.forEach(menu.addItem)
    }

    /// AppKit's Continuity Camera items in `menu`, which carry `NSMenuItem.importFromDeviceIdentifier`.
    static func deviceImportItems(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.filter { $0.identifier == NSMenuItem.importFromDeviceIdentifier }
    }

    /// Puts Continuity Camera's image into the file input or text field the menu opened on, in its frame.
    func insertDeviceImage(_ image: EngineDeviceImage, in frame: WKFrameInfo) {
        let arguments = EngineDeviceImageRequestor.arguments(for: image)
        webView.callAsyncJavaScript("return (" + EngineDeviceImage.insertFunction + ").call(archImportTarget, data, type, name)",
                                    arguments: ["data": arguments[0], "type": arguments[1], "name": arguments[2]],
                                    in: frame, in: WebKitContextMenuScript.world, completionHandler: nil)
    }

    /// Copy Subject, with Copy Text in Image, for the image whose box in the page, in CSS pixels of the visual viewport, is `imageRect`: VisionKit looks for the subject and the text in a snapshot of that box, which shows the image as the page draws it, whatever its address and from any frame the script can place. Nil when no part of the box is in view.
    func subjectItem(imageRect: CGRect) -> EngineSubjectMenuItem? {
        let zoom = webView.pageZoom
        let box = CGRect(x: imageRect.minX * zoom, y: imageRect.minY * zoom, width: imageRect.width * zoom, height: imageRect.height * zoom).intersection(webView.bounds)
        guard !box.isNull, box.width >= 1, box.height >= 1 else { return nil }
        return EngineSubjectMenuItem { [weak webView] completion in
            guard let webView else { return completion(nil) }
            let configuration = WKSnapshotConfiguration()
            configuration.rect = box
            configuration.afterScreenUpdates = false
            webView.takeSnapshot(with: configuration) { image, _ in completion(image) }
        }
    }

    /// The selection when the click is on it, as Chromium hands it (Blink's `IsSelected`), since the script reads the page's selection wherever the click is, as on a part of the page that a click cannot select, which keeps the selection. In a field, WebKit's right click has already selected the word under the click or set the caret there. Outside a field, WebKit's own hit test puts Copy (8) in its menu for a selection when the click is away from links, images, and media, which a capture of WebKit's menu on macOS 27.2 showed also for a click on the page away from the selection; a right click on a text link selects the link's text on both engines; and on an image or media the selection is dropped, since neither engine selects anything there.
    static func selectionUnderClick(_ element: EngineContextMenuElement, keptItems: [NSMenuItem]) -> String? {
        guard !element.isEditable else { return element.selectedText }
        guard element.imageURL == nil, element.mediaURL == nil, element.media == nil, element.linkURL != nil || keptItems.contains(where: { $0.tag == 8 }) else { return nil }
        return element.selectedText
    }

    /// The roles of the items WebKit runs itself, by tag. WebKit's tags are WebCore's menu actions; on macOS they equal the deprecated WebMenuItemTag values in the SDK's WebUIDelegate.h. Copy Image (6, `WebMenuItemTagCopyImageToClipboard`) is WebKit's own, which copies the image it loaded. Ignore Spelling (17) and Learn Spelling (18) are WebKit's own, which clear the word's marks; Ignore Spelling also keeps WebKit from marking the word again in the page.
    static let contextMenuRoles: [Int: NSUserInterfaceItemIdentifier] = [
        6: EngineContextMenuItem.copyImage,
        8: EngineContextMenuItem.copy, 13: EngineContextMenuItem.cut, 14: EngineContextMenuItem.paste,
        15: EngineContextMenuItem.spellingSuggestion, 16: EngineContextMenuItem.noSpellingSuggestions,
        17: EngineContextMenuItem.ignoreSpelling, 18: EngineContextMenuItem.learnSpelling,
    ]

    /// The items of WebKit's menu that the app's menu keeps: WebKit's own items with a role, in WebKit's order. Nil when WebKit's menu stays as it is: a menu without WebKit's own items, one with items a page element provides, and one whose element the script could not see.
    static func keptContextMenuItems(of menu: NSMenu, for element: EngineContextMenuElement) -> [NSMenuItem]? {
        // Compared only, never called.
        let forward = Selector(("forwardContextMenuAction:"))
        // A menu a page element provides, such as the playback speed and subtitles menu of video controls, uses WebCore's custom tags.
        func hasProvidedItems(_ menu: NSMenu) -> Bool {
            menu.items.contains { ($0.action == forward && (5000...5999).contains($0.tag)) || ($0.submenu.map(hasProvidedItems) ?? false) }
        }
        guard menu.items.contains(where: { $0.action == forward }), !hasProvidedItems(menu) else { return nil }
        // WebKit's Copy Link (3) and Copy Image (6) items show what its own hit test found. When the script could not see the element, as inside a closed shadow root, WebKit's menu stays rather than a menu that misses it.
        let tags = Set(menu.items.map(\.tag))
        if (tags.contains(3) && element.linkURL == nil) || (tags.contains(6) && element.imageURL == nil) { return nil }
        return menu.items.filter { $0.action == forward && contextMenuRoles[$0.tag] != nil }
    }
}
