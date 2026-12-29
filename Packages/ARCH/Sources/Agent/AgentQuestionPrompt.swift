// A question the agent asks in its own session shows inside the message box, over the field that answers it, or on a card above a message being written (docs/agents.md, Approval interface).
import AgentControl
import Controls
import SwiftUI

/// What the agent asks, after a secret warning when one applies.
struct AgentQuestionWords: View {
    let approval: AgentApproval
    let mode: AgentAccessLevel?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if approval.namesSecret, mode.map(AgentPolicy.showsSecretWarning(in:)) ?? true {
                Text(AgentCardText.policy(AgentPolicy.secretWarning))
                    .font(.system(size: AgentPanelMetrics.bodySize, weight: .semibold))
                    .foregroundStyle(ArchColor.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let says = approval.agentSays?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            Text(says.isEmpty ? approval.shownAction : says)
                .font(.system(size: AgentPanelMetrics.titleSize, weight: .semibold))
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The question and the offered answers at the top of the message box. The box's field keeps the keyboard: in an empty field ↑ and ↓ pick an answer and Return sends it, and anything typed is an answer of the user's own. A long question scrolls within `maxHeight`, so the field and its buttons stay in view.
struct AgentQuestionPrompt: View {
    let approval: AgentApproval
    let choices: [String]
    let mode: AgentAccessLevel?
    let maxHeight: CGFloat
    let picked: Int?
    let choose: (String) -> Void
    /// The content's place in the scroll view and the view's height, which tell whether anything is hidden past an end.
    @State private var content = CGRect.zero
    @State private var visibleHeight: CGFloat = 0

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    AgentQuestionWords(approval: approval, mode: mode)
                        .padding(.horizontal, 12)
                        .accessibilityAddTraits(.isHeader)
                    if !choices.isEmpty { AgentAnswerRows(choices: choices, picked: picked, textOutset: 2, choose: choose).padding(.horizontal, 4) }
                }
                .padding(.top, 12)
                .padding(.bottom, choices.isEmpty ? 0 : 2)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.scrollSpace)) } action: { content = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .coordinateSpace(name: Self.scrollSpace)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visibleHeight = $0 }
            // A long question fades out only at an end that hides more of it.
            .mask {
                VStack(spacing: 0) {
                    fade(hidden: -content.minY, from: .bottom, to: .top)
                    Color.black
                    fade(hidden: content.maxY - visibleHeight, from: .top, to: .bottom)
                }
            }
            .onChange(of: picked) { if let picked { proxy.scrollTo(picked) } }
        }
        // The question's own height up to the cap, known in the first layout, so the box grows to it in one motion.
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
    }

    private static let scrollSpace = "agent-question"
    private static let fadeLength: CGFloat = 20

    private func fade(hidden: CGFloat, from start: UnitPoint, to end: UnitPoint) -> some View {
        LinearGradient(colors: [.black, .black.opacity(1 - Double(min(1, max(0, hidden / Self.fadeLength))))], startPoint: start, endPoint: end)
            .frame(height: Self.fadeLength)
    }
}

/// The offered answers as filled rows, each with its shortcut, which works from any field of the window.
struct AgentAnswerRows: View {
    let choices: [String]
    let picked: Int?
    /// How far the text moves toward the row's edges, to line up with the text around the rows.
    var textOutset: CGFloat = 0
    let choose: (String) -> Void
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(choices.enumerated()), id: \.offset) { index, choice in
                row(index, choice)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localized("Offered answers"))
    }

    @ViewBuilder private func row(_ index: Int, _ choice: String) -> some View {
        let button = Button { choose(choice) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(choice)
                    .font(.callout)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if index < 9 {
                    Text(verbatim: "\u{2325}\u{2318}\(index + 1)")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 7)
            .padding(.horizontal, -textOutset)
        }
        .buttonStyle(.archRow(.compact, isSelected: picked == index))
        .background(colors.fieldFill(in: colorScheme), in: RoundedRectangle(cornerRadius: ArchRowSize.cornerRadius, style: .continuous))
        .id(index)
        .accessibilityLabel(choice)
        .accessibilityHint(localized("Answers the question"))
        if index < 9 {
            button.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.option, .command])
        } else {
            button
        }
    }
}
