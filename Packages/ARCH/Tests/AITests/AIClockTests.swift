import Foundation
import Testing
@testable import AI

@MainActor @Suite struct AIClockTests {
    @Test func aMaximumDurationWaitCancelsWithoutOverflowingTheClock() async {
        let maximum = AIClock.duration(seconds: Double.greatestFiniteMagnitude)
        #expect(maximum == .seconds(Int64.max))
        for absolute in [false, true] {
            var began = false
            let wait = Task {
                began = true
                if absolute { try await AIClock.sleep(until: .now + maximum) }
                else { try await AIClock.sleep(for: maximum) }
            }
            while !began { await Task.yield() }
            wait.cancel()
            do {
                try await wait.value
                Issue.record("The maximum duration wait should end only by cancellation.")
            } catch {
                #expect(error is CancellationError)
            }
        }
    }
}
