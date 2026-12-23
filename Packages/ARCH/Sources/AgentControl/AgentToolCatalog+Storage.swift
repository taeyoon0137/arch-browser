// The cookie and site storage tools of the catalog (docs/agents.md, Tools ▸ Cookies and storage).
import Foundation

extension AgentToolCatalog {
    /// What the session's instructions say about these tools.
    static let storageGuide = "list_persona_cookies reads the cookies a Persona in your tab range keeps, HttpOnly ones included, for one site or all, with no tab needed, and export_cookies returns them as JSON or writes them to a file. set_persona_cookie, delete_persona_cookies, copy_cookies, and import_cookies change a Persona's cookies for any domain; the Persona's engines share them. read_site_storage reads a tab's localStorage or sessionStorage; set_site_storage and clear_site_storage change it and clear IndexedDB, Cache Storage, and service workers through the tab's page. clear_site_data clears a site's cookies and all its stored data in a Persona as History ▸ Clear Site Data… does, and clear_http_cache empties a Persona's HTTP cache. The mode decides each change: Read Only does not offer them, Ask Before Acting asks the user, and Act in Agent Tabs and Always Allow run them without asking."

    /// Cookies of a Persona by site, their export and import, a site's storage, and site data clearing.
    public static let storageTools: [AgentTool] = [
        AgentTool("list_persona_cookies", .reads, [], "Lists the cookies a Persona keeps, HttpOnly ones included, with their flags and expiry, without a tab: those a site receives (the site, its subdomains, and its parent domains' domain cookies) or every cookie. Both engines of a Persona share its cookies.", [
            site(required: false), AgentToolParameter("name", .string, "Only cookies with this name."), persona(),
        ]),
        AgentTool("set_persona_cookie", .interacts, [.waitsForUser], "Stores a cookie for any domain in a Persona, or changes the one with the same name, domain, and path. Both engines of the Persona get it.", [
            AgentToolParameter("name", .string, required: true, "The cookie's name."),
            AgentToolParameter("value", .string, required: true, "The cookie's value."),
            AgentToolParameter("domain", .string, required: true, "The cookie's domain: a host, such as example.com, for a host-only cookie, or .example.com for a domain cookie its subdomains also receive."),
            AgentToolParameter("path", .string, "/ by default."),
            AgentToolParameter("expires", .string, "When it expires, as an ISO 8601 date or seconds since 1970; a session cookie when absent."),
            AgentToolParameter("secure", .boolean, "Send it only over https."),
            AgentToolParameter("http_only", .boolean, "Hide it from page scripts."),
            AgentToolParameter("same_site", .choice(["unspecified", "no_restriction", "lax", "strict"]), "Its SameSite policy; unspecified by default."),
            persona(),
        ]),
        AgentTool("delete_persona_cookies", .interacts, [.waitsForUser, .destructive], "Deletes cookies from every engine of a Persona: those a site receives, or those of one exact domain, optionally only with a name or path.", [
            site(required: false),
            AgentToolParameter("domain", .string, "Only cookies of exactly this domain, such as .example.com or www.example.com."),
            AgentToolParameter("name", .string, "Only cookies with this name."),
            AgentToolParameter("path", .string, "Only cookies with this path."),
            persona(),
        ]),
        AgentTool("copy_cookies", .interacts, [.waitsForUser], "Copies the cookies a site receives, its subdomains' and its parent domains' domain cookies included, from one Persona to another, or to another site, whose domain then takes the site's place in each cookie's domain; a parent domain's cookie becomes a domain cookie of the other site. Cookies the target holds with the same name, domain, and path are replaced.", [
            site(required: true, "The site whose cookies are copied, such as example.com."),
            AgentToolParameter("to_site", .string, "The site the cookies go to; the same site when absent."),
            AgentToolParameter("from_persona", .string, "The Persona the cookies come from, by unique name or ID from list_personas. Defaults to the session's own store."),
            AgentToolParameter("to_persona", .string, "The Persona the cookies go to, by unique name or ID from list_personas. Defaults to the session's own store."),
        ]),
        AgentTool("export_cookies", .reads, [.waitsForUser, .mayWrite], "Returns a Persona's cookies, for one site or all, as a JSON array of objects with name, value, domain, path, expires (ISO 8601 or null), secure, httpOnly, and sameSite, which import_cookies reads. With path, it also writes the JSON to that file, which the mode decides as a change.", [
            site(required: false), AgentToolParameter("path", .string, "A file to write the JSON to; ~ stands for the home folder."), persona(),
        ]),
        AgentTool("import_cookies", .interacts, [.waitsForUser], "Stores cookies from JSON in a Persona: an array of objects with name, value, and domain, and optionally path, expires (ISO 8601 or seconds since 1970) or expirationDate (seconds), secure, httpOnly, and sameSite, as export_cookies and common cookie exports write them. Cookies with the same name, domain, and path are replaced. Give json or path.", [
            AgentToolParameter("json", .string, "The JSON text."),
            AgentToolParameter("path", .string, "A file that holds the JSON; ~ stands for the home folder."),
            persona(),
        ]),
        AgentTool("read_site_storage", .reads, [], "Reads the localStorage or sessionStorage of the tab's page, all keys or one.", [
            tab(required: true, "A tab's handle from list_tabs or list_sidebar."), area(), AgentToolParameter("key", .string, "Only this key."),
        ]),
        AgentTool("set_site_storage", .interacts, [.waitsForUser], "Sets a key of the tab's page's localStorage or sessionStorage, or removes the key when value is absent.", [
            tab(required: true, "A tab's handle from list_tabs or list_sidebar."), area(),
            AgentToolParameter("key", .string, required: true, "The key."),
            AgentToolParameter("value", .string, "The value; the key is removed when absent."),
        ]),
        AgentTool("clear_site_storage", .interacts, [.waitsForUser, .destructive], "Clears what the tab's page's origin stores, through the page: localStorage, sessionStorage, IndexedDB databases, Cache Storage caches, and service worker registrations, those listed or all of them. Cookies and the HTTP cache stay; use delete_persona_cookies, clear_site_data, or clear_http_cache for them.", [
            tab(required: true, "A tab's handle from list_tabs or list_sidebar."),
            AgentToolParameter("kinds", .list(["local_storage", "session_storage", "indexeddb", "cache_storage", "service_workers"]), "What to clear; all of them when absent."),
        ]),
        AgentTool("clear_site_data", .interacts, [.waitsForUser, .destructive], "Clears a site's data in a Persona as History ▸ Clear Site Data… does: the cookies the site and its subdomains receive from every engine, then each engine's local storage, IndexedDB, caches, and service workers for its origins, then reloads the Persona's tabs of the site. Give site, or tab for the tab's site and Persona.", [
            site(required: false), tab(required: false, "A tab whose site and Persona to clear."), persona(),
        ]),
        AgentTool("clear_http_cache", .interacts, [.waitsForUser], "Empties a Persona's HTTP cache, in memory and on disk, for every site, in each engine running for it, as Empty Caches and Reload does for the page's engine.", [
            persona(),
        ]),
    ]

    static func site(required: Bool, _ description: String = "A site's host, such as example.com; every site when absent.") -> AgentToolParameter {
        AgentToolParameter("site", .string, required: required, description)
    }

    static func area() -> AgentToolParameter {
        AgentToolParameter("area", .choice(["local", "session"]), "localStorage (local, the default) or sessionStorage (session).")
    }
}
