// Copy Subject: the item starts off, turns on only for an image in which VisionKit finds a subject, and copies the subject with a transparent background to the pasteboard it was given. The tests run VisionKit's analysis on images made here or on a photo macOS installs, and use a pasteboard of their own.
import AppKit
import Foundation
import Testing
@testable import ARCHEngine

@MainActor @Suite struct EngineSubjectMenuItemTests {
    /// A pasteboard of the test's own, so the user's clipboard stays as it is.
    private func pasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("ARCHEngineTests.subject.\(UUID().uuidString)"))
    }

    /// Makes the item and waits until its analysis decides whether it turns on.
    private func analyzed(_ image: NSImage?, pasteboard: NSPasteboard) async -> (EngineSubjectMenuItem, Bool) {
        var hand: ((NSImage?) -> Void)?
        let item = EngineSubjectMenuItem(pasteboard: pasteboard) { hand = $0 }
        #expect(!item.isEnabled)
        #expect(item.identifier == EngineContextMenuItem.copySubject)
        let found = await withCheckedContinuation { continuation in
            item.didFinishAnalysis = { continuation.resume(returning: $0) }
            hand?(image)
        }
        return (item, found)
    }

    @Test func anImageWithoutASubjectOrNoImageLeavesTheItemOff() async {
        let plain = NSImage(size: NSSize(width: 80, height: 60), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let (item, found) = await analyzed(plain, pasteboard: pasteboard())
        #expect(!found && !item.isEnabled)
        let (missing, foundInNothing) = await analyzed(nil, pasteboard: pasteboard())
        #expect(!foundInNothing && !missing.isEnabled)
    }

    @Test func aPhotoWithASubjectTurnsTheItemOnAndCopiesItWithTransparency() async throws {
        let path = "/Library/User Pictures/Animals/Parrot.heic"
        guard FileManager.default.fileExists(atPath: path) else { return }
        let photo = try #require(NSImage(contentsOfFile: path))
        let board = pasteboard()
        let (item, found) = await analyzed(photo, pasteboard: board)
        #expect(found && item.isEnabled)
        _ = (item.target as AnyObject).perform(try #require(item.action), with: item)
        var png: Data?
        for _ in 0..<100 where png == nil {
            try await Task.sleep(nanoseconds: 50_000_000)
            png = board.data(forType: .png)
        }
        let bitmap = try #require(png.flatMap(NSBitmapImageRep.init(data:)))
        #expect(bitmap.hasAlpha)
        // The photo's corner lies outside the parrot, so it is transparent in the subject.
        #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0)
        #expect(board.data(forType: .tiff) != nil)
    }
}
