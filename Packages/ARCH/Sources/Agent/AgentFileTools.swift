// The file tools of in-app sessions (docs/agents.md, File tools): list_files, read_file, and write_file reach the files on this Mac by path, as the session's mode allows.
// Reading runs in every mode. Writing runs without asking in Act in Agent Tabs and Always Allow, after a card in Ask Before Acting, and never in Read Only, which does not offer write_file.
import AgentControl
import Foundation

extension AgentToolHost {
    /// The most items `list_files` returns.
    static let listedFiles = 500

    /// The file a path names: `~` is the home folder, a relative path starts there, and links resolve.
    func filePath(_ given: String?, tool: String) -> Resolved<URL> {
        guard let given, !given.trimmingCharacters(in: .whitespaces).isEmpty else { return .outcome(Self.error("invalidArguments", "\(tool) needs a path.")) }
        let expanded = (given as NSString).expandingTildeInPath
        let home = FileManager.default.homeDirectoryForCurrentUser
        return .value((expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : home.appendingPathComponent(expanded)).standardizedFileURL.resolvingSymlinksInPath())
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
        let lines = shown.map { $0.isFolder ? "\($0.name)/" : "\($0.name)  \(Int64($0.size).formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US"))))" }
        var text = listed.isEmpty ? "\(url.path) is empty." : "\(url.path):\n" + lines.joined(separator: "\n")
        if listed.count > shown.count { text += "\n[\(listed.count - shown.count) more items are not listed]" }
        return Outcome(result: AgentToolResult(status: .ok, text: Self.limited(text), structured: ["path": .string(url.path), "items": .array(rows), "total": .number(Double(listed.count))]))
    }

    /// read_file: a text file's characters from `offset`, `readTextCharactersPerCall` at a time.
    func readFile(_ arguments: [String: AgentJSON], _ client: AgentToolClient) async -> Outcome {
        let url: URL
        switch filePath(arguments["path"]?.stringValue, tool: "read_file") {
        case .value(let resolved): url = resolved
        case .outcome(let failure): return failure
        }
        let offset = max(0, arguments["offset"].flatMap(Self.integer) ?? 0)
        let result = await Task.detached(priority: .userInitiated) { [resultRoom = Self.resultRoom] in
            Self.readPage(at: url, offset: offset, resultRoom: resultRoom)
        }.value
        guard !Task.isCancelled, client.isCurrent else { return Self.ended }
        return Outcome(result: result)
    }

    private nonisolated static func readPage(at url: URL, offset: Int, resultRoom: Int) -> AgentToolResult {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else {
            return AgentToolResult(status: .error, code: "fileNotFound", text: "No file is at \(url.path).")
        }
        guard let data = try? Data(contentsOf: url) else { return AgentToolResult(status: .error, code: "unreadable", text: "Arch could not read \(url.path).") }
        guard let text = String(data: data, encoding: .utf8) else {
            return AgentToolResult(status: .ok, code: "notText", text: "\(url.path) is not UTF-8 text; it has \(Int64(data.count).formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US")))).",
                                   structured: ["path": .string(url.path), "bytes": .number(Double(data.count)), "text": false])
        }
        let count = text.count
        let start = min(offset, count)
        var page = text.dropFirst(start).prefix(AgentLimits.readTextCharactersPerCall)
        let room = AgentLimits.resultTextBytes - resultRoom - url.path.utf8.count - 128
        while !page.isEmpty, page.utf8.count > room {
            page = page.dropLast(max(1, page.count / 8))
        }
        guard !page.isEmpty || start == count else {
            return AgentToolResult(status: .error, code: "unreadable", text: "A character at this offset exceeds the result size.")
        }
        let part = String(page)
        let end = start + part.count
        var structured: [String: AgentJSON] = ["path": .string(url.path), "offset": .number(Double(start)), "characters": .number(Double(count)), "text": .string(part)]
        let more = end < count
        if more { structured["nextOffset"] = .number(Double(end)) }
        let heading = "\(url.path), characters \(start) to \(end) of \(count)" + (more ? "; read on from offset \(end)." : ".")
        return AgentToolResult(status: .ok, text: heading + "\n" + part, structured: .object(structured))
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
        switch AgentModeVerdict.standard(client.level) {
        case .refuses:
            return Outcome(result: AgentPolicy.readOnlyRefusal)
        case .asks:
            var card = AgentApproval(ownerID: client.id, clientName: client.name, isOutsideClient: client.isOutsideClient, kind: .step, rules: [], isSensitive: false,
                                     offers: [.allowOnce, .deny, .reply("")], action: sentence, exactText: text,
                                     connectionID: connectionID, createdAt: now(), deadline: now().addingTimeInterval(approvalWindow))
            card.displayAction = appends ? localized("Add to the file \(url.path)") : localized("Write the file \(url.path)")
            card.modeDecides = AgentModeVerdict.standard
            box.approvalID = card.id
            let answer = await request(card, for: client)
            if let ended = answerOutcome(answer, card: card, handle: "", client: client) { return ended }
            guard !Task.isCancelled, client.isCurrent else { return Self.ended }
            decision = approvalDecision(card)
        case .runs, .skips:
            break
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = Data(text.utf8)
            if appends && !FileManager.default.fileExists(atPath: url.path) {
                try data.write(to: url, options: .withoutOverwriting)
            } else if appends {
                let handle = try FileHandle(forWritingTo: url)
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
        return Outcome(result: AgentToolResult(status: .ok, text: (appends ? "Added to \(url.path)" : "Wrote \(url.path)") + "; it has \(Int64(size).formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US")))) now.",
                                               structured: ["path": .string(url.path), "bytes": .number(Double(size))]),
                       step: sentence, shownStep: appends ? localized("Add to the file \(url.path)") : localized("Write the file \(url.path)"), decision: decision)
    }
}
