// Internal pages open by address from the command palette and cover the page area until the user closes them, selects a tab, or goes to another address. `flags://` shows the private API flags, and `whats-new://` Arch Changes, the bundled release notes (`WhatsNewPageView`).
import AI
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

    /// The color of the symbol beside the page's title, which marks the page as its own.
    var symbolColor: Color {
        switch self {
        case .flags: return ArchColor.flagsSymbol
        case .whatsNew: return ArchColor.releaseNotesSymbol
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

/// The internal pages' shared type and spacing: an icon and a bold title, a lead sentence in secondary text at a reading measure, a leading column (Arch Changes' dates, Flags' groups) beside the content, and small uppercase headings over hairline-ruled groups, so Flags and Arch Changes read as one kind of page.
enum InternalPageMetrics {
    static let column: CGFloat = 840
    static let sideMargin: CGFloat = 48
    /// The room above the title, which leaves the Close button in the page's corner a band of its own.
    static let topMargin: CGFloat = 64
    static let bottomMargin: CGFloat = 72
    /// The room between the page's header (title and lead) and its content.
    static let headerGap: CGFloat = 40
    /// The leading column's width and the room between it and the content.
    static let leadingColumn: CGFloat = 132
    static let columnGap: CGFloat = 32
    /// The longest line the lead and the notes' paragraphs take, so they stay easy to read in a wide window.
    static let measure: CGFloat = 560
    /// The Close button's inset from the page area's top and trailing edges: the page margin, as the page sits in the window.
    static let closeInset: CGFloat = 8
    /// The coordinate space of the scrolling content, from its top, which Flags reads its groups' positions in.
    static let contentSpace = "InternalPageContent"
}

extension EnvironmentValues {
    /// How far an internal page has scrolled from its top, in points.
    @Entry var internalPageScrollOffset: CGFloat = 0
    /// Whether an internal page has scrolled as far as it goes.
    @Entry var internalPageIsScrolledToEnd = false
}

/// Reports how far the enclosing scroll view has scrolled, from its clip view's bounds, so a view in the content can stay in place while the rest scrolls, whatever moved the clip view.
private struct InternalPageScrollReader: NSViewRepresentable {
    /// The offset from the top, and whether the page can scroll no further.
    let onScroll: (CGFloat, Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onScroll = onScroll
    }

    final class ReaderView: NSView {
        var onScroll: ((CGFloat, Bool) -> Void)?
        private weak var observedClip: NSClipView?

        // Clicks and scrolls reach the views around it.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observe(enclosingScrollView?.contentView)
        }

        private func observe(_ clip: NSClipView?) {
            guard clip !== observedClip else { return }
            if let observedClip { NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: observedClip) }
            observedClip = clip
            guard let clip else { return }
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(clipBoundsDidChange), name: NSView.boundsDidChangeNotification, object: clip)
            clipBoundsDidChange()
        }

        @objc private func clipBoundsDidChange(_ notification: Notification? = nil) {
            guard let observedClip else { return }
            let offset = observedClip.bounds.minY + (enclosingScrollView?.contentInsets.top ?? 0)
            let isAtEnd = observedClip.bounds.maxY >= (observedClip.documentView?.frame.height ?? 0) - 1
            DispatchQueue.main.async { [weak self] in self?.onScroll?(offset, isAtEnd) }
        }
    }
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

/// An internal page's frame: its symbol and title, an optional lead sentence under them, then its content, in a column at most 840 points wide that scrolls on the window background, with a Close icon button fixed in the page area's top trailing corner. The page covers a tab, so Escape leaves it alone, as it does a tab; Close, ⌘W, and selecting a tab leave it.
struct InternalPageLayout<Content: View>: View {
    let page: InternalPage
    var lead: Text?
    @ViewBuilder let content: Content
    @EnvironmentObject private var windowModel: BrowserWindowModel
    @State private var scrollOffset: CGFloat = 0
    @State private var isScrolledToEnd = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // The title starts on the content's leading edge, and the symbol follows it at the 8-point gap an icon keeps from its text (DESIGN.md, search-icon-gap).
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(page.title)
                        .font(.system(size: 30, weight: .bold))
                        .tracking(-0.5)
                        .accessibilityAddTraits(.isHeader)
                    // The symbol the page's address shows in the address pill, the small window, the palette, and the selected tab's row, in the page's own color, and in a private window in the secondary label color its other symbols take.
                    Image(systemName: page.symbol)
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(AddressPillView.symbolStyle(internalPage: page, isPrivate: windowModel.isPrivate, fallback: .secondary))
                        .accessibilityHidden(true)
                }
                if let lead {
                    // Secondary, so the title stays the page's one strong line and the content under it reads first.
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
                    .environment(\.internalPageScrollOffset, scrollOffset)
                    .environment(\.internalPageIsScrolledToEnd, isScrolledToEnd)
            }
            .padding(.horizontal, InternalPageMetrics.sideMargin)
            .padding(.top, InternalPageMetrics.topMargin)
            .padding(.bottom, InternalPageMetrics.bottomMargin)
            .coordinateSpace(name: InternalPageMetrics.contentSpace)
            .background(InternalPageScrollReader { offset, isAtEnd in
                scrollOffset = offset
                isScrolledToEnd = isAtEnd
            })
            .frame(maxWidth: InternalPageMetrics.column, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(ArchColor.surface)
        // In the page area's corner rather than the column's, so it stays where a window's close control is looked for at any width. The column's side margin keeps the content clear of it while the page scrolls.
        .overlay(alignment: .topTrailing) {
            ArchIconButton(symbol: "xmark", label: localized("Close"), action: windowModel.closeInternalPage)
                .padding(.top, InternalPageMetrics.closeInset)
                .padding(.trailing, InternalPageMetrics.closeInset)
        }
    }
}

/// One group of the flags page: the features of one area or the private APIs of one framework, under its heading.
private struct FlagsGroup: Identifiable {
    enum Kind { case feature, api }
    let id: String
    let kind: Kind
    let title: String
    let rows: [FlagRow]
}

extension View {
    /// Calls `change` with the view's frame in the internal page content's coordinate space when it appears and whenever it changes.
    fileprivate func onInternalPageFrame(_ change: @escaping (CGRect) -> Void) -> some View {
        background(GeometryReader { geometry in
            let frame = geometry.frame(in: .named(InternalPageMetrics.contentSpace))
            Color.clear
                .onAppear { change(frame) }
                .onChange(of: frame) { _, frame in change(frame) }
        })
    }
}

/// The switch for all private APIs, then the features that use private APIs grouped by what they are part of, then the private APIs grouped by framework, each group under a small heading with a rule above each row and below the last. A search field narrows the rows, and a sidebar in the leading column, where Arch Changes keeps its dates, lists the groups, marks the one in view, and scrolls to the one the user picks.
struct FlagsPageView: View {
    @ObservedObject var flags: PrivateAPIFlags

    var body: some View {
        InternalPageLayout(page: .flags, lead: Text("Private APIs are parts of macOS and the engines that are not documented for apps. Arch uses one only while its flags are on and the running system has it; otherwise the feature falls back or stays hidden.", bundle: .module)) {
            FlagsContent(flags: flags)
        }
    }
}

/// The flags page under its header: the sidebar and the groups. A view of its own, so it reads the page's scroll offset from the environment that the page's frame gives its content.
private struct FlagsContent: View {
    @ObservedObject var flags: PrivateAPIFlags
    @State private var query = ""
    @FocusState private var isSearchFocused: Bool
    @State private var groupTops: [String: CGFloat] = [:]
    @State private var columnFrame: CGRect = .zero
    @State private var sidebarHeight: CGFloat = 0
    @Environment(\.internalPageScrollOffset) private var scrollOffset
    @Environment(\.internalPageIsScrolledToEnd) private var isScrolledToEnd
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How far below the scroll view's top the sidebar stays while the groups scroll beside it.
    private static let stickyTop: CGFloat = 24

    var body: some View {
        ScrollViewReader { proxy in
            let groups = visibleGroups
            HStack(alignment: .top, spacing: InternalPageMetrics.columnGap) {
                sidebar(groups: groups, proxy: proxy)
                    .frame(width: InternalPageMetrics.leadingColumn, alignment: .leading)
                    .onInternalPageFrame { sidebarHeight = $0.height }
                    // Stays in view under the scroll view's top while the groups beside it scroll, and stops with their last row.
                    .offset(y: min(max(0, scrollOffset + Self.stickyTop - columnFrame.minY), max(0, columnFrame.height - sidebarHeight)))
                    .zIndex(1)
                groupsColumn(groups: groups)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onInternalPageFrame { columnFrame = $0 }
        }
    }

    // MARK: The sidebar

    private func sidebar(groups: [FlagsGroup], proxy: ScrollViewProxy) -> some View {
        let current = currentGroupID(groups)
        return VStack(alignment: .leading, spacing: 2) {
            ForEach([FlagsGroup.Kind.feature, .api], id: \.self) { kind in
                let members = groups.filter { $0.kind == kind }
                if !members.isEmpty {
                    Text(kindTitle(kind))
                        .internalPageHeading()
                        .padding(.leading, ArchRowSize.compact.leadingPadding)
                        .padding(.top, kind == .feature ? 6 : 20)
                        .padding(.bottom, 4)
                    ForEach(members) { group in
                        Button {
                            if reduceMotion {
                                proxy.scrollTo(group.id, anchor: .top)
                            } else {
                                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(group.id, anchor: .top) }
                            }
                        } label: {
                            Text(group.title)
                                .font(.system(size: 13, weight: group.id == current ? .semibold : .regular))
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        // The group in view reads in the primary color and the others in secondary; the selected row's fill, made for the tinted sidebar, would not show on the page's background.
                        .buttonStyle(.archRow(.compact, isSecondary: group.id != current))
                        .accessibilityAddTraits(group.id == current ? .isSelected : [])
                    }
                }
            }
        }
    }

    /// The group whose heading has reached the top of the view, the first group before any has, or the last once the page can scroll no further, as the last groups may never reach the top.
    private func currentGroupID(_ groups: [FlagsGroup]) -> String? {
        if isScrolledToEnd && scrollOffset > 0 { return groups.last?.id }
        let threshold = Self.stickyTop + 40
        return groups.last { (groupTops[$0.id] ?? .infinity) - scrollOffset <= threshold }?.id ?? groups.first?.id
    }

    // MARK: The groups

    private func groupsColumn(groups: [FlagsGroup]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ArchSearchField(localized("Search Flags"), text: $query, isFocused: $isSearchFocused)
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
            .overlay(alignment: .top) { FlagsRule() }
            .overlay(alignment: .bottom) { FlagsRule() }
            .padding(.top, 20)
            if groups.isEmpty {
                Text(emptyText)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 44)
            }
            ForEach([FlagsGroup.Kind.feature, .api], id: \.self) { kind in
                let members = groups.filter { $0.kind == kind }
                if !members.isEmpty {
                    Text(kindTitle(kind))
                        .font(.system(size: 18, weight: .semibold))
                        .tracking(-0.2)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.top, 44)
                    ForEach(members) { group in
                        FlagsSection(title: group.title, rows: group.rows)
                            // The room above each group belongs to it, so a group the sidebar scrolls to lands with that room above its heading.
                            .padding(.top, 24)
                            .onInternalPageFrame { groupTops[group.id] = $0.minY }
                            .id(group.id)
                            .disabled(!flags.allowsPrivateAPIs)
                    }
                }
            }
        }
    }

    private var emptyText: String {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            return localized("No feature uses a private API yet.")
        }
        return localized("No flag matches “\(query)”.")
    }

    private func kindTitle(_ kind: FlagsGroup.Kind) -> String {
        kind == .feature ? localized("Features") : localized("Private APIs")
    }

    /// The groups with the rows that match the search: a row matches when its title, its detail, or its group's name contains every word of the search.
    private var visibleGroups: [FlagsGroup] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        func matches(_ row: FlagRow, in title: String) -> Bool {
            words.allSatisfy { word in [row.title, row.detail, title].contains { $0.localizedStandardContains(word) } }
        }
        return allGroups.compactMap { group in
            let rows = words.isEmpty ? group.rows : group.rows.filter { matches($0, in: group.title) }
            return rows.isEmpty ? nil : FlagsGroup(id: group.id, kind: group.kind, title: group.title, rows: rows)
        }
    }

    /// The features by area, in the areas' order, then the private APIs by framework, in the order the frameworks first register.
    private var allGroups: [FlagsGroup] {
        let featureGroups = PrivateAPIArea.allCases.compactMap { area -> FlagsGroup? in
            let members = flags.features.filter { $0.area == area }
            guard !members.isEmpty else { return nil }
            return FlagsGroup(id: "feature.\(area.rawValue)", kind: .feature, title: areaTitle(area), rows: members.map { feature in
                FlagRow(title: Bundle.module.localizedString(forKey: feature.name, value: feature.name, table: nil),
                        detail: featureDetail(feature), isMonospaced: false,
                        isOn: Binding(get: { flags.isOn(feature: feature.id) }, set: { flags.setOn($0, feature: feature.id) }))
            })
        }
        var frameworks: [String] = []
        for api in flags.apis where !frameworks.contains(api.framework) { frameworks.append(api.framework) }
        let apiGroups = frameworks.map { framework in
            FlagsGroup(id: "api.\(framework)", kind: .api, title: Bundle.module.localizedString(forKey: framework, value: framework, table: nil),
                       rows: flags.apis.filter { $0.framework == framework }.map { api in
                FlagRow(title: api.name, detail: apiDetail(api), isMonospaced: true,
                        isOn: Binding(get: { flags.isOn(api: api.id) }, set: { flags.setOn($0, api: api.id) }))
            })
        }
        return featureGroups + apiGroups
    }

    private func areaTitle(_ area: PrivateAPIArea) -> String {
        switch area {
        case .pages: return localized("Pages and Plugins")
        case .media: return localized("Media and Sound")
        case .developerTools: return localized("Developer Tools")
        case .appearance: return localized("Appearance")
        case .accessibility: return localized("Accessibility")
        case .agents: return localized("Agents")
        case .other: return localized("Other")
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

    /// A private API's availability and the features that use it, by the names their rows show, so that each API's row pairs the name its framework gives it with what it is for, as each feature's row pairs its name with the APIs it uses.
    private func apiDetail(_ api: PrivateAPI) -> String {
        let availability = availabilityText(api.id)
        let users = flags.features.filter { $0.apiIDs.contains(api.id) }.map { Bundle.module.localizedString(forKey: $0.name, value: $0.name, table: nil) }
        return users.isEmpty ? availability : localized("\(availability) · Used by \(AppLocale.list(users))")
    }

    /// Summarizes a feature's active state and the private APIs it uses.
    private func featureDetail(_ feature: PrivateAPIFeature) -> String {
        let names = feature.apiIDs.map { id in flags.apis.first { $0.id == id }?.name ?? id }.joined(separator: ", ")
        return flags.allows(feature.id) ? localized("Active · Uses \(names)") : localized("Inactive · Uses \(names)")
    }
}

/// A small heading over a group of switches, with a rule above each row and below the last, so the group reads as one list on the page without a box.
private struct FlagsSection: View {
    let title: String
    let rows: [FlagRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .internalPageHeading()
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    row.padding(.vertical, 12)
                        .overlay(alignment: .top) { FlagsRule() }
                }
            }
            .overlay(alignment: .bottom) { FlagsRule() }
        }
    }
}

/// The line above each row and below the last, and above and below Use private APIs, 1 point high: the separator role (`ArchColor.edge`), the system's separator color, as Arch Changes' timeline draws it, which reads lighter than the system's divider did here.
private struct FlagsRule: View {
    var body: some View {
        Rectangle()
            .fill(ArchColor.edge)
            .frame(height: 1)
            .accessibilityHidden(true)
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
