// Tests registry hooks from outside programs (`docs/hooks.md`, Hooks from outside programs; arch-cli hooks).
// A proposal from a grant below Always Allow shows a sheet with its agent's instructions, script, and permissions, and adds the hook after Allow.
// Touch ID confirms it only while the user's Confirm with Touch ID is on.
// A proposal from an Always Allow grant adds the hook at once.
// The hook records the program as its origin and keeps the proposal's grant.
// A decline lets the program propose again at once, and each proposal shows its own sheet.
// The sheet closes unanswered when the program leaves.
// If the program's access ends while its sheet is open, it adds nothing.
// A program adds any number of hooks.
// The user's edits may give the hook more, within the program's Persona.
// A program's hooks run only after the first report of grants.
// They never run on a site excluded from AI.
// They pause with `grantEnded` when the grant ends, including at the launch after a grant until Arch quits.
// A program lists and removes only its own hooks.
import Agent
import AgentControl
import AI
import Events
import Foundation
import Testing
@testable import Hooks

@MainActor final class FakeProposalPrompt: HookProposalPrompting {
    var answer = true
    private(set) var reviews: [HookProposalReview] = []

    func ask(_ review: HookProposalReview) async -> Bool {
        reviews.append(review)
        return answer
    }

    func cancelAll() {}
}

/// A proposal sheet that stays open until `answer` or until its asking task is canceled, as when the program leaves.
@MainActor final class WaitingProposalPrompt: HookProposalPrompting {
    private var waiting: [CheckedContinuation<Bool, Never>] = []
    private(set) var asked = 0

    var isWaiting: Bool { !waiting.isEmpty }

    func ask(_ review: HookProposalReview) async -> Bool {
        asked += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { waiting.append($0) }
        } onCancel: {
            Task { @MainActor in self.answer(false) }
        }
    }

    func answer(_ allowed: Bool) {
        let answered = waiting
        waiting = []
        answered.forEach { $0.resume(returning: allowed) }
    }

    func cancelAll() { answer(false) }
}

final class FakeHookAuthenticator: AgentAuthenticating, @unchecked Sendable {
    private let lock = NSLock()
    private var _answer = true
    private var _count = 0

    var answer: Bool {
        get { lock.withLock { _answer } }
        set { lock.withLock { _answer = newValue } }
    }

    var count: Int { lock.withLock { _count } }

    func authenticate(reason: String) async -> Bool {
        lock.withLock {
            _count += 1
            return _answer
        }
    }
}

@MainActor @Suite(.serialized) struct OutsideHookTests {
    private let program = AgentClientIdentity(key: .signed(identifier: "com.example.agent", team: "ABCDE12345"), name: "agent", executablePath: "/Applications/Agent.app/Contents/MacOS/agent",
                                              host: "Agent", isInterpreter: false)
    private let other = AgentClientIdentity(key: .unsigned(path: "/usr/local/bin/other", codeHash: "00"), name: "other", executablePath: "/usr/local/bin/other", host: nil, isInterpreter: false)
    nonisolated private static let script = "arch.events.on(\"pageLoaded\", async (event) => { await arch.agent.run({ ...event.hook.agent, tabs: [event.tab.id] }) })"

    private func grant(for client: AgentClientIdentity, level: AgentAccessLevel = .askBeforeActing) -> AgentGrant {
        AgentGrant(client: client, personaID: HookIDs.persona, spaceID: HookIDs.work, level: level, scopes: AgentGrantScopes(), expiry: .whenRevoked, grantedAt: Date())
    }

    private func proposal(_ script: String = OutsideHookTests.script) -> AgentHookProposal {
        let options = AgentRunOptions(prompt: "Name the tab.", tabAccess: .title, model: .tier(.fast), record: .activity, tools: ["rename_tab"],
                                      limits: AgentRunLimits(timeout: .seconds(20), rounds: 1, toolCalls: 2))
        return AgentHookProposal(name: "Name tabs", event: .pageLoaded, loads: "first", filter: BrowserEventFilter(kinds: [.pageLoaded], scope: .places([.persona(HookIDs.persona)])),
                                 script: Data(script.utf8), renamesTabs: true, agent: options, record: .activity)
    }

    private func start(_ harness: RegistryHarness) async throws -> (HookRegistry, FakeProposalPrompt) {
        let registry = try await harness.start()
        let prompt = FakeProposalPrompt()
        registry.proposalPrompt = prompt
        registry.grantsDidChange(inForce: [program.key, other.key])
        return (registry, prompt)
    }

    @Test func aProposalAddsTheHookAfterTheSheet() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, prompt) = try await start(harness)
        guard case .added(let id) = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("The hook was not added."); return }
        let review = try #require(prompt.reviews.first)
        #expect(review.script == Self.script && review.clientName == "agent in Agent" && review.clientPath == program.executablePath)
        #expect(review.situation == "When a new tab loads its first page \u{00B7} Personal \u{00B7} all sites")
        #expect(review.agent.first == "Model: Fast tier \u{00B7} Test \u{2014} model-a")
        #expect(review.prompt == "Name the tab.")
        #expect(review.permissions.contains { $0.contains("reply reaches the script") })
        #expect(HookProposalReview.tabNamesSentence == catalogText("Names this hook gives your tabs are saved in Arch's session file, which other programs on this Mac can read."))
        let hook = try #require(registry.hooks.first { $0.id == id })
        #expect(hook.origin == .outsideClient(program.key, name: "agent in Agent"))
        #expect(hook.grant.permissions == [.tabsRename, .agent])
        #expect(hook.grant.agent?.tabAccess == .title && hook.grant.agent?.minimumRecord == .activity && hook.grant.agent?.returnsReply == true)
        #expect(hook.grant.agent?.runsPerDay == nil && hook.timing.timeout == .seconds(25) && hook.timing.runsPerDay == nil)
        #expect(hook.state == .active)
        #expect(registry.hooks(addedBy: program.key).map(\.id) == [id])
        #expect(registry.hooks(addedBy: other.key).isEmpty)
    }

    @Test func anAlwaysAllowGrantAddsTheHookWithoutTheSheet() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, prompt) = try await start(harness)
        prompt.answer = false
        guard case .added(let id) = await registry.propose(proposal(), from: program, grant: grant(for: program, level: .alwaysAllow)) else { Issue.record("Always Allow must add the hook."); return }
        #expect(prompt.reviews.isEmpty)
        #expect(registry.hooks.first { $0.id == id }?.state == .active)
    }

    @Test func readOnlyRefusesAndActInAgentTabsAddsWithoutAsking() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, prompt) = try await start(harness)
        if case .refused = await registry.propose(proposal(), from: program, grant: grant(for: program, level: .readOnly)) {} else { Issue.record("Read Only must refuse.") }
        prompt.answer = false
        if case .added = await registry.propose(proposal(), from: program, grant: grant(for: program, level: .actInAgentTabs)) {} else { Issue.record("The grant should add without asking.") }
        #expect(prompt.reviews.isEmpty)
    }

    /// Touch ID follows the user's Confirm with Touch ID, off by default, at every grant level.
    @Test func touchIDFollowsConfirmWithTouchID() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, prompt) = try await start(harness)
        let authenticator = FakeHookAuthenticator()
        registry.authenticator = authenticator
        #expect(!registry.confirmsWithTouchID)
        guard case .added = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("The hook was not added."); return }
        #expect(authenticator.count == 0 && prompt.reviews.last?.asksForTouchID == false)
        registry.setConfirmsWithTouchID(true)
        authenticator.answer = false
        guard case .declined = await registry.propose(proposal(), from: program, grant: grant(for: program, level: .alwaysAllow)) else { Issue.record("Touch ID must confirm."); return }
        #expect(authenticator.count == 1)
        authenticator.answer = true
        guard case .added = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("The hook was not added."); return }
        #expect(authenticator.count == 2 && prompt.reviews.last?.asksForTouchID == true)
        #expect(registry.hooks.count == 2)
    }

    @Test func aDeclineLetsTheProgramProposeAgainAndAScriptMustParse() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, prompt) = try await start(harness)
        prompt.answer = false
        guard case .declined = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("Don't Allow must decline."); return }
        prompt.answer = true
        guard case .added = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("The sheet shows again at once."); return }
        #expect(prompt.reviews.count == 2)
        guard case .refused = await registry.propose(proposal("arch.events.on(\"pageLoaded\", ("), from: program, grant: grant(for: program)) else { Issue.record("A script that does not parse is refused."); return }
        #expect(registry.hooks.count == 1)
    }

    @Test func eachProposalShowsItsOwnSheetOnlyWhileItsProgramHasAccess() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let registry = try await harness.start()
        let prompt = WaitingProposalPrompt()
        registry.proposalPrompt = prompt
        registry.grantsDidChange(inForce: [program.key, other.key])
        // The program's second proposal shows its own sheet while the first is open.
        let first = Task { await registry.propose(proposal(), from: program, grant: grant(for: program)) }
        let second = Task { await registry.propose(proposal(), from: program, grant: grant(for: program)) }
        #expect(await eventually { prompt.asked == 2 })
        prompt.answer(true)
        guard case .added = await first.value, case .added = await second.value else { Issue.record("Both sheets must add their hooks."); return }
        // When the program leaves, its sheet closes unanswered.
        let left = Task { await registry.propose(proposal(), from: program, grant: grant(for: program)) }
        #expect(await eventually { prompt.isWaiting })
        left.cancel()
        guard case .declined = await left.value else { Issue.record("A program that left must add nothing."); return }
        // Another program's access ends while its sheet is open, and Allow adds nothing.
        let ended = Task { await registry.propose(proposal(), from: other, grant: grant(for: other)) }
        #expect(await eventually { prompt.isWaiting })
        registry.grantsDidChange(inForce: [program.key])
        prompt.answer(true)
        guard case .refused = await ended.value else { Issue.record("A program without access must add nothing."); return }
        #expect(registry.hooks.count == 2)
    }

    @Test func aProgramsHooksRunOnlyAfterTheFirstReportAndOnAnySite() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let registry = try await harness.start()
        // The program's hook runs an agent: an agent step, which keeps to no excluded sites whoever added it.
        let agentGrant = AgentRunGrant(tools: ["rename_tab"], maximumRecord: .none, runsPerDay: 300, limits: AgentRunLimits(timeout: .seconds(20), rounds: 1, toolCalls: 2))
        let options = AgentRunOptions(prompt: "Name the tab.", model: .tier(.fast), tools: ["rename_tab"], limits: AgentRunLimits(timeout: .seconds(20), rounds: 1, toolCalls: 2))
        var hook = instantHook("Name tabs", .tabOpened, filter: BrowserEventFilter(kinds: [.tabOpened], scope: .places([.persona(HookIDs.persona)])),
                               grant: HookGrant(permissions: [.tabsRename, .agent], agent: agentGrant), agent: options)
        hook.origin = .outsideClient(program.key, name: "agent in Agent")
        let programs = try harness.add(hook)
        let users = try harness.add(instantHook("Mine", .tabOpened))
        func open(_ host: String = "example.org") {
            let tab = harness.tab(host: host)
            harness.host.show(tab)
            harness.bus.post(.tabOpened(tab: tab, openerTabID: nil))
        }
        // A program's hook waits for the agents' service to check agent.json and report which programs keep a grant.
        open()
        #expect(await eventually { harness.javaScript.invocations(of: users.id).count == 1 })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(harness.javaScript.invocations(of: programs.id).isEmpty)
        registry.grantsDidChange(inForce: [program.key])
        open()
        #expect(await eventually { harness.javaScript.invocations(of: programs.id).count == 1 })
        // A site excluded from AI reaches the program's agent hook as any site does: the program follows only its grant.
        harness.service.settings.excludedSites.append(AISitePattern("excluded.example"))
        open("excluded.example")
        #expect(await eventually { harness.javaScript.invocations(of: users.id).count == 3 })
        #expect(await eventually { harness.javaScript.invocations(of: programs.id).count == 2 })
    }

    @Test func aProgramAddsAnyNumberOfHooks() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, _) = try await start(harness)
        for _ in 0 ..< 25 {
            guard case .added = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("Every hook must be added."); return }
        }
        #expect(registry.hooks(addedBy: program.key).count == 25)
    }

    @Test func theUsersEditsCanBroadenAProgramsHook() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, _) = try await start(harness)
        guard case .added(let id) = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("The hook was not added."); return }
        let hook = try #require(registry.hooks.first { $0.id == id })
        var elsewhere = hook
        elsewhere.filter.scope = .places([.persona(HookIDs.otherPersona)])
        var everywhere = hook
        everywhere.filter.scope = .everywhere
        for edit in [elsewhere, everywhere] {
            try registry.update(edit, script: nil)
            #expect(registry.hooks.first { $0.id == id }?.filter == edit.filter)
        }
        var titles = hook
        titles.grant.permissions.insert(.tabs)
        titles.record = .none
        try registry.update(titles, script: nil)
        #expect(registry.hooks.first { $0.id == id }?.grant.permissions.contains(.tabs) == true)
        var renamed = hook
        renamed.name = "Tidy names"
        renamed.filter.scope = .places([.space(HookIDs.home)])
        try registry.update(renamed, script: nil)
        #expect(registry.hooks.first { $0.id == id }?.name == "Tidy names")
    }

    @Test func aProgramsHooksPauseWhenItsGrantEndsAndResume() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, _) = try await start(harness)
        guard case .added(let id) = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("The hook was not added."); return }
        guard case .added(let kept) = await registry.propose(proposal(), from: other, grant: grant(for: other)) else { Issue.record("The hook was not added."); return }
        registry.grantsDidChange(inForce: [other.key])
        #expect(registry.hooks.first { $0.id == id }?.state == .paused(.grantEnded))
        #expect(registry.hooks.first { $0.id == kept }?.state == .active)
        registry.resume(id)
        #expect(registry.hooks.first { $0.id == id }?.state == .active)
        // A later change that ends none of the program's grants leaves the resumed hook alone.
        registry.grantsDidChange(inForce: [])
        #expect(registry.hooks.first { $0.id == id }?.state == .active)
        #expect(registry.hooks.first { $0.id == kept }?.state == .paused(.grantEnded))
        // At the next launch, Arch pauses hooks from a program with no grant in force, as after a grant until Arch quits.
        registry.resume(kept)
        #expect(await eventually { FileManager.default.fileExists(atPath: harness.folder.appendingPathComponent("hooks.json").path) })
        let relaunch = RegistryHarness(folder: harness.folder, keys: harness.keys)
        let reopened = try await relaunch.start()
        try #require(await eventually { reopened.hooks.count == 2 })
        reopened.grantsDidChange(inForce: [program.key])
        #expect(reopened.hooks.first { $0.id == id }?.state == .active)
        #expect(reopened.hooks.first { $0.id == kept }?.state == .paused(.grantEnded))
    }

    @Test func aProgramRemovesOnlyItsOwnHooks() async throws {
        let harness = RegistryHarness()
        defer { harness.cleanUp() }
        let (registry, _) = try await start(harness)
        guard case .added(let id) = await registry.propose(proposal(), from: program, grant: grant(for: program)) else { Issue.record("The hook was not added."); return }
        let users = try harness.add(instantHook("Mine", .tabOpened))
        #expect(!registry.remove(id, addedBy: other.key))
        #expect(!registry.remove(users.id, addedBy: program.key))
        #expect(registry.remove(id, addedBy: program.key))
        #expect(registry.hooks.map(\.id) == [users.id])
    }
}
