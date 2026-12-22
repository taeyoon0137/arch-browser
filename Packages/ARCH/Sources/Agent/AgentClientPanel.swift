// An outside client's conversation in the agent panel, beside the sidebar that lists it with the Persona's conversations (docs/agents.md, In the browser).
// It records each step as the host describes it, with a button for its tab, and pins the client's oldest waiting card below the steps. An outside call's cards also show on the tab or window they concern (`AgentOutsideCard`), except in a window whose panel shows the client; the service never opens the panel for them.
// A step marks page text addressed to AI agents.
// While Arch is in the background, it posts a notification without content; an in-app session's may offer Reply. In-app sessions use `AgentSessionPanel` in `AgentPanel.swift` instead.
import AgentControl
import AppKit
import ARCHEngine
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

    public init(date: Date, sentence: String, tabID: UUID? = nil, tabHandle: String? = nil, status: AgentResultStatus, addressesAgents: Bool = false, tool: String = "") {
        self.tool = tool
        self.id = UUID()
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

    /// The notice that a session's task ended, which names only how it ended, since notifications show on the lock screen. With `repliable`, it offers Reply, whose text goes to the session as the user's next message.
    static func endedRequest(for ownerID: UUID, failed: Bool, repliable: Bool = false) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = failed ? localized("An agent task in Arch needs attention") : localized("An agent finished a task in Arch")
        if repliable { content.categoryIdentifier = replyCategory }
        return UNNotificationRequest(identifier: endedPrefix + ownerID.uuidString, content: content, trigger: nil)
    }

    // MARK: Replies

    /// The category of a notice that offers Reply, and its text action.
    static let replyCategory = "arch.agent.reply"
    static let replyAction = "arch.agent.reply.send"
    /// The `ask_user` card a waiting notice's reply answers.
    static let questionKey = "ARCHAgentQuestion"

    /// Where a notice's reply goes: the session as its next message, or one `ask_user` card as its answer. A notice whose owner waits on any other card, such as an approval, offers no Reply, since a sensitive card takes only a real click.
    public enum ReplyTarget: Equatable, Sendable {
        case message
        case question(UUID)
    }

    /// What the user typed in a notice's Reply, and where it goes.
    public struct Reply: Equatable, Sendable {
        public var ownerID: UUID
        public var target: ReplyTarget
        public var text: String
    }

    /// Where a notice for the owner may send a reply, given whether it is a task-ended notice; nil offers no Reply (`AgentService` sets it).
    @MainActor static var replyTarget: (UUID, Bool) -> ReplyTarget? = { _, _ in nil }

    /// The reply a notification response carries: Reply's text on one of these notices, without the spaces and line breaks around it. Nil for any other response, such as a click, a website's or a download's notification, or an empty reply.
    public static func reply(identifier: String, action: String, userInfo: [AnyHashable: Any], text: String?) -> Reply? {
        guard action == replyAction, let ownerID = ownerID(in: identifier),
              let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if isEndedNotice(identifier) { return Reply(ownerID: ownerID, target: .message, text: text) }
        guard let question = (userInfo[questionKey] as? String).flatMap(UUID.init(uuidString:)) else { return nil }
        return Reply(ownerID: ownerID, target: .question(question), text: text)
    }

    public static func reply(in response: UNNotificationResponse) -> Reply? {
        let request = response.notification.request
        return reply(identifier: request.identifier, action: response.actionIdentifier, userInfo: request.content.userInfo,
                     text: (response as? UNTextInputNotificationResponse)?.userText)
    }

    /// The Reply category: a text action that runs without bringing Arch forward.
    static var replyCategoryDefinition: UNNotificationCategory {
        let action = UNTextInputNotificationAction(identifier: replyAction, title: localized("Reply"), options: [],
                                                   textInputButtonTitle: localized("Send"), textInputPlaceholder: localized("Message"))
        return UNNotificationCategory(identifier: replyCategory, actions: [action], intentIdentifiers: [], options: [])
    }

    /// Adds the Reply category to the center's categories before a notice that offers it posts. Chromium's notification service sets the whole category set to its own when it adds or releases a website's category, so the category is added again with each notice rather than once at launch.
    private static func registerReplyCategory(in center: UNUserNotificationCenter) async {
        let categories = await center.notificationCategories()
        guard !categories.contains(where: { $0.identifier == replyCategory }) else { return }
        center.setNotificationCategories(categories.union([replyCategoryDefinition]))
    }

    /// The sender a session's notices name: the provider of its model, with the provider's mark as its picture (`AgentService` sets it). Nil, as for an outside client, leaves the notice with the app's icon.
    @MainActor static var sender: (UUID) -> SenderNotification.Sender? = { _ in nil }

    /// `request` as a message from the owner's sender, where there is one.
    @MainActor static func fromSender(_ request: UNNotificationRequest, ownerID: UUID) async -> UNNotificationRequest {
        guard let sender = sender(ownerID), let content = request.content.mutableCopy() as? UNMutableNotificationContent else { return request }
        return UNNotificationRequest(identifier: request.identifier, content: await SenderNotification.contentAfterDonating(content, from: sender, conversation: ownerID.uuidString), trigger: nil)
    }

    /// Posts `request` as a message from the owner's sender, unless Arch became active while the message was donated.
    @MainActor private static func post(_ request: UNNotificationRequest, ownerID: UUID) {
        Task { @MainActor in
            let request = await fromSender(request, ownerID: ownerID)
            guard !NSApp.isActive else { return }
            let center = UNUserNotificationCenter.current()
            if request.content.categoryIdentifier == replyCategory { await registerReplyCategory(in: center) }
            center.requestAuthorization(options: [.alert]) { granted, _ in
                if granted { center.add(request) }
            }
        }
    }

    /// Posts the notice when a session's turn ends on its own or fails while Arch is inactive; a turn the user stopped posts none.
    @MainActor static func notifyEnded(_ ownerID: UUID, failed: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app", !NSApp.isActive else { return }
        post(endedRequest(for: ownerID, failed: failed, repliable: replyTarget(ownerID, true) == .message), ownerID: ownerID)
    }

    /// The waiting notice. With `question`, an `ask_user` card the owner waits on, it offers Reply, whose text answers that card; the card's ID is the only thing it carries.
    static func request(for ownerID: UUID, question: UUID? = nil) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = localized("An agent is waiting for you in Arch")
        if let question {
            content.categoryIdentifier = replyCategory
            content.userInfo = [questionKey: question.uuidString]
        }
        return UNNotificationRequest(identifier: identifier(for: ownerID), content: content, trigger: nil)
    }

    /// Posts a content-free notification when Arch is inactive and a client waits.
    @MainActor static func notify(_ ownerID: UUID) {
        guard Bundle.main.bundleURL.pathExtension == "app", !NSApp.isActive else { return }
        var question: UUID?
        if case .question(let id)? = replyTarget(ownerID, false) { question = id }
        post(request(for: ownerID, question: question), ownerID: ownerID)
    }

    /// Removes the owner's notification once nothing of it waits, so that a later click does not reopen an answered card.
    static func withdraw(_ ownerID: UUID) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier(for: ownerID)])
        center.removePendingNotificationRequests(withIdentifiers: [identifier(for: ownerID)])
    }
}

/// An outside client's conversation in the agent panel, beside the sidebar of earlier conversations as a session's: its steps, and its oldest waiting card pinned below them as a session's is, with the next following once it is answered.
public struct AgentPanel: View {
    @ObservedObject var model: AgentPanelModel
    @ObservedObject var approvals: AgentApprovals
    let ownerID: UUID
    let close: () -> Void
    /// Shows or hides the sidebar of earlier conversations, as the session's title bar does.
    let toggleConversations: (() -> Void)?
    /// The live page of a tab `hand_to_user` hands to the user in this window's agent panel (`AgentPanelActions.handedPage`), which its hand-off card shows.
    let handedPage: ((UUID) -> AnyView?)?
    /// A tab's icon as the sidebar draws it and an engine's mark, for a card's details (`AgentPanelActions`).
    let tabIcon: ((UUID) -> AnyView?)?
    let engineIcon: ((EngineKind) -> AnyView?)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The height below the title bar, of which a waiting card takes its share as in a session's conversation.
    @State private var conversationHeight: CGFloat = 0
    /// Whether a new step scrolls into view: until the user scrolls up to earlier steps, and again once they are back at the end.
    @State private var followsSteps = true

    public init(model: AgentPanelModel, ownerID: UUID, close: @escaping () -> Void, toggleConversations: (() -> Void)? = nil,
                handedPage: ((UUID) -> AnyView?)? = nil, tabIcon: ((UUID) -> AnyView?)? = nil, engineIcon: ((EngineKind) -> AnyView?)? = nil) {
        self.handedPage = handedPage
        self.tabIcon = tabIcon
        self.engineIcon = engineIcon
        self.model = model
        approvals = model.approvals
        self.ownerID = ownerID
        self.close = close
        self.toggleConversations = toggleConversations
    }

    private var owner: AgentPanelOwner? { model.owners[ownerID] }

    private var steps: [AgentStepRecord] { model.steps[ownerID] ?? [] }

    private var pendingCards: [AgentApproval] { approvals.pending.filter { $0.ownerID == ownerID } }

    public var body: some View {
        VStack(spacing: 0) {
            titleBar
            VStack(spacing: 0) {
                stepList
                if let card = pendingCards.first {
                    AgentHeightCap(maxHeight: pendingCardHeight(for: card)) {
                        pendingDecision(card)
                    }
                    .layoutPriority(1)
                    .transition(AgentCardMotion.transition(reduceMotion))
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { conversationHeight = $0 }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: pendingCards.first?.id)
    }

    /// A session's title bar's measures: the sidebar of earlier conversations, the client's name with its access and "Persona / Space" below, then Stop and Close.
    private var titleBar: some View {
        HStack(spacing: 12) {
            if let toggleConversations {
                ArchIconButton(symbol: "sidebar.left", label: localized("Show Earlier Tasks"), action: toggleConversations)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(owner?.name ?? localized("Agent"))
                    .font(AgentPanelTitleBar.titleFont)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let owner {
                    Text("\(owner.access) \u{00B7} \(owner.place)")
                        .font(.system(size: AgentPanelMetrics.detailSize))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            Spacer(minLength: 4)
            Button(localized("Stop")) { model.stop(ownerID) }
                .buttonStyle(.arch(.destructive, size: .small))
                .help(localized("Disconnect this client and deny its waiting requests. Its access stays."))
            ArchIconButton(symbol: "xmark", label: localized("Close Agent Panel"), action: close)
        }
        .padding(.leading, AgentPanelTitleBar.leading)
        .padding(.trailing, AgentPanelTitleBar.trailing)
        .frame(height: AgentPanelTitleBar.height)
    }

    private var stepList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if steps.isEmpty {
                        Text("The steps of this client show here.", bundle: .module)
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
                                    .foregroundStyle(ArchColor.warning)
                                    .padding(.leading, 24)
                            }
                        }
                        .font(.callout)
                        .transition(.opacity.combined(with: .offset(y: 4)))
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .animation(.easeOut(duration: 0.2), value: steps.count)
                .background(AgentUserScrollWatcher { followsSteps = $0 })
            }
            .frame(maxHeight: .infinity)
            .clipped()
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: steps.last?.id) {
                guard followsSteps else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    /// The oldest waiting card, as a session pins its own above the message field; the page area's corner leaves it to this panel while the panel shows the client.
    private func pendingDecision(_ card: AgentApproval) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AgentApprovalCard(approval: card, approvals: approvals, tab: { [model] in model.tab($0) },
                              handedPage: handedPageView(for: card), tabIcon: tabIcon, engineIcon: engineIcon, mayTakeFocus: true) {
                if let tabID = card.tabID { model.showTab(tabID) }
            }
            .id(card.id)
            if pendingCards.count > 1 {
                Text(pendingCards.count == 2 ? localized("1 more request waits after this one.") : localized("\(pendingCards.count - 1) more requests wait after this one."))
                    .font(.system(size: AgentPanelMetrics.detailSize))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        // The steps scroll up to the card's own edge; their list keeps the room above the card.
        .padding(.bottom, 10)
    }

    /// The page `hand_to_user` hands to the user, which its card shows while this window's agent panel holds the card's tab.
    private func handedPageView(for card: AgentApproval) -> AnyView? {
        guard case .handToUser = card.kind, let tabID = card.tabID else { return nil }
        return handedPage?(tabID)
    }

    /// The room a waiting card may take, as in a session's conversation: its share of the panel, a larger one for a hand-off card that shows its page, leaving the steps a line.
    private func pendingCardHeight(for card: AgentApproval) -> CGFloat {
        let hands = handedPageView(for: card) != nil
        guard conversationHeight > 0 else { return hands ? .infinity : AgentPanelMetrics.pendingMinHeight }
        let share = hands ? AgentPanelMetrics.handedPageCardShare : AgentPanelMetrics.pendingShare
        return min(max(AgentPanelMetrics.pendingMinHeight, conversationHeight * share), max(0, conversationHeight - 48))
    }
}

/// Reports where the user's own scrolling leaves the scroll view around it: true at the end, false on the way up from it. New rows and the scrolls that follow them report nothing, so steps that come faster than the list scrolls do not read as the user leaving the end.
private struct AgentUserScrollWatcher: NSViewRepresentable {
    let changed: (Bool) -> Void

    func makeNSView(context: Context) -> WatcherView { WatcherView() }

    func updateNSView(_ view: WatcherView, context: Context) { view.changed = changed }

    final class WatcherView: NSView {
        var changed: ((Bool) -> Void)?
        private weak var observed: NSScrollView?
        /// The list's position before the user's current scroll event.
        private var top: CGFloat = 0
        /// How far above the end still counts as at the end, as in a session's transcript.
        private static let slack: CGFloat = 24

        // Clicks reach the views around it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let scrollView = window == nil ? nil : enclosingScrollView
            guard scrollView !== observed else { return }
            let center = NotificationCenter.default
            for (name, action) in [(NSScrollView.willStartLiveScrollNotification, #selector(scrollStarts)), (NSScrollView.didLiveScrollNotification, #selector(scrolled))] {
                if let observed { center.removeObserver(self, name: name, object: observed) }
                if let scrollView { center.addObserver(self, selector: action, name: name, object: scrollView) }
            }
            observed = scrollView
        }

        @objc private func scrollStarts(_ notification: Notification) { top = observed?.contentView.bounds.minY ?? 0 }

        @objc private func scrolled(_ notification: Notification) {
            guard let observed, let content = observed.documentView else { return }
            let shown = observed.contentView.bounds
            if content.frame.height - shown.maxY <= Self.slack { changed?(true) } else if shown.minY < top { changed?(false) }
            top = shown.minY
        }
    }
}
