// The Google account tab that hangs over a pane on a Google service page, its account list, and the Google Accounts group of Settings ▸ Websites (`docs/google-accounts.md`).
import Controls
import SwiftUI

/// What the interface says of one account: its index and email, as "1 · name@example.com", or the index alone when the list could not be read.
enum GoogleAccountText {
    static func title(index: Int, email: String?) -> String {
        guard let email else { return localized("Account \(index)") }
        return "\(index) \u{00B7} \(email)"
    }

    /// Why an account cannot be used as it is, or nil for one that can.
    static func status(of account: GoogleAccount) -> String? {
        if account.isSignedOut { return localized("Signed out") }
        if !account.isValid { return localized("Sign in again") }
        return nil
    }

    /// The accounts to list for a Persona: the read list, or the indices its pages named and its current one when the list could not be read.
    static func rows(_ state: GoogleAccounts.ListState?, seen: Set<Int>, current: Int) -> [(index: Int, account: GoogleAccount?)] {
        if case .loaded(let accounts) = state { return accounts.map { ($0.index, $0) } }
        return seen.union([current]).sorted().map { ($0, nil) }
    }
}

/// The Google account tab over a pane whose tab shows a Google service page: a handle that peeks 4 points below the page frame's top edge, which grows into a bar with Google's mark and the account's email for two seconds when a page opens in another account or after Arch's account rule moved a navigation, and while the pointer is over it, and which opens the account list below it on a click (`GoogleAccountTabModel`). It hangs from the page frame as a prompt card does (`PageHangingLayer`), shows only while keeping the account is on in a tab that keeps it, and hides while a prompt card or the tab-in-use banner is over the pane. With Reduce Motion it changes without growing or sliding.
struct GoogleAccountTabLayer: View {
    @ObservedObject var accounts: GoogleAccounts
    @ObservedObject var tab: Tab
    @ObservedObject private var model: GoogleAccountTabModel
    /// Whether something over the pane's top hides the tab: a prompt card, or the tab-in-use banner.
    let isSuppressed: Bool
    /// The room the tab and its list leave at each side of the pane for a split view pane's close control, or 0 without one.
    let sideClearance: CGFloat
    let switchAccount: (Int) -> Void
    @AppStorage(GoogleAccounts.enabledKey) private var isEnabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The bar's width: its label's.
    @State private var labelWidth: CGFloat = 0
    /// Whether the tab has been in view for a moment, so that a tab that comes into view already grown, as on a page that opens from a page that is not Google's, shows the handle first and grows out of it.
    @State private var isPlaced = false
    /// The account list's height inside the opened surface.
    @State private var listHeight: CGFloat = 0
    @Environment(\.spaceTheme) private var theme

    /// The bar's height and corners: those of the bars that sit over a page, as the find bar and the page zoom indicator, and the corners of the card the bar opens into.
    static let tabHeight: CGFloat = 40
    static let barRadius: CGFloat = 14
    /// How far the resting handle peeks below the page frame's top edge, and its width and corners.
    static let handleHeight: CGFloat = 5
    /// How far the handle and the bar sit below the page frame's top edge, inside the page.
    static let handleInset: CGFloat = 6
    static let handleWidth: CGFloat = 36
    static let handleRadius: CGFloat = 4
    /// The widest the tab and the list get.
    static let maximumTabWidth: CGFloat = 320
    static let listWidth: CGFloat = 280
    /// The room around the handle that also takes the pointer and clicks, so the thin handle is easy to reach.
    static let handleReach = EdgeInsets(top: 0, leading: 10, bottom: 6, trailing: 10)

    init(accounts: GoogleAccounts, tab: Tab, isSuppressed: Bool, sideClearance: CGFloat, switchAccount: @escaping (Int) -> Void) {
        self.accounts = accounts
        self.tab = tab
        model = tab.googleAccountTab
        self.isSuppressed = isSuppressed
        self.sideClearance = sideClearance
        self.switchAccount = switchAccount
    }

    var body: some View {
        if isEnabled, tab.googleAccounts != nil, GoogleAccountAddress.isServicePage(tab.url), hasSignedInAccount {
            let current = accounts.currentIndex(in: tab.personaID)
            PageHangingLayer { size in
                let room = size.width - 2 * (sideClearance + 8)
                if room >= Self.handleWidth + 40 {
                    accountSurface(current: current, maxWidth: min(Self.maximumTabWidth, room), listWidth: min(Self.listWidth, room),
                                   maxRowsHeight: max(64, size.height - Self.tabHeight - 140))
                        .background(OutsideClickDismissal(isActive: model.shape == .list, dismiss: model.closeList))
                }
            }
            .opacity(model.isHidden ? 0 : 1)
            .allowsHitTesting(!model.isHidden)
            .accessibilityHidden(model.isHidden)
            .animation(reduceMotion ? nil : PromptMotion.arrival(reduceMotion: false), value: model.shape)
            .animation(reduceMotion ? nil : PromptMotion.scrim(reduceMotion: false), value: model.isHidden)
            .onAppear {
                model.setHidden(isSuppressed)
                model.paneDidAppear(isServicePage: true, account: current)
                DispatchQueue.main.async {
                    withAnimation(reduceMotion ? nil : PromptMotion.arrival(reduceMotion: false)) { isPlaced = true }
                }
            }
            .onChange(of: isSuppressed) { _, suppressed in model.setHidden(suppressed) }
            .onChange(of: model.shape) { _, shape in
                if shape == .list { accounts.refreshIfOld(tab.personaID, engine: tab.engineKind) }
            }
            .onDisappear {
                model.closeList()
                isPlaced = false
            }
        }
    }

    /// One surface inside the page, just under its top edge, in the window's own background: the handle's dash, which widens and grows down into a bar, which grows on down into a card that holds the account list below the bar's row, all keeping the top edge. Whatever it holds is drawn at its place inside the surface and shows as the surface reaches it, so nothing arrives on its own.
    private func accountSurface(current: Int, maxWidth: CGFloat, listWidth: CGFloat, maxRowsHeight: CGFloat) -> some View {
        let email = currentAccount(index: current)?.email
        let name = email ?? localized("Account \(current)")
        let isOpen = model.shape == .list
        let isGrown = isPlaced && model.shape != .handle
        let contentWidth = max(labelWidth, listWidth)
        let width = isOpen ? contentWidth : isGrown ? max(labelWidth, Self.handleWidth) : Self.handleWidth
        let height = isOpen ? Self.tabHeight + listHeight : isGrown ? Self.tabHeight : Self.handleHeight
        // The dash's round ends, then the bar's corners, which the opened card keeps.
        let radius = isGrown ? Self.barRadius : height / 2
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        // The window's background under the space's tint, and the plain mark the design system's rule picks on it.
        let background = theme.windowBackground
        let mark = ContrastForeground.tone(on: background)
        let markScheme: ColorScheme = mark == .white ? .dark : .light
        let caption = model.announcesSwitch ? localized("Switched Account") : localized("Google Account")
        let label = GoogleAccountTabLabel(index: current, caption: caption, name: name, isListOpen: isOpen, maxWidth: maxWidth)
            .foregroundStyle(mark.color)
        return VStack(spacing: 0) {
            ZStack {
                Button(action: model.toggleList) {
                    label
                        .frame(width: contentWidth, height: Self.tabHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(localized("Google Account: \(name)"))
                .accessibilityLabel(localized("Google Account: \(name)"))
                .accessibilityHidden(!isGrown || isOpen)
                // The bar's label leaves quickly as the card opens, so it never shows over the card's title.
                .opacity(isOpen ? 0 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isOpen)
                .allowsHitTesting(!isOpen)
                // Opened, the surface is a card, and its first line is the card's title where the bar's label was.
                Text("Google Account", bundle: .module)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: listWidth - 2 * GoogleAccountListContent.inset - 16, height: Self.tabHeight, alignment: .leading)
                    .frame(width: contentWidth, height: Self.tabHeight)
                    .opacity(isOpen ? 1 : 0)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHidden(!isOpen)
            }
            GoogleAccountListContent(accounts: accounts, tab: tab, current: current, maxRowsHeight: maxRowsHeight) { index in
                model.closeList()
                switchAccount(index)
            }
            .frame(width: listWidth)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            .opacity(isOpen ? 1 : 0)
            .allowsHitTesting(isOpen)
            .accessibilityHidden(!isOpen)
        }
        .frame(width: contentWidth)
        .fixedSize(horizontal: false, vertical: true)
        // While the surface is the dash, everything in it is drawn small enough to fit inside the dash, and grows with it.
        .scaleEffect(isGrown ? 1 : handleScale, anchor: .top)
        .opacity(isGrown ? 1 : 0)
        .environment(\.colorScheme, markScheme)
        .frame(width: width, height: height, alignment: .top)
        .clipShape(shape)
        .background {
            ZStack {
                // The handle is one blurred dash with no edge or shadow; a faint tint of the label color keeps it in view on a white page.
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(Color.primary.opacity(0.16)))
                    .opacity(isGrown ? 0 : 1)
                ZStack {
                    shape.fill(background.color)
                        .shadow(color: .black.opacity(0.06), radius: 0.5, y: 0.5)
                        .shadow(color: .black.opacity(markScheme == .dark ? 0.4 : 0.14), radius: isOpen ? 16 : 8, y: isOpen ? 6 : 3)
                    // The window's own background: the same material and tint the sidebar shows.
                    SpaceBackgroundView(cornerRadius: radius)
                        .clipShape(shape)
                }
                .opacity(isGrown ? 1 : 0)
            }
        }
        .overlay {
            shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
                .environment(\.colorScheme, markScheme)
                .opacity(isGrown ? 1 : 0)
                .allowsHitTesting(false)
        }
        .padding(.top, PageHangingLayer<EmptyView>.edgeOverlap + Self.handleInset)
        // The dash also takes the pointer and clicks around it, so it is easy to reach.
        .overlay {
            if !isGrown {
                Button(action: model.toggleList) { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(localized("Google Account: \(name)"))
            }
        }
        .padding(isGrown ? EdgeInsets() : Self.handleReach)
        .background(ArrowCursorArea())
        .contentShape(Rectangle())
        // The label's width, read from a copy that is never drawn, which the bar grows to.
        .background {
            label.hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { labelWidth = $0 }
        }
        .onHover { inside in
            if inside { model.pointerDidEnter() } else { model.pointerDidExit() }
        }
    }

    /// How small the label is drawn while the surface is the handle: the scale at which the full bar fits inside the dash.
    private var handleScale: CGFloat {
        guard labelWidth > 0 else { return 0 }
        return min(Self.handleWidth / labelWidth, Self.handleHeight / Self.tabHeight)
    }

    /// Whether the Persona has an account to keep: Google listed a signed-in account, or the list could not be read, when the numbers the pages used stand in for it. While the list is not read yet, or lists none, the tab stays away, as it does on a page that is not Google's, so it never shows and then vanishes.
    private var hasSignedInAccount: Bool {
        switch accounts.lists[tab.personaID] {
        case .loaded(let list): list.contains { $0.isValid && !$0.isSignedOut }
        case .unreadable: true
        case .loading, nil: false
        }
    }

    private func currentAccount(index: Int) -> GoogleAccount? {
        guard case .loaded(let list) = accounts.lists[tab.personaID] else { return nil }
        return list.first { $0.index == index }
    }
}

/// The tab's label: Google's mark, a caption over the account's email that says whether the account just switched, and a chevron that turns over while the list is open.
private struct GoogleAccountTabLabel: View {
    let index: Int
    let caption: String
    let name: String
    let isListOpen: Bool
    let maxWidth: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            GoogleAccountLogo()
            VStack(alignment: .leading, spacing: 1) {
                Text(caption)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: max(0, maxWidth - 64), alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.tertiary)
                .rotationEffect(.degrees(isListOpen ? 180 : 0))
                .accessibilityHidden(true)
        }
        // The mark's circle sits as far from the bar's leading edge as from its top and bottom.
        .padding(.leading, (GoogleAccountTabLayer.tabHeight - 18) / 2)
        .padding(.trailing, 12)
        .frame(height: GoogleAccountTabLayer.tabHeight)
        .fixedSize()
    }
}

/// Google's mark in a circle, where the bar and the list name an account: the user's artwork (`Resources/GoogleLogo.svg`), whose white square the circle cuts round.
struct GoogleAccountLogo: View {
    static let image: NSImage? = Bundle.module.url(forResource: "GoogleLogo", withExtension: "svg").flatMap(NSImage.init(contentsOf:))

    var body: some View {
        Group {
            if let image = Self.image {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                Color.white
            }
        }
        .frame(width: 18, height: 18)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

/// The list of the tab's Persona's Google accounts that the opened surface holds below the bar's row, each by Google's mark and its email, the current one checked. Choosing one reopens the page under it.
private struct GoogleAccountListContent: View {
    @ObservedObject var accounts: GoogleAccounts
    @ObservedObject var tab: Tab
    let current: Int
    /// The tallest the rows get before they scroll.
    let maxRowsHeight: CGFloat
    let choose: (Int) -> Void

    static let cornerRadius = GoogleAccountTabLayer.barRadius
    /// The room between the card's edge and its rows, whose corners stay concentric with the card's.
    static let inset: CGFloat = 6

    var body: some View {
        let state = accounts.lists[tab.personaID]
        VStack(alignment: .leading, spacing: 0) {
            if state == .loading || state == nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading accounts\u{2026}", bundle: .module).font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(minHeight: ArchRowSize.compact.height)
            } else {
                PromptScrollArea(maxHeight: maxRowsHeight) {
                    VStack(spacing: 0) {
                        ForEach(GoogleAccountText.rows(state, seen: accounts.seenIndexes[tab.personaID] ?? [], current: current), id: \.index) { row in
                            Button { choose(row.index) } label: {
                                GoogleAccountListRow(index: row.index, account: row.account, isCurrent: row.index == current)
                            }
                            .buttonStyle(GoogleAccountRowStyle(isSelected: row.index == current))
                            .accessibilityAddTraits(row.index == current ? .isSelected : [])
                        }
                    }
                }
            }
            Text(footnote(state))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 4)
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 2)
        .padding(.bottom, Self.inset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(localized("Google Account"))
    }

    private func footnote(_ state: GoogleAccounts.ListState?) -> String {
        state == .unreadable
            ? localized("Arch couldn\u{2019}t read the account list, so only the numbers your pages used show.")
            : localized("Google links that name no account open in the checked account.")
    }
}

/// One account in the list: Google's mark, its email or its number alone, why it cannot be used if so, and a check for the current one.
private struct GoogleAccountListRow: View {
    let index: Int
    let account: GoogleAccount?
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 8) {
            GoogleAccountLogo()
            VStack(alignment: .leading, spacing: 1) {
                Text(account?.email ?? localized("Account \(index)"))
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let status = account.flatMap(GoogleAccountText.status(of:)) {
                    Text(status)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: ArchRowSize.compact.height, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A list row inside a card: the shared row fills under the pointer and for the current account, with corners concentric with the card's.
private struct GoogleAccountRowStyle: ButtonStyle {
    let isSelected: Bool

    func makeBody(configuration: Configuration) -> some View {
        GoogleAccountRowBody(configuration: configuration, isSelected: isSelected)
    }
}

private struct GoogleAccountRowBody: View {
    let configuration: ButtonStyleConfiguration
    let isSelected: Bool
    @State private var isHovering = false

    var body: some View {
        configuration.label
            .archRowFill(isHovering: isHovering || configuration.isPressed, isSelected: isSelected,
                         cornerRadius: GoogleAccountListContent.cornerRadius - GoogleAccountListContent.inset)
            .onHover { isHovering = $0 }
    }
}

/// Settings ▸ Websites' Google Accounts group: the switch that keeps each Persona's Google account, and each Persona's accounts by index with its current one.
public struct GoogleAccountsSettingsSection: View {
    @ObservedObject private var session: BrowserSession
    @ObservedObject private var accounts: GoogleAccounts
    @AppStorage(GoogleAccounts.enabledKey) private var isEnabled = true

    public init(session: BrowserSession) {
        self.session = session
        accounts = session.googleAccounts
    }

    private var personas: [Persona] {
        session.personas.filter { $0.id != session.agentOnlyPersonaID }
    }

    public var body: some View {
        Section {
            Toggle(localized("Keep the Google account you were using"), isOn: $isEnabled)
            if isEnabled {
                ForEach(personas) { persona in
                    personaRows(persona)
                }
            }
        } header: {
            Label(localized("Google Accounts"), systemImage: "person.2.circle")
        } footer: {
            Text("Google links from other sites, other apps, and the address field open in the account each Persona last used, by its number in Google\u{2019}s account list. Each Persona has its own Google sign-ins.", bundle: .module)
                .font(.footnote).foregroundStyle(.secondary)
        }
        // Personas that used a Google account read their lists as the section shows; another reads its list on Refresh.
        .onAppear {
            guard isEnabled else { return }
            for persona in personas where accounts.currentIndexes[persona.id] != nil && accounts.lists[persona.id] == nil {
                accounts.refresh(persona.id)
            }
        }
    }

    @ViewBuilder
    private func personaRows(_ persona: Persona) -> some View {
        let state = accounts.lists[persona.id]
        let current = accounts.currentIndex(in: persona.id)
        LabeledContent {
            Button(localized("Refresh")) { accounts.refresh(persona.id) }
                .buttonStyle(.arch(.quiet, size: .small))
                .disabled(state == .loading)
        } label: {
            Text(personas.count > 1 ? persona.name : localized("Accounts"))
            switch state {
            case nil: Text("Not read yet", bundle: .module)
            case .loading?: Text("Reading accounts\u{2026}", bundle: .module)
            case .unreadable?: Text("Arch couldn\u{2019}t read the account list, so only the numbers your pages used show.", bundle: .module)
            case .loaded(let list)? where list.isEmpty: Text("No Google accounts signed in", bundle: .module)
            case .loaded?: EmptyView()
            }
        }
        if state != nil, state != .loading {
            ForEach(GoogleAccountText.rows(state, seen: accounts.seenIndexes[persona.id] ?? [], current: current), id: \.index) { row in
                LabeledContent {
                    if row.index == current {
                        Text("Current", bundle: .module).foregroundStyle(.secondary)
                    } else if let status = row.account.flatMap(GoogleAccountText.status(of:)) {
                        Text(status).foregroundStyle(.secondary)
                    }
                } label: {
                    Text(verbatim: GoogleAccountText.title(index: row.index, email: row.account?.email))
                }
            }
        }
    }
}
