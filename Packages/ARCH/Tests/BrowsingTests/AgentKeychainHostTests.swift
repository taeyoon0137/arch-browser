// The keychain tools' item IDs (docs/agents.md, Tools ▸ Settings): a plugin secret's ID names its Persona, its plugin, and its key, and a key the plugin keeps itself may hold a slash.
import Agent
import Foundation
import Plugins
import Testing
@testable import Browsing

@MainActor
@Suite struct AgentKeychainHostTests {
    @Test func aPluginSecretsIDNamesItsPersonaPluginAndKey() throws {
        let persona = UUID()
        let id = BrowserAgentHost.pluginItemID(persona, "org.example.settings", "own/token")
        #expect(id == "plugin/\(persona.uuidString)/org.example.settings/own/token")
        let parts = try #require(BrowserAgentHost.pluginItemParts(id))
        #expect(parts.personaID == persona && parts.pluginID == "org.example.settings" && parts.key == "own/token")
        #expect(BrowserAgentHost.pluginItemParts("plugin/\(persona.uuidString)/org.example.settings") == nil)
        #expect(BrowserAgentHost.pluginItemParts("plugin/not-a-uuid/org.example.settings/key") == nil)
        #expect(BrowserAgentHost.pluginItemParts("ai/openai") == nil)
    }

    /// A loaded Persona and one whose plugins have not loaded list alike: each declared secret, set or not, a secret an installed plugin keeps itself, and one a removed plugin left, which the Keychain path serves.
    @Test func listsDeclaredStoredAndLeftSecretsAlike() {
        let persona = UUID()
        let declared = [PluginDeclaredSecret(pluginID: "org.example.a", pluginName: "A", key: "token", title: "Token"),
                        PluginDeclaredSecret(pluginID: "org.example.a", pluginName: "A", key: "unset", title: "Unset")]
        let stored = [(pluginID: "org.example.a", key: "token"), (pluginID: "org.example.a", key: "own/cache"), (pluginID: "org.example.gone", key: "key")]
        let items = BrowserAgentHost.pluginSecretItems(personaID: persona, personaName: "Work", declared: declared, stored: stored, names: [:])
        let prefix = "plugin/\(persona.uuidString)/"
        #expect(items.map(\.id) == [prefix + "org.example.a/token", prefix + "org.example.a/unset", prefix + "org.example.a/own/cache", prefix + "org.example.gone/key"])
        #expect(items.map(\.kind) == ["pluginSecret", "pluginSecret", "pluginStoredSecret", "pluginStoredSecret"])
        #expect(items.map(\.isSet) == [true, false, true, true])
        #expect(items.allSatisfy { $0.isWritable && $0.personaID == persona })
        #expect(items[3].name == "org.example.gone: key")
    }
}
