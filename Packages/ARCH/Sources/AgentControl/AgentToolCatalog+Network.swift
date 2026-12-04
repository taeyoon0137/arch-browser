// The network tools of the catalog (docs/agents.md, Tools ▸ Network).
import Foundation

extension AgentToolCatalog {
    /// What the session's instructions say about these tools.
    static let networkGuide = "read_network_log reads the requests of a tab's current page: its Resource Timing entries, the requests your network rules recorded, with headers, status, and, for an observe rule with bodies, the bodies: on Chromium every request of the tab and its pages' service workers, and on WebKit the fetch and XMLHttpRequest calls. add_network_rule observes, blocks, redirects, mocks, or changes the headers and body of the requests to addresses that match a pattern, in a tab or on a site in your tab range, from now until the session ends; list_network_rules and remove_network_rule manage your rules. On Chromium rules reach every request of a tab from the start of each page, navigations and subresources such as images and scripts included, and the requests of its pages' service workers; on WebKit they reach the requests the page's scripts send with fetch and XMLHttpRequest, and a block rule also blocks navigations and subresources unless it has methods. The mode decides each rule: Read Only does not offer them, Ask Before Acting asks the user, and Act in Agent Tabs and Always Allow add them without asking."

    /// Request observation and the session's request rules.
    public static let networkTools: [AgentTool] = [
        AgentTool("read_network_log", .reads, [], "Reads the requests of the tab's current page: each Resource Timing entry (address, initiator, timing, sizes, and status where the engine reports it), and the requests the session's network rules recorded since the page loaded, with method, address, request and response headers, status, the rules that applied, and, for an observe rule with bodies, the bodies, cut at 8 KB. On Chromium the engine records every request of the tab and its pages' service workers (kind load, with its type; rulesApplied is engine); on WebKit the page hook records the fetch and XMLHttpRequest calls (hooked says whether it runs).", [
            tab(required: true, "A tab's handle from list_tabs or list_sidebar."),
            AgentToolParameter("filter", .string, "Only addresses that contain this text."),
            AgentToolParameter("clear", .boolean, "Empty the recorded requests after reading them."),
        ]),
        AgentTool("add_network_rule", .interacts, [.waitsForUser], "Adds a rule for the requests to addresses that match url, in a tab or on a site and its subdomains in the session's tab range, that lasts until the session ends: observe records them, block fails them, redirect sends them to redirect_url, mock answers them with status, headers, and body without sending them, and modify sets headers, removes remove_headers, and replaces the body. It applies to the tab's or site's current pages at once and to their later pages. On Chromium it reaches every request of the tabs from the start of each page, navigations and subresources included, and the requests of their pages' service workers; on WebKit it reaches the requests the page's scripts send with fetch and XMLHttpRequest, and block also stops navigations and subresources unless the rule has methods. Headers the browser controls, such as Cookie, Host, and User-Agent, do not change.", [
            AgentToolParameter("url", .string, required: true, "The addresses, where * matches any text, such as https://api.example.com/*; one without * matches the addresses that contain it."),
            AgentToolParameter("action", .choice(["observe", "block", "redirect", "mock", "modify"]), required: true, "What the rule does."),
            tab(required: false, "A tab's handle from list_tabs or list_sidebar, for a rule of that tab."),
            AgentToolParameter("site", .string, "A site's host, such as example.com, for a rule of its pages in every tab in reach."),
            AgentToolParameter("methods", .list(nil), "Only these methods, such as POST; every method when absent."),
            AgentToolParameter("redirect_url", .string, "For redirect: the address requests go to instead."),
            AgentToolParameter("status", .integer, "For mock: the status, 200 by default.", minimum: 200, maximum: 599),
            AgentToolParameter("headers", .list(nil), "For mock, the response's headers; for modify, request headers to set. Each as Name: value."),
            AgentToolParameter("remove_headers", .list(nil), "For modify: names of request headers to remove."),
            AgentToolParameter("body", .string, "For mock, the response's body; for modify, the request's new body."),
            AgentToolParameter("bodies", .boolean, "For observe: also record request and response bodies."),
        ]),
        AgentTool("list_network_rules", .reads, [], "Lists the session's network rules: id, action, addresses, methods, and the tab or site."),
        AgentTool("remove_network_rule", .interacts, [.waitsForUser], "Removes one of the session's network rules, or all of them, from the open pages at once and from later pages.", [
            AgentToolParameter("rule", .string, "The rule's id from list_network_rules; every rule when absent."),
        ]),
    ]
}
