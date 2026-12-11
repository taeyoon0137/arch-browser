// A tab's sound state (`TabAudio`): the speaker shows at once, stays through short pauses, and leaves once the page has been quiet for the hold, while the raw state follows the page at once.
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor
@Suite struct TabAudioTests {
    @Test func theSpeakerStaysThroughShortPausesAndLeavesAfterTheHold() async throws {
        let audio = TabAudio(quietHold: .milliseconds(200))
        audio.update(isAudible: true, isMuted: false)
        #expect(audio.isAudible && audio.showsSound)

        // A pause shorter than the hold keeps the speaker; the raw state is quiet at once.
        audio.update(isAudible: false, isMuted: false)
        #expect(!audio.isAudible && audio.showsSound)
        try await Task.sleep(for: .milliseconds(50))
        audio.update(isAudible: true, isMuted: false)
        try await Task.sleep(for: .milliseconds(300))
        #expect(audio.showsSound)

        // A quiet longer than the hold hides it.
        audio.update(isAudible: false, isMuted: false)
        #expect(await eventually { !audio.showsSound })
    }

    @Test func aMutedTabShowsItsSpeakerUntilUnmuted() async throws {
        let audio = TabAudio(quietHold: .milliseconds(100))
        audio.update(isAudible: false, isMuted: true)
        #expect(audio.isMuted && audio.showsSound)
        try await Task.sleep(for: .milliseconds(250))
        #expect(audio.showsSound)
        audio.update(isAudible: false, isMuted: false)
        #expect(!audio.isMuted)
        #expect(await eventually { !audio.showsSound })
    }

    /// Waits for a condition that a timer makes true, for up to five seconds, since the main actor may be busy with other suites.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    @Test func aCallKeepsItsSpeakerThroughSilenceUntilItEnds() async throws {
        let audio = TabAudio(quietHold: .milliseconds(100))
        audio.update(isAudible: true, isMuted: false, holdsAudio: true)
        audio.update(isAudible: false, isMuted: false, holdsAudio: true)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!audio.isAudible && audio.showsSound)
        // The call hangs up: the camera and microphone stop, and the speaker leaves after the hold.
        audio.update(isAudible: false, isMuted: false, holdsAudio: false)
        #expect(audio.showsSound)
        #expect(await eventually { !audio.showsSound })
    }

    @Test func soundChangesDoNotRepublishTheTab() {
        let tab = Tab(id: UUID(), webContents: UnloadedWebContents(url: URL(string: "https://example.com"), title: "Call", engine: .webKit, state: nil), spaceID: UUID(), isPinned: false, personaID: UUID())
        var tabChanges = 0
        let watch = tab.objectWillChange.sink { tabChanges += 1 }
        tab.audio.update(isAudible: true, isMuted: false)
        tab.audio.update(isAudible: false, isMuted: false)
        #expect(tabChanges == 0)
        watch.cancel()
    }
}
