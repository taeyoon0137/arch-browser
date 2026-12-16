// Arch's own card for a question about a whole window, in place of the system's alerts and sheets: Delete Persona, a Persona's name, the quit confirmations, Clear History, a terminal program that would stop, and the like. It draws as a tab's prompt card does (`PromptCard`): the opaque window background surface, a first row that names Arch, the title, the message, fields, and buttons with the default one prominent. Return presses the default button and never a destructive one, Escape and ⌘. the cancel button, and VoiceOver moves to the title as the card takes the focus.
// Over a window, the card dims the whole window and takes its clicks, and a window's cards show one at a time, oldest first. A browser window draws its cards in its own view (`WindowCardLayer` in `BrowserWindowController`), so a page's view never covers them; any other window gets a layer over its content view while a card shows. Without a window, as when Arch quits with no window open, the card shows alone in a small panel of its own in the middle of the screen.
// A card ends once: with the user's answer, or without one (nil) when its window closes or `WindowCards.dismissAll()` ends it, as at quit. The print, save, and open panels stay the system's.
import AppKit
import Combine
import SwiftUI

/// A question that Arch asks about a whole window. Buttons go left to right, the default one last.
public struct WindowCard {
    /// The identifier of the cancel button that `confirm`, `notice`, and `textInput` add.
    public static let cancelID = "cancel"
    /// The identifier of the button that `confirm`, `notice`, and `textInput` add to act.
    public static let actionID = "action"
    /// The identifier of the text field that `textInput` adds.
    public static let textFieldID = "text"

    /// One button. The answer names it by `id`.
    public struct Button {
        public var id: String
        public var title: String
        /// Drawn in the destructive style; Return never presses it.
        public var isDestructive: Bool
        /// A field that must hold more than spaces before the button acts, as Create needs a Persona's name.
        public var requiredFieldID: String?

        public init(id: String, title: String, isDestructive: Bool = false, requiredFieldID: String? = nil) {
            self.id = id
            self.title = title
            self.isDestructive = isDestructive
            self.requiredFieldID = requiredFieldID
        }
    }

    /// A field that the user fills in or picks from before answering.
    public struct Field {
        public enum Kind {
            /// A text field that starts with this text, which is selected as the field takes the focus.
            case text(String)
            /// A pop-up button with these options that starts at `selected`. The answer gives the chosen index (`WindowCardAnswer.choice(_:)`).
            case choice([String], selected: Int)
        }

        public var id: String
        /// The field's name, shown above it and read by VoiceOver.
        public var label: String
        public var kind: Kind
        /// Whether the label shows above the field. A text field that starts empty can show it as its placeholder instead.
        public var showsLabel: Bool

        public init(id: String, label: String, kind: Kind, showsLabel: Bool = true) {
            self.id = id
            self.label = label
            self.kind = kind
            self.showsLabel = showsLabel
        }
    }

    /// The color of the symbol's tile beside the title.
    public enum Tint {
        case accent, destructive, warning, neutral
    }

    public var title: String
    public var message: String?
    /// An SF Symbol on a tinted tile beside the title, or nil for none.
    public var symbol: String?
    public var tint: Tint
    public var fields: [Field]
    public var buttons: [Button]
    /// The button Return presses, unless it is destructive. With one button, that one.
    public var defaultButtonID: String?
    /// The button Escape and ⌘. press. With one button, that one.
    public var cancelButtonID: String?

    public init(title: String, message: String? = nil, symbol: String? = nil, tint: Tint = .accent, fields: [Field] = [], buttons: [Button],
                defaultButtonID: String? = nil, cancelButtonID: String? = nil) {
        self.title = title
        self.message = message
        self.symbol = symbol
        self.tint = tint
        self.fields = fields
        self.buttons = buttons
        self.defaultButtonID = defaultButtonID
        self.cancelButtonID = cancelButtonID
    }

    /// Cancel and `action`. Return presses `action`, or for a destructive one Cancel, as the tab's Clear Site Data card does, so that a key alone never destroys anything.
    public static func confirm(title: String, message: String?, action: String, isDestructive: Bool = false, symbol: String? = nil, fields: [Field] = []) -> WindowCard {
        WindowCard(title: title, message: message, symbol: symbol, tint: isDestructive ? .destructive : .accent, fields: fields,
                   buttons: [Button(id: cancelID, title: localized("Cancel")), Button(id: actionID, title: action, isDestructive: isDestructive)],
                   defaultButtonID: isDestructive ? cancelID : actionID, cancelButtonID: cancelID)
    }

    /// A notice with one OK button, which Return and Escape both press.
    public static func notice(title: String, message: String?, symbol: String? = "exclamationmark.triangle.fill") -> WindowCard {
        WindowCard(title: title, message: message, symbol: symbol, tint: .warning, buttons: [Button(id: actionID, title: localized("OK"))],
                   defaultButtonID: actionID, cancelButtonID: actionID)
    }

    /// One text field that starts with `value`, Cancel, and `action`, which stays dimmed while the field holds only spaces.
    public static func textInput(title: String, message: String?, label: String, value: String, action: String) -> WindowCard {
        WindowCard(title: title, message: message, fields: [Field(id: textFieldID, label: label, kind: .text(value), showsLabel: !value.isEmpty)],
                   buttons: [Button(id: cancelID, title: localized("Cancel")), Button(id: actionID, title: action, requiredFieldID: textFieldID)],
                   defaultButtonID: actionID, cancelButtonID: cancelID)
    }

    /// The card as a prompt card draws it, headed by Arch's name and icon.
    func promptContent(appIcon: NSImage?) -> PromptContent {
        let promptFields = fields.map { field -> PromptField in
            switch field.kind {
            case let .text(value):
                return PromptField(id: field.id, kind: .text, label: field.label, initialValue: value, showsLabel: field.showsLabel)
            case let .choice(options, selected):
                let index = options.indices.contains(selected) ? selected : 0
                return PromptField(id: field.id, kind: .choice(options), label: field.label, initialValue: String(index), showsLabel: field.showsLabel)
            }
        }
        let firstTextField = fields.first { if case .text = $0.kind { true } else { false } }
        var content = PromptContent(kind: .windowQuestion,
                                    identity: PromptIdentity(icon: appIcon.map(PromptIcon.image) ?? .symbol("macwindow"), name: "Arch", isSecure: false),
                                    glyph: symbol.map { .symbol($0, tint: tint.promptTint, label: title) },
                                    title: title, message: message, fields: promptFields, focusedFieldID: firstTextField?.id,
                                    buttons: buttons.map { PromptButton(id: $0.id, title: $0.title, isDestructive: $0.isDestructive, requiredFieldID: $0.requiredFieldID) },
                                    defaultButtonID: defaultButtonID, cancelButtonID: cancelButtonID)
        content.wrapsTitle = true
        return content
    }
}

private extension WindowCard.Tint {
    var promptTint: PromptTint {
        switch self {
        case .accent: .accent
        case .destructive: .destructive
        case .warning: .warning
        case .neutral: .neutral
        }
    }
}

/// The button the user chose and what the fields held.
public struct WindowCardAnswer: Equatable {
    public let buttonID: String
    public let fieldValues: [String: String]

    public init(buttonID: String, fieldValues: [String: String] = [:]) {
        self.buttonID = buttonID
        self.fieldValues = fieldValues
    }

    /// The text field's text without surrounding spaces and new lines.
    public func text(_ field: String = WindowCard.textFieldID) -> String {
        (fieldValues[field] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The index of the option chosen in a pop-up field.
    public func choice(_ field: String) -> Int? {
        fieldValues[field].flatMap(Int.init)
    }

    /// Whether the user chose `WindowCard.actionID`.
    public var isAction: Bool { buttonID == WindowCard.actionID }
}

/// One shown or waiting card, which ends its card by `dismiss()` without an answer.
@MainActor public final class WindowCardHandle {
    let id: UUID
    weak var queue: WindowCardQueue?

    init(id: UUID, queue: WindowCardQueue) {
        self.id = id
        self.queue = queue
    }

    /// Ends the card without the user; its completion gets nil.
    public func dismiss() {
        queue?.finish(id, with: nil)
    }
}

/// Shows window cards over windows, or in a panel without one.
@MainActor public enum WindowCards {
    /// Each window's cards, by window: the layer a browser window draws, or one put over another window's content view.
    private static var queues: [ObjectIdentifier: WeakQueue] = [:]
    /// The cards that show without a window.
    static private(set) var panelQueue: WindowCardQueue?
    static private(set) var panel: WindowCardPanel?

    private struct WeakQueue {
        weak var queue: WindowCardQueue?
        /// The window, which tells a queue of a closed window apart from one of a new window at the same address.
        weak var window: NSWindow?
    }

    /// The queue that shows `window`'s cards now.
    private static func registeredQueue(of window: NSWindow) -> WindowCardQueue? {
        guard let entry = queues[ObjectIdentifier(window)], entry.window === window else { return nil }
        return entry.queue
    }

    /// Shows `card` over `window`, after the window's earlier cards, or in a panel of its own when there is no window, or a window without a layer of its own is not on screen, and calls `completion` once with the answer, or with nil when the card ended without the user.
    /// `inFront` shows the card before the window's or the panel's earlier cards, as a quit question does, which the others then wait behind.
    @discardableResult
    public static func show(_ card: WindowCard, on window: NSWindow?, inFront: Bool = false, completion: @escaping (WindowCardAnswer?) -> Void) -> WindowCardHandle {
        let queue = queue(for: window)
        let content = card.promptContent(appIcon: NSApp?.applicationIconImage)
        let id = queue.add(content, inFront: inFront, completion: completion)
        queue.chromeLock?.lock()
        if queue === panelQueue {
            showPanel()
        } else if let window = queue.window, let host = queue.host {
            // A layer in a cover window over a SwiftUI window or sheet takes the keys in that window, which comes in front of the one it covers.
            let keys = host.window ?? window
            if keys !== window, window.isKeyWindow || NSApp.keyWindow == nil { keys.makeKey() }
            // The keys go to the card's layer at once, before the card takes them, so Return never reaches the view under it, as a terminal's program.
            if !queue.holdsFocus(keys.firstResponder) { keys.makeFirstResponder(host) }
        }
        return WindowCardHandle(id: id, queue: queue)
    }

    /// Shows `card` as `show(_:on:completion:)` does and returns its answer, or nil when it ended without the user.
    public static func ask(_ card: WindowCard, on window: NSWindow?) async -> WindowCardAnswer? {
        await withCheckedContinuation { continuation in
            show(card, on: window) { continuation.resume(returning: $0) }
        }
    }

    /// Whether a card shows or waits over `window`, which keeps a sheet or another card from showing there.
    public static func isShowing(on window: NSWindow?) -> Bool {
        guard let window else { return false }
        return registeredQueue(of: window)?.current != nil
    }

    /// Whether a menu command runs now: one that acts on `window` waits while a card shows over it; one of `windowIndependent`, which acts on the app or opens a window of its own, goes on (`AppDelegate.validateMenuItem`).
    public static func allowsCommand(_ action: Selector, on window: NSWindow?, windowIndependent: Set<Selector>) -> Bool {
        windowIndependent.contains(action) || !isShowing(on: window)
    }

    /// Whether a card shows without a window.
    public static var isShowingPanel: Bool { panelQueue?.current != nil }

    /// Ends every card without the user, as when Arch quits.
    public static func dismissAll() {
        for queue in queues.values.compactMap(\.queue) { queue.dismissAll() }
        panelQueue?.dismissAll()
    }

    /// Notes the window whose `host` draws `queue`, which a browser window's content does as it joins its window.
    static func register(_ queue: WindowCardQueue, for window: NSWindow, host: WindowCardHostView? = nil) {
        queues = queues.filter { $0.value.queue != nil && $0.value.window != nil }
        queues[ObjectIdentifier(window)] = WeakQueue(queue: queue, window: window)
        queue.host = host ?? queue.host
        queue.attach(to: window)
    }

    private static func queue(for window: NSWindow?) -> WindowCardQueue {
        // A window's own layer shows its cards, which wait while it is hidden or minimized. A window that stays registered after it closes, as Settings does, gives its cards to the panel until it shows again, so that they show rather than wait unseen.
        if let window, let queue = registeredQueue(of: window) {
            if window.isVisible { queue.windowIsClosed = false }
            return queue.windowIsClosed ? panelQueue ?? makePanelQueue() : queue
        }
        guard let window, window.isVisible, let content = window.contentView else { return panelQueue ?? makePanelQueue() }
        // A window without a layer of its own gets one over its content view while its cards show.
        let queue = WindowCardQueue()
        let overlay = WindowCardHostView(queue: queue)
        overlay.frame = content.bounds
        overlay.autoresizingMask = [.width, .height]
        content.addSubview(overlay, positioned: .above, relativeTo: nil)
        // A SwiftUI content view, as a SwiftUI sheet's, keeps no layer for an AppKit view added over it, so the layer would take clicks and keys but never draw; it goes in a cover window over the window instead.
        var cover: WindowCardCoverWindow?
        if content.layer != nil, let layer = overlay.layer, layer.superlayer == nil {
            overlay.removeFromSuperview()
            cover = WindowCardCoverWindow(over: window, host: overlay)
        }
        register(queue, for: window, host: overlay)
        // The title bar's close button and the toolbar, which lie outside the content view, wait with the window.
        let chrome = WindowChromeLock(window: window)
        queue.chromeLock = chrome
        queue.onEmpty = { [weak queue, weak overlay, weak window] in
            chrome.unlock()
            if let cover {
                // Clicks reach the window again while the last card leaves, and the window takes back its keys.
                cover.ignoresMouseEvents = true
                if cover.isKeyWindow { window?.makeKey() }
            }
            // The last card leaves first.
            DispatchQueue.main.asyncAfter(deadline: .now() + PromptMotion.departureDuration(reduceMotion: false)) {
                guard let queue, queue.current == nil else { return }
                overlay?.removeFromSuperview()
                cover?.remove()
                if let window, registeredQueue(of: window) === queue { queues[ObjectIdentifier(window)] = nil }
                // The cover window holds the layer, whose queue holds this closure, which holds the cover window; the queue is done.
                queue.onEmpty = nil
            }
        }
        return queue
    }

    private static func makePanelQueue() -> WindowCardQueue {
        let queue = WindowCardQueue()
        queue.onEmpty = {
            panel?.orderOut(nil)
            panel = nil
        }
        panelQueue = queue
        return queue
    }

    /// Shows the panel in the middle of the screen with the pointer, in front of other apps' windows, as a quit confirmation needs.
    private static func showPanel() {
        guard let panelQueue else { return }
        let panel = panel ?? WindowCardPanel(queue: panelQueue)
        let isNew = Self.panel == nil
        Self.panel = panel
        if isNew {
            panel.fitToContent()
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: visible.midX - panel.frame.width / 2, y: visible.midY - panel.frame.height / 2 + visible.height / 8))
            }
            panelQueue.attach(to: panel)
        }
        // A question of the app's comes in front of every window, also another app's, and takes the keys.
        NSApp?.activate(ignoringOtherApps: true)
        panel.orderFrontRegardless()
        panel.makeKey()
    }
}

/// One window's cards, oldest first, of which the oldest shows.
@MainActor final class WindowCardQueue: ObservableObject {
    struct Entry {
        let state: PromptState
        let completion: (WindowCardAnswer?) -> Void
    }

    @Published private(set) var entries: [Entry] = []
    /// Each change gives the shown card the focus, as a click on the dimming does.
    @Published var focusRequests = 0
    /// Runs when the last card has ended.
    var onEmpty: (() -> Void)?
    private(set) weak var window: NSWindow?
    /// The view that draws the cards, which takes the keys as a card shows.
    weak var host: WindowCardHostView?
    /// The title bar and toolbar of a window whose content view the cards cover, which wait while a card shows.
    var chromeLock: WindowChromeLock?
    /// What had the window's keys before the queue's first card, which takes them back once the queue is empty. A card that follows another keeps it, and never takes a card's own view in its place.
    private(set) weak var previousResponder: NSResponder?
    private var closeObserver: NSObjectProtocol?
    /// Whether the window closed and has not shown since, as Settings, which stays registered after Close; its cards then show in the panel rather than wait unseen.
    var windowIsClosed = false

    deinit {
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
    }

    /// Whether `responder` lies inside the cards' own views, as a card's field or its layer.
    func holdsFocus(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView else { return responder is WindowCardPanel }
        return sequence(first: view, next: \.superview).contains { $0 is WindowCardHostView || $0.window is WindowCardPanel }
    }

    /// The card that shows now.
    var current: PromptState? { entries.first?.state }

    /// Adds a card after the others, or `inFront` before them, where it shows at once and the card that showed waits again with what it holds.
    func add(_ content: PromptContent, inFront: Bool = false, completion: @escaping (WindowCardAnswer?) -> Void) -> UUID {
        if previousResponder == nil, let responder = window?.firstResponder, !holdsFocus(responder), !(responder is WindowCardPanel) {
            // A text field edits through the window's field editor, which leaves the view tree with the focus, so the field itself takes it back.
            if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSResponder {
                previousResponder = field
            } else {
                previousResponder = responder
            }
        }
        let state = PromptState(tabID: UUID(), content: content)
        if inFront {
            entries.insert(Entry(state: state, completion: completion), at: 0)
        } else {
            entries.append(Entry(state: state, completion: completion))
        }
        return state.id
    }

    /// Watches the window the cards show on, whose closing ends them without the user.
    func attach(to window: NSWindow) {
        guard self.window !== window else { return }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        self.window = window
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.windowIsClosed = true
                self?.dismissAll()
            }
        }
    }

    /// Ends the card `id` with the user's answer, or without one for nil. A card ends once.
    func finish(_ id: UUID, with answer: PromptAnswer?) {
        guard let index = entries.firstIndex(where: { $0.state.id == id }) else { return }
        let entry = entries.remove(at: index)
        // The window is free again before the answer runs, so an answer that closes the window, as the terminal's does, finds its close button enabled.
        if entries.isEmpty {
            restoreFocus()
            onEmpty?()
        }
        entry.completion(answer.map { WindowCardAnswer(buttonID: $0.buttonID, fieldValues: $0.fieldValues) })
    }

    /// Ends every card without the user, oldest first.
    func dismissAll() {
        for entry in entries { finish(entry.state.id, with: nil) }
    }

    /// Return on the shown card: its default button, unless that is destructive or waits for a field's text (`PromptKeys`).
    func pressReturn() {
        press(current.flatMap { PromptKeys.returnButton(in: $0.content) })
    }

    /// Escape or ⌘. on the shown card: its cancel button.
    func pressEscape() {
        press(current.flatMap { PromptKeys.escapeButton(in: $0.content) })
    }

    private func press(_ id: PromptButton.ID?) {
        guard let state = current, let id, PromptKeys.canPress(id, in: state.content, fieldValues: state.fieldValues, isArmed: true) else { return }
        finish(state.id, with: PromptAnswer(buttonID: id, fieldValues: state.fieldValues))
    }

    /// Gives the keys back to what had them before the first card, while it is still in the window, once the queue is still empty on the next turn of the main queue: a card that follows at once keeps the first card's responder for later.
    private func restoreFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, entries.isEmpty, let window, let responder = previousResponder else { return }
            previousResponder = nil
            if let view = responder as? NSView, view.window !== window { return }
            window.makeFirstResponder(responder)
        }
    }
}

/// The dimming over a whole window and its shown card in the middle, which `BrowserWindowController` puts over a browser window's view and `WindowCards` over another window's content view.
struct WindowCardLayer: View {
    @ObservedObject var queue: WindowCardQueue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let current = queue.current
        GeometryReader { proxy in
            ZStack {
                if current != nil {
                    PromptScrim(cornerRadius: 0, onMouseDown: { queue.focusRequests += 1 })
                        .transition(.opacity)
                }
                if let current {
                    PromptCard(state: current, width: PromptLayout.cardWidth(inPaneWidth: proxy.size.width),
                               maxHeight: PromptLayout.maximumHeight(inPaneHeight: proxy.size.height), isFocusedPane: true, isArriving: true,
                               takesFocusOnAppear: true, focusRequests: queue.focusRequests, onFocusChange: { _ in },
                               onAnswer: { queue.finish(current.id, with: $0) })
                        .accessibilityAddTraits(.isModal)
                        .id(current.id)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
                        .zIndex(1)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(PromptMotion.arrival(reduceMotion: reduceMotion), value: current?.id)
        }
        .ignoresSafeArea()
        .allowsHitTesting(current != nil)
    }
}

/// The view that draws a window's cards over its content. It takes clicks only while a card shows, so a card that is leaving, whose dimming still fades, never takes the click meant for the window under it.
final class WindowCardHostView: NSHostingView<WindowCardLayer> {
    let queue: WindowCardQueue

    convenience init(queue: WindowCardQueue) {
        self.init(rootView: WindowCardLayer(queue: queue))
    }

    required init(rootView: WindowCardLayer) {
        queue = rootView.queue
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        queue.current == nil ? nil : super.hitTest(point)
    }

    /// The layer holds the window's keys while a card shows, so that typing reaches neither the page nor a terminal's program under it.
    override var acceptsFirstResponder: Bool { queue.current != nil }
}

/// A browser window's content, or another window's whose content is SwiftUI, as Settings' and onboarding's: its own view, and over it the view that draws the window's cards, above everything the window's view holds, the sidebar, the toolbar's area, and the pages included, so a card dims and blocks the whole window. A window whose content view is an `NSHostingView` needs it: the hosting view keeps no layer for an AppKit view added over it, so a card layer added there takes clicks and keys but never draws.
public final class WindowCardContainerController: NSViewController {
    private let content: NSViewController
    private let queue: WindowCardQueue
    /// Whether the window's close button and toolbar items wait while a card shows, as for a window that is not a browser window, whose closing nothing else holds back.
    private let locksChrome: Bool

    init(content: NSViewController, queue: WindowCardQueue, locksChrome: Bool = false) {
        self.content = content
        self.queue = queue
        self.locksChrome = locksChrome
        super.init(nibName: nil, bundle: nil)
    }

    /// `content` with a card layer of its own over it, for a window that is not a browser window.
    public convenience init(content: NSViewController) {
        self.init(content: content, queue: WindowCardQueue(), locksChrome: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override public func loadView() {
        addChild(content)
        let contentView = content.view
        let container = WindowCardContainerView(frame: contentView.frame)
        contentView.frame = container.bounds
        contentView.autoresizingMask = [.width, .height]
        container.addSubview(contentView)
        let overlay = WindowCardHostView(queue: queue)
        overlay.frame = container.bounds
        overlay.autoresizingMask = [.width, .height]
        container.overlay = overlay
        container.locksChrome = locksChrome
        container.addSubview(overlay)
        view = container
    }
}

/// While a card shows, only the card answers key equivalents within the window, so the window's own shortcuts wait; the menus still validate theirs (`WindowCards.isShowing(on:)`).
final class WindowCardContainerView: NSView {
    weak var overlay: WindowCardHostView?
    var locksChrome = false

    /// The window's cards belong to it as soon as the view joins it, before anything can ask, so a window has one queue.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, let overlay else { return }
        WindowCards.register(overlay.queue, for: window, host: overlay)
        if locksChrome, overlay.queue.chromeLock == nil {
            let chrome = WindowChromeLock(window: window)
            overlay.queue.chromeLock = chrome
            overlay.queue.onEmpty = { chrome.unlock() }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let overlay, overlay.queue.current != nil else { return super.performKeyEquivalent(with: event) }
        return overlay.performKeyEquivalent(with: event)
    }
}

/// Disables a window's close button and toolbar items while a card shows over a window whose content view the card's layer covers, and enables them again after.
@MainActor final class WindowChromeLock {
    private weak var window: NSWindow?
    private var disabledItems: [NSToolbarItem] = []
    private var closeWasEnabled = false
    private var isLocked = false

    init(window: NSWindow) {
        self.window = window
    }

    func lock() {
        guard !isLocked, let window else { return }
        isLocked = true
        let close = window.standardWindowButton(.closeButton)
        closeWasEnabled = close?.isEnabled ?? false
        close?.isEnabled = false
        for item in window.toolbar?.items ?? [] where item.isEnabled {
            item.autovalidates = false
            item.isEnabled = false
            disabledItems.append(item)
        }
    }

    func unlock() {
        guard isLocked else { return }
        isLocked = false
        if closeWasEnabled { window?.standardWindowButton(.closeButton)?.isEnabled = true }
        closeWasEnabled = false
        for item in disabledItems {
            item.isEnabled = true
            item.autovalidates = true
        }
        disabledItems = []
    }
}

/// The small panel that shows a card without a window: only the card, on a clear background, sized to it.
final class WindowCardPanel: NSPanel {
    /// The room around the card for its shadow.
    static let margin: CGFloat = 28
    private var resizing: AnyCancellable?

    init(queue: WindowCardQueue) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: PromptLayout.preferredWidth + Self.margin * 2, height: 200), styleMask: [.borderless],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .modalPanel
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: WindowCardPanelContent(queue: queue))
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        // The next card takes its own size, around the same middle.
        resizing = queue.$entries.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            let center = NSPoint(x: frame.midX, y: frame.midY)
            fitToContent()
            setFrameOrigin(NSPoint(x: center.x - frame.width / 2, y: center.y - frame.height / 2))
        }
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Takes the size of its card.
    func fitToContent() {
        guard let contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let size = contentView.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        setContentSize(size)
    }
}

/// A borderless, see-through child window over a window whose content view cannot hold the card layer, which it holds instead, at the window's size.
final class WindowCardCoverWindow: NSWindow {
    private var resizeObserver: NSObjectProtocol?

    init(over window: NSWindow, host: NSView) {
        super.init(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        appearance = window.effectiveAppearance
        host.frame = NSRect(origin: .zero, size: window.frame.size)
        host.autoresizingMask = [.width, .height]
        contentView = host
        setFrame(window.frame, display: false)
        window.addChildWindow(self, ordered: .above)
        // A child window moves with its window; it takes the window's new size itself.
        resizeObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                self.setFrame(window.frame, display: true)
            }
        }
    }

    override var canBecomeKey: Bool { true }

    /// Leaves the window it covers.
    func remove() {
        if let resizeObserver { NotificationCenter.default.removeObserver(resizeObserver) }
        resizeObserver = nil
        parent?.removeChildWindow(self)
        orderOut(nil)
    }
}

/// A panel's card, with room for its shadow.
private struct WindowCardPanelContent: View {
    @ObservedObject var queue: WindowCardQueue

    var body: some View {
        ZStack {
            if let current = queue.current {
                PromptCard(state: current, width: PromptLayout.preferredWidth, maxHeight: (NSScreen.main?.visibleFrame.height ?? 600) * 0.7,
                           isFocusedPane: true, isArriving: true, takesFocusOnAppear: true, focusRequests: queue.focusRequests,
                           onFocusChange: { _ in }, onAnswer: { queue.finish(current.id, with: $0) })
                    .accessibilityAddTraits(.isModal)
                    .id(current.id)
            }
        }
        .padding(WindowCardPanel.margin)
        .fixedSize()
    }
}

// MARK: SwiftUI

public extension View {
    /// Shows the card that `card` makes over the view's window, or in a panel without one, while `isPresented` is true, in place of an alert or a confirmation dialog. The answer, or nil for a card that ended without the user, goes to `onAnswer`, and `isPresented` turns false; turning it false first ends the card without an answer.
    func windowCard(isPresented: Binding<Bool>, card: @escaping () -> WindowCard, onAnswer: @escaping (WindowCardAnswer?) -> Void) -> some View {
        windowCard(item: Binding<Bool?>(get: { isPresented.wrappedValue ? true : nil }, set: { isPresented.wrappedValue = $0 ?? false }),
                   card: { _ in card() }, onAnswer: { _, answer in onAnswer(answer) })
    }

    /// Shows the card that `card` makes for `item` over the view's window while `item` is set, and passes `onAnswer` the item the card showed with its answer, then clears `item`.
    func windowCard<Item>(item: Binding<Item?>, card: @escaping (Item) -> WindowCard, onAnswer: @escaping (Item, WindowCardAnswer?) -> Void) -> some View {
        modifier(WindowCardPresenter(item: item, card: card, onAnswer: onAnswer))
    }
}

/// Shows a window card while its item is set, over the window the view is in. An item that another replaces, without turning nil between, ends its card without an answer and shows the new one; an identifiable item's identity and the card's words tell items apart (`WindowCard.presentationKey`).
private struct WindowCardPresenter<Item>: ViewModifier {
    @Binding var item: Item?
    let card: (Item) -> WindowCard
    let onAnswer: (Item, WindowCardAnswer?) -> Void
    @State private var presentation = WindowCardPresentation()

    func body(content: Content) -> some View {
        content
            .background(WindowCardWindowReader(box: presentation).allowsHitTesting(false))
            .onChange(of: item.map(key(for:)), initial: true) { _, key in
                update(key: key)
            }
    }

    /// The card's words, and an identifiable item's identity, which tell items apart.
    private func key(for item: Item) -> String {
        let identity = (item as? any Identifiable).map { "\(String(describing: $0.id))\u{1F}" } ?? ""
        return identity + card(item).presentationKey
    }

    private func update(key: String?) {
        guard key != presentation.key else { return }
        // The new key first, so the card that ends here knows it was replaced.
        presentation.key = key
        presentation.end()
        guard let key, let shown = item else { return }
        let presentation = presentation
        let item = $item
        presentation.show { window in
            WindowCards.show(card(shown), on: window) { answer in
                // A card that a new item replaced leaves the new item in place.
                guard presentation.key == key else { return onAnswer(shown, answer) }
                presentation.handle = nil
                presentation.key = nil
                item.wrappedValue = nil
                onAnswer(shown, answer)
            }
        }
    }
}

/// The window a presenting view is in, and the card it shows there.
@MainActor final class WindowCardPresentation {
    weak var window: NSWindow? {
        didSet { if window != nil { showPending() } }
    }
    var handle: WindowCardHandle?
    /// The shown card's words, which tell a new item from the same one.
    var key: String?
    private var pending: ((NSWindow?) -> WindowCardHandle)?

    /// Shows the card over the view's window. A view that has not joined its window yet, as in the update that sets the item first, waits for it until the main queue's next turn, then shows in a panel of its own.
    func show(_ make: @escaping (NSWindow?) -> WindowCardHandle) {
        if let window {
            handle = make(window)
            return
        }
        pending = make
        DispatchQueue.main.async { [weak self] in
            guard let self, let pending else { return }
            self.pending = nil
            handle = pending(window)
        }
    }

    private func showPending() {
        guard let pending else { return }
        self.pending = nil
        handle = pending(window)
    }

    /// Ends the shown card without an answer, or forgets one that waits for the window.
    func end() {
        pending = nil
        let handle = handle
        self.handle = nil
        handle?.dismiss()
    }
}

extension WindowCard {
    /// The card's words, which tell one presented card from another.
    var presentationKey: String {
        ([title, message ?? ""] + buttons.map(\.title) + fields.map { "\($0.id)=\($0.label)" }).joined(separator: "\u{1F}")
    }
}

/// Tells the presentation the window its view is in. A modifier on a view of several rows, as on a form's section, puts a reader behind each row, and a row that leaves its window, as one that scrolls out of a form does, keeps the window the others are in, so that only a reader that joins a window sets it.
struct WindowCardWindowReader: NSViewRepresentable {
    let box: WindowCardPresentation

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.box = box
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.box = box
        if let window = view.window { box.window = window }
    }

    final class ReaderView: NSView {
        var box: WindowCardPresentation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { box?.window = window }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
