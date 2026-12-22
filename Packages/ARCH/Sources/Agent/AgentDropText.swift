// Drops into the agent panel (docs/agents.md, The agent panel): the composer's task field and a session's message field take files, links, text, and images, and so does the rest of the panel, which adds them to the field below it.
// A file joins the draft's attachments (`AgentAttachment`), which Send adds to the message as paths that list_files, read_file, and run_command can use; an image with no address or file is saved as PNG to a temporary folder and joins as that file. Links and text join the draft's text.
import AppKit
import Controls
import SwiftUI
import UniformTypeIdentifiers

/// The path alone may name a different file by the time the private window closes.
struct AgentDropImage: Equatable {
    let url: URL
    private let volume: NSNumber
    private let file: NSNumber

    init?(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let volume = attributes[.systemNumber] as? NSNumber,
              let file = attributes[.systemFileNumber] as? NSNumber else { return nil }
        self.url = url
        self.volume = volume
        self.file = file
    }

    func remove() {
        guard AgentDropImage(url) == self else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// One dropped item, read in the order file, web address, text, image.
enum AgentDropItem: Equatable {
    case file(URL)
    /// A PNG created by Arch, distinct from an existing file the user dropped.
    case image(AgentDropImage)
    /// An `http` or `https` address.
    case link(URL)
    case text(String)
}

/// Turns dropped items into the text a field's draft takes.
enum AgentDropText {
    /// The types a field accepts.
    static let types: [UTType] = [.fileURL, .url, .plainText, .image]

    /// The folder that holds images dropped without an address or file.
    static var imageFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Arch Agent Drops", isDirectory: true)
    }

    /// A file's POSIX path, in single quotes when it has a space.
    static func path(_ url: URL) -> String {
        let path = url.path
        guard path.contains(where: \.isWhitespace) else { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// The draft with the items appended, one per line. A draft that does not end in whitespace gets a newline before paths and a space before anything else.
    static func draft(_ draft: String, appending items: [AgentDropItem]) -> String {
        let parts = items.compactMap { item -> String? in
            switch item {
            case .file(let url): return path(url)
            case .image(let image): return path(image.url)
            case .link(let url): return url.absoluteString
            case .text(let text): return text.isEmpty ? nil : text
            }
        }
        guard !parts.isEmpty else { return draft }
        var result = draft
        if let last = result.last, !last.isWhitespace {
            switch items.first {
            case .file, .image: result += "\n"
            default: result += " "
            }
        }
        return result + parts.joined(separator: "\n")
    }

    private static func item(from provider: NSItemProvider) async -> AgentDropItem? {
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await loadURL(provider), url.isFileURL {
            return .file(url)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           let url = await loadURL(provider), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return .link(url)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           let text = await loadText(provider), !text.isEmpty {
            return .text(text)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
           let data = await loadImageData(provider), let file = savePNG(data) {
            return .image(file)
        }
        return nil
    }

    private static func loadURL(_ provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
        }
    }

    private static func loadText(_ provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { text, _ in continuation.resume(returning: text) }
        }
    }

    private static func loadImageData(_ provider: NSItemProvider) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in continuation.resume(returning: data) }
        }
    }

    /// Writes the image as PNG to a new file in `imageFolder`.
    private static func savePNG(_ data: Data) -> AgentDropImage? {
        guard let image = NSImage(data: data), let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        do {
            try FileManager.default.createDirectory(at: imageFolder, withIntermediateDirectories: true)
            let file = imageFolder.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
            try png.write(to: file, options: .withoutOverwriting)
            guard let image = AgentDropImage(file) else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            return image
        } catch {
            return nil
        }
    }
}

/// Takes drops on a field's whole card and adds them to its draft, files as attachments, with an accent ring while a drop can land.
struct AgentDropTarget: ViewModifier {
    let receive: ([NSItemProvider]) -> Void
    /// An ended session's field takes no drops.
    var isEnabled = true
    var cornerRadius: CGFloat = 16
    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted, isEnabled {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(ArchColor.dropTargetEdge, lineWidth: 1.5)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onDrop(of: AgentDropText.types, isTargeted: $isTargeted) { providers in
                guard isEnabled else { return false }
                receive(providers)
                return true
            }
    }
}

extension AgentDropText {
    /// Reads the providers and adds their files to the attachments, as Attach adds chosen files, and their links and text to the draft.
    @MainActor static func append(_ providers: [NSItemProvider], to draft: Binding<String>, attachments: Binding<[AgentAttachment]>,
                                  service: AgentService, privateSessionID: UUID?, isCurrent: @escaping @MainActor () -> Bool = { true }) {
        Task {
            var items: [AgentDropItem] = []
            for provider in providers {
                guard let item = await Self.item(from: provider) else { continue }
                if case .image(let file) = item, let privateSessionID {
                    guard service.host.hasPrivateSession(privateSessionID) else {
                        file.remove()
                        return
                    }
                    service.privateDropImages[privateSessionID, default: []].append(file)
                }
                items.append(item)
            }
            guard isCurrent(), privateSessionID.map({ service.host.hasPrivateSession($0) }) ?? true else { return }
            add(items, to: draft, attachments: attachments)
        }
    }

    /// Files join the attachments, each once; links and text join the draft's text.
    @MainActor static func add(_ items: [AgentDropItem], to draft: Binding<String>, attachments: Binding<[AgentAttachment]>) {
        var files: [URL] = []
        var rest: [AgentDropItem] = []
        for item in items {
            switch item {
            case .file(let url): files.append(url)
            case .image(let image): files.append(image.url)
            case .link, .text: rest.append(item)
            }
        }
        attachments.wrappedValue = AgentAttachment.adding(files, to: attachments.wrappedValue)
        draft.wrappedValue = AgentDropText.draft(draft.wrappedValue, appending: rest)
    }
}

/// Takes drops anywhere on the agent panel, as the transcript, the greeting or a card, and adds them to the field's draft as a drop on the field would. While a drop can land, the panel shows the drop fill inside an accent ring; the field's own ring shows instead while the pointer is over the field. Only content `AgentDropText.types` names makes it a target, so other drags show nothing.
struct AgentPanelDropTarget: ViewModifier {
    let receive: ([NSItemProvider]) -> Void
    /// An ended session takes no drops.
    var isEnabled = true
    @State private var isTargeted = false

    /// The ring's distance from the panel's edges, and its corners.
    private static let inset: CGFloat = 6
    private static let cornerRadius: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted, isEnabled {
                    let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    ZStack {
                        shape.fill(ArchColor.dropTargetFill)
                        shape.strokeBorder(ArchColor.dropTargetEdge, lineWidth: 1.5)
                    }
                    .padding(Self.inset)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isTargeted)
            // Empty parts of the panel, as the space around the greeting, take the drop too.
            .contentShape(Rectangle())
            .onDrop(of: AgentDropText.types, isTargeted: $isTargeted) { providers in
                guard isEnabled else { return false }
                receive(providers)
                return true
            }
    }
}
