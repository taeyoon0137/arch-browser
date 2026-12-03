// The first panel for outside clients replaces the page reader in a window's trailing column (docs/agents.md, In the browser).
// It shows each step as the host describes it, with a button for its tab. Cards are grouped by page and answered in the panel, never over the page.
// A step marks page text addressed to AI agents. The service opens the panel in the front main window when a card waits.
// While Arch is in the background, it posts a notification without content. In-app sessions use `AgentSessionPanel` in `AgentPanel.swift` instead.
import AgentControl
import AppKit
import Controls
import SwiftUI
import UserNotifications

/// One step of a client, as the panel shows it to the user.
public struct AgentStepRecord: Identifiable, Equatable {
    public let id: UUID
    public var date: Date
    public var sentence: String
    public var tabID: UUID?
    public var tabHandle: String?
    public var status: AgentResultStatus
    /// The result's page text has phrases addressed to AI agents.
    public var addressesAgents: Bool
    /// The tool, which picks the step's icon.
    public var tool: String

    public init(id: UUID = UUID(), date: Date, sentence: String, tabID: UUID? = nil, tabHandle: String? = nil, status: AgentResultStatus, addressesAgents: Bool = false, tool: String = "") {
        self.tool = tool
        self.id = id
        self.date = date
        self.sentence = sentence
        self.tabID = tabID
        self.tabHandle = tabHandle
        self.status = status
        self.addressesAgents = addressesAgents
    }
}

/// Who a panel is about: the client's name, its access, and its place as "Persona / Space".
public struct AgentPanelOwner: Equatable {
    public var name: String
    public var access: String
    public var place: String

    public init(name: String, access: String, place: String) {
        self.name = name
        self.access = access
        self.place = place
    }
}

/// What the agent panel shows, which the service keeps and the browser host places in the windows.
@MainActor public final class AgentPanelModel: ObservableObject {
    @Published public private(set) var steps: [UUID: [AgentStepRecord]] = [:]
    @Published public private(set) var owners: [UUID: AgentPanelOwner] = [:]
    public let approvals: AgentApprovals
    /// Set by the service: shows a step's tab, and Stop, which disconnects the client.
    var showTab: (UUID) -> Void = { _ in }
    /// Set by the service: finds a tab a card names, so that cards name it by its title instead of a handle.
    var tab: (UUID) -> AgentTabInfo? = { _ in nil }
    var stop: (UUID) -> Void = { _ in }
    /// The steps kept per client, in memory only.
    static let keptSteps = 300

    public init(approvals: AgentApprovals) {
        self.approvals = approvals
    }

    /// Adds a client's step and keeps at most 300 steps for that client.
    func record(_ step: AgentStepRecord, for ownerID: UUID) {
        var list = steps[ownerID] ?? []
        list.append(step)
        if list.count > Self.keptSteps { list.removeFirst(list.count - Self.keptSteps) }
        steps[ownerID] = list
    }

    /// Updates the client's displayed name, access, and place when they change.
    func describe(_ owner: AgentPanelOwner, for ownerID: UUID) {
        if owners[ownerID] != owner { owners[ownerID] = owner }
    }

    /// The client whose agent folder holds a tab, or whose card is about it, for a window that selects that tab.
    public func owner(ofTab tabID: UUID) -> UUID? {
        approvals.pending.first { $0.tabID == tabID }?.ownerID ?? steps.first { $0.value.contains { $0.tabID == tabID } }?.key
    }

    /// The client whose card waited first, which a window opening the panel shows.
    public var firstWaitingOwner: UUID? { approvals.pending.first?.ownerID }
}

/// Says only that an agent waits, since notifications show on the lock screen. A bare build has no notification center.
public enum AgentAttention {
    private static let prefix = "arch.agent.waiting."

    public static func identifier(for ownerID: UUID) -> String { prefix + ownerID.uuidString }

    /// The prefix of a notice that a session's task ended while Arch was inactive.
    private static let endedPrefix = "arch.agent.ended."

    /// Extracts the owner ID of a waiting agent, or of a session whose task ended, from a notification identifier; a click on either opens the conversation.
    public static func ownerID(in identifier: String) -> UUID? {
        for prefix in [prefix, endedPrefix] where identifier.hasPrefix(prefix) {
            return UUID(uuidString: String(identifier.dropFirst(prefix.count)))
        }
        return nil
    }

    /// Whether a notification identifier is a task-ended notice, whose click opens the conversation even with no card waiting.
    public static func isEndedNotice(_ identifier: String) -> Bool { identifier.hasPrefix(endedPrefix) }

    /// The notice that a session's task ended, which names only how it ended, since notifications show on the lock screen.
    static func endedRequest(for ownerID: UUID, failed: Bool) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = failed ? localized("An agent task in Arch needs attention") : localized("An agent finished a task in Arch")
        return UNNotificationRequest(identifier: endedPrefix + ownerID.uuidString, content: content, trigger: nil)
    }

    /// Posts the notice when a session's turn ends on its own or fails while Arch is inactive; a turn the user stopped posts none.
    static func notifyEnded(_ ownerID: UUID, failed: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app", !NSApp.isActive else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            if granted { center.add(endedRequest(for: ownerID, failed: failed)) }
        }
    }

    static func request(for ownerID: UUID) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = localized("An agent is waiting for you in Arch")
        return UNNotificationRequest(identifier: identifier(for: ownerID), content: content, trigger: nil)
    }

    /// Posts a content-free notification when Arch is inactive and a client waits.
    static func notify(_ ownerID: UUID) {
        guard Bundle.main.bundleURL.pathExtension == "app", !NSApp.isActive else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert]) { granted, _ in
            if granted { center.add(request(for: ownerID)) }
        }
    }

    /// Removes the owner's notification once nothing of it waits, so that a later click does not reopen an answered card.
    static func withdraw(_ ownerID: UUID) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier(for: ownerID)])
        center.removePendingNotificationRequests(withIdentifiers: [identifier(for: ownerID)])
    }
}

/// Shows an outside client's steps and waiting approval cards in a trailing column.
public struct AgentPanel: View {
    @ObservedObject var model: AgentPanelModel
    @ObservedObject var approvals: AgentApprovals
    let ownerID: UUID
    let close: () -> Void
    /// The live page of a tab `hand_to_user` hands to the user in this window's agent panel (`AgentPanelActions.handedPage`), which its hand-off card shows.
    let handedPage: ((UUID) -> AnyView?)?
    /// A tab's icon as the sidebar draws it, for a hand-off card's page line (`AgentPanelActions.tabIcon`).
    let tabIcon: ((UUID) -> AnyView?)?

    public init(model: AgentPanelModel, ownerID: UUID, close: @escaping () -> Void, handedPage: ((UUID) -> AnyView?)? = nil, tabIcon: ((UUID) -> AnyView?)? = nil) {
        self.handedPage = handedPage
        self.tabIcon = tabIcon
        self.model = model
        approvals = model.approvals
        self.ownerID = ownerID
        self.close = close
    }

    private var owner: AgentPanelOwner? { model.owners[ownerID] }

    /// The first hand-off card of each tab, in the order the panel shows the cards: the one that shows the tab's page.
    static func firstHandOffs(in cards: [AgentApproval]) -> Set<UUID> {
        var tabs: Set<UUID> = [], firsts: Set<UUID> = []
        for card in cards {
            guard case .handToUser = card.kind, let tabID = card.tabID, tabs.insert(tabID).inserted else { continue }
            firsts.insert(card.id)
        }
        return firsts
    }
    private var steps: [AgentStepRecord] { model.steps[ownerID] ?? [] }

    public var body: some View {
        VStack(spacing: 0) {
            // The same title bar as a session's: the client's name in the headline font, its access and "Persona / Space" as the caption, then Stop and Close.
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(owner?.name ?? localized("Agent"))
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let owner {
                        Text("\(owner.access) \u{00B7} \(owner.place)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 4)
                Button(localized("Stop")) { model.stop(ownerID) }
                    .buttonStyle(.arch(.destructive, size: .small))
                    .help(localized("Disconnect this client and deny its waiting requests. Its access stays."))
                // The panel title row's toolbar icon button, as in a session's header.
                ArchIconButton(symbol: "xmark", label: localized("Close Agent Panel"), action: close)
            }
            .padding(.leading, 16)
            .padding(.trailing, 10)
            .frame(minHeight: 48)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        if steps.isEmpty, approvals.groups(of: ownerID).isEmpty {
                            Text("The steps of this client show here, with what Arch asks you.", bundle: .module)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        // The session transcript's step line, with the action's icon; the tab's handle stays out of view.
                        ForEach(steps) { step in
                            VStack(alignment: .leading, spacing: 2) {
                                AgentActivityLine(step: AgentStep(tool: step.tool, sentence: step.sentence, tabHandle: step.tabHandle, tabID: step.tabID, status: step.status),
                                                  showTab: { model.showTab($0) })
                                if step.addressesAgents {
                                    Text("This page contains text addressed to AI agents.", bundle: .module)
                                        .foregroundStyle(.orange)
                                        .padding(.leading, 24)
                                }
                            }
                            .font(.callout)
                            .transition(.opacity.combined(with: .offset(y: 4)))
                        }
                        let groups = approvals.groups(of: ownerID)
                        let pageCards = Self.firstHandOffs(in: groups.flatMap { $0 })
                        // Each group by its first card, so that a card answered above leaves the others' views, and their focus, as they were.
                        ForEach(groups, id: \.first?.id) { group in
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(group) { approval in
                                    // A hand-off card shows the page it hands to the user, as in a session's conversation; of several on one tab, only the first, since the page shows in one place (window rule 1).
                                    let page: AnyView? = pageCards.contains(approval.id) ? approval.tabID.flatMap { handedPage?($0) } : nil
                                    // Only the panel's first card may take the keyboard focus, so that cards never take it from one another.
                                    AgentApprovalCard(approval: approval, approvals: approvals, tab: { model.tab($0) }, handedPage: page,
                                                      tabIcon: approval.tabID.flatMap { tabIcon?($0) }, mayTakeFocus: approval.id == groups.first?.first?.id) { if let tabID = approval.tabID { model.showTab(tabID) } }
                                }
                            }
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .animation(.easeOut(duration: 0.2), value: steps.count)
                }
                .clipped()
                .onChange(of: approvals.pending.count) {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                    // With no card left and no message field here, a hand-off of the focus ends unused.
                    if approvals.groups(of: ownerID).isEmpty { _ = approvals.takeFocusHandoff(for: ownerID) }
                }
                .onChange(of: steps.count) { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) } }
            }
        }
    }
}
