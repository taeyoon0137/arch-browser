import ARCHEngine
import Foundation
@testable import Plugins
import XCTest

final class PluginsLocalizationTests: XCTestCase {
    /// The module's resource bundle, which SwiftPM builds beside the test bundle.
    private func koreanStrings(of module: String) throws -> [String: String] {
        let products = Bundle(for: PluginsLocalizationTests.self).bundleURL.deletingLastPathComponent()
        let bundle = try XCTUnwrap(Bundle(url: products.appendingPathComponent("ArchBrowser_\(module).bundle")))
        let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "ko"))
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
    }

    func testPluginsHasKoreanForKeyStrings() throws {
        let strings = try koreanStrings(of: "Plugins")
        XCTAssertEqual(strings["Copy Page Address"], "페이지 주소 복사")
        XCTAssertEqual(strings["The plugin has stopped."], "플러그인이 중단되었습니다.")
        XCTAssertEqual(strings["%@ and %lld more"], "%1$@ 외 %2$lld개")
        XCTAssertEqual(strings["“%@” is not a site pattern."], "“%@” 항목은 사이트 패턴이 아닙니다.")
        XCTAssertEqual(strings["The plugin changed in its Persona while Arch copied it. Try again."], "Arch가 플러그인을 복사하는 동안 해당 Persona에서 플러그인이 변경되었습니다. 다시 시도하세요.")
    }

    /// The engines a plugin runs on are one sentence for each count in the catalog, so the names never join in another language than the sentence's, as "Runs on WebKit 및 Chromium tabs." did when the list followed the system's language.
    func testTheEngineNoteIsOneLocalizedSentence() throws {
        let strings = try koreanStrings(of: "Plugins")
        XCTAssertEqual(strings["Runs on %@ tabs."], "%@ 탭에서 실행됩니다.")
        XCTAssertEqual(strings["Runs on %@ and %@ tabs."], "%1$@ 탭과 %2$@ 탭에서 실행됩니다.")
        XCTAssertEqual(PluginPackage.runsNote(on: [.webKit, .chromium]), catalogText("Runs on %@ and %@ tabs.", "WebKit", "Chromium"))
        XCTAssertEqual(PluginPackage.runsNote(on: [.chromium]), catalogText("Runs on %@ tabs.", "Chromium"))
        XCTAssertNil(PluginPackage.runsNote(on: []))
        XCTAssertEqual(String(format: try XCTUnwrap(strings["Runs on %@ and %@ tabs."]), "WebKit", "Chromium"), "WebKit 탭과 Chromium 탭에서 실행됩니다.")
    }
}

/// The text the module's catalog gives `key` in the language the tests run in, as the module's own lookups pick it; `arguments` fill a format key.
func catalogText(_ key: String, _ arguments: CVarArg..., module: String = "Plugins") -> String {
    let products = Bundle(for: PluginsLocalizationTests.self).bundleURL.deletingLastPathComponent()
    let bundle = Bundle(url: products.appendingPathComponent("ArchBrowser_\(module).bundle")) ?? .main
    let text = bundle.localizedString(forKey: key, value: nil, table: nil)
    return arguments.isEmpty ? text : String(format: text, arguments: arguments)
}
