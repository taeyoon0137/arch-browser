import Foundation
import XCTest

final class LocalizationTests: XCTestCase {
    /// The module's resource bundle, which SwiftPM builds beside the test bundle.
    private func koreanStrings(of module: String) throws -> [String: String] {
        let products = Bundle(for: LocalizationTests.self).bundleURL.deletingLastPathComponent()
        let bundle = try XCTUnwrap(Bundle(url: products.appendingPathComponent("ArchBrowser_\(module).bundle")))
        let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: "ko"))
        return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
    }

    /// Persona and Space stay in English in Korean, and the setup suggestions use the sidebar's Korean names.
    func testOnboardingAndSetupSuggestionsHaveKorean() throws {
        let onboarding = try koreanStrings(of: "Onboarding")
        XCTAssertEqual(onboarding["Welcome to Arch"], "Arch에 오신 것을 환영합니다")
        XCTAssertEqual(onboarding["Skip Setup"], "설정 건너뛰기")
        XCTAssertEqual(onboarding["Install in every Persona"], "모든 Persona에 설치")
        XCTAssertEqual(onboarding["Installs in the Persona of \u{201C}%@\u{201D}."], "\u{201C}%@\u{201D}의 Persona에 설치합니다.")
        XCTAssertEqual(onboarding["Step %lld of %lld"], "%2$lld단계 중 %1$lld단계")
        let agent = try koreanStrings(of: "Agent")
        XCTAssertEqual(agent["Tidy the Pinned Tabs at the top of my sidebar"], "사이드바 맨 위의 핀된 탭을 정리해 줘")
        XCTAssertEqual(agent["Move my imported Favorite Tabs to the Spaces they fit"], "가져온 즐겨찾기를 알맞은 Space로 옮겨 줘")
    }
}
