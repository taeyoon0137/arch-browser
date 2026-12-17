// The help of Allow in Private Windows says where a plugin runs in private sessions, in English and Korean.
import Foundation
import Plugins
@testable import Preferences
import XCTest

final class PluginPrivateWindowsHelpTests: XCTestCase {
    private func koreanStrings() throws -> [String: String] {
        let products = Bundle(for: PluginPrivateWindowsHelpTests.self).bundleURL.deletingLastPathComponent()
        let bundle = try XCTUnwrap(Bundle(url: products.appendingPathComponent("ArchBrowser_Preferences.bundle")))
        let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "ko"))
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
    }

    /// An extension whose manifest keeps it out of private windows is not said to run on Chromium's private tabs, which follow the manifest.
    func testAnExtensionThatTheManifestKeepsOutOfPrivateWindowsIsNotSaidToRunOnChromium() throws {
        let refused = PluginPrivateWindowsHelp.text(kind: .webExtension, refusedOnChromium: true)
        let allowed = PluginPrivateWindowsHelp.text(kind: .webExtension, refusedOnChromium: false)
        let script = PluginPrivateWindowsHelp.text(kind: .script, refusedOnChromium: true)
        let korean = try koreanStrings()
        // Each kind gets its own sentence, in the test's language, and only the refused extension's says it stays off Chromium's private tabs.
        let refusedKey = "Runs on WebKit tabs in private sessions. This package does not allow use on Chromium private tabs."
        let allowedKey = "On WebKit tabs, extension storage lasts until the private session closes. On Chromium tabs, it shares this Persona\u{2019}s extension storage."
        let scriptKey = "Runs in private sessions opened from this Persona. It sees only that session\u{2019}s tabs, and its storage is deleted when the session closes."
        for (text, key) in [(refused, refusedKey), (allowed, allowedKey), (script, scriptKey)] {
            XCTAssertNotNil(korean[key], key)
            XCTAssertTrue([key, korean[key]].contains(text), text)
        }
        XCTAssertEqual(Set([refused, allowed, script]).count, 3)
    }
}
