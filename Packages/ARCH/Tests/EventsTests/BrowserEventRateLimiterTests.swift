// The event rate: no cap by default; with caps an owner set, its runs within a minute for one subject and in all, runs past a cap not counted, other owners apart, and a reset.
import Foundation
import Testing
import Events

@Suite struct BrowserEventRateLimiterTests {
    @Test func allowsEveryRunWithoutCaps() {
        var limiter = BrowserEventRateLimiter()
        let start = Date()
        let subject = UUID()
        for _ in 0..<1_000 {
            #expect(limiter.admit("hook.a", subject: subject, at: start) == .allowed)
        }
    }

    @Test func capsAnOwnersRunsForOneSubjectAndInAllWithinAMinute() {
        let perSubject = 10, perOwner = 60
        var limiter = BrowserEventRateLimiter(runsPerSubject: perSubject, runsPerOwner: perOwner)
        let start = Date()
        let subject = UUID()
        for _ in 0..<perSubject {
            #expect(limiter.admit("hook.a", subject: subject, at: start) == .allowed)
        }
        #expect(limiter.admit("hook.a", subject: subject, at: start) == .overSubject)
        // Another owner counts apart.
        #expect(limiter.admit("plugin.b", subject: subject, at: start) == .allowed)
        for _ in perSubject..<perOwner {
            #expect(limiter.admit("hook.a", subject: UUID(), at: start) == .allowed)
        }
        #expect(limiter.admit("hook.a", subject: UUID(), at: start) == .overOwner)
        // Runs past the caps were not counted, so a minute after the first runs the owner runs again.
        #expect(limiter.admit("hook.a", subject: subject, at: start + BrowserEventRateLimiter.window) == .allowed)
        limiter.reset("plugin.b")
        for _ in 0..<perSubject {
            #expect(limiter.admit("plugin.b", subject: subject, at: start) == .allowed)
        }
    }
}
