// Parts that every Settings page shares (`docs/plan.md`, Settings window): the page's one title with an optional sentence, a grouped form that fills the page card, a disclosure named for what it holds that a search result unfolds, a row that opens a detail screen, and the anchor a search result scrolls to and outlines.
import Controls
import SwiftUI

/// A page or detail screen in the window's page card: Back to the screen before it on a detail screen, the title once with an optional action at its trailing edge, an optional sentence, then its groups in a grouped form. The form fills the card, so its scroll bar runs along the card's edge. The form scrolls to the row a search result points at.
struct SettingsPage<Content: View, Accessory: View>: View {
    let title: String
    var message: String?
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let content: () -> Content
    @EnvironmentObject private var model: SettingsModel

    init(title: String, message: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.message = message
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                // The page's header stands above the groups on the card, not inside a group's box.
                Section {} header: { header }
                content()
            }
            .settingsForm()
            // The card's own fill shows behind the groups.
            .scrollContentBackground(.hidden)
            // The form keeps its own margins: an inset added around its content leaves part of each button and disclosure row unclickable.
            .onAppear { scroll(proxy, to: model.revealed) }
            .onChange(of: model.revealed) { _, anchor in scroll(proxy, to: anchor) }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !model.path.isEmpty {
                SettingsBackButton()
                    .padding(.bottom, 8)
            }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                accessory()
            }
            if let message {
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textCase(nil)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private func scroll(_ proxy: ScrollViewProxy, to anchor: String?) {
        guard let anchor else { return }
        // The disclosures a result unfolds lay out on this pass, so the scroll waits for the next, and tries once more for rows that appear later, as another Persona's.
        DispatchQueue.main.async { withAnimation { proxy.scrollTo(anchor, anchor: .center) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation { proxy.scrollTo(anchor, anchor: .center) } }
    }
}

extension SettingsPage where Accessory == EmptyView {
    init(title: String, message: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, message: message, accessory: { EmptyView() }, content: content)
    }
}

/// Back to the screen before a detail screen, above the detail screen's title. It shows that screen's name alone after the chevron and says "Back to" it to VoiceOver. The link button keeps its focus ring and behavior, and its label and chevron take the secondary label color, so the way back recedes behind the title instead of reading as an action in the accent color.
struct SettingsBackButton: View {
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        let parent = model.path.count > 1 ? model.path[model.path.count - 2].title : model.section.title
        Button {
            model.back()
        } label: {
            Label(parent, systemImage: "chevron.left")
                // A concrete color rather than `.secondary`, which would derive from the link's accent foreground.
                .foregroundStyle(ArchColor.secondaryLabel)
        }
        .buttonStyle(.arch(.link))
        .accessibilityLabel(localized("Back to \(parent)"))
    }
}

/// A group of rows under a heading, with an optional footer sentence; the page's other groups follow it.
struct SettingsGroup<Content: View>: View {
    let title: String?
    let anchor: String?
    var footer: String?
    @ViewBuilder let content: () -> Content

    init(_ title: String? = nil, anchor: String? = nil, footer: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.anchor = anchor
        self.footer = footer
        self.content = content
    }

    var body: some View {
        Section {
            content()
        } header: {
            if let title {
                // The primary color, as a form would otherwise dim the heading of the group right below the page's title.
                let heading = Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary).textCase(nil)
                if let anchor { heading.settingsAnchor(anchor) } else { heading }
            }
        } footer: {
            if let footer { formFootnote(footer) }
        }
    }
}

/// Rows folded under a title that says what they are, such as "Task Waiting Times". It stays as the user leaves it while the window lives, and a search result that points inside opens it.
struct SettingsDisclosure<Content: View>: View {
    /// Unique in the window; search entries name it in `disclosures`.
    let id: String
    let title: String
    @ViewBuilder let content: () -> Content
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        DisclosureGroup(title, isExpanded: Binding(get: { model.isExpanded(id) }, set: { model.setExpanded(id, $0) })) {
            content()
        }
        .settingsAnchor(id)
    }
}

/// A disclosure in a Settings form. Its header is one row-wide button, at least 28 points high, with a chevron that turns as it opens, so a click anywhere on the row unfolds it. The folded rows sit under it, past the chevron, with room between them.
struct SettingsDisclosureStyle: DisclosureGroupStyle {
    /// The chevron's width and the gap after it, which the folded rows are indented by.
    private static let chevronWidth: CGFloat = 12
    private static let chevronGap: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: Self.chevronGap) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .frame(width: Self.chevronWidth)
                        .accessibilityHidden(true)
                    configuration.label
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 28)
                // The whole row takes the click, not only the title's width.
                .contentShape(Rectangle())
            }
            .buttonStyle(.archPlain)
            .accessibilityValue(configuration.isExpanded ? localized("Expanded") : localized("Collapsed"))
            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    configuration.content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Self.chevronWidth + Self.chevronGap)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }
        }
    }
}

/// A row that opens a detail screen: its label, an optional explanation, an optional current value, and a chevron.
struct SettingsNavigationRow: View {
    let title: String
    var detail: String?
    var value: String?
    let route: SettingsRoute
    @EnvironmentObject private var model: SettingsModel

    var body: some View {
        Button { model.push(route) } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).foregroundStyle(.primary)
                    if let detail {
                        Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if let value {
                    Text(value).foregroundStyle(.secondary).lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            // The whole row takes the click, not only the width its label needs.
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.archPlain)
        .accessibilityLabel(title)
    }
}

extension View {
    /// The look of every form in Settings and its sheets: grouped, with Arch's small secondary button for a button that sets no style of its own in place of the system's bordered one, Arch's light line between rows, and Arch's disclosure rows (`SettingsDisclosureStyle`).
    func settingsForm() -> some View {
        formStyle(.grouped)
            .buttonStyle(.arch(.secondary, size: .small))
            .disclosureGroupStyle(SettingsDisclosureStyle())
            .listRowSeparatorTint(ArchColor.divider)
    }

    /// The buttons under a sheet's form: Arch's regular secondary button for each that sets no style of its own. The default action sets `.arch(.prominent)` and a removal `.arch(.destructive)`.
    func settingsSheetButtons() -> some View {
        buttonStyle(.arch(.secondary))
    }

    /// Marks a row a search result can point at: the page scrolls to it, and an outline shows around it for a moment.
    func settingsAnchor(_ id: String) -> some View {
        modifier(SettingsAnchor(id: id))
    }
}

private struct SettingsAnchor: ViewModifier {
    let id: String
    @EnvironmentObject private var model: SettingsModel

    func body(content: Content) -> some View {
        content
            .id(id)
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(ArchColor.searchMatchOutline, lineWidth: 2)
                    .padding(-4)
                    .opacity(model.revealed == id ? 1 : 0)
                    .animation(.easeInOut(duration: 0.2), value: model.revealed == id)
                    .allowsHitTesting(false)
            }
            .accessibilityAddTraits(model.revealed == id ? .isSelected : [])
    }
}
