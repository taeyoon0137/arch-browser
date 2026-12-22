// Settings ▸ AI ▸ Connections uses this sheet to add or edit a command-line tool.
// For Claude Code and Codex, Arch builds the arguments and reads the output; the sheet walks through Find the Tool, Sign In, and Models and Save (`docs/agents.md`, Connecting a subscription). Back and Continue only change the step, and the draft lives across them.
// A custom tool shows its tool, arguments, models, connection test, and page data, with its environment, response format, and request limits folded.
import AI
import AppKit
import Controls
import SwiftUI

/// A command-line tool being added or edited. Nothing reaches `ai.json` until the user saves.
struct AICommandLineDraft: Identifiable {
    /// One argument of the tool's command line, with an identity for the editor's list.
    struct Argument: Identifiable {
        let id = UUID()
        var value: String
    }

    /// How the tool prints its answer: plain text, or JSON lines that the editor's paths read.
    enum OutputFormat {
        case text
        case jsonLines
    }

    let id: AIProviderID
    let isNew: Bool
    var name: String
    /// A path, or a name that Find looks up in the login shell's PATH.
    var executable: String
    var arguments: [Argument]
    var environment: [AINameValue]
    var outputFormat: OutputFormat
    /// Kept while plain text is chosen, so switching back to JSON lines restores them.
    var paths: AIJSONLinePaths
    var runsWithoutTools: Bool
    /// Set for the Claude Code and Codex presets, whose arguments, output, and tools Arch decides.
    var agent: AIAgentKind?
    var models: [AIModelConfiguration]
    /// The saved models when the edit opened, so that saving keeps the models that discovery added meanwhile (`AISettingsStore.save(_:editedFrom:)`).
    var originalModels: [AIModelConfiguration] = []
    var limits: AIProviderLimits

    /// A new tool starts with the tool's own default model.
    init() {
        id = AIProviderID()
        isNew = true
        name = localized("New Tool")
        executable = ""
        arguments = []
        environment = []
        outputFormat = .text
        paths = AIJSONLinePaths()
        runsWithoutTools = false
        models = [AIModelConfiguration(name: "")]
        limits = .commandLine
    }

    init(_ provider: AIProviderConfiguration, tool: AICommandLineConfiguration) {
        id = provider.id
        isNew = false
        name = provider.name
        executable = tool.executable.path
        arguments = tool.arguments.map { Argument(value: $0) }
        environment = AINameValue.rows(tool.environment)
        switch tool.output {
        case .text:
            outputFormat = .text
            paths = AIJSONLinePaths()
        case .jsonLines(let jsonPaths):
            outputFormat = .jsonLines
            paths = jsonPaths
        }
        runsWithoutTools = tool.runsWithoutTools
        agent = tool.agent
        models = provider.models
        originalModels = provider.models
        limits = provider.limits
    }

    /// A Claude Code or Codex preset with the tool found in the login shell's PATH, its default model, and two concurrent requests. Without a match, the executable holds the tool's name for Find.
    static func preset(_ kind: AIAgentKind) async -> AICommandLineDraft {
        var draft = AICommandLineDraft()
        draft.name = kind.title
        draft.agent = kind
        draft.executable = await kind.locateExecutable()?.path ?? kind.executableName
        draft.limits = .agentPreset
        return draft
    }

    /// The executable, if it is an absolute path to a file this user may run.
    var executableURL: URL? {
        let path = (executable.trimmingCharacters(in: .whitespaces) as NSString).expandingTildeInPath
        guard path.hasPrefix("/") else { return nil }
        let url = URL(fileURLWithPath: path)
        return AICommandLineConfiguration.isExecutable(at: url) ? url : nil
    }

    var configuration: AIProviderConfiguration? {
        guard let executableURL, !name.trimmingCharacters(in: .whitespaces).isEmpty, !models.isEmpty else { return nil }
        if let agent {
            let tool = AICommandLineConfiguration(executable: executableURL, environment: AINameValue.dictionary(environment), agent: agent)
            return AIProviderConfiguration(id: id, name: name.trimmingCharacters(in: .whitespaces), kind: .commandLine(tool), models: models, limits: limits)
        }
        let tool = AICommandLineConfiguration(executable: executableURL,
                                              arguments: arguments.map(\.value).filter { !$0.isEmpty },
                                              environment: AINameValue.dictionary(environment),
                                              output: outputFormat == .text ? .text : .jsonLines(paths),
                                              runsWithoutTools: runsWithoutTools)
        return AIProviderConfiguration(id: id, name: name.trimmingCharacters(in: .whitespaces), kind: .commandLine(tool), models: models, limits: limits)
    }
}

/// The sheet that adds or edits a command-line connection in Settings ▸ AI ▸ Connections, and saves the draft to `ai.json`.
struct AICommandLineEditor: View {
    @State var draft: AICommandLineDraft
    let service: AIService
    @ObservedObject var settings: AISettingsStore
    @Environment(\.dismiss) private var dismiss
    /// The preset sheet's step: Find the Tool, Sign In, then Models and Save.
    @State private var step = 0
    @State private var isLocating = false
    /// Why the last Find did not find the tool, under the executable field until the field changes.
    @State private var locateFailure: String?
    /// Why the last removal failed, over the buttons.
    @State private var message: String?
    @State private var checkTask: Task<Void, Never>?
    @State private var checkResult: String?
    @State private var checkFailed = false
    @State private var status: AIAgentToolStatus?
    @State private var statusError: String?
    @State private var statusID = UUID()
    /// The tool the status was last read for.
    @State private var statusSource: AICommandLineConfiguration?

    private var statusTool: AICommandLineConfiguration? {
        guard let agent = draft.agent, let executable = draft.executableURL else { return nil }
        return AICommandLineConfiguration(executable: executable, environment: AINameValue.dictionary(draft.environment), agent: agent)
    }

    private static let presetSteps = [localized("Find the Tool"), localized("Sign In"), localized("Models and Save")]

    var body: some View {
        Group {
            if let agent = draft.agent {
                AIConnectionSheet(title: draft.isNew ? localized("Connect \(agent.title)") : localized("Edit \(draft.name.trimmingCharacters(in: .whitespaces))"),
                                  steps: Self.presetSteps, step: $step) {
                    switch step {
                    case 0: findStep(agent)
                    case 1: signInStep(agent)
                    default: presetModelsStep(agent)
                    }
                } footer: {
                    footer(step: $step, stepCount: Self.presetSteps.count)
                }
                // The status is read when the sheet opens and when the executable changes, on any step. A changed environment is read once its step closes, so that a half-typed value never runs the tool.
                .task(id: draft.executableURL) { await loadStatus() }
                .onChange(of: step) {
                    if statusTool != statusSource { Task { await loadStatus() } }
                }
            } else {
                AIConnectionSheet(title: draft.isNew ? localized("Add Custom Command-Line Tool") : localized("Edit Custom Command-Line Tool")) {
                    customGroups
                } footer: {
                    footer(step: nil, stepCount: 1)
                }
            }
        }
        .onChange(of: draft.configuration) {
            checkTask?.cancel()
            checkResult = nil
        }
        .onDisappear {
            checkTask?.cancel()
            statusID = UUID()
        }
    }

    private func footer(step: Binding<Int>?, stepCount: Int) -> AIConnectionSheetFooter {
        AIConnectionSheetFooter(name: draft.name, isNew: draft.isNew, step: step, stepCount: stepCount, canSave: draft.configuration?.hasValidLimits == true,
                                failure: draft.configuration?.limitProblem ?? message,
                                removalNote: localized("Features that used its models use their remaining models. The tool and its sign-in stay on this Mac."),
                                remove: remove, save: save)
    }

    // MARK: Preset steps

    @ViewBuilder private func findStep(_ agent: AIAgentKind) -> some View {
        Section {
            LabeledContent(localized("Service"), value: agent.title)
            // The name lists, menus and the agent panel show for this connection, so two of one service can be told apart. Routes and hooks keep the connection's identifier, so renaming it changes nothing else.
            TextField(localized("Alias"), text: $draft.name, prompt: Text(verbatim: agent.title))
            // Folded once the tool is found, open while it is missing; decided when the sheet opens, so typing a path does not fold it mid-edit.
            AIFold(title: localized("Executable"), isInitiallyOpen: draft.executableURL == nil) {
                toolRows
            }
        } footer: {
            formFootnote(localized("Install the tool and sign in to it in the terminal; Arch never reads its sign-in."))
        }
        toolStatusRows
    }

    @ViewBuilder private func signInStep(_ agent: AIAgentKind) -> some View {
        Section {
            LabeledContent(localized("Version"), value: status?.version ?? (statusError == nil && draft.executableURL != nil ? localized("Checking\u{2026}") : "\u{2014}"))
            LabeledContent(localized("Sign-in"), value: signInText)
            if let statusError {
                Text(statusError).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(localized("Refresh Status")) { Task { await loadStatus() } }
                    .disabled(draft.executableURL == nil)
                if status?.isSignedIn == false, PreferencesWindowController.openTerminalTyping != nil {
                    Button(localized("Open Sign-In in Terminal\u{2026}")) { Task { await signIn(agent) } }
                }
            }
            Text("Arch types the sign-in command in Terminal. Press Return there, finish signing in, then return here and click Refresh Status.", bundle: .module)
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } footer: {
            formFootnote(localized("Arch reads the version and sign-in status from \(agent.title). It does not read the tool\u{2019}s credentials."))
        }
    }

    @ViewBuilder private func presetModelsStep(_ agent: AIAgentKind) -> some View {
        modelsSection
        Section {
            checkRows
        } header: {
            Text("Compatibility", bundle: .module)
        } footer: {
            formFootnote(localized("Check Compatibility runs the tool\u{2019}s status command and Arch\u{2019}s checks of the options it passes. It sends no model request. Arch configures this tool for AI features and agent tasks. Ordinary AI requests run with the tool\u{2019}s own tools off. Agent sessions follow their mode and configured access."))
        }
        Section {
            AIFold(title: localized("Environment Variables")) { environmentRows }
            AIFold(title: localized("Request Limits")) { AIProviderLimitsRows(limits: $draft.limits) }
        }
    }

    // MARK: Custom tool

    @ViewBuilder private var customGroups: some View {
        Section {
            TextField(localized("Name"), text: $draft.name)
            toolRows
        } header: {
            Text("Tool", bundle: .module)
        } footer: {
            formFootnote(localized("Install the tool and sign in to it in the terminal; Arch never reads its sign-in."))
        }
        argumentsSection
        modelsSection
        Section {
            checkRows
        } header: {
            Text("Connection Test", bundle: .module)
        } footer: {
            formFootnote(localized("Sends a short request to the first model in this connection."))
        }
        Section {
            Toggle(localized("Runs Without Its Own Tools"), isOn: $draft.runsWithoutTools)
        } header: {
            Text("Page Data", bundle: .module)
        } footer: {
            formFootnote(localized("Turn this on only if the arguments prevent the tool from running commands or editing files. Until then, Arch sends it no page, selection, file, or download data. Arch cannot verify this. It runs the tool in an empty folder with a limited environment."))
        }
        Section {
            AIFold(title: localized("Environment Variables")) { environmentRows }
            AIFold(title: localized("Response Format")) { outputRows }
            AIFold(title: localized("Request Limits")) { AIProviderLimitsRows(limits: $draft.limits) }
        }
    }

    // MARK: Models

    @ViewBuilder private var modelsSection: some View {
        Section {
            AIModelList(models: $draft.models, defaultCapabilities: AICommandLineConfiguration.capabilities, offersDefaultModel: true)
        } header: {
            Text("Models", bundle: .module)
        } footer: {
            formFootnote(modelsNote)
        }
    }

    // MARK: Environment

    /// The variables the tool gets besides its limited environment, with the full account of that environment folded under them.
    @ViewBuilder private var environmentRows: some View {
        AINameValueRows(rows: $draft.environment, addTitle: localized("Add Variable"), removeTitle: localized("Remove Variable"))
        formFootnote(draft.agent == nil
                     ? localized("Environment variables are saved outside the Keychain. Do not put secrets here.")
                     : localized("Environment variables are saved outside the Keychain. Do not put secrets here. API key variables are not passed; the tool uses its own sign-in."))
        AIFold(title: localized("Environment Used by Arch")) {
            formFootnote(draft.agent == nil
                         ? localized("The tool runs with only HOME, USER, LOGNAME, SHELL, PATH from your login shell, LANG, TMPDIR, and TERM, plus these variables. They are saved in ai.json, so they must not hold secrets.")
                         : localized("The tool runs with only HOME, USER, LOGNAME, SHELL, and PATH, with CLAUDE_CONFIG_DIR or CODEX_HOME from your login shell, LANG, TMPDIR, and TERM, Arch's settings, and these variables, which take precedence. They are saved in ai.json, so they must not hold secrets. ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN, OPENAI_API_KEY, and CODEX_API_KEY are never passed, so the tool uses its own sign-in."))
        }
    }

    // MARK: Tool

    @ViewBuilder private var toolRows: some View {
        HStack {
            TextField(localized("Executable"), text: $draft.executable, prompt: Text("Name or path", bundle: .module))
                .onSubmit { Task { await locate() } }
                .onChange(of: draft.executable) { locateFailure = nil }
            Button(localized("Find")) { Task { await locate() } }
                .disabled(isLocating || draft.executable.trimmingCharacters(in: .whitespaces).isEmpty)
                .help(localized("Look the name up in your login shell\u{2019}s PATH"))
            Button(localized("Choose\u{2026}"), action: chooseExecutable)
        }
        if draft.agent == nil { toolStatusRows }
        if let openTerminal = PreferencesWindowController.openTerminal {
            HStack {
                Spacer()
                Button(localized("Open Terminal"), action: openTerminal)
            }
        }
    }

    /// Find's progress and failure, or the guidance while the field names no runnable file. The button keeps its width while it runs, so the field beside it stays still.
    @ViewBuilder private var toolStatusRows: some View {
        if isLocating {
            AIProgressRow(text: localized("Looking in your login shell\u{2019}s PATH\u{2026}"))
        } else if let locateFailure {
            Text(locateFailure).font(.callout).foregroundStyle(ArchColor.error).fixedSize(horizontal: false, vertical: true)
        } else if draft.executableURL == nil {
            Text("Enter the tool\u{2019}s full path, or its name and click Find.", bundle: .module).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Return in the field runs this too, so a lookup under way makes it do nothing. A result for a name the user has since changed is dropped.
    private func locate() async {
        let name = draft.executable
        guard !isLocating, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        isLocating = true
        locateFailure = nil
        defer { isLocating = false }
        let url = await AICommandLineConfiguration.locateExecutable(named: name)
        guard draft.executable == name else { return }
        if let url {
            draft.executable = url.path
        } else {
            locateFailure = localized("\(name) is not in your login shell\u{2019}s PATH. Install it in the terminal, or choose the file with Choose\u{2026}.")
        }
    }

    /// Hidden folders show too, since tools often install under one in the home folder.
    private func chooseExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.directoryURL = draft.executableURL?.deletingLastPathComponent() ?? URL(fileURLWithPath: NSHomeDirectory())
        panel.prompt = localized("Choose")
        let finish = { (response: NSApplication.ModalResponse) in
            if response == .OK, let url = panel.url { draft.executable = url.path }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    // MARK: Status

    private var signInText: String {
        switch status?.isSignedIn {
        case true?: return localized("Signed In")
        case false?: return localized("Not Signed In")
        case nil: return status == nil ? "\u{2014}" : localized("Unknown")
        }
    }

    private var modelsNote: String {
        switch draft.agent {
        case .claudeCode?: return localized("Use model names accepted by Claude Code, such as sonnet or opus, or keep Default Model to use the tool\u{2019}s choice.")
        case .codex?: return localized("Use Codex model names, or keep Default Model to use the tool\u{2019}s choice.")
        case nil: return localized("Default Model leaves out the arguments that name a model, so the tool uses its own choice.")
        }
    }

    private func loadStatus() async {
        let id = UUID()
        let tool = statusTool
        statusID = id
        statusSource = tool
        status = nil
        statusError = nil
        guard let agent = draft.agent, let tool else { return }
        do {
            let result = try await AIAgentToolStatus.read(kind: agent, executable: tool.executable, environment: tool.environment)
            guard !Task.isCancelled, id == statusID else { return }
            status = result
        } catch {
            guard !Task.isCancelled, id == statusID else { return }
            statusError = error.localizedDescription
        }
    }

    /// The tool's name when the login shell finds this executable by it, or else its quoted path, then its sign-in arguments, after the preset's variables, so the tool signs in where its status is read, as with `CODEX_HOME` or `CLAUDE_CONFIG_DIR`.
    private func signIn(_ agent: AIAgentKind) async {
        guard let executable = draft.executableURL, let type = PreferencesWindowController.openTerminalTyping else { return }
        let found = await AICommandLineConfiguration.locateExecutable(named: agent.executableName)
        let program = found?.resolvingSymlinksInPath() == executable.resolvingSymlinksInPath() ? agent.executableName : Self.shellQuoted(executable.path)
        type(Self.signInCommand(program: program, arguments: agent.signInArguments, environment: AINameValue.dictionary(draft.environment)))
    }

    /// `NAME='value' … <program> <arguments>`, with each variable whose name the shell accepts, in name order. The variables are not secret (Environment Variables' footnote).
    nonisolated static func signInCommand(program: String, arguments: [String], environment: [String: String]) -> String {
        let assignments = environment.keys.sorted()
            .filter { name in
                name.first.map { $0 == "_" || $0.isASCII && $0.isLetter } == true && name.allSatisfy { $0 == "_" || $0.isASCII && ($0.isLetter || $0.isNumber) }
            }
            .map { "\($0)=\(shellQuoted(environment[$0] ?? ""))" }
        return (assignments + [program] + arguments).joined(separator: " ")
    }

    nonisolated static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // MARK: Arguments and output

    @ViewBuilder private var argumentsSection: some View {
        Section {
            ForEach(draft.arguments) { argument in
                HStack {
                    TextField(localized("Argument"), text: rowBinding($draft.arguments, id: argument.id, field: \.value), prompt: Text("Argument", bundle: .module))
                        .labelsHidden()
                        .accessibilityLabel(localized("Argument"))
                    Button {
                        draft.arguments.removeAll { $0.id == argument.id }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.arch(.icon(), size: .small))
                    .help(localized("Remove Argument"))
                    .accessibilityLabel(argument.value.isEmpty ? localized("Remove Argument") : localized("Remove Argument \(argument.value)"))
                }
            }
            HStack {
                Spacer()
                Button(localized("Add Argument")) { draft.arguments.append(AICommandLineDraft.Argument(value: "")) }
            }
        } header: {
            Text("Arguments", bundle: .module)
        } footer: {
            formFootnote(localized("Use one argument per row. Put the option and model together, such as --model=\(AICommandLineConfiguration.modelPlaceholder). The prompt is sent to standard input."))
        }
    }

    /// How the tool prints its answer, and for JSON lines, the paths that read it. The paths stay while Plain Text is chosen.
    @ViewBuilder private var outputRows: some View {
        Picker(localized("Output Format"), selection: $draft.outputFormat) {
            Text("Plain Text", bundle: .module).tag(AICommandLineDraft.OutputFormat.text)
            Text("JSON Lines", bundle: .module).tag(AICommandLineDraft.OutputFormat.jsonLines)
        }
        formFootnote(draft.outputFormat == .text
                     ? localized("The tool\u{2019}s standard output is the reply.")
                     : localized("Each line is a JSON object. Enter dotted paths; a number selects an array element. Non-JSON lines are skipped. Final Text is used if no text delta arrives."))
        if draft.outputFormat == .jsonLines {
            TextField(localized("Text Delta"), text: pathBinding(\.textDelta), prompt: Text(verbatim: "delta.text"))
            TextField(localized("Final Text"), text: pathBinding(\.finalText), prompt: Text(verbatim: "result"))
            TextField(localized("Input Tokens"), text: pathBinding(\.inputTokens), prompt: Text(verbatim: "usage.input_tokens"))
            TextField(localized("Output Tokens"), text: pathBinding(\.outputTokens), prompt: Text(verbatim: "usage.output_tokens"))
            TextField(localized("Error"), text: pathBinding(\.error), prompt: Text(verbatim: "error.message"))
        }
    }

    /// An empty field leaves the path out.
    private func pathBinding(_ field: WritableKeyPath<AIJSONLinePaths, String?>) -> Binding<String> {
        Binding(
            get: { draft.paths[keyPath: field] ?? "" },
            set: { draft.paths[keyPath: field] = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) })
    }

    // MARK: Check

    /// Check Compatibility for a preset, Check Connection for a custom tool, and the result.
    @ViewBuilder private var checkRows: some View {
        HStack {
            Spacer()
            if checkTask != nil {
                Button(localized("Stop")) { checkTask?.cancel() }
            } else {
                Button(draft.agent == nil ? localized("Check Connection") : localized("Check Compatibility"), action: check)
                    .disabled(draft.configuration == nil)
            }
        }
        if let checkResult {
            Text(checkResult).foregroundStyle(checkFailed ? ArchColor.error : ArchColor.secondaryLabel).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func check() {
        guard let configuration = draft.configuration else { return }
        checkResult = nil
        checkFailed = false
        checkTask = Task {
            do {
                let result = try await service.check(configuration).trimmingCharacters(in: .whitespacesAndNewlines)
                if !Task.isCancelled, configuration == draft.configuration { checkResult = result }
            } catch AIError.cancelled {
                checkResult = nil
            } catch is CancellationError {
                // Stop ends a Claude Code or Codex check with its commands' `CancellationError` (`AIAgentCommand.run`) rather than `AIError.cancelled`; it is no failure either.
                checkResult = nil
            } catch {
                if !Task.isCancelled, configuration == draft.configuration {
                    checkResult = settings.message(for: error)
                    checkFailed = true
                }
            }
            checkTask = nil
            // A stopped check reads no status: its commands would end at once with the same cancellation.
            if draft.agent != nil, !Task.isCancelled { await loadStatus() }
        }
    }

    // MARK: Saving

    private func save() async {
        guard let configuration = draft.configuration, configuration.hasValidLimits else { return }
        settings.save(configuration, editedFrom: draft.originalModels)
        dismiss()
    }

    private func remove() async {
        do {
            try await settings.removeProvider(draft.id)
            dismiss()
        } catch {
            message = settings.message(for: error)
        }
    }
}
