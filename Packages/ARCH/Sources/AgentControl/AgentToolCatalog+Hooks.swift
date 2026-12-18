// The hook tools of the catalog (docs/agents.md, Tools ▸ Hooks from agents).
import Foundation

extension AgentToolCatalog {
    /// What the session's instructions say about these tools.
    static let hookGuide = "list_hooks lists the user's hooks whose places lie in your tab range, in run order, with their situation, filter, script, permissions, agent options, timing, state, and last run. create_hook, update_hook, pause_hook, resume_hook, move_hook, duplicate_hook, run_hook, delete_hook, and clear_hook_activity change and run them as the user does in Settings ▸ Automation, as the mode allows: Read Only does not offer them, Ask Before Acting asks the user, and Act in Agent Tabs and Always Allow run them without asking. update_hook changes only the fields you give. create_hook and update_hook also take a shell script's file, and turn Allow Shell Scripts on when it is off, within the same step. When the user asks you to change, stop, or remove a hook, do it with these tools."

    /// Listing, creating, editing, pausing, resuming, reordering, duplicating, running, and deleting the user's hooks, and clearing their activity.
    public static let hookTools: [AgentTool] = [
        AgentTool("list_hooks", .reads, [], "Lists the user's hooks in run order, as Settings ▸ Automation shows them, limited to hooks whose places lie in the session's tab range: id, position, name, situation (event and its options), places, sites, engines, tab kinds, script language and text (or a shell script's file and interpreter), whether the script still matches what Arch trusted, permissions, agent options, record, delay, timeout, runs a day, on or paused and why, who added it, today's runs and failures, the last run, and provider destinations waiting for review. With hook, lists that one hook with its whole script.", [
            AgentToolParameter("hook", .string, "A hook's id or name; every hook in reach when left out."),
        ]),
        AgentTool("create_hook", .interacts, [.waitsForUser], "Adds a hook at the end of the list as the user's own, as New Script Automation… and New Agent Automation… in Settings ▸ Automation do, with no proposal sheet and no Touch ID. Give script for JavaScript, script_path for a shell script file (Arch copies the file, records its interpreter, and turns Allow Shell Scripts on when it is off), or generated_script with agent_options for Arch's agent script. The session's mode decides whether it asks.", hookFields(creating: true)),
        AgentTool("update_hook", .interacts, [.waitsForUser], "Changes a hook as its editor in Settings ▸ Automation does; only the fields given change. A new script or script file replaces Arch's copy and lets a hook paused for a script changed outside Arch run again. A hook keeps its script language. The session's mode decides whether it asks.", [hook()] + hookFields(creating: false)),
        AgentTool("pause_hook", .interacts, [.waitsForUser], "Pauses a hook, as turning its switch off does: its running run stops and it skips events until resumed.", [hook()]),
        AgentTool("resume_hook", .interacts, [.waitsForUser], "Resumes a paused hook, as its switch or Resume does. It never allows provider destinations Arch did not see set up: a hook paused for them stays paused, and a resumed hook's runs keep waiting for them, until the user allows them with Review ▸ Allow in Settings ▸ Automation. A hook whose script changed outside Arch, one with no place left, a shell hook while shell scripts are off, and one from a newer Arch stay paused too. The result says whether the hook runs and what it still waits for.", [hook()]),
        AgentTool("move_hook", .interacts, [.waitsForUser], "Moves a hook to a position in the run order, as dragging its row does; position 1 runs first.", [
            hook(), AgentToolParameter("position", .integer, required: true, "The new position in the whole list, from 1.", minimum: 1),
        ]),
        AgentTool("duplicate_hook", .interacts, [.waitsForUser], "Adds a copy of a JavaScript hook after the last one, switched on and the user's own, as Duplicate does. A shell hook is trusted for its own hook only and is not copied.", [hook()]),
        AgentTool("run_hook", .interacts, [.waitsForUser], "Runs a hook once on a tab as if its event had happened, as Run on Current Tab does, within the hook's timeout and without counting toward its runs a day. A close hook treats the tab as closed without closing it. With apply false, its actions are reported, not applied, as the editor's Test does.", [
            hook(), tab(required: true, "A tab's handle from list_tabs or list_sidebar."),
            AgentToolParameter("apply", .boolean, "false to report the actions without applying them; true by default."),
        ]),
        AgentTool("delete_hook", .interacts, [.waitsForUser, .destructive], "Deletes a hook and its script, as Delete… does.", [hook()]),
        AgentTool("clear_hook_activity", .interacts, [.waitsForUser, .destructive], "Empties the hooks' run log and every hook's last runs, as Clear Activity does. Refused unless every hook lies in the session's tab range.", []),
    ]

    static func hook() -> AgentToolParameter {
        AgentToolParameter("hook", .string, required: true, "The hook's id or name from list_hooks.")
    }

    /// The editor's fields, which create_hook and update_hook take.
    static func hookFields(creating: Bool) -> [AgentToolParameter] {
        [
            AgentToolParameter("name", .string, required: creating, "The hook's name in the user's language."),
            AgentToolParameter("event", .choice(AgentEventFilter.kinds), required: creating, "The event that runs the hook. Changing it resets the delay and timeout to the event's defaults unless given."),
            AgentToolParameter("loads", .choice(AgentHookAdd.loads), "For pageLoaded: the first load after the tab opens (the default for a new hook), a new address, or every load."),
            AgentToolParameter("include_restored_tabs", .boolean, "For pageLoaded: also run for tabs restored at launch."),
            AgentToolParameter("address_changes", .choice(["new_host", "any"]), "For addressChanged: only a move to another site (the default), or any address change."),
            AgentToolParameter("title_sources", .list(["page", "user", "suggested"]), "For titleChanged: which title changes run it; page by default."),
            AgentToolParameter("close_reasons", .list(["any"] + hookCloseReasons), "For tabClosed: the reasons that run it, or any."),
            AgentToolParameter("persona_changes_only", .boolean, "For spaceSwitched: run only when the switch changes the Persona."),
            AgentToolParameter("places", .list(nil), "Where it runs: Everywhere, or Persona names and Persona / Space names (a bare space name means a space of the session's Persona). Only places in the session's tab range; a new hook without places runs in the whole tab range."),
            AgentToolParameter("site_rule", .choice(["all", "only", "except"]), "all sites, only the listed sites, or all except them; only when sites is given alone."),
            AgentToolParameter("sites", .list(nil), "Site patterns such as example.com or *.example.com, for site_rule only or except."),
            AgentToolParameter("engines", .choice(["both", "webkit", "chromium"]), "The engines whose tabs run it."),
            AgentToolParameter("tab_kinds", .list(["all", "open", "pinned", "favorite", "small-window", "agent"]), "The tab kinds it runs for; all means every kind but agent tabs."),
            AgentToolParameter("permissions", .list(["none", "tabs", "tabs.rename", "agent"]), "The script's permissions: tabs reads the titles and addresses of the tabs it reaches, tabs.rename suggests tab names, agent runs agents with agent_options; none for no permission."),
            AgentToolParameter("agent_options", .string, #"JSON as arch.agent.run takes it; only the fields given change, such as {"prompt": "…", "model": {"tier": "fast"}, "tools": ["rename_tab", "read_text"], "limits": {"timeout": 30, "rounds": 2, "toolCalls": 5}}. Giving it turns on the agent permission."#),
            AgentToolParameter("agent_reads_pages", .boolean, "For a shell hook's agent runs: whether they may read page text, as Let Agent Runs Read Pages."),
            AgentToolParameter("record", .choice(["none", "activity", "session"]), "What the run log keeps: none keeps usage totals only, activity logs each run, session also keeps an agent's conversation."),
            AgentToolParameter("delay_ms", .integer, "The wait after the event in milliseconds.", minimum: 0),
            AgentToolParameter("timeout_s", .integer, "The run's time limit in seconds; an agent hook's stays above its agent's time limit.", minimum: 1),
            AgentToolParameter("runs_per_day", .integer, "The runs a day; 0 for no limit.", minimum: 0),
            AgentToolParameter("script", .string, "A JavaScript hook's script text."),
            AgentToolParameter("script_path", .string, "A shell hook's script file, an absolute path; Arch copies it and records its interpreter."),
            AgentToolParameter("generated_script", .boolean, "true to use Arch's script that runs the agent options on the event's tab, as New Agent Automation… does; needs the agent permission."),
        ]
    }

    /// The close reasons the editor offers: every reason but closes by hooks, which cannot close tabs.
    static let hookCloseReasons = ["user", "page", "crash", "archive", "download", "webExtension", "plugin", "agent", "spaceDeleted", "sync"]
}
