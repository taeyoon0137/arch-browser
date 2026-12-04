import AI
import AppKit
import Combine
import Foundation
import Testing
@testable import Agent

@Suite @MainActor
struct GreetingTests {
    /// The time the store reads, moved by the test.
    final class Clock: @unchecked Sendable { var date = Date(timeIntervalSince1970: 1_796_000_000) }
    /// The one-shot timers the store set, recorded instead of added to the run loop.
    final class Timers { var scheduled: [(date: Date, fire: @MainActor () -> Void)] = [] }

    private func provider(_ names: [String]) -> AIProviderConfiguration {
        AIProviderConfiguration(name: "Test", kind: .http(.init(format: .chatCompletions, baseURL: URL(string: "https://example.test/v1")!)), models: names.map { AIModelConfiguration(name: $0) })
    }

    private func source(_ client: ScriptedClient, providers: [AIProviderConfiguration], selected: AIModelRef?, fast: [AIModelRef] = [], enabled: Bool = true) -> AgentGreeting.Source {
        .init(client: { client }, isEnabled: { enabled }, selectedModel: { selected }, providers: { providers }, fastModels: { fast })
    }

    /// A started store with its own notification centers and settings stream, so nothing reaches the app's.
    private func store(_ client: ScriptedClient, providers: [AIProviderConfiguration], selected: AIModelRef?, fast: [AIModelRef] = [], enabled: Bool = true,
                       clock: Clock = Clock(), timers: Timers = Timers(), settings: PassthroughSubject<Void, Never> = .init(),
                       workspace: NotificationCenter = .init(), app: NotificationCenter = .init()) -> AgentGreeting {
        let greeting = AgentGreeting(clock: { clock.date }, schedule: { timers.scheduled.append(($0, $1)) })
        greeting.start(source: source(client, providers: providers, selected: selected, fast: fast, enabled: enabled),
                       settingsChanges: settings.eraseToAnyPublisher(), workspace: workspace, app: app)
        return greeting
    }

    private func settle(_ greeting: AgentGreeting) async {
        await greeting.inFlight?.value
    }

    private nonisolated static func replies(_ number: Int) -> [ClientStep] { [.event(.text("Greeting \(number)")), .event(.finished(.completed))] }

    @Test func withoutASmallModelTheSelectedModelGreets() async {
        let p = provider(["", "heavy", "minimax"])
        let client = ScriptedClient { _ in [.event(.text("Hello")), .event(.finished(.completed))] }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "heavy"))
        await settle(greeting)
        #expect(greeting.latest?.text == "Hello" && client.requests.map(\.route) == [.models([AIModelRef(provider: p.id, model: "heavy")])])
    }

    @Test func oneRequestCarriesOnlyDateTimeAndLocale() async throws {
        let p = provider(["heavy", "gpt-6.1-luna"]), other = provider(["other-fast"])
        let fast = [AIModelRef(provider: other.id, model: "other-fast"), AIModelRef(provider: p.id, model: "heavy")]
        let client = ScriptedClient { _ in [.event(.text("좋은 아침이에요.")), .event(.finished(.completed))] }
        let greeting = AgentGreeting(schedule: { _, _ in })
        greeting.start(source: source(client, providers: [p, other], selected: AIModelRef(provider: p.id, model: "heavy"), fast: fast),
                             settingsChanges: Empty().eraseToAnyPublisher(), workspace: .init(), app: .init())
        await settle(greeting)
        #expect(client.requests.count == 1)
        let request = try #require(client.requests.first)
        #expect(!request.recordsContent)
        #expect(request.route == .models([AIModelRef(provider: p.id, model: "gpt-6.1-luna")]))
        #expect(request.tools.isEmpty && request.messages.count == 1 && request.messages[0].parts.count == 1)
        guard case .text(let value) = request.messages[0].parts[0] else { Issue.record("Expected only date/time/locale text"); return }
        #expect(value.hasPrefix("Local date and time: ") && value.contains("Locale: "))
    }

    /// A draft keeps the greeting it first showed after the store refreshes; a new draft takes the newer one; requests come one at a time, 14 minutes apart.
    @Test func aDraftKeepsItsGreetingAndTheNextTakesTheLatest() async throws {
        let p = provider(["haiku"]), clock = Clock()
        let client = ScriptedClient { Self.replies($0) }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"), clock: clock)
        #expect(greeting.inFlight != nil && greeting.refreshIfDue() == nil)
        await settle(greeting)
        let draft = AgentComposerContext(personaID: UUID(), spaceID: UUID(), place: "P / S", tab: nil)
        #expect(draft.greeting(from: greeting) == "Greeting 0")
        clock.date += 60
        #expect(greeting.refreshIfDue() == nil && client.requests.count == 1)
        clock.date += AgentGreeting.refreshInterval
        await greeting.refreshIfDue()?.value
        let next = AgentComposerContext(personaID: UUID(), spaceID: UUID(), place: "P / S", tab: nil)
        #expect(draft.greeting(from: greeting) == "Greeting 0" && next.greeting(from: greeting) == "Greeting 1" && client.requests.count == 2)
        // A draft the panel reopens takes the current greeting.
        draft.releaseGreeting()
        #expect(!draft.keepsGreeting && draft.greeting(from: greeting) == "Greeting 1" && draft.keepsGreeting)
    }

    /// When the timer set at a request fires, the next request starts and sets the following timer.
    @Test func theScheduledTimerStartsTheNextRequest() async throws {
        let p = provider(["haiku"]), clock = Clock(), timers = Timers()
        let client = ScriptedClient { Self.replies($0) }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"), clock: clock, timers: timers)
        await settle(greeting)
        let timer = try #require(timers.scheduled.last)
        #expect(timers.scheduled.count == 1 && timer.date == clock.date.addingTimeInterval(AgentGreeting.refreshInterval))
        clock.date = timer.date
        timer.fire()
        await settle(greeting)
        #expect(client.requests.count == 2 && greeting.textForNewDraft() == "Greeting 1")
        #expect(timers.scheduled.count == 2 && timers.scheduled[1].date == clock.date.addingTimeInterval(AgentGreeting.refreshInterval))
    }

    /// A greeting's 15 minutes count from the start of its request, so a slow reply is shown for less time, never longer.
    @Test func aSlowReplyIsShownOnlyUntil15MinutesAfterItsRequest() async {
        let p = provider(["haiku"]), clock = Clock()
        let start = clock.date
        let client = ScriptedClient { _ in [.perform { await MainActor.run { clock.date += 120 } }, .event(.text("Slow")), .event(.finished(.completed))] }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"), clock: clock)
        await settle(greeting)
        #expect(greeting.latest?.date == start && greeting.textForNewDraft() == "Slow")
        clock.date = start.addingTimeInterval(AgentGreeting.lifetime)
        #expect(greeting.textForNewDraft() != "Slow")
    }

    /// Each request sets the one-shot timer 14 minutes on, before the 15-minute lifetime of the greeting it brings ends.
    @Test func eachRequestSchedulesTheNextBeforeTheGreetingExpires() async {
        let p = provider(["haiku"]), clock = Clock()
        let client = ScriptedClient { Self.replies($0) }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"), clock: clock)
        let first = clock.date
        #expect(greeting.nextRefresh == first.addingTimeInterval(AgentGreeting.refreshInterval))
        await settle(greeting)
        clock.date = first.addingTimeInterval(AgentGreeting.refreshInterval)
        await greeting.refreshIfDue()?.value
        #expect(greeting.nextRefresh == clock.date.addingTimeInterval(AgentGreeting.refreshInterval))
        #expect(AgentGreeting.refreshInterval < AgentGreeting.lifetime && greeting.textForNewDraft() == "Greeting 1")
    }

    @Test func aFailureOrUnusableReplyKeepsThePreviousGreetingAndWaitsBeforeAsking() async {
        let p = provider(["haiku"]), clock = Clock()
        let failures: [[ClientStep]] = [[.fail(.cancelled)], [.event(.text("First line\nSecond line"))], [.event(.text("Bright Monday morning \u{2600}\u{FE0F}"))]]
        let client = ScriptedClient { $0 == 0 ? [.event(.text("Kept")), .event(.finished(.completed))] : failures[$0 - 1] }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"), clock: clock)
        await settle(greeting)
        for count in 2...4 {
            clock.date += AgentGreeting.refreshInterval
            await greeting.refreshIfDue()?.value
            // Shortly after a failure, neither the store nor an opening draft asks again.
            clock.date += 60
            #expect(greeting.refreshIfDue() == nil)
            _ = greeting.textForNewDraft()
            #expect(greeting.inFlight == nil && client.requests.count == count)
            clock.date -= 60
        }
        #expect(greeting.latest?.text == "Kept")
    }

    @Test func aSwitchedOffFeatureOrMissingModelMakesNoRequest() async {
        let p = provider(["haiku"]), clock = Clock()
        let client = ScriptedClient { _ in [.event(.text("Hello"))] }
        let off = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"), enabled: false, clock: clock)
        let noModel = store(client, providers: [p], selected: nil, clock: clock)
        #expect(off.refreshIfDue() == nil && noModel.refreshIfDue() == nil && off.nextRefresh == nil)
        let calendar = Calendar.current
        #expect(off.textForNewDraft(calendar: calendar) == AgentGreeting.localText(at: clock.date, calendar: calendar))
        #expect(client.requests.isEmpty)
    }

    /// After sleep held the timer back, a greeting over 15 minutes old is not shown; opening a draft starts a request instead.
    @Test func aGreetingOver15MinutesOldIsNotShown() async throws {
        let p = provider(["haiku"]), clock = Clock()
        let client = ScriptedClient { Self.replies($0) }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"), clock: clock)
        await settle(greeting)
        clock.date += AgentGreeting.lifetime + 60
        let calendar = Calendar.current
        #expect(greeting.textForNewDraft(calendar: calendar) == AgentGreeting.localText(at: clock.date, calendar: calendar))
        try await #require(greeting.inFlight).value
        #expect(client.requests.count == 2 && greeting.textForNewDraft() == "Greeting 1")
    }

    private func waitForRequests(_ client: ScriptedClient, _ count: Int) async throws {
        try await waitUntil { client.requests.count >= count }
    }

    @Test func wakingActivationAndSettingsChangesRefreshOnlyWhenDue() async throws {
        let p = provider(["haiku"]), clock = Clock()
        let client = ScriptedClient { Self.replies($0) }
        let workspace = NotificationCenter(), app = NotificationCenter(), settings = PassthroughSubject<Void, Never>()
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"), clock: clock, settings: settings, workspace: workspace, app: app)
        await settle(greeting)
        // Under 14 minutes later, none of them asks again.
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        settings.send()
        // A period in which nothing may happen: none of the three starts a request during it.
        try await Task.sleep(for: .milliseconds(50))
        #expect(client.requests.count == 1)
        let triggers: [() -> Void] = [
            { workspace.post(name: NSWorkspace.didWakeNotification, object: nil) },
            { app.post(name: NSApplication.didBecomeActiveNotification, object: nil) },
            { settings.send() },
        ]
        for (index, trigger) in triggers.enumerated() {
            clock.date += AgentGreeting.refreshInterval
            trigger()
            try await waitForRequests(client, index + 2)
            await settle(greeting)
            #expect(client.requests.count == index + 2)
        }
    }

    @Test func aSecondStartChangesNothing() async {
        let p = provider(["haiku"])
        let client = ScriptedClient { Self.replies($0) }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"))
        greeting.start(source: source(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku")),
                       settingsChanges: Empty().eraseToAnyPublisher(), workspace: .init(), app: .init())
        await settle(greeting)
        #expect(greeting.observers.count == 2 && client.requests.count == 1)
    }

    @Test func cancellationStopsTheStreamAndKeepsNoGreeting() async throws {
        let p = provider(["haiku"])
        let client = ScriptedClient { _ in [.event(.text("Unfinished")), .hold] }
        let greeting = store(client, providers: [p], selected: AIModelRef(provider: p.id, model: "haiku"))
        let task = try #require(greeting.inFlight)
        try await waitUntil { !client.requests.isEmpty }
        task.cancel()
        await task.value
        #expect(greeting.latest == nil && client.requests.count == 1)
    }
}
