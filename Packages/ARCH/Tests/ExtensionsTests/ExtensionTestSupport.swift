// What the extension tests share: a temporary folder of each test's own.
import Foundation

/// A folder of its own for one test's files, removed when the test ends.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArchExtensionsTests-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
