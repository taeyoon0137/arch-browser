// The size of a prompt card in its pane, where it hangs below a banner over the pane, and the compact layout of a narrow card, which drops the glyph tile, tightens the spacing, and stacks its buttons.
import Combine
import CoreGraphics
import Foundation

/// A prompt card's layout, regular or compact, and its size in a pane.
enum PromptLayout: Equatable {
    case regular, compact

    static let preferredWidth: CGFloat = 420
    /// A narrower card uses the compact layout.
    static let compactBelow: CGFloat = 320

    /// 420 points, or the pane's width less 12 points a side; in a pane so narrow that leaves less than 200, the pane's width less 4 points a side.
    static func cardWidth(inPaneWidth paneWidth: CGFloat) -> CGFloat {
        let inset = paneWidth - 24
        return inset < 200 ? max(paneWidth - 8, 0) : min(preferredWidth, inset)
    }

    /// How far the card moves from the pane's center: toward the trailing edge only as far as `leadingClearance` needs, or, `atTrailingEdge`, to 12 points from the trailing edge, as far as the pane leaves room for.
    static func cardOffset(inPaneWidth paneWidth: CGFloat, cardWidth: CGFloat, leadingClearance: CGFloat, atTrailingEdge: Bool) -> CGFloat {
        let room = (paneWidth - cardWidth) / 2
        let cleared = max(0, leadingClearance - room)
        return atTrailingEdge ? max(cleared, room - 12) : cleared
    }

    /// The pane's height less 16 points; a taller card scrolls between its identity row and its buttons.
    static func maximumHeight(inPaneHeight paneHeight: CGFloat) -> CGFloat {
        max(paneHeight - 16, 0)
    }

    /// A card's height: its own, measured without a limit, up to `maximum`, past which its content scrolls. The card's surface takes this height, so it never reaches below the card's last row.
    static func cardHeight(ideal: CGFloat, maximum: CGFloat) -> CGFloat {
        max(0, min(ideal, maximum))
    }

    static func layout(forCardWidth width: CGFloat) -> PromptLayout {
        width < compactBelow ? .compact : .regular
    }

    /// A regular spacing as this layout uses it.
    func spacing(_ regular: CGFloat) -> CGFloat {
        self == .compact ? regular * 0.75 : regular
    }

    /// The room between a banner over the pane's top and a card below it.
    static let clearanceGap: CGFloat = 8

    /// How far below the pane's top a card hangs: from the top, or, under a banner whose bottom edge is `clearance` points below the pane's top, as the tab-in-use banner of an agent acting in the tab, `clearanceGap` below it, so that the two never overlap.
    static func cardTop(belowClearance clearance: CGFloat) -> CGFloat {
        clearance > 0 ? clearance + clearanceGap : 0
    }

    /// How far below the pane's top a card hangs when a control sits over the pane's top trailing corner, reaching `cornerReach` points from the pane's top and trailing edges, as the agents indicator does, or 0 without one: a card whose trailing edge comes within that reach of the pane's trailing edge (`trailingGap`) hangs `clearanceGap` below the control as it does below a banner, so that the control neither covers the card nor takes its clicks.
    static func cardTop(belowClearance clearance: CGFloat, cornerReach: CGFloat, trailingGap: CGFloat) -> CGFloat {
        cardTop(belowClearance: cornerReach > 0 && trailingGap < cornerReach ? max(clearance, cornerReach) : clearance)
    }

    /// The tallest a card can be in a pane of `paneHeight` when it hangs `top` points below the pane's top.
    static func maximumHeight(inPaneHeight paneHeight: CGFloat, top: CGFloat) -> CGFloat {
        maximumHeight(inPaneHeight: paneHeight - top)
    }
}

/// The room at the top of each tab's pane that a banner over the page keeps, by the tab's ID: the bottom edge of the tab-in-use banner, which `AgentActingOverlay` reports and below which `PanePromptLayer` hangs the tab's card.
@MainActor final class PaneTopClearances: ObservableObject {
    @Published private(set) var bottoms: [UUID: CGFloat] = [:]

    /// The banner's bottom edge in the tab's pane, or 0 once the tab shows no banner.
    func setBottom(_ bottom: CGFloat, for tabID: UUID) {
        let value: CGFloat? = bottom > 0 ? bottom.rounded(.up) : nil
        guard bottoms[tabID] != value else { return }
        bottoms[tabID] = value
    }

    func bottom(for tabID: UUID) -> CGFloat {
        bottoms[tabID] ?? 0
    }
}
