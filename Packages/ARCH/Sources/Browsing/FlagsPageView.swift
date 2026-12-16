// Internal pages open by address from the command palette and cover the page area until the user closes them, selects a tab, or goes to another address. `flags://` shows the private API flags, and `whats-new://` Arch Changes, the bundled release notes (`WhatsNewPageView`).
import ARCHPrivateAPI
import Controls
import SwiftUI

/// An internal browser page that opens from an address.
public enum InternalPage {
    case flags
    case whatsNew

    public var address: String {
        switch self {
        case .flags: return "flags://"
        case .whatsNew: return "whats-new://"
        }
    }

    /// The page's name, which its heading and the window's title show.
    var title: String {
        switch self {
        case .flags: return localized("Flags")
        case .whatsNew: return "Arch Changes"
        }
    }

    /// The name of the selected tab's sidebar row and of the window while the page is open: the page's name, with the newest release date for Arch Changes (`WhatsNewNotes.tabTitle`).
    var tabTitle: String {
        switch self {
        case .flags: return title
        case .whatsNew: return WhatsNewNotes.bundled.tabTitle
        }
    }

    /// The symbol before the page's address in the address pill, the small window, and the palette.
    var symbol: String {
        switch self {
        case .flags: return "flag"
        case .whatsNew: return "sparkles"
        }
    }

    /// Accepts the address with or without its slashes.
    init?(address: String) {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["flags://", "flags:", "flags:/"].contains(text) {
            self = .flags
        } else if ["whats-new://", "whats-new:", "whats-new:/"].contains(text) {
            self = .whatsNew
        } else {
            return nil
        }
    }
}

/// Displays the view for the selected internal page.
struct InternalPageView: View {
    let page: InternalPage

    var body: some View {
        switch page {
        case .flags: FlagsPageView(flags: PrivateAPIFlags.shared)
        case .whatsNew: WhatsNewPageView(notes: .bundled)
        }
    }
}

/// The internal pages' shared type and spacing: a bold page title, a lead sentence in secondary text at a reading measure, and small uppercase headings over hairline-ruled groups, so Flags and Arch Changes read as one kind of page.
enum InternalPageMetrics {
    static let column: CGFloat = 720
    static let sideMargin: CGFloat = 48
    static let topMargin: CGFloat = 44
    static let bottomMargin: CGFloat = 72
    /// The room between the page's header (title and lead) and its content, and between Flags' groups.
    static let headerGap: CGFloat = 40
    static let groupGap: CGFloat = 44
    /// The longest line the lead and the notes' paragraphs take, so they stay easy to read in a wide window.
    static let measure: CGFloat = 560
}

extension Text {
    /// A group's small heading: 11-point semibold capitals in secondary text, as Flags' groups, How to Use, and Fixes head their content.
    func internalPageHeading() -> some View {
        font(.system(size: 11, weight: .semibold))
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// An internal page's frame: its title with a Close icon button, an optional lead sentence under it, then its content, in a column at most 720 points wide that scrolls on the window background. The page covers a tab, so Escape leaves it alone, as it does a tab; Close, ⌘W, and selecting a tab leave it.
struct InternalPageLayout<Content: View>: View {
    let page: InternalPage
    var lead: Text?
    @ViewBuilder let content: Content
    @EnvironmentObject private var windowModel: BrowserWindowModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .center) {
                    Text(page.title)
                        .font(.system(size: 30, weight: .bold))
                        .tracking(-0.5)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    // Arch's icon button, as the agent panel and the developer tools close with, centered on the title.
                    ArchIconButton(symbol: "xmark", label: localized("Close"), action: windowModel.closeInternalPage)
                }
                if let lead {
                    // Secondary, so the title stays the page's one strong line and the groups under it read first.
                    lead
                        .font(.system(size: 15))
                        .lineSpacing(6)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: InternalPageMetrics.measure, alignment: .leading)
                        .padding(.top, 12)
                }
                content
                    .padding(.top, InternalPageMetrics.headerGap)
            }
            .padding(.horizontal, InternalPageMetrics.sideMargin)
            .padding(.top, InternalPageMetrics.topMargin)
            .padding(.bottom, InternalPageMetrics.bottomMargin)
            .frame(maxWidth: InternalPageMetrics.column, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ArchColor.surface)
    }
}

/// The switch for all private APIs, between two rules under the page's sentence, then each private API with whether this system has it, then each feature that uses them, each group under a small heading with a rule above each row and below the last.
struct FlagsPageView: View {
    @ObservedObject var flags: PrivateAPIFlags

    var body: some View {
        InternalPageLayout(page: .flags, lead: Text("Private APIs are parts of macOS and the engines that are not documented for apps. Arch uses one only while its flags are on and the running system has it; otherwise the feature falls back or stays hidden.", bundle: .module)) {
            VStack(alignment: .leading, spacing: InternalPageMetrics.groupGap) {
                HStack(spacing: 16) {
                    Text("Use private APIs", bundle: .module)
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                    Toggle(localized("Use private APIs"), isOn: Binding(get: { flags.allowsPrivateAPIs }, set: { flags.allowsPrivateAPIs = $0 }))
                        .labelsHidden()
                        .accessibilityLabel(localized("Use private APIs"))
                        .toggleStyle(.switch)
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) { Divider() }
                .overlay(alignment: .bottom) { Divider() }
                FlagsSection(title: localized("Private APIs"), emptyText: localized("Arch uses no private API yet."), rows: flags.apis.map { api in
                    FlagRow(title: api.name, detail: "\(api.framework) · \(availabilityText(api.id))", isMonospaced: true,
                            isOn: Binding(get: { flags.isOn(api: api.id) }, set: { flags.setOn($0, api: api.id) }))
                })
                .disabled(!flags.allowsPrivateAPIs)
                FlagsSection(title: localized("Features"), emptyText: localized("No feature uses a private API yet."), rows: flags.features.map { feature in
                    FlagRow(title: Bundle.module.localizedString(forKey: feature.name, value: feature.name, table: nil),
                            detail: featureDetail(feature), isMonospaced: false,
                            isOn: Binding(get: { flags.isOn(feature: feature.id) }, set: { flags.setOn($0, feature: feature.id) }))
                })
                .disabled(!flags.allowsPrivateAPIs)
            }
        }
    }

    /// Names a private API's current availability check result.
    private func availabilityText(_ id: String) -> String {
        switch flags.availability[id] {
        case true?: return localized("Available")
        case false?: return localized("Missing on this system")
        case nil: return localized("Checking…")
        }
    }

    /// Summarizes a feature's active state and the private APIs it uses.
    private func featureDetail(_ feature: PrivateAPIFeature) -> String {
        let names = feature.apiIDs.map { id in flags.apis.first { $0.id == id }?.name ?? id }.joined(separator: ", ")
        return flags.allows(feature.id) ? localized("Active · Uses \(names)") : localized("Inactive · Uses \(names)")
    }
}

/// A small heading over private API or feature switches, with a rule above each row and below the last, so the group reads as one list on the page without a box.
private struct FlagsSection: View {
    let title: String
    let emptyText: String
    let rows: [FlagRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .internalPageHeading()
            if rows.isEmpty {
                Text(emptyText)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Divider() }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        row.padding(.vertical, 12)
                            .overlay(alignment: .top) { Divider() }
                    }
                }
                .overlay(alignment: .bottom) { Divider() }
            }
        }
    }
}

/// The title and detail on the leading side and the switch at the trailing edge, so the switches of all rows form one column, as in Settings.
private struct FlagRow: View {
    let title: String
    let detail: String
    let isMonospaced: Bool
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(isMonospaced ? .system(size: 13, design: .monospaced) : .system(size: 14))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Dims with the switch while Use private APIs is off, which text beside a control does not do by itself.
            .opacity(isEnabled ? 1 : 0.5)
            // The switch carries the title as its label and the detail as its hint, so VoiceOver reads each row once.
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            // Small beside a row, so the master switch above the groups stays the larger one.
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .accessibilityLabel(title)
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityHint(detail)
        }
    }
}
