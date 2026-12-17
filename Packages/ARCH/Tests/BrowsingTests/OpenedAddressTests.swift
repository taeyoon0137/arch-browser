// AppKit delivers HTML documents and web links through the same delegate method.
import AppKit
import Testing
@testable import Browsing

@Suite struct OpenedAddressTests {
    private func event(_ eventClass: AEEventClass, _ id: AEEventID) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(eventClass: eventClass, eventID: id, targetDescriptor: nil,
                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    private func opened(_ text: String) throws -> URL? {
        BrowserSession.address(forOpened: try #require(URL(string: text)), event: event(AEEventClass(kInternetEventClass), AEEventID(kAEGetURL)))
    }

    @Test func onlyDocumentEventsOpenLocalHTML() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).html", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let documents = event(kCoreEventClass, kAEOpenDocuments)
        for name in ["내 문서 #1.html", "index.HTM"] {
            let file = directory.appendingPathComponent(name)
            try Data("<title>Page</title>".utf8).write(to: file)
            #expect(BrowserSession.address(forOpened: file, event: documents) == file)
            #expect(try opened(file.absoluteString) == nil)
            #expect(BrowserSession.address(forOpened: file, event: nil) == nil)
        }
        let text = directory.appendingPathComponent("notes.txt")
        try Data("Notes".utf8).write(to: text)
        #expect(BrowserSession.address(forOpened: text, event: documents) == nil)
        #expect(BrowserSession.address(forOpened: directory, event: documents) == nil)
    }

    @Test func aWebAddressOpensAsItCame() throws {
        #expect(try opened("https://example.org/a?b=c")?.absoluteString == "https://example.org/a?b=c")
        #expect(try opened("http://example.org")?.absoluteString == "http://example.org")
        #expect(try opened("HTTPS://example.org")?.absoluteString == "HTTPS://example.org")
    }

    @Test func anAddressOfAnotherSchemeOpensNothing() throws {
        #expect(try opened("file:///etc/hosts") == nil)
        #expect(try opened("mailto:someone@example.org") == nil)
        #expect(try opened("data:text/html,hello") == nil)
    }

    @Test func textWithoutASchemeReadsAsTheAddressFieldReadsIt() throws {
        #expect(try opened("example.org")?.absoluteString == "https://example.org")
        #expect(try opened("example.org/한글")?.absoluteString == "https://example.org/%ED%95%9C%EA%B8%80")
        #expect(try opened("hello") == nil)
    }

    @Test func escapesTheScriptWroteStay() throws {
        #expect(try opened("example.org/search?q=a%20b")?.absoluteString == "https://example.org/search?q=a%20b")
    }

    @Test func textWithASpaceInItsHostOpensNothing() throws {
        // `URL(string:)` escapes the space, as AppKit does.
        #expect(try opened("example.org search") == nil)
    }
}
