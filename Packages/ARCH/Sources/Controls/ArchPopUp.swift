// Arch's pop-up button: a choice among options, drawn as a field (`archFieldChrome`) at a field's size with the chosen option and an up-and-down chevron, so a card's or sheet's choice matches its text fields in height, fill, corners, and focus ring. The menu it opens is the system's, with a checkmark beside the chosen option.
import SwiftUI

/// A pop-up button over `options`, writing the chosen one into `selection`.
///
/// It takes its focus from the caller, as `archField` does: the caller applies `.focused` and passes whether it holds the focus, and the pop-up draws the field's ring then.
public struct ArchPopUp<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    let size: ArchFieldSize
    let isFocused: Bool

    public init(_ title: String, selection: Binding<Value>, options: [(value: Value, label: String)], size: ArchFieldSize = .regular, isFocused: Bool = false) {
        self.title = title
        self._selection = selection
        self.options = options
        self.size = size
        self.isFocused = isFocused
    }

    public var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    Text(verbatim: option.label).tag(option.value)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: options.first { $0.value == selection }?.label ?? "")
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: size.fontSize - 3, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .font(.system(size: size.fontSize))
            .padding(.horizontal, size.horizontalPadding)
            .frame(maxWidth: .infinity, minHeight: size.height)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .archFieldChrome(size: size, isFocused: isFocused)
        .accessibilityLabel(title)
    }
}
