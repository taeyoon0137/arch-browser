// Explicit tab selections survive surrounding edits; native input keeps composition, focus, and file paths intact.
import AppKit
import SwiftUI
import Testing
@testable import Agent

private func mentionTab(_ title: String = "Research Notes", url: String = "https://docs.example/research") -> AgentTabInfo {
    AgentTabInfo(id: UUID(), spaceID: UUID(), title: title, url: URL(string: url), isLoading: false, engine: .webKit)
}

@MainActor @Suite struct AgentMentionInputStateTests {
    @Test func refreshingAnUnchangedListDoesNotInvalidateSwiftUIAgain() {
        let state = AgentMentionInputState(), tab = mentionTab()
        var notifications = 0
        let observer = state.objectWillChange.sink { notifications += 1 }
        defer { observer.cancel() }
        state.hide()
        #expect(notifications == 0)
        state.show([tab], selected: 0)
        let afterOpening = notifications
        #expect(afterOpening > 0)
        state.show([tab], selected: 0)
        #expect(notifications == afterOpening)
        state.hide()
        let afterClosing = notifications
        #expect(afterClosing > afterOpening)
        state.hide()
        #expect(notifications == afterClosing)
    }
}

@Suite struct AgentMentionDocumentTests {
    @Test func aMentionStartsOnlyAtTheBeginningOrAfterWhitespace() {
        for text in ["@", "Compare @Research", "First line\n@Research", "😀 @한글"] {
            let document = AgentMentionDocument(text: text)
            #expect(document.query(at: NSRange(location: (text as NSString).length, length: 0)) != nil)
        }
        for text in ["person@example.com", "\\@Research", "prefix@Research"] {
            let document = AgentMentionDocument(text: text)
            #expect(document.query(at: NSRange(location: (text as NSString).length, length: 0)) == nil)
        }
    }

    @Test func searchesTitlesAndURLsAndPlacesTheCurrentTabFirst() {
        let first = mentionTab("News", url: "https://example.com/news"), current = mentionTab("리서치 노트"), last = mentionTab("Plans")
        #expect(AgentMentionDocument.matches("", tabs: [first, last, current], currentTabID: current.id).map(\.id) == [current.id, first.id, last.id])
        #expect(AgentMentionDocument.matches("리서치", tabs: [first, current], currentTabID: first.id) == [current])
        #expect(AgentMentionDocument.matches("DOCS.EXAMPLE", tabs: [first, current], currentTabID: nil) == [current])
        #expect(AgentMentionDocument.matches("absent", tabs: [first, current], currentTabID: nil).isEmpty)
    }

    @Test func selectingInTheMiddlePreservesUnicodePrefixSuffixAndTheSelection() throws {
        let tab = mentionTab("프로젝트 문서")
        var document = AgentMentionDocument(text: "앞😀 @프 선택된 내용 뒤")
        let start = ("앞😀 @프" as NSString).length, end = ("앞😀 @프 선택된 내용" as NSString).length
        let insertion = document.insert(tab, at: NSRange(location: start, length: end - start))
        let caret = try #require(insertion)
        #expect(document.text == "앞😀 @프로젝트 문서 뒤")
        #expect(caret == NSRange(location: ("앞😀 @프로젝트 문서" as NSString).length, length: 0))
        #expect(document.selectedTabs == [tab])
        #expect(document.query(at: caret) == nil)
    }

    @Test func surroundingEditsKeepTheSnapshotAndEditingATokenReleasesIt() throws {
        let tab = mentionTab()
        var document = AgentMentionDocument(text: "@")
        let insertion = document.insert(tab, at: NSRange(location: 1, length: 0))
        _ = try #require(insertion)
        document.update("앞😀 " + document.text)
        document.update(document.text + "compare these")
        #expect(document.selectedTabs == [tab])
        document.update(document.text.replacingOccurrences(of: "Research", with: "Edited"))
        #expect(document.selectedTabs.isEmpty)
        document.update("@Research Notes ")
        #expect(document.selectedTabs.isEmpty)
    }

    @Test func anExternalRewriteDoesNotGuessTabIDsFromMatchingText() throws {
        let tab = mentionTab()
        var document = AgentMentionDocument(text: "@")
        let insertion = document.insert(tab, at: NSRange(location: 1, length: 0))
        _ = try #require(insertion)
        // Replacing both surrounding spans at once crosses the token; matching title text cannot restore its ID.
        document.update("앞😀 " + document.text + "compare these")
        #expect(document.text.contains("@Research Notes"))
        #expect(document.selectedTabs.isEmpty)
    }

    @Test func duplicateTitlesUseTheSelectedIDAndRepeatedReferencesDeduplicate() throws {
        let second = mentionTab("Same title")
        var document = AgentMentionDocument(text: "@")
        let firstInsertion = document.insert(second, at: NSRange(location: 1, length: 0))
        _ = try #require(firstInsertion)
        document.update(document.text + "@")
        let secondInsertion = document.insert(second, at: NSRange(location: (document.text as NSString).length, length: 0))
        _ = try #require(secondInsertion)
        #expect(document.selectedTabs == [second])
        document.update("@Same title ")
        #expect(document.selectedTabs == [second])
        document.update("")
        #expect(document.selectedTabs.isEmpty)
    }

    @Test func dropTextKeepsReferencesAndPlainTextNeverReconstructsThem() throws {
        let tab = mentionTab(), sameName = mentionTab()
        var document = AgentMentionDocument(text: "@")
        let insertion = document.insert(tab, at: NSRange(location: 1, length: 0))
        _ = try #require(insertion)
        #expect(document.selectedTabs == [tab])
        #expect(AgentMentionDocument(text: document.text).selectedTabs.isEmpty)
        document.update(AgentDropText.draft(document.text, appending: [.file(URL(fileURLWithPath: "/tmp/review notes.txt"))]))
        #expect(document.selectedTabs == [tab])
        #expect(document.text.hasSuffix("'/tmp/review notes.txt'"))
        document.retain([sameName])
        #expect(document.selectedTabs.isEmpty)
    }

    @Test func selectingAfterSelectAllDoesNotReplaceAnOutdatedQuery() {
        var document = AgentMentionDocument(text: "@Research suffix")
        let insertion = document.insert(mentionTab(), at: NSRange(location: 0, length: (document.text as NSString).length))
        #expect(insertion == nil)
        #expect(document.text == "@Research suffix" && document.selectedTabs.isEmpty)
    }
}

@MainActor private final class MentionInputValues: ObservableObject {
    @Published var text = ""
    @Published var selectedTabs: [AgentTabInfo] = []
    @Published var tabs: [AgentTabInfo] = []
    @Published var focused = true
    @Published var enabled = true
    var submits = 0
    var arrows: [Int] = []
    var escapes = 0
    let draft = AgentMentionDraft()
}

private struct MentionInputFixture: View {
    @ObservedObject var values: MentionInputValues
    var body: some View {
        VStack {
            Spacer()
            AgentMentionInput(text: $values.text, selectedTabs: $values.selectedTabs, draft: values.draft, tabs: values.tabs,
                              currentTabID: values.tabs.first?.id, isFocused: $values.focused, onSubmit: { values.submits += 1 },
                              onEmptyArrow: { values.arrows.append($0); return true }, onEscape: { values.escapes += 1; return true })
                .disabled(!values.enabled)
            Button("After the editor") {}
        }
        .padding(12)
    }
}

@MainActor private func mentionDescendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(mentionDescendants) }

@MainActor private func mentionEvent(_ keyCode: UInt16, characters: String, window: NSWindow, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
    try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                 windowNumber: window.windowNumber, context: nil, characters: characters,
                                 charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode))
}

// Use the same serialized group as the other native panel tests, without showing or activating a window.
@MainActor extension SessionTests {
    private func mentionWindow(_ values: MentionInputValues) async throws -> (NSWindow, AgentMentionTextView) {
        let host = NSHostingController(rootView: MentionInputFixture(values: values))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 340, height: 420))
        window.contentView?.layoutSubtreeIfNeeded()
        do {
            try await waitUntil { window.firstResponder is AgentMentionTextView }
            return (window, try #require(window.firstResponder as? AgentMentionTextView))
        } catch { window.contentViewController = nil; window.close(); throw error }
    }

    @Test func nativeMentionSelectionKeepsFocusAndEnterDoesNotSubmit() async throws {
        let values = MentionInputValues(), tab = mentionTab("리서치 노트")
        values.tabs = [tab, mentionTab("오늘의 뉴스")]
        let (window, editor) = try await mentionWindow(values)
        defer { window.contentViewController = nil; window.close() }
        editor.insertText("앞😀 @리", replacementRange: editor.selectedRange())
        try await waitUntil { values.text == "앞😀 @리" }
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        #expect(values.text == "앞😀 @리서치 노트 ")
        #expect(values.selectedTabs == [tab] && values.submits == 0)
        #expect(window.firstResponder === editor && !window.isVisible && !window.isKeyWindow)
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        #expect(values.submits == 1)
    }

    @Test func nativeMentionArrowAndTabChooseAndEditingReleasesTheReference() async throws {
        let values = MentionInputValues(), last = mentionTab("Travel Plans")
        values.tabs = [mentionTab("Research"), last]
        let (window, editor) = try await mentionWindow(values)
        defer { window.contentViewController = nil; window.close() }
        editor.insertText("@", replacementRange: editor.selectedRange())
        editor.keyDown(with: try mentionEvent(126, characters: "", window: window))
        editor.keyDown(with: try mentionEvent(48, characters: "\t", window: window, modifiers: .capsLock))
        #expect(values.text == "@Travel Plans " && values.selectedTabs == [last] && values.submits == 0)
        editor.insertText("Changed", replacementRange: NSRange(location: 1, length: 6))
        #expect(values.selectedTabs.isEmpty)
    }

    @Test func nativeMentionIMECommitAndShiftReturnNeverSubmit() async throws {
        let values = MentionInputValues()
        values.tabs = [mentionTab("한글 문서")]
        let (window, editor) = try await mentionWindow(values)
        defer { window.contentViewController = nil; window.close() }
        editor.insertText("@", replacementRange: editor.selectedRange())
        editor.setMarkedText("한", selectedRange: NSRange(location: 1, length: 0), replacementRange: editor.selectedRange())
        #expect(editor.hasMarkedText())
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        #expect(values.submits == 0 && values.selectedTabs.isEmpty)
        editor.unmarkText()
        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window, modifiers: .shift))
        #expect(values.submits == 0)
    }

    @Test func nativeMentionEmailSuggestionsAndEscapePreserveTheirExistingActions() async throws {
        let values = MentionInputValues()
        values.tabs = [mentionTab()]
        let (window, editor) = try await mentionWindow(values)
        defer { window.contentViewController = nil; window.close() }
        editor.keyDown(with: try mentionEvent(125, characters: "", window: window))
        #expect(values.arrows == [1])
        editor.insertText("@", replacementRange: editor.selectedRange())
        editor.keyDown(with: try mentionEvent(53, characters: "\u{1b}", window: window))
        #expect(values.escapes == 0 && values.text == "@")
        window.contentView?.layoutSubtreeIfNeeded()
        // Checks that the view's pending refresh does not reopen the closed list during this period.
        try await Task.sleep(for: .milliseconds(40))
        editor.keyDown(with: try mentionEvent(53, characters: "\u{1b}", window: window))
        #expect(values.escapes == 1)
        editor.insertText("Research", replacementRange: editor.selectedRange())
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        #expect(values.selectedTabs == values.tabs && values.submits == 0)
        editor.insertText("person@example.com", replacementRange: NSRange(location: 0, length: (editor.string as NSString).length))
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        #expect(values.submits == 1 && values.selectedTabs.isEmpty)
    }

    @Test func nativeMentionFilePasteUsesQuotedPathsAndExternalAttachmentsKeepReferences() async throws {
        let values = MentionInputValues(), tab = mentionTab()
        values.tabs = [tab]
        let (window, editor) = try await mentionWindow(values)
        defer { window.contentViewController = nil; window.close() }
        editor.insertText("@", replacementRange: editor.selectedRange())
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([URL(fileURLWithPath: "/tmp/review notes.txt") as NSURL])
        #expect(editor.pasteFiles(from: pasteboard))
        #expect(values.text == "@Research Notes '/tmp/review notes.txt'")
        #expect(values.selectedTabs == [tab])
        values.text = AgentDropText.draft(values.text, appending: [.file(URL(fileURLWithPath: "/tmp/other.txt"))])
        try await waitUntil { editor.string.hasSuffix("\n/tmp/other.txt") }
        #expect(values.selectedTabs == [tab] && window.firstResponder === editor)
    }

    @Test func remountingMentionEditorPreservesDifferentTabsWithTheSameTitle() async throws {
        let values = MentionInputValues(), first = mentionTab("Same title"), second = mentionTab("Same title")
        values.tabs = [first, second]
        let (window, editor) = try await mentionWindow(values)
        defer { window.contentViewController = nil; window.close() }
        editor.insertText("@", replacementRange: editor.selectedRange())
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        editor.insertText("@", replacementRange: editor.selectedRange())
        editor.keyDown(with: try mentionEvent(125, characters: "", window: window))
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        #expect(values.selectedTabs == [first, second])
        #expect(values.text == "@Same title @Same title ")
        window.contentViewController = nil
        values.focused = true
        let reopened = NSHostingController(rootView: MentionInputFixture(values: values))
        window.contentViewController = reopened
        window.contentView?.layoutSubtreeIfNeeded()
        try await waitUntil { window.firstResponder is AgentMentionTextView && window.firstResponder !== editor }
        let restored = try #require(window.firstResponder as? AgentMentionTextView)
        #expect(values.selectedTabs == [first, second])
        restored.insertText("", replacementRange: NSRange(location: 0, length: ("@Same title " as NSString).length))
        #expect(values.selectedTabs == [second])
        #expect(!window.isVisible && !window.isKeyWindow)
    }

    @Test func aDisabledMentionEditorCannotSubmitOrSelectATab() async throws {
        let values = MentionInputValues()
        values.tabs = [mentionTab()]
        let (window, editor) = try await mentionWindow(values)
        defer { window.contentViewController = nil; window.close() }
        editor.insertText("@", replacementRange: editor.selectedRange())
        values.enabled = false
        try await waitUntil { !editor.isEditable }
        editor.keyDown(with: try mentionEvent(36, characters: "\r", window: window))
        #expect(values.submits == 0 && values.selectedTabs.isEmpty)
        #expect(values.text == "@")
    }
}

/// The panel's editable text views keep their typing out of the window's undo history, so ⌘Z in the window after a field left the panel finds no step aimed at the released field, and ⌘Z in a field still undoes its own typing.
@MainActor @Suite struct AgentTextUndoTests {
    @Test(arguments: [false, true]) func typingInAPanelFieldStaysOutOfTheWindowsUndoHistory(answerField: Bool) throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let field: NSTextView = answerField ? AgentAnswerTextView() : AgentMentionTextView()
        field.allowsUndo = true
        window.contentView = field
        #expect(window.makeFirstResponder(field))
        field.insertText("typed", replacementRange: field.selectedRange())
        field.breakUndoCoalescing()
        let windowHistory = try #require(window.undoManager)
        let fieldHistory = try #require(field.undoManager)
        #expect(fieldHistory !== windowHistory)
        #expect(!windowHistory.canUndo)
        #expect(fieldHistory.canUndo)
        fieldHistory.undo()
        #expect(field.string.isEmpty)
    }
}
