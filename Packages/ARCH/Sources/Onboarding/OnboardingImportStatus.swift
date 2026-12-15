// What onboarding's import step says about the browser import: nothing before it starts, the step it runs with Cancel, and how it ended.
import Import

/// The import step's line about the browser import, from the import's state.
struct OnboardingImportStatus: Equatable {
    /// What the step says, or nil before an import starts.
    let text: String?
    /// The summary's lines and failures once the import ends.
    let details: [String]
    /// Whether a spinner shows beside the text, while the import runs.
    let showsProgress: Bool
    /// Whether Cancel shows: while the sheet is open or the import runs.
    let canCancel: Bool
    /// Whether Import from Browser… can start an import: none runs and no sheet is open.
    let canStart: Bool
    /// Whether the import ended without bringing anything and with failures, which the step marks as a failure.
    let isFailure: Bool

    init(_ state: BrowserImportState) {
        switch state {
        case .idle:
            (text, details, showsProgress, canCancel, canStart, isFailure) = (nil, [], false, false, true, false)
        case .choosing:
            (text, details, showsProgress, canCancel, canStart, isFailure) = (localized("Choose what to bring in the import window."), [], false, true, false, false)
        case .importing(let phase):
            (text, details, showsProgress, canCancel, canStart, isFailure) = (Self.text(of: phase), [], true, true, false, false)
        case .finished(let outcome):
            let failed = !outcome.hasAdditions && !outcome.failures.isEmpty
            let text = outcome.wasStopped ? localized("The import stopped.")
                : failed ? localized("The import could not bring anything.") : outcome.hasAdditions ? localized("The import finished.") : localized("Nothing was imported.")
            (self.text, details, showsProgress, canCancel, canStart, isFailure) = (text, outcome.lines + outcome.failures, false, false, true, failed)
        }
    }

    private static func text(of phase: BrowserImportPhase) -> String {
        switch phase {
        case .addingItems: return localized("Adding Pinned Tabs, Spaces, and settings\u{2026}")
        case .readingCookies: return localized("Reading cookies. macOS may ask for your password to let Arch use the browser\u{2019}s key\u{2026}")
        case .addingCookies: return localized("Adding cookies\u{2026}")
        case .addingHistory: return localized("Adding history\u{2026}")
        }
    }
}
