import Agent
import Controls
import SwiftUI

/// Names every agent using this pane and keeps its stop and revoke actions beside the mandatory glow.
struct AgentActingOverlay: View {
    let agents: AgentService
    @ObservedObject private var acting: AgentActingState
    @EnvironmentObject private var windowModel: BrowserWindowModel
    let tabID: UUID
    let cornerRadius: CGFloat
    let isSplit: Bool
    /// Whether the agents indicator sits over this pane's top trailing corner, which the banner keeps clear of.
    let hasAgentIndicator: Bool
    /// Whether the pane shows the tab's page, over which the agent's cursor shows, and not a placeholder for a page another window shows.
    let showsPage: Bool
    /// The page's zoom factor now, which places the agent's cursor (`AgentActingCursor`).
    let zoomFactor: () -> Double

    init(agents: AgentService, tabID: UUID, cornerRadius: CGFloat, isSplit: Bool, hasAgentIndicator: Bool, showsPage: Bool = true, zoomFactor: @escaping () -> Double = { 1 }) {
        self.agents = agents
        acting = agents.acting
        self.tabID = tabID
        self.cornerRadius = cornerRadius
        self.isSplit = isSplit
        self.hasAgentIndicator = hasAgentIndicator
        self.showsPage = showsPage
        self.zoomFactor = zoomFactor
    }

    var body: some View {
        GeometryReader { proxy in
            let isNarrow = proxy.size.width < 180
            AgentActingGlow(acting: acting, tabID: tabID, cornerRadius: cornerRadius, depth: 6, zoomFactor: zoomFactor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                // The agent's cursor lies over the page and under the banner, inside the pane's frame.
                .overlay {
                    if showsPage {
                        AgentActingCursor(acting: acting, tabID: tabID, zoomFactor: zoomFactor)
                            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                    }
                }
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(acting.actors(on: tabID)) { actor in
                            controls(for: actor, isNarrow: isNarrow)
                        }
                    }
                    // A narrow split pane puts the capsule below its close control, and a narrow pane under the agents indicator below the indicator; a wider pane under the indicator keeps the indicator's reach and the Google account bar's 8 points clear at the trailing edge, so that its buttons never sit under the indicator.
                    .padding(.top, hasAgentIndicator && isNarrow ? AgentActivityIndicator.reach + 8 : isSplit && isNarrow ? 34 : 12)
                    .padding(.leading, isNarrow ? 6 : (isSplit ? 32 : 12))
                    .padding(.trailing, isNarrow ? 6 : hasAgentIndicator ? AgentActivityIndicator.reach + 8 : 12)
                    // The banner's bottom edge in the pane, below which the tab's prompt card hangs, so that the card never covers the banner nor the banner the card (`PromptLayout.cardTop(belowClearance:)`).
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { reportBottom($0) }
                    // The controls appear at once even inside a parent's animated transition, while the glow grows in and draws back on its own.
                    .transaction { $0.animation = nil }
                }
        }
        .onChange(of: acting.actors(on: tabID).isEmpty) { _, isEmpty in if isEmpty { reportBottom(0) } }
        .onDisappear { windowModel.paneTopClearances.setBottom(0, for: tabID) }
    }

    /// Reports the banner's bottom edge, the height of the padded stack from the pane's top, or none while no agent uses the tab and the stack holds only its padding.
    private func reportBottom(_ bottom: CGFloat) {
        windowModel.paneTopClearances.setBottom(acting.actors(on: tabID).isEmpty ? 0 : bottom, for: tabID)
    }

    private func controls(for actor: AgentActingState.Actor, isNarrow: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                label(for: actor)
                    .fixedSize()
                actions(for: actor)
            }
            VStack(alignment: .leading, spacing: 6) {
                label(for: actor)
                actions(for: actor)
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(.primary)
        .padding(.horizontal, isNarrow ? 6 : 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
        .archShadow(.soft)
        .accessibilityElement(children: .contain)
    }

    private func label(for actor: AgentActingState.Actor) -> some View {
        Text(localized("\(actor.name) is using this tab"))
            .font(.system(size: 14))
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .help(localized("\(actor.name) is using this tab"))
    }

    private func actions(for actor: AgentActingState.Actor) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                Button(localized("Stop")) { agents.stopActing(ownerID: actor.id, tabID: tabID) }
                Button(localized("Revoke Access")) { agents.revokeActingAccess(ownerID: actor.id, tabID: tabID) }
            }
            .fixedSize()
            HStack(spacing: 4) { compactActions(for: actor) }
                .fixedSize()
            VStack(spacing: 4) { compactActions(for: actor) }
                .fixedSize()
        }
        .buttonStyle(.arch(.secondary, size: .small))
    }

    @ViewBuilder private func compactActions(for actor: AgentActingState.Actor) -> some View {
        Button { agents.stopActing(ownerID: actor.id, tabID: tabID) } label: {
            Image(systemName: "stop.fill").frame(width: 24, height: 24)
        }
        .help(localized("Stop"))
        .accessibilityLabel(localized("Stop"))
        Button { agents.revokeActingAccess(ownerID: actor.id, tabID: tabID) } label: {
            Image(systemName: "hand.raised.slash").frame(width: 24, height: 24)
        }
        .help(localized("Revoke Access"))
        .accessibilityLabel(localized("Revoke Access"))
    }
}
