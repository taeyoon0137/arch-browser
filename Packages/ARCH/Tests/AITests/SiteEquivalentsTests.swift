// The one list of hosts that count as one site, and how hosts compare as sites.
import Foundation
import Testing
@testable import AI

struct SiteEquivalentsTests {
    @Test func subdomainsAreDifferentSites() {
        #expect(!SiteEquivalents.areSameSite("a.example.com", "b.example.com"))
        #expect(!SiteEquivalents.areSameSite("example.com", "docs.example.com"))
        #expect(!SiteEquivalents.areSameSite("slack.com", "app.slack.com"))
        #expect(!SiteEquivalents.areSameSite("slack.com", "api.slack.com"))
        #expect(!SiteEquivalents.areSameSite("files.slack.com", "app.slack.com"))
    }

    @Test func onlyTheListedSlackHostsShareASite() {
        #expect(SiteEquivalents.groups == [["api.slack.com", "app.slack.com"]])
        #expect(SiteEquivalents.areSameSite("api.slack.com", "app.slack.com"))
        #expect(SiteEquivalents.areSameSite("APP.Slack.com.", "api.slack.com"))
        #expect(SiteEquivalents.canonicalSite(for: "app.slack.com") == "api.slack.com")
        #expect(SiteEquivalents.canonicalSite(for: "slack.com") == "slack.com")
    }

    @Test func hostsCompareWithoutCaseBracketsTrailingDotsOrWWW() {
        #expect(SiteEquivalents.normalizedHost("WWW.Example.ORG.") == "example.org")
        #expect(SiteEquivalents.normalizedHost("[::1]") == "::1")
        #expect(SiteEquivalents.normalizedHost("www.") == "www")
        #expect(SiteEquivalents.normalizedHost("www.www.Example.org") == "example.org")
        #expect(SiteEquivalents.normalizedHost("www.www.") == "www")
        for host in ["www.www.example.org", "WWW.example.org.", "[::1]", "www.", "www.www.", "app.slack.com"] {
            let once = SiteEquivalents.normalizedHost(host)
            #expect(SiteEquivalents.normalizedHost(once) == once)
        }
        #expect(SiteEquivalents.areSameSite("www.example.org", "example.org"))
        #expect(SiteEquivalents.canonicalSite(of: URL(string: "https://App.Slack.com/client")!) == "api.slack.com")
        #expect(SiteEquivalents.canonicalSite(of: URL(string: "file:///tmp/a.html")!) == nil)
    }

    @Test func eachListedHostIsWrittenAsComparedAndInOneGroup() {
        let hosts = SiteEquivalents.groups.flatMap { $0 }
        #expect(Set(hosts).count == hosts.count)
        #expect(hosts.allSatisfy { SiteEquivalents.normalizedHost($0) == $0 })
        #expect(SiteEquivalents.groups.allSatisfy { $0.count > 1 })
    }
}
