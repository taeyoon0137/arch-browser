// The prompts that tabs ask for: a page's own dialogs, permission questions, logins, leave-page checks, links for other apps, extensions' questions, file choosers, and the app's notices about a page. Each tab's prompts wait in order, and a window shows a tab's oldest one, or its oldest that its page waits for, as a card over the tab's pane while the tab is on its screen (`PanePromptLayer`), or a file chooser's panel as a sheet on the window, so a prompt never covers another tab's page and a background tab's prompt waits until the tab shows.
import AppKit
import Combine
import SwiftUI

/// Holds each tab's waiting prompts in order until the user answers them. The session owns one; the panes, the sidebar marks, and the tabs read it.
@MainActor final class TabPromptQueue: ObservableObject {
    /// The prompts of each tab, oldest first. `current(for:)` picks the one a card shows.
    @Published private(set) var waiting: [UUID: [PromptState]] = [:]
    /// Each waiting prompt's completion, which runs once.
    private var completions: [PromptState.ID: (PromptResponse) -> Void] = [:]
    /// False while Arch quits, when every new prompt ends at once.
    private(set) var isAccepting = true
    /// The tab of each popup in Peek whose prompts wait under the popup's own ID (`PagePreview.promptID`), so that the tab's marks show them as the tab's own.
    private var popupTabs: [UUID: UUID] = [:]

    /// Adds a prompt after the tab's others, with `content`, or, with `makeContent`, the content that it makes each time a card shows the prompt (`PromptState.remake()`). While Arch quits, it ends at once with `.dismissed`.
    func enqueue(_ content: PromptContent, panel: NSSavePanel? = nil, for tabID: UUID, makeContent: (() -> PromptContent)? = nil, completion: @escaping (PromptResponse) -> Void) {
        guard isAccepting else { return completion(.dismissed) }
        let state = PromptState(tabID: tabID, content: content, panel: panel, makeContent: makeContent)
        completions[state.id] = completion
        waiting[tabID, default: []].append(state)
    }

    /// The prompt a card shows for the tab: its leave-page check, which a close the user asked for waits on, or else its oldest that its page waits for, or else its oldest (`PromptContent.blocksPage`).
    func current(for tabID: UUID) -> PromptState? {
        guard let queue = waiting[tabID] else { return nil }
        return queue.first(where: { $0.content.kind == .leavePage }) ?? queue.first(where: \.content.blocksPage) ?? queue.first
    }

    /// Whether the tab has a prompt that its page waits for, which the sidebar marks and which holds the page's keys and the commands that act on the page. A prompt that leaves the page working does not count.
    func hasPrompt(for tabID: UUID?) -> Bool {
        guard let tabID else { return false }
        return ([tabID] + popupTabs.filter { $0.value == tabID }.map(\.key)).contains { waiting[$0]?.contains(where: \.content.blocksPage) == true }
    }

    /// The prompts of the popup `popupID` count as its tab's for the tab's marks, until `detachPopup(_:)`.
    func attachPopup(_ popupID: UUID, toTab tabID: UUID) {
        popupTabs[popupID] = tabID
    }

    /// The popup left Peek, closing or becoming a tab.
    func detachPopup(_ popupID: UUID) {
        popupTabs[popupID] = nil
    }

    /// Whether the prompt still waits for its answer.
    func contains(_ id: PromptState.ID) -> Bool {
        completions[id] != nil
    }

    /// Ends the prompt a card shows with the user's answer. The prompt leaves the queue before its completion runs, so a prompt the completion asks for comes after the tab's others. A prompt that has ended, or one that a card does not show for its tab (`current(for:)`), is left alone. The queue lets go of an ended prompt, and the card that showed it clears its fields once it has gone (`PanePromptLayer`).
    func answer(_ id: PromptState.ID, with answer: PromptAnswer) {
        guard let (tabID, queue) = waiting.first(where: { current(for: $0.key)?.id == id }) else { return }
        let kept = queue.filter { $0.id != id }
        waiting[tabID] = kept.isEmpty ? nil : kept
        let completion = completions.removeValue(forKey: id)
        completion?(.answered(answer))
    }

    /// Ends matching prompts without a user answer, oldest first. Remove them before calling any completion, which may enqueue another prompt.
    func dismiss(tabID: UUID, matching shouldDismiss: (PromptKind) -> Bool = { _ in true }) {
        guard let queue = waiting[tabID] else { return }
        let ending = queue.filter { shouldDismiss($0.content.kind) }
        guard !ending.isEmpty else { return }
        let kept = queue.filter { !shouldDismiss($0.content.kind) }
        waiting[tabID] = kept.isEmpty ? nil : kept
        finish(ending)
    }

    /// Moves the waiting prompts of a popup in Peek to the tab that takes its page, after the tab's own, so that the page's open dialog stays its question.
    func move(from oldID: UUID, to newID: UUID) {
        guard oldID != newID, let queue = waiting.removeValue(forKey: oldID) else { return }
        queue.forEach { $0.moveToTab(newID) }
        waiting[newID, default: []].append(contentsOf: queue)
    }

    /// Readies the tab for a close the user asked for, and says whether the close goes on: while the tab has a leave-page card, which shows before its other prompts, that card is the question, so nothing changes and the close stops; otherwise the tab's prompts end, so that a page that waits on its own dialog can answer its `beforeunload` check. Its download question stays: the page does not wait on it, a page that answers Stay keeps it, and a tab that leaves ends it without a refusal.
    func endForClose(tabID: UUID) -> Bool {
        guard waiting[tabID]?.contains(where: { $0.content.kind == .leavePage }) != true else { return false }
        dismiss(tabID: tabID) { $0 != .pageDownloads }
        return true
    }

    /// Quitting: ends every tab's prompts without the user, each tab's oldest first, and the ones asked for until `reopen()`. Their cards go at once, without their motion. A file chooser's panel that shows as a sheet ends first with Cancel, which answers its prompt (`PanePromptLayer`), before AppKit decides whether to quit, since AppKit stops a quit for a sheet with more than one button and the card's view would end the panel only at its next update.
    func close() {
        isAccepting = false
        for panel in waiting.values.flatMap({ $0 }).compactMap(\.panel) {
            panel.sheetParent?.endSheet(panel, returnCode: .cancel)
        }
        let ending = waiting
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { waiting = [:] }
        ending.values.forEach(finish)
    }

    /// The quit did not happen, as when a window's own sheet held it, so prompts wait for answers again.
    func reopen() {
        isAccepting = true
    }

    private func finish(_ states: [PromptState]) {
        let handlers = states.map { completions.removeValue(forKey: $0.id) }
        handlers.forEach { $0?(.dismissed) }
    }
}
