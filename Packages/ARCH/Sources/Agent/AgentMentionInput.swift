// A native task editor with explicit tab references and a "/" skill list, using the same window's responder and a local suggestion overlay.
import AI
import AppKit
import Controls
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
    /// Command-Return: sends at once, ahead of a running turn; nil makes it Return's submit.
    let onSubmitNow: (() -> Void)?
    let onEmptyArrow: ((Int) -> Bool)?
    let onEscape: (() -> Bool)?
    let supportsGoal: Bool
    /// The skills a "/" at the start of the text offers (`AgentSkillChoices`), read when the list opens.
    let skills: () -> [AIAgentSkill]
    /// A tab's icon as the sidebar draws it (`AgentPanelActions.tabIcon`).
    let tabIcon: ((UUID) -> AnyView?)?
    /// Takes pasted files as attachments; nil pastes their paths into the text.
    let onPasteFiles: (([URL]) -> Void)?
    @StateObject private var state = AgentMentionInputState()

    public init(text: Binding<String>, selectedTabs: Binding<[AgentTabInfo]>, draft: AgentMentionDraft, tabs: [AgentTabInfo], currentTabID: UUID? = nil,
                isFocused: Binding<Bool>, placeholder: String = "", onSubmit: @escaping () -> Void, onSubmitNow: (() -> Void)? = nil,
                onEmptyArrow: ((Int) -> Bool)? = nil, onEscape: (() -> Bool)? = nil, supportsGoal: Bool = false, skills: @escaping () -> [AIAgentSkill] = { [] },
                tabIcon: ((UUID) -> AnyView?)? = nil, onPasteFiles: (([URL]) -> Void)? = nil) {
        _text = text
        _selectedTabs = selectedTabs
        self.draft = draft
        self.tabs = tabs
        self.currentTabID = currentTabID
        _isFocused = isFocused
        self.placeholder = placeholder.isEmpty ? localized("Describe the task. Use @ to add a tab.") : placeholder
        self.onSubmit = onSubmit
        self.onSubmitNow = onSubmitNow
        self.onEmptyArrow = onEmptyArrow
        self.onEscape = onEscape
        self.supportsGoal = supportsGoal
        self.skills = skills
        self.tabIcon = tabIcon
        self.onPasteFiles = onPasteFiles
    }

    public var body: some View {
        AgentMentionEditor(text: $text, selectedTabs: $selectedTabs, draft: draft, tabs: tabs, currentTabID: currentTabID,
                           isFocused: $isFocused, placeholder: placeholder, state: state,
                           onSubmit: onSubmit, onSubmitNow: onSubmitNow, onEmptyArrow: onEmptyArrow, onEscape: onEscape, supportsGoal: supportsGoal, skills: skills,
                           onPasteFiles: onPasteFiles)
            .frame(height: state.height)
            .overlay(alignment: .top) {
                if state.isOpen {
                    mentionList
                        .offset(y: -listHeight - 6)
                }
            }
            .zIndex(state.isOpen ? 10 : 0)
    }

    private var listHeight: CGFloat { state.count == 0 ? 44 : CGFloat(min(4, state.count) * 44 + 12) }

    private var mentionList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    if state.isSkillList {
                        skillRows
                    } else {
                        tabRows
                    }
                }
                .padding(6)
            }
            .onChange(of: state.selected) { _, index in proxy.scrollTo(index, anchor: .center) }
        }
        .frame(height: listHeight)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(ArchColor.edge, lineWidth: 1))
        .archShadow(.popoverList)
        .accessibilityLabel(state.isSkillList ? localized("Skills") : localized("Tabs to Attach"))
    }

    /// The "/" list: each skill's name and its description on one line, in the tab rows' sizes.
    @ViewBuilder private var skillRows: some View {
        if state.skillMatches.isEmpty {
            Text(localized("No matching skills"))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        ForEach(Array(state.skillMatches.enumerated()), id: \.element.name) { index, skill in
            Button { state.chooseSkill?(skill) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("/" + skill.name).font(.system(size: 12)).truncationMode(.middle)
                    Text(AgentSkillChoices.summary(skill.description)).font(.system(size: 11)).foregroundStyle(.secondary).truncationMode(.tail)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .frame(height: 44)
                .contentShape(Rectangle())
                // The highlighted row follows the keys and the pointer, so it takes the row's hover fill.
                .archRowFill(isHovering: index == state.selected)
            }
            .buttonStyle(.archPlain)
            .focusable(false)
            .onHover { if $0, state.selected != index { state.selected = index } }
            .accessibilityAddTraits(index == state.selected ? .isSelected : [])
            .id(index)
        }
    }

    /// The sidebar's tab icon at the sidebar's size: the page's icon, a spinner while it loads, or the globe.
    @ViewBuilder private func icon(of tab: AgentTabInfo) -> some View {
        Group {
            if let icon = tabIcon?(tab.id) {
                icon
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: 18, height: 18)
    }

    @ViewBuilder private var tabRows: some View {
                    if state.matches.isEmpty {
                        Text(localized("No matching tabs"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 32)
                    }
                    ForEach(Array(state.matches.enumerated()), id: \.element.id) { index, tab in
                        Button { state.choose?(tab) } label: {
                            HStack(spacing: 8) {
                                icon(of: tab)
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
                            // The highlighted row follows the keys and the pointer, so it takes the row's hover fill.
                .archRowFill(isHovering: index == state.selected)
                        }
                        .buttonStyle(.archPlain)
                        .focusable(false)
                        .onHover { if $0, state.selected != index { state.selected = index } }
                        .accessibilityAddTraits(index == state.selected ? .isSelected : [])
                        .id(index)
                    }
    }
}

@MainActor final class AgentMentionInputState: ObservableObject {
    @Published var height: CGFloat = 17
    @Published var isOpen = false
    @Published var matches: [AgentTabInfo] = []
    /// Whether the open list is the "/" skill list rather than the "@" tab list.
    @Published var isSkillList = false
    @Published var skillMatches: [AIAgentSkill] = []
    @Published var selected = 0
    var choose: ((AgentTabInfo) -> Void)?
    var chooseSkill: ((AIAgentSkill) -> Void)?

    var count: Int { isSkillList ? skillMatches.count : matches.count }

    /// A representable refresh must settle without publishing the same state back into SwiftUI.
    func show(_ matches: [AgentTabInfo], selected: Int) {
        if isSkillList { isSkillList = false }
        if self.matches != matches { self.matches = matches }
        if self.selected != selected { self.selected = selected }
        if !isOpen { isOpen = true }
    }

    func showSkills(_ skills: [AIAgentSkill], selected: Int) {
        if !isSkillList { isSkillList = true }
        if skillMatches != skills { skillMatches = skills }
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
    let onSubmitNow: (() -> Void)?
    let onEmptyArrow: ((Int) -> Bool)?
    let onEscape: (() -> Bool)?
    let supportsGoal: Bool
    let skills: () -> [AIAgentSkill]
    let onPasteFiles: (([URL]) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> AgentMentionScrollView {
        let scroll = AgentMentionScrollView()
        let editor = scroll.editor
        editor.string = text
        editor.delegate = context.coordinator
        editor.placeholder = placeholder
        editor.isEditable = isEnabled
        editor.keyHandler = { [weak coordinator = context.coordinator] event in coordinator?.handle(event) ?? false }
        editor.isListOpen = { [weak coordinator = context.coordinator] in coordinator?.parent.state.isOpen ?? false }
        editor.focusChanged = { [weak coordinator = context.coordinator] focused in coordinator?.setFocus(focused) }
        editor.attachFiles = onPasteFiles
        scroll.didLayout = { [weak coordinator = context.coordinator] in coordinator?.measure() }
        context.coordinator.editor = editor
        state.choose = { [weak coordinator = context.coordinator] tab in coordinator?.choose(tab) }
        state.chooseSkill = { [weak coordinator = context.coordinator] skill in coordinator?.choose(skill) }
        editor.wantsFocus = isFocused && isEnabled
        return scroll
    }

    func updateNSView(_ scroll: AgentMentionScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let editor = scroll.editor
        editor.placeholder = placeholder
        editor.isEditable = isEnabled
        editor.attachFiles = onPasteFiles
        if editor.string != text, !editor.hasMarkedText() {
            coordinator.replaceExternalText(text)
        }
        coordinator.document.retain(selectedTabs)
        editor.wantsFocus = isFocused && isEnabled && !coordinator.isResigningFocus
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
        coordinator.parent.state.chooseSkill = nil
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
        /// The "/" query shown last, and the one Escape closed.
        private var activeSkillQuery: String?
        private var dismissedSkillQuery: String?
        /// The skills read when the "/" list opened, kept while it stays open so typing reads no files.
        private var skillChoices: [AIAgentSkill]?
        private var isReplacing = false

        init(_ parent: AgentMentionEditor) {
            self.parent = parent
            super.init()
            document.update(parent.text)
            document.retain(parent.selectedTabs)
        }

        func textDidChange(_ notification: Notification) {
            dismissedQuery = nil
            dismissedSkillQuery = nil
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
        /// A line break that an input method sends as it commits its text with Return only commits: Return while a composition is open ends the composition, and the next Return sends, as the Korean input method's Return does. Command-Return still sends at once after its commit. When the commit itself opened the "@" or "/" list, which was closed as the key went down, the Return only commits and leaves the list in view, choosing and sending nothing (`AgentMentionReturn`).
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.insertNewline(_:)), let event = NSApp.currentEvent, event.type == .keyDown else { return false }
            if AgentMentionReturn.onlyCommits(listOpen: parent.state.isOpen, listOpenAtKeyDown: editor?.listOpenAtKeyDown ?? false) { return true }
            if AgentMentionReturn.onlyCommits(composing: editor?.composedAtKeyDown ?? false, modifiers: event.modifierFlags) { return true }
            return handle(event)
        }

        func replaceExternalText(_ text: String) {
            guard let editor else { return }
            isReplacing = true
            document.update(text)
            editor.string = text
            editor.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            isReplacing = false
        }

        // AppKit can give another field the keyboard before the binding catches up.
        // A layout update in between must not ask for the keyboard back.
        private(set) var isResigningFocus = false

        func setFocus(_ focused: Bool) {
            guard isMounted else { return }
            isResigningFocus = !focused
            if !focused { parent.state.hide(); active = nil }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isMounted, let editor = self.editor,
                      (editor.window?.firstResponder === editor) == focused else { return }
                if self.parent.isFocused != focused { self.parent.isFocused = focused }
                self.isResigningFocus = false
            }
        }

        func refresh(publishText: Bool) {
            guard isMounted, let editor, !isReplacing else { return }
            document.update(editor.string)
            if publishText, parent.text != editor.string { parent.text = editor.string }
            if parent.selectedTabs != document.selectedTabs { parent.selectedTabs = document.selectedTabs }
            measure()
            editor.needsDisplay = true
            guard editor.isEditable, !editor.hasMarkedText(), editor.window?.firstResponder === editor else {
                parent.state.hide()
                active = nil
                activeSkillQuery = nil
                return
            }
            // A "/" that starts the text lists skills while the caret stays in the word after it.
            let selection = editor.selectedRange()
            if selection.length == 0, let skillQuery = AgentSkillChoices.query(in: editor.string, caret: selection.location) {
                active = nil
                guard skillQuery != dismissedSkillQuery else { parent.state.hide(); return }
                dismissedSkillQuery = nil
                let changedQuery = activeSkillQuery != skillQuery || !parent.state.isSkillList
                if activeSkillQuery == nil || skillChoices == nil { skillChoices = parent.skills() }
                activeSkillQuery = skillQuery
                let matches = AgentSkillChoices.matches(skillQuery, in: skillChoices ?? [], supportsGoal: parent.supportsGoal)
                let selected = changedQuery ? 0 : min(parent.state.selected, max(0, matches.count - 1))
                parent.state.showSkills(matches, selected: selected)
                return
            }
            activeSkillQuery = nil
            guard let query = document.query(at: selection) else {
                parent.state.hide()
                active = nil
                return
            }
            // Publishing the closed state redraws SwiftUI; that redraw must not reopen the same dismissed query.
            guard query != dismissedQuery else { parent.state.hide(); return }
            dismissedQuery = nil
            let changedQuery = active?.range.location != query.range.location || active?.text != query.text || parent.state.isSkillList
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

        /// Inserts the selected name and a space. Only sending a message can invoke a command.
        func choose(_ skill: AIAgentSkill) {
            guard let editor, editor.isEditable, !editor.hasMarkedText(), AgentSkillChoices.query(in: editor.string, caret: editor.selectedRange().location) != nil else { return }
            let insertion = AgentSkillChoices.insertion(of: skill, in: editor.string)
            editor.insertText(insertion.replacement, replacementRange: insertion.range)
            editor.setSelectedRange(NSRange(location: insertion.caret, length: 0))
            parent.state.hide()
            activeSkillQuery = nil
            editor.window?.makeFirstResponder(editor)
            refresh(publishText: true)
        }

        /// Escape closes the open list until its query changes.
        private func dismissList(_ editor: NSTextView) {
            if parent.state.isSkillList {
                dismissedSkillQuery = AgentSkillChoices.query(in: editor.string, caret: editor.selectedRange().location)
                activeSkillQuery = nil
            } else {
                dismissedQuery = document.query(at: editor.selectedRange())
                active = nil
            }
            parent.state.hide()
        }

        func handle(_ event: NSEvent) -> Bool {
            guard let editor, editor.isEditable, !editor.hasMarkedText() else { return false }
            let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
            if event.keyCode == 53 {
                if parent.state.isOpen {
                    dismissList(editor)
                    return true
                }
                return parent.onEscape?() ?? false
            }
            if modifiers.isEmpty, parent.state.isOpen {
                if event.keyCode == 125 || event.keyCode == 126 {
                    let count = parent.state.count
                    if count > 0 { parent.state.selected = (parent.state.selected + (event.keyCode == 125 ? 1 : -1) + count) % count }
                    return true
                }
                if event.keyCode == 36 || event.keyCode == 76 || (event.keyCode == 48 && parent.state.count > 0) {
                    if parent.state.isSkillList, parent.state.skillMatches.indices.contains(parent.state.selected) {
                        choose(parent.state.skillMatches[parent.state.selected])
                        return true
                    }
                    if !parent.state.isSkillList, parent.state.matches.indices.contains(parent.state.selected) {
                        choose(parent.state.matches[parent.state.selected])
                        return true
                    }
                    // With nothing to choose, Return sends the text as written, as "@" followed by words that are no tab's name, or "/" and words that are no skill's.
                    dismissList(editor)
                    parent.onSubmit()
                    return true
                }
            }
            if event.keyCode == 48, modifiers.subtracting(.shift).isEmpty {
                parent.state.hide()
                if modifiers.contains(.shift) { editor.window?.selectPreviousKeyView(editor) } else { editor.window?.selectNextKeyView(editor) }
                return true
            }
            if event.keyCode == 36 || event.keyCode == 76 {
                // Shift-Return breaks the line; Command-Return sends at once.
                if modifiers == .shift { editor.insertNewlineIgnoringFieldEditor(nil); return true }
                if modifiers == .command { parent.state.hide(); (parent.onSubmitNow ?? parent.onSubmit)(); return true }
            }
            guard modifiers.isEmpty else { return false }
            if editor.string.isEmpty, event.keyCode == 125 || event.keyCode == 126,
               parent.onEmptyArrow?(event.keyCode == 125 ? 1 : -1) == true { return true }
            if event.keyCode == 36 || event.keyCode == 76 { parent.onSubmit(); return true }
            return false
        }
    }
}

/// What a line break that an input method sends with its committed text does in the message field.
enum AgentMentionReturn {
    /// True when the commit itself opened the "@" or "/" list, closed as the key went down: the Return only commits, and the list stays for the user to choose from.
    static func onlyCommits(listOpen: Bool, listOpenAtKeyDown: Bool) -> Bool {
        listOpen && !listOpenAtKeyDown
    }

    /// Whether a key belongs to an input method's composition: it went down while marked text was open, or it is that key again, which an input method hands on after it ends its composition.
    static func composed(_ event: NSEvent, hasMarkedText: Bool, lastComposedKey: inout TimeInterval?) -> Bool {
        if hasMarkedText {
            lastComposedKey = event.timestamp
            return true
        }
        defer { lastComposedKey = nil }
        return lastComposedKey == event.timestamp
    }

    /// True for a Return that went down while an input method composed: it only ends the composition. Command-Return sends at once all the same.
    static func onlyCommits(composing: Bool, modifiers: NSEvent.ModifierFlags) -> Bool {
        composing && !modifiers.contains(.command)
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
        editor.textColor = ArchColor.nsLabel
        editor.insertionPointColor = ArchColor.nsLabel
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
    /// VoiceOver reads it too, since it says when the field answers a card.
    var placeholder = "" { didSet { if placeholder != oldValue { setAccessibilityPlaceholderValue(placeholder) } } }
    var wantsFocus = false
    var keyHandler: ((NSEvent) -> Bool)?
    /// Whether the "@" or "/" list shows, and whether it showed as the last key went down, before an input method committed anything.
    var isListOpen: (() -> Bool)?
    private(set) var listOpenAtKeyDown = false
    /// Whether an input method composed as the last key went down, so that the Return that commits its text sends nothing.
    private(set) var composedAtKeyDown = false
    /// The time of the last key that went down while an input method composed: an input method that ends its composition may hand the same key on again.
    private var lastComposedKey: TimeInterval?
    var focusChanged: ((Bool) -> Void)?
    /// Takes pasted files as the draft's attachments (`AgentMentionInput.onPasteFiles`); nil pastes their paths.
    var attachFiles: (([URL]) -> Void)?
    /// The field's own undo history, which goes away with the field. With the window's, the typing it recorded stayed after the field left the panel, and ⌘Z in the window then sent it to the released field, which ended the app.
    private let fieldUndoManager = UndoManager()

    override var undoManager: UndoManager? { fieldUndoManager }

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
        listOpenAtKeyDown = isListOpen?() ?? false
        composedAtKeyDown = AgentMentionReturn.composed(event, hasMarkedText: hasMarkedText(), lastComposedKey: &lastComposedKey)
        // While marked text is open the key goes to the input method first; a line break it sends with its commit comes back as `insertNewline:` (`Coordinator.textView(_:doCommandBy:)`), or as the same key again, which only commits too.
        let committingReturn = (event.keyCode == 36 || event.keyCode == 76) && AgentMentionReturn.onlyCommits(composing: composedAtKeyDown, modifiers: event.modifierFlags)
        if !hasMarkedText(), !committingReturn, keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    override func paste(_ sender: Any?) {
        if !pasteFiles(from: .general) { super.paste(sender) }
    }

    func pasteFiles(from pasteboard: NSPasteboard) -> Bool {
        let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !files.isEmpty else { return false }
        if let attachFiles {
            attachFiles(files)
            return true
        }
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
