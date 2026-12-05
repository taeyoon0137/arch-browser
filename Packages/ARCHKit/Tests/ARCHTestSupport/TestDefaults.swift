// A defaults suite for one test that leaves no file in the user's Preferences folder. Every test that needs a `UserDefaults` other than the standard one makes it here; `TestDefaultsTests` fails the run when a test makes one another way.
import Foundation

/// A defaults suite whose domain is a file in a temporary folder, removed together with that file when `remove()` runs or the last reference goes away.
///
/// A suite named by a plain domain keeps its property list in `~/Library/Preferences`. After `removePersistentDomain(forName:)`, the preferences daemon writes an empty property list there again a few seconds later, also after the file was deleted and after the test process ended, so deleting the file cannot keep the folder clean. A domain that is an absolute path keeps its property list at that path, and nothing writes it again once it is deleted, so the suite's domain is `domain`, a path in `folder`.
///
/// A test that keeps the suite in a local constant ends it with `defer { suite.remove() }`, because Swift may release a local before the end of its scope while the defaults are still in use. A test type that keeps it in a stored property can rely on the release.
public final class TestDefaults: @unchecked Sendable {
    /// The suite's name, which tests may also use to name their own temporary folders.
    public let name: String
    /// The suite's domain: the absolute path of its file in `folder`, without the `.plist` extension. Code under test that names the domain, such as with `persistentDomain(forName:)`, uses this.
    public let domain: String
    /// The suite's defaults.
    public let defaults: UserDefaults

    /// The temporary folder that holds every suite's file.
    public static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ARCHTestDefaults", isDirectory: true)

    /// Makes the suite `name`, which no other test may use. Without a name, the suite gets a fresh one. The name starts with `test.arch.` or is a UUID.
    public init(named name: String = "test.arch.\(UUID().uuidString)") {
        precondition(name.hasPrefix("test.arch.") || UUID(uuidString: name) != nil, "A test defaults suite's name starts with test.arch. or is a UUID: \(name)")
        self.name = name
        do {
            try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        } catch { preconditionFailure("No folder for test defaults: \(error)") }
        domain = Self.folder.appendingPathComponent(name).path
        guard let defaults = UserDefaults(suiteName: domain) else { preconditionFailure("No defaults suite named \(name).") }
        self.defaults = defaults
    }

    deinit { remove() }

    /// The suite's file.
    public var file: URL { URL(fileURLWithPath: domain + ".plist") }

    /// Empties the suite, writes the change out, and deletes the suite's file.
    public func remove() {
        defaults.removePersistentDomain(forName: domain)
        CFPreferencesAppSynchronize(domain as CFString)
        try? FileManager.default.removeItem(at: file)
    }
}
