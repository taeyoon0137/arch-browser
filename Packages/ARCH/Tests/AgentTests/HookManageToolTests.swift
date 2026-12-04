// The hook tools of an in-app session (docs/agents.md, Tools ▸ Hooks from agents), through a fake registry: list_hooks lists the hooks in the session's tab range in every mode; creating, editing, pausing, resuming, moving, duplicating, running, deleting, and clearing activity follow the mode alone (Read Only refuses, Ask Before Acting asks once on the card, the other modes act); a hook whose places reach outside the tab range is neither listed nor changed.
import AgentControl
import Events
import Foundation
import Testing
@testable import Agent

/// A hook registry that keeps hooks as the tools see them and records each call.
@MainActor final class FakeHookManager: AgentHookManaging {
    var hooks: [AgentHookInfo] = []
    var calls: [String] = []
    var changes: [AgentHookChange] = []
    var report = AgentHookRunReport(outcome: "completed", renamedTabs: ["Docs"])
    var allowsShellScripts = false
    var shellHooksWaitingForShellScripts = 0

    func hooks(addedBy client: AgentClientIdentity.Key) -> [AgentHookSummary] { [] }
    func propose(_ proposal: AgentHookProposal, from client: AgentClientIdentity, grant: AgentGrant) async -> AgentHookDecision { .refused("") }
    func addFromSession(_ proposal: AgentHookProposal, sessionTitle: String) async -> AgentHookDecision { .refused("") }
    func remove(_ id: UUID, addedBy client: AgentClientIdentity.Key) -> Bool { false }
    func grantsDidChange(inForce clients: Set<AgentClientIdentity.Key>) {}

    func listedHooks() -> [AgentHookInfo] {
        hooks.enumerated().map { offset, hook in
            var hook = hook
            hook.position = offset + 1
            return hook
        }
    }

    func createHook(_ change: AgentHookChange) async -> Result<UUID, AgentHookRefusal> {
        changes.append(change)
        let id = UUID()
        hooks.append(AgentHookInfo(id: id, name: change.name ?? "", position: 0, event: change.event ?? .pageLoaded, situation: "", filter: BrowserEventFilter(scope: change.scope ?? .everywhere)))
        calls.append("create \(change.name ?? "")")
        return .success(id)
    }

    func editHook(_ id: UUID, _ change: AgentHookChange) async -> Result<Void, AgentHookRefusal> {
        changes.append(change)
        calls.append("edit \(name(of: id))")
        return .success(())
    }

    func deleteHook(_ id: UUID) -> Result<Void, AgentHookRefusal> {
        calls.append("delete \(name(of: id))")
        hooks.removeAll { $0.id == id }
        return .success(())
    }

    func pauseUserHook(_ id: UUID) -> Result<Void, AgentHookRefusal> {
        calls.append("pause \(name(of: id))")
        if let index = hooks.firstIndex(where: { $0.id == id }) { hooks[index].isActive = false }
        return .success(())
    }

    func resumeUserHook(_ id: UUID) -> Result<Void, AgentHookRefusal> {
        calls.append("resume \(name(of: id))")
        if let index = hooks.firstIndex(where: { $0.id == id }) { hooks[index].isActive = true }
        return .success(())
    }

    func moveHook(_ id: UUID, to index: Int) -> Result<Void, AgentHookRefusal> {
        calls.append("move \(name(of: id)) \(index)")
        return .success(())
    }

    func duplicateHook(_ id: UUID) -> Result<UUID, AgentHookRefusal> {
        calls.append("duplicate \(name(of: id))")
        return .success(UUID())
    }

    func runHook(_ id: UUID, onTab tabID: UUID, applying: Bool) async -> AgentHookRunReport {
        calls.append("run \(name(of: id)) \(applying)")
        return report
    }

    func clearHookActivity() {
        calls.append("clear")
    }

    private func name(of id: UUID) -> String { hooks.first { $0.id == id }?.name ?? "?" }
}

@MainActor @Suite(.serialized) struct HookManageToolTests {
    private func start(_ service: AgentService, _ harness: Harness, mode: AgentAccessLevel) async throws -> (AgentSession, any AgentSessionTools) {
        service.setNewSessionMode(.actInAgentTabs)
        let persona = FakeHost.defaultPersona.id
        let space = try #require(harness.host.spaces(in: persona).first)
        let session = try service.startSession(AgentService.SessionStart(task: "Tidy my hooks", personaID: persona, spaceID: space.id, attachedTabIDs: [], mode: mode, model: nil, effort: nil))
        let runner = try #require(harness.runners.last)
        runner.emit(.ready(SessionToolTests.model))
        try await waitUntil { session.model != nil }
        return (session, service.sessionTools(for: session))
    }

    private func call(_ tools: any AgentSessionTools, _ name: String, _ arguments: [String: AgentJSON] = [:]) async -> AgentToolResult {
        await tools.run(AgentToolCall(name: name, arguments: arguments))
    }

    @Test func hookToolsFollowTheSessionsModeAndRange() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let service = try await harness.makeOpenService()
        let manager = FakeHookManager()
        service.hookRegistrar = manager
        let home = try #require(harness.host.spaces(in: FakeHost.defaultPersona.id).first)
        let office = try #require(harness.host.spaces(in: FakeHost.workPersona.id).first)
        manager.hooks = [
            AgentHookInfo(id: UUID(), name: "Name tabs", position: 0, event: .pageLoaded, situation: "When a new tab loads its first page", loads: "first",
                          filter: BrowserEventFilter(scope: .places([.persona(FakeHost.defaultPersona.id)])), script: "arch.events.on(\"pageLoaded\", async () => {});", permissions: ["tabs.rename"]),
            AgentHookInfo(id: UUID(), name: "Office notes", position: 0, event: .tabOpened, situation: "When a new tab opens", filter: BrowserEventFilter(scope: .places([.space(office.id)]))),
            AgentHookInfo(id: UUID(), name: "Everywhere", position: 0, event: .tabSelected, situation: "When you select a tab"),
        ]
        let (session, tools) = try await start(service, harness, mode: .readOnly)

        // Read Only lists the hooks in the Persona's range, with their script, and changes none.
        let listed = await call(tools, "list_hooks")
        #expect(listed.status == .ok && listed.text.contains("Name tabs") && listed.text.contains("arch.events.on") && listed.text.contains("Default"))
        #expect(!listed.text.contains("Office notes") && !listed.text.contains("1. Everywhere") && listed.text.contains("2 more hooks"))
        #expect(await call(tools, "pause_hook", ["hook": "Name tabs"]).status != .ok && manager.calls.isEmpty)

        // Act in Agent Tabs changes at once, by name or id, without a card.
        session.setMode(.actInAgentTabs)
        #expect(await call(tools, "pause_hook", ["hook": "name tabs"]).status == .ok)
        #expect(await call(tools, "resume_hook", ["hook": .string(manager.hooks[0].id.uuidString)]).status == .ok)
        #expect(await call(tools, "move_hook", ["hook": "Name tabs", "position": 9]).structured?["position"] == 3)
        #expect(await call(tools, "duplicate_hook", ["hook": "Name tabs"]).status == .ok)
        #expect(await call(tools, "pause_hook", ["hook": "Office notes"]).code == "hookNotFound")
        #expect(manager.calls == ["pause Name tabs", "resume Name tabs", "move Name tabs 2", "duplicate Name tabs"] && service.approvals.pending.isEmpty)

        // An edit passes only the fields given, with places resolved in the range; a place outside it is refused.
        let edited = await call(tools, "update_hook", ["hook": "Name tabs", "places": [.string("Default / \(home.name)")], "sites": ["example.com"], "runs_per_day": 0,
                                                       "agent_options": #"{"prompt": "Name it.", "model": {"tier": "fast"}}"#])
        #expect(edited.status == .ok)
        let change = try #require(manager.changes.last)
        #expect(change.scope == .places([.space(home.id)]) && change.sites?.map(\.value) == ["example.com"] && change.exceptSites == [] && change.runsPerDay == 0)
        #expect(change.name == nil && change.event == nil && change.agentOptions?["prompt"] == "Name it.")
        #expect(await call(tools, "update_hook", ["hook": "Name tabs", "places": ["Work"]]).code == AgentRule.p17.rawValue)
        #expect(await call(tools, "update_hook", ["hook": "Name tabs", "script": "x", "generated_script": true]).code == "invalidArguments")
        #expect(manager.changes.count == 1)

        // Creating a shell hook passes its file.
        let created = await call(tools, "create_hook", ["name": "Log loads", "event": "pageLoaded", "script_path": "/tmp/log.sh", "places": [.string(home.name)]])
        #expect(created.status == .ok && manager.changes.last?.shellScriptPath == "/tmp/log.sh" && manager.changes.last?.scope == .places([.space(home.id)]))

        // A new hook without places runs in the session's tab range, here its Persona, not Everywhere.
        #expect(await call(tools, "create_hook", ["name": "Range default", "event": "tabOpened", "script": "x"]).status == .ok)
        #expect(manager.changes.last?.scope == .places([.persona(FakeHost.defaultPersona.id)]))

        // run_hook runs on a tab in the range and reports the names.
        let tab = AgentTabInfo(id: UUID(), spaceID: home.id, title: "Docs", url: URL(string: "https://example.com/"), isLoading: false, engine: .webKit, agentOwnerID: nil)
        harness.host.tabs.append(tab)
        harness.host.userTabIDs.insert(tab.id)
        let handle = session.handles.tabs.handle(for: tab.id)
        let ran = await call(tools, "run_hook", ["hook": "Name tabs", "tab": .string(handle), "apply": false])
        #expect(ran.status == .ok && ran.text.contains("would name") && manager.calls.last == "run Name tabs false")

        // Ask Before Acting asks once on the card; Allow deletes.
        session.setMode(.askBeforeActing)
        // A shell hook's file while Allow Shell Scripts is off: the card says the step turns it on and how many paused shell hooks run again.
        manager.shellHooksWaitingForShellScripts = 2
        let shell = Task { await call(tools, "create_hook", ["name": "Shell log", "event": "pageLoaded", "script_path": "/tmp/log.sh"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let shellCard = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(shellCard.action == "Add the hook \u{201C}Shell log\u{201D} and turn on Allow Shell Scripts; 2 paused shell hooks run again too")
        #expect(await service.approvals.answer(shellCard.id, with: .allowOnce))
        let shellResult = await shell.value
        #expect(shellResult.status == .ok && shellResult.text.contains("Allow Shell Scripts is on now, and 2 paused shell hooks run again."))
        // A move without a position fails before any card asks.
        #expect(await call(tools, "move_hook", ["hook": "Name tabs"]).code == "invalidArguments" && service.approvals.pending.isEmpty)
        let asking = Task { await call(tools, "delete_hook", ["hook": "Name tabs"]) }
        try await waitUntil { service.approvals.pending.contains { $0.ownerID == session.id } }
        let card = try #require(service.approvals.pending.first { $0.ownerID == session.id })
        #expect(card.action == "Delete the hook \u{201C}Name tabs\u{201D}" && manager.calls.last != "delete Name tabs")
        #expect(await service.approvals.answer(card.id, with: .allowOnce))
        #expect(await asking.value.status == .ok && manager.calls.last == "delete Name tabs")

        // Clear Activity needs every hook in the range; All Personas reaches them all.
        session.setMode(.alwaysAllow)
        #expect(await call(tools, "clear_hook_activity").code == AgentRule.p17.rawValue)
        session.setTabRange(.allPersonas)
        let all = await call(tools, "list_hooks")
        #expect(all.text.contains("Office notes") && all.text.contains("Everywhere") && all.text.contains("Work / Office"))
        #expect(await call(tools, "pause_hook", ["hook": "Office notes"]).status == .ok)
        #expect(await call(tools, "clear_hook_activity").status == .ok && manager.calls.last == "clear")
    }

    @Test func theCatalogMarksChangesAsWaitingForTheUser() {
        let tools = Dictionary(uniqueKeysWithValues: AgentToolCatalog.hookTools.map { ($0.name, $0) })
        #expect(Set(tools.keys) == ["list_hooks", "create_hook", "update_hook", "pause_hook", "resume_hook", "move_hook", "duplicate_hook", "run_hook", "delete_hook", "clear_hook_activity"])
        #expect(tools["list_hooks"]?.toolClass == .reads)
        for (name, tool) in tools where name != "list_hooks" {
            #expect(tool.toolClass == .interacts && tool.traits.contains(.waitsForUser))
            #expect(tool.traits.contains(.destructive) == (name == "delete_hook" || name == "clear_hook_activity"))
        }
        #expect(AgentToolHost.servedTools.contains("update_hook"))
    }
}
