// Changing a running session's model (docs/agents.md, Model choice and fallbacks): the panel offers the models of the session's own tool, or the HTTP models for an API-key session; a choice reaches the runner for the next message and is kept with the conversation.
import AI
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct ModelChangeTests {
    private static let sonnet = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")
    private static let haiku = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "haiku")
    private static let codex = AIModelRef(provider: AIProviderID(rawValue: "codex"), model: "gpt-6")
    private static let apiA = AIModelRef(provider: AIProviderID(rawValue: "api"), model: "model-a")
    private static let apiB = AIModelRef(provider: AIProviderID(rawValue: "api"), model: "model-b")

    private func start(_ service: AgentService, _ harness: Harness, model: AIModelRef?) throws -> AgentSession {
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        return try service.startSession(AgentService.SessionStart(task: "Read this", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .readOnly,
                                                                  model: model, effort: nil))
    }

    @Test func aCLISessionMovesOnlyToItsOwnToolsModels() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let runner = try #require(harness.runners.last)
        #expect(service.models(for: session) == [Self.sonnet, Self.haiku])
        #expect(throws: AgentService.SessionError.self) { try service.changeModel(of: session, to: Self.codex) }
        try service.changeModel(of: session, to: Self.haiku)
        #expect(runner.modelChanges == [Self.haiku])
        #expect(session.requestedModel == Self.haiku)
        // The choice is kept with the conversation, so a reopened session starts on it.
        #expect(service.savedSessions.first { $0.id == session.id }?.model == Self.haiku)
        await service.deleteSession(session.id)
        #expect(service.models(for: session).isEmpty)
    }

    @Test func aCLISessionOnTheRoutesDefaultWaitsForItsTool() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: nil)
        #expect(service.models(for: session).isEmpty)
        try #require(harness.runners.last).emit(.ready(AIModelRef(provider: Self.sonnet.provider, model: "claude-sonnet-5-5")))
        try await waitUntil { session.model != nil }
        #expect(service.models(for: session) == [Self.sonnet, Self.haiku])
        await service.deleteSession(session.id)
    }

    @Test func anAPISessionPinsTheNextRequestToTheChosenModel() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.apiA, Self.sonnet, Self.apiB]
        harness.sessionRoute = { ref in ref?.provider.rawValue == "api" ? .http(pinnedModel: ref) : .commandLine }
        let client = ScriptedClient { number in
            let ref = number == 0 ? Self.apiA : Self.apiB
            return [.event(.started(ref)), .event(.text("Reply \(number)")), .event(.finished(.completed))]
        }
        harness.apiClient = client
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.apiA)
        try await waitUntil { session.state == .done }
        #expect(service.models(for: session) == [Self.apiA, Self.apiB])
        try service.changeModel(of: session, to: Self.apiB)
        #expect(session.model == Self.apiA)
        try session.send("Next")
        try await waitUntil { client.requests.count == 2 && session.state == .done }
        #expect(client.requests.map(\.pinnedModel) == [Self.apiA, Self.apiB])
        #expect(session.model == Self.apiB)
        // The new model reads the whole conversation.
        #expect(client.requests[1].messages.count == 3)
        await service.deleteSession(session.id)
    }
}
