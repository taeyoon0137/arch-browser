// The sidebar row that offers an app update the updater downloaded and prepared in the background (`docs/updates.md`).
import Controls
import SwiftUI

/// An app update that is downloaded and ready to install: its version, and the action that installs it and relaunches Arch.
public struct ReadyAppUpdate {
    public let version: String
    public let install: () -> Void

    public init(version: String, install: @escaping () -> Void) {
        self.version = version
        self.install = install
    }
}

/// Relaunch to Update, above the bottom bar while an update is ready. Clicking it installs the update and relaunches Arch; otherwise the update installs when Arch quits. It stands out from the sidebar on the selected row's white fill with a soft shadow, stronger than a selected tab's.
struct SidebarUpdateButton: View {
    let update: ReadyAppUpdate
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: update.install) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text("Relaunch to Update", bundle: .module).font(.system(size: 14))
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(.archRow())
        .background {
            RoundedRectangle(cornerRadius: ArchRowSize.cornerRadius, style: .continuous)
                .fill(colors.rowSelectedFill(in: colorScheme))
                .shadow(color: ArchColor.shadow(colorScheme == .dark ? 0.35 : 0.14), radius: 4, y: 1)
        }
        .help(localized("Version \(update.version) is ready. Arch installs it when it relaunches or quits."))
        .accessibilityLabel(localized("Relaunch to Update"))
    }
}
