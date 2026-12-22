// The Agent/Script Automation Editor of Settings ▸ Automation (`docs/hooks.md`): Name, When, Agent, Model, Allowed Actions, Test, Where It Runs, Script, Script Permissions, and Records and Run Limits, in that order, each shown as the draft's guided, generated, shell, or review state allows.
// Save checks the script before the registry stores it with its digest. Review opens a script changed outside Arch; saving allows it to run again.
// Edits made in Arch save without Touch ID, except a shell script the user trusts while Confirm Script Trust with Touch ID is on. When Allow Shell Scripts is on, Shell Script shows the file's text and resolved interpreter path.
// It also shows what the script receives and what its commands may access. Trust and Save copies the bytes the sheet showed.
// Update from File, a changed interpreter, and Let Agent Runs Read Pages show Trust and Save again.
// Where It Runs, Script Permissions, Records and Run Limits, and Arch's generated script start folded; the rest stays in view.
import AppKit
import Agent
import AI
import ARCHEngine
import Controls
import Events
import Hooks
import SwiftUI

/// A shell hook's file as the trust sheet shows it.
struct ShellScriptChoice: Equatable {
    /// Where the user keeps the file, which Update from File reads again.
    var source: String
    /// The bytes the user reads and trusts, which Arch copies.
    var contents: Data
    /// The interpreter as the first line resolves now; nil while the sheet resolves it or when it does not resolve.
    var resolution: HookInterpreterResolution?
    var problem: String?
    /// The lines that differ from the copy the user trusted last, by index, and how many of its lines are gone, after Update from File.
    var changedLines: Set<Int> = []
    var removedLines = 0

    var text: String { String(decoding: contents, as: UTF8.self) }
}

/// What the user last trusted of a shell hook, so that a save that changes none of it keeps Arch's copy.
struct ShellTrust: Equatable {
    /// The file's path, so that another file with the same bytes is trusted as a new file, which Update from File then reads.
    var source: String
    var contents: Data
    var interpreter: HookInterpreter
    var readsPages: Bool
}

/// What the sheet edits: a new hook, or a hook as stored, with its script's text.
struct ScriptHookDraft: Identifiable {
    /// Which sites the hook runs on: all, only the listed ones, or all but the listed ones.
    enum SiteChoice: Hashable {
        case all, only, except
    }

    /// Which engines' tabs the hook runs in.
    enum EngineChoice: Hashable {
        case both, webKit, chromium
    }

    let id: UUID
    /// The hook as stored, whose other settings a save keeps; nil for a new hook.
    let stored: Hook?
    /// The script changed outside Arch, and saving it resumes the hook.
    let isReview: Bool
    let places: [HookPersonaPlaces]
    var name: String
    var kind: BrowserEventKind
    var loads: HookPageLoads = .firstAfterOpen
    var includesRestoredTabs = false
    var addressChanges: HookAddressChanges = .newHost
    var titleSources: Set<BrowserTitleSource> = [.page]
    var closeReasons: Set<BrowserTabCloseReason> = []
    var personaChangesOnly = false
    var isEverywhere = true
    /// The stored scope that Where shows as Everywhere because it names the only Persona, which a save keeps, so that the hook does not reach a Persona added later.
    var scopeShownAsEverywhere: BrowserEventScope?
    var chosenPlaces: Set<BrowserPlace> = []
    var siteChoice = SiteChoice.all
    var siteList = ""
    var excludedSites: [AISitePattern] = []
    var engine = EngineChoice.both
    /// Empty stands for every kind but agent tabs; agent tabs join only when named, with the other kinds listed.
    var tabKinds: Set<BrowserTabKind> = []
    var readsTabs = false
    var renamesTabs = false
    var enablesAgent = false
    var agentModel: AIRouteChoice?
    var agentPrompt = ""
    var agentRenamesTabs = false
    var readsPageText = false
    var readsPageOutline = false
    var guided = false
    var generated = false
    var origin: HookOrigin = .user
    var agentRecord: AgentRunRecord = .none
    var seconds = 30.0 { didSet { originalTimeout = nil } }
    var originalTimeout: Duration?
    var rounds = 2
    var toolCalls = 5
    /// The runs a day the user set; nil counts none.
    var dailyLimit: Int?
    var delay = 1.5
    var script: String
    /// Shell Script, for a new hook while Allow Shell Scripts is on, or a shell hook as stored.
    var isShell = false
    var shell: ShellScriptChoice?
    /// Let Agent Runs Read Pages on the trust sheet, off by default.
    var letsAgentReadPages = false
    var trusted: ShellTrust?
    /// Arch's copy as the user trusted it last, which Update from File and Choose Another File… mark changed lines against; nil for a new hook, and for a copy that changed outside Arch, which is no longer the trusted one.
    var trustedCopy: Data?

    init(new places: [HookPersonaPlaces], guided: Bool = false) {
        id = UUID()
        stored = nil
        isReview = false
        self.places = places
        name = localized("New Automation")
        kind = .pageLoaded
        script = Self.template(for: .pageLoaded)
        renamesTabs = !guided
        self.guided = guided
        generated = guided
        enablesAgent = guided
        if guided { name = localized("New Agent Automation") }
    }

    /// `contents` is a shell script's file, whose bytes the trust sheet shows and copies as they are, and `matchesDigest` whether it is still the copy the user trusted.
    init(editing hook: Hook, script: String, places: [HookPersonaPlaces], reviewing: Bool, isNew: Bool = false, contents: Data? = nil, matchesDigest: Bool = true) {
        id = hook.id
        stored = isNew ? nil : hook
        isReview = reviewing
        self.places = places
        name = hook.name
        kind = hook.trigger.kind
        self.script = script
        origin = hook.origin
        // The guided editor writes Arch's JavaScript, so a shell hook stays in the hand-written one.
        guided = hook.agent != nil && !hook.origin.isOutsideProgram && !hook.script.isShell
        if case .javaScript(_, let isGenerated) = hook.script { generated = isGenerated && !reviewing }
        agentRecord = hook.agent?.record ?? hook.record
        if let limits = hook.agent?.limits {
            let components = limits.timeout.components
            seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
            originalTimeout = limits.timeout
            rounds = limits.rounds
            toolCalls = limits.toolCalls
        }
        dailyLimit = hook.timing.runsPerDay
        let components = hook.timing.delay.components
        delay = Double(components.seconds) + Double(components.attoseconds) / 1e18
        switch hook.trigger {
        case .tabClosed(let reasons): closeReasons = reasons
        case .pageLoaded(let loads, let includesRestoredTabs):
            self.loads = loads
            self.includesRestoredTabs = includesRestoredTabs
        case .addressChanged(let changes): addressChanges = changes
        case .titleChanged(let sources): titleSources = sources
        case .spaceSwitched(let personaChangesOnly): self.personaChangesOnly = personaChangesOnly
        case .tabOpened, .tabSelected, .downloadFinished: break
        }
        if case .places(let chosen) = hook.filter.scope {
            isEverywhere = false
            chosenPlaces = Set(chosen)
            // With one Persona, Where names no Persona (Persona rule 7), and the Persona's place covers every place, as Everywhere does.
            if places.count == 1, let only = places.first, chosenPlaces.contains(.persona(only.id)) {
                isEverywhere = true
                scopeShownAsEverywhere = hook.filter.scope
                chosenPlaces = []
            }
        }
        if !hook.filter.sites.isEmpty {
            siteChoice = .only
            excludedSites = hook.filter.exceptSites
            siteList = hook.filter.sites.map(\.value).joined(separator: "\n")
        } else if !hook.filter.exceptSites.isEmpty {
            siteChoice = .except
            siteList = hook.filter.exceptSites.map(\.value).joined(separator: "\n")
        }
        engine = hook.filter.engines == [.webKit] ? .webKit : hook.filter.engines == [.chromium] ? .chromium : .both
        tabKinds = hook.filter.tabKinds
        enablesAgent = hook.usesAgent
        agentModel = hook.agent?.model
        agentPrompt = hook.agent?.prompt ?? ""
        agentRenamesTabs = hook.grant.agent?.tools.contains("rename_tab") == true
        readsPageText = hook.grant.agent?.tools.contains("read_text") == true
        readsPageOutline = hook.grant.agent?.tools.contains("snapshot") == true
        readsTabs = hook.grant.permissions.contains(.tabs)
        renamesTabs = hook.grant.permissions.contains(.tabsRename)
        if case .shell(let source, _, let interpreter) = hook.script {
            isShell = true
            let bytes = contents ?? Data(script.utf8)
            shell = ShellScriptChoice(source: source, contents: bytes)
            letsAgentReadPages = hook.grant.agent?.tabAccess == .page
            if matchesDigest { trustedCopy = bytes }
            // A script under review is trusted again in full.
            if !reviewing { trusted = ShellTrust(source: source, contents: bytes, interpreter: interpreter, readsPages: letsAgentReadPages) }
        }
    }

    /// Whether saving trusts the shell script again: a new shell script, another file, other bytes or another interpreter than the user trusted, or agent runs that now read pages.
    var needsTrust: Bool {
        guard isShell, let shell else { return false }
        guard let trusted, let interpreter = shell.resolution?.interpreter else { return true }
        return trusted.source != shell.source || trusted.contents != shell.contents || trusted.interpreter != interpreter
            || (enablesAgent && letsAgentReadPages && !trusted.readsPages)
    }

    var scriptText: String { guided && generated ? AgentHookTemplate.script(for: kind) : script }

    /// The granted tools that the editor has no control for, such as those a program asked for. A save keeps them, except a shell script's page tools without Let Agent Runs Read Pages.
    var keptTools: [String] {
        let kept = (stored?.grant.agent?.tools ?? []).subtracting(["rename_tab", "read_text", "snapshot"])
        return (isShell && !letsAgentReadPages ? kept.subtracting(AgentRunGrant.pageTools) : kept).sorted()
    }

    mutating func editGeneratedScript() {
        script = scriptText
        generated = false
    }

    /// Arch's script runs the agent, so restoring it turns agent runs back on.
    mutating func restoreGeneratedScript() {
        generated = true
        enablesAgent = true
    }

    func makeHook() throws -> (hook: Hook, script: Data) {
        func invalid(_ reason: String) -> HookRegistryError { .invalidAgentOptions(reason) }
        let bytes: Data
        if isShell {
            guard let shell else { throw invalid(localized("Choose the script's file.")) }
            if let problem = shell.problem { throw invalid(problem) }
            guard shell.resolution != nil else { throw invalid(localized("Arch is still looking for the script's interpreter.")) }
            bytes = shell.contents
        } else {
            bytes = Data(scriptText.utf8)
            if let problem = HookScriptRunner.localizedProblem(in: bytes) { throw invalid(problem) }
        }
        if let problem = sitePatterns().problem { throw invalid(problem) }
        guard isEverywhere || !chosenPlaces.isEmpty else { throw invalid(localized("Choose where the automation runs.")) }
        guard kind != .titleChanged || !titleSources.isEmpty else { throw invalid(localized("Choose which title changes start the automation.")) }
        guard tabKinds.isEmpty || !tabKinds.isDisjoint(with: Self.offeredTabKinds) else { throw invalid(localized("Choose its tab kinds.")) }
        var hook = stored ?? Hook(id: id, name: name, trigger: trigger, origin: origin)
        if isShell, let shell, let interpreter = shell.resolution?.interpreter {
            hook.script = .shell(source: shell.source, digest: hook.script.digest, interpreter: interpreter)
        }
        hook.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hook.name.isEmpty else { throw invalid(localized("Name the automation.")) }
        if hook.trigger.kind != kind { hook.timing = HookTiming(for: trigger) }
        hook.trigger = trigger
        hook.filter = filter
        hook.grant.permissions = hook.grant.permissions.intersection([.agent])
        // The user's edits give an outside program's hook what the user chooses (`docs/hooks.md`, Hooks from outside programs).
        if readsTabs { hook.grant.permissions.insert(.tabs) }
        if renamesTabs { hook.grant.permissions.insert(.tabsRename) }
        // A shell hook's agent runs read pages only with Let Agent Runs Read Pages.
        var choices = self
        if isShell {
            choices.readsPageText = letsAgentReadPages
            choices.readsPageOutline = letsAgentReadPages
        }
        try choices.configureAgent(in: &hook)
        if isShell, let grant = hook.grant.agent {
            let limited = HookShellScript.agentGrant(grant, readsPages: letsAgentReadPages)
            hook.grant.agent = limited
            hook.agent?.tools.removeAll { !limited.tools.contains($0) }
            if limited.tabAccess == .title { hook.agent?.tabAccess = .title }
        }
        // A hand-written script hook that opens guided can still turn its agent runs off.
        if guided, enablesAgent, var options = hook.agent {
            let timeout = originalTimeout ?? (seconds.isFinite ? HookTiming.duration(seconds: seconds) : .zero)
            options.record = agentRecord
            options.limits = AgentRunLimits(timeout: timeout, rounds: rounds, toolCalls: toolCalls)
            let grant = hook.grant.agent
            AgentHookTemplate.configure(&hook, options: options, dailyLimit: dailyLimit, delay: HookTiming.duration(seconds: delay), generated: generated)
            if let grant {
                hook.grant.agent?.tools = grant.tools
                hook.grant.agent?.tabAccess = grant.tabAccess
                hook.grant.agent?.returnsReply = grant.returnsReply
            }
            if let reason = hook.grant.agent?.refusal(for: options) { throw invalid(reason) }
        }
        return (hook, bytes)
    }

    /// Keep a stored grant's ceilings. A newly authorized script can use titles and suggest names only.
    func configureAgent(in hook: inout Hook) throws {
        guard enablesAgent else {
            hook.grant.permissions.remove(.agent)
            hook.grant.agent = nil
            hook.agent = nil
            return
        }
        guard let agentModel else { throw HookRegistryError.invalidAgentOptions(localized("Choose the model for this automation.")) }
        var grant = hook.grant.agent ?? AgentRunGrant(tools: [], maximumRecord: .none)
        // The agent runs' daily count agrees with the hook's, so that the runner does not refuse runs the registry starts.
        grant.runsPerDay = hook.timing.runsPerDay
        let previouslyGranted = grant.tools
        if agentRenamesTabs { grant.tools.insert("rename_tab") } else { grant.tools.remove("rename_tab") }
        if readsPageText { grant.tools.insert("read_text") } else { grant.tools.remove("read_text") }
        if readsPageOutline { grant.tools.insert("snapshot") } else { grant.tools.remove("snapshot") }
        grant.tabAccess = AgentRunGrant.pageTools.isDisjoint(with: grant.tools) ? .title : .page
        var options = hook.agent ?? AgentRunOptions(prompt: agentPrompt, model: agentModel, tools: [])
        options.tools = Set(options.tools).intersection(grant.tools).union(grant.tools.subtracting(previouslyGranted)).sorted()
        options.tabAccess = AgentRunGrant.pageTools.isDisjoint(with: options.tools) ? .title : .page
        options.model = agentModel
        options.prompt = agentPrompt
        hook.grant.permissions.insert(.agent)
        hook.agent = options
        hook.grant.agent = grant
    }

    var trigger: HookTrigger {
        switch kind {
        case .tabOpened: return .tabOpened
        case .tabClosed: return .tabClosed(reasons: closeReasons)
        case .pageLoaded: return .pageLoaded(loads: loads, includesRestoredTabs: includesRestoredTabs)
        case .addressChanged: return .addressChanged(changes: addressChanges)
        case .titleChanged: return .titleChanged(sources: titleSources)
        case .tabSelected: return .tabSelected
        case .downloadFinished: return .downloadFinished
        case .spaceSwitched: return .spaceSwitched(personaChangesOnly: personaChangesOnly)
        }
    }

    /// The sites as patterns, one per line or separated by commas, and a sentence about the first entry that is not a site.
    func sitePatterns() -> (patterns: [AISitePattern], problem: String?) {
        guard siteChoice != .all else { return ([], nil) }
        var patterns: [AISitePattern] = []
        for entry in siteList.split(whereSeparator: { $0.isNewline || $0 == "," }).map({ $0.trimmingCharacters(in: .whitespaces) }) where !entry.isEmpty {
            guard let pattern = AISitePattern(parsing: entry) else { return (patterns, localized("\u{201C}\(entry)\u{201D} is not a site.")) }
            patterns.append(pattern)
        }
        if siteChoice == .only, patterns.isEmpty { return ([], localized("Enter at least one site.")) }
        return (patterns, nil)
    }

    var filter: BrowserEventFilter {
        var filter = stored?.filter ?? BrowserEventFilter()
        filter.scope = isEverywhere ? scopeShownAsEverywhere ?? .everywhere : .places(Self.ordered(chosenPlaces, in: places))
        let patterns = sitePatterns().patterns
        filter.sites = siteChoice == .only ? patterns : []
        filter.exceptSites = siteChoice == .except ? patterns : (siteChoice == .only ? excludedSites : [])
        switch engine {
        case .both: filter.engines = []
        case .webKit: filter.engines = [.webKit]
        case .chromium: filter.engines = [.chromium]
        }
        filter.tabKinds = tabKinds
        return filter
    }

    /// The close reasons When offers: every reason but closes by hooks, which cannot close tabs yet.
    static let offeredCloseReasons = BrowserTabCloseReason.allCases.filter { $0 != .hook }

    /// A close reason in words, as `TabCloseReason` describes the closes it stands for.
    static func label(of reason: BrowserTabCloseReason) -> String {
        switch reason {
        case .user: return localized("You Close It")
        case .page: return localized("The Page Closes Itself")
        case .crash: return localized("Its Page Process Quits")
        case .archive: return localized("Arch Automatically Closes It")
        case .download: return localized("It Only Opened a Download")
        case .webExtension: return localized("A Web Extension Closes It")
        case .plugin: return localized("A Plugin Closes It")
        case .hook: return localized("An Automation Closes It")
        case .agent: return localized("An Agent Closes It")
        case .spaceDeleted: return localized("Its Persona Is Deleted")
        case .sync: return localized("Sync Removes It")
        }
    }

    /// The tab kinds Where offers, which all on stand for an empty set.
    static let offeredTabKinds: Set<BrowserTabKind> = [.open, .pinned, .favorite, .smallWindow]

    /// Whether the hook runs for tabs of the kind: every kind but agent tabs when the set is empty.
    func includes(_ kind: BrowserTabKind) -> Bool {
        kind == .agent ? tabKinds.contains(.agent) : tabKinds.isEmpty || tabKinds.contains(kind)
    }

    /// Whether Where lets the user turn the kind off: not the last kind left on, since no kind at all would read as every kind.
    func mayExclude(_ kind: BrowserTabKind) -> Bool {
        let included = tabKinds.isEmpty ? Self.offeredTabKinds : tabKinds.intersection(Self.offeredTabKinds)
        return included != [kind]
    }

    /// Turns the kind on or off; the four kinds all on without agent tabs become the empty set, and the last of the four left on stays on.
    mutating func setIncludes(_ kind: BrowserTabKind, _ isOn: Bool) {
        guard isOn || mayExclude(kind) else { return }
        var kinds = tabKinds.isEmpty ? Self.offeredTabKinds : tabKinds
        if isOn { kinds.insert(kind) } else { kinds.remove(kind) }
        tabKinds = kinds == Self.offeredTabKinds ? [] : kinds
    }

    /// The chosen places in the session's order.
    static func ordered(_ chosen: Set<BrowserPlace>, in places: [HookPersonaPlaces]) -> [BrowserPlace] {
        places.flatMap { persona in [BrowserPlace.persona(persona.id)] + persona.spaces.map { BrowserPlace.space($0.id) } }.filter(chosen.contains)
    }

    /// The script a new hook starts with, for the situation's kind.
    static func template(for kind: BrowserEventKind) -> String {
        let action: String
        switch kind {
        case .pageLoaded, .addressChanged, .titleChanged, .tabOpened, .tabSelected:
            action = """
              // For example, name the tab after its site, which needs Rename Tabs and Read Tab Titles and Addresses:
              // const tab = await arch.tabs.get(event.tab.id);
              // if (tab?.url) await arch.tabs.rename(tab.id, new URL(tab.url).hostname);
            """
        default:
            action = """
              // arch.tabs.list() gives the tabs this hook reaches.
            """
        }
        return """
        // Arch runs this script in its sandbox when the hook's situation happens, with the event as `event`.
        arch.events.on("\(kind.rawValue)", async (event) => {
        \(action)
        });

        """
    }
}

/// The Agent/Script Automation Editor of Settings ▸ Automation: a fixed title, its groups in a scrolling form, and Cancel with Add, Save, Trust and Add, or Trust and Save at its foot.
struct ScriptHookSheet: View {
    @ObservedObject var registry: HookRegistry
    @ObservedObject private var aiSettings = AIService.shared.settings
    @State var draft: ScriptHookDraft
    var currentTab: () -> UUID? = { nil }
    let dismiss: () -> Void
    @State private var showsScript = false
    @State private var appliesTest = false
    @State private var testing: Task<Void, Never>?
    @State private var testResult: String?
    @State private var problem: String?
    @State private var resolving: Task<Void, Never>?
    /// Asks for Touch ID or the login password while Confirm Script Trust with Touch ID is on, then saves; a sheet that closes meanwhile saves nothing.
    @State private var trusting: Task<Void, Never>?
    @State private var showsWhere = false
    @State private var showsScriptPermissions = false
    @State private var showsRecords = false

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
                .accessibilityAddTraits(.isHeader)
            ArchDivider()
            Form {
                if draft.isReview {
                    Section {
                        Text(draft.isShell ? localized("Its script or its interpreter changed. Read both below; trusting them again lets the automation run.")
                                           : localized("Its script changed outside Arch. Read the script below; saving it lets the automation run it again.")).foregroundStyle(.secondary)
                    }
                }
                Section(localized("Name")) {
                    TextField(localized("Name"), text: $draft.name)
                    if draft.guided { TabNamesWarning(settings: aiSettings, renames: draft.agentRenamesTabs, kind: draft.kind) }
                }
                whenSection
                agentSettings
                // Bytes that another program wrote run only once the user has read and saved them (hook decision 8).
                if draft.guided && draft.enablesAgent && !draft.isReview { testSection }
                whereSection
                Section(localized("Script")) { scriptRows }
                if !draft.guided || !draft.generated {
                    Section {
                        DisclosureGroup(localized("Script Permissions"), isExpanded: $showsScriptPermissions) {
                            Toggle(localized("Read Tab Titles and Addresses"), isOn: $draft.readsTabs)
                            Toggle(localized("Rename Tabs"), isOn: $draft.renamesTabs)
                        }
                    }
                }
                if draft.enablesAgent && draft.guided {
                    Section {
                        DisclosureGroup(localized("Records and Run Limits"), isExpanded: $showsRecords) { agentRunRows }
                    }
                }
            }
            .settingsForm()
            ArchDivider()
            VStack(alignment: .leading, spacing: 8) {
                if let problem {
                    Text(problem).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    // While Touch ID is asked for, the answer decides; Cancel would leave a save behind.
                    Button(localized("Cancel"), role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(trusting != nil)
                    Button(saveTitle) { save() }
                        .buttonStyle(.arch(.prominent))
                        .keyboardShortcut(.defaultAction)
                        .disabled(testing != nil || trusting != nil || draft.name.trimmingCharacters(in: .whitespaces).isEmpty || routeProblem != nil
                                  || (draft.isShell && draft.shell?.resolution == nil))
                }
                .settingsSheetButtons()
            }
            .padding(16)
        }
        .frame(width: 760)
        .frame(minHeight: 280, idealHeight: min(760, Self.maximumHeight), maxHeight: Self.maximumHeight)
        .onAppear { if draft.isShell, draft.shell?.resolution == nil { resolveInterpreter() } }
        .onDisappear {
            testing?.cancel()
            resolving?.cancel()
            trusting?.cancel()
        }
        .onChange(of: draft.kind) { oldKind, newKind in
            // An untouched template follows the situation.
            if draft.script == ScriptHookDraft.template(for: oldKind) { draft.script = ScriptHookDraft.template(for: newKind) }
        }
        .onChange(of: draft.isShell) { _, isShell in
            // A shell script starts no agent runs yet, so a new shell hook gets no agent grant.
            if isShell { draft.enablesAgent = false }
        }
    }

    /// The screen's usable height less 48 points. The sheet itself is the key window once it shows, so its own height would shrink it at each update.
    private static var maximumHeight: CGFloat {
        let screen = NSApp.mainWindow?.screen ?? NSScreen.main
        return max(280, (screen?.visibleFrame.height ?? 768) - 48)
    }

    /// New Agent Automation, New Script Automation, Edit “name”, or Review “name”, after the name as stored.
    private var title: String {
        if let stored = draft.stored {
            return draft.isReview ? localized("Review \u{201C}\(stored.name)\u{201D}") : localized("Edit \u{201C}\(stored.name)\u{201D}")
        }
        return draft.guided ? localized("New Agent Automation") : localized("New Script Automation")
    }

    @ViewBuilder private var agentSettings: some View {
        Section(localized("Agent")) {
            // A shell script starts its agent runs with `arch-cli agent run`, under the hook's grant and run tabs.
            if !draft.guided || !draft.generated {
                Toggle(localized("Allow Agent Runs"), isOn: $draft.enablesAgent)
            }
            if draft.enablesAgent {
                VStack(alignment: .leading, spacing: 6) {
                    Text(localized("Instructions"))
                    TextField(localized("Instructions"), text: $draft.agentPrompt, prompt: Text("Give the tab a short name in its own language.", bundle: .module), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(2...8)
                }
                if draft.isShell {
                    // Let Agent Runs Read Pages under Script decides a shell hook's page reads.
                    Text(draft.letsAgentReadPages ? localized("The model may read pages on the tabs this automation can access.")
                                                  : localized("The model receives titles and reduced addresses on the allowed tabs.")).font(.callout).foregroundStyle(.secondary)
                } else {
                    Toggle(draft.kind == .tabClosed ? localized("Read Text of the Tabs Left") : localized("Read Page Text"), isOn: $draft.readsPageText)
                    Toggle(draft.kind == .tabClosed ? localized("Read Outlines of the Tabs Left") : localized("Read Page Outline"), isOn: $draft.readsPageOutline)
                    if draft.readsPageOutline { Text(localized("Outlines include headings, labels, and links. Form values are hidden.")).font(.callout).foregroundStyle(.secondary) }
                    Text(!AgentRunGrant.pageTools.isDisjoint(with: draft.keptTools) ? localized("The model may read pages on the tabs this automation can access.")
                         : draft.readsPageText || draft.readsPageOutline ? localized("The model may read the selected kinds of page information on the tabs this automation can access.")
                         : localized("The model receives titles and reduced addresses on the allowed tabs.")).font(.callout).foregroundStyle(.secondary)
                }
                Text(localized("Sites Excluded from AI Features does not block agent runs.")).font(.callout).foregroundStyle(.secondary)
                if draft.kind == .tabClosed { Text(localized("The closed tab provides its last title and address. Actions apply to tabs left in its Space.")).font(.callout).foregroundStyle(.secondary) }
            }
        }
        if draft.enablesAgent {
            Section(localized("Model")) {
                Picker(localized("Use"), selection: $draft.agentModel) {
                    Text(localized("Choose a Model")).tag(nil as AIRouteChoice?)
                    ForEach(agentRoutes, id: \.self) { route in Text(agentRouteName(route)).tag(Optional(route)) }
                }
                if let routeProblem { Text(routeProblem).font(.callout).foregroundStyle(.secondary) }
                if let route = draft.agentModel {
                    let refs = models(on: route)
                    if case .tier(let tier) = route, refs.isEmpty {
                        Menu(localized("Choose a Model for the \(tier.title) Tier")) {
                            ForEach(connectedModels, id: \.self) { ref in Button(aiSettings.title(of: ref)) { aiSettings.setRoute(AIRoute(isEnabled: true, models: [ref]), for: .tier(tier)) } }
                        }
                    }
                    ForEach(refs, id: \.self) { model in
                        if let provider = aiSettings.providers.first(where: { $0.id == model.provider }) {
                            let destination = provider.hookDestination
                            Text("\(aiSettings.title(of: model)) · \(destination)").font(.callout).textSelection(.enabled)
                            if case .commandLine = provider.kind { Text("Each run starts the signed-in command-line tool and can take a few seconds.", bundle: .module).font(.callout).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            Section(localized("Allowed Actions")) {
                Toggle(draft.kind == .tabClosed ? localized("Rename the Tabs Left") : localized("Rename the Tab"), isOn: $draft.agentRenamesTabs)
                let kept = HookRegistry.actions(of: draft.keptTools)
                if !kept.isEmpty { Text(localized("Also allowed: \(kept.joined(separator: ", "))")).font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    /// A guided automation's record and limits, the rows of Records and Run Limits.
    @ViewBuilder private var agentRunRows: some View {
        Picker(localized("Keep"), selection: $draft.agentRecord) {
            Text("Nothing", bundle: .module).tag(AgentRunRecord.none)
            Text("Activity Only", bundle: .module).tag(AgentRunRecord.activity)
            Text("The Session", bundle: .module).tag(AgentRunRecord.session)
        }
        Text(recordDetail).font(.callout).foregroundStyle(.secondary)
        numberRow(localized("Time Limit"), value: $draft.seconds, format: FloatingPointFormatStyle<Double>.number, in: 1...Double.greatestFiniteMagnitude, unit: localized("seconds"))
        numberRow(localized("Steps"), value: $draft.rounds, format: IntegerFormatStyle<Int>.number, in: 1...Int.max, unit: nil)
        numberRow(localized("Actions"), value: $draft.toolCalls, format: IntegerFormatStyle<Int>.number, in: 1...Int.max, unit: nil)
        Toggle(localized("Limit Runs per Day"), isOn: Binding(get: { draft.dailyLimit != nil }, set: { draft.dailyLimit = $0 ? draft.dailyLimit ?? 200 : nil }))
        if draft.dailyLimit != nil {
            numberRow(localized("Runs per Day"), value: Binding(get: { draft.dailyLimit ?? 1 }, set: { draft.dailyLimit = $0 }), format: IntegerFormatStyle<Int>.number, in: 1...Int.max, unit: nil)
        }
        Stepper(localized("Wait Before Running · \(draft.delay.formatted()) seconds"), value: $draft.delay, in: 0...Double.greatestFiniteMagnitude, step: 0.5)
    }

    /// A number the user can type or step, since the ranges are too wide to step through. The range bounds the arrows alone: a time limit under a second can be typed, and Save refuses a value that no run can take.
    private func numberRow<Value: Strideable, Format: ParseableFormatStyle>(_ title: String, value: Binding<Value>, format: Format,
                                                                           in range: ClosedRange<Value>, unit: String?) -> some View
        where Format.FormatInput == Value, Format.FormatOutput == String {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, value: value, format: format)
                    .labelsHidden()
                    .accessibilityLabel(title)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                if let unit { Text(unit).foregroundStyle(.secondary) }
                Stepper(title, value: value, in: range)
                    .labelsHidden()
                    .accessibilityLabel(title)
            }
        }
    }

    private var recordDetail: String {
        switch draft.agentRecord {
        case .none: return localized("Keep usage totals only.")
        case .activity: return localized("Keep activity without page content or replies.")
        case .session: return localized("Keep the transcript in memory until quit.")
        }
    }

    /// The rows of the Script group.
    @ViewBuilder private var scriptRows: some View {
        // Shell scripts are offered for new hand-written hooks while Allow Shell Scripts is on.
        if draft.stored == nil, !draft.guided, registry.allowsShellScripts {
            Picker(localized("Language"), selection: $draft.isShell) {
                Text("JavaScript", bundle: .module).tag(false)
                Text("Shell Script", bundle: .module).tag(true)
            }
            .pickerStyle(.segmented)
        }
        if draft.isShell {
            shellScript
        } else {
            javaScript
        }
    }

    @ViewBuilder private var javaScript: some View {
        if draft.guided {
            if draft.generated {
                // Arch's own script starts folded; a hand-written, shell, or reviewed script stays in view.
                DisclosureGroup(localized("Generated Script"), isExpanded: $showsScript) {
                    Text(draft.scriptText).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button(localized("Edit Script")) { draft.editGeneratedScript() }
                }
            } else {
                Button(localized("Restore Arch’s Script")) { draft.restoreGeneratedScript(); showsScript = true }
            }
        }
        if !draft.guided || !draft.generated {
            TextEditor(text: $draft.script).font(.system(.body, design: .monospaced)).frame(minHeight: 140)
        }
    }

    /// The trust sheet's part: the file, its interpreter, what the script receives and what its commands get, Let Agent Runs Read Pages, and the file's full text with the lines Update from File changed marked.
    @ViewBuilder private var shellScript: some View {
        if let shell = draft.shell {
            LabeledContent(localized("File")) {
                Text(shell.source).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
        HStack {
            Button(draft.shell == nil ? localized("Choose File\u{2026}") : localized("Choose Another File\u{2026}")) { chooseShellFile() }
            if draft.stored != nil, let source = draft.shell?.source {
                Button(localized("Update from File")) { loadShellFile(at: URL(fileURLWithPath: source)) }
            }
        }
        if let shell = draft.shell {
            if let problem = shell.problem {
                Text(problem).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            } else if let resolution = shell.resolution {
                LabeledContent(localized("Interpreter")) {
                    Text(resolution.interpreter.path).font(.caption.monospaced()).textSelection(.enabled)
                }
                if resolution.named != resolution.interpreter.path { Text(verbatim: localized("Found as \(resolution.named).")).font(.caption) }
                ForEach(resolution.writableFolders, id: \.self) { folder in
                    Text("You can change the files in \(folder), which holds this interpreter. If it changes, Arch pauses the automation until you trust it again.", bundle: .module).font(.caption)
                }
            } else {
                ProgressView().controlSize(.small)
            }
            Text(HookShellScript.inputSentence).font(.caption)
            Text(HookShellScript.pathSentence).font(.caption)
            if draft.enablesAgent {
                Toggle(localized("Let Agent Runs Read Pages"), isOn: $draft.letsAgentReadPages)
                Text(HookShellScript.readsPagesSentence).font(.caption)
            }
            if !shell.changedLines.isEmpty || shell.removedLines > 0 {
                Text(changeSummary(shell)).font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(HookShellScript.lines(of: shell.text).enumerated()), id: \.offset) { index, line in
                        Text(line.isEmpty ? " " : line)
                            .font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(shell.changedLines.contains(index) ? ArchColor.changedLineFill : Color.clear)
                    }
                }
                .textSelection(.enabled)
            }
            .frame(minHeight: 140, maxHeight: 260)
        } else {
            Text(HookShellScript.pathSentence).font(.caption)
        }
    }

    private func changeSummary(_ shell: ShellScriptChoice) -> String {
        let changed = shell.changedLines.count == 1 ? localized("1 line is new or changed") : localized("\(shell.changedLines.count) lines are new or changed")
        guard shell.removedLines > 0 else { return localized("\(changed), marked below.") }
        return shell.removedLines == 1 ? localized("\(changed), marked below, and 1 line is gone.") : localized("\(changed), marked below, and \(shell.removedLines) lines are gone.")
    }

    /// An open panel for the script's file, over the settings window.
    private func chooseShellFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.message = localized("Choose the shell script this automation runs. Arch shows it before it trusts it.")
        panel.prompt = localized("Review")
        if let source = draft.shell?.source { panel.directoryURL = URL(fileURLWithPath: source).deletingLastPathComponent() }
        let finish = { (response: NSApplication.ModalResponse) in
            if response == .OK, let url = panel.url { loadShellFile(at: url) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    /// Reads the file and resolves its interpreter. A hook whose copy is still the one the user trusted marks the lines that differ from it.
    private func loadShellFile(at url: URL) {
        do {
            let data = try HookShellScript.read(fileAt: url)
            var choice = ShellScriptChoice(source: url.path, contents: data)
            if let previous = draft.trustedCopy {
                let changes = HookShellScript.changes(from: String(decoding: previous, as: UTF8.self), to: choice.text)
                choice.changedLines = changes.changed
                choice.removedLines = changes.removed
            }
            draft.shell = choice
            problem = nil
            resolveInterpreter()
        } catch {
            problem = error.localizedDescription
        }
    }

    /// Resolves the first line in the PATH the script will get, off the main thread, since the interpreter's digest reads the whole program. Without the login shell's PATH nothing resolves, so the sheet records no interpreter that the runs would not find, and Choose Another File… or Update from File tries again.
    private func resolveInterpreter() {
        guard let contents = draft.shell?.contents else { return }
        draft.shell?.resolution = nil
        draft.shell?.problem = nil
        resolving?.cancel()
        resolving = Task { @MainActor in
            guard let login = await AILoginShell.path() else {
                guard !Task.isCancelled, draft.shell?.contents == contents else { return }
                draft.shell?.problem = HookShellScript.loginPathSentence
                return
            }
            let searchPath = HookShellScript.searchPath(helpers: HookShellScript.appHelpers, loginPath: login)
            let result = await Task.detached { HookShellScript.inspect(contents, searchPath: searchPath) }.value
            guard !Task.isCancelled, draft.shell?.contents == contents else { return }
            switch result {
            case .success(let resolution): draft.shell?.resolution = resolution
            case .failure(let failure): draft.shell?.problem = failure.sentence
            }
        }
    }

    private var testSection: some View {
        Section(localized("Test")) {
            Toggle(localized("Apply Changes"), isOn: $appliesTest)
            Button(testing == nil ? localized("Test on Current Tab") : localized("Stop Test")) {
                if let testing { testing.cancel(); return }
                guard let tab = currentTab() else { testResult = localized("Select a tab first."); return }
                do {
                    let (hook, bytes) = try draft.makeHook()
                    let applying = appliesTest
                    testing = Task { @MainActor in
                        let started = ContinuousClock.now
                        let result = await registry.testDraft(hook, script: bytes, onTab: tab, applying: applying)
                        var lines = [HookSummary.description(of: result, hookName: hook.name)]
                        if case .finished(.completed(let actions, let use)) = result {
                            lines = [applying ? localized("Applied changes") : localized("Preview")]
                            if actions.isEmpty { lines.append(localized("No changes.")) }
                            for case .renamedTab(_, let name) in actions { lines.append(localized("Suggested name: \(name)")) }
                            if let reply = use?.reply { lines.append(reply) }
                            if let use, let model = use.model { lines.append(localized("\(aiSettings.title(of: model)) · \(use.usage.inputTokens) input · \(use.usage.outputTokens) output tokens")) }
                        }
                        lines.append(started.duration(to: .now).formatted())
                        testResult = lines.joined(separator: "\n")
                        testing = nil
                    }
                } catch { testResult = error.localizedDescription }
            }
            .disabled(testing == nil && routeProblem != nil)
            Text("Testing sends a request to the selected provider.", bundle: .module).font(.callout).foregroundStyle(.secondary)
            if let testResult { Text(testResult).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var whenSection: some View {
        Section(localized("When")) {
            Picker(localized("Situation"), selection: $draft.kind) {
                Text(localized("A New Tab Opens")).tag(BrowserEventKind.tabOpened)
                Text(localized("A Tab Loads a Page")).tag(BrowserEventKind.pageLoaded)
                Text(localized("A Tab\u{2019}s Address Changes")).tag(BrowserEventKind.addressChanged)
                Text(localized("A Tab\u{2019}s Title Changes")).tag(BrowserEventKind.titleChanged)
                Text(localized("You Select a Tab")).tag(BrowserEventKind.tabSelected)
                Text(localized("A Tab Closes")).tag(BrowserEventKind.tabClosed)
                Text(localized("A Download Finishes")).tag(BrowserEventKind.downloadFinished)
                Text(localized("You Switch Spaces")).tag(BrowserEventKind.spaceSwitched)
            }
            switch draft.kind {
            case .pageLoaded:
                Picker(localized("Loads"), selection: $draft.loads) {
                    Text(localized("Only a New Tab\u{2019}s First Page")).tag(HookPageLoads.firstAfterOpen)
                    Text(localized("Each New Address")).tag(HookPageLoads.newAddress)
                    Text(localized("Every Load")).tag(HookPageLoads.every)
                }
            case .addressChanged:
                Picker(localized("Changes"), selection: $draft.addressChanges) {
                    Text(localized("Only a New Site")).tag(HookAddressChanges.newHost)
                    Text(localized("Any Change")).tag(HookAddressChanges.any)
                }
            case .titleChanged:
                setToggle(localized("The Page\u{2019}s Title"), .page, in: $draft.titleSources)
                setToggle(localized("Your Names"), .user, in: $draft.titleSources)
                setToggle(localized("Names from Automations and Agents"), .suggested, in: $draft.titleSources)
            case .tabClosed:
                if draft.guided {
                    ForEach(ScriptHookDraft.offeredCloseReasons, id: \.self) { reason in setToggle(ScriptHookDraft.label(of: reason), reason, in: $draft.closeReasons) }
                    Text("Leave all reasons off to include every close.", bundle: .module).font(.callout).foregroundStyle(.secondary)
                } else { Toggle(localized("Only When You Close the Tab"), isOn: Binding(get: { draft.closeReasons == [.user] }, set: { draft.closeReasons = $0 ? [.user] : [] })) }
            case .spaceSwitched:
                Toggle(localized("Only When the Persona Changes"), isOn: $draft.personaChangesOnly)
            default:
                EmptyView()
            }
        }
    }

    /// Where It Runs, folded to a summary of its places and sites until the user opens it.
    private var whereSection: some View {
        Section {
            DisclosureGroup(isExpanded: $showsWhere) {
                whereRows
            } label: {
                LabeledContent(localized("Where It Runs")) {
                    Text(verbatim: "\(HookSummary.scope(of: draft.filter.scope, places: draft.places)) \u{00B7} \(draft.sitePatterns().problem ?? HookSummary.sites(of: draft.filter))")
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    @ViewBuilder private var whereRows: some View {
        Group {
            Toggle(localized("Everywhere"), isOn: $draft.isEverywhere)
            if !draft.isEverywhere {
                // Places read as Persona rule 7 names them; with one Persona, Where lists its spaces alone.
                let namesPersonas = draft.places.count > 1
                ForEach(draft.places, id: \.id) { persona in
                    if namesPersonas {
                        setToggle(HookSummary.name(of: .persona(persona.id), places: draft.places), .persona(persona.id), in: $draft.chosenPlaces)
                    }
                    ForEach(persona.spaces, id: \.id) { space in
                        setToggle(HookSummary.name(of: .space(space.id), places: draft.places), .space(space.id), in: $draft.chosenPlaces)
                            .padding(.leading, namesPersonas ? 16 : 0)
                    }
                }
            }
            Picker(localized("Sites"), selection: $draft.siteChoice) {
                Text("All Sites", bundle: .module).tag(ScriptHookDraft.SiteChoice.all)
                Text("Only These Sites", bundle: .module).tag(ScriptHookDraft.SiteChoice.only)
                Text("All Sites Except These", bundle: .module).tag(ScriptHookDraft.SiteChoice.except)
            }
            if draft.siteChoice != .all {
                let label = draft.siteChoice == .only && !draft.excludedSites.isEmpty
                    ? localized("Sites except \(draft.excludedSites.map(\.value).joined(separator: ", "))") : localized("Sites")
                TextField(label, text: $draft.siteList, prompt: Text(verbatim: "example.com, news.example.org"), axis: .vertical)
            }
            Picker(localized("Engines"), selection: $draft.engine) {
                Text("Both", bundle: .module).tag(ScriptHookDraft.EngineChoice.both)
                Text(EngineKind.webKit.displayName).tag(ScriptHookDraft.EngineChoice.webKit)
                Text(EngineKind.chromium.displayName).tag(ScriptHookDraft.EngineChoice.chromium)
            }
            tabKindToggle(localized("Open Tabs"), .open)
            tabKindToggle(localized("Favorite Tabs"), .pinned)
            tabKindToggle(localized("Pinned Tabs"), .favorite)
            tabKindToggle(localized("Small-Window Tabs"), .smallWindow)
            tabKindToggle(localized("Agent Tabs"), .agent)
        }
    }

    private func setToggle<Element: Hashable>(_ title: String, _ element: Element, in set: Binding<Set<Element>>) -> some View {
        Toggle(title, isOn: Binding(get: { set.wrappedValue.contains(element) }, set: { isOn in
            if isOn { set.wrappedValue.insert(element) } else { set.wrappedValue.remove(element) }
        }))
    }

    /// The four kinds all on stand for an empty set, which matches every kind but agent tabs, so the last of the four left on cannot be turned off; agent tabs turn on and off on their own.
    private func tabKindToggle(_ title: String, _ kind: BrowserTabKind) -> some View {
        Toggle(title, isOn: Binding(get: { draft.includes(kind) }, set: { draft.setIncludes(kind, $0) }))
            .disabled(draft.includes(kind) && !draft.mayExclude(kind))
    }

    private func agentRouteName(_ route: AIRouteChoice) -> String {
        if case .models(let models) = route { return models.map(aiSettings.title(of:)).joined(separator: ", ") }
        return HookSummary.model(of: route)
    }

    private var connectedModels: [AIModelRef] {
        aiSettings.providers.flatMap { provider in
            provider.models.filter { provider.capabilities(of: $0).contains(.agent) }
                .map { AIModelRef(provider: provider.id, model: $0.name) }
        }
    }

    private func models(on route: AIRouteChoice) -> [AIModelRef] {
        switch route {
        case .models(let models): return models
        case .tier(let tier): return aiSettings.route(for: .tier(tier)).models
        }
    }

    private var routeProblem: String? {
        guard draft.enablesAgent else { return nil }
        guard let route = draft.agentModel else { return localized("Choose the model for this automation.") }
        let refs = models(on: route)
        guard !refs.isEmpty, refs.allSatisfy(connectedModels.contains) else { return localized("Choose a connected model that supports agent runs.") }
        let cli = refs.compactMap { ref in aiSettings.providers.first { $0.id == ref.provider } }.filter { provider in
            if case .commandLine = provider.kind { return true }
            return false
        }
        return cli.isEmpty || cli.count == refs.count ? nil : localized("Choose only API models or only command-line models for this route.")
    }

    private var agentRoutes: [AIRouteChoice] {
        var routes = AIModelTier.allCases.map(AIRouteChoice.tier) + connectedModels.map { .models([$0]) }
        if let current = draft.agentModel, !routes.contains(current) { routes.append(current) }
        return routes
    }

    private var saveTitle: String {
        guard draft.needsTrust else { return draft.stored == nil ? localized("Add") : localized("Save") }
        return draft.stored == nil ? localized("Trust and Add") : localized("Trust and Save")
    }

    /// Saves the hook; Trust and Save copies the bytes the sheet showed, after Touch ID or the login password while Confirm with Touch ID is on.
    private func save() {
        do {
            let (hook, data) = try draft.makeHook()
            guard draft.needsTrust, registry.confirmsWithTouchID else { return try commit(hook, data, trusted: draft.needsTrust) }
            trusting = Task { @MainActor in
                defer { trusting = nil }
                let trusted = await registry.authenticator.authenticate(reason: localized("trust the shell script of the automation \u{201C}\(hook.name)\u{201D}"))
                guard !Task.isCancelled else { return }
                guard trusted else {
                    problem = localized("Arch did not trust the script.")
                    return
                }
                do {
                    try commit(hook, data, trusted: true)
                } catch {
                    problem = error.localizedDescription
                }
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    private func commit(_ hook: Hook, _ data: Data, trusted: Bool) throws {
        if draft.stored == nil {
            try registry.add(hook, script: data)
        } else {
            // A shell hook takes other bytes or another interpreter only through trust, which also lifts a pause for a changed script or interpreter.
            try registry.update(hook, script: draft.isShell && !trusted ? nil : data)
            // The reviewed script lets a hook that its change paused run again; a hook paused for another reason stays paused.
            if !draft.isShell, draft.isReview, registry.hooks.first(where: { $0.id == hook.id })?.state == .paused(.scriptChanged) { registry.resume(hook.id) }
        }
        dismiss()
    }
}

extension HookOrigin {
    var isOutsideProgram: Bool {
        if case .outsideClient = self { return true }
        return false
    }
}
