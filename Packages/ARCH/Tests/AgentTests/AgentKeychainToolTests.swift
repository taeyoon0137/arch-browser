// The keychain tools' write of a plugin secret the list does not name (docs/agents.md, Tools ▸ Settings): one in a Persona in reach is a new item, which the Keychain path writes; any other ID stays unknown.
import Foundation
import Testing
@testable import Agent

@MainActor
@Suite struct AgentKeychainToolTests {
    @Test func aWriteCreatesAPluginSecretOnlyInAPersonaInReach() {
        let persona = UUID()
        let id = "plugin/\(persona.uuidString)/org.example.a/own/token"
        let item = AgentToolHost.unlistedPluginSecret(id, inPersonas: [persona])
        #expect(item?.id == id && item?.personaID == persona && item?.isWritable == true && item?.isSet == false)
        #expect(AgentToolHost.unlistedPluginSecret(id, inPersonas: [UUID()]) == nil)
        #expect(AgentToolHost.unlistedPluginSecret("plugin/\(persona.uuidString)/org.example.a", inPersonas: [persona]) == nil)
        #expect(AgentToolHost.unlistedPluginSecret("ai/openai", inPersonas: [persona]) == nil)
        #expect(AgentToolHost.unlistedPluginSecret("seal/agent.json", inPersonas: [persona]) == nil)
    }
}
