// The file tools of in-app sessions (docs/agents.md, File tools): list_files, read_file, and write_file reach the files on this Mac by path, as the session's mode allows.
// Reading runs in every mode. Writing runs without asking in Act in Agent Tabs and Always Allow, after a card in Ask Before Acting, and never in Read Only, which does not offer write_file.
// Arch's own data folder and the keychains stay out of reach in every mode, so that no agent reads or changes Arch's settings, grants, or keys, or the user's stored passwords.
import AgentControl
import Foundation

extension AgentToolHost {
    /// The most items `list_files` returns.
    static let listedFiles = 500

    /// The file a path names: `~` is the home folder, a relative path starts there, and links resolve, so that a link into a protected folder is refused as the folder is.
    func filePath(_ given: String?, tool: String) -> Resolved<URL> {
        guard let given, !given.trimmingCharacters(in: .whitespaces).isEmpty else { return .outcome(Self.error("invalidArguments", "\(tool) needs a path.")) }
        let expanded = (given as NSString).expandingTildeInPath
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url = (expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : home.appendingPathComponent(expanded)).standardizedFileURL.resolvingSymlinksInPath()
        for folder in protectedFolders {
            let protected = folder.standardizedFileURL.resolvingSymlinksInPath().path
            if url.path == protected || url.path.hasPrefix(protected + "/") {
                return .outcome(Outcome(result: AgentToolResult(status: .refused, code: "protectedFile", text: "Arch keeps \(given) out of agents' reach: it holds Arch's own data or the keychains.")))
            }
        }
        return .value(url)
    }

    /// list_files: a folder's items, folders first, then by name.
    func listFiles(_ arguments: [String: AgentJSON]) -> Outcome {
        let url: URL
        switch filePath(arguments["path"]?.stringValue, tool: "list_files") {
        case .value(let resolved): url = resolved
        case .outcome(let failure): return failure
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        guard let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: keys) else {
            return Self.error("notAFolder", "No folder Arch can read is at \(url.path).")
        }
        struct Item { var name: String; var isFolder: Bool; var size: Int; var modified: Date? }
        let listed = items.map { item -> Item in
            let values = try? item.resourceValues(forKeys: Set(keys))
            return Item(name: item.lastPathComponent, isFolder: values?.isDirectory == true, size: values?.fileSize ?? 0, modified: values?.contentModificationDate)
        }
        .sorted { $0.isFolder != $1.isFolder ? $0.isFolder : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let shown = listed.prefix(Self.listedFiles)
        let dates = ISO8601DateFormatter()
        let rows: [AgentJSON] = shown.map { item in
            var row: [String: AgentJSON] = ["name": .string(item.name), "folder": .bool(item.isFolder)]
            if !item.isFolder { row["size"] = .number(Double(item.size)) }
            row["modified"] = item.modified.map { .string(dates.string(from: $0)) } ?? .null
            return .object(row)
        }
        let lines = shown.map { $0.isFolder ? "\($0.name)/" : "\($0.name)  \(ByteCountFormatter.string(fromByteCount: Int64($0.size), countStyle: .file))" }
        var text = listed.isEmpty ? "\(url.path) is empty." : "\(url.path):\n" + lines.joined(separator: "\n")
        if listed.count > shown.count { text += "\n[\(listed.count - shown.count) more items are not listed]" }
        return Outcome(result: AgentToolResult(status: .ok, text: Self.limited(text), structured: ["path": .string(url.path), "items": .array(rows), "total": .number(Double(listed.count))]))
    }

    /// read_file: a text file's characters from `offset`, `readTextCharactersPerCall` at a time.
    func readFile(_ arguments: [String: AgentJSON]) -> Outcome {
        let url: URL
        switch filePath(arguments["path"]?.stringValue, tool: "read_file") {
        case .value(let resolved): url = resolved
        case .outcome(let failure): return failure
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else {
            return Self.error("fileNotFound", "No file is at \(url.path).")
        }
        guard let data = try? Data(contentsOf: url) else { return Self.error("unreadable", "Arch could not read \(url.path).") }
        guard let text = String(data: data, encoding: .utf8) else {
            return Outcome(result: AgentToolResult(status: .ok, code: "notText", text: "\(url.path) is not UTF-8 text; it has \(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)).",
                                                   structured: ["path": .string(url.path), "bytes": .number(Double(data.count)), "text": false]))
        }
        let offset = max(0, arguments["offset"].flatMap(Self.integer) ?? 0)
        let characters = Array(text)
        let start = min(offset, characters.count)
        let end = min(start + AgentLimits.readTextCharactersPerCall, characters.count)
        let part = Self.limited(String(characters[start..<end]))
        var structured: [String: AgentJSON] = ["path": .string(url.path), "offset": .number(Double(start)), "characters": .number(Double(characters.count)), "text": .string(part)]
        let more = end < characters.count
        if more { structured["nextOffset"] = .number(Double(end)) }
        let heading = "\(url.path), characters \(start) to \(end) of \(characters.count)" + (more ? "; read on from offset \(end)." : ".")
        return Outcome(result: AgentToolResult(status: .ok, text: heading + "\n" + part, structured: .object(structured)))
    }

    /// write_file: replaces the file's text or adds to its end, creating the folders on its path, as the session's mode allows.
    func writeFile(_ arguments: [String: AgentJSON], _ client: AgentToolClient, box: AgentCallBox) async -> Outcome {
        let url: URL
        switch filePath(arguments["path"]?.stringValue, tool: "write_file") {
        case .value(let resolved): url = resolved
        case .outcome(let failure): return failure
        }
        guard let text = arguments["text"]?.stringValue else { return Self.error("invalidArguments", "write_file needs text.") }
        let appends = arguments["append"] == .bool(true)
        let sentence = appends ? "Add to the file \(url.path)" : "Write the file \(url.path)"
        var decision: AgentActivityEntry.Decision?
        switch client.level {
        case .readOnly:
            return Outcome(result: AgentToolResult(status: .refused, code: AgentPolicy.readOnlyCode, text: "The session is Read Only, so agents do not write files."))
        case .askBeforeActing:
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .denyAndStop, .reply("")], action: sentence, exactText: String(text.prefix(2_000)),
                                     connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = appends ? localized("Add to the file \(url.path)") : localized("Write the file \(url.path)")
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: "", client: client) { return ended }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            decision = approvalDecision(card)
        case .actInAgentTabs, .alwaysAllow:
            break
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data(text.utf8)
            if appends, let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            return Outcome(result: AgentToolResult(status: .error, code: "notWritten", text: "Arch could not write \(url.path): \(error.localizedDescription)"), decision: decision)
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Outcome(result: AgentToolResult(status: .ok, text: (appends ? "Added to \(url.path)" : "Wrote \(url.path)") + "; it has \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)) now.",
                                               structured: ["path": .string(url.path), "bytes": .number(Double(size))]),
                       step: sentence, shownStep: appends ? localized("Add to the file \(url.path)") : localized("Write the file \(url.path)"), decision: decision)
    }
}
