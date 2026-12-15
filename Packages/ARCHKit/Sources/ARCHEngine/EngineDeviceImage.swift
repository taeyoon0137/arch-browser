// Continuity Camera in the page's context menu: macOS's Import from iPhone or iPad items (Take Photo, Scan Documents, Add Sketch), which AppKit adds to a context menu when an object in the menu view's responder chain accepts image data (`validRequestor(forSendType:returnType:)` with an image return type), and later hands the image to that object (`readSelection(from:)`). WebKit's web view accepts images itself in editable content and pastes them there; this requestor serves the targets an engine leaves out: a text field on WebKit, any field that holds no password on Chromium, and a file input on both engines, where a script puts the image into the page.
import AppKit
import UniformTypeIdentifiers

/// An image that Continuity Camera handed over, as the page gets it: its bytes, MIME type, and file name.
public struct EngineDeviceImage: Equatable, Sendable {
    public var data: Data
    public var mimeType: String
    public var fileName: String

    public init(data: Data, mimeType: String, fileName: String) {
        self.data = data
        self.mimeType = mimeType
        self.fileName = fileName
    }

    /// Whether AppKit asks for a type that carries an image, as Continuity Camera does.
    public static func isImageType(_ type: NSPasteboard.PasteboardType?) -> Bool {
        guard let type else { return false }
        return NSImage.imageTypes.contains(type.rawValue)
    }

    /// The image on `pasteboard`: JPEG and PNG as they are, a PDF, as a document scan can be, as it is, and any other image, such as HEIC or TIFF, which pages cannot all read, as PNG when it has transparency and as JPEG otherwise. Nil without an image.
    public static func read(from pasteboard: NSPasteboard) -> EngineDeviceImage? {
        let kept: [(UTType, String)] = [(.jpeg, "jpeg"), (.png, "png")]
        for (type, ext) in kept {
            if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)), !data.isEmpty {
                return EngineDeviceImage(data: data, mimeType: type.preferredMIMEType ?? "image/\(ext)", fileName: "image.\(ext)")
            }
        }
        let types = pasteboard.types ?? []
        if !types.contains(where: { NSImage.imageTypes.contains($0.rawValue) && $0 != .pdf }), let data = pasteboard.data(forType: .pdf), !data.isEmpty {
            return EngineDeviceImage(data: data, mimeType: "application/pdf", fileName: "scan.pdf")
        }
        guard pasteboard.canReadItem(withDataConformingToTypes: NSImage.imageTypes), let image = NSImage(pasteboard: pasteboard),
              let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else { return nil }
        if bitmap.hasAlpha, let data = bitmap.representation(using: .png, properties: [:]) {
            return EngineDeviceImage(data: data, mimeType: "image/png", fileName: "image.png")
        }
        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { return nil }
        return EngineDeviceImage(data: data, mimeType: "image/jpeg", fileName: "image.jpeg")
    }

    /// A function the engine calls with the clicked node as `this` and the image's Base64 bytes, MIME type, and file name. In a file input, or a label of one, it sets the input's files as a user's choice does and fires `input` and `change`. Elsewhere it hands the image as a file to the focused field, or the clicked one, in a `paste` event, which rich editors and upload fields read; when the page leaves the event and the field is rich text, it inserts the image there. It returns `file`, `paste`, `image`, or `none`.
    public static let insertFunction = """
    function (data, type, name) {
      const bytes = Uint8Array.from(atob(data), (character) => character.charCodeAt(0));
      const file = new File([bytes], name, { type, lastModified: Date.now() });
      const transfer = new DataTransfer();
      transfer.items.add(file);
      const clicked = this instanceof Element ? this : (this instanceof Node ? this.parentElement : null);
      const label = clicked?.closest('label');
      const input = clicked?.closest('input[type=file]') ?? (label?.control?.type === 'file' ? label.control : null);
      if (input) {
        if (input.disabled) return 'none';
        input.files = transfer.files;
        input.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
        input.dispatchEvent(new Event('change', { bubbles: true }));
        return 'file';
      }
      let target = document.activeElement;
      while (target?.shadowRoot?.activeElement) target = target.shadowRoot.activeElement;
      if (!target || target === document.body) target = clicked;
      if (!target) return 'none';
      const event = new ClipboardEvent('paste', { clipboardData: transfer, bubbles: true, cancelable: true, composed: true });
      if (!target.dispatchEvent(event)) return 'paste';
      if (!target.isContentEditable || !type.startsWith('image/')) return 'none';
      return document.execCommand('insertImage', false, `data:${type};base64,${data}`) ? 'image' : 'none';
    }
    """
}

/// Accepts Continuity Camera's image for the page while a context menu that offers it is open, and inserts it once it comes, which can be well after the menu closed.
public final class EngineDeviceImageRequestor: NSObject, NSServicesMenuRequestor {
    /// Whether the open menu offers the import, which AppKit asks while it builds the menu.
    public var isOffered = false
    /// Puts an image into the target of the last menu that offered the import.
    public var insert: ((EngineDeviceImage) -> Void)?

    public override init() {}

    /// Itself for an image type while the menu offers the import, else nil.
    public func validRequestor(forReturnType returnType: NSPasteboard.PasteboardType?) -> Any? {
        isOffered && insert != nil && EngineDeviceImage.isImageType(returnType) ? self : nil
    }

    public func readSelection(from pasteboard: NSPasteboard) -> Bool {
        guard let insert, let image = EngineDeviceImage.read(from: pasteboard) else { return false }
        insert(image)
        return true
    }

    /// The arguments of `EngineDeviceImage.insertFunction` for `image`: the Base64 bytes, the MIME type, and the file name.
    public static func arguments(for image: EngineDeviceImage) -> [String] {
        [image.data.base64EncodedString(), image.mimeType, image.fileName]
    }
}
