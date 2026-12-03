// The remembered zoom factors, keyed by site as `SiteEquivalents` names it, and the keys from before sites were named.
@testable import Browsing
import Testing

struct SiteZoomTests {
    @Test func aPageReadsItsSitesFactorThenItsOwnHostsFromBefore() {
        let factors = ["example.com": 1.5, "www.example.com": 2, "app.slack.com": 1.25, "mail.example.com": 0.75]
        #expect(BrowserSession.zoomFactor(forHost: "www.example.com", in: factors) == 1.5)
        #expect(BrowserSession.zoomFactor(forHost: "app.slack.com", in: factors) == 1.25)
        #expect(BrowserSession.zoomFactor(forHost: "api.slack.com", in: factors) == nil)
        #expect(BrowserSession.zoomFactor(forHost: "mail.example.com", in: factors) == 0.75)
        #expect(BrowserSession.zoomFactor(forHost: "a.example.com", in: factors) == nil)
    }

    @Test func aChangeKeepsOneKeyPerSiteAndLeavesOtherSubdomains() {
        let before = ["www.example.com": 2, "example.com": 1.5, "app.slack.com": 1.25, "mail.example.com": 0.75]
        let after = BrowserSession.zoomFactors(before, setting: 1.1, forHost: "WWW.Example.com")
        #expect(after == ["example.com": 1.1, "app.slack.com": 1.25, "mail.example.com": 0.75])
        let slack = BrowserSession.zoomFactors(after, setting: 0.9, forHost: "api.slack.com")
        #expect(slack == ["example.com": 1.1, "api.slack.com": 0.9, "mail.example.com": 0.75])
        #expect(BrowserSession.zoomFactor(forHost: "app.slack.com", in: slack) == 0.9)
        let reset = BrowserSession.zoomFactors(slack, setting: 1, forHost: "app.slack.com")
        #expect(reset == ["example.com": 1.1, "mail.example.com": 0.75])
    }
}
