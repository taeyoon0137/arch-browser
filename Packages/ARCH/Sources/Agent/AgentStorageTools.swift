// Cookie and site storage tools (docs/agents.md, Tools ▸ Cookies and storage): an agent reads and changes the cookies of the Personas its tab range reaches without a tab, copies, exports, and imports them, reads and changes a tab's page storage, and clears a site's data or a Persona's HTTP cache through the calls Clear Site Data… and Empty Caches and Reload use.
// The mode alone decides each change: Read Only refuses it, Ask Before Acting asks once on its card, and Act in Agent Tabs and Always Allow change at once. The tab range decides which Personas and tabs a call reaches.
import ARCHEngine
import AgentControl
import Foundation

/// The browser's side of the storage tools: a Persona's cookie store across its engines, Clear Site Data…, and the HTTP cache. A Persona ID may also be a private window's session, whose own engines keep its cookies apart.
@MainActor public protocol AgentStorageHost: AnyObject {
    /// The Persona's cookies in every engine running for it, starting its default engine when none runs. A cookie both engines hold lists once, as the default engine keeps it.
    func personaCookies(in personaID: UUID) async -> [EngineCookie]
    /// Stores the cookies in the Persona, replacing those with the same name, domain, and path, as imported cookies are stored: in the default engine, whose cookie copies carry them to the Persona's other engine. False when no engine runs for the Persona to store them.
    func setPersonaCookies(_ cookies: [EngineCookie], in personaID: UUID) async -> Bool
    /// The cookie store a tab's pages use: its Persona's, or its private window's session's, and whether it is a private one. Nil for a tab that is gone.
    func cookieStore(ofTab tabID: UUID) -> (id: UUID, isPrivate: Bool)?
    /// Deletes the cookies `shouldRemove` accepts from every engine of the Persona, as Clear Site Data does, and returns how many it found.
    func removePersonaCookies(in personaID: UUID, where shouldRemove: @escaping (EngineCookie) -> Bool) async -> Int
    /// Clear Site Data… for the host and its subdomains in the Persona. False when the host is not a web site's.
    func clearSiteData(ofHost host: String, in personaID: UUID) async -> Bool
    /// Empties the HTTP cache of each engine running for the Persona and returns those engines.
    func clearHTTPCache(in personaID: UUID) async -> [EngineKind]
}

extension AgentToolHost {
    /// Runs a storage tool. The Persona is one the client's range reaches and the tab one it may read; the mode decides each change.
    func storageTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        guard let storage = host as? AgentStorageHost else { return Self.notAvailable("This build of Arch cannot reach cookies and site storage.") }
        switch name {
        case "read_site_storage", "set_site_storage", "clear_site_storage":
            return await siteStorageTool(name, arguments, client, state: state, box: box)
        case "copy_cookies":
            return await copyCookies(arguments, client, storage: storage, box: box)
        default:
            break
        }
        var persona: (id: UUID, name: String)
        var tabSite: String?
        if name == "clear_site_data", let handle = arguments["tab"]?.stringValue {
            switch tabPersona(handle, client, state: state) {
            case .value(let resolved): (persona, tabSite) = (resolved.persona, resolved.site)
            case .outcome(let failure): return failure
            }
        } else {
            switch storagePersona(arguments["persona"]?.stringValue, client) {
            case .value(let resolved): persona = resolved
            case .outcome(let failure): return failure
            }
        }
        let site = (tabSite ?? arguments["site"]?.stringValue).map(Self.host(of:))
        switch name {
        case "list_persona_cookies":
            let name = arguments["name"]?.stringValue
            let cookies = await storage.personaCookies(in: persona.id).filter { (site.map(Self.siteReceives($0)) ?? true) && (name == nil || $0.name == name) }
            return Outcome(result: Self.cookieList(cookies, site: site, persona: persona.name))
        case "export_cookies":
            let cookies = await storage.personaCookies(in: persona.id).filter { site.map(Self.siteReceives($0)) ?? true }
            let json = Self.cookieJSON(cookies)
            let text = String(decoding: (try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data("[]".utf8), as: UTF8.self)
            var structured: [String: AgentJSON] = ["persona": .string(persona.name), "count": .number(Double(cookies.count)), "json": .string(text)]
            guard let path = arguments["path"]?.stringValue else {
                return Outcome(result: AgentToolResult(status: .ok, text: "\(cookies.count) cookies of \(site ?? "every site") in the Persona \u{201C}\(persona.name)\u{201D} as JSON:\n" + Self.limited(text), structured: .object(structured)))
            }
            let url: URL
            switch Self.cookieFile(path) {
            case .value(let resolved): url = resolved
            case .outcome(let failure): return failure
            }
            let sentence = "Write \(cookies.count) cookies to \(url.path)"
            let decision: AgentActivityEntry.Decision?
            let shown = localized("Write \(cookies.count) cookies to \(url.path)")
            switch await approveAppChange(client, sentence: sentence, shown: shown, box: box) {
            case .refused(let outcome): return outcome
            case .allowed(let answer): decision = answer
            }
            do {
                try Data(text.utf8).write(to: url, options: .atomic)
            } catch {
                return Self.error("writeFailed", "Arch could not write \(url.path): \(error.localizedDescription)")
            }
            structured["path"] = .string(url.path)
            structured["json"] = nil
            return Outcome(result: AgentToolResult(status: .ok, text: "Wrote \(cookies.count) cookies of \(site ?? "every site") in the Persona \u{201C}\(persona.name)\u{201D} to \(url.path).", structured: .object(structured)),
                           step: sentence, shownStep: shown, decision: decision)
        case "set_persona_cookie":
            guard let cookieName = arguments["name"]?.stringValue, !cookieName.isEmpty, let value = arguments["value"]?.stringValue,
                  let domain = arguments["domain"]?.stringValue?.lowercased(), !domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).isEmpty else {
                return Self.error("invalidArguments", "set_persona_cookie needs name, value, and domain.")
            }
            var expires: Date?
            if let given = arguments["expires"]?.stringValue {
                guard let date = Self.date(given) else { return Self.error("invalidArguments", "expires takes an ISO 8601 date or seconds since 1970.") }
                expires = date
            }
            let cookie = EngineCookie(name: cookieName, value: value, domain: domain, path: arguments["path"]?.stringValue ?? "/", expires: expires,
                                      isSecure: arguments["secure"] == .bool(true), isHTTPOnly: arguments["http_only"] == .bool(true),
                                      sameSite: Self.sameSite(arguments["same_site"]?.stringValue))
            let sentence = "Set the cookie \(cookieName) for \(domain) in the Persona \u{201C}\(persona.name)\u{201D}"
            return await change(client, sentence: sentence, shown: localized("Set the cookie \(cookieName) for \(domain) in the Persona \u{201C}\(persona.name)\u{201D}"), box: box) {
                guard await storage.setPersonaCookies([cookie], in: persona.id) else { return Self.notStored(persona.name) }
                return AgentToolResult(status: .ok, text: "Stored the cookie \(cookieName) for \(domain) in the Persona \u{201C}\(persona.name)\u{201D}.",
                                       structured: ["persona": .string(persona.name), "name": .string(cookieName), "domain": .string(domain)])
            }
        case "delete_persona_cookies":
            let domain = arguments["domain"]?.stringValue?.lowercased()
            guard site != nil || domain != nil else { return Self.error("invalidArguments", "delete_persona_cookies needs site or domain.") }
            let cookieName = arguments["name"]?.stringValue, path = arguments["path"]?.stringValue
            let matches: (EngineCookie) -> Bool = { cookie in
                (site.map(Self.siteReceives(cookie)) ?? true) && (domain.map { cookie.domain.lowercased() == $0 } ?? true)
                    && (cookieName == nil || cookie.name == cookieName) && (path == nil || cookie.path == path)
            }
            let what = cookieName.map { "the cookie \($0)" } ?? "the cookies"
            let sentence = "Delete \(what) of \(domain ?? site ?? "") from the Persona \u{201C}\(persona.name)\u{201D}"
            return await change(client, sentence: sentence, shown: localized("Delete cookies of \(domain ?? site ?? "") from the Persona \u{201C}\(persona.name)\u{201D}"), box: box) {
                let count = await storage.removePersonaCookies(in: persona.id, where: matches)
                return AgentToolResult(status: .ok, text: "Deleted \(count) cookies of \(domain ?? site ?? "") from every engine of the Persona \u{201C}\(persona.name)\u{201D}.",
                                       structured: ["persona": .string(persona.name), "deleted": .number(Double(count))])
            }
        case "import_cookies":
            var text = arguments["json"]?.stringValue
            if text == nil, let path = arguments["path"]?.stringValue {
                switch Self.cookieFile(path) {
                case .value(let url):
                    guard let data = try? Data(contentsOf: url) else { return Self.error("readFailed", "Arch could not read \(url.path).") }
                    text = String(decoding: data, as: UTF8.self)
                case .outcome(let failure): return failure
                }
            }
            guard let text else { return Self.error("invalidArguments", "import_cookies needs json or path.") }
            let cookies: [EngineCookie]
            switch Self.cookies(fromJSON: text) {
            case .success(let parsed): cookies = parsed
            case .failure(let problem): return Self.error("invalidCookies", problem.reason)
            }
            let sentence = "Import \(cookies.count) cookies into the Persona \u{201C}\(persona.name)\u{201D}"
            return await change(client, sentence: sentence, shown: localized("Import \(cookies.count) cookies into the Persona \u{201C}\(persona.name)\u{201D}"), box: box) {
                guard await storage.setPersonaCookies(cookies, in: persona.id) else { return Self.notStored(persona.name) }
                return AgentToolResult(status: .ok, text: "Stored \(cookies.count) cookies in the Persona \u{201C}\(persona.name)\u{201D}.",
                                       structured: ["persona": .string(persona.name), "imported": .number(Double(cookies.count))])
            }
        case "clear_site_data":
            guard let site else { return Self.error("invalidArguments", "clear_site_data needs site or tab.") }
            let sentence = "Clear the data of \(site) in the Persona \u{201C}\(persona.name)\u{201D}"
            return await change(client, sentence: sentence, shown: localized("Clear the data of \(site) in the Persona \u{201C}\(persona.name)\u{201D}"), box: box) {
                guard await storage.clearSiteData(ofHost: site, in: persona.id) else {
                    return AgentToolResult(status: .error, code: "noSite", text: "\(site) is not a web site's host.")
                }
                return AgentToolResult(status: .ok, text: "Cleared the cookies and stored data of \(site) and its subdomains in the Persona \u{201C}\(persona.name)\u{201D}, and reloaded its tabs of the site.",
                                       structured: ["persona": .string(persona.name), "site": .string(site)])
            }
        case "clear_http_cache":
            let sentence = "Empty the HTTP cache of the Persona \u{201C}\(persona.name)\u{201D}"
            return await change(client, sentence: sentence, shown: localized("Empty the HTTP cache of the Persona \u{201C}\(persona.name)\u{201D}"), box: box) {
                let engines = await storage.clearHTTPCache(in: persona.id)
                return AgentToolResult(status: .ok, text: engines.isEmpty ? "No engine runs for the Persona \u{201C}\(persona.name)\u{201D}, so it has no cache to empty."
                                       : "Emptied the HTTP cache of the Persona \u{201C}\(persona.name)\u{201D} in \(engines.map(\.rawValue).joined(separator: " and ")).",
                                       structured: ["persona": .string(persona.name), "engines": .array(engines.map { .string($0.rawValue) })])
            }
        default:
            return Self.notAvailable("This build of Arch does not run \(name) yet.")
        }
    }

    /// copy_cookies: the site's cookies from one reachable Persona to another, or to another site.
    private func copyCookies(_ arguments: [String: AgentJSON], _ client: AgentToolClient, storage: AgentStorageHost, box: AgentCallBox) async -> Outcome {
        guard let given = arguments["site"]?.stringValue, !given.isEmpty else { return Self.error("invalidArguments", "copy_cookies needs site.") }
        let from: (id: UUID, name: String), to: (id: UUID, name: String)
        switch storagePersona(arguments["from_persona"]?.stringValue, client) {
        case .value(let resolved): from = resolved
        case .outcome(let failure): return failure
        }
        switch storagePersona(arguments["to_persona"]?.stringValue, client) {
        case .value(let resolved): to = resolved
        case .outcome(let failure): return failure
        }
        let site = Self.host(of: given)
        let target = arguments["to_site"]?.stringValue.map(Self.host(of:)) ?? site
        guard from.id != to.id || target != site else { return Self.error("invalidArguments", "copy_cookies needs another Persona or another site to copy to.") }
        let cookies = await storage.personaCookies(in: from.id).compactMap { Self.moved($0, from: site, to: target) }
        guard !cookies.isEmpty else {
            return Outcome(result: AgentToolResult(status: .ok, text: "The Persona \u{201C}\(from.name)\u{201D} keeps no cookies for \(site), so none were copied.", structured: ["copied": 0]))
        }
        let sentence = "Copy \(cookies.count) cookies of \(site) from \u{201C}\(from.name)\u{201D} to \(target) in \u{201C}\(to.name)\u{201D}"
        return await change(client, sentence: sentence, shown: localized("Copy \(cookies.count) cookies of \(site) from \u{201C}\(from.name)\u{201D} to \(target) in \u{201C}\(to.name)\u{201D}"), box: box) {
            guard await storage.setPersonaCookies(cookies, in: to.id) else { return Self.notStored(to.name) }
            return AgentToolResult(status: .ok, text: "Copied \(cookies.count) cookies of \(site) in the Persona \u{201C}\(from.name)\u{201D} to \(target) in the Persona \u{201C}\(to.name)\u{201D}.",
                                   structured: ["copied": .number(Double(cookies.count)), "from": .string(from.name), "to": .string(to.name), "site": .string(target)])
        }
    }

    /// read_site_storage, set_site_storage, and clear_site_storage, which run in the tab's page.
    private func siteStorageTool(_ name: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let tab: AgentTabInfo, handle: String
        switch readableTab(arguments["tab"]?.stringValue ?? "", client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        guard let origin = tab.url.flatMap(Self.origin(of:)) else { return Self.error("noSite", "\(handle) shows no web page with storage.") }
        let area = arguments["area"]?.stringValue == "session" ? "sessionStorage" : "localStorage"
        let key = arguments["key"]?.stringValue
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
        switch name {
        case "read_site_storage":
            let body = "const s = \(area); const out = {}; \(key.map { "const k = \(Self.jsString($0)); if (s.getItem(k) !== null) out[k] = s.getItem(k);" } ?? "for (let i = 0; i < s.length; i++) { const k = s.key(i); out[k] = s.getItem(k); }") return out;"
            switch await pageRun(body, in: tab, client) {
            case .success(let json):
                return Outcome(result: AgentToolResult(status: .ok, text: "\(area) of \(origin) in \(handle):\n" + AgentUntrusted.wrap(Self.limited(json), url: tab.url!),
                                                       structured: ["tab": .string(handle), "origin": .string(origin), "area": .string(area), "entries": .string(Self.limited(json))]), site: site)
            case .failure(let problem): return Self.error("scriptFailed", "Arch could not read \(area) in \(handle): \(problem.reason)")
            }
        case "set_site_storage":
            guard let key else { return Self.error("invalidArguments", "set_site_storage needs key.") }
            let value = arguments["value"]?.stringValue
            let sentence = value == nil ? "Remove \(key) from \(area) of \(origin)" : "Set \(key) in \(area) of \(origin)"
            return await change(client, sentence: sentence, shown: value == nil ? localized("Remove \(key) from \(area) of \(origin)") : localized("Set \(key) in \(area) of \(origin)"), box: box, site: site) {
                let body = value.map { "\(area).setItem(\(Self.jsString(key)), \(Self.jsString($0))); return true;" } ?? "\(area).removeItem(\(Self.jsString(key))); return true;"
                switch await self.pageRun(body, in: tab, client) {
                case .success: return AgentToolResult(status: .ok, text: value == nil ? "Removed \(key) from \(area) of \(origin)." : "Set \(key) in \(area) of \(origin).",
                                                      structured: ["tab": .string(handle), "origin": .string(origin), "area": .string(area), "key": .string(key)])
                case .failure(let problem): return AgentToolResult(status: .error, code: "scriptFailed", text: "Arch could not change \(area) in \(handle): \(problem.reason)")
                }
            }
        default:
            let all = ["local_storage", "session_storage", "indexeddb", "cache_storage", "service_workers"]
            let kinds = Self.strings(arguments["kinds"]).map { $0.filter(all.contains) } ?? all
            guard !kinds.isEmpty else { return Self.error("invalidArguments", "kinds takes \(all.joined(separator: ", ")).") }
            let sentence = "Clear \(kinds.joined(separator: ", ")) of \(origin)"
            return await change(client, sentence: sentence, shown: localized("Clear the stored data of \(origin)"), box: box, site: site) {
                let body = """
                const kinds = \(Self.jsArray(kinds)); const done = {};
                if (kinds.includes("local_storage")) { localStorage.clear(); done.local_storage = true; }
                if (kinds.includes("session_storage")) { sessionStorage.clear(); done.session_storage = true; }
                if (kinds.includes("indexeddb") && globalThis.indexedDB) {
                  const names = indexedDB.databases ? (await indexedDB.databases()).map((d) => d.name).filter(Boolean) : [];
                  await Promise.all(names.map((n) => new Promise((ok) => { const r = indexedDB.deleteDatabase(n); r.onsuccess = r.onerror = r.onblocked = () => ok(); })));
                  done.indexeddb = names.length;
                }
                if (kinds.includes("cache_storage") && globalThis.caches) {
                  const keys = await caches.keys(); await Promise.all(keys.map((k) => caches.delete(k))); done.cache_storage = keys.length;
                }
                if (kinds.includes("service_workers") && navigator.serviceWorker) {
                  const regs = await navigator.serviceWorker.getRegistrations(); await Promise.all(regs.map((r) => r.unregister())); done.service_workers = regs.length;
                }
                return done;
                """
                switch await self.pageRun(body, in: tab, client) {
                case .success(let json):
                    return AgentToolResult(status: .ok, text: "Cleared \(kinds.joined(separator: ", ")) of \(origin) through \(handle): \(json).",
                                           structured: ["tab": .string(handle), "origin": .string(origin), "cleared": .string(json)])
                case .failure(let problem): return AgentToolResult(status: .error, code: "scriptFailed", text: "Arch could not clear the storage of \(origin) in \(handle): \(problem.reason)")
                }
            }
        }
    }

    // MARK: Helpers

    /// Asks the mode about a change, then makes it and records its step.
    private func change(_ client: AgentToolClient, sentence: String, shown: String, box: AgentCallBox, site: String? = nil, _ perform: () async -> AgentToolResult) async -> Outcome {
        let decision: AgentActivityEntry.Decision?
        switch await approveAppChange(client, sentence: sentence, shown: shown, box: box) {
        case .refused(let outcome): return outcome
        case .allowed(let answer): decision = answer
        }
        // The change is made, so its result goes back even when the turn ended meanwhile.
        let result = await perform()
        guard result.status == .ok else { return Outcome(result: result, site: site, decision: decision) }
        return Outcome(result: result, site: site, step: sentence, shownStep: shown, decision: decision)
    }

    /// The Persona a name picks among those the client's tab range reaches, or the client's own. A private window defaults to its isolated store.
    func storagePersona(_ named: String?, _ client: AgentToolClient) -> Resolved<(id: UUID, name: String)> {
        guard let named, !named.isEmpty else {
            if let privateID = client.privateSessionID { return .value((privateID, "private window")) }
            return .value((client.personaID, host.personas.first { $0.id == client.personaID }?.name ?? ""))
        }
        guard let match = Self.uniquePersona(named, in: allowedPersonas(for: client)) else {
            return .outcome(Self.personaNotReached(.string(named)))
        }
        return .value((match.id, match.name))
    }

    /// The cookie store of a tab the client may read, its Persona's or its private window's session's, and its page's host.
    private func tabPersona(_ handle: String, _ client: AgentToolClient, state: AgentGrantState) -> Resolved<(persona: (id: UUID, name: String), site: String?)> {
        let tab: AgentTabInfo
        switch readableTab(handle, client, state: state) {
        case .value(let resolved): tab = resolved.0
        case .outcome(let failure): return .outcome(failure)
        }
        guard let storage = host as? AgentStorageHost, let store = storage.cookieStore(ofTab: tab.id) else { return .outcome(Self.error("tabNotFound", "\(handle) is closed.")) }
        let name = store.isPrivate ? "private window" : host.personas.first { $0.id == store.id }?.name ?? ""
        return .value(((store.id, name), tab.url?.host?.lowercased()))
    }

    /// The result when no engine could store the cookies.
    static func notStored(_ persona: String) -> AgentToolResult {
        AgentToolResult(status: .error, code: "notStored", text: "No engine runs for \u{201C}\(persona)\u{201D}, so Arch stored no cookies.")
    }

    /// A cookie file's path: ~ is the home folder and a relative path starts there.
    static func cookieFile(_ given: String) -> Resolved<URL> {
        guard !given.trimmingCharacters(in: .whitespaces).isEmpty else { return .outcome(error("invalidArguments", "path is empty.")) }
        let expanded = (given as NSString).expandingTildeInPath
        let home = FileManager.default.homeDirectoryForCurrentUser
        return .value((expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : home.appendingPathComponent(expanded)).standardizedFileURL)
    }

    struct PageProblem: Error { var reason: String }

    /// Runs an async function body in the tab's page, in the agents' script world, and waits up to `scriptWait` for the JSON of what it returns.
    func pageRun(_ body: String, in tab: AgentTabInfo, _ client: AgentToolClient) async -> Result<String, PageProblem> {
        // Storage belongs to the origin, which another page of it or a reload shares.
        guard !Task.isCancelled, client.isCurrent, let current = host.tabs(withIDs: [tab.id]).first,
              current.url.flatMap(Self.origin(of:)) == tab.url.flatMap(Self.origin(of:)), current.agentOwnerID == tab.agentOwnerID, isInScope(current, client) else {
            return .failure(PageProblem(reason: "the reviewed tab changed"))
        }
        let world = Self.scriptWorld
        let id = UUID().uuidString
        let start = """
        (channel) => {
          const runs = (globalThis.__archAgentRuns ??= {});
          runs["\(id)"] = { done: false };
          (async () => {
        \(body)
          })().then((value) => {
            let text;
            try { text = JSON.stringify(value === undefined ? null : value); } catch (error) { text = JSON.stringify(String(value)); }
            runs["\(id)"] = { done: true, ok: true, value: text ?? "null" };
          }, (error) => { runs["\(id)"] = { done: true, ok: false, error: String((error && error.message) || error) }; });
          return "started";
        }
        """
        guard case .success("started")? = await pageEvaluate(start, in: tab.id, world: world) else { return .failure(PageProblem(reason: "the page has no document a script can run in")) }
        let poll = """
        (channel) => {
          const run = globalThis.__archAgentRuns?.["\(id)"];
          if (!run || !run.done) return JSON.stringify({ done: false });
          delete globalThis.__archAgentRuns["\(id)"];
          return JSON.stringify(run);
        }
        """
        struct Run: Decodable { var done: Bool; var ok: Bool?; var value: String?; var error: String? }
        let deadline = Date().addingTimeInterval(scriptWait)
        while Date() < deadline {
            guard !Task.isCancelled, client.isCurrent else { return .failure(PageProblem(reason: "the call ended")) }
            if case .success(let text?)? = await pageEvaluate(poll, in: tab.id, world: world), let run = try? JSONDecoder().decode(Run.self, from: Data(text.utf8)), run.done {
                return run.ok == true ? .success(run.value ?? "null") : .failure(PageProblem(reason: run.error ?? "the script failed"))
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return .failure(PageProblem(reason: "the page did not answer in time"))
    }

    /// Runs a function expression in a world of the tab's page, nil when the page does not answer within `scriptWait`.
    func pageEvaluate(_ source: String, in tabID: UUID, world: String) async -> Result<String?, any Error>? {
        let host = host
        let pending = AgentOnce<Result<String?, any Error>>()
        let timeout = Task {
            try await Task.sleep(for: .seconds(scriptWait))
            pending.resume(with: nil)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            guard pending.begin(continuation) else { return }
            host.runPageScript(source, world: world, in: tabID) { pending.resume(with: $0) }
        }
    }

    /// The cookies as text and as `structured`.
    static func cookieList(_ cookies: [EngineCookie], site: String?, persona: String) -> AgentToolResult {
        let lines = cookies.map { "\($0.name)=\($0.value) (domain \($0.domain), path \($0.path)\($0.isHTTPOnly ? ", HttpOnly" : "")\($0.isSecure ? ", Secure" : ""), SameSite \($0.sameSite.rawValue)\($0.expires.map { ", expires \(ISO8601DateFormatter().string(from: $0))" } ?? ", session"))" }
        let place = site.map { " for \($0)" } ?? ""
        let text = cookies.isEmpty ? "The Persona \u{201C}\(persona)\u{201D} keeps no cookies\(place)."
            : "Cookies\(place) in the Persona \u{201C}\(persona)\u{201D}:\n" + limited(lines.joined(separator: "\n"))
        let items: [AgentJSON] = cookieJSON(cookies).map { item in
            .object(item.mapValues { value -> AgentJSON in
                switch value {
                case let flag as Bool: .bool(flag)
                case let text as String: .string(text)
                default: .null
                }
            })
        }
        return AgentToolResult(status: .ok, text: text, structured: ["persona": .string(persona), "site": site.map(AgentJSON.string) ?? .null, "cookies": .array(items)])
    }

    /// The cookies as the objects of export_cookies' JSON.
    static func cookieJSON(_ cookies: [EngineCookie]) -> [[String: Any]] {
        cookies.map { cookie in
            var item: [String: Any] = ["name": cookie.name, "value": cookie.value, "domain": cookie.domain, "path": cookie.path, "secure": cookie.isSecure,
                                       "httpOnly": cookie.isHTTPOnly, "sameSite": cookie.sameSite.rawValue, "expires": NSNull()]
            if let expires = cookie.expires { item["expires"] = ISO8601DateFormatter().string(from: expires) }
            return item
        }
    }

    /// Cookies from export_cookies' JSON or a common cookie export: an array of objects, or an object whose `cookies` holds one.
    static func cookies(fromJSON text: String) -> Result<[EngineCookie], PageProblem> {
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(text.utf8)) else { return .failure(PageProblem(reason: "The text is not JSON.")) }
        guard let items = (parsed as? [[String: Any]]) ?? ((parsed as? [String: Any])?["cookies"] as? [[String: Any]]) else {
            return .failure(PageProblem(reason: "The JSON is not an array of cookie objects."))
        }
        var cookies: [EngineCookie] = []
        for (index, item) in items.enumerated() {
            guard let name = item["name"] as? String, !name.isEmpty, let value = item["value"] as? String, let domain = item["domain"] as? String, !domain.isEmpty else {
                return .failure(PageProblem(reason: "Cookie \(index + 1) needs name, value, and domain."))
            }
            var expires: Date?
            if let date = item["expires"] as? String { expires = Self.date(date) }
            if let seconds = (item["expires"] as? Double) ?? (item["expirationDate"] as? Double), seconds >= 0 { expires = Date(timeIntervalSince1970: seconds) }
            if item["session"] as? Bool == true { expires = nil }
            cookies.append(EngineCookie(name: name, value: value, domain: domain.lowercased(), path: (item["path"] as? String) ?? "/", expires: expires,
                                        isSecure: item["secure"] as? Bool ?? false, isHTTPOnly: (item["httpOnly"] as? Bool) ?? (item["http_only"] as? Bool) ?? false,
                                        sameSite: sameSite(item["sameSite"] as? String)))
        }
        return .success(cookies)
    }

    /// A SameSite policy from the tools' names, the engines' names, or a cookie export's.
    static func sameSite(_ text: String?) -> EngineCookieSameSite {
        switch text?.lowercased().replacingOccurrences(of: "_", with: "") {
        case "lax": .lax
        case "strict": .strict
        case "none", "norestriction": .noRestriction
        default: .unspecified
        }
    }

    /// An ISO 8601 date, with or without fractional seconds, or seconds since 1970.
    static func date(_ text: String) -> Date? {
        if let seconds = Double(text) { return Date(timeIntervalSince1970: seconds) }
        let formatter = ISO8601DateFormatter()
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }

    /// The host a site argument names: a host, or the host of an address.
    static func host(of site: String) -> String {
        let trimmed = site.trimmingCharacters(in: .whitespaces).lowercased()
        let address = trimmed.contains("://") ? trimmed : "https://" + trimmed
        return (URL(string: address)?.host ?? trimmed).trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    /// Whether the site receives the cookie, as Clear Site Data counts it: a cookie of the host or a subdomain, or a domain cookie of a parent domain.
    static func siteReceives(_ cookie: EngineCookie) -> (String) -> Bool {
        { site in
            let isDomainCookie = cookie.domain.hasPrefix(".")
            let domain = (isDomainCookie ? String(cookie.domain.dropFirst()) : cookie.domain).lowercased()
            return domain == site || domain.hasSuffix("." + site) || (isDomainCookie && site.hasSuffix("." + domain))
        }
    }

    /// A cookie the site receives (`siteReceives`), for `target`: a cookie of the site or a subdomain with `site` in its domain replaced by `target`, and a parent domain's cookie as a domain cookie of `target`, or as it is for the same site. Nil for a cookie the site does not receive.
    static func moved(_ cookie: EngineCookie, from site: String, to target: String) -> EngineCookie? {
        guard siteReceives(cookie)(site) else { return nil }
        guard target != site else { return cookie }
        let isDomainCookie = cookie.domain.hasPrefix(".")
        let domain = (isDomainCookie ? String(cookie.domain.dropFirst()) : cookie.domain).lowercased()
        var moved = cookie
        if domain == site || domain.hasSuffix("." + site) {
            moved.domain = (isDomainCookie ? "." : "") + String(domain.dropLast(site.count)) + target
        } else {
            moved.domain = "." + target
        }
        return moved
    }

    /// The origin of a web page, as `https://example.com`.
    static func origin(of url: URL) -> String? {
        guard let scheme = url.scheme, scheme == "http" || scheme == "https", let host = url.host else { return nil }
        return "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")"
    }

    /// Text as a JavaScript string literal.
    static func jsString(_ text: String) -> String {
        String(decoding: (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8), as: UTF8.self)
    }

    static func jsArray(_ items: [String]) -> String {
        "[" + items.map(jsString).joined(separator: ", ") + "]"
    }
}
