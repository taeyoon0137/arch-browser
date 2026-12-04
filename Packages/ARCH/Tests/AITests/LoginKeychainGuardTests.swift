// The login keychain guard knows a `swift test` process, so a test that reaches the login keychain stops before macOS can show a dialog.
import Testing
import AI

@Suite struct LoginKeychainGuardTests {
    @Test func aTestProcessIsKnown() {
        #expect(LoginKeychainGuard.isTestProcess)
    }
}
