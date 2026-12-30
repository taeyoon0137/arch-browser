import AgentControl
import Combine
import CoreGraphics
import Foundation

/// The colors that tell agents apart while they use tabs, in an order that keeps neighbors easy to distinguish. `Browsing` draws them with the tints a Space can take.
public enum AgentColor: Int, CaseIterable, Sendable {
    case blue, orange, purple, green, pink, teal
}

/// The tabs agents are using now, shared by every tool transport and both engines.
@MainActor public final class AgentActingState: ObservableObject {
    @Published public private(set) var tabIDs: Set<UUID> = []
    @Published public private(set) var actorsByTab: [UUID: [Actor]] = [:]

    public struct Actor: Identifiable, Equatable {
        public let id: UUID
        public let name: String
        public let color: AgentColor
    }

    public func actors(on tabID: UUID) -> [Actor] { actorsByTab[tabID] ?? [] }

    /// By tab: where an agent's last pointer action in the tab went, which the tab's page overlay shows as the agent's cursor while an agent uses the tab.
    @Published public private(set) var pointersByTab: [UUID: Pointer] = [:]

    /// Where an agent's input went in a tab's page, and as what.
    public struct Pointer: Equatable {
        public enum Kind: Equatable {
            /// A hover, or the pointer's glide toward a click.
            case move
            case click
            /// A drag's press, and its moves to where it ends.
            case drag
            /// A wheel turn, at the viewport's center, where trusted input sends it.
            case scroll
            /// Text or keys for the element there.
            case type
        }

        fileprivate let ownerID: UUID
        /// The point in the page's view, in points from its top-left corner at a zoom factor of 1: `(x - visualViewport.offsetLeft) * visualViewport.scale` for a CSS point of the layout viewport, and likewise for `y`. The overlay multiplies it by the page's zoom factor (`EngineInput`).
        public let point: CGPoint
        public let kind: Kind
        /// The color of the agent that sent it.
        public let color: AgentColor
        /// How long the pointer takes to get there, as the real pointer's glide or a drag's moves do.
        public let travel: TimeInterval
        /// Counts the tab's pointer actions, so that a second click at the same point is a change too.
        public let serial: Int
    }

    public func pointer(on tabID: UUID) -> Pointer? { pointersByTab[tabID] }

    /// The cursor's default travel to a new point, for an input that has no glide of its own.
    nonisolated static let pointerTravel: TimeInterval = 0.35
    private var pointerSerial = 0

    /// Records where an agent's input in a tab goes, right when it goes; ignored for a tab no agent uses now, so that a late action cannot bring the cursor back. Cleared with the tab's last activity.
    func point(on tabID: UUID, ownerID: UUID?, at point: CGPoint, kind: Pointer.Kind, travel: TimeInterval = AgentActingState.pointerTravel) {
        guard let ownerID, activities.values.contains(where: { $0.tabID == tabID && $0.ownerID == ownerID && $0.expiresAt == nil }), point.x.isFinite, point.y.isFinite else { return }
        pointerSerial += 1
        pointersByTab[tabID] = Pointer(ownerID: ownerID, point: point, kind: kind, color: color(of: ownerID), travel: max(0, travel), serial: pointerSerial)
    }

    /// By owner: its color, which it keeps while Arch runs.
    private var colors: [UUID: AgentColor] = [:]

    /// The owner's color. A new owner takes one that the fewest others have, looking from a place its ID sets, so that agents differ as long as the colors last and an agent tends to get the same one again.
    private func color(of ownerID: UUID) -> AgentColor {
        if let color = colors[ownerID] { return color }
        let all = AgentColor.allCases
        let first = withUnsafeBytes(of: ownerID.uuid) { $0.reduce(0) { $0 + Int($1) } } % all.count
        let uses = Dictionary(colors.values.map { ($0, 1) }, uniquingKeysWith: +)
        let color = (all[first...] + all[..<first]).min { uses[$0, default: 0] < uses[$1, default: 0] } ?? .blue
        colors[ownerID] = color
        return color
    }

    private struct Activity {
        let tabID: UUID
        let ownerID: UUID
        let name: String
        let connectionID: UUID?
        let callID: UUID
        let belongsToTurn: Bool
        var mayAnswer: Bool
        var drivesPage: Bool
        var expiresAt: Date?
    }

    private var activities: [UUID: Activity] = [:]
    private struct TurnTab: Hashable {
        let ownerID: UUID
        let tabID: UUID
    }

    /// Only the display outlives the call. A turn keeps one entry per tab until the
    /// session clears its owner, even if the model takes a long time to answer.
    private var turnDisplays: [TurnTab: (actor: Actor, callID: UUID)] = [:]
    /// By tab: the client whose click in that user's tab may still open the page's file chooser, in that document, until when.
    private var chooserClicks: [UUID: (ownerID: UUID, documentID: UUID, expiresAt: Date)] = [:]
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
    func begin(tabID: UUID, ownerID: UUID, name: String = "", connectionID: UUID?, callID: UUID, belongsToTurn: Bool = false, mayAnswer: Bool = true, drivesPage: Bool = false) -> UUID {
        let id = UUID()
        activities[id] = Activity(tabID: tabID, ownerID: ownerID, name: name, connectionID: connectionID, callID: callID, belongsToTurn: belongsToTurn, mayAnswer: mayAnswer, drivesPage: drivesPage)
        update()
        return id
    }

    /// A glow alone never assigns a dialog or file chooser to a client.
    func answeringActors(on tabID: UUID) -> [Actor] {
        actors(on: tabID).filter { actor in
            activities.values.contains { $0.tabID == tabID && $0.ownerID == actor.id && $0.mayAnswer }
        }
    }

    /// Both engines can report agent input as a user gesture. A real page event takes precedence.
    public func drivesPage(_ tabID: UUID) -> Bool {
        activities.values.contains { $0.tabID == tabID && $0.drivesPage }
    }

    public func userDidAct(in tabID: UUID) {
        for (id, activity) in activities where activity.tabID == tabID && activity.drivesPage {
            activities[id]?.drivesPage = false
        }
    }

    /// The short deadline still governs dialog routing and page input attribution.
    func finish(_ id: UUID?) {
        guard let id, let activity = activities[id] else { return }
        if activity.belongsToTurn {
            let key = TurnTab(ownerID: activity.ownerID, tabID: activity.tabID)
            let actor = Actor(id: activity.ownerID, name: activity.name, color: color(of: activity.ownerID))
            turnDisplays[key] = (actor, activity.callID)
        }
        activities[id]?.expiresAt = now().addingTimeInterval(Self.idleInterval)
        update()
    }

    func clear(ownerID: UUID, connectionID: UUID? = nil) {
        for (id, activity) in activities where activity.ownerID == ownerID {
            if let connectionID {
                guard activity.connectionID == connectionID else { continue }
                // Short-lived clients disconnect between calls. Keep only the original visual expiry.
                if activity.expiresAt != nil {
                    activities[id]?.mayAnswer = false
                    continue
                }
            }
            activities[id] = nil
        }
        if connectionID == nil {
            turnDisplays = turnDisplays.filter { $0.key.ownerID != ownerID }
            chooserClicks = chooserClicks.filter { $0.value.ownerID != ownerID }
        }
        update()
    }

    /// A client's click in a user's tab, after which the page may open its file chooser later than the glow lasts, as after a request it waits for: the chooser goes to that client until its next click there or another client's, a new document, or `AgentLimits.toolWaitSeconds` (P7).
    func expectFileChooser(on tabID: UUID, ownerID: UUID, documentID: UUID) {
        chooserClicks[tabID] = (ownerID, documentID, now().addingTimeInterval(TimeInterval(AgentLimits.toolWaitSeconds)))
    }

    /// The client whose recent click in the user's tab the page's file chooser answers, while the tab still shows the document it clicked in; the chooser takes it, so a later one does not.
    func takeFileChooserClick(on tabID: UUID, documentID: UUID) -> UUID? {
        guard let click = chooserClicks.removeValue(forKey: tabID), click.documentID == documentID, click.expiresAt > now() else { return nil }
        return click.ownerID
    }

    func clear(callID: UUID) {
        activities = activities.filter { $0.value.callID != callID }
        turnDisplays = turnDisplays.filter { $0.value.callID != callID }
        update()
    }

    func clear(ownerID: UUID, tabID: UUID) {
        activities = activities.filter { $0.value.ownerID != ownerID || $0.value.tabID != tabID }
        turnDisplays[TurnTab(ownerID: ownerID, tabID: tabID)] = nil
        if chooserClicks[tabID]?.ownerID == ownerID { chooserClicks[tabID] = nil }
        update()
    }

    func clear(tabID: UUID) {
        activities = activities.filter { $0.value.tabID != tabID }
        turnDisplays = turnDisplays.filter { $0.key.tabID != tabID }
        chooserClicks[tabID] = nil
        update()
    }

    func clear() {
        activities.removeAll()
        turnDisplays.removeAll()
        chooserClicks.removeAll()
        update()
    }

    func expire() {
        let date = now()
        activities = activities.filter { $0.value.expiresAt.map { $0 > date } ?? true }
        update()
    }

    private func update() {
        var owners: [UUID: [UUID: Actor]] = [:]
        for (key, display) in turnDisplays {
            owners[key.tabID, default: [:]][key.ownerID] = display.actor
        }
        for activity in activities.values {
            owners[activity.tabID, default: [:]][activity.ownerID] = Actor(id: activity.ownerID, name: activity.name, color: color(of: activity.ownerID))
        }
        let tabs = Set(owners.keys)
        let actors = owners.mapValues { $0.values.sorted { $0.id.uuidString < $1.id.uuidString } }
        if actors != actorsByTab { actorsByTab = actors }
        if tabs != tabIDs { tabIDs = tabs }
        // A cursor goes with its agent, also while another agent stays on the tab.
        let pointers = pointersByTab.filter { tab, pointer in owners[tab]?[pointer.ownerID] != nil }
        if pointers.count != pointersByTab.count { pointersByTab = pointers }
        expiryTask?.cancel()
        expiryTask = nil
        guard schedulesExpiry, let expiry = activities.values.compactMap(\.expiresAt).min() else { return }
        let delay = max(0, expiry.timeIntervalSince(now()))
        let deadline = ContinuousClock.now + .seconds(delay)
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            self?.expire()
        }
    }
}
