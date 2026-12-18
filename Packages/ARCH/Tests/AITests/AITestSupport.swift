// Test doubles that keep every test off the network and out of the Keychain: an in-memory key store, a scripted provider, the run's folder for the tests' files, and helpers to build services and read streams.
import Foundation
@testable import AI

final class InMemoryKeys: AIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [AIProviderID: String] = [:]
    private var failures: (read: (any Error)?, removal: (any Error)?) = (nil, nil)

    func key(for provider: AIProviderID) async throws -> String? {
        try locked {
            if let error = failures.read { throw error }
            return keys[provider]
        }
    }

    func setKey(_ key: String, for provider: AIProviderID, label: String) async throws {
        locked { keys[provider] = key }
    }

    func removeKey(for provider: AIProviderID) async throws {
        try locked {
            if let error = failures.removal { throw error }
            keys[provider] = nil
        }
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}

// MARK: - Scripted provider

/// One step of a scripted reply.
enum Step: Sendable {
    case event(AIEvent)
}

/// What scripted providers received, shared by every provider of one service.
final class ProviderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [AIProviderRequest] = []
    private var terminatedCount = 0

    func record(_ request: AIProviderRequest) {
        lock.lock()
        entries.append(request)
        lock.unlock()
    }

    func terminated() {
        lock.lock()
        terminatedCount += 1
        lock.unlock()
    }

    var requests: [AIProviderRequest] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

/// Replays the steps scripted for the requested model name.
struct ScriptedProvider: AIProvider {
    let configuration: AIProviderConfiguration
    let script: [String: [Step]]
    let log: ProviderLog

    func listModels() async throws -> [String] {
        configuration.models.map(\.name)
    }

    func stream(_ request: AIProviderRequest) -> AsyncThrowingStream<AIEvent, any Error> {
        log.record(request)
        let steps = script[request.model] ?? [.event(.finished(.completed))]
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for step in steps {
                        switch step {
                        case .event(let event): continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { [log] _ in
                task.cancel()
                log.terminated()
            }
        }
    }
}

/// The folder that holds every test's files in this run, which the run removes as it exits. The tests' folders stay until then, since a store that writes them can save after the test ends.
let testRunFolder: URL = {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("ArchAITests-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: testRunFolder) }
    return url
}()

/// The path of a new folder in the run's folder. The caller, or the store it hands the path to, creates the folder.
func temporaryDirectory() -> URL {
    testRunFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

/// A service in a new folder whose providers replay `script`.
@MainActor
func scriptedService(providers: [AIProviderConfiguration], script: [String: [Step]], log: ProviderLog = ProviderLog()) -> AIService {
    stubService(providers: providers) { configuration in
        ScriptedProvider(configuration: configuration, script: script, log: log)
    }
}

/// A service in a new folder that serves each request with the provider `makeProvider` makes for it.
@MainActor
func stubService(providers: [AIProviderConfiguration], makeProvider: @escaping @MainActor (AIProviderConfiguration) -> any AIProvider) -> AIService {
    let directory = temporaryDirectory()
    let keys = InMemoryKeys()
    let settings = AISettingsStore(fileURL: directory.appendingPathComponent("ai.json"), keys: keys)
    settings.providers = providers
    return AIService(settings: settings, usage: AIUsageStore(fileURL: directory.appendingPathComponent("ai-usage.json")), keys: keys) { configuration, _ in
        makeProvider(configuration)
    }
}

let userFeature = AIFeature(id: AIFeatureID(rawValue: "test.user"), name: "User Test", summary: "", trigger: .user, data: AIDataScope(kinds: [.page, .selection]))

/// The stream's events as short strings, and the error it ended with.
func collect(_ stream: AsyncThrowingStream<AIEvent, any Error>) async -> (events: [String], error: AIError?) {
    var events: [String] = []
    do {
        for try await event in stream { events.append(describe(event)) }
        return (events, nil)
    } catch {
        return (events, error as? AIError)
    }
}

func describe(_ event: AIEvent) -> String {
    switch event {
    case .waiting(.queued): return "waiting:queued"
    case .waiting(.rateLimited): return "waiting:rateLimited"
    case .started(let ref): return "started:\(ref.model)"
    case .text(let text): return "text:\(text)"
    case .toolCall(let call): return "toolCall:\(call.id):\(call.name):\(String(decoding: call.arguments, as: UTF8.self))"
    case .usage(let usage): return "usage:\(usage.inputTokens)/\(usage.outputTokens)/\(usage.cachedInputTokens)"
    case .finished(let reason): return "finished:\(reason)"
    }
}
