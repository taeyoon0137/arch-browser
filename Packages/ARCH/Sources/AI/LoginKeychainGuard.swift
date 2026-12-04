// A debug-build stop for the login keychain in test processes, so that `swift test` never reads, lists, writes, or deletes the user's keychain items, which can show the login keychain password dialog. Release builds compile it to nothing.
import Foundation

/// Every store that calls the login keychain checks here first. In a debug build, inside a test process, the check stops the process with the store's name, so that a test that reaches the login keychain fails before macOS can show a dialog; the test must give the code a memory store instead.
public enum LoginKeychainGuard {
    /// `store` names the caller in the failure message.
    public static func check(_ store: @autoclosure () -> String) {
        #if DEBUG
        if isTestProcess { fatalError("\(store()) reached the login keychain in a test process. Give the code under test a memory store.") }
        #endif
    }

    /// A test process: one that `swift test` runs, one that Xcode runs tests in, which has XCTest loaded or a test configuration in its environment, or one whose environment sets `ARCH_NO_LOGIN_KEYCHAIN`.
    public static var isTestProcess: Bool {
        let process = ProcessInfo.processInfo
        let environment = process.environment
        return environment["ARCH_NO_LOGIN_KEYCHAIN"] != nil || environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestBundlePath"] != nil || NSClassFromString("XCTestCase") != nil
            || ["xctest", "swiftpm-testing-helper"].contains(process.processName)
    }
}
