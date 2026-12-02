import Darwin
import Foundation
import Testing
@testable import AI

@Suite(.timeLimit(.minutes(1))) @MainActor struct AgentModelCatalogTests {
    @Test func claudePreservesSelectionValuesAndSharesEffortWithResolvedNames() throws {
        let catalog = try AIAgentModelCatalog.claude(#"{"type":"control_response","response":{"subtype":"success","response":{"models":[{"value":"default","resolvedModel":"model-a","supportedEffortLevels":["low"]},{"value":"plan-alias","resolvedModel":"model-b","supportedEffortLevels":["medium"]},{"value":"model-c[1m]","resolvedModel":"model-c","supportedEffortLevels":["high"]}]}}}"#)
        #expect(catalog.names == ["", "plan-alias", "model-c[1m]"])
        #expect(catalog.effortLevels["plan-alias"] == ["medium"])
        #expect(catalog.effortLevels["model-b"] == ["medium"])
        #expect(catalog.effortLevels[""] == ["low"])
    }

    @Test func codexUsesOnlyVisibleModelsInCatalogOrder() throws {
        let catalog = try AIAgentModelCatalog.codex(#"{"models":[{"slug":"later","visibility":"list","priority":3},{"slug":"hidden","visibility":"hide","priority":0},{"slug":"new-model","visibility":"list","priority":1,"supported_reasoning_levels":[{"effort":"custom-effort"}]}]}"#)
        #expect(catalog.names == ["", "new-model", "later"])
        #expect(catalog.effortLevels["new-model"] == ["custom-effort"])
    }

    @Test func sharedDiscoverySurvivesOneCancelledViewAndSeparatesCLIEnvironments() async throws {
        let script = try CatalogScript(delay: "0.2")
        let first = try script.tool(model: "first")
        let second = try script.tool(model: "second")
        let store = AIAgentModelCatalogStore()
        let disappearing = Task { try await store.result(for: first) }
        try await script.waitForCall()
        let remaining = Task { try await store.result(for: first) }
        await Task.yield()
        disappearing.cancel()
        await #expect(throws: CancellationError.self) { try await disappearing.value }
        #expect(try await remaining.value.names == ["", "first"])
        #expect(script.calls == 1)
        #expect(try await store.result(for: second).names == ["", "second"])
        #expect(script.calls == 2)
    }

    @Test func invalidationCancelsTheCatalogProcessAndRemovesItsWorkingFolder() async throws {
        let script = try CatalogScript(delay: "30")
        let tool = try script.tool(model: "unused")
        let store = AIAgentModelCatalogStore()
        let task = Task { try await store.result(for: tool) }
        try await script.waitForCall()
        store.removeAll()
        await #expect(throws: CancellationError.self) { try await task.value }
        let pid = try #require(Int32(script.text("pid").trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(pid, 0) != 0)
        let workingFolder = script.text("cwd").trimmingCharacters(in: .whitespacesAndNewlines)
        #expect(!workingFolder.isEmpty && !FileManager.default.fileExists(atPath: workingFolder))
    }

    @Test func invalidatingOneCLIEnvironmentLeavesAnotherEnvironmentRunning() async throws {
        let script = try CatalogScript(waitsForRelease: true)
        let first = try script.tool(model: "first")
        let second = try script.tool(model: "second")
        let store = AIAgentModelCatalogStore()
        let firstTask = Task { try await store.result(for: first) }
        let secondTask = Task { try await store.result(for: second) }
        try await script.waitForCall(count: 2)
        await store.invalidate(for: first)
        let replacement = Task { try await store.result(for: first) }
        try await script.waitForCall(count: 3)
        await #expect(throws: CancellationError.self) { try await firstTask.value }
        try script.release()
        #expect(try await secondTask.value.names == ["", "second"])
        #expect(try await replacement.value.names == ["", "first"])
        #expect(try await store.result(for: second).names == ["", "second"])
        #expect(try await store.result(for: first).names == ["", "first"])
        #expect(script.calls == 3)
    }

    @Test func discoveryPreservesConfiguredModelsRoutesAndViewIdentity() async throws {
        let script = try CatalogScript()
        let tool = try script.tool(model: "discovered")
        let configured = AIModelConfiguration(name: "custom", inputCharacterLimit: 321, capabilities: [.jsonOutput])
        let provider = AIProviderConfiguration(name: "CLI", kind: .commandLine(tool), models: [.init(name: ""), configured])
        let service = catalogService(provider)
        service.register(AIFeature(id: .agent, name: "Agent", summary: "", trigger: .user, data: .textOnly, requirements: [.agent]))
        let route = AIRoute(isEnabled: true, models: [AIModelRef(provider: provider.id, model: "custom")])
        service.settings.setRoute(route, for: .agent)
        let source = service.settings.agentModelSources
        await service.refreshAgentModels()
        #expect(service.settings.providers[0].models == [.init(name: ""), configured, .init(name: "discovered")])
        #expect(service.settings.route(for: .agent) == route)
        #expect(service.settings.agentModelSources == source)
        #expect(service.agentSessionModels().contains(AIModelRef(provider: provider.id, model: "discovered")))
        #expect(await service.agentEffortLevels(for: AIModelRef(provider: provider.id, model: "discovered")) == ["custom-effort"])
    }

    @Test func aLateCatalogCannotRestoreARemovedOrReconfiguredProvider() async throws {
        let script = try CatalogScript(delay: "0.2")
        let tool = try script.tool(model: "obsolete")
        let provider = AIProviderConfiguration(name: "CLI", kind: .commandLine(tool), models: [.init(name: "")])
        let service = catalogService(provider)
        let task = Task { await service.refreshAgentModels() }
        try await script.waitForCall()
        var updated = provider
        updated.kind = .commandLine(try script.tool(model: "replacement"))
        service.settings.providers = [updated]
        await task.value
        #expect(service.settings.providers == [updated])
        let next = Task { await service.refreshAgentModels() }
        try await script.waitForCall(count: 2)
        service.settings.providers = []
        await next.value
        #expect(service.settings.providers.isEmpty)
    }
}

@MainActor private func catalogService(_ provider: AIProviderConfiguration) -> AIService {
    let directory = temporaryDirectory()
    let keys = InMemoryKeys()
    let settings = AISettingsStore(fileURL: directory.appendingPathComponent("ai.json"), keys: keys)
    settings.providers = [provider]
    return AIService(settings: settings, usage: AIUsageStore(fileURL: directory.appendingPathComponent("usage.json")), keys: keys) { configuration, _ in
        guard case .commandLine(let tool) = configuration.kind else { fatalError("Expected a CLI") }
        return CommandLineProvider(configuration: configuration, tool: tool)
    }
}

private struct CatalogScript {
    let folder: URL
    let executable: URL

    init(delay: String = "0", waitsForRelease: Bool = false) throws {
        folder = temporaryDirectory()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        executable = folder.appendingPathComponent("catalog-cli")
        let script = """
        #!/bin/sh
        echo call >> '\(folder.path)/calls'
        echo $$ > '\(folder.path)/pid'
        pwd -P > '\(folder.path)/cwd'
        sleep \(delay)
        \(waitsForRelease ? "while [ ! -f '\(folder.path)/release' ]; do sleep 0.01; done" : "")
        cat "$CODEX_HOME/catalog.json"
        """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
    }

    func tool(model: String) throws -> AICommandLineConfiguration {
        let home = folder.appendingPathComponent(model)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: ["models": [["slug": model, "visibility": "list", "supported_reasoning_levels": [["effort": "custom-effort"]]]]])
        try data.write(to: home.appendingPathComponent("catalog.json"))
        return AICommandLineConfiguration(executable: executable, environment: ["PATH": "/usr/bin:/bin", "CODEX_HOME": home.path], agent: .codex)
    }

    var calls: Int { text("calls").split(separator: "\n").count }
    func release() throws { try Data().write(to: folder.appendingPathComponent("release")) }
    func text(_ name: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    func waitForCall(count: Int = 1) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while (calls < count || text("cwd").isEmpty), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(calls >= count && !text("cwd").isEmpty)
    }
}
