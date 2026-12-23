// An outside call's cards (`arch-cli`, `arch-mcp`, a plugin, or another caller that is not an in-app session) show over the page area of the window they concern, at its top trailing corner, and in the agent panel while it shows the client, where this window then leaves it (docs/agents.md, Approval interface).
// A card that names a tab this window shows stands on that page; a card that names no tab, or a tab no window shows, stands over the window it opened in (`BrowserSession.outsideCardWindow`).
// One card shows at a time, the oldest; the next follows once it ends. The card leaves the page working, so the user acts in the page with the card in view.
import Agent
import SwiftUI

struct AgentOutsideCardLayer: View {
    @ObservedObject var agents: AgentService
    /// Observed so that a card shows as it opens and leaves as it ends.
    @ObservedObject var approvals: AgentApprovals
    @ObservedObject var session: BrowserSession
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The tabs whose pages this window's page area shows.
    let paneTabIDs: [UUID]
    /// Reports whether a card shows, so that the page area hides the agents indicator under it.
    let shownDidChange: (Bool) -> Void

    init(agents: AgentService, session: BrowserSession, paneTabIDs: [UUID], shownDidChange: @escaping (Bool) -> Void) {
        self.agents = agents
        approvals = agents.approvals
        self.session = session
        self.paneTabIDs = paneTabIDs
        self.shownDidChange = shownDidChange
    }

    var body: some View {
        // A window whose agent panel shows the client pins the client's card there instead. Page fullscreen hides the panel, so the card stays here.
        let cards = agents.outsideCards.filter { windowModel.isPageFullscreen || windowModel.agentPanel != .client($0.ownerID) }
        let shown = Self.shownCard(in: cards, paneTabIDs: paneTabIDs,
                                   isShownElsewhere: { id in session.allTabs.first { $0.id == id }.flatMap(session.window(showing:)) != nil },
                                   isCardWindow: session.outsideCardWindow === windowModel)
        GeometryReader { proxy in
            if let card = shown {
                // The surface hugs the card: the card takes its own height, up to the room the pane leaves below the 12-point inset, where its content scrolls.
                HuggingHeight(maximum: PromptLayout.maximumHeight(inPaneHeight: proxy.size.height - 8)) {
                    AgentOutsideCard(approval: card, service: agents, isOnPage: card.tabID.map(paneTabIDs.contains) ?? false,
                                     tabIcon: { [session] id in session.allTabs.first { $0.id == id }.map { AnyView(TabIconView(tab: $0)) } }, engineIcon: { AnyView(EngineLogo.mark($0)) },
                                     showTab: { [windowModel] in windowModel.showAgentTab($0) })
                        .frame(width: PromptLayout.cardWidth(inPaneWidth: proxy.size.width))
                }
                .modifier(PromptSurface(shape: RoundedRectangle(cornerRadius: AgentOutsideCard.cornerRadius, style: .continuous)))
                .padding(12)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topTrailing)
                .id(card.id)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -8)))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: shown?.id)
        .onChange(of: shown != nil, initial: true) { _, isShown in shownDidChange(isShown) }
        .onDisappear { shownDidChange(false) }
    }

    /// The card this window shows: the oldest outside card that names a tab of its page area, else, in the card window, the oldest that names no tab or a tab no window shows.
    static func shownCard(in cards: [AgentApproval], paneTabIDs: [UUID], isShownElsewhere: (UUID) -> Bool, isCardWindow: Bool) -> AgentApproval? {
        if let onPage = cards.first(where: { $0.tabID.map(paneTabIDs.contains) ?? false }) { return onPage }
        guard isCardWindow else { return nil }
        return cards.first { card in card.tabID.map { !isShownElsewhere($0) } ?? true }
    }
}

/// Sizes its one view to the height the view asks for with no height given, at most `maximum` (`PromptLayout.cardHeight(ideal:maximum:)`), and to the width it takes, so that a surface around it covers the card alone and the page around it keeps its clicks.
private struct HuggingHeight: Layout {
    var maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let ideal = content.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: ideal.width, height: PromptLayout.cardHeight(ideal: ideal.height, maximum: maximum))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
