// Continuity Camera's image: which types the requestor takes, while a menu offers the import only, and how the image on the pasteboard reaches the page: JPEG, PNG, and a PDF as they are, any other image as PNG with transparency and as JPEG without.
import AppKit
@testable import ARCHEngine
import Testing

@MainActor @Suite struct EngineDeviceImageTests {
    private func pasteboard() -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ARCHEngineDeviceImageTests.\(UUID().uuidString)"))
        pasteboard.clearContents()
        return pasteboard
    }

    private func bitmap(alpha: Bool) -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: alpha ? 4 : 3, hasAlpha: alpha, isPlanar: false,
                                      colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        bitmap.setColor(NSColor(red: 1, green: 0, blue: 0, alpha: alpha ? 0.5 : 1), atX: 1, y: 1)
        return bitmap
    }

    @Test func takesImageTypesOnly() {
        #expect(EngineDeviceImage.isImageType(.png))
        #expect(EngineDeviceImage.isImageType(NSPasteboard.PasteboardType("public.jpeg")))
        #expect(!EngineDeviceImage.isImageType(.string))
        #expect(!EngineDeviceImage.isImageType(nil))
    }

    @Test func offersItselfOnlyWhileTheMenuOffersTheImport() {
        let requestor = EngineDeviceImageRequestor()
        requestor.isOffered = true
        #expect(requestor.validRequestor(forReturnType: .png) == nil)
        requestor.insert = { _ in }
        #expect(requestor.validRequestor(forReturnType: .png) as? EngineDeviceImageRequestor === requestor)
        #expect(requestor.validRequestor(forReturnType: .string) == nil)
        requestor.isOffered = false
        #expect(requestor.validRequestor(forReturnType: .png) == nil)
    }

    @Test func keepsJPEGPNGAndPDFAsTheyAre() {
        let png = bitmap(alpha: true).representation(using: .png, properties: [:])!
        var board = pasteboard()
        board.setData(png, forType: .png)
        #expect(EngineDeviceImage.read(from: board) == EngineDeviceImage(data: png, mimeType: "image/png", fileName: "image.png"))
        let jpeg = bitmap(alpha: false).representation(using: .jpeg, properties: [:])!
        board = pasteboard()
        board.setData(jpeg, forType: NSPasteboard.PasteboardType("public.jpeg"))
        #expect(EngineDeviceImage.read(from: board) == EngineDeviceImage(data: jpeg, mimeType: "image/jpeg", fileName: "image.jpeg"))
        let pdf = Data("%PDF-1.4\n".utf8)
        board = pasteboard()
        board.setData(pdf, forType: .pdf)
        #expect(EngineDeviceImage.read(from: board) == EngineDeviceImage(data: pdf, mimeType: "application/pdf", fileName: "scan.pdf"))
    }

    @Test func turnsOtherImagesIntoPNGOrJPEG() throws {
        var board = pasteboard()
        board.setData(bitmap(alpha: true).tiffRepresentation, forType: .tiff)
        let clear = try #require(EngineDeviceImage.read(from: board))
        #expect(clear.mimeType == "image/png" && clear.fileName == "image.png" && NSBitmapImageRep(data: clear.data) != nil)
        board = pasteboard()
        board.setData(bitmap(alpha: false).tiffRepresentation, forType: .tiff)
        let opaque = try #require(EngineDeviceImage.read(from: board))
        #expect(opaque.mimeType == "image/jpeg" && opaque.fileName == "image.jpeg")
        #expect(EngineDeviceImage.read(from: pasteboard()) == nil)
    }

    @Test func readsTheImageIntoItsTarget() {
        let requestor = EngineDeviceImageRequestor()
        var received: [EngineDeviceImage] = []
        requestor.insert = { received.append($0) }
        let board = pasteboard()
        #expect(!requestor.readSelection(from: board))
        let png = bitmap(alpha: true).representation(using: .png, properties: [:])!
        board.setData(png, forType: .png)
        #expect(requestor.readSelection(from: board))
        #expect(received.map(\.data) == [png])
        #expect(EngineDeviceImageRequestor.arguments(for: received[0]) == [png.base64EncodedString(), "image/png", "image.png"])
    }
}
