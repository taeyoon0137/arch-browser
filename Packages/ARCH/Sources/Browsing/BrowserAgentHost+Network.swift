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
    private var scriptedTabs: [UUID: (contents: ObjectIdentifier, rules: [AgentNetworkRule])] = [:]
    private var blockingRules: [ObjectIdentifier: String] = [:]
    private var installing: [ObjectIdentifier: (generation: UUID, encoded: String?, task: Task<Bool, Never>)] = [:]
    private var scheduled = false
    private var sharedLists: [ObjectIdentifier: Set<UUID>] = [:]
    private var engineRules: [UUID: (contents: ObjectIdentifier, rules: [EngineRequestRule])] = [:]
    private var tabsSubscription: AnyCancellable?
    /// Checks while rules exist whether their owners still run.
    private var ownerCheck: Timer?

    nonisolated init() {}

    func attach(to session: BrowserSession) {
        self.session = session
        // A tab that joins takes the rules' script with its other page scripts (`PluginPages`), and its content rules or the engine's rules here.
        tabsSubscription = session.$tabs.combineLatest(session.$favoriteTabs).sink { [weak self] _, _ in
            MainActor.assumeIsolated { self?.scheduleRefresh() }
        }
    }

    func rules(of ownerID: UUID) -> [AgentNetworkRule] {
        owners[ownerID]?.rules ?? []
    }

    /// Replaces the owner's rules and applies every owner's rules to the tabs.
    func set(_ rules: [AgentNetworkRule], of ownerID: UUID, isActive: @escaping @MainActor () -> Bool) async -> AgentNetworkApplication {
        owners[ownerID] = rules.isEmpty ? nil : (rules, isActive)
        followOwners()
        await apply()
        // add_network_rule appends the new rule. Removal ignores the application counts.
        guard let rule = rules.last, owners[ownerID]?.rules.contains(rule) == true else {
            return AgentNetworkApplication(tabs: 0, blockingTabs: 0)
        }
        let current = session?.allTabs ?? []
        let tabs = current.filter { Self.reaches(rule, $0) }
        let groups = Dictionary(grouping: current.filter { $0.isLoaded && !$0.webContents.appliesRequestRules }) { $0.webContents.pageScriptListID }
        let blocked = tabs.count { tab in
            guard rule.action == .block, tab.isLoaded else { return false }
            if tab.webContents.appliesRequestRules {
                return engineRules[tab.id]?.contents == ObjectIdentifier(tab.webContents)
                    && engineRules[tab.id]?.rules.contains(Self.engineRule(rule)) == true
            }
            let list = tab.webContents.pageScriptListID
            guard rule.methods.isEmpty, let installed = blockingRules[list] else { return false }
            return installed == blockingRules(ofSharing: groups[list] ?? [])
        }
        // `pageScripts(for:)` leaves these rules out of the scripts of later pages.
        let currentPageOnly = rule.action == .block && rule.methods.isEmpty ? 0 : tabs.count { tab in
            tab.isLoaded && !tab.webContents.appliesRequestRules && (groups[tab.webContents.pageScriptListID] ?? []).contains { !Self.reaches(rule, $0) }
        }
        return AgentNetworkApplication(tabs: tabs.count, blockingTabs: blocked, currentPageTabs: currentPageOnly)
    }

    /// Shared controllers can run only scripts that reach every page on the controller. Chromium takes native rules instead.
    func pageScripts(for tab: Tab) -> [EnginePageScript] {
        if tab.webContents.appliesRequestRules {
            applyEngineRules(to: tab)
            return []
        }
        let list = tab.webContents.pageScriptListID
        let rules = self.rules(reaching: tab)
        guard !rules.isEmpty else { return [] }
        let peers = session?.allTabs.filter { $0 !== tab && $0.webContents.pageScriptListID == list } ?? []
        let shared = rules.filter { rule in peers.allSatisfy { Self.reaches(rule, $0) } }
        return Self.scripts(shared)
    }

    func initialScripts(for tab: Tab) -> [EnginePageScript] {
        Self.scripts(rules(reaching: tab))
    }

    private static func scripts(_ rules: [AgentNetworkRule]) -> [EnginePageScript] {
        rules.isEmpty ? [] : [EnginePageScript(world: AgentNetworkRule.pageWorld, source: pageSource(rules), injectionTime: .documentStart, mainFrameOnly: true)]
    }

    // MARK: Applying

    private func rules(reaching tab: Tab) -> [AgentNetworkRule] {
        owners.values.flatMap(\.rules).filter { Self.reaches($0, tab) }
    }

    /// The one list of block rules for the tabs on a content controller, as a page and the popups it opens are: every rule that reaches one of them, so that opening a popup ends no rule. A popup takes its opener's rules on Chromium too.
    private func blockingRules(ofSharing tabs: [Tab]) -> String? {
        Self.blockingRules(owners.values.flatMap(\.rules).filter { rule in tabs.contains { Self.reaches(rule, $0) } })
    }

    /// Whether the rule reaches the tab: its own tab, or a tab whose pages run in one of its Personas or private window sessions, in its spaces or the owner's agent tab. A private tab counts by its private window's session, never by the Persona it opened from. A site rule's script checks the page's host.
    static func reaches(_ rule: AgentNetworkRule, _ tab: Tab) -> Bool {
        if let tabID = rule.tabID { return tab.id == tabID }
        guard rule.personaIDs.contains(tab.privateSessionID ?? tab.personaID) else { return false }
        guard let spaceIDs = rule.spaceIDs else { return true }
        return tab.agentOwnerID == rule.ownerID || tab.spaceID.map(spaceIDs.contains) == true
    }

    private func apply() async {
        guard let session else { return }
        let tabs = session.allTabs.filter { $0.isLoaded }
        let groups = Dictionary(grouping: tabs.filter { !$0.webContents.appliesRequestRules }) { $0.webContents.pageScriptListID }
        let open = Set(tabs.map(\.id))
        engineRules = engineRules.filter { open.contains($0.key) }
        blockingRules = blockingRules.filter { groups[$0.key] != nil }
        installing = installing.filter { groups[$0.key] != nil }
        var changed: Set<UUID> = []
        var scripts: [UUID: (contents: ObjectIdentifier, rules: [AgentNetworkRule])] = [:]
        for tab in tabs {
            if tab.webContents.appliesRequestRules {
                if engineRules[tab.id] != nil || !owners.isEmpty { applyEngineRules(to: tab) }
                continue
            }
            engineRules[tab.id] = nil
            let rules = self.rules(reaching: tab)
            let page = ObjectIdentifier(tab.webContents)
            if !rules.isEmpty { scripts[tab.id] = (page, rules) }
            let old = scriptedTabs[tab.id]
            if (old?.rules ?? []) != rules || (!rules.isEmpty && old?.contents != page) {
                changed.insert(tab.id)
            }
        }
        let shared = groups.filter { $0.value.count > 1 }.mapValues { Set($0.map(\.id)) }
        let membershipChanged = shared != sharedLists
        sharedLists = shared
        scriptedTabs = scripts
        if membershipChanged {
            for tab in tabs where !tab.webContents.appliesRequestRules && (scripts[tab.id] != nil || shared[tab.webContents.pageScriptListID] != nil) {
                changed.insert(tab.id)
            }
        }
        session.refreshPageScripts(ofTabs: changed)
        for tab in tabs where changed.contains(tab.id) {
            tab.webContents.executeJavaScript(Self.pageSource(scripts[tab.id]?.rules ?? []), inWorld: AgentNetworkRule.pageWorld) { _ in }
        }

        var work: [Task<Bool, Never>] = []
        for (list, peers) in groups {
            guard let first = peers.first else { continue }
            let desired = blockingRules(ofSharing: peers)
            if let pending = installing[list], pending.encoded == desired {
                work.append(pending.task)
                continue
            }
            guard installing[list] != nil || blockingRules[list] != desired else { continue }
            blockingRules[list] = nil
            let generation = UUID()
            let task = Task { @MainActor [weak self, weak first] in
                guard let self, self.installing[list]?.generation == generation else { return false }
                guard let first, first.webContents.pageScriptListID == list else {
                    self.installing[list] = nil
                    self.scheduleRefresh()
                    return false
                }
                let ok = await withCheckedContinuation { continuation in
                    first.webContents.setBlockingRules(desired) { continuation.resume(returning: $0) }
                }
                guard self.installing[list]?.generation == generation else { return false }
                self.installing[list] = nil
                if ok { self.blockingRules[list] = desired }
                return ok
            }
            installing[list] = (generation, desired, task)
            work.append(task)
        }
        for task in work { _ = await task.value }
    }

    /// Gives the tab's web contents the engine's form of the rules that reach it, where they changed, and returns them.
    @discardableResult private func applyEngineRules(to tab: Tab) -> [EngineRequestRule] {
        let rules = rules(reaching: tab).map(Self.engineRule)
        let contents = ObjectIdentifier(tab.webContents as AnyObject)
        if let current = engineRules[tab.id], current.contents == contents, current.rules == rules { return rules }
        engineRules[tab.id] = rules.isEmpty ? nil : (contents, rules)
        tab.webContents.setRequestRules(rules)
        return rules
    }

    func contentsChanged(_ tab: Tab) {
        if tab.webContents.appliesRequestRules { applyEngineRules(to: tab) }
        scheduleRefresh()
    }

    func scheduleRefresh() {
        guard !scheduled, !owners.isEmpty || !scriptedTabs.isEmpty || !blockingRules.isEmpty || !installing.isEmpty || !engineRules.isEmpty else { return }
        scheduled = true
        Task { [weak self] in
            guard let self else { return }
            self.scheduled = false
            await self.apply()
        }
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
                self.scheduleRefresh()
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
      const absolute = (url) => { try { return new URL(String(url), document.baseURI).href; } catch (error) { return String(url); } };
      const limit = 8192;
      const clip = (text) => {
        if (typeof text !== "string") return undefined;
        const bytes = new Uint8Array(limit);
        const { written } = new TextEncoder().encodeInto(text, bytes);
        return new TextDecoder().decode(bytes.subarray(0, written));
      };
      const prefix = async (message) => {
        let reader;
        try {
          reader = message.clone().body?.getReader();
          if (!reader) return "";
          const bytes = new Uint8Array(limit);
          let count = 0;
          while (count < limit) {
            const { value, done } = await reader.read();
            if (done) break;
            const part = value.subarray(0, limit - count);
            bytes.set(part, count);
            count += part.length;
          }
          return clip(new TextDecoder().decode(bytes.subarray(0, count), { stream: count === limit }));
        } catch (error) { return undefined; }
        finally { if (reader) reader.cancel().catch(() => {}); }
      };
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
        const captured = p.bodies && !["GET", "HEAD"].includes(method) ? prefix(request) : undefined;
        try {
          const response = await originalFetch.call(this, request);
          entry.status = response.status; entry.responseHeaders = Object.fromEntries(response.headers);
          if (p.bodies) {
            Promise.all([captured, prefix(response)]).then(([requestBody, responseBody]) => emit({ ...entry, requestBody, responseBody }));
          } else emit(entry);
          return response;
        } catch (error) {
          entry.error = String(error);
          if (captured) captured.then((requestBody) => emit({ ...entry, requestBody }));
          else emit(entry);
          throw error;
        }
      };

      const XHR = XMLHttpRequest.prototype, open = XHR.open, send = XHR.send, setHeader = XHR.setRequestHeader;
      const abort = XHR.abort;
      const reset = (xhr) => {
        const info = xhr.__archAgentNetwork;
        if (!info) return;
        if (info.listener) xhr.removeEventListener("loadend", info.listener);
        if (info.synthetic) for (const name of info.synthetic) delete xhr[name];
        xhr.__archAgentNetwork = undefined;
      };
      XHR.abort = function () {
        if (this.__archAgentNetwork?.pending) reset(this);
        return abort.call(this);
      };
      XHR.open = function (method, url, ...rest) {
        const target = absolute(url), p = plan(target, String(method));
        reset(this);
        this.__archAgentNetwork = { method: String(method).toUpperCase(), url: target, plan: p, headers: Object.create(null), sync: rest.length > 0 && !rest[0] };
        return open.call(this, method, p.redirect || target, ...rest);
      };
      const recordHeader = (info, name, value) => {
        const key = Object.keys(info.headers).find((n) => n.toLowerCase() === String(name).toLowerCase());
        const text = String(value).trim();
        if (key === undefined) info.headers[name] = text;
        else info.headers[key] += ", " + text;
      };
      XHR.setRequestHeader = function (name, value) {
        const info = this.__archAgentNetwork;
        if (info && removes(info.plan, name)) return;
        setHeader.call(this, name, value);
        if (info) recordHeader(info, name, value);
      };
      XHR.send = function (body) {
        const info = this.__archAgentNetwork;
        if (!info || !info.plan.ids.length) return send.call(this, body);
        const p = info.plan, entry = { kind: "xhr", method: info.method, url: info.url, time: Date.now(), rules: p.ids, requestHeaders: info.headers };
        const finish = (fields, headers) => {
          info.pending = true;
          const complete = () => {
            if (this.__archAgentNetwork !== info) return;
            info.pending = false;
            info.synthetic = [...Object.keys(fields), "getAllResponseHeaders", "getResponseHeader"];
            for (const [name, value] of Object.entries(fields)) Object.defineProperty(this, name, { configurable: true, get: () => value });
            this.getAllResponseHeaders = () => Object.entries(headers).map(([n, v]) => n.toLowerCase() + ": " + v).join("\r\n");
            this.getResponseHeader = (name) => { const found = Object.keys(headers).find((n) => n.toLowerCase() === String(name).toLowerCase()); return found === undefined ? null : headers[found]; };
            this.dispatchEvent(new Event("readystatechange"));
            for (const type of [fields.status ? "load" : "error", "loadend"]) {
              if (this.__archAgentNetwork !== info) return;
              this.dispatchEvent(new ProgressEvent(type));
            }
          };
          if (info.sync) complete();
          else setTimeout(complete);
        };
        if (p.block) { entry.blocked = true; emit(entry); finish({ readyState: 4, status: 0 }, {}); return; }
        if (p.mock) {
          entry.mocked = true; entry.status = p.mock.status; emit(entry);
          const text = noBody(p.mock.status) ? "" : p.mock.body || "";
          const headers = p.mock.headers || {};
          const type = new Headers(headers).get("Content-Type")?.split(";")[0].trim().toLowerCase();
          let response = text;
          switch (this.responseType) {
            case "arraybuffer": response = new TextEncoder().encode(text).buffer; break;
            case "blob": response = new Blob([text], { type: type || "" }); break;
            case "json": try { response = JSON.parse(text); } catch (error) { response = null; } break;
            case "document":
              response = null;
              if (text && (type === "text/html" || type?.endsWith("xml"))) {
                const doc = new DOMParser().parseFromString(text, type === "text/html" ? type : "application/xml");
                if (!doc.querySelector("parsererror")) response = doc;
              }
              break;
          }
          const fields = { readyState: 4, status: p.mock.status, statusText: "", response, responseURL: info.url };
          if (!this.responseType || this.responseType === "text") fields.responseText = text;
          if (this.responseType === "document") fields.responseXML = response;
          finish(fields, headers);
          return;
        }
        if (p.redirect) entry.redirectedTo = p.redirect;
        for (const [name, value] of Object.entries(p.set)) {
          setHeader.call(this, name, value);
          recordHeader(info, name, value);
        }
        const sent = p.body !== undefined ? p.body : body;
        if (p.bodies) entry.requestBody = clip(bodyText(sent));
        if (info.listener) this.removeEventListener("loadend", info.listener);
        info.listener = () => {
          if (this.__archAgentNetwork !== info) return;
          entry.status = this.status; entry.responseHeaders = this.getAllResponseHeaders();
          if (p.bodies && (this.responseType === "" || this.responseType === "text")) entry.responseBody = clip(this.responseText);
          emit(entry);
        };
        this.addEventListener("loadend", info.listener, { once: true });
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
