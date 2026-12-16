// Which moment of a session or client plays which sound effect, when it stays quiet, and that the notices for the same moments carry no sound.
import AI
import ARCHTestSupport
import AppKit
import Foundation
import Testing
import UserNotifications
@testable import Agent
@testable import Controls

@MainActor @Suite(.serialized) struct SoundEffectTests {
    private func start(_ service: AgentService, _ harness: Harness) async throws -> (AgentSession, FakeRunner) {
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Summarize this tab", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: .askBeforeActing, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, runner)
    }

    @Test func aTurnThatEndsOnItsOwnOrFailsPlaysItsSoundAndAStoppedTurnPlaysNone() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (session, runner) = try await start(service, harness)
        runner.emit(.turnFinished(.completed))
        try await waitUntil { session.state == .done }
        #expect(harness.sounds == [.finished] && harness.soundOwners == [session.id])

        try session.send("Again")
        runner.emit(.turnFailed(.invalidRequest("Fixture failure")))
        try await waitUntil { session.state == .turnFailed }
        #expect(harness.sounds == [.finished, .failed])

        try session.send("Once more")
        session.stop()
        runner.emit(.turnFinished(.stopped))
        try await waitUntil { session.state == .stopped }
        #expect(harness.sounds == [.finished, .failed])
    }

    @Test func aWaitingCardPlaysOnceWhileItsOwnersCardsWait() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try harness.makeService()
        let (session, _) = try await start(service, harness)
        func question(_ text: String) -> AgentApproval {
            AgentApproval(ownerID: session.id, clientName: "Fixture", isOutsideClient: false, kind: .question([]), isSensitive: false,
                          offers: [.cancel("")], action: "The agent asks you a question", agentSays: text,
                          createdAt: Date(), deadline: Date().addingTimeInterval(30))
        }
        let first = question("First"), second = question("Second")
        service.approvals.open(first) { _ in }
        service.approvals.open(second) { _ in }
        #expect(harness.sounds == [.waiting] && harness.soundOwners == [session.id])
        #expect(await service.approvals.answer(first.id, with: .cancel("")))
        #expect(await service.approvals.answer(second.id, with: .cancel("")))
        let later = question("Later")
        service.approvals.open(later) { _ in }
        #expect(harness.sounds == [.waiting, .waiting])
        #expect(await service.approvals.answer(later.id, with: .cancel("")))
    }

    @Test func theCueIsQuietWhereTheUserLooksSofterInArchAndFullInTheBackground() {
        let moments: [AgentSoundMoment] = [.finished, .failed, .waiting]
        #expect(Set(moments.map(AgentSounds.name(for:))).count == moments.count)
        for moment in moments {
            #expect(NSSound(named: AgentSounds.name(for: moment)) != nil)
            #expect(AgentSounds.cue(for: moment, appIsActive: true, viewsOwner: true) == nil)
            #expect(AgentSounds.cue(for: moment, appIsActive: true, viewsOwner: false)?.volume == 0.5)
            // A key window does not count while Arch is in the background.
            #expect(AgentSounds.cue(for: moment, appIsActive: false, viewsOwner: true)?.volume == 1)
            #expect(AgentSounds.cue(for: moment, appIsActive: false, viewsOwner: false) == AgentSoundCue(name: AgentSounds.name(for: moment), volume: 1))
        }
    }

    @Test func soundEffectsFollowArchsSettingAndTheSystemsInterfaceSounds() throws {
        let suite = TestDefaults()
        defer { suite.remove() }
        let defaults = suite.defaults
        #expect(SoundEffects.enabledByDefault && SoundEffects.areEnabled(defaults, followsSystem: true))
        defaults.set(0, forKey: SoundEffects.systemInterfaceSoundsKey)
        #expect(!SoundEffects.areEnabled(defaults, followsSystem: true))
        // With a flag off, only Arch's setting counts.
        #expect(SoundEffects.areEnabled(defaults, followsSystem: false))
        defaults.set(1, forKey: SoundEffects.systemInterfaceSoundsKey)
        #expect(SoundEffects.areEnabled(defaults, followsSystem: true))
        defaults.set(false, forKey: SoundEffects.defaultsKey)
        #expect(!SoundEffects.areEnabled(defaults, followsSystem: true) && !SoundEffects.areEnabled(defaults, followsSystem: false))
    }

    @Test func theNoticesForTheSameMomentsCarryNoSoundOfTheirOwn() {
        let owner = UUID()
        for request in [AgentAttention.request(for: owner), AgentAttention.endedRequest(for: owner, failed: false), AgentAttention.endedRequest(for: owner, failed: true)] {
            #expect(request.content.sound == nil)
        }
    }
}
