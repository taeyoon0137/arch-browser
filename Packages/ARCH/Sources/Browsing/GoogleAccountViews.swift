// The Google account control in the address pill and its popover, and the Google Accounts group of Settings ▸ Websites (`docs/google-accounts.md`).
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

/// The address pill's control on a Google service page: the first letter of the Persona's current account, or a person symbol before its list is read. It opens the account list. It shows only while keeping the account is on, in a tab that keeps it.
struct GoogleAccountPillButton: View {
    @ObservedObject var accounts: GoogleAccounts
    @ObservedObject var tab: Tab
    @State private var isShowingAccounts = false
    @AppStorage(GoogleAccounts.enabledKey) private var isEnabled = true
    @Environment(\.spaceTheme) private var theme

    var body: some View {
        if isEnabled, tab.googleAccounts != nil, GoogleAccountAddress.isServicePage(tab.url) {
            let current = accounts.currentIndex(in: tab.personaID)
            let account = currentAccount(index: current)
            Button {
                isShowingAccounts.toggle()
            } label: {
                if let initial = account?.email.first {
                    Text(String(initial).uppercased())
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().strokeBorder(Color.secondary, lineWidth: 1))
                } else {
                    Image(systemName: "person.crop.circle")
                }
            }
            .buttonStyle(.arch(.icon(isOn: isShowingAccounts)))
            .help(localized("Google Account: \(GoogleAccountText.title(index: current, email: account?.email))"))
            .accessibilityLabel(localized("Google Account: \(GoogleAccountText.title(index: current, email: account?.email))"))
            .background(Color.clear
                .popover(isPresented: $isShowingAccounts, arrowEdge: .bottom) {
                    GoogleAccountsPopover(accounts: accounts, tab: tab) { isShowingAccounts = false }
                }
                .environment(\.colorScheme, theme.colorScheme))
            .onChange(of: isShowingAccounts) { _, isShowing in
                if isShowing { accounts.refresh(tab.personaID, engine: tab.engineKind) }
            }
        }
    }

    private func currentAccount(index: Int) -> GoogleAccount? {
        guard case .loaded(let list) = accounts.lists[tab.personaID] else { return nil }
        return list.first { $0.index == index }
    }
}

/// The list of the tab's Persona's Google accounts by index, the current one checked. Choosing another reopens the page under it.
struct GoogleAccountsPopover: View {
    @ObservedObject var accounts: GoogleAccounts
    @ObservedObject var tab: Tab
    @EnvironmentObject private var windowModel: BrowserWindowModel
    var close: () -> Void

    var body: some View {
        let state = accounts.lists[tab.personaID]
        let current = accounts.currentIndex(in: tab.personaID)
        VStack(alignment: .leading, spacing: 12) {
            SiteSettingsGroup(localized("Google Account"), footnote: footnote(state)) {
                if state == .loading || state == nil {
                    SiteSettingsRow(symbol: "hourglass", title: localized("Reading accounts\u{2026}"))
                } else {
                    let rows = GoogleAccountText.rows(state, seen: accounts.seenIndexes[tab.personaID] ?? [], current: current)
                    ForEach(Array(rows.enumerated()), id: \.element.index) { offset, row in
                        if offset > 0 { SiteSettingsDivider() }
                        SiteSettingsRow(title: GoogleAccountText.title(index: row.index, email: row.account?.email),
                                        action: {
                                            close()
                                            windowModel.session.switchGoogleAccount(of: tab, to: row.index)
                                        }, icon: {
                                            Image(systemName: row.index == current ? "checkmark" : "person.crop.circle")
                                        }, accessory: {
                                            if let status = row.account.flatMap(GoogleAccountText.status(of:)) {
                                                Text(status).font(.system(size: 11)).foregroundStyle(.secondary)
                                            }
                                        })
                        .accessibilityAddTraits(row.index == current ? .isSelected : [])
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 300)
    }

    private func footnote(_ state: GoogleAccounts.ListState?) -> String {
        state == .unreadable
            ? localized("Arch couldn\u{2019}t read the account list, so only the numbers your pages used show.")
            : localized("Google links that name no account open in the checked account.")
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
