// The registry's side of the agents' hook tools (docs/agents.md, Tools ▸ Hooks from agents) on a real registry in a temporary folder: a created JavaScript hook and Arch's agent script with its grant and time, an edit that changes only the given fields, pause, resume, move, Duplicate's copy, a run on a tab, deletion, and a shell hook made from a file while Allow Shell Scripts is on.
import Agent
import AgentControl
import AI
import Events
import Foundation
import Testing
@testable import Hooks

@MainActor @Suite struct HookAgentToolsTests {
    private let harness = RegistryHarness()

    private static let script = "arch.events.on(\"pageLoaded\", async (event) => {});\n"

    @Test func createsEditsAndManagesHooksThroughTheEditorsCalls() async throws {
        defer { harness.cleanUp() }
        let registry = try await harness.start()

        var change = AgentHookChange()
        change.name = "Name tabs"
        change.event = .pageLoaded
        change.script = Self.script
        change.permissions = ["tabs.rename"]
        change.scope = .places([.space(HookIDs.work)])
        let id = try await registry.createHook(change).get()
        var listed = try #require(registry.listedHooks().first { $0.id == id })
        #expect(listed.loads == "first" && listed.script == Self.script && listed.scriptMatches && listed.permissions == ["tabs.rename"] && listed.isActive)
        #expect(listed.filter.scope == .places([.space(HookIDs.work)]) && listed.origin == "user" && listed.position == 1)

        // A script that does not parse is refused before anything changes.
        var broken = AgentHookChange()
        broken.script = "arch.events.on("
        await #expect(throws: AgentHookRefusal.self) { try await registry.editHook(id, broken).get() }

        // Only the given fields change.
        var edit = AgentHookChange()
        edit.name = "Name new tabs"
        edit.runsPerDay = 50
        edit.sites = [AISitePattern("example.com")]
        edit.exceptSites = []
        try await registry.editHook(id, edit).get()
        let edited = try #require(registry.hooks.first { $0.id == id })
        #expect(edited.name == "Name new tabs" && edited.timing.runsPerDay == 50 && edited.filter.sites.map(\.value) == ["example.com"])
        #expect(edited.filter.scope == .places([.space(HookIDs.work)]) && edited.grant.permissions == [.tabsRename] && edited.trigger == .pageLoaded(loads: .firstAfterOpen, includesRestoredTabs: false))

        // Arch's agent script, its grant, and a time above the agent's.
        var agent = AgentHookChange()
        agent.name = "Agent names"
        agent.event = .tabOpened
        agent.generatedScript = true
        agent.agentOptions = ["prompt": "Name the tab.", "model": ["tier": "fast"], "limits": ["timeout": 20]]
        let agentID = try await registry.createHook(agent).get()
        let made = try #require(registry.hooks.first { $0.id == agentID })
        #expect(made.grant.permissions == [.agent] && made.agent?.tools == ["rename_tab"] && made.agent?.limits.timeout == .seconds(20) && made.agent?.limits.rounds == 2)
        #expect(made.timing.timeout == .seconds(25) && made.grant.agent?.tools == ["rename_tab"])
        if case .javaScript(_, let generated) = made.script { #expect(generated) } else { Issue.record("Arch's agent script is JavaScript.") }
        #expect(registry.scriptFile(of: agentID)?.contents == Data(AgentHookTemplate.script(for: .tabOpened).utf8))

        // Pause, resume, move, duplicate, run, and delete.
        #expect((try? registry.pauseUserHook(id).get()) != nil && registry.hooks.first { $0.id == id }?.state == .paused(.user))
        #expect(throws: AgentHookRefusal.self) { try registry.pauseUserHook(id).get() }
        #expect((try? registry.resumeUserHook(id).get()) != nil && registry.hooks.first { $0.id == id }?.state == .active)
        #expect((try? registry.moveHook(agentID, to: 0).get()) != nil && registry.hooks.first?.id == agentID)
        let copyID = try registry.duplicateHook(id).get()
        let copy = try #require(registry.hooks.last)
        #expect(copy.id == copyID && copy.origin == .user && registry.scriptFile(of: copyID)?.contents == Data(Self.script.utf8))
        // The edit limited the hook to example.com.
        let tab = harness.tab("/", space: HookIDs.work, host: "example.com")
        harness.host.show(tab)
        #expect(await registry.runHook(id, onTab: tab.id, applying: false).outcome == "completed")
        #expect(await registry.runHook(id, onTab: UUID(), applying: true).outcome == "notRun")
        #expect((try? registry.deleteHook(copyID).get()) != nil && !registry.hooks.contains { $0.id == copyID })
        listed = try #require(registry.listedHooks().first { $0.id == id })
        #expect(listed.position == 2 && listed.lastRun?.isTest == true)
    }

    @Test func makesAShellHookFromAFileAndTurnsOnShellScripts() async throws {
        defer { harness.cleanUp() }
        let registry = try await harness.start()
        let file = harness.folder.appendingPathComponent("log.sh")
        try FileManager.default.createDirectory(at: harness.folder, withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho loaded\n".utf8).write(to: file)
        var change = AgentHookChange()
        change.name = "Log loads"
        change.event = .pageLoaded
        change.shellScriptPath = file.path
        // A file that is missing fails, and Allow Shell Scripts, off by default, stays off.
        var missing = change
        missing.shellScriptPath = harness.folder.appendingPathComponent("missing.sh").path
        await #expect(throws: AgentHookRefusal.self) { try await registry.createHook(missing).get() }
        #expect(!registry.allowsShellScripts)
        // The agent's step turns it on with the hook it makes, with no Touch ID.
        switch await registry.createHook(change) {
        case .success(let id):
            #expect(registry.allowsShellScripts)
            let hook = try #require(registry.hooks.first { $0.id == id })
            guard case .shell(let source, _, let interpreter) = hook.script else {
                Issue.record("The hook runs a shell script.")
                return
            }
            #expect(source == file.path && interpreter.path.hasSuffix("sh") && registry.scriptFile(of: id)?.matchesDigest == true)
            // A shell hook keeps its language.
            var edit = AgentHookChange()
            edit.script = Self.script
            await #expect(throws: AgentHookRefusal.self) { try await registry.editHook(id, edit).get() }
        case .failure(let refusal):
            // Without the login shell's PATH, Arch records no interpreter, as the trust sheet does, and leaves the switch off.
            #expect(refusal.message == HookShellScript.loginPathSentence && !registry.allowsShellScripts)
        }
    }
}
