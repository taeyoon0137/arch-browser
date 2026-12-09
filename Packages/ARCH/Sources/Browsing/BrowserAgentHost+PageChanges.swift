// The browser side of watches' events (docs/agents.md, Watches): a watched tab reports each change of its address, load, document, title, web contents, or place, its close, and the change reports its page sends while a watch lasts, so that the watch checks the page then and not at intervals.
import Agent
import ARCHEngine
import Combine
import Foundation

/// A tab whose page watches follow: each watcher's callback, and the subscriptions that call them.
@MainActor final class PageObservation {
    var watchers: [UUID: @MainActor () -> Void] = [:]
    var subscriptions: Set<AnyCancellable> = []
}

extension BrowserAgentHost {
    public func observePage(of tabID: UUID, _ changed: @escaping @MainActor () -> Void) -> AnyCancellable {
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }) else {
            // The watcher's check then finds the tab closed.
            DispatchQueue.main.async { MainActor.assumeIsolated { changed() } }
            return AnyCancellable {}
        }
        let token = UUID()
        let observation = pageObservations[tabID] ?? startObserving(tab)
        observation.watchers[token] = changed
        return AnyCancellable { [weak self] in
            let end: @Sendable () -> Void = { MainActor.assumeIsolated { self?.endObserving(tabID, watcher: token) } }
            if Thread.isMainThread { end() } else { DispatchQueue.main.async(execute: end) }
        }
    }

    /// Follows the tab for its first watcher and arms its page's change reports.
    private func startObserving(_ tab: Tab) -> PageObservation {
        let observation = PageObservation()
        let tabID = tab.id
        pageObservations[tabID] = observation
        // Each published value comes before it is set, so the watchers and the arming act on the next turn of the main queue, once it is set.
        let changed: (_ arms: Bool) -> Void = { [weak self, weak tab] arms in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let observation = self.pageObservations[tabID] else { return }
                    if arms, let tab { Self.armChanges(in: tab) }
                    for watcher in observation.watchers.values { watcher() }
                }
            }
        }
        // A new document or web contents has no change reports yet, and a load that finishes arms its document again, which the reports already armed there ignore.
        tab.$documentID.dropFirst().sink { _ in changed(true) }.store(in: &observation.subscriptions)
        tab.$webContents.dropFirst().sink { _ in changed(true) }.store(in: &observation.subscriptions)
        tab.$isLoading.dropFirst().sink { changed(!$0) }.store(in: &observation.subscriptions)
        tab.$url.dropFirst().sink { _ in changed(false) }.store(in: &observation.subscriptions)
        tab.$title.dropFirst().sink { _ in changed(false) }.store(in: &observation.subscriptions)
        tab.$spaceID.dropFirst().sink { _ in changed(false) }.store(in: &observation.subscriptions)
        tab.$folderID.dropFirst().sink { _ in changed(false) }.store(in: &observation.subscriptions)
        tab.agentPageChanges.sink { changed(false) }.store(in: &observation.subscriptions)
        // A closed tab leaves the session's tabs, which wakes the watchers once, so that their checks find it closed.
        Publishers.Merge(session.$tabs.dropFirst().map { _ in () }, session.$favoriteTabs.dropFirst().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let observation = self.pageObservations[tabID], !self.agentVisibleTabs.contains(where: { $0.id == tabID }) else { return }
                    for watcher in observation.watchers.values { watcher() }
                }
            }
            .store(in: &observation.subscriptions)
        Self.armChanges(in: tab)
        return observation
    }

    /// Ends a watcher's reports, and the tab's with its last watcher, whose page then stops reporting.
    private func endObserving(_ tabID: UUID, watcher: UUID) {
        guard let observation = pageObservations[tabID] else { return }
        observation.watchers[watcher] = nil
        guard observation.watchers.isEmpty else { return }
        observation.subscriptions.removeAll()
        pageObservations[tabID] = nil
        guard let tab = agentVisibleTabs.first(where: { $0.id == tabID }), tab.isLoaded else { return }
        tab.webContents.executeJavaScript(AgentPageScripts.disarmChangesSource, inWorld: AgentPageScripts.changesWorld) { _ in }
    }

    /// Arms the change reports of the tab's current document. A tab without its page has none to arm; it arms the page it loads.
    private static func armChanges(in tab: Tab) {
        guard tab.isLoaded else { return }
        tab.webContents.executeJavaScript(AgentPageScripts.armChangesSource, inWorld: AgentPageScripts.changesWorld) { _ in }
    }
}
