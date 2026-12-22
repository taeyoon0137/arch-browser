// Extension popups that an agent's run_extension_action opened (docs/agents.md, Tools ▸ Plugins from agents): Arch hosts the popup's page in a window of its own that no one sees, instead of the popover on the user's window, and the agent reads and acts in it as in one of its agent tabs, by a tab handle, until it closes the popup with close_tab. A popup closes on its own when its owner's session, run, or grant ends, when its extension is turned off or removed, when the tab its action ran on closes, and when the owner's tab range no longer reaches that tab. An action's popup goes to the agent for `expectationSeconds` after the action, also after the call stopped waiting, and the agent hears of a late one as an event. Chromium gives no access to a popup's page, so its popups show for the user as before.
import AgentControl
import AppKit
import Agent
import ARCHEngine
import Combine
import Foundation
import Plugins

/// The agents' popups, and the actions they ran whose popups go to them once they open.
@MainActor final class AgentExtensionPopups {
    /// A popup the agent reaches as a tab.
    struct Popup {
        let id: UUID
        let ownerID: UUID
        /// The tab the action ran on.
        let tab: Tab
        /// The extension's versions, a pair's both.
        let pluginIDs: Set<PluginID>
        /// The extension's name, which stands for the title of a page that has none.
        let name: String
        let page: any EngineExtensionPopupPage
        let window: NSWindow
    }

    /// An action the agent ran, whose popup goes to it until `deadline`, and the call that waits for it, if it still waits.
    private final class Expectation {
        let id = UUID()
        let ownerID: UUID
        let tab: Tab
        let pluginIDs: Set<PluginID>
        let name: String
        let deadline: Date
        /// Whether one of the extension's versions is still on; a popup closes once none is.
        let isEnabled: AnyPublisher<Bool, Never>?
        var waiter: CheckedContinuation<Popup?, Never>?
        /// The call stopped waiting: a popup that opens later reaches the owner as an event.
        var callEnded = false

        init(ownerID: UUID, tab: Tab, pluginIDs: Set<PluginID>, name: String, deadline: Date, isEnabled: AnyPublisher<Bool, Never>?) {
            self.ownerID = ownerID
            self.tab = tab
            self.pluginIDs = pluginIDs
            self.name = name
            self.deadline = deadline
            self.isEnabled = isEnabled
        }
    }

    /// The size of the window that holds a popup's page, within the limits that popups keep.
    static let size = NSSize(width: 400, height: 600)
    /// How long after an action its popup still goes to the agent: as long as a tool waits at most.
    static let expectationSeconds = AgentLimits.toolWaitSeconds
    /// How long the call that ran the action waits for its popup.
    nonisolated static let callWaitSeconds: Double = 3

    private(set) var popups: [Popup] = []
    private var expectations: [Expectation] = []
    private var observers: [UUID: AnyCancellable] = [:]
    /// Popups claimed before their call began to wait, by expectation.
    private var claimedEarly: [UUID: Popup] = [:]
    /// A popup that opened after its call stopped waiting, which the owner hears of as an event of the tab its action ran on.
    var popupOpenedLate: ((Popup) -> Void)?
    /// A popup closed without its owner's close_tab or end: its extension went off or its tab closed. The owner hears of it as an event of that tab.
    var popupClosed: ((Popup, AgentExtensionPopupCloseReason) -> Void)?
    var now: () -> Date = Date.init

    /// The next popup of the extension on the tab goes to the owner, within `expectationSeconds`. It replaces the owner's earlier expectation of that extension.
    func expect(ownerID: UUID, tab: Tab, plugins: Set<PluginID>, name: String, isEnabled: AnyPublisher<Bool, Never>? = nil) -> UUID {
        for earlier in expectations where earlier.ownerID == ownerID && !earlier.pluginIDs.isDisjoint(with: plugins) { end(earlier) }
        closePopups(of: plugins, on: tab, for: ownerID)
        let expectation = Expectation(ownerID: ownerID, tab: tab, pluginIDs: plugins, name: name, deadline: now().addingTimeInterval(TimeInterval(Self.expectationSeconds)), isEnabled: isEnabled)
        expectations.append(expectation)
        return expectation.id
    }

    /// Hosts the popup for the agent that expects one of the extension on this tab, the latest when several do, and closes that agent's earlier popup of the extension; false when no agent expects it or the engine gives no access to its page, so that it shows for the user. A nil `plugin` matches any extension.
    func claim(_ popup: EngineExtensionPopup, of plugin: PluginID? = nil, for tab: Tab?) -> Bool {
        dropExpired()
        guard let tab, let expectation = expectations.last(where: { $0.tab === tab && (plugin.map($0.pluginIDs.contains) ?? true) }) else { return false }
        expectations.removeAll { $0 === expectation }
        guard let page = popup.page else {
            resume(expectation, with: nil)
            return false
        }
        for earlier in popups where earlier.ownerID == expectation.ownerID && !earlier.pluginIDs.isDisjoint(with: expectation.pluginIDs) { close(earlier.id) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        page.view.frame = NSRect(origin: .zero, size: Self.size)
        page.view.autoresizingMask = [.width, .height]
        window.contentView = page.view
        let hosted = Popup(id: UUID(), ownerID: expectation.ownerID, tab: tab, pluginIDs: expectation.pluginIDs, name: expectation.name, page: page, window: window)
        popups.append(hosted)
        // The popup closes once the extension is off or removed, at once if it already is.
        if let isEnabled = expectation.isEnabled {
            let id = hosted.id
            observers[id] = isEnabled.filter { !$0 }.first().sink { [weak self] _ in MainActor.assumeIsolated { self?.close(id, because: .extensionOff) } }
        }
        let open = self.popup(hosted.id)
        if expectation.waiter != nil {
            resume(expectation, with: open)
        } else if !expectation.callEnded {
            claimedEarly[expectation.id] = open
        } else if let open {
            popupOpenedLate?(open)
        }
        return true
    }

    /// The popup the expected action opened, or opens within `callWaitSeconds`; nil when none opened for the agent yet. A popup that opens later, within the expectation's time, still goes to the owner, as `popupOpenedLate`.
    func waitForPopup(_ id: UUID) async -> Popup? {
        // A claimed expectation has left the list, and its popup was kept for this call.
        if let claimed = claimedEarly.removeValue(forKey: id) { return popup(claimed.id) }
        guard let expectation = expectations.first(where: { $0.id == id }), !expectation.callEnded else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Popup?, Never>) in
            expectation.waiter = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.callWaitSeconds) { [weak self, weak expectation] in
                MainActor.assumeIsolated {
                    guard let expectation else { return }
                    self?.resume(expectation, with: nil)
                }
            }
        }
    }

    /// Whether the action's popup still goes to its owner when it opens.
    func isExpecting(_ id: UUID) -> Bool {
        dropExpired()
        return expectations.contains { $0.id == id }
    }

    /// Ends an expectation, as for an action that did not run or an engine whose popups show for the user.
    func cancelExpectation(_ id: UUID) {
        claimedEarly[id] = nil
        if let expectation = expectations.first(where: { $0.id == id }) { end(expectation) }
    }

    func popup(_ id: UUID) -> Popup? {
        popups.first { $0.id == id }
    }

    /// The tab Show Tab leads to: a popup shows in no window, so for one it is the tab its action ran on.
    func shownTabID(for id: UUID) -> UUID {
        popup(id)?.tab.id ?? id
    }

    func popups(of ownerID: UUID) -> [Popup] {
        popups.filter { $0.ownerID == ownerID }
    }

    func close(_ id: UUID) {
        guard let index = popups.firstIndex(where: { $0.id == id }) else { return }
        let popup = popups.remove(at: index)
        observers[id] = nil
        popup.page.close()
        popup.page.view.removeFromSuperview()
        popup.window.close()
    }

    /// Closes the popup and tells its owner why.
    private func close(_ id: UUID, because reason: AgentExtensionPopupCloseReason) {
        guard let popup = popup(id) else { return }
        close(id)
        popupClosed?(popup, reason)
    }

    /// The user runs the extension's action on the tab: no agent's expectation of it there takes the popup, which shows for the user.
    func userWillRunAction(of plugins: Set<PluginID>, on tab: Tab) {
        for expectation in expectations where expectation.tab === tab && !expectation.pluginIDs.isDisjoint(with: plugins) { end(expectation) }
        closePopups(of: plugins, on: tab)
    }

    /// The engine opens one popup of an extension on a tab, so the next action there opens none until an agent's earlier popup closes, which its owner hears of unless the owner runs the action itself.
    private func closePopups(of plugins: Set<PluginID>, on tab: Tab, for ownerID: UUID? = nil) {
        for popup in popups where popup.tab === tab && !popup.pluginIDs.isDisjoint(with: plugins) {
            if popup.ownerID == ownerID { close(popup.id) } else { close(popup.id, because: .actionRanAgain) }
        }
    }

    /// The owner ended: its popups close, and the popups its actions still wait for show for the user.
    func end(owner ownerID: UUID) {
        for expectation in expectations where expectation.ownerID == ownerID { end(expectation) }
        for popup in popups where popup.ownerID == ownerID { close(popup.id) }
    }

    /// The tab closed: the popups of actions that ran on it close, and no popup of its goes to an agent.
    func tabDidClose(_ tabID: UUID) {
        for expectation in expectations where expectation.tab.id == tabID { end(expectation) }
        for popup in popups where popup.tab.id == tabID { close(popup.id, because: .tabClosed) }
    }

    private func end(_ expectation: Expectation) {
        expectations.removeAll { $0 === expectation }
        resume(expectation, with: nil)
    }

    private func dropExpired() {
        let now = now()
        for expectation in expectations where expectation.deadline <= now { end(expectation) }
    }

    /// The call stops waiting, with the popup or none; the expectation stays while it has not been claimed.
    private func resume(_ expectation: Expectation, with popup: Popup?) {
        expectation.callEnded = true
        let waiter = expectation.waiter
        expectation.waiter = nil
        waiter?.resume(returning: popup)
    }

    /// The popup as the agents' service sees one of the owner's tabs. Engines report no new document of a popup, so its own ID stands for the one it shows.
    static func info(of popup: Popup) -> AgentTabInfo {
        let title = popup.page.title.isEmpty ? popup.name : popup.page.title
        return AgentTabInfo(id: popup.id, spaceID: popup.tab.spaceID, title: title, url: popup.page.url, isLoading: false, engine: popup.tab.engineKind,
                            agentOwnerID: popup.ownerID, documentID: popup.id, isPrivate: popup.tab.isPrivate)
    }
}
