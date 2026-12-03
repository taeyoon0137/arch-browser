import AI
import Foundation
import Testing
@testable import Agent

@Suite @MainActor
struct GreetingTests {
    private func provider(_ names: [String]) -> AIProviderConfiguration {
        AIProviderConfiguration(name: "Test", kind: .http(.init(format: .chatCompletions, baseURL: URL(string: "https://example.test/v1")!)), models: names.map { AIModelConfiguration(name: $0) })
    }

    @Test func withoutASmallModelTheSelectedModelGreets() async {
        let p = provider(["", "heavy", "minimax"])
        let greeting = AgentGreeting()
        let client = ScriptedClient { _ in [.event(.text("Hello")), .event(.finished(.completed))] }
        await greeting.loadOnce(client: client, selectedModel: AIModelRef(provider: p.id, model: "heavy"), providers: [p], fastModels: [])
        #expect(greeting.text == "Hello" && client.requests.map(\.route) == [.models([AIModelRef(provider: p.id, model: "heavy")])])
    }

    @Test func oneDraftMakesOneSmallRequestWithOnlyDateTimeAndLocale() async throws {
        let p = provider(["heavy", "gpt-6.1-luna"]), other = provider(["other-fast"])
        let fast = [AIModelRef(provider: other.id, model: "other-fast"), AIModelRef(provider: p.id, model: "heavy")]
        let client = ScriptedClient { _ in [.event(.text("좋은 아침이에요.")), .event(.finished(.completed))] }
        let greeting = AgentGreeting()
        let date = Date(timeIntervalSince1970: 1_796_000_000)
        await greeting.loadOnce(client: client, selectedModel: AIModelRef(provider: p.id, model: "heavy"), providers: [p, other], fastModels: fast, date: date, locale: Locale(identifier: "ko_KR"))
        await greeting.loadOnce(client: client, selectedModel: AIModelRef(provider: p.id, model: "gpt-6.1-luna"), providers: [p], fastModels: [])
        #expect(greeting.text == "좋은 아침이에요." && client.requests.count == 1)
        let request = try #require(client.requests.first)
        #expect(!request.recordsContent)
        #expect(request.route == .models([AIModelRef(provider: p.id, model: "gpt-6.1-luna")]))
        #expect(request.tools.isEmpty && request.messages.count == 1 && request.messages[0].parts.count == 1)
        guard case .text(let value) = request.messages[0].parts[0] else { Issue.record("Expected only date/time/locale text"); return }
        #expect(value.contains("ko_KR"))
    }

    @Test func aFailureOrUnusableReplyLeavesTheFallbackAndDoesNotRetry() async {
        let p = provider(["haiku"])
        let replies: [[ClientStep]] = [[.fail(.cancelled)], [.event(.text("First line\nSecond line"))], [.event(.text("Bright Monday morning \u{2600}\u{FE0F}"))]]
        for steps in replies {
            let greeting = AgentGreeting(), initial = greeting.text
            let client = ScriptedClient { _ in steps }
            for _ in 0..<2 {
                await greeting.loadOnce(client: client, selectedModel: AIModelRef(provider: p.id, model: "haiku"), providers: [p], fastModels: [])
            }
            #expect(greeting.text == initial && client.requests.count == 1)
        }
    }

    @Test func cancellationStopsTheStreamAndKeepsTheFallback() async throws {
        let p = provider(["haiku"])
        let greeting = AgentGreeting(), initial = greeting.text
        let client = ScriptedClient { _ in [.event(.text("Unfinished")), .hold] }
        let task = Task { await greeting.loadOnce(client: client, selectedModel: AIModelRef(provider: p.id, model: "haiku"), providers: [p], fastModels: []) }
        for _ in 0..<100 where client.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(client.requests.count == 1)
        task.cancel()
        await task.value
        #expect(greeting.text == initial)
    }
}
