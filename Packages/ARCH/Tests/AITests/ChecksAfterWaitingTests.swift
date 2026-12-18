// What a request checks again after its waits: a provider moved to another base URL, or a page's site excluded, while the request read its key stops the request before anything reaches a provider. The key store holds the read, so the test changes the settings at that point without waiting on time.
import Foundation
import Testing
@testable import AI

@MainActor
@Suite struct ChecksAfterWaitingTests {
    /// What the user changes while the request reads its key.
    enum Change: Sendable, CaseIterable {
        /// The provider moves to another base URL and gets that server's key under the same ID, which must never go to the old address.
        case providerMovedToAnotherBaseURL
        /// The page's site is excluded from AI, so the page must not be sent.
        case pageSiteExcluded
    }

    @Test(arguments: Change.allCases)
    func aChangeWhileTheRequestReadsItsKeyStopsItBeforeTheProvider(_ change: Change) async throws {
        let server = AIProviderConfiguration(name: "Server", kind: .http(AIHTTPConfiguration(format: .chatCompletions, baseURL: URL(string: "https://old.example.test/v1")!)),
                                             models: [AIModelConfiguration(name: "model-a")])
        let log = ProviderLog()
        let service = scriptedService(providers: [server], script: [:], log: log)
        service.register(userFeature)
        try await service.settings.setKey("old server's key", for: server.id)
        let keys = try #require(service.settings.keys as? InMemoryKeys)

        let (readStarted, readStartedContinuation) = AsyncStream.makeStream(of: Void.self)
        let (release, releaseContinuation) = AsyncStream.makeStream(of: Void.self)
        keys.holdNextRead {
            readStartedContinuation.yield()
            for await _ in release {}
        }
        let page = AIPageContent(url: URL(string: "https://news.example.org/story")!, title: "Story", text: "Text")
        let stream = service.stream(AIRequest(feature: userFeature.id, messages: [AIMessage(role: .user, parts: [.text("Summarize."), .page(page)])]))
        // Ending `readStarted` when the request ends keeps a request that never reads its key from leaving the test waiting.
        let outcome = Task {
            let result = await collect(stream)
            readStartedContinuation.finish()
            return result
        }
        var didReadKey = false
        for await _ in readStarted {
            didReadKey = true
            break
        }
        try #require(didReadKey, "The request ended before it read its key")

        switch change {
        case .providerMovedToAnotherBaseURL:
            let moved = AIProviderConfiguration(id: server.id, name: server.name,
                                                kind: .http(AIHTTPConfiguration(format: .chatCompletions, baseURL: URL(string: "https://new.example.test/v1")!, hasKey: true)),
                                                models: server.models)
            service.settings.save(moved)
            try await service.settings.setKey("new server's key", for: server.id)
        case .pageSiteExcluded:
            service.settings.excludedSites.append(AISitePattern("news.example.org"))
        }
        releaseContinuation.finish()
        let error = await outcome.value.error

        switch (change, error) {
        case (.providerMovedToAnotherBaseURL, .some(.providerUnavailable)), (.pageSiteExcluded, .some(.blockedByPolicy(.siteExcluded))):
            break
        default:
            Issue.record("Unexpected end of the request: \(String(describing: error))")
        }
        #expect(log.requests.isEmpty)
    }
}
