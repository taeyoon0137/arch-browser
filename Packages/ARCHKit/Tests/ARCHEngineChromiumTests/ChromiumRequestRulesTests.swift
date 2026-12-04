// The Chromium adapter's request rules (`EngineWebContents.setRequestRules`): the browser process applies them to every request of a browser before it leaves, and to the requests of workers without a tab, so they reach the first document of a new renderer process, which a page script can miss. Running them needs the engine, so the bridge's part is checked in its source.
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

    /// A browser's requests go through its rules' handler, a popup takes its opener's rules, a worker's requests without a browser go through the rules of the tabs that show its origin, and the handler blocks, mocks, redirects, and changes requests.
    @Test func theBrowserProcessAppliesTheRules() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func source(_ name: String) throws -> String { try String(contentsOf: root.appendingPathComponent("Sources/CEFBridge/\(name)"), encoding: .utf8) }
        let browser = try source("CEFBridgeBrowser.mm")
        #expect(browser.contains("RequestRulesHandlerForBrowser(requestRules_, browser, request)"))
        #expect(browser.contains("popup->_client->RequestRules()->SetRules(_client->RequestRules()->Rules());"))
        #expect(try source("CEFBridgeRequestContext.mm").contains("RequestRulesHandlerForWorker("))
        let rules = try source("CEFBridgeRequestRules.mm")
        #expect(rules.contains("return RV_CANCEL;"))
        #expect(rules.contains("new MockHandler("))
        #expect(rules.contains("request->SetURL("))
        #expect(rules.contains("request->SetHeaderMap(headers);"))
        #expect(rules.contains("OnResourceLoadComplete("))
    }
}
