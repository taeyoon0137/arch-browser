// Settings ▸ About Arch shows only values Arch reads: the bundle's version keys, the engines' versions, and the dates of its data folder and app bundle.
import Foundation
import Testing
@testable import Preferences

@Suite struct AboutFactsTests {
    @Test func theChromiumLineNamesChromiumCEFAndThePinnedRelease() {
        let version = "156.0.108-arch-8078.3754+g41ab757+chromium-156.0.8078.129"
        #expect(AboutFacts.chromiumLine(cefVersion: version, release: "arch-8078-20") == "156.0.8078.129 (CEF 156.0.108, arch-8078-20)")
        // A build from a tried distribution names no release.
        #expect(AboutFacts.chromiumLine(cefVersion: version, release: nil) == "156.0.8078.129 (CEF 156.0.108)")
        #expect(AboutFacts.chromiumLine(cefVersion: version, release: "") == "156.0.8078.129 (CEF 156.0.108)")
        // A version without Chromium's part shows as it is, and none shows nothing.
        #expect(AboutFacts.chromiumLine(cefVersion: "156.0.108", release: nil) == "156.0.108")
        #expect(AboutFacts.chromiumLine(cefVersion: nil, release: "arch-8078-20") == nil)
        #expect(AboutFacts.chromiumLine(cefVersion: "", release: nil) == nil)
    }

    @Test func aBareBuildLeavesOutWhatItsBundleDoesNotName() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AboutFactsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let bundle = try #require(Bundle(url: folder))
        let facts = AboutFacts.current(bundle: bundle)
        #expect(facts.version.isEmpty && facts.build == nil && facts.commit == nil)
        // Only an app bundle has an install date.
        #expect(facts.installed == nil)
    }
}
