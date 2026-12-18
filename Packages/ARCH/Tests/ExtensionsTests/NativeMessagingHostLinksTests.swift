// The proof gate over the links that host discovery makes (`docs/password-managers.md`, Host discovery and Proof gate): the gate refuses an unproven caller under the link a pass is about to make, both while the runtimes are told and once the link exists. A manifest in a temporary folder stands for another browser's host folder, a shell script for the native app, and no test reads a real browser's folder or runs `codesign`.
@testable import Extensions
import Foundation
import Testing

/// A native app for the tests: a shell script that writes each message back, in a folder of the test's own.
@discardableResult
func writeApp(in folder: TemporaryFolder) throws -> URL {
    let script = folder.url.appendingPathComponent("Apps/echo.sh")
    try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("#!/bin/sh\nexec cat\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return script
}

/// Writes the host manifest `<name>.json` into `directory` for the app at `app`, accepting the extensions with `extensionIDs`; `fields` replace or add fields.
@discardableResult
func writeHostManifest(_ name: String, into directory: URL, app: URL, description: String = "Example App", allowing extensionIDs: [String],
                               fields: [String: Any] = [:]) throws -> URL {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let manifest: [String: Any] = ["name": name, "description": description, "path": app.path, "type": "stdio",
                                   "allowed_origins": extensionIDs.map { "chrome-extension://\($0)/" }]
    let file = directory.appendingPathComponent(name + ".json")
    try JSONSerialization.data(withJSONObject: manifest.merging(fields) { $1 }).write(to: file)
    return file
}

/// What a closure that the tests hand out records.
@MainActor
private final class Recorded<Value> {
    var values: [Value] = []
}

/// Counts the questions about a helper's launch constraints and answers each with `answer`. The pass asks off the main thread.
private final class LaunchConstraintAnswers: @unchecked Sendable {
    private let lock = NSLock()
    private var asked = 0
    let answer: Bool?

    init(_ answer: Bool?) {
        self.answer = answer
    }

    func ask(_ url: URL) -> Bool? {
        lock.withLock { asked += 1 }
        return answer
    }
}

@MainActor
@Suite struct HostLinkGateTests {
    private let folder = TemporaryFolder()
    private let extensionID = String(repeating: "a", count: 32)

    /// Arch's folder.
    private var arch: URL { folder.url.appendingPathComponent("Arch/NativeMessagingHosts", isDirectory: true) }

    /// A folder that stands for another browser's host folder, which the test creates when it writes into it.
    private func vendor(_ number: Int) -> URL {
        folder.url.appendingPathComponent("Vendor \(number)/NativeMessagingHosts", isDirectory: true)
    }

    private func links(_ folders: [URL], answers: LaunchConstraintAnswers = LaunchConstraintAnswers(nil)) -> NativeMessagingHostLinks {
        NativeMessagingHostLinks(directory: arch, folders: folders) { answers.ask($0) }
    }

    @Test func countsTheLinksAPassIsAboutToMake() async throws {
        let app = try writeApp(in: folder)
        try writeHostManifest("org.example.app", into: vendor(1), app: app, allowing: [extensionID])
        let links = links([vendor(1)])
        let caller = NativeMessagingCaller(extensionID: extensionID, isProven: false)
        let refusals = Recorded<String?>()
        links.gateWidens = { [weak links] in refusals.values.append(links?.refusal(of: caller)) }
        // Read before the pass, so that what the runtimes are told can count only the link the pass announces.
        #expect(links.refusal(of: caller) == nil)
        await links.update()
        // The gate refuses the caller when the runtimes are told, before the link exists, and after it does.
        #expect(!refusals.values.isEmpty && refusals.values.allSatisfy { $0 != nil } && links.refusal(of: caller) != nil)
    }
}
