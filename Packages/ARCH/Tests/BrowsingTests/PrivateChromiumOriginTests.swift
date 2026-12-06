// Which Persona's profile a private window's profile is made of, with fake engines that run extensions. No native window, engine process, or page is launched.
import ARCHEngine
import Foundation
import Testing
@testable import Browsing

@MainActor @Suite struct PrivateChromiumOriginTests {
    private func fixture(_ body: (BrowserSession, SessionTestEngine, SessionTestEngine) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ArchPrivateChromiumOriginTests-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let webKit = SessionTestEngine(kind: .webKit)
        let chromium = SessionTestEngine(kind: .chromium)
        for engine in [webKit, chromium] {
            engine.capabilities = [.extensions]
            engine.extensionRuntimeVersion = "1"
        }
        let registry = EngineRegistry()
        registry.register(webKit)
        registry.register(chromium)
        let session = try BrowserSession(testRegistry: registry, directory: directory)
        try await body(session, webKit, chromium)
        for window in session.windows where window.isPrivate { session.windowWillClose(window) }
    }

    /// A WebKit private tab starts no Persona's profile and is made of none; a Chromium private tab is made of the originating Persona's Chromium profile, which starts for it.
    @Test func onlyChromiumPrivateProfilesAreMadeOfTheOriginatingPersonasProfile() async throws {
        try await fixture { session, webKit, chromium in
            let work = session.addPersona(named: "Work")
            let window = session.makePrivateWindow(origin: work.id)
            let webKitStarts = webKit.persistentStorageIDs
            _ = try #require(session.openPrivateTab(url: URL(string: "https://private.invalid/webkit"), in: window, engine: .webKit))
            #expect(webKit.persistentStorageIDs == webKitStarts)
            #expect(webKit.privateProfileOrigins == [nil])

            _ = try #require(session.openPrivateTab(url: URL(string: "https://private.invalid/chromium"), in: window, engine: .chromium))
            #expect(chromium.persistentStorageIDs.last == work.id)
            let workProfile = try #require(chromium.personaContexts.last)
            #expect(chromium.privateProfileOrigins == [ObjectIdentifier(workProfile)])
        }
    }

    /// When the originating Persona's Chromium profile does not open, the private profile is made of no Persona's profile, so the engine makes one that runs no Persona's extensions, never the default Persona's.
    @Test func aChromiumPrivateProfileWithoutItsPersonasProfileIsMadeOfNone() async throws {
        try await fixture { session, _, chromium in
            let work = session.addPersona(named: "Work")
            chromium.unavailableStorageID = work.id
            let window = session.makePrivateWindow(origin: work.id)
            let defaultStarts = chromium.persistentStorageIDs.filter { $0 == nil }.count
            let tab = try #require(session.openPrivateTab(url: URL(string: "https://private.invalid/chromium"), in: window, engine: .chromium))
            #expect(tab.engineKind == .chromium)
            #expect(chromium.privateProfileOrigins == [nil])
            #expect(chromium.persistentStorageIDs.filter { $0 == nil }.count == defaultStarts)
        }
    }
}
