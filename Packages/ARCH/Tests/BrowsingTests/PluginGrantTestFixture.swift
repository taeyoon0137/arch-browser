// Plugin grant checks use an in-memory browser and seal key; no app, window, provider, or Keychain is opened.
import AgentControl
import AI
import AppKit
import ARCHEngine
import CryptoKit
import Foundation
import Testing
@testable import Agent

@MainActor final class PluginGrantHost: AgentBrowserHost {
    var personas = [AgentPersonaInfo(id: UUID(), name: "Personal"), AgentPersonaInfo(id: UUID(), name: "Work")]
    var spacesByPersona: [UUID: [AgentSpaceInfo]] = [:]
    var tabs: [AgentTabInfo] = []
    var history: [UUID: [AgentHistoryPage]] = [:]
    var historySearchPersonas: [UUID] = []
    var pageScriptReplies: [String] = []
    var navigations: [UUID] = []
    var closed: [UUID] = []
    var beforeReturningContent: (() -> Void)?
    var holdsReadableContent = false
    var pendingReadableContent: [(tabID: UUID, completion: (Result<EngineReadableContent, any Error>) -> Void)] = []
    var onPageScript: (() -> Void)?
    var personasDidChange: (() -> Void)?
    var userDocumentDidEnd: ((UUID, UUID) -> Void)?
    var userTabAddressDidChange: ((UUID) -> Void)?
    var agentTabDidReport: ((UUID, UUID, AgentTabReport) -> Void)?
    var agentTabMayLoad: ((UUID, UUID, URL, AgentLoadKind) -> Bool)?
    var agentTabMayDownload: ((UUID, UUID, URL) -> Bool)?
    var agentTabChoosesFiles: ((UUID, UUID, AgentFileChooser) -> Void)?
    var agentTabDecides: ((UUID, UUID, AgentPolicyStep) -> AgentDecision)?
    var agentPanel: AgentPanelModel?

    init() {
        for persona in personas {
            spacesByPersona[persona.id] = [AgentSpaceInfo(id: UUID(), name: "First"), AgentSpaceInfo(id: UUID(), name: "Second")]
        }
    }
    func spaces(in personaID: UUID) -> [AgentSpaceInfo] { spacesByPersona[personaID] ?? [] }
    func tabs(withIDs ids: Set<UUID>) -> [AgentTabInfo] { tabs.filter { ids.contains($0.id) } }
    func agentTabs(of ownerID: UUID) -> [AgentTabInfo] { tabs.filter { $0.agentOwnerID == ownerID } }
    func userTabs(in personaID: UUID) -> [AgentTabInfo] {
        let spaces = Set(spaces(in: personaID).map(\.id))
        return tabs.filter { $0.agentOwnerID == nil && $0.spaceID.map(spaces.contains) == true }
    }
    func openAgentTab(at url: URL, engine: EngineKind?, for owner: AgentTabOwner) -> AgentTabInfo? {
        let tab = AgentTabInfo(id: UUID(), spaceID: owner.spaceID, title: "Page", url: url, isLoading: false,
                              engine: engine ?? .webKit, agentOwnerID: owner.id)
        tabs.append(tab)
        return tab
    }
    func navigate(_ tabID: UUID, _ navigation: AgentNavigation) {
        navigations.append(tabID)
        if case .load(let url) = navigation, let index = tabs.firstIndex(where: { $0.id == tabID }) {
            tabs[index].url = url
            tabs[index].documentID = UUID()
        }
    }
    func closeAgentTab(_ tabID: UUID) { closed.append(tabID); tabs.removeAll { $0.id == tabID } }
    func navigatePluginTab(_ tabID: UUID, _ navigation: AgentNavigation) -> Bool { navigate(tabID, navigation); return true }
    func closePluginTab(_ tabID: UUID) -> Bool { closeAgentTab(tabID); return true }
    func readableContent(of tabID: UUID, limit: Int, completion: @escaping (Result<EngineReadableContent, any Error>) -> Void) {
        guard let tab = tabs.first(where: { $0.id == tabID }), let url = tab.url else { return completion(.failure(EngineReadableContentError.unreadable)) }
        beforeReturningContent?()
        if holdsReadableContent {
            pendingReadableContent.append((tabID, completion))
            return
        }
        completion(.success(EngineReadableContent(url: url, title: tab.title, text: "Page text", isTruncated: false)))
    }
    func runPageScript(_ source: String, world: String, in tabID: UUID, completion: @escaping (Result<String?, any Error>) -> Void) {
        onPageScript?()
        completion(.success(pageScriptReplies.isEmpty ? "{}" : pageScriptReplies.removeFirst()))
    }
    func capture(_ tabID: UUID, fullPage: Bool, completion: @escaping (NSImage?) -> Void) { completion(nil) }
    func showTab(_ tabID: UUID) {}
    func agentDownloads(of ownerID: UUID) -> [AgentDownloadInfo] { [] }
    func appName(forOpening url: URL) -> String? { nil }
    func openExternally(_ url: URL) {}
    func showAgentPanel(for ownerID: UUID) {}
    func searchHistory(_ query: String, limit: Int, in persona: UUID) async -> [AgentHistoryPage] {
        historySearchPersonas.append(persona)
        return Array((history[persona] ?? []).prefix(limit))
    }
    func makeAgentsPersona() -> UUID { personas[0].id }
    func setAgentOnlyPersona(_ id: UUID?) {}
    func windowForSheet() -> NSWindow? { nil }
}

final class PluginGrantAuthenticator: AgentAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    private var allowed = true
    private var callback: (@MainActor @Sendable () -> Void)?
    var answer: Bool {
        get { lock.withLock { allowed } }
        set { lock.withLock { allowed = newValue } }
    }
    var count: Int { lock.withLock { calls } }
    var duringAuthentication: (@MainActor @Sendable () -> Void)? {
        get { lock.withLock { callback } }
        set { lock.withLock { callback = newValue } }
    }
    func authenticate(reason: String) async -> Bool {
        let state = lock.withLock { calls += 1; return (allowed, callback) }
        await state.1?()
        return state.0
    }
}

actor PluginGrantKeys: AgentSealKeyStore {
    private var stored: AgentSealKey?
    func key() async throws -> AgentSealKey? { stored }
    func keyCreatingIfNeeded() async throws -> AgentSealKey {
        if let stored { return stored }
        let key = AgentSealKey(key: SymmetricKey(size: .bits256))
        stored = key
        return key
    }
    func record(_ key: AgentSealKey) async throws { stored = key }
}

@MainActor private final class PluginGrantPrompt: AgentGrantPrompting {
    func ask(_ request: AgentGrantRequest) async -> AgentGrantChoice? { nil }
    func cancelAll() {}
}

private struct PluginGrantAIClient: AIClient {
    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: AIError.cancelled) }
    }
}

@MainActor final class PluginGrantFixture {
    let folder: URL
    let host = PluginGrantHost()
    let authenticator = PluginGrantAuthenticator()
    let keys = PluginGrantKeys()
    var now = Date(timeIntervalSince1970: 2_000_000_000)
    var services: [AgentService] = []
    let pluginID = "test.plugin"
    var personaID: UUID { host.personas[0].id }
    var spaceID: UUID { host.spaces(in: personaID)[0].id }

    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("plugin-grants-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    func cleanUp() {
        services.forEach { $0.stop() }
        try? FileManager.default.removeItem(at: folder)
    }
    func makeService() async -> AgentService {
        var dependencies = AgentService.Dependencies(
            location: nil, keys: keys, peerChecks: .init(read: { try AgentPeer.read(socket: $0) }, verify: { _ in }),
            identify: { _ in AgentClientIdentity(key: .unsigned(path: "test", codeHash: "test"), name: "Test", executablePath: "", host: nil, isInterpreter: false) },
            processStart: { _ in nil }, prompt: PluginGrantPrompt(), authenticator: authenticator,
            allowsAI: { $0.host != "excluded.example" }, now: { [weak self] in self?.now ?? Date() }, processRecord: { _ in nil },
            startRunner: { _ in throw AIError.cancelled }, sessionRoute: { _ in throw AIError.cancelled }, apiClient: PluginGrantAIClient(),
            mcpExecutable: URL(fileURLWithPath: "/unused/arch-mcp"), sessionFolder: { [folder] in folder.appendingPathComponent($0.uuidString) },
            agentModels: { [] }, subscriptionToolName: { _ in nil })
        dependencies.attention = { _ in }
        dependencies.withdrawAttention = { _ in }
        dependencies.answerWait = 0.01
        let service = AgentService(directory: folder, host: host, version: "test", dependencies: dependencies)
        services.append(service)
        while service.state == .reading { await Task.yield() }
        return service
    }
    @discardableResult func grant(_ choice: AgentPluginGrantChoice, service: AgentService) async -> Bool {
        await service.setPluginGrant(choice, pluginID: pluginID, name: "Test Plugin", personaID: personaID, spaceID: spaceID)
    }
    func call(_ name: String, _ arguments: [String: AgentJSON] = [:], service: AgentService, accessID: UUID) async -> AgentToolResult {
        await service.callPluginTool(AgentToolCall(name: name, arguments: arguments), accessID: accessID,
                                     pluginID: pluginID, name: "Test Plugin", personaID: personaID, searchesHistory: false, spaceID: spaceID)
    }
}
