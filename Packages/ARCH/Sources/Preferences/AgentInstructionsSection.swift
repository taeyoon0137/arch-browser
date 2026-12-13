// Settings ▸ AI ▸ Agents ▸ Instructions (docs/agents.md, Instructions): the user's text for every in-app agent task, and, folded under Advanced, texts for pages whose address a glob or a regular expression matches. Each change saves to `agent.json` once typing pauses.
import Agent
import Controls
import SwiftUI

/// The instructions for every task, a section of its own near the top of the page.
struct AgentInstructionsSection: View {
    @ObservedObject var service: AgentService
    @State private var text = ""
    @State private var loaded = false
    @State private var saving: Task<Void, Never>?

    var body: some View {
        Section {
            TextField(localized("Instructions for every task"), text: $text, prompt: Text(localized("Such as: Answer in Korean. Ask before buying anything.")), axis: .vertical)
                .lineLimit(3...10)
        } header: {
            Text(localized("Instructions"))
        } footer: {
            formFootnote(localized("Agents in Arch follow these as if you wrote them at the start of each task."))
        }
        .disabled(!service.canChangeSettings)
        .onAppear {
            guard !loaded else { return }
            text = service.settings.instructions
            loaded = true
        }
        .onChange(of: text) { _, _ in saveSoon() }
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

/// The instructions for pages whose address a pattern matches, as rows of the page's Advanced section.
struct AgentSiteInstructionsRows: View {
    @ObservedObject var service: AgentService
    @State private var rules: [AgentSiteInstruction] = []
    @State private var loaded = false
    @State private var saving: Task<Void, Never>?

    var body: some View {
        Group {
            AgentAdvancedHeading(localized("Instructions for Pages"))
            ForEach($rules) { $rule in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Picker(localized("Pattern"), selection: $rule.kind) {
                            Text(localized("Glob")).tag(AgentSiteInstruction.Kind.glob)
                            Text(localized("Regular Expression")).tag(AgentSiteInstruction.Kind.regex)
                        }
                        .labelsHidden()
                        .fixedSize()
                        TextField(localized("Pattern"), text: $rule.pattern, prompt: Text(rule.kind == .glob ? "*.example.com/docs/*" : "^https://example\\.com/(a|b)/"))
                            .font(.system(.body, design: .monospaced))
                        Button(role: .destructive) { rules.removeAll { $0.id == rule.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.arch(.icon(), size: .small))
                            .help(localized("Remove"))
                            .accessibilityLabel(localized("Remove"))
                    }
                    TextField(localized("Instructions for these pages"), text: $rule.text, axis: .vertical)
                        .lineLimit(2...8)
                    if let problem = rule.problem, !rule.pattern.isEmpty || !rule.text.isEmpty {
                        Text(problem).font(.caption).foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 4)
            }
            Button(localized("Add Instructions for Pages\u{2026}")) { rules.append(AgentSiteInstruction()) }
            formFootnote(localized("A page\u{2019}s instructions reach the agent the first time in a task that it works on a page they match. A glob reads * as any run of characters: without a slash it matches the host, such as *.example.com; with one, the host and path, such as example.com/docs/*; with ://, the whole address. A regular expression matches anywhere in the whole address."))
        }
        .disabled(!service.canChangeSettings)
        .onAppear {
            guard !loaded else { return }
            rules = service.settings.siteInstructions
            loaded = true
        }
        .onChange(of: rules) { _, _ in saveSoon() }
        // Folding Advanced removes the rows, so a change still waiting for typing to pause saves now. Only the user's own edit saves: rows loaded before the settings could be read hold none of the saved rules, and saving them would erase those.
        .onDisappear {
            guard let pending = saving else { return }
            pending.cancel()
            saving = nil
            if loaded, service.settings.siteInstructions != rules { service.setSiteInstructions(rules) }
        }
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
