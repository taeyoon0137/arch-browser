// The settings, flags, site permissions, keychain, and data folder tools of the catalog (docs/agents.md, Tools ▸ Settings).
import Foundation

extension AgentToolCatalog {
    /// What the session's instructions say about these tools.
    static let settingsGuide = "list_settings lists every setting of Settings and flags:// with its key, pane, type, allowed values, and current value, and the buttons Settings offers; set_setting changes one by key as its control does, and run_settings_action presses one of those buttons. list_site_permissions, list_site_rules, list_site_search, and list_shortcuts read the structured settings, which set_site_permission, remove_site_permission, save_site_rule, remove_site_rule, save_site_search, remove_site_search, set_shortcut, and reset_shortcut change. list_keychain_items and read_keychain_item read the items Arch keeps in the Keychain, such as AI providers' API keys and plugins' secrets, and set_keychain_item and delete_keychain_item change them. data_folder says where Arch keeps its files and what each holds. list_ai_providers, save_ai_provider, and remove_ai_provider manage Settings ▸ AI ▸ Connections; the routes and sites where AI is off are settings. Changes follow the mode: Read Only does not offer them, Ask Before Acting asks the user, and Act in Agent Tabs and Always Allow make them without asking. When the user asks you to change a setting, do it with these tools rather than by editing Arch's files."

    public static let settingsTools: [AgentTool] = [
        AgentTool("list_settings", .reads, [], "Lists every setting of Settings and flags://: key, title, pane, type (toggle, choice, number, text, list, folder), allowed values, and current value, with the Persona's value for a per-Persona setting; then the buttons Settings offers, such as Relaunch and Check Now, with whether each is offered now. The running session's own mode and tab range are not settings here.", [
            AgentToolParameter("pane", .string, "Only the settings of panes whose name contains this, such as General, AI, or flags."), persona(),
        ]),
        AgentTool("set_setting", .interacts, [.waitsForUser], "Changes one setting by its key from list_settings, through the call its control in Settings makes. A toggle takes true or false, a choice one of its values, a number its digits, a list a JSON array of texts or one item per line, a folder its path. Without value, a setting that has a default goes back to it. The session's mode decides whether it asks.", [
            AgentToolParameter("key", .string, required: true, "The setting's key from list_settings."),
            AgentToolParameter("value", .string, "The new value as text; left out to go back to the default."),
            persona(),
        ]),
        AgentTool("run_settings_action", .interacts, [.waitsForUser, .destructive], "Presses a button of Settings from list_settings' actions: Relaunch after a language change, which quits and reopens Arch and so ends this session; Check Now for updates; Set as Default browser, which shows macOS's confirmation; Resume a feature's paused hooks; or Delete iCloud Data, which removes Arch's synced data and turns sync off.", [
            AgentToolParameter("action", .string, required: true, "The action's id from list_settings."),
            AgentToolParameter("feature", .string, "For resumeAIFeature: the feature's id from list_settings."),
        ]),
        AgentTool("list_site_permissions", .reads, [], "Lists a Persona's remembered answers to sites' permission requests, as Settings ▸ Websites ▸ Website Permissions shows them: site, permission (camera, microphone, geolocation, notifications, clipboard, midi, screenCapture, popups), and allow or deny.", [
            persona(),
        ]),
        AgentTool("set_site_permission", .interacts, [.waitsForUser], "Sets a site's answer for one permission in a Persona, as its row in Settings ▸ Websites ▸ Website Permissions does; for popups, allow lets the site open every pop-up window, deny blocks them all, even those the user's click opens, and forgetting the answer makes the site ask: a window the user's click opens opens, and any other waits until the user opens it.", [
            AgentToolParameter("site", .string, required: true, "The site's origin, such as https://example.com."),
            AgentToolParameter("permission", .choice(sitePermissionNames.filter { $0 != "screenCapture" }), required: true, "The permission."),
            AgentToolParameter("decision", .choice(["allow", "deny"]), required: true, "allow or deny."),
            persona(),
        ]),
        AgentTool("remove_site_permission", .interacts, [.waitsForUser, .destructive], "Forgets a site's remembered answer for one permission in a Persona, as Ask Next Time in Settings ▸ Websites ▸ Website Permissions does, so that the site asks again.", [
            AgentToolParameter("site", .string, required: true, "The site's origin from list_site_permissions."),
            AgentToolParameter("permission", .choice(sitePermissionNames), required: true, "The permission."),
            persona(),
        ]),
        AgentTool("list_site_rules", .reads, [], "Lists the site rules whose spaces the session's tab range reaches, as Settings ▸ Tabs & Appearance ▸ Where Sites Open shows them: rule id, site, Persona / Space, and whether links open in the space or in a new window.", []),
        AgentTool("save_site_rule", .interacts, [.waitsForUser], "Adds a site rule, or changes one by its id, as the rule sheet in Settings ▸ Tabs & Appearance ▸ Where Sites Open does: links to the site from other apps and other spaces open in the space.", [
            AgentToolParameter("site", .string, required: true, "A host, *. and a host for its subdomains too, or a web address whose path the rule covers."),
            AgentToolParameter("space", .string, required: true, "The space's name or id from list_spaces, within the session's tab range."),
            AgentToolParameter("window", .choice(["space", "newWindow"]), "space opens the link in the space's window, newWindow in a new window; space by default."),
            AgentToolParameter("rule", .string, "The id of the rule to change; left out to add one."),
        ]),
        AgentTool("remove_site_rule", .interacts, [.waitsForUser, .destructive], "Removes a site rule, as Settings ▸ Tabs & Appearance ▸ Where Sites Open does.", [
            AgentToolParameter("rule", .string, required: true, "The rule's id from list_site_rules."),
        ]),
        AgentTool("list_site_search", .reads, [], "Lists the site search shortcuts of Settings ▸ Search ▸ Site Search Shortcuts: id, keyword, name, and results address with %s for the query.", []),
        AgentTool("save_site_search", .interacts, [.waitsForUser], "Adds a site search shortcut, or changes one by its id, as Settings ▸ Search ▸ Site Search Shortcuts does: typing the keyword and a query in the address field searches the site.", [
            AgentToolParameter("keyword", .string, required: true, "The keyword, unique among the shortcuts."),
            AgentToolParameter("url", .string, required: true, "The results address with %s where the query goes."),
            AgentToolParameter("name", .string, "The site's name; the keyword when left out."),
            AgentToolParameter("shortcut", .string, "The id of the shortcut to change; left out to add one."),
        ]),
        AgentTool("remove_site_search", .interacts, [.waitsForUser, .destructive], "Removes a site search shortcut, as Settings ▸ Search ▸ Site Search Shortcuts does.", [
            AgentToolParameter("shortcut", .string, required: true, "The shortcut's id or keyword from list_site_search."),
        ]),
        AgentTool("list_shortcuts", .reads, [], "Lists the commands of the menu bar and the global shortcut with their keyboard shortcuts, as Settings ▸ Keyboard Shortcuts shows them: command id, menu, title, shortcut, default, and whether the user changed it.", []),
        AgentTool("set_shortcut", .interacts, [.waitsForUser], "Gives a command a keyboard shortcut, or none, as recording one in Settings ▸ Keyboard Shortcuts does. Write it as modifiers and a key joined by +, such as cmd+shift+k, ctrl+opt+space, or f5. A shortcut another command has is refused; free it first.", [
            AgentToolParameter("command", .string, required: true, "The command's id from list_shortcuts."),
            AgentToolParameter("shortcut", .string, "The shortcut; left out for none."),
        ]),
        AgentTool("reset_shortcut", .interacts, [.waitsForUser], "Gives a command its default shortcut back, as Settings ▸ Keyboard Shortcuts does, unless another command has it now.", [
            AgentToolParameter("command", .string, required: true, "The command's id from list_shortcuts."),
        ]),
        AgentTool("list_keychain_items", .reads, [], "Lists the items Arch keeps in the login keychain: AI providers' API keys, the secrets of the plugins of the Personas the session's tab range reaches, and the keys that seal agent.json, hooks.json, and the saved pages, with whether each is set when Arch knows without reading it.", []),
        AgentTool("read_keychain_item", .reads, [], "Reads one of Arch's keychain items through the store that keeps it; macOS may ask for the keychain password first.", [
            AgentToolParameter("item", .string, required: true, "The item's id from list_keychain_items."),
        ]),
        AgentTool("set_keychain_item", .interacts, [.waitsForUser], "Saves a value in one of Arch's keychain items, an AI provider's API key or a plugin's secret, through the store that keeps it, as Settings does.", [
            AgentToolParameter("item", .string, required: true, "The item's id from list_keychain_items."),
            AgentToolParameter("value", .string, required: true, "The value to save."),
        ]),
        AgentTool("delete_keychain_item", .interacts, [.waitsForUser, .destructive], "Deletes one of Arch's keychain items, an AI provider's API key or a plugin's secret, through the store that keeps it, as Settings does.", [
            AgentToolParameter("item", .string, required: true, "The item's id from list_keychain_items."),
        ]),
        AgentTool("data_folder", .reads, [], "Says where Arch's data folder is and what its main files hold.", []),
        AgentTool("list_ai_providers", .reads, [], "Lists the AI providers of Settings ▸ AI ▸ Connections as ai.json holds them: id, name, kind (http with format, baseURL, headers, and hasKey; or commandLine with executable, arguments, environment, output, runsWithoutTools, and agent), models (name, inputCharacterLimit, price, capabilities), and limits (concurrentRequests, requestsPerMinute). Keys are not listed; read_keychain_item reads them.", []),
        AgentTool("save_ai_provider", .interacts, [.waitsForUser], "Adds an AI provider, or changes one by its id, as the provider sheets of Settings ▸ AI ▸ Connections do. provider is a JSON object in list_ai_providers' form whose keys replace the provider's; preset adds Claude Code or Codex as the pane's presets do. An API key goes to the Keychain only. Models a provider no longer lists leave every route.", [
            AgentToolParameter("provider", .string, "A JSON object with any of name, kind, models, and limits, in list_ai_providers' form."),
            AgentToolParameter("preset", .choice(["claudeCode", "codex"]), "Starts from the pane's Claude Code or Codex preset."),
            AgentToolParameter("id", .string, "The id of the provider to change; left out to add one."),
            AgentToolParameter("key", .string, "An HTTP provider's API key, saved in the Keychain; empty removes the saved key."),
        ]),
        AgentTool("remove_ai_provider", .interacts, [.waitsForUser, .destructive], "Removes an AI provider with its key and takes its models out of every route, as the provider sheet's Remove does.", [
            AgentToolParameter("id", .string, required: true, "The provider's id or name from list_ai_providers."),
        ]),
    ]

    static let sitePermissionNames = ["camera", "microphone", "geolocation", "notifications", "clipboard", "midi", "screenCapture", "popups"]
}
