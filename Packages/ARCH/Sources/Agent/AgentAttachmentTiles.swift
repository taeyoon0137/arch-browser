// Files attached to a message (docs/agents.md, The agent panel). Attach Files or Folders, a drop and a paste of files add them to the draft's attachments, not its text; the composer and the session's message field show them as tiles above the text, each with Remove. On send, `AgentAttachedFiles.message` appends their paths under an "Attached files:" line, so the model reads each file's path as before, and the transcript shows that block of a sent message as the same tiles, without Remove. A message stored before attachments, whose paths sit in its text without that line, shows as it was.
// A file that is gone, as a dropped image's temporary copy after a restart, shows as Not Found.
import AppKit
import Controls
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// A file attached to a draft: its location, the name and kind a tile shows, and its size when it was attached.
public struct AgentAttachment: Identifiable, Equatable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case image, pdf, folder, file
    }

    public var id = UUID()
    public var url: URL
    public var name: String
    public var kind: Kind
    public var size: Int64?

    public init(url: URL) {
        let info = AgentAttachmentPreview.info(of: url)
        self.url = url
        name = url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
        size = info.size
        if info.isFolder {
            kind = .folder
        } else if AgentAttachmentPreview.isImage(url) {
            kind = .image
        } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true {
            kind = .pdf
        } else {
            kind = .file
        }
    }

    /// Adds `urls` to `list`, each file once.
    static func adding(_ urls: [URL], to list: [AgentAttachment]) -> [AgentAttachment] {
        var list = list
        for url in urls where !list.contains(where: { $0.url.path == url.path }) { list.append(AgentAttachment(url: url)) }
        return list
    }
}

/// The text a message sends for its attachments, and the attachments a sent message holds.
enum AgentAttachedFiles {
    /// The line above a sent message's attached paths, for the model and for the transcript to find them.
    static let heading = "Attached files:"

    /// What the model receives: the text, then the heading and each file's path on a line of its own (`AgentDropText.path`).
    static func message(_ text: String, attaching files: [AgentAttachment]) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !files.isEmpty else { return text }
        let block = ([heading] + files.map { AgentDropText.path($0.url) }).joined(separator: "\n")
        return text.isEmpty ? block : text + "\n\n" + block
    }

    /// A sent message's text and its attached files. Without the heading, or with a line under it that is not one path, the whole message is text.
    static func split(_ message: String) -> (text: String, files: [URL]) {
        let lines = message.split(separator: "\n", omittingEmptySubsequences: false)
        guard let index = lines.lastIndex(where: { $0 == Substring(heading) }) else { return (message, []) }
        let paths = lines[(index + 1)...].filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        let files = paths.compactMap(file(in:))
        guard !files.isEmpty, files.count == paths.count else { return (message, []) }
        let text = lines[..<index].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, files)
    }

    /// The file a line names, as `AgentDropText.path` writes it: an absolute path, bare or in single quotes.
    static func file(in line: Substring) -> URL? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let path: String
        if trimmed.count >= 2, trimmed.hasPrefix("'"), trimmed.hasSuffix("'") {
            let inner = String(trimmed.dropFirst().dropLast())
            // A quote inside is written '\'' (`AgentDropText.path`); any other quote means the line is not one path.
            guard !inner.replacingOccurrences(of: "'\\''", with: "").contains("'") else { return nil }
            path = inner.replacingOccurrences(of: "'\\''", with: "'")
        } else {
            guard !trimmed.contains(where: \.isWhitespace) else { return nil }
            path = trimmed
        }
        guard path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }
}

/// What a tile says about its file, read off the main thread.
struct AgentAttachmentInfo: Equatable, Sendable {
    var exists: Bool
    var isFolder: Bool
    var size: Int64?
}

/// Reads a file's facts and an image's thumbnail without loading the whole image.
enum AgentAttachmentPreview {
    static func info(of url: URL) -> AgentAttachmentInfo {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
        return AgentAttachmentInfo(exists: exists, isFolder: isDirectory.boolValue, size: isDirectory.boolValue ? nil : size)
    }

    static func isImage(_ url: URL) -> Bool {
        UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
    }

    /// A thumbnail at most `maxPixels` on its longer side, turned as the image's orientation says.
    static func thumbnail(of url: URL, maxPixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// One attached file: a 32-point preview, an image's thumbnail filling a rounded square or the file's icon, then its name, cut in the middle so its extension shows, over its size, Folder, or Not Found. In a draft it ends with a button that takes the file out of the message.
struct AgentAttachmentTile: View {
    let url: URL
    var remove: (() -> Void)?
    @State private var info: AgentAttachmentInfo?
    @State private var thumbnail: CGImage?
    @Environment(\.archControlColors) private var colors
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    static let previewSide: CGFloat = 32
    static let height: CGFloat = 44
    static let maxWidth: CGFloat = 240
    /// A draft's tile, which keeps one width so a row of them scrolls evenly.
    static let draftWidth: CGFloat = 200

    private var name: String {
        url.lastPathComponent.isEmpty ? url.path : url.lastPathComponent
    }

    private var detail: String {
        guard let info else { return "" }
        if !info.exists { return localized("Not Found") }
        if info.isFolder { return localized("Folder") }
        return info.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                preview
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name)
                        .font(.system(size: AgentPanelMetrics.supportingSize, weight: .medium))
                        .foregroundStyle(info?.exists == false ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // The tile reads as one element; its Remove button stays a button of its own.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(detail.isEmpty ? localized("Attached file: \(name)") : localized("Attached file: \(name), \(detail)"))
            if let remove {
                ArchIconButton(symbol: "xmark", label: localized("Remove \(name)"), size: .small, action: remove)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, remove == nil ? 10 : 4)
        .frame(height: Self.height)
        .frame(maxWidth: Self.maxWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(colors.boxFill(in: colorScheme)))
        .help(url.path)
        .task(id: url) { await load() }
    }

    @ViewBuilder private var preview: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        if let thumbnail {
            Image(decorative: thumbnail, scale: displayScale)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: Self.previewSide, height: Self.previewSide)
                .clipShape(shape)
        } else if info?.exists == false {
            Image(systemName: "doc")
                .font(.system(size: 16))
                .foregroundStyle(.tertiary)
                .frame(width: Self.previewSide, height: Self.previewSide)
        } else {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: Self.previewSide, height: Self.previewSide)
        }
    }

    private func load() async {
        let url = url
        let pixels = Int((Self.previewSide * max(displayScale, 1)).rounded(.up))
        let loaded = await Task.detached(priority: .utility) { () -> (AgentAttachmentInfo, CGImage?) in
            let info = AgentAttachmentPreview.info(of: url)
            let image = info.exists && !info.isFolder && AgentAttachmentPreview.isImage(url)
                ? AgentAttachmentPreview.thumbnail(of: url, maxPixels: pixels) : nil
            return (info, image)
        }.value
        info = loaded.0
        thumbnail = loaded.1
    }
}

/// A sent message's attached files, one tile under another at the bubble's edge, so each keeps its name readable in a narrow panel.
struct AgentAttachmentTiles: View {
    let files: [URL]
    var alignment: HorizontalAlignment = .trailing

    var body: some View {
        if !files.isEmpty {
            VStack(alignment: alignment, spacing: 6) {
                ForEach(files, id: \.path) { url in
                    AgentAttachmentTile(url: url)
                }
            }
        }
    }
}

/// A draft's attachments above its text: tiles side by side that scroll sideways when the panel is narrower than they are, each with Remove.
struct AgentDraftAttachments: View {
    @Binding var attachments: [AgentAttachment]
    var isEnabled = true

    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(attachments) { attachment in
                        AgentAttachmentTile(url: attachment.url, remove: isEnabled ? {
                            attachments.removeAll { $0.id == attachment.id }
                        } : nil)
                        .frame(width: AgentAttachmentTile.draftWidth)
                    }
                }
            }
            .frame(height: AgentAttachmentTile.height)
        }
    }
}
