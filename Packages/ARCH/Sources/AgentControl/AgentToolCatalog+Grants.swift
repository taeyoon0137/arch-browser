// The outside programs' grant tools of the catalog (docs/agents.md, Tools ▸ Settings): the grants Settings ▸ Automation ▸ Other Programs lists, changed through the calls its rows make.
import Foundation

extension AgentToolCatalog {
    /// What the session's instructions say about these tools.
    static let grantGuide = "list_grants lists the outside programs that have access to Arch, as Settings ▸ Automation ▸ Other Programs shows them, with each grant's access, Personas and spaces, extra scopes, and agent runs a day. set_grant_access changes a grant's access, Search history, Start agent tasks, Watch browser events, and agent runs a day; set_grant_scope changes its Personas and spaces; revoke_grant ends its access. Changes follow the mode, and a grant is in reach only when all its Personas and spaces are in the session's tab range."

    public static let grantTools: [AgentTool] = [
        AgentTool("list_grants", .reads, [], "Lists the outside programs' grants in the session's reach, as Settings ▸ Automation ▸ Other Programs shows them: grant id, program, path, whether it is connected, access, Personas, spaces as Persona / Space, Search history, Start agent tasks, Watch browser events, agent runs a day, how long it lasts, and when it was last used.", []),
        AgentTool("set_grant_access", .interacts, [.waitsForUser], "Changes a grant's access and extra scopes without revoking it, as its row in Settings ▸ Automation ▸ Other Programs does. Arguments left out keep their value.", [
            AgentToolParameter("grant", .string, required: true, "The grant's id from list_grants."),
            AgentToolParameter("access", .choice(AgentAccessLevel.allCases.map(\.rawValue)), "The program's access: readOnly, askBeforeActing, actInAgentTabs, or alwaysAllow."),
            AgentToolParameter("search_history", .boolean, "Whether the program searches history."),
            AgentToolParameter("start_tasks", .boolean, "Whether the program starts agent tasks."),
            AgentToolParameter("watch_events", .boolean, "Whether the program watches browser events; turning it off ends its event subscriptions."),
            AgentToolParameter("runs_per_day", .integer, "The agent runs the program may start a day under Start agent tasks.", minimum: 1),
        ]),
        AgentTool("set_grant_scope", .interacts, [.waitsForUser], "Changes the Personas and spaces a grant reaches without revoking it, as the Personas and Spaces menus of its row in Settings ▸ Automation ▸ Other Programs do. A selection that leaves no space changes nothing. Arguments left out keep their value.", [
            AgentToolParameter("grant", .string, required: true, "The grant's id from list_grants."),
            AgentToolParameter("personas", .list(nil), "The Personas by name or id, or [\"all\"] for All Personas, including Personas made later."),
            AgentToolParameter("spaces", .list(nil), "The spaces by Persona / Space, name, or id, or [\"all\"] for All Spaces of the grant's Personas."),
        ]),
        AgentTool("revoke_grant", .interacts, [.waitsForUser, .destructive], "Revokes a program's access, as Revoke in Settings ▸ Automation ▸ Other Programs does: its connections close, and its next command asks again.", [
            AgentToolParameter("grant", .string, required: true, "The grant's id from list_grants."),
        ]),
    ]
}
