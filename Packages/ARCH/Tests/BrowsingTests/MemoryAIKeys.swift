// Provider keys in memory for the browsing tests' AI settings, so that they never show a keychain prompt or touch the login keychain.
@testable import AI
import Foundation

final class MemoryAIKeys: AIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [AIProviderID: String] = [:]

    func key(for provider: AIProviderID) async throws -> String? {
        lock.withLock { keys[provider] }
    }

    func setKey(_ key: String, for provider: AIProviderID, label: String) async throws {
        lock.withLock { keys[provider] = key }
    }

    func removeKey(for provider: AIProviderID) async throws {
        lock.withLock { keys[provider] = nil }
    }
}
