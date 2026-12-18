// Tests that a plugin page script's guard runs its body only where the granted sites cover the page, also after the page replaced the built-ins a guard could use, and that a source escaping the guard is refused.
// It also holds the secret store in memory and the temporary folder that the other test files of this target share.
import ARCHEngine
import Foundation
import JavaScriptCore
import Testing
@testable import Plugins

@MainActor
@Suite struct PluginPageScriptTests {
    private let world = PluginID(rawValue: "org.example.page-script")!.pageScriptWorld

    @Test func startsOnlyWhereTheGrantCoversThePage() throws {
        let script = PluginPageScript(matches: [try MatchPattern("*://*/docs/*")], source: "ran = arch; // A final comment")
        let engineScript = try #require(script.engineScript(world: world, sites: [try MatchPattern("https://example.org/*"), try MatchPattern("https://*.a.example.org/*")]))
        let cases: [(String, Bool)] = [
            ("https://example.org/docs/a", true),
            ("https://b.example.org/docs/a", false),
            ("http://example.org/docs/a", false),
        ]
        // On Chromium, a document-end script's guard runs after the page's scripts.
        // Those scripts may have replaced built-ins and added properties to prototypes.
        let pageChanges = """
        Array.prototype.some = function () { return true; };
        String.prototype.slice = function () { return "https"; };
        String.prototype.indexOf = function () { return -1; };
        String.prototype.endsWith = function () { return true; };
        Object.prototype.host = "other.example";
        """
        for page in ["", pageChanges] {
            for (address, runs) in cases {
                let context = try #require(JSContext())
                context.setObject(location(address), forKeyedSubscript: "location" as NSString)
                context.evaluateScript("var ran = null; const channel = {};\n" + page)
                context.evaluateScript("(\(engineScript.source))(channel);")
                #expect(context.evaluateScript("ran === channel").toBool() == runs, "\(address)\(page.isEmpty ? "" : " after page changes")")
            }
        }
    }

    @Test func leavesOutSourcesThatAreNotFunctionBodiesOnTheirOwn() throws {
        let sites = [try MatchPattern("https://example.org/*")]
        // It closes the brackets of the function it would run in, and would then run on every page.
        let source = "})(channel); }, (channel) => { ran = channel; ((arch) => {"
        #expect(PluginPageScript(matches: sites, source: source).engineScript(world: world, sites: sites) == nil)
    }
}

/// The parts of `location` that page scripts read, as a browser writes them for `address`.
private func location(_ address: String) -> [String: String] {
    let url = URL(string: address)!
    let path = url.path()
    return ["protocol": url.scheme!.lowercased() + ":", "hostname": url.host()?.lowercased() ?? "", "pathname": path.isEmpty ? "/" : path, "href": address]
}

/// Stores secrets in memory by service and account, so tests never touch the Keychain.
/// The scoped secrets call it on their own queue. It records whether a read ran on the main thread.
final class MemorySecretStore: PluginSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String: String] = [:]
    private var mainThreadReads = 0

    func secret(service: String, account: String) throws -> String? {
        lock.withLock {
            if Thread.isMainThread { mainThreadReads += 1 }
            return stored[service + " " + account]
        }
    }

    func setSecret(_ secret: String?, service: String, account: String) throws {
        lock.withLock { stored[service + " " + account] = secret }
    }

    func containsSecret(service: String, account: String) throws -> Bool {
        lock.withLock { stored[service + " " + account] != nil }
    }

    func secretCount(service: String, accountPrefix: String) throws -> Int {
        lock.withLock { stored.keys.filter { $0.hasPrefix(service + " " + accountPrefix) }.count }
    }

    func secretAccounts(service: String, accountPrefix: String) throws -> [String] {
        lock.withLock { stored.keys.filter { $0.hasPrefix(service + " " + accountPrefix) }.map { String($0.dropFirst(service.count + 1)) } }
    }

    func removeSecrets(service: String?, accountPrefix: String) throws {
        lock.withLock {
            stored = stored.filter { key, _ in
                let parts = key.split(separator: " ", maxSplits: 1)
                let isOfService = service.map { parts[0] == $0 } ?? parts[0].hasPrefix(PluginKeychain.servicePrefix)
                return !(isOfService && parts[1].hasPrefix(accountPrefix))
            }
        }
    }
}

/// A folder of its own for one test's files, removed when the test ends.
final class TemporaryFolder {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArchPluginsTests-\(UUID().uuidString)", isDirectory: true)

    deinit {
        try? FileManager.default.removeItem(at: url)
    }
}
