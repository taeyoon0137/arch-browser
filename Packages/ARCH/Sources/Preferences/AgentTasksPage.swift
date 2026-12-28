// Settings ▸ AI ▸ Agent Tasks (`docs/agents.md`): how new in-app agent tasks start and what they reach, the instructions for every task, what agents may use, where pages handed to the user show, and, folded, the instructions for matching pages and the waiting times.
// The session's mode alone decides what a task's step needs; nothing here adds a limit of its own.
import Agent
import AgentControl
import Controls
import SwiftUI

/// The Agent Tasks detail screen, reached from Settings ▸ AI.
struct AgentTasksPage: View {
    @ObservedObject var service: AgentService

    var body: some View {
        SettingsPage(title: localized("Agent Tasks")) {
            AgentTasksGroups(service: service)
        }
    }
}

/// The groups of Agent Tasks, in the page's order.
struct AgentTasksGroups: View {
    @ObservedObject var service: AgentService

    var body: some View {
        AgentSettingsNotices(service: service)
        SettingsGroup(localized("New Tasks"), footer: localized("You can change a task\u{2019}s mode while it runs. Read Only refuses changes. Ask Before Acting asks once on the task\u{2019}s card. The acting modes run authorized steps without another confirmation. The session\u{2019}s tab range still applies.")) {
            Group {
                Picker(localized("Default Permission Mode"), selection: Binding(get: { service.newSessionMode }, set: service.setNewSessionMode)) {
                    ForEach(AgentAccessLevel.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
                }
                .settingsAnchor("agentTasks.mode")
                Picker(localized("Tabs New Tasks Can Access"), selection: Binding(get: { service.settings.newSessionTabRange }, set: service.setNewSessionTabRange)) {
                    ForEach(AgentTabRange.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
                }
                .settingsAnchor("agentTasks.tabRange")
            }
            .disabled(!service.canChangeSettings)
        }
        AgentInstructionsSection(service: service)
        SettingsGroup(localized("Information and Connected Apps")) {
            Group {
                Toggle(localized("Let Agents Search Your History"), isOn: Binding(get: { service.settings.inAppAgentsSearchHistory }, set: service.setInAppAgentsSearchHistory))
                    .settingsAnchor("agentTasks.searchHistory")
                Toggle(isOn: Binding(get: { service.keepsCodexCopy }, set: service.setKeepsCodexCopy)) {
                    Text(localized("Keep a Copy of Agent Chats in Codex"))
                    Text(localized("Codex\u{2019}s copy includes pages the agent read. Arch deletes that copy with the session unless this is on."))
                }
                .settingsAnchor("agentTasks.codexCopy")
                Toggle(isOn: Binding(get: { service.settings.readsCodexInstructions }, set: service.setReadsCodexInstructions)) {
                    Text(localized("Let Codex Read Your Personal Instructions"))
                    Text(localized("New agent tasks can include your global AGENTS.md or AGENTS.override.md in the prompt sent to Codex."))
                }
                .settingsAnchor("agentTasks.codexInstructions")
                Toggle(isOn: Binding(get: { service.settings.inAppAgentsUseToolServers }, set: service.setInAppAgentsUseToolServers)) {
                    Text(localized("Let Agents Use Claude Code\u{2019}s Connected Apps"))
                    Text(localized("Connected apps become available when a new Claude Code session or process starts. Their calls follow the session\u{2019}s mode."))
                }
                .settingsAnchor("agentTasks.connectedApps")
            }
            .disabled(!service.canChangeSettings)
        }
        // The user approved the group's place and wording on December 15 (docs/agents.md, Settings).
        SettingsGroup(localized("While Agents Work")) {
            Toggle(isOn: Binding(get: { service.settings.keepsMacAwake }, set: service.setKeepsMacAwake)) {
                Text(localized("Keep Mac Awake While Agents Work"))
                Text(localized("Your Mac doesn\u{2019}t sleep on its own while a task, a program using Arch, or an automation\u{2019}s agent works. The display can still turn off. An agent can also keep the Mac awake for a long wait, as its mode allows."))
            }
            .settingsAnchor("agentTasks.keepAwake")
            .disabled(!service.canChangeSettings)
        }
        SettingsGroup(localized("Pages Handed to You"), footer: localized("This applies to pages opened by the agent. Your own tabs appear in the main window.")) {
            Picker(localized("Show Pages Handed to You In"), selection: Binding(get: { service.settings.handOffPlace }, set: service.setHandOffPlace)) {
                ForEach(AgentHandOffPlace.allCases, id: \.self) { Text($0.localizedTitle).tag($0) }
            }
            .settingsAnchor("agentTasks.handOff")
            .disabled(!service.canChangeSettings)
        }
        SettingsGroup {
            SettingsDisclosure(id: "agentTasks.pageInstructions", title: localized("Page-Specific Instructions")) {
                AgentSiteInstructionsRows(service: service)
            }
        }
        SettingsGroup {
            SettingsDisclosure(id: "agentTasks.waitingTimes", title: localized("Task Waiting Times")) {
                Group {
                    Picker(localized("Task Approval Wait"), selection: Binding(get: { service.settings.inAppApprovalMinutes }, set: service.setInAppApprovalMinutes)) {
                        ForEach(AgentSettingChoices.choices(AgentLimits.inAppApprovalMinuteChoices, including: service.settings.inAppApprovalMinutes), id: \.self) { Text(AgentSettingChoices.minutes($0)).tag($0) }
                    }
                    .settingsAnchor("agentTasks.approvalWait")
                    Picker(localized("Arch Tool Startup Timeout"), selection: Binding(get: { service.settings.toolServerStartSeconds }, set: service.setToolServerStartSeconds)) {
                        ForEach(AgentSettingChoices.choices(AgentLimits.toolServerStartSecondChoices, including: service.settings.toolServerStartSeconds), id: \.self) { Text(AgentSettingChoices.seconds($0)).tag($0) }
                    }
                    .settingsAnchor("agentTasks.toolStartup")
                }
                .disabled(!service.canChangeSettings)
            }
        }
    }
}

/// The notices about `agent.json` above the agent controls of AI ▸ Agent Tasks and Automation ▸ Other Programs: while it is checked, when it was set aside, when its key could not be read, with Try Again, and when a change did not save.
struct AgentSettingsNotices: View {
    @ObservedObject var service: AgentService

    var body: some View {
        if Self.notice(for: service.state) != nil || service.saveProblem != nil {
            SettingsGroup {
                if let notice = Self.notice(for: service.state) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(notice).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        if case .keyUnavailable = service.state {
                            Spacer()
                            Button(localized("Try Again")) { service.retryReadingSettings() }
                        }
                    }
                }
                if let problem = service.saveProblem {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Arch couldn\u{2019}t save agent settings.", bundle: .module).foregroundStyle(ArchColor.error)
                        Text(problem).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    static func notice(for state: AgentService.SettingsState) -> String? {
        switch state {
        case .ready: return nil
        case .reading: return localized("Checking agent settings\u{2026}")
        case .replacedUnreadable: return localized("Arch couldn\u{2019}t read its agent settings, so it set them aside and started over with outside access off and no programs allowed.")
        case .keyUnavailable(let reason): return localized("Arch couldn\u{2019}t unlock its agent settings: \(reason) Until it can, outside access is off, no program has access, new sessions start in Read Only, and Codex keeps its copy of agent chats.")
        }
    }
}

/// The choices of the agent settings' waiting-time pickers, and their words.
enum AgentSettingChoices {
    /// The choices a picker offers, with a value a hand-written `agent.json` set among them in order.
    static func choices(_ values: [Int], including value: Int) -> [Int] {
        values.contains(value) ? values : (values + [value]).sorted()
    }

    static func minutes(_ value: Int) -> String {
        value == 1 ? localized("1 minute") : localized("\(value) minutes")
    }

    static func seconds(_ value: Int) -> String {
        localized("\(value) seconds")
    }
}
