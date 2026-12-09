import AI
import Foundation
import Testing
@testable import Agent

@Suite @MainActor struct ProviderMarkTests {
    private func http(_ host: String) -> AIProviderConfiguration {
        AIProviderConfiguration(name: host, kind: .http(AIHTTPConfiguration(format: .messages, baseURL: URL(string: "https://\(host)/v1")!)))
    }

    @Test func providersOfOneBrandShareAMarkAndOthersShowApart() {
        let claudeAPI = http("api.anthropic.com")
        let claudeCLI = AIProviderConfiguration(name: "CLI", kind: .commandLine(.init(executable: URL(fileURLWithPath: "/bin/echo"), agent: .claudeCode)))
        let openAI = http("api.openai.com")
        let local = http("local.example")
        let other = http("other.example")
        let marks = AgentProviderLogo.distinctMarks([claudeAPI, claudeCLI, nil, openAI, local, other])
        #expect(marks.map { $0?.name } == [claudeAPI.name, nil, openAI.name])
        #expect(AgentProviderLogo.hasMark(claudeCLI))
        #expect(!AgentProviderLogo.hasMark(local))
    }
}
