// The service's side of watch_tab, list_watches, and unwatch (docs/agents.md, Watches): each watch is a task that checks its tab every interval while its session lasts.
// When a watch fires during a turn, the session's next tool result carries the event; once the turn has ended, Arch starts a turn whose notice names the watch, so that the agent goes on without the user.
// A watch the user ends, by closing its tab, taking the tab out of the session, or Stop, ends quietly: the transcript shows a notice and no turn starts.
import AgentControl
import Foundation

extension AgentService {
    /// watch_tab: checks the tab once, then watches it. A condition that already holds answers at once and sets no watch, unless the watch repeats.
    func watchTab(_ arguments: [String: AgentJSON], in session: AgentSession) async -> AgentToolHost.Outcome {
        let condition: AgentWatchCondition
        switch AgentToolHost.watchCondition(arguments) {
        case .value(let given): condition = given
        case .outcome(let failure): return failure
        }
        guard (tabWatches[session.id]?.count ?? 0) < AgentLimits.watchesPerSession else {
            return AgentToolHost.error("watchLimit", "This session already has \(AgentLimits.watchesPerSession) watches. End one with unwatch first.")
        }
        let tools = toolHost()
        let client = AgentToolClient(session: session, searchesHistory: false)
        let tab: AgentTabInfo, handle: String
        switch tools.readableTab(arguments["tab"]?.stringValue ?? "", client, state: session.toolState) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        let page: AgentWatchPage
        switch await tools.watchPage(tab.id, handle: handle, client: client, state: session.toolState) {
        case .value(let read): page = read
        case .outcome(let failure): return failure
        }
        let repeats = arguments["repeat"] == .bool(true)
        if !repeats, let what = condition.fired(page, previous: nil) {
            return AgentToolHost.Outcome(result: AgentToolResult(status: .ok, text: "\(handle): \(what) already, so no watch was set.", structured: ["tab": .string(handle), "met": true]))
        }
        let range = AgentLimits.watchIntervalSeconds
        let interval = min(max(arguments["interval_seconds"].flatMap(AgentToolHost.integer) ?? AgentLimits.watchDefaultIntervalSeconds, range.lowerBound), range.upperBound)
        watchCounts[session.id, default: 0] += 1
        let note = arguments["note"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let name = AgentTabWatch.name(of: tools.host.tabs(withIDs: [tab.id]).first ?? tab)
        let watch = AgentTabWatch(id: "w\(watchCounts[session.id] ?? 1)", tabID: tab.id, handle: handle, tabName: name, condition: condition, interval: interval, repeats: repeats, note: note)
        tabWatches[session.id, default: []].append(watch)
        // Stop ends the session's watches, so that no turn starts after the user stopped it.
        session.didStop = { [weak self, weak session] in
            guard let self, let session else { return }
            self.endWatchesQuietly(of: session)
        }
        startWatching(watch, of: session, from: page)
        let text = "Watching \(handle) every \(interval) seconds until \(condition.sentence)\(repeats ? ", each time" : ""). The watch is \(watch.id)."
        return AgentToolHost.Outcome(result: AgentToolResult(status: .ok, text: text, structured: watch.row), step: "Watch \(handle)", shownStep: localized("Watch \(name)"))
    }

    /// list_watches: the session's watches.
    func listWatches(of session: AgentSession) -> AgentToolResult {
        let watches = tabWatches[session.id] ?? []
        let lines = watches.map { "\($0.id): \($0.handle), until \($0.condition.sentence), every \($0.interval) seconds\($0.repeats ? ", repeating" : "")" }
        return AgentToolResult(status: .ok, text: watches.isEmpty ? "This session has no watches." : lines.joined(separator: "\n"), structured: ["watches": .array(watches.map(\.row))])
    }

    /// unwatch: ends one of the session's watches.
    func unwatch(_ arguments: [String: AgentJSON], in session: AgentSession) -> AgentToolResult {
        let id = arguments["watch"]?.stringValue ?? ""
        guard tabWatches[session.id]?.contains(where: { $0.id == id }) == true else {
            return AgentToolResult(status: .error, code: "watchNotFound", text: "This session has no watch \(id).")
        }
        endWatch(id, of: session.id)
        return AgentToolResult(status: .ok, text: "Ended the watch \(id).", structured: ["watch": .string(id)])
    }

    /// Ends every watch of a session, as when it is deleted.
    func endWatches(of sessionID: UUID) {
        for watch in tabWatches[sessionID] ?? [] { endWatch(watch.id, of: sessionID) }
        tabWatches[sessionID] = nil
        watchCounts[sessionID] = nil
    }

    /// Stop: every watch of the session ends, each with a notice in the transcript.
    private func endWatchesQuietly(of session: AgentSession) {
        for watch in tabWatches[session.id] ?? [] {
            endWatch(watch.id, of: session.id)
            session.note(localized("Watch \(watch.id) on \(currentName(of: watch)) ended with Stop."))
        }
    }

    private func endWatch(_ id: String, of sessionID: UUID) {
        tabWatches[sessionID]?.removeAll { $0.id == id }
        watchTasks.removeValue(forKey: Self.watchKey(id, sessionID))?.cancel()
    }

    private static func watchKey(_ id: String, _ sessionID: UUID) -> String { "\(sessionID.uuidString)/\(id)" }

    /// The tab's name now, or the one it had when the watch began once the tab has closed.
    private func currentName(of watch: AgentTabWatch) -> String {
        toolHost().host.tabs(withIDs: [watch.tabID]).first.map(AgentTabWatch.name(of:)) ?? watch.tabName
    }

    /// Checks the tab every interval until the watch fires and does not repeat, the user ends it, or the session ends. A check while the user holds the session waits for the next interval, and so does one that fails for a moment.
    private func startWatching(_ watch: AgentTabWatch, of session: AgentSession, from first: AgentWatchPage) {
        let sessionID = session.id
        let pause = watchSecond * watch.interval
        watchTasks[Self.watchKey(watch.id, sessionID)] = Task { [weak self, weak session] in
            var previous = first
            while !Task.isCancelled {
                try? await Task.sleep(for: pause)
                guard !Task.isCancelled, let self, let session, !session.hasEnded,
                      self.tabWatches[sessionID]?.contains(where: { $0.id == watch.id }) == true else { return }
                if session.isTakenOver { continue }
                let tools = self.toolHost()
                let client = AgentToolClient(session: session, searchesHistory: false)
                switch await tools.watchPage(watch.tabID, handle: watch.handle, client: client, state: session.toolState) {
                case .outcome(let failure):
                    guard !Task.isCancelled, !session.hasEnded else { return }
                    switch AgentWatchFailure(code: failure.result.code, isCurrent: client.isCurrent) {
                    case .retry:
                        continue
                    case .tabClosed:
                        self.endQuietly(watch, in: session, notice: localized("Watch \(watch.id) on \(watch.tabName) ended: the tab closed."))
                        return
                    case .tabLeftSession:
                        self.endQuietly(watch, in: session, notice: localized("Watch \(watch.id) on \(self.currentName(of: watch)) ended: this session no longer reads the tab."))
                        return
                    }
                case .value(let page):
                    guard !Task.isCancelled else { return }
                    if let what = watch.condition.fired(page, previous: previous) {
                        self.fire(watch, what: what, ends: !watch.repeats, in: session)
                        if !watch.repeats { return }
                    }
                    previous = page
                }
            }
        }
    }

    /// Ends a watch the user's action ended: the transcript shows `notice`, and the agent gets no turn.
    private func endQuietly(_ watch: AgentTabWatch, in session: AgentSession, notice: String) {
        tabWatches[session.id]?.removeAll { $0.id == watch.id }
        watchTasks[Self.watchKey(watch.id, session.id)] = nil
        session.note(notice)
    }

    /// Tells the agent: as an event of its next call while a turn runs or the user holds the session, or else in a turn Arch starts.
    private func fire(_ watch: AgentTabWatch, what: String, ends: Bool, in session: AgentSession) {
        if ends {
            tabWatches[session.id]?.removeAll { $0.id == watch.id }
            watchTasks[Self.watchKey(watch.id, session.id)] = nil
        }
        let message = "Arch, not the user: watch \(watch.id) on \(watch.handle) fired: \(what)." + (watch.note.map { " Your note: \($0)" } ?? "") + " Go on with the task the watch was for."
        if !session.startArchTurn(notice: localized("Watch \(watch.id) fired on \(currentName(of: watch))"), message: message) {
            session.toolState.record(.watchFired(id: watch.id, what: what, note: watch.note), tab: watch.tabID)
        }
    }
}
