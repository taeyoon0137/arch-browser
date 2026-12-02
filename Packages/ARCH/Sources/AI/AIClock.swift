// Timing for user-supplied limits. Older supported runtimes convert a clock's absolute deadline to Int64 seconds; a duration at that boundary plus the current instant does not fit.
import Foundation

public enum AIClock {
    /// Saturates only at the duration's representable whole seconds, including rounded Double endpoints.
    public static func duration(seconds: Double) -> Duration {
        if seconds >= Double(Int64.max) { return .seconds(Int64.max) }
        if seconds <= Double(Int64.min) { return .seconds(Int64.min) }
        return .seconds(seconds)
    }

    /// Keeps the full requested wait while giving the runtime only nearby deadlines.
    public static func sleep(for duration: Duration) async throws {
        try await sleep(until: .now + duration)
    }

    /// One-day pieces keep each runtime deadline representable without limiting the total wait. Cancellation ends the current piece at once.
    public static func sleep(until deadline: ContinuousClock.Instant) async throws {
        try Task.checkCancellation()
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return }
            try await Task.sleep(for: min(remaining, .seconds(86_400)))
        }
    }
}
