// Settings ▸ General: the default browser, the app's language, downloads, sound effects, update checks, and the way into Copy Page Address (`CopyPageAddressPage.swift`). Tabs & Appearance has its own file (`TabsAndAppearancePage.swift`).
import AI
import AppKit
import ARCHEngine
import Browsing
import Controls
import Import
import SwiftUI

/// A grouped form's footer is trailing-aligned, primary, and sometimes cut to one line by default.
func formFootnote(_ text: String) -> some View {
    Text(text)
        .font(.callout)
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
}

/// Settings ▸ General: the default browser and the language Arch uses from its next launch, where downloads go, sound effects, update checks while there is an updater, and, with a session, the way into Copy Page Address.
struct GeneralPage: View {
    let updates: AppUpdateControls?
    /// The imports, which the Import group starts; nil leaves the group out.
    let imports: ImportController?
    /// Whether the session's plugins exist, without which Sharing has nothing to open.
    let offersSharing: Bool
    @State private var isDefaultBrowser = DefaultBrowser.isDefault
    @AppStorage(BrowserSession.downloadsFolderKey) private var downloadsFolderPath: String?
    @AppStorage(BrowserSession.asksWhereToSaveDownloadsKey) private var asksWhereToSaveDownloads = false
    @AppStorage(SoundEffects.defaultsKey) private var playsSoundEffects = SoundEffects.enabledByDefault
    /// The language choice, nil for the system's, and the one the window opened with, which the running app still uses.
    @State private var language = LanguageSetting().chosen
    @State private var languageAtOpen = LanguageSetting().chosen

    var body: some View {
        SettingsPage(title: localized("General")) {
            SettingsGroup(localized("Browser and Language")) {
                LabeledContent {
                    if isDefaultBrowser {
                        Text("Arch", bundle: .module)
                    } else {
                        Button(localized("Set as Default\u{2026}")) {
                            DefaultBrowser.makeDefault { isDefaultBrowser = DefaultBrowser.isDefault }
                        }
                        .disabled(!DefaultBrowser.canBecomeDefault)
                    }
                } label: {
                    Text(localized("Default Browser"))
                    if isDefaultBrowser { Text(localized("Arch opens web links from other apps.")) }
                }
                .settingsAnchor("general.defaultBrowser")
                Picker(selection: Binding(get: { language }, set: { language = $0; LanguageSetting().choose($0) })) {
                    Text(localized("System (Default)")).tag(String?.none)
                    ForEach(LanguageSetting.languages, id: \.self) { code in
                        Text(verbatim: LanguageSetting.name(of: code)).tag(Optional(code))
                    }
                } label: {
                    Text(localized("Language"))
                    Text(localized("Arch uses this language the next time it opens."))
                }
                .settingsAnchor("general.language")
                // A choice applies from the next launch; only an app bundle can open itself again.
                if language != languageAtOpen, DefaultBrowser.canBecomeDefault {
                    HStack {
                        Spacer()
                        Button(localized("Relaunch")) { LanguageSetting.relaunch() }
                    }
                    .settingsAnchor("general.relaunch")
                }
            }
            SettingsGroup(localized("Downloads")) {
                LabeledContent(localized("Save Downloads To")) {
                    HStack(spacing: 6) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: downloadsFolder.path))
                            .resizable()
                            .frame(width: 16, height: 16)
                            .accessibilityHidden(true)
                        Text(FileManager.default.displayName(atPath: downloadsFolder.path))
                        Button(localized("Choose\u{2026}"), action: chooseDownloadsFolder)
                    }
                }
                .settingsAnchor("general.downloadsFolder")
                Toggle(localized("Ask Where to Save Each Download"), isOn: $asksWhereToSaveDownloads)
                    .settingsAnchor("general.askWhereToSave")
            }
            if let imports {
                ImportSettings(imports: imports)
            }
            SettingsGroup(localized("Sound")) {
                Toggle(isOn: $playsSoundEffects) {
                    Text(localized("Play Sound Effects"))
                    if SoundEffects.followsSystem() {
                        Text(localized("Also follows macOS\u{2019}s \u{201C}Play user interface sound effects\u{201D} setting."))
                    }
                }
                .settingsAnchor("general.soundEffects")
            }
            if let updates {
                UpdatesSettings(controls: updates)
            }
            if offersSharing {
                SettingsGroup(localized("Sharing")) {
                    SettingsNavigationRow(title: localized("Copy Page Address"), detail: localized("Choose how Arch copies a page\u{2019}s address."), route: .copyPageAddress)
                        .settingsAnchor("general.copyPageAddress")
                }
            }
        }
        // The system's confirmation and System Settings can change the default browser while the window is open.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            isDefaultBrowser = DefaultBrowser.isDefault
        }
        // An agent's settings tools can choose the language while the window is open.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            let chosen = LanguageSetting().chosen
            if chosen != language { language = chosen }
        }
    }

    /// The saved folder, or the user's Downloads folder when none is saved or the saved one is gone, as the session reads it. The saved path stays as it is.
    private var downloadsFolder: URL {
        var isDirectory: ObjCBool = false
        if let path = downloadsFolderPath, FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    private func chooseDownloadsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = downloadsFolder
        panel.prompt = localized("Choose")
        let finish = { (response: NSApplication.ModalResponse) in
            if response == .OK, let url = panel.url { downloadsFolderPath = url.path }
        }
        if let window = PreferencesWindowController.shared.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}

/// The updater's state and actions, which the app shell connects to Sparkle so that this module does not depend on it (`docs/updates.md`).
@MainActor public final class AppUpdateControls: ObservableObject {
    /// Whether the updater checks on its own, once a day, when Arch starts or becomes active, and when a release notice arrives, and downloads updates in the background.
    @Published public var automaticallyChecks: Bool
    /// False while a check or an update is in progress.
    @Published public var canCheckNow: Bool
    @Published public var lastCheck: Date?
    public var setAutomaticallyChecks: (Bool) -> Void = { _ in }
    /// Checks at once, showing what it finds, also when it finds no update.
    public var checkNow: () -> Void = {}

    public init(automaticallyChecks: Bool, canCheckNow: Bool, lastCheck: Date?) {
        self.automaticallyChecks = automaticallyChecks
        self.canCheckNow = canCheckNow
        self.lastCheck = lastCheck
    }
}

/// Limits the background checks Arch adds when it starts and becomes active to one in `interval` since the updater's last check of any kind, which the updater records when a check starts (`docs/updates.md`).
public enum UpdateCheckThrottle {
    public static let interval: TimeInterval = 15 * 60

    public static func allowsCheck(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        let elapsed = now.timeIntervalSince(lastCheck)
        // A last check in the future is bogus, as the updater also treats it.
        return elapsed >= interval || elapsed < 0
    }
}

/// Settings ▸ General's updates: automatic checks and when the last check was. Settings ▸ About Arch shows the running version with Check for Updates.
private struct UpdatesSettings: View {
    @ObservedObject var controls: AppUpdateControls

    var body: some View {
        SettingsGroup(localized("Updates")) {
            Toggle(localized("Check for Updates Automatically"), isOn: Binding(get: { controls.automaticallyChecks }, set: { controls.setAutomaticallyChecks($0) }))
                .settingsAnchor("general.automaticUpdates")
            // The time for a check today, and the date too for an earlier one.
            if let lastCheck = controls.lastCheck {
                LabeledContent(localized("Last Checked")) {
                    Text(Calendar.current.isDateInToday(lastCheck)
                         ? AppLocale.string(from: lastCheck, date: .omitted, time: .shortened)
                         : AppLocale.string(from: lastCheck, date: .abbreviated, time: .shortened))
                        .textSelection(.enabled)
                }
                .settingsAnchor("general.lastChecked")
            }
        }
    }
}

/// Whether Arch opens web links from other apps, as Launch Services reports. Only an app bundle can register, and the system asks the user to confirm. Registering `http` covers `https` as well.
public enum DefaultBrowser {
    public static var canBecomeDefault: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    public static var isDefault: Bool {
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { return false }
        return handler.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    /// Calls `completion` on the main queue once the user answers the system's confirmation.
    public static func makeDefault(completion: @escaping () -> Void = {}) {
        guard canBecomeDefault else { return }
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: "http") { _ in
            DispatchQueue.main.async(execute: completion)
        }
    }
}
