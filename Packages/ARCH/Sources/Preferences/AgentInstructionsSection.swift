// Settings ▸ AI ▸ Agent Tasks ▸ Instructions and Page-Specific Instructions (docs/agents.md, Instructions): the user's text for every in-app agent task, and texts for pages whose address a glob or a regular expression matches. Each change saves to `agent.json` once typing pauses.
import Agent
import Controls
import SwiftUI

/// The Instructions group: the text for every task.
struct AgentInstructionsSection: View {
    @ObservedObject var service: AgentService
    @State private var text = ""
    @State private var loaded = false
    @State private var saving: Task<Void, Never>?

    var body: some View {
        SettingsGroup(localized("Instructions"), footer: localized("These instructions are included at the start of new tasks.")) {
            VStack(alignment: .leading, spacing: 6) {
                Text(localized("Instructions for Every Task"))
                TextField(localized("Instructions for Every Task"), text: $text, prompt: Text(localized("For example: Answer in Korean.")), axis: .vertical)
                    .labelsHidden()
                    .lineLimit(3...10)
            }
            .settingsAnchor("agentTasks.instructions")
            .disabled(!service.canChangeSettings)
        }
        // The text loads once the settings are read, so that an edit never replaces saved instructions with the defaults that stand in meanwhile.
        .onAppear(perform: load)
        .onChange(of: service.canChangeSettings) { _, _ in load() }
        .onChange(of: text) { _, _ in saveSoon() }
        // Back or another section removes the field, so an edit still waiting for typing to pause saves now; only the user's own edit saves.
        .onDisappear {
            guard let pending = saving else { return }
            pending.cancel()
            saving = nil
            if loaded, service.settings.instructions != text { service.setInstructions(text) }
        }
    }

    private func load() {
        guard !loaded, service.canChangeSettings else { return }
        text = service.settings.instructions
        loaded = true
    }

    /// Saves after typing pauses, so that each keystroke does not rewrite `agent.json`.
    private func saveSoon() {
        guard loaded else { return }
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            if service.settings.instructions != text { service.setInstructions(text) }
        }
    }
}

/// The instructions for pages whose address a pattern matches, as the rows of the Page-Specific Instructions fold.
struct AgentSiteInstructionsRows: View {
    @ObservedObject var service: AgentService
    @State private var rules: [AgentSiteInstruction] = []
    @State private var loaded = false
    @State private var saving: Task<Void, Never>?

    var body: some View {
        Group {
            ForEach($rules) { $rule in
                VStack(alignment: .leading, spacing: 6) {
                    Picker(localized("Pattern Type"), selection: $rule.kind) {
                        Text(localized("Glob")).tag(AgentSiteInstruction.Kind.glob)
                        Text(localized("Regular Expression")).tag(AgentSiteInstruction.Kind.regex)
                    }
                    Text(localized("Pattern"))
                    TextField(localized("Pattern"), text: $rule.pattern, prompt: Text(verbatim: rule.kind == .glob ? "*.example.com/docs/*" : "^https://example\\.com/(a|b)/"))
                        .labelsHidden()
                        .font(.system(.body, design: .monospaced))
                    Text(localized("Instructions for These Pages"))
                    TextField(localized("Instructions for These Pages"), text: $rule.text, axis: .vertical)
                        .labelsHidden()
                        .lineLimit(2...8)
                    if let problem = rule.problem, !rule.pattern.isEmpty || !rule.text.isEmpty {
                        Text(problem).font(.callout).foregroundStyle(ArchColor.error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Spacer()
                        Button(localized("Remove Page Instructions"), role: .destructive) { rules.removeAll { $0.id == rule.id } }
                    }
                }
                .padding(.vertical, 4)
            }
            Button(localized("Add Page Instructions\u{2026}")) { rules.append(AgentSiteInstruction()) }
                .settingsAnchor("agentTasks.addPageInstructions")
            formFootnote(localized("A glob without a slash matches the host. With a slash, it matches the host and path. With ://, it matches the whole address. An asterisk matches any sequence of characters. A regular expression matches anywhere in the whole address."))
            formFootnote(localized("Instructions are sent the first time a task works on a matching page."))
        }
        .disabled(!service.canChangeSettings)
        // The rules load once the settings are read, as the instructions for every task do.
        .onAppear(perform: load)
        .onChange(of: service.canChangeSettings) { _, _ in load() }
        .onChange(of: rules) { _, _ in saveSoon() }
        // Folding the rows or leaving the page removes them, so a change still waiting for typing to pause saves now. Only the user's own edit saves: rows that were never loaded from the read settings hold none of the saved rules, and saving them would erase those.
        .onDisappear {
            guard let pending = saving else { return }
            pending.cancel()
            saving = nil
            if loaded, service.settings.siteInstructions != rules { service.setSiteInstructions(rules) }
        }
    }

    private func load() {
        guard !loaded, service.canChangeSettings else { return }
        rules = service.settings.siteInstructions
        loaded = true
    }

    /// Saves after typing pauses, so that each keystroke does not rewrite `agent.json`.
    private func saveSoon() {
        guard loaded else { return }
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            if service.settings.siteInstructions != rules { service.setSiteInstructions(rules) }
            saving = nil
        }
    }
}
