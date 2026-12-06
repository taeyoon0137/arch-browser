// Wakes Arch to check for an update when a release is published (`docs/updates.md`, Release notice). The release workflow saves the `latest` record of the record type `ArchRelease` in the public database of Arch's CloudKit container, and a query subscription on that type sends a silent push. The push only starts Sparkle's background check; Sparkle still finds, downloads, and verifies the update from the GitHub release.
import CloudKit
import Foundation
import os
import Preferences
import Security

/// The release notice's subscription and its share of the app's remote notification registration. Only a build whose entitlements name Arch's container with CloudKit and a push environment has one, so a local build creates no CloudKit object and shows no error.
@MainActor final class AppUpdatePush {
    private static let log = Logger(subsystem: "xyz.taeyoon.arch", category: "Updates")
    private let registration: RemoteNotificationRegistration
    /// True once the subscription exists for this launch's iCloud account.
    private var subscribed = false
    private var subscribing = false

    init?(registration: RemoteNotificationRegistration) {
        guard ReleaseNotice.isEntitled(services: Self.entitlement("com.apple.developer.icloud-services") as? [String],
                                       containers: Self.entitlement("com.apple.developer.icloud-container-identifiers") as? [String],
                                       pushEnvironment: Self.entitlement("com.apple.developer.aps-environment") as? String) else { return nil }
        self.registration = registration
    }

    /// Registers for remote notifications and saves the subscription while automatic checks are on; otherwise gives up this share of the registration. The subscription stays saved; without the registration its pushes do not reach Arch.
    func setActive(_ active: Bool) {
        registration.set(.releaseNotice, needs: active)
        if active { subscribeIfNeeded() }
    }

    /// The CloudKit subscription that sent a remote notification, or nil for a push that is not CloudKit's.
    static func subscriptionID(_ userInfo: [String: Any]) -> String? {
        CKNotification(fromRemoteNotificationDictionary: userInfo)?.subscriptionID
    }

    /// Whether a remote notification is the release notice.
    static func isReleaseNotice(_ userInfo: [String: Any]) -> Bool {
        ReleaseNotice.isNotice(subscriptionID: subscriptionID(userInfo))
    }

    /// Saves the subscription once, unless the public database already has it. Failures, such as no iCloud account or a record type that does not exist yet, stay quiet in the log; the next launch or turning automatic checks on tries again.
    private func subscribeIfNeeded() {
        guard !subscribed, !subscribing else { return }
        subscribing = true
        let database = CKContainer(identifier: ReleaseNotice.containerIdentifier).publicCloudDatabase
        Task { @MainActor in
            defer { subscribing = false }
            do {
                _ = try await database.subscription(for: ReleaseNotice.subscriptionID)
                subscribed = true
                return
            } catch let error as CKError where error.code == .unknownItem {
                // Not saved yet.
            } catch {
                Self.log.info("The release notice subscription could not be read: \(String(describing: error), privacy: .public)")
                return
            }
            let subscription = CKQuerySubscription(recordType: ReleaseNotice.recordType, predicate: NSPredicate(value: true),
                                                   subscriptionID: ReleaseNotice.subscriptionID,
                                                   options: [.firesOnRecordCreation, .firesOnRecordUpdate])
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            do {
                _ = try await database.save(subscription)
                subscribed = true
            } catch {
                Self.log.error("The release notice subscription could not be saved: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Reads an entitlement from this process's code signature.
    private static func entitlement(_ key: String) -> Any? {
        guard let task = SecTaskCreateFromSelf(nil) else { return nil }
        return SecTaskCopyValueForEntitlement(task, key as CFString, nil)
    }
}
