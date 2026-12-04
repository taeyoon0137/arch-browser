// The network tools' browser side (docs/agents.md, Tools ▸ Network): the agents' request rules, kept for as long as their sessions run. On Chromium the browser process applies them to every request of a tab, from the start of each document, and of the service workers of its pages, and records what they matched. On WebKit a page script wraps each page's fetch and XMLHttpRequest from the start of its document, and content rules block every load a block rule without methods matches.
import ARCHEngine
import Agent
import AgentControl
import Combine
import Foundation

extension BrowserAgentHost: AgentNetworkHost {
    public func networkRules(of ownerID: UUID) -> [AgentNetworkRule] {
        session.agentNetwork.rules(of: ownerID)
    }

    public func setNetworkRules(_ rules: [AgentNetworkRule], of ownerID: UUID, isActive: @escaping @MainActor () -> Bool) async -> AgentNetworkApplication {
        await session.agentNetwork.set(rules, of: ownerID, isActive: isActive)
    }

    public func engineRequests(inTab tabID: UUID, clearing: Bool) -> [AgentJSON]? {
        guard let tab = session.allTabs.first(where: { $0.id == tabID }), tab.webContents.appliesRequestRules else { return nil }
        return tab.webContents.requestRecords(clearing: clearing).map(AgentNetworkRules.logEntry)
    }
}

/// The agents' request rules of one session's tabs. The session owns one. A tab whose engine applies request rules (`EngineWebContents.appliesRequestRules`) takes them as the engine's rules and no page script; on another tab the page script joins the tab's scripts after the plugins' (`PluginPages`), and the block rules go on as content rules.
@MainActor final class AgentNetworkRules {
    private weak var session: BrowserSession?
    private var owners: [UUID: (rules: [AgentNetworkRule], isActive: @MainActor () -> Bool)] = [:]
    /// The tabs whose pages run the rules' script, the content rules each WebKit tab has, and the engine's rules each Chromium tab's web contents has, so that a change reaches the tabs that lose rules too.
    private var scriptedTabs: Set<UUID> = []
    private var blockingRules: [UUID: String] = [:]
    private var engineRules: [UUID: (contents: ObjectIdentifier, rules: [EngineRequestRule])] = [:]
    private var tabsSubscription: AnyCancellable?
    /// Checks while rules exist whether their owners still run.
    private var ownerCheck: Timer?

    nonisolated init() {}

    func attach(to session: BrowserSession) {
        self.session = session
        // A tab that joins takes the rules' script with its other page scripts (`PluginPages`), and its content rules or the engine's rules here.
        tabsSubscription = session.$tabs.combineLatest(session.$favoriteTabs).sink { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.scheduleBlockingRules() } }
        }
    }

    func rules(of ownerID: UUID) -> [AgentNetworkRule] {
        owners[ownerID]?.rules ?? []
    }

    /// Replaces the owner's rules and applies every owner's rules to the tabs.
    func set(_ rules: [AgentNetworkRule], of ownerID: UUID, isActive: @escaping @MainActor () -> Bool) async -> AgentNetworkApplication {
        owners[ownerID] = rules.isEmpty ? nil : (rules, isActive)
        followOwners()
        let blocking = await apply()
        let tabs = session?.allTabs.filter { tab in rules.contains { Self.reaches($0, tab) } } ?? []
        return AgentNetworkApplication(tabs: tabs.count, blockingTabs: tabs.filter { blocking.contains($0.id) }.count)
    }

    /// The rules' page script for the tab, or none when no rule reaches it. A tab that takes the script is noted, so that a later change also reaches a tab that joined after the last one. A tab whose engine applies the rules takes them here instead, also after its engine changed, and no script, so that no request is handled twice.
    func pageScripts(for tab: Tab) -> [EnginePageScript] {
        if tab.webContents.appliesRequestRules {
            applyEngineRules(to: tab)
            return []
        }
        let rules = rules(reaching: tab)
        if !rules.isEmpty { scriptedTabs.insert(tab.id) }
        return rules.isEmpty ? [] : [EnginePageScript(world: AgentNetworkRule.pageWorld, source: Self.pageSource(rules), injectionTime: .documentStart, mainFrameOnly: true)]
    }

    // MARK: Applying

    private func rules(reaching tab: Tab) -> [AgentNetworkRule] {
        owners.values.flatMap(\.rules).filter { Self.reaches($0, tab) }
    }

    /// Whether the rule reaches the tab: its own tab, or a tab whose pages run in one of its Personas or private window sessions, in its spaces or the owner's agent tab. A private tab counts by its private window's session, never by the Persona it opened from. A site rule's script checks the page's host.
    static func reaches(_ rule: AgentNetworkRule, _ tab: Tab) -> Bool {
        if let tabID = rule.tabID { return tab.id == tabID }
        guard rule.personaIDs.contains(tab.privateSessionID ?? tab.personaID) else { return false }
        guard let spaceIDs = rule.spaceIDs else { return true }
        return tab.agentOwnerID == rule.ownerID || tab.spaceID.map(spaceIDs.contains) == true
    }

    /// Gives the tabs whose rules changed their page scripts again, for their next documents, runs the script in their current documents, and sets their content rules or the engine's rules. Returns the tabs where the engine blocks every load a block rule matches.
    private func apply() async -> Set<UUID> {
        guard let session else { return [] }
        let tabs = session.allTabs
        let reached = Set(tabs.filter { !$0.webContents.appliesRequestRules && !rules(reaching: $0).isEmpty }.map(\.id))
        let changed = reached.union(scriptedTabs)
        scriptedTabs = []
        session.refreshPageScripts(ofTabs: changed)
        for tab in tabs where changed.contains(tab.id) && !tab.webContents.appliesRequestRules {
            // The current document takes the rules at once; the script updates a page it already wrapped and wraps nothing where no rule reaches it.
            tab.webContents.executeJavaScript(Self.pageSource(rules(reaching: tab)), inWorld: AgentNetworkRule.pageWorld) { _ in }
        }
        return await applyBlockingRules()
    }

    /// Sets each tab's engine rules, or its content rules to the block rules that reach it, where they changed.
    @discardableResult private func applyBlockingRules() async -> Set<UUID> {
        guard let session else { return [] }
        var applied: Set<UUID> = []
        for tab in session.allTabs {
            if tab.webContents.appliesRequestRules {
                if applyEngineRules(to: tab).contains(where: { $0.action == .block }) { applied.insert(tab.id) }
                continue
            }
            let encoded = Self.blockingRules(rules(reaching: tab))
            guard blockingRules[tab.id] != encoded else {
                if encoded != nil { applied.insert(tab.id) }
                continue
            }
            blockingRules[tab.id] = encoded
            let didApply = await withCheckedContinuation { continuation in tab.webContents.setBlockingRules(encoded) { continuation.resume(returning: $0) } }
            if didApply, encoded != nil { applied.insert(tab.id) }
        }
        let open = Set(session.allTabs.map(\.id))
        blockingRules = blockingRules.filter { open.contains($0.key) }
        engineRules = engineRules.filter { open.contains($0.key) }
        return applied
    }

    /// Gives the tab's web contents the engine's form of the rules that reach it, where they changed, and returns them.
    @discardableResult private func applyEngineRules(to tab: Tab) -> [EngineRequestRule] {
        let rules = rules(reaching: tab).map(Self.engineRule)
        let contents = ObjectIdentifier(tab.webContents as AnyObject)
        if let current = engineRules[tab.id], current.contents == contents, current.rules == rules { return rules }
        engineRules[tab.id] = (contents, rules)
        tab.webContents.setRequestRules(rules)
        return rules
    }

    private func scheduleBlockingRules() {
        guard !owners.isEmpty || !blockingRules.isEmpty || !engineRules.isEmpty else { return }
        Task { await applyBlockingRules() }
    }

    /// Drops the rules of owners that ended, every two seconds while any rules exist.
    private func followOwners() {
        guard !owners.isEmpty else {
            ownerCheck?.invalidate()
            ownerCheck = nil
            return
        }
        guard ownerCheck == nil else { return }
        ownerCheck = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let ended = self.owners.filter { !$0.value.isActive() }.map(\.key)
                guard !ended.isEmpty else { return }
                ended.forEach { self.owners[$0] = nil }
                self.followOwners()
                Task { _ = await self.apply() }
            }
        }
    }

    // MARK: Scripts and content rules

    /// The rule as the engine applies it (`EngineRequestRule`), with the page hook's address pattern and site.
    static func engineRule(_ rule: AgentNetworkRule) -> EngineRequestRule {
        let action: EngineRequestRule.Action = switch rule.action {
        case .observe(let bodies): .observe(bodies: bodies)
        case .block: .block
        case .redirect(let target): .redirect(to: target)
        case .mock(let status, let headers, let body): .mock(status: status, headers: headers, body: body)
        case .modify(let set, let remove, let body): .modify(setHeaders: set, removeHeaders: remove, body: body)
        }
        return EngineRequestRule(id: rule.id, urlFilter: urlFilter(rule.urlPattern), site: rule.site, methods: rule.methods, action: action)
    }

    /// The block rules as content rules in WebKit's JSON format; nil for none. WebKit's content rules cannot tell methods apart, so the rules with methods stay with the page hook.
    static func blockingRules(_ rules: [AgentNetworkRule]) -> String? {
        let triggers: [[String: Any]] = rules.filter { $0.action == .block && $0.methods.isEmpty }.map { rule in
            var trigger: [String: Any] = ["url-filter": urlFilter(rule.urlPattern)]
            if let site = rule.site { trigger["if-domain"] = ["*" + site] }
            return ["trigger": trigger, "action": ["type": "block"]]
        }
        guard !triggers.isEmpty, let data = try? JSONSerialization.data(withJSONObject: triggers, options: [.sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// A content rule's regular expression for an address pattern: `*` matches any text, and a pattern without `*` matches the addresses that contain it.
    static func urlFilter(_ pattern: String) -> String {
        let escaped = pattern.split(separator: "*", omittingEmptySubsequences: false).map { part in
            part.map { character in "\\^$.+?()[]{}|".contains(character) ? "\\\(character)" : String(character) }.joined()
        }
        return pattern.contains("*") ? "^" + escaped.joined(separator: ".*") + "$" : escaped.joined()
    }

    /// A request the engine's rules matched, as `read_network_log` lists it, with the page hook's fields where they apply.
    static func logEntry(_ record: EngineRequestRecord) -> AgentJSON {
        var entry: [String: AgentJSON] = ["kind": .string("load"), "type": .string(record.resourceType), "method": .string(record.method), "url": .string(record.url),
                                          "time": .number((record.date.timeIntervalSince1970 * 1000).rounded()), "rules": .array(record.rules.map(AgentJSON.string))]
        if record.blocked { entry["blocked"] = .bool(true) }
        if record.mocked { entry["mocked"] = .bool(true) }
        if record.fromWorker { entry["fromWorker"] = .bool(true) }
        if let target = record.redirectedTo { entry["redirectedTo"] = .string(target) }
        if let status = record.status { entry["status"] = .number(Double(status)) }
        if !record.requestHeaders.isEmpty { entry["requestHeaders"] = .object(record.requestHeaders.mapValues(AgentJSON.string)) }
        if !record.responseHeaders.isEmpty { entry["responseHeaders"] = .object(record.responseHeaders.mapValues(AgentJSON.string)) }
        if let body = record.requestBody { entry["requestBody"] = .string(body) }
        if let body = record.responseBody { entry["responseBody"] = .string(body) }
        if let error = record.error { entry["error"] = .string(error) }
        return .object(entry)
    }

    /// The rules as the page hook reads them.
    static func ruleJSON(_ rules: [AgentNetworkRule]) -> String {
        let items: [[String: Any]] = rules.map { rule in
            var item: [String: Any] = ["id": rule.id, "url": rule.urlPattern, "methods": rule.methods, "action": rule.action.name]
            if let site = rule.site { item["site"] = site }
            switch rule.action {
            case .observe(let bodies): item["bodies"] = bodies
            case .block: break
            case .redirect(let target): item["redirect"] = target
            case .mock(let status, let headers, let body): item["status"] = status; item["headers"] = headers; item["body"] = body
            case .modify(let set, let remove, let body):
                item["set"] = set
                item["remove"] = remove
                if let body { item["body"] = body }
            }
            return item
        }
        let data = (try? JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])) ?? Data("[]".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// The script of the network world: it keeps the log `read_network_log` reads, and puts the hook into the page's own world through a script element, since the world's fetch is not the page's. A page whose Content Security Policy refuses inline scripts keeps its own fetch, and the log says the hook is missing.
    static func pageSource(_ rules: [AgentNetworkRule]) -> String {
        #"""
        (channel) => {
          const host = location.hostname.toLowerCase();
          const rules = \#(ruleJSON(rules)).filter((rule) => !rule.site || host === rule.site || host.endsWith("." + rule.site));
          const state = (globalThis.__archAgentNetwork ??= { log: [], hooked: false, injected: false });
          if (!rules.length && !state.injected) return "none";
          const eventName = "archagentnetwork" + Math.random().toString(36).slice(2);
          document.addEventListener(eventName, (event) => {
            if (event.detail === "ready") { state.hooked = true; return; }
            try { state.log.push(JSON.parse(event.detail)); } catch (error) {}
            if (state.log.length > 500) state.log.splice(0, state.log.length - 500);
          });
          const inject = () => {
            const script = document.createElement("script");
            script.textContent = "(window.__archAgentNetworkHook ? window.__archAgentNetworkHook.update : " + \#(jsString(pageHook)) + ")(" + JSON.stringify(rules) + ", " + JSON.stringify(eventName) + ");";
            (document.head || document.documentElement).appendChild(script);
            script.remove();
            state.injected = true;
          };
          if (document.documentElement) { inject(); return "injected"; }
          const observer = new MutationObserver(() => { if (document.documentElement) { observer.disconnect(); inject(); } });
          observer.observe(document, { childList: true });
          return "waiting";
        }
        """#
    }

    /// The hook in the page's world: it wraps fetch and XMLHttpRequest once and takes new rules through `update`.
    static let pageHook = #"""
    (initialRules, initialEvent) => {
      let rules = [], eventName = initialEvent;
      const escape = (text) => text.replace(/[.+?^${}()|[\]\\\/]/g, "\\$&");
      const compile = (list) => list.map((rule) => ({ ...rule, regex: rule.url.includes("*") ? new RegExp("^" + rule.url.split("*").map(escape).join(".*") + "$", "i") : new RegExp(escape(rule.url), "i") }));
      const update = (list, name) => { rules = compile(list); eventName = name; document.dispatchEvent(new CustomEvent(eventName, { detail: "ready" })); };
      Object.defineProperty(window, "__archAgentNetworkHook", { value: { update }, configurable: false, enumerable: false });
      const emit = (entry) => { try { document.dispatchEvent(new CustomEvent(eventName, { detail: JSON.stringify(entry) })); } catch (error) {} };
      const absolute = (url) => { try { return new URL(String(url), location.href).href; } catch (error) { return String(url); } };
      const clip = (text) => typeof text === "string" ? (text.length > 8192 ? text.slice(0, 8192) + "\u2026" : text) : undefined;
      const bodyText = (body) => body == null ? undefined : typeof body === "string" ? body : body instanceof URLSearchParams ? body.toString() : "[" + ((body.constructor && body.constructor.name) || typeof body) + "]";
      const plan = (url, method) => {
        const out = { ids: [], block: false, mock: null, redirect: null, set: {}, remove: [], body: undefined, bodies: false };
        for (const rule of rules) {
          if (!rule.regex.test(url) || (rule.methods.length && !rule.methods.includes(method.toUpperCase()))) continue;
          out.ids.push(rule.id);
          if (rule.action === "block") out.block = true;
          if (rule.action === "mock" && !out.mock) out.mock = rule;
          if (rule.action === "redirect" && !out.redirect) out.redirect = absolute(rule.redirect);
          if (rule.action === "modify") { Object.assign(out.set, rule.set || {}); out.remove.push(...(rule.remove || [])); if (rule.body !== undefined) out.body = rule.body; }
          if (rule.action === "observe" && rule.bodies) out.bodies = true;
        }
        out.changes = !!out.redirect || Object.keys(out.set).length > 0 || out.remove.length > 0 || out.body !== undefined;
        return out;
      };
      const removes = (p, name) => p.remove.concat(Object.keys(p.set)).some((n) => n.toLowerCase() === String(name).toLowerCase());
      const noBody = (status) => [101, 204, 205, 304].includes(status);

      const originalFetch = window.fetch;
      window.fetch = async function (input, init) {
        const isRequest = input instanceof Request;
        const p = plan(absolute(isRequest ? input.url : input), String((init && init.method) || (isRequest ? input.method : "GET")));
        if (!p.ids.length) return originalFetch.call(this, input, init);
        let request = new Request(input, init);
        const method = request.method, url = request.url;
        const entry = { kind: "fetch", method, url, time: Date.now(), rules: p.ids };
        if (p.block) { entry.blocked = true; emit(entry); throw new TypeError("Failed to fetch"); }
        if (p.mock) {
          entry.mocked = true; entry.status = p.mock.status; emit(entry);
          return new Response(noBody(p.mock.status) ? null : p.mock.body, { status: p.mock.status, headers: p.mock.headers });
        }
        if (p.changes) {
          try {
            const headers = new Headers(request.headers);
            for (const name of p.remove) headers.delete(name);
            for (const [name, value] of Object.entries(p.set)) headers.set(name, value);
            const hasBody = !["GET", "HEAD"].includes(method);
            const body = !hasBody ? undefined : p.body !== undefined ? p.body : await request.clone().arrayBuffer();
            request = new Request(p.redirect || url, { method, headers, body, credentials: request.credentials, cache: request.cache, redirect: request.redirect,
              referrer: request.referrer, referrerPolicy: request.referrerPolicy, integrity: request.integrity, keepalive: request.keepalive, signal: request.signal,
              mode: request.mode === "navigate" ? "same-origin" : request.mode });
            if (p.redirect) entry.redirectedTo = p.redirect;
          } catch (error) { entry.changeFailed = String(error); }
        }
        entry.requestHeaders = Object.fromEntries(request.headers);
        if (p.bodies && !["GET", "HEAD"].includes(method)) { try { entry.requestBody = clip(await request.clone().text()); } catch (error) {} }
        try {
          const response = await originalFetch.call(this, request);
          entry.status = response.status; entry.responseHeaders = Object.fromEntries(response.headers);
          if (p.bodies) { try { entry.responseBody = clip(await response.clone().text()); } catch (error) {} }
          emit(entry);
          return response;
        } catch (error) { entry.error = String(error); emit(entry); throw error; }
      };

      const XHR = XMLHttpRequest.prototype, open = XHR.open, send = XHR.send, setHeader = XHR.setRequestHeader;
      XHR.open = function (method, url, ...rest) {
        const target = absolute(url), p = plan(target, String(method));
        this.__archAgentNetwork = { method: String(method).toUpperCase(), url: target, plan: p, headers: {} };
        return open.call(this, method, p.redirect || url, ...rest);
      };
      XHR.setRequestHeader = function (name, value) {
        const info = this.__archAgentNetwork;
        if (info) { if (removes(info.plan, name)) return; info.headers[name] = String(value); }
        return setHeader.call(this, name, value);
      };
      XHR.send = function (body) {
        const info = this.__archAgentNetwork;
        if (!info || !info.plan.ids.length) return send.call(this, body);
        const p = info.plan, entry = { kind: "xhr", method: info.method, url: info.url, time: Date.now(), rules: p.ids, requestHeaders: info.headers };
        const finish = (fields, headers) => setTimeout(() => {
          for (const [name, value] of Object.entries(fields)) Object.defineProperty(this, name, { configurable: true, get: () => value });
          this.getAllResponseHeaders = () => Object.entries(headers).map(([n, v]) => n.toLowerCase() + ": " + v).join("\r\n");
          this.getResponseHeader = (name) => { const found = Object.keys(headers).find((n) => n.toLowerCase() === String(name).toLowerCase()); return found === undefined ? null : headers[found]; };
          this.dispatchEvent(new Event("readystatechange"));
          for (const type of [fields.status ? "load" : "error", "loadend"]) this.dispatchEvent(new ProgressEvent(type));
        });
        if (p.block) { entry.blocked = true; emit(entry); finish({ readyState: 4, status: 0 }, {}); return; }
        if (p.mock) {
          entry.mocked = true; entry.status = p.mock.status; emit(entry);
          const text = p.mock.body || "";
          finish({ readyState: 4, status: p.mock.status, statusText: "", responseText: text, response: this.responseType === "json" ? (() => { try { return JSON.parse(text); } catch (error) { return null; } })() : text, responseURL: info.url }, p.mock.headers || {});
          return;
        }
        if (p.redirect) entry.redirectedTo = p.redirect;
        for (const [name, value] of Object.entries(p.set)) setHeader.call(this, name, value);
        const sent = p.body !== undefined ? p.body : body;
        if (p.bodies) entry.requestBody = clip(bodyText(sent));
        this.addEventListener("loadend", () => {
          entry.status = this.status; entry.responseHeaders = this.getAllResponseHeaders();
          if (p.bodies && (this.responseType === "" || this.responseType === "text")) entry.responseBody = clip(this.responseText);
          emit(entry);
        });
        return send.call(this, sent);
      };
      update(initialRules, initialEvent);
    }
    """#

    /// Text as a JavaScript string literal.
    static func jsString(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }
}
