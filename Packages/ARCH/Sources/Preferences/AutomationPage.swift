// Settings ▸ Automation (`docs/hooks.md`, `docs/agents.md`): the automations and their switches when the app shell set a hook registry, then Other Programs, which opens its own screen.
import Agent
import Hooks
import SwiftUI

/// The Automation section's page.
struct AutomationPage: View {
    let agents: AgentService?
    let hooks: HookRegistry?

    var body: some View {
        SettingsPage(title: localized("Automation")) {
            // The hooks' agent runs belong to the agents' runner, so the hook groups show only with both.
            if let hooks, let agents {
                AgentHooksPage(registry: hooks, runner: agents.runs, currentTab: { PreferencesWindowController.session?.lastMainWindow?.selectedTabID })
            }
            if let agents {
                OtherProgramsRow(service: agents)
            }
        }
    }
}

/// The row that opens Other Programs, with whether programs may use Arch.
private struct OtherProgramsRow: View {
    @ObservedObject var service: AgentService

    var body: some View {
        SettingsGroup(localized("Other Programs")) {
            SettingsNavigationRow(title: localized("Other Programs"), detail: localized("Let programs such as Claude Code or Codex in a terminal use Arch through arch-cli or arch-mcp."),
                                  value: service.settings.allowsOutsideClients ? localized("On") : localized("Off"), route: .otherPrograms)
                .settingsAnchor("automation.otherPrograms")
        }
    }
}
