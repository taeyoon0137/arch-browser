import ARCHTestSupport
@testable import Browsing
import Testing

@Suite struct WhatsNewTests {
    /// The shipped notes have a release heading, and their instructions stay out of the page.
    @Test func bundledNotesHaveALatestHeadingAndHideTheirComments() throws {
        let notes = WhatsNewNotes.bundled
        #expect(notes.latestHeading?.isEmpty == false)
        #expect(!notes.text.contains("<!--"))
        #expect(InternalPage(address: "whats-new://") == .whatsNew)
    }

    /// The page opens once per new heading, never for a new profile, and not again for notes that did not change.
    @Test func opensOnceForEachNewHeading() {
        let suite = TestDefaults()
        defer { suite.remove() }
        let record = WhatsNewRecord(defaults: suite.defaults)
        let first = WhatsNewNotes(source: "<!-- How to write it -->\n\n## 1.0\n\n- One")
        let next = WhatsNewNotes(source: "## 1.1\n\n- Two\n\n## 1.0\n\n- One")
        #expect(first.latestHeading == "1.0")
        #expect(!record.opensAtLaunch(first, isFirstRun: true))
        #expect(!record.opensAtLaunch(first, isFirstRun: false))
        #expect(record.opensAtLaunch(next, isFirstRun: false))
        #expect(!record.opensAtLaunch(next, isFirstRun: false))
        #expect(!record.opensAtLaunch(WhatsNewNotes(source: ""), isFirstRun: false))
    }
}
