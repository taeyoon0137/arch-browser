// The hook tools' side of the registry (docs/agents.md, Tools ▸ Hooks from agents): the calls Settings ▸ Automation makes, for an agent whose mode already allowed the step.
// Its changes go through `add(_:script:)` and `update(_:script:)`, which check them as they check the editor's; a shell script's file is read and its interpreter resolved as the trust sheet does. Neither path asks for Touch ID: Confirm with Touch ID applies to the trust sheet and to outside programs' proposals, and an agent's step follows its mode alone.
// Duplicate's copy is made here, so that the pane and the tools make the same copy (`Hook.duplicate(file:)`).
import Agent
import AgentControl
import AI
import Events
import Foundation

/// Why a hook cannot be duplicated, as a sentence for the page and the tools.
public struct HookDuplicateRefusal: LocalizedError, Equatable {
    public var sentence: String
    public var errorDescription: String? { sentence }
}

extension Hook {
    /// A copy for after the list's last hook, with the original's script, switched on and the user's, also of an outside program's hook. Refused for a shell script, which is trusted for its own hook only, and for a file that is missing or changed outside Arch, which no copy takes (hook decision 8).
    public func duplicate(file: HookScriptFile?) throws(HookDuplicateRefusal) -> (hook: Hook, script: Data) {
        let quoted = "\u{201C}\(name)\u{201D}"
        guard !script.isShell else { throw HookDuplicateRefusal(sentence: localized("A shell script is trusted for its own hook only. Make a new hook with its file instead.")) }
        guard let file else { throw HookDuplicateRefusal(sentence: localized("Arch cannot read the script of \(quoted).")) }
        guard file.matchesDigest else { throw HookDuplicateRefusal(sentence: localized("The script of \(quoted) changed outside Arch. Review it before you duplicate the hook.")) }
        var copy = self
        copy.id = UUID()
        copy.name = localized("\(name) Copy")
        copy.state = .active
        copy.origin = .user
        copy.created = Date()
        return (copy, file.contents)
    }
}

extension HookRegistry {
    /// Duplicate: adds the hook's copy after the last hook and returns the copy's ID.
    @discardableResult
    public func duplicate(_ id: UUID) throws -> UUID {
        guard let hook = hooks.first(where: { $0.id == id }) else { throw HookRegistryError.unknownHook }
        let copy = try hook.duplicate(file: scriptFile(of: id))
        try add(copy.hook, script: copy.script)
        return copy.hook.id
    }
}

extension HookRegistry: AgentHookManaging {
    /// Every hook in run order. Reading a hook's script pauses an active hook whose file changed outside Arch, as its next run and the editor's Edit would.
    public func listedHooks() -> [AgentHookInfo] {
        let today = Calendar.current.startOfDay(for: Date())
        return hooks.enumerated().map { offset, hook in
            var info = AgentHookInfo(id: hook.id, name: hook.name, position: offset + 1, event: hook.trigger.kind, situation: hook.trigger.situationSentence)
            switch hook.trigger {
            case .pageLoaded(let loads, let restored):
                info.loads = loads == .firstAfterOpen ? "first" : loads == .newAddress ? "new" : "every"
                info.includesRestoredTabs = restored
            case .addressChanged(let changes): info.addressChanges = changes == .newHost ? "new_host" : "any"
            case .titleChanged(let sources): info.titleSources = sources.map(\.rawValue).sorted()
            case .tabClosed(let reasons): info.closeReasons = reasons.map(\.rawValue).sorted()
            case .spaceSwitched(let personaChangesOnly): info.personaChangesOnly = personaChangesOnly
            case .tabOpened, .tabSelected, .downloadFinished: break
            }
            info.filter = hook.filter
            let file = scriptFile(of: hook.id)
            info.script = file.flatMap { String(data: $0.contents, encoding: .utf8) }
            info.scriptMatches = file?.matchesDigest ?? false
            switch hook.script {
            case .javaScript(_, let generated):
                info.isGenerated = generated
            case .shell(let source, _, let interpreter):
                info.scriptKind = "shell"
                info.shellSource = source
                info.interpreter = interpreter.path
            }
            info.permissions = hook.grant.permissions.map(\.rawValue).sorted()
            info.agent = hook.agent
            info.agentReadsPages = hook.grant.agent?.tabAccess == .page
            info.record = hook.record
            info.delay = hook.timing.delay.hookSeconds
            info.timeout = hook.timing.timeout.hookSeconds
            info.runsPerDay = hook.timing.runsPerDay
            // The registry may pause the hook as it reads the script.
            let state = hooks.first { $0.id == hook.id }?.state ?? hook.state
            info.isActive = state == .active
            info.pauseReason = state.pauseReason?.rawValue
            info.pauseSentence = state.pauseReason.map(Self.agentSentence(for:))
            switch hook.origin {
            case .user: info.origin = "user"
            case .preset(let name):
                info.origin = "preset"
                info.originName = name
            case .outsideClient(_, let name):
                info.origin = "program"
                info.originName = name
            }
            if let count = dayCounts[hook.id], count.day == today {
                info.runsToday = count.runs
                info.failuresToday = count.failures
            }
            if let last = lastRuns[hook.id]?.last {
                info.lastRun = AgentHookLastRun(date: last.date, outcome: last.outcome.rawValue, code: last.code ?? last.reason?.rawValue, message: last.message, isTest: last.test)
            }
            info.providersForReview = providersForReview(of: hook.id).map(\.destination)
            return info
        }
    }

    public func createHook(_ change: AgentHookChange) async -> Result<UUID, AgentHookRefusal> {
        guard isReady else { return .failure(AgentHookRefusal("Arch has not read its hooks yet. Try again in a moment.")) }
        guard let name = change.name, let kind = change.event else { return .failure(AgentHookRefusal("A new hook needs a name and an event.")) }
        var hook = Hook(name: name, trigger: Self.defaultTrigger(for: kind))
        if change.shellScriptPath != nil {
            hook.script = .shell(source: "", digest: "", interpreter: HookInterpreter(path: "", digest: ""))
        } else if change.script == nil, change.generatedScript != true {
            return .failure(AgentHookRefusal("A new hook needs script, script_path, or generated_script."))
        }
        do {
            let script = try await apply(change, to: &hook, isNew: true)
            guard let script else { return .failure(AgentHookRefusal("A new hook needs a script.")) }
            try withShellScripts(change.shellScriptPath != nil) { try add(hook, script: script) }
            return .success(hook.id)
        } catch let refusal as AgentHookRefusal {
            return .failure(refusal)
        } catch {
            return .failure(AgentHookRefusal(error.localizedDescription))
        }
    }

    public func editHook(_ id: UUID, _ change: AgentHookChange) async -> Result<Void, AgentHookRefusal> {
        guard isReady, var hook = hooks.first(where: { $0.id == id }) else { return .failure(AgentHookRefusal(HookRegistryError.unknownHook.localizedDescription)) }
        do {
            let original = hook
            let script = try await apply(change, to: &hook, isNew: false)
            // The hook may have changed or gone while the interpreter resolved.
            guard let stored = hooks.first(where: { $0.id == id }) else { return .failure(AgentHookRefusal(HookRegistryError.unknownHook.localizedDescription)) }
            if change.shellScriptPath != nil, try AgentJSON(encoding: stored) != AgentJSON(encoding: original) {
                return .failure(AgentHookRefusal("The hook changed while it was being edited. Read it again and retry."))
            }
            try withShellScripts(change.shellScriptPath != nil) { try update(hook, script: script) }
            // A reviewed JavaScript script lets a hook that its change paused run again, as the editor's Save does.
            if script != nil, !hook.script.isShell, stored.state == .paused(.scriptChanged) { resume(id) }
            return .success(())
        } catch let refusal as AgentHookRefusal {
            return .failure(refusal)
        } catch {
            return .failure(AgentHookRefusal(error.localizedDescription))
        }
    }

    /// Turns on Allow Shell Scripts for an agent's step that makes or changes a shell hook, which the session's mode already allowed (its card says so in Ask Before Acting), and turns it off again when the change fails. The user's own Save in Settings still needs the switch on.
    private func withShellScripts(_ needed: Bool, _ body: () throws -> Void) throws {
        let turnsOn = needed && !allowsShellScripts
        if turnsOn { setAllowsShellScripts(true) }
        do { try body() } catch {
            if turnsOn { setAllowsShellScripts(false) }
            throw error
        }
    }

    public func deleteHook(_ id: UUID) -> Result<Void, AgentHookRefusal> {
        guard isReady, hooks.contains(where: { $0.id == id }) else { return .failure(AgentHookRefusal(HookRegistryError.unknownHook.localizedDescription)) }
        do { try removeSavedHook(id) } catch { return .failure(AgentHookRefusal(error.localizedDescription)) }
        return .success(())
    }

    public func pauseUserHook(_ id: UUID) -> Result<Void, AgentHookRefusal> {
        guard isReady, let hook = hooks.first(where: { $0.id == id }) else { return .failure(AgentHookRefusal(HookRegistryError.unknownHook.localizedDescription)) }
        guard hook.state == .active else { return .failure(AgentHookRefusal("The hook is already paused.")) }
        pause(id)
        return .success(())
    }

    /// Resume, as the row's switch or Resume does. It never allows provider destinations: only the user does, with Review ▸ Allow in Settings ▸ Automation. A hook paused for them stays paused until then, and a resumed hook's runs keep waiting for them.
    public func resumeUserHook(_ id: UUID) -> Result<Void, AgentHookRefusal> {
        guard isReady, let hook = hooks.first(where: { $0.id == id }) else { return .failure(AgentHookRefusal(HookRegistryError.unknownHook.localizedDescription)) }
        guard hook.state != .active else { return .failure(AgentHookRefusal("The hook is already on.")) }
        resume(id)
        return .success(())
    }

    public func moveHook(_ id: UUID, to index: Int) -> Result<Void, AgentHookRefusal> {
        guard isReady, hooks.contains(where: { $0.id == id }) else { return .failure(AgentHookRefusal(HookRegistryError.unknownHook.localizedDescription)) }
        move(id, to: index)
        return .success(())
    }

    public func duplicateHook(_ id: UUID) -> Result<UUID, AgentHookRefusal> {
        guard isReady else { return .failure(AgentHookRefusal("Arch has not read its hooks yet. Try again in a moment.")) }
        do {
            return .success(try duplicate(id))
        } catch {
            return .failure(AgentHookRefusal(error.localizedDescription))
        }
    }

    public func runHook(_ id: UUID, onTab tabID: UUID, applying: Bool) async -> AgentHookRunReport {
        switch await test(id, onTab: tabID, applying: applying) {
        case .notRun(let sentence): return AgentHookRunReport(outcome: "notRun", message: sentence)
        case .finished(let outcome):
            switch outcome {
            case .completed(let actions, _):
                return AgentHookRunReport(outcome: "completed", renamedTabs: actions.map { action in
                    switch action {
                    case .renamedTab(_, let name): return name
                    }
                })
            case .failed(let code, let message): return AgentHookRunReport(outcome: "failed", message: message.isEmpty ? code : message)
            case .timedOut: return AgentHookRunReport(outcome: "timedOut")
            case .cancelled: return AgentHookRunReport(outcome: "cancelled")
            }
        }
    }

    public func clearHookActivity() {
        clearActivity()
    }

    // MARK: Applying a change

    /// A new hook's trigger with the editor's defaults.
    static func defaultTrigger(for kind: BrowserEventKind) -> HookTrigger {
        switch kind {
        case .tabOpened: return .tabOpened
        case .tabClosed: return .tabClosed(reasons: [])
        case .pageLoaded: return .pageLoaded(loads: .firstAfterOpen, includesRestoredTabs: false)
        case .addressChanged: return .addressChanged(changes: .newHost)
        case .titleChanged: return .titleChanged(sources: [.page])
        case .tabSelected: return .tabSelected
        case .downloadFinished: return .downloadFinished
        case .spaceSwitched: return .spaceSwitched(personaChangesOnly: false)
        }
    }

    /// The trigger of `kind` with the change's options over the current trigger's, or the defaults when the kind changes.
    static func trigger(_ kind: BrowserEventKind, from current: HookTrigger, _ change: AgentHookChange) throws(AgentHookRefusal) -> HookTrigger {
        let base = current.kind == kind ? current : defaultTrigger(for: kind)
        switch base {
        case .pageLoaded(let loads, let restored):
            var newLoads = loads
            switch change.loads {
            case "first": newLoads = .firstAfterOpen
            case "new": newLoads = .newAddress
            case "every": newLoads = .every
            case nil: break
            case let other?: throw AgentHookRefusal("loads takes first, new, or every, not \(other).")
            }
            return .pageLoaded(loads: newLoads, includesRestoredTabs: change.includesRestoredTabs ?? restored)
        case .addressChanged(let changes):
            switch change.addressChanges {
            case "new_host": return .addressChanged(changes: .newHost)
            case "any": return .addressChanged(changes: .any)
            case nil: return .addressChanged(changes: changes)
            case let other?: throw AgentHookRefusal("address_changes takes new_host or any, not \(other).")
            }
        case .titleChanged(let sources):
            let chosen = change.titleSources ?? sources
            guard !chosen.isEmpty else { throw AgentHookRefusal("Choose which title changes start the hook.") }
            return .titleChanged(sources: chosen)
        case .tabClosed(let reasons):
            return .tabClosed(reasons: (change.closeReasons ?? reasons).subtracting([.hook]))
        case .spaceSwitched(let personaChangesOnly):
            return .spaceSwitched(personaChangesOnly: change.personaChangesOnly ?? personaChangesOnly)
        case .tabOpened, .tabSelected, .downloadFinished:
            return base
        }
    }

    /// Applies the change to the hook as the editor's `makeHook` does and returns the script's new bytes, or nil to keep Arch's copy. A shell script's file is read and its interpreter resolved in the PATH the script will get.
    private func apply(_ change: AgentHookChange, to hook: inout Hook, isNew: Bool) async throws -> Data? {
        if let name = change.name {
            hook.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !hook.name.isEmpty else { throw AgentHookRefusal("Name the hook.") }
        }
        let kind = change.event ?? hook.trigger.kind
        let kindChanged = kind != hook.trigger.kind
        var wasGenerated = false
        if case .javaScript(_, true) = hook.script { wasGenerated = true }
        hook.trigger = try Self.trigger(kind, from: hook.trigger, change)
        if kindChanged { hook.timing = HookTiming(for: hook.trigger).withRunsPerDay(hook.timing.runsPerDay) }

        if let scope = change.scope {
            if case .places(let places) = scope, places.isEmpty { throw AgentHookRefusal("Choose where the hook runs.") }
            hook.filter.scope = scope
        }
        if let sites = change.sites { hook.filter.sites = sites }
        if let exceptSites = change.exceptSites { hook.filter.exceptSites = exceptSites }
        if let engines = change.engines { hook.filter.engines = engines }
        if let tabKinds = change.tabKinds {
            guard tabKinds.isEmpty || !tabKinds.isDisjoint(with: [.open, .pinned, .favorite, .smallWindow]) else { throw AgentHookRefusal("Choose its tab kinds: at least one of open, pinned, favorite, or small-window.") }
            hook.filter.tabKinds = tabKinds
        }

        // The script, in the hook's language.
        var bytes: Data?
        if let path = change.shellScriptPath {
            guard hook.script.isShell else { throw AgentHookRefusal("A JavaScript hook keeps its language. Make a new hook for a shell script.") }
            let contents: Data
            do { contents = try HookShellScript.read(fileAt: URL(fileURLWithPath: path)) } catch { throw AgentHookRefusal(error.localizedDescription) }
            guard let login = await AILoginShell.path() else { throw AgentHookRefusal(HookShellScript.loginPathSentence) }
            let searchPath = HookShellScript.searchPath(helpers: HookShellScript.appHelpers, loginPath: login)
            let resolved = await Task.detached { HookShellScript.inspect(contents, searchPath: searchPath) }.value
            switch resolved {
            case .success(let resolution): hook.script = .shell(source: path, digest: hook.script.digest, interpreter: resolution.interpreter)
            case .failure(let problem): throw AgentHookRefusal(problem.sentence)
            }
            bytes = contents
        } else if let script = change.script {
            guard !hook.script.isShell else { throw AgentHookRefusal("A shell hook takes its script from a file: give script_path.") }
            let data = Data(script.utf8)
            if let problem = HookScriptRunner.problem(in: data) { throw AgentHookRefusal(problem) }
            hook.script = .javaScript(digest: hook.script.digest, generated: false)
            bytes = data
        } else if change.generatedScript == true || (kindChanged && wasGenerated && change.generatedScript != false) {
            // Arch's agent script follows the situation, as the editor writes it again.
            guard !hook.script.isShell else { throw AgentHookRefusal("A shell hook takes its script from a file: give script_path.") }
            hook.script = .javaScript(digest: hook.script.digest, generated: true)
            bytes = Data(AgentHookTemplate.script(for: kind).utf8)
        } else if change.generatedScript == false, case .javaScript(let digest, true) = hook.script {
            // The generated script becomes the hook's own, as Edit Script does.
            hook.script = .javaScript(digest: digest, generated: false)
        }
        var generated = false
        if case .javaScript(_, true) = hook.script { generated = true }

        // The timing the change names.
        if let delay = change.delay { hook.timing.delay = delay }
        if let timeout = change.timeout { hook.timing.timeout = timeout }
        if let runs = change.runsPerDay { hook.timing.runsPerDay = runs > 0 ? runs : nil }
        if let record = change.record { hook.record = record }

        // Permissions and the agent.
        let usesAgent = change.permissions.map { $0.contains("agent") } ?? (hook.usesAgent || change.agentOptions != nil || generated)
        if change.permissions != nil, !usesAgent, change.agentOptions != nil { throw AgentHookRefusal("Agent options need the agent permission.") }
        if generated, !usesAgent { throw AgentHookRefusal("Arch's agent script runs the agent, so it needs the agent permission. Give a script of your own to turn the agent off.") }
        if let permissions = change.permissions {
            for permission in permissions where HookPermission(rawValue: permission) == nil { throw AgentHookRefusal("Arch has no hook permission named \(permission).") }
            hook.grant.permissions = Set(permissions.compactMap(HookPermission.init(rawValue:)))
        }
        guard usesAgent else {
            hook.grant.permissions.remove(.agent)
            hook.grant.agent = nil
            hook.agent = nil
            return bytes
        }
        let touchesAgent = isNew || !hook.usesAgent || change.agentOptions != nil || change.record != nil || change.runsPerDay != nil || change.agentReadsPages != nil
            || change.timeout != nil || change.generatedScript != nil || bytes != nil || kindChanged
        guard touchesAgent else { return bytes }
        guard hook.agent != nil || change.agentOptions != nil else { throw AgentHookRefusal("The agent permission needs agent_options with prompt and model.") }
        var fields: [String: AgentJSON] = (hook.agent.flatMap { try? AgentJSON(encoding: $0) }?.objectValue)
            ?? ["tabAccess": .string(AgentRunTabAccess.title.rawValue), "tools": .array([.string(AgentToolCatalog.renameTab.name)]), "record": .string(hook.record.rawValue)]
        for (key, value) in change.agentOptions ?? [:] {
            // Limits change field by field; the model and the rest are replaced.
            if key == "limits", case .object(let old)? = fields[key], case .object(let new) = value {
                fields[key] = .object(old.merging(new) { $1 })
            } else {
                fields[key] = value
            }
        }
        if let record = change.record { fields["record"] = .string(record.rawValue) }
        fields["closedTab"] = nil
        fields["dryRun"] = nil
        var options: AgentRunOptions
        do { options = try AgentJSON.object(fields).decode(as: AgentRunOptions.self) } catch {
            throw AgentHookRefusal("The agent options need prompt and model, as arch.agent.run takes them.")
        }
        for tool in options.tools where AgentToolCatalog.tool(named: tool) == nil { throw AgentHookRefusal("Arch has no tool named \(tool).") }
        // Reading page text or the outline needs page access, as the editor's switches give it.
        if !Set(options.tools).isDisjoint(with: AgentRunGrant.pageTools) { options.tabAccess = .page }
        var grant = AgentRunGrant(tools: Set(options.tools), tabAccess: options.tabAccess, minimumRecord: options.record, maximumRecord: options.record,
                                  runsPerDay: hook.timing.runsPerDay, limits: options.limits)
        if hook.script.isShell {
            let readsPages = change.agentReadsPages ?? (hook.grant.agent?.tabAccess == .page)
            grant = HookShellScript.agentGrant(grant, readsPages: readsPages)
            options.tools.removeAll { !grant.tools.contains($0) }
            if grant.tabAccess == .title { options.tabAccess = .title }
        }
        if let reason = grant.refusal(for: options) { throw AgentHookRefusal(reason) }
        hook.agent = options
        hook.record = options.record
        hook.grant.agent = grant
        hook.grant.permissions.insert(.agent)
        if generated { hook.grant.permissions = [.agent] }
        // The hook's time covers the agent run's and its start, as the editor sets it.
        let least = HookTiming.timeoutIncludingStartup(options.limits.timeout)
        hook.timing.timeout = max(change.timeout ?? (isNew || kindChanged ? .zero : hook.timing.timeout), least)
        return bytes
    }

    /// A pause's reason as the tools say it.
    static func agentSentence(for reason: HookPauseReason) -> String {
        switch reason {
        case .user: return "Paused."
        case .failures: return "Paused after failed runs in a row."
        case .providerErrors: return "Paused after repeated errors from its model's provider."
        case .ranTooOften: return "This hook ran too often, so Arch paused it."
        case .stopAllAgents: return "Paused by Stop All Agents."
        case .placeDeleted: return "Paused: the Personas and spaces it ran in were deleted."
        case .scriptChanged: return "Its script changed outside Arch; give it again with update_hook to let it run."
        case .shellScriptsOff: return "Shell scripts are off."
        case .needsNewerArch: return "This hook needs a newer version of Arch."
        case .grantEnded: return "The program's access ended."
        case .unknownProvider: return "Its run would reach a provider that was not set up in Arch; only the user can allow its destinations, with Review ▸ Allow in Settings ▸ Automation."
        }
    }
}

extension HookTiming {
    /// The same timing with the runs a day the user set.
    func withRunsPerDay(_ runs: Int?) -> HookTiming {
        var timing = self
        timing.runsPerDay = runs
        return timing
    }
}
