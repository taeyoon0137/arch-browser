// The tools that reach a page's session: run_script runs the agent's JavaScript in the page, which reads the document, cookies, and storage and sends requests with the page's cookies, and read_cookies, set_cookie, and delete_cookies reach the Persona's cookie store (docs/agents.md, Page session tools).
// A script runs in a world of its own, apart from Arch's page scripts, and starts at once; Arch then asks the world for its result until the script settles or the call times out.
import ARCHEngine
import AgentControl
import Foundation

extension AgentToolHost {
    /// The world the agent's scripts run in, apart from Arch's own agent world so that a script cannot change what Arch's page scripts report.
    static let scriptWorld = "arch.agent.script"

    /// A tab the client may act in by the session's mode: its agent tab, or a tab the user shared for acting. The policy decides the step as any interaction without an element, so Read Only refuses it and Ask Before Acting asks.
    private func scriptTab(_ arguments: [String: AgentJSON], tool: String, _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Resolved<(AgentTabInfo, String, AgentActivityEntry.Decision?)> {
        let tab: AgentTabInfo, handle: String
        switch readableTab(arguments["tab"]?.stringValue ?? "", client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return .outcome(failure)
        }
        let step = AgentInteraction(tool: tool, tab: access(to: tab, client, state: state), pageHost: tab.url?.host?.lowercased())
        switch AgentPolicy.decide(.interaction(step), client: client.kind, mode: client.level) {
        case .allow: return .value((tab, handle, nil))
        case .ask(let ask):
            let sentence = tool == "run_script" ? "Run a script in \(handle)" : "Change cookies for \(tab.url?.host ?? handle)"
            let shown = tool == "run_script" ? localized("Run a script in \(AgentCardText.tabName(tab) ?? handle)") : localized("Change cookies for \(tab.url?.host ?? handle)")
            // Each script and cookie change asks, so the card offers no answer for the site.
            var card = await stepCard(sentence, ask: AgentAsk(rules: ask.rules, isSensitive: ask.isSensitive), tab: tab, handle: handle, client: client, state: state, element: nil,
                                      exactText: arguments["script"]?.stringValue ?? arguments["name"]?.stringValue, typing: false, shown: shown)
            let kind = client.kind
            card.modeDecides = { AgentModeVerdict(AgentPolicy.decide(.interaction(step), client: kind, mode: $0)) }
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: handle, client: client) { return .outcome(ended) }
            guard !Task.isCancelled, client.isCurrent else { return .outcome(Self.ended) }
            guard host.tabs(withIDs: [tab.id]).first?.showsSameDocument(as: tab) == true else { return .outcome(Self.stale(handle)) }
            return .value((tab, handle, approvalDecision(card)))
        case .refuse(let rule, let sentence):
            return .outcome(Outcome(result: rule.map { Self.refusal($0, sentence, handle: handle) } ?? AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: sentence, structured: ["tab": .string(handle), "rule": .string(AgentPolicy.readOnlyCode)])))
        default:
            return .outcome(Self.error("refused", "Arch does not run this step in \(handle)."))
        }
    }

    /// run_script: starts the agent's async function body in the page and waits for what it returns, at most `timeout_ms`.
    func runScript(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        guard let body = arguments["script"]?.stringValue, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Self.error("invalidArguments", "run_script needs a script.")
        }
        let tab: AgentTabInfo, handle: String, decision: AgentActivityEntry.Decision?
        switch await scriptTab(arguments, tool: "run_script", client, state: state, box: box) {
        case .value(let resolved): (tab, handle, decision) = resolved
        case .outcome(let failure): return failure
        }
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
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
          }, (error) => {
            runs["\(id)"] = { done: true, ok: false, error: String((error && error.stack) || error).replace(/[\\uD800-\\uDFFF]/gu, "�") };
          });
          return "started";
        }
        """
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        let activity = beginActing(on: tab.id, mayAnswer: false, drivesPage: true)
        defer { acting?.finish(activity) }
        // Only an explicit gesture registers a file chooser click (P7).
        let userGesture = arguments["user_gesture"] == .bool(true)
        if userGesture { expectFileChooser(after: tab) }
        guard case .success("started")? = await evaluate(start, in: tab, userGesture: userGesture) else {
            return Outcome(result: AgentToolResult(status: .error, code: "scriptFailed", text: "The script did not start in \(handle): it has a syntax error, or the tab has no document a script can run in.",
                                                   structured: ["tab": .string(handle)]), site: site, decision: decision)
        }
        let poll = """
        (channel) => {
          const run = globalThis.__archAgentRuns?.["\(id)"];
          if (!run) return JSON.stringify({ done: true, missing: true });
          if (!run.done) return JSON.stringify({ done: false });
          delete globalThis.__archAgentRuns["\(id)"];
          return JSON.stringify(run);
        }
        """
        let timeoutMilliseconds = arguments["timeout_ms"].flatMap(Self.integer) ?? AgentLimits.toolWaitSeconds * 1000
        let timeout = Double(timeoutMilliseconds) / 1000
        let deadline = Date().addingTimeInterval(timeout)
        struct Run: Decodable { var done: Bool; var missing: Bool?; var ok: Bool?; var value: String?; var error: String? }
        func started(_ result: AgentToolResult) -> Outcome {
            Outcome(result: result, site: site, step: "Run a script in \(handle)", shownStep: Self.scriptStep(tab, ran: false), decision: decision, ran: true)
        }
        let lost = AgentToolResult(status: .stale, code: "stale", text: "The script started in \(handle), but its document or result is gone.")
        while Date() < deadline {
            guard !Task.isCancelled, client.isCurrent else { return started(Self.ended.result) }
            guard host.tabs(withIDs: [tab.id]).first?.documentID == tab.documentID else { return started(lost) }
            let answer = await evaluate(poll, in: tab)
            guard !Task.isCancelled, client.isCurrent else { return started(Self.ended.result) }
            guard host.tabs(withIDs: [tab.id]).first?.documentID == tab.documentID else { return started(lost) }
            if case .success(let text?)? = answer, let run = try? JSONDecoder().decode(Run.self, from: Data(text.utf8)), run.done {
                if run.missing == true { return started(lost) }
                var structured: [String: AgentJSON] = ["tab": .string(handle), "ok": .bool(run.ok == true)]
                let output = run.ok == true ? (run.value ?? "null") : (run.error ?? "Error")
                let limited = Self.limited(output)
                structured[run.ok == true ? "value" : "error"] = .string(limited)
                let line = run.ok == true ? "The script in \(handle) returned:" : "The script in \(handle) threw:"
                return Outcome(result: AgentToolResult(status: run.ok == true ? .ok : .error, code: run.ok == true ? nil : "scriptThrew",
                                                       text: line + "\n" + AgentUntrusted.wrap(limited, url: tab.url ?? URL(string: "about:blank")!), structured: .object(structured)),
                               site: site, step: "Run a script in \(handle)", shownStep: Self.scriptStep(tab, ran: run.ok == true), decision: decision)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return started(AgentToolResult(status: .timeout, code: "timeout", text: "The script in \(handle) did not settle within \(Self.number(timeoutMilliseconds)) milliseconds. It may still be running in the page.",
                                               structured: ["tab": .string(handle)]))
    }

    /// read_cookies: the cookies of the tab's site and its parent domains in the tab's Persona and engine.
    func readCookies(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState) async -> Outcome {
        let tab: AgentTabInfo, handle: String
        switch readableTab(arguments["tab"]?.stringValue ?? "", client, state: state) {
        case .value(let resolved): (tab, handle) = resolved
        case .outcome(let failure): return failure
        }
        guard let host = tab.url?.host?.lowercased() else { return Self.error("noSite", "\(handle) shows no site.") }
        let activity = beginActing(on: tab.id, usesPage: false, mayAnswer: false)
        defer { acting?.finish(activity) }
        let cookies = await allCookies(of: tab).filter { Self.cookie($0, appliesTo: host) }
        let items: [AgentJSON] = cookies.map { cookie in
            var item: [String: AgentJSON] = ["name": .string(cookie.name), "value": .string(cookie.value), "domain": .string(cookie.domain), "path": .string(cookie.path),
                                             "secure": .bool(cookie.isSecure), "httpOnly": .bool(cookie.isHTTPOnly), "sameSite": .string(cookie.sameSite.rawValue)]
            item["expires"] = cookie.expires.map { .string(ISO8601DateFormatter().string(from: $0)) } ?? .null
            return .object(item)
        }
        let lines = cookies.map { "\($0.name)=\($0.value) (domain \($0.domain), path \($0.path)\($0.isHTTPOnly ? ", HttpOnly" : "")\($0.isSecure ? ", Secure" : ""))" }
        let text = cookies.isEmpty ? "\(handle)'s Persona keeps no cookies for \(host)." : "Cookies for \(host) in \(handle)'s Persona:\n" + Self.limited(lines.joined(separator: "\n"))
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: ["tab": .string(handle), "site": .string(host), "cookies": .array(items)]),
                       site: AgentActivityEntry.site(of: tab.url!))
    }

    /// set_cookie: stores one cookie for the tab's site, or a parent domain of it, in the tab's Persona.
    func setCookie(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let tab: AgentTabInfo, handle: String, decision: AgentActivityEntry.Decision?
        switch await scriptTab(arguments, tool: "set_cookie", client, state: state, box: box) {
        case .value(let resolved): (tab, handle, decision) = resolved
        case .outcome(let failure): return failure
        }
        guard let host = tab.url?.host?.lowercased() else { return Self.error("noSite", "\(handle) shows no site.") }
        guard let name = arguments["name"]?.stringValue, !name.isEmpty, let value = arguments["value"]?.stringValue else { return Self.error("invalidArguments", "set_cookie needs name and value.") }
        var domain = arguments["domain"]?.stringValue?.lowercased() ?? host
        if domain != host, !domain.hasPrefix(".") { domain = "." + domain }
        guard Self.cookie(EngineCookie(name: name, value: value, domain: domain), appliesTo: host) else {
            return Self.error("otherSite", "\(domain) is not \(host) or a parent domain of it.")
        }
        let expires = arguments["expires_in_seconds"].flatMap(Self.integer).map { Date().addingTimeInterval(Double($0)) }
        let cookie = EngineCookie(name: name, value: value, domain: domain, path: arguments["path"]?.stringValue ?? "/", expires: expires,
                                  isSecure: arguments["secure"] == .bool(true) || tab.url?.scheme == "https", isHTTPOnly: arguments["http_only"] == .bool(true))
        let activity = beginActing(on: tab.id, usesPage: false, mayAnswer: false)
        defer { acting?.finish(activity) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            self.host.setCookies([cookie], for: tab.id) { done.resume() }
        }
        let stored = await allCookies(of: tab)
        guard stored.contains(where: {
            $0.domain.lowercased() == cookie.domain && $0.name == cookie.name && $0.path == cookie.path &&
                $0.value == cookie.value && $0.isSecure == cookie.isSecure && $0.isHTTPOnly == cookie.isHTTPOnly
        }) else {
            return Outcome(result: AgentToolResult(status: .error, code: "cookieNotStored", text: "Arch could not verify the cookie in \(handle)."),
                           site: AgentActivityEntry.site(of: tab.url!), decision: decision, ran: true)
        }
        return Outcome(result: AgentToolResult(status: .ok, text: "Stored the cookie \(name) for \(domain) in \(handle)'s Persona.", structured: ["tab": .string(handle), "name": .string(name), "domain": .string(domain)]),
                       site: AgentActivityEntry.site(of: tab.url!), step: "Set a cookie in \(handle)", shownStep: AgentCardText.tabName(tab).map { localized("Set a cookie in \($0)") } ?? localized("Set a cookie"), decision: decision)
    }

    /// delete_cookies: removes the tab's site's cookies with a name, or all of them, from the tab's Persona.
    func deleteCookies(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let tab: AgentTabInfo, handle: String, decision: AgentActivityEntry.Decision?
        switch await scriptTab(arguments, tool: "delete_cookies", client, state: state, box: box) {
        case .value(let resolved): (tab, handle, decision) = resolved
        case .outcome(let failure): return failure
        }
        guard let host = tab.url?.host?.lowercased() else { return Self.error("noSite", "\(handle) shows no site.") }
        let name = arguments["name"]?.stringValue
        let activity = beginActing(on: tab.id, usesPage: false, mayAnswer: false)
        defer { acting?.finish(activity) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            self.host.removeCookies(for: tab.id, where: { Self.cookie($0, appliesTo: host) && (name == nil || $0.name == name) }) { done.resume() }
        }
        let what = name.map { "the cookie \($0)" } ?? "every cookie"
        return Outcome(result: AgentToolResult(status: .ok, text: "Deleted \(what) for \(host) from \(handle)'s Persona.", structured: ["tab": .string(handle), "site": .string(host)]),
                       site: AgentActivityEntry.site(of: tab.url!), step: "Delete cookies in \(handle)", shownStep: AgentCardText.tabName(tab).map { localized("Deleted cookies in \($0)") } ?? localized("Deleted cookies"), decision: decision)
    }

    /// run_script's step as the panel shows it, naming the tab by its title or site: done when the script returned, and as the request when it threw, so that the step's reason follows.
    static func scriptStep(_ tab: AgentTabInfo, ran: Bool) -> String {
        guard let name = AgentCardText.tabName(tab) else { return ran ? localized("Ran a script") : localized("Run a script") }
        return ran ? localized("Ran a script in \(name)") : localized("Run a script in \(name)")
    }

    /// Whether a cookie's domain is the host or one of its parent domains.
    static func cookie(_ cookie: EngineCookie, appliesTo host: String) -> Bool {
        var domain = cookie.domain.lowercased()
        if domain.hasPrefix(".") { domain.removeFirst() }
        return !domain.isEmpty && (host == domain || (cookie.domain.hasPrefix(".") && host.hasSuffix("." + domain)))
    }

    /// Text cut to fit a result.
    static func limited(_ text: String) -> String {
        let room = AgentLimits.resultTextBytes - resultRoom
        guard text.utf8.count > room else { return text }
        var characters = Array(text)
        while String(characters).utf8.count > room { characters.removeLast(max(1, characters.count / 8)) }
        return String(characters) + "\n[cut: the result goes on past what one call returns]"
    }

    private func allCookies(of tab: AgentTabInfo) async -> [EngineCookie] {
        await withCheckedContinuation { continuation in host.cookies(of: tab.id) { continuation.resume(returning: $0) } }
    }

    /// Runs a function expression in the script world, with the user's gesture when asked, nil when the page does not answer within `scriptWait`.
    private func evaluate(_ source: String, in tab: AgentTabInfo, userGesture: Bool = false) async -> Result<String?, any Error>? {
        let host = host
        let pending = AgentOnce<Result<String?, any Error>>()
        let timeout = Task {
            try await Task.sleep(for: .seconds(scriptWait))
            pending.resume(with: nil)
        }
        defer { timeout.cancel() }
        return await withCheckedContinuation { continuation in
            guard pending.begin(continuation) else { return }
            if userGesture {
                host.runPageScriptWithUserGesture(source, world: Self.scriptWorld, in: tab.id) { pending.resume(with: $0) }
            } else {
                host.runPageScript(source, world: Self.scriptWorld, in: tab.id) { pending.resume(with: $0) }
            }
        }
    }
}
