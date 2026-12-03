// A prompt card's fields: Arch's text fields (`archField`) and pop-up buttons (`ArchPopUp`), each with its label above it where the field asks for one, a secure field for a password, which turns on secure input while the user types, and the content types that let password managers recognize a login. Return in a field presses the card's default button.
import AppKit
import Controls
import SwiftUI

/// What has the keyboard focus inside a card: the card itself, one of its fields, or, with full keyboard access, one of its buttons.
enum PromptFocus: Hashable {
    case card
    case field(String)
    case button(String)
}

/// The text fields of a `PromptCard`, which write into `values` by field ID and submit on Return.
struct PromptFieldStack: View {
    let fields: [PromptField]
    @Binding var values: [String: String]
    var focus: FocusState<PromptFocus?>.Binding
    let onSubmit: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            ForEach(fields) { field in
                VStack(alignment: .leading, spacing: 4) {
                    if field.showsLabel {
                        Text(field.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    input(for: field)
                        .controlSize(.large)
                        .textContentType(contentType(of: field))
                        .focused(focus, equals: .field(field.id))
                        .onSubmit(onSubmit)
                        .accessibilityLabel(field.label)
                }
            }
        }
    }

    @ViewBuilder private func input(for field: PromptField) -> some View {
        let text = Binding(get: { values[field.id] ?? "" }, set: { values[field.id] = $0 })
        switch field.kind {
        case .password, .pin:
            SecureField(field.label, text: text)
                .archField(isFocused: focus.wrappedValue == .field(field.id))
        case let .choice(options):
            // The value is the chosen option's index; options of the same name stay apart.
            ArchPopUp(field.label,
                      selection: Binding(get: { Int(values[field.id] ?? "") ?? 0 }, set: { values[field.id] = String($0) }),
                      options: options.enumerated().map { (value: $0.offset, label: $0.element) },
                      isFocused: focus.wrappedValue == .field(field.id))
        case .text, .userName:
            TextField(field.label, text: text)
                .archField(isFocused: focus.wrappedValue == .field(field.id))
        }
    }

    private func contentType(of field: PromptField) -> NSTextContentType? {
        switch field.kind {
        case .userName: .username
        case .password: .password
        case .text, .choice, .pin: nil
        }
    }
}
