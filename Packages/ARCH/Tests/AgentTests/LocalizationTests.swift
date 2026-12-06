import Foundation
import XCTest
@testable import Agent

final class AgentLocalizationTests: XCTestCase {
    /// The module's resource bundle, which SwiftPM builds beside the test bundle.
    private func koreanStrings(of module: String) throws -> [String: String] {
        let products = Bundle(for: AgentLocalizationTests.self).bundleURL.deletingLastPathComponent()
        let bundle = try XCTUnwrap(Bundle(url: products.appendingPathComponent("ArchBrowser_\(module).bundle")))
        let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "ko"))
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
    }

    func testAgentHasKoreanForKeyStrings() throws {
        let strings = try koreanStrings(of: "Agent")
        XCTAssertEqual(strings["Hand Back"], "돌려주기")
        XCTAssertEqual(strings["Waiting for your decision"], "결정을 기다리는 중")
        XCTAssertEqual(strings["Tab %lld · %@"], "탭 %1$lld · %2$@")
        XCTAssertEqual(strings["Agent Runs from Programs"], "프로그램의 에이전트 실행")
        XCTAssertEqual(strings["Agent Task"], "에이전트 작업")
    }

    /// The composer's reasoning levels and the cards' page command and site permission steps.
    func testReasoningLevelsAndStepsHaveKorean() throws {
        let strings = try koreanStrings(of: "Agent")
        let levels = ["Default": "기본", "None": "없음", "Minimal": "최소", "Low": "낮음", "Medium": "중간", "High": "높음", "Extra High": "매우 높음", "Max": "최대"]
        for (key, value) in levels { XCTAssertEqual(strings[key], value, key) }
        XCTAssertEqual(strings["Reload “%@”"], "“%@” 새로고침")
        XCTAssertEqual(strings["Zoom “%@” to %lld percent"], "“%1$@” 배율을 %2$lld%%로 설정")
        XCTAssertEqual(strings["Allow %@ for %@"], "%2$@의 %1$@ 권한 허용")
        XCTAssertEqual(strings["Camera"], "카메라")
        XCTAssertNil(strings["Run %@ on “%@”"])
    }

    /// The panel's steps of the user tools that act on a page show in Arch's language, naming the tab by its page.
    func testUserToolStepsHaveKorean() throws {
        let strings = try koreanStrings(of: "Agent")
        XCTAssertEqual(strings["Chose files for \u{201C}%@\u{201D}"], "\u{201C}%@\u{201D}에 보낼 파일을 고름")
        XCTAssertEqual(strings["Answered the sign-in in \u{201C}%@\u{201D}"], "\u{201C}%@\u{201D}의 로그인 요청에 응답함")
        XCTAssertEqual(strings["Cleared the name of \u{201C}%@\u{201D}"], "\u{201C}%@\u{201D}의 이름을 지움")
        XCTAssertEqual(strings["Renamed \u{201C}%@\u{201D} to \u{201C}%@\u{201D}"], "\u{201C}%1$@\u{201D}의 이름을 \u{201C}%2$@\u{201D}(으)로 바꿈")
    }

    /// The English text that task events carry to outside clients stays English whatever language Arch runs in.
    func testSourceTextStaysEnglish() {
        let count = 3
        XCTAssertEqual(sourceText("Hand Back"), "Hand Back")
        XCTAssertEqual(sourceText("\(count) more requests wait after this one."), "3 more requests wait after this one.")
    }
}

/// The text the module's catalog gives `key` in the language the tests run in, as the module's own lookups pick it; `arguments` fill a format key.
func catalogText(_ key: String, _ arguments: CVarArg..., module: String = "Agent") -> String {
    let products = Bundle(for: AgentLocalizationTests.self).bundleURL.deletingLastPathComponent()
    let bundle = Bundle(url: products.appendingPathComponent("ArchBrowser_\(module).bundle")) ?? .main
    let text = bundle.localizedString(forKey: key, value: nil, table: nil)
    return arguments.isEmpty ? text : String(format: text, arguments: arguments)
}
