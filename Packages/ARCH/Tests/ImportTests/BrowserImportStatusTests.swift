// The line about the browser import that onboarding's import step and Settings ▸ General show: it offers Import from Browser… only while no import runs, offers Cancel while the sheet is open or the import runs, and every end of an import, with or without anything brought, failed or stopped, frees the button again.
import Foundation
import Testing
@testable import Import

@Suite struct BrowserImportStatusTests {
    private static func outcome(lines: [String] = [], failures: [String] = [], hasAdditions: Bool, wasStopped: Bool = false) -> BrowserImportOutcome {
        BrowserImportOutcome(lines: lines, failures: failures, hasAdditions: hasAdditions, wasStopped: wasStopped)
    }

    @Test func beforeAnImportTheStepSaysNothingAndOffersTheImport() {
        let status = BrowserImportStatus(.idle)
        #expect(status.text == nil)
        #expect(status.canStart)
        #expect(!status.canCancel)
    }

    @Test func whileTheSheetIsOpenOrTheImportRunsCancelShowsAndTheButtonWaits() {
        let states: [BrowserImportState] = [.choosing] + [.addingItems, .readingCookies, .addingCookies, .addingHistory].map { .importing($0) }
        for state in states {
            let status = BrowserImportStatus(state)
            #expect(status.text != nil)
            #expect(status.canCancel)
            #expect(!status.canStart)
            #expect(!status.isFailure)
        }
        #expect(BrowserImportStatus(.importing(.readingCookies)).showsProgress)
        #expect(!BrowserImportStatus(.choosing).showsProgress)
    }

    @Test func everyEndFreesTheButtonAndShowsTheSummary() {
        let ends: [(BrowserImportOutcome, isFailure: Bool)] = [
            (Self.outcome(lines: ["Added 2 pinned tabs."], hasAdditions: true), false),
            (Self.outcome(lines: ["Added 2 pinned tabs."], failures: ["The cookies could not be read."], hasAdditions: true), false),
            (Self.outcome(lines: ["Everything checked was in Arch already."], hasAdditions: false), false),
            (Self.outcome(failures: ["The cookies could not be read."], hasAdditions: false), true),
            (Self.outcome(failures: ["Stopped."], hasAdditions: false, wasStopped: true), true),
            (Self.outcome(hasAdditions: false, wasStopped: true), true),
            (Self.outcome(lines: ["Added 2 pinned tabs."], hasAdditions: true, wasStopped: true), false),
        ]
        for (outcome, isFailure) in ends {
            let status = BrowserImportStatus(.finished(outcome))
            // The status line says what the summary card's title says.
            #expect(status.text == outcome.title)
            #expect(status.canStart)
            #expect(!status.canCancel)
            #expect(!status.showsProgress)
            #expect(status.isFailure == isFailure)
            #expect(status.details == outcome.lines + outcome.failures)
        }
    }
}
