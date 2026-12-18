// The `ai.json` file: the documented example, with one site the user excluded added, decodes in full, its command-line tool among its providers and the user's excluded sites kept, instead of being set aside as unreadable or reset to the defaults.
import Foundation
import Testing
@testable import AI

@MainActor
@Suite struct SettingsFileTests {
    @Test func readsTheDocumentedExample() throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("ai.json")
        try Data("""
        {
          "version": 1,
          "providers": [
            {
              "id": "6F1C",
              "name": "Work API",
              "kind": { "http": { "format": "chatCompletions", "baseURL": "https://api.example.com/v1", "headers": {}, "hasKey": true } },
              "models": [ { "name": "model-a", "inputCharacterLimit": 100000, "price": { "currency": "USD", "inputPerMillion": 3, "outputPerMillion": 15 } } ],
              "limits": { "concurrentRequests": 4 }
            },
            {
              "id": "A9D2",
              "name": "Terminal tool",
              "kind": { "commandLine": { "executable": "/usr/local/bin/example-tool", "arguments": ["--print", "--model", "{model}"], "environment": {}, "output": { "text": {} }, "runsWithoutTools": false } },
              "models": [ { "name": "", "inputCharacterLimit": 100000 } ],
              "limits": { "concurrentRequests": 1 }
            }
          ],
          "routes": {
            "default": { "isEnabled": true, "models": [ { "provider": "6F1C", "model": "model-a" } ] },
            "pageReader": { "isEnabled": true, "models": [] },
            "hook.tabName": { "isEnabled": false, "models": [] },
            "tier.fast": { "isEnabled": true, "models": [ { "provider": "6F1C", "model": "model-a" } ] }
          },
          "excludedSites": ["file:", "local-network", "intranet.example.com"],
          "limits": { "automaticRequestsPerDay": 300 }
        }
        """.utf8).write(to: file)
        let store = AISettingsStore(fileURL: file, keys: InMemoryKeys())
        #expect(!store.replacedUnreadableFile)
        // A site that is not among the defaults, so that a stored key the decoder no longer finds cannot pass by giving the defaults.
        #expect(store.excludedSites.contains(AISitePattern("intranet.example.com")))
        #expect(store.providers.first?.models.first?.price?.outputPerMillion == 15)
        // A tier's route, since the default route without models of its own would name the same model.
        #expect(store.route(for: .tier(.fast)).models == [AIModelRef(provider: AIProviderID(rawValue: "6F1C"), model: "model-a")])
        guard case .commandLine(let tool) = store.providers.last?.kind else {
            Issue.record("Expected a command-line provider")
            return
        }
        #expect(tool.arguments == ["--print", "--model", "{model}"])
    }
}
