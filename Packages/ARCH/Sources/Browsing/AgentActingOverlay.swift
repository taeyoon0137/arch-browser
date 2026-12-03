import Agent
import Controls
import SwiftUI

/// Names every agent using this pane and keeps its stop and revoke actions beside the mandatory glow.
struct AgentActingOverlay: View {
    let agents: AgentService
    @ObservedObject private var acting: AgentActingState
    let tabID: UUID
    let cornerRadius: CGFloat
    let isSplit: Bool

    init(agents: AgentService, tabID: UUID, cornerRadius: CGFloat, isSplit: Bool) {
        self.agents = agents
        acting = agents.acting
        self.tabID = tabID
        self.cornerRadius = cornerRadius
        self.isSplit = isSplit
    }

    var body: some View {
        GeometryReader { proxy in
            let isNarrow = proxy.size.width < 180
            AgentActingGlow(acting: acting, tabID: tabID, cornerRadius: cornerRadius, depth: 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(acting.actors(on: tabID)) { actor in
                            controls(for: actor, isNarrow: isNarrow)
                        }
                    }
                    // A narrow split pane puts the capsule below its close control.
                    .padding(.top, isSplit && isNarrow ? 34 : 12)
                    .padding(.leading, isNarrow ? 6 : (isSplit ? 32 : 12))
                    .padding(.trailing, isNarrow ? 6 : 12)
                }
        }
        // The controls appear at once even inside a parent's animated transition.
        .transaction { $0.animation = nil }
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
        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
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
