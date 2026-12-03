// Also Install In and Install in Other Personas…: which Personas a plugin can go to and in which order the chosen ones install. Personas and identifiers are made up.
import Browsing
import Foundation
import Plugins
@testable import Preferences
import Testing

@MainActor @Suite struct OtherPersonaInstallTests {
    @Test func personasWithThePluginAreLeftOutAndTheChosenKeepTheListsOrder() {
        let work = Persona(id: UUID(), name: "Work")
        let home = Persona(id: UUID(), name: "Home")
        let school = Persona(id: UUID(), name: "School")
        let others = OtherPersonaInstall(source: Persona.defaultID, candidates: [work, home, school],
                                         hasPlugin: { persona, manifestID in persona == home.id && manifestID == "org.example.versioned" },
                                         copy: { _, _ in PluginCopyResult() }, name: { _ in "" })
        // A pair counts as present where either version's identifier is.
        #expect(others.available(for: ["org.example.plugin"]).map(\.id) == [work.id, home.id, school.id])
        #expect(others.available(for: ["org.example.plugin", "org.example.versioned"]).map(\.id) == [work.id, school.id])
        #expect(others.ordered([school.id, work.id]) == [work.id, school.id])
        #expect(others.ordered([UUID()]).isEmpty)
    }

    /// The Agents Persona is a candidate to check by hand, but All Personas leaves it out.
    @Test func allPersonasLeavesOutTheAgentsPersona() {
        let work = Persona(id: UUID(), name: "Work")
        let agents = Persona(id: UUID(), name: "Agents")
        var others = OtherPersonaInstall(source: Persona.defaultID, candidates: [work, agents], hasPlugin: { _, _ in false },
                                         copy: { _, _ in PluginCopyResult() }, name: { _ in "" })
        others.excludedFromAll = [agents.id]
        #expect(others.available(for: ["org.example.plugin"]).map(\.id) == [work.id, agents.id])
        #expect(others.allPersonas(for: ["org.example.plugin"]) == [work.id])
        #expect(others.ordered([agents.id]) == [agents.id])
    }
}
