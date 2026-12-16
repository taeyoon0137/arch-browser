// Tests merging Page-Specific Instructions saved elsewhere, such as by an agent's settings tool, into the rows Settings shows.
// A row the user edited, added, or removed keeps that edit. A row the user left takes the saved version or goes with it. Rules added elsewhere follow.
import Agent
import Foundation
import Testing
@testable import Preferences

struct AgentSiteInstructionsMergeTests {
    @Test func rowsTheUserLeftTakeTheSavedVersionAndEditsStay() {
        let kept = AgentSiteInstruction(pattern: "a.example", text: "A")
        let edited = AgentSiteInstruction(pattern: "b.example", text: "B")
        let removedHere = AgentSiteInstruction(pattern: "c.example", text: "C")
        let removedThere = AgentSiteInstruction(pattern: "d.example", text: "D")
        let base = [kept, edited, removedHere, removedThere]

        var editedHere = edited
        editedHere.text = "B, edited in Settings"
        let addedHere = AgentSiteInstruction(pattern: "e.example", text: "E")
        let local = [kept, editedHere, removedThere, addedHere]

        var keptThere = kept
        keptThere.text = "A, changed by an agent"
        var editedThere = edited
        editedThere.text = "B, changed by an agent"
        let addedThere = AgentSiteInstruction(pattern: "f.example", text: "F")
        let saved = [keptThere, editedThere, removedHere, addedThere]

        let merged = AgentSiteInstruction.merged(local: local, base: base, saved: saved)
        #expect(merged == [keptThere, editedHere, addedHere, addedThere])
    }

    @Test func rowsWithoutEditsBecomeTheSavedRules() {
        let base = [AgentSiteInstruction(pattern: "a.example", text: "A")]
        let saved = base + [AgentSiteInstruction(pattern: "b.example", text: "B")]
        #expect(AgentSiteInstruction.merged(local: base, base: base, saved: saved) == saved)
        #expect(AgentSiteInstruction.merged(local: base, base: base, saved: []) == [])
    }
}
