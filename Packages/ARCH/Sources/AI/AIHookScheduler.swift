// The shared hook scheduler (`docs/hooks.md`, The shared scheduler; hook decision 15): the AI hook center, plugin hooks, and the hook registry post their steps for an event here, and the steps of one event run one at a time, in ascending order, in one chain per kind and subject. A newer event of the same kind and subject replaces the chain and starts once the old chain has stopped, with a deadline only when its running step supplies one. For steps with an AI feature, the scheduler applies the feature's checks; authentication and provider errors pause no owner. Each owner keeps its other rules.
import Combine
import Foundation

/// One owner's work for one event.
public struct AIHookStep: Sendable {
    /// What failure counts and pauses apply to: the feature ID for the center's hooks, `plugin.<id>` for plugin hooks, `hook.<hook id>` for the registry's.
    public var owner: String
    /// Lower runs earlier; steps of equal order run in the order they were posted. Built-in hooks 100, plugin hooks 200, the registry's hooks 1,000 plus their place in its list.
    public var order: Int
    /// The AI feature the step's requests use, whose checks the scheduler applies; nil for a script hook without `agent`.
    public var feature: AIFeatureID?
    /// The routes in `ai.json` that the step's requests resolve through, such as `hook.tabName` or `tier.fast`. A change to one stops the step while it runs and resumes its owner.
    public var routes: Set<String>
    /// The route a `perRequest` feature's requests name, such as an agent hook's tier, which the model check needs, since such a feature has a usable model only with a route; nil for a feature with a stored route.
    public var route: AIRouteChoice?
    /// Measured from the event's first post.
    public var delay: Duration
    /// The caller's deadline for this step; nil leaves its duration unrestricted.
    public var timeout: Duration?
    /// The owner's own checks, run after the delay and before the scheduler's.
    public var mayRun: @MainActor @Sendable () -> Bool
    /// The step's work. It reports each AI request's end, nil for a reply, for the failure count.
    public var run: @Sendable (_ requestDidEnd: @escaping @MainActor @Sendable ((any Error)?) -> Void) async throws -> Void
    /// Gets the step's one end, before the chain's next step starts.
    public var didEnd: @MainActor @Sendable (AIHookStepOutcome) -> Void

    public init(owner: String, order: Int, feature: AIFeatureID?, routes: Set<String> = [], route: AIRouteChoice? = nil, delay: Duration = .zero, timeout: Duration? = nil,
                mayRun: @escaping @MainActor @Sendable () -> Bool = { true },
                run: @escaping @Sendable (_ requestDidEnd: @escaping @MainActor @Sendable ((any Error)?) -> Void) async throws -> Void,
                didEnd: @escaping @MainActor @Sendable (AIHookStepOutcome) -> Void = { _ in }) {
        self.owner = owner
        self.order = order
        self.feature = feature
        self.routes = routes
        self.route = route
        self.delay = delay
        self.timeout = timeout
        self.mayRun = mayRun
        self.run = run
        self.didEnd = didEnd
    }
}

/// How a step ended. Every posted step ends exactly once.
public enum AIHookStepOutcome: Sendable {
    /// Its work returned.
    case finished
    /// Its work threw.
    case failed(any Error)
    /// It ran past its timeout, and the scheduler canceled it.
    case timedOut
    /// It was canceled while it ran: its chain was replaced or canceled, its owner was canceled, or one of its routes changed, also after its work returned but before the scheduler took its end.
    case stopped
    /// It never started.
    case skipped(AIHookSkipReason)
}

/// Why a posted hook step was skipped before its work started.
public enum AIHookSkipReason: Sendable {
    /// Its chain was replaced or canceled, or its owner was canceled, before it started.
    case canceled
    /// The owner's own checks said no.
    case declinedByOwner
    /// Its owner is paused after consecutive authentication or provider errors.
    case paused
    /// An address of its event is excluded from AI.
    case excludedSite
    /// Its feature is not a registered automatic feature that is on and has a usable model of its own, or through the step's route for a `perRequest` feature.
    case unavailable
    case budgetReached(AIBudget)
}

/// Runs hook steps in ordered chains and applies AI availability and failure checks.
@MainActor
public final class AIHookScheduler: ObservableObject {
    /// The consecutive authentication or provider errors that an earlier Arch paused an owner after. Errors no longer pause an owner; the constant names the pauses an older `hooks.json` still records.
    public static let failuresBeforePause = 3

    /// Owners paused until resumed or one of their routes changes; errors no longer add one. Their steps with a feature skip.
    @Published public private(set) var pausedOwners: Set<String> = []

    private unowned let service: AIService
    private var chains: [ChainKey: Chain] = [:]
    /// The routes of each owner's latest steps with a feature, to resume it when one of them changes.
    private var ownerRoutes: [String: Set<String>] = [:]
    /// The routes as last seen, to notice which ones the user changed.
    private var routes: [String: AIRoute]
    private var cancellables: Set<AnyCancellable> = []

    /// Watches route changes and app termination while scheduling this service's steps.
    init(service: AIService) {
        self.service = service
        routes = service.settings.routes
        service.settings.$routes
            .sink { [weak self] routes in MainActor.assumeIsolated { self?.routesWillChange(to: routes) } }
            .store(in: &cancellables)
        // The AI module does not link AppKit, so it names the notification. Quitting cancels every chain.
        NotificationCenter.default.publisher(for: Notification.Name("NSApplicationWillTerminateNotification"))
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.cancelAll() } }
            .store(in: &cancellables)
    }

    /// Adds steps to the chain of `kind` and `subject`. Steps posted with the same `event` join one chain in ascending order, whoever posts them; a post with another event replaces the chain, which starts after the old one stops. `document` is the event's address for page events, and `urls` are the addresses that site exclusions apply to. `causes` are the owners whose runs led to the event, from its cause: an event that the running step's owner caused, such as the title change of the step's own rename, joins that chain after its waiting steps instead of replacing it, so a step is never stopped by its own effect. A step with a feature that keeps to the sites AI may read, whose event has an excluded address, skips at once, and a post left without steps changes no chain.
    public func post(_ steps: [AIHookStep], kind: String, subject: UUID, event: UUID, document: URL?, documentID: UUID? = nil, urls: [URL] = [], causes: Set<String> = []) {
        let reachesAI = urls.allSatisfy(service.settings.allowsAI(on:))
        var accepted: [AIHookStep] = []
        for step in steps {
            // Only steps with a feature can pause their owner.
            if step.feature != nil { ownerRoutes[step.owner] = step.routes }
            if let id = step.feature, !reachesAI, keepsToAISites(id) {
                step.didEnd(.skipped(.excludedSite))
            } else {
                accepted.append(step)
            }
        }
        guard !accepted.isEmpty else { return }
        let key = ChainKey(kind: kind, subject: subject)
        if let chain = chains[key], !chain.isCanceled, !chain.isFinished {
            if chain.events.contains(event) {
                chain.add(accepted)
                return
            }
            if let running = chain.running, causes.contains(running.step.owner) {
                chain.append(accepted, for: event)
                return
            }
        }
        let previous = chains[key]
        previous?.cancel()
        let chain = Chain(event: event, document: document, documentID: documentID, urls: urls)
        chain.add(accepted)
        chains[key] = chain
        chain.task = Task { [weak self] in
            await previous?.task?.value
            await self?.run(chain)
            chain.isFinished = true
            if self?.chains[key] === chain { self?.chains[key] = nil }
        }
    }

    /// Waits until every chain has run its last step, the chains that start meanwhile included, so that a test waits for the runs instead of for a time to pass. A step that waits for its delay or for its run keeps the wait going.
    public func waitUntilIdle() async {
        while let task = chains.values.lazy.compactMap(\.task).first { await task.value }
    }

    /// The subject went away: cancels its chains, except the chain of `event`, the close's own.
    public func cancel(subject: UUID, except event: UUID? = nil) {
        for (key, chain) in chains where key.subject == subject && !(event.map(chain.events.contains) ?? false) {
            chain.cancel()
        }
    }

    /// The tab committed another document: cancels its chains that have a document other than this one, ignoring the fragment. Chains without a document stay.
    public func cancel(subject: UUID, otherThan document: URL?, documentID: UUID? = nil) {
        let shown = document.map(Self.withoutFragment)
        for (key, chain) in chains where key.subject == subject {
            guard let chainDocument = chain.document else { continue }
            let reloaded = documentID.map { chain.documentID != nil && chain.documentID != $0 } ?? false
            guard reloaded || Self.withoutFragment(chainDocument) != shown else { continue }
            chain.cancel()
        }
    }

    /// The owner's hooks went away: its waiting steps skip, and its running steps stop.
    public func cancel(owner: String) {
        for chain in chains.values {
            chain.dropWaiting { $0.owner == owner }
            if let running = chain.running, running.step.owner == owner { running.stop() }
        }
    }

    /// Runs the owner's paused steps again from the next event.
    public func resume(owner: String) {
        pausedOwners.remove(owner)
    }

    // MARK: Chains

    /// What a chain is for: the kind of event and the ID of what it is about.
    private struct ChainKey: Hashable {
        var kind: String
        var subject: UUID
    }

    /// The steps one event runs, one at a time, followed by those of the events its running steps caused.
    @MainActor
    private final class Chain {
        /// The event the chain was posted for, and the events of its steps' own effects that joined it.
        private(set) var events: Set<UUID>
        let document: URL?
        let documentID: UUID?
        let urls: [URL]
        let postedAt = ContinuousClock.now
        /// The steps that have not started, in order.
        private(set) var waiting: [AIHookStep] = []
        var running: RunningStep?
        var task: Task<Void, Never>?
        private(set) var isCanceled = false
        /// Set once the chain has run its last step; a later post for its event starts a new chain.
        var isFinished = false

        init(event: UUID, document: URL?, documentID: UUID?, urls: [URL]) {
            events = [event]
            self.document = document
            self.documentID = documentID
            self.urls = urls
        }

        /// Inserts each step after the waiting steps of the same or a lower order.
        func add(_ steps: [AIHookStep]) {
            for step in steps {
                let index = waiting.firstIndex { $0.order > step.order } ?? waiting.endIndex
                waiting.insert(step, at: index)
            }
        }

        /// Adds the steps of an event that a running step caused after every waiting step, in ascending order among themselves, so they run once the earlier steps have. Their delays count from now, as from their own event's post.
        func append(_ steps: [AIHookStep], for event: UUID) {
            events.insert(event)
            let start = waiting.endIndex
            let elapsed = ContinuousClock.now - postedAt
            for step in steps {
                var joined = step
                joined.delay += elapsed
                let index = waiting[start...].firstIndex { $0.order > step.order } ?? waiting.endIndex
                waiting.insert(joined, at: index)
            }
        }

        /// Removes the next waiting step, if any.
        func takeFirst() -> AIHookStep? {
            waiting.isEmpty ? nil : waiting.removeFirst()
        }

        /// Skips waiting steps that match the caller's predicate.
        func dropWaiting(where matches: (AIHookStep) -> Bool) {
            let dropped = waiting.filter(matches)
            waiting.removeAll(where: matches)
            dropped.forEach { $0.didEnd(.skipped(.canceled)) }
        }

        /// Its waiting steps skip, and its running step stops; the chain's task ends once that step has.
        func cancel() {
            guard !isCanceled else { return }
            isCanceled = true
            dropWaiting { _ in true }
            running?.stop()
            task?.cancel()
        }
    }

    /// The step a chain runs, and whether the scheduler stopped it.
    @MainActor
    private final class RunningStep {
        let step: AIHookStep
        let task: Task<Void, any Error>
        /// Set when its chain is canceled or replaced, its owner is canceled, or one of its routes changes, also after its work returned.
        private(set) var isStopped = false

        init(step: AIHookStep, task: Task<Void, any Error>) {
            self.step = step
            self.task = task
        }

        /// Marks the running step stopped and cancels its task.
        func stop() {
            isStopped = true
            task.cancel()
        }
    }

    /// Runs each step after its delay, once the owner's and the scheduler's checks pass.
    private func run(_ chain: Chain) async {
        while let first = chain.waiting.first {
            do {
                try await AIClock.sleep(until: chain.postedAt + first.delay)
            } catch {
                return
            }
            // A step with an earlier order may have joined during the wait, and waits for its own delay.
            guard let step = chain.waiting.first, ContinuousClock.now >= chain.postedAt + step.delay else { continue }
            _ = chain.takeFirst()
            if let reason = skipReason(for: step, in: chain) {
                step.didEnd(.skipped(reason))
                continue
            }
            // A request's end pauses no owner: errors, consecutive ones included, leave the owner's later steps to run, and the owner's row shows the error.
            let requestDidEnd: @MainActor @Sendable ((any Error)?) -> Void = { _ in }
            let task = Task { try await step.run(requestDidEnd) }
            let running = RunningStep(step: step, task: task)
            chain.running = running
            let outcome = await outcome(of: task, timeout: step.timeout)
            chain.running = nil
            step.didEnd(Self.end(outcome, isStopped: running.isStopped))
            if Task.isCancelled { return }
        }
    }

    /// Whether the feature keeps to the sites AI may read; an unregistered one does.
    private func keepsToAISites(_ id: AIFeatureID) -> Bool {
        service.features.first { $0.id == id }?.data.keepsToAISites ?? true
    }

    /// Why the step may not start now, or nil when it may. The owner's checks come first; a step with a feature then needs its owner unpaused, the event's addresses open to AI unless its feature keeps to no sites, as an agent's does, a registered automatic feature that is on with a usable model of its own, or through the step's route for a `perRequest` feature, and room in the daily limit for automatic requests and the monthly spending limit.
    private func skipReason(for step: AIHookStep, in chain: Chain) -> AIHookSkipReason? {
        guard step.mayRun() else { return .declinedByOwner }
        guard let id = step.feature else { return nil }
        if pausedOwners.contains(step.owner) { return .paused }
        guard !keepsToAISites(id) || chain.urls.allSatisfy(service.settings.allowsAI(on:)) else { return .excludedSite }
        guard let feature = service.features.first(where: { $0.id == id }), feature.trigger == .automatic, service.isAvailable(id, route: step.route) else { return .unavailable }
        if let budget = service.reachedBudget(for: feature) { return .budgetReached(budget) }
        return nil
    }

    /// Waits for the step to return, with a watchdog only when its caller supplies a timeout. Canceling the chain cancels its step and waits for that step to stop; a configured timeout also bounds that wait.
    private func outcome(of task: Task<Void, any Error>, timeout: Duration?) async -> AIHookStepOutcome {
        let wait = StepWait()
        // Neither task inherits the chain's cancellation, so both keep watching the step after it.
        let watchdog = timeout.map { duration in
            Task {
                try await AIClock.sleep(for: duration)
                let wasStopped = task.isCancelled
                task.cancel()
                wait.end(wasStopped ? .stopped : .timedOut)
            }
        }
        Task {
            let result = await task.result
            watchdog?.cancel()
            if task.isCancelled {
                wait.end(.stopped)
                return
            }
            switch result {
            case .success: wait.end(.finished)
            case .failure(let error): wait.end(.failed(error))
            }
        }
        return await withTaskCancellationHandler { await wait.outcome() } onCancel: { task.cancel() }
    }

    /// A step stopped after its work returned or threw, but before its chain took the end, as when a close or a new document comes in between, counts as stopped.
    private static func end(_ outcome: AIHookStepOutcome, isStopped: Bool) -> AIHookStepOutcome {
        switch outcome {
        case .finished, .failed: return isStopped ? .stopped : outcome
        case .timedOut, .stopped, .skipped: return outcome
        }
    }

    /// The first end of a step that the scheduler takes: its return or its timeout.
    @MainActor
    private final class StepWait {
        private var ended: AIHookStepOutcome?
        private var continuation: CheckedContinuation<AIHookStepOutcome, Never>?

        /// Records and resumes the first outcome reported by the step or watchdog.
        func end(_ outcome: AIHookStepOutcome) {
            guard ended == nil else { return }
            ended = outcome
            continuation?.resume(returning: outcome)
            continuation = nil
        }

        /// Waits until either the step or watchdog reports an outcome.
        func outcome() async -> AIHookStepOutcome {
            if let ended { return ended }
            return await withCheckedContinuation { continuation = $0 }
        }
    }

    // MARK: Failures and routes

    /// A changed route, which the user set, stops the running steps that use it and resumes the owners whose steps use it.
    private func routesWillChange(to newRoutes: [String: AIRoute]) {
        let changed = Set(routes.keys).union(newRoutes.keys).filter { routes[$0] != newRoutes[$0] }
        routes = newRoutes
        guard !changed.isEmpty else { return }
        for chain in chains.values {
            if let running = chain.running, !running.step.routes.isDisjoint(with: changed) { running.stop() }
        }
        for (owner, used) in ownerRoutes where !used.isDisjoint(with: changed) {
            resume(owner: owner)
        }
    }

    /// Cancels every active chain when the application terminates.
    private func cancelAll() {
        chains.values.forEach { $0.cancel() }
        chains = [:]
    }

    /// Compares document addresses without their fragments.
    private static func withoutFragment(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false), components.fragment != nil else { return url }
        components.fragment = nil
        return components.url ?? url
    }
}
