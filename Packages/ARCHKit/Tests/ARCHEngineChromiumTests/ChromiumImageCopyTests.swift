// Copy Image on Chromium (docs/features.md row 49): the adapter decodes a `data` image from its address and writes an image's bytes to the pasteboard under their own type, then as PNG and TIFF. The tests write to a pasteboard of their own, never the general one.
import AppKit
import Foundation
import Testing
@testable import ARCHEngineChromium

@MainActor @Suite struct ChromiumImageCopyTests {
    /// A 2 × 1 pixel image in `type`'s format.
    private func imageData(_ type: NSBitmapImageRep.FileType) throws -> Data {
        let rep = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(rep.representation(using: type, properties: [:]))
    }

    private func withPasteboard(_ body: (NSPasteboard) throws -> Void) rethrows {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try body(pasteboard)
    }

    @Test func decodesDataAddresses() throws {
        let png = try imageData(.png)
        let encoded = try #require(URL(string: "data:image/png;base64," + png.base64EncodedString()))
        let decoded = try #require(ChromiumImageCopy.dataURLContents(encoded))
        #expect(decoded.data == png && decoded.mimeType == "image/png")
        let svgAddress = try #require(URL(string: "data:image/svg+xml,%3Csvg%2F%3E"))
        let svg = try #require(ChromiumImageCopy.dataURLContents(svgAddress))
        #expect(svg.data == Data("<svg/>".utf8) && svg.mimeType == "image/svg+xml")
        let web = try #require(URL(string: "https://example.com/a.png"))
        #expect(ChromiumImageCopy.dataURLContents(web) == nil)
        let empty = try #require(URL(string: "data:image/png;base64,"))
        #expect(ChromiumImageCopy.dataURLContents(empty) == nil)
    }

    @Test func writesTheImagesOwnBytesThenPNGAndTIFF() throws {
        let jpeg = try imageData(.jpeg)
        try withPasteboard { pasteboard in
            #expect(ChromiumImageCopy.write(jpeg, mimeType: "image/jpeg", to: pasteboard))
            let item = try #require(pasteboard.pasteboardItems?.first)
            #expect(item.types == [NSPasteboard.PasteboardType("public.jpeg"), .png, .tiff])
            #expect(item.data(forType: NSPasteboard.PasteboardType("public.jpeg")) == jpeg)
            #expect(NSImage(pasteboard: pasteboard) != nil)
        }
        // A PNG is its own PNG, whatever the server called it.
        let png = try imageData(.png)
        try withPasteboard { pasteboard in
            #expect(ChromiumImageCopy.write(png, mimeType: "application/octet-stream", to: pasteboard))
            let item = try #require(pasteboard.pasteboardItems?.first)
            #expect(item.types == [.png, .tiff])
            #expect(item.data(forType: .png) == png)
        }
    }

    @Test func leavesThePasteboardForBytesThatAreNoImage() {
        withPasteboard { pasteboard in
            pasteboard.clearContents()
            pasteboard.setString("kept", forType: .string)
            #expect(!ChromiumImageCopy.write(Data("not an image".utf8), mimeType: "image/png", to: pasteboard))
            #expect(pasteboard.string(forType: .string) == "kept")
        }
    }
}
