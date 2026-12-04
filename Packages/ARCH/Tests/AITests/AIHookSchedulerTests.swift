// The shared hook scheduler: steps of one event from several owners in one chain in order, another event replacing the chain once its running step stops, an event of the running step's own effect joining its chain after its waiting steps instead, a close keeping its own chain, a new document ending only other documents' chains, canceling an owner, authentication or provider errors that pause no owner, the feature checks for steps with a feature and none for steps without, and a `perRequest` feature's model found only through the step's route. Every step ends exactly once.
import Foundation
import Testing
@testable import AI

@MainActor
@Suite struct AIHookSchedulerTests {
    private let service: AIService
    private var scheduler: AIHookScheduler { service.hooks.scheduler }
    private let tab = UUID()
    private let log = HookLog()

    init() {
        service = scriptedService(providers: [provider("First", models: [AIModelConfiguration(name: "model-a")])], script: [:])
        enable(automaticFeature, on: service)
    }

    @Test func aStepWithoutATimeoutStillStopsWhenItsOwnerIsCanceled() async {
        let log = log
        let work = untilCanceled("unlimited")
        let unlimited = AIHookStep(owner: "plugin.unlimited", order: 200, feature: nil,
                                   run: { report in log.record("start unlimited"); try await work(report) },
                                   didEnd: { log.record("unlimited \(Self.describe($0))") })
        #expect(unlimited.timeout == nil)
        scheduler.post([unlimited], kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries == ["start unlimited"] })
        scheduler.cancel(owner: "plugin.unlimited")
        #expect(await eventually { log.entries.contains("unlimited stopped") })
        #expect(!log.entries.contains("unlimited timedOut"))
    }

    @Test func aCallerSuppliedTimeoutStillEndsItsStep() async {
        var limited = step("limited", work: untilCanceled("limited"))
        limited.timeout = .milliseconds(20)
        scheduler.post([limited], kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries.contains("limited timedOut") && log.entries.contains("stop limited") })
    }

    @Test func stepsOfOneEventFromEveryOwnerRunInOneChainInOrder() async {
        let event = UUID()
        scheduler.post([step("registry")], kind: "pageLoaded", subject: tab, event: event, document: page("/a"))
        scheduler.post([step("center", owner: automaticFeature.id.rawValue, order: 100)], kind: "pageLoaded", subject: tab, event: event, document: page("/a"))
        scheduler.post([step("plugin", owner: "plugin.sample", order: 200), step("registry second", order: 1_000)], kind: "pageLoaded", subject: tab, event: event, document: page("/a"))
        #expect(await eventually { log.entries.count == 8 })
        #expect(log.entries == ["start center", "center finished", "start plugin", "plugin finished", "start registry", "registry finished", "start registry second", "registry second finished"])
    }

    @Test func anotherEventReplacesTheChainOnceItsRunningStepStops() async {
        scheduler.post([step("first", work: untilCanceled("first")), step("waiting", order: 2_000)], kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries == ["start first"] })
        scheduler.post([step("second")], kind: "pageLoaded", subject: tab, event: UUID(), document: page("/b"))
        #expect(await eventually { log.entries.contains("second finished") })
        #expect(log.entries == ["start first", "waiting skipped canceled", "stop first", "first stopped", "start second", "second finished"])
    }

    @Test func anEventThatTheRunningStepsOwnerCausedJoinsItsChainInsteadOfStoppingIt() async {
        scheduler.post([step("renaming", work: { _ in try await Task.sleep(for: .milliseconds(300)) }), step("waiting", owner: "hook.b", order: 2_000)],
                       kind: "titleChanged", subject: tab, event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries == ["start renaming"] })
        // The title change of the running step's own rename names its owner among its causes; its steps run after the chain's waiting ones.
        scheduler.post([step("effect late", owner: "hook.c", order: 3_000), step("effect", owner: "hook.b", order: 1_500)],
                       kind: "titleChanged", subject: tab, event: UUID(), document: page("/a"), causes: ["hook.a"])
        #expect(await eventually { log.entries.contains("effect late finished") })
        #expect(log.entries == ["start renaming", "renaming finished", "start waiting", "waiting finished", "start effect", "effect finished", "start effect late", "effect late finished"])
        // An event that another owner caused still replaces the chain.
        scheduler.post([step("held", work: untilCanceled("held"))], kind: "titleChanged", subject: tab, event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries.last == "start held" })
        scheduler.post([step("other")], kind: "titleChanged", subject: tab, event: UUID(), document: page("/a"), causes: ["hook.b"])
        #expect(await eventually { log.entries.contains("other finished") })
        #expect(log.entries.suffix(4) == ["stop held", "held stopped", "start other", "other finished"])
    }

    @Test func aDeclinedStepSkipsAndTheNextRuns() async {
        scheduler.post([step("declined", mayRun: false), step("next", order: 2_000)], kind: "tabOpened", subject: tab, event: UUID(), document: nil)
        #expect(await eventually { log.entries.count == 3 })
        #expect(log.entries == ["declined skipped declinedByOwner", "start next", "next finished"])
    }

    @Test func aCloseEndsTheTabsOtherChainsAndRunsItsOwn() async {
        scheduler.post([step("load", work: untilCanceled("load"))], kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries == ["start load"] })
        let close = UUID()
        scheduler.post([step("close", delay: .milliseconds(100))], kind: "tabClosed", subject: tab, event: close, document: nil)
        scheduler.cancel(subject: tab, except: close)
        #expect(await eventually { log.entries.contains("close finished") })
        #expect(log.entries.contains("load stopped"))
        #expect(!log.entries.contains("close skipped canceled"))
    }

    @Test func aNewDocumentEndsOnlyTheChainsOfOtherDocuments() async {
        scheduler.post([step("old", work: untilCanceled("old"))], kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"))
        scheduler.post([step("same", work: untilCanceled("same"))], kind: "titleChanged", subject: tab, event: UUID(), document: page("/b#top"))
        scheduler.post([step("none", work: untilCanceled("none"))], kind: "tabOpened", subject: tab, event: UUID(), document: nil)
        let other = UUID()
        scheduler.post([step("elsewhere", work: untilCanceled("elsewhere"))], kind: "pageLoaded", subject: other, event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries.filter { $0.hasPrefix("start") }.count == 4 })
        scheduler.cancel(subject: tab, otherThan: page("/b#part"))
        #expect(await eventually { log.entries.contains("old stopped") })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!log.entries.contains("same stopped"))
        #expect(!log.entries.contains("none stopped"))
        #expect(!log.entries.contains("elsewhere stopped"))
        scheduler.cancel(subject: tab)
        scheduler.cancel(subject: other)
        #expect(await eventually { ["same stopped", "none stopped", "elsewhere stopped"].allSatisfy(log.entries.contains) })
    }

    @Test func aReloadAtTheSameAddressEndsTheEarlierDocumentsChain() async {
        let first = UUID()
        scheduler.post([step("original", work: untilCanceled("original"))], kind: "titleChanged", subject: tab, event: UUID(), document: page("/a"), documentID: first)
        #expect(await eventually { log.entries == ["start original"] })
        scheduler.cancel(subject: tab, otherThan: page("/a#part"), documentID: first)
        scheduler.cancel(subject: tab, otherThan: page("/a"), documentID: UUID())
        #expect(await eventually { log.entries.contains("original stopped") })
    }

    @Test func cancelingAnOwnerStopsItsRunningStepAndSkipsItsWaitingOnes() async {
        scheduler.post([step("running", work: untilCanceled("running")), step("other", owner: "hook.b", order: 2_000), step("waiting", order: 3_000)],
                       kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries == ["start running"] })
        scheduler.cancel(owner: "hook.a")
        #expect(await eventually { log.entries.contains("other finished") })
        #expect(log.entries == ["start running", "waiting skipped canceled", "stop running", "running stopped", "start other", "other finished"])
    }

    @Test func aStepStoppedAfterItsWorkReturnedButBeforeTheChainTookItsEndCountsAsStopped() async {
        // The cancel waits for a few turns of the main actor, so that for some counts it comes after the work returned but before the chain takes the step's end.
        for turns in 0..<6 {
            let subject = UUID()
            let name = "returned \(turns)"
            let log = log
            let scheduler = scheduler
            scheduler.post([step(name, work: { @MainActor _ in
                Task { @MainActor in
                    for _ in 0..<turns { await Task.yield() }
                    log.record("cancel \(name)")
                    scheduler.cancel(subject: subject)
                }
            })], kind: "pageLoaded", subject: subject, event: UUID(), document: page("/a"))
            #expect(await eventually { log.entries.contains("cancel \(name)") && log.entries.contains { $0 == "\(name) finished" || $0 == "\(name) stopped" } })
        }
        for turns in 0..<6 {
            let name = "returned \(turns)"
            let entries = log.entries
            guard let cancel = entries.firstIndex(of: "cancel \(name)"), let end = entries.firstIndex(where: { $0 == "\(name) finished" || $0 == "\(name) stopped" }) else { continue }
            #expect(entries[end] == (cancel < end ? "\(name) stopped" : "\(name) finished"))
        }
    }

    @Test func authenticationOrProviderErrorsInARowPauseNoOwner() async {
        let owner = "hook.failing"
        for index in 1...5 {
            let error: AIError = index == 2 ? .providerUnavailable(AIProviderID(), detail: "down") : .authentication(AIProviderID())
            scheduler.post([step("run \(index)", owner: owner, feature: automaticFeature.id, routes: ["tier.fast"]) { requestDidEnd in await requestDidEnd(error) }],
                           kind: "pageLoaded", subject: UUID(), event: UUID(), document: page("/a"))
            #expect(await eventually { log.entries.contains("run \(index) finished") })
        }
        #expect(scheduler.pausedOwners.isEmpty)
        // The center's paused features read the scheduler's owners.
        #expect(service.hooks.pausedFeatures.isEmpty)
        scheduler.post([step("next", owner: owner, feature: automaticFeature.id, routes: ["tier.fast"])], kind: "pageLoaded", subject: UUID(), event: UUID(), document: page("/a"))
        #expect(await eventually { log.entries.contains("next finished") })
        #expect(!log.entries.contains { $0.hasSuffix("skipped paused") })
    }

    @Test func aChangedRouteStopsTheRunningStepsThatUseIt() async {
        scheduler.post([step("tiered", feature: automaticFeature.id, routes: [automaticFeature.id.rawValue], work: untilCanceled("tiered"))],
                       kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"))
        scheduler.post([step("untouched", owner: "hook.b", routes: ["tier.deep"], work: untilCanceled("untouched"))], kind: "tabOpened", subject: tab, event: UUID(), document: nil)
        #expect(await eventually { log.entries.filter { $0.hasPrefix("start") }.count == 2 })
        service.settings.setRoute(AIRoute(isEnabled: false), for: automaticFeature.id)
        #expect(await eventually { log.entries.contains("tiered stopped") })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!log.entries.contains("untouched stopped"))
        scheduler.cancel(subject: tab)
        #expect(await eventually { log.entries.contains("untouched stopped") })
    }

    @Test func featureChecksApplyOnlyToStepsWithAFeature() async {
        service.settings.excludedSites.append(AISitePattern("example.org"))
        let unregistered = AIFeatureID(rawValue: "hook.unregistered")
        scheduler.post([step("excluded", feature: automaticFeature.id), step("script", order: 2_000)], kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"), urls: [page("/a")])
        #expect(await eventually { log.entries.contains("script finished") })
        #expect(log.entries.first == "excluded skipped excludedSite")
        // A post whose every step skips at once leaves the tab's chain alone.
        scheduler.post([step("running", work: untilCanceled("running"))], kind: "tabOpened", subject: tab, event: UUID(), document: nil)
        #expect(await eventually { log.entries.contains("start running") })
        scheduler.post([step("dropped", feature: automaticFeature.id)], kind: "tabOpened", subject: tab, event: UUID(), document: nil, urls: [page("/b")])
        try? await Task.sleep(for: .milliseconds(50))
        #expect(!log.entries.contains("running stopped"))
        scheduler.cancel(subject: tab)

        let elsewhere = URL(string: "https://example.com/")!
        scheduler.post([step("unregistered", feature: unregistered), step("unregistered script", order: 2_000)], kind: "pageLoaded", subject: UUID(), event: UUID(), document: elsewhere, urls: [elsewhere])
        #expect(await eventually { log.entries.contains("unregistered script finished") })
        #expect(log.entries.contains("unregistered skipped unavailable"))
        #expect(!log.entries.contains("start unregistered"))

        service.settings.limits.automaticRequestsPerDay = 0
        scheduler.post([step("over budget", feature: automaticFeature.id), step("budget script", order: 2_000)], kind: "pageLoaded", subject: UUID(), event: UUID(), document: elsewhere, urls: [elsewhere])
        #expect(await eventually { log.entries.contains("budget script finished") })
        #expect(log.entries.contains("over budget skipped budgetReached"))
    }

    /// Site exclusions follow the step, not who added it: an agent hook's feature, which keeps to no sites, runs on an excluded site where an AI feature that sends data on its own, as a summary's, skips.
    @Test func anAgentStepRunsOnAnExcludedSiteWhereAnAIStepSkips() async {
        let agent = AIFeature(id: AIFeatureID(rawValue: "agentHook.excluded"), name: "Agent Hook", summary: "", trigger: .automatic,
                              data: AIDataScope(kinds: [.page], keepsToAISites: false), routing: .perRequest)
        service.register(agent)
        service.settings.setRoute(AIRoute(isEnabled: true, models: [AIModelRef(provider: service.settings.providers[0].id, model: "model-a")]), for: .tier(.fast))
        service.settings.excludedSites.append(AISitePattern("example.org"))
        scheduler.post([step("summary", feature: automaticFeature.id), step("agent", order: 2_000, feature: agent.id, route: .tier(.fast))],
                       kind: "pageLoaded", subject: tab, event: UUID(), document: page("/a"), urls: [page("/a")])
        #expect(await eventually { log.entries.contains("agent finished") })
        #expect(log.entries.contains("summary skipped excludedSite"))
    }

    @Test func aPerRequestStepHasAModelOnlyThroughItsRoute() async {
        // An agent hook's feature, which takes each request's route (docs/hooks.md, Model choice and tiers).
        let feature = AIFeature(id: AIFeatureID(rawValue: "agentHook.scheduler"), name: "Agent Hook", summary: "", trigger: .automatic, data: .textOnly, routing: .perRequest)
        service.register(feature)
        service.settings.setRoute(AIRoute(isEnabled: true, models: [AIModelRef(provider: service.settings.providers[0].id, model: "model-a")]), for: .tier(.fast))
        let elsewhere = URL(string: "https://example.com/")!
        scheduler.post([step("without route", feature: feature.id), step("empty tier", order: 2_000, feature: feature.id, route: .tier(.deep)),
                        step("fast tier", order: 3_000, feature: feature.id, route: .tier(.fast))],
                       kind: "pageLoaded", subject: tab, event: UUID(), document: elsewhere, urls: [elsewhere])
        #expect(await eventually { log.entries.contains("fast tier finished") })
        #expect(log.entries == ["without route skipped unavailable", "empty tier skipped unavailable", "start fast tier", "fast tier finished"])
    }

    // MARK: Helpers

    typealias Work = @Sendable (_ requestDidEnd: @escaping @MainActor @Sendable ((any Error)?) -> Void) async throws -> Void

    private func page(_ path: String) -> URL {
        URL(string: "https://example.org\(path)")!
    }

    /// A step that logs its start and its end.
    private func step(_ name: String, owner: String = "hook.a", order: Int = 1_000, feature: AIFeatureID? = nil, routes: Set<String> = [], route: AIRouteChoice? = nil,
                      delay: Duration = .zero, mayRun: Bool = true, work: @escaping Work = { _ in }) -> AIHookStep {
        let log = log
        return AIHookStep(owner: owner, order: order, feature: feature, routes: routes, route: route, delay: delay, timeout: .seconds(30), mayRun: { mayRun },
                          run: { requestDidEnd in
                              log.record("start \(name)")
                              try await work(requestDidEnd)
                          },
                          didEnd: { log.record("\(name) \(Self.describe($0))") })
    }

    /// Work that runs until it is canceled, logging its stop.
    private func untilCanceled(_ name: String) -> Work {
        let log = log
        return { _ in
            do {
                try await Task.sleep(for: .seconds(30))
            } catch {
                log.record("stop \(name)")
                throw error
            }
        }
    }

    private static func describe(_ outcome: AIHookStepOutcome) -> String {
        switch outcome {
        case .finished: return "finished"
        case .failed: return "failed"
        case .timedOut: return "timedOut"
        case .stopped: return "stopped"
        case .skipped(let reason):
            switch reason {
            case .canceled: return "skipped canceled"
            case .declinedByOwner: return "skipped declinedByOwner"
            case .paused: return "skipped paused"
            case .excludedSite: return "skipped excludedSite"
            case .unavailable: return "skipped unavailable"
            case .budgetReached: return "skipped budgetReached"
            }
        }
    }
}
