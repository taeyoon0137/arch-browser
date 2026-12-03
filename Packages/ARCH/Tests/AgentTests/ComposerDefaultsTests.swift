// New-task defaults retain the sealed file's choices without replacing a draft the user already edited.
import AgentControl
import AI
import Foundation
import Testing
@testable import Agent

@MainActor @Suite struct ComposerDefaultsTests {
    @Test func olderSettingsKeepTheirModeAndRangeWithoutAddingAModelOrEffort() throws {
        let data = Data(#"{"newSessionMode":"alwaysAllow","newSessionTabRange":"space"}"#.utf8)
        let settings = try JSONDecoder().decode(AgentSettings.self, from: data)
        #expect(settings.newSessionMode == .alwaysAllow && settings.newSessionTabRange == .space)
        #expect(settings.hasNewSessionModeDefault && settings.hasNewSessionTabRangeDefault && !settings.hasNewSessionEffortDefault)
        #expect(settings.newSessionModel == nil && settings.newSessionEffort == nil)
        let empty = try JSONDecoder().decode(AgentSettings.self, from: Data("{}".utf8))
        #expect(empty.newSessionMode == .askBeforeActing && empty.newSessionTabRange == .persona)
        #expect(empty.newSessionModel == nil && empty.newSessionEffort == nil)
        #expect(!empty.hasNewSessionModeDefault && !empty.hasNewSessionTabRangeDefault && !empty.hasNewSessionEffortDefault)
        let explicitAutomatic = try JSONDecoder().decode(AgentSettings.self, from: Data(#"{"newSessionEffort":null}"#.utf8))
        #expect(explicitAutomatic.hasNewSessionEffortDefault && explicitAutomatic.newSessionEffort == nil)
    }

    @Test func clearingSavedDefaultsKeepsTheCurrentDraftAndSessionButResetsTheNextDraft() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        let model = try #require(harness.agentModels.last)
        service.setNewSessionMode(.alwaysAllow)
        service.setNewSessionTabRange(.allPersonas)
        service.setNewSessionModel(model)
        service.setNewSessionEffort("high")
        let draft = context(harness)
        draft.applyDefaults(from: service)
        let session = try service.startSession(draft.sessionStart(task: "Keep these choices", mode: try #require(draft.mode), allowsAI: { _ in true }))

        service.clearNewSessionMode()
        service.clearNewSessionTabRange()
        service.setNewSessionModel(nil)
        service.clearNewSessionEffort()
        draft.applyDefaults(from: service)
        #expect(draft.mode == .alwaysAllow && draft.tabRange == .allPersonas && draft.model == model && draft.effort == "high")
        #expect(session.mode == .alwaysAllow && session.tabRange == .allPersonas && session.requestedModel == model && session.effort == "high")
        #expect(!service.settings.hasNewSessionModeDefault && !service.settings.hasNewSessionTabRangeDefault && !service.settings.hasNewSessionEffortDefault)
        let next = context(harness)
        next.applyDefaults(from: service)
        #expect(next.mode == .askBeforeActing && next.tabRange == .persona && next.model == nil && next.effort == nil)
        await service.deleteSession(session.id)
        try await recorded(harness)
        service.stop()
        let restored = try harness.makeService()
        try await harness.settled(restored)
        #expect(!restored.settings.hasNewSessionModeDefault && !restored.settings.hasNewSessionTabRangeDefault && !restored.settings.hasNewSessionEffortDefault)
        #expect(restored.newSessionMode == .askBeforeActing && restored.settings.newSessionTabRange == .persona && restored.newSessionEffort == nil)
    }

    @Test func savingTheFactoryChoicesIsExplicitAndCanBeTurnedOff() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        service.setNewSessionMode(.askBeforeActing)
        service.setNewSessionTabRange(.persona)
        service.setNewSessionEffort(nil)
        #expect(service.settings.hasNewSessionModeDefault && service.settings.hasNewSessionTabRangeDefault && service.settings.hasNewSessionEffortDefault)
        try await recorded(harness)
        service.stop()
        let restored = try harness.makeService()
        try await harness.settled(restored)
        #expect(restored.settings.hasNewSessionModeDefault && restored.settings.hasNewSessionTabRangeDefault && restored.settings.hasNewSessionEffortDefault)
        #expect(restored.newSessionEffort == nil)
        restored.clearNewSessionMode()
        restored.clearNewSessionTabRange()
        restored.clearNewSessionEffort()
        #expect(!restored.settings.hasNewSessionModeDefault && !restored.settings.hasNewSessionTabRangeDefault && !restored.settings.hasNewSessionEffortDefault)
    }

    @Test func modelAndEffortDefaultsSurviveSealedPersistenceAndCanReturnToAutomatic() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        let model = try #require(harness.agentModels.last)
        service.setNewSessionMode(.alwaysAllow)
        service.setNewSessionTabRange(.allPersonas)
        service.setNewSessionModel(model)
        service.setNewSessionEffort("high")
        try await recorded(harness)
        service.stop()

        let restored = try harness.makeService()
        try await harness.settled(restored)
        #expect(restored.newSessionMode == .alwaysAllow && restored.settings.newSessionTabRange == .allPersonas)
        #expect(restored.newSessionModel == model && restored.newSessionEffort == "high")
        restored.setNewSessionModel(nil)
        restored.setNewSessionEffort(nil)
        try await recorded(harness)
        restored.stop()
        let automatic = try harness.makeService()
        try await harness.settled(automatic)
        #expect(automatic.settings.newSessionModel == nil && automatic.settings.newSessionEffort == nil)
        #expect(automatic.newSessionMode == .alwaysAllow && automatic.settings.newSessionTabRange == .allPersonas)
    }

    @Test func unavailableSavedModelsUseTheRouteWithoutForgettingTheSavedChoice() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        let model = try #require(harness.agentModels.first)
        service.setNewSessionModel(model)
        harness.agentModels.removeAll { $0 == model }
        #expect(service.newSessionModel == nil)
        #expect(service.settings.newSessionModel == model)
        let draft = context(harness)
        draft.applyDefaults(from: service)
        #expect(draft.model == nil)
        // A stale picker cannot replace the saved choice with another unavailable model.
        service.setNewSessionModel(AIModelRef(provider: model.provider, model: "unavailable"))
        #expect(service.settings.newSessionModel == model)
        harness.agentModels.append(model)
        #expect(service.newSessionModel == model)
    }

    @Test func defaultsApplyOnceAndAnExplicitAutomaticEffortStaysAutomatic() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        let first = try #require(harness.agentModels.first), second = try #require(harness.agentModels.last)
        service.setNewSessionMode(.alwaysAllow)
        service.setNewSessionTabRange(.allPersonas)
        service.setNewSessionModel(second)
        service.setNewSessionEffort("high")
        let draft = context(harness)
        draft.applyDefaults(from: service)
        #expect(draft.mode == .alwaysAllow && draft.tabRange == .allPersonas)
        #expect(draft.model == second && draft.effort == "high")
        draft.chooseModel(nil)
        draft.chooseEffort(nil)

        service.setNewSessionMode(.readOnly)
        service.setNewSessionTabRange(.space)
        service.setNewSessionModel(first)
        service.setNewSessionEffort("low")
        draft.applyDefaults(from: service)
        #expect(draft.mode == .alwaysAllow && draft.tabRange == .allPersonas)
        #expect(draft.model == nil && draft.effort == nil)
        let next = context(harness)
        next.applyDefaults(from: service)
        #expect(next.mode == .readOnly && next.tabRange == .space)
        #expect(next.model == first && next.effort == "low")
    }

    @Test func explicitDraftChoicesWinAndReachTheSessionRequest() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        service.setNewSessionModel(try #require(harness.agentModels.first))
        service.setNewSessionMode(.readOnly)
        service.setNewSessionTabRange(.space)
        service.setNewSessionEffort("low")
        let draft = context(harness)
        let chosen = try #require(harness.agentModels.last)
        draft.mode = .actInAgentTabs
        draft.tabRange = .allPersonas
        draft.model = chosen
        draft.effort = "high"
        draft.applyDefaults(from: service)
        let start = draft.sessionStart(task: "Compare the sources", mode: try #require(draft.mode), allowsAI: { _ in true })
        #expect(start.mode == .actInAgentTabs && start.tabRange == .allPersonas)
        #expect(start.model == chosen && start.effort == "high")
        let session = try service.startSession(start)
        #expect(harness.requests.last?.model == chosen && harness.requests.last?.effort == "high")
        await service.deleteSession(session.id)
    }

    @Test func defaultsWaitForTheSealBeforeTheyAreCopiedIntoADraft() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let first = try await readyService(harness)
        let model = try #require(harness.agentModels.first)
        first.setNewSessionMode(.alwaysAllow)
        first.setNewSessionTabRange(.allPersonas)
        first.setNewSessionModel(model)
        first.setNewSessionEffort("high")
        try await recorded(harness)
        first.stop()

        let service = try harness.makeService()
        #expect(service.state == .reading)
        let draft = context(harness)
        draft.applyDefaults(from: service)
        #expect(draft.mode == nil && draft.model == nil && draft.effort == nil)
        try await harness.settled(service)
        draft.applyDefaults(from: service)
        #expect(draft.mode == .alwaysAllow && draft.tabRange == .allPersonas)
        #expect(draft.model == model && draft.effort == "high")
    }

    @Test func aLateCatalogRestoresTheDraftsOriginalModelWithoutReplacingAnExplicitDefaultEffort() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        let original = try #require(harness.agentModels.first), alternate = try #require(harness.agentModels.last)
        service.setNewSessionModel(original)
        service.setNewSessionEffort("high")
        harness.agentModels.removeAll { $0 == original }
        let draft = context(harness)
        draft.applyDefaults(from: service)
        #expect(draft.model == nil && draft.effort == "high")
        draft.chooseEffort(nil)
        service.setNewSessionModel(alternate)
        service.setNewSessionEffort("low")
        harness.agentModels.append(original)
        draft.applyDefaults(from: service)
        #expect(draft.model == original && draft.effort == nil)
        let next = context(harness)
        next.applyDefaults(from: service)
        #expect(next.model == alternate && next.effort == "low")
    }

    @Test(arguments: [false, true])
    func aLateCatalogNeverReplacesTheUsersModelChoice(automatic: Bool) async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        let original = try #require(harness.agentModels.first), alternate = try #require(harness.agentModels.last)
        service.setNewSessionModel(original)
        harness.agentModels.removeAll { $0 == original }
        let draft = context(harness)
        draft.applyDefaults(from: service)
        let chosen = automatic ? nil : alternate
        draft.chooseModel(chosen)
        harness.agentModels.append(original)
        draft.applyDefaults(from: service)
        #expect(draft.model == chosen)
    }

    @Test func anUnavailableSealCannotExposeOrChangeSavedModelAndEffortDefaults() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await readyService(harness)
        service.setNewSessionModel(try #require(harness.agentModels.first))
        service.setNewSessionEffort("high")
        try await recorded(harness)
        service.stop()
        let saved = try Data(contentsOf: harness.settingsURL)
        harness.keys.failure = "Unavailable for this test"
        let blocked = try harness.makeService()
        try await harness.settled(blocked)
        #expect(!blocked.canChangeSettings)
        #expect(blocked.newSessionModel == nil && blocked.newSessionEffort == nil)
        blocked.setNewSessionModel(try #require(harness.agentModels.last))
        blocked.setNewSessionEffort("low")
        blocked.clearNewSessionMode()
        blocked.clearNewSessionTabRange()
        blocked.clearNewSessionEffort()
        #expect(try Data(contentsOf: harness.settingsURL) == saved)
        harness.keys.failure = nil
        blocked.retryReadingSettings()
        try await harness.settled(blocked)
        #expect(blocked.newSessionModel == harness.agentModels.first && blocked.newSessionEffort == "high")
    }

    private func readyService(_ harness: Harness) async throws -> AgentService {
        let service = try harness.makeService()
        try await harness.settled(service)
        // Prepare the in-memory seal without opening the outside-client endpoint.
        try await service.setAllowsOutsideClients(false)
        return service
    }

    private func context(_ harness: Harness) -> AgentComposerContext {
        let persona = FakeHost.defaultPersona.id
        let space = harness.host.spaces(in: persona)[0]
        return AgentComposerContext(personaID: persona, spaceID: space.id, place: space.name, tab: nil)
    }

    private func recorded(_ harness: Harness) async throws {
        let key = try #require(harness.keys.key)
        let opened = try #require(SealedSettingsFile<AgentSettings>.open(try Data(contentsOf: harness.settingsURL), with: key))
        try await waitUntil { harness.keys.generation == opened.generation }
    }
}
