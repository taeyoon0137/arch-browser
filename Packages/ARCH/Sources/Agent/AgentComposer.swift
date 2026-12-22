// The composer starts an in-app session (docs/agents.md, Starting a session; Model choice and fallbacks).
// The native editor attaches explicitly selected @ mentions. Explicit page requests retain their reviewed attachment.
// The mode starts from Settings. The model menu starts with the `agent` route's first model; an effort menu appears when the tool supports it.
// Without a usable model, it explains how to connect an API-key model, Claude Code, or Codex.
// Leading-slash requests reach the model as ordinary task text, including requests to use a user skill.
import AgentControl
import AI
import ARCHEngine
import Controls
import SwiftUI

/// The settings page that can make a model available to a draft.
public enum AgentModelSettingsPage { case features, providers }

/// What the browser gives the panel: how replies render as the page reader renders them, and the actions that leave the panel.
public struct AgentPanelActions {
    /// Inline Markdown without images, each link showing its full address.
    public var formatReply: (String) -> AttributedString
    public var openLink: (URL) -> Void
    /// Selects a tab of the session's, as a step's button does.
    public var showTab: (UUID) -> Void
    public var showReadTab: (UUID) -> Void
    public var openAISettings: () -> Void
    public var openModelSettings: (AgentModelSettingsPage) -> Void
    /// Opens the built-in terminal with the tool's sign-in typed but not run.
    public var signIn: (AIProviderID) -> Void
    /// Opens a new task's composer in the window, which an ended session offers; nil where the window has none.
    public var newTask: (() -> Void)?
    /// Shows or hides the panel's sidebar of earlier conversations; nil where the window has none.
    public var toggleConversations: (() -> Void)?
    /// The window's currently selected tab, including after the panel opened.
    public var currentTabID: (() -> UUID?)?
    /// A tab's icon as the sidebar draws it, for the "@" list and the cards; nil, or nil for a tab, shows the sidebar's globe.
    public var tabIcon: ((UUID) -> AnyView?)?
    /// An engine's mark, for the cards.
    public var engineIcon: ((EngineKind) -> AnyView?)?
    /// The live page of the tab with this ID while `hand_to_user` hands it to the user in this window's agent panel, drawn inside its hand-off card as an output block; nil, or nil for a tab, draws none.
    public var handedPage: ((UUID) -> AnyView?)?

    public init(formatReply: @escaping (String) -> AttributedString, openLink: @escaping (URL) -> Void, showTab: @escaping (UUID) -> Void,
                openAISettings: @escaping () -> Void, signIn: @escaping (AIProviderID) -> Void,
                openModelSettings: ((AgentModelSettingsPage) -> Void)? = nil, showReadTab: ((UUID) -> Void)? = nil, newTask: (() -> Void)? = nil,
                toggleConversations: (() -> Void)? = nil, currentTabID: (() -> UUID?)? = nil, tabIcon: ((UUID) -> AnyView?)? = nil,
                engineIcon: ((EngineKind) -> AnyView?)? = nil, handedPage: ((UUID) -> AnyView?)? = nil) {
        self.handedPage = handedPage
        self.engineIcon = engineIcon
        self.currentTabID = currentTabID
        self.tabIcon = tabIcon
        self.newTask = newTask
        self.toggleConversations = toggleConversations
        self.formatReply = formatReply
        self.openLink = openLink
        self.showTab = showTab
        self.showReadTab = showReadTab ?? showTab
        self.openAISettings = openAISettings
        self.openModelSettings = openModelSettings ?? { _ in openAISettings() }
        self.signIn = signIn
    }
}

/// A bounded excerpt the user can attach from the page reader. The task field holds only their own instructions.
public struct AgentReaderExcerpt: Equatable {
    public let tabID: UUID
    public let documentID: UUID
    public let url: URL
    public let selection: String?
    public let reply: String?

    public init?(tabID: UUID, documentID: UUID, url: URL, selection: String?, reply: String?) {
        guard AgentSite.of(url) != nil else { return nil }
        self.tabID = tabID
        self.documentID = documentID
        self.url = url
        self.selection = Self.excerpt(selection)
        self.reply = Self.excerpt(reply)
        guard self.selection != nil || self.reply != nil else { return nil }
    }

    /// Keep previews and tool results small even for text with long combining sequences.
    private static func excerpt(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        let byteLimit = 4096
        guard text.utf8.prefix(byteLimit + 1).count > byteLimit else { return text }
        let prefix = text.utf8.prefix(byteLimit - "…".utf8.count)
        // A UTF-8 scalar takes up to four bytes. Drop its unfinished tail before adding the ellipsis.
        for tail in 0...3 {
            if let complete = String(bytes: prefix.dropLast(tail), encoding: .utf8) { return complete + "…" }
        }
        return nil
    }

    /// Checks that the attached tab is still the same reviewed document and address.
    public func matches(_ tab: AgentTabInfo?) -> Bool {
        tab?.id == tabID && tab?.documentID == documentID && tab?.url == url
    }
}

/// Where a new session starts and what it starts with. Each one is a new draft.
@MainActor public final class AgentComposerContext: ObservableObject, Equatable, Identifiable {
    public let id = UUID()
    public var personaID: UUID
    public var spaceID: UUID
    /// The private window's session a draft of a private window starts its task in, whose ID `personaID` and `spaceID` then hold; nil for a Persona's space.
    public var privateSessionID: UUID?
    /// The "Persona / Space" name when this draft was created.
    public var place: String
    /// The document reviewed when this draft opened.
    public var tab: AgentTabInfo?
    /// The reader's selection and answer, which Share reader excerpt shares from the start; the user can preview it or turn it off.
    public var readerExcerpt: AgentReaderExcerpt? {
        didSet { sharesExcerpt = readerExcerpt != nil }
    }
    @Published public var text: String
    /// The files attached to the task, which Start adds to it as paths (`AgentAttachedFiles.message`).
    @Published var attachments: [AgentAttachment] = []
    /// Whether files are attached, for resuming a draft that holds only files.
    public var hasAttachments: Bool { !attachments.isEmpty }
    @Published public var mentionedTabs: [AgentTabInfo] = []
    public let mentionDraft = AgentMentionDraft()
    private var fixedGreeting: String?
    @Published public var attachesTab = true
    /// Whether this composer asks what would make Arch easier to use, with the feature request guidance and no suggested tasks.
    public var isFeatureRequest = false
    @Published var sharesExcerpt = false
    @Published var usesAgentsPersona = false
    @Published var mode: AgentAccessLevel?
    @Published var tabRange: AgentTabRange?
    @Published var model: AIModelRef?
    @Published var effort: String?
    @Published public var problem: String?
    private var hasAppliedDefaults = false
    private var hasChosenModel = false
    private var hasChosenEffort = false
    private var pendingDefaultModel: AIModelRef?
    private var pendingDefaultEffort: String?

    public nonisolated static func == (lhs: AgentComposerContext, rhs: AgentComposerContext) -> Bool { lhs === rhs }

    public init(personaID: UUID, spaceID: UUID, place: String, tab: AgentTabInfo?, text: String = "", privateSessionID: UUID? = nil) {
        self.personaID = personaID
        self.spaceID = spaceID
        self.privateSessionID = privateSessionID
        self.place = place
        self.tab = tab
        self.text = text
        self.problem = nil
    }

    /// Defaults are copied once, so changing another draft's defaults never replaces this draft's choices.
    public func applyDefaults(from service: AgentService) {
        guard service.canChangeSettings else { return }
        if !hasAppliedDefaults {
            hasAppliedDefaults = true
            mode = mode ?? service.newSessionMode
            tabRange = tabRange ?? service.settings.newSessionTabRange
            if !hasChosenEffort { effort = effort ?? service.newSessionEffort }
            if model == nil, !hasChosenModel {
                model = service.newSessionModel
                if model == nil {
                    pendingDefaultModel = service.settings.newSessionModel
                    pendingDefaultEffort = effort
                }
            }
        }
        // A CLI catalog may arrive after the draft. Its saved choice wins only until the user chooses a model.
        if let pendingDefaultModel, model == nil, !hasChosenModel, service.agentModels().contains(pendingDefaultModel) {
            model = pendingDefaultModel
            if !hasChosenEffort { effort = pendingDefaultEffort }
            self.pendingDefaultModel = nil
            pendingDefaultEffort = nil
        }
    }

    /// The greeting this draft shows: the store's greeting the first time it is shown, kept while the panel stays open, also when the draft moves to another window or its composer is rebuilt.
    public func greeting() -> String {
        if let fixedGreeting { return fixedGreeting }
        let text = AgentGreeting.shared.textForNewDraft()
        fixedGreeting = text
        return text
    }

    /// Lets a draft the panel reopens take the store's current greeting, so that one written hours earlier never returns.
    public func releaseGreeting() {
        fixedGreeting = nil
    }

    public func chooseModel(_ model: AIModelRef?) {
        hasChosenModel = true
        pendingDefaultModel = nil
        pendingDefaultEffort = nil
        self.model = model
    }

    public func chooseEffort(_ effort: String?) {
        hasChosenEffort = true
        self.effort = effort
    }

    /// Drops a reasoning level the chosen model does not offer, leaving a saved default free to apply when the model changes.
    func dropUnsupportedEffort() {
        effort = nil
    }

    /// The selected tab when it has a document the user can share with this session.
    public var attachableTab: AgentTabInfo? {
        guard let tab, tab.canShareWithAgent else { return nil }
        return tab
    }

    /// A session that starts here at once, as the palette's Ask Agent does, using this draft's model, effort, and range.
    public func sessionStart(task: String, mode: AgentAccessLevel) -> AgentService.SessionStart {
        let tab = attachableTab
        var start = AgentService.SessionStart(task: task, personaID: personaID, spaceID: spaceID, attachedTabIDs: tab.map { [$0.id] } ?? [],
                                              mode: mode, model: model, effort: effort)
        start.tabRange = tabRange
        start.reviewedDocument = tab
        start.privateSessionID = privateSessionID
        start.isFeatureRequest = isFeatureRequest
        return start
    }
}

/// Collects a task, destination, model, mode, and optional page context before starting a session.
public struct AgentComposer: View {
    @ObservedObject var service: AgentService
    @ObservedObject private var settings = AIService.shared.settings
    @ObservedObject private var context: AgentComposerContext
    let actions: AgentPanelActions
    private let permissionNote: String?
    let didStart: (AgentSession) -> Void
    @State private var isTaskFocused = false
    @Environment(\.agentFieldFocusRequest) private var focusRequest
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let accessNamespace: Namespace.ID?
    @State private var suggestionsVisible = false
    /// Set when the task starts: the greeting rises and fades toward the title bar, where mode and reach move, before the session replaces the composer.
    @State private var isLeaving = false
    /// Whether this composer started its session. The composer stays until the session takes the panel, and a second press meanwhile starts nothing.
    @State private var hasStarted = false
    /// The suggested tasks above the field, and the one the arrow keys picked.
    @State private var suggestions: [String]
    @State private var suggestionSymbols: [String]
    @State private var pickedSuggestion: Int?

    public init(service: AgentService, context: AgentComposerContext, actions: AgentPanelActions, permissionNote: String? = nil, accessNamespace: Namespace.ID? = nil, didStart: @escaping (AgentSession) -> Void) {
        context.applyDefaults(from: service)
        self.service = service
        self.context = context
        self.actions = actions
        self.permissionNote = permissionNote
        self.accessNamespace = accessNamespace
        self.didStart = didStart
        let tab = context.attachesTab && !context.usesAgentsPersona ? context.attachableTab : nil
        let isNewToArch = Self.isNewToArch(context)
        // A feature request asks its own question, so no suggested tasks come with it.
        _suggestions = State(initialValue: context.isFeatureRequest ? [] : AgentTaskSuggestions.immediate(for: tab, isNewToArch: isNewToArch))
        _suggestionSymbols = State(initialValue: context.isFeatureRequest ? [] : AgentTaskSuggestions.immediateSymbols(for: tab, isNewToArch: isNewToArch))
    }

    /// Whether the composer suggests setup tasks: outside private windows and the Agents Persona, while the setup suggestion window is open.
    private static func isNewToArch(_ context: AgentComposerContext) -> Bool {
        context.privateSessionID == nil && !context.usesAgentsPersona && AgentSetupSuggestionWindow().isOpen(at: Date())
    }

    private func receiveDrop(_ providers: [NSItemProvider]) {
        AgentDropText.append(providers, to: $context.text, attachments: $context.attachments,
                             service: service, privateSessionID: context.privateSessionID)
    }

    private var models: [AIModelRef] { service.agentModels() }

    private var attachableTab: AgentTabInfo? {
        context.attachableTab
    }

    public var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Spacer(minLength: 0)
                if models.isEmpty {
                    modelSetupNote
                } else {
                    Text(context.isFeatureRequest ? localized("What would make Arch a little easier to use?") : context.greeting())
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .opacity(isLeaving ? 0 : 1)
                        .blur(radius: isLeaving ? 4 : 0)
                        .offset(y: isLeaving ? -12 : 0)
                    accessMenus
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            // The suggestions stay while the user types and leave with the greeting when the task is sent.
            if models.isEmpty {
                modelSetupAction
            } else if !suggestions.isEmpty {
                suggestionList
            }
            inputBox
        }
        // A file dropped anywhere on the composer joins the task, as on its field.
        .modifier(AgentPanelDropTarget(receive: receiveDrop))
        .onAppear {
            isTaskFocused = true
            // Revealed on the next pass, so the rows are drawn hidden first and their staggered entrance plays.
            DispatchQueue.main.async { suggestionsVisible = true }
        }
        // Set again on the next pass, so that a field whose state still said focused takes the keyboard back as well.
        .onChange(of: focusRequest) { _, _ in
            isTaskFocused = false
            DispatchQueue.main.async { isTaskFocused = true }
        }
        .onChange(of: service.canChangeSettings) { _, _ in context.applyDefaults(from: service) }
        .task(id: settings.agentModelSources) {
            await AIService.shared.refreshAgentModels()
            guard !Task.isCancelled else { return }
            context.applyDefaults(from: service)
        }
        .task(id: suggestionSource) { await loadSuggestions() }
    }

    @ViewBuilder private var accessMenus: some View {
        let menus = AgentAccessMenus(service: service,
            mode: Binding(get: { chosenMode }, set: { context.mode = $0 }),
            range: Binding(get: { chosenTabRange }, set: { context.tabRange = $0 }),
            personaID: context.personaID, spaceID: context.spaceID, isPrivate: context.privateSessionID != nil,
            usesAgentsPersona: $context.usesAgentsPersona)
        Group {
            if let accessNamespace, !reduceMotion {
                menus.matchedGeometryEffect(id: "agent-access-menus", in: accessNamespace)
            } else { menus }
        }
        .help(permissionNote ?? "")
    }

    /// Attachments, native task editing, and independent model/reasoning controls share one compact input box.
    private var inputBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = context.problem {
                Text(problem).font(.caption).foregroundStyle(ArchColor.error).fixedSize(horizontal: false, vertical: true)
            }
            if selectedModel == nil {
                Text(localized("The selected model is no longer available. Choose another model to continue."))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let warning = codexInstructionsWarning {
                Text(warning).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                attachment
                AgentDraftAttachments(attachments: $context.attachments)
                AgentMentionInput(text: $context.text, selectedTabs: $context.mentionedTabs, draft: context.mentionDraft,
                    tabs: service.mentionCandidates(for: context), currentTabID: actions.currentTabID?() ?? context.tab?.id,
                    isFocused: $isTaskFocused, onSubmit: submit,
                    onEmptyArrow: { moveSuggestion(by: $0) == .handled }, onEscape: {
                        guard pickedSuggestion != nil else { return false }
                        pickedSuggestion = nil
                        return true
                    }, skills: { AgentSkillChoices.choices(for: nil) }, tabIcon: actions.tabIcon, onPasteFiles: { files in
                        context.attachments = AgentAttachment.adding(files, to: context.attachments)
                    })
                HStack(spacing: 4) {
                    AgentAttachButton(attachments: $context.attachments)
                    AgentModelControls(service: service, models: models, model: selectedModel, effort: context.effort,
                        chooseModel: { context.chooseModel($0) }, chooseEffort: { context.chooseEffort($0) },
                        dropEffort: { context.dropUnsupportedEffort() })
                    Spacer(minLength: 0)
                    AgentRoundButton(symbol: "arrow.up",
                        isEnabled: selectedModel != nil && (!context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !context.attachments.isEmpty),
                        action: start)
                        .help(localized("Start"))
                        .accessibilityLabel(localized("Start"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            // Arch's field fill and edge at the message box's own corners; the box holds the focus while the panel is open, so it draws no ring.
            .archFieldChrome(cornerRadius: 16, isFocused: false)
            .modifier(AgentDropTarget(receive: receiveDrop))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    private func submit() {
        if context.text.isEmpty, let pickedSuggestion { startSuggestion(pickedSuggestion) }
        else { start() }
    }

    // MARK: Suggestions

    /// What the suggestions depend on: the attached page, the Agents Persona, and the chosen model.
    private var suggestionSource: String {
        let tab = context.attachesTab && !context.usesAgentsPersona ? attachableTab?.url?.absoluteString ?? "" : ""
        return tab + "|" + String(context.usesAgentsPersona) + "|" + (selectedModel.map { "\($0.provider.rawValue)/\($0.model)" } ?? "")
    }

    /// Shows the suggestions for the moment at once, then the model's for the attached page when they come, unless the user already picked one.
    private func loadSuggestions() async {
        guard !context.isFeatureRequest else { return }
        let tab = context.attachesTab && !context.usesAgentsPersona ? attachableTab : nil
        let isNewToArch = Self.isNewToArch(context)
        suggestions = AgentTaskSuggestions.immediate(for: tab, isNewToArch: isNewToArch)
        suggestionSymbols = AgentTaskSuggestions.immediateSymbols(for: tab, isNewToArch: isNewToArch)
        pickedSuggestion = nil
        guard let model = selectedModel, let written = await service.suggestTasks(for: tab, model: model), !Task.isCancelled, pickedSuggestion == nil else { return }
        suggestions = written
        suggestionSymbols = written.map { _ in AgentTaskSuggestions.writtenSymbol }
    }

    private func moveSuggestion(by step: Int) -> KeyPress.Result {
        guard context.text.isEmpty, !suggestions.isEmpty else { return .ignored }
        let count = suggestions.count
        pickedSuggestion = pickedSuggestion.map { ($0 + step + count) % count } ?? (step > 0 ? 0 : count - 1)
        return .handled
    }

    private func startSuggestion(_ index: Int) {
        guard suggestions.indices.contains(index), selectedModel != nil else { return }
        context.text = suggestions[index]
        pickedSuggestion = nil
        start()
    }

    /// The suggested tasks use Option-Command-number, leaving Command-number for the sidebar.
    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(suggestions.enumerated()), id: \.offset) { index, task in
                Button { startSuggestion(index) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: suggestionSymbols.indices.contains(index) ? suggestionSymbols[index] : AgentTaskSuggestions.writtenSymbol)
                            .font(.system(size: 11))
                            .frame(width: 18)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(task)
                            .font(.callout)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Text("\u{2325}\u{2318}\(index + 1)")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 7)
                }
                // A row of the panel's lists: the row fill under the pointer, and the selection fill on the suggestion the keys picked.
                .buttonStyle(.archRow(.compact, isSelected: pickedSuggestion == index))
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.option, .command])
                .disabled(selectedModel == nil)
                .accessibilityLabel(task)
                .accessibilityHint(localized("Starts this task"))
                .opacity(suggestionsVisible && !isLeaving ? 1 : 0)
                .blur(radius: isLeaving ? 4 : suggestionsVisible || reduceMotion ? 0 : 5)
                .offset(y: isLeaving ? -8 : suggestionsVisible || reduceMotion ? 0 : 10)
                .animation(reduceMotion ? .easeOut(duration: 0.12) : .easeOut(duration: 0.3).delay(Double(index) * 0.045), value: suggestionsVisible)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// Explicit page handoffs retain their reviewed chip; ordinary drafts use @ mentions only.
    @ViewBuilder private var attachment: some View {
        if let tab = attachableTab, context.attachesTab, !context.usesAgentsPersona {
            HStack(spacing: 8) {
                AgentTabChip(tab: tab) {
                    context.attachesTab = false
                    context.sharesExcerpt = false
                }
                if let excerpt = context.readerExcerpt, excerpt.matches(tab) {
                    Toggle(localized("Share reader excerpt"), isOn: $context.sharesExcerpt)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
        }
    }

    /// With no agent model, the greeting's place says what is missing, in the greeting's type, centered.
    private var modelSetupNote: some View {
        let isEnabled = settings.route(for: .agent).isEnabled
        return VStack(spacing: 6) {
            Text(isEnabled ? localized("Connect an agent model in Settings ▸ AI") : localized("Agent Tasks is turned off"))
                .font(.title3.weight(.semibold))
            Text(isEnabled ? localized("Choose an API-key model with tool calling, or sign in to Claude Code or Codex in Arch’s terminal.") : localized("Turn on Agent Tasks in Settings ▸ AI to continue."))
                .font(.system(size: AgentPanelMetrics.supportingSize))
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The way to Settings takes the suggestions' place, drawn as a suggestion row.
    private var modelSetupAction: some View {
        let isEnabled = settings.route(for: .agent).isEnabled
        return AgentSetupRow(symbol: "gearshape",
                             title: isEnabled ? localized("Open Connections") : localized("Open AI Settings")) {
            actions.openModelSettings(isEnabled ? .providers : .features)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// The mode the user picked, or Settings' mode until the user picks one.
    private var chosenMode: AgentAccessLevel {
        context.mode ?? service.newSessionMode
    }

    /// The tab range the user picked, or Settings' range until the user picks one.
    private var chosenTabRange: AgentTabRange {
        context.tabRange ?? service.settings.newSessionTabRange
    }

    /// The route's first model until the user picks another.
    private var selectedModel: AIModelRef? {
        if let model = context.model { return models.contains(model) ? model : nil }
        return models.first
    }

    /// A CLI preset can change executable or environment without changing its model reference.
    struct EffortSource: Equatable {
        let model: AIModelRef
        let tool: AICommandLineConfiguration

        init?(_ model: AIModelRef?, providers: [AIProviderConfiguration]) {
            guard let model, let provider = providers.first(where: { $0.id == model.provider }),
                  case .commandLine(let tool) = provider.kind, tool.agent != nil else { return nil }
            self.model = model
            self.tool = tool
        }
    }

    /// Codex adds a non-empty `AGENTS.md` (or `AGENTS.override.md`) in its home folder to every turn, which no argument keeps out.
    private var codexInstructionsWarning: String? {
        guard let selectedModel, let provider = settings.providers.first(where: { $0.id == selectedModel.provider }),
              case .commandLine(let tool) = provider.kind, tool.agent == .codex else { return nil }
        let home = tool.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex", isDirectory: true)
        for name in ["AGENTS.override.md", "AGENTS.md"] {
            let file = home.appendingPathComponent(name)
            if let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber, size.intValue > 0 {
                return localized("Codex adds your own instructions from \(file.path) to Arch\u{2019}s sessions. Arch\u{2019}s rules apply whatever the model was told.")
            }
        }
        return nil
    }

    /// Starts a session with the selected task and attachments, leaving errors in the draft.
    /// How long the greeting takes to leave before the session takes the panel.
    private static let leaveDuration = 0.12

    private func start() {
        guard !hasStarted else { return }
        // The attached files reach the agent as their paths under the task (`AgentAttachedFiles.message`).
        let task = AgentAttachedFiles.message(context.text, attaching: context.attachments)
        guard !task.isEmpty, selectedModel != nil else { return }
        guard let mentions = service.reviewedMentions(context.mentionedTabs, for: context) else {
            context.problem = localized("The reviewed page changed or is no longer available.")
            return
        }
        let explicitTab = context.attachesTab && !context.usesAgentsPersona ? attachableTab : nil
        var attached: [UUID] = []
        for id in mentions.map(\.id) + (explicitTab.map { [$0.id] } ?? []) where !attached.contains(id) { attached.append(id) }
        var start = AgentService.SessionStart(task: task, personaID: context.personaID, spaceID: context.spaceID, attachedTabIDs: attached,
                                              mode: chosenMode, model: context.model ?? selectedModel, effort: context.effort,
                                              usesAgentsPersona: context.usesAgentsPersona)
        start.tabRange = chosenTabRange
        start.privateSessionID = context.privateSessionID
        start.isFeatureRequest = context.isFeatureRequest
        start.viewedTabID = actions.currentTabID
        start.reviewedDocument = explicitTab
        start.reviewedDocuments = mentions
        if context.sharesExcerpt, let excerpt = context.readerExcerpt, attached.contains(excerpt.tabID) { start.readerExcerpt = excerpt }
        do {
            let session = try service.startSession(start)
            hasStarted = true
            context.problem = nil
            if context.privateSessionID == nil, !context.usesAgentsPersona { AgentSetupSuggestionWindow().recordTaskStarted(at: Date()) }
            guard !reduceMotion else {
                withAnimation(.easeOut(duration: 0.12)) { didStart(session) }
                return
            }
            withAnimation(.easeIn(duration: Self.leaveDuration)) { isLeaving = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.leaveDuration) { [didStart] in
                withAnimation(.easeInOut(duration: 0.3)) { didStart(session) }
            }
        } catch {
            // The task stays in the field.
            context.problem = error.localizedDescription
        }
    }
}

extension AgentTabInfo {
    /// For local review only. The model's tool results continue to use AgentAddress.reduced.
    var attachmentAddress: String? {
        guard let url, var address = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        address.user = nil
        address.password = nil
        return address.string
    }

    var attachmentLabel: String {
        attachmentLabel(address: url.map { AgentAddress.reduced($0).absoluteString })
    }

    /// Uses a reduced address when the title is empty or duplicates the address.
    private func attachmentLabel(address: String?) -> String {
        guard let address else { return title.isEmpty ? localized("Tab") : title }
        if title.isEmpty || title == url?.host || url.map({ AgentAddress.isOwnAddress(title, of: $0) }) == true { return address }
        return "\(title) · \(address)"
    }

    /// Use the full local address to distinguish matching labels. For identical choices, keep their order in the picker.
    static func attachmentLabels(for tabs: [Self]) -> [UUID: String] {
        var labels = [UUID: String]()
        for (label, group) in Dictionary(grouping: tabs, by: \.attachmentLabel) {
            let needsFullAddress = group.count > 1 && Set(group.compactMap(\.attachmentAddress)).count > 1
            let byAddress = Dictionary(grouping: group) { needsFullAddress ? $0.attachmentLabel(address: $0.attachmentAddress) : label }
            for (addressLabel, matches) in byAddress {
                for (index, tab) in matches.enumerated() {
                    labels[tab.id] = matches.count > 1 ? localized("Tab \(index + 1) · \(addressLabel)") : addressLabel
                }
            }
        }
        return labels
    }
}

/// A compact attachment label opens the complete local address for visual or keyboard review.
struct AgentAttachmentLabel: View {
    let tab: AgentTabInfo
    @State private var showsAddress = false

    var body: some View {
        Button { showsAddress = true } label: {
            Text(verbatim: tab.attachmentLabel).lineLimit(1).truncationMode(.middle)
        }
        .buttonStyle(.arch(.quiet, size: .small))
        .help(localized("Review tab address"))
        .accessibilityLabel(localized("Review tab: \(tab.attachmentLabel)"))
        .popover(isPresented: $showsAddress) {
            Text(verbatim: tab.attachmentAddress ?? tab.attachmentLabel)
                .textSelection(.enabled)
                .frame(maxWidth: 360, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
        }
    }
}

/// The attached tab, with a button that removes it.
struct AgentTabChip: View {
    let tab: AgentTabInfo
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "doc.text")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            // The page's title alone; the address shows on hover, so the chip never shows a cut path.
            Text(tab.title.isEmpty ? (tab.url?.host ?? localized("Tab")) : tab.title)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(tab.attachmentAddress ?? tab.title)
            // A small icon button, as a tab row's close button; it sets the chip's 22-point height.
            ArchIconButton(symbol: "xmark", label: localized("Don\u{2019}t Attach This Tab"), size: .small, action: remove)
        }
        .padding(.leading, 8)
        .frame(height: ArchButtonSize.small.height)
        .archChip()
    }
}

/// A suggestion-shaped row for the composer's one action when no model is connected: symbol, label, and the suggestions' padding and corner, filled while the pointer is over it.
private struct AgentSetupRow: View {
    let symbol: String
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 11))
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.callout)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .padding(.vertical, 7)
        }
        .buttonStyle(.archRow(.compact))
        .accessibilityLabel(title)
    }
}
