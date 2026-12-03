// A native task editor with explicit tab references, using the same window's responder and a local suggestion overlay.
import AppKit
import SwiftUI

public struct AgentMentionInput: View {
    @Binding var text: String
    @Binding var selectedTabs: [AgentTabInfo]
    let draft: AgentMentionDraft
    let tabs: [AgentTabInfo]
    let currentTabID: UUID?
    @Binding var isFocused: Bool
    let placeholder: String
    let onSubmit: () -> Void
    let onEmptyArrow: ((Int) -> Bool)?
    let onEscape: (() -> Bool)?
    @StateObject private var state = AgentMentionInputState()

    public init(text: Binding<String>, selectedTabs: Binding<[AgentTabInfo]>, draft: AgentMentionDraft, tabs: [AgentTabInfo], currentTabID: UUID? = nil,
                isFocused: Binding<Bool>, placeholder: String = "", onSubmit: @escaping () -> Void,
                onEmptyArrow: ((Int) -> Bool)? = nil, onEscape: (() -> Bool)? = nil) {
        _text = text
        _selectedTabs = selectedTabs
        self.draft = draft
        self.tabs = tabs
        self.currentTabID = currentTabID
        _isFocused = isFocused
        self.placeholder = placeholder.isEmpty ? localized("Describe the task. Use @ to add a tab.") : placeholder
        self.onSubmit = onSubmit
        self.onEmptyArrow = onEmptyArrow
        self.onEscape = onEscape
    }

    public var body: some View {
        AgentMentionEditor(text: $text, selectedTabs: $selectedTabs, draft: draft, tabs: tabs, currentTabID: currentTabID,
                           isFocused: $isFocused, placeholder: placeholder, state: state,
                           onSubmit: onSubmit, onEmptyArrow: onEmptyArrow, onEscape: onEscape)
            .frame(height: state.height)
            .overlay(alignment: .top) {
                if state.isOpen {
                    mentionList
                        .offset(y: -listHeight - 6)
                }
            }
            .zIndex(state.isOpen ? 10 : 0)
    }

    private var listHeight: CGFloat { state.matches.isEmpty ? 44 : CGFloat(min(4, state.matches.count) * 44 + 12) }

    private var mentionList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if state.matches.isEmpty {
                        Text(localized("No matching tabs"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    ForEach(Array(state.matches.enumerated()), id: \.element.id) { index, tab in
                        Button { state.choose?(tab) } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(AgentMentionDocument.title(of: tab)).font(.system(size: 12))
                                    Text(tab.url?.absoluteString ?? "").font(.system(size: 11)).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if tab.id == currentTabID { Text(localized("Current Tab")).font(.system(size: 11)).foregroundStyle(.secondary) }
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 44)
                            .contentShape(Rectangle())
                            .background(index == state.selected ? Color.primary.opacity(0.07) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .onHover { if $0, state.selected != index { state.selected = index } }
                        .accessibilityAddTraits(index == state.selected ? .isSelected : [])
                        .id(index)
                    }
                }
                .padding(6)
            }
            .onChange(of: state.selected) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
        .frame(height: listHeight)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.1), lineWidth: 1))
        .shadow(color: .black.opacity(0.15), radius: 12, y: 4)
        .accessibilityLabel(localized("Tabs to Attach"))
    }
}

@MainActor final class AgentMentionInputState: ObservableObject {
    @Published var height: CGFloat = 17
    @Published var isOpen = false
    @Published var matches: [AgentTabInfo] = []
    @Published var selected = 0
    var choose: ((AgentTabInfo) -> Void)?

    /// A representable refresh must settle without publishing the same state back into SwiftUI.
    func show(_ matches: [AgentTabInfo], selected: Int) {
        if self.matches != matches { self.matches = matches }
        if self.selected != selected { self.selected = selected }
        if !isOpen { isOpen = true }
    }

    func hide() {
        if isOpen { isOpen = false }
    }
}

private struct AgentMentionEditor: NSViewRepresentable {
    @Environment(\.isEnabled) private var isEnabled
    @Binding var text: String
    @Binding var selectedTabs: [AgentTabInfo]
    let draft: AgentMentionDraft
    let tabs: [AgentTabInfo]
    let currentTabID: UUID?
    @Binding var isFocused: Bool
    let placeholder: String
    let state: AgentMentionInputState
    let onSubmit: () -> Void
    let onEmptyArrow: ((Int) -> Bool)?
    let onEscape: (() -> Bool)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> AgentMentionScrollView {
        let scroll = AgentMentionScrollView()
        let editor = scroll.editor
        editor.string = text
        editor.delegate = context.coordinator
        editor.placeholder = placeholder
        editor.isEditable = isEnabled
        editor.keyHandler = { [weak coordinator = context.coordinator] event in coordinator?.handle(event) ?? false }
        editor.focusChanged = { [weak coordinator = context.coordinator] focused in coordinator?.setFocus(focused) }
        scroll.didLayout = { [weak coordinator = context.coordinator] in coordinator?.measure() }
        context.coordinator.editor = editor
        state.choose = { [weak coordinator = context.coordinator] tab in coordinator?.choose(tab) }
        editor.wantsFocus = isFocused && isEnabled
        return scroll
    }

    func updateNSView(_ scroll: AgentMentionScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let editor = scroll.editor
        editor.placeholder = placeholder
        editor.isEditable = isEnabled
        if editor.string != text, !editor.hasMarkedText() {
            coordinator.replaceExternalText(text)
        }
        coordinator.document.retain(selectedTabs)
        editor.wantsFocus = isFocused && isEnabled
        editor.requestFocus()
        editor.needsDisplay = true
        DispatchQueue.main.async { [weak coordinator] in coordinator?.refresh(publishText: false) }
    }

    static func dismantleNSView(_ scroll: AgentMentionScrollView, coordinator: Coordinator) {
        coordinator.isMounted = false
        scroll.editor.wantsFocus = false
        scroll.editor.delegate = nil
        scroll.editor.keyHandler = nil
        scroll.editor.focusChanged = nil
        scroll.didLayout = nil
        coordinator.parent.state.choose = nil
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AgentMentionEditor
        var document: AgentMentionDocument {
            get { parent.draft.document }
            set { parent.draft.document = newValue }
        }
        weak var editor: AgentMentionTextView?
        var isMounted = true
        private var active: AgentMentionDocument.Query?
        private var dismissedQuery: AgentMentionDocument.Query?
        private var isReplacing = false

        init(_ parent: AgentMentionEditor) {
            self.parent = parent
            super.init()
            document.update(parent.text)
            document.retain(parent.selectedTabs)
        }

        func textDidChange(_ notification: Notification) {
            dismissedQuery = nil
            refresh(publishText: true)
        }
        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
            guard !isReplacing, let replacementString else { return true }
            document.update(textView.string)
            document.replace(in: affectedCharRange, with: replacementString)
            return true
        }
        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isReplacing else { return }
            refresh(publishText: false)
        }

        func replaceExternalText(_ text: String) {
            guard let editor else { return }
            isReplacing = true
            document.update(text)
            editor.string = text
            editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            isReplacing = false
        }

        func setFocus(_ focused: Bool) {
            guard isMounted else { return }
            if !focused { parent.state.hide(); active = nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isMounted, let editor = self.editor,
                      (editor.window?.firstResponder === editor) == focused else { return }
                if self.parent.isFocused != focused { self.parent.isFocused = focused }
            }
        }

        func refresh(publishText: Bool) {
            guard isMounted, let editor, !isReplacing else { return }
            document.update(editor.string)
            if publishText, parent.text != editor.string { parent.text = editor.string }
            if parent.selectedTabs != document.selectedTabs { parent.selectedTabs = document.selectedTabs }
            measure()
            editor.needsDisplay = true
            guard editor.isEditable, !editor.hasMarkedText(), editor.window?.firstResponder === editor,
                  let query = document.query(at: editor.selectedRange()) else {
                parent.state.hide()
                active = nil
                return
            }
            // Publishing the closed state redraws SwiftUI; that redraw must not reopen the same dismissed query.
            guard query != dismissedQuery else { parent.state.hide(); return }
            dismissedQuery = nil
            let changedQuery = active?.range.location != query.range.location || active?.text != query.text
            active = query
            let matches = AgentMentionDocument.matches(query.text, tabs: parent.tabs, currentTabID: parent.currentTabID)
            let selected = changedQuery ? 0 : min(parent.state.selected, max(0, matches.count - 1))
            parent.state.show(matches, selected: selected)
        }

        func measure() {
            guard isMounted, let editor, let manager = editor.layoutManager, let container = editor.textContainer else { return }
            manager.ensureLayout(for: container)
            let inset = editor.textContainerInset.height * 2
            let maximumHeight = ceil(manager.defaultLineHeight(for: editor.font ?? .systemFont(ofSize: 13)) * 8) + inset
            let height = min(maximumHeight, max(17, ceil(manager.usedRect(for: container).height) + inset))
            guard parent.state.height != height else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isMounted, self.editor != nil, self.parent.state.height != height else { return }
                self.parent.state.height = height
            }
        }

        func choose(_ tab: AgentTabInfo) {
            guard let editor, editor.isEditable, !editor.hasMarkedText(), parent.tabs.contains(where: { $0.showsSameDocument(as: tab) }) else { return }
            document.update(editor.string)
            guard let query = document.query(at: editor.selectedRange()),
                  AgentMentionDocument.matches(query.text, tabs: parent.tabs, currentTabID: parent.currentTabID).contains(where: { $0.showsSameDocument(as: tab) }),
                  let caret = document.insert(tab, at: editor.selectedRange()) else { refresh(publishText: false); return }
            let replacement = (document.text as NSString).substring(with: NSRange(location: query.range.location, length: caret.location - query.range.location))
            isReplacing = true
            editor.insertText(replacement, replacementRange: query.range)
            editor.setSelectedRange(caret)
            isReplacing = false
            parent.state.hide()
            active = nil
            editor.window?.makeFirstResponder(editor)
            refresh(publishText: true)
        }

        func handle(_ event: NSEvent) -> Bool {
            guard let editor, editor.isEditable, !editor.hasMarkedText() else { return false }
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            if event.keyCode == 53 {
                if parent.state.isOpen {
                    dismissedQuery = document.query(at: editor.selectedRange())
                    parent.state.hide()
                    active = nil
                    return true
                }
                return parent.onEscape?() ?? false
            }
            if modifiers.isEmpty, parent.state.isOpen {
                if event.keyCode == 125 || event.keyCode == 126 {
                    let count = parent.state.matches.count
                    if count > 0 { parent.state.selected = (parent.state.selected + (event.keyCode == 125 ? 1 : -1) + count) % count }
                    return true
                }
                if event.keyCode == 36 || event.keyCode == 76 || (event.keyCode == 48 && !parent.state.matches.isEmpty) {
                    if parent.state.matches.indices.contains(parent.state.selected) {
                        choose(parent.state.matches[parent.state.selected])
                        return true
                    }
                    // With no tab to choose, Return sends the text as written, as "@" followed by words that are no tab's name.
                    dismissedQuery = document.query(at: editor.selectedRange())
                    parent.state.hide()
                    active = nil
                    parent.onSubmit()
                    return true
                }
            }
            if event.keyCode == 48, modifiers.subtracting(.shift).isEmpty {
                parent.state.hide()
                if modifiers.contains(.shift) { editor.window?.selectPreviousKeyView(editor) } else { editor.window?.selectNextKeyView(editor) }
                return true
            }
            guard modifiers.isEmpty else { return false }
            if editor.string.isEmpty, event.keyCode == 125 || event.keyCode == 126,
               parent.onEmptyArrow?(event.keyCode == 125 ? 1 : -1) == true { return true }
            if event.keyCode == 36 || event.keyCode == 76 { parent.onSubmit(); return true }
            return false
        }
    }
}

@MainActor final class AgentMentionScrollView: NSScrollView {
    let editor = AgentMentionTextView()
    var didLayout: (() -> Void)?

    init() {
        super.init(frame: .zero)
        drawsBackground = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        editor.isRichText = false
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.font = .systemFont(ofSize: 13)
        editor.textColor = .labelColor
        editor.insertionPointColor = .labelColor
        editor.textContainerInset = .zero
        editor.textContainer?.lineFragmentPadding = 0
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.containerSize = NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude)
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.setAccessibilityLabel(localized("Task"))
        documentView = editor
        editor.unregisterDraggedTypes()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        didLayout?()
    }
}

@MainActor final class AgentMentionTextView: NSTextView {
    var placeholder = ""
    var wantsFocus = false
    var keyHandler: ((NSEvent) -> Bool)?
    var focusChanged: ((Bool) -> Void)?

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); requestFocus() }

    func requestFocus() {
        guard wantsFocus, let window, window.firstResponder !== self else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window, self.wantsFocus else { return }
            window.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { focusChanged?(true) }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result { wantsFocus = false; focusChanged?(false) }
        return result
    }

    override func keyDown(with event: NSEvent) {
        // A Return that commits marked text belongs to the input method, not the task's submit action.
        if !hasMarkedText(), keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    override func paste(_ sender: Any?) {
        if !pasteFiles(from: .general) { super.paste(sender) }
    }

    func pasteFiles(from pasteboard: NSPasteboard) -> Bool {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !files.isEmpty else { return false }
        insertText(files.map(AgentDropText.path).joined(separator: "\n"), replacementRange: selectedRange())
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty else { return }
        (placeholder as NSString).draw(in: bounds.insetBy(dx: textContainerInset.width, dy: textContainerInset.height),
                                      withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor])
    }
}
