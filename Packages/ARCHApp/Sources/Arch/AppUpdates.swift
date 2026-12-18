// Checks for and installs app updates with Sparkle, from the appcast and archives of the project's GitHub Releases (`docs/updates.md`).
// The app menu's Check for Updates… and Settings ▸ General's update controls connect to it. Besides Sparkle's daily checks, it checks in the background when Arch starts and becomes active, at most once in 15 minutes, and right away when a release notice arrives as a push (`AppUpdatePush`). An update that Sparkle downloads and prepares in the background goes to the sidebar's Relaunch to Update button instead of an alert.
import AppKit
import Foundation
import os
import Preferences
import Sparkle

/// Sparkle's standard updater and the controls Settings ▸ General shows for it. Info.plist turns automatic checks and background downloads on, sets the check interval, and turns off Sparkle's system profile, which the updater also turns off at start, so that a check sends no data about the Mac.
@MainActor final class AppUpdates {
    private static let log = Logger(subsystem: "xyz.taeyoon.arch", category: "Updates")
    /// The target of the app menu's Check for Updates…, which it validates.
    let controller: SPUStandardUpdaterController
    let controls: AppUpdateControls
    /// Sparkle holds its delegate weakly.
    private let readyDelegate: UpdateReadyDelegate
    /// The release notice's subscription, in a build entitled to Arch's CloudKit container and push.
    private let push: AppUpdatePush?
    private var observations: [NSKeyValueObservation] = []
    private var activation: NSObjectProtocol?

    /// Only an app bundle whose Info.plist names the feed and the public key that the archives' signatures are checked with has an updater. A build run outside a bundle, or a bundle made without the key, has none, so Sparkle shows no error that it cannot start.
    /// `onUpdateReady` is called with the version of an update that is downloaded and ready, and the block that installs it and relaunches Arch; the app shows it in the sidebar. It is set before the updater starts, so that an update prepared by the launch check reaches it rather than Sparkle's alert. `remoteNotifications` is the app's registration, which the release notice shares with sync.
    init?(remoteNotifications: RemoteNotificationRegistration,
          onUpdateReady: @escaping (String, @escaping () -> Void) -> Void) {
        let bundle: Bundle = .main
        guard bundle.bundleURL.pathExtension == "app",
              (bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String)?.isEmpty == false,
              (bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)?.isEmpty == false else { return nil }
        let readyDelegate = UpdateReadyDelegate()
        readyDelegate.onReady = onUpdateReady
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: readyDelegate, userDriverDelegate: nil)
        let updater = controller.updater
        updater.sendsSystemProfile = false
        let controls = AppUpdateControls(automaticallyChecks: updater.automaticallyChecksForUpdates, canCheckNow: updater.canCheckForUpdates,
                                         lastCheck: updater.lastUpdateCheckDate)
        controls.setAutomaticallyChecks = { updater.automaticallyChecksForUpdates = $0 }
        controls.checkNow = { controller.checkForUpdates(nil) }
        self.controller = controller
        self.controls = controls
        self.readyDelegate = readyDelegate
        let push = AppUpdatePush(registration: remoteNotifications)
        self.push = push
        push?.setActive(updater.automaticallyChecksForUpdates)
        // Sparkle changes both on the main thread. A check that ends makes checking possible again, and it has then set the last check's date, which is not observable itself.
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { updater, _ in
                MainActor.assumeIsolated {
                    controls.canCheckNow = updater.canCheckForUpdates
                    controls.lastCheck = updater.lastUpdateCheckDate
                }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { updater, _ in
                MainActor.assumeIsolated {
                    controls.automaticallyChecks = updater.automaticallyChecksForUpdates
                    push?.setActive(updater.automaticallyChecksForUpdates)
                }
            },
        ]
        // Sparkle recommends a launch check right after the updater starts, before its own cycle begins in the next run loop.
        checkInBackgroundIfDue()
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkInBackgroundIfDue() }
        }
    }

    /// Starts a background check right away for a release notice, skipping the 15-minute limit, while automatic checks are on and nothing holds the updater. Any other remote notification is sync's, whose engine handles it itself.
    func handleRemoteNotification(_ userInfo: [String: Any]) {
        guard push != nil, AppUpdatePush.isReleaseNotice(userInfo) else { return }
        let updater = controller.updater
        let decision = ReleaseNotice.decision(automaticallyChecks: updater.automaticallyChecksForUpdates, sessionInProgress: updater.sessionInProgress)
        Self.log.notice("Release notice: \(decision.summary, privacy: .public)")
        guard decision == .check else { return }
        updater.checkForUpdatesInBackground()
    }

    /// Starts a background check, which shows nothing and downloads an update it finds as a scheduled check does, while automatic checks are on, no check or prepared update holds the updater, and `UpdateCheckThrottle` allows one.
    private func checkInBackgroundIfDue() {
        let updater = controller.updater
        guard updater.automaticallyChecksForUpdates, !updater.sessionInProgress,
              UpdateCheckThrottle.allowsCheck(lastCheck: updater.lastUpdateCheckDate, now: Date()) else { return }
        updater.checkForUpdatesInBackground()
    }
}

/// Takes over an update that Sparkle downloaded in the background and prepared to install on quit, so that Sparkle shows no alert for it. The update still installs when Arch quits; the immediate installation block installs it and relaunches Arch now.
@MainActor private final class UpdateReadyDelegate: NSObject, SPUUpdaterDelegate {
    var onReady: ((String, @escaping () -> Void) -> Void)?

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        guard let onReady else { return false }
        onReady(item.displayVersionString, immediateInstallHandler)
        return true
    }
}
