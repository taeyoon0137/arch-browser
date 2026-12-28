// The search entries of Settings ▸ Automation and of AI ▸ Agent Tasks (`SettingsIndex`), in each page's row order, with each automation by its name.
import Foundation
import Hooks

extension SettingsIndex {
    static var automation: [SettingsSearchItem] {
        let page = localized("Automation")
        let programs = localized("Other Programs")
        let tools = localized("Command-Line Tools")
        let skills = localized("Agent Skills")
        let activity = localized("Agent Activity")
        func item(_ id: String, _ title: String, _ path: [String], route: SettingsRoute? = nil, disclosures: [String] = [], keywords: [String] = [], detail: String? = nil) -> SettingsSearchItem {
            // A row on a screen that Other Programs opens goes through Other Programs, so Back returns there.
            switch route {
            case .commandLineTools?, .agentSkills?, .agentActivity?:
                SettingsSearchItem(id: id, title: title, path: [page] + path, section: .automation, route: .otherPrograms, deeperRoutes: [route!], disclosures: disclosures, keywords: keywords, detail: detail)
            default:
                SettingsSearchItem(id: id, title: title, path: [page] + path, section: .automation, route: route, disclosures: disclosures, keywords: keywords, detail: detail)
            }
        }
        let automatic = localized("Automatic Actions"), list = localized("Automations"), access = localized("Script and Private-Window Access"), records = localized("Automation Records")
        var items = [
            SettingsSearchItem(id: "automation", title: page, path: [page], section: .automation, keywords: ["hooks", "hook", "scripts", "automation", "자동화", "훅"]),
            item("automation.runAutomatically", localized("Run Automations Automatically"), [automatic], keywords: ["Run Hooks", "hooks", "hook", "automation", "자동화", "훅 실행"],
                 detail: localized("Automations run one after another in this list\u{2019}s order. Turning this off stops automatic runs. Manual tests remain available.")),
            item("automation.add", localized("Add Automation"), [automatic], keywords: ["New Hook", "New Hook…", "Tidy Tab Names", "New Agent Automation", "New Script Automation", "New Agent Hook", "New Script Hook", "preset", "자동화 추가", "탭 이름 정리"],
                 detail: localized("Start from Tidy Tab Names, or write your own.")),
            item("automation.list", list, [list], keywords: ["hooks", "hook list", "Recent Runs", "last runs", "Edit", "Run on Current Tab", "Duplicate", "Delete", "Show Session", "Delete Session", "Tab Names", "Turn Off Tab Names", "자동화 목록"]),
            item("automation.shellScripts", localized("Allow Shell Scripts"), [access], keywords: ["shell", "script", "trust", "sandbox", "셸 스크립트"],
                 detail: localized("A shell script runs outside Arch\u{2019}s sandbox with your rights, only while shell scripts are allowed and its file is trusted.")),
            item("automation.privateWindows", localized("Allow Automations in Private Windows"), [access], keywords: ["Allow in Private Windows", "private", "incognito", "개인 정보 보호 창", "비공개 창"],
                 detail: localized("Automations also run in private sessions covered by their filters. They reach only that session, and their activity stays in memory.")),
            item("automation.touchID", localized("Confirm Script Trust with Touch ID"), [access], keywords: ["Confirm with Touch ID", "Touch ID", "password", "암호"]),
            item("automation.clearActivity", localized("Clear Activity"), [records], keywords: ["hook activity", "run log", "records", "history", "기록 지우기", "자동화 기록"],
                 detail: localized("Run records contain no titles, page text, prompts, or replies.")),
            item("automation.otherPrograms", programs, [programs], keywords: ["outside clients", "outside programs", "arch-cli", "arch-mcp", "MCP", "Claude Code", "Codex", "terminal", "외부 프로그램"],
                 detail: localized("Let programs such as Claude Code or Codex in a terminal use Arch through arch-cli or arch-mcp.")),
            // Other Programs
            item("otherPrograms.allow", localized("Allow Other Programs to Use Arch"), [programs, localized("Access from Other Programs")], route: .otherPrograms,
                 keywords: ["Allow Outside Clients", "outside clients", "arch-cli", "arch-mcp", "MCP", "외부 클라이언트 허용"],
                 detail: localized("Programs can ask to use Arch through arch-cli or arch-mcp. You choose each program\u{2019}s access.")),
            item("otherPrograms.touchID", localized("Ask for Touch ID When Allowing Programs"), [programs, localized("Access from Other Programs")], route: .otherPrograms, keywords: ["Touch ID", "password", "암호"]),
            item("otherPrograms.grants", localized("Programs with Access"), [programs], route: .otherPrograms,
                 keywords: ["grants", "Revoke", "Revoke All", "connected", "Access for", "Permission Mode", "Personas", "Spaces", "Search History", "Start Agent Tasks", "Watch Browser Events", "Agent Runs per Day", "Agent runs a day", "Duration", "Last Used", "권한 철회"],
                 detail: localized("Revoking ends access immediately. The program asks again next time.")),
            item("otherPrograms.times", localized("Program Approval and Response Times"), [programs], route: .otherPrograms, keywords: ["Waiting and Confirming", "timeout", "대기 시간"]),
            item("otherPrograms.approvalWait", localized("Program Approval Wait"), [programs, localized("Program Approval and Response Times")], route: .otherPrograms, disclosures: ["otherPrograms.times"],
                 keywords: ["Program requests wait for", "Cards and sheets wait for", "timeout", "minutes", "대기 시간"]),
            item("otherPrograms.callTimeout", localized("Waiting Call Response Timeout"), [programs, localized("Program Approval and Response Times")], route: .otherPrograms, disclosures: ["otherPrograms.times"],
                 keywords: ["A waiting call answers after", "timeout", "seconds", "시간 제한"]),
            item("otherPrograms.commandLineTools", tools, [programs], route: .otherPrograms, keywords: ["arch-cli", "arch-mcp", "PATH", "links", "명령줄 도구"]),
            item("otherPrograms.agentSkills", skills, [programs], route: .otherPrograms, keywords: ["Skills", "SKILL.md", "arch-browser skill", "스킬"]),
            item("otherPrograms.agentActivity", activity, [programs], route: .otherPrograms, keywords: ["Activity", "log", "활동"]),
            // Command-Line Tools
            item("commandLineTools.location", localized("Tool Location"), [programs, tools], route: .commandLineTools, keywords: ["arch-cli", "arch-mcp", "Helpers", "folder"]),
            item("commandLineTools.install", localized("Install Command-Line Tools\u{2026}"), [programs, tools, localized("Links on PATH")], route: .commandLineTools, keywords: ["install", "link", "PATH", "~/.local/bin", "설치"]),
            item("commandLineTools.remove", localized("Remove Links"), [programs, tools, localized("Links on PATH")], route: .commandLineTools, keywords: ["Remove", "unlink", "제거"]),
            item("commandLineTools.connect", localized("Connect an Agent Tool"), [programs, tools], route: .commandLineTools,
                 keywords: ["Claude Code", "Codex", "MCP configuration", "config.toml", "Copy", "mcp-config", "연결"]),
            // Agent Skills
            item("agentSkills.cliPath", skills, [programs, skills], route: .agentSkills, keywords: ["arch-browser", "skill", "SKILL.md", "Install", "Update", "Remove", "Claude Code", "Codex", "CODEX_HOME", "스킬"],
                 detail: localized("The arch-browser skill tells agents how to use Arch.")),
            // Agent Activity
            item("agentActivity.program", localized("Program"), [programs, activity], route: .agentActivity, keywords: ["Client", "filter", "필터"]),
            item("agentActivity.site", localized("Site"), [programs, activity], route: .agentActivity, keywords: ["filter", "필터"]),
            item("agentActivity.clear", localized("Clear Activity"), [programs, activity], route: .agentActivity, keywords: ["activity log", "기록 지우기"],
                 detail: localized("Without page text, typed text, address paths, or screenshots.")),
        ]
        // Each automation by its name, which opens its row.
        // The window searches on the main thread; a read from elsewhere lists none.
        let hooks: [(id: UUID, name: String)] = Thread.isMainThread ? MainActor.assumeIsolated { (PreferencesWindowController.hooks?.hooks ?? []).map { ($0.id, $0.name) } } : []
        for hook in hooks {
            items.append(item("automation.hook.\(hook.id.uuidString)", hook.name, [list], keywords: ["automation", "hook", "자동화"]))
        }
        return items + agentTasks
    }

    /// AI ▸ Agent Tasks, a detail screen of AI whose entries live here with Automation's.
    static var agentTasks: [SettingsSearchItem] {
        let ai = localized("AI")
        let page = localized("Agent Tasks")
        func item(_ id: String, _ title: String, _ group: String?, disclosures: [String] = [], keywords: [String] = [], detail: String? = nil) -> SettingsSearchItem {
            SettingsSearchItem(id: id, title: title, path: [ai, page] + (group.map { [$0] } ?? []), section: .ai, route: .agentTasks, disclosures: disclosures, keywords: keywords, detail: detail)
        }
        let newTasks = localized("New Tasks"), information = localized("Information and Connected Apps")
        let pageRules = localized("Page-Specific Instructions"), waiting = localized("Task Waiting Times")
        return [
            SettingsSearchItem(id: "agentTasks.page", title: page, path: [ai, page], section: .ai, route: .agentTasks,
                               keywords: ["Agents", "agent sessions", "in-app agents", "에이전트"]),
            item("agentTasks.mode", localized("Default Permission Mode"), newTasks, keywords: ["New sessions start in", "mode", "Read Only", "Ask Before Acting", "Act in Agent Tabs", "Always Allow", "Agents", "권한 모드"],
                 detail: localized("You can change a task\u{2019}s mode while it runs.")),
            item("agentTasks.tabRange", localized("Tabs New Tasks Can Access"), newTasks, keywords: ["New sessions reach", "tab range", "This Space’s Tabs", "This Persona’s Tabs", "All Personas’ Tabs", "탭 범위"]),
            item("agentTasks.instructions", localized("Instructions for Every Task"), localized("Instructions"), keywords: ["Instructions for every task", "prompt", "system prompt", "custom instructions", "지침"],
                 detail: localized("These instructions are included at the start of new tasks.")),
            item("agentTasks.searchHistory", localized("Let Agents Search Your History"), information, keywords: ["Let In-App Agents Search History", "history", "방문 기록"]),
            item("agentTasks.codexCopy", localized("Keep a Copy of Agent Chats in Codex"), information, keywords: ["Keep Codex’s Copy of Agent Conversations", "Codex", "conversations"],
                 detail: localized("Codex\u{2019}s copy includes pages the agent read. Arch deletes that copy with the session unless this is on.")),
            item("agentTasks.codexInstructions", localized("Let Codex Read Your Personal Instructions"), information, keywords: ["Codex", "AGENTS.md", "AGENTS.override.md", "개인 지침"],
                 detail: localized("New agent tasks can include your global AGENTS.md or AGENTS.override.md in the prompt sent to Codex.")),
            item("agentTasks.connectedApps", localized("Let Agents Use Claude Code\u{2019}s Connected Apps"), information, keywords: ["Let In-App Agents Use Claude Code’s Own MCP Servers", "MCP", "connectors", "Claude Code"],
                 detail: localized("Connected apps become available when a new Claude Code session or process starts. Their calls follow the session\u{2019}s mode.")),
            item("agentTasks.keepAwake", localized("Keep Mac Awake While Agents Work"), localized("While Agents Work"),
                 keywords: ["sleep", "awake", "prevent sleep", "power", "caffeinate", "battery", "잠자기", "잠자기 방지", "깨어 있게", "절전"],
                 detail: localized("Your Mac doesn\u{2019}t sleep on its own while a task, a program using Arch, or an automation\u{2019}s agent works. The display can still turn off. An agent can also keep the Mac awake for a long wait, as its mode allows.")),
            item("agentTasks.handOff", localized("Show Pages Handed to You In"), localized("Pages Handed to You"), keywords: ["Show pages handed to you in", "hand off", "Small Window", "Agent Panel", "Main Window", "small window", "작은 창"],
                 detail: localized("This applies to pages opened by the agent. Your own tabs appear in the main window.")),
            item("agentTasks.pageInstructions", pageRules, nil, disclosures: [], keywords: ["Instructions for Pages", "site instructions", "glob", "regular expression", "regex", "pattern", "사이트별 지침"]),
            item("agentTasks.addPageInstructions", localized("Add Page Instructions\u{2026}"), pageRules, disclosures: ["agentTasks.pageInstructions"], keywords: ["Add Instructions for Pages", "Pattern Type", "Remove Page Instructions"],
                 detail: localized("Instructions are sent the first time a task works on a matching page.")),
            item("agentTasks.waitingTimes", waiting, nil, keywords: ["Waiting and Confirming", "timeout", "대기 시간"]),
            item("agentTasks.approvalWait", localized("Task Approval Wait"), waiting, disclosures: ["agentTasks.waitingTimes"], keywords: ["Cards wait for", "approval", "minutes", "승인 대기"]),
            item("agentTasks.toolStartup", localized("Arch Tool Startup Timeout"), waiting, disclosures: ["agentTasks.waitingTimes"], keywords: ["Arch’s tools may take to start", "tool server", "seconds"]),
        ]
    }
}
