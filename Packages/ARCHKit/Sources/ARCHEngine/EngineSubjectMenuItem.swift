// Copy Subject and Copy Text in Image in the page context menu on both engines: one run of VisionKit's public image analysis (`ImageAnalyzer`, macOS 13 and 14) looks for the clicked image's subject (`ImageAnalysisOverlayView.subjects` and `image(for:)`) and its text (Live Text, `ImageAnalysis.transcript`) after the menu has opened. Copy Subject, as WebKit's own menu offers it for an image, turns on once a subject is found and puts it on the pasteboard with a transparent background; Copy Text in Image shows once text is found and puts the text on the pasteboard.
import AppKit
import VisionKit

/// The Copy Subject item, with Copy Text in Image (`textItem`) beside it. It starts off, as WebKit's does, while the engine reads the clicked image (`loadImage`, which calls back on the main thread) and VisionKit looks for its subject, so the menu opens at once; it turns on when the image has a subject. Copy Text in Image stays hidden until the same analysis finds text in the image. The analysis ends when the menu lets the item go.
public final class EngineSubjectMenuItem: NSMenuItem {
    private let pasteboard: NSPasteboard
    nonisolated(unsafe) private var analysis: Task<Void, Never>?
    private var overlay: ImageAnalysisOverlayView?
    /// The overlay reads the image through this view, which it holds weakly.
    private var imageView: NSImageView?
    private var subjects: Set<ImageAnalysisOverlayView.Subject> = []
    /// The image's text, as Live Text reads it, once the analysis has found some.
    private(set) var text: String?
    /// Copy Text in Image, which the engine adds to the menu after this item. Hidden until the analysis finds text in the image.
    public let textItem: NSMenuItem
    /// Called once the analysis has decided whether the item turns on, for tests.
    var didFinishAnalysis: ((Bool) -> Void)?

    /// `loadImage` hands the clicked image, or nil when the engine cannot read it. Made on the main thread, as menus are.
    public init(pasteboard: NSPasteboard = .general, loadImage: (@escaping (NSImage?) -> Void) -> Void) {
        self.pasteboard = pasteboard
        textItem = NSMenuItem(title: localized("Copy Text in Image"), action: #selector(copyText), keyEquivalent: "")
        super.init(title: localized("Copy Subject"), action: #selector(copySubject), keyEquivalent: "")
        target = self
        identifier = EngineContextMenuItem.copySubject
        isEnabled = false
        textItem.target = self
        textItem.identifier = EngineContextMenuItem.copyTextInImage
        textItem.isHidden = true
        guard ImageAnalyzer.isSupported else { return }
        loadImage { [weak self] image in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard let image else { return self.finish(false) }
                self.analyze(image)
            }
        }
    }

    @available(*, unavailable)
    public required init(coder: NSCoder) {
        pasteboard = .general
        textItem = NSMenuItem()
        super.init(coder: coder)
    }

    deinit {
        analysis?.cancel()
    }

    @MainActor private func analyze(_ image: NSImage) {
        analysis = Task { @MainActor [weak self] in
            guard let found = try? await ImageAnalyzer().analyze(image, orientation: .up, configuration: .init([.visualLookUp, .text])),
                  !Task.isCancelled, let self else { return }
            let imageView = NSImageView(image: image)
            imageView.frame = NSRect(origin: .zero, size: image.size)
            let overlay = ImageAnalysisOverlayView()
            overlay.trackingImageView = imageView
            overlay.analysis = found
            let subjects = await overlay.subjects
            guard !Task.isCancelled else { return }
            self.imageView = imageView
            self.overlay = overlay
            self.subjects = subjects
            let text = found.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            self.text = text.isEmpty ? nil : text
            self.textItem.isHidden = self.text == nil
            self.finish(!subjects.isEmpty)
        }
    }

    @MainActor private func finish(_ hasSubject: Bool) {
        isEnabled = hasSubject
        didFinishAnalysis?(hasSubject)
    }

    @MainActor @objc private func copySubject() {
        guard let overlay, !subjects.isEmpty else { return }
        let subjects = subjects, pasteboard = pasteboard
        // The item and its overlay go with the menu, so the copy holds them until it ends.
        let imageView = imageView
        Task { @MainActor in
            defer { _ = imageView }
            guard let image = try? await overlay.image(for: subjects) else { return }
            Self.write(image, to: pasteboard)
        }
    }

    @MainActor @objc private func copyText() {
        guard let text else { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// Puts `image` on `pasteboard` as PNG, which keeps its transparency, and as TIFF. Returns false, leaving the pasteboard as it was, when the image has no bitmap.
    @discardableResult
    static func write(_ image: NSImage, to pasteboard: NSPasteboard) -> Bool {
        guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return false }
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        item.setData(tiff, forType: .tiff)
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
