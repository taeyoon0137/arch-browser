// The tools for Arch's own state: windows, Personas, spaces, tabs, favorites, and folders beyond the sidebar tools, remote tabs, and plugin commands (docs/agents.md, Tools ▸ Arch's state).
import Foundation

extension AgentToolCatalog {
    /// What the session's instructions say about these tools.
    static let appGuide = "list_windows, list_personas, list_remote_tabs, list_plugin_commands, and read_clipboard read Arch's windows, Personas with their spaces, tabs from the user's other Macs, plugin commands, and the clipboard, in every mode. The other app tools do what the user does with Arch's menus, buttons, and sidebar: open and close windows, show the sidebar, make, rename, delete, and merge Personas, style, reorder, and merge spaces and set their home pages, duplicate, rename, and delete tabs, return a pinned tab to its saved page, run a page's commands (stop, reload, zoom, developer tools, print), print a page without the print panel to a printer or a PDF file, save a page or a PDF, read and write the clipboard, close other tabs, move small windows, open links as Arch routes them, manage pinned tabs and folders, open remote tabs, and run plugin commands, as the mode allows: Read Only does not offer them, Ask Before Acting asks the user, and Act in Agent Tabs and Always Allow run them without asking. They reach the Personas, spaces, and tabs of the session's tab range. set_keep_awake keeps the Mac from idle sleep for your work, or lets it sleep as usual again, as the mode allows: before a long wait in which none of your calls runs, such as a watch, a scheduled ping, or a page the user finishes, turn it on with how long and why, and turn it off once you no longer wait. No tool changes the session's own mode or tab range, which are the user's settings."

    /// Windows, Personas, spaces, tabs, favorites, folders, remote tabs, and plugin commands.
    public static let appTools: [AgentTool] = [
        // Windows
        AgentTool("list_windows", .reads, [], "Lists Arch's windows front to back: handle, kind (main, small, or private), Persona and space, the selected tab's handle, and whether the sidebar shows. Windows of Personas outside the tab range are left out; private windows are listed when the range reaches every Persona.", []),
        AgentTool("open_window", .interacts, [.waitsForUser], "Opens a new window as File ▸ New Window does, on a space of the tab range, or a private window for the user as New Private Window does.", [
            AgentToolParameter("private", .boolean, "true opens a private window."),
            appSpace(required: false, "The space the new main window shows; the session's space when left out, or the first available space if needed."),
        ]),
        AgentTool("close_window", .interacts, [.waitsForUser, .destructive], "Closes a window as its close button does. A private window's tabs and data go with it; a small window's tab closes.", [appWindow()]),
        AgentTool("set_sidebar_shown", .interacts, [.waitsForUser], "Shows or hides a main window's sidebar, as View ▸ Toggle Sidebar does.", [
            appWindow(), AgentToolParameter("shown", .boolean, required: true, "true shows the sidebar."),
        ]),
        // Personas
        AgentTool("list_personas", .reads, [], "Lists the Personas the tab range reaches, their IDs and their spaces. Use the ID when names match. Each space includes its handle, name, tint, icon, home page, and whether it is the session's.", []),
        AgentTool("create_persona", .interacts, [.waitsForUser], "Makes a Persona with one space, as New Persona… does. Needs a tab range that reaches every Persona.", [
            AgentToolParameter("name", .string, required: true, "The new Persona's name."),
        ]),
        AgentTool("rename_persona", .interacts, [.waitsForUser], "Renames a Persona, as Rename Persona… does.", [
            appPersona(required: true), AgentToolParameter("name", .string, required: true, "The new name."),
        ]),
        AgentTool("delete_persona", .interacts, [.waitsForUser, .destructive], "Deletes a Persona with its spaces, tabs, pinned tabs, plugins, agent conversations, cookies, and website data, as Delete Persona… does. The default Persona stays.", [appPersona(required: true)]),
        AgentTool("merge_persona", .interacts, [.waitsForUser, .destructive], "Merges a Persona into another, as Merge Persona Into… does: its spaces, pinned tabs, plugins, history, and site permissions move, and the Persona goes with its agent conversations, cookies, and website data.", [
            appPersona(required: true), AgentToolParameter("into", .string, required: true, "The Persona to merge into, by unique name or ID."),
        ]),
        // Spaces
        AgentTool("set_space_style", .interacts, [.waitsForUser], "Sets a space's tint and icon, as the space menu's Tint and Icon do. Give tint, icon, or both.", [
            appSpace(),
            AgentToolParameter("tint", .choice(["automatic", "blue", "purple", "pink", "orange", "green", "teal", "gray"]), "The space's tint."),
            AgentToolParameter("icon", .choice(["circle.fill", "star.fill", "heart.fill", "house.fill", "briefcase.fill", "book.fill", "graduationcap.fill", "leaf.fill", "gamecontroller.fill", "cart.fill"]), "The space's icon."),
        ]),
        AgentTool("set_space_home", .interacts, [.waitsForUser], "Makes a tab's web page the home page of a space, as Set Current Page as Home does, or clears it, as Clear Home does.", [
            appSpace(), tab(required: false, "The tab whose page becomes the home page; left out with clear."),
            AgentToolParameter("clear", .boolean, "true clears the home page."),
        ]),
        AgentTool("go_home", .interacts, [.waitsForUser], "Loads the home page of a tab's space without selecting the tab.", [tab(required: true, "A tab's handle.")]),
        AgentTool("move_space", .interacts, [.waitsForUser], "Moves a space to another space's place in its Persona's switcher, as dragging its icon does.", [
            appSpace(), AgentToolParameter("to", .string, required: true, "The handle of the space whose place it takes, in the same Persona."),
        ]),
        AgentTool("merge_space", .interacts, [.waitsForUser, .destructive], "Merges a space into another, as Merge Space Into… does: its tabs and folders move after the other space's, and the space goes.", [
            appSpace(), AgentToolParameter("into", .string, required: true, "The handle of the space to merge into."),
        ]),
        // Tabs
        AgentTool("duplicate_tab", .interacts, [.waitsForUser], "Opens a copy of a tab right after it, as Duplicate does, and returns the copy's handle.", [tab(required: true, "A tab's handle.")]),
        AgentTool("rename_user_tab", .interacts, [.waitsForUser], "Names one of the user's tabs as the tab row's Rename does; an empty name gives the tab back its page's title. The user's name stays until the user changes it.", [
            tab(required: true, "A user's tab's handle."), AgentToolParameter("name", .string, required: true, "The tab's name, or empty text."),
        ]),
        AgentTool("saved_page", .interacts, [.waitsForUser], "For a pinned tab or a pinned tab of the grid: go_back loads its saved page (Go Back to Saved Page), use_current_page makes its page the saved one (Use Current Page as Saved Page), and set_address sets a pinned tab's saved address (Edit Saved Address…). Give tab or favorite.", [
            AgentToolParameter("action", .choice(["go_back", "use_current_page", "set_address"]), required: true, "What to do."),
            tab(required: false, "A pinned tab's handle."), appFavorite(required: false),
            AgentToolParameter("address", .string, "The saved address, for set_address."),
        ]),
        AgentTool("delete_pinned_tab", .interacts, [.waitsForUser, .destructive], "Takes a pinned tab out of its list into the closed tabs, as Delete Tab does; closing one only unloads it.", [tab(required: true, "A pinned tab's handle.")]),
        AgentTool("page_command", .interacts, [.waitsForUser], "Runs a page command without selecting the tab. Commands include stop, reload, hard_reload (Reload Ignoring Cache), empty_cache_and_reload, zoom_in, zoom_out, zoom_reset, set_zoom with zoom_percent, toggle_developer_tools, or print, which prints to the default printer without the print panel, as print_page does. Developer tools require a tab already selected and shown in a window.", [
            tab(required: true, "A tab's handle."),
            AgentToolParameter("command", .choice(["stop", "reload", "hard_reload", "empty_cache_and_reload", "zoom_in", "zoom_out", "zoom_reset", "set_zoom", "toggle_developer_tools", "print"]), required: true, "The command."),
            AgentToolParameter("zoom_percent", .integer, "The zoom for set_zoom, in percent.", minimum: 25, maximum: 500),
        ]),
        AgentTool("save_page", .interacts, [.waitsForUser], "Saves a tab's page to a file, as Save Page As… does with page, or as Export as PDF… does with pdf. The page downloads as the downloads list shows it; the PDF is written at once.", [
            tab(required: true, "A tab's handle."),
            AgentToolParameter("format", .choice(["page", "pdf"]), required: true, "page saves the page's file; pdf renders it as PDF."),
            AgentToolParameter("path", .string, required: true, "The file's absolute path, or a path under the home folder starting with ~/; ~/Downloads unless the user names another folder."),
        ]),
        AgentTool("print_page", .interacts, [.waitsForUser], "Prints a tab's page as File ▸ Print… does, without the print panel and whether or not a window shows the tab: to the printer named, or the Mac's default printer, or into a PDF file at pdf, as the panel's Save as PDF does.", [
            tab(required: true, "A tab's handle."),
            AgentToolParameter("printer", .string, "A printer's name, as the print panel lists it; the default printer when left out."),
            AgentToolParameter("copies", .integer, "How many copies; one when left out.", minimum: 1, maximum: 99),
            AgentToolParameter("pdf", .string, "Instead of a printer, the PDF file's absolute path, or a path under the home folder starting with ~/."),
        ]),
        AgentTool("close_other_tabs", .interacts, [.waitsForUser, .destructive], "Closes the other open tabs of a tab's space, keeping pinned tabs and agents' tabs, as Close Other Tabs does. They join the closed tabs.", [tab(required: true, "The tab to keep.")]),
        AgentTool("move_tab_out_of_folder", .interacts, [.waitsForUser], "Moves a tab one level up out of its folder, as Move Out of Folder does.", [tab(required: true, "A tab's handle.")]),
        AgentTool("keep_agent_tabs", .interacts, [.waitsForUser], "Gives an agent folder's tabs to the user, as its Keep Tabs does: the folder becomes the user's. Without session, this session's own folders.", [
            AgentToolParameter("session", .string, "Another session's id from list_sessions, whose folders to keep."),
        ]),
        AgentTool("small_window", .interacts, [.waitsForUser], "Acts on a small window as its menu does: open_in_main_window moves its tab into a main window, always_open_in_regular_window also opens its site in regular windows from now on, and move_to_space moves it to a space.", [
            appWindow(), AgentToolParameter("action", .choice(["open_in_main_window", "always_open_in_regular_window", "move_to_space"]), required: true, "What to do."),
            appSpace(required: false, "The space for move_to_space."),
        ]),
        AgentTool("skip_media_track", .interacts, [.waitsForUser], "Goes to the next or previous track of a tab's media, as the media controls do.", [
            tab(required: true, "A tab's handle."), AgentToolParameter("direction", .choice(["next", "previous"]), required: true, "Which track."),
        ]),
        AgentTool("open_link", .interacts, [.waitsForUser], "Opens an address in a tab of the user's as a link from another app opens: site rules pick the space, and sites set to open in small windows do. Returns the window and tab.", [
            AgentToolParameter("url", .string, required: true, "The address."),
            appSpace(required: false, "A space to open it in, which skips site rules."),
            AgentToolParameter("small_window", .boolean, "true prefers a small window."),
        ]),
        // Pinned tabs of the grid
        AgentTool("open_favorite", .interacts, [.waitsForUser], "Opens and selects a pinned tab of the grid in the front window of its Persona, as clicking it does.", [appFavorite()]),
        AgentTool("edit_favorite", .interacts, [.waitsForUser], "Sets a grid pinned tab's name and address, as Edit Pinned Tab… does. An empty name keeps the old one.", [
            appFavorite(), AgentToolParameter("name", .string, "The name."), AgentToolParameter("address", .string, "The address; the current one when left out."),
        ]),
        AgentTool("close_favorite", .interacts, [.waitsForUser], "Closes a grid pinned tab's page, as its Close Tab does; it opens at its own address again.", [appFavorite()]),
        AgentTool("favorite_to_tab", .interacts, [.waitsForUser], "Turns a grid pinned tab back into a tab of a space's pinned or open list, as dragging it there does, and returns the tab's handle.", [
            appFavorite(), appSpace(), AgentToolParameter("pinned", .boolean, "true puts it among the pinned tabs; open tabs otherwise."),
        ]),
        // Folders
        AgentTool("set_folder_color", .interacts, [.waitsForUser], "Sets a folder's color, as its Color menu does.", [
            appFolder(), AgentToolParameter("color", .choice(["none", "blue", "purple", "pink", "orange", "green", "teal", "gray"]), required: true, "The color, or none."),
        ]),
        AgentTool("move_folder_out", .interacts, [.waitsForUser], "Moves a folder one level up, right after the folder it leaves, as Move Out of Folder does.", [appFolder()]),
        AgentTool("place_folder", .interacts, [.waitsForUser], "Moves a folder with what it holds right before another folder, at that folder's level, or to the top level of its space's pinned or open list, as dragging it does. Give before or list.", [
            appFolder(), AgentToolParameter("before", .string, "The handle of the folder it goes before."),
            AgentToolParameter("list", .choice(["pinned", "open"]), "The list whose top level it goes last in."),
        ]),
        // Remote tabs
        AgentTool("list_remote_tabs", .reads, [], "Lists the tabs that the user's other Macs share for a space, by device, with their indexes, while sync and Show Tabs from Other Macs are on.", [appSpace(required: false, "The space; every space of the tab range when left out.")]),
        AgentTool("set_remote_tabs_shown", .interacts, [.waitsForUser], "Shows or hides tabs from other Macs in the sidebar, as Show Tabs from Other Macs does.", [AgentToolParameter("shown", .boolean, required: true, "true shows them.")]),
        AgentTool("open_remote_tab", .interacts, [.waitsForUser], "Opens a tab from another Mac in the background in its space and returns the tab's handle.", [
            appSpace(), AgentToolParameter("group", .string, required: true, "The device group's id from list_remote_tabs."),
            AgentToolParameter("index", .integer, required: true, "The tab's index from list_remote_tabs.", minimum: 0),
        ]),
        // Clipboard
        AgentTool("read_clipboard", .reads, [], "Reads the clipboard as Paste would: its text, and its HTML and web address when it holds them.", []),
        AgentTool("write_clipboard", .interacts, [.waitsForUser], "Puts text on the clipboard as Copy does, replacing what it held, with an HTML version and a web address when given, so that a paste into a page or another app gets it.", [
            AgentToolParameter("text", .string, required: true, "The plain text."),
            AgentToolParameter("html", .string, "The same content as HTML, which rich text fields paste."),
            AgentToolParameter("url", .string, "A web address the clipboard also holds as a link."),
        ]),
        // Plugin commands
        AgentTool("list_plugin_commands", .reads, [], "Lists a Persona's plugin commands: plugin, command id, title, whether it takes text, and where the menus show it (plugins_menu, tab_menu, space_menu, sidebar, palette).", [appPersona(required: false)]),
        AgentTool("run_plugin_command", .interacts, [.waitsForUser], "Runs a plugin's command as the user does: on a tab as its row's menu does, for a space as the space menu does, or on the front window's tab as the palette and the Plugins menu do.", [
            AgentToolParameter("plugin", .string, required: true, "The plugin's id from list_plugin_commands."),
            AgentToolParameter("command", .string, required: true, "The command's id."),
            tab(required: false, "A tab to run it on."), appSpace(required: false, "A space whose menu runs it."),
            AgentToolParameter("argument", .string, "Text for a command that takes text."),
            appPersona(required: false),
        ]),
        // Power
        AgentTool("set_keep_awake", .interacts, [.waitsForUser], "Keeps the Mac from idle sleep for your work, or lets it sleep as usual again. Turn it on before a long wait in which none of your calls runs, such as a watch_tab watch, a scheduled ping, or hand_to_user, so that the Mac does not sleep through it, and turn it off once you no longer wait. On holds until minutes pass, you turn it off, or your session ends or the user stops you, whether or not Keep Mac Awake While Agents Work is on in Settings; off also keeps that setting from counting your work until you turn it on again. The display may still sleep. The session's mode decides whether it asks.", [
            AgentToolParameter("on", .boolean, required: true, "true keeps the Mac awake; false lets it sleep as usual."),
            AgentToolParameter("minutes", .integer, "With on: how many minutes to keep it awake; until you turn it off or your session ends when left out.", minimum: 1),
            AgentToolParameter("reason", .string, "With on: what you wait for, in a few words in the user's language, which the user's card shows."),
        ]),
    ]

    static func appWindow() -> AgentToolParameter {
        AgentToolParameter("window", .string, required: true, "A window's handle from list_windows, such as win1.")
    }

    static func appSpace(required: Bool = true, _ description: String = "A space's handle from list_spaces or list_personas.") -> AgentToolParameter {
        AgentToolParameter("space", .string, required: required, description)
    }

    static func appFolder() -> AgentToolParameter {
        AgentToolParameter("folder", .string, required: true, "A folder's handle from list_sidebar.")
    }

    static func appFavorite(required: Bool = true) -> AgentToolParameter {
        AgentToolParameter("favorite", .string, required: required, "A grid pinned tab's handle from list_sidebar, such as v1.")
    }

    static func appPersona(required: Bool) -> AgentToolParameter {
        AgentToolParameter("persona", .string, required: required, required ? "The Persona, by unique name or ID from list_personas, among those the session's tab range reaches." : "The Persona, by unique name or ID from list_personas, among those the session's tab range reaches; the session's own when left out.")
    }
}
