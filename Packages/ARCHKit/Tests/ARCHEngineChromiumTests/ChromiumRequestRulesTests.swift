// The Chromium adapter's request rules (`EngineWebContents.setRequestRules`): the bridge's form of each rule and how a rule matches a request. Applying them to a browser's requests needs the engine.
import ARCHEngine
import CEFBridge
import Foundation
import Testing
@testable import ARCHEngineChromium

@Suite struct ChromiumRequestRulesTests {
    @Test func eachActionKeepsItsValuesInTheBridgesForm() throws {
        let mock = try #require(ChromiumWebContents.bridgeRule(EngineRequestRule(id: "n1", urlFilter: "/api/", site: "example.com", methods: ["POST"],
                                                                                  action: .mock(status: 203, headers: ["Content-Type": "application/json"], body: "{}"))))
        #expect(mock.identifier == "n1" && mock.site == "example.com" && mock.methods == ["POST"] && mock.action == .mock)
        #expect(mock.mockStatus == 203 && mock.headers == ["Content-Type": "application/json"] && mock.body == "{}")
        let modify = try #require(ChromiumWebContents.bridgeRule(EngineRequestRule(id: "n2", urlFilter: ".*", site: nil, methods: [],
                                                                                    action: .modify(setHeaders: ["X-A": "1"], removeHeaders: ["X-B"], body: nil))))
        #expect(modify.action == .modify && modify.headers == ["X-A": "1"] && modify.removedHeaders == ["X-B"] && modify.body == nil)
        let redirect = try #require(ChromiumWebContents.bridgeRule(EngineRequestRule(id: "n3", urlFilter: ".*", site: nil, methods: [], action: .redirect(to: "/b"))))
        #expect(redirect.action == .redirect && redirect.redirectURL == "/b")
        let observe = try #require(ChromiumWebContents.bridgeRule(EngineRequestRule(id: "n4", urlFilter: ".*", site: nil, methods: [], action: .observe(bodies: true))))
        #expect(observe.action == .observe && observe.recordsBodies)
        #expect(ChromiumWebContents.bridgeRule(EngineRequestRule(id: "n5", urlFilter: "(", site: nil, methods: [], action: .block)) == nil)
    }

    @Test func aRuleMatchesByAddressMethodAndDocumentHost() throws {
        let pattern = try NSRegularExpression(pattern: #"^https://api\.example\.com/.*$"#, options: [.caseInsensitive])
        let rule = ARCHCEFRequestRule(identifier: "n1", pattern: pattern, site: "example.com", methods: ["POST"], action: .block)
        #expect(rule.matchesURL("https://API.example.com/v1", method: "POST", documentHost: "shop.example.com"))
        #expect(rule.matchesURL("https://api.example.com/v1", method: "post", documentHost: "example.com"))
        // Another method, a host outside the site, a host that only ends with its name, no document, and another address.
        #expect(!rule.matchesURL("https://api.example.com/v1", method: "GET", documentHost: "example.com"))
        #expect(!rule.matchesURL("https://api.example.com/v1", method: "POST", documentHost: "example.org"))
        #expect(!rule.matchesURL("https://api.example.com/v1", method: "POST", documentHost: "badexample.com"))
        #expect(!rule.matchesURL("https://api.example.com/v1", method: "POST", documentHost: nil))
        #expect(!rule.matchesURL("https://cdn.example.com/v1", method: "POST", documentHost: "example.com"))
        let everywhere = ARCHCEFRequestRule(identifier: "n2", pattern: try NSRegularExpression(pattern: "/api/"), site: nil, methods: [], action: .observe)
        #expect(everywhere.matchesURL("http://127.0.0.1:8765/api/data.json", method: "GET", documentHost: nil))
    }

    /// The agents' address patterns, literal text with `*`, match as their regular expressions do, without the regular expression engine, which backtracks once for every `*` and every position.
    @Test func aWildcardPatternMatchesAsItsRegularExpressionDoes() throws {
        let patterns = [#"^https://api\.example\.com/.*$"#, #"^.*/v1/.*/items\?id=.*$"#, #"/api/"#, #"^https://a\.b/x$"#, #"^ab.*ba$"#, ".*", #"\(x\)\*"#]
        let urls = ["https://API.example.com/v1", "https://api.example.com", "http://h/v1/a/items?id=3", "http://h/v1/items?id=3", "http://127.0.0.1/api/data",
                    "https://a.b/x", "https://a.b/xy", "aba", "abba", "ab-ba", "", "(x)*", "(x)"]
        for pattern in patterns {
            let expression = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
            let rule = ARCHCEFRequestRule(identifier: "n", pattern: expression, site: nil, methods: [], action: .observe)
            for url in urls {
                let expected = expression.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
                #expect(rule.matchesURL(url, method: "GET", documentHost: nil) == expected, "\(pattern) \(url)")
            }
        }
    }

    /// A long address takes a wildcard pattern no longer than a short one: many `*` against an address that almost matches.
    @Test func aWildcardPatternMatchesALongAddressAtOnce() throws {
        let filter = "^" + Array(repeating: "a", count: 12).joined(separator: ".*") + "b$"
        let rule = ARCHCEFRequestRule(identifier: "n", pattern: try NSRegularExpression(pattern: filter, options: [.caseInsensitive]), site: nil, methods: [], action: .block)
        let url = "https://example.com/" + String(repeating: "a", count: 20_000)
        let start = Date()
        #expect(!rule.matchesURL(url, method: "GET", documentHost: nil))
        #expect(Date().timeIntervalSince(start) < 1)
    }

    /// Another pattern that backtracks past the time limit counts as no match and then stops matching, so one rule cannot hold up the requests behind it.
    @Test func aRunawayPatternStopsMatching() throws {
        let rule = ARCHCEFRequestRule(identifier: "n", pattern: try NSRegularExpression(pattern: "^(a|a)*$"), site: nil, methods: [], action: .block)
        let start = Date()
        #expect(!rule.matchesURL(String(repeating: "a", count: 28) + "!", method: "GET", documentHost: nil))
        #expect(Date().timeIntervalSince(start) < 2)
        #expect(!rule.matchesURL("aaa", method: "GET", documentHost: nil))
    }
}
