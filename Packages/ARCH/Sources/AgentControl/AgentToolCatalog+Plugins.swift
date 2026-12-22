// The plugin and web extension tools of the catalog (docs/agents.md, Tools ▸ Plugins from agents).
import Foundation

extension AgentToolCatalog {
    /// What the session's instructions say about the plugin tools.
    static let pluginGuide = "list_plugins lists the plugins and web extensions of a Persona in your tab range, with their switches, access, and settings. set_plugin_enabled, remove_plugin, set_plugin_private_windows, revoke_plugin_access, set_plugin_setting, allow_extension_on_site, run_extension_action, and install_web_store_extension change them as the user does in Settings ▸ Extensions and the site settings popover, as the mode allows: Read Only does not offer them, Ask Before Acting asks the user, and Act in Agent Tabs and Always Allow run them without asking. When the user asks you to turn off, remove, or install a plugin or extension, do it with these tools. On WebKit, the popup that run_extension_action opens comes back as a tab handle of yours: read and act in it with snapshot, read_text, click, and type, and close it with close_tab."

    /// Listing, switching, removing, access, settings, extension actions, and Web Store installs.
    public static let pluginTools: [AgentTool] = [
        AgentTool("list_plugins", .reads, [], "Lists the plugins and web extensions installed in a Persona, as Settings ▸ Extensions shows them: id, name, kind, version, on or off, whether it can be removed (built-in plugins only switch off), whether it is allowed in private windows and on which engines' private tabs it then runs (Chromium's private tabs run no web extensions), its granted permissions and sites, its Web Store id, its settings with their values (never a secret's), and any problem. With tab, it lists the plugins that run on that tab: its Persona's, or for a private tab its private window's.", [
            persona(), tab(required: false, "A tab's handle from list_tabs or list_sidebar, whose plugins to list instead of a Persona's."),
        ]),
        AgentTool("set_plugin_enabled", .interacts, [.waitsForUser], "Turns a plugin or web extension on or off as its switch in Settings ▸ Extensions does; both versions of a pair switch together, and turning one off ends any agent access it had. The session's mode decides whether it asks.", [
            plugin(), AgentToolParameter("enabled", .boolean, required: true, "true to turn it on, false to turn it off."), persona(),
        ]),
        AgentTool("remove_plugin", .interacts, [.waitsForUser, .destructive], "Removes a plugin or web extension, every version of it, from a Persona as Remove in Settings ▸ Extensions does: its files, storage, saved secrets, and any agent access it had go. Built-in plugins are not removed; turn them off. The session's mode decides whether it asks.", [
            plugin(), persona(),
        ]),
        AgentTool("set_plugin_private_windows", .interacts, [.waitsForUser], "Sets Allow in Private Windows for a plugin or web extension: whether it also runs in the private windows opened from its Persona. A web extension runs there on the engines that run it: on WebKit tabs with storage that lasts until the private session closes, and on Chromium tabs with the Persona's extension storage, unless its manifest keeps it out of private windows.", [
            plugin(), AgentToolParameter("allowed", .boolean, required: true, "true to run it in private windows too."), persona(),
        ]),
        AgentTool("revoke_plugin_access", .interacts, [.waitsForUser], "Takes one granted site pattern or permission from a plugin or web extension, as Settings ▸ Extensions does. Give one of site (a pattern from list_plugins) or permission (a name from list_plugins).", [
            plugin(),
            AgentToolParameter("site", .string, "A granted site pattern, such as https://*.example.com/*."),
            AgentToolParameter("permission", .string, "A granted permission's name."),
            persona(),
        ]),
        AgentTool("allow_extension_on_site", .interacts, [.waitsForUser], "Allows a web extension to run on a tab's site where it waits for access, as Allow on This Site in the site settings popover does.", [
            plugin(), tab(required: true, "A tab's handle from list_tabs or list_sidebar."),
        ]),
        AgentTool("run_extension_action", .interacts, [.waitsForUser], "Runs a web extension's toolbar action on a tab, as its row in the site settings popover does. On WebKit, a popup the action opens comes back as popup, a tab handle of yours that Arch keeps out of the user's sight, which snapshot, read_text, screenshot, click, type, press, and select_option read and act in, and close_tab closes; one that opens within \(AgentLimits.toolWaitSeconds) seconds after the call returned is yours too, and a later result names its handle as an extensionPopupOpened event. It closes when your session ends, and when your tab range no longer reaches the tab, the tab closes, or the extension is turned off or removed, which an extensionPopupClosed event tells you. A popup the user opens from the action is the user's. On Chromium the popup shows for the user.", [
            plugin(), tab(required: true, "A tab's handle from list_tabs or list_sidebar."),
        ]),
        AgentTool("set_plugin_setting", .interacts, [.waitsForUser], "Sets one of a plugin's settings, as its row in Settings ▸ Extensions does: a toggle takes true or false, a number its digits, a choice one of its choices, text and secrets their text. Without value, the setting goes back to its default.", [
            plugin(),
            AgentToolParameter("setting", .string, required: true, "The setting's key from list_plugins."),
            AgentToolParameter("value", .string, "The new value as text; left out to clear it."),
            persona(),
        ]),
        AgentTool("install_web_store_extension", .interacts, [.waitsForUser], "Downloads a web extension from the Web Store and installs it enabled in a Persona, granted what it asks for, as installing it from Settings ▸ Extensions ▸ Web Store does; installing a newer version updates it.", [
            AgentToolParameter("extension", .string, required: true, "The extension's 32-letter Web Store id, or its store page's address."),
            persona(),
        ]),
    ]

    static func plugin() -> AgentToolParameter {
        AgentToolParameter("plugin", .string, required: true, "The plugin's id or name from list_plugins.")
    }

    static func persona() -> AgentToolParameter {
        AgentToolParameter("persona", .string, "The Persona, by unique name or ID from list_personas, among those the session's tab range reaches; the session's own when left out.")
    }
}
