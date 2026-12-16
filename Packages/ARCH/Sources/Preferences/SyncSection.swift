// Settings ▸ Sync uses only the account state and controls of this Mac's sync controller. Showing the page checks no account.
import AI
import Browsing
import Controls
import SwiftUI
import Sync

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

/// Settings ▸ Sync: the five choices of what syncs, which stay editable while sync is off; then the switch for this Mac with the account's state, the last sync, why sync is off, and the last error; then the deletion of the cloud data.
struct SyncSection: View {
    @ObservedObject var controller: SyncController
    @State private var confirmsDeletion = false

    var body: some View {
        let state = SyncSectionState(availability: controller.availability, checked: controller.hasCheckedAvailability,
                                     checking: controller.isCheckingAvailability, enabled: controller.isEnabled,
                                     deleting: controller.isDeletingCloudData, offReason: controller.offReason)
        SettingsPage(title: localized("Sync")) {
            SettingsGroup(localized("What Syncs"), footer: footer(state)) {
                choice("sync.sidebar", SyncChoiceLabels.sidebar, SyncChoiceLabels.sidebarDetail,
                       get: { controller.isSidebarEnabled }, set: { value in Task { await controller.setSidebarEnabled(value) } })
                choice("sync.settings", SyncChoiceLabels.settings, SyncChoiceLabels.settingsDetail,
                       get: { controller.isSettingsEnabled }, set: { value in Task { await controller.setSettingsEnabled(value) } })
                choice("sync.siteRules", SyncChoiceLabels.siteRules, SyncChoiceLabels.siteRulesDetail,
                       get: { controller.isSiteRulesEnabled }, set: { value in Task { await controller.setSiteRulesEnabled(value) } })
                choice("sync.openTabs", SyncChoiceLabels.openTabs, SyncChoiceLabels.openTabsDetail,
                       get: { controller.showRemoteTabs }, set: { value in controller.setShowRemoteTabs(value) })
                choice("sync.plugins", SyncChoiceLabels.plugins, SyncChoiceLabels.pluginsDetail,
                       get: { controller.isPluginsEnabled }, set: { value in Task { await controller.setPluginsEnabled(value) } })
            }
            // The choices belong to this Mac and change while sync is off too; only a deletion in progress holds them.
            .disabled(controller.isDeletingCloudData)
            SettingsGroup(localized("Sync This Mac")) {
                Toggle(localized("Sync This Mac"), isOn: Binding(get: { state.isOn }, set: { value in
                    Task { await controller.setEnabled(value) }
                }))
                .disabled(!state.canToggle)
                .settingsAnchor("sync.enabled")
                LabeledContent(localized("iCloud Account"), value: state.account)
                    .settingsAnchor("sync.account")
                LabeledContent(localized("Last Sync")) {
                    Text(controller.lastSync.map { $0.formatted(.dateTime.locale(AppLocale.current)) } ?? localized("Not Synced Yet"))
                        .textSelection(.enabled)
                }
                .settingsAnchor("sync.lastSync")
                if let explanation = state.explanation {
                    Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if let message = controller.lastError {
                    Text(message).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .settingsAnchor("sync.error")
                }
                if state.canPause {
                    Button(localized("Turn Off Sync on This Mac")) { Task { await controller.setEnabled(false) } }
                        .settingsAnchor("sync.turnOff")
                }
            }
            SettingsGroup(localized("iCloud Data")) {
                LabeledContent {
                    Button(localized("Delete iCloud Data…"), role: .destructive) { confirmsDeletion = true }
                        .disabled(!state.canDelete)
                        .windowCard(isPresented: $confirmsDeletion, card: {
                            .confirm(title: localized("Delete Arch’s iCloud Data?"),
                                     message: localized("This removes Arch’s synced data from iCloud and turns off sync on your Macs. Each Mac keeps its local sidebar and settings."),
                                     action: localized("Delete iCloud Data"), isDestructive: true, symbol: "icloud.slash")
                        }) { answer in
                            if answer?.isAction == true { Task { await controller.deleteCloudData() } }
                        }
                } label: {
                    Text(localized("Remove Arch\u{2019}s synced data from iCloud. Each Mac keeps its local sidebar and settings."))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .settingsAnchor("sync.deleteCloudData")
            }
        }
    }

    /// The footer of What Syncs: what turning a choice off keeps, and, while sync is off, that the choices wait for it.
    private func footer(_ state: SyncSectionState) -> String {
        state.isOn ? SyncChoiceLabels.explanation : SyncChoiceLabels.explanation + " " + localized("These choices take effect when sync is on.")
    }

    private func choice(_ anchor: String, _ title: String, _ detail: String, get: @escaping () -> Bool, set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: get, set: set)) {
            Text(title)
            Text(detail)
        }
        .settingsAnchor(anchor)
    }
}
