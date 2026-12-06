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
        let refusedKey = "The extension also runs on WebKit tabs in private sessions opened from this Persona, where its storage lasts until that session closes. Its manifest keeps it out of Chromium's private tabs."
        XCTAssertTrue([refusedKey, korean[refusedKey]].contains(refused))
        XCTAssertEqual(korean[refusedKey], "이 Persona에서 연 개인정보 보호 세션의 WebKit 탭에서도 확장 프로그램이 실행되며, 저장 데이터는 해당 세션을 닫을 때까지 유지됩니다. 확장 프로그램의 매니페스트가 Chromium 개인정보 보호 탭에서의 실행을 허용하지 않습니다.")
    }
}
