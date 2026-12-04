// Network tools (docs/agents.md, Tools ▸ Network): an agent reads the requests of a tab in reach, and adds rules that observe, block, redirect, mock, or change the requests of a tab or of a site in its tab range for as long as its session runs.
// Rules work in the page: a script wraps the page's fetch and XMLHttpRequest from the start of each document, so they reach the requests the page's scripts send, on both engines. The engine also blocks every load a block rule matches, navigations and subresources included: WebKit with a content rule list, and Chromium in the browser process, which also reports what it blocked. The mode alone decides each rule: Read Only reads only, Ask Before Acting asks once on its card, and Act in Agent Tabs and Always Allow add it at once.
import AgentControl
import Foundation

/// A rule an agent added for the requests of a tab or a site.
public struct AgentNetworkRule: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        /// Records the requests, with their bodies when `bodies` holds.
        case observe(bodies: Bool)
        case block
        /// Sends the request to another address.
        case redirect(to: String)
        /// Answers the request with this response, sending nothing.
        case mock(status: Int, headers: [String: String], body: String)
        /// Sets and removes request headers, and replaces the body when `body` is given.
        case modify(setHeaders: [String: String], removeHeaders: [String], body: String?)

        public var name: String {
            switch self {
            case .observe: "observe"
            case .block: "block"
            case .redirect: "redirect"
            case .mock: "mock"
            case .modify: "modify"
            }
        }
    }

    /// Short and unique among its owner's rules, as n1.
    public var id: String
    /// The session or grant that added it.
    public var ownerID: UUID
    /// A tab rule's tab.
    public var tabID: UUID?
    /// A site rule's host, whose subdomains it also covers.
    public var site: String?
    /// The Personas, or the private window's session, whose tabs a site rule reaches.
    public var personaIDs: [UUID]
    /// The spaces a site rule's tabs must be in, besides the owner's agent tabs; nil for every space of its Personas.
    public var spaceIDs: [UUID]?
    /// A pattern of addresses where `*` matches any text; one without `*` matches the addresses that contain it.
    public var urlPattern: String
    /// The methods it applies to, uppercased; every method when empty.
    public var methods: [String]
    public var action: Action

    public init(id: String, ownerID: UUID, tabID: UUID?, site: String?, personaIDs: [UUID], spaceIDs: [UUID]?, urlPattern: String, methods: [String], action: Action) {
        self.id = id
        self.ownerID = ownerID
        self.tabID = tabID
        self.site = site
        self.personaIDs = personaIDs
        self.spaceIDs = spaceIDs
        self.urlPattern = urlPattern
        self.methods = methods
        self.action = action
    }
}

/// Where a change of rules took effect.
public struct AgentNetworkApplication: Equatable, Sendable {
    /// The open tabs whose pages run the owner's rules.
    public var tabs: Int
    /// Of those, the tabs where the engine also blocks every load a block rule matches: Chromium's browser process, or WebKit's content rules.
    public var blockingTabs: Int

    public init(tabs: Int, blockingTabs: Int) {
        self.tabs = tabs
        self.blockingTabs = blockingTabs
    }
}

/// The browser's side of the network tools, which keeps each owner's rules for as long as the owner is active and applies them to the tabs they reach, open now or later.
@MainActor public protocol AgentNetworkHost: AnyObject {
    func networkRules(of ownerID: UUID) -> [AgentNetworkRule]
    /// Replaces the owner's rules and applies them to the tabs they reach, from each page's next document on and to its current one at once. The rules end once `isActive` no longer holds.
    func setNetworkRules(_ rules: [AgentNetworkRule], of ownerID: UUID, isActive: @escaping @MainActor () -> Bool) async -> AgentNetworkApplication
    /// The requests the rules matched in the tab's current document and its pages' service workers, as `read_network_log` lists them, oldest first, when the tab's engine applies the rules itself; nil when a page hook applies them. `clearing` empties the engine's list after reading.
    func engineRequests(inTab tabID: UUID, clearing: Bool) -> [AgentJSON]?
}

extension AgentNetworkHost {
    /// A host whose engines apply no rules themselves.
    public func engineRequests(inTab tabID: UUID, clearing: Bool) -> [AgentJSON]? { nil }
}

extension AgentNetworkRule {
    /// The world of the rules' page script, which also keeps the log `read_network_log` reads.
    public static let pageWorld = "arch.agent.network"
}

extension AgentToolHost {

    /// Runs a network tool. A tab is one the client may read, a site rule reaches the Personas in its tab range, and the mode decides each change.
    func networkTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        if name == "read_network_log" { return await readNetworkLog(arguments, client, state: state) }
        guard let network = host as? AgentNetworkHost else { return Self.notAvailable("This build of Arch cannot change requests.") }
        let rules = network.networkRules(of: client.id)
        switch name {
        case "list_network_rules":
            return Outcome(result: networkRuleList(rules, state: state))
        case "remove_network_rule":
            let id = arguments["rule"]?.stringValue
            guard id == nil || rules.contains(where: { $0.id == id }) else {
                return Self.error("ruleNotFound", "This session has no network rule \(id ?? ""). Call list_network_rules for its rules.")
            }
            let sentence = id.map { "Remove the network rule \($0)" } ?? "Remove every network rule"
            let shown = id.map { localized("Remove the network rule \($0)") } ?? localized("Remove every network rule")
            let decision: AgentActivityEntry.Decision?
            switch await approveAppChange(client, sentence: sentence, shown: shown, box: box) {
            case .refused(let outcome): return outcome
            case .allowed(let answer): decision = answer
            }
            let kept = rules.filter { id != nil && $0.id != id }
            _ = await network.setNetworkRules(kept, of: client.id, isActive: isActive(client))
            // The rules changed, so the result goes back even when the turn ended meanwhile.
            return Outcome(result: AgentToolResult(status: .ok, text: id.map { "Removed the network rule \($0)." } ?? "Removed every network rule of this session.",
                                                   structured: ["removed": .number(Double(rules.count - kept.count))]), step: sentence, shownStep: shown, decision: decision)
        default:
            break
        }

        // add_network_rule
        guard let pattern = arguments["url"]?.stringValue, !pattern.isEmpty, let actionName = arguments["action"]?.stringValue else {
            return Self.error("invalidArguments", "add_network_rule needs url and action.")
        }
        let action: AgentNetworkRule.Action
        switch actionName {
        case "observe": action = .observe(bodies: arguments["bodies"] == .bool(true))
        case "block": action = .block
        case "redirect":
            guard let target = arguments["redirect_url"]?.stringValue, URL(string: target) != nil else { return Self.error("invalidArguments", "A redirect needs redirect_url.") }
            action = .redirect(to: target)
        case "mock":
            let status = arguments["status"].flatMap(Self.integer) ?? 200
            guard (200...599).contains(status) else { return Self.error("invalidArguments", "status takes 200 to 599.") }
            action = .mock(status: status, headers: Self.headers(arguments["headers"]), body: arguments["body"]?.stringValue ?? "")
        case "modify":
            let set = Self.headers(arguments["headers"]), remove = Self.strings(arguments["remove_headers"]) ?? []
            guard !set.isEmpty || !remove.isEmpty || arguments["body"] != nil else { return Self.error("invalidArguments", "A modify rule needs headers, remove_headers, or body.") }
            action = .modify(setHeaders: set, removeHeaders: remove, body: arguments["body"]?.stringValue)
        default:
            return Self.error("invalidArguments", "action takes observe, block, redirect, mock, or modify.")
        }
        var tabID: UUID?, site: String?, handle: String?
        if let given = arguments["tab"]?.stringValue {
            switch readableTab(given, client, state: state) {
            case .value(let resolved): (tabID, handle) = (resolved.0.id, resolved.1)
            case .outcome(let failure): return failure
            }
        } else if let given = arguments["site"]?.stringValue, !given.isEmpty {
            site = Self.host(of: given)
        } else {
            return Self.error("invalidArguments", "add_network_rule needs tab or site.")
        }
        let personaIDs = client.privateSessionID.map { [$0] } ?? allowedPersonas(for: client).map(\.id)
        var spaceIDs: [UUID]?
        if client.session != nil, client.privateSessionID == nil, client.tabRange == .space { spaceIDs = [client.spaceID] } else { spaceIDs = client.grantScope?.spaceIDs.map { Array($0) } }
        let number = (rules.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1
        let rule = AgentNetworkRule(id: "n\(number)", ownerID: client.id, tabID: tabID, site: site, personaIDs: personaIDs, spaceIDs: spaceIDs,
                                    urlPattern: pattern, methods: (Self.strings(arguments["methods"]) ?? []).map { $0.uppercased() }, action: action)
        let place = handle ?? site ?? ""
        let sentence = "\(actionName.capitalized) requests to \(pattern) in \(place)"
        let shown = localized("Change requests to \(pattern) in \(place)")
        let decision: AgentActivityEntry.Decision?
        switch await approveAppChange(client, sentence: sentence, shown: shown, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        let applied = await network.setNetworkRules(rules + [rule], of: client.id, isActive: isActive(client))
        // The rules changed, so the result goes back even when the turn ended meanwhile.
        var text = "Added the network rule \(rule.id): \(actionName) requests to \(pattern) in \(place). It runs in \(applied.tabs) open tab\(applied.tabs == 1 ? "" : "s") now, and in \(site == nil ? "the tab's" : "the site's") later pages, until the session ends or remove_network_rule removes it."
        text += " On Chromium it reaches every request of these tabs, navigations, images, and scripts included, from the start of each page, and the requests of their pages' service workers; on WebKit it reaches the requests page scripts send with fetch and XMLHttpRequest"
        text += action == .block ? (applied.blockingTabs > 0 ? ", and the engine blocks every load it matches in \(applied.blockingTabs == applied.tabs ? "these tabs" : "\(applied.blockingTabs) of these tabs")." : ", and WebKit could not take it as a blocking rule, so it does not block navigations, images, scripts, or other loads the page does not send with fetch or XMLHttpRequest (WebKit's content rules cannot tell methods apart).") : "."
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: ["rule": .string(rule.id), "tabs": .number(Double(applied.tabs)), "blockingTabs": .number(Double(applied.blockingTabs))]),
                       step: sentence, shownStep: shown, decision: decision)
    }

    /// read_network_log: the page's Resource Timing entries, and the requests the rules recorded, of the tab's current document.
    private func readNetworkLog(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState) async -> Outcome {
        let tab: AgentTabInfo, handle: String
        switch readableTab(arguments["tab"]?.stringValue ?? "", client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        let filter = Self.jsString(arguments["filter"]?.stringValue ?? "")
        let clears = arguments["clear"] == .bool(true)
        let source = """
        (channel) => {
          const limit = 200, filter = \(filter).toLowerCase();
          const keep = (url) => !filter || String(url).toLowerCase().includes(filter);
          const state = globalThis.__archAgentNetwork;
          const resources = performance.getEntriesByType("resource").filter((e) => keep(e.name)).slice(-limit).map((e) => ({
            url: e.name, initiator: e.initiatorType, start: Math.round(e.startTime), duration: Math.round(e.duration),
            transferSize: e.transferSize, bodySize: e.encodedBodySize, status: e.responseStatus }));
          const requests = state ? state.log.filter((e) => keep(e.url)).slice(-limit) : [];
          if (\(clears) && state) state.log = [];
          return JSON.stringify({ page: location.href, hooked: !!(state && state.hooked), requests, resources });
        }
        """
        guard case .success(let pageText?)? = await pageEvaluate(source, in: tab.id, world: AgentNetworkRule.pageWorld) else {
            return Self.error("scriptFailed", "\(handle) has no document Arch can read requests in.")
        }
        let engineRequests = (host as? AgentNetworkHost)?.engineRequests(inTab: tab.id, clearing: clears)
        let text = engineRequests.map { Self.mergingEngineRequests($0, into: pageText, filter: arguments["filter"]?.stringValue ?? "") } ?? pageText
        let limited = Self.limited(text)
        let summary = (try? AgentJSON.decode(Data(text.utf8))).map { json -> String in
            let requests = (json["requests"]).flatMap { if case .array(let items) = $0 { items.count } else { nil } } ?? 0
            let resources = (json["resources"]).flatMap { if case .array(let items) = $0 { items.count } else { nil } } ?? 0
            return "\(requests) recorded requests and \(resources) Resource Timing entries"
        } ?? "The requests"
        return Outcome(result: AgentToolResult(status: .ok, text: "\(summary) of \(handle)'s current page:\n" + AgentUntrusted.wrap(limited, url: tab.url ?? URL(string: "about:blank")!),
                                               structured: ["tab": .string(handle), "log": .string(limited)]), site: tab.url.flatMap(AgentActivityEntry.site(of:)))
    }

    /// The page's log with the requests the engine recorded as its requests, by time, keeping the last 200 that `filter` keeps, and `rulesApplied` set to `engine` in place of `hooked`: a tab whose engine applies the rules runs no page hook, so no request appears twice.
    static func mergingEngineRequests(_ recorded: [AgentJSON], into pageText: String, filter: String) -> String {
        guard case .object(var log)? = try? AgentJSON.decode(Data(pageText.utf8)) else { return pageText }
        log["hooked"] = nil
        log["rulesApplied"] = .string("engine")
        let needle = filter.lowercased()
        let kept = recorded.filter { entry in needle.isEmpty || (entry["url"]?.stringValue?.lowercased().contains(needle) ?? false) }
        let requests: [AgentJSON] = if case .array(let items)? = log["requests"] { items } else { [] }
        let time: (AgentJSON) -> Double = { if case .number(let value)? = $0["time"] { value } else { 0 } }
        let merged = (requests + kept).enumerated().sorted { (time($0.element), $0.offset) < (time($1.element), $1.offset) }.map(\.element)
        log["requests"] = .array(Array(merged.suffix(200)))
        guard let data = try? AgentJSON.object(log).encoded() else { return pageText }
        return String(decoding: data, as: UTF8.self)
    }

    /// The owner's rules as text and as `structured`.
    private func networkRuleList(_ rules: [AgentNetworkRule], state: AgentGrantState) -> AgentToolResult {
        guard !rules.isEmpty else { return AgentToolResult(status: .ok, text: "This session has no network rules.", structured: ["rules": []]) }
        let rows: [(String, AgentJSON)] = rules.map { rule in
            let place = rule.tabID.map { state.handles.tabs.handle(for: $0) } ?? rule.site ?? ""
            var line = "\(rule.id): \(rule.action.name) \(rule.urlPattern) in \(place)"
            if !rule.methods.isEmpty { line += " (\(rule.methods.joined(separator: ", ")))" }
            switch rule.action {
            case .redirect(let target): line += " to \(target)"
            case .mock(let status, _, _): line += " with status \(status)"
            case .modify(let set, let remove, let body): line += " setting \(set.keys.sorted().joined(separator: ", ")), removing \(remove.joined(separator: ", "))\(body == nil ? "" : ", with a new body")"
            case .observe(let bodies): if bodies { line += " with bodies" }
            case .block: break
            }
            return (line, .object(["id": .string(rule.id), "action": .string(rule.action.name), "url": .string(rule.urlPattern), "place": .string(place),
                                   "methods": .array(rule.methods.map(AgentJSON.string))]))
        }
        return AgentToolResult(status: .ok, text: "Network rules of this session:\n" + rows.map(\.0).joined(separator: "\n"), structured: ["rules": .array(rows.map(\.1))])
    }

    /// While the rules of the call's owner last: an in-app session's until it ends, a plugin's while its grant holds, and an outside client's until it removes them or Arch quits.
    private func isActive(_ client: AgentToolClient) -> @MainActor () -> Bool {
        if let session = client.inAppSession { return { [weak session] in session.map { !$0.hasEnded } ?? false } }
        if let current = client.pluginIsCurrent { return current }
        return { true }
    }

    /// Headers given as "Name: value" lines.
    static func headers(_ value: AgentJSON?) -> [String: String] {
        var headers: [String: String] = [:]
        for line in strings(value) ?? [] {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return headers
    }
}
