import Combine
import Foundation

/// The tabs agents are using now, shared by every tool transport and both engines.
@MainActor public final class AgentActingState: ObservableObject {
    @Published public private(set) var tabIDs: Set<UUID> = []
    @Published public private(set) var actorsByTab: [UUID: [Actor]] = [:]

    public struct Actor: Identifiable, Equatable {
        public let id: UUID
        public let name: String
    }

    public func actors(on tabID: UUID) -> [Actor] { actorsByTab[tabID] ?? [] }

    private struct Activity {
        let tabID: UUID
        let ownerID: UUID
        let name: String
        let connectionID: UUID?
        let callID: UUID
        var expiresAt: Date?
    }

    private var activities: [UUID: Activity] = [:]
    private var expiryTask: Task<Void, Never>?
    private let now: () -> Date
    private let schedulesExpiry: Bool
    static let idleInterval: TimeInterval = 3

    public convenience init() {
        self.init(now: Date.init, schedulesExpiry: true)
    }

    init(now: @escaping () -> Date, schedulesExpiry: Bool) {
        self.now = now
        self.schedulesExpiry = schedulesExpiry
    }

    /// An engine operation keeps its glow until it finishes, even when another call on the tab finishes first.
    func begin(tabID: UUID, ownerID: UUID, name: String = "", connectionID: UUID?, callID: UUID) -> UUID {
        let id = UUID()
        activities[id] = Activity(tabID: tabID, ownerID: ownerID, name: name, connectionID: connectionID, callID: callID)
        update()
        return id
    }

    /// Briefly keeps the glow between consecutive operations. A cancelled operation cannot restore a cleared glow.
    func finish(_ id: UUID?) {
        guard let id, activities[id] != nil else { return }
        activities[id]?.expiresAt = now().addingTimeInterval(Self.idleInterval)
        update()
    }

    func clear(ownerID: UUID, connectionID: UUID? = nil) {
        activities = activities.filter { _, activity in
            activity.ownerID != ownerID || (connectionID != nil && activity.connectionID != connectionID)
        }
        update()
    }

    func clear(callID: UUID) {
        activities = activities.filter { $0.value.callID != callID }
        update()
    }

    func clear(ownerID: UUID, tabID: UUID) {
        activities = activities.filter { $0.value.ownerID != ownerID || $0.value.tabID != tabID }
        update()
    }

    func clear(tabID: UUID) {
        activities = activities.filter { $0.value.tabID != tabID }
        update()
    }

    func clear() {
        activities.removeAll()
        update()
    }

    func expire() {
        let date = now()
        activities = activities.filter { $0.value.expiresAt.map { $0 > date } ?? true }
        update()
    }

    private func update() {
        let tabs = Set(activities.values.map(\.tabID))
        var owners: [UUID: [UUID: Actor]] = [:]
        for activity in activities.values {
            owners[activity.tabID, default: [:]][activity.ownerID] = Actor(id: activity.ownerID, name: activity.name)
        }
        let actors = owners.mapValues { $0.values.sorted { $0.id.uuidString < $1.id.uuidString } }
        if actors != actorsByTab { actorsByTab = actors }
        if tabs != tabIDs { tabIDs = tabs }
        expiryTask?.cancel()
        expiryTask = nil
        guard schedulesExpiry, let expiry = activities.values.compactMap(\.expiresAt).min() else { return }
        let delay = max(0, expiry.timeIntervalSince(now()))
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            self?.expire()
        }
    }
}
