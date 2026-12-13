// Settings ▸ Sync uses only the account state and controls of this Mac's sync controller.
import AI
import Browsing
import SwiftUI
import Sync
import Browsing

/// What Settings ▸ Sync shows and allows, worked out from the sync controller's state.
struct SyncSectionState: Equatable {
    let isOn: Bool
    let canToggle: Bool
    let canDelete: Bool
    let account: String
    let explanation: String?
    let canPause: Bool

    init(availability: SyncAvailability.Status, checked: Bool, checking: Bool, enabled: Bool,
         deleting: Bool, offReason: SyncOffReason?) {
        if !checked {
            canPause = false
            isOn = false
            canToggle = !checking
            canDelete = false
            account = checking ? localized("Checking…") : localized("Not checked")
            explanation = checking ? nil : localized("Turn on sync to check this Mac’s iCloud account.")
        } else {
            switch availability {
            case .unavailable(let reason):
                canPause = enabled && !checking && !deleting
                isOn = false
                canToggle = false
                canDelete = false
                account = localized("Unavailable")
                explanation = reason.message
            case .available:
                canPause = false
                isOn = enabled
                canToggle = !checking && !deleting
                canDelete = enabled && !checking && !deleting
                account = localized("Available")
                explanation = offReason?.message
            }
        }
    }
}

/// Settings ▸ Sync: the iCloud sync switch with the account's state on one line, the choices of what syncs while sync is on, and, under Advanced, the deletion of the cloud data.
struct SyncSection: View {
    @ObservedObject var controller: SyncController
    @State private var confirmsDeletion = false

    var body: some View {
        let state = SyncSectionState(availability: controller.availability, checked: controller.hasCheckedAvailability,
                                     checking: controller.isCheckingAvailability, enabled: controller.isEnabled,
                                     deleting: controller.isDeletingCloudData, offReason: controller.offReason)
        Form {
            Section {
                Toggle(isOn: Binding(get: { state.isOn }, set: { value in
                    Task { await controller.setEnabled(value) }
                })) {
                    Text(localized("Sync this Mac"))
                    // The account's state and the last sync, as one secondary line.
                    Text(statusLine(state))
                }
                .disabled(!state.canToggle)
                if let explanation = state.explanation { Text(explanation).font(.callout).foregroundStyle(.secondary) }
                if let message = controller.lastError { Text(message).font(.callout).foregroundStyle(.secondary) }
                if state.canPause {
                    Button(localized("Turn Off Sync on This Mac")) { Task { await controller.setEnabled(false) } }
                }
                // The choices show only while sync is on, folded until the user opens them.
                if state.isOn {
                    DisclosureGroup(localized("Choose What Syncs")) {
                        Toggle(isOn: Binding(get: { controller.isSidebarEnabled }, set: { value in
                            Task { await controller.setSidebarEnabled(value) }
                        })) {
                            Text(SyncChoiceLabels.sidebar)
                            Text(SyncChoiceLabels.sidebarDetail)
                        }
                        Toggle(SyncChoiceLabels.settings, isOn: Binding(get: { controller.isSettingsEnabled }, set: { value in
                            Task { await controller.setSettingsEnabled(value) }
                        }))
                        Toggle(SyncChoiceLabels.siteRules, isOn: Binding(get: { controller.isSiteRulesEnabled }, set: { value in
                            Task { await controller.setSiteRulesEnabled(value) }
                        }))
                        Toggle(SyncChoiceLabels.openTabs, isOn: Binding(get: { controller.showRemoteTabs }, set: { value in
                            controller.setShowRemoteTabs(value)
                        }))
                        Toggle(SyncChoiceLabels.plugins, isOn: Binding(get: { controller.isPluginsEnabled }, set: { value in
                            Task { await controller.setPluginsEnabled(value) }
                        }))
                    }
                    .disabled(!state.canToggle)
                }
            } header: {
                SettingsIntro(symbol: "icloud", title: localized("Sync with iCloud"), message: localized("Keep your sidebar and settings the same on your Macs."))
            } footer: {
                formFootnote(SyncChoiceLabels.explanation)
            }
            AdvancedSection {
                Button(localized("Delete iCloud Data…"), role: .destructive) { confirmsDeletion = true }
                    .disabled(!state.canDelete)
                    .windowCard(isPresented: $confirmsDeletion, card: {
                        .confirm(title: localized("Delete Arch’s iCloud Data?"),
                                 message: localized("This removes Arch’s synced data from iCloud and turns off sync on your Macs. Each Mac keeps its local sidebar and settings."),
                                 action: localized("Delete iCloud Data"), isDestructive: true, symbol: "icloud.slash")
                    }) { answer in
                        if answer?.isAction == true { Task { await controller.deleteCloudData() } }
                    }
            }
        }
        .formStyle(.grouped)
        .frame(width: sectionWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "iCloud: Available · Last synced <date>", or "Not synced yet" before the first completed sync.
    private func statusLine(_ state: SyncSectionState) -> String {
        let account = localized("iCloud: \(state.account)")
        let last = controller.lastSync.map { localized("Last synced \($0.formatted(.dateTime.locale(AppLocale.current)))") } ?? localized("Not synced yet")
        return "\(account) \u{00B7} \(last)"
    }
}
