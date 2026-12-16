import ARCHTestSupport
@testable import Browsing
import Testing

@Suite struct WhatsNewTests {
    /// Notes in the shape `scripts/changeset.py release` writes: dates, versions under them, features with a screenshot, paragraphs, and a guide, and fixes.
    private static let notes = WhatsNewNotes(source: """
        <!-- How to write it -->

        ## 2026. 12. 17.

        ### 1.1.0

        The release in short,
        on two lines.

        #### Second Feature

        ![Second Feature](second)

        ^ The page in the picture belongs to its owner.

        It does a second thing,
        on two lines.

        Another paragraph.

        > Open it from Help.

        - A fix.

        ### 1.0.1

        - An earlier fix.

        ## 2026. 12. 16.

        ### 1.0.0

        #### First Feature

        It does a thing.
        """)

    @Test func readsDatesVersionsFeaturesAndFixes() {
        let days = Self.notes.days
        #expect(days.map(\.date) == ["2026. 12. 17.", "2026. 12. 16."])
        #expect(days[0].versions.map(\.number) == ["1.1.0", "1.0.1"])
        #expect(days[0].versions[0].items == [WhatsNewNotes.Item(title: "Second Feature", image: "second", credit: "The page in the picture belongs to its owner.",
                                                                 paragraphs: ["It does a second thing, on two lines.", "Another paragraph."], guide: ["Open it from Help."])])
        #expect(days[0].versions[0].fixes == ["A fix."])
        // A version's summary is the paragraphs before its first feature; a version without them has none, so its page shows no summary box.
        #expect(days[0].versions[0].summary == ["The release in short, on two lines."])
        #expect(days[0].versions[1].summary.isEmpty)
        #expect(days[1].versions[0].summary.isEmpty)
        #expect(days[0].versions[1].fixes == ["An earlier fix."])
        #expect(days[1].versions[0].items.map(\.title) == ["First Feature"])
        #expect(Self.notes.tabTitle == "Arch Changes: 2026. 12. 17.")
        #expect(WhatsNewNotes(source: "<!-- none yet -->").tabTitle == "Arch Changes")
    }

    /// The page opens once per new version, never for a new profile, and not again for notes that did not change.
    @Test func opensOnceForEachNewVersion() {
        let suite = TestDefaults()
        defer { suite.remove() }
        let record = WhatsNewRecord(defaults: suite.defaults)
        let first = WhatsNewNotes(source: "## 2026. 12. 16.\n\n### 1.0.0\n\n- One")
        #expect(!record.opensAtLaunch(first, isFirstRun: true))
        #expect(!record.opensAtLaunch(first, isFirstRun: false))
        #expect(record.opensAtLaunch(Self.notes, isFirstRun: false))
        #expect(!record.opensAtLaunch(Self.notes, isFirstRun: false))
        #expect(!record.opensAtLaunch(WhatsNewNotes(source: ""), isFirstRun: false))
        #expect(InternalPage(address: "whats-new://") == .whatsNew)
    }
}
