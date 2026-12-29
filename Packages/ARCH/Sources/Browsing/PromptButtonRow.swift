// A prompt card's buttons: Arch's text buttons (`ArchButtonStyle`) at the trailing end, the default one last, with a button that does not answer the question apart at the leading edge, or stacked across the card's width with the default one on top when they do not fit on a line and always in a compact card. While the card has the window's focus, the default button is the prominent one and takes Return, and the cancel button takes Escape; the others are secondary. A destructive button has the destructive look and takes no key. A button that grants something stays dimmed until the card arms, and until then the cancel button takes no Escape (`PromptKeys.escapeWaits`).
import Controls
import SwiftUI

/// A `PromptCard`'s buttons.
struct PromptButtonRow: View {
    let buttons: [PromptButton]
    /// The button Return presses (`PromptKeys.returnButton`).
    let defaultID: PromptButton.ID?
    /// The button Escape presses (`PromptKeys.escapeButton`).
    let cancelID: PromptButton.ID?
    /// Whether the card has the window's focus, which binds the keys.
    let isActive: Bool
    let isArmed: Bool
    /// What the card's fields hold, which a button that needs a field's text waits for.
    var fieldValues: [String: String] = [:]
    let layout: PromptLayout
    var focus: FocusState<PromptFocus?>.Binding
    let answer: (PromptButton.ID) -> Void

    var body: some View {
        if layout == .compact {
            stacked
        } else {
            ViewThatFits(in: .horizontal) {
                row
                stacked
            }
        }
    }

    private var row: some View {
        HStack(spacing: 8) {
            // Without a fill at rest, its text lines up with the card's content.
            ForEach(buttons.filter(\.isAlternative)) { button($0, fillsWidth: false).padding(.leading, -ArchButtonSize.regular.horizontalPadding) }
            Spacer(minLength: buttons.contains(where: \.isAlternative) ? 16 : 0)
            ForEach(buttons.filter { !$0.isAlternative }) { button($0, fillsWidth: false) }
        }
    }

    private var stacked: some View {
        VStack(spacing: 8) {
            ForEach(buttons.reversed()) { button($0, fillsWidth: true) }
        }
    }

    private func button(_ button: PromptButton, fillsWidth: Bool) -> some View {
        // The default answer keeps its look on a card without the focus; only its key waits for the focus.
        let isDefault = button.id == defaultID
        let isCancel = isActive && button.id == cancelID && button.id != defaultID && !PromptKeys.escapeWaits(for: buttons, isArmed: isArmed)
        let shortcut: KeyboardShortcut? = isActive && isDefault ? .defaultAction : isCancel ? .cancelAction : nil
        return Button(role: button.isDestructive ? .destructive : nil) {
            answer(button.id)
        } label: {
            Text(button.title)
                .frame(minWidth: 56, maxWidth: fillsWidth ? .infinity : nil)
        }
        .buttonStyle(.arch(role(of: button, isDefault: isDefault), fillsWidth: fillsWidth))
        .keyboardShortcut(shortcut)
        .disabled((button.needsArming && !isArmed) || PromptKeys.lacksRequiredText(button, fieldValues: fieldValues))
        .focused(focus, equals: .button(button.id))
    }

    /// The default answer leads, the other answers follow it, and a button that does not answer the question is quiet.
    private func role(of button: PromptButton, isDefault: Bool) -> ArchButtonRole {
        if button.isDestructive { return .destructive }
        if isDefault { return .prominent }
        return button.isAlternative ? .quiet : .secondary
    }
}
