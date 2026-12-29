// The tools that run the agents' page script (docs/agents.md, Page snapshots and refs): `snapshot` with the host's diff, `screenshot` with its limits and the boxes painted over, and the actions `click`, `type`, `fill_input`, `press`, `select_option`, `scroll`, and `hover`, each classified by the policy from the element's facts and asked about on a card when a rule or the mode says so. Each script call and capture has `scriptWait`; a page that does not answer gets `timeout`, and a card whose capture does not answer opens without one. Protected input delivery writes only the checked field and returns status alone. Other actions go as trusted input where the authorized tab offers it (`AgentTrustedInput.swift`) and through DOM events otherwise, and say which (`inputKind`).
import AgentControl
import AppKit
import Foundation

extension AgentToolHost {
    // MARK: Running the script

    /// The page script's reply to an operation in the tab, decoded, or the outcome that ends the call: `timeout` when the page does not answer, as while it shows a dialog, and an error when the script fails or its reply does not read. With `userGesture`, the script runs with the user's gesture (`AgentBrowserHost.runPageScriptWithUserGesture`). With `frame`, it runs in that frame's document (`AgentPageDocument`). With `acted`, input of the action already went to the page, so a question that holds the page came after it.
    func pageScript<Reply: Decodable>(_ operation: AgentPageOperation, in tab: AgentTabInfo, as type: Reply.Type, handle: String = "", userGesture: Bool = false, frame: String? = nil, acted: Bool = false) async -> Resolved<Reply> {
        guard !Task.isCancelled else { return .outcome(Self.ended) }
        let activity = beginActing(on: tab.id)
        defer { acting?.finish(activity) }
        let host = host
        /// The question that holds the page's scripts, if one waits.
        func question() -> AgentWaitingDialog? {
            host.waitingDialog(in: tab.id).flatMap { $0.kind.holdsPage ? $0 : nil }
        }
        /// The action ran, and the page asked a question.
        func dialogShown() -> Outcome {
            let name = handle.isEmpty ? "The tab" : handle
            let kind = question().map { "a \($0.kind.rawValue) dialog" } ?? "a dialog"
            return Outcome(result: AgentToolResult(status: .ok, code: "dialogShown", text: "Done. \(name) now shows \(kind), which holds the page until it is answered. Answer it with answer_dialog; the event below gives its text."))
        }
        if question() != nil {
            return .outcome(acted ? dialogShown() : Self.error("dialogOpen", "Nothing ran. Answer the open dialog with answer_dialog first."))
        }
        let wait = scriptWait
        let source = AgentPageScripts.source(for: operation)
        let pending = AgentOnce<Result<String?, any Error>>()
        let timeout = Task {
            try await Task.sleep(for: .seconds(wait))
            pending.resume(with: nil)
        }
        defer { timeout.cancel() }
        // A question the action made the page ask, as an alert or a prompt, holds the script until it is answered, so the call ends once it shows and says how to answer it.
        let dialogWatch = Task {
            while !Task.isCancelled {
                try await Task.sleep(for: .milliseconds(100))
                if question() != nil { pending.resume(with: .failure(PageQuestionShown())) }
            }
        }
        defer { dialogWatch.cancel() }
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard pending.begin(continuation) else { return }
                if let frame {
                    host.runPageScript(source, world: AgentPageScripts.world, in: tab.id, frame: frame, userGesture: userGesture) { pending.resume(with: $0) }
                } else if userGesture {
                    host.runPageScriptWithUserGesture(source, world: AgentPageScripts.world, in: tab.id) { pending.resume(with: $0) }
                } else {
                    host.runPageScript(source, world: AgentPageScripts.world, in: tab.id) { pending.resume(with: $0) }
                }
            }
        } onCancel: {
            pending.resume(with: nil)
        }
        guard !Task.isCancelled else { return .outcome(Self.ended) }
        switch answer {
        case nil:
            return .outcome(Outcome(result: AgentToolResult(status: .timeout, code: "notResponding", text: "\(handle.isEmpty ? "The tab" : handle) shows a dialog or does not respond. If it shows a dialog, answer it with answer_dialog; otherwise call wait_for and try again.")))
        case .failure(let error as PageQuestionShown)?:
            _ = error
            return .outcome(dialogShown())
        case .failure?, .success(nil)?:
            return .outcome(Self.error("unreadable", "\(handle.isEmpty ? "The tab" : handle) has no document Arch can read, as while it shows an engine's error page."))
        case .success(let text?)?:
            guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(text.utf8)) else { return .outcome(Self.error("unreadable", "Arch could not read \(handle)'s answer.")) }
            return .value(reply)
        }
    }

    /// After a script ran: the tab's page may have moved on, and the user may have taken the tab over.
    private func stillReadable(_ tab: AgentTabInfo, handle: String, reportedURL: String, _ client: AgentToolClient, state: AgentGrantState) -> Outcome? {
        stillReadable(tab, handle: handle, reportedURL: reportedURL) { mayStillRead($0, as: tab, handle: handle, client, state: state) }
    }

    private func stillReadable(_ tab: AgentTabInfo, handle: String, reportedURL: String, mayRead: (AgentTabInfo) -> Bool) -> Outcome? {
        guard let current = host.tabs(withIDs: [tab.id]).first else { return Self.error("tabNotFound", "\(handle) is closed.") }
        guard mayRead(current) else {
            return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle))
        }
        let address = URL(string: reportedURL)
        guard tab.documentID == current.documentID, tab.url == current.url, tab.url == address else {
            return Self.error("pageChanged", "\(handle) changed pages. Read the current page again.")
        }
        return nil
    }

    /// Whether the mode or plugin grant reveals field values and frames of other sites.
    private func reveals(_ client: AgentToolClient) -> Bool {
        if let level = client.pluginLevel { return level != .readOnly && client.pluginAutomaticallyApproves }
        return client.level == .actInAgentTabs || client.level == .alwaysAllow
    }

    /// An explicit reveal asks once in Ask Before Acting; ordinary reads retain their masked form.
    func revealValues(_ arguments: [String: AgentJSON], tab: AgentTabInfo, handle: String, client: AgentToolClient, state: AgentGrantState, box: AgentCallBox?) async -> Resolved<Bool> {
        if arguments["reveal"] == .bool(false) { return .value(false) }
        if reveals(client) { return .value(true) }
        guard arguments["reveal"] == .bool(true) else { return .value(false) }
        guard AgentModeVerdict.standard(client.level) != .refuses else {
            return .outcome(Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: "Read Only does not reveal field values.")))
        }
        let sentence = "Read field values, including passwords and payment details, in \(handle)"
        let shown = localized("Read field values, including passwords and payment details, in “\(Self.shownPageName(tab.title, url: tab.url))”")
        var card = await stepCard(sentence, ask: AgentAsk(rules: [.p15], isSensitive: true), tab: tab, handle: handle, client: client, state: state,
                                  element: nil, exactText: nil, typing: false, shown: shown)
        // Act in Agent Tabs and Always Allow reveal values without asking (`reveals(_:)`).
        card.modeDecides = AgentModeVerdict.standard
        box?.approvalID = card.id
        let answer = await request(card, for: client)
        if let outcome = answerOutcome(answer, card: card, handle: handle, client: client) { return .outcome(outcome) }
        guard !Task.isCancelled, client.isCurrent else { return .outcome(Self.ended) }
        guard AgentModeVerdict.standard(client.level) != .refuses else {
            return .outcome(Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: "Read Only does not reveal field values.")))
        }
        if let changed = stillReadable(tab, handle: handle, reportedURL: tab.url?.absoluteString ?? "", client, state: state) { return .outcome(changed) }
        return .value(true)
    }

    /// Shared tabs keep values masked while the mode or grant asks before acting or allows only reading.
    private func isShared(_ tab: AgentTabInfo, _ client: AgentToolClient, state: AgentGrantState) -> Bool {
        guard case .shared = access(to: tab, client, state: state) else { return false }
        return !reveals(client)
    }

    /// The engine's capture of the tab, `.some(nil)` when the engine gives no image, and nil when it does not answer within `scriptWait`, as a busy page or a tab no window shows may not.
    private func capture(_ tab: AgentTabInfo, fullPage: Bool) async -> NSImage?? {
        guard !Task.isCancelled else { return nil }
        let activity = beginActing(on: tab.id)
        defer { acting?.finish(activity) }
        let host = host
        let wait = scriptWait
        let once = AgentOnce<NSImage?>()
        let timeout = Task {
            try await Task.sleep(for: .seconds(wait))
            once.resume(with: nil)
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard once.begin(continuation) else { return }
                host.capture(tab.id, fullPage: fullPage) { once.resume(with: .some($0)) }
            }
        } onCancel: {
            once.resume(with: nil)
        }
    }

    // MARK: snapshot

    func snapshot(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox? = nil) async -> Outcome {
        let handle = arguments["tab"]?.stringValue ?? ""
        let tab: AgentTabInfo
        switch readableTab(handle, client, state: state) {
        case .value(let resolved): tab = resolved.0
        case .outcome(let failure): return failure
        }
        let reveal: Bool
        switch await revealValues(arguments, tab: tab, handle: handle, client: client, state: state, box: box) {
        case .value(let allowed): reveal = allowed
        case .outcome(let failure): return failure
        }
        let shared = isShared(tab, client, state: state) && !reveal
        let pages = state.activity(of: tab.id).pages
        // A session's Stop and Take Over replace its store, so that an outline begun before them leaves no refs or diff.
        let store = state.snapshots
        return await snapshot(arguments, tab: tab, handle: handle, access: shared ? .shared : .owned, reveal: reveal, store: store, pages: pages) { current in
            state.snapshots === store && state.activity(of: tab.id).pages == pages && (isShared(current, client, state: state) && !reveal) == shared
                && mayStillRead(current, as: tab, handle: handle, client, state: state)
        }
    }

    /// How the client may use the tab that an outline describes, which the outline's header says.
    enum OutlineAccess {
        /// `run` is a hook's agent run, whose actions follow its grant.
        case owned, shared, run

        var description: String {
            switch self {
            case .owned: return ""
            case .shared: return " \u{00B7} shared by the user; actions follow the selected access mode"
            case .run: return " \u{00B7} hook run; actions follow its grant"
            }
        }
    }

    func snapshot(_ arguments: [String: AgentJSON], tab: AgentTabInfo, handle: String, access: OutlineAccess, reveal: Bool = false, store: AgentSnapshotStore, pages: Int,
                  mayRead: (AgentTabInfo) -> Bool) async -> Outcome {
        guard !Task.isCancelled else { return Self.ended }
        guard mayRead(tab) else { return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle)) }
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
        let full = arguments["mode"]?.stringValue == "full"
        var target: AgentRefTarget?
        if let ref = arguments["ref"]?.stringValue {
            guard let record = store.current(tab, pages: pages), let entry = record.refs[ref], let resolved = AgentRefTarget(ref, fingerprint: entry.fingerprint) else {
                return Self.stale(handle)
            }
            target = resolved
        }
        let prior = store.current(tab, pages: pages)
        // A subtree in a frame comes from that frame's own document.
        var document = AgentPageDocument.main
        var local = target
        if let target, let prior {
            guard let place = await place(of: target, record: prior, in: tab, handle: handle) else { return Self.stale(handle) }
            (document, local) = place
        }
        var reply: AgentSnapshotReply
        switch await pageScript(.snapshot(full: full, ref: local, shared: access != .owned, reveal: reveal), in: tab, as: AgentSnapshotReply.self, handle: handle, frame: document.frame) {
        case .value(let value): reply = value
        case .outcome(var failure):
            failure.site = site
            return failure
        }
        guard !Task.isCancelled else { return Self.ended }
        if let refusal = stillReadable(tab, handle: handle, reportedURL: document == .main ? reply.url : tab.url?.absoluteString ?? "", mayRead: mayRead) { return refusal }
        if reply.stale == true { return Self.stale(handle) }
        guard let url = document == .main ? URL(string: reply.url) : tab.url else { return Self.error("unreadable", "\(handle) has no document Arch can read.") }
        // A new page's snapshot starts the record again; a subtree's adds its refs to the record of the same page.
        var record = prior ?? AgentSnapshotRecord(url: url, documentID: tab.documentID, ownerID: tab.agentOwnerID, document: pages, refs: [:], lines: [])
        if target == nil { record.refs = [:] }
        if target == nil, prior?.documentID != tab.documentID { record.frames = [:] }
        reply.nodes = await joinFrames(reply.nodes, path: document.path, isMain: document == .main, full: full, shared: access != .owned, reveal: reveal, tab: tab, handle: handle, routes: &record.frames)
        let lines = outline(reply.nodes, full: full, access: access, pageURL: url)
        for node in reply.nodes {
            guard let ref = node.ref, let fingerprint = node.fingerprint else { continue }
            record.refs[ref] = AgentSnapshotRecord.Ref(fingerprint: fingerprint, href: node.href.flatMap(URL.init(string:)))
        }
        // The first line of the in-memory diff baseline names the outline mode.
        let mode = full ? "full" : "interactive"
        let previous = prior?.lines
        let number = (store.counts[tab.id] ?? 0) + 1
        store.counts[tab.id] = number
        if target == nil { record.lines = [mode] + lines }

        var shown = lines
        var note: String?
        if arguments["diff"] == .bool(true) {
            if target != nil {
                note = "A snapshot of a subtree shows its outline without a diff."
            } else if let previous, previous.first != mode {
                note = "The snapshot mode changed, so this snapshot shows the whole outline."
            } else if let previous {
                let difference = lines.difference(from: previous.dropFirst())
                shown = difference.removals.map { if case .remove(_, let line, _) = $0 { return "- " + line } else { return "" } }
                    + difference.insertions.map { if case .insert(_, let line, _) = $0 { return "+ " + line } else { return "" } }
                if shown.isEmpty { note = "Nothing changed since the last snapshot of \(handle)." }
            } else {
                note = "This is the first snapshot of the current document in \(handle), so it shows the whole outline."
            }
        }
        let limit = arguments["max_chars"].flatMap(Self.integer) ?? AgentLimits.snapshotDefaultCharacters
        // The page's title is cut as other page names are, and the header counts toward the result's bytes.
        let title = reply.title.count > AgentLimits.pageNameCharacters ? String(reply.title.prefix(AgentLimits.pageNameCharacters)) + "\u{2026}" : reply.title
        let header = "page \u{201C}\(Self.quoted(title))\u{201D} \(Self.shortAddress(url))"
        var kept: [String] = []
        var characters = 0
        var bytes = header.utf8.count
        for line in shown {
            guard characters + line.count + 1 <= limit, bytes + line.utf8.count + 1 <= AgentLimits.resultTextBytes - Self.resultRoom - 400 else { break }
            kept.append(line)
            characters += line.count + 1
            bytes += line.utf8.count + 1
        }
        store.records[tab.id] = record
        let block = AgentUntrusted.wrap(([header] + kept).joined(separator: "\n"), url: url)
        var text = ["\(handle) \u{00B7} \(tab.engine.rawValue) \u{00B7} snapshot \(number)\(full ? " \u{00B7} full" : "")\(target.map { " \u{00B7} \($0.ref)" } ?? "")\(access.description)", block]
        var structured: [String: AgentJSON] = ["tab": .string(handle), "url": .string(AgentAddress.reduced(url).absoluteString), "snapshot": .number(Double(number)),
                                               "mode": .string(mode), "refs": .number(Double(record.refs.count)), "outline": .string(block)]
        if let note { text.append(note) }
        if kept.count < shown.count {
            text.append("The outline was cut at \(Self.number(characters)) characters after \(kept.count) of \(shown.count) lines. Ask for less with mode interactive or a ref, raise max_chars up to \(Self.number(AgentLimits.snapshotMaximumCharacters)), or read the text with read_text.")
            structured["limits"] = ["snapshotCharacters": .number(Double(limit)), "leftOutLines": .number(Double(shown.count - kept.count))]
        }
        let warns = AgentPolicy.addressesAgents(block)
        if warns { structured["addressesAgents"] = true }
        var outcome = Outcome(result: AgentToolResult(status: .ok, text: text.joined(separator: "\n"), structured: .object(structured)), site: site,
                              step: "Read the outline of \(handle) on \(site ?? "a page")" + (warns ? ". This page contains text addressed to AI agents." : ""))
        // The panel names the tab by its title, or its site, never by the handle agents use.
        let shownSite = AgentCardText.site(of: tab.url)
        let read = AgentCardText.tabTitle(tab).map { title in shownSite.map { localized("Read the outline of \(title) on \($0)") } ?? localized("Read the outline of \(title)") }
            ?? shownSite.map { localized("Read the outline of \($0)") } ?? localized("Read the page outline")
        outcome.shownStep = warns ? read + " \u{00B7} " + localized("This page contains text addressed to AI agents.") : read
        return outcome
    }

    /// The outline's nodes of one document with the frames of other sites in it joined in, each read by its own document's script, and every frame's refs numbered for the whole page: a frame keeps the number its path had in the page's record, and a new one takes the next, so that a ref names the same element in every document's walk (`AgentFrameRoute`). A frame whose script does not answer stays listed as not read.
    private func joinFrames(_ nodes: [AgentOutlineNode], path: [Int], isMain: Bool, full: Bool, shared: Bool, reveal: Bool, tab: AgentTabInfo, handle: String,
                            routes: inout [Int: AgentFrameRoute]) async -> [AgentOutlineNode] {
        var others: [[Int]: AgentSnapshotReply] = [:]
        if nodes.contains(where: { $0.otherSite == true && $0.path != nil }) {
            let host = host
            let frames = await withCheckedContinuation { continuation in host.pageFrames(of: tab.id) { continuation.resume(returning: $0) } }
            for frame in frames.prefix(Self.frameLookupLimit) {
                guard case .value(let reply) = await pageScript(.snapshot(full: full, ref: nil, shared: shared, reveal: reveal), in: tab, as: AgentSnapshotReply.self, handle: handle, frame: frame.id),
                      let framePath = reply.path, !framePath.isEmpty, others[framePath] == nil, reply.stale != true else { continue }
                others[framePath] = reply
            }
        }
        func number(_ framePath: [Int], mainFrame: Int?) -> Int {
            if let known = routes.first(where: { $0.value.path == framePath })?.key { return known }
            let next = (routes.keys.max() ?? 0) + 1
            routes[next] = AgentFrameRoute(path: framePath, mainFrame: mainFrame)
            return next
        }
        func join(_ nodes: [AgentOutlineNode], path: [Int], isMain: Bool, depth: Int, level: Int) -> [AgentOutlineNode] {
            // The document's own frame numbers, by path.
            var paths: [Int: [Int]] = [0: path]
            for node in nodes where node.role == "frame" { if let frame = node.frame, let framePath = node.path { paths[frame] = framePath } }
            var joined: [AgentOutlineNode] = []
            for var node in nodes {
                node.depth += depth
                if node.role == "frame", let frame = node.frame, let framePath = node.path { _ = number(framePath, mainFrame: isMain && node.otherSite != true ? frame : nil) }
                if let ref = node.ref, let target = AgentRefTarget(ref), !(target.frame == 0 && path.isEmpty) {
                    if let framePath = paths[target.frame] {
                        node.ref = AgentRefTarget(frame: number(framePath, mainFrame: isMain ? target.frame : nil), index: target.index, fingerprint: target.fingerprint).ref
                    } else if isMain {
                        // A frame whose path its script could not read is reached through the main frame's walk alone.
                        node.ref = AgentRefTarget(frame: number([-1, target.frame], mainFrame: target.frame), index: target.index, fingerprint: target.fingerprint).ref
                    } else {
                        node.ref = nil
                    }
                }
                let inner = node.otherSite == true ? node.path.flatMap { others[$0] } : nil
                if inner != nil { node.read = true }
                joined.append(node)
                if let inner, let framePath = node.path, level < 8 {
                    joined += join(inner.nodes, path: framePath, isMain: false, depth: node.depth + 1, level: level + 1)
                }
            }
            return joined
        }
        return join(nodes, path: path, isMain: isMain, depth: 0, level: 0)
    }

    /// The outline's lines from the script's nodes, with the policy's annotations. Interactive mode leaves out landmarks that hold nothing; a subtree starts at depth 0.
    private func outline(_ nodes: [AgentOutlineNode], full: Bool, access: OutlineAccess, pageURL: URL) -> [String] {
        let base = nodes.first?.depth ?? 0
        var lines: [String] = []
        for (index, node) in nodes.enumerated() {
            let isContainer = node.ref == nil && node.role != "text" && node.role != "heading" && node.role != "img" && node.role != "frame"
            if isContainer, !full {
                let next = nodes.dropFirst(index + 1).first
                if next == nil || next!.depth <= node.depth { continue }
            }
            lines.append(String(repeating: "  ", count: max(0, node.depth - base)) + "- " + line(for: node, access: access, pageURL: pageURL))
        }
        return lines
    }

    private func line(for node: AgentOutlineNode, access: OutlineAccess, pageURL: URL) -> String {
        if node.role == "text" { return "text \u{201C}\(Self.quoted(node.text ?? ""))\u{201D}" }
        var line = node.role
        if let name = node.name, !name.isEmpty { line += " \u{201C}\(Self.quoted(name))\u{201D}" }
        if let ref = node.ref { line += " [\(ref)]" }
        if let level = node.level { line += " level=\(level)" }
        switch node.valueClass {
        case .hidden?: line += node.value.map { " value=\u{201C}\(Self.quoted($0))\u{201D}" } ?? " value hidden"
        case .personal?: line += node.value.map { " value=\u{201C}\(Self.quoted($0))\u{201D}" } ?? " value=<personal>"
        case nil: if let value = node.value { line += " value=\u{201C}\(Self.quoted(value))\u{201D}" }
        }
        if let checked = node.checked { line += checked ? " checked" : " not checked" }
        if node.disabled == true { line += " disabled" }
        if let href = node.href.flatMap(URL.init(string:)) { line += " \u{2192} \(Self.shortAddress(href))" }
        if node.submits == true { line += " submits form" }
        if node.role == "frame" {
            if let frame = node.frameURL.flatMap(URL.init(string:)), AgentPolicy.isChallengeFrame(frame) { return line + " (a CAPTCHA or bot check frame; solving it follows the session's mode, as any step does)" }
            if node.otherSite == true { line += node.read == true ? " (another site)" : " (another site; not read)" }
        }
        if let annotation = annotation(for: node, access: access) { line += " " + annotation }
        return line
    }

    /// What the outline notes of an element before the agent tries: a file input, whose chooser the agent answers with choose_files. Whether a step asks follows the mode, which `session_info` names.
    private func annotation(for node: AgentOutlineNode, access: OutlineAccess) -> String? {
        guard node.ref != nil else { return nil }
        let facts = AgentElementFacts(tag: "", role: node.role, name: node.name ?? "", inputType: node.inputType, valueClass: node.valueClass, isEditable: node.isEditable ?? false,
                                      isFileInput: node.isFileInput ?? false, submitsForm: node.submits ?? false, formFields: node.formFields ?? [])
        // A click opens the page's chooser, which the agent answers with choose_files, or the user where the mode asks (P7).
        if facts.isFileInput { return "(click, then choose_files)" }
        // Whether a step asks the user follows the session's mode, which `session_info` names; the outline marks no element for it.
        return nil
    }

    /// Text a page chose, inside the outline's quotes.
    static func quoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{201D}", with: "\u{201D}\u{201D}").replacingOccurrences(of: "\n", with: " ")
    }

    /// An address as the outline shows it: host and path, without scheme, query, or fragment.
    static func shortAddress(_ url: URL) -> String {
        let reduced = AgentAddress.reduced(url)
        guard let host = reduced.host else { return reduced.absoluteString }
        return host + (reduced.port.map { ":\($0)" } ?? "") + (reduced.path.isEmpty ? "/" : reduced.path)
    }

    // MARK: screenshot

    func screenshot(_ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox? = nil) async -> Outcome {
        let handle = arguments["tab"]?.stringValue ?? ""
        let tab: AgentTabInfo
        switch readableTab(handle, client, state: state) {
        case .value(let resolved): tab = resolved.0
        case .outcome(let failure): return failure
        }
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
        let area = arguments["area"]?.stringValue ?? "viewport"
        let reveal: Bool
        switch await revealValues(arguments, tab: tab, handle: handle, client: client, state: state, box: box) {
        case .value(let allowed): reveal = allowed
        case .outcome(let failure): return failure
        }
        let shared = isShared(tab, client, state: state) && !reveal
        // With reveal, a frame of another site shows, whatever its site.
        let shown: (AgentBoxesReply) -> AgentBoxesReply = { reply in
            guard reveal else { return reply }
            var kept = reply
            kept.boxes.removeAll { box in
                box.kind == "frame" && box.url.flatMap(URL.init(string:)) != nil
            }
            return kept
        }
        var element: AgentBox?
        if area != "viewport", area != "full" {
            guard let record = currentSnapshot(of: tab, state: state), let entry = record.refs[area], let target = AgentRefTarget(area, fingerprint: entry.fingerprint) else {
                return AgentRefTarget(area) == nil ? Self.error("invalidArguments", "area must be viewport, full, or a ref such as e5.") : Self.stale(handle)
            }
            // An agent tab scrolls the element into view; a tab the user shared stays where the user left it.
            guard let (document, local) = await place(of: target, record: record, in: tab, handle: handle) else { return Self.stale(handle) }
            switch await pageScript(.element(local, scroll: !shared), in: tab, as: AgentElementReply.self, handle: handle, frame: document.frame) {
            case .outcome(var failure):
                failure.site = site
                return failure
            case .value(let reply):
                if reply.problem == "stale" || reply.problem == "notFound" { return Self.stale(handle) }
                guard var bounds = reply.facts?.box else { return Self.stale(handle) }
                func isOutside(_ viewport: AgentSize?) -> Bool {
                    guard let viewport else { return false }
                    return bounds.x + bounds.w <= 0 || bounds.y + bounds.h <= 0 || bounds.x >= viewport.w || bounds.y >= viewport.h
                }
                var outside = isOutside(reply.viewport)
                if !document.path.isEmpty {
                    guard let (origin, main) = await frameOrigin(of: document.path, in: tab, handle: handle, scroll: !shared) else { return Self.stale(handle) }
                    bounds.x += origin.x
                    bounds.y += origin.y
                    // A frame taller than the window shows the element in its own viewport while the capture, of the main frame's, does not.
                    outside = outside || isOutside(AgentSize(w: main.left + main.w, h: main.top + main.h))
                }
                element = bounds
                if outside {
                    return Self.error("notInteractable", "\(area) in \(handle) is outside the viewport" + (shared
                        ? ", and Arch does not scroll a tab the user shared for a screenshot. Take one of the viewport, or scroll there first, which asks the user."
                        : ". Take one of the viewport, or scroll there first."))
                }
            }
        }
        var full = area == "full"
        var tookViewport = false
        var capture: AgentScreenshot.Capture?
        // The boxes are read before and after each capture; a page whose private fields moved meanwhile gets one more capture, then no screenshot.
        for _ in 0 ..< 2 {
            let before: AgentBoxesReply
            switch await pageScript(.boxes(shared: shared, reveal: reveal), in: tab, as: AgentBoxesReply.self, handle: handle) {
            case .value(let reply): before = shown(reply)
            case .outcome(var failure):
                failure.result.content.append(.text("A tab whose page does not answer gets no screenshot."))
                failure.site = site
                return failure
            }
            if let refusal = stillReadable(tab, handle: handle, reportedURL: before.url, client, state: state) { return refusal }
            // Chromium's full-page capture (`captureBeyondViewport`) lays the page out again at its full height, where a fixed dialog or a field below a viewport-high banner moves away from the boxes read in the page's own layout, and the page is back before the boxes are read again. So a Chromium page with anything to paint over gets a screenshot of its viewport instead, whose boxes hold, and the result says so.
            if full, tab.engine == .chromium, !before.boxes.isEmpty {
                full = false
                tookViewport = true
            }
            guard let answer = await self.capture(tab, fullPage: full) else {
                if Task.isCancelled { return Self.ended }
                return Outcome(result: AgentToolResult(status: .timeout, code: "notResponding", text: "\(handle) does not respond to Arch's capture, so it gives no screenshot. Read it with snapshot.",
                                                       structured: ["tab": .string(handle)]), site: site)
            }
            guard let image = answer, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil), !AgentScreenshot.isBlank(cgImage) else {
                return Outcome(result: AgentToolResult(status: .error, code: "notVisible", text: "\(handle) cannot be captured while no window shows it. Read it with snapshot.",
                                                       structured: ["tab": .string(handle)]), site: site)
            }
            guard case .value(let afterReply) = await pageScript(.boxes(shared: shared, reveal: reveal), in: tab, as: AgentBoxesReply.self, handle: handle) else { break }
            let after = shown(afterReply)
            if let refusal = stillReadable(tab, handle: handle, reportedURL: after.url, client, state: state) { return refusal }
            if after == before {
                capture = AgentScreenshot.Capture(image: cgImage, boxes: before, fullPage: full)
                break
            }
        }
        guard let capture else {
            return Outcome(result: AgentToolResult(status: .error, code: "notStable", text: "\(handle)'s page kept moving while Arch captured it, so it gives no screenshot. Try again once the page is still.",
                                                   structured: ["tab": .string(handle)]), site: site)
        }
        guard let shot = AgentScreenshot.encode(capture, element: element) else { return Self.error("unreadable", "Arch could not encode \(handle)'s screenshot.") }
        let what = full ? "the full page" : element != nil ? "the element \(area)" : "the viewport"
        var text = "\(handle): a screenshot of \(what), \(Self.number(shot.width)) \u{00D7} \(Self.number(shot.height)) pixels, JPEG."
        if tookViewport { text += " Chromium's full-page capture lays the page out again, which would move the fields and frames Arch paints over, so this is the viewport; scroll and take more for the rest of the page." }
        if shot.painted > 0 { text += " Arch painted over \(shot.painted == 1 ? "1 private field or frame" : "\(shot.painted) private fields and frames")." }
        if !full, element == nil {
            let viewport = capture.boxes.viewport
            text += " The viewport is \(Self.number(Int(viewport.w))) \u{00D7} \(Self.number(Int(viewport.h))) CSS pixels; click and hover take x and y in them, so scale the image's pixels by \(String(format: "%.3g", viewport.w / Double(max(shot.width, 1))))."
        }
        if shot.cutAtCSSHeight { text += " The page is taller than \(Self.number(AgentLimits.screenshotFullPageCSSHeight)) CSS pixels, so the image ends there." }
        var structured: [String: AgentJSON] = ["tab": .string(handle), "area": .string(area), "width": .number(Double(shot.width)), "height": .number(Double(shot.height)),
                                               "painted": .number(Double(shot.painted)), "cut": .bool(shot.cutAtCSSHeight), "mimeType": "image/jpeg"]
        // The page the capture shows, reduced as `read_text` gives it, from which an API-key session names the image's source.
        if let url = URL(string: capture.boxes.url) ?? tab.url { structured["url"] = .string(AgentAddress.reduced(url).absoluteString) }
        var result = AgentToolResult(status: .ok, text: text, structured: .object(structured))
        result.content.append(.image(shot.data, mimeType: "image/jpeg"))
        var outcome = Outcome(result: result, site: site, step: "Took a screenshot of \(handle) on \(site ?? "a page")")
        let shownSite = AgentCardText.site(of: tab.url)
        outcome.shownStep = AgentCardText.tabTitle(tab).map { title in shownSite.map { localized("Took a screenshot of \(title) on \($0)") } ?? localized("Took a screenshot of \(title)") }
            ?? shownSite.map { localized("Took a screenshot of \($0)") } ?? localized("Took a screenshot")
        return outcome
    }

    // MARK: Actions

    func act(_ tool: String, _ arguments: [String: AgentJSON], _ client: AgentToolClient, state: AgentGrantState, box: AgentCallBox) async -> Outcome {
        let handle = arguments["tab"]?.stringValue ?? ""
        var tab: AgentTabInfo
        switch readableTab(handle, client, state: state) {
        case .value(let resolved): tab = resolved.0
        case .outcome(let failure): return failure
        }
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
        if tool == "scroll", (arguments["ref"] == nil) == (arguments["direction"] == nil) { return Self.error("invalidArguments", "scroll takes ref or direction.") }
        if tool == "scroll", arguments["amount"] != nil, arguments["direction"] == nil { return Self.error("invalidArguments", "scroll takes amount only with direction.") }
        if tool == "click", Self.button(arguments["button"]?.stringValue) == nil { return Self.error("invalidArguments", "button must be left, right, or middle.") }
        // `drag` ends at to_ref, or at the point to_x, to_y of the viewport.
        var dragToPoint: AgentPoint?
        var dragToRef: String?
        if tool == "drag" {
            let x = arguments["to_x"].flatMap(Self.integer), y = arguments["to_y"].flatMap(Self.integer)
            guard (x == nil) == (y == nil) else { return Self.error("invalidArguments", "drag takes to_x and to_y together.") }
            if let x, let y { dragToPoint = AgentPoint(x: Double(x), y: Double(y)) }
            dragToRef = arguments["to_ref"]?.stringValue
            guard (dragToPoint == nil) == (dragToRef != nil) else { return Self.error("invalidArguments", "drag takes to_ref, or to_x and to_y.") }
        }
        // `click`, `hover`, and `drag` take a ref, or a point of the viewport.
        var point: AgentPoint?
        if tool == "click" || tool == "hover" || tool == "drag" {
            let x = arguments["x"].flatMap(Self.integer), y = arguments["y"].flatMap(Self.integer)
            guard (x == nil) == (y == nil) else { return Self.error("invalidArguments", "\(tool) takes x and y together.") }
            if let x, let y { point = AgentPoint(x: Double(x), y: Double(y)) }
            guard (point == nil) == (arguments["ref"] != nil) else { return Self.error("invalidArguments", "\(tool) takes ref, or x and y.") }
        }
        if Task.isCancelled { return Self.ended }
        guard let afterRate = host.tabs(withIDs: [tab.id]).first, mayStillRead(afterRate, as: tab, handle: handle, client, state: state) else {
            return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site)
        }
        guard afterRate.documentID == tab.documentID, afterRate.url == tab.url else { return Self.stale(handle) }
        let filling = tool == "fill_input"
        var protectedField: AgentProtectedField?
        var target: AgentRefTarget?
        // The document that holds the element, and the element's ref and point in that document (`AgentPageDocument`).
        var frameDocument = AgentPageDocument.main
        var local: AgentRefTarget?
        var localPoint: AgentPoint?
        if let ref = arguments["ref"]?.stringValue {
            guard let record = currentSnapshot(of: tab, state: state), let entry = record.refs[ref], let resolved = AgentRefTarget(ref, fingerprint: entry.fingerprint) else { return Self.stale(handle) }
            target = resolved
            if filling {
                guard let origin = AgentInputKind.origin(of: record.url), !entry.fingerprint.isEmpty,
                      let input = arguments["input"]?.stringValue, !input.isEmpty else { return Self.error("invalidArguments", "A protected input and an HTTPS page are required.") }
                // Only the main page's own walk can deliver, including into its same-origin frames.
                var field = resolved
                if let route = record.frames[field.frame] {
                    guard let frame = route.mainFrame else { return Self.stale(handle) }
                    field.frame = frame
                }
                protectedField = AgentProtectedField(ref: field, address: record.url.absoluteString, origin: origin)
            } else {
                guard let place = await place(of: resolved, record: record, in: tab, handle: handle) else { return Self.stale(handle) }
                (frameDocument, local) = place
            }
        } else if filling {
            return Self.error("invalidArguments", "A field ref is required.")
        }
        let access = self.access(to: tab, client, state: state)
        // In Act in Agent Tabs and Always Allow, a tab the user shared for acting takes actions as an agent tab does: scrolled into view. In every tab, a page's file chooser that the client's click opens comes to the client as in its agent tabs (P7). All tabs run the target check needed for trusted input, which begins only after the mode allows the action.
        let actsAsOwn = access == .agentTab || (access == .shared(acting: true) && reveals(client))
        let shared = !actsAsOwn
        // The element's facts, which the policy reads; `press` without a ref reads the focused element. An agent tab scrolls the element into view to check that nothing covers it; a tab the user shared does not move before the user decides, and the action checks the cover once allowed.
        var facts: AgentElementFacts?
        var visual: AgentVisualViewport?
        let original = tab
        func inputTabIsCurrent() -> Bool {
            guard !Task.isCancelled, client.isCurrent, let current = host.tabs(withIDs: [original.id]).first,
                  current.showsSameDocument(as: original), mayStillRead(current, as: original, handle: handle, client, state: state),
                  self.access(to: current, client, state: state) == access,
                  let target, let snapshot = currentSnapshot(of: current, state: state) else { return false }
            return snapshot.refs[target.ref]?.fingerprint == target.fingerprint
        }
        func manualInputRequired() -> Outcome {
            return Self.error("manualInputRequired", "Arch cannot fill this field. Call hand_to_user so the user can enter it directly.")
        }
        var inputKind: AgentInputKind?
        if let protectedField {
            guard inputTabIsCurrent() else { return Self.stale(handle) }
            let result = await pageScript(.protectedInput(protectedField, scroll: !shared), in: tab, as: AgentElementReply.self, handle: handle)
            guard inputTabIsCurrent() else { return Self.stale(handle) }
            guard case .value(let reply) = result, reply.url == protectedField.address, reply.problem != "stale" else { return Self.stale(handle) }
            guard let field = reply.facts, field.isEditable else { return manualInputRequired() }
            switch (field.tag, field.inputType) {
            case ("input", "password"): inputKind = .password
            case ("input", "text"), ("input", "email"), ("input", "search"), ("input", "tel"), ("input", "url"), ("textarea", nil): inputKind = .text
            default: return manualInputRequired()
            }
            facts = field
        } else if let point {
            localPoint = point
            var answer: AgentElementReply?
            // A point in a frame of another site: that frame's own script reads what lies there, down as many frames as the point is in.
            for _ in 0 ..< 6 {
                switch await pageScript(.elementAt(localPoint!), in: tab, as: AgentElementReply.self, handle: handle, frame: frameDocument.frame) {
                case .outcome(var failure):
                    failure.site = site
                    return failure
                case .value(let reply):
                    if visual == nil { visual = reply.visual }
                    if reply.problem == "inOtherFrame", let path = reply.path, let inner = reply.local, let found = await self.document(at: path, in: tab, handle: handle) {
                        frameDocument = found
                        localPoint = inner
                        continue
                    }
                    answer = reply
                }
                break
            }
            if let reply = answer {
                if let problem = reply.problem {
                    let place = "(\(Self.number(Int(point.x))), \(Self.number(Int(point.y))))"
                    let text = switch problem {
                    case "offscreen": "\(place) is outside \(handle)'s viewport. Take a viewport screenshot for its size."
                    case "inOtherFrame": "\(place) in \(handle) is in a frame of another site (\(reply.cover.map { AgentUntrusted.wrap($0, url: nil) } ?? "a frame")) whose page Arch cannot read now. Take a new snapshot."
                    case "disabled": "What lies at \(place) in \(handle) is disabled."
                    default: "Nothing Arch can reach lies at \(place) in \(handle)."
                    }
                    return Outcome(result: AgentToolResult(status: .error, code: "notInteractable", text: text, structured: ["tab": .string(handle)]), site: site)
                }
                facts = reply.facts
            }
        } else if target != nil || tool == "press" {
            var answer: AgentElementReply?
            for _ in 0 ..< 6 {
                switch await pageScript(.element(local, scroll: !shared), in: tab, as: AgentElementReply.self, handle: handle, frame: frameDocument.frame) {
                case .outcome(var failure):
                    failure.site = site
                    return failure
                case .value(let reply):
                    // Focus in a frame of another site: that frame's own script reads its focused element.
                    if local == nil, let path = reply.focusPath, let found = await self.document(at: path, in: tab, handle: handle) {
                        frameDocument = found
                        continue
                    }
                    answer = reply
                }
                break
            }
            if let reply = answer {
                if let problem = reply.problem, !(tool == "type" && reply.hasFocus == true),
                   let failure = Self.unreachable(problem, cover: reply.cover, ref: target?.ref ?? "", handle: handle, tool: tool) {
                    var outcome = failure
                    outcome.site = site
                    return outcome
                }
                facts = reply.facts
            }
        }
        // A frame's boxes are in its own viewport; the card marks the element in the main frame's.
        if !frameDocument.path.isEmpty, var box = facts?.box, let (origin, _) = await frameOrigin(of: frameDocument.path, in: tab, handle: handle, scroll: !shared) {
            box.x += origin.x
            box.y += origin.y
            facts?.box = box
        }
        // Where a drag ends, in the main frame's viewport.
        var dragTo = dragToPoint
        if let dragToRef {
            guard let record = currentSnapshot(of: tab, state: state), let entry = record.refs[dragToRef], let resolved = AgentRefTarget(dragToRef, fingerprint: entry.fingerprint),
                  let (toDocument, toLocal) = await place(of: resolved, record: record, in: tab, handle: handle) else { return Self.stale(handle) }
            switch await pageScript(.element(toLocal, scroll: false), in: tab, as: AgentElementReply.self, handle: handle, frame: toDocument.frame) {
            case .outcome(var failure):
                failure.site = site
                return failure
            case .value(let reply):
                if let problem = reply.problem, let failure = Self.unreachable(problem, cover: reply.cover, ref: dragToRef, handle: handle, tool: tool) { return failure }
                guard let box = reply.facts?.box else { return Self.stale(handle) }
                var end = AgentPoint(x: box.x + box.w / 2, y: box.y + box.h / 2)
                if !toDocument.path.isEmpty {
                    guard let (origin, _) = await frameOrigin(of: toDocument.path, in: tab, handle: handle, scroll: !shared) else { return Self.stale(handle) }
                    end = AgentPoint(x: end.x + origin.x, y: end.y + origin.y)
                }
                dragTo = end
            }
        }
        if Task.isCancelled { return Self.ended }
        let text = tool == "type" ? arguments["text"]?.stringValue : tool == "press" ? arguments["keys"]?.stringValue : nil
        let keys = arguments["keys"]?.stringValue ?? ""
        // Enter or Space on a control is a click on it (`AgentPolicy.pressActivates`).
        let clicks = tool == "click" || (tool == "press" && facts.map { AgentPolicy.pressActivates(keys, on: $0) } == true)
        let submits = (clicks && facts?.submitsForm == true) || (tool == "type" && arguments["submit"] == .bool(true) && facts?.tag == "input" && facts?.formKey != nil)
            || (tool == "press" && keys == "Enter" && facts?.tag == "input" && facts?.formKey != nil)
        // The page the policy decides for: its count and address, which must still hold when the step runs after a card.
        let pages = state.activity(of: tab.id).pages
        let address = tab.url
        let typed = state.typedForms[tab.id].flatMap { $0.page == pages ? $0.keys : nil } ?? []
        // `type` with `submit` sends what it types itself.
        let typedIntoForm = (tool == "type" && submits) || (facts?.formKey.map(typed.contains) ?? false)
        // An in-app session's scope decides only what asks in Ask Before Acting (P13); an outside client has none.
        let siteInScope = client.kind != .inApp || (tab.url.flatMap { client.inAppSession?.scope.contains($0) } ?? false)
        let interaction = filling ? "type" : tool
        let step = AgentInteraction(tool: interaction, tab: access, siteInScope: siteInScope, element: facts, text: text, submits: submits, typedIntoForm: typedIntoForm, pageHost: tab.url?.host)
        let allowances = AgentAllowances(site: site.map(state.siteAllowances.contains) ?? false)
        let sentence = Self.actionSentence(tool, arguments: arguments, facts: facts, site: site, submits: submits && tool != "click")
        let shownSentence = AgentCardText.action(tool, arguments: arguments, facts: facts, site: AgentCardText.place(of: tab), submits: submits && tool != "click")
        var decision: AgentActivityEntry.Decision = .auto
        // The document the policy decides for, which a reload at the same address replaces.
        let document = tab.documentID
        switch AgentPolicy.decide(.interaction(step), client: client.kind, mode: client.level, allowances: allowances) {
        case .allow: break
        case .refuse(let rule, let sentence):
            guard let rule else {
                return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: sentence, structured: ["tab": .string(handle), "rule": .string(AgentPolicy.readOnlyCode)]), site: site)
            }
            return Outcome(result: Self.refusal(rule, sentence, handle: handle), site: site)
        case .deny(let rule), .leaveToUser(let rule), .dismiss(let rule):
            return Outcome(result: Self.refusal(rule, AgentPolicy.entry(rule).sentence, handle: handle), site: site)
        case .ask(let ask):
            var card = await stepCard(sentence, ask: ask, tab: tab, handle: handle, client: client, state: state, element: facts?.box,
                                      exactText: tool == "type" ? text : nil, typing: interaction == "type", shown: shownSentence)
            if filling && !inputTabIsCurrent() { return Self.stale(handle) }
            let kind = client.kind
            card.modeDecides = { AgentModeVerdict(AgentPolicy.decide(.interaction(step), client: kind, mode: $0)) }
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: handle, client: client) {
                var outcome = ended
                outcome.site = site
                outcome.step = "\(answer.allows ? "Allowed" : "Not allowed"): \(sentence)"
                // The panel's sentence ends with why the step did not go through.
                outcome.shownStep = shownSentence
                return outcome
            }
            decision = approvalDecision(card)
            if answer == .allowOnSite, let site { state.siteAllowances.insert(site) }
            if Task.isCancelled { return Self.ended }
            // The page may have moved on, or the user taken the tab over, while the card waited: the step runs only on the page the user allowed it on.
            guard case .value(let current) = readableTab(handle, client, state: state) else { return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site) }
            tab = current.0
            if state.activity(of: tab.id).pages != pages || tab.url != address || tab.documentID != document { return Self.stale(handle) }
        }
        // A session whose turn ended or that the user took over meanwhile acts on nothing.
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        guard let beforeAction = host.tabs(withIDs: [tab.id]).first, mayStillRead(beforeAction, as: tab, handle: handle, client, state: state) else {
            return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site)
        }
        guard beforeAction.documentID == document, beforeAction.url == address, state.activity(of: tab.id).pages == pages else { return Self.stale(handle) }
        tab = beforeAction
        let activity = beginActing(on: tab.id, drivesPage: true)
        defer { acting?.finish(activity) }
        // A page may open its file chooser some time after the click, as after a request; until then the chooser of a user's tab goes to this client (P7).
        if clicks { expectFileChooser(after: tab) }
        var reply: AgentActionReply
        var trusted = false
        // Track the form for P5 even if a reply is lost after input went to the page.
        let tabID = tab.id
        func recordTyping() {
            if interaction == "type", let key = facts?.formKey { state.typedForms[tabID] = (pages, typed.union([key])) }
        }
        func mayAct() -> Bool {
            guard !Task.isCancelled, let current = host.tabs(withIDs: [tabID]).first else { return false }
            return mayStillRead(current, as: tab, handle: handle, client, state: state) && current.documentID == document && current.url == address
        }
        if let protectedField {
            guard inputTabIsCurrent(), let url = tab.url, let input = arguments["input"]?.stringValue, let kind = inputKind else { return Self.stale(handle) }
            let check = await pageScript(.protectedInput(protectedField, kind: kind), in: tab, as: Bool.self, handle: handle)
            guard inputTabIsCurrent() else { return Self.stale(handle) }
            guard case .value(true) = check else { return manualInputRequired() }
            guard let value = grantService?.takeInput(input, for: url, kind: kind) else {
                return Self.error("unavailable", "The protected input is unavailable for this page or field.")
            }
            // A dialog or timeout can hide a successful write. Track the form even if the reply is lost.
            box.deliveringInput = true
            recordTyping()
            guard case .value(true) = await pageScript(.protectedInput(protectedField, kind: kind, value: value), in: tab, as: Bool.self, handle: handle) else {
                return Self.error("unconfirmed", "Arch could not confirm field entry.")
            }
            guard inputTabIsCurrent() else { return Self.ended }
            return Outcome(result: AgentToolResult(status: .ok, text: "Field filled.", structured: ["filled": true]), site: site, step: sentence, shownStep: shownSentence, decision: decision)
        }
        switch await trustedAction(tool, arguments, tab: tab, handle: handle, access: access, target: local, facts: facts, point: localPoint, visual: visual, document: frameDocument, dragTo: dragTo,
                                   state: state, mayAct: mayAct, didType: recordTyping) {
        case .ended(var failure):
            failure.site = site
            return failure
        case .done(let value, let isTrusted):
            reply = value
            trusted = isTrusted
        case .useDOM:
            guard mayAct() else { return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site) }
            // Through DOM events too, a click or hover at a point of the main frame glides the pointer there first, one move event per step, as the page would see a hand move the mouse.
            if let point, let visual, frameDocument == .main, tool != "drag" {
                let end = CGPoint(x: point.x, y: point.y)
                let start = state.domPointerPoints[tab.id] ?? Self.glideStart(toward: end, viewport: AgentVisualViewport(left: 0, top: 0, scale: 1, w: visual.w, h: visual.h), zoomFactor: 1)
                var previous = start
                let glide = Self.glidePath(from: start, to: end)
                showPointer(on: tab.id, at: point, in: visual, kind: .move, travel: Self.duration(of: glide))
                for step in glide {
                    guard mayAct() else { return Self.ended }
                    let move = AgentPageAction(kind: "move", point: AgentPoint(x: step.point.x, y: step.point.y), from: AgentPoint(x: previous.x, y: previous.y))
                    guard case .value = await pageScript(.act(move), in: tab, as: AgentActionReply.self, handle: handle) else { break }
                    previous = step.point
                    try? await Task.sleep(for: step.wait)
                }
                state.domPointerPoints[tab.id] = end
                guard mayAct() else { return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site) }
            }
            // A drag through DOM events stays in the document that holds its element, where its end is in that document's viewport.
            var domTo = dragTo
            if let end = dragTo, !frameDocument.path.isEmpty {
                guard let (origin, _) = await frameOrigin(of: frameDocument.path, in: tab, handle: handle) else { return Self.stale(handle) }
                domTo = AgentPoint(x: end.x - origin.x, y: end.y - origin.y)
            }
            let button = arguments["button"]?.stringValue
            let action = AgentPageAction(kind: tool == "select_option" ? "select" : tool, ref: local, text: arguments["text"]?.stringValue, replace: arguments["replace"] == .bool(true) ? true : nil,
                                         submit: arguments["submit"] == .bool(true) ? true : nil, keys: arguments["keys"]?.stringValue,
                                         values: Self.strings(arguments["values"]), count: arguments["count"].flatMap(Self.integer),
                                         modifiers: Self.strings(arguments["modifiers"]), direction: arguments["direction"]?.stringValue,
                                         amount: arguments["amount"].flatMap(Self.integer), point: localPoint,
                                         button: button == "right" || button == "middle" ? button : nil, to: domTo, steps: arguments["steps"].flatMap(Self.integer))
            // The agent's cursor goes where the events go: the point, or the element's center in the main frame's viewport. A scroll's events have no point.
            if tool != "scroll", let at = point ?? facts?.box.map({ AgentPoint(x: $0.x + $0.w / 2, y: $0.y + $0.h / 2) }) {
                showPointer(on: tab.id, at: at, in: visual, kind: tool == "click" ? .click : tool == "hover" ? .move : tool == "drag" ? .drag : .type)
            }
            // A page opens its file chooser only for the user's gesture, which DOM events lack: where trusted input cannot reach the tab, as when no window shows it, for an element in a frame, or for a hidden file input, a click runs with the gesture, so that a file input, or an upload button whose handler clicks one, opens the chooser for P7. The mode already allowed the click.
            switch await pageScript(.act(action), in: tab, as: AgentActionReply.self, handle: handle, userGesture: tool == "click" || tool == "drag", frame: frameDocument.frame) {
            case .value(let value): reply = value
            case .outcome(var failure):
                failure.site = site
                return failure
            }
            if let problem = reply.problem {
                var outcome = Self.unreachable(problem, cover: reply.cover, ref: target?.ref ?? "", handle: handle, tool: tool, missing: reply.missing) ?? Self.error("notInteractable", "\(handle) could not \(tool) there.")
                outcome.site = site
                return outcome
            }
            if tool == "drag", let dragTo { showPointer(on: tab.id, at: dragTo, in: visual, kind: .drag) }
        }
        recordTyping()
        await settle(tab.id)
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        guard let afterAction = host.tabs(withIDs: [tab.id]).first, mayStillRead(afterAction, as: tab, handle: handle, client, state: state) else {
            return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site)
        }
        // A wheel turn scrolls as the page lets it, so the position comes once the page settled.
        if trusted, tool == "scroll", case .value(let position) = await pageScript(.inputState(token: nil, need: nil, cancelRest: false, disarm: false), in: tab, as: AgentInputState.self, handle: handle) {
            reply.scrollX = position.scrollX
            reply.scrollY = position.scrollY
        }
        guard let afterPosition = host.tabs(withIDs: [tab.id]).first, mayStillRead(afterPosition, as: tab, handle: handle, client, state: state) else {
            return Outcome(result: Self.refusal(.p17, AgentPolicy.notTheClientsSentence(handle), handle: handle), site: site)
        }
        var acted = actionOutcome(tool, reply: reply, handle: handle, ref: target?.ref, tab: tab, site: site, step: sentence, decision: decision, trusted: trusted)
        acted.shownStep = shownSentence
        return acted
    }

    /// The document that holds the element a snapshot's ref names, and the ref in that document: the main frame's for its own elements; for a frame's, that frame's own document where the engine runs scripts in frames, else, for a frame of the main frame's origin, the main frame's walk. Nil when the frame is gone.
    func place(of target: AgentRefTarget, record: AgentSnapshotRecord, in tab: AgentTabInfo, handle: String) async -> (AgentPageDocument, AgentRefTarget)? {
        guard target.frame > 0 else { return (.main, target) }
        // A record without the frame's route came from the main frame's walk alone.
        guard let route = record.frames[target.frame] else { return (.main, target) }
        if let document = await document(at: route.path, in: tab, handle: handle) {
            return (document, AgentRefTarget(frame: 0, index: target.index, fingerprint: target.fingerprint))
        }
        guard let main = route.mainFrame else { return nil }
        return (.main, AgentRefTarget(frame: main, index: target.index, fingerprint: target.fingerprint))
    }

    /// Waits for a load the action started to finish, at most `settleWait`, then `settlePause`, so that the result's events include what followed.
    private func settle(_ tabID: UUID) async {
        try? await Task.sleep(for: .milliseconds(50))
        _ = await Self.poll(for: settleWait) { host.tabs(withIDs: [tabID]).first?.isLoading != true }
        try? await Task.sleep(for: .seconds(settlePause))
    }

    /// Why an action cannot reach an element, as the result says it; nil for a scroll, which reaches what it can.
    static func unreachable(_ problem: String, cover: String?, ref: String, handle: String, tool: String, missing: String? = nil) -> Outcome? {
        let name = ref.isEmpty ? "The focused element" : ref
        switch problem {
        case "stale", "notFound": return stale(handle)
        case "covered" where tool == "scroll" || tool == "press": return nil
        case "hidden", "offscreen", "detached":
            return tool == "scroll" && problem != "detached" ? nil : error("notInteractable", "\(name) in \(handle) is not visible on the page.")
        case "disabled": return tool == "scroll" ? nil : error("notInteractable", "\(name) in \(handle) is disabled.")
        case "covered": return error("notInteractable", "\(name) in \(handle) is covered by \(cover.map { AgentUntrusted.wrap($0, url: nil) } ?? "another element"). Close or scroll past what covers it first.")
        case "notEditable": return error("notInteractable", "\(name) in \(handle) is not a field Arch can type into. Use click or select_option.")
        case "notSelect": return error("notInteractable", "\(name) in \(handle) is not a select element. Use click.")
        case "single": return error("invalidArguments", "\(name) in \(handle) takes one value.")
        case "noOption": return error("notFound", "\(name) in \(handle) has no option \(missing.map { AgentUntrusted.wrap($0, url: nil) } ?? "with that value or label").")
        default: return error("notInteractable", "\(name) in \(handle) cannot be reached.")
        }
    }

    /// The step in a sentence for the card, the Touch ID prompt, and the panel, from the facts the host has: the element as the page names it, in quotes whose closing quote inside is doubled, the site, and whether the step submits the element's form by Enter.
    static func actionSentence(_ tool: String, arguments: [String: AgentJSON], facts: AgentElementFacts?, site: String?, submits: Bool = false) -> String {
        let element = facts.map { $0.name.isEmpty ? $0.role : "\u{201C}\(quoted($0.name))\u{201D}" } ?? "the page"
        let place = site.map { " on \($0)" } ?? ""
        let submission = submits ? " and submit the form" : ""
        switch tool {
        case "click": return "Click \(element)\(place)"
        case "fill_input": return "Fill \(element)\(place) with protected input"
        case "type": return "Type into \(element)\(place)\(submission)"
        case "press": return "Press \u{201C}\(quoted(arguments["keys"]?.stringValue ?? ""))\u{201D} in \(element)\(place)\(submission)"
        case "select_option": return "Choose \((strings(arguments["values"]) ?? []).map { "\u{201C}\(quoted($0))\u{201D}" }.joined(separator: ", ")) in \(element)\(place)"
        case "scroll": return facts == nil ? "Scroll \(arguments["direction"]?.stringValue ?? "the page")\(place)" : "Scroll to \(element)\(place)"
        case "drag": return "Drag \(element)\(place)"
        default: return "Hover over \(element)\(place)"
        }
    }

    private func actionOutcome(_ tool: String, reply: AgentActionReply, handle: String, ref: String?, tab: AgentTabInfo, site: String?, step: String, decision: AgentActivityEntry.Decision,
                               trusted: Bool) -> Outcome {
        let hit = reply.hit.map { AgentUntrusted.wrap($0, url: tab.url) } ?? "the page"
        var structured: [String: AgentJSON] = ["tab": .string(handle), "inputKind": trusted ? "trusted" : "dom"]
        if let ref { structured["ref"] = .string(ref) }
        if reply.hit != nil { structured["hit"] = .string(hit) }
        let done: String
        switch tool {
        case "click": done = "Clicked \(hit) in \(handle)."
        case "type": done = "Typed into \(hit) in \(handle)."
        case "press": done = "Pressed keys in \(hit) in \(handle)."
        case "select_option":
            let selected = (reply.selected ?? []).map { AgentUntrusted.wrap($0, url: tab.url) }
            structured["selected"] = .array(selected.map(AgentJSON.string))
            done = "Selected \(selected.joined(separator: ", ")) in \(hit) in \(handle)."
        case "scroll":
            structured["scrollX"] = .number(reply.scrollX ?? 0)
            structured["scrollY"] = .number(reply.scrollY ?? 0)
            done = "Scrolled \(handle) to \(Self.number(Int(reply.scrollX ?? 0))), \(Self.number(Int(reply.scrollY ?? 0)))."
        case "drag":
            let target = reply.target.map { AgentUntrusted.wrap($0, url: tab.url) }
            if let target { structured["target"] = .string(target) }
            if let dropped = reply.dropped { structured["dropped"] = .bool(dropped) }
            done = "Dragged \(hit) to \(target ?? "the point") in \(handle)." + (reply.dropped == false ? " The page did not take the drop." : "")
        default: done = "Moved the pointer over \(hit) in \(handle)."
        }
        let text = done + (trusted ? " Arch sent it as the user's own input (inputKind trusted)." : " Arch sent DOM events (inputKind dom), which some sites ignore.")
        return Outcome(result: AgentToolResult(status: .ok, text: text, structured: .object(structured)), site: site, reportedTabID: nil, step: step, decision: decision)
    }

    /// A list argument's strings.
    static func strings(_ value: AgentJSON?) -> [String]? {
        guard case .array(let items)? = value else { return nil }
        return items.compactMap(\.stringValue)
    }

    // MARK: Cards

    /// A card for a step the policy asks about, with the host's facts: the step, the tab and site, the element marked on a fresh capture of the viewport when the tab can be captured, and the exact text that would be sent.
    func stepCard(_ sentence: String, ask: AgentAsk, tab: AgentTabInfo, handle: String, client: AgentToolClient, state: AgentGrantState, element: AgentBox?, exactText: String?, typing: Bool,
                  agentSays: String? = nil, kind: AgentApprovalKind = .step, shown: String? = nil) async -> AgentApproval {
        let site = tab.url.flatMap(AgentActivityEntry.site(of:))
        // The page the card is about, as before the capture, so that a page that moves on meanwhile withdraws it.
        let pages = state.activity(of: tab.id).pages
        let capture = await markedCapture(of: tab, element: element)
        var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: kind, rules: ask.rules, isSensitive: ask.isSensitive,
                                 offers: AgentApproval.offers(for: ask), action: sentence, tabID: tab.id, tabHandle: handle, site: site, exactText: exactText, agentSays: agentSays,
                                 capture: capture, connectionID: connectionID, document: pages, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
        card.documentID = tab.documentID
        card.displayAction = shown
        card.displaySite = AgentCardText.place(of: tab)
        // Always Allow takes the place of the site's allowance on a card that offers both (`AgentApproval.answers`).
        if typing, !ask.isSensitive, approvals.offersAlwaysAllow?(card) != true {
            card.exactTextNote = "Allow on \(site ?? "this site") for This Session lets the site receive whatever the agent types there without asking again."
            card.displayExactTextNote = localized("Allow on \(card.shownSite ?? localized("this site")) for This Session lets the site receive whatever the agent types there without asking again.")
        }
        return card
    }

    /// The viewport with the element's box marked, for the user's card only, so nothing is painted over; nil when the tab cannot be captured or does not answer in time, and the card then opens without one.
    private func markedCapture(of tab: AgentTabInfo, element: AgentBox?) async -> NSImage? {
        guard let answer = await capture(tab, fullPage: false), let image = answer, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil), !AgentScreenshot.isBlank(cgImage) else { return nil }
        var viewport: AgentSize?
        if element != nil, case .value(let boxes) = await pageScript(.boxes(shared: false), in: tab, as: AgentBoxesReply.self) { viewport = boxes.viewport }
        return AgentScreenshot.marked(cgImage, element: element, viewport: viewport)
    }

    /// The result of a card that did not allow the step: denied, the user's reply, timed out, withdrawn, or ended. Nil when the user allowed it.
    func answerOutcome(_ answer: AgentApprovalAnswer, card: AgentApproval, handle: String, client: AgentToolClient) -> Outcome? {
        let structured: AgentJSON = ["tab": .string(handle), "approval": .string(answer.title(site: card.site))]
        switch answer {
        // The mode no longer asks about the step, so it goes on as without a card.
        case .allowOnce, .allowOnSite, .allowDownloadsFromSite, .allowOnTab, .allowForSession, .alwaysAllow, .notAsked: return nil
        case .deny: return Outcome(result: AgentToolResult(status: .denied, text: "The user denied this step in Arch.", structured: structured), decision: .denied)
        case .reply(let text), .answer(let text):
            return Outcome(result: AgentToolResult(status: .denied, text: "The user did not allow this step and wrote instead: \(text)", structured: ["tab": .string(handle), "reply": .string(text)]), decision: .denied)
        case .timedOut: return Outcome(result: AgentToolResult(status: .timeout, code: "notAnswered", text: "The user did not answer in Arch in time, so the step did not run.", structured: structured), decision: .timedOut)
        case .withdrawn: return Self.stale(handle)
        case .ended(let reason): return Outcome(result: AgentToolResult(status: .denied, code: "ended", text: "\(reason) The step did not run.", structured: structured), decision: .denied)
        case .refused(let sentence):
            return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: sentence, structured: ["tab": .string(handle), "rule": .string(AgentPolicy.readOnlyCode)]),
                           decision: .refused)
        case .done, .cancel, .tab: return Outcome(result: AgentToolResult(status: .denied, text: "The user did not allow this step.", structured: structured), decision: .denied)
        }
    }
}

/// Screenshots as agents get them (docs/agents.md, Page snapshots and refs; Tools ▸ Limits): the boxes the mode requires, plus extension frames, painted over before scaling and encoding, a full page cut at `AgentLimits.screenshotFullPageCSSHeight` CSS pixels, the longest side at most `AgentLimits.screenshotLongestSide` pixels, and JPEG at `AgentLimits.screenshotJPEGQuality` within `AgentLimits.screenshotBytes`, lower in quality and then in size when needed. The capture on a card, which only the user sees, is marked instead.
enum AgentScreenshot {
    /// An engine's capture of the tab, with the boxes to cover and whether it shows the full page.
    struct Capture {
        var image: CGImage
        var boxes: AgentBoxesReply
        var fullPage: Bool
    }

    /// The encoded screenshot that the client receives, with its size in pixels.
    struct Shot {
        var data: Data
        var width: Int
        var height: Int
        var painted: Int
        var cutAtCSSHeight: Bool
    }

    /// Whether an engine's capture holds nothing: no pixels, or every sampled pixel transparent, as an empty capture of a tab that no window shows can be.
    static func isBlank(_ image: CGImage) -> Bool {
        guard image.width > 0, image.height > 0 else { return true }
        let side = 8
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return true }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        return stride(from: 3, to: pixels.count, by: 4).allSatisfy { pixels[$0] == 0 }
    }

    /// The image with its private boxes painted over, cut, cropped to `element` when given, scaled, and encoded.
    static func encode(_ capture: Capture, element: AgentBox?) -> Shot? {
        let image = capture.image
        let width = image.width, height = image.height
        let cssWidth = capture.fullPage ? capture.boxes.page.w : capture.boxes.viewport.w
        guard cssWidth > 0, let context = context(width: width, height: height) else { return nil }
        let scale = Double(width) / cssWidth
        // JPEG keeps no transparency, so the page sits on white.
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0.55, green: 0.55, blue: 0.55, alpha: 1))
        var painted = 0
        for box in capture.boxes.boxes {
            let x = (box.x + (capture.fullPage ? capture.boxes.scrollX : 0)) * scale, y = (box.y + (capture.fullPage ? capture.boxes.scrollY : 0)) * scale
            let rect = CGRect(x: x - 2, y: Double(height) - (y + box.h * scale) - 2, width: box.w * scale + 4, height: box.h * scale + 4)
            guard rect.intersects(CGRect(x: 0, y: 0, width: width, height: height)) else { continue }
            context.fill(rect)
            painted += 1
        }
        guard var result = context.makeImage() else { return nil }
        var cut = false
        let maximumHeight = Int(Double(AgentLimits.screenshotFullPageCSSHeight) * scale)
        if capture.fullPage, result.height > maximumHeight, let top = result.cropping(to: CGRect(x: 0, y: 0, width: result.width, height: maximumHeight)) {
            result = top
            cut = true
        }
        if let element, !capture.fullPage {
            let rect = CGRect(x: element.x * scale - 8, y: element.y * scale - 8, width: element.w * scale + 16, height: element.h * scale + 16)
                .intersection(CGRect(x: 0, y: 0, width: result.width, height: result.height))
            if !rect.isEmpty, let cropped = result.cropping(to: rect.integral) { result = cropped }
        }
        var longest = Double(AgentLimits.screenshotLongestSide)
        var quality = AgentLimits.screenshotJPEGQuality
        while true {
            guard let scaled = scaled(result, longestSide: longest), let data = jpeg(scaled, quality: quality) else { return nil }
            if data.count <= AgentLimits.screenshotBytes { return Shot(data: data, width: scaled.width, height: scaled.height, painted: painted, cutAtCSSHeight: cut) }
            if quality > 0.45 { quality -= 0.15 } else { longest *= 0.75 }
            if longest < 64 { return nil }
        }
    }

    /// The viewport with the element's box outlined, at most 900 pixels wide, for a card.
    static func marked(_ image: CGImage, element: AgentBox?, viewport: AgentSize?) -> NSImage? {
        guard let context = context(width: image.width, height: image.height) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if let element, let viewport, viewport.w > 0 {
            let scale = Double(image.width) / viewport.w
            // Drawn into the screenshot the model reads, not shown in Arch, so it is image data rather than a color role.
            context.setStrokeColor(NSColor.systemOrange.cgColor)
            context.setLineWidth(max(3, scale * 2))
            context.stroke(CGRect(x: element.x * scale - 3, y: Double(image.height) - (element.y + element.h) * scale - 3, width: element.w * scale + 6, height: element.h * scale + 6))
        }
        guard let drawn = context.makeImage(), let small = scaled(drawn, longestSide: 900) else { return nil }
        return NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
    }

    private static func context(width: Int, height: Int) -> CGContext? {
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func scaled(_ image: CGImage, longestSide: Double) -> CGImage? {
        let longest = Double(max(image.width, image.height))
        guard longest > longestSide else { return image }
        let factor = longestSide / longest
        let width = max(1, Int((Double(image.width) * factor).rounded())), height = max(1, Int((Double(image.height) * factor).rounded()))
        guard let context = context(width: width, height: height) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func jpeg(_ image: CGImage, quality: Double) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }
}

/// The page asked a question while a page script ran, which ends the script's wait.
struct PageQuestionShown: Error {}
