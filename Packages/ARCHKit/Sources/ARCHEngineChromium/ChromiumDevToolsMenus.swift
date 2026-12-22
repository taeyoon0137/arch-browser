// The part of Chromium's developer tools that shows its context menus as native menus, and the calls into the front-end's command menu. Both talk to `DevToolsCommands.js`, which runs in the front-end, through the page's DevTools session: the app can read a value from the front-end only by asking for it.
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

extension ChromiumDevTools {
    /// The script that asks the front-end for the commands that match `query`: a promise of JSON, an array of `{id, title, section, shortcut}`.
    @MainActor static func commandsScript(query: String, limit: Int) -> String {
        "window.__archDevToolsCommandMenu?.search(\(ChromiumDevToolsFrontend.javaScriptString(query)), \(max(1, limit)))"
    }

    @MainActor static func runCommandScript(_ id: String) -> String {
        "(async () => (await window.__archDevToolsCommandMenu?.run(\(ChromiumDevToolsFrontend.javaScriptString(id)))) ? 'done' : '')()"
    }

    /// The commands in the front-end's JSON, in its order; nil for anything that is not a list. A command whose entry does not say whether it shows something counts as showing, so that the app opens the tools for it.
    static func commands(fromJSON json: String) -> [EngineDevToolsCommand]? {
        guard let data = json.data(using: .utf8), let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return list.compactMap { entry in
            guard let id = entry["id"] as? String, let title = entry["title"] as? String, !id.isEmpty, !title.isEmpty else { return nil }
            return EngineDevToolsCommand(id: id, title: title, section: entry["section"] as? String ?? "", shortcut: entry["shortcut"] as? String ?? "",
                                         actionID: entry["action"] as? String ?? "", requiresVisibleTools: entry["needsTools"] as? Bool ?? true)
        }
    }
}

/// Listing and running the commands while the tools are closed. The tools start out of sight for a search (`prepareCommandSearch`), their view stays in `stagedView` and is unknown to the app, and the search ends them (`endCommandSearch`) unless the app opened them in view meanwhile or they were open before.
extension ChromiumDevTools {
    /// How many times, and how far apart, a call looks again for a front-end that is still starting: about three and a half seconds in all.
    private static let startRetries = 24
    private static let startDelay: TimeInterval = 0.15
    /// How long staged tools stay after a command ran in them, so that its effect, such as a reload the front-end sends, is out before the tools close.
    private static let finishGrace: TimeInterval = 1
    /// How long staged tools stay without a call, in case the app never ends its search.
    private static let idleLimit: TimeInterval = 120

    func prepareCommandSearch(colorTokens: EngineColorTokens) {
        guard !isDiscarded else { return }
        searchSession += 1
        isSearching = true
        restageAttempts = 0
        searchColorTokens = colorTokens
        lastActivity = Date()
        guard listsCommands else { return }
        // Tools that are open, staged, or closing stay as they are: a closing one is staged again once it has closed.
        stage(colorTokens: colorTokens)
        watchIdle(session: searchSession)
    }

    func endCommandSearch() {
        guard isSearching else { return }
        isSearching = false
        searchSession += 1
        commandTicket += 1
        closeStagedWhenIdle()
    }

    /// Closes staged tools once no search wants them and no command runs in them, a moment after the last command.
    private func closeStagedWhenIdle() {
        guard isStaged, !isSearching, pendingRuns == 0 else { return }
        let remaining = lastStagedRun.map { Self.finishGrace - Date().timeIntervalSince($0) } ?? 0
        guard remaining > 0 else { return closeStagedTools() }
        let session = searchSession
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining) { [weak self] in
            guard let self, !self.isSearching, self.searchSession == session, self.pendingRuns == 0 else { return }
            self.closeStagedTools()
        }
    }

    private func watchIdle(session: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleLimit) { [weak self] in
            guard let self, self.isSearching, self.searchSession == session, !self.isDiscarded else { return }
            if Date().timeIntervalSince(self.lastActivity) >= Self.idleLimit, self.pendingRuns == 0 {
                // No new tools open until the next call asks for them.
                self.restageAttempts = 3
                self.closeStagedTools()
            }
            self.watchIdle(session: session)
        }
    }

    func commands(matching query: String, limit: Int, completion: @escaping ([EngineDevToolsCommand]?) -> Void) {
        guard !isDiscarded, listsCommands, isSearching || isOpen else { return completion(nil) }
        lastActivity = Date()
        commandTicket += 1
        let ticket = commandTicket
        let session = searchSession
        let tracked = isSearching
        let script = MainActor.assumeIsolated { Self.commandsScript(query: query, limit: limit) }
        // Only a search's calls give way to a newer call or the search's end; tools open without one answer each call.
        evaluate(script, waitsForStart: tracked, isStale: { [weak self] in
            guard let self else { return true }
            return tracked && (self.searchSession != session || self.commandTicket != ticket)
        }) { json in
            completion(json.flatMap(Self.commands(fromJSON:)))
        }
    }

    func runCommand(_ id: String, completion: @escaping (Bool) -> Void) {
        guard !isDiscarded, listsCommands, isSearching || hasTools else { return completion(false) }
        lastActivity = Date()
        let script = MainActor.assumeIsolated { Self.runCommandScript(id) }
        pendingRuns += 1
        // The app ends its search as it runs a command, so the search's end does not stale the run: it keeps the staged tools until the command has run.
        evaluate(script, waitsForStart: true, isStale: { false }) { [weak self] value in
            completion(value == "done")
            guard let self else { return }
            self.pendingRuns -= 1
            if self.isStaged { self.lastStagedRun = Date() }
            self.closeStagedWhenIdle()
        }
    }

    /// Runs `script` in the front-end and passes the string it answers, or nil. A front-end that is still starting answers nothing at first, so a call that waits for it asks again a bounded number of times until one answer comes.
    private func evaluate(_ script: String, waitsForStart: Bool, isStale: @escaping () -> Bool, attempt: Int = 0, completion: @escaping (String?) -> Void) {
        if isDiscarded || isStale() { return completion(nil) }
        let retry = { [weak self] in
            guard let self, waitsForStart, !self.isStageReady, attempt < Self.startRetries else { return completion(nil) }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.startDelay) { [weak self] in
                guard let self else { return completion(nil) }
                self.evaluate(script, waitsForStart: waitsForStart, isStale: isStale, attempt: attempt + 1, completion: completion)
            }
        }
        if waitsForStart, !hasTools, isSearching { stage(colorTokens: searchColorTokens) }
        guard hasTools else { return retry() }
        evaluateInFrontend(script) { [weak self] value in
            guard let self, !self.isDiscarded, !isStale() else { return completion(nil) }
            guard let value else { return retry() }
            self.isStageReady = true
            completion(value)
        }
    }
}
