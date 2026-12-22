// Arch's text field: one fill, corner, padding, height, font, focus ring, and disabled look for every text input. `archField` draws a SwiftUI `TextField` or `SecureField` that tracks its own focus; `archFieldChrome` draws the same look around an input that is drawn another way, such as a text view, the address pill, or the agent composer, which keep their own size.
import SwiftUI

/// The sizes of a field. Every text input takes one of them.
///
/// | Size | Height | Text | Corners | Inset |
/// | --- | --- | --- | --- | --- |
/// | `small` | 22 | 13 pt | 6 | 6 |
/// | `regular` | 28 | 13 pt | 8 | 8 |
/// | `row` | 28 | 14 pt | 8 | 8 |
/// | `large` | 36 | 14 pt | 13 | 10 |
///
/// `small` renames in a 22-point header, such as a Space's name; `regular` is for cards, forms, sheets, and editors; `row` renames in a sidebar row, at the row's 14-point text; `large` is the sidebar's and the panels' search fields and the address pill.
public enum ArchFieldSize: Equatable {
    case small
    case regular
    case row
    case large

    public var height: CGFloat {
        switch self {
        case .small: 22
        case .regular, .row: 28
        case .large: 36
        }
    }

    public var fontSize: CGFloat {
        switch self {
        case .small, .regular: 13
        case .row, .large: 14
        }
    }

    public var cornerRadius: CGFloat {
        switch self {
        case .small: 6
        case .regular, .row: 8
        case .large: 13
        }
    }

    public var horizontalPadding: CGFloat {
        switch self {
        case .small: 6
        case .regular, .row: 8
        case .large: 10
        }
    }
}

/// Draws the field's fill, edge, and ring.
public struct ArchFieldChrome: ViewModifier {
    let cornerRadius: CGFloat
    let isFocused: Bool
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var isEnabled

    public init(cornerRadius: CGFloat, isFocused: Bool) {
        self.cornerRadius = cornerRadius
        self.isFocused = isFocused
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            // The field draws its own ring, so the system's ring does not draw a second one.
            .focusEffectDisabled()
            .background(shape.fill(colors.fieldFill(in: colorScheme)))
            .overlay {
                ZStack {
                    if let edge = ArchControlColors.edge(contrast: contrast) {
                        shape.strokeBorder(edge, lineWidth: 1)
                    }
                    // The caret and fill show a focused field; the ring marks it only under full keyboard access, as on buttons.
                    if isFocused && NSApp.isFullKeyboardAccessEnabled {
                        // The ring sits just outside the field, as the system's focus ring does.
                        shape.inset(by: -2).strokeBorder(ArchControlColors.ring.opacity(0.75), lineWidth: 2.5)
                    }
                }
                .allowsHitTesting(false)
            }
            .opacity(isEnabled ? 1 : 0.5)
    }
}

public extension View {
    /// Draws a plain `TextField` or `SecureField` that tracks its own focus with `@FocusState` as Arch's field at `size`. `isInline` reaches the field past its text by the inset, for a rename in place, so the text does not move when editing starts; `weight` matches the text it renames. A field with `axis: .vertical` grows past the height with its lines.
    func archField(_ size: ArchFieldSize = .regular, isFocused: Bool, isInline: Bool = false, weight: Font.Weight = .regular) -> some View {
        textFieldStyle(.plain)
            .font(.system(size: size.fontSize, weight: weight))
            .padding(.horizontal, size.horizontalPadding)
            .padding(.vertical, size == .small ? 2 : 5)
            .frame(minHeight: size.height)
            .archFieldChrome(size: size, isFocused: isFocused)
            .padding(.horizontal, isInline ? -size.horizontalPadding : 0)
    }

    /// Draws Arch's field look around an input that is drawn another way, at a field size's corners.
    func archFieldChrome(size: ArchFieldSize = .regular, isFocused: Bool) -> some View {
        modifier(ArchFieldChrome(cornerRadius: size.cornerRadius, isFocused: isFocused))
    }

    /// Draws Arch's field look around an input that keeps its own size and corners, as the address pill and the agent composer do.
    func archFieldChrome(cornerRadius: CGFloat, isFocused: Bool) -> some View {
        modifier(ArchFieldChrome(cornerRadius: cornerRadius, isFocused: isFocused))
    }
}

/// A search field: the magnifying glass in the icon column of the rows below it, then the text, at the large size. Escape gives up the focus. The library's history and the agent panel's earlier tasks use it, as the sidebar's rows do.
public struct ArchSearchField: View {
    let placeholder: String
    @Binding var text: String
    let isFocused: FocusState<Bool>.Binding

    public init(_ placeholder: String, text: Binding<String>, isFocused: FocusState<Bool>.Binding) {
        self.placeholder = placeholder
        _text = text
        self.isFocused = isFocused
    }

    public var body: some View {
        let size = ArchFieldSize.large
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 18)
                .accessibilityHidden(true)
            // A form would draw the title beside the text and push the text to the trailing edge, so the prompt says the title, which stays out of sight.
            TextField(placeholder, text: $text, prompt: Text(placeholder))
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .focused(isFocused)
                .textFieldStyle(.plain)
                .font(.system(size: size.fontSize))
                .onExitCommand { isFocused.wrappedValue = false }
        }
        .padding(.horizontal, size.horizontalPadding)
        .frame(height: size.height)
        .archFieldChrome(size: size, isFocused: isFocused.wrappedValue)
    }
}
