// Copy Image on the Chromium engine. CEF runs Arch's browsers in Alloy style, whose context menu has no command that copies an image, so the adapter reads the image's bytes itself and writes them to the pasteboard: a `data` image from its address, and an `http`, `https`, or `blob` image through the bridge (`loadContextMenuImage(_:completion:)`).
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ChromiumImageCopy {
    /// Whether Copy Image can read the image at `url`.
    static func canCopy(_ url: URL) -> Bool {
        ["http", "https", "data", "blob"].contains(url.scheme?.lowercased() ?? "")
    }

    /// The bytes and MIME type a `data` address holds, or nil for another address or one that does not decode.
    static func dataURLContents(_ url: URL) -> (data: Data, mimeType: String?)? {
        let address = url.absoluteString
        guard address.lowercased().hasPrefix("data:"), let comma = address.firstIndex(of: ",") else { return nil }
        let header = address[address.index(address.startIndex, offsetBy: 5)..<comma]
        let payload = address[address.index(after: comma)...].prefix { $0 != "#" }.utf8
        let parameters = header.split(separator: ";", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        let mimeType = parameters.first.flatMap { $0.isEmpty ? nil : $0.lowercased() }
        var data = Data(capacity: payload.count)
        var index = payload.startIndex
        while index < payload.endIndex {
            let byte = payload[index]
            payload.formIndex(after: &index)
            if byte == 0x25, let end = payload.index(index, offsetBy: 2, limitedBy: payload.endIndex),
               let value = UInt8(String(decoding: payload[index..<end], as: UTF8.self), radix: 16) {
                data.append(value)
                index = end
            } else {
                data.append(byte)
            }
        }
        if parameters.dropFirst().contains(where: { $0.lowercased() == "base64" }) {
            data.removeAll { $0 == 32 || (9...13).contains($0) }
            while !data.count.isMultiple(of: 4) { data.append(0x3D) }
            guard let decoded = Data(base64Encoded: data) else { return nil }
            data = decoded
        }
        guard !data.isEmpty else { return nil }
        return (data, mimeType)
    }

    /// Puts the image on the general pasteboard as its own bytes, under the type its bytes are (or, when ImageIO cannot tell, under `mimeType`), then as PNG and TIFF for apps that take only those. Returns false, leaving the pasteboard as it was, when the bytes are no image AppKit can read.
    @discardableResult
    static func write(_ data: Data, mimeType: String?) -> Bool {
        let pasteboard: NSPasteboard = .general
        guard let image = NSImage(data: data), let tiff = image.tiffRepresentation else { return false }
        let sourceType = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType).flatMap { UTType($0 as String) }
            ?? mimeType.flatMap { UTType(mimeType: $0) }
        let item = NSPasteboardItem()
        if let sourceType, sourceType.conforms(to: .image), sourceType != .png, sourceType != .tiff {
            item.setData(data, forType: NSPasteboard.PasteboardType(sourceType.identifier))
        }
        if let png = sourceType == .png ? data : NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            item.setData(png, forType: .png)
        }
        item.setData(sourceType == .tiff ? data : tiff, forType: .tiff)
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }
}
