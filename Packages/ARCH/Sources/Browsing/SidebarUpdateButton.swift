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

/// Relaunch to Update, above the bottom bar while an update is ready. Clicking it installs the update and relaunches Arch; otherwise the update installs when Arch quits.
struct SidebarUpdateButton: View {
    let update: ReadyAppUpdate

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
        .help(localized("Version \(update.version) is ready. Arch installs it when it relaunches or quits."))
        .accessibilityLabel(localized("Relaunch to Update"))
    }
}
