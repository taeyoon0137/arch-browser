// WebKit's user style sheets through its private `_WKUserStyleSheet` (`docs/engine-protocol.md`, Tier 2): they apply in the requested order, a change keeps the sheets that lead in that order and replaces only those after the first difference, and turning the feature's flag off removes them until it turns on again. The tests use a private profile and load no page from the network.
import ARCHEngine
@testable import ARCHEngineWebKit
import ARCHPrivateAPI
import Foundation
import Testing

// Serialized: the flag test turns a process-wide flag off, which the other test must not see.
@MainActor @Suite(.serialized) struct WebKitUserStyleSheetTests {
    private let browser: any EngineBrowser

    init() throws {
        let folder = FileManager.default.temporaryDirectory
        let application = try #require(WebKitEngine().makeApplication(configuration: EngineApplicationConfiguration(userDataDirectory: folder, cacheDirectory: folder)) as? WebKitApplication)
        browser = application.createBrowser(context: application.makeBrowserContext(storageIdentifier: nil, dataStore: .nonPersistent()))
    }

    @Test func sheetsApplyInOrderAndAChangeReplacesOnlyTheSheetsAfterIt() async throws {
        let first = EngineUserStyleSheet(source: "p { color: rgb(255, 0, 0); }"), second = EngineUserStyleSheet(source: "p { color: rgb(0, 0, 255); }")
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration(userStyleSheets: [first, second])) as? WebKitWebContents)
        try #require(tab.appliesUserStyleSheets)
        tab.webView.loadHTMLString("<!doctype html><p id=\"text\">Text</p><p id=\"own\" style=\"color: rgb(0, 128, 0)\">Own</p>", baseURL: nil)
        #expect(try await colors(in: tab, until: "rgb(0, 0, 255)|rgb(0, 128, 0)") == "rgb(0, 0, 255)|rgb(0, 128, 0)")
        let kept = try #require(tab.userContent.installedStyleSheets.first?.object)
        tab.setUserStyleSheets([first, EngineUserStyleSheet(source: "p { color: rgb(255, 0, 255); }")])
        #expect(try await colors(in: tab, until: "rgb(255, 0, 255)|rgb(0, 128, 0)") == "rgb(255, 0, 255)|rgb(0, 128, 0)")
        #expect(tab.userContent.installedStyleSheets.count == 2 && tab.userContent.installedStyleSheets.first?.object === kept)
    }

    @Test func turningTheFlagOffRemovesTheSheetsAndTurningItOnPutsThemBack() async throws {
        let flags = PrivateAPIFlags.shared
        let tab = try #require(browser.createWebContents(EngineWebContentsConfiguration(userStyleSheets: [EngineUserStyleSheet(source: "p { color: rgb(0, 0, 255); }")])) as? WebKitWebContents)
        try #require(tab.appliesUserStyleSheets)
        // The flag lives in the test process's defaults; the key goes again, so the test leaves none.
        defer { UserDefaults.standard.removeObject(forKey: "ARCHPrivateAPIFeature.\(WebKitUserStyleSheetAPI.featureID)") }
        tab.webView.loadHTMLString("<!doctype html><p id=\"text\">Text</p><p id=\"own\" style=\"color: rgb(0, 128, 0)\">Own</p>", baseURL: nil)
        #expect(try await colors(in: tab, until: "rgb(0, 0, 255)|rgb(0, 128, 0)") == "rgb(0, 0, 255)|rgb(0, 128, 0)")
        flags.setOn(false, feature: WebKitUserStyleSheetAPI.featureID)
        #expect(!tab.appliesUserStyleSheets && tab.userContent.installedStyleSheets.isEmpty)
        #expect(try await colors(in: tab, until: "rgb(0, 0, 0)|rgb(0, 128, 0)") == "rgb(0, 0, 0)|rgb(0, 128, 0)")
        flags.setOn(true, feature: WebKitUserStyleSheetAPI.featureID)
        #expect(tab.appliesUserStyleSheets)
        #expect(try await colors(in: tab, until: "rgb(0, 0, 255)|rgb(0, 128, 0)") == "rgb(0, 0, 255)|rgb(0, 128, 0)")
    }

    /// The text's color and the color of the paragraph with its own style, once they read `expected` or after five seconds.
    private func colors(in tab: WebKitWebContents, until expected: String) async throws -> String? {
        var colors: String?
        for _ in 0..<100 where colors != expected {
            colors = try? await tab.webView.evaluateJavaScript("[getComputedStyle(document.getElementById('text')).color, getComputedStyle(document.getElementById('own')).color].join('|')") as? String
            if colors != expected { try await Task.sleep(for: .milliseconds(50)) }
        }
        return colors
    }
}
