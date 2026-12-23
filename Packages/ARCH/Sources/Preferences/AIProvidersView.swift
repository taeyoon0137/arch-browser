// Settings ▸ AI ▸ Connections lists the saved connections, each with Move Up and Move Down while there are several and Edit…, then the ways to add one: Claude Code or Codex on a subscription, an API key, or a custom command-line tool.
// Its API-key sheet walks through the service, the key, and the models; Back and Continue only change the step, and the draft lives across them.
// This file also holds parts shared with the command-line tool sheets: the model editor, name and value rows, request limits, and the sheet's footer.
import AI
import AppKit
import Controls
import LocalAuthentication
import Browsing
import SwiftUI

/// Settings ▸ AI ▸ Connections: the saved connections, then the rows that add one.
struct AIConnectionsPage: View {
    @ObservedObject private var service = AIService.shared
    @ObservedObject private var settings = AIService.shared.settings
    @State private var editing: AIProviderSheet?

    var body: some View {
        AISettingsPage(title: localized("Connections")) {
            AIUnreadableNotice(settings: settings)
            if !settings.providers.isEmpty {
                SettingsGroup(localized("Saved Connections"), footer: localized("This shows what is saved, not whether the connection works now.")) {
                    // Every saved entry shows, also one that cannot be used yet or has no models.
                    ForEach(settings.providers) { provider in
                        LabeledContent {
                            HStack(spacing: 4) {
                                // The order is the one the model menus list, and the default model follows the first connection that has one.
                                if settings.providers.count > 1 {
                                    moveButton(provider, by: -1)
                                    moveButton(provider, by: 1)
                                }
                                Button(localized("Edit\u{2026}")) { editing = AIProviderSheet(provider) }
                                    .accessibilityLabel(localized("Edit \(provider.name)"))
                            }
                        } label: {
                            Text(provider.name)
                            Text(Self.detail(of: provider))
                        }
                        .settingsAnchor("ai.connections.saved.\(provider.id.rawValue)")
                    }
                }
            }
            SettingsGroup(localized("Add a Connection"), footer: localized("API keys stay in your Keychain.")) {
                addRow(localized("Connect Claude Code\u{2026}"), detail: localized("Use your Claude subscription."), anchor: "ai.connections.claudeCode") { addPreset(.claudeCode) }
                addRow(localized("Connect Codex\u{2026}"), detail: localized("Use your ChatGPT subscription."), anchor: "ai.connections.codex") { addPreset(.codex) }
                addRow(localized("Connect with an API Key\u{2026}"), detail: localized("Connect a compatible service or a server on this Mac."), anchor: "ai.connections.apiKey") {
                    editing = .http(AIProviderDraft())
                }
                addRow(localized("Add a Custom Command-Line Tool\u{2026}"), detail: localized("Configure another installed tool."), anchor: "ai.connections.custom") {
                    editing = .commandLine(AICommandLineDraft())
                }
                if let openTerminal = PreferencesWindowController.openTerminal {
                    addRow(localized("Open Terminal"), detail: localized("Install a command-line tool and sign in to it."), anchor: "ai.connections.terminal", action: openTerminal)
                }
            }
        }
        .sheet(item: $editing) { sheet in
            switch sheet {
            case .http(let draft): AIProviderEditor(draft: draft, service: service, settings: settings)
            case .commandLine(let draft): AICommandLineEditor(draft: draft, service: service, settings: settings)
            }
        }
    }

    /// Move Up or Move Down on a saved connection's row, disabled where the connection is already at that end of the list.
    private func moveButton(_ provider: AIProviderConfiguration, by offset: Int) -> some View {
        let isUp = offset < 0
        let index = settings.providers.firstIndex(where: { $0.id == provider.id })
        let isAtEnd = index == (isUp ? 0 : settings.providers.count - 1)
        return Button {
            settings.moveProvider(provider.id, by: offset)
        } label: {
            Image(systemName: isUp ? "chevron.up" : "chevron.down")
        }
        .buttonStyle(.arch(.icon(), size: .small))
        .disabled(isAtEnd)
        .help(isUp ? localized("Move Up") : localized("Move Down"))
        .accessibilityLabel(isUp ? localized("Move \(provider.name) Up") : localized("Move \(provider.name) Down"))
    }

    private func addRow(_ title: String, detail: String, anchor: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.archPlain)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .settingsAnchor(anchor)
    }

    /// A preset finds its tool in the login shell's PATH before the sheet opens; the sheet then reads its version and sign-in.
    private func addPreset(_ kind: AIAgentKind) {
        Task { editing = .commandLine(await AICommandLineDraft.preset(kind)) }
    }

    /// What the connection's row says under its name: what is saved, not whether it works, so the list runs no check.
    static func detail(of provider: AIProviderConfiguration) -> String {
        let models = modelCount(provider.models.count)
        switch provider.kind {
        case .http(let http):
            let key = http.hasKey ? localized("API Key Saved") : (http.baseURL.host ?? http.baseURL.absoluteString)
            return [key, models].joined(separator: " \u{00B7} ")
        case .commandLine(let tool) where tool.agent != nil:
            return [localized("Subscription"), models].joined(separator: " \u{00B7} ")
        case .commandLine(let tool):
            let data = tool.runsWithoutTools ? localized("May Receive Page Data") : localized("Text Only")
            return [localized("Command-Line Tool"), data, models].joined(separator: " \u{00B7} ")
        }
    }

    static func modelCount(_ count: Int) -> String {
        count == 1 ? localized("1 Model") : localized("\(count) Models")
    }
}

/// The connection being added or edited, in the sheet for its kind.
private enum AIProviderSheet: Identifiable {
    case http(AIProviderDraft)
    case commandLine(AICommandLineDraft)

    init(_ provider: AIProviderConfiguration) {
        var provider = provider
        // Earlier versions saved a rate of 0 or less, which has always run without a limit, so it opens as No Limit.
        if let perMinute = provider.limits.requestsPerMinute, perMinute <= 0 { provider.limits.requestsPerMinute = nil }
        switch provider.kind {
        case .http(let http): self = .http(AIProviderDraft(provider, http: http))
        case .commandLine(let tool): self = .commandLine(AICommandLineDraft(provider, tool: tool))
        }
    }

    var id: AIProviderID {
        switch self {
        case .http(let draft): return draft.id
        case .commandLine(let draft): return draft.id
        }
    }
}

extension AIWireFormat {
    var title: String {
        switch self {
        case .chatCompletions: return "Chat Completions"
        case .messages: return "Messages"
        }
    }
}

/// An HTTP provider being added or edited. Nothing reaches `ai.json` or the Keychain until the user saves.
struct AIProviderDraft: Identifiable {
    let id: AIProviderID
    let isNew: Bool
    var name: String
    var format: AIWireFormat
    var baseURL: String
    var headers: [AINameValue]
    /// Whether the Keychain holds a key for the provider now.
    let hasKey: Bool
    var newKey = ""
    var removesKey = false
    var models: [AIModelConfiguration]
    /// The saved models when the edit opened, so that saving keeps the models added meanwhile (`AISettingsStore.save(_:editedFrom:)`).
    var originalModels: [AIModelConfiguration] = []
    var limits: AIProviderLimits

    init() {
        id = AIProviderID()
        isNew = true
        name = localized("New Provider")
        format = .chatCompletions
        baseURL = ""
        headers = []
        hasKey = false
        models = []
        limits = .http
    }

    init(_ provider: AIProviderConfiguration, http: AIHTTPConfiguration) {
        id = provider.id
        isNew = false
        name = provider.name
        format = http.format
        baseURL = http.baseURL.absoluteString
        headers = AINameValue.rows(http.headers)
        hasKey = http.hasKey
        models = provider.models
        originalModels = provider.models
        limits = provider.limits
    }

    /// The typed key without the spaces and line breaks a copy can carry. Refresh Models sends it and saving stores it, so both use the same key.
    var enteredKey: String {
        newKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The base URL, if requests may go to it.
    var validBaseURL: URL? {
        URL(string: baseURL.trimmingCharacters(in: .whitespaces)).flatMap { AIHTTPConfiguration.isAllowedBaseURL($0) ? $0 : nil }
    }

    /// The configuration as it stands, with the key state the Keychain has before saving.
    var configuration: AIProviderConfiguration? {
        guard let url = validBaseURL else { return nil }
        let http = AIHTTPConfiguration(format: format, baseURL: url, headers: AINameValue.dictionary(headers), hasKey: hasKey)
        return AIProviderConfiguration(id: id, name: name.trimmingCharacters(in: .whitespaces), kind: .http(http), models: models, limits: limits)
    }
}

/// The API-key sheet: Service, API Key, then Models and Save. Replacing or removing a saved key, or sending it to a new address, asks for Touch ID or the login password first.
private struct AIProviderEditor: View {
    @State var draft: AIProviderDraft
    let service: AIService
    @ObservedObject var settings: AISettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var step = 0
    @State private var isReplacingKey = false
    @State private var refreshID: UUID?
    private var isRefreshing: Bool { refreshID != nil }
    /// What the last Refresh Models added, or why it failed, under the model list.
    @State private var refreshResult: String?
    @State private var refreshFailed = false
    /// Why the last save or removal failed, over the buttons.
    @State private var message: String?

    private static let steps = [localized("Service"), localized("API Key"), localized("Models and Save")]

    var body: some View {
        AIConnectionSheet(title: draft.isNew ? localized("Connect with an API Key") : localized("Edit \(draft.name.trimmingCharacters(in: .whitespaces))"),
                          steps: Self.steps, step: $step) {
            switch step {
            case 0: serviceStep
            case 1: keyStep
            default: modelsStep
            }
        } footer: {
            AIConnectionSheetFooter(name: draft.name, isNew: draft.isNew, step: $step, stepCount: Self.steps.count,
                                    canSave: draft.configuration?.hasValidLimits == true && !draft.name.trimmingCharacters(in: .whitespaces).isEmpty,
                                    failure: draft.configuration?.limitProblem ?? message,
                                    removalNote: localized("Its key is removed from the Keychain. Features that used its models use their remaining models."),
                                    remove: remove, save: save)
        }
        .onChange(of: draft.configuration?.kind) { invalidateRefresh() }
        .onChange(of: draft.enteredKey) { invalidateRefresh() }
        .onChange(of: draft.removesKey) { invalidateRefresh() }
        .onDisappear { invalidateRefresh() }
    }

    // MARK: Service

    @ViewBuilder private var serviceStep: some View {
        Section {
            TextField(localized("Name"), text: $draft.name)
            TextField(localized("Address"), text: $draft.baseURL, prompt: Text(verbatim: "https://api.example.com/v1"))
            if !draft.baseURL.isEmpty, draft.validBaseURL == nil {
                Text("Use an https address, or http for a server on this Mac.", bundle: .module).font(.callout).foregroundStyle(ArchColor.error)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker(localized("API Format"), selection: $draft.format) {
                ForEach(AIWireFormat.allCases, id: \.self) { Text($0.title) }
            }
            Text(draft.format == .chatCompletions
                 ? localized("Requests go to this address followed by /chat/completions. The key is sent as a bearer token.")
                 : localized("Requests go to this address followed by /messages. The key is sent in an x-api-key header."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if draft.format == .messages {
                Text("Add the version header your server requires in Request Headers.", bundle: .module)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        Section {
            AIFold(title: localized("Request Headers")) {
                AINameValueRows(rows: $draft.headers, addTitle: localized("Add Header"), removeTitle: localized("Remove Header"))
                formFootnote(localized("Headers are saved outside the Keychain. Put API keys in API Key and do not put secrets here."))
            }
        }
    }

    // MARK: Key

    @ViewBuilder private var keyStep: some View {
        Section {
            if draft.hasKey && !isReplacingKey {
                LabeledContent(localized("Key")) {
                    Text(draft.removesKey ? localized("Removed When You Save") : localized("Saved in the Keychain")).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    if draft.removesKey {
                        Button(localized("Keep Key")) { draft.removesKey = false }
                    } else {
                        Button(localized("Replace\u{2026}")) { isReplacingKey = true }
                        Button(localized("Remove Key")) { draft.removesKey = true }
                    }
                }
            } else {
                SecureField(localized("Key"), text: $draft.newKey, prompt: Text(draft.hasKey ? localized("New API key") : localized("API key")))
            }
        } header: {
            Text("API Key", bundle: .module)
        } footer: {
            formFootnote(localized("The key is entered once and never shown again. A server on this Mac may need no key."))
        }
    }

    // MARK: Models

    @ViewBuilder private var modelsStep: some View {
        Section {
            AIModelList(models: $draft.models, defaultCapabilities: draft.format.capabilities, offersDefaultModel: false)
            HStack {
                Spacer()
                Button(localized("Refresh Models")) { Task { await refreshModels() } }
                    .disabled(isRefreshing || draft.configuration == nil)
            }
            // The button keeps its width while it runs, so the row stays still.
            if isRefreshing {
                AIProgressRow(text: localized("Asking the provider for its models\u{2026}"))
            } else if let refreshResult {
                Text(refreshResult).font(.callout).foregroundStyle(refreshFailed ? ArchColor.error : ArchColor.secondaryLabel).textSelection(.enabled)
            }
        } header: {
            Text("Models", bundle: .module)
        } footer: {
            formFootnote(localized("Refresh Models asks the provider which models it offers and adds the new ones. It removes none."))
        }
        Section {
            AIFold(title: localized("Request Limits")) {
                AIProviderLimitsRows(limits: $draft.limits)
            }
        }
    }

    private func invalidateRefresh() {
        refreshID = nil
        refreshResult = nil
    }

    private func refreshModels() async {
        guard var configuration = draft.configuration else { return }
        let kind = configuration.kind
        let key = draft.enteredKey
        let removesKey = draft.removesKey
        if removesKey, case .http(var http) = configuration.kind {
            http.hasKey = false
            configuration.kind = .http(http)
        }
        let id = UUID()
        func isCurrent() -> Bool {
            refreshID == id && draft.configuration?.kind == kind && draft.enteredKey == key && draft.removesKey == removesKey
        }
        refreshID = id
        refreshResult = nil
        refreshFailed = false
        defer { if refreshID == id { refreshID = nil } }
        do {
            let names = try await service.listModels(of: configuration, key: key)
            guard isCurrent() else { return }
            var seen = Set<String>()
            let offered = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0).inserted }
            let known = Set(draft.models.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) })
            let added = offered.filter { !known.contains($0) }
            draft.models += added.map { AIModelConfiguration(name: $0) }
            refreshResult = added.isEmpty ? localized("No new models.") : localized("Added \(added.count) of \(offered.count) models.")
        } catch {
            guard isCurrent() else { return }
            refreshResult = settings.message(for: error)
            refreshFailed = true
        }
    }

    // MARK: Saving

    private func save() async {
        guard let configuration = draft.configuration, configuration.hasValidLimits else { return }
        let key = draft.enteredKey
        let removesKey = draft.removesKey
        if draft.hasKey && (removesKey || !key.isEmpty) {
            guard await Self.authorize(localized("change the API key for \(configuration.name)")) else {
                message = localized("The key was not changed.")
                return
            }
        } else if draft.hasKey, let saved = settings.providers.first(where: { $0.id == configuration.id }), !saved.keepsItsKey(in: configuration) {
            // The saved key would go to the new base URL from now on, which asks as much as replacing the key does.
            guard await Self.authorize(localized("send the API key for \(configuration.name) to a new base URL")) else {
                message = localized("The connection was not changed.")
                return
            }
        }
        do {
            try await settings.save(configuration, editedFrom: draft.originalModels, key: key.isEmpty && !removesKey ? nil : key)
            dismiss()
        } catch {
            message = settings.message(for: error)
        }
    }

    private func remove() async {
        if draft.hasKey, !(await Self.authorize(localized("remove the API key for \(draft.name.trimmingCharacters(in: .whitespaces))"))) {
            message = localized("The connection was not removed.")
            return
        }
        do {
            try await settings.removeProvider(draft.id)
            dismiss()
        } catch {
            message = settings.message(for: error)
        }
    }

    /// Touch ID or the login password through LocalAuthentication.
    private static func authorize(_ reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}

// MARK: - Shared sheet parts

/// A connection sheet: its title and, for a sheet in steps, where it is, fixed above a scrolling form, with the footer fixed below. Ordinary editors are 640 points wide and as tall as their content allows.
struct AIConnectionSheet<Content: View, Footer: View>: View {
    let title: String
    /// The steps' names; empty for a sheet of one page.
    var steps: [String] = []
    var step: Binding<Int>?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let step, !steps.isEmpty {
                    HStack(spacing: 16) {
                        ForEach(steps.indices, id: \.self) { index in
                            Text(localized("\(index + 1). \(steps[index])"))
                                .font(.callout)
                                .fontWeight(index == step.wrappedValue ? .semibold : .regular)
                                .foregroundStyle(index == step.wrappedValue ? .primary : .secondary)
                                .accessibilityAddTraits(index == step.wrappedValue ? .isSelected : [])
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(localized("Step \(step.wrappedValue + 1) of \(steps.count): \(steps[step.wrappedValue])"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding([.horizontal, .top], 20)
            .padding(.bottom, 4)
            Form {
                content()
            }
            .settingsForm()
            ArchDivider()
            footer()
        }
        .frame(width: 640)
        .frame(minHeight: 280, idealHeight: 560, maxHeight: Self.maximumHeight)
    }

    /// The usable height of the screen that shows Settings, less room above and below the sheet.
    private static var maximumHeight: CGFloat {
        ((NSApp.keyWindow?.screen ?? NSScreen.main)?.visibleFrame.height ?? 800) - 48
    }
}

/// A fold whose title names what it holds, such as Request Limits. It starts folded unless `isInitiallyOpen`.
struct AIFold<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @State private var isOpen: Bool

    init(title: String, isInitiallyOpen: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
        _isOpen = State(initialValue: isInitiallyOpen)
    }

    var body: some View {
        DisclosureGroup(title, isExpanded: $isOpen) {
            content()
        }
    }
}

/// A connection's models, each with its limits, prices, and capability overrides, a field that adds one by name, and for a command-line tool, Add Default Model while its default model is missing.
struct AIModelList: View {
    @Binding var models: [AIModelConfiguration]
    /// The capabilities of the provider's kind, which a model has unless it overrides them.
    let defaultCapabilities: Set<AIModelCapability>
    /// Whether the connection can use the tool's own default model, as a command-line tool can.
    let offersDefaultModel: Bool
    @State private var newModel = ""

    var body: some View {
        ForEach(models.map(\.name), id: \.self) { name in
            AIModelRow(model: binding(name), defaultCapabilities: defaultCapabilities) {
                models.removeAll { $0.name == name }
            }
        }
        HStack {
            TextField(localized("Model Name"), text: $newModel, prompt: Text("Model Name", bundle: .module))
                .labelsHidden()
                .accessibilityLabel(localized("Model Name"))
                .onSubmit(add)
            Button(localized("Add Model"), action: add)
                .disabled(trimmedNewModel.isEmpty || models.contains { $0.name == trimmedNewModel })
            if offersDefaultModel, !models.contains(where: { $0.name.isEmpty }) {
                Button(localized("Add Default Model")) { models.insert(AIModelConfiguration(name: ""), at: 0) }
            }
        }
    }

    private var trimmedNewModel: String { newModel.trimmingCharacters(in: .whitespaces) }

    private func binding(_ name: String) -> Binding<AIModelConfiguration> {
        Binding(
            get: { models.first(where: { $0.name == name }) ?? AIModelConfiguration(name: name) },
            set: { model in
                guard let index = models.firstIndex(where: { $0.name == name }) else { return }
                models[index] = model
            })
    }

    private func add() {
        let name = trimmedNewModel
        guard !name.isEmpty else { return }
        if !models.contains(where: { $0.name == name }) { models.append(AIModelConfiguration(name: name)) }
        newModel = ""
    }
}

/// A name and a value the user enters, such as a header or an environment variable.
struct AINameValue: Identifiable {
    let id = UUID()
    var name: String
    var value: String

    /// Rows for stored values, sorted by name.
    static func rows(_ values: [String: String]) -> [AINameValue] {
        values.sorted { $0.key < $1.key }.map { AINameValue(name: $0.key, value: $0.value) }
    }

    /// The rows that have a name; a later row with the same name wins.
    static func dictionary(_ rows: [AINameValue]) -> [String: String] {
        Dictionary(rows.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }.map { ($0.name.trimmingCharacters(in: .whitespaces), $0.value) },
                   uniquingKeysWith: { _, last in last })
    }
}

/// Rows of names and values, each with a button that removes it, and a button that adds a row.
struct AINameValueRows: View {
    @Binding var rows: [AINameValue]
    let addTitle: String
    /// The action of each row's minus button, such as "Remove Header", which its label names with the row's name.
    let removeTitle: String

    var body: some View {
        ForEach(rows) { row in
            HStack {
                TextField(localized("Name"), text: rowBinding($rows, id: row.id, field: \.name), prompt: Text("Name", bundle: .module))
                    .labelsHidden()
                    .accessibilityLabel(localized("Name"))
                TextField(localized("Value"), text: rowBinding($rows, id: row.id, field: \.value), prompt: Text("Value", bundle: .module))
                    .labelsHidden()
                    .accessibilityLabel(localized("Value"))
                Button {
                    rows.removeAll { $0.id == row.id }
                } label: {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.arch(.icon(), size: .small))
                .help(removeTitle)
                .accessibilityLabel(row.name.isEmpty ? removeTitle : localized("\(removeTitle) \(row.name)"))
            }
        }
        HStack {
            Spacer()
            Button(addTitle) { rows.append(AINameValue(name: "", value: "")) }
        }
    }
}

/// One field of the row with `id`, looked up on every read and write so that removing a row never reads a stale index.
func rowBinding<Row: Identifiable>(_ rows: Binding<[Row]>, id: Row.ID, field: WritableKeyPath<Row, String>) -> Binding<String> {
    Binding(
        get: { rows.wrappedValue.first(where: { $0.id == id })?[keyPath: field] ?? "" },
        set: { value in
            guard let index = rows.wrappedValue.firstIndex(where: { $0.id == id }) else { return }
            rows.wrappedValue[index][keyPath: field] = value
        })
}

extension AIProviderConfiguration {
    var hasValidLimits: Bool { limitProblem == nil }

    /// Why the limits cannot be saved, with the fold that holds the field, since it may be closed.
    var limitProblem: String? {
        if let perMinute = limits.requestsPerMinute, perMinute <= 0 {
            return localized("In Request Limits, enter 1 or more for Requests per Minute, or leave it empty for no limit.")
        }
        guard let model = models.first(where: { $0.inputCharacterLimit <= 0 }) else { return nil }
        let title = model.name.isEmpty ? localized("Default Model") : model.name
        return localized("In Model Limits and Pricing for \(title), enter 1 or more for Input Limit (Characters).")
    }
}

/// A connection's concurrent request and per-minute limits, inside Request Limits.
struct AIProviderLimitsRows: View {
    @Binding var limits: AIProviderLimits

    var body: some View {
        Stepper(localized("Concurrent Requests: \(limits.concurrentRequests)"), value: $limits.concurrentRequests, in: 1...16)
        TextField(localized("Requests per Minute"), value: $limits.requestsPerMinute, format: .number, prompt: Text("No Limit", bundle: .module))
    }
}

/// A spinner with what is under way, in the row where its result shows next, so that the button that started it keeps its title and width.
struct AIProgressRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// The bar under a connection sheet: why a limit keeps Save off or why the last save or removal failed, in red over the buttons, then Remove Connection… for a saved connection, which asks first, Back, Cancel, Continue, and Add Connection or Save Connection.
/// A new connection's sheet in steps offers Add Connection on its last step and Continue before it; a saved connection's offers Save Connection on every step.
struct AIConnectionSheetFooter: View {
    let name: String
    let isNew: Bool
    var step: Binding<Int>?
    var stepCount = 1
    let canSave: Bool
    /// Why a limit keeps Save off, or why the last save or removal failed.
    let failure: String?
    /// What removing the connection changes, under the confirmation's title.
    let removalNote: String
    let remove: () async -> Void
    let save: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsRemoval = false

    var body: some View {
        let current = step?.wrappedValue ?? 0
        let isLast = current >= stepCount - 1
        VStack(alignment: .leading, spacing: 12) {
            if let failure {
                Text(failure)
                    .foregroundStyle(ArchColor.error)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if !isNew {
                    Button(localized("Remove Connection\u{2026}"), role: .destructive) { confirmsRemoval = true }
                        .buttonStyle(.arch(.destructive))
                }
                Spacer()
                if let step, current > 0 {
                    Button(localized("Back")) { step.wrappedValue -= 1 }
                }
                Button(localized("Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if let step, !isLast {
                    // Continue is not the default button, so Return in a step's field does the field's own action, such as Find.
                    Button(localized("Continue")) { step.wrappedValue += 1 }
                }
                if !isNew || isLast {
                    Button(isNew ? localized("Add Connection") : localized("Save Connection")) { Task { await save() } }
                        .buttonStyle(.arch(.prominent))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canSave)
                }
            }
            .settingsSheetButtons()
        }
        .padding(20)
        .windowCard(isPresented: $confirmsRemoval, card: {
            .confirm(title: localized("Remove \u{201C}\(name.trimmingCharacters(in: .whitespaces))\u{201D}?"), message: removalNote,
                     action: localized("Remove"), isDestructive: true, symbol: "trash")
        }) { answer in
            if answer?.isAction == true { Task { await remove() } }
        }
    }
}

/// One model: its name with Remove Model, and its input limit, optional price, and capability overrides under Model Limits and Pricing. A command-line tool's model without a name is the tool's own default model.
private struct AIModelRow: View {
    @Binding var model: AIModelConfiguration
    let defaultCapabilities: Set<AIModelCapability>
    let remove: () -> Void

    var body: some View {
        let title = model.name.isEmpty ? localized("Default Model") : model.name
        HStack {
            Text(title)
            Spacer()
            Button(localized("Remove Model"), role: .destructive, action: remove)
                .accessibilityLabel(localized("Remove Model \(title)"))
        }
        AIFold(title: localized("Model Limits and Pricing")) {
            TextField(localized("Input Limit (Characters)"), value: $model.inputCharacterLimit, format: .number)
            Toggle(localized("Specify Token Prices"), isOn: Binding(
                get: { model.price != nil },
                set: { model.price = $0 ? AIPrice(currency: AIService.shared.settings.pricingCurrency, inputPerMillion: 0, outputPerMillion: 0) : nil }))
            if model.price != nil {
                TextField(localized("Currency"), text: Binding(get: { model.price?.currency ?? "" }, set: { model.price?.currency = $0.uppercased() }))
                TextField(localized("Input per Million Tokens"), value: priceBinding(\.inputPerMillion, fallback: 0), format: .number)
                TextField(localized("Output per Million Tokens"), value: priceBinding(\.outputPerMillion, fallback: 0), format: .number)
                TextField(localized("Cached Input per Million Tokens"), value: priceBinding(\.cachedInputPerMillion, fallback: nil), format: .number,
                          prompt: Text("Same as Input", bundle: .module))
            }
            Toggle(localized("Use Provider Capabilities"), isOn: Binding(
                get: { model.capabilities == nil },
                set: { model.capabilities = $0 ? nil : defaultCapabilities }))
            if let capabilities = model.capabilities {
                ForEach(AIModelCapability.overridable, id: \.self) { capability in
                    Toggle(capability.title, isOn: Binding(
                        get: { capabilities.contains(capability) },
                        set: { isOn in
                            if isOn { model.capabilities?.insert(capability) } else { model.capabilities?.remove(capability) }
                        }))
                }
            }
        }
        .accessibilityLabel(localized("Model Limits and Pricing for \(title)"))
    }

    private func priceBinding<Value>(_ field: WritableKeyPath<AIPrice, Value>, fallback: Value) -> Binding<Value> {
        Binding(
            get: { model.price?[keyPath: field] ?? fallback },
            set: { model.price?[keyPath: field] = $0 })
    }
}

extension AIModelCapability {
    var title: String {
        switch self {
        case .tools: return localized("Tool Calls")
        case .jsonOutput: return localized("JSON Replies")
        case .images: return localized("Images")
        case .files: return localized("PDF Files")
        case .agent: return localized("Agent Sessions")
        }
    }
}
