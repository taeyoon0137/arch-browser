// Private contexts fail closed before CEF starts, and a private profile's extensions object reaches no runtime of its own. These checks never initialize CEF or open a browser.
import ARCHEngine
import CEFBridge
import Foundation
import Testing
@testable import ARCHEngineChromium

@Suite struct ChromiumPrivateContextTests {
    @Test func anUnavailablePrivateContextNeverFallsBackToTheGlobalProfile() {
        let folder = FileManager.default.temporaryDirectory
        let application = ChromiumApplication(configuration: EngineApplicationConfiguration(userDataDirectory: folder, cacheDirectory: folder))
        var answered = false
        application.createEphemeralBrowserContext { result in
            answered = true
            switch result {
            case .success: Issue.record("An uninitialized engine supplied a private context")
            case .failure(let error): #expect(error is EngineBrowserContextError)
            }
        }
        #expect(answered)
    }

    @Test func aPrivateContextWithoutAPersonaProfileFailsClosedAsAnEphemeralOne() {
        let folder = FileManager.default.temporaryDirectory
        let application = ChromiumApplication(configuration: EngineApplicationConfiguration(userDataDirectory: folder, cacheDirectory: folder))
        for origin in [nil, ChromiumBrowserContext(requestContext: .global)] as [ChromiumBrowserContext?] {
            var answered = false
            application.createEphemeralBrowserContext(runsExtensions: true, of: origin) { result in
                answered = true
                if case .success = result { Issue.record("An uninitialized engine supplied a private context") }
            }
            #expect(answered)
        }
    }

    /// A private window's profile runs extensions from the Persona's profile. Its own extensions object only records a load and never calls Chromium's runtime, which would install into the Persona's profile.
    @Test func aPrivateProfileLoadsAndRemovesNothingOfItsOwn() async throws {
        let context = ChromiumBrowserContext(requestContext: .global, isOffTheRecord: true)
        let extensions = try #require(context.extensions)
        let id = "abcdefghijklmnopabcdefghijklmnop"
        try await extensions.load(EngineExtension(id: id, packageURL: URL(fileURLWithPath: "/nonexistent"), permissions: [], sites: []))
        await extensions.removeData(of: id)
        extensions.unload(id)
        await extensions.waitForUnloads()
    }

    /// The app may still hold a profile's extensions object after the profile has gone, as a private window's off-the-record profile goes when the window closes. The object then says so, does nothing, fails a load, and reaches no request context, for an off-the-record profile and a Persona's alike.
    @Test func anExtensionsObjectOutlivingItsProfileDoesNothing() async throws {
        for isOffTheRecord in [true, false] {
            var extensions: (any EngineExtensions)?
            weak var weakContext: ChromiumBrowserContext?
            do {
                let context = ChromiumBrowserContext(requestContext: .global, isOffTheRecord: isOffTheRecord)
                weakContext = context
                extensions = context.extensions
                #expect(extensions?.hasEnded == false)
            }
            #expect(weakContext == nil)
            let ended = try #require(extensions)
            #expect(ended.hasEnded)
            let id = "abcdefghijklmnopabcdefghijklmnop"
            await #expect(throws: (any Error).self) {
                try await ended.load(EngineExtension(id: id, packageURL: URL(fileURLWithPath: "/nonexistent"), permissions: [], sites: []))
            }
            ended.unload(id)
            ended.setAllowsPrivateWindows(true, for: id)
            ended.stopUnloadedExtensions()
            ended.setWindows([], focusedWindowID: nil)
            await ended.removeData(of: id)
            await ended.waitForUnloads()
        }
    }

    @Test func aContextWithExtensionsDisabledOffersNoExtensionRuntime() {
        let context = ChromiumBrowserContext(requestContext: .global, allowsExtensions: false)
        #expect(context.extensions == nil)
    }

    @Test func theBridgeCreatesPrivateStorageWithAnEmptyIndependentCachePath() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/CEFBridge/CEFBridgeRequestContext.mm"), encoding: .utf8)
        let start = try #require(source.range(of: "+ (instancetype)createEphemeralContext {"))
        let end = try #require(source.range(of: "- (void)attachContext:", range: start.upperBound..<source.endIndex))
        let factory = source[start.lowerBound..<end.lowerBound]
        #expect(factory.contains("initWithProfilePath:@\"\""))
        #expect(factory.contains("CefString(&settings.cache_path) = profile.UTF8String"))
        #expect(factory.contains("CefRequestContext::CreateContext(settings, readiness)"))
        #expect(!factory.contains("GetGlobalContext"))
    }

    /// A private profile without a Persona's profile is an off-the-record profile of the extension-free parent, never one with an empty cache path, which CEF makes of the default Persona's profile, whose extensions allowed off the record would run there.
    @Test func aPrivateProfileWithoutAPersonaIsMadeOfTheExtensionFreeParent() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/ARCHEngineChromium/ChromiumEngine.swift"), encoding: .utf8)
        let start = try #require(source.range(of: "public func createEphemeralBrowserContext(completion:"))
        let end = try #require(source.range(of: "public func createEphemeralBrowserContext(runsExtensions:", range: start.upperBound..<source.endIndex))
        let factory = source[start.lowerBound..<end.lowerBound]
        #expect(factory.contains("ARCHCEFRequestContext.makeOffTheRecord(of: parent)"))
        #expect(factory.contains("chromiumRootCache.appendingPathComponent(Self.extensionFreeProfileName)"))
        #expect(!factory.contains("makeEphemeral()"))
        #expect(ChromiumApplication.extensionFreeProfileName == "Private")
    }

    @Test func theBridgeCreatesAnOffTheRecordProfileOfTheParentsProfileOnly() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/CEFBridge/CEFBridgeRequestContext.mm"), encoding: .utf8)
        let start = try #require(source.range(of: "+ (instancetype)createOffTheRecordContextOf:"))
        let end = try #require(source.range(of: "- (instancetype)initWithProfilePath:", range: start.upperBound..<source.endIndex))
        let factory = source[start.lowerBound..<end.lowerBound]
        #expect(factory.contains("CefRequestContext::CreateOffTheRecordContext(parentContext, readiness)"))
        #expect(!factory.contains("GetGlobalContext"))
        #expect(!factory.contains("CreateContext(settings"))
    }
}
