// An outside call's card (`arch-cli`, `arch-mcp`, or a plugin; any caller that is not an in-app session) shows on the tab or window it concerns, and in the agent panel while that shows the client (docs/agents.md, Approval interface).
// The browser draws it over the page area: on the page of the tab it names while a window shows that tab, else over the window the card opened in.
// It is the panel's own card, with the host's facts, the secret warning, the agent's words, and the same answers and pointer checks.
import AgentControl
import ARCHEngine
import SwiftUI

extension AgentService {
    /// The waiting cards of outside calls, oldest first: those whose owner is no in-app session, which a window's agent panel pins only while it shows the client.
    public var outsideCards: [AgentApproval] {
        approvals.pending.filter { isOutsideCall($0) }
    }

    /// Whether the card belongs to an outside call: an outside client's grant or a plugin's, not an in-app session, one an outside client started included.
    public func isOutsideCall(_ approval: AgentApproval) -> Bool {
        session(withID: approval.ownerID) == nil
    }
}

/// One outside call's card as the browser shows it over a page or a window.
public struct AgentOutsideCard: View {
    let approval: AgentApproval
    @ObservedObject var approvals: AgentApprovals
    let panel: AgentPanelModel
    let isOnPage: Bool
    let tabIcon: (UUID) -> AnyView?
    let engineIcon: (EngineKind) -> AnyView?
    let showTab: (UUID) -> Void

    /// The card's corner radius, which the browser's surface around it follows.
    public static let cornerRadius = AgentPanelMetrics.boxRadius

    /// `isOnPage`: the card stands on the page of the tab it names, which a hand-off card's headline then speaks of.
    public init(approval: AgentApproval, service: AgentService, isOnPage: Bool, tabIcon: @escaping (UUID) -> AnyView?, engineIcon: @escaping (EngineKind) -> AnyView?, showTab: @escaping (UUID) -> Void) {
        self.approval = approval
        approvals = service.approvals
        panel = service.panel
        self.isOnPage = isOnPage
        self.tabIcon = tabIcon
        self.engineIcon = engineIcon
        self.showTab = showTab
    }

    public var body: some View {
        // A question card over a window may take the keyboard focus as it appears; a card on a page leaves the focus in the page, where the user acts.
        AgentApprovalCard(approval: approval, approvals: approvals, tab: { [panel] in panel.tab($0) }, tabIcon: tabIcon, engineIcon: engineIcon, mayTakeFocus: !isOnPage, isOnPage: isOnPage) {
            if let tabID = approval.tabID { showTab(tabID) }
        }
    }
}
