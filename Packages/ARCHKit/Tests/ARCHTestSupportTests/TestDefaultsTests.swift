// The test defaults helper removes its domain and the domain's file, and no test makes a defaults suite without it, so that `swift test` leaves no files in the user's Preferences folder.
import ARCHTestSupport
import Foundation
import Testing

@Suite struct TestDefaultsTests {
    @Test func removingTheSuiteEmptiesItAndDeletesItsFile() throws {
        let suite = TestDefaults()
        defer { suite.remove() }
        suite.defaults.set("value", forKey: "key")
        #expect(suite.defaults.string(forKey: "key") == "value")
        #expect(suite.defaults.persistentDomain(forName: suite.domain)?["key"] as? String == "value")
        CFPreferencesAppSynchronize(suite.domain as CFString)
        #expect(FileManager.default.fileExists(atPath: suite.file.path))
        suite.remove()
        #expect(!FileManager.default.fileExists(atPath: suite.file.path))
        #expect(suite.defaults.object(forKey: "key") == nil)
    }

    @Test func releasingTheSuiteDeletesItsFile() {
        var file: URL?
        do {
            let suite = TestDefaults()
            suite.defaults.set(true, forKey: "key")
            CFPreferencesAppSynchronize(suite.domain as CFString)
            file = suite.file
            #expect(FileManager.default.fileExists(atPath: suite.file.path))
            withExtendedLifetime(suite) {}
        }
        #expect(file.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
    }

    /// The suite's file is in the temporary folder, so the preferences daemon, which writes an empty file again in `~/Library/Preferences` for a removed domain, never writes one there.
    @Test func theSuitesFileIsOutsideThePreferencesFolder() {
        let suite = TestDefaults()
        defer { suite.remove() }
        suite.defaults.set(1, forKey: "key")
        CFPreferencesAppSynchronize(suite.domain as CFString)
        let preferences = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences", isDirectory: true)
        #expect(suite.file.deletingLastPathComponent().standardizedFileURL == TestDefaults.folder.standardizedFileURL)
        #expect(!FileManager.default.fileExists(atPath: preferences.appendingPathComponent("\(suite.name).plist").path))
    }

    /// Every test source makes its defaults suites through `TestDefaults`, which removes them; a suite made or a domain written another way would leave a file behind on every run. The check reads the code without its `//` comments, finds `UserDefaults(suiteName:` and `.init(suiteName:` with any spacing or line breaks, `addSuite(named:`, `setPersistentDomain(`, and the function that sets a value in an app's preferences, and allows only the helper's own line that makes the suite.
    @Test func noTestMakesADefaultsSuiteWithoutTheHelper() throws {
        let thisFile = URL(fileURLWithPath: #filePath).standardizedFileURL
        let packages = thisFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let helper = packages.appendingPathComponent("ARCHKit/Tests/ARCHTestSupport/TestDefaults.swift").standardizedFileURL.path
        // Split, so that this file passes the check itself.
        let allowedInHelper: Set<String> = ["guard let defaults = UserDefaults" + #"(suiteName: domain) else { preconditionFailure("No defaults suite named \(name).") }"#]
        let pattern = try Self.pattern(), comment = try Self.comment()
        var scanned: [String] = [], offenders: [String] = []
        for folder in ["ARCH/Tests", "ARCHKit/Tests"] {
            let files = try #require(FileManager.default.enumerator(at: packages.appendingPathComponent(folder), includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let path = file.standardizedFileURL.path
                scanned.append(path)
                let text = try String(contentsOf: file, encoding: .utf8)
                let code = comment.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "") as NSString
                for match in pattern.matches(in: code as String, range: NSRange(location: 0, length: code.length)) {
                    let line = code.substring(with: code.lineRange(for: match.range)).trimmingCharacters(in: .whitespacesAndNewlines)
                    if path == helper, allowedInHelper.contains(line) { continue }
                    offenders.append("\(path): \(line)")
                }
            }
        }
        #expect(scanned.count > 100)
        #expect(scanned.contains(helper))
        #expect(scanned.contains(packages.appendingPathComponent("ARCH/Tests/PreferencesTests/LanguageSettingTests.swift").standardizedFileURL.path))
        #expect(offenders.isEmpty, "Make defaults suites with TestDefaults: \(offenders)")
    }

    /// The check's patterns catch the spellings that `noTestMakesADefaultsSuiteWithoutTheHelper` looks for, also after an address's `://`, and skip them in comments.
    @Test func theCheckCatchesEachSpellingOutsideComments() throws {
        let pattern = try Self.pattern(), comment = try Self.comment()
        func found(_ text: String) -> Bool {
            let code = comment.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
            return pattern.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil
        }
        // Each sample is split where the check would match, so that this file passes the check itself.
        let suite = "UserDefaults" + "(suiteName: x)"
        for text in [suite, "UserDefaults" + " (\n suiteName: x)", "UserDefaults.init" + "(suiteName: x)", "let d: UserDefaults? = .init" + "(suiteName: x)",
                     "d.addSuite" + "(named: x)", "d.setPersistentDomain" + "([:], forName: x)", "CFPreferences" + "SetAppValue(k, v, x)",
                     "let url = \"https:/" + "/example.org\"; " + suite] {
            #expect(found(text), "\(text)")
        }
        for text in ["/" + "/ " + suite, "    /" + "// d.addSuite" + "(named: x)"] {
            #expect(!found(text), "\(text)")
        }
    }

    /// Calls that make a defaults suite or write a domain without `TestDefaults`.
    private static func pattern() throws -> NSRegularExpression {
        try NSRegularExpression(pattern: #"UserDefaults\s*(?:\.\s*init\s*)?\(\s*suiteName\s*:|\.\s*init\s*\(\s*suiteName\s*:|addSuite\s*\(\s*named\s*:|setPersistentDomain\s*\(|CFPreferencesSetApp[V]alue"#)
    }

    /// A `//` comment that starts a line or follows a space, which leaves `://` in addresses alone.
    private static func comment() throws -> NSRegularExpression {
        try NSRegularExpression(pattern: #"(?m)(?:^|(?<=\s))//.*$"#)
    }
}
