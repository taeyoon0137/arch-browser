// The composer starts an in-app session (docs/agents.md, Starting a session; Model choice and fallbacks).
// It holds the task and the selected tab as a removable chip unless the site is excluded. It shows the Persona / Space and Use the Agents Persona choice.
// The mode starts from Settings. The model menu starts with the `agent` route's first model; an effort menu appears when the tool supports it.
// Without a usable model, it explains how to connect an API-key model, Claude Code, or Codex.
// A task starting with `/` is refused and left in the field when a Claude Code session loads Arch's skills.
import AgentControl
import AI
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

    public init(formatReply: @escaping (String) -> AttributedString, openLink: @escaping (URL) -> Void, showTab: @escaping (UUID) -> Void,
                openAISettings: @escaping () -> Void, signIn: @escaping (AIProviderID) -> Void,
                openModelSettings: ((AgentModelSettingsPage) -> Void)? = nil, showReadTab: ((UUID) -> Void)? = nil, newTask: (() -> Void)? = nil,
                toggleConversations: (() -> Void)? = nil) {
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
    @Published var attachesTab = true
    @Published var sharesExcerpt = false
    @Published var usesAgentsPersona = false
    @Published var mode: AgentAccessLevel?
    @Published var tabRange: AgentTabRange?
    @Published var model: AIModelRef?
    @Published var effort: String?
    @Published public var problem: String?

    public nonisolated static func == (lhs: AgentComposerContext, rhs: AgentComposerContext) -> Bool { lhs === rhs }

    public init(personaID: UUID, spaceID: UUID, place: String, tab: AgentTabInfo?, text: String = "", problem: String? = nil, privateSessionID: UUID? = nil) {
        self.personaID = personaID
        self.spaceID = spaceID
        self.privateSessionID = privateSessionID
        self.place = place
        self.tab = tab
        self.text = text
        self.problem = problem
    }

    /// The selected tab when it has a document the user can share with this session.
    public func attachableTab(allowsAI: (URL) -> Bool) -> AgentTabInfo? {
        guard let tab, tab.canShareWithAgent(allowsAI: allowsAI) else { return nil }
        return tab
    }

    /// A session that starts here at once with `task`, without the composer's choices, as the palette's Ask Agent starts one: the attachable tab, `mode`, and the `agent` route's model.
    public func sessionStart(task: String, mode: AgentAccessLevel, allowsAI: (URL) -> Bool) -> AgentService.SessionStart {
        let tab = attachableTab(allowsAI: allowsAI)
        var start = AgentService.SessionStart(task: task, personaID: personaID, spaceID: spaceID, attachedTabIDs: tab.map { [$0.id] } ?? [],
                                              mode: mode, model: nil, effort: nil)
        start.reviewedDocument = tab
        start.privateSessionID = privateSessionID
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
    @FocusState private var isTaskFocused: Bool
    @State private var loadedEffort: (source: EffortSource, levels: [String])?
    /// The suggested tasks above the field, and the one the arrow keys picked.
    @State private var suggestions: [String]
    @State private var pickedSuggestion: Int?

    public init(service: AgentService, context: AgentComposerContext, actions: AgentPanelActions, permissionNote: String? = nil, didStart: @escaping (AgentSession) -> Void) {
        self.service = service
        self.context = context
        self.actions = actions
        self.permissionNote = permissionNote
        self.didStart = didStart
        let tab = context.attachesTab && !context.usesAgentsPersona ? context.attachableTab(allowsAI: AIService.shared.settings.allowsAI(on:)) : nil
        _suggestions = State(initialValue: AgentTaskSuggestions.immediate(for: tab))
    }

    private var selectedPermissionNote: String? { context.usesAgentsPersona ? nil : permissionNote }

    private var models: [AIModelRef] { service.agentModels() }

    private var attachableTab: AgentTabInfo? {
        context.attachableTab(allowsAI: settings.allowsAI(on:))
    }

    public var body: some View {
        VStack(spacing: 0) {
            // The empty conversation, with a short prompt in its middle, as a session's transcript starts; without a model, how to connect one.
            VStack(spacing: 6) {
                Spacer(minLength: 0)
                if models.isEmpty {
                    modelSetup
                } else {
                    Text(localized("What should the agent do?"))
                        .font(.title3.weight(.semibold))
                    Text(service.place(of: context))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 16)
            if !models.isEmpty, context.text.isEmpty, !suggestions.isEmpty {
                suggestionList
            }
            inputBox
        }
        .task(id: effortSource) { await loadEffortLevels() }
        .task(id: settings.agentModelSources) {
            await AIService.shared.refreshAgentModels()
            guard !Task.isCancelled else { return }
            await loadEffortLevels()
        }
        .task(id: suggestionSource) { await loadSuggestions() }
    }

    /// The task field in the same rounded box as a session's message field: the attached tab on top, the field, and a row with the mode, the model, more options, and Start.
    private var inputBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = context.problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if selectedModel == nil {
                Text(localized("The selected model is no longer available. Choose another model in Options to continue."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning = codexInstructionsWarning {
                Text(warning)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                attachment
                TextField(localized("Describe the task"), text: $context.text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .lineLimit(1...8)
                    .focused($isTaskFocused)
                    .onAppear { isTaskFocused = true }
                    .onSubmit(start)
                    // While the field is empty, the arrow keys pick a suggestion, Return starts it, and Escape lets it go.
                    .onKeyPress(.downArrow) { moveSuggestion(by: 1) }
                    .onKeyPress(.upArrow) { moveSuggestion(by: -1) }
                    .onKeyPress(.return) {
                        guard context.text.isEmpty, let picked = pickedSuggestion, suggestions.indices.contains(picked) else { return .ignored }
                        startSuggestion(picked)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        guard pickedSuggestion != nil else { return .ignored }
                        pickedSuggestion = nil
                        return .handled
                    }
                HStack(spacing: 12) {
                    AgentAttachButton(draft: $context.text)
                    modeMenu
                    modelMenu
                    // A private window's task runs in its private session, where the Agents Persona has no place.
                    if context.privateSessionID == nil { moreMenu }
                    Spacer(minLength: 0)
                    AgentRoundButton(symbol: "arrow.up",
                                     isEnabled: selectedModel != nil && !context.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                     action: start)
                        .keyboardShortcut(.defaultAction)
                        .help(localized("Start"))
                        .accessibilityLabel(localized("Start"))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color(nsColor: .quaternarySystemFill)))
            .modifier(AgentDropTarget(draft: $context.text))
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    // MARK: Suggestions

    /// What the suggestions depend on: the attached page and the chosen model.
    private var suggestionSource: String {
        let tab = context.attachesTab && !context.usesAgentsPersona ? attachableTab?.url?.absoluteString ?? "" : ""
        return tab + "|" + (selectedModel.map { "\($0.provider.rawValue)/\($0.model)" } ?? "")
    }

    /// Shows the suggestions for the moment at once, then the model's for the attached page when they come, unless the user already picked one.
    private func loadSuggestions() async {
        let tab = context.attachesTab && !context.usesAgentsPersona ? attachableTab : nil
        suggestions = AgentTaskSuggestions.immediate(for: tab)
        pickedSuggestion = nil
        guard let model = selectedModel, let written = await service.suggestTasks(for: tab, model: model), !Task.isCancelled, pickedSuggestion == nil else { return }
        suggestions = written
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
                        Image(systemName: "sparkle")
                            .font(.system(size: 11))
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(pickedSuggestion == index ? Color(nsColor: .quaternarySystemFill) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.option, .command])
                .disabled(selectedModel == nil)
                .accessibilityLabel(task)
                .accessibilityHint(localized("Starts this task"))
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }

    /// The reviewed tab as a chip that x removes, or a small way to attach it again; the reader excerpt's choice sits beside it.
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
        } else if !context.usesAgentsPersona, let tab = attachableTab, service.canReattach(tab, in: context.personaID) {
            Button {
                guard service.canReattach(tab, in: context.personaID) else {
                    context.problem = localized("The reviewed page changed or is no longer available.")
                    return
                }
                context.attachesTab = true
            } label: {
                Label(tab.title.isEmpty ? localized("Attach Tab") : tab.title, systemImage: "plus")
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(localized("Reattach Reviewed Tab"))
        }
    }

    /// The mode as quiet secondary text; its help names where the task runs and what that place permits.
    private var modeMenu: some View {
        Menu {
            // An inline picker, as the model menu has, since a button's checkmark image does not show in a macOS menu.
            Picker(localized("Mode"), selection: Binding(get: { chosenMode }, set: { context.mode = $0 })) {
                ForEach(AgentAccessLevel.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            // Checked while the chosen mode is the one every new session starts in; checking it makes it so, as Settings ▸ AI ▸ Agents does.
            Toggle(localized("Always Run in This Mode"), isOn: Binding(get: { service.newSessionMode == chosenMode }, set: { if $0 { service.setNewSessionMode(chosenMode) } }))
                .disabled(!service.canChangeSettings)
            // A private window's session reaches that window's tabs whatever its range, so its composer offers none.
            if context.privateSessionID == nil {
                Divider()
                // The user's tabs the agent reaches: in Always Allow it acts in all of them, in the other modes it acts in one the user shares for acting.
                Picker(localized("Tabs"), selection: Binding(get: { chosenTabRange }, set: { context.tabRange = $0 })) {
                    ForEach(AgentTabRange.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
                }
                .pickerStyle(.inline)
                Toggle(localized("Always Use This Range"), isOn: Binding(get: { service.settings.newSessionTabRange == chosenTabRange }, set: { if $0 { service.setNewSessionTabRange(chosenTabRange) } }))
                    .disabled(!service.canChangeSettings)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "shield")
                Text(chosenMode.localizedTitle)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help([service.place(of: context), selectedPermissionNote].compactMap { $0 }.joined(separator: "\n"))
    }

    private var modelMenu: some View {
        Menu {
            Picker(localized("Model"), selection: Binding(get: { selectedModel }, set: { context.model = $0; context.effort = nil })) {
                ForEach(models, id: \.self) { model in Text(settings.title(of: model)).tag(Optional(model)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if !effortLevels.isEmpty {
                Divider()
                Picker(localized("Effort"), selection: $context.effort) {
                    Text("Tool\u{2019}s default", bundle: .module).tag(String?.none)
                    ForEach(effortLevels, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Text(modelLabel)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(localized("Model"))
    }

    /// The chosen model, or the provider's name for the tool's default, then the chosen effort, such as "opus · high", which fits beside the mode; the menu lists each model in full.
    private var modelLabel: String {
        guard let model = selectedModel else { return localized("Choose a model…") }
        var parts = [model.model.isEmpty ? settings.providers.first { $0.id == model.provider }?.name ?? settings.title(of: model) : model.model]
        if let effort = context.effort, effortLevels.contains(effort) { parts.append(effort) }
        return parts.joined(separator: " \u{00B7} ")
    }

    /// The Agents Persona, which a task rarely changes.
    private var moreMenu: some View {
        Menu {
            Toggle(localized("Use the Agents Persona"), isOn: $context.usesAgentsPersona)
        } label: {
            Image(systemName: "ellipsis")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(localized("Options"))
    }

    private var modelSetup: some View {
        let isEnabled = settings.route(for: .agent).isEnabled
        return VStack(alignment: .leading, spacing: 8) {
            Text(isEnabled ? localized("Connect an agent model in Settings ▸ AI") : localized("Agent Tasks is turned off"))
                .font(.system(size: AgentPanelMetrics.bodySize, weight: .medium))
            Text(isEnabled ? localized("Choose an API-key model with tool calling, or sign in to Claude Code or Codex in Arch’s terminal.") : localized("Turn on Agent Tasks in Settings ▸ AI ▸ Features to continue."))
                .font(.system(size: AgentPanelMetrics.supportingSize))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(isEnabled ? localized("Open Providers") : localized("Open Features")) {
                actions.openModelSettings(isEnabled ? .providers : .features)
            }
            .controlSize(.small)
        }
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

    private var effortSource: EffortSource? { EffortSource(selectedModel, providers: settings.providers) }

    private var effortLevels: [String] {
        guard let loadedEffort, loadedEffort.source == effortSource else { return [] }
        return loadedEffort.levels
    }

    /// Loads effort choices for the selected command-line model and clears a stale choice.
    private func loadEffortLevels() async {
        guard let source = effortSource else {
            loadedEffort = nil
            context.effort = nil
            return
        }
        let levels = await AIService.shared.agentEffortLevels(for: source.model)
        guard !Task.isCancelled, source == effortSource else { return }
        loadedEffort = (source, levels)
        if let effort = context.effort, !levels.contains(effort) { context.effort = nil }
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
    private func start() {
        let task = context.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !task.isEmpty, selectedModel != nil else { return }
        let attached = context.attachesTab && !context.usesAgentsPersona ? attachableTab.map { [$0.id] } ?? [] : []
        var start = AgentService.SessionStart(task: task, personaID: context.personaID, spaceID: context.spaceID, attachedTabIDs: attached,
                                              mode: chosenMode, model: context.model, effort: context.effort.flatMap { effortLevels.contains($0) ? $0 : nil },
                                              usesAgentsPersona: context.usesAgentsPersona)
        start.tabRange = chosenTabRange
        start.privateSessionID = context.privateSessionID
        if !attached.isEmpty { start.reviewedDocument = attachableTab }
        if context.sharesExcerpt, let excerpt = context.readerExcerpt, attached.contains(excerpt.tabID) { start.readerExcerpt = excerpt }
        do {
            let session = try service.startSession(start)
            context.problem = nil
            didStart(session)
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
        .buttonStyle(.plain)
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
            Button(action: remove) {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(localized("Don\u{2019}t Attach This Tab"))
            .accessibilityLabel(localized("Don\u{2019}t Attach This Tab"))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color(nsColor: .quaternarySystemFill)))
    }
}
