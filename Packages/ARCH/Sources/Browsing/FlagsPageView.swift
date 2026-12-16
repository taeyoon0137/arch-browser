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

/// An internal page's frame: its title with Close, then its content, in a column at most 720 points wide that scrolls on the window background. Without its header, as Arch Changes starts with its timeline, Escape still closes the page, as ⌘W and selecting a tab do.
struct InternalPageLayout<Content: View>: View {
    let page: InternalPage
    var showsHeader = true
    @ViewBuilder let content: Content
    @EnvironmentObject private var windowModel: BrowserWindowModel

    /// Escape closes the page only while no field above it, such as the palette's or the find bar's, needs Escape.
    private var closesOnEscape: Bool {
        windowModel.commandPaletteMode == nil && !windowModel.isFindBarVisible && windowModel.renamingSpaceID == nil && windowModel.renamingTabID == nil && windowModel.renamingFolderID == nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if showsHeader {
                    HStack(alignment: .firstTextBaseline) {
                        Text(page.title)
                            .font(.system(size: 26, weight: .bold))
                        Spacer()
                        Button(localized("Close"), action: windowModel.closeInternalPage)
                            .keyboardShortcut(closesOnEscape ? .cancelAction : nil)
                    }
                }
                content
            }
            .padding(32)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ArchColor.surface)
        .background {
            // Escape's shortcut without a Close button to show it, out of sight and out of VoiceOver's reach; ⌘W reads Close Tab's menu item instead.
            if !showsHeader {
                Button(localized("Close"), action: windowModel.closeInternalPage)
                    .keyboardShortcut(closesOnEscape ? .cancelAction : nil)
                    .opacity(0)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The switch for all private APIs, then each private API with whether this system has it, then each feature that uses them.
struct FlagsPageView: View {
    @ObservedObject var flags: PrivateAPIFlags

    var body: some View {
        InternalPageLayout(page: .flags) {
            Text("Private APIs are parts of macOS and the engines that are not documented for apps. Arch uses one only while its flags are on and the running system has it; otherwise the feature falls back or stays hidden.", bundle: .module)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("Use private APIs", bundle: .module)
                    .accessibilityHidden(true)
                Spacer()
                Toggle(localized("Use private APIs"), isOn: Binding(get: { flags.allowsPrivateAPIs }, set: { flags.allowsPrivateAPIs = $0 }))
                    .labelsHidden()
                    .accessibilityLabel(localized("Use private APIs"))
                    .toggleStyle(.switch)
            }
            FlagsSection(title: localized("Private APIs"), emptyText: localized("Arch uses no private API yet."), isEmpty: flags.apis.isEmpty) {
                ForEach(flags.apis) { api in
                    FlagRow(title: api.name, detail: "\(api.framework) · \(availabilityText(api.id))", isMonospaced: true,
                            isOn: Binding(get: { flags.isOn(api: api.id) }, set: { flags.setOn($0, api: api.id) }))
                }
            }
            .disabled(!flags.allowsPrivateAPIs)
            FlagsSection(title: localized("Features"), emptyText: localized("No feature uses a private API yet."), isEmpty: flags.features.isEmpty) {
                ForEach(flags.features) { feature in
                    FlagRow(title: Bundle.module.localizedString(forKey: feature.name, value: feature.name, table: nil),
                            detail: featureDetail(feature), isMonospaced: false,
                            isOn: Binding(get: { flags.isOn(feature: feature.id) }, set: { flags.setOn($0, feature: feature.id) }))
                }
            }
            .disabled(!flags.allowsPrivateAPIs)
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

/// Groups private API or feature switches under a heading.
private struct FlagsSection<Content: View>: View {
    let title: String
    let emptyText: String
    let isEmpty: Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            if isEmpty {
                Text(emptyText)
                    .foregroundStyle(.secondary)
            } else {
                content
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
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(isMonospaced ? .system(size: 13, design: .monospaced) : .system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Dims with the switch while Use private APIs is off, which text beside a control does not do by itself.
            .opacity(isEnabled ? 1 : 0.5)
            // The switch carries the title as its label and the detail as its hint, so VoiceOver reads each row once.
            .accessibilityHidden(true)
            Spacer()
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .accessibilityLabel(title)
                .toggleStyle(.switch)
                .accessibilityHint(detail)
        }
    }
}
