// Checks for and installs app updates with Sparkle, from the appcast and archives of the project's GitHub Releases (`docs/updates.md`).
// The app menu's Check for Updates… and Settings ▸ General's update controls connect to it. Besides Sparkle's daily checks, it checks in the background when Arch starts and becomes active, at most once in 15 minutes, and right away when a release notice arrives as a push (`AppUpdatePush`). An update that Sparkle downloads and prepares in the background goes to the sidebar's Relaunch to Update button instead of an alert. It installs when Arch quits; one whose installer has not finished by the next launch is applied then (`PreparedUpdateDriver`).
import AppKit
import Foundation
import os
import Preferences
import Sparkle

/// Sparkle's standard updater and the controls Settings ▸ General shows for it. Info.plist turns automatic checks and background downloads on, sets the check interval, and turns off Sparkle's system profile, which the updater also turns off at start, so that a check sends no data about the Mac.
@MainActor final class AppUpdates {
    private static let log = Logger(subsystem: "xyz.taeyoon.arch", category: "Updates")
    private let updater: SPUUpdater
    /// The target of the app menu's Check for Updates…, which it validates.
    let menuTarget: UpdateMenuTarget
    let controls: AppUpdateControls
    /// Sparkle holds its delegate weakly.
    private let readyDelegate: UpdateReadyDelegate
    /// The release notice's subscription, in a build entitled to Arch's CloudKit container and push.
    private let push: AppUpdatePush?
    private var observations: [NSKeyValueObservation] = []
    private var activation: NSObjectProtocol?
    /// Set when an update that was ready before this launch is not installed yet, so its installer may still run.
    private let wasPrepared: Bool
    private var installerAskedToQuit = false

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
        let preparedBuild = PreparedUpdateRecord.take(running: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        let wasPrepared = preparedBuild != nil
        let driver = PreparedUpdateDriver(hostBundle: bundle, delegate: nil)
        readyDelegate.onCycleFinished = { [weak driver] in driver?.endLaunchCheck() }
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: readyDelegate)
        do {
            try updater.start()
        } catch {
            Self.log.error("The updater did not start: \(error.localizedDescription, privacy: .public)")
        }
        updater.sendsSystemProfile = false
        let controls = AppUpdateControls(automaticallyChecks: updater.automaticallyChecksForUpdates, canCheckNow: updater.canCheckForUpdates,
                                         lastCheck: updater.lastUpdateCheckDate)
        controls.setAutomaticallyChecks = { updater.automaticallyChecksForUpdates = $0 }
        controls.checkNow = { updater.checkForUpdates() }
        self.updater = updater
        self.wasPrepared = wasPrepared
        menuTarget = UpdateMenuTarget(updater: updater)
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
        if let preparedBuild, updater.automaticallyChecksForUpdates, !updater.sessionInProgress {
            // The check asks for an installer that still holds the update first, and gets the update again when its installer is gone.
            Self.log.notice("An update was ready when Arch last quit and is not installed")
            driver.appliesPreparedUpdate(build: preparedBuild)
            updater.checkForUpdatesInBackground()
        } else {
            checkInBackgroundIfDue()
        }
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkInBackgroundIfDue() }
        }
    }

    /// Starts a background check right away for a release notice, skipping the 15-minute limit, while automatic checks are on and nothing holds the updater. Any other remote notification is sync's, whose engine handles it itself.
    func handleRemoteNotification(_ userInfo: [String: Any]) {
        guard push != nil, AppUpdatePush.isReleaseNotice(userInfo) else { return }
        let decision = ReleaseNotice.decision(automaticallyChecks: updater.automaticallyChecksForUpdates, sessionInProgress: updater.sessionInProgress)
        Self.log.notice("Release notice: \(decision.summary, privacy: .public)")
        guard decision == .check else { return }
        updater.checkForUpdatesInBackground()
    }

    /// Notes who asks Arch to quit. An installer that the previous quit left unfinished quits the Arch it finds running when it goes on, and opens it again only if this launch asked it to in time.
    func noteQuitRequest() {
        let sender = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        installerAskedToQuit = wasPrepared && sender.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier } == "org.sparkle-project.Sparkle.Updater"
    }

    /// Opens Arch again after such an installer quit it, once the new build is in place or 10 seconds have passed. It happens once: the next launch has no record of a prepared update.
    func reopenAfterInstaller() {
        guard installerAskedToQuit, let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else { return }
        Self.log.notice("An installer from before the launch quit Arch, which opens again")
        let script = """
        i=0
        while [ $i -lt 50 ] && { kill -0 "$1" 2>/dev/null || [ "$(/usr/bin/plutil -extract CFBundleVersion raw "$2/Contents/Info.plist" 2>/dev/null)" = "$3" ]; }; do
          sleep 0.2
          i=$((i + 1))
        done
        exec /usr/bin/open "$2"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath, build]
        do { try process.run() } catch { Self.log.error("Arch did not open again: \(error.localizedDescription, privacy: .public)") }
    }

    /// Starts a background check, which shows nothing and downloads an update it finds as a scheduled check does, while automatic checks are on, no check or prepared update holds the updater, and `UpdateCheckThrottle` allows one.
    private func checkInBackgroundIfDue() {
        guard updater.automaticallyChecksForUpdates, !updater.sessionInProgress,
              UpdateCheckThrottle.allowsCheck(lastCheck: updater.lastUpdateCheckDate, now: Date()) else { return }
        updater.checkForUpdatesInBackground()
    }
}

/// Takes over an update that Sparkle downloaded in the background and prepared to install on quit, so that Sparkle shows no alert for it. The update still installs when Arch quits; the immediate installation block installs it and relaunches Arch now.
@MainActor private final class UpdateReadyDelegate: NSObject, SPUUpdaterDelegate {
    var onReady: ((String, @escaping () -> Void) -> Void)?
    /// Called when a check and all that followed from it ends.
    var onCycleFinished: (() -> Void)?

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        onCycleFinished?()
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        guard let onReady else { return false }
        PreparedUpdateRecord.save(build: item.versionString)
        onReady(item.displayVersionString, immediateInstallHandler)
        return true
    }
}

/// The build of an update that is ready to install on quit, kept across launches, so that a launch that finds the older build running still knows about it.
private enum PreparedUpdateRecord {
    private static let defaultsKey = "ARCHPreparedUpdateBuild"

    static func save(build: String) { UserDefaults.standard.set(build, forKey: defaultsKey) }

    /// The build of the update that was ready when Arch last ran, if it is newer than `build`. The record goes away with the answer, so a launch acts on it once, whatever comes of it.
    static func take(running build: String?) -> String? {
        defer { UserDefaults.standard.removeObject(forKey: defaultsKey) }
        guard let build, let prepared = UserDefaults.standard.string(forKey: defaultsKey),
              SUStandardVersionComparator.default.compareVersion(build, toVersion: prepared) == .orderedAscending else { return nil }
        return prepared
    }
}

/// Sparkle's standard windows, except that an update that was ready before the launch, and whose installer still runs, is applied without a question, and that nothing shows when that fails: the running version goes on, with a line in the log.
/// Only that build counts, in the first seconds of a launch and until the launch check ends or the user checks for updates. Any other update, and every error after that, is Sparkle's to show, so that Arch never restarts while the user works in it.
@MainActor private final class PreparedUpdateDriver: SPUStandardUserDriver {
    private static let log = Logger(subsystem: "xyz.taeyoon.arch", category: "Updates")
    private static let launchInterval: TimeInterval = 5
    private var deadline: Date?
    /// The build that was ready before the launch, while the launch check may still apply it.
    private var preparedBuild: String?
    private var isLaunching: Bool { preparedBuild != nil && deadline.map { Date() < $0 } ?? false }

    /// Applies the update to `build` that an installer still holds, if the check that starts now finds it.
    func appliesPreparedUpdate(build: String) {
        preparedBuild = build
        deadline = Date().addingTimeInterval(Self.launchInterval)
    }

    /// Ends the launch's handling, when its check ends or gives way to an update or a check that is the user's to see.
    func endLaunchCheck() {
        preparedBuild = nil
        deadline = nil
    }

    override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        endLaunchCheck()
        super.showUserInitiatedUpdateCheck(cancellation: cancellation)
    }

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard isLaunching, state.stage == .installing, !state.userInitiated, appcastItem.versionString == preparedBuild else {
            endLaunchCheck()
            return super.showUpdateFound(with: appcastItem, state: state, reply: reply)
        }
        Self.log.notice("Applying the update to \(appcastItem.versionString, privacy: .public) that was ready before the launch")
        reply(.install)
    }

    override func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        guard !isLaunching else { return }
        super.showInstallingUpdate(withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication)
    }

    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        guard isLaunching else { return super.showUpdaterError(error, acknowledgement: acknowledgement) }
        endLaunchCheck()
        Self.log.error("The update was not applied at launch: \(error.localizedDescription, privacy: .public)")
        acknowledgement()
    }
}

/// Check for Updates… in the app menu, which is off while the updater cannot check.
@MainActor final class UpdateMenuTarget: NSObject, NSMenuItemValidation {
    private let updater: SPUUpdater

    init(updater: SPUUpdater) { self.updater = updater }

    @objc func checkForUpdates(_ sender: Any?) { updater.checkForUpdates() }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { updater.canCheckForUpdates }
}
