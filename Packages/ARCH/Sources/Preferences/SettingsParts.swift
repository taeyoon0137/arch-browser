// Parts that every Settings pane shares, after the onboarding window's way of speaking: a short intro with a bold title and one plain sentence above the pane's main rows, and an Advanced section that keeps rare options folded at the pane's foot.
import Controls
import SwiftUI

/// A pane's intro, as the first section's header of its grouped form: the pane's symbol, its title in bold, and one sentence on what the pane is for.
struct SettingsIntro: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .archBox(cornerRadius: 10)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textCase(nil)
        .padding(.bottom, 6)
    }
}

/// The pane's last section, folded until the user opens it: options most people never change, timeouts, diagnostics, and file locations.
struct AdvancedSection<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var isExpanded = false

    var body: some View {
        Section {
            DisclosureGroup(localized("Advanced"), isExpanded: $isExpanded) {
                content()
            }
        }
    }
}
