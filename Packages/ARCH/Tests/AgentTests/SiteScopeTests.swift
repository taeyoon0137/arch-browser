// An in-app session's site scope (docs/agents.md, Site scope and navigation; rule P13): a written address whose host, port, user name, path, query, or fragment no page showed does not open without asking. The site's bare origin and a seen address, compared after normalizing, open, as controls for the addresses that add one part to them.
import Foundation
import Testing
@testable import Agent

@Suite struct SiteScopeTests {
    private func url(_ text: String) -> URL { URL(string: text)! }

    private let search = AgentSearchResultsAddress(base: URL(string: "https://www.google.com/search")!)

    @Test func writtenAddressesOnASiteInScopeAskForWhatNoPageShowed() {
        var scope = AgentSiteScope(searchResults: search)
        scope.add(url("https://shop.example/cart"))
        #expect(scope.written(url("https://shop.example/")) == .opens)
        #expect(scope.written(url("https://shop.example/t")) != .opens)
        #expect(scope.written(url("https://shop.example/cart?d=inbox")) != .opens)
        #expect(scope.written(url("https://shop.example/cart#d=inbox")) != .opens)
        // A bare origin with a query is not bare, and a site outside the scope does not open even at its bare origin.
        #expect(scope.written(url("https://shop.example/?d=inbox")) != .opens)
        #expect(scope.written(url("https://other.example/")) != .opens)
        // Seen addresses compare after normalizing the scheme, host case, and default port; another port or a user name does not open.
        #expect(scope.written(url("HTTPS://Shop.Example:443/cart")) == .opens)
        #expect(scope.written(url("https://shop.example:8443/")) != .opens)
        #expect(scope.written(url("https://user:pass@shop.example/")) != .opens)
    }
}
