// Onboarding's state logic on defaults suites of their own: the first-run flag, step movement and skipping, Install in Every Persona's pending copies, and the setup suggestions' window.
import Agent
import ARCHTestSupport
import Foundation
import Testing
@testable import Onboarding

@Suite struct OnboardingStateTests {
    /// The agents' setting as `agent.json` keeps it, counting the saves.
    @MainActor private final class FakeAgentSettings: OnboardingAgentSettings {
        var keepsMacAwake = true
        var canChangeSettings = true
        var saves: [Bool] = []
        func setKeepsMacAwake(_ isOn: Bool) { keepsMacAwake = isOn; saves.append(isOn) }
    }

    @MainActor @Test func theAgentStepsKeepAwakeSwitchSavesTheSettingsOwnValue() {
        let settings = FakeAgentSettings()
        let choice = OnboardingKeepAwakeChoice(settings: settings)
        // On by default, as Settings shows it.
        #expect(choice.isOn && choice.canChange)
        choice.set(false)
        #expect(!choice.isOn && settings.saves == [false])
        choice.set(true)
        #expect(choice.isOn && settings.saves == [false, true])
        // While agent.json cannot be changed, as Settings' switch, it saves nothing.
        settings.canChangeSettings = false
        choice.set(false)
        #expect(choice.isOn && settings.saves == [false, true] && !choice.canChange)
        // Without the agents' service there is nothing to change.
        #expect(!OnboardingKeepAwakeChoice(settings: nil).canChange)
    }

    /// A defaults suite that only this test uses, removed with its file when the test ends. A test keeps it in a local constant, so it ends it with `defer { store.remove() }`, which also keeps it alive until then.
    private final class Defaults {
        private let suite = TestDefaults()
        var defaults: UserDefaults { suite.defaults }
        func remove() { suite.remove() }
    }

    @Test func aNewProfileShowsOnboardingOnceAndAnExistingProfileNever() {
        let fresh = Defaults()
        defer { fresh.remove() }
        #expect(OnboardingRecord(defaults: fresh.defaults).showsAtLaunch(hadSavedSession: false))
        #expect(!OnboardingRecord(defaults: fresh.defaults).showsAtLaunch(hadSavedSession: false))
        let existing = Defaults()
        defer { existing.remove() }
        #expect(!OnboardingRecord(defaults: existing.defaults).showsAtLaunch(hadSavedSession: true))
        // A profile marked at an update does not show it after a later reset of its session either.
        #expect(!OnboardingRecord(defaults: existing.defaults).showsAtLaunch(hadSavedSession: false))
    }

    @Test func theStepsGoForwardAndBackAndTheLastStepFinishes() {
        var flow = OnboardingFlow()
        #expect(flow.step == .welcome && flow.isFirstStep)
        flow.goBack()
        #expect(flow.step == .welcome)
        flow.goForward()
        flow.goForward()
        #expect(flow.step == .passwords)
        flow.goBack()
        #expect(flow.step == .importing)
        flow.goForward()
        flow.goForward()
        #expect(flow.step == .agent && flow.isLastStep && !flow.isFinished)
        flow.goForward()
        #expect(flow.isFinished)
        flow.goBack()
        #expect(flow.step == .agent && flow.isFinished)
    }

    @Test func skipSetupEndsOnboardingFromEveryStep() {
        for step in OnboardingStep.allCases {
            var flow = OnboardingFlow(step: step)
            flow.skipRest()
            #expect(flow.isFinished)
            flow.goForward()
            #expect(flow.step == step)
        }
    }

    @Test func anInstallForEveryPersonaCopiesOnceAfterItLandsInItsPersona() {
        let first = UUID(), second = UUID()
        let manager = OnboardingPasswordManager.all[0].storeID, other = OnboardingPasswordManager.all[1].storeID
        var copies = OnboardingPendingCopies()
        copies.request(manager, in: first, inEveryPersona: true)
        copies.request(other, in: second, inEveryPersona: false)
        #expect(copies.due { _, _ in false }.isEmpty)
        var installed: Set<String> = [other]
        #expect(copies.due { id, _ in installed.contains(id) }.isEmpty)
        installed.insert(manager)
        let due = copies.due { id, persona in installed.contains(id) && persona == first }
        #expect(due.map(\.storeID) == [manager] && due.map(\.persona) == [first])
        #expect(copies.due { _, _ in true }.isEmpty)
    }

    @Test func turningInstallInEveryPersonaOffForgetsTheEarlierRequest() {
        let persona = UUID()
        var copies = OnboardingPendingCopies()
        copies.request("aeblfdkhhhdcdjpifhhbdiojplfjncoa", in: persona, inEveryPersona: true)
        copies.request("aeblfdkhhhdcdjpifhhbdiojplfjncoa", in: persona, inEveryPersona: false)
        #expect(copies.due { _, _ in true }.isEmpty)
    }

    @Test func aStoreSheetClosedWithoutTheInstallDropsOnlyItsRequest() {
        let first = UUID(), second = UUID()
        let manager = OnboardingPasswordManager.all[0].storeID, other = OnboardingPasswordManager.all[1].storeID
        var copies = OnboardingPendingCopies()
        copies.request(manager, in: first, inEveryPersona: true)
        copies.request(other, in: first, inEveryPersona: true)
        copies.drop(manager, in: second)
        #expect(copies.sources.count == 2)
        copies.drop(manager, in: first)
        #expect(copies.sources == [other: first])
        #expect(copies.due { _, _ in true }.map(\.storeID) == [other])
    }

    @Test func thePasswordManagersAreWebStoreExtensions() {
        #expect(OnboardingPasswordManager.all.map(\.name) == ["iCloud Passwords", "1Password"])
        for manager in OnboardingPasswordManager.all {
            #expect(manager.storeID.count == 32 && manager.storeID.allSatisfy { ("a"..."p").contains($0) })
        }
        #expect(OnboardingPasswordManager.all.filter(\.waitsForMacOSList).map(\.name) == ["iCloud Passwords"])
    }

    /// The links open a repository on GitHub over HTTPS, and the issues page is that repository's, so the two cannot point at different projects.
    @Test func theRepositoryLinksPointAtTheProjectsPages() {
        let repository = OnboardingLinks.repository
        #expect(repository.scheme == "https" && repository.host() == "github.com" && repository.pathComponents.count == 3)
        #expect(OnboardingLinks.issues.absoluteString == repository.absoluteString + "/issues")
    }

    @Test func setupSuggestionsLastFourteenDaysOrThreeTasksFromOnboardingsEnd() {
        let store = Defaults()
        defer { store.remove() }
        let window = AgentSetupSuggestionWindow(defaults: store.defaults)
        let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
        #expect(!window.isOpen(at: start))
        window.recordTaskStarted(at: start)
        window.open(at: start)
        #expect(window.isOpen(at: start))
        #expect(window.isOpen(at: start.addingTimeInterval(13 * 86_400)))
        #expect(!window.isOpen(at: start.addingTimeInterval(14 * 86_400)))
        // Reopening onboarding later does not move the start.
        window.open(at: start.addingTimeInterval(10 * 86_400))
        #expect(!window.isOpen(at: start.addingTimeInterval(15 * 86_400)))
        window.recordTaskStarted(at: start)
        window.recordTaskStarted(at: start)
        #expect(window.isOpen(at: start))
        window.recordTaskStarted(at: start)
        #expect(!window.isOpen(at: start))
    }

    @Test func theComposerSuggestsSetupTasksWithoutAPageWhileArchIsNew() {
        let setup = AgentTaskSuggestions.immediate(for: nil, isNewToArch: true)
        #expect(setup.count == AgentTaskSuggestions.count)
        #expect(setup != AgentTaskSuggestions.immediate(for: nil))
        #expect(setup.first == "Suggest how to organize my Spaces and Personas")
    }
}
