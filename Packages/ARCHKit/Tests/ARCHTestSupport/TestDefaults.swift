// A defaults suite for one test that leaves no file in the user's Preferences folder. Every test that needs a `UserDefaults` other than the standard one makes it here; `TestDefaultsTests` fails the run when a test makes one another way.
import Foundation

/// A defaults suite that is removed, together with its file, when `remove()` runs or the last reference goes away.
///
/// macOS keeps an empty property list in `~/Library/Preferences` for a domain that `removePersistentDomain(forName:)` empties, so removing the domain alone leaves one file per suite name behind, and fresh names on every run fill the folder. `remove()` also deletes that file.
///
/// A test that keeps the suite in a local constant ends it with `defer { suite.remove() }`, because Swift may release a local before the end of its scope while the defaults are still in use. A test type that keeps it in a stored property can rely on the release.
public final class TestDefaults: @unchecked Sendable {
    /// The suite's domain name.
    public let name: String
    /// The suite's defaults.
    public let defaults: UserDefaults

    /// Makes the suite `name`, which no other test may use. Without a name, the suite gets a fresh one. The name starts with `test.arch.` or is a UUID, so that the suite can never be a domain of the user's, such as Arch's own, whose file `remove()` would delete.
    public init(named name: String = "test.arch.\(UUID().uuidString)") {
        precondition(name.hasPrefix("test.arch.") || UUID(uuidString: name) != nil, "A test defaults suite's name starts with test.arch. or is a UUID: \(name)")
        self.name = name
        guard let defaults = UserDefaults(suiteName: name) else { preconditionFailure("No defaults suite named \(name).") }
        self.defaults = defaults
    }

    deinit { remove() }

    /// Empties the suite, writes the change out, and deletes the suite's file in the user's Preferences folder if one is there.
    public func remove() {
        defaults.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        try? FileManager.default.removeItem(at: Self.file(name))
    }

    /// Where macOS keeps the domain `name` for the current user.
    public static func file(_ name: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(name).plist")
    }
}
