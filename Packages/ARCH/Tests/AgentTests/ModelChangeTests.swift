// Changing a running session's model (docs/agents.md, Model choice and fallbacks): the panel offers every model the composer offers for agents; a model the runner serves switches in place for the next message, any other moves the conversation to a new runner at the next message, which receives the conversation so far first; the choice is kept with the conversation.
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

    /// The first turn answers on `runner`.
    private func answer(_ runner: FakeRunner, _ session: AgentSession, model: AIModelRef, reply: String) async throws {
        runner.emit(.ready(model))
        runner.emit(.text(reply))
        runner.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
    }

    @Test func aCLISessionSwitchesInPlaceWithinItsTool() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let runner = try #require(harness.runners.last)
        // Every agent model is offered, of any tool.
        #expect(service.models(for: session) == [Self.sonnet, Self.codex, Self.haiku])
        try await answer(runner, session, model: Self.sonnet, reply: "Done.")
        try service.changeModel(of: session, to: Self.haiku)
        #expect(runner.modelChanges == [Self.haiku])
        #expect(session.requestedModel == Self.haiku)
        // The choice is kept with the conversation, so a reopened session starts on it.
        #expect(service.savedSessions.first { $0.id == session.id }?.model == Self.haiku)
        try session.send("Next")
        #expect(harness.runners.count == 1)
        #expect(runner.sent.last == "Next")
        await service.deleteSession(session.id)
        #expect(service.models(for: session).isEmpty)
    }

    @Test func anotherToolsModelTakesTheConversationToANewRunner() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        try await answer(old, session, model: Self.sonnet, reply: "The page is about trains.")
        try service.changeModel(of: session, to: Self.codex)
        // Nothing changes until the next message.
        #expect(harness.runners.count == 1 && old.modelChanges.isEmpty && old.endedKeepingThread == nil)
        #expect(session.requestedModel == Self.codex)
        #expect(service.savedSessions.first { $0.id == session.id }?.model == Self.codex)
        try session.send("Summarize it")
        #expect(harness.runners.count == 2)
        let new = try #require(harness.runners.last)
        #expect(new.request.model == Self.codex && new.request.id == session.id)
        #expect(new.request.folder != old.request.folder)
        // The new runner's first message carries the conversation so far, then the session's preamble and the user's message.
        let first = try #require(new.sent.first)
        #expect(first.hasPrefix("<earlier-conversation>"))
        #expect(first.contains("User: Read this") && first.contains("Agent: The page is about trains."))
        #expect(first.contains("<arch-session>") && first.hasSuffix("Summarize it"))
        #expect(!first.contains("User: Summarize it"))
        // The old runner ends, keeping Codex's thread only as Settings say.
        try await waitUntil { old.endedKeepingThread != nil }
        #expect(old.endedKeepingThread == service.keepsCodexCopy)
        // The session keeps its id and transcript, and reports the new model once it answers.
        #expect(service.session(withID: session.id) === session)
        #expect(session.model == nil)
        new.emit(.ready(AIModelRef(provider: Self.codex.provider, model: "gpt-6")))
        new.emit(.text("It is about trains."))
        new.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
        #expect(session.model?.provider == Self.codex.provider)
        #expect(session.items.contains { $0.kind == .reply("The page is about trains.") } && session.items.contains { $0.kind == .reply("It is about trains.") })
        // Later messages stay with the new runner, without the earlier conversation again, and its own tool's models switch it in place.
        try session.send("Thanks")
        #expect(new.sent.last == "Thanks" && harness.runners.count == 2)
        await service.deleteSession(session.id)
    }

    @Test func aPrivateModelsRunnerSwitchDiscardsTheOldThreadEvenWhenCopiesAreEnabled() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex]
        let service = try await harness.makeOpenService()
        service.setKeepsCodexCopy(true)
        let privateID = UUID()
        harness.host.privateSessions.insert(privateID)
        var start = AgentService.SessionStart(task: "Read this", personaID: privateID, spaceID: privateID, attachedTabIDs: [], mode: .readOnly, model: Self.sonnet, effort: nil)
        start.privateSessionID = privateID
        let session = try service.startSession(start)
        let old = try #require(harness.runners.last)
        try await answer(old, session, model: Self.sonnet, reply: "Private reply.")
        try service.changeModel(of: session, to: Self.codex)
        try session.send("Continue")
        try await waitUntil { old.endedKeepingThread != nil }
        #expect(service.keepsCodexCopy && old.endedKeepingThread == false)
        await service.deleteSession(session.id)
    }

    @Test func aSwitchWaitsForTheRunningTurnAndCanBeTakenBack() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        old.emit(.ready(Self.sonnet))
        try await waitUntil { session.model != nil }
        // Chosen while the first turn runs: the queued message goes to the new runner once the turn ends.
        try service.changeModel(of: session, to: Self.codex)
        try session.send("Then this")
        #expect(harness.runners.count == 1 && session.queuedMessages == ["Then this"])
        old.emit(.text("First reply."))
        old.emit(.turnFinished(.completed))
        try await waitUntil { harness.runners.count == 2 }
        let new = try #require(harness.runners.last)
        let first = try #require(new.sent.first)
        #expect(first.contains("Agent: First reply.") && first.hasSuffix("Then this"))
        new.emit(.ready(Self.codex))
        new.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
        // Choosing another tool's model and then the one the runner serves again keeps the runner, without asking it to switch to the model it runs.
        try service.changeModel(of: session, to: Self.sonnet)
        try service.changeModel(of: session, to: Self.codex)
        #expect(new.modelChanges.isEmpty)
        try session.send("Stay")
        #expect(harness.runners.count == 2 && new.sent.last == "Stay")
        await service.deleteSession(session.id)
    }

    @Test(arguments: [false, true])
    func aFailedRunnerPreservesQueuedMessagesInOrderForTheChosenModel(switchBeforeFailure: Bool) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        old.emit(.ready(Self.sonnet))
        old.emit(.text("Partial answer."))
        try await waitUntil { session.model != nil }
        if switchBeforeFailure { try service.changeModel(of: session, to: Self.codex) }
        try session.send("First queued")
        try session.send("Second queued")

        old.fail(.providerUnavailable(Self.sonnet.provider, detail: "The process ended."))

        if !switchBeforeFailure {
            try await waitUntil { if case .failed = session.state { return true }; return false }
            #expect(session.queuedMessages == ["First queued", "Second queued"])
            try service.changeModel(of: session, to: Self.codex)
            session.sendQueuedMessageNow(at: 0)
        }
        try await waitUntil { harness.runners.count == 2 }
        let new = try #require(harness.runners.last)
        #expect(new.request.model == Self.codex && session.queuedMessages == ["Second queued"])
        let message = try #require(new.sent.first)
        #expect(message.contains("Agent: Partial answer.") && message.hasSuffix("First queued"))
        new.emit(.ready(Self.codex))
        new.emit(.turnFinished(.completed))
        try await waitUntil { new.sent.count == 2 }
        #expect(new.sent[1] == "Second queued" && session.queuedMessages.isEmpty)
        await service.deleteSession(session.id)
    }

    @Test func aQueuedMessageWaitsWhenTheNewRunnerCannotStart() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        old.emit(.ready(Self.sonnet))
        try await waitUntil { session.model != nil }
        try service.changeModel(of: session, to: Self.codex)
        try session.send("Then this")
        harness.sessionRoute = { _ in throw AIError.invalidRequest("No runner.") }
        old.emit(.turnFinished(.completed))
        // The message stays at the front of the queue with the old runner, and its error offers no Retry of an earlier message.
        try await waitUntil { session.state == .done }
        #expect(harness.runners.count == 1 && session.queuedMessages == ["Then this"])
        #expect(session.items.contains { if case .error(_, nil) = $0.kind { return true } else { return false } })
        #expect(old.sent.count == 1 && old.endedKeepingThread == nil)
        // A later message waits behind it, and the move goes on with the older one first.
        harness.sessionRoute = { _ in .commandLine }
        try session.send("Later")
        #expect(harness.runners.count == 2 && session.queuedMessages == ["Later"])
        #expect(try #require(harness.runners.last?.sent.first).hasSuffix("Then this"))
        await service.deleteSession(session.id)
    }

    @Test func anArchTurnThatCannotMoveOffersNoRetry() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        try await answer(old, session, model: Self.sonnet, reply: "Done.")
        try service.changeModel(of: session, to: Self.codex)
        harness.sessionRoute = { _ in throw AIError.invalidRequest("No runner.") }
        // A watch's turn: Retry would resend the user's earlier, answered message, so the error offers none, and nothing is queued.
        #expect(!session.startArchTurn(notice: "The page changed.", message: "The watched page changed."))
        guard case .error(_, let action) = session.items.last?.kind else {
            Issue.record("Expected an error last")
            return
        }
        #expect(action == nil)
        #expect(session.queuedMessages.isEmpty && harness.runners.count == 1 && old.sent.count == 1)
        await service.deleteSession(session.id)
    }

    @Test func aRetryOnAnotherModelCarriesOnlyWhatCameBeforeItsMessage() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        try await answer(old, session, model: Self.sonnet, reply: "The page is about trains.")
        try session.send("Second")
        old.emit(.text("Partial answer."))
        old.emit(.turnFailed(.providerUnavailable(Self.sonnet.provider, detail: "gone")))
        try await waitUntil { session.state == .turnFailed }
        try service.changeModel(of: session, to: Self.codex)
        session.retryLastMessage()
        let new = try #require(harness.runners.last)
        #expect(harness.runners.count == 2)
        // The failed turn's message, reply, and error go with the retried message, not into the earlier conversation.
        let first = try #require(new.sent.first)
        #expect(first.contains("Agent: The page is about trains.") && first.hasSuffix("Second"))
        #expect(!first.contains("User: Second") && !first.contains("Partial answer."))
        await service.deleteSession(session.id)
    }

    @Test func aSameToolModelChosenBeforeTheFirstReplyKeepsTheRunner() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: nil)
        let runner = try #require(harness.runners.last)
        // The tool is not known yet, so the choice waits for the next message.
        try service.changeModel(of: session, to: Self.haiku)
        #expect(runner.modelChanges.isEmpty)
        try await answer(runner, session, model: AIModelRef(provider: Self.sonnet.provider, model: "claude-sonnet-5-5"), reply: "Done.")
        // The first reply named the tool, so the next message switches the runner in place and keeps its conversation.
        try session.send("Next")
        #expect(harness.runners.count == 1 && runner.modelChanges == [Self.haiku] && runner.sent.last == "Next")
        #expect(runner.endedKeepingThread == nil)
        await service.deleteSession(session.id)
    }

    @Test func aFailedSessionGoesOnOnAnotherModel() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        old.emit(.ready(Self.sonnet))
        old.emit(.text("Halfway."))
        old.fail(.providerUnavailable(Self.sonnet.provider, detail: "gone"))
        try await waitUntil { if case .failed = session.state { return true } else { return false } }
        #expect(throws: AgentService.SessionError.self) { try session.send("Again") }
        // Even a model of the same tool goes to a new runner, since the failed one serves none.
        try service.changeModel(of: session, to: Self.haiku)
        #expect(old.modelChanges.isEmpty)
        try session.send("Again")
        let new = try #require(harness.runners.last)
        #expect(harness.runners.count == 2 && new.request.model == Self.haiku)
        #expect(try #require(new.sent.first).contains("Agent: Halfway."))
        #expect(session.state == .starting)
        await service.deleteSession(session.id)
    }

    @Test func aCLISessionMovesToAnAPIModelWithItsConversation() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.apiA]
        harness.sessionRoute = { ref in ref?.provider.rawValue == "api" ? .http(pinnedModel: ref) : .commandLine }
        let client = ScriptedClient { _ in [.event(.started(Self.apiA)), .event(.text("From the API.")), .event(.finished(.completed))] }
        harness.apiClient = client
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        try await answer(old, session, model: Self.sonnet, reply: "From the CLI.")
        try service.changeModel(of: session, to: Self.apiA)
        try session.send("Go on")
        try await waitUntil { client.requests.count == 1 && session.state == .done }
        #expect(client.requests[0].pinnedModel == Self.apiA)
        let text = client.requests[0].messages.flatMap(\.parts).compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }.joined()
        #expect(text.contains("<earlier-conversation>") && text.contains("Agent: From the CLI.") && text.contains("Go on"))
        #expect(session.model == Self.apiA)
        #expect(session.ticket == nil)
        try await waitUntil { old.endedKeepingThread != nil }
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
        #expect(service.models(for: session) == [Self.apiA, Self.sonnet, Self.apiB])
        try service.changeModel(of: session, to: Self.apiB)
        #expect(session.model == Self.apiA)
        try session.send("Next")
        try await waitUntil { client.requests.count == 2 && session.state == .done }
        #expect(client.requests.map(\.pinnedModel) == [Self.apiA, Self.apiB])
        #expect(session.model == Self.apiB)
        // The new model reads the whole conversation.
        #expect(client.requests[1].messages.count == 3)
        // A CLI model takes the conversation to a CLI runner.
        try service.changeModel(of: session, to: Self.sonnet)
        try session.send("On the CLI")
        let runner = try #require(harness.runners.last)
        #expect(runner.request.model == Self.sonnet)
        let first = try #require(runner.sent.first)
        #expect(first.contains("Agent: Reply 0") && first.contains("Agent: Reply 1") && first.hasSuffix("On the CLI"))
        #expect(session.ticket != nil)
        await service.deleteSession(session.id)
    }

    // MARK: Queued messages across a switch

    /// The user's text of each request's last user message.
    private static func lastUserText(_ request: AIRequest) -> String {
        guard let message = request.messages.last(where: { $0.role == .user }) else { return "" }
        return message.parts.compactMap { part -> String? in
            if case .text(let text) = part { return text }
            return nil
        }.joined()
    }

    @Test func aSameToolSwitchDuringATurnKeepsTheQueuedMessagesInOrder() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.codex, Self.haiku]
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(Self.sonnet))
        try await waitUntil { session.model != nil }
        // Chosen while the first turn runs, then two messages queue behind it.
        try service.changeModel(of: session, to: Self.haiku)
        try session.send("One")
        try session.send("Two")
        #expect(runner.modelChanges == [Self.haiku] && session.queuedMessages == ["One", "Two"])
        runner.emit(.turnFinished(.completed))
        try await waitUntil { runner.sent.count == 2 }
        #expect(runner.sent[1] == "One" && session.queuedMessages == ["Two"])
        runner.emit(.turnFinished(.completed))
        try await waitUntil { runner.sent.count == 3 }
        #expect(runner.sent[2] == "Two" && session.queuedMessages.isEmpty)
        // The runner kept its conversation: no new runner and no earlier conversation resent.
        #expect(harness.runners.count == 1 && runner.endedKeepingThread == nil)
        #expect(!runner.sent.contains { $0.contains("<earlier-conversation>") })
        await service.deleteSession(session.id)
    }

    @Test func aCLISessionMovesToAnAPIModelDuringATurnWithItsQueuedMessagesInOrder() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.sonnet, Self.apiA]
        harness.sessionRoute = { ref in ref?.provider.rawValue == "api" ? .http(pinnedModel: ref) : .commandLine }
        let client = ScriptedClient { number in [.event(.started(Self.apiA)), .event(.text("API reply \(number).")), .event(.finished(.completed))] }
        harness.apiClient = client
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.sonnet)
        let old = try #require(harness.runners.last)
        old.emit(.ready(Self.sonnet))
        try await waitUntil { session.model != nil }
        try service.changeModel(of: session, to: Self.apiA)
        try session.send("One")
        try session.send("Two")
        #expect(session.queuedMessages == ["One", "Two"] && client.requests.isEmpty)
        old.emit(.text("CLI reply."))
        old.emit(.turnFinished(.completed))
        try await waitUntil { client.requests.count == 2 && session.state == .done }
        // The first queued message carries the conversation so far to the API model; the second follows it on the same conversation.
        #expect(client.requests.map(\.pinnedModel) == [Self.apiA, Self.apiA])
        let first = Self.lastUserText(client.requests[0])
        #expect(first.contains("<earlier-conversation>") && first.contains("Agent: CLI reply.") && first.hasSuffix("One"))
        #expect(Self.lastUserText(client.requests[1]) == "Two")
        #expect(session.queuedMessages.isEmpty && old.sent.count == 1)
        let replies = session.items.compactMap { item -> String? in if case .reply(let text) = item.kind { return text } else { return nil } }
        #expect(replies == ["CLI reply.", "API reply 0.", "API reply 1."])
        try await waitUntil { old.endedKeepingThread != nil }
        await service.deleteSession(session.id)
    }

    @Test func anAPISessionMovesToACLIModelDuringATurnWithItsQueuedMessagesInOrder() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        harness.agentModels = [Self.apiA, Self.sonnet]
        harness.sessionRoute = { ref in ref?.provider.rawValue == "api" ? .http(pinnedModel: ref) : .commandLine }
        let gate = Gate()
        let client = ScriptedClient { number in
            [.event(.started(Self.apiA)), .perform { await gate.wait() }, .event(.text("API reply \(number).")), .event(.finished(.completed))]
        }
        harness.apiClient = client
        let service = try await harness.makeOpenService()
        let session = try start(service, harness, model: Self.apiA)
        try await waitUntil { client.requests.count == 1 }
        // While the API turn runs, the user chooses a CLI model and queues two messages.
        try service.changeModel(of: session, to: Self.sonnet)
        try session.send("One")
        try session.send("Two")
        #expect(session.queuedMessages == ["One", "Two"] && harness.runners.isEmpty)
        await gate.open()
        try await waitUntil { harness.runners.count == 1 }
        let runner = try #require(harness.runners.last)
        #expect(runner.request.model == Self.sonnet && client.requests.count == 1)
        let first = try #require(runner.sent.first)
        #expect(first.contains("<earlier-conversation>") && first.contains("Agent: API reply 0.") && first.hasSuffix("One"))
        #expect(session.queuedMessages == ["Two"])
        runner.emit(.ready(Self.sonnet))
        runner.emit(.turnFinished(.completed))
        try await waitUntil { runner.sent.count == 2 }
        #expect(runner.sent[1] == "Two" && session.queuedMessages.isEmpty)
        await service.deleteSession(session.id)
    }
}

/// Holds a scripted request until the test opens it.
private actor Gate {
    private var isOpen = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        isOpen = true
        for continuation in waiting { continuation.resume() }
        waiting = []
    }
}
