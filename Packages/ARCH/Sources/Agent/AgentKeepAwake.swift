// Keep Mac Awake While Agents Work (docs/agents.md, Keeping the Mac awake): one public power assertion that keeps macOS from idle system sleep while an agent works, released as soon as no agent needs it.
// The setting covers agents' work as it happens: a session's turn, an outside program's call, and an agent run such as a hook's. An agent's own `set_keep_awake` holds or lets go for its work, as the session's mode or the program's grant decides; it holds whether or not the setting is on.
// The display may still sleep: an agent's work does not need the screen. The assertion belongs to Arch's process, so macOS ends it when Arch quits or crashes.
import AgentControl
import Combine
import Foundation

/// Begins and ends the power assertion; the app gives the system's, and tests a stub that holds nothing.
public struct AgentPowerAssertions {
    public var begin: @MainActor (_ reason: String) -> any NSObjectProtocol
    public var end: @MainActor (any NSObjectProtocol) -> Void

    public init(begin: @escaping @MainActor (_ reason: String) -> any NSObjectProtocol, end: @escaping @MainActor (any NSObjectProtocol) -> Void) {
        self.begin = begin
        self.end = end
    }

    /// `ProcessInfo.beginActivity(options:reason:)` with `.idleSystemSleepDisabled` only: macOS does not idle-sleep while it is held, and the display still sleeps as the user set it. `pmset -g assertions` lists it with the reason.
    public static let system = AgentPowerAssertions(
        begin: { ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: $0) },
        end: { ProcessInfo.processInfo.endActivity($0) })

    /// Holds nothing, for a service that is not the app's.
    public static let none = AgentPowerAssertions(begin: { _ in NSObject() }, end: { _ in })
}

/// Whether Arch keeps the Mac awake now, and for which agents.
@MainActor public final class AgentKeepAwake: ObservableObject {
    /// An agent's own hold from `set_keep_awake`, until it lets go, `until` passes, or its session or grant ends.
    public struct Hold: Equatable, Sendable {
        public let ownerID: UUID
        /// The session's title or the program's name.
        public let name: String
        /// What the agent said it waits for, as the card showed it.
        public let reason: String?
        public let until: Date?
    }

    /// The reason the assertion carries, which `pmset -g assertions` shows.
    nonisolated static let reason = "Arch agents are working"
    /// The owner of agent runs, such as hooks' runs and outside programs' `agent/run`, which the runner reports together.
    nonisolated static let runnerOwnerID = UUID(uuidString: "00000000-0000-0000-0000-00000000A11E")!

    /// Whether the assertion is held now.
    @Published public private(set) var isHolding = false
    /// The agents' own holds by owner.
    @Published public private(set) var holds: [UUID: Hold] = [:]
    /// Keep Mac Awake While Agents Work.
    public internal(set) var isEnabled = false {
        didSet { if isEnabled != oldValue { update() } }
    }

    /// The agents that work now.
    private(set) var workingOwnerIDs: Set<UUID> = []
    /// The agents that turned it off for their own work, until they turn it on again or end.
    private(set) var optedOutOwnerIDs: Set<UUID> = []
    private var assertion: (any NSObjectProtocol)?
    private let assertions: AgentPowerAssertions
    private let now: () -> Date
    private var expiryTask: Task<Void, Never>?

    init(assertions: AgentPowerAssertions, now: @escaping () -> Date) {
        self.assertions = assertions
        self.now = now
    }

    /// Whether the setting keeps the Mac awake for this agent's work now, apart from its own hold.
    var keepsAwakeForWork: Bool { isEnabled && !workingOwnerIDs.subtracting(optedOutOwnerIDs).isEmpty }

    /// An agent's work starts or ends.
    func setWorking(_ ownerID: UUID, _ isWorking: Bool) {
        let changed = isWorking ? workingOwnerIDs.insert(ownerID).inserted : workingOwnerIDs.remove(ownerID) != nil
        if changed { update() }
    }

    /// `set_keep_awake` on: the agent holds the Mac awake for `minutes`, or until it lets go or ends, whether or not the setting is on.
    func hold(ownerID: UUID, name: String, reason: String?, minutes: Int?) {
        optedOutOwnerIDs.remove(ownerID)
        holds[ownerID] = Hold(ownerID: ownerID, name: name, reason: reason, until: minutes.map { now().addingTimeInterval(TimeInterval($0) * 60) })
        update()
    }

    /// `set_keep_awake` off: the agent's hold goes, and the setting no longer keeps the Mac awake for its work until it turns it on again.
    func allowSleep(ownerID: UUID) {
        holds[ownerID] = nil
        optedOutOwnerIDs.insert(ownerID)
        update()
    }

    /// A session or grant ended, or the user stopped it: its hold and its choice go, and its work no longer counts.
    func end(ownerID: UUID) {
        holds[ownerID] = nil
        optedOutOwnerIDs.remove(ownerID)
        workingOwnerIDs.remove(ownerID)
        update()
    }

    /// Stop All Agents and the indicator's Allow Sleep: every agent's hold goes; work that goes on still counts while the setting is on.
    public func endHolds() {
        holds.removeAll()
        update()
    }

    /// The service stops: nothing is held any more.
    func endAll() {
        holds.removeAll()
        workingOwnerIDs.removeAll()
        optedOutOwnerIDs.removeAll()
        update()
    }

    func expire() {
        let date = now()
        holds = holds.filter { $0.value.until.map { $0 > date } ?? true }
        update()
    }

    private func update() {
        let date = now()
        let lasting = holds.filter { $0.value.until.map { $0 > date } ?? true }
        if lasting.count != holds.count { holds = lasting }
        let holding = keepsAwakeForWork || !holds.isEmpty
        if holding, assertion == nil {
            assertion = assertions.begin(Self.reason)
        } else if !holding, let held = assertion {
            assertion = nil
            assertions.end(held)
        }
        if holding != isHolding { isHolding = holding }
        expiryTask?.cancel()
        expiryTask = nil
        guard let soonest = holds.values.compactMap(\.until).min() else { return }
        let delay = max(0, soonest.timeIntervalSince(date))
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(min(delay, 86_400))) } catch { return }
            self?.expire()
        }
    }
}

// MARK: set_keep_awake

extension AgentToolHost {
    /// `set_keep_awake`: the session's mode, or the program's grant, alone decides, as for every change to Arch: Read Only refuses, Ask Before Acting asks once on the card, and Act in Agent Tabs and Always Allow run it.
    func setKeepAwake(_ arguments: [String: AgentJSON], _ client: AgentToolClient, box: AgentCallBox) async -> Outcome {
        guard let keepAwake else { return Self.notAvailable("This build of Arch cannot keep the Mac awake.") }
        let isOn = arguments["on"] == .bool(true)
        let minutes = arguments["minutes"].flatMap(Self.integer)
        let reason = arguments["reason"]?.stringValue.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : String($0.prefix(120)) }
        guard isOn || (minutes == nil && reason == nil) else { return Self.error("invalidArguments", "minutes and reason go with on true.") }
        if let minutes, minutes < 1 { return Self.error("invalidArguments", "minutes must be a positive whole number.") }
        var sentence: String
        var shown: String
        if !isOn {
            sentence = "Let the Mac sleep as usual"
            shown = localized("Let the Mac sleep as usual")
        } else if let minutes {
            sentence = "Keep the Mac awake for \(minutes) minutes"
            shown = localized("Keep the Mac awake for \(minutes) minutes")
        } else {
            sentence = "Keep the Mac awake for this task"
            shown = localized("Keep the Mac awake for this task")
        }
        // The agent's own words follow the step, as a clipboard text's preview does.
        if let reason {
            sentence += ": \(reason)"
            shown += ": \(reason)"
        }
        let decision: AgentActivityEntry.Decision?
        switch await approveAppChange(client, sentence: sentence, shown: shown, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        let text: String
        var structured: [String: AgentJSON] = ["on": .bool(isOn)]
        if isOn {
            keepAwake.hold(ownerID: client.id, name: client.name, reason: reason, minutes: minutes)
            if let until = keepAwake.holds[client.id]?.until {
                let date = ISO8601DateFormatter().string(from: until)
                structured["until"] = .string(date)
                text = "Arch keeps the Mac from idle sleep until \(date), until you call set_keep_awake with on false, or until your session ends or the user stops you. The display may still sleep."
            } else {
                text = "Arch keeps the Mac from idle sleep until you call set_keep_awake with on false, or until your session ends or the user stops you. The display may still sleep."
            }
        } else {
            keepAwake.allowSleep(ownerID: client.id)
            text = "Arch no longer keeps the Mac awake for your work, also while Keep Mac Awake While Agents Work is on, until you turn it on again. The Mac sleeps as usual unless another agent keeps it awake."
        }
        structured["holding"] = .bool(keepAwake.isHolding)
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)), step: sentence, shownStep: shown, decision: decision)
    }
}
