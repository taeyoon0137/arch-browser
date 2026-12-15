// The import step's line about the browser import: it offers Import from Browser… only while no import runs, offers Cancel while the sheet is open or the import runs, and every end of an import, with or without anything brought, failed or stopped, frees the button again.
import Foundation
import Testing
@testable import Import
@testable import Onboarding

@Suite struct OnboardingImportStatusTests {
    private static func outcome(lines: [String] = [], failures: [String] = [], hasAdditions: Bool, wasStopped: Bool = false) -> BrowserImportOutcome {
        BrowserImportOutcome(lines: lines, failures: failures, hasAdditions: hasAdditions, wasStopped: wasStopped)
    }

    @Test func beforeAnImportTheStepSaysNothingAndOffersTheImport() {
        let status = OnboardingImportStatus(.idle)
        #expect(status.text == nil)
        #expect(status.canStart)
        #expect(!status.canCancel)
    }

    @Test func whileTheSheetIsOpenOrTheImportRunsCancelShowsAndTheButtonWaits() {
        let states: [BrowserImportState] = [.choosing] + [.addingItems, .readingCookies, .addingCookies, .addingHistory].map { .importing($0) }
        for state in states {
            let status = OnboardingImportStatus(state)
            #expect(status.text != nil)
            #expect(status.canCancel)
            #expect(!status.canStart)
            #expect(!status.isFailure)
        }
        #expect(OnboardingImportStatus(.importing(.readingCookies)).showsProgress)
        #expect(!OnboardingImportStatus(.choosing).showsProgress)
    }

    @Test func everyEndFreesTheButtonAndShowsTheSummary() {
        let ends: [(BrowserImportOutcome, isFailure: Bool)] = [
            (Self.outcome(lines: ["Added 2 pinned tabs."], hasAdditions: true), false),
            (Self.outcome(lines: ["Added 2 pinned tabs."], failures: ["The cookies could not be read."], hasAdditions: true), false),
            (Self.outcome(lines: ["Everything checked was in Arch already."], hasAdditions: false), false),
            (Self.outcome(failures: ["The cookies could not be read."], hasAdditions: false), true),
            (Self.outcome(failures: ["Stopped."], hasAdditions: false, wasStopped: true), true),
        ]
        for (outcome, isFailure) in ends {
            let status = OnboardingImportStatus(.finished(outcome))
            #expect(status.text != nil)
            #expect(status.canStart)
            #expect(!status.canCancel)
            #expect(!status.showsProgress)
            #expect(status.isFailure == isFailure)
            #expect(status.details == outcome.lines + outcome.failures)
        }
    }
}
