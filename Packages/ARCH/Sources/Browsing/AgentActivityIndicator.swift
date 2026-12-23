// The window's agents indicator over the page area's top trailing corner (`docs/agents.md`), invisible with Open Agent under the pointer while no agent acts, and while any agent acts a circle in the Google account bar's surface, which bursts for a moment with the provider's mark when a session's turn starts and grows into a card of the acting sessions and clients, with Stop All Agents, under the pointer or on a click.
import AI
import Agent
import Controls
import SwiftUI

/// The agents indicator: at rest a dot as high as the Google account handle and in its blurred style, `PageBar.topInset` from the page area's top and trailing edges, growing into a rounded rectangle as high as a page bar, in the same row as a Google account bar, whose surface it shares (`PageBarSurface`). It is in the window always, its dot invisible while no agent acts, when the pointer over it grows it into Open Agent instead of the card; it leaves the window's agent panel is open, in page fullscreen, under a preview, and while an outside call's card stands in its corner (`AgentActivityIndicatorModel.isShown`). When a turn of a session the window lists starts, the circle grows for two seconds into a rounded rectangle with the page bars' corners that says Thinking over the session's title, with its provider's mark where the agents mark was, then settles back. The pointer over it, or a click, grows it into a card that lists the sessions with their state and the outside clients, each of which opens as the sidebar's menu did, and Stop All Agents. With Reduce Motion it changes without growing.
struct AgentActivityIndicator: View {
    @ObservedObject var agents: AgentService
    /// Observed so that a client's row says when its cards wait.
    @ObservedObject var approvals: AgentApprovals
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @StateObject private var model = AgentActivityIndicatorModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.spaceTheme) private var theme
    /// Whether a page fills the window, a preview covers the page area, or an outside call's card stands in the indicator's corner.
    let isSuppressed: Bool
    /// The tallest the card's rows get before they scroll.
    let maxRowsHeight: CGFloat
    /// Reports whether the dot can be seen, so the page area keeps the trailing pane's bars clear of it.
    let shownDidChange: (Bool) -> Void
    /// The burst's label width.
    @State private var burstLabelWidth: CGFloat = 0
    /// Open Agent's width.
    @State private var idleLabelWidth: CGFloat = 0
    /// The card's rows' height.
    @State private var listHeight: CGFloat = 0
    /// Whether the circle has been in view for a moment, so an indicator that comes into view with a burst shows the circle first and grows out of it.
    @State private var isPlaced = false

    static let cardWidth: CGFloat = 280
    static let maximumBurstWidth: CGFloat = 280
    /// The resting dot's size: the Google account handle's height, in its style.
    static let dotSize = GoogleAccountTabLayer.handleHeight
    /// The room around the dot that also takes the pointer and clicks, as around the Google account handle.
    static let dotReach = EdgeInsets(top: 0, leading: 10, bottom: 6, trailing: 0)
    /// How far the indicator reaches into the page area from its top and trailing edges when it grows, which the trailing pane's find bar and Google account bar keep clear of.
    static let reach = PageBar.topInset + PageBar.height

    init(agents: AgentService, isSuppressed: Bool, maxRowsHeight: CGFloat, shownDidChange: @escaping (Bool) -> Void) {
        self.agents = agents
        approvals = agents.approvals
        self.isSuppressed = isSuppressed
        self.maxRowsHeight = maxRowsHeight
        self.shownDidChange = shownDidChange
    }

    /// The sessions this window lists: a private window's own, or those of no private window.
    private var listedSessions: [AgentSession] {
        agents.sessions.filter {
            AgentActivityIndicatorModel.lists(sessionPrivateID: $0.privateSessionID, isTurnRunning: $0.isTurnRunning, windowPrivateID: windowModel.privateSessionID)
        }
    }

    var body: some View {
        let sessions = listedSessions
        let isShown = AgentActivityIndicatorModel.isShown(isAgentPanelOpen: windowModel.agentPanel != nil, isSuppressed: isSuppressed)
        let isVisible = AgentActivityIndicatorModel.isVisible(isShown: isShown, isAnyAgentActing: agents.isAnyAgentActing)
        ZStack(alignment: .topTrailing) {
            if isShown {
                // While an agent waits for the user, the dot breathes between its faint resting look and a clear one; it is a state, so it breathes under Reduce Motion too.
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isWaiting(sessions))) { context in
                    surface(sessions: sessions, breath: isWaiting(sessions) ? AgentWaitingBreath.level(at: context.date) : 0)
                }
                    // Escape or a click outside closes the card, whether the pointer or a click opened it.
                    .background(OutsideClickDismissal(isActive: model.shape == .list, dismiss: model.closeList))
                    .padding(.top, PageBar.topInset)
                    .padding(.trailing, PageBar.topInset)
                    .transition(.opacity)
                    .onAppear {
                        DispatchQueue.main.async {
                            withAnimation(reduceMotion ? nil : PromptMotion.arrival(reduceMotion: false)) { isPlaced = true }
                        }
                    }
                    .onDisappear { isPlaced = false }
            }
        }
        .animation(reduceMotion ? nil : PromptMotion.arrival(reduceMotion: false), value: model.shape)
        .animation(reduceMotion ? nil : PromptMotion.scrim(reduceMotion: false), value: isShown)
        .onChange(of: sessions.map(\.id), initial: true) { _, ids in model.turnsDidChange(running: ids, isShown: isShown) }
        .onChange(of: isShown, initial: true) { _, shown in
            if !shown { model.rest() }
        }
        .onChange(of: isVisible, initial: true) { _, visible in shownDidChange(visible) }
    }

    /// Whether an agent of the window's sessions or an outside client waits for the user.
    private func isWaiting(_ sessions: [AgentSession]) -> Bool {
        !approvals.pending.isEmpty || sessions.contains { $0.state == .waitingForUser }
    }

    /// One surface at the page area's top trailing corner in the window's own background: the dot itself, which widens leftward into the burst's rounded rectangle, or widens and grows down into the card, keeping its top trailing corner. What it holds is drawn at its place and shows as the surface reaches it. `breath` is how clear the resting dot is while an agent waits.
    private func surface(sessions: [AgentSession], breath: Double) -> some View {
        // With no agent acting the dot is invisible, and the pointer over it grows it into a bar with Open Agent instead of the card.
        let isIdle = !agents.isAnyAgentActing
        let isOpen = model.shape == .list && !isIdle
        let isIdleOpen = model.shape == .list && isIdle
        let burstSession: AgentSession? = if case .burst(let id) = model.shape, isPlaced { sessions.first { $0.id == id } ?? agents.sessions.first { $0.id == id } } else { nil }
        let burstWidth = min(Self.maximumBurstWidth, burstLabelWidth + PageBar.height)
        // At rest a dot as high as the Google account handle and in its blurred style; grown into the burst or the card, the page bars' rounded rectangle.
        let isGrown = isPlaced && (isOpen || isIdleOpen || burstSession != nil)
        let idleWidth = min(Self.maximumBurstWidth, idleLabelWidth)
        let width = isOpen ? Self.cardWidth : isIdleOpen ? idleWidth : isGrown ? burstWidth : Self.dotSize
        let height = isOpen ? PageBar.height + listHeight : isGrown ? PageBar.height : Self.dotSize
        let radius = isGrown ? PageBar.cornerRadius : Self.dotSize / 2
        let mark = PageBar.mark(on: theme)
        let isWaiting = isWaiting(sessions)
        let contentWidth = max(Self.cardWidth, burstWidth, idleWidth)
        return VStack(alignment: .trailing, spacing: 0) {
            HStack(spacing: 0) {
                ZStack(alignment: .trailing) {
                    if let burstSession {
                        AgentBurstLabel(session: burstSession)
                            .frame(maxWidth: Self.maximumBurstWidth - PageBar.height, alignment: .trailing)
                            .transition(.identity)
                    } else if isIdleOpen {
                        AgentOpenLabel(provider: newTaskProvider, open: openAgent)
                            .transition(.identity)
                    }
                    // Opened, the surface is a card, and its first line is the card's title.
                    Text("Agents", bundle: .module)
                        .font(.system(size: 13, weight: .semibold))
                        .padding(.leading, 8 + PageBar.rowInset)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Never faded in place, as the rows: the card's growth uncovers it, and its shrinking covers it.
                        .modifier(AgentCardRowsVisibility())
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityHidden(while: !isOpen)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                // Only the burst shows a mark: Open Agent carries its own at its leading edge, and the card has its title alone, also on its way to and from the dot.
                if burstSession != nil {
                    Button(action: isIdle ? openAgent : toggleList) {
                        AgentIndicatorMark(provider: burstSession.flatMap(provider(of:)), providers: AgentProviderLogo.distinctMarks(sessions.map(provider(of:))),
                                           isBursting: burstSession != nil)
                            .frame(width: PageBar.height, height: PageBar.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(ArchPlainButtonStyle(.control))
                    .help(isIdle ? localized("Open Agent") : isWaiting ? localized("An agent is waiting for you") : localized("Agents are working"))
                    .accessibilityLabel(isIdle ? localized("Open Agent") : localized("Agents"))
                    .accessibilityValue(isIdle ? "" : isWaiting ? localized("An agent is waiting for you") : localized("Agents are working"))
                    // It leaves and comes back at once as the card opens and closes, never fading in place.
                    .transition(.identity)
                }
            }
            .frame(width: contentWidth, height: PageBar.height)
            AgentIndicatorList(agents: agents, approvals: approvals, sessions: sessions, maxRowsHeight: maxRowsHeight, isOpen: isOpen, close: model.closeList)
                .frame(width: Self.cardWidth)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                // Never faded in place: the card grows down over the rows and shrinks up over them.
                .modifier(AgentCardRowsVisibility())
                .allowsHitTesting(isOpen)
                .accessibilityHidden(while: !isOpen)
        }
        .frame(width: contentWidth)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(mark.color)
        // While the surface is the dot, what it holds is drawn small enough to fit inside it, and grows with it, as in the Google account handle.
        .scaleEffect(isGrown ? 1 : Self.dotSize / PageBar.height, anchor: .topTrailing)
        // The card's title and rows stay in it whenever the burst or Open Agent does not take its place, so the surface uncovers them as it grows and they leave its area as it shrinks (`AgentCardRowsVisibility`).
        .environment(\.agentCardShowsRows, burstSession == nil && !isIdleOpen)
        // The surface's size on its way decides its look, so it keeps the card's look until it is the dot again (`AgentIndicatorGrowth`). With no agent acting the resting dot is invisible; it still takes the pointer, which grows it into Open Agent.
        .modifier(AgentIndicatorGrowth(width: width, height: height, radius: radius, isCard: isOpen, isIdle: isIdle, breath: breath))
        // The dot also takes the pointer and clicks around it, so it is easy to reach.
        .overlay {
            if !isGrown {
                Button(action: isIdle ? openAgent : toggleList) { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .help(isIdle ? localized("Open Agent") : isWaiting ? localized("An agent is waiting for you") : localized("Agents are working"))
                    .accessibilityLabel(isIdle ? localized("Open Agent") : localized("Agents"))
            }
        }
        .padding(isGrown ? EdgeInsets() : Self.dotReach)
        .background(ArrowCursorArea())
        .contentShape(Rectangle())
        // The burst label's and Open Agent's widths, read from copies that are never drawn, which the surface grows to.
        .background {
            if let burstSession {
                AgentBurstLabel(session: burstSession)
                    .fixedSize()
                    .hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { burstLabelWidth = $0 }
            }
            AgentOpenLabel(provider: newTaskProvider, open: {})
                .fixedSize()
                .hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { idleLabelWidth = $0 }
        }
        .onHover { inside in
            if inside {
                model.pointerDidEnter()
            } else {
                model.pointerDidExit()
            }
        }
    }

    /// Open Agent: the window's agent panel, with its draft, its latest conversation in the space, or a new task, as the toolbar's button opens it.
    private func openAgent() {
        model.closeList()
        windowModel.toggleAgentPanel()
    }

    /// A click on the circle keeps the card open, or closes a card a click opened.
    private func toggleList() {
        model.toggleList()
    }

    /// The connection of the model a new task starts with, whose mark Open Agent shows: the saved new-task model, or the `agent` route's first, as the composer picks.
    private var newTaskProvider: AIProviderConfiguration? {
        guard let id = (agents.newSessionModel ?? agents.agentModels().first)?.provider else { return nil }
        return windowModel.session.ai.settings.providers.first { $0.id == id }
    }

    /// The connection of the session's model, whose mark the burst shows, or nil for the automatic route.
    private func provider(of session: AgentSession) -> AIProviderConfiguration? {
        guard let id = (session.model ?? session.requestedModel)?.provider else { return nil }
        return windowModel.session.ai.settings.providers.first { $0.id == id }
    }
}

/// The burst's mark: the bursting session's provider mark, held still; otherwise the provider's mark while the window lists sessions of one provider, and the agents mark for several or none. A provider without artwork of its own shows the agents mark, as everywhere else (`AgentProviderLogo`).
private struct AgentIndicatorMark: View {
    let provider: AIProviderConfiguration?
    /// One provider for each distinct mark, from `AgentProviderLogo.distinctMarks`.
    let providers: [AIProviderConfiguration?]
    let isBursting: Bool
    var body: some View {
        Group {
            if isBursting {
                AgentProviderLogo(provider: provider)
                    .transition(.identity)
            } else {
                // One provider shows its mark; several, or none, show the agents mark.
                AgentProviderLogo(provider: providers.count == 1 ? providers[0] : nil)
                    .transition(.identity)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Open Agent, with the mark of the provider a new task would use at its leading edge, or the agents mark: the bar the invisible dot grows into under the pointer while no agent acts.
private struct AgentOpenLabel: View {
    /// The provider of the model a new task starts with: the saved new-task model, or the `agent` route's first.
    let provider: AIProviderConfiguration?
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                // In the secondary level, as the find bar's leading symbol; the artwork's clear space is trimmed from the layout, as in the composer's model menu.
                AgentProviderLogo(provider: provider)
                    .padding(.horizontal, -3)
                Text("Open Agent", bundle: .module)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
            }
            // The symbol's small stars leave room at its leading edge, so its side takes less inset than the text's.
            .padding(.leading, 11)
            .padding(.trailing, 14)
            .frame(height: PageBar.height)
            .contentShape(Rectangle())
        }
        .buttonStyle(.archPlain)
    }
}

/// The burst's label: Thinking over the session's title, beside the mark.
private struct AgentBurstLabel: View {
    @ObservedObject var session: AgentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Thinking", bundle: .module)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(session.title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .frame(height: PageBar.height)
        .accessibilityElement(children: .combine)
    }
}

/// The card's rows: each session the window lists, by its provider's mark, title, place, stage or state, and its turn's running time, which opens its conversation; each outside client whose call runs or whose card waits, which opens its conversation; and Stop All Agents.
private struct AgentIndicatorList: View {
    @ObservedObject var agents: AgentService
    @ObservedObject var approvals: AgentApprovals
    let sessions: [AgentSession]
    let maxRowsHeight: CGFloat
    /// Whether the card shows, the only time its sessions' running times count each second.
    let isOpen: Bool
    let close: () -> Void
    @EnvironmentObject private var windowModel: BrowserWindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PromptScrollArea(maxHeight: maxRowsHeight) {
                VStack(spacing: 0) {
                    ForEach(sessions) { session in
                        Button {
                            close()
                            windowModel.showAgentSession(session.id)
                        } label: {
                            AgentIndicatorSessionRow(session: session, place: agents.place(of: session), isLive: isOpen)
                        }
                        .buttonStyle(PageBarRowStyle())
                    }
                    // Only clients that act: a call of theirs runs, or a card of theirs waits. A client that is only connected is in the agent panel's list.
                    ForEach(agents.connectedClients.filter { grant in
                        agents.workingClientIDs.contains(grant.id) || approvals.pending.contains { $0.ownerID == grant.id }
                    }) { grant in
                        let waits = approvals.pending.contains { $0.ownerID == grant.id }
                        let isPlugin = agents.pluginGrants.contains { $0.id == grant.id }
                        // The client's conversation in the agent panel, which pins its waiting card as a session's does.
                        Button {
                            close()
                            windowModel.showClientPanel(grant.id)
                        } label: {
                            AgentIndicatorRow(symbol: isPlugin ? "puzzlepiece.extension" : "terminal", title: grant.client.displayName,
                                              detail: waits ? localized("Waiting for You") : "\(grant.level.localizedTitle) \u{00B7} \(agents.place(of: grant))",
                                              isWaiting: waits)
                        }
                        .buttonStyle(PageBarRowStyle())
                    }
                }
            }
            Divider()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            Button {
                close()
                agents.stopAllAgents()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 19)
                        .accessibilityHidden(true)
                    Text("Stop All Agents", bundle: .module)
                        .font(.system(size: 13))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: ArchRowSize.compact.height, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(PageBarRowStyle())
        }
        .padding(.horizontal, PageBar.rowInset)
        .padding(.top, 2)
        .padding(.bottom, PageBar.rowInset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localized("Agents"))
        // Escape closes the card; assistive apps close it the same way.
        .accessibilityAction(.escape, close)
    }
}

/// A session's row, which follows the session's title, its current stage or state, and how long its turn has run, counted each second while the card shows.
private struct AgentIndicatorSessionRow: View {
    @ObservedObject var session: AgentSession
    let place: String
    /// Whether the card shows; a hidden card's row keeps the time it last read.
    let isLive: Bool

    var body: some View {
        if isLive, let start = session.turnStartedAt {
            TimelineView(.periodic(from: start, by: 1)) { context in
                row(now: context.date)
            }
        } else {
            row(now: Date())
        }
    }

    private func row(now: Date) -> some View {
        let isWaiting = session.state == .waitingForUser
        let detail = AgentActivityIndicatorModel.sessionDetail(place: place, status: isWaiting ? localized("Waiting for You") : session.statusText,
                                                               stage: isWaiting ? nil : session.currentStageTitle,
                                                               elapsed: session.turnStartedAt.map { now.timeIntervalSince($0) })
        return AgentIndicatorRow(provider: provider, title: session.title, detail: detail, isWaiting: isWaiting)
    }

    private var provider: AIProviderConfiguration? {
        guard let id = (session.model ?? session.requestedModel)?.provider else { return nil }
        return AIService.shared.settings.providers.first { $0.id == id }
    }
}

/// One row of the card: a mark, a title, and a second line in the secondary style, with a dot that breathes as the indicator's does while it waits for the user.
private struct AgentIndicatorRow: View {
    var symbol: String?
    var provider: AIProviderConfiguration?
    let title: String
    let detail: String
    let isWaiting: Bool

    init(symbol: String, title: String, detail: String, isWaiting: Bool) {
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.isWaiting = isWaiting
    }

    init(provider: AIProviderConfiguration?, title: String, detail: String, isWaiting: Bool) {
        self.provider = provider
        self.title = title
        self.detail = detail
        self.isWaiting = isWaiting
    }

    var body: some View {
        HStack(spacing: 8) {
            Group {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 19)
                } else {
                    AgentProviderLogo(provider: provider)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(detail)
                    .font(.system(size: 11))
                    // A running time keeps its width as it counts.
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            if isWaiting {
                TimelineView(.animation(minimumInterval: 1 / 30)) { context in
                    Circle()
                        .fill(ArchColor.dashTint)
                        .overlay(Circle().fill(Color(nsColor: .secondaryLabelColor)).opacity(AgentWaitingBreath.level(at: context.date)))
                }
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: ArchRowSize.twoLine.height, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// How clear a dot that marks an agent waiting for the user is: from the dash's faint resting tint to the secondary label color and back, on a sine over 4.1 seconds, the breath of the agent's acting glow (`AgentActingGlow`). It is a state, so it breathes under Reduce Motion too.
enum AgentWaitingBreath {
    static let period: TimeInterval = 4.1

    /// 0 at the faint end, 1 at the clear end.
    static func level(at date: Date) -> Double {
        0.5 - 0.5 * cos(date.timeIntervalSinceReferenceDate * 2 * .pi / period)
    }
}

/// The indicator's surface on its way between the dot, the burst, and the card, read from its size as it animates rather than from where it is going: the content, which the surface clips, shows while the surface is larger than the dot, and the surface keeps the card's look until it is the dot again, so it never fades in place.
private struct AgentIndicatorGrowth: ViewModifier, Animatable {
    var width: CGFloat
    var height: CGFloat
    var radius: CGFloat
    let isCard: Bool
    /// Whether no agent acts, when the dot is invisible.
    let isIdle: Bool
    let breath: Double

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(width, AnimatablePair(height, radius)) }
        set {
            width = newValue.first
            height = newValue.second.first
            radius = newValue.second.second
        }
    }

    func body(content: Content) -> some View {
        let isDot = height <= AgentActivityIndicator.dotSize + 0.5
        content
            .opacity(isDot ? 0 : 1)
            .pageBarSurface(width: width, height: height, cornerRadius: radius, alignment: .topTrailing, isDash: isDot, isCard: isCard, dashEmphasis: breath)
            .opacity(isIdle && isDot ? 0 : 1)
    }
}

private struct AgentCardShowsRowsKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    /// Whether the card's title and rows are in the indicator's surface: always, but while the burst or Open Agent takes their place.
    var agentCardShowsRows: Bool {
        get { self[AgentCardShowsRowsKey.self] }
        set { self[AgentCardShowsRowsKey.self] = newValue }
    }
}

/// Shows the card's title and rows while they are in the surface (`agentCardShowsRows`), at once either way; the surface's clip uncovers and covers them as it grows and shrinks.
private struct AgentCardRowsVisibility: ViewModifier {
    @Environment(\.agentCardShowsRows) private var showsRows

    func body(content: Content) -> some View {
        content.animation(nil) { $0.opacity(showsRows ? 1 : 0) }
    }
}
