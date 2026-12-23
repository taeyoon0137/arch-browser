// The history, download, and agent session tools of the catalog (docs/agents.md, Tools ▸ History and downloads).
import Foundation

extension AgentToolCatalog {
    /// What the session's instructions say about these tools.
    static let historyGuide = "read_history reads a Persona's whole history with each page's last visit, newest first; delete_history_entry and clear_history delete from it as the library's history list and History ▸ Clear History do. list_all_downloads lists the downloads of the Personas in your tab range, and control_download and clear_finished_downloads act on them as the downloads list does. list_conversations, rename_session, stop_session, archive_session, and delete_session manage Arch's other agent sessions as the agent panel does. The changes run as the mode allows: Read Only does not offer them, Ask Before Acting asks the user, and Act in Agent Tabs and Always Allow run them without asking. No tool changes a session's mode or tab range, which are the user's settings."

    /// History, downloads, and agent sessions.
    public static let historyTools: [AgentTool] = [
        // History
        AgentTool("read_history", .reads, [], "Reads a Persona's history as the library's history list shows it, newest first: each page's title, address, number of visits, and last visit (ISO 8601), all of them or those whose title or address contains query, from offset.", [
            AgentToolParameter("query", .string, "Text the title or address contains; every page when left out."),
            AgentToolParameter("limit", .integer, "How many pages, 50 when left out.", minimum: 1, maximum: 200),
            AgentToolParameter("offset", .integer, "How many of the newest pages to skip.", minimum: 0, maximum: 100_000),
            historyPersona(),
        ]),
        AgentTool("delete_history_entry", .interacts, [.waitsForUser, .destructive], "Deletes one page from a Persona's history, with all its visits, as Delete in the library's history list does.", [
            AgentToolParameter("url", .string, required: true, "The page's address exactly as read_history gives it."),
            historyPersona(),
        ]),
        AgentTool("clear_history", .interacts, [.waitsForUser, .destructive], "Clears a Persona's history for a time range ending now, as History ▸ Clear History… does: the pages last visited in the range go from history and address suggestions.", [
            AgentToolParameter("range", .choice(["last_hour", "today", "today_and_yesterday", "all"]), required: true, "The time range."),
            historyPersona(),
        ]),
        // Downloads
        AgentTool("list_all_downloads", .reads, [], "Lists the downloads of the Personas in your tab range as the downloads list shows them, newest last: handle, file name and path, address, state, bytes, Persona, and what can be done with each.", []),
        AgentTool("control_download", .interacts, [.waitsForUser, .destructive], "Acts on a download as its row in the downloads list does: pause, resume, retry (a failed one), cancel, remove (from the list; the file stays), restore_original_name (undoes a hook's rename), open (opens the file in its app), or reveal (shows it in the Finder).", [
            AgentToolParameter("download", .string, required: true, "A download's handle from list_all_downloads, such as d1."),
            AgentToolParameter("action", .choice(["pause", "resume", "retry", "cancel", "remove", "restore_original_name", "open", "reveal"]), required: true, "What to do."),
        ]),
        AgentTool("clear_finished_downloads", .interacts, [.waitsForUser, .destructive], "Removes the finished, cancelled, and failed downloads of the Personas in your tab range from the list, as Clear Downloads does; the files stay.", []),
        // Agent sessions
        AgentTool("list_conversations", .reads, [], "Lists the agent panel's conversations of the Personas in your tab range, open and kept, or the archived ones: id, title, date, and whether it is open or running.", [
            AgentToolParameter("archived", .boolean, "true lists the archived conversations."),
        ]),
        AgentTool("rename_session", .interacts, [.waitsForUser], "Renames an agent session or kept conversation, as Rename in the agent panel's list does.", [
            sessionParameter(), AgentToolParameter("name", .string, required: true, "The new name."),
        ]),
        AgentTool("stop_session", .interacts, [.waitsForUser], "Stops a session's running turn, as its Stop button does; its next message continues it. The calling session itself stops once its turn ends, after this result.", [sessionParameter()]),
        AgentTool("archive_session", .interacts, [.waitsForUser], "Archives a session or conversation, as Archive in the agent panel's list does, which ends an open session and keeps its conversation, or moves an archived one back. The calling session itself is archived once its turn ends, after this result.", [
            sessionParameter(), AgentToolParameter("archived", .boolean, required: true, "true archives it, false moves it back."),
        ]),
        AgentTool("delete_session", .interacts, [.waitsForUser, .destructive], "Deletes a session or conversation, as Delete in the agent panel does: its conversation, processes, and folder go. The calling session itself is deleted once its turn ends, after this result.", [sessionParameter()]),
    ]

    static func historyPersona() -> AgentToolParameter {
        AgentToolParameter("persona", .string, "The Persona, by unique name or ID from list_personas, among those the session's tab range reaches; the session's own when left out.")
    }

    static func sessionParameter() -> AgentToolParameter {
        AgentToolParameter("session", .string, required: true, "A session id from list_sessions or list_conversations.")
    }
}
