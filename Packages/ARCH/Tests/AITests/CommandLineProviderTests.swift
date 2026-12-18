// Command-line providers: the routing rule that keeps page data from tools that may run their own tools. A scripted provider stands in for the tool, so no process starts.
import Foundation
import Testing
@testable import AI

@MainActor
@Suite struct CommandLineRoutingTests {
    private let pageRequest = AIRequest(feature: userFeature.id, messages: [AIMessage(role: .user, parts: [.page(AIPageContent(url: URL(string: "https://example.org/a")!, title: "A", text: "Text"))])])

    private func routed(_ providers: [AIProviderConfiguration], log: ProviderLog) -> AIService {
        let service = scriptedService(providers: providers, script: [
            "tool-model": [.event(.text("from tool")), .event(.finished(.completed))],
            "fallback": [.event(.text("from fallback")), .event(.finished(.completed))],
        ], log: log)
        service.register(userFeature)
        service.settings.setRoute(AIRoute(isEnabled: true, models: providers.map { AIModelRef(provider: $0.id, model: $0.models[0].name) }), for: userFeature.id)
        return service
    }

    @Test func pageDataSkipsToolsThatMayRunTheirOwnTools() async {
        let log = ProviderLog()
        let service = routed([commandLineConfiguration(runsWithoutTools: false)], log: log)
        guard case .blockedByPolicy(.commandLineToolWithPageData) = await collect(service.stream(pageRequest)).error else {
            Issue.record("Expected commandLineToolWithPageData")
            return
        }
        #expect(log.requests.isEmpty)
    }
}

// MARK: - Helpers

private func commandLineConfiguration(runsWithoutTools: Bool) -> AIProviderConfiguration {
    AIProviderConfiguration(name: "Tool", kind: .commandLine(AICommandLineConfiguration(executable: URL(fileURLWithPath: "/bin/cat"), runsWithoutTools: runsWithoutTools)),
                            models: [AIModelConfiguration(name: "tool-model")], limits: .commandLine)
}
