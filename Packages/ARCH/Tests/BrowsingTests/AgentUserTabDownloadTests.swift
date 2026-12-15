// A download from one of the user's tabs while an in-app session acts there, on a real browser session and agents' service (docs/agents.md, Rule P6): the session's mode decides it, so it goes ahead without the page's download card or a save panel and lands in the downloads folder.
import AgentControl
@testable import AI
import ARCHEngine
import Foundation
import Testing
@testable import Agent
@testable import Browsing

@MainActor @Suite(.serialized) struct AgentUserTabDownloadTests {
    @Test func aUserTabsDownloadWhileASessionActsThereSkipsTheCardAndTheSavePanel() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = EngineRegistry()
        registry.register(SessionTestEngine(kind: .chromium))
        let browser = try BrowserSession(testRegistry: registry, directory: root)
        let host = BrowserAgentHost(session: browser)
        browser.agentMonitor = host
        let service = AgentService(directory: root, host: host, version: "test", dependencies: .init(
            location: nil, keys: UnusedDownloadKeys(), peerChecks: .init(read: { _ in throw CancellationError() }, verify: { _ in throw CancellationError() }),
            identify: { _ in throw CancellationError() }, processStart: { _ in nil }, prompt: AgentGrantSheetPresenter(host: host),
            authenticator: AgentDeviceOwnerAuthentication(), now: Date.init, processRecord: { _ in nil },
            startRunner: { _ in throw CancellationError() }, sessionRoute: { .http(pinnedModel: $0) }, apiClient: OpenTurnClient(),
            mcpExecutable: root, sessionFolder: { _ in root }, agentModels: { [OpenTurnClient.model] }, subscriptionToolName: { _ in nil }, attention: { _ in }, sound: { _, _ in }))
        browser.agents = service
        defer { service.stop() }
        while service.state == .reading { await Task.yield() }

        let space = try #require(browser.spaces.first)
        let context = try #require(browser.runtime(for: .chromium, in: space.resolvedPersonaID)).context
        // Settings asks where to save each download, which only the user could answer.
        context.preferences = EnginePreferences(downloadFilePath: folder, promptForDownloadPath: true)
        let address = try #require(URL(string: "https://files.example/report.pdf"))
        let page = browser.openTab(url: URL(string: "https://files.example/reports")!, in: space.id, select: false, engine: .chromium)
        let session = try service.startSession(AgentService.SessionStart(task: "Save the report", personaID: space.resolvedPersonaID, spaceID: space.id, attachedTabIDs: [],
                                                                         mode: .actInAgentTabs, model: OpenTurnClient.model, effort: nil))
        let shared = try #require(host.tabs(withIDs: [page.id]).first)
        #expect(service.share(shared, with: session, acting: true))
        // Shared, but not acting there now: the tab's downloads are the user's.
        #expect(!browser.agentDecidesDownloads(of: page))
        let lease = service.acting.begin(tabID: page.id, ownerID: session.id, connectionID: nil, callID: UUID())
        defer { service.acting.finish(lease) }
        #expect(service.actingSession(onUserTab: page.id) == session.id)
        #expect(browser.agentDecidesDownloads(of: page))

        // Act in Agent Tabs allows the download, and the session hears that it started.
        #expect(page.webContents(page.webContents, shouldDownload: address, hasPage: true))
        let item = UserTabDownload(webContents: page.webContents)
        context.downloads.delegate?.downloads(context.downloads, didCreate: item)
        var saved: URL?? = .none
        context.downloads.delegate?.downloads(context.downloads, determineFilenameFor: item, defaultFilename: "report.pdf") { saved = .some($0) }
        // The destination comes at once, in the downloads folder: no save panel and no card over the tab asked.
        #expect(saved == .some(folder.appendingPathComponent("report.pdf")))
        #expect(!browser.prompts.hasPrompt(for: page.id))
    }
}

private final class UserTabDownload: EngineDownloadItem {
    let sourceURL = URL(string: "https://files.example/report.pdf")!
    let pageURL: URL? = URL(string: "https://files.example/reports")
    let webContents: (any EngineWebContents)?
    var targetPath: URL?
    var state: EngineDownloadState = .inProgress
    var completedBytes: Int64 = 0
    var totalBytes: Int64 = 0

    init(webContents: any EngineWebContents) {
        self.webContents = webContents
    }

    func pause() { state = .paused }
    func resume() { state = .inProgress }
    func cancel() { state = .cancelled }
    func remove() {}
}

private actor UnusedDownloadKeys: AgentSealKeyStore {
    func key() throws -> AgentSealKey? { throw CancellationError() }
    func keyCreatingIfNeeded() throws -> AgentSealKey { throw CancellationError() }
    func record(_ key: AgentSealKey) throws { throw CancellationError() }
}

/// Starts the reply and keeps the turn open, so that the session stays current while it acts.
private struct OpenTurnClient: AIClient {
    static let model = AIModelRef(provider: .init(rawValue: "local-fixture"), model: "download")

    func stream(_ request: AIRequest) -> AsyncThrowingStream<AIEvent, any Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.started(Self.model))
            continuation.yield(.text("Working"))
        }
    }
}
