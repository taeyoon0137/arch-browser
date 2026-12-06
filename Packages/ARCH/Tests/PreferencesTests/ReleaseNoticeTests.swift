// A release notice wakes Arch to check for an update; sync's pushes and builds without CloudKit and push leave it alone (`docs/updates.md`, Release notice).
import Testing
@testable import Preferences

@Suite struct ReleaseNoticeTests {
    @Test func onlyTheReleaseSubscriptionIsANotice() {
        #expect(ReleaseNotice.isNotice(subscriptionID: "arch-release"))
        #expect(!ReleaseNotice.isNotice(subscriptionID: nil))
        #expect(!ReleaseNotice.isNotice(subscriptionID: "com.apple.coredata.cloudkit.private.subscription"))
        #expect(!ReleaseNotice.isNotice(subscriptionID: "Arch-Release"))
    }

    @Test func aBuildNeedsCloudKitArchsContainerAndPush() {
        let container = [ReleaseNotice.containerIdentifier]
        #expect(ReleaseNotice.isEntitled(services: ["CloudKit"], containers: container, pushEnvironment: "production"))
        #expect(!ReleaseNotice.isEntitled(services: nil, containers: nil, pushEnvironment: nil))
        #expect(!ReleaseNotice.isEntitled(services: ["CloudDocuments"], containers: container, pushEnvironment: "production"))
        #expect(!ReleaseNotice.isEntitled(services: ["CloudKit"], containers: ["iCloud.example.other"], pushEnvironment: "production"))
        #expect(!ReleaseNotice.isEntitled(services: ["CloudKit"], containers: container, pushEnvironment: nil))
        #expect(!ReleaseNotice.isEntitled(services: ["CloudKit"], containers: container, pushEnvironment: ""))
    }

    @Test func aNoticeChecksOnlyWhileAutomaticChecksAreOnAndTheUpdaterIsFree() {
        #expect(ReleaseNotice.allowsCheck(automaticallyChecks: true, sessionInProgress: false))
        #expect(!ReleaseNotice.allowsCheck(automaticallyChecks: false, sessionInProgress: false))
        #expect(!ReleaseNotice.allowsCheck(automaticallyChecks: true, sessionInProgress: true))
    }

    @Test func aSkippedNoticeNamesItsReason() {
        #expect(ReleaseNotice.decision(automaticallyChecks: true, sessionInProgress: false) == .check)
        #expect(ReleaseNotice.decision(automaticallyChecks: false, sessionInProgress: false) == .skipAutomaticChecksOff)
        #expect(ReleaseNotice.decision(automaticallyChecks: false, sessionInProgress: true) == .skipAutomaticChecksOff)
        #expect(ReleaseNotice.decision(automaticallyChecks: true, sessionInProgress: true) == .skipSessionInProgress)
        #expect(ReleaseNotice.Decision.skipAutomaticChecksOff.summary.contains("automatic checks are off"))
    }

    @MainActor @Test func registrationLastsWhileEitherClientNeedsIt() {
        var calls: [String] = []
        let registration = RemoteNotificationRegistration(register: { calls.append("register") }, unregister: { calls.append("unregister") })
        registration.set(.sync, needs: false)
        #expect(calls.isEmpty)
        registration.set(.releaseNotice, needs: true)
        registration.set(.sync, needs: true)
        #expect(calls == ["register"])
        registration.set(.sync, needs: false)
        #expect(calls == ["register"])
        registration.set(.releaseNotice, needs: true)
        registration.set(.releaseNotice, needs: false)
        #expect(calls == ["register", "unregister"])
        registration.set(.sync, needs: true)
        #expect(calls == ["register", "unregister", "register"])
    }
}
