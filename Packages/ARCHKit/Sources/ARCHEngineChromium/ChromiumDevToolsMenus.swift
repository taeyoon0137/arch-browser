// The part of Chromium's developer tools that shows its context menus as native menus. It talks to `DevToolsCommands.js`, which runs in the front-end, through the page's DevTools session: the app can read a value from the front-end only by asking for it.
import AppKit
import ARCHEngine

/// Shows the context menu that the tools' front-end opens on a right click as a native menu. The engine draws no native menu for tools inside a view, so the front-end draws its own ("soft") menus (`DevToolsFrontend.js`). With the additions on, `DevToolsCommands.js` holds back a context menu that a right click opened instead of drawing it and keeps its items for the app to take, and shows it itself if the app has not taken it within half a second, so a click this class never sees (the keyboard's menu key, tools in a window it does not watch) still gets its menu. Menus that a toolbar's button opens stay the front-end's own.
@MainActor
final class ChromiumDevToolsContextMenu {
    private weak var view: NSView?
    private var monitor: Any?
    /// Counts right clicks and view changes, so that a menu that belongs to an earlier click is not shown.
    private var clicks = 0
    private let evaluate: (String, @escaping (String?) -> Void) -> Void

    init(evaluate: @escaping (String, @escaping (String?) -> Void) -> Void) {
        self.evaluate = evaluate
    }

    deinit {
        // Only removal is needed here, and `NSEvent.removeMonitor` is safe from any thread.
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    /// Watches right clicks in `view`, or stops watching when it is nil.
    func setView(_ view: NSView?) {
        self.view = view
        clicks += 1
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        guard view != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.mouseDown(event) }
            return event
        }
    }

    private func mouseDown(_ event: NSEvent) {
        guard let view, let window = view.window, event.window === window else { return }
        // A click with Control is a right click on a Mac.
        guard event.type == .rightMouseDown || event.modifierFlags.contains(.control) else { return }
        guard let content = window.contentView, let frame = content.superview,
              let hit = content.hitTest(frame.convert(event.locationInWindow, from: nil)), hit === view || hit.isDescendant(of: view) else { return }
        clicks += 1
        let click = clicks
        let point = view.convert(event.locationInWindow, from: nil)
        // One call that the front-end answers when it holds a menu back, or with nothing after a moment, so nothing polls.
        evaluate("window.__archDevToolsContextMenu?.take() ?? ''") { [weak self] json in
            guard let self, let json, let menu = Self.parse(json) else { return }
            if click == self.clicks, self.view?.window != nil {
                self.show(menu, at: point)
            } else {
                // The click is stale or the tools left their window: the front-end still holds the menu, so tell it that the menu closed.
                self.close(menu, choosing: nil)
            }
        }
    }

    /// What the front-end holds back: the menu's token, which names it in the front-end, and its items.
    struct Menu: Equatable {
        var token: Int
        var items: [Item]
    }

    struct Item: Equatable {
        enum Kind: String { case item, separator, subMenu, checkbox }
        var kind: Kind
        var id: Int
        var label: String
        var isEnabled: Bool
        var isChecked: Bool
        var items: [Item]
    }

    /// The menu in the front-end's JSON, or nil for anything else, including an empty menu.
    static func parse(_ json: String) -> Menu? {
        guard let data = json.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["token"] as? Int, let items = object["items"] as? [[String: Any]] else { return nil }
        let parsed = items.compactMap(item(from:))
        guard parsed.contains(where: { $0.kind != .separator }) else { return nil }
        return Menu(token: token, items: parsed)
    }

    private static func item(from object: [String: Any]) -> Item? {
        guard let kind = (object["type"] as? String).flatMap(Item.Kind.init(rawValue:)) else { return nil }
        let children = (object["items"] as? [[String: Any]])?.compactMap(item(from:)) ?? []
        // A sub-menu without items has nothing to open.
        if kind == .subMenu, !children.contains(where: { $0.kind != .separator }) { return nil }
        return Item(kind: kind, id: object["id"] as? Int ?? -1, label: object["label"] as? String ?? "", isEnabled: object["enabled"] as? Bool ?? true,
                    isChecked: object["checked"] as? Bool ?? false, items: children)
    }

    private func show(_ menu: Menu, at point: NSPoint) {
        guard let view, view.window != nil else { return }
        let chooser = Chooser()
        let native = Self.nativeMenu(for: menu.items, chooser: chooser)
        native.popUp(positioning: nil, at: point, in: view)
        close(menu, choosing: chooser.chosen)
    }

    /// The menu closed: the front-end closes it first, as its own menu does, and then runs the item that was chosen, if any. The front-end keeps no menu once it reloaded, which answers false and changes nothing.
    private func close(_ menu: Menu, choosing id: Int?) {
        let choice = id.map(String.init) ?? "null"
        evaluate("window.__archDevToolsContextMenu?.choose(\(menu.token), \(choice)) ? 'done' : ''") { _ in }
    }

    /// Picks what the user chose, which `NSMenu` reports through its items' actions as the menu closes.
    private final class Chooser: NSObject {
        var chosen: Int?
        @objc func pick(_ sender: NSMenuItem) { chosen = sender.tag }
    }

    static func nativeMenu(for items: [Item], title: String = "", chooser: AnyObject) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.autoenablesItems = false
        for item in items {
            switch item.kind {
            case .separator:
                // Two separators in a row, or one at an edge, are noise: the front-end tidies its own the same way.
                if let last = menu.items.last, !last.isSeparatorItem { menu.addItem(.separator()) }
            case .item, .checkbox:
                let entry = NSMenuItem(title: item.label, action: #selector(Chooser.pick(_:)), keyEquivalent: "")
                entry.target = chooser
                entry.tag = item.id
                entry.isEnabled = item.isEnabled
                entry.state = item.isChecked ? .on : .off
                menu.addItem(entry)
            case .subMenu:
                let entry = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
                entry.isEnabled = item.isEnabled
                entry.submenu = nativeMenu(for: item.items, title: item.label, chooser: chooser)
                menu.addItem(entry)
            }
        }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
        return menu
    }
}
