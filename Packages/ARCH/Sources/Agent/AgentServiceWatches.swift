// The service's side of watch_tab, list_watches, and unwatch (docs/agents.md, Watches): each watch is a task that checks its tab each time the tab's page may have changed, as the host and the page report it (`AgentPageSignal`), while its session or outside client's grant lasts.
// When a session's watch fires during a turn, the session's next tool result carries the event; once the turn has ended, Arch starts a turn whose notice names the watch, so that the agent goes on without the user. An outside client's watch fires as an event of its next call.
// A watch the user ends, by closing its tab, taking the tab out of the session or the grant, or Stop, ends quietly: the transcript shows a notice and no turn starts.
import AgentControl
import Combine
import Foundation

/// Whose watches: an in-app session's, an outside client's grant's, or a plugin's grant's.
enum AgentWatchOwner {
    case session(AgentSession)
    case grant(UUID)
    case plugin(AgentPluginAccess)

    @MainActor var id: UUID {
        switch self {
        case .session(let session): return session.id
        case .grant(let id): return id
        case .plugin(let access): return access.grant.id
        }
    }

    var noun: String {
        switch self {
        case .session: return "session"
        case .grant: return "client"
        case .plugin: return "plugin"
        }
    }
}

extension AgentService {
    /// The tool client and state a watch of `owner` checks with now, or nil once the session ended or the grant is no longer in force.
    private func watchAccess(of owner: AgentWatchOwner) -> (client: AgentToolClient, state: AgentGrantState)? {
        switch owner {
        case .session(let session):
            guard !session.hasEnded else { return nil }
            return (AgentToolClient(session: session, searchesHistory: false), session.toolState)
        case .grant(let id):
            let isInForce = grantsInForce()
            guard let grant = grants.first(where: { $0.id == id }), isInForce(grant) else { return nil }
            return (AgentToolClient(grant: grant), state(for: grant))
        case .plugin(let access):
            guard access.isCurrent() else { return nil }
            return (AgentToolClient(plugin: access), access.state)
        }
    }

    /// watch_tab: checks the tab once, then watches it. A condition that already holds answers at once and sets no watch, unless the watch repeats.
    func watchTab(_ arguments: [String: AgentJSON], in session: AgentSession) async -> AgentToolHost.Outcome {
        await watchTab(arguments, of: .session(session))
    }

    func watchTab(_ arguments: [String: AgentJSON], of owner: AgentWatchOwner) async -> AgentToolHost.Outcome {
        let condition: AgentWatchCondition
        switch AgentToolHost.watchCondition(arguments) {
        case .value(let given): condition = given
        case .outcome(let failure): return failure
        }
        guard let access = watchAccess(of: owner) else { return AgentToolHost.ended }
        let (client, state) = access
        let tools = toolHost()
        let tab: AgentTabInfo, handle: String
        switch tools.readableTab(arguments["tab"]?.stringValue ?? "", client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        let page: AgentWatchPage
        switch await tools.watchPage(tab.id, handle: handle, client: client, state: state) {
        case .value(let read): page = read
        case .outcome(let failure): return failure
        }
        let repeats = arguments["repeat"] == .bool(true)
        if !repeats, let what = condition.fired(page, previous: nil) {
            return AgentToolHost.Outcome(result: AgentToolResult(status: .ok, text: "\(handle): \(what) already, so no watch was set.", structured: ["tab": .string(handle), "met": true]))
        }
        let interval = arguments["interval_seconds"].flatMap(AgentToolHost.integer) ?? AgentLimits.watchDefaultIntervalSeconds
        guard interval > 0 else { return AgentToolHost.error("invalidArguments", "interval_seconds must be a positive whole number.") }
        watchCounts[owner.id, default: 0] += 1
        let note = arguments["note"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let name = AgentTabWatch.name(of: tools.host.tabs(withIDs: [tab.id]).first ?? tab)
        let watch = AgentTabWatch(id: "w\(watchCounts[owner.id] ?? 1)", tabID: tab.id, handle: handle, tabName: name, condition: condition, interval: interval, repeats: repeats, note: note)
        tabWatches[owner.id, default: []].append(watch)
        // Stop ends the session's watches, so that no turn starts after the user stopped it.
        if case .session(let session) = owner {
            session.didStop = { [weak self, weak session] in
                guard let self, let session else { return }
                self.endWatchesQuietly(of: session)
            }
        }
        startWatching(watch, of: owner, from: page)
        let pace = repeats ? ", each time, at most once every \(interval) seconds" : ""
        let text = "Watching \(handle) until \(condition.sentence)\(pace). Arch checks when the page changes. The watch is \(watch.id)."
        return AgentToolHost.Outcome(result: AgentToolResult(status: .ok, text: text, structured: watch.row), step: "Watch \(handle)", shownStep: localized("Watch \(name)"))
    }

    /// list_watches: the session's watches.
    func listWatches(of session: AgentSession) -> AgentToolResult {
        listWatches(of: .session(session))
    }

    func listWatches(of owner: AgentWatchOwner) -> AgentToolResult {
        let watches = tabWatches[owner.id] ?? []
        let lines = watches.map { "\($0.id): \($0.handle), until \($0.condition.sentence)\($0.repeats ? ", repeating at most once every \($0.interval) seconds" : "")" }
        return AgentToolResult(status: .ok, text: watches.isEmpty ? "This \(owner.noun) has no watches." : lines.joined(separator: "\n"), structured: ["watches": .array(watches.map(\.row))])
    }

    /// unwatch: ends one of the session's watches.
    func unwatch(_ arguments: [String: AgentJSON], in session: AgentSession) -> AgentToolResult {
        unwatch(arguments, of: .session(session))
    }

    func unwatch(_ arguments: [String: AgentJSON], of owner: AgentWatchOwner) -> AgentToolResult {
        let id = arguments["watch"]?.stringValue ?? ""
        guard tabWatches[owner.id]?.contains(where: { $0.id == id }) == true else {
            return AgentToolResult(status: .error, code: "watchNotFound", text: "This \(owner.noun) has no watch \(id).")
        }
        endWatch(id, of: owner.id)
        return AgentToolResult(status: .ok, text: "Ended the watch \(id).", structured: ["watch": .string(id)])
    }

    /// An outside client's watch_tab, list_watches, or unwatch, which the service runs with the grant's state; nil for any other tool.
    func runGrantWatchTool(_ call: AgentToolCall, for grant: AgentGrant) async -> AgentToolHost.Outcome? {
        await runWatchTool(call, of: .grant(grant.id))
    }

    /// A plugin's watch_tab, list_watches, or unwatch, which the service runs with the plugin's grant state; nil for any other tool.
    func runPluginWatchTool(_ call: AgentToolCall, access: AgentPluginAccess) async -> AgentToolHost.Outcome? {
        await runWatchTool(call, of: .plugin(access))
    }

    private func runWatchTool(_ call: AgentToolCall, of owner: AgentWatchOwner) async -> AgentToolHost.Outcome? {
        guard ["watch_tab", "list_watches", "unwatch"].contains(call.name), let tool = AgentToolCatalog.tool(named: call.name) else { return nil }
        if let problem = AgentToolHost.problem(with: call.arguments, for: tool) { return AgentToolHost.error("invalidArguments", problem) }
        switch call.name {
        case "watch_tab": return await watchTab(call.arguments, of: owner)
        case "list_watches": return AgentToolHost.Outcome(result: listWatches(of: owner))
        default: return AgentToolHost.Outcome(result: unwatch(call.arguments, of: owner))
        }
    }

    /// Ends every watch of a session or grant, as when it is deleted or ends.
    func endWatches(of ownerID: UUID) {
        for watch in tabWatches[ownerID] ?? [] { endWatch(watch.id, of: ownerID) }
        tabWatches[ownerID] = nil
        watchCounts[ownerID] = nil
    }

    /// Stop: every watch of the session ends, each with a notice in the transcript.
    private func endWatchesQuietly(of session: AgentSession) {
        for watch in tabWatches[session.id] ?? [] {
            endWatch(watch.id, of: session.id)
            session.note(localized("Watch \(watch.id) on \(currentName(of: watch)) ended with Stop."))
        }
    }

    /// The session's watches as its panel lists them, oldest first, each naming its tab by its title now; none once the session has ended.
    func watchRows(of session: AgentSession) -> [AgentWatchRow] {
        guard !session.hasEnded else { return [] }
        return (tabWatches[session.id] ?? []).map { AgentWatchRow(id: $0.id, tabName: currentName(of: $0), condition: $0.condition.userSentence(repeats: $0.repeats), interval: $0.interval) }
    }

    /// The watches that in-app sessions keep on one tab, as the tab's sidebar row marks them: oldest session first, none of an ended session. Outside clients' and plugins' watches have no panel to show them, so the row does not mark them.
    public func watchMarks(onTab tabID: UUID) -> [AgentTabWatchMark] {
        sessions.filter { !$0.hasEnded }.flatMap { session in
            (tabWatches[session.id] ?? []).filter { $0.tabID == tabID }.map {
                AgentTabWatchMark(sessionID: session.id, sessionTitle: session.title, watchID: $0.id, condition: $0.condition.userSentence(repeats: $0.repeats))
            }
        }
    }

    /// The panel's Stop on a watch: the watch ends at once, the transcript shows a notice, and the agent learns of it as an event of its next call, so that it does not count on the watch. No turn starts.
    func stopWatch(_ id: String, of session: AgentSession) {
        guard let watch = tabWatches[session.id]?.first(where: { $0.id == id }) else { return }
        endWatch(id, of: session.id)
        session.note(localized("Watch \(watch.id) on \(currentName(of: watch)) ended: you stopped it."))
        session.toolState.record(.decided("The user stopped watch \(watch.id) on \(watch.handle) in Arch, so it no longer checks the tab. Do not set it again unless the user asks."), tab: watch.tabID)
    }

    /// The panel's Stop All: every watch of the session ends as with Stop on each.
    func stopAllWatches(of session: AgentSession) {
        for watch in tabWatches[session.id] ?? [] { stopWatch(watch.id, of: session) }
    }

    private func endWatch(_ id: String, of ownerID: UUID) {
        tabWatches[ownerID]?.removeAll { $0.id == id }
        watchTasks.removeValue(forKey: Self.watchKey(id, ownerID))?.cancel()
    }

    private static func watchKey(_ id: String, _ ownerID: UUID) -> String { "\(ownerID.uuidString)/\(id)" }

    /// The tab's name now, or the one it had when the watch began once the tab has closed.
    private func currentName(of watch: AgentTabWatch) -> String {
        toolHost().host.tabs(withIDs: [watch.tabID]).first.map(AgentTabWatch.name(of:)) ?? watch.tabName
    }

    /// Checks the tab each time its page may have changed (`AgentPageSignal`), until the watch fires and does not repeat, the user ends it, or the session or grant ends. A repeating watch that fired goes on checking, and fires again no sooner than its interval later. A change while the user holds the session waits for Hand Back, and a check that fails for a moment is tried again an interval later, or sooner at the page's next change.
    private func startWatching(_ watch: AgentTabWatch, of owner: AgentWatchOwner, from first: AgentWatchPage) {
        let ownerID = owner.id
        let pause = Duration.seconds(watch.interval)
        // The task keeps no session alive: it holds the session weakly, a grant by its ID, and a plugin's access until the access is no longer current.
        var owningSession: AgentSession?
        if case .session(let session) = owner { owningSession = session }
        let lasting: AgentWatchOwner? = owningSession == nil ? owner : nil
        let signal = AgentPageSignal(host: toolHost().host, tabID: watch.tabID)
        if let owningSession {
            // Hand Back checks for what changed while the user held the session, and an ended session ends the check.
            signal.follow(owningSession.$isTakenOver.dropFirst()) { !$0 }
            signal.follow(owningSession.$hasEnded.dropFirst()) { $0 }
        }
        // A change of what the owner may read, as when the user takes the tab out of the session or changes the grant, wakes the check once the tab is out of reach, so that the watch ends; it reads no page.
        let reach = owningSession.map { Publishers.Merge(objectWillChange, $0.objectWillChange).eraseToAnyPublisher() } ?? objectWillChange.eraseToAnyPublisher()
        signal.follow(reach.debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)) { [weak self, weak owningSession] _ in
            guard let self, self.tabWatches[ownerID]?.contains(where: { $0.id == watch.id }) == true else { return false }
            let current: AgentWatchOwner
            if let lasting {
                current = lasting
            } else {
                guard let owningSession, !owningSession.hasEnded else { return true }
                if owningSession.isTakenOver { return false }
                current = .session(owningSession)
            }
            guard let access = self.watchAccess(of: current) else { return true }
            let tools = self.toolHost()
            guard let tab = tools.host.tabs(withIDs: [watch.tabID]).first else { return true }
            return !tools.mayStillRead(tab, access.client, state: access.state)
        }
        // The first check finds a change that came between the watch's first read and its reports.
        signal.wake()
        watchTasks[Self.watchKey(watch.id, ownerID)] = Task { [weak self, weak owningSession] in
            defer { signal.end() }
            var previous = first
            var restEnds = ContinuousClock.now
            for await _ in signal.wakes {
                await signal.settleBeforeCheck()
                guard !Task.isCancelled, let self, self.tabWatches[ownerID]?.contains(where: { $0.id == watch.id }) == true else { return }
                let current: AgentWatchOwner
                if let lasting {
                    current = lasting
                } else {
                    guard let owningSession, !owningSession.hasEnded else { return }
                    if owningSession.isTakenOver { continue }
                    current = .session(owningSession)
                }
                guard let access = self.watchAccess(of: current) else {
                    self.endWatches(of: ownerID)
                    return
                }
                let (client, state) = access
                let tools = self.toolHost()
                switch await tools.watchPage(watch.tabID, handle: watch.handle, client: client, state: state) {
                case .outcome(let failure):
                    guard !Task.isCancelled, self.watchAccess(of: current) != nil else { return }
                    switch AgentWatchFailure(code: failure.result.code, isCurrent: client.isCurrent) {
                    case .retry:
                        signal.wake(after: pause)
                        continue
                    case .tabClosed:
                        self.endQuietly(watch, of: current, notice: localized("Watch \(watch.id) on \(watch.tabName) ended: the tab closed."),
                                        sourceNotice: "Watch \(watch.id) on \(watch.handle) ended: the tab closed.")
                        return
                    case .tabLeftSession:
                        self.endQuietly(watch, of: current, notice: localized("Watch \(watch.id) on \(self.currentName(of: watch)) ended: this session no longer reads the tab."),
                                        sourceNotice: "Watch \(watch.id) on \(watch.handle) ended: this client no longer reads the tab.")
                        return
                    }
                case .value(let page):
                    guard !Task.isCancelled else { return }
                    if let what = watch.condition.fired(page, previous: previous) {
                        // A repeating watch fires at most once an interval, so what it finds sooner is checked again when the interval ends.
                        let rest = restEnds - .now
                        guard rest <= .zero else {
                            signal.wake(after: rest)
                            continue
                        }
                        self.fire(watch, what: what, ends: !watch.repeats, of: current, state: state)
                        if !watch.repeats { return }
                        restEnds = .now + pause
                    }
                    previous = page
                }
            }
        }
    }

    /// Ends a watch the user's action ended: a session's transcript shows `notice`, and the agent gets no turn; an outside client learns of it as an event of its next call.
    private func endQuietly(_ watch: AgentTabWatch, of owner: AgentWatchOwner, notice: String, sourceNotice: String) {
        tabWatches[owner.id]?.removeAll { $0.id == watch.id }
        watchTasks[Self.watchKey(watch.id, owner.id)] = nil
        switch owner {
        case .session(let session): session.note(notice)
        case .grant, .plugin: watchAccess(of: owner)?.state.record(.decided(sourceNotice), tab: watch.tabID)
        }
    }

    /// Tells the agent: for a session, as an event of its next call while a turn runs or the user holds the session, or else in a turn Arch starts; for an outside client, as an event of its next call.
    private func fire(_ watch: AgentTabWatch, what: String, ends: Bool, of owner: AgentWatchOwner, state: AgentGrantState) {
        if ends {
            tabWatches[owner.id]?.removeAll { $0.id == watch.id }
            watchTasks[Self.watchKey(watch.id, owner.id)] = nil
        }
        guard case .session(let session) = owner else {
            return state.record(.watchFired(id: watch.id, what: what, note: watch.note), tab: watch.tabID)
        }
        let message = "Arch, not the user: watch \(watch.id) on \(watch.handle) fired: \(what)." + (watch.note.map { " Your note: \($0)" } ?? "") + " Go on with the task the watch was for."
        if !session.startArchTurn(notice: localized("Watch \(watch.id) fired on \(currentName(of: watch))"), message: message) {
            session.toolState.record(.watchFired(id: watch.id, what: what, note: watch.note), tab: watch.tabID)
        }
    }
}

/// A session's watch on a tab, as the tab's sidebar row marks it: the session to show and its title, and what the watch waits for in the panel's words.
public struct AgentTabWatchMark: Equatable, Identifiable, Sendable {
    public let sessionID: UUID
    public let sessionTitle: String
    public let watchID: String
    public let condition: String

    public var id: String { "\(sessionID.uuidString)/\(watchID)" }
}
