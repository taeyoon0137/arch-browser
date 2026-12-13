// Settings ▸ AI ▸ Providers uses this sheet to add or edit a command-line tool.
// It sets the executable, arguments, and models up front, with the environment, output format, tool use, and limits under Advanced. Open Terminal and Check help set it up.
// For the Claude Code and Codex presets, Arch builds the arguments and reads the output. The sheet shows the version and sign-in status, with Sign In, and the models, and keeps the rest under Advanced (`docs/agents.md`, Connecting a subscription).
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
        limits = provider.limits
    }

    /// A Claude Code or Codex preset with the tool found in the login shell's PATH, or in `searchPath` when given, its default model, and two concurrent requests. Without a match, the executable holds the tool's name for Find.
    static func preset(_ kind: AIAgentKind, searchPath: String? = nil) async -> AICommandLineDraft {
        var draft = AICommandLineDraft()
        draft.name = kind.title
        draft.agent = kind
        draft.executable = await kind.locateExecutable(searchPath: searchPath)?.path ?? kind.executableName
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

/// The sheet that adds or edits a command-line provider in Settings ▸ AI ▸ Providers, and saves the draft to `ai.json`.
struct AICommandLineEditor: View {
    @State var draft: AICommandLineDraft
    let service: AIService
    @ObservedObject var settings: AISettingsStore
    @Environment(\.dismiss) private var dismiss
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
    /// Whether the tool's fields come before the models rather than under Advanced: always for a tool of the user's own, and for a preset whose tool was not found when the sheet opened.
    @State private var showsToolFirst = true

    var body: some View {
        VStack(spacing: 0) {
            Text(draft.isNew ? localized("Add Command-Line Tool") : localized("Edit Command-Line Tool"))
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 20)
            // A preset shows its status and models; its tool, environment, limits, and Check sit under Advanced, unless the tool was not found, when the tool comes first. Another tool shows its tool, arguments, models, and Check, with the rest under Advanced.
            Form {
                if let agent = draft.agent {
                    statusSection(agent)
                    if showsToolFirst { toolSection }
                    modelsSection
                    AdvancedSection {
                        if !showsToolFirst {
                            AISettingsHeading(title: localized("Tool"), note: localized("Arch builds every argument: the tool\u{2019}s own tools, settings, hooks, plugins, and other servers stay off, so its ordinary requests may get page data, and agent sessions get only Arch\u{2019}s tools."))
                            toolRows
                        }
                        environmentRows
                        AIProviderLimitsRows(limits: $draft.limits)
                        AISettingsHeading(title: localized("Check"))
                        checkRows
                    }
                } else {
                    toolSection
                    argumentsSection
                    modelsSection
                    Section { checkRows }
                    AdvancedSection {
                        environmentRows
                        outputRows
                        AISettingsHeading(title: localized("Page Data"),
                                          note: localized("Turn this on only if the arguments stop the tool from running commands or editing files; until then it gets no page data."))
                        Toggle(localized("Runs without its own tools"), isOn: $draft.runsWithoutTools)
                            .help(localized("Text in a page could otherwise steer the tool, so until then it gets no page, selection, file, or download data. Arch cannot check this; it only runs the tool in an empty folder with a small environment."))
                        AIProviderLimitsRows(limits: $draft.limits)
                    }
                }
            }
            .formStyle(.grouped)
            Divider()
            AIProviderEditorButtons(name: draft.name, isNew: draft.isNew, canSave: draft.configuration != nil, failure: message,
                                    removalNote: localized("Features that used its models fall back to their other models. The tool and its sign-in stay on this Mac."),
                                    remove: remove, save: save)
        }
        .frame(width: 480, height: 500)
        // Decided once, so that a path typed into the tool's field does not move the field under Advanced mid-edit.
        .onAppear { showsToolFirst = draft.agent == nil || draft.executableURL == nil }
        .onDisappear { checkTask?.cancel() }
    }

    // MARK: Models

    @ViewBuilder private var modelsSection: some View {
        Section {
            AIModelList(models: $draft.models, defaultCapabilities: AICommandLineConfiguration.capabilities) {
                if !draft.models.contains(where: { $0.name.isEmpty }) {
                    Button(localized("Add Default")) { draft.models.insert(AIModelConfiguration(name: ""), at: 0) }
                        .help(localized("Add the tool\u{2019}s own default model"))
                }
            }
        } header: {
            Text("Models", bundle: .module)
        } footer: {
            formFootnote(modelsNote)
        }
    }

    // MARK: Environment

    /// Under Advanced: the variables the tool gets besides its small environment, with the full list of what it gets in the heading's help tag.
    @ViewBuilder private var environmentRows: some View {
        AISettingsHeading(title: localized("Environment"),
                          note: draft.agent == nil
                              ? localized("These variables aren\u{2019}t kept in the Keychain, so put no secrets here.")
                              : localized("These variables aren\u{2019}t kept in the Keychain, so put no secrets here; API key variables are never passed, so the tool uses its own sign-in."))
            .help(draft.agent == nil
                  ? localized("The tool runs with only HOME, USER, LOGNAME, SHELL, PATH from your login shell, LANG, TMPDIR, and TERM, plus these variables. They are saved in ai.json, so they must not hold secrets.")
                  : localized("The tool runs with only HOME, USER, LOGNAME, SHELL, and PATH, with CLAUDE_CONFIG_DIR or CODEX_HOME from your login shell, LANG, TMPDIR, and TERM, Arch's settings, and these variables, which take precedence. They are saved in ai.json, so they must not hold secrets. ANTHROPIC_API_KEY, ANTHROPIC_AUTH_TOKEN, OPENAI_API_KEY, and CODEX_API_KEY are never passed, so the tool uses its own sign-in."))
        AINameValueRows(rows: $draft.environment, addTitle: localized("Add Variable"), removeTitle: localized("Remove Variable"))
    }

    // MARK: Tool

    @ViewBuilder private var toolSection: some View {
        Section {
            toolRows
        } header: {
            Text("Tool", bundle: .module)
        } footer: {
            formFootnote(localized("Install the tool and sign in to it in the terminal; Arch never reads its sign-in."))
        }
    }

    @ViewBuilder private var toolRows: some View {
        TextField(localized("Name"), text: $draft.name)
        HStack {
            TextField(localized("Executable"), text: $draft.executable, prompt: Text("Name or path", bundle: .module))
                .onSubmit { Task { await locate() } }
                .onChange(of: draft.executable) { locateFailure = nil }
            Button(localized("Find")) { Task { await locate() } }
                .disabled(isLocating || draft.executable.trimmingCharacters(in: .whitespaces).isEmpty)
                .help(localized("Look the name up in your login shell\u{2019}s PATH"))
            Button(localized("Choose\u{2026}"), action: chooseExecutable)
        }
        // The button keeps its width while it runs, so the field beside it stays still. Until Find fails, the line under the field is guidance, not an error.
        if isLocating {
            AIProgressRow(text: localized("Looking in your login shell\u{2019}s PATH\u{2026}"))
        } else if let locateFailure {
            Text(locateFailure).font(.callout).foregroundStyle(.red)
        } else if !draft.executable.isEmpty, draft.executableURL == nil {
            Text("Enter the tool\u{2019}s full path, or its name and click Find.", bundle: .module).font(.callout).foregroundStyle(.secondary)
        }
        if let openTerminal = PreferencesWindowController.openTerminal {
            HStack {
                Spacer()
                Button(localized("Open Terminal"), action: openTerminal)
            }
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

    /// The version and sign-in from the tool's own status commands, read again when the executable changes.
    @ViewBuilder private func statusSection(_ agent: AIAgentKind) -> some View {
        Section {
            LabeledContent(localized("Version"), value: status?.version ?? (statusError == nil && draft.executableURL != nil ? localized("Checking\u{2026}") : "\u{2014}"))
            LabeledContent(localized("Sign-in"), value: signInText)
            if let statusError {
                Text(statusError).font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button(localized("Refresh")) { Task { await loadStatus() } }
                    .disabled(draft.executableURL == nil)
                if status?.isSignedIn == false, PreferencesWindowController.openTerminalTyping != nil {
                    Button(localized("Sign In\u{2026}")) { Task { await signIn(agent) } }
                        .help(localized("Types the tool\u{2019}s sign-in command in the terminal; press Return there to run it."))
                }
            }
        } header: {
            Text("Status", bundle: .module)
        } footer: {
            formFootnote(localized("Arch reads this from \(agent.title) itself and never reads its credentials."))
        }
        .task(id: draft.executableURL) { await loadStatus() }
    }

    private var signInText: String {
        switch status?.isSignedIn {
        case true?: return localized("Signed In")
        case false?: return localized("Not Signed In")
        case nil: return status == nil ? "\u{2014}" : localized("Unknown")
        }
    }

    private var modelsNote: String {
        switch draft.agent {
        case .claudeCode?: return localized("Name models as Claude Code accepts them, such as sonnet or opus, or keep the default model, the tool's own choice.")
        case .codex?: return localized("Name models by their Codex names, or keep the default model, the tool's own choice.")
        case nil: return localized("The default model leaves out the arguments that name a model, so the tool uses its own choice.")
        }
    }

    private func loadStatus() async {
        guard let agent = draft.agent, let executable = draft.executableURL else {
            status = nil
            statusError = nil
            return
        }
        do {
            status = try await AIAgentToolStatus.read(kind: agent, executable: executable, environment: AINameValue.dictionary(draft.environment))
            statusError = nil
        } catch {
            status = nil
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

    /// `NAME='value' … <program> <arguments>`, with each variable whose name the shell accepts, in name order. The variables are not secret (Environment's footnote).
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
                    .accessibilityLabel(localized("Remove Argument"))
                }
            }
            HStack {
                Spacer()
                Button(localized("Add Argument")) { draft.arguments.append(AICommandLineDraft.Argument(value: "")) }
                    .help(localized("Each row is one argument. \(AICommandLineConfiguration.modelPlaceholder) becomes the model\u{2019}s name, and an argument that contains it is left out for the default model, so write an option and its model as one argument, such as --model=\(AICommandLineConfiguration.modelPlaceholder). The prompt goes to the tool\u{2019}s standard input, never into its arguments."))
            }
        } header: {
            Text("Arguments", bundle: .module)
        } footer: {
            formFootnote(localized("One argument per row; write an option and its model as one, such as --model=\(AICommandLineConfiguration.modelPlaceholder)."))
        }
    }

    /// Under Advanced: how the tool prints its answer, and for JSON lines, the paths that read it.
    @ViewBuilder private var outputRows: some View {
        AISettingsHeading(title: localized("Output"),
                          note: draft.outputFormat == .text
                              ? localized("The tool\u{2019}s standard output is the reply.")
                              : localized("Each line is a JSON object; enter the dotted path of each field the tool prints."))
        Picker(localized("Output"), selection: $draft.outputFormat) {
            Text("Plain Text", bundle: .module).tag(AICommandLineDraft.OutputFormat.text)
            Text("JSON Lines", bundle: .module).tag(AICommandLineDraft.OutputFormat.jsonLines)
        }
        if draft.outputFormat == .jsonLines {
            // The rest of the old footnote, in the fields' help tags.
            Group {
                TextField(localized("Text delta"), text: pathBinding(\.textDelta), prompt: Text(verbatim: "delta.text"))
                TextField(localized("Final text"), text: pathBinding(\.finalText), prompt: Text(verbatim: "result"))
                TextField(localized("Input tokens"), text: pathBinding(\.inputTokens), prompt: Text(verbatim: "usage.input_tokens"))
                TextField(localized("Output tokens"), text: pathBinding(\.outputTokens), prompt: Text(verbatim: "usage.output_tokens"))
                TextField(localized("Error"), text: pathBinding(\.error), prompt: Text(verbatim: "error.message"))
            }
            .help(localized("Each line is a JSON object. Enter the dotted path of each field the tool prints; a number picks an array element. Lines that are not JSON are skipped, and the final text is used when no delta arrives."))
        }
    }

    /// An empty field leaves the path out.
    private func pathBinding(_ field: WritableKeyPath<AIJSONLinePaths, String?>) -> Binding<String> {
        Binding(
            get: { draft.paths[keyPath: field] ?? "" },
            set: { draft.paths[keyPath: field] = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0.trimmingCharacters(in: .whitespaces) })
    }

    // MARK: Check

    /// Check and its result. What Check does shows in its help tag.
    @ViewBuilder private var checkRows: some View {
        HStack {
            Spacer()
            if checkTask != nil {
                Button(localized("Stop")) { checkTask?.cancel() }
            } else {
                Button(localized("Check"), action: check)
                    .disabled(draft.configuration == nil)
                    .help(draft.agent == nil
                          ? localized("Check sends a short request to the first model and shows the reply or the error.")
                          : localized("Check runs the tool's status command and Arch's checks of the flags, features, and settings it passes, never a model, so it uses none of your subscription."))
            }
        }
        if let checkResult {
            Text(checkResult).foregroundStyle(checkFailed ? .red : .secondary).textSelection(.enabled)
        }
    }

    private func check() {
        guard let configuration = draft.configuration else { return }
        checkResult = nil
        checkFailed = false
        checkTask = Task {
            do {
                checkResult = try await service.check(configuration).trimmingCharacters(in: .whitespacesAndNewlines)
            } catch AIError.cancelled {
                checkResult = nil
            } catch {
                checkResult = settings.message(for: error)
                checkFailed = true
            }
            checkTask = nil
            if draft.agent != nil { await loadStatus() }
        }
    }

    // MARK: Saving

    private func save() {
        guard let configuration = draft.configuration else { return }
        settings.save(configuration)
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
