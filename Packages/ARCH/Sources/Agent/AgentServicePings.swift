// The service's side of scheduled pings (docs/agents.md, Scheduled pings): schedule_ping, list_pings, and cancel_ping, the one timer that wakes at the next due ping, and the list the panel's sidebar shows, where the user runs, pauses, edits, and deletes pings.
// A due ping starts a turn in its session whose notice says it is a scheduled ping. A session that is not open, as after Arch quit, reopens first as choosing its conversation in the sidebar does; one that runs a turn, is held by the user, or failed keeps the ping due until it can take it. Deleting the session deletes its pings.
import AgentControl
import AppKit
import Foundation

/// A row of the panel sidebar's list of scheduled pings.
public struct AgentPingRow: Identifiable, Equatable {
    public let id: UUID
    public let message: String
    /// The schedule in plain words, such as "Every day at 9:00".
    public let schedule: String
    public let nextRun: Date
    public let sessionID: UUID
    public let sessionTitle: String
    public let isPaused: Bool
    /// Due, and waiting for its session to finish a turn or for the user to hand it back.
    public let isWaiting: Bool
}

/// What became of a ping's run.
enum AgentPingDelivery: Equatable {
    /// The session started the ping's turn.
    case delivered
    /// The session cannot take it now: it runs a turn, the user holds it, it failed, or its conversation could not reopen. The ping stays due.
    case waiting
    /// The session and its conversation are gone, and its pings go too.
    case gone
}

extension AgentService {
    /// How long a due ping that its session could not take waits before Arch tries again, besides the end of the session's turn.
    static let pingRetrySeconds: TimeInterval = 30

    // MARK: Agent tools

    /// schedule_ping, list_pings, or cancel_ping for an in-app session; nil for any other tool.
    func pingTool(_ call: AgentToolCall, in session: AgentSession) -> AgentToolHost.Outcome? {
        guard ["schedule_ping", "list_pings", "cancel_ping"].contains(call.name), let tool = AgentToolCatalog.tool(named: call.name) else { return nil }
        if let problem = AgentToolHost.problem(with: call.arguments, for: tool) { return AgentToolHost.error("invalidArguments", problem) }
        switch call.name {
        case "schedule_ping": return schedulePing(call.arguments, in: session)
        case "list_pings": return AgentToolHost.Outcome(result: listPings(of: session))
        default: return cancelPing(call.arguments, in: session)
        }
    }

    /// schedule_ping: checks the schedule and keeps the ping, which runs in this session.
    func schedulePing(_ arguments: [String: AgentJSON], in session: AgentSession) -> AgentToolHost.Outcome {
        let now = dependencies.now()
        let plan: AgentPingPlan
        do {
            plan = try AgentPingPlan.parse(arguments, now: now, calendar: pingCalendar)
        } catch {
            return AgentToolHost.error("invalidArguments", (error as? AgentPingPlan.Problem)?.message ?? "\(error)")
        }
        let number = (pingHandleCounts[session.id] ?? 0) + 1
        pingHandleCounts[session.id] = number
        var ping = AgentPing(id: UUID(), sessionID: session.id, personaID: session.personaID, handle: "p\(number)", message: plan.message, schedule: plan.schedule,
                             until: plan.until, remainingRuns: plan.count, nextRun: plan.firstRun, isPaused: false, createdAt: now, lastRun: nil)
        ping.isKept = session.origin == .app && !session.isPrivate
        pings.append(ping)
        pingsDidChange()
        let sentence = plan.schedule.sentence(calendar: pingCalendar)
        var text = "Scheduled ping \(ping.handle), \(sentence), first at \(AgentPingSchedule.agentDate(plan.firstRun, calendar: pingCalendar))."
        text += " When it is due, Arch starts a turn in this session with your message, and reopens the conversation first when it is not open. A run missed while Arch was not running or the Mac slept runs once at the next chance."
        if !ping.isKept { text += " This session is not kept after it ends, so its pings end with it." }
        text += " End it with cancel_ping."
        return AgentToolHost.Outcome(result: AgentToolResult(status: .ok, text: text, structured: ping.row(calendar: pingCalendar)),
                                     step: "Schedule ping \(ping.handle)", shownStep: localized("Schedule a ping: \(plan.schedule.userSentence(calendar: pingCalendar))"))
    }

    /// list_pings: the session's pings, soonest first.
    func listPings(of session: AgentSession) -> AgentToolResult {
        let mine = pings.filter { $0.sessionID == session.id }
        let text = mine.isEmpty ? "This session has no scheduled pings." : mine.map { $0.line(calendar: pingCalendar) }.joined(separator: "\n")
        return AgentToolResult(status: .ok, text: text, structured: ["pings": .array(mine.map { $0.row(calendar: pingCalendar) })])
    }

    /// cancel_ping: deletes one of the session's pings.
    func cancelPing(_ arguments: [String: AgentJSON], in session: AgentSession) -> AgentToolHost.Outcome {
        let handle = arguments["ping"]?.stringValue ?? ""
        guard let ping = pings.first(where: { $0.sessionID == session.id && $0.handle == handle }) else {
            return AgentToolHost.Outcome(result: AgentToolResult(status: .error, code: "pingNotFound", text: "This session has no scheduled ping \(handle)."))
        }
        pings.removeAll { $0.id == ping.id }
        pingsDidChange()
        return AgentToolHost.Outcome(result: AgentToolResult(status: .ok, text: "Cancelled the scheduled ping \(handle).", structured: ["ping": .string(handle)]),
                                     step: "Cancel ping \(handle)", shownStep: localized("Cancel the ping: \(ping.schedule.userSentence(calendar: pingCalendar))"))
    }

    // MARK: The user's list

    /// The Persona's pings as the panel sidebar lists them: soonest first, paused ones last.
    public func pingRows(in personaID: UUID) -> [AgentPingRow] {
        let now = dependencies.now()
        return pings.filter { $0.personaID == personaID }
            .sorted { ($0.isPaused ? 1 : 0, $0.nextRun) < ($1.isPaused ? 1 : 0, $1.nextRun) }
            .map { ping in
                AgentPingRow(id: ping.id, message: ping.message, schedule: ping.schedule.userSentence(calendar: pingCalendar), nextRun: ping.nextRun, sessionID: ping.sessionID,
                             sessionTitle: sessionTitle(of: ping.sessionID), isPaused: ping.isPaused, isWaiting: !ping.isPaused && ping.nextRun <= now)
            }
    }

    public func ping(withID id: UUID) -> AgentPing? {
        pings.first { $0.id == id }
    }

    /// Run Now: the ping runs at once in its session, which reopens first when it is not open; its schedule stays. While the session cannot take it, it runs as soon as the session can, unless it is paused. False when it could not run or wait.
    @discardableResult public func runPingNow(_ id: UUID) -> Bool {
        guard let ping = ping(withID: id) else { return false }
        let now = dependencies.now()
        switch deliver(ping, at: now, byUser: true) {
        case .delivered:
            finishRun(of: id, at: now, keepsNextRun: true)
            return true
        case .waiting:
            guard !ping.isPaused, let index = pings.firstIndex(where: { $0.id == id }) else { return false }
            pings[index].nextRun = min(pings[index].nextRun, now)
            pingsDidChange()
            return true
        case .gone:
            deletePings(ofSession: ping.sessionID)
            return false
        }
    }

    /// Pause and Resume. A repeating ping that resumes runs next at its first time after now; a ping that runs once keeps its time, and runs at once when that time has passed.
    public func setPingPaused(_ id: UUID, _ paused: Bool) {
        guard let index = pings.firstIndex(where: { $0.id == id }), pings[index].isPaused != paused else { return }
        pings[index].isPaused = paused
        let now = dependencies.now()
        if !paused, pings[index].schedule.repeats, pings[index].nextRun <= now {
            guard let next = pings[index].schedule.nextRun(after: now, calendar: pingCalendar), pings[index].until.map({ next <= $0 }) ?? true else {
                pings.remove(at: index)
                return pingsDidChange()
            }
            pings[index].nextRun = next
        }
        pingsDidChange()
    }

    /// Edit…: a new message and schedule. A schedule that changed counts its next run from now; until and the count stay for a repeating schedule and go for one that runs once. False when the draft does not check (`AgentPingDraft.problem(now:)`).
    @discardableResult public func editPing(_ id: UUID, _ draft: AgentPingDraft) -> Bool {
        guard let index = pings.firstIndex(where: { $0.id == id }) else { return false }
        let now = dependencies.now()
        var schedule = draft.schedule(now: now, calendar: pingCalendar)
        let old = pings[index]
        // An unchanged interval keeps the time it counts from.
        if case .interval(let every, let unit, _) = schedule, case .interval(every, unit, let from) = old.schedule { schedule = .interval(every: every, unit: unit, from: from) }
        if schedule == old.schedule {
            // The same schedule keeps its next run, also one that is due and waits for its session.
            let message = draft.message.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty, message.count <= AgentPingPlan.maximumMessageCharacters else { return false }
            pings[index].message = message
            pingsDidChange()
            return true
        }
        let until = schedule.repeats ? old.until : nil
        let count = schedule.repeats ? old.remainingRuns : nil
        guard let plan = try? AgentPingPlan.check(message: draft.message, schedule: schedule, until: until, count: count, now: now, calendar: pingCalendar) else { return false }
        pings[index].message = plan.message
        pings[index].nextRun = plan.firstRun
        pings[index].lastWaitedAt = nil
        pings[index].schedule = schedule
        pings[index].until = until
        pings[index].remainingRuns = count
        pingsDidChange()
        return true
    }

    /// Delete…: the ping goes.
    public func deletePing(_ id: UUID) {
        guard pings.contains(where: { $0.id == id }) else { return }
        pings.removeAll { $0.id == id }
        pingsDidChange()
    }

    /// A deleted session's pings go with it.
    func deletePings(ofSession id: UUID) {
        pingHandleCounts[id] = nil
        guard pings.contains(where: { $0.sessionID == id }) else { return savePings() }
        pings.removeAll { $0.sessionID == id }
        pingsDidChange()
    }

    private func sessionTitle(of id: UUID) -> String {
        session(withID: id)?.title ?? savedSessions.first { $0.id == id }?.title ?? ""
    }

    // MARK: Running

    /// Reads the kept pings at launch: a ping whose conversation is gone goes, and a ping that came due while Arch was not running runs once, when the timer first wakes.
    func loadPings() {
        let file = pingStore.load()
        let kept = Set(savedSessions.map(\.id))
        pings = file.pings.filter { kept.contains($0.sessionID) }.sorted { $0.nextRun < $1.nextRun }
        pingHandleCounts = Dictionary(file.handleCounts.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } }, uniquingKeysWith: max)
        if pings.count != file.pings.count { savePings() }
        observeClockForPings()
        schedulePingTimer()
    }

    /// Writes the kept pings and sets the timer again.
    func pingsDidChange() {
        pings.sort { $0.nextRun < $1.nextRun }
        savePings()
        schedulePingTimer()
    }

    func savePings() {
        let kept = pings.filter(\.isKept)
        let sessions = Set(kept.map(\.sessionID)).union(savedSessions.map(\.id))
        let counts = pingHandleCounts.filter { sessions.contains($0.key) }
        pingStore.save(AgentPingFile(pings: kept, handleCounts: Dictionary(uniqueKeysWithValues: counts.map { ($0.key.uuidString, $0.value) })))
    }

    /// The one timer: at the soonest ping that is not paused, or, while a due ping waits for its session, at the next retry.
    func schedulePingTimer() {
        pingTimer?.invalidate()
        pingTimer = nil
        let now = dependencies.now()
        let active = pings.filter { !$0.isPaused }
        let due = active.filter { $0.nextRun <= now }
        let wait: TimeInterval
        if due.contains(where: { $0.lastWaitedAt == nil }) {
            wait = 0
        } else {
            let soonest = active.filter { $0.nextRun > now }.map { $0.nextRun.timeIntervalSince(now) }.min()
            guard let next = [soonest, due.isEmpty ? nil : Self.pingRetrySeconds].compactMap({ $0 }).min() else { return }
            wait = next
        }
        let timer = Timer(fire: Date().addingTimeInterval(max(0, wait)), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.firePingsDue() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        pingTimer = timer
    }

    func stopPingTimer() {
        pingTimer?.invalidate()
        pingTimer = nil
        for (center, observer) in pingObservers { center.removeObserver(observer) }
        pingObservers = []
    }

    /// A timer does not count the time the Mac sleeps, so waking sets it again from the clock; so does a change of the clock. A change of time zone moves the next run of daily and weekly pings to the new zone's clock time.
    private func observeClockForPings() {
        guard pingObservers.isEmpty else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        pingObservers.append((workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.firePingsDue() }
        }))
        let center = NotificationCenter.default
        pingObservers.append((center, center.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.firePingsDue() }
        }))
        pingObservers.append((center, center.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.timeZoneDidChange() }
        }))
    }

    /// Daily and weekly pings that are not yet due run next at their clock time in the new time zone.
    func timeZoneDidChange() {
        let now = dependencies.now()
        for index in pings.indices where pings[index].nextRun > now {
            switch pings[index].schedule {
            case .daily, .weekly:
                if let next = pings[index].schedule.nextRun(after: now, calendar: pingCalendar) { pings[index].nextRun = next }
            default: break
            }
        }
        pingsDidChange()
    }

    /// Runs every ping that is due and not paused, soonest first, each in its session. One that its session cannot take stays due, and Arch tries again when that session's turn ends, or after `pingRetrySeconds`. A repeating ping then runs next at its first time after now, so that runs missed while Arch was not running or the Mac slept run once.
    func firePingsDue() {
        // Before Arch has read its agent settings, a reopened session would start with defaults.
        guard state != .reading else {
            pingTimer?.invalidate()
            let timer = Timer(fire: Date().addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.firePingsDue() } }
            RunLoop.main.add(timer, forMode: .common)
            pingTimer = timer
            return
        }
        let now = dependencies.now()
        let due = pings.filter { !$0.isPaused && $0.nextRun <= now }.map(\.id)
        for id in due {
            guard let ping = ping(withID: id) else { continue }
            switch deliver(ping, at: now, byUser: false) {
            case .delivered:
                finishRun(of: id, at: now, keepsNextRun: false)
            case .waiting:
                if let index = pings.firstIndex(where: { $0.id == id }) { pings[index].lastWaitedAt = now }
            case .gone:
                deletePings(ofSession: ping.sessionID)
            }
        }
        pingsDidChange()
    }

    /// A session whose turn ended takes a ping that came due meanwhile.
    func sessionMayTakePings(_ session: AgentSession) {
        let now = dependencies.now()
        guard pings.contains(where: { $0.sessionID == session.id && !$0.isPaused && $0.nextRun <= now }) else { return }
        // After the turn's end has settled, so that the session takes a new turn.
        Task { @MainActor [weak self] in self?.firePingsDue() }
    }

    /// Starts the ping's turn in its session: an open one at once; an ended one that the panel still lists, or a conversation Arch kept, reopens first as choosing it in the sidebar does.
    func deliver(_ ping: AgentPing, at now: Date, byUser: Bool) -> AgentPingDelivery {
        let isKept = ping.isKept && savedSessions.contains { $0.id == ping.sessionID }
        var target = session(withID: ping.sessionID)
        if let open = target, open.hasEnded {
            guard isKept else { return .gone }
            retireEndedSession(open.id)
            target = nil
        }
        if target == nil {
            guard isKept else { return .gone }
            // A conversation that was deleted, or whose Persona was, has nowhere to run, so its pings end rather than wait forever.
            guard let saved = savedSessions.first(where: { $0.id == ping.sessionID }), !host.spaces(in: saved.personaID).isEmpty else { return .gone }
            target = try? reopenSession(ping.sessionID)
        }
        guard let session = target else { return .waiting }
        let message = pingMessage(ping, at: now, byUser: byUser)
        return session.startArchTurn(notice: localized("Scheduled ping: \(ping.message)"), message: message) ? .delivered : .waiting
    }

    /// What the model receives: that the message is Arch's, not the user's, which ping it is, when it was due, and the agent's own message.
    func pingMessage(_ ping: AgentPing, at now: Date, byUser: Bool) -> String {
        let calendar = pingCalendar
        var text = "Arch, not the user: your scheduled ping \(ping.handle) (\(ping.schedule.sentence(calendar: calendar))) "
        if byUser {
            text += "runs now because the user chose Run Now in Arch's list of scheduled pings."
        } else if now.timeIntervalSince(ping.nextRun) > 60 {
            text += "was due at \(AgentPingSchedule.agentDate(ping.nextRun, calendar: calendar)) and runs now, at \(AgentPingSchedule.agentDate(now, calendar: calendar)), since Arch was not running, the Mac slept, or this session was busy."
        } else {
            text += "is due now, at \(AgentPingSchedule.agentDate(now, calendar: calendar))."
        }
        text += " Your message: \(ping.message)"
        return text
    }

    /// After a run: the ping's next run, or its end once it has none.
    private func finishRun(of id: UUID, at now: Date, keepsNextRun: Bool) {
        guard let index = pings.firstIndex(where: { $0.id == id }) else { return }
        var ping = pings[index]
        ping.lastWaitedAt = nil
        if ping.advance(ranAt: now, keepsNextRun: keepsNextRun, calendar: pingCalendar) {
            pings[index] = ping
        } else {
            pings.remove(at: index)
        }
    }
}
