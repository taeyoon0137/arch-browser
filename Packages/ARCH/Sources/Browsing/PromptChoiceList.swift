// The choices of a prompt card, such as the accounts that hold a passkey for a site: one row each, a symbol or a round picture, a title, and an optional second line, together in one box in the sidebar's field fill, as one list, with no edge or lines between the rows, and the row under the pointer in the hover fill. A click on a row, or Space on it with full keyboard access, answers the prompt with that choice.
import Controls
import SwiftUI

/// The rows of a `PromptCard`'s choices.
struct PromptChoiceList: View {
    let choices: [PromptChoice]
    var focus: FocusState<PromptFocus?>.Binding
    let pick: (PromptChoice.ID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.archControlColors) private var colors

    var body: some View {
        VStack(spacing: 0) {
            ForEach(choices) { choice in
                PromptChoiceRow(choice: choice) { pick(choice.id) }
                    .focused(focus, equals: .button(choice.id))
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(colors.boxFill(in: colorScheme)))
    }
}

/// One choice: its symbol, its title, and its second line, highlighted under the pointer.
private struct PromptChoiceRow: View {
    let choice: PromptChoice
    let action: () -> Void
    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.archControlColors) private var colors

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if let image = choice.image {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 22, height: 22)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: choice.symbol)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                    }
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.title)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let detail = choice.detail {
                        Text(detail)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: choice.detail == nil ? 36 : 40, alignment: .leading)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isHovered ? colors.rowHoverFill(in: colorScheme) : .clear))
        }
        .buttonStyle(.archPlain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}
