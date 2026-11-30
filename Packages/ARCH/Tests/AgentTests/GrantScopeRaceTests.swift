import AgentControl
import ARCHEngine
import Foundation
import Testing
@testable import Agent

@MainActor @Suite(.serialized) struct GrantScopeRaceTests {
    private func grant(_ host: FakeHost) -> AgentGrant {
        let spaces = host.spaces(in: FakeHost.defaultPersona.id)
        return AgentGrant(client: AgentClientIdentity(key: .unsigned(path: "/opt/agent", codeHash: "00"), name: "agent", executablePath: "/opt/agent", host: nil, isInterpreter: false),
                          personaID: FakeHost.defaultPersona.id, spaceID: spaces[0].id, level: .actInAgentTabs, scopes: AgentGrantScopes(), expiry: .whenArchQuits,
                          grantedAt: Date(), scope: AgentGrantScope(personaIDs: [FakeHost.defaultPersona.id], spaceIDs: [spaces[0].id]))
    }

    @Test func aLoadingTabMovedOutsideTheGrantReturnsNoPageDetails() async throws {
        let host = FakeHost()
        let grant = grant(host)
        let state = AgentGrantState()
        var tools = AgentToolHost(host: host, allowsAI: { _ in true })
        tools.loadWait = 1
        let url = URL(string: "https://example.org/")!
        host.hangingAddresses = [url]
        let opening = Task { await tools.run(AgentToolCall(name: "open_tab", arguments: ["url": .string(url.absoluteString)]), for: grant, state: state) }
        try await waitUntil { !host.tabs.isEmpty }
        host.tabs[0].spaceID = host.spaces(in: FakeHost.defaultPersona.id)[1].id
        host.tabs[0].title = "Outside the approved space"
        let result = await opening.value.result
        #expect(result.status == .refused)
        #expect(result.code == "P17")
        #expect(!result.text.contains("Outside the approved space"))
        #expect(result.structured?["url"] == nil)
    }

    @Test(arguments: [1, 2]) func movingDuringElementReadOrInputPreparationSendsNoInput(_ movingOnScript: Int) async {
        let host = FakeHost()
        let grant = grant(host)
        let state = AgentGrantState()
        let tools = AgentToolHost(host: host, allowsAI: { _ in true })
        let tab = AgentTabInfo(id: UUID(), spaceID: grant.spaceID, title: "Page", url: URL(string: "https://example.org/"), isLoading: false, engine: .webKit, agentOwnerID: grant.id)
        host.tabs = [tab]
        let handle = state.handles.tabs.handle(for: tab.id)
        let input = ScopeInput()
        host.inputs[tab.id] = AgentTabInput(input: input, zoomFactor: 1)
        host.pageScriptReplies = [
            #"{"url":"https://example.org/","facts":{"tag":"body","role":"generic","name":"","isEditable":false,"isFileInput":false,"isSelect":false,"submitsForm":false,"formFields":[]}}"#,
            #"{"url":"https://example.org/","token":1,"viewport":{"left":0,"top":0,"scale":1,"w":800,"h":600}}"#,
        ]
        var scripts = 0
        host.onPageScript = {
            scripts += 1
            if scripts == movingOnScript { host.tabs[0].spaceID = host.spaces(in: FakeHost.defaultPersona.id)[1].id }
        }
        let result = await tools.run(AgentToolCall(name: "press", arguments: ["tab": .string(handle), "keys": "Escape"]), for: grant, state: state).result
        #expect(result.status != .ok)
        // Changing the scope disarms the prepared target check; no input is sent.
        #expect(scripts == (movingOnScript == 1 ? 1 : 3))
        #expect(input.calls == 0)
    }
}

private final class ScopeInput: EngineInput {
    var calls = 0
    func movePointer(to point: CGPoint, modifiers: EngineInputModifiers) throws { calls += 1 }
    func click(at point: CGPoint, count: Int, modifiers: EngineInputModifiers) throws { calls += 1 }
    func scroll(at point: CGPoint, deltaX: Double, deltaY: Double, modifiers: EngineInputModifiers) throws { calls += 1 }
    func press(_ key: EngineKey, modifiers: EngineInputModifiers) throws { calls += 1 }
    func insertText(_ text: String) throws { calls += 1 }
}
