// Scheduled pings (docs/agents.md, Scheduled pings): schedule_ping's arguments and their checks, the next run by the calendar across daylight saving changes, a run missed while Arch was not running that runs once at launch and then keeps its schedule, the file that keeps pings, deletion with the session, the tools, and the user's list.
import AgentControl
import AI
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct ScheduledPingTests {
    nonisolated static let model = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")

    /// A calendar in New York, whose clocks move on 2026-03-08 and 2026-11-01.
    nonisolated static var newYork: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    nonisolated static func date(_ text: String, _ calendar: Calendar = newYork) -> Date {
        AgentPingPlan.date(text, calendar: calendar)!
    }

    private func plan(_ arguments: [String: AgentJSON], now: Date = date("2026-12-14T10:00")) throws -> AgentPingPlan {
        try AgentPingPlan.parse(arguments, now: now, calendar: Self.newYork)
    }

    private func problem(_ arguments: [String: AgentJSON], now: Date = date("2026-12-14T10:00")) -> String? {
        do {
            _ = try plan(arguments, now: now)
            return nil
        } catch {
            return (error as? AgentPingPlan.Problem)?.message
        }
    }

    // MARK: Parsing and checks

    @Test func scheduleArgumentsParseAndCheck() throws {
        // A date and time without an offset is in the Mac's time zone; one with an offset keeps it.
        #expect(try plan(["message": "Check", "at": "2026-12-20T14:00"]).schedule == .once(at: Self.date("2026-12-20T19:00:00Z")))
        #expect(try plan(["message": "Check", "at": "2026-12-20 14:00"]).firstRun == Self.date("2026-12-20T19:00:00Z"))
        #expect(try plan(["message": "Check", "at": "2026-12-20T14:00:00+09:00"]).firstRun == Self.date("2026-12-20T05:00:00Z"))
        #expect(problem(["message": "Check", "at": "next Friday"])?.contains("ISO 8601") == true)
        #expect(problem(["message": "Check", "at": "2026-12-14T09:59"])?.contains("not after now") == true)
        #expect(problem(["message": "Check", "at": "2026-12-20T14:00", "count": 2])?.contains("runs once") == true)
        // Exactly one kind of schedule.
        #expect(problem(["message": "Check"])?.contains("one of at") == true)
        #expect(problem(["message": "Check", "at": "2026-12-20T14:00", "time": "09:00"])?.contains("one of at") == true)
        #expect(problem(["message": " ", "time": "09:00"])?.contains("message needs a text") == true)
        #expect(problem(["message": .string(String(repeating: "a", count: 2_001)), "time": "09:00"])?.contains("2,000") == true)
        // An interval of at least five minutes, with a unit.
        let now = Self.date("2026-12-14T10:00")
        #expect(try plan(["message": "Check", "every": 5, "unit": "minutes"]).schedule == .interval(every: 5, unit: .minutes, from: now))
        #expect(try plan(["message": "Check", "every": 5, "unit": "minutes"]).firstRun == now.addingTimeInterval(300))
        #expect(problem(["message": "Check", "every": 4, "unit": "minutes"])?.contains("at most once every 5 minutes") == true)
        #expect(problem(["message": "Check", "every": 0, "unit": "hours"])?.contains("at least 1") == true)
        #expect(problem(["message": "Check", "every": 2])?.contains("needs unit") == true)
        #expect(problem(["message": "Check", "time": "09:00", "unit": "days"])?.contains("unit goes with every") == true)
        #expect(problem(["message": "Check", "every": 366, "unit": "days"])?.contains("365 days") == true)
        // A daily time, or weekly on named days.
        #expect(try plan(["message": "Check", "time": "9:05"]).schedule == .daily(hour: 9, minute: 5))
        #expect(try plan(["message": "Check", "time": "09:00", "weekdays": ["friday", "monday"]]).schedule == .weekly(weekdays: [2, 6], hour: 9, minute: 0))
        #expect(problem(["message": "Check", "time": "25:00"])?.contains("HH:MM") == true)
        #expect(problem(["message": "Check", "every": 1, "unit": "days", "weekdays": ["monday"]])?.contains("weekdays goes with time") == true)
        // until and count leave a run.
        #expect(try plan(["message": "Check", "time": "09:00", "until": "2026-12-31T23:59", "count": 3]).count == 3)
        #expect(problem(["message": "Check", "time": "09:00", "until": "2026-12-15T08:00"])?.contains("comes before the first run") == true)
        #expect(problem(["message": "Check", "time": "09:00", "count": 0])?.contains("at least 1") == true)
    }

    // MARK: Next runs

    @Test func nextRunsFollowTheCalendarAcrossDaylightSavingChanges() throws {
        let calendar = Self.newYork
        // A daily time keeps its clock time when the clocks move forward: 23 hours apart that day.
        let beforeSpring = Self.date("2026-03-07T09:00")
        let spring = try #require(AgentPingSchedule.daily(hour: 9, minute: 0).nextRun(after: beforeSpring, calendar: calendar))
        #expect(spring == Self.date("2026-03-08T09:00"))
        #expect(spring.timeIntervalSince(beforeSpring) == 23 * 3_600)
        // A run at the exact time looks for the next one.
        #expect(AgentPingSchedule.daily(hour: 9, minute: 0).nextRun(after: spring, calendar: calendar) == Self.date("2026-03-09T09:00"))
        // A time the change skips runs at the next time that exists that day.
        let skipped = try #require(AgentPingSchedule.daily(hour: 2, minute: 30).nextRun(after: Self.date("2026-03-07T12:00"), calendar: calendar))
        #expect(calendar.component(.day, from: skipped) == 8 && calendar.component(.hour, from: skipped) == 3)
        // A time the change repeats runs the first time, a day after the day before's.
        let beforeFall = Self.date("2026-10-31T01:30")
        let fall = try #require(AgentPingSchedule.daily(hour: 1, minute: 30).nextRun(after: beforeFall, calendar: calendar))
        #expect(fall.timeIntervalSince(beforeFall) == 24 * 3_600)
        // Days count by the calendar and keep the clock time; hours count elapsed time.
        let daily = AgentPingSchedule.interval(every: 1, unit: .days, from: beforeSpring)
        #expect(daily.nextRun(after: beforeSpring, calendar: calendar) == Self.date("2026-03-08T09:00"))
        #expect(daily.nextRun(after: Self.date("2026-03-10T10:00"), calendar: calendar) == Self.date("2026-03-11T09:00"))
        let hourly = AgentPingSchedule.interval(every: 2, unit: .hours, from: beforeSpring)
        #expect(hourly.nextRun(after: Self.date("2026-03-08T12:00"), calendar: calendar) == beforeSpring.addingTimeInterval(28 * 3_600))
        // A weekly schedule takes the nearest of its days: from a Wednesday, the Friday.
        let weekly = AgentPingSchedule.weekly(weekdays: [2, 6], hour: 9, minute: 0)
        #expect(weekly.nextRun(after: Self.date("2026-12-16T10:00"), calendar: calendar) == Self.date("2026-12-18T09:00"))
        #expect(weekly.nextRun(after: Self.date("2026-12-18T10:00"), calendar: calendar) == Self.date("2026-12-21T09:00"))
        // A ping that runs once has no run after its time.
        #expect(AgentPingSchedule.once(at: spring).nextRun(after: spring, calendar: calendar) == nil)
    }

    @Test func aMissedRepeatingPingRunsOnceThenKeepsItsSchedule() {
        let calendar = Self.newYork
        var ping = AgentPing(id: UUID(), sessionID: UUID(), personaID: UUID(), handle: "p1", message: "Check", schedule: .daily(hour: 9, minute: 0), until: nil,
                             remainingRuns: 3, nextRun: Self.date("2026-12-10T09:00"), isPaused: false, createdAt: Self.date("2026-12-09T09:00"), lastRun: nil)
        // Four days missed: one run now, the next at the next 9:00, and one run counted.
        let ran1 = ping.advance(ranAt: Self.date("2026-12-14T10:00"), calendar: calendar)
        #expect(ran1)
        #expect(ping.nextRun == Self.date("2026-12-15T09:00") && ping.remainingRuns == 2)
        // Run Now keeps the next run.
        let ran2 = ping.advance(ranAt: Self.date("2026-12-14T11:00"), keepsNextRun: true, calendar: calendar)
        #expect(ran2)
        #expect(ping.nextRun == Self.date("2026-12-15T09:00") && ping.remainingRuns == 1)
        // The last counted run ends the ping, as a run after until does.
        let ran3 = ping.advance(ranAt: Self.date("2026-12-15T09:00"), calendar: calendar)
        #expect(!ran3)
        ping.remainingRuns = nil
        ping.until = Self.date("2026-12-16T08:00")
        let ran4 = ping.advance(ranAt: Self.date("2026-12-15T09:00"), calendar: calendar)
        #expect(!ran4)
    }

    @Test func schedulesReadInPlainWords() {
        let calendar = Self.newYork
        let english = Locale(identifier: "en_US")
        #expect(AgentPingSchedule.daily(hour: 9, minute: 0).userSentence(calendar: calendar, locale: english) == "Every day at 9:00\u{202F}AM")
        #expect(AgentPingSchedule.interval(every: 30, unit: .minutes, from: Date()).userSentence(calendar: calendar, locale: english) == "Every 30 minutes")
        #expect(AgentPingSchedule.interval(every: 1, unit: .hours, from: Date()).userSentence(calendar: calendar, locale: english) == "Every hour")
        #expect(AgentPingSchedule.weekly(weekdays: [6, 2], hour: 14, minute: 0).userSentence(calendar: calendar, locale: english) == "Every Monday and Friday at 2:00\u{202F}PM")
        #expect(AgentPingSchedule.weekly(weekdays: [6, 2], hour: 14, minute: 0).sentence(calendar: calendar) == "every Monday and Friday at 14:00")
        #expect(AgentPingSchedule.interval(every: 1, unit: .days, from: Date()).sentence(calendar: calendar) == "every day")
    }

    // MARK: Persistence

    @Test func theFileKeepsPingsAcrossLaunches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("arch-pings-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AgentPingStore(fileURL: folder.appendingPathComponent("Agent/Pings.json"))
        #expect(store.load() == AgentPingFile())
        let ping = AgentPing(id: UUID(), sessionID: UUID(), personaID: UUID(), handle: "p2", message: "Calendar", schedule: .weekly(weekdays: [2], hour: 8, minute: 30),
                             until: Self.date("2027-01-01T00:00"), remainingRuns: 4, nextRun: Self.date("2026-12-21T08:30"), isPaused: true,
                             createdAt: Self.date("2026-12-14T10:00"), lastRun: nil)
        let file = AgentPingFile(pings: [ping], handleCounts: [ping.sessionID.uuidString: 2])
        store.save(file)
        store.finishWrites()
        #expect(store.load() == file)
        let attributes = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o600)
    }

    // MARK: Sessions

    private func start(_ service: AgentService, _ harness: Harness, task: String = "Plan my mornings", mode: AgentAccessLevel = .readOnly) async throws -> (AgentSession, FakeRunner, any AgentSessionTools) {
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: task, personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(Self.model))
        try await waitUntil { session.model != nil }
        return (session, runner, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    private func endTurn(_ session: AgentSession, _ runner: FakeRunner) async throws {
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
    }

    /// The tools in every mode: schedule_ping keeps a ping and names it, list_pings lists it, and cancel_ping ends it; a bad schedule is refused with its problem.
    @Test func theToolsScheduleListAndCancel() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, _, tools) = try await start(service, harness, mode: .readOnly)
        #expect(service.listedTools(for: session).contains("schedule_ping"))
        let scheduled = await call(tools, "schedule_ping", ["message": "Check the calendar", "time": "09:00"])
        #expect(scheduled.status == .ok && scheduled.structured?["ping"] == "p1")
        #expect(scheduled.text.contains("Scheduled ping p1, every day at 09:00"))
        let step = session.items.lazy.compactMap { item -> AgentStep? in if case .step(let step) = item.kind, step.tool == "schedule_ping" { return step } else { return nil } }.last
        #expect(step?.sourceSentence == "Schedule ping p1")
        #expect(await call(tools, "schedule_ping", ["message": "Too soon", "every": 1, "unit": "minutes"]).code == "invalidArguments")
        #expect(await call(tools, "schedule_ping", ["message": "Past", "at": "2001-01-01T00:00"]).code == "invalidArguments")
        _ = await call(tools, "schedule_ping", ["message": "Look again", "every": 2, "unit": "hours"])
        let listed = await call(tools, "list_pings")
        #expect(listed.text.contains("p1: every day at 09:00") && listed.text.contains("p2: every 2 hours") && listed.text.contains("Message: Check the calendar"))
        #expect(await call(tools, "cancel_ping", ["ping": "p1"]).status == .ok)
        #expect(await call(tools, "cancel_ping", ["ping": "p1"]).code == "pingNotFound")
        #expect(service.pings.map(\.handle) == ["p2"])
        // A cancelled ping's handle is not given again.
        #expect(await call(tools, "schedule_ping", ["message": "Again", "time": "10:00"]).structured?["ping"] == "p3")
    }

    /// A due ping starts a turn in its open session with a notice that names it a scheduled ping; while the session runs a turn, the ping waits and runs when the turn ends. A repeating ping then runs next at its next time.
    @Test func aDuePingStartsATurnInItsSession() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner, tools) = try await start(service, harness)
        _ = await call(tools, "schedule_ping", ["message": "Read the calendar", "every": 10, "unit": "minutes"])
        try await endTurn(session, runner)
        harness.now = harness.now.addingTimeInterval(10 * 60)
        service.firePingsDue()
        try await waitUntil { runner.sent.last?.contains("Arch, not the user: your scheduled ping p1 (every 10 minutes) is due now") == true }
        #expect(runner.sent.last?.hasSuffix("Your message: Read the calendar") == true)
        #expect(session.isTurnRunning)
        #expect(session.items.contains { $0.kind == .notice("Scheduled ping: Read the calendar") })
        #expect(!session.items.contains { if case .user(let text) = $0.kind { return text.contains("scheduled ping") } else { return false } })
        #expect(service.pings.first?.nextRun == harness.now.addingTimeInterval(10 * 60))
        // Due while the turn runs: it waits, and runs as the turn ends.
        harness.now = harness.now.addingTimeInterval(10 * 60)
        let sent = runner.sent.count
        service.firePingsDue()
        #expect(runner.sent.count == sent)
        #expect(service.pingRows(in: session.personaID).first?.isWaiting == true)
        // The ping's turn starts as this one ends, so the wait is for its message rather than for an idle session.
        runner.emit(.turnFinished(.completed))
        try await waitUntil { runner.sent.count == sent + 1 }
        #expect(service.pingRows(in: session.personaID).first?.isWaiting == false)
    }

    /// After a quit: a ping that came due while Arch was not running reopens its kept conversation and runs once, not once per missed run, and keeps its schedule.
    @Test func aPingMissedWhileArchWasNotRunningRunsOnceAtLaunch() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner, tools) = try await start(service, harness)
        _ = await call(tools, "schedule_ping", ["message": "Morning check", "every": 1, "unit": "hours"])
        try await endTurn(session, runner)
        await service.endSessionsForQuit()
        service.stopPingTimer()
        // Three hours later, Arch launches again.
        harness.now = harness.now.addingTimeInterval(3 * 3_600 + 60)
        let relaunched = try await harness.makeOpenService()
        #expect(relaunched.pings.map(\.message) == ["Morning check"])
        try await waitUntil { relaunched.session(withID: session.id)?.isTurnRunning == true }
        let reopened = try #require(relaunched.session(withID: session.id))
        let reopenedRunner = try #require(harness.runners.last)
        let message = try #require(reopenedRunner.sent.last)
        #expect(message.contains("<earlier-conversation>") && message.contains("User: Plan my mornings"))
        #expect(message.contains("your scheduled ping p1 (every hour) was due at") && message.contains("since Arch was not running"))
        #expect(reopened.items.contains { $0.kind == .notice("Scheduled ping: Morning check") })
        #expect(reopenedRunner.sent.filter { $0.contains("scheduled ping p1") }.count == 1)
        let next = try #require(relaunched.pings.first?.nextRun)
        #expect(next > harness.now && next <= harness.now.addingTimeInterval(3_600))
        relaunched.stopPingTimer()
    }

    /// Deleting the session deletes its pings, also from the file; a ping whose conversation is gone at launch goes too.
    @Test func deletingTheSessionDeletesItsPings() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner, tools) = try await start(service, harness)
        _ = await call(tools, "schedule_ping", ["message": "Check", "time": "09:00"])
        try await endTurn(session, runner)
        service.pingStore.finishWrites()
        #expect(service.pingStore.load().pings.count == 1)
        await service.deleteSession(session.id)
        service.pingStore.finishWrites()
        #expect(service.pings.isEmpty && service.pingStore.load().pings.isEmpty)
        // A file that names a conversation Arch no longer keeps loses that ping at launch.
        let orphan = AgentPing(id: UUID(), sessionID: UUID(), personaID: session.personaID, handle: "p1", message: "Orphan", schedule: .daily(hour: 9, minute: 0),
                               until: nil, remainingRuns: nil, nextRun: harness.now.addingTimeInterval(3_600), isPaused: false, createdAt: harness.now, lastRun: nil)
        service.pingStore.save(AgentPingFile(pings: [orphan]))
        service.pingStore.finishWrites()
        let relaunched = try await harness.makeOpenService()
        #expect(relaunched.pings.isEmpty)
    }

    /// The user's list: rows by Persona with the schedule in plain words and the session's title; Pause keeps a ping from running, Resume moves a repeating one past now, Edit changes its message and schedule, Run Now runs it at once, and Delete removes it.
    @Test func theUserManagesPingsFromTheList() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let (session, runner, tools) = try await start(service, harness)
        _ = await call(tools, "schedule_ping", ["message": "Check", "every": 30, "unit": "minutes"])
        try await endTurn(session, runner)
        let id = try #require(service.pings.first?.id)
        let row = try #require(service.pingRows(in: session.personaID).first)
        #expect(row.sessionTitle == session.title && !row.isPaused)
        #expect(service.pingRows(in: FakeHost.workPersona.id).isEmpty)
        // Paused, a due ping does not run.
        service.setPingPaused(id, true)
        harness.now = harness.now.addingTimeInterval(3_600)
        let sent = runner.sent.count
        service.firePingsDue()
        #expect(runner.sent.count == sent)
        service.setPingPaused(id, false)
        #expect(try #require(service.ping(withID: id)).nextRun > harness.now)
        // Edit: a new message and a daily schedule.
        var draft = AgentPingDraft(try #require(service.ping(withID: id)))
        draft.message = "Check the news"
        draft.kind = .daily
        #expect(draft.problem(for: try #require(service.ping(withID: id)), now: harness.now) == nil)
        #expect(service.editPing(id, draft))
        #expect(service.ping(withID: id)?.message == "Check the news")
        if case .daily = service.ping(withID: id)?.schedule {} else { Issue.record("The schedule did not change to daily.") }
        var tooShort = draft
        tooShort.kind = .interval
        tooShort.every = 1
        tooShort.unit = .minutes
        #expect(draft.problem(for: try #require(service.ping(withID: id)), now: harness.now) == nil)
        #expect(tooShort.problem(for: try #require(service.ping(withID: id)), now: harness.now) != nil)
        #expect(!service.editPing(id, tooShort))
        // Run Now runs it at once and keeps the schedule.
        let next = service.ping(withID: id)?.nextRun
        #expect(service.runPingNow(id))
        #expect(runner.sent.last?.contains("runs now because the user chose Run Now") == true)
        #expect(service.ping(withID: id)?.nextRun == next)
        service.deletePing(id)
        #expect(service.pings.isEmpty)
    }
}
