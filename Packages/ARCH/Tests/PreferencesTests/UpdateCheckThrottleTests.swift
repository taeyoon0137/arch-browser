// Arch adds a background update check when it starts and becomes active, at most once in 15 minutes since the updater's last check (`docs/updates.md`).
import Foundation
import Testing
@testable import Preferences

@Suite struct UpdateCheckThrottleTests {
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    @Test func anUpdaterThatNeverCheckedChecks() {
        #expect(UpdateCheckThrottle.allowsCheck(lastCheck: nil, now: now))
    }

    @Test func aCheckWithinFifteenMinutesWaits() {
        #expect(!UpdateCheckThrottle.allowsCheck(lastCheck: now, now: now))
        #expect(!UpdateCheckThrottle.allowsCheck(lastCheck: now.addingTimeInterval(-14 * 60), now: now))
    }

    @Test func fifteenMinutesAfterTheLastCheckItChecksAgain() {
        #expect(UpdateCheckThrottle.allowsCheck(lastCheck: now.addingTimeInterval(-15 * 60), now: now))
        #expect(UpdateCheckThrottle.allowsCheck(lastCheck: now.addingTimeInterval(-3 * 3600), now: now))
    }

    @Test func aLastCheckInTheFutureDoesNotBlockChecks() {
        #expect(UpdateCheckThrottle.allowsCheck(lastCheck: now.addingTimeInterval(60), now: now))
    }
}
