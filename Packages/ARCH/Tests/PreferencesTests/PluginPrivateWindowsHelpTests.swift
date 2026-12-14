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
        XCTAssertNotEqual(refused, allowed)
        XCTAssertTrue(allowed.contains("Chromium") && !script.contains("Chromium"))
        let korean = try koreanStrings()
        let refusedKey = "Runs on WebKit tabs in private sessions. This package does not allow use on Chromium private tabs."
        XCTAssertTrue([refusedKey, korean[refusedKey]].contains(refused))
    }
}
