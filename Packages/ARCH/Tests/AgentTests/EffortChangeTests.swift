// Effort changes use the existing runner handoff at the next message and survive conversation restoration.
import AI
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct EffortChangeTests {
    private nonisolated static let model = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "sonnet")
    private nonisolated static let otherModel = AIModelRef(provider: AIProviderID(rawValue: "claude"), model: "haiku")

    private func start(_ service: AgentService, _ harness: Harness, effort: String? = nil, model: AIModelRef? = Self.model) throws -> AgentSession {
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        return try service.startSession(.init(task: "Read the sources", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .readOnly, model: model, effort: effort))
    }

    private func finish(_ runner: FakeRunner, _ session: AgentSession) async throws {
        runner.emit(.ready(Self.model))
        runner.emit(.text("The first answer."))
        runner.emit(.turnFinished(.completed))
        try await waitUntil { !session.isTurnRunning }
    }

    @Test(arguments: [false, true])
    func anEffortChangeWaitsForTheTurnAndPreservesQueuedMessages(routeDefault: Bool) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: routeDefault ? nil : Self.model)
        let old = try #require(harness.runners.last)
        old.emit(.ready(Self.model))
        try await waitUntil { session.model != nil }
        try service.changeEffort(of: session, to: "high")
        // Choosing the same model must not hide an outstanding effort change.
        if !routeDefault { try service.changeModel(of: session, to: Self.model) }
        try session.send("First queued")
        try session.send("Second queued")
        #expect(harness.runners.count == 1 && old.request.effort == nil && session.runnerEffort == nil)
        #expect(session.effort == "high" && session.queuedMessages == ["First queued", "Second queued"])
        old.emit(.text("The first answer."))
        old.emit(.turnFinished(.completed))
        try await waitUntil { harness.runners.count == 2 }
        let new = try #require(harness.runners.last)
        #expect(new.request.effort == "high" && session.runnerEffort == "high")
        #expect(new.sent.first?.contains("Agent: The first answer.") == true && new.sent.first?.hasSuffix("First queued") == true)
        #expect(session.queuedMessages == ["Second queued"])
        new.emit(.ready(Self.model))
        new.emit(.turnFinished(.completed))
        try await waitUntil { new.sent.count == 2 }
        #expect(new.sent[1] == "Second queued" && session.queuedMessages.isEmpty)
        await service.deleteSession(session.id)
    }

    @Test(arguments: [false, true])
    func aSameProviderModelChangeDoesNotDiscardTheNewEffort(modelFirst: Bool) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.model, Self.otherModel]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness)
        let old = try #require(harness.runners.last)
        try await finish(old, session)
        if modelFirst { try service.changeModel(of: session, to: Self.otherModel) }
        try service.changeEffort(of: session, to: "high")
        if !modelFirst { try service.changeModel(of: session, to: Self.otherModel) }
        try session.send("Continue")
        let new = try #require(harness.runners.last)
        #expect(harness.runners.count == 2 && new !== old)
        #expect(new.request.model == Self.otherModel && new.request.effort == "high")
        await service.deleteSession(session.id)
    }

    @Test func anUnchangedOrRevertedEffortKeepsTheCurrentRunner() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, effort: "low")
        let runner = try #require(harness.runners.last)
        try await finish(runner, session)
        try service.changeEffort(of: session, to: "low")
        #expect(!session.switchesRunner)
        try service.changeEffort(of: session, to: "high")
        try service.changeEffort(of: session, to: "low")
        try session.send("Keep this runner")
        #expect(harness.runners.count == 1 && runner.modelChanges.isEmpty && runner.sent.last == "Keep this runner")
        await service.deleteSession(session.id)
        #expect(throws: AgentService.SessionError.self) { try service.changeEffort(of: session, to: nil) }
    }

    @Test func effortIsKeptReopenedAndOptionalForOlderArchives() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, effort: "high")
        let runner = try #require(harness.runners.last)
        try await finish(runner, session)
        try service.changeEffort(of: session, to: "low")
        let saved = try #require(service.savedSessions.first { $0.id == session.id })
        #expect(saved.effort == "low")
        var oldJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
        oldJSON.removeValue(forKey: "effort")
        let old = try JSONDecoder().decode(AgentSavedSession.self, from: JSONSerialization.data(withJSONObject: oldJSON))
        #expect(old.effort == nil && old.model == saved.model)
        await service.archiveConversation(session.id)
        service.archive.finishWrites()
        let relaunched = try await harness.makeOpenService()
        let reopened = try relaunched.reopenSession(session.id)
        #expect(reopened.effort == "low" && reopened.runnerEffort == "low" && harness.runners.last?.request.effort == "low")
        try relaunched.changeEffort(of: reopened, to: nil)
        let cleared = try #require(relaunched.savedSessions.first { $0.id == reopened.id })
        #expect(cleared.effort == nil)
        await relaunched.deleteSession(reopened.id)
    }

    @Test func messageMentionsAreOwnedByTheSessionAndClearOnlyAfterSubmissionOrEnding() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let session = try start(service, harness)
        let runner = try #require(harness.runners.last)
        let tab = AgentTabInfo(id: UUID(), spaceID: session.spaceID, title: "Source", url: URL(string: "https://docs.example/"), isLoading: false, engine: .webKit)
        let draft = session.messageMentionDraft
        func fillMention() {
            draft.document = AgentMentionDocument(text: "@")
            _ = draft.document.insert(tab, at: NSRange(location: 1, length: 0))
            session.messageDraft = draft.document.text
            session.messageMentionedTabs = draft.document.selectedTabs
        }
        fillMention()
        try session.sendDraft()
        #expect(session.queuedMessages == ["@Source"])
        #expect(session.messageDraft.isEmpty && session.messageMentionedTabs.isEmpty && draft.document.selectedTabs.isEmpty)
        #expect(session.messageMentionDraft === draft)
        // A failed runner leaves the unsent text and exact references available for correction or retry.
        runner.fail(.providerUnavailable(Self.model.provider, detail: "Disconnected"))
        try await waitUntil { if case .failed = session.state { return true }; return false }
        fillMention()
        #expect(throws: AgentService.SessionError.self) { try session.sendDraft() }
        #expect(session.messageDraft == "@Source " && session.messageMentionedTabs == [tab] && draft.document.selectedTabs == [tab])
        await service.deleteSession(session.id)
        #expect(session.messageDraft.isEmpty && session.messageMentionedTabs.isEmpty && draft.document.selectedTabs.isEmpty)
    }
}
