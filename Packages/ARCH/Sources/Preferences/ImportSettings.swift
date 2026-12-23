// Settings ▸ General ▸ Import: File ▸ Import from Browser… and File ▸ Import Bookmarks and History… at any time, with the browser import's step, Cancel, and outcome under them, as onboarding's import step shows them.
import AppKit
import Import
import SwiftUI

/// The Import group of Settings ▸ General. Each button shows its import's sheet on the Settings window; the import's sheet chooses each profile's Persona.
struct ImportSettings: View {
    @ObservedObject var imports: ImportController
    /// The Settings window, where the sheets attach.
    private var window: NSWindow? { PreferencesWindowController.shared.window }

    var body: some View {
        let status = BrowserImportStatus(imports.browserImportState)
        SettingsGroup(localized("Import")) {
            LabeledContent {
                Button(localized("Import from Browser\u{2026}")) {
                    if let window { imports.importFromBrowser(in: window) }
                }
                .disabled(imports.isImporting || !status.canStart)
            } label: {
                Text(localized("Other Browsers"))
                Text(localized("Bookmarks, Spaces, history, open tabs, cookies, and more from another browser on this Mac. Each profile goes to a Persona you choose."))
            }
            .settingsAnchor("general.importFromBrowser")
            if let text = status.text {
                LabeledContent {
                    if status.canCancel {
                        Button(localized("Cancel"), action: imports.cancelBrowserImport)
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if status.showsProgress {
                            ProgressView()
                                .controlSize(.small)
                        } else if status.isFailure {
                            Image(systemName: "exclamationmark.triangle")
                                .accessibilityHidden(true)
                        }
                        Text(text)
                    }
                    if !status.details.isEmpty {
                        Text(status.details.joined(separator: "\n"))
                    }
                }
                .settingsAnchor("general.importStatus")
            }
            LabeledContent {
                Button(localized("Choose Files\u{2026}")) {
                    if let window { imports.chooseFiles(in: window) }
                }
                .disabled(imports.isImporting || !status.canStart)
            } label: {
                Text(localized("Exported Files"))
                Text(localized("Bookmarks exported as HTML, JSON, or a property list, or a History database."))
            }
            .settingsAnchor("general.importFiles")
        }
    }
}
